#!/usr/bin/env bash
# rinne offline test suite — no live models, no network, no quota. This is what CI runs.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
rc=0

echo "== gate unit (node --test) =="
( cd gate && node --test ./gate.test.mjs ) || rc=1
echo "== ensemble combine rule =="
bash floor/ensemble_combine.test.sh || rc=1
echo "== floor (mock provider / ensemble / codex-no-key) =="
bash test/floor.test.sh || rc=1
echo "== run_task bash engine (mock TUI + mock floor) =="
bash test/run_task.test.sh || rc=1
echo "== driver (allowlist / re-gate / ledger, mock engine) =="
bash test/loop.test.sh || rc=1

echo "== shellcheck =="
if command -v shellcheck >/dev/null 2>&1; then
  # SC1091: don't follow sourced files; warnings-and-above only.
  shellcheck -S warning -e SC1091 floor/*.sh driver/*.sh engine/*.sh test/*.sh && echo "  shellcheck clean" || rc=1
else
  echo "  (shellcheck not installed locally — CI installs it)"
fi

echo
[ "$rc" = 0 ] && echo "ALL TESTS PASS" || echo "SOME TESTS FAILED"
exit "$rc"
