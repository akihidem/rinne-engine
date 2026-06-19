#!/usr/bin/env node
// rinne gate — THE single source of truth for the accept / revise / hold decision.
//
// Composes existing principles:
//   - loop-protocol.md : L0 deterministic check is the fortress (砦). L0 fail => no model votes spent.
//   - kyogi (協議)      : 3 reviewers, majority vote, CONSERVATIVE tie-break (reject > revise > accept).
//
// The new piece — and the empirical lesson behind it:
//   A live run showed the heterogeneous floor (gemma4:8b) catches REAL bugs Claude+Claude can miss,
//   but ALSO false-positives on CORRECT code (it traced the code, confirmed it was right, then output
//   FAIL anyway). A blind floor veto would therefore escalate correct work to humans and destroy
//   "人間最小". So the floor is NOT a veto. It is an uncorrelated DEFECT-CANDIDATE GENERATOR whose
//   claims are ADJUDICATED before reaching this gate (a MODEL step instructed to ground each verdict by
//   executing the cited counterexample — NOT a mechanical guarantee). The mechanical ship-backstop is the
//   driver re-running real L0 + this gate on the artifact (see ARCHITECTURE "実行時の完全性").
//   By the time `floor` arrives here it is one of:
//     PASS        - floor found nothing, or every claim was refuted by execution
//     FAIL        - a claim was REPRODUCED deterministically => a real bug L0 didn't cover
//     UNCERTAIN   - floor raised a concern that could neither be executed nor refuted (residual risk)
//     UNAVAILABLE - floor offline / malformed (never a silent pass)

const SEVERITY = ['reject', 'revise', 'accept']; // index 0 = most conservative

export function consensus(verdicts) {
  const counts = { accept: 0, revise: 0, reject: 0 };
  for (const v of verdicts) {
    if (!(v in counts)) throw new Error(`bad verdict: ${v}`);
    counts[v]++;
  }
  const max = Math.max(...Object.values(counts));
  for (const v of SEVERITY) if (counts[v] === max) return { verdict: v, counts };
}

export function decide({ l0, reviews = [], floor, priorHolds = 0, maxHolds = 2 }) {
  const rec = { l0, priorHolds };

  // Fortress first. No model votes spent on code that fails deterministic checks.
  if (l0 !== 'pass') {
    return { ...rec, action: 'REVISE', commitEligible: false,
      reason: 'L0 fortress failed — no model votes spent' };
  }

  const c = consensus(reviews);
  rec.consensus = c.verdict;
  rec.consensusCounts = c.counts;
  if (c.verdict !== 'accept') {
    return { ...rec, action: 'REVISE', commitEligible: false, reason: `consensus=${c.verdict}` };
  }

  const f = (floor ?? 'UNAVAILABLE').toUpperCase();
  rec.floor = f;

  // Floor found a deterministically-reproduced bug Claude consensus missed: the heterogeneity payoff.
  if (f === 'FAIL') {
    return { ...rec, action: 'REVISE', commitEligible: false,
      reason: 'heterogeneous floor reproduced a defect L0 did not cover — fix it' };
  }
  // All clear from an uncorrelated source: commit-eligible.
  if (f === 'PASS') {
    return { ...rec, action: 'ACCEPT', commitEligible: true,
      reason: 'L0 + consensus + heterogeneous floor (adjudicated) all pass' };
  }

  // UNCERTAIN / UNAVAILABLE => cannot self-certify. This is the irreducible external checkpoint.
  const holds = priorHolds + 1;
  if (holds >= maxHolds) {
    return { ...rec, action: 'ESCALATE_HUMAN', commitEligible: false, holds,
      reason: `floor=${f} unresolved ${holds}x — residual risk only a human/3rd-party can clear` };
  }
  return { ...rec, action: 'HOLD', commitEligible: false, holds,
    reason: `floor=${f} — requeue once; escalate if it persists` };
}

// CLI: echo '{"l0":"pass","reviews":["accept","accept","accept"],"floor":"FAIL"}' | node gate.mjs
if (import.meta.url === `file://${process.argv[1]}`) {
  const chunks = [];
  process.stdin.on('data', (d) => chunks.push(d));
  process.stdin.on('end', () => {
    const input = JSON.parse(chunks.join('') || '{}');
    process.stdout.write(JSON.stringify(decide(input)));
  });
}
