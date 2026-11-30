#!/usr/bin/env python3
"""Validate an Uptime Kuma push response read from stdin.

Kuma answers an accepted push with {"ok": true} and a rejected one (unknown
or paused monitor) with {"ok": false, "msg": "..."}. Anything else -- an HTML
login page from a reverse proxy, an empty body, invalid JSON -- means we cannot
tell whether the push arrived, so it counts as a delivery failure.

Exit 0 if accepted, 1 otherwise (reason on stdout).
"""

import json
import sys


def main():
    raw = sys.stdin.buffer.read(65537)
    if len(raw) > 65536:
        print("response too large to be a Kuma push answer")
        return 1
    text = raw.decode("utf-8", "replace").strip()
    if not text:
        print("empty response body")
        return 1
    try:
        data = json.loads(text)
    except ValueError:
        snippet = " ".join(text[:80].split())
        print(f"response is not JSON: {snippet!r}")
        return 1
    if not isinstance(data, dict):
        print("response is JSON but not an object")
        return 1
    if data.get("ok") is True:
        return 0
    msg = data.get("msg")
    detail = f": {msg}" if isinstance(msg, str) and msg else ""
    print(f"ok={json.dumps(data.get('ok'))}{detail}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
