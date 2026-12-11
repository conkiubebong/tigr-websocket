# WebSocket loopback verification

The native localhost handshake accepts a response budget of 128 to 4096 bytes. Keep the default at 4096 bytes and verify an omitted limit against the repository's loopback fixture. The fixture covers one HTTP upgrade response. The session reads one response or frame per native socket read.

Pass the IPv4 loopback address to the Tigr TCP runtime for both supported host spellings. Confirm that refused connections leave the handle closed on native Windows and Linux.
