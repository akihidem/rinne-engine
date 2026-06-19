// rinne gate tests — this IS our own L0 fortress (we dogfood loop-protocol on ourselves).
// Run: cd gate && node --test ./gate.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { consensus, decide } from './gate.mjs';

test('L0 failure short-circuits before any model vote is spent', () => {
  const r = decide({ l0: 'fail', reviews: ['accept', 'accept', 'accept'], floor: 'PASS' });
  assert.equal(r.action, 'REVISE');
  assert.equal(r.commitEligible, false);
  assert.equal(r.consensus, undefined); // votes were never counted
});

test('conservative tie-break: 1-1-1 resolves to reject (most conservative)', () => {
  assert.equal(consensus(['accept', 'revise', 'reject']).verdict, 'reject');
});

test('majority wins when present: 2 accept / 1 reject => accept', () => {
  assert.equal(consensus(['accept', 'accept', 'reject']).verdict, 'accept');
});

test('top tie resolves conservatively: 2 reject / 2 revise => reject', () => {
  assert.equal(consensus(['reject', 'reject', 'revise', 'revise']).verdict, 'reject');
});

test('happy path: L0 pass + consensus accept + adjudicated floor PASS => ACCEPT', () => {
  const r = decide({ l0: 'pass', reviews: ['accept', 'accept', 'revise'], floor: 'PASS' });
  assert.equal(r.action, 'ACCEPT');
  assert.equal(r.commitEligible, true);
});

test('THE PAYOFF: floor reproduced a real bug Claude unanimously accepted => REVISE', () => {
  // floor=FAIL here means a counterexample was deterministically reproduced (not a raw gemma4 opinion).
  const r = decide({ l0: 'pass', reviews: ['accept', 'accept', 'accept'], floor: 'FAIL' });
  assert.equal(r.action, 'REVISE');
  assert.equal(r.commitEligible, false);
});

test('floor UNCERTAIN (untestable concern) => HOLD, not a silent pass', () => {
  const r = decide({ l0: 'pass', reviews: ['accept', 'accept', 'accept'], floor: 'UNCERTAIN' });
  assert.equal(r.action, 'HOLD');
  assert.equal(r.commitEligible, false);
});

test('floor UNAVAILABLE never silently passes => HOLD', () => {
  const r = decide({ l0: 'pass', reviews: ['accept', 'accept', 'accept'], floor: 'UNAVAILABLE' });
  assert.equal(r.action, 'HOLD');
});

test('persistent unresolved floor escalates to the irreducible human checkpoint', () => {
  const r = decide({ l0: 'pass', reviews: ['accept', 'accept', 'accept'], floor: 'UNCERTAIN', priorHolds: 1, maxHolds: 2 });
  assert.equal(r.action, 'ESCALATE_HUMAN');
  assert.equal(r.commitEligible, false);
});
