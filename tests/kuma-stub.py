#!/usr/bin/env python3
"""Stub Uptime Kuma push endpoint for the test suite.

Records every push to a log file instead of forwarding it anywhere.

This is not cosmetic. While developing these checks we copied one for testing
and left the REAL push token in it. The simulated failure went straight to the
production monitor and turned it red. Tests must not be able to touch
monitoring -- that is structural, not a habit.

Usage:  kuma-stub.py <portfile> <logfile>

Binds 127.0.0.1 on a free port chosen by the OS and writes that port to
<portfile> once it is listening. GET /__ready answers 200 without logging.

Log format, one push per line, tab separated:  token  status  msg

The reply depends on a suffix of the token, so failure modes can be tested
without any shared state:
    <token>                 200 {"ok":true}             (like Kuma)
    <token>--notfound       404 {"ok":false,"msg":...}  (like Kuma, bad token)
    <token>--okfalse        200 {"ok":false}
    <token>--dupok          200 {"ok":false,"ok":true}  (duplicate key)
    <token>--http500        500 text/html
    <token>--badjson        200 <html>...
    <token>--empty          200 empty body
    <token>--hang           no reply for 30 s
    <token>--reset          connection closed without a reply
"""

import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

LOCK = threading.Lock()


def clean(text):
    return text.replace("\t", " ").replace("\n", " ").replace("\r", " ")


class Handler(BaseHTTPRequestHandler):
    def _reply(self, code, body, ctype="application/json"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802 (name fixed by http.server)
        u = urlparse(self.path)
        if u.path == "/__ready":
            self._reply(200, b'{"ready":true}')
            return
        q = parse_qs(u.query)
        token = u.path.rstrip("/").split("/")[-1]
        entry = "\t".join(
            clean(x)
            for x in (
                token,
                (q.get("status") or [""])[0],
                (q.get("msg") or [""])[0],
            )
        )
        with LOCK, open(self.server.logfile, "a", encoding="utf-8") as f:
            f.write(entry + "\n")

        mode = token.rsplit("--", 1)[1] if "--" in token else "ok"
        if mode == "notfound":
            self._reply(404, b'{"ok":false,"msg":"Monitor not found or not active."}')
        elif mode == "okfalse":
            self._reply(200, b'{"ok":false,"msg":"rejected"}')
        elif mode == "dupok":
            self._reply(200, b'{"ok":false,"ok":true}')
        elif mode == "http500":
            self._reply(500, b"<html>Internal Server Error</html>", "text/html")
        elif mode == "badjson":
            self._reply(200, b"<html>login</html>", "text/html")
        elif mode == "empty":
            self._reply(200, b"")
        elif mode == "hang":
            time.sleep(30)
        elif mode == "reset":
            self.close_connection = True
            self.connection.close()
        else:
            self._reply(200, b'{"ok":true}')

    def log_message(self, *args):
        pass  # stay quiet on stderr


def main():
    portfile, logfile = sys.argv[1], sys.argv[2]
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    server.logfile = logfile
    open(logfile, "a").close()
    tmp = portfile + ".tmp"
    with open(tmp, "w") as f:
        f.write(str(server.server_address[1]))
    os.replace(tmp, portfile)
    server.serve_forever()


if __name__ == "__main__":
    main()
