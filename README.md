# tigr-websocket

Pure Tigr WebSocket frame codec, informed by Rust `tungstenite` and Go
`gorilla/websocket`. It provides bounded frame parsing and server-frame
serialization without opening sockets.

## Capabilities

Install with `daomai install tigr-websocket`. Imports: `tigr_websocket`. No external Tigr packages. Localhost sessions use the built-in `net` module. Verified targets: Windows x64 and Linux x64. See the [consumer example](#install-and-import).

| Task | Public API | Source owner |
| --- | --- | --- |
| Parse and unmask WebSocket frames or serialize unmasked server frames | `WsFrame`, `parse_frame`, `serialize_frame` | `tigr_websocket.tg` |
| Build and check basic upgrade handshakes | `websocket_accept_key`, `websocket_client_handshake`, `websocket_validate_handshake_response` | `tigr_websocket.tg` |
| Operate an experimental native loopback session | `WsSession`, `websocket_open_localhost`, `websocket_set_limits`, `websocket_send`, `websocket_receive`, `websocket_close` | `tigr_websocket.tg` |

The server-oriented codec reads one frame at a time. Experimental native loopback sessions do a single read per handshake or frame. They lack full stream assembly, client masking and a general client lifecycle.

## Install and import

```sh
daomai install tigr-websocket
```

The distribution exposes `tigr_websocket.tg` as `tigr_websocket`. Save this as `app.tg` and run `daomai run app.tg`:

```tigr
from tigr_websocket import WsFrame, serialize_frame

wire = serialize_frame(WsFrame(True, 1, False, "hello"))
assert wire == chr(129) + chr(5) + "hello"
print("WebSocket frame encoded")
```

Use the framing helpers for masking-aware frame parsing or unmasked server-frame serialization. The localhost session helpers are experimental and require native TCP. They use one read per response or frame and do not assemble a TCP stream. The handshake check is a basic protocol check. The session uses the same server-oriented codec and is unsuitable as a general WebSocket client.

```sh
daomai run --path . tests/websocket_probe.tg
daomai build tests/websocket_probe.tg --path . --release -o websocket-probe
```

The codec probe runs without a network connection. DaoMai 0.2.2 and 0.2.3 reject the SHA-1 helper under `run --strict` with E0406. `tests/websocket_native_probe.tg` checks local connection failure and session limits in a native build. Build `tests/default_handshake.tg` as a native executable and pass it to `python tests/default_handshake_peer.py /path/to/executable localhost` to check an actual loopback upgrade using the default limit. Licensed under [MIT](LICENSE).

## API reference

Import each symbol with `from tigr_websocket import <name>`. Frame wire strings use one character per byte in this API. Supply trusted, prevalidated components when constructing a handshake request.

| API | Behavior |
| --- | --- |
| `WsFrame(fin, opcode, masked, payload)` | Hold the FIN flag, opcode, source masking flag and payload. An opcode of `-1` denotes an invalid decode. |
| `parse_frame(raw, max_payload=1048576)` | Parse and unmask a frame up to 65,535 bytes and within the caller's limit. A framing failure returns opcode `-1`. The function reads one frame and does not report how many bytes it consumed. |
| `serialize_frame(frame, max_payload=1048576)` | Return one unmasked server frame or `""` on a detected invalid field or size. |
| `websocket_accept_key(sec_websocket_key)` | Calculate the response accept value from a caller-provided client key. |
| `websocket_client_handshake(path, host, sec_websocket_key)` | Format the HTTP upgrade request. An empty path becomes `/`. The caller supplies the key. |
| `websocket_validate_handshake_response(raw, sec_websocket_key)` | Check for the expected switching status and upgrade header text. Use a complete response from a trusted peer. |
| `WsSession()` | Create a closed handle with `ready=False` and default payload and handshake limits. |
| `websocket_open_localhost(host, port, path, key, max_handshake=4096)` | Attempt a native TCP handshake with a loopback peer. Use `127.0.0.1` or `localhost`. The handshake limit accepts 128 to 4096 bytes and defaults to 4096. A refused connection leaves the session closed. Check `ready` before use. |
| `websocket_set_limits(session, max_payload, max_handshake)` | Update limits on a closed session. Return false for an active session or out-of-range limits. |
| `websocket_send(session, frame)` | Send an unmasked serialized frame and return the native send count. Return `-1` if the session is closed or the frame is rejected. |
| `websocket_receive(session, max_payload=1048576)` | Read once and pass the result to the masked frame parser. A closed session or detected decode error gives opcode `-1`. |
| `websocket_close(session)` | Close its native handle if present and clear `ready`. |


## Module map

See [MODULE_MAP.md](MODULE_MAP.md) for source ownership, public API signatures and import/dependency edges.

