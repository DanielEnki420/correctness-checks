#!/bin/bash
# shellcheck shell=bash
# One resolver abstraction for dig and drill, shared by the DNS checks.
# Source after common.sh and call cc_resolver_init after cc_init.
#
# Config:
#   RESOLVER_CMD      command prefix, e.g. "drill", "dig" or
#                     "docker exec unbound drill"
#   RESOLVER_TOOL     dig|drill -- only needed if RESOLVER_CMD does not
#                     contain a word named dig or drill (wrapper scripts)
#   RESOLVER_HOST     server to ask (default 127.0.0.1)
#   RESOLVER_PORT     port (default 53)
#   RESOLVER_TIMEOUT  seconds per query (default 10)
#
# The two tools have different syntax: dig takes +dnssec/+cd/+time, drill
# takes -D / -o CD and has no timeout option of its own. Mixing them up is
# how a check ends up silently asking the wrong question; that translation
# lives here and nowhere else.

cc_resolver_init() {
  local w
  read -r -a CC_RESOLVER <<< "${RESOLVER_CMD:-}"
  [ "${#CC_RESOLVER[@]}" -gt 0 ] || cc_config_error "RESOLVER_CMD is not set"
  if [ -z "${RESOLVER_TOOL:-}" ]; then
    for w in "${CC_RESOLVER[@]}"; do
      case "${w##*/}" in dig|drill) RESOLVER_TOOL="${w##*/}" ;; esac
    done
  fi
  [ -n "${RESOLVER_TOOL:-}" ] \
    || cc_config_error "cannot tell whether RESOLVER_CMD is dig or drill -- set RESOLVER_TOOL"
  cc_require_enum RESOLVER_TOOL dig drill
  cc_default RESOLVER_HOST 127.0.0.1
  [[ "$RESOLVER_HOST" =~ ^[A-Za-z0-9.:_%-]+$ ]] || cc_config_error "RESOLVER_HOST='$RESOLVER_HOST' is not a host name or address"
  cc_default RESOLVER_PORT 53
  cc_require_uint RESOLVER_PORT 1 65535
  cc_default RESOLVER_TIMEOUT 10
  cc_require_uint RESOLVER_TIMEOUT 1 120
}

cc_valid_domain() { [[ "$1" =~ ^[A-Za-z0-9_]([A-Za-z0-9_.-]*[A-Za-z0-9_.])?$ ]]; }

# shellcheck disable=SC2034  # DNS_* are results read by the sourcing check
# cc_dns_query <name> <A|AAAA|...> [dnssec] [cd]
# Sets:
#   DNS_STATE   ok | timeout | error   (ok = a DNS response was received)
#   DNS_ERROR   human-readable reason when DNS_STATE != ok
#   DNS_RCODE   NOERROR, NXDOMAIN, SERVFAIL, REFUSED, ...
#   DNS_FLAGS   " qr rd ra ad " (padded with spaces for easy matching)
#   DNS_ANSWERS answer records, one "TYPE rdata" per line
cc_dns_query() {
  local name="$1" qtype="$2" opt out rc parsed line
  local -a args=()
  shift 2
  DNS_STATE=error; DNS_ERROR=""; DNS_RCODE=""; DNS_FLAGS=""; DNS_ANSWERS=""
  if [ "$RESOLVER_TOOL" = dig ]; then
    args=("@$RESOLVER_HOST" -p "$RESOLVER_PORT" "$name" "$qtype"
          "+time=$RESOLVER_TIMEOUT" +tries=1)
    for opt in "$@"; do
      case "$opt" in dnssec) args+=(+dnssec) ;; cd) args+=(+cd) ;; esac
    done
  else
    args=(-p "$RESOLVER_PORT")
    for opt in "$@"; do
      case "$opt" in dnssec) args+=(-D) ;; cd) args+=(-o CD) ;; esac
    done
    args+=("$name" "$qtype" "@$RESOLVER_HOST")
  fi

  out=$(cc_run $((RESOLVER_TIMEOUT + 3)) "${CC_RESOLVER[@]}" "${args[@]}" 2>"$CC_TMP/dns-stderr")
  rc=$?
  if cc_is_timeout "$rc"; then
    DNS_STATE=timeout; DNS_ERROR="no answer within $((RESOLVER_TIMEOUT + 3))s (process killed)"
    return 0
  fi
  if [ "$rc" -ne 0 ]; then
    # dig exits 9 when no server replied; drill exits 1 with "Error: ..." on stderr.
    if [ "$RESOLVER_TOOL" = dig ] && [ "$rc" -eq 9 ]; then
      DNS_STATE=timeout; DNS_ERROR="no reply from $RESOLVER_HOST:$RESOLVER_PORT"
    else
      DNS_ERROR="$RESOLVER_TOOL exited $rc: $(head -c 160 "$CC_TMP/dns-stderr" | tr '\n' ' ')"
    fi
    return 0
  fi
  if ! parsed=$(printf '%s\n' "$out" | python3 "$CC_LIB/dns-parse.py"); then
    DNS_ERROR="unusable resolver output: $(printf '%s' "$out" | grep -m1 -v '^;; *$' | head -c 120)"
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in
      rcode=*)  DNS_RCODE="${line#rcode=}" ;;
      flags=*)  DNS_FLAGS=" ${line#flags=} " ;;
      answer=*) DNS_ANSWERS="$DNS_ANSWERS${line#answer=}"$'\n' ;;
    esac
  done <<< "$parsed"
  DNS_STATE=ok
}

cc_dns_has_flag() { [[ "$DNS_FLAGS" == *" $1 "* ]]; }

# Addresses (A/AAAA rdata) of the last answer, one per line.
cc_dns_addresses() {
  printf '%s' "$DNS_ANSWERS" | while IFS=' ' read -r t data; do
    case "$t" in A|AAAA) printf '%s\n' "$data" ;; esac
  done
}
