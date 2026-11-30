#!/bin/bash
# Repository guard against committed push tokens (run in CI, final audit 7).
#
# GitHub's secret scanning and push protection are enabled for this repo, but
# they only know provider patterns. A Kuma push token is a short random string
# with no recognisable shape, so neither GitHub nor a generic scanner would
# flag it. This guard checks the three ways one could realistically end up in
# the repository:
#   1. a real config file (config.env or any other *.env) is tracked
#   2. config.example.env holds something other than the placeholder
#   3. a Kuma push URL with a token is written out anywhere
# Exit 0 = clean, 1 = finding (printed), 2 = not run inside a git checkout.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "not a git checkout"; exit 2; }

found=0
report() { printf 'SECRETS GUARD: %s\n' "$1"; found=1; }

while IFS= read -r f; do
  [ "$f" = config.example.env ] || report "tracked env file '$f' -- configs with tokens belong in .gitignore"
done < <(git ls-files -- '*.env' '*/.env' '.env')

while IFS= read -r line; do
  report "config.example.env must only contain placeholders: '${line%%=*}=...'"
done < <(grep -E '^[[:space:]]*CC_TOKEN_[A-Z0-9_]*=' config.example.env | grep -vE '=changeme[[:space:]]*(#.*)?$')

while IFS= read -r hit; do
  report "push URL with a token: ${hit%%:*} (token not shown)"
done < <(git grep -nIE '/api/push/[A-Za-z0-9._~-]{6,}' -- . ':!tests/secrets-guard.sh' || true)

[ "$found" -eq 0 ] && echo "secrets guard: clean"
exit "$found"
