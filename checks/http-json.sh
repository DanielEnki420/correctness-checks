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
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
cc_init CC_TOKEN_HTTP

cc_require_url HTTP_URL
cc_require_set HTTP_FIELD                     # dotted path, e.g. data.count
cc_default HTTP_MIN 1                         # value must be a number >= MIN
cc_default HTTP_TIMEOUT 15
cc_require_number HTTP_MIN
cc_require_uint HTTP_TIMEOUT 1 300
[[ "$HTTP_FIELD" =~ ^[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$ ]] \
  || cc_config_error "HTTP_FIELD='$HTTP_FIELD' is not a dotted path"
SHOWN=$(cc_redact_url "$HTTP_URL")

# URL via stdin (-K -): credentials in it stay out of `ps`.
code=$(cc_curl_url_config "$HTTP_URL" | cc_run $((HTTP_TIMEOUT + 5)) curl -sS -K - \
         --max-time "$HTTP_TIMEOUT" --proto '=http,https' --max-redirs 0 \
         -H 'Accept: application/json' -o "$CC_TMP/body" -w '%{http_code}' 2>"$CC_TMP/err")
rc=$?
if cc_is_timeout "$rc"; then
  cc_fail "$SHOWN timed out"
elif [ "$rc" -ne 0 ]; then
  cc_fail "$SHOWN unreachable (curl exit $rc: $(head -c 120 "$CC_TMP/err" | tr '\n' ' '))"
fi
[[ "$code" =~ ^2[0-9][0-9]$ ]] || cc_fail "$SHOWN answered HTTP $code, expected 2xx"

out=$(cc_run 20 python3 "$CC_LIB/json-assert.py" "$HTTP_FIELD" "$HTTP_MIN" < "$CC_TMP/body" 2>&1)
cc_finish_helper $? "$out"
