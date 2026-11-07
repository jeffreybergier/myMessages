// Package api exposes authenticated read-only source access and an optional
// durable replication/outbox API. Operation acceptance never dispatches inline.
package api

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"mymessages/server/internal/imsg"
	"mymessages/server/internal/replica"
)

type Caller interface {
	Call(context.Context, string, any) (json.RawMessage, error)
}

type Handler struct {
	client  Caller
	token   [sha256.Size]byte
	timeout time.Duration
	store   *replica.Store
	sending bool
	streams atomic.Int32
}

// New stores only a token digest. The token must already have been validated by
// the service's configuration loader. Every route requires authentication.
func New(client Caller, token string, timeout time.Duration) *Handler {
	return &Handler{client: client, token: sha256.Sum256([]byte(token)), timeout: timeout}
}

// Status is intentionally redacted: no database paths, accounts, or upstream
// error text. A ready database is not proof of sending or LaunchAgent access.
type Status struct {
	IMSGVersion   string `json:"imsg_version"`
	DatabaseReady bool   `json:"database_ready"`
	BridgeReady   bool   `json:"bridge_ready"`
	ReadOnly      bool   `json:"read_only"`
	AccessPath    string `json:"access_path"`
}

func Probe(ctx context.Context, client Caller) (Status, error) {
	raw, err := client.Call(ctx, "initialize", map[string]any{"protocol_version": 1})
	if err != nil {
		return Status{}, err
	}
	var result struct {
		Version  string `json:"version"`
		Database struct {
			Ready bool `json:"ready"`
		} `json:"database"`
		Bridge struct {
			Ready bool `json:"ready"`
		} `json:"bridge"`
	}
	if json.Unmarshal(raw, &result) != nil || result.Version == "" {
		return Status{}, imsg.ErrUnavailable
	}
	return Status{result.Version, result.Database.Ready, result.Bridge.Ready, true, "imsg rpc"}, nil
}

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	values := r.Header.Values("Authorization")
	if len(values) != 1 || !strings.HasPrefix(values[0], "Bearer ") {
		unauthorized(w)
		return
	}
	digest := sha256.Sum256([]byte(strings.TrimPrefix(values[0], "Bearer ")))
	if subtle.ConstantTimeCompare(digest[:], h.token[:]) != 1 {
		unauthorized(w)
		return
	}
	// Native clients and curl need no cross-origin browser access. Do not add
	// CORS headers or accept a browser Origin in this local-only PoC.
	if r.Header.Get("Origin") != "" {
		fail(w, http.StatusForbidden, "browser_origin_not_allowed")
		return
	}
	if strings.HasPrefix(r.URL.Path, "/v2/") && h.store != nil {
		h.serveReplica(w, r)
		return
	}
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", http.MethodGet)
		fail(w, http.StatusMethodNotAllowed, "read_only")
		return
	}
	if r.ContentLength != 0 || len(r.TransferEncoding) != 0 {
		fail(w, http.StatusBadRequest, "request_body_not_allowed")
		return
	}
	query, err := url.ParseQuery(r.URL.RawQuery)
	if err != nil {
		fail(w, http.StatusBadRequest, "invalid_query")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), h.timeout)
	defer cancel()

	if r.URL.Path == "/v1/status" {
		if !only(query) {
			fail(w, http.StatusBadRequest, "invalid_query")
			return
		}
		status, err := Probe(ctx, h.client)
		if err != nil {
			upstreamError(w, err)
			return
		}
		code := http.StatusOK
		if !status.DatabaseReady {
			code = http.StatusServiceUnavailable
		}
		respond(w, code, status)
		return
	}

	var method string
	params := map[string]any{}
	switch {
	case r.URL.Path == "/v1/chats":
		if !only(query, "limit") {
			fail(w, http.StatusBadRequest, "invalid_query")
			return
		}
		limit, ok := number(query, "limit", 20, 1, 100)
		if !ok {
			fail(w, http.StatusBadRequest, "invalid_limit")
			return
		}
		method, params["limit"] = "chats.list", limit
	case r.URL.Path == "/v1/messages/after":
		if !only(query, "since_rowid", "chat_id", "limit") || !query.Has("since_rowid") {
			fail(w, http.StatusBadRequest, "invalid_query")
			return
		}
		since, ok := number(query, "since_rowid", 0, 0, 1<<63-1)
		if !ok {
			fail(w, http.StatusBadRequest, "invalid_since_rowid")
			return
		}
		limit, ok := number(query, "limit", 100, 1, 500)
		if !ok {
			fail(w, http.StatusBadRequest, "invalid_limit")
			return
		}
		if query.Has("chat_id") {
			chatID, ok := number(query, "chat_id", 0, 1, 1<<63-1)
			if !ok {
				fail(w, http.StatusBadRequest, "invalid_chat_id")
				return
			}
			params["chat_id"] = chatID
		}
		method = "messages.after"
		params["since_rowid"], params["limit"] = since, limit
		params["attachments"] = false
	default:
		parts := strings.Split(r.URL.Path, "/")
		if len(parts) != 5 || parts[1] != "v1" || parts[2] != "chats" || parts[4] != "messages" {
			fail(w, http.StatusNotFound, "not_found")
			return
		}
		if !only(query, "limit") {
			fail(w, http.StatusBadRequest, "invalid_query")
			return
		}
		chatID, ok := integer(parts[3], 1, 1<<63-1)
		if !ok {
			fail(w, http.StatusBadRequest, "invalid_chat_id")
			return
		}
		limit, ok := number(query, "limit", 20, 1, 100)
		if !ok {
			fail(w, http.StatusBadRequest, "invalid_limit")
			return
		}
		method = "messages.history"
		params["chat_id"], params["limit"] = chatID, limit
		params["attachments"] = false
	}
	result, err := h.client.Call(ctx, method, params)
	if err != nil {
		upstreamError(w, err)
		return
	}
	respond(w, http.StatusOK, result)
}

func only(query url.Values, allowed ...string) bool {
	for key, values := range query {
		if len(values) != 1 {
			return false
		}
		found := false
		for _, name := range allowed {
			found = found || key == name
		}
		if !found {
			return false
		}
	}
	return true
}

func number(query url.Values, key string, fallback, min, max int64) (int64, bool) {
	if !query.Has(key) {
		return fallback, true
	}
	return integer(query.Get(key), min, max)
}

func integer(s string, min, max int64) (int64, bool) {
	if s == "" {
		return 0, false
	}
	for _, ch := range s {
		if ch < '0' || ch > '9' {
			return 0, false
		}
	}
	n, err := strconv.ParseInt(s, 10, 64)
	return n, err == nil && n >= min && n <= max
}

func unauthorized(w http.ResponseWriter) {
	w.Header().Set("WWW-Authenticate", `Bearer realm="myMessages"`)
	fail(w, http.StatusUnauthorized, "unauthorized")
}

func upstreamError(w http.ResponseWriter, err error) {
	if errors.Is(err, context.DeadlineExceeded) {
		fail(w, http.StatusGatewayTimeout, "imsg_timeout")
		return
	}
	var rpc *imsg.RPCError
	if errors.As(err, &rpc) {
		if rpc.Code == -32002 {
			fail(w, http.StatusServiceUnavailable, "imsg_database_unavailable")
			return
		}
		if rpc.Code == -32602 {
			fail(w, http.StatusBadRequest, "imsg_invalid_parameters")
			return
		}
	}
	fail(w, http.StatusBadGateway, "imsg_unavailable")
}

func fail(w http.ResponseWriter, status int, code string) {
	respond(w, status, map[string]string{"error": code})
}

func respond(w http.ResponseWriter, status int, body any) {
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}
