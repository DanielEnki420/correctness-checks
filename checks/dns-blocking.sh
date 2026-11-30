#!/bin/bash
# Proves the DNS blocker still blocks -- and still resolves everything else.
#
# Why: blocklists expire, update jobs fail, a config reload drops them. The
# service keeps answering, so nothing looks wrong; ads simply come back.
#
# "No answer" is NOT the same as "blocked". A timeout, a crashed resolver
# process, SERVFAIL or garbage output mean we could not find out -- and
# that is a failure. Only a real DNS response in a configured blocking form
# counts as blocked:
#   * NXDOMAIN                          (Pi-hole/AdGuard NXDOMAIN mode)
#   * NOERROR with no address (NODATA)  (NODATA mode)
#   * NOERROR with only sinkhole addresses, 0.0.0.0 / :: by default
#   * REFUSED, only if listed in BLOCK_ACCEPT_RCODES
#
# Optional (BLOCK_CHECK_AAAA=1): the same rules for the AAAA query. A blocker
# that sinkholes A but passes AAAA through still serves the ads to every
# IPv6-capable client.
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
. "$(dirname "$0")/../lib/resolver.sh"
cc_init CC_TOKEN_BLOCKING
cc_resolver_init

cc_default BLOCK_DOMAINS "doubleclick.net,googleadservices.com"
cc_default CONTROL_DOMAIN example.com
cc_default BLOCK_ACCEPT_RCODES "NOERROR,NXDOMAIN"
cc_default BLOCK_CHECK_AAAA 0
cc_require_bool BLOCK_CHECK_AAAA
IFS=',' read -r -a BLOCKED <<< "${BLOCK_DOMAINS// /}"
IFS=',' read -r -a ACCEPT <<< "${BLOCK_ACCEPT_RCODES// /}"
SINKHOLE_EXTRA="${BLOCK_SINKHOLE_IPS:-}"
SINKHOLES=" 0.0.0.0 :: ${SINKHOLE_EXTRA//,/ } "

[ "${#BLOCKED[@]}" -gt 0 ] || cc_config_error "BLOCK_DOMAINS is empty"
for d in "${BLOCKED[@]}" "$CONTROL_DOMAIN"; do
  cc_valid_domain "$d" || cc_config_error "'$d' is not a valid domain name"
done
for r in "${ACCEPT[@]}"; do
  case "$r" in NOERROR|NXDOMAIN|REFUSED) ;; *)
    cc_config_error "BLOCK_ACCEPT_RCODES: '$r' is not a blocking answer (allowed: NOERROR, NXDOMAIN, REFUSED)" ;;
  esac
done
accepted() { [[ ",${BLOCK_ACCEPT_RCODES// /}," == *",$1,"* ]]; }

# Real (non-sinkhole) addresses in the last answer, space separated.
real_addresses() {
  local ip out=""
  while IFS= read -r ip; do
    [ -n "$ip" ] || continue
    [[ "$SINKHOLES" == *" $ip "* ]] || out="$out $ip"
  done < <(cc_dns_addresses)
  printf '%s' "${out# }"
}

PROBLEMS=()
# is_blocked DOMAIN TYPE: 0 = blocked; otherwise the reason goes to PROBLEMS.
is_blocked() {
  local d="$1" t="$2" tag="" real
  [ "$t" = A ] || tag=" ($t)"
  cc_dns_query "$d" "$t"
  if [ "$DNS_STATE" != ok ]; then
    PROBLEMS+=("$d$tag: cannot verify, $DNS_STATE ($DNS_ERROR)")
  elif ! accepted "$DNS_RCODE"; then
    PROBLEMS+=("$d$tag: $DNS_RCODE is not a blocking answer")
  elif [ "$DNS_RCODE" != NOERROR ]; then
    return 0                               # NXDOMAIN, or REFUSED if accepted
  elif ! real=$(real_addresses); then      # fail closed, never "blocked"
    PROBLEMS+=("$d$tag: cannot evaluate answer records")
  elif [ -n "$real" ]; then
    PROBLEMS+=("$d: NOT blocked$tag, resolves to $real")
  else
    return 0                               # NODATA or sinkhole addresses only
  fi
  return 1
}

blocked=0
for d in "${BLOCKED[@]}"; do
  if is_blocked "$d" A && { [ "$BLOCK_CHECK_AAAA" = 0 ] || is_blocked "$d" AAAA; }; then
    blocked=$((blocked + 1))
  fi
done

# Counter-test: over-blocking is a failure too. A resolver that blocks
# everything would pass the test above while breaking the network. The control
# domain must give NOERROR with at least one real, non-sinkhole address.
cc_dns_query "$CONTROL_DOMAIN" A
if [ "$DNS_STATE" != ok ]; then
  PROBLEMS+=("control $CONTROL_DOMAIN: cannot verify, $DNS_STATE ($DNS_ERROR)")
elif [ "$DNS_RCODE" != NOERROR ]; then
  PROBLEMS+=("control $CONTROL_DOMAIN: $DNS_RCODE -- over-blocking or resolver broken")
else
  ctrl=$(real_addresses)
  [ -n "$ctrl" ] \
    || PROBLEMS+=("control $CONTROL_DOMAIN: no real address (sinkholed or empty) -- over-blocking")
fi

if [ "${#PROBLEMS[@]}" -gt 0 ]; then
  cc_fail "$blocked/${#BLOCKED[@]} blocked; $(printf '%s; ' "${PROBLEMS[@]}")"
fi
v6=""; [ "$BLOCK_CHECK_AAAA" = 1 ] && v6=" (A and AAAA)"
cc_ok "$blocked/${#BLOCKED[@]} blocked$v6, $CONTROL_DOMAIN resolves to ${ctrl%% *}"
