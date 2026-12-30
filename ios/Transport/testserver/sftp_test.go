package main

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"testing"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
)

func testFiles(t *testing.T) *sftp.Client {
	t.Helper()
	return filesOn(t, false)
}

func filesOn(t *testing.T, shell bool) *sftp.Client {
	t.Helper()
	key := newKey()
	port := listen(&behaviour{shell: shell, keys: []ssh.Signer{key}, login: func(func(string), <-chan struct{}) error { return nil }})
	c, err := ssh.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port), &ssh.ClientConfig{
		User: "demo", HostKeyCallback: ssh.FixedHostKey(key.PublicKey()), Timeout: 3 * time.Second,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	client, err := sftp.NewClient(c)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	return client
}

func TestReadOnlyTree(t *testing.T) {
	c := testFiles(t)
	home, err := c.RealPath(".")
	if err != nil || home != "/demo" {
		t.Fatal("missing home")
	}
	if rows, err := c.ReadDir(home); err != nil || len(rows) < 6 {
		t.Fatal("missing rows")
	}
	if rows, err := c.ReadDir("/demo/Documentos"); err != nil || len(rows) < 30 {
		t.Fatal("missing long listing")
	}
	if _, err := c.ReadDir("/demo/Reservada"); !errors.Is(err, fs.ErrPermission) {
		t.Fatal("expected permission error")
	}
	if link, err := c.ReadLink("/demo/Links/Atalho"); err != nil || link != "../Documentos" {
		t.Fatal("wrong link")
	}
	name := "/demo/Documentos/Projetos/Notas.txt"
	if _, err := c.Create(name); !errors.Is(err, fs.ErrPermission) {
		t.Fatal("write allowed")
	}
	if err := c.Remove(name); !errors.Is(err, fs.ErrPermission) {
		t.Fatal("remove allowed")
	}
	f, err := c.Open(name)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if data, err := io.ReadAll(f); err != nil || string(data) != "Notas de exemplo.\n" {
		t.Fatal("incomplete read")
	}
	if _, err := c.Open("/fora/ausente"); !errors.Is(err, fs.ErrNotExist) {
		t.Fatal("outside tree")
	}
}

func TestFilesOnShellMachine(t *testing.T) {
	client := filesOn(t, true)
	if home, err := client.RealPath("."); err != nil || home != "/demo" {
		t.Fatalf("home = %q, error = %v", home, err)
	}
}

func TestInterruptedDirectory(t *testing.T) {
	interrupted.Store(false)
	if _, err := testFiles(t).ReadDir("/demo/Interrompida"); err == nil {
		t.Fatal("published partial listing")
	}
	rows, err := testFiles(t).ReadDir("/demo/Interrompida")
	if err != nil || len(rows) != 1 || rows[0].Name() != "Completo.txt" {
		t.Fatal("retry failed")
	}
}

func TestTwoLinkReadsWakeOnSubsystemEnd(t *testing.T) {
	c := testFiles(t)
	result := make(chan error, 2)
	for _, name := range []string{"a", "b"} {
		go func() { _, err := c.ReadLink("/interromper/" + name); result <- err }()
	}
	for range 2 {
		select {
		case err := <-result:
			if !errors.Is(err, sftp.ErrSSHFxConnectionLost) {
				t.Fatal("expected subsystem end")
			}
		case <-time.After(4 * time.Second):
			t.Fatal("stuck link read")
		}
	}
}
