#!/bin/bash
# shellcheck shell=bash
# checks/disk-smart.sh + lib/smart-eval.py (audit P1-5, P1-6)

section "disk-smart.sh"
SM="$T/smart"; mkdir -p "$SM"

# nvme-cli text output (tabs as nvme-cli prints them)
cat > "$SM/ok.txt" <<'S'
Smart Log for NVME device:nvme0n1 namespace-id:ffffffff
critical_warning			: 0
temperature				: 36 °C (309 K)
available_spare				: 100%
available_spare_threshold		: 10%
percentage_used				: 3%
media_errors				: 0
S
# nvme-cli JSON output (`nvme smart-log -o json`), keys as in nvme-cli 2.x
cat > "$SM/ok.json" <<'S'
{"critical_warning":0,"temperature":309,"avail_spare":100,"spare_thresh":10,
 "percent_used":3,"endurance_grp_critical_warning_summary":0,
 "data_units_read":1234567,"media_errors":0,"num_err_log_entries":12}
S

smart_case() {  # smart_case "desc" EXIT up|down "msg" FILE [VAR=value...]
  local desc="$1" want="$2" status="$3" msg="$4" src="$5"; shift 5
  new_case "$desc"
  write_config CC_TOKEN_SMART
  run_check disk-smart.sh SMART_SOURCE="$src" "$@"
  expect_exit "$want"; expect_push "$status" "$msg"
}
derive() { sed "$1" "$SM/ok.$2" > "$SM/$3"; printf '%s' "$SM/$3"; }

smart_case "healthy disk (text)"                0 up   "healthy: wear 3%" "$SM/ok.txt"
smart_case "healthy disk (JSON)"                0 up   "[json]"           "$SM/ok.json"
smart_case "media errors (text)"                1 down "3 media errors"   "$(derive 's/^media_errors.*/media_errors : 3/' txt me.txt)"
smart_case "media errors (JSON)"                1 down "7 media errors"   "$(derive 's/"media_errors":0/"media_errors":7/' json me.json)"
smart_case "wear over limit"                    1 down "wear 85%"         "$(derive 's/^percentage_used.*/percentage_used : 85%/' txt w.txt)"
smart_case "wear over a custom limit"           1 down "wear 3%"          "$SM/ok.txt" SMART_WEAR_LIMIT=3
smart_case "spare below threshold"              1 down "below threshold"  "$(derive 's/^available_spare	.*/available_spare : 5%/' txt sp.txt)"
smart_case "critical_warning 0x1 in HEX (regression)" 1 down "critical_warning=0x01" "$(derive 's/^critical_warning.*/critical_warning : 0x1/' txt hex.txt)"
smart_case "critical_warning 0x04 names the bit" 1 down "reliability degraded" "$(derive 's/^critical_warning.*/critical_warning : 0x04/' txt hex4.txt)"
printf '{"critical_warning":4,' > "$SM/dup.json"; sed 's/^{//' "$SM/ok.json" >> "$SM/dup.json"
smart_case "duplicate JSON key hides a warning (final audit 2)" 1 down "duplicate key" "$SM/dup.json"
smart_case "critical_warning in JSON"           1 down "critical_warning=0x08" "$(derive 's/"critical_warning":0/"critical_warning":8/' json cw.json)"
smart_case "verbose JSON: critical_warning object" 1 down "critical_warning=0x02" "$(derive 's/"critical_warning":0/"critical_warning":{"value":2,"temp_threshold":1}/' json cwo.json)"
smart_case "threshold line BEFORE spare line (regression)" 1 down "spare blocks 5%" \
  "$(printf 'critical_warning : 0\navailable_spare_threshold : 10%%\navailable_spare : 5%%\npercentage_used : 0%%\nmedia_errors : 0\n' > "$SM/ord.txt"; printf '%s' "$SM/ord.txt")"
smart_case "available_spare_threshold missing (text, regression)" 1 down "available_spare_threshold" "$(derive '/^available_spare_threshold/d' txt nt.txt)"
smart_case "spare_thresh missing (JSON)"        1 down "available_spare_threshold" "$(derive 's/"spare_thresh":10,//' json nt.json)"
smart_case "percentage_used missing"            1 down "missing"          "$(derive '/^percentage_used/d' txt np.txt)"
smart_case "numeric STRING in JSON is rejected" 1 down "not an integer"   "$(derive 's/"media_errors":0/"media_errors":"0"/' json str.json)"
smart_case "boolean in JSON is rejected"        1 down "not an integer"   "$(derive 's/"media_errors":0/"media_errors":false/' json bool.json)"
smart_case "null in JSON is rejected"           1 down "not an integer"   "$(derive 's/"percent_used":3/"percent_used":null/' json null.json)"
smart_case "out-of-range spare (150%)"          1 down "outside 0..100"   "$(derive 's/"avail_spare":100/"avail_spare":150/' json range.json)"
smart_case "negative value"                     1 down "outside"          "$(derive 's/"media_errors":0/"media_errors":-1/' json neg.json)"
smart_case "garbage value in text"              1 down "unparseable"      "$(derive 's/^media_errors.*/media_errors : lots/' txt garb.txt)"
smart_case "duplicate field in text"            1 down "appears twice"    "$(cp "$SM/ok.txt" "$SM/dup.txt"; echo 'media_errors : 4' >> "$SM/dup.txt"; printf '%s' "$SM/dup.txt")"
smart_case "invalid JSON"                       1 down "invalid JSON"     "$(printf '{"critical_warning":0,' > "$SM/bad.json"; printf '%s' "$SM/bad.json")"
smart_case "empty output"                       1 down "empty"            "$(: > "$SM/empty.txt"; printf '%s' "$SM/empty.txt")"
smart_case "smartctl JSON is understood"        0 up   "healthy"          "$(printf '{"nvme_smart_health_information_log":{"critical_warning":0,"available_spare":100,"available_spare_threshold":10,"percentage_used":1,"media_errors":0}}' > "$SM/sc.json"; printf '%s' "$SM/sc.json")"
smart_case "smartctl text is understood"        1 down "2 media errors"   "$(printf 'Critical Warning:                   0x00\nAvailable Spare:                    100%%\nAvailable Spare Threshold:          10%%\nPercentage Used:                    1%%\nMedia and Data Integrity Errors:    2\n' > "$SM/sc.txt"; printf '%s' "$SM/sc.txt")"

section "disk-smart.sh via (fake) nvme-cli"
nvme_case() {  # nvme_case "desc" MODE EXIT up|down "msg"
  new_case "$1"
  write_config CC_TOKEN_SMART
  run_check disk-smart.sh FAKE_NVME_MODE="$2" FAKE_NVME_JSON="$SM/ok.json" FAKE_NVME_TEXT="$SM/ok.txt" "${@:6}"
  expect_exit "$3"; expect_push "$4" "$5"
}
nvme_case "JSON output preferred"                 json      0 up   "[json]"
nvme_case "falls back to text if -o json fails"   nojson    0 up   "[text]"
nvme_case "falls back to text if JSON is empty"   emptyjson 0 up   "[text]"
nvme_case "nvme-cli fails"                        fail      1 down "cannot read SMART data"
nvme_case "nvme-cli hangs and ignores SIGTERM"    hang      1 down "timed out" SMART_TIMEOUT=1
expect_faster_than 12

new_case "SMART_DEVICE that looks like an option"
write_config CC_TOKEN_SMART; run_check disk-smart.sh SMART_DEVICE="-x"
expect_exit 2; expect_push down "SMART_DEVICE"
