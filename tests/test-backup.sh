#!/bin/bash
# shellcheck shell=bash
# checks/backup-archive.sh (audit P0-3, P1-10)

section "backup-archive.sh"
BK="$T/bk"
MK="$ROOT/tests/mkarchive.py"
M=data/db.sqlite3

# A real SQLite database, and a damaged copy of it.
python3 - "$T/good.db" "$T/corrupt.db" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("create table t (id integer primary key, v text)")
con.execute("create index iv on t(v)")
con.executemany("insert into t(v) values (?)", [(f"row-{i:05d}",) for i in range(3000)])
con.commit(); con.close()
data = bytearray(open(sys.argv[1], "rb").read())
page = 4096
for off in range(2 * page, 5 * page):   # overwrite three b-tree pages, headers included
    data[off] = 0x55
open(sys.argv[2], "wb").write(bytes(data))
PY

# backup_case "description" EXPECTED_EXIT up|down "msg" -- SPEC... [-- VAR=value...]
backup_case() {
  local desc="$1" want="$2" status="$3" msg="$4"; shift 4
  local -a specs=() vars=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do specs+=("$1"); shift; done
  [ $# -gt 0 ] && shift
  vars=("$@")
  new_case "$desc"
  rm -rf "$BK"; mkdir -p "$BK"
  python3 "$MK" "$BK/backup.tar.gz" ${specs[@]+"${specs[@]}"}
  write_config CC_TOKEN_BACKUP
  run_check backup-archive.sh BACKUP_DIR="$BK" BACKUP_MARKER="$M" ${vars[@]+"${vars[@]}"}
  expect_exit "$want"; expect_push "$status" "$msg"
}

backup_case "complete archive passes"             0 up   "contains data/db.sqlite3" "$M=payload"
backup_case "leading ./ in member names is fine"  0 up   "contains"                 "./$M=payload"
backup_case "valid archive WITHOUT marker"        1 down "INCOMPLETE"               "data/other=x"
backup_case "only data/db.sqlite3.old present"    1 down "INCOMPLETE"               "$M.old=x"
backup_case "only data/db.sqlite3.bak present"    1 down "INCOMPLETE"               "$M.bak=x"
backup_case "marker only below another directory" 1 down "INCOMPLETE"               "x/$M=x"
backup_case "...accepted with BACKUP_MARKER_MATCH=suffix" 0 up "contains"           "x/$M=x" -- BACKUP_MARKER_MATCH=suffix
backup_case "marker exists but is EMPTY (0 bytes)" 1 down "0 bytes"                 "$M="
backup_case "marker smaller than BACKUP_MIN_BYTES" 1 down "minimum 100"             "$M=tiny" -- BACKUP_MIN_BYTES=100
backup_case "marker is a directory"               1 down "directory"                "$M/"
backup_case "marker is a symlink"                 1 down "link"                     "$M->/etc/passwd"
backup_case "appended later copy is empty (last entry wins)" 1 down "0 bytes"       "$M=payload" "$M="
backup_case "archive without any entries"         1 down "no entries"
backup_case "truncated / corrupt archive"         1 down "corrupt"                  "$M=payload" "data/pad=$(printf '%2000s' x)" --truncate
backup_case "gzip CRC32 wrong, data intact (final audit 1)" 1 down "corrupt"         "$M=payload" --bad-crc
backup_case "gzip trailer missing (final audit 1)" 1 down "corrupt"                  "$M=payload" --no-trailer
backup_case "SQLite check: real database passes"  0 up   "integrity ok"             "$M@$T/good.db" -- BACKUP_SQLITE_CHECK=1
backup_case "SQLite check: not a database"        1 down "not a SQLite database"    "$M=just some text" -- BACKUP_SQLITE_CHECK=1
backup_case "SQLite check: corrupted database"    1 down "integrity check failed"   "$M@$T/corrupt.db" -- BACKUP_SQLITE_CHECK=1
backup_case "stale archive (30h, limit 26h)"      1 down "old (limit 26h00m)"       "$M=payload" --age 108000
backup_case "just inside the limit (25h59m)"      0 up   "25h59m old"               "$M=payload" --age 93540
backup_case "just past the limit (26h00m01s)"     1 down "26h00m old"               "$M=payload" --age 93601
backup_case "timestamp 7 days in the FUTURE"      1 down "in the future"            "$M=payload" --age -604800

new_case "newest archive wins over an older complete one"
rm -rf "$BK"; mkdir -p "$BK"
python3 "$MK" "$BK/old.tar.gz" "$M=payload" --age 7200
python3 "$MK" "$BK/new.tar.gz" "data/other=x" --age 60
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$BK" BACKUP_MARKER="$M"
expect_exit 1; expect_push down "new.tar.gz"

new_case "no archive at all"
rm -rf "$BK"; mkdir -p "$BK"
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$BK" BACKUP_MARKER="$M"
expect_exit 1; expect_push down "no archive"

new_case "zero-byte archive file"
rm -rf "$BK"; mkdir -p "$BK"; : > "$BK/empty.tar.gz"
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$BK" BACKUP_MARKER="$M"
expect_exit 1; expect_push down "empty (0 bytes)"

new_case "dangling symlink as archive: stat error is a failure"
rm -rf "$BK"; mkdir -p "$BK"; ln -s "$T/does-not-exist" "$BK/latest.tar.gz"
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$BK" BACKUP_MARKER="$M"
expect_exit 1; expect_push down "cannot stat"

new_case "BACKUP_DIR missing is a config error"
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$T/nope" BACKUP_MARKER="$M"
expect_exit 2; expect_push down "BACKUP_DIR"

new_case "BACKUP_MAX_AGE_H=0 is a config error"
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$BK" BACKUP_MARKER="$M" BACKUP_MAX_AGE_H=0
expect_exit 2; expect_push down "BACKUP_MAX_AGE_H"

new_case "BACKUP_MARKER unset is a config error"
write_config CC_TOKEN_BACKUP; run_check backup-archive.sh BACKUP_DIR="$BK"
expect_exit 2; expect_push down "BACKUP_MARKER"
