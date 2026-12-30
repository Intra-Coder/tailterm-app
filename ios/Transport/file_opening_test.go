package transport

import (
	"golang.org/x/crypto/ssh"
	"testing"
)

func TestCancelOneOpening(t *testing.T) {
	asked := make(chan struct{}, 1)
	p := start(t, &peer{early: func(name string, ch ssh.Channel, r *ssh.Request) bool {
		if name != "subsystem" {
			return false
		}
		asked <- struct{}{}
		return true
	}})
	c := accept(t, dial(t, p.address, 0), "alex")
	opening := c.FileOpening()
	result := make(chan error, 1)
	go func() { _, err := opening.Start(); result <- err }()
	soon(t, "subsystem", func() bool { <-asked; return true })
	opening.Cancel()
	fails(t, soon(t, "cancel", func() error { return <-result }), CodeFilesUnavailable)
	check(t, c.Probe())
	next := c.FileOpening()
	next.Cancel()
	_, err := next.Start()
	fails(t, err, CodeClosed)
}
