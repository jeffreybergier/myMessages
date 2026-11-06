package replica

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"testing"
)

type unavailableSource struct{}

func (unavailableSource) Call(context.Context, string, any) (json.RawMessage, error) {
	return nil, errors.New("private upstream error must not escape")
}
func TestHealthSeparatesReplicaAndIngestion(t *testing.T) {
	path := filepath.Join(t.TempDir(), "store.sqlite")
	s, e := Open(path, "fake")
	if e != nil {
		t.Fatal(e)
	}
	if e = s.Ingest(context.Background(), unavailableSource{}); e == nil {
		t.Fatal("expected failure")
	}
	h, e := s.Health()
	if e != nil || h.State != "unavailable" || h.LastSuccess != 0 || h.Error != "upstream_or_store_unavailable" {
		t.Fatal(h, e)
	}
	if _, e = s.Snapshot("", 0); e != nil {
		t.Fatal("replica must remain available", e)
	}
	if e = s.Ingest(context.Background(), &fixtureSource{}); e != nil {
		t.Fatal(e)
	}
	h, e = s.Health()
	if e != nil || h.State != "ready" || h.LastSuccess == 0 || h.Scan != "caught_up" || h.Messages != 1 {
		t.Fatal(h, e)
	}
	last := h.LastSuccess
	s.Close()
	s, e = Open(path, "fake")
	if e != nil {
		t.Fatal(e)
	}
	defer s.Close()
	h, e = s.Health()
	if e != nil || h.State != "starting" || h.LastSuccess != last {
		t.Fatal(h, e)
	}
}
