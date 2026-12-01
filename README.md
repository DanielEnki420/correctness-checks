# correctness-checks

Monitoring templates that ask **"is it still doing its job?"** instead of
**"is it responding?"**

Uptime checks tell you a service is reachable. They cannot tell you it stopped
being useful. These are shell templates for the second question, designed to
push to [Uptime Kuma](https://github.com/louislam/uptime-kuma) — but the pattern
works with any push-based monitor.

---

## Why this exists

A homelab ran 22 uptime monitors. All green, for months. Then a routine audit
found three services that had been quietly broken the whole time:

| Service | Broken since | What the monitor saw |
|---|---|---|
| **Samba** | ~5 months | Port 445 open, TCP accepted — but every login was rejected |
| **Vaultwarden backups** | 9 days | A valid, fully extractable `.tar.gz` — without the database in it |
| **Portainer** | 4 months | HTTP 200 on the login page — but it had lost its Docker connection |

Not one of them was an outage. Every one of them would have been a disaster on
the day it mattered. The uptime checks were not wrong — they were answering a
different question than the one that mattered.

The backup case is the sharpest. The backup script hit a permission error
partway through, so `tar` aborted — but it had already written the files it
*could* read. The result was a structurally perfect archive missing the one
file worth backing up. `tar -tzf` returns 0 for that. Nine days of green.

## What the checks actually do

The short version: do the real work the service exists for, then check what came
back.

That means logging in, not testing whether the port accepts a connection.
Resolving a name and looking at the answer, not confirming the resolver is
listening. Listing an archive and looking for a specific file inside it. Health
endpoints are worse than useless here — plenty of them return a hardcoded
`{"ok":true}` that stays true while the database behind them is gone.

Testing the negative case matters as much as the positive one, and it's the part
I keep seeing skipped. A DNSSEC validator that happily accepts a knowingly broken
signature will pass any positive-only test you write, while protecting exactly
nothing. So the DNSSEC check here queries `dnssec-failed.org` and fails if it
does *not* get SERVFAIL back. Same idea in the blocking check: it verifies the
blocklist blocks, and then verifies a control domain still resolves — because a
resolver that blocks everything would sail through the first half.

The rule I'd argue hardest for, though, is this one: **if you can't verify it,
that's a failure.** Not a skip, not a warning. If the SMART output changes format
and a field goes missing, the check fails and says so. If a command times out,
the check fails. It's tempting to let those cases through — they're not really
errors, after all, the disk is probably fine — but that's exactly the habit that
produced my nine days of empty backups. A check that quietly gives up while
reporting green is worse than no check at all, because now you trust it.

One last thing, and it's free: push on success too, not just failure. A push
monitor goes red when heartbeats stop arriving, so a check that reports its
successes is automatically a dead man's switch. If the script gets removed from
cron, or the box it runs on dies, the monitor tells you. That property came in
useful faster than I expected.

## Included checks

| Check | Asserts |
|---|---|
| `backup-archive.sh` | Newest archive is recent, readable to the end including the gzip/bz2/xz checksum, and contains the **exact** file path as a regular, non-empty file -- optionally a SQLite database that passes `PRAGMA integrity_check` |
| `disk-smart.sh` | NVMe critical warning, media errors, wear and spare blocks -- from `nvme smart-log -o json`, text output as fallback, every field required |
| `dns-dnssec.sh` | Signed domain: NOERROR + `ad` flag + an A record. Broken domain: rcode SERVFAIL. Optionally: SERVFAIL disappears with checking disabled, without an `ad` flag |
| `dns-blocking.sh` | Test domains get a real blocking answer (NXDOMAIN, NODATA, sinkhole IP) -- optionally for AAAA too -- **and** a control domain resolves to a real address |
| `http-json.sh` | HTTP 2xx, valid JSON without duplicate keys, a body no larger than `HTTP_MAX_BYTES` (enforced while downloading), and a real JSON number at a path above a floor |
| `00-template.sh` | Skeleton for writing your own |

"No answer" is never read as "blocked", "rejected" or "fine". A timeout, a
crashed resolver, SERVFAIL where a blocking answer was expected, an HTML login
page instead of JSON -- each of those is a failure with its own message.

## Exit codes

Every check uses the same four:

| Code | Meaning | Pushed to Kuma |
|---|---|---|
| `0` | Check passed **and** Kuma accepted the push | `up` |
| `1` | Check failed | `down` |
| `2` | Configuration or execution error, or the previous run of the same check is still active | `down` (nothing for "still active") |
| `3` | The result could not be delivered: transport error, HTTP error, or a Kuma answer other than `{"ok":true}` | attempted, not confirmed |

A check that could not deliver its result never exits `0`, and a check that
ends without reporting anything at all (a bug, a signal) pushes `down` from an
exit trap. The dead man's switch below still catches the rest.

## Setup

```bash
git clone <this repo> && cd correctness-checks
cp config.example.env config.env && chmod 600 config.env
$EDITOR config.env                       # KUMA_BASE + one token per check
./checks/disk-smart.sh; echo "exit $?"   # try one
```

`config.env` is sourced by bash, so the checks refuse it when it is group- or
world-writable or owned by another user, and they refuse placeholder tokens
such as `changeme`. Every setting is validated before it is used: a
`SMART_WEAR_LIMIT=abc` used to make the wear comparison silently false; now it
is a configuration error (exit 2, pushed as `down`). All options are listed in
`config.example.env`.

Create a **Push** monitor in Uptime Kuma for each check, copy its token into
`config.env`, then run the checks from cron:

```cron
17 */6 * * *  /path/to/checks/disk-smart.sh      >> /var/log/cc-smart.log 2>&1
*/15 * * * *  /path/to/checks/dns-dnssec.sh      >> /var/log/cc-dnssec.log 2>&1
30 4  * * *   /path/to/checks/backup-archive.sh  >> /var/log/cc-backup.log 2>&1
```

Set each monitor's **heartbeat interval slightly longer than its cron
interval**. If the script dies, the missing push turns it red by itself.

With Pi-hole's "IP" blocking mode, blocked domains resolve to the Pi-hole's
own LAN address: add it to `BLOCK_SINKHOLE_IPS`, otherwise they are reported as
*not blocked*. `dns-dnssec.sh` proves that the resolver you query delivers
validated answers -- a non-validating forwarder in front of a validating
upstream passes too. Set `DNSSEC_CD_CONFIRM=1` to also prove that the SERVFAIL
for the broken domain comes from validation, not from an upstream outage; the
answer with checking disabled must then also come back *without* `ad`. It is
opt-in because it adds a query and some forwarders do not pass the CD bit on.

`BLOCK_CHECK_AAAA=1` applies the blocking rules to the AAAA query as well. A
blocker that sinkholes A records but lets AAAA through still serves ads to
every IPv6-capable client; this catches it. A domain without any IPv6
address passes the AAAA half trivially (NODATA), so pick test domains that
really have AAAA records when you rely on it.

The checks call curl with `-q`, so a `~/.curlrc` of the user running them (a
proxy, `fail`, `location` ...) cannot change where pushes go or how answers are
read. Proxy *environment variables* (`https_proxy` etc.) are still honoured
on purpose -- some networks need them.

Overlapping runs of the same check are prevented with `flock` (a `mkdir` lock
where `flock` is missing); every external command runs under `timeout` with a
hard `SIGKILL` after `CC_KILL_AFTER` seconds, so a hung `docker exec` cannot
stall cron.

`disk-smart.sh` needs a sudoers rule for nvme-cli, for example:

```sudoers
monitor ALL=(root) NOPASSWD: /usr/sbin/nvme smart-log -o json /dev/nvme0n1, /usr/sbin/nvme smart-log /dev/nvme0n1
```

Runtime and test dependencies are listed in [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md).

## Upgrading from the first version

Existing `config.env` files keep working -- no key was renamed, every new key
is optional. Behaviour that changed on purpose:

- **`BACKUP_MARKER` is an exact path now**, not a substring of the listing.
  `data/db.sqlite3.old` no longer satisfies `data/db.sqlite3`. If your archive
  has a varying top-level directory, set `BACKUP_MARKER_MATCH=suffix`. When the
  marker is missing, the failure message lists similar paths found in the archive.
- **Config errors exit 2** (was 1), push failures exit 3 (were ignored).
- **`dns-blocking.sh` works with drill** (the default `RESOLVER_CMD`; it used
  `dig +short` syntax before) and honours `RESOLVER_PORT`.
- **`dns-dnssec.sh` works with dig** (it used drill-only flags before).
- Placeholder tokens and group/world-writable configs are rejected.

### Upgrading to 1.0.0

Configs stay compatible; `BLOCK_CHECK_AAAA` and `HTTP_MAX_BYTES` are new and
optional. Stricter on purpose:

- An archive whose gzip/bz2/xz checksum or trailer is damaged fails
  (`backup-archive.sh` used to stop at the tar end marker and never read it).
- JSON with a duplicate key -- a Kuma push answer, the `http-json.sh` body,
  nvme-cli/smartctl JSON -- is rejected instead of silently using the last value.
- `http-json.sh` stops downloading at `HTTP_MAX_BYTES` (default 1 MiB, the
  same limit as before, which used to be applied only after the whole body was
  on disk).
- `DNSSEC_CD_CONFIRM=1` additionally fails when the CD answer claims `ad`.
- `~/.curlrc` is ignored.

## Tests

```bash
tests/run-tests.sh                       # everything available on this machine
tests/run-tests.sh backup dns-blocking   # selected files from tests/test-*.sh
CC_TEST_REQUIRE_ALL=1 tests/run-tests.sh # missing dig/drill = failure (CI)
```

Every case asserts the exit code, the pushed status, the push token and the
message. Everything runs against local stubs on `127.0.0.1` with ports chosen
by the OS: `tests/kuma-stub.py` (push endpoint, including 404, 500, invalid
JSON, hangs and resets), `tests/dns-stub.py` (NXDOMAIN, SERVFAIL, NODATA,
sinkhole answers, `ad` flags, timeouts, garbage), `tests/http-stub.py`. Checks
run under `env -i`, so nothing from your shell -- or your real `config.env` --
leaks in; each case gets a unique token and the suite fails if any push
carries a token it did not issue.

That isolation is structural, not a convention: while writing these checks we
copied one for testing and left the **real** push token in it. The simulated
failure went to the production monitor and turned it red.

Tests that need a tool which is not installed (typically `drill` on macOS)
are listed as *not executed* in the summary -- never silently passed.

`tests/integration/kuma-integration.sh` (also run in CI, needs Docker) runs
the checks against a **real** Uptime Kuma: a throwaway container on
`127.0.0.1`, image pinned by digest, removed afterwards. It proves that Kuma
stores the status and the message exactly as sent (umlauts, `&`, `#`, `%`,
`+`, quotes) and that an unknown token, a paused monitor or a stopped Kuma
end with exit `3`.

`tests/secrets-guard.sh` (also run in CI) fails when a real `*.env` file is
tracked, when `config.example.env` holds anything but placeholders, or when a
Kuma push URL with a token appears anywhere in the repository.

## Platforms

Tested on **Linux aarch64** (Debian 12 bookworm and Debian 13 trixie, the
bases of Raspberry Pi OS), on a **Raspberry Pi 5** (Raspberry Pi OS trixie,
real NVMe with nvme-cli 2.13, real Pi-hole + Unbound) and on **macOS arm64**
(bash 3.2, BSD userland); CI runs the full suite with dig and drill on Ubuntu
24.04 x86_64 and ARM64.

**Pi-hole in front of Unbound:** Pi-hole with its own DNSSEC switched off
(`dns.dnssec = false`, the usual setup when Unbound validates) strips the `ad`
flag. `dns-dnssec.sh` then reports "NOT validated" although Unbound validates.
Point the DNSSEC check at Unbound itself, e.g.
`RESOLVER_CMD="docker exec unbound drill"`, `RESOLVER_HOST=<unbound IP>`,
`RESOLVER_PORT=5335`; keep `dns-blocking.sh` pointed at Pi-hole.

## Three traps worth knowing

**`cmd | grep -q` under `set -o pipefail` returns 141.** `grep` closes after its
first match, the producer gets `SIGPIPE`, and the pipeline reports failure —
even though the match was found. Read into a variable first, then test it.
This produced a false "backup incomplete" alarm on a provably complete archive.

**`python3 - <<'PY'` cannot take piped data.** `python3 -` reads the *program*
from stdin, so the heredoc replaces your input and the script sees nothing.
Put the parser in its own file (see `lib/*.py`). The same applies to
`python3 -c "..."` in double quotes, where the shell expands `$` inside your
source first.

**A missing executable raises, it does not return a code.** Testing a failure
path by pointing at a nonexistent binary throws `FileNotFoundError` before your
error handling runs — so both the broken and the fixed version fail identically
and you have proven nothing. Use a stub that *exists* and exits non-zero.

## Security

See [SECURITY.md](SECURITY.md).

## License

MIT
