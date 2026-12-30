package transport

import (
	"crypto/rand"
	"crypto/sha256"
	_ "embed"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

// These tests prove that the transport's primitives carry the save of ADR 0002
// from end to end. The script, the comparison of versions and the meaning of
// its exit statuses belong to the save package: here they are only a caller.

// Literal SAVE_SCRIPT from SftpRemoteFiles.kt, with Kotlin interpolation resolved.
//
//go:embed testdata/save.sh
var saveScript string

type saver struct {
	c      *Connection
	files  *Files
	script string
}

type version struct {
	size, modified int64
	hash           string
}

func newSaver(t testing.TB, p *peer) *saver {
	t.Helper()
	c, files := openFiles(t, p)
	return &saver{c, files, saveScript}
}

// save returns the outcome as text: "saved", an exit status, or a code.
func (s *saver) save(name, text string, base *version) (outcome string, saved version) {
	destination, err := s.files.Resolve([]byte(name))
	if err != nil {
		return err.Error(), saved
	}
	original, err := s.files.Stat(destination)
	if err != nil {
		return err.Error(), saved
	}
	if !original.HasOwner || !original.HasMode {
		return CodePermission, saved
	}
	if err := s.files.CheckWritable(destination); err != nil {
		return err.Error(), saved
	}
	folder := path.Dir(string(destination))
	temporary := []byte(folder + "/.tailterm-save-" + rand.Text())
	staging, err := s.files.CreateStaging(temporary)
	if err != nil {
		return err.Error(), saved
	}
	finished, err := staging.Finish([]byte(text), original.Group, original.Mode)
	if err != nil {
		s.files.Remove(temporary)
		return err.Error(), saved
	}
	saved = version{finished.Size, finished.Modified, fmt.Sprintf("%x", sha256.Sum256([]byte(text)))}
	arguments := []string{s.script, "tailterm-save", string(temporary), string(destination), folder + "/.tailterm-save-lock",
		fmt.Sprint(original.Group), fmt.Sprint(original.Mode), "", "", ""}
	if base != nil {
		arguments[7], arguments[8], arguments[9] = fmt.Sprint(base.size), fmt.Sprint(base.modified), base.hash
	}
	for i, argument := range arguments {
		arguments[i] = "'" + strings.ReplaceAll(argument, "'", `'\''`) + "'"
	}
	command, err := s.c.Run([]byte("sh -c " + strings.Join(arguments, " ") + " 2>&1"))
	if err != nil {
		return err.Error(), saved
	}
	defer command.Close()
	for {
		switch output := command.Read(); {
		case !output.Ended:
			continue
		case output.End == EndExited && output.Status == 0:
			return "saved", saved
		default:
			if output.End == EndExited || output.End == CodeCommandRefused || output.End == CodeChannelRefused {
				s.files.Remove(temporary)
			}
			return fmt.Sprintf("%s %d", output.End, output.Status), saved
		}
	}
}

func original(t testing.TB) string {
	t.Helper()
	name := filepath.Join(t.TempDir(), "-a '\n$HOME `false`.txt")
	check(t, os.WriteFile(name, []byte("old"), 0640))
	check(t, os.Chmod(name, 0640))
	return name
}

func content(t testing.TB, name string) string {
	t.Helper()
	b, err := os.ReadFile(name)
	check(t, err)
	return string(b)
}

func versionAt(t testing.TB, name string) *version {
	t.Helper()
	info, err := os.Stat(name)
	check(t, err)
	return &version{info.Size(), info.ModTime().Unix(), fmt.Sprintf("%x", sha256.Sum256([]byte(content(t, name))))}
}

func anotherGroup(t testing.TB, name string) int {
	t.Helper()
	groups, err := os.Getgroups()
	check(t, err)
	for _, group := range groups {
		if group != os.Getgid() && os.Chown(name, -1, group) == nil {
			return group
		}
	}
	t.Fatal("this user needs a supplementary group")
	return 0
}

// The order on the wire: nothing is written before the group is right, and the
// whole preparation uses the handle of the exclusive creation.
func TestStagingPackets(t *testing.T) {
	p := &peer{tap: &tap{}}
	s := newSaver(t, p)
	name := original(t)
	group := anotherGroup(t, name)
	text := strings.Repeat("x", 2*blockSize+1)
	outcome, saved := s.save(name, text, versionAt(t, name))
	equal(t, outcome, "saved")
	equal(t, saved, *versionAt(t, name))
	equal(t, content(t, name), text)
	info, err := os.Stat(name)
	check(t, err)
	equal(t, info.Mode().Perm(), os.FileMode(0640))
	var order, sizes []string
	var handle string
	for _, b := range p.tap.packets(0) {
		if !slices.Contains([]byte{3, 4, 6, 8, 10}, b[0]) {
			continue
		}
		end := 9 + int(be.Uint32(b[5:]))
		operand, rest := string(b[9:end]), b[end:]
		if b[0] != 3 && b[0] != 4 {
			if handle == "" {
				handle = operand
			}
			equal(t, operand, handle)
		}
		switch b[0] {
		case 3:
			flags := be.Uint32(rest)
			if operand == name {
				equal(t, flags, 2)
				order = append(order, "check")
				continue
			}
			equal(t, flags, 2|8|32)          // write, create, exclusive
			equal(t, be.Uint32(rest[4:]), 4) // only permissions
			equal(t, be.Uint32(rest[8:]), 0600)
			order = append(order, "create")
		case 4:
			order = append(order, "close")
		case 6:
			if order[len(order)-1] != "write" {
				order = append(order, "write")
			}
			sizes = append(sizes, fmt.Sprint(len(rest)-12))
		case 8:
			order = append(order, "fstat")
		case 10:
			if be.Uint32(rest) == 2 {
				equal(t, int(be.Uint32(rest[8:])), group)
				order = append(order, "group")
			} else {
				equal(t, be.Uint32(rest[4:])&07777, 0640)
				order = append(order, "mode")
			}
		}
	}
	equal(t, strings.Join(order, " "), "check close create fstat group fstat write mode fstat close")
	slices.Sort(sizes) // the window sends them in any order
	equal(t, strings.Join(sizes, " "), "1 32768 32768")
}

// A preparation that cannot be trusted never reaches the command.
func TestStagingFaults(t *testing.T) {
	for fault, want := range map[string]string{
		"omit-group": CodePermission, "omit-mode": CodePermission, "stale": CodePermission, "close": CodeFileFailed,
	} {
		t.Run(fault, func(t *testing.T) {
			p := &peer{tap: &tap{fault: fault}}
			_, files := openFiles(t, p)
			name := original(t)
			group := int64(os.Getgid())
			switch fault {
			case "stale":
				group = int64(anotherGroup(t, name))
			case "omit-group": // an absent group must not pass for group 0
				group = 0
			}
			s, err := files.CreateStaging([]byte(name + ".new"))
			check(t, err)
			_, err = s.Finish(make([]byte, 65536), group, 0640)
			fails(t, err, want)
			_, err = s.Finish(nil, group, 0640)
			fails(t, err, CodeWrongState)
			if writes := len(p.tap.packets(6)); (fault == "close") != (writes > 0) {
				t.Fatal("writes", writes)
			}
			_, err = files.CreateStaging([]byte(name + ".new"))
			fails(t, err, CodeFileFailed) // exclusive
			check(t, files.Remove([]byte(name+".new")))
		})
	}
	t.Run("zero", func(t *testing.T) { // group 0 is a group
		_, files := openFiles(t, &peer{tap: &tap{fault: "zero"}})
		a, err := files.Stat([]byte(original(t)))
		check(t, err)
		equal(t, a.HasOwner, true)
		equal(t, a.Group, 0)
	})
}

func TestResolve(t *testing.T) {
	_, files := openFiles(t, &peer{})
	name := original(t)
	dir := filepath.Dir(name)
	check(t, os.Mkdir(dir+"/sub", 0700))
	link := func(target, name string) { check(t, os.Symlink(target, dir+"/"+name)) }
	link("../"+filepath.Base(name), "sub/leaf")
	link(dir+"/sub", "folder")
	link("folder/leaf", "alias")
	link("cycle", "cycle")
	link("alias/", "trailing")
	link(name, "chain0")
	for i := range 40 {
		link(fmt.Sprint("chain", i), fmt.Sprint("chain", i+1))
	}
	for _, good := range []string{"alias", "folder/leaf", "folder/../sub/leaf", "chain39", "./" + filepath.Base(name)} {
		got, err := files.Resolve([]byte(dir + "/" + good))
		check(t, err)
		equal(t, string(got), name)
	}
	for bad, want := range map[string]string{
		"cycle": CodeTooManyLinks, "chain40": CodeTooManyLinks, "trailing": CodeMissing, "alias/": CodeMissing,
		"alias/.": CodeMissing, "alias/../alias": CodeMissing, "none": CodeMissing,
	} {
		_, err := files.Resolve([]byte(dir + "/" + bad))
		fails(t, err, want)
	}
}

func TestCompetingSaves(t *testing.T) {
	savers := []*saver{newSaver(t, &peer{}), newSaver(t, &peer{})}
	name := original(t)
	base := versionAt(t, name)
	alias := filepath.Dir(name) + "/link"
	check(t, os.Symlink(filepath.Base(name), alias))
	texts := []string{strings.Repeat("A", 1<<20), strings.Repeat("B", 1<<20)}
	outcomes := make(chan string, 2)
	for i, s := range savers {
		s.script = strings.Replace(s.script, "mv -f", "sleep 0.3\nmv -f", 1) // widen the race inside the lock
		go func() { outcome, _ := s.save([]string{name, alias}[i], texts[i], base); outcomes <- outcome }()
	}
	var got []string
	for len(got) < 2 {
		select {
		case outcome := <-outcomes:
			got = append(got, outcome)
		case <-time.After(5 * time.Millisecond):
			if text := content(t, name); text != "old" && !slices.Contains(texts, text) {
				t.Fatal("partial file", len(text))
			}
		}
	}
	slices.Sort(got)
	equal(t, strings.Join(got, ", "), "exited 40, saved")
	equal(t, slices.Contains(texts, content(t, name)), true)
}

func TestLockAndVersion(t *testing.T) {
	s := newSaver(t, &peer{})
	name := original(t)
	base := versionAt(t, name)
	check(t, os.WriteFile(name, []byte("alt"), 0640))
	same := time.Unix(base.modified, 0)
	check(t, os.Chtimes(name, same, same))
	outcome, _ := s.save(name, "new", base)
	equal(t, outcome, "exited 40") // same size and second, other content
	equal(t, content(t, name), "alt")
	outcome, _ = s.save(name, "new", nil)
	equal(t, outcome, "saved")
	lock := filepath.Dir(name) + "/.tailterm-save-lock"
	check(t, os.Symlink("missing", lock))
	outcome, _ = s.save(name, "bad", nil)
	equal(t, outcome, "exited 1")
	target, err := os.Readlink(lock)
	check(t, err)
	equal(t, target, "missing")
	equal(t, content(t, name), "new")
}

// Before or after the rename, a lost reply is never an outcome.
func TestLostReply(t *testing.T) {
	for _, after := range []bool{false, true} {
		t.Run(fmt.Sprintf("after-rename-%t", after), func(t *testing.T) {
			s := newSaver(t, &peer{})
			name := original(t)
			mark := t.TempDir() + "/reached"
			pause := "{ : > " + mark + "; sleep 1; exit 1; }"
			if after {
				s.script = "mv() { command mv \"$@\"; " + pause + "; }\n" + s.script
			} else {
				s.script = "mv() " + pause + "\n" + s.script
			}
			go func() {
				for {
					if _, err := os.Stat(mark); err == nil {
						break
					}
					time.Sleep(5 * time.Millisecond)
				}
				s.c.socket.Conn.Close() // the network, not the caller
			}()
			outcome, _ := s.save(name, "new", versionAt(t, name))
			equal(t, outcome, CodeDropped+" 0")
			equal(t, content(t, name), map[bool]string{false: "old", true: "new"}[after])
		})
	}
}

// The same save against a complete OpenSSH.
func TestOpenSSHSave(t *testing.T) {
	c := openSSH(t, 0, "DisableForwarding yes")
	files, err := c.OpenFiles()
	check(t, err)
	s := &saver{c, files, saveScript}
	name := original(t)
	anotherGroup(t, name)
	text := strings.Repeat("ação\r\n", 100000)
	outcome, saved := s.save(name, text, versionAt(t, name))
	equal(t, outcome, "saved")
	equal(t, saved, *versionAt(t, name))
	equal(t, content(t, name), text)
	outcome, _ = s.save(name, "late", &version{3, 0, "00"})
	equal(t, outcome, "exited 40")
}

// Closing after the end of the connection still forgets the handle.
func TestStagingCloseAfterEnd(t *testing.T) {
	for _, end := range []string{"dropped", "closed", "alive"} {
		t.Run(end, func(t *testing.T) {
			c, files := openFiles(t, &peer{})
			staging, err := files.CreateStaging([]byte(filepath.Join(t.TempDir(), "new")))
			check(t, err)
			registered := func() int { return entries(files, "handlesMu", "handles") }
			equal(t, registered(), 1)
			if end == "dropped" {
				c.finish(CodeDropped)
			}
			if end != "alive" {
				soon(t, "Close", func() bool { c.Close(); return true })
			}
			soon(t, "Staging.Close", func() bool { staging.Close(); return true })
			if end == "alive" {
				soon(t, "the close", func() bool {
					for registered() != 0 {
						time.Sleep(time.Millisecond)
					}
					return true
				})
			}
			equal(t, registered(), 0)
		})
	}
}

// entries counts a register of the SFTP library, under its lock.
func entries(files *Files, lock, register string) int {
	inside := reflect.ValueOf(files.client).Elem()
	mu := (*sync.Mutex)(inside.FieldByName(lock).Addr().UnsafePointer())
	mu.Lock()
	defer mu.Unlock()
	return inside.FieldByName(register).Len()
}

// The connection ends after the Machine described the open file and before the
// download starts to read. The lock of the connection holds it at that point.
func TestOpenDownloadAtTheEnd(t *testing.T) {
	var c *Connection
	held := make(chan struct{})
	p := &peer{tap: &tap{change: func(request, reply []byte) [][]byte {
		if request[0] == 8 { // FSTAT
			c.mu.Lock()
			close(held)
		}
		return [][]byte{reply}
	}}}
	c, files := openFiles(t, p)
	name, _ := sample(t, 3*blockSize)
	opened := make(chan error, 1)
	go func() {
		_, err := files.OpenDownload([]byte(name))
		opened <- err
	}()
	soon(t, "FSTAT", func() bool { <-held; return true })
	soon(t, "its answer", func() bool {
		for entries(files, "Mutex", "inflight") != 0 {
			time.Sleep(time.Millisecond)
		}
		return true
	})
	equal(t, entries(files, "handlesMu", "handles"), 1)
	// What finish does, without letting go of the lock before it.
	c.end = CodeDropped
	close(c.done)
	c.changed.Broadcast()
	c.socket.Close()
	c.mu.Unlock()
	fails(t, soon(t, "OpenDownload", func() error { return <-opened }), CodeDropped)
	soon(t, "Close", func() bool { c.Close(); return true })
	equal(t, entries(files, "handlesMu", "handles"), 0)
}

// The Machine creates the file, and whoever asked for it already gave up: the
// connection ended, or only its SFTP. Nobody else can close that handle.
func TestCreateStagingTooLate(t *testing.T) {
	for _, end := range []string{"closed", "dropped"} {
		t.Run(end, func(t *testing.T) {
			created, answer := make(chan struct{}), make(chan struct{})
			p := &peer{tap: &tap{}}
			p.tap.change = func(request, reply []byte) [][]byte {
				if request[0] == 3 { // OPEN
					close(created)
					<-answer
				}
				return [][]byte{reply}
			}
			c, files := openFiles(t, p)
			name := filepath.Join(t.TempDir(), "new")
			made := make(chan error, 1)
			go func() {
				_, err := files.CreateStaging([]byte(name))
				made <- err
			}()
			soon(t, "OPEN", func() bool { <-created; return true })
			// Whoever waits hears of the end, and nothing closes yet: the lock of the
			// connection holds the SFTP client, and the socket is left open.
			c.mu.Lock()
			if end == "closed" {
				go files.Close()
			} else {
				c.end = CodeDropped
				close(c.done)
				c.mu.Unlock()
			}
			fails(t, soon(t, "CreateStaging", func() error { return <-made }), end)
			close(answer)
			soon(t, "its answer", func() bool {
				for entries(files, "Mutex", "inflight") != 0 {
					time.Sleep(time.Millisecond)
				}
				return true
			})
			if end == "closed" {
				c.mu.Unlock()
			} else {
				c.socket.Close()
			}
			soon(t, "Close", func() bool { c.Close(); return true })
			equal(t, entries(files, "handlesMu", "handles"), 0)
			check(t, os.Remove(name)) // the empty file stays on the Machine
		})
	}
}
