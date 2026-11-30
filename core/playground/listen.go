package playground

import (
	"os"
	"strconv"

	"golang.org/x/sys/unix"
)

// tcpsListen is TCPS_LISTEN of XNU's tcp_fsm.h.
const tcpsListen = 1

// listeningPorts returns the TCP ports of the listening sockets of the
// process. The descriptors come from /dev/fd (names only: a stat of each
// entry fails for some), and a socket listens when XNU's
// TCP_CONNECTION_INFO says LISTEN (darwin has no SO_ACCEPTCONN).
func listeningPorts() map[int]bool {
	ports := map[int]bool{}
	var fds []int
	if d, err := os.Open("/dev/fd"); err == nil {
		names, _ := d.Readdirnames(-1)
		d.Close()
		for _, name := range names {
			if fd, err := strconv.Atoi(name); err == nil {
				fds = append(fds, fd)
			}
		}
	}
	if len(fds) == 0 {
		// /dev/fd is not readable (the sandbox of a device): probe the
		// descriptor numbers directly; a non-socket fails at once.
		for fd := 0; fd < 1024; fd++ {
			fds = append(fds, fd)
		}
	}
	for _, fd := range fds {
		info, err := unix.GetsockoptTCPConnectionInfo(fd, unix.IPPROTO_TCP, unix.TCP_CONNECTION_INFO)
		if err != nil || info.State != tcpsListen {
			continue
		}
		sa, err := unix.Getsockname(fd)
		if err != nil {
			continue
		}
		switch a := sa.(type) {
		case *unix.SockaddrInet4:
			ports[a.Port] = true
		case *unix.SockaddrInet6:
			ports[a.Port] = true
		}
	}
	return ports
}
