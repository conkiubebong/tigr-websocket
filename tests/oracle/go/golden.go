package main

// golden-pmd: capture the wire bytes gorilla/websocket writes for a list of messages with permessage-deflate
// negotiated (written to the file given by -addr). gorilla always answers "server_no_context_takeover;
// client_no_context_takeover". Line format:
//
//	EXT <Sec-WebSocket-Extensions of the handshake response>
//	MSG <T|B> <plain bytes in hex, "-" when empty> <frame hex>,<frame hex>,...   (one line per message, frames as on the wire)

import (
	"bufio"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"

	"github.com/gorilla/websocket"
)

type goldenMsg struct {
	binary bool
	data   []byte
}

func goldenMessages() []goldenMsg {
	return []goldenMsg{
		{false, []byte("hello")},
		{false, []byte("")},
		{true, []byte{}},
		{false, []byte("Hello, \u4e16\u754c! \U0001F30D")},
		{false, []byte(strings.Repeat("abc", 100))},
		{true, genPattern(1000, 5)},
		{true, genBin(5000)},
		{false, []byte("the quick brown fox jumps over the lazy dog, the quick brown fox jumps over the lazy dog")},
		{false, []byte("the quick brown fox jumps over the lazy dog, the quick brown fox jumps over the lazy dog")},
		{true, genPattern(30000, 9)},
		{false, []byte(genText(2000))},
		{true, genBin(20000)},
		{false, []byte("last")},
	}
}

func hexOrDash(b []byte) string {
	if len(b) == 0 {
		return "-"
	}
	return hex.EncodeToString(b)
}

func goldenPMD(out string) {
	msgs := goldenMessages()
	up := websocket.Upgrader{EnableCompression: true, WriteBufferSize: 4096, CheckOrigin: func(r *http.Request) bool { return true }}
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		c.EnableWriteCompression(true)
		for _, m := range msgs {
			mt := websocket.TextMessage
			if m.binary {
				mt = websocket.BinaryMessage
			}
			c.WriteMessage(mt, m.data)
		}
		c.Close()
	}))
	conn, err := net.Dial("tcp", ln.Addr().String())
	if err != nil {
		panic(err)
	}
	fmt.Fprintf(conn, "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Extensions: permessage-deflate; client_max_window_bits\r\n\r\n")
	br := bufio.NewReader(conn)
	ext := ""
	for {
		line, err := br.ReadString('\n')
		if err != nil {
			panic(err)
		}
		if strings.HasPrefix(strings.ToLower(line), "sec-websocket-extensions:") {
			ext = strings.TrimSpace(line[len("sec-websocket-extensions:"):])
		}
		if line == "\r\n" {
			break
		}
	}
	var sb strings.Builder
	sb.WriteString("EXT " + ext + "\n")
	for _, m := range msgs {
		var frames []string
		for {
			h := make([]byte, 2)
			if _, err := io.ReadFull(br, h); err != nil {
				panic(err)
			}
			n := int(h[1] & 127)
			hdr := h
			if n == 126 {
				e := make([]byte, 2)
				io.ReadFull(br, e)
				hdr = append(hdr, e...)
				n = int(e[0])<<8 | int(e[1])
			} else if n == 127 {
				e := make([]byte, 8)
				io.ReadFull(br, e)
				hdr = append(hdr, e...)
				n = 0
				for _, b := range e {
					n = n<<8 | int(b)
				}
			}
			p := make([]byte, n)
			io.ReadFull(br, p)
			frames = append(frames, hex.EncodeToString(append(hdr, p...)))
			if h[0]&0x80 != 0 {
				break
			}
		}
		kind := "T"
		if m.binary {
			kind = "B"
		}
		sb.WriteString("MSG " + kind + " " + hexOrDash(m.data) + " " + strings.Join(frames, ",") + "\n")
	}
	if err := os.WriteFile(out, []byte(sb.String()), 0o644); err != nil {
		panic(err)
	}
	fmt.Println("wrote " + out)
}
