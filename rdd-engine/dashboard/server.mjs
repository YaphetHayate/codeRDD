#!/usr/bin/env node
// RDD operations dashboard — zero-dependency local read-only service.
//
// One command starts it (rdd-engine/dashboard/dashboard.cmd → this file), every
// request re-reads .rdd/ from disk with no cache layer (AC 4), and each page is
// rendered server-side so the numbers are present in the served HTML even
// without JavaScript. /api/* exposes the same data as the CTO-contracted
// envelope {domain, available, meta, data}.
import { createServer } from 'node:http'
import { readFile } from 'node:fs/promises'
import { basename, extname, join, normalize, resolve, sep } from 'node:path'
import { fileURLToPath } from 'node:url'

import { resolveDataRoot } from './lib/paths.mjs'
import { createDataRootHolder } from './lib/data-root.mjs'
import { createProjectStore, PROJECT_LIST_CAP, resolveUserRoot } from './lib/project-list.mjs'
import { pickDirectory } from './lib/native-dialog.mjs'
import { readAllDomains, buildOverview, navCounts, DOMAIN_DEFS } from './lib/overview.mjs'
import { readArchiveDetail } from './lib/readers/archives.mjs'
import { buildProjectsEnvelope, readProjects } from './lib/readers/projects.mjs'
import { DeletePairRejected, deletePair } from './lib/readers/exploration.mjs'
import {
  crossModuleImpact,
  ENGINE_VERSION,
  loadEffectiveSearchConfig,
  mergeSearchConfigPatch,
  mergeUxAgents,
  readUx,
  validateSearchConfigPatch,
  validateUxAgents,
  writeSearchConfigAtomic,
  writeUxSubagentsAtomic,
  computeVectorReadiness,
  uxSubagentsPath,
} from './lib/readers/config.mjs'
import { makeEnvelope, readJson } from './lib/io.mjs'
import { PresetModelsPatchError, applyPresetModelsPatch, applyPresetModelsRaw, inspectPresetModelsRaw } from './lib/readers/preset-models.mjs'
import { runUxSync } from './lib/ux-sync.mjs'
import { renderHomePage } from './lib/views/home.mjs'
import { renderOverview } from './lib/views/overview.mjs'
import { renderRequirementsPage, renderRequirementDetail } from './lib/views/requirements.mjs'
import { renderExplorationPage } from './lib/views/exploration.mjs'
import { renderHitRatePage } from './lib/views/hit-rate.mjs'
import { renderQualityPage } from './lib/views/quality.mjs'
import { renderTesting } from './lib/views/testing.mjs'
import { renderTipsPage } from './lib/views/tips.mjs'
import { renderGoalTreesPage } from './lib/views/goal-trees.mjs'
import { renderConfigPage } from './lib/views/config.mjs'

const DEFAULT_PORT = 8787
const HOST = '127.0.0.1'
const STATIC_ROOT = normalize(fileURLToPath(new URL('./static/', import.meta.url))).replace(/[\\/]+$/, '')
const MIME_TYPES = {
  '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.html': 'text/html; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.json': 'application/json; charset=utf-8',
  '.ico': 'image/x-icon',
}

/** Parse "-Port <n>" / "--port <n>" / "--port=<n>" (default 8787). */
function parsePort(argv) {
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index]
    const inline = /^--?(?:port|p)=(\d+)$/i.exec(arg)
    if (inline !== null) return Number(inline[1])
    if (/^--?(?:port|p)$/i.test(arg) && argv[index + 1] !== undefined) {
      const value = Number(argv[index + 1])
      if (Number.isInteger(value) && value > 0 && value < 65536) return value
      throw new Error(`端口参数无效：${argv[index + 1]}（应为 1-65535 的整数）`)
    }
  }
  return DEFAULT_PORT
}

/** Send a response with the dashboard's no-store policy. */
function send(res, status, contentType, body) {
  res.writeHead(status, {
    'Content-Type': contentType,
    'Cache-Control': 'no-store, must-revalidate',
    'X-Content-Type-Options': 'nosniff',
  })
  res.end(body)
}

/** JSON response (API face). */
function sendJson(res, status, payload) {
  send(res, status, 'application/json; charset=utf-8', `${JSON.stringify(payload, null, 2)}\n`)
}

/** Largest accepted request body — switch payloads are one path, bytes at most. */
const MAX_BODY_BYTES = 8192

/** Read one request body as a UTF-8 string (oversized bodies reject). */
function readRequestBody(req) {
  return new Promise((resolveBody, rejectBody) => {
    const chunks = []
    let size = 0
    req.on('data', (chunk) => {
      size += chunk.length
      if (size > MAX_BODY_BYTES) {
        rejectBody(new Error('请求体超过大小上限'))
        req.removeAllListeners('data')
        return
      }
      chunks.push(chunk)
    })
    req.on('end', () => resolveBody(Buffer.concat(chunks).toString('utf8')))
    req.on('error', rejectBody)
  })
}

/** Parse the request body as a JSON object (null when absent or malformed). */
async function parseJsonBody(req) {
  const raw = await readRequestBody(req)
  if (raw.trim() === '') return null
  try {
    const parsed = JSON.parse(raw)
    return parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null
  } catch {
    return null
  }
}

/** POST /api/project/pick — spawn the native directory dialog (control plane). */
async function handleProjectPick(res) {
  const outcome = await pickDirectory()
  if (outcome.status === 'picked') return sendJson(res, 200, { ok: true, path: outcome.path })
  if (outcome.status === 'canceled') return sendJson(res, 200, { ok: false, code: 'canceled' })
  return sendJson(res, 200, { ok: false, code: outcome.code, message: outcome.message })
}

/** A plain JSON object (not null, not an array). */
function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

/** POST /api/project/switch — validate + atomically swap the current root. */
async function handleProjectSwitch(req, res, holder) {  const payload = await parseJsonBody(req)
  if (payload === null || typeof payload.path !== 'string') {
    return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: '请求体必须是 JSON 对象：{"path": "<RDD 项目目录>"}。' })
  }
  const previousRoot = holder.getCurrent().projectRoot
  const result = holder.switchTo(payload.path)
  if (result.ok !== true) {
    const tail = result.code === 'no-rdd-dir' ? `数据根保持 ${previousRoot} 不变，可重新选择。` : '数据根保持不变。'
    return sendJson(res, 422, { ok: false, code: result.code, message: `拒绝切换：${result.message}${tail}` })
  }
  return sendJson(res, 200, { ok: true, projectRoot: result.projectRoot, previousRoot })
}

/** Shape gate (design §5.3 400 list) — the rejection message, or null when fine. */
function configShapeProblem(payload) {
  if (payload === null) return '请求体必须是 JSON 对象：{"config": {...}}。'
  const config = payload.config
  if (config === undefined) return '缺少 config 键：请求体必须是 {"config": {...}}。'
  if (!isPlainObject(config)) return 'config 必须是 JSON 对象：{"config": {...}}。'
  if (config.recallers !== undefined && !isPlainObject(config.recallers)) return 'config.recallers 必须是 JSON 对象（含 lexical/vector 两节）。'
  if (config.recallers !== undefined && config.recallers.lexical !== undefined && !isPlainObject(config.recallers.lexical)) return 'config.recallers.lexical 必须是 JSON 对象。'
  if (config.recallers !== undefined && config.recallers.vector !== undefined && !isPlainObject(config.recallers.vector)) return 'config.recallers.vector 必须是 JSON 对象。'
  return null
}

/** Unknown-field + predicate gates (design §5.3) → the 422 body, or null when fine. */
function searchConfigRejectBody(config) {
  const { unknownFields, fieldErrors } = validateSearchConfigPatch(config)
  if (unknownFields.length > 0) {
    return {
      ok: false,
      code: 'unknown-field',
      message: `拒绝保存：存在未知字段（拼错即拒，不静默忽略）：${unknownFields.join('、')}。原文件保持不变。`,
      fieldErrors: unknownFields.map((path) => ({ path, reason: '未知字段（不在 14 字段集内）' })),
    }
  }
  if (fieldErrors.length > 0) {
    return {
      ok: false,
      code: 'invalid-field',
      message: `拒绝保存：${fieldErrors.length} 个字段值不合法（${fieldErrors.map((error) => error.path).join('、')}）。原文件保持不变。`,
      fieldErrors,
    }
  }
  return null
}

/** POST /api/config/search-config — validate + atomically save the L2 tuning file. */
async function handleConfigSave(req, res, holder) {
  let payload
  try {
    payload = await parseJsonBody(req)
  } catch {
    // The switch endpoint lets this land in the 500 catch-all (historic); this
    // endpoint maps it to 413 itself (design §5.2 / R10).
    return sendJson(res, 413, { ok: false, code: 'payload-too-large', message: '请求体超过大小上限（8192 字节）。' })
  }
  const shapeProblem = configShapeProblem(payload)
  if (shapeProblem !== null) {
    return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: shapeProblem })
  }
  const config = payload.config
  const rejectBody = searchConfigRejectBody(config)
  if (rejectBody !== null) return sendJson(res, 422, rejectBody)
  const context = holder.getCurrent()
  const effective = loadEffectiveSearchConfig(context)
  const merged = mergeSearchConfigPatch(effective, config)
  const impact = crossModuleImpact(effective, config)
  let written
  try {
    written = writeSearchConfigAtomic(context, merged)
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    return sendJson(res, 500, { ok: false, code: 'write-failed', message: `写入失败：${message}；原文件保持不变。` })
  }
  return sendJson(res, 200, {
    ok: true,
    code: 'saved',
    path: written.path,
    bytes: written.bytes,
    writtenAt: written.writtenAt,
    effective: merged,
    vectorReadiness: computeVectorReadiness(merged),
    ...(impact !== null ? { impact } : {}),
  })
}

/** Shape gate (r2 §5.3 ②) — the rejection message, or null when fine. */
function uxShapeProblem(payload) {
  if (payload === null) return '请求体必须是 JSON 对象：{"agents": [...]}。'
  if (payload.agents === undefined) return '缺少 agents 键：请求体必须是 {"agents": [...]}。'
  if (!Array.isArray(payload.agents)) return 'agents 必须是 JSON 数组：{"agents": [...]}。'
  if (!payload.agents.every((entry) => isPlainObject(entry))) return 'agents 的每个条目必须是 JSON 对象（name/model/temperature/capability/note 五键）。'
  return null
}

/** Unknown-key + predicate + count gates (r2 §5.3 ③④) → the 422 body, or null. */
function uxGateProblem(payload) {
  const { unknownFields, fieldErrors, countError } = validateUxAgents(payload)
  if (unknownFields.length > 0) {
    return {
      status: 422,
      body: {
        ok: false,
        code: 'unknown-field',
        message: `拒绝保存：存在越界键（拼错即拒，不静默忽略）：${unknownFields.join('、')}。原文件保持不变。`,
        fieldErrors: unknownFields.map((path) => ({ path, reason: '越界键（agents 条目只允许 name/model/temperature/capability/note 五键，顶层只允许 agents）' })),
      },
    }
  }
  if (fieldErrors.length > 0) {
    return {
      status: 422,
      body: {
        ok: false,
        code: 'invalid-field',
        message: `拒绝保存：${fieldErrors.length} 个字段值不合法（${fieldErrors.map((error) => error.path).join('、')}）。原文件保持不变。`,
        fieldErrors,
      },
    }
  }
  if (countError !== null) {
    return { status: 422, body: { ok: false, code: 'agent-count', message: countError } }
  }
  return null
}

/** Step ⑤⑥: merge over the original file + atomic write; throws upstream. */
function uxWrite(context, agents) {
  const original = readJson(uxSubagentsPath(context))
  const merged = mergeUxAgents(isPlainObject(original.value) ? original.value : null, agents)
  return { merged, written: writeUxSubagentsAtomic(context, merged) }
}

/** POST /api/config/ux-subagents — validate → atomic write → spawn sync → reread (r2 §5.3). */
async function handleUxSave(req, res, holder) {
  let payload
  try {
    payload = await parseJsonBody(req)
  } catch {
    return sendJson(res, 413, { ok: false, code: 'payload-too-large', message: '请求体超过大小上限（8192 字节）。' })
  }
  const shapeProblem = uxShapeProblem(payload)
  if (shapeProblem !== null) {
    return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: shapeProblem })
  }
  const gate = uxGateProblem(payload)
  if (gate !== null) return sendJson(res, gate.status, gate.body)
  const context = holder.getCurrent()
  let outcome
  try {
    outcome = uxWrite(context, payload.agents)
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error)
    return sendJson(res, 500, { ok: false, code: 'write-failed', message: `写入失败：${message}；原文件保持不变。` })
  }
  const sync = await runUxSync(context)
  const reread = readUx(context)
  return sendJson(res, 200, {
    ok: true,
    code: 'saved',
    path: outcome.written.path,
    bytes: outcome.written.bytes,
    writtenAt: outcome.written.writtenAt,
    agents: reread.agents,
    sync,
    syncStatusAfter: reread.syncStatus,
  })
}

/** POST /api/config/ux-subagents/sync — run the script only, never rewrites the file. */
async function handleUxSyncOnly(res, holder) {
  const context = holder.getCurrent()
  const sync = await runUxSync(context)
  const reread = readUx(context)
  return sendJson(res, 200, { ok: true, code: 'synced', sync, syncStatusAfter: reread.syncStatus })
}

/**
 * The machine-readable form of an absolute path for JSON responses: forward
 * slashes. Windows accepts them everywhere, and they survive JSON encoding
 * verbatim (a native path arrives as `C:\\\\…` once escaped), so a raw response
 * body still carries the absolute path the operator can paste into a shell.
 */
function jsonPath(absolutePath) {
  return typeof absolutePath === 'string' ? absolutePath.replace(/\\/g, '/') : absolutePath
}

/** Shape gate for the preset-models write face — the rejection message, or null. */
function presetModelsShapeProblem(payload) {
  if (payload === null) return '请求体必须是 JSON 对象：{"layer":"user"|"project","entries":{"<presetId>":<路由对象|"default">}}。'
  if (payload.layer !== 'user' && payload.layer !== 'project') return 'layer 必须是 "user" 或 "project"（两层各写各的文件）。'
  if (payload.entries !== undefined && !isPlainObject(payload.entries)) return 'entries 必须是 JSON 对象：{"<presetId>": <路由对象|"default">}（只提交改动过的条目）。'
  const entries = payload.entries === undefined ? {} : payload.entries
  const remove = payload.remove === undefined ? [] : payload.remove
  if (!Array.isArray(remove) || !remove.every((presetId) => typeof presetId === 'string')) return 'remove 必须是预设 id 字符串数组（可选；列出要从本层删除的条目）。'
  const entriesKeys = Object.keys(entries)
  if (entriesKeys.length === 0 && remove.length === 0) return 'entries 与 remove 不能同时为空（没有要写入或删除的条目）。'
  const both = remove.filter((presetId) => Object.prototype.hasOwnProperty.call(entries, presetId))
  if (both.length > 0) return `同一次请求不能既写入又移除同一个预设 id：${[...new Set(both)].join('、')}。`
  return null
}

/**
 * POST /api/config/preset-models — the third configuration write face and the
 * FIRST one that leaves the data root (user level = `~/.rdd/`).
 *
 * Contract: 400 invalid-payload (shape) / 413 payload-too-large /
 * 422 unknown-preset | invalid-field | invalid-file (with the absolute target
 * path, field-level errors where applicable) / 500 write-failed. Every
 * rejection leaves the original file byte-identical (the reader's atomic writer
 * only swaps a fully written tmp file over the target).
 */
async function handlePresetModelsSave(req, res, holder) {
  let payload
  try {
    payload = await parseJsonBody(req)
  } catch {
    return sendJson(res, 413, { ok: false, code: 'payload-too-large', message: '请求体超过大小上限（8192 字节）。' })
  }
  const shapeProblem = presetModelsShapeProblem(payload)
  if (shapeProblem !== null) return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: shapeProblem })
  const context = holder.getCurrent()
  let outcome
  try {
    outcome = applyPresetModelsPatch(context, payload.layer, payload.entries ?? {}, payload.remove ?? [])
  } catch (error) {
    if (error instanceof PresetModelsPatchError) {
      const body = { ok: false, code: error.code, message: error.message, path: jsonPath(error.path) }
      if (error.fieldErrors !== undefined) body.fieldErrors = error.fieldErrors
      return sendJson(res, 422, body)
    }
    const message = error instanceof Error ? error.message : String(error)
    return sendJson(res, 500, {
      ok: false,
      code: 'write-failed',
      message: `写入失败：${message}；原文件保持不变。`,
    })
  }
  return sendJson(res, 200, {
    ok: true,
    code: 'saved',
    layer: payload.layer,
    path: jsonPath(outcome.written.path),
    bytes: outcome.written.bytes,
    writtenAt: outcome.written.writtenAt,
    layerView: outcome.layerView,
    merged: outcome.mergedView,
  })
}

/**
 * Shape gate for the raw-editor write faces — the rejection message, or null.
 * `mode` is 'validate' (dry-run: layer + text) or 'apply' (also a mandatory
 * baseline: a 64-hex SHA-256, or null when the file did not exist).
 */
function presetModelsRawShapeProblem(payload, mode) {
  if (payload === null) return '请求体必须是 JSON 对象：{"layer":"user"|"project","text":"<全文>"}。'
  if (payload.layer !== 'user' && payload.layer !== 'project') return 'layer 必须是 "user" 或 "project"（两层各写各的文件）。'
  if (typeof payload.text !== 'string' || payload.text.trim() === '') return 'text 必须是非空字符串（该层 preset-models.json 全文）。'
  if (mode !== 'apply') return null
  const baseline = payload.baseline
  if (baseline === null) return null
  if (typeof baseline !== 'string' || !/^[0-9a-f]{64}$/.test(baseline)) {
    return 'baseline 必须是 64 位十六进制 SHA-256，或 null（文件不存在时）。'
  }
  return null
}

/** The read-side body of a raw-editor judgement (validate + 422 share it). */
function presetRawVerdictBody(verdict, errors) {
  return {
    ok: true,
    code: verdict.ok ? 'valid' : 'invalid',
    path: jsonPath(verdict.path),
    errors,
    parserMessage: verdict.parserMessage,
    warnings: verdict.warnings,
  }
}

/** Map one raw apply/validate rejection onto the HTTP contract's status. */
function sendPresetRawFailure(res, error) {
  if (error instanceof PresetModelsPatchError) {
    if (error.code === 'stale-baseline') {
      return sendJson(res, 409, { ok: false, code: error.code, message: error.message, path: jsonPath(error.path) })
    }
    const body = { ok: false, code: error.code, message: error.message, path: jsonPath(error.path) }
    if (error.fieldErrors !== undefined) body.errors = error.fieldErrors
    return sendJson(res, 422, body)
  }
  const message = error instanceof Error ? error.message : String(error)
  return sendJson(res, 500, { ok: false, code: 'write-failed', message: `写入失败：${message}；原文件保持不变。` })
}

/**
 * POST /api/config/preset-models/raw/validate — dry-run of the raw editor.
 *
 * 200 carries the verdict either way (`code:'valid'|'invalid'`); nothing is
 * written. Field-level errors name the JSON path (`rdd-dev.provider`), while a
 * JSON syntax error reports the parser's line/column. Warnings (unknown keys /
 * unknown preset ids) never block and are shown before applying (decision 2).
 */
async function handlePresetModelsRawValidate(req, res, holder) {
  let payload
  try {
    payload = await parseJsonBody(req)
  } catch {
    return sendJson(res, 413, { ok: false, code: 'payload-too-large', message: '请求体超过大小上限（8192 字节）。' })
  }
  const shapeProblem = presetModelsRawShapeProblem(payload, 'validate')
  if (shapeProblem !== null) return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: shapeProblem })
  const verdict = inspectPresetModelsRaw(holder.getCurrent(), payload.layer, payload.text)
  return sendJson(res, 200, presetRawVerdictBody(verdict, verdict.errors))
}

/**
 * POST /api/config/preset-models/raw/apply — apply one layer's whole file.
 *
 * 400 invalid-payload / 413 payload-too-large / 409 stale-baseline /
 * 422 invalid-raw (field-level errors + parser message) / 500 write-failed.
 * The 200 body carries the post-write layer + merged views; every rejection
 * leaves the original file byte-identical.
 */
async function handlePresetModelsRawApply(req, res, holder) {
  let payload
  try {
    payload = await parseJsonBody(req)
  } catch {
    return sendJson(res, 413, { ok: false, code: 'payload-too-large', message: '请求体大小超过上限（8192 字节），未写入。' })
  }
  const shapeProblem = presetModelsRawShapeProblem(payload, 'apply')
  if (shapeProblem !== null) return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: shapeProblem })
  let outcome
  try {
    outcome = applyPresetModelsRaw(holder.getCurrent(), payload.layer, payload.text, payload.baseline)
  } catch (error) {
    return sendPresetRawFailure(res, error)
  }
  return sendJson(res, 200, {
    ok: true,
    code: 'applied',
    layer: payload.layer,
    path: jsonPath(outcome.written.path),
    bytes: outcome.written.bytes,
    writtenAt: outcome.written.writtenAt,
    warnings: outcome.warnings,
    layerView: outcome.layerView,
    merged: outcome.mergedView,
  })
}

/**
 * POST /api/exploration/pair/delete — the first data-face write endpoint
 * (artifact-deletion #3): validate the payload shape here, then delegate to
 * deletePair whose consistency sequence maps its own rejections (400/404/422/
 * 500 contract) onto the response.
 */
async function handlePairDelete(req, res, holder) {
  let payload
  try {
    payload = await parseJsonBody(req)
  } catch {
    return sendJson(res, 413, { ok: false, code: 'payload-too-large', message: '请求体超过大小上限（8192 字节）。' })
  }
  if (payload === null || typeof payload.slug !== 'string') {
    return sendJson(res, 400, { ok: false, code: 'invalid-payload', message: '请求体必须是 JSON 对象：{"slug": "<产物对 slug>"}。' })
  }
  let outcome
  try {
    outcome = deletePair(holder.getCurrent(), payload.slug)
  } catch (error) {
    if (error instanceof DeletePairRejected) {
      return sendJson(res, error.status, { ok: false, code: error.code, message: error.message })
    }
    const message = error instanceof Error ? error.message : String(error)
    return sendJson(res, 500, { ok: false, code: 'delete-failed', message: `删除失败：${message}；已回滚，文件与条目保持删除前状态。` })
  }
  return sendJson(res, 200, outcome)
}

/**
 * Read every domain once for this request and build the shared view input.
 * `projects` is the panel-facing list (cheap: no per-project deep reads).
 */
function buildViewInput(context, projects, routeKey) {
  const domains = readAllDomains(context)
  return {
    domains,
    counts: navCounts(domains),
    projectRoot: context.projectRoot,
    generatedAt: new Date().toISOString(),
    route: routeKey,
    projects,
  }
}

/** Static assets under dashboard/static (path traversal rejected). */
async function serveStatic(pathname, res) {
  const relative = normalize(decodeURIComponent(pathname.slice('/static/'.length)))
  const absolute = join(STATIC_ROOT, relative)
  if (!absolute.startsWith(STATIC_ROOT + sep) || relative.includes('..')) {
    send(res, 403, 'text/plain; charset=utf-8', 'forbidden\n')
    return
  }
  try {
    const body = await readFile(absolute)
    send(res, 200, MIME_TYPES[extname(absolute)] ?? 'application/octet-stream', body)
  } catch {
    send(res, 404, 'text/plain; charset=utf-8', 'not found\n')
  }
}

/**
 * HTML page routes.
 * One getCurrent() + one managed-list read per request: every domain and the
 * project panel/ home view of this request read the same root and the same list
 * snapshot (the per-request atomicity invariant is unchanged).
 */
function servePage(pathname, res, holder, query) {
  const context = holder.getCurrent()
  const listed = holder.listProjects()
  const panelProjects = readProjects(listed.projects, { currentRoot: context.projectRoot, detail: false })
  if (pathname === '/testing') {
    const input = buildViewInput(context, panelProjects, 'testing')
    return send(res, 200, 'text/html; charset=utf-8', renderTesting(input, listed, query))
  }
  if (pathname === '/requirements') {
    return send(res, 200, 'text/html; charset=utf-8', renderRequirementsPage(buildViewInput(context, panelProjects, 'requirements')))
  }
  const detailMatch = /^\/requirements\/([^/]+)\/([^/]+)$/.exec(pathname)
  if (detailMatch !== null) {
    const archive = decodeURIComponent(detailMatch[1])
    const taskId = decodeURIComponent(detailMatch[2])
    const input = buildViewInput(context, panelProjects, 'requirements')
    input.detail = readArchiveDetail(context, archive, taskId)
    input.archive = archive
    input.taskId = taskId
    const html = renderRequirementDetail(input)
    return send(res, input.detail.available === false ? 404 : 200, 'text/html; charset=utf-8', html)
  }
  const domainRoutes = {
    '/exploration': renderExplorationPage,
    '/hit-rate': renderHitRatePage,
    '/quality': renderQualityPage,
    '/tips': renderTipsPage,
    '/goal-trees': renderGoalTreesPage,
    '/config': renderConfigPage,
  }
  if (pathname === '/') {
    const input = buildViewInput(context, panelProjects, 'home')
    input.projects = readProjects(listed.projects, { currentRoot: context.projectRoot, detail: true })
    input.projectsError = listed.error
    input.projectsListPath = listed.path
    return send(res, 200, 'text/html; charset=utf-8', renderHomePage(input))
  }
  if (pathname === '/overview') {
    const input = buildViewInput(context, panelProjects, 'overview')
    input.overview = buildOverview(input.domains)
    return send(res, 200, 'text/html; charset=utf-8', renderOverview(input))
  }
  if (pathname in domainRoutes) {
    const key = DOMAIN_DEFS.find((definition) => definition.route === pathname)?.key ?? 'overview'
    return send(res, 200, 'text/html; charset=utf-8', domainRoutes[pathname](buildViewInput(context, panelProjects, key)))
  }
  return send(res, 404, 'text/html; charset=utf-8', renderNotFound(pathname, context, panelProjects))
}

/** 404 page with a route back to the home page. */
function renderNotFound(pathname, context, projects) {
  const input = buildViewInput(context, projects, 'overview')
  input.overview = buildOverview(input.domains)
  input.notice = `<section class="panel"><div class="panel-head"><div class="panel-title">未识别的路由</div></div><div class="panel-body"><p class="prose">未识别的路由 <code>${pathname.replace(/[<>&"]/g, '')}</code>，已回到总览。可用路由：<code>/</code>（项目主页）、<code>/overview</code>（六域总览）、<code>/requirements</code>、<code>/exploration</code>、<code>/hit-rate</code>、<code>/quality</code>、<code>/tips</code>、<code>/goal-trees</code>、<code>/config</code>。</p></div><div class="panel-foot"><a class="btn" href="/">返回主页</a></div></section>`
  return renderOverview(input)
}

/** POST-only endpoints (method guard is shared): path → (req, res, holder) handler. */
const POST_ENDPOINTS = new Map([
  ['/api/project/pick', (req, res) => handleProjectPick(res)],
  ['/api/project/switch', handleProjectSwitch],
  ['/api/config/search-config', handleConfigSave],
  ['/api/config/ux-subagents', handleUxSave],
  ['/api/config/ux-subagents/sync', (req, res, holder) => handleUxSyncOnly(res, holder)],
  ['/api/config/preset-models', handlePresetModelsSave],
  ['/api/config/preset-models/raw/validate', handlePresetModelsRawValidate],
  ['/api/config/preset-models/raw/apply', handlePresetModelsRawApply],
  ['/api/exploration/pair/delete', handlePairDelete],
])

/** API routes — the CTO-contracted envelope per domain, plus control plane. */
function serveApi(pathname, req, res, holder) {
  const postEndpoint = POST_ENDPOINTS.get(pathname)
  if (postEndpoint !== undefined) {
    if (req.method !== 'POST') {
      sendJson(res, 405, { ok: false, code: 'method-not-allowed', message: '该端点只接受 POST。' })
      return
    }
    return postEndpoint(req, res, holder)
  }
  const context = holder.getCurrent()
  if (pathname === '/api/projects') {
    const listed = holder.listProjects()
    const projects = readProjects(listed.projects, { currentRoot: context.projectRoot, detail: true })
    const env = buildProjectsEnvelope(projects, {
      engineVersion: ENGINE_VERSION,
      cap: PROJECT_LIST_CAP,
      listPath: listed.path,
      currentRoot: context.projectRoot,
      error: listed.error,
    })
    return sendJson(res, 200, env)
  }
  if (pathname === '/api/overview') {
    const domains = readAllDomains(context)
    const overview = buildOverview(domains)
    const env = makeEnvelope('overview', 'all P0 domains', [])
    env.available = DOMAIN_DEFS.some((definition) => domains[definition.key].available)
    env.data = {
      cards: overview.cards,
      crossDomain: overview.crossDomain,
      recent: overview.recent,
      fixture: overview.fixture,
      domains: domains,
    }
    return sendJson(res, 200, env)
  }
  const detailMatch = /^\/api\/requirements\/([^/]+)\/([^/]+)$/.exec(pathname)
  if (detailMatch !== null) {
    const env = readArchiveDetail(context, decodeURIComponent(detailMatch[1]), decodeURIComponent(detailMatch[2]))
    return sendJson(res, env.available ? 200 : 404, env)
  }
  const definition = DOMAIN_DEFS.find((entry) => `/api${entry.route}` === pathname)
  if (definition !== undefined) {
    const domains = readAllDomains(context)
    return sendJson(res, 200, domains[definition.key])
  }
  return sendJson(res, 404, { error: 'unknown endpoint', path: pathname })
}

/** Build the request handler bound to a swappable data-root holder. */
function createHandler(holder) {
  return (req, res) => {
    try {
      const sentinel = 'http://127.0.0.1'
      const url = new URL(req.url ?? '/', sentinel)
      const pathname = url.pathname.length > 1 ? url.pathname.replace(/\/+$/, '') : url.pathname
      if (pathname === '/favicon.ico') return send(res, 204, 'image/x-icon', '')
      if (pathname.startsWith('/static/')) {
        serveStatic(url.pathname, res)
        return
      }
      if (pathname.startsWith('/api/')) {
        const outcome = serveApi(pathname, req, res, holder)
        if (outcome instanceof Promise) {
          outcome.catch((error) => {
            const message = error instanceof Error ? error.message : String(error)
            sendJson(res, 500, { ok: false, code: 'internal', message })
          })
        }
        return
      }
      servePage(pathname, res, holder, url.searchParams)
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error)
      const body = `<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><title>取数失败</title></head><body><h1>该数据域取数失败（HTTP 500）</h1><p>其余数据域不受影响。请刷新重试；若持续失败，检查 .rdd/ 数据文件是否可读。</p><pre>${message.replace(/[<>&]/g, '')}</pre></body></html>`
      send(res, 500, 'text/html; charset=utf-8', body)
    }
  }
}

/** Announce the URL on stdout — users must know where to open the board (AC 1). */
function announce(context, port, listed) {
  const projects = listed?.projects ?? []
  const newest = projects.length > 0 ? basename(projects[0].projectRoot) : '—'
  const lines = [
    `RDD 运营看板 · 数据根 ${context.projectRoot}`,
    `看板服务已启动：http://${HOST}:${port}`,
    '在浏览器打开上面的地址（Ctrl+C 停止服务）',
    `已纳管项目 ${projects.length} 个（最近：${newest}）`,
  ]
  process.stdout.write(`${lines.join('\n')}\n`)
}

/** Start the server (exported for tests). */
export function startServer(options = {}) {
  const port = options.port ?? DEFAULT_PORT
  // No userRoot -> no store -> no user-level files (existing tests stay isolated);
  // the production entry (main) always injects the real user root.
  const store = options.userRoot === undefined ? null : createProjectStore({ userRoot: options.userRoot })
  const holder = createDataRootHolder(options.context ?? resolveDataRoot(), { store })
  const server = createServer(createHandler(holder))
  server.on('error', (error) => {
    if (error.code === 'EADDRINUSE') {
      process.stderr.write(
        `端口 ${port} 已被占用（EADDRINUSE）。处置：① 关闭已在运行的看板实例；② 用 -Port <其他端口> 启动。\n`
      )
      process.exit(1)
    }
    process.stderr.write(`看板启动失败：${error.message}\n`)
    process.exit(1)
  })
  server.listen(port, HOST, () => {
    if (options.quiet !== true) announce(holder.getCurrent(), port, holder.listProjects())
    if (typeof options.onReady === 'function') options.onReady(server)
  })
  return server
}

/** CLI entry: resolve the data root first so failures are actionable. */
function main() {
  let port
  let context
  let userRoot
  try {
    port = parsePort(process.argv.slice(2))
    context = resolveDataRoot()
    userRoot = resolveUserRoot()
  } catch (error) {
    process.stderr.write(`${error.message}\n`)
    process.exit(1)
  }
  startServer({ port, context, userRoot })
}

const invokedDirectly = (() => {
  const entryPath = process.argv[1] === undefined ? '' : resolve(process.argv[1])
  if (entryPath === '') return false
  const selfPath = fileURLToPath(import.meta.url)
  return process.platform === 'win32'
    ? entryPath.toLowerCase() === selfPath.toLowerCase()
    : entryPath === selfPath
})()
if (invokedDirectly) main()
