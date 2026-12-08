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
 * `session.rename`, `session.prompt`, `session.setBadges` (which now writes
 * the plugin's badge store instead of a Session event), and `session.archive`
 * (residue cleanup, see ./sweeper.ts). Anything else answers 404, so this stays
 * a narrow surface rather than a second gateway.
 *
 * `session.create` is the one method that does more than forward: a request
 * carrying `parentSessionId` is created through the host's own composition
 * sequence WITH that requirement identity in the Session header (see
 * {@link createLineageSession}), because the 0.2.x create request cannot carry
 * it while the sidebar still nests by `header.parentSession`.
 *
 * Preset default models (preset-default-model): a request that carries the
 * machine-readable marker `modelPolicy: "preset-config"` — only the engine's
 * `start-role` sends it, the GUI's manual New Session never reaches this
 * surface — additionally resolves the preset's configured model from the two
 * `preset-models.json` files (see ./_vendor/preset-models.ts) BEFORE anything
 * is created, validates it against the host's live model catalog, and pins the
 * new Session on it through `agents.create({ agentOptions })` plus
 * `agent.model.select()` inside setup: effective before the first request,
 * visible in the GUI's model chip, and never touching the deployment default
 * (`agentDefaultModel.saveSelection` is the one path this surface does NOT
 * use). A configured-but-unavailable model fails the call with an actionable
 * error and creates nothing; an unconfigured preset keeps the byte-identical
 * pre-feature path. The create value echoes `modelResolution` so the engine
 * can print the effective model and its source.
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
import {
  PresetModelsError,
  loadPresetModels,
  projectPresetModelsFile,
  resolvePresetModel,
  userPresetModelsFile,
  type ModelRoute,
  type ModelResolution,
} from './_vendor/preset-models.js'

/** The only `modelPolicy` value this surface honors. */
const PRESET_CONFIG_POLICY = 'preset-config'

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

/** The workspace controller subset: resolve-or-create by path, manual order, and the archive set. */
interface WorkspaceControllerLike {
  create(request: { readonly path: string }): Promise<{
    readonly workspace: { readonly workspaceId: string; readonly sessionIds?: readonly string[] }
  }>
  insertSessionBefore(request: {
    readonly workspaceId: string
    readonly sessionId: string
    readonly beforeSessionId?: string
  }): Promise<unknown>
  /**
   * Add one Session to the registry-global archive set (the GUI's Archive
   * action). Without `stopActivity` a Session with running work is refused
   * as `workspace/session-active`; an unknown id answers `session/not-found`.
   */
  archiveSession(request: { readonly sessionId: string; readonly stopActivity?: boolean }): Promise<{
    readonly archivedSessionIds: readonly string[]
  }>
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

/** A model selection as this surface spells it (the host brands the effort; runtime is a string). */
interface ModelSelectionLike {
  readonly provider: string
  readonly model: string
  readonly reasoningEffort?: string
}

/** The unpublished Agent subset setup may drive: record the Session's model choice (durable, default-safe). */
interface AgentLike {
  readonly model: {
    select(selection: ModelSelectionLike): void
  }
}

/**
 * The agent registry subset the host's own creation path drives. `meta` is the
 * durable Session metadata: `cwd`/`agentPreset` as the host writes them, plus
 * `parentSession` — the 0.1.x lineage field the host still stores and the
 * sidebar still nests by. `setup` receives the unpublished Agent (the host's
 * `AgentSetup` contract) so a pinned model can be recorded before publication.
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
    readonly setup: (agentCtx: Context, agent: AgentLike) => void | Promise<void>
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

/**
 * The LLM service subset that validates one route against the live model
 * catalog (unregistered provider / unknown model / unsupported effort all
 * reject) — the only availability oracle a pinned model is checked against.
 */
interface LlmLike {
  resolveCallConfig(config: ModelRoute): Promise<unknown>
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
  view?: { readonly workspace: { readonly workspaceId: string; readonly sessionIds?: readonly string[] } },
): Promise<void> {
  // session-group-root: the create path resolves the workspace view once (to
  // predict whether the host will honour the parent) and hands it over here,
  // sparing a second idempotent `workspace.create` round-trip.
  let resolved = view
  if (resolved === undefined) {
    const sessions = ctx.get('sessions') as SessionStoreLike | undefined
    const cwd = sessions?.get(sessionId)?.header.cwd
    if (cwd === undefined || cwd === '') return
    resolved = await workspaces.create({ path: cwd })
  }
  const order = resolved.workspace.sessionIds ?? []
  const siblings = order.filter(id => id !== sessionId && lineage.rootOf(id) === root)
  let before: string | undefined
  if (siblings.length > 0) before = siblings[0]
  else {
    const rootIndex = order.indexOf(root)
    if (rootIndex >= 0 && rootIndex + 1 < order.length) before = order[rootIndex + 1]
  }
  if (before === undefined || before === sessionId) return
  await workspaces.insertSessionBefore({
    workspaceId: resolved.workspace.workspaceId,
    sessionId,
    beforeSessionId: before,
  })
}

/**
 * One creation request the engine sends: placement, the requirement parent
 * when it has one, and the pinned model when the policy resolved one.
 */
interface LineageCreateRequest {
  readonly workspaceId?: string
  readonly cwd?: string
  readonly agentPreset?: string
  /** The engine's resolved requirement root; absent for top-level dispatch / -NoLineage. */
  readonly parent?: string
  /** A preset-configured, catalog-validated route to pin the Session on. */
  readonly pinned?: ModelRoute
}

/** The `modelResolution` echo: what the policy decided, for the engine to print. */
interface ModelResolutionValue {
  readonly policy: typeof PRESET_CONFIG_POLICY
  readonly preset: string
  readonly outcome: ModelResolution['kind']
  readonly provider?: string
  readonly model?: string
  readonly reasoningEffort?: string
  /** `fallback` when the primary was rejected and the fallback served. */
  readonly via?: 'primary' | 'fallback'
  readonly primaryProvider?: string
  readonly primaryModel?: string
  /** Which file decided (`unconfigured` names no file). */
  readonly source?: 'user' | 'project'
  readonly sourcePath?: string
}

/**
 * The `session.create` value: every creation path answers this same shape.
 * `modelResolution` rides only on policy-marked requests; `warnings` only when
 * the configuration files carried ignorable content — so an unmarked request
 * answers exactly the pre-feature `{sessionId, agentPreset?}`.
 */
interface SessionCreateValue {
  readonly sessionId: string
  readonly agentPreset?: string
  /**
   * The accepted requirement parent (session-group-root): present ONLY when the
   * host kept the link, so the engine's grouping narration can be decided from
   * this echo instead of guessing from the carrier's base URL.
   */
  readonly parentSessionId?: string
  /**
   * Why a REQUESTED parent did not take effect: `parent-not-in-workspace` (the
   * host's `nestByParent` will drop it) or `degraded: <reason>` (the identity
   * path fell back to the host create, which cannot carry the field). Absent
   * when no parent was requested.
   */
  readonly parentSessionDropped?: string
  readonly modelResolution?: ModelResolutionValue
  readonly warnings?: readonly string[]
}

/** Host-equivalent Agent composition: the preset identity plus its pre-publication setup. */
interface AgentComposition {
  readonly agentPreset?: string
  /** Receives the unpublished Agent (the host's `AgentSetup` contract) so a pinned model can be recorded. */
  readonly setup: (agentCtx: Context, agent: AgentLike) => void | Promise<void>
}

/**
 * Compose one Agent the way the host creation path does: model selection
 * always, plus the resolved preset mount when a roster is mounted. Without a
 * roster the setup carries model selection only and names no preset — the same
 * branch the host takes. With a pinned route the setup additionally records
 * the choice on the unpublished Agent (`agent.model.select` — a Session
 * `model/selection` event, never `agentDefaultModel.saveSelection`), so the
 * first request resolves it and the GUI chip shows it.
 * @param ctx - host context carrying the preset roster.
 * @param presetId - requested preset, or undefined for the configured default.
 * @param pinned - the route to pin, when the policy resolved one.
 * @returns the resolved preset identity and its setup callback.
 */
async function composeAgent(ctx: Context, presetId: string | undefined, pinned: ModelRoute | undefined): Promise<AgentComposition> {
  const pin = (agent: AgentLike): void => {
    if (pinned !== undefined) agent.model.select(pinned)
  }
  const presets = ctx.get('agentPresets') as PresetRegistryLike | undefined
  if (presets === undefined) {
    return {
      setup: async (agentCtx, agent) => {
        installModelSelection(agentCtx)
        pin(agent)
      },
    }
  }
  const resolvedId = (await presets.resolve(presetId)).id
  return {
    agentPreset: resolvedId,
    setup: async (agentCtx, agent) => {
      installModelSelection(agentCtx)
      await presets.mount(agentCtx, resolvedId)
      pin(agent)
    },
  }
}

/**
 * The Agent's route options. Unpinned: the default model selection as live
 * getters, so a Session that records no selection follows default changes (the
 * host's own `agentOptions` contract). Pinned: the validated route as plain
 * values — the Session owns its model and no longer follows the default.
 * @param defaults - the default-model service, when this deployment mounts one.
 * @param pinned - the route to pin, when the policy resolved one.
 * @returns the option object, or undefined to let the Agent keep its own.
 */
function agentOptionsOf(defaults: AgentDefaultModelLike | undefined, pinned: ModelRoute | undefined): unknown {
  if (pinned !== undefined) {
    return {
      provider: pinned.provider,
      model: pinned.model,
      ...pinned.reasoningEffort === undefined ? {} : { reasoningEffort: pinned.reasoningEffort },
    }
  }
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
  droppedReason?: string,
): Promise<SessionCreateValue> {
  const created = await sessions.create({
    ...sessionId === undefined ? {} : { sessionId },
    ...request.workspaceId === undefined ? {} : { workspaceId: request.workspaceId },
    ...request.cwd === undefined ? {} : { cwd: request.cwd },
    ...request.agentPreset === undefined ? {} : { agentPreset: request.agentPreset },
  })
  // Display-layer only: the session exists and is usable whether or not the
  // requirement link lands (the policy this surface has always used).
  if (request.parent !== undefined) {
    try {
      const root = lineage.record(created.sessionId, request.parent)
      await clusterRequirement(ctx, workspaces, lineage, created.sessionId, root)
    } catch {
      // Cosmetic: losing the link costs the hover tag and the cluster, nothing else.
    }
  }
  return {
    sessionId: created.sessionId,
    ...created.agentPreset === undefined ? {} : { agentPreset: created.agentPreset },
    // session-group-root: a REQUESTED parent the host create cannot carry is
    // echoed as dropped, so the engine reports "未分组" instead of claiming a
    // group it did not get (R6/R8). No parent requested → no field at all.
    ...request.parent === undefined || droppedReason === undefined ? {} : { parentSessionDropped: droppedReason },
  }
}

/**
 * The failure a pinned create answers instead of degrading: the host fallback
 * cannot carry a model, so "created but on the deployment default" — exactly
 * what R5 forbids — is the one outcome this path must never produce.
 */
function pinFailed(reason: string, request: LineageCreateRequest, cause?: unknown): PresetModelsError {
  const pinned = request.pinned
  return new PresetModelsError(
    'preset-model-pin-failed',
    `A model was pinned for preset "${request.agentPreset ?? '(default)'}" `
      + `(provider "${pinned?.provider}" model "${pinned?.model}") but the session could not be created through the plugin path `
      + `(${reason}${cause === undefined ? '' : `: ${cause instanceof Error ? cause.message : String(cause)}`}). `
      + 'The host fallback would have dropped the pinned model, so NO session was created. '
      + 'Fix the cause above and re-run the handoff, or set the preset\'s entry to "default" in preset-models.json.',
    {
      preset: request.agentPreset,
      provider: pinned?.provider,
      model: pinned?.model,
      reason,
    },
  )
}

/**
 * Create one Session THROUGH the plugin's own composition path: the host's
 * creation sequence reproduced (workspace resolution, preset composition,
 * canonical cwd, `ctx.agents.create`, workspace attach) with the additions the
 * host's create request cannot carry — `meta.parentSession` for a requirement
 * identity (the sidebar nests by exactly that field: `nestByParent` reads
 * `parentId ?? parentSessionId`) and the pinned model for a policy-marked
 * request.
 *
 * Two entry shapes share this one path:
 *   - a requirement parent (lineage): recorded verbatim in the header and the
 *     lineage store; a failure before the Session exists DEGRADES to the host
 *     create under the same identity (the row lands ungrouped, never lost);
 *   - no parent but a pinned model: the host create has no model parameter, so
 *     the plugin path is the only way to pin — and with a model at stake NO
 *     degradation is allowed (it would silently run the default, R5), so every
 *     degraded branch throws {@link pinFailed} instead.
 *
 * The copy is deliberately narrow: the fallback on `agents.create` failure and
 * the equivalence nail in the smoke suite are what keep it from drifting away
 * from `sessionController.create`.
 *
 * @param ctx - host context carrying agents, workspaces, presets, model, fs.
 * @param sessions - the host session controller (fallback path).
 * @param workspaces - the host workspace controller (fallback/cluster path).
 * @param lineage - the requirement-link store.
 * @param request - the engine's creation request: placement, optional parent, optional pinned route.
 * @returns the response value, always shaped like the host's own.
 */
async function createLineageSession(
  ctx: Context,
  sessions: SessionControllerLike,
  workspaces: WorkspaceControllerLike,
  lineage: LineageStore,
  request: LineageCreateRequest,
): Promise<SessionCreateValue> {
  const pinned = request.pinned
  const degrade = (reason: string, mintedSessionId?: string, cause?: unknown): Promise<SessionCreateValue> => {
    if (pinned !== undefined) throw pinFailed(reason, request, cause)
    // One line, never silent: "the handoff ran but the row is not grouped" has
    // to be diagnosable from the host log (design D5).
    ctx.logger.warn(`rdd-goal-tree: lineage session.create degraded (${reason}) — the handoff proceeds without the sidebar group`)
    return createHostSession(ctx, sessions, workspaces, lineage, request, mintedSessionId, `degraded: ${reason}`)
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

  // Requirement grouping evidence (session-group-root, the third R6 cause): the
  // host's `nestByParent` only nests a row under a parent that is a member of
  // the SAME workspace. Predict that with ONE workspace view before anything is
  // created (the same view the cluster hint below reuses), so a parent the host
  // will drop is echoed as `parentSessionDropped` instead of silently reading as
  // grouped. A view the host cannot answer leaves the prediction optimistic —
  // exactly the pre-change behaviour, so nothing regresses.
  let parentDropped: string | undefined
  let workspaceView: { readonly workspace: { readonly workspaceId: string; readonly sessionIds?: readonly string[] } } | undefined
  if (request.parent !== undefined) {
    try {
      workspaceView = await workspaces.create({ path: cwd })
      const members = workspaceView.workspace.sessionIds
      if (members !== undefined && !members.includes(request.parent)) parentDropped = 'parent-not-in-workspace'
    } catch {
      // No member set to read: keep the optimistic answer.
    }
  }

  // Preset errors stay errors (the host create fails on them too), so compose
  // before touching the store or the filesystem.
  const composition = await composeAgent(ctx, request.agentPreset, pinned)
  const sessionId = `session-${randomUUID()}`
  // Mint first: the parent is baked into the header at creation time, so the
  // recorded root has to be known before anything is written.
  let root: string | undefined
  if (request.parent !== undefined) {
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
  }
  try {
    await mkdir(cwd, { recursive: true })
  } catch (error) {
    if (pinned !== undefined) throw pinFailed(`failed to ensure project directory "${cwd}"`, request, error)
    throw new Error(`failed to ensure project directory "${cwd}": ${String(error)}`, { cause: error })
  }
  const canonical = await canonicalCwd(ctx, cwd)
  try {
    await agents.create({
      sessionId,
      agentOptions: agentOptionsOf(ctx.get('agentDefaultModel') as AgentDefaultModelLike | undefined, pinned),
      meta: {
        cwd: canonical,
        ...composition.agentPreset === undefined ? {} : { agentPreset: composition.agentPreset },
        // The ONE difference from the host path: the requirement identity.
        ...root === undefined ? {} : { parentSession: root },
      },
      setup: composition.setup,
    })
  } catch (error) {
    // Degrade ONLY around the create call — nothing was created, so the host
    // path under the SAME identity is a clean retry. The attach below is not in
    // this envelope: there the Session already exists and a retry would create
    // a second one (the host's own semantics).
    return degrade(`agents.create failed: ${error instanceof Error ? error.message : String(error)}`, sessionId, error)
  }
  if (workspace !== undefined) {
    // Same action, same semantics, no fallback: the host reports
    // `session/workspace-attach-failed` here too.
    await workspace.attachSession(sessionId)
  }
  if (root !== undefined) {
    try {
      await clusterRequirement(ctx, workspaces, lineage, sessionId, root, workspaceView)
    } catch {
      // Cosmetic, exactly as on the host path.
    }
  }
  return {
    sessionId,
    ...composition.agentPreset === undefined ? {} : { agentPreset: composition.agentPreset },
    // The echo the engine decides its narration from: an accepted parent, or
    // the reason the host will not nest it (never both).
    ...parentDropped === undefined ? {} : { parentSessionDropped: parentDropped },
    ...root === undefined || parentDropped !== undefined ? {} : { parentSessionId: root },
  }
}

/** Deployment overrides for the RPC surface. */
export interface RddApiOptions {
  /** Absolute user-level preset-models file path (default `~/.rdd/preset-models.json`). */
  readonly presetModelsFile?: string
}

/**
 * The repository root a policy-marked create reads its project-level
 * `preset-models.json` from: the workspace's directory when the request names
 * one, else the requested cwd — the same two placements the create itself
 * resolves. Undefined when the request names neither (the host would supply
 * its own default directory; this surface has none to read).
 */
function projectRootOf(ctx: Context, workspaceId: string | undefined, cwd: string | undefined): string | undefined {
  if (workspaceId !== undefined) {
    const registry = ctx.get('workspaceRegistry') as WorkspaceRegistryLike | undefined
    const path = registry?.get(workspaceId)?.path
    if (path !== undefined && path !== '') return path
  }
  return cwd !== undefined && cwd !== '' ? cwd : undefined
}

/** The policy half of a `session.create` request, resolved or failed — never half-applied. */
interface ModelPolicyOutcome {
  readonly presetId: string | undefined
  readonly resolution: ModelResolution
  readonly pinned: ModelRoute | undefined
  readonly warnings: readonly string[]
}

/**
 * Resolve `modelPolicy: "preset-config"` for one create: read both
 * configuration files fresh, overlay them, and validate the preset's route
 * against the live catalog (primary, then explicit fallback). Everything that
 * can fail fails HERE, before any Session exists; the caller then either pins
 * the resolved route or — unconfigured / explicit default — changes nothing.
 */
async function resolveModelPolicy(
  ctx: Context,
  presetId: string | undefined,
  workspaceId: string | undefined,
  cwd: string | undefined,
  options: RddApiOptions,
): Promise<ModelPolicyOutcome> {
  const projectRoot = projectRootOf(ctx, workspaceId, cwd)
  const config = loadPresetModels({
    userFile: options.presetModelsFile ?? userPresetModelsFile(),
    ...projectRoot === undefined ? {} : { projectFile: projectPresetModelsFile(projectRoot) },
  })
  const resolution = await resolvePresetModel(config, presetId, ctx.get('llm') as LlmLike | undefined)
  return {
    presetId,
    resolution,
    pinned: resolution.kind === 'pinned' ? resolution.selection : undefined,
    warnings: config.warnings,
  }
}

/** Project a resolution onto the wire echo the engine prints from. */
function modelResolutionOf(outcome: ModelPolicyOutcome): ModelResolutionValue {
  const { resolution, presetId } = outcome
  const base: ModelResolutionValue = {
    policy: PRESET_CONFIG_POLICY,
    preset: presetId ?? '',
    outcome: resolution.kind,
  }
  if (resolution.kind === 'unconfigured') return base
  const sourced = { ...base, source: resolution.source.layer, sourcePath: resolution.source.path }
  if (resolution.kind === 'default') return sourced
  const primary = resolution.primary
  return {
    ...sourced,
    provider: resolution.selection.provider,
    model: resolution.selection.model,
    ...resolution.selection.reasoningEffort === undefined ? {} : { reasoningEffort: resolution.selection.reasoningEffort },
    via: resolution.via,
    ...primary === undefined ? {} : { primaryProvider: primary.provider, primaryModel: primary.model },
  }
}

/**
 * Serve `POST /rdd-api/<method>` with the client-request envelope.
 * @param req - incoming HTTP request.
 * @param res - response writer.
 * @param ctx - host context carrying the controllers.
 * @param store - badge store for `session.setBadges`.
 * @param pathname - decoded request path.
 * @param options - deployment overrides: `presetModelsFile` replaces the
 *   user-level `~/.rdd/preset-models.json` (the smoke suite points it at a
 *   fixture so the operator's real file never leaks into a test).
 * @returns after the response is written.
 */
export async function serveRddApi(
  req: IncomingMessage,
  res: ServerResponse,
  ctx: Context,
  store: BadgeStore,
  lineage: LineageStore,
  pathname: string,
  options: RddApiOptions = {},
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
        // Preset default models: ONLY the engine's marker turns the policy on
        // (the GUI's manual New Session never reaches /rdd-api, and an
        // unmarked request keeps the pre-feature path byte for byte). The
        // resolution completes — or fails — before anything is created.
        const modelPolicy = optionalString(payload, 'modelPolicy')
        if (modelPolicy !== undefined && modelPolicy !== PRESET_CONFIG_POLICY) {
          throw new Error(`session.create does not know modelPolicy ${JSON.stringify(modelPolicy)}`)
        }
        const policy = modelPolicy === undefined
          ? undefined
          : await resolveModelPolicy(ctx, agentPreset, workspaceId, cwd, options)
        const trimmedParent = parent?.trim()
        const pinned = policy?.pinned
        const request: LineageCreateRequest = {
          ...workspaceId === undefined ? {} : { workspaceId },
          ...cwd === undefined ? {} : { cwd },
          ...agentPreset === undefined ? {} : { agentPreset },
          ...trimmedParent === undefined || trimmedParent === '' ? {} : { parent: trimmedParent },
          ...pinned === undefined ? {} : { pinned },
        }
        // Requirement grouping: a parent-bearing request is created WITH that
        // identity in the Session header, so the host's own sidebar nests and
        // collapses the row (the 0.2.x create request cannot carry it, but
        // `header.parentSession` is still stored and still read). A pinned
        // model takes the same plugin path even without a parent: the host
        // create has no model parameter, so this is the only way to pin.
        let value: SessionCreateValue
        if (request.parent !== undefined || pinned !== undefined) {
          value = await createLineageSession(ctx, sessions, workspaces, lineage, request)
        } else {
          // No requirement parent, no pinned model (top-level dispatch,
          // -NoLineage, unanchored, unconfigured): the host create is
          // byte-identical to the pre-change path.
          const created = await sessions.create({
            ...workspaceId === undefined ? {} : { workspaceId },
            ...cwd === undefined ? {} : { cwd },
            ...agentPreset === undefined ? {} : { agentPreset },
          })
          value = {
            sessionId: created.sessionId,
            ...created.agentPreset === undefined ? {} : { agentPreset: created.agentPreset },
          }
        }
        if (policy !== undefined) {
          value = {
            ...value,
            modelResolution: modelResolutionOf(policy),
            ...policy.warnings.length === 0 ? {} : { warnings: policy.warnings },
          }
        }
        ok(res, value)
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
      case 'session.archive': {
        // Residue cleanup (./sweeper.ts): archive one Session the way the
        // GUI's Archive action does, so a probe or an abandoned dispatch never
        // stays behind as an adoptable blank workspace member. `stopActivity`
        // is the same opt-in the GUI's "stop and archive" dialog makes.
        const sessionId = requiredString(payload, 'sessionId')
        const value = await workspaces.archiveSession({
          sessionId,
          ...payload.stopActivity === true ? { stopActivity: true } : {},
        })
        ok(res, { sessionId, archived: true, archivedSessionIds: value.archivedSessionIds })
        return
      }
      default:
        send(res, 404, { error: `rdd-api does not publish ${JSON.stringify(method)}` })
        return
    }
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    if (error instanceof PresetModelsError) {
      // Configuration / availability / pin failures answer under their own
      // code with the structured details; nothing was created at this point.
      fail(res, error.code, message, { ...error.details })
      return
    }
    // A host RemoteError keeps its stable code and details (the gateway would
    // answer the same): `workspace/session-active`, `session/not-found`, …
    // instead of collapsing into `internal`, so a caller can tell a refusal
    // ("still running") from a fault.
    const remote = remoteErrorShape(error)
    if (remote !== undefined) {
      fail(res, remote.code, message, remote.details)
      return
    }
    if (method === 'session.setBadges') {
      fail(res, 'badges-invalid', message, { sessionId: payload.sessionId })
      return
    }
    fail(res, 'internal', message)
  }
}

/**
 * The `{code, details}` pair of a host RemoteError, recognized structurally
 * (this plugin declares no runtime edge on the protocol package): a string
 * `code` next to an object `details`. Plain errors carry neither.
 */
function remoteErrorShape(error: unknown): { readonly code: string; readonly details: unknown } | undefined {
  if (typeof error !== 'object' || error === null) return undefined
  const code = (error as { code?: unknown }).code
  const details = (error as { details?: unknown }).details
  if (typeof code !== 'string' || code === '') return undefined
  if (typeof details !== 'object' || details === null) return undefined
  return { code, details }
}