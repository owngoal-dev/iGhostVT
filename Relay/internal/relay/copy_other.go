//go:build !linux

package relay

import (
	"io"
	"net"
)

// copyConn copies src to dst until src ends, either fails, or either is
// closed. Only Linux moves the bytes in the kernel (copy_linux.go); a
// relay run elsewhere, for development, copies through a buffer.
func copyConn(dst, src net.Conn) {
	io.Copy(dst, src)
}
