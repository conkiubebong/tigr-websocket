// Golden vector generator: runs tungstenite 0.30.0 and prints frame encodings and read decisions.
// Usage: ws-golden-rust <decode_cases.txt>   (writes golden lines to stdout)
use std::io::{Cursor, Read, Write};
use tungstenite::protocol::frame::coding::{Data, OpCode};
use tungstenite::protocol::frame::{Frame, FrameHeader};
use tungstenite::protocol::{Role, WebSocket};
use tungstenite::{Error, Message};

fn hex(b: &[u8]) -> String { b.iter().map(|x| format!("{:02x}", x)).collect() }

fn fnv(b: &[u8]) -> u32 {
    let mut h: u32 = 2166136261;
    for x in b { h ^= *x as u32; h = h.wrapping_mul(16777619); }
    h
}

fn payload(op: u8, n: usize) -> Vec<u8> {
    (0..n).map(|i| if op == 1 { b'a' + (i % 26) as u8 } else { ((i * 7 + 3) & 255) as u8 }).collect()
}

fn opcode(op: u8) -> OpCode {
    match op {
        0 => OpCode::Data(Data::Continue),
        1 => OpCode::Data(Data::Text),
        2 => OpCode::Data(Data::Binary),
        8 => OpCode::Control(tungstenite::protocol::frame::coding::Control::Close),
        9 => OpCode::Control(tungstenite::protocol::frame::coding::Control::Ping),
        _ => OpCode::Control(tungstenite::protocol::frame::coding::Control::Pong),
    }
}

fn emit(name: &str, fin: bool, op: u8, p: Vec<u8>, mask: Option<[u8; 4]>) {
    let header = FrameHeader { is_final: fin, rsv1: false, rsv2: false, rsv3: false, opcode: opcode(op), mask };
    let mut out = Vec::new();
    Frame::from_payload(header, p.into()).format(&mut out).unwrap();
    let head = &out[..out.len().min(300)];
    println!("E {} {} {:08x} {}", name, out.len(), fnv(&out), hex(head));
}

struct Duplex { r: Cursor<Vec<u8>>, w: Vec<u8> }
impl Read for Duplex { fn read(&mut self, b: &mut [u8]) -> std::io::Result<usize> { self.r.read(b) } }
impl Write for Duplex {
    fn write(&mut self, b: &[u8]) -> std::io::Result<usize> { self.w.extend_from_slice(b); Ok(b.len()) }
    fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
}

fn decode(role: &str, wire: Vec<u8>) -> String {
    let r = if role == "S" { Role::Server } else { Role::Client };
    let mut ws = WebSocket::from_raw_socket(Duplex { r: Cursor::new(wire), w: Vec::new() }, r, None);
    let mut res: Vec<String> = Vec::new();
    loop {
        match ws.read() {
            Ok(Message::Text(t)) => res.push(format!("T:{}", hex(t.as_bytes()))),
            Ok(Message::Binary(b)) => res.push(format!("B:{}", fnv(&b))),
            Ok(Message::Ping(_)) | Ok(Message::Pong(_)) | Ok(Message::Frame(_)) => {}
            Ok(Message::Close(Some(cf))) => { res.push(format!("C:{}", u16::from(cf.code))); break; }
            Ok(Message::Close(None)) => { res.push("C:1005".to_string()); break; }
            Err(Error::ConnectionClosed) | Err(Error::AlreadyClosed) => { res.push("eof".into()); break; }
            Err(Error::Io(_)) => { res.push("eof".into()); break; }
            Err(Error::Protocol(tungstenite::error::ProtocolError::ResetWithoutClosingHandshake)) => { res.push("eof".into()); break; }
            Err(e) => { eprintln!("  {:?}", e); res.push("err".into()); break; }
        }
    }
    res.join(" ")
}

fn main() {
    let key = Some([0xde, 0xad, 0xbe, 0xef]);
    for &(op, label) in &[(1u8, "text"), (2u8, "binary")] {
        for &n in &[0usize, 1, 5, 125, 126, 127, 65535, 65536] {
            emit(&format!("{}_{}_plain", label, n), true, op, payload(op, n), None);
            emit(&format!("{}_{}_masked", label, n), true, op, payload(op, n), key);
        }
    }
    emit("text_frag_first", false, 1, payload(1, 3), None);
    emit("cont_frag_mid", false, 0, payload(2, 3), None);
    emit("cont_fin", true, 0, payload(2, 3), key);
    emit("ping_0", true, 9, vec![], None);
    emit("ping_5", true, 9, payload(2, 5), None);
    emit("ping_125_masked", true, 9, payload(2, 125), key);
    emit("pong_125", true, 10, payload(2, 125), None);
    emit("close_empty", true, 8, vec![], None);
    emit("close_1000_bye", true, 8, [vec![3, 232], b"bye".to_vec()].concat(), None);
    emit("close_1001_masked", true, 8, vec![3, 233], key);
    let text = std::fs::read_to_string(std::env::args().nth(1).expect("cases file")).unwrap();
    for line in text.lines() {
        let mut it = line.split(' ');
        let (name, role, h) = (it.next().unwrap(), it.next().unwrap(), it.next().unwrap_or(""));
        let wire: Vec<u8> = (0..h.len() / 2).map(|i| u8::from_str_radix(&h[2 * i..2 * i + 2], 16).unwrap()).collect();
        println!("D {} {}", name, decode(role, wire));
    }
}

