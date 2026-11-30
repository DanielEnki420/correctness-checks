#!/bin/bash
# shellcheck shell=bash
# checks/dns-dnssec.sh + lib/resolver.sh against tests/dns-stub.py,
# once with dig and once with drill (audit P0-2, P1-8).

sec_case() {  # sec_case TOOL "desc" GOOD BAD EXIT up|down "msg" [VAR=value...]
  local tool="$1" desc="$2" good="$3" bad="$4" want="$5" status="$6" msg="$7"; shift 7
  new_case "[$tool] $desc"
  write_config CC_TOKEN_DNSSEC
  run_check dns-dnssec.sh RESOLVER_CMD="$tool" RESOLVER_PORT="$DNS_PORT" RESOLVER_TIMEOUT=1 \
    DNSSEC_GOOD="$good" DNSSEC_BAD="$bad" "$@"
  expect_exit "$want"; expect_push "$status" "$msg"
}

for tool in dig drill; do
  section "dns-dnssec.sh with $tool"
  need_tool "$tool" || continue
  sec_case $tool "validated + broken rejected"          signed.test broken.test 0 up "broken signature rejected"
  sec_case $tool "...with CD confirmation"              signed.test broken.test 0 up "rejected" DNSSEC_CD_CONFIRM=1
  sec_case $tool "CD confirmation: SERVFAIL not from validation" signed.test broken-dead.test 1 down "not caused by validation" DNSSEC_CD_CONFIRM=1
  sec_case $tool "CD answer for the broken domain claims 'ad' (final audit 6)" signed.test broken-adcd.test 1 down "cannot be trusted" DNSSEC_CD_CONFIRM=1
  sec_case $tool "no 'ad' flag: validation off"         unsigned.test broken.test 1 down "NOT validated"
  sec_case $tool "ad on NXDOMAIN is not a pass (regression)" signed-nx.test broken.test 1 down "NXDOMAIN, expected NOERROR"
  sec_case $tool "ad on NOERROR without data"           signed-nodata.test broken.test 1 down "without an A record"
  sec_case $tool "good domain SERVFAIL"                 signed-sf.test broken.test 1 down "SERVFAIL, expected NOERROR"
  sec_case $tool "good domain timeout"                  ads-drop.test broken.test 1 down "cannot verify"
  sec_case $tool "broken signature ACCEPTED"            signed.test broken-accepted.test 1 down "NOT rejected"
  sec_case $tool "bad domain NXDOMAIN is not SERVFAIL"  signed.test broken-nx.test 1 down "NXDOMAIN, expected SERVFAIL"
  sec_case $tool "bad domain REFUSED is not SERVFAIL"   signed.test broken-refused.test 1 down "REFUSED, expected SERVFAIL"
  sec_case $tool "bad domain timeout: cannot verify"    signed.test broken-drop.test 1 down "cannot verify rejection"
done

section "dns-dnssec.sh: resolver process problems"
sec_case dig "resolver crashes" signed.test broken.test 1 down "exited 7" \
  RESOLVER_CMD="fail-resolver" RESOLVER_TOOL=dig
sec_case dig "resolver hangs and ignores SIGTERM" signed.test broken.test 1 down "process killed" \
  RESOLVER_CMD="hang-resolver" RESOLVER_TOOL=dig
expect_faster_than 15
sec_case dig "DNSSEC_CD_CONFIRM=yes: config error" signed.test broken.test 2 down "DNSSEC_CD_CONFIRM" DNSSEC_CD_CONFIRM=yes
