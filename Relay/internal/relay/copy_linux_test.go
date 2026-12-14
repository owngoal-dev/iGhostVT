//go:build linux

package relay

import (
	"bytes"
	"crypto/rand"
	"io"
	"net"
	"os"
	"runtime"
	"strings"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

// Quiet splices hold no pipe, and both halves of every splice move bytes
// in the kernel. io.Copy would splice too, holding two pipes per splice
// for its whole life; a copy through a buffer would hold none and splice
// nothing.
func TestQuietSplicesHoldNoPipes(t *testing.T) {
	l := fastLimits()
	l.RatePerIP = 0
	h := start(t, l)
	hs := h.register(hostA, newKey(t), "")
	before := pipeFDs(t)
	const splices = 40
	for range splices {
		h.openQuietSplice(hs)
	}
	waitFor(t, func() bool { return goroutinesIn("relay.spliceConn(") >= 2*splices })
	if held := pipeFDs(t) - before; held > 2*sparePipeCount {
		t.Fatalf("%d quiet splices hold %d pipe ends", splices, held)
	}
}

// Many pipes' worth, to a reader that starts late enough for the sockets
// to fill and the pump to wait, then the source's end.
func TestSpliceConnMovesEverything(t *testing.T) {
	moveAll(t, 24*pipeBytes+12345)
}

// A copy that spliced bulk gives its pipe back before it waits, however
// the bulk ended: a burst just over the read buffer (read, then the tail
// spliced), or a large one, then a keystroke.
func TestSpliceConnGivesBackItsPipeWhenQuiet(t *testing.T) {
	for _, tc := range []struct {
		name      string
		bulk      int
		keystroke bool
	}{
		{name: "just over the buffer", bulk: readBytes + 1024},
		{name: "bulk then a keystroke", bulk: 512 << 10, keystroke: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			emptySpares(t)
			var opened atomic.Int32
			swapOpenPipe(t, func() (kernelPipe, error) {
				opened.Add(1)
				return openPipe()
			})
			writer, src := tcpPair(t)
			dst, reader := tcpPair(t)
			// Queued before the copy looks, so its first read fills.
			go writer.Write(make([]byte, tc.bulk))
			time.Sleep(100 * time.Millisecond)
			go spliceConn(dst.(*net.TCPConn), src.(*net.TCPConn))
			receive := func(want int) {
				t.Helper()
				buf := make([]byte, 64<<10)
				reader.SetReadDeadline(time.Now().Add(5 * time.Second))
				for got := 0; got < want; {
					n, err := reader.Read(buf)
					got += n
					if err != nil {
						t.Fatal(err)
					}
				}
			}
			receive(tc.bulk)
			if tc.keystroke {
				time.Sleep(50 * time.Millisecond)
				writer.Write([]byte("x"))
				receive(1)
			}
			time.Sleep(50 * time.Millisecond)
			if opened.Load() == 0 {
				t.Fatal("nothing was spliced")
			}
			if spare := len(sparePipes); spare != int(opened.Load()) {
				t.Fatalf("the quiet copy holds a pipe: %d opened, %d spare", opened.Load(), spare)
			}
		})
	}
}

// Past the pipe budget each burst goes through a buffer, and no small
// pipe is kept for later.
func TestSpliceConnReadsWithoutPipes(t *testing.T) {
	emptySpares(t)
	swapOpenPipe(t, func() (kernelPipe, error) { return kernelPipe{}, errSmallPipe })
	moveAll(t, 4*pipeBytes+12345)
	if n := len(sparePipes); n != 0 {
		t.Fatalf("%d pipes kept", n)
	}
}

// A socket the kernel will not splice from is read instead, from the
// first burst on, and splice is not tried again.
func TestSpliceConnReadsWhenSpliceRefused(t *testing.T) {
	emptySpares(t)
	path := t.TempDir() + "/not-a-pipe"
	if err := os.WriteFile(path, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	opened := 0
	swapOpenPipe(t, func() (kernelPipe, error) {
		// Splice between a socket and something that is not a pipe is
		// EINVAL, as a sandbox refusing splice would make it.
		opened++
		r, err := syscall.Open(path, syscall.O_RDWR|syscall.O_CLOEXEC, 0)
		if err != nil {
			return kernelPipe{}, err
		}
		w, err := syscall.Open(path, syscall.O_RDWR|syscall.O_CLOEXEC, 0)
		if err != nil {
			syscall.Close(r)
			return kernelPipe{}, err
		}
		return kernelPipe{r: r, w: w}, nil
	})
	moveAll(t, 4*pipeBytes+12345)
	if opened != 1 {
		t.Fatalf("splice tried with %d pipes", opened)
	}
}

// read(2) steps over a TCP urgent byte and goes on; splice stops at it for
// good, saying there is nothing to read, or that the source ended. Urgent
// data after a few bytes, which are read, and after bulk, which is
// spliced, arriving with the copy waiting, all queued before it looks, or
// queued with the end.
func TestSpliceConnStepsOverUrgentData(t *testing.T) {
	bulk := make([]byte, 256<<10)
	rand.Read(bulk)
	for _, prefix := range []struct {
		name  string
		bytes []byte
	}{
		{"few", []byte("a")},
		{"bulk", append(bulk, 'a')},
	} {
		for _, tc := range []struct {
			name          string
			queued, ended bool
		}{
			{name: "arriving"},
			{name: "queued", queued: true},
			{name: "queued then ended", queued: true, ended: true},
		} {
			t.Run(prefix.name+" "+tc.name, func(t *testing.T) {
				writer, src := tcpPair(t)
				dst, reader := tcpPair(t)
				done := make(chan error, 1)
				copyAll := func() {
					err := spliceConn(dst.(*net.TCPConn), src.(*net.TCPConn))
					dst.(*net.TCPConn).CloseWrite()
					done <- err
				}
				pause := func() {
					if !tc.queued {
						time.Sleep(20 * time.Millisecond)
					}
				}
				if !tc.queued {
					go copyAll()
				}
				go func() {
					writer.Write(prefix.bytes)
					pause()
					sendUrgent(t, writer, 'b')
					pause()
					writer.Write([]byte("cdef"))
					if tc.ended {
						writer.(*net.TCPConn).CloseWrite()
					}
				}()
				if tc.queued {
					time.Sleep(100 * time.Millisecond)
					go copyAll()
				}
				want := append(append([]byte{}, prefix.bytes...), "cdef"...)
				reader.SetReadDeadline(time.Now().Add(5 * time.Second))
				got := make([]byte, 0, len(want))
				buf := make([]byte, 64<<10)
				for len(got) < len(want) {
					n, err := reader.Read(buf)
					got = append(got, buf[:n]...)
					if err != nil {
						t.Fatalf("after %d of %d bytes: %v", len(got), len(want), err)
					}
				}
				if !bytes.Equal(got, want) {
					t.Fatalf("the bytes differ; last ones %q", got[max(0, len(got)-8):])
				}
				if tc.ended {
					if n, err := reader.Read(buf); n != 0 || err != io.EOF {
						t.Fatalf("after the bytes: %d, %v", n, err)
					}
					if err := <-done; err != nil {
						t.Fatal(err)
					}
				}
			})
		}
	}
}

// moveAll sends size random bytes through spliceConn to a reader that
// starts late, and checks that they all arrive and the copy ends with its
// source.
func moveAll(t *testing.T, size int) {
	t.Helper()
	writer, src := tcpPair(t)
	dst, reader := tcpPair(t)
	want := make([]byte, size)
	rand.Read(want)
	go func() {
		writer.Write(want)
		writer.Close()
	}()
	done := make(chan error, 1)
	go func() { done <- spliceConn(dst.(*net.TCPConn), src.(*net.TCPConn)) }()

	time.Sleep(200 * time.Millisecond)
	got := make([]byte, 0, len(want))
	buf := make([]byte, 64<<10)
	for len(got) < len(want) {
		n, err := reader.Read(buf)
		got = append(got, buf[:n]...)
		if err != nil {
			t.Fatalf("after %d bytes: %v", len(got), err)
		}
	}
	if !bytes.Equal(got, want) {
		t.Fatal("the bytes differ")
	}
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("spliceConn did not end with its source")
	}
}

// Closing the destination while bytes wait for it ends the copy.
func TestSpliceConnEndsWhenClosed(t *testing.T) {
	writer, src := tcpPair(t)
	dst, _ := tcpPair(t)
	go writer.Write(make([]byte, 16*pipeBytes))
	done := make(chan error, 1)
	go func() { done <- spliceConn(dst.(*net.TCPConn), src.(*net.TCPConn)) }()
	time.Sleep(100 * time.Millisecond)
	dst.Close()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("no error from a closed destination")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("spliceConn did not end")
	}
}

// emptySpares closes the spare pipes, now and after the test.
func emptySpares(t *testing.T) {
	empty := func() {
		for {
			select {
			case p := <-sparePipes:
				p.close()
			default:
				return
			}
		}
	}
	empty()
	t.Cleanup(empty)
}

// swapOpenPipe makes new pipes with open for the rest of the test.
func swapOpenPipe(t *testing.T, open func() (kernelPipe, error)) {
	pipeHook.Store(&open)
	pipeRefusedAt.Store(0)
	t.Cleanup(func() {
		pipeHook.Store(nil)
		pipeRefusedAt.Store(0)
	})
}

// sendUrgent sends b as TCP urgent data.
func sendUrgent(t *testing.T, c net.Conn, b byte) {
	t.Helper()
	raw, err := c.(*net.TCPConn).SyscallConn()
	if err != nil {
		t.Fatal(err)
	}
	var sendErr error
	if err := raw.Write(func(fd uintptr) bool {
		sendErr = syscall.Sendto(int(fd), []byte{b}, syscall.MSG_OOB, nil)
		return sendErr != syscall.EAGAIN
	}); err != nil {
		t.Fatal(err)
	}
	if sendErr != nil {
		t.Fatal(sendErr)
	}
}

func tcpPair(t *testing.T) (net.Conn, net.Conn) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	a, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	b, err := ln.Accept()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		a.Close()
		b.Close()
	})
	return a, b
}

// pipeFDs counts this process's open pipe ends.
func pipeFDs(t *testing.T) int {
	t.Helper()
	entries, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, e := range entries {
		if target, err := os.Readlink("/proc/self/fd/" + e.Name()); err == nil && strings.HasPrefix(target, "pipe:") {
			n++
		}
	}
	return n
}

// goroutinesIn counts the goroutines with frame on their stacks.
func goroutinesIn(frame string) int {
	buf := make([]byte, 1<<20)
	for {
		n := runtime.Stack(buf, true)
		if n < len(buf) {
			buf = buf[:n]
			break
		}
		buf = make([]byte, 2*len(buf))
	}
	return bytes.Count(buf, []byte(frame))
}
