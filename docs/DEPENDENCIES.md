# Dependencies

No frameworks, no Python packages, no containers. Everything below ships with
Debian / Raspberry Pi OS or is one `apt install` away.

## Runtime

| Program | Needed by | Debian package | Notes |
|---|---|---|---|
| `bash` >= 3.2 | all | `bash` | Tested with 3.2 (macOS), 5.2 (Debian 12/13) |
| `python3` >= 3.9 | all (helpers in `lib/*.py`, standard library only) | `python3` | Tested with 3.11, 3.13, 3.15 |
| `curl` | all (push), `http-json.sh` | `curl` | |
| `timeout` (GNU) | all | `coreutils` | `gtimeout` from Homebrew coreutils is used on macOS |
| `flock` | all (overlap protection) | `util-linux` | optional: falls back to a `mkdir` lock |
| `find`, `mktemp`, `sed`, `tr`, `head`, `id` | all | `findutils`, `coreutils`, `sed` | |
| `drill` **or** `dig` | `dns-dnssec.sh`, `dns-blocking.sh` | `ldnsutils` / `dnsutils` (`bind9-dnsutils`) | Either one, set via `RESOLVER_CMD` |
| `nvme` + `sudo` | `disk-smart.sh` | `nvme-cli`, `sudo` | JSON output needs nvme-cli built with json-c (Debian's is); text output is the fallback |
| `sqlite3` Python module | `backup-archive.sh` with `BACKUP_SQLITE_CHECK=1` | part of `python3` | the `sqlite3` CLI is *not* needed |

`tar` is no longer needed by `backup-archive.sh`; archives are read with
Python's `tarfile` (gzip, bzip2 and xz are recognised automatically).

## Tests and CI

| Program | Purpose |
|---|---|
| everything above | the suite runs the real checks |
| `dig` and `drill` | DNS tests run once per tool; missing ones are reported as *not executed* (or fail with `CC_TEST_REQUIRE_ALL=1`) |
| `shellcheck` | lint for `checks/`, `lib/`, `tests/` |
| `docker` | only `tests/integration/kuma-integration.sh` (throwaway Uptime Kuma, image pinned by digest) |
| `ruff` (pinned in `.github/workflows/ci.yml`) | lint + format check for `lib/*.py`, `tests/*.py`; config in `ruff.toml` |

The test stubs (`tests/kuma-stub.py`, `tests/dns-stub.py`,
`tests/http-stub.py`) use only the Python standard library.

## Verified environments

| Environment | How | Result |
|---|---|---|
| Debian 12 bookworm, aarch64 (Docker `linux/arm64` on Apple Silicon) | `CC_TEST_REQUIRE_ALL=1 tests/run-tests.sh` as non-root user | all passed, dig + drill |
| Debian 13 trixie, aarch64 (same) | same, also with umask 002 | all passed, dig + drill |
| Debian 12 bookworm, **x86_64** (Docker `linux/amd64`, emulated on Apple Silicon) | same, non-root | all passed, dig + drill |
| macOS 27, arm64, bash 3.2 | `tests/run-tests.sh` | all passed; drill tests not executed (not installed) |
| Ubuntu 24.04 x86_64 + ARM64 | GitHub Actions | see the workflow runs |
| Raspberry Pi 5, Raspberry Pi OS (Debian 13 trixie), aarch64, nvme-cli 2.13 | `tests/run-tests.sh` (no dig/drill on the host) | 312 passed with v1.0.0 (294 with the suite of PR #1), DNS tests not executed |
| same Pi, real NVMe + real Pi-hole/Unbound, pushes to a local stub | `disk-smart.sh`, `dns-dnssec.sh`, `dns-blocking.sh` via `docker exec` | SMART healthy via JSON and text; DNSSEC validated + rejected (against Unbound); 2/2 blocked |
