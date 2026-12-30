package transport

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
)

func ended(t testing.TB, c *Connection, code string) {
	t.Helper()
	event := next(t, c)
	equal(t, event.Kind, EventEnded)
	equal(t, event.Code, code)
}

func TestAddress(t *testing.T) {
	for _, bad := range []string{"", "seed", "localhost", "100.64.0.1:22", "fe80::1%eth0", "::ffff:100.64.0.1", "100.64.1", "0100.64.0.1"} {
		_, err := NewConnection(bad, 0)
		fails(t, err, CodeInvalidArgument)
	}
	for _, port := range []int32{-1, 65536} {
		_, err := NewConnection("100.64.0.1", port)
		fails(t, err, CodeInvalidArgument)
	}
	for _, good := range []string{"100.64.0.1", "fd7a:115c:a1e0::1"} {
		c, err := NewConnection(good, 5900)
		check(t, err)
		equal(t, c.address.Port(), 22)
		equal(t, c.forward, 5900)
		c.Close()
	}
}

// The limits the contract sets. Other tests shorten them.
func TestLimits(t *testing.T) {
	equal(t, productLimits.connect, 30*time.Second)
	equal(t, productLimits.login, 36*time.Minute)
	equal(t, productLimits.keepalive, 15*time.Second)
	equal(t, productLimits.reply, 10*time.Second)
}

func TestUnreachable(t *testing.T) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	check(t, err)
	defer l.Close()
	limits := productLimits
	limits.connect = 200 * time.Millisecond
	c := dialWith(t, l.Addr().String(), 0, limits)
	check(t, c.Connect()) // the backlog accepts, and then nobody speaks SSH
	check(t, c.Login("alex"))
	equal(t, next(t, c).Code, CodeUnreachable)
	address := l.Addr().String()
	l.Close()
	fails(t, dial(t, address, 0).Connect(), CodeUnreachable)
}

func TestOrder(t *testing.T) {
	p := start(t, &peer{})
	c := dial(t, p.address, 0)
	fails(t, c.Login("alex"), CodeWrongState)
	_, err := c.OpenTerminal(nil, 80, 24)
	fails(t, err, CodeWrongState)
	check(t, c.Connect())
	fails(t, c.Connect(), CodeWrongState)
	fails(t, c.Probe(), CodeWrongState)
	check(t, c.Login("alex"))
	event := next(t, c)
	fails(t, c.Answer(event.Question+1, true), CodeWrongState)
	_, err = c.OpenFiles() // nothing before the answer
	fails(t, err, CodeWrongState)
	check(t, c.Answer(event.Question, true))
	fails(t, c.Answer(event.Question, true), CodeWrongState)
	equal(t, next(t, c).Kind, EventLoggedIn)
	fails(t, c.PreferHostKey(p.keys[0].PublicKey().Marshal()), CodeWrongState)
	check(t, c.Probe())
	c.Close()
	c.Close()
	for range 2 {
		ended(t, c, CodeClosed)
	}
	fails(t, c.Probe(), CodeClosed)
	_, err = c.Run([]byte("true"))
	fails(t, err, CodeClosed)
}

// The algorithm follows the accepted identities, in their order, and trust is
// still asked for.
func TestPreferredHostKey(t *testing.T) {
	keys := map[string]ssh.Signer{"rsa": rsaKey(t), "ecdsa": ecdsaKey(t), "ed25519": ed25519Key(t)}
	p := start(t, &peer{keys: []ssh.Signer{keys["rsa"], keys["ecdsa"], keys["ed25519"]}})
	missing := start(t, &peer{keys: []ssh.Signer{keys["ecdsa"]}})
	present := func(address string, preferred ...string) []byte {
		c := dial(t, address, 0)
		for _, name := range preferred {
			check(t, c.PreferHostKey(keys[name].PublicKey().Marshal()))
		}
		check(t, c.Connect())
		check(t, c.Login("alex"))
		event := next(t, c)
		equal(t, event.Kind, EventHostKey)
		c.Close()
		return event.Data
	}
	for _, test := range [][]string{{"rsa"}, {"ecdsa"}, {"ed25519"}, {"rsa", "ed25519"}, {"ed25519", "rsa"}} {
		if !bytes.Equal(present(p.address, test...), keys[test[0]].PublicKey().Marshal()) {
			t.Fatal("not the preferred key", test)
		}
	}
	// A preference the Machine cannot meet does not hide the key it has.
	if !bytes.Equal(present(missing.address, "rsa"), keys["ecdsa"].PublicKey().Marshal()) {
		t.Fatal("not the only key")
	}
	fails(t, dial(t, p.address, 0).PreferHostKey([]byte("ssh-rsa")), CodeInvalidArgument)
	for _, algorithm := range hostKeyAlgorithms(nil) {
		if strings.Contains(algorithm, "cert") || algorithm == ssh.KeyAlgoRSA {
			t.Fatal("offered", algorithm)
		}
	}
}

// No answer, a refusal and a close all end before any authentication.
func TestHostKeyDecision(t *testing.T) {
	for _, test := range []struct {
		name, want string
		decide     func(*Connection, int64)
	}{
		{"refused", CodeHostKeyRefused, func(c *Connection, q int64) { c.Answer(q, false) }},
		{"unanswered", CodeHostKeyUnanswered, func(*Connection, int64) {}},
		{"closed", CodeClosed, func(c *Connection, _ int64) { c.Close() }},
	} {
		t.Run(test.name, func(t *testing.T) {
			attempted := make(chan string, 1)
			p := start(t, &peer{banners: func(func(string)) { attempted <- "authentication before trust" }})
			limits := productLimits
			limits.answer = 300 * time.Millisecond
			c := dialWith(t, p.address, 0, limits)
			check(t, c.Connect())
			check(t, c.Login("alex"))
			event := next(t, c)
			equal(t, event.Kind, EventHostKey)
			equal(t, event.Rekey, false)
			test.decide(c, event.Question)
			equal(t, next(t, c).Code, test.want)
			fails(t, c.Answer(event.Question, true), test.want) // too late
			c.Close()
			select {
			case what := <-attempted:
				t.Fatal(what)
			case <-time.After(50 * time.Millisecond):
			}
		})
	}
}

func TestBanners(t *testing.T) {
	release := make(chan struct{})
	p := start(t, &peer{banners: func(send func(string)) {
		for i := range 5 {
			send(fmt.Sprint(i))
		}
		<-release
	}})
	c := dial(t, p.address, 0)
	check(t, c.Connect())
	check(t, c.Login("alex"))
	check(t, c.Answer(next(t, c).Question, true))
	for i := range 5 {
		event := next(t, c)
		equal(t, event.Kind, EventBanner)
		equal(t, string(event.Data), fmt.Sprint(i))
	}
	// Only queued: the login completes with nobody reading.
	close(release)
	equal(t, next(t, c).Kind, EventLoggedIn)

	flood := start(t, &peer{banners: func(send func(string)) {
		for range 2 * maxQueuedEvents {
			send("x")
		}
	}})
	c = dial(t, flood.address, 0)
	check(t, c.Connect())
	check(t, c.Login("alex"))
	check(t, c.Answer(next(t, c).Question, true))
	equal(t, soon(t, "End", c.End), CodeFlooded)
}

func TestForwardingRefusals(t *testing.T) {
	const port = 5901
	for _, test := range []struct {
		reason  ssh.RejectionReason
		message string
		want    string
	}{
		{ssh.Prohibited, "open failed", CodeForwardingDenied},
		{ssh.Prohibited, "port forwarding is disabled", CodeForwardingDenied},
		{ssh.UnknownChannelType, "unsupported channel type", CodeForwardingUnsupported},
		{ssh.ConnectionFailed, "Connection refused", CodePortRefused},
		{ssh.ConnectionFailed, "dial tcp 127.0.0.1:5901: connect: connection refused", CodePortRefused},
		{ssh.ConnectionFailed, "ssh-monitor: dial tcp 127.0.0.1:5901: connect: connection refused", CodePortRefused},
		{ssh.ConnectionFailed, "ssh-monitor: dial tcp 127.0.0.1:22: connect: connection refused", CodeTargetConnectFailed},
		{ssh.ConnectionFailed, "ssh-monitor: internal error", CodeTargetConnectFailed},
		{ssh.ConnectionFailed, "secret Connection refused", CodeTargetConnectFailed},
		{ssh.ResourceShortage, "Connection refused", CodeTargetConnectFailed},
	} {
		p := start(t, &peer{open: func(kind string, data []byte) *ssh.OpenChannelError {
			var target struct {
				Address    string
				Port       uint32
				Origin     string
				OriginPort uint32
			}
			if kind != "direct-tcpip" || ssh.Unmarshal(data, &target) != nil || target.Address != "127.0.0.1" || target.Port != port {
				panic(fmt.Sprint("unexpected target ", kind, target))
			}
			return &ssh.OpenChannelError{Reason: test.reason, Message: test.message}
		}})
		c := accept(t, dial(t, p.address, port), "alex")
		_, err := c.OpenLoopback()
		fails(t, err, test.want)
		c.Close()
	}
}

// A connection for the loopback port opens that channel, once, and nothing else.
func TestLoopbackOnly(t *testing.T) {
	p := start(t, &peer{})
	c := accept(t, dial(t, p.address, 5900), "alex")
	_, err := c.OpenTerminal(nil, 80, 24)
	fails(t, err, CodeWrongState)
	_, err = c.OpenFiles()
	fails(t, err, CodeWrongState)
	_, err = c.Run([]byte("true"))
	fails(t, err, CodeWrongState)
	ch, err := c.OpenLoopback()
	check(t, err)
	equal(t, string(soon(t, "Read", ch.Read).Data), "RFB 003.008\n") // the server speaks first
	check(t, ch.Write([]byte("hello")))
	equal(t, string(soon(t, "Read", ch.Read).Data), "hello")
	_, err = c.OpenLoopback()
	fails(t, err, CodeWrongState)

	c = accept(t, dial(t, p.address, 0), "alex")
	_, err = c.OpenLoopback()
	fails(t, err, CodeWrongState)
}

func TestRun(t *testing.T) {
	p := start(t, &peer{})
	c := accept(t, dial(t, p.address, 0), "alex")
	ch, err := c.Run([]byte("cat; printf out; printf err >&2; exit 41")) // cat proves the empty input
	check(t, err)
	stdout, stderr, last := collect(t, ch)
	equal(t, stdout+"/"+stderr, "out/err")
	equal(t, last.End, EndExited)
	equal(t, last.Status, 41)
	equal(t, ch.Read(), last)

	// More than the window: the unread output waits on the Machine, not here.
	ch, err = c.Run([]byte("head -c 6000000 /dev/zero"))
	check(t, err)
	time.Sleep(300 * time.Millisecond)
	ch.mu.Lock()
	unread := ch.unread
	ch.mu.Unlock()
	if unread > maxUnread+32<<10 {
		t.Fatal("unread bytes", unread)
	}
	var size, batches int
	for {
		output := soon(t, "Read", ch.Read)
		if output.Ended {
			break
		}
		if len(output.Data) > maxOutput {
			t.Fatal("batch", len(output.Data))
		}
		size += len(output.Data)
		batches++
	}
	equal(t, size, 6000000)
	t.Log("batches", batches)

	// Giving up does not wait for the command.
	ch, err = c.Run([]byte("sleep 2"))
	check(t, err)
	reading := make(chan *Output, 1)
	go func() { reading <- ch.Read() }()
	time.Sleep(50 * time.Millisecond)
	ch.Close()
	ch.Close()
	equal(t, soon(t, "Read", func() *Output { return <-reading }).End, CodeClosed)
	check(t, c.Probe())
}

// Without an exit status the command may have run: that is never a refusal.
func TestCommandOutcome(t *testing.T) {
	for _, test := range []struct {
		name, want string
		peer       *peer
	}{
		{"no-status", EndEOF, &peer{exec: func(string, ssh.Channel) int { return -1 }}},
		{"channel-refused", CodeChannelRefused, &peer{open: func(string, []byte) *ssh.OpenChannelError {
			return &ssh.OpenChannelError{Reason: ssh.ResourceShortage, Message: "secret"}
		}}},
	} {
		t.Run(test.name, func(t *testing.T) {
			c := accept(t, dial(t, start(t, test.peer).address, 0), "alex")
			ch, err := c.Run([]byte("true"))
			check(t, err)
			_, _, last := collect(t, ch)
			equal(t, last.End, test.want)
		})
	}
}

// A terminal whose start got no answer may have run its command. One that was
// refused, or that failed before the start was sent, did not.
func TestTerminalOutcome(t *testing.T) {
	for _, test := range []struct{ name, command, at, how, want string }{
		{"exec-unanswered", "true", "exec", "close", EndEOF},
		{"shell-unanswered", "", "shell", "close", EndEOF},
		{"exec-refused", "true", "exec", "refuse", CodeChannelRefused},
		{"shell-refused", "", "shell", "refuse", CodeChannelRefused},
		{"pty-unanswered", "true", "pty-req", "close", CodeChannelRefused},
		{"pty-refused", "true", "pty-req", "refuse", CodeChannelRefused},
		{"exec-dropped", "true", "exec", "drop", CodeDropped},
	} {
		t.Run(test.name, func(t *testing.T) {
			var c *Connection
			p := &peer{early: func(name string, ch ssh.Channel, r *ssh.Request) bool {
				if name != test.at {
					return false
				}
				switch test.how {
				case "close":
					ch.Close()
				case "refuse":
					r.Reply(false, nil)
				case "drop":
					c.socket.Conn.Close()
				}
				return true
			}}
			c = accept(t, dial(t, start(t, p).address, 0), "demo")
			_, err := soon2(t, func() (*Channel, error) { return c.OpenTerminal([]byte(test.command), 80, 24) })
			fails(t, err, test.want)
			if test.how != "drop" {
				check(t, c.Probe())
			}
		})
	}
}

// What arrives after Close is dropped, with the connection alive.
func TestCloseEmptiesQueue(t *testing.T) {
	const size = 1 << 20 // over maxUnread, and it fits in the SSH window with nobody reading
	for _, kind := range []string{"command", "terminal"} {
		t.Run(kind, func(t *testing.T) {
			sent := make(chan struct{})
			p := &peer{exec: func(_ string, ch ssh.Channel) int {
				ch.Write(make([]byte, size))
				close(sent)
				return -1
			}}
			c := accept(t, dial(t, start(t, p).address, 0), "demo")
			var ch *Channel
			var err error
			if kind == "command" {
				ch, err = c.Run([]byte("pour"))
			} else {
				ch, err = c.OpenTerminal([]byte("pour"), 80, 24)
			}
			check(t, err)
			soon(t, "all sent", func() bool { <-sent; return true })
			held := func() (blocks, unread int, over bool) {
				ch.mu.Lock()
				defer ch.mu.Unlock()
				return len(ch.queue), ch.unread, ch.last != nil
			}
			soon(t, "a full queue", func() bool {
				for {
					if _, unread, _ := held(); unread >= maxUnread {
						return true
					}
					time.Sleep(time.Millisecond)
				}
			})
			ch.Close()
			soon(t, "the end of the channel", func() bool {
				for {
					if _, _, over := held(); over {
						return true
					}
					time.Sleep(time.Millisecond)
				}
			})
			if blocks, unread, _ := held(); blocks != 0 || unread != 0 {
				t.Fatal("queued after Close:", blocks, "outputs,", unread, "bytes")
			}
			check(t, c.Probe())
			equal(t, ch.Read().End, CodeClosed)
		})
	}
}

// The end of a connection is noticed while the owner reads the fingerprint, when
// the SSH library does not read.
func TestDropDuringQuestion(t *testing.T) {
	for _, how := range []string{"closed", "reset"} {
		t.Run(how, func(t *testing.T) {
			conns := make(chan net.Conn, 1)
			c := dial(t, start(t, &peer{wrap: func(conn net.Conn) net.Conn { conns <- conn; return conn }}).address, 0)
			check(t, c.Connect())
			check(t, c.Login("demo"))
			event := next(t, c)
			equal(t, event.Kind, EventHostKey)
			fails(t, c.Probe(), CodeWrongState) // at once, for whoever is about to save the answer
			conn := <-conns
			if how == "reset" {
				check(t, conn.(*net.TCPConn).SetLinger(0))
			}
			conn.Close()
			equal(t, next(t, c).Code, CodeDropped)
			fails(t, c.Probe(), CodeDropped)
			fails(t, c.Answer(event.Question, true), CodeDropped)
		})
	}
	const ceiling = 65536 // what the contract says, whatever the code has
	// The end of a Machine that says too much could not be noticed.
	t.Run("too-much", func(t *testing.T) {
		conns := make(chan net.Conn, 1)
		c := dial(t, start(t, &peer{wrap: func(conn net.Conn) net.Conn { conns <- conn; return conn }}).address, 0)
		check(t, c.Connect())
		check(t, c.Login("demo"))
		event := next(t, c)
		equal(t, event.Kind, EventHostKey)
		conn := <-conns
		// One odd byte: whole blocks alone would stop exactly at the ceiling.
		_, err := conn.Write(make([]byte, ceiling/2+1))
		check(t, err)
		time.Sleep(50 * time.Millisecond)
		fails(t, c.Probe(), CodeWrongState)
		go conn.Write(make([]byte, ceiling))
		equal(t, next(t, c).Code, CodeDropped)
		fails(t, c.Answer(event.Question, true), CodeDropped)
		soon(t, "Close", func() bool { c.Close(); return true })
		equal(t, len(c.socket.ahead), ceiling)
	})
	// The yes and the last byte before the ceiling, or the end, at the same instant.
	for _, how := range []string{"full-at-the-yes", "closed-at-the-yes"} {
		t.Run(how, func(t *testing.T) {
			c := dial(t, start(t, &peer{}).address, 0)
			check(t, c.Connect())
			c.socket.Conn = &brink{Conn: c.socket.Conn, ends: how == "closed-at-the-yes"}
			trusted := make(chan bool, 1)
			go func() { trusted <- c.ask([]byte("key"), false) }()
			event := next(t, c)
			equal(t, event.Kind, EventHostKey)
			check(t, c.Answer(event.Question, true))
			equal(t, <-trusted, false)
			equal(t, next(t, c).Code, CodeDropped)
		})
	}
	// What arrives during the question is kept for the login.
	t.Run("bytes", func(t *testing.T) {
		pass := make(chan struct{})
		p := &peer{wrap: func(conn net.Conn) net.Conn { return &late{Conn: conn, pass: pass} }}
		c := dial(t, start(t, p).address, 0)
		check(t, c.Connect())
		check(t, c.Login("demo"))
		event := next(t, c)
		equal(t, event.Kind, EventHostKey)
		before := c.socket.heard.Load()
		close(pass)
		soon(t, "bytes during the question", func() bool {
			for c.socket.heard.Load() == before {
				time.Sleep(time.Millisecond)
			}
			return true
		})
		check(t, c.Answer(event.Question, true))
		equal(t, next(t, c).Kind, EventLoggedIn)
		check(t, c.Probe())
	})
	// A network that goes silent sends no end. TCP asks until the login ends.
	t.Run("silent", func(t *testing.T) {
		c := dial(t, start(t, &peer{}).address, 0)
		check(t, c.Connect())
		option := func(level, name int) (value int) {
			raw, err := c.socket.Conn.(*net.TCPConn).SyscallConn()
			check(t, err)
			check(t, raw.Control(func(fd uintptr) { value, err = syscall.GetsockoptInt(int(fd), level, name) }))
			check(t, err)
			return value
		}
		becomes := func(level, name, want int) {
			t.Helper()
			for range 5000 {
				if option(level, name) == want {
					return
				}
				time.Sleep(time.Millisecond)
			}
			t.Fatal("stuck: TCP probes")
		}
		asks := func(want int) { t.Helper(); becomes(syscall.SOL_SOCKET, syscall.SO_KEEPALIVE, want) }
		asks(0)
		check(t, c.Login("demo"))
		event := next(t, c)
		asks(1)
		becomes(syscall.IPPROTO_TCP, syscall.TCP_KEEPIDLE, 15)
		becomes(syscall.IPPROTO_TCP, syscall.TCP_KEEPINTVL, 5)
		becomes(syscall.IPPROTO_TCP, syscall.TCP_KEEPCNT, 2)
		becomes(syscall.IPPROTO_TCP, 0x12, 25000) // TCP_USER_TIMEOUT
		check(t, c.Answer(event.Question, true))
		equal(t, next(t, c).Kind, EventLoggedIn)
		asks(0)
		becomes(syscall.IPPROTO_TCP, 0x12, 0)
	})
}

// A network that dies before the login ends is a drop within the time of the
// probes. A Machine that is there and waits for a person is not, however long.
func TestSilentLogin(t *testing.T) {
	limits := productLimits
	limits.keepalive, limits.reply = time.Second, 2*time.Second
	for _, when := range []string{"question", "answer", "approval", "never"} {
		t.Run(when, func(t *testing.T) {
			t.Parallel()
			conns, release := make(chan net.Conn, 1), make(chan struct{})
			p := start(t, &peer{
				wrap:    func(conn net.Conn) net.Conn { conns <- conn; return conn },
				banners: func(send func(string)) { send("approve"); <-release },
			})
			t.Cleanup(sync.OnceFunc(func() {
				if when != "never" {
					close(release)
				}
			}))
			c := dialWith(t, p.address, 0, limits)
			check(t, c.Connect())
			check(t, c.Login("demo"))
			event, conn := next(t, c), <-conns
			equal(t, event.Kind, EventHostKey)
			if when == "question" || when == "answer" {
				silence(t, conn, c.socket.Conn)
			}
			start := time.Now()
			if when != "question" {
				// In "answer" these bytes are never acknowledged, so TCP does not probe.
				check(t, c.Answer(event.Question, true))
			}
			if when == "approval" || when == "never" {
				equal(t, next(t, c).Kind, EventBanner)
			}
			if when == "never" {
				time.Sleep(3 * (limits.keepalive + limits.reply))
				close(release)
				equal(t, next(t, c).Kind, EventLoggedIn)
				check(t, c.Probe())
				return
			}
			if when == "approval" {
				silence(t, conn, c.socket.Conn)
				start = time.Now()
			}
			equal(t, next(t, c).Code, CodeDropped)
			if took := time.Since(start); took > 5*time.Second {
				t.Fatal("noticed only after", took)
			}
		})
	}
}

// silence makes the system discard all that arrives at the sockets before TCP sees
// it, so nothing is acknowledged: a network that died without a word. No packet of
// this computer has the TTL that they now ask for.
func silence(t testing.TB, ends ...net.Conn) {
	t.Helper()
	for _, conn := range ends {
		raw, err := conn.(*net.TCPConn).SyscallConn()
		check(t, err)
		check(t, raw.Control(func(fd uintptr) {
			err = syscall.SetsockoptInt(int(fd), syscall.IPPROTO_IP, syscall.IP_MINTTL, 255)
		}))
		check(t, err)
	}
}

// sample writes a file that no block repeats.
func sample(t testing.TB, size int) (name string, content []byte) {
	t.Helper()
	content = make([]byte, size)
	for i := range content {
		content[i] = byte(i ^ i>>8 ^ i>>16)
	}
	name = filepath.Join(t.TempDir(), "sample")
	check(t, os.WriteFile(name, content, 0600))
	return name, content
}

func openFiles(t testing.TB, p *peer) (*Connection, *Files) {
	t.Helper()
	c := accept(t, dial(t, start(t, p).address, 0), "alex")
	files, err := c.OpenFiles()
	check(t, err)
	return c, files
}

func TestDownload(t *testing.T) {
	for _, fault := range []string{"", "short"} {
		for _, size := range []int{0, 1, blockSize, blockSize + 1, 1000001} {
			t.Run(fmt.Sprint(fault, size), func(t *testing.T) {
				p := &peer{tap: &tap{fault: fault}}
				_, files := openFiles(t, p)
				name, content := sample(t, size)
				d, err := files.OpenDownload([]byte(name))
				check(t, err)
				equal(t, d.Attributes.Size, int64(size))
				got, err := download(d)
				check(t, err)
				if !bytes.Equal(got, content) {
					t.Fatal("corrupted", len(got))
				}
				for _, b := range p.tap.packets(5) {
					if asked := be.Uint32(b[len(b)-4:]); asked > blockSize {
						t.Fatal("asked for", asked)
					}
				}
				_, err = d.Next()
				fails(t, err, CodeClosed)
			})
		}
	}
	t.Run("shrunk", func(t *testing.T) { // the real end counts, not the size announced
		for _, size := range []int{0, 100, blockSize, 3*blockSize + 1} {
			_, files := openFiles(t, &peer{tap: &tap{fault: "shrunk"}})
			name, content := sample(t, size)
			d, err := files.OpenDownload([]byte(name))
			check(t, err)
			equal(t, d.Attributes.Size, int64(size+100000))
			got, err := soon2(t, func() ([]byte, error) { return download(d) })
			check(t, err)
			equal(t, string(got) == string(content), true)
		}
	})
	// A reply without bytes is not the end of the file: the caller must not take
	// it for complete, wherever it comes.
	for _, test := range []struct{ size, from, whole int }{
		{100, 0, 0},                       // at once
		{100, 100, 0},                     // at the size announced, instead of the end
		{blockSize, blockSize, blockSize}, // the same, between blocks
		{4 * blockSize, 2 * blockSize, 2 * blockSize},   // after good blocks
		{4 * blockSize, 2*blockSize + 1, 3 * blockSize}, // no block starts there: the next one does
	} {
		t.Run(fmt.Sprintf("empty-%d-from-%d", test.size, test.from), func(t *testing.T) {
			_, files := openFiles(t, &peer{tap: &tap{fault: "empty", from: uint64(test.from)}})
			name, content := sample(t, test.size)
			d, err := files.OpenDownload([]byte(name))
			check(t, err)
			var got []byte
			for {
				piece, err := soon2(t, d.Next)
				if err != nil {
					fails(t, err, CodeFileFailed)
					equal(t, piece, nil) // no bytes come with the error
					break
				}
				equal(t, piece.Ended, false)
				got = append(got, piece.Data...)
			}
			equal(t, string(got) == string(content[:len(got)]), true)
			equal(t, len(got), test.whole)
			_, err = d.Next()
			fails(t, err, CodeClosed) // and no retry
		})
	}
	t.Run("empty-library", func(t *testing.T) {
		_, files := openFiles(t, &peer{tap: &tap{fault: "empty"}})
		name, _ := sample(t, 100000)
		// The other ways to read in the library agree, though nothing here uses them.
		for way, read := range map[string]func(*sftp.File) error{
			"Read":            func(f *sftp.File) error { _, err := f.Read(make([]byte, 10)); return err },
			"ReadAt":          func(f *sftp.File) error { _, err := f.ReadAt(make([]byte, 10), 0); return err },
			"ReadAt-parallel": func(f *sftp.File) error { _, err := f.ReadAt(make([]byte, 100000), 0); return err },
			"WriteTo":         func(f *sftp.File) error { _, err := f.WriteTo(io.Discard); return err },
		} {
			file, err := files.client.Open(name)
			check(t, err)
			if err := soon(t, way, func() error { return read(file) }); !errors.Is(err, io.ErrNoProgress) {
				t.Fatalf("%s: got %v, want no progress", way, err)
			}
			check(t, file.Close())
		}
	})
}

// The window has several blocks in flight and never more than its size.
func TestWindow(t *testing.T) {
	held := make(chan struct{}, window+1)
	link := &tap{change: func(request, answered []byte) [][]byte {
		if request[0] == 5 && offset(request) != 0 {
			held <- struct{}{}
			return nil
		}
		return [][]byte{answered}
	}}
	c, files := openFiles(t, &peer{tap: link})
	name, _ := sample(t, 4<<20)
	d, err := files.openDownload([]byte(name), immediateDownloadClock)
	check(t, err)
	_, err = d.Next() // the first reply establishes the fast link
	check(t, err)
	waiting := make(chan error, 1)
	go func() { _, err := d.Next(); waiting <- err }()
	soon(t, "the window", func() bool {
		for range window {
			<-held
		}
		return true
	})
	equal(t, len(link.packets(5)), window+1) // the probe plus the full window
	d.Close()                                // frees the reader although the Machine never answers
	fails(t, soon(t, "Next", func() error { return <-waiting }), CodeClosed)
	check(t, c.Probe())
}

func TestFiles(t *testing.T) {
	_, files := openFiles(t, &peer{})
	dir := t.TempDir()
	name := dir + "/a '\n\xff"
	check(t, os.WriteFile(name, []byte("text"), 0640))
	check(t, os.Mkdir(dir+"/empty", 0700))
	check(t, os.Symlink("empty", dir+"/link"))
	listing, err := files.List([]byte(dir))
	check(t, err)
	var found []string
	for i := range listing.Count() {
		entry := listing.Entry(i)
		found = append(found, string(entry.Name)+":"+entry.Attributes.Kind)
	}
	slices.Sort(found)
	equal(t, strings.Join(found, " "), "a '\n\xff:file empty:folder link:link")
	if listing.Entry(-1) != nil || listing.Entry(3) != nil {
		t.Fatal("entry out of range")
	}
	a, err := files.Stat([]byte(name))
	check(t, err)
	equal(t, a.Mode, 0640)
	equal(t, a.Group, int64(os.Getgid()))
	home, err := files.RealPath([]byte("."))
	check(t, err)
	equal(t, home[0], '/')
	target, err := files.ReadLink([]byte(dir + "/link"))
	check(t, err)
	equal(t, string(target), "empty")

	fails(t, files.Remove([]byte(dir+"/empty")), CodeFileFailed) // not even an empty folder
	_, err = os.Stat(dir + "/empty")
	check(t, err)
	check(t, files.Remove([]byte(dir+"/link")))
	fails(t, files.Remove([]byte(dir+"/link")), CodeMissing)
	fails(t, files.Remove([]byte("relative")), CodeInvalidArgument)
	fails(t, files.CheckWritable([]byte(dir+"/empty")), CodeNotFile)
	_, err = files.OpenDownload([]byte("/dev/zero"))
	fails(t, err, CodeNotFile)
	check(t, os.Chmod(name, 0400))
	fails(t, files.CheckWritable([]byte(name)), CodePermission)
	files.Close()
	files.Close()
	_, err = files.Stat([]byte(name))
	fails(t, err, CodeClosed)
}

func TestNoSubsystem(t *testing.T) {
	p := &peer{open: func(string, []byte) *ssh.OpenChannelError {
		return &ssh.OpenChannelError{Reason: ssh.Prohibited}
	}}
	c := accept(t, dial(t, start(t, p).address, 0), "alex")
	_, err := c.OpenFiles()
	fails(t, err, CodeFilesUnavailable)

	limits := productLimits
	limits.files = 200 * time.Millisecond
	silent := start(t, &peer{request: func(name string, _ net.Conn) bool { return name == "sftp:01" }})
	c = accept(t, dialWith(t, silent.address, 0, limits), "alex")
	_, err = soon2(t, c.OpenFiles)
	fails(t, err, CodeFilesUnavailable)
	check(t, c.Probe())
}

func soon2[T any](t testing.TB, work func() (T, error)) (T, error) {
	t.Helper()
	type result struct {
		value T
		err   error
	}
	r := soon(t, "call", func() result { value, err := work(); return result{value, err} })
	return r.value, r.err
}

// pending lists, for every request the transport sends, a call that waits for it.
var pending = []struct {
	request string
	call    func(c *Connection, name string) error
}{
	{"open:session", func(c *Connection, _ string) error { _, err := c.OpenTerminal(nil, 80, 24); return err }},
	{"pty-req", func(c *Connection, _ string) error { _, err := c.OpenTerminal(nil, 80, 24); return err }},
	{"shell", func(c *Connection, _ string) error { _, err := c.OpenTerminal(nil, 80, 24); return err }},
	{"exec", func(c *Connection, _ string) error {
		ch, err := c.Run([]byte("true"))
		if err != nil {
			return err
		}
		return failure(ch.Read().End)
	}},
	{"keepalive@openssh.com", func(c *Connection, _ string) error { return c.Probe() }},
	{"open:direct-tcpip", func(c *Connection, _ string) error { _, err := c.OpenLoopback(); return err }},
	{"subsystem", func(c *Connection, _ string) error { _, err := c.OpenFiles(); return err }},
	{"sftp:01", func(c *Connection, _ string) error { _, err := c.OpenFiles(); return err }},
	{"sftp:03", withFiles(func(f *Files, name []byte) error { _, err := f.OpenDownload(name); return err })},
	{"sftp:04", withFiles(func(f *Files, name []byte) error { return f.CheckWritable(name) })},
	{"sftp:05", withFiles(func(f *Files, name []byte) error {
		d, err := f.OpenDownload(name)
		if err == nil {
			_, err = download(d)
		}
		return err
	})},
	{"sftp:06", withFiles(stage)},
	{"sftp:07", withFiles(func(f *Files, name []byte) error { _, err := f.Lstat(name); return err })},
	{"sftp:08", withFiles(stage)},
	{"sftp:10", withFiles(stage)},
	{"sftp:11", withFiles(list)},
	{"sftp:12", withFiles(list)},
	{"sftp:13", withFiles(func(f *Files, name []byte) error { return f.Remove(append(name, "-none"...)) })},
	{"sftp:16", withFiles(func(f *Files, name []byte) error { _, err := f.RealPath(name); return err })},
	{"sftp:17", withFiles(func(f *Files, name []byte) error { _, err := f.Stat(name); return err })},
	{"sftp:19", withFiles(func(f *Files, name []byte) error { _, err := f.ReadLink(name); return err })},
}

func withFiles(work func(*Files, []byte) error) func(*Connection, string) error {
	return func(c *Connection, name string) error {
		files, err := c.OpenFiles()
		if err != nil {
			return errors.New("no files: " + err.Error())
		}
		return work(files, []byte(name))
	}
}

func list(f *Files, name []byte) error {
	_, err := f.List([]byte(filepath.Dir(string(name))))
	return err
}

func stage(f *Files, name []byte) error {
	s, err := f.CreateStaging(append(name, fmt.Sprint("-staged", time.Now().UnixNano())...))
	if err != nil {
		return err
	}
	_, err = s.Finish(make([]byte, 100000), int64(os.Getgid()), 0600)
	return err
}

// The network may fail, or the caller may close, while any request waits.
func TestEveryPendingRequest(t *testing.T) {
	name, _ := sample(t, 100000)
	for _, test := range pending {
		for _, how := range []string{CodeDropped, CodeClosed} {
			t.Run(test.request+"-"+how, func(t *testing.T) {
				waiting := make(chan net.Conn, 100)
				p := start(t, &peer{request: func(request string, conn net.Conn) bool {
					if request == test.request {
						waiting <- conn
						return true
					}
					return false
				}})
				goroutines, descriptors := resources(t)
				var forward uint16
				if test.request == "open:direct-tcpip" {
					forward = 5900
				}
				c := accept(t, dial(t, p.address, forward), "alex")
				result := make(chan error, 1)
				go func() { result <- test.call(c, name) }()
				conn := soon(t, "request", func() net.Conn { return <-waiting })
				if how == CodeDropped {
					conn.Close()
				} else {
					soon(t, "Close", func() bool { c.Close(); return true })
				}
				fails(t, soon(t, test.request, func() error { return <-result }), how)
				equal(t, soon(t, "End", c.End), how)
				soon(t, "Close", func() bool { c.Close(); return true })
				returns(t, goroutines, descriptors)
			})
		}
	}
}

// The connection may end after the Machine accepts a channel and before anything
// here follows it. Whoever reads must learn why.
func TestEndBeforeFollowing(t *testing.T) {
	conns := make(chan net.Conn, 1)
	p := start(t, &peer{request: func(name string, conn net.Conn) bool {
		if strings.HasPrefix(name, "open:") {
			conns <- conn
		}
		return false
	}})
	for _, kind := range []string{"session", "direct-tcpip"} {
		for _, how := range []string{CodeClosed, CodeDropped} {
			t.Run(kind+"-"+how, func(t *testing.T) {
				goroutines, descriptors := resources(t)
				c := accept(t, dial(t, p.address, 0), "alex")
				opened, requests, err := c.client.OpenChannel(kind, nil)
				check(t, err)
				ch := newChannel(c)
				reading := make(chan *Output, 1)
				go func() { reading <- ch.Read() }()
				if conn := <-conns; how == CodeClosed {
					c.Close()
				} else {
					conn.Close()
				}
				equal(t, soon(t, "End", c.End), how)
				ch.start(c.take(opened, requests, "exec"), true)
				equal(t, soon(t, "Read", func() *Output { return <-reading }).End, how)
				equal(t, soon(t, "Read again", ch.Read).End, how)
				ch.Close()
				equal(t, soon(t, "Read after Close", ch.Read).End, CodeClosed)
				soon(t, "Connection.Close", func() bool { c.Close(); return true })
				returns(t, goroutines, descriptors)
			})
		}
	}
	// Close returns even if the Machine sent more requests than the SSH library
	// holds and nobody was taking them.
	t.Run("many-requests", func(t *testing.T) {
		sent := make(chan bool, 1)
		p := start(t, &peer{early: func(_ string, ch ssh.Channel, _ *ssh.Request) bool {
			for range 40 {
				ch.SendRequest("noise", false, nil)
			}
			sent <- true
			return false
		}})
		goroutines, descriptors := resources(t)
		c := accept(t, dial(t, p.address, 0), "alex")
		opened, requests, err := c.client.OpenChannel("session", nil)
		check(t, err)
		<-sent
		time.Sleep(50 * time.Millisecond) // for them to fill the queue
		closing := make(chan bool, 1)
		go func() { c.Close(); closing <- true }()
		equal(t, soon(t, "End", c.End), CodeClosed)
		ch := newChannel(c)
		ch.start(c.take(opened, requests, "exec"), true)
		equal(t, soon(t, "Read", ch.Read).End, CodeClosed)
		soon(t, "Connection.Close", func() bool { return <-closing })
		returns(t, goroutines, descriptors)
	})
	// A defect while following is an end too.
	t.Run("defect", func(t *testing.T) {
		c := accept(t, dial(t, p.address, 0), "alex")
		ch := newChannel(c)
		ch.follow(func() { panic("defect") })
		equal(t, soon(t, "Read", ch.Read).End, CodeInternal)
	})
}

// The same moment through the interface, for everything that opens a channel.
func TestEndOnAcceptance(t *testing.T) {
	toTheEnd := func(ch *Channel, err error) error {
		for err == nil {
			if output := ch.Read(); output.Ended {
				err = failure(output.End)
			}
		}
		return err
	}
	name, _ := sample(t, 100000)
	for accepted, use := range map[string]func(*Connection) error{
		"exec":         func(c *Connection) error { return toTheEnd(c.Run([]byte("sleep 1"))) },
		"shell":        func(c *Connection) error { return toTheEnd(c.OpenTerminal(nil, 80, 24)) },
		"direct-tcpip": func(c *Connection) error { return toTheEnd(c.OpenLoopback()) },
		"subsystem": func(c *Connection) error {
			files, err := c.OpenFiles()
			if err != nil {
				return err
			}
			d, err := files.OpenDownload([]byte(name))
			if err != nil {
				return err
			}
			_, err = download(d)
			return err
		},
	} {
		for _, how := range []string{CodeDropped, CodeClosed} {
			t.Run(accepted+"-"+how, func(t *testing.T) {
				moment := make(chan net.Conn, 1)
				p := start(t, &peer{accepted: func(kind string, conn net.Conn) {
					if kind == accepted {
						moment <- conn
					}
				}})
				var forward uint16
				if accepted == "direct-tcpip" {
					forward = 5900
				}
				for range 20 {
					c := accept(t, dial(t, p.address, forward), "alex")
					result := make(chan error, 1)
					go func() { result <- use(c) }()
					conn := soon(t, "acceptance", func() net.Conn { return <-moment })
					if how == CodeDropped {
						conn.Close()
					} else {
						c.Close()
					}
					fails(t, soon(t, accepted, func() error { return <-result }), how)
					c.Close()
				}
			})
		}
	}
}

// One hundred cycles, closing at every phase in turn, from two callers at once.
func TestCloseRepeatedly(t *testing.T) {
	const cycles = 100
	hold := make(chan struct{})
	free := start(t, &peer{})
	held := start(t, &peer{banners: func(func(string)) { <-hold }})
	name, _ := sample(t, 4<<20)
	files := func(work func(*Files)) func(*testing.T, *Connection) {
		return func(t *testing.T, c *Connection) {
			accept(t, c, "alex")
			f, err := c.OpenFiles()
			check(t, err)
			work(f)
		}
	}
	for _, phase := range []struct {
		name    string
		forward uint16
		reach   func(*testing.T, *Connection)
	}{
		{"new", 0, func(*testing.T, *Connection) {}},
		{"connected", 0, func(t *testing.T, c *Connection) { check(t, c.Connect()) }},
		{"asked", 0, func(t *testing.T, c *Connection) {
			check(t, c.Connect())
			check(t, c.Login("alex"))
			equal(t, next(t, c).Kind, EventHostKey)
		}},
		{"logged-in", 0, func(t *testing.T, c *Connection) { accept(t, c, "alex") }},
		{"shell", 0, func(t *testing.T, c *Connection) {
			accept(t, c, "alex")
			ch, err := c.OpenTerminal(nil, 80, 24)
			check(t, err)
			check(t, ch.Write([]byte("x")))
			go ch.Read()
		}},
		{"output", 0, func(t *testing.T, c *Connection) {
			accept(t, c, "alex")
			_, err := c.Run([]byte("head -c 3000000 /dev/zero")) // nobody reads
			check(t, err)
		}},
		{"loopback", 5900, func(t *testing.T, c *Connection) {
			accept(t, c, "alex")
			_, err := c.OpenLoopback()
			check(t, err)
		}},
		{"download", 0, files(func(f *Files) {
			d, err := f.OpenDownload([]byte(name))
			check(t, err)
			_, err = d.Next()
			check(t, err)
		})},
		{"upload", 0, files(func(f *Files) { go stage(f, []byte(name)) })},
	} {
		t.Run(phase.name, func(t *testing.T) {
			goroutines, descriptors := resources(t)
			for range cycles {
				c := newConnection(netip.MustParseAddrPort(free.address), phase.forward, productLimits)
				phase.reach(t, c)
				var closing sync.WaitGroup
				closing.Go(c.Close)
				closing.Go(c.Close)
				soon(t, "Close", func() bool { closing.Wait(); return true })
				ended(t, c, CodeClosed)
			}
			returns(t, goroutines, descriptors)
		})
	}
	t.Run("held", func(t *testing.T) { // the server keeps its own side until released
		goroutines, descriptors := resources(t)
		for range cycles {
			c := newConnection(netip.MustParseAddrPort(held.address), 0, productLimits)
			check(t, c.Connect())
			check(t, c.Login("alex"))
			check(t, c.Answer(next(t, c).Question, true))
			soon(t, "Close", func() bool { c.Close(); return true })
			equal(t, next(t, c).Code, CodeClosed)
		}
		close(hold)
		returns(t, goroutines, descriptors)
	})
}

// The end keeps what arrived before a drop, and a typed cause.
func TestDropKeepsOutput(t *testing.T) {
	conns := make(chan net.Conn, 1)
	p := start(t, &peer{
		request: func(name string, conn net.Conn) bool {
			if name == "exec" {
				conns <- conn
			}
			return false
		},
		exec: func(_ string, ch ssh.Channel) int {
			ch.Write([]byte("last words"))
			time.Sleep(100 * time.Millisecond)
			(<-conns).Close()
			return 0
		},
	})
	c := accept(t, dial(t, p.address, 0), "alex")
	ch, err := c.Run([]byte("x"))
	check(t, err)
	stdout, _, last := collect(t, ch)
	equal(t, stdout, "last words")
	equal(t, last.End, CodeDropped)
	equal(t, next(t, c).Code, CodeDropped)
}

// A silent network is noticed. One that is only slow is not mistaken for it.
func TestSilence(t *testing.T) {
	limits := productLimits
	limits.keepalive, limits.reply = 200*time.Millisecond, 400*time.Millisecond
	for _, mode := range []string{"frozen", "slow"} {
		t.Run(mode, func(t *testing.T) {
			p := start(t, &peer{})
			link := &link{}
			c := accept(t, dialWith(t, link.start(t, p.address), 0, limits), "alex")
			if mode == "frozen" {
				link.set(func([]byte) bool { time.Sleep(time.Hour); return false })
				start := time.Now()
				equal(t, soon(t, "End", c.End), CodeDropped)
				t.Log("noticed after", time.Since(start).Round(time.Millisecond))
				return
			}
			// The answer to a keepalive queues behind megabytes, for longer than its limit.
			link.set(func([]byte) bool { time.Sleep(20 * time.Millisecond); return true })
			ch, err := c.Run([]byte("head -c 3000000 /dev/zero"))
			check(t, err)
			go func() {
				for !ch.Read().Ended {
				}
			}()
			select {
			case <-c.done:
				t.Fatal("ended while bytes were arriving: ", c.End())
			case <-time.After(1500 * time.Millisecond):
			}
		})
	}
}

// link relays one TCP connection. The function set decides about each chunk that
// comes from the server.
type link struct {
	mu   sync.Mutex
	pass func([]byte) bool
}

func (l *link) set(pass func([]byte) bool) { l.mu.Lock(); l.pass = pass; l.mu.Unlock() }

func (l *link) start(t testing.TB, address string) string {
	t.Helper()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	check(t, err)
	t.Cleanup(func() { listener.Close() })
	go func() {
		client, err := listener.Accept()
		if err != nil {
			return
		}
		server, err := net.Dial("tcp4", address)
		if err != nil {
			client.Close()
			return
		}
		t.Cleanup(func() { server.Close(); client.Close() })
		go func() { io.Copy(server, client); server.Close() }()
		defer client.Close()
		b := make([]byte, 4096)
		for {
			n, err := server.Read(b)
			if err != nil {
				return
			}
			l.mu.Lock()
			pass := l.pass
			l.mu.Unlock()
			if pass != nil && !pass(b[:n]) {
				continue
			}
			if _, err := client.Write(b[:n]); err != nil {
				return
			}
		}
	}()
	return listener.Addr().String()
}

// Close returns after the work, not before it.
func TestCloseWaits(t *testing.T) {
	c := accept(t, dial(t, start(t, &peer{}).address, 0), "alex")
	var finished atomic.Bool
	c.spawn(func() { <-c.done; time.Sleep(100 * time.Millisecond); finished.Store(true) })
	c.Close()
	if !finished.Load() {
		t.Fatal("work after Close")
	}
}

// A defect here ends the connection, not the app.
func TestPanic(t *testing.T) {
	c := accept(t, dial(t, start(t, &peer{}).address, 0), "alex")
	c.spawn(func() { panic("defect") })
	equal(t, soon(t, "End", c.End), CodeInternal)
}
