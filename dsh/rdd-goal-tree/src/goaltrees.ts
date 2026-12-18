/**
 * Pure aggregation over a repository's `.rdd/goal-trees/` state directory —
 * the read-only wire the DSH GoalTreeBar renders. File formats are the
 * rdd-engine goal-tree CLI's frozen contract (files are the only authority);
 * every read is tolerant: a missing manifest skips the run, a missing tree or
 * round log degrades to empty, so a partially written run never breaks the
 * endpoint. No goal-tree write primitive is ever touched from here.
 *
 * Session binding joins (both engine-written additive sidecars, absent on
 * legacy runs): `state/planner.json` carries the run-creating DSH session
 * (the worker-report callback fallback target — a fresh planner-lease.json
 * holder wins over it, see {@link readPlannerLease});
 * `state/claims/<node>.json` carries the claiming DSH session per node (a
 * worker session's focused view).
 * @module rdd-goal-tree/goaltrees
 */

import { readdir, readFile, rename, stat, unlink, writeFile } from 'node:fs/promises'
import { dirname, isAbsolute, join } from 'node:path'

/**
 * One clickable document pointer projected for the worker's structured rows
 * (node-doc-links): `rel` is the archive-relative spelling exactly as it
 * appears inside the node's task text (what the worker reads), `abs` is the
 * resolved absolute path under `.rdd/changes/archive/<归档名>/` (what the
 * browser half feeds `ctx.workspaces.openPath`), and `exists` is a host-side
 * stat so a not-yet-produced design doc (designDocs[].status=pending) renders
 * as a disabled chip instead of a dead link.
 */
export interface GoalTreeDocLink {
  rel: string
  abs: string
  exists: boolean
}

/**
 * The structured decomposition of a bridge node's synthesized task text
 * (delivery-bridge.ps1 `New-NodeTaskText` — the sole authoritative producer).
 * The worker strip renders these as dedicated slots instead of one blob;
 * null on every non-matching task (plain goal-tree runs, legacy shapes) —
 * the client then falls back to the plain single-line rendering.
 */
export interface GoalTreeNodeDocs {
  /** The goal sentence: 完成「<标题>」的 <阶段> 阶段（<阶段职责>）。 */
  goal: string
  stage: string
  /** Stage duty incl. its parens (（编码实现）); null when the template omitted it. */
  duty: string | null
  requirement: GoalTreeDocLink | null
  designs: GoalTreeDocLink[]
  /**
   * UX visual mockups enumerated from the archive's design/mockups/ directory
   * (ux-mockup-links): final.html, the gallery page, and the direction
   * artifacts (*.html / *.png). Unlike designs these never ride the task text
   * (UX registers only the spec .md in designDocs) — the host lists the
   * conventional directory instead. Empty when the archive carries none.
   */
  mockups: GoalTreeDocLink[]
}

/** One tree node projected for the strip (depth is computed from the parent chain). */
export interface GoalTreeNodeView {
  id: string
  parent: string | null
  title: string
  /** The node's task text (what a worker session executes); null when absent. */
  task: string | null
  /**
   * Structured decomposition of `task` when it carries the bridge template
   * (goal sentence + doc pointers); null on every other shape (legacy runs,
   * plain goal-tree tasks) — additive, never breaks the plain rendering.
   */
  docs: GoalTreeNodeDocs | null
  /**
   * Engine node type passthrough: 'goal' marks the original-requirement root
   * (unclaimable conclude anchor — rendered distinctly, excluded from the
   * status census); 'sweep'/'probe' appear as grafted; null on plain nodes.
   */
  type: string | null
  status: string
  claimedBy: string | null
  /** Latest reported verdict/confidence (null until a report lands). */
  verdict: string | null
  confidence: number | null
  /**
   * The DSH session id that claimed this node (joined from the engine's
   * state/claims/<node>.json sidecar; null outside dsh or on legacy claims).
   */
  claimSessionId: string | null
  /** Unsatisfied depends_on targets (the claim gate) — empty when none. */
  blockedBy: string[]
  /**
   * Wake-model fields (goal-tree-wake-model §4): per-duty-segment wake usage.
   * wakeMax null = not stamped (payload never set one; the engine resolves the
   * run default at claim/redo time) — the badge then shows the count alone.
   * Containers and the goal root carry no quota.
   */
  wakeCount: number
  wakeMax: number | null
  /**
   * Wake-rotation two-tier fields (goal-tree-wake-model §4.2 v2): the node's
   * current session GENERATION (segment; 1 on legacy/absent) and the
   * cross-segment monotonic wake total (null when never stamped — legacy
   * nodes read their wake_count at the engine side, the client badge then
   * shows the segment alone).
   */
  segment: number
  wakeTotal: number | null
  /**
   * Honest segment lineage (withered rendering): one row per generation this
   * node has lived through — every past segment carries its rotate reason
   * (枯萎), the current one is active (在役). Derived from the ledger's
   * type=rotate entries; empty ([]) when the node never rotated. The tree
   * presentation keeps dead branches visible for decision archaeology — the
   * ACTIVE topology is unchanged (same node id).
   */
  lineage: GoalTreeSegmentRow[]
  /**
   * The node's latest worker report digest (report-成果 click-expand): joined
   * from the ledger entry the node's last ledger_ref points at. Null when the
   * node has no accepted report yet (or the ledger entry is legacy-shaped).
   */
  report: GoalTreeReportDigest | null
  /** Current duty segment label (e.g. 'cto' / 'design-review'); null when unset. */
  duty: string | null
  /**
   * The node's declared role (engine tree.json `role`, e.g. 'UX' / 'CTO'); null
   * when the node declares none. Wired so the strip's role chip and the detail
   * float's identity band can fall back duty → role (role-label fallback): a
   * manually grafted work node predating the engine's duty fill still shows its
   * real role instead of `?`.
   */
  role: string | null
  depth: number
  /**
   * Node-detail-float fields (read-only projection of the engine's own node
   * record): the settled verdict TEXT in full (never truncated — it is the
   * judgement the detail float exists to show), the prune reason, the free-form
   * note, and the lifecycle timestamps. Every one is additive and null on
   * legacy/absent records, so an old payload renders empty states, never
   * `undefined`.
   */
  settledNote: string | null
  prunedReason: string | null
  note: string | null
  claimedAt: string | null
  reportedAt: string | null
  settledAt: string | null
  prunedAt: string | null
}

/** One segment-generation row of a node's lineage (withered rendering). */
export interface GoalTreeSegmentRow {
  segment: number
  /** true = the serving generation; false = rotated out (枯萎). */
  active: boolean
  /** The rotate/retire reason captured from the ledger; null when unrecorded. */
  note: string | null
}

/**
 * The click-expandable digest of a node's latest accepted worker report
 * (report-成果): the summary line renders collapsed; the detail rows
 * (verdict / confidence / verification digest) and the doc chips
 * (full_report, citations, rework-round reports) expand on click. Doc paths
 * are resolved host-side into clickable links exactly like the task chips.
 */
export interface GoalTreeReportDigest {
  entryId: string
  worker: string | null
  verdict: string | null
  confidence: number | null
  summary: string | null
  verification: string | null
  fullReport: GoalTreeDocLink | null
  citations: GoalTreeDocLink[]
  /** extras.rework_round<k>_report artifacts (rework rounds keep their own trail). */
  reworkReports: GoalTreeDocLink[]
}

/**
 * One ledger report callback projected for the node-detail float's execution
 * timeline (node-detail-float): the strip digest plus the fields the timeline
 * needs — the row kind, the worker's next suggestion, the report timestamp, and
 * the callback's own validation grade. `verification` carries the FULL text
 * here (the strip digest caps it at one line); citations go up to 64 (the
 * strip shows 8) — the detail float is the read surface for the whole trail.
 */
export interface GoalTreeReportRow extends GoalTreeReportDigest {
  kind: 'report'
  nextSuggestion: string | null
  reportedAt: string | null
  validation: 'valid' | 'downgraded' | 'invalid' | null
}

/**
 * One planner-side audit row (type=redo / reset / rotate / sweep, unknown
 * types passed through verbatim) from the same ledger, kept in true ledger
 * order with the report rows — the rework trail must read as it happened.
 */
export interface GoalTreeAuditRow {
  kind: 'audit'
  entryId: string
  action: string
  worker: string | null
  at: string | null
  reason: string | null
  from: string | null
  fromSegment: number | null
  toSegment: number | null
}

/**
 * One node's complete read-only execution record as the detail float renders
 * it (node-detail-float): identity + census passthrough, the full settled
 * verdict text, prune reason, ledger timeline (`history`, true order; `latest`
 * is the last report row), claim-session identity, and the resolved task docs.
 * Built ONLY from the engine's on-disk state — no write ever flows back.
 */
export interface GoalNodeDetailView {
  id: string
  parent: string | null
  title: string
  type: string | null
  status: string
  duty: string | null
  /** The node's declared role (role-label fallback source); null when unset. */
  role: string | null
  depth: number
  claimedBy: string | null
  claimSessionId: string | null
  claimedAt: string | null
  reportedAt: string | null
  settledAt: string | null
  prunedAt: string | null
  verdict: string | null
  confidence: number | null
  settledNote: string | null
  prunedReason: string | null
  note: string | null
  docs: GoalTreeNodeDocs | null
  latest: GoalTreeReportRow | null
  history: Array<GoalTreeReportRow | GoalTreeAuditRow>
}

/**
 * One task card projected from the bridge's `bridge.json` (read-only join).
 * Rounds, task-level prerequisites, stage slots and gate records are derived
 * here — never written back. A non-bridge run carries no such view at all
 * (`run.bridge === undefined`), which is the degradation path: the client
 * keeps the parent-driven outline and fabricates neither rounds nor stages.
 */
export interface GoalTreeBridgeTaskView {
  taskId: number
  title: string
  /** Archive task phase (DESIGN / IMPL / VERIFY); null on legacy archives. */
  phase: string | null
  depTaskIds: number[]
  /** dep_task_ids that are still open (task not completed) — the wait reason. */
  unmetDepTaskIds: number[]
  containerId: string | null
  /** Stage column → node ids. UNKNOWN is the honest bucket (never role-guessed). */
  stageNodeIds: {
    DESIGN: string[]
    IMPL: string[]
    VERIFY: string[]
    UNKNOWN: string[]
  }
  /** Every role node recorded for this task (current + historical slots). */
  workNodeIds: string[]
  doneCount: number
  prunedCount: number
  /** Work nodes whose engine depends_on is still unsatisfied. */
  blockedNodeIds: string[]
}

/** One round-level / whole-tree acceptance entry (read-only record pointer). */
export interface GoalTreeBridgeGateView {
  key: string
  scope: 'round' | 'tree'
  kind: 'integrate' | 'accept'
  /** Node id backing the record, null when the engine recorded none. */
  nodeId: string | null
  /** Node status when available; otherwise planned / unknown (never invented). */
  status: string
  verdict: string | null
  settledNote: string | null
  ledgerRefs: string[]
  /** Open task ids the gate waits on (empty on settled gates). */
  waitingOnTaskIds: number[]
  /** Honest explanation for planned/unknown records. */
  note: string | null
}

/** One dependency round (topological level of task-level dep_task_ids). */
export interface GoalTreeBridgeRoundView {
  /** 1-based topological level — explicitly NOT an engine round number. */
  round: number
  stageId: string | null
  taskIds: number[]
  tasks: GoalTreeBridgeTaskView[]
  /** [集成联调, 集成验收] — unknown entries stay visible, never fabricated. */
  gates: GoalTreeBridgeGateView[]
}

/** The bridge half of the strip payload; absent on every non-bridge run. */
export interface GoalTreeBridgeView {
  rounds: GoalTreeBridgeRoundView[]
  /** Direct-goal nodes outside any task card (e.g. a PM derivation head). */
  orphanNodeIds: string[]
  /** Whole-tree gate records: [全树集成联调, 整体验收]. */
  gates: GoalTreeBridgeGateView[]
  /** The `type=accept` container holding the whole-tree gates (null when none). */
  treeContainerId: string | null
}

/** One run's whole status as the bar consumes it. */
export interface DirectJob {
  id: string
  role: string
  status: string
  kind: string
  session: string
  result: string
  artifact: string
  at: string
  delivered?: boolean
}

export interface GoalTreeRunView {
  direct?: DirectJob[]
  waiting?: string[]
  runId: string
  state: string
  goal: string
  /** Conclude outcome (achieved / budget_exhausted / space_exhausted), null while running. */
  outcome: string | null
  createdBy: string | null
  createdAt: string | null
  updatedAt: string | null
  maxRounds: number
  maxNodes: number
  /** Rounds actually started (the engine's last_round). */
  roundsUsed: number
  /** A started round without its end line, null when every round is closed. */
  openRound: number | null
  counts: { pending: number; claimed: number; reported: number; done: number; pruned: number }
  nodes: GoalTreeNodeView[]
  /**
   * The DSH session that started the run (joined from the engine's
   * state/planner.json sidecar; null outside dsh or on legacy runs) — the
   * worker-report callback target.
   */
  plannerSessionId: string | null
  /** Read-only bridge aggregation (rounds / task cards / gate records). */
  bridge?: GoalTreeBridgeView
}

/** One ledger report entry (the callback payload's source facts). */
export interface GoalTreeReportEntry {
  autoAdvance?: boolean
  runId: string
  entryId: string
  nodeId: string
  worker: string | null
  verdict: string | null
  confidence: number | null
  summary: string | null
  reportedAt: string | null
  /**
   * Artifact locations for the Planner's single-message verdict
   * (planner-callback-handoff): extracted from the ledger entry's callback —
   * citations count + first refs, the full_report doc pointer, and the
   * extras.verification digest. All degrade to empty/null on legacy entries.
   */
  citationCount: number
  /** First citation refs (bounded at 3 by collectReportEntries). */
  citationRefs: string[]
  fullReport: string | null
  verification: string | null
}

/**
 * One open escalation entry from a bridge run's unified decision ledger
 * `decisions.jsonl` — archive-level since planner-midrun-derive
 * (`.rdd/changes/archive/<归档名>/`, located through the run's bridge.json;
 * planner-auto-mode): a checkpoint the risk-grading table routed to humans.
 * "Open" is join-derived — a resolution/overturn entry references the
 * escalation via ref_entry; the ledger itself is never rewritten. Entries on
 * pruned nodes are still collected (flagged historical — the user may still
 * owe a verdict; the planner decides the disposition).
 */
export interface GoalTreeDecisionEntry {
  runId: string
  entryId: string
  nodeId: string
  stage: string | null
  checkpoint: string | null
  /** The question awaiting the user (the escalation's decision field). */
  question: string | null
  risk: string | null
  ruleId: string | null
  inputs: string | null
  basis: string | null
  at: string | null
}

/** Compact-discipline cap shared by the callback message lines (chars). */
const MESSAGE_LINE_CAP = 160

/**
 * Durable exactly-once marker store for planner callback delivery
 * (incident 0923 fix): one JSON sidecar per run, `<runDir>/.callback-delivered.json`
 * — `{"delivered": ["ledger L7", "decision D3", ...]}`. The in-memory delivered
 * set dies with the host process; without this sidecar a dsh crash+restart
 * re-delivers every already-consumed ledger entry (the L1..Ln replay storm —
 * the inbox guard only sees still-PENDING messages). Markers are namespaced
 * exactly like the runtime dedupe keys' suffixes (`ledger <id>` / `decision
 * <id>`), so both delivery loops share one store. Tolerant by design: a
 * missing or corrupt sidecar reads as empty (degrades to the pre-fix window,
 * never worse); writes rewrite the full sorted set.
 */
const DELIVERED_MARKERS_FILE = '.callback-delivered.json'

/** Read one run's delivered-marker set (missing/corrupt file -> empty set). */
export async function readDeliveredMarkers(runDir: string): Promise<Set<string>> {
  try {
    const raw = JSON.parse(await readFile(join(runDir, DELIVERED_MARKERS_FILE), 'utf8')) as { delivered?: unknown }
    const list = Array.isArray(raw?.delivered) ? (raw.delivered as unknown[]) : []
    return new Set(list.filter((m): m is string => typeof m === 'string' && m !== ''))
  } catch {
    return new Set<string>()
  }
}

/**
 * In-flight marker-write chains per run dir (duplicate-callback fix): the
 * sidecar update is a read-modify-write, so two concurrent writers —
 * overlapping scan passes (a slow cold scan outlives the 5s interval tick)
 * or a second host process watching the same repo — interleave their reads
 * and the last write silently drops the other's marker. Every write for one
 * run dir chains onto the previous one; the map entry is replaced with a
 * settled (never-rejecting) tail so one failure cannot poison the chain.
 */
const markerWriteChains = new Map<string, Promise<void>>()

/** Temp-file sequence for atomic sidecar replaces (per process). */
let markerTempSeq = 0

/**
 * Persist one delivered marker (idempotent; full-set rewrite keeps it plain).
 * Serialized per run dir ({@link markerWriteChains}) and committed by
 * write-temp-then-rename: a torn in-place write reads back as EMPTY on the
 * next restart hydration (the whole-ledger replay storm this sidecar exists
 * to prevent), while rename leaves either the old complete set or the new
 * one. Windows rename-over-locked-dest falls back to a direct complete
 * write (best effort) instead of dropping the marker.
 */
export async function recordDeliveredMarker(runDir: string, marker: string): Promise<void> {
  const previous = markerWriteChains.get(runDir) ?? Promise.resolve()
  const task = previous.then(() => writeDeliveredMarkerSerialized(runDir, marker))
  markerWriteChains.set(runDir, task.then(() => undefined, () => undefined))
  await task
}

/** The serialized write itself — one writer per run dir at a time. */
async function writeDeliveredMarkerSerialized(runDir: string, marker: string): Promise<void> {
  const file = join(runDir, DELIVERED_MARKERS_FILE)
  const current = await readDeliveredMarkers(runDir)
  if (current.has(marker)) return
  current.add(marker)
  const payload = `${JSON.stringify({ delivered: [...current].sort() }, null, 2)}\n`
  const temp = `${file}.tmp-${process.pid}-${++markerTempSeq}`
  try {
    await writeFile(temp, payload, 'utf8')
    await rename(temp, file)
  } catch {
    try { await unlink(temp) } catch { /* best-effort cleanup */ }
    await writeFile(file, payload, 'utf8')
  }
}

/** Tolerant JSON file read: missing or unparsable returns undefined (never throws). */
async function readJson(file: string): Promise<Record<string, unknown> | undefined> {
  try {
    return JSON.parse(await readFile(file, 'utf8')) as Record<string, unknown>
  } catch {
    return undefined
  }
}

function num(value: unknown, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback
}

function str(value: unknown): string | null {
  return typeof value === 'string' && value !== '' ? value : null
}

/**
 * Lease freshness window for callback-target resolution
 * (planner-uniqueness-callback). MUST stay in sync with the engine side:
 * delivery-bridge.ps1's `-LeaseStaleMinutes` default (30). A lease older than
 * this is stale — the resolver then falls back to the planner.json sidecar,
 * mirroring the engine's own lease-staleness gating.
 */
export const PLANNER_LEASE_FRESH_MS = 30 * 60 * 1000

/**
 * Resolve a callback target from the bridge-written lease sidecar
 * (planner-lease.json). Returns the DSH session id when the lease is FRESH
 * (within {@link PLANNER_LEASE_FRESH_MS}) and its holder is dsh-shaped
 * (`^dsh-<sid>$` — the bridge's prefix for DSH session holders); null
 * otherwise (no lease, stale lease, non-dsh holder such as a CLI pid,
 * unparsable file) so the caller falls back to the planner.json sidecar.
 * Tolerant by design: a corrupt lease must never break callback delivery.
 * Semantics (planner-uniqueness-callback): takeover/resume hand the lease to
 * the new planner session without touching planner.json, so lease-first
 * re-points delivery legally; a mistakenly started second planner never holds
 * the lease, so callbacks keep reaching the original planner (no drift, no
 * double delivery — the exactly-once key ignores the target).
 * @param runDir - absolute path of one run directory under the goal-trees root.
 */
export async function readPlannerLease(runDir: string): Promise<string | null> {
  const lease = await readJson(join(runDir, 'planner-lease.json'))
  if (lease === undefined) return null
  const acquiredAt = str(lease.acquired_at)
  const holder = str(lease.holder)
  if (acquiredAt === null || holder === null) return null
  const acquiredMs = Date.parse(acquiredAt)
  if (!Number.isFinite(acquiredMs)) return null
  if (Date.now() - acquiredMs > PLANNER_LEASE_FRESH_MS) return null // stale → planner.json fallback
  const match = /^dsh-(.+)$/.exec(holder)
  return match === null ? null : match[1]
}

/**
 * Fold the append-only round log into { roundsUsed, openRound }: a start line
 * bumps the high-water round and opens it; an end line closes it.
 */
function foldRoundLog(lines: readonly string[]): { roundsUsed: number; openRound: number | null } {
  let roundsUsed = 0
  let openRound: number | null = null
  for (const line of lines) {
    const trimmed = line.trim()
    if (trimmed === '') continue
    let entry: Record<string, unknown>
    try {
      entry = JSON.parse(trimmed) as Record<string, unknown>
    } catch {
      continue // quarantined-shaped line: the engine isolates corruption; we skip
    }
    const round = num(entry.round, 0)
    if (round <= 0) continue
    if (entry.event === 'round-start') {
      roundsUsed = Math.max(roundsUsed, round)
      openRound = round
    } else if (entry.event === 'round-end' && openRound === round) {
      openRound = null
    }
  }
  return { roundsUsed, openRound }
}

/** Compute node depth via the parent chain (cycle-guarded; orphans sit at 1). */
function depthOf(id: string, parentOf: ReadonlyMap<string, string | null>): number {
  let depth = 0
  let cursor: string | null | undefined = id
  const seen = new Set<string>()
  while (cursor !== null && cursor !== undefined && !seen.has(cursor)) {
    seen.add(cursor)
    cursor = parentOf.get(cursor) ?? null
    depth += 1
    if (depth > 64) break
  }
  return Math.max(0, depth - 1)
}

/**
 * Outline order for the wire node list: DFS pre-order from the roots, children
 * sorted by numeric node id (the engine assigns ids monotonically with graft
 * order). The panel renders this list as an indented outline whose nesting
 * semantics come from (order, depth) alone — but tree.json's array order is
 * GRAFT order, not a DFS traversal: a chain continuation grafted under n2
 * (n8) can follow later-created heads still hanging under n1 (n7), and the
 * outline then nests n8 visually under n7. Roots here also cover orphans (a
 * parent id absent from the set); anything unreachable through a corrupted
 * parent cycle is appended in input order — no node is ever dropped.
 * Twin of the client-side renderer guard in client/index.tsx (kept
 * dependency-free on both sides so each half can stand alone).
 */
export function orderOutlineNodes<T extends { id: string; parent: string | null }>(nodes: readonly T[]): T[] {
  const inputIndex = new Map<string, number>()
  for (const [i, node] of nodes.entries()) if (!inputIndex.has(node.id)) inputIndex.set(node.id, i)
  const known = new Set(inputIndex.keys())
  const numericId = (id: string): number => (/^n\d+$/.test(id) ? Number.parseInt(id.slice(1), 10) : Number.MAX_SAFE_INTEGER)
  const byOutline = (a: T, b: T): number => {
    const delta = numericId(a.id) - numericId(b.id)
    return delta !== 0 ? delta : (inputIndex.get(a.id) ?? 0) - (inputIndex.get(b.id) ?? 0)
  }
  const childrenOf = new Map<string, T[]>()
  const roots: T[] = []
  for (const node of nodes) {
    if (node.parent === null || !known.has(node.parent)) roots.push(node)
    else {
      const bucket = childrenOf.get(node.parent)
      if (bucket === undefined) childrenOf.set(node.parent, [node])
      else bucket.push(node)
    }
  }
  const out: T[] = []
  const seen = new Set<string>()
  const visit = (node: T): void => {
    if (seen.has(node.id)) return
    seen.add(node.id)
    out.push(node)
    const children = childrenOf.get(node.id)
    if (children === undefined) return
    children.sort(byOutline)
    for (const child of children) visit(child)
  }
  roots.sort(byOutline)
  for (const root of roots) visit(root)
  // cycle leftovers (parent chain never reaching a root): keep them visible
  if (out.length !== nodes.length) for (const node of nodes) visit(node)
  return out
}

// --- Bridge read-only aggregation (rounds / task cards / gate records) --------
//
// `bridge.json` is the engine's delivery-orchestration state (task topology +
// role→node stage map). The strip may READ it to group the flat tree into the
// D11 mockup's shape — rounds by task-level prerequisites, task cards with a
// fixed design/implement/verify rail, and read-only acceptance records. It is
// never written: every field below is derived in memory, and a run without
// bridge.json yields `undefined` (the client then keeps the parent-driven
// outline and fabricates neither rounds nor stages).

function stringArray(value: unknown): string[] {
  return Array.isArray(value)
    ? value.filter((entry): entry is string => typeof entry === 'string' && entry !== '')
    : []
}

function numberArray(value: unknown): number[] {
  return Array.isArray(value)
    ? value
      .map(entry => (typeof entry === 'number' && Number.isFinite(entry) ? entry : Number.NaN))
      .filter(entry => Number.isFinite(entry))
    : []
}

function numericNodeId(id: string): number {
  return /^n\d+$/.test(id) ? Number.parseInt(id.slice(1), 10) : Number.MAX_SAFE_INTEGER
}

interface BridgeTaskMeta {
  taskId: number
  title: string
  depTaskIds: number[]
  containerId: string | null
  phase: string | null
  lifecycle: string | null
  stages: Record<string, string>
}

/** One archive task's flow phase/lifecycle (read from `task.json`, if present). */
export interface GoalTreeTaskPhase {
  phase: string | null
  lifecycle: string | null
}

/**
 * Resolve the design/implement/verify column of one role node from facts, never
 * from the role name alone:
 *  - CTO / UX are DESIGN-phase roles (phase-model whitelist);
 *  - DEV is IMPL;
 *  - QA sits in BOTH DESIGN (test-first) and VERIFY, so its column comes from
 *    (a) the task's current phase while the node is the task's CURRENT QA slot,
 *        else (b) the node's own ledger/settled evidence ("时机一/二",
 *        "测试先行", "验证轮", phase=DESIGN/VERIFY);
 *  - anything unresolved is UNKNOWN — the client renders it in a labeled
 *    "阶段未知" bucket instead of guessing.
 */
function resolveBridgeStage(
  nodeId: string,
  role: string | null,
  task: BridgeTaskMeta,
  currentQaNode: string | null,
  evidence: (nodeId: string) => 'DESIGN' | 'VERIFY' | null,
): 'DESIGN' | 'IMPL' | 'VERIFY' | 'UNKNOWN' {
  const upper = role === null ? '' : role.toUpperCase()
  if (upper === 'CTO' || upper === 'UX') return 'DESIGN'
  if (upper === 'DEV') return 'IMPL'
  if (upper === 'QA') {
    if (nodeId === currentQaNode) {
      if (task.phase === 'DESIGN' || task.phase === 'IMPL') return 'DESIGN'
      if (task.phase === 'VERIFY') return 'VERIFY'
    }
    return evidence(nodeId) ?? 'UNKNOWN'
  }
  return 'UNKNOWN'
}

/**
 * The already-loaded inputs the bridge projection's steps share. Every map is
 * a read-only join of `bridge.json` + tree nodes + archive task phases + the
 * ledger index; `stageEvidence` resolves one node's own accepted ledger tail.
 */
interface BridgeTaskScope {
  rawNodes: readonly Record<string, unknown>[]
  rawById: Map<string, Record<string, unknown>>
  parentOf: ReadonlyMap<string, string | null>
  tasks: BridgeTaskMeta[]
  taskById: Map<number, BridgeTaskMeta>
  containerIds: Set<string>
  nodeTask: Map<string, number>
  nodeRole: Map<string, string>
  stageEvidence: (nodeId: string) => 'DESIGN' | 'VERIFY' | null
}

/** `bridge.tasks` when the payload is bridge-shaped; undefined otherwise. */
function bridgeShapedTasks(bridge: Record<string, unknown> | undefined): Record<string, unknown> | undefined {
  if (bridge === undefined) return undefined
  const tasksRaw = bridge.tasks
  if (tasksRaw === null || typeof tasksRaw !== 'object') return undefined
  return tasksRaw as Record<string, unknown>
}

/** Node id → first raw node record (duplicate ids keep the first spelling). */
function indexRawNodes(rawNodes: readonly Record<string, unknown>[]): Map<string, Record<string, unknown>> {
  const rawById = new Map<string, Record<string, unknown>>()
  for (const node of rawNodes) {
    const id = str(node.id)
    if (id !== null && !rawById.has(id)) rawById.set(id, node)
  }
  return rawById
}

/** `bridge.goal_root`, falling back to the single parentless node's id. */
function resolveGoalRootId(bridge: Record<string, unknown>, rawNodes: readonly Record<string, unknown>[]): string | null {
  const goalRoot = str(bridge.goal_root) ?? rawNodes.find(node => (node.parent ?? null) === null)?.id
  return typeof goalRoot === 'string' ? goalRoot : null
}

/** One archive task's bridge record: title, dependencies, container, stages. */
function readBridgeTaskMeta(
  taskId: number,
  entry: Record<string, unknown>,
  taskPhases: ReadonlyMap<number, GoalTreeTaskPhase>,
): BridgeTaskMeta {
  const stagesRaw = entry.stages
  const stages: Record<string, string> = {}
  if (stagesRaw !== null && typeof stagesRaw === 'object') {
    for (const [role, nodeId] of Object.entries(stagesRaw as Record<string, unknown>)) {
      const id = str(nodeId)
      if (id !== null) stages[role.toUpperCase()] = id
    }
  }
  const phaseInfo = taskPhases.get(taskId)
  return {
    taskId,
    title: str(entry.title) ?? `task ${taskId}`,
    depTaskIds: numberArray(entry.dep_task_ids),
    containerId: str(entry.container),
    phase: phaseInfo?.phase ?? null,
    lifecycle: phaseInfo?.lifecycle ?? null,
    stages,
  }
}

/** Project `bridge.tasks` (keyed by task id) into sorted task metadata. */
function readBridgeTasks(
  tasksRaw: Record<string, unknown>,
  taskPhases: ReadonlyMap<number, GoalTreeTaskPhase>,
): BridgeTaskMeta[] {
  const tasks: BridgeTaskMeta[] = []
  for (const [key, value] of Object.entries(tasksRaw)) {
    if (value === null || typeof value !== 'object') continue
    const taskId = Number.parseInt(key, 10)
    if (!Number.isFinite(taskId)) continue
    tasks.push(readBridgeTaskMeta(taskId, value as Record<string, unknown>, taskPhases))
  }
  return tasks.sort((a, b) => a.taskId - b.taskId)
}

/**
 * Node → task / role: `bridge.nodes` is authoritative; a legacy bridge without
 * it falls back to the container's direct children (the stage-slot layer).
 */
function mapBridgeNodes(
  rawNodes: readonly Record<string, unknown>[],
  rawById: ReadonlyMap<string, Record<string, unknown>>,
  tasks: readonly BridgeTaskMeta[],
  bridge: Record<string, unknown>,
): { nodeTask: Map<string, number>; nodeRole: Map<string, string> } {
  const nodeTask = new Map<string, number>()
  const nodeRole = new Map<string, string>()
  const bridgeNodes = bridge.nodes
  if (bridgeNodes !== null && typeof bridgeNodes === 'object') {
    for (const [nodeId, value] of Object.entries(bridgeNodes as Record<string, unknown>)) {
      if (value === null || typeof value !== 'object' || !rawById.has(nodeId)) continue
      const entry = value as Record<string, unknown>
      const taskId = num(entry.task_id, Number.NaN)
      if (!Number.isFinite(taskId)) continue
      nodeTask.set(nodeId, taskId)
      const role = str(entry.stage)
      if (role !== null) nodeRole.set(nodeId, role.toUpperCase())
    }
  }
  for (const task of tasks) {
    if (task.containerId === null) continue
    for (const node of rawNodes) {
      const id = str(node.id)
      if (id === null || nodeTask.has(id)) continue
      if ((str(node.parent) ?? null) !== task.containerId) continue
      nodeTask.set(id, task.taskId)
      const role = str(node.role)
      if (role !== null) nodeRole.set(id, role.toUpperCase())
    }
  }
  return { nodeTask, nodeRole }
}

/** Stage evidence from the node's own accepted ledger tail / settled note. */
function makeStageEvidence(
  rawById: ReadonlyMap<string, Record<string, unknown>>,
  reportByRef: ReadonlyMap<string, Record<string, unknown>>,
): (nodeId: string) => 'DESIGN' | 'VERIFY' | null {
  return (nodeId) => {
    const node = rawById.get(nodeId)
    const refs = stringArray(node?.ledger_refs)
    for (let index = refs.length - 1; index >= 0; index -= 1) {
      const entry = reportByRef.get(refs[index] ?? '')
      const callback = (entry?.callback ?? {}) as Record<string, unknown>
      const extras = (callback.extras ?? {}) as Record<string, unknown>
      const blob = `${str(extras.qa_phase) ?? ''} ${str(callback.summary) ?? ''}`
      if (blob.trim() === '') continue
      if (/(VERIFY|验证轮|验收轮|时机二|phase=VERIFY)/i.test(blob)) return 'VERIFY'
      if (/(DESIGN|测试先行|时机一|phase=DESIGN)/i.test(blob)) return 'DESIGN'
    }
    const note = str(node?.settled_note) ?? ''
    if (/(VERIFY|验证轮|验收轮|时机二)/i.test(note)) return 'VERIFY'
    if (/(DESIGN|测试先行|时机一|设计用例)/i.test(note)) return 'DESIGN'
    return null
  }
}

function statusOfNode(scope: BridgeTaskScope, id: string): string {
  return str(scope.rawById.get(id)?.status) ?? 'pending'
}

function isTerminalNode(scope: BridgeTaskScope, id: string): boolean {
  return ['done', 'pruned'].includes(statusOfNode(scope, id))
}

/** Every role node recorded for one task (current + historical slots). */
function collectTaskWorkNodeIds(scope: BridgeTaskScope, task: BridgeTaskMeta): string[] {
  const ids = new Set<string>()
  for (const [nodeId, taskId] of scope.nodeTask) if (taskId === task.taskId) ids.add(nodeId)
  for (const [role, nodeId] of Object.entries(task.stages)) {
    if (!scope.rawById.has(nodeId)) continue
    ids.add(nodeId)
    if (!scope.nodeRole.has(nodeId)) scope.nodeRole.set(nodeId, role.toUpperCase())
    if (!scope.nodeTask.has(nodeId)) scope.nodeTask.set(nodeId, task.taskId)
  }
  return [...ids].sort((a, b) => numericNodeId(a) - numericNodeId(b))
}

function isBridgeTaskComplete(scope: BridgeTaskScope, taskId: number): boolean {
  const task = scope.taskById.get(taskId)
  if (task === undefined) return false
  if (task.lifecycle === 'completed') return true
  const work = collectTaskWorkNodeIds(scope, task)
  return work.length > 0 && work.every(id => isTerminalNode(scope, id))
}

// Dependency rounds: topological level of task-level dep_task_ids. This is a
// prerequisite grouping — explicitly NOT the engine's round counter.
function resolveDependencyRounds(tasks: readonly BridgeTaskMeta[], taskById: ReadonlyMap<number, BridgeTaskMeta>): Map<number, number> {
  const roundByTask = new Map<number, number>()
  const resolveRound = (taskId: number, visiting: Set<number>): number => {
    const cached = roundByTask.get(taskId)
    if (cached !== undefined) return cached
    const task = taskById.get(taskId)
    if (task === undefined) return 1
    if (visiting.has(taskId)) return 1
    visiting.add(taskId)
    const deps = task.depTaskIds.filter(dep => taskById.has(dep))
    const round = deps.length === 0 ? 1 : 1 + Math.max(...deps.map(dep => resolveRound(dep, visiting)))
    visiting.delete(taskId)
    roundByTask.set(taskId, round)
    return round
  }
  for (const task of tasks) resolveRound(task.taskId, new Set<number>())
  return roundByTask
}

/** The plan's stage acceptance points and the round each stage ends in. */
interface BridgeStagePlan {
  stageRawById: Map<string, Record<string, unknown>>
  stageEndRound: Map<string, number>
}

// Plan stage acceptance points (`bridge.plan.stages`); a stage's gate belongs
// to the LAST dependency round of its tasks (acceptance happens after all
// stage work), so earlier rounds honestly carry no stage gate.
function readBridgeStagePlan(bridge: Record<string, unknown>, roundByTask: ReadonlyMap<number, number>): BridgeStagePlan {
  const planRaw = bridge.plan
  const planStages = planRaw !== null && typeof planRaw === 'object' && Array.isArray((planRaw as Record<string, unknown>).stages)
    ? ((planRaw as Record<string, unknown>).stages as unknown[]).filter((entry): entry is Record<string, unknown> => entry !== null && typeof entry === 'object')
    : []
  const stageRawById = new Map<string, Record<string, unknown>>()
  const stageEndRound = new Map<string, number>()
  for (const stage of planStages) {
    const stageId = str(stage.id)
    if (stageId === null) continue
    stageRawById.set(stageId, stage)
    const stageTaskIds = numberArray(stage.task_ids)
    const rounds = stageTaskIds.map(id => roundByTask.get(id)).filter((r): r is number => r !== undefined)
    if (rounds.length > 0) stageEndRound.set(stageId, Math.max(...rounds))
  }
  return { stageRawById, stageEndRound }
}

function groupTasksByRound(tasks: readonly BridgeTaskMeta[], roundByTask: ReadonlyMap<number, number>): Map<number, BridgeTaskMeta[]> {
  const rounds = new Map<number, BridgeTaskMeta[]>()
  for (const task of tasks) {
    const round = roundByTask.get(task.taskId) ?? 1
    const bucket = rounds.get(round)
    if (bucket === undefined) rounds.set(round, [task])
    else bucket.push(task)
  }
  return rounds
}

/** First raw node whose title matches a gate's title signature. */
function findGateNodeByTitle(rawNodes: readonly Record<string, unknown>[], pattern: RegExp): string | null {
  for (const node of rawNodes) {
    const id = str(node.id)
    const title = str(node.title)
    if (id !== null && title !== null && pattern.test(title)) return id
  }
  return null
}

/** One read-only gate record: node-backed when recorded, honest default when not. */
function makeBridgeGate(
  rawById: ReadonlyMap<string, Record<string, unknown>>,
  key: string,
  scope: 'round' | 'tree',
  kind: 'integrate' | 'accept',
  nodeId: string | null,
  fallbackStatus: string | null,
  waitingOnTaskIds: number[],
  note: string | null,
): GoalTreeBridgeGateView {
  const node = nodeId === null ? undefined : rawById.get(nodeId)
  if (node === undefined) {
    return {
      key,
      scope,
      kind,
      nodeId,
      status: fallbackStatus ?? 'unknown',
      verdict: null,
      settledNote: null,
      ledgerRefs: [],
      waitingOnTaskIds,
      note,
    }
  }
  return {
    key,
    scope,
    kind,
    nodeId,
    status: str(node.status) ?? fallbackStatus ?? 'unknown',
    verdict: str(node.last_verdict),
    settledNote: str(node.settled_note),
    ledgerRefs: stringArray(node.ledger_refs),
    waitingOnTaskIds,
    note,
  }
}

/** The round's two gate entries: integration rehearsal + stage acceptance. */
function buildRoundGateViews(
  round: number,
  waiting: number[],
  integrateNode: string | null,
  acceptNode: string | null,
  stage: Record<string, unknown> | undefined,
  acceptStatus: string | null,
  rawById: ReadonlyMap<string, Record<string, unknown>>,
): GoalTreeBridgeGateView[] {
  return [
    makeBridgeGate(
      rawById,
      `round-${round}-integrate`, 'round', 'integrate', integrateNode,
      null, waiting,
      '引擎未记录本轮集成联调凭据（不以等待或完成替代未知）',
    ),
    makeBridgeGate(
      rawById,
      `round-${round}-accept`, 'round', 'accept', acceptNode,
      acceptStatus ?? 'unknown', waiting,
      stage === undefined
        ? '该轮没有可读的阶段验收点记录（不以等待或完成替代未知）'
        : acceptNode === null
          ? '阶段验收点尚未开始（计划中）'
          : null,
    ),
  ]
}

/** One task card's projected view (stage buckets, counts, blocked slots). */
function buildBridgeTaskView(task: BridgeTaskMeta, scope: BridgeTaskScope): GoalTreeBridgeTaskView {
  const workNodeIds = collectTaskWorkNodeIds(scope, task)
  const currentQaNode = task.stages.QA ?? null
  const stageNodeIds: GoalTreeBridgeTaskView['stageNodeIds'] = { DESIGN: [], IMPL: [], VERIFY: [], UNKNOWN: [] }
  for (const nodeId of workNodeIds) {
    const role = scope.nodeRole.get(nodeId) ?? null
    stageNodeIds[resolveBridgeStage(nodeId, role, task, currentQaNode, scope.stageEvidence)].push(nodeId)
  }
  const doneCount = workNodeIds.filter(id => statusOfNode(scope, id) === 'done').length
  const prunedCount = workNodeIds.filter(id => statusOfNode(scope, id) === 'pruned').length
  const blockedNodeIds = workNodeIds.filter(id =>
    stringArray(scope.rawById.get(id)?.depends_on).some(dep => scope.rawById.has(dep) && !isTerminalNode(scope, dep)),
  )
  return {
    taskId: task.taskId,
    title: task.title,
    phase: task.phase,
    depTaskIds: task.depTaskIds,
    unmetDepTaskIds: task.depTaskIds.filter(dep => !scope.taskById.has(dep) || !isBridgeTaskComplete(scope, dep)),
    containerId: task.containerId,
    stageNodeIds,
    workNodeIds,
    doneCount,
    prunedCount,
    blockedNodeIds,
  }
}

/** One dependency round: its tasks plus the integration/acceptance gates. */
function buildBridgeRoundView(
  round: number,
  roundTasks: readonly BridgeTaskMeta[],
  stagePlan: BridgeStagePlan,
  scope: BridgeTaskScope,
): GoalTreeBridgeRoundView {
  const stageEntry = [...stagePlan.stageEndRound.entries()].find(([, endRound]) => endRound === round)
  const stageId = stageEntry === undefined ? null : stageEntry[0]
  const stage = stageId === null ? undefined : stagePlan.stageRawById.get(stageId)
  const acceptance = stage !== undefined && stage.acceptance_point !== null && typeof stage.acceptance_point === 'object'
    ? stage.acceptance_point as Record<string, unknown>
    : undefined
  const acceptNode = (acceptance === undefined ? null : str(acceptance.node))
    ?? (stageId === null ? null : findGateNodeByTitle(scope.rawNodes, new RegExp(`^\\[集成验收·${stageId.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\]$`)))
  const integrateNode = stageId === null
    ? null
    : findGateNodeByTitle(scope.rawNodes, new RegExp(`^\\[(?:集成联调|集成/联调)·${stageId.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\]$`))
  const waiting = roundTasks.filter(task => !isBridgeTaskComplete(scope, task.taskId)).map(task => task.taskId)
  const acceptStatus = stage === undefined ? null : (str(acceptance?.status) ?? null)
  const taskViews = roundTasks.map(task => buildBridgeTaskView(task, scope))
  return {
    round,
    stageId,
    taskIds: taskViews.map(task => task.taskId),
    tasks: taskViews,
    gates: buildRoundGateViews(round, waiting, integrateNode, acceptNode, stage, acceptStatus, scope.rawById),
  }
}

function buildBridgeRoundViews(
  tasks: readonly BridgeTaskMeta[],
  roundByTask: ReadonlyMap<number, number>,
  stagePlan: BridgeStagePlan,
  scope: BridgeTaskScope,
): GoalTreeBridgeRoundView[] {
  const rounds = groupTasksByRound(tasks, roundByTask)
  const views: GoalTreeBridgeRoundView[] = []
  for (const round of [...rounds.keys()].sort((a, b) => a - b)) {
    const roundTasks = (rounds.get(round) ?? []).slice().sort((a, b) => a.taskId - b.taskId)
    views.push(buildBridgeRoundView(round, roundTasks, stagePlan, scope))
  }
  return views
}

/** `bridge.acceptance`, or undefined on bridges that never recorded one. */
function readBridgeAcceptance(bridge: Record<string, unknown>): Record<string, unknown> | undefined {
  const acceptanceRaw = bridge.acceptance
  return acceptanceRaw !== null && typeof acceptanceRaw === 'object'
    ? acceptanceRaw as Record<string, unknown>
    : undefined
}

// Whole-tree gates: bridge.acceptance is the engine's recorded pointer set;
// the title scan covers older bridges whose acceptance block is absent.
function buildBridgeTreeGates(acceptance: Record<string, unknown> | undefined, scope: BridgeTaskScope): GoalTreeBridgeGateView[] {
  const integrateNode = (acceptance === undefined ? null : str(acceptance.integrate_node))
    ?? findGateNodeByTitle(scope.rawNodes, /^\[集成\/联调\]$/)
  const acceptNode = (acceptance === undefined ? null : str(acceptance.accept_node))
    ?? findGateNodeByTitle(scope.rawNodes, /^\[整体验收\]$/)
  const acceptanceStatus = acceptance === undefined ? null : str(acceptance.status)
  const conclusion = acceptance === undefined ? null : str(acceptance.conclusion)
  const allWaiting = scope.tasks.filter(task => !isBridgeTaskComplete(scope, task.taskId)).map(task => task.taskId)
  return [
    makeBridgeGate(
      scope.rawById,
      'tree-integrate', 'tree', 'integrate', integrateNode, null, allWaiting,
      integrateNode === null ? '该 run 尚无全树集成联调记录（不以等待或完成替代未知）' : null,
    ),
    makeBridgeGate(
      scope.rawById,
      'tree-accept', 'tree', 'accept', acceptNode,
      acceptanceStatus ?? 'unknown', allWaiting,
      acceptNode === null
        ? (acceptanceStatus === 'planned' ? '全树整体验收尚未开始（计划中）' : '该 run 尚无整体验收记录（不以等待或完成替代未知）')
        : conclusion === null ? null : `结论：${conclusion}`,
    ),
  ]
}

/** True when any ancestor of `id` is in `ids` (cycle-guarded). */
function hasAncestorIn(id: string, ids: ReadonlySet<string>, parentOf: ReadonlyMap<string, string | null>): boolean {
  let cursor = id
  const seen = new Set<string>()
  while (true) {
    const parent = parentOf.get(cursor) ?? null
    if (parent === null || seen.has(parent)) return false
    seen.add(parent)
    if (ids.has(parent)) return true
    cursor = parent
  }
}

/**
 * Gate node ids: `type=accept` containers, the bridge's title-signature gates,
 * and every node seated under one of them (the subtrees the cards must not
 * absorb).
 */
function collectBridgeGateNodes(
  rawNodes: readonly Record<string, unknown>[],
  parentOf: ReadonlyMap<string, string | null>,
): Set<string> {
  const gateNodes = new Set<string>()
  for (const node of rawNodes) {
    const id = str(node.id)
    const title = str(node.title)
    if (id === null) continue
    if ((str(node.type) ?? '') === 'accept') gateNodes.add(id)
    else if (title !== null && (/^\[集成验收·S\d+\]$/.test(title) || /^\[集成\/联调\]$/.test(title) || /^\[整体验收\]$/.test(title) || /^\[集成联调·S\d+\]$/.test(title))) gateNodes.add(id)
  }
  for (const node of rawNodes) {
    const id = str(node.id)
    if (id === null || gateNodes.has(id)) continue
    if (hasAncestorIn(id, gateNodes, parentOf)) gateNodes.add(id)
  }
  return gateNodes
}

/** True when the node sits below a task container (cycle-guarded). */
function isUnderTaskContainer(
  id: string,
  parentOf: ReadonlyMap<string, string | null>,
  containerIds: ReadonlySet<string>,
): boolean {
  return hasAncestorIn(id, containerIds, parentOf)
}

// Direct-goal nodes outside every task card / gate container (e.g. a PM
// derivation head) stay visible in their own section.
function collectBridgeOrphanNodeIds(
  rawNodes: readonly Record<string, unknown>[],
  goalRootId: string | null,
  scope: BridgeTaskScope,
  gateNodes: ReadonlySet<string>,
): string[] {
  return rawNodes
    .map(node => str(node.id))
    .filter((id): id is string => id !== null && id !== goalRootId)
    .filter(id => !scope.containerIds.has(id) && !scope.nodeTask.has(id) && !gateNodes.has(id) && !isUnderTaskContainer(id, scope.parentOf, scope.containerIds))
    .sort((a, b) => numericNodeId(a) - numericNodeId(b))
}

/** The `type=accept` container holding the whole-tree gates, if any. */
function resolveBridgeTreeContainerId(
  rawById: ReadonlyMap<string, Record<string, unknown>>,
  acceptance: Record<string, unknown> | undefined,
  gateNode: string | null,
): string | null {
  const chainContainer = acceptance === undefined ? null : str(acceptance.chain_container)
  const gateParent = gateNode === null ? null : (str(rawById.get(gateNode)?.parent) ?? null)
  const gateParentNode = gateParent === null ? undefined : rawById.get(gateParent)
  return chainContainer
    ?? (gateParent !== null && gateParentNode !== undefined && str(gateParentNode.type) === 'accept' ? gateParent : null)
}

/**
 * Project the bridge half of one run. Reads only already-loaded state
 * (`bridge.json` + raw tree nodes + the archive task phases + the ledger
 * index); never mutates and never writes.
 * @param bridge - parsed bridge.json, undefined when the run is not a bridge run.
 * @param rawNodes - tree.json's raw node array.
 * @param parentOf - node id → parent id.
 * @param taskPhases - archive task.json id → phase/lifecycle.
 * @param reportByRef - ledger entry id → parsed entry (stage evidence join).
 */
function buildBridgeView(
  bridge: Record<string, unknown> | undefined,
  rawNodes: readonly Record<string, unknown>[],
  parentOf: ReadonlyMap<string, string | null>,
  taskPhases: ReadonlyMap<number, GoalTreeTaskPhase>,
  reportByRef: ReadonlyMap<string, Record<string, unknown>>,
): GoalTreeBridgeView | undefined {
  const tasksRaw = bridgeShapedTasks(bridge)
  if (bridge === undefined || tasksRaw === undefined) return undefined
  const rawById = indexRawNodes(rawNodes)
  const goalRootId = resolveGoalRootId(bridge, rawNodes)
  const tasks = readBridgeTasks(tasksRaw, taskPhases)
  const { nodeTask, nodeRole } = mapBridgeNodes(rawNodes, rawById, tasks, bridge)
  const scope: BridgeTaskScope = {
    rawNodes,
    rawById,
    parentOf,
    tasks,
    taskById: new Map(tasks.map(task => [task.taskId, task])),
    containerIds: new Set(tasks.map(task => task.containerId).filter((id): id is string => id !== null)),
    nodeTask,
    nodeRole,
    stageEvidence: makeStageEvidence(rawById, reportByRef),
  }
  const roundByTask = resolveDependencyRounds(tasks, scope.taskById)
  const rounds = buildBridgeRoundViews(tasks, roundByTask, readBridgeStagePlan(bridge, roundByTask), scope)
  const acceptance = readBridgeAcceptance(bridge)
  const treeGates = buildBridgeTreeGates(acceptance, scope)
  const gateNodes = collectBridgeGateNodes(rawNodes, parentOf)
  const orphanNodeIds = collectBridgeOrphanNodeIds(rawNodes, goalRootId, scope, gateNodes)
  const gateNode = treeGates[0]?.nodeId ?? treeGates[1]?.nodeId ?? null
  const treeContainerId = resolveBridgeTreeContainerId(rawById, acceptance, gateNode)
  return { rounds, orphanNodeIds, gates: treeGates, treeContainerId }
}
//
// The bridge synthesizes a bridge node's task text through the frozen template
// in delivery-bridge.ps1's New-NodeTaskText (sole authoritative producer):
//   目标：完成「<标题>」的 <阶段> 阶段（<职责>）。需求文档：<rel>[；设计文档：<rel>、<rel>…][；归档：<归档名>]。…
// The parser below mirrors that template exactly (the same regexes the engine
// side's Get-NodeTaskBrief uses to re-extract segments). Any non-matching text
// — plain goal-tree tasks, legacy shapes, the pre-template "Execute TaskId…"
// English signature — returns null: zero-injection degradation, the strip
// keeps rendering the raw task line.

/** Bridge task head: the goal sentence with title, stage, and stage duty. */
const BRIDGE_TASK_HEAD = /^目标：完成「(?<title>.+?)」的 (?<stage>CTO|UX|DEV|QA) 阶段(?<duty>（[^）]*）)?。/
/** One `；`-delimited pointer segment (需求文档 / 设计文档 / 归档). */
const bridgeSegment = (name: string): RegExp => new RegExp(`${name}：(?<v>[^；。]+)`)

/** The pure parse product: doc pointers are archive-relative, pre-resolution. */
export interface ParsedNodeTask {
  goal: string
  stage: string
  duty: string | null
  reqRel: string | null
  designRels: string[]
  archiveName: string | null
}

/**
 * Decompose a bridge node's task text into its structured segments. Pure and
 * total: every non-matching input (null/empty/free text) returns null.
 * @param task - the node's task text verbatim from state/tree.json.
 */
export function parseNodeTask(task: string | null): ParsedNodeTask | null {
  if (task === null || task === '') return null
  if (task.startsWith('Execute TaskId')) return null // legacy pre-template signature
  const head = BRIDGE_TASK_HEAD.exec(task)
  if (head?.groups === undefined) return null
  const title = head.groups.title ?? ''
  const stage = head.groups.stage
  const duty = head.groups.duty ?? null
  const req = bridgeSegment('需求文档').exec(task)?.groups?.v?.trim()
  const designs = bridgeSegment('设计文档').exec(task)?.groups?.v
  const archive = bridgeSegment('归档').exec(task)?.groups?.v?.trim()
  return {
    goal: `完成「${title}」的 ${stage} 阶段${duty ?? ''}。`,
    stage,
    duty,
    reqRel: req === undefined || req === '' ? null : req,
    designRels: designs === undefined
      ? []
      : designs.split('、').map(d => d.trim()).filter(d => d !== ''),
    archiveName: archive === undefined || archive === '' ? null : archive,
  }
}

/**
 * Resolve one archive-relative doc pointer into a wire link: absolute path
 * under the run's archive root plus a host-side existence stat. Never throws —
 * an unreadable path simply reports exists:false.
 */
async function toDocLink(archiveRoot: string, rel: string): Promise<GoalTreeDocLink> {
  const abs = join(archiveRoot, ...rel.split('/'))
  const exists = await stat(abs).then(() => true, () => false)
  return { rel, abs, exists }
}

// --- UX mockup enumeration (ux-mockup-links) ----------------------------------
//
// The UX role's Phase 2.5 artifacts (rdd-ux references/mockup-generation.md)
// land in the task archive's design/mockups/ directory by convention:
// final.html (the finalized mockup — DEV's primary visual reference),
// index.html (the gallery page copied from the fixed template), direction
// artifacts (*.html / *.png), and images/ (image-source references). Only the
// spec .md is registered in task.json designDocs, so the mockups never appear
// in the node's task text — the host enumerates the conventional directory
// instead and the worker view renders the links as an extra chip row. Read-only
// and convention-based: a missing directory simply yields no chips.

/** Visual-artifact extensions surfaced from design/mockups/. */
const MOCKUP_EXTS = new Set(['.html', '.png'])
/** Display priority: the finalized mockup first, then the gallery page. */
const MOCKUP_PRIORITY = ['final.html', 'index.html']
/** Chip budget per node — priority files first, then the name-sorted rest. */
const MOCKUP_CAP = 8
/** Walk guard: directory entries visited per archive (pathological dirs). */
const MOCKUP_WALK_CAP = 256

/** Lower-cased extension of one file name ('' when bare). */
function extOf(name: string): string {
  const dot = name.lastIndexOf('.')
  return dot === -1 ? '' : name.slice(dot).toLowerCase()
}

/**
 * Enumerate one task archive's UX mockups — visual artifacts only
 * (manifest.json is the gallery's data source, not something to open).
 * Deterministic order: final.html, index.html, then the name-sorted rest,
 * capped at {@link MOCKUP_CAP}. Never throws: a missing or unreadable
 * design/mockups/ directory yields [].
 * @param archiveRoot - absolute path of `.rdd/changes/archive/<归档名>`.
 */
async function listMockupLinks(archiveRoot: string): Promise<GoalTreeDocLink[]> {
  const root = join(archiveRoot, 'design', 'mockups')
  const found: { rel: string; abs: string }[] = []
  const walk = async (dir: string, prefix: string, depth: number): Promise<void> => {
    const dirents = await readdir(dir, { withFileTypes: true }).catch(() => null)
    if (dirents === null) return
    for (const dirent of dirents) {
      if (found.length >= MOCKUP_WALK_CAP) return
      if (dirent.name.startsWith('.')) continue
      if (dirent.isDirectory()) {
        if (depth + 1 > 2) continue // mockups/ + images/ is the whole convention
        await walk(join(dir, dirent.name), `${prefix}${dirent.name}/`, depth + 1)
      } else if (dirent.isFile() && MOCKUP_EXTS.has(extOf(dirent.name))) {
        found.push({ rel: `design/mockups/${prefix}${dirent.name}`, abs: join(dir, dirent.name) })
      }
    }
  }
  await walk(root, '', 0)
  const rank = (rel: string): number => {
    const parts = rel.split('/')
    const index = MOCKUP_PRIORITY.indexOf(parts[parts.length - 1] ?? '')
    return index === -1 ? MOCKUP_PRIORITY.length : index
  }
  found.sort((a, b) => rank(a.rel) - rank(b.rel) || a.rel.localeCompare(b.rel))
  return found.slice(0, MOCKUP_CAP).map(f => ({ rel: f.rel, abs: f.abs, exists: true }))
}

// --- run aggregation cache (plugin-perf L2) ------------------------------------
//
// Per-run aggregation cache keyed by an mtime+size fingerprint over the run's
// state sources (manifest.json / state/tree.json / state/round-log.jsonl /
// state/planner.json / state/claims/*). A request re-stats only those few
// files; an unchanged fingerprint reuses the cached view verbatim — zero file
// re-reads, zero doc-link stats, zero mockup walks. A small TTL floor
// debounces even the fingerprint stats when the strip poll, liveness probes,
// and watcher scans land in a burst. Scope: the fingerprint covers run-state
// files only — archive-side doc/mockup appearance rides along the next
// tree.json write (every claim/settle/prune/graft rewrites it), never later
// than that.

/** Debounce floor between fingerprint re-stats of one run (ms). */
export const RUN_CACHE_TTL_MS = 2_000

let runCacheTtlMs = RUN_CACHE_TTL_MS

/**
 * Test seam for the smoke suite: shrink/expand the debounce floor (0 forces a
 * fingerprint re-stat on every call). Production code never calls this.
 */
export function setRunCacheTtlForTests(ms: number): void {
  runCacheTtlMs = ms
}

/** One cached run view plus the fingerprint and last-stat time guarding it. */
interface RunCacheEntry {
  fingerprint: string
  checkedAt: number
  /**
   * The aggregated view; null = the directory is not a run (cached so a
   * manifest landing inside the TTL window stays skipped until re-stat).
   */
  view: GoalTreeRunView | null
}

/** rootDir → run directory name → cache entry (vanished runs purged per pass). */
const runCache = new Map<string, Map<string, RunCacheEntry>>()

/** One file's fingerprint component: mtime+size, 'x' when absent. */
async function stampOf(file: string): Promise<string> {
  try {
    const info = await stat(file)
    return `${info.mtimeMs}:${info.size}`
  } catch {
    return 'x'
  }
}

/**
 * Compute one run's state-source fingerprint (plugin-perf L2): stat stamps of
 * the four fixed state files plus the sorted claims sidecars. Any write the
 * aggregation reads changes exactly one component.
 */
async function fingerprintRun(runDir: string): Promise<string> {
  const claimsDir = join(runDir, 'state', 'claims')
  const dirents = await readdir(claimsDir, { withFileTypes: true }).catch(() => null)
  const claimNames = dirents === null
    ? []
    : dirents.filter(d => d.isFile() && d.name.endsWith('.json')).map(d => d.name).sort()
  const parts = await Promise.all([
    stampOf(join(runDir, 'manifest.json')),
    stampOf(join(runDir, 'state', 'tree.json')),
    stampOf(join(runDir, 'state', 'round-log.jsonl')),
    stampOf(join(runDir, 'state', 'planner.json')),
    stampOf(join(runDir, 'state', 'direct.json')),
    stampOf(join(runDir, 'state')),
    stampOf(join(runDir, DELIVERED_MARKERS_FILE)),
    // bridge.json feeds the round/task-card aggregation (read-only): a graft or
    // settle write must invalidate the cached view, same as tree.json.
    stampOf(join(runDir, 'bridge.json')),
    ...claimNames.map(name => stampOf(join(claimsDir, name))),
  ])
  return parts.join('|')
}

/** The one-shot concurrent reads of one run directory. */
async function readRunInputs(runDir: string, stateDir: string) {
  const [manifest, tree, roundText, planner, claimDirents, ledgerText, bridge] = await Promise.all([
    readJson(join(runDir, 'manifest.json')),
    readJson(join(stateDir, 'tree.json')),
    readFile(join(stateDir, 'round-log.jsonl'), 'utf8').catch(() => ''), // no rounds started yet
    readJson(join(stateDir, 'planner.json')),
    readdir(join(stateDir, 'claims'), { withFileTypes: true }).catch(() => null),
    readFile(join(stateDir, 'ledger.jsonl'), 'utf8').catch(() => null), // report digest + lineage join
    readJson(join(runDir, 'bridge.json')), // read-only rounds/task cards/gate records (optional)
  ])
  return { manifest, tree, roundText, planner, claimDirents, ledgerText, bridge }
}

/** The subset of a dirent the claim-sidecar scan needs. */
interface ClaimDirentLike {
  name: string
  isFile: () => boolean
}

/** Session-binding sidecars: node id → claiming DSH session (legacy runs: empty). */
async function readClaimSessions(
  stateDir: string,
  claimDirents: readonly ClaimDirentLike[] | null,
): Promise<Map<string, string>> {
  const claimFiles = claimDirents === null ? [] : claimDirents.filter(d => d.isFile() && d.name.endsWith('.json'))
  const claimReads = await Promise.all(claimFiles.map(d => readJson(join(stateDir, 'claims', d.name))))
  const claimSession = new Map<string, string>()
  for (const claim of claimReads) {
    const nodeId = str(claim?.node_id)
    const sessionId = str(claim?.dsh_session_id)
    if (nodeId !== null && sessionId !== null) claimSession.set(nodeId, sessionId)
  }
  return claimSession
}

/** Node id → parent id plus the known-id set (first spelling wins). */
function indexTreeNodes(rawNodes: readonly Record<string, unknown>[]): {
  parentOf: Map<string, string | null>
  known: Set<string>
} {
  const parentOf = new Map<string, string | null>()
  const known = new Set<string>()
  for (const node of rawNodes) {
    const id = typeof node.id === 'string' ? node.id : null
    if (id === null) continue
    known.add(id)
    parentOf.set(id, typeof node.parent === 'string' ? node.parent : null)
  }
  return { parentOf, known }
}

/** One `type=rotate` ledger row projected into a withered-segment note. */
function readRotateNote(entry: Record<string, unknown>): { nodeId: string; fromSegment: number; reason: string } | null {
  if (str(entry.type) !== 'rotate') return null
  const nodeId = str(entry.node_id)
  const fromSegment = entry.from_segment
  const reason = str(entry.reason)
  if (nodeId === null || typeof fromSegment !== 'number' || reason === null) return null
  return { nodeId, fromSegment, reason }
}

interface LedgerJoins {
  /** node → from_segment → rotate reason (the honest withered rendering). */
  ledgerRotateNote: Map<string, Map<number, string>>
  /** entry_id → parsed ledger entry (report digests + stage evidence joins). */
  reportByRef: Map<string, Record<string, unknown>>
}

/**
 * Parse one ledger line; null on blank/corrupt lines (corruption is the
 * engine's quarantine domain — tolerated here exactly like the round-log fold).
 * Shared by every ledger join so the parse discipline cannot drift.
 */
function parseLedgerLine(line: string): Record<string, unknown> | null {
  const trimmed = line.trim()
  if (trimmed === '') return null
  try {
    return JSON.parse(trimmed) as Record<string, unknown>
  } catch {
    return null
  }
}

// One pass over the run's ledger builds two joins: per-node rotate reasons and
// per-node latest REPORT callbacks. Both degrade to empty on a missing/legacy
// ledger — the rendering then shows no lineage rows and no report block.
function readLedgerJoins(ledgerText: string | null): LedgerJoins {
  const ledgerRotateNote = new Map<string, Map<number, string>>()
  const reportByRef = new Map<string, Record<string, unknown>>()
  if (ledgerText === null) return { ledgerRotateNote, reportByRef }
  for (const line of ledgerText.split('\n')) {
    const entry = parseLedgerLine(line)
    if (entry === null) continue
    const entryId = str(entry.entry_id)
    if (entryId !== null) reportByRef.set(entryId, entry)
    const rotate = readRotateNote(entry)
    if (rotate === null) continue
    let bySeg = ledgerRotateNote.get(rotate.nodeId)
    if (bySeg === undefined) {
      bySeg = new Map<number, string>()
      ledgerRotateNote.set(rotate.nodeId, bySeg)
    }
    bySeg.set(rotate.fromSegment, rotate.reason)
  }
  return { ledgerRotateNote, reportByRef }
}

// Archive task phases (DESIGN/IMPL/VERIFY) date the QA column and the wait
// reasons; a missing/unparsable task.json degrades to phase=null (the client
// then falls back to the node's own ledger evidence, else 阶段未知).
async function readArchiveTaskPhases(
  bridge: Record<string, unknown> | undefined,
  repoRoot: string,
): Promise<Map<number, GoalTreeTaskPhase>> {
  const phases = new Map<number, GoalTreeTaskPhase>()
  const archivePath = str(bridge?.archive)
  if (archivePath === null) return phases
  const archiveAbs = isAbsolute(archivePath) ? archivePath : join(repoRoot, archivePath)
  const flowTasks = await readJson(join(archiveAbs, 'task.json'))
  if (flowTasks === undefined || !Array.isArray(flowTasks.tasks)) return phases
  for (const entry of flowTasks.tasks as unknown[]) {
    if (entry === null || typeof entry !== 'object') continue
    const task = entry as Record<string, unknown>
    const taskId = num(task.id, Number.NaN)
    if (!Number.isFinite(taskId)) continue
    phases.set(taskId, { phase: str(task.phase), lifecycle: str(task.lifecycle) })
  }
  return phases
}

/** Resolve one report artifact pointer (absolute / .rdd-rooted / archive-relative). */
async function resolveReportDoc(repoRoot: string, archiveRoot: string, rel: string): Promise<GoalTreeDocLink> {
  const abs = isAbsolute(rel)
    ? rel
    : rel.startsWith('.rdd/') || rel.startsWith('.rdd\\')
      ? join(repoRoot, ...rel.split(/[\\/]+/))
      : join(archiveRoot, ...rel.split(/[\\/]+/))
  const exists = await stat(abs).then(() => true, () => false)
  return { rel, abs, exists }
}

/** The node's latest accepted-entry ref (the engine's ledger tail pointer). */
function lastLedgerRefOf(node: Record<string, unknown>): string | null {
  const ledgerRefs = Array.isArray(node.ledger_refs)
    ? (node.ledger_refs as unknown[]).filter((r): r is string => typeof r === 'string' && r !== '')
    : []
  return ledgerRefs.length > 0 ? ledgerRefs[ledgerRefs.length - 1] ?? null : null
}

/** One report digest budget: verification chars (null = complete) + citation count. */
export interface ReportDigestCaps {
  /** Max verification characters; null keeps the complete text. */
  verification: number | null
  /** Citation chips to resolve (the ledger stays authoritative above it). */
  citations: number
}

/** Strip digest caps (the 成果 click-expand): one verification line + 8 chips. */
const STRIP_DIGEST_CAPS: ReportDigestCaps = { verification: MESSAGE_LINE_CAP, citations: 8 }

/** Detail-float caps (node-detail-float): full verification text + 64 citations. */
export const DETAIL_DIGEST_CAPS: ReportDigestCaps = { verification: null, citations: 64 }

/** Normalize one callback's validation grade (unknown shapes read as null). */
function validationOf(value: unknown): GoalTreeReportRow['validation'] {
  return value === 'valid' || value === 'downgraded' || value === 'invalid' ? value : null
}

/**
 * Project one ledger REPORT entry into a timeline row (node-detail-float):
 * the single extraction behind both the strip digest (caps 160/8) and the
 * detail float (full verification, 64 citations). `null` for audit rows and
 * every malformed shape — a report row never fabricates a callback.
 */
export async function digestOfEntry(
  repoRoot: string,
  archiveRoot: string,
  entry: Record<string, unknown>,
  refId: string,
  caps: ReportDigestCaps = STRIP_DIGEST_CAPS,
): Promise<GoalTreeReportRow | null> {
  if (str(entry.type) !== null) return null // audit rows carry no callback
  const callback = (entry.callback ?? {}) as Record<string, unknown>
  const citations = Array.isArray(callback.citations)
    ? (callback.citations as Record<string, unknown>[])
    : []
  const citationRels = citations
    .map(c => (typeof c?.ref === 'string' && c.ref !== '' ? c.ref : null))
    .filter((r): r is string => r !== null)
    .slice(0, caps.citations)
  const extras = (callback.extras ?? {}) as Record<string, unknown>
  const reworkRels: { round: number; rel: string }[] = []
  for (const [key, value] of Object.entries(extras)) {
    const m = /^rework_round(\d+)_report$/.exec(key)
    if (m === null) continue
    const rel = typeof value === 'string' && value !== '' ? value : null
    if (rel !== null) reworkRels.push({ round: Number.parseInt(m[1] ?? '0', 10), rel })
  }
  reworkRels.sort((a, b) => a.round - b.round)
  const fullReportRel = str(callback.full_report)
  const [fullReport, citationLinks, reworkLinks] = await Promise.all([
    fullReportRel === null ? Promise.resolve(null) : resolveReportDoc(repoRoot, archiveRoot, fullReportRel),
    Promise.all(citationRels.map(rel => resolveReportDoc(repoRoot, archiveRoot, rel))),
    Promise.all(reworkRels.map(r => resolveReportDoc(repoRoot, archiveRoot, r.rel))),
  ])
  const rawVerification = typeof extras.verification === 'string' ? extras.verification.replace(/\s+/g, ' ').trim() : ''
  const verification = rawVerification === ''
    ? null
    : caps.verification === null ? rawVerification : rawVerification.slice(0, caps.verification)
  return {
    kind: 'report',
    entryId: refId,
    worker: str(entry.worker),
    verdict: str(callback.verdict),
    confidence: typeof callback.confidence === 'number' && Number.isFinite(callback.confidence) ? callback.confidence : null,
    summary: str(callback.summary),
    verification,
    nextSuggestion: str(callback.next_suggestion),
    reportedAt: str(entry.reported_at),
    validation: validationOf(callback.validation),
    fullReport,
    citations: citationLinks,
    reworkReports: reworkLinks,
  }
}

/**
 * One report digest (click-expandable 成果) joined from the ledger tail ref.
 * Thin wrapper over {@link digestOfEntry} with the strip's original budget, so
 * the strip's wire shape and behavior stay byte-identical.
 */
async function buildReportDigest(
  repoRoot: string,
  reportByRef: ReadonlyMap<string, Record<string, unknown>>,
  archiveRoot: string,
  refId: string | null,
): Promise<GoalTreeReportDigest | null> {
  if (refId === null) return null
  const entry = reportByRef.get(refId)
  if (entry === undefined) return null
  const row = await digestOfEntry(repoRoot, archiveRoot, entry, refId, STRIP_DIGEST_CAPS)
  if (row === null) return null
  return {
    entryId: row.entryId,
    worker: row.worker,
    verdict: row.verdict,
    confidence: row.confidence,
    summary: row.summary,
    verification: row.verification,
    fullReport: row.fullReport,
    citations: row.citations,
    reworkReports: row.reworkReports,
  }
}

/** One audit row (planner-side ledger entry) projected for the timeline. */
function auditRowOf(entry: Record<string, unknown>, entryId: string): GoalTreeAuditRow {
  const fromSegment = entry.from_segment
  const toSegment = entry.to_segment
  return {
    kind: 'audit',
    entryId,
    action: str(entry.type) ?? 'unknown',
    worker: str(entry.worker),
    at: str(entry.at),
    reason: str(entry.reason) ?? str(entry.failure_ref) ?? str(entry.trigger),
    from: str(entry.from),
    fromSegment: typeof fromSegment === 'number' && Number.isFinite(fromSegment) ? fromSegment : null,
    toSegment: typeof toSegment === 'number' && Number.isFinite(toSegment) ? toSegment : null,
  }
}

/**
 * One node's ledger trail in TRUE ledger order (node-detail-float): report
 * callbacks and planner audit rows (redo / reset / rotate / unknown types)
 * interleaved exactly as written — the rework story must not be re-sorted.
 * Entry ids are mandatory (a row without one cannot be inspected), and a
 * missing/corrupt ledger degrades to an empty trail.
 */
export function readNodeHistory(ledgerText: string | null, nodeId: string): NodeHistoryRow[] {
  if (ledgerText === null) return []
  const rows: NodeHistoryRow[] = []
  for (const line of ledgerText.split('\n')) {
    const entry = parseLedgerLine(line)
    if (entry === null || str(entry.node_id) !== nodeId) continue
    const entryId = str(entry.entry_id)
    if (entryId === null) continue
    rows.push({ kind: str(entry.type) === null ? 'report' : 'audit', entryId, entry })
  }
  return rows
}

/** One raw history row: the kind marker plus the parsed ledger record. */
export interface NodeHistoryRow {
  kind: 'report' | 'audit'
  entryId: string
  entry: Record<string, unknown>
}

/** Resolve one node's raw trail into displayable rows (order preserved). */
async function buildNodeHistory(
  repoRoot: string,
  archiveRoot: string,
  rows: readonly NodeHistoryRow[],
): Promise<Array<GoalTreeReportRow | GoalTreeAuditRow>> {
  const resolved = await Promise.all(rows.map(row => row.kind === 'report'
    ? digestOfEntry(repoRoot, archiveRoot, row.entry, row.entryId, DETAIL_DIGEST_CAPS)
    : Promise.resolve(auditRowOf(row.entry, row.entryId))))
  return resolved.filter((row): row is GoalTreeReportRow | GoalTreeAuditRow => row !== null)
}

/**
 * Build one node's complete detail view (node-detail-float) from the engine's
 * own on-disk state — the read-only projection the float renders. The node and
 * its already-resolved doc chips come from the cached aggregation; the ledger
 * trail and the archive root are read directly (bridge archive_rel first, then
 * the task template's archive / the run-id convention). A missing run or node
 * answers null (the float's "node vanished" empty state) and an unreadable
 * ledger degrades to an empty trail — never an error.
 * @param repoRoot - absolute repository root.
 * @param runId - goal-tree run id.
 * @param nodeId - node id within the run.
 */
export async function buildNodeDetailView(
  repoRoot: string,
  runId: string,
  nodeId: string,
): Promise<GoalNodeDetailView | null> {
  const rootDir = join(repoRoot, '.rdd', 'goal-trees')
  const { runs } = await aggregateGoalTrees(rootDir, repoRoot)
  const run = runs.find(candidate => candidate.runId === runId)
  const node = run === undefined ? undefined : run.nodes.find(candidate => candidate.id === nodeId)
  if (node === undefined) return null
  const [ledgerText, bridgeArchive] = await Promise.all([
    readLedgerText(rootDir, runId),
    readBridgeArchiveDir(rootDir, runId),
  ])
  const parsed = parseNodeTask(node.task)
  const archiveRoot = bridgeArchive
    ?? join(repoRoot, '.rdd', 'changes', 'archive', parsed?.archiveName ?? runId.replace(/^deliver-/, ''))
  const history = await buildNodeHistory(repoRoot, archiveRoot, readNodeHistory(ledgerText, nodeId))
  const reports = history.filter((row): row is GoalTreeReportRow => row.kind === 'report')
  return {
    id: node.id,
    parent: node.parent,
    title: node.title,
    type: node.type,
    status: node.status,
    duty: node.duty,
    role: node.role,
    depth: node.depth,
    claimedBy: node.claimedBy,
    claimSessionId: node.claimSessionId,
    claimedAt: node.claimedAt,
    reportedAt: node.reportedAt,
    settledAt: node.settledAt,
    prunedAt: node.prunedAt,
    verdict: node.verdict,
    confidence: node.confidence,
    settledNote: node.settledNote,
    prunedReason: node.prunedReason,
    note: node.note,
    docs: node.docs,
    latest: reports.length > 0 ? reports[reports.length - 1] ?? null : null,
    history,
  }
}

/** Wake-rotation lineage rows (segment 1 = the active generation). */
function buildLineageRows(
  ledgerRotateNote: ReadonlyMap<string, Map<number, string>>,
  nodeId: string,
  segment: number,
): GoalTreeSegmentRow[] {
  if (segment <= 1) return []
  const bySeg = ledgerRotateNote.get(nodeId)
  const rows: GoalTreeSegmentRow[] = []
  for (let i = 1; i <= segment; i++) {
    rows.push({ segment: i, active: i === segment, note: i === segment ? null : bySeg?.get(i) ?? null })
  }
  return rows
}

/** One mockup enumeration per archive per aggregate call (promise-cached). */
function mockupLinksFor(
  cache: Map<string, Promise<GoalTreeDocLink[]>>,
  archiveRoot: string,
): Promise<GoalTreeDocLink[]> {
  let pending = cache.get(archiveRoot)
  if (pending === undefined) {
    pending = listMockupLinks(archiveRoot)
    cache.set(archiveRoot, pending)
  }
  return pending
}

/**
 * node-doc-links resolutions for one node: decompose a bridge-shaped task into
 * structured slots (goal sentence + doc pointers). Archive root resolution
 * prefers the template's own 归档 segment, falling back to the frozen
 * deliver-<archive> run-id convention.
 */
async function resolveNodeDocs(
  parsed: ParsedNodeTask,
  archiveRoot: string,
  mockupCache: Map<string, Promise<GoalTreeDocLink[]>>,
): Promise<GoalTreeNodeDocs> {
  const requirement = parsed.reqRel !== null ? toDocLink(archiveRoot, parsed.reqRel) : Promise.resolve(null)
  const designs = Promise.all(parsed.designRels.map(rel => toDocLink(archiveRoot, rel)))
  const mockups = mockupLinksFor(mockupCache, archiveRoot)
  const [requirementLink, designLinks, mockupLinks] = await Promise.all([requirement, designs, mockups])
  return {
    goal: parsed.goal,
    stage: parsed.stage,
    duty: parsed.duty,
    requirement: requirementLink,
    designs: designLinks,
    mockups: mockupLinks,
  }
}

/** Per-node projection inputs shared by the aggregate's node jobs. */
interface RunNodeContext {
  runId: string
  repoRoot: string
  known: ReadonlySet<string>
  parentOf: ReadonlyMap<string, string | null>
  claimSession: ReadonlyMap<string, string>
  ledgerRotateNote: ReadonlyMap<string, Map<number, string>>
  reportByRef: ReadonlyMap<string, Record<string, unknown>>
  counts: GoalTreeRunView['counts']
  mockupCache: Map<string, Promise<GoalTreeDocLink[]>>
  nodes: GoalTreeNodeView[]
  docJobs: Promise<void>[]
  reportJobs: Promise<void>[]
}

/** Build one wire node from its raw tree.json record (every field coalesced). */
function buildNodeView(node: Record<string, unknown>, id: string, ctx: RunNodeContext): GoalTreeNodeView {
  const dependsOn = Array.isArray(node.depends_on)
    ? (node.depends_on as unknown[]).filter((d): d is string => typeof d === 'string' && ctx.known.has(d) && d !== id)
    : []
  const confidenceRaw = node.last_confidence
  const wakeCountRaw = node.wake_count
  const wakeMaxRaw = node.wake_max
  const segmentRaw = node.segment
  const wakeTotalRaw = node.wake_total
  return {
    id,
    parent: ctx.parentOf.get(id) ?? null,
    title: typeof node.title === 'string' ? node.title : id,
    task: str(node.task),
    docs: null,
    type: str(node.type),
    status: typeof node.status === 'string' ? node.status : 'pending',
    claimedBy: str(node.claimed_by),
    verdict: str(node.last_verdict),
    confidence: typeof confidenceRaw === 'number' && Number.isFinite(confidenceRaw) ? confidenceRaw : null,
    claimSessionId: ctx.claimSession.get(id) ?? null,
    blockedBy: dependsOn,
    wakeCount: typeof wakeCountRaw === 'number' && Number.isFinite(wakeCountRaw) ? wakeCountRaw : 0,
    wakeMax: typeof wakeMaxRaw === 'number' && Number.isFinite(wakeMaxRaw) ? wakeMaxRaw : null,
    segment: typeof segmentRaw === 'number' && Number.isFinite(segmentRaw) && segmentRaw > 0 ? segmentRaw : 1,
    wakeTotal: typeof wakeTotalRaw === 'number' && Number.isFinite(wakeTotalRaw) ? wakeTotalRaw : null,
    lineage: [],
    report: null,
    duty: str(node.duty),
    role: str(node.role),
    depth: depthOf(id, ctx.parentOf),
    settledNote: str(node.settled_note),
    prunedReason: str(node.pruned_reason),
    note: str(node.note),
    claimedAt: str(node.claimed_at),
    reportedAt: str(node.reported_at),
    settledAt: str(node.settled_at),
    prunedAt: str(node.pruned_at),
  }
}

/** The five-state census counts WORK nodes only (goal/sub/accept are structure). */
function countNodeStatus(counts: GoalTreeRunView['counts'], status: string): void {
  if (status === 'pending') counts.pending += 1
  else if (status === 'claimed') counts.claimed += 1
  else if (status === 'reported') counts.reported += 1
  else if (status === 'done') counts.done += 1
  else if (status === 'pruned') counts.pruned += 1
}

/** Queue the node's report digest join (resolved against the archive root). */
function queueReportJob(nodeView: GoalTreeNodeView, node: Record<string, unknown>, ctx: RunNodeContext): void {
  const parsed = parseNodeTask(nodeView.task)
  const archiveName = parsed?.archiveName ?? ctx.runId.replace(/^deliver-/, '')
  const archiveRoot = join(ctx.repoRoot, '.rdd', 'changes', 'archive', archiveName)
  ctx.reportJobs.push(buildReportDigest(ctx.repoRoot, ctx.reportByRef, archiveRoot, lastLedgerRefOf(node)).then(digest => {
    nodeView.report = digest
    return undefined
  }))
}

/** Queue the node's doc-link resolution (non-bridge tasks parse to null: no rows). */
function queueDocJob(nodeView: GoalTreeNodeView, ctx: RunNodeContext): void {
  const parsed = parseNodeTask(nodeView.task)
  if (parsed === null) return
  const archiveName = parsed.archiveName ?? ctx.runId.replace(/^deliver-/, '')
  const archiveRoot = join(ctx.repoRoot, '.rdd', 'changes', 'archive', archiveName)
  ctx.docJobs.push(resolveNodeDocs(parsed, archiveRoot, ctx.mockupCache).then(docs => {
    nodeView.docs = docs
  }))
}

/** Project one raw tree node into the view list and queue its async joins. */
function queueRunNode(node: Record<string, unknown>, ctx: RunNodeContext): void {
  const id = typeof node.id === 'string' ? node.id : null
  if (id === null) return
  const status = typeof node.status === 'string' ? node.status : 'pending'
  const type = str(node.type)
  if (type !== 'goal' && type !== 'sub' && type !== 'accept') countNodeStatus(ctx.counts, status)
  const nodeView = buildNodeView(node, id, ctx)
  ctx.nodes.push(nodeView)
  nodeView.lineage = buildLineageRows(ctx.ledgerRotateNote, id, nodeView.segment)
  queueReportJob(nodeView, node, ctx)
  queueDocJob(nodeView, ctx)
}

/** Tree mtime fallback when tree.json carries no updated_at. */
async function readUpdatedAt(tree: Record<string, unknown> | undefined, stateDir: string): Promise<string | null> {
  const updatedAt = str(tree?.updated_at)
  if (updatedAt !== null) return updatedAt
  try {
    return new Date((await stat(join(stateDir, 'tree.json'))).mtimeMs).toISOString()
  } catch {
    return null
  }
}

/** Everything {@link buildRunView} needs beyond the manifest itself. */
interface RunViewParts {
  runId: string
  roundsUsed: number
  openRound: number | null
  updatedAt: string | null
  nodes: GoalTreeNodeView[]
  counts: GoalTreeRunView['counts']
  planner: Record<string, unknown> | undefined
  bridge: GoalTreeBridgeView | undefined
}

function buildRunView(manifest: Record<string, unknown>, parts: RunViewParts): GoalTreeRunView {
  const budget = (manifest.budget ?? {}) as Record<string, unknown>
  const concluded = (manifest.concluded ?? null) as Record<string, unknown> | null
  return {
    runId: parts.runId,
    state: str(manifest.state) ?? 'running',
    goal: str(manifest.goal) ?? '',
    outcome: concluded === null ? null : str(concluded.outcome),
    createdBy: str(manifest.created_by),
    createdAt: str(manifest.created_at),
    updatedAt: parts.updatedAt,
    maxRounds: num(budget.max_rounds, 0),
    maxNodes: num(budget.max_nodes, 0),
    roundsUsed: parts.roundsUsed,
    openRound: parts.openRound,
    counts: parts.counts,
    nodes: orderOutlineNodes(parts.nodes),
    plannerSessionId: str(parts.planner?.dsh_session_id),
    bridge: parts.bridge,
  }
}

/**
 * Aggregate ONE run directory (plugin-perf L1): every read the old serial
 * pipeline issued — manifest, tree, round log, planner sidecar, all claim
 * sidecars, every node's doc links and mockup walks — now runs concurrently
 * (runs against each other via {@link aggregateGoalTrees}, files within the
 * run via Promise.all). Output and tolerance are identical to the serial
 * pipeline: a missing manifest skips the run (null), missing pieces degrade
 * to empty.
 */
async function aggregateOneRun(rootDir: string, dirName: string, repoRoot: string): Promise<GoalTreeRunView | null> {
  const runDir = join(rootDir, dirName)
  const stateDir = join(runDir, 'state')
  const inputs = await readRunInputs(runDir, stateDir)
  if (inputs.manifest === undefined) return null // not a run directory
  const runId = str(inputs.manifest.run_id) ?? dirName
  const rawNodes = Array.isArray(inputs.tree?.nodes) ? (inputs.tree?.nodes as Record<string, unknown>[]) : []
  const { roundsUsed, openRound } = foldRoundLog(inputs.roundText.split('\n'))
  const { parentOf, known } = indexTreeNodes(rawNodes)
  const { ledgerRotateNote, reportByRef } = readLedgerJoins(inputs.ledgerText)
  const claimSession = await readClaimSessions(stateDir, inputs.claimDirents)
  const taskPhases = await readArchiveTaskPhases(inputs.bridge, repoRoot)
  const bridgeView = buildBridgeView(inputs.bridge, rawNodes, parentOf, taskPhases, reportByRef)
  const ctx: RunNodeContext = {
    runId,
    repoRoot,
    known,
    parentOf,
    claimSession,
    ledgerRotateNote,
    reportByRef,
    counts: { pending: 0, claimed: 0, reported: 0, done: 0, pruned: 0 },
    mockupCache: new Map<string, Promise<GoalTreeDocLink[]>>(),
    nodes: [],
    docJobs: [],
    reportJobs: [],
  }
  for (const node of rawNodes) queueRunNode(node, ctx)
  if (ctx.docJobs.length > 0) await Promise.all(ctx.docJobs)
  if (ctx.reportJobs.length > 0) await Promise.all(ctx.reportJobs)
  const updatedAt = await readUpdatedAt(inputs.tree, stateDir)
  const view = buildRunView(inputs.manifest, {
    runId,
    roundsUsed,
    openRound,
    updatedAt,
    nodes: ctx.nodes,
    counts: ctx.counts,
    planner: inputs.planner,
    bridge: bridgeView,
  })
  const direct = await readJson(join(stateDir, 'direct.json'))
  if (Array.isArray(direct?.jobs)) {
    const markers = await readDeliveredMarkers(runDir)
    view.direct = (direct.jobs as DirectJob[]).filter(job => job?.id).map(job => ({
      ...job, delivered: markers.has(`direct ${job.id}-${job.status}`),
    }))
  }
  view.waiting = (await readdir(stateDir).catch(() => [] as string[]))
    .flatMap(name => /^wait-n[0-9]+\.json$/.test(name) ? [name.slice(5, -5)] : [])
  return view
}

/**
 * Aggregate every run directory under the goal-trees root. Runs aggregate
 * concurrently (plugin-perf L1) behind the per-run mtime-fingerprint cache
 * (plugin-perf L2); both layers are invisible to the output — same views,
 * same order, same tolerance.
 * @param rootDir - absolute path of `<repoRoot>/.rdd/goal-trees`.
 * @param repoRootOverride - explicit repository root for doc-pointer
 * resolution (node-doc-links); defaults to the two-level parent of rootDir,
 * which is exactly `<repoRoot>` for the standard `.rdd/goal-trees` layout.
 * @returns runs sorted running-first then most recently updated; empty when the
 * directory is missing (a project with no goal-tree activity).
 */
export async function aggregateGoalTrees(rootDir: string, repoRootOverride?: string): Promise<{ runs: GoalTreeRunView[] }> {
  const repoRoot = repoRootOverride !== undefined ? repoRootOverride : dirname(dirname(rootDir))
  const dirents = await readdir(rootDir, { withFileTypes: true }).catch(() => null)
  if (dirents === null) return { runs: [] } // no .rdd/goal-trees at all: nothing to show

  const names = dirents
    .filter(dirent => dirent.isDirectory() && !dirent.name.startsWith('_') && !dirent.name.startsWith('.'))
    .map(dirent => dirent.name)

  const byName = runCache.get(rootDir) ?? new Map<string, RunCacheEntry>()
  const views = await Promise.all(names.map(async name => {
    const cached = byName.get(name)
    // Debounce floor: inside the window the cached view is served as-is, no
    // stats at all (checkedAt deliberately NOT bumped here so a poll cadence
    // faster than the floor cannot starve the re-stat).
    if (cached !== undefined && Date.now() - cached.checkedAt < runCacheTtlMs) return cached.view
    const fingerprint = await fingerprintRun(join(rootDir, name))
    if (cached !== undefined && cached.fingerprint === fingerprint) {
      cached.checkedAt = Date.now()
      return cached.view
    }
    const view = await aggregateOneRun(rootDir, name, repoRoot)
    byName.set(name, { fingerprint, checkedAt: Date.now(), view })
    return view
  }))
  // Purge entries of runs that vanished (archived/moved out) and keep the map.
  const present = new Set(names)
  for (const name of byName.keys()) {
    if (!present.has(name)) byName.delete(name)
  }
  runCache.set(rootDir, byName)

  const runs = views.filter((view): view is GoalTreeRunView => view !== null)
  runs.sort((a, b) => {
    const rank = (run: GoalTreeRunView): number => (run.state === 'running' ? 0 : 1)
    if (rank(a) !== rank(b)) return rank(a) - rank(b)
    return (b.updatedAt ?? '').localeCompare(a.updatedAt ?? '')
  })
  return { runs }
}

/**
 * Read one node's claim-sidecar session binding DIRECTLY (the liveness
 * shortcut, plugin-perf L2): `<rootDir>/<runId>/state/claims/<nodeId>.json`
 * → its dsh_session_id, with zero aggregation. Mirrors the aggregate join's
 * discipline: the sidecar's own node_id must agree with the queried node
 * (the join keys by content), and every missing/corrupt/malformed shape
 * returns null (the caller reports "unknown", never an error).
 * @param rootDir - absolute path of `<repoRoot>/.rdd/goal-trees`.
 */
export async function readClaimSession(rootDir: string, runId: string, nodeId: string): Promise<string | null> {
  const claim = await readJson(join(rootDir, runId, 'state', 'claims', `${nodeId}.json`))
  if (claim === undefined) return null
  if (str(claim.node_id) !== nodeId) return null
  return str(claim.dsh_session_id)
}

// --- wire projection (plugin-perf L3) ------------------------------------------
//
// The /runs endpoint's default payload: run summaries plus slim nodes. The
// strip renders ONE run per session; the full every-run-every-field payload
// (task texts, doc links with absolute paths, mockup chips) was ~111KB per
// poll. The default now carries full detail ONLY for runs with a LIVE
// dsh-bound claim (the run some worker session renders NOW — its view needs
// the task text and doc chips; the live-claim rule itself lives in
// ./index.ts where the agents registry is); every other run — including
// concluded runs whose claim sidecars outlived their sessions — ships a
// summary: all run-level scalars (state/census/budget — the bar header)
// plus per-node census fields (the view-gating join needs claimSessionId,
// the tree list needs id/title/status/owner/depth). The heavy per-node
// fields (task text, docs, verdict, confidence) are omitted; the additive
// `detail` marker flags the shape and the `?run=<id>` detail parameter
// returns that one run in full. Old clients stay functional on the default
// payload (every field they read is present — slim nodes merely degrade the
// tree list's tooltip to the title); new clients backfill `?run=` for a
// slim run they expand.

/** The wire node shape: every heavy field optional (absent on slim runs). */
export type GoalTreeWireNode = Omit<
  GoalTreeNodeView,
  | 'task' | 'docs' | 'verdict' | 'confidence' | 'report'
  | 'settledNote' | 'prunedReason' | 'note'
  | 'claimedAt' | 'reportedAt' | 'settledAt' | 'prunedAt'
> &
  Partial<Pick<
    GoalTreeNodeView,
    'task' | 'docs' | 'verdict' | 'confidence' | 'report'
    | 'settledNote' | 'prunedReason' | 'note'
    | 'claimedAt' | 'reportedAt' | 'settledAt' | 'prunedAt'
  >>

/** The wire run shape: same run-level scalars, nodes possibly slim, detail marker. */
export interface GoalTreeWireRun extends Omit<GoalTreeRunView, 'nodes'> {
  nodes: GoalTreeWireNode[]
  /** false = this run's nodes are slim (fetch `?run=<id>` for full detail). */
  detail: boolean
}

/**
 * Project one aggregated run into its wire shape (plugin-perf L3). Default
 * detail rule (the pure fallback): a run with ANY dsh-bound claim ships
 * full. The /runs route OVERRIDES this with the live-claim rule
 * (hasLiveClaimSession in ./index.ts): only a claim whose session still
 * resolves in the agents registry forces full detail — historical claims of
 * dead sessions ship slim (no session renders them as its worker view), which
 * is what actually shrinks the default payload on repos with many concluded
 * runs. The explicit `detail` argument wins either way (the `?run=` detail
 * route always asks full). Pure: the aggregated input is never mutated
 * (fresh objects out).
 */
export function projectRunView(run: GoalTreeRunView, detail?: boolean): GoalTreeWireRun {
  const wantDetail = detail ?? run.nodes.some(node => node.claimSessionId !== null)
  if (wantDetail) return { ...run, nodes: [...run.nodes], detail: true }
  return {
    ...run,
    nodes: run.nodes.map(node => ({
      id: node.id,
      parent: node.parent,
      title: node.title,
      type: node.type,
      status: node.status,
      claimedBy: node.claimedBy,
      claimSessionId: node.claimSessionId,
      blockedBy: node.blockedBy,
      wakeCount: node.wakeCount,
      wakeMax: node.wakeMax,
      segment: node.segment,
      wakeTotal: node.wakeTotal,
      // lineage rows are light too (tree+ledger join, no stats) — the honest
      // withered rendering stays visible on slim runs; the report digest and
      // doc links remain detail-only (they carry absolute paths + stats).
      lineage: node.lineage,
      duty: node.duty,
      // role is a short scalar (~15 chars) of the same weight as duty — it must
      // ride the slim payload or the fallback dies exactly where it is needed
      // (pending/done runs viewed by the planner, i.e. the original incident).
      role: node.role,
      depth: node.depth,
    })),
    detail: false,
  }
}

/**
 * Read one run's ledger text; null when the ledger is absent (a missing
 * ledger yields no entries — the run is skipped, never an error). Exported for
 * the node-detail route (a single node's trail without re-aggregating reads).
 * @param rootDir - absolute path of `<repoRoot>/.rdd/goal-trees`.
 */
export async function readLedgerText(rootDir: string, runId: string): Promise<string | null> {
  try {
    return await readFile(join(rootDir, runId, 'state', 'ledger.jsonl'), 'utf8')
  } catch {
    return null
  }
}

/**
 * Project one ledger line into a report entry; null on blank, corrupt, or
 * id-less lines (corruption is the engine's quarantine domain — tolerated
 * here exactly like the round-log fold).
 */
function parseLedgerEntry(line: string, runId: string): GoalTreeReportEntry | null {
  const trimmed = line.trim()
  if (trimmed === '') return null
  let entry: Record<string, unknown>
  try {
    entry = JSON.parse(trimmed) as Record<string, unknown>
  } catch {
    return null
  }
  const entryId = str(entry.entry_id)
  const nodeId = str(entry.node_id)
  if (entryId === null || nodeId === null) return null
  // type-carrying entries are planner-side audit rows (type=redo,
  // inplace-redo-session-reuse), not worker reports — the watcher must not
  // deliver them as callbacks (the engine's Get-LedgerStats applies the same
  // guard). Legacy entries carry no type and pass unchanged.
  if (str(entry.type) !== null) return null
  const callback = (entry.callback ?? {}) as Record<string, unknown>
  const citations = Array.isArray(callback.citations)
    ? (callback.citations as Record<string, unknown>[])
    : []
  const citationRefs = citations
    .map(c => (typeof c?.ref === 'string' && c.ref !== '' ? c.ref : null))
    .filter((r): r is string => r !== null)
    .slice(0, 3)
  const extras = (callback.extras ?? {}) as Record<string, unknown>
  const verificationRaw = typeof extras.verification === 'string' ? extras.verification.replace(/\s+/g, ' ').trim() : ''
  return {
    runId,
    entryId,
    nodeId,
    ...(entry.auto_advance === true ? { autoAdvance: true } : {}),
    worker: str(entry.worker),
    verdict: str(callback.verdict),
    confidence: typeof callback.confidence === 'number' && Number.isFinite(callback.confidence) ? callback.confidence : null,
    summary: str(callback.summary),
    reportedAt: str(entry.reported_at),
    citationCount: citations.length,
    citationRefs,
    fullReport: str(callback.full_report),
    verification: verificationRaw === '' ? null : verificationRaw.slice(0, MESSAGE_LINE_CAP),
  }
}

/**
 * Collect every ledger report entry across the runs of one goal-trees root —
 * the watcher's input for Planner callbacks. Run ledgers are read
 * concurrently (plugin-perf L1; the run list itself comes back from the
 * aggregation cache); per-line projection lives in {@link parseLedgerEntry};
 * corrupt lines are skipped (the engine quarantines them); a missing ledger
 * yields no entries.
 * @param rootDir - absolute path of `<repoRoot>/.rdd/goal-trees`.
 */
export async function collectReportEntries(rootDir: string): Promise<GoalTreeReportEntry[]> {
  const { runs } = await aggregateGoalTrees(rootDir)
  const ledgers = await Promise.all(runs.map(run => readLedgerText(rootDir, run.runId)))
  const entries: GoalTreeReportEntry[] = []
  runs.forEach((run, index) => {
    const ledger = ledgers[index] ?? null
    if (ledger === null) return
    for (const line of ledger.split('\n')) {
      const entry = parseLedgerEntry(line, run.runId)
      if (entry !== null) entries.push(entry)
    }
  })
  return entries
}

/**
 * The artifact-location line for the Planner callback message
 * (planner-callback-handoff): `Changes: N (first 3 refs) / Doc: <full_report> /
 * Verified: <digest>` — the Planner judges a settle from this one message,
 * without consulting the ledger. Missing slots render as `none` (legacy
 * entries degrade visibly instead of silently). Line capped at
 * {@link MESSAGE_LINE_CAP} chars, continuing the summary's compact discipline.
 * Pure so it lives beside the extraction (client-side safe, smoke-testable).
 * @param entry - one collected report entry.
 */
export function artifactLine(entry: GoalTreeReportEntry): string {
  const changes = entry.citationCount > 0
    ? `${entry.citationCount}${entry.citationRefs.length > 0 ? ` (${entry.citationRefs.join(', ')})` : ''}`
    : 'none'
  const line = `Artifacts: Changes: ${changes} / Doc: ${entry.fullReport ?? 'none'} / Verified: ${entry.verification ?? 'none'}`
  return line.length > MESSAGE_LINE_CAP ? `${line.slice(0, MESSAGE_LINE_CAP - 1)}…` : line
}

/**
 * Resolve one run's archive root from the bridge's own record
 * (`<runDir>/bridge.json` → `archive_rel`, written at promulgate). The unified
 * decision ledger lives at the ARCHIVE root, NOT the run dir
 * (planner-midrun-derive: 账本是长期分析资产、归档是长期载体) — the watcher
 * must read the very source the engine writes, or auto-mode escalation
 * delivery breaks silently. Null when the run carries no bridge.json
 * (plain goal-tree runs — the caller then falls back to the pre-migration
 * run-dir location).
 * @param rootDir - absolute path of `<repoRoot>/.rdd/goal-trees`.
 */
export async function readBridgeArchiveDir(rootDir: string, runId: string): Promise<string | null> {
  const bridge = await readJson(join(rootDir, runId, 'bridge.json'))
  const archiveRel = bridge === undefined ? null : str(bridge.archive_rel)
  if (archiveRel === null) return null
  if (isAbsolute(archiveRel)) return archiveRel
  return join(dirname(dirname(rootDir)), ...archiveRel.split(/[\\/]+/).filter(segment => segment !== ''))
}

/**
 * Read one run's decision-ledger text plus the file it came from; text null
 * when absent (a run without pure auto mode — the default — writes no
 * ledger). Archive-level first (the single standard), legacy run-dir second
 * (pre-migration AutoMode runs wrote the ledger beside the run state); the
 * first readable candidate wins, and a missing ledger yields no entries
 * instead of an error. The resolved source path feeds the cross-run
 * once-per-ledger dedup in {@link collectDecisionEntries}.
 */
async function readDecisionsText(rootDir: string, runId: string): Promise<{ text: string | null; source: string | null }> {
  const runDir = join(rootDir, runId)
  const archiveDir = await readBridgeArchiveDir(rootDir, runId)
  const candidates = [
    ...(archiveDir === null ? [] : [join(archiveDir, 'decisions.jsonl')]),
    join(runDir, 'decisions.jsonl'),
  ]
  for (const file of candidates) {
    try {
      return { text: await readFile(file, 'utf8'), source: file }
    } catch {
      // try the next candidate; all-missing reads as null
    }
  }
  return { text: null, source: null }
}

/**
 * Project one decisions.jsonl line; null on blank/corrupt/id-less/kind-less
 * lines (same tolerance as {@link parseLedgerEntry}).
 */
function parseDecisionEntry(line: string, runId: string): Record<string, unknown> | null {
  const trimmed = line.trim()
  if (trimmed === '') return null
  try {
    const entry = JSON.parse(trimmed) as Record<string, unknown>
    if (typeof entry.entry_id !== 'string' || entry.entry_id === '') return null
    if (typeof entry.kind !== 'string' || entry.kind === '') return null
    return entry
  } catch {
    return null
  }
}

/**
 * Collect every OPEN escalation across the runs of one goal-trees root — the
 * watcher's input for the planner-auto-mode human-adjudication callback
 * (planner-auto-mode). An escalation is open until a resolution/overturn
 * entry references it via ref_entry (join-derived, ledger never rewritten);
 * an escalation that lands already-resolved never notifies (nothing to
 * adjudicate). Decision ledgers are read concurrently (plugin-perf L1) — each
 * run's ledger resolved at its archive root via bridge.json, run-dir legacy
 * fallback (readDecisionsText) — and read fresh every call: it is NOT part of
 * the aggregation fingerprint, so a just-appended resolution takes effect
 * immediately. Corrupt lines are skipped; a missing ledger yields no entries.
 *
 * Once per ledger file (duplicate-callback fix): the ledger lives at the
 * ARCHIVE root precisely because several runs (replan / midrun derive) can
 * share one archive — two runs resolving the same `decisions.jsonl` each
 * collected the same open escalation under different dedupe keys
 * (`repo::runA::decision D3` / `repo::runB::decision D3`) and the planner got
 * one notice per RUN. Entries are now keyed by their source file: the first
 * run that surfaces a ledger's entry carries it; later runs sharing that
 * file stay silent. Run-dir fallback files are per-run by construction, so
 * legacy runs are unaffected.
 * @param rootDir - absolute path of `<repoRoot>/.rdd/goal-trees`.
 */
export async function collectDecisionEntries(rootDir: string): Promise<GoalTreeDecisionEntry[]> {
  const { runs } = await aggregateGoalTrees(rootDir)
  const texts = await Promise.all(runs.map(run => readDecisionsText(rootDir, run.runId)))
  const open: GoalTreeDecisionEntry[] = []
  const seenLedgerEntry = new Set<string>()
  runs.forEach((run, index) => {
    const { text, source } = texts[index] ?? { text: null, source: null }
    if (text === null || source === null) return
    const raw = text.split('\n')
      .map(line => parseDecisionEntry(line, run.runId))
      .filter((e): e is Record<string, unknown> => e !== null)
    // join inputs: entry_ids already closed by a resolution/overturn
    const referenced = new Set<string>()
    for (const entry of raw) {
      if (entry.kind === 'resolution' || entry.kind === 'overturn') {
        if (typeof entry.ref_entry === 'string' && entry.ref_entry !== '') referenced.add(entry.ref_entry)
      }
    }
    for (const entry of raw) {
      if (entry.kind !== 'escalation') continue
      const entryId = entry.entry_id as string
      if (referenced.has(entryId)) continue
      const onceKey = `${source}::${entryId}`
      if (seenLedgerEntry.has(onceKey)) continue // a sibling run already carries this archive's entry
      seenLedgerEntry.add(onceKey)
      open.push({
        runId: run.runId,
        entryId,
        nodeId: str(entry.node_id) ?? '',
        stage: str(entry.stage),
        checkpoint: str(entry.checkpoint),
        question: str(entry.decision),
        risk: str(entry.risk),
        ruleId: str(entry.rule_id),
        inputs: str(entry.inputs),
        basis: str(entry.basis),
        at: str(entry.at),
      })
    }
  })
  return open
}
