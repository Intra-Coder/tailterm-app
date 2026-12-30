package transport

import (
	"bytes"
	"context"
	"errors"
	"net"
	"net/netip"
	"os"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"golang.org/x/crypto/ssh"
)

// Limits of one connection. Tests shorten them.
type limits struct {
	connect   time.Duration // TCP, and then the wait for the first host key
	answer    time.Duration // the owner reading a fingerprint
	reanswer  time.Duration // a program comparing a key in a re-exchange
	login     time.Duration // a held login, Approval included
	keepalive time.Duration
	reply     time.Duration // silence after a keepalive, or after a TCP one before the login ends
	files     time.Duration // the start of the SFTP subsystem
}

var productLimits = limits{
	connect:   30 * time.Second,
	answer:    5 * time.Minute,
	reanswer:  5 * time.Second,
	login:     36 * time.Minute,
	keepalive: 15 * time.Second,
	reply:     10 * time.Second,
	files:     30 * time.Second,
}

const (
	sshPort         = 22
	maxQueuedEvents = 256
	maxQueuedBytes  = 1 << 20
)

// Kinds of Event.
const (
	EventHostKey  = "hostKey"  // answer Question with Connection.Answer; Data is the key blob
	EventBanner   = "banner"   // Data is the text as the Machine sent it
	EventLoggedIn = "loggedIn" // channels may be opened
	EventEnded    = "ended"    // Code says why; every later Next returns it again
)

// Event is one step of a login or the end of a connection.
type Event struct {
	Kind     string
	Data     []byte
	Question int64
	Rekey    bool // the key came in a re-exchange, instead of another one accepted before
	Code     string
}

// Connection is one attempt to reach a Machine at one address. It is never
// redialled. Call Connect, then Login, and read Next until EventEnded.
type Connection struct {
	address netip.AddrPort
	forward uint16 // the only loopback port this connection may reach, or 0
	limits  limits
	done    chan struct{} // closed when the connection ends
	work    sync.WaitGroup

	mu        sync.Mutex
	changed   sync.Cond // the queue or the end changed
	state     int
	socket    *socket
	client    *ssh.Client
	preferred []string
	accepted  []byte      // the key blob of this connection, dropped with it
	deadline  *time.Timer // of the login phase in progress
	queue     []*Event
	queued    int
	questions int64
	question  *question
	forwarded bool
	end       string
}

const (
	stateNew = iota
	stateConnecting
	stateConnected
	stateLogin
	stateLoggedIn
)

type question struct {
	id     int64
	answer chan bool
}

// NewConnection prepares a connection to an IP literal that the caller already
// filtered. A name is refused, so nothing is ever resolved here. With a
// forwardPort other than 0 the connection can only open that port on the
// Machine's own 127.0.0.1, once: no terminal, command or files.
func NewConnection(address string, forwardPort int32) (*Connection, error) {
	ip, err := netip.ParseAddr(address)
	if err != nil || ip.Zone() != "" || ip.Is4In6() || forwardPort < 0 || forwardPort > 65535 {
		return nil, failure(CodeInvalidArgument)
	}
	return newConnection(netip.AddrPortFrom(ip, sshPort), uint16(forwardPort), productLimits), nil
}

func newConnection(address netip.AddrPort, forward uint16, limits limits) *Connection {
	c := &Connection{address: address, forward: forward, limits: limits, done: make(chan struct{})}
	c.changed.L = &c.mu
	return c
}

// SeedQuery allows the longer first confirmation of a list search.
// Access counts the wait from delivery to the window.
func (c *Connection) SeedQuery() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.state == stateNew {
		c.limits.answer = 31 * time.Minute
	}
}

// PreferHostKey moves the algorithms that produce this key blob to the front of
// the offer. It only orders: trust is asked for in EventHostKey all the same.
func (c *Connection) PreferHostKey(blob []byte) error {
	key, err := ssh.ParsePublicKey(blob)
	if err != nil {
		return failure(CodeInvalidArgument)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.state >= stateLogin {
		return failure(CodeWrongState)
	}
	c.preferred = append(c.preferred, key.Type())
	return nil
}

// Connect opens the TCP connection and sends nothing. The caller may race
// several connections here and close the losers before any SSH byte.
func (c *Connection) Connect() (err error) {
	defer c.guard(&err)
	if !c.advance(stateNew, stateConnecting) {
		return c.stateError()
	}
	ctx, cancel := context.WithTimeout(context.Background(), c.limits.connect)
	defer cancel()
	dialed := make(chan struct{})
	defer close(dialed)
	if !c.spawn(func() {
		select {
		case <-c.done:
			cancel()
		case <-dialed:
		}
	}) {
		return c.stateError()
	}
	// A literal address: the dialer has nothing to look up.
	conn, err := (&net.Dialer{KeepAlive: -1}).DialContext(ctx, "tcp", c.address.String())
	if err != nil {
		c.finish(CodeUnreachable)
		return failure(c.End())
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.end != "" {
		conn.Close()
		return failure(c.end)
	}
	c.socket = &socket{Conn: conn, start: time.Now()}
	c.state = stateConnected
	return nil
}

// Login starts the SSH handshake and returns. The only method offered is none.
func (c *Connection) Login(user string) error {
	if user == "" {
		return failure(CodeInvalidArgument)
	}
	if !c.advance(stateConnected, stateLogin) || !c.spawn(func() { c.login(user) }) {
		return c.stateError()
	}
	return nil
}

func (c *Connection) login(user string) {
	// The limit covers the network only: it stops while the owner reads a key.
	c.limit(c.limits.connect, CodeUnreachable)
	config := &ssh.ClientConfig{
		User:              user,
		HostKeyAlgorithms: hostKeyAlgorithms(c.preferred),
		// x/crypto verifies the signature in every exchange and calls this for the
		// first key and for any key that differs from the last one accepted.
		HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error { return c.identify(key.Marshal()) },
		BannerCallback: func(text string) error {
			c.push(&Event{Kind: EventBanner, Data: []byte(text)})
			return nil
		},
		// No Auth: none is the only method.
	}
	conn, channels, requests, err := ssh.NewClientConn(c.socket, c.address.String(), config)
	if err != nil {
		switch {
		case !c.identified():
			c.finish(CodeUnreachable)
		// The library says this only after an answer. With no other method to try, a
		// connection lost during a held login returns its own error.
		case strings.Contains(err.Error(), "unable to authenticate"):
			c.finish(CodeLoginRefused)
		default:
			c.finish(CodeDropped)
		}
		return
	}
	c.attach(ssh.NewClient(conn, channels, requests))
}

// attach takes over a connection whose login is complete.
func (c *Connection) attach(client *ssh.Client) {
	c.socket.probe(false, c.limits.keepalive, c.limits.reply) // the SSH ones begin here
	c.mu.Lock()
	c.client = client
	c.state = stateLoggedIn
	c.stopDeadline()
	c.mu.Unlock()
	c.push(&Event{Kind: EventLoggedIn})
	c.spawn(func() {
		client.Wait()
		c.finish(CodeDropped)
	})
	c.spawn(func() {
		ticker := time.NewTicker(c.limits.keepalive)
		defer ticker.Stop()
		for {
			select {
			case <-c.done:
				return
			case <-ticker.C:
				if c.probe() != nil {
					return
				}
			}
		}
	})
}

// identify accepts the first key the caller trusts, and only that key after it.
func (c *Connection) identify(blob []byte) error {
	c.mu.Lock()
	accepted := c.accepted
	if accepted == nil {
		c.stopDeadline()
	}
	c.mu.Unlock()
	if accepted == nil {
		if !c.ask(blob, false) {
			return failure(CodeHostKeyRefused)
		}
		c.mu.Lock()
		c.accepted = blob
		c.mu.Unlock()
		c.limit(c.limits.login, CodeLoginTimeout)
		return nil
	}
	if !bytes.Equal(blob, accepted) {
		if c.ask(blob, true) {
			c.finish(CodeHostKeyChanged)
		}
		return failure(CodeHostKeyChanged)
	}
	return nil
}

func (c *Connection) identified() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.accepted != nil
}

// limit replaces the deadline of the login phase in progress.
func (c *Connection) limit(d time.Duration, code string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.stopDeadline()
	if c.end == "" {
		c.deadline = time.AfterFunc(d, func() { c.finish(code) })
	}
}

func (c *Connection) stopDeadline() {
	if c.deadline != nil {
		c.deadline.Stop()
	}
}

// ask waits for the caller's decision. Silence and refusal both end the connection.
func (c *Connection) ask(blob []byte, rekey bool) bool {
	c.mu.Lock()
	c.questions++
	q := &question{c.questions, make(chan bool, 1)}
	c.question = q
	c.mu.Unlock()
	c.push(&Event{Kind: EventHostKey, Data: blob, Question: q.id, Rekey: rekey})
	limit := c.limits.answer
	if rekey {
		limit = c.limits.reanswer
	}
	timer := time.NewTimer(limit)
	defer timer.Stop()
	var lost <-chan struct{}
	stop := func() {}
	if !rekey { // a program answers that one at once
		c.socket.probe(true, c.limits.keepalive, c.limits.reply) // until attach
		lost, stop = c.socket.watch()
		defer stop()
	}
	select {
	case <-lost: // nobody may accept the key of a connection that is gone
		c.finish(CodeDropped)
	case trusted := <-q.answer:
		if !trusted {
			c.finish(CodeHostKeyRefused)
			return false
		}
		stop() // the last bytes and the end may have come with the answer
		select {
		case <-lost:
			c.finish(CodeDropped)
			return false
		default:
			return true
		}
	case <-timer.C:
		c.finish(CodeHostKeyUnanswered)
	case <-c.done:
	}
	return false
}

// Answer decides about the key in one EventHostKey, once.
func (c *Connection) Answer(question int64, trusted bool) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.end != "" {
		return failure(c.end)
	}
	if c.question == nil || c.question.id != question {
		return failure(CodeWrongState)
	}
	c.question.answer <- trusted
	c.question = nil
	return nil
}

// Next waits for the next event. One reader at a time.
func (c *Connection) Next() *Event {
	c.mu.Lock()
	defer c.mu.Unlock()
	for len(c.queue) == 0 {
		if c.end != "" {
			return &Event{Kind: EventEnded, Code: c.end}
		}
		c.changed.Wait()
	}
	event := c.queue[0]
	c.queue = c.queue[1:]
	c.queued -= len(event.Data)
	return event
}

func (c *Connection) push(event *Event) {
	c.mu.Lock()
	full := len(c.queue) >= maxQueuedEvents || c.queued+len(event.Data) > maxQueuedBytes
	if c.end == "" && !full {
		c.queue = append(c.queue, event)
		c.queued += len(event.Data)
		c.changed.Broadcast()
	}
	c.mu.Unlock()
	if full {
		c.finish(CodeFlooded)
	}
}

// Probe asks the Machine for a sign of life and waits for it, for a return from
// the background. An error means the connection has ended.
func (c *Connection) Probe() (err error) {
	defer c.guard(&err)
	if !c.ready() {
		return c.stateError()
	}
	return c.probe()
}

func (c *Connection) probe() error {
	answered := make(chan error, 1)
	if !c.spawn(func() {
		// A refusal is an answer too. An error means the SSH connection is over.
		_, _, err := c.client.SendRequest("keepalive@openssh.com", true, nil)
		answered <- err
	}) {
		return c.stateError()
	}
	since := c.socket.now()
	wait := c.limits.reply
	for {
		asked := time.Now()
		timer := time.NewTimer(wait)
		select {
		case err := <-answered:
			timer.Stop()
			if err == nil {
				return nil
			}
			c.finish(CodeDropped)
			return failure(c.End())
		case <-c.done:
			timer.Stop()
			return failure(c.End())
		case <-timer.C:
		}
		// The reply queues behind a transfer on a slow network, so any byte since
		// counts. A timer far past its time means the process was suspended.
		if time.Since(asked) > 2*wait {
			since = c.socket.now()
		}
		since = max(since, time.Duration(c.socket.heard.Load()))
		if wait = since + c.limits.reply - c.socket.now(); wait <= 0 {
			c.finish(CodeDropped)
			return failure(c.End())
		}
	}
}

// verdict is why an operation failed: how the connection ended, if it did,
// otherwise the given code.
func (c *Connection) verdict(code string) error {
	if err := c.probe(); err != nil {
		return err
	}
	return failure(code)
}

func (c *Connection) ready() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.end == "" && c.state == stateLoggedIn
}

// wait runs work that may block on the Machine and returns early if closed or
// the connection ends. The work itself still counts for Close.
func wait[T any](c *Connection, closed <-chan struct{}, work func() (T, error)) (T, error) {
	type result struct {
		value T
		err   error
	}
	results, gone := make(chan result), make(chan struct{})
	defer close(gone)
	var none T
	if !c.spawn(func() {
		value, err := work()
		select {
		case results <- result{value, err}:
		case <-gone: // nobody else can close what came too late
			if value, ok := any(value).(interface{ Close() }); ok && err == nil {
				value.Close()
			}
		}
	}) {
		return none, c.stateError()
	}
	select {
	case r := <-results:
		return r.value, r.err
	case <-closed:
		return none, failure(CodeClosed)
	case <-c.done:
		return none, failure(c.End())
	}
}

// End waits until the connection ends and returns the first cause.
func (c *Connection) End() string {
	<-c.done
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.end
}

// Close ends the connection and everything opened on it, and returns when all of
// its work has stopped. Calling it again is harmless.
func (c *Connection) Close() {
	c.finish(CodeClosed)
	c.work.Wait()
}

// finish records the first cause, wakes every waiter and closes the socket.
func (c *Connection) finish(code string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.end != "" {
		return
	}
	c.end = code
	if code == CodeClosed {
		c.queue = nil // the caller left
	}
	c.stopDeadline()
	close(c.done)
	c.changed.Broadcast()
	if c.socket != nil {
		c.socket.Close()
	}
}

func (c *Connection) advance(from, to int) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.end != "" || c.state != from {
		return false
	}
	c.state = to
	return true
}

func (c *Connection) stateError() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.end != "" {
		return failure(c.end)
	}
	return failure(CodeWrongState)
}

// spawn runs work that Close waits for. False means the connection has ended.
func (c *Connection) spawn(work func()) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.end != "" {
		return false
	}
	c.work.Go(func() {
		defer c.guard(new(error))
		work()
	})
	return true
}

// guard turns a panic into an error: one that reaches Swift ends the app.
func (c *Connection) guard(err *error) {
	if recover() != nil {
		c.finish(CodeInternal)
		*err = failure(CodeInternal)
	}
}

// socket records when the Machine was last heard and whether the network failed.
type socket struct {
	net.Conn
	start  time.Time
	heard  atomic.Int64
	broken atomic.Bool
	ahead  []byte // read by watch, for the next Read
}

// maxAhead is far more than a Machine has to say before it knows the answer. One
// that gets there is cut off: past it, its end could not be noticed.
const maxAhead = 64 << 10

// watch reads ahead while the SSH library does not read, which is how the end of
// the connection is noticed: it waits inside the host key callback. lost closes at
// that end, and stop hands the socket back with every byte kept.
func (s *socket) watch() (lost <-chan struct{}, stop func()) {
	ended, stopped := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(stopped)
		b := make([]byte, 4<<10)
		for {
			n, err := s.Conn.Read(b[:min(len(b), maxAhead-len(s.ahead))])
			if n > 0 {
				s.heard.Store(int64(s.now()))
				s.ahead = append(s.ahead, b[:n]...)
			}
			if errors.Is(err, os.ErrDeadlineExceeded) {
				return
			}
			if err != nil || len(s.ahead) == maxAhead {
				close(ended)
				return
			}
		}
	}()
	return ended, func() {
		s.SetReadDeadline(time.Unix(1, 0))
		<-stopped
		s.SetReadDeadline(time.Time{})
	}
}

// probe makes TCP end a connection whose network went silent for idle and reply
// together. SSH has nothing to ask before the login ends. The system of the
// Machine answers by itself, so waiting for a person there is not silence.
func (s *socket) probe(on bool, idle, reply time.Duration) {
	tcp, ok := s.Conn.(*net.TCPConn)
	if !ok {
		return
	}
	tcp.SetKeepAliveConfig(net.KeepAliveConfig{Enable: on, Idle: idle, Interval: reply / 2, Count: 2})
	// While sent bytes wait for their acknowledgement, TCP repeats them instead
	// of probing, for many minutes unless told otherwise. 0 is the system's limit.
	option, limit := 0x80, (idle+reply)/time.Second // TCP_RXT_CONNDROPTIME of Apple's systems
	if runtime.GOOS == "linux" {
		option, limit = 0x12, (idle+reply)/time.Millisecond // TCP_USER_TIMEOUT
	}
	if !on {
		limit = 0
	}
	if raw, err := tcp.SyscallConn(); err == nil {
		raw.Control(func(fd uintptr) { syscall.SetsockoptInt(int(fd), syscall.IPPROTO_TCP, option, int(limit)) })
	}
}

func (s *socket) now() time.Duration { return time.Since(s.start) }

func (s *socket) Read(b []byte) (int, error) {
	if len(s.ahead) > 0 {
		n := copy(b, s.ahead)
		s.ahead = s.ahead[n:]
		return n, nil
	}
	n, err := s.Conn.Read(b)
	if n > 0 {
		s.heard.Store(int64(s.now()))
	}
	if err != nil {
		s.broken.Store(true)
	}
	return n, err
}

func (s *socket) Write(b []byte) (int, error) {
	n, err := s.Conn.Write(b)
	if err != nil && !errors.Is(err, net.ErrClosed) {
		s.broken.Store(true)
	}
	return n, err
}
