/**
 * Cache-first code exploration as one model-facing tool, plus a live
 * model-catalog tool (`rdd_models`, see ./models.ts) for dispatch-time model
 * selection. The exploration tool reads the
 * repository's `.rdd/exploration` cache (shared with the rdd-engine CLI and
 * other AI clients) — merged over the hot zone and the persistent index, hot
 * first with the serving zone (`origin`) annotated — then runs the precision
 * pipeline INSIDE the tool: pluggable multi-recall (lexical BM25 + vector
 * cosine) -> RRF fusion -> Top-K truncation. Results non-empty = HIT (the
 * relevance verdict is the interface's, deterministic and testable — read the
 * summaries by rank); empty = MISS and a worker subagent is dispatched through
 * the `ctx.subagents` service as a managed activation of the built-in
 * read-only worker preset (`rdd-explore-worker`: `read`, `read_image`, `glob`,
 * `grep` plus the worker persona — dsh 0.2.x composes a child's persona and
 * tools from an Agent Preset, not from per-start fields) — so a preset that
 * mounts this tool instead of `tool-subagent` makes the cache the only
 * exploration path the model can take. The worker inherits host-mounted
 * tools, so a `tools/pre-execute` guard denies its own call to this tool:
 * a dispatched worker never dispatches (`workerSelfCallReason`).
 *
 * Preset default model (preset-default-model): before every dispatch the
 * `rdd-explore-worker` entry of the two `preset-models.json` files
 * (`~/.rdd/` and `<repoRoot>/.rdd/`, project over user — see
 * ./_vendor/preset-models.ts) is read fresh and validated against the host's
 * live model catalog (primary, then explicit fallback); a resolved route rides
 * `startActivation({ agentOptions })` so the worker's FIRST request already
 * runs on it. A configured-but-unavailable route fails the tool call with an
 * actionable error and dispatches nothing; an unconfigured worker inherits its
 * parent's route exactly as before.
 *
 * While the session runs, a periodic timer (Config `maintenanceIntervalMinutes`,
 * default 60, `0` disables) maintains the cache without any tool call: one
 * dual-zone freshness pass plus a hot-zone sweep per tick, so the persistent
 * index keeps accumulating even when no RDD activity touches the cache.
 *
 * Named exports only (`name`/`inject`/`Config`/`apply`): a default export
 * would make the Loader drop this function plugin's inject metadata.
 * @module @coderrdd/dsh-rdd-explore
 */

import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { isAbsolute, dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import type { Context } from '@deepseek-ai/cordis'
import z from '@deepseek-ai/schemastery'
import { defineTool } from '@deepseek-ai/dsh-tools'
import type { ObjectJsonSchema } from '@deepseek-ai/dsh-tools'
import { ReasoningEffortId, type ContentBlock } from '@deepseek-ai/dsh-llm'
import type { SubagentActivation, SubagentResult } from '@deepseek-ai/dsh-subagent'
import type { PresetDefinition } from '@deepseek-ai/dsh-agent-preset-registry'
// Type-only: the registry's Context merge (ctx.agentPresets).
import type {} from '@deepseek-ai/dsh-agent-preset-registry'
import { setSandboxMode } from '@deepseek-ai/dsh-sandbox-policy'
import type { SandboxMode } from '@deepseek-ai/dsh-sandbox'
import type { Session } from '@deepseek-ai/dsh-session'
import {
  maintainCache,
  mergedFresh,
  readSearchConfig,
  registerEntry,
  runRecallPipeline,
  slugifyKey,
  writeArtifacts,
  type RegisterResult,
} from './cache.js'
import { lexicalRecaller } from './recallers/lexical.js'
import { vectorRecaller } from './recallers/vector.js'
import { buildDispatchPrompt } from './dispatch.js'
import { appendQueryLog } from './query-log.js'
import { registerModelsTool } from './models.js'
import {
  loadPresetModels,
  projectPresetModelsFile,
  resolvePresetModel,
  userPresetModelsFile,
  type CallConfigResolver,
  type PresetModelsConfig,
} from './_vendor/preset-models.js'

/** Required services: the tool registry, the subagent runtime, the LLM catalog, and the Agent Preset registry (the worker preset). */
export const name = 'rdd-explore'
export const inject = ['tools', 'subagents', 'llm', 'agentPresets']

/** Id of the worker Agent Preset this plugin registers (Config `agentPreset` default). */
export const WORKER_PRESET_ID = 'rdd-explore-worker'

/**
 * Default persona prefix of the built-in worker preset. The dispatch prompt
 * (./dispatch.ts) carries the task-specific protocol; this prefix fixes the
 * worker's standing role between dispatches.
 */
export const WORKER_PERSONA_PREFIX
  = 'You are the rdd-engine code-exploration worker (rdd-explore): a pure researcher with read-only tools '
    + '(read, read_image, glob, grep). You never write, edit, or register anything yourself — the harness persists '
    + 'and registers your structured result. Answer with the structured result the task asks for.'

/**
 * The built-in worker preset: `tool-fs` with its mutating rows off (`read` +
 * `read_image` only) plus `glob`/`grep`, mirroring row-for-row the read-only
 * `toolFilter.allow` least-privilege baseline the dsh 0.1.x start request
 * carried. The tool executors are root-composed (`tool-executor-native`), so
 * the preset lists no executor.
 * @param personaPrefix - `@deepseek-ai/dsh-persona` prefix of the worker.
 * @returns the preset definition handed to `ctx.agentPresets.register`.
 */
export function workerPresetDefinition(personaPrefix: string): PresetDefinition {
  return {
    id: WORKER_PRESET_ID,
    name: 'RDD Explore Worker',
    description: 'Read-only code-exploration worker dispatched by the rdd_explore tool (read, read_image, glob, grep).',
    order: 1000,
    plugins: [
      { id: 'persona', name: '@deepseek-ai/dsh-persona', config: { prefix: personaPrefix } },
      { id: 'tool-fs', name: '@deepseek-ai/dsh-tool-fs', config: { write: false, edit: false, applyPatch: false } },
      { id: 'tool-fs-search', name: '@deepseek-ai/dsh-tool-fs-search', config: { sampleOverCapGlobResults: false } },
    ],
  }
}

/**
 * The session's explicit sandbox-mode override: the LAST `sandbox/mode` event
 * on its own log — the fold `@deepseek-ai/dsh-sandbox-policy` projects — or
 * undefined when the session never appended one (the read half the 0.1.x
 * `effectiveSandboxMode` provided).
 * @param session - the session whose override is read.
 * @returns the override, or undefined when none is recorded.
 */
export function sessionSandboxOverride(session: Session): SandboxMode | undefined {
  const events = session.ownEvents()
  for (let index = events.length - 1; index >= 0; index -= 1) {
    const event = events[index]
    if (event !== undefined && event.type === 'sandbox/mode') return event.data.mode
  }
  return undefined
}

/** This package's root on disk (lib/../) — anchors the vendored guide candidate. */
const PACKAGE_ROOT = dirname(dirname(fileURLToPath(import.meta.url)))

/**
 * The vendored failure playbook — a second-level reference, deliberately NOT
 * part of the tool description: failure handling is an expansive topic most
 * calls never need. Error messages carry a one-line next step plus a pointer
 * to this file, so the full detail enters context only at failure time.
 */
const PLAYBOOK_PATH = join(PACKAGE_ROOT, 'assets', 'troubleshooting.md')

/** Pointer appended to every actionable error this tool throws. */
function playbookHint(): string {
  return `Recovery playbook (read the matching section before retrying): ${PLAYBOOK_PATH}`
}

/** Plugin configuration. */
export interface Config {
  /** The `ctx.subagents` provider name to dispatch workers on. Default `spawn`. */
  provider?: string
  /** Model-facing tool name. Default `rdd_explore`. */
  toolName?: string
  /**
   * Absolute rdd-engine skill directory (contains `references/exploration-guide.md`).
   * Default: discovered through the candidate chain — config override, the
   * project layouts (`.rdd/skills/rdd-engine`, `.agents/skills/rdd-engine`,
   * `rdd-engine`), this package's vendored `assets/rdd-engine`, then the
   * user-level `~/.rdd/engine/current` install.
   */
  engineRoot?: string
  /**
   * Absolute repository root that owns `.rdd/`. Default: the nearest `.git`
   * ancestor of the process working directory (dsh's project-root rule).
   */
  repoRoot?: string
  /**
   * Who registers finished artifacts: `'worker'` keeps the CLI self-registration
   * in the child's prompt (pwsh required on every platform); `'plugin'` has the
   * child write a sidecar meta file which this plugin registers after the run
   * (cross-platform, and the recommended mode for dsh).
   */
  registerMode?: 'worker' | 'plugin'
  /**
   * Agent Preset id the exploration worker runs as (dsh 0.2.x: a spawned
   * child's persona and tools come from a preset, not per-start fields). The
   * plugin registers the built-in read-only `rdd-explore-worker` preset at
   * load unless the deployment already declares that id; point this at your
   * own preset to change the worker's composition — `registerMode: 'worker'`
   * REQUIRES a preset carrying `write` plus a shell, since the worker then
   * writes artifacts and registers through the engine CLI itself.
   */
  agentPreset?: string
  /** `@deepseek-ai/dsh-persona` prefix of the built-in worker preset; ignored when `agentPreset` names a foreign preset. */
  workerPersona?: string
  /**
   * Skill names the `skill` tool refuses to load in this composition. The
   * catalog still lists them (skill-filesystem has no per-skill filter), so
   * this pre-execute denial is the enforcement point; a denied call returns
   * an error explaining where the content lives instead.
   */
  forbiddenSkills?: string[]
  /**
   * Session-workspace-relative prefixes the `write`/`edit` tools may target;
   * a call outside every prefix is denied with a teaching error. Omit for no
   * guard (the sandbox's own mode still applies).
   */
  writePrefixes?: string[]
  /**
   * Seed this session as OS-level read-only at its first tool call: one
   * `sandbox/mode` session event, appended only when the session has no
   * explicit override yet. A later UI switch appends after it and an approved
   * escalation still outranks the fold, so the seed is a default rather than a
   * lock. The exploration worker is unaffected: it has no write tools.
   */
  sessionReadOnly?: boolean
  /**
   * Periodic cache maintenance interval in minutes while the session runs:
   * each tick runs one dual-zone freshness pass plus a hot-zone sweep
   * (promote retention-expired / capacity-overflowing hot entries into
   * index.json, evict stale entries) with no tool call required. Default 60;
   * `0` disables the timer — call-driven maintenance on register/persist/read
   * remains either way.
   */
  maintenanceIntervalMinutes?: number
  /**
   * Model-facing name of the live model-catalog tool registered beside the
   * exploration tool (default `rdd_models`; empty string disables it). The
   * tool reads the host's registered provider routes and their advertised
   * models, so dispatch-time model selection works off what the deployment
   * actually serves instead of a statically configured list.
   */
  modelsToolName?: string
  /**
   * Absolute user-level preset-models file override (preset-default-model).
   * Default `~/.rdd/preset-models.json`; the project-level file is always
   * `<repoRoot>/.rdd/preset-models.json`. The `rdd-explore-worker` entry
   * decides the worker's model for every dispatch; read fresh per dispatch.
   */
  presetModelsFile?: string
}

export const Config: z<Config> = z.object({
  provider: z.string().default('spawn'),
  toolName: z.string().default('rdd_explore'),
  engineRoot: z.string(),
  repoRoot: z.string(),
  registerMode: z.union(['worker', 'plugin'] as const).default('plugin'),
  agentPreset: z.string().default(WORKER_PRESET_ID),
  workerPersona: z.string(),
  forbiddenSkills: z.array(z.string()).default(undefined as unknown as string[]),
  writePrefixes: z.array(z.string()).default(undefined as unknown as string[]),
  sessionReadOnly: z.boolean().default(undefined as unknown as boolean),
  maintenanceIntervalMinutes: z.number().step(1).min(0).default(60),
  modelsToolName: z.string().default('rdd_models'),
  presetModelsFile: z.string(),
})

/**
 * Whether one model-provided file path stays inside the session workspace and
 * under one allowed prefix. Relative paths resolve against the session cwd;
 * the comparison uses platform `relative`, so Windows matches
 * case-insensitively.
 * @param cwd - the session workspace directory.
 * @param filePath - the model-provided target path.
 * @param prefixes - normalized workspace-relative prefixes (no trailing slash).
 * @returns whether the write target is allowed.
 */
export function isAllowedWrite(cwd: string, filePath: string, prefixes: readonly string[]): boolean {
  const root = resolve(cwd)
  const rel = relative(root, resolve(root, filePath))
  if (rel === '' || rel === '..' || rel.startsWith('..\\') || rel.startsWith('../') || isAbsolute(rel)) return false
  const normalized = rel.replaceAll('\\', '/')
  return prefixes.some(prefix => normalized === prefix || normalized.startsWith(`${prefix}/`))
}

/** Normalize one configured write prefix to forward-slash form without a trailing slash. */
function normalizePrefix(prefix: string): string {
  return prefix.replace(/\\/g, '/').replace(/\/+$/, '')
}

/**
 * The pre-execute denial for the exploration worker calling its own cache
 * tool. A preset composes its own rows OVER the Host's, so the worker
 * inherits every host-mounted tool — including this one. The dispatch prompt
 * embeds the caller-side protocol ("the first step is always a search"), so
 * without a guard a worker that follows it queries the cache, misses again
 * (nothing is registered until the worker finishes), and dispatches another
 * worker that does the same: a chain of nested explorations, each waiting on
 * the next. Prompt wording cannot close that; the decision point can.
 * @param call - the tool about to run and the calling Agent's recorded preset
 *   (`null` when its Session recorded none).
 * @param guard - the cache tool's model-facing name and the worker preset id.
 * @returns the model-facing denial reason, or undefined when this is not the
 *   worker's self-call.
 */
export function workerSelfCallReason(
  call: { readonly tool: string; readonly callerPreset: string | null },
  guard: { readonly cacheTool: string; readonly workerPreset: string },
): string | undefined {
  if (call.tool !== guard.cacheTool || call.callerPreset !== guard.workerPreset) return undefined
  return `you are the "${guard.workerPreset}" exploration worker yourself: "${guard.cacheTool}" is the cache query that dispatched you, `
    + 'and a worker never dispatches another worker (the protocol\'s caller-side "search first" step does not apply to you). '
    + 'Explore the code directly with read / glob / grep and deliver the structured result the task asks for; do not retry this call.'
}

/** The route fields of `agentOptions` the subagent start accepts for one worker. */
export interface WorkerModelOptions {
  readonly provider: string
  readonly model: string
  readonly reasoningEffort?: ReasoningEffortId
}

/**
 * Load the two preset-models files for one worker dispatch (preset-default-model):
 * the user level (Config `presetModelsFile` override, else
 * `~/.rdd/preset-models.json`) and the project level under the repository that
 * owns `.rdd/`. Read fresh every time — no cache — so an edit applies to the
 * very next dispatch without restarting the host (R14).
 * @param repoRoot - repository root owning `.rdd/`.
 * @param userFile - user-level file override (tests), else the default location.
 * @returns the merged configuration.
 */
export function loadWorkerPresetModels(repoRoot: string, userFile?: string | undefined): PresetModelsConfig {
  return loadPresetModels({
    userFile: userFile ?? userPresetModelsFile(),
    projectFile: projectPresetModelsFile(repoRoot),
  })
}

/**
 * Resolve the worker preset's model for one dispatch against the live model
 * catalog (primary, then explicit fallback). The worker stays on its parent's
 * route — the pre-feature behavior — when no entry exists or the entry says
 * `"default"`; otherwise it runs on the configured route from its first request.
 * @param config - the merged configuration (see {@link loadWorkerPresetModels}).
 * @param resolver - the host's `ctx.llm` availability oracle.
 * @returns the `agentOptions` route to pin the worker on, or undefined to inherit.
 * @throws PresetModelsError when a configured route and its fallback are both
 *   rejected — the caller must NOT dispatch; the model receives the actionable text.
 */
export async function resolveWorkerModelOptions(
  config: PresetModelsConfig,
  resolver: CallConfigResolver | undefined,
): Promise<WorkerModelOptions | undefined> {
  const resolution = await resolvePresetModel(config, WORKER_PRESET_ID, resolver)
  if (resolution.kind !== 'pinned') return undefined
  const { provider, model, reasoningEffort } = resolution.selection
  return {
    provider,
    model,
    ...reasoningEffort === undefined ? {} : { reasoningEffort: ReasoningEffortId(reasoningEffort) },
  }
}

/** One ranked cache candidate projected for the model (schema-shaped). */
interface CandidateView {
  key: string
  tags: string[]
  brief: string
  summaryPath: string
  fullPath: string
  /** Which zone served this candidate: the hot zone (recent, un-promoted) or the persistent index. */
  origin: 'hot' | 'persistent'
  /** Fused RRF score, rounded to 6 decimals (frozen with the engine). */
  score: number
  /** Recall paths that qualified this candidate, in registration order. */
  recalledBy: string[]
}

/** The pipeline's per-call observability (schema-shaped). */
interface RankMetaView {
  recallers: Array<{ name: string; status: 'ok' | 'disabled' | 'failed'; qualified: number; warning?: string }>
  fused: number
  returned: number
}

/** The tool's canonical output. */
type ToolValue =
  | { outcome: 'candidates'; query: string; candidates: CandidateView[]; rankMeta: RankMetaView }
  | { outcome: 'dispatched'; query: string; report: string; registered: RegisterResult[] }

/** The worker's structured-output schema for plugin-mode runs (the enforced JSON Schema subset). */
const EXPLORATION_OUTPUT_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  required: ['key', 'tags', 'brief', 'summary', 'full', 'files'],
  properties: {
    key: { type: 'string' },
    tags: { type: 'array', items: { type: 'string' } },
    brief: { type: 'string' },
    summary: { type: 'string' },
    full: { type: 'string' },
    files: { type: 'array', items: { type: 'string' } },
  },
} satisfies ObjectJsonSchema

const TOOL_DESCRIPTION =
  'Query this repository\'s RDD exploration cache before searching code yourself. Relevance is decided '
  + 'INSIDE the tool: multi-recall (lexical BM25 + vector cosine) fused via RRF and truncated to Top-K, so '
  + 'non-empty results are already the relevant ones — read the summaries (key, brief, fused score, and the '
  + 'paths of a short summary plus the full record, ranked best-first with the serving zone) instead of '
  + 're-scanning tags yourself. Empty results mean the cache has nothing relevant: the tool dispatches a '
  + 'worker subagent that explores the code, writes a paired record and summary under '
  + '.rdd/exploration/artifacts/, registers them into the hot zone, and returns the worker\'s report '
  + '(force_dispatch: true skips the cache and dispatches immediately). Use it for recurring exploration '
  + 'themes (module overviews, middleware chains, data flows); use direct glob/grep for one-off lookups. '
  + 'Dispatching spawns a subagent and typically takes tens of seconds to a few minutes; a failed dispatch '
  + 'never mutates the cache, and its error message carries its own recovery guidance.'

/**
 * Walk up from a start directory to the nearest `.git` marker; with none,
 * fall back to the start itself, matching dsh's project-root rule.
 * @param start - the session workspace cwd (or process cwd for non-agent callers).
 * @returns the resolved repository root.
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

/**
 * Resolve the rdd-engine skill directory from config or the standard
 * installation layouts, failing loud when no candidate carries the
 * exploration-guide reference the dispatch prompt needs.
 *
 * Candidate chain (first hit wins; the probe is always
 * `references/exploration-guide.md` existence):
 *  ① `engineRoot` config override
 *  ② `<repoRoot>/.rdd/skills/rdd-engine` (v1 coderrdd project layout)
 *  ③ `<repoRoot>/.agents/skills/rdd-engine`
 *  ④ `<repoRoot>/rdd-engine` (codeRDD checkout layout)
 *  ⑤ the vendored guide inside this package (`assets/rdd-engine`) — the
 *     install-anywhere fallback: the tool works in ANY dsh project, with or
 *     without rdd-engine checked out or installed
 *  ⑥ `~/.rdd/engine/current` (user-level engine install; keeps worker mode
 *     usable outside rdd projects — mirrors engine-location.md's chain)
 * @param configured - the configured override, when present.
 * @param repoRoot - the resolved repository root.
 * @returns the absolute engine directory.
 */
export function resolveEngineRoot(configured: string | undefined, repoRoot: string): string {
  const candidates = [
    ...(configured !== undefined ? [resolve(configured)] : []),
    join(repoRoot, '.rdd', 'skills', 'rdd-engine'),
    join(repoRoot, '.agents', 'skills', 'rdd-engine'),
    join(repoRoot, 'rdd-engine'),
    join(PACKAGE_ROOT, 'assets', 'rdd-engine'),
    join(homedir(), '.rdd', 'engine', 'current'),
  ]
  const found = candidates.find(dir => existsSync(join(dir, 'references', 'exploration-guide.md')))
  if (found === undefined) {
    throw new Error(
      `rdd-explore: no rdd-engine skill directory found (looked for references/exploration-guide.md under: ${candidates.join('; ')}). `
      + 'The plugin ships a vendored guide at assets/rdd-engine inside the package — if this error appears, the installation is broken. '
      + 'Reinstall the plugin (dsh plugin --profile <name> add <dsh-rdd-explore.tgz>) or set engineRoot in the plugin row config. '
      + `Not query-related — do not retry with a different query.\n${playbookHint()}`,
    )
  }
  return found
}

/** A non-`completed` stop reason means the worker did not finish cleanly. */
function stopReasonError(result: SubagentResult): string | undefined {
  switch (result.stopReason) {
    case 'completed':
      return undefined
    case 'aborted':
      return 'exploration worker was cancelled — do not auto-retry; ask the user whether they still want the exploration'
    case 'error':
      return 'exploration worker failed — retry once with the same query, then narrow it; after repeated failures fall back to grep/glob'
    case 'max-tokens':
      return 'exploration worker hit its token limit before finishing — the query is too broad; retry with a narrower scope'
    case 'refusal':
      return 'exploration worker declined the task — rephrase the query once; do not loop on refusals'
    // Merge-extensible union: treat an unknown terminal reason as a failure.
    default:
      return `exploration worker ended abnormally (${String(result.stopReason)}) — treat as a worker failure: one retry, then fall back to grep/glob`
  }
}

/** Join a worker result's text blocks into one report string. */
function textOf(result: SubagentResult): string {
  return result.output
    .filter((block): block is Extract<ContentBlock, { type: 'text' }> => block.type === 'text')
    .map(block => block.text)
    .join('')
}

/**
 * Collect and release one caller-delivered worker activation without letting
 * disposal replace an independent result failure (the runtime settles `result`
 * after teardown; `stopReason` decides success before the payload is read).
 * @param activation - the started activation.
 * @returns the worker's terminal result (text output and structured payload).
 */
async function settleWorkerRun(activation: SubagentActivation): Promise<SubagentResult> {
  const [execution] = await Promise.allSettled([
    activation.result.then((result): SubagentResult => {
      const error = stopReasonError(result)
      if (error !== undefined) {
        const diagnostic = result.diagnostic === undefined ? '' : `\nDiagnostic: ${result.diagnostic}`
        const partial = textOf(result)
        const hint = `\n${playbookHint()}`
        throw new Error(partial === '' ? `${error}${diagnostic}${hint}` : `${error}${diagnostic}${hint}\nPartial output before the run ended:\n${partial}`)
      }
      return result
    }),
  ])
  const [disposal] = await Promise.allSettled([Promise.resolve().then(() => activation.dispose())])
  if (execution.status === 'rejected') {
    if (disposal.status === 'rejected') {
      throw new AggregateError(
        [execution.reason, disposal.reason],
        `exploration worker failed: ${String(execution.reason)}; dispose failed: ${String(disposal.reason)}`,
      )
    }
    throw execution.reason
  }
  if (disposal.status === 'rejected') throw disposal.reason
  return execution.value
}

/** The worker's structured exploration payload (the run's outputSchema shape). */
interface ExplorationPayload {
  readonly key: string
  readonly tags: readonly string[]
  readonly brief: string
  readonly summary: string
  readonly full: string
  readonly files: readonly string[]
}

/**
 * Narrow the provider-validated structured result into the exploration
 * payload, re-checking the model-boundary semantic minimums the schema cannot
 * express (non-empty content, at least one tag and one anchor file).
 * @param result - the settled worker result.
 * @returns the validated payload.
 */
function structuredPayloadOf(result: SubagentResult): ExplorationPayload {
  const value = result.structured
  if (typeof value !== 'object' || value === null) {
    throw new Error(
      'exploration worker finished without a structured result; the run may have ended before capturing it '
      + '(registerMode plugin requires the outputSchema capability on the provider) '
      + '— retry once with the same query; if it repeats, the cause is the provider boundary, not the query'
      + `\n${playbookHint()}`,
    )
  }
  const payload = value as Partial<ExplorationPayload>
  if (
    typeof payload.key !== 'string' || payload.key.trim() === ''
    || typeof payload.brief !== 'string' || payload.brief.trim() === ''
    || typeof payload.summary !== 'string' || payload.summary.trim() === ''
    || typeof payload.full !== 'string' || payload.full.trim() === ''
    || !Array.isArray(payload.tags) || payload.tags.length === 0
    || !Array.isArray(payload.files) || payload.files.length === 0
    || !payload.tags.every(tag => typeof tag === 'string' && tag.trim() !== '')
    || !payload.files.every(file => typeof file === 'string' && file.trim() !== '')
  ) {
    throw new Error(
      'exploration worker returned an incomplete structured result; expected non-empty { key, tags[] (>=1), brief, summary, full, files[] (>=1) } '
      + '— retry once with the same query; if it repeats, the cause is the provider boundary, not the query'
      + `\n${playbookHint()}`,
    )
  }
  // The guard above verified every field; the cast records that runtime fact.
  return payload as ExplorationPayload
}

/**
 * Register the worker preset, the policy hooks, the maintenance timer, and the
 * tool: cache query first, worker dispatch on miss or force. An async
 * generator apply: the preset registration is awaited (an unknown or broken
 * preset must fail the load, not the first dispatch) and its disposer yielded.
 * @param ctx - registrant context carrying the tool, subagent, LLM, and preset-registry services.
 * @param config - deployment configuration.
 */
export async function* apply(ctx: Context, config: Config): AsyncGenerator<() => Promise<void>> {
  const toolName = config.toolName ?? 'rdd_explore'
  const registerMode = config.registerMode ?? 'plugin'
  const workerPresetId = config.agentPreset ?? WORKER_PRESET_ID
  if (registerMode === 'worker' && workerPresetId === WORKER_PRESET_ID) {
    throw new Error(
      `rdd-explore: registerMode "worker" has the worker write artifacts and register through the engine CLI, `
      + `but the built-in "${WORKER_PRESET_ID}" preset is read-only — point config.agentPreset at a preset carrying write tools plus a shell`,
    )
  }
  if (workerPresetId === WORKER_PRESET_ID) {
    // A deployment that declares the same id (cordis:preset row, another
    // plugin) owns the worker's composition; registering again rejects.
    // The registry rejects a duplicate id BEFORE its first await, so the
    // refusal is observable without `agentPresets.list()`: list() audits every
    // declared definition and waits for the Host Loader to settle, which never
    // happens while this row's own activation is what the Loader is waiting on
    // (a preset subtree mounting this plugin would deadlock the boot).
    try {
      yield await ctx.agentPresets.register(workerPresetDefinition(config.workerPersona ?? WORKER_PERSONA_PREFIX))
    } catch (error: unknown) {
      if (!(error instanceof Error) || !error.message.startsWith('Duplicate agent preset')) throw error
      ctx.logger.info(`rdd-explore: agent preset "${WORKER_PRESET_ID}" is already declared; the deployment's definition is the worker preset`)
    }
  }

  // The live model catalog rides beside the exploration tool: dispatch-time
  // model selection (the RDD UX fork-join, or any delegation that assigns
  // models) reads what the host actually serves. `ctx.llm` is structural —
  // only the two read methods are passed across, never the runtime itself.
  const modelsToolName = config.modelsToolName ?? 'rdd_models'
  if (modelsToolName !== '') {
    registerModelsTool(ctx, ctx.llm, modelsToolName)
  }

  const forbidden = config.forbiddenSkills !== undefined && config.forbiddenSkills.length > 0
    ? new Set(config.forbiddenSkills)
    : undefined
  const writePrefixes = config.writePrefixes !== undefined && config.writePrefixes.length > 0
    ? config.writePrefixes.map(normalizePrefix)
    : undefined
  const sessionReadOnly = config.sessionReadOnly === true
  // All policies enforce at the decision point; prompt clauses are not
  // enforcement. The hook is always registered: the worker self-call guard
  // below is unconditional, while the three session policies keep their
  // configured-or-absent behavior. Seeding happens here so the SAME call's
  // policy resolution (inside the tool body, after pre-execute) already folds it.
  const selfCallGuard = { cacheTool: toolName, workerPreset: workerPresetId }
  ctx.on('tools/pre-execute', (exec, next) => {
    const session = exec.agent?.session
    // A dispatched worker never dispatches: deny the worker's own call to the
    // cache tool before any session policy runs (the name check first keeps
    // the preset lookup off every other tool call).
    if (session !== undefined && exec.name === toolName) {
      const reason = workerSelfCallReason(
        { tool: exec.name, callerPreset: ctx.agentPresets.presetForSession(session) },
        selfCallGuard,
      )
      if (reason !== undefined) return Promise.resolve({ kind: 'deny' as const, reason })
    }
    if (sessionReadOnly && session !== undefined && sessionSandboxOverride(session) === undefined) {
      setSandboxMode(session, 'read-only')
    }
    const args = exec.arguments
    const fields = typeof args === 'object' && args !== null && !Array.isArray(args)
      ? args as { name?: unknown; file_path?: unknown }
      : undefined
    if (forbidden !== undefined && exec.name === 'skill' && typeof fields?.name === 'string' && forbidden.has(fields.name)) {
      return Promise.resolve({
        kind: 'deny' as const,
        reason: `skill "${fields.name}" is forbidden in this session: rdd-* capabilities are not carried by skill loading — `
        + 'role bodies are already in the persona, exploration goes through the rdd_explore tool, '
        + 'flow/handoff/goal-tree run through the engine CLI invoked via shell, and protocols are read directly '
        + 'from rdd-engine/references/ (start with capability-manifest.md). Do not retry skill loading.',
      })
    }
    if (
      writePrefixes !== undefined && (exec.name === 'write' || exec.name === 'edit')
      && typeof fields?.file_path === 'string' && session !== undefined
      && !isAllowedWrite(session.header.cwd ?? process.cwd(), fields.file_path, writePrefixes)
    ) {
      return Promise.resolve({
        kind: 'deny' as const,
        reason: `"${fields.file_path}" is outside this role's write whitelist (${writePrefixes.join(', ')}); `
        + 'this session produces only its own artifacts under those prefixes',
      })
    }
    return next()
  })

  // --- Periodic cache maintenance ------------------------------------------
  // One freshness pass plus one sweep per interval, no tool call required —
  // the hot zone keeps promoting into index.json and shedding stale entries
  // even when no RDD session touches the cache. apply has no session context
  // to resolve a repo root from (presets mount per-session fiber; the host
  // process cwd is NOT the session project), so the target pins on the first
  // tool call and never drifts afterwards; ticks before the pin skip, and the
  // first pinned tick sweeps any backlog idempotently.
  let pinnedRepoRoot: string | undefined
  const maintenanceIntervalMs = (config.maintenanceIntervalMinutes ?? 60) * 60_000
  if (maintenanceIntervalMs > 0) {
    ctx.effect(() => {
      const timer = setInterval(() => {
        const target = config.repoRoot !== undefined ? resolve(config.repoRoot) : pinnedRepoRoot
        if (target === undefined) return
        void maintainCache(join(target, '.rdd', 'exploration'), target).catch((error: unknown) => {
          // Only maintenance failures (IO/parse) land here; the next tick
          // retries idempotently, so warn instead of letting the error
          // surface as an unhandled rejection.
          console.warn(`[rdd-explore] periodic maintenance failed (retried idempotently next tick): ${String(error)}`)
        })
      }, maintenanceIntervalMs)
      timer.unref() // a CLI single-task process must not be held open by maintenance
      return () => clearInterval(timer)
    }, 'rdd-explore: periodic cache maintenance')
  }

  ctx.tools.register(defineTool({
    name: toolName,
    description: TOOL_DESCRIPTION,
    parameters: {
      query: {
        type: 'string',
        required: true,
        description: 'What to explore in the codebase — the requirement or topic, in the user\'s words.',
      },
      force_dispatch: {
        type: 'boolean',
        description: 'Skip the cache and dispatch the worker immediately. Results are pre-filtered by the pipeline; set this only to force a fresh exploration.',
      },
    },
    output: {
      schema: {
        oneOf: [
          {
            type: 'object',
            additionalProperties: false,
            properties: {
              outcome: { type: 'string', required: true, const: 'candidates' },
              query: { type: 'string', required: true },
              candidates: {
                type: 'array',
                required: true,
                items: {
                  type: 'object',
                  additionalProperties: false,
                  properties: {
                    key: { type: 'string', required: true },
                    tags: { type: 'array', required: true, items: { type: 'string' } },
                    brief: { type: 'string', required: true },
                    summaryPath: { type: 'string', required: true },
                    fullPath: { type: 'string', required: true },
                    origin: { type: 'string', required: true, enum: ['hot', 'persistent'] },
                    score: { type: 'number', required: true },
                    recalledBy: { type: 'array', required: true, items: { type: 'string' } },
                  },
                },
              },
              rankMeta: {
                type: 'object',
                required: true,
                additionalProperties: false,
                properties: {
                  recallers: {
                    type: 'array',
                    required: true,
                    items: {
                      type: 'object',
                      additionalProperties: false,
                      properties: {
                        name: { type: 'string', required: true },
                        status: { type: 'string', required: true, enum: ['ok', 'disabled', 'failed'] },
                        qualified: { type: 'integer', required: true },
                        warning: { type: 'string' },
                      },
                    },
                  },
                  fused: { type: 'integer', required: true },
                  returned: { type: 'integer', required: true },
                },
              },
            },
          },
          {
            type: 'object',
            additionalProperties: false,
            properties: {
              outcome: { type: 'string', required: true, const: 'dispatched' },
              query: { type: 'string', required: true },
              report: { type: 'string', required: true },
              registered: {
                type: 'array',
                required: true,
                items: {
                  type: 'object',
                  additionalProperties: false,
                  properties: {
                    key: { type: 'string', required: true },
                    path: { type: 'string', required: true },
                    summaryPath: { type: 'string', required: true },
                    tagsCount: { type: 'integer', required: true },
                    filesCount: { type: 'integer', required: true },
                  },
                },
              },
            },
          },
        ],
      },
      render: (_args, value) => [{
        type: 'text',
        text: renderValue(value as ToolValue),
      }],
    },
    // Registration writes the shared hot zone; keep concurrent calls serialized.
    isConcurrencySafe: () => false,
    async execute(args, exec) {
      const parent = exec.agent
      if (!parent) {
        throw new Error(`${toolName} requires a calling agent (exec.agent was undefined)`)
      }

      // The session workspace owns .rdd/: resolve per call from the session cwd
      // (the GUI session's project), never the host process launch dir — the
      // same rule tool-fs applies via session.header.cwd.
      const repoRoot = config.repoRoot !== undefined
        ? resolve(config.repoRoot)
        : findRepoRoot(parent.session.header.cwd ?? process.cwd())
      // Freeze the periodic-maintenance target on the first call; later
      // sessions' cwds never drift the pin (same config-first rule the timer
      // reads, so the two resolutions cannot disagree).
      if (config.repoRoot === undefined) pinnedRepoRoot ??= repoRoot
      const engineRoot = resolveEngineRoot(config.engineRoot, repoRoot)
      const explorationDir = join(repoRoot, '.rdd', 'exploration')
      const artifactsDir = join(explorationDir, 'artifacts')

      // 1. Merged dual-zone cache read with stale cleanup, exactly as the
      // engine read face does: hot first (newest registeredAt first), then
      // the persistent index; hot shadows same-key/same-artifact persistent
      // entries; stale entries are evicted from their own zone.
      const { results: merged } = await mergedFresh(explorationDir, repoRoot)

      // 2. Precision pipeline INSIDE the tool (frozen contract with the
      // engine): multi-recall -> RRF fusion -> Top-K. Non-empty results are
      // the interface's deterministic relevance verdict (HIT — read summaries
      // by rank); empty means MISS -> dispatch below. A disabled or failed
      // recall path degrades to the remaining paths, never to an error.
      const searchConfig = await readSearchConfig(explorationDir)
      const { results: ranked, rankMeta } = await runRecallPipeline({
        query: args.query,
        merged,
        config: searchConfig,
        explorationDir,
        recallers: [lexicalRecaller, vectorRecaller],
      })
      // Query-log projection of the rankMeta outcomes (the frozen three-field
      // view; warnings stay in rankMeta only) — shared by both outcome arms
      // below so every executed query appends exactly ONE line.
      const logRecallers = rankMeta.recallers.map(outcome => ({
        name: outcome.name,
        status: outcome.status,
        qualified: outcome.qualified,
      }))
      if (ranked.length > 0 && args.force_dispatch !== true) {
        // HIT: one failure-isolated append before the result is returned
        // (hit-rate data source; a log failure never touches the result).
        await appendQueryLog(explorationDir, args.query, 'hit', ranked.map(result => result.key), logRecallers)
        const candidates: CandidateView[] = ranked.map(result => ({
          key: result.key,
          tags: [...result.tags],
          brief: result.brief,
          summaryPath: result.summaryPath,
          fullPath: result.fullPath,
          origin: result.origin,
          score: result.score,
          recalledBy: [...result.recalledBy],
        }))
        const metaView: RankMetaView = {
          recallers: rankMeta.recallers.map(outcome => {
            const view: RankMetaView['recallers'][number] = {
              name: outcome.name,
              status: outcome.status,
              qualified: outcome.qualified,
            }
            if (outcome.warning !== undefined) view.warning = outcome.warning
            return view
          }),
          fused: rankMeta.fused,
          returned: rankMeta.returned,
        }
        return { outcome: 'candidates', query: args.query, candidates, rankMeta: metaView } satisfies ToolValue
      }

      // 3. Dispatch the worker through the subagent service as a managed
      // activation of the worker preset, delivered to the caller (no parent
      // completion notice). Plugin mode runs a pure researcher: the structured
      // output carries the payload, and the plugin (trusted code) owns every
      // cache mutation afterwards.
      // MISS (or forced bypass): log the dispatch DECISION before the worker
      // starts — the log records that a dispatch was triggered, never the
      // worker's completion. `forced` stays distinct from `miss`: it bypassed
      // a possibly non-empty cache, so it is excluded from the hit-rate
      // denominator (forced -> keys always empty).
      await appendQueryLog(explorationDir, args.query, args.force_dispatch === true ? 'forced' : 'miss', [], logRecallers)
      // Preset default model (preset-default-model): resolve the worker's
      // configured route BEFORE the dispatch. A malformed file or a route the
      // live catalog rejects (and no usable fallback) throws here — the tool
      // answers the actionable error and NO worker starts, never a worker on
      // the wrong model. Unconfigured / "default" keeps the inherited route.
      const workerModel = await resolveWorkerModelOptions(
        loadWorkerPresetModels(repoRoot, config.presetModelsFile),
        ctx.llm,
      )
      const prompt = await buildDispatchPrompt({
        query: args.query,
        repoRoot,
        explorationDir,
        artifactsDir,
        engineRoot,
        registerMode,
        cacheToolName: toolName,
      })
      const activation: SubagentActivation = await ctx.subagents.startActivation({
        provider: config.provider ?? 'spawn',
        label: `rdd-explore: ${args.query.slice(0, 60)}`,
        prompt: [{ type: 'text', text: prompt }] as ContentBlock[],
        parent,
        signal: exec.signal,
        delivery: 'caller',
        agentPreset: workerPresetId,
        ...(workerModel === undefined ? {} : { agentOptions: workerModel }),
        ...(registerMode !== 'worker' ? { outputSchema: EXPLORATION_OUTPUT_SCHEMA } : {}),
      })
      const result = await settleWorkerRun(activation)
      const report = textOf(result)

      // 4. Plugin-mode persistence from the structured payload: artifacts
      // land on disk, the entry registers into the HOT zone (visible to the
      // very next query, no async pipeline required).
      const registered: RegisterResult[] = []
      if (registerMode !== 'worker') {
        const payload = structuredPayloadOf(result)
        const { fullAbs } = await writeArtifacts(artifactsDir, slugifyKey(payload.key), payload.full, payload.summary)
        registered.push(await registerEntry(explorationDir, {
          key: payload.key,
          tags: payload.tags,
          brief: payload.brief,
          artifactAbsPath: fullAbs,
          repoRoot,
          files: payload.files,
        }))
      }
      return { outcome: 'dispatched', query: args.query, report, registered } satisfies ToolValue
    },
    presentCall: args => ({ card: 'generic', title: 'Explore code (RDD cache)', kind: 'other', rawInput: args }),
  }))
}

/** Render the canonical value as the model-facing text block. */
function renderValue(value: ToolValue): string {
  if (value.outcome === 'candidates') {
    if (value.candidates.length === 0) {
      return 'Cache has nothing relevant; dispatched an exploration worker.'
    }
    const lines = value.candidates.map(candidate =>
      `- ${candidate.key} — ${candidate.brief} (score ${candidate.score} via ${candidate.recalledBy.join('+')}, ${candidate.origin === 'hot' ? 'hot zone' : 'persistent'}) summary: ${candidate.summaryPath}`)
    const paths = value.rankMeta.recallers.map(outcome => `${outcome.name}:${outcome.status}`).join(', ')
    return `Ranked cache results for ${JSON.stringify(value.query)}:\n${lines.join('\n')}\n`
      + `Results are already relevance-filtered and Top-K truncated (${value.rankMeta.fused} recalled, ${value.rankMeta.returned} returned; recallers: ${paths}). `
      + 'Read the summaries from the top; use force_dispatch: true only to force a fresh exploration.'
  }
  const registered = value.registered.length === 0
    ? ''
    : `\nRegistered: ${value.registered.map(result => `${result.key} (${result.path})`).join('; ')}`
  return `Exploration worker report:\n${value.report}${registered}`
}
