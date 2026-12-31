package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"io"
	"io/fs"
	"math/rand/v2"
	"path"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"

	"github.com/pkg/sftp"
)

const examples = home + "/Exemplos"
const stagingPrefix = ".tailterm-save-"

var workspaceFiles = struct {
	sync.Mutex
	entries map[string]item
}{
	entries: exampleEntries(),
}

func exampleEntries() map[string]item {
	var pngBytes bytes.Buffer
	raster := image.NewRGBA(image.Rect(0, 0, 320, 320))
	pixels := rand.New(rand.NewPCG(21, 22))
	for y := 0; y < 320; y++ {
		for x := 0; x < 320; x++ {
			colorBits := pixels.Uint32()
			raster.SetRGBA(x, y, color.RGBA{byte(colorBits >> 24), byte(colorBits >> 16), byte(colorBits >> 8), 255})
		}
	}
	if err := png.Encode(&pngBytes, raster); err != nil {
		panic(err)
	}
	fixtures := []item{
		{examples, fs.ModeDir | 0755, ""},
		{examples + "/Guia.md", 0644, "# Guia da Máquina\n\n![Paisagem](Paisagem.png)\n\nUm trecho de exemplo.\n"},
		{examples + "/Notas.txt", 0644, "Texto de exemplo.\n"},
		{examples + "/Publicar.txt", 0644, "Texto para publicar.\n"},
		{examples + "/Atalho", alias, "Notas.txt"},
		{examples + "/Conflito.txt", 0644, "Texto na Máquina.\n"},
		{examples + "/Interromper.txt", 0644, "Texto antes da queda.\n"},
		{examples + "/Paisagem.png", 0444, pngBytes.String()},
		{examples + "/Queda.png", 0444, pngBytes.String()},
		{examples + "/Guia.pdf", 0444, examplePDF()},
		{examples + "/Dados.bin", 0444, "Dados de exemplo."},
		{examples + "/Envio", fs.ModeDir | 0755, ""},
		{examples + "/Envio/Notas.txt", 0644, strings.Repeat("linha de exemplo\n", 2500)},
		{examples + "/Ocupada", fs.ModeDir | 0755, ""},
		{examples + "/Ocupada/Notas.txt", 0644, "Texto com trava.\n"},
		{examples + "/Ocupada/" + stagingPrefix + "lock", 0600, ""},
	}
	result := make(map[string]item, len(fixtures))
	for _, file := range fixtures {
		result[file.name] = file
	}
	return result
}

// The one-page PDF is generated in memory from invented text and geometry.
func examplePDF() string {
	content := "BT /F1 14 Tf 40 95 Td (Guia de exemplo) Tj ET\n"
	objects := []string{
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 250 140] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
		fmt.Sprintf("<< /Length %d >>\nstream\n%sendstream", len(content), content),
	}
	var out strings.Builder
	out.WriteString("%PDF-1.4\n")
	var offsets []int
	for n, object := range objects {
		offsets = append(offsets, out.Len())
		fmt.Fprintf(&out, "%d 0 obj\n%s\nendobj\n", n+1, object)
	}
	index := out.Len()
	fmt.Fprintf(&out, "xref\n0 %d\n0000000000 65535 f \n", len(objects)+1)
	for _, offset := range offsets {
		fmt.Fprintf(&out, "%010d 00000 n \n", offset)
	}
	fmt.Fprintf(&out, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects)+1, index)
	return out.String()
}

func inExamples(name string) bool { return strings.HasPrefix(name, examples+"/") }

func workspaceEntry(name string) (item, bool) {
	workspaceFiles.Lock()
	defer workspaceFiles.Unlock()
	entry, ok := workspaceFiles.entries[name]
	return entry, ok
}

func workspaceChildren(folder string) []fs.FileInfo {
	workspaceFiles.Lock()
	defer workspaceFiles.Unlock()
	var result []fs.FileInfo
	for name, child := range workspaceFiles.entries {
		if path.Dir(name) == folder {
			result = append(result, child)
		}
	}
	return result
}

type workspaceWriter struct {
	name string
	drop func() error
}

var interruptedStaging atomic.Bool

func (writer workspaceWriter) WriteAt(data []byte, offset int64) (int, error) {
	if offset < 0 || offset > 1<<20 || int64(len(data)) > 1<<20-offset {
		return 0, fs.ErrInvalid
	}
	workspaceFiles.Lock()
	file, ok := workspaceFiles.entries[writer.name]
	if !ok {
		workspaceFiles.Unlock()
		return 0, fs.ErrNotExist
	}
	if len(file.data) > 0 && path.Dir(writer.name) == examples+"/Envio" && !interruptedStaging.Swap(true) {
		workspaceFiles.Unlock()
		_ = writer.drop()
		return 0, fs.ErrClosed
	}
	defer workspaceFiles.Unlock()
	result := []byte(file.data)
	end := int(offset) + len(data)
	if end > len(result) {
		result = append(result, make([]byte, end-len(result))...)
	}
	copy(result[int(offset):], data)
	file.data = string(result)
	workspaceFiles.entries[writer.name] = file
	return len(data), nil
}

func (f files) Filewrite(request *sftp.Request) (io.WriterAt, error) {
	name := request.Filepath
	if !inExamples(name) {
		return nil, sftp.ErrSSHFxPermissionDenied
	}
	flags := request.Pflags()
	workspaceFiles.Lock()
	defer workspaceFiles.Unlock()
	entry, exists := workspaceFiles.entries[name]
	if !exists {
		parent, ok := workspaceFiles.entries[path.Dir(name)]
		if !ok || !parent.IsDir() || !flags.Creat || !flags.Excl ||
			!strings.HasPrefix(path.Base(name), stagingPrefix) || path.Base(name) == stagingPrefix+"lock" {
			return nil, sftp.ErrSSHFxPermissionDenied
		}
		workspaceFiles.entries[name] = item{name, 0600, ""}
	} else if flags.Excl || flags.Trunc || !entry.mode.IsRegular() || entry.mode&0200 == 0 {
		return nil, sftp.ErrSSHFxPermissionDenied
	}
	return workspaceWriter{name, f.drop}, nil
}

func (files) Filecmd(request *sftp.Request) error {
	name := request.Filepath
	if !inExamples(name) || !strings.HasPrefix(path.Base(name), stagingPrefix) ||
		path.Base(name) == stagingPrefix+"lock" {
		return sftp.ErrSSHFxPermissionDenied
	}
	workspaceFiles.Lock()
	defer workspaceFiles.Unlock()
	file, exists := workspaceFiles.entries[name]
	if !exists {
		return fs.ErrNotExist
	}
	switch request.Method {
	case "Remove":
		delete(workspaceFiles.entries, name)
	case "Setstat":
		flags, attrs := request.AttrFlags(), request.Attributes()
		if flags.Permissions {
			file.mode = fs.FileMode(attrs.Mode) & 0777
		}
		workspaceFiles.entries[name] = file
	default:
		return sftp.ErrSSHFxPermissionDenied
	}
	return nil
}

type droppedDownload struct {
	reader *strings.Reader
	drop   func() error
}

var interruptedDownload atomic.Bool

func (d droppedDownload) ReadAt(buf []byte, offset int64) (int, error) {
	if offset > 0 && !interruptedDownload.Swap(true) {
		_ = d.drop()
		return 0, fs.ErrClosed
	}
	return d.reader.ReadAt(buf, offset)
}

// The test server interprets just the save request's argument line. It never
// executes any SSH command, nor grants access to the host filesystem.
func publishExample(command string) (status uint32, drop bool, recognized bool) {
	line, _, _ := strings.Cut(command, "\n")
	if !strings.HasPrefix(line, "set -- ") {
		return 0, false, false
	}
	quoted := strings.Fields(strings.TrimPrefix(line, "set -- "))
	if len(quoted) != 8 {
		return 0, false, false
	}
	args := make([]string, len(quoted))
	for i, value := range quoted {
		if len(value) < 2 || value[0] != '\'' || value[len(value)-1] != '\'' {
			return 0, false, false
		}
		args[i] = value[1 : len(value)-1]
	}
	tmp, original, lock := args[0], args[1], args[2]
	if !inExamples(original) || lock != path.Join(path.Dir(original), stagingPrefix+"lock") ||
		path.Dir(tmp) != path.Dir(original) || !strings.HasPrefix(path.Base(tmp), stagingPrefix) || tmp == lock {
		return 0, false, false
	}
	workspaceFiles.Lock()
	defer workspaceFiles.Unlock()
	if _, held := workspaceFiles.entries[lock]; held {
		return 43, false, true
	}
	prior, ok := workspaceFiles.entries[original]
	if !ok {
		return 42, false, true
	}
	staged, ok := workspaceFiles.entries[tmp]
	if !ok || !prior.mode.IsRegular() || prior.mode&0200 == 0 || staged.mode != prior.mode {
		return 41, false, true
	}
	if path.Base(original) == "Conflito.txt" && prior.data == "Texto na Máquina.\n" {
		prior.data = "Outro texto na Máquina.\n"
		workspaceFiles.entries[original] = prior
	}
	sum := sha256.Sum256([]byte(prior.data))
	if args[7] != "" && (args[5] != strconv.Itoa(len(prior.data)) || args[7] != hex.EncodeToString(sum[:])) {
		return 40, false, true
	}
	staged.name = original
	workspaceFiles.entries[original] = staged
	delete(workspaceFiles.entries, tmp)
	return 0, path.Base(original) == "Interromper.txt" && prior.data == "Texto antes da queda.\n", true
}
