package relay

import (
	"bytes"
	"crypto/ecdsa"
	"encoding/json"
	"errors"
	"io"
	"net"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/owngoal-dev/iGhostVT/Relay/internal/protocol"
)

// parkRequest is a `park` for hostID signed with key over nonce.
func (h *harness) parkRequest(hostID string, key *ecdsa.PrivateKey, nonce string) protocol.Request {
	return protocol.Request{Role: protocol.RolePark, HostID: hostID,
		HostSig: sign(h.t, key, protocol.SignedMessage(protocol.RolePark, h.id, nonce, hostID))}
}

// park parks a leg for hostID signed with key and expects reason ("" for
// ok). An ok leg is returned once a client can be joined to it.
func (h *harness) park(hostID string, key *ecdsa.PrivateKey, reason string) net.Conn {
	h.t.Helper()
	c, hello := h.control(protocol.Version)
	send(h.t, c, h.parkRequest(hostID, key, hello.Nonce))
	a := answer(h.t, c)
	if reason == "" && !a.OK || reason != "" && a.Reason != reason {
		h.t.Fatalf("park %s: got %+v, want %q", hostID, a, reason)
	}
	if reason == "" {
		waitFor(h.t, func() bool { return h.joinable(c) })
	}
	return c
}

// joinable says whether the relay's end of c is parked for a client.
func (h *harness) joinable(c net.Conn) bool {
	h.s.mu.Lock()
	defer h.s.mu.Unlock()
	for _, hc := range h.s.hosts {
		for _, pl := range hc.parked {
			if pl.conn.RemoteAddr().String() == c.LocalAddr().String() {
				return true
			}
		}
	}
	return false
}

// joined reads the `incoming` that joins a client to leg.
func joined(t testing.TB, leg net.Conn) protocol.Message {
	t.Helper()
	var m protocol.Message
	readJSON(t, leg, &m)
	if m.Type != "incoming" || m.Ticket != "" {
		t.Fatalf("got %+v", m)
	}
	return m
}

func readExactly(t testing.TB, c net.Conn, n int) []byte {
	t.Helper()
	got := make([]byte, n)
	if _, err := io.ReadFull(c, got); err != nil {
		t.Fatalf("read %d bytes: %v", n, err)
	}
	return got
}

// expectQuiet fails if c gets a byte within d.
func expectQuiet(t testing.TB, c net.Conn, d time.Duration) {
	t.Helper()
	c.SetReadDeadline(time.Now().Add(d))
	n, err := c.Read(make([]byte, 1))
	var ne net.Error
	if n > 0 || !errors.As(err, &ne) || !ne.Timeout() {
		t.Fatalf("expected nothing, got %d bytes, %v", n, err)
	}
	c.SetReadDeadline(time.Now().Add(10 * time.Second))
}

func TestHelloOffersParking(t *testing.T) {
	h := start(t, fastLimits())
	if _, hello := h.control(protocol.Version); hello.ParkLegs != 2 {
		t.Fatalf("%+v", hello)
	}
	l := fastLimits()
	l.ParkedPerHost = 0
	off := start(t, l)
	c := off.dial()
	c.Write(append([]byte(protocol.Magic), protocol.Version))
	body, err := protocol.ReadFrame(c)
	if err != nil {
		t.Fatal(err)
	}
	var keys map[string]any
	json.Unmarshal(body, &keys)
	if _, ok := keys["parkLegs"]; ok || len(keys) != 4 {
		t.Fatalf("a relay that parks nothing says so: %s", body)
	}
	key := newKey(t)
	off.register(hostA, key, "")
	off.park(hostA, key, protocol.ReasonFull)
}

// A client is joined to a parked leg at once: the host's control
// connection hears nothing, and the leg gets `incoming` and the client's
// bytes, then carries the splice both ways.
func TestParkedLegJoinsClient(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	if st := h.s.Status(); st.ParkedLegs != 1 {
		t.Fatalf("%+v", st)
	}

	client, sent := h.client(strings.ToLower(hostA)+".", []byte("more"))
	if m := joined(t, leg); m.From != "127.0.0.1" {
		t.Fatalf("%+v", m)
	}
	if got := readExactly(t, leg, len(sent)); !bytes.Equal(got, sent) {
		t.Fatalf("host got %q", got)
	}
	leg.Write([]byte("server hello"))
	if got := readExactly(t, client, len("server hello")); string(got) != "server hello" {
		t.Fatalf("client got %q", got)
	}
	big := bytes.Repeat([]byte("x"), 300*1024)
	go client.Write(big)
	if got := readExactly(t, leg, len(big)); !bytes.Equal(got, big) {
		t.Fatal("bulk to the host")
	}
	go leg.Write(big)
	if got := readExactly(t, client, len(big)); !bytes.Equal(got, big) {
		t.Fatal("bulk to the client")
	}
	expectQuiet(t, hs.conn, 200*time.Millisecond)
	if st := h.s.Status(); st.Splices != 1 || st.PendingTickets != 0 || st.ParkedLegs != 0 {
		t.Fatalf("%+v", st)
	}
	client.Close()
	expectClosed(t, leg)
	waitFor(t, func() bool { return h.s.Status().Splices == 0 })
}

// Bytes a client sends after the join reach the host at once, before it
// has answered, in case it needs them to; and after the answer as ever.
func TestJoinedLegPassesClientBytesBeforeAnswer(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	client, sent := h.client(hostA, nil)
	joined(t, leg)
	readExactly(t, leg, len(sent))
	client.Write([]byte("early"))
	if got := readExactly(t, leg, len("early")); string(got) != "early" {
		t.Fatalf("host got %q", got)
	}
	leg.Write([]byte("answer"))
	readExactly(t, client, len("answer"))
	client.Write([]byte("late"))
	if got := readExactly(t, leg, len("late")); string(got) != "late" {
		t.Fatalf("host got %q", got)
	}
}

func TestParkNeedsTheHostKey(t *testing.T) {
	h := start(t, fastLimits())
	keyA, keyB := newKey(t), newKey(t)
	hs := h.register(hostA, keyA, "")
	h.register(hostB, keyB, "")
	h.park(hostA, keyB, protocol.ReasonHostKey)      // another host's key
	h.park(hostA, newKey(t), protocol.ReasonHostKey) // nobody's
	h.park(hostA, h.member, protocol.ReasonHostKey)  // the relay's members'
	h.park("4C0FFEE0-0B3D-4C5E-8F90-123456789ABC", keyA, protocol.ReasonInvalid)
	h.park("not-a-uuid", keyA, protocol.ReasonInvalid)
	c, _ := h.control(protocol.Version)
	send(t, c, protocol.Request{Role: protocol.RolePark, HostID: hostA})
	if a := answer(t, c); a.Reason != protocol.ReasonInvalid {
		t.Fatalf("unsigned: %+v", a)
	}
	// A signature for another role, or another relay, is no park.
	c, hello := h.control(protocol.Version)
	req := h.parkRequest(hostA, keyA, hello.Nonce)
	req.HostSig = sign(t, keyA, protocol.SignedMessage(protocol.RoleHost, h.id, hello.Nonce, hostA))
	send(t, c, req)
	if a := answer(t, c); a.Reason != protocol.ReasonHostKey {
		t.Fatalf("another role: %+v", a)
	}
	c, hello = h.control(protocol.Version)
	req.HostSig = sign(t, keyA, protocol.SignedMessage(protocol.RolePark, "ANOTHER-RELAY", hello.Nonce, hostA))
	send(t, c, req)
	if a := answer(t, c); a.Reason != protocol.ReasonHostKey {
		t.Fatalf("another relay: %+v", a)
	}
	if st := h.s.Status(); st.ParkedLegs != 0 {
		t.Fatalf("%+v", st)
	}
	// Nothing was parked: the client goes the old way.
	h.client(hostA, nil)
	if m := hs.incoming(t); m.Ticket == "" {
		t.Fatalf("%+v", m)
	}
}

// A park signed over one connection's nonce is no good on another.
func TestParkNonceReplay(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	h.register(hostA, key, "")
	_, first := h.control(protocol.Version)
	req := h.parkRequest(hostA, key, first.Nonce)
	c, _ := h.control(protocol.Version)
	send(t, c, req)
	if a := answer(t, c); a.Reason != protocol.ReasonHostKey {
		t.Fatalf("%+v", a)
	}
	expectClosed(t, c)
}

func TestParkLimits(t *testing.T) {
	l := fastLimits()
	l.ParkedLegs = 3
	h := start(t, l)
	keyA, keyB := newKey(t), newKey(t)
	h.register(hostA, keyA, "")
	h.register(hostB, keyB, "")
	first := h.park(hostA, keyA, "")
	h.park(hostA, keyA, "")
	h.park(hostA, keyA, protocol.ReasonFull) // two a host
	h.park(hostB, keyB, "")
	h.park(hostB, keyB, protocol.ReasonFull) // three in all
	if st := h.s.Status(); st.ParkedLegs != 3 {
		t.Fatalf("%+v", st)
	}
	// A leg that goes frees its slot.
	first.Close()
	waitFor(t, func() bool { return h.s.Status().ParkedLegs == 2 })
	h.park(hostB, keyB, "")
	// So does one joined to a client.
	h.client(hostB, nil)
	waitFor(t, func() bool { return h.s.Status().ParkedLegs == 2 })
	h.park(hostA, keyA, "")
}

// A client is only ever joined to a leg its own host parked.
func TestClientJoinsOnlyItsHost(t *testing.T) {
	h := start(t, fastLimits())
	keyA := newKey(t)
	h.register(hostA, keyA, "")
	hsB := h.register(hostB, newKey(t), "")
	legA := h.park(hostA, keyA, "")
	h.client(hostB, nil)
	if m := hsB.incoming(t); m.Ticket == "" {
		t.Fatalf("%+v", m)
	}
	expectQuiet(t, legA, 200*time.Millisecond)
	if !h.joinable(legA) {
		t.Fatal("A's leg was taken")
	}
}

func TestParkedLegExpires(t *testing.T) {
	l := fastLimits()
	l.ParkLife = 200 * time.Millisecond
	h := start(t, l)
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	expectClosed(t, leg)
	if st := h.s.Status(); st.ParkedLegs != 0 {
		t.Fatalf("%+v", st)
	}
	h.client(hostA, nil)
	if m := hs.incoming(t); m.Ticket == "" {
		t.Fatalf("%+v", m)
	}
}

func TestParkedLegClosedByHost(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	leg.Close()
	waitFor(t, func() bool { return h.s.Status().ParkedLegs == 0 })
	h.client(hostA, nil)
	if m := hs.incoming(t); m.Ticket == "" {
		t.Fatalf("%+v", m)
	}
}

// A host that speaks on a leg no client was joined to loses the leg.
func TestParkedLegSpeakingOutOfTurn(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	leg.Write([]byte("hello?"))
	expectClosed(t, leg)
	waitFor(t, func() bool { return h.s.Status().ParkedLegs == 0 })
}

// acceptFallback expects the client joined to a leg that failed to be
// offered as a ticket, accepts it, and checks the new leg gets every byte
// the client sent.
func (h *harness) acceptFallback(hs *host, key *ecdsa.PrivateKey, client net.Conn, sent []byte) net.Conn {
	h.t.Helper()
	m := hs.incoming(h.t)
	if m.Ticket == "" || m.From != "127.0.0.1" {
		h.t.Fatalf("%+v", m)
	}
	leg, a := h.accept(m.Ticket, key)
	if !a.OK {
		h.t.Fatalf("%+v", a)
	}
	if got := readExactly(h.t, leg, len(sent)); !bytes.Equal(got, sent) {
		h.t.Fatalf("host got %q", got)
	}
	leg.Write([]byte("server hello"))
	if got := readExactly(h.t, client, len("server hello")); string(got) != "server hello" {
		h.t.Fatalf("client got %q", got)
	}
	return leg
}

// A joined leg that ends before the host answered loses the client
// nothing: it is offered as a ticket, with every byte it sent.
func TestJoinedLegClosedFallsBackToTicket(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	client, sent := h.client(hostA, []byte("more"))
	joined(t, leg)
	readExactly(t, leg, len(sent))
	client.Write([]byte("early"))
	leg.Close()
	h.acceptFallback(hs, key, client, append(sent, "early"...))
	if st := h.s.Status(); st.Splices != 1 || st.PendingTickets != 0 || st.ParkedLegs != 0 {
		t.Fatalf("%+v", st)
	}
}

// So does one the host never answers on.
func TestJoinedLegSilentFallsBackToTicket(t *testing.T) {
	l := fastLimits()
	l.JoinWait = 200 * time.Millisecond
	h := start(t, l)
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	client, sent := h.client(hostA, nil)
	joined(t, leg)
	readExactly(t, leg, len(sent))
	h.acceptFallback(hs, key, client, sent)
	expectClosed(t, leg)
}

// Legs die with their registration, and a client joined to one the host
// had not answered on goes to the registration that replaced it.
func TestLegsDieWithTheirRegistration(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	h.register(hostA, key, "")
	idle := h.park(hostA, key, "")
	leg := h.park(hostA, key, "")
	client, sent := h.client(hostA, nil)
	joined(t, leg)
	readExactly(t, leg, len(sent))

	again := h.register(hostA, key, "")
	expectClosed(t, idle)
	h.acceptFallback(again, key, client, sent)
	expectClosed(t, leg)
	if st := h.s.Status(); st.ParkedLegs != 0 {
		t.Fatalf("%+v", st)
	}

	// And with the host going away; a leg parked then is refused.
	parked := h.park(hostA, key, "")
	again.conn.Close()
	expectClosed(t, parked)
	waitFor(t, func() bool { return h.s.Status().ParkedLegs == 0 })
	h.park(hostA, key, protocol.ReasonInvalid)
}

func TestClientGoneWhileJoined(t *testing.T) {
	h := start(t, fastLimits())
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	client, _ := h.client(hostA, nil)
	joined(t, leg)
	client.Close()
	expectClosed(t, leg)
	waitFor(t, func() bool { return h.s.Status().Splices == 0 })
	expectQuiet(t, hs.conn, 200*time.Millisecond)
}

// Clients, parks, answers and failures all at once, for the race detector
// and the books: when it is over the relay holds nothing.
func TestParkChurn(t *testing.T) {
	l := fastLimits()
	l.JoinWait = 100 * time.Millisecond
	h := start(t, l)
	key := newKey(t)
	hs := h.register(hostA, key, "")
	tickets := make(chan string, 64)
	go func() {
		for {
			var m protocol.Message
			body, err := protocol.ReadFrame(hs.conn)
			if err != nil {
				close(tickets)
				return
			}
			json.Unmarshal(body, &m)
			if m.Ticket != "" {
				tickets <- m.Ticket
			}
		}
	}()
	var wg sync.WaitGroup
	// The host: parks legs and does one of three things with each.
	for worker := range 2 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := range 20 {
				c, hello := h.control(protocol.Version)
				send(t, c, h.parkRequest(hostA, key, hello.Nonce))
				var a protocol.Answer
				if body, err := protocol.ReadFrame(c); err != nil || json.Unmarshal(body, &a) != nil || !a.OK {
					c.Close()
					time.Sleep(5 * time.Millisecond)
					continue
				}
				switch (worker + i) % 3 {
				case 0: // answers whoever is joined
					c.SetReadDeadline(time.Now().Add(300 * time.Millisecond))
					if _, err := protocol.ReadFrame(c); err == nil {
						c.Write([]byte("answer"))
						io.Copy(io.Discard, c)
					}
				case 1: // goes away
				case 2: // never answers
					c.SetReadDeadline(time.Now().Add(300 * time.Millisecond))
					io.Copy(io.Discard, c)
				}
				c.Close()
			}
		}()
	}
	// The host's call backs, for clients whose join fell through.
	go func() {
		for ticket := range tickets {
			go func() {
				leg, a := h.accept(ticket, key)
				if a.OK {
					leg.Write([]byte("answer"))
					io.Copy(io.Discard, leg)
				}
				leg.Close()
			}()
		}
	}()
	// The clients: each wants an answer, then leaves.
	answered := 0
	var mu sync.Mutex
	for range 40 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			client, _ := h.client(hostA, nil)
			client.SetReadDeadline(time.Now().Add(5 * time.Second))
			got := make([]byte, len("answer"))
			if _, err := io.ReadFull(client, got); err == nil && string(got) == "answer" {
				mu.Lock()
				answered++
				mu.Unlock()
			}
			client.Close()
		}()
		time.Sleep(5 * time.Millisecond)
	}
	wg.Wait()
	if answered != 40 {
		t.Errorf("%d of 40 clients were answered", answered)
	}
	waitFor(t, func() bool {
		st := h.s.Status()
		return st.Splices == 0 && st.PendingTickets == 0 && st.ParkedLegs == 0
	})
}

// A leg parked over a slow link gets that link's round trips on top of
// JoinWait to answer: otherwise every join to a host farther away than
// JoinWait would be given up, and its client would wait JoinWait longer
// than a call back takes.
func TestJoinWaitAllowsForTheLegsRoundTrip(t *testing.T) {
	l := fastLimits()
	l.JoinWait = 200 * time.Millisecond
	h := start(t, l)
	key := newKey(t)
	hs := h.register(hostA, key, "")
	const roundTrip = 300 * time.Millisecond
	leg, hello := h.control(protocol.Version)
	time.Sleep(roundTrip)
	send(t, leg, h.parkRequest(hostA, key, hello.Nonce))
	if a := answer(t, leg); !a.OK {
		t.Fatalf("%+v", a)
	}
	waitFor(t, func() bool { return h.joinable(leg) })
	client, sent := h.client(hostA, nil)
	joined(t, leg)
	readExactly(t, leg, len(sent))
	time.Sleep(roundTrip + 100*time.Millisecond)
	leg.Write([]byte("answer"))
	if got := readExactly(t, client, len("answer")); string(got) != "answer" {
		t.Fatalf("client got %q", got)
	}
	expectQuiet(t, hs.conn, 200*time.Millisecond)
}

// The host's answer and JoinWait running out can land together. A join
// given up stays given up, whatever the read brought: its client goes the
// old way, and never gets the start of an answer from a leg the relay has
// closed.
func TestJoinGivenUpAsTheAnswerArrives(t *testing.T) {
	h := start(t, fastLimits())
	expireJoined := func(pl *parkedLeg) { h.s.expire(pl, true) }
	parkedReadHook.Store(&expireJoined)
	defer parkedReadHook.Store(nil)
	key := newKey(t)
	hs := h.register(hostA, key, "")
	leg := h.park(hostA, key, "")
	client, sent := h.client(hostA, nil)
	joined(t, leg)
	readExactly(t, leg, len(sent))
	leg.Write([]byte("answer"))
	h.acceptFallback(hs, key, client, sent)
	expectClosed(t, leg)
}
