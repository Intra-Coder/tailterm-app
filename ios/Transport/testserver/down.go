package main

import (
	"log"
	"syscall"
)

// down reserves a port and never listens on it, so a connection is refused and no
// other program can take the port meanwhile.
func down() int {
	socket, err := syscall.Socket(syscall.AF_INET, syscall.SOCK_STREAM, 0)
	if err == nil {
		err = syscall.Bind(socket, &syscall.SockaddrInet4{Addr: [4]byte{127, 0, 0, 1}})
	}
	if err != nil {
		log.Fatal(err)
	}
	address, err := syscall.Getsockname(socket)
	if err != nil {
		log.Fatal(err)
	}
	return address.(*syscall.SockaddrInet4).Port
}
