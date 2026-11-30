#!/bin/bash
# Checks that an HTTP endpoint returns USABLE data, not merely a response.
#
# Why: health endpoints that hardcode {"ok":true} are common. They stay green
# while the database behind them is unreachable. Assert on a value you would
# actually miss.
#
# Requires a 2xx status (redirects are not followed -- a redirect to a login
# page is not data), a valid JSON body, and a real JSON number at the given
# path. A numeric *string* ("42"), true, null or NaN fail: the API changed.
# The body is limited to HTTP_MAX_BYTES while it is being downloaded, so an
# endless or huge response cannot fill the disk or run into the timeout.
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
cc_init CC_TOKEN_HTTP

cc_require_url HTTP_URL
cc_require_set HTTP_FIELD                     # dotted path, e.g. data.count
cc_default HTTP_MIN 1                         # value must be a number >= MIN
cc_default HTTP_TIMEOUT 15
cc_default HTTP_MAX_BYTES 1048576             # 1 MiB
cc_require_number HTTP_MIN
cc_require_uint HTTP_TIMEOUT 1 300
cc_require_uint HTTP_MAX_BYTES 1 104857600
[[ "$HTTP_FIELD" =~ ^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$ ]] \
  || cc_config_error "HTTP_FIELD='$HTTP_FIELD' is not a dotted path"
SHOWN=$(cc_redact_url "$HTTP_URL")

# URL via stdin (-K -): credentials in it stay out of `ps`. -q first: ignore
# ~/.curlrc. The body goes through `head -c`, which stops reading one byte
# past the limit; curl then fails with a write error and the transfer ends
# (--max-filesize alone only works when the server sends Content-Length).
# The status code comes from the response headers (-D).
cc_curl_url_config "$HTTP_URL" | cc_run $((HTTP_TIMEOUT + 5)) curl -q -sS -K - \
    --max-time "$HTTP_TIMEOUT" --proto '=http,https' --max-redirs 0 \
    --max-filesize "$HTTP_MAX_BYTES" -H 'Accept: application/json' \
    -D "$CC_TMP/headers" -o - 2>"$CC_TMP/err" \
  | head -c $((HTTP_MAX_BYTES + 1)) > "$CC_TMP/body"
ps=("${PIPESTATUS[@]}"); rc=${ps[1]}
[ "${ps[2]}" -eq 0 ] || cc_exec_error "could not store the response body (head exit ${ps[2]})"
size=$(wc -c < "$CC_TMP/body" | tr -d ' ')
if [ "$size" -gt "$HTTP_MAX_BYTES" ] || [ "$rc" -eq 63 ]; then
  cc_fail "$SHOWN response larger than $HTTP_MAX_BYTES bytes (HTTP_MAX_BYTES) -- transfer aborted"
elif cc_is_timeout "$rc"; then
  cc_fail "$SHOWN timed out"
elif [ "$rc" -ne 0 ]; then
  cc_fail "$SHOWN unreachable (curl exit $rc: $(head -c 120 "$CC_TMP/err" | tr '\n' ' '))"
fi
code=$(awk '/^HTTP\/[0-9.]+ [0-9][0-9][0-9]([ \r]|$)/{c=$2} END{print c}' "$CC_TMP/headers" 2>/dev/null | tr -d '\r')
[[ "$code" =~ ^2[0-9][0-9]$ ]] || cc_fail "$SHOWN answered HTTP ${code:-(no status line)}, expected 2xx"

out=$(cc_run 20 python3 "$CC_LIB/json-assert.py" "$HTTP_FIELD" "$HTTP_MIN" "$HTTP_MAX_BYTES" \
        < "$CC_TMP/body" 2>&1)
cc_finish_helper $? "$out"
