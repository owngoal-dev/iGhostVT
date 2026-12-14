package relay

import (
	"net"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/owngoal-dev/iGhostVT/Relay/internal/clienthello"
	"github.com/owngoal-dev/iGhostVT/Relay/internal/protocol"
)

// A registered host may keep a few signed legs parked here (RolePark), so
// an app's connection is joined to one the moment its ClientHello is in,
// instead of waiting for `incoming` to reach the host and the host's call
// back to come in: two round trips between relay and host less.
//
// A leg belongs to the registration it was parked under, is joined only to
// a client that named that host, and closes with the registration. A join
// is tentative until the host's first byte comes back on the leg: until
// then the splice keeps every client byte, and a leg that ends, or stays
// silent for JoinWait and two of its round trips, has its client offered
// a ticket the old way. So a leg dying never costs a client its connection.

// parkedLeg is one host connection waiting for a client, then joined to one
// until the host answers on it.
type parkedLeg struct {
	host *hostConn // the registration it was parked under
	conn net.Conn
	rtt  time.Duration // from the relay's hello to the host's request

	// Guarded by Server.mu.
	parked  bool        // in host.parked, waiting for a client
	timer   *time.Timer // while parked its expiry; once joined, how long the host has to answer
	sp      *splice     // the client it was joined to; nil while parked
	settled bool        // what became of it is decided: answered, given up, or closed
}

// park takes a registered host's leg. The signature covers this
// connection's nonce, so a request seen once is no use on another; rtt is
// how long the request took after the hello.
func (s *Server) park(conn net.Conn, relayID, nonce string, req protocol.Request, rtt time.Duration) {
	if !clienthello.IsUUID(req.HostID) || req.HostSig == "" {
		refuse(conn, protocol.ReasonInvalid)
		return
	}
	key := strings.ToLower(req.HostID)
	s.mu.Lock()
	h := s.hosts[key]
	s.mu.Unlock()
	if h == nil {
		refuse(conn, protocol.ReasonInvalid)
		return
	}
	if !protocol.Verify(h.pub, protocol.SignedMessage(protocol.RolePark, relayID, nonce, req.HostID), req.HostSig) {
		refuse(conn, protocol.ReasonHostKey)
		return
	}

	// The slot is taken before the `ok` and the leg made joinable after
	// it, so the `incoming` that joins a client never goes first.
	s.mu.Lock()
	reason := ""
	switch {
	case s.closed || s.hosts[key] != h:
		reason = protocol.ReasonInvalid
	case h.parkedCount >= s.limits.ParkedPerHost || s.parked >= s.limits.ParkedLegs:
		reason = protocol.ReasonFull
	default:
		h.parkedCount++
		s.parked++
	}
	s.mu.Unlock()
	if reason != "" {
		refuse(conn, reason)
		return
	}
	conn.SetWriteDeadline(time.Now().Add(s.limits.WriteTimeout))
	err := protocol.WriteFrame(conn, protocol.Answer{OK: true})
	conn.SetDeadline(time.Time{})

	pl := &parkedLeg{host: h, conn: conn, rtt: rtt}
	s.mu.Lock()
	if err != nil || s.closed || s.hosts[key] != h {
		h.parkedCount--
		s.parked--
		s.mu.Unlock()
		conn.Close()
		return
	}
	pl.parked = true
	h.parked = append(h.parked, pl)
	pl.timer = time.AfterFunc(s.limits.ParkLife, func() { s.expire(pl, false) })
	s.mu.Unlock()
	s.serveParked(pl)
}

// unparkLocked makes a parked leg no longer joinable and frees its slot.
func (s *Server) unparkLocked(pl *parkedLeg) {
	if !pl.parked {
		return
	}
	pl.parked = false
	h := pl.host
	h.parked = slices.DeleteFunc(h.parked, func(other *parkedLeg) bool { return other == pl })
	h.parkedCount--
	s.parked--
}

// takeParkedLocked unparks one of h's legs for a client, the one parked
// last, or returns nil.
func (s *Server) takeParkedLocked(h *hostConn) *parkedLeg {
	if len(h.parked) == 0 {
		return nil
	}
	pl := h.parked[len(h.parked)-1]
	s.unparkLocked(pl)
	pl.timer.Stop()
	pl.timer = nil
	return pl
}

// joinLocked records that pl now carries sp.
func (s *Server) joinLocked(pl *parkedLeg, sp *splice) {
	pl.sp = sp
	pl.host.joining[pl] = struct{}{}
}

// join sends the host the joined client: `incoming` with where it comes
// from, then the bytes it has sent. Then the host has JoinWait to answer,
// and two of the leg's round trips more: the answer takes one, and a host
// farther away than JoinWait would otherwise never be answered in time.
func (s *Server) join(pl *parkedLeg, sp *splice) {
	frame, _ := protocol.EncodeFrame(protocol.Message{Type: "incoming", From: sp.from})
	sp.mu.Lock()
	out := append(frame, sp.pending...)
	sp.mu.Unlock()
	pl.conn.SetWriteDeadline(time.Now().Add(s.limits.WriteTimeout))
	_, err := pl.conn.Write(out)
	pl.conn.SetWriteDeadline(time.Time{})
	if err != nil {
		pl.conn.Close() // serveParked offers the client a ticket
		return
	}
	s.mu.Lock()
	if !pl.settled {
		pl.timer = time.AfterFunc(s.limits.JoinWait+2*pl.rtt, func() { s.expire(pl, true) })
	}
	s.mu.Unlock()
}

// expire closes a leg that waited too long: parked past ParkLife (joined
// false), or joined and unanswered past JoinWait (joined true). A leg that
// was joined or answered meanwhile is left alone.
func (s *Server) expire(pl *parkedLeg, joined bool) {
	s.mu.Lock()
	late := !pl.settled && (pl.sp != nil) == joined
	if late {
		pl.settled = true
		s.unparkLocked(pl)
	}
	s.mu.Unlock()
	if late {
		pl.conn.Close()
	}
}

// parkedReadHook, when set, runs between a parked leg's read and what the
// relay makes of it; for tests.
var parkedReadHook atomic.Pointer[func(*parkedLeg)]

// serveParked waits on a parked leg for its first byte. While it is
// parked, anything ends it: the host closing it, the relay closing it, the
// host speaking out of turn. Once it is joined, the host's answer makes it
// the client's for good and the rest is copied as any splice's; an end
// before that, or a join given up as the answer came, sends the client the
// old way. It reads one byte, so a leg parked for minutes holds no buffer.
func (s *Server) serveParked(pl *parkedLeg) {
	var first [1]byte
	n, _ := pl.conn.Read(first[:])
	if hook := parkedReadHook.Load(); hook != nil {
		(*hook)(pl)
	}
	s.mu.Lock()
	s.unparkLocked(pl)
	delete(pl.host.joining, pl)
	if pl.timer != nil {
		pl.timer.Stop()
	}
	sp := pl.sp
	answered := n > 0 && !pl.settled
	pl.settled = true
	s.mu.Unlock()
	if sp == nil {
		pl.conn.Close()
		return
	}
	if answered && sp.commit(pl.conn) {
		defer sp.finish()
		if _, err := sp.client.Write(first[:n]); err == nil {
			copyConn(sp.client, pl.conn)
		}
		return
	}
	pl.conn.Close()
	sp.offerTicket()
}

// commit makes leg the splice's for good once the host has answered on it:
// the client's bytes it was sent need no keeping. False when the client has
// gone.
func (sp *splice) commit(leg net.Conn) bool {
	sp.mu.Lock()
	defer sp.mu.Unlock()
	if sp.done {
		return false
	}
	sp.pending = nil
	sp.trial, sp.leg = nil, leg
	return true
}
