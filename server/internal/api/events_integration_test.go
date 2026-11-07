package api

import (
	"context"
	"encoding/json"
	"fmt"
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

// This fixture has NO Caller and cannot invoke imsg. Its control endpoints
// exist only in a loopback httptest server, never in the production Handler.
func TestPortableEventsIntegration(t *testing.T) {
	probe := os.Getenv("MYMESSAGES_EVENTS_PROBE")
	if probe == "" {
		t.Skip("set MYMESSAGES_EVENTS_PROBE to the portable or native fixture client")
	}
	s, err := replica.Open(filepath.Join(t.TempDir(), "events.sqlite"), "synthetic-only")
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if err := s.Apply([]replica.Record{{Kind: "chat", Key: "1", Data: json.RawMessage(
		`{"id":1,"guid":"iMessage;+;fixture","name":"Synthetic events"}`)}}, -1, 0); err != nil {
		t.Fatal(err)
	}
	h := NewReplica(nil, testToken, time.Second, s, false)
	var mu sync.Mutex
	var currentCancel context.CancelFunc
	mode, message, connections := "", 0, 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+testToken {
			w.WriteHeader(401)
			return
		}
		if r.URL.Path == "/fixture/change" {
			mu.Lock()
			message++
			id := message
			mu.Unlock()
			data, _ := json.Marshal(map[string]any{"id": id, "chat_id": 1, "guid": fmt.Sprintf("synthetic-%d", id),
				"text": "SYNTHETIC PRIVATE BODY", "is_from_me": false, "created_at": time.Now().UTC().Format(time.RFC3339)})
			if err := s.Apply([]replica.Record{{Kind: "message", Key: fmt.Sprintf("1:%d", id), Data: data}}, -1, 0); err != nil {
				w.WriteHeader(500)
				return
			}
			respond(w, 200, map[string]any{"ok": true})
			return
		}
		if r.URL.Path == "/fixture/drop" {
			mu.Lock()
			if currentCancel != nil {
				currentCancel()
			}
			mu.Unlock()
			respond(w, 200, map[string]any{"ok": true})
			return
		}
		if r.URL.Path == "/fixture/mode" {
			mu.Lock()
			mode = r.URL.Query().Get("value")
			mu.Unlock()
			respond(w, 200, map[string]any{"ok": true})
			return
		}
		if r.URL.Path == "/v2/events" {
			mu.Lock()
			selected := mode
			connections++
			mu.Unlock()
			switch selected {
			case "auth":
				w.WriteHeader(401)
				return
			case "missing":
				w.WriteHeader(404)
				return
			case "redirect":
				http.Redirect(w, r, "/fixture/change", 302)
				return
			case "wrongtype":
				w.Header().Set("Content-Type", "application/json")
				fmt.Fprint(w, "event: updates\ndata: {}\n\n")
				return
			}
			ctx, cancel := context.WithCancel(r.Context())
			defer cancel()
			mu.Lock()
			currentCancel = cancel
			mu.Unlock()
			h.ServeHTTP(w, r.WithContext(ctx))
			return
		}
		h.ServeHTTP(w, r)
	}))
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, probe, filepath.Join(t.TempDir(), "client.sqlite"), server.URL)
	output, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("fixture client: %v\n%s", err, output)
	}
	mu.Lock()
	observed := connections
	mu.Unlock()
	if observed < 2 {
		t.Fatal("reconnection not exercised")
	}
	t.Logf("synthetic events client passed (%d connections): %s", observed, output)
}
