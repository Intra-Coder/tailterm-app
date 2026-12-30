package transport

import (
	"crypto/ed25519"
	"crypto/rand"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// openSSH starts one unprivileged sshd for one connection: no system
// configuration, listener, PAM, real key or agent. OpenSSH has no none login
// without PAM or an empty password, so this test client logs in with a one-off
// key and hands the connection to the transport. The transport has no such path.
func openSSH(t testing.TB, forward uint16, options string) *Connection {
	t.Helper()
	if os.Geteuid() == 0 {
		t.Fatal("run unprivileged")
	}
	dir := t.TempDir()
	key := filepath.Join(dir, "host")
	check(t, exec.Command("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key).Run())
	public, err := os.ReadFile(key + ".pub")
	check(t, err)
	pin, _, _, _, err := ssh.ParseAuthorizedKey(public)
	check(t, err)
	_, secret, err := ed25519.GenerateKey(rand.Reader)
	check(t, err)
	login := signer(t, secret)
	check(t, os.WriteFile(dir+"/authorized", ssh.MarshalAuthorizedKey(login.PublicKey()), 0600))
	check(t, os.WriteFile(dir+"/config", fmt.Appendf(nil, `%s
HostKey "%s"
AuthorizedKeysFile "%s/authorized"
AuthenticationMethods publickey
PermitUserRC no
UsePAM no
StrictModes no
Subsystem sftp internal-sftp
`, options, key, dir), 0600))
	local, err := user.Current()
	check(t, err)
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	check(t, err)
	defer listener.Close()
	c := dial(t, listener.Addr().String(), forward)
	check(t, c.Connect())
	accepted, err := listener.AcceptTCP()
	check(t, err)
	defer accepted.Close()
	file, err := accepted.File()
	check(t, err)
	defer file.Close()
	cmd := exec.Command("/usr/sbin/sshd", "-i", "-e", "-f", dir+"/config")
	cmd.Stdin, cmd.Stdout = file, file
	check(t, cmd.Start())
	t.Cleanup(func() { c.Close(); cmd.Wait() })
	conn, channels, requests, err := ssh.NewClientConn(c.socket, "", &ssh.ClientConfig{
		User: local.Username, HostKeyCallback: ssh.FixedHostKey(pin), Auth: []ssh.AuthMethod{ssh.PublicKeys(login)},
	})
	check(t, err)
	c.attach(ssh.NewClient(conn, channels, requests))
	equal(t, next(t, c).Kind, EventLoggedIn)
	return c
}

func TestOpenSSH(t *testing.T) {
	c := openSSH(t, 0, "")
	files, err := c.OpenFiles()
	check(t, err)
	name, content := sample(t, 3000001)
	d, err := files.OpenDownload([]byte(name))
	check(t, err)
	got, err := download(d)
	check(t, err)
	equal(t, string(got) == string(content), true)

	ch, err := c.OpenTerminal(nil, 81, 25)
	check(t, err)
	check(t, ch.Resize(111, 42))
	time.Sleep(100 * time.Millisecond) // the shell reads the size when it runs stty
	check(t, ch.Write([]byte("stty size; exit 7\n")))
	stdout, _, last := collect(t, ch)
	equal(t, last.Status, 7)
	if want := "42 111"; !strings.Contains(stdout, want) {
		t.Fatalf("%q has no %q", stdout, want)
	}
	ch, err = c.OpenTerminal([]byte("test -t 0 && stty size; exit 3"), 90, 30)
	check(t, err)
	stdout, _, last = collect(t, ch)
	equal(t, stdout, "30 90\r\n")
	equal(t, last.Status, 3)
	ch, err = c.Run([]byte("kill -TERM $$"))
	check(t, err)
	_, _, last = collect(t, ch)
	equal(t, last.End, EndSignal)
}

func TestOpenSSHForwarding(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	check(t, err)
	defer listener.Close()
	port := uint16(listener.Addr().(*net.TCPAddr).Port)
	reached := make(chan struct{}, 10)
	go func() { // like a VNC server, it speaks first
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			reached <- struct{}{}
			go func() { conn.Write([]byte("RFB 003.008\n")); io.Copy(conn, conn); conn.Close() }()
		}
	}()
	closed, err := net.Listen("tcp4", "127.0.0.1:0")
	check(t, err)
	stopped := uint16(closed.Addr().(*net.TCPAddr).Port)
	closed.Close()

	c := openSSH(t, port, "AllowTcpForwarding local")
	ch, err := c.OpenLoopback()
	check(t, err)
	equal(t, string(soon(t, "Read", ch.Read).Data), "RFB 003.008\n")
	check(t, ch.Write([]byte("RFB 003.008\n")))
	equal(t, string(soon(t, "Read", ch.Read).Data), "RFB 003.008\n")
	equal(t, len(reached), 1)

	for _, test := range []struct {
		options string
		port    uint16
		want    string
	}{
		{"AllowTcpForwarding no", port, CodeForwardingDenied},
		{"DisableForwarding yes", port, CodeForwardingDenied},
		{"PermitOpen 127.0.0.1:1", port, CodeForwardingDenied},
		{"AllowTcpForwarding local", stopped, CodePortRefused},
	} {
		_, err := openSSH(t, test.port, test.options).OpenLoopback()
		fails(t, err, test.want)
	}
	equal(t, len(reached), 1)
}
