# tigr-websocket

WebSocket (RFC 6455) for Tigr: a sans-IO frame codec and connection state machine over `list[int]` bytes, plus handshake helpers. No sockets, clocks or threads inside the core.

## Capabilities

Install with `daomai install tigr-websocket`. Import `tigr_websocket`. No other Tigr modules are needed. The experimental loopback session helpers use the built-in `net` module. Verified targets: Windows x64 and Linux x64.

| Task | Public API |
| --- | --- |
| Encode and decode frames of any size (masking, 16 and 64-bit lengths) | `encode_frame`, `encode_header`, `decode_header`, `mask_bytes`, `FrameHeader` |
| Run a connection: fragmentation, ping/pong, close handshake, UTF-8 check, limits | `ws_client`, `ws_server`, `WsConn`, `WsEvent`, `EV_*`, `CLOSE_*` |
| Validate UTF-8 incrementally, convert str and bytes | `Utf8State`, `utf8_validate`, `utf8_encode`, `utf8_decode` |
| Server and client opening handshake from already parsed HTTP fields | `server_accept`, `client_request`, `client_check_response`, `accept_key`, `generate_key` |
| Digest helpers used by the handshake | `sha1`, `b64_encode`, `b64_decode` |
| v0.1 str-based API (kept) | `WsFrame`, `parse_frame`, `serialize_frame`, `websocket_accept_key`, `websocket_client_handshake`, `websocket_validate_handshake_response`, `WsSession`, `websocket_open_localhost`, `websocket_set_limits`, `websocket_send`, `websocket_receive`, `websocket_close` |

Not included: permessage-deflate (RFC 7692), TLS, a socket adapter (a thin adapter on `tigr-net` will follow). Reserved bits are therefore always a protocol error.

## Example

```python
from tigr_websocket import ws_server, ws_client, EV_TEXT, EV_CLOSE

client = ws_client(entropy)        # entropy: 16+ random bytes from your RNG (list[int])
server = ws_server()

client.send_text("hello")
server.feed(client.take_output())  # bytes that came off the socket
for ev in server.take_events():
    if ev.kind == EV_TEXT:
        print(ev.text)             # hello
        server.send_text("echo " + ev.text)
        server.send_close(1000, "bye")
client.feed(server.take_output())  # then write server.take_output() to the socket
```

Loop: read bytes from the transport, `feed`, handle `take_events()`, write `take_output()`; stop when `is_closed()`. Ping is answered automatically (`auto_pong`), a received close frame is echoed, and a protocol violation queues the matching close frame (1002, 1007, 1009) and produces one `EV_ERROR` event; close the transport after writing it.

Handshake (HTTP is parsed by `tigr-http`; headers are a `dict[str, str]`):

```python
from tigr_websocket import server_accept, client_request, client_check_response, generate_key

hs = server_accept(req.method, req.version, req.headers, ["chat"])
if hs.ok: write(hs.response)       # 101 with Sec-WebSocket-Accept and the chosen subprotocol
else:     write(hs.response)       # 400, 405 or 426 with Sec-WebSocket-Version: 13
```

## API

| API | Behavior |
| --- | --- |
| `ws_client(entropy)` / `ws_server()` | Create `WsConn`. A client masks every frame and rejects masked server frames; a server requires masked client frames. |
| `conn.feed(data) -> int` | Add received bytes, process all complete frames, return the number of new events. Any chunking gives the same result. |
| `conn.take_events()` / `conn.take_output()` | Drain events (`WsEvent.kind`, `data`, `text`, `code`, `reason`) / bytes to send. |
| `conn.send_text(s)`, `send_binary(b)`, `send_message(binary, b)` | Send a whole message; split into frames of `max_send_frame` bytes when that is above 0. Return `False` when refused (closed, bad UTF-8, fragmented send open). |
| `conn.send_fragment(binary, b, fin)` | Send one frame of a message you build yourself; text is UTF-8 checked across fragments. |
| `conn.send_ping(b)`, `send_pong(b)` | At most 125 bytes. |
| `conn.send_close(code, reason)` | Code 0 sends an empty close; otherwise a wire-legal code (1000-1003, 1007-1013, 3000-4999) and a reason of at most 123 bytes. |
| `conn.max_frame`, `conn.max_message` | Limits (defaults 16 MiB and 64 MiB, the tungstenite defaults). A frame whose header already exceeds them fails with 1009 before any payload is buffered. |
| `conn.auto_pong`, `conn.is_closed()` | Pong replies on/off; true after the closing handshake or a failure. |
| `conn.add_entropy(b)`, `conn.push_mask_bytes(b)`, `conn.fixed_mask` | Client mask keys: seeded xorshift128 by default; pushed bytes (4 per frame) override it; `fixed_mask` is for tests. |
| `encode_frame(fin, rsv, opcode, payload, mask)` | One frame as `list[int]`; `mask` is `[]` or 4 bytes. |
| `decode_header(buf, pos, end)` | `FrameHeader` with `status` `HDR_OK`, `HDR_INCOMPLETE` or `HDR_ERROR`; rejects reserved opcodes, fragmented or over-long control frames and a 64-bit length with the top bit set. |
| `server_accept(method, version, headers, protocols)` | Checks GET, HTTP/1.1, Upgrade, Connection, version 13 and a 16-byte key; returns `ServerHandshake(ok, status, error, key, protocol, response)`. Origin policy stays with the caller. |
| `client_request(host, path, key, protocols, extra_headers)` / `client_check_response(status, headers, key, protocols)` | Client side; the response check verifies the accept value and refuses unrequested extensions or subprotocols. |

## Design

- Sans-IO state machine fed bytes, returning events and bytes, as in Rust `tungstenite`'s protocol layer and `h2`; the I/O adapter stays thin and is easy to test without sockets.
- Bytes are `list[int]`, not `str`. v0.1 used one character per byte and capped payloads at 65535, so it could not carry video frames. Lengths up to 2^63-1 are now encoded and decoded; memory is bounded by the limits.
- Limits are checked from the frame header, so a hostile 4 GiB length costs nothing.
- Text is validated incrementally (a Hoehrmann-style range check per lead byte), failing on the first bad byte (close 1007), including a sequence split across fragments. `gorilla/websocket` leaves this to the application; we follow `tungstenite` and the RFC.
- No RNG is baked in: the caller supplies entropy. The default mask generator is xorshift128 seeded from it, which is unpredictable enough for ordinary use but not a CSPRNG; pass CSPRNG bytes with `push_mask_bytes` if you face hostile proxies.
- `list[int]` costs 8 bytes per byte and `extend` is slower than a slice copy on the native backend, so the hot paths use slices, preallocated output and hand over ownership of buffers instead of copying.

## Performance

Measured with `daomai build --release` (v0.2.4, Windows x64, one run of `tests/bench_throughput.tg`):

| Operation | Throughput |
| --- | --- |
| `mask_bytes` (mask or unmask) | about 95 MB/s |
| Client send + server receive of 1 MB binary messages in 64 KiB frames (two masking passes) | about 22 MB/s |
| UTF-8 encode + validate | about 26 MB/s |

These are ceilings of the `list[int]` representation on the current compiler; a native byte-buffer type would be several times faster.

## Tests

```sh
powershell -NoProfile -ExecutionPolicy Bypass -File tests/run_tests.ps1 -Daomai path\to\daomai.exe
```

- `tests/test_conn.tg`: RFC 6455 section 5.7 examples, SHA-1 and Base64 vectors, UTF-8 edge cases, round trips, 300 KB messages in odd chunks, fragmentation, failures and limits, close handshake, handshake helpers, v0.1 API (75 checks).
- `tests/test_golden.tg`: 288 checks against output of `tungstenite` 0.30.0 and `gorilla/websocket` 1.5.3 in `tests/golden/*.txt`: frame encodings (text, binary, lengths 0 to 65536, masked, control, close) and 71 stream-decoding cases, each also fed byte by byte. `tests/golden/regenerate.ps1` rebuilds the vectors.
- Documented differences from gorilla: it does not validate UTF-8 and accepts a one-byte close payload; we follow tungstenite. Large masked frames written by gorilla are split into 4 KiB frames and are not compared.
- `tests/websocket_probe.tg`, `tests/websocket_native_probe.tg`: v0.1 API.
- Autobahn|Testsuite was not run (no Python or Docker is used here); its framing, fragmentation, UTF-8 and close-code categories are covered by the golden cases.
- Really run: Windows x64 (interpreter and native) and Linux x64 (`--target linux-x64`, executed in WSL Debian, test_conn and test_golden).

## Breaking changes

v0.2.0 removes none of the v0.1 names. Behavior changes: `parse_frame` and `serialize_frame` accept payloads above 65535 bytes (64-bit lengths) and reject reserved opcodes 4 to 7; `websocket_accept_key` now uses the new `accept_key`. The module is a package (`tigr_websocket/__init__.tg`) instead of one file, with the same import name. Migration: new code should use `WsConn`; the str API stays for existing users.

## Origin

Implemented from RFC 6455, with `tungstenite` (Rust, MIT OR Apache-2.0, 0.30.0, https://github.com/snapview/tungstenite-rs) and `gorilla/websocket` (Go, BSD-2-Clause, 1.5.3, https://github.com/gorilla/websocket) used as behavior references and to produce golden vectors; no source code was copied. Their license texts are in `LICENSE-UPSTREAM`. `coder/websocket` informed the limit and close-handshake design. Module license: MIT (`LICENSE`).
