/**
 * Frozen JS mirror of the preset default-model parser — dashboard side.
 *
 * SINGLE SOURCE: `dsh/shared/preset-models.ts` decides, for every role launch and
 * every exploration worker dispatch, which model a preset runs on. The ops
 * dashboard must observe and edit the very same two files with the very same
 * semantics, so this module is a byte-for-byte-behaviour copy of that parser
 * (function names, predicates, error codes and message wording). It holds ZERO
 * filesystem access: the reader (`lib/readers/preset-models.mjs`) owns paths and
 * I/O, the mirror owns judgement.
 *
 * The drift guard is mechanical, not a promise: `tests/test-dashboard-preset-models.mjs`
 * imports ../../dsh/shared/preset-models.ts (Node type stripping) and compares
 * KNOWN_PRESET_IDS plus a sample matrix (throw / no-throw, code, message,
 * entries, warnings) verbatim. Editing the engine side without this mirror makes
 * that test red — the same rule `readers/config.mjs` already applies to
 * `recall-shared.ps1`.
 *
 * Write-side addition (no engine counterpart): `validatePresetEntry` collects
 * EVERY field error for one submitted entry against the same predicate set, so
 * the 422 payload can list all offenders at once instead of failing on the first.
 */

/** File name both configuration levels use. */
export const PRESET_MODELS_FILENAME = 'preset-models.json'

/** The explicit "follow the deployment default" spelling for one entry. */
export const DEFAULT_SENTINEL = 'default'

/**
 * Client-side DOM sentinel for the「自定义…」option of the enum+custom controls.
 * The source adapters must reject it so a source file can never shadow the
 * control's own spelling (the value would otherwise be saved as a route id).
 */
export const PRESET_CUSTOM_SENTINEL = '__custom__'

/**
 * Preset ids this configuration keys (same values, same order as the single
 * source). Anything else in a file is ignored with a warning.
 */
export const KNOWN_PRESET_IDS = [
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

/** Keys one route object may carry (unknown keys are warned about + dropped). */
export const ROUTE_KEYS = new Set(['provider', 'model', 'reasoningEffort'])

/** Keys one configured entry may carry (route keys + the optional fallback). */
export const ENTRY_KEYS = new Set(['provider', 'model', 'reasoningEffort', 'fallback'])

/** A configuration failure carrying the engine's own code and wording. */
export class PresetModelsError extends Error {
  /**
   * @param {string} code machine-readable code (engine parity: 'preset-models-invalid')
   * @param {string} message the engine's original message (path + detail)
   * @param {Record<string, unknown>} [details]
   */
  constructor(code, message, details = {}) {
    super(message)
    this.name = 'PresetModelsError'
    this.code = code
    this.details = details
  }
}

function invalid(path, message) {
  return new PresetModelsError(
    'preset-models-invalid',
    `preset model configuration at "${path}" is invalid: ${message}`,
    { sourcePath: path },
  )
}

function isRecord(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function nonEmptyString(value) {
  return typeof value === 'string' && value.trim() !== ''
}

/** Parse one route object; unknown keys are reported, known keys are enforced. */
function parseRoute(raw, where, path, warnings, allowed) {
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
function parseValue(raw, presetId, path, warnings) {
  if (raw === DEFAULT_SENTINEL) return DEFAULT_SENTINEL
  const where = `entry "${presetId}"`
  const entry = parseRoute(raw, where, path, warnings, ENTRY_KEYS)
  const fallbackRaw = raw.fallback
  if (fallbackRaw === undefined) return entry
  const fallback = parseRoute(fallbackRaw, `${where}.fallback`, path, warnings, ROUTE_KEYS)
  return { ...entry, fallback }
}

/**
 * Parse one configuration file's text (engine parity).
 * @param {string} text the file body (a leading UTF-8 BOM is tolerated)
 * @param {string} sourcePath absolute source path, quoted in every error and warning
 * @param {'user'|'project'} layer which level this file is
 * @returns {{layer: string, path: string, entries: Map<string, unknown>, warnings: string[]}}
 * @throws {PresetModelsError} on malformed JSON or an invalid known field
 */
export function parsePresetModels(text, sourcePath, layer) {
  let root
  try {
    root = JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.slice(1) : text)
  } catch (error) {
    throw invalid(sourcePath, `not valid JSON (${error instanceof Error ? error.message : String(error)})`)
  }
  if (!isRecord(root)) throw invalid(sourcePath, 'the top level must be an object keyed by preset id')
  const entries = new Map()
  const warnings = []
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
 * @param {{layer: string, path: string, entries: Map<string, unknown>, warnings: string[]}|undefined} user
 * @param {{layer: string, path: string, entries: Map<string, unknown>, warnings: string[]}|undefined} project
 * @returns {{entries: Map<string, unknown>, sources: Map<string, {layer: string, path: string}>, warnings: string[]}}
 */
export function mergePresetModels(user, project) {
  const entries = new Map()
  const sources = new Map()
  const warnings = []
  for (const layer of [user, project]) {
    if (layer === undefined) continue
    warnings.push(...layer.warnings)
    const source = { layer: layer.layer, path: layer.path }
    for (const [presetId, value] of layer.entries) {
      entries.set(presetId, value)
      sources.set(presetId, source)
    }
  }
  return { entries, sources, warnings }
}

/** Truncate a submitted value for an error payload (never the key). */
function truncateValue(value) {
  const text = typeof value === 'string' ? value : (JSON.stringify(value) ?? String(value))
  return text.length > 64 ? `${text.slice(0, 64)}…` : text
}

/**
 * Write-side counterpart of `parseValue`: judge ONE submitted entry against the
 * same predicates, collecting every field error rather than throwing on the
 * first. Unknown keys inside the entry are not errors — the reader merges the
 * target entry's existing unknown keys back on save (D22 ①), exactly like the
 * engine ignores them.
 * @param {string} presetId the known preset id being edited
 * @param {unknown} raw the submitted value (route object or "default")
 * @returns {{value?: unknown, fieldErrors: {preset: string, path: string, value: string, reason: string}[]}}
 */
export function validatePresetEntry(presetId, raw) {
  const fieldErrors = []
  const push = (path, value, reason) => fieldErrors.push({ preset: presetId, path, value: truncateValue(value), reason })
  if (raw === DEFAULT_SENTINEL) return { value: DEFAULT_SENTINEL, fieldErrors }
  if (!isRecord(raw)) {
    push(presetId, raw, '条目必须是路由对象（含 provider/model）或字符串 "default"')
    return { value: undefined, fieldErrors }
  }
  const value = {}
  if (!nonEmptyString(raw.provider)) push(`${presetId}.provider`, raw.provider, '需非空字符串')
  else value.provider = raw.provider
  if (!nonEmptyString(raw.model)) push(`${presetId}.model`, raw.model, '需非空字符串')
  else value.model = raw.model
  if (raw.reasoningEffort !== undefined) {
    if (!nonEmptyString(raw.reasoningEffort)) push(`${presetId}.reasoningEffort`, raw.reasoningEffort, '存在时需非空字符串')
    else value.reasoningEffort = raw.reasoningEffort
  }
  if (raw.fallback !== undefined) {
    if (!isRecord(raw.fallback)) {
      push(`${presetId}.fallback`, raw.fallback, '需对象（含 provider 与 model）')
    } else {
      const fallback = {}
      if (!nonEmptyString(raw.fallback.provider)) push(`${presetId}.fallback.provider`, raw.fallback.provider, '需非空字符串')
      else fallback.provider = raw.fallback.provider
      if (!nonEmptyString(raw.fallback.model)) push(`${presetId}.fallback.model`, raw.fallback.model, '需非空字符串')
      else fallback.model = raw.fallback.model
      if (raw.fallback.reasoningEffort !== undefined) {
        if (!nonEmptyString(raw.fallback.reasoningEffort)) push(`${presetId}.fallback.reasoningEffort`, raw.fallback.reasoningEffort, '存在时需非空字符串')
        else fallback.reasoningEffort = raw.fallback.reasoningEffort
      }
      if (fallback.provider !== undefined && fallback.model !== undefined) value.fallback = fallback
    }
  }
  return { value, fieldErrors }
}

/** The mirror's own message for one parser throw (path + detail, verbatim). */
function parserMessageOf(error, sourcePath) {
  return error instanceof PresetModelsError
    ? error.message
    : `preset model configuration at "${sourcePath}" is invalid: ${String(error)}`
}

/** `{line, column}` from a JSON.parse error message (`null` when unavailable). */
function jsonSyntaxPosition(error, body) {
  const message = error instanceof Error ? error.message : String(error)
  const lineColumn = /line (\d+) column (\d+)/.exec(message)
  if (lineColumn !== null) return { line: Number(lineColumn[1]), column: Number(lineColumn[2]) }
  const position = /at position (\d+)/.exec(message)
  if (position === null) return null
  const offset = Math.min(Number(position[1]), body.length)
  const before = body.slice(0, offset)
  return { line: before.split('\n').length, column: offset - before.lastIndexOf('\n') }
}

/** The verdict for a body that is not valid JSON (syntax is checked first). */
function jsonSyntaxVerdict(error, body, sourcePath) {
  const syntaxError = jsonSyntaxPosition(error, body)
  const detail = error instanceof Error ? error.message : String(error)
  return {
    ok: false,
    syntaxError,
    topLevelError: false,
    fieldErrors: [{ path: '$json', reason: `不是合法 JSON（${detail}）`, ...syntaxError === null ? {} : syntaxError }],
    parserMessage: `preset model configuration at "${sourcePath}" is invalid: not valid JSON (${detail})`,
    warnings: [],
  }
}

/** The verdict for a JSON body whose top level is not an object. */
function topLevelVerdict(parserMessage, sourcePath) {
  return {
    ok: false,
    syntaxError: null,
    topLevelError: true,
    fieldErrors: [{ path: '<root>', reason: '顶层必须是一个 JSON 对象（预设 id → 路由对象或 "default"）' }],
    parserMessage: parserMessage ?? `preset model configuration at "${sourcePath}" is invalid: the top level must be an object keyed by preset id`,
    warnings: [],
  }
}

/** Every known preset's field errors (same predicates the inline patch gate uses). */
function fieldErrorsOf(root) {
  const fieldErrors = []
  for (const [presetId, raw] of Object.entries(root)) {
    if (!KNOWN_PRESET_IDS.includes(presetId)) continue
    for (const error of validatePresetEntry(presetId, raw).fieldErrors) {
      fieldErrors.push({ path: error.path, value: error.value, reason: error.reason })
    }
  }
  return fieldErrors
}

/**
 * Write-side inspection of one whole configuration file's TEXT (no fs): the raw
 * editor's dry-run judge. The verdict authority is unchanged — `ok` is true
 * exactly when `parsePresetModels` accepts the text — while the per-field error
 * list is collected through the same `validatePresetEntry` predicate set the
 * inline patch uses, so both write paths reject the same content (acceptance 14).
 *
 * @param {string} text the submitted body (a leading UTF-8 BOM is tolerated)
 * @param {string} sourcePath absolute target path, quoted in every message
 * @param {'user'|'project'} layer
 * @returns {{
 *   ok: boolean,
 *   syntaxError: {line?: number, column?: number}|null,
 *   topLevelError: boolean,
 *   fieldErrors: {path: string, value?: string, reason: string, line?: number, column?: number}[],
 *   parserMessage: string|null,
 *   warnings: string[],
 * }}
 */
export function inspectPresetModelsText(text, sourcePath, layer) {
  const body = text.charCodeAt(0) === 0xFEFF ? text.slice(1) : text
  let root
  try {
    root = JSON.parse(body)
  } catch (error) {
    return jsonSyntaxVerdict(error, body, sourcePath)
  }
  let parsed = null
  let parserMessage = null
  try {
    parsed = parsePresetModels(body, sourcePath, layer)
  } catch (error) {
    parserMessage = parserMessageOf(error, sourcePath)
  }
  if (!isRecord(root)) return topLevelVerdict(parserMessage, sourcePath)
  const fieldErrors = fieldErrorsOf(root)
  return {
    ok: parserMessage === null && fieldErrors.length === 0,
    syntaxError: null,
    topLevelError: false,
    fieldErrors,
    parserMessage,
    warnings: parsed === null ? [] : [...parsed.warnings],
  }
}
