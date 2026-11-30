# correctness-checks 1.0.0 -- release notes (draft)

> Draft. Not tagged or released yet; the owner decides when.

Monitoring templates for Uptime Kuma that check whether a service still
**does its job** -- not whether it answers. 1.0.0 is the first versioned
release: two independent reviews, every finding reproduced against the code
before it was fixed, and a regression test for each one.

## Highlights

- **No false greens found in the reviewed paths.** Every check that cannot
  verify what it watches reports `down`: timeouts, SERVFAIL, garbage, damaged
  archives, ambiguous JSON, oversized responses.
- **A failed push never exits 0.** Kuma's answer is checked (HTTP status and
  `{"ok":true}`); undelivered results exit `3`.
- **dig and drill both work** for both DNS checks, with configurable port.
- **Real NVMe data**: nvme-cli JSON preferred, hex and text understood,
  verified on a Raspberry Pi 5.
- **Optional stricter modes**: `BLOCK_CHECK_AAAA=1`, `DNSSEC_CD_CONFIRM=1`.

## Upgrading

Existing `config.env` files keep working; every new key is optional. What
behaves differently on purpose is listed in the README under "Upgrading from
the first version" and "Upgrading to 1.0.0". The short version:

- `BACKUP_MARKER` is an exact path (`BACKUP_MARKER_MATCH=suffix` for a varying
  top-level directory).
- Config errors exit `2`, push failures `3`.
- Placeholder tokens and writable configs are refused -- `chmod 600 config.env`.
- Pi-hole in "IP" blocking mode needs `BLOCK_SINKHOLE_IPS`.
- Pi-hole with its own DNSSEC switched off strips the `ad` flag: point
  `dns-dnssec.sh` at the validating resolver (e.g. Unbound) directly.

## Verified on

| Platform | Result |
|---|---|
| Debian 12 / 13, aarch64 (containers, non-root, dig + drill) | full suite passed |
| Debian 12, x86_64 (container, non-root, dig + drill) | full suite passed |
| Ubuntu 24.04, x86_64 + ARM64 (GitHub Actions) | see the CI runs of the release commit |
| macOS arm64, bash 3.2 | passed; drill tests not executed |
| Raspberry Pi 5, Raspberry Pi OS trixie, real NVMe, real Pi-hole/Unbound | suite passed (DNS tests not executed on the host); live checks green |

Not tested: a real Uptime Kuma instance (deliberately -- the response format
was taken from Kuma's source), NVMe drives other than the one on the Pi.

## Known limitations

- dig/drill output is parsed in its human-readable form (tested with dig
  9.10/9.18/9.20, drill 1.8.3/1.8.4).
- `dns-dnssec.sh` cannot tell a validating resolver from a forwarder in front
  of one.
- `RESOLVER_CMD` is split on whitespace; paths with spaces need a wrapper.
- Proxy environment variables are honoured by curl.
- Parent directories above the config's own directory and POSIX ACLs are not
  inspected.

Full list of changes: [CHANGELOG.md](../CHANGELOG.md).
