#!/usr/bin/env bash
# Offline tests for the driver's deterministic, safety-critical logic (mock engine, no live model):
#   - B4: l0cmd allowlist rejects shell-injection
#   - B1: the deterministic re-gate OVERRIDES a (mock) ACCEPT when real L0 fails
#   - re-gate CONFIRMS when real L0 passes, and the ledger stores a NESTED decision (brace-bug regression)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIX="$ROOT/test/fixtures/add"
DRIVER="$ROOT/driver/loop.sh"
fail=0; ok() { echo "  ok: $1"; }; bad() { echo "  FAIL: $1"; fail=1; }

mktask() { # $1=targetDir $2=l0cmd
  jq -nc --arg td "$1" --arg l0 "$2" \
    '{tasks:[{id:"t1",status:"pending",args:{goal:"add",targetDir:$td,implFile:"add.py",specPath:($td+"/SPEC.md"),l0cmd:$l0,maxIter:1}}]}'
}
setup_target() { # $1=impl-src -> echoes temp targetDir
  local td; td="$(mktemp -d)"; cp "$FIX/SPEC.md" "$FIX/test_add.py" "$td/"; cp "$1" "$td/add.py"; printf '%s' "$td"
}
drive() { # uses $SD; mock engine; status via $1
  RINNE_STATE_DIR="$SD" RINNE_ENGINE_SH="$ROOT/test/mock-engine.sh" RINNE_MOCK_STATUS="${1:-ACCEPT}" \
    RINNE_MAX_TASKS=1 RINNE_SLEEP=1 bash "$DRIVER" >/dev/null 2>&1
}

echo "driver (offline, mock engine):"

# 1) B4 — unsafe l0cmd refused
SD="$(mktemp -d)"; td="$(setup_target "$FIX/add_good.py")"
mktask "$td" "python3 test_add.py; rm -rf /tmp/x" > "$SD/queue.json"
drive ACCEPT
st="$(jq -r '.tasks[0].status' "$SD/queue.json")"
[ "$st" = rejected ] && ok "unsafe l0cmd -> rejected (no execution)" || bad "allowlist: status=$st"
rm -rf "$SD" "$td"

# 2) B1 — re-gate overrides a false ACCEPT (real L0 fails)
SD="$(mktemp -d)"; td="$(setup_target "$FIX/add_bad.py")"
mktask "$td" "python3 test_add.py" > "$SD/queue.json"
drive ACCEPT
st="$(jq -r '.tasks[0].status' "$SD/queue.json")"
[ "$st" != "done" ] && ok "mock ACCEPT + real L0 FAIL -> NOT shipped (status=$st)" || bad "re-gate failed to override (done)"
grep -q regate-override "$SD/ledger.jsonl" 2>/dev/null && ok "regate-override recorded in ledger" || bad "no regate-override in ledger"
rm -rf "$SD" "$td"

# 3) re-gate confirms + ledger stores nested decision
SD="$(mktemp -d)"; td="$(setup_target "$FIX/add_good.py")"
mktask "$td" "python3 test_add.py" > "$SD/queue.json"
drive ACCEPT
st="$(jq -r '.tasks[0].status' "$SD/queue.json")"
[ "$st" = "done" ] && ok "mock ACCEPT + real L0 pass -> done" || bad "re-gate confirm: status=$st"
floor="$(jq -r 'select(.decision)|.decision.final.gate.floor' "$SD/ledger.jsonl" 2>/dev/null | tail -1)"
[ "$floor" = PASS ] && ok "ledger stores NESTED decision (brace-bug regression guard)" || bad "ledger nested: floor='$floor' line=$(cat "$SD/ledger.jsonl")"
rm -rf "$SD" "$td"

[ "$fail" = 0 ] && echo "loop.test: ALL PASS" || { echo "loop.test: FAILED"; exit 1; }
