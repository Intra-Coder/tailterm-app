//go:build tailtermtest

package transport

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

const statusQuery = "tailscale status --json"

// The query of Machines, on the ports of the server that TestTestServer starts.
func testStatus(t *testing.T, ports map[string]int32,
	begin func(*testing.T, string) (*Connection, string), signal func(string)) {
	address := func(name string) string { return fmt.Sprintf("127.0.0.1:%d", ports[name]) }
	// sessions returns when the server has that many open.
	sessions := func(t *testing.T, wanted byte) {
		t.Helper()
		conn, err := net.Dial("tcp4", address("sessions"))
		check(t, err)
		defer conn.Close()
		check(t, conn.SetDeadline(time.Now().Add(10*time.Second)))
		_, err = conn.Write([]byte{wanted})
		check(t, err)
		_, err = io.ReadFull(conn, make([]byte, 1))
		check(t, err)
	}
	loggedIn := func(t *testing.T, name string) (*Connection, string) {
		t.Helper()
		c, key := begin(t, name)
		equal(t, next(t, c).Kind, EventLoggedIn)
		return c, key
	}
	ask := func(t *testing.T, c *Connection, command string) (string, *Output) {
		t.Helper()
		ch, err := c.Run([]byte(command))
		check(t, err)
		defer ch.Close()
		stdout, stderr, last := collect(t, ch)
		equal(t, stderr, "")
		return stdout, last
	}
	// sample is the file that the reader of the app is also tested with.
	sample := func(t *testing.T, home, pine string) string {
		t.Helper()
		text, err := os.ReadFile("testserver/status.json")
		check(t, err)
		return strings.NewReplacer("@HOME@", home, "@OTHER@", pine).Replace(string(text))
	}
	line := func(t *testing.T, blob string) string {
		t.Helper()
		key, err := ssh.ParsePublicKey([]byte(blob))
		check(t, err)
		return strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key)))
	}
	whole := func(t *testing.T, c *Connection, key string) string {
		t.Helper()
		stdout, last := ask(t, c, statusQuery)
		equal(t, last.End, EndExited)
		equal(t, last.Status, 0)
		equal(t, stdout, sample(t, line(t, key), line(t, key)))
		return stdout
	}
	// raw is the SSH library alone: it keeps what arrived before a connection fell.
	raw := func(t *testing.T, name string) (*ssh.Client, *ssh.Session, io.Reader, *string) {
		t.Helper()
		key := new(string)
		client, err := ssh.Dial("tcp4", address(name), &ssh.ClientConfig{User: "demo", Timeout: 10 * time.Second,
			HostKeyCallback: func(_ string, _ net.Addr, k ssh.PublicKey) error {
				*key = string(k.Marshal())
				return nil
			}})
		check(t, err)
		t.Cleanup(func() { client.Close() })
		session, err := client.NewSession()
		check(t, err)
		stdout, err := session.StdoutPipe()
		check(t, err)
		return client, session, stdout, key
	}
	all := func(t *testing.T, from io.Reader) string {
		t.Helper()
		read := soon(t, "read to the end", func() (result struct {
			data []byte
			err  error
		}) {
			result.data, result.err = io.ReadAll(from)
			return
		})
		check(t, read.err)
		return string(read.data)
	}

	t.Run("answer", func(t *testing.T) {
		c, key := loggedIn(t, "open")
		whole(t, c, key)
		sessions(t, 0)
	})
	t.Run("key-of-the-connection", func(t *testing.T) {
		// The fixture started "changing" for another test, so both of these present the second key.
		_, home := loggedIn(t, "open")
		c, key := loggedIn(t, "changing")
		equal(t, key != home, true)
		whole(t, c, key)
		sessions(t, 0)
	})
	t.Run("other-command", func(t *testing.T) {
		c, _ := loggedIn(t, "open")
		for _, command := range []string{"true", "tailscale status", statusQuery + " ", statusQuery + "; true",
			" " + statusQuery} {
			stdout, last := ask(t, c, command)
			equal(t, last.End, CodeCommandRefused)
			equal(t, stdout, "")
		}
		sessions(t, 0)
	})
	t.Run("with-terminal", func(t *testing.T) {
		c, _ := loggedIn(t, "open")
		_, err := c.OpenTerminal([]byte(statusQuery), 80, 24)
		fails(t, err, CodeChannelRefused)
		sessions(t, 0)
	})
	t.Run("mismatch", func(t *testing.T) {
		c, key := loggedIn(t, "status-mismatch")
		stdout, last := ask(t, c, statusQuery)
		equal(t, last.End, EndExited)
		var status struct {
			Peer map[string]struct {
				DNSName     string
				SSHHostKeys []string `json:"sshHostKeys"`
			}
		}
		check(t, json.Unmarshal([]byte(stdout), &status))
		_, presented := loggedIn(t, "open") // the Machine that pine stands for
		equal(t, presented, key)
		listed := status.Peer["peer-1"]
		equal(t, listed.DNSName, "pine.example.ts.net.")
		equal(t, listed.SSHHostKeys[0] != line(t, presented), true)
		_, _, _, _, err := ssh.ParseAuthorizedKey([]byte(listed.SSHHostKeys[0]))
		check(t, err)
		equal(t, stdout, sample(t, line(t, key), listed.SSHHostKeys[0]))
		sessions(t, 0)
	})
	for name, grant := range map[string]bool{"approval-granted": true, "approval-denied": false} {
		t.Run(name, func(t *testing.T) {
			c, key := begin(t, "approval")
			equal(t, next(t, c).Kind, EventBanner)
			sessions(t, 0) // nothing is asked before the answer
			if !grant {
				signal("deny")
				equal(t, next(t, c).Kind, EventEnded)
				_, err := c.Run([]byte(statusQuery))
				equal(t, err != nil, true)
			} else {
				signal("grant")
				event := next(t, c)
				if event.Kind == EventBanner {
					event = next(t, c)
				}
				equal(t, event.Kind, EventLoggedIn)
				whole(t, c, key)
			}
			sessions(t, 0)
		})
	}
	for name, sent := range map[string]func(string) string{
		"status-drop-before": func(string) string { return "" },
		"status-drop-during": func(s string) string { return s[:len(s)/2] },
	} {
		t.Run(name, func(t *testing.T) {
			client, session, stdout, key := raw(t, name)
			check(t, session.Start(statusQuery))
			got := all(t, stdout)
			equal(t, got, sent(sample(t, line(t, *key), line(t, *key))))
			equal(t, soon(t, "exit", session.Wait) != nil, true)
			soon(t, "end of the connection", client.Wait)
			sessions(t, 0)
			c, _ := loggedIn(t, name)
			_, last := ask(t, c, statusQuery)
			equal(t, last.End, CodeDropped)
			sessions(t, 0)
		})
	}
	t.Run("status-drop-after", func(t *testing.T) {
		client, session, stdout, key := raw(t, "status-drop-after")
		check(t, session.Start(statusQuery))
		equal(t, all(t, stdout), sample(t, line(t, *key), line(t, *key)))
		check(t, soon(t, "exit", session.Wait))
		soon(t, "end of the connection", client.Wait)
		sessions(t, 0)
	})
	t.Run("status-exit", func(t *testing.T) {
		c, key := loggedIn(t, "status-exit")
		stdout, last := ask(t, c, statusQuery)
		equal(t, last.End, EndExited)
		equal(t, last.Status, 1)
		equal(t, stdout, sample(t, line(t, key), line(t, key)))
		sessions(t, 0)
	})
	t.Run("status-cut", func(t *testing.T) {
		c, key := loggedIn(t, "status-cut")
		stdout, last := ask(t, c, statusQuery)
		equal(t, last.End, EndExited)
		equal(t, last.Status, 0)
		full := sample(t, line(t, key), line(t, key))
		equal(t, stdout, full[:len(full)/2])
		equal(t, json.Valid([]byte(stdout)), false)
		sessions(t, 0)
	})
	t.Run("status-silent", func(t *testing.T) {
		_, session, stdout, _ := raw(t, "status-silent")
		check(t, session.Start(statusQuery))
		// The server takes this after it did all it does for the query.
		accepted, err := session.SendRequest("depois", true, nil)
		check(t, err)
		equal(t, accepted, false)
		sessions(t, 1)
		session.Close()
		equal(t, all(t, stdout), "")
		sessions(t, 0)
		// A connection that leaves takes its session with it.
		c, _ := loggedIn(t, "status-silent")
		ch, err := c.Run([]byte(statusQuery))
		check(t, err)
		sessions(t, 1)
		c.Close()
		equal(t, soon(t, "Read", ch.Read).End, CodeClosed)
		sessions(t, 0)
	})
}
