#!/usr/bin/env bash
# rinne continuous driver — the 連続自律運転 (continuous autonomous) wrapper.
#
# Pulls pending tasks from state/queue.json, runs the engine HEADLESSLY via `cc -p`
# (which invokes the rinne Workflow), appends every decision to the append-only ledger,
# requeues HOLD/REVISE, and PARKS only ESCALATE_HUMAN for the human.
#
# Human involvement = (1) seeding goals, (2) clearing the escalated/ parking lot,
#                     (3) periodic ledger audit. Everything between is autonomous.
#
# Env: RINNE_SLEEP (default 30s)   RINNE_MAX_TASKS (0 = run forever)   RINNE_DRY_RUN=1 (no cc -p)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${RINNE_STATE_DIR:-$ROOT/state}"   # overridable for offline tests (isolated state)
mkdir -p "$STATE_DIR"
SEED="${RINNE_SEED:-$ROOT/state/queue.seed.json}"
QUEUE="$STATE_DIR/queue.json"
LEDGER="$STATE_DIR/ledger.jsonl"
PARKED="$STATE_DIR/escalated.jsonl"
ENGINE="$ROOT/engine/rinne.workflow.js"
ENGINE_SH="${RINNE_ENGINE_SH:-$ROOT/engine/run_task.sh}"   # overridable for offline tests (mock engine)
SLEEP="${RINNE_SLEEP:-30}"
MAX_TASKS="${RINNE_MAX_TASKS:-0}"
DRY_RUN="${RINNE_DRY_RUN:-0}"
# Engine selection (RINNE_ENGINE):
#   bash      (DEFAULT) -> engine/run_task.sh : per-agent claude-cli-run (single-turn each) + bash gates.
#             Full SUBSCRIPTION quota, no `claude -p`, no background Workflow. This is why the naive
#             "swap claude -p for claude-cli-run" failed earlier: claude-cli-run is single-turn and can't
#             host a background Workflow. Orchestrating per-agent single-turn calls in bash is the fix.
#   workflow  -> `claude -p` runs engine/rinne.workflow.js (background Workflow, richer primitives, but
#             draws from the metered Agent-SDK credit pool). Fallback for when you want the JS engine.
# (`cc` on this box is /usr/bin/cc, the C compiler — unrelated.)
RINNE_ENGINE="${RINNE_ENGINE:-bash}"
CLAUDE_BIN="${RINNE_CLAUDE_BIN:-$(command -v claude || echo claude)}"

ts()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
say() { echo "[$(ts)] $*" >&2; }

[ -f "$QUEUE" ] || { cp "$SEED" "$QUEUE"; say "seeded queue from $(basename "$SEED")"; }

set_status() {  # $1=id $2=status
  local tmp; tmp="$(mktemp)"
  jq --arg id "$1" --arg st "$2" '(.tasks[] | select(.id==$id)).status=$st' "$QUEUE" >"$tmp" && mv "$tmp" "$QUEUE"
}

done_count=0
while :; do
  task="$(jq -c 'first(.tasks[] | select(.status=="pending"))' "$QUEUE" 2>/dev/null || echo null)"
  if [ "$task" = "null" ] || [ -z "$task" ]; then
    say "queue has no pending task — idle ${SLEEP}s"; sleep "$SLEEP"; continue
  fi

  id="$(printf '%s' "$task" | jq -r '.id')"
  say "picked task: $id"
  set_status "$id" running

  # Resolve relative paths to absolute and inject repoRoot, so the engine gets real paths.
  abs_args="$(printf '%s' "$task" | jq -c --arg root "$ROOT" '
    def abs(p): if (p|startswith("/")) then p else $root + "/" + p end;
    .args | .repoRoot=$root | .targetDir=abs(.targetDir) | .specPath=abs(.specPath)')"

  tdir="$(printf '%s' "$abs_args" | jq -r '.targetDir')"
  l0="$(printf '%s' "$abs_args" | jq -r '.l0cmd')"
  # B4 (RCE guard): task args are NOT implicitly trusted. l0cmd must be a simple command (safe charset,
  # no shell metacharacters); targetDir must not escape the repo. Refuse instead of executing.
  if ! printf '%s' "$l0" | grep -qE '^[A-Za-z0-9 ._/-]+$'; then
    say "REFUSED $id: unsafe l0cmd (shell metacharacters): $l0"; set_status "$id" rejected
    done_count=$((done_count+1)); { [ "$MAX_TASKS" -gt 0 ] && [ "$done_count" -ge "$MAX_TASKS" ]; } && break; continue
  fi
  if printf '%s' "$task" | jq -r '.args.targetDir' | grep -q '\.\.'; then
    say "REFUSED $id: targetDir path escape"; set_status "$id" rejected
    done_count=$((done_count+1)); { [ "$MAX_TASKS" -gt 0 ] && [ "$done_count" -ge "$MAX_TASKS" ]; } && break; continue
  fi

  if [ "$DRY_RUN" = "1" ]; then
    say "DRY_RUN: would run engine with args: $abs_args"
    set_status "$id" pending
    done_count=$((done_count+1)); [ "$MAX_TASKS" -gt 0 ] && [ "$done_count" -ge "$MAX_TASKS" ] && break
    sleep 1; continue
  fi

  if [ "$RINNE_ENGINE" = workflow ]; then
    prompt="Invoke the Workflow tool with scriptPath \"$ENGINE\" and args ${abs_args}. Wait for it to complete (a completion notification will arrive), then print exactly ONE line beginning with RINNE_RESULT= followed by the Workflow return value as compact single-line JSON. Print nothing after that line."
    out="$("$CLAUDE_BIN" -p "$prompt" --permission-mode bypassPermissions --max-turns 40 2>/dev/null || true)"
  else
    # bash orchestrator: full subscription quota (per-agent claude-cli-run + deterministic bash gates).
    out="$(bash "$ENGINE_SH" "$abs_args" 2>>/tmp/rinne_run_task.err || true)"
  fi

  line="$(printf '%s' "$out" | grep '^RINNE_RESULT=' | tail -1 || true)"
  decision="${line#RINNE_RESULT=}"; [ -n "$decision" ] || decision='{}'
  status="$(printf '%s' "$decision" | jq -r '.status // "UNKNOWN"' 2>/dev/null || echo UNKNOWN)"
  # Build the ledger line with jq so a malformed decision can never corrupt the JSONL audit trail.
  # NOTE: `decision` is already defaulted to '{}' upstream; do NOT write "${decision:-{}}" here — bash
  # brace-matching closes the expansion at the first '}' of the default, appending a stray '}' that makes
  # the JSON invalid (that bug forced every line into the decision_raw fallback).
  jq -cn --arg ts "$(ts)" --arg task "$id" --arg status "$status" --argjson decision "$decision" \
    '{ts:$ts,task:$task,status:$status,decision:$decision}' >>"$LEDGER" 2>/dev/null \
    || jq -cn --arg ts "$(ts)" --arg task "$id" --arg status "$status" --arg raw "$decision" \
        '{ts:$ts,task:$task,status:$status,decision_raw:$raw}' >>"$LEDGER"
  say "task $id -> $status (agent-reported)"

  # B1 (mechanical fortress): the in-workflow L0/gate are agent-REPORTED (a Claude agent runs the
  # command and relays the verdict — not a deterministic capture). Before honoring a ship, RE-RUN the
  # deterministic fortress on the real artifact: real L0 exit code + real gate.mjs. Consensus/floor
  # verdicts are genuine model judgments (passed through); L0 + the gate combination are now mechanical,
  # so a hallucinated "pass"/"ACCEPT" can never ship code that actually fails the oracle.
  if [ "$status" = "ACCEPT" ]; then
    real_l0=fail; ( cd "$tdir" && $l0 ) >/dev/null 2>&1 && real_l0=pass
    cons="$(printf '%s' "$decision" | jq -r '.final.gate.consensus // "reject"')"
    floorv="$(printf '%s' "$decision" | jq -r '.final.gate.floor // "UNAVAILABLE"')"
    real_action="$(printf '{"l0":"%s","reviews":["%s"],"floor":"%s","priorHolds":0}' "$real_l0" "$cons" "$floorv" \
                   | node "$ROOT/gate/gate.mjs" 2>/dev/null | jq -r '.action // "REVISE"' 2>/dev/null || echo REVISE)"
    if [ "$real_action" != "ACCEPT" ]; then
      say "RE-GATE OVERRODE agent ACCEPT for $id: real_l0=$real_l0 -> $real_action"
      jq -cn --arg ts "$(ts)" --arg task "$id" --arg rl0 "$real_l0" --arg ra "$real_action" \
        '{ts:$ts,task:$task,event:"regate-override",real_l0:$rl0,real_action:$ra}' >>"$LEDGER"
      status="$real_action"
    else
      say "re-gate CONFIRMED ACCEPT for $id (real_l0=$real_l0)"
    fi
  fi

  case "$status" in
    ACCEPT)         set_status "$id" "done" ;;
    ESCALATE_HUMAN) set_status "$id" escalated; printf '%s\n' "$decision" >>"$PARKED" ;;
    *)              set_status "$id" pending ;;  # HOLD / REVISE / MAX_ITER / UNKNOWN -> retry later
  esac

  done_count=$((done_count+1))
  if [ "$MAX_TASKS" -gt 0 ] && [ "$done_count" -ge "$MAX_TASKS" ]; then say "max tasks reached"; break; fi
  sleep "$SLEEP"
done
