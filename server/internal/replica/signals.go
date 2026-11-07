package replica

// Signal captures the durable head and the next commit's broadcast under the
// same lock. Subscribe BEFORE sending a hint: changes during the write cannot
// fall into a check/subscribe gap. No subscriber queues or transactions survive
// this call. A closed channel is a hint, never a replication checkpoint.
func (s *Store) Signal() (int64, <-chan struct{}, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var head int64
	err := s.db.QueryRow("SELECT COALESCE(MAX(seq),0) FROM changes").Scan(&head)
	return head, s.changed, err
}
