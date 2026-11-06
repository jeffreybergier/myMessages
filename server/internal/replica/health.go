package replica

import (
	"context"
	"encoding/json"
	"errors"
	"time"
)

// Health describes upstream ingestion, not merely HTTP/replica availability.
// Timestamps survive restart; readiness does not. No upstream error strings,
// source row IDs, paths, accounts, or message bodies leave this boundary.
type Health struct {
	State            string `json:"state"`
	LastAttempt      int64  `json:"last_attempt"`
	LastSuccess      int64  `json:"last_success"`
	Error            string `json:"error"`
	WatchError       string `json:"watch_error"`
	Scan             string `json:"scan"`
	Messages         int64  `json:"messages"`
	Chats            int64  `json:"chats"`
	Oldest           string `json:"oldest"`
	Newest           string `json:"newest"`
	MutationCoverage string `json:"mutation_coverage"`
}

func healthCode(err error) string {
	switch {
	case err == nil:
		return ""
	case errors.Is(err, ErrConflict):
		return "source_identity_conflict"
	case errors.Is(err, ErrInvalid):
		return "invalid_source_data"
	case errors.Is(err, context.DeadlineExceeded):
		return "upstream_timeout"
	case errors.Is(err, context.Canceled):
		return "interrupted"
	default:
		return "upstream_or_store_unavailable"
	}
}
func (s *Store) recordHealth(err error) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	h := s.health
	h.LastAttempt = time.Now().Unix()
	h.Error = healthCode(err)
	h.State = "unavailable"
	if err == nil {
		h.State = "ready"
		h.LastSuccess = h.LastAttempt
	}
	raw, e := json.Marshal(h)
	if e == nil {
		_, e = s.db.Exec("INSERT OR REPLACE INTO meta VALUES('health',?)", string(raw))
	}
	if e == nil {
		s.health = h
	}
	return e
}
func (s *Store) WatchFailed(err error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.health.WatchError = healthCode(err)
}
func (s *Store) WatchReceived() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.health.WatchError = ""
}
func (s *Store) Health() (Health, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	h := s.health
	h.Scan = "not_started"
	h.MutationCoverage = "recent_history_and_observed_events_only"
	var scan string
	if err := s.db.QueryRow("SELECT COALESCE((SELECT value FROM meta WHERE key='scan'),'not_started')").Scan(&scan); err != nil {
		return h, err
	}
	h.Scan = scan
	err := s.db.QueryRow(`SELECT
 (SELECT count(*) FROM records WHERE kind='chat'),
 count(*),COALESCE(MIN(NULLIF(json_extract(data,'$.created_at'),'')),''),
 COALESCE(MAX(json_extract(data,'$.created_at')),'') FROM records WHERE kind='message'`).Scan(&h.Chats, &h.Messages, &h.Oldest, &h.Newest)
	return h, err
}
