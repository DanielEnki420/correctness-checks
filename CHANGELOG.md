# Changelog

All notable changes to this project. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added
- `tests/integration/kuma-integration.sh`: the checks against a real,
  throwaway Uptime Kuma 2.5.12 (Docker, `127.0.0.1` only, pinned by digest):
  stored heartbeat status and message, special characters, unknown token,
  paused monitor, stopped Kuma. Runs in CI on x86_64 and ARM64.

### Fixed
- `docs/DEPENDENCIES.md`: Raspberry Pi 5 result updated to the v1.0.0 run
  (312 passed); it still showed the earlier 294.

## [1.0.0] -- 2026-11-30

First versioned release. It bundles the external audit (PR #1, see
[docs/AUDIT-2026-11.md](docs/AUDIT-2026-11.md)) and the final review before
the release ([docs/AUDIT-FINAL-2026-11.md](docs/AUDIT-FINAL-2026-11.md)).
Release notes: [docs/RELEASE-NOTES-v1.0.0.md](docs/RELEASE-NOTES-v1.0.0.md).

### Added
- Exit codes `0` ok and delivered, `1` check failed, `2` configuration or
  execution error / still running, `3` result not delivered.
- `lib/resolver.sh`: one DNS layer for dig and drill with port, timeout, DO
  and CD bit; rcode, flags and answer records are evaluated separately.
- `BLOCK_CHECK_AAAA` (optional): AAAA answers must be blocked too.
- `HTTP_MAX_BYTES` (optional, default 1 MiB): enforced while downloading.
- `DNSSEC_CD_CONFIRM` (optional): proves the SERVFAIL comes from validation.
- `BACKUP_MARKER_MATCH`, `BACKUP_MIN_BYTES`, `BACKUP_SQLITE_CHECK` (optional).
- Overlap protection (`flock`, `mkdir` fallback) and hard kill of hung
  commands (`timeout -k`).
- Test suite with local stubs (Kuma, DNS, HTTP), `env -i` isolation and a
  unique token per case; CI with ShellCheck, Ruff, tests on x86_64 and ARM64
  (dig and drill) and `tests/secrets-guard.sh`.
- `SECURITY.md`, `docs/DEPENDENCIES.md`, this changelog.

### Changed
- `backup-archive.sh`: the marker is an exact path; the archive is read to
  the end of the compressed stream (gzip/bz2/xz checksum and trailer
  verified); future timestamps and `stat` errors fail.
- `disk-smart.sh`: prefers `nvme smart-log -o json`; all five fields
  required, typed and range-checked; hex values understood.
- `dns-blocking.sh`: only NXDOMAIN, NODATA or sinkhole answers count as
  blocked; the control domain must resolve to a real address.
- `dns-dnssec.sh`: valid domain needs NOERROR + `ad` + an A record; broken
  domain needs rcode SERVFAIL; with `DNSSEC_CD_CONFIRM=1` the CD answer must
  not carry `ad`.
- `http-json.sh`: 2xx required, no redirects, only real JSON numbers.
- Kuma push: HTTP status **and** `{"ok":true}` checked; token passed to curl
  on stdin, never in argv; curl runs with `-q` (ignores `~/.curlrc`).
- JSON with duplicate keys is rejected by every parser that decides a result.
- Config errors exit `2` (was `1`).
- `config.env` is refused when group/world-writable, foreign-owned or in an
  unsafe directory; placeholder tokens are refused.

### Fixed
- False greens: SERVFAIL or a timeout counted as "blocked"; a control domain
  answering `0.0.0.0` counted as resolving; `.old`/`.bak`/empty/non-SQLite
  marker files and future timestamps passed the backup check; damaged gzip
  trailers passed; a Kuma 404/500 or `{"ok":false,"ok":true}` exited `0`; SMART
  `critical_warning 0x1` read as 0; a missing spare threshold was skipped;
  HTTP 500 and numeric strings passed; NXDOMAIN with `ad` counted as validated.
- False reds: `dns-blocking.sh` with drill and `dns-dnssec.sh` with dig were
  always red.
- An endless HTTP body was downloaded until the timeout (25.7 GB in 20 s in
  the test) before the size limit applied.

## Initial publication -- 2026-09-03 (no version number)

Initial publication: five check templates and a template for your own.

[1.0.0]: https://github.com/DanielEnki420/correctness-checks/releases/tag/v1.0.0
