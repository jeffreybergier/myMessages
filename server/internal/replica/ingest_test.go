package replica

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
)

type fixtureSource struct {
	edit        bool
	replacement bool
}

func (f *fixtureSource) Call(_ context.Context, method string, params any) (json.RawMessage, error) {
	switch method {
	case "chats.list":
		return json.RawMessage(`{"chats":[{"id":42,"name":"Synthetic"}]}`), nil
	case "chats.get":
		return json.RawMessage(`{"id":42,"guid":"iMessage;+;fixture","participants":["synthetic@example.invalid"]}`), nil
	case "messages.after":
		p := params.(map[string]any)
		if p["since_rowid"].(int64) == 900 {
			return json.RawMessage(`{"messages":[],"next_rowid":900,"has_more":false}`), nil
		}
		return json.RawMessage(`{"messages":[{"id":900,"chat_id":42,"guid":"fixture-message","text":"first"}],"next_rowid":900,"has_more":false}`), nil
	case "messages.history":
		text := "first"
		if f.edit {
			text = "edited"
		}
		guid := "fixture-message"
		if f.replacement {
			guid = "replacement"
		}
		return json.RawMessage(`{"messages":[{"id":900,"chat_id":42,"guid":"` + guid + `","text":"` + text + `"}]}`), nil
	}
	return nil, errors.New("unexpected RPC; fixture cannot send")
}
func TestSourceIDsStayInternalAndEventsReconcile(t *testing.T) {
	s := openTest(t)
	f := &fixtureSource{}
	if err := s.Ingest(context.Background(), f); err != nil {
		t.Fatal(err)
	}
	snapshot, err := s.Snapshot("", 0)
	if err != nil {
		t.Fatal(err)
	}
	var message Record
	for _, r := range snapshot.Records {
		if r.Kind == "message" {
			message = r
		}
	}
	if message.Key == "" || strings.Contains(string(message.Data), `"id":900`) || strings.Contains(string(message.Data), `"chat_id":42`) {
		t.Fatal("source identity leaked", message)
	}
	cursor, _ := s.SourceCursor()
	if cursor != 900 {
		t.Fatal(cursor)
	}
	f.edit = true
	if err = s.Ingest(context.Background(), f); err != nil {
		t.Fatal(err)
	}
	changes, err := s.Changes(s.Generation(), snapshot.Cursor)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, r := range changes.Changes {
		if r.Kind == "message" {
			found = strings.Contains(string(r.Data), "edited") && r.Key == message.Key
		}
	}
	if !found {
		t.Fatal("reconciliation did not retain identity", changes)
	}
	if err = s.Event(context.Background(), f, json.RawMessage(`{"id":900,"chat_id":42,"guid":"fixture-message","type":"unsent"}`)); err != nil {
		t.Fatal(err)
	}
	// A stale in-flight history page cannot resurrect an authoritative unsend.
	if err = s.Ingest(context.Background(), f); err != nil {
		t.Fatal(err)
	}
	snapshot, err = s.Snapshot("", 0)
	if err != nil {
		t.Fatal(err)
	}
	for _, r := range snapshot.Records {
		if r.Kind == "message" {
			t.Fatal("unsent resurrected")
		}
	}
	f.replacement = true
	if err = s.Ingest(context.Background(), f); !errors.Is(err, ErrConflict) {
		t.Fatal("source ID reuse not detected", err)
	}
}
