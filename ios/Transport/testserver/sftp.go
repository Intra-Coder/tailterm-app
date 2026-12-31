package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"io/fs"
	"path"
	"strings"
	"sync/atomic"
	"time"

	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
)

// This server has no local filesystem backend. Even the directory metadata
// comes from the same immutable, invented tree.
const home = "/demo"
const directory = fs.ModeDir | 0555
const alias = fs.ModeSymlink | 0777

type item struct {
	name string
	mode fs.FileMode
	data string
}

func (i item) Name() string       { return path.Base(i.name) }
func (i item) Size() int64        { return int64(len(i.data)) }
func (i item) Mode() fs.FileMode  { return i.mode }
func (i item) ModTime() time.Time { return time.Unix(1760000000, 0) }
func (i item) IsDir() bool        { return i.mode.IsDir() }
func (i item) Sys() any           { return nil }
func (i item) Uid() uint32        { return 1000 }
func (i item) Gid() uint32        { return 1000 }

var tree = []item{
	{"/", directory, ""},
	{home, directory, ""},
	{"/demo/Documentos", directory, ""},
	{"/demo/Documentos/Projetos", directory, ""},
	{"/demo/Documentos/Projetos/Notas.txt", 0444, "Notas de exemplo.\n"},
	{"/demo/Links", directory, ""},
	{"/demo/Links/Atalho", alias, "../Documentos"},
	{"/demo/Links/Ausente", alias, "Outros"},
	{"/demo/Links/Circular", alias, "Circular"},
	{"/demo/Links/Notas", alias, "/demo/Documentos/Projetos/Notas.txt"},
	{"/demo/Reservada", directory, ""},
	{"/demo/Vazia", directory, ""},
	{"/demo/Ocultos", directory, ""},
	{"/demo/Ocultos/.segredo", 0444, "exemplo"},
	{"/demo/.rascunho", 0444, "exemplo"},
	{"/demo/Interrompida", directory, ""},
	{"/demo/Interrompida/Completo.txt", 0444, "exemplo"},
	{"/interromper", directory, ""},
	{"/interromper/a", alias, heldTarget},
	{"/interromper/b", alias, heldTarget},
}

func init() {
	// Enough to scroll even on the tallest iPad.
	for n := 1; n <= 36; n++ {
		tree = append(tree, item{fmt.Sprintf("/demo/Documentos/Registro %02d.txt", n), 0444, "exemplo"})
	}
}

type files struct{ drop func() error }

func serveFiles(ch ssh.Channel, drop func() error) {
	f := files{drop}
	server := sftp.NewRequestServer(&linkReplies{Channel: ch}, sftp.Handlers{
		FileGet: f, FileList: f, FileCmd: f, FilePut: f,
	}, sftp.WithStartDirectory(home))
	defer server.Close()
	server.Serve()
}

func (files) RealPath(name string) (string, error) {
	if path.IsAbs(name) {
		return path.Clean(name), nil
	}
	return path.Join(home, name), nil
}
func lookup(name string) (item, error) {
	if file, ok := workspaceEntry(name); ok {
		return file, nil
	}
	for _, i := range tree {
		if i.name == name {
			return i, nil
		}
	}
	return item{}, fs.ErrNotExist
}
func (f files) Fileread(r *sftp.Request) (io.ReaderAt, error) {
	i, err := lookup(r.Filepath)
	if err != nil {
		return nil, err
	}
	if !i.mode.IsRegular() {
		return nil, sftp.ErrSSHFxPermissionDenied
	}
	reader := strings.NewReader(i.data)
	if i.name == examples+"/Queda.png" {
		return droppedDownload{reader, f.drop}, nil
	}
	return reader, nil
}
func (files) Readlink(name string) (string, error) {
	i, err := lookup(name)
	if err != nil {
		return "", err
	}
	if i.mode != alias {
		return "", fs.ErrInvalid
	}
	return i.data, nil
}

type entries struct {
	rows      []fs.FileInfo
	interrupt func() error
}

func (e entries) ListAt(dst []fs.FileInfo, offset int64) (int, error) {
	if offset >= int64(len(e.rows)) {
		if e.interrupt != nil {
			e.interrupt()
			return 0, fs.ErrClosed
		}
		return 0, io.EOF
	}
	return copy(dst, e.rows[offset:]), nil
}

// One server per simulator. Only the first listing of this folder drops
// SSH, after a real NAME packet and before EOF. A new login can retry.
var interrupted atomic.Bool

func (f files) Filelist(r *sftp.Request) (sftp.ListerAt, error) {
	i, err := lookup(r.Filepath)
	if err != nil {
		return nil, err
	}
	if r.Method == "Stat" {
		return entries{rows: []fs.FileInfo{i}}, nil
	}
	if r.Method != "List" || !i.IsDir() {
		return nil, fs.ErrInvalid
	}
	if i.name == "/demo/Reservada" {
		return nil, sftp.ErrSSHFxPermissionDenied
	}
	if i.name == "/demo/Interrompida" && !interrupted.Swap(true) {
		return entries{[]fs.FileInfo{item{"Parcial.txt", 0444, ""}}, f.drop}, nil
	}
	result := entries{rows: workspaceChildren(i.name)}
	for _, child := range tree {
		if child.name != i.name && path.Dir(child.name) == i.name {
			result.rows = append(result.rows, child)
		}
	}
	return result, nil
}

// pkg/sftp processes READLINK serially. Hold its first answer, allowing
// other requests (including LSTAT) through. End just the SFTP channel when
// both READLINKs are outstanding. No sleep and no reliance on request order.
const heldTarget = "aguardar-segunda-leitura"

type linkReplies struct {
	ssh.Channel
	pending []byte
	held    int
}

func (c *linkReplies) Write(b []byte) (int, error) {
	// The packet manager serializes writes but can split header and payload.
	c.pending = append(c.pending, b...)
	for len(c.pending) >= 4 {
		n := 4 + int(binary.BigEndian.Uint32(c.pending))
		if len(c.pending) < n {
			break
		}
		packet := c.pending[:n]
		c.pending = c.pending[n:]
		if bytes.Contains(packet, []byte(heldTarget)) {
			c.held++
			if c.held == 2 {
				c.Channel.Close()
			}
			continue
		}
		if _, err := c.Channel.Write(packet); err != nil {
			return 0, err
		}
	}
	return len(b), nil
}
