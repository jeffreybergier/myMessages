package replica

import "testing"

func TestCommitSignalNeverPublishesRollback(t *testing.T) {
	s := openTest(t)
	head, wake, err := s.Signal()
	if err != nil || head != 0 {
		t.Fatal(head, err)
	}
	if err := s.Apply([]Record{chat(1), {Kind: "invalid"}}, -1, 0); err == nil {
		t.Fatal("accepted invalid transaction")
	}
	select {
	case <-wake:
		t.Fatal("rollback signalled")
	default:
	}
	if err := s.Apply([]Record{chat(1)}, -1, 0); err != nil {
		t.Fatal(err)
	}
	select {
	case <-wake:
	default:
		t.Fatal("commit did not signal")
	}
	head, next, err := s.Signal()
	if err != nil || head != 1 || next == wake {
		t.Fatal(head, err)
	}
	select {
	case <-next:
		t.Fatal("new subscription already closed")
	default:
	}
}
