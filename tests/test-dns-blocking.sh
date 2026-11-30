#!/bin/bash
# shellcheck shell=bash
# checks/dns-blocking.sh + lib/resolver.sh against tests/dns-stub.py,
# once with dig and once with drill (audit P0-1, P0-2).

block_case() {  # block_case TOOL "desc" BLOCKED CONTROL EXIT up|down "msg" [VAR=value...]
  local tool="$1" desc="$2" blocked="$3" control="$4" want="$5" status="$6" msg="$7"; shift 7
  new_case "[$tool] $desc"
  write_config CC_TOKEN_BLOCKING
  run_check dns-blocking.sh RESOLVER_CMD="$tool" RESOLVER_PORT="$DNS_PORT" RESOLVER_TIMEOUT=1 \
    BLOCK_DOMAINS="$blocked" CONTROL_DOMAIN="$control" "$@"
  expect_exit "$want"; expect_push "$status" "$msg"
}

for tool in dig drill; do
  section "dns-blocking.sh with $tool"
  need_tool "$tool" || continue
  block_case $tool "0.0.0.0 + NXDOMAIN blocked, control resolves" ads-null.test,ads-nx.test control.test 0 up "2/2 blocked"
  block_case $tool "NODATA counts as blocked"            ads-nodata.test   control.test 0 up "1/1 blocked"
  block_case $tool "CNAME to a sinkhole is blocked"      ads-cname.test    control.test 0 up "1/1 blocked"
  block_case $tool "custom sinkhole IP via BLOCK_SINKHOLE_IPS" ads-sinkhole.test control.test 0 up "1/1 blocked" BLOCK_SINKHOLE_IPS=192.168.1.53
  block_case $tool "custom sinkhole IP NOT configured"   ads-sinkhole.test control.test 1 down "NOT blocked, resolves to 192.168.1.53"
  block_case $tool "domain resolves to a real IP"        ads-null.test,ads-real.test control.test 1 down "NOT blocked, resolves to 203.0.113.7"
  block_case $tool "one real IP among sinkholes"         ads-mixed.test    control.test 1 down "203.0.113.8"
  block_case $tool "SERVFAIL is NOT blocked (regression)" ads-sf.test      control.test 1 down "SERVFAIL is not a blocking answer"
  block_case $tool "timeout is NOT blocked (regression)" ads-drop.test     control.test 1 down "cannot verify, timeout"
  block_case $tool "garbage reply is NOT blocked"        ads-garbage.test  control.test 1 down "cannot verify"
  block_case $tool "REFUSED not accepted by default"     ads-refused.test  control.test 1 down "REFUSED is not a blocking answer"
  block_case $tool "REFUSED accepted when configured"    ads-refused.test  control.test 0 up "1/1 blocked" BLOCK_ACCEPT_RCODES=NOERROR,NXDOMAIN,REFUSED
  block_case $tool "control returns 0.0.0.0 (regression)" ads-null.test    control-null.test 1 down "over-blocking"
  block_case $tool "AAAA leak ignored by default"        ads-v6leak.test   control.test 0 up "1/1 blocked"
  block_case $tool "AAAA leak with BLOCK_CHECK_AAAA=1 (final audit 5)" ads-v6leak.test control.test 1 down "NOT blocked (AAAA), resolves to 2001:db8::7" BLOCK_CHECK_AAAA=1
  block_case $tool "AAAA sinkhole :: counts as blocked"  ads-v6null.test   control.test 0 up "1/1 blocked" BLOCK_CHECK_AAAA=1
  block_case $tool "AAAA NODATA / NXDOMAIN blocked"      ads-null.test,ads-nx.test control.test 0 up "2/2 blocked" BLOCK_CHECK_AAAA=1
  block_case $tool "AAAA: SERVFAIL is not blocked"       ads-sf.test       control.test 1 down "SERVFAIL" BLOCK_CHECK_AAAA=1
  block_case $tool "BLOCK_CHECK_AAAA invalid"            ads-null.test     control.test 2 down "BLOCK_CHECK_AAAA" BLOCK_CHECK_AAAA=yes
  block_case $tool "control NOERROR without address"     ads-null.test     control-empty.test 1 down "over-blocking"
  block_case $tool "control NXDOMAIN"                    ads-null.test     control-nx.test 1 down "NXDOMAIN"
  block_case $tool "control SERVFAIL"                    ads-null.test     control-sf.test 1 down "SERVFAIL"
  block_case $tool "control timeout"                     ads-null.test     control-drop.test 1 down "cannot verify, timeout"
  block_case $tool "blocking fails AND control fails: both reported" ads-real.test control-sf.test 1 down "control control-sf.test"
done

section "dns-blocking.sh: resolver process problems"
if need_tool dig; then
  block_case dig "resolver port honoured (wrong port = no answer)" ads-null.test control.test 1 down "cannot verify" RESOLVER_PORT=1
fi
block_case dig "resolver process crashes" ads-null.test control.test 1 down "exited 7" \
  RESOLVER_CMD="fail-resolver" RESOLVER_TOOL=dig
block_case dig "resolver prints no DNS response" ads-null.test control.test 1 down "unusable resolver output" \
  RESOLVER_CMD="garbage-resolver" RESOLVER_TOOL=drill
block_case dig "resolver hangs and ignores SIGTERM" ads-null.test control.test 1 down "process killed" \
  RESOLVER_CMD="hang-resolver" RESOLVER_TOOL=drill
expect_faster_than 20
block_case dig "RESOLVER_TOOL undetectable: config error" ads-null.test control.test 2 down "RESOLVER_TOOL" \
  RESOLVER_CMD="fail-resolver"
block_case dig "RESOLVER_PORT out of range: config error" ads-null.test control.test 2 down "RESOLVER_PORT" RESOLVER_PORT=70000
block_case dig "invalid domain name: config error" "ads;rm -rf" control.test 2 down "not a valid domain"
block_case dig "unknown BLOCK_ACCEPT_RCODES value" ads-null.test control.test 2 down "BLOCK_ACCEPT_RCODES" BLOCK_ACCEPT_RCODES=SERVFAIL
