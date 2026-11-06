package replica

import (
	"bytes"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"path/filepath"
	"strings"
	"testing"
)

func TestStoredRichRecordMigration(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy.sqlite")
	s, e := Open(path, "fake")
	if e != nil {
		t.Fatal(e)
	}
	records := []Record{{Kind: "chat", Key: "1", Data: json.RawMessage(`{"id":1,"guid":"iMessage;+;fixture","participants":["synthetic@example.invalid"]}`)},
		{Kind: "message", Key: "1:2", Data: json.RawMessage(`{"id":2,"chat_id":1,"guid":"old","attachments":[{"filename":"/private/never-open.png","mime_type":"image/png","total_bytes":10}]}`)}}
	if e = s.Apply(records, 0, 5); e != nil {
		t.Fatal(e)
	}
	if _, e = s.db.Exec("DELETE FROM meta WHERE key='rich_schema'"); e != nil {
		t.Fatal(e)
	}
	s.Close()
	s, e = Open(path, "fake")
	if e != nil {
		t.Fatal(e)
	}
	first, e := s.Snapshot("", 0)
	if e != nil {
		t.Fatal(e)
	}
	raw, _ := json.Marshal(first.Records)
	if strings.Contains(string(raw), "/private/") || !strings.Contains(string(raw), "byte_transport_unavailable") {
		t.Fatal(string(raw))
	}
	// Simulate interruption after a committed migration batch: replay must retain IDs.
	if _, e = s.db.Exec("DELETE FROM meta WHERE key='rich_schema'"); e != nil {
		t.Fatal(e)
	}
	s.Close()
	s, e = Open(path, "fake")
	if e != nil {
		t.Fatal(e)
	}
	defer s.Close()
	second, e := s.Snapshot("", 0)
	if e != nil {
		t.Fatal(e)
	}
	again, _ := json.Marshal(second.Records)
	if !bytes.Equal(raw, again) {
		t.Fatalf("migration was not idempotent: %s / %s", raw, again)
	}
	cursor, e := s.SourceCursor()
	if e != nil || cursor != 5 {
		t.Fatal(cursor, e)
	}
}
func TestMediaNormalizationPreviewAndTombstone(t *testing.T) {
	s := openTest(t)
	c, e := normalize("chat", json.RawMessage(`{"id":42,"guid":"iMessage;+;fixture","participants":["person@example.invalid"]}`))
	if e != nil {
		t.Fatal(e)
	}
	m, e := normalize("message", json.RawMessage(`{"id":900,"chat_id":42,"guid":"fixture-message","text":"Synthetic","attachments":[{"filename":"/private/synthetic/source.png","transfer_name":"../picture.png","mime_type":"image/png","total_bytes":100,"missing":false}],"reactions":[{"sender":"person@example.invalid","type":"love","private_path":"do not expose"}]}`))
	if e != nil {
		t.Fatal(e)
	}
	if e = s.importSource([]Record{c, m}, 0, 900); e != nil {
		t.Fatal(e)
	}
	snapshot, e := s.Snapshot("", 0)
	if e != nil {
		t.Fatal(e)
	}
	var attachment Attachment
	var messageKey string
	for _, r := range snapshot.Records {
		if strings.Contains(string(r.Data), "/private/") || strings.Contains(string(r.Data), "private_path") {
			t.Fatal("source path leaked")
		}
		if r.Kind == "message" {
			var record struct {
				Attachments []Attachment `json:"attachments"`
			}
			if e = json.Unmarshal(r.Data, &record); e != nil || len(record.Attachments) != 1 {
				t.Fatal(e)
			}
			attachment = record.Attachments[0]
			messageKey = r.Key
		}
	}
	if len(attachment.ID) != 64 || attachment.Name != "picture.png" || attachment.Availability != "byte_transport_unavailable" {
		t.Fatal(attachment)
	}
	if _, e = s.Media(attachment.ID, "original"); !errors.Is(e, ErrMediaUnavailable) {
		t.Fatal(e)
	}
	var original bytes.Buffer
	if e = png.Encode(&original, image.NewRGBA(image.Rect(0, 0, 1024, 600))); e != nil {
		t.Fatal(e)
	}
	if e = s.ImportMedia(attachment.ID, bytes.NewReader(original.Bytes())); e != nil {
		t.Fatal(e)
	}
	got, e := s.Media(attachment.ID, "original")
	if e != nil || !bytes.Equal(got, original.Bytes()) {
		t.Fatal("original changed", e)
	}
	preview, e := s.Media(attachment.ID, "preview")
	if e != nil {
		t.Fatal(e)
	}
	config, kind, e := image.DecodeConfig(bytes.NewReader(preview))
	if e != nil || kind != "jpeg" || config.Width > 512 || config.Height > 512 {
		t.Fatal(config, kind, e)
	}
	changes, e := s.Changes(s.Generation(), snapshot.Cursor)
	if e != nil || len(changes.Changes) != 1 || !strings.Contains(string(changes.Changes[0].Data), `"preview_available":true`) {
		t.Fatal(changes, e)
	}
	if e = s.Apply([]Record{{Kind: "message", Key: messageKey, Deleted: true}}, -1, 0); e != nil {
		t.Fatal(e)
	}
	if _, e = s.Media(attachment.ID, "original"); !errors.Is(e, ErrMediaUnavailable) {
		t.Fatal("tombstone did not revoke media", e)
	}
	if _, e = s.Media("../../private/file", "original"); !errors.Is(e, ErrInvalid) {
		t.Fatal(e)
	}
}
