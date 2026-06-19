export const meta = {
  name: 'rinne-decompose',
  description: 'Multi-file goal: decompose -> PARALLEL generate per module -> integrate -> L0 -> consensus -> floor ensemble -> adjudicate -> gate.',
  phases: [
    { title: 'Decompose' }, { title: 'Generate' }, { title: 'Integrate' },
    { title: 'L0' }, { title: 'Consensus' }, { title: 'Floor' }, { title: 'Gate' },
  ],
}

let a = args || {}
if (typeof a === 'string') { try { a = JSON.parse(a) } catch (e) { a = {} } }
const { goal, targetDir, pkgDir, specPath, l0cmd, repoRoot, maxIter = 2,
  floorModels = 'claude:claude-opus-4-8', useWorktree = false } = a
if (!goal || !targetDir || !pkgDir || !specPath || !l0cmd || !repoRoot) {
  return { status: 'BAD_ARGS', need: ['goal', 'targetDir', 'pkgDir', 'specPath', 'l0cmd', 'repoRoot'], got: a }
}

const SUBTASKS = { type: 'object', required: ['subtasks'], properties: { subtasks: { type: 'array', items: { type: 'object', required: ['file', 'brief'], properties: { file: { type: 'string' }, brief: { type: 'string' }, funcs: { type: 'array', items: { type: 'string' } } } } } } }
const SCHEMA_GEN = { type: 'object', required: ['summary'], properties: { summary: { type: 'string' } }, additionalProperties: true }
const SCHEMA_L0 = { type: 'object', required: ['pass', 'log'], properties: { pass: { type: 'boolean' }, log: { type: 'string' } } }
const SCHEMA_REVIEW = { type: 'object', required: ['verdict', 'notes'], properties: { verdict: { type: 'string', enum: ['accept', 'revise', 'reject'] }, notes: { type: 'string' } } }
const SCHEMA_FLOOR = { type: 'object', required: ['raw'], properties: { raw: { type: 'string' }, issues: { type: 'array', items: { type: 'string' } }, reason: { type: 'string' }, models: { type: 'array', items: { type: 'object' } } } }
const SCHEMA_ADJ = { type: 'object', required: ['adjudicated'], properties: { adjudicated: { type: 'string', enum: ['PASS', 'FAIL', 'UNCERTAIN', 'UNAVAILABLE'] }, confirmed: { type: 'array', items: { type: 'string' } }, refuted: { type: 'array', items: { type: 'string' } }, uncertain: { type: 'array', items: { type: 'string' } }, evidence: { type: 'string' } } }
const SCHEMA_GATE = { type: 'object', required: ['action'], properties: { action: { type: 'string' }, commitEligible: { type: 'boolean' }, reason: { type: 'string' }, consensus: { type: 'string' }, floor: { type: 'string' } } }

const LENSES = [
  { key: 'correctness', brief: 'spec compliance, logic bugs, edge cases (empty/zero/negative/overflow/None/off-by-one)' },
  { key: 'architecture', brief: 'module split, naming, complexity, maintainability, clean __init__ re-export' },
  { key: 'adversary', brief: 'what input breaks this? security, tail risk, falsifiability' },
]

// ---- Decompose (once) ----
phase('Decompose')
const dec = await agent(
  `You are the rinne DECOMPOSER. Read the spec at ${specPath}. Split the IMPLEMENTATION into internal
leaf modules under ${targetDir}/${pkgDir}/ (do NOT include __init__.py — it is integrated separately).
Each subtask is one file implementing a coherent subset of the public functions, so they can be
generated in parallel without touching each other.
Return {subtasks:[{file:"<path RELATIVE to ${targetDir}, e.g. ${pkgDir}/central.py>", brief, funcs:[...]}]}
with at least 2 leaf modules.`,
  { phase: 'Decompose', label: 'decompose', schema: SUBTASKS, model: 'sonnet' }
)
const subtasks = (dec.subtasks || []).filter((s) => s.file && !/__init__/.test(s.file))
if (subtasks.length < 2) return { status: 'DECOMPOSE_FAILED', subtasks }
log(`decomposed into ${subtasks.length} modules: ${subtasks.map((s) => s.file).join(', ')}`)

const ledger = []
let feedback = ''
let holds = 0
let final = null

for (let iter = 1; iter <= maxIter; iter++) {
  // ---- Generate (PARALLEL, one agent per leaf; worktree-isolated when enabled & cwd is a git repo) ----
  phase('Generate')
  const genOpts = useWorktree ? { isolation: 'worktree' } : {}
  await parallel(subtasks.map((s) => () =>
    agent(
      `You are a rinne generation agent. Implement ONLY the file ${targetDir}/${s.file}.
GOAL: ${goal}
This module covers: ${s.brief}${s.funcs ? ` (functions: ${s.funcs.join(', ')})` : ''}
Read the spec ${specPath}. Do NOT modify test_*.py or sibling modules. No external libraries.
${feedback ? `PRIOR FEEDBACK — fix exactly these:\n${feedback}` : ''}
Write the file and return a one-line summary.`,
      { phase: 'Generate', label: `gen:${s.file}#${iter}`, schema: SCHEMA_GEN, model: 'sonnet', ...genOpts }
    )
  ))

  // ---- Integrate (__init__ re-export) ----
  phase('Integrate')
  await agent(
    `You are the rinne INTEGRATOR. Write ${targetDir}/${pkgDir}/__init__.py so it re-exports the public
functions required by spec ${specPath} from the leaf modules (${subtasks.map((s) => s.file).join(', ')}),
making 'from ${pkgDir} import ...' work. Only write __init__.py; do not modify leaves or tests.`,
    { phase: 'Integrate', label: `integrate#${iter}`, schema: SCHEMA_GEN, model: 'sonnet' }
  )

  // ---- L0 fortress ----
  phase('L0')
  const l0 = await agent(
    `Run the rinne L0 fortress. Execute exactly:  ( cd ${targetDir} && ${l0cmd} )
Report {pass: was exit code 0?, log: last ~30 lines}. Do NOT fix anything.`,
    { phase: 'L0', label: `L0#${iter}`, schema: SCHEMA_L0, model: 'haiku' }
  )
  if (!l0.pass) {
    feedback = `L0 (${l0cmd}) FAILED:\n${l0.log}`
    ledger.push({ iter, l0: 'fail', action: 'REVISE' })
    log(`iter ${iter}: L0 FAIL -> revise`)
    continue
  }

  // ---- Consensus (whole package) ----
  phase('Consensus')
  const reviews = (await parallel(LENSES.map((L) => () =>
    agent(
      `You are the rinne ${L.key} reviewer (kyogi-style). Lens: ${L.brief}.
Review the WHOLE ${targetDir}/${pkgDir} package (all leaf modules + __init__) against spec ${specPath}
and the frozen test in ${targetDir}. Return verdict in {accept, revise, reject} with specific notes.`,
      { phase: 'Consensus', label: `review:${L.key}#${iter}`, schema: SCHEMA_REVIEW, model: 'sonnet' }
    ).then((r) => ({ ...r, lens: L.key }))
  ))).filter(Boolean)
  const verdicts = reviews.map((r) => r.verdict)

  // ---- Floor ensemble (on concatenated package) + adjudication ----
  phase('Floor')
  const floorRaw = await agent(
    `Run the rinne floor ENSEMBLE on the package's LEAF modules (labelled, __init__ excluded so the floor
reads clean implementations rather than a non-runnable relative-import blob). Execute exactly:
  { for f in ${targetDir}/${pkgDir}/*.py; do [ "$(basename "$f")" = "__init__.py" ] && continue; echo "# --- $(basename "$f") ---"; cat "$f"; done; } > /tmp/rinne_concat_${iter}.py && RINNE_FLOOR_MODELS='${floorModels}' bash ${repoRoot}/floor/floor_ensemble.sh ${specPath} /tmp/rinne_concat_${iter}.py
It prints {verdict, models, issues, reason}. Return {raw:<verdict>, issues, reason, models}. Do not edit code.`,
    { phase: 'Floor', label: `floor#${iter}`, schema: SCHEMA_FLOOR, model: 'haiku' }
  )
  let adjudicated = (floorRaw.raw || 'UNAVAILABLE').toUpperCase()
  let adjDetail = null
  if (adjudicated === 'FAIL') {
    const adj = await agent(
      `You are the rinne floor ADJUDICATOR. A heterogeneous auditor flagged ${targetDir}/${pkgDir}:
${(floorRaw.issues || []).map((s, i) => `  ${i + 1}. ${s}`).join('\n')}
GROUND each verdict in EXECUTION (run python in ${targetDir}): refuted=executed-correct, confirmed=executed-wrong,
uncertain=no runnable check. You may run the frozen test + ad-hoc python; you may NOT modify impl or tests.
Set adjudicated='FAIL' if any confirmed; else 'UNCERTAIN' if any uncertain; else 'PASS'.
Return {adjudicated, confirmed, refuted, uncertain, evidence}.`,
      { phase: 'Floor', label: `adjudicate#${iter}`, schema: SCHEMA_ADJ, model: 'sonnet' }
    )
    adjudicated = adj.adjudicated
    adjDetail = adj
  }

  // ---- Gate ----
  phase('Gate')
  const gateInput = JSON.stringify({ l0: 'pass', reviews: verdicts, floor: adjudicated, priorHolds: holds })
  const gate = await agent(
    `Run the rinne gate. Execute exactly:
  echo '${gateInput}' | node ${repoRoot}/gate/gate.mjs
Return the gate JSON as {action, commitEligible, reason, consensus, floor}.`,
    { phase: 'Gate', label: `gate#${iter}`, schema: SCHEMA_GATE, model: 'haiku' }
  )

  const rec = {
    iter, l0: 'pass', modules: subtasks.map((s) => s.file),
    consensus: gate.consensus, reviews: reviews.map((r) => ({ lens: r.lens, verdict: r.verdict })),
    floor: { rawVerdict: floorRaw.raw, models: floorRaw.models, adjudicated, adjDetail },
    action: gate.action, reason: gate.reason,
  }
  ledger.push(rec)
  log(`iter ${iter}: L0 ok | consensus=${gate.consensus} | floor=${floorRaw.raw}->${adjudicated} | => ${gate.action}`)

  if (gate.action === 'ACCEPT') { final = { status: 'ACCEPT', iter, gate, modules: subtasks.map((s) => s.file) }; break }
  if (gate.action === 'ESCALATE_HUMAN') { final = { status: 'ESCALATE_HUMAN', iter, gate }; break }
  if (gate.action === 'HOLD') holds++
  feedback = [
    `consensus=${gate.consensus}`,
    ...reviews.filter((r) => r.verdict !== 'accept').map((r) => `[${r.lens}:${r.verdict}] ${r.notes}`),
    adjDetail && adjDetail.confirmed && adjDetail.confirmed.length ? `floor confirmed: ${adjDetail.confirmed.join('; ')}` : '',
  ].filter(Boolean).join('\n')
}

if (!final) final = { status: 'MAX_ITER', iterations: maxIter }
return { goal, status: final.status, final, subtasks: subtasks.map((s) => s.file), ledger }
