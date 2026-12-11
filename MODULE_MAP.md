# Module map

Public API and dependency map for **tigr-websocket**, checked against `tigr_websocket.tg`.

- Distribution/import identifiers: `tigr_websocket`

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
