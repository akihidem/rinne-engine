#!/usr/bin/env bash
# Mock rinne engine for OFFLINE driver tests. Echoes a canned RINNE_RESULT so the driver's
# deterministic logic (re-gate, ledger, queue state machine) can be tested without any model.
# Status via RINNE_MOCK_STATUS (default ACCEPT). Wire in via RINNE_ENGINE_SH=test/mock-engine.sh.
set -uo pipefail
echo "RINNE_RESULT=$(jq -nc --arg s "${RINNE_MOCK_STATUS:-ACCEPT}" \
  '{status:$s, final:{gate:{consensus:"accept", floor:"PASS"}}, iter:1, engine:"mock"}')"
