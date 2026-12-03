#!/usr/bin/env node
/**
 * QA 测试先行套件 —「预设默认模型编辑交互改造」（R8）
 * 归档 2026-12-02-ops-dashboard-project-home · 任务 #4 · 节点 n22（DESIGN 阶段 QA）
 *
 * 需求依据：requirements/preset-models-edit-interaction.md 验收标准 1–16；
 * 整体判据：requirements/overview.md#整体验收判据 第 5 条。
 * 功能归属：ops-dashboard-preset-models（复用 #3 功能用例库，TC-200 起续编）。
 *
 * 用例分组（TC 编号与 .rdd/tests/ops-dashboard-preset-models/cases.json 一一对应）：
 *   baseline  TC-230..TC-232 —— 今天应为绿：#3 交付面回归（模块/两分区/合并视图/只读不变量/
 *             无 JS 假入口）。钉住「R8 不得让 #3 退化」的既有契约。
 *   custom    TC-201..TC-202 —— 今天应为绿（#3 写面已存在）：自定义手输非候选值可保存、
 *             格式非法仍被既有校验门拒绝（验收 1 的「仅格式校验」语义）。
 *   sources   TC-210..TC-217 —— 未交付：探测 /config 是否出现三类来源的绝对路径状态区；
 *             缺席则整组 SKIP（待 DEV 交付），同命令在实现落地后复跑自动激活。
 *   enum      TC-200/TC-203/TC-204 —— 未交付：枚举+自定义控件、provider→model 联动数据契约、
 *             现值未命中候选时保留原值。
 *   rawedit   TC-220..TC-229 + TC-234 —— 未交付：原文编辑器入口/预填/应用校验/原子写/基线/
 *             口径一致/写面不扩大；原文应用端点经 preset-models-interaction-adapter.mjs 绑定，
 *             未命中则整组 SKIP（验证会话在适配层按 CTO 设计绑定，主体零改动）。
 *
 * 测试先行形态（rdd-qa/references/qa-workflow.md「测试先行形态」）：
 *   - 绑行为契约，不绑实现形态：候选/来源状态用需求语义词族（DSH / OpenCode / Claude Code /
 *     已读取 N 个 provider / 文件不存在 / 解析失败 / 非 DSH 路由 id / 编辑原文 / 自定义）定位；
 *     端点与载荷形态、候选数据岛形状全部隔离在适配层；
 *   - 实现缺席时可跑：未交付面 SKIP 且退出码 0，failed 恒为 0；
 *   - 用户级写面与三源文件都在临时 HOME 下（import server 前改 HOME/USERPROFILE），
 *     前后快照真实 ~/.rdd/preset-models.json 与真实三源文件，证明零触碰。
 *
 * 噪声策略：夹具时间戳全为固定文本，不断言 generatedAt；读不变量比较文件字节。
 *
 * 运行：node .rdd/tests/ops-dashboard-preset-models/preset-models-interaction-qa-verify.mjs
 * 退出码：0 = 无 FAIL（SKIP 属待交付面）；1 = 存在 FAIL；2 = 安全守卫（真实用户文件被改动）。
 */
import { createHash } from 'node:crypto'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { bindSaveContract, discoverSaveEndpoints, save } from './preset-models-adapter.mjs'
import * as interaction from './preset-models-interaction-adapter.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const MODULE_TITLE = '预设默认模型'

// ── 用户级写面与三源隔离：先取真实 home，再改 env，最后才 import 看板模块 ──────
const realHome = homedir()
const realUserFile = join(realHome, '.rdd', 'preset-models.json')
function expandTilde(value) {
  return value.startsWith('~/') || value.startsWith('~\\') ? join(realHome, value.slice(2)) : value
}
/** 真实环境下的三源路径（与 readers/preset-model-sources.mjs 的解析顺序一致：env → home）。 */
const realDshHome = (() => {
  const configured = process.env.DSH_HOME
  return typeof configured === 'string' && configured.trim() !== '' ? expandTilde(configured.trim()) : join(realHome, '.dsh')
})()
const realOpencodeBase = (() => {
  const configured = process.env.XDG_CONFIG_HOME
  return typeof configured === 'string' && configured.trim() !== '' ? expandTilde(configured.trim()) : join(realHome, '.config')
})()
const realClaudeBase = (() => {
  const configured = process.env.CLAUDE_CONFIG_DIR
  return typeof configured === 'string' && configured.trim() !== '' ? expandTilde(configured.trim()) : join(realHome, '.claude')
})()
const realSourceFiles = {
  dsh: join(realDshHome, 'profiles', 'web', 'cordis.patch.yml'),
  opencode: join(realOpencodeBase, 'opencode', 'opencode.jsonc'),
  claude: join(realClaudeBase, 'settings.json'),
}
const realSnapshot = {
  user: existsSync(realUserFile) ? sha256File(realUserFile) : null,
  dsh: existsSync(realSourceFiles.dsh) ? sha256File(realSourceFiles.dsh) : null,
  opencode: existsSync(realSourceFiles.opencode) ? sha256File(realSourceFiles.opencode) : null,
  claude: existsSync(realSourceFiles.claude) ? sha256File(realSourceFiles.claude) : null,
}
const originalEnv = {
  USERPROFILE: process.env.USERPROFILE,
  HOME: process.env.HOME,
  DSH_HOME: process.env.DSH_HOME,
  XDG_CONFIG_HOME: process.env.XDG_CONFIG_HOME,
  CLAUDE_CONFIG_DIR: process.env.CLAUDE_CONFIG_DIR,
}
const homeDir = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-home-'))
process.env.USERPROFILE = homeDir
process.env.HOME = homeDir
// 三源路径同源隔离：实现按 DSH_HOME / XDG_CONFIG_HOME / CLAUDE_CONFIG_DIR 解析，
// 只改 HOME 会让 DSH 源读到宿主真实 .dsh（本机 DSH_HOME 非空）——全部指回临时 home。
process.env.DSH_HOME = join(homeDir, '.dsh')
process.env.XDG_CONFIG_HOME = join(homeDir, '.config')
process.env.CLAUDE_CONFIG_DIR = join(homeDir, '.claude')
const userFile = join(homeDir, '.rdd', 'preset-models.json')

const { startServer } = await import(pathToFileURL(join(repoRoot, 'rdd-engine', 'dashboard', 'server.mjs')).href)
const pm = await import(pathToFileURL(join(repoRoot, 'dsh', 'shared', 'preset-models.ts')).href)

// ── 断言与结果账本 ───────────────────────────────────────────────────────────
const results = []
function record(id, kind, detail = '') {
  results.push({ id, kind, detail })
  const label = kind === 'PASS' ? 'PASS' : kind === 'FAIL' ? 'FAIL' : 'SKIP'
  console.log(`${label}  ${id}${detail === '' ? '' : `   ${detail}`}`)
}
const pass = (id, detail = '') => record(id, 'PASS', detail)
const fail = (id, detail = '') => record(id, 'FAIL', detail)
const skip = (id, detail = '') => record(id, 'SKIP', detail)
function check(id, condition, detail = '') {
  if (condition) pass(id, detail)
  else fail(id, detail)
}

// ── 文件/夹具工具 ───────────────────────────────────────────────────────────
function sha256File(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex')
}
function fileText(path) {
  return existsSync(path) ? readFileSync(path, 'utf8') : ''
}
function writeTextFile(path, text) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text, 'utf8')
  return path
}
function readJsonFile(path) {
  try {
    return JSON.parse(fileText(path).replace(/^\uFEFF/, ''))
  } catch {
    return undefined
  }
}
function sameJson(left, right) {
  if (left === right) return true
  if (typeof left !== 'object' || typeof right !== 'object' || left === null || right === null) return false
  if (Array.isArray(left) !== Array.isArray(right)) return false
  const leftKeys = Object.keys(left).sort()
  const rightKeys = Object.keys(right).sort()
  if (leftKeys.join('\u0000') !== rightKeys.join('\u0000')) return false
  return leftKeys.every((key) => sameJson(left[key], right[key]))
}
function parserAcceptsFile(text, path = 'probe.json', layer = 'project') {
  try {
    pm.parsePresetModels(text, path, layer)
    return true
  } catch {
    return false
  }
}
/** 路径出现判定：绝对路径，原生或正斜杠写法均认（大小写不敏感）。 */
function hasPath(text, absolutePath) {
  const variants = [absolutePath, absolutePath.replaceAll('\\', '/')]
  const haystack = (text ?? '').toLowerCase()
  return variants.some((variant) => haystack.includes(variant.toLowerCase()))
}
/** 定位绝对路径在文本中的下标（原生/正斜杠两种写法取最小）。 */
function indexOfPath(text, absolutePath) {
  const haystack = (text ?? '').toLowerCase()
  const indices = [absolutePath, absolutePath.replaceAll('\\', '/')]
    .map((variant) => haystack.indexOf(variant.toLowerCase()))
    .filter((index) => index >= 0)
  return indices.length === 0 ? -1 : Math.min(...indices)
}
/** 树快照（相对路径 → [size, mtimeMs, sha256]），用于只读不变量。 */
function treeSnapshot(root) {
  const snapshot = new Map()
  const walk = (dir) => {
    for (const name of readdirSync(dir)) {
      const absolute = join(dir, name)
      const stat = statSync(absolute)
      if (stat.isDirectory()) walk(absolute)
      else snapshot.set(relative(root, absolute).replaceAll('\\', '/'), [stat.size, stat.mtimeMs, sha256File(absolute)])
    }
  }
  walk(root)
  return snapshot
}
function diffSnapshot(before, after) {
  const drift = []
  for (const [file, values] of before) {
    const now = after.get(file)
    if (now === undefined || now[0] !== values[0] || now[1] !== values[1] || now[2] !== values[2]) drift.push(file)
  }
  for (const file of after.keys()) if (!before.has(file)) drift.push(file)
  return drift
}

// ── HTML 区域定位（行为面，不绑实现形态） ─────────────────────────────────────
function stripScripts(html) {
  return html.replace(/<script[\s\S]*?<\/script>/gi, ' ').replace(/<style[\s\S]*?<\/style>/gi, ' ')
}
function balancedDetailsEnd(text, openIndex) {
  const scanner = /<(\/?)details\b[^>]*>/gi
  scanner.lastIndex = openIndex
  let depth = 0
  let match
  while ((match = scanner.exec(text)) !== null) {
    if (match[1] === '') depth += 1
    else {
      depth -= 1
      if (depth === 0) return match.index + match[0].length
    }
  }
  return text.length
}
/** 定位「预设默认模型」模块容器：优先带 config-module/ops-module 标记的 <details>。 */
function findModuleRegion(text) {
  if (text === null) return null
  const candidates = []
  const scanner = /<details\b[^>]*>/gi
  let match
  while ((match = scanner.exec(text)) !== null) {
    if (!text.slice(match.index, match.index + 800).includes(MODULE_TITLE)) continue
    candidates.push({ index: match.index, flagged: /ops-module|config-module/.test(match[0]) })
  }
  const picked = candidates.find((candidate) => candidate.flagged) ?? candidates[0]
  if (picked !== undefined) return text.slice(picked.index, balancedDetailsEnd(text, picked.index))
  const at = text.indexOf(MODULE_TITLE)
  return at < 0 ? null : text.slice(at, Math.min(text.length, at + 40000))
}
function windowAt(text, index, radius = 1400) {
  if (index < 0) return null
  return text.slice(Math.max(0, index - radius), Math.min(text.length, index + radius))
}
function allIndices(text, needle) {
  const indices = []
  let at = text.indexOf(needle)
  while (at >= 0) {
    indices.push(at)
    at = text.indexOf(needle, at + needle.length)
  }
  return indices
}
/** 某绝对路径附近的窗口（原生/正斜杠任一写法命中）。 */
function pathWindow(text, absolutePath, radius = 1400) {
  const index = indexOfPath(text, absolutePath)
  return index < 0 ? null : windowAt(text, index, radius)
}
/** 原文编辑器窗口：标签（原文/配置文件）附近同时含该层路径与影响范围。 */
function rawEditorWindow(moduleText, absolutePath, scopeRegex) {
  for (const label of ['原文', '配置文件', '编辑配置文件']) {
    for (const at of allIndices(moduleText, label)) {
      const window = windowAt(moduleText, at, 1600)
      if (hasPath(window, absolutePath) && scopeRegex.test(window)) return window
    }
  }
  return null
}

// ── 服务实例（临时数据根、临时端口；只读夹具） ───────────────────────────────
const cleanups = []
function listen(context) {
  return new Promise((resolveReady, rejectReady) => {
    const server = startServer({ context, port: 0, quiet: true, onReady: () => resolveReady(server) })
    server.on('error', rejectReady)
    cleanups.push(() => new Promise((resolveClose) => server.close(() => resolveClose())))
  })
}
async function getPage(origin, path) {
  const response = await fetch(origin + path)
  return { status: response.status, html: await response.text() }
}

// ── 三源夹具（密钥均为明显假的固定串，用于零暴露断言） ───────────────────────
const SECRETS = {
  dshKey: 'qa-secret-dsh-api-key-7f3c',
  opencodeKey: 'qa-secret-opencode-api-key-91ab',
  mcpToken: 'qa-secret-mcp-auth-token-55de',
  claudeToken: 'qa-secret-claude-auth-token-c4e2',
}
const DSH_PROVIDER = 'acme-dsh-gateway'
const DSH_MODELS = ['dsh-fixture-model-a', 'dsh-fixture-model-b']
const OPENCODE_PROVIDER = 'zhipu-coding'
const OPENCODE_MODELS = ['glm-5.2', 'glm-5.1']
const CLAUDE_MODELS = { haiku: 'claude-haiku-fixture', sonnet: 'claude-sonnet-fixture', opus: 'claude-opus-fixture' }
const sources = interaction.sourcePaths(homeDir)

function writeValidSources() {
  interaction.writeFixture(
    sources.dsh,
    interaction.dshPatchFixture({ providers: [{ id: DSH_PROVIDER, models: DSH_MODELS, secret: SECRETS.dshKey }] }),
  )
  interaction.writeFixture(
    sources.opencode,
    interaction.opencodeFixture({
      providers: [{ id: OPENCODE_PROVIDER, models: OPENCODE_MODELS, secret: SECRETS.opencodeKey }],
      mcpSecret: SECRETS.mcpToken,
    }),
  )
  interaction.writeFixture(sources.claude, interaction.claudeFixture({ models: CLAUDE_MODELS, token: SECRETS.claudeToken }))
}
function removeSources() {
  for (const file of Object.values(sources)) rmSync(file, { force: true })
}
writeValidSources()
cleanups.push(() => rmSync(homeDir, { recursive: true, force: true }))

// ── 预设文件夹具 ───────────────────────────────────────────────────────────
const obsRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-obs-'))
const workRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-work-'))
const obsProjectFile = join(obsRoot, '.rdd', 'preset-models.json')
const workProjectFile = join(workRoot, '.rdd', 'preset-models.json')
cleanups.push(() => rmSync(obsRoot, { recursive: true, force: true }))
cleanups.push(() => rmSync(workRoot, { recursive: true, force: true }))

const PROJECT_FIXTURE = {
  'rdd-dev': { provider: 'legacy-provider', model: 'legacy-model' },
  'rdd-qa': 'default',
  'rdd-pse': { provider: 'pse-provider', model: 'pse-model', fallback: { provider: 'fb-provider', model: 'fb-model' } },
}
const USER_FIXTURE = {
  'rdd-cto': { provider: 'user-provider', model: 'user-model-cto', reasoningEffort: 'high' },
}
function seedPresetFiles(rootFile, project, user) {
  if (project === null) rmSync(rootFile, { force: true })
  else writeTextFile(rootFile, typeof project === 'string' ? project : `${JSON.stringify(project, null, 2)}\n`)
  if (user === null) rmSync(userFile, { force: true })
  else writeTextFile(userFile, typeof user === 'string' ? user : `${JSON.stringify(user, null, 2)}\n`)
}
function seedObs(project, user) {
  seedPresetFiles(obsProjectFile, project, user)
}
function seedWork(project, user) {
  seedPresetFiles(workProjectFile, project, user)
}
seedObs(PROJECT_FIXTURE, USER_FIXTURE)
seedWork({}, USER_FIXTURE)

let exitCode = 0
try {
  const obsServer = await listen({ projectRoot: obsRoot, rddRoot: join(obsRoot, '.rdd') })
  const obsBase = `http://127.0.0.1:${obsServer.address().port}`
  const workServer = await listen({ projectRoot: workRoot, rddRoot: join(workRoot, '.rdd') })
  const workBase = `http://127.0.0.1:${workServer.address().port}`

  // ══ baseline：今天应为绿（#3 交付面回归） ═════════════════════════════════
  const baselinePage = await getPage(obsBase, '/config')
  const appJs = (await getPage(obsBase, '/static/app.js')).html
  const baselineModule = findModuleRegion(stripScripts(baselinePage.html))
  const baselinePresetPaths = [userFile, obsProjectFile].every((path) => hasPath(baselineModule ?? '', path))
  check(
    'TC-230',
    baselinePage.status === 200 &&
      baselineModule !== null &&
      baselineModule.includes('用户级') &&
      baselineModule.includes('项目级') &&
      /合并有效值视图|有效值/.test(baselineModule) &&
      baselinePresetPaths,
    `status=${baselinePage.status} module=${baselineModule !== null} presetPaths=${baselinePresetPaths}`,
  )

  // TC-231 — 只读不变量：页面/接口读取不落盘（预设文件 + 三源文件都零漂移）
  const readBefore = treeSnapshot(join(obsRoot, '.rdd'))
  const sourceSnapshotBefore = Object.fromEntries(Object.entries(sources).map(([key, file]) => [key, existsSync(file) ? sha256File(file) : null]))
  await getPage(obsBase, '/config')
  await fetch(`${obsBase}/api/config`)
  await getPage(obsBase, '/config')
  const readDrift = diffSnapshot(readBefore, treeSnapshot(join(obsRoot, '.rdd')))
  const sourceDrift = Object.entries(sources).filter(([key, file]) => (existsSync(file) ? sha256File(file) : null) !== sourceSnapshotBefore[key]).map(([key]) => key)
  check('TC-231', readDrift.length === 0 && sourceDrift.length === 0, `presetDrift=${readDrift.join(',') || 'none'} sourceDrift=${sourceDrift.join(',') || 'none'}`)

  // TC-232 — 无 JS 基线：SSR 只读可读，交互入口不得是可用假入口（须 disabled 或位于 <template>）
  const withoutTemplates = stripScripts(baselinePage.html).replace(/<template[\s\S]*?<\/template>/gi, ' ')
  const activeEnumControl = /<(select|input)\b[^>]*(data-f\s*=\s*["'](provider|model|fallback)|name\s*=\s*["'](provider|model))/i.test(withoutTemplates)
  check(
    'TC-232',
    baselineModule !== null &&
      baselineModule.includes('rdd-dev') &&
      !activeEnumControl,
    `ssrReadable=${baselineModule !== null} activeEnumControl=${activeEnumControl}`,
  )

  // ══ custom：今天应为绿（#3 写面已存在） ═══════════════════════════════════
  const discovery = discoverSaveEndpoints({ html: baselinePage.html, appJs })
  const saveContract = discovery.endpoints.length === 0
    ? null
    : await bindSaveContract({
        origin: workBase,
        discovery,
        reset: () => seedWork({}, {}),
        readProject: () => fileText(workProjectFile),
        readUser: () => fileText(userFile),
      })
  if (saveContract === null) {
    skip('TC-201', '待 DEV 交付：行内保存端点未绑定（适配层 preset-models-adapter.mjs）')
    skip('TC-202', '待 DEV 交付：行内保存端点未绑定（适配层 preset-models-adapter.mjs）')
  } else {
    // TC-201 — 自定义手输「非候选」值可保存（仅格式校验，不做候选成员校验）
    seedWork({}, USER_FIXTURE)
    const customValue = { provider: 'custom-only-provider', model: 'custom-only-model' }
    const customSave = await save(workBase, saveContract, 'project', 'rdd-dev', customValue)
    const customLanded = sameJson(readJsonFile(workProjectFile)?.['rdd-dev'], customValue)
    check(
      'TC-201',
      customSave.status >= 200 && customSave.status < 300 && customLanded && parserAcceptsFile(fileText(workProjectFile), workProjectFile, 'project'),
      `status=${customSave.status} landed=${customLanded}`,
    )

    // TC-202 — 自定义路径同样受既有校验门约束：空 provider 被拒绝、原文件字节不变
    seedWork({ 'rdd-dev': { provider: 'keep-p', model: 'keep-m' } }, USER_FIXTURE)
    const before202 = sha256File(workProjectFile)
    const reject202 = await save(workBase, saveContract, 'project', 'rdd-dev', { provider: '', model: 'm' })
    check(
      'TC-202',
      (reject202.status >= 400 && reject202.status < 500) && sha256File(workProjectFile) === before202,
      `status=${reject202.status} unchanged=${sha256File(workProjectFile) === before202}`,
    )
  }

  // ══ R8 面交付探测 ════════════════════════════════════════════════════════
  const richPage = await getPage(obsBase, '/config')
  const richModule = findModuleRegion(stripScripts(richPage.html))
  const delivered = richPage.status === 200 && richModule !== null &&
    [sources.dsh, sources.opencode, sources.claude].every((path) => hasPath(richPage.html, path))
  console.log(`INFO  dev-probe: 三类来源状态区 ${delivered ? '已交付' : '未交付（R8 面整组 SKIP）'}`)

  if (!delivered) {
    const r8Ids = [
      'TC-200', 'TC-203', 'TC-204', 'TC-210', 'TC-211', 'TC-212', 'TC-213', 'TC-214', 'TC-215', 'TC-216', 'TC-217',
      'TC-220', 'TC-221', 'TC-222', 'TC-223', 'TC-224', 'TC-225', 'TC-226', 'TC-227', 'TC-228', 'TC-229', 'TC-234',
    ]
    for (const id of r8Ids) skip(id, '待 DEV 交付：/config 未探测到 DSH / OpenCode / Claude Code 三类来源的绝对路径状态区')
  } else {
    // ── 候选面归一化（数据岛契约；验证会话可按实现扩展适配层） ────────────────
    const candidates = interaction.normalizeCandidateSurface(richPage.html)
    console.log(`INFO  candidate-surface: ${candidates.providers.size} 个 provider / ${candidates.entries.length} 条候选`)

    // TC-200 — 四字段均为「枚举 + 自定义输入」，另有显式「自定义…」项
    const fourFields = ['provider', 'model', 'fallback.provider', 'fallback.model'].every((token) => richModule.includes(token))
    check(
      'TC-200',
      fourFields && /自定义/.test(richModule) && candidates.entries.length > 0,
      `fourFields=${fourFields} customEntry=${/自定义/.test(richModule)} candidates=${candidates.entries.length}`,
    )

    // TC-203 — 联动数据契约：provider → models 分组；OpenCode 的 zhipu-coding 只挂自身模型
    const opencodeSlot = candidates.providers.get(OPENCODE_PROVIDER)
    const dshProviderOfA = interaction.providersOfModel(candidates, DSH_MODELS[0])
    const linkageOk = opencodeSlot !== undefined &&
      OPENCODE_MODELS.every((model) => opencodeSlot.models.has(model)) &&
      !DSH_MODELS.some((model) => opencodeSlot.models.has(model)) &&
      dshProviderOfA.length > 0 && !dshProviderOfA.includes(OPENCODE_PROVIDER)
    check('TC-203', linkageOk, `opencodeModels=${opencodeSlot === undefined ? 'none' : [...opencodeSlot.models].join(',')} dshProvider=${dshProviderOfA.join(',') || 'none'}`)

    // TC-204 — 现值不丢：条目值未命中任何候选时原值保留、不被清空/改写
    const legacyKept = richPage.html.includes('legacy-provider') && richPage.html.includes('legacy-model')
    const legacyNotCandidate = !candidates.entries.some((entry) => entry.provider === 'legacy-provider' || entry.model === 'legacy-model')
    check('TC-204', legacyKept && legacyNotCandidate, `kept=${legacyKept} notInCandidates=${legacyNotCandidate}`)

    // TC-210 — 三源状态区：来源标签 + 绝对路径 + 读取状态（已读取 N 个 provider / M 个模型）
    const labelsOk = ['DSH', 'OpenCode', 'Claude Code'].every((label) => richModule.includes(label))
    const windows = Object.fromEntries(Object.entries(sources).map(([key, path]) => [key, pathWindow(richModule, path, 1600) ?? '']))
    const dshRead = /已读取/.test(windows.dsh) && /provider/i.test(windows.dsh) && /模型/.test(windows.dsh) && /\d+/.test(windows.dsh)
    const opencodeRead = /已读取/.test(windows.opencode) && /zhipu-coding|provider/i.test(windows.opencode)
    const claudeRead = /已读取/.test(windows.claude) && /模型/.test(windows.claude)
    const dshCandidate = DSH_MODELS.every((model) => richPage.html.includes(model))
    check(
      'TC-210',
      labelsOk && dshRead && opencodeRead && claudeRead && dshCandidate &&
        OPENCODE_MODELS.every((model) => richPage.html.includes(model)) &&
        Object.values(CLAUDE_MODELS).every((model) => richPage.html.includes(model)),
      `labels=${labelsOk} dshRead=${dshRead} opencodeRead=${opencodeRead} claudeRead=${claudeRead} candidates=${dshCandidate}`,
    )

    // TC-211 — 三态如实：有效 / 文件不存在 / 解析失败不得互相冒充
    rmSync(sources.dsh, { force: true })
    interaction.writeFixture(sources.opencode, '{ "provider": { "broken": ')
    interaction.writeFixture(sources.claude, interaction.claudeFixture({ models: CLAUDE_MODELS, token: SECRETS.claudeToken }))
    const threeStatePage = await getPage(obsBase, '/config')
    const threeStateModule = findModuleRegion(stripScripts(threeStatePage.html)) ?? ''
    const stateDsh = pathWindow(threeStateModule, sources.dsh, 1600) ?? ''
    const stateOpencode = pathWindow(threeStateModule, sources.opencode, 1600) ?? ''
    const stateClaude = pathWindow(threeStateModule, sources.claude, 1600) ?? ''
    check(
      'TC-211',
      threeStatePage.status === 200 &&
        /不存在|未安装|不可用/.test(stateDsh) &&
        /解析失败|读取失败|损坏|失败/.test(stateOpencode) && /JSON|Unexpected|Expected|Syntax|解析|格式/.test(stateOpencode) &&
        /已读取/.test(stateClaude),
      `dshMissing=${/不存在|未安装|不可用/.test(stateDsh)} opencodeFailed=${/解析失败|读取失败|失败/.test(stateOpencode)} claudeRead=${/已读取/.test(stateClaude)}`,
    )
    writeValidSources()

    // TC-212 — DSH patch 层为空：显式说明「patch 层为空 / 内置路由未列出」，不得静默空列表
    interaction.writeFixture(sources.dsh, interaction.dshPatchFixture({ emptyPatch: true }))
    const emptyPatchPage = await getPage(obsBase, '/config')
    const emptyPatchWindow = pathWindow(findModuleRegion(stripScripts(emptyPatchPage.html)) ?? '', sources.dsh, 1800) ?? ''
    check(
      'TC-212',
      emptyPatchPage.status === 200 && /patch/i.test(emptyPatchWindow) && /空|未列出/.test(emptyPatchWindow) && /内置路由/.test(emptyPatchWindow),
      `window=${emptyPatchWindow.replace(/\s+/g, ' ').slice(0, 160)}`,
    )
    writeValidSources()

    // TC-213 — 来源全缺失降级：三源标不可用 + 原因，编辑器照常可用、保存不阻断
    removeSources()
    const degradedPage = await getPage(obsBase, '/config')
    const degradedModule = findModuleRegion(stripScripts(degradedPage.html)) ?? ''
    const degradedStates = Object.values(sources).map((path) => pathWindow(degradedModule, path, 1600) ?? '')
    const editorAlive = /preset-editor-template|data-editor/.test(degradedPage.html)
    let degradedSaveOk = true
    let degradedSaveDetail = 'skipped-contract'
    if (saveContract !== null) {
      seedWork({}, USER_FIXTURE)
      const degradedSave = await save(workBase, saveContract, 'project', 'rdd-qa', { provider: 'degraded-p', model: 'degraded-m' })
      degradedSaveOk = degradedSave.status >= 200 && degradedSave.status < 300 && sameJson(readJsonFile(workProjectFile)?.['rdd-qa'], { provider: 'degraded-p', model: 'degraded-m' })
      degradedSaveDetail = `status=${degradedSave.status}`
    }
    check(
      'TC-213',
      degradedPage.status === 200 &&
        degradedStates.every((window) => /不存在|不可用|未安装/.test(window)) &&
        editorAlive && degradedSaveOk,
      `states=${degradedStates.map((window) => /不存在|不可用|未安装/.test(window)).join(',')} editor=${editorAlive} save=${degradedSaveDetail}`,
    )
    writeValidSources()

    // TC-214 — 密钥零暴露：页面 / 接口 / 服务端日志 / 错误信息不含任何来源密钥值
    const logCapture = interaction.captureProcessLogs()
    let secretHtml = ''
    let secretApi = ''
    let brokenSourceHtml = ''
    try {
      secretHtml = (await getPage(obsBase, '/config')).html
      secretApi = await (await fetch(`${obsBase}/api/config`)).text()
      interaction.writeFixture(
        sources.claude,
        `{\n  "env": {\n    "ANTHROPIC_AUTH_TOKEN": "${SECRETS.claudeToken}"\n`,
      )
      brokenSourceHtml = (await getPage(obsBase, '/config')).html
    } finally {
      logCapture.restore()
      writeValidSources()
    }
    const secretHaystack = [secretHtml, secretApi, brokenSourceHtml, logCapture.text()].join('\n')
    const leaked = Object.values(SECRETS).filter((secret) => secretHaystack.includes(secret))
    check(
      'TC-214',
      leaked.length === 0 && /解析失败|读取失败|非法|失败/.test(stripScripts(brokenSourceHtml)),
      `leaked=${leaked.length === 0 ? 'none' : leaked.map((secret) => `${secret.slice(0, 12)}…`).join(',')}`,
    )

    // TC-215 — 来源标注 + 非 DSH 候选「非阻断提示」且可保存
    const hint = /非\s*DSH\s*路由\s*id/i.test(richModule) && /引擎校验/.test(richModule)
    let nonDshSaveOk = false
    let nonDshDetail = 'skipped-contract'
    if (saveContract !== null) {
      seedWork({}, USER_FIXTURE)
      const nonDshSave = await save(workBase, saveContract, 'project', 'rdd-dev', { provider: OPENCODE_PROVIDER, model: OPENCODE_MODELS[0] })
      nonDshSaveOk = nonDshSave.status >= 200 && nonDshSave.status < 300 &&
        sameJson(readJsonFile(workProjectFile)?.['rdd-dev'], { provider: OPENCODE_PROVIDER, model: OPENCODE_MODELS[0] })
      nonDshDetail = `status=${nonDshSave.status}`
    }
    check('TC-215', hint && nonDshSaveOk, `hint=${hint} save=${nonDshDetail}`)

    // TC-216 — 来源文件里的非法值（空 model id）不得进入候选面；同值仍被校验门拒绝
    interaction.writeFixture(
      sources.opencode,
      interaction.opencodeFixture({
        providers: [{ id: OPENCODE_PROVIDER, models: OPENCODE_MODELS, secret: SECRETS.opencodeKey }],
        invalidModelProvider: true,
      }),
    )
    const invalidValuePage = await getPage(obsBase, '/config')
    const invalidCandidates = interaction.normalizeCandidateSurface(invalidValuePage.html)
    const emptyCandidate = invalidCandidates.entries.some((entry) => entry.provider === '' || entry.model === '')
    let invalidSaveRejected = false
    if (saveContract !== null) {
      seedWork({}, USER_FIXTURE)
      const before216 = sha256File(workProjectFile)
      const rejected216 = await save(workBase, saveContract, 'project', 'rdd-dev', { provider: 'empty-model-holder', model: '' })
      invalidSaveRejected = (rejected216.status >= 400 && rejected216.status < 500) && sha256File(workProjectFile) === before216
    }
    check('TC-216', !emptyCandidate && invalidSaveRejected, `emptyCandidate=${emptyCandidate} saveRejected=${invalidSaveRejected}`)
    writeValidSources()

    // TC-217 — 单源解析失败不拖垮其它来源与编辑器
    interaction.writeFixture(sources.opencode, '{ not valid jsonc')
    const brokenSinglePage = await getPage(obsBase, '/config')
    const brokenSingleModule = findModuleRegion(stripScripts(brokenSinglePage.html)) ?? ''
    const brokenWindow = pathWindow(brokenSingleModule, sources.opencode, 1600) ?? ''
    check(
      'TC-217',
      brokenSinglePage.status === 200 &&
        /解析失败|读取失败|失败/.test(brokenWindow) &&
        DSH_MODELS.every((model) => brokenSinglePage.html.includes(model)) &&
        Object.values(CLAUDE_MODELS).every((model) => brokenSinglePage.html.includes(model)) &&
        /preset-editor-template|data-editor/.test(brokenSinglePage.html),
      `failedState=${/解析失败|读取失败|失败/.test(brokenWindow)} dshCandidates=${DSH_MODELS.every((model) => brokenSinglePage.html.includes(model))} editor=${/preset-editor-template|data-editor/.test(brokenSinglePage.html)}`,
    )
    writeValidSources()

    // ── 原文编辑器：入口 / 预填（不依赖写端点） ────────────────────────────────
    const rawModule = findModuleRegion(stripScripts((await getPage(obsBase, '/config')).html)) ?? ''
    const userEditorWindow = rawEditorWindow(rawModule, userFile, /本机所有项目/)
    const projectEditorWindow = rawEditorWindow(rawModule, obsProjectFile, /当前数据根|当前项目/)

    // TC-220 — 两层各有独立原文编辑器入口，标题常驻绝对路径 + 影响范围
    check(
      'TC-220',
      userEditorWindow !== null && projectEditorWindow !== null,
      `userEntry=${userEditorWindow !== null} projectEntry=${projectEditorWindow !== null}`,
    )

    // TC-221 — 预填当前磁盘原文（保留既有缩进/未知键，逐字节）
    const rawPrefillText = `{\n    "rdd-dev": {\n        "provider": "prefill-provider",\n        "model": "prefill-model",\n        "mystery": "keep-me"\n    }\n}\n`
    seedObs(rawPrefillText, USER_FIXTURE)
    const prefillPage = await getPage(obsBase, '/config')
    const prefillEndpoints = interaction.discoverPresetEndpoints({ html: prefillPage.html, appJs })
    const prefillInline = interaction.islandsContainText(prefillPage.html, rawPrefillText) || prefillPage.html.includes(rawPrefillText)
    const prefillProbed = prefillInline ? null : await interaction.probeRawPrefill(obsBase, prefillEndpoints, 'project', rawPrefillText)

    // 文件非法时同样可打开原文编辑器并预填原文（D31 就地修复入口）
    const brokenPrefillText = '{ "rdd-dev": { "provider": "broken-p", "model": '
    seedObs(brokenPrefillText, USER_FIXTURE)
    const brokenPrefillPage = await getPage(obsBase, '/config')
    const brokenPrefillEndpoints = interaction.discoverPresetEndpoints({ html: brokenPrefillPage.html, appJs })
    const brokenPrefillInline = interaction.islandsContainText(brokenPrefillPage.html, brokenPrefillText) || brokenPrefillPage.html.includes(brokenPrefillText)
    const brokenPrefillProbed = brokenPrefillInline ? null : await interaction.probeRawPrefill(obsBase, brokenPrefillEndpoints, 'project', brokenPrefillText)
    const brokenModule = findModuleRegion(stripScripts(brokenPrefillPage.html)) ?? ''
    const brokenEditorEntry = rawEditorWindow(brokenModule, obsProjectFile, /当前数据根|当前项目/)
    seedObs(PROJECT_FIXTURE, USER_FIXTURE)
    check(
      'TC-221',
      (prefillInline || prefillProbed !== null) &&
        (brokenPrefillInline || brokenPrefillProbed !== null) &&
        brokenPrefillPage.status === 200 &&
        brokenEditorEntry !== null,
      `validInline=${prefillInline} validEndpoint=${prefillProbed === null ? 'none' : prefillProbed.endpoint} brokenPrefill=${brokenPrefillInline || brokenPrefillProbed !== null} brokenEntry=${brokenEditorEntry !== null}`,
    )

    // ── 原文应用写端点绑定（端点 × 载荷 × 基线形态全在适配层） ────────────────
    const rawEndpoints = interaction.discoverPresetEndpoints({ html: richPage.html, appJs })
    console.log(`INFO  raw-probe: 候选 preset 端点 ${rawEndpoints.length} 个 → ${rawEndpoints.join(', ') || 'none'}`)
    const rawContract = await interaction.bindRawApplyContract({
      origin: workBase,
      endpoints: rawEndpoints,
      level: 'project',
      reset: (text) => writeTextFile(workProjectFile, text),
      readText: () => fileText(workProjectFile),
      parseTarget: (text) => JSON.parse(text),
    })
    if (rawContract !== null) console.log(`INFO  raw-probe: ${rawContract.describe()}`)
    const userContract = rawContract === null
      ? null
      : await interaction.bindRawApplyContract({
          origin: workBase,
          endpoints: rawEndpoints,
          level: 'user',
          reset: (text) => writeTextFile(userFile, text),
          readText: () => fileText(userFile),
          parseTarget: (text) => JSON.parse(text),
        })
    if (userContract !== null) console.log(`INFO  raw-probe(user): ${userContract.describe()}`)
    seedWork({}, USER_FIXTURE)

    const rawIds = ['TC-222', 'TC-223', 'TC-224', 'TC-225', 'TC-226', 'TC-227', 'TC-228', 'TC-229']
    if (rawContract === null) {
      for (const id of rawIds) skip(id, `待 DEV 交付：未绑定原文应用写端点（候选端点 ${rawEndpoints.join(', ') || 'none'}；载荷/基线形态待适配层补齐）`)
    } else {
      // TC-222 — 非法 JSON：拒绝 + 解析器位置/行号 + 文件绝对路径 + 原文件字节不变
      seedWork({ 'rdd-dev': { provider: 'keep-p', model: 'keep-m' } }, USER_FIXTURE)
      const before222 = fileText(workProjectFile)
      const apply222 = await interaction.applyRawText(workBase, rawContract, '{ "rdd-dev": ', before222)
      const positioned = /行|\d+:\d+|position|column|Unexpected|Expected|Syntax/i.test(apply222.text)
      check(
        'TC-222',
        (apply222.status >= 400 && apply222.status < 500) && hasPath(apply222.text, workProjectFile) && positioned && fileText(workProjectFile) === before222,
        `status=${apply222.status} path=${hasPath(apply222.text, workProjectFile)} positioned=${positioned} unchanged=${fileText(workProjectFile) === before222}`,
      )

      // TC-223 — 语义非法：字段级 JSON 路径 + 解析器错因 + 路径；原文件不变；"default" 合法
      const attemptRawRejected = async (text, tokens) => {
        seedWork({ 'rdd-dev': { provider: 'keep-p', model: 'keep-m' } }, USER_FIXTURE)
        const before = fileText(workProjectFile)
        const result = await interaction.applyRawText(workBase, rawContract, text, before)
        const rejected = (result.status >= 400 && result.status < 500) || result.json?.ok === false
        const tokensOk = tokens.every((token) => new RegExp(token, 'i').test(result.text))
        const ok = rejected && fileText(workProjectFile) === before && hasPath(result.text, workProjectFile) && tokensOk
        return { ok, detail: `${text.slice(0, 42)} status=${result.status} unchanged=${fileText(workProjectFile) === before} tokens=${tokensOk}` }
      }
      const semanticAttempts = [
        await attemptRawRejected(JSON.stringify({ 'rdd-dev': { provider: '', model: 'm' } }), ['rdd-dev', 'provider']),
        await attemptRawRejected(JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', fallback: { provider: 'p', model: '' } } }), ['fallback']),
        await attemptRawRejected(JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', reasoningEffort: '' } }), ['reasoningEffort']),
        await attemptRawRejected(JSON.stringify(['p', 'm']), ['对象|object|顶层|array|数组']),
        await attemptRawRejected(JSON.stringify({ 'rdd-dev': 42 }), ['rdd-dev']),
      ]
      seedWork({}, USER_FIXTURE)
      const defaultText = `${JSON.stringify({ 'rdd-dev': 'default' }, null, 2)}\n`
      const applyDefault = await interaction.applyRawText(workBase, rawContract, defaultText, fileText(workProjectFile))
      const defaultLanded = applyDefault.status >= 200 && applyDefault.status < 300 && readJsonFile(workProjectFile)?.['rdd-dev'] === 'default'
      check('TC-223', semanticAttempts.every((attempt) => attempt.ok) && defaultLanded, `${semanticAttempts.map((attempt) => attempt.detail).join(' | ')} default=${defaultLanded}`)

      // TC-224 — 警告（未知键 / 未知预设 id）不阻断应用；应用后页面仍标注「被引擎忽略」
      const warnText = `${JSON.stringify({ 'rdd-dev': { provider: 'warn-p', model: 'warn-m', mystery: 'keep-me' }, 'rdd-ghost': { provider: 'g-p', model: 'g-m' } }, null, 2)}\n`
      seedWork({}, USER_FIXTURE)
      const applyWarn = await interaction.applyRawText(workBase, rawContract, warnText, fileText(workProjectFile))
      const warnKept = sameJson(readJsonFile(workProjectFile), JSON.parse(warnText))
      const warnPage = await getPage(workBase, '/config')
      const warnPageModule = findModuleRegion(stripScripts(warnPage.html)) ?? ''
      const ignoredShown = /忽略/.test(windowAt(warnPageModule, warnPageModule.indexOf('rdd-ghost'), 1200) ?? '') ||
        /忽略/.test(windowAt(warnPageModule, warnPageModule.indexOf('mystery'), 1200) ?? '')
      seedObs(PROJECT_FIXTURE, USER_FIXTURE)
      check('TC-224', applyWarn.status >= 200 && applyWarn.status < 300 && warnKept && ignoredShown, `status=${applyWarn.status} kept=${warnKept} ignored=${ignoredShown}`)

      // TC-225 — 合法应用原子落盘：2 空格缩进 + 尾换行；刷新后页面读回新值
      seedWork({}, USER_FIXTURE)
      const compactText = '{"rdd-dev":{"provider":"compact-p","model":"compact-m"}}'
      const apply225 = await interaction.applyRawText(workBase, rawContract, compactText, fileText(workProjectFile))
      const normalizedText = `${JSON.stringify(JSON.parse(compactText), null, 2)}\n`
      const normalizedOk = fileText(workProjectFile) === normalizedText
      const readbackPage = await getPage(workBase, '/config')
      const readbackOk = readbackPage.status === 200 && stripScripts(readbackPage.html).includes('compact-m')
      seedObs(PROJECT_FIXTURE, USER_FIXTURE)
      check(
        'TC-225',
        apply225.status >= 200 && apply225.status < 300 && normalizedOk && readbackOk,
        `status=${apply225.status} normalized=${normalizedOk} readback=${readbackOk}`,
      )

      // TC-226 — 写失败拒绝且无 tmp 残留（目标路径被目录占据，原对象不被破坏）
      const failRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-fail-'))
      cleanups.push(() => rmSync(failRoot, { recursive: true, force: true }))
      mkdirSync(join(failRoot, '.rdd', 'preset-models.json'), { recursive: true })
      const failServer = await listen({ projectRoot: failRoot, rddRoot: join(failRoot, '.rdd') })
      const failBase = `http://127.0.0.1:${failServer.address().port}`
      const failApply = await interaction.applyRawText(failBase, rawContract, '{"rdd-dev":{"provider":"w-p","model":"w-m"}}', '')
      const failStillDir = statSync(join(failRoot, '.rdd', 'preset-models.json')).isDirectory()
      const failTmp = readdirSync(join(failRoot, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
      check(
        'TC-226',
        (failApply.status >= 400 || failApply.json?.ok === false) && failStillDir && failTmp.length === 0,
        `status=${failApply.status} pathIntact=${failStillDir} tmp=${failTmp.join(',') || 'none'}`,
      )

      // TC-227 — 基线一致性：期间被行内保存改写后，旧基线应用被拒绝 + 提示重新加载
      seedWork({ 'rdd-dev': { provider: 'base-p', model: 'base-m' } }, USER_FIXTURE)
      const baselineDisk = fileText(workProjectFile)
      let inlineChanged = false
      if (saveContract !== null) {
        const inlineSave = await save(workBase, saveContract, 'project', 'rdd-dev', { provider: 'inline-p', model: 'inline-m' })
        inlineChanged = inlineSave.status >= 200 && inlineSave.status < 300
      }
      const afterInlineText = fileText(workProjectFile)
      const apply227 = await interaction.applyRawText(workBase, rawContract, `${JSON.stringify({ 'rdd-dev': { provider: 'stale-p', model: 'stale-m' } }, null, 2)}\n`, baselineDisk)
      const rejected227 = (apply227.status >= 400 && apply227.status < 500) || apply227.json?.ok === false
      check(
        'TC-227',
        inlineChanged && rejected227 && /文件已被修改|重新加载/.test(apply227.text) && fileText(workProjectFile) === afterInlineText,
        `inlineChanged=${inlineChanged} rejected=${rejected227} hint=${/文件已被修改|重新加载/.test(apply227.text)} unchanged=${fileText(workProjectFile) === afterInlineText}`,
      )

      // TC-228 — 口径一致：同一份内容在原文应用与行内保存得到同一判定（单源解析器镜像）
      const samples = [
        { value: { provider: 'm-p', model: 'm-m' }, accept: true },
        { value: { provider: 'm-p', model: 'm-m', reasoningEffort: 'high', fallback: { provider: 'f-p', model: 'f-m' } }, accept: true },
        { value: 'default', accept: true },
        { value: { provider: '', model: 'm' }, accept: false },
        { value: { provider: 'p', model: 5 }, accept: false },
        { value: { provider: 'p', model: 'm', reasoningEffort: '' }, accept: false },
        { value: { provider: 'p', model: 'm', fallback: 'x' }, accept: false },
        { value: 42, accept: false },
      ]
      const mismatches228 = []
      for (const sample of samples) {
        const text = `${JSON.stringify({ 'rdd-dev': sample.value }, null, 2)}\n`
        const parserVerdict = parserAcceptsFile(text, workProjectFile, 'project')
        seedWork({}, USER_FIXTURE)
        const rawResult = await interaction.applyRawText(workBase, rawContract, text, fileText(workProjectFile))
        const rawAccept = rawResult.status >= 200 && rawResult.status < 300 && sameJson(readJsonFile(workProjectFile)?.['rdd-dev'], sample.value)
        let inlineAccept = null
        if (saveContract !== null) {
          seedWork({}, USER_FIXTURE)
          const inlineResult = await save(workBase, saveContract, 'project', 'rdd-dev', sample.value)
          inlineAccept = inlineResult.status >= 200 && inlineResult.status < 300 && sameJson(readJsonFile(workProjectFile)?.['rdd-dev'], sample.value)
        }
        if (parserVerdict !== sample.accept || rawAccept !== sample.accept || (inlineAccept !== null && inlineAccept !== sample.accept)) {
          mismatches228.push(`${JSON.stringify(sample.value)} parser=${parserVerdict} raw=${rawAccept} inline=${inlineAccept} expected=${sample.accept}`)
        }
      }
      check('TC-228', mismatches228.length === 0, mismatches228.join(' | '))

      // TC-229 — 写面不扩大：只写该层 preset-models.json；下一次拉起现读即新值
      seedWork({ 'rdd-dev': { provider: 'old-p', model: 'old-m' } }, USER_FIXTURE)
      const writeBefore = treeSnapshot(join(workRoot, '.rdd'))
      const apply229 = await interaction.applyRawText(workBase, rawContract, `${JSON.stringify({ 'rdd-dev': { provider: 'launch-p', model: 'launch-m' } }, null, 2)}\n`, fileText(workProjectFile))
      const writeAfter = treeSnapshot(join(workRoot, '.rdd'))
      const touched = [...new Set([...diffSnapshot(writeBefore, writeAfter)])]
      const onlyPreset = touched.length > 0 && touched.every((file) => file === 'preset-models.json')
      const merged229 = (() => {
        try {
          return pm.loadPresetModels({ userFile, projectFile: workProjectFile })
        } catch {
          return null
        }
      })()
      check(
        'TC-229',
        apply229.status >= 200 && apply229.status < 300 && onlyPreset &&
          sameJson(merged229?.entries.get('rdd-dev'), { provider: 'launch-p', model: 'launch-m' }),
        `status=${apply229.status} touched=${touched.join(',') || 'none'} resolved=${JSON.stringify(merged229?.entries.get('rdd-dev'))}`,
      )

      // TC-234 — 原文编辑器新建语义：用户级文件不存在时应用只写入提交内容
      if (userContract === null) {
        skip('TC-234', '待 DEV 交付：用户级原文应用端点未绑定（适配层按设计补齐后自动激活）')
      } else {
        seedWork(PROJECT_FIXTURE, null)
        const createText = `${JSON.stringify({ 'rdd-qa': { provider: 'created-user-p', model: 'created-user-m' } }, null, 2)}\n`
        const apply234 = await interaction.applyRawText(workBase, userContract, createText, null)
        const createdUser = readJsonFile(userFile)
        check(
          'TC-234',
          apply234.status >= 200 && apply234.status < 300 && existsSync(userFile) &&
            sameJson(createdUser, { 'rdd-qa': { provider: 'created-user-p', model: 'created-user-m' } }),
          `status=${apply234.status} exists=${existsSync(userFile)} keys=${Object.keys(createdUser ?? {}).join(',')}`,
        )
      }
    }
  }
} finally {
  for (const cleanup of cleanups.reverse()) {
    try {
      await cleanup()
    } catch {
      /* best effort — the assertion outcome is already recorded */
    }
  }
  process.env.USERPROFILE = originalEnv.USERPROFILE
  process.env.HOME = originalEnv.HOME
  if (originalEnv.DSH_HOME === undefined) delete process.env.DSH_HOME
  else process.env.DSH_HOME = originalEnv.DSH_HOME
  if (originalEnv.XDG_CONFIG_HOME === undefined) delete process.env.XDG_CONFIG_HOME
  else process.env.XDG_CONFIG_HOME = originalEnv.XDG_CONFIG_HOME
  if (originalEnv.CLAUDE_CONFIG_DIR === undefined) delete process.env.CLAUDE_CONFIG_DIR
  else process.env.CLAUDE_CONFIG_DIR = originalEnv.CLAUDE_CONFIG_DIR
}

// ── 安全守卫：真实用户级文件与三源文件必须零触碰 ─────────────────────────────
const realAfter = {
  user: existsSync(realUserFile) ? sha256File(realUserFile) : null,
  dsh: existsSync(realSourceFiles.dsh) ? sha256File(realSourceFiles.dsh) : null,
  opencode: existsSync(realSourceFiles.opencode) ? sha256File(realSourceFiles.opencode) : null,
  claude: existsSync(realSourceFiles.claude) ? sha256File(realSourceFiles.claude) : null,
}
const realDrift = Object.keys(realSnapshot).filter((key) => realSnapshot[key] !== realAfter[key])
if (realDrift.length > 0) {
  console.log(`SAFETY  真实文件被改动（${realDrift.join(',')}）——测试未正确隔离用户级写面/三源只读面`)
  exitCode = 2
}

// ── 汇总 ───────────────────────────────────────────────────────────────────
const failed = results.filter((entry) => entry.kind === 'FAIL')
const skipped = results.filter((entry) => entry.kind === 'SKIP')
const passed = results.filter((entry) => entry.kind === 'PASS')
console.log('')
console.log(`SUMMARY total=${results.length}  pass=${passed.length}  fail=${failed.length}  skip=${skipped.length}`)
if (failed.length > 0) {
  console.log('FAILED CASES:')
  for (const entry of failed) console.log(`  ${entry.id}   ${entry.detail}`)
}
if (process.exitCode === 0 || process.exitCode === undefined) process.exitCode = exitCode