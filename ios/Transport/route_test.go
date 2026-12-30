package transport

import (
	"bytes"
	"crypto/des"
	"encoding/hex"
	"fmt"
	"io"
	"math/bits"
	"net"
	"net/netip"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// T40. The same synthetic password, challenge, reply and pixel as the Swift
// motor test. This test exercises the Go wire, without a gomobile bridge.
const routeVersion = "RFB 003.008\n"

func routeBytes(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

var (
	routeChallenge = routeBytes("000102030405060708090a0b0c0d0e0f")
	routeAnswer    = routeBytes("b866924125c8eebb9debc1db61c538e2")
	routeSetup     = routeBytes("000100012018000100ff00ff00ff10080000000000000000")
	routeRequest   = routeBytes("000000002018000100ff00ff00ff10080000000002000002000000000000000103000000000000010001")
	routeFrame     = routeBytes("00000001000000000001000100000000efcdab00")
)

func serveRFB(conn net.Conn) error {
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(10 * time.Second)); err != nil {
		return err
	}
	for i, round := range []struct{ send, want []byte }{
		{[]byte(routeVersion), []byte(routeVersion)},
		{[]byte{1, 2}, []byte{2}},
		{routeChallenge, routeAnswer},
		{make([]byte, 4), []byte{1}},
		{routeSetup, routeRequest},
		{routeFrame, []byte{3, 1, 0, 0, 0, 0, 0, 1, 0, 1}},
	} {
		if _, err := conn.Write(round.send); err != nil {
			return err
		}
		buf := make([]byte, len(round.want))
		if _, err := io.ReadFull(conn, buf); err != nil {
			return err
		}
		if !bytes.Equal(buf, round.want) {
			return fmt.Errorf("unexpected RFB message at step %d", i)
		}
	}
	return nil
}

func readRoute(t *testing.T, ch *Channel, want []byte) []byte {
	t.Helper()
	var buf []byte
	for len(buf) < len(want) {
		part := soon(t, "RFB", ch.Read)
		if part.Ended || part.IsError {
			t.Fatal("unexpected end of RFB", part.End)
		}
		buf = append(buf, part.Data...)
	}
	equal(t, bytes.Equal(buf, want), true)
	return buf
}

func routeListener(t *testing.T, network, addr string) (*net.TCPListener, uint16) {
	t.Helper()
	address, err := net.ResolveTCPAddr(network, addr)
	check(t, err)
	l, err := net.ListenTCP(network, address)
	check(t, err)
	t.Cleanup(func() { l.Close() })
	return l, uint16(l.Addr().(*net.TCPAddr).Port)
}

func untouched(t *testing.T, l *net.TCPListener) {
	t.Helper()
	check(t, l.SetDeadline(time.Now().Add(30*time.Millisecond)))
	conn, err := l.Accept()
	if err == nil {
		conn.Close()
		t.Fatal("unexpected direct or repeated connection")
	}
	if e, ok := err.(net.Error); !ok || !e.Timeout() {
		t.Fatal(err)
	}
}

func TestRouteOpenSSH(t *testing.T) {
	l, port := routeListener(t, "tcp4", "127.0.0.1:0")
	// A reachable direct endpoint on a different IP, at the same port.
	control, _ := routeListener(t, "tcp4", fmt.Sprintf("127.0.0.2:%d", port))
	allowed := fmt.Sprintf("AllowTcpForwarding local\nPermitOpen 127.0.0.1:%d", port)
	for _, options := range []string{"AllowTcpForwarding no", "PermitOpen 127.0.0.1:1"} {
		c := openSSH(t, port, options)
		_, err := c.OpenLoopback()
		fails(t, err, CodeForwardingDenied)
		c.Close()
		untouched(t, l)
	}
	c := openSSH(t, port, allowed)
	ch, err := c.OpenLoopback()
	check(t, err)
	check(t, l.SetDeadline(time.Now().Add(5*time.Second)))
	conn, err := l.Accept()
	check(t, err)
	served := make(chan error, 1)
	go func() { served <- serveRFB(conn) }()
	readRoute(t, ch, []byte(routeVersion))
	check(t, ch.Write([]byte(routeVersion)))
	readRoute(t, ch, []byte{1, 2})
	check(t, ch.Write([]byte{2}))
	challenge := readRoute(t, ch, routeChallenge)
	password := []byte("password")
	for i, b := range password {
		password[i] = bits.Reverse8(b)
	}
	cipher, err := des.NewCipher(password)
	check(t, err)
	clear(password)
	cipher.Encrypt(challenge[:8], challenge[:8])
	cipher.Encrypt(challenge[8:], challenge[8:])
	check(t, ch.Write(challenge))
	clear(challenge)
	readRoute(t, ch, make([]byte, 4))
	check(t, ch.Write([]byte{1}))
	readRoute(t, ch, routeSetup)
	check(t, ch.Write(routeRequest))
	readRoute(t, ch, routeFrame)
	check(t, ch.Write([]byte{3, 1, 0, 0, 0, 0, 0, 1, 0, 1}))
	check(t, <-served)
	_, err = c.OpenLoopback()
	fails(t, err, CodeWrongState)
	c.Close()
	for _, end := range []string{CodeDropped, CodeClosed} {
		c := openSSH(t, port, allowed)
		ch, err := c.OpenLoopback()
		check(t, err)
		check(t, l.SetDeadline(time.Now().Add(5*time.Second)))
		server, err := l.Accept()
		check(t, err)
		check(t, server.SetDeadline(time.Now().Add(5*time.Second)))
		_, err = server.Write([]byte(routeVersion))
		check(t, err)
		readRoute(t, ch, []byte(routeVersion))
		if end == CodeDropped {
			c.socket.Close()
		} else {
			c.Close()
		}
		equal(t, next(t, c).Code, end)
		if ch.Write([]byte(routeVersion)) == nil {
			t.Fatal("sent a version after loss")
		}
		n, err := server.Read(make([]byte, 1))
		equal(t, n, 0)
		equal(t, err, io.EOF)
		server.Close()
	}
	untouched(t, l)
	l.Close()

	other, _ := routeListener(t, "tcp6", fmt.Sprintf("[::1]:%d", port))
	stopped := openSSH(t, port, allowed)
	_, err = stopped.OpenLoopback()
	fails(t, err, CodePortRefused)
	stopped.Close()
	untouched(t, other)
	untouched(t, control)
}

// Change the server's real signing key only after the client read the greeting.
type changingHost struct {
	ssh.Signer
	replacement ssh.Signer
	rotated     atomic.Bool
}

func (h *changingHost) PublicKey() ssh.PublicKey {
	if h.rotated.Load() {
		return h.replacement.PublicKey()
	}
	return h.Signer.PublicKey()
}
func (h *changingHost) Sign(r io.Reader, b []byte) (*ssh.Signature, error) {
	if h.rotated.Load() {
		return h.replacement.Sign(r, b)
	}
	return h.Signer.Sign(r, b)
}

func TestRouteEnd(t *testing.T) {
	for _, end := range []string{CodeHostKeyChanged, CodeDropped, CodeClosed} {
		t.Run(end, func(t *testing.T) {
			host := &changingHost{Signer: ed25519Key(t), replacement: ed25519Key(t)}
			var opens atomic.Int32
			socket := make(chan net.Conn, 1)
			p := start(t, &peer{keys: []ssh.Signer{host}, rekeyAfter: 4096,
				accepted: func(kind string, conn net.Conn) {
					if kind == "direct-tcpip" {
						opens.Add(1)
						socket <- conn
					}
				},
			})
			c, err := NewConnection("100.64.0.7", 5901)
			check(t, err)
			equal(t, c.address.String(), "100.64.0.7:22")
			// Redirect only the SSH connection to the isolated test server.
			c.address = netip.MustParseAddrPort(p.address)
			t.Cleanup(c.Close)
			check(t, c.Connect())
			check(t, c.Login("visitor"))
			key := next(t, c)
			equal(t, key.Kind, EventHostKey)
			equal(t, bytes.Equal(key.Data, host.PublicKey().Marshal()), true)
			check(t, c.Answer(key.Question, true))
			equal(t, next(t, c).Kind, EventLoggedIn)
			ch, err := c.OpenLoopback()
			check(t, err)
			readRoute(t, ch, []byte(routeVersion))
			conn := <-socket
			switch end {
			case CodeHostKeyChanged:
				host.rotated.Store(true)
				check(t, ch.Write(make([]byte, 8192)))
				check(t, ch.Write([]byte{1}))
				changed := next(t, c)
				equal(t, changed.Rekey, true)
				equal(t, bytes.Equal(changed.Data, host.replacement.PublicKey().Marshal()), true)
				check(t, c.Answer(changed.Question, true)) // even a mistaken yes cannot continue
			case CodeDropped:
				conn.Close()
			case CodeClosed:
				c.Close()
			}
			equal(t, next(t, c).Code, end)
			_, _, last := collect(t, ch)
			equal(t, last.End, end)
			_, err = c.OpenLoopback()
			if err == nil {
				t.Fatal("reopened after end")
			}
			equal(t, opens.Load(), int32(1))
		})
	}
}
