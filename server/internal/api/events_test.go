package api

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"mymessages/server/internal/replica"
)

func eventFixture(t *testing.T) (*replica.Store, *Handler, *httptest.Server) {
	t.Helper()
	s, err := replica.Open(filepath.Join(t.TempDir(), "events.sqlite"), "synthetic-events")
	if err != nil {
		t.Fatal(err)
	}
	h := NewReplica(nil, testToken, time.Second, s, false)
	server := httptest.NewUnstartedServer(h)
	// Deliberately shorter than our idle interval: events must override it.
	server.Config.WriteTimeout = 50 * time.Millisecond
	server.Start()
	t.Cleanup(func() { server.Close(); s.Close() })
	return s, h, server
}
func openEvents(t *testing.T, server *httptest.Server) (*http.Response, context.CancelFunc) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	r, _ := http.NewRequestWithContext(ctx, "GET", server.URL+"/v2/events", nil)
	r.Header.Set("Authorization", "Bearer "+testToken)
	response, err := server.Client().Do(r)
	if err != nil {
		cancel()
		t.Fatal(err)
	}
	t.Cleanup(func() { cancel(); response.Body.Close() })
	return response, cancel
}
func readEvent(reader *bufio.Reader) (string, error) {
	var event strings.Builder
	for {
		line, err := reader.ReadString('\n')
		if err != nil {
			return "", err
		}
		event.WriteString(line)
		if line == "\n" {
			return event.String(), nil
		}
	}
}
func TestEventsFanoutNoopAndCancellation(t *testing.T) {
	s, h, server := eventFixture(t)
	one, cancel := openEvents(t, server)
	two, cancelTwo := openEvents(t, server)
	if one.StatusCode != 200 || !strings.HasPrefix(one.Header.Get("Content-Type"), "text/event-stream") ||
		one.Header.Get("Cache-Control") != "no-store" || one.Header.Get("X-Accel-Buffering") != "no" {
		t.Fatal(one.Header)
	}
	r1, r2 := bufio.NewReader(one.Body), bufio.NewReader(two.Body)
	const hint = "event: updates\ndata: {}\n\n"
	for _, reader := range []*bufio.Reader{r1, r2} {
		if text, err := readEvent(reader); err != nil || text != hint {
			t.Fatalf("initial: %q %v", text, err)
		}
	}
	got := make(chan string, 1)
	go func() { text, _ := readEvent(r1); got <- text }()
	if err := s.Apply(nil, -1, 0); err != nil {
		t.Fatal(err)
	}
	select {
	case text := <-got:
		t.Fatalf("no-op hint: %q", text)
	case <-time.After(350 * time.Millisecond):
	}
	r := replica.Record{Kind: "chat", Key: "1", Data: json.RawMessage(`{"id":1,"name":"Synthetic"}`)}
	if err := s.Apply([]replica.Record{r}, -1, 0); err != nil {
		t.Fatal(err)
	}
	select {
	case text := <-got:
		if text != hint {
			t.Fatalf("hint: %q", text)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("missed commit")
	}
	if text, err := readEvent(r2); err != nil || text != hint {
		t.Fatalf("fanout: %q %v", text, err)
	}
	cancel()
	cancelTwo()
	deadline := time.Now().Add(time.Second)
	for h.streams.Load() != 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if h.streams.Load() != 0 {
		t.Fatal("cancelled subscribers retained")
	}
}
func TestEventsSecurityAndLimit(t *testing.T) {
	_, h, server := eventFixture(t)
	for _, tc := range []struct {
		method, path, token, origin, body string
		status                            int
	}{
		{"GET", "/v2/events", "", "", "", 401},
		{"GET", "/v2/events", testToken, "https://example.com", "", 403},
		{"GET", "/v2/events?token=secret", testToken, "", "", 400},
		{"GET", "/v2/events", testToken, "", "{}", 400},
		{"POST", "/v2/events", testToken, "", "", 405},
	} {
		r, _ := http.NewRequest(tc.method, server.URL+tc.path, strings.NewReader(tc.body))
		r.Header.Set("Authorization", "Bearer "+tc.token)
		r.Header.Set("Origin", tc.origin)
		response, err := server.Client().Do(r)
		if err != nil {
			t.Fatal(err)
		}
		io.Copy(io.Discard, response.Body)
		response.Body.Close()
		if response.StatusCode != tc.status {
			t.Fatalf("%+v: %d", tc, response.StatusCode)
		}
	}
	var cancels []context.CancelFunc
	for range maxEventStreams {
		response, cancel := openEvents(t, server)
		if response.StatusCode != 200 {
			t.Fatal(response.StatusCode)
		}
		cancels = append(cancels, cancel)
	}
	response, cancel := openEvents(t, server)
	cancel()
	if response.StatusCode != 503 || response.Header.Get("Retry-After") != "60" {
		t.Fatal(response.StatusCode)
	}
	for _, cancel := range cancels {
		cancel()
	}
	deadline := time.Now().Add(time.Second)
	for h.streams.Load() != 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if h.streams.Load() != 0 {
		t.Fatal("stream limit leaked")
	}
}
