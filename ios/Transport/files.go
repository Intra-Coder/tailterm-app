package transport

import (
	"bytes"
	"context"
	"errors"
	"io"
	"io/fs"
	"math"
	"os"
	"path"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
)

const (
	// Every server accepts this much in one request. Above one request, the
	// library takes a short reply for the end of the file and loses bytes.
	blockSize = 32 << 10
	window    = 16 // requests in flight per transfer
	maxLinks  = 40
)

// Kinds of file in Attributes.
const (
	KindFile   = "file"
	KindFolder = "folder"
	KindLink   = "link"
	KindOther  = "other" // or the Machine did not say
)

// Attributes are what the Machine reported. A value counts only with its Has
// flag: an absent group is not group 0.
type Attributes struct {
	Kind     string
	HasMode  bool
	Mode     int32 // permission bits, 07777
	HasSize  bool
	Size     int64
	HasOwner bool
	User     int64
	Group    int64
	HasTime  bool
	Modified int64 // whole seconds, as in SFTP v3
}

// Entry is one name in a folder. Links are not followed.
type Entry struct {
	Name       []byte
	Attributes *Attributes
}

// Listing holds the entries of a folder in the order the Machine sent them.
type Listing struct{ entries []*Entry }

// Count returns the number of entries.
func (l *Listing) Count() int { return len(l.entries) }

// Entry returns one entry, or nil outside 0..<Count.
func (l *Listing) Entry(index int) *Entry {
	if index < 0 || index >= len(l.entries) {
		return nil
	}
	return l.entries[index]
}

// Files is the SFTP subsystem on the connection. Calls may overlap.
type Files struct {
	c      *Connection
	client *sftp.Client
	closed chan struct{}
	once   sync.Once
	over   <-chan struct{} // the Machine closed the channel
}

// OpenFiles starts the SFTP subsystem.
func (c *Connection) OpenFiles() (*Files, error) {
	return c.FileOpening().Start()
}

// FileOpening owns one request for a subsystem, never the connection.
type FileOpening struct {
	c       *Connection
	started atomic.Bool
	once    sync.Once
	stopped chan struct{}
}

func (c *Connection) FileOpening() *FileOpening {
	return &FileOpening{c: c, stopped: make(chan struct{})}
}

// Cancel releases Start even if the peer never answers.
func (o *FileOpening) Cancel() {
	o.once.Do(func() { close(o.stopped) })
}

func (o *FileOpening) Start() (_ *Files, err error) {
	c := o.c
	if !o.started.CompareAndSwap(false, true) {
		return nil, failure(CodeWrongState)
	}
	select {
	case <-o.stopped:
		return nil, failure(CodeClosed)
	default:
	}
	defer c.guard(&err)
	if !c.ready() || c.forward != 0 {
		return nil, c.stateError()
	}
	expired := o.stopped
	timer := time.AfterFunc(c.limits.files, o.Cancel)
	defer timer.Stop()
	files, err := wait(c, expired, func() (*Files, error) {
		ch, err := c.open("session", nil, "")
		if err != nil {
			return nil, c.verdict(CodeFilesUnavailable)
		}
		select {
		case <-expired:
			ch.Close()
			return nil, failure(CodeClosed)
		default:
		}
		f := &Files{c: c, closed: make(chan struct{}), over: ch.over}
		if !c.spawn(func() { io.Copy(io.Discard, ch.Stderr()) }) { // it shares the window
			return nil, c.stateError()
		}
		ready := make(chan struct{})
		defer close(ready)
		c.spawn(func() {
			select {
			case <-ready:
			case <-expired:
				ch.Close()
			}
		})
		ok, err := ch.SendRequest("subsystem", true, ssh.Marshal(struct{ Name string }{"sftp"}))
		if err == nil && ok {
			f.client, err = sftp.NewClientPipe(ch, ch, sftp.MaxPacket(blockSize))
		}
		if err != nil || !ok {
			ch.Close()
			return nil, c.verdict(CodeFilesUnavailable)
		}
		c.spawn(func() { f.client.Wait() })
		return f, nil
	})
	if err == failure(CodeClosed) && c.ready() {
		err = failure(CodeFilesUnavailable)
	}
	return files, err
}

// Close gives up every call and transfer in progress, without waiting for the network.
func (f *Files) Close() {
	f.once.Do(func() {
		close(f.closed)
		f.c.spawn(func() { f.client.Close() })
	})
}

func call[T any](f *Files, work func() (T, error)) (value T, err error) {
	defer f.c.guard(&err)
	select {
	case <-f.closed:
		return value, failure(CodeClosed)
	default:
	}
	return wait(f.c, f.closed, func() (T, error) {
		value, err := work()
		if err != nil {
			var none T
			return none, f.classify(err) // nothing comes with an error
		}
		return value, nil
	})
}

// classify keeps the kind of an error and drops the Machine's text.
func (f *Files) classify(err error) error {
	if code, ok := errors.AsType[failure](err); ok {
		return code
	}
	if errors.Is(err, os.ErrNotExist) {
		return failure(CodeMissing)
	}
	if errors.Is(err, os.ErrPermission) {
		return failure(CodePermission)
	}
	if _, ok := errors.AsType[*sftp.StatusError](err); ok {
		return failure(CodeFileFailed)
	}
	if err := f.c.probe(); err != nil {
		return err
	}
	if errors.Is(err, sftp.ErrSSHFxConnectionLost) { // or its answers match no request
		return failure(CodeFilesUnavailable)
	}
	select {
	case <-f.over:
		return failure(CodeFilesUnavailable)
	default:
		return failure(CodeFileFailed)
	}
}

func absolute(name []byte) error {
	if len(name) == 0 || name[0] != '/' {
		return failure(CodeInvalidArgument)
	}
	return nil
}

// at runs work on an absolute path.
func at[T any](f *Files, name []byte, work func(name string) (T, error)) (none T, _ error) {
	if err := absolute(name); err != nil {
		return none, err
	}
	text := string(name)
	return call(f, func() (T, error) { return work(text) })
}

// RealPath asks the Machine for the absolute form of a path. "." is the folder
// where the login starts.
func (f *Files) RealPath(name []byte) ([]byte, error) {
	if len(name) == 0 {
		return nil, failure(CodeInvalidArgument)
	}
	text := string(name)
	return call(f, func() ([]byte, error) {
		real, err := f.client.RealPath(text)
		if err == nil && !path.IsAbs(real) {
			err = failure(CodeFileFailed)
		}
		return []byte(real), err
	})
}

// List reads a whole folder.
func (f *Files) List(name []byte) (*Listing, error) {
	return at(f, name, func(name string) (*Listing, error) {
		infos, err := f.client.ReadDir(name)
		if err != nil {
			return nil, err
		}
		listing := &Listing{make([]*Entry, len(infos))}
		for i, info := range infos {
			listing.entries[i] = &Entry{[]byte(info.Name()), attributes(info)}
		}
		return listing, nil
	})
}

// Stat follows links.
func (f *Files) Stat(name []byte) (*Attributes, error) { return at(f, name, f.stat) }

func (f *Files) stat(name string) (*Attributes, error) {
	info, err := f.client.Stat(name)
	if err != nil {
		return nil, err
	}
	return attributes(info), nil
}

// Lstat describes a link itself.
func (f *Files) Lstat(name []byte) (*Attributes, error) { return at(f, name, f.lstat) }

func (f *Files) lstat(name string) (*Attributes, error) {
	info, err := f.client.Lstat(name)
	if err != nil {
		return nil, err
	}
	return attributes(info), nil
}

// ReadLink returns the target as written in the link.
func (f *Files) ReadLink(name []byte) ([]byte, error) {
	return at(f, name, func(name string) ([]byte, error) {
		target, err := f.client.ReadLink(name)
		if err == nil && target == "" {
			err = failure(CodeFileFailed)
		}
		return []byte(target), err
	})
}

// Resolve follows every link in a path, one component at a time and at most 40
// links, and returns the path of what it names, which must exist. The path is
// never cleaned first: "..", "." and a trailing slash after a file fail as they
// do on the Machine.
func (f *Files) Resolve(name []byte) ([]byte, error) {
	return at(f, name, func(name string) ([]byte, error) {
		current, folder, links := "/", true, 0
		pending := strings.Split(name, "/")
		for len(pending) > 0 {
			if !folder {
				return nil, failure(CodeMissing)
			}
			part := pending[0]
			pending = pending[1:]
			switch part {
			case "", ".":
				continue
			case "..":
				current = path.Dir(current)
				continue
			}
			candidate := path.Join(current, part)
			found, err := f.lstat(candidate)
			if err != nil {
				return nil, err
			}
			if !found.HasMode {
				return nil, failure(CodePermission)
			}
			if found.Kind != KindLink {
				current, folder = candidate, found.Kind == KindFolder
				continue
			}
			if links++; links > maxLinks {
				return nil, failure(CodeTooManyLinks)
			}
			target, err := f.client.ReadLink(candidate)
			if err != nil {
				return nil, err
			}
			if path.IsAbs(target) {
				current = "/"
			}
			pending = append(strings.Split(target, "/"), pending...)
		}
		return []byte(current), nil
	})
}

// regular describes a file and refuses anything else, whose opening could block
// the Machine or act on a device.
func (f *Files) regular(name string) (*Attributes, error) {
	found, err := f.stat(name)
	if err != nil {
		return nil, err
	}
	if !found.HasMode {
		return nil, failure(CodePermission)
	}
	if found.Kind != KindFile {
		return nil, failure(CodeNotFile)
	}
	return found, nil
}

// CheckWritable opens a regular file for writing and closes it, unchanged.
func (f *Files) CheckWritable(name []byte) error {
	_, err := at(f, name, func(name string) (struct{}, error) {
		if _, err := f.regular(name); err != nil {
			return struct{}{}, err
		}
		file, err := f.client.OpenFile(name, os.O_WRONLY)
		if err != nil {
			return struct{}{}, err
		}
		return struct{}{}, file.Close()
	})
	return err
}

// Remove deletes one file or link, never a folder.
func (f *Files) Remove(name []byte) error {
	_, err := at(f, name, func(name string) (struct{}, error) { return struct{}{}, f.client.RemoveFile(name) })
	return err
}

// Staging is a new file, private to the login, that Finish fills.
type Staging struct {
	f    *Files
	file *sftp.File
	once sync.Once
}

// CreateStaging creates a file that must not exist, with mode 0600 in the request.
func (f *Files) CreateStaging(name []byte) (*Staging, error) {
	return at(f, name, func(name string) (*Staging, error) {
		file, err := f.client.OpenFileMode(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		if err != nil {
			return nil, err
		}
		return &Staging{f: f, file: file}, nil
	})
}

// Finish sets the group, writes the content, sets the mode and closes the file.
// It returns the attributes read just before closing. All of it uses the handle
// from the creation, and the group is confirmed before any content is sent. It
// works once. After an error the file remains, for Files.Remove.
func (s *Staging) Finish(content []byte, group int64, mode int32) (*Attributes, error) {
	if group < 0 || group > math.MaxUint32 || mode < 0 || mode > 07777 {
		return nil, failure(CodeInvalidArgument)
	}
	content = bytes.Clone(content) // the transfer may outlive a cancelled call
	found, err := (*Attributes)(nil), error(failure(CodeWrongState))
	s.once.Do(func() {
		found, err = call(s.f, func() (*Attributes, error) {
			found, err := s.fill(content, group, mode)
			if closing := s.file.Close(); err == nil {
				err = closing
			}
			return found, err
		})
	})
	return found, err
}

func (s *Staging) stat() (*Attributes, error) {
	info, err := s.file.Stat()
	if err != nil {
		return nil, err
	}
	found := attributes(info)
	if !found.HasOwner || !found.HasMode {
		return nil, failure(CodePermission)
	}
	return found, nil
}

func (s *Staging) fill(content []byte, group int64, mode int32) (*Attributes, error) {
	created, err := s.stat()
	if err != nil {
		return nil, err
	}
	if created.Group != group {
		if err := s.file.Chown(int(created.User), int(group)); err != nil {
			return nil, err
		}
		changed, err := s.stat()
		if err != nil {
			return nil, err
		}
		if changed.Group != group {
			return nil, failure(CodePermission)
		}
	}
	if err := s.write(content); err != nil {
		return nil, err
	}
	// FileMode keeps set-user-ID, set-group-ID and sticky apart from the other bits.
	bits := fs.FileMode(mode & 0777)
	for bit, special := range map[int32]fs.FileMode{04000: fs.ModeSetuid, 02000: fs.ModeSetgid, 01000: fs.ModeSticky} {
		if mode&bit != 0 {
			bits |= special
		}
	}
	if err := s.file.Chmod(bits); err != nil {
		return nil, err
	}
	finished, err := s.stat()
	if err != nil {
		return nil, err
	}
	if !finished.HasTime || !finished.HasSize || finished.Size != int64(len(content)) {
		return nil, failure(CodeFileFailed)
	}
	return finished, nil
}

// write keeps a window of blocks in flight and returns after all of them.
func (s *Staging) write(content []byte) error {
	slots := make(chan struct{}, window)
	failed := make(chan error, 1)
	var writes sync.WaitGroup
	for offset := 0; offset < len(content) && len(failed) == 0; offset += blockSize {
		slots <- struct{}{}
		writes.Go(func() {
			defer func() { <-slots }()
			defer s.f.c.guard(new(error))
			block := content[offset:min(offset+blockSize, len(content))]
			n, err := s.file.WriteAt(block, int64(offset))
			if err == nil && n != len(block) {
				err = failure(CodeFileFailed)
			}
			if err != nil {
				select {
				case failed <- err:
				default:
				}
			}
		})
	}
	writes.Wait()
	select {
	case err := <-failed:
		return err
	default:
		return nil
	}
}

// Close abandons a file that was not finished. The file remains.
func (s *Staging) Close() {
	defer s.f.c.guard(new(error))
	s.once.Do(func() {
		if !s.f.c.spawn(func() { s.file.Close() }) {
			s.file.Close() // the socket is closed, so this is short and only forgets the handle
		}
	})
}

// Piece is up to 32 KiB of a download. The last one has Ended and may have Data.
type Piece struct {
	Data  []byte
	Ended bool
}

// Download reads one file in order. One reader at a time.
type Download struct {
	Attributes *Attributes // from the open file

	f      *Files
	file   *sftp.File
	open   context.Context // done after Close
	stop   context.CancelFunc
	blocks chan chan block // in the order of the file, closed after the last
}

// block is the answer to one block: full, or with the reason why it is not. The
// reason io.EOF is the end that the Machine declared, right after data.
type block struct {
	data []byte
	err  error
}

// OpenDownload opens a regular file and starts reading ahead.
func (f *Files) OpenDownload(name []byte) (*Download, error) {
	return at(f, name, func(name string) (*Download, error) {
		if _, err := f.regular(name); err != nil {
			return nil, err
		}
		file, err := f.client.Open(name)
		if err != nil {
			return nil, err
		}
		info, err := file.Stat()
		if err != nil {
			file.Close()
			return nil, err
		}
		d := &Download{Attributes: attributes(info), f: f, file: file, blocks: make(chan chan block, window-1)}
		d.open, d.stop = context.WithCancel(context.Background())
		if !f.c.spawn(d.read) {
			file.Close() // the connection just ended, so this is short and only forgets the handle
			return nil, f.c.stateError()
		}
		return d, nil
	})
}

// read asks for blocks ahead of the reader. Past the reported size it asks for
// one at a time, so a small file costs few useless requests. Wherever the end
// comes, it asks for at least one block after it, which must be empty: see complete.
// After Close nothing here waits for the Machine, except a request still being
// written and those that wait for their turn to write: each keeps its block.
func (d *Download) read() {
	var reads sync.WaitGroup
	defer func() {
		close(d.blocks)
		if d.open.Err() != nil {
			d.free() // what came after Close did it
		}
		reads.Wait()
		d.file.CloseContext(d.open)
	}()
	var ended atomic.Bool
	last := false // the end was known before the newest request
	previous := make(chan struct{})
	close(previous)
	for offset := int64(0); ; offset += blockSize {
		if !d.Attributes.HasSize || offset > d.Attributes.Size {
			<-previous // ends with the download or the connection at the latest
		}
		if last {
			return
		}
		last = ended.Load()
		result := make(chan block, 1)
		select {
		case <-d.open.Done():
			return
		case <-d.f.closed:
			return
		case <-d.f.c.done:
			return
		case d.blocks <- result:
		}
		done := make(chan struct{})
		previous = done
		reads.Go(func() {
			defer close(done)
			defer d.f.c.guard(new(error))
			data := make([]byte, blockSize)
			// It asks again after a short reply until the block is full.
			n, err := d.file.ReadAtContext(d.open, data, offset)
			if err == nil && n != blockSize {
				err = failure(CodeFileFailed)
			}
			if err != nil {
				ended.Store(true)
			}
			result <- block{data[:n], err}
		})
	}
}

// Next waits for the next bytes of the file.
func (d *Download) Next() (_ *Piece, err error) {
	defer d.f.c.guard(&err)
	select {
	case <-d.open.Done():
		return nil, failure(CodeClosed)
	default:
	}
	next, more, err := d.take()
	if err != nil {
		d.Close()
		return nil, err
	}
	if !more { // no block said how the file ends
		next.err = failure(CodeFileFailed)
	}
	if next.err == nil {
		return &Piece{Data: next.data}, nil
	}
	defer d.Close()
	if next.err == io.EOF {
		next.err = d.complete()
	}
	if next.err != nil {
		return nil, d.f.classify(next.err)
	}
	return &Piece{next.data, true}, nil
}

// complete confirms the end that a block declared. Every block asked for after it
// must be an end too, and empty: bytes there mean that some are missing before.
func (d *Download) complete() error {
	for {
		next, more, err := d.take()
		switch {
		case err != nil || !more:
			return err
		case len(next.data) > 0: // whatever stopped this block
			return failure(CodeFileFailed)
		case next.err != nil && next.err != io.EOF:
			return next.err
		}
	}
}

// take waits for the next block, in the order of the file. More is false after
// the last one.
func (d *Download) take() (next block, more bool, err error) {
	var result chan block
	select {
	case result, more = <-d.blocks:
		if !more {
			return next, false, d.gone()
		}
	case <-d.open.Done():
	case <-d.f.closed:
	case <-d.f.c.done:
	}
	select {
	case next = <-result:
		return next, true, nil
	case <-d.open.Done():
	case <-d.f.closed:
	case <-d.f.c.done:
	}
	return next, false, d.gone()
}

// gone is why nobody waits for this download any more, if so.
func (d *Download) gone() error {
	select {
	case <-d.open.Done():
		return failure(CodeClosed)
	case <-d.f.closed:
		return failure(CodeClosed)
	case <-d.f.c.done:
		return failure(d.f.c.End())
	default:
		return nil
	}
}

// Close stops the download without waiting for the network. After the last piece
// or an error it is already closed.
func (d *Download) Close() {
	d.stop() // the reads in progress end at once
	d.free()
}

// free lets go of the blocks already here, even if the caller keeps the Download
// and the connection has ended. It never waits. A block that read queues later is
// for read to free.
func (d *Download) free() {
	for {
		select {
		case _, more := <-d.blocks:
			if !more {
				return
			}
		default:
			return
		}
	}
}

func attributes(info fs.FileInfo) *Attributes {
	raw := info.Sys().(*sftp.FileStat)
	a := &Attributes{Kind: KindOther}
	if a.HasMode = raw.Flags&4 != 0; a.HasMode {
		a.Mode = int32(raw.Mode & 07777)
		switch raw.Mode & 0170000 {
		case 0100000:
			a.Kind = KindFile
		case 0040000:
			a.Kind = KindFolder
		case 0120000:
			a.Kind = KindLink
		}
	}
	if a.HasSize = raw.Flags&1 != 0 && raw.Size <= math.MaxInt64; a.HasSize {
		a.Size = int64(raw.Size)
	}
	if a.HasOwner = raw.Flags&2 != 0; a.HasOwner {
		a.User, a.Group = int64(raw.UID), int64(raw.GID)
	}
	if a.HasTime = raw.Flags&8 != 0; a.HasTime {
		a.Modified = int64(raw.Mtime)
	}
	return a
}
