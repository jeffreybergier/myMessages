package api

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"mymessages/server/internal/replica"
)

// This caller cannot launch imsg or any subprocess. Every attempted dispatch is
// synthetic and deliberately has an uncertain result.
type uncertainFixture struct{}

func (uncertainFixture) Call(context.Context, string, any) (json.RawMessage, error) {
	return nil, context.DeadlineExceeded
}

// Opt-in executable integration. run_core.py supplies its just-built portable
// C binary. With no environment setting, ordinary Go tests skip this test.
func TestPortableClientIntegration(t *testing.T) {
	probe := os.Getenv("MYMESSAGES_C_PROBE")
	if probe == "" {
		t.Skip("portable executable not supplied")
	}
	s, err := replica.Open(filepath.Join(t.TempDir(), "server.sqlite"), "synthetic-only")
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if err = s.Apply([]replica.Record{{Kind: "chat", Key: "1", Data: json.RawMessage(`{"id":1,"guid":"iMessage;+;fixture","name":"Synthetic"}`)}}, 0, 1); err != nil {
		t.Fatal(err)
	}
	h := NewReplica(uncertainFixture{}, testToken, time.Second, s, true)
	var lock sync.Mutex
	posts := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" {
			h.ServeHTTP(w, r)
			return
		}
		lock.Lock()
		defer lock.Unlock()
		posts++
		recorder := httptest.NewRecorder()
		h.ServeHTTP(recorder, r)
		if recorder.Code == 200 {
			if e := s.DispatchOne(r.Context(), uncertainFixture{}); e != nil {
				t.Error(e)
			}
		}
		if posts == 1 {
			http.Error(w, "synthetic lost acceptance response", 503)
			return
		}
		for key, values := range recorder.Header() {
			w.Header()[key] = values
		}
		w.WriteHeader(recorder.Code)
		_, _ = w.Write(recorder.Body.Bytes())
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	output, err := exec.CommandContext(ctx, probe, filepath.Join(t.TempDir(), "client.sqlite"), server.URL).CombinedOutput()
	if err != nil {
		t.Fatalf("portable client failed: %v\n%s", err, output)
	}
	lock.Lock()
	defer lock.Unlock()
	if posts != 3 {
		t.Fatal("wrong submission count", posts)
	}
	t.Log(string(output))
}
