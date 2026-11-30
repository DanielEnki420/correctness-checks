#!/bin/bash
# TEMPLATE -- copy this to start a new correctness check.
#
# Don't ask whether it responds. Ask whether it still does its job.
#
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
cc_init CC_TOKEN_TEMPLATE          # name of the token variable in config.env

# Validate your own settings up front: a bad value is a config error (exit 2,
# pushed as down), never a silently skipped comparison.
cc_default TEMPLATE_TIMEOUT 20
cc_require_uint TEMPLATE_TIMEOUT 1 300

# 1. Do the real thing the service exists for.
# 2. Verify the RESULT, not the response code.
# 3. Any path where you cannot verify must call cc_fail -- never fall through.
#    (If you forget, the EXIT trap in common.sh pushes down and exits non-zero.)
# 4. Don't call cc_fail/cc_ok inside $(...): exit would only leave the subshell.

RESULT=$(cc_run "$TEMPLATE_TIMEOUT" some-command --that-actually-works)
rc=$?
cc_is_timeout "$rc" && cc_fail "command timed out"
[ "$rc" -eq 0 ] || cc_fail "command failed (exit $rc)"

[ -n "$RESULT" ] || cc_fail "empty result -- cannot verify, treating as failure"

grep -q "expected marker" <<< "$RESULT" \
  || cc_fail "result present but wrong: missing 'expected marker'"

cc_ok "did the real work, result verified"
