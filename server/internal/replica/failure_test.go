package replica

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"path/filepath"
	"testing"
)

func TestExpiredSnapshotAndFailedLogCommit(t *testing.T) {
	s := openTest(t)
	if err := s.Apply([]Record{chat(1)}, 0, 1); err != nil {
		t.Fatal(err)
	}
	snapshot, err := s.Snapshot("", 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.db.Exec("UPDATE snapshots SET expires=0"); err != nil {
		t.Fatal(err)
	}
	if _, err = s.Snapshot(snapshot.Token, 0); !errors.Is(err, ErrReset) {
		t.Fatal(err)
	}
	if _, err = s.db.Exec("CREATE TRIGGER reject_log BEFORE INSERT ON changes BEGIN SELECT RAISE(ABORT,'synthetic storage fault'); END"); err != nil {
		t.Fatal(err)
	}
	if err = s.Apply([]Record{chat(2)}, 1, 2); err == nil {
		t.Fatal("expected storage failure")
	}
	cursor, _ := s.SourceCursor()
	if cursor != 1 {
		t.Fatal("checkpoint advanced", cursor)
	}
	var count int
	if err = s.db.QueryRow("SELECT count(*) FROM records WHERE key='2'").Scan(&count); err != nil || count != 0 {
		t.Fatal("partial projection persisted", err, count)
	}
}

type rejectedFixture struct{}

func (rejectedFixture) Call(context.Context, string, any) (json.RawMessage, error) {
	return nil, notStartedFixture{}
}

type notStartedFixture struct{}

func (notStartedFixture) Error() string    { return "synthetic refusal" }
func (notStartedFixture) NotStarted() bool { return true }
func TestExplicitRefusalAndAcceptedRestart(t *testing.T) {
	path := filepath.Join(t.TempDir(), "server.sqlite")
	s, err := Open(path, "fixture")
	if err != nil {
		t.Fatal(err)
	}
	if err = s.Apply([]Record{chat(1)}, 0, 1); err != nil {
		t.Fatal(err)
	}
	o := Operation{ID: ID(), Generation: s.Generation(), Chat: "iMessage;+;fixture-1", Text: "synthetic"}
	if _, err = s.Submit(o); err != nil {
		t.Fatal(err)
	}
	s.Close()
	s, err = Open(path, "fixture")
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if err = s.DispatchOne(context.Background(), rejectedFixture{}); err != nil {
		t.Fatal(err)
	}
	got, err := s.Operation(o.ID)
	if err != nil || got.State != "failed" || got.Attempts != 1 {
		t.Fatal(got, err)
	}
	if _, err = s.Operation(ID()); !errors.Is(err, sql.ErrNoRows) {
		t.Fatal(err)
	}
}
