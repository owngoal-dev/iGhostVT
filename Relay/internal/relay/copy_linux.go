//go:build linux

package relay

import (
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

// On Linux bulk goes from socket to socket through a pipe with splice(2),
// in the kernel, never through a buffer of the relay's; a burst of a few
// bytes, keystrokes and echoes, most of a terminal's traffic, is read and
// written, which costs it less. Pipe and buffer are taken only once the
// source has bytes and given back once they are written, so a quiet
// connection, a terminal left open, holds neither. io.Copy would splice
// too, but it keeps a 1 MiB pipe for the connection's whole life; pipes
// come out of a per-user budget (fs.pipe-user-pages-soft, 16384 pages,
// shared with every process of the same uid), and past it the kernel hands
// out two-page pipes, so a relay with a few dozen idle terminals would move
// every busy one's bytes a few KiB at a time.
//
// A burst is read unless the last transfer filled the read buffer. Bulk is
// read too when no full-size pipe is to be had, when the kernel refuses
// splice on the socket, and at TCP urgent data, where splice stops for good
// and read(2) steps over the urgent byte.

const (
	// sparePipeCount empty pipes wait for the next burst; more are closed.
	sparePipeCount = 16
	// readBytes is the buffer of a burst that is read; a read that fills
	// it, or a splice that moves as much, makes the next one a splice.
	readBytes = 32 * 1024
	// pipeRetry is how long no new pipe is tried after one was refused.
	pipeRetry      = time.Second
	spliceNonblock = 0x2 // SPLICE_F_NONBLOCK
)

type kernelPipe struct{ r, w int }

// pipeBytes is the pipe size asked for, and the most one splice moves:
// 64 pages, at most 1 MiB. Each page is a slot that takes one fragment of
// a socket buffer, from a real NIC most often one segment, so fewer pages
// would leave each splice a few segments; at least 256 such pipes fit
// the budget whatever the page size, and larger ones measured no faster
// and would only queue more in the relay when the receiver is the slower
// side.
var pipeBytes = min(64*os.Getpagesize(), 1<<20)

var (
	sparePipes  = make(chan kernelPipe, sparePipeCount)
	readBuffers = sync.Pool{New: func() any { b := make([]byte, readBytes); return &b }}
	// pipeRefusedAt is when the kernel last refused a pipe, in nanoseconds
	// since started; zero when it has not.
	pipeRefusedAt atomic.Int64
	started       = time.Now()
	errSmallPipe  = errors.New("relay: the kernel gives no pipe of pipeBytes")
)

// takePipe returns an empty pipe of pipeBytes, or false when there is none
// to be had.
func takePipe() (kernelPipe, bool) {
	select {
	case p := <-sparePipes:
		return p, true
	default:
	}
	if at := pipeRefusedAt.Load(); at != 0 && time.Since(started)-time.Duration(at) < pipeRetry {
		return kernelPipe{}, false
	}
	open := openPipe
	if hook := pipeHook.Load(); hook != nil {
		open = *hook
	}
	p, err := open()
	if err != nil {
		pipeRefusedAt.Store(max(int64(time.Since(started)), 1))
		return kernelPipe{}, false
	}
	return p, true
}

// pipeHook, when set, makes the pipes instead of openPipe; for tests.
var pipeHook atomic.Pointer[func() (kernelPipe, error)]

// openPipe makes a pipe of pipeBytes. Past the budget the kernel refuses
// the size, and the pipe it leaves would splice a packet or two at a time,
// slower than reading, so it is closed instead.
func openPipe() (kernelPipe, error) {
	var fds [2]int
	if err := syscall.Pipe2(fds[:], syscall.O_CLOEXEC|syscall.O_NONBLOCK); err != nil {
		return kernelPipe{}, err
	}
	p := kernelPipe{r: fds[0], w: fds[1]}
	size, _, errno := syscall.Syscall(syscall.SYS_FCNTL, uintptr(p.r), syscall.F_SETPIPE_SZ, uintptr(pipeBytes))
	if errno != 0 || int(size) < pipeBytes {
		p.close()
		return kernelPipe{}, errSmallPipe
	}
	return p, nil
}

// giveBack keeps an empty pipe for the next burst, or closes it.
func (p kernelPipe) giveBack() {
	select {
	case sparePipes <- p:
	default:
		p.close()
	}
}

func (p kernelPipe) close() {
	syscall.Close(p.r)
	syscall.Close(p.w)
}

// copyConn copies src to dst until src ends, either fails, or either is
// closed.
func copyConn(dst, src net.Conn) {
	d, dok := dst.(*net.TCPConn)
	s, sok := src.(*net.TCPConn)
	if !dok || !sok {
		io.Copy(dst, src)
		return
	}
	spliceConn(d, s)
}

func spliceConn(dst, src *net.TCPConn) error {
	in, err := src.SyscallConn()
	if err != nil {
		return err
	}
	out, err := dst.SyscallConn()
	if err != nil {
		return err
	}
	// The pipe is taken to try a splice and given back when the socket
	// has nothing, so none is held across a wait. The callback runs before
	// any wait and after every wake.
	var p kernelPipe
	held := false
	defer func() {
		if held {
			p.giveBack()
		}
	}()
	spliceable := true
	bulk := false // the last transfer filled a buffer
	for {
		var n int
		var moveErr error
		var buf *[]byte // the burst's bytes when they were read, not spliced
		err := in.Read(func(fd uintptr) bool {
			if bulk && spliceable && !held {
				p, held = takePipe()
			}
			if bulk && spliceable && held {
				moved, e := spliceIn(int(fd), p.w)
				switch {
				case moved > 0:
					n, bulk = moved, moved >= readBytes
					return true
				case refusesSplice(e):
					spliceable = false
				case e != nil && e != syscall.EAGAIN:
					moveErr = e
					return true
				}
				// Nothing to splice, the source's end, or TCP urgent data
				// that splice stops at for good: read says which, and
				// steps over the urgent byte.
				p.giveBack()
				held = false
			}
			if held {
				// A short splice ended the bulk; the pipe is empty.
				p.giveBack()
				held = false
			}
			b := readBuffers.Get().(*[]byte)
			read, e := readIn(int(fd), *b)
			if e == syscall.EAGAIN {
				readBuffers.Put(b)
				return false
			}
			buf, n, moveErr = b, read, e
			bulk = read == len(*b)
			return true
		})
		if err == nil {
			err = moveErr
		}
		if buf != nil {
			if n > 0 {
				if _, werr := dst.Write((*buf)[:n]); werr != nil && err == nil {
					err = werr
				}
			}
			readBuffers.Put(buf)
			if err != nil || n <= 0 {
				return err
			}
			continue
		}
		if err != nil || n <= 0 {
			// Nothing was moved, so the pipe is empty. Zero is the
			// source's end.
			return err
		}
		if err := pump(out, p.r, n); err != nil {
			p.close() // it may still hold bytes
			held = false
			return err
		}
	}
}

// spliceIn moves what the socket has, up to a pipe's worth, into the pipe.
func spliceIn(socket, pipe int) (int, error) {
	for {
		n, err := syscall.Splice(socket, nil, pipe, nil, pipeBytes, spliceNonblock)
		if err != syscall.EINTR {
			return int(n), err
		}
	}
}

func readIn(socket int, b []byte) (int, error) {
	for {
		n, err := syscall.Read(socket, b)
		if err != syscall.EINTR {
			return n, err
		}
	}
}

// refusesSplice reports whether err is the kernel, or a sandbox in front of
// it, declining splice on this socket rather than the connection failing.
func refusesSplice(err error) bool {
	return err == syscall.EINVAL || err == syscall.ENOSYS || err == syscall.EPERM || err == syscall.EOPNOTSUPP
}

// pump writes the n bytes in the pipe to the socket, waiting while the
// socket is full.
func pump(out syscall.RawConn, pipe, n int) error {
	for n > 0 {
		var moved int
		var spliceErr error
		err := out.Write(func(fd uintptr) bool {
			for {
				m, e := syscall.Splice(pipe, nil, int(fd), nil, n, spliceNonblock)
				switch e {
				case syscall.EINTR:
					continue
				case syscall.EAGAIN:
					return false
				}
				moved, spliceErr = int(m), e
				return true
			}
		})
		if err == nil {
			err = spliceErr
		}
		if err == nil && moved == 0 {
			err = io.ErrNoProgress
		}
		if err != nil {
			return err
		}
		n -= moved
	}
	return nil
}
