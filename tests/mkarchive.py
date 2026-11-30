#!/usr/bin/env python3
"""Build test .tar.gz archives with exact control over their members.

Usage: mkarchive.py OUT.tar.gz [--age SECONDS] [--truncate] SPEC...

SPEC forms:
    path=text          regular file with that text ("path=" gives 0 bytes)
    path@/some/file    regular file with the content of /some/file
    path/              directory
    path->target       symbolic link

--age sets the archive's mtime to now minus SECONDS (negative = future).
--truncate cuts the finished archive in half (a corrupt download/write).
"""

import io
import os
import sys
import tarfile
import time


def main():
    args = sys.argv[1:]
    out = args.pop(0)
    age = None
    truncate = False
    specs = []
    while args:
        a = args.pop(0)
        if a == "--age":
            age = float(args.pop(0))
        elif a == "--truncate":
            truncate = True
        else:
            specs.append(a)
    with tarfile.open(out, "w:gz") as tf:
        for spec in specs:
            if "->" in spec:
                name, target = spec.split("->", 1)
                info = tarfile.TarInfo(name)
                info.type = tarfile.SYMTYPE
                info.linkname = target
                tf.addfile(info)
            elif spec.endswith("/"):
                info = tarfile.TarInfo(spec.rstrip("/"))
                info.type = tarfile.DIRTYPE
                info.mode = 0o755
                tf.addfile(info)
            else:
                if "@" in spec and "=" not in spec.split("@", 1)[0]:
                    name, src = spec.split("@", 1)
                    with open(src, "rb") as f:
                        data = f.read()
                else:
                    name, text = spec.split("=", 1)
                    data = text.encode()
                info = tarfile.TarInfo(name)
                info.size = len(data)
                info.mtime = int(time.time())
                tf.addfile(info, io.BytesIO(data))
    if truncate:
        size = os.path.getsize(out)
        with open(out, "r+b") as f:
            f.truncate(size // 2)
    if age is not None:
        t = time.time() - age
        os.utime(out, (t, t))


if __name__ == "__main__":
    main()
