//go:build unix

package relay

import (
	"crypto/ecdsa"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"runtime"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/owngoal-dev/iGhostVT/Relay/internal/protocol"
	"github.com/owngoal-dev/iGhostVT/Relay/internal/testhello"
)

// The relay's hot paths, measured end to end over loopback. The app and
// the host run in this process too, so cpu-ns/MB is the whole process's
// CPU: the relay's share plus a load generator's that no relay change
// touches.
//
//	go test -run '^$' -bench 'Throughput|RoundTrip|Drop' ./internal/relay
//	go test -run '^$' -bench Connect -benchtime 2000x ./internal/relay
//	go test -run '^$' -bench IdleSplice -benchtime 300x ./internal/relay
//
// Connect and IdleSplice take fixed counts: the connections they open, and
// those they leave in TIME_WAIT, use up ports and descriptors.

func benchLimits() Limits {
	l := DefaultLimits()
	l.RatePerIP = 0
	l.TicketsPerHost = 1 << 12
	l.Splices = 1 << 14
	l.PreSNI = 1 << 12
	l.PreRequest = 1 << 12
	l.DropBytes = 1 << 40
	l.DropFileBytes = 1 << 40
	l.DropReserve = 0
	return l
}

// cpuClock is the process's user and system CPU time.
func cpuClock() time.Duration {
	var u syscall.Rusage
	syscall.Getrusage(syscall.RUSAGE_SELF, &u)
	return time.Duration(u.Utime.Nano() + u.Stime.Nano())
}

func reportCPU(b *testing.B, since time.Duration, bytes int64) {
	b.ReportMetric(float64(cpuClock()-since)/(float64(bytes)/(1<<20)), "cpu-ns/MB")
}

// openSplice connects an app to hs through the relay and returns both
// ends with the ClientHello already delivered and no deadlines.
func (h *harness) openSplice(hs *host) (app, leg net.Conn) {
	h.t.Helper()
	hs.conn.SetDeadline(time.Time{})
	app, sent := h.client(hs.id, nil)
	leg, a := h.accept(hs.incoming(h.t).Ticket, hs.key)
	if !a.OK {
		h.t.Fatalf("accept: %+v", a)
	}
	if _, err := io.ReadFull(leg, make([]byte, len(sent))); err != nil {
		h.t.Fatal(err)
	}
	app.SetDeadline(time.Time{})
	leg.SetDeadline(time.Time{})
	return app, leg
}

// openQuietSplice opens a splice, sends a byte each way so both halves
// have copied once and wait as an idle terminal's do, and leaves it open
// until the benchmark ends.
func (h *harness) openQuietSplice(hs *host) (app, leg net.Conn) {
	h.t.Helper()
	app, leg = h.openSplice(hs)
	one := make([]byte, 1)
	for _, way := range [][2]net.Conn{{app, leg}, {leg, app}} {
		if _, err := way[0].Write(one); err != nil {
			h.t.Fatal(err)
		}
		if _, err := io.ReadFull(way[1], one); err != nil {
			h.t.Fatal(err)
		}
	}
	return app, leg
}

// drain reads n bytes from c and throws them away.
func drain(c net.Conn, n int64, done chan<- error) {
	buf := make([]byte, 1<<20)
	for n > 0 {
		m, err := c.Read(buf[:min(int64(len(buf)), n)])
		n -= int64(m)
		if err != nil {
			done <- err
			return
		}
	}
	done <- nil
}

// Bulk bytes through one splice, each way: an `sz` or a `cat` of a big
// file through the relay, on a relay with nothing else open and on one
// where other terminals sit open and quiet.
func BenchmarkSpliceThroughput(b *testing.B) {
	for _, quiet := range []int{0, 64} {
		for _, way := range []string{"app-to-host", "host-to-app"} {
			b.Run(fmt.Sprintf("quiet=%d/%s", quiet, way), func(b *testing.B) {
				benchThroughput(b, way, quiet)
			})
		}
	}
}

func benchThroughput(b *testing.B, way string, quiet int) {
	h := start(b, benchLimits())
	hs := h.register(hostA, newKey(b), "")
	for range quiet {
		h.openQuietSplice(hs)
	}
	app, leg := h.openSplice(hs)
	from, to := app, leg
	if way == "host-to-app" {
		from, to = leg, app
	}
	const chunk = 1 << 20
	buf := make([]byte, chunk)
	total := int64(b.N) * chunk
	done := make(chan error, 1)
	go drain(to, total, done)
	b.SetBytes(chunk)
	cpu := cpuClock()
	b.ResetTimer()
	for range b.N {
		if _, err := from.Write(buf); err != nil {
			b.Fatal(err)
		}
	}
	if err := <-done; err != nil {
		b.Fatal(err)
	}
	b.StopTimer()
	reportCPU(b, cpu, total)
}

// Eight busy terminals at once, each sending 8 MiB and getting it back
// from an echoing host. slowest-s is the longest any one stream took in
// any round: a stream that stalls shows there, not in the average.
func BenchmarkSpliceParallelEcho(b *testing.B) {
	h := start(b, benchLimits())
	hs := h.register(hostA, newKey(b), "")
	const streams, size = 8, 8 << 20
	apps := make([]net.Conn, streams)
	for i := range apps {
		app, leg := h.openSplice(hs)
		apps[i] = app
		go echo(leg)
	}
	b.SetBytes(streams * size)
	var slowest time.Duration
	b.ResetTimer()
	for range b.N {
		var wg sync.WaitGroup
		took := make([]time.Duration, streams)
		for i, app := range apps {
			wg.Add(1)
			go func() {
				defer wg.Done()
				begin := time.Now()
				done := make(chan error, 1)
				go drain(app, size, done)
				buf := make([]byte, 64<<10)
				for sent := 0; sent < size; sent += len(buf) {
					if _, err := app.Write(buf); err != nil {
						b.Error(err)
						return
					}
				}
				if err := <-done; err != nil {
					b.Error(err)
				}
				took[i] = time.Since(begin)
			}()
		}
		wg.Wait()
		for _, d := range took {
			slowest = max(slowest, d)
		}
	}
	b.StopTimer()
	b.ReportMetric(slowest.Seconds(), "slowest-s")
}

// echo writes back whatever c reads, until either fails.
func echo(c net.Conn) {
	buf := make([]byte, 64<<10)
	for {
		n, err := c.Read(buf)
		if n > 0 {
			if _, werr := c.Write(buf[:n]); werr != nil {
				return
			}
		}
		if err != nil {
			return
		}
	}
}

// One keystroke and its echo: 64 bytes to the host and back.
func BenchmarkSpliceRoundTrip(b *testing.B) {
	h := start(b, benchLimits())
	app, leg := h.openSplice(h.register(hostA, newKey(b), ""))
	go func() {
		buf := make([]byte, 64)
		for {
			if _, err := io.ReadFull(leg, buf); err != nil {
				return
			}
			if _, err := leg.Write(buf); err != nil {
				return
			}
		}
	}()
	out, in := make([]byte, 64), make([]byte, 64)
	b.ResetTimer()
	for range b.N {
		if _, err := app.Write(out); err != nil {
			b.Fatal(err)
		}
		if _, err := io.ReadFull(app, in); err != nil {
			b.Fatal(err)
		}
	}
}

// A whole connection, one after another: the app's ClientHello, the
// `incoming`, the host's signed accept, the ClientHello at the host.
func BenchmarkConnect(b *testing.B) {
	h := start(b, benchLimits())
	key := newKey(b)
	hs := h.register(hostA, key, "")
	hs.conn.SetDeadline(time.Time{})
	hello := testhello.Hello(hostA)
	cpu := cpuClock()
	b.ResetTimer()
	for range b.N {
		app := dialNoLinger(b, h.addr)
		if _, err := app.Write(hello); err != nil {
			b.Fatal(err)
		}
		leg := h.benchAccept(b, hs.incoming(b).Ticket, key)
		if _, err := io.ReadFull(leg, make([]byte, len(hello))); err != nil {
			b.Fatal(err)
		}
		app.Close()
		leg.Close()
	}
	b.StopTimer()
	b.ReportMetric(float64(cpuClock()-cpu)/float64(b.N), "cpu-ns/op")
}

func dialNoLinger(b *testing.B, addr string) *net.TCPConn {
	c, err := net.Dial("tcp", addr)
	if err != nil {
		b.Fatal(err)
	}
	tcp := c.(*net.TCPConn)
	// A reset instead of TIME_WAIT, so a long run does not use up the
	// ephemeral ports.
	tcp.SetLinger(0)
	return tcp
}

// benchAccept is harness.accept without the cleanup each connection
// registers there.
func (h *harness) benchAccept(b *testing.B, ticket string, key *ecdsa.PrivateKey) net.Conn {
	c := dialNoLinger(b, h.addr)
	frame, _ := protocol.EncodeFrame(protocol.Request{Role: protocol.RoleAccept, Ticket: ticket,
		HostSig: sign(b, key, protocol.SignedMessage(protocol.RoleAccept, h.id, "", ticket))})
	if _, err := c.Write(append(append([]byte(protocol.Magic), protocol.Version), frame...)); err != nil {
		b.Fatal(err)
	}
	var hello protocol.Hello
	readJSON(b, c, &hello)
	if a := answer(b, c); !a.OK {
		b.Fatalf("accept: %+v", a)
	}
	return c
}

// What an open, quiet splice costs: a terminal left open through the
// relay.
func BenchmarkIdleSplice(b *testing.B) {
	h := start(b, benchLimits())
	hs := h.register(hostA, newKey(b), "")
	settle := func() runtime.MemStats {
		time.Sleep(100 * time.Millisecond)
		runtime.GC()
		var m runtime.MemStats
		runtime.ReadMemStats(&m)
		return m
	}
	before, goroutines := settle(), runtime.NumGoroutine()
	conns := make([]net.Conn, 0, 2*b.N)
	b.ResetTimer()
	for range b.N {
		app, leg := h.openQuietSplice(hs)
		conns = append(conns, app, leg)
	}
	b.StopTimer()
	after := settle()
	n := float64(b.N)
	b.ReportMetric(float64(after.HeapInuse-before.HeapInuse)/n, "heap-B/splice")
	b.ReportMetric(float64(after.StackInuse-before.StackInuse)/n, "stack-B/splice")
	b.ReportMetric(float64(runtime.NumGoroutine()-goroutines)/n, "goroutines/splice")
	for _, c := range conns {
		c.Close()
	}
}

// writeChunk sends one upload chunk: its length, then the bytes.
func writeChunk(b *testing.B, c net.Conn, data []byte) {
	var header [4]byte
	binary.BigEndian.PutUint32(header[:], uint32(len(data)))
	bufs := net.Buffers{header[:], data}
	if _, err := bufs.WriteTo(c); err != nil {
		b.Fatal(err)
	}
}

const benchDropFile = 64 << 20

// One 64 MiB file put into the drop zone and committed, then removed.
func BenchmarkDropPut(b *testing.B) {
	h := start(b, benchLimits())
	c := h.dropSession()
	c.SetDeadline(time.Time{})
	chunk := randomBytes(b, protocol.MaxDropChunk)
	b.SetBytes(benchDropFile)
	cpu := cpuClock()
	b.ResetTimer()
	for range b.N {
		send(b, c, protocol.DropRequest{Op: protocol.DropPut, Name: "bench", Size: benchDropFile, Encoding: protocol.EncodingNone})
		a := dropAnswer(b, c)
		if !a.OK {
			b.Fatalf("put: %+v", a)
		}
		for range benchDropFile / protocol.MaxDropChunk {
			writeChunk(b, c, chunk)
		}
		endChunks(b, c)
		send(b, c, protocol.DropRequest{Op: protocol.DropCommit, SHA256: testSHA})
		if done := dropAnswer(b, c); !done.OK || done.Stored != benchDropFile {
			b.Fatalf("commit: %+v", done)
		}
		send(b, c, protocol.DropRequest{Op: protocol.DropRemove, ID: a.ID})
		if gone := dropAnswer(b, c); !gone.OK {
			b.Fatalf("rm: %+v", gone)
		}
	}
	b.StopTimer()
	reportCPU(b, cpu, int64(b.N)*benchDropFile)
}

// One 64 MiB file taken from the drop zone, whole.
func BenchmarkDropGet(b *testing.B) {
	h := start(b, benchLimits())
	c := h.dropSession()
	c.SetDeadline(time.Time{})
	send(b, c, protocol.DropRequest{Op: protocol.DropPut, Name: "bench", Size: benchDropFile, Encoding: protocol.EncodingNone})
	a := dropAnswer(b, c)
	chunk := randomBytes(b, protocol.MaxDropChunk)
	for range benchDropFile / protocol.MaxDropChunk {
		writeChunk(b, c, chunk)
	}
	endChunks(b, c)
	send(b, c, protocol.DropRequest{Op: protocol.DropCommit, SHA256: testSHA})
	if done := dropAnswer(b, c); !done.OK {
		b.Fatalf("commit: %+v", done)
	}
	b.SetBytes(benchDropFile)
	done := make(chan error, 1)
	cpu := cpuClock()
	b.ResetTimer()
	for range b.N {
		send(b, c, protocol.DropRequest{Op: protocol.DropGet, ID: a.ID})
		if got := dropAnswer(b, c); !got.OK {
			b.Fatalf("get: %+v", got)
		}
		drain(c, benchDropFile, done)
		if err := <-done; err != nil {
			b.Fatal(err)
		}
	}
	b.StopTimer()
	reportCPU(b, cpu, int64(b.N)*benchDropFile)
}
