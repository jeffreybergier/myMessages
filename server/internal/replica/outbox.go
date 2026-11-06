package replica

import (
	"context"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"strings"
)

type Caller interface {
	Call(context.Context, string, any) (json.RawMessage, error)
}
type Operation struct {
	ID         string `json:"id"`
	Generation string `json:"generation"`
	Chat       string `json:"chat"`
	Text       string `json:"text"`
	State      string `json:"state"`
	GUID       string `json:"guid"`
	Attempts   int    `json:"attempts"`
}

func validID(id string) bool {
	b, e := hex.DecodeString(id)
	return e == nil && len(b) == 16 && id == strings.ToLower(id)
}
func operation(tx *sql.Tx, id string) (Operation, error) {
	var o Operation
	err := tx.QueryRow("SELECT id,generation,chat,text,state,guid,attempts FROM operations WHERE id=?", id).Scan(&o.ID, &o.Generation, &o.Chat, &o.Text, &o.State, &o.GUID, &o.Attempts)
	return o, err
}
func saveOperation(tx *sql.Tx, o Operation) error {
	_, err := tx.Exec(`INSERT INTO operations VALUES(?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET state=excluded.state,guid=excluded.guid,attempts=excluded.attempts`, o.ID, o.Generation, o.Chat, o.Text, o.State, o.GUID, o.Attempts)
	if err != nil {
		return err
	}
	data, err := json.Marshal(o)
	if err != nil {
		return err
	}
	return put(tx, Record{Kind: "operation", Key: o.ID, Data: data})
}

// Submit durably accepts exactly this operation content, never dispatches it.
// Targeting uses an explicit iMessage GUID, never a reusable source row ID.
func (s *Store) Submit(o Operation) (Operation, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !validID(o.ID) || o.Generation != s.generation || !strings.HasPrefix(o.Chat, "iMessage;") || len(o.Chat) > 256 || strings.TrimSpace(o.Text) == "" || len(o.Text) > 16384 {
		return o, ErrInvalid
	}
	tx, err := s.db.Begin()
	if err != nil {
		return o, err
	}
	defer tx.Rollback()
	old, err := operation(tx, o.ID)
	if err == nil {
		if old.Generation != o.Generation || old.Chat != o.Chat || old.Text != o.Text {
			return old, ErrConflict
		}
		return old, nil
	}
	if err != sql.ErrNoRows {
		return o, err
	}
	// A known normalized chat is required. Arbitrary network-supplied recipients
	// never reach imsg, and deleted/unknown conversations cannot be dispatched.
	var found int
	if err = tx.QueryRow("SELECT count(*) FROM records WHERE kind='chat' AND json_extract(data,'$.guid')=?", o.Chat).Scan(&found); err != nil {
		return o, err
	}
	if found != 1 {
		return o, ErrInvalid
	}
	o.State = "accepted"
	o.GUID = ""
	o.Attempts = 0
	if err = saveOperation(tx, o); err != nil {
		return o, err
	}
	err = tx.Commit()
	if err == nil {
		s.notify()
	}
	return o, err
}
func (s *Store) Operation(id string) (Operation, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	tx, err := s.db.Begin()
	if err != nil {
		return Operation{}, err
	}
	defer tx.Rollback()
	return operation(tx, id)
}
func (s *Store) recoverDispatches() error {
	rows, err := s.db.Query("SELECT id FROM operations WHERE state='sending'")
	if err != nil {
		return err
	}
	var ids []string
	for rows.Next() {
		var id string
		if err = rows.Scan(&id); err != nil {
			break
		}
		ids = append(ids, id)
	}
	if err == nil {
		err = rows.Err()
	}
	rows.Close()
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err = s.finish(id, "unknown", ""); err != nil {
			return err
		}
	}
	return nil
}
func (s *Store) finish(id, state, guid string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	o, err := operation(tx, id)
	if err != nil {
		return err
	}
	o.State = state
	o.GUID = guid
	if err = saveOperation(tx, o); err != nil {
		return err
	}
	err = tx.Commit()
	if err == nil {
		s.notify()
	}
	return err
}

// DispatchOne persists the attempt BEFORE calling upstream. Transport errors,
// cancellation and unrecognized replies all mean unknown, never safe retry.
// Only the application service with explicit --enable-sending calls this.
func (s *Store) DispatchOne(ctx context.Context, client Caller) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	s.mu.Lock()
	tx, err := s.db.Begin()
	if err != nil {
		s.mu.Unlock()
		return err
	}
	var id string
	err = tx.QueryRow("SELECT id FROM operations WHERE state='accepted' ORDER BY rowid LIMIT 1").Scan(&id)
	if err == sql.ErrNoRows {
		tx.Rollback()
		s.mu.Unlock()
		return nil
	}
	if err != nil {
		tx.Rollback()
		s.mu.Unlock()
		return err
	}
	o, err := operation(tx, id)
	if err == nil {
		o.State = "sending"
		o.Attempts++
		err = saveOperation(tx, o)
	}
	if err == nil {
		err = tx.Commit()
	} else {
		tx.Rollback()
	}
	if err == nil {
		s.notify()
	}
	s.mu.Unlock()
	if err != nil {
		return err
	}
	raw, sendErr := client.Call(ctx, "send", map[string]any{"chat_guid": o.Chat, "text": o.Text, "service": "imessage", "allow_sms_fallback": false})
	var reply struct {
		OK   bool   `json:"ok"`
		GUID string `json:"guid"`
	}
	state := "unknown"
	var disposition interface{ NotStarted() bool }
	if errors.As(sendErr, &disposition) && disposition.NotStarted() {
		state = "failed"
	}
	if sendErr == nil && json.Unmarshal(raw, &reply) == nil && reply.OK {
		state = "sent"
	}
	// 'sent' is upstream acceptance, not recipient delivery. No content/timestamp
	// matching is used to guess the result of a lost upstream response.
	return s.finish(id, state, reply.GUID)
}

// ReconcileSome bounds read-only status queries and rotates across outstanding
// operations. The remembered scan position is an optimization, not durability.
func (s *Store) ReconcileSome(ctx context.Context, client Caller) error {
	s.mu.Lock()
	rows, err := s.db.Query("SELECT rowid,id FROM operations WHERE rowid>? AND guid!='' AND state IN ('sent','unknown') ORDER BY rowid LIMIT 4", s.operationCursor)
	var ids []string
	if err == nil {
		for rows.Next() {
			var row int64
			var id string
			if err = rows.Scan(&row, &id); err != nil {
				break
			}
			s.operationCursor = row
			ids = append(ids, id)
		}
		if err == nil {
			err = rows.Err()
		}
		rows.Close()
	}
	if len(ids) == 0 {
		s.operationCursor = 0
	}
	s.mu.Unlock()
	if err != nil {
		return err
	}
	for _, id := range ids {
		if err = s.Reconcile(ctx, client, id); err != nil {
			return err
		}
	}
	return nil
}

// Reconcile only by an upstream GUID actually returned for this attempt. Never
// send again here. A missing/unrecognized status preserves the uncertain state.
func (s *Store) Reconcile(ctx context.Context, client Caller, id string) error {
	o, err := s.Operation(id)
	if err != nil {
		return err
	}
	if o.GUID == "" {
		return nil
	}
	raw, err := client.Call(ctx, "message.send_status", map[string]any{"guid": o.GUID})
	if err != nil {
		return err
	}
	var reply struct {
		GUID  string `json:"guid"`
		State string `json:"send_state"`
	}
	if json.Unmarshal(raw, &reply) != nil || reply.GUID != o.GUID {
		return ErrInvalid
	}
	switch reply.State {
	case "sent", "delivered":
		return s.finish(id, reply.State, o.GUID)
	case "failed":
		return s.finish(id, "failed", o.GUID)
	}
	return nil
}
