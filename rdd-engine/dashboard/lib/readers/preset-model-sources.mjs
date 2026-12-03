/**
 * Read-only candidate sources for the preset default-model enum controls.
 *
 * The「枚举 + 自定义」controls list provider / model ids harvested from the static
 * configuration files of the agent tools installed on this machine:
 *
 *   DSH          $DSH_HOME/profiles/web/cordis.patch.yml   (profile patch layer)
 *   OpenCode     ($XDG_CONFIG_HOME → ~/.config)/opencode/opencode.jsonc
 *   Claude Code  ($CLAUDE_CONFIG_DIR → ~/.claude)/settings.json
 *
 * Two invariants shape this module:
 *
 *   1. WHITELIST PROJECTION. These files also carry secrets (`apiKey`,
 *      `ANTHROPIC_AUTH_TOKEN`, mcp `Authorization`). The readers therefore
 *      extract ONLY provider / model ids plus a bounded display name; the full
 *      document never leaves this module, and every failure is reported as a
 *      category (`parse-error`, `unsupported-yaml`, `file-too-large`, …) or an
 *      OS error code — never with file content.
 *   2. READ-ONLY. There is no write path for these files anywhere in the
 *      dashboard; the paths below only ever serve reads.
 *
 * Each source is read independently and degrades to one of four statuses that
 * never impersonate each other: `ok` (read + parsed, at least one provider),
 * `empty` (file exists and parses, no candidates), `missing` (ENOENT), `error`
 * (unreadable / oversized / unparsable). A broken source never affects another
 * source nor any save: the editor simply falls back to custom input.
 *
 * Symmetry with the single source: the DSH home is resolved in the same order as
 * `resolveDshHome` (a non-empty `DSH_HOME`, else `~/.dsh`), and the dashboard
 * reads the `web` profile — the one the Web GUI launch uses.
 */
import { readFileSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'

import { parseJson, parseJsonc } from '../io.mjs'
import { PRESET_CUSTOM_SENTINEL } from '../preset-models.mjs'
import { parseYamlSubset } from '../yaml-subset.mjs'

/** Per-source byte ceiling — the synchronous-read equivalent of a timeout. */
export const MAX_SOURCE_BYTES = 1024 * 1024

/** The DSH profile the dashboard launch path uses. */
export const DSH_PROFILE = 'web'

/** Display labels, in the order the groups render. */
export const SOURCE_DEFS = [
  { key: 'dsh', label: 'DSH' },
  { key: 'opencode', label: 'OpenCode' },
  { key: 'claude', label: 'Claude Code' },
]

/** The inferred llm-pi-ai route id used for Claude Code candidates. */
export const CLAUDE_PROVIDER = 'anthropic'

/** The DSH `empty` explanation (the patch layer holds no candidate routes). */
export const DSH_EMPTY_NOTE = 'patch 层为空，内置路由（如 deepseek-official）未列出'

/** Longest display name kept from a source file (single line, bounded). */
const MAX_DISPLAY_NAME = 80

/** Expand a leading `~/` (the DSH settings files accept the same shorthand). */
function expandHome(value) {
  if (!value.startsWith('~/') && !value.startsWith('~\\')) return value
  return join(homedir(), value.slice(2))
}

/** DSH home: non-empty `DSH_HOME` (trimmed, `~/` expanded) else `~/.dsh`. */
export function dshHome() {
  const configured = process.env.DSH_HOME
  if (typeof configured === 'string' && configured.trim() !== '') return expandHome(configured.trim())
  return join(homedir(), '.dsh')
}

/** Absolute path of the DSH profile patch layer this dashboard reads. */
export function dshPatchPath() {
  return join(dshHome(), 'profiles', DSH_PROFILE, 'cordis.patch.yml')
}

/** Absolute path of the OpenCode config (JSONC). */
export function openCodePath() {
  const configured = process.env.XDG_CONFIG_HOME
  const base = typeof configured === 'string' && configured.trim() !== '' ? expandHome(configured.trim()) : join(homedir(), '.config')
  return join(base, 'opencode', 'opencode.jsonc')
}

/** Absolute path of the Claude Code settings file. */
export function claudeSettingsPath() {
  const configured = process.env.CLAUDE_CONFIG_DIR
  const base = typeof configured === 'string' && configured.trim() !== '' ? expandHome(configured.trim()) : join(homedir(), '.claude')
  return join(base, 'settings.json')
}

/** Absolute path of one source, by key. */
export function sourcePathOf(key) {
  if (key === 'dsh') return dshPatchPath()
  if (key === 'opencode') return openCodePath()
  return claudeSettingsPath()
}

/** A plain object (not null, not an array). */
function isRecord(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

/** A usable candidate id: non-empty after trim, and not the client sentinel. */
function candidateId(value) {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  if (trimmed === '' || trimmed === PRESET_CUSTOM_SENTINEL) return null
  return trimmed
}

/** A display name: non-empty, single line, at most 80 characters; else null. */
function displayName(value) {
  if (typeof value !== 'string') return null
  const trimmed = value.trim()
  if (trimmed === '' || trimmed.length > MAX_DISPLAY_NAME || /[\r\n]/.test(trimmed)) return null
  return trimmed
}

/**
 * Read one source file with the byte ceiling.
 * @returns {{status: 'missing'|'error'|'read', text?: string, reason?: string}}
 */
function readSourceFile(path) {
  try {
    const stat = statSync(path)
    if (!stat.isFile()) return { status: 'error', reason: 'not-a-file' }
    if (stat.size > MAX_SOURCE_BYTES) return { status: 'error', reason: 'file-too-large' }
  } catch (error) {
    if (error.code === 'ENOENT') return { status: 'missing' }
    return { status: 'error', reason: error.code || 'read-error' }
  }
  try {
    const raw = readFileSync(path, 'utf8')
    return { status: 'read', text: raw.charCodeAt(0) === 0xfeff ? raw.slice(1) : raw }
  } catch (error) {
    return { status: 'error', reason: error.code || 'read-error' }
  }
}

/** One empty/error/missing source record (all four states share this shape). */
function sourceState(key, path, status, extra = {}) {
  return {
    key,
    label: SOURCE_DEFS.find((definition) => definition.key === key).label,
    path,
    status,
    providers: [],
    note: '',
    reason: null,
    ...extra,
  }
}

/** Add one model id to a provider's ordered model map (first sighting wins). */
function addModel(models, id, name) {
  if (id === null || models.has(id)) return
  models.set(id, name === null ? null : name)
}

/** Turn `Map<providerId, Map<modelId, name>>` into the wire providers array. */
function providersOf(map) {
  return [...map.entries()].map(([id, models]) => ({
    id,
    models: [...models.entries()].map(([modelId, name]) => ({ id: modelId, name })),
  }))
}

/** A map slot for one provider id. */
function slotOf(providers, id) {
  if (!providers.has(id)) providers.set(id, new Map())
  return providers.get(id)
}

/**
 * The `llm-pi-ai` entry: `config.providers.<id>.models[]`, display name from
 * `displayName` / `name`. A later entry for the same provider replaces it whole
 * (the DSH profile layer applies patches in document order).
 */
function mergePiAi(providers, config) {
  if (!isRecord(config) || !isRecord(config.providers)) return
  for (const [rawId, definition] of Object.entries(config.providers)) {
    const id = candidateId(rawId)
    if (id === null) continue
    const models = new Map()
    const definitions = isRecord(definition) && Array.isArray(definition.models) ? definition.models : []
    for (const item of definitions) {
      const modelId = candidateId(isRecord(item) ? item.id : item)
      if (modelId === null) continue
      const name = isRecord(item) ? displayName(item.displayName) ?? displayName(item.name) : null
      addModel(models, modelId, name)
    }
    providers.set(id, models)
  }
}

/**
 * The `llm-deepseek` entry: the route id comes from `config.provider` when set,
 * otherwise the built-in `deepseek-official`; models come from `config.models[]`.
 */
function mergeDeepSeek(providers, config) {
  if (!isRecord(config)) return
  const id = candidateId(config.provider) ?? 'deepseek-official'
  const models = new Map()
  for (const item of Array.isArray(config.models) ? config.models : []) {
    const modelId = candidateId(isRecord(item) ? item.id : item)
    if (modelId === null) continue
    addModel(models, modelId, isRecord(item) ? displayName(item.name) : null)
  }
  providers.set(id, models)
}

/** Harvest provider / model candidates from the DSH loader patch entries. */
function collectDshProviders(entries) {
  const providers = new Map()
  for (const entry of entries) {
    if (!isRecord(entry)) continue
    if (entry.disabled === true) continue
    if (entry.id === 'llm-pi-ai') mergePiAi(providers, entry.config)
    else if (entry.id === 'llm-deepseek') mergeDeepSeek(providers, entry.config)
  }
  return providers
}

/** DSH source adapter. */
function readDshSource() {
  const path = dshPatchPath()
  const file = readSourceFile(path)
  if (file.status === 'missing') return sourceState('dsh', path, 'missing')
  if (file.status === 'error') return sourceState('dsh', path, 'error', { reason: file.reason })
  const parsed = parseYamlSubset(file.text)
  if (parsed.problem !== null) {
    const reason = parsed.problem.code === 'unsupported-yaml' ? 'unsupported-yaml' : 'parse-error'
    return sourceState('dsh', path, 'error', { reason })
  }
  if (!Array.isArray(parsed.value)) return sourceState('dsh', path, 'error', { reason: 'parse-error' })
  const providers = collectDshProviders(parsed.value)
  if (providers.size === 0) return sourceState('dsh', path, 'empty', { note: DSH_EMPTY_NOTE })
  return sourceState('dsh', path, 'ok', { providers: providersOf(providers) })
}

/** OpenCode source adapter (JSONC; only `provider.<id>.models.<modelId>`). */
function readOpenCodeSource() {
  const path = openCodePath()
  const file = readSourceFile(path)
  if (file.status === 'missing') return sourceState('opencode', path, 'missing')
  if (file.status === 'error') return sourceState('opencode', path, 'error', { reason: file.reason })
  const parsed = parseJsonc(file.text)
  if (parsed.error !== null) return sourceState('opencode', path, 'error', { reason: 'parse-error' })
  if (!isRecord(parsed.value)) return sourceState('opencode', path, 'error', { reason: 'parse-error' })
  const providerDefs = parsed.value.provider
  if (providerDefs === undefined) return sourceState('opencode', path, 'empty')
  if (!isRecord(providerDefs)) return sourceState('opencode', path, 'error', { reason: 'parse-error' })
  const providers = new Map()
  for (const [rawId, definition] of Object.entries(providerDefs)) {
    const id = candidateId(rawId)
    if (id === null) continue
    const models = new Map()
    const modelDefs = isRecord(definition) && isRecord(definition.models) ? definition.models : {}
    for (const [rawModelId, modelDefinition] of Object.entries(modelDefs)) {
      const modelId = candidateId(rawModelId)
      if (modelId === null) continue
      addModel(models, modelId, isRecord(modelDefinition) ? displayName(modelDefinition.name) : null)
    }
    providers.set(id, models)
  }
  if (providers.size === 0) return sourceState('opencode', path, 'empty')
  return sourceState('opencode', path, 'ok', { providers: providersOf(providers) })
}

/** The three Claude Code env keys, with their tier labels. */
const CLAUDE_MODEL_KEYS = [
  ['ANTHROPIC_DEFAULT_HAIKU_MODEL', 'Haiku'],
  ['ANTHROPIC_DEFAULT_SONNET_MODEL', 'Sonnet'],
  ['ANTHROPIC_DEFAULT_OPUS_MODEL', 'Opus'],
]

/** Claude Code source adapter (only the three default-model env keys). */
function readClaudeCodeSource() {
  const path = claudeSettingsPath()
  const file = readSourceFile(path)
  if (file.status === 'missing') return sourceState('claude', path, 'missing')
  if (file.status === 'error') return sourceState('claude', path, 'error', { reason: file.reason })
  const parsed = parseJson(file.text)
  if (parsed.error !== null) return sourceState('claude', path, 'error', { reason: 'parse-error' })
  if (!isRecord(parsed.value)) return sourceState('claude', path, 'error', { reason: 'parse-error' })
  const env = parsed.value.env
  if (!isRecord(env)) return sourceState('claude', path, 'empty')
  const models = new Map()
  for (const [key, tier] of CLAUDE_MODEL_KEYS) {
    const modelId = candidateId(env[key])
    if (modelId !== null) addModel(models, modelId, tier)
  }
  if (models.size === 0) return sourceState('claude', path, 'empty')
  return sourceState('claude', path, 'ok', { providers: providersOf(new Map([[CLAUDE_PROVIDER, models]])) })
}

/** Merge the per-source providers into the cross-source candidate view. */
function mergeProviders(sources) {
  const merged = new Map()
  for (const source of sources) {
    if (source.status !== 'ok') continue
    for (const provider of source.providers) {
      if (!merged.has(provider.id)) merged.set(provider.id, { id: provider.id, sources: [], models: new Map() })
      const slot = merged.get(provider.id)
      if (!slot.sources.includes(source.key)) slot.sources.push(source.key)
      for (const model of provider.models) addModel(slot.models, model.id, model.name)
    }
  }
  return [...merged.values()].map((slot) => {
    const inferredProvider = slot.sources.length === 1 && slot.sources[0] === 'claude'
    return {
      id: slot.id,
      sources: [...slot.sources],
      nonDsh: slot.sources.some((key) => key !== 'dsh'),
      inferredProvider,
      models: [...slot.models.entries()].map(([id, name]) => ({ id, name })),
    }
  })
}

/**
 * Read every candidate source fresh (no cache, no writes) and build both views:
 * the per-source status list and the merged provider list the editor enum uses.
 * @returns {{
 *   sources: {key: string, label: string, path: string, status: 'ok'|'empty'|'missing'|'error',
 *             providers: {id: string, models: {id: string, name: string|null}[]}[], note: string, reason: string|null}[],
 *   providers: {id: string, sources: string[], nonDsh: boolean, inferredProvider: boolean,
 *               models: {id: string, name: string|null}[]}[],
 *   note: string,
 * }}
 */
export function readPresetModelCandidates() {
  const sources = [readDshSource(), readOpenCodeSource(), readClaudeCodeSource()]
  return {
    sources,
    providers: mergeProviders(sources),
    note: '只读投影：仅提取 provider / model id 与展示名；任何密钥字段都不进入本页、接口响应或日志。',
  }
}
