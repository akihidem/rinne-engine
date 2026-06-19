#!/usr/bin/env bash
# Deterministic test of the rinne ensemble combine rule (no Ollama needed).
# Feeds synthetic per-model results through combine.jq and checks the combined verdict.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail=0

expect() {  # $1=label  $2=expected_verdict  $3=results_json
  local got
  got="$(printf '%s' "$3" | jq -r -f "$HERE/combine.jq" 2>/dev/null | jq -r '.verdict' 2>/dev/null \
        || printf '%s' "$3" | jq -c -f "$HERE/combine.jq" | jq -r '.verdict')"
  if [ "$got" = "$2" ]; then echo "  ok: $1 -> $got"; else echo "  FAIL: $1 expected $2 got $got"; fail=1; fi
}

R_PF='[{"model":"a","verdict":"PASS","issues":[]},{"model":"b","verdict":"FAIL","issues":["x"]}]'
R_PP='[{"model":"a","verdict":"PASS","issues":[]},{"model":"b","verdict":"PASS","issues":[]}]'
R_UU='[{"model":"a","verdict":"UNAVAILABLE","issues":[]},{"model":"b","verdict":"UNAVAILABLE","issues":[]}]'
R_PU='[{"model":"a","verdict":"PASS","issues":[]},{"model":"b","verdict":"UNAVAILABLE","issues":[]}]'
R_FU='[{"model":"a","verdict":"FAIL","issues":["y"]},{"model":"b","verdict":"UNAVAILABLE","issues":[]}]'

echo "ensemble combine rule:"
expect "any FAIL dominates (PASS+FAIL)"        FAIL        "$R_PF"
expect "all PASS"                              PASS        "$R_PP"
expect "all UNAVAILABLE"                       UNAVAILABLE "$R_UU"
expect "PASS + UNAVAILABLE -> PASS"            PASS        "$R_PU"
expect "FAIL + UNAVAILABLE -> FAIL"            FAIL        "$R_FU"

# issue union for FAIL case
issues="$(printf '%s' "$R_PF" | jq -c -f "$HERE/combine.jq" | jq -c '.issues')"
[ "$issues" = '["x"]' ] && echo "  ok: FAIL issues union -> $issues" || { echo "  FAIL: issues union got $issues"; fail=1; }

[ "$fail" = 0 ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
