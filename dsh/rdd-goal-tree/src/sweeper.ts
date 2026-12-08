/**
 * rdd-goal-tree, residue half: archive never-touched blank lineage Sessions.
 *
 * Every Session this plugin creates with a requirement parent (the engine's
 * handoff through `session.create`, see ./rdd-api.ts) is recorded in the
 * lineage store and attached to its workspace. The handoff normally prompts
 * it within the same breath, but a probe, an aborted dispatch or an ignored
 * `prompt-failed` leaves a BLANK lineage Session behind — and the host's
 * New Session adopts "the first blank member of the workspace" as its draft
 * (ui-workspace `createInWorkspace`; the host's own `reusable` rule checks
 * archive and membership only). The user's next unrelated conversation then
 * lands inside that row: nested under the requirement root (`nestByParent`
 * reads `header.parentSession`) and titled by whatever the probe pinned. The
 * 2026-11-27 incident was exactly that — a "[DEV probe - safe to delete]"
 * Session created in the real workspace was adopted 2.5 hours later.
 *
 * The host owns the reuse rule; this plugin can only keep the workspace free
 * of adoptable residue. The sweeper archives lineage Sessions that were NEVER
 * TOUCHED:
 *
 *  - no `turn/start` — the pointer prompt never ran;
 *  - no resume marker — `session/end-seed` (stamped the first time a stored
 *    Session is reopened, New Session adoption included) and
 *    `agent-preset/selected` (stamped when adoption or a preset switch
 *    re-composes the Agent). A blank the user deliberately entered through New
 *    Session therefore carries a marker and is never archived under them.
 *
 * A Session is eligible only once its lineage record is `staleMinutes` old, so
 * an in-flight dispatch (create → badges → rename → prompt) is never raced.
 * Every verdict is final for this Host lifetime (the settled set): each
 * Session's log is read at most once. Archive goes through the host's own
 * `workspaceController.archiveSession`, so the result is the GUI's Archive
 * action — the row leaves the reuse candidate set and the sidebar, and stays
 * recoverable through Unarchive.
 *
 * @module @coderrdd/dsh-rdd-goal-tree/sweeper
 */

import type { Context } from '@deepseek-ai/cordis'
import type { LineageStore } from './lineage.js'

/** The subset of a Session observation the verdict reads: its event types. */
interface ObservationLike extends Disposable {
  readonly events: readonly { readonly type: string }[]
}

/** The session-query subset: one exact cold-or-live read without projection work. */
interface SessionQueryLike {
  observeSession(sessionId: string, options?: { readonly projectionMode?: 'none' }): Promise<ObservationLike>
}

/** The workspace registry subset: the registry-global archive set. */
interface WorkspaceRegistryLike {
  readonly archivedSessionIds: readonly string[]
}

/** The workspace controller subset: the host's own Archive action. */
interface ArchiveControllerLike {
  archiveSession(request: { readonly sessionId: string; readonly stopActivity?: boolean }): Promise<unknown>
}

/** Event types the host stamps the first time a stored Session is reopened or re-composed. */
const RESUME_MARKERS: ReadonlySet<string> = new Set(['session/end-seed', 'agent-preset/selected'])

/** The query's "no such Session" code; a residue entry may outlive its log. */
const NOT_FOUND_CODES: ReadonlySet<string> = new Set(['SESSION_QUERY_SESSION_NOT_FOUND', 'session/not-found'])

/** Default cadence of one sweep; the first run waits one cadence after mount. */
export const SWEEP_INTERVAL_MS = 60_000

/** Default age a lineage record must reach before its blank Session is residue. */
export const DEFAULT_STALE_MINUTES = 30

/** One sweep's outcome. */
export interface SweepReport {
  /** Sessions archived by this sweep, in store order. */
  readonly archived: readonly string[]
}

/**
 * Archive never-touched blank lineage Sessions on a fixed cadence.
 */
export class StaleLineageSweeper {
  /** Sessions judged once this Host lifetime (prompted, touched, archived, missing, refused). */
  private readonly settled = new Set<string>()
  private timer: NodeJS.Timeout | undefined

  /**
   * @param ctx - host context carrying sessionQuery, workspaceRegistry and workspaceController.
   * @param lineage - the requirement-link store (the candidate set).
   * @param staleMinutes - age a record must reach; <= 0 disables the sweeper.
   */
  constructor(
    private readonly ctx: Context,
    private readonly lineage: LineageStore,
    private readonly staleMinutes: number = DEFAULT_STALE_MINUTES,
  ) {}

  /** Whether a positive threshold armed the sweeper. */
  get enabled(): boolean {
    return this.staleMinutes > 0
  }

  /** Start the cadence; the timer never keeps the process alive. */
  start(): void {
    if (!this.enabled || this.timer !== undefined) return
    this.timer = setInterval(() => { void this.sweepOnce() }, SWEEP_INTERVAL_MS)
    this.timer.unref()
  }

  /** Stop the cadence; a sweep in flight finishes on its own. */
  stop(): void {
    if (this.timer === undefined) return
    clearInterval(this.timer)
    this.timer = undefined
  }

  /**
   * Judge every unsettled lineage record older than the threshold.
   * @param now - the clock the age is measured against (tests pin it).
   * @returns the Sessions this sweep archived.
   */
  async sweepOnce(now: number = Date.now()): Promise<SweepReport> {
    if (!this.enabled) return { archived: [] }
    const query = this.ctx.get('sessionQuery') as SessionQueryLike | undefined
    const registry = this.ctx.get('workspaceRegistry') as WorkspaceRegistryLike | undefined
    const controller = this.ctx.get('workspaceController') as ArchiveControllerLike | undefined
    if (query === undefined || registry === undefined || controller === undefined) {
      this.ctx.logger.warn('rdd-goal-tree: stale lineage sweeper disabled — this deployment mounts no sessionQuery / workspaceRegistry / workspaceController')
      return { archived: [] }
    }
    const archived = new Set(registry.archivedSessionIds)
    const thresholdMs = this.staleMinutes * 60_000
    const swept: string[] = []
    for (const [sessionId, entry] of Object.entries(this.lineage.list())) {
      if (this.settled.has(sessionId)) continue
      if (archived.has(sessionId)) {
        this.settled.add(sessionId)
        continue
      }
      if (now - entry.at < thresholdMs) continue
      const events = await this.readEvents(sessionId, query)
      if (events === undefined) continue
      if (events.some(event => event.type === 'turn/start' || RESUME_MARKERS.has(event.type))) {
        // Prompted, or entered through the host since creation: not residue.
        this.settled.add(sessionId)
        continue
      }
      const outcome = await this.archive(controller, sessionId)
      if (outcome === 'retry') continue
      this.settled.add(sessionId)
      if (outcome === 'archived') {
        swept.push(sessionId)
        this.ctx.logger.info(`rdd-goal-tree: archived stale blank lineage session ${sessionId} (recorded ${Math.round((now - entry.at) / 60_000)} min ago, never prompted or opened)`)
      }
    }
    return { archived: swept }
  }

  /**
   * Read one Session's event types once.
   * @returns the event types' carriers, or undefined when the read failed
   *   (a missing Session settles the entry; any other failure retries next sweep).
   */
  private async readEvents(sessionId: string, query: SessionQueryLike): Promise<readonly { readonly type: string }[] | undefined> {
    let observation: ObservationLike
    try {
      observation = await query.observeSession(sessionId, { projectionMode: 'none' })
    } catch (error) {
      const code = errorCodeOf(error)
      if (code !== undefined && NOT_FOUND_CODES.has(code)) {
        // The log is gone (trashed, cleaned); the lineage entry is display data only.
        this.settled.add(sessionId)
        return undefined
      }
      this.ctx.logger.warn(`rdd-goal-tree: stale lineage sweep could not read ${sessionId}: ${error instanceof Error ? error.message : String(error)}`)
      return undefined
    }
    try {
      return observation.events
    } finally {
      observation[Symbol.dispose]()
    }
  }

  /**
   * Archive one Session through the host's own action.
   * @returns `archived`; `refused` when the host answered with a stable code
   *   (running work, unknown id — final, the row is never retried); `retry`
   *   for a bare failure, which stays open for the next sweep.
   */
  private async archive(controller: ArchiveControllerLike, sessionId: string): Promise<'archived' | 'refused' | 'retry'> {
    try {
      await controller.archiveSession({ sessionId })
      return 'archived'
    } catch (error) {
      const code = errorCodeOf(error)
      this.ctx.logger.warn(`rdd-goal-tree: stale lineage sweep could not archive ${sessionId}: ${code === undefined ? '' : `${code} `}${error instanceof Error ? error.message : String(error)}`)
      return code === undefined ? 'retry' : 'refused'
    }
  }
}

/** The string `code` of a structured failure, or undefined for a plain error. */
function errorCodeOf(error: unknown): string | undefined {
  if (typeof error !== 'object' || error === null) return undefined
  const code = (error as { code?: unknown }).code
  return typeof code === 'string' && code !== '' ? code : undefined
}
