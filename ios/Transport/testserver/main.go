// Command testserver is an SSH server with invented behaviour for the tests of the
// iOS app. It listens only on 127.0.0.1, on ports the system chooses, with keys
// that exist only in its memory. It does not use or touch the computer's own SSH.
//
// Each port is one behaviour. Their numbers go to standard output as one line of
// JSON. The server ends when its standard input does, so it cannot outlive whoever
// started it, even one that was killed.
package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net"
	"os"
	"sync"
	"time"

	"golang.org/x/crypto/ssh"
)

const page = "https://login.tailscale.com/a/exemplo"

// gate holds the logins that wait for an approval.
type gate struct {
	mu      sync.Mutex
	waiting map[chan bool]bool
}

// enter comes before the banner, so an answer to the banner always finds the login here.
func (g *gate) enter() chan bool {
	answer := make(chan bool, 1)
	g.mu.Lock()
	defer g.mu.Unlock()
	g.waiting[answer] = true
	return answer
}

func (g *gate) wait(answer chan bool, gone <-chan struct{}) bool {
	defer func() { g.mu.Lock(); delete(g.waiting, answer); g.mu.Unlock() }()
	select {
	case granted := <-answer:
		return granted
	case <-gone:
		return false
	}
}

func (g *gate) decide(granted bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	for answer := range g.waiting {
		answer <- granted
		delete(g.waiting, answer)
	}
}

type behaviour struct {
	keys   []ssh.Signer // the first connection gets the first key, all others the last
	login  func(banner func(string), gone <-chan struct{}) error
	shell  bool // answers words, instead of an echo
	served int
	mu     sync.Mutex
}

func (b *behaviour) key() ssh.Signer {
	b.mu.Lock()
	defer b.mu.Unlock()
	key := b.keys[min(b.served, len(b.keys)-1)]
	b.served++
	return key
}

func main() {
	log.SetFlags(0)
	approvals := &gate{waiting: map[chan bool]bool{}}
	home, other := newKey(), newKey()
	refusal := errors.New("refused")
	open := func(func(string), <-chan struct{}) error { return nil }
	refuse := func(text string) func(func(string), <-chan struct{}) error {
		return func(banner func(string), _ <-chan struct{}) error {
			if text != "" {
				banner(text)
			}
			return refusal
		}
	}
	ports := map[string]int{
		"open":     listen(&behaviour{keys: []ssh.Signer{home}, login: open}),
		"shell":    listen(&behaviour{keys: []ssh.Signer{home}, login: open, shell: true}),
		"changing": listen(&behaviour{keys: []ssh.Signer{home, other}, login: open}),
		"refused":  listen(&behaviour{keys: []ssh.Signer{home}, login: refuse("")}),
		// Texts of Tailscale SSH, from its public code.
		"policy": listen(&behaviour{keys: []ssh.Signer{home},
			login: refuse("tailscale: tailnet policy does not permit you to SSH to this node\n")}),
		"approval": listen(&behaviour{keys: []ssh.Signer{home}, login: func(banner func(string), gone <-chan struct{}) error {
			answer := approvals.enter()
			banner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: " + page + "\n")
			if !approvals.wait(answer, gone) {
				return refusal
			}
			banner("# Authentication checked with Tailscale SSH.\n")
			return nil
		}}),
		"grant": signal(func() { approvals.decide(true) }),
		"deny":  signal(func() { approvals.decide(false) }),
		"down":  down(),
	}
	heldShellPorts(ports, home, refusal)
	statusPorts(ports, home, other)
	if err := json.NewEncoder(os.Stdout).Encode(ports); err != nil {
		log.Fatal(err)
	}
	io.Copy(io.Discard, os.Stdin)
}

// Only the reconnection UI tests dial this port. Keep a response pending until
// the test can see the exact state it acts on.
func heldShellPorts(ports map[string]int, key ssh.Signer, refusal error) {
	held := &gate{waiting: map[chan bool]bool{}}
	arrivals := make(chan struct{}, 1)
	ports["held-shell"] = listen(&behaviour{keys: []ssh.Signer{key}, shell: true,
		login: func(_ func(string), gone <-chan struct{}) error {
			answer := held.enter()
			select {
			case arrivals <- struct{}{}:
			default:
			}
			if !held.wait(answer, gone) {
				return refusal
			}
			return nil
		}})
	ports["held-shell-wait"] = accept(func(conn net.Conn) {
		defer conn.Close()
		select {
		case <-arrivals:
			conn.Write([]byte{1})
		case <-time.After(8 * time.Second):
		}
	})
	ports["held-shell-open"] = signal(func() { held.decide(true) })
	ports["held-shell-refuse"] = signal(func() { held.decide(false) })
}

func newKey() ssh.Signer {
	_, secret, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		log.Fatal(err)
	}
	signer, err := ssh.NewSignerFromSigner(secret)
	if err != nil {
		log.Fatal(err)
	}
	return signer
}

func accept(each func(net.Conn)) int {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				log.Fatal(err)
			}
			go each(conn)
		}
	}()
	return l.Addr().(*net.TCPAddr).Port
}

// signal acts on every connection it receives, with no protocol.
func signal(act func()) int {
	return accept(func(conn net.Conn) { act(); conn.Close() })
}

func listen(b *behaviour) int {
	return accept(func(conn net.Conn) { defer conn.Close(); serve(conn, b) })
}

// watched reports when the client leaves, which the login has no other way to see.
type watched struct {
	net.Conn
	once sync.Once
	gone chan struct{}
}

func (w *watched) Read(b []byte) (int, error) {
	n, err := w.Conn.Read(b)
	if err != nil {
		w.once.Do(func() { close(w.gone) })
	}
	return n, err
}

func serve(raw net.Conn, b *behaviour) {
	conn := &watched{Conn: raw, gone: make(chan struct{})}
	var before ssh.ServerPreAuthConn
	config := &ssh.ServerConfig{
		NoClientAuth:        true,
		PreAuthConnCallback: func(c ssh.ServerPreAuthConn) { before = c },
		NoClientAuthCallback: func(ssh.ConnMetadata) (*ssh.Permissions, error) {
			return nil, b.login(func(text string) { before.SendAuthBanner(text) }, conn.gone)
		},
		// With no other method to list, x/crypto closes instead of refusing. The app never tries this one.
		PasswordCallback: func(ssh.ConnMetadata, []byte) (*ssh.Permissions, error) {
			return nil, errors.New("refused")
		},
	}
	key := b.key()
	config.AddHostKey(key)
	server, channels, requests, err := ssh.NewServerConn(conn, config)
	if err != nil {
		return
	}
	defer server.Close()
	go func() { // keepalives only need an answer
		for r := range requests {
			r.Reply(false, nil)
		}
	}()
	for offered := range offers(conn, b, key, channels) {
		if offered.ChannelType() != "session" {
			offered.Reject(ssh.UnknownChannelType, "")
			continue
		}
		ch, asked, err := offered.Accept()
		if err != nil {
			return
		}
		if b.shell {
			go words(conn, ch, asked, server)
		} else {
			go session(ch, asked, server)
		}
	}
}

// session echoes what a shell receives, until a Ctrl-D. The connection outlives the shell; the SFTP
// fixture can close it during a listing. No command ever runs on this computer. The status query
// never gets here: see status.go.
func session(ch ssh.Channel, requests <-chan *ssh.Request, server *ssh.ServerConn) {
	for r := range requests {
		switch r.Type {
		case "pty-req", "env", "window-change":
			r.Reply(true, nil)
		case "subsystem":
			if fileRequest(r, ch, requests, server) {
				return
			}
		case "shell":
			r.Reply(true, nil)
			go func() {
				io.WriteString(ch, "tailterm\r\n")
				echo(ch)
				ch.SendRequest("exit-status", false, make([]byte, 4))
				ch.Close()
			}()
		default:
			r.Reply(false, nil)
		}
	}
}

func echo(ch ssh.Channel) {
	buffer := make([]byte, 32<<10)
	for {
		n, err := ch.Read(buffer)
		end := bytes.IndexByte(buffer[:n], 4)
		if end >= 0 {
			n = end
		}
		ch.Write(buffer[:n])
		if err != nil || end >= 0 {
			return
		}
	}
}

func fileRequest(r *ssh.Request, ch ssh.Channel, requests <-chan *ssh.Request, server *ssh.ServerConn) bool {
	var request struct{ Name string }
	if ssh.Unmarshal(r.Payload, &request) != nil || request.Name != "sftp" || server.User() == "sem-sftp" {
		r.Reply(false, nil)
		return false
	}
	r.Reply(true, nil)
	go ssh.DiscardRequests(requests)
	serveFiles(ch, server.Close)
	return true
}
