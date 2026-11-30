#!/bin/bash
# Verifies that the newest backup archive is RECENT and actually CONTAINS the
# file that makes it worth having -- as a real, non-empty file at exactly the
# expected path, and optionally as a SQLite database that passes
# PRAGMA integrity_check.
#
# Why: a backup script can abort halfway through and still leave a perfectly
# valid, fully extractable .tar.gz -- just without the database in it. `tar -tzf`
# returns 0 either way. We shipped empty Vaultwarden backups for nine days
# before anyone noticed, because every check only asked "is the archive
# readable?". A substring match on the listing is not enough either:
# "data/db.sqlite3.old" or a zero-byte "data/db.sqlite3" would pass it.
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
cc_init CC_TOKEN_BACKUP

cc_require_set BACKUP_DIR                 # where archives live
cc_require_set BACKUP_MARKER              # path that must exist inside
cc_default BACKUP_MAX_AGE_H 26
cc_default BACKUP_GLOB '*.tar.gz'
cc_default BACKUP_MIN_BYTES 1
cc_default BACKUP_MARKER_MATCH exact
cc_default BACKUP_SQLITE_CHECK 0
cc_default BACKUP_TIMEOUT 300
cc_require_uint BACKUP_MAX_AGE_H 1 8760
cc_require_uint BACKUP_MIN_BYTES 0 999999999
cc_require_uint BACKUP_TIMEOUT 10 86400
cc_require_enum BACKUP_MARKER_MATCH exact suffix
cc_require_bool BACKUP_SQLITE_CHECK
{ [ -d "$BACKUP_DIR" ] && [ -r "$BACKUP_DIR" ] && [ -x "$BACKUP_DIR" ]; } \
  || cc_config_error "BACKUP_DIR is not a readable directory: $BACKUP_DIR"
case "$BACKUP_GLOB" in */*) cc_config_error "BACKUP_GLOB must be a file pattern, not a path" ;; esac

args=(--dir "$BACKUP_DIR" --glob "$BACKUP_GLOB" --marker "$BACKUP_MARKER"
      --max-age-s $((BACKUP_MAX_AGE_H * 3600)) --min-bytes "$BACKUP_MIN_BYTES"
      --match "$BACKUP_MARKER_MATCH")
[ "$BACKUP_SQLITE_CHECK" = 1 ] && args+=(--sqlite)

out=$(cc_run "$BACKUP_TIMEOUT" python3 "$CC_LIB/archive-check.py" "${args[@]}" 2>&1)
cc_finish_helper $? "$out"
