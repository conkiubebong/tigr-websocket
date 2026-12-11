import socket
import subprocess
import sys

response = (b"HTTP/1.1 101 Switching Protocols\r\n"
            b"Upgrade: websocket\r\nConnection: Upgrade\r\n"
            b"Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n")
with socket.socket() as listener:
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    listener.settimeout(3)
    port = listener.getsockname()[1]
    with subprocess.Popen([sys.argv[1], str(port), sys.argv[2]]) as client:
        try:
            with listener.accept()[0] as connection:
                connection.settimeout(3)
                request = bytearray()
                while b"\r\n\r\n" not in request and len(request) < 4096:
                    received = connection.recv(4096)
                    if not received:
                        break
                    request.extend(received)
                assert b"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" in request
                connection.sendall(response)
            sys.exit(client.wait(timeout=3))
        except TimeoutError:
            code = client.poll()
            if code is None:
                client.kill()
                client.wait()
                raise
            print(f"Peer received no connection; client exit {code}")
            sys.exit(code or 90)
