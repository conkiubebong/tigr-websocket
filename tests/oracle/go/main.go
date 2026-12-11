// Go oracle for tigr-websocket: gorilla/websocket 1.5.3 as an echo server and as a scenario client.
//
//	oracle server -addr 127.0.0.1:9001 [-compress] [-limit N]     echo server on /echo
//	oracle client -url ws://127.0.0.1:9001/echo [-compress] [-expect-compressed=true|false] [-limit N]
//
// The client runs the scenarios against a Tigr echo server (tests/interop_server.tg) that understands the
// "!cmd" text messages below; a plain echo server only passes the "echo" group (-group echo).
// Lines "PASS name" / "FAIL name: why" and a final "DONE passed=N failed=M"; exit status 1 on failure.
package main

import (
	"bytes"
	"flag"
	"fmt"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

var passed, failed int

func report(name string, ok bool, why string) {
	if ok {
		passed++
		fmt.Println("PASS " + name)
	} else {
		failed++
		fmt.Println("FAIL " + name + ": " + why)
	}
}

// ---- deterministic generators shared by all oracles and the Tigr programs

func genBin(n int) []byte {
	out := make([]byte, n)
	x := uint32(12345)
	for i := range out {
		x = (x*1103515245 + 12345) & 0x7fffffff
		out[i] = byte(x >> 16)
	}
	return out
}

func genPattern(n, seed int) []byte {
	out := make([]byte, n)
	for i := range out {
		out[i] = byte(i*31 + seed + (i >> 8))
	}
	return out
}

const genUnit = "héllo wörld 世界 \n"

func genText(k int) string { return strings.Repeat(genUnit, k) }

// ---- server

func serve(addr string, compress bool, limit int64) {
	up := websocket.Upgrader{EnableCompression: compress, CheckOrigin: func(r *http.Request) bool { return true }, ReadBufferSize: 65536, WriteBufferSize: 65536}
	mux := http.NewServeMux()
	mux.HandleFunc("/echo", func(w http.ResponseWriter, r *http.Request) {
		c, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer c.Close()
		if limit > 0 {
			c.SetReadLimit(limit)
		}
		if compress {
			c.EnableWriteCompression(true)
		}
		for {
			mt, data, err := c.ReadMessage()
			if err != nil {
				return
			}
			if err := c.WriteMessage(mt, data); err != nil {
				return
			}
		}
	})
	fmt.Println("LISTEN " + addr)
	if err := http.ListenAndServe(addr, mux); err != nil {
		fmt.Println("ERROR " + err.Error())
		os.Exit(1)
	}
}

// ---- client scenarios

type client struct {
	c        *websocket.Conn
	pings    chan string
	closeErr error
}

func dial(url string, compress bool, bufSize int) (*client, *http.Response, error) {
	d := websocket.Dialer{EnableCompression: compress, HandshakeTimeout: 10 * time.Second, WriteBufferSize: bufSize, ReadBufferSize: 65536}
	c, resp, err := d.Dial(url, nil)
	if err != nil {
		return nil, resp, err
	}
	cl := &client{c: c, pings: make(chan string, 16)}
	c.SetPingHandler(func(app string) error {
		cl.pings <- app
		return c.WriteControl(websocket.PongMessage, []byte(app), time.Now().Add(5*time.Second))
	})
	return cl, resp, nil
}

func (cl *client) read() (int, []byte, error) {
	cl.c.SetReadDeadline(time.Now().Add(30 * time.Second))
	return cl.c.ReadMessage()
}

func echo(cl *client, name string, mt int, payload []byte) {
	cl.c.SetWriteDeadline(time.Now().Add(30 * time.Second))
	if err := cl.c.WriteMessage(mt, payload); err != nil {
		report(name, false, "write: "+err.Error())
		return
	}
	rt, data, err := cl.read()
	if err != nil {
		report(name, false, "read: "+err.Error())
		return
	}
	report(name, rt == mt && bytes.Equal(data, payload), fmt.Sprintf("type %d/%d, %d/%d bytes", rt, mt, len(data), len(payload)))
}

func command(cl *client, cmd string) (int, []byte, error) {
	if err := cl.c.WriteMessage(websocket.TextMessage, []byte(cmd)); err != nil {
		return 0, nil, err
	}
	return cl.read()
}

func runEcho(cl *client, label string) {
	echo(cl, label+"/echo text", websocket.TextMessage, []byte("hello"))
	echo(cl, label+"/echo empty text", websocket.TextMessage, []byte{})
	echo(cl, label+"/echo empty binary", websocket.BinaryMessage, []byte{})
	echo(cl, label+"/echo 1 MiB compressible binary", websocket.BinaryMessage, genPattern(1<<20, 7))
	echo(cl, label+"/echo 1 MiB random binary", websocket.BinaryMessage, genBin(1<<20))
	echo(cl, label+"/echo 1 MiB text", websocket.TextMessage, []byte(genText(1<<20/len(genUnit)+1)))
	ok := true
	why := ""
	for i := 0; i < 200 && ok; i++ {
		msg := []byte(fmt.Sprintf("message number %d %s", i, strings.Repeat("x", i%50)))
		if err := cl.c.WriteMessage(websocket.TextMessage, msg); err != nil {
			ok, why = false, err.Error()
			break
		}
		_, data, err := cl.read()
		if err != nil || !bytes.Equal(data, msg) {
			ok, why = false, fmt.Sprintf("message %d: %v", i, err)
		}
	}
	report(label+"/200 small messages in sequence", ok, why)
	echo(cl, label+"/echo 70000 bytes (64-bit length path)", websocket.BinaryMessage, genPattern(70000, 3))
}

func runControl(cl *client, label string) {
	// ping from the client: the server must answer with a pong carrying the payload
	gotPong := make(chan string, 4)
	cl.c.SetPongHandler(func(app string) error { gotPong <- app; return nil })
	if err := cl.c.WriteControl(websocket.PingMessage, []byte("client-ping"), time.Now().Add(5*time.Second)); err != nil {
		report(label+"/client ping", false, err.Error())
	} else {
		// the pong is processed while reading: ask for an echo to force a read
		cl.c.WriteMessage(websocket.TextMessage, []byte("after ping"))
		_, _, err := cl.read()
		select {
		case app := <-gotPong:
			report(label+"/client ping answered with the same payload", app == "client-ping" && err == nil, "payload "+app)
		default:
			report(label+"/client ping answered with the same payload", false, "no pong seen")
		}
	}
	// ping from the server: the library pongs; the server reports it
	_, data, err := command(cl, "!ping:srv-1")
	if err != nil {
		report(label+"/server ping", false, err.Error())
	} else {
		var seen string
		select {
		case seen = <-cl.pings:
		default:
		}
		report(label+"/server ping delivered", seen == "srv-1", "ping payload '"+seen+"'")
		report(label+"/server saw our pong", string(data) == "pong-received:srv-1", string(data))
	}
}

func runServerSends(cl *client, label string) {
	for _, chunk := range []int{0, 1000, 4096} {
		name := fmt.Sprintf("%s/server sends 300000 random bytes in frames of %d", label, chunk)
		mt, data, err := command(cl, fmt.Sprintf("!gen:bin:300000:%d", chunk))
		report(name, err == nil && mt == websocket.BinaryMessage && bytes.Equal(data, genBin(300000)), fmt.Sprint(err, len(data)))
		name = fmt.Sprintf("%s/server sends 5000 text units in frames of %d", label, chunk)
		mt, data, err = command(cl, fmt.Sprintf("!gen:txt:5000:%d", chunk))
		report(name, err == nil && mt == websocket.TextMessage && string(data) == genText(5000), fmt.Sprint(err, len(data)))
	}
}

func runInfo(cl *client, label string, expectCompressed string) {
	_, data, err := command(cl, "!info")
	if err != nil {
		report(label+"/info", false, err.Error())
		return
	}
	if expectCompressed != "" {
		report(label+"/compression negotiated as expected ("+expectCompressed+")", string(data) == "compressed:"+expectCompressed, string(data))
	}
}

// runStats asks the Tigr server how many messages it really inflated and deflated: with compression on,
// both counts must be positive, so the echo tests above ran through permessage-deflate and not around it.
func runStats(cl *client, label string, compress bool) {
	_, data, err := command(cl, "!stats")
	if err != nil {
		report(label+"/stats", false, err.Error())
		return
	}
	var decoded, comp, plain int
	fmt.Sscanf(string(data), "decoded:%d compressed:%d plain:%d", &decoded, &comp, &plain)
	if compress {
		report(label+"/server inflated and deflated real messages", decoded > 0 && comp > 0, string(data))
	} else {
		report(label+"/server used no compression", decoded == 0 && comp == 0, string(data))
	}
}

func runClose(url string, compress bool, label string) {
	// server initiated close
	cl, _, err := dial(url, compress, 0)
	if err != nil {
		report(label+"/server close dial", false, err.Error())
		return
	}
	cl.c.WriteMessage(websocket.TextMessage, []byte("!close:4002:server bye"))
	_, _, err = cl.read()
	ce, isClose := err.(*websocket.CloseError)
	report(label+"/server initiated close code and reason", isClose && ce.Code == 4002 && ce.Text == "server bye", fmt.Sprint(err))
	cl.c.Close()
	// client initiated close
	cl, _, err = dial(url, compress, 0)
	if err != nil {
		report(label+"/client close dial", false, err.Error())
		return
	}
	cl.c.WriteControl(websocket.CloseMessage, websocket.FormatCloseMessage(4001, "bye"), time.Now().Add(5*time.Second))
	_, _, err = cl.read()
	ce, isClose = err.(*websocket.CloseError)
	report(label+"/client initiated close is echoed", isClose && ce.Code == 4001, fmt.Sprint(err))
	cl.c.Close()
	// normal close without a status
	cl, _, err = dial(url, compress, 0)
	if err != nil {
		report(label+"/empty close dial", false, err.Error())
		return
	}
	cl.c.WriteControl(websocket.CloseMessage, []byte{}, time.Now().Add(5*time.Second))
	_, _, err = cl.read()
	ce, isClose = err.(*websocket.CloseError)
	report(label+"/empty close frame is answered", isClose && (ce.Code == 1005 || ce.Code == 1000), fmt.Sprint(err))
	cl.c.Close()
}

func runLimit(url string, compress bool, label string, limit int) {
	cl, _, err := dial(url, compress, 0)
	if err != nil {
		report(label+"/limit dial", false, err.Error())
		return
	}
	cl.c.WriteMessage(websocket.BinaryMessage, genBin(limit+1000))
	_, _, err = cl.read()
	ce, isClose := err.(*websocket.CloseError)
	report(label+"/oversize message is refused with 1009", isClose && ce.Code == 1009, fmt.Sprint(err))
	cl.c.Close()
}

func runClient(url string, compress bool, expect string, group string, limit int) {
	label := "gorilla-client"
	if compress {
		label += "+pmd"
	}
	if group == "limit" {
		runLimit(url, compress, label, limit)
		return
	}
	if group == "close" {
		runClose(url, compress, label)
		return
	}
	// one connection for the echo group with small write buffers: every large message is fragmented
	cl, resp, err := dial(url, compress, 4096)
	if err != nil {
		report(label+"/dial", false, err.Error())
		return
	}
	_ = resp
	runEcho(cl, label)
	if group == "all" {
		runInfo(cl, label, expect)
		runControl(cl, label)
		runServerSends(cl, label)
		runStats(cl, label, expect == "true")
	}
	cl.c.Close()
	if group == "all" {
		// big frames: default-sized write buffer path
		cl2, _, err := dial(url, compress, 1<<20)
		if err == nil {
			echo(cl2, label+"/echo 1 MiB in one frame", websocket.BinaryMessage, genPattern(1<<20, 9))
			cl2.c.Close()
		}
		runClose(url, compress, label)
	}
}

func main() {
	if len(os.Args) < 2 {
		fmt.Println("usage: oracle server|client ...")
		os.Exit(2)
	}
	fs := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	addr := fs.String("addr", "127.0.0.1:9001", "listen address (golden-pmd: output file)")
	url := fs.String("url", "", "server url")
	compress := fs.Bool("compress", false, "enable permessage-deflate")
	expect := fs.String("expect-compressed", "", "true or false: what the Tigr server must report")
	limit := fs.Int("limit", 0, "read limit in bytes (server) or limit scenario size (client)")
	group := fs.String("group", "all", "all, echo, close or limit")
	fs.Parse(os.Args[2:])
	switch os.Args[1] {
	case "server":
		serve(*addr, *compress, int64(*limit))
	case "golden-pmd":
		goldenPMD(*addr)
	case "client":
		runClient(*url, *compress, *expect, *group, *limit)
		fmt.Printf("DONE passed=%d failed=%d\n", passed, failed)
		if failed > 0 {
			os.Exit(1)
		}
	default:
		fmt.Println("unknown mode")
		os.Exit(2)
	}
}
