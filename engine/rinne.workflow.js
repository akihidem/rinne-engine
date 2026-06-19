export const meta = {
  name: 'rinne-engine',
  description: 'Drive ONE coding task to a gated decision: generate -> L0 -> consensus -> heterogeneous floor -> adjudicate -> gate, iterating on feedback.',
  phases: [
    { title: 'Generate' },
    { title: 'L0' },
    { title: 'Consensus' },
    { title: 'Floor' },
    { title: 'Gate' },
  ],
}

// args (passed via the Workflow tool): { goal, targetDir, implFile, specPath, l0cmd, repoRoot, maxIter }
// Tolerate args arriving as either a JSON object or a JSON-encoded string.
let a = args || {}
if (typeof a === 'string') { try { a = JSON.parse(a) } catch (e) { a = {} } }
// floorModels default NOW = Claude (interim placeholder; same lineage = no heterogeneity guarantee).
// Future real floor: set to 'codex:<model>' (non-Claude + strong) once OPENAI_API_KEY is configured.
const { goal, targetDir, implFile, specPath, l0cmd, repoRoot, maxIter = 3, floorModels = 'claude:claude-opus-4-8' } = a
if (!goal || !targetDir || !implFile || !specPath || !l0cmd || !repoRoot) {
  return { status: 'BAD_ARGS', need: ['goal', 'targetDir', 'implFile', 'specPath', 'l0cmd', 'repoRoot'], got: a }
}

const SCHEMA_GEN = { type: 'object', required: ['summary'], properties: { summary: { type: 'string' } }, additionalProperties: true }
const SCHEMA_L0 = { type: 'object', required: ['pass', 'log'], properties: { pass: { type: 'boolean' }, log: { type: 'string' } } }
const SCHEMA_REVIEW = { type: 'object', required: ['verdict', 'notes'], properties: { verdict: { type: 'string', enum: ['accept', 'revise', 'reject'] }, notes: { type: 'string' } } }
const SCHEMA_FLOOR = { type: 'object', required: ['raw'], properties: { raw: { type: 'string' }, issues: { type: 'array', items: { type: 'string' } }, reason: { type: 'string' }, models: { type: 'array', items: { type: 'object' } } } }
const SCHEMA_ADJ = { type: 'object', required: ['adjudicated'], properties: { adjudicated: { type: 'string', enum: ['PASS', 'FAIL', 'UNCERTAIN', 'UNAVAILABLE'] }, confirmed: { type: 'array', items: { type: 'string' } }, refuted: { type: 'array', items: { type: 'string' } }, uncertain: { type: 'array', items: { type: 'string' } }, evidence: { type: 'string' } } }
const SCHEMA_GATE = { type: 'object', required: ['action'], properties: { action: { type: 'string' }, commitEligible: { type: 'boolean' }, reason: { type: 'string' }, consensus: { type: 'string' }, floor: { type: 'string' } } }

// kyogi-style panel: 3 independent lenses, majority vote, conservative tie-break (in gate.mjs).
const LENSES = [
  { key: 'correctness', brief: 'spec compliance, logic bugs, edge cases (empty/zero/negative/overflow/None/off-by-one)' },
  { key: 'architecture', brief: 'structure, naming, complexity, maintainability, fit to the codebase' },
  { key: 'adversary', brief: 'what input breaks this? security, tail risk, falsifiability — what observation would retire it?' },
]

const ledger = []
let feedback = ''
let holds = 0
let final = null

for (let iter = 1; iter <= maxIter; iter++) {
  // ---- Generate ----
  phase('Generate')
  const gen = await agent(
    `You are a rinne generation agent. Implement the goal by writing ONLY ${targetDir}/${implFile}.
GOAL: ${goal}
Read the spec at ${specPath} and any frozen test_*.py in ${targetDir} for the exact contract.
HARD RULES: do NOT modify any test_*.py (the frozen L0 oracle). No external libraries. Write only ${implFile}.
${feedback ? 'PRIOR FEEDBACK — fix exactly these and nothing else:\n' + feedback : ''}
Write the file, then return a one-line summary.`,
    { phase: 'Generate', label: `gen#${iter}`, schema: SCHEMA_GEN, model: 'sonnet' }
  )

  // ---- L0 fortress (deterministic; if it fails we spend NO model votes) ----
  phase('L0')
  const l0 = await agent(
    `Run the rinne L0 fortress. Execute exactly:  ( cd ${targetDir} && ${l0cmd} )
Report {pass: was the exit code 0?, log: last ~30 lines of combined stdout+stderr}. Do NOT fix anything.`,
    { phase: 'L0', label: `L0#${iter}`, schema: SCHEMA_L0, model: 'haiku' }
  )
  if (!l0.pass) {
    feedback = `L0 (${l0cmd}) FAILED:\n${l0.log}`
    ledger.push({ iter, l0: 'fail', action: 'REVISE', reason: 'L0 failed' })
    log(`iter ${iter}: L0 FAIL -> revise`)
    continue
  }

  // ---- Consensus panel ----
  phase('Consensus')
  const reviews = (await parallel(LENSES.map((L) => () =>
    agent(
      `You are the rinne ${L.key} reviewer (kyogi-style). Lens: ${L.brief}.
Review ${targetDir}/${implFile} against the spec ${specPath} and the frozen tests in ${targetDir}.
Return verdict in {accept, revise, reject} with specific notes citing lines/inputs.`,
      { phase: 'Consensus', label: `review:${L.key}#${iter}`, schema: SCHEMA_REVIEW, model: 'sonnet' }
    ).then((r) => ({ ...r, lens: L.key }))
  ))).filter(Boolean)
  const verdicts = reviews.map((r) => r.verdict)

  // ---- Heterogeneous floor (gemma4) + deterministic adjudication ----
  phase('Floor')
  const floorRaw = await agent(
    `Run the rinne heterogeneous floor ENSEMBLE (non-Claude auditors). Execute exactly:
  RINNE_FLOOR_MODELS='${floorModels}' bash ${repoRoot}/floor/floor_ensemble.sh ${specPath} ${targetDir}/${implFile}
It prints JSON {verdict, models, issues, reason}. Return {raw: <verdict PASS|FAIL|UNAVAILABLE>, issues: <issues array>, reason: <reason>, models: <models array>}. Do not edit code.`,
    { phase: 'Floor', label: `floor#${iter}`, schema: SCHEMA_FLOOR, model: 'haiku' }
  )

  let adjudicated = (floorRaw.raw || 'UNAVAILABLE').toUpperCase()
  let adjDetail = null
  if (adjudicated === 'FAIL') {
    // The floor is uncorrelated but NOISY (it false-positives on correct code). Adjudicate by EXECUTION.
    const adj = await agent(
      `You are the rinne floor ADJUDICATOR. A heterogeneous (non-Claude) auditor flagged ${targetDir}/${implFile}:
${(floorRaw.issues || []).map((s, i) => `  ${i + 1}. ${s}`).join('\n')}
For EACH issue, GROUND your verdict in EXECUTION, never opinion:
 - Derive the concrete input it claims fails; run python in ${targetDir} to test that input against the spec ${specPath}.
 - 'refuted' ONLY if you executed a check showing CORRECT behavior on that input.
 - 'confirmed' ONLY if you executed a check showing WRONG behavior.
 - 'uncertain' if it cites no runnable input or you cannot build a deterministic check.
You MAY run the frozen tests and ad-hoc python; you may NOT modify ${implFile} or any test_*.py.
Set adjudicated = 'FAIL' if any confirmed; else 'UNCERTAIN' if any uncertain; else 'PASS'.
Return {adjudicated, confirmed:[], refuted:[], uncertain:[], evidence:"what you ran"}.`,
      { phase: 'Floor', label: `adjudicate#${iter}`, schema: SCHEMA_ADJ, model: 'sonnet' }
    )
    adjudicated = adj.adjudicated
    adjDetail = adj
  }

  // ---- Gate (the tested single source of truth) ----
  phase('Gate')
  const gateInput = JSON.stringify({ l0: 'pass', reviews: verdicts, floor: adjudicated, priorHolds: holds })
  const gate = await agent(
    `Run the rinne gate. Execute exactly:
  echo '${gateInput}' | node ${repoRoot}/gate/gate.mjs
Return the gate's JSON verbatim as {action, commitEligible, reason, consensus, floor}.`,
    { phase: 'Gate', label: `gate#${iter}`, schema: SCHEMA_GATE, model: 'haiku' }
  )

  const rec = {
    iter, l0: 'pass',
    consensus: gate.consensus, reviews: reviews.map((r) => ({ lens: r.lens, verdict: r.verdict })),
    floor: { rawVerdict: floorRaw.raw, models: floorRaw.models, adjudicated, adjDetail },
    action: gate.action, commitEligible: gate.commitEligible, reason: gate.reason,
  }
  ledger.push(rec)
  log(`iter ${iter}: L0 ok | consensus=${gate.consensus} | floor raw=${floorRaw.raw}->adj=${adjudicated} | => ${gate.action}`)

  if (gate.action === 'ACCEPT') { final = { status: 'ACCEPT', iter, gate, gen }; break }
  if (gate.action === 'ESCALATE_HUMAN') { final = { status: 'ESCALATE_HUMAN', iter, gate, ledgerTail: rec }; break }
  if (gate.action === 'HOLD') holds++
  feedback = [
    `consensus=${gate.consensus}`,
    ...reviews.filter((r) => r.verdict !== 'accept').map((r) => `[${r.lens}:${r.verdict}] ${r.notes}`),
    adjDetail && adjDetail.confirmed && adjDetail.confirmed.length ? `floor CONFIRMED real bugs: ${adjDetail.confirmed.join('; ')}` : '',
    adjDetail && adjDetail.uncertain && adjDetail.uncertain.length ? `floor uncertain: ${adjDetail.uncertain.join('; ')}` : '',
  ].filter(Boolean).join('\n')
}

if (!final) final = { status: 'MAX_ITER', iterations: maxIter }
return { goal, status: final.status, final, ledger }
