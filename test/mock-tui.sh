#!/usr/bin/env bash
# Mock claude-cli-run for OFFLINE rinne tests (no network, no model, no quota).
# Returns canned output keyed off the prompt's role. Wire in via RINNE_CLAUDE_TUI=test/mock-tui.sh.
#   - generate  : NO-OP (tests pre-place the impl file); just confirms.
#   - reviewer  : {"verdict": <RINNE_MOCK_VERDICT|accept>}
#   - ADJUDICATOR: {"adjudicated": <RINNE_MOCK_ADJ|PASS>}
set -uo pipefail
prompt="${*: -1}"   # claude-cli-run takes the prompt as the last positional arg
case "$prompt" in
  *"generation agent"*) echo "mock: impl already in place (no-op generate)" ;;
  *"reviewer"*)         printf '{"verdict":"%s","notes":"mock"}\n' "${RINNE_MOCK_VERDICT:-accept}" ;;
  *"ADJUDICATOR"*)      printf '{"adjudicated":"%s","evidence":"mock"}\n' "${RINNE_MOCK_ADJ:-PASS}" ;;
  *)                    echo "mock: ok" ;;
esac
