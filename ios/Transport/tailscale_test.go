package transport

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"fmt"
	"io"
	"os"
	"os/exec"
	"slices"
	"strings"
	"testing"
	"time"
)

// The tests here run against the repository's fake of Tailscale SSH, the same
// server the Android tests use, built by fixture/ from its unchanged sources.

type launcher struct {
	in  io.WriteCloser
	out *bufio.Scanner
}

func (l launcher) ask(t testing.TB, command string) string {
	t.Helper()
	_, err := fmt.Fprintln(l.in, command)
	check(t, err)
	if !soon(t, "launcher: "+command, l.out.Scan) {
		t.Fatalf("launcher stopped on %s: %v", command, l.out.Err())
	}
	return l.out.Text()
}

// machine is one fake server: address and its first and alternate key blobs.
type machine struct {
	address     string
	first, next []byte
	ask         func(string) string
}

// trusting answers every question from the pins and returns the other events.
func trusting(t testing.TB, c *Connection, pins ...[]byte) (seen []string) {
	t.Helper()
	for {
		event := next(t, c)
		switch event.Kind {
		case EventHostKey:
			trusted := slices.ContainsFunc(pins, func(pin []byte) bool { return bytes.Equal(pin, event.Data) })
			seen = append(seen, fmt.Sprintf("key rekey=%t trusted=%t", event.Rekey, trusted))
			c.Answer(event.Question, trusted)
		case EventBanner:
			return append(seen, strings.TrimSpace(string(event.Data)))
		case EventLoggedIn:
			return append(seen, event.Kind)
		case EventEnded:
			return append(seen, event.Code)
		}
	}
}

func TestTailscaleFake(t *testing.T) {
	program := "fixture/build/install/fixture/bin/fixture"
	if _, err := os.Stat(program); err != nil {
		t.Fatal("build the fixture first: ../../gradlew -p fixture installDist")
	}
	cmd := exec.Command(program, t.TempDir())
	in, err := cmd.StdinPipe()
	check(t, err)
	out, err := cmd.StdoutPipe()
	check(t, err)
	cmd.Stderr = os.Stderr
	check(t, cmd.Start())
	defer func() { in.Close(); check(t, cmd.Wait()) }()
	l := launcher{in, bufio.NewScanner(out)}

	run := func(name, user string, logins int, test func(*testing.T, machine)) {
		t.Run(name, func(t *testing.T) {
			m := machine{ask: func(s string) string { return l.ask(t, s) }}
			parts := strings.Fields(m.ask("new"))
			defer m.ask("end")
			m.address = "127.0.0.1:" + parts[0]
			for i, to := range []*[]byte{&m.first, &m.next} {
				blob, err := base64.StdEncoding.DecodeString(parts[2+2*i])
				check(t, err)
				*to = blob
			}
			// Only none, once per login, whatever happened.
			defer func() {
				equal(t, m.ask("auth"), strings.TrimSuffix(strings.Repeat(user+"/none,", logins), ","))
			}()
			test(t, m)
		})
	}
	login := func(t *testing.T, m machine, user string) *Connection {
		c := dial(t, m.address, 0)
		check(t, c.Connect())
		check(t, c.Login(user))
		return c
	}
	sequence := func(t *testing.T, got []string, want ...string) {
		t.Helper()
		equal(t, strings.Join(got, "; "), strings.Join(want, "; "))
	}

	run("untrusted", "alex", 0, func(t *testing.T, m machine) {
		sequence(t, trusting(t, login(t, m, "alex"), m.next), "key rekey=false trusted=false", CodeHostKeyRefused)
	})
	run("no-fallback", "refused", 1, func(t *testing.T, m machine) {
		sequence(t, trusting(t, login(t, m, "refused"), m.first), "key rekey=false trusted=true", CodeLoginRefused)
	})
	// Another key in a re-exchange is asked about, and ends the connection even if
	// the caller trusts it.
	for name, want := range map[string]string{"rekey-unknown": CodeHostKeyRefused, "rekey-also-trusted": CodeHostKeyChanged} {
		run(name, "alex", 1, func(t *testing.T, m machine) {
			c := login(t, m, "alex")
			sequence(t, trusting(t, c, m.first), "key rekey=false trusted=true", EventLoggedIn)
			ch, err := c.OpenTerminal(nil, 80, 24)
			check(t, err)
			m.ask("rotate")
			pins := [][]byte{m.first}
			if want == CodeHostKeyChanged {
				pins = append(pins, m.next)
			}
			sequence(t, trusting(t, c, pins...), fmt.Sprintf("key rekey=true trusted=%t", want == CodeHostKeyChanged), want)
			_, _, last := collect(t, ch)
			equal(t, last.End, want)
		})
	}
	run("rekey-unanswered", "alex", 1, func(t *testing.T, m machine) {
		limits := productLimits
		limits.reanswer = 200 * time.Millisecond
		c := dialWith(t, m.address, 0, limits)
		check(t, c.Connect())
		check(t, c.Login("alex"))
		trusting(t, c, m.first)
		m.ask("rotate")
		equal(t, next(t, c).Rekey, true)
		equal(t, next(t, c).Code, CodeHostKeyUnanswered)
	})
	run("rekey-same-key", "alex", 1, func(t *testing.T, m machine) {
		c := login(t, m, "alex")
		trusting(t, c, m.first)
		m.ask("rekey")
		for range 3 {
			check(t, c.Probe())
		}
	})
	for action, want := range map[string]string{
		"grant": EventLoggedIn, "deny": CodeDropped, "refuse": CodeLoginRefused, "drop": CodeDropped,
		"close": CodeClosed, "deadline": CodeLoginTimeout,
	} {
		run("held-"+action, "held", 1, func(t *testing.T, m machine) {
			limits := productLimits
			if action == "deadline" {
				limits.login = 500 * time.Millisecond
			}
			c := dialWith(t, m.address, 0, limits)
			check(t, c.Connect())
			check(t, c.Login("held"))
			sequence(t, trusting(t, c, m.first), "key rekey=false trusted=true", "Visit <https://login.tailscale.com/a/first> to approve.")
			switch action {
			case "grant":
				m.ask("second")
				sequence(t, trusting(t, c), "Visit https://login.tailscale.com/a/second")
				m.ask("grant")
			case "close":
				c.Close()
			case "deadline":
			default:
				m.ask(action)
			}
			// Tailscale denies with a banner and closes, without an authentication
			// reply. The banner arrives before the end: it is all that tells a denial
			// from a drop.
			var last string
			event := next(t, c)
			for event.Kind == EventBanner {
				last = string(event.Data)
				event = next(t, c)
			}
			equal(t, last, map[string]string{
				"deny":   "tailscale: access denied",
				"refuse": "Access denied. Ask again at https://login.tailscale.com/a/second",
			}[action])
			if event.Kind == EventEnded {
				equal(t, event.Code, want)
				m.ask("gone")
			} else {
				equal(t, event.Kind, want)
			}
		})
	}
	run("terminal", "alex", 1, func(t *testing.T, m machine) {
		c := login(t, m, "alex")
		trusting(t, c, m.first)
		_, err := c.OpenTerminal(nil, 0, 24)
		fails(t, err, CodeInvalidArgument)
		ch, err := c.OpenTerminal(nil, 80, 24)
		check(t, err)
		equal(t, m.ask("pty"), "xterm-256color truecolor PtySize(columns=80, rows=24)")
		check(t, ch.Resize(111, 42))
		m.ask("resize")
		m.ask("exit")
		stdout, stderr, last := collect(t, ch)
		equal(t, stdout+"/"+stderr, "last/final error")
		equal(t, last.End, EndExited)
		equal(t, last.Status, 0)
		check(t, c.Probe())
	})
	run("terminal-drop", "alex", 1, func(t *testing.T, m machine) {
		c := login(t, m, "alex")
		trusting(t, c, m.first)
		ch, err := c.OpenTerminal(nil, 80, 24)
		check(t, err)
		m.ask("pty")
		m.ask("break")
		_, _, last := collect(t, ch)
		equal(t, last.End, CodeDropped)
		equal(t, next(t, c).Code, CodeDropped)
	})
	run("files-and-command", "alex", 1, func(t *testing.T, m machine) {
		c := login(t, m, "alex")
		trusting(t, c, m.first)
		files, err := c.OpenFiles()
		check(t, err)
		ch, err := c.Run([]byte("probe"))
		check(t, err)
		stdout, _, last := collect(t, ch)
		equal(t, stdout, "ok")
		equal(t, last.Status, 0)
		equal(t, m.ask("channels"), "true") // both on one connection
		ch, err = c.Run([]byte("anything else"))
		check(t, err)
		_, _, last = collect(t, ch)
		equal(t, last.End, CodeCommandRefused)
		d, err := files.OpenDownload([]byte("/sample")) // at most 1024 bytes per answer
		check(t, err)
		got, err := download(d)
		check(t, err)
		equal(t, len(got), 65536)
		for i, b := range got {
			if b != byte(i) {
				t.Fatal("corrupted at", i)
			}
		}
	})
	run("repeat", "alex", 100, func(t *testing.T, m machine) {
		goroutines, descriptors := resources(t)
		for range 100 {
			c := newConnection(dial(t, m.address, 0).address, 0, productLimits)
			accept(t, c, "alex")
			files, err := c.OpenFiles()
			check(t, err)
			_, err = files.Stat([]byte("/sample"))
			check(t, err)
			soon(t, "Close", func() bool { c.Close(); return true })
		}
		returns(t, goroutines, descriptors)
	})
}
