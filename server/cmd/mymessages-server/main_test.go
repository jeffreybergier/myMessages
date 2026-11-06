package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestLoopbackOnly(t *testing.T) {
	for _, address := range []string{"127.0.0.1:8098", "127.0.0.1:0", "[::1]:8098"} {
		if err := loopbackAddress(address); err != nil {
			t.Errorf("%s: %v", address, err)
		}
	}
	for _, address := range []string{":8098", "0.0.0.0:8098", "[::]:8098", "192.168.1.2:8098", "100.64.0.1:8098", "localhost:8098", "127.0.0.1:99999"} {
		if err := loopbackAddress(address); err == nil {
			t.Errorf("accepted nonliteral/nonloopback/invalid address %s", address)
		}
	}
}

func TestTokenCreationAndPermissions(t *testing.T) {
	path := filepath.Join(t.TempDir(), "private", "token")
	if err := createToken(path); err != nil {
		t.Fatal(err)
	}
	token, err := readToken(path)
	if err != nil || len(token) != 64 {
		t.Fatalf("token read failed: %v", err)
	}
	if err := createToken(path); err == nil {
		t.Fatal("overwrote existing token")
	}
	if err := os.Chmod(path, 0644); err != nil {
		t.Fatal(err)
	}
	if _, err := readToken(path); err == nil {
		t.Fatal("accepted world-readable token")
	}
}

func TestInvalidTokens(t *testing.T) {
	path := filepath.Join(t.TempDir(), "token")
	for _, value := range []string{"", "short", strings.Repeat("z", 64), strings.Repeat("a", 129)} {
		if err := os.WriteFile(path, []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := readToken(path); err == nil {
			t.Fatal("accepted invalid token")
		}
	}
	for _, path := range []string{"", "/nonexistent/token", t.TempDir()} {
		if _, err := readToken(path); err == nil {
			t.Fatal("accepted missing or non-file token")
		}
	}
}

type checkCaller struct {
	ready bool
}

func (c checkCaller) Call(_ context.Context, method string, _ any) (json.RawMessage, error) {
	if method == "initialize" {
		raw, _ := json.Marshal(map[string]any{"version": "test", "database": map[string]bool{"ready": c.ready}})
		return raw, nil
	}
	return json.RawMessage(`{"chats":[{"id":1,"name":"PRIVATE NAME"}]}`), nil
}

func TestCheckReportsCountsNotContents(t *testing.T) {
	var out bytes.Buffer
	if err := checkAccess(checkCaller{true}, time.Second, &out); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out.String(), "PRIVATE") || !strings.Contains(out.String(), `"chat_list_verified":true`) {
		t.Fatalf("unsafe or incomplete output: %s", out.String())
	}
	out.Reset()
	if err := checkAccess(checkCaller{false}, time.Second, &out); err == nil || !strings.Contains(out.String(), `"check_error":"database_unavailable"`) {
		t.Fatal("failed permission check did not report its redacted reason")
	}
}

func TestInitTokenCommandDoesNotLaunchCLI(t *testing.T) {
	var out, errs bytes.Buffer
	path := filepath.Join(t.TempDir(), "token")
	if err := run([]string{"--init-token", path, "--imsg", "/nonexistent/imsg"}, &out, &errs); err != nil {
		t.Fatal(err)
	}
	token, err := readToken(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(out.String(), token) || strings.Contains(errs.String(), token) {
		t.Fatal("printed secret token")
	}
}
