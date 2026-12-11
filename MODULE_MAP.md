# Module map

Public API and dependency map for **tigr-websocket**, checked against `tigr_websocket.tg`.

- Distribution/import identifiers: `tigr_websocket`

## Capabilities

Install with `daomai install tigr-websocket`. Imports: `tigr_websocket`. No external Tigr packages. Localhost sessions use the built-in `net` module. Verified targets: Windows x64 and Linux x64. See the [consumer example](README.md#install-and-import).

| Task | Public API | Source owner |
| --- | --- | --- |
| Parse and unmask WebSocket frames or serialize unmasked server frames | `WsFrame`, `parse_frame`, `serialize_frame` | `tigr_websocket.tg` |
| Build and check basic upgrade handshakes | `websocket_accept_key`, `websocket_client_handshake`, `websocket_validate_handshake_response` | `tigr_websocket.tg` |
| Operate an experimental native loopback session | `WsSession`, `websocket_open_localhost`, `websocket_set_limits`, `websocket_send`, `websocket_receive`, `websocket_close` | `tigr_websocket.tg` |

The server-oriented codec reads one frame at a time. Experimental native loopback sessions do a single read per handshake or frame. They lack full stream assembly, client masking and a general client lifecycle.

## Source ownership

- `tigr_websocket.tg`

## Public API

- `tigr_websocket.tg` — `WsFrame(fin, opcode, masked, payload)`, `WsSession()`
- `tigr_websocket.tg` — `parse_frame(raw: str, max_payload: int = 1048576)`
- `tigr_websocket.tg` — `serialize_frame(frame: WsFrame, max_payload: int = 1048576)`
- `tigr_websocket.tg` — `websocket_accept_key(sec_websocket_key: str)`
- `tigr_websocket.tg` — `websocket_client_handshake(path: str, host: str, sec_websocket_key: str)`
- `tigr_websocket.tg` — `websocket_close(session: WsSession)`
- `tigr_websocket.tg` — `websocket_open_localhost(host: str, port: int, path: str, key: str, max_handshake: int = 8192)`
- `tigr_websocket.tg` — `websocket_receive(session: WsSession, max_payload: int = 1048576)`
- `tigr_websocket.tg` — `websocket_send(session: WsSession, frame: WsFrame)`
- `tigr_websocket.tg` — `websocket_set_limits(session: WsSession, max_payload: int, max_handshake: int)`
- `tigr_websocket.tg` — `websocket_validate_handshake_response(raw: str, sec_websocket_key: str)`

## Dependencies

- `tigr_websocket.tg` → `net`
