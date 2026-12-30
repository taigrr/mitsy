package server

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/url"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/nats-io/nkeys"
)

// gatedProxy forwards TCP to target, but holds all bytes until release is closed.
func gatedProxy(t *testing.T, target string) (addr string, release chan struct{}, accepted chan struct{}) {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	release = make(chan struct{})
	accepted = make(chan struct{}, 8)
	go func() {
		for {
			in, err := l.Accept()
			if err != nil {
				return
			}
			accepted <- struct{}{}
			go func() {
				<-release
				out, err := net.Dial("tcp", target)
				if err != nil {
					in.Close()
					return
				}
				var once sync.Once
				done := func() { in.Close(); out.Close() }
				go func() { io.Copy(out, in); once.Do(done) }()
				io.Copy(in, out)
				once.Do(done)
			}()
		}
	}()
	return l.Addr().String(), release, accepted
}

// TLA finding NATSD-1 (specs/tla/RouteReload_remove.cfg): an explicit route
// whose handshake is in flight when a reload removes its URL is not closed by
// routesOption.Apply (it is not in s.routes yet) and addRoute does not
// re-check routeStillValid, so the removed route is registered and survives.
func TestTLAFindingNATSD1RemovedRouteSurvivesReload(t *testing.T) {
	t.Skip("TLA finding NATSD-1: not fixed")
	ob := DefaultOptions()
	ob.ServerName = "B"
	ob.Cluster.Name = "abc"
	ob.Cluster.Host = "127.0.0.1"
	ob.Cluster.Port = -1
	sb := RunServer(ob)
	defer sb.Shutdown()

	proxy, release, accepted := gatedProxy(t, fmt.Sprintf("127.0.0.1:%d", ob.Cluster.Port))

	oa := DefaultOptions()
	oa.ServerName = "A"
	oa.Cluster.Name = "abc"
	oa.Cluster.Host = "127.0.0.1"
	oa.Cluster.Port = -1
	oa.Cluster.PoolSize = -1
	oa.Routes = []*url.URL{{Scheme: "nats", Host: proxy}}
	sa := RunServer(oa)
	defer sa.Shutdown()

	select {
	case <-accepted:
	case <-time.After(5 * time.Second):
		t.Fatal("A never dialed the route")
	}
	// The dial succeeded and connectToRoute passed its last routeStillValid
	// check; the handshake is now blocked in the proxy. Remove the route.
	next := oa.Clone()
	next.Routes = nil
	if err := sa.ReloadOptions(next); err != nil {
		t.Fatal(err)
	}
	close(release)

	time.Sleep(2 * time.Second)
	if n := sa.NumRoutes(); n != 0 {
		t.Fatalf("route %s was removed by reload but %d route(s) are still connected", proxy, n)
	}
}

// TLA finding NATSD-2 (specs/tla/RouteReload_resolicit.cfg): removing and
// re-adding a URL while its connectToRoute goroutine sleeps between attempts
// leaves two solicitors for the same URL (the old one passes routeStillValid
// again after the re-add).
func TestTLAFindingNATSD2DuplicateSolicitorAfterReAdd(t *testing.T) {
	t.Skip("TLA finding NATSD-2: not fixed")
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	dead := l.Addr().String()
	l.Close()

	oa := DefaultOptions()
	oa.ServerName = "A"
	oa.Cluster.Name = "abc"
	oa.Cluster.Host = "127.0.0.1"
	oa.Cluster.Port = -1
	oa.Routes = []*url.URL{{Scheme: "nats", Host: dead}}
	sa := RunServer(oa)
	defer sa.Shutdown()
	time.Sleep(100 * time.Millisecond) // first dial fails, solicitor sleeps
	// Baseline without a reload: one solicitor per URL plus one for the
	// pinned $SYS per-account route.
	baseline := countRouteSolicitors()
	if baseline == 0 {
		t.Fatal("no solicitor running before reload")
	}

	without := oa.Clone()
	without.Routes = nil
	if err := sa.ReloadOptions(without); err != nil {
		t.Fatal(err)
	}
	with := oa.Clone()
	if err := sa.ReloadOptions(with); err != nil {
		t.Fatal(err)
	}

	if n := countRouteSolicitors(); n > baseline {
		t.Fatalf("solicitors for %s grew from %d to %d after remove+re-add", dead, baseline, n)
	}
}

// countRouteSolicitors counts goroutines whose stack is in connectToRoute.
func countRouteSolicitors() int {
	buf := make([]byte, 1<<22)
	buf = buf[:runtime.Stack(buf, true)]
	n := 0
	for _, g := range strings.Split(string(buf), "\n\n") {
		if strings.Contains(g, "server.(*Server).connectToRoute(") {
			n++
		}
	}
	return n
}

// TLA finding NATSD-3 (specs/tla/AuthReload_spurious.cfg): reloadAuthorization
// re-checks every entry of s.clients, including connections that have not yet
// sent CONNECT. Those have no credentials, fail the re-check and are closed
// with an authorization violation even though the user they are about to
// authenticate as is unchanged by the reload.
func TestTLAFindingNATSD3ReloadKillsHandshakingClient(t *testing.T) {
	t.Skip("TLA finding NATSD-3: not fixed")
	kept, _ := nkeys.CreateUser()
	keptPub, _ := kept.PublicKey()
	removed, _ := nkeys.CreateUser()
	removedPub, _ := removed.PublicKey()
	opts := DefaultOptions()
	opts.Nkeys = []*NkeyUser{{Nkey: keptPub}, {Nkey: removedPub}}
	s := RunServer(opts)
	defer s.Shutdown()

	conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", opts.Port))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	br := bufio.NewReader(conn)
	if _, err := br.ReadString('\n'); err != nil { // INFO
		t.Fatal(err)
	}
	// Device is between INFO and CONNECT; a different device is revoked.
	next := opts.Clone()
	next.Nkeys = []*NkeyUser{{Nkey: keptPub}}
	if err := s.ReloadOptions(next); err != nil {
		t.Fatal(err)
	}
	conn.SetReadDeadline(time.Now().Add(time.Second))
	if line, err := br.ReadString('\n'); err == nil {
		t.Fatalf("handshaking client with kept nkey was sent %q by the reload", line)
	}
}
