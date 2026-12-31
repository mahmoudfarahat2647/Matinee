"""Runs JavaScript in a page of the app's WebView, over its DevTools port.

A WebView answers there on emulator images built for testing (`userdebug`).
"""

import base64
import json
import os
import socket
import struct
import urllib.request


def encode_frame(payload):
    """Returns [payload] as one masked WebSocket text frame."""
    size = len(payload)
    if size < 126:
        header = struct.pack("!BB", 0x81, 0x80 | size)
    elif size < 1 << 16:
        header = struct.pack("!BBH", 0x81, 0x80 | 126, size)
    else:
        header = struct.pack("!BBQ", 0x81, 0x80 | 127, size)
    # The mask may be zero, which leaves the payload as it is.
    return header + b"\0\0\0\0" + payload


def read_message(read):
    """Returns the next text message; read(n) gives exactly n bytes."""
    message = b""
    while True:
        first, second = read(2)
        size = second & 0x7F
        if size == 126:
            size = struct.unpack("!H", read(2))[0]
        elif size == 127:
            size = struct.unpack("!Q", read(8))[0]
        payload = read(size)
        if first & 0x0F == 0x8:
            raise ConnectionError("DevTools closed the connection")
        if first & 0x0F > 0x2:  # A ping or pong, which may come in between.
            continue
        message += payload
        if first & 0x80:
            return message


def evaluate(port, address_part, expression, timeout=20):
    """Returns what [expression] gives in the page whose address has [address_part]."""
    with urllib.request.urlopen(
        f"http://127.0.0.1:{port}/json", timeout=timeout
    ) as answer:
        targets = json.load(answer)
    pages = [
        t for t in targets if t["type"] == "page" and address_part in t["url"]
    ]
    if not pages:
        raise LookupError(f"no page with {address_part!r} in {targets}")
    path = "/devtools/" + pages[0]["webSocketDebuggerUrl"].split("/devtools/", 1)[1]

    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as connection:
        with connection.makefile("rb") as stream:

            def read(size):
                data = stream.read(size)
                if len(data) != size:
                    raise ConnectionError("DevTools went away")
                return data

            key = base64.b64encode(os.urandom(16)).decode()
            connection.sendall(
                f"GET {path} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                "Upgrade: websocket\r\nConnection: Upgrade\r\n"
                f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n".encode()
            )
            status = stream.readline()
            if b" 101 " not in status:
                raise ConnectionError(f"DevTools refused: {status!r}")
            while stream.readline().strip():
                pass

            request = {
                "id": 1,
                "method": "Runtime.evaluate",
                "params": {
                    "expression": expression,
                    "awaitPromise": True,
                    "returnByValue": True,
                },
            }
            connection.sendall(encode_frame(json.dumps(request).encode()))
            while True:
                answer = json.loads(read_message(read))
                if answer.get("id") == 1:
                    break
    result = answer.get("result", {})
    if "error" in answer or "exceptionDetails" in result:
        raise RuntimeError(f"the page answered {answer}")
    return result["result"].get("value")
