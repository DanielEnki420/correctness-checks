# Security

## Reporting a vulnerability

Please use GitHub's private vulnerability reporting for this repository
(*Security → Report a vulnerability*) rather than a public issue. Include the
check, the configuration involved (tokens redacted) and what you observed.

## What these scripts protect against -- and what they do not

These checks are monitoring, not a security boundary. The most important
security property is the one the project exists for: **a check must never
report "up" when it could not verify the thing it watches.** A false green is
treated as a vulnerability here, and so is a failed push that exits 0.

### `config.env` is executed

The configuration file is sourced by bash. Anyone who can write to it can run
code as the user running the checks (and, via the nvme sudoers rule, run
`nvme smart-log` as root). The checks therefore refuse to source it when it is

- group- or world-writable, or
- owned by a user other than the one running the check (or root).

Symlinks are followed and the real file is checked. The directory holding it
must not be world-writable (without sticky bit) or owned by another user, or
the file could be swapped between the check and the `source`; a group-writable
directory (Debian's user-private groups, umask 002) only produces a warning.
They warn when the file is world-readable, because it contains push tokens.
Use `chmod 600 config.env`.

`SMART_SOURCE` (feed a captured smart-log instead of the disk) is a test hook:
it is refused unless `CC_TEST_MODE=1`, so a stray setting cannot keep the SMART
monitor green forever.

### Push tokens

A Kuma push token lets anyone who has it set the status of one monitor. The
token is only sent to `KUMA_BASE`, and it is handed to curl on stdin
(`curl -K -`), not on the command line, so other local users cannot read it
from `ps`. The same applies to `HTTP_URL`. It is validated (no `/`, `?`, `#` or
whitespace, so it cannot redirect the request) and redacted from error
messages. Placeholder values such as `changeme` are rejected. Prefer `https://`
for `KUMA_BASE` when Kuma is not on the same host.

URLs in `http-json.sh` messages are shown without credentials and query
strings, because those messages are stored in Kuma.

### sudo for SMART

`disk-smart.sh` runs `sudo -n nvme smart-log`. Grant exactly that -- pin the
binary, the subcommand and the device, as shown in the README -- and nothing
broader. `SMART_DEVICE` must look like `/dev/...`, so it cannot be turned into
an extra option.

### Lock files

Locks are created in `CC_LOCK_DIR`, else `$XDG_RUNTIME_DIR`, else
`~/.cache/correctness-checks` (created with mode 700) -- never in a shared
`/tmp`, where another local user could pre-create or hold the lock. The lock
directory must be owned by the user running the check and not be
world-writable; a lock path that is a symlink is refused.

### Archives

`backup-archive.sh` reads archives with Python's `tarfile` and never extracts
them to disk, except the single marker file for the optional SQLite check,
which goes to a private temporary directory and is opened read-only.

### Tests never touch production

The test suite runs every check under `env -i` with a generated config whose
`KUMA_BASE` points at a stub on `127.0.0.1`; the harness refuses any other
target, and fails if a push carries a token it did not issue.

## Out of scope

- Hardening Uptime Kuma, the resolver or the services being checked.
- Integrity of the archive *contents* beyond the marker file (no checksums of
  every member).
- DNS answers being spoofed between this host and the resolver: the `ad` flag
  is only as trustworthy as the path to the validating resolver, so run the
  DNSSEC check against a resolver on the same host or a trusted link.
