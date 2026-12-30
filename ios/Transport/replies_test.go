package transport

import (
	"bytes"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/crypto/ssh"
)

// Every answer the SFTP server can give, right or wrong for the request.

func text(s string) []byte { return append(be.AppendUint32(nil, uint32(len(s))), s...) }

func packet(kind byte, id uint32, parts ...[]byte) []byte {
	return append(be.AppendUint32([]byte{kind}, id), bytes.Join(parts, nil)...)
}

func number(n uint32) []byte { return be.AppendUint32(nil, n) }

func status(id, code uint32) []byte { return packet(101, id, number(code), text("secret"), text("en")) }

// one is an entry of a NAME, without attributes.
func one(name string) []byte { return slices.Concat(text(name), text("long"), number(0)) }

type answer struct {
	name string
	// make returns the packets for a request. A nil packet is one cut by the end.
	make func(request []byte) [][]byte
	code string // what the caller gets when this is not a success
}

func identity(request []byte) uint32 { return be.Uint32(request[1:]) }

func plain(name string, kind byte, parts ...[]byte) answer {
	return answer{name, func(r []byte) [][]byte { return [][]byte{packet(kind, identity(r), parts...)} }, CodeFileFailed}
}

var answers = []answer{
	plain("status-ok", 101, number(0), text(""), text("")),
	plain("status-ok-bare", 101, number(0)),
	plain("status-ok-cut", 101, number(0), text("ok"), number(9)),
	plain("status-ok-extra", 101, number(0), text(""), text(""), []byte("x")),
	plain("status-end", 101, number(1), text(""), text("")),
	plain("status-end-cut", 101, number(1), number(9)),
	plain("status-failure", 101, number(4), text("secret"), text("")),
	plain("status-unknown", 101, number(99), text(""), text("")),
	plain("status-cut", 101, []byte{0, 0}),
	plain("data", 103, text("x")),
	plain("data-empty", 103, text("")),
	plain("data-cut", 103, number(9), []byte("x")),
	plain("data-extra", 103, text("x"), []byte("x")),
	plain("handle", 102, text("h")),
	plain("handle-empty", 102, text("")),
	plain("handle-long", 102, text(strings.Repeat("h", 257))),
	plain("handle-cut", 102, number(9), []byte("h")),
	plain("handle-extra", 102, text("h"), []byte("x")),
	plain("name", 104, number(1), one("/x")),
	plain("name-none", 104, number(0)),
	plain("name-empty", 104, number(1), one("")),
	plain("name-two", 104, number(2), one("x"), one("y")),
	plain("name-cut", 104, number(2), one("x")),
	plain("name-extra", 104, number(1), one("/x"), []byte("x")),
	plain("attributes", 105, number(0)),
	plain("attributes-cut", 105, number(1), []byte{0, 0}),
	plain("attributes-extra", 105, number(0), []byte("x")),
	plain("version", 2),
	plain("unknown-type", 200, text("x")),
	{"status-missing", func(r []byte) [][]byte { return [][]byte{status(identity(r), 2)} }, CodeMissing},
	{"status-permission", func(r []byte) [][]byte { return [][]byte{status(identity(r), 3)} }, CodePermission},
	// After these nobody can tell which answer belongs to which request.
	{"id-unknown", func(r []byte) [][]byte { return [][]byte{status(identity(r)+1000, 0)} }, CodeFilesUnavailable},
	{"id-spent", func(r []byte) [][]byte { return [][]byte{status(identity(r), 4), status(identity(r), 0)} }, ""},
	{"id-cut", func([]byte) [][]byte { return [][]byte{{101, 0}} }, CodeFilesUnavailable},
	{"packet-empty", func([]byte) [][]byte { return [][]byte{{}} }, CodeFilesUnavailable},
	{"packet-cut", func([]byte) [][]byte { return [][]byte{nil} }, CodeFilesUnavailable},
}

func answerNamed(name string) answer {
	return answers[slices.IndexFunc(answers, func(a answer) bool { return a.name == name })]
}

// Only the answers named in each line count as success. All the others are errors
// with a code, and nothing comes with them.
func TestReplies(t *testing.T) {
	type use = func(f *Files, name []byte) (value any, err error)
	finish := func(f *Files, name []byte) (any, error) {
		s, err := f.CreateStaging(append(name, "-new"...))
		if err != nil {
			return "no staging", err
		}
		found, err := s.Finish(make([]byte, 3*blockSize), int64(os.Getgid()), 0600)
		return found == nil, err
	}
	for _, test := range []struct {
		name    string
		request byte
		use     use
		success string
	}{
		{"realpath", 16, func(f *Files, name []byte) (any, error) { v, err := f.RealPath(name); return v == nil, err }, "name"},
		{"stat", 17, func(f *Files, name []byte) (any, error) { v, err := f.Stat(name); return v == nil, err }, "attributes"},
		{"lstat", 7, func(f *Files, name []byte) (any, error) { v, err := f.Lstat(name); return v == nil, err }, "attributes"},
		{"resolve-lstat", 7, func(f *Files, name []byte) (any, error) { v, err := f.Resolve(name); return v == nil, err }, "attributes"},
		{"readlink", 19, func(f *Files, name []byte) (any, error) { v, err := f.ReadLink(name); return v == nil, err }, "name"},
		{"resolve-readlink", 19, func(f *Files, name []byte) (any, error) {
			v, err := f.Resolve(append(name, "-link"...))
			return v == nil, err
		}, "name"},
		{"list-open", 11, func(f *Files, name []byte) (any, error) {
			v, err := f.List([]byte(filepath.Dir(string(name))))
			return v == nil, err
		}, "handle"},
		// "name" has a slash, which no entry of a folder may have.
		{"list-read", 12, func(f *Files, name []byte) (any, error) {
			v, err := f.List([]byte(filepath.Dir(string(name))))
			return v == nil, err
		}, "name-two status-end"},
		{"open-write", 3, func(f *Files, name []byte) (any, error) { return true, f.CheckWritable(name) }, "handle"},
		{"open-read", 3, func(f *Files, name []byte) (any, error) { v, err := f.OpenDownload(name); return v == nil, err }, "handle"},
		{"open-read-fstat", 8, func(f *Files, name []byte) (any, error) { v, err := f.OpenDownload(name); return v == nil, err }, "attributes"},
		{"create", 3, func(f *Files, name []byte) (any, error) {
			v, err := f.CreateStaging(append(name, "-new"...))
			return v == nil, err
		}, "handle"},
		{"finish-fstat", 8, finish, "attributes"},
		{"write", 6, finish, "status-ok"},
		{"adjust", 10, finish, "status-ok"},
		{"finish-close", 4, finish, "status-ok"},
		{"check-close", 4, func(f *Files, name []byte) (any, error) { return true, f.CheckWritable(name) }, "status-ok"},
		{"remove", 13, func(f *Files, name []byte) (any, error) { return true, f.Remove(name) }, "status-ok"},
	} {
		for _, reply := range answers {
			if slices.Contains(strings.Fields(test.success), reply.name) {
				continue
			}
			t.Run(test.name+"/"+reply.name, func(t *testing.T) {
				_, files := openFiles(t, &peer{tap: &tap{change: func(request, answered []byte) [][]byte {
					if request[0] == test.request {
						return reply.make(request)
					}
					return [][]byte{answered}
				}}})
				name, _ := sample(t, 10)
				check(t, os.Symlink("sample", name+"-link"))
				type result struct {
					value any
					err   error
				}
				got := soon(t, test.name, func() result { v, err := test.use(files, []byte(name)); return result{v, err} })
				if got.err == nil {
					t.Fatal("success")
				}
				if reply.code != "" { // the other answer to the same id may win the race
					fails(t, got.err, reply.code)
				} else if code := got.err.Error(); code != CodeFileFailed && code != CodeFilesUnavailable {
					t.Fatal("got", code)
				}
				equal(t, got.value, any(true))
			})
		}
	}
	for name, reply := range map[string][]byte{
		"version-old": append([]byte{2}, number(2)...), "version-cut": {2, 0, 0}, "status-ok": status(0, 0), "packet-cut": nil,
		"extension-cut": slices.Concat([]byte{2}, number(3), number(9)),
	} {
		t.Run("start/"+name, func(t *testing.T) {
			p := start(t, &peer{tap: &tap{change: func([]byte, []byte) [][]byte { return [][]byte{reply} }}})
			c := accept(t, dial(t, p.address, 0), "alex")
			files, err := soon2(t, c.OpenFiles)
			fails(t, err, CodeFilesUnavailable)
			equal(t, files, nil)
		})
	}
	t.Run("handle-longest", func(t *testing.T) { // 256 bytes, the limit of the protocol
		_, files := openFiles(t, &peer{tap: &tap{change: func(request, answered []byte) [][]byte {
			switch request[0] {
			case 3:
				return [][]byte{packet(102, identity(request), text(strings.Repeat("h", 256)))}
			case 4:
				return [][]byte{status(identity(request), 0)}
			}
			return [][]byte{answered}
		}}})
		name, _ := sample(t, 10)
		check(t, files.CheckWritable([]byte(name)))
	})
	// What does count, where a real server was not already seen to do it.
	t.Run("list", func(t *testing.T) {
		for _, sequence := range []struct{ answers, want string }{
			{"status-end", ""}, {"name-two status-end", "x y"}, {"name-two name-two status-end", "x y x y"},
			{"name-two status-ok", CodeFileFailed}, {"name-two name-none", CodeFileFailed}, {"name-two status-failure", CodeFileFailed},
		} {
			names := strings.Fields(sequence.answers)
			_, files := openFiles(t, &peer{tap: &tap{change: func(request, answered []byte) [][]byte {
				if request[0] != 12 || len(names) == 0 {
					return [][]byte{answered}
				}
				reply := answerNamed(names[0])
				names = names[1:]
				return reply.make(request)
			}}})
			var found []string
			listing, err := soon2(t, func() (*Listing, error) { return files.List([]byte("/")) })
			if err != nil {
				found = []string{err.Error()}
				equal(t, listing, nil)
			} else {
				for i := range listing.Count() {
					found = append(found, string(listing.Entry(i).Name))
				}
			}
			equal(t, sequence.answers+": "+strings.Join(found, " "), sequence.answers+": "+sequence.want)
		}
	})
}

// How the answers to READ arrive.
var arrivals = []struct {
	name, fault string
	reversed    bool
}{{"window", "", false}, {"one-by-one", "omit-size", false}, {"reversed", "", true}}

// reverse holds a window of answers after the single first block and releases it backwards.
func reverse(count int, then func(request, reply []byte) [][]byte) func(request, reply []byte) [][]byte {
	var held [][]byte
	return func(request, reply []byte) [][]byte {
		replies := [][]byte{reply}
		if then != nil {
			replies = then(request, reply)
		}
		if request[0] != 5 || offset(request) < blockSize || count == 0 {
			return replies
		}
		held = append(slices.Clone(replies), held...)
		if count--; count > 0 {
			return nil
		}
		return held
	}
}

// drain reads a download to its end and checks what must hold for every one:
// the bytes are the start of the file, none come with an error, and it is over.
func drain(t testing.TB, d *Download, content []byte) (got int, err error) {
	t.Helper()
	for {
		piece, err := soon2(t, d.Next)
		if err != nil {
			equal(t, piece, nil)
			_, again := d.Next()
			fails(t, again, CodeClosed)
			return got, err
		}
		if !bytes.HasPrefix(content[got:], piece.Data) {
			t.Fatal("corrupted at", got)
		}
		got += len(piece.Data)
		if piece.Ended {
			_, again := d.Next()
			fails(t, again, CodeClosed)
			return got, nil
		}
	}
}

// A download is complete only at an end the Machine declared, with every byte
// before it. Any other answer to any READ is an error.
func TestDownloadReplies(t *testing.T) {
	const size = 4*blockSize + 100
	long := answer{"data-long", func(r []byte) [][]byte {
		return [][]byte{packet(103, identity(r), text(strings.Repeat("x", int(be.Uint32(r[len(r)-4:]))+1)))}
	}, CodeFileFailed}
	for _, arrival := range arrivals {
		for position, at := range map[string]uint64{"first": 0, "middle": 2 * blockSize, "last": 4 * blockSize, "end": size} {
			for _, reply := range append(slices.Clone(answers), long) {
				if reply.name == "data" || reply.name == "status-end" {
					continue // right for a READ. See below.
				}
				t.Run(arrival.name+"/"+position+"/"+reply.name, func(t *testing.T) {
					change := func(request, answered []byte) [][]byte {
						if request[0] == 5 && offset(request) == at {
							return reply.make(request)
						}
						return [][]byte{answered}
					}
					if arrival.reversed {
						change = reverse(4, change)
					}
					_, files := openFiles(t, &peer{tap: &tap{fault: arrival.fault, change: change}})
					name, content := sample(t, size)
					d, err := files.openDownload([]byte(name), immediateDownloadClock)
					check(t, err)
					got, err := drain(t, d, content)
					if err == nil {
						t.Fatal("complete with", got, "bytes")
					}
					if reply.code != "" && reply.code != CodeFilesUnavailable {
						fails(t, err, reply.code)
						equal(t, got, int(at)/blockSize*blockSize)
					} else if code := err.Error(); code != CodeFilesUnavailable && (code != CodeFileFailed || reply.code != "") {
						t.Fatal("got", code)
					}
				})
			}
		}
		// The ends that are real, on every edge of a block.
		for _, fault := range []string{"", "short", "shrunk"} {
			if fault != "" && arrival.fault != "" {
				continue
			}
			for _, size := range []int{0, 1, blockSize - 1, blockSize, blockSize + 1, 3 * blockSize, 3*blockSize + 1} {
				t.Run(fmt.Sprintf("%s/real-end/%s%d", arrival.name, fault, size), func(t *testing.T) {
					announced := size
					if fault == "shrunk" {
						announced += 100000
					}
					spoiled := &tap{fault: arrival.fault + fault}
					if arrival.reversed && size >= blockSize {
						spoiled.change = reverse(announced/blockSize, nil)
					}
					_, files := openFiles(t, &peer{tap: spoiled})
					name, content := sample(t, size)
					d, err := files.openDownload([]byte(name), immediateDownloadClock)
					check(t, err)
					equal(t, d.Attributes.HasSize, arrival.fault == "")
					got, err := drain(t, d, content)
					check(t, err)
					equal(t, got, size)
				})
			}
		}
	}
}

// An end with bytes after it is a hole, not the end.
func TestEndBeforeData(t *testing.T) {
	for _, test := range []struct {
		name     string
		blocks   int
		at       uint64
		reversed bool
		after    string // the answers after the end, or what the server says
		want     string
		slow     bool
	}{
		{"first", 4, 0, false, "", CodeFileFailed, false},
		{"middle", 4, 2, false, "", CodeFileFailed, false},
		{"first-in-window-reversed", 4, 1, true, "", CodeFileFailed, false},
		{"middle-reversed", 4, 2, true, "", CodeFileFailed, false},
		// The reader is behind, so nothing after this block was asked for yet.
		{"newest", 40, window - 2, false, "", CodeFileFailed, true},
		{"then-failure", 4, 1, false, "status-permission", CodePermission, false},
		{"then-bytes-and-failure", 4, 1, false, "bytes-permission", CodeFileFailed, false},
		{"then-ok", 4, 1, false, "status-ok", CodeFileFailed, false},
		{"then-end", 4, 1, false, "status-end", "", false}, // the file shrank
		{"then-end-reversed", 4, 1, true, "status-end", "", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			reachedEnd := make(chan struct{})
			change := func(request, answered []byte) [][]byte {
				switch {
				case request[0] == 5 && offset(request) == test.at*blockSize:
					close(reachedEnd)
					return answerNamed("status-end").make(request)
				case request[0] == 5 && offset(request) > test.at*blockSize && test.after == "bytes-permission":
					if offset(request)%blockSize != 0 { // the rest of a block that began with bytes
						return answerNamed("status-permission").make(request)
					}
					return [][]byte{append(be.AppendUint32(append([]byte{103}, request[1:5]...), 100), make([]byte, 100)...)}
				case request[0] == 5 && offset(request) > test.at*blockSize && test.after != "":
					return answerNamed(test.after).make(request)
				}
				return [][]byte{answered}
			}
			if test.reversed {
				change = reverse(test.blocks, change)
			}
			_, files := openFiles(t, &peer{tap: &tap{change: change}})
			name, content := sample(t, test.blocks*blockSize)
			d, err := files.openDownload([]byte(name), immediateDownloadClock)
			check(t, err)
			if test.slow {
				soon(t, "the end in the last queued block", func() bool { <-reachedEnd; return true })
			}
			got, err := drain(t, d, content)
			equal(t, got, int(test.at)*blockSize)
			if test.want == "" {
				check(t, err)
			} else {
				fails(t, err, test.want)
			}
		})
	}
}

// The file may have grown since its size was announced. An end is false if any
// block after it has bytes, wherever the end comes.
func TestEndAfterGrowth(t *testing.T) {
	const none = -1
	for _, test := range []struct {
		name            string
		announced, size int
		cut, end        int // a READ at cut gets 100 bytes, and one at end gets the end
		got             int
		want            string
	}{
		{"last-block", blockSize + 100, 3 * blockSize, none, blockSize, blockSize, CodeFileFailed},
		{"inside-block", 100, 3 * blockSize, 0, 100, 0, CodeFileFailed},
		{"empty", 0, blockSize + 1, none, 0, 0, CodeFileFailed},
		{"past-announced", blockSize + 100, 5 * blockSize, none, 3 * blockSize, 3 * blockSize, CodeFileFailed},
		{"no-size", none, 5 * blockSize, none, 2 * blockSize, 2 * blockSize, CodeFileFailed},
		{"no-size-first", none, blockSize + 1, none, 0, 0, CodeFileFailed},
		{"real-end", blockSize + 100, 3*blockSize + 5, none, none, 3*blockSize + 5, ""},
		// The limit in the contract: the same answers as a file that ended there and
		// grew later. Nothing after the end is seen, up to the next block.
		{"limit", blockSize + 100, 2 * blockSize, none, blockSize, blockSize, ""},
	} {
		t.Run(test.name, func(t *testing.T) {
			spoiled := &tap{change: func(request, answered []byte) [][]byte {
				switch {
				case request[0] == 8 && test.announced != none:
					be.PutUint64(answered[9:], uint64(test.announced))
				case request[0] == 5 && int(offset(request)) == test.end:
					return answerNamed("status-end").make(request)
				case request[0] == 5 && int(offset(request)) == test.cut:
					return [][]byte{packet(103, identity(request), text(string(answered[9:109])))}
				}
				return [][]byte{answered}
			}}
			if test.announced == none {
				spoiled.fault = "omit-size"
			}
			_, files := openFiles(t, &peer{tap: spoiled})
			name, content := sample(t, test.size)
			d, err := files.OpenDownload([]byte(name))
			check(t, err)
			got, err := drain(t, d, content)
			equal(t, got, test.got)
			if test.want == "" {
				check(t, err)
			} else {
				fails(t, err, test.want)
			}
		})
	}
	t.Run("cost", func(t *testing.T) { // the file, its end and one block after it
		spoiled := &tap{}
		_, files := openFiles(t, &peer{tap: spoiled})
		name, content := sample(t, 100)
		d, err := files.OpenDownload([]byte(name))
		check(t, err)
		_, err = drain(t, d, content)
		check(t, err)
		equal(t, len(spoiled.packets(5)), 3)
	})
}

// Giving up a download frees what it held, whatever the Machine does with the
// requests already sent, and disturbs nothing else.
func TestCancelRepeatedly(t *testing.T) {
	const cycles = 100
	for _, mode := range []string{"unanswered", "late", "answered"} {
		t.Run(mode, func(t *testing.T) {
			var release atomic.Bool
			var held [][]byte            // late answers, only touched by the relay
			reading := map[string]bool{} // the handles of the downloads, also
			spoiled := &tap{change: func(request, answered []byte) [][]byte {
				handle := ""
				if request[0] == 5 || request[0] == 4 {
					handle = string(request[9 : 9+be.Uint32(request[5:])])
				}
				closed := request[0] == 4 && reading[handle]
				reading[handle] = request[0] == 5
				switch {
				case mode == "answered" || request[0] == 5 && (offset(request) == 0 || release.Load()):
				case request[0] == 5 && mode == "late":
					held = append(held, answerNamed("data").make(request)...)
					return nil
				case request[0] == 5, closed && mode == "unanswered":
					return nil
				case release.Load():
					all := append(held, answered)
					held = nil
					return all
				}
				return [][]byte{answered}
			}}
			c, files := openFiles(t, &peer{tap: spoiled})
			name, content := sample(t, 32*blockSize)
			list := func() {
				t.Helper()
				listing, err := soon2(t, func() (*Listing, error) { return files.List([]byte(filepath.Dir(name))) })
				check(t, err)
				equal(t, listing.Count(), 1)
			}
			list()
			heap := func() int {
				var m runtime.MemStats
				runtime.GC()
				runtime.ReadMemStats(&m)
				return int(m.HeapAlloc)
			}
			goroutines, descriptors := resources(t)
			before := heap()
			var kept []*Download // as a caller that forgets to let them go
			for cycle := range cycles {
				d, err := soon2(t, func() (*Download, error) { return files.openDownload([]byte(name), immediateDownloadClock) })
				check(t, err)
				soon(t, "the window", func() bool { // is full
					for len(d.blocks) < window-1 {
						time.Sleep(100 * time.Microsecond)
					}
					return true
				})
				if mode == "answered" {
					_, err := soon2(t, d.Next)
					check(t, err)
				}
				d.Close()
				_, err = d.Next()
				fails(t, err, CodeClosed)
				kept = append(kept, d)
				if cycle%10 == 0 {
					list()
				}
			}
			returns(t, goroutines, descriptors)
			if grown := heap() - before; grown > 4<<20 {
				t.Fatal("memory held after", len(kept), "downloads:", grown)
			}
			soon(t, "closing each file", func() bool {
				for len(spoiled.packets(4)) < cycles { // folders add a few
					time.Sleep(time.Millisecond)
				}
				return true
			})
			release.Store(true)
			list()
			list()
			if mode != "unanswered" { // there CLOSE has no answer
				d, err := files.OpenDownload([]byte(name))
				check(t, err)
				got, err := drain(t, d, content)
				check(t, err)
				equal(t, got, len(content))
			}
			check(t, c.Probe())
			runtime.KeepAlive(kept)
		})
	}
}

// Close frees the blocks by itself, so it does so too when the connection ended
// before it, or ends meanwhile. The queue is read directly: nothing is left to the
// garbage collector.
func TestCloseFreesBlocks(t *testing.T) {
	name, _ := sample(t, 32*blockSize)
	begin := func(t *testing.T) (*Connection, *Files, net.Conn) {
		conns := make(chan net.Conn, 100)
		c, files := openFiles(t, &peer{request: func(_ string, conn net.Conn) bool {
			select {
			case conns <- conn:
			default:
			}
			return false
		}})
		return c, files, <-conns
	}
	open := func(t *testing.T, files *Files) *Download {
		d, err := soon2(t, func() (*Download, error) { return files.openDownload([]byte(name), immediateDownloadClock) })
		check(t, err)
		return d
	}
	full := func(t *testing.T, d *Download) {
		soon(t, "a full queue", func() bool {
			for len(d.blocks) < window-1 {
				time.Sleep(time.Millisecond)
			}
			return true
		})
	}
	// freed needs the connection to be over, with all of its work.
	freed := func(t *testing.T, d *Download) {
		t.Helper()
		blocks, size := 0, 0
		for {
			select {
			case result, more := <-d.blocks:
				if !more {
					if blocks > 0 {
						t.Fatal("held", blocks, "blocks with", size, "bytes")
					}
					return
				}
				blocks++
				size += cap((<-result).data)
			default:
				t.Fatal("still reading, with", blocks, "blocks")
			}
		}
	}
	shut := func(t *testing.T, c *Connection) { soon(t, "Close", func() bool { c.Close(); return true }) }

	for _, how := range []string{"closed", "dropped"} {
		t.Run(how+"-before", func(t *testing.T) {
			c, files, conn := begin(t)
			d := open(t, files)
			full(t, d)
			_, err := d.Next()
			check(t, err)
			full(t, d)
			if how == "dropped" {
				conn.Close()
				equal(t, soon(t, "End", c.End), CodeDropped)
			}
			shut(t, c)
			equal(t, len(d.blocks), window-1) // Close has something to free
			d.Close()
			freed(t, d)
			d.Close()
			_, err = d.Next()
			fails(t, err, CodeClosed)
		})
	}
	t.Run("error", func(t *testing.T) { // Next closes the download by itself
		c, files, conn := begin(t)
		d := open(t, files)
		full(t, d)
		conn.Close()
		equal(t, soon(t, "End", c.End), CodeDropped)
		for {
			if _, err := soon2(t, d.Next); err != nil {
				fails(t, err, CodeDropped)
				break
			}
		}
		shut(t, c)
		freed(t, d)
		_, err := d.Next()
		fails(t, err, CodeClosed)
	})
	t.Run("alive", func(t *testing.T) { // while read still queues, or has just begun
		c, files, _ := begin(t)
		var kept []*Download
		for range 200 {
			d := open(t, files)
			d.Close()
			kept = append(kept, d)
		}
		check(t, c.Probe())
		shut(t, c)
		for _, d := range kept {
			freed(t, d)
		}
	})
	t.Run("at-once", func(t *testing.T) { // Close twice, Next and the end, in any order
		for round := range 200 {
			c, files, conn := begin(t)
			d := open(t, files)
			if round%2 == 0 {
				full(t, d)
			}
			end := func() { conn.Close() }
			if round%4 < 2 { // the same end without the delay of the network
				end = func() { c.finish(CodeDropped) }
			}
			var work sync.WaitGroup
			begun := make(chan struct{})
			for _, act := range []func(){end, d.Close, d.Close, func() {
				for {
					if _, err := d.Next(); err != nil {
						return
					}
				}
			}} {
				work.Go(func() { <-begun; act() })
			}
			close(begun)
			soon(t, "all of them", func() bool { work.Wait(); return true })
			shut(t, c)
			freed(t, d)
			d.Close()
		}
	})
}

// What the Machine says about the end before it accepts the command is about no
// command, and neither is anything it says after closing the channel.
func TestEndOutOfPlace(t *testing.T) {
	zero := ssh.Marshal(struct{ Status uint32 }{0})
	killed := ssh.Marshal(struct {
		Signal      string
		Core        bool
		Error, Lang string
	}{"KILL", false, "", ""})
	for _, program := range []string{"exec", "shell"} {
		moments := []string{"open", program}
		if program == "shell" {
			moments = []string{"open", "pty-req", program}
		}
		for _, moment := range moments {
			for _, kind := range []string{"exit-status", "exit-signal"} {
				for _, after := range []string{"nothing", "exit-status", "exit-signal"} {
					t.Run(program+"/"+kind+"-before-"+moment+"-then-"+after, func(t *testing.T) {
						report := func(ch ssh.Channel, kind string) {
							if kind == "exit-status" {
								ch.SendRequest(kind, false, zero)
							} else if kind == "exit-signal" {
								ch.SendRequest(kind, false, killed)
							}
						}
						equal(t, endOf(t, program, func(name string, ch ssh.Channel) {
							if name == moment {
								report(ch, kind)
							}
						}, func(ch ssh.Channel) { report(ch, after) }), "eof 0")
					})
				}
			}
		}
		// The right place is right however fast it comes.
		t.Run(program+"/at-once", func(t *testing.T) {
			for range 100 {
				equal(t, endOf(t, program, nil, func(ch ssh.Channel) { ch.SendRequest("exit-status", false, zero) }), "exited 0")
			}
		})
	}
	five := ssh.Marshal(struct{ Status uint32 }{5})
	for name, test := range map[string]struct {
		before []byte
		want   string
	}{"nothing": {nil, "eof 0"}, "zero": {zero, "exited 0"}} {
		t.Run("closed/after-"+name, func(t *testing.T) {
			sent := make(chan error, 1)
			equal(t, endOf(t, "exec", nil, func(ch ssh.Channel) {
				if test.before != nil {
					ch.SendRequest("exit-status", false, test.before)
				}
				ch.Close()
				sent <- sendClosed(ch, "exit-status", five)
			}), test.want)
			check(t, <-sent)
		})
	}
}

// endOf runs a command or a shell and returns its end. The peer calls before with
// each moment until it accepts, and after once it has.
func endOf(t *testing.T, program string, before func(string, ssh.Channel), after func(ssh.Channel)) string {
	t.Helper()
	sent := make(chan struct{})
	p := start(t, &peer{early: func(moment string, ch ssh.Channel, r *ssh.Request) bool {
		if before != nil {
			before(moment, ch)
		}
		if moment != program {
			return false
		}
		r.Reply(true, nil)
		after(ch)
		ch.Close()
		close(sent)
		return true
	}})
	c := accept(t, dial(t, p.address, 0), "alex")
	var channel *Channel
	var err error
	if program == "exec" {
		channel, err = c.Run([]byte("true"))
	} else {
		channel, err = c.OpenTerminal(nil, 80, 24)
	}
	check(t, err)
	_, _, last := collect(t, channel)
	soon(t, "everything sent", func() bool { <-sent; return true })
	check(t, soon(t, "Probe", c.Probe)) // its answer comes after all that
	return fmt.Sprint(last.End, " ", last.Status)
}

// Only one exit status and nothing against it says how a command ended.
func TestContradictoryEnds(t *testing.T) {
	ok, bad := ssh.Marshal(struct{ Status uint32 }{0}), ssh.Marshal(struct{ Status uint32 }{5})
	killed := ssh.Marshal(struct {
		Signal      string
		Core        bool
		Error, Lang string
	}{"KILL", false, "secret", ""})
	type report struct {
		kind    string
		payload []byte
		reply   bool // which RFC 4254, section 6.10, forbids
	}
	for name, test := range map[string]struct {
		want    string
		reports []report
	}{
		"zero":            {"exited 0", []report{{"exit-status", ok, false}}},
		"five":            {"exited 5", []report{{"exit-status", bad, false}}},
		"signal":          {"signal 0", []report{{"exit-signal", killed, false}}},
		"signal-zero":     {"signal 0", []report{{"exit-signal", killed, false}, {"exit-status", ok, false}}},
		"zero-signal":     {"signal 0", []report{{"exit-status", ok, false}, {"exit-signal", killed, false}}},
		"five-signal":     {"signal 0", []report{{"exit-status", bad, false}, {"exit-signal", killed, false}}},
		"five-zero":       {"eof 0", []report{{"exit-status", bad, false}, {"exit-status", ok, false}}},
		"zero-five-zero":  {"eof 0", []report{{"exit-status", ok, false}, {"exit-status", bad, false}, {"exit-status", ok, false}}},
		"cut":             {"eof 0", []report{{"exit-status", ok[:3], false}}},
		"cut-zero":        {"eof 0", []report{{"exit-status", ok[:3], false}, {"exit-status", ok, false}}},
		"zero-long":       {"eof 0", []report{{"exit-status", ok, false}, {"exit-status", append(ok, 0), false}}},
		"zero-zero":       {"eof 0", []report{{"exit-status", ok, false}, {"exit-status", ok, false}}},
		"zero-asking":     {"eof 0", []report{{"exit-status", ok, true}}},
		"other-then-zero": {"exited 0", []report{{"noise", nil, false}, {"exit-status", ok, false}, {"noise", nil, false}}},
	} {
		t.Run(name, func(t *testing.T) {
			c := accept(t, dial(t, start(t, &peer{exec: func(_ string, ch ssh.Channel) int {
				for _, r := range test.reports {
					ch.SendRequest(r.kind, r.reply, r.payload)
				}
				return -1
			}}).address, 0), "alex")
			ch, err := c.Run([]byte("true"))
			check(t, err)
			_, _, last := collect(t, ch)
			equal(t, fmt.Sprint(last.End, " ", last.Status), test.want)
		})
	}
}

// The SSH library holds 16 requests on a channel and then stops the whole
// connection. The Machine may send more at any moment.
func TestManyRequests(t *testing.T) {
	flood := func(ch ssh.Channel) {
		for range 40 {
			ch.SendRequest("noise", false, nil)
		}
	}
	end := func(ch *Channel, err error) error {
		if err == nil {
			err = failure(ch.Read().End)
		}
		return err
	}
	for _, test := range []struct {
		name, moment string
		use          func(c *Connection) error
		refused      string // when the Machine refuses at that moment
	}{
		{"terminal", "open", func(c *Connection) error { _, err := c.OpenTerminal(nil, 80, 24); return err }, ""},
		{"terminal", "pty-req", func(c *Connection) error { _, err := c.OpenTerminal(nil, 80, 24); return err }, CodeChannelRefused},
		{"terminal", "shell", func(c *Connection) error { _, err := c.OpenTerminal(nil, 80, 24); return err }, CodeChannelRefused},
		{"run", "open", func(c *Connection) error { return end(c.Run([]byte("true"))) }, ""},
		{"run", "exec", func(c *Connection) error { return end(c.Run([]byte("true"))) }, CodeCommandRefused},
		{"files", "open", func(c *Connection) error { _, err := c.OpenFiles(); return err }, ""},
		{"files", "subsystem", func(c *Connection) error { _, err := c.OpenFiles(); return err }, CodeFilesUnavailable},
		{"loopback", "open", func(c *Connection) error { _, err := c.OpenLoopback(); return err }, ""},
	} {
		for _, refuse := range []bool{false, true} {
			if refuse && test.refused == "" {
				continue
			}
			t.Run(fmt.Sprintf("%s-%s-refused-%v", test.name, test.moment, refuse), func(t *testing.T) {
				p := start(t, &peer{early: func(name string, ch ssh.Channel, r *ssh.Request) bool {
					if name != test.moment {
						return false
					}
					flood(ch)
					if refuse {
						r.Reply(false, nil)
						flood(ch)
					}
					return refuse
				}})
				goroutines, descriptors := resources(t)
				var forward uint16
				if test.name == "loopback" {
					forward = 5900
				}
				c := accept(t, dial(t, p.address, forward), "alex")
				err := soon(t, test.name, func() error { return test.use(c) })
				switch {
				case refuse:
					fails(t, err, test.refused)
				case test.name == "run":
					fails(t, err, EndExited)
				default:
					check(t, err)
				}
				check(t, soon(t, "Probe", c.Probe)) // the connection still hears
				soon(t, "Close", func() bool { c.Close(); return true })
				returns(t, goroutines, descriptors)
			})
		}
	}
}

// A late request never makes the server of these tests close a channel twice, in
// either order with the close from the other side. A second one ends the connection.
func TestSendClosedOnce(t *testing.T) {
	inbound := &watched{held: held{pass: make(chan struct{})}}
	sent := make(chan error, 1)
	var writes, open atomic.Int32
	p := &peer{wrap: func(conn net.Conn) net.Conn { inbound.Conn = conn; return inbound }}
	p.early = func(name string, ch ssh.Channel, _ *ssh.Request) bool {
		if name != "exec" {
			return false
		}
		// A close from the other side during any of these writes would be answered if the
		// channel looked open. The one who writes holds the lock of that field.
		sentClose := (*bool)(reflect.ValueOf(ch).Elem().FieldByName("sentClose").Addr().UnsafePointer())
		inbound.written = func() {
			writes.Add(1)
			if !*sentClose {
				open.Add(1)
			}
		}
		inbound.on.Store(true) // the close from the other side waits
		ch.Close()
		err := sendClosed(ch, "exit-status", make([]byte, 4))
		inbound.on.Store(false)
		close(inbound.pass)
		ch.Read(make([]byte, 1)) // ends after that close was answered, if it was
		if err == nil {
			err = sendClosed(ch, "exit-status", make([]byte, 4))
		}
		sent <- err
		return true
	}
	c := accept(t, dial(t, start(t, p).address, 0), "demo")
	ch, err := c.Run([]byte("true"))
	check(t, err)
	late := soon(t, "sendClosed", func() error { return <-sent })
	equal(t, writes.Load(), 2) // the close and the request
	if open.Load() != 0 {
		t.Fatal("the closed channel was open during a write")
	}
	check(t, c.Probe()) // its answer comes after a second close, if there was one
	check(t, late)
	_, _, last := collect(t, ch)
	equal(t, last.End, EndEOF)
}
