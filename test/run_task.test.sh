#!/usr/bin/env bash
# Offline end-to-end test of the bash engine (engine/run_task.sh) with a mock TUI + mock floor.
# Verifies the orchestration/gate wiring + RINNE_RESULT contract without any live model.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIX="$ROOT/test/fixtures/add"
fail=0; ok() { echo "  ok: $1"; }; bad() { echo "  FAIL: $1"; fail=1; }

run_case() { # $1=impl-src  $2=expected-status
  local td args out st
  td="$(mktemp -d)"; cp "$FIX/SPEC.md" "$FIX/test_add.py" "$td/"; cp "$1" "$td/add.py"
  args="$(jq -nc --arg t "$td" --arg r "$ROOT" \
    '{goal:"add", targetDir:$t, implFile:"add.py", specPath:($t+"/SPEC.md"), l0cmd:"python3 test_add.py", repoRoot:$r, maxIter:2, floorModels:"mock:PASS"}')"
  out="$(RINNE_CLAUDE_TUI="$ROOT/test/mock-tui.sh" bash "$ROOT/engine/run_task.sh" "$args" 2>/dev/null)"
  st="$(printf '%s' "$out" | grep -oE 'RINNE_RESULT=.*' | sed 's/^RINNE_RESULT=//' | jq -r .status 2>/dev/null)"
  [ "$st" = "$2" ] && ok "$(basename "$1") -> $st" || bad "$(basename "$1") expected $2 got '$st' (out: $out)"
  rm -rf "$td"
}

echo "run_task (offline, mock TUI + mock floor):"
run_case "$FIX/add_good.py" ACCEPT     # correct impl: L0 pass + consensus accept + floor PASS -> ACCEPT
run_case "$FIX/add_bad.py"  MAX_ITER   # wrong impl: L0 fails every iter -> never reaches gate -> MAX_ITER

[ "$fail" = 0 ] && echo "run_task.test: ALL PASS" || { echo "run_task.test: FAILED"; exit 1; }
