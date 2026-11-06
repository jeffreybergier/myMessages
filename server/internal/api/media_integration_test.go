package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"mymessages/server/internal/replica"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

type mediaFixture struct{}

func (mediaFixture) Call(_ context.Context, method string, _ any) (json.RawMessage, error) {
	switch method {
	case "chats.list":
		return json.RawMessage(`{"chats":[{"id":42,"name":"Synthetic media"}]}`), nil
	case "chats.get":
		return json.RawMessage(`{"id":42,"guid":"iMessage;+;fixture","participants":["synthetic@example.invalid"]}`), nil
	case "messages.after":
		return json.RawMessage(`{"messages":[{"id":900,"chat_id":42,"guid":"synthetic-image","text":"Synthetic only","attachments":[{"filename":"/never-open-this/synthetic.png","mime_type":"image/png","total_bytes":100}]}],"next_rowid":900,"has_more":false}`), nil
	case "messages.history":
		return json.RawMessage(`{"messages":[{"id":900,"chat_id":42,"guid":"synthetic-image","text":"Synthetic only","attachments":[{"filename":"/never-open-this/synthetic.png","mime_type":"image/png","total_bytes":100}]}]}`), nil
	}
	return nil, errors.New("fake-only fixture: method forbidden")
}
func TestPortableMediaIntegration(t *testing.T) {
	probe := os.Getenv("MYMESSAGES_MEDIA_PROBE")
	if probe == "" {
		t.Skip("run tests/run_core.py to compile the portable probe")
	}
	directory := t.TempDir()
	s, e := replica.Open(filepath.Join(directory, "server.sqlite"), "synthetic")
	if e != nil {
		t.Fatal(e)
	}
	defer s.Close()
	if e = s.Ingest(context.Background(), mediaFixture{}); e != nil {
		t.Fatal(e)
	}
	snapshot, e := s.Snapshot("", 0)
	if e != nil {
		t.Fatal(e)
	}
	var id string
	for _, r := range snapshot.Records {
		if r.Kind == "message" {
			var m struct {
				Attachments []replica.Attachment `json:"attachments"`
			}
			if e = json.Unmarshal(r.Data, &m); e != nil || len(m.Attachments) != 1 {
				t.Fatal(e)
			}
			id = m.Attachments[0].ID
		}
	}
	var asset bytes.Buffer
	if e = png.Encode(&asset, image.NewRGBA(image.Rect(0, 0, 48, 32))); e != nil {
		t.Fatal(e)
	}
	if e = s.ImportMedia(id, bytes.NewReader(asset.Bytes())); e != nil {
		t.Fatal(e)
	}
	handler := NewReplica(mediaFixture{}, testToken, time.Second, s, false)
	mediaURL := "/v2/media/" + id + "/original"
	if w := request(handler, "GET", mediaURL, ""); w.Code != 401 {
		t.Fatal("unauthorized media", w.Code)
	}
	if w := request(handler, "GET", mediaURL, testToken); w.Code != 200 || !bytes.Equal(w.Body.Bytes(), asset.Bytes()) {
		t.Fatal("original route", w.Code)
	}
	server := httptest.NewServer(handler)
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	output, e := exec.CommandContext(ctx, probe, filepath.Join(directory, "client.sqlite"), server.URL).CombinedOutput()
	if e != nil {
		t.Fatalf("portable media fixture: %v\n%s", e, output)
	}
	t.Log(string(output))
}
