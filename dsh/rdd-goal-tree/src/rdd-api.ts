/**
 * rdd-goal-tree, RPC half: an anonymous republication of the few client-request
 * methods the RDD engine drives during a handoff.
 *
 * The engine talks to the Web GUI from a shell that holds no launch
 * credential, so `/api` answers 401 before any handler runs. This surface
 * accepts the SAME `{type, rpcId, method, payload}` envelope the gateway
 * expects, performs the work in-process against the controllers the GUI itself
 * uses, and answers the same `{result: {ok, value | error}}` body — so the
 * caller keeps one code path and only its base URL changes.
 *
 * Published methods: `agentPreset.list`, `workspace.create`, `session.create`,
 * `session.rename`, `session.prompt`, and `session.setBadges` (which now writes
 * the plugin's badge store instead of a Session event). Anything else answers
 * 404, so this stays a narrow surface rather than a second gateway.
 *
 * `session.create` is the one method that does more than forward: a request
 * carrying `parentSessionId` is created through the host's own composition
 * sequence WITH that requirement identity in the Session header (see
 * {@link createLineageSession}), because the 0.2.x create request cannot carry
 * it while the sidebar still nests by `header.parentSession`.
 *
 * @module @coderrdd/dsh-rdd-goal-tree/rdd-api
 */

import type { IncomingMessage, ServerResponse } from 'node:http'
import { randomUUID } from 'node:crypto'
import { mkdir } from 'node:fs/promises'
import type { Context } from '@deepseek-ai/cordis'
import { installModelSelection } from '@deepseek-ai/dsh-agent'
import { readJsonBody, validateBadges, type BadgeStore } from './badges.js'
import type { LineageStore } from './lineage.js'

/** The controller subset this surface republishes (structural, so no package edge). */
interface SessionControllerLike {
  create(request: {
    readonly workspaceId?: string
    readonly cwd?: string
    readonly sessionId?: string
    readonly agentPreset?: string
  }): Promise<{
    readonly sessionId: string
    readonly agentPreset?: string
  }>
  rename(request: { readonly sessionId: string; readonly title: string }): Promise<{ readonly title: string; readonly seq: number }>
  prompt(
    request: {
      readonly requestId: string
      readonly sessionId: string
      readonly mode: 'queue' | 'steer'
      readonly content: readonly { readonly type: 'text'; readonly text: string }[]
    },
    signal: AbortSignal,
  ): Promise<unknown>
}

/** The workspace controller subset: resolve-or-create by path, plus manual order. */
interface WorkspaceControllerLike {
  create(request: { readonly path: string }): Promise<{
    readonly workspace: { readonly workspaceId: string; readonly sessionIds?: readonly string[] }
  }>
  insertSessionBefore(request: {
    readonly workspaceId: string
    readonly sessionId: string
    readonly beforeSessionId?: string
  }): Promise<unknown>
}

/** The session store subset: one created session's header directory. */
interface SessionStoreLike {
  get(sessionId: string): { readonly header: { readonly cwd?: string } } | undefined
}

/** The preset roster subset: the listing plus the creation path's resolve/mount pair. */
interface PresetRegistryLike {
  list(): Promise<readonly { readonly id: string; readonly name?: string; readonly description?: string; readonly order?: number; readonly broken?: unknown }[]>
  /** Resolve a requested preset id (or the default) without starting an Agent. */
  resolve(id?: string): Promise<{ readonly id: string }>
  /** Mount one resolved preset into an unpublished Agent's scope. */
  mount(agentCtx: Context, id?: string): Promise<unknown>
}

/**
 * The agent registry subset the host's own creation path drives. `meta` is the
 * durable Session metadata: `cwd`/`agentPreset` as the host writes them, plus
 * `parentSession` — the 0.1.x lineage field the host still stores and the
 * sidebar still nests by.
 */
interface AgentRegistryLike {
  create(options: {
    readonly sessionId: string
    readonly agentOptions?: unknown
    readonly meta: {
      readonly cwd?: string
      readonly parentSession?: string
      readonly agentPreset?: string
    }
    readonly setup: (agentCtx: Context) => void | Promise<void>
  }): Promise<{ readonly agent: unknown }>
}

/** One workspace: the directory it owns plus the attach the host creation path performs. */
interface WorkspaceLike {
  readonly path: string
  attachSession(sessionId: string): Promise<void>
}

/** The workspace registry subset: resolve one workspace by id, exactly as the host does. */
interface WorkspaceRegistryLike {
  get(id: string): WorkspaceLike | undefined
}

/** The default-model service subset the creation path reads through live getters. */
interface AgentDefaultModelLike {
  currentSelection(): {
    readonly provider: string
    readonly model: string
    readonly reasoningEffort?: string
  }
}

/** The filesystem service subset that canonicalizes a project directory. */
interface FilesystemLike {
  resolve(path: string): Promise<unknown>
  processPath(target: unknown): string
}

/** Answer one JSON body. */
function send(res: ServerResponse, status: number, body: unknown): void {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
  res.end(JSON.stringify(body))
}

/** Gateway-shaped success envelope. */
function ok(res: ServerResponse, value: unknown): void {
  send(res, 200, { result: { ok: true, value } })
}

/** Gateway-shaped business failure envelope (HTTP 200, `ok: false`). */
function fail(res: ServerResponse, code: string, message: string, details: unknown = {}): void {
  send(res, 200, { result: { ok: false, error: { code, message, details } } })
}

/** Read one required string member. */
function requiredString(payload: Record<string, unknown>, name: string): string {
  const value = payload[name]
  if (typeof value !== 'string' || value.trim() === '') throw new Error(`${name} must be a non-empty string`)
  return value
}

/** Read one optional string member. */
function optionalString(payload: Record<string, unknown>, name: string): string | undefined {
  const value = payload[name]
  if (value === undefined || value === null) return undefined
  if (typeof value !== 'string') throw new Error(`${name} must be a string when present`)
  return value
}

/**
 * Place a freshly created Session next to its requirement's existing rows.
 * The sidebar's only ordering lever is the workspace's manual order, so this is
 * where a plugin can make one requirement read as a cluster. A missing cwd,
 * order, or anchor leaves the order untouched.
 *
 * Current host builds read neither the `updated` nor the `manual` order off this
 * workspace `sessionIds` sequence, so the reorder has no visible effect today —
 * the grouping itself is carried by the Session header's `parentSession` (see
 * {@link createLineageSession}). Kept because it is harmless and remains the
 * right lever if a host build reads the account order again.
 */
async function clusterRequirement(
  ctx: Context,
  workspaces: WorkspaceControllerLike,
  lineage: LineageStore,
  sessionId: string,
  root: string,
): Promise<void> {
  const sessions = ctx.get('sessions') as SessionStoreLike | undefined
  const cwd = sessions?.get(sessionId)?.header.cwd
  if (cwd === undefined || cwd === '') return
  const view = await workspaces.create({ path: cwd })
  const order = view.workspace.sessionIds ?? []
  const siblings = order.filter(id => id !== sessionId && lineage.rootOf(id) === root)
  let before: string | undefined
  if (siblings.length > 0) before = siblings[0]
  else {
    const rootIndex = order.indexOf(root)
    if (rootIndex >= 0 && rootIndex + 1 < order.length) before = order[rootIndex + 1]
  }
  if (before === undefined || before === sessionId) return
  await workspaces.insertSessionBefore({
    workspaceId: view.workspace.workspaceId,
    sessionId,
    beforeSessionId: before,
  })
}

/** One creation request the engine sends: placement plus the requirement parent. */
interface LineageCreateRequest {
  readonly workspaceId?: string
  readonly cwd?: string
  readonly agentPreset?: string
  /** The engine's resolved requirement root (never empty when this path runs). */
  readonly parent: string
}

/** The `session.create` value: every creation path answers this same shape. */
interface SessionCreateValue {
  readonly sessionId: string
  readonly agentPreset?: string
}

/** Host-equivalent Agent composition: the preset identity plus its pre-publication setup. */
interface AgentComposition {
  readonly agentPreset?: string
  readonly setup: (agentCtx: Context) => void | Promise<void>
}

/**
 * Compose one Agent the way the host creation path does: model selection
 * always, plus the resolved preset mount when a roster is mounted. Without a
 * roster the setup carries model selection only and names no preset — the same
 * branch the host takes.
 * @param ctx - host context carrying the preset roster.
 * @param presetId - requested preset, or undefined for the configured default.
 * @returns the resolved preset identity and its setup callback.
 */
async function composeAgent(ctx: Context, presetId: string | undefined): Promise<AgentComposition> {
  const presets = ctx.get('agentPresets') as PresetRegistryLike | undefined
  if (presets === undefined) {
    return {
      setup: (agentCtx) => {
        installModelSelection(agentCtx)
      },
    }
  }
  const resolvedId = (await presets.resolve(presetId)).id
  return {
    agentPreset: resolvedId,
    setup: async (agentCtx) => {
      installModelSelection(agentCtx)
      await presets.mount(agentCtx, resolvedId)
    },
  }
}

/**
 * The default model selection as live getters, so a Session that records no
 * selection follows default changes (the host's own `agentOptions` contract).
 * @param defaults - the default-model service, when this deployment mounts one.
 * @returns the option object, or undefined to let the Agent keep its own.
 */
function agentOptionsOf(defaults: AgentDefaultModelLike | undefined): unknown {
  if (defaults === undefined) return undefined
  return {
    get provider() { return defaults.currentSelection().provider },
    get model() { return defaults.currentSelection().model },
    get reasoningEffort() { return defaults.currentSelection().reasoningEffort },
  }
}

/**
 * Canonical spelling of a project directory, which is what new Session headers
 * record (and what the workspace attach validates against).
 * @param ctx - host context, optionally carrying the filesystem service.
 * @param cwd - the requested project directory.
 * @returns the canonical spelling, or the request's own spelling without `fs`.
 */
async function canonicalCwd(ctx: Context, cwd: string): Promise<string> {
  const filesystem = ctx.get('fs') as FilesystemLike | undefined
  if (filesystem === undefined) return cwd
  return filesystem.processPath(await filesystem.resolve(cwd))
}

/**
 * Create one Session THROUGH the host's own creation path, i.e. with no
 * requirement identity. This serves the no-parent branch and every degraded
 * branch above it: the caller gets the authoritative host answer, and the
 * requirement link is still recorded afterwards so the hover tag keeps working.
 * @param ctx - host context (workspace controller, session store).
 * @param sessions - the host session controller.
 * @param workspaces - the host workspace controller.
 * @param lineage - the requirement-link store.
 * @param request - the engine's creation request.
 * @param sessionId - identity to create under; omitted lets the host mint one.
 * @returns the response value.
 */
async function createHostSession(
  ctx: Context,
  sessions: SessionControllerLike,
  workspaces: WorkspaceControllerLike,
  lineage: LineageStore,
  request: LineageCreateRequest,
  sessionId?: string,
): Promise<SessionCreateValue> {
  const created = await sessions.create({
    ...sessionId === undefined ? {} : { sessionId },
    ...request.workspaceId === undefined ? {} : { workspaceId: request.workspaceId },
    ...request.cwd === undefined ? {} : { cwd: request.cwd },
    ...request.agentPreset === undefined ? {} : { agentPreset: request.agentPreset },
  })
  // Display-layer only: the session exists and is usable whether or not the
  // requirement link lands (the policy this surface has always used).
  try {
    const root = lineage.record(created.sessionId, request.parent)
    await clusterRequirement(ctx, workspaces, lineage, created.sessionId, root)
  } catch {
    // Cosmetic: losing the link costs the hover tag and the cluster, nothing else.
  }
  return {
    sessionId: created.sessionId,
    ...created.agentPreset === undefined ? {} : { agentPreset: created.agentPreset },
  }
}

/**
 * Create one Session that CARRIES its requirement identity.
 *
 * The 0.2.x host `session.create` accepts no parent field and its create path
 * never writes `header.parentSession`, while the sidebar still nests by exactly
 * that field (`nestByParent` reads `parentId ?? parentSessionId`). So this
 * path reproduces the host's own creation sequence — workspace resolution,
 * preset composition, canonical cwd, `ctx.agents.create`, workspace attach —
 * with the single addition of `meta.parentSession`; the host then renders the
 * chevron, the indent, the collapse memory and the ordering-independence with
 * no client change.
 *
 * The copy is deliberately narrow: the fallback on `agents.create` failure and
 * the equivalence nail in the smoke suite are what keep it from drifting away
 * from `sessionController.create`.
 *
 * @param ctx - host context carrying agents, workspaces, presets, model, fs.
 * @param sessions - the host session controller (fallback path).
 * @param workspaces - the host workspace controller (fallback/cluster path).
 * @param lineage - the requirement-link store.
 * @param request - the engine's creation request plus its resolved parent.
 * @returns the response value, always shaped like the host's own.
 */
async function createLineageSession(
  ctx: Context,
  sessions: SessionControllerLike,
  workspaces: WorkspaceControllerLike,
  lineage: LineageStore,
  request: LineageCreateRequest,
): Promise<SessionCreateValue> {
  const degrade = (reason: string, mintedSessionId?: string): Promise<SessionCreateValue> => {
    // One line, never silent: "the handoff ran but the row is not grouped" has
    // to be diagnosable from the host log (design D5).
    ctx.logger.warn(`rdd-goal-tree: lineage session.create degraded (${reason}) — the handoff proceeds without the sidebar group`)
    return createHostSession(ctx, sessions, workspaces, lineage, request, mintedSessionId)
  }

  // `workspaceId ⊕ cwd`: the host rejects both and resolves the rest itself.
  if (request.workspaceId !== undefined && request.cwd !== undefined) {
    throw new Error('session.create accepts workspaceId or cwd, not both')
  }
  let workspace: WorkspaceLike | undefined
  if (request.workspaceId !== undefined) {
    const registry = ctx.get('workspaceRegistry') as WorkspaceRegistryLike | undefined
    workspace = registry?.get(request.workspaceId)
    // Unknown workspace (or no registry in this deployment) stays the host
    // path's call: it answers the authoritative error, and succeeds when only
    // this plugin is missing the service.
    if (workspace === undefined) return degrade('workspace unavailable to the plugin')
  }
  const cwd = workspace?.path ?? request.cwd
  // The host owns a default project directory; this surface has none, so an
  // unnamed location degrades instead of inventing one.
  if (cwd === undefined || cwd === '') return degrade('no resolvable project directory')
  const agents = ctx.get('agents') as AgentRegistryLike | undefined
  if (agents === undefined) return degrade('no agent registry mounted')

  // Preset errors stay errors (the host create fails on them too), so compose
  // before touching the store or the filesystem.
  const composition = await composeAgent(ctx, request.agentPreset)
  // Mint first: the parent is baked into the header at creation time, so the
  // folded root has to be known before anything is written.
  const sessionId = `session-${randomUUID()}`
  let root: string
  try {
    // The engine's requirement parent is stored verbatim and is exactly what the
    // header records below, so the hover tag and the group head name one session.
    // No folding: an archive's root session is often created from the previous
    // requirement's session, and folding it would merge two requirements into a
    // single sidebar group (2026-11-27 ruling on design D4).
    root = lineage.record(sessionId, request.parent)
  } catch (error) {
    return degrade(`lineage store unavailable: ${error instanceof Error ? error.message : String(error)}`)
  }
  try {
    await mkdir(cwd, { recursive: true })
  } catch (error) {
    throw new Error(`failed to ensure project directory "${cwd}": ${String(error)}`, { cause: error })
  }
  const canonical = await canonicalCwd(ctx, cwd)
  try {
    await agents.create({
      sessionId,
      agentOptions: agentOptionsOf(ctx.get('agentDefaultModel') as AgentDefaultModelLike | undefined),
      // The ONE difference from the host path: the requirement identity.
      meta: {
        cwd: canonical,
        ...composition.agentPreset === undefined ? {} : { agentPreset: composition.agentPreset },
        parentSession: root,
      },
      setup: composition.setup,
    })
  } catch (error) {
    // Degrade ONLY around the create call — nothing was created, so the host
    // path under the SAME identity is a clean retry. The attach below is not in
    // this envelope: there the Session already exists and a retry would create
    // a second one (the host's own semantics).
    return degrade(`agents.create failed: ${error instanceof Error ? error.message : String(error)}`, sessionId)
  }
  if (workspace !== undefined) {
    // Same action, same semantics, no fallback: the host reports
    // `session/workspace-attach-failed` here too.
    await workspace.attachSession(sessionId)
  }
  try {
    await clusterRequirement(ctx, workspaces, lineage, sessionId, root)
  } catch {
    // Cosmetic, exactly as on the host path.
  }
  return {
    sessionId,
    ...composition.agentPreset === undefined ? {} : { agentPreset: composition.agentPreset },
  }
}

/**
 * Serve `POST /rdd-api/<method>` with the client-request envelope.
 * @param req - incoming HTTP request.
 * @param res - response writer.
 * @param ctx - host context carrying the controllers.
 * @param store - badge store for `session.setBadges`.
 * @param pathname - decoded request path.
 * @returns after the response is written.
 */
export async function serveRddApi(
  req: IncomingMessage,
  res: ServerResponse,
  ctx: Context,
  store: BadgeStore,
  lineage: LineageStore,
  pathname: string,
): Promise<void> {
  if (req.method !== 'POST') {
    send(res, 405, { error: 'method not allowed' })
    return
  }
  const method = pathname.slice('/rdd-api/'.length)
  let body: unknown
  try {
    body = await readJsonBody(req)
  } catch (error) {
    fail(res, 'bad-request', error instanceof Error ? error.message : String(error))
    return
  }
  if (typeof body !== 'object' || body === null || Array.isArray(body)) {
    fail(res, 'bad-request', 'body must be an object')
    return
  }
  const envelope = body as Record<string, unknown>
  const payload = (typeof envelope.payload === 'object' && envelope.payload !== null && !Array.isArray(envelope.payload)
    ? envelope.payload
    : {}) as Record<string, unknown>
  const rpcId = typeof envelope.rpcId === 'string' ? envelope.rpcId : randomUUID()

  const sessions = ctx.get('sessionController') as SessionControllerLike | undefined
  const workspaces = ctx.get('workspaceController') as WorkspaceControllerLike | undefined
  if (sessions === undefined || workspaces === undefined) {
    fail(res, 'internal', 'this deployment mounts no session/workspace controller')
    return
  }

  try {
    switch (method) {
      case 'agentPreset.list': {
        const presets = ctx.get('agentPresets') as PresetRegistryLike | undefined
        if (presets === undefined) throw new Error('this deployment mounts no preset registry')
        const rows = await presets.list()
        ok(res, {
          presets: rows.map(row => ({
            id: row.id,
            ...row.name === undefined ? {} : { name: row.name },
            ...row.description === undefined ? {} : { description: row.description },
            ...row.order === undefined ? {} : { order: row.order },
            ...row.broken === undefined ? {} : { broken: row.broken },
          })),
        })
        return
      }
      case 'workspace.create': {
        const created = await workspaces.create({ path: requiredString(payload, 'path') })
        ok(res, { workspace: { workspaceId: created.workspace.workspaceId }, created: false })
        return
      }
      case 'session.create': {
        const agentPreset = optionalString(payload, 'agentPreset')
        const workspaceId = optionalString(payload, 'workspaceId')
        const cwd = optionalString(payload, 'cwd')
        const parent = optionalString(payload, 'parentSessionId')
        // Requirement grouping: a parent-bearing request is created WITH that
        // identity in the Session header, so the host's own sidebar nests and
        // collapses the row (the 0.2.x create request cannot carry it, but
        // `header.parentSession` is still stored and still read).
        if (parent !== undefined && parent.trim() !== '') {
          ok(res, await createLineageSession(ctx, sessions, workspaces, lineage, {
            ...workspaceId === undefined ? {} : { workspaceId },
            ...cwd === undefined ? {} : { cwd },
            ...agentPreset === undefined ? {} : { agentPreset },
            parent: parent.trim(),
          }))
          return
        }
        // No requirement parent (top-level dispatch, -NoLineage, unanchored):
        // the host create is byte-identical to the pre-change path.
        const created = await sessions.create({
          ...workspaceId === undefined ? {} : { workspaceId },
          ...cwd === undefined ? {} : { cwd },
          ...agentPreset === undefined ? {} : { agentPreset },
        })
        ok(res, {
          sessionId: created.sessionId,
          ...created.agentPreset === undefined ? {} : { agentPreset: created.agentPreset },
        })
        return
      }
      case 'session.rename': {
        const accepted = await sessions.rename({
          sessionId: requiredString(payload, 'sessionId'),
          title: requiredString(payload, 'title'),
        })
        ok(res, { title: accepted.title, seq: accepted.seq })
        return
      }
      case 'session.prompt': {
        const mode = payload.mode
        // The controller's prompt(request, signal) contract requires a signal; this
        // anonymous surface has no caller cancellation to forward, so it admits
        // with a never-aborted one (same semantics as the gateway's no-cancel path).
        await sessions.prompt({
          requestId: rpcId,
          sessionId: requiredString(payload, 'sessionId'),
          mode: mode === 'steer' ? 'steer' : 'queue',
          content: Array.isArray(payload.content) ? payload.content as readonly { type: 'text'; text: string }[] : [],
        }, new AbortController().signal)
        ok(res, { accepted: true })
        return
      }
      case 'session.setBadges': {
        const sessionId = requiredString(payload, 'sessionId')
        const badges = validateBadges(payload.badges)
        store.set(sessionId, badges)
        ok(res, { badges, seq: 0 })
        return
      }
      default:
        send(res, 404, { error: `rdd-api does not publish ${JSON.stringify(method)}` })
        return
    }
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    if (method === 'session.setBadges') {
      fail(res, 'badges-invalid', message, { sessionId: payload.sessionId })
      return
    }
    fail(res, 'internal', message)
  }
}