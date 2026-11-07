package replica

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"testing"
	"time"
)

func openTest(t *testing.T) *Store {
	t.Helper()
	s, e := Open(filepath.Join(t.TempDir(), "sync.sqlite"), "synthetic")
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { s.Close() })
	return s
}
func chat(n int) Record {
	return Record{Kind: "chat", Key: fmt.Sprint(n), Data: json.RawMessage(fmt.Sprintf(`{"id":%d,"guid":"iMessage;+;fixture-%d","name":"Synthetic"}`, n, n))}
}
func TestSnapshotBridgeAndReplay(t *testing.T) {
	s := openTest(t)
	var records []Record
	for n := 1; n <= 205; n++ {
		records = append(records, chat(n))
	}
	if e := s.Apply(records, 0, 205); e != nil {
		t.Fatal(e)
	}
	first, e := s.Snapshot("", 0)
	if e != nil || len(first.Records) != 100 || !first.HasMore {
		t.Fatal(first, e)
	}
	if _, err := time.Parse(time.RFC3339, first.ServerTime); err != nil {
		t.Fatal("snapshot notification baseline", err)
	}
	if e = s.Apply([]Record{chat(206)}, 205, 206); e != nil {
		t.Fatal(e)
	}
	second, e := s.Snapshot(first.Token, first.Offset)
	if e != nil || len(second.Records) != 100 || second.ServerTime != first.ServerTime {
		t.Fatal(second, e)
	}
	again, e := s.Snapshot(first.Token, first.Offset)
	a, _ := json.Marshal(second)
	b, _ := json.Marshal(again)
	if e != nil || string(a) != string(b) {
		t.Fatal("snapshot replay changed", e)
	}
	last, e := s.Snapshot(first.Token, second.Offset)
	if e != nil || last.HasMore || len(last.Records) != 5 {
		t.Fatal(last, e)
	}
	delta, e := s.Changes(first.Generation, first.Cursor)
	if e != nil || len(delta.Changes) != 1 || delta.Changes[0].Key != "206" {
		t.Fatal(delta, e)
	}
	if e = s.Apply([]Record{chat(206)}, 206, 206); e != nil {
		t.Fatal(e)
	}
	delta, e = s.Changes(first.Generation, delta.Cursor)
	if e != nil || len(delta.Changes) != 0 {
		t.Fatal("duplicate logged", e)
	}
	if e = s.Prune(1); e != nil {
		t.Fatal(e)
	}
	if _, e = s.Changes(first.Generation, first.Cursor); e != nil {
		t.Fatal("snapshot bridge pruned", e)
	}
}
func TestRollbackIdentityDeletionAndReset(t *testing.T) {
	s := openTest(t)
	if e := s.Apply([]Record{chat(1)}, 0, 1); e != nil {
		t.Fatal(e)
	}
	bad := chat(1)
	bad.Data = json.RawMessage(`{"id":1,"guid":"replacement"}`)
	if e := s.Apply([]Record{chat(2), bad}, 1, 2); !errors.Is(e, ErrConflict) {
		t.Fatal(e)
	}
	cursor, _ := s.SourceCursor()
	if cursor != 1 {
		t.Fatal("checkpoint advanced on rollback")
	}
	b, _ := s.Changes(s.Generation(), 0)
	if len(b.Changes) != 1 {
		t.Fatal("partial commit")
	}
	if e := s.Apply([]Record{{Kind: "chat", Key: "1", Deleted: true}}, -1, 0); e != nil {
		t.Fatal(e)
	}
	b, _ = s.Changes(s.Generation(), 1)
	if len(b.Changes) != 1 || !b.Changes[0].Deleted {
		t.Fatal(b)
	}
	if _, e := s.Changes("wrong", 0); !errors.Is(e, ErrReset) {
		t.Fatal(e)
	}
	if e := s.Prune(1); e != nil {
		t.Fatal(e)
	}
	if _, e := s.Changes(s.Generation(), 0); !errors.Is(e, ErrReset) {
		t.Fatal(e)
	}
}

type fakeSend struct {
	calls int
	fail  bool
}

func (f *fakeSend) Call(_ context.Context, method string, params any) (json.RawMessage, error) {
	if method != "send" {
		return nil, errors.New("unexpected method")
	}
	f.calls++
	p := params.(map[string]any)
	if p["service"] != "imessage" || p["allow_sms_fallback"] != false {
		panic("unsafe send params")
	}
	if f.fail {
		return nil, context.DeadlineExceeded
	}
	return json.RawMessage(`{"ok":true,"guid":"synthetic-only"}`), nil
}
func TestOutboxIdempotenceAndUnknown(t *testing.T) {
	s := openTest(t)
	if e := s.Apply([]Record{chat(1)}, 0, 1); e != nil {
		t.Fatal(e)
	}
	o := Operation{ID: ID(), Generation: s.Generation(), Chat: "iMessage;+;fixture-1", Text: "synthetic only"}
	accepted, e := s.Submit(o)
	if e != nil || accepted.State != "accepted" {
		t.Fatal(accepted, e)
	}
	if _, e = s.Submit(o); e != nil {
		t.Fatal(e)
	}
	changed := o
	changed.Text = "different"
	if _, e = s.Submit(changed); !errors.Is(e, ErrConflict) {
		t.Fatal(e)
	}
	f := &fakeSend{fail: true}
	if e = s.DispatchOne(context.Background(), f); e != nil {
		t.Fatal(e)
	}
	result, _ := s.Operation(o.ID)
	if result.State != "unknown" || result.Attempts != 1 {
		t.Fatal(result)
	}
	if _, e = s.Submit(o); e != nil {
		t.Fatal(e)
	}
	if e = s.DispatchOne(context.Background(), f); e != nil || f.calls != 1 {
		t.Fatal("uncertain operation retried", e)
	}
	fresh := o
	fresh.ID = ID()
	if _, e = s.Submit(fresh); e != nil {
		t.Fatal(e)
	}
	f.fail = false
	if e = s.DispatchOne(context.Background(), f); e != nil {
		t.Fatal(e)
	}
	result, _ = s.Operation(fresh.ID)
	if result.State != "sent" || result.GUID != "synthetic-only" {
		t.Fatal(result)
	}
}
func TestCrashRecoveryAndPrivateStore(t *testing.T) {
	path := filepath.Join(t.TempDir(), "sync.sqlite")
	s, e := Open(path, "original")
	if e != nil {
		t.Fatal(e)
	}
	s.Apply([]Record{chat(1)}, 0, 1)
	o := Operation{ID: ID(), Generation: s.Generation(), Chat: "iMessage;+;fixture-1", Text: "fixture"}
	if _, e = s.Submit(o); e != nil {
		t.Fatal(e)
	}
	if e = s.finish(o.ID, "sending", ""); e != nil {
		t.Fatal(e)
	}
	s.Close()
	s, e = Open(path, "original")
	if e != nil {
		t.Fatal(e)
	}
	result, _ := s.Operation(o.ID)
	if result.State != "unknown" {
		t.Fatal(result)
	}
	s.Close()
	if other, e := Open(path, "replacement"); !errors.Is(e, ErrConflict) {
		if other != nil {
			other.Close()
		}
		t.Fatal(e)
	}
}
func TestLongPoll(t *testing.T) {
	s := openTest(t)
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	result := make(chan Batch, 1)
	go func() { b, _ := s.Wait(ctx, s.Generation(), 0); result <- b }()
	if e := s.Apply([]Record{chat(1)}, 0, 1); e != nil {
		t.Fatal(e)
	}
	if b := <-result; len(b.Changes) != 1 {
		t.Fatal(b)
	}
}
