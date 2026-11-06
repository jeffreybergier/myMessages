package imsg

import (
	"context"
	"encoding/json"
)

// Watch owns a separate read-only RPC child so idle notifications cannot block
// request/reply traffic. The bounded transport applies backpressure; overflow,
// child death and malformed data end this stream. The caller must catch up via
// its durable source cursor, then resubscribe. Notifications are hints/updates,
// never a replacement for source ingestion and periodic reconciliation.
func Watch(ctx context.Context, command []string, since int64, receive func(json.RawMessage) error) error {
	p, err := start(command)
	if err != nil {
		return err
	}
	c := &Client{process: p}
	defer c.reset()
	request, _ := json.Marshal(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "watch.subscribe", "params": map[string]any{"since_rowid": since, "attachments": false, "buffer_limit": 256}})
	written := make(chan error, 1)
	go func() { _, e := p.stdin.Write(append(request, '\n')); written <- e }()
	select {
	case err = <-written:
		if err != nil {
			return ErrUnavailable
		}
	case <-ctx.Done():
		c.reset()
		<-written
		return ctx.Err()
	}
	subscribed := false
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case line, ok := <-p.lines:
			if !ok {
				return ErrUnavailable
			}
			var event struct {
				Version string          `json:"jsonrpc"`
				ID      json.RawMessage `json:"id"`
				Result  json.RawMessage `json:"result"`
				Error   *RPCError       `json:"error"`
				Method  string          `json:"method"`
				Params  struct {
					Message json.RawMessage `json:"message"`
				} `json:"params"`
			}
			if json.Unmarshal(line, &event) != nil || event.Version != "2.0" {
				return ErrUnavailable
			}
			if len(event.ID) > 0 {
				if subscribed || string(event.ID) != "1" {
					return ErrUnavailable
				}
				if event.Error != nil {
					return event.Error
				}
				if len(event.Result) == 0 {
					return ErrUnavailable
				}
				subscribed = true
				continue
			}
			if !subscribed {
				return ErrUnavailable
			}
			switch event.Method {
			case "message":
				if err = receive(event.Params.Message); err != nil {
					return err
				}
			case "watch.overflow":
				return ErrUnavailable
			}
		}
	}
}
