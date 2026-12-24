package relay

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"io"
	"net"
	"sync"
	"time"

	"github.com/owngoal-dev/iGhostVT/Relay/internal/clienthello"
	"github.com/owngoal-dev/iGhostVT/Relay/internal/protocol"
)

// holdBuffer is what a client read takes before the host's accept, while
// the relay keeps the bytes for it. After the accept copyConn moves them,
// on Linux bulk in the kernel, with nothing held while the splice is quiet.
const holdBuffer = 4 * 1024

// splice is one app connection from its ClientHello on: first joined to a
// parked leg (park.go) or a ticket waiting for the host's accept, then the
// two legs copied both ways. A join that fails before the host answers on
// it falls back to a ticket. It holds one of the Splices slots for its
// whole life, and finish gives it back exactly once, however it ends.
type splice struct {
	s      *Server
	client net.Conn
	from   string // the client's address, for the host

	// Guarded by Server.mu.
	ticket   string      // "" until one is offered
	host     *hostConn   // the registration the ticket was offered to, or whose leg it was joined to
	timer    *time.Timer // the ticket's life; nil before one is offered
	finished bool

	mu sync.Mutex
	// Client bytes read before the accept, or before the host answered on
	// a joined leg, which has been sent them too.
	pending []byte
	trial   net.Conn // a joined leg the host has not answered on yet
	leg     net.Conn // the host's connection, once it is the splice's for good
	done    bool

	once sync.Once
}

func (s *Server) handleData(conn net.Conn, first byte) {
	if !s.rate.allow(remoteIP(conn), time.Now()) {
		s.release(&s.preSNI)
		conn.Close()
		return
	}
	record, err := clienthello.ReadRecord(io.MultiReader(bytes.NewReader([]byte{first}), conn))
	var id string
	if err == nil {
		id, err = clienthello.HostID(record)
	}
	s.release(&s.preSNI)
	if err != nil {
		conn.Close()
		return
	}

	sp := &splice{s: s, client: conn, pending: record}
	if ip := remoteIP(conn); ip.IsValid() {
		sp.from = ip.String()
	}
	s.mu.Lock()
	h := s.hosts[id]
	if h == nil || s.splices >= s.limits.Splices || s.closed {
		s.mu.Unlock()
		conn.Close()
		return
	}
	sp.host = h
	if pl := s.takeParkedLocked(h); pl != nil {
		s.splices++
		sp.trial = pl.conn
		s.joinLocked(pl, sp)
		s.mu.Unlock()
		conn.SetDeadline(time.Time{})
		s.join(pl, sp)
		go sp.readClient()
		return
	}
	if len(h.tickets) >= s.limits.TicketsPerHost {
		s.mu.Unlock()
		conn.Close()
		return
	}
	s.splices++
	ticket := s.offerLocked(h, sp)
	s.mu.Unlock()

	conn.SetDeadline(time.Time{})
	go sp.readClient()
	if err := s.send(h, protocol.Message{Type: "incoming", Ticket: ticket, From: sp.from}); err != nil {
		s.dropHost(h)
	}
}

// offerTicket sends a client whose join fell through the way clients go
// without parking: a ticket offered to its host's current registration,
// which dials back for it and is sent every byte the client has sent.
func (sp *splice) offerTicket() {
	sp.mu.Lock()
	sp.trial = nil
	sp.mu.Unlock()
	s := sp.s
	s.mu.Lock()
	h := s.hosts[sp.host.key]
	if sp.finished || h == nil || s.closed || len(h.tickets) >= s.limits.TicketsPerHost {
		s.mu.Unlock()
		sp.finish()
		return
	}
	ticket := s.offerLocked(h, sp)
	s.mu.Unlock()
	if err := s.send(h, protocol.Message{Type: "incoming", Ticket: ticket, From: sp.from}); err != nil {
		s.dropHost(h)
	}
}

// offerLocked makes the ticket that offers sp to h, and returns it for the
// `incoming`.
func (s *Server) offerLocked(h *hostConn, sp *splice) string {
	ticket := newTicket()
	sp.host, sp.ticket = h, ticket
	s.tickets[ticket] = sp
	h.tickets[ticket] = sp
	sp.timer = time.AfterFunc(s.limits.TicketLife, sp.finish)
	return ticket
}

func newTicket() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b[:])
}

// readClient is the client→host half. Before the accept it only holds what
// arrives (and notices the client leaving, which kills the ticket), and
// while a joined leg is unanswered it holds it and passes it on; once a
// read finds the host's leg, the rest is copied straight to it.
func (sp *splice) readClient() {
	defer sp.finish()
	if leg := sp.holdClient(); leg != nil {
		copyConn(leg, sp.client)
	}
}

// holdClient reads the client into pending until a read finds the host's
// leg attached, writes that read to the leg, and returns it; nil when the
// splice ends first. What it holds while a joined leg is unanswered also
// goes to that leg at once, in case the host needs it to answer; a leg
// that cannot take it is about to be given up, which serveParked sees to.
func (sp *splice) holdClient() net.Conn {
	buf := make([]byte, holdBuffer)
	for {
		n, err := sp.client.Read(buf)
		if n > 0 {
			sp.mu.Lock()
			leg, trial := sp.leg, sp.trial
			if leg == nil {
				if len(sp.pending)+n > sp.s.limits.PendingBytes {
					sp.mu.Unlock()
					return nil
				}
				sp.pending = append(sp.pending, buf[:n]...)
			}
			sp.mu.Unlock()
			if leg != nil {
				if _, werr := leg.Write(buf[:n]); werr != nil || err != nil {
					return nil
				}
				return leg
			}
			if trial != nil {
				trial.Write(buf[:n])
			}
		}
		if err != nil {
			return nil
		}
	}
}

// attach takes the host's accepted connection: it writes the `ok` frame and
// every client byte held so far, in that order, then starts the host→client
// half. False means the client went first; the caller answers `ticket`.
func (sp *splice) attach(leg net.Conn) bool {
	sp.mu.Lock()
	defer sp.mu.Unlock()
	if sp.done {
		return false
	}
	ok, _ := protocol.EncodeFrame(protocol.Answer{OK: true})
	leg.SetWriteDeadline(time.Now().Add(sp.s.limits.WriteTimeout))
	if _, err := leg.Write(append(ok, sp.pending...)); err != nil {
		sp.leg = leg // finish closes it
		go sp.finish()
		return true
	}
	leg.SetDeadline(time.Time{})
	sp.pending = nil
	sp.leg = leg
	go func() {
		defer sp.finish()
		copyConn(sp.client, leg)
	}()
	return true
}

// finish ends the splice: forgets the ticket if it is still offered, closes
// both legs, and frees the slot. Safe from any goroutine, any number of times.
func (sp *splice) finish() {
	sp.once.Do(func() {
		s := sp.s
		s.mu.Lock()
		sp.finished = true
		delete(s.tickets, sp.ticket)
		delete(sp.host.tickets, sp.ticket)
		if sp.timer != nil {
			sp.timer.Stop()
		}
		s.splices--
		s.mu.Unlock()
		sp.mu.Lock()
		sp.done = true
		leg, trial := sp.leg, sp.trial
		sp.mu.Unlock()
		sp.client.Close()
		if leg != nil {
			leg.Close()
		}
		if trial != nil {
			trial.Close()
		}
	})
}

// claim takes an offered ticket for an accept whose signature checks with
// the host key it was offered to, so a ticket is used once.
func (s *Server) claim(ticket, hostSig string) *splice {
	s.mu.Lock()
	sp := s.tickets[ticket]
	s.mu.Unlock()
	if sp == nil {
		return nil
	}
	message := protocol.SignedMessage(protocol.RoleAccept, s.currentRelayID(), "", ticket)
	if !protocol.Verify(sp.host.pub, message, hostSig) {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.tickets[ticket] != sp {
		return nil
	}
	delete(s.tickets, ticket)
	delete(sp.host.tickets, ticket)
	// From here the splice lives as long as its legs do. A timer that has
	// already fired is finishing it, and attach will find it done.
	sp.timer.Stop()
	return sp
}
