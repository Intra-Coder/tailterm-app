package transport

import (
	"io"
	"testing"

	"golang.org/x/crypto/ssh"
)

func TestCancelOneOpening(t *testing.T) {
	asked := make(chan struct{}, 1)
	closed := make(chan error, 1)
	p := start(t, &peer{early: func(name string, ch ssh.Channel, r *ssh.Request) bool {
		if name != "subsystem" {
			return false
		}
		asked <- struct{}{}
		// The client must close this channel without waiting for a subsystem reply.
		var b [1]byte
		_, err := ch.Read(b[:])
		closed <- err
		return true
	}})
	c := accept(t, dial(t, p.address, 0), "alex")
	opening := c.FileOpening()
	result := make(chan error, 1)
	go func() { _, err := opening.Start(); result <- err }()
	soon(t, "subsystem", func() bool { <-asked; return true })
	opening.Cancel()
	fails(t, soon(t, "cancel", func() error { return <-result }), CodeFilesUnavailable)
	equal(t, soon(t, "channel close", func() error { return <-closed }), io.EOF)
	check(t, c.Probe())
	next := c.FileOpening()
	next.Cancel()
	_, err := next.Start()
	fails(t, err, CodeClosed)
}
