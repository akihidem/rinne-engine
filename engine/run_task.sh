#!/usr/bin/env bash
# rinne engine — BASH orchestrator variant (full subscription quota).
#
# Why this exists: the Workflow-tool engine (engine/rinne.workflow.js) must be launched by `claude -p`
# (background Workflow + multi-turn completion), which draws from the metered Agent-SDK credit pool.
# The TUI wrapper (claude-cli-run) is SINGLE-TURN and can't host a background Workflow. So for fully
# subscription-quota operation, this script orchestrates the SAME pipeline in bash, calling claude-cli-run
# ONCE PER model step (each is single-turn = a perfect fit), and running the deterministic gates
# (L0, floor ensemble, gate.mjs) directly in bash — which also makes the fortress mechanical, not reported.
#
# Pipeline per iteration: generate -> L0(bash) -> consensus x3 -> floor(bash) -> adjudicate? -> gate(bash)
# Prints one line  RINNE_RESULT={...}  on stdout (same contract the driver greps). Diagnostics -> stderr.
#   usage: run_task.sh '<json args>'   (json: goal,targetDir,implFile,specPath,l0cmd,repoRoot[,maxIter,floorModels])
set -uo pipefail   # deliberately NOT -e: each step's failure is handled explicitly

ARGS="${1:?usage: run_task.sh '<json args>'}"
g() { printf '%s' "$ARGS" | jq -r "$1" 2>/dev/null; }
goal="$(g '.goal')"; targetDir="$(g '.targetDir')"; implFile="$(g '.implFile')"
specPath="$(g '.specPath')"; l0cmd="$(g '.l0cmd')"; repoRoot="$(g '.repoRoot')"
maxIter="$(g '.maxIter // 3')"; floorModels="$(g '.floorModels // "claude:claude-opus-4-8"')"
for v in goal targetDir implFile specPath l0cmd repoRoot; do
  [ -n "${!v}" ] && [ "${!v}" != null ] || { echo "RINNE_RESULT={\"status\":\"BAD_ARGS\",\"missing\":\"$v\"}"; exit 0; }
done

TUI="${RINNE_CLAUDE_TUI:-$(command -v claude-cli-run || echo claude-cli-run)}"
err() { echo "[run_task] $*" >&2; }
json_line() { grep -oE '\{.*\}' | tail -1; }

# pure Q&A (no tools, code+spec embedded in the prompt) — single-turn, subscription quota
ask_qa() { "$TUI" --no-sentinel --timeout 180 "$1" 2>/dev/null || true; }
# work call (may write files / run python) — needs cwd + tools; sentinel waits for true completion
ask_work() { "$TUI" --cwd "$targetDir" --permission-mode bypassPermissions --timeout 300 "$1" 2>/dev/null || true; }

declare -A LENS=(
  [correctness]="spec compliance, logic bugs, edge cases (empty/zero/negative/overflow/None/off-by-one)"
  [architecture]="structure, naming, complexity, maintainability"
  [adversary]="what input breaks this? security, tail risk, falsifiability"
)

feedback=""; holds=0; action="MAX_ITER"; consensus=""; floorv=""; iter=0
for ((iter=1; iter<=maxIter; iter++)); do
  # ---- generate ----
  err "iter $iter: generate"
  ask_work "You are a rinne generation agent. Implement ONLY the file $implFile in the current directory.
GOAL: $goal
Read the spec at $specPath and any frozen test_*.py here for the exact contract.
HARD RULES: do NOT modify any test_*.py (frozen L0 oracle). No external libraries. Write only $implFile.
${feedback:+PRIOR FEEDBACK — fix exactly these:
$feedback}
Write the file now, then briefly confirm." >/dev/null

  # ---- L0 fortress (deterministic, real exit code) ----
  if ( cd "$targetDir" && $l0cmd ) >"/tmp/rinne_l0_$$.log" 2>&1; then l0=pass; else l0=fail; fi
  err "iter $iter: L0=$l0"
  if [ "$l0" != pass ]; then feedback="L0 ($l0cmd) FAILED:
$(tail -20 "/tmp/rinne_l0_$$.log")"; continue; fi

  # ---- consensus x3 (single-turn Q&A, code+spec embedded) ----
  code="$(cat "$targetDir/$implFile")"; spec="$(cat "$specPath")"
  verdicts=()
  for lens in correctness architecture adversary; do
    out="$(ask_qa "You are the rinne $lens reviewer (kyogi-style). Lens: ${LENS[$lens]}.
Review the code against the spec. Output ONLY one compact JSON line: {\"verdict\":\"accept|revise|reject\",\"notes\":\"...\"}

# SPEC
$spec

# CODE ($implFile)
$code")"
    v="$(printf '%s' "$out" | json_line | jq -r '.verdict' 2>/dev/null)"
    case "$v" in accept|revise|reject) ;; *) v=revise ;; esac   # parse-fail => revise (re-iterate, never ship)
    verdicts+=("$v"); err "iter $iter: review:$lens=$v"
  done

  # ---- floor ensemble (deterministic bash; claude provider uses claude-cli-run = subscription quota) ----
  floor_json="$(RINNE_FLOOR_MODELS="$floorModels" bash "$repoRoot/floor/floor_ensemble.sh" "$specPath" "$targetDir/$implFile" 2>/dev/null || echo '{"verdict":"UNAVAILABLE","issues":[]}')"
  floorv="$(printf '%s' "$floor_json" | jq -r '.verdict' 2>/dev/null || echo UNAVAILABLE)"
  adjud="$floorv"
  err "iter $iter: floor=$floorv"
  if [ "$floorv" = FAIL ]; then
    issues="$(printf '%s' "$floor_json" | jq -r '(.issues // [])[] | "- \(.)"' 2>/dev/null)"
    out="$(ask_work "You are the rinne floor ADJUDICATOR. A heterogeneous auditor flagged $implFile:
$issues
For EACH issue, GROUND your verdict in EXECUTION: run python here to test the cited input against the spec $specPath.
'refuted'=you executed a check showing CORRECT behavior; 'confirmed'=executed showing WRONG; 'uncertain'=no runnable check.
You may run the frozen tests + ad-hoc python; do NOT modify $implFile or any test_*.py.
Output ONLY one compact JSON line: {\"adjudicated\":\"PASS|FAIL|UNCERTAIN\",\"evidence\":\"what you ran\"}")"
    a="$(printf '%s' "$out" | json_line | jq -r '.adjudicated' 2>/dev/null)"
    case "$a" in PASS|FAIL|UNCERTAIN) adjud="$a" ;; *) adjud=UNCERTAIN ;; esac
    err "iter $iter: adjudicated=$adjud"
  fi

  # ---- gate (deterministic — tested single source of truth) ----
  reviews_json="$(printf '%s\n' "${verdicts[@]}" | jq -R . | jq -sc .)"
  gate_in="$(jq -nc --argjson r "$reviews_json" --arg f "$adjud" --argjson h "$holds" '{l0:"pass",reviews:$r,floor:$f,priorHolds:$h}')"
  gate_out="$(printf '%s' "$gate_in" | node "$repoRoot/gate/gate.mjs" 2>/dev/null || echo '{}')"
  action="$(printf '%s' "$gate_out" | jq -r '.action // "REVISE"')"
  consensus="$(printf '%s' "$gate_out" | jq -r '.consensus // ""')"
  err "iter $iter: gate -> $action (consensus=$consensus floor=$adjud)"

  case "$action" in
    ACCEPT|ESCALATE_HUMAN) break ;;
    HOLD) holds=$((holds+1)); feedback="floor=$adjud unresolved; consensus=$consensus" ;;
    *) feedback="consensus=$consensus; floor=$adjud — fix the flagged issues" ;;
  esac
done
rm -f "/tmp/rinne_l0_$$.log"

printf 'RINNE_RESULT=%s\n' "$(jq -nc --arg s "$action" --arg c "$consensus" --arg f "$floorv" --argjson it "$iter" \
  '{status:$s, final:{gate:{consensus:$c, floor:$f}}, iter:$it, engine:"bash"}')"
