#!/bin/bash
# shellcheck shell=bash disable=SC2016  # temp-check bodies are single-quoted on purpose
# lib/common.sh: push delivery, exit codes, config validation, locking, traps.

OK_CHECK=$(write_temp_check ok-check 'cc_ok "all fine"')
FAIL_CHECK=$(write_temp_check fail-check 'cc_fail "service broken"')

section "Kuma push delivery (audit P0-4)"
new_case "check passes, Kuma accepts"
write_config CC_TOKEN_TEMPLATE; run_check "$OK_CHECK"
expect_exit 0; expect_push up "all fine"

new_case "check fails, Kuma accepts"
write_config CC_TOKEN_TEMPLATE; run_check "$FAIL_CHECK"
expect_exit 1; expect_push down "service broken"

for mode in notfound okfalse http500 badjson empty reset; do
  new_case "check passes, Kuma answers '$mode'" "$mode"
  write_config CC_TOKEN_TEMPLATE; run_check "$OK_CHECK"
  expect_exit 3; expect_push up "all fine"; expect_output "DELIVERY FAILED"
  expect_no_output "$TOKEN" "the push token"
done

new_case "Kuma answers {\"ok\":false,\"ok\":true} (final audit 2)" dupok
write_config CC_TOKEN_TEMPLATE; run_check "$OK_CHECK"
expect_exit 3; expect_push up "all fine"; expect_output "duplicate key"

new_case "a .curlrc in HOME with a dead proxy does not affect the push (final audit 3)"
write_config CC_TOKEN_TEMPLATE
printf 'proxy = "http://127.0.0.1:1"\nfail\n' > "$T/home/.curlrc"
run_check "$OK_CHECK"; rm -f "$T/home/.curlrc"
expect_exit 0; expect_push up "all fine"

new_case "check fails, Kuma answers 404" notfound
write_config CC_TOKEN_TEMPLATE; run_check "$FAIL_CHECK"
expect_exit 3; expect_push down "service broken"; expect_output "HTTP 404"

new_case "Kuma hangs: push times out, exit 3" hang
write_config CC_TOKEN_TEMPLATE; run_check "$OK_CHECK"
expect_exit 3; expect_output "timed out"; expect_faster_than 15

new_case "Kuma unreachable (closed port)"
FREE_PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()')
KUMA_BASE_OVERRIDE="http://127.0.0.1:$FREE_PORT/api/push" write_config CC_TOKEN_TEMPLATE
run_check "$OK_CHECK"
expect_exit 3; expect_no_push; expect_output "transport error"

section "Configuration (audit P1-9)"
new_case "missing config file"
CFG=""; run_check "$OK_CHECK"
expect_exit 2; expect_no_push; expect_output "config not found"

new_case "placeholder token 'changeme'"
write_config CC_TOKEN_TEMPLATE; sed -i.bak "s/=$TOKEN\$/=changeme/" "$CFG"; rm -f "$CFG.bak"
run_check "$OK_CHECK"
expect_exit 2; expect_no_push; expect_output "placeholder"

new_case "shipped config.example.env is rejected until edited"
CFG="$T/cfg/example.env"; cp "$ROOT/config.example.env" "$CFG"; chmod 600 "$CFG"
sed -i.bak "s#^KUMA_BASE=.*#KUMA_BASE=http://127.0.0.1:$KUMA_PORT/api/push#" "$CFG"; rm -f "$CFG.bak"
run_check disk-smart.sh
expect_exit 2; expect_output "placeholder"

new_case "token with URL characters"
write_config CC_TOKEN_TEMPLATE; printf 'CC_TOKEN_TEMPLATE=abc/../x?y\n' >> "$CFG"
run_check "$OK_CHECK"
expect_exit 2; expect_output "cannot have"

new_case "KUMA_BASE not a URL"
write_config CC_TOKEN_TEMPLATE; printf 'KUMA_BASE=localhost:3001\n' >> "$CFG"
run_check "$OK_CHECK"
expect_exit 2; expect_output "KUMA_BASE"

new_case "world-writable config is not sourced"
write_config CC_TOKEN_TEMPLATE "touch '$T/sourced-$SEQ'"; chmod 666 "$CFG"
run_check "$OK_CHECK"
expect_exit 2; expect_no_push; expect_output "writable"
if [ -e "$T/sourced-$SEQ" ]; then _bad "config was executed anyway"; else _ok "config was not executed"; fi

new_case "group-writable config is not sourced"
write_config CC_TOKEN_TEMPLATE; chmod 620 "$CFG"
run_check "$OK_CHECK"
expect_exit 2; expect_no_push

new_case "world-readable config: warning, still runs"
write_config CC_TOKEN_TEMPLATE; chmod 644 "$CFG"
run_check "$OK_CHECK"
expect_exit 0; expect_push up; expect_output "world-readable"

new_case "invalid per-check setting is pushed as down, exit 2"
write_config CC_TOKEN_SMART; run_check disk-smart.sh SMART_WEAR_LIMIT=abc
expect_exit 2; expect_push down "SMART_WEAR_LIMIT"

new_case "missing timeout binary is a config error"
write_config CC_TOKEN_TEMPLATE
mkdir -p "$T/minpath"
for b in bash env dirname basename date python3 curl mktemp find cat rm id mkdir head tr sed; do
  ln -sf "$(command -v "$b")" "$T/minpath/$b"
done
(PATH="$T/minpath" run_check "$OK_CHECK"; echo "$RC" > "$T/rc")
RC=$(cat "$T/rc"); expect_exit 2; expect_output "timeout"

section "Operations: hangs, overlap, crashes (audit P1-10)"
SLOW_CHECK=$(write_temp_check slow-check 'touch "$TMPDIR/slow-started"; sleep 4; cc_ok "slow done"')
new_case "second run while first is active: exit 2, no push"
write_config CC_TOKEN_TEMPLATE
rm -f "$T/tmp/slow-started"
( run_check "$SLOW_CHECK"; echo "$RC" > "$T/slow.rc" ) &
SLOW_PID=$!
for _ in $(seq 1 50); do [ -e "$T/tmp/slow-started" ] && break; sleep 0.1; done
run_check "$SLOW_CHECK"
expect_exit 2; expect_output "BUSY"
wait "$SLOW_PID"
RC=$(cat "$T/slow.rc"); expect_exit 0; expect_push up "slow done"

new_case "lock is released after a run"
write_config CC_TOKEN_TEMPLATE; run_check "$SLOW_CHECK"
expect_exit 0

new_case "script error without a result is not a pass"
BUG_CHECK=$(write_temp_check bug-check 'echo "$UNDEFINED_VARIABLE"; cc_ok "unreachable"')
write_config CC_TOKEN_TEMPLATE; run_check "$BUG_CHECK"
expect_exit 2; expect_push down "without a result"

new_case "check falling off the end is not a pass"
END_CHECK=$(write_temp_check end-check 'true')
write_config CC_TOKEN_TEMPLATE; run_check "$END_CHECK"
expect_exit 2; expect_push down "without a result"

new_case "SIGTERM during the check is reported"
TERM_CHECK=$(write_temp_check term-check 'touch "$TMPDIR/term-started"; sleep 20 & wait; cc_ok "no"')
write_config CC_TOKEN_TEMPLATE; rm -f "$T/tmp/term-started"
( run_check "$TERM_CHECK"; echo "$RC" > "$T/term.rc" ) &
TP=$!
for _ in $(seq 1 50); do [ -e "$T/tmp/term-started" ] && break; sleep 0.1; done
pkill -TERM -f "$T/checks/term-check.sh"
wait "$TP"; RC=$(cat "$T/term.rc")
expect_exit 2; expect_push down "exit 143"

section "lib/json-field.py (unchanged helper, kept for compatibility)"
new_case "reads a nested field"
v=$(echo '{"data":{"count":42}}' | python3 "$ROOT/lib/json-field.py" data.count 2>/dev/null)
if [ "$v" = 42 ]; then _ok "returns 42"; else _bad "returned '$v'"; fi
new_case "missing field errors out"
echo '{"data":{}}' | python3 "$ROOT/lib/json-field.py" data.missing >/dev/null 2>&1
RC=$?; expect_exit 1

section "Hardening from the second review"
new_case "token never appears on curl's command line (ps)"
mkdir -p "$T/curlspy"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/curl-argv.log"\nexec "%s" "$@"\n' "$T" "$(command -v curl)" > "$T/curlspy/curl"
chmod +x "$T/curlspy/curl"; : > "$T/curl-argv.log"
write_config CC_TOKEN_TEMPLATE
(PATH="$T/curlspy:$PATH" run_check "$OK_CHECK"; echo "$RC" > "$T/rc")
RC=$(cat "$T/rc"); expect_exit 0; expect_push up "all fine"
if [ -s "$T/curl-argv.log" ] && ! grep -qF "$TOKEN" "$T/curl-argv.log"; then _ok "curl argv has no token"
else _bad "token visible in curl argv (or curl not called)"; fi

new_case "symlinked config: the real file is checked and used"
write_config CC_TOKEN_TEMPLATE; ln -sf "$CFG" "$T/cfg/link.env"; CFG="$T/cfg/link.env"
run_check "$OK_CHECK"
expect_exit 0; expect_push up

new_case "config in a world-writable directory is refused"
mkdir -p "$T/opendir"; chmod 777 "$T/opendir"
write_config CC_TOKEN_TEMPLATE; mv "$CFG" "$T/opendir/c.env"; CFG="$T/opendir/c.env"
run_check "$OK_CHECK"
expect_exit 2; expect_no_push; expect_output "directory can be modified"

new_case "world-writable lock directory is refused"
mkdir -p "$T/openlocks"; chmod 777 "$T/openlocks"
write_config CC_TOKEN_TEMPLATE; run_check "$OK_CHECK" CC_LOCK_DIR="$T/openlocks"
expect_exit 2; expect_push down "lock directory"

new_case "group-writable config directory (umask 002): warning only"
mkdir -p "$T/grpdir"; chmod 775 "$T/grpdir"
write_config CC_TOKEN_TEMPLATE; mv "$CFG" "$T/grpdir/c.env"; CFG="$T/grpdir/c.env"
run_check "$OK_CHECK"
expect_exit 0; expect_push up; expect_output "group-writable"

new_case "default lock directory is private (~/.cache, mode 700)"
write_config CC_TOKEN_TEMPLATE; run_check "$OK_CHECK" CC_LOCK_DIR=
expect_exit 0; expect_push up
if [ -n "$(find "$T/home/.cache/correctness-checks" -maxdepth 0 -perm 700 2>/dev/null)" ]; then _ok "created with mode 700"
else _bad "default lock dir missing or not 700"; fi

new_case "SMART_SOURCE outside test mode is refused"
write_config CC_TOKEN_SMART "SMART_SOURCE=/etc/hostname"
run_check disk-smart.sh CC_TEST_MODE=0
expect_exit 2; expect_push down "test hook"
