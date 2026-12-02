// User-level "managed projects" list (MRU) — the dashboard's only cross-project state.
//
// The list lives under the user-level root (~/.rdd/dashboard/projects.json), so the
// dashboard never writes into any managed project's .rdd/. Reads happen on every
// request (no cache layer, same as every other reader); writes use the atomic
// tmp + rename sequence already proven by the config writers. Failures never throw:
// the list is an auxiliary record, so a broken or unwritable file degrades to []
// plus a visible note instead of failing a switch.
import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'

/** File shape version — a bump means the shape changed and must fail loud. */
export const PROJECT_LIST_SCHEMA = 'rdd-dashboard-projects/1'

/** Maximum entries kept; the least recently used entry is evicted silently. */
export const PROJECT_LIST_CAP = 50

/**
 * Resolve the user-level root (the place user-scoped engine state lives).
 * `RDD_USER_ROOT` is the escape hatch for redirected/roaming profiles, the twin
 * of `RDD_ENGINE_HOME`; the default is `~/.rdd`.
 * @param {{env?: Record<string, string|undefined>, home?: string}} [options]
 * @returns {string}
 */
export function resolveUserRoot(options = {}) {
  const env = options.env ?? process.env
  const home = options.home ?? homedir()
  const override = (env.RDD_USER_ROOT ?? '').trim()
  if (override !== '') return resolve(override)
  return join(home, '.rdd')
}

/** The managed-project list file inside a user-level root. */
export function projectListPath(userRoot) {
  return join(userRoot, 'dashboard', 'projects.json')
}

/** A non-empty timestamp string (ISO-8601 UTC by convention). */
function isStamp(value) {
  return typeof value === 'string' && value.trim() !== ''
}

/** Normalize one stored entry; malformed rows are dropped, never guessed. */
function normalizeEntry(raw) {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) return null
  const projectRoot = typeof raw.projectRoot === 'string' ? raw.projectRoot.trim() : ''
  if (projectRoot === '') return null
  const addedAt = isStamp(raw.addedAt) ? raw.addedAt : ''
  const lastUsedAt = isStamp(raw.lastUsedAt) ? raw.lastUsedAt : addedAt
  if (lastUsedAt === '') return null
  return { projectRoot: resolve(projectRoot), addedAt: addedAt === '' ? lastUsedAt : addedAt, lastUsedAt }
}

/**
 * Read the list (every call hits disk — callers are per-request).
 * Missing file -> [] with no error; corrupt/unreadable -> [] plus the reason so
 * the view can render the visible degradation note.
 * @param {string} userRoot
 * @returns {{projects: object[], error: string|null, path: string}}
 */
export function readProjectList(userRoot) {
  const filePath = projectListPath(userRoot)
  let text
  try {
    text = readFileSync(filePath, 'utf8')
  } catch (error) {
    if (error.code === 'ENOENT') return { projects: [], error: null, path: filePath }
    return { projects: [], error: error.message, path: filePath }
  }
  if (text.charCodeAt(0) === 0xfeff) text = text.slice(1)
  let parsed
  try {
    parsed = JSON.parse(text)
  } catch (error) {
    return { projects: [], error: `JSON 解析失败：${error.message}`, path: filePath }
  }
  if (parsed === null || typeof parsed !== 'object' || !Array.isArray(parsed.projects)) {
    return { projects: [], error: '清单形状非法（缺少 projects 数组）', path: filePath }
  }
  const projects = []
  for (const raw of parsed.projects) {
    const entry = normalizeEntry(raw)
    if (entry !== null) projects.push(entry)
  }
  return { projects, error: null, path: filePath }
}

/** Dedupe key: case-insensitive on win32 (drive letters/casing vary by dialog). */
function projectKey(projectRoot) {
  const resolved = resolve(projectRoot)
  return process.platform === 'win32' ? resolved.toLowerCase() : resolved
}

/** Most recently used first; equal stamps keep their incoming order. */
function sortEntries(entries) {
  return entries
    .map((entry, index) => ({ entry, index }))
    .sort(
      (left, right) =>
        right.entry.lastUsedAt.localeCompare(left.entry.lastUsedAt) || left.index - right.index
    )
    .map((row) => row.entry)
}

/** Atomic write: temp file in the same directory, then rename over the target. */
function writeListAtomic(filePath, projects) {
  const payload = `${JSON.stringify({ $schema: PROJECT_LIST_SCHEMA, projects }, null, 2)}\n`
  const tmpPath = `${filePath}.${process.pid}.${Date.now()}.tmp`
  try {
    mkdirSync(dirname(filePath), { recursive: true })
    writeFileSync(tmpPath, payload, 'utf8')
    renameSync(tmpPath, filePath)
    return { ok: true, path: filePath, bytes: Buffer.byteLength(payload, 'utf8') }
  } catch (error) {
    try {
      rmSync(tmpPath, { force: true })
    } catch {
      /* the temp file may not exist; the original file is untouched either way */
    }
    return { ok: false, error: error.message, path: filePath }
  }
}

/**
 * Build the list store injected into the holder.
 * `list()` never throws; `touch()` never throws and reports its failure so the
 * holder can warn on stderr without failing the switch (CTO decision 19).
 * @param {{userRoot?: string, now?: () => string}} [options]
 */
export function createProjectStore(options = {}) {
  const userRoot = options.userRoot ?? resolveUserRoot()
  const now = typeof options.now === 'function' ? options.now : () => new Date().toISOString()
  return {
    userRoot,
    listPath: projectListPath(userRoot),
    list() {
      return readProjectList(userRoot)
    },
    touch(projectRoot) {
      const root = typeof projectRoot === 'string' ? projectRoot.trim() : ''
      if (root === '') return { ok: false, error: '项目根为空', path: projectListPath(userRoot) }
      const resolved = resolve(root)
      const key = projectKey(resolved)
      const read = readProjectList(userRoot)
      const stamp = now()
      const previous = read.projects.find((entry) => projectKey(entry.projectRoot) === key)
      const others = read.projects.filter((entry) => projectKey(entry.projectRoot) !== key)
      const entry = { projectRoot: resolved, addedAt: previous?.addedAt ?? stamp, lastUsedAt: stamp }
      const next = sortEntries([entry, ...others]).slice(0, PROJECT_LIST_CAP)
      const written = writeListAtomic(projectListPath(userRoot), next)
      if (written.ok === true) return { ok: true, path: written.path, count: next.length }
      process.stderr.write(
        `[ops-dashboard] 已纳管清单写入失败（${written.path}）：${written.error}；切换本身不受影响。\n`
      )
      return { ok: false, error: written.error, path: written.path }
    },
  }
}