package server

import (
	"sync"
	"testing"

	"github.com/nats-io/nats.go"
	"github.com/nats-io/nkeys"
)

// TLA finding NATSD-4 (specs/tla/AuthReload.tla, recheck of a client that is
// still in processConnect): reloadAuthorization re-authenticates clients that
// are concurrently running processConnect. auth.go:940 and client.go:7150 read
// c.opts without c.mu while processConnect writes it (client.go:2380-2440), and
// the reload's registerWithAccount writes c.acc (client.go:915) while
// processConnect reads it unlocked (client.go:2499). Fails under -race.
func TestTLAFindingNATSD4AuthReloadDataRace(t *testing.T) {
	t.Skip("TLA finding NATSD-4: not fixed")
	kp, _ := nkeys.CreateUser()
	pub, _ := kp.PublicKey()
	other, _ := nkeys.CreateUser()
	opub, _ := other.PublicKey()
	opts := DefaultOptions()
	opts.Nkeys = []*NkeyUser{{Nkey: pub}, {Nkey: opub}}
	s := RunServer(opts)
	defer s.Shutdown()
	var wg sync.WaitGroup
	stop := make(chan struct{})
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for {
				select {
				case <-stop:
					return
				default:
				}
				nc, err := nats.Connect(s.ClientURL(), nats.Nkey(pub, kp.Sign), nats.NoReconnect())
				if err == nil {
					nc.Close()
				}
			}
		}()
	}
	for i := 0; i < 300; i++ {
		next := opts.Clone()
		if i%2 == 0 {
			next.Nkeys = []*NkeyUser{{Nkey: pub}}
		}
		s.ReloadOptions(next)
	}
	close(stop)
	wg.Wait()
}
