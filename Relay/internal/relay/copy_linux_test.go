//go:build linux

package relay

import (
	"bytes"
	"crypto/rand"
	"net"
	"os"
	"runtime"
	"strings"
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
	writer, src := tcpPair(t)
	dst, reader := tcpPair(t)
	want := make([]byte, 24*pipeBytes+12345)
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
