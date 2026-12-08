/**
 * Preset default-model configuration — the ONE parser both dsh plugins vendor.
 *
 * RDD role sessions are auto-launched by `start-role` through the rdd-goal-tree
 * plugin's `/rdd-api/session.create`, and exploration workers are dispatched by
 * the dsh-rdd-explore plugin. This module decides which model each of those
 * runs on BEFORE its first request, from two same-shaped JSON files keyed by
 * preset id:
 *
 *   user level     ~/.rdd/preset-models.json
 *   project level  <repo root>/.rdd/preset-models.json
 *
 * A project-level entry REPLACES the user-level entry for the same preset
 * (whole entry, never a field merge — the git-config rule, so a route change
 * can never inherit a stale model or effort). The literal string `"default"`
 * is the explicit "follow the deployment default" spelling, so a project can
 * cancel a user-level mapping. A missing file or a missing entry also follows
 * the deployment default — the pre-feature behavior, byte for byte.
 *
 * Entry shape (every field but provider/model optional):
 *
 *   { "provider": "deepseek", "model": "deepseek-v4-flash",
 *     "reasoningEffort": "high",
 *     "fallback": { "provider": "deepseek", "model": "deepseek-v4-pro" } }
 *
 * Failure policy — deliberately unlike `.rdd/exploration/search-config.json`,
 * which degrades to defaults with a warning: a malformed file or an invalid
 * known field THROWS, and a configured model the host's live model catalog
 * rejects THROWS unless an explicit fallback is available. Running a whole
 * delivery chain on the wrong model costs far more than blocking one launch.
 * Unknown preset ids and unknown object keys are ignored with a warning.
 *
 * Availability is never guessed: the caller injects the host's own
 * `llm.resolveCallConfig` ({@link CallConfigResolver}), which rejects an
 * unregistered provider route, a model missing from the live catalog, and an
 * unsupported reasoning effort in one call. This module holds no host import.
 *
 * This file is the single source. `src/_vendor/preset-models.ts` inside
 * dsh-rdd-explore and rdd-goal-tree are byte-identical build-time copies
 * (scripts/build-dsh-plugin.mjs and scripts/build-dsh-goal-tree.mjs copy and
 * verify them, and fail `--check` on drift) — edit it here, never there.
 * Node built-ins only, so it compiles unchanged under both plugins' tsconfig
 * (the explore one is the stricter: exactOptionalPropertyTypes +
 * noUncheckedIndexedAccess).
 *
 * @module @coderrdd/dsh-shared/preset-models
 */

import { readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'

/** File name both configuration levels use. */
export const PRESET_MODELS_FILENAME = 'preset-models.json'

/** The explicit "follow the deployment default" spelling for one entry. */
export const DEFAULT_SENTINEL = 'default'

/**
 * Preset ids this configuration keys. Anything else in a file is ignored with
 * a warning: `rdd-auditor` is listed so a deployment that mounts it can pin it,
 * and `rdd-explore-worker` is the dsh-rdd-explore worker preset.
 */
export const KNOWN_PRESET_IDS: readonly string[] = [
  'rdd-pm',
  'rdd-cto',
  'rdd-ux',
  'rdd-dev',
  'rdd-qa',
  'rdd-eval',
  'rdd-pse',
  'rdd-planner',
  'rdd-auditor',
  'rdd-explore-worker',
]

/** One provider/model route exactly as the files spell it. */
export interface ModelRoute {
  readonly provider: string
  readonly model: string
  readonly reasoningEffort?: string
}

/** One configured entry: a route plus its optional explicit fallback. */
export interface ModelEntry extends ModelRoute {
  readonly fallback?: ModelRoute
}

/** One preset's configured value: a route, or the explicit default spelling. */
export type PresetModelValue = ModelEntry | typeof DEFAULT_SENTINEL

/** Which file supplied something. */
export type ConfigLayer = 'user' | 'project'

/** The file a preset's effective entry came from. */
export interface EntrySource {
  readonly layer: ConfigLayer
  readonly path: string
}

/** One parsed file: its entries (preset id → value) and what was ignored. */
export interface PresetModelsLayer {
  readonly layer: ConfigLayer
  readonly path: string
  readonly entries: ReadonlyMap<string, PresetModelValue>
  readonly warnings: readonly string[]
}

/** The merged view: project entries over user entries, each with its origin. */
export interface PresetModelsConfig {
  readonly entries: ReadonlyMap<string, PresetModelValue>
  readonly sources: ReadonlyMap<string, EntrySource>
  readonly warnings: readonly string[]
}

/** Business error codes the `/rdd-api` surface answers with. */
export type PresetModelsErrorCode =
  | 'preset-models-invalid'
  | 'preset-model-unavailable'
  | 'preset-model-pin-failed'

/**
 * A configuration or availability failure with everything the operator needs
 * to fix it: the preset, the absolute source path, the rejected routes, and
 * the host's own reasons. Carries the API error code and structured details.
 */
export class PresetModelsError extends Error {
  readonly code: PresetModelsErrorCode
  readonly details: Readonly<Record<string, unknown>>

  constructor(code: PresetModelsErrorCode, message: string, details: Record<string, unknown> = {}) {
    super(message)
    this.code = code
    this.details = details
  }
}

/**
 * The host LLM service subset used for availability: validate one route
 * against the live model catalog, rejecting when it cannot serve it.
 * Structurally satisfied by the host's `ctx.llm`.
 */
export interface CallConfigResolver {
  resolveCallConfig(config: ModelRoute): Promise<unknown>
}

/**
 * What a preset resolves to. `unconfigured` and `default` both mean "follow
 * the deployment default" and differ only in whether a file said so.
 */
export type ModelResolution =
  | { readonly kind: 'unconfigured' }
  | { readonly kind: 'default'; readonly source: EntrySource }
  | {
    readonly kind: 'pinned'
    readonly selection: ModelRoute
    readonly via: 'primary' | 'fallback'
    readonly source: EntrySource
    /** The primary route when {@link via} is `fallback` (what was rejected). */
    readonly primary?: ModelRoute
  }

/** The three fixes every actionable error names. */
const FIX_HINTS
  = 'Fix one of: set the entry to "default" to follow the deployment default; '
    + 'correct provider/model to a route the host serves (list them with the rdd_models tool); '
    + 'or add/adjust "fallback" to an available model.'

function invalid(path: string, message: string): PresetModelsError {
  return new PresetModelsError(
    'preset-models-invalid',
    `preset model configuration at "${path}" is invalid: ${message}`,
    { sourcePath: path },
  )
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function nonEmptyString(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== ''
}

const ROUTE_KEYS: ReadonlySet<string> = new Set(['provider', 'model', 'reasoningEffort'])
const ENTRY_KEYS: ReadonlySet<string> = new Set(['provider', 'model', 'reasoningEffort', 'fallback'])

/** Parse one route object; unknown keys are reported, known keys are enforced. */
function parseRoute(raw: unknown, where: string, path: string, warnings: string[], allowed: ReadonlySet<string>): ModelRoute {
  if (!isRecord(raw)) throw invalid(path, `${where} must be an object with provider and model`)
  for (const key of Object.keys(raw)) {
    if (!allowed.has(key)) warnings.push(`${path}: ${where} has unknown key "${key}" (ignored)`)
  }
  if (!nonEmptyString(raw.provider)) throw invalid(path, `${where}.provider must be a non-empty string`)
  if (!nonEmptyString(raw.model)) throw invalid(path, `${where}.model must be a non-empty string`)
  const effort = raw.reasoningEffort
  if (effort !== undefined && !nonEmptyString(effort)) {
    throw invalid(path, `${where}.reasoningEffort must be a non-empty string when present`)
  }
  return {
    provider: raw.provider,
    model: raw.model,
    ...effort === undefined ? {} : { reasoningEffort: effort },
  }
}

/** Parse one preset's value: `"default"` or a route with an optional fallback. */
function parseValue(raw: unknown, presetId: string, path: string, warnings: string[]): PresetModelValue {
  if (raw === DEFAULT_SENTINEL) return DEFAULT_SENTINEL
  const where = `entry "${presetId}"`
  const entry = parseRoute(raw, where, path, warnings, ENTRY_KEYS)
  const fallbackRaw = (raw as Record<string, unknown>).fallback
  if (fallbackRaw === undefined) return entry
  const fallback = parseRoute(fallbackRaw, `${where}.fallback`, path, warnings, ROUTE_KEYS)
  return { ...entry, fallback }
}

/**
 * Parse one configuration file's text.
 * @param text - the file body (a leading UTF-8 BOM is tolerated).
 * @param path - absolute source path, quoted in every error and warning.
 * @param layer - which level this file is.
 * @returns the layer's entries plus one warning per ignored preset id or key.
 * @throws PresetModelsError (`preset-models-invalid`) on malformed JSON or an invalid known field.
 */
export function parsePresetModels(text: string, sourcePath: string, layer: ConfigLayer): PresetModelsLayer {
  let root: unknown
  try {
    root = JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.slice(1) : text)
  } catch (error) {
    throw invalid(sourcePath, `not valid JSON (${error instanceof Error ? error.message : String(error)})`)
  }
  if (!isRecord(root)) throw invalid(sourcePath, 'the top level must be an object keyed by preset id')
  const entries = new Map<string, PresetModelValue>()
  const warnings: string[] = []
  for (const [presetId, raw] of Object.entries(root)) {
    if (!KNOWN_PRESET_IDS.includes(presetId)) {
      warnings.push(`${sourcePath}: unknown preset id "${presetId}" (ignored)`)
      continue
    }
    entries.set(presetId, parseValue(raw, presetId, sourcePath, warnings))
  }
  return { layer, path: sourcePath, entries, warnings }
}

/**
 * Overlay two layers: a project entry replaces the user entry for the same
 * preset whole; warnings from both files are kept in reading order.
 * @param user - the user-level layer, when the file exists.
 * @param project - the project-level layer, when the file exists.
 * @returns the merged configuration.
 */
export function mergePresetModels(user: PresetModelsLayer | undefined, project: PresetModelsLayer | undefined): PresetModelsConfig {
  const entries = new Map<string, PresetModelValue>()
  const sources = new Map<string, EntrySource>()
  const warnings: string[] = []
  for (const layer of [user, project]) {
    if (layer === undefined) continue
    warnings.push(...layer.warnings)
    const source: EntrySource = { layer: layer.layer, path: layer.path }
    for (const [presetId, value] of layer.entries) {
      entries.set(presetId, value)
      sources.set(presetId, source)
    }
  }
  return { entries, sources, warnings }
}

/** Absolute path of the user-level file (`~/.rdd/preset-models.json`). */
export function userPresetModelsFile(): string {
  return join(homedir(), '.rdd', PRESET_MODELS_FILENAME)
}

/** Absolute path of the project-level file under one repository root. */
export function projectPresetModelsFile(repoRoot: string): string {
  return join(repoRoot, '.rdd', PRESET_MODELS_FILENAME)
}

/**
 * Read and parse one layer; a missing file is `undefined` (follow the
 * deployment default), an unreadable or malformed one throws.
 * @param path - absolute file path.
 * @param layer - which level this file is.
 * @returns the parsed layer, or undefined when the file does not exist.
 */
export function readPresetModelsLayer(path: string, layer: ConfigLayer): PresetModelsLayer | undefined {
  let text: string
  try {
    text = readFileSync(path, 'utf8')
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code
    if (code === 'ENOENT') return undefined
    throw invalid(path, `cannot read the file (${error instanceof Error ? error.message : String(error)})`)
  }
  return parsePresetModels(text, path, layer)
}

/**
 * Load both levels fresh — no in-process cache, so an edit applies to the
 * very next launch or dispatch without restarting the host (R14).
 * @param options - the user-level path and the project-level path when a
 *   repository root is known.
 * @returns the merged configuration.
 */
export function loadPresetModels(options: {
  readonly userFile: string
  readonly projectFile?: string | undefined
}): PresetModelsConfig {
  const user = readPresetModelsLayer(options.userFile, 'user')
  const project = options.projectFile === undefined
    ? undefined
    : readPresetModelsLayer(options.projectFile, 'project')
  return mergePresetModels(user, project)
}

/** One availability probe: the host's reason, or undefined when it serves the route. */
async function probe(resolver: CallConfigResolver, route: ModelRoute): Promise<string | undefined> {
  try {
    await resolver.resolveCallConfig(route)
    return undefined
  } catch (error) {
    return error instanceof Error ? error.message : String(error)
  }
}

function routeLabel(route: ModelRoute): string {
  const effort = route.reasoningEffort === undefined ? '' : ` (effort "${route.reasoningEffort}")`
  return `provider "${route.provider}" model "${route.model}"${effort}`
}

/**
 * Resolve one preset against the merged configuration and the live catalog.
 *
 * Primary available → pinned on it. Primary rejected → the explicit fallback,
 * pinned with `via: 'fallback'`. Both rejected, or no fallback → throws. An
 * absent entry or `"default"` resolves without touching the catalog.
 *
 * @param config - the merged configuration.
 * @param presetId - the requested preset id; undefined cannot be keyed and resolves unconfigured.
 * @param resolver - the host's availability check; undefined means no LLM service is mounted.
 * @returns the resolution.
 * @throws PresetModelsError (`preset-model-unavailable`) when a configured route is not served.
 */
export async function resolvePresetModel(
  config: PresetModelsConfig,
  presetId: string | undefined,
  resolver: CallConfigResolver | undefined,
): Promise<ModelResolution> {
  if (presetId === undefined) return { kind: 'unconfigured' }
  const value = config.entries.get(presetId)
  if (value === undefined) return { kind: 'unconfigured' }
  const source = config.sources.get(presetId)
  if (source === undefined) return { kind: 'unconfigured' }
  if (value === DEFAULT_SENTINEL) return { kind: 'default', source }

  const base = { preset: presetId, sourcePath: source.path, layer: source.layer }
  const primary: ModelRoute = {
    provider: value.provider,
    model: value.model,
    ...value.reasoningEffort === undefined ? {} : { reasoningEffort: value.reasoningEffort },
  }
  if (resolver === undefined) {
    throw new PresetModelsError(
      'preset-model-unavailable',
      `Preset "${presetId}" is configured (${source.path}) to run on ${routeLabel(primary)}, `
        + 'but this deployment mounts no LLM service, so its availability cannot be verified. No session was created. '
        + FIX_HINTS,
      { ...base, provider: primary.provider, model: primary.model, reason: 'no LLM service mounted' },
    )
  }

  const primaryError = await probe(resolver, primary)
  if (primaryError === undefined) {
    return { kind: 'pinned', selection: primary, via: 'primary', source }
  }

  const fallback = value.fallback
  if (fallback === undefined) {
    throw new PresetModelsError(
      'preset-model-unavailable',
      `Preset "${presetId}" is configured (${source.path}) to run on ${routeLabel(primary)}, `
        + `but the host's live model catalog rejects it: ${primaryError}. No fallback is configured. No session was created. `
        + FIX_HINTS,
      {
        ...base,
        provider: primary.provider,
        model: primary.model,
        ...primary.reasoningEffort === undefined ? {} : { reasoningEffort: primary.reasoningEffort },
        primaryError,
      },
    )
  }

  const fallbackError = await probe(resolver, fallback)
  if (fallbackError === undefined) {
    return { kind: 'pinned', selection: fallback, via: 'fallback', source, primary }
  }
  throw new PresetModelsError(
    'preset-model-unavailable',
    `Preset "${presetId}" is configured (${source.path}) to run on ${routeLabel(primary)}, `
      + `but the host's live model catalog rejects it: ${primaryError}. `
      + `The configured fallback ${routeLabel(fallback)} is rejected too: ${fallbackError}. No session was created. `
      + FIX_HINTS,
    {
      ...base,
      provider: primary.provider,
      model: primary.model,
      ...primary.reasoningEffort === undefined ? {} : { reasoningEffort: primary.reasoningEffort },
      fallback: { ...fallback },
      primaryError,
      fallbackError,
    },
  )
}
