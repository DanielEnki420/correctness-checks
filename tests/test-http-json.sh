#!/bin/bash
# shellcheck shell=bash
# checks/http-json.sh + lib/json-assert.py (audit P1-7)

section "http-json.sh"
http_case() {  # http_case "desc" PATH FIELD EXIT up|down "msg" [VAR=value...]
  local desc="$1" path="$2" field="$3" want="$4" status="$5" msg="$6"; shift 6
  new_case "$desc"
  write_config CC_TOKEN_HTTP
  run_check http-json.sh HTTP_URL="http://127.0.0.1:$HTTP_PORT$path" HTTP_FIELD="$field" "$@"
  expect_exit "$want"; expect_push "$status" "$msg"
}

http_case "200 with numeric field passes"        /ok        data.count 0 up   "data.count = 42"
http_case "array index in path"                  /list      items.1.n  0 up   "items.1.n = 9"
http_case "float value compared correctly"       /float     data.count 0 up   "2.5"      HTTP_MIN=2.5
http_case "decimal minimum"                      /float     data.count 1 down "at least 3.5" HTTP_MIN=3.5
http_case "negative minimum allowed"             /negative  data.count 0 up   "-3"       HTTP_MIN=-5
http_case "value below minimum"                  /zero      data.count 1 down "expected at least 1"
http_case "HTTP 500 with matching JSON (regression)" /error500 data.count 1 down "HTTP 500"
http_case "HTTP 503"                             /error503  data.count 1 down "HTTP 503"
http_case "HTTP 404"                             /notfound  data.count 1 down "HTTP 404"
http_case "redirect is not followed"             /redirect  data.count 1 down "HTTP 302"
http_case "204 without body"                     /nocontent data.count 1 down "empty response body"
http_case "numeric STRING \"42\" (regression)"   /string    data.count 1 down "not a JSON number"
http_case "boolean true is not 1"                /bool      data.count 1 down "not a JSON number"
http_case "null"                                 /null      data.count 1 down "not a JSON number"
http_case "object instead of number"             /object    data.count 1 down "not a JSON number"
http_case "NaN"                                  /nan       data.count 1 down "not valid JSON"
http_case "field missing"                        /missing   data.count 1 down "missing"
http_case "path into a top-level array"          /toplist   data.count 1 down "missing"
http_case "truncated JSON"                       /invalid   data.count 1 down "not valid JSON"
http_case "HTML login page with 200"             /html      data.count 1 down "not valid JSON"
http_case "empty 200 body"                       /empty     data.count 1 down "empty response body"
http_case "oversized body"                       /big       data.count 1 down "larger than"
http_case "duplicate key (final audit 2)"        /dupkey    data.count 1 down "duplicate key"
http_case "endless chunked body (final audit 4)" /endless   data.count 1 down "larger than" HTTP_TIMEOUT=20
expect_faster_than 10
new_case "a .curlrc in HOME with a dead proxy is ignored (final audit 3)"
write_config CC_TOKEN_HTTP
printf 'proxy = "http://127.0.0.1:1"\n' > "$T/home/.curlrc"
run_check http-json.sh HTTP_URL="http://127.0.0.1:$HTTP_PORT/ok" HTTP_FIELD=data.count
rm -f "$T/home/.curlrc"
expect_exit 0; expect_push up "data.count = 42"
http_case "endpoint hangs"                       /hang      data.count 1 down "timed out" HTTP_TIMEOUT=1
expect_faster_than 10

new_case "connection refused"
write_config CC_TOKEN_HTTP
run_check http-json.sh HTTP_URL="http://127.0.0.1:${FREE_PORT:-9}/ok" HTTP_FIELD=data.count
expect_exit 1; expect_push down "unreachable"

new_case "credentials in the URL are not pushed"
write_config CC_TOKEN_HTTP
run_check http-json.sh HTTP_URL="http://user:s3cret@127.0.0.1:$HTTP_PORT/error500?apikey=s3cret" HTTP_FIELD=data.count
expect_exit 1
if pushes | grep -q s3cret; then _bad "secret leaked into the push message"; else _ok "secret not in push message"; fi

http_case "HTTP_MIN not a number: config error"  /ok data.count 2 down "HTTP_MIN" HTTP_MIN=abc
http_case "HTTP_URL not http(s): config error"   /ok data.count 2 down "HTTP_URL" HTTP_URL=file:///etc/passwd
http_case "HTTP_FIELD with spaces: config error" /ok "a b"      2 down "HTTP_FIELD"
