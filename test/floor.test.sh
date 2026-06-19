#!/usr/bin/env bash
# Offline tests for the floor: provider dispatch, mock verdicts, codex-without-key, ensemble combine.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPEC="$ROOT/test/fixtures/add/SPEC.md"
CODE="$ROOT/test/fixtures/add/add_good.py"
fail=0; ok() { echo "  ok: $1"; }; bad() { echo "  FAIL: $1"; fail=1; }

echo "floor_audit (offline):"
v="$(RINNE_FLOOR_MODEL=mock:PASS bash "$ROOT/floor/floor_audit.sh" "$SPEC" "$CODE" | jq -r .verdict)"
[ "$v" = PASS ] && ok "mock:PASS -> PASS" || bad "mock:PASS got '$v'"

v="$(RINNE_FLOOR_MODEL=mock:FAIL bash "$ROOT/floor/floor_audit.sh" "$SPEC" "$CODE" | jq -r .verdict)"
[ "$v" = FAIL ] && ok "mock:FAIL -> FAIL" || bad "mock:FAIL got '$v'"

p="$(RINNE_FLOOR_MODEL=mock:PASS bash "$ROOT/floor/floor_audit.sh" "$SPEC" "$CODE" | jq -r .provider)"
[ "$p" = mock ] && ok "provider field reported (mock)" || bad "provider got '$p'"

out="$(OPENAI_API_KEY='' RINNE_FLOOR_MODEL=codex:gpt-x bash "$ROOT/floor/floor_audit.sh" "$SPEC" "$CODE"; echo "EXIT=$?")"
if printf '%s' "$out" | grep -q UNAVAILABLE && printf '%s' "$out" | grep -q "EXIT=3"; then
  ok "codex without key -> UNAVAILABLE (exit 3, never silent PASS)"
else bad "codex no-key: $out"; fi

echo "floor_ensemble (offline):"
v="$(RINNE_FLOOR_MODELS="mock:PASS,mock:FAIL" bash "$ROOT/floor/floor_ensemble.sh" "$SPEC" "$CODE" | jq -r .verdict)"
[ "$v" = FAIL ] && ok "ensemble PASS+FAIL -> FAIL (any FAIL dominates)" || bad "ensemble got '$v'"

v="$(RINNE_FLOOR_MODELS="mock:PASS,mock:PASS" bash "$ROOT/floor/floor_ensemble.sh" "$SPEC" "$CODE" | jq -r .verdict)"
[ "$v" = PASS ] && ok "ensemble PASS+PASS -> PASS" || bad "ensemble got '$v'"

v="$(RINNE_FLOOR_MODELS="mock:nope" bash "$ROOT/floor/floor_ensemble.sh" "$SPEC" "$CODE" | jq -r .verdict)"
[ "$v" = UNAVAILABLE ] && ok "ensemble all-unavailable -> UNAVAILABLE" || bad "ensemble got '$v'"

[ "$fail" = 0 ] && echo "floor.test: ALL PASS" || { echo "floor.test: FAILED"; exit 1; }
