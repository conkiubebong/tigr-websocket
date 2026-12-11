// Golden vector generator for gorilla/websocket (v1.5.3): frame encodings written by a
// gorilla server (unmasked) and client (masked, random key), and read decisions of a gorilla server.
// Usage: go run . <decode_cases.txt>
package main

import (
	"bufio"
	"bytes"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

func fnv(b []byte) uint32 {
	h := uint32(2166136261)
	for _, x := range b {
		h ^= uint32(x)
		h *= 16777619
	}
	return h
}

func payload(op int, n int) []byte {
	p := make([]byte, n)
	for i := range p {
		if op == websocket.TextMessage {
			p[i] = byte('a' + i%26)
		} else {
			p[i] = byte((i*7 + 3) & 255)
		}
	}
	return p
}

type enc struct {
	name string
	op   int
	p    []byte
}

func cases() []enc {
	var out []enc
	for _, o := range []struct {
		op    int
		label string
	}{{websocket.TextMessage, "text"}, {websocket.BinaryMessage, "binary"}} {
		for _, n := range []int{0, 1, 5, 125, 126, 127, 65535, 65536} {
			out = append(out, enc{fmt.Sprintf("%s_%d", o.label, n), o.op, payload(o.op, n)})
		}
	}
	out = append(out,
		enc{"ping_0", websocket.PingMessage, nil},
		enc{"ping_5", websocket.PingMessage, payload(2, 5)},
		enc{"ping_125", websocket.PingMessage, payload(2, 125)},
		enc{"pong_125", websocket.PongMessage, payload(2, 125)},
		enc{"close_empty", websocket.CloseMessage, nil},
		enc{"close_1000_bye", websocket.CloseMessage, websocket.FormatCloseMessage(1000, "bye")},
	)
	return out
}

func readUntilBlank(r *bufio.Reader) (string, error) {
	var sb strings.Builder
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			return sb.String(), err
		}
		sb.WriteString(line)
		if line == "\r\n" {
			return sb.String(), nil
		}
	}
}

const guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

// rawServer accepts one TCP connection, completes the handshake by hand and returns every byte the client sends.
func rawServer(ln net.Listener, result chan []byte) {
	c, err := ln.Accept()
	if err != nil {
		result <- nil
		return
	}
	defer c.Close()
	r := bufio.NewReader(c)
	req, _ := readUntilBlank(r)
	key := ""
	for _, l := range strings.Split(req, "\r\n") {
		if strings.HasPrefix(strings.ToLower(l), "sec-websocket-key:") {
			key = strings.TrimSpace(l[len("sec-websocket-key:"):])
		}
	}
	sum := sha1.Sum([]byte(key + guid))
	fmt.Fprintf(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n", base64.StdEncoding.EncodeToString(sum[:]))
	data, _ := io.ReadAll(r)
	result <- data
}

func clientWire(e enc) []byte {
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	defer ln.Close()
	res := make(chan []byte, 1)
	go rawServer(ln, res)
	conn, _, err := websocket.DefaultDialer.Dial("ws://"+ln.Addr().String()+"/", nil)
	if err != nil {
		panic(err)
	}
	if e.op >= 8 {
		conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
		err = conn.WriteControl(e.op, e.p, time.Now().Add(5*time.Second))
	} else {
		err = conn.WriteMessage(e.op, e.p)
	}
	if err != nil {
		panic(err)
	}
	conn.NetConn().Close()
	return <-res
}

func serverWire(e enc) []byte {
	up := websocket.Upgrader{}
	ln, _ := net.Listen("tcp", "127.0.0.1:0")
	defer ln.Close()
	done := make(chan bool, 1)
	go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		if e.op >= 8 {
			c.WriteControl(e.op, e.p, time.Now().Add(5*time.Second))
		} else {
			c.WriteMessage(e.op, e.p)
		}
		c.NetConn().Close()
		done <- true
	}))
	c, _ := net.Dial("tcp", ln.Addr().String())
	fmt.Fprintf(c, "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
	r := bufio.NewReader(c)
	readUntilBlank(r)
	data, _ := io.ReadAll(r)
	c.Close()
	<-done
	return data
}

func line(tag, name string, w []byte) {
	n := len(w)
	if n > 300 {
		n = 300
	}
	fmt.Printf("%s %s %d %08x %s\n", tag, name, len(w), fnv(w), hex.EncodeToString(w[:n]))
}

// decode feeds `wire` to a gorilla endpoint and records the data messages and how reading ended.
func decode(role string, wire []byte) string {
	var res []string
	run := func(c *websocket.Conn) {
		for {
			t, m, err := c.ReadMessage()
			if err != nil {
				if ce, ok := err.(*websocket.CloseError); ok {
					if ce.Code == websocket.CloseAbnormalClosure {
						res = append(res, "eof")
					} else {
						res = append(res, fmt.Sprintf("C:%d", ce.Code))
					}
				} else if strings.Contains(err.Error(), "EOF") || strings.Contains(err.Error(), "closed") || strings.Contains(err.Error(), "reset") {
					res = append(res, "eof")
				} else {
					res = append(res, "err")
				}
				return
			}
			if t == websocket.TextMessage {
				res = append(res, "T:"+hex.EncodeToString(m))
			} else {
				res = append(res, fmt.Sprintf("B:%d", fnv(m)))
			}
		}
	}
	if role == "S" {
		up := websocket.Upgrader{}
		ln, _ := net.Listen("tcp", "127.0.0.1:0")
		defer ln.Close()
		done := make(chan bool, 1)
		go http.Serve(ln, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			c, err := up.Upgrade(w, r, nil)
			if err != nil {
				done <- true
				return
			}
			c.SetReadDeadline(time.Now().Add(5 * time.Second))
			run(c)
			c.NetConn().Close()
			done <- true
		}))
		c, _ := net.Dial("tcp", ln.Addr().String())
		fmt.Fprintf(c, "GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
		r := bufio.NewReader(c)
		readUntilBlank(r)
		c.Write(wire)
		c.(*net.TCPConn).CloseWrite()
		io.Copy(io.Discard, r)
		<-done
		c.Close()
	} else {
		ln, _ := net.Listen("tcp", "127.0.0.1:0")
		defer ln.Close()
		go func() {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			r := bufio.NewReader(c)
			req, _ := readUntilBlank(r)
			key := ""
			for _, l := range strings.Split(req, "\r\n") {
				if strings.HasPrefix(strings.ToLower(l), "sec-websocket-key:") {
					key = strings.TrimSpace(l[len("sec-websocket-key:"):])
				}
			}
			sum := sha1.Sum([]byte(key + guid))
			fmt.Fprintf(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n", base64.StdEncoding.EncodeToString(sum[:]))
			c.Write(wire)
			c.(*net.TCPConn).CloseWrite()
			io.Copy(io.Discard, r)
			c.Close()
		}()
		c, _, err := websocket.DefaultDialer.Dial("ws://"+ln.Addr().String()+"/", nil)
		if err != nil {
			panic(err)
		}
		c.SetReadDeadline(time.Now().Add(5 * time.Second))
		run(c)
		c.NetConn().Close()
	}
	return strings.Join(res, " ")
}

func main() {
	for _, e := range cases() {
		line("GE", e.name, serverWire(e))
		line("GM", e.name, clientWire(e))
	}
	text, _ := os.ReadFile(os.Args[1])
	for _, l := range strings.Split(strings.TrimSpace(string(text)), "\n") {
		f := strings.Split(l, " ")
		wire := []byte{}
		if len(f) > 2 {
			wire, _ = hex.DecodeString(f[2])
		}
		fmt.Printf("GD %s %s\n", f[0], decode(f[1], wire))
	}
	_ = bytes.MinRead
}
