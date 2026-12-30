package main

import (
	"bytes"
	_ "embed"
	"encoding/binary"
	"io"
	"net"
	"strings"
	"sync"

	"golang.org/x/crypto/ssh"
)

// The only command that is answered, and only without a terminal. Nothing runs.
const statusCommand = "tailscale status --json"

// The answer of an invented Machine, in the format of Tailscale. @HOME@ stands for the
// key that the connection presents, and @OTHER@ for the one listed for pine.
//
//go:embed status.json
var statusSample string

// What a port does with the query. A port without one answers it right.
type statusCase int

const (
	answered     statusCase = iota
	mismatched              // pine is listed with a key that it does not present
	droppedEarly            // the connection drops before the answer
	droppedHalf             // ... in the middle of it
	droppedLate             // ... after it
	failed                  // a whole answer, and exit status 1
	cut                     // half an answer, and exit status 0
	silent                  // the answer never comes
)

var (
	statusCases sync.Map      // *behaviour to statusCase
	strange     ssh.PublicKey // listed for pine by the port status-mismatch
	open        = &openSessions{}
)

// statusPorts adds one port for each way the query can go wrong, and the port that
// tells when the sessions are a given number.
func statusPorts(ports map[string]int, home, other ssh.Signer) {
	strange = other.PublicKey() // set before any of these ports can be asked
	for name, what := range map[string]statusCase{
		"status-mismatch": mismatched, "status-drop-before": droppedEarly, "status-drop-during": droppedHalf,
		"status-drop-after": droppedLate, "status-exit": failed, "status-cut": cut, "status-silent": silent,
	} {
		b := &behaviour{keys: []ssh.Signer{home}, login: func(func(string), <-chan struct{}) error { return nil }}
		statusCases.Store(b, what)
		ports[name] = listen(b)
	}
	ports["sessions"] = accept(open.tell)
}

func answer(what statusCase, key ssh.PublicKey) string {
	line := func(k ssh.PublicKey) string {
		return strings.TrimSpace(string(ssh.MarshalAuthorizedKey(k)))
	}
	pine := key
	if what == mismatched {
		pine = strange
	}
	return strings.NewReplacer("@HOME@", line(key), "@OTHER@", line(pine)).Replace(statusSample)
}

// openSessions counts the session channels that are not closed yet.
type openSessions struct {
	mu      sync.Mutex
	count   int
	changed chan struct{} // closed and replaced at every change
}

func (o *openSessions) add(n int) {
	o.mu.Lock()
	defer o.mu.Unlock()
	o.count += n
	if o.changed != nil {
		close(o.changed)
		o.changed = nil
	}
}

// tell reads one byte and sends it back once that many sessions are open.
func (o *openSessions) tell(conn net.Conn) {
	defer conn.Close()
	wanted := []byte{0}
	if _, err := io.ReadFull(conn, wanted); err != nil {
		return
	}
	for {
		o.mu.Lock()
		if o.count == int(wanted[0]) {
			o.mu.Unlock()
			conn.Write(wanted)
			return
		}
		if o.changed == nil {
			o.changed = make(chan struct{})
		}
		changed := o.changed
		o.mu.Unlock()
		<-changed
	}
}

// offers hands over the channels of a connection, counting its sessions and taking
// the query out of their requests.
func offers(conn *watched, b *behaviour, key ssh.Signer, channels <-chan ssh.NewChannel) <-chan ssh.NewChannel {
	out := make(chan ssh.NewChannel)
	go func() {
		defer close(out)
		for offered := range channels {
			out <- &offer{offered, conn, b, key.PublicKey()}
		}
	}()
	return out
}

type offer struct {
	ssh.NewChannel
	conn *watched
	b    *behaviour
	key  ssh.PublicKey // the host key of this connection
}

func (o *offer) Accept() (ssh.Channel, <-chan *ssh.Request, error) {
	open.add(1) // before the client learns that it opened
	ch, requests, err := o.NewChannel.Accept()
	if err != nil {
		open.add(-1)
		return nil, nil, err
	}
	others := make(chan *ssh.Request)
	go o.query(ch, requests, others)
	return ch, others, nil
}

// query answers the status command and passes every other request on. It writes the
// answer before it takes the next request, so a reply to that one comes after it.
func (o *offer) query(ch ssh.Channel, requests <-chan *ssh.Request, others chan<- *ssh.Request) {
	defer open.add(-1) // the requests end when the channel is closed or the connection is gone
	defer close(others)
	what := answered
	if stored, ok := statusCases.Load(o.b); ok {
		what = stored.(statusCase)
	}
	// The writing side only, so that what was sent arrives and then the connection ends.
	drop := func() { o.conn.Conn.(*net.TCPConn).CloseWrite() }
	terminal, asked := false, false
	for r := range requests {
		terminal = terminal || r.Type == "pty-req"
		switch {
		case asked:
			r.Reply(false, nil)
		case !terminal && r.Type == "exec" &&
			bytes.Equal(r.Payload, ssh.Marshal(struct{ Command string }{statusCommand})):
			asked = true
			r.Reply(true, nil)
			text := answer(what, o.key)
			switch what {
			case silent:
			case droppedEarly:
				drop()
			case droppedHalf:
				io.WriteString(ch, text[:len(text)/2])
				drop()
			default:
				status := uint32(0)
				if what == cut {
					text = text[:len(text)/2]
				}
				if what == failed {
					status = 1
				}
				io.WriteString(ch, text)
				ch.SendRequest("exit-status", false, binary.BigEndian.AppendUint32(nil, status))
				ch.Close()
			}
		default:
			others <- r
		}
	}
	if asked && what == droppedLate {
		drop()
	}
}
