#!/bin/bash
# shellcheck shell=bash disable=SC2016  # quotes in messages are literal
# Test harness helpers, sourced by tests/run-tests.sh. Expects ROOT and T.
#
# Isolation rules, enforced here rather than by habit:
#   * every check runs under `env -i` -- nothing leaks in from the caller's
#     environment (no real KUMA_BASE, no real tokens, no real config.env)
#   * every config written points KUMA_BASE at the local stub on 127.0.0.1
#   * every case gets its own unique push token; assertions only look at pushes
#     carrying that token, and the suite fails on any push with a token it did
#     not issue

PASS=0; FAIL=0; SKIP=0
FAILED=(); SKIPPED=()
ISSUED_TOKENS=" "
SEQ=0
CASE=""; TOKEN=""; CFG=""; RC=""; ELAPSED=0
STUB_PIDS=""
if [ -t 1 ]; then G=$'\033[32m'; R=$'\033[31m'; Y=$'\033[33m'; B=$'\033[1m'; N=$'\033[0m'
else G=""; R=""; Y=""; B=""; N=""; fi

section() { printf '\n%s%s%s\n' "$B" "$1" "$N"; }

die() { printf '%sFATAL:%s %s\n' "$R" "$N" "$*" >&2; exit 2; }

# start_stub VAR http|dns PORTFILE COMMAND...: start, wait for port + readiness.
start_stub() {
  local var="$1" kind="$2" pf="$3" port; shift 3
  "$@" &
  STUB_PIDS="$STUB_PIDS $!"
  for _ in $(seq 1 100); do [ -s "$pf" ] && break; sleep 0.1; done
  [ -s "$pf" ] || die "stub did not start: $*"
  port=$(cat "$pf")
  python3 "$ROOT/tests/ready.py" "$kind" "$port" 10 || die "stub not ready: $*"
  printf -v "$var" '%s' "$port"
}

stop_stubs() {
  local p
  for p in $STUB_PIDS; do kill "$p" 2>/dev/null; done
  for p in $STUB_PIDS; do wait "$p" 2>/dev/null; done
  STUB_PIDS=""
}

# new_case "description" [token-mode]: fresh token and config for one case.
new_case() {
  SEQ=$((SEQ + 1))
  CASE="$1"
  TOKEN="tok$$x${SEQ}x$RANDOM"
  [ -n "${2:-}" ] && TOKEN="$TOKEN--$2"
  ISSUED_TOKENS="$ISSUED_TOKENS$TOKEN "
  CFG=""
}

# write_config TOKEN_VAR [extra config lines...]
write_config() {
  local var="$1" line; shift
  CFG="$T/cfg/case$SEQ.env"
  mkdir -p "$T/cfg"
  {
    printf 'KUMA_BASE=%s\n' "${KUMA_BASE_OVERRIDE:-http://127.0.0.1:$KUMA_PORT/api/push}"
    printf '%s=%s\n' "$var" "$TOKEN"
    for line in "$@"; do printf '%s\n' "$line"; done
  } > "$CFG"
  chmod 600 "$CFG"
}

_assert_local_config() {
  local base
  base=$(grep -E '^KUMA_BASE=' "$CFG" | tail -1 | cut -d= -f2-)
  case "$base" in
    http://127.0.0.1:*) ;;
    *://*|*.*.*) die "refusing to run: test config points KUMA_BASE at '$base' (only 127.0.0.1 stubs allowed)" ;;
    *) ;;  # not a URL at all: the check must reject it before any push
  esac
}

# run_check SCRIPT [VAR=value...]: SCRIPT is a name in checks/ or an absolute path.
run_check() {
  local script="$1" start; shift
  case "$script" in /*) ;; *) script="$ROOT/checks/$script" ;; esac
  [ -n "$CFG" ] && _assert_local_config
  mkdir -p "$T/home" "$T/tmp" "$T/locks"
  start=$(date +%s)
  env -i PATH="$ROOT/tests/fakes:$PATH" HOME="$T/home" TMPDIR="$T/tmp" LC_ALL=C \
    CC_CONFIG="${CFG:-$T/no-config.env}" CC_LOCK_DIR="$T/locks" \
    CC_KILL_AFTER=1 CC_PUSH_TIMEOUT=3 CC_TEST_MODE=1 "$@" "$script" >"$T/out" 2>"$T/err"
  RC=$?
  ELAPSED=$(( $(date +%s) - start ))
}

_ok()  { PASS=$((PASS + 1)); printf '  %s✓%s %s -- %s\n' "$G" "$N" "$CASE" "$1"; }
_bad() {
  FAIL=$((FAIL + 1)); FAILED+=("$CASE -- $1")
  printf '  %s✗%s %s -- %s\n' "$R" "$N" "$CASE" "$1"
  sed 's/^/        | /' "$T/out" "$T/err" 2>/dev/null | head -8
}

pushes() { awk -F'\t' -v t="$TOKEN" '$1 == t' "$PUSHES"; }

expect_exit() {
  if [ "$RC" = "$1" ]; then _ok "exit $1"; else _bad "exit $RC, expected $1"; fi
}

# expect_push up|down [message-substring]: exactly one push with this token.
expect_push() {
  local lines count status msg
  lines=$(pushes)
  count=$(printf '%s' "$lines" | grep -c . )
  if [ "$count" -ne 1 ]; then _bad "expected exactly 1 push for this token, got $count"; return; fi
  status=$(printf '%s' "$lines" | cut -f2)
  msg=$(printf '%s' "$lines" | cut -f3)
  if [ "$status" != "$1" ]; then _bad "pushed '$status', expected '$1' (msg: $msg)"; return; fi
  if [ -n "${2:-}" ] && [[ "$msg" != *"$2"* ]]; then
    _bad "push message '$msg' does not contain '$2'"; return
  fi
  _ok "pushed $1${2:+ with '$2'} to its own token"
}

expect_no_push() {
  local count
  count=$(pushes | grep -c .)
  if [ "$count" -eq 0 ]; then _ok "nothing pushed"; else _bad "expected no push, got $count"; fi
}

expect_output() {
  if grep -qF -- "$1" "$T/out" "$T/err"; then _ok "output mentions '$1'"
  else _bad "output does not mention '$1'"; fi
}

expect_no_output() {
  if grep -qF -- "$1" "$T/out" "$T/err"; then _bad "output must not contain '$1'"
  else _ok "output does not contain ${2:-'$1'}"; fi
}

expect_faster_than() {
  if [ "$ELAPSED" -lt "$1" ]; then _ok "finished in ${ELAPSED}s (< $1s)"
  else _bad "took ${ELAPSED}s, limit $1s"; fi
}

skip_case() { SKIP=$((SKIP + 1)); SKIPPED+=("$1"); printf '  %s-%s SKIPPED: %s\n' "$Y" "$N" "$1"; }

# need_tool NAME: 0 if available. Missing tools are a FAILURE when
# CC_TEST_REQUIRE_ALL=1 (CI), otherwise the dependent tests are skipped and
# listed in the summary.
need_tool() {
  command -v "$1" >/dev/null 2>&1 && return 0
  if [ "${CC_TEST_REQUIRE_ALL:-0}" = 1 ]; then
    CASE="environment"; _bad "required tool '$1' not installed"
  else
    skip_case "all $1 tests ($1 not installed)"
  fi
  return 1
}

# Write a throwaway check script that sources the real common.sh.
write_temp_check() {             # write_temp_check NAME BODY
  local f="$T/checks/$1.sh"
  mkdir -p "$T/checks"
  printf '#!/bin/bash\nset -uo pipefail\n. "%s/lib/common.sh"\ncc_init CC_TOKEN_TEMPLATE\n%s\n' \
    "$ROOT" "$2" > "$f"
  chmod +x "$f"
  printf '%s' "$f"
}

summary() {
  local stray
  # Any push whose token this run did not hand out means something escaped
  # the per-case isolation.
  stray=$(awk -F'\t' '{print $1}' "$PUSHES" | sort -u | while read -r t; do
    [[ "$ISSUED_TOKENS" == *" $t "* ]] || printf '%s ' "$t"; done)
  CASE="isolation"
  if [ -z "$stray" ]; then _ok "no push used a token outside this test run"
  else _bad "pushes with unknown tokens: $stray"; fi

  printf '\n%sResult%s  %s%d passed%s' "$B" "$N" "$G" "$PASS" "$N"
  [ "$FAIL" -gt 0 ] && printf ', %s%d failed%s' "$R" "$FAIL" "$N"
  [ "$SKIP" -gt 0 ] && printf ', %s%d skipped%s' "$Y" "$SKIP" "$N"
  printf '   (%s, bash %s, %s)\n' "$(uname -sm)" "${BASH_VERSION%%(*}" "$(python3 --version 2>&1)"
  if [ "$SKIP" -gt 0 ]; then printf '  Not executed:\n'; printf '    - %s\n' "${SKIPPED[@]}"; fi
  if [ "$FAIL" -gt 0 ]; then printf '  Failed:\n'; printf '    - %s\n' "${FAILED[@]}"; return 1; fi
  printf '  %sAll executed tests passed.%s\n' "$G" "$N"
}
