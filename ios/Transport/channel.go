package transport

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"slices"
	"sync"

	"golang.org/x/crypto/ssh"
)

const (
	loopback     = "127.0.0.1"
	maxOutput    = 64 << 10  // one Output
	maxUnread    = 256 << 10 // then the SSH window stops the Machine
	maxDimension = 10000
)

// Output is a batch of bytes from a channel, or its end.
type Output struct {
	Data    []byte
	IsError bool // from the standard error of a command
	Ended   bool // the last one, without Data; every later Read returns it again
	End     string
	Status  int64 // when End is EndExited
}

// Channel is a terminal, a running command or the connection to the loopback
// port. Read it until Ended: one reader and one writer at a time.
type Channel struct {
	c      *Connection
	closed chan struct{}
	once   sync.Once
	ready  chan struct{} // there may be something to read
	room   chan struct{} // there may be room to queue

	mu     sync.Mutex
	ssh    ssh.Channel
	queue  []*Output
	unread int
	last   *Output
}

func newChannel(c *Connection) *Channel {
	return &Channel{c: c, closed: make(chan struct{}), ready: make(chan struct{}, 1), room: make(chan struct{}, 1)}
}

// OpenTerminal starts a command in an xterm-256color terminal, or the login shell
// if the command is empty. After EndEOF, or the end of the connection, the command
// may have run. After CodeChannelRefused it did not.
func (c *Connection) OpenTerminal(command []byte, columns, rows int32) (_ *Channel, err error) {
	defer c.guard(&err)
	if !dimensions(columns, rows) {
		return nil, failure(CodeInvalidArgument)
	}
	if !c.ready() || c.forward != 0 {
		return nil, c.stateError()
	}
	start, payload := "shell", []byte(nil)
	if len(command) > 0 {
		start, payload = "exec", commandPayload(command)
	}
	channel := newChannel(c)
	return wait(c, nil, func() (*Channel, error) {
		ch, err := c.open("session", nil, start)
		if err != nil {
			return nil, c.openFailure(err)
		}
		terminal := ssh.Marshal(struct {
			Term                         string
			Columns, Rows, Width, Height uint32
			Modes                        string
		}{"xterm-256color", uint32(columns), uint32(rows), 0, 0, "\x00"})
		// Many programs use 24-bit colour only when COLORTERM says so. The Machine
		// may ignore it.
		ch.SendRequest("env", false, ssh.Marshal(struct{ Name, Value string }{"COLORTERM", "truecolor"}))
		for _, request := range []struct {
			name    string
			payload []byte
		}{{"pty-req", terminal}, {start, payload}} {
			ok, err := ch.SendRequest(request.name, true, request.payload)
			if err == nil && ok {
				continue
			}
			ch.Close()
			if err != nil && request.name == start { // closed without an answer: it may have run
				return nil, c.verdict(EndEOF)
			}
			return nil, c.verdict(CodeChannelRefused)
		}
		channel.start(ch, true)
		return channel, nil
	})
}

// Run executes one command without a terminal and with empty input. It returns
// at once: a refusal comes as Output.End, so Close can give up at any moment.
func (c *Connection) Run(command []byte) (_ *Channel, err error) {
	defer c.guard(&err)
	if len(command) == 0 {
		return nil, failure(CodeInvalidArgument)
	}
	if !c.ready() || c.forward != 0 {
		return nil, c.stateError()
	}
	channel := newChannel(c)
	payload := commandPayload(command)
	if !channel.follow(func() {
		ch, err := c.open("session", nil, "exec")
		if err != nil {
			channel.finish(c.openFailure(err).Error(), 0)
			return
		}
		select {
		case <-channel.closed: // given up before the command was sent
			ch.Close()
			return
		default:
		}
		if ok, err := ch.SendRequest("exec", true, payload); err != nil {
			channel.finish(c.verdict(EndEOF).Error(), 0)
		} else if !ok {
			ch.Close()
			channel.finish(CodeCommandRefused, 0)
		} else {
			ch.CloseWrite()
			channel.start(ch, true)
		}
	}) {
		return nil, c.stateError()
	}
	return channel, nil
}

func commandPayload(command []byte) []byte {
	return ssh.Marshal(struct{ Command string }{string(command)})
}

// OpenLoopback connects to the port fixed in NewConnection on the Machine's own
// 127.0.0.1. It works once per connection.
func (c *Connection) OpenLoopback() (_ *Channel, err error) {
	defer c.guard(&err)
	if !c.ready() || c.forward == 0 {
		return nil, c.stateError()
	}
	c.mu.Lock()
	again := c.forwarded
	c.forwarded = true
	c.mu.Unlock()
	if again {
		return nil, failure(CodeWrongState)
	}
	channel := newChannel(c)
	return wait(c, nil, func() (*Channel, error) {
		ch, err := c.open("direct-tcpip", ssh.Marshal(struct {
			Address    string
			Port       uint32
			Origin     string
			OriginPort uint32
		}{loopback, uint32(c.forward), loopback, 0}), "")
		if refusal, ok := errors.AsType[*ssh.OpenChannelError](err); ok {
			return nil, failure(forwardingFailure(refusal, c.forward))
		}
		if err != nil {
			return nil, c.verdict(CodeTargetConnectFailed)
		}
		channel.start(ch, false)
		return channel, nil
	})
}

// forwardingFailure separates the refusals. SSH has no code for a closed port:
// it is a failed connection whose text one of the known servers writes for it.
func forwardingFailure(refusal *ssh.OpenChannelError, port uint16) string {
	target := fmt.Sprintf("dial tcp %s:%d: connect: connection refused", loopback, port)
	closed := []string{
		"Connection refused",     // OpenSSH
		"ssh-monitor: " + target, // Tailscale
		target,                   // Tailscale before the monitor
	}
	switch {
	case refusal.Reason == ssh.Prohibited:
		return CodeForwardingDenied
	case refusal.Reason == ssh.UnknownChannelType:
		return CodeForwardingUnsupported
	case refusal.Reason == ssh.ConnectionFailed && slices.Contains(closed, refusal.Message):
		return CodePortRefused
	}
	return CodeTargetConnectFailed
}

func (c *Connection) openFailure(err error) error {
	if _, ok := errors.AsType[*ssh.OpenChannelError](err); ok {
		return failure(CodeChannelRefused)
	}
	return c.verdict(CodeChannelRefused)
}

// opened is a channel and what the Machine reported about its end.
type opened struct {
	ssh.Channel
	over   chan struct{} // the Machine closed it: end and status are final
	end    string
	status int64
}

// open opens a channel on which the request start, if any, will run a program.
func (c *Connection) open(kind string, data []byte, start string) (*opened, error) {
	ch, requests, err := c.client.OpenChannel(kind, data)
	if err != nil {
		return nil, err
	}
	return c.take(ch, requests, start), nil
}

// take answers the requests of a channel from its first moment to its last. The
// SSH library holds 16 and then stops the whole connection, Close included. What
// it says about an end counts only after the Machine accepted the request start:
// before that no program ran, and the Machine is not to be believed later either.
func (c *Connection) take(ch ssh.Channel, requests <-chan *ssh.Request, start string) *opened {
	o := &opened{Channel: ch, over: make(chan struct{}), end: EndEOF}
	work := func() {
		defer close(o.over)
		reported, early := false, false
		for request := range requests {
			switch {
			case request.Type != "exit-status" && request.Type != "exit-signal":
			case early || start == "" || request.After != start:
				o.end, o.status, early = EndEOF, 0, true
			case request.Type == "exit-signal":
				o.end, o.status = EndSignal, 0
			case o.end == EndSignal:
			case reported || request.WantReply || len(request.Payload) != 4: // two answers are none
				o.end, o.status, reported = EndEOF, 0, true
			default:
				o.end, o.status, reported = EndExited, int64(binary.BigEndian.Uint32(request.Payload)), true
			}
			if request.WantReply {
				request.Reply(false, nil)
			}
		}
	}
	if !c.spawn(work) {
		work() // the socket is closed, so this is short
	}
	return o
}

// start follows an open channel until the Machine closes it.
func (ch *Channel) start(opened *opened, stderr bool) {
	ch.mu.Lock()
	ch.ssh = opened
	ch.mu.Unlock()
	if !ch.follow(func() {
		var copies sync.WaitGroup
		// Both streams share one window, so both are always drained.
		copies.Go(func() { ch.copy(opened, false, true) })
		copies.Go(func() { ch.copy(opened.Stderr(), true, stderr) })
		copies.Wait()
		<-opened.over
		end, status := opened.end, opened.status
		// Without a status, or if the network failed under the last bytes, the
		// connection may be the cause.
		if end == EndEOF || ch.c.socket.broken.Load() {
			end, status = ch.c.verdict(end).Error(), 0
		}
		ch.finish(end, status)
	}) {
		ch.finish(ch.c.End(), 0) // it ended after the Machine accepted the channel
	}
	select {
	case <-ch.closed: // Close ran before ssh was set
		ch.c.spawn(func() { opened.Close() })
	default:
	}
}

// follow runs the work that will report the end of the channel, and reports it
// if that work breaks. False means that the connection has ended.
func (ch *Channel) follow(work func()) bool {
	return ch.c.spawn(func() {
		var broken error
		defer func() {
			if broken != nil {
				ch.finish(broken.Error(), 0)
			}
		}()
		defer ch.c.guard(&broken)
		work()
	})
}

func (ch *Channel) copy(from io.Reader, stderr, keep bool) {
	defer ch.c.guard(new(error))
	buffer := make([]byte, 32<<10)
	for {
		n, err := from.Read(buffer)
		if n > 0 && keep {
			ch.put(buffer[:n], stderr)
		}
		if err != nil {
			return
		}
	}
}

// put queues bytes, joining small ones, and waits while too many are unread. After
// Close it drops them: the Machine sends until it learns of the close.
func (ch *Channel) put(data []byte, stderr bool) {
	for {
		ch.mu.Lock()
		full := ch.unread >= maxUnread
		ch.mu.Unlock()
		if !full {
			break
		}
		select {
		case <-ch.room:
			continue
		case <-ch.closed:
		case <-ch.c.done: // nothing more arrives: keep what did
		}
		break
	}
	ch.mu.Lock()
	defer ch.mu.Unlock()
	select {
	case <-ch.closed: // under the lock, so Close empties what came before it
		return
	default:
	}
	if n := len(ch.queue); n > 0 && ch.queue[n-1].IsError == stderr && len(ch.queue[n-1].Data)+len(data) <= maxOutput {
		ch.queue[n-1].Data = append(ch.queue[n-1].Data, data...)
	} else {
		ch.queue = append(ch.queue, &Output{Data: bytes.Clone(data), IsError: stderr})
	}
	ch.unread += len(data)
	signal(ch.ready)
}

func (ch *Channel) finish(end string, status int64) {
	ch.mu.Lock()
	defer ch.mu.Unlock()
	ch.last = &Output{Ended: true, End: end, Status: status}
	signal(ch.ready)
}

func signal(to chan struct{}) {
	select {
	case to <- struct{}{}:
	default:
	}
}

// Read waits for output and returns all that is queued, up to 64 KiB.
func (ch *Channel) Read() *Output {
	for {
		select {
		case <-ch.closed:
			return &Output{Ended: true, End: CodeClosed}
		default:
		}
		ch.mu.Lock()
		if len(ch.queue) > 0 {
			output := ch.queue[0]
			ch.queue = ch.queue[1:]
			ch.unread -= len(output.Data)
			signal(ch.room)
			ch.mu.Unlock()
			return output
		}
		last := ch.last
		ch.mu.Unlock()
		if last != nil {
			return last
		}
		select {
		case <-ch.ready:
		case <-ch.closed:
		}
	}
}

// Write sends bytes and returns when they fit in the Machine's window.
func (ch *Channel) Write(data []byte) (err error) {
	defer ch.c.guard(&err)
	data = bytes.Clone(data) // the send may outlive a cancelled call
	return ch.send(func(to ssh.Channel) error {
		_, err := to.Write(data)
		return err
	})
}

// Resize tells the terminal its new size.
func (ch *Channel) Resize(columns, rows int32) (err error) {
	defer ch.c.guard(&err)
	if !dimensions(columns, rows) {
		return failure(CodeInvalidArgument)
	}
	size := ssh.Marshal(struct{ Columns, Rows, Width, Height uint32 }{uint32(columns), uint32(rows), 0, 0})
	return ch.send(func(to ssh.Channel) error {
		_, err := to.SendRequest("window-change", false, size)
		return err
	})
}

func (ch *Channel) send(work func(ssh.Channel) error) error {
	ch.mu.Lock()
	to := ch.ssh
	ch.mu.Unlock()
	if to == nil {
		return failure(CodeWrongState)
	}
	_, err := wait(ch.c, ch.closed, func() (struct{}, error) {
		if work(to) != nil {
			return struct{}{}, ch.c.verdict(EndEOF)
		}
		return struct{}{}, nil
	})
	return err
}

// Close gives the channel up without waiting for the network. A command already
// sent may keep running on the Machine.
func (ch *Channel) Close() {
	ch.once.Do(func() {
		close(ch.closed)
		ch.mu.Lock()
		defer ch.mu.Unlock()
		ch.queue, ch.unread = nil, 0
		if to := ch.ssh; to != nil {
			ch.c.spawn(func() { to.Close() })
		}
	})
}

func dimensions(columns, rows int32) bool {
	return columns > 0 && rows > 0 && columns <= maxDimension && rows <= maxDimension
}
