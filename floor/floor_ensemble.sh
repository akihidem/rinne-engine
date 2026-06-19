#!/usr/bin/env bash
# rinne floor ENSEMBLE — run several non-Claude auditors and combine conservatively.
#
# Why: a single 8B floor has high variance (it false-positives, and it misses). Running >1 model
# raises the RECALL of real defects (more uncorrelated chances to flag) at the cost of more
# adjudication. False positives are harmless here because every FAIL is adjudicated by deterministic
# execution downstream — so "any model says FAIL => ensemble FAIL" is the right, conservative rule.
#
# Honesty: the locally-available models are all Gemma-family (gemma4:latest 8B, gemma4:e2b 5.1B,
# gemma4-chat). Same family => partially correlated. Size/tune diversity decorrelates SOME failures,
# but a true floor wants different lineages (a non-Gemma model). Documented limitation, not a fix.
#
# Combine rule:  any FAIL -> FAIL (union of those models' issues) | else any PASS -> PASS | else UNAVAILABLE
#   usage: floor_ensemble.sh <spec_file> <code_file>     (models via RINNE_FLOOR_MODELS, comma-sep)
set -euo pipefail

SPEC="${1:?usage: floor_ensemble.sh <spec_file> <code_file>}"
CODE="${2:?usage: floor_ensemble.sh <spec_file> <code_file>}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Default NOW = Claude (interim, same-lineage placeholder). Real floor later: "codex:<model>".
# Multi-lineage ensemble example: "codex:gpt-x,ollama:gemma4:e2b" (OpenAI + Google = uncorrelated).
IFS=',' read -ra MODELS <<< "${RINNE_FLOOR_MODELS:-claude:claude-opus-4-8}"

results='[]'
for raw in "${MODELS[@]}"; do
  m="$(printf '%s' "$raw" | xargs)"   # trim whitespace
  [ -z "$m" ] && continue
  v="$(RINNE_FLOOR_MODEL="$m" bash "$HERE/floor_audit.sh" "$SPEC" "$CODE" 2>/dev/null || true)"
  printf '%s' "$v" | jq -e '.verdict' >/dev/null 2>&1 || v='{"verdict":"UNAVAILABLE","issues":[],"reason":"no/garbled output"}'
  results="$(jq -c --arg m "$m" --argjson v "$v" \
    '. + [{model:$m, verdict:$v.verdict, issues:($v.issues//[]), reason:($v.reason//"")}]' <<<"$results")"
done

printf '%s' "$results" | jq -c -f "$HERE/combine.jq"
