#!/usr/bin/env python3
"""Normalise the full (non +short) output of dig or drill.

Reads the tool output on stdin and prints one key=value per line:

    rcode=NOERROR
    flags=qr rd ra ad
    answer=A 192.0.2.1
    answer=RRSIG A 13 2 300 ...

dig writes "status: NOERROR" and "flags: qr rd ra ad;", drill writes
"rcode: NOERROR" and "flags: qr rd ra ad ;". Both list records of the answer
section as  <name> <ttl> <class> <type> <rdata...>.

Exit 0 on success, 1 if the output contains no DNS response header (the tool
printed an error, timed out, or got a malformed reply).
"""

import re
import sys

HEADER = re.compile(r"^;; ->>HEADER<<- opcode: \S+, (?:status|rcode): ([A-Z0-9]+), id: \d+")
FLAGS = re.compile(r"^;; flags:([^;]*);")


def main():
    rcode = flags = None
    answers = []
    in_answer = False
    for line in sys.stdin.read().splitlines():
        if rcode is None:
            m = HEADER.match(line)
            if m:
                rcode = m.group(1)
            continue
        if flags is None:
            m = FLAGS.match(line)
            if m:
                flags = " ".join(m.group(1).split())
            continue
        if line.startswith(";; ANSWER SECTION:"):
            in_answer = True
            continue
        if in_answer:
            if not line.strip() or line.startswith(";"):
                break  # end of the first answer section
            parts = line.split()
            if len(parts) >= 5:
                answers.append(f"{parts[3].upper()} {' '.join(parts[4:])}")
    if rcode is None or flags is None:
        print("no DNS response header in resolver output")
        return 1
    print(f"rcode={rcode}")
    print(f"flags={flags}")
    for a in answers:
        print(f"answer={a}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
