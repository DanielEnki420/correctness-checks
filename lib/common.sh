#!/bin/bash
# shellcheck shell=bash
# Shared helpers for correctness checks.
# Source this at the top of every check:  . "$(dirname "$0")/../lib/common.sh"
#
# Exit codes (identical for every check):
#   0  check passed AND the "up" push was accepted by Kuma
#   1  check failed (a "down" push was accepted by Kuma)
#   2  configuration or execution error (pushed as "down" when possible),
#      or another run of the same check is still active (nothing pushed)
#   3  the result could not be delivered to Kuma (transport error, HTTP
#      error or a rejecting API answer) -- whatever the check found
#
# A check that cannot deliver its result never exits 0. A check that could
# not verify what it is supposed to verify never pushes "up".

CC_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# CONFIG_FILE holds KUMA_BASE plus one push token per check. Override the path
# so tests can point at a stub instead of the real monitoring instance.
CONFIG_FILE="${CC_CONFIG:-$CC_LIB/../config.env}"
CC_NAME="$(basename "$0" .sh)"

CC_EXIT_OK=0
CC_EXIT_FAIL=1
CC_EXIT_CONFIG=2
CC_EXIT_PUSH=3

CC_FINISHED=0      # set once a result was reported; the EXIT trap checks it
CC_CAN_PUSH=0      # set once KUMA_BASE and the token are validated
CC_TMP=""
CC_LOCK_MKDIR=""
CC_PUSH_ERROR=""
CC_TOKEN=""

cc_log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
cc_err() { printf '%s %s\n' "$(date '+%F %T')" "$*" >&2; }

# --- Reporting ---------------------------------------------------------------

# Remove the push token from anything we are about to print.
_cc_redact() {
  local s="$1"
  [ -n "$CC_TOKEN" ] && s="${s//"$CC_TOKEN"/<token>}"
  printf '%s' "$s"
}

# cc_push <up|down> <message>  -> 0 only if Kuma accepted the push.
# Sets CC_PUSH_ERROR on failure. Never exits.
cc_push() {
  local status="$1" msg="$2" code rc body errf reason
  CC_PUSH_ERROR=""
  if [ "$CC_CAN_PUSH" != 1 ]; then
    CC_PUSH_ERROR="push target not configured"
    return 1
  fi
  msg="${msg//[$'\t\r\n']/ }"
  msg="${msg:0:400}"
  body="$CC_TMP/push-body"
  errf="$CC_TMP/push-stderr"
  : > "$body"
  # The URL (with the token) goes to curl via stdin (-K -), not argv, so it
  # does not show up in `ps` for other local users. -q (must be the FIRST
  # option) makes curl ignore ~/.curlrc: a proxy, "fail" or "location" there
  # would otherwise change what this push does and where the token goes.
  code=$(cc_curl_url_config "$KUMA_BASE/$CC_TOKEN" | cc_run $((CC_PUSH_TIMEOUT + 5)) curl -q -sS -G -K - \
           --max-time "$CC_PUSH_TIMEOUT" --connect-timeout "$CC_PUSH_TIMEOUT" \
           --proto '=http,https' --max-redirs 0 \
           -o "$body" -w '%{http_code}' \
           --data-urlencode "status=$status" --data-urlencode "msg=$msg" 2>"$errf")
  rc=$?
  if [ "$rc" -ne 0 ]; then
    if cc_is_timeout "$rc"; then
      CC_PUSH_ERROR="transport error: push timed out"
    else
      CC_PUSH_ERROR="transport error: curl exit $rc: $(_cc_redact "$(head -c 200 "$errf" | tr '\n' ' ')")"
    fi
    return 1
  fi
  case "$code" in
    2[0-9][0-9]) ;;
    *) CC_PUSH_ERROR="HTTP $code from push endpoint"
       reason=$(python3 "$CC_LIB/kuma-response.py" < "$body" 2>/dev/null) \
         || CC_PUSH_ERROR="$CC_PUSH_ERROR ($(_cc_redact "$reason"))"
       return 1 ;;
  esac
  if ! reason=$(python3 "$CC_LIB/kuma-response.py" < "$body"); then
    CC_PUSH_ERROR="push rejected: $(_cc_redact "$reason")"
    return 1
  fi
  return 0
}

# _cc_report <up|down> <exit-code> <label> <message>
_cc_report() {
  local status="$1" code="$2" label="$3" msg="$4"
  CC_FINISHED=1
  if cc_push "$status" "$msg"; then
    if [ "$code" -eq 0 ]; then cc_log "$label: $msg"; else cc_err "$label: $msg"; fi
    exit "$code"
  fi
  cc_err "$label: $msg"
  cc_err "DELIVERY FAILED ($CC_PUSH_ERROR) -- Kuma did not receive '$status'"
  exit "$CC_EXIT_PUSH"
}

cc_ok() { _cc_report up "$CC_EXIT_OK" OK "$1"; }

# Every failure path ends here -- including "I could not perform the check".
# Treating "unable to verify" as success is the exact bug this project exists
# to prevent.
cc_fail() { _cc_report down "$CC_EXIT_FAIL" FAIL "$1"; }

# Misconfiguration is not a pass either: report it as down, exit 2.
cc_config_error() {
  if [ "$CC_CAN_PUSH" = 1 ]; then
    _cc_report down "$CC_EXIT_CONFIG" CONFIG "configuration error: $1"
  fi
  CC_FINISHED=1
  cc_err "CONFIG: $1 (nothing pushed: push target unusable)"
  exit "$CC_EXIT_CONFIG"
}

# Internal error of the check itself (helper crashed, unexpected output).
cc_exec_error() { _cc_report down "$CC_EXIT_CONFIG" ERROR "execution error: $1"; }

# cc_finish_helper <exit-code> <output>: map a lib/*.py helper result.
# Helpers exit 0 (pass), 1 (check failed) or 2 (usage); timeouts come from cc_run.
cc_finish_helper() {
  local rc="$1" out="$2"
  case "$rc" in
    0) cc_ok "$out" ;;
    1) cc_fail "$out" ;;
    124|137) cc_fail "timed out -- cannot verify, treating as failure" ;;
    *) cc_exec_error "helper exited $rc: ${out:-no output}" ;;
  esac
}

# Safety net: a check that ends without reporting (a bug, an unbound
# variable, a signal) must not look like a pass. Push down and exit non-zero.
_cc_on_exit() {
  local rc=$?
  if [ "$CC_FINISHED" != 1 ]; then
    CC_FINISHED=1
    [ "$rc" -eq 0 ] && rc=1
    local msg="check ended without a result (exit $rc) -- treating as failure"
    if cc_push down "$msg"; then
      cc_err "ERROR: $msg"; rc=$CC_EXIT_CONFIG
    else
      cc_err "ERROR: $msg"; cc_err "DELIVERY FAILED ($CC_PUSH_ERROR)"; rc=$CC_EXIT_PUSH
    fi
  fi
  [ -n "$CC_LOCK_MKDIR" ] && rm -rf "$CC_LOCK_MKDIR"
  [ -n "$CC_TMP" ] && rm -rf "$CC_TMP"
  exit "$rc"
}

# Print a curl config line for a URL (used with `curl -K -`).
cc_curl_url_config() {
  local u="${1//\\/\\\\}"
  u="${u//\"/\\\"}"
  printf 'url = "%s"\n' "$u"
}

# --- Running commands --------------------------------------------------------

# Run a command with a timeout and a hard kill if it ignores SIGTERM. Never let
# a hanging container silently stall a cron run.
# Returns the command's exit code, 124 on timeout, 137 if it had to be killed.
cc_run() {                        # cc_run <seconds> <command...>
  local secs="$1"; shift
  "$CC_TIMEOUT_BIN" -k "$CC_KILL_AFTER" "$secs" "$@"
}

cc_is_timeout() { [ "$1" -eq 124 ] || [ "$1" -eq 137 ]; }

# --- Configuration validation ------------------------------------------------

cc_default() {                    # cc_default NAME VALUE: set if unset or empty
  [ -n "${!1:-}" ] || printf -v "$1" '%s' "$2"
}

cc_require_set() {                # cc_require_set NAME
  [ -n "${!1:-}" ] || cc_config_error "$1 is not set"
}

cc_require_uint() {               # cc_require_uint NAME MIN MAX
  local v="${!1:-}"
  [[ "$v" =~ ^[0-9]{1,9}$ ]] || cc_config_error "$1='$v' is not a whole number"
  v=$((10#$v))
  { [ "$v" -ge "$2" ] && [ "$v" -le "$3" ]; } \
    || cc_config_error "$1=$v is outside the allowed range $2..$3"
  printf -v "$1" '%s' "$v"
}

cc_require_number() {             # cc_require_number NAME (decimal, may be negative)
  local v="${!1:-}"
  [[ "$v" =~ ^-?[0-9]{1,15}(\.[0-9]{1,15})?$ ]] || cc_config_error "$1='$v' is not a number"
}

cc_require_enum() {               # cc_require_enum NAME VALUE...
  local name="$1" v="${!1:-}" opt; shift
  for opt in "$@"; do [ "$v" = "$opt" ] && return 0; done
  cc_config_error "$name='$v' must be one of: $*"
}

cc_require_bool() { cc_require_enum "$1" 0 1; }

cc_require_url() {                # cc_require_url NAME
  [[ "${!1:-}" =~ ^https?://[^[:space:]]+$ ]] || cc_config_error "$1 must be an http(s) URL"
}

# Hide credentials and query strings when a URL ends up in a message.
cc_redact_url() {
  local u="${1%%\?*}"
  u=$(printf '%s' "$u" | sed -E 's#^(https?://)[^/@]*@#\1#')
  printf '%s' "$u"
}

# 0 if a FILE is writable by group or others.
_cc_others_can_write() {
  [ -n "$(find "$1" -maxdepth 0 \( -perm -0020 -o -perm -0002 \) 2>/dev/null)" ]
}

# 0 if a DIRECTORY lets any user replace its entries (world-writable without
# the sticky bit). Group-writable directories are common with Debian's
# user-private groups (umask 002) and only produce a warning.
_cc_dir_world_writable() {
  [ -n "$(find "$1" -maxdepth 0 -perm -0002 ! -perm -1000 2>/dev/null)" ]
}
_cc_dir_group_writable() {
  [ -n "$(find "$1" -maxdepth 0 -perm -0020 ! -perm -1000 2>/dev/null)" ]
}

_cc_owned_by_me_or_root() {
  [ -O "$1" ] || [ -n "$(find "$1" -maxdepth 0 -user 0 2>/dev/null)" ]
}

_cc_check_config_file() {
  local real dir
  [ -f "$CONFIG_FILE" ] || cc_config_error "config not found: $CONFIG_FILE"
  [ -r "$CONFIG_FILE" ] || cc_config_error "config not readable: $CONFIG_FILE"
  # The config is sourced, i.e. executed. If someone else can write to it --
  # or replace it via its directory -- they can run code as the user running
  # the checks. Symlinks are followed and the real file is checked.
  real=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$CONFIG_FILE") \
    || cc_config_error "cannot resolve config path: $CONFIG_FILE"
  dir=$(dirname "$real")
  if _cc_others_can_write "$real"; then
    cc_config_error "config is group- or world-writable, refusing to source it: $real (chmod 600)"
  fi
  _cc_owned_by_me_or_root "$real" \
    || cc_config_error "config is owned by another user, refusing to source it: $real"
  if _cc_dir_world_writable "$dir" || ! _cc_owned_by_me_or_root "$dir"; then
    cc_config_error "config directory can be modified by others, refusing to source: $dir"
  fi
  _cc_dir_group_writable "$dir" \
    && cc_err "WARNING: config directory $dir is group-writable -- make sure that group is only you"
  if [ -n "$(find "$real" -maxdepth 0 -perm -0004 2>/dev/null)" ]; then
    cc_err "WARNING: $CONFIG_FILE is world-readable and contains push tokens (chmod 600)"
  fi
}

_cc_is_placeholder() {
  local v
  v=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$v" in
    changeme|change-me|change_me|your-token|yourtoken|token|xxx*|todo|placeholder|"<"*">") return 0 ;;
  esac
  return 1
}

_cc_lock() {
  local dir f pid
  # Default: a private directory, not /tmp -- another local user must not be
  # able to pre-create or hold our lock file.
  dir="${CC_LOCK_DIR:-${XDG_RUNTIME_DIR:-${HOME:-}/.cache/correctness-checks}}"
  dir="${dir%/}"
  [ "$dir" != "/.cache/correctness-checks" ] || cc_config_error "HOME not set: set CC_LOCK_DIR"
  [ -d "$dir" ] || { mkdir -p "${dir%/*}" && mkdir -m 700 "$dir"; } 2>/dev/null \
    || cc_config_error "cannot create lock directory $dir (set CC_LOCK_DIR)"
  [ -w "$dir" ] || cc_config_error "lock directory not writable: $dir"
  { [ -O "$dir" ] && ! _cc_dir_world_writable "$dir"; } \
    || cc_config_error "lock directory must be owned by $(id -un) and not world-writable: $dir"
  f="$dir/cc-$(id -u)-$CC_NAME.lock"
  [ -L "$f" ] && cc_config_error "lock file is a symlink, refusing: $f"
  if command -v flock >/dev/null 2>&1; then
    exec 9>>"$f" || cc_config_error "cannot open lock file $f"
    flock -n 9 || _cc_busy
  else
    # Fallback for systems without util-linux flock (e.g. macOS dev boxes).
    if ! mkdir "$f.d" 2>/dev/null; then
      pid=$(cat "$f.d/pid" 2>/dev/null)
      if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then _cc_busy; fi
      # No pid yet: another run may be between mkdir and writing it. Only a
      # lock that has stayed pid-less for 10 minutes is treated as stale.
      if [ -z "$pid" ] && [ -z "$(find "$f.d" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then _cc_busy; fi
      rm -rf "$f.d"
      mkdir "$f.d" 2>/dev/null || _cc_busy
    fi
    echo $$ > "$f.d/pid.$$" && mv "$f.d/pid.$$" "$f.d/pid"
    CC_LOCK_MKDIR="$f.d"
  fi
}

_cc_busy() {
  CC_FINISHED=1
  cc_err "BUSY: another run of $CC_NAME is still active -- skipped, nothing pushed"
  exit "$CC_EXIT_CONFIG"
}

cc_init() {                       # cc_init <TOKEN_VARIABLE_NAME>
  local token_var="$1" t
  trap _cc_on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP

  for t in curl python3; do
    command -v "$t" >/dev/null 2>&1 || cc_config_error "required program not found: $t"
  done
  CC_TIMEOUT_BIN=$(command -v timeout || command -v gtimeout) \
    || cc_config_error "required program not found: timeout (GNU coreutils)"
  CC_TMP=$(mktemp -d "${TMPDIR:-/tmp}/cc-$CC_NAME.XXXXXX") \
    || cc_config_error "cannot create a temporary directory"

  _cc_check_config_file
  # shellcheck disable=SC1090
  . "$CONFIG_FILE"

  [[ "${KUMA_BASE:-}" =~ ^https?://[^[:space:]]+$ ]] \
    || cc_config_error "KUMA_BASE must be an http(s) URL in $CONFIG_FILE"
  KUMA_BASE="${KUMA_BASE%/}"
  CC_TOKEN="${!token_var:-}"
  [ -n "$CC_TOKEN" ] || cc_config_error "$token_var not set in $CONFIG_FILE"
  _cc_is_placeholder "$CC_TOKEN" \
    && cc_config_error "$token_var is still a placeholder ('$CC_TOKEN') in $CONFIG_FILE"
  # The token becomes part of the URL path: no '/', '?', '#' or spaces.
  [[ "$CC_TOKEN" =~ ^[A-Za-z0-9._~-]+$ ]] \
    || cc_config_error "$token_var contains characters a Kuma push token cannot have"

  cc_default CC_PUSH_TIMEOUT 10
  cc_default CC_KILL_AFTER 5
  cc_require_uint CC_KILL_AFTER 1 300
  cc_require_uint CC_PUSH_TIMEOUT 1 120
  CC_CAN_PUSH=1     # from here on, problems are reported to Kuma as "down"

  _cc_lock
}
