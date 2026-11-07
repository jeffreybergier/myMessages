package api

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

type eventWriter struct {
	header    http.Header
	writes    []string
	deadlines []time.Time
	cancel    context.CancelFunc
	fail      bool
}

func (w *eventWriter) Header() http.Header { return w.header }
func (w *eventWriter) WriteHeader(int)     {}
func (w *eventWriter) SetWriteDeadline(deadline time.Time) error {
	w.deadlines = append(w.deadlines, deadline)
	return nil
}
func (w *eventWriter) FlushError() error { return nil }
func (w *eventWriter) Write(data []byte) (int, error) {
	w.writes = append(w.writes, string(data))
	if w.fail {
		return 0, io.ErrClosedPipe
	}
	if len(w.writes) == 3 {
		w.cancel()
	}
	return len(data), nil
}
func TestEventsHeartbeatDeadlinesAndWriteFailure(t *testing.T) {
	_, h, _ := eventFixture(t)
	for _, fail := range []bool{false, true} {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		w := &eventWriter{header: make(http.Header), cancel: cancel, fail: fail}
		h.eventStream(w, httptest.NewRequest("GET", "/v2/events", nil).WithContext(ctx), time.Millisecond)
		cancel()
		if h.streams.Load() != 0 {
			t.Fatal("writer retained a subscription")
		}
		if len(w.writes) == 0 || w.deadlines[0] != (time.Time{}) || w.deadlines[1].IsZero() {
			t.Fatal("missing write deadline", w.deadlines)
		}
		if fail {
			if len(w.writes) != 1 {
				t.Fatal("retried broken writer")
			}
		} else {
			if len(w.writes) != 3 || !strings.HasPrefix(w.writes[1], ": heartbeat") ||
				!w.deadlines[len(w.deadlines)-1].IsZero() {
				t.Fatal(w.writes, w.deadlines)
			}
		}
	}
}
