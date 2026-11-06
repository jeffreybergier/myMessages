// Package imsg accesses Messages exclusively through the installed imsg CLI.
// It never opens Apple's database or attachment files.
package imsg

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os/exec"
	"strconv"
)

var (
	ErrUnavailable = errors.New("imsg transport unavailable")
	ErrClosed      = errors.New("imsg client closed")
	ErrMethod      = errors.New("imsg method is not allowed")
)

// RPCError deliberately excludes upstream error text, which can contain paths
// or message content. Callers can use Code without logging private data.
type RPCError struct {
	Code int             `json:"code"`
	Data json.RawMessage `json:"data"`
}

// NotStarted accepts only explicit upstream evidence, never transport failure.
func (e *RPCError) NotStarted() bool {
	if e.Code == -32602 || e.Code == -32601 {
		return true
	}
	var data struct {
		Disposition string `json:"disposition"`
		RetrySafe   bool   `json:"retry_safe"`
	}
	return json.Unmarshal(e.Data, &data) == nil && data.RetrySafe && data.Disposition == "not_started"
}

func (e *RPCError) Error() string { return fmt.Sprintf("imsg RPC error %d", e.Code) }

// Client serializes requests to one long-running CLI subprocess. A failed or
// timed-out transport is discarded; the next call starts a new process. Calls
// are never automatically retried. Close must be called during shutdown.
type Client struct {
	command []string
	gate    chan struct{}
	process *process
	nextID  uint64
	closed  bool
	sending bool
}

type process struct {
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	stdout io.ReadCloser
	lines  chan []byte
	stop   chan struct{}
	exited chan struct{}
}

// New accepts a trusted executable and arguments, not a shell command. The
// caller supplies deadlines for every Call, including time waiting in the queue.
func New(command ...string) *Client {
	return &Client{command: append([]string(nil), command...), gate: make(chan struct{}, 1)}
}

// NewSender is only used after an explicit operator opt-in. The default New
// client cannot send even if an HTTP routing bug attempts to invoke it.
func NewSender(command ...string) *Client {
	c := New(command...)
	c.sending = true
	return c
}

func allowed(method string) bool {
	switch method {
	case "initialize", "chats.list", "chats.get", "messages.history", "messages.after", "message.send_status":
		return true
	default:
		return false
	}
}

// Call invokes allowlisted reads and, only for NewSender clients, text send.
// Returned JSON is caller-owned. This request/reply transport ignores
// notifications; Watch owns its separate read-only subscription process.
func (c *Client) Call(ctx context.Context, method string, params any) (json.RawMessage, error) {
	if !allowed(method) && !(c.sending && method == "send") {
		return nil, ErrMethod
	}
	select {
	case c.gate <- struct{}{}:
		defer func() { <-c.gate }()
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if c.closed {
		return nil, ErrClosed
	}
	if c.process == nil {
		p, err := start(c.command)
		if err != nil {
			return nil, ErrUnavailable
		}
		c.process = p
	}
	p := c.process
	c.nextID++
	id := strconv.FormatUint(c.nextID, 10)
	request := struct {
		JSONRPC string `json:"jsonrpc"`
		ID      uint64 `json:"id"`
		Method  string `json:"method"`
		Params  any    `json:"params"`
	}{"2.0", c.nextID, method, params}
	payload, err := json.Marshal(request)
	if err != nil {
		return nil, err
	}
	// Also bound blocked writes to a child that is no longer reading stdin.
	written := make(chan error, 1)
	go func() {
		_, err := p.stdin.Write(append(payload, '\n'))
		written <- err
	}()
	select {
	case err := <-written:
		if err != nil {
			c.reset()
			return nil, ErrUnavailable
		}
	case <-ctx.Done():
		c.reset()
		<-written
		return nil, ctx.Err()
	}
	for {
		select {
		case <-ctx.Done():
			c.reset()
			return nil, ctx.Err()
		case line, ok := <-p.lines:
			if !ok {
				c.reset()
				return nil, ErrUnavailable
			}
			var reply struct {
				JSONRPC string          `json:"jsonrpc"`
				ID      json.RawMessage `json:"id"`
				Method  string          `json:"method"`
				Result  json.RawMessage `json:"result"`
				Error   *RPCError       `json:"error"`
			}
			if json.Unmarshal(line, &reply) != nil || reply.JSONRPC != "2.0" {
				c.reset()
				return nil, ErrUnavailable
			}
			if len(reply.ID) == 0 && reply.Method != "" {
				continue
			}
			if string(reply.ID) != id || (reply.Error == nil && len(reply.Result) == 0) ||
				(reply.Error != nil && len(reply.Result) != 0) {
				c.reset()
				return nil, ErrUnavailable
			}
			if reply.Error != nil {
				return nil, reply.Error
			}
			return reply.Result, nil
		}
	}
}

func start(command []string) (*process, error) {
	if len(command) == 0 {
		return nil, ErrUnavailable
	}
	cmd := exec.Command(command[0], command[1:]...)
	// Never forward child diagnostics into service logs: they can include paths
	// or message content. The HTTP layer reports redacted error codes instead.
	cmd.Stderr = nil // os/exec connects nil stderr to the null device.
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		stdin.Close()
		return nil, err
	}
	if err := cmd.Start(); err != nil {
		stdin.Close()
		stdout.Close()
		return nil, err
	}
	p := &process{cmd, stdin, stdout, make(chan []byte, 4), make(chan struct{}), make(chan struct{})}
	go func() {
		scanner := bufio.NewScanner(stdout)
		// The API caps page sizes, but messages can still be large. Fail closed
		// on an oversized frame rather than allocating unbounded memory.
		scanner.Buffer(make([]byte, 64*1024), 8*1024*1024)
	readLoop:
		for scanner.Scan() {
			line := append([]byte(nil), scanner.Bytes()...)
			select {
			case p.lines <- line:
			case <-p.stop:
				break readLoop
			}
		}
		close(p.lines)
		// Wait only after stdout reading has finished. reset closes the pipes
		// and kills an unresponsive child, ensuring Wait can complete.
		_ = cmd.Wait()
		close(p.exited)
	}()
	return p, nil
}

// reset is called with the client gate held.
func (c *Client) reset() {
	if p := c.process; p != nil {
		close(p.stop)
		_ = p.stdin.Close()
		_ = p.cmd.Process.Kill()
		_ = p.stdout.Close()
		<-p.exited
		c.process = nil
	}
}

// Close waits for any in-flight call, stops the child, and prevents new calls.
func (c *Client) Close() {
	c.gate <- struct{}{}
	defer func() { <-c.gate }()
	c.closed = true
	c.reset()
}
