package api

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"mymessages/server/internal/replica"
)

func NewReplica(client Caller, token string, timeout time.Duration, store *replica.Store, sending bool) *Handler {
	h := New(client, token, timeout)
	h.store = store
	h.sending = sending
	return h
}
func (h *Handler) serveReplica(w http.ResponseWriter, r *http.Request) {
	q, queryError := url.ParseQuery(r.URL.RawQuery)
	if queryError != nil {
		fail(w, 400, "invalid_query")
		return
	}
	reply := func(value any, err error) {
		if err == nil {
			respond(w, 200, value)
			return
		}
		switch {
		case errors.Is(err, replica.ErrReset):
			fail(w, 410, "snapshot_required")
		case errors.Is(err, replica.ErrConflict):
			fail(w, 409, "identity_conflict")
		case errors.Is(err, replica.ErrMediaUnavailable):
			fail(w, 404, "attachment_bytes_unavailable")
		case errors.Is(err, replica.ErrInvalid):
			fail(w, 400, "invalid_record")
		case errors.Is(err, sql.ErrNoRows):
			fail(w, 404, "not_found")
		default:
			fail(w, 503, "store_unavailable")
		}
	}
	if r.Method == http.MethodPost && r.URL.Path == "/v2/operations" {
		if !h.sending {
			fail(w, 403, "sending_disabled")
			return
		}
		if r.URL.RawQuery != "" {
			fail(w, 400, "invalid_query")
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 131072)
		dec := json.NewDecoder(r.Body)
		dec.DisallowUnknownFields()
		var request struct {
			ID         string `json:"id"`
			Generation string `json:"generation"`
			Chat       string `json:"chat"`
			Text       string `json:"text"`
		}
		if dec.Decode(&request) != nil {
			fail(w, 400, "invalid_operation")
			return
		}
		var trailing any
		if dec.Decode(&trailing) != io.EOF {
			fail(w, 400, "invalid_operation")
			return
		}
		o, err := h.store.Submit(replica.Operation{ID: request.ID, Generation: request.Generation, Chat: request.Chat, Text: request.Text})
		reply(o, err)
		return
	}
	if r.Method != http.MethodGet {
		fail(w, 405, "method_not_allowed")
		return
	}
	if r.ContentLength != 0 || len(r.TransferEncoding) != 0 {
		fail(w, 400, "request_body_not_allowed")
		return
	}
	switch r.URL.Path {
	case "/v2/events":
		if !only(q) {
			fail(w, 400, "invalid_query")
			return
		}
		h.serveEvents(w, r)
	case "/v2/status":
		if !only(q) {
			fail(w, 400, "invalid_query")
			return
		}
		health, err := h.store.Health()
		if err != nil {
			reply(nil, err)
			return
		}
		respond(w, 200, map[string]any{"generation": h.store.Generation(), "sending_enabled": h.sending, "protocol": 2, "server_time": time.Now().UTC().Format(time.RFC3339), "upstream": health})
	case "/v2/snapshot":
		if !only(q, "token", "offset") {
			fail(w, 400, "invalid_query")
			return
		}
		offset, ok := number(q, "offset", 0, 0, 9007199254740991)
		if !ok {
			fail(w, 400, "invalid_offset")
			return
		}
		b, err := h.store.Snapshot(q.Get("token"), offset)
		reply(b, err)
	case "/v2/sync":
		if !only(q, "generation", "cursor", "wait") {
			fail(w, 400, "invalid_query")
			return
		}
		cursor, ok := number(q, "cursor", 0, 0, 9007199254740991)
		if !ok {
			fail(w, 400, "invalid_cursor")
			return
		}
		wait, ok := number(q, "wait", 0, 0, 10)
		if !ok {
			fail(w, 400, "invalid_wait")
			return
		}
		if wait == 0 {
			b, err := h.store.Changes(q.Get("generation"), cursor)
			reply(b, err)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), time.Duration(wait)*time.Second)
		defer cancel()
		b, err := h.store.Wait(ctx, q.Get("generation"), cursor)
		reply(b, err)
	default:
		if strings.HasPrefix(r.URL.Path, "/v2/media/") && only(q) {
			parts := strings.Split(strings.TrimPrefix(r.URL.Path, "/v2/media/"), "/")
			if len(parts) != 2 {
				fail(w, 400, "invalid_media_id")
				return
			}
			data, err := h.store.Media(parts[0], parts[1])
			if err != nil {
				reply(nil, err)
				return
			}
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Content-Disposition", "attachment; filename=attachment.bin")
			if parts[1] == "preview" {
				w.Header().Set("Content-Type", "image/jpeg")
				w.Header().Set("Content-Disposition", "inline; filename=preview.jpg")
			}
			w.WriteHeader(200)
			_, _ = w.Write(data)
			return
		}
		if strings.HasPrefix(r.URL.Path, "/v2/operations/") && only(q) {
			o, err := h.store.Operation(strings.TrimPrefix(r.URL.Path, "/v2/operations/"))
			reply(o, err)
			return
		}
		fail(w, 404, "not_found")
	}
}
