#!/usr/bin/env node
/**
 * Smoke checks for the built bundle — run AFTER `node scripts/build-dsh-goal-tree.mjs`:
 *   1. aggregateGoalTrees against a seeded legacy demo run (temp fixture,
 *      pre-sidecar shape) and the degenerate cases (missing root, manifest-only run)
 *   2. session-binding sidecar joins: claims/<node>.json + planner.json
 *      (focused worker view / Planner callback target), plus collectReportEntries
 *   2b. goal-root aggregation: type passthrough on nodes and counts excluding
 *      the type=goal root (goal-tree-goal-root)
 *   2e. decision-ledger collection (planner-auto-mode): archive-level ledger
 *      resolved per run through bridge.json `archive_rel` + legacy run-dir fallback;
 *      once-per-ledger across sibling runs sharing one archive
 *   2f. durable delivered-markers (incident 0923 fix): restart-safe exactly-once
 *      sidecar — serialized read-modify-write + atomic temp-rename (concurrent
 *      writers lose nothing, no torn files, no temp residue)
 *   2g. watcher delivery harness (F3): delivery goes through
 *      agent.send at the idle turn or running step boundary
 *      with exactly-once across scans, restarts, and the pending guard
 *      (exact-token marker match: 'ledger L2' never satisfies 'ledger L21')
 *   2i. plugin-perf L2/L3: liveness shortcut (direct claim-sidecar read,
 *      no aggregation) + wire projection (slim default payload, full detail
 *      for claim-carrying runs, ?run detail shape)
 *   2j. plugin-perf L2: per-run aggregation cache — TTL debounce floor,
 *      mtime-fingerprint invalidation, reference-stable reuse on hit
 *   2l. session.create lineage identity (requirement group collapse): a
 *      parent-bearing request creates the Session WITH `header.parentSession`
 *      (the field the host sidebar nests by), through the host's own
 *      composition sequence — identity branch, degraded branch, no-parent
 *      branch, the equivalence nail against `sessionController.create`, and the
 *      session-group-root echo: an ACCEPTED parent answers `parentSessionId`,
 *      a parent the host will drop (not in the workspace member set) or a
 *      degraded create answers `parentSessionDropped` with the reason
 *   2m. session.create preset model policy (preset-default-model): only the
 *      engine's `modelPolicy: "preset-config"` marker turns it on; a pinned
 *      route rides static agentOptions + agent.model.select in setup, the
 *      echo (`modelResolution`) names model/via/source, the deployment default
 *      is never saved, unconfigured/explicit-default keep the host path
 *      byte-identical, and unavailable/malformed fail BEFORE anything exists
 *      (no degrade to the default-carrying host create)
 *   2n. residue cleanup (stale-blank-lineage): `session.archive` republishes
 *      the host's Archive action (code passthrough on refusal), and the
 *      sweeper archives exactly the lineage Sessions that were never prompted
 *      (no turn/start) and never opened (no resume marker) once stale —
 *      prompted/adopted/young/archived/missing rows are left alone, verdicts
 *      settle once, refusals are final while plain failures retry, and a
 *      non-positive threshold disables the whole thing
 *   3. engine regression (real CLI, temp fixture): claim writes the claims
 *      sidecar (with DSH_SESSION_ID when the env is set, null when not) and
 *      start writes planner.json
 *   4. lib/client.js is a well-formed module-loader registration whose factory
 *      evaluates under stub requires and exports the plugin face
 */
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { aggregateGoalTrees, artifactLine, collectReportEntries } from '../lib/goaltrees.js'

// --- 1. aggregation -----------------------------------------------------------
{
  const repoRoot = process.cwd()
  // legacy demo run seeded as a temp fixture (pre-sidecar shape) — the repo's
  // .rdd/goal-trees/ keeps only real runs, nothing test-owned
  const demoRoot = join(tmpdir(), `rdgt-smoke-demo-${Date.now()}`)
  const demoState = join(demoRoot, 'dsh-demo', 'state')
  mkdirSync(demoState, { recursive: true })
  writeFileSync(join(demoRoot, 'dsh-demo', 'manifest.json'), JSON.stringify({
    run_id: 'dsh-demo', state: 'running', goal: 'demo goal tree for smoke',
    created_by: 'qa-fixture', created_at: '2026-09-20T06:53:02Z',
    budget: { node_width: 2, max_rounds: 5, max_nodes: 30 },
  }))
  writeFileSync(join(demoState, 'tree.json'), JSON.stringify({
    format_version: 1, updated_at: '2026-09-20T06:53:02Z', run_id: 'dsh-demo',
    nodes: [
      { id: 'n1', parent: null, title: 'root', task: 'root task', status: 'pending', depends_on: [] },
      { id: 'n2', parent: 'n1', title: 'leaf-claimed', task: 'claimed task', status: 'claimed', claimed_by: 'demo-ui', depends_on: [] },
      { id: 'n3', parent: 'n1', title: 'leaf-pending-a', task: 'pending task a', status: 'pending', depends_on: [] },
      { id: 'n4', parent: 'n1', title: 'leaf-pending-b', task: 'pending task b', status: 'pending', depends_on: [] },
    ],
  }))
  writeFileSync(join(demoState, 'round-log.jsonl'), `${JSON.stringify({ event: 'round-start', round: 1, at: '2026-09-20T06:53:02Z' })}\n`)

  const { runs } = await aggregateGoalTrees(demoRoot)
  const demo = runs.find(run => run.runId === 'dsh-demo')
  assert.ok(demo !== undefined, 'dsh-demo run aggregated')
  assert.equal(demo.state, 'running')
  assert.equal(demo.roundsUsed, 1)
  assert.equal(demo.openRound, 1)
  assert.equal(demo.maxRounds, 5)
  assert.equal(demo.maxNodes, 30)
  assert.deepEqual(demo.counts, { pending: 3, claimed: 1, reported: 0, done: 0, pruned: 0 })
  assert.equal(demo.nodes.length, 4)
  const claimed = demo.nodes.find(node => node.id === 'n2')
  assert.equal(claimed.status, 'claimed')
  assert.equal(claimed.claimedBy, 'demo-ui')
  assert.equal(claimed.depth, 1)
  assert.equal(demo.nodes.find(node => node.id === 'n1')?.depth, 0)
  // legacy run (created before the sidecars existed): joins degrade to null
  assert.equal(demo.plannerSessionId, null, 'legacy run: plannerSessionId null')
  assert.equal(claimed.claimSessionId, null, 'legacy claim: claimSessionId null')
  rmSync(demoRoot, { recursive: true, force: true })
  console.log('[smoke] aggregation against seeded legacy demo run OK')

  // the live repo root (real delivery runs, if any) must aggregate without throwing
  const live = await aggregateGoalTrees(join(repoRoot, '.rdd', 'goal-trees'))
  assert.ok(Array.isArray(live.runs), 'live repo root aggregates')
  console.log('[smoke] live repo root aggregates without throwing OK')

  const missing = await aggregateGoalTrees(join(repoRoot, '.rdd', 'definitely-not-here'))
  assert.deepEqual(missing, { runs: [] })
  console.log('[smoke] missing root -> empty OK')

  // outline order: tree.json graft order is NOT a DFS traversal — a chain
  // node grafted under an early head (n8 → n2) while later heads still hang
  // under the root (n3..n7) must not nest visually under its numeric
  // predecessor (the n8-under-n7 panel regression)
  const orderRoot = join(tmpdir(), `rdgt-smoke-order-${Date.now()}`)
  const orderState = join(orderRoot, 'order-run', 'state')
  mkdirSync(orderState, { recursive: true })
  writeFileSync(join(orderRoot, 'order-run', 'manifest.json'), JSON.stringify({
    run_id: 'order-run', state: 'running', goal: 'outline order fixture', budget: { node_width: 10, max_rounds: 5, max_nodes: 30 },
  }))
  writeFileSync(join(orderState, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'order-run', updated_at: '2026-10-16T00:00:00Z',
    nodes: [
      { id: 'n1', parent: null, title: 'root', task: 'root task', status: 'pending', depends_on: [] },
      { id: 'n2', parent: 'n1', title: 'head-a', task: 'head a', status: 'done', depends_on: [] },
      { id: 'n3', parent: 'n1', title: 'head-b', task: 'head b', status: 'pending', depends_on: [] },
      { id: 'n4', parent: 'n1', title: 'head-c', task: 'head c', status: 'pending', depends_on: [] },
      { id: 'n5', parent: 'n1', title: 'head-d', task: 'head d', status: 'pending', depends_on: [] },
      { id: 'n6', parent: 'n1', title: 'head-e', task: 'head e', status: 'pending', depends_on: [] },
      { id: 'n7', parent: 'n1', title: 'head-f', task: 'head f', status: 'pending', depends_on: [] },
      { id: 'n8', parent: 'n2', title: 'chain', task: 'chain of head a', status: 'done', depends_on: [] },
      { id: 'n9', parent: 'n8', title: 'chain-2', task: 'chain of n8', status: 'done', depends_on: [] },
      { id: 'n10', parent: 'n1', title: 'late-head', task: 'late head', status: 'pending', depends_on: [] },
    ],
  }))
  const { runs: orderedRuns } = await aggregateGoalTrees(orderRoot)
  const ordered = orderedRuns.find(run => run.runId === 'order-run')
  assert.ok(ordered !== undefined, 'order-run aggregated')
  assert.deepEqual(ordered.nodes.map(node => node.id), [
    'n1', 'n2', 'n8', 'n9', 'n3', 'n4', 'n5', 'n6', 'n7', 'n10',
  ], 'wire node list is DFS pre-order, not graft order')
  assert.ok(
    ordered.nodes.findIndex(node => node.id === 'n8') === ordered.nodes.findIndex(node => node.id === 'n2') + 1,
    'n8 renders directly under n2 (not under its numeric predecessor n7)',
  )
  // orphan parent (dangling ref) anchors at the top level instead of dropping
  const { orderOutlineNodes } = await import('../lib/goaltrees.js')
  const withOrphan = [
    { id: 'n1', parent: null },
    { id: 'n2', parent: 'n1' },
    { id: 'n3', parent: 'nX' },
  ]
  assert.deepEqual(orderOutlineNodes(withOrphan).map(node => node.id), ['n1', 'n2', 'n3'], 'orphan anchors top-level, nothing dropped')
  const withCycle = [
    { id: 'n1', parent: null },
    { id: 'n2', parent: 'n3' },
    { id: 'n3', parent: 'n2' },
  ]
  assert.deepEqual(orderOutlineNodes(withCycle).map(node => node.id), ['n1', 'n2', 'n3'], 'cycle leftovers stay visible in input order')
  rmSync(orderRoot, { recursive: true, force: true })
  console.log('[smoke] outline DFS order (graft order != DFS) OK')

  const tmpRoot = join(tmpdir(), `rdgt-smoke-${Date.now()}`)
  mkdirSync(join(tmpRoot, 'half-run'), { recursive: true })
  writeFileSync(join(tmpRoot, 'half-run', 'manifest.json'), JSON.stringify({
    run_id: 'half-run', state: 'running', goal: 'g', budget: { max_rounds: 3, max_nodes: 9, node_width: 2 },
  }))
  const half = await aggregateGoalTrees(tmpRoot)
  assert.equal(half.runs.length, 1)
  assert.equal(half.runs[0].nodes.length, 0)
  assert.equal(half.runs[0].roundsUsed, 0)
  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] manifest-only run degrades to empty tree OK')
}

// --- 2. sidecar joins + report collection -------------------------------------
{
  const tmpRoot = join(tmpdir(), `rdgt-smoke-sc-${Date.now()}`)
  const runDir = join(tmpRoot, 'bound-run')
  const stateDir = join(runDir, 'state')
  mkdirSync(join(stateDir, 'claims'), { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'bound-run', state: 'running', goal: 'bound goal', budget: { max_rounds: 4, max_nodes: 12 },
  }))
  writeFileSync(join(stateDir, 'planner.json'), JSON.stringify({
    format_version: 1, run_id: 'bound-run', dsh_session_id: 'session-planner-1', recorded_at: '2026-01-01T00:00:00Z',
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'bound-run', updated_at: '2026-01-01T00:10:00Z',
    nodes: [
      { id: 'n1', parent: null, title: 'root', task: 'root task', status: 'pending', depends_on: [] },
      { id: 'n2', parent: 'n1', title: 'leaf', task: 'leaf task', status: 'claimed', claimed_by: 'DEV', depends_on: [] },
      { id: 'n3', parent: 'n1', title: 'leaf2', task: 'leaf2 task', status: 'reported', claimed_by: 'QA', last_verdict: 'done', last_confidence: 0.9, depends_on: [] },
    ],
  }))
  writeFileSync(join(stateDir, 'claims', 'n2.json'), JSON.stringify({
    format_version: 1, run_id: 'bound-run', node_id: 'n2', worker: 'DEV', dsh_session_id: 'session-worker-2', claimed_at: '2026-01-01T00:05:00Z',
  }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), [
    JSON.stringify({ entry_id: 'L1', node_id: 'n3', worker: 'QA', reported_at: '2026-01-01T00:09:00Z', callback: {
      verdict: 'done', confidence: 0.9, summary: 'all good', full_report: 'report/n3.md',
      citations: [{ ref: 'rdd-engine/scripts/goal-tree.ps1', locator: 'schema' }, { ref: 'rdd-engine/scripts/goal-tree-leaf.ps1', locator: 'report' }, { ref: 'rdd-engine/scripts/delivery-bridge.ps1', locator: 'claim' }, { ref: 'rdd-engine/scripts/start-role.ps1', locator: 'marker' }],
      extras: { verification: 'lint + tests + build pass' },
    } }),
    JSON.stringify({ entry_id: 'L2', node_id: 'n2', worker: 'DEV', reported_at: '2026-01-01T00:06:00Z', callback: { verdict: 'inconclusive', confidence: 0.5, summary: 'legacy-shaped' } }),
    '',
  ].join('\n'))

  const { runs } = await aggregateGoalTrees(tmpRoot)
  const run = runs[0]
  assert.equal(run.plannerSessionId, 'session-planner-1', 'planner sidecar joined')
  const n2 = run.nodes.find(node => node.id === 'n2')
  assert.equal(n2.claimSessionId, 'session-worker-2', 'claim sidecar joined')
  assert.equal(n2.task, 'leaf task', 'task text surfaced')
  const n3 = run.nodes.find(node => node.id === 'n3')
  assert.equal(n3.verdict, 'done', 'verdict surfaced')
  assert.equal(n3.confidence, 0.9, 'confidence surfaced')
  assert.equal(n3.claimSessionId, null, 'unbound claim stays null')
  assert.equal(run.nodes.find(node => node.id === 'n1')?.claimSessionId, null, 'pending node unbound')

  const entries = await collectReportEntries(tmpRoot)
  assert.equal(entries.length, 2)
  const l1 = entries.find(e => e.entryId === 'L1')
  assert.deepEqual(l1, {
    runId: 'bound-run', entryId: 'L1', nodeId: 'n3', worker: 'QA',
    verdict: 'done', confidence: 0.9, summary: 'all good', reportedAt: '2026-01-01T00:09:00Z',
    citationCount: 4,
    citationRefs: ['rdd-engine/scripts/goal-tree.ps1', 'rdd-engine/scripts/goal-tree-leaf.ps1', 'rdd-engine/scripts/delivery-bridge.ps1'],
    fullReport: 'report/n3.md', verification: 'lint + tests + build pass',
  })
  // legacy-shaped entry (no artifacts): fields degrade to empty/null, never throw
  const l2 = entries.find(e => e.entryId === 'L2')
  assert.equal(l2.citationCount, 0)
  assert.deepEqual(l2.citationRefs, [])
  assert.equal(l2.fullReport, null)
  assert.equal(l2.verification, null)
  // artifact line (planner-callback-handoff): first-3 refs + doc + digest —
  // the full form runs past the 160-char compact cap, so the rendered line is
  // the capped form (159 chars + ellipsis)
  const fullForm = 'Artifacts: Changes: 4 (rdd-engine/scripts/goal-tree.ps1, rdd-engine/scripts/goal-tree-leaf.ps1, rdd-engine/scripts/delivery-bridge.ps1) / Doc: report/n3.md / Verified: lint + tests + build pass'
  assert.ok(fullForm.length > 160, 'fixture line must actually exercise the cap')
  assert.equal(artifactLine(l1), `${fullForm.slice(0, 159)}…`)
  assert.equal(artifactLine(l2), 'Artifacts: Changes: none / Doc: none / Verified: none')
  // compact discipline: a bloated line caps at 160 chars
  const bloated = artifactLine({ ...l1, fullReport: 'x'.repeat(400), verification: 'y'.repeat(400) })
  assert.equal(bloated.length, 160)
  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] sidecar joins + collectReportEntries + artifactLine OK')
}

// --- 2b. goal-root aggregation: type passthrough + counts exclusion -----------
{
  const tmpRoot = join(tmpdir(), `rdgt-smoke-goal-${Date.now()}`)
  const stateDir = join(tmpRoot, 'goal-root-run', 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(tmpRoot, 'goal-root-run', 'manifest.json'), JSON.stringify({
    run_id: 'goal-root-run', state: 'running', goal: 'original requirement text', budget: { max_rounds: 3, max_nodes: 12, node_width: 3 },
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'goal-root-run', updated_at: '2026-01-01T00:10:00Z',
    nodes: [
      { id: 'n1', parent: null, title: '原始需求标题', task: '原始需求描述', status: 'pending', type: 'goal', depends_on: [] },
      { id: 'n2', parent: 'n1', title: '需求A链头', task: 'a', status: 'pending', depends_on: [] },
      { id: 'n3', parent: 'n1', title: '需求B链头', task: 'b', status: 'claimed', claimed_by: 'DEV', depends_on: [] },
      { id: 'n4', parent: 'n1', title: '需求A-QA', task: 'a-qa', status: 'done', depends_on: [] },
    ],
  }))
  const { runs } = await aggregateGoalTrees(tmpRoot)
  const run = runs[0]
  const root = run.nodes.find(node => node.id === 'n1')
  assert.equal(root.type, 'goal', 'goal root type passthrough')
  assert.equal(root.depth, 0, 'goal root is the tree root')
  assert.equal(run.nodes.find(node => node.id === 'n2')?.type, null, 'non-goal node type stays null')
  // counts exclude the type=goal root: pending would be 2 if the root leaked in
  assert.deepEqual(run.counts, { pending: 1, claimed: 1, reported: 0, done: 1, pruned: 0 }, 'goal root excluded from counts')
  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] goal-root aggregation (type passthrough + counts exclusion) OK')
}

// --- 2f. wake-rotation: two-tier fields + withered lineage + report digest ----
{
  const tmpRoot = join(tmpdir(), `rdgt-smoke-rot-${Date.now()}`)
  const runDir = join(tmpRoot, 'deliver-rot-run')
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'deliver-rot-run', state: 'running', goal: 'rotation goal',
    budget: { max_rounds: 4, max_nodes: 12, wake_max: 3, wake_total_max: 6 },
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'deliver-rot-run', updated_at: '2026-10-24T00:10:00Z',
    nodes: [
      { id: 'n1', parent: null, title: 'root', task: 'root task', status: 'pending', depends_on: [] },
      // rotated slot: s2 serving, 3 wakes burned across 2 segments
      { id: 'n2', parent: 'n1', title: 'cto slot', task: 'cto task', status: 'done', claimed_by: 'CTO', wake_count: 0, wake_max: 3, segment: 2, wake_total: 3, ledger_refs: ['L1', 'L3'], depends_on: [] },
      // legacy slot: no segment fields -> 1 / null
      { id: 'n3', parent: 'n1', title: 'legacy slot', task: 'legacy', status: 'pending', wake_count: 2, depends_on: [] },
    ],
  }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), [
    JSON.stringify({ entry_id: 'L1', node_id: 'n2', worker: 'CTO', reported_at: '2026-10-24T00:01:00Z', callback: {
      verdict: 'done', confidence: 0.8, summary: 'first segment delivery', full_report: 'report/dev-design.md',
      citations: [{ ref: 'rdd-engine/scripts/goal-tree.ps1', locator: 'schema' }],
      extras: { verification: 'smoke ok', rework_round3_report: 'report/rework-3.md', rework_round1_report: 'report/rework-1.md' },
    } }),
    JSON.stringify({ entry_id: 'L2', type: 'rotate', node_id: 'n2', at: '2026-10-24T00:02:00Z', from_segment: 1, to_segment: 2, wake_total: 3, reason: 'wake-rotation: segment s1 burned its quota [3/3]' }),
    JSON.stringify({ entry_id: 'L3', node_id: 'n2', worker: 'CTO', reported_at: '2026-10-24T00:03:00Z', callback: {
      verdict: 'done', confidence: 0.9, summary: 'second segment delivery — the tail ref wins', full_report: 'report/dev-final.md',
      citations: [], extras: { verification: 'lint pass', rework_round3_report: 'report/rework-3.md', rework_round1_report: 'report/rework-1.md' },
    } }),
    '',
  ].join('\n'))

  const { runs } = await aggregateGoalTrees(tmpRoot)
  const run = runs[0]
  const n2 = run.nodes.find(node => node.id === 'n2')
  // two-tier fields passthrough
  assert.equal(n2.segment, 2, 'segment passthrough')
  assert.equal(n2.wakeTotal, 3, 'wake_total passthrough')
  assert.equal(n2.wakeCount, 0, 'post-rotation segment counter is zero')
  // withered lineage: s1 dead (with rotate note) + s2 serving
  assert.deepEqual(n2.lineage, [
    { segment: 1, active: false, note: 'wake-rotation: segment s1 burned its quota [3/3]' },
    { segment: 2, active: true, note: null },
  ], 'lineage rows: withered s1 with rotate reason + active s2')
  // legacy node: no lineage, segment reads 1
  const n3 = run.nodes.find(node => node.id === 'n3')
  assert.equal(n3.segment, 1, 'legacy node segment defaults to 1')
  assert.equal(n3.wakeTotal, null, 'legacy node wake_total stays null (engine interprets)')
  assert.deepEqual(n3.lineage, [], 'legacy node carries no lineage rows')
  // report digest joins on the TAIL ref (L3), not the first
  assert.ok(n2.report !== null, 'report digest attached')
  assert.equal(n2.report.entryId, 'L3', 'digest joins ledger_refs[-1]')
  assert.equal(n2.report.summary, 'second segment delivery — the tail ref wins')
  assert.equal(n2.report.verdict, 'done')
  assert.equal(n2.report.confidence, 0.9)
  assert.equal(n2.report.verification, 'lint pass')
  assert.equal(n2.report.fullReport?.rel, 'report/dev-final.md', 'full report chip resolved')
  // rework chips surface sorted by round
  assert.equal(n2.report.reworkReports.length, 2, 'rework reports extracted')
  assert.deepEqual(n2.report.reworkReports.map(d => d.rel), ['report/rework-1.md', 'report/rework-3.md'], 'rework chips round-sorted')
  // nodes without a report ref keep the digest null
  assert.equal(run.nodes.find(node => node.id === 'n1')?.report ?? null, null, 'unreported node: null digest')
  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] wake-rotation two-tier fields + lineage + report digest OK')
}

// --- 2h. structured doc rows (node-doc-links) + UX mockups (ux-mockup-links) --
// The bridge task template (delivery-bridge New-NodeTaskText) decomposes into
// goal/stage/duty + archive-relative doc pointers; the aggregate resolves
// them against .rdd/changes/archive/<归档名>/ with a host-side exists stat.
// Every other shape (free text, legacy English signature, null) parses to
// null — the plain single-line rendering stays the fallback. The aggregate
// additionally enumerates the archive's design/mockups/ directory (UX Phase
// 2.5 convention: final.html / gallery page / direction artifacts) into
// docs.mockups — html/png only, deterministic order, capped; an archive
// without the directory degrades to [] (no chips, no row).
{
  const { parseNodeTask } = await import('../lib/goaltrees.js')
  const bridgeTask = '目标：完成「planner 纯自动模式——worker 侧检查点自动决策」的 DEV 阶段（编码实现）。需求文档：requirements/planner-auto-mode.md；设计文档：design/planner-auto-mode-cto.md、design/planner-auto-mode-qa.md；归档：2026-09-22-planner-auto-mode。开工动作（辅助）：delivery-bridge.cmd -Command claim -RunId deliver-2026-09-22-planner-auto-mode -NodeId <本节点id> -Role DEV。'
  const parsed = parseNodeTask(bridgeTask)
  assert.equal(parsed.goal, '完成「planner 纯自动模式——worker 侧检查点自动决策」的 DEV 阶段（编码实现）。')
  assert.equal(parsed.stage, 'DEV')
  assert.equal(parsed.duty, '（编码实现）')
  assert.equal(parsed.reqRel, 'requirements/planner-auto-mode.md')
  assert.deepEqual(parsed.designRels, ['design/planner-auto-mode-cto.md', 'design/planner-auto-mode-qa.md'])
  assert.equal(parsed.archiveName, '2026-09-22-planner-auto-mode')
  // non-matching shapes degrade to null (zero-injection contract)
  assert.equal(parseNodeTask(null), null)
  assert.equal(parseNodeTask(''), null)
  assert.equal(parseNodeTask('leaf task'), null)
  assert.equal(parseNodeTask('Execute TaskId 1 now'), null)

  // aggregation: abs resolution under the archive root + exists stat
  const tmp = join(tmpdir(), `rdgt-smoke-docs-${Date.now()}`)
  const runId = 'deliver-2026-09-22-demo'
  const runDir = join(tmp, '.rdd', 'goal-trees', runId)
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  const arch = join(tmp, '.rdd', 'changes', 'archive', '2026-09-22-demo')
  mkdirSync(join(arch, 'requirements'), { recursive: true })
  mkdirSync(join(arch, 'design'), { recursive: true })
  writeFileSync(join(arch, 'requirements', 'auto-mode.md'), '# requirement')
  writeFileSync(join(arch, 'design', 'auto-mode-cto.md'), '# design') // the QA design stays absent (pending)
  // UX Phase 2.5 mockup convention: finalized mockup + gallery page + one
  // direction artifact + image reference; manifest.json is the gallery's data
  // source and must NOT surface as a chip.
  mkdirSync(join(arch, 'design', 'mockups', 'images'), { recursive: true })
  writeFileSync(join(arch, 'design', 'mockups', 'final.html'), '<html>final</html>')
  writeFileSync(join(arch, 'design', 'mockups', 'index.html'), '<html>gallery</html>')
  writeFileSync(join(arch, 'design', 'mockups', 'direction-a-info-density.png'), 'png')
  writeFileSync(join(arch, 'design', 'mockups', 'images', 'reference.png'), 'png')
  writeFileSync(join(arch, 'design', 'mockups', 'manifest.json'), '{}')
  // sibling task archive WITHOUT a mockups directory: degrades to []
  const bareArch = join(tmp, '.rdd', 'changes', 'archive', '2026-09-22-bare')
  mkdirSync(join(bareArch, 'design'), { recursive: true })
  const bareRunDir = join(tmp, '.rdd', 'goal-trees', 'deliver-2026-09-22-bare')
  mkdirSync(join(bareRunDir, 'state'), { recursive: true })
  writeFileSync(join(bareRunDir, 'manifest.json'), JSON.stringify({
    run_id: 'deliver-2026-09-22-bare', state: 'running', goal: 'bare goal', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeFileSync(join(bareRunDir, 'state', 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'deliver-2026-09-22-bare', updated_at: '2026-09-22T00:00:00Z',
    nodes: [
      {
        id: 'b1', parent: null, title: '裸归档任务', status: 'claimed', claimed_by: 'DEV', depends_on: [],
        task: '目标：完成「裸归档任务」的 DEV 阶段（编码实现）。需求文档：requirements/bare.md；归档：2026-09-22-bare。开工动作（辅助）：delivery-bridge.cmd -Command claim -RunId deliver-2026-09-22-bare -NodeId <本节点id> -Role DEV。',
      },
    ],
  }))
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: runId, state: 'running', goal: 'structured docs goal', budget: { max_rounds: 4, max_nodes: 12 },
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: runId, updated_at: '2026-09-22T00:00:00Z',
    nodes: [
      { id: 'n1', parent: null, title: '原始需求', task: '原始需求描述全文', status: 'pending', type: 'goal', depends_on: [] },
      {
        id: 'n2', parent: 'n1', title: 'planner 纯自动模式——worker 侧检查点自动决策', status: 'claimed', claimed_by: 'DEV', depends_on: [],
        task: '目标：完成「planner 纯自动模式——worker 侧检查点自动决策」的 DEV 阶段（编码实现）。需求文档：requirements/auto-mode.md；设计文档：design/auto-mode-cto.md、design/auto-mode-qa.md；归档：2026-09-22-demo。开工动作（辅助）：delivery-bridge.cmd -Command claim -RunId deliver-2026-09-22-demo -NodeId <本节点id> -Role DEV。',
      },
      { id: 'n3', parent: 'n1', title: 'legacy leaf', task: 'legacy free-text task', status: 'pending', depends_on: [] },
    ],
  }))
  const { runs } = await aggregateGoalTrees(join(tmp, '.rdd', 'goal-trees'), tmp)
  const run = runs.find(r => r.runId === runId)
  assert.equal(run.nodes.find(n => n.id === 'n1')?.docs, null, 'goal-root free text never parses')
  const n2 = run.nodes.find(n => n.id === 'n2')
  assert.ok(n2.docs !== null, 'bridge node parses')
  assert.equal(n2.docs.goal, '完成「planner 纯自动模式——worker 侧检查点自动决策」的 DEV 阶段（编码实现）。')
  assert.deepEqual(n2.docs.requirement, {
    rel: 'requirements/auto-mode.md', abs: join(arch, 'requirements', 'auto-mode.md'), exists: true,
  })
  assert.equal(n2.docs.designs.length, 2)
  assert.deepEqual(n2.docs.designs[0], { rel: 'design/auto-mode-cto.md', abs: join(arch, 'design', 'auto-mode-cto.md'), exists: true })
  assert.equal(n2.docs.designs[1].exists, false, 'not-yet-produced design doc reports exists=false')
  // ux-mockup-links: deterministic order (final → gallery → name-sorted),
  // html/png only (manifest.json excluded), enumerated chips exist by
  // construction, archive-relative rel spelling
  assert.deepEqual(n2.docs.mockups.map(m => m.rel), [
    'design/mockups/final.html',
    'design/mockups/index.html',
    'design/mockups/direction-a-info-density.png',
    'design/mockups/images/reference.png',
  ])
  assert.deepEqual(n2.docs.mockups[0], {
    rel: 'design/mockups/final.html', abs: join(arch, 'design', 'mockups', 'final.html'), exists: true,
  })
  assert.equal(run.nodes.find(n => n.id === 'n3')?.docs, null, 'legacy task: docs null (plain fallback)')
  // archive without design/mockups/: mockups degrade to [] (no row rendered)
  const bare = runs.find(r => r.runId === 'deliver-2026-09-22-bare')
  assert.ok(bare !== undefined, 'bare run aggregated')
  const b1 = bare.nodes.find(n => n.id === 'b1')
  assert.ok(b1.docs !== null, 'bare bridge node parses')
  assert.deepEqual(b1.docs.mockups, [], 'no mockups directory -> empty chips (zero degradation)')

  rmSync(tmp, { recursive: true, force: true })
  console.log('[smoke] structured doc rows (parse + archive join + exists) + UX mockups OK')
}

// --- 2c. view gating table (tree-display-scoping) ----------------------------
{
  const { pickGoalTreeView } = await import('../lib/client/view-picker.js')
  const run = over => ({ runId: 'r1', nodes: [], plannerSessionId: null, ...over })
  const node = over => ({ claimSessionId: null, ...over })

  // ① worker: a node's claim sidecar matches this session in ANY run — worker
  //    identity wins even when the same session also created a run (current
  //    precedence), and even from a non-first run.
  const fresh = pickGoalTreeView([
    run({ nodes: [node({ claimSessionId: 's-me', status: 'done' })] }),
    run({ nodes: [node({ claimSessionId: 's-me', status: 'claimed' })] }),
  ], 's-me')
  assert.equal(fresh.node.status, 'claimed')
  const w = pickGoalTreeView([
    run({ plannerSessionId: 's-me' }),
    run({ runId: 'r2', nodes: [node({ claimSessionId: 's-me' })] }),
  ], 's-me')
  assert.equal(w.view, 'worker')
  assert.equal(w.run.runId, 'r2')
  assert.equal(w.node.claimSessionId, 's-me')

  // ② planner: full-table scan — the creator of a NON-first run gets their own
  //    tree (the runs[0]-only misattribution fix); first hit in current order.
  const p = pickGoalTreeView([
    run({ runId: 'other', plannerSessionId: 's-someone-else' }),
    run({ runId: 'mine', plannerSessionId: 's-me' }),
  ], 's-me')
  assert.equal(p.view, 'planner')
  assert.equal(p.run.runId, 'mine')

  // ③ plain degradation: the LEAD run carries no planner sidecar (legacy run /
  //    started outside dsh) — bystanders keep the plain full-tree strip.
  const d = pickGoalTreeView([
    run({ runId: 'legacy', plannerSessionId: null }),
    run({ runId: 'r2', plannerSessionId: 's-x' }),
  ], 's-bystander')
  assert.equal(d.view, 'plain')
  assert.equal(d.run.runId, 'legacy')

  // ④ convergence: a sidecar-carrying lead run renders NOTHING for an
  //    unrelated session — no fallback to a later legacy run.
  const n = pickGoalTreeView([
    run({ runId: 'new', plannerSessionId: 's-planner' }),
    run({ runId: 'legacy', plannerSessionId: null }),
  ], 's-bystander')
  assert.equal(n, null)

  // single-run parity with the pre-convergence behavior + degenerate inputs
  assert.equal(pickGoalTreeView([run({ plannerSessionId: 's-me' })], 's-me').view, 'planner')
  assert.equal(pickGoalTreeView([run({ plannerSessionId: null })], 's-me').view, 'plain')
  assert.equal(pickGoalTreeView([run({ plannerSessionId: 's-p' })], undefined), null)
  assert.equal(pickGoalTreeView([], 's-me'), null)
  console.log('[smoke] view gating table (worker/planner/plain/null) OK')
}

// --- 2c2. role-label fallback resolver (duty → role → null) -------------------
// A manually grafted work node may carry `role` without `duty`; the strip's
// role chip and the detail identity band now resolve duty first and fall back
// to role (role-label fallback). The resolver returns the SOURCE spelling (the
// strip upper-cases it, the identity band lower-cases the fallback) and treats
// blank strings as absent, so an old host that omits the field never renders
// `undefined` / a blank chip.
{
  const { roleLabelOf } = await import('../lib/client/role-label.js')
  assert.equal(roleLabelOf('cto', 'UX'), 'cto', 'duty wins when both are present (zero display change)')
  assert.equal(roleLabelOf(null, 'UX'), 'UX', 'role is the fallback when duty is absent')
  assert.equal(roleLabelOf('', 'UX'), 'UX', 'an empty duty string falls back to role')
  assert.equal(roleLabelOf('   ', 'UX'), 'UX', 'a blank duty falls back to role')
  assert.equal(roleLabelOf(undefined, 'UX'), 'UX', 'an old host without duty still shows the role')
  assert.equal(roleLabelOf('cto', undefined), 'cto', 'a role-less node keeps its duty')
  assert.equal(roleLabelOf(null, null), null, 'both absent stays null (the caller keeps its ? degradation)')
  assert.equal(roleLabelOf('', '   '), null, 'blank/blank is absent, never a whitespace label')
  console.log('[smoke] role-label fallback resolver (duty → role → null) OK')
}

// --- 2d. planner lease resolution (planner-uniqueness-callback) ---------------
// The watcher's callback-target rule: a FRESH dsh-shaped lease holder wins,
// anything else falls back to planner.json. These assertions also pin the
// freshness constant against the engine side (delivery-bridge.ps1's
// $LeaseStaleMinutes default = 30) — drift between the two breaks the
// takeover/resume semantics both sides assume.
{
  const { readPlannerLease, PLANNER_LEASE_FRESH_MS } = await import('../lib/goaltrees.js')
  assert.equal(PLANNER_LEASE_FRESH_MS, 30 * 60 * 1000, 'freshness window mirrors delivery-bridge $LeaseStaleMinutes default (30min)')

  const tmpRoot = join(tmpdir(), `rdgt-smoke-lease-${Date.now()}`)
  const mk = (name, lease) => {
    const dir = join(tmpRoot, name)
    mkdirSync(dir, { recursive: true })
    writeFileSync(join(dir, 'planner-lease.json'), typeof lease === 'string' ? lease : JSON.stringify(lease))
    return dir
  }
  const iso = msAgo => new Date(Date.now() - msAgo).toISOString()

  // fresh dsh holder → its sid wins (takeover/resume re-pointing, resume repair)
  const fresh = mk('fresh', { acquired_at: iso(5 * 60 * 1000), holder: 'dsh-session-takeover', taken_over_from: 'dsh-session-origin' })
  assert.equal(await readPlannerLease(fresh), 'session-takeover')

  // just inside the boundary still counts as fresh
  const boundary = mk('boundary', { acquired_at: iso(PLANNER_LEASE_FRESH_MS - 1000), holder: 'dsh-session-b' })
  assert.equal(await readPlannerLease(boundary), 'session-b')

  // stale lease → null: falls back to planner.json (idle-origin case)
  const stale = mk('stale', { acquired_at: iso(31 * 60 * 1000), holder: 'dsh-session-old' })
  assert.equal(await readPlannerLease(stale), null)

  // non-dsh holder (CLI pid shape) → null: planner.json fallback preserves the CLI status quo
  const cli = mk('cli', { acquired_at: iso(60 * 1000), holder: 'planner-pid-1234' })
  assert.equal(await readPlannerLease(cli), null)

  // missing / corrupt / malformed leases never throw (delivery must not break)
  const none = join(tmpRoot, 'no-lease')
  mkdirSync(none, { recursive: true })
  assert.equal(await readPlannerLease(none), null)
  assert.equal(await readPlannerLease(mk('corrupt', '{not json')), null)
  assert.equal(await readPlannerLease(mk('malformed', { holder: 'dsh-session-x' })), null)
  assert.equal(await readPlannerLease(mk('badtime', { acquired_at: 'not-a-date', holder: 'dsh-session-y' })), null)

  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] planner lease resolution (fresh-lease-first, fallback) OK')
}

// --- 2e. decision collection (planner-auto-mode) -------------------------------
// Open-escalation join over the unified decision ledger: escalation entries minus
// those referenced by a resolution/overturn ref_entry; corrupt lines skip; a run
// without the ledger (the default, non-auto-mode shape) yields nothing. Since
// planner-midrun-derive the ledger lives at the ARCHIVE ROOT
// (.rdd/changes/archive/<归档名>/decisions.jsonl), resolved per run through its
// bridge.json `archive_rel` — the pre-migration run-dir location stays readable
// as a legacy fallback. (QA defect R1: the watcher kept reading the run dir while
// the engine wrote the archive, silently breaking auto-mode escalation delivery.)
{
  const { collectDecisionEntries } = await import('../lib/goaltrees.js')
  const repoRoot = join(tmpdir(), `rdgt-smoke-dec-${Date.now()}`)
  const rootDir = join(repoRoot, '.rdd', 'goal-trees')
  const runDir = join(rootDir, 'auto-run')
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'auto-run', state: 'running', goal: 'auto mode goal', budget: { max_rounds: 4, max_nodes: 12 },
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'auto-run', updated_at: '2026-01-01T00:10:00Z',
    nodes: [{ id: 'n1', parent: null, title: 'root', task: 't', status: 'pending', depends_on: [] }],
  }))
  // the engine's ledger sits at the ARCHIVE root; bridge.json is the run's own
  // pointer to it (the single source the watcher must follow)
  const archiveDir = join(repoRoot, '.rdd', 'changes', 'archive', 'auto-arch')
  mkdirSync(archiveDir, { recursive: true })
  writeFileSync(join(runDir, 'bridge.json'), JSON.stringify({
    run_id: 'auto-run', archive: archiveDir, archive_rel: '.rdd/changes/archive/auto-arch',
  }))
  const ledger = join(archiveDir, 'decisions.jsonl')
  writeFileSync(ledger, [
    JSON.stringify({ entry_id: 'D1', node_id: 'n1', task_id: 1, stage: 'CTO', kind: 'auto', checkpoint: '命名', decision: 'x', decider: 'auto/R7@CTO' }),
    JSON.stringify({ entry_id: 'D2', node_id: 'n1', task_id: 1, stage: 'CTO', kind: 'escalation', checkpoint: '技术选型', decision: 'A 还是 B？', risk: 'high', rule_id: 'R4', decider: null }),
    JSON.stringify({ entry_id: 'D3', node_id: 'n1', task_id: 1, stage: 'CTO', kind: 'escalation', checkpoint: 'git 操作', decision: '允许 push 吗？', risk: 'high', rule_id: 'R1' }),
    JSON.stringify({ entry_id: 'D4', node_id: 'n1', task_id: 1, stage: 'CTO', kind: 'resolution', checkpoint: '技术选型', decision: '选 A', decider: 'user@in-session', ref_entry: 'D2' }),
    'not json at all',
    JSON.stringify({ entry_id: 'D5', node_id: 'n1', task_id: 1, stage: 'DEV', kind: 'overturn', checkpoint: '命名', decision: '重想', decider: 'user@in-session', ref_entry: 'D1' }),
    '',
  ].join('\n'))
  // sibling run WITHOUT a decisions ledger (legacy / default posture) must stay silent
  const plainDir = join(rootDir, 'plain-run')
  mkdirSync(join(plainDir, 'state'), { recursive: true })
  writeFileSync(join(plainDir, 'manifest.json'), JSON.stringify({
    run_id: 'plain-run', state: 'running', goal: 'g', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  // sibling LEGACY run (pre-migration shape): no bridge.json, the ledger still
  // sits in the run dir — the fallback keeps its escalations deliverable
  const legacyDir = join(rootDir, 'legacy-run')
  mkdirSync(join(legacyDir, 'state'), { recursive: true })
  writeFileSync(join(legacyDir, 'manifest.json'), JSON.stringify({
    run_id: 'legacy-run', state: 'running', goal: 'legacy auto goal', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeFileSync(join(legacyDir, 'decisions.jsonl'), [
    JSON.stringify({ entry_id: 'D7', node_id: 'n1', task_id: 1, stage: 'DEV', kind: 'escalation', checkpoint: '成本', decision: '允许外呼吗？', risk: 'high', rule_id: 'R2' }),
  ].join('\n'))

  const open = await collectDecisionEntries(rootDir)
  // D2 is closed by D4 (resolution), D1 is referenced by D5 (overturn); the
  // archive-level D3 and the legacy run-dir D7 stay open
  assert.equal(open.length, 2, 'only the unreferenced escalations are open')
  // the bridge run carries NO run-dir ledger: a run-dir-only read (the pre-fix
  // shape) finds nothing here, so the archive-level hit below IS the R1 anchor
  assert.ok(!existsSync(join(runDir, 'decisions.jsonl')), 'bridge-run fixture pins the archive-level-only shape')
  const d3 = open.find(entry => entry.runId === 'auto-run')
  assert.ok(d3 !== undefined, 'archive-level ledger reached through bridge.json archive_rel')
  assert.equal(d3.entryId, 'D3')
  assert.equal(d3.nodeId, 'n1')
  assert.equal(d3.stage, 'CTO')
  assert.equal(d3.checkpoint, 'git 操作')
  assert.equal(d3.question, '允许 push 吗？')
  assert.equal(d3.risk, 'high')
  assert.equal(d3.ruleId, 'R1')
  assert.equal(d3.decider, undefined, 'decider is not part of the wire shape')
  const legacyEsc = open.find(entry => entry.runId === 'legacy-run')
  assert.ok(legacyEsc !== undefined, 'legacy run-dir ledger still readable (pre-migration fallback)')
  assert.equal(legacyEsc.entryId, 'D7')
  assert.equal(legacyEsc.checkpoint, '成本')

  // resolution closing the remaining escalation empties the open set (join-derived)
  appendFileSync(ledger, `${JSON.stringify({ entry_id: 'D6', kind: 'resolution', ref_entry: 'D3', decision: 'no' })}\n`)
  const closed = await collectDecisionEntries(rootDir)
  assert.equal(closed.length, 1, 'archive-side resolution closes the escalation')
  assert.equal(closed[0].runId, 'legacy-run', 'the untouched legacy escalation stays open')

  // corrupt-line prefix never throws (degrades to the parseable set)
  writeFileSync(ledger, [
    '{broken',
    JSON.stringify({ entry_id: 'D9', node_id: 'n1', kind: 'escalation', checkpoint: 'c', decision: 'q' }),
  ].join('\n'))
  const degraded = await collectDecisionEntries(rootDir)
  assert.equal(degraded.length, 2)
  assert.deepEqual(degraded.map(entry => entry.entryId).sort(), ['D7', 'D9'])

  rmSync(repoRoot, { recursive: true, force: true })
  console.log('[smoke] collectDecisionEntries (open-escalation join) OK')
}

// --- 2e-bis. shared-archive escalations deliver once (duplicate-callback fix) ----
// The decision ledger is ARCHIVE-level precisely because several runs
// (replan / midrun-derive) can share one archive. Two runs resolving the
// same decisions.jsonl used to each collect the same open escalation under
// different dedupe keys (repo::runA::decision D5 / repo::runB::decision D5)
// and the planner got one notice per RUN. Keyed by the ledger FILE, the
// first run carries the entry and siblings stay silent.
{
  const { collectDecisionEntries } = await import('../lib/goaltrees.js')
  const repoRoot = join(tmpdir(), `rdgt-smoke-shared-arch-${Date.now()}`)
  const rootDir = join(repoRoot, '.rdd', 'goal-trees')
  const archiveDir = join(repoRoot, '.rdd', 'changes', 'archive', 'shared-arch')
  mkdirSync(archiveDir, { recursive: true })
  writeFileSync(join(archiveDir, 'decisions.jsonl'), [
    JSON.stringify({ entry_id: 'D5', node_id: 'n1', task_id: 1, stage: 'CTO', kind: 'escalation', checkpoint: '技术选型', decision: 'A 还是 B？', risk: 'high', rule_id: 'R4', decider: null }),
  ].join('\n'))
  // two bridge runs pointing at the SAME archive
  for (const runId of ['share-run-a', 'share-run-b']) {
    const runDir = join(rootDir, runId, 'state')
    mkdirSync(runDir, { recursive: true })
    writeFileSync(join(rootDir, runId, 'manifest.json'), JSON.stringify({
      run_id: runId, state: 'running', goal: 'shared archive goal', budget: { max_rounds: 2, max_nodes: 6 },
    }))
    writeFileSync(join(rootDir, runId, 'bridge.json'), JSON.stringify({
      run_id: runId, archive: archiveDir, archive_rel: '.rdd/changes/archive/shared-arch',
    }))
  }

  const open = await collectDecisionEntries(rootDir)
  assert.equal(open.length, 1, 'one shared-archive escalation collected exactly once across sibling runs')
  assert.ok(['share-run-a', 'share-run-b'].includes(open[0].runId), 'the first run surfacing the ledger carries the entry')
  assert.equal(open[0].entryId, 'D5')

  const decisionPath = join(archiveDir, 'decisions.jsonl')
  const position = { requirement_id:'skill-versioning', topic:'rejection-state', kind:'requirement_proposal', run_id:'share-run-b' }
  const rows = [
    { ...position, entry_id:'D6', role:'CTO', decision:'关闭' },
    { ...position, entry_id:'D7', role:'UX', decision:'开放' },
  ]
  const persist = () => writeFileSync(decisionPath,rows.map(r => JSON.stringify(r)).join('\n'))
  persist()
  assert.equal((await collectDecisionEntries(rootDir)).length,0, 'legacy proposals must not wake the Planner')

  rmSync(repoRoot, { recursive: true, force: true })
  console.log('[smoke] collectDecisionEntries (shared-archive once-per-ledger) OK')
}

// --- 2f. durable delivered-markers (incident 0923 fix) -------------------------
// The exactly-once sidecar: missing/corrupt file reads empty (never throws),
// record is idempotent, and a fresh read after "restart" (new call = new
// in-memory life) recovers the recorded markers — the replay-storm fix.
{
  const { readDeliveredMarkers, recordDeliveredMarker } = await import('../lib/goaltrees.js')
  const tmpRoot = join(tmpdir(), `rdgt-smoke-markers-${Date.now()}`)
  const runDir = join(tmpRoot, 'mk-run')
  mkdirSync(runDir, { recursive: true })

  const empty = await readDeliveredMarkers(runDir)
  assert.equal(empty.size, 0, 'missing sidecar reads as empty')

  await recordDeliveredMarker(runDir, 'ledger L1')
  await recordDeliveredMarker(runDir, 'decision D3')
  await recordDeliveredMarker(runDir, 'ledger L1') // idempotent
  const one = await readDeliveredMarkers(runDir)
  assert.equal(one.size, 2, 'two distinct markers persisted')
  assert.ok(one.has('ledger L1') && one.has('decision D3'), 'markers round-trip')

  // "crash + restart": a fresh read (new process would re-read the same file)
  const two = await readDeliveredMarkers(runDir)
  assert.ok(two.has('ledger L1'), 'marker survives a reader restart')

  // corrupt sidecar degrades to empty, and record rewrites it whole
  writeFileSync(join(runDir, '.callback-delivered.json'), '{broken json')
  const degraded = await readDeliveredMarkers(runDir)
  assert.equal(degraded.size, 0, 'corrupt sidecar reads as empty')
  await recordDeliveredMarker(runDir, 'ledger L2')
  const repaired = await readDeliveredMarkers(runDir)
  assert.equal(repaired.size, 1, 'record repairs a corrupt sidecar')
  assert.ok(repaired.has('ledger L2'))

  // concurrent writers (overlapping scans / a second host on the same repo)
  // must not lose markers: the read-modify-write is serialized per run dir
  // and the commit is write-temp-then-rename. The pre-fix shape — bare
  // read → add → writeFile — deterministically kept only the LAST writer's
  // marker (all reads resolved against the same empty file), and a restart
  // then replayed every lost entry as a duplicate callback.
  const raceRoot = join(tmpdir(), `rdgt-smoke-markers-race-${Date.now()}`)
  const raceDir = join(raceRoot, 'race-run')
  mkdirSync(raceDir, { recursive: true })
  await Promise.all(['ledger L1', 'ledger L2', 'decision D3', 'decision D4'].map(marker => recordDeliveredMarker(raceDir, marker)))
  const raced = await readDeliveredMarkers(raceDir)
  assert.equal(raced.size, 4, 'concurrent marker writes lose nothing (serialized RMW)')
  assert.ok(['ledger L1', 'ledger L2', 'decision D3', 'decision D4'].every(marker => raced.has(marker)))
  assert.deepEqual(readdirSync(raceDir).filter(name => name.startsWith('.callback-delivered.json.tmp-')), [], 'no temp-file residue after atomic replaces')

  rmSync(tmpRoot, { recursive: true, force: true })
  rmSync(raceRoot, { recursive: true, force: true })
  console.log('[smoke] durable delivered-markers (restart-safe exactly-once) OK')
}

// Direct sessions can only touch their private snapshot and the engine receipt.
{
  const { guardDirectWork } = await import('../lib/direct-guard.js')
  const tmp = join(tmpdir(), 'tree-guard-' + Date.now())
  const dir = join(tmp, '.rdd', 'goal-trees', 'r1')
  const id = 'd' + 'f'.repeat(32)
  const cwd = join(dir, 'direct', id)
  mkdirSync(cwd, { recursive: true })
  mkdirSync(join(dir, 'state'))
  writeFileSync(join(cwd, 'input.txt'), 'input')
  const job = { id, run: 'r1', session: 'private', command: 'receipt', status: 'sent' }
  const save = () => writeFileSync(join(dir, 'state', 'direct.json'), JSON.stringify({ jobs: [job] }))
  save()
  let guard
  guardDirectWork({ on: (name, fn) => { guard = fn } })
  const check = async (name, args, expected, sid = 'private') => {
    const session = { id: sid, header: { cwd } }
    const result = await guard({ name, arguments: args, agent: { session } }, async () => ({ kind: 'allow' }))
    assert.equal(result.kind, expected)
  }
  for (const shell of ['pwsh', 'bash']) {
    const claim = { command: job.command, description: 'claim', timeoutMs: 30000 }
    await check(shell, claim, 'allow')
    await check(shell, claim, 'deny', 'other-session')
    await check(shell, { ...claim, run_in_background: true }, 'deny')
    await check(shell, { ...claim, command: "receipt -DirectOutcome done -Reason '提前完成'" }, 'deny')
  }
  await check('other', { command: 'receipt' }, 'deny')
  await check('read', { file_path: 'input.txt' }, 'deny')
  job.status = 'running'
  save()
  await check('read', { file_path: 'input.txt' }, 'allow')
  await check('write', { file_path: 'output.txt', content: 'answer' }, 'allow')
  await check('write', { file_path: '../other.txt', content: 'oops' }, 'deny')
  await check('write', { file_path: 'output.txt' }, 'deny', 'other-session')
  for (const shell of ['pwsh', 'bash']) {
    await check(shell, { command: 'receipt' }, 'deny')
    await check(shell, { command: 'receipt; whoami' }, 'deny')
    const callback = { command: "receipt -DirectOutcome done -Reason '结果已写入'", description: 'done' }
    await check(shell, callback, 'allow')
    await check(shell, callback, 'deny', 'other-session')
    await check(shell, { ...callback, command: callback.command + '; whoami' }, 'deny')
  }
  await check('send_message', {}, 'deny')
  job.status = 'cancelled'
  save()
  await check('write', { file_path: 'output.txt' }, 'deny')
  rmSync(tmp, { recursive: true, force: true })
  console.log('[smoke] direct snapshot and receipt guard OK')
}

// --- 2g. watcher delivery harness (F3 wake semantics + exactly-once) -----------
// Drives the extracted PlannerCallbackWatcher standalone (the module is
// runtime-dependency-free: the message factory is constructor-injected, the
// agent registry is a recording stub). Pins the F3 ruling — delivery routes
// through agent.send at the appropriate boundary and NEVER a bare
// inbox.append — plus the exactly-once invariants around it (in-memory set,
// restart marker hydration, pending-inbox guard). scanRoot is TS-private;
// the harness reaches it deliberately from untyped JS.
{
  const { PlannerCallbackWatcher } = await import('../lib/watcher.js')
  const { readDeliveredMarkers } = await import('../lib/goaltrees.js')
  const SOURCE_KIND = 'rdd-goal-tree' // the watcher's own MessageSourceMap entry (0.2.x: no shared 'plugin' kind)
  const tmpRoot = join(tmpdir(), `rdgt-smoke-watcher-${Date.now()}`)
  // scanRoot treats its argument as a REPO root and joins .rdd/goal-trees itself
  const runDir = join(tmpRoot, '.rdd', 'goal-trees', 'watch-run')
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'watch-run', state: 'running', goal: 'watcher harness goal', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeFileSync(join(stateDir, 'planner.json'), JSON.stringify({
    format_version: 1, run_id: 'watch-run', dsh_session_id: 'session-planner-w', recorded_at: '2026-01-01T00:00:00Z',
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'watch-run', updated_at: '2026-01-01T00:10:00Z',
    nodes: [{ id: 'n1', parent: null, title: 'root', task: 't', status: 'pending', depends_on: [] }],
  }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), `${JSON.stringify({
    entry_id: 'L1', node_id: 'n1', worker: 'DEV', reported_at: '2026-01-01T00:20:00Z', callback: {
      verdict: 'done', confidence: 0.9, summary: 'watcher fixture', full_report: 'report/n1.md',
      citations: [{ ref: 'rdd-engine/scripts/delivery-bridge.ps1', locator: 'claim' }],
      extras: { verification: 'tests pass' },
    },
  })}\n`)
  // the escalation rides the ARCHIVE-level ledger (planner-midrun-derive): the
  // engine writes it there and bridge.json points at it — reading the run dir
  // instead (QA defect R1) silently drops every escalation notice
  const archiveDir = join(tmpRoot, '.rdd', 'changes', 'archive', 'watch-arch')
  mkdirSync(archiveDir, { recursive: true })
  writeFileSync(join(runDir, 'bridge.json'), JSON.stringify({
    run_id: 'watch-run', archive: archiveDir, archive_rel: '.rdd/changes/archive/watch-arch',
  }))
  writeFileSync(join(archiveDir, 'decisions.jsonl'), `${JSON.stringify({
    entry_id: 'D2', node_id: 'n1', task_id: 1, stage: 'CTO', kind: 'escalation',
    checkpoint: '技术选型', decision: 'A 还是 B？', risk: 'high', rule_id: 'R4', decider: null,
  })}\n`)

  const sends = [], appends = [], infoLogs = []
  let seq = 0
  const stubFactory = input => ({ id: `m-${++seq}`, role: 'user', content: input.content, source: input.source })
  const fakeAgent = {
    status: 'idle',
    inbox: {
      nextTurn: [],
      nextStep: [],
      append: (target, message) => { appends.push({ target, message }) },
    },
    send: (message, target, wakeup) => { sends.push({ message, target, wakeup }) },
  }
  const ctx = {
    logger: { info: line => infoLogs.push(line), warn: () => {} },
    agents: { get: sid => (sid === 'session-planner-w' ? fakeAgent : undefined) },
  }

  const watcher = new PlannerCallbackWatcher(ctx, true, 0, stubFactory)
  await watcher.scanRoot(tmpRoot)

  // The idle stub stays idle for both sends.
  assert.equal(sends.length, 2, 'ledger + escalation each delivered once')
  assert.ok(sends.every(call => call.target === 'next-turn'), 'delivery targets the next-turn boundary')
  assert.ok(sends.every(call => call.wakeup === true), 'F3: delivery wakes the planner driver')
  assert.equal(appends.length, 0, 'F3: no bare inbox.append delivery path')
  assert.ok(sends.every(call => call.message.source.kind === SOURCE_KIND && call.message.source.form === 'notice' && typeof call.message.source.summary === 'string'),
    'every notice carries the producer-owned source kind and a notice summary')
  const ledgerText = sends[0].message.content.map(block => block.text).join('\n')
  const decisionText = sends[1].message.content.map(block => block.text).join('\n')
  assert.ok(ledgerText.includes('(ledger L1)') && ledgerText.includes('verdict=done'), 'ledger notice carries entry + verdict')
  assert.ok(decisionText.includes('decision D2 is OPEN') && decisionText.includes('技术选型'), 'escalation notice carries id + checkpoint')
  assert.ok(infoLogs.length === 2 && infoLogs.every(line => line.endsWith('→ session session-planner-w')), 'delivery logs name the target session')
  const markers = await readDeliveredMarkers(runDir)
  assert.ok(markers.has('ledger L1') && markers.has('decision D2'), 'durable markers persisted')

  // exactly-once within a plugin life (in-memory set)
  await watcher.scanRoot(tmpRoot)
  assert.equal(sends.length, 2, 'exactly-once within a plugin life')

  // exactly-once across a restart: fresh watcher, empty in-memory set, the
  // durable markers hydrate back in before the delivery arm runs
  const restarted = new PlannerCallbackWatcher(ctx, true, 0, stubFactory)
  await restarted.scanRoot(tmpRoot)
  assert.equal(sends.length, 2, 'exactly-once across a plugin restart (marker hydration)')

  // pending-inbox guard: a previous plugin life already queued both notices
  // (markers wiped to force the path) — the guard marks and skips, no re-send
  rmSync(join(runDir, '.callback-delivered.json'))
  fakeAgent.inbox.nextStep.push(
    { source: { kind: SOURCE_KIND }, content: [{ type: 'text', text: 'already carrying ledger L1' }] },
  )
  fakeAgent.inbox.nextTurn.push(
    { source: { kind: SOURCE_KIND }, content: [{ type: 'text', text: 'already carrying decision D2' }] },
  )
  const third = new PlannerCallbackWatcher(ctx, true, 0, stubFactory)
  await third.scanRoot(tmpRoot)
  assert.equal(sends.length, 2, 'already-queued notices are marked, never re-sent')
  assert.ok((await readDeliveredMarkers(runDir)).has('ledger L1'), 'the guard persists the marker it skipped')

  writeFileSync(join(stateDir, 'direct.json'), JSON.stringify({ jobs: [
    { id: 'd1', role: 'DEV', status: 'done', result: 'snapshot ready' },
    { id: 'd2', role: 'QA', status: 'blocked', result: 'busy' },
  ] }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), ['L2', 'L3', 'L4'].map(entry_id =>
    JSON.stringify({ entry_id, node_id: 'n1', worker: 'DEV', auto_advance: true, callback: { verdict: 'done' } })).join('\n'))
  writeFileSync(join(stateDir, 'advance-L2.json'), JSON.stringify({ notice: 'quiet' }))
  writeFileSync(join(stateDir, 'advance-L4.json'), JSON.stringify({ notice: 'attention', error: { code: 'PLANNER_REQUIRED' } }))
  writeFileSync(join(stateDir, 'advance-L3.json'), JSON.stringify({ notice: 'stage', stage: 'S1', remaining: 0 }))
  await new Promise(resolve => setTimeout(resolve, 2150))
  fakeAgent.status = 'running'
  await third.scanRoot(tmpRoot)
  await third.scanRoot(tmpRoot)
  assert.deepEqual(sends.slice(2).map(call => call.wakeup), [false, true, true, true])
  assert.deepEqual(sends.slice(2).map(call => call.target), ['next-turn', 'next-step', 'next-step', 'next-step'],
    'silent direct success stays queued while waking notices steer a running Planner')
  assert.ok(sends.some(call => call.message.content[0].text.includes('PLANNER_REQUIRED')))
  const receipts = await readDeliveredMarkers(runDir)
  for (const key of ['direct d1-done', 'direct d2-blocked', 'stage L3', 'ledger L4']) assert(receipts.has(key), key)
  // A real idle driver enters running synchronously on the first wake.
  fakeAgent.status = 'idle'
  fakeAgent.send = (message, target, wakeup) => {
    sends.push({ message, target, wakeup })
    if (wakeup) fakeAgent.status = 'running'
  }
  writeFileSync(join(stateDir, 'ledger.jsonl'), ['L5', 'L6', 'L7'].map(entry_id =>
    JSON.stringify({ entry_id, node_id: 'n1', worker: 'QA', callback: { verdict: 'done' } })).join('\n'))
  await third.scanRoot(tmpRoot)
  await third.scanRoot(tmpRoot)
  assert.deepEqual(sends.slice(6).map(call => [call.target, call.wakeup]),
    [['next-turn', true], ['next-step', true], ['next-step', true]],
    'one idle wake, then both later reports steer the same running Planner without duplicates')
  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] watcher delivery harness (send+wakeup, exactly-once, hydration, pending guard) OK')
}

// --- 2g-ter. pending-inbox guard matches markers EXACTLY (missed-callback fix) ---
// The old `text.includes(marker)` substring check matched 'ledger L2' inside
// 'ledger L21': whenever a higher-numbered sibling entry id was queued, the
// shorter id was falsely treated as delivered, marked in the sidecar, and its
// callback silently skipped (the node only resurfaced through the 30-minute
// digest). Exact-token extraction must keep L2 deliverable while L21 —
// genuinely queued — is marked and skipped.
{
  const { PlannerCallbackWatcher } = await import('../lib/watcher.js')
  const { readDeliveredMarkers } = await import('../lib/goaltrees.js')
  const SOURCE_KIND = 'rdd-goal-tree'
  const tmpRoot = join(tmpdir(), `rdgt-smoke-prefix-${Date.now()}`)
  const runDir = join(tmpRoot, '.rdd', 'goal-trees', 'prefix-run')
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'prefix-run', state: 'running', goal: 'prefix harness goal', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeFileSync(join(stateDir, 'planner.json'), JSON.stringify({
    format_version: 1, run_id: 'prefix-run', dsh_session_id: 'session-planner-p', recorded_at: '2026-01-01T00:00:00Z',
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'prefix-run', updated_at: '2026-01-01T00:10:00Z',
    nodes: [{ id: 'n1', parent: null, title: 'root', task: 't', status: 'reported', depends_on: [] }],
  }))
  // two ledger entries: L2 (id is a strict PREFIX of L21) and L21
  const reportLine = (entryId, node) => JSON.stringify({
    entry_id: entryId, node_id: node, worker: 'DEV', reported_at: '2026-01-01T00:20:00Z', callback: {
      verdict: 'done', confidence: 0.9, summary: `report ${entryId}`, full_report: `report/${node}.md`, citations: [],
    },
  })
  writeFileSync(join(stateDir, 'ledger.jsonl'), `${reportLine('L2', 'n1')}\n${reportLine('L21', 'n1')}\n`)

  const sends = []
  let seq = 0
  const stubFactory = input => ({ id: `m-${++seq}`, role: 'user', content: input.content, source: input.source })
  const fakeAgent = {
    inbox: {
      nextTurn: [
        // a previous plugin life queued the L21 notice; its text naturally
        // contains '(ledger L21).' — under substring matching this ALSO
        // satisfied the pending marker 'ledger L2' (the silent skip)
        { source: { kind: SOURCE_KIND }, content: [{ type: 'text', text: 'run "prefix-run" · node n1 reported by DEV — verdict=done (ledger L21).' }] },
      ],
      nextStep: [],
    },
    send: (message, target, wakeup) => { sends.push({ message, target, wakeup }) },
  }
  const ctx = {
    logger: { info: () => {}, warn: () => {} },
    agents: { get: sid => (sid === 'session-planner-p' ? fakeAgent : undefined) },
  }

  const watcher = new PlannerCallbackWatcher(ctx, true, 0, stubFactory)
  await watcher.scanRoot(tmpRoot)

  assert.equal(sends.length, 1, 'L2 is delivered — the queued L21 notice no longer satisfies it (exact-token match)')
  const sentText = sends[0].message.content.map(block => block.text).join('\n')
  assert.ok(sentText.includes('(ledger L2)'), 'the delivered notice is L2 itself')
  const markers = await readDeliveredMarkers(runDir)
  assert.ok(markers.has('ledger L2') && markers.has('ledger L21'), 'both markers persisted (one sent, one marked-and-skipped)')

  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] watcher pending guard (exact-token marker match) OK')
}

// --- 2g-bis. digest backstop arm (planner-reconcile-throttle) -------------------
// The timed arm crosses a 30-minute boundary, collects every active tree's
// reported-but-unsettled nodes into ONE wakeful digest per planner, and ONLY
// through the dual quiet predicate (status 'idle' AND no session event within
// 30 min). The instant arms are untouched (scanRoot's second arg defaults
// false); a digest is a state reminder, never a durable exactly-once event.
{
  const { PlannerCallbackWatcher } = await import('../lib/watcher.js')
  const tmpRoot = join(tmpdir(), `rdgt-smoke-digest-${Date.now()}`)
  const runDir = join(tmpRoot, '.rdd', 'goal-trees', 'digest-run')
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'digest-run', state: 'running', goal: 'digest harness goal', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeFileSync(join(stateDir, 'planner.json'), JSON.stringify({
    format_version: 1, run_id: 'digest-run', dsh_session_id: 'session-planner-d', recorded_at: '2026-01-01T00:00:00Z',
  }))
  // two reported nodes (the pending backstop payload) + one claimed (must NOT
  // appear: workers stuck on a question/permission are still claimed, and a
  // claimed worker never enters the digest collection)
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'digest-run', updated_at: '2026-01-01T00:10:00Z',
    nodes: [
      { id: 'n1', parent: null, title: 'root', task: 't', status: 'pending', depends_on: [] },
      { id: 'n2', parent: 'n1', title: 'a', task: 't', status: 'reported', depends_on: [], claimed_by: 'DEV', last_verdict: 'done', last_confidence: 0.9 },
      { id: 'n3', parent: 'n1', title: 'b', task: 't', status: 'reported', depends_on: [], claimed_by: 'QA', last_verdict: 'redo', last_confidence: 0.4 },
      { id: 'n4', parent: 'n1', title: 'c', task: 't', status: 'claimed', depends_on: [], claimed_by: 'CTO' },
    ],
  }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), '')

  const sends = []
  let seq = 0
  const stubFactory = input => ({ id: `m-${++seq}`, role: 'user', content: input.content, source: input.source })
  const quietAgent = () => ({
    inbox: { nextTurn: [], nextStep: [] },
    send: (message, target, wakeup) => { sends.push({ message, target, wakeup }) },
    status: 'idle',
    session: { ownEvents: () => [{ time: Date.now() - 31 * 60_000 }] }, // long quiet
  })
  const ctx = {
    logger: { info: () => {}, warn: () => {} },
    agents: { get: sid => (sid === 'session-planner-d' ? fake : undefined) },
  }
  let fake = quietAgent()

  // positive: boundary due + idle + quiet -> one wakeful digest carrying the list
  const watcher = new PlannerCallbackWatcher(ctx, true, 0, stubFactory)
  await watcher.scanRoot(tmpRoot, true)
  assert.equal(sends.length, 1, 'digest delivered once (instant arms empty: no ledger entries)')
  const digest = sends[0]
  assert.ok(digest.target === 'next-turn' && digest.wakeup === true, 'digest rides the same wakeful send path')
  const text = digest.message.content.map(block => block.text).join('\n')
  assert.ok(text.includes('2 个节点已回调待裁决'), 'digest states the pending count')
  assert.ok(text.includes('n2 by DEV (verdict=done, conf 0.9)') && text.includes('n3 by QA (verdict=redo, conf 0.4)'), 'digest lists each reported node with owner+verdict')
  assert.ok(!text.includes('n4'), 'claimed nodes never enter the digest (question/permission-stuck workers are still claimed)')
  assert.ok(text.includes('无需全局 status 对账'), 'digest retires the global reconcile sweep')

  // negative 1: planner mid-turn (held on a question/permission) -> no digest
  sends.length = 0
  fake = quietAgent(); fake.status = 'running'
  await watcher.scanRoot(tmpRoot, true)
  assert.equal(sends.length, 0, 'running planner is never interrupted by the backstop')

  // negative 2: planner active within the quiet window -> no digest
  sends.length = 0
  fake = quietAgent(); fake.session.ownEvents = () => [{ time: Date.now() - 5 * 60_000 }]
  await watcher.scanRoot(tmpRoot, true)
  assert.equal(sends.length, 0, 'recently active planner is left alone')

  // negative 3: boundary not due (scanRoot default) -> no digest even when idle+quiet
  sends.length = 0
  fake = quietAgent()
  await watcher.scanRoot(tmpRoot)
  assert.equal(sends.length, 0, 'no boundary crossing, no backstop')

  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] digest backstop arm (dual quiet predicate, claimed exclusion, no-sweep action line) OK')
}

// --- 2i. plugin-perf L2/L3: liveness shortcut + wire projection ----------------
// The node-keyed liveness route now reads state/claims/<node>.json directly
// (no full aggregation); the /runs default payload ships slim summaries and
// reserves full node detail for claim-carrying runs (or the ?run form). The
// two contracts pinned here: (a) the shortcut answers exactly what the old
// aggregate-join answered for every miss shape, and agrees with it on hits;
// (b) slim runs keep every census field the client renders (view gating +
// tree list) and drop only the heavy per-node fields.
{
  const { readClaimSession, projectRunView } = await import('../lib/goaltrees.js')
  const tmpRoot = join(tmpdir(), `rdgt-smoke-liv-${Date.now()}`)
  const stateDir = join(tmpRoot, 'live-run', 'state')
  const claimsDir = join(stateDir, 'claims')
  mkdirSync(claimsDir, { recursive: true })
  writeFileSync(join(tmpRoot, 'live-run', 'manifest.json'), JSON.stringify({
    run_id: 'live-run', state: 'running', goal: 'g', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'live-run', updated_at: '2026-01-01T00:00:00Z',
    nodes: [
      {
        id: 'n1', parent: null, title: 'bridge root', status: 'pending', depends_on: [],
        task: '目标：完成「演示」的 DEV 阶段（编码实现）。需求文档：requirements/a.md；归档：demo-arch。',
      },
      // role without duty: the role-label fallback's source node (a manually
      // grafted slot predating the engine's duty fill)
      { id: 'n2', parent: 'n1', title: 'leaf', task: 'leaf task', role: 'UX', status: 'claimed', claimed_by: 'DEV', depends_on: [] },
    ],
  }))
  writeFileSync(join(claimsDir, 'n2.json'), JSON.stringify({
    format_version: 1, node_id: 'n2', dsh_session_id: 'session-live-2',
  }))
  writeFileSync(join(claimsDir, 'nX.json'), '{broken json')

  // shortcut: hit → the sidecar's session id (parity with the aggregate join)
  assert.equal(await readClaimSession(tmpRoot, 'live-run', 'n2'), 'session-live-2')
  // every miss shape → null (the route's "unknown"), never an error
  assert.equal(await readClaimSession(tmpRoot, 'live-run', 'n1'), null, 'unclaimed node')
  assert.equal(await readClaimSession(tmpRoot, 'live-run', 'nX'), null, 'corrupt sidecar')
  assert.equal(await readClaimSession(tmpRoot, 'no-such-run', 'n1'), null, 'missing run')
  // the join keys by CONTENT node_id — a sidecar whose content disagrees
  // with its filename (or the queried node) yields no binding
  writeFileSync(join(claimsDir, 'n3.json'), JSON.stringify({ node_id: 'other', dsh_session_id: 'session-x' }))
  assert.equal(await readClaimSession(tmpRoot, 'live-run', 'n3'), null, 'content/filename mismatch → null')
  // join parity: the aggregate's claimSessionId for n2 is the same binding
  const { runs } = await aggregateGoalTrees(tmpRoot)
  assert.equal(runs.length, 1)
  assert.equal(runs[0].nodes.find(n => n.id === 'n2')?.claimSessionId, 'session-live-2')

  // wire projection: the claim-carrying run ships FULL (a worker session
  // renders it — task text + doc rows must be present), detail marker set
  const full = projectRunView(runs[0])
  assert.equal(full.detail, true, 'run with a dsh-bound claim ships full')
  const fullN1 = full.nodes.find(n => n.id === 'n1')
  assert.ok(fullN1.docs !== null && fullN1.docs !== undefined, 'full payload keeps doc rows')
  assert.equal(fullN1.docs.goal, '完成「演示」的 DEV 阶段（编码实现）。')
  assert.equal(fullN1.task !== null && fullN1.task !== undefined, true, 'full payload keeps the task text')

  // explicit detail=false → slim regardless of claims (the shape is a choice)
  const slim = projectRunView(runs[0], false)
  assert.equal(slim.detail, false, 'explicit detail=false wins')
  // run-level scalars survive the slim projection verbatim
  assert.equal(slim.runId, 'live-run')
  assert.equal(slim.state, 'running')
  assert.deepEqual(slim.counts, { pending: 1, claimed: 1, reported: 0, done: 0, pruned: 0 })
  assert.equal(slim.plannerSessionId, null)
  // slim nodes carry EXACTLY the census fields (view gating needs
  // claimSessionId; the tree list needs id/title/status/owner/depth/blockedBy;
  // wake-model badge needs wakeCount/wakeMax/duty; wake-rotation adds the
  // light joins segment/wakeTotal/lineage; role is the duty-missing role chip's
  // fallback source — report stays detail-only)
  const slimN2 = slim.nodes.find(n => n.id === 'n2')
  assert.deepEqual(Object.keys(slimN2).sort(),
    ['blockedBy', 'claimSessionId', 'claimedBy', 'depth', 'duty', 'id', 'lineage', 'parent', 'role', 'segment', 'status', 'title', 'type', 'wakeCount', 'wakeMax', 'wakeTotal'])
  assert.equal(slimN2.claimSessionId, 'session-live-2', 'claimSessionId kept on slim nodes (view gating)')
  assert.equal(slimN2.claimedBy, 'DEV', 'owner kept for the tree list')
  assert.equal(slimN2.role, 'UX', 'role rides the slim payload (the duty-missing role chip fallback source)')
  assert.equal(slimN2.duty, null, 'duty stays absent — role is what the strip/detail must fall back to')
  assert.equal(full.nodes.find(n => n.id === 'n2').role, 'UX', 'buildNodeView projects the engine role on the full payload too')
  const slimN1 = slim.nodes.find(n => n.id === 'n1')
  assert.equal(slimN1.task, undefined, 'task text dropped on slim')
  assert.equal(slimN1.docs, undefined, 'doc rows dropped on slim')
  // claimless DEFAULT: the summary rule (what /runs serves for idle runs)
  const claimless = runs[0].nodes.map(n => ({ ...n, claimSessionId: null }))
  assert.equal(projectRunView({ ...runs[0], nodes: claimless }).detail, false, 'claimless run defaults to slim')
  // the projection is pure: the aggregated input keeps its full nodes
  assert.ok(runs[0].nodes.find(n => n.id === 'n1').docs !== null, 'input run not mutated by projection')

  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] liveness shortcut (readClaimSession) + wire projection (slim/full) OK')
}

// --- 2j. plugin-perf L2: per-run aggregation cache ------------------------------
// Three invariants: (1) a rewrite landing INSIDE the TTL floor is served
// stale by design (debounce — the object is reference-identical, zero
// re-reads); (2) past the floor, a changed state file (tree.json) breaks
// the mtime fingerprint and re-aggregates; (3) an UNCHANGED fingerprint
// reuses the cached view object verbatim (reference-equal — no re-read).
{
  const { setRunCacheTtlForTests } = await import('../lib/goaltrees.js')
  const tmpRoot = join(tmpdir(), `rdgt-smoke-cache-${Date.now()}`)
  const stateDir = join(tmpRoot, 'cache-run', 'state')
  mkdirSync(stateDir, { recursive: true })
  const writeTree = extra => writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'cache-run', updated_at: '2026-01-01T00:00:00Z',
    nodes: [
      { id: 'n1', parent: null, title: 'root', task: 't', status: 'pending', depends_on: [] },
      ...(extra ?? []),
    ],
  }))
  writeFileSync(join(tmpRoot, 'cache-run', 'manifest.json'), JSON.stringify({
    run_id: 'cache-run', state: 'running', goal: 'g', budget: { max_rounds: 2, max_nodes: 6 },
  }))
  writeTree()

  const first = await aggregateGoalTrees(tmpRoot)
  assert.equal(first.runs[0].nodes.length, 1)

  // (1) TTL debounce: the rewrite below lands inside the 2s floor → the
  // cached view is served as-is (same object, stale node count)
  writeTree([{ id: 'n2', parent: 'n1', title: 'leaf', task: 't2', status: 'pending', depends_on: [] }])
  const debounced = await aggregateGoalTrees(tmpRoot)
  assert.equal(debounced.runs[0].nodes.length, 1, 'inside the TTL floor: debounced snapshot')
  assert.ok(debounced.runs[0] === first.runs[0], 'TTL reuse returns the reference-identical cached view')

  // (2) fingerprint invalidation: past the floor (ttl → 0 forces a re-stat),
  // the changed tree.json breaks the fingerprint and re-aggregates
  setRunCacheTtlForTests(0)
  const fresh = await aggregateGoalTrees(tmpRoot)
  assert.equal(fresh.runs[0].nodes.length, 2, 'changed tree.json re-aggregates past the floor')
  assert.ok(fresh.runs[0] !== first.runs[0], 'invalidation built a fresh view object')

  // (3) unchanged fingerprint: reference-stable reuse, no re-read
  const again = await aggregateGoalTrees(tmpRoot)
  assert.ok(again.runs[0] === fresh.runs[0], 'unchanged fingerprint reuses the cached view object')
  setRunCacheTtlForTests(2000)

  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] per-run aggregation cache (TTL debounce + fingerprint invalidation + stable reuse) OK')
}

// --- 2l. session.create lineage identity (requirement group collapse) ----------
// The 0.2.x host create request carries no parent field, so a parent-bearing RDD
// dispatch used to land as a top-level sidebar row: the plugin recorded the
// requirement in its own store, but the Session HEADER — the only source the
// sidebar's `nestByParent` nests by (`parentId ?? parentSessionId`) — carried
// nothing. The plugin's create path now reproduces the host's own composition
// sequence (workspace resolve → preset compose → canonical cwd →
// `ctx.agents.create` → workspace attach) with that one field added. The cases
// below pin the three branches and the equivalence nail that keeps the copy
// from drifting away from `sessionController.create` (design R1).
//
// `sessionController.create` in the fixture is an independent encoding of the
// host contract (`commands.ts:120-159` + `agent.ts:262-275,437-452`): the same
// durable four facts — header cwd, header agentPreset, workspace membership —
// plus, on the plugin path only, `parentSession`.
{
  const { createServer } = await import('node:http')
  const { serveRddApi } = await import('../lib/rdd-api.js')
  const { BadgeStore } = await import('../lib/badges.js')
  const { LineageStore } = await import('../lib/lineage.js')

  const fixtureRoot = join(tmpdir(), `rdgt-smoke-lineage-${Date.now()}`)
  mkdirSync(fixtureRoot, { recursive: true })
  let seq = 0

  /**
   * One self-contained world: the plugin's ctx services plus the controllers it
   * drives, every call recorded. `sessionController.create` mirrors the host
   * (including its use of the SAME `ctx.agents.create` registry entry) so the
   * equivalence comparison below is real, not a restatement of the plugin.
   */
  const makeWorld = (options = {}) => {
    const workspacePath = options.workspacePath ?? join(fixtureRoot, `ws-${++seq}`)
    mkdirSync(workspacePath, { recursive: true })
    const lineageFile = join(fixtureRoot, `lineage-${seq}.json`)
    // `session-child-a` is itself a recorded CHILD. The engine's parent must
    // reach the header VERBATIM: an archive's root session is routinely created
    // from the previous requirement's session, so folding it would merge two
    // requirements into one sidebar group (the 2026-11-27 ruling).
    writeFileSync(lineageFile, JSON.stringify({
      version: 1,
      sessions: { 'session-child-a': { root: 'session-root', at: 1 } },
    }), 'utf8')
    const lineage = new LineageStore(lineageFile)
    const badges = new BadgeStore(join(fixtureRoot, `badges-${seq}.json`))

    const calls = { agents: [], host: [], attaches: [], mounts: [], warns: [], clusters: [], setups: [] }
    const headers = new Map()
    const members = new Set()
    // session-group-root: the requirement root is an EXISTING member of the
    // target workspace (that is what lets the host's `nestByParent` nest the
    // new row under it). Case ⑤ asks for a parent outside this set instead.
    members.add('session-child-a')

    const workspace = {
      id: 'ws-1',
      path: workspacePath,
      get sessionIds() { return [...members] },
      attachSession: async (sessionId) => { members.add(sessionId); calls.attaches.push(sessionId) },
    }
    const workspaceRegistry = { get: id => (id === 'ws-1' ? workspace : undefined) }
    const workspaceController = {
      create: async () => ({ workspace: { workspaceId: 'ws-1', sessionIds: [...members] } }),
      insertSessionBefore: async request => { calls.clusters.push(request) },
    }
    const presets = {
      list: async () => [{ id: 'rdd-dev' }],
      resolve: async id => ({ id: id ?? 'preset-default' }),
      mount: async (agentCtx, id) => { calls.mounts.push({ id }); return { id } },
    }
    const agentDefaultModel = {
      currentSelection: () => ({ provider: 'provider-x', model: 'model-y', reasoningEffort: 'high' }),
    }
    // preset-default-model: the deployment default is READ here and must never
    // be WRITTEN — the fixture records any save attempt so the nail can assert
    // zero (the host's own GUI switch path does call saveSelection; this
    // surface must not).
    calls.defaultSaves = []
    agentDefaultModel.saveSelection = async (selection) => { calls.defaultSaves.push({ ...selection }) }
    // The live-catalog oracle: 'deepseek' routes are served, anything else is an
    // unregistered provider, and effort 'ultra' is unsupported on every model.
    calls.probes = []
    calls.selections = []
    const llm = {
      resolveCallConfig: async (route) => {
        calls.probes.push({ ...route })
        if (route.provider !== 'deepseek') throw new Error(`provider "${route.provider}" has no registered adapter`)
        if (route.reasoningEffort === 'ultra') throw new Error(`provider "${route.provider}" model "${route.model}" does not support reasoning effort "ultra"`)
        return route
      },
    }
    // NOT the identity function: a path that forgets to canonicalize the cwd is
    // then visibly different from the host path (and from the literal nail).
    const fsStub = {
      resolve: async path => ({ raw: path }),
      processPath: target => `canonical:${target.raw}`,
    }
    const canonical = async cwd => fsStub.processPath(await fsStub.resolve(cwd))

    /** The `ctx.agents.create` registry entry: records the call, registers the header. */
    const agentsCreate = async (request) => {
      calls.agents.push(request)
      if (options.invokeSetup === true) {
        // The host's AgentSetup contract: (agentCtx, unpublishedAgent). The
        // agent's model face records selections the way AgentModel does.
        const agentCtx = { on: () => () => {} }
        const agent = { model: { select: (selection) => { calls.selections.push({ ...selection }) } } }
        await request.setup(agentCtx, agent)
        calls.setups.push(agentCtx)
      }
      if (options.rejectParent === true && request.meta?.parentSession !== undefined) {
        // A plugin-specific rejection: the real host's own call passes no
        // parentSession, so the degradation target still works (which is what
        // the degraded branch must fall back to).
        throw new Error('registry rejected the lineage meta')
      }
      headers.set(request.sessionId, {
        cwd: request.meta?.cwd,
        agentPreset: request.meta?.agentPreset,
        parentSession: request.meta?.parentSession,
      })
      return { agent: { id: request.sessionId } }
    }

    /** `sessionController.create` — the host's own create path, verbatim in shape. */
    const hostCreate = async (request) => {
      calls.host.push(request)
      if (request.workspaceId !== undefined && request.cwd !== undefined) {
        throw new Error('session.create accepts workspaceId or cwd, not both')
      }
      const ws = request.workspaceId === undefined ? undefined : workspaceRegistry.get(request.workspaceId)
      const cwd = ws?.path ?? request.cwd
      const resolvedId = (await presets.resolve(request.agentPreset)).id
      const sessionId = request.sessionId ?? `session-host-${++seq}`
      await agentsCreate({
        sessionId,
        agentOptions: agentOptionsOfFixture(),
        meta: { cwd: await canonical(cwd), agentPreset: resolvedId },
        setup: async (agentCtx) => { await presets.mount(agentCtx, resolvedId) },
      })
      if (ws !== undefined) await ws.attachSession(sessionId)
      return { sessionId, agentPreset: resolvedId }
    }

    /** The host's live-getter model options, kept for call parity. */
    const agentOptionsOfFixture = () => ({
      get provider() { return agentDefaultModel.currentSelection().provider },
      get model() { return agentDefaultModel.currentSelection().model },
      get reasoningEffort() { return agentDefaultModel.currentSelection().reasoningEffort },
    })

    const services = {
      sessionController: {
        create: hostCreate,
        rename: async request => ({ title: request.title, seq: 0 }),
        prompt: async () => ({}),
      },
      workspaceController,
      agents: { create: agentsCreate },
      workspaceRegistry,
      agentPresets: presets,
      agentDefaultModel,
      llm,
      fs: fsStub,
      sessions: { get: sessionId => (headers.has(sessionId) ? { header: headers.get(sessionId) } : undefined) },
      logger: {
        info: () => {},
        warn: line => calls.warns.push(line),
      },
    }
    const ctx = { get: name => services[name], logger: services.logger }
    return { ctx, lineage, badges, calls, headers, members, workspacePath, services }
  }

  const servers = []
  const startServer = async (world, rddApiOptions = {}) => {
    const server = createServer((req, res) => {
      const pathname = decodeURIComponent(new URL(req.url ?? '/', 'http://localhost').pathname)
      void serveRddApi(req, res, world.ctx, world.badges, world.lineage, pathname, rddApiOptions).catch((error) => {
        res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' })
        res.end(JSON.stringify({ error: error instanceof Error ? error.message : String(error) }))
      })
    })
    await new Promise(done => server.listen(0, '127.0.0.1', done))
    servers.push(server)
    return server
  }
  const rpc = async (server, method, payload) => {
    const { port } = server.address()
    const response = await fetch(`http://127.0.0.1:${port}/rdd-api/${method}`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ rpcId: 'smoke-1', method, payload }),
    })
    return response.json()
  }

  try {
    // ① identity branch: the request's parent is a RECORDED CHILD, so the
    //    header must carry the engine value VERBATIM (no folding) and the echo
    //    must confirm the accepted link.
    {
      const world = makeWorld({ invokeSetup: true })
      const server = await startServer(world)
      const body = await rpc(server, 'session.create', {
        workspaceId: 'ws-1', agentPreset: 'rdd-dev', parentSessionId: 'session-child-a',
      })
      assert.equal(body.result.ok, true, 'identity create succeeds')
      const value = body.result.value
      assert.deepEqual(Object.keys(value).sort(), ['agentPreset', 'parentSessionId', 'sessionId'],
        'identity branch answers the host shape plus the accepted-parent echo')
      assert.ok(value.sessionId.startsWith('session-'), 'the plugin mints the identity (no host reuse branch)')
      assert.equal(value.agentPreset, 'rdd-dev')
      assert.equal(value.parentSessionId, 'session-child-a', 'echo: the requested parent was accepted verbatim')
      assert.equal('parentSessionDropped' in value, false, 'echo: nothing dropped when the link landed')

      const call = world.calls.agents[0]
      assert.equal(call.meta.parentSession, 'session-child-a',
        "header parentSession is the engine's parent VERBATIM")
      assert.notEqual(call.meta.parentSession, 'session-root',
        'a parent that is itself a recorded child is NOT folded (no cross-requirement merge)')
      assert.equal(call.meta.agentPreset, 'rdd-dev', 'header agentPreset is the resolved preset id')
      assert.equal(call.meta.cwd, `canonical:${world.workspacePath}`, 'header cwd is the canonical workspace path')
      assert.deepEqual(world.calls.attaches, [value.sessionId], 'attachSession ran for the new session')
      assert.equal(world.members.has(value.sessionId), true, 'the session is a workspace member')
      assert.equal(world.calls.host.length, 0, 'the host create path is not used when the identity path works')
      // setup composition: model selection installed + the resolved preset mounted
      assert.equal(world.calls.setups.length, 1, 'the setup callback was composed and runnable')
      assert.deepEqual(world.calls.mounts.map(mount => mount.id), ['rdd-dev'], 'setup mounts the resolved preset')
      assert.equal(world.lineage.list()[value.sessionId]?.root, 'session-child-a',
        'the hover-tag link names the same session as the header')
      assert.equal(world.calls.warns.length, 0, 'no degradation on the identity branch')
    }

    // ② degraded branch: the identity create is rejected → the host create takes
    //    over under the SAME minted identity (so the requirement link stays real).
    {
      const world = makeWorld({ rejectParent: true })
      const server = await startServer(world)
      const body = await rpc(server, 'session.create', {
        workspaceId: 'ws-1', agentPreset: 'rdd-dev', parentSessionId: 'session-child-a',
      })
      assert.equal(body.result.ok, true, 'a rejected identity create degrades instead of failing the handoff')
      assert.deepEqual(Object.keys(body.result.value).sort(), ['agentPreset', 'parentSessionDropped', 'sessionId'],
        'degraded branch answers the host shape plus the dropped-parent echo')
      assert.ok(body.result.value.parentSessionDropped.startsWith('degraded: ') && body.result.value.parentSessionDropped.includes('agents.create failed'),
        'echo: the degraded create names why the parent did not take effect')
      assert.equal('parentSessionId' in body.result.value, false, 'echo: no accepted parent when the link degraded')
      assert.equal(world.calls.agents.length, 2, 'identity attempt first, then the host path through the registry')
      assert.equal(world.calls.host.length, 1, 'the host create path took over')
      assert.equal(world.calls.host[0].workspaceId, 'ws-1')
      assert.equal('parentSession' in world.calls.host[0], false, 'the host request carries no parent (it cannot)')
      assert.equal(world.calls.host[0].sessionId, body.result.value.sessionId,
        'the host create reuses the minted identity')
      assert.equal(world.calls.warns.length, 1, 'exactly one degradation log line')
      assert.ok(world.calls.warns[0].includes('degraded') && world.calls.warns[0].includes('agents.create failed'),
        'the log names the degradation and its cause')
      assert.equal(world.calls.attaches.at(-1), body.result.value.sessionId, 'the degraded session still attaches')
      assert.equal(world.lineage.list()[body.result.value.sessionId]?.root, 'session-child-a',
        'the requirement link survives the degradation (hover tag keeps working)')
    }

    // ③ no-parent branch: byte-identical to the pre-change path — the host
    //    create handles it, nothing is recorded, no requirement identity exists.
    {
      const world = makeWorld()
      const server = await startServer(world)
      const body = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev' })
      assert.equal(body.result.ok, true, 'a no-parent create succeeds')
      assert.deepEqual(Object.keys(body.result.value).sort(), ['agentPreset', 'sessionId'],
        'no-parent branch answers the same shape')
      assert.equal(world.calls.host.length, 1, 'the host create path handles the request')
      // the fixture's host path composes through the same registry entry the
      // real host uses; what must never appear is a lineage identity.
      assert.ok(world.calls.agents.every(call => call.meta.parentSession === undefined),
        'the plugin never takes the identity branch without a parent')
      assert.equal(world.lineage.list()[body.result.value.sessionId], undefined, 'no requirement link recorded')
      assert.equal(world.calls.warns.length, 0, 'no degradation log')
    }

    // ④ equivalence nail (design R1): the same request through the new path and
    //    through `sessionController.create` lands on the same durable facts.
    {
      // both worlds own the SAME project directory — that is what makes the two
      // headers comparable at all (the reference must lease one workspace).
      const sharedPath = join(fixtureRoot, 'ws-shared')
      const pluginWorld = makeWorld({ workspacePath: sharedPath })
      const server = await startServer(pluginWorld)
      const request = { workspaceId: 'ws-1', agentPreset: 'rdd-dev' }
      const body = await rpc(server, 'session.create', { ...request, parentSessionId: 'session-child-a' })
      assert.equal(body.result.ok, true, 'nail: identity create succeeds')
      const pluginSessionId = body.result.value.sessionId
      const pluginHeader = pluginWorld.headers.get(pluginSessionId)

      // the reference run: a fresh world so no state is shared between the two
      const hostWorld = makeWorld({ workspacePath: sharedPath })
      const reference = await hostWorld.services.sessionController.create(request)
      const hostHeader = hostWorld.headers.get(reference.sessionId)

      assert.equal(pluginHeader.cwd, hostHeader.cwd, 'nail: header cwd matches the host create')
      assert.equal(pluginHeader.agentPreset, hostHeader.agentPreset, 'nail: header agentPreset matches')
      assert.equal(pluginWorld.members.has(pluginSessionId), hostWorld.members.has(reference.sessionId),
        'nail: workspace membership matches')
      assert.equal(pluginHeader.cwd, `canonical:${pluginWorld.workspacePath}`,
        'nail: cwd is canonicalized, not passed through raw')
      assert.equal(pluginHeader.parentSession, 'session-child-a',
        "nail: the plugin path carries the engine's parent verbatim")
      assert.equal(hostHeader.parentSession, undefined,
        'nail: the host path cannot carry it — the single declared difference')
      // the model route travels the same way (live getters over the default model)
      const options = pluginWorld.calls.agents[0].agentOptions
      assert.deepEqual(
        { provider: options.provider, model: options.model, reasoningEffort: options.reasoningEffort },
        { provider: 'provider-x', model: 'model-y', reasoningEffort: 'high' },
        'nail: agentOptions are live getters over the default model selection',
      )
    }

    // ⑤ parent outside the workspace member set: the host's `nestByParent` would
    //    land the row top-level, so the echo names the drop (the header still
    //    records the engine's parent verbatim — the link exists, the render
    //    cannot honour it). Never a failure: grouping is display-layer.
    {
      const world = makeWorld()
      const server = await startServer(world)
      const body = await rpc(server, 'session.create', {
        workspaceId: 'ws-1', agentPreset: 'rdd-dev', parentSessionId: 'session-outsider',
      })
      assert.equal(body.result.ok, true, '⑤ an out-of-workspace parent never fails the handoff')
      const value = body.result.value
      assert.equal(value.parentSessionDropped, 'parent-not-in-workspace', '⑤ echo: the host will not nest this parent')
      assert.equal('parentSessionId' in value, false, '⑤ echo: no accepted-parent claim when the host drops it')
      assert.equal(world.calls.agents[0].meta.parentSession, 'session-outsider',
        '⑤ the header still records the engine parent verbatim')
      assert.equal(world.members.has(value.sessionId), true, '⑤ the session is still a workspace member')
      assert.equal(world.lineage.list()[value.sessionId]?.root, 'session-outsider', '⑤ the hover link still records')
    }

    // ⑥ degraded create: the link cannot ride the header, but it is still
    //    recorded in the plugin store, so the hover tag survives the degrade.
    {
      const world = makeWorld({ rejectParent: true })
      const server = await startServer(world)
      const body = await rpc(server, 'session.create', {
        workspaceId: 'ws-1', agentPreset: 'rdd-dev', parentSessionId: 'session-child-a',
      })
      assert.equal(body.result.ok, true, '⑥ a degraded create still succeeds')
      const value = body.result.value
      assert.equal(value.parentSessionDropped, 'degraded: agents.create failed: registry rejected the lineage meta',
        '⑥ echo: the degraded create names the cause')
      assert.equal('parentSessionId' in value, false, '⑥ echo: no accepted-parent claim after a degrade')
      assert.equal(world.lineage.list()[value.sessionId]?.root, 'session-child-a',
        '⑥ the hover link still records after the degradation')
    }

    // =====================================================================
    // 2m. preset-default-model: modelPolicy "preset-config" pins the Session
    // =====================================================================
    // Only the engine's marker turns the policy on. The fixture's catalog
    // serves provider 'deepseek' (effort 'ultra' unsupported) and rejects every
    // other provider. The user-level file is injected through
    // `serveRddApi(..., { presetModelsFile })` (the Config override) so the
    // operator's real ~/.rdd file never leaks into the run; the project-level
    // file is read from the workspace path, exactly as production does.
    const writeUser = (world, mapping) => {
      const file = join(fixtureRoot, `user-preset-models-${++seq}.json`)
      writeFileSync(file, JSON.stringify(mapping))
      return file
    }
    const writeProject = (world, mapping) => {
      mkdirSync(join(world.workspacePath, '.rdd'), { recursive: true })
      writeFileSync(join(world.workspacePath, '.rdd', 'preset-models.json'), typeof mapping === 'string' ? mapping : JSON.stringify(mapping))
    }
    const create = (server, payload) => rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev', ...payload })

    // ① pinned, no parent: the host create has no model parameter, so the
    //    plugin path is taken; the route is static agentOptions AND recorded
    //    through agent.model.select inside setup; the echo names it all.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'high' } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(body.result.ok, true, '① pinned no-parent create succeeds')
      const value = body.result.value
      assert.deepEqual(Object.keys(value).sort(), ['agentPreset', 'modelResolution', 'sessionId'],
        '① policy-marked value carries modelResolution (and nothing else new)')
      assert.ok(value.sessionId.startsWith('session-'), '① the plugin mints the identity (host path cannot pin)')
      assert.equal(world.calls.host.length, 0, '① the host create path is never used when a model is pinned')
      const call = world.calls.agents[0]
      assert.equal('parentSession' in call.meta, false, '① no parent → no parentSession in the header')
      assert.deepEqual(call.agentOptions, { provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'high' },
        '① agentOptions are the pinned route as plain values (not live getters over the default)')
      assert.deepEqual(world.calls.selections, [{ provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'high' }],
        '① setup recorded the same route through agent.model.select (durable model/selection, before publication)')
      assert.deepEqual(world.calls.mounts.map(mount => mount.id), ['rdd-dev'], '① the preset still mounts in setup')
      assert.equal(world.lineage.list()[value.sessionId], undefined, '① no requirement link recorded (no parent)')
      assert.deepEqual(value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'pinned',
        provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'high',
        via: 'primary', source: 'user', sourcePath: userFile,
      }, '① echo: pinned on the primary from the user-level file')
      assert.equal('warnings' in value, false, '① no warnings key when the files are clean')
      assert.deepEqual(world.calls.defaultSaves, [], '① the deployment default is never saved')
      assert.equal(world.services.agentDefaultModel.currentSelection().model, 'model-y', '① the deployment default is unchanged')
      assert.deepEqual(world.calls.attaches, [value.sessionId], '① the pinned session still attaches to the workspace')
      assert.equal(world.calls.warns.length, 0, '① no degradation')
    }

    // ② pinned WITH a parent: lineage identity and the model ride the same path.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-flash' } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config', parentSessionId: 'session-child-a' })
      assert.equal(body.result.ok, true, '② pinned + parent create succeeds')
      const call = world.calls.agents[0]
      assert.equal(call.meta.parentSession, 'session-child-a', '② header keeps the requirement parent verbatim')
      assert.deepEqual(call.agentOptions, { provider: 'deepseek', model: 'v4-flash' }, '② and the pinned route')
      assert.equal(world.calls.selections.length, 1, '② one model selection recorded')
      assert.equal(world.lineage.list()[body.result.value.sessionId]?.root, 'session-child-a', '② requirement link recorded as before')
      assert.equal(body.result.value.modelResolution.outcome, 'pinned', '② echo outcome pinned')
    }

    // ③ unconfigured: the host create is byte-identical to the pre-feature
    //    path; the echo says "unconfigured" and nothing is pinned.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-qa': { provider: 'deepseek', model: 'v4-flash' } }) // another preset
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(body.result.ok, true, '③ unconfigured create succeeds')
      assert.equal(world.calls.host.length, 1, '③ the host create path handles it')
      assert.equal(world.calls.agents.length, 1, '③ exactly one creation (no plugin attempt)')
      assert.equal(world.calls.selections.length, 0, '③ nothing recorded through agent.model.select')
      const options = world.calls.agents[0].agentOptions
      assert.deepEqual({ provider: options.provider, model: options.model }, { provider: 'provider-x', model: 'model-y' },
        '③ agentOptions follow the deployment default (live getters, unchanged)')
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'unconfigured',
      }, '③ echo: unconfigured (no file named)')
      assert.equal(world.calls.probes.length, 0, '③ the catalog is not consulted')
    }

    // ④ explicit "default" at the project level cancels a user mapping.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-flash' } })
      writeProject(world, { 'rdd-dev': 'default' })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(body.result.ok, true, '④ explicit default create succeeds')
      assert.equal(world.calls.host.length, 1, '④ host path (nothing to pin)')
      assert.equal(world.calls.selections.length, 0, '④ nothing pinned')
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'default',
        source: 'project', sourcePath: join(world.workspacePath, '.rdd', 'preset-models.json'),
      }, '④ echo: default, attributed to the project-level file')
    }

    // ⑤ project over user (whole entry) + the project file is read from the
    //    workspace path; primary rejected → pinned on the fallback.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-pro', reasoningEffort: 'high' } })
      writeProject(world, { 'rdd-dev': { provider: 'dead', model: 'gone', fallback: { provider: 'deepseek', model: 'v4-flash' } } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(body.result.ok, true, '⑤ fallback-pinned create succeeds')
      assert.deepEqual(world.calls.probes.map(probe => probe.provider), ['dead', 'deepseek'],
        '⑤ the catalog saw the project primary first, then the project fallback (the user entry is replaced whole)')
      assert.deepEqual(world.calls.agents[0].agentOptions, { provider: 'deepseek', model: 'v4-flash' },
        '⑤ pinned on the fallback (no effort inherited from anywhere)')
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'pinned',
        provider: 'deepseek', model: 'v4-flash', via: 'fallback',
        primaryProvider: 'dead', primaryModel: 'gone',
        source: 'project', sourcePath: join(world.workspacePath, '.rdd', 'preset-models.json'),
      }, '⑤ echo names the fallback, the rejected primary, and the project file')
    }

    // ⑥ both rejected: a business error BEFORE anything is created — no
    //    session, no host fallback, no pointer target; the message is actionable.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'dead', model: 'a', fallback: { provider: 'dead', model: 'b' } } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config', parentSessionId: 'session-child-a' })
      assert.equal(body.result.ok, false, '⑥ both rejected fails the create')
      assert.equal(body.result.error.code, 'preset-model-unavailable', '⑥ under its own code')
      const message = body.result.error.message
      assert.ok(message.includes('"rdd-dev"') && message.includes(userFile)
        && message.includes('provider "dead" model "a"') && message.includes('provider "dead" model "b"')
        && message.includes('No session was created') && message.includes('"default"') && message.includes('"fallback"') && message.includes('rdd_models'),
      '⑥ the error names preset, source path, both routes, and the three fixes')
      assert.equal(body.result.error.details.preset, 'rdd-dev', '⑥ structured details ride along')
      assert.equal(world.calls.agents.length, 0, '⑥ nothing reached the agent registry')
      assert.equal(world.calls.host.length, 0, '⑥ the host create path is not used either (no silent default)')
      assert.equal(world.calls.attaches.length, 0, '⑥ nothing attached')
      assert.deepEqual(Object.keys(world.lineage.list()), ['session-child-a'],
        '⑥ no lineage link recorded (only the fixture\'s pre-seeded entry remains)')
    }

    // ⑦ malformed project file: fail loud before anything is created.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, {})
      writeProject(world, '{ this is not json')
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(body.result.ok, false, '⑦ malformed file fails the create')
      assert.equal(body.result.error.code, 'preset-models-invalid', '⑦ under preset-models-invalid')
      assert.ok(body.result.error.message.includes(join(world.workspacePath, '.rdd', 'preset-models.json')),
        '⑦ the error quotes the offending absolute path')
      assert.equal(world.calls.agents.length + world.calls.host.length, 0, '⑦ nothing created')
    }

    // ⑧ pinned + a branch that used to degrade to the host create (here: the
    //    registry rejects the lineage meta): with a model at stake the
    //    degradation is forbidden — the call fails and the host path is never
    //    taken, because that path would run the deployment default (R5).
    {
      const world = makeWorld({ invokeSetup: true, rejectParent: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-flash' } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config', parentSessionId: 'session-child-a' })
      assert.equal(body.result.ok, false, '⑧ a pinned create does not degrade')
      assert.equal(body.result.error.code, 'preset-model-pin-failed', '⑧ under preset-model-pin-failed')
      assert.ok(body.result.error.message.includes('NO session was created') && body.result.error.message.includes('registry rejected'),
        '⑧ the error states nothing was created and names the cause')
      assert.equal(world.calls.host.length, 0, '⑧ the host create (which would drop the model) is never used')
      assert.equal(world.calls.attaches.length, 0, '⑧ nothing attached')
      assert.equal(world.calls.warns.length, 0, '⑧ no degradation log (this is a failure, not a degrade)')
      // the same request WITHOUT the marker still degrades as before (regression)
      const plain = makeWorld({ rejectParent: true })
      const plainServer = await startServer(plain)
      const plainBody = await create(plainServer, { parentSessionId: 'session-child-a' })
      assert.equal(plainBody.result.ok, true, '⑧ unmarked request keeps the degraded path')
      assert.equal(plain.calls.host.length, 1, '⑧ (unmarked) host create took over')
    }

    // ⑨ no marker → no modelResolution even when a mapping exists: the GUI's
    //    manual New Session path (which never reaches this surface) and every
    //    pre-feature caller see exactly the old value.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-flash' } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, {})
      assert.deepEqual(Object.keys(body.result.value).sort(), ['agentPreset', 'sessionId'], '⑨ unmarked value is the pre-feature shape')
      assert.equal(world.calls.host.length, 1, '⑨ unmarked request takes the host path')
      assert.equal(world.calls.selections.length, 0, '⑨ nothing pinned')
      assert.equal(world.calls.probes.length, 0, '⑨ the catalog is not consulted')
    }

    // ⑩ an unknown policy value is refused (never guessed).
    {
      const world = makeWorld()
      const server = await startServer(world)
      const body = await create(server, { modelPolicy: 'preset-config-typo' })
      assert.equal(body.result.ok, false, '⑩ unknown modelPolicy fails')
      assert.equal(body.result.error.code, 'internal', '⑩ as a request error')
      assert.equal(world.calls.agents.length + world.calls.host.length, 0, '⑩ nothing created')
    }

    // ⑪ ignorable content surfaces as warnings on the echo.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, { 'rdd-dev': { provider: 'deepseek', model: 'v4-flash' }, 'rdd-typo': { provider: 'x', model: 'y' } })
      const server = await startServer(world, { presetModelsFile: userFile })
      const body = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(body.result.ok, true, '⑪ warnings never block')
      assert.equal(body.result.value.modelResolution.outcome, 'pinned', '⑪ the real entry still pins')
      assert.equal(body.result.value.warnings.length, 1, '⑪ one warning')
      assert.ok(body.result.value.warnings[0].includes(userFile) && body.result.value.warnings[0].includes('"rdd-typo"'),
        '⑪ the warning names the file and the ignored preset id')
    }

    // ⑫ effort the catalog rejects = unavailable → explicit fallback wins;
    //     without one, fail.
    {
      const world = makeWorld({ invokeSetup: true })
      const userFile = writeUser(world, {
        'rdd-dev': { provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'ultra', fallback: { provider: 'deepseek', model: 'v4-pro' } },
        'rdd-qa': { provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'ultra' },
      })
      const server = await startServer(world, { presetModelsFile: userFile })
      const dev = await create(server, { modelPolicy: 'preset-config' })
      assert.equal(dev.result.value.modelResolution.via, 'fallback', '⑫ unsupported effort on the primary → fallback')
      assert.equal(dev.result.value.modelResolution.reasoningEffort, undefined, '⑫ the fallback carries no effort')
      const qa = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-qa', modelPolicy: 'preset-config' })
      assert.equal(qa.result.ok, false, '⑫ unsupported effort without fallback fails')
      assert.ok(qa.result.error.message.includes('does not support reasoning effort'), '⑫ the catalog\'s own reason is surfaced')
    }
  } finally {
    // Close listeners before the process ends (no process.exit: let Node drain).
    await Promise.all(servers.map(server => new Promise(done => server.close(done))))
    rmSync(fixtureRoot, { recursive: true, force: true })
  }
  console.log('[smoke] session.create lineage identity (identity/degraded/no-parent/equivalence/accepted-dropped echo) OK')
  console.log('[smoke] session.create preset model policy (pin/default/unconfigured/fallback/fail-loud/no-marker) OK')
}

// --- 2n. residue cleanup: session.archive + stale blank lineage sweeper --------
// A lineage Session the engine never prompted (probe, aborted dispatch, ignored
// prompt-failed) is a BLANK workspace member, and the host's New Session adopts
// the first blank member as its next draft — filing the user's unrelated
// conversation under the requirement root with the probe's pinned title (the
// 2026-11-27 incident). The plugin cannot change the host's reuse rule, so it
// keeps the workspace free of adoptable residue: `session.archive` gives every
// caller the host's own Archive action, and the sweeper applies it to lineage
// Sessions that were never prompted AND never opened once they are stale. The
// host stamps `session/end-seed` the first time a stored Session is reopened
// (New Session adoption included) and `agent-preset/selected` when adoption
// re-composes the Agent, so a blank the user deliberately entered is marked
// and survives; a leaked probe carries neither.
{
  const { createServer } = await import('node:http')
  const { serveRddApi } = await import('../lib/rdd-api.js')
  const { BadgeStore } = await import('../lib/badges.js')
  const { LineageStore } = await import('../lib/lineage.js')
  const { StaleLineageSweeper } = await import('../lib/sweeper.js')

  const fixtureRoot = join(tmpdir(), `rdgt-smoke-sweeper-${Date.now()}`)
  mkdirSync(fixtureRoot, { recursive: true })
  let seq = 0

  /** A structured host failure the way RemoteError presents: string code + object details. */
  const remoteError = (code, message, details = {}) => Object.assign(new Error(message), { code, details })

  /**
   * One world: the lineage store seeded from `entries`, a log per session
   * (`logs`: session id -> event types; absent = the query answers not-found
   * unless `readError` names a plain failure), the archive set, and every
   * archive / observe call recorded.
   */
  const makeWorld = (options = {}) => {
    const n = ++seq
    const lineageFile = join(fixtureRoot, `lineage-${n}.json`)
    writeFileSync(lineageFile, JSON.stringify({ version: 1, sessions: options.entries ?? {} }), 'utf8')
    const lineage = new LineageStore(lineageFile)
    const badges = new BadgeStore(join(fixtureRoot, `badges-${n}.json`))
    const logs = new Map(Object.entries(options.logs ?? {}))
    const readErrors = new Map(Object.entries(options.readError ?? {}))
    const archived = new Set(options.archived ?? [])
    const calls = { archives: [], observes: [], warns: [], infos: [], disposed: 0 }
    const services = {
      sessionController: {
        create: async () => { throw new Error('not used by this block') },
        rename: async () => ({}),
        prompt: async () => ({}),
      },
      workspaceController: {
        create: async () => ({ workspace: { workspaceId: 'ws-1' } }),
        insertSessionBefore: async () => {},
        archiveSession: async (request) => {
          calls.archives.push(request)
          if (options.archiveError !== undefined) throw options.archiveError()
          archived.add(request.sessionId)
          return { archivedSessionIds: [...archived] }
        },
      },
      workspaceRegistry: { get: () => undefined, get archivedSessionIds() { return [...archived] } },
      sessionQuery: {
        observeSession: async (sessionId, observeOptions) => {
          calls.observes.push({ sessionId, observeOptions })
          // A read error is one-shot: the retry below must be able to succeed.
          const fail = readErrors.get(sessionId)
          if (fail !== undefined) { readErrors.delete(sessionId); throw fail() }
          const types = logs.get(sessionId)
          if (types === undefined) throw remoteError('SESSION_QUERY_SESSION_NOT_FOUND', `session "${sessionId}" not found`)
          return {
            events: types.map(type => ({ type })),
            [Symbol.dispose]() { calls.disposed += 1 },
          }
        },
      },
      logger: {
        info: line => calls.infos.push(line),
        warn: line => calls.warns.push(line),
      },
    }
    const ctx = { get: name => services[name], logger: services.logger }
    return { ctx, lineage, badges, calls, archived, services }
  }

  const T0 = 1_800_000_000_000
  const MIN = 60_000
  /** The exact shape of a leaked probe: setup facts + the pinned title, nothing else. */
  const PROBE = ['permission/preset', 'sandbox/mode', 'approval/policy', 'session/title']

  try {
    // ① `session.archive` is the host's Archive action through the same envelope.
    {
      const world = makeWorld()
      const server = createServer((req, res) => {
        const pathname = decodeURIComponent(new URL(req.url ?? '/', 'http://localhost').pathname)
        void serveRddApi(req, res, world.ctx, world.badges, world.lineage, pathname).catch((error) => {
          res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' })
          res.end(JSON.stringify({ error: error instanceof Error ? error.message : String(error) }))
        })
      })
      await new Promise(done => server.listen(0, '127.0.0.1', done))
      const { port } = server.address()
      const call = async (payload) => {
        const response = await fetch(`http://127.0.0.1:${port}/rdd-api/session.archive`, {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ rpcId: 'smoke-2n', method: 'session.archive', payload }),
        })
        return response.json()
      }
      const body = await call({ sessionId: 's-probe' })
      assert.equal(body.result.ok, true, '① archive succeeds')
      assert.deepEqual(body.result.value, { sessionId: 's-probe', archived: true, archivedSessionIds: ['s-probe'] },
        '① the value echoes the id and the complete archive set')
      assert.deepEqual(world.calls.archives, [{ sessionId: 's-probe' }], '① the controller saw exactly {sessionId} (no stopActivity key)')
      const stopped = await call({ sessionId: 's-running', stopActivity: true })
      assert.equal(stopped.result.ok, true, '① stopActivity is accepted')
      assert.deepEqual(world.calls.archives[1], { sessionId: 's-running', stopActivity: true }, '① stopActivity forwards verbatim')
      assert.deepEqual(stopped.result.value.archivedSessionIds, ['s-probe', 's-running'], '① the set accumulates')
      const missing = await call({})
      assert.equal(missing.result.ok, false, '① a missing sessionId is refused')
      // Same contract as every other method's required member (`requiredString`
      // throws into the generic catch): `internal`, naming the member.
      assert.equal(missing.result.error.code, 'internal', '① under the surface\'s existing required-member contract')
      assert.ok(missing.result.error.message.includes('sessionId'), '① naming the missing member')
      assert.equal(world.calls.archives.length, 2, '① nothing archived for the refused call')
      await new Promise(done => server.close(done))
    }

    // ② A host refusal keeps its stable code and details instead of `internal`.
    {
      const world = makeWorld({ archiveError: () => remoteError('workspace/session-active', 'still running', { activity: ['turn'] }) })
      const server = createServer((req, res) => {
        void serveRddApi(req, res, world.ctx, world.badges, world.lineage, '/rdd-api/session.archive').catch(() => {
          res.writeHead(500); res.end('{}')
        })
      })
      await new Promise(done => server.listen(0, '127.0.0.1', done))
      const { port } = server.address()
      const response = await fetch(`http://127.0.0.1:${port}/rdd-api/session.archive`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ method: 'session.archive', payload: { sessionId: 's-running' } }),
      })
      const body = await response.json()
      assert.equal(body.result.ok, false, '② the refusal surfaces')
      assert.equal(body.result.error.code, 'workspace/session-active', '② under the host code')
      assert.deepEqual(body.result.error.details, { activity: ['turn'] }, '② with the host details')
      await new Promise(done => server.close(done))
    }

    // ③ A plain controller failure (no code) stays `internal` — the passthrough
    //    is structural, not "every error has a code now".
    {
      const world = makeWorld({ archiveError: () => new Error('disk on fire') })
      const server = createServer((req, res) => {
        void serveRddApi(req, res, world.ctx, world.badges, world.lineage, '/rdd-api/session.archive').catch(() => {
          res.writeHead(500); res.end('{}')
        })
      })
      await new Promise(done => server.listen(0, '127.0.0.1', done))
      const { port } = server.address()
      const response = await fetch(`http://127.0.0.1:${port}/rdd-api/session.archive`, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({ method: 'session.archive', payload: { sessionId: 's-x' } }),
      })
      const body = await response.json()
      assert.equal(body.result.error.code, 'internal', '③ a plain failure is still internal')
      assert.equal(body.result.error.message, 'disk on fire', '③ with its message')
      await new Promise(done => server.close(done))
    }

    // ④ The verdict matrix: one sweep at T0+31min over a store seeded at T0.
    {
      const world = makeWorld({
        entries: {
          's-prompted': { root: 'r', at: T0 },
          's-adopted': { root: 'r', at: T0 },
          's-preset-switched': { root: 'r', at: T0 },
          's-probe': { root: 'r', at: T0 },
          's-young': { root: 'r', at: T0 + 26 * MIN },
          's-archived-row': { root: 'r', at: T0 },
          's-missing': { root: 'r', at: T0 },
          's-read-error': { root: 'r', at: T0 },
        },
        logs: {
          's-prompted': [...PROBE, 'turn/start', 'step/start'],
          's-adopted': [...PROBE, 'session/end-seed'],
          's-preset-switched': [...PROBE, 'agent-preset/selected'],
          's-probe': PROBE,
          's-young': PROBE,
          's-read-error': PROBE,
        },
        archived: ['s-archived-row'],
        readError: { 's-read-error': () => new Error('EIO: disk hiccup') },
      })
      const sweeper = new StaleLineageSweeper(world.ctx, world.lineage, 30)
      assert.equal(sweeper.enabled, true, '④ a positive threshold arms the sweeper')
      const report = await sweeper.sweepOnce(T0 + 31 * MIN)
      assert.deepEqual(report.archived, ['s-probe'], '④ exactly the stale never-touched blank is archived')
      assert.deepEqual(world.calls.archives, [{ sessionId: 's-probe' }], '④ through the plain archive request')
      assert.ok(world.calls.observes.every(call => call.observeOptions?.projectionMode === 'none'),
        '④ every read skips projection work')
      assert.equal(world.calls.disposed, 4, '④ every successful observation (prompted/adopted/switched/probe) is disposed exactly once')
      assert.ok(!world.calls.observes.some(call => call.sessionId === 's-archived-row'), '④ an archived row is not even read')
      assert.equal(world.calls.observes.filter(call => call.sessionId === 's-young').length, 0, '④ a young record is not read yet')
      assert.equal(world.calls.warns.length, 1, '④ only the read error warns')
      assert.ok(world.calls.warns[0].includes('s-read-error') && world.calls.warns[0].includes('EIO'), '④ naming the session and the cause')
      assert.equal(world.calls.infos.length, 1, '④ one archive line')
      assert.ok(world.calls.infos[0].includes('s-probe') && world.calls.infos[0].includes('31 min'), '④ naming the session and its age')
      assert.deepEqual([...world.archived].sort(), ['s-archived-row', 's-probe'], '④ the archive set grew by exactly one')

      // second sweep at the same instant: every judged row is settled and the
      // young row is still young; only the failed read retries, succeeds now
      // (the error was one-shot) and turns out to be a stale blank probe.
      world.calls.observes.length = 0
      const again = await sweeper.sweepOnce(T0 + 31 * MIN)
      assert.deepEqual(world.calls.observes.map(call => call.sessionId), ['s-read-error'], '④ only the failed read retries')
      assert.deepEqual(again.archived, ['s-read-error'], '④ the retried read is judged on this sweep')

      // the young row comes of age.
      const later = await sweeper.sweepOnce(T0 + 60 * MIN)
      assert.deepEqual(later.archived, ['s-young'], '④ age alone unlocks the remaining blank')
      assert.deepEqual([...world.archived].sort(), ['s-archived-row', 's-probe', 's-read-error', 's-young'], '④ the final archive set')
    }

    // ⑤ Refusals are final, plain failures retry: a host that answers
    //    `workspace/session-active` settles the row (no retry storm); a bare
    //    error leaves it for the next sweep.
    {
      const refused = makeWorld({
        entries: { 's-a': { root: 'r', at: T0 } },
        logs: { 's-a': PROBE },
        archiveError: () => remoteError('workspace/session-active', 'still running', { activity: ['turn'] }),
      })
      const sweeper = new StaleLineageSweeper(refused.ctx, refused.lineage, 30)
      assert.deepEqual((await sweeper.sweepOnce(T0 + 31 * MIN)).archived, [], '⑤ a refused archive reports nothing')
      assert.equal(refused.calls.warns.length, 1, '⑤ warned once')
      assert.ok(refused.calls.warns[0].includes('workspace/session-active'), '⑤ with the host code')
      await sweeper.sweepOnce(T0 + 32 * MIN)
      assert.equal(refused.calls.archives.length, 1, '⑤ a refusal is final: no retry')

      const broken = makeWorld({
        entries: { 's-b': { root: 'r', at: T0 } },
        logs: { 's-b': PROBE },
        archiveError: () => new Error('disk on fire'),
      })
      const retrying = new StaleLineageSweeper(broken.ctx, broken.lineage, 30)
      await retrying.sweepOnce(T0 + 31 * MIN)
      await retrying.sweepOnce(T0 + 32 * MIN)
      assert.equal(broken.calls.archives.length, 2, '⑤ a plain failure retries on the next sweep')
    }

    // ⑥ A non-positive threshold disables: no timer, no reads, no archives.
    {
      const world = makeWorld({ entries: { 's-c': { root: 'r', at: T0 } }, logs: { 's-c': PROBE } })
      const sweeper = new StaleLineageSweeper(world.ctx, world.lineage, 0)
      assert.equal(sweeper.enabled, false, '⑥ disabled')
      sweeper.start()
      sweeper.stop()
      assert.deepEqual((await sweeper.sweepOnce(T0 + 60 * MIN)).archived, [], '⑥ a disabled sweep is a no-op')
      assert.equal(world.calls.observes.length, 0, '⑥ nothing read')
      assert.equal(world.calls.archives.length, 0, '⑥ nothing archived')
    }

    // ⑦ Without the host services the sweeper degrades to a no-op with one warning.
    {
      const world = makeWorld({ entries: { 's-d': { root: 'r', at: T0 } }, logs: { 's-d': PROBE } })
      const partial = { get: name => (name === 'sessionQuery' ? undefined : world.services[name]), logger: world.services.logger }
      const sweeper = new StaleLineageSweeper(partial, world.lineage, 30)
      assert.deepEqual((await sweeper.sweepOnce(T0 + 60 * MIN)).archived, [], '⑦ nothing archived without the query')
      assert.equal(world.calls.warns.length, 1, '⑦ one warning')
      assert.ok(world.calls.warns[0].includes('sweeper disabled'), '⑦ naming the degradation')
    }
  } finally {
    rmSync(fixtureRoot, { recursive: true, force: true })
  }
  console.log('[smoke] session.archive (host action, code passthrough, plain failure stays internal) OK')
  console.log('[smoke] stale blank lineage sweeper (verdict matrix, settle-once, refusal final, retry plain, disabled) OK')
}

// --- 3. engine regression: sidecars on the real CLI ---------------------------
// Runs the patched engine scripts in a temp fixture. Skipped when the ambient
// sandbox forbids spawning a capturing subprocess (EPERM on piped stdio) — the
// same regression then runs from the harness shell instead.
{
  let cliAllowed = true
  try {
    // repo root from THIS FILE's location (tests/ -> plugin dir -> checkout
    // root), never process.cwd() — the harness runs smoke from varying cwds
    // and a cwd-relative 'rdd-engine' silently resolves to a nonexistent path
    // under the plugin dir (previously masked by the EPERM skip).
    const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', '..')
    const engineScripts = join(repoRoot, 'rdd-engine', 'scripts')
    if (!existsSync(join(engineScripts, 'goal-tree.ps1'))) {
      console.log('[smoke] engine sidecar regression SKIPPED (no rdd-engine checkout alongside the plugin) — run from the harness shell')
    } else {
    const tmpRepo = join(tmpdir(), `rdgt-smoke-cli-${Date.now()}`)
    mkdirSync(tmpRepo, { recursive: true })
    // goal-tree.ps1 resolves its repo root via `git rev-parse` from cwd — the
    // temp fixture must be its own (freshly initialized) git repo, otherwise
    // the CLI dies with "not a git repository" before any sidecar is written
    execFileSync('git', ['init', '--quiet', tmpRepo], { stdio: 'ignore' })
    const runCli = (script, args, env) => {
      try {
        return JSON.parse(execFileSync('powershell.exe', [
          '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', join(engineScripts, script),
          ...args,
        ], { cwd: tmpRepo, encoding: 'utf8', env: { ...process.env, ...env } }))
      } catch (error) {
        if (error !== null && typeof error === 'object' && error.code === 'EPERM') {
          cliAllowed = false
          return { success: false }
        }
        throw error
      }
    }

    // start without DSH_SESSION_ID -> planner.json records null
    const started = runCli('goal-tree.ps1', [
      '-Command', 'start', '-RunId', 'smoke-run', '-Goal', 'smoke goal',
      '-RefRoots', '.', '-CreatedBy', 'smoke',
    ], { DSH_SESSION_ID: '' })
    assert.equal(started.success, true)
    const plannerBare = JSON.parse(readFileSync(join(tmpRepo, '.rdd', 'goal-trees', 'smoke-run', 'state', 'planner.json'), 'utf8'))
    assert.equal(plannerBare.dsh_session_id, null, 'planner sidecar null outside dsh')

    // round + claim with a DSH session id -> claims sidecar carries it
    assert.equal(runCli('goal-tree.ps1', ['-Command', 'round-start', '-RunId', 'smoke-run']).success, true)
    const claimed = runCli('goal-tree-leaf.ps1', [
      '-Command', 'claim', '-RunId', 'smoke-run', '-NodeId', 'n1', '-Worker', 'smoke-worker',
    ], { DSH_SESSION_ID: 'session-smoke-worker' })
    assert.equal(claimed.success, true)
    const claimSidecar = JSON.parse(readFileSync(join(tmpRepo, '.rdd', 'goal-trees', 'smoke-run', 'state', 'claims', 'n1.json'), 'utf8'))
    assert.equal(claimSidecar.node_id, 'n1')
    assert.equal(claimSidecar.worker, 'smoke-worker')
    assert.equal(claimSidecar.dsh_session_id, 'session-smoke-worker', 'claims sidecar binds the dsh session')

    // the join surfaces through the aggregate
    const { runs } = await aggregateGoalTrees(join(tmpRepo, '.rdd', 'goal-trees'))
    const smoke = runs.find(run => run.runId === 'smoke-run')
    assert.equal(smoke.plannerSessionId, null)
    assert.equal(smoke.nodes.find(node => node.id === 'n1')?.claimSessionId, 'session-smoke-worker')

    rmSync(tmpRepo, { recursive: true, force: true })
    console.log('[smoke] engine sidecar regression OK')
    }
  } catch (skip) {
    if (!cliAllowed) {
      console.log('[smoke] engine sidecar regression SKIPPED (sandbox forbids capturing subprocesses) — run from the harness shell')
    } else {
      throw skip
    }
  }
}

// --- 4. client bundle format --------------------------------------------------
{
  const src = readFileSync(new URL('../lib/client.js', import.meta.url), 'utf8')
  assert.ok(src.startsWith('window.__ModuleLoader__.load({'), 'client bundle is a loader registration')
  assert.ok(src.includes('"@coderrdd/dsh-rdd-goal-tree"'), 'registration carries the package id')

  let captured = null
  const fakeWindow = { __ModuleLoader__: { load: registration => { captured = registration } } }
  new Function('window', src)(fakeWindow)
  assert.ok(captured !== null, 'registration captured')
  assert.equal(captured.id, '@coderrdd/dsh-rdd-goal-tree')

  const stubs = {
    'react': { useEffect: () => {}, useState: () => [undefined, () => {}] },
    'react/jsx-runtime': { jsx: () => null, jsxs: () => null, Fragment: 'Fragment' },
    '@deepseek-ai/dsh-client-ui-primitives': {
      IconGoalOutlineRegular: () => null,
      IconChevronDownOutlineRegular: () => null,
      IconChevronUpOutlineRegular: () => null,
    },
  }
  const face = captured.factory(spec => {
    if (!(spec in stubs)) throw new Error(`unexpected runtime require: ${spec} (must be a baseline module)`)
    return stubs[spec]
  })
  assert.equal(typeof face.apply, 'function', 'exports.apply')
  assert.ok(
    Array.isArray(face.inject) && face.inject.includes('slots') && face.inject.includes('locale') && face.inject.includes('sidebarRight'),
    'exports.inject (slots + locale + sidebarRight for the doc opener)',
  )
  assert.equal(typeof face.GoalTreeBar, 'function', 'exports.GoalTreeBar')
  assert.equal(typeof face.WorkerNodeBar, 'function', 'exports.WorkerNodeBar')
  assert.equal(typeof face.GoalTreeDock, 'function', 'exports.GoalTreeDock')
  // the shipped renderer guard: the outline must derive nesting from parent
  // links, not from the wire order (the n8-under-n7 panel regression)
  assert.equal(typeof face.orderOutlineNodes, 'function', 'exports.orderOutlineNodes')
  const graftOrderList = [
    { id: 'n1', parent: null },
    { id: 'n2', parent: 'n1' },
    { id: 'n3', parent: 'n1' },
    { id: 'n4', parent: 'n1' },
    { id: 'n5', parent: 'n1' },
    { id: 'n6', parent: 'n1' },
    { id: 'n7', parent: 'n1' },
    { id: 'n8', parent: 'n2' },
    { id: 'n9', parent: 'n8' },
  ]
  assert.deepEqual(
    face.orderOutlineNodes(graftOrderList).map(node => node.id),
    ['n1', 'n2', 'n8', 'n9', 'n3', 'n4', 'n5', 'n6', 'n7'],
    'client outline order is DFS pre-order regardless of wire order',
  )
  // the dock routes through the gating table, and the picker ships inlined in
  // the bundle (its relative require intercepted — no non-baseline require)
  assert.ok(src.includes('pickGoalTreeView'), 'bundle carries the gating table call')
  assert.ok(src.includes('./view-picker.js'), 'bundle intercepts the picker require')
  // role-label fallback carriage: the resolver is an inlined dependency-free
  // sibling and the bundle intercepts its require. R8 guard: `roleLabel` has
  // exactly ONE call site (BridgeSlot), so container rows — which render the
  // ◎/▤ glyphs — never route through the role chip; the seed projection keeps
  // role alongside the host payload (both sides of the float stay in step).
  assert.ok(src.includes('roleLabelOf'), 'bundle carries the duty → role resolver')
  assert.ok(src.includes('./role-label.js'), 'bundle intercepts the role-label require')
  assert.equal((src.match(/roleLabel\(/g) ?? []).length, 2, 'R8 guard: roleLabel is defined once and called exactly once')
  const roleLabelCallIndex = src.lastIndexOf('roleLabel(')
  const roleLabelCaller = src.slice(src.lastIndexOf('\nfunction ', roleLabelCallIndex) + 1, roleLabelCallIndex)
  assert.ok(/^function BridgeSlot\b/.test(roleLabelCaller), 'R8 guard: the single roleLabel call site is BridgeSlot (containers use ◎/▤)')
  assert.ok(src.includes('role: textOrNull(node.role)'), 'the detail float seed (detailFromNode) projects role — seed and payload stay in step')
  console.log('[smoke] client bundle factory + plugin face OK')
}

// --- 2o. bridge read-only aggregation (rounds / task cards / gate records) -----
// target-tree-display-ux: the strip may READ bridge.json to group the flat
// tree into dependency rounds + task cards + stage rails + acceptance records.
// The projection is additive and read-only; a run without bridge.json keeps
// `bridge === undefined` (the client's parent-driven outline path).
{
  const tmpRoot = join(tmpdir(), `rdgt-smoke-bridge-${Date.now()}`)
  const runDir = join(tmpRoot, 'bridge-run')
  const stateDir = join(runDir, 'state')
  const archiveDir = join(tmpRoot, 'archive')
  mkdirSync(join(stateDir, 'claims'), { recursive: true })
  mkdirSync(archiveDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({
    run_id: 'bridge-run', state: 'running', goal: 'bridge aggregation', budget: { max_rounds: 4, max_nodes: 20 },
  }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: 'bridge-run', updated_at: '2026-12-07T00:00:00Z',
    nodes: [
      { id: 'n1', parent: null, title: 'goal', task: 'goal task', type: 'goal', status: 'pending', depends_on: [] },
      { id: 'n2', parent: 'n1', title: 'task one', type: 'sub', status: 'pending', depends_on: [] },
      { id: 'n3', parent: 'n2', title: 'task one', role: 'cto', duty: 'cto', status: 'done', depends_on: [] },
      { id: 'n4', parent: 'n2', title: 'task one', role: 'qa', duty: 'qa', status: 'done', depends_on: [], ledger_refs: ['L1'] },
      { id: 'n9', parent: 'n2', title: 'task one', role: 'dev', duty: 'dev', status: 'claimed', depends_on: [] },
      { id: 'n5', parent: 'n1', title: '[验收] bridge', type: 'accept', status: 'pending', depends_on: [] },
      { id: 'n6', parent: 'n5', title: '[集成/联调]', role: 'dev', status: 'done', last_verdict: 'done', ledger_refs: ['L2'], depends_on: [] },
      { id: 'n7', parent: 'n5', title: '[整体验收]', role: 'qa', status: 'done', last_verdict: 'done', ledger_refs: ['L3'], depends_on: [] },
      { id: 'n8', parent: 'n1', title: 'task two', type: 'sub', status: 'pending', depends_on: [] },
      { id: 'n10', parent: 'n8', title: 'task two', role: 'cto', duty: 'cto', status: 'pending', depends_on: [] },
    ],
  }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), `${JSON.stringify({
    entry_id: 'L1', round: 1, node_id: 'n4', role: 'qa', worker: 'QA',
    callback: { node_id: 'n4', verdict: 'done', confidence: 0.8, summary: 'QA 时机一（测试先行）', citations: [] },
  })}\n`)
  writeFileSync(join(archiveDir, 'task.json'), JSON.stringify({
    tasks: [
      { id: 1, phase: 'IMPL', lifecycle: 'active' },
      { id: 2, phase: 'DESIGN', lifecycle: 'active' },
    ],
  }))
  writeFileSync(join(runDir, 'bridge.json'), JSON.stringify({
    format_version: 2, run_id: 'bridge-run', goal_root: 'n1', archive: archiveDir,
    tasks: {
      '1': { title: 'task one', container: 'n2', dep_task_ids: [], stages: { CTO: 'n3', QA: 'n4', DEV: 'n9' } },
      '2': { title: 'task two', container: 'n8', dep_task_ids: [1], stages: { CTO: 'n10' } },
    },
    nodes: {
      n3: { task_id: 1, stage: 'CTO' }, n4: { task_id: 1, stage: 'QA' }, n9: { task_id: 1, stage: 'DEV' },
    },
    plan: { stages: [{ id: 'S1', task_ids: [1], acceptance_point: { node: null, status: 'planned' } }] },
    acceptance: { status: 'grafted', integrate_node: 'n6', accept_node: 'n7', chain_container: 'n5', conclusion: '通过' },
  }))

  const { runs } = await aggregateGoalTrees(tmpRoot, process.cwd())
  const run = runs.find(candidate => candidate.runId === 'bridge-run')
  assert.ok(run !== undefined && run.bridge !== undefined, 'bridge run carries the additive bridge view')
  const bridge = run.bridge
  assert.deepEqual(bridge.rounds.map(round => round.round), [1, 2], 'dependency rounds are topological levels')
  assert.deepEqual(bridge.rounds[1].tasks[0].unmetDepTaskIds, [1], 'task-level prerequisite is unresolved')
  const taskOne = bridge.rounds[0].tasks[0]
  assert.deepEqual(taskOne.stageNodeIds.DESIGN, ['n3', 'n4'], 'QA test-first node dates to DESIGN at task phase IMPL')
  assert.deepEqual(taskOne.stageNodeIds.IMPL, ['n9'], 'DEV slot dates to IMPL')
  assert.equal(bridge.rounds[0].gates.find(gate => gate.kind === 'accept').status, 'planned', 'planned stage gate stays planned')
  assert.equal(bridge.gates.find(gate => gate.kind === 'integrate').nodeId, 'n6', 'whole-tree integration record pointer')
  assert.equal(bridge.gates.find(gate => gate.kind === 'accept').status, 'done', 'whole-tree acceptance status comes from the node')
  assert.equal(bridge.treeContainerId, 'n5', 'accept container id projected for the structure marker')
  rmSync(tmpRoot, { recursive: true, force: true })
  console.log('[smoke] bridge rounds/stages/gates aggregation OK')
}

// --- 2p. node-detail float: ledger trail + detail projection (node-detail-float) ---
// The detail float's host half projects ONE node's complete record — the settled
// verdict TEXT (uncut), the ledger trail (report callbacks + planner audit rows
// in TRUE order), the claim session and the resolved docs — while the strip's
// own report digest keeps its 160-char / 8-chip budget byte-identical.
{
  const { DETAIL_DIGEST_CAPS, buildNodeDetailView, digestOfEntry, readNodeHistory } = await import('../lib/goaltrees.js')
  const repo = join(tmpdir(), `rdgt-smoke-ndf-${Date.now()}`)
  const runId = 'deliver-smoke-ndf'
  const rootDir = join(repo, '.rdd', 'goal-trees')
  const runDir = join(rootDir, runId)
  const stateDir = join(runDir, 'state')
  mkdirSync(join(stateDir, 'claims'), { recursive: true })
  mkdirSync(join(repo, '.rdd', 'changes', 'archive', 'smoke-ndf', 'reports'), { recursive: true })
  const settledNote = '裁定结论原文：完成节点详情浮窗宿主载荷与会话跳转接线。'
  const longVerification = 'v'.repeat(300)
  const citations = Array.from({ length: 70 }, (_unused, index) => ({ ref: `reports/c${index}.md`, locator: `L${index}` }))
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({ run_id: runId, state: 'running', budget: { max_rounds: 3, max_nodes: 10 } }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: runId, updated_at: '2026-12-08T00:00:00Z',
    nodes: [
      { id: 'n1', parent: null, type: 'goal', title: 'smoke', status: 'pending' },
      {
        id: 'n3', parent: 'n1', title: 'settled node', role: 'UX', status: 'done', claimed_by: 'DEV',
        last_verdict: 'done', last_confidence: 0.9, settled_note: settledNote,
        settled_at: '2026-12-08T00:10:00Z', ledger_refs: ['L9'],
      },
      { id: 'n5', parent: 'n1', title: 'empty node', status: 'pending' },
    ],
  }))
  writeFileSync(join(stateDir, 'claims', 'n3.json'), JSON.stringify({
    format_version: 1, run_id: runId, node_id: 'n3', worker: 'DEV', dsh_session_id: 'session-smoke-dev',
  }))
  const ledgerLines = [
    JSON.stringify({
      entry_id: 'L9', node_id: 'n3', worker: 'DEV', reported_at: '2026-12-08T00:05:00Z',
      callback: {
        verdict: 'done', confidence: 0.9, summary: '交付完成', full_report: 'reports/main.md',
        citations, extras: { verification: longVerification },
      },
    }),
    JSON.stringify({
      entry_id: 'L10', type: 'rotate', node_id: 'n3', worker: 'DEV', at: '2026-12-08T00:06:00Z',
      reason: '段耗尽', from_segment: 1, to_segment: 2, from: 'reported',
    }),
  ]
  writeFileSync(join(stateDir, 'ledger.jsonl'), `${ledgerLines.join('\n')}\n`)
  writeFileSync(join(repo, '.rdd', 'changes', 'archive', 'smoke-ndf', 'reports', 'c0.md'), 'x')

  const { runs } = await aggregateGoalTrees(rootDir, repo)
  const run = runs.find(candidate => candidate.runId === runId)
  const strip = run.nodes.find(candidate => candidate.id === 'n3')
  assert.equal(strip.settledNote, settledNote, 'node payload carries the settled verdict text')
  assert.equal(strip.report.citations.length, 8, 'strip digest keeps its 8-chip budget')
  assert.ok(strip.report.verification.length <= 160, 'strip digest keeps its 160-char verification cap')

  const rows = readNodeHistory(ledgerLines.join('\n'), 'n3')
  assert.deepEqual(rows.map(row => `${row.kind}:${row.entryId}`), ['report:L9', 'audit:L10'],
    'ledger trail keeps report and audit rows in TRUE order')
  const detailRow = await digestOfEntry(repo, join(repo, '.rdd', 'changes', 'archive', 'smoke-ndf'), rows[0].entry, 'L9', DETAIL_DIGEST_CAPS)
  assert.equal(detailRow.verification.length, 300, 'detail digest keeps the FULL verification text')
  assert.equal(detailRow.citations.length, 64, 'detail digest carries the 64-citation budget')

  const detail = await buildNodeDetailView(repo, runId, 'n3')
  assert.equal(detail.id, 'n3')
  assert.equal(detail.role, 'UX', 'detail payload carries role (the identity band duty→role fallback)')
  assert.equal(detail.duty, null, 'detail payload keeps duty null — role is the fallback source')
  assert.equal(detail.settledNote, settledNote, 'detail view carries the settled verdict text')
  assert.equal(detail.claimSessionId, 'session-smoke-dev', 'detail view carries the claim session')
  assert.deepEqual(detail.history.map(row => `${row.kind}:${row.entryId}`), ['report:L9', 'audit:L10'])
  assert.equal(detail.latest.entryId, 'L9')
  assert.equal(detail.history[1].action, 'rotate')
  assert.equal(detail.history[1].reason, '段耗尽')
  assert.equal((await buildNodeDetailView(repo, runId, 'n5')).history.length, 0, 'an empty node keeps an empty trail')
  assert.equal((await buildNodeDetailView(repo, runId, 'n5')).role, null, 'a role-less node keeps a null detail role (never a guessed role)')
  assert.equal(await buildNodeDetailView(repo, runId, 'n99'), null, 'an unknown node answers null (never an error)')
  assert.equal(await buildNodeDetailView(repo, 'no-such-run', 'n3'), null, 'an unknown run answers null')
  rmSync(repo, { recursive: true, force: true })
  console.log('[smoke] node-detail ledger trail + detail projection OK')
}

// --- 4b. node-detail float client face: address contract + tab registration ----
// The float's carriage: a node-row open goes through the Sidebar's address
// router with destination 'float' (same address = reveal, not a second panel),
// so the address contract (build/parse) is pinned here, together with the
// two-stage registration (type declared into sidebarRightTabs, body into the
// keyed sidebar.right.pane.tab seat under the SAME id).
{
  const src = readFileSync(new URL('../lib/client.js', import.meta.url), 'utf8')
  let captured = null
  const fakeWindow = { __ModuleLoader__: { load: registration => { captured = registration } } }
  new Function('window', src)(fakeWindow)
  const stubs = {
    'react': { useEffect: () => {}, useState: () => [undefined, () => {}] },
    'react/jsx-runtime': { jsx: () => null, jsxs: () => null, Fragment: 'Fragment' },
    '@deepseek-ai/dsh-client-ui-primitives': {
      IconGoalOutlineRegular: () => null,
      IconChevronDownOutlineRegular: () => null,
      IconChevronUpOutlineRegular: () => null,
    },
  }
  const face = captured.factory(spec => {
    if (!(spec in stubs)) throw new Error(`unexpected runtime require: ${spec} (must be a baseline module)`)
    return stubs[spec]
  })
  assert.equal(face.nodeDetailAddress('run-1', 'n3'), 'dsh-resource://rdd-goal-tree/node/run-1/n3')
  const address = face.nodeDetailAddress('run-1', 'n3', '节点 详情')
  assert.equal(address, 'dsh-resource://rdd-goal-tree/node/run-1/n3?title=%E8%8A%82%E7%82%B9%20%E8%AF%A6%E6%83%85')
  assert.deepEqual(face.parseNodeDetailAddress(address), { runId: 'run-1', nodeId: 'n3' })
  assert.deepEqual(face.parseNodeDetailAddress('dsh-resource://rdd-goal-tree/node/run-1/n3'), { runId: 'run-1', nodeId: 'n3' })
  assert.equal(face.parseNodeDetailAddress('dsh-resource://file/session/s1/a.md'), null, 'a foreign scheme/host is rejected')
  assert.equal(face.parseNodeDetailAddress('dsh-resource://rdd-goal-tree/node/run-1/n3/extra'), null, 'extra segments are rejected')
  assert.equal(face.parseNodeDetailAddress('dsh-resource://rdd-goal-tree/node/run-1/x3'), null, 'a non-node id is rejected')
  assert.equal(face.parseNodeDetailAddress('dsh-resource://rdd-goal-tree/node/a%2Fb/n3'), null, 'an illegal run id is rejected')
  assert.equal(face.parseNodeDetailAddress('not-an-address'), null, 'a non-URI is rejected')
  assert.equal(face.nodeDetailTitle(address), 'n3 · 节点 详情')
  assert.equal(face.nodeDetailTitle('dsh-resource://rdd-goal-tree/node/run-1/n3'), 'n3')

  // D18 float geometry: 460×600 anchored top-right (right 44 / top 64),
  // legalized like dockkit's legalFloatRect (size capped by the viewport, origin
  // clamped into the bounds so the header/resize corner stay reachable).
  assert.deepEqual(face.NODE_DETAIL_FLOAT, { width: 460, height: 600, right: 44, top: 64 })
  assert.deepEqual(face.nodeDetailRect({ width: 1440, height: 900 }), { x: 936, y: 64, width: 460, height: 600 }, 'desktop: top-right 460×600')
  assert.deepEqual(face.nodeDetailRect({ width: 1024, height: 768 }), { x: 520, y: 64, width: 460, height: 600 }, 'medium: still 460×600 at the right edge')
  assert.deepEqual(face.nodeDetailRect({ width: 400, height: 500 }), { x: 0, y: 64, width: 400, height: 436 }, 'narrow: width capped, origin pinned left')
  assert.deepEqual(face.nodeDetailRect({ width: 1440, height: 300 }), { x: 936, y: 64, width: 460, height: 236 }, 'short: height capped above the lower edge')
  assert.deepEqual(face.nodeDetailRect({ width: 300, height: 300 }), { x: 0, y: 64, width: 300, height: 236 }, 'tiny: both axes capped, origin pinned')

  // D18 single instance: ONE node-detail panel per session, content swapped in
  // place. Drives the open flow against a recording sidebar controller that
  // models the documented placement semantics (open docked, float with a rect,
  // replaceTab keeps the replaced pane + rectangle, float no-ops when floating).
  {
    const calls = []
    const tabs = []
    let expanded = false
    let minted = 0
    const nodeKind = '@coderrdr/dsh-rdd-goal-tree' // ignored placeholder
    void nodeKind
    const sidebarRight = {
      openTabs: { getSnapshot: () => tabs.map(tab => ({ sessionId: 's1', tabId: tab.tabId, kind: tab.kind, contentId: tab.contentId })) },
      mounted: { getSnapshot: () => 's1' },
      isExpanded: () => expanded,
      toggleExpanded: () => { calls.push(['toggleExpanded']); expanded = !expanded },
      openResource: (address, options = {}) => {
        calls.push(['openResource', address, options.destination ?? 'placement', options.replaceTab ?? null])
        expanded = true
        if (options.replaceTab !== undefined) {
          const at = tabs.findIndex(tab => tab.tabId === options.replaceTab)
          const previous = at >= 0 ? tabs.splice(at, 1)[0] : undefined
          minted += 1
          tabs.push({ tabId: `tab-${minted}`, kind: 'rdd-goal-tree-node', contentId: address, host: previous?.host ?? 'dock', rect: previous?.rect ?? null })
          return
        }
        const found = tabs.find(tab => tab.kind === 'rdd-goal-tree-node' && tab.contentId === address)
        if (found !== undefined) {
          if (options.destination === 'float') found.host = 'float'
          return
        }
        minted += 1
        tabs.push({ tabId: `tab-${minted}`, kind: 'rdd-goal-tree-node', contentId: address, host: options.destination === 'float' ? 'float' : 'dock', rect: null })
      },
      float: (tabId, rect) => {
        calls.push(['float', tabId, rect])
        const tab = tabs.find(candidate => candidate.tabId === tabId)
        if (tab !== undefined && tab.host === 'dock') { tab.host = 'float'; tab.rect = rect }
      },
    }
    // An unrelated file tab must be ignored by the single-instance lookup.
    tabs.push({ tabId: 'tab-file', kind: 'file', contentId: 'dsh-resource://file/session/s1/a.md', host: 'sidebar', rect: null })
    const rect = face.nodeDetailRect({ width: 1440, height: 900 })
    const detailTabs = () => tabs.filter(tab => tab.kind === 'rdd-goal-tree-node')

    face.openNodeDetail({ sidebarRight }, 'run-1', 'n3', 'A')
    assert.equal(detailTabs().length, 1, 'first open creates exactly one detail tab')
    assert.equal(detailTabs()[0].host, 'float', 'first open lands in a floating panel')
    assert.deepEqual(detailTabs()[0].rect, rect, 'first open carries the D18 rectangle')
    assert.equal(expanded, false, 'the docked step\'s column expansion is restored (it was collapsed)')
    const n3Address = face.nodeDetailAddress('run-1', 'n3', 'A')
    const firstFloat = tabs.find(tab => tab.tabId === 'tab-1')
    void n3Address
    // Simulate the user resizing the first panel: replacement must keep it.
    firstFloat.rect = { x: 700, y: 90, width: 500, height: 620 }

    face.openNodeDetail({ sidebarRight }, 'run-1', 'n4', 'B')
    assert.equal(detailTabs().length, 1, 'opening a DIFFERENT node still leaves exactly one detail tab')
    assert.ok(detailTabs()[0].contentId.includes('n4'), 'the single tab now shows node n4')
    assert.deepEqual(detailTabs()[0].rect, { x: 700, y: 90, width: 500, height: 620 }, 'in-place replacement keeps the panel rectangle')
    const replaceCall = calls.filter(call => call[0] === 'openResource' && call[3] !== null).at(-1)
    assert.equal(replaceCall[3], 'tab-1', 'the different-node open replaces the previous tab by id')

    face.openNodeDetail({ sidebarRight }, 'run-1', 'n3', 'A')
    assert.equal(detailTabs().length, 1, 'third node keeps a single tab')
    assert.ok(detailTabs()[0].contentId.includes('n3'), 'the single tab switched back to node n3')

    const before = calls.length
    face.openNodeDetail({ sidebarRight }, 'run-1', 'n3', 'A')
    const revealCalls = calls.slice(before)
    assert.equal(detailTabs().length, 1, 're-opening the same node never creates a second tab')
    assert.ok(revealCalls.some(call => call[0] === 'openResource' && call[2] === 'float' && call[3] === null), 'same-node re-open is a reveal through the float host')
    assert.equal(tabs.find(tab => tab.kind === 'file').tabId, 'tab-file', 'an unrelated tab kind is untouched')

    // No inventory (headless/unit assembly): the shipped addressed float open.
    const fallbackCalls = []
    face.openNodeDetail({ sidebarRight: { openResource: (address, options) => fallbackCalls.push([address, options]) } }, 'run-1', 'n3', 'A')
    assert.equal(fallbackCalls.length, 1)
    assert.equal(fallbackCalls[0][1].destination, 'float', 'without an inventory the addressed float open is used')
  }

  const tabTypes = []
  const slotRegistrations = []
  const ctx = {
    effect: factory => { factory(); return () => {} },
    locale: { register: () => () => {} },
    slots: {
      inject: (_name, factory) => { factory(); return () => {} },
      register: (definition, Component) => { slotRegistrations.push({ definition, Component }); return () => {} },
    },
    sidebarRightTabs: { register: definition => { tabTypes.push(definition); return () => {} } },
    sidebarRight: { openResource: () => {} },
    uiWorkspace: { openSession: () => {} },
  }
  face.apply(ctx)
  assert.ok(face.inject.includes('uiWorkspace') && face.inject.includes('sidebarRightTabs'),
    'inject declares the workspace navigator + tab registry services')
  const nodeTab = tabTypes.find(definition => definition.kind === 'rdd-goal-tree-node')
  assert.ok(nodeTab !== undefined, 'the node-detail tab TYPE is declared')
  assert.equal(nodeTab.id, '@coderrdd/dsh-rdd-goal-tree/node-detail')
  assert.ok(nodeTab.patterns.includes('dsh-resource://rdd-goal-tree/**'), 'the type claims the node-detail address glob')
  assert.equal(nodeTab.priority, 'builtin')
  assert.equal(nodeTab.canOpen(address), true, 'canOpen accepts a well-formed node address')
  assert.equal(nodeTab.canOpen('dsh-resource://file/session/s1/a.md'), false, 'canOpen vetoes every foreign address')
  assert.equal(nodeTab.title(address), 'n3 · 节点 详情', 'the chip reads the node title from the address')
  const body = slotRegistrations.find(registration => registration.definition.name === 'sidebar.right.pane.tab')
  assert.ok(body !== undefined, 'the node-detail tab BODY is registered')
  assert.equal(body.definition.key, nodeTab.id, 'the body registers under the SAME id as the type')
  assert.equal(typeof body.Component, 'function')
  console.log('[smoke] node-detail address contract + two-stage tab registration OK')
}

// --- 4c. host route wiring: GET /rdd-goal-tree/node (node-detail-float) -------
// The single-node endpoint rides the SAME authenticated prefix as /runs: GET/HEAD
// only, 400 on missing params, and an unknown run/node answers `node:null`
// (the float's empty state) — never a business 4xx. The prefix dispatch must
// keep /runs and /liveness answering exactly as before.
{
  const host = await import('../lib/index.js')
  const repo = join(tmpdir(), `rdgt-smoke-node-route-${Date.now()}`)
  mkdirSync(join(repo, '.git'), { recursive: true })
  const runId = 'deliver-smoke-node-route'
  const runDir = join(repo, '.rdd', 'goal-trees', runId)
  const stateDir = join(runDir, 'state')
  mkdirSync(join(stateDir, 'claims'), { recursive: true })
  mkdirSync(join(repo, '.rdd', 'changes', 'archive', 'smoke-node-route'), { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({ run_id: runId, state: 'running', budget: { max_rounds: 2, max_nodes: 5 } }))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({
    format_version: 1, run_id: runId, updated_at: '2026-12-08T00:00:00Z',
    nodes: [
      { id: 'n1', parent: null, type: 'goal', title: 'route', status: 'pending' },
      { id: 'n3', parent: 'n1', title: 'settled', status: 'done', settled_note: '结论原文', settled_at: '2026-12-08T00:00:00Z', ledger_refs: ['L1'] },
    ],
  }))
  writeFileSync(join(stateDir, 'claims', 'n3.json'), JSON.stringify({
    format_version: 1, run_id: runId, node_id: 'n3', worker: 'DEV', dsh_session_id: 'session-route',
  }))
  writeFileSync(join(stateDir, 'ledger.jsonl'), `${JSON.stringify({
    entry_id: 'L1', node_id: 'n3', worker: 'DEV', reported_at: '2026-12-08T00:00:00Z',
    callback: { verdict: 'done', confidence: 0.8, summary: 'route smoke', citations: [] },
  })}\n`)

  const routes = []
  const hooks = new Map()
  const directId = 'd' + '1'.repeat(32)
  const ctx = {
    get: key => key === 'sessions' ? { get: () => ({ header: { cwd: join(runDir, 'direct', directId) } }) } : undefined,
    on: (key, listener) => hooks.set(key, listener),
    effect: factory => { factory(); return () => {} },
    webServer: { register: registration => { routes.push(registration); return () => {} } },
    agents: { get: () => undefined },
  }
  host.apply(ctx, { notifyPlanner: false, staleBlankLineageMinutes: 0, badgesFile: join(repo, 'badges.json'), lineageFile: join(repo, 'lineage.json') })
  for (const key of ['tools/pre-execute','fs/write-intent','fs/edit-intent','fs/delete-intent','fs/observed','tools/result'])
    assert.equal(typeof hooks.get(key),'function',key)
  const prefix = routes.find(route => route.kind === 'prefix' && route.path === '/rdd-goal-tree')
  assert.ok(prefix !== undefined, 'the authenticated read-only prefix route is registered')
  const call = async (method, url) => {
    const chunks = []
    const res = { writeHead(status) { this.statusCode = status }, end(text) { chunks.push(text) } }
    await prefix.handler({ method, url }, res)
    return { status: res.statusCode, body: chunks.join('') }
  }
  const probe = '/rdd-goal-tree/liveness?session_id=session-route&direct=' + directId
  assert.deepEqual(JSON.parse((await call('GET',probe+'&direct_probe=2')).body),
    { direct_guard: true, workspace_verified: true, callback_ready: false })
  assert.equal(JSON.parse((await call('GET',probe)).body).direct_guard,false)
  assert.equal(JSON.parse((await call('GET',probe+'0&direct_probe=2')).body).workspace_verified,false)
  const ok = await call('GET', `/rdd-goal-tree/node?cwd=${encodeURIComponent(repo)}&run=${runId}&node=n3`)
  assert.equal(ok.status, 200, 'GET /node answers 200')
  const payload = JSON.parse(ok.body)
  assert.equal(payload.node.id, 'n3')
  assert.equal(payload.node.settledNote, '结论原文', 'the node payload carries the settled verdict text')
  assert.equal(payload.node.claimSessionId, 'session-route', 'the node payload carries the claim session')
  assert.equal(payload.node.history.length, 1)
  assert.equal((await call('GET', `/rdd-goal-tree/node?cwd=${encodeURIComponent(repo)}&run=${runId}`)).status, 400,
    'a missing node parameter answers 400')
  assert.equal(JSON.parse((await call('GET', `/rdd-goal-tree/node?cwd=${encodeURIComponent(repo)}&run=${runId}&node=n99`)).body).node, null,
    'an unknown node answers node:null (never a business 4xx)')
  assert.equal((await call('POST', `/rdd-goal-tree/node?cwd=${encodeURIComponent(repo)}&run=${runId}&node=n3`)).status, 405,
    'only GET/HEAD are served')
  assert.equal(JSON.parse((await call('GET', `/rdd-goal-tree/runs?cwd=${encodeURIComponent(repo)}`)).body).runs.length, 1,
    'the /runs route still answers from the same prefix')
  assert.equal(JSON.parse((await call('GET', `/rdd-goal-tree/liveness?cwd=${encodeURIComponent(repo)}&run=${runId}&node=n3`)).body).session_id, 'session-route',
    'the node-keyed liveness route still resolves the claim session')
  rmSync(repo, { recursive: true, force: true })
  console.log('[smoke] host node-detail route + prefix dispatch OK')
}

console.log('[smoke] all green')
