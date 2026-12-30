package main

import (
	"bufio"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"strings"
	"sync"
	"unicode/utf8"

	"golang.org/x/crypto/ssh"
)

const prompt = "\x1b[32mdemo\x1b[0m:~$ "

// words is an invented shell with a handful of words. No command ever runs on this computer.
func words(conn net.Conn, ch ssh.Channel, requests <-chan *ssh.Request, server *ssh.ServerConn) {
	var mu sync.Mutex
	var term, colour string
	var columns, rows uint32
	about := func() string {
		mu.Lock()
		defer mu.Unlock()
		return fmt.Sprintf("%s %s %dx%d", term, colour, columns, rows)
	}
	for r := range requests {
		mu.Lock()
		switch r.Type {
		case "pty-req":
			if size, rest, ok := text(r.Payload); ok && len(rest) >= 8 {
				term = size
				columns, rows = binary.BigEndian.Uint32(rest), binary.BigEndian.Uint32(rest[4:])
			}
		case "env":
			if name, rest, ok := text(r.Payload); ok && name == "COLORTERM" {
				colour, _, _ = text(rest)
			}
		case "window-change":
			if len(r.Payload) >= 8 {
				columns, rows = binary.BigEndian.Uint32(r.Payload), binary.BigEndian.Uint32(r.Payload[4:])
			}
		}
		mu.Unlock()
		switch r.Type {
		case "pty-req", "env", "window-change":
			r.Reply(true, nil)
		case "subsystem":
			if fileRequest(r, ch, requests, server) {
				return
			}
		case "exec":
			if publicationRequest(r, ch, server) {
				return
			}
		case "shell":
			r.Reply(true, nil)
			go shell(conn, ch, about)
		default:
			r.Reply(false, nil)
		}
	}
}

// text reads one length-prefixed string of SSH.
func text(b []byte) (value string, rest []byte, ok bool) {
	if len(b) < 4 || uint64(len(b)-4) < uint64(binary.BigEndian.Uint32(b)) {
		return "", nil, false
	}
	n := binary.BigEndian.Uint32(b)
	return string(b[4 : 4+n]), b[4+n:], true
}

func shell(conn net.Conn, ch ssh.Channel, about func() string) {
	defer ch.Close()
	say := func(s string) { io.WriteString(ch, s) }
	say("\x1b[?2004h" + prompt)
	in := bufio.NewReader(ch)
	line := ""
	for {
		c, _, err := in.ReadRune()
		if err != nil {
			return
		}
		switch {
		case c == '\r':
			say("\r\n")
			word, argument, _ := strings.Cut(strings.TrimSpace(line), " ")
			line = ""
			switch word {
			case "":
			case "ola":
				say("Olá do servidor de teste.\r\n\x1b[1;34mazul\x1b[0m \x1b[33mamarelo\x1b[0m \x1b[38;2;224;108;117mvermelho\x1b[0m \x1b[7minverso\x1b[0m ┌─┐ 日本\r\n")
			case "linhas":
				var all strings.Builder
				for n := 1; n <= 200; n++ {
					fmt.Fprintf(&all, "linha %03d\r\n", n)
				}
				say(all.String())
			case "aviso":
				io.WriteString(ch.Stderr(), "aviso: disco quase cheio\r\n")
			case "tamanho":
				say(about() + "\r\n")
			case "copiar":
				say("\x1b]52;c;" + base64.StdEncoding.EncodeToString([]byte("texto da máquina")) + "\a")
			case "ler": // asks for the clipboard, and says what came back until the next Enter
				say("\x1b]52;c;?\a")
			case "sair":
				var status uint32
				fmt.Sscan(argument, &status)
				say("última saída\r\n")
				io.WriteString(ch.Stderr(), "último erro\r\n")
				ch.SendRequest("exit-status", false, binary.BigEndian.AppendUint32(nil, status))
				return
			case "cair":
				say("a rede vai cair\r\n")
				conn.Close()
				return
			default:
				say(word + ": comando não encontrado\r\n")
			}
			say(prompt)
		case c == 3:
			line = ""
			say("^C\r\n" + prompt)
		case c == 127:
			if line != "" {
				_, n := utf8.DecodeLastRuneInString(line)
				line = line[:len(line)-n]
				say("\b \b")
			}
		case c == 27:
			if pasted, ok := paste(in); ok {
				say(fmt.Sprintf("[colado: %d linhas]\r\n", strings.Count(pasted, "\r")+1) + strings.ReplaceAll(pasted, "\r", "\r\n") + "\r\n" + prompt)
				line = ""
			}
		case c >= 32:
			line += string(c)
			say(string(c))
		}
	}
}

// paste reads what follows an escape. Only a bracketed paste is kept.
func paste(in *bufio.Reader) (string, bool) {
	sequence := ""
	for {
		c, err := in.ReadByte()
		if err != nil {
			return "", false
		}
		sequence += string(rune(c))
		if sequence != "[" && c >= 64 {
			break
		}
	}
	if sequence != "[200~" {
		return "", false
	}
	var all strings.Builder
	for !strings.HasSuffix(all.String(), "\x1b[201~") {
		c, err := in.ReadByte()
		if err != nil {
			return "", false
		}
		all.WriteByte(c)
	}
	return strings.TrimSuffix(all.String(), "\x1b[201~"), true
}
