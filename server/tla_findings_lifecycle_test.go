package server

import (
	"fmt"
	"testing"
	"time"
)

// TLA finding NATSD-6 (specs/tla/Lifecycle_shutting.cfg): readyForConnections
// only checks that listeners are non-nil, so it reports ready while Shutdown is
// in progress (shutdown flag set, clients being closed, listeners not yet
// closed). Forced here by holding one client's lock so Shutdown stalls in its
// client-close phase.
func TestTLAFindingNATSD6ReadyWhileShuttingDown(t *testing.T) {
	t.Skip("TLA finding NATSD-6: not fixed")
	opts := DefaultOptions()
	s := RunServer(opts)
	nc := natsConnect(t, s.ClientURL())
	defer nc.Close()
	var c *client
	checkFor(t, time.Second, 10*time.Millisecond, func() error {
		s.mu.RLock()
		defer s.mu.RUnlock()
		for _, cl := range s.clients {
			c = cl
		}
		if c == nil {
			return fmt.Errorf("no client yet")
		}
		return nil
	})
	c.mu.Lock()
	go s.Shutdown()
	checkFor(t, time.Second, time.Millisecond, func() error {
		if !s.isShuttingDown() {
			return fmt.Errorf("not shutting down yet")
		}
		return nil
	})
	ready := s.ReadyForConnections(10 * time.Millisecond)
	c.mu.Unlock()
	s.WaitForShutdown()
	if ready {
		t.Fatal("ReadyForConnections reported ready while Shutdown was in progress")
	}
}
