package replica

import (
	"context"
	"encoding/json"
	"strconv"
)

// Normalize preserves upstream GUIDs and metadata, but scopes fallback source
// identities to this server generation. ID reuse with a different GUID fails
// closed. The adapter never treats absence as an authoritative deletion.
func normalize(kind string, raw json.RawMessage) (Record, error) {
	var m map[string]any
	if json.Unmarshal(raw, &m) != nil {
		return Record{}, ErrInvalid
	}
	id, ok := m["id"].(float64)
	if !ok || id <= 0 || id > 9007199254740991 || float64(int64(id)) != id {
		return Record{}, ErrInvalid
	}
	key := strconv.FormatInt(int64(id), 10)
	if kind == "message" {
		chat, ok := m["chat_id"].(float64)
		if !ok || chat <= 0 || float64(int64(chat)) != chat {
			return Record{}, ErrInvalid
		}
		key = strconv.FormatInt(int64(chat), 10) + ":" + key
	}
	data, err := json.Marshal(m)
	return Record{Kind: kind, Key: key, Data: data, Deleted: kind == "message" && m["type"] == "unsent"}, err
}
func decodeRecords(raw json.RawMessage, kind, field string) ([]Record, error) {
	var envelope map[string]json.RawMessage
	if json.Unmarshal(raw, &envelope) != nil {
		return nil, ErrInvalid
	}
	var items []json.RawMessage
	if json.Unmarshal(envelope[field], &items) != nil || items == nil || len(items) > 500 {
		return nil, ErrInvalid
	}
	out := make([]Record, 0, len(items))
	for _, item := range items {
		r, err := normalize(kind, item)
		if err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, nil
}

// Ingest performs bounded global catch-up and recent-history reconciliation.
// Repeated passes import the archive without tying progress to selected chats.
// No caller can make this method mutate Messages.
func (s *Store) Ingest(ctx context.Context, client Caller) (result error) {
	defer func() {
		if e := s.recordHealth(result); result == nil {
			result = e
		}
	}()
	raw, err := client.Call(ctx, "chats.list", map[string]any{"limit": 100})
	if err != nil {
		return err
	}
	chats, err := decodeRecords(raw, "chat", "chats")
	if err != nil {
		return err
	}
	if err = s.importSource(chats, -1, 0); err != nil {
		return err
	}
	before, err := s.SourceCursor()
	if err != nil {
		return err
	}
	raw, err = client.Call(ctx, "messages.after", map[string]any{"since_rowid": before, "limit": 100, "attachments": true})
	if err != nil {
		return err
	}
	messages, err := decodeRecords(raw, "message", "messages")
	if err != nil {
		return err
	}
	var page struct {
		Next *int64 `json:"next_rowid"`
		More *bool  `json:"has_more"`
	}
	if json.Unmarshal(raw, &page) != nil || page.Next == nil || page.More == nil || *page.Next < before || (*page.More && *page.Next == before) {
		return ErrInvalid
	}
	last := before
	records := make([]Record, 0, len(messages)*2)
	seen := map[int64]bool{}
	for _, r := range messages {
		var m struct {
			ID   int64 `json:"id"`
			Chat int64 `json:"chat_id"`
		}
		if json.Unmarshal(r.Data, &m) != nil || m.ID <= last || m.ID > *page.Next {
			return ErrInvalid
		}
		last = m.ID
		if !seen[m.Chat] {
			raw, err = client.Call(ctx, "chats.get", map[string]any{"chat_id": m.Chat})
			if err != nil {
				return err
			}
			chat, err := normalize("chat", raw)
			if err != nil {
				return err
			}
			if chat.Key != strconv.FormatInt(m.Chat, 10) {
				return ErrInvalid
			}
			records = append(records, chat)
			seen[m.Chat] = true
		}
		records = append(records, r)
	}
	if err = s.importSource(records, before, *page.Next); err != nil {
		return err
	}
	// This describes an observed append scan, never complete mutation coverage.
	scan := "caught_up"
	if *page.More {
		scan = "catching_up"
	}
	s.mu.Lock()
	_, err = s.db.Exec("INSERT OR REPLACE INTO meta VALUES('scan',?)", scan)
	s.mu.Unlock()
	if err != nil {
		return err
	}
	// Rotate recent reconciliation across known chats; bounded per pass. This
	// catches visible recent edits, but does not claim historic mutation coverage.
	if len(chats) > 0 {
		s.mu.Lock()
		index := s.reconcile % len(chats)
		s.reconcile += 4
		s.mu.Unlock()
		for n := 0; n < len(chats) && n < 4; n++ {
			chat := chats[(index+n)%len(chats)]
			id, _ := strconv.ParseInt(chat.Key, 10, 64)
			metadata, e := client.Call(ctx, "chats.get", map[string]any{"chat_id": id})
			if e != nil {
				return e
			}
			detail, e := normalize("chat", metadata)
			if e != nil {
				return e
			}
			if detail.Key != chat.Key {
				return ErrInvalid
			}
			raw, err = client.Call(ctx, "messages.history", map[string]any{"chat_id": id, "limit": 100, "attachments": true})
			if err != nil {
				return err
			}
			recent, err := decodeRecords(raw, "message", "messages")
			if err != nil {
				return err
			}
			if err = s.importSource(append([]Record{detail}, recent...), -1, 0); err != nil {
				return err
			}
		}
	}
	return nil
}
