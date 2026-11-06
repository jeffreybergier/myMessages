package imsg

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// TestHelperProcess is a synthetic CLI subprocess. It never invokes real imsg
// and uses no Messages data, permissions, or network services.
func TestHelperProcess(t *testing.T) {
	if len(os.Args) < 3 || os.Args[len(os.Args)-2] != "--" {
		return
	}
	if os.Args[len(os.Args)-1] == "ignore-stdin" {
		time.Sleep(time.Minute)
		os.Exit(0)
	}
	decoder := json.NewDecoder(os.Stdin)
	encoder := json.NewEncoder(os.Stdout)
	for {
		var req struct {
			ID     uint64         `json:"id"`
			Method string         `json:"method"`
			Params map[string]any `json:"params"`
		}
		if decoder.Decode(&req) != nil {
			os.Exit(0)
		}
		switch req.Params["behavior"] {
		case "hang":
			time.Sleep(time.Minute)
		case "exit":
			os.Exit(0)
		case "malformed":
			fmt.Println("not JSON")
			continue
		case "oversized":
			fmt.Println(strings.Repeat("x", 9*1024*1024))
			continue
		case "wrong-id":
			req.ID++
		case "rpc-error":
			_ = encoder.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID,
				"error": map[string]any{"code": -32002, "message": "private content /Users/private/chat.db"}})
			continue
		case "notification":
			_ = encoder.Encode(map[string]any{"jsonrpc": "2.0", "method": "event", "params": map[string]any{}})
		}
		_ = encoder.Encode(map[string]any{"jsonrpc": "2.0", "id": req.ID,
			"result": map[string]any{"pid": os.Getpid(), "method": req.Method}})
		if req.Method == "watch.subscribe" {
			_ = encoder.Encode(map[string]any{"jsonrpc": "2.0", "method": "message", "params": map[string]any{"message": map[string]any{"id": 1, "chat_id": 1, "text": "synthetic"}}})
		}
		if req.Params["behavior"] == "exit-after-response" {
			os.Exit(0)
		}
	}
}

func helper(t *testing.T, mode string) *Client {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	client := New(exe, "-test.run=^TestHelperProcess$", "--", mode)
	t.Cleanup(client.Close)
	return client
}

func call(t *testing.T, client *Client, behavior string) (json.RawMessage, error) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	return client.Call(ctx, "initialize", map[string]any{"behavior": behavior})
}

func TestReuseAndConcurrentCalls(t *testing.T) {
	client := helper(t, "normal")
	var wg sync.WaitGroup
	pids := make(chan int, 20)
	for range 20 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			raw, err := call(t, client, "normal")
			if err != nil {
				t.Error(err)
				return
			}
			var result struct {
				PID int `json:"pid"`
			}
			if err := json.Unmarshal(raw, &result); err != nil {
				t.Error(err)
			}
			pids <- result.PID
		}()
	}
	wg.Wait()
	close(pids)
	seen := map[int]bool{}
	for pid := range pids {
		seen[pid] = true
	}
	if len(seen) != 1 || seen[0] {
		t.Fatalf("expected one shared subprocess, got %v", seen)
	}
}

func TestMethodAllowlist(t *testing.T) {
	client := New("must-not-be-launched")
	defer client.Close()
	for _, method := range []string{"send", "read", "typing", "message.delete", "watch.subscribe", "arbitrary"} {
		if _, err := client.Call(context.Background(), method, nil); !errors.Is(err, ErrMethod) {
			t.Errorf("%s: %v", method, err)
		}
	}
}

func TestTimeoutAndRecovery(t *testing.T) {
	client := helper(t, "normal")
	if _, err := call(t, client, "normal"); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	if _, err := client.Call(ctx, "initialize", map[string]any{"behavior": "hang"}); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("got %v", err)
	}
	if _, err := call(t, client, "normal"); err != nil {
		t.Fatalf("next request did not recover: %v", err)
	}
}

func TestTransportFailuresRecover(t *testing.T) {
	for _, behavior := range []string{"exit", "malformed", "oversized", "wrong-id"} {
		t.Run(behavior, func(t *testing.T) {
			client := helper(t, "normal")
			if _, err := call(t, client, behavior); !errors.Is(err, ErrUnavailable) {
				t.Fatalf("expected transport failure, got %v", err)
			}
			if _, err := call(t, client, "normal"); err != nil {
				t.Fatalf("next request did not recover: %v", err)
			}
		})
	}
}

func TestNotificationAndLastResponse(t *testing.T) {
	for _, behavior := range []string{"notification", "exit-after-response"} {
		t.Run(behavior, func(t *testing.T) {
			client := helper(t, "normal")
			if _, err := call(t, client, behavior); err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestRPCErrorIsRedactedAndKeepsProcess(t *testing.T) {
	client := helper(t, "normal")
	_, err := call(t, client, "rpc-error")
	var rpc *RPCError
	if !errors.As(err, &rpc) || rpc.Code != -32002 {
		t.Fatalf("got %v", err)
	}
	if strings.Contains(err.Error(), "private") {
		t.Fatal("upstream error detail leaked")
	}
	if _, err := call(t, client, "normal"); err != nil {
		t.Fatal(err)
	}
}

func TestQueueDeadlineDoesNotLaunchChild(t *testing.T) {
	client := New("must-not-be-launched")
	client.gate <- struct{}{}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if _, err := client.Call(ctx, "initialize", nil); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
	<-client.gate
	client.Close()
}

func TestBlockedWriteCanBeCancelled(t *testing.T) {
	client := helper(t, "ignore-stdin")
	ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer cancel()
	_, err := client.Call(ctx, "initialize", map[string]any{"large": strings.Repeat("x", 1024*1024)})
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("got %v", err)
	}
}

func TestCloseAndMissingExecutable(t *testing.T) {
	client := New("/nonexistent/myMessages-test-imsg")
	if _, err := call(t, client, "normal"); !errors.Is(err, ErrUnavailable) {
		t.Fatal(err)
	}
	client.Close()
	client.Close()
	if _, err := call(t, client, "normal"); !errors.Is(err, ErrClosed) {
		t.Fatal(err)
	}
}
