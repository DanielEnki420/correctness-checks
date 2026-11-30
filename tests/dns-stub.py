#!/usr/bin/env python3
"""Minimal authoritative-looking DNS stub for the DNS check tests (UDP only).

Usage:  dns-stub.py <portfile> <zones.json>

Binds 127.0.0.1 on a free UDP port and writes it to <portfile>. Each name in
zones.json maps to a behaviour:

    {"rcode": "NOERROR", "a": ["192.0.2.1"], "aaaa": [], "cname": "x.test",
     "ad": true, "rrsig": true, "drop": false, "garbage": false,
     "cd": {...behaviour used instead when the query has the CD bit set...}}

Unknown names get NXDOMAIN. The name "ready.stub" answers 127.0.0.1 and is
used as readiness probe. Standard library only, no external DNS package.
"""

import json
import os
import socket
import struct
import sys
import time

RCODES = {"NOERROR": 0, "FORMERR": 1, "SERVFAIL": 2, "NXDOMAIN": 3, "NOTIMP": 4, "REFUSED": 5}
T_A, T_CNAME, T_AAAA, T_OPT, T_RRSIG = 1, 5, 28, 41, 46


def encode_name(name):
    out = b""
    for label in name.rstrip(".").split("."):
        if label:
            out += bytes([len(label)]) + label.encode()
    return out + b"\x00"


def parse_query(data):
    qid, flags, qd, _an, _ns, ar = struct.unpack("!6H", data[:12])
    pos, labels = 12, []
    while data[pos]:
        n = data[pos]
        labels.append(data[pos + 1 : pos + 1 + n].decode("ascii", "replace"))
        pos += 1 + n
    pos += 1
    qtype, _qclass = struct.unpack("!HH", data[pos : pos + 4])
    question = data[12 : pos + 4]
    pos += 4
    do_bit = False
    for _ in range(ar):  # look for EDNS OPT to learn the DO bit
        if data[pos] != 0:
            break
        rtype, _cls, ttl, rdlen = struct.unpack("!HHIH", data[pos + 1 : pos + 11])
        if rtype == T_OPT:
            do_bit = bool(ttl & 0x8000)
        pos += 11 + rdlen
    return qid, flags, ".".join(labels).lower(), qtype, question, do_bit, ar > 0


def rr(rtype, rdata):
    return b"\xc0\x0c" + struct.pack("!HHIH", rtype, 1, 300, len(rdata)) + rdata


def rrsig(covered, signer):
    now = int(time.time())
    fixed = struct.pack("!HBBIIIH", covered, 13, 2, 300, now + 86400, now - 86400, 12345)
    return rr(T_RRSIG, fixed + encode_name(signer) + b"\x01" * 64)


def answer(data, zones):
    qid, qflags, qname, qtype, question, do_bit, has_edns = parse_query(data)
    b = {"a": ["127.0.0.1"]} if qname == "ready.stub" else zones.get(qname, {"rcode": "NXDOMAIN"})
    if qflags & 0x0010 and "cd" in b:
        b = b["cd"]
    if b.get("drop"):
        return None
    if b.get("garbage"):
        return struct.pack("!H", qid) + b"\xff\x00garbage"
    answers = []
    if b.get("cname"):
        answers.append(rr(T_CNAME, encode_name(b["cname"])))
    if qtype == T_A:
        answers += [rr(T_A, socket.inet_aton(ip)) for ip in b.get("a", [])]
    if qtype == T_AAAA:
        answers += [rr(T_AAAA, socket.inet_pton(socket.AF_INET6, ip)) for ip in b.get("aaaa", [])]
    if do_bit and b.get("rrsig") and answers:
        answers.append(rrsig(qtype, qname))
    flags = 0x8000 | (qflags & 0x0100) | 0x0080 | (qflags & 0x0010)
    if b.get("ad"):
        flags |= 0x0020
    flags |= RCODES[b.get("rcode", "NOERROR")]
    additional = []
    if has_edns:
        additional.append(b"\x00" + struct.pack("!HHIH", T_OPT, 1232, 0x8000 if do_bit else 0, 0))
    header = struct.pack("!6H", qid, flags, 1, len(answers), 0, len(additional))
    return header + question + b"".join(answers) + b"".join(additional)


def main():
    portfile, zonefile = sys.argv[1], sys.argv[2]
    with open(zonefile, encoding="utf-8") as f:
        zones = {k.lower().rstrip("."): v for k, v in json.load(f).items()}
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind(("127.0.0.1", 0))
    tmp = portfile + ".tmp"
    with open(tmp, "w") as f:
        f.write(str(sock.getsockname()[1]))
    os.replace(tmp, portfile)
    while True:
        data, addr = sock.recvfrom(4096)
        try:
            reply = answer(data, zones)
        except (struct.error, IndexError, KeyError, OSError, ValueError):
            continue  # malformed query: ignore, like a real server would
        if reply is not None:
            sock.sendto(reply, addr)


if __name__ == "__main__":
    main()
