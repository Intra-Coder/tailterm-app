//go:build tailtermtest

package transport

import (
	"encoding/json"
	"fmt"
	"net"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// The server the app is tested against, through the way in that only a test build has.
func TestTestServer(t *testing.T) {
	binary := t.TempDir() + "/testserver"
	if out, err := exec.Command("go", "build", "-o", binary, "./testserver").CombinedOutput(); err != nil {
		t.Fatalf("%v\n%s", err, out)
	}
	server := exec.Command(binary)
	input, err := server.StdinPipe()
	check(t, err)
	output, err := server.StdoutPipe()
	check(t, err)
	check(t, server.Start())
	t.Cleanup(func() { server.Process.Kill(); server.Wait() })
	var ports map[string]int32
	check(t, json.NewDecoder(output).Decode(&ports))

	begin := func(t *testing.T, name string) (c *Connection, key string) {
		t.Helper()
		c, err := NewTestConnection(ports[name], 0)
		check(t, err)
		t.Cleanup(c.Close)
		check(t, c.Connect())
		check(t, c.Login("demo"))
		event := next(t, c)
		equal(t, event.Kind, EventHostKey)
		check(t, c.Answer(event.Question, true))
		return c, string(event.Data)
	}
	answered := func(name string) bool {
		conn, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", ports[name]))
		check(t, err)
		defer conn.Close()
		check(t, conn.SetReadDeadline(time.Now().Add(5*time.Second)))
		var reply [1]byte
		_, err = conn.Read(reply[:])
		check(t, err)
		return reply[0] == 1
	}
	signal := func(name string) { answered(name) }
	t.Run("open", func(t *testing.T) {
		c, _ := begin(t, "open")
		equal(t, next(t, c).Kind, EventLoggedIn)
		ch, err := c.OpenTerminal(nil, 80, 24)
		check(t, err)
		equal(t, string(soon(t, "Read", ch.Read).Data), "tailterm\r\n")
		check(t, ch.Write([]byte("eco")))
		equal(t, string(soon(t, "Read", ch.Read).Data), "eco")
		run, err := c.Run([]byte("true"))
		check(t, err)
		equal(t, soon(t, "Read", run.Read).End, CodeCommandRefused) // nothing runs here
		check(t, ch.Write([]byte{4}))                               // the shell ends and the connection does not
		equal(t, soon(t, "Read", ch.Read).End, EndExited)
		fails(t, ch.Write([]byte("tarde")), EndEOF)
		fails(t, ch.Resize(100, 30), EndEOF)
		check(t, c.Probe())
	})
	t.Run("shell", func(t *testing.T) {
		c, _ := begin(t, "shell")
		equal(t, next(t, c).Kind, EventLoggedIn)
		ch, err := c.OpenTerminal(nil, 80, 24)
		check(t, err)
		// It answers in pieces, so read until the text is there.
		says := func(wanted string) string {
			t.Helper()
			var all string
			for !strings.Contains(all, wanted) {
				output := soon(t, "Read", ch.Read)
				if output.Ended {
					t.Fatalf("ended with %q before %q in %q", output.End, wanted, all)
				}
				all += string(output.Data)
			}
			return all
		}
		says(":~$ ")
		check(t, ch.Resize(100, 40))
		// The server takes the size and the text on different goroutines.
		for size := ""; !strings.Contains(size, "xterm-256color truecolor 100x40"); {
			check(t, ch.Write([]byte("tamanho\r")))
			size = says(":~$ ")
		}
		check(t, ch.Write([]byte("aviso\r")))
		says("disco quase cheio")
		check(t, ch.Write([]byte("\x1b[200~um\rdois\x1b[201~")))
		says("[colado: 2 linhas]")
		check(t, ch.Write([]byte("sair 7\r")))
		stdout, stderr, last := collect(t, ch)
		equal(t, strings.HasSuffix(stdout, "última saída\r\n"), true)
		equal(t, stderr, "último erro\r\n")
		equal(t, last.Status, 7)
		dropped, err := c.OpenTerminal(nil, 80, 24)
		check(t, err)
		check(t, dropped.Write([]byte("cair\r")))
		_, _, last = collect(t, dropped)
		equal(t, last.End, CodeDropped)
	})
	t.Run("changing", func(t *testing.T) {
		_, first := begin(t, "changing")
		_, second := begin(t, "changing")
		_, third := begin(t, "changing")
		equal(t, first != second, true)
		equal(t, second == third, true)
	})
	t.Run("refused", func(t *testing.T) {
		c, _ := begin(t, "refused")
		equal(t, next(t, c).Code, CodeLoginRefused)
	})
	t.Run("policy", func(t *testing.T) {
		c, _ := begin(t, "policy")
		equal(t, strings.Contains(string(next(t, c).Data), "policy does not permit"), true)
		equal(t, next(t, c).Code, CodeLoginRefused)
	})
	for name, kind := range map[string]string{"grant": EventLoggedIn, "deny": EventEnded} {
		t.Run(name, func(t *testing.T) {
			c, _ := begin(t, "approval")
			equal(t, strings.Contains(string(next(t, c).Data), "https://login.tailscale.com/a/"), true)
			time.Sleep(50 * time.Millisecond) // the server waits after it wrote
			signal(name)
			event := next(t, c)
			if event.Kind == EventBanner {
				event = next(t, c)
			}
			equal(t, event.Kind, kind)
		})
	}
	t.Run("repeated list approval", func(t *testing.T) {
		search, _ := begin(t, "list-approval")
		equal(t, strings.Contains(string(next(t, search).Data), "/a/1234abcd"), true)
		equal(t, answered("list-grant"), true)
		equal(t, next(t, search).Kind, EventBanner)
		equal(t, next(t, search).Kind, EventLoggedIn)
		search.Close()
		session, _ := begin(t, "approval")
		equal(t, strings.Contains(string(next(t, session).Data), "/a/exemplo"), true)
		equal(t, answered("list-grant"), false)
		equal(t, answered("grant"), true)
		equal(t, next(t, session).Kind, EventBanner)
		equal(t, next(t, session).Kind, EventLoggedIn)
	})
	t.Run("independent approvals", func(t *testing.T) {
		for _, denied := range []string{"", "list-"} {
			session, _ := begin(t, "approval")
			search, _ := begin(t, "list-approval")
			equal(t, strings.Contains(string(next(t, session).Data), "/a/exemplo"), true)
			equal(t, strings.Contains(string(next(t, search).Data), "/a/1234abcd"), true)
			other, waiting, refused := "list-", search, session
			if denied == "list-" {
				other, waiting, refused = "", session, search
			}
			signal(denied + "deny")
			equal(t, next(t, refused).Kind, EventEnded)
			signal(other + "grant")
			event := next(t, waiting)
			if event.Kind == EventBanner {
				event = next(t, waiting)
			}
			equal(t, event.Kind, EventLoggedIn)
			waiting.Close()
		}
	})
	t.Run("down", func(t *testing.T) {
		c, err := NewTestConnection(ports["down"], 0)
		check(t, err)
		fails(t, c.Connect(), CodeUnreachable)
	})
	t.Run("address", func(t *testing.T) {
		for _, port := range []int32{-1, 0, 22, 1023, 65536} {
			_, err := NewTestConnection(port, 0)
			fails(t, err, CodeInvalidArgument)
		}
		_, err := NewConnection("127.0.0.1", 0) // the product's way in did not change
		check(t, err)
	})
	t.Run("status", func(t *testing.T) { testStatus(t, ports, begin, signal) })
	t.Run("only-loopback", func(t *testing.T) {
		addresses, err := net.InterfaceAddrs()
		check(t, err)
		for _, address := range addresses {
			ip := address.(*net.IPNet).IP
			if ip.IsLoopback() || ip.IsLinkLocalUnicast() {
				continue
			}
			for name, port := range ports {
				conn, err := net.DialTimeout("tcp", net.JoinHostPort(ip.String(), fmt.Sprint(port)), time.Second)
				if err == nil {
					conn.Close()
					t.Fatal("reachable from outside:", name)
				}
			}
		}
	})
	// Whoever started it may be killed. Its end of the pipe closes all the same.
	input.Close()
	check(t, soon(t, "end of the server", server.Wait))
}
