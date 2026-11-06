package replica

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"io"
	"path/filepath"
	"strings"
	"time"
)

const MaxMediaBytes = 8 * 1024 * 1024

var ErrMediaUnavailable = errors.New("attachment_bytes_unavailable")

type Attachment struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	MIME         string `json:"mime"`
	Size         int64  `json:"size"`
	Availability string `json:"availability"`
	Preview      bool   `json:"preview_available"`
}

func stringField(m map[string]any, key string) string { v, _ := m[key].(string); return v }

// Canonical records deliberately do not copy upstream filesystem paths or
// routing/account diagnostics. Reading metadata is not permission to open paths.
func richRecord(tx *sql.Tx, kind, key string, m map[string]any) (map[string]any, error) {
	out := map[string]any{}
	fields := []string{"id", "guid", "name", "display_name", "contact_name", "identifier", "service", "last_message_at", "unread_count", "is_group"}
	if kind == "message" {
		fields = []string{"id", "guid", "chat_id", "sender", "sender_name", "text", "created_at", "is_from_me", "edited_at", "unsent_at", "reply_to_guid", "type"}
	}
	for _, k := range fields {
		if v, ok := m[k]; ok {
			switch v.(type) {
			case string, bool, float64, int64, nil:
				out[k] = v
			default:
				return nil, ErrInvalid
			}
		}
	}
	if people, ok := m["participants"].([]any); ok {
		if len(people) > 256 {
			return nil, ErrInvalid
		}
		participants := []map[string]string{}
		for _, p := range people {
			if handle, ok := p.(string); ok {
				participants = append(participants, map[string]string{"handle": handle})
			} else if person, ok := p.(map[string]any); ok {
				normalized := map[string]string{"handle": stringField(person, "handle")}
				if name := stringField(person, "name"); name != "" {
					normalized["name"] = name
				}
				participants = append(participants, normalized)
			}
		}
		out["participants"] = participants
	}
	if kind != "message" {
		return out, nil
	}
	if reactions, ok := m["reactions"].([]any); ok {
		if len(reactions) > 256 {
			return nil, ErrInvalid
		}
		normalized := []map[string]any{}
		for _, raw := range reactions {
			if r, ok := raw.(map[string]any); ok {
				n := map[string]any{}
				for _, k := range []string{"sender", "sender_name", "type", "emoji", "reaction_type", "reaction_emoji", "is_from_me"} {
					if v, ok := r[k]; ok {
						switch v.(type) {
						case string, bool, float64, nil:
							n[k] = v
						default:
							return nil, ErrInvalid
						}
					}
				}
				normalized = append(normalized, n)
			}
		}
		out["reactions"] = normalized
	}
	raw, has := m["attachments"].([]any)
	if !has {
		return out, nil
	}
	if len(raw) > 64 {
		return nil, ErrInvalid
	}
	var generation string
	if e := tx.QueryRow("SELECT value FROM meta WHERE key='generation'").Scan(&generation); e != nil {
		return nil, e
	}
	if _, e := tx.Exec("DELETE FROM media_links WHERE message_key=?", key); e != nil {
		return nil, e
	}
	attachments := []Attachment{}
	for i, value := range raw {
		a, ok := value.(map[string]any)
		if !ok {
			return nil, ErrInvalid
		}
		name := stringField(a, "transfer_name")
		if name == "" {
			name = stringField(a, "name")
		}
		if name == "" {
			name = filepath.Base(stringField(a, "filename"))
		}
		if name == "" || name == "." {
			name = "Attachment"
		}
		name = filepath.Base(strings.ReplaceAll(name, "\\", "/"))
		if len(name) > 512 {
			name = "Attachment"
		}
		identity := stringField(a, "guid")
		if identity == "" {
			identity = stringField(a, "filename")
		}
		if identity == "" {
			identity = fmt.Sprint(i)
		}
		digest := sha256.Sum256([]byte(generation + ":" + key + ":" + identity))
		id := hex.EncodeToString(digest[:])
		// Idempotent migration of already-canonical app-owned records.
		if previous := stringField(a, "id"); len(previous) == 64 && stringField(a, "name") != "" {
			if decoded, e := hex.DecodeString(previous); e == nil && len(decoded) == 32 {
				id = previous
			}
		}
		size, _ := a["total_bytes"].(float64)
		if value, ok := a["size"].(float64); ok {
			size = value
		}
		if size < 0 || size > 9007199254740991 {
			size = 0
		}
		state := "byte_transport_unavailable"
		if missing, _ := a["missing"].(bool); missing || stringField(a, "availability") == "missing_upstream" {
			state = "missing_upstream"
		}
		var original, preview int
		if e := tx.QueryRow("SELECT COALESCE(MAX(variant='original'),0),COALESCE(MAX(variant='preview'),0) FROM media_blobs WHERE id=?", id).Scan(&original, &preview); e != nil {
			return nil, e
		}
		if original != 0 {
			state = "available"
		}
		mime := stringField(a, "mime_type")
		if mime == "" {
			mime = stringField(a, "mime")
		}
		attachments = append(attachments, Attachment{id, name, mime, int64(size), state, preview != 0})
		if _, e := tx.Exec("INSERT OR REPLACE INTO media_links VALUES(?,?)", id, key); e != nil {
			return nil, e
		}
	}
	out["attachments"] = attachments
	return out, nil
}

// ImportMedia accepts bytes from a trusted byte-provider integration, not an
// HTTP path or Messages file. Production imsg currently supplies metadata only;
// there is intentionally NO filesystem fallback and NO upload/import route.
// Synthetic tests exercise this seam without invoking imsg.
func (s *Store) ImportMedia(id string, source io.Reader) error {
	data, e := io.ReadAll(io.LimitReader(source, MaxMediaBytes+1))
	if e != nil {
		return e
	}
	if len(data) == 0 || len(data) > MaxMediaBytes {
		return ErrInvalid
	}
	preview := jpegPreview(data)
	s.mu.Lock()
	defer s.mu.Unlock()
	tx, e := s.db.Begin()
	if e != nil {
		return e
	}
	defer tx.Rollback()
	var key string
	if e = tx.QueryRow("SELECT l.message_key FROM media_links l JOIN records r ON r.kind='message' AND r.key=l.message_key WHERE l.id=?", id).Scan(&key); e != nil {
		return e
	}
	if _, e = tx.Exec("INSERT OR REPLACE INTO media_blobs VALUES(?,'original',?,?)", id, data, time.Now().UnixNano()); e != nil {
		return e
	}
	if _, e = tx.Exec("DELETE FROM media_blobs WHERE id=? AND variant='preview'", id); e != nil {
		return e
	}
	if len(preview) > 0 {
		if _, e = tx.Exec("INSERT OR REPLACE INTO media_blobs VALUES(?,'preview',?,?)", id, preview, time.Now().UnixNano()); e != nil {
			return e
		}
	}
	if e = refreshMediaRecord(tx, key); e != nil {
		return e
	}
	// App-owned server cache, 256 MB default. Eviction updates replica metadata.
	for {
		var used, budget int64
		if e = tx.QueryRow("SELECT COALESCE(SUM(length(data)),0),(SELECT CAST(value AS INTEGER) FROM meta WHERE key='media_budget') FROM media_blobs").Scan(&used, &budget); e != nil {
			return e
		}
		if used <= budget {
			break
		}
		var oldest string
		if e = tx.QueryRow("SELECT id FROM media_blobs ORDER BY accessed,id LIMIT 1").Scan(&oldest); e != nil {
			return e
		}
		if _, e = tx.Exec("DELETE FROM media_blobs WHERE id=?", oldest); e != nil {
			return e
		}
		var message string
		if e = tx.QueryRow("SELECT message_key FROM media_links WHERE id=?", oldest).Scan(&message); e == nil {
			if e = refreshMediaRecord(tx, message); e != nil {
				return e
			}
		} else if e != sql.ErrNoRows {
			return e
		}
	}
	if e = tx.Commit(); e == nil {
		s.notify()
	}
	return e
}
func jpegPreview(data []byte) []byte {
	config, _, e := image.DecodeConfig(bytes.NewReader(data))
	if e != nil || config.Width <= 0 || config.Height <= 0 || int64(config.Width)*int64(config.Height) > 16000000 {
		return nil
	}
	source, _, e := image.Decode(bytes.NewReader(data))
	if e != nil {
		return nil
	}
	w, h := config.Width, config.Height
	if w > 512 || h > 512 {
		if w >= h {
			h = h * 512 / w
			w = 512
		} else {
			w = w * 512 / h
			h = 512
		}
	}
	if w < 1 {
		w = 1
	}
	if h < 1 {
		h = 1
	}
	output := image.NewRGBA(image.Rect(0, 0, w, h))
	bounds := source.Bounds()
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			output.Set(x, y, source.At(bounds.Min.X+x*config.Width/w, bounds.Min.Y+y*config.Height/h))
		}
	}
	var result bytes.Buffer
	if jpeg.Encode(&result, output, &jpeg.Options{Quality: 75}) != nil || result.Len() > 256*1024 {
		return nil
	}
	return result.Bytes()
}
func refreshMediaRecord(tx *sql.Tx, key string) error {
	var raw string
	if e := tx.QueryRow("SELECT data FROM records WHERE kind='message' AND key=?", key).Scan(&raw); e != nil {
		return e
	}
	var m map[string]any
	if json.Unmarshal([]byte(raw), &m) != nil {
		return ErrInvalid
	}
	items, _ := m["attachments"].([]any)
	for _, item := range items {
		a, ok := item.(map[string]any)
		if !ok {
			continue
		}
		var original, preview int
		if e := tx.QueryRow("SELECT COALESCE(MAX(variant='original'),0),COALESCE(MAX(variant='preview'),0) FROM media_blobs WHERE id=?", stringField(a, "id")).Scan(&original, &preview); e != nil {
			return e
		}
		if original != 0 {
			a["availability"] = "available"
		} else {
			a["availability"] = "byte_transport_unavailable"
		}
		a["preview_available"] = preview != 0
	}
	data, e := json.Marshal(m)
	if e != nil {
		return e
	}
	return put(tx, Record{Kind: "message", Key: key, Data: data})
}
func (s *Store) Media(id, variant string) ([]byte, error) {
	if len(id) != 64 || (variant != "original" && variant != "preview") {
		return nil, ErrInvalid
	}
	if _, e := hex.DecodeString(id); e != nil {
		return nil, ErrInvalid
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	var data []byte
	e := s.db.QueryRow("SELECT b.data FROM media_blobs b JOIN media_links l ON l.id=b.id JOIN records r ON r.kind='message' AND r.key=l.message_key WHERE b.id=? AND b.variant=?", id, variant).Scan(&data)
	if e == sql.ErrNoRows {
		return nil, ErrMediaUnavailable
	}
	if e == nil {
		_, e = s.db.Exec("UPDATE media_blobs SET accessed=? WHERE id=? AND variant=?", time.Now().UnixNano(), id, variant)
	}
	return data, e
}
