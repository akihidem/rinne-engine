#!/usr/bin/env bash
# rinne floor — provider-pluggable independent auditor.
#
# The floor exists to catch what same-family review misses (loop-protocol.md: "生成も検品も同一Claude族
# のため、Claudeが系統的に誤る欠陥は両者が共に見逃す"). Its VALUE comes from a DIFFERENT model lineage.
#
# Provider is selected by the model spec (env RINNE_FLOOR_MODEL, or whatever the ensemble passes):
#   ollama:<model>   local, free, NON-Claude (gemma4 ...). Weak (8B) but truly different lineage.
#   claude:<model>   via claude-cli-run (TUI wrapper -> normal SUBSCRIPTION quota, not the metered SDK
#                    credit pool that `claude -p` consumes). *** INTERIM PLACEHOLDER *** — SAME lineage as
#                    the panel, so NO heterogeneity guarantee (only tier-diversity, Opus floor vs Sonnet
#                    panel). Single-turn Q&A, which is exactly what the TUI wrapper handles well.
#   codex:<model> / openai:<model>   OpenAI API. *** THE INTENDED REAL FLOOR *** — non-Claude AND strong.
#                    Needs OPENAI_API_KEY; UNAVAILABLE (never silent PASS) until that is set.
#
# Bare "gemma4:latest" (no known prefix) => ollama, for backward compatibility.
# Refute-by-default: uncertain => FAIL. Offline/garbled => UNAVAILABLE, exit!=0 (NEVER a silent PASS).
#   usage: floor_audit.sh <spec_file> <code_file>
set -euo pipefail

SPEC_FILE="${1:?usage: floor_audit.sh <spec_file> <code_file>}"
CODE_FILE="${2:?usage: floor_audit.sh <spec_file> <code_file>}"
SPEC_MODEL="${RINNE_FLOOR_MODEL:-claude:claude-opus-4-8}"   # default NOW = Claude (interim placeholder)

spec="$(cat "$SPEC_FILE")"
code="$(cat "$CODE_FILE")"

read -r -d '' INSTR <<'EOF' || true
You are an INDEPENDENT code auditor. Your job is to REFUTE the claim that this code correctly and
safely satisfies the spec. Hunt for: spec violations, logic errors, unhandled edge cases (empty / zero /
negative / overflow / None / off-by-one), security issues, and silently-wrong results.
Be concrete: name the exact input or line that fails.
STRICT decision rule: if you find ANY real defect, OR you cannot fully verify correctness, verdict = "FAIL".
Output verdict = "PASS" only if you genuinely find no defect after real effort.
Respond ONLY as one line of compact JSON:
{"verdict":"PASS|FAIL","confidence":0.0-1.0,"issues":["concrete defect","..."],"reason":"one line"}
EOF

prompt="$INSTR

# SPEC
$spec

# CODE
$code
"

emit_unavailable() { printf '{"verdict":"UNAVAILABLE","confidence":0,"issues":["%s"],"reason":"floor unavailable"}\n' "$1"; exit 3; }

case "$SPEC_MODEL" in
  ollama:*) provider=ollama; model="${SPEC_MODEL#ollama:}" ;;
  claude:*) provider=claude; model="${SPEC_MODEL#claude:}" ;;
  openai:*) provider=openai; model="${SPEC_MODEL#openai:}" ;;
  codex:*)  provider=openai; model="${SPEC_MODEL#codex:}" ;;
  mock:*)   provider=mock;   model="${SPEC_MODEL#mock:}" ;;   # OFFLINE TESTING ONLY (no network/model)
  *)        provider=ollama; model="$SPEC_MODEL" ;;   # backward-compat: bare "gemma4:latest"
esac

inner=""
case "$provider" in
  ollama)
    url="${RINNE_OLLAMA_URL:-http://localhost:11434}"
    payload="$(jq -n --arg m "$model" --arg p "$prompt" '{model:$m, prompt:$p, stream:false, format:"json", options:{temperature:0.2}}')"
    resp="$(curl -s --max-time 180 "$url/api/generate" -d "$payload" 2>/dev/null || true)"
    [ -n "$resp" ] || emit_unavailable "ollama unreachable"
    inner="$(printf '%s' "$resp" | jq -r '.response // empty')"
    ;;
  claude)
    echo "rinne floor WARNING: provider=claude is SAME-LINEAGE (no heterogeneity guarantee; interim placeholder until codex:)" >&2
    # Use the TUI wrapper (claude-cli-run) instead of `claude -p`, so floor calls draw from the normal
    # subscription quota rather than the metered monthly Agent-SDK credit pool (claude-headless-via-tui).
    tui="${RINNE_CLAUDE_TUI:-$(command -v claude-cli-run 2>/dev/null || echo claude-cli-run)}"
    [ -x "$tui" ] || emit_unavailable "claude-cli-run (TUI wrapper) not found at $tui"
    out="$("$tui" --model "$model" --no-sentinel --timeout 180 "$prompt
Remember: output ONLY the one-line JSON, nothing else." 2>/dev/null || true)"
    inner="$(printf '%s' "$out" | grep -oE '\{.*\}' | tail -1 || true)"
    ;;
  openai)
    [ -n "${OPENAI_API_KEY:-}" ] || emit_unavailable "OPENAI_API_KEY unset — codex floor not yet enabled"
    body="$(jq -n --arg m "$model" --arg p "$prompt" '{model:$m, temperature:0.2, response_format:{type:"json_object"}, messages:[{role:"user",content:$p}]}')"
    resp="$(curl -s --max-time 120 https://api.openai.com/v1/chat/completions \
      -H "Authorization: Bearer ${OPENAI_API_KEY}" -H 'Content-Type: application/json' -d "$body" 2>/dev/null || true)"
    [ -n "$resp" ] || emit_unavailable "openai unreachable"
    inner="$(printf '%s' "$resp" | jq -r '.choices[0].message.content // empty' 2>/dev/null || true)"
    ;;
  mock)
    # OFFLINE TESTING ONLY: "mock:PASS" / "mock:FAIL" return that verdict; anything else => UNAVAILABLE.
    case "${model^^}" in
      PASS) inner='{"verdict":"PASS","confidence":1,"issues":[],"reason":"mock"}' ;;
      FAIL) inner='{"verdict":"FAIL","confidence":1,"issues":["mock-issue"],"reason":"mock"}' ;;
      *)    emit_unavailable "mock:$model" ;;
    esac
    ;;
esac

[ -n "$inner" ] || emit_unavailable "empty floor response ($provider:$model)"

if printf '%s' "$inner" | jq -e '.verdict' >/dev/null 2>&1; then
  printf '%s' "$inner" | jq -c '{verdict:(.verdict|ascii_upcase), confidence:(.confidence//0), issues:(.issues//[]), reason:(.reason//""), provider:"'"$provider"'", model:"'"$model"'"}'
else
  emit_unavailable "unparseable verdict ($provider:$model)"
fi
