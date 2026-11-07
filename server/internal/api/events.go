package api

import (
	"io"
	"net/http"
	"time"
)

const maxEventStreams = 32

// Hints only: clients always synchronize on connect/reconnect and use the
// durable /sync cursor. Authentication and Origin/body/query checks precede
// this handler. Slow clients never hold the store lock or block ingestion.
func (h *Handler) serveEvents(w http.ResponseWriter, r *http.Request) {
	h.eventStream(w, r, 25*time.Second)
}

// heartbeatPeriod is injected only by deterministic offline tests.
func (h *Handler) eventStream(w http.ResponseWriter, r *http.Request, heartbeatPeriod time.Duration) {
	if h.streams.Add(1) > maxEventStreams {
		h.streams.Add(-1)
		w.Header().Set("Retry-After", "60")
		fail(w, http.StatusServiceUnavailable, "stream_limit")
		return
	}
	defer h.streams.Add(-1)
	control := http.NewResponseController(w)
	// Override the ordinary request WriteTimeout for this stream alone.
	if err := control.SetWriteDeadline(time.Time{}); err != nil {
		fail(w, http.StatusServiceUnavailable, "stream_unavailable")
		return
	}
	head, wake, err := h.store.Signal()
	if err != nil {
		fail(w, http.StatusServiceUnavailable, "store_unavailable")
		return
	}
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("X-Accel-Buffering", "no")
	write := func(text string) bool {
		if control.SetWriteDeadline(time.Now().Add(5*time.Second)) != nil {
			return false
		}
		if _, err := io.WriteString(w, text); err != nil {
			return false
		}
		if control.Flush() != nil {
			return false
		}
		return control.SetWriteDeadline(time.Time{}) == nil
	}
	const hint = "event: updates\ndata: {}\n\n"
	if !write(hint) {
		return
	}
	heartbeat := time.NewTicker(heartbeatPeriod)
	defer heartbeat.Stop()
	lifetime := time.NewTimer(30 * time.Minute)
	defer lifetime.Stop()
	// Limit fanout to four hints/second/client; commits remain fully durable.
	pace := time.NewTimer(250 * time.Millisecond)
	defer pace.Stop()
	paced := false
	for {
		select {
		case <-r.Context().Done():
			return
		case <-lifetime.C:
			return
		case <-heartbeat.C:
			if !write(": heartbeat\n\n") {
				return
			}
		case <-pace.C:
			paced = true
		case <-wake:
			if !paced {
				select {
				case <-r.Context().Done():
					return
				case <-pace.C:
				}
			}
			next, signal, err := h.store.Signal()
			if err != nil {
				return
			}
			wake = signal
			if next != head {
				if !write(hint) {
					return
				}
				head = next
			}
			paced = false
			pace.Reset(250 * time.Millisecond)
		}
	}
}
