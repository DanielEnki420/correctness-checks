#!/bin/bash
# Reads NVMe SMART data and fails on the indicators that precede a real failure.
#
# Why: SSDs die with warning. percentage_used and media_errors rise before
# anything breaks. If nothing reads them, that warning is wasted -- and on a
# single-disk machine it is the only warning you get.
#
# Prefers structured output (`nvme smart-log -o json`) and falls back to the
# text output only if JSON is unavailable (nvme-cli built without json-c, or a
# sudoers rule that pins the exact text command). Either way all five fields
# are required and range-checked by lib/smart-eval.py; hex values such as
# "critical_warning : 0x1" are read correctly.
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
cc_init CC_TOKEN_SMART

cc_default SMART_DEVICE /dev/nvme0n1
cc_default SMART_WEAR_LIMIT 80
cc_default SMART_TIMEOUT 20
cc_require_uint SMART_WEAR_LIMIT 1 255
cc_require_uint SMART_TIMEOUT 1 300
[[ "$SMART_DEVICE" =~ ^/dev/[A-Za-z0-9/_.-]+$ ]] \
  || cc_config_error "SMART_DEVICE='$SMART_DEVICE' does not look like a device path"

# SMART_SOURCE lets tests feed a captured smart-log instead of real hardware.
# Outside the test suite it would report a static file as "healthy" forever,
# so it is refused unless CC_TEST_MODE=1.
SOURCE_NOTE=""
if [ -n "${SMART_SOURCE:-}" ]; then
  [ "${CC_TEST_MODE:-0}" = 1 ] \
    || cc_config_error "SMART_SOURCE is a test hook (needs CC_TEST_MODE=1): remove it from config/environment"
  { [ -f "$SMART_SOURCE" ] && [ -r "$SMART_SOURCE" ]; } || cc_fail "test source unreadable: $SMART_SOURCE"
  SMART=$(cat "$SMART_SOURCE")
  SOURCE_NOTE=" [test source]"
else
  SMART=$(cc_run "$SMART_TIMEOUT" sudo -n nvme smart-log -o json "$SMART_DEVICE" 2>"$CC_TMP/err")
  rc=$?
  if [ "$rc" -ne 0 ] || [[ "$SMART" != *"{"* ]]; then
    json_note="json: exit $rc"
    SMART=$(cc_run "$SMART_TIMEOUT" sudo -n nvme smart-log "$SMART_DEVICE" 2>"$CC_TMP/err")
    rc=$?
    if cc_is_timeout "$rc"; then
      cc_fail "reading SMART data timed out ($json_note) -- disk or controller hanging?"
    elif [ "$rc" -ne 0 ]; then
      cc_fail "cannot read SMART data ($json_note, text: exit $rc: $(head -c 120 "$CC_TMP/err" | tr '\n' ' ')) -- nvme-cli missing, sudo rule gone, or disk dead"
    fi
  fi
fi

out=$(printf '%s\n' "$SMART" | cc_run 20 python3 "$CC_LIB/smart-eval.py" "$SMART_WEAR_LIMIT" 2>&1)
cc_finish_helper $? "$out$SOURCE_NOTE"
