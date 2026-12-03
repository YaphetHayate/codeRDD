/**
 * Reader + write-side patch for the preset default-model configuration.
 *
 * Two same-shaped files keyed by preset id decide which model the engine uses
 * for each role launch / exploration worker dispatch:
 *
 *   user level     ~/.rdd/preset-models.json      (affects every project on this machine)
 *   project level  <数据根>/.rdd/preset-models.json  (affects this data root only)
 *
 * A project-level entry replaces the user-level entry for the same preset whole
 * (no field merge); `"default"` is the explicit "follow the deployment default"
 * spelling. All judgement lives in the frozen mirror `../preset-models.mjs`
 * (single source = `dsh/shared/preset-models.ts`); this module owns only paths,
 * tolerant reads, the merged observation view and the条目级 atomic patch.
 *
 * Semantics of the observation face (CTO contract):
 *   - an existing but invalid layer is NEVER shown as an empty configuration:
 *     `status:'invalid'` + the engine's own message (path + detail) is carried,
 *     entries are empty and the merged view becomes unavailable (`available:false`,
 *     `blockedBy` = that layer's absolute path);
 *   - the user-level path is computed from homedir() on EVERY call (never cached
 *     at import time) so tests can isolate it via USERPROFILE / HOME without
 *     touching the real `~/.rdd/`;
 *   - the project-level path derives from the CURRENT request data root.
 */
import { homedir } from 'node:os'
import { join } from 'node:path'

import { parseJson, readText, sha256Text, writeJsonAtomic } from '../io.mjs'
import {
  DEFAULT_SENTINEL,
  ENTRY_KEYS,
  KNOWN_PRESET_IDS,
  PRESET_MODELS_FILENAME,
  PresetModelsError,
  ROUTE_KEYS,
  inspectPresetModelsText,
  mergePresetModels,
  parsePresetModels,
  validatePresetEntry,
} from '../preset-models.mjs'
import { readPresetModelCandidates } from './preset-model-sources.mjs'

/** Absolute path of the user-level file (`~/.rdd/preset-models.json`), never cached. */
export function userPresetModelsPath() {
  return join(homedir(), '.rdd', PRESET_MODELS_FILENAME)
}

/** Absolute path of the project-level file under the CURRENT request data root. */
export function projectPresetModelsPath(context) {
  return join(context.rddRoot, PRESET_MODELS_FILENAME)
}

/** Read a value's unknown keys (surfaced, never hidden — they are ignored upstream). */
function unknownKeysOf(value) {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return []
  const unknown = []
  for (const key of Object.keys(value)) {
    if (!ENTRY_KEYS.has(key)) unknown.push(key)
  }
  const fallback = value.fallback
  if (typeof fallback === 'object' && fallback !== null && !Array.isArray(fallback)) {
    for (const key of Object.keys(fallback)) {
      if (!ROUTE_KEYS.has(key)) unknown.push(`fallback.${key}`)
    }
  }
  return unknown
}

/**
 * Build the observation shape for one layer (tolerant: never throws).
 * @param {string} absolutePath
 * @param {'user'|'project'} layer
 * @param {{text: string|null, error: string|null}} read one already-performed read
 */
function readLayer(absolutePath, layer, read) {
  const { text, error } = read
  if (text === null && error !== null) {
    return {
      layer,
      path: absolutePath,
      exists: true,
      status: 'invalid',
      error: `preset model configuration at "${absolutePath}" is invalid: cannot read the file (${error})`,
      entries: [],
      warnings: [],
    }
  }
  if (text === null) {
    return { layer, path: absolutePath, exists: false, status: 'missing', error: null, entries: [], warnings: [] }
  }
  let parsed
  try {
    parsed = parsePresetModels(text, absolutePath, layer)
  } catch (parseError) {
    const message = parseError instanceof PresetModelsError ? parseError.message : String(parseError)
    return { layer, path: absolutePath, exists: true, status: 'invalid', error: message, entries: [], warnings: [] }
  }
  // The mirror already validated the JSON; re-reading the raw text preserves the
  // unknown preset ids and unknown keys the engine ignores (for the file card).
  const raw = parseJson(text).value
  const rawObject = typeof raw === 'object' && raw !== null && !Array.isArray(raw) ? raw : {}
  const entries = []
  for (const [presetId, rawValue] of Object.entries(rawObject)) {
    const known = KNOWN_PRESET_IDS.includes(presetId)
    entries.push({
      presetId,
      known,
      value: known ? parsed.entries.get(presetId) : rawValue,
      unknownKeys: known ? unknownKeysOf(rawValue) : [],
    })
  }
  return { layer, path: absolutePath, exists: true, status: 'valid', error: null, entries, warnings: parsed.warnings }
}

/** preset id → value map for one valid layer (empty for missing/invalid layers). */
function valueMapOf(layer) {
  const map = new Map()
  if (layer.status !== 'valid') return map
  for (const entry of layer.entries) {
    if (entry.known) map.set(entry.presetId, entry.value)
  }
  return map
}

/**
 * The merged effective view: project entries over user entries, each row with
 * its effective value + source. Rows follow KNOWN_PRESET_IDS order inside two
 * groups — configured presets first, "no entry in either layer" last (UX §2.3).
 * @param {{path: string, exists: boolean, status: string, error: string|null}} user
 * @param {{path: string, exists: boolean, status: string, error: string|null}} project
 */
function buildMerged(user, project) {
  const blocked = [user, project].find((layer) => layer.exists && layer.status === 'invalid')
  if (blocked !== undefined) {
    return { available: false, blockedBy: blocked.path, blockedLayer: blocked.layer, rows: [] }
  }
  const userValues = valueMapOf(user)
  const projectValues = valueMapOf(project)
  const rows = []
  for (const presetId of KNOWN_PRESET_IDS) {
    const inProject = projectValues.has(presetId)
    const inUser = userValues.has(presetId)
    const sourceLayer = inProject ? 'project' : inUser ? 'user' : null
    const value = inProject ? projectValues.get(presetId) : inUser ? userValues.get(presetId) : undefined
    const kind = sourceLayer === null ? 'unconfigured' : value === DEFAULT_SENTINEL ? 'default' : 'pinned'
    rows.push({
      presetId,
      kind,
      ...kind === 'pinned' ? { value: { ...value, ...value.fallback === undefined ? {} : { fallback: { ...value.fallback } } } } : {},
      sourceLayer,
      sourcePath: sourceLayer === 'project' ? project.path : sourceLayer === 'user' ? user.path : null,
      userEntryOverridden: sourceLayer === 'project' && inUser,
      userKind: inUser ? (userValues.get(presetId) === DEFAULT_SENTINEL ? 'default' : 'pinned') : 'none',
      projectKind: inProject ? (projectValues.get(presetId) === DEFAULT_SENTINEL ? 'default' : 'pinned') : 'none',
    })
  }
  const configured = rows.filter((row) => row.kind !== 'unconfigured')
  const unconfigured = rows.filter((row) => row.kind === 'unconfigured')
  return { available: true, blockedBy: null, blockedLayer: null, rows: [...configured, ...unconfigured] }
}

/**
 * Read both layers fresh (no cache — an edit applies to the next launch) and
 * build the observation face consumed by the view and by /api/config.
 *
 * Additive keys only (acceptance 16 / #3 shape unchanged):
 *   - `candidates` — the read-only provider/model enum sources;
 *   - `raw.<layer>.{text, baseline}` — the raw editor's prefill + concurrency tag;
 *   - `baseline` on each layer (same value the raw entry carries).
 * @param {{rddRoot: string, projectRoot: string}} context
 */
export function readPresetModels(context) {
  const userPath = userPresetModelsPath()
  const projectPath = projectPresetModelsPath(context)
  const userRead = readText(userPath)
  const projectRead = readText(projectPath)
  const user = readLayer(userPath, 'user', userRead)
  const project = readLayer(projectPath, 'project', projectRead)
  const merged = buildMerged(user, project)
  const raw = {
    user: rawTextOf(userRead),
    project: rawTextOf(projectRead),
  }
  return {
    knownPresetIds: [...KNOWN_PRESET_IDS],
    candidates: readPresetModelCandidates(),
    raw,
    user: { ...user, baseline: raw.user.baseline },
    project: { ...project, baseline: raw.project.baseline },
    merged,
  }
}

/** The raw editor's prefill: the disk text plus its SHA-256 baseline tag. */
function rawTextOf(read) {
  if (read.text === null) return { text: '', baseline: null }
  return { text: read.text, baseline: sha256Text(read.text) }
}

/** Patch-side rejection with the HTTP contract's code (400/422 territory). */
export class PresetModelsPatchError extends Error {
  /**
   * @param {'unknown-preset'|'invalid-field'|'invalid-file'|'stale-baseline'|'invalid-raw'} code
   * @param {string} message human message carrying the absolute path
   * @param {string} path target file absolute path
   * @param {{preset: string, path: string, value?: string, reason: string}[]} [fieldErrors]
   */
  constructor(code, message, path, fieldErrors) {
    super(message)
    this.name = 'PresetModelsPatchError'
    this.code = code
    this.path = path
    if (fieldErrors !== undefined) this.fieldErrors = fieldErrors
  }
}

/** The 409 wording shared by the endpoint response and the page's conflict bar. */
export const STALE_BASELINE_MESSAGE = '文件已被修改，请重新加载后再编辑'

/** Plain-object guard (the parser already rejected everything else). */
function isPlainObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

/**
 * Read the patch target: `{}` when the file is missing, the parsed object when
 * it is valid. An unreadable or invalid file rejects with `invalid-file` — the
 * operator must fix it by hand (the dashboard never rewrites a file it cannot
 * fully parse, or unknown keys would be lost).
 */
function readPatchBase(target, layer) {
  const { text, error } = readText(target)
  if (text === null && error !== null) {
    throw new PresetModelsPatchError(
      'invalid-file',
      `preset model configuration at "${target}" is invalid: cannot read the file (${error})`,
      target,
    )
  }
  if (text === null) return {}
  try {
    parsePresetModels(text, target, layer)
  } catch (parseError) {
    throw new PresetModelsPatchError(
      'invalid-file',
      parseError instanceof PresetModelsError ? parseError.message : String(parseError),
      target,
    )
  }
  const parsed = parseJson(text)
  return isPlainObject(parsed.value) ? parsed.value : {}
}

/**
 * Preset-id gate + field gate over the submitted patch, collecting ALL findings.
 * @returns {Map<string, unknown>} preset id → normalised value
 */
function normalizeSubmittedEntries(target, entries, remove) {
  const unknown = [...Object.keys(entries), ...remove].filter((presetId) => !KNOWN_PRESET_IDS.includes(presetId))
  if (unknown.length > 0) {
    const ids = [...new Set(unknown)]
    throw new PresetModelsPatchError(
      'unknown-preset',
      `拒绝保存：存在未知预设 id（拼错即拒，不静默忽略）：${ids.join('、')}。原文件保持不变。`,
      target,
      ids.map((presetId) => ({ preset: presetId, path: presetId, reason: '未知预设 id（不在冻结的 10 个 id 内）' })),
    )
  }
  const fieldErrors = []
  const normalized = new Map()
  for (const [presetId, raw] of Object.entries(entries)) {
    const verdict = validatePresetEntry(presetId, raw)
    if (verdict.fieldErrors.length > 0) fieldErrors.push(...verdict.fieldErrors)
    else normalized.set(presetId, verdict.value)
  }
  if (fieldErrors.length > 0) {
    throw new PresetModelsPatchError(
      'invalid-field',
      `拒绝保存：${fieldErrors.length} 个字段值不合法（${fieldErrors.map((item) => item.path).join('、')}）。原文件保持不变：${target}`,
      target,
      fieldErrors,
    )
  }
  return normalized
}

/**
 * Carry an edited entry's hand-written unknown keys back into the new value (D22 ①).
 *
 * Known fields always take the submitted value; unknown top-level keys — and
 * unknown keys inside a submitted `fallback` — are preserved verbatim, so the
 * page's「保存时原样保留」promise also holds for the entry being edited. Unknown
 * keys inside a REMOVED known field (`fallback` absent from the submission) do
 * not survive: the submitted value wins for that field as a whole.
 * Both operands are plain objects here (the field gate produced `newValue`).
 */
function withPreservedUnknownKeys(baseValue, newValue) {
  if (!isPlainObject(baseValue) || !isPlainObject(newValue)) return newValue
  const merged = { ...newValue }
  for (const key of Object.keys(baseValue)) {
    if (!ENTRY_KEYS.has(key)) merged[key] = baseValue[key]
  }
  const baseFallback = baseValue.fallback
  if (isPlainObject(baseFallback) && isPlainObject(merged.fallback)) {
    const fallback = { ...merged.fallback }
    for (const key of Object.keys(baseFallback)) {
      if (!ROUTE_KEYS.has(key)) fallback[key] = baseFallback[key]
    }
    merged.fallback = fallback
  }
  return merged
}

/**
 * The one place this dashboard writes preset-models.json (project level) and
 * the FIRST write that leaves the data root (user level).
 *
 * Sequence (fully synchronous — no await between the read and the rename, so two
 * requests in this process can never interleave and lose each other's entries):
 *   read target → file gate (invalid/missing) → preset-id gate → field gate →
 *   replace/remove ONLY the submitted keys → atomic write → reread.
 *
 * Known fields of an edited entry are replaced whole (no field-level merge, like
 * the single source), but that entry's unknown keys are carried back verbatim by
 * `withPreservedUnknownKeys` so hand-written content is never silently dropped.
 *
 * `entries` values are route objects or `"default"`; `remove` lists preset ids
 * whose entries are deleted from THIS layer (RFC 7386 "null removes the key"
 * spelling is deliberately NOT the wire form: a `null` entry value is an invalid
 * entry value per the acceptance criteria, so deletion travels as an explicit
 * `remove` array).
 *
 * @param {{rddRoot: string, projectRoot: string}} context
 * @param {'user'|'project'} layer
 * @param {Record<string, unknown>} entries
 * @param {string[]} [remove]
 * @returns {{written: {path: string, bytes: number, writtenAt: string}, layerView: object, mergedView: object}}
 */
export function applyPresetModelsPatch(context, layer, entries, remove = []) {
  const target = layer === 'user' ? userPresetModelsPath() : projectPresetModelsPath(context)
  const base = readPatchBase(target, layer)
  const normalized = normalizeSubmittedEntries(target, entries, remove)
  const mergedObject = { ...base }
  for (const presetId of remove) delete mergedObject[presetId]
  for (const [presetId, value] of normalized) mergedObject[presetId] = withPreservedUnknownKeys(base[presetId], value)
  const written = writeJsonAtomic(target, mergedObject)
  const after = readPresetModels(context)
  return { written, layerView: layer === 'user' ? after.user : after.project, mergedView: after.merged }
}

/** Absolute target of one layer's file (the `layer` is an enum, never a path). */
export function presetModelsTarget(context, layer) {
  return layer === 'user' ? userPresetModelsPath() : projectPresetModelsPath(context)
}

/**
 * Dry-run judge for the raw editor: identical verdict to the inline patch gate,
 * but over the whole submitted file (acceptance 11 / 14). Never writes.
 * @param {{rddRoot: string, projectRoot: string}} context
 * @param {'user'|'project'} layer
 * @param {string} text the submitted file body
 * @returns {{path: string, ok: boolean, errors: object[], parserMessage: string|null, warnings: string[]}}
 */
export function inspectPresetModelsRaw(context, layer, text) {
  const target = presetModelsTarget(context, layer)
  const inspected = inspectPresetModelsText(text, target, layer)
  return {
    path: target,
    ok: inspected.ok,
    errors: inspected.fieldErrors,
    parserMessage: inspected.parserMessage,
    warnings: inspected.warnings,
  }
}

/** The 422 wording: field-level errors + the absolute path, original untouched. */
function invalidRawMessage(inspected, target) {
  const offenders = inspected.fieldErrors.map((error) => error.path).join('、')
  return `拒绝应用：原文校验未通过（${inspected.fieldErrors.length} 处不合法：${offenders}）。原文件字节不变：${target}`
}

/** BOM-stripped JSON body of a text the inspector has already accepted. */
function acceptedBodyOf(text) {
  return JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.slice(1) : text)
}

/**
 * Apply one layer's WHOLE file from the raw editor (the second write face over
 * the same two files).
 *
 * Fully synchronous sequence — read → baseline gate → parse gate → atomic write
 * → reread — so two requests in this process can never interleave:
 *
 *   1. baseline gate: the disk text's SHA-256 must equal the hash the editor
 *      loaded (`null` ⇔ the file did not exist). A mismatch is a `409`
 *      `stale-baseline` (someone saved inline or from another tab meanwhile) and
 *      nothing is written — the whole-file replacement must never silently
 *      discard another writer's change (acceptance 13);
 *   2. parse gate: the same `inspectPresetModelsText` verdict the dry-run shows;
 *      any error rejects with `422 invalid-raw` and the original bytes stay;
 *   3. write: the PARSED object goes through `writeJsonAtomic`, so the file keeps
 *      the shared format (2-space indent + trailing newline) and key order /
 *      unknown keys / unknown preset ids survive exactly as submitted;
 *   4. reread: the response carries the post-write layer + merged views.
 *
 * @param {{rddRoot: string, projectRoot: string}} context
 * @param {'user'|'project'} layer
 * @param {string} text the submitted file body
 * @param {string|null} baseline SHA-256 of the disk text at load time (`null` when absent)
 * @returns {{written: {path: string, bytes: number, writtenAt: string}, warnings: string[], layerView: object, mergedView: object}}
 */
export function applyPresetModelsRaw(context, layer, text, baseline) {
  const target = presetModelsTarget(context, layer)
  const read = readText(target)
  if (read.error !== null) throw new Error(`cannot read the file (${read.error})`)
  const stale = read.text === null ? baseline !== null : baseline === null || sha256Text(read.text) !== baseline
  if (stale) throw new PresetModelsPatchError('stale-baseline', STALE_BASELINE_MESSAGE, target)
  const inspected = inspectPresetModelsText(text, target, layer)
  if (!inspected.ok) {
    throw new PresetModelsPatchError('invalid-raw', invalidRawMessage(inspected, target), target, inspected.fieldErrors)
  }
  const written = writeJsonAtomic(target, acceptedBodyOf(text))
  const after = readPresetModels(context)
  return {
    written,
    warnings: inspected.warnings,
    layerView: layer === 'user' ? after.user : after.project,
    mergedView: after.merged,
  }
}
