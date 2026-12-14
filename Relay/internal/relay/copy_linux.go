//go:build linux

package relay

import (
	"io"
	"net"
	"syscall"
)

// On Linux a splice's bytes go from socket to socket through a pipe with
// splice(2), in the kernel, never through a buffer of the relay's. The pipe
// is taken only once the source has bytes and given back once they are
// written, so a quiet connection — a terminal left open — holds none.
// io.Copy would splice too, but it keeps its pipe for the connection's
// whole life; pipes come out of a per-user budget
// (fs.pipe-user-pages-soft, 64 pipes of 1 MiB), and past it the kernel
// hands out 8 KiB pipes, so a relay with a few dozen idle terminals would
// move every busy one's bytes 8 KiB at a time.

const (
	// pipeBytes is the pipe size asked for, and the most one splice moves.
	// The kernel gives less past the budget, and that works too.
	pipeBytes = 1 << 20
	// sparePipeCount empty pipes wait for the next burst; more are closed.
	sparePipeCount = 16
	spliceNonblock = 0x2 // SPLICE_F_NONBLOCK
)

type kernelPipe struct{ r, w int }

var sparePipes = make(chan kernelPipe, sparePipeCount)

func takePipe() (kernelPipe, error) {
	select {
	case p := <-sparePipes:
		return p, nil
	default:
	}
	var fds [2]int
	if err := syscall.Pipe2(fds[:], syscall.O_CLOEXEC|syscall.O_NONBLOCK); err != nil {
		return kernelPipe{}, err
	}
	syscall.Syscall(syscall.SYS_FCNTL, uintptr(fds[0]), syscall.F_SETPIPE_SZ, pipeBytes)
	return kernelPipe{r: fds[0], w: fds[1]}, nil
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
	for {
		var p kernelPipe
		held := false
		var n int
		var spliceErr error
		// The callback runs before any wait and after every wake. It takes
		// a pipe only to try a splice, and gives it back when the socket
		// has nothing, so no pipe is held across the wait.
		err := in.Read(func(fd uintptr) bool {
			if !held {
				if p, spliceErr = takePipe(); spliceErr != nil {
					return true
				}
				held = true
			}
			for {
				moved, e := syscall.Splice(int(fd), nil, p.w, nil, pipeBytes, spliceNonblock)
				switch e {
				case syscall.EINTR:
					continue
				case syscall.EAGAIN:
					// The pipe is empty, so the socket is what has nothing.
					p.giveBack()
					held = false
					return false
				}
				n, spliceErr = int(moved), e
				return true
			}
		})
		if err == nil {
			err = spliceErr
		}
		if err != nil || n == 0 {
			// Nothing was moved: the pipe, if held, is empty. Zero is the
			// source's end.
			if held {
				p.giveBack()
			}
			return err
		}
		if err := pump(out, p.r, n); err != nil {
			p.close() // it may still hold bytes
			return err
		}
		p.giveBack()
	}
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
