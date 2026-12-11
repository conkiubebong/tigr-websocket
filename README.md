# tigr-websocket

WebSocket (RFC 6455) and permessage-deflate (RFC 7692) for Tigr: a sans-IO frame codec and connection state machine over `list[int]` bytes, a compression codec on top of it, and a socket adapter for clients and servers on `tigr-net` with the HTTP upgrade done by `tigr-http`.

## Capabilities

Install the core with `daomai install tigr-websocket` and import `tigr_websocket`; it needs no other Tigr module (the experimental v0.1 loopback helpers use the built-in `net`). The socket adapter and compression need more modules:

```sh
daomai install tigr-websocket
daomai install tigr-net-0.1.1 tigr-http-0.2.0 tigr-deflate-0.2.0 tigr-bytesutil-0.1.5   # adapter and compression only
```

`daomai install` does not fetch declared dependencies by itself, so tigr-deflate's own dependency `tigr-bytesutil` is listed too. Verified targets: windows-x64 and linux-x64.

| Task | Public API | Import |
| --- | --- | --- |
| Encode and decode frames of any size (masking, 16 and 64-bit lengths) | `encode_frame`, `encode_header`, `decode_header`, `mask_bytes`, `unmask_in_place`, `zeros`, `FrameHeader` | `tigr_websocket` |
| Run a connection: fragmentation, ping/pong, close handshake, UTF-8 check, limits | `ws_client`, `ws_server`, `WsConn`, `WsEvent`, `EV_*`, `CLOSE_*` | `tigr_websocket` |
| Validate UTF-8 incrementally, convert str and bytes | `Utf8State`, `utf8_validate`, `utf8_encode`, `utf8_decode` | `tigr_websocket` |
| Opening handshake from already parsed HTTP fields | `server_accept`, `client_request`, `client_check_response`, `client_check_upgrade`, `accept_key`, `generate_key` | `tigr_websocket` |
| Extension header parsing and permessage-deflate negotiation (pure strings) | `parse_extensions`, `pmd_server_negotiate`, `pmd_client_offer`, `pmd_client_accept`, `PmdConfig`, `PmdParams` | `tigr_websocket` |
| Compress and decompress messages (RFC 7692) over a `WsConn` | `Pmd`, `pmd_new`, `pmd_attach` | `tigr_websocket.permessage_deflate` |
| Client and server on sockets: blocking and poll-friendly, ping/pong, close handshake, limits, timeouts, keep-alive | `WsSocket`, `WsConfig`, `ws_connect`, `ws_accept`, `ws_server_socket`, `ws_client_socket`, `parse_ws_url`, `ST_*` | `tigr_websocket.netio` |
| Digest helpers used by the handshake | `sha1`, `b64_encode`, `b64_decode` | `tigr_websocket` |
| v0.1 str-based API (kept) | `WsFrame`, `parse_frame`, `serialize_frame`, `websocket_accept_key`, `websocket_client_handshake`, `websocket_validate_handshake_response`, `WsSession`, `websocket_open_localhost`, `websocket_set_limits`, `websocket_send`, `websocket_receive`, `websocket_close` | `tigr_websocket` |

Not included: TLS (`wss://` is refused with `-NET_E_UNSUPPORTED`), permessage-deflate window sizes below 15 bits (see Limits), other extensions.

## Examples

### Sans-IO core (runs anywhere, no sockets)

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

### permessage-deflate over the sans-IO core

```python
from tigr_websocket import ws_server, ws_client, PmdConfig, pmd_client_offer, pmd_server_negotiate, ROLE_SERVER, ROLE_CLIENT
from tigr_websocket.permessage_deflate import pmd_new, pmd_attach

cfg = PmdConfig()
cfg.enabled = True                          # level 1 by default; cfg.level = 6 for a better ratio
offer = pmd_client_offer(cfg)               # value of the client's Sec-WebSocket-Extensions header
params = pmd_server_negotiate(offer, cfg)   # server: pick an offer; params.response goes into the 101 answer
server, client = ws_server(), ws_client(entropy)
srv_pmd = pmd_new(ROLE_SERVER, params, cfg)
cli_pmd = pmd_new(ROLE_CLIENT, params, cfg)  # client: pmd_client_accept(answer_header, cfg) gives the params
pmd_attach(server, srv_pmd)
pmd_attach(client, cli_pmd)

cli_pmd.send_text(client, "hello hello hello hello")   # compressed when it is at least cfg.min_size bytes
server.feed(client.take_output())
for ev in srv_pmd.take_events(server):                 # compressed messages arrive inflated
    print(ev.text)
```

### Socket adapter: client and server

Build natively (`daomai build`, sockets do not work under `daomai run`). On Linux put the one-line `tigr_net_sys.tg` of tigr-net next to the program (`from tigr_net.linux.sys import *`, see its README).

```python
from tigr_net import listen
from tigr_websocket import EV_TEXT, EV_CLOSE
from tigr_websocket.netio import WsConfig, ws_connect, ws_accept

# client, blocking
cfg = WsConfig()
cfg.pmd.enabled = True                       # offer permessage-deflate
ws = ws_connect("ws://127.0.0.1:8080/chat", cfg)
if ws.state == ST_OPEN:
    ws.send_text("hello")
    ev = ws.recv(5000)                       # next event, kind 0 (EV_NONE) after 5 s of silence
    ws.close(1000, "bye")                    # closing handshake, then the TCP close

# server, blocking, one connection at a time
ln = listen("127.0.0.1:8080", 16)
conn = ln.accept()
ws = ws_accept(conn, cfg)                    # runs the upgrade through tigr-http, answers 101 (or 400, 403, 404, 426)
ev = ws.recv(-1)
```

A server that serves many sockets from one thread drives each `WsSocket` with `tigr_net.Poller` and never blocks:

```python
ws = ws_server_socket(conn, cfg)             # no I/O yet
poller.add(ws.fd(), token, ws.interest())
# when the poller says readable:  ws.on_readable()    one try_read; the handshake, frames, pongs and close echo run here
# when it says writable:          ws.on_writable()    one try_write of the queued output
while ws.has_event():
    ev = ws.next_event()
    ws.queue_text("echo")                    # queue only; poller.modify(ws.fd(), ws.interest()) afterwards
ws.tick()                                    # now and then: keep-alive pings, handshake and pong timeouts
if ws.is_finished(): ws.abort()              # closing handshake done and TCP drained
```

`tests/interop_server.tg` is a complete poll-driven echo server (plus a few test commands); `tests/test_net.tg` drives a server and a client in one process.

## API

| API | Behavior |
| --- | --- |
| `ws_client(entropy)` / `ws_server()` | Create `WsConn`. A client masks every frame and rejects masked server frames; a server requires masked client frames. |
| `conn.feed(data) -> int` | Add received bytes, process all complete frames, return the number of new events. Any chunking gives the same result. |
| `conn.take_events()` / `conn.take_output()` | Drain events (`WsEvent.kind`, `data`, `text`, `code`, `reason`, `compressed`) / bytes to send. |
| `conn.send_text(s)`, `send_binary(b)`, `send_message(binary, b)` | Send a whole message; split into frames of `max_send_frame` bytes when that is above 0. Return `False` when refused (closed, bad UTF-8, fragmented send open). |
| `conn.send_fragment(binary, b, fin)` | Send one frame of a message you build yourself; text is UTF-8 checked across fragments. Never compressed. |
| `conn.send_raw_message(binary, b, rsv1)` | Send bytes as one message without a text check, RSV1 on its first frame when `rsv1` (what `Pmd` uses). |
| `conn.send_ping(b)`, `send_pong(b)` | At most 125 bytes. |
| `conn.send_close(code, reason)` | Code 0 sends an empty close; otherwise a wire-legal code (1000-1003, 1007-1013, 3000-4999) and a reason of at most 123 bytes. |
| `conn.fail(code, why)` | Fail the connection from outside the frame layer: queue a close frame, one `EV_ERROR` event, refuse further input. |
| `conn.max_frame`, `conn.max_message` | Limits (defaults 16 MiB and 64 MiB, the tungstenite defaults). A frame whose header already exceeds them fails with 1009 before any payload is buffered. For compressed messages the limit applies to the inflated size (the compressed bytes may exceed it by 12.5 percent plus 1 KiB). |
| `conn.rsv1_ok` | True after `pmd_attach`: RSV1 is accepted on the first frame of a data message; RSV1 on control and continuation frames, and RSV2 and RSV3, stay protocol errors (1002). |
| `conn.auto_pong`, `conn.is_closed()` | Pong replies on/off; true after the closing handshake or a failure. |
| `conn.add_entropy(b)`, `conn.push_mask_bytes(b)`, `conn.fixed_mask` | Client mask keys: seeded xorshift128 by default; pushed bytes (4 per frame) override it; `fixed_mask` is for tests. |
| `encode_frame(fin, rsv, opcode, payload, mask)` | One frame as `list[int]`; `mask` is `[]` or 4 bytes. |
| `decode_header(buf, pos, end)` | `FrameHeader` with `status` `HDR_OK`, `HDR_INCOMPLETE` or `HDR_ERROR`; rejects reserved opcodes, fragmented or over-long control frames and a 64-bit length with the top bit set. |
| `server_accept(method, version, headers, protocols, extension="")` | Checks GET, HTTP/1.1, Upgrade, Connection, version 13 and a 16-byte key; returns `ServerHandshake(ok, status, error, key, protocol, offered_extensions, response)`. The client's `Sec-WebSocket-Extensions` is in `offered_extensions`; `extension` is added to the answer. Origin policy stays with the caller. |
| `client_request(host, path, key, protocols, extra_headers)` / `client_check_response(...)` / `client_check_upgrade(...)` | Client side. `client_check_response` refuses any extension in the answer; `client_check_upgrade` leaves it in `ClientHandshake.extensions` for `pmd_client_accept`. |
| `pmd_server_negotiate(header, cfg)` | Pick the first acceptable `permessage-deflate` offer (RFC 7692 section 7: unknown or repeated parameters and bad values are declined). `PmdParams.ok`, `.response` (the answer header), `.server_no_context_takeover`, `.client_no_context_takeover`. |
| `pmd_client_offer(cfg)` / `pmd_client_accept(header, cfg)` | The client's offer; the check of the server's answer (`error` set means close the connection). |
| `Pmd.send_message(conn, binary, data)`, `send_text`, `send_binary` | Compress (unless shorter than `cfg.min_size`) and queue on `conn`. |
| `Pmd.take_events(conn)` / `Pmd.decode_events(conn, events)` | Events with compressed messages inflated (in place for `decode_events`). A corrupt message fails the connection with 1007, an oversized one with 1009 (`conn.max_message` bounds the output, so a decompression bomb never allocates more). |
| `Pmd.compress(data)` / `Pmd.decompress(payload, limit)` | The raw codec: one sync-flushed DEFLATE stream with the trailing `00 00 ff ff` removed, an empty message is `[0]`. |
| `WsConfig` | `protocols`, `origins`, `path`, `add_header`, `pmd` (`PmdConfig`), `max_frame`, `max_message` (16 MiB), `max_send_frame`, `handshake_timeout_ms`, `write_timeout_ms`, `close_timeout_ms`, `ping_interval_ms`, `pong_timeout_ms`, `entropy`; `copy()`. |
| `ws_connect(url, cfg)`, `ws_accept(conn, cfg)` | Blocking client and server; return a `WsSocket` with `state` `ST_OPEN` or `ST_FAILED` (`err`, `err_text`). The `Conn` passed to `ws_accept` and the socket variants is handed over: the object you pass is marked closed. |
| `WsSocket.recv(timeout_ms)`, `recv_message(timeout_ms)` | Next event (`recv_message` skips ping and pong); `EV_NONE` on timeout or when finished. |
| `WsSocket.send_text`, `send_binary`, `send_message`, `send_ping`, `send_fragment`, `close(code, reason)`, `flush(timeout_ms)` | Blocking sends (write all within `write_timeout_ms`) and the closing handshake. |
| `WsSocket.queue_text`, `queue_binary`, `queue_ping`, `queue_pong`, `queue_close`, `try_flush`, `on_readable`, `on_writable`, `interest`, `fd`, `has_event`, `next_event`, `tick`, `is_finished`, `abort` | Poll-friendly calls: nothing blocks, readiness comes from `tigr_net.Poller`. After a failure or the closing handshake the socket sends a FIN and drains the peer until it closes or `close_timeout_ms` passes, so closing never resets the peer's connection. |

## Design

- Sans-IO state machine fed bytes, returning events and bytes, as in Rust `tungstenite`'s protocol layer and `h2`; the I/O adapter stays thin and is easy to test without sockets. The adapter has no virtual calls, no module variables and no floats (plain functions and concrete classes), so it builds for linux-x64 with DaoMai 0.2.4.
- Bytes are `list[int]`, not `str`. v0.1 used one character per byte and capped payloads at 65535, so it could not carry video frames. Lengths up to 2^63-1 are encoded and decoded; memory is bounded by the limits.
- Limits are checked from the frame header, so a hostile 4 GiB length costs nothing. Decompression is bounded by `max_message` per message (the inflater gets that cap), which is the whole defense against bombs: 3 MB of zeros that compress to a few KB are refused at the limit with close 1009 without inflating the rest (tested for single frames and for fragmented messages).
- Text is validated incrementally (a Hoehrmann-style range check per lead byte), failing on the first bad byte (close 1007), including a sequence split across fragments. Compressed text is validated after inflating. `gorilla/websocket` leaves this to the application; we follow `tungstenite` and the RFC.
- permessage-deflate is a layer around `WsConn`, not inside it: the core imports nothing, so the sans-IO core still installs alone and consumers that only use the handshake (the DaoMaiViewPhone server) pull no extra module. `WsConn` only knows RSV1 (`rsv1_ok`) and the `compressed` flag of an event; `Pmd` inflates and deflates. A message is one DEFLATE stream ended by a sync flush whose `00 00 ff ff` is not sent (RFC 7692 7.2.1); a context-takeover compressor keeps one `Deflater` for the whole connection, `*_no_context_takeover` uses a full flush (compressor) or a new `Inflater` (decompressor) per message. Short messages (`min_size`, default 32) and hand-fragmented sends go out plain, which the RFC allows per message.
- The HTTP upgrade is done by tigr-http (`PullSession` on the server, `ClientConn` on the client, `Headers`, `Request`, `Response`): request smuggling and header-injection defenses of that module apply, the server answers 101 through the same connection object and takes the bytes it had already read from `take_buffered()`.
- Sockets use tigr-net's non-blocking calls and `Poller`; the "blocking" calls are loops over the same primitives with deadlines, so there are no threads. No RNG is baked in: the caller supplies entropy. The default mask generator is xorshift128 seeded from it (or from the clock for the socket adapter), which is unpredictable enough for ordinary use but not a CSPRNG; pass CSPRNG bytes with `push_mask_bytes` or `WsConfig.entropy` if you face hostile proxies.
- `list[int]` costs 8 bytes per byte, so the hot paths use slices and in-place masking, and hand over buffers instead of copying. The module passes the ownership checker of `--strict` (parameters are borrowed, so buffers that are stored are copied once, and list fields are held in one-element boxes so that `pop` can move them out); see Tests for what that does to the build of programs that also import tigr-deflate.

## Limits

- `wss://` needs TLS, which is not part of this module.
- tigr-deflate has no window-bits setting, so the compressor always uses a 32 KiB window. A client offer with `server_max_window_bits` below 15 is declined (the next offer is tried, else no extension), and a server answer with `client_max_window_bits` is a handshake failure because we never offer it. We offer and accept `server_no_context_takeover` and `client_no_context_takeover`, and our decompressor accepts any window the peer chose. A preset window per message does not exist in RFC 7692 and is not needed.
- A message is compressed as a whole before it is split into frames; there is no incremental compression of a message that is still being produced.
- Autobahn|Testsuite was not run (it needs Python or Docker, which this environment does not use); its framing, fragmentation, UTF-8 and close-code categories are covered by the golden cases and the three oracles below.
- A server `WsSocket` handshake reads one HTTP request and ignores request bodies. `Origin` is checked against `WsConfig.origins` (exact match, empty list means any); authentication and cookies are the application's business (`request_headers` is available after the handshake).

## Performance

Measured with `daomai build --release` (v0.2.4, Windows x64, same machine, one run each; reproduce with `tests/bench_throughput.tg`, `tests/bench_pmd.tg`, `tests/bench_net.tg`). The first three rows are the sans-IO codec, the rest compression and sockets.

| Operation | Throughput |
| --- | --- |
| `mask_bytes` (mask or unmask, 1 MB) | about 80-95 MB/s |
| Plain codec: client send + server receive, 100 byte binary messages | about 140,000 messages/s |
| Plain codec: client send + server receive, 1 MB messages in 64 KiB frames (two masking passes) | about 21 MB/s |
| UTF-8 encode + validate | about 26 MB/s |
| permessage-deflate level 1, 1 MB JSON-like text (ratio 0.17): compress / decompress | 34 / 31 MB/s |
| permessage-deflate level 3, same text (ratio 0.16): compress / decompress | 26 / 33 MB/s |
| permessage-deflate level 6, same text (ratio 0.13): compress / decompress | 14 / 35 MB/s |
| permessage-deflate, 1 MB random bytes (stored, ratio 1.0003): compress / decompress | 8-10 / 25-30 MB/s |
| permessage-deflate level 1, 200 byte text messages with context takeover, send + receive | about 13,000 messages/s |
| Sockets, one process on loopback, plain: 100 byte echo round trips | about 11,800/s (WSL Debian: 15,900/s) |
| Sockets, plain: 1 MB message echoed (2 MB moved per round trip) | about 21-23 MB/s (WSL: 16-17) |
| Sockets, permessage-deflate: 100 byte echo round trips | about 4,600/s (WSL: 4,300/s) |
| Sockets, permessage-deflate: 1 MB compressible / random message echoed | about 14 / 5 MB/s (WSL: 14 / 4) |

These are ceilings of the `list[int]` representation on the current compiler and of tigr-deflate 0.2.0 (about 7 times slower than zlib at decoding); a native byte-buffer type would be several times faster. For reference, v0.2.0 measured the same codec rows at 95, 22 and 26 MB/s before the ownership changes; they are unchanged within noise.

## Tests

```sh
powershell -NoProfile -ExecutionPolicy Bypass -File tests/run_tests.ps1 -Daomai path\to\daomai.exe [-NoLinux] [-Interop] [-NoRust]
```

The script installs the four pinned modules with `daomai install` into a temporary project, then:

- `tests/test_conn.tg` (75 checks): RFC 6455 section 5.7 examples, SHA-1 and Base64 vectors, UTF-8 edge cases, round trips, 300 KB messages in odd chunks, fragmentation, failures and limits, close handshake, handshake helpers, v0.1 API.
- `tests/test_golden.tg` (288 checks, 71 decision cases): output of `tungstenite` 0.30.0 and `gorilla/websocket` 1.5.3 in `tests/golden/*.txt`: frame encodings and stream decoding, each also fed byte by byte. `tests/golden/regenerate.ps1` rebuilds the vectors. Documented differences from gorilla: it does not validate UTF-8 and accepts a one-byte close payload; we follow tungstenite.
- `tests/test_pmd.tg` (449 checks): extension parsing and negotiation (every RFC 7692 section 7 rule), round trips with and without context takeover in both directions at levels 0, 1, 3, 6 and 9 (empty, small, 70 KB, random, 100 KB of zeros), wire shape (RSV1 only on the first frame, no `00 00 ff ff` tail, the empty message is `00`), the plain-message threshold and mixing plain and compressed messages, protocol errors (RSV1 on control and continuation frames, RSV2 and RSV3, RSV1 without extension, corrupt DEFLATE, invalid UTF-8 after inflating), decompression bombs (single and fragmented, exactly at the limit and one byte over) and the vectors `tests/golden/pmd_gorilla.txt` (gorilla 1.5.3, 13 messages, fragmented large ones), `pmd_yawc.txt` (yawc 0.5.0 with context takeover) and `pmd_yawc_notakeover.txt`, each decoded whole, in 1000 byte pieces and in 7 byte pieces (`regenerate.ps1` rebuilds them from `tests/oracle`).
- `tests/test_net.tg` (168 checks, native): a Tigr client and a Tigr server over real loopback sockets, poll driven: plain and compressed (levels, no-takeover, only one side enabled), 1 MiB binary and large text messages, empty messages, ping/pong with payload, hand-made fragments with a ping between, the closing handshake, subprotocol choice, origin and path refusal (403, 404), the message limit (close 1009), a decompression bomb through the socket, recv timeouts, keep-alive failure of a silent peer, an abruptly closed peer (1006), URL parsing.
- `tests/interop.ps1` (`-Interop`): 27 cases per operating system in which this module talks to oracles in both directions: Tigr server against gorilla (plain and permessage-deflate, level 9, with and without an offer, frames of 1000 bytes), tungstenite (plain) and yawc (plain, permessage-deflate with and without context takeover); Tigr client against gorilla, tungstenite and yawc servers (plain, permessage-deflate, a client that asks for no takeover, a client without compression against a compressing server); size limits in both directions. Each scenario echoes text and binary messages (empty, 1 MiB compressible and random, 1 MiB text, 200 small messages in sequence, 70,000 bytes), fragmented sends and receives, pings in both directions, close codes in both directions (4001 from the client, 4002 from the server, an empty close frame), and the Tigr server's `!stats` answer proves that real messages went through permessage-deflate. Last run: all 54 cases passed (27 on Windows x64 natively, 27 on Linux x64 cross-built and run in WSL Debian with the Go oracle built for linux and the Rust oracle built for `x86_64-unknown-linux-musl`), 812 oracle checks.
- `tests/websocket_probe.tg`, `tests/websocket_native_probe.tg`: v0.1 API.
- Really run: Windows x64 (interpreter and native) and Linux x64 (`--target=linux`, executed in WSL Debian): test_conn, test_golden, test_pmd and test_net, plus the interop matrix on both. Not run: macOS, Android, Autobahn.
- `daomai run --strict` / `daomai build --strict`: the module's own files report no ownership error. The test programs, tigr-deflate and the other modules still do, so a whole program cannot pass the flag yet; filter the diagnostics to `./tigr_websocket/*` to check (`tests/run_tests.ps1` does not use the flag).

Oracles: Go `gorilla/websocket` 1.5.3 (`tests/oracle/go`), Rust `tungstenite` 0.30.0 and `yawc` 0.5.0 (`tests/oracle/rust`). tungstenite 0.30 has no permessage-deflate, so yawc (MPL-2.0, used as a test peer only: nothing of it is copied or shipped, its crate is downloaded by cargo at test time) is the second compression oracle. gorilla always answers `server_no_context_takeover; client_no_context_takeover`, so context takeover is exercised against yawc.

## Breaking changes

v0.3.0 removes no exported name and no documented behavior. Changes to know about:

- `WsConn` data frames with RSV1 are still a protocol error (1002) until `pmd_attach` sets `rsv1_ok`; RSV2 and RSV3 are always errors.
- Undocumented internals of `WsConn` changed: the attributes `outbuf` and `msg_data` are now `out_box` and `msg_box` (one-element lists). Use `take_output()` and `take_events()`.
- `server_accept` gained an optional last parameter `extension`; `ServerHandshake` gained `offered_extensions`; `ClientHandshake` gained `extensions`; `client_check_response` is unchanged.
- New: `tigr_websocket.permessage_deflate` and `tigr_websocket.netio` (they need tigr-deflate, tigr-net and tigr-http and are never imported by `tigr_websocket` itself), `PmdConfig`, `pmd_*`, `unmask_in_place`, `zeros`, `WsConn.fail`, `WsConn.send_raw_message`, `EV_NONE`.

v0.2.0 removed none of the v0.1 names. Behavior changes then: `parse_frame` and `serialize_frame` accept payloads above 65535 bytes (64-bit lengths) and reject reserved opcodes 4 to 7; `websocket_accept_key` uses `accept_key`. The module is a package (`tigr_websocket/__init__.tg`) with the same import name. Migration: new code should use `WsConn`; the str API stays for existing users.

## Origin

Implemented from RFC 6455 and RFC 7692, with `tungstenite` (Rust, MIT OR Apache-2.0, 0.30.0, https://github.com/snapview/tungstenite-rs) and `gorilla/websocket` (Go, BSD-2-Clause, 1.5.3, https://github.com/gorilla/websocket) used as behavior references and to produce golden vectors; `yawc` (Rust, MPL-2.0, 0.5.0, https://github.com/infinitefield/yawc) is used only as a second compression peer in the tests. No source code was copied from any of them. The upstream license texts of tungstenite and gorilla are in `LICENSE-UPSTREAM`. Module license: MIT (`LICENSE`).
