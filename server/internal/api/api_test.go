package api

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"mymessages/server/internal/imsg"
)

const testToken = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

type fakeCaller struct {
	calls  int
	method string
	params any
	result json.RawMessage
	err    error
}

func (f *fakeCaller) Call(ctx context.Context, method string, params any) (json.RawMessage, error) {
	f.calls++
	f.method, f.params = method, params
	if _, ok := ctx.Deadline(); !ok {
		panic("missing deadline")
	}
	return f.result, f.err
}

func request(h http.Handler, method, path, token string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, nil)
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func TestAuthenticationBeforeCLI(t *testing.T) {
	for _, token := range []string{"", "wrong", testToken + "x"} {
		f := &fakeCaller{}
		w := request(New(f, testToken, time.Second), "GET", "/v1/chats", token)
		if w.Code != 401 || f.calls != 0 || w.Header().Get("WWW-Authenticate") == "" {
			t.Fatalf("bad authentication response: %d calls=%d", w.Code, f.calls)
		}
		if w.Header().Get("Cache-Control") != "no-store" {
			t.Fatal("missing no-store")
		}
	}
}

func TestRoutesAndParameters(t *testing.T) {
	tests := []struct {
		path   string
		method string
		params string
	}{
		{"/v1/chats", "chats.list", `{"limit":20}`},
		{"/v1/chats?limit=1", "chats.list", `{"limit":1}`},
		{"/v1/chats/129/messages?limit=3", "messages.history", `{"chat_id":129,"limit":3,"attachments":false}`},
		{"/v1/messages/after?since_rowid=0", "messages.after", `{"since_rowid":0,"limit":100,"attachments":false}`},
		{"/v1/messages/after?since_rowid=10&limit=500&chat_id=129", "messages.after", `{"since_rowid":10,"limit":500,"chat_id":129,"attachments":false}`},
	}
	for _, tt := range tests {
		t.Run(tt.path, func(t *testing.T) {
			f := &fakeCaller{result: json.RawMessage(`{"messages":[],"next_rowid":10,"has_more":false}`)}
			w := request(New(f, testToken, time.Second), "GET", tt.path, testToken)
			if w.Code != 200 || f.method != tt.method || f.calls != 1 {
				t.Fatalf("response=%d method=%s calls=%d", w.Code, f.method, f.calls)
			}
			actual, _ := json.Marshal(f.params)
			var expected any
			_ = json.Unmarshal([]byte(tt.params), &expected)
			want, _ := json.Marshal(expected)
			if string(actual) != string(want) {
				t.Fatalf("params=%s want=%s", actual, want)
			}
		})
	}
}

func TestRejectInvalidRequestsBeforeCLI(t *testing.T) {
	tests := []struct {
		method string
		path   string
		status int
	}{
		{"POST", "/v1/messages", 405},
		{"DELETE", "/v1/chats/1", 405},
		{"GET", "/rpc", 404},
		{"GET", "/v1/chats?limit=0", 400},
		{"GET", "/v1/chats?limit=101", 400},
		{"GET", "/v1/chats?limit=", 400},
		{"GET", "/v1/chats?limit=1&limit=2", 400},
		{"GET", "/v1/chats?limit=-1", 400},
		{"GET", "/v1/chats?limit=%2B1", 400},
		{"GET", "/v1/chats?db=/tmp/other.db", 400},
		{"GET", "/v1/chats?limit=%ff", 400},
		{"GET", "/v1/chats?limit=1;ignored=2", 400},
		{"GET", "/v1/chats/0/messages", 400},
		{"GET", "/v1/chats/nope/messages", 400},
		{"GET", "/v1/chats/1/messages?attachments=true", 400},
		{"GET", "/v1/messages/after", 400},
		{"GET", "/v1/messages/after?since_rowid=-1", 400},
		{"GET", "/v1/messages/after?since_rowid=9223372036854775808", 400},
		{"GET", "/v1/messages/after?since_rowid=0&chat_id=0", 400},
		{"GET", "/v1/messages/after?since_rowid=0&limit=501", 400},
		{"GET", "/v1/status?db=anything", 400},
	}
	for _, tt := range tests {
		t.Run(tt.method+tt.path, func(t *testing.T) {
			f := &fakeCaller{}
			w := request(New(f, testToken, time.Second), tt.method, tt.path, testToken)
			if w.Code != tt.status || f.calls != 0 {
				t.Fatalf("status=%d calls=%d", w.Code, f.calls)
			}
		})
	}
}

func TestOriginDuplicateAuthAndBodyRejected(t *testing.T) {
	for _, kind := range []string{"origin", "auth", "body"} {
		t.Run(kind, func(t *testing.T) {
			f := &fakeCaller{}
			r := httptest.NewRequest("GET", "/v1/chats", nil)
			r.Header.Set("Authorization", "Bearer "+testToken)
			want := 403
			switch kind {
			case "origin":
				r.Header.Set("Origin", "https://untrusted.example")
			case "auth":
				r.Header.Add("Authorization", "Bearer "+testToken)
				want = 401
			case "body":
				r.ContentLength = 10
				want = 400
			}
			w := httptest.NewRecorder()
			New(f, testToken, time.Second).ServeHTTP(w, r)
			if w.Code != want || f.calls != 0 {
				t.Fatalf("status=%d calls=%d", w.Code, f.calls)
			}
		})
	}
}

func TestStatusRedactsUpstreamDetails(t *testing.T) {
	for _, ready := range []bool{true, false} {
		raw, _ := json.Marshal(map[string]any{"version": "test", "database": map[string]any{
			"ready": ready, "path": "/Users/private/Library/Messages/chat.db", "error": "private details"},
			"bridge": map[string]any{"ready": false, "error": "private details"}})
		f := &fakeCaller{result: raw}
		w := request(New(f, testToken, time.Second), "GET", "/v1/status", testToken)
		want := 200
		if !ready {
			want = 503
		}
		if w.Code != want || strings.Contains(w.Body.String(), "private") {
			t.Fatalf("unexpected status response: %s", w.Body.String())
		}
	}
}

func TestUpstreamErrorsAreRedacted(t *testing.T) {
	tests := []struct {
		err    error
		status int
	}{
		{context.DeadlineExceeded, 504},
		{&imsg.RPCError{Code: -32002}, 503},
		{&imsg.RPCError{Code: -32602}, 400},
		{&imsg.RPCError{Code: -32000}, 502},
		{errors.New("private message and token"), 502},
	}
	for _, tt := range tests {
		f := &fakeCaller{err: tt.err}
		w := request(New(f, testToken, time.Second), "GET", "/v1/chats", testToken)
		if w.Code != tt.status || strings.Contains(w.Body.String(), "private") {
			t.Fatalf("unexpected error response: %d %s", w.Code, w.Body.String())
		}
	}
}
