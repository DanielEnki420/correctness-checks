# Final review before 1.0.0 (November 2026)

Baseline: `e7555992de998e71b0b4f0005855823d1936cbc6` (the merged result of
[AUDIT-2026-11.md](AUDIT-2026-11.md)).

As before, every point was first turned into a regression test and run
against the **unchanged** baseline (`lib/` and `checks/` from `e755599`, tests
from this branch, Debian 12 aarch64 container). All 14 new cases failed there
and pass now.

| # | Point | Baseline behaviour (reproduced) | Verdict | Resolution |
|---|---|---|---|---|
| 1 | Compressed archive integrity | gzip CRC32 flipped, data intact: exit 0, `up`. gzip trailer (CRC + size) cut off: exit 0, `up`. `tarfile` stops at the tar end marker and never reads the gzip trailer. | **confirmed** | `archive-check.py` reads the decompressed stream to its end, so gzip/bz2/xz verify checksum and length; `lzma` errors are caught too. |
| 2 | Duplicate JSON keys | Kuma `{"ok":false,"ok":true}`: exit 0 (push counted as delivered). `{"data":{"count":0,"count":42}}`: `up`. nvme-cli JSON with `critical_warning` 4 then 0: `up` "healthy". Python keeps the last value. | **confirmed** | `object_pairs_hook` rejecting duplicates in `kuma-response.py`, `json-assert.py`, `smart-eval.py`. `json-field.py` is not used by any check (kept for compatibility, unchanged). |
| 3 | `~/.curlrc` | A `.curlrc` with a dead `proxy`: push failed (exit 3) although Kuma was fine; `http-json.sh` reported the endpoint unreachable. Same mechanism could route the token through a proxy or enable `location`. | **confirmed** | `curl -q` (must be the first option) in `cc_push` and `http-json.sh`. Proxy environment variables stay honoured (documented). |
| 4 | Download size limited during transfer | Endless chunked body: curl received **25.7 GB in 20 s** and wrote it to `$TMPDIR` until `HTTP_TIMEOUT`; the 1 MiB limit applied only afterwards. | **confirmed** | Body piped through `head -c HTTP_MAX_BYTES+1` (curl aborts with a write error once the limit is passed) plus `--max-filesize` for bodies with Content-Length; status code read from the headers (`-D`). New optional `HTTP_MAX_BYTES`, default 1 MiB as before. |
| 5 | AAAA in `dns-blocking.sh` | A sinkholed, AAAA real (`2001:db8::7`): `up` "1/1 blocked". | **confirmed** (gap, not a bug in what was claimed) | Optional `BLOCK_CHECK_AAAA=1`: AAAA must also be NXDOMAIN, NODATA or sinkhole (`::`). Default off for compatibility. |
| 6a | Strict DNSSEC CD confirmation | With `DNSSEC_CD_CONFIRM=1`, a CD answer for the broken domain that carries `ad` passed. Data that failed validation cannot be authenticated. | **confirmed** | CD answer must be NOERROR + address **without** `ad`. Still opt-in: one more query, and some forwarders drop the CD bit (would be a false red). |
| 6b | Config permissions | Reviewed: file group/world-writable or foreign-owned refused, symlinks resolved, holding directory world-writable (no sticky) or foreign-owned refused, group-writable directory warns. | **no change** | Limits documented in `SECURITY.md`: parents above the holding directory and POSIX ACLs are not inspected. The group-writable warning stays (umask 002 user-private groups). |
| 7 | Secret scanning in CI | GitHub secret scanning + push protection already enabled, 0 alerts. A Kuma push token is a random string with no provider pattern; a generic scanner (gitleaks etc.) would at best flag it by entropy and adds a dependency. | **evaluated** | No third-party scanner. `tests/secrets-guard.sh` in CI: tracked `*.env`, non-placeholder tokens in `config.example.env`, push URLs with a token. Verified against a clone with all three planted (3 findings, exit 1). Optional for the owner: enable "non-provider patterns" in the repo's security settings. |
| 8 | x86_64 + ARM64 | -- | done | See below. |

## Test evidence

| Environment | Result |
|---|---|
| Debian 12 bookworm aarch64, non-root, dig 9.18 + drill 1.8.3, `CC_TEST_REQUIRE_ALL=1` | 462 passed |
| Debian 13 trixie aarch64, non-root, umask 002, dig 9.20 + drill 1.8.4 | 462 passed |
| Debian 12 bookworm **x86_64** (linux/amd64), non-root | 462 passed |
| macOS arm64, bash 3.2 | 388 passed, drill tests not executed |
| **Raspberry Pi 5**, Raspberry Pi OS trixie aarch64 (dig/drill not installed on the host) | 312 passed, DNS tests not executed |
| Same tests against baseline `e755599` | 434 passed, **28 failed** (the 14 new cases, two assertions each) |
| ShellCheck 0.11 and 0.9.0 (CI version), Ruff 0.17.6 | clean |

## Remaining risks

- An AAAA answer without addresses counts as blocked, so `BLOCK_CHECK_AAAA`
  proves nothing for test domains that have no IPv6 at all (documented).
- The new "could not store the response body" path in `http-json.sh` (head
  failing, e.g. disk full) has no automated test.
- `BLOCK_CHECK_AAAA` and `DNSSEC_CD_CONFIRM` are opt-in; with the defaults an
  AAAA leak or a lying `ad` on CD answers is not detected.
- Proxy environment variables still influence curl (deliberate).
- The secrets guard knows the repository's own formats only; it is a
  safety net, not a scanner.
- x86_64 was run under emulation locally; native x86_64 is covered by CI.
