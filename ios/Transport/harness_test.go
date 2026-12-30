package transport

import (
	"bytes"
	"crypto"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"reflect"
	"runtime"
	"sync"
	"sync/atomic"
	"testing"
	"time"
	"unsafe"

	"golang.org/x/crypto/ssh"
)

var be = binary.BigEndian

func check(t testing.TB, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func equal[T comparable](t testing.TB, got, want T) {
	t.Helper()
	if got != want {
		t.Fatalf("got %v, want %v", got, want)
	}
}

func fails(t testing.TB, err error, code string) {
	t.Helper()
	if err == nil || err.Error() != code {
		t.Fatalf("got error %v, want %v", err, code)
	}
}

// soon fails instead of hanging.
func soon[T any](t testing.TB, what string, work func() T) T {
	t.Helper()
	done := make(chan T, 1)
	go func() { done <- work() }()
	select {
	case v := <-done:
		return v
	case <-time.After(10 * time.Second):
		t.Fatal("stuck: " + what)
		panic("")
	}
}

func dial(t testing.TB, address string, forward uint16) *Connection {
	return dialWith(t, address, forward, productLimits)
}

func dialWith(t testing.TB, address string, forward uint16, limits limits) *Connection {
	t.Helper()
	c := newConnection(netip.MustParseAddrPort(address), forward, limits)
	t.Cleanup(func() { soon(t, "Close at the end", func() bool { c.Close(); return true }) })
	return c
}

// accept logs in, trusting any key, as a caller that already checked it.
func accept(t testing.TB, c *Connection, user string) *Connection {
	t.Helper()
	check(t, c.Connect())
	check(t, c.Login(user))
	event := next(t, c)
	equal(t, event.Kind, EventHostKey)
	check(t, c.Answer(event.Question, true))
	equal(t, next(t, c).Kind, EventLoggedIn)
	return c
}

func next(t testing.TB, c *Connection) *Event {
	t.Helper()
	return soon(t, "Next", c.Next)
}

// collect reads a channel to its end.
func collect(t testing.TB, ch *Channel) (stdout, stderr string, last *Output) {
	t.Helper()
	for {
		output := soon(t, "Read", ch.Read)
		switch {
		case output.Ended:
			return stdout, stderr, output
		case output.IsError:
			stderr += string(output.Data)
		default:
			stdout += string(output.Data)
		}
	}
}

func download(d *Download) ([]byte, error) {
	var all []byte
	for {
		piece, err := d.Next()
		if err != nil {
			return all, err
		}
		all = append(all, piece.Data...)
		if piece.Ended {
			return all, nil
		}
	}
}

// resources counts goroutines and descriptors of this process.
func resources(t testing.TB) (goroutines, descriptors int) {
	t.Helper()
	entries, err := os.ReadDir("/proc/self/fd")
	check(t, err)
	return runtime.NumGoroutine(), len(entries)
}

// returns waits until the process is back to at most what it held before.
func returns(t testing.TB, goroutines, descriptors int) {
	t.Helper()
	var g, d int
	for range 250 {
		if g, d = resources(t); g <= goroutines && d <= descriptors {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	stacks := make([]byte, 1<<16)
	t.Fatalf("leaked: goroutines %d to %d, descriptors %d to %d\n%s", goroutines, g, descriptors, d,
		stacks[:runtime.Stack(stacks, true)])
}

// peer is an SSH server in this process that accepts none. Files are served by
// OpenSSH's own sftp-server and commands by sh.
type peer struct {
	rekeyAfter uint64
	address    string
	keys       []ssh.Signer

	banners func(send func(string)) // while the login is held
	open    func(kind string, data []byte) *ssh.OpenChannelError
	exec    func(command string, ch ssh.Channel) int
	// request sees every packet the client sends, named "open:session", "exec",
	// "sftp:5", "keepalive@openssh.com"… True means that no answer will follow.
	request func(name string, conn net.Conn) bool
	// accepted runs right after a positive answer to "exec", "shell", "subsystem"
	// or "direct-tcpip".
	accepted func(name string, conn net.Conn)
	// early has the channel right after it opens, as "open", and before each
	// answer on it. True means that it already answered.
	early func(name string, ch ssh.Channel, r *ssh.Request) bool
	tap   *tap
	// wrap stands between the server and one connection.
	wrap func(net.Conn) net.Conn
}

// held keeps what arrives at the server until pass closes.
type held struct {
	net.Conn
	pass chan struct{}
	on   atomic.Bool
}

func (h *held) Read(b []byte) (int, error) {
	n, err := h.Conn.Read(b)
	if h.on.Load() {
		<-h.pass
	}
	return n, err
}

// watched checks every write of the server while on.
type watched struct {
	held
	written func()
}

func (w *watched) Write(b []byte) (int, error) {
	if w.on.Load() {
		w.written()
	}
	return w.held.Write(b)
}

// brink stays silent until its reader is told to stop. What it has then arrives in
// that same instant: bytes without end, or the end of the connection.
type brink struct {
	net.Conn
	ends bool
}

func (b *brink) Read(p []byte) (int, error) {
	for {
		_, err := b.Conn.Read(p)
		switch {
		case !errors.Is(err, os.ErrDeadlineExceeded):
			if err != nil {
				return 0, err
			}
		case b.ends:
			return 0, io.EOF
		default:
			return len(p), nil
		}
	}
}

// late sends only the version, the offer and the key until pass closes.
type late struct {
	net.Conn
	pass   chan struct{}
	writes atomic.Int32
}

func (l *late) Write(b []byte) (int, error) {
	if l.writes.Add(1) > 3 {
		<-l.pass
	}
	return l.Conn.Write(b)
}

func start(t testing.TB, p *peer) *peer {
	t.Helper()
	if p.keys == nil {
		p.keys = []ssh.Signer{ed25519Key(t)}
	}
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	check(t, err)
	p.address = l.Addr().String()
	var work sync.WaitGroup
	var mu sync.Mutex
	var conns []net.Conn
	t.Cleanup(func() {
		l.Close()
		mu.Lock()
		for _, conn := range conns {
			conn.Close() // so a client that never ends cannot hold the test
		}
		mu.Unlock()
		work.Wait()
	})
	work.Go(func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			mu.Lock()
			conns = append(conns, conn)
			mu.Unlock()
			if p.wrap != nil {
				conn = p.wrap(conn)
			}
			work.Go(func() { defer conn.Close(); p.serve(conn) })
		}
	})
	return p
}

func (p *peer) seen(name string, conn net.Conn) bool {
	return p.request != nil && p.request(name, conn)
}

func (p *peer) answered(name string, conn net.Conn) {
	if p.accepted != nil {
		p.accepted(name, conn)
	}
}

func (p *peer) serve(conn net.Conn) {
	var before ssh.ServerPreAuthConn
	config := &ssh.ServerConfig{
		Config:              ssh.Config{RekeyThreshold: p.rekeyAfter},
		NoClientAuth:        true,
		PreAuthConnCallback: func(c ssh.ServerPreAuthConn) { before = c },
		NoClientAuthCallback: func(ssh.ConnMetadata) (*ssh.Permissions, error) {
			if p.banners != nil {
				p.banners(func(text string) { before.SendAuthBanner(text) })
			}
			return nil, nil
		},
	}
	for _, key := range p.keys {
		config.AddHostKey(key)
	}
	server, channels, requests, err := ssh.NewServerConn(conn, config)
	if err != nil {
		return
	}
	defer server.Close()
	var work sync.WaitGroup
	defer work.Wait()
	work.Go(func() {
		for r := range requests {
			if !p.seen(r.Type, conn) && r.WantReply {
				r.Reply(false, nil)
			}
		}
	})
	for offered := range channels {
		if p.seen("open:"+offered.ChannelType(), conn) {
			continue
		}
		if p.open != nil {
			if refusal := p.open(offered.ChannelType(), offered.ExtraData()); refusal != nil {
				offered.Reject(refusal.Reason, refusal.Message)
				continue
			}
		}
		ch, asked, err := offered.Accept()
		if err != nil {
			return
		}
		if p.early != nil {
			p.early("open", ch, nil)
		}
		if offered.ChannelType() == "direct-tcpip" {
			p.answered("direct-tcpip", conn)
			work.Go(func() { ssh.DiscardRequests(asked) })
			work.Go(func() { ch.Write([]byte("RFB 003.008\n")); io.Copy(ch, ch); ch.Close() })
			continue
		}
		work.Go(func() { p.session(conn, ch, asked, &work) })
	}
}

func (p *peer) session(conn net.Conn, ch ssh.Channel, requests <-chan *ssh.Request, work *sync.WaitGroup) {
	for r := range requests {
		if p.seen(r.Type, conn) {
			continue
		}
		if p.early != nil && p.early(r.Type, ch, r) {
			continue
		}
		if r.WantReply {
			r.Reply(true, nil)
			p.answered(r.Type, conn)
		}
		switch r.Type {
		case "shell": // echoes
			work.Go(func() { io.Copy(ch, ch); ch.Close() })
		case "exec":
			command := string(r.Payload[4:])
			work.Go(func() {
				status := 0
				if p.exec != nil {
					status = p.exec(command, ch)
				} else {
					cmd := exec.Command("sh", "-c", command)
					cmd.Stdout, cmd.Stderr = ch, ch.Stderr()
					cmd.Run()
					status = cmd.ProcessState.ExitCode()
				}
				if status >= 0 {
					ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{uint32(status)}))
				}
				ch.Close()
			})
		case "subsystem":
			cmd := exec.Command("/usr/lib/openssh/sftp-server")
			in, _ := cmd.StdinPipe()
			out, _ := cmd.StdoutPipe()
			if err := cmd.Start(); err != nil {
				panic(err)
			}
			tap := p.tap
			if tap == nil {
				tap = &noTap{}
			}
			var copies sync.WaitGroup
			copies.Go(func() { relay(ch, in, func(b []byte) [][]byte { return tap.sent(b, conn, p) }) })
			copies.Go(func() { relay(out, ch, tap.received); out.Close() })
			work.Go(func() { copies.Wait(); cmd.Wait(); ch.Close() })
		}
	}
}

// sendClosed sends a request on a channel after its close, which the SSH library
// never does. It goes around the channel instead of reopening it: a close from the
// other side would then be answered with a second one, which ends the connection.
func sendClosed(ch ssh.Channel, name string, payload []byte) error {
	inside := reflect.ValueOf(ch).Elem()
	return sendMessage(inside.FieldByName("mux").UnsafePointer(), struct {
		Channel uint32 `sshtype:"98"`
		Request string
		Reply   bool
		Payload []byte `ssh:"rest"`
	}{uint32(inside.FieldByName("remoteId").Uint()), name, false, payload})
}

//go:linkname sendMessage golang.org/x/crypto/ssh.(*mux).sendMessage
func sendMessage(mux unsafe.Pointer, message any) error

func ed25519Key(t testing.TB) ssh.Signer {
	t.Helper()
	_, secret, err := ed25519.GenerateKey(rand.Reader)
	check(t, err)
	return signer(t, secret)
}

func rsaKey(t testing.TB) ssh.Signer {
	t.Helper()
	secret, err := rsa.GenerateKey(rand.Reader, 2048)
	check(t, err)
	return signer(t, secret)
}

func ecdsaKey(t testing.TB) ssh.Signer {
	t.Helper()
	secret, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(t, err)
	return signer(t, secret)
}

func signer(t testing.TB, secret crypto.Signer) ssh.Signer {
	t.Helper()
	s, err := ssh.NewSignerFromSigner(secret)
	check(t, err)
	return s
}

// tap reads the SFTP packets between the client and sftp-server. Only the named
// fault changes a reply.
type tap struct {
	mu       sync.Mutex
	requests [][]byte
	pending  map[uint32][]byte
	fault    string
	// change replaces the answer to a request by any number of packets. A nil one
	// stands for a packet cut by the end of the channel.
	change func(request, reply []byte) [][]byte
	from   uint64 // where the fault "empty" starts
	closes int
	stats  int
}
type noTap = tap

func (p *tap) sent(b []byte, conn net.Conn, server *peer) [][]byte {
	if server.seen("sftp:"+string('0'+b[0]/10)+string('0'+b[0]%10), conn) {
		return nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if b[0] != 1 {
		if p.pending == nil {
			p.pending = map[uint32][]byte{}
		}
		p.requests = append(p.requests, bytes.Clone(b))
		p.pending[be.Uint32(b[1:])] = p.requests[len(p.requests)-1]
	}
	return [][]byte{b}
}

func (p *tap) packets(operation byte) (found [][]byte) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, b := range p.requests {
		if operation == 0 || b[0] == operation {
			found = append(found, b)
		}
	}
	return found
}

func (p *tap) received(b []byte) [][]byte {
	if b[0] == 2 {
		if p.change != nil {
			return p.change([]byte{1, 0, 0, 0, 3}, b)
		}
		return [][]byte{b}
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	id := be.Uint32(b[1:])
	request := p.pending[id]
	delete(p.pending, id)
	b = p.spoil(request, b)
	if p.change != nil {
		return p.change(request, b)
	}
	return [][]byte{b}
}

// offset is where a READ starts.
func offset(read []byte) uint64 { return be.Uint64(read[len(read)-12:]) }

func (p *tap) spoil(request, b []byte) []byte {
	id := be.Uint32(b[1:])
	switch request[0] {
	case 5: // READ
		if p.fault == "empty" && offset(request) >= p.from { // even instead of the end
			return append(be.AppendUint32([]byte{103}, id), 0, 0, 0, 0)
		}
		if b[0] != 103 {
			return b
		}
		switch p.fault {
		case "short":
			n := min(be.Uint32(b[5:]), 1000)
			be.PutUint32(b[5:], n)
			return b[:9+n]
		}
	case 8: // FSTAT. OpenSSH includes SIZE, then UIDGID, then PERMISSIONS.
		if b[0] != 105 || be.Uint32(b[5:])&7 != 7 {
			return b
		}
		p.stats++
		switch p.fault {
		case "shrunk": // as if the file lost its end after this answer
			be.PutUint64(b[9:], be.Uint64(b[9:])+100000)
		case "omit-size":
			be.PutUint32(b[5:], be.Uint32(b[5:])&^1)
			return append(b[:9], b[17:]...)
		case "omit-group":
			be.PutUint32(b[5:], be.Uint32(b[5:])&^2)
			return append(b[:17], b[25:]...)
		case "omit-mode":
			be.PutUint32(b[5:], be.Uint32(b[5:])&^4)
			return append(b[:25], b[29:]...)
		case "stale": // the change of group is acknowledged but did not happen
			if p.stats == 2 {
				be.PutUint32(b[21:], 424242)
			}
		}
	case 17: // STAT
		if p.fault == "zero" && b[0] == 105 {
			be.PutUint32(b[21:], 0)
		}
	case 4: // CLOSE
		p.closes++
		if p.fault == "close" && b[0] == 101 {
			be.PutUint32(b[5:], 4)
		}
	}
	return b
}

func relay(from io.Reader, to io.WriteCloser, filter func([]byte) [][]byte) {
	defer to.Close()
	for {
		var size [4]byte
		if _, err := io.ReadFull(from, size[:]); err != nil {
			return
		}
		b := make([]byte, be.Uint32(size[:]))
		if _, err := io.ReadFull(from, b); err != nil {
			return
		}
		for _, b := range filter(b) {
			if b == nil {
				to.Write([]byte{0, 0, 0, 100, 103})
				return
			}
			be.PutUint32(size[:], uint32(len(b)))
			if _, err := to.Write(append(size[:], b...)); err != nil {
				return
			}
		}
	}
}
