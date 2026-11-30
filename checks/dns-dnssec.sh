#!/bin/bash
# Proves the resolver still VALIDATES DNSSEC -- in both directions.
#
# Why: a resolver that answers is not the same as a resolver that validates.
# If validation silently breaks, every lookup still succeeds and every uptime
# check stays green, while the protection you configured is simply gone.
#
# Positive test: the signed domain must come back NOERROR, with the 'ad'
# (authenticated data) flag AND an actual A record -- an authenticated
# NXDOMAIN is not a working lookup.
# Negative test: the deliberately broken domain must come back with rcode
# SERVFAIL. A timeout or a crashed resolver is "cannot verify", not "rejected".
# Optional (DNSSEC_CD_CONFIRM=1): the same query with checking disabled (CD)
# must then succeed, proving the SERVFAIL came from validation and not from a
# broken upstream. That answer must NOT carry the 'ad' flag: data that failed
# validation can never be "authenticated", so a resolver claiming it is not
# validating what it says it validates.
set -uo pipefail
. "$(dirname "$0")/../lib/common.sh"
. "$(dirname "$0")/../lib/resolver.sh"
cc_init CC_TOKEN_DNSSEC
cc_resolver_init

cc_default DNSSEC_GOOD cloudflare.com        # correctly signed
cc_default DNSSEC_BAD dnssec-failed.org      # deliberately broken signature
cc_default DNSSEC_CD_CONFIRM 0
cc_require_bool DNSSEC_CD_CONFIRM
cc_valid_domain "$DNSSEC_GOOD" || cc_config_error "DNSSEC_GOOD='$DNSSEC_GOOD' is not a domain"
cc_valid_domain "$DNSSEC_BAD"  || cc_config_error "DNSSEC_BAD='$DNSSEC_BAD' is not a domain"

has_address() { [ -n "$(cc_dns_addresses)" ]; }

cc_dns_query "$DNSSEC_GOOD" A dnssec
[ "$DNS_STATE" = ok ] \
  || cc_fail "no usable answer for $DNSSEC_GOOD: $DNS_STATE ($DNS_ERROR) -- cannot verify"
[ "$DNS_RCODE" = NOERROR ] \
  || cc_fail "$DNSSEC_GOOD returned $DNS_RCODE, expected NOERROR -- resolver broken or domain gone"
has_address \
  || cc_fail "$DNSSEC_GOOD returned NOERROR without an A record -- cannot verify"
cc_dns_has_flag ad \
  || cc_fail "$DNSSEC_GOOD resolved but NOT validated (no 'ad' flag) -- DNSSEC is off"

# The counter-test matters just as much: a resolver that accepts a knowingly
# broken signature is not validating, it is only pretending to.
cc_dns_query "$DNSSEC_BAD" A dnssec
[ "$DNS_STATE" = ok ] \
  || cc_fail "no usable answer for $DNSSEC_BAD: $DNS_STATE ($DNS_ERROR) -- cannot verify rejection"
if [ "$DNS_RCODE" != SERVFAIL ]; then
  if [ "$DNS_RCODE" = NOERROR ] && has_address; then
    cc_fail "$DNSSEC_BAD was NOT rejected -- broken signatures are being accepted"
  fi
  cc_fail "$DNSSEC_BAD returned $DNS_RCODE, expected SERVFAIL -- cannot verify rejection"
fi

if [ "$DNSSEC_CD_CONFIRM" = 1 ]; then
  cc_dns_query "$DNSSEC_BAD" A dnssec cd
  { [ "$DNS_STATE" = ok ] && [ "$DNS_RCODE" = NOERROR ] && has_address; } \
    || cc_fail "$DNSSEC_BAD also fails with checking disabled ($DNS_STATE ${DNS_RCODE:-}) -- SERVFAIL not caused by validation"
  ! cc_dns_has_flag ad \
    || cc_fail "$DNSSEC_BAD with checking disabled is flagged 'ad' (authenticated) -- resolver's 'ad' cannot be trusted"
fi

cc_ok "valid signature authenticated, broken signature rejected"
