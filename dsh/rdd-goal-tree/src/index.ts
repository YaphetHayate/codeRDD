/**
 * rdd-goal-tree, host half: one read-only HTTP surface over the repository's
 * goal-tree runs, plus the worker-report → Planner callback.
 *
 * `GET /rdd-goal-tree/runs?cwd=<session workspace>` resolves the repo root
 * (nearest `.git` ancestor, the same rule dsh-rdd-explore applies) and
 * aggregates `.rdd/goal-trees/` state files through the pure
 * {@link aggregateGoalTrees} — no goal-tree CLI invocation, no write primitive,
 * no lock. The browser half (exports["./client"], discovered via the
 * `dsh.client` declaration) polls this endpoint and renders the dock strip.
 *
 * Payload (plugin-perf L3): the default response carries run SUMMARIES —
 * every run-level scalar plus slim census nodes; full node detail (task
 * texts, doc links, mockup chips) ships only for runs with a LIVE dsh-bound
 * claim (the run some worker session renders now) or through the
 * `&run=<runId>` detail form, which returns that one run in full. The
 * aggregation itself runs concurrently behind a per-run mtime-fingerprint
 * cache (plugin-perf L1/L2), so a poll re-stats a handful of files instead
 * of re-reading every run from zero.
 *
 * The callback side (see ./watcher.ts) watches ledgers of the repositories
 * the endpoint served. Each NEW ledger report entry / open escalation is
 * delivered once into the CURRENT effective planner session via
 * `agent.send(…, 'next-turn', true)` — the same durable queue boundary the
 * goal round driver drains, plus the wake that makes an idle planner session
 * actually consume it (the F3 ruling): fresh-lease-first target resolution,
 * exactly-once dedupe (repo::run::marker) across plugin lives.
 *
 * The residue side (see ./sweeper.ts) archives lineage Sessions that were
 * created with a requirement parent but never prompted or opened, so the
 * host's New Session — which adopts the first blank workspace member as its
 * draft — never files an unrelated conversation under a requirement root.
 *
 * Runtime imports beyond the platform: `createUserMessage` (dsh-llm) and the
 * `agents` registry service (dsh-agent). Everything else is type-only.
 * @module @coderrdd/dsh-rdd-goal-tree
 */

import { existsSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'
import type { Context } from '@deepseek-ai/cordis'
import type { SessionId } from '@deepseek-ai/dsh-session'
import { createUserMessage } from '@deepseek-ai/dsh-llm'
// Type-only: pulls the webServer Context declaration merge (ctx.webServer).
import type {} from '@deepseek-ai/dsh-host-webserver'
import { BadgeStore, resolveBadgesFile, serveBadges } from './badges.js'
import { LineageStore, resolveLineageFile } from './lineage.js'
import { serveRddApi } from './rdd-api.js'
import { aggregateGoalTrees, buildNodeDetailView, projectRunView, readClaimSession } from './goaltrees.js'
import { DEFAULT_STALE_MINUTES, StaleLineageSweeper } from './sweeper.js'
import { PlannerCallbackWatcher } from './watcher.js'
import { directWorkspaceMatches, guardDirectWork } from './direct-guard.js'
import { captureChanges } from './change-capture.js'

export const name = 'rdd-goal-tree'
export const inject = ['webServer', 'agents']

/** Plugin configuration (declared inline; every field optional). */
export interface Config {
  /** Record confirmed file-tool changes for claimed tasks. */
  captureTaskChanges?: boolean
  /** Absolute repository root override; default resolves per request from the cwd query. */
  repoRoot?: string
  /** Deliver worker-report callbacks to the Planner session's inbox. Default true. */
  notifyPlanner?: boolean
  /** Ledger scan cadence in milliseconds. Default 5000; <= 0 disables the watcher. */
  scanIntervalMs?: number
  /**
   * Absolute badge-store path override. Default `<DSH_HOME>/rdd-badges.json`
   * (the shipped home is the `DSH_HOME` this process runs under).
   */
  badgesFile?: string
  /**
   * Absolute requirement-lineage store path override. Default
   * `<DSH_HOME>/rdd-lineage.json`.
   */
  lineageFile?: string
  /**
   * Absolute user-level preset-models file override (preset-default-model).
   * Default `~/.rdd/preset-models.json`; the project-level file is always
   * `<repo root>/.rdd/preset-models.json` of the session's workspace. Read
   * fresh on every `session.create`, so edits apply without a restart.
   */
  presetModelsFile?: string
  /**
   * Age (minutes) a lineage record must reach before its never-prompted,
   * never-opened Session counts as residue and is archived (see ./sweeper.ts).
   * Default 30; <= 0 disables the sweeper. `session.archive` on `/rdd-api`
   * stays available either way.
   */
  staleBlankLineageMinutes?: number
}

/**
 * Walk up from a start directory to the nearest `.git` marker; with none,
 * fall back to the start itself — dsh's project-root rule, identical to
 * dsh-rdd-explore's `findRepoRoot`.
 */
function findRepoRoot(start: string): string {
  let dir = resolve(start)
  for (;;) {
    if (existsSync(join(dir, '.git'))) return dir
    const parent = dirname(dir)
    if (parent === dir) return resolve(start)
    dir = parent
  }
}

const ENDPOINT_PATH = '/rdd-goal-tree/runs'
const NODE_DETAIL_PATH = '/rdd-goal-tree/node'
const LIVENESS_PATH = '/rdd-goal-tree/liveness'

/**
 * Whether one run carries a LIVE dsh-bound claim (plugin-perf L3's detail
 * rule): a claim sidecar whose session still resolves in the agents registry
 * — the same liveness source the callback delivery and the liveness route
 * use. Historical claims (finished runs, dead sessions) are exactly the runs
 * NO session renders as its worker view, so they ship slim; a live worker
 * session implies its run ships full, which is precisely when the task text
 * and doc chips are needed. Registry lookups are in-memory — cheap enough
 * to run per request over every node.
 */
function hasLiveClaimSession(run: { nodes: ReadonlyArray<{ claimSessionId: string | null }> }, ctx: Context): boolean {
  return run.nodes.some(node => {
    if (node.claimSessionId === null) return false
    try {
      return ctx.agents.get(node.claimSessionId as SessionId) !== undefined
    } catch {
      return false
    }
  })
}

/**
 * Serve `GET /rdd-goal-tree/runs?cwd=…`: the run list for the session's
 * repository. Default form — run summaries plus slim nodes; full detail only
 * for runs with a LIVE dsh-bound claim (the run some worker session renders
 * NOW — see {@link hasLiveClaimSession}). Detail form `?cwd=…&run=<runId>` —
 * exactly that run with full node detail, in the same `{repoRoot, runs}`
 * envelope (an unknown run yields an empty list, never an error, so
 * old-host/new-client mixes degrade to the slim rendering).
 */
async function serve(req: IncomingMessage, res: ServerResponse, config: Config, ctx: Context, learnRoot: (root: string) => void): Promise<void> {
  const send = (status: number, body: unknown): void => {
    res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
    res.end(JSON.stringify(body))
  }
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    send(405, { error: 'method not allowed' })
    return
  }
  const url = new URL(req.url ?? '/', 'http://localhost')
  const pathname = decodeURIComponent(url.pathname)
  if (pathname !== ENDPOINT_PATH) {
    send(404, { error: 'unknown resource' })
    return
  }
  const cwd = url.searchParams.get('cwd')
  if (cwd === null || cwd.trim() === '') {
    send(400, { error: 'missing cwd query parameter' })
    return
  }
  const runParam = url.searchParams.get('run')
  try {
    const repoRoot = config.repoRoot !== undefined ? resolve(config.repoRoot) : findRepoRoot(cwd)
    learnRoot(repoRoot)
    // repoRoot passed explicitly so doc-pointer resolution (node-doc-links)
    // never depends on the two-level-parent derivation.
    const { runs } = await aggregateGoalTrees(join(repoRoot, '.rdd', 'goal-trees'), repoRoot)
    if (runParam !== null && runParam.trim() !== '') {
      // detail form (plugin-perf L3): one run, full node detail — a client
      // expanding a slim run fetches exactly what it renders.
      const one = runs.find(r => r.runId === runParam)
      send(200, { repoRoot, runs: one === undefined ? [] : [projectRunView(one, true)] })
      return
    }
    // default form: summaries + slim nodes; full detail only for runs a LIVE
    // worker session renders — every run-level scalar stays present so the
    // bar header (and old clients) render unchanged.
    send(200, { repoRoot, runs: runs.map(r => projectRunView(r, hasLiveClaimSession(r, ctx))) })
  } catch (error) {
    send(500, { error: error instanceof Error ? error.message : String(error) })
  }
}

/**
 * Serve `GET /rdd-goal-tree/node?cwd=…&run=…&node=…` — one node's complete
 * read-only detail record for the floating detail panel (node-detail-float):
 * the settled verdict text, the ledger trail (report callbacks + planner audit
 * rows), claim-session identity and the resolved task docs. Same envelope
 * discipline as the runs endpoints: an unknown run or node answers `node:null`
 * (the panel's empty state), never a business 4xx; a missing query parameter is
 * a 400 and only GET/HEAD are served. Nothing here writes engine state.
 * @param req - the incoming request.
 * @param res - the response writer.
 * @param config - deployment configuration (repoRoot override).
 * @param learnRoot - registers the served repository with the callback watcher.
 */
async function serveNode(
  req: IncomingMessage,
  res: ServerResponse,
  config: Config,
  learnRoot: (root: string) => void,
): Promise<void> {
  const send = (status: number, body: unknown): void => {
    res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
    res.end(JSON.stringify(body))
  }
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    send(405, { error: 'method not allowed' })
    return
  }
  const url = new URL(req.url ?? '/', 'http://localhost')
  const cwd = url.searchParams.get('cwd')
  const runId = url.searchParams.get('run')
  const nodeId = url.searchParams.get('node')
  if (cwd === null || cwd.trim() === '' || runId === null || runId.trim() === '' || nodeId === null || nodeId.trim() === '') {
    send(400, { error: 'missing cwd, run or node query parameter' })
    return
  }
  try {
    const repoRoot = config.repoRoot !== undefined ? resolve(config.repoRoot) : findRepoRoot(cwd)
    learnRoot(repoRoot)
    const node = await buildNodeDetailView(repoRoot, runId, nodeId)
    send(200, { repoRoot, runId, nodeId, node })
  } catch (error) {
    send(500, { error: error instanceof Error ? error.message : String(error) })
  }
}

/**
 * Serve `GET /rdd-goal-tree/liveness?cwd=…&run=…&node=…` — and the session-
 * keyed variant `?cwd=…&session_id=…`: read-only session liveness against the
 * agents registry (the SAME source the worker-report callback delivery uses:
 * resolvable = alive). The node-keyed form resolves the claims-sidecar session
 * id first (consumed by the engine bridge's reclaim precheck —
 * RECLAIM_TARGET_ALIVE / unknown fallback); the session-keyed form queries the
 * registry directly with the caller's id (consumed by the bridge's reuse
 * resolution — roster candidates are historical dispatches with no live claim
 * sidecar). Read-only either way, never starts a turn. Without session_id the
 * behavior is unchanged (byte-identical legacy contract).
 */
async function serveLiveness(
  req: IncomingMessage,
  res: ServerResponse,
  config: Config,
  ctx: Context,
  watcher: PlannerCallbackWatcher,
): Promise<void> {
  const send = (status: number, body: unknown): void => {
    res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
    res.end(JSON.stringify(body))
  }
  if (req.method !== 'GET' && req.method !== 'HEAD') {
    send(405, { error: 'method not allowed' })
    return
  }
  const url = new URL(req.url ?? '/', 'http://localhost')
  const sessionIdParam = url.searchParams.get('session_id')
  if (sessionIdParam !== null && sessionIdParam.trim() !== '') {
    // session-keyed probe (inplace-redo-session-reuse): registry direct, no
    // sidecar resolution — the run/node query params are ignored in this form.
    // Failure semantics (liveness-false-dead fix): a registry MISS is
    // 'unknown', never 'dead' — the in-process registry only carries LOADED
    // conversations, so a miss conflates "unloaded but resumable" with
    // "terminal", and a false 'dead' unlocks exactly the wrong action
    // (reclaim/prune of a live worker). A probe EXCEPTION is equally
    // 'unknown' — errors are not death verdicts. Only an explicit terminal
    // signal may ever answer 'dead'; this view has none, so it never does.
    let liveness: 'alive' | 'unknown' = 'unknown'
    let reason = 'session not live in this process (unloaded or terminal — unverifiable here)'
    try {
      const agent = ctx.agents.get(sessionIdParam as SessionId)
      if (agent !== undefined) {
        liveness = 'alive'
        reason = 'agents registry (session-keyed probe)'
      }
    } catch (error) {
      reason = `registry probe failed: ${error instanceof Error ? error.message : String(error)}`
    }
    const direct = url.searchParams.get('direct')
    if (direct) {
      const store = ctx.get('sessions') as { get: (id: string) => {header: {cwd?: string}} | undefined } | undefined
      const cwd = store?.get(sessionIdParam)?.header.cwd ?? ctx.agents.get(sessionIdParam as SessionId)?.session.header.cwd
      const workspace = directWorkspaceMatches(cwd, direct)
      const ready = workspace && watcher.running
      if (ready && cwd) watcher.learn(resolve(cwd, '../../../../..'))
      // Older engines test only direct_guard, so keep their combined check fail-closed.
      send(200, url.searchParams.get('direct_probe') === '2'
        ? { direct_guard: true, workspace_verified: workspace, callback_ready: watcher.running }
        : { direct_guard: ready })
      return
    }
    send(200, { session_id: sessionIdParam, liveness, reason })
    return
  }
  const run = url.searchParams.get('run')
  const node = url.searchParams.get('node')
  if ((run === null || run.trim() === '') || (node === null || node.trim() === '')) {
    send(400, { error: 'missing run or node query parameter' })
    return
  }
  const cwd = url.searchParams.get('cwd') ?? ''
  try {
    const repoRoot = config.repoRoot !== undefined ? resolve(config.repoRoot) : findRepoRoot(cwd)
    // Liveness shortcut (plugin-perf L2): the node-keyed probe reads the one
    // claim sidecar directly instead of aggregating every run — the binding
    // lives in state/claims/<node>.json and nothing else is needed.
    // Failure semantics: identical to the session-keyed form above
    // (liveness-false-dead fix) — miss and exception both answer 'unknown';
    // this view never asserts 'dead'.
    const sessionId = await readClaimSession(join(repoRoot, '.rdd', 'goal-trees'), run, node)
    if (sessionId === null) {
      send(200, { run, node, session_id: null, liveness: 'unknown', reason: 'no dsh session binding on the claim sidecar' })
      return
    }
    let liveness: 'alive' | 'unknown' = 'unknown'
    let reason = 'session not live in this process (unloaded or terminal — unverifiable here)'
    try {
      const agent = ctx.agents.get(sessionId as SessionId)
      if (agent !== undefined) {
        liveness = 'alive'
        reason = 'agents registry (same source as callback delivery)'
      }
    } catch (error) {
      reason = `registry probe failed: ${error instanceof Error ? error.message : String(error)}`
    }
    send(200, { run, node, session_id: sessionId, liveness, reason })
  } catch (error) {
    send(500, { error: error instanceof Error ? error.message : String(error) })
  }
}

/** The plugin-owned display stores the anonymous routes render from. */
interface RouteStores {
  badges: BadgeStore
  lineage: LineageStore
}

/** Build the display-layer stores (badge pins + requirement lineage). */
function createRouteStores(config: Config): RouteStores {
  return {
    badges: new BadgeStore(resolveBadgesFile(config.badgesFile)),
    lineage: new LineageStore(resolveLineageFile(config.lineageFile)),
  }
}

/**
 * Register the authenticated read-only prefix route: the runs view, the single
 * node detail view (node-detail-float), and the node-keyed liveness probe.
 * Every branch only reads engine state, and the watcher learns each served
 * repository root so new ledgers are picked up.
 * @param ctx - host plugin context (webServer + agents).
 * @param config - deployment configuration.
 * @param watcher - the callback watcher that learns served roots.
 */
function registerReadRoutes(ctx: Context, config: Config, watcher: PlannerCallbackWatcher): void {
  ctx.effect(
    () => ctx.webServer.register({
      kind: 'prefix',
      path: '/rdd-goal-tree',
      handler: (req: IncomingMessage, res: ServerResponse): Promise<void> | void => {
        const pathname = decodeURIComponent(new URL(req.url ?? '/', 'http://localhost').pathname)
        if (pathname === LIVENESS_PATH) return serveLiveness(req, res, config, ctx, watcher)
        if (pathname === NODE_DETAIL_PATH) return serveNode(req, res, config, root => watcher.learn(root))
        return serve(req, res, config, ctx, root => watcher.learn(root))
      },
    }),
    'rdd-goal-tree: read-only run status + node detail + claim liveness route',
  )
}

/**
 * Engine liveness probe (inplace-redo-session-reuse): the delivery bridge and
 * start-role resolve reuse candidates through the session-keyed
 * `GET /rdd-goal-tree/liveness?...&session_id=...` form, but those engine
 * shells hold no launch token — under the prefix route's default
 * authentication every probe answers 401 and degrades to 'unknown', so
 * session reuse silently never resolves and dispatch always creates fresh
 * sessions. Register the exact liveness path anonymously (read-only,
 * loopback-served, no state mutated); the rest of the prefix — notably the
 * runs view — keeps requiring authentication.
 * @param ctx - host plugin context.
 * @param config - deployment configuration.
 */
function registerLivenessProbe(ctx: Context, config: Config, watcher: PlannerCallbackWatcher): void {
  ctx.effect(
    () => ctx.webServer.register({
      kind: 'exact',
      path: LIVENESS_PATH,
      auth: 'anonymous',
      handler: (req: IncomingMessage, res: ServerResponse): Promise<void> => serveLiveness(req, res, config, ctx, watcher),
    }),
    'rdd-goal-tree: anonymous engine liveness probe route',
  )
}

/**
 * Role badges: the engine pins chips onto a dispatched session (planner /
 * task / node / role) and the sidebar client half polls them. Display-layer
 * data, so it lives in the plugin's own store rather than the Session log.
 * Anonymous on purpose: the RDD engine's HTTP callers (start-role.ps1 and the
 * delivery bridge) hold no launch token, exactly like their calls to this
 * plugin's other routes; the payload is display-only and loopback-served.
 * @param ctx - host plugin context.
 * @param stores - the display stores to serve from.
 */
function registerBadgeRoute(ctx: Context, stores: RouteStores): void {
  ctx.effect(
    () => ctx.webServer.register({
      kind: 'prefix',
      path: '/rdd-badges',
      auth: 'anonymous',
      handler: (req: IncomingMessage, res: ServerResponse): Promise<void> => serveBadges(
        req,
        res,
        stores.badges,
        decodeURIComponent(new URL(req.url ?? '/', 'http://localhost').pathname),
      ),
    }),
    'rdd-goal-tree: per-session role badge store',
  )
}

/**
 * Role handoff carrier: the engine's four `/api` RPCs need a launch credential
 * a shell does not hold (401), so the plugin republishes the same methods under
 * this anonymous prefix with the same envelope and response body. The caller
 * keeps one code path; only its base URL changes. `session.setBadges` here
 * writes the plugin's badge store, replacing the retired Session event.
 * `session.create` with `modelPolicy: "preset-config"` additionally pins the
 * preset's configured model (preset-default-model); the user-level file is
 * overridable so the smoke suite never reads the operator's real one.
 * @param ctx - host plugin context.
 * @param config - deployment configuration.
 * @param stores - the display stores the RPCs write/read.
 */
function registerRddApiRoute(ctx: Context, config: Config, stores: RouteStores): void {
  const rddApiOptions = config.presetModelsFile === undefined ? {} : { presetModelsFile: config.presetModelsFile }
  ctx.effect(
    () => ctx.webServer.register({
      kind: 'prefix',
      path: '/rdd-api',
      auth: 'anonymous',
      handler: (req: IncomingMessage, res: ServerResponse): Promise<void> => serveRddApi(
        req,
        res,
        ctx,
        stores.badges,
        stores.lineage,
        decodeURIComponent(new URL(req.url ?? '/', 'http://localhost').pathname),
        rddApiOptions,
      ),
    }),
    'rdd-goal-tree: anonymous RPC republication for the engine handoff',
  )
}

/**
 * Requirement grouping: the recorded child → requirement-root links, read by
 * the sidebar client half so grouped rows can name their requirement.
 * @param ctx - host plugin context.
 * @param stores - the display stores to serve from.
 */
function registerLineageRoute(ctx: Context, stores: RouteStores): void {
  ctx.effect(
    () => ctx.webServer.register({
      kind: 'prefix',
      path: '/rdd-lineage',
      auth: 'anonymous',
      handler: (req: IncomingMessage, res: ServerResponse): void => {
        if (req.method !== 'GET' && req.method !== 'HEAD') {
          res.writeHead(405, { 'content-type': 'application/json; charset=utf-8' })
          res.end(JSON.stringify({ error: 'method not allowed' }))
          return
        }
        res.writeHead(200, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
        res.end(JSON.stringify({ version: 1, sessions: stores.lineage.list() }))
      },
    }),
    'rdd-goal-tree: requirement lineage store',
  )
}

/** Start the worker-report → Planner callback watcher (unless configured off). */
function startCallbackWatcher(ctx: Context, config: Config, watcher: PlannerCallbackWatcher): void {
  if (config.notifyPlanner === false || (config.scanIntervalMs ?? 5_000) <= 0) return
  ctx.effect(() => {
    watcher.start()
    return () => watcher.stop()
  }, 'rdd-goal-tree: worker-report callback watcher')
}

/**
 * Residue cleanup: a lineage Session created with a requirement parent but
 * never prompted or opened is exactly what the host's New Session adopts as
 * its next draft — archive it once it is stale, so an unrelated conversation
 * never lands under a requirement root (see ./sweeper.ts).
 * @param ctx - host plugin context.
 * @param config - deployment configuration.
 * @param lineage - the requirement lineage store.
 */
function startStaleLineageSweeper(ctx: Context, config: Config, lineage: LineageStore): void {
  const sweeper = new StaleLineageSweeper(ctx, lineage, config.staleBlankLineageMinutes ?? DEFAULT_STALE_MINUTES)
  if (!sweeper.enabled) return
  ctx.effect(() => {
    sweeper.start()
    return () => sweeper.stop()
  }, 'rdd-goal-tree: stale blank lineage sweeper')
}

/**
 * Plugin body: register the read-only routes and start the background arms.
 * @param ctx - host plugin context carrying the webServer and agents services.
 * @param config - deployment configuration.
 */
export function apply(ctx: Context, config: Config = {}): void {
  guardDirectWork(ctx)
  if (config.captureTaskChanges !== false) captureChanges(ctx, config.repoRoot)
  const watcher = new PlannerCallbackWatcher(ctx, config.notifyPlanner !== false, config.scanIntervalMs ?? 5_000, createUserMessage)
  const stores = createRouteStores(config)
  registerReadRoutes(ctx, config, watcher)
  registerLivenessProbe(ctx, config, watcher)
  registerBadgeRoute(ctx, stores)
  registerRddApiRoute(ctx, config, stores)
  registerLineageRoute(ctx, stores)
  startCallbackWatcher(ctx, config, watcher)
  startStaleLineageSweeper(ctx, config, stores.lineage)
}
