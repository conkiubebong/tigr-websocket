// Rust oracles for tigr-websocket.
//
//   ws-oracle-rust tung-server ADDR [LIMIT]
//   ws-oracle-rust tung-client URL [GROUP] [LIMIT]
//   ws-oracle-rust yawc-server ADDR compress|plain takeover|none [LIMIT]
//   ws-oracle-rust yawc-client URL compress|plain takeover|none EXPECT GROUP [LIMIT]
//   ws-oracle-rust yawc-golden OUT takeover|none        capture the frames yawc writes for the golden messages
//
// tungstenite 0.30.0 has no permessage-deflate, so it is the oracle for plain RFC 6455 traffic; yawc 0.5.0
// is the Rust oracle for permessage-deflate (RFC 7692) with and without context takeover.
// The clients run the scenarios against a Tigr echo server (tests/interop_server.tg), see tests/oracle/go
// for the list. Output: "PASS name" / "FAIL name: why" / "DONE passed=N failed=M".
use std::net::TcpListener;
use std::sync::atomic::{AtomicUsize, Ordering};

static PASSED: AtomicUsize = AtomicUsize::new(0);
static FAILED: AtomicUsize = AtomicUsize::new(0);

fn report(name: &str, ok: bool, why: &str) {
    if ok {
        PASSED.fetch_add(1, Ordering::SeqCst);
        println!("PASS {name}");
    } else {
        FAILED.fetch_add(1, Ordering::SeqCst);
        println!("FAIL {name}: {why}");
    }
}

fn done() -> ! {
    let p = PASSED.load(Ordering::SeqCst);
    let f = FAILED.load(Ordering::SeqCst);
    println!("DONE passed={p} failed={f}");
    std::process::exit(if f > 0 { 1 } else { 0 });
}

fn gen_bin(n: usize) -> Vec<u8> {
    let mut x: u32 = 12345;
    (0..n)
        .map(|_| {
            x = x.wrapping_mul(1103515245).wrapping_add(12345) & 0x7fff_ffff;
            (x >> 16) as u8
        })
        .collect()
}

fn gen_pattern(n: usize, seed: usize) -> Vec<u8> {
    (0..n).map(|i| (i.wrapping_mul(31).wrapping_add(seed).wrapping_add(i >> 8)) as u8).collect()
}

const GEN_UNIT: &str = "h\u{e9}llo w\u{f6}rld \u{4e16}\u{754c} \n";

fn gen_text(k: usize) -> String {
    GEN_UNIT.repeat(k)
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let arg = |i: usize, d: &str| args.get(i).cloned().unwrap_or_else(|| d.to_string());
    match arg(1, "").as_str() {
        "tung-server" => tung_server(&arg(2, "127.0.0.1:9401"), arg(3, "0").parse().unwrap_or(0)),
        "tung-client" => tung_client(&arg(2, ""), &arg(3, "all"), arg(4, "0").parse().unwrap_or(0)),
        "yawc-server" => yawc_side::server(&arg(2, "127.0.0.1:9501"), arg(3, "plain") == "compress", arg(4, "takeover") == "takeover", arg(5, "0").parse().unwrap_or(0)),
        "yawc-golden" => yawc_side::golden(&arg(2, "pmd_yawc.txt"), arg(3, "takeover") == "takeover"),
        "yawc-client" => yawc_side::client(&arg(2, ""), arg(3, "plain") == "compress", arg(4, "takeover") == "takeover", &arg(5, ""), &arg(6, "all"), arg(7, "0").parse().unwrap_or(0)),
        _ => {
            eprintln!("usage: ws-oracle-rust tung-server|tung-client|yawc-server|yawc-client ...");
            std::process::exit(2);
        }
    }
}

// ---------------------------------------------------------------- tungstenite

use tungstenite::protocol::frame::coding::{CloseCode, Data, OpCode};
use tungstenite::protocol::frame::Frame;
use tungstenite::protocol::{CloseFrame, WebSocketConfig};
use tungstenite::Message;

fn tung_server(addr: &str, limit: usize) {
    let listener = TcpListener::bind(addr).expect("bind");
    println!("LISTEN {addr}");
    for stream in listener.incoming() {
        let stream = match stream {
            Ok(s) => s,
            Err(_) => continue,
        };
        std::thread::spawn(move || {
            let mut cfg = WebSocketConfig::default();
            if limit > 0 {
                cfg = cfg.max_message_size(Some(limit)).max_frame_size(Some(limit));
            } else {
                cfg = cfg.max_message_size(Some(64 << 20)).max_frame_size(Some(64 << 20));
            }
            let mut ws = match tungstenite::accept_with_config(stream, Some(cfg)) {
                Ok(w) => w,
                Err(_) => return,
            };
            loop {
                match ws.read() {
                    Ok(m @ Message::Text(_)) | Ok(m @ Message::Binary(_)) => {
                        if ws.send(m).is_err() {
                            return;
                        }
                    }
                    Ok(Message::Close(_)) => {
                        let _ = ws.flush();
                    }
                    Ok(_) => {}
                    Err(tungstenite::Error::Capacity(_)) => {
                        // tungstenite reports the violation but leaves the answer to the application: close with 1009
                        let _ = ws.close(Some(CloseFrame { code: CloseCode::Size, reason: "message too big".into() }));
                        let _ = ws.flush();
                        std::thread::sleep(std::time::Duration::from_millis(300));
                        return;
                    }
                    Err(_) => return,
                }
            }
        });
    }
}

type Sock = tungstenite::WebSocket<tungstenite::stream::MaybeTlsStream<std::net::TcpStream>>;

fn t_read(ws: &mut Sock) -> Result<Message, tungstenite::Error> {
    loop {
        match ws.read()? {
            Message::Ping(_) | Message::Pong(_) => continue,
            m => return Ok(m),
        }
    }
}

fn t_echo(ws: &mut Sock, name: &str, msg: Message) {
    let want = msg.clone();
    if let Err(e) = ws.send(msg) {
        report(name, false, &format!("send: {e}"));
        return;
    }
    match t_read(ws) {
        Ok(got) => report(name, got == want, "echo differs"),
        Err(e) => report(name, false, &format!("read: {e}")),
    }
}

fn t_command(ws: &mut Sock, cmd: &str) -> Result<Message, tungstenite::Error> {
    ws.send(Message::text(cmd.to_string()))?;
    t_read(ws)
}

fn tung_client(url: &str, group: &str, limit: usize) {
    let label = "tungstenite-client";
    if group == "limit" {
        let (mut ws, _) = match tungstenite::connect(url) {
            Ok(x) => x,
            Err(e) => {
                report(&format!("{label}/limit connect"), false, &e.to_string());
                done();
            }
        };
        let _ = ws.send(Message::binary(gen_bin(limit + 1000)));
        let ok = loop {
            match ws.read() {
                Ok(Message::Close(Some(cf))) => break u16::from(cf.code) == 1009,
                Ok(Message::Close(None)) => break false,
                Ok(_) => continue,
                Err(_) => break false,
            }
        };
        report(&format!("{label}/oversize message answered with close 1009"), ok, "no 1009 close frame");
        done();
    }
    let (mut ws, _) = match tungstenite::connect(url) {
        Ok(x) => x,
        Err(e) => {
            report(&format!("{label}/connect"), false, &e.to_string());
            done();
        }
    };
    t_echo(&mut ws, &format!("{label}/echo text"), Message::text("hello"));
    t_echo(&mut ws, &format!("{label}/echo empty text"), Message::text(""));
    t_echo(&mut ws, &format!("{label}/echo empty binary"), Message::binary(Vec::<u8>::new()));
    t_echo(&mut ws, &format!("{label}/echo 1 MiB compressible binary"), Message::binary(gen_pattern(1 << 20, 7)));
    t_echo(&mut ws, &format!("{label}/echo 1 MiB random binary"), Message::binary(gen_bin(1 << 20)));
    t_echo(&mut ws, &format!("{label}/echo 1 MiB text"), Message::text(gen_text((1 << 20) / GEN_UNIT.len() + 1)));
    let mut ok = true;
    for i in 0..200 {
        let m = Message::text(format!("message number {i} {}", "x".repeat(i % 50)));
        let want = m.clone();
        if ws.send(m).is_err() || t_read(&mut ws).map(|g| g != want).unwrap_or(true) {
            ok = false;
            break;
        }
    }
    report(&format!("{label}/200 small messages in sequence"), ok, "mismatch");
    t_echo(&mut ws, &format!("{label}/echo 70000 bytes (64-bit length path)"), Message::binary(gen_pattern(70000, 3)));

    // fragments written as raw frames, a ping in between
    let first = Frame::message(b"frag".to_vec(), OpCode::Data(Data::Text), false);
    let last = Frame::message(b"ment".to_vec(), OpCode::Data(Data::Continue), true);
    let sent = ws.send(Message::Frame(first)).and_then(|_| ws.send(Message::Ping(b"mid".to_vec().into()))).and_then(|_| ws.send(Message::Frame(last)));
    match sent {
        Err(e) => report(&format!("{label}/hand-made fragments"), false, &format!("send: {e}")),
        Ok(()) => {
            let mut text = String::new();
            let mut pong = false;
            while text.is_empty() {
                match ws.read() {
                    Ok(Message::Text(t)) => text = t.as_str().to_string(),
                    Ok(Message::Pong(p)) => pong = p.as_ref() == b"mid",
                    Ok(_) => {}
                    Err(e) => {
                        text = format!("error {e}");
                    }
                }
            }
            report(&format!("{label}/hand-made fragments joined and echoed"), text == "fragment", &text);
            report(&format!("{label}/ping sent between fragments is answered"), pong, "no pong");
        }
    }

    // client ping, server ping
    let _ = ws.send(Message::Ping(b"client-ping".to_vec().into()));
    let mut ok = false;
    for _ in 0..10 {
        match ws.read() {
            Ok(Message::Pong(p)) => {
                ok = p.as_ref() == b"client-ping";
                break;
            }
            Ok(_) => continue,
            Err(_) => break,
        }
    }
    report(&format!("{label}/client ping answered with the same payload"), ok, "no matching pong");

    let _ = ws.send(Message::text("!ping:srv-1"));
    let mut saw_ping = false;
    let reply;
    loop {
        match ws.read() {
            Ok(Message::Ping(p)) => saw_ping = p.as_ref() == b"srv-1",
            Ok(Message::Text(t)) => {
                reply = t.as_str().to_string();
                break;
            }
            Ok(_) => {}
            Err(e) => {
                reply = format!("error {e}");
                break;
            }
        }
    }
    report(&format!("{label}/server ping delivered"), saw_ping, "no ping");
    report(&format!("{label}/server saw our pong"), reply == "pong-received:srv-1", &reply);

    // server generated messages in frames of various sizes
    for chunk in [0usize, 1000, 4096] {
        let r = t_command(&mut ws, &format!("!gen:bin:300000:{chunk}"));
        let ok = matches!(&r, Ok(Message::Binary(b)) if b.as_ref() == &gen_bin(300000)[..]);
        report(&format!("{label}/server sends 300000 random bytes in frames of {chunk}"), ok, "mismatch");
        let r = t_command(&mut ws, &format!("!gen:txt:5000:{chunk}"));
        let ok = matches!(&r, Ok(Message::Text(t)) if t.as_str() == gen_text(5000));
        report(&format!("{label}/server sends 5000 text units in frames of {chunk}"), ok, "mismatch");
    }

    // client initiated close
    let _ = ws.close(Some(CloseFrame { code: CloseCode::from(4001), reason: "bye".into() }));
    let mut clean = false;
    loop {
        match ws.read() {
            Err(tungstenite::Error::ConnectionClosed) => {
                clean = true;
                break;
            }
            Ok(_) => continue,
            Err(_) => break,
        }
    }
    report(&format!("{label}/client initiated close completes"), clean, "closing handshake did not complete");

    // server initiated close
    let (mut ws2, _) = tungstenite::connect(url).expect("reconnect");
    let _ = ws2.send(Message::text("!close:4002:server bye"));
    let mut ok = false;
    loop {
        match ws2.read() {
            Ok(Message::Close(Some(cf))) => {
                ok = u16::from(cf.code) == 4002 && cf.reason.as_str() == "server bye";
                break;
            }
            Ok(_) => continue,
            Err(_) => break,
        }
    }
    report(&format!("{label}/server initiated close code and reason"), ok, "wrong close frame");
    done();
}

// ----------------------------------------------------------------------- yawc

mod yawc_side {
    use super::*;
    use bytes::Bytes;
    use futures::SinkExt;
    use http_body_util::Empty;
    use hyper::body::Incoming;
    use hyper::server::conn::http1;
    use hyper::service::service_fn;
    use hyper::{Request, Response};
    use hyper_util::rt::TokioIo;
    use yawc::frame::{Frame, OpCode};
    use yawc::{Options, WebSocket};

    type YWs = WebSocket<yawc::MaybeTlsStream<tokio::net::TcpStream>>;

    fn options(compress: bool, takeover: bool, limit: usize, fragment: usize) -> Options {
        let mut o = Options::default();
        o = if compress { o.with_balanced_compression() } else { o.without_compression() };
        if compress && !takeover {
            o = o.server_no_context_takeover().client_no_context_takeover();
        }
        // limit > 0: refuse a fragmented message once the reassembly buffer reaches `limit` bytes
        o = if limit > 0 { o.with_limits(limit, limit) } else { o.with_limits(64 << 20, 128 << 20) };
        if fragment > 0 {
            o = o.with_max_fragment_size(fragment);
        }
        o
    }

    #[tokio::main]
    pub async fn server(addr: &str, compress: bool, takeover: bool, limit: usize) {
        let listener = tokio::net::TcpListener::bind(addr).await.expect("bind");
        println!("LISTEN {addr}");
        loop {
            let (stream, _) = match listener.accept().await {
                Ok(x) => x,
                Err(_) => continue,
            };
            let opts = options(compress, takeover, limit, 0);
            tokio::spawn(async move {
                let io = TokioIo::new(stream);
                let svc = service_fn(move |mut req: Request<Incoming>| {
                    let opts = opts.clone();
                    async move {
                        match WebSocket::upgrade_with_options(&mut req, opts) {
                            Ok((response, fut)) => {
                                tokio::spawn(async move {
                                    let mut ws = match fut.await {
                                        Ok(w) => w,
                                        Err(_) => return,
                                    };
                                    loop {
                                        match ws.next_frame().await {
                                            Ok(frame) => match frame.opcode() {
                                                OpCode::Text | OpCode::Binary => {
                                                    if ws.send(frame).await.is_err() {
                                                        return;
                                                    }
                                                }
                                                OpCode::Close => {
                                                    // the peer started the closing handshake: answer it, then drop the socket
                                                    let code = frame.close_code().unwrap_or(yawc::close::CloseCode::Normal);
                                                    let _ = ws.send(Frame::close(code, "")).await;
                                                    return;
                                                }
                                                _ => {}
                                            },
                                            Err(e) => {
                                                // yawc reports a size or UTF-8 violation and leaves the close frame to us
                                                if e.is_data_error() {
                                                    let _ = ws.send(Frame::close(yawc::close::CloseCode::from(1009), "too big")).await;
                                                }
                                                return;
                                            }
                                        }
                                    }
                                });
                                Ok::<Response<Empty<Bytes>>, std::convert::Infallible>(response)
                            }
                            Err(_) => Ok(Response::builder().status(400).body(Empty::new()).unwrap()),
                        }
                    }
                });
                let _ = http1::Builder::new().serve_connection(io, svc).with_upgrades().await;
            });
        }
    }

    async fn y_read(ws: &mut YWs) -> Result<Frame, yawc::WebSocketError> {
        loop {
            let f = ws.next_frame().await?;
            match f.opcode() {
                OpCode::Ping | OpCode::Pong => continue,
                _ => return Ok(f),
            }
        }
    }

    async fn y_echo(ws: &mut YWs, name: &str, binary: bool, payload: Vec<u8>) {
        let frame = if binary { Frame::binary(payload.clone()) } else { Frame::text(payload.clone()) };
        if let Err(e) = ws.send(frame).await {
            report(name, false, &format!("send: {e}"));
            return;
        }
        match y_read(ws).await {
            Ok(f) => {
                let right_type = if binary { f.opcode() == OpCode::Binary } else { f.opcode() == OpCode::Text };
                report(name, right_type && f.payload().as_ref() == &payload[..], &format!("{:?}, {} of {} bytes", f.opcode(), f.payload().len(), payload.len()))
            }
            Err(e) => report(name, false, &format!("read: {e}")),
        }
    }

    async fn y_command(ws: &mut YWs, cmd: &str) -> Result<Frame, yawc::WebSocketError> {
        ws.send(Frame::text(cmd.to_string())).await?;
        y_read(ws).await
    }

    #[tokio::main]
    pub async fn client(url: &str, compress: bool, takeover: bool, expect: &str, group: &str, limit: usize) {
        let label = if compress { if takeover { "yawc-client+pmd" } else { "yawc-client+pmd-notakeover" } } else { "yawc-client" };
        let connect = |fragment: usize| {
            let o = options(compress, takeover, 0, fragment);
            let u: url::Url = url.parse().expect("url");
            async move { WebSocket::connect(u).with_options(o).await }
        };
        if group == "limit" {
            let mut ws = match connect(0).await {
                Ok(w) => w,
                Err(e) => {
                    report(&format!("{label}/limit connect"), false, &e.to_string());
                    done();
                }
            };
            let _ = ws.send(Frame::binary(gen_bin(limit + 1000))).await;
            let mut ok = false;
            loop {
                match ws.next_frame().await {
                    Ok(f) if f.opcode() == OpCode::Close => {
                        ok = f.close_code().map(|c| u16::from(c) == 1009).unwrap_or(false);
                        break;
                    }
                    Ok(_) => continue,
                    Err(_) => break,
                }
            }
            report(&format!("{label}/oversize message answered with close 1009"), ok, "no 1009 close frame");
            done();
        }
        let mut ws = match connect(4096).await {
            Ok(w) => w,
            Err(e) => {
                report(&format!("{label}/connect"), false, &e.to_string());
                done();
            }
        };
        if !expect.is_empty() {
            match y_command(&mut ws, "!info").await {
                Ok(f) => report(&format!("{label}/compression negotiated as expected ({expect})"), f.payload().as_ref() == format!("compressed:{expect}").as_bytes(), &String::from_utf8_lossy(f.payload())),
                Err(e) => report(&format!("{label}/info"), false, &e.to_string()),
            }
        }
        y_echo(&mut ws, &format!("{label}/echo text"), false, b"hello".to_vec()).await;
        y_echo(&mut ws, &format!("{label}/echo empty text"), false, vec![]).await;
        y_echo(&mut ws, &format!("{label}/echo empty binary"), true, vec![]).await;
        y_echo(&mut ws, &format!("{label}/echo 1 MiB compressible binary, sent in 4 KiB fragments"), true, gen_pattern(1 << 20, 7)).await;
        y_echo(&mut ws, &format!("{label}/echo 1 MiB random binary"), true, gen_bin(1 << 20)).await;
        y_echo(&mut ws, &format!("{label}/echo 1 MiB text"), false, gen_text((1 << 20) / GEN_UNIT.len() + 1).into_bytes()).await;
        let mut ok = true;
        for i in 0..200 {
            let m = format!("message number {i} {}", "x".repeat(i % 50)).into_bytes();
            if ws.send(Frame::text(m.clone())).await.is_err() {
                ok = false;
                break;
            }
            match y_read(&mut ws).await {
                Ok(f) if f.payload().as_ref() == &m[..] => {}
                _ => {
                    ok = false;
                    break;
                }
            }
        }
        report(&format!("{label}/200 small messages in sequence"), ok, "mismatch");
        y_echo(&mut ws, &format!("{label}/echo 70000 bytes (64-bit length path)"), true, gen_pattern(70000, 3)).await;

        for chunk in [0usize, 1000, 4096] {
            match y_command(&mut ws, &format!("!gen:bin:300000:{chunk}")).await {
                Ok(f) => report(&format!("{label}/server sends 300000 random bytes in frames of {chunk}"), f.opcode() == OpCode::Binary && f.payload().as_ref() == &gen_bin(300000)[..], "mismatch"),
                Err(e) => report(&format!("{label}/server sends 300000 random bytes in frames of {chunk}"), false, &e.to_string()),
            }
            match y_command(&mut ws, &format!("!gen:txt:5000:{chunk}")).await {
                Ok(f) => report(&format!("{label}/server sends 5000 text units in frames of {chunk}"), f.opcode() == OpCode::Text && f.payload().as_ref() == gen_text(5000).as_bytes(), "mismatch"),
                Err(e) => report(&format!("{label}/server sends 5000 text units in frames of {chunk}"), false, &e.to_string()),
            }
        }

        // server ping: yawc answers it itself; the Tigr server reports the pong as text
        match y_command(&mut ws, "!ping:srv-1").await {
            Ok(f) => report(&format!("{label}/server saw our pong"), f.payload().as_ref() == b"pong-received:srv-1", &String::from_utf8_lossy(f.payload())),
            Err(e) => report(&format!("{label}/server saw our pong"), false, &e.to_string()),
        }

        // the server must have inflated and deflated real messages when compression is on
        if let Ok(f) = y_command(&mut ws, "!stats").await {
            let text = String::from_utf8_lossy(f.payload()).to_string();
            let num = |key: &str| -> usize { text.split_whitespace().find_map(|w| w.strip_prefix(key)).and_then(|v| v.parse().ok()).unwrap_or(0) };
            let (decoded, comp) = (num("decoded:"), num("compressed:"));
            if compress {
                report(&format!("{label}/server inflated and deflated real messages"), decoded > 0 && comp > 0, &text);
            } else {
                report(&format!("{label}/server used no compression"), decoded == 0 && comp == 0, &text);
            }
        }

        // client initiated close
        let _ = ws.send(Frame::close(yawc::close::CloseCode::from(4001), "bye")).await;
        let mut ok = false;
        loop {
            match ws.next_frame().await {
                Ok(f) if f.opcode() == OpCode::Close => {
                    ok = f.close_code().map(|c| u16::from(c) == 4001).unwrap_or(false);
                    break;
                }
                Ok(_) => continue,
                Err(_) => break,
            }
        }
        report(&format!("{label}/client initiated close is echoed"), ok, "no close echo with code 4001");

        // server initiated close
        if let Ok(mut ws2) = connect(0).await {
            let _ = ws2.send(Frame::text("!close:4002:server bye")).await;
            let mut ok = false;
            loop {
                match ws2.next_frame().await {
                    Ok(f) if f.opcode() == OpCode::Close => {
                        ok = f.close_code().map(|c| u16::from(c) == 4002).unwrap_or(false) && f.close_reason().ok().flatten() == Some("server bye");
                        break;
                    }
                    Ok(_) => continue,
                    Err(_) => break,
                }
            }
            report(&format!("{label}/server initiated close code and reason"), ok, "wrong close frame");
        }
        done();
    }

    // ---- golden capture: the frames yawc writes for a list of messages, read back from a raw socket

    fn golden_messages() -> Vec<(bool, Vec<u8>)> {
        let fox = b"the quick brown fox jumps over the lazy dog, the quick brown fox jumps over the lazy dog".to_vec();
        vec![
            (false, b"hello".to_vec()),
            (false, vec![]),
            (true, vec![]),
            (false, "Hello, \u{4e16}\u{754c}! \u{1F30D}".as_bytes().to_vec()),
            (false, b"abc".repeat(100)),
            (true, gen_pattern(1000, 5)),
            (true, gen_bin(5000)),
            (false, fox.clone()),
            (false, fox),
            (true, gen_pattern(30000, 9)),
            (false, gen_text(2000).into_bytes()),
            (true, gen_bin(20000)),
            (false, b"last".to_vec()),
        ]
    }

    fn hex_or_dash(b: &[u8]) -> String {
        if b.is_empty() {
            "-".to_string()
        } else {
            b.iter().map(|x| format!("{x:02x}")).collect()
        }
    }

    #[tokio::main]
    pub async fn golden(out: &str, takeover: bool) {
        use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
        let msgs = golden_messages();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().unwrap();
        let server_msgs = msgs.clone();
        tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let io = TokioIo::new(stream);
            let opts = options(true, takeover, 0, 8000);
            let svc = service_fn(move |mut req: Request<Incoming>| {
                let opts = opts.clone();
                let msgs = server_msgs.clone();
                async move {
                    let (response, fut) = WebSocket::upgrade_with_options(&mut req, opts).expect("upgrade");
                    tokio::spawn(async move {
                        let mut ws = fut.await.expect("ws");
                        for (binary, data) in msgs {
                            let f = if binary { Frame::binary(data) } else { Frame::text(data) };
                            ws.send(f).await.expect("send");
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                    });
                    Ok::<Response<Empty<Bytes>>, std::convert::Infallible>(response)
                }
            });
            let _ = http1::Builder::new().serve_connection(io, svc).with_upgrades().await;
        });
        let mut conn = tokio::net::TcpStream::connect(addr).await.expect("connect");
        conn.write_all(b"GET / HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n").await.unwrap();
        let mut br = BufReader::new(conn);
        let mut ext = String::new();
        loop {
            let mut line = String::new();
            br.read_line(&mut line).await.unwrap();
            if line.to_lowercase().starts_with("sec-websocket-extensions:") {
                ext = line["sec-websocket-extensions:".len()..].trim().to_string();
            }
            if line == "\r\n" {
                break;
            }
        }
        let mut text = format!("EXT {ext}\n");
        for (binary, data) in &msgs {
            let mut frames: Vec<String> = vec![];
            loop {
                let mut h = [0u8; 2];
                br.read_exact(&mut h).await.unwrap();
                let mut hdr = h.to_vec();
                let mut n = (h[1] & 127) as usize;
                if n == 126 {
                    let mut e = [0u8; 2];
                    br.read_exact(&mut e).await.unwrap();
                    hdr.extend_from_slice(&e);
                    n = ((e[0] as usize) << 8) | e[1] as usize;
                } else if n == 127 {
                    let mut e = [0u8; 8];
                    br.read_exact(&mut e).await.unwrap();
                    hdr.extend_from_slice(&e);
                    n = e.iter().fold(0usize, |a, b| (a << 8) | *b as usize);
                }
                let mut p = vec![0u8; n];
                br.read_exact(&mut p).await.unwrap();
                hdr.extend_from_slice(&p);
                frames.push(hex_or_dash(&hdr));
                if h[0] & 0x80 != 0 {
                    break;
                }
            }
            text.push_str(&format!("MSG {} {} {}\n", if *binary { "B" } else { "T" }, hex_or_dash(data), frames.join(",")));
        }
        std::fs::write(out, text).unwrap();
        println!("wrote {out}");
        std::process::exit(0);
    }
}
