/**
 * rdd-goal-tree, node-detail float (browser half): the read-only panel that
 * opens when a node row in the strip is activated (node-detail-float).
 *
 * A node's whole execution record lives in the engine's state (`.rdd/goal-
 * trees/<run>/state/{tree.json,ledger.jsonl}`): the settled verdict TEXT
 * (never truncated), verdict / confidence, the ledger trail (worker report
 * callbacks + planner audit rows in true order), the referenced artifacts and
 * the claiming Session. This module renders that record in a floating
 * sidebar-right panel and offers exactly two actions inside it — open a
 * referenced document, jump to the claiming Worker Session. No goal-tree write
 * primitive exists here (settle / prune / dispatch stay in the Planner session
 * or the CLI), and the run is whatever the dock already shows: the panel never
 * offers a run switcher.
 *
 * Carriage: stage one registers the tab TYPE (`ctx.sidebarRightTabs`), stage two
 * registers the keyed body (`sidebar.right.pane.tab`, key = the type's id).
 * Node rows call `ctx.sidebarRight.openResource(address, { kind, destination:
 * 'float' })`; DSH reveals an already-open address instead of opening a second
 * float, which is what makes "click the same node twice" idempotent.
 *
 * Serving the body: `useNodeDetail` polls the host's `GET /rdd-goal-tree/node`
 * (15s + navigation-revision jump + visibility resume) and keeps the previous
 * snapshot on transient failures. A host that predates the route answers 404 —
 * the panel then shows its "unsupported host" empty state instead of crashing.
 * The props also accept a pre-loaded seed node (an injected/payload projection)
 * so the view stays renderable without a network mount.
 *
 * Every field an old host may omit is coalesced to null at the wire boundary and
 * renders an explicit empty state — never `undefined`, `NaN` or `[object
 * Object]`. Client runtime imports stay at the baseline: `react` and
 * `react/jsx-runtime` only; everything else is type-only.
 */
import { useEffect, useState } from 'react'
import type { Context as ClientContext } from '@deepseek-ai/cordis'
import type { PropsLocale, PropsRuntime } from '@deepseek-ai/dsh-client-ui-slots'
import type {} from '@deepseek-ai/dsh-client-locale/client'
import type {} from '@deepseek-ai/dsh-client-ui-renderer/client'
import type {} from '@deepseek-ai/dsh-client-ui-session/client'
import type {} from '@deepseek-ai/dsh-client-ui-sidebar-right/client'
import type {} from '@deepseek-ai/dsh-client-ui-workspace/client'
import type { GoalTreeKey } from './index.js'
import { roleLabelOf } from './role-label.js'

/** Stable implementation identity of the tab type (also the body's slot key). */
export const NODE_DETAIL_TAB_ID = '@coderrdd/dsh-rdd-goal-tree/node-detail'
/** Tab-kind discriminator the node row's `openResource` names. */
export const NODE_DETAIL_KIND = 'rdd-goal-tree-node'
/** Address glob the type claims: `dsh-resource://rdd-goal-tree/node/<run>/<node>`. */
export const NODE_DETAIL_PATTERN = 'dsh-resource://rdd-goal-tree/**'

const RUN_ID_RE = /^[A-Za-z0-9._-]+$/
const NODE_ID_RE = /^n\d+$/
const DETAIL_POLL_MS = 15_000

// ── wire view (mirrors the host half's GoalNodeDetailView) ───────────────────

/** One clickable document pointer (same shape as the strip's DocLinkView). */
export interface NodeDocLink {
  rel: string
  abs: string
  exists: boolean
}

/** The structured decomposition of a bridge node's task text. */
export interface NodeDocsView {
  goal: string
  stage: string
  duty: string | null
  requirement: NodeDocLink | null
  designs: NodeDocLink[]
  mockups: NodeDocLink[]
}

/** One ledger report callback as the detail timeline renders it. */
export interface ReportRowView {
  kind: 'report'
  entryId: string
  worker: string | null
  verdict: string | null
  confidence: number | null
  summary: string | null
  verification: string | null
  nextSuggestion: string | null
  reportedAt: string | null
  validation: string | null
  fullReport: NodeDocLink | null
  citations: NodeDocLink[]
  reworkReports: NodeDocLink[]
}

/** One planner-side audit row (redo / reset / rotate / sweep / unknown). */
export interface AuditRowView {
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

/** `GET /rdd-goal-tree/node` → `node`. Every field null-coalesces. */
export interface NodeDetailView {
  id: string
  parent: string | null
  title: string
  type: string | null
  status: string
  duty: string | null
  /**
   * The node's declared role (engine tree.json `role`); the identity band's
   * last fallback when the node carries no duty (role-label fallback). Null on
   * nodes that never declared one (plain generic work nodes keep the empty
   * state instead of a guessed role).
   */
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
  docs: NodeDocsView | null
  latest: ReportRowView | null
  history: Array<ReportRowView | AuditRowView>
}

/** A pre-loaded node projection (an injected payload; never a second wire). */
export interface NodeSeedView {
  id: string
  parent?: string | null
  title?: string | null
  type?: string | null
  status?: string | null
  duty?: string | null
  role?: string | null
  depth?: number | null
  claimedBy?: string | null
  claimSessionId?: string | null
  claimedAt?: string | null
  reportedAt?: string | null
  settledAt?: string | null
  prunedAt?: string | null
  verdict?: string | null
  confidence?: number | null
  settledNote?: string | null
  prunedReason?: string | null
  note?: string | null
  docs?: NodeDocsView | null
  report?: ReportRowView | null
}

// ── address contract ────────────────────────────────────────────────────────

/**
 * The float's resource address: `dsh-resource://rdd-goal-tree/node/<runId>/
 * <nodeId>?title=<encoded node title>`. The address is the tab's content id, so
 * two opens of the SAME node resolve to the same tab (idempotent reveal).
 * @param runId - goal-tree run id.
 * @param nodeId - node id.
 * @param title - node title, carried only for the tab chip.
 * @returns the resource address.
 */
export function nodeDetailAddress(runId: string, nodeId: string, title?: string | null): string {
  const base = `dsh-resource://rdd-goal-tree/node/${encodeURIComponent(runId)}/${encodeURIComponent(nodeId)}`
  if (title === undefined || title === null || title === '') return base
  return `${base}?title=${encodeURIComponent(title)}`
}

/**
 * Parse one node-detail address; null on every malformed shape (wrong scheme,
 * wrong host, extra/missing path segments, an invalid run or node id). The
 * query string never takes part in validation.
 * @param address - the resource address.
 * @returns run and node identity, or null.
 */
export function parseNodeDetailAddress(address: string): { runId: string; nodeId: string } | null {
  let url: URL
  try {
    url = new URL(address)
  } catch {
    return null
  }
  if (url.protocol !== 'dsh-resource:' || url.hostname !== 'rdd-goal-tree') return null
  const segments = url.pathname.split('/').filter(segment => segment !== '')
  if (segments.length !== 3 || segments[0] !== 'node') return null
  const runId = decodeURIComponent(segments[1] ?? '')
  const nodeId = decodeURIComponent(segments[2] ?? '')
  if (!RUN_ID_RE.test(runId) || !NODE_ID_RE.test(nodeId)) return null
  return { runId, nodeId }
}

/**
 * The tab chip's text: `n3 · <node title>` (title from the address, which the
 * opener encoded). Falls back to the bare node id when the title is absent.
 * @param address - the resource address.
 * @returns the chip text.
 */
export function nodeDetailTitle(address: string): string {
  const parsed = parseNodeDetailAddress(address)
  if (parsed === null) return '节点详情'
  let title = ''
  try {
    title = new URL(address).searchParams.get('title') ?? ''
  } catch {
    title = ''
  }
  return title === '' ? parsed.nodeId : `${parsed.nodeId} · ${title}`
}

// ── float geometry (D18) ─────────────────────────────────────────────────────

/**
 * D18's floating-panel geometry: the panel's default rectangle (460×600) and
 * its top-right anchor (right 44 / top 64). The accepted design deliberately
 * diverges from dockkit's 380×300 cascade because a 651-character settled
 * verdict must fit.
 */
export const NODE_DETAIL_FLOAT = { width: 460, height: 600, right: 44, top: 64 } as const

/** A viewport size in CSS pixels. */
export interface ViewportSize {
  width: number
  height: number
}

/** The viewport the rectangle is computed against (1440×900 without a DOM). */
export function currentViewport(): ViewportSize {
  const win = typeof window === 'undefined' ? undefined : window
  const width = win !== undefined && typeof win.innerWidth === 'number' && win.innerWidth > 0 ? win.innerWidth : 1440
  const height = win !== undefined && typeof win.innerHeight === 'number' && win.innerHeight > 0 ? win.innerHeight : 900
  return { width, height }
}

/**
 * The float's rectangle for one viewport: 460×600 anchored at the top-right,
 * legalized the way dockkit's `legalFloatRect` does — the size is capped by the
 * viewport and the origin clamped inside the bounds, so the panel header and
 * resize corner stay reachable on small windows. (A user may still resize below
 * the design's 360×420 readability floor: dockkit's own resize floor is
 * 220×140 and per-panel minimums are not a public knob.)
 * @param viewport - the viewport to fit within.
 * @returns the panel rectangle in CSS pixels.
 */
export function nodeDetailRect(viewport: ViewportSize = currentViewport()): { x: number; y: number; width: number; height: number } {
  const width = Math.max(0, Math.min(NODE_DETAIL_FLOAT.width, viewport.width))
  const height = Math.max(0, Math.min(NODE_DETAIL_FLOAT.height, viewport.height - NODE_DETAIL_FLOAT.top))
  const desiredX = viewport.width - NODE_DETAIL_FLOAT.right - width
  const x = Math.max(0, Math.min(desiredX, viewport.width - width))
  const y = Math.max(NODE_DETAIL_FLOAT.top, Math.min(NODE_DETAIL_FLOAT.top, viewport.height - height))
  return { x, y, width, height }
}

// ── projections (pure) ──────────────────────────────────────────────────────

/** Coalesce one optional string field (undefined/null/'' → null). */
function textOrNull(value: string | null | undefined): string | null {
  return typeof value === 'string' && value !== '' ? value : null
}

/** Coalesce one optional finite number (anything else → null). */
function numberOrNull(value: number | null | undefined): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

/**
 * Project a report digest (from `node.report`) into a timeline row — the
 * injected-seed fallback when the host detail route is unreachable. Every
 * absent field nulls; no callback field is invented.
 */
function reportRowOf(report: ReportRowView): ReportRowView {
  return {
    kind: 'report',
    entryId: report.entryId,
    worker: textOrNull(report.worker),
    verdict: textOrNull(report.verdict),
    confidence: numberOrNull(report.confidence),
    summary: textOrNull(report.summary),
    verification: textOrNull(report.verification),
    nextSuggestion: textOrNull(report.nextSuggestion),
    reportedAt: textOrNull(report.reportedAt),
    validation: textOrNull(report.validation),
    fullReport: report.fullReport ?? null,
    citations: Array.isArray(report.citations) ? report.citations : [],
    reworkReports: Array.isArray(report.reworkReports) ? report.reworkReports : [],
  }
}

/**
 * Build the detail view from a pre-loaded node projection: identity fields,
 * the settled/prune texts, the task docs, and the latest report row as the
 * first timeline entry. Used as the render seed; the host route supersedes it
 * when it answers with a real detail payload.
 * @param node - the injected node projection.
 * @returns the renderable detail view.
 */
export function detailFromNode(node: NodeSeedView): NodeDetailView {
  const latest = node.report === null || node.report === undefined ? null : reportRowOf(node.report)
  return {
    id: node.id,
    parent: textOrNull(node.parent),
    title: textOrNull(node.title) ?? node.id,
    type: textOrNull(node.type),
    status: textOrNull(node.status) ?? 'pending',
    duty: textOrNull(node.duty),
    role: textOrNull(node.role),
    depth: numberOrNull(node.depth) ?? 0,
    claimedBy: textOrNull(node.claimedBy),
    claimSessionId: textOrNull(node.claimSessionId),
    claimedAt: textOrNull(node.claimedAt),
    reportedAt: textOrNull(node.reportedAt),
    settledAt: textOrNull(node.settledAt),
    prunedAt: textOrNull(node.prunedAt),
    verdict: textOrNull(node.verdict),
    confidence: numberOrNull(node.confidence),
    settledNote: textOrNull(node.settledNote),
    prunedReason: textOrNull(node.prunedReason),
    note: textOrNull(node.note),
    docs: node.docs ?? null,
    latest,
    history: latest === null ? [] : [latest],
  }
}

// ── polling hook ────────────────────────────────────────────────────────────

/** Unsupported host (route 404) / transient transport failure (keep snapshot). */
export type NodeDetailError = 'unsupported' | null

/** What `useNodeDetail` hands the panel. */
export interface NodeDetailState {
  view: NodeDetailView | null
  error: NodeDetailError
  updatedAt: number | null
}

/** One accepted `/node` payload; anything else is ignored (never misread). */
function isNodeDetailPayload(value: unknown): value is NodeDetailView {
  return typeof value === 'object' && value !== null && !Array.isArray(value) && typeof (value as { id?: unknown }).id === 'string'
}

/**
 * Poll the host's node-detail route while the body is mounted: 15s cadence by
 * default, an immediate re-fetch whenever the tab is navigated again
 * (`navigation.revision`), and a re-fetch when the document becomes visible.
 * A 404 marks the host as unsupported; a transient failure keeps the previous
 * snapshot (the strip's own posture). The seed view renders until the first
 * accepted payload arrives.
 * @param spec - cwd / run / node identity, the navigation revision, and the seed.
 * @returns the latest state.
 */
function useNodeDetail(spec: {
  cwd: string | undefined
  runId: string | null
  nodeId: string | null
  revision: number
  seed: NodeDetailView | null
  pollMs: number
}): NodeDetailState {
  const [state, setState] = useState<NodeDetailState>({ view: null, error: null, updatedAt: null })
  const { cwd, runId, nodeId, revision, seed, pollMs } = spec
  useEffect(() => {
    if (cwd === undefined || cwd === '' || runId === null || nodeId === null) return
    const url = `/rdd-goal-tree/node?cwd=${encodeURIComponent(cwd)}&run=${encodeURIComponent(runId)}&node=${encodeURIComponent(nodeId)}`
    let alive = true
    const load = async (): Promise<void> => {
      try {
        const res = await fetch(url)
        if (res.status === 404) {
          if (alive) setState(previous => ({ ...previous, error: 'unsupported' }))
          return
        }
        if (!res.ok) return
        const json = (await res.json()) as { node?: unknown }
        if (!alive) return
        if (json.node === null) {
          setState({ view: null, error: null, updatedAt: Date.now() })
          return
        }
        if (!isNodeDetailPayload(json.node)) return
        setState({ view: json.node, error: null, updatedAt: Date.now() })
      } catch {
        // transient transport failure: keep the previous snapshot
      }
    }
    void load()
    const timer = setInterval(() => { void load() }, pollMs)
    const onVisible = (): void => { if (!document.hidden) void load() }
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      alive = false
      clearInterval(timer)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [cwd, runId, nodeId, revision, pollMs])
  return { view: state.view ?? seed, error: state.error, updatedAt: state.updatedAt }
}

// ── session row gate ────────────────────────────────────────────────────────

/** The four shapes of the "claiming session" row (UX state matrix). */
export interface SessionGate {
  kind: 'none' | 'current' | 'open' | 'ended'
  sessionId: string
  title: string
}

/** The session-list fields the gate reads (tolerates an `ids`-less list). */
interface SessionListLike {
  ids?: unknown
  byId?: { [key: string]: { displayTitle?: string } | undefined }
}

/**
 * Decide the claiming-session row: none (no claim sidecar → no jump entry),
 * current (this very session → plain text), open (in the Host list → jump
 * button) or ended (absent from the list → the degraded reason). The list is
 * read defensively: `ids` membership is the primary gate, `byId` the fallback
 * for a list shape without it.
 */
function sessionGate(list: unknown, claimSessionId: string | null, currentSessionId: string): SessionGate {
  if (claimSessionId === null || claimSessionId === '') return { kind: 'none', sessionId: '', title: '' }
  const source = (typeof list === 'object' && list !== null ? list : {}) as SessionListLike
  const title = source.byId?.[claimSessionId]?.displayTitle ?? claimSessionId
  if (claimSessionId === currentSessionId) return { kind: 'current', sessionId: claimSessionId, title }
  const ids = Array.isArray(source.ids) ? source.ids : null
  const known = ids === null ? source.byId?.[claimSessionId] !== undefined : ids.includes(claimSessionId)
  return known ? { kind: 'open', sessionId: claimSessionId, title } : { kind: 'ended', sessionId: claimSessionId, title }
}

// ── tab body ────────────────────────────────────────────────────────────────

/** Props the plugin injects around the standard tab-body share. */
export interface NodeDetailInjected {
  /** Pre-loaded node projection (seed); absent on the live DSH path. */
  node?: NodeSeedView | null
  /** Open one absolute doc path through the Session's sidebar document tab. */
  openDoc?: (abs: string) => void
  /** Switch the current DSH window to one Session (the claim sidecar id). */
  onOpenSession?: (sessionId: string) => void
  /** Poll cadence (defaults to 15s). */
  pollMs?: number
}

/** The body's complete props: the public tab-body share + locale + injections. */
export type NodeDetailTabProps = PropsRuntime<'sidebar.right.pane.tab'> & PropsLocale<'rddGoalTree'> & NodeDetailInjected

/** Resolved entry identity: navigation params first (harness/openers agree), address as fallback. */
interface DetailTarget {
  runId: string | null
  nodeId: string | null
  seed: NodeDetailView | null
}

/** Read the entry identity from the tab record (params first, address fallback). */
function detailTargetOf(tabInfo: { tab: { navigation: { params?: unknown; address: string } } }, seedNode: NodeSeedView | null | undefined): DetailTarget {
  const navigation = tabInfo.tab.navigation
  const rawParams = navigation.params
  const params = (typeof rawParams === 'object' && rawParams !== null ? rawParams : {}) as { runId?: unknown; nodeId?: unknown }
  const parsed = parseNodeDetailAddress(navigation.address)
  const runId = typeof params.runId === 'string' && params.runId !== '' ? params.runId : parsed?.runId ?? null
  const nodeId = typeof params.nodeId === 'string' && NODE_ID_RE.test(params.nodeId) ? params.nodeId : parsed?.nodeId ?? null
  const seed = seedNode !== null && seedNode !== undefined && nodeId !== null && seedNode.id === nodeId
    ? detailFromNode(seedNode)
    : null
  return { runId, nodeId, seed }
}

/**
 * The floating panel's body: identity from the tab record, data from the
 * host route (seeded by any injected projection), rendering delegated to the
 * pure {@link NodeDetailPanel}. The two closures come from the plugin's apply
 * scope — the body itself owns no DSH service handle.
 */
export function NodeDetailTab(props: NodeDetailTabProps): JSX.Element {
  const tabInfo = props.useTabInfo()
  const target = detailTargetOf(tabInfo, props.node)
  const cwd = props.useSessions(list => list.byId[props.sessionId]?.cwd)
  const sessions = props.useSessions(list => list)
  const detail = useNodeDetail({
    cwd,
    runId: target.runId,
    nodeId: target.nodeId,
    revision: tabInfo.tab.navigation.revision,
    seed: target.seed,
    pollMs: props.pollMs ?? DETAIL_POLL_MS,
  })
  const session = sessionGate(sessions, target.seed?.claimSessionId ?? detail.view?.claimSessionId ?? null, props.sessionId)
  return (
    <NodeDetailPanel
      view={detail.view}
      error={detail.error}
      runId={target.runId}
      updatedAt={detail.updatedAt}
      session={session}
      t={props.t}
      onOpenDoc={props.openDoc ?? (() => {})}
      onJump={props.onOpenSession ?? (() => {})}
    />
  )
}

// ── pure presentation ───────────────────────────────────────────────────────

/** Props of the pure detail panel (harnesses render it directly). */
export interface NodeDetailPanelProps {
  view: NodeDetailView | null
  error: NodeDetailError
  runId: string | null
  updatedAt: number | null
  session: SessionGate
  t: (key: GoalTreeKey) => string
  onOpenDoc: (abs: string) => void
  onJump: (sessionId: string) => void
}

/**
 * The read-only node detail panel: identity band, verdict bar, execution
 * timeline, settled verdict text, artifacts and the refresh footer. Pure —
 * every value is a prop, so the same element tree serves the float and the
 * harness. Whole-panel empty states cover an absent node and an old host.
 *
 * The identity band and the footer are fixed; the verdict / timeline / settled
 * text / artifacts live in a `flex:1; min-height:0; overflow-y:auto` body, so a
 * 600+ character verdict plus a long rework trail scrolls INSIDE the 460×600
 * float instead of spilling past its edges (the footer's old
 * `position:sticky;bottom:0` had no scroll container to stick to).
 */
export function NodeDetailPanel(props: NodeDetailPanelProps): JSX.Element {
  const { view, t } = props
  if (props.error === 'unsupported') {
    return (
      <section className="rdgt-ndPanel" role="dialog" aria-label={t('nd.title')} data-empty="host">
        <div className="rdgt-ndBody"><p className="rdgt-ndDim">{t('nd.hostUnsupported')}</p></div>
        <FooterLine updatedAt={props.updatedAt} t={t} />
      </section>
    )
  }
  if (view === null || view === undefined) {
    return (
      <section className="rdgt-ndPanel" role="dialog" aria-label={t('nd.title')} data-empty="node">
        <div className="rdgt-ndBody"><p className="rdgt-ndDim">{t('nd.notFound')}</p></div>
        <FooterLine updatedAt={props.updatedAt} t={t} />
      </section>
    )
  }
  return (
    <section className="rdgt-ndPanel" role="dialog" aria-label={t('nd.title')} data-status={view.status}>
      <IdentityBand view={view} runId={props.runId} session={props.session} onJump={props.onJump} t={t} />
      <div className="rdgt-ndBody">
        <VerdictBar view={view} t={t} />
        <TimelineSection view={view} onOpenDoc={props.onOpenDoc} t={t} />
        <SettledSection view={view} t={t} />
        <ArtifactsSection view={view} onOpenDoc={props.onOpenDoc} t={t} />
      </div>
      <FooterLine updatedAt={props.updatedAt} t={t} />
    </section>
  )
}

/** The panel's identity band: node id, stage, status, title, run, claiming session. */
function IdentityBand({ view, runId, session, onJump, t }: {
  view: NodeDetailView
  runId: string | null
  session: SessionGate
  onJump: (sessionId: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  const stage = view.docs?.stage ?? view.duty ?? null
  // role-label fallback: docs.duty → duty → role (lower-cased so a node without
  // a stored duty reads exactly like the engine's now-filled `duty = role.toLower()`).
  const role = view.docs?.duty ?? roleLabelOf(view.duty, view.role?.toLowerCase())
  const title = textOrNull(view.title) ?? view.id
  return (
    <header className="rdgt-ndIdentity">
      <div className="rdgt-ndIdTop">
        <span className="rdgt-ndNodeId">{view.id}</span>
        {role !== null && <span className="rdgt-ndRole">{role}</span>}
        {stage !== null && <span className="rdgt-ndStage">{stage}</span>}
        <span className={`rdgt-ndStatus rdgt-st-${view.status}`}>{t(`st.${view.status}` as GoalTreeKey)}</span>
      </div>
      <h2 className="rdgt-ndTitle">{title}</h2>
      {runId !== null && <p className="rdgt-ndMeta" title={runId}>{t('nd.run')}: {runId}</p>}
      <SessionRow session={session} onJump={onJump} t={t} />
    </header>
  )
}

/** The claiming-session row in its four states (none / current / open / ended). */
function SessionRow({ session, onJump, t }: {
  session: SessionGate
  onJump: (sessionId: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  return (
    <div className="rdgt-ndSession">
      <span className="rdgt-ndLabel">{t('nd.session')}</span>
      {session.kind === 'none' && <span className="rdgt-ndDim">{t('nd.noSession')}</span>}
      {session.kind === 'current' && <span className="rdgt-ndDim">{t('nd.currentSession')}</span>}
      {session.kind === 'ended' && <span className="rdgt-ndDim" title={session.sessionId}>{t('nd.sessionEnded')}</span>}
      {session.kind === 'open' && (
        <button type="button" className="rdgt-ndJump" title={session.sessionId} onClick={() => { onJump(session.sessionId) }}>
          {t('nd.openSession')} · <span className="rdgt-ndMono">{session.title}</span>
        </button>
      )}
    </div>
  )
}

/** The sticky verdict bar: settled verdict / confidence / time (honest about "not yet"). */
function VerdictBar({ view, t }: { view: NodeDetailView; t: (key: GoalTreeKey) => string }): JSX.Element {
  const settled = textOrNull(view.settledNote) !== null
  const pruned = view.status === 'pruned'
  const verdict = textOrNull(view.verdict)
  const confidence = numberOrNull(view.confidence)
  const label = pruned
    ? t('nd.pruned')
    : settled ? verdict ?? t('nd.settledTitle') : t('nd.unsettled')
  const tone = pruned ? 'pruned' : !settled ? 'neutral' : verdict === 'done' ? 'done' : verdict === 'failed' ? 'failed' : 'neutral'
  return (
    <div className="rdgt-ndVerdict" data-tone={tone}>
      <span className="rdgt-ndVerdictLabel">{label}</span>
      <span className="rdgt-ndConfidence">
        {confidence === null ? t('nd.noConfidence') : `${t('nd.confidence')} ${confidence}`}
      </span>
      {textOrNull(view.settledAt) !== null && <span className="rdgt-ndTime">{view.settledAt}</span>}
    </div>
  )
}

/** The ledger trail in true order; an empty trail states the no-report empty state. */
function TimelineSection({ view, onOpenDoc, t }: {
  view: NodeDetailView
  onOpenDoc: (abs: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  const history = Array.isArray(view.history) ? view.history : []
  return (
    <section className="rdgt-ndSection">
      <h3 className="rdgt-ndSectionTitle">{t('nd.timeline')}</h3>
      {history.length === 0
        ? <p className="rdgt-ndDim">{t('nd.noHistory')}</p>
        : (
          <ol className="rdgt-ndTimeline">
            {history.map((row, index) => (row.kind === 'report'
              ? <ReportRow key={`${row.entryId}-${index}`} row={row} onOpenDoc={onOpenDoc} t={t} />
              : <AuditRow key={`${row.entryId}-${index}`} row={row} t={t} />))}
          </ol>
        )}
    </section>
  )
}

/** One report row: verdict, summary, expandable verification, suggestions and chips. */
function ReportRow({ row, onOpenDoc, t }: {
  row: ReportRowView
  onOpenDoc: (abs: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  const badge = row.validation === 'downgraded' ? t('nd.downgraded') : row.validation === 'invalid' ? t('nd.invalid') : null
  const verdict = textOrNull(row.verdict)
  const confidence = numberOrNull(row.confidence)
  const detailless = row.summary === null && row.verification === null && row.nextSuggestion === null
  return (
    <li className="rdgt-ndRow rdgt-ndReport" data-verdict={verdict ?? undefined}>
      <div className="rdgt-ndRowHead">
        <span className="rdgt-ndDot" aria-hidden />
        <span className="rdgt-ndEntry">{row.entryId}</span>
        {textOrNull(row.worker) !== null && <span className="rdgt-ndWorker">{row.worker}</span>}
        {verdict !== null && (
          <span className="rdgt-ndVerdictTag">{verdict}{confidence !== null ? ` · ${confidence}` : ''}</span>
        )}
        {badge !== null && <span className="rdgt-ndBadge">{badge}</span>}
        {textOrNull(row.reportedAt) !== null && <span className="rdgt-ndTime">{row.reportedAt}</span>}
      </div>
      {textOrNull(row.summary) !== null && <p className="rdgt-ndSummary">{row.summary}</p>}
      {detailless && <p className="rdgt-ndDim">{t('nd.noReportDetail')}</p>}
      {textOrNull(row.verification) !== null && (
        <details className="rdgt-ndMore">
          <summary className="rdgt-ndMoreHead">{t('nd.verification')}</summary>
          <p className="rdgt-ndPre">{row.verification}</p>
        </details>
      )}
      {textOrNull(row.nextSuggestion) !== null && <p className="rdgt-ndNext">{t('nd.nextSuggestion')}{row.nextSuggestion}</p>}
      <ArtifactChips row={row} onOpenDoc={onOpenDoc} t={t} />
    </li>
  )
}

/** One planner audit row (square marker, action label, reason). */
function AuditRow({ row, t }: { row: AuditRowView; t: (key: GoalTreeKey) => string }): JSX.Element {
  return (
    <li className="rdgt-ndRow rdgt-ndAudit" data-action={row.action}>
      <div className="rdgt-ndRowHead">
        <span className="rdgt-ndSquare" aria-hidden />
        <span className="rdgt-ndEntry">{row.entryId}</span>
        <span className="rdgt-ndAuditAction">{auditActionText(row, t)}</span>
        {row.at !== null && <span className="rdgt-ndTime">{row.at}</span>}
      </div>
      {row.reason !== null && <p className="rdgt-ndSummary">{row.reason}</p>}
    </li>
  )
}

/** Map one audit action to its display label (unknown actions pass through). */
function auditActionText(row: AuditRowView, t: (key: GoalTreeKey) => string): string {
  if (row.action === 'redo') return t('nd.action.redo')
  if (row.action === 'reset') return t('nd.action.reset')
  if (row.action === 'sweep') return t('nd.action.sweep')
  if (row.action === 'rotate') {
    const from = row.fromSegment === null ? '?' : String(row.fromSegment)
    const to = row.toSegment === null ? '?' : String(row.toSegment)
    return `${t('nd.action.rotate')}（${t('nd.action.segment')} ${from} → ${to}）`
  }
  return row.action
}

/** The settled verdict text in full (or the prune reason on a pruned node). */
function SettledSection({ view, t }: { view: NodeDetailView; t: (key: GoalTreeKey) => string }): JSX.Element {
  const pruned = view.status === 'pruned'
  const settledNote = textOrNull(view.settledNote)
  const primary = pruned ? textOrNull(view.prunedReason) : settledNote
  return (
    <section className="rdgt-ndSection rdgt-ndSettled" data-kind={pruned ? 'pruned' : 'settled'}>
      <h3 className="rdgt-ndSectionTitle">{pruned ? t('nd.pruneTitle') : t('nd.settledTitle')}</h3>
      {primary === null
        ? <p className="rdgt-ndDim">{pruned ? t('nd.pruneMissing') : t('nd.settledMissing')}</p>
        : <blockquote className="rdgt-ndNote">{primary}</blockquote>}
      {pruned && settledNote !== null && <blockquote className="rdgt-ndNote">{settledNote}</blockquote>}
    </section>
  )
}

/** The artifacts section: the latest report's references plus the task docs. */
function ArtifactsSection({ view, onOpenDoc, t }: {
  view: NodeDetailView
  onOpenDoc: (abs: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  const docs = taskDocs(view)
  const latest = view.latest ?? null
  return (
    <section className="rdgt-ndSection">
      <h3 className="rdgt-ndSectionTitle">{t('nd.artifacts')}</h3>
      {latest === null
        ? <p className="rdgt-ndDim">{t('nd.noArtifacts')}</p>
        : <ArtifactChips row={latest} onOpenDoc={onOpenDoc} t={t} />}
      {docs.length === 0
        ? <p className="rdgt-ndDim">{t('nd.noTaskDocs')}</p>
        : <div className="rdgt-ndChips">{docs.map(doc => <DocChip key={doc.abs} doc={doc} onOpenDoc={onOpenDoc} t={t} />)}</div>}
    </section>
  )
}

/** The task-document links of one node (requirement first, then designs/mockups). */
function taskDocs(view: NodeDetailView): NodeDocLink[] {
  const docs = view.docs
  if (docs === null || docs === undefined) return []
  const out: NodeDocLink[] = []
  if (docs.requirement !== null && docs.requirement !== undefined) out.push(docs.requirement)
  for (const doc of Array.isArray(docs.designs) ? docs.designs : []) out.push(doc)
  for (const doc of Array.isArray(docs.mockups) ? docs.mockups : []) out.push(doc)
  return out
}

/** All artifact links of one report row, main report first, duplicates dropped. */
function chipsOf(row: ReportRowView): NodeDocLink[] {
  const seen = new Set<string>()
  const out: NodeDocLink[] = []
  const add = (doc: NodeDocLink | null | undefined): void => {
    if (doc === null || doc === undefined || seen.has(doc.abs)) return
    seen.add(doc.abs)
    out.push(doc)
  }
  add(row.fullReport)
  for (const doc of Array.isArray(row.citations) ? row.citations : []) add(doc)
  for (const doc of Array.isArray(row.reworkReports) ? row.reworkReports : []) add(doc)
  return out
}

/** The chip row of one report row (main report + citations + rework reports). */
function ArtifactChips({ row, onOpenDoc, t }: {
  row: ReportRowView
  onOpenDoc: (abs: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element | null {
  const docs = chipsOf(row)
  if (docs.length === 0) return null
  return <div className="rdgt-ndChips">{docs.map(doc => <DocChip key={doc.abs} doc={doc} onOpenDoc={onOpenDoc} t={t} />)}</div>
}

/** One artifact chip: an existing file opens; a missing one renders disabled. */
function DocChip({ doc, onOpenDoc, t }: {
  doc: NodeDocLink
  onOpenDoc: (abs: string) => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  if (!doc.exists) {
    return <span className="rdgt-ndDoc" data-missing="1" title={doc.abs}>{doc.rel} · {t('docs.missing')}</span>
  }
  return (
    <button type="button" className="rdgt-ndDoc" title={doc.abs} onClick={() => { onOpenDoc(doc.abs) }}>
      {doc.rel}
    </button>
  )
}

/** The fixed footer: refresh freshness, cadence and the read-only reminder. */
function FooterLine({ updatedAt, t }: { updatedAt: number | null; t: (key: GoalTreeKey) => string }): JSX.Element {
  const seconds = typeof updatedAt === 'number' && Number.isFinite(updatedAt)
    ? Math.max(0, Math.round((Date.now() - updatedAt) / 1000))
    : null
  return (
    <footer className="rdgt-ndFooter">
      <span>{seconds === null ? t('nd.loading') : t('nd.updated').replace('{n}', String(seconds))}</span>
      <span>{t('nd.autoRefresh')}</span>
      <span>{t('nd.readonly')}</span>
    </footer>
  )
}

// ── registration ────────────────────────────────────────────────────────────

/** The plugin-scope callbacks a tab body cannot reach on its own. */
export interface NodeDetailRegistration {
  /** Locale namespace the tab-body registration carries. */
  locale: 'rddGoalTree'
  /** Open one absolute doc path in the Session's sidebar document tab. */
  openDoc: (sessionId: string, abs: string) => void
  /** Switch the current DSH window to one Session. */
  openSession: (sessionId: string) => void
  /** Poll cadence (the dock's own 15s constant). */
  pollMs?: number
}

/**
 * Register the node-detail tab type and its keyed body (two stages, same id).
 * Runs inside the client plugin's apply scope: the body receives the two
 * closures for doc opening and Session jumping, so the pure panel never needs a
 * service handle.
 * @param ctx - the client root context (needs `sidebarRightTabs` + `slots`).
 * @param options - locale + the apply-scope callbacks.
 */
export function registerNodeDetailTab(ctx: ClientContext, options: NodeDetailRegistration): void {
  ctx.effect(() => ctx.sidebarRightTabs.register({
    id: NODE_DETAIL_TAB_ID,
    kind: NODE_DETAIL_KIND,
    patterns: [NODE_DETAIL_PATTERN],
    priority: 'builtin',
    canOpen: address => parseNodeDetailAddress(address) !== null,
    title: address => nodeDetailTitle(address),
  }), 'rdd-goal-tree: node detail tab type')
  ctx.effect(() => ctx.slots.inject('sidebar.right.pane.tab', () => ctx.slots.register({
    name: 'sidebar.right.pane.tab',
    key: NODE_DETAIL_TAB_ID,
    locale: options.locale,
    inject: (sessionId: string) => ({
      openDoc: (abs: string) => { options.openDoc(sessionId, abs) },
      onOpenSession: (target: string) => { options.openSession(target) },
      pollMs: options.pollMs,
    }),
  }, NodeDetailTab)), 'rdd-goal-tree: node detail float body')
}

// ── styles (one injected sheet, rdgt- namespace, no .rdgt-dock ancestor) ─────

/** Detail-float styles, merged into the plugin's single injected stylesheet. */
export const DETAIL_CSS = `
.rdgt-ndPanel{display:flex;flex-direction:column;gap:0;box-sizing:border-box;height:100%;min-height:0;min-width:0;padding:8px 16px 0;background:var(--dsw-alias-bg-layer-2,transparent);color:var(--dsw-alias-label-primary,#eee);font-size:12px;line-height:20px}
.rdgt-ndBody{flex:1 1 auto;min-height:0;min-width:0;overflow-y:auto;overflow-x:hidden;overscroll-behavior:contain;display:flex;flex-direction:column;gap:0;padding-bottom:4px}
.rdgt-ndIdentity{display:flex;flex-direction:column;gap:2px;padding:2px 0 6px;min-width:0;flex:none}
.rdgt-ndIdTop{display:flex;align-items:center;gap:6px;flex-wrap:wrap;min-width:0}
.rdgt-ndNodeId{flex:none;font-family:ui-monospace,Consolas,monospace;font-size:11px;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-ndRole{flex:none;font-size:11px;line-height:18px;padding:0 6px;border-radius:6px;background:var(--dsw-alias-markdown-tag,rgba(127,127,127,.14));color:var(--dsw-alias-label-secondary,#bbb)}
.rdgt-ndStage{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-secondary,#aaa)}
.rdgt-ndStatus{flex:none;font-size:10px;line-height:16px;padding:0 6px;border-radius:999px;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.35));color:var(--rdgt-status,var(--dsw-alias-label-secondary,#aaa))}
.rdgt-ndTitle{margin:0;font-size:14px;line-height:22px;font-weight:600;color:var(--dsw-alias-label-primary,#eee);overflow-wrap:anywhere}
.rdgt-ndMeta{margin:0;font-size:11px;line-height:18px;color:var(--dsw-alias-label-tertiary,#888);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rdgt-ndSession{display:flex;align-items:center;gap:6px;min-width:0;flex-wrap:wrap}
.rdgt-ndLabel{flex:none;font-size:11px;line-height:18px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-ndDim{color:var(--dsw-alias-label-tertiary,#888);font-size:11px;line-height:18px;overflow-wrap:anywhere}
.rdgt-ndMono{font-family:ui-monospace,Consolas,monospace}
.rdgt-ndJump{flex:0 1 auto;min-width:0;background:none;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.35));border-radius:6px;color:var(--dsw-alias-link,#4868B2);cursor:pointer;font:inherit;font-size:11px;line-height:20px;padding:0 8px;text-align:left}
.rdgt-ndJump:hover{border-color:currentColor}
.rdgt-ndJump:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-ndVerdict{position:sticky;top:0;z-index:2;display:flex;align-items:baseline;gap:8px;flex-wrap:wrap;padding:4px 8px;margin:0 0 6px;border-radius:8px;background:var(--dsw-alias-card-fill,rgba(127,127,127,.1));border-left:3px solid var(--rdgt-verdict,var(--dsw-alias-label-tertiary,#888))}
.rdgt-ndVerdict[data-tone='done']{--rdgt-verdict:var(--dsw-alias-state-success-primary,#186B3F)}
.rdgt-ndVerdict[data-tone='failed']{--rdgt-verdict:var(--dsw-alias-state-error-primary,#B91C1C)}
.rdgt-ndVerdict[data-tone='neutral']{--rdgt-verdict:var(--dsw-alias-state-warn-label,#8A5A00)}
.rdgt-ndVerdict[data-tone='pruned']{--rdgt-verdict:var(--dsw-alias-label-tertiary,#888)}
.rdgt-ndVerdictLabel{font-size:12px;line-height:18px;font-weight:600;color:var(--rdgt-verdict,var(--dsw-alias-label-primary,#eee))}
.rdgt-ndConfidence{font-size:11px;line-height:18px;color:var(--dsw-alias-label-secondary,#bbb)}
.rdgt-ndTime{flex:none;margin-left:auto;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-ndSection{display:flex;flex-direction:column;gap:4px;padding:6px 0;border-top:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.2));min-width:0}
.rdgt-ndSectionTitle{margin:0;font-size:11px;line-height:18px;font-weight:600;color:var(--dsw-alias-label-secondary,#bbb)}
.rdgt-ndTimeline{list-style:none;margin:0;padding:0 0 0 10px;display:flex;flex-direction:column;border-left:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.35))}
.rdgt-ndRow{position:relative;display:flex;flex-direction:column;gap:2px;padding:2px 0 4px 10px;min-width:0}
.rdgt-ndRowHead{display:flex;align-items:baseline;gap:6px;flex-wrap:wrap;min-width:0}
.rdgt-ndDot{position:absolute;left:-5px;top:8px;width:7px;height:7px;border-radius:50%;background:var(--rdgt-status,var(--dsw-alias-label-tertiary,#888))}
.rdgt-ndSquare{position:absolute;left:-5px;top:8px;width:7px;height:7px;background:var(--dsw-alias-label-tertiary,#888)}
.rdgt-ndReport[data-verdict='done']{--rdgt-status:var(--dsw-alias-state-success-primary,#3fb96f)}
.rdgt-ndReport[data-verdict='failed']{--rdgt-status:var(--dsw-alias-state-error-primary,#e05c5c)}
.rdgt-ndReport[data-verdict='inconclusive']{--rdgt-status:var(--dsw-alias-state-warning-primary,#e0a23a)}
.rdgt-ndEntry{flex:none;font-family:ui-monospace,Consolas,monospace;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-ndWorker{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-secondary,#bbb)}
.rdgt-ndVerdictTag{flex:none;font-size:10px;line-height:16px;padding:0 4px;border-radius:4px;background:var(--dsw-alias-markdown-tag,rgba(127,127,127,.14));color:var(--dsw-alias-label-secondary,#bbb)}
.rdgt-ndBadge{flex:none;font-size:10px;line-height:16px;padding:0 4px;border-radius:4px;background:var(--dsw-alias-state-warn-tertiary,#FEF5E7);color:var(--dsw-alias-state-warn-label,#8A5A00)}
.rdgt-ndAuditAction{flex:0 1 auto;min-width:0;font-size:11px;line-height:16px;font-weight:600;color:var(--dsw-alias-label-secondary,#bbb)}
.rdgt-ndSummary{margin:0;font-size:11px;line-height:18px;color:var(--dsw-alias-label-primary-dimmed,#ccc);overflow-wrap:anywhere;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden}
.rdgt-ndMore{min-width:0}
.rdgt-ndMoreHead{cursor:pointer;font-size:10px;line-height:16px;color:var(--dsw-alias-link,#4868B2)}
.rdgt-ndPre{margin:2px 0 0;font-size:11px;line-height:18px;color:var(--dsw-alias-label-secondary,#bbb);white-space:pre-wrap;overflow-wrap:anywhere}
.rdgt-ndNext{margin:0;font-size:11px;line-height:18px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-ndNote{margin:0;padding:2px 0 2px 8px;border-left:2px solid var(--dsw-alias-border-l2,rgba(127,127,127,.35));font-size:12px;line-height:20px;color:var(--dsw-alias-label-primary,#eee);white-space:pre-wrap;overflow-wrap:anywhere}
.rdgt-ndChips{display:flex;align-items:center;flex-wrap:wrap;gap:4px;min-width:0}
.rdgt-ndDoc{flex:0 1 auto;max-width:100%;min-width:0;overflow-wrap:anywhere;background:none;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.35));border-radius:6px;color:var(--dsw-alias-link,#4868B2);cursor:pointer;font:inherit;font-size:11px;line-height:18px;padding:0 8px;text-align:left}
.rdgt-ndDoc:hover{border-color:currentColor}
.rdgt-ndDoc[data-missing='1']{color:var(--dsw-alias-label-tertiary,#888);border-style:dashed;cursor:default}
.rdgt-ndFooter{position:static;flex:none;display:flex;align-items:center;gap:6px;flex-wrap:wrap;margin-top:0;padding:4px 0 6px;border-top:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.2));font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888);background:var(--dsw-alias-bg-layer-2,transparent)}
.rdgt-ndFooter>span+span::before{content:"·";margin-right:6px;color:var(--dsw-alias-label-caption,#adb2b8)}
`