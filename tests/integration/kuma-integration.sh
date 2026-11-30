#!/bin/bash
# Integration test against a REAL Uptime Kuma -- a throwaway container that
# this script starts on 127.0.0.1 and removes again. It never talks to any
# other Kuma: KUMA_BASE is built here from the container's own port.
#
# What the stub-based suite cannot show, this does:
#   * Kuma really answers an accepted push with {"ok":true} and stores the
#     heartbeat with the status and the message the check sent;
#   * an unknown token and a paused monitor are refused (exit 3);
#   * a message with umlauts, &, #, %, + and quotes arrives unchanged.
#
# Needs: docker (pulls the image on first use), curl, python3.
#   tests/integration/kuma-integration.sh
#   KUMA_IMAGE=louislam/uptime-kuma:2 tests/integration/kuma-integration.sh
# Exit 0 = all assertions passed, 1 = failures, 2 = could not run.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
ADMIN_JS="$ROOT/tests/integration/kuma-admin.js"
# Pinned by digest: the multi-arch image of Uptime Kuma 2.5.12.
KUMA_IMAGE="${KUMA_IMAGE:-louislam/uptime-kuma:2@sha256:8e4b6bef96417ec98a35dc103c99cc64fc229a01e584e56d95d9004d2003c02a}"

die() { echo "kuma-integration: $*" >&2; exit 2; }
command -v docker >/dev/null || die "docker not found"
docker info >/dev/null 2>&1 || die "docker daemon not reachable"

RUN_ID="cc-it-$$-$RANDOM"
NAME="$RUN_ID"
W=$(mktemp -d "${TMPDIR:-/tmp}/cc-kuma-it.XXXXXX") || die "mktemp failed"
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1; rm -rf "$W"; }
trap cleanup EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [ -n "${2:-}" ] && printf '      %s\n' "$2"; }
rand() { python3 -c 'import secrets;print(secrets.token_urlsafe(18).replace("-","x").replace("_","y"))'; }

# ── Start Kuma ───────────────────────────────────────────────────────────────
echo "Starting throwaway Uptime Kuma ($KUMA_IMAGE)"
docker run -d --name "$NAME" -p 127.0.0.1::3001 "$KUMA_IMAGE" >/dev/null || die "docker run failed"
PORT=$(docker port "$NAME" 3001/tcp | sed -n 's/^127\.0\.0\.1:\([0-9]*\)$/\1/p' | head -1)
[[ "$PORT" =~ ^[0-9]+$ ]] || die "no port published"
URL="http://127.0.0.1:$PORT"

wait_http() {   # wait_http PATH SECONDS
  local i
  for ((i = 0; i < $2; i++)); do
    [ "$(curl -q -s -o /dev/null -w '%{http_code}' "$URL$1")" = 200 ] && return 0
    sleep 1
  done
  return 1
}
wait_http /setup-database-info 120 || die "Kuma did not start"
curl -q -sf -X POST -H 'Content-Type: application/json' -d '{"dbConfig":{"type":"sqlite"}}' \
  "$URL/setup-database" >/dev/null || die "database setup failed"
wait_http /api/entry-page 120 || die "Kuma did not come back after database setup"

ADMIN_PASS="It$(rand)9"
admin() { docker exec -i "$NAME" node - "$1" admin "$ADMIN_PASS" "${@:2}" < "$ADMIN_JS"; }
# The Socket.IO side can lag behind the HTTP side for a few seconds after
# the database setup: retry the account setup instead of guessing a delay.
for ((i = 0; ; i++)); do
  admin setup 2>"$W/setup.err" && break
  [ "$i" -lt 12 ] || die "admin setup failed: $(cat "$W/setup.err")"
  sleep 5
done

TOK_OK=$(rand); TOK_PAUSED=$(rand); TOK_UNKNOWN=$(rand)
ID_OK=$(admin add cc-ok "$TOK_OK") || die "creating monitor failed"
ID_PAUSED=$(admin add cc-paused "$TOK_PAUSED") || die "creating monitor failed"
admin pause "$ID_PAUSED" || die "pausing monitor failed"

# ── A minimal check tree: real lib/, temporary checks ────────────────────────
mkdir -p "$W/checks" "$W/home" "$W/locks"
ln -s "$ROOT/lib" "$W/lib"
write_check() {   # write_check NAME BODY
  # shellcheck disable=SC2016  # $0 must expand in the generated script
  printf '#!/bin/bash\nset -uo pipefail\n. "$(dirname "$0")/../lib/common.sh"\ncc_init CC_TOKEN_TEMPLATE\n%s\n' "$2" \
    > "$W/checks/$1.sh"
  chmod +x "$W/checks/$1.sh"
}
SPECIAL='Prüfung ok: Größe 5 % & 3 + 4 = 7 #1 "Zitat" ü/ß'
write_check pass "cc_ok \"\$CC_IT_MSG\""
write_check fail 'cc_fail "service broken: Ä&#%"'

run() {   # run CHECK TOKEN -> sets RC, OUT
  printf 'KUMA_BASE=%s/api/push\nCC_TOKEN_TEMPLATE=%s\n' "$URL" "$2" > "$W/config.env"
  chmod 600 "$W/config.env"
  OUT=$(env -i PATH="$PATH" HOME="$W/home" TMPDIR="$W" LC_ALL=C.UTF-8 \
          CC_CONFIG="$W/config.env" CC_LOCK_DIR="$W/locks" CC_IT_MSG="$SPECIAL" \
          "$W/checks/$1.sh" 2>&1)
  RC=$?
}
last_beat() { admin beats "$1" | tail -1; }
beat_field() {   # prints nothing when there is no heartbeat
  python3 -c 'import json,sys
try: print(json.loads(sys.stdin.read())[sys.argv[1]])
except Exception: pass' "$1"
}

echo
echo "Uptime Kuma $(docker exec "$NAME" node -p 'require("/app/package.json").version') on $URL"

# expect DESCRIPTION DETAIL COMMAND... : pass when COMMAND succeeds
expect() {
  local desc="$1" detail="$2"; shift 2
  if "$@"; then ok "$desc"; else bad "$desc" "$detail"; fi
}
has()    { [[ "$1" == *"$2"* ]]; }
hasnt()  { [[ "$1" != *"$2"* ]]; }

# 1. accepted push, special characters
run pass "$TOK_OK"
expect "passing check: exit 0" "exit $RC: $OUT" [ "$RC" -eq 0 ]
b=$(last_beat "$ID_OK")
expect "Kuma stored an UP heartbeat" "$b" [ "$(beat_field status <<<"$b")" = 1 ]
m=$(beat_field msg <<<"$b")
expect "message with umlauts, &, #, %, +, quotes arrived unchanged" "got: $m" [ "$m" = "$SPECIAL" ]

# 2. failing check, delivered
run fail "$TOK_OK"
expect "failing check: exit 1" "exit $RC: $OUT" [ "$RC" -eq 1 ]
b=$(last_beat "$ID_OK")
expect "Kuma stored a DOWN heartbeat" "$b" [ "$(beat_field status <<<"$b")" = 0 ]
m=$(beat_field msg <<<"$b")
expect "failure message arrived unchanged" "got: $m" [ "$m" = "service broken: Ä&#%" ]

# 3. unknown token: Kuma 404 {"ok":false}
run pass "$TOK_UNKNOWN"
expect "unknown token: exit 3 (not delivered)" "exit $RC: $OUT" [ "$RC" -eq 3 ]
expect "  ... Kuma's own reason is reported" "$OUT" has "$OUT" "Monitor not found or not active"
expect "  ... token not in the output" "(token leaked)" hasnt "$OUT" "$TOK_UNKNOWN"

# 4. paused monitor
run pass "$TOK_PAUSED"
expect "paused monitor: exit 3 (not delivered)" "exit $RC: $OUT" [ "$RC" -eq 3 ]
expect "  ... no heartbeat stored for the paused monitor" "" [ -z "$(admin beats "$ID_PAUSED")" ]

# 5. Kuma gone: transport error
docker stop -t 2 "$NAME" >/dev/null
run pass "$TOK_OK"
expect "Kuma stopped: exit 3" "exit $RC: $OUT" [ "$RC" -eq 3 ]

echo
echo "Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
