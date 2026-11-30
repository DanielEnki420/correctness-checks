#!/usr/bin/env python3
"""Verify that the newest backup archive is recent and really contains the file.

Usage:
  archive-check.py --dir DIR --glob '*.tar.gz' --marker data/db.sqlite3
                   --max-age-s 93600 [--min-bytes 1] [--match exact|suffix]
                   [--sqlite]

Checks, in order -- the first problem fails the check:
  1. at least one archive matches DIR/GLOB, and stat() works on all of them
  2. the newest one is a regular, non-empty file
  3. its modification time is not in the future and younger than --max-age-s
  4. it can be read to the end, including the compression trailer: a
     truncated archive, a wrong gzip CRC32/size or a missing trailer fail
     here (tarfile alone stops at the tar end marker and never reaches the
     gzip trailer, so a damaged one went unnoticed)
  5. it contains exactly the member path --marker (leading "./" ignored);
     "data/db.sqlite3.old" or "x/data/db.sqlite3" do NOT count unless
     --match suffix is given, which also accepts "<anything>/data/db.sqlite3"
  6. that member is a regular file of at least --min-bytes bytes
  7. with --sqlite: the member is a SQLite database that passes
     PRAGMA integrity_check

Exit 0 (pass, summary on stdout), 1 (fail, reason on stdout), 2 (usage).
"""

import argparse
import glob
import os
import sqlite3
import stat
import sys
import tarfile
import tempfile
import time
import zlib

try:
    import lzma

    LZMA_ERRORS = (lzma.LZMAError,)
except ImportError:  # Python built without lzma
    LZMA_ERRORS = ()

FUTURE_TOLERANCE_S = 300


class CheckFailedError(Exception):
    pass


def norm(name):
    while name.startswith("./"):
        name = name[2:]
    return name.lstrip("/").rstrip("/")


def human_age(seconds):
    seconds = int(seconds)
    return f"{seconds // 3600}h{(seconds % 3600) // 60:02d}m"


def newest_archive(directory, pattern):
    candidates = []
    for path in glob.glob(os.path.join(glob.escape(directory), pattern)):
        try:
            st = os.stat(path)
        except OSError as e:
            raise CheckFailedError(f"cannot stat {os.path.basename(path)}: {e.strerror}") from e
        candidates.append((st.st_mtime, path, st))
    if not candidates:
        raise CheckFailedError(f"no archive matching {pattern} in {directory}")
    candidates.sort(key=lambda c: (c[0], c[1]))
    return candidates[-1]


def check_sqlite(tf, member, name):
    src = tf.extractfile(member)
    if src is None:
        raise CheckFailedError(f"cannot extract {name}")
    with tempfile.TemporaryDirectory(prefix="cc-sqlite-") as tmp:
        dbfile = os.path.join(tmp, "db.sqlite3")
        with open(dbfile, "wb") as out:
            while True:
                chunk = src.read(1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)
        with open(dbfile, "rb") as f:
            if f.read(16) != b"SQLite format 3\x00":
                raise CheckFailedError(f"{name} is not a SQLite database (bad header)")
        try:
            con = sqlite3.connect(f"file:{dbfile}?mode=ro&immutable=1", uri=True)
            try:
                rows = con.execute("PRAGMA integrity_check").fetchall()
            finally:
                con.close()
        except sqlite3.DatabaseError as e:
            raise CheckFailedError(f"{name}: SQLite integrity check failed: {e}") from e
        if rows != [("ok",)]:
            first = "; ".join(str(r[0]) for r in rows[:3])
            raise CheckFailedError(f"{name}: SQLite integrity check failed: {first}")


def run(a):
    mtime, path, st = newest_archive(a.dir, a.glob)
    base = os.path.basename(path)
    if not stat.S_ISREG(st.st_mode):
        raise CheckFailedError(f"newest archive {base} is not a regular file")
    if st.st_size == 0:
        raise CheckFailedError(f"newest archive {base} is empty (0 bytes)")
    now = time.time()
    if mtime > now + FUTURE_TOLERANCE_S:
        raise CheckFailedError(
            f"newest archive {base} has a timestamp {human_age(mtime - now)} in the future "
            "-- clock or backup job broken, cannot judge its age"
        )
    age = max(0.0, now - mtime)
    if age >= a.max_age_s:
        raise CheckFailedError(
            f"newest archive is {human_age(age)} old (limit {human_age(a.max_age_s)}): {base}"
        )

    marker = norm(a.marker)
    found = None
    similar = []
    try:
        with tarfile.open(path, "r:*") as tf:
            members = 0
            for m in tf:  # iterating to the end detects truncation
                members += 1
                name = norm(m.name)
                if name == marker or (a.match == "suffix" and name.endswith("/" + marker)):
                    found = m  # last occurrence wins, like extraction does
                elif os.path.basename(name) == os.path.basename(marker) and len(similar) < 3:
                    similar.append(m.name)
            # Read the (decompressed) stream to its real end. Only then do
            # gzip/bz2/xz verify their checksums and length fields.
            while tf.fileobj.read(1024 * 1024):
                pass
            if members == 0:
                raise CheckFailedError(f"archive {base} contains no entries")
            if found is None:
                hint = f" (similar: {', '.join(similar)})" if similar else ""
                raise CheckFailedError(
                    f"archive valid but INCOMPLETE -- '{marker}' missing from {base}{hint}"
                )
            if not found.isreg():
                if found.isdir():
                    kind = "directory"
                elif found.issym() or found.islnk():
                    kind = "link"
                else:
                    kind = "special file"
                raise CheckFailedError(f"'{marker}' in {base} is a {kind}, not a regular file")
            if found.size < a.min_bytes:
                raise CheckFailedError(
                    f"'{marker}' in {base} is {found.size} bytes (minimum {a.min_bytes}) -- empty backup"
                )
            if a.sqlite:
                check_sqlite(tf, found, marker)
    except (tarfile.TarError, EOFError, OSError, zlib.error, *LZMA_ERRORS) as e:
        raise CheckFailedError(f"archive is corrupt, cannot read it to the end: {base} ({e})") from e

    extra = ", SQLite integrity ok" if a.sqlite else ""
    return f"{base}, {human_age(age)} old, contains {marker} ({found.size} bytes{extra})"


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--dir", required=True)
    p.add_argument("--glob", default="*.tar.gz")
    p.add_argument("--marker", required=True)
    p.add_argument("--max-age-s", type=int, required=True)
    p.add_argument("--min-bytes", type=int, default=1)
    p.add_argument("--match", choices=("exact", "suffix"), default="exact")
    p.add_argument("--sqlite", action="store_true")
    try:
        a = p.parse_args()
    except SystemExit:
        return 2
    if not norm(a.marker) or a.max_age_s <= 0 or a.min_bytes < 0:
        print("invalid arguments: empty marker or non-positive limits")
        return 2
    try:
        print(run(a))
        return 0
    except CheckFailedError as e:
        print(str(e))
        return 1


if __name__ == "__main__":
    sys.exit(main())
