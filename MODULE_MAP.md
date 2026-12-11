# Module map

Public API and dependency map for **tigr-websocket** (import `tigr_websocket`).

## Capabilities

Install with `daomai install tigr-websocket`. No external Tigr packages. Verified targets: Windows x64 and Linux x64.

| Task | Public API | Source owner |
| --- | --- | --- |
| Frame header and frame codec, masking | `FrameHeader`, `decode_header`, `encode_header`, `encode_frame`, `mask_bytes`, `valid_close_code`, `OP_*`, `HDR_*` | `tigr_websocket/_frame.tg` |
| Connection state machine | `WsConn`, `WsEvent`, `ws_client`, `ws_server`, `EV_*`, `CLOSE_*`, `ROLE_*` | `tigr_websocket/_conn.tg` |
| UTF-8 validation and conversion | `Utf8State`, `utf8_validate`, `utf8_encode`, `utf8_decode` | `tigr_websocket/_utf8.tg` |
| Opening handshake | `server_accept`, `client_request`, `client_check_response`, `accept_key`, `generate_key`, `ServerHandshake`, `ClientHandshake`, `header_get`, `header_tokens`, `WS_GUID` | `tigr_websocket/_handshake.tg` |
| SHA-1 and Base64 | `sha1`, `b64_encode`, `b64_decode` | `tigr_websocket/_sha1.tg` |
| v0.1 str API and loopback session | `WsFrame`, `parse_frame`, `serialize_frame`, `websocket_accept_key`, `websocket_client_handshake`, `websocket_validate_handshake_response`, `WsSession`, `websocket_open_localhost`, `websocket_set_limits`, `websocket_send`, `websocket_receive`, `websocket_close` | `tigr_websocket/_legacy.tg` |

## Source ownership

- `tigr_websocket/__init__.tg` re-exports the public names.
- `_frame.tg` has no imports; `_utf8.tg` and `_sha1.tg` have none; `_conn.tg` imports `_frame`, `_utf8`; `_handshake.tg` imports `_sha1`; `_legacy.tg` imports `_frame`, `_handshake`.

## Dependencies

- `_legacy.tg` imports the built-in `net` (loopback session helpers only). No Tigr module dependencies; HTTP parsing is left to `tigr-http` (headers arrive as `dict[str, str]`).

## Consumers

- `DaoMaiViewPhone-Tigr/core/server/srv_ws.tg` imports `websocket_accept_key` (unchanged).
