package replica

import (
	"context"
	"encoding/json"
	"strconv"
)

// Event accepts an authoritative imsg message notification. Unsends are mirrored
// as tombstones. Missing rows in limited queries never enter this path.
func (s *Store) Event(ctx context.Context, client Caller, raw json.RawMessage) error {
	r, err := normalize("message", raw)
	if err != nil {
		return err
	}
	var m struct {
		Chat int64  `json:"chat_id"`
		Type string `json:"type"`
	}
	if json.Unmarshal(raw, &m) != nil {
		return ErrInvalid
	}
	if m.Type == "unsent" {
		r.Deleted = true
		return s.importSource([]Record{r}, -1, 0)
	}
	if m.Type != "" && m.Type != "edited" {
		return ErrInvalid
	}
	metadata, err := client.Call(ctx, "chats.get", map[string]any{"chat_id": m.Chat})
	if err != nil {
		return err
	}
	chat, err := normalize("chat", metadata)
	if err != nil {
		return err
	}
	if chat.Key != strconv.FormatInt(m.Chat, 10) {
		return ErrInvalid
	}
	return s.importSource([]Record{chat, r}, -1, 0)
}
