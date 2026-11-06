package api

import (
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"mymessages/server/internal/replica"
)

func TestReplicaRoutesAndSendingGate(t *testing.T) {
	store, err := replica.Open(filepath.Join(t.TempDir(), "server.sqlite"), "fixture")
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	err = store.Apply([]replica.Record{{Kind: "chat", Key: "1", Data: json.RawMessage(`{"id":1,"guid":"iMessage;+;fixture"}`)}}, 0, 1)
	if err != nil {
		t.Fatal(err)
	}
	fake := &fakeCaller{}
	disabled := NewReplica(fake, testToken, time.Second, store, false)
	if w := request(disabled, "POST", "/v2/operations", testToken); w.Code != 403 {
		t.Fatal(w.Code)
	}
	if w := request(disabled, "GET", "/v2/snapshot", ""); w.Code != 401 {
		t.Fatal(w.Code)
	}
	if w := request(disabled, "GET", "/v2/snapshot", testToken); w.Code != 200 {
		t.Fatal(w.Code, w.Body)
	}
	if w := request(disabled, "GET", "/v2/sync?generation=wrong&cursor=0", testToken); w.Code != 410 {
		t.Fatal(w.Code)
	}
	enabled := NewReplica(fake, testToken, time.Second, store, true)
	body := `{"id":"0123456789abcdef0123456789abcdef","generation":"` + store.Generation() + `","chat":"iMessage;+;fixture","text":"synthetic only"}`
	post := func(body string) int {
		r := httptest.NewRequest("POST", "/v2/operations", strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+testToken)
		w := httptest.NewRecorder()
		enabled.ServeHTTP(w, r)
		return w.Code
	}
	if code := post(body); code != 200 {
		t.Fatal(code)
	}
	if code := post(body); code != 200 {
		t.Fatal("lost-response resubmit", code)
	}
	if code := post(strings.Replace(body, "synthetic only", "different", 1)); code != 409 {
		t.Fatal(code)
	}
	if code := post(body + ` {}`); code != 400 {
		t.Fatal(code)
	}
	if fake.calls != 0 {
		t.Fatal("HTTP submission must not dispatch upstream")
	}
}
