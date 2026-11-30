#!/bin/bash
# Test suite. Never touches a real monitoring instance: every push goes to
# tests/kuma-stub.py on a free port of 127.0.0.1, every DNS query to
# tests/dns-stub.py, every HTTP request to tests/http-stub.py.
#
#   tests/run-tests.sh                   run everything available
#   CC_TEST_REQUIRE_ALL=1 tests/run-tests.sh   missing dig/drill is a failure (CI)
#   tests/run-tests.sh dns-blocking      run only tests/test-dns-blocking.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/cc-tests.XXXXXX")
PUSHES="$T/pushes.log"
. "$ROOT/tests/lib.sh"

cleanup() { stop_stubs; rm -rf "$T"; }
trap cleanup EXIT

start_stub KUMA_PORT http "$T/kuma.port" python3 "$ROOT/tests/kuma-stub.py" "$T/kuma.port" "$PUSHES"
start_stub HTTP_PORT http "$T/http.port" python3 "$ROOT/tests/http-stub.py" "$T/http.port"
start_stub DNS_PORT dns "$T/dns.port" python3 "$ROOT/tests/dns-stub.py" "$T/dns.port" "$ROOT/tests/zones.json"

printf '\n%scorrectness-checks test suite%s  (stubs on 127.0.0.1: kuma %s, http %s, dns %s)\n' \
  "$B" "$N" "$KUMA_PORT" "$HTTP_PORT" "$DNS_PORT"

for f in "$ROOT"/tests/test-*.sh; do
  name=$(basename "$f" .sh); name=${name#test-}
  [ $# -gt 0 ] && [[ " $* " != *" $name "* ]] && continue
  # shellcheck disable=SC1090
  . "$f"
done

summary
