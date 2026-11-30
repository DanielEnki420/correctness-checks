#!/usr/bin/env python3
"""Wait until a test stub answers.  Usage: ready.py <http|dns> <port> [seconds]"""

import socket
import struct
import sys
import time
import urllib.request


def http_ready(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/__ready", timeout=1) as r:
        return r.status == 200


def dns_ready(port):
    q = struct.pack("!6H", 0x4242, 0x0100, 1, 0, 0, 0) + b"\x05ready\x04stub\x00" + struct.pack("!HH", 1, 1)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(1)
        s.sendto(q, ("127.0.0.1", port))
        data, _ = s.recvfrom(512)
        return data[:2] == b"\x42\x42"


def main():
    kind, port = sys.argv[1], int(sys.argv[2])
    deadline = time.time() + (float(sys.argv[3]) if len(sys.argv) > 3 else 10)
    probe = http_ready if kind == "http" else dns_ready
    while time.time() < deadline:
        try:
            if probe(port):
                return 0
        except OSError:
            pass
        time.sleep(0.1)
    print(f"{kind} stub on port {port} not ready", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
