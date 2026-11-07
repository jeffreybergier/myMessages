// Package replica owns myMessages data, never Apple's database. All public
// operations are serialized; callers must Close only after workers stop.
package replica

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"

	_ "modernc.org/sqlite"
)

var ErrReset = errors.New("snapshot_required")
var ErrConflict = errors.New("identity_conflict")
var ErrInvalid = errors.New("invalid_record")

const PageSize = 100
const MaxRecord = 65536

type Store struct {
	mu              sync.Mutex
	db              *sql.DB
	generation      string
	changed         chan struct{}
	reconcile       int
	operationCursor int64
	health          Health
}

type Record struct {
	Kind    string          `json:"kind"`
	Key     string          `json:"key"`
	Deleted bool            `json:"deleted"`
	Data    json.RawMessage `json:"data"`
}
type Change struct {
	Seq int64 `json:"seq"`
	Record
}
type Batch struct {
	Generation string   `json:"generation"`
	Cursor     int64    `json:"cursor"`
	HasMore    bool     `json:"has_more"`
	Changes    []Change `json:"changes"`
}
type Snapshot struct {
	ServerTime string   `json:"server_time"`
	Generation string   `json:"generation"`
	Token      string   `json:"token"`
	Cursor     int64    `json:"cursor"`
	Offset     int64    `json:"offset"`
	HasMore    bool     `json:"has_more"`
	Records    []Record `json:"records"`
}

func ID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic("secure random unavailable")
	}
	b[6] = (b[6] & 15) | 64
	b[8] = (b[8] & 63) | 128
	return hex.EncodeToString(b[:])
}

// Open creates a private, app-owned database. sourceIdentity is an operator-
// supplied database-generation label: imsg does not expose a durable identity.
// A mismatch fails closed, rather than silently reusing a source checkpoint.
func Open(path, sourceIdentity string) (*Store, error) {
	if sourceIdentity == "" {
		return nil, ErrInvalid
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	info, err := f.Stat()
	f.Close()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return nil, ErrInvalid
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	s := &Store{db: db, changed: make(chan struct{})}
	_, err = db.Exec(`PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;
 CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS media_links(id TEXT PRIMARY KEY,message_key TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS media_blobs(id TEXT,variant TEXT,data BLOB NOT NULL,accessed INTEGER,PRIMARY KEY(id,variant));
 INSERT OR IGNORE INTO meta VALUES('media_budget','268435456');
 CREATE TABLE IF NOT EXISTS records(kind TEXT,key TEXT,data TEXT NOT NULL,PRIMARY KEY(kind,key));
 CREATE TABLE IF NOT EXISTS tombstones(kind TEXT,key TEXT,PRIMARY KEY(kind,key));
 CREATE TABLE IF NOT EXISTS changes(seq INTEGER PRIMARY KEY AUTOINCREMENT,kind TEXT,key TEXT,deleted INTEGER,data TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS snapshots(token TEXT PRIMARY KEY,cursor INTEGER,expires INTEGER);
 CREATE TABLE IF NOT EXISTS snapshot_rows(token TEXT,pos INTEGER,kind TEXT,key TEXT,data TEXT,PRIMARY KEY(token,pos));
 CREATE TABLE IF NOT EXISTS snapshot_times(token TEXT PRIMARY KEY,started TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS identities(local INTEGER PRIMARY KEY AUTOINCREMENT,kind TEXT,guid TEXT,UNIQUE(kind,guid));
 CREATE TABLE IF NOT EXISTS source_map(kind TEXT,source TEXT,guid TEXT,local INTEGER,PRIMARY KEY(kind,source));
 CREATE TABLE IF NOT EXISTS source(id INTEGER PRIMARY KEY CHECK(id=1),cursor INTEGER NOT NULL);
 INSERT OR IGNORE INTO source VALUES(1,0);
 CREATE TABLE IF NOT EXISTS operations(id TEXT PRIMARY KEY,generation TEXT NOT NULL,chat TEXT NOT NULL,text TEXT NOT NULL,state TEXT NOT NULL,guid TEXT NOT NULL DEFAULT '',attempts INTEGER NOT NULL DEFAULT 0);
 INSERT OR IGNORE INTO meta VALUES('floor','0');`)
	if err != nil {
		db.Close()
		return nil, err
	}
	_, err = db.Exec("INSERT OR IGNORE INTO meta VALUES('source',?),('generation',?)", sourceIdentity, ID())
	var identity string
	if err == nil {
		err = db.QueryRow("SELECT value FROM meta WHERE key='source'").Scan(&identity)
	}
	if err == nil && identity != sourceIdentity {
		err = ErrConflict
	}
	if err == nil {
		err = db.QueryRow("SELECT value FROM meta WHERE key='generation'").Scan(&s.generation)
	}
	if err == nil {
		err = s.migrateRichRecords()
	}
	if err == nil {
		var saved string
		if e := db.QueryRow("SELECT value FROM meta WHERE key='health'").Scan(&saved); e == nil {
			_ = json.Unmarshal([]byte(saved), &s.health)
		}
		s.health.State = "starting"
		s.health.Error = ""
		err = s.recoverDispatches()
	}
	if err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}
func (s *Store) Close() error       { return s.db.Close() }
func (s *Store) Generation() string { return s.generation }
func (s *Store) notify()            { close(s.changed); s.changed = make(chan struct{}) }
func (s *Store) SourceCursor() (int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var n int64
	err := s.db.QueryRow("SELECT cursor FROM source WHERE id=1").Scan(&n)
	return n, err
}
func valid(r Record) bool {
	return (r.Kind == "chat" || r.Kind == "message" || r.Kind == "operation") && len(r.Key) > 0 && len(r.Key) <= 256 && len(r.Data) <= MaxRecord && (r.Deleted || json.Valid(r.Data))
}
func put(tx *sql.Tx, r Record) error {
	if !valid(r) {
		return ErrInvalid
	}
	if r.Deleted {
		r.Data = json.RawMessage(`null`)
	} else {
		var value map[string]any
		if json.Unmarshal(r.Data, &value) != nil || value == nil {
			return ErrInvalid
		}
		encoded, err := json.Marshal(value)
		if err != nil {
			return err
		}
		r.Data = encoded
	}
	if r.Kind == "message" {
		if r.Deleted {
			if _, err := tx.Exec("DELETE FROM media_blobs WHERE id IN (SELECT id FROM media_links WHERE message_key=?)", r.Key); err != nil {
				return err
			}
			if _, err := tx.Exec("DELETE FROM media_links WHERE message_key=?", r.Key); err != nil {
				return err
			}
			if _, err := tx.Exec("INSERT OR IGNORE INTO tombstones VALUES(?,?)", r.Kind, r.Key); err != nil {
				return err
			}
		} else {
			var deleted int
			if err := tx.QueryRow("SELECT count(*) FROM tombstones WHERE kind=? AND key=?", r.Kind, r.Key).Scan(&deleted); err != nil {
				return err
			}
			if deleted != 0 {
				return nil
			}
		}
	}
	var old string
	err := tx.QueryRow("SELECT data FROM records WHERE kind=? AND key=?", r.Kind, r.Key).Scan(&old)
	if err != nil && err != sql.ErrNoRows {
		return err
	}
	if !r.Deleted && err == nil && r.Kind != "operation" {
		var previous, incoming map[string]any
		if json.Unmarshal([]byte(old), &previous) != nil || json.Unmarshal(r.Data, &incoming) != nil {
			return ErrInvalid
		}
		a, _ := previous["guid"].(string)
		b, _ := incoming["guid"].(string)
		if a != "" && b != "" && a != b {
			return ErrConflict
		}
		if r.Kind == "chat" {
			for key, value := range incoming {
				previous[key] = value
			}
			encoded, e := json.Marshal(previous)
			if e != nil {
				return e
			}
			r.Data = encoded
		}
	}
	if (r.Deleted && err == sql.ErrNoRows) || (!r.Deleted && old == string(r.Data)) {
		return nil
	}
	if r.Deleted {
		_, err = tx.Exec("DELETE FROM records WHERE kind=? AND key=?", r.Kind, r.Key)
	} else {
		_, err = tx.Exec("INSERT INTO records VALUES(?,?,?) ON CONFLICT(kind,key) DO UPDATE SET data=excluded.data", r.Kind, r.Key, string(r.Data))
	}
	if err != nil {
		return err
	}
	_, err = tx.Exec("INSERT INTO changes(kind,key,deleted,data) VALUES(?,?,?,?)", r.Kind, r.Key, r.Deleted, string(r.Data))
	return err
}

// Apply atomically records authoritative upserts/deletions and optional source
// checkpoint. Absence from a limited history result is never a deletion.
func (s *Store) Apply(records []Record, before, next int64) error {
	return s.apply(records, before, next, false)
}
func (s *Store) importSource(records []Record, before, next int64) error {
	return s.apply(records, before, next, true)
}
func (s *Store) apply(records []Record, before, next int64, source bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if before >= 0 {
		var cursor int64
		if err = tx.QueryRow("SELECT cursor FROM source WHERE id=1").Scan(&cursor); err != nil {
			return err
		}
		if cursor != before || next < before {
			return ErrConflict
		}
	}
	for _, r := range records {
		if source {
			r, err = translate(tx, r)
			if err != nil {
				return err
			}
		}
		if err = put(tx, r); err != nil {
			return err
		}
	}
	if before >= 0 {
		if _, err = tx.Exec("UPDATE source SET cursor=? WHERE id=1", next); err != nil {
			return err
		}
	}
	if err = tx.Commit(); err == nil {
		s.notify()
	}
	return err
}
func (s *Store) Changes(generation string, cursor int64) (Batch, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.changes(generation, cursor)
}
func (s *Store) changes(generation string, cursor int64) (Batch, error) {
	b := Batch{Generation: s.generation, Cursor: cursor, Changes: []Change{}}
	var floor, head int64
	if err := s.db.QueryRow("SELECT CAST(value AS INTEGER) FROM meta WHERE key='floor'").Scan(&floor); err != nil {
		return b, err
	}
	if err := s.db.QueryRow("SELECT COALESCE(MAX(seq),0) FROM changes").Scan(&head); err != nil {
		return b, err
	}
	if generation != s.generation || cursor < floor || cursor > head {
		return b, ErrReset
	}
	rows, err := s.db.Query("SELECT seq,kind,key,deleted,data FROM changes WHERE seq>? ORDER BY seq LIMIT ?", cursor, PageSize+1)
	if err != nil {
		return b, err
	}
	defer rows.Close()
	for rows.Next() {
		var c Change
		var data string
		if err = rows.Scan(&c.Seq, &c.Kind, &c.Key, &c.Deleted, &data); err != nil {
			return b, err
		}
		if len(b.Changes) == PageSize {
			b.HasMore = true
			break
		}
		c.Data = json.RawMessage(data)
		b.Changes = append(b.Changes, c)
		b.Cursor = c.Seq
	}
	return b, rows.Err()
}

// Wait never holds a database transaction while waiting for new commits.
func (s *Store) Wait(ctx context.Context, generation string, cursor int64) (Batch, error) {
	for {
		s.mu.Lock()
		b, err := s.changes(generation, cursor)
		wake := s.changed
		s.mu.Unlock()
		if err != nil || len(b.Changes) > 0 {
			return b, err
		}
		select {
		case <-ctx.Done():
			return b, nil
		case <-wake:
		}
	}
}

// Snapshot materializes a consistent view with its bridging checkpoint in one
// transaction. Tokens expire after one hour. Continuations are idempotent.
func (s *Store) Snapshot(token string, offset int64) (Snapshot, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	b := Snapshot{Generation: s.generation, Records: []Record{}}
	if offset < 0 {
		return b, ErrInvalid
	}
	tx, err := s.db.Begin()
	if err != nil {
		return b, err
	}
	defer tx.Rollback()
	now := time.Now().Unix()
	if _, err = tx.Exec("DELETE FROM snapshot_rows WHERE token IN (SELECT token FROM snapshots WHERE expires<?)", now); err != nil {
		return b, err
	}
	if _, err = tx.Exec("DELETE FROM snapshots WHERE expires<?", now); err != nil {
		return b, err
	}
	if _, err = tx.Exec("DELETE FROM snapshot_times WHERE token NOT IN (SELECT token FROM snapshots)"); err != nil {
		return b, err
	}
	if token == "" {
		if offset != 0 {
			return b, ErrInvalid
		}
		var count int
		if err = tx.QueryRow("SELECT count(*) FROM snapshots").Scan(&count); err != nil {
			return b, err
		}
		if count >= 16 {
			return b, fmt.Errorf("snapshot capacity reached")
		}
		token = ID()
		if _, err = tx.Exec("INSERT INTO snapshots SELECT ?,COALESCE(MAX(seq),0),? FROM changes", token, now+3600); err != nil {
			return b, err
		}
		if _, err = tx.Exec("INSERT INTO snapshot_times VALUES(?,?)", token, time.Unix(now, 0).UTC().Format(time.RFC3339)); err != nil {
			return b, err
		}
		if _, err = tx.Exec("INSERT INTO snapshot_rows SELECT ?,ROW_NUMBER() OVER (ORDER BY kind,key),kind,key,data FROM records", token); err != nil {
			return b, err
		}
	}
	b.Token = token
	// Tokens created before this additive migration remain readable but have
	// no notification time baseline; clients suppress alerts for that bootstrap.
	if err = tx.QueryRow("SELECT COALESCE((SELECT started FROM snapshot_times WHERE token=?),'')", token).Scan(&b.ServerTime); err != nil {
		return b, err
	}
	if err = tx.QueryRow("SELECT cursor FROM snapshots WHERE token=? AND expires>=?", token, now).Scan(&b.Cursor); err == sql.ErrNoRows {
		return b, ErrReset
	} else if err != nil {
		return b, err
	}
	rows, err := tx.Query("SELECT pos,kind,key,data FROM snapshot_rows WHERE token=? AND pos>? ORDER BY pos LIMIT ?", token, offset, PageSize+1)
	if err != nil {
		return b, err
	}
	b.Offset = offset
	for rows.Next() {
		var r Record
		var pos int64
		var data string
		if err = rows.Scan(&pos, &r.Kind, &r.Key, &data); err != nil {
			break
		}
		if len(b.Records) == PageSize {
			b.HasMore = true
			break
		}
		r.Data = json.RawMessage(data)
		b.Records = append(b.Records, r)
		b.Offset = pos
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return b, err
	}
	// Idle expiration, not a total transfer deadline: large archives can
	// continue making bounded progress without restarting every hour.
	ttl := int64(3600)
	if !b.HasMore {
		ttl = 60
	}
	if _, err = tx.Exec("UPDATE snapshots SET expires=? WHERE token=?", now+ttl, token); err != nil {
		return b, err
	}
	err = tx.Commit()
	return b, err
}

// Prune keeps at least retain changes and all unexpired snapshot bridges.
func (s *Store) Prune(retain int64) error {
	if retain < 1 {
		return ErrInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var floor int64
	err = tx.QueryRow(`SELECT MAX(0,MIN(COALESCE((SELECT MAX(seq) FROM changes),0)-?,COALESCE((SELECT MIN(cursor) FROM snapshots WHERE expires>=?),9223372036854775807)))`, retain, time.Now().Unix()).Scan(&floor)
	if err != nil {
		return err
	}
	if _, err = tx.Exec("DELETE FROM changes WHERE seq<=?", floor); err != nil {
		return err
	}
	if _, err = tx.Exec("UPDATE meta SET value=MAX(CAST(value AS INTEGER),?) WHERE key='floor'", floor); err != nil {
		return err
	}
	return tx.Commit()
}
