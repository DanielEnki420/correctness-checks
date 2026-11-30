#!/usr/bin/env python3
"""Stub JSON API for testing checks/http-json.sh.

Usage:  http-stub.py <portfile>

Binds 127.0.0.1 on a free port and writes it to <portfile>. Every path below
returns a fixed response; anything else is 404.
"""

import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

J = "application/json"
ROUTES = {
    "/__ready": (200, J, b'{"ready":true}'),
    "/ok": (200, J, b'{"data":{"count":42}}'),
    "/zero": (200, J, b'{"data":{"count":0}}'),
    "/float": (200, J, b'{"data":{"count":2.5}}'),
    "/negative": (200, J, b'{"data":{"count":-3}}'),
    "/string": (200, J, b'{"data":{"count":"42"}}'),
    "/bool": (200, J, b'{"data":{"count":true}}'),
    "/null": (200, J, b'{"data":{"count":null}}'),
    "/object": (200, J, b'{"data":{"count":{"n":42}}}'),
    "/nan": (200, J, b'{"data":{"count":NaN}}'),
    "/list": (200, J, b'{"items":[{"n":7},{"n":9}]}'),
    "/missing": (200, J, b'{"data":{}}'),
    "/toplist": (200, J, b"[1,2,3]"),
    "/invalid": (200, J, b'{"data":{"count":42'),
    "/html": (200, "text/html", b"<html>login</html>"),
    "/empty": (200, J, b""),
    "/error500": (500, J, b'{"data":{"count":42}}'),
    "/error503": (503, J, b'{"data":{"count":42}}'),
    "/notfound": (404, J, b'{"data":{"count":42}}'),
    "/redirect": (302, J, b'{"data":{"count":42}}'),
    "/nocontent": (204, J, b""),
    "/dupkey": (200, J, b'{"data":{"count":0,"count":42}}'),
}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802 (name fixed by http.server)
        if self.path == "/hang":
            time.sleep(30)
            return
        if self.path == "/endless":
            # chunked, no Content-Length, never ends: only a limit enforced
            # DURING the transfer stops this before the timeout
            self.protocol_version = "HTTP/1.1"
            self.send_response(200)
            self.send_header("Content-Type", J)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            chunk = b"x" * 65536
            try:
                head = b'{"data":{"count":42},"pad":"'
                self.wfile.write(b"%x\r\n%s\r\n" % (len(head), head))
                while True:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
            except OSError:
                return
        if self.path == "/big":
            body = b'{"data":{"count":42},"pad":"' + b"x" * (2 * 1024 * 1024) + b'"}'
            code, ctype = 200, J
        else:
            code, ctype, body = ROUTES.get(self.path, (404, J, b"{}"))
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        if code == 302:
            self.send_header("Location", "/ok")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def log_message(self, *args):
        pass


def main():
    portfile = sys.argv[1]
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    tmp = portfile + ".tmp"
    with open(tmp, "w") as f:
        f.write(str(server.server_address[1]))
    os.replace(tmp, portfile)
    server.serve_forever()


if __name__ == "__main__":
    main()
