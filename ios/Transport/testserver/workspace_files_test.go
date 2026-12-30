package main

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
)

func newWorkspaceClient(t *testing.T) (*ssh.Client, *sftp.Client) {
	t.Helper()
	key := newKey()
	port := listen(&behaviour{keys: []ssh.Signer{key}, login: func(func(string), <-chan struct{}) error { return nil }})
	sshClient, err := ssh.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port), &ssh.ClientConfig{
		User: "demo", HostKeyCallback: ssh.FixedHostKey(key.PublicKey()), Timeout: 3 * time.Second,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sshClient.Close() })
	files, err := sftp.NewClient(sshClient)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = files.Close() })
	return sshClient, files
}

func readExample(t *testing.T, files *sftp.Client, filename string) string {
	t.Helper()
	f, err := files.Open(filename)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	data, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func tryExampleSave(t *testing.T, client *ssh.Client, files *sftp.Client, destination, original, replacement string) error {
	t.Helper()
	tmp := path.Join(path.Dir(destination), stagingPrefix+"ensaio")
	staging, err := files.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.WriteString(staging, replacement); err != nil {
		t.Fatal(err)
	}
	if err := staging.Chmod(0644); err != nil {
		t.Fatal(err)
	}
	if err := staging.Close(); err != nil {
		t.Fatal(err)
	}
	defer files.Remove(tmp)

	args := []string{tmp, destination, path.Join(path.Dir(destination), stagingPrefix+"lock"), "1000", "420",
		strconv.Itoa(len(original)), strconv.FormatInt(item{}.ModTime().Unix(), 10), fmt.Sprintf("%x", sha256.Sum256([]byte(original)))}
	session, err := client.NewSession()
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()
	return session.Run("set -- '" + strings.Join(args, "' '") + "'\n")
}

func TestWorkspaceFixtureOpensAndPublishesAWholeFile(t *testing.T) {
	sshClient, files := newWorkspaceClient(t)
	if got := readExample(t, files, examples+"/Guia.md"); !strings.Contains(got, "](Paisagem.png)") {
		t.Fatal("markdown with image missing")
	}
	if got := readExample(t, files, examples+"/Guia.pdf"); !strings.HasPrefix(got, "%PDF-") {
		t.Fatal("PDF missing")
	}
	if got := readExample(t, files, examples+"/Paisagem.png"); !strings.HasPrefix(got, "\x89PNG") {
		t.Fatal("PNG missing")
	}
	filename := examples + "/Notas.txt"
	before := readExample(t, files, filename)
	if err := tryExampleSave(t, sshClient, files, filename, before, "Texto publicado.\n"); err != nil {
		t.Fatal(err)
	}
	if got := readExample(t, files, filename); got != "Texto publicado.\n" {
		t.Fatal("replacement was lost")
	}
}

func TestWorkspaceFixtureRefusesConflictAndLock(t *testing.T) {
	sshClient, files := newWorkspaceClient(t)
	for _, trial := range []struct {
		file string
		code int
		kept string
	}{
		{"/Conflito.txt", 40, "Outro texto na Máquina.\n"},
		{"/Ocupada/Notas.txt", 43, "Texto com trava.\n"},
	} {
		filename := examples + trial.file
		before := readExample(t, files, filename)
		err := tryExampleSave(t, sshClient, files, filename, before, "Não deve gravar.\n")
		var refusal *ssh.ExitError
		if !errors.As(err, &refusal) || refusal.ExitStatus() != trial.code {
			t.Fatalf("expected refusal %d, got %v", trial.code, err)
		}
		if readExample(t, files, filename) != trial.kept {
			t.Fatal("refusal changed the file")
		}
	}
}

func TestWorkspaceFixtureDropsBeforePublicationAnswer(t *testing.T) {
	client, files := newWorkspaceClient(t)
	filename := examples + "/Interromper.txt"
	before := readExample(t, files, filename)
	if err := tryExampleSave(t, client, files, filename, before, "Texto guardado.\n"); err == nil {
		t.Fatal("publication unexpectedly answered")
	}
	_, next := newWorkspaceClient(t)
	if readExample(t, next, filename) != "Texto guardado.\n" {
		t.Fatal("publication did not run")
	}
}

func TestWorkspaceFixtureDropsDuringDownload(t *testing.T) {
	_, files := newWorkspaceClient(t)
	picture, err := files.Open(examples + "/Queda.png")
	if err != nil {
		t.Fatal(err)
	}
	defer picture.Close()
	part := make([]byte, 4096)
	if _, err := picture.ReadAt(part, 0); err != nil {
		t.Fatal("first block did not arrive")
	}
	if _, err := picture.ReadAt(part, int64(len(part))); err == nil {
		t.Fatal("second block did not drop")
	}
	_, next := newWorkspaceClient(t)
	if !strings.HasPrefix(readExample(t, next, examples+"/Queda.png"), "\x89PNG") {
		t.Fatal("could not reread after reconnect")
	}
}

func TestWorkspaceFixtureDropsDuringStaging(t *testing.T) {
	_, files := newWorkspaceClient(t)
	destination := examples + "/Envio/Notas.txt"
	before := readExample(t, files, destination)
	tmp := path.Join(path.Dir(destination), stagingPrefix+"ensaio")
	staging, err := files.OpenFile(tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY)
	if err != nil {
		t.Fatal(err)
	}
	defer staging.Close()
	if _, err := staging.WriteAt([]byte("Primeiro bloco."), 0); err != nil {
		t.Fatal(err)
	}
	if _, err := staging.WriteAt([]byte("Segundo bloco."), 32768); err == nil {
		t.Fatal("second block did not drop")
	}
	_, next := newWorkspaceClient(t)
	if readExample(t, next, destination) != before {
		t.Fatal("interrupted staging changed the original file")
	}
}
