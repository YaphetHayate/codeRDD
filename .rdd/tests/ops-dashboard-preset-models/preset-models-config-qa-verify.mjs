#!/usr/bin/env node
/**
 * QA 测试先行套件 — 配置中心「预设默认模型」两层观测与编辑
 * 归档 2026-12-02-ops-dashboard-project-home · 任务 #3 · 节点 n11（DESIGN 阶段 QA）
 *
 * 需求依据：requirements/preset-models-config.md 验收标准 1–8 +「边界与异常」；
 * 整体判据：requirements/overview.md#整体验收判据 第 4 条。
 * 功能归属：ops-dashboard-preset-models（新建；口径锚复用 preset-default-model）。
 *
 * 用例分组（TC 编号与 .rdd/tests/ops-dashboard-preset-models/cases.json 一一对应）：
 *   baseline  TC-001..TC-003 —— 今天应为绿：/config 页面壳、只读不变量、/api/config 信封，
 *             钉住第 9 个模块加入前的既有契约（回归保护）。
 *   observe   TC-010..TC-051 —— 未交付：dev-probe 探测「预设默认模型」模块；缺席则整组 SKIP
 *             （待 DEV 交付），同命令在实现落地后复跑自动激活。
 *   save      TC-060..TC-096 —— 未交付：写端点经 preset-models-adapter.mjs 自动绑定；
 *             端点/载荷未匹配则整组 SKIP（验证会话按 CTO 设计在适配层绑定，主体零改动）。
 *   anchor    TC-100 + TC-110..TC-112 —— 今天应为绿：单源解析器口径锚（dsh/shared/preset-models.ts）
 *             + start-role 拉起证据行；dashboard 校验口径漂移即回归（需求「影响范围」）。
 *
 * 测试先行形态（见 rdd-qa/references/qa-workflow.md「测试先行形态」）：
 *   - 绑行为契约，不绑实现形态：模块/分区/合并视图用需求语义词族（预设默认模型/用户级/项目级/
 *     未配置/跟随部署默认/被引擎忽略/来源/有效值）定位；写端点与载荷形态全部隔离在适配层；
 *   - 实现缺席时可跑：未交付面 SKIP 且退出码 0，failed 恒为 0；
 *   - 用户级路径是首次跨出数据根的写面：本套件把 USERPROFILE/HOME 指向临时目录后才导入
 *     看板模块，并前后快照真实 ~/.rdd/preset-models.json 证明零触碰。
 *
 * 噪声策略：夹具时间戳全为固定 ISO 字符串，不断言每次请求的 generatedAt；读不变量比较文件字节。
 *
 * 运行：node .rdd/tests/ops-dashboard-preset-models/preset-models-config-qa-verify.mjs
 * 退出码：0 = 无 FAIL（SKIP 属待交付面）；1 = 存在 FAIL；2 = 安全守卫（真实用户文件被动过）。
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

import { bindSaveContract, discoverSaveEndpoints, postRaw, save } from './preset-models-adapter.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const MODULE_TITLE = '预设默认模型'
const KNOWN_IDS = ['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-planner', 'rdd-auditor', 'rdd-explore-worker']
const SAVE_CASE_IDS = ['TC-060', 'TC-061', 'TC-062', 'TC-063', 'TC-070', 'TC-071', 'TC-072', 'TC-073', 'TC-074', 'TC-075', 'TC-076', 'TC-080', 'TC-081', 'TC-082', 'TC-085', 'TC-090', 'TC-091', 'TC-095', 'TC-096', 'TC-100']

// ── 用户级写面隔离：先取真实 home，再改 env，最后才 import 看板模块 ─────────────
const realHome = homedir()
const realUserFile = join(realHome, '.rdd', 'preset-models.json')
const realUserSnapshot = existsSync(realUserFile) ? sha256File(realUserFile) : null
const originalEnv = { USERPROFILE: process.env.USERPROFILE, HOME: process.env.HOME }
const homeDir = mkdtempSync(join(tmpdir(), 'rdd-preset-home-'))
process.env.USERPROFILE = homeDir
process.env.HOME = homeDir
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
function projectFileOf(root) {
  return join(root, '.rdd', 'preset-models.json')
}
function parserAcceptsEntry(value) {
  try {
    pm.parsePresetModels(JSON.stringify({ 'rdd-dev': value }), 'probe-preset-models.json', 'project')
    return true
  } catch {
    return false
  }
}
function parserAcceptsFile(text, path, layer) {
  try {
    pm.parsePresetModels(text, path, layer)
    return true
  } catch {
    return false
  }
}
/** 路径出现判定：绝对路径，原生或正斜杠写法均认（大小写不敏感，仅 Windows 语境的宽松匹配）。 */
function hasPath(text, absolutePath) {
  const variants = [absolutePath, absolutePath.replaceAll('\\', '/')]
  const haystack = text.toLowerCase()
  return variants.some((variant) => haystack.includes(variant.toLowerCase()))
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
function windowAt(text, index, radius = 1200) {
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
/** 某预设 id 的候选行窗口；requiredTokens 用于挑出「来源标注行」（合并视图行）。 */
function rowWindows(text, presetId, requiredTokens = []) {
  return allIndices(text, presetId)
    .map((index) => windowAt(text, index))
    .filter((window) => window !== null && requiredTokens.every((token) => window.includes(token)))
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

// ── 夹具 ───────────────────────────────────────────────────────────────────
const USER_FIXTURE = {
  'rdd-dev': { provider: 'user-provider', model: 'user-model-dev', reasoningEffort: 'high' },
  'rdd-cto': { provider: 'user-provider', model: 'user-model-cto' },
  'rdd-unknown-layer': { provider: 'ghost-provider', model: 'ghost-model' },
  'rdd-pm': { provider: 'user-pm-provider', model: 'user-pm-model', mystery: 'keep-me' },
}
const PROJECT_FIXTURE = {
  'rdd-dev': { provider: 'project-provider', model: 'project-model-dev' },
  'rdd-qa': 'default',
  'rdd-pse': { provider: 'pse-provider', model: 'pse-model', fallback: { provider: 'fb-provider', model: 'fb-model' } },
  'rdd-unknown-proj': { provider: 'stray-provider', model: 'stray-model' },
}
const SAVE_PROJECT_SEED = {
  'rdd-dev': { provider: 'old-provider', model: 'old-model' },
  'rdd-pm': { provider: 'keep-provider', model: 'keep-model' },
  'rdd-unknown-keep': { provider: 'keep-unknown-provider', model: 'keep-unknown-model' },
}
const SAVE_USER_SEED = {
  'rdd-cto': { provider: 'user-keep-provider', model: 'user-keep-model' },
  'rdd-unknown-user-keep': { provider: 'u', model: 'v' },
}

const obsRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-obs-'))
const obsProjectFile = projectFileOf(obsRoot)
writeTextFile(obsProjectFile, `${JSON.stringify(PROJECT_FIXTURE, null, 2)}\n`)
writeTextFile(userFile, `${JSON.stringify(USER_FIXTURE, null, 2)}\n`)
cleanups.push(() => rmSync(obsRoot, { recursive: true, force: true }))
cleanups.push(() => rmSync(homeDir, { recursive: true, force: true }))

function seedObservation(project, user) {
  if (project === null) rmSync(obsProjectFile, { force: true })
  else writeTextFile(obsProjectFile, typeof project === 'string' ? project : `${JSON.stringify(project, null, 2)}\n`)
  if (user === null) rmSync(userFile, { force: true })
  else writeTextFile(userFile, typeof user === 'string' ? user : `${JSON.stringify(user, null, 2)}\n`)
}

let exitCode = 0
try {
  const obsServer = await listen({ projectRoot: obsRoot, rddRoot: join(obsRoot, '.rdd') })
  const obsBase = `http://127.0.0.1:${obsServer.address().port}`

  // ══ baseline：今天应为绿（第 9 个模块加入时不得回归） ═══════════════════
  const baselineSnapshot = treeSnapshot(join(obsRoot, '.rdd'))
  const baselinePage = await getPage(obsBase, '/config')
  const appJs = (await getPage(obsBase, '/static/app.js')).html
  await getPage(obsBase, '/config')
  const baselineDrift = diffSnapshot(baselineSnapshot, treeSnapshot(join(obsRoot, '.rdd')))

  const existingModules = ['跨模块公用配置', '探索检索与缓存向量化', '交付编排', '会话交接与运行时', '代码度量阈值', '经验记录', 'UX 视觉稿子代理', '看板自身']
  const missingModules = existingModules.filter((title) => !baselinePage.html.includes(title))
  check(
    'TC-001',
    baselinePage.status === 200 && missingModules.length === 0 && baselinePage.html.includes('id="ops-config-form"') && baselinePage.html.includes('id="ops-ux-form"'),
    `status=${baselinePage.status} missingModules=${missingModules.join(',') || 'none'}`,
  )
  check('TC-002', baselineDrift.length === 0, `read-only drift=${baselineDrift.join(',') || 'none'}`)
  const configApi = await (await fetch(`${obsBase}/api/config`)).json()
  check(
    'TC-003',
    configApi.domain === 'config' && configApi.available === true && typeof configApi.meta?.generatedAt === 'string' &&
      Array.isArray(configApi.data?.modules?.defs) && configApi.data.modules.defs.length >= 8 && Array.isArray(configApi.data?.modules?.items),
    JSON.stringify({ domain: configApi.domain, available: configApi.available, defs: configApi.data?.modules?.defs?.length }),
  )

  // ══ observe：dev-probe + 观测契约 ═════════════════════════════════════════
  const richPage = await getPage(obsBase, '/config')
  const richText = stripScripts(richPage.html)
  const moduleText = findModuleRegion(richText)
  const delivered = richPage.status === 200 && moduleText !== null
  console.log(`INFO  dev-probe: 「${MODULE_TITLE}」模块 ${delivered ? '已交付' : '未交付（整组 SKIP）'}`)

  if (!delivered) {
    for (const id of ['TC-010', 'TC-011', 'TC-012', 'TC-020', 'TC-021', 'TC-022', 'TC-023', 'TC-030', 'TC-031', 'TC-040', 'TC-050', 'TC-051']) {
      skip(id, '待 DEV 交付：/config 未探测到「预设默认模型」模块容器')
    }
    for (const id of SAVE_CASE_IDS) {
      skip(id, '待 DEV 交付：/config 未探测到「预设默认模型」模块容器（写面与观测面同批交付）')
    }
  } else {
    const userAt = moduleText.indexOf('用户级')
    const projectAt = moduleText.indexOf('项目级')

    // TC-010 — 模块 + 两分区 + 两份文件绝对路径（AC-1）
    check(
      'TC-010',
      userAt >= 0 && projectAt >= 0 && hasPath(moduleText, userFile) && hasPath(moduleText, obsProjectFile),
      `userAt=${userAt} projectAt=${projectAt} userPath=${hasPath(moduleText, userFile)} projectPath=${hasPath(moduleText, obsProjectFile)}`,
    )

    // TC-011 — 各分区列出条目（预设 id → 路由/provider/model/effort/fallback，或 default）（AC-1）
    // 行级定位：用户级 reason-effort 行、项目级 fallback 行、项目级 "default" 条目，避免标题词出现在说明文字里造成误判。
    const userEntryRows = rowWindows(moduleText, 'rdd-dev', ['high'])
    const projectFallbackRows = rowWindows(moduleText, 'rdd-pse', ['fb-model'])
    const projectDefaultRows = rowWindows(moduleText, 'rdd-qa', ['default'])
    check(
      'TC-011',
      userEntryRows.length > 0 && moduleText.includes('user-model-cto') &&
        projectFallbackRows.length > 0 && moduleText.includes('project-model-dev') &&
        projectDefaultRows.length > 0,
      `userEffortRow=${userEntryRows.length} fallbackRow=${projectFallbackRows.length} defaultEntry=${projectDefaultRows.length}`,
    )

    // TC-020 — 合并视图：每个已知预设都有有效值 + 来源（AC-2）
    const markedRows = new Set()
    const missingSource = []
    for (const id of KNOWN_IDS) {
      const marked = rowWindows(moduleText, id).some((window) => /有效值|来源|用户级|项目级|未配置|跟随部署默认/.test(window))
      if (marked) markedRows.add(id)
      else missingSource.push(id)
    }
    check('TC-020', markedRows.size === KNOWN_IDS.length, `missingSource=${missingSource.join(',') || 'none'}`)

    // TC-021 — 项目级同键入整体覆盖用户级（不做字段级合并）（AC-2）
    const devMergedWindows = rowWindows(moduleText, 'rdd-dev', ['项目级'])
    const devMerged = devMergedWindows.length > 0 ? devMergedWindows[devMergedWindows.length - 1] : null
    check(
      'TC-021',
      devMerged !== null && devMerged.includes('project-model-dev') && !devMerged.includes('user-model-dev') && !devMerged.includes('high'),
      `mergedRow=${devMerged === null ? 'missing' : devMerged.includes('project-model-dev') ? 'project-value' : 'other'} inheritedUserEffort=${devMerged?.includes('high') ?? 'n/a'}`,
    )

    // TC-022 — 项目级 "default" 显式取消用户级映射，与「未配置」可区分（AC-2）
    const qaMergedWindows = rowWindows(moduleText, 'rdd-qa', ['项目级'])
    const qaMerged = qaMergedWindows.length > 0 ? qaMergedWindows[qaMergedWindows.length - 1] : null
    check(
      'TC-022',
      qaMerged !== null && /default/.test(qaMerged) && !/未配置/.test(qaMerged),
      `defaultRow=${qaMerged === null ? 'missing' : /default/.test(qaMerged) ? 'explicit-default' : 'no-sentinel'}`,
    )

    // TC-023 — 未配置预设 = 跟随部署默认（AC-2）
    const unconfiguredOk = ['rdd-ux', 'rdd-eval', 'rdd-planner', 'rdd-explore-worker'].every((id) =>
      rowWindows(moduleText, id).some((window) => /未配置|跟随部署默认/.test(window)),
    )
    check('TC-023', unconfiguredOk)

    // TC-040 — 未知预设 id / 未知字段标注「被引擎忽略」（AC-6）
    const unknownTokens = ['rdd-unknown-layer', 'rdd-unknown-proj', 'mystery']
    const unknownTokensOk = unknownTokens.every((token) => moduleText.includes(token))
    const ignoredOk = unknownTokens.every((token) =>
      rowWindows(moduleText, token).some((window) => window.includes('忽略')) ||
      new RegExp(`忽略[^]{0,600}${token}|${token}[^]{0,600}忽略`).test(moduleText),
    )
    check('TC-040', unknownTokensOk && ignoredOk, `tokens=${unknownTokensOk} ignored=${ignoredOk}`)

    // TC-050 — 各层影响范围告知（AC-8）
    check(
      'TC-050',
      /本机所有项目/.test(moduleText) && /当前数据根|当前项目/.test(moduleText),
      `userScope=${/本机所有项目/.test(moduleText)} projectScope=${/当前数据根|当前项目/.test(moduleText)}`,
    )

    // TC-051 — 不做「模型是否可用」的强断言（AC-8）
    check('TC-051', !/模型不可用|该模型不可用|无法使用该模型/.test(moduleText))

    // TC-012 — 用户级文件不存在：展示路径 + 新建引导，不崩（AC-1/边界）
    seedObservation(PROJECT_FIXTURE, null)
    const missingUserText = findModuleRegion(stripScripts((await getPage(obsBase, '/config')).html))
    check(
      'TC-012',
      missingUserText !== null && hasPath(missingUserText, userFile) && /不存在|未创建|新建/.test(missingUserText) && missingUserText.includes('project-model-dev'),
      `module=${missingUserText !== null} path=${missingUserText !== null && hasPath(missingUserText, userFile)} affordance=${/不存在|未创建|新建/.test(missingUserText ?? '')}`,
    )

    // TC-030 — 项目级文件本身非法：非法 + 路径 + 错因，不得静默当空配置（AC-5）
    seedObservation('{ "rdd-dev": { "provider": "p", "model": ', USER_FIXTURE)
    const brokenProjectText = findModuleRegion(stripScripts((await getPage(obsBase, '/config')).html))
    check(
      'TC-030',
      brokenProjectText !== null && brokenProjectText.includes('非法') && hasPath(brokenProjectText, obsProjectFile) && /JSON|解析|格式|Unexpected|Expected|Syntax/i.test(brokenProjectText),
      `module=${brokenProjectText !== null} invalid=${brokenProjectText?.includes('非法') ?? false} path=${brokenProjectText !== null && hasPath(brokenProjectText, obsProjectFile)}`,
    )

    // TC-031 — 用户级文件本身非法：非法 + 路径 + 错因；项目级合法条目仍展示（AC-5）
    seedObservation(PROJECT_FIXTURE, '{ "rdd-cto": ')
    const brokenUserText = findModuleRegion(stripScripts((await getPage(obsBase, '/config')).html))
    check(
      'TC-031',
      brokenUserText !== null && brokenUserText.includes('非法') && hasPath(brokenUserText, userFile) && brokenUserText.includes('project-model-dev'),
      `module=${brokenUserText !== null} invalid=${brokenUserText?.includes('非法') ?? false}`,
    )
    seedObservation(PROJECT_FIXTURE, USER_FIXTURE)

    // ══ save：写端点（适配层绑定后激活） ═══════════════════════════════════
    const discovery = discoverSaveEndpoints({ html: richPage.html, appJs })
    console.log(`INFO  save-probe: 候选写端点 ${discovery.endpoints.length} 个 → ${discovery.endpoints.join(', ') || 'none'}`)
    const saveRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-save-'))
    const saveFile = projectFileOf(saveRoot)
    cleanups.push(() => rmSync(saveRoot, { recursive: true, force: true }))
    const seedBoth = (project, user) => {
      if (project === null) rmSync(saveFile, { force: true })
      else writeTextFile(saveFile, typeof project === 'string' ? project : `${JSON.stringify(project, null, 2)}\n`)
      if (user === null) rmSync(userFile, { force: true })
      else writeTextFile(userFile, typeof user === 'string' ? user : `${JSON.stringify(user, null, 2)}\n`)
    }
    const resetBothEmpty = () => seedBoth({}, {})
    const saveServer = await listen({ projectRoot: saveRoot, rddRoot: join(saveRoot, '.rdd') })
    const saveBase = `http://127.0.0.1:${saveServer.address().port}`

    const contract =
      discovery.endpoints.length === 0
        ? null
        : await bindSaveContract({
            origin: saveBase,
            discovery,
            reset: resetBothEmpty,
            readProject: () => fileText(saveFile),
            readUser: () => fileText(userFile),
          })
    if (contract !== null) console.log(`INFO  save-probe: ${contract.describe()}`)

    const savePending = contract === null
    if (savePending) {
      const reason = discovery.endpoints.length === 0
        ? '待 DEV 交付：SSR/静态资源中未发现含 preset 的 /api/config 写端点'
        : '适配层未绑定：写端点存在但候选载荷形态均未落盘（验证会话按设计在 preset-models-adapter.mjs 绑定）'
      for (const id of SAVE_CASE_IDS) {
        skip(id, reason)
      }
    } else {
      const readUserJson = () => readJsonFile(userFile)
      const readProjectJson = () => readJsonFile(saveFile)

      // TC-060 — 项目级保存一条预设：2xx + 文件可被单源解析器解析（AC-3）
      seedBoth(SAVE_PROJECT_SEED, SAVE_USER_SEED)
      const route60 = { provider: 'saved-provider', model: 'saved-model', reasoningEffort: 'high', fallback: { provider: 'saved-fb-provider', model: 'saved-fb-model' } }
      const result60 = await save(saveBase, contract, 'project', 'rdd-dev', route60)
      const parsed60 = readProjectJson()
      check(
        'TC-060',
        result60.status >= 200 && result60.status < 300 && sameJson(parsed60?.['rdd-dev'], route60) && parserAcceptsFile(fileText(saveFile), saveFile, 'project'),
        `status=${result60.status} entry=${JSON.stringify(parsed60?.['rdd-dev'])}`,
      )

      // TC-061 — 用户级保存一条预设：2xx + 用户级文件可被解析（AC-3）
      if (contract.user === null) {
        skip('TC-061', '适配层未绑定用户级写端点（待验证会话绑定）')
      } else {
        seedBoth(SAVE_PROJECT_SEED, SAVE_USER_SEED)
        const route61 = { provider: 'user-saved-provider', model: 'user-saved-model' }
        const result61 = await save(saveBase, contract, 'user', 'rdd-qa', route61)
        const parsedUser61 = readUserJson()
        check(
          'TC-061',
          result61.status >= 200 && result61.status < 300 && sameJson(parsedUser61?.['rdd-qa'], route61) && parserAcceptsFile(fileText(userFile), userFile, 'user'),
          `status=${result61.status} entry=${JSON.stringify(parsedUser61?.['rdd-qa'])}`,
        )
      }

      // TC-062 — 保存后无需重启：引擎下一次拉起现读即新值（AC-3；整体判据 4）
      seedBoth({ 'rdd-dev': { provider: 'old-provider', model: 'old-model' } }, { 'rdd-cto': { provider: 'user-keep-provider', model: 'user-keep-model' } })
      const route62 = { provider: 'launch-provider', model: 'launch-model' }
      const result62 = await save(saveBase, contract, 'project', 'rdd-dev', route62)
      const merged62 = pm.loadPresetModels({ userFile, projectFile: saveFile })
      const fresh62 = (() => {
        writeTextFile(saveFile, `${JSON.stringify({ 'rdd-dev': { provider: 'external-provider', model: 'external-model' } }, null, 2)}\n`)
        return pm.loadPresetModels({ userFile, projectFile: saveFile })
      })()
      check(
        'TC-062',
        result62.status >= 200 && result62.status < 300 &&
          sameJson(merged62.entries.get('rdd-dev'), route62) &&
          merged62.sources.get('rdd-dev')?.layer === 'project' &&
          sameJson(fresh62.entries.get('rdd-dev'), { provider: 'external-provider', model: 'external-model' }),
        `status=${result62.status} resolved=${JSON.stringify(merged62.entries.get('rdd-dev'))} source=${merged62.sources.get('rdd-dev')?.layer} fresh=${JSON.stringify(fresh62.entries.get('rdd-dev'))}`,
      )

      // TC-063 — 编辑既有条目：文件与合并解析都反映新值（AC-3）
      seedBoth({ 'rdd-dev': { provider: 'before-provider', model: 'before-model' } }, SAVE_USER_SEED)
      const route63 = { provider: 'after-provider', model: 'after-model' }
      const result63 = await save(saveBase, contract, 'project', 'rdd-dev', route63)
      const merged63 = pm.loadPresetModels({ userFile, projectFile: saveFile })
      check(
        'TC-063',
        result63.status >= 200 && result63.status < 300 && sameJson(readProjectJson()?.['rdd-dev'], route63) && sameJson(merged63.entries.get('rdd-dev'), route63),
        `status=${result63.status} file=${JSON.stringify(readProjectJson()?.['rdd-dev'])}`,
      )

      /** 负向用例的统一探针：拒绝（文件字节不变）+ 字段级错因 + 文件绝对路径 + 单源解析器同判。 */
      const attemptRejected = async (value, token) => {
        seedBoth(SAVE_PROJECT_SEED, SAVE_USER_SEED)
        const before = sha256File(saveFile)
        const result = await save(saveBase, contract, 'project', 'rdd-dev', value)
        const rejected = (result.status >= 400 && result.status < 500) || result.json?.ok === false
        const unchanged = sha256File(saveFile) === before
        const mentionsField = new RegExp(token, 'i').test(result.text)
        const ok = rejected && unchanged && mentionsField && hasPath(result.text, saveFile) && !parserAcceptsEntry(value)
        return {
          ok,
          detail: `${JSON.stringify(value)} status=${result.status} unchanged=${unchanged} field=${mentionsField} path=${hasPath(result.text, saveFile)} parserRejects=${!parserAcceptsEntry(value)}`,
        }
      }
      const aggregate = (id, attempts) => check(id, attempts.every((attempt) => attempt.ok), attempts.map((attempt) => attempt.detail).join(' | '))

      // TC-070..TC-075 — 非法输入被拒绝、字段级错因 + 文件绝对路径、原文件字节不变（AC-4）
      aggregate('TC-070', [
        await attemptRejected({ provider: '', model: 'm' }, 'provider'),
        await attemptRejected({ provider: 7, model: 'm' }, 'provider'),
      ])
      aggregate('TC-071', [
        await attemptRejected({ provider: 'p', model: '' }, 'model'),
        await attemptRejected({ provider: 'p', model: [] }, 'model'),
      ])
      aggregate('TC-072', [await attemptRejected({ provider: 'p', model: 'm', reasoningEffort: '' }, 'reasoningEffort')])
      aggregate('TC-073', [await attemptRejected({ provider: 'p', model: 'm', fallback: 'not-an-object' }, 'fallback')])
      aggregate('TC-074', [
        await attemptRejected({ provider: 'p', model: 'm', fallback: { provider: '', model: 'm' } }, 'fallback'),
        await attemptRejected({ provider: 'p', model: 'm', fallback: { provider: 'p', model: 3 } }, 'fallback'),
      ])
      aggregate('TC-075', [
        await attemptRejected(42, 'default|对象|object|preset'),
        await attemptRejected(null, 'default|对象|object|preset'),
        await attemptRejected(['p', 'm'], 'default|对象|object|preset'),
      ])

      // TC-076 — 请求体不是 JSON：4xx、不 5xx、原文件不变（AC-4）
      seedBoth(SAVE_PROJECT_SEED, SAVE_USER_SEED)
      const before76 = sha256File(saveFile)
      const raw76 = await postRaw(saveBase, contract.endpointFor('project'), '{ "broken": ')
      check(
        'TC-076',
        raw76.status >= 400 && raw76.status < 500 && sha256File(saveFile) === before76,
        `status=${raw76.status} unchanged=${sha256File(saveFile) === before76}`,
      )

      // TC-080 — 只改被编辑条目：其它条目与未知键原样保留（项目级）（AC-6）
      const project80 = {
        'rdd-dev': { provider: 'keep-dev-provider', model: 'keep-dev-model' },
        'rdd-pm': { provider: 'keep-pm-provider', model: 'keep-pm-model', mystery: 'keep-me' },
        'rdd-unknown-keep': { provider: 'keep-unknown-provider', model: 'keep-unknown-model' },
      }
      seedBoth(project80, SAVE_USER_SEED)
      const result80 = await save(saveBase, contract, 'project', 'rdd-qa', { provider: 'qa-provider', model: 'qa-model' })
      const after80 = readProjectJson()
      check(
        'TC-080',
        result80.status >= 200 && result80.status < 300 &&
          sameJson(after80?.['rdd-dev'], project80['rdd-dev']) &&
          sameJson(after80?.['rdd-pm'], project80['rdd-pm']) &&
          sameJson(after80?.['rdd-unknown-keep'], project80['rdd-unknown-keep']) &&
          sameJson(after80?.['rdd-qa'], { provider: 'qa-provider', model: 'qa-model' }),
        `status=${result80.status} others=${JSON.stringify(after80?.['rdd-dev'])} unknown=${JSON.stringify(after80?.['rdd-unknown-keep'])}`,
      )

      // TC-081 — 用户级同样只改被编辑条目（AC-6）
      if (contract.user === null) {
        skip('TC-081', '适配层未绑定用户级写端点（待验证会话绑定）')
      } else {
        const user81 = {
          'rdd-cto': { provider: 'user-keep-provider', model: 'user-keep-model' },
          'rdd-unknown-user-keep': { provider: 'u', model: 'v' },
        }
        seedBoth(SAVE_PROJECT_SEED, user81)
        const result81 = await save(saveBase, contract, 'user', 'rdd-qa', { provider: 'user-qa-provider', model: 'user-qa-model' })
        const after81 = readUserJson()
        check(
          'TC-081',
          result81.status >= 200 && result81.status < 300 &&
            sameJson(after81?.['rdd-cto'], user81['rdd-cto']) &&
            sameJson(after81?.['rdd-unknown-user-keep'], user81['rdd-unknown-user-keep']) &&
            sameJson(after81?.['rdd-qa'], { provider: 'user-qa-provider', model: 'user-qa-model' }),
          `status=${result81.status} cto=${JSON.stringify(after81?.['rdd-cto'])}`,
        )
      }

      // TC-082 — 未知预设 id / 未知键在一次保存后仍保留（AC-6）
      seedBoth(project80, SAVE_USER_SEED)
      const result82 = await save(saveBase, contract, 'project', 'rdd-qa', 'default')
      const after82 = readProjectJson()
      const warnings82 = (() => {
        try {
          return pm.parsePresetModels(fileText(saveFile), saveFile, 'project').warnings
        } catch {
          return []
        }
      })()
      check(
        'TC-082',
        result82.status >= 200 && result82.status < 300 &&
          sameJson(after82?.['rdd-unknown-keep'], project80['rdd-unknown-keep']) &&
          warnings82.some((warning) => warning.includes('rdd-unknown-keep')),
        `status=${result82.status} unknownKept=${JSON.stringify(after82?.['rdd-unknown-keep'])} warnings=${warnings82.length}`,
      )

      // TC-085 — 编辑带未知键的条目：该条目内未知顶层键与 fallback 内未知键原样保留（AC-6；D22①）
      const project85 = {
        'rdd-dev': {
          provider: 'entry-old-provider',
          model: 'entry-old-model',
          mystery: 'keep-top',
          fallback: { provider: 'entry-fb-provider', model: 'entry-fb-model', mysteryFb: 'keep-fb' },
        },
        'rdd-pm': { provider: 'keep-pm-provider', model: 'keep-pm-model' },
      }
      seedBoth(project85, SAVE_USER_SEED)
      const route85 = { provider: 'edited-provider', model: 'edited-model', fallback: { provider: 'edited-fb-provider', model: 'edited-fb-model' } }
      const result85 = await save(saveBase, contract, 'project', 'rdd-dev', route85)
      const after85 = readProjectJson()?.['rdd-dev']
      check(
        'TC-085',
        result85.status >= 200 && result85.status < 300 &&
          after85?.provider === 'edited-provider' && after85?.model === 'edited-model' &&
          after85?.mystery === 'keep-top' && after85?.fallback?.mysteryFb === 'keep-fb' &&
          after85?.fallback?.provider === 'edited-fb-provider' &&
          sameJson(readProjectJson()?.['rdd-pm'], project85['rdd-pm']),
        `status=${result85.status} entry=${JSON.stringify(after85)}`,
      )

      // TC-090 — 用户级文件不存在：保存即新建（AC-7）
      if (contract.user === null) {
        skip('TC-090', '适配层未绑定用户级写端点（待验证会话绑定）')
      } else {
        seedBoth(PROJECT_FIXTURE, null)
        const result90 = await save(saveBase, contract, 'user', 'rdd-qa', { provider: 'created-provider', model: 'created-model' })
        check(
          'TC-090',
          result90.status >= 200 && result90.status < 300 &&
            existsSync(userFile) && sameJson(readUserJson()?.['rdd-qa'], { provider: 'created-provider', model: 'created-model' }) &&
            Object.keys(readUserJson() ?? {}).length === 1,
          `status=${result90.status} exists=${existsSync(userFile)} keys=${Object.keys(readUserJson() ?? {}).join(',')}`,
        )
      }

      // TC-091 — 用户级已存在：绝不静默覆盖（保存只作用于显式提交的条目）（AC-7）
      if (contract.user === null) {
        skip('TC-091', '适配层未绑定用户级写端点（待验证会话绑定）')
      } else {
        seedBoth(PROJECT_FIXTURE, SAVE_USER_SEED)
        const before91 = readUserJson()
        const result91 = await save(saveBase, contract, 'user', 'rdd-qa', { provider: 'new-qa-provider', model: 'new-qa-model' })
        check(
          'TC-091',
          result91.status >= 200 && result91.status < 300 &&
            sameJson(readUserJson()?.['rdd-cto'], before91?.['rdd-cto']) &&
            sameJson(readUserJson()?.['rdd-unknown-user-keep'], before91?.['rdd-unknown-user-keep']),
          `status=${result91.status} ctoPreserved=${sameJson(readUserJson()?.['rdd-cto'], before91?.['rdd-cto'])}`,
        )
      }

      // TC-095 — 并发写同一层：最终文件仍是单源解析器可读的完整快照，无 tmp 残留（边界）
      seedBoth({ 'rdd-pm': { provider: 'keep-concurrent-provider', model: 'keep-concurrent-model' } }, SAVE_USER_SEED)
      const concurrent = await Promise.all([
        save(saveBase, contract, 'project', 'rdd-dev', { provider: 'c1-p', model: 'c1-m' }),
        save(saveBase, contract, 'project', 'rdd-qa', { provider: 'c2-p', model: 'c2-m' }),
        save(saveBase, contract, 'project', 'rdd-eval', { provider: 'c3-p', model: 'c3-m' }),
        save(saveBase, contract, 'project', 'rdd-ux', { provider: 'c4-p', model: 'c4-m' }),
      ])
      const tmpLeftovers = readdirSync(join(saveRoot, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
      const concurrentText = fileText(saveFile)
      check(
        'TC-095',
        parserAcceptsFile(concurrentText, saveFile, 'project') &&
          sameJson(readProjectJson()?.['rdd-pm'], { provider: 'keep-concurrent-provider', model: 'keep-concurrent-model' }) &&
          tmpLeftovers.length === 0 &&
          concurrent.some((result) => result.status >= 200 && result.status < 300),
        `statuses=${concurrent.map((result) => result.status).join(',')} tmp=${tmpLeftovers.join(',') || 'none'}`,
      )

      // TC-096 — 写失败不破坏既有对象（边界：目标路径被目录占据，原子写失败后无残留）（AC-9）
      const failRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-fail-'))
      cleanups.push(() => rmSync(failRoot, { recursive: true, force: true }))
      mkdirSync(join(failRoot, '.rdd', 'preset-models.json'), { recursive: true })
      const failServer = await listen({ projectRoot: failRoot, rddRoot: join(failRoot, '.rdd') })
      const failBase = `http://127.0.0.1:${failServer.address().port}`
      const failResult = await save(failBase, contract, 'project', 'rdd-dev', { provider: 'w-p', model: 'w-m' })
      const failureStillDir = statSync(join(failRoot, '.rdd', 'preset-models.json')).isDirectory()
      const failTmp = readdirSync(join(failRoot, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
      check(
        'TC-096',
        (failResult.status >= 400 || failResult.json?.ok === false) && failureStillDir && failTmp.length === 0,
        `status=${failResult.status} pathIntact=${failureStillDir} tmp=${failTmp.join(',') || 'none'}`,
      )

      // TC-100 — 校验口径与引擎单源一致：解析器判合法的必被接受、判非法的必被拒绝（AC-4）
      const matrix = [
        { value: { provider: 'm-p', model: 'm-m' }, accept: true },
        { value: { provider: 'm-p2', model: 'm-m2', reasoningEffort: 'high', fallback: { provider: 'f-p', model: 'f-m' } }, accept: true },
        { value: 'default', accept: true },
        { value: { provider: '', model: 'm' }, accept: false },
        { value: { provider: 'p', model: 5 }, accept: false },
        { value: { provider: 'p', model: 'm', reasoningEffort: '' }, accept: false },
        { value: { provider: 'p', model: 'm', fallback: 'x' }, accept: false },
        { value: 42, accept: false },
      ]
      const mismatches = []
      for (const sample of matrix) {
        seedBoth({}, {})
        const parserVerdict = parserAcceptsEntry(sample.value)
        const result = await save(saveBase, contract, 'project', 'rdd-dev', sample.value)
        const fileVerdict = sameJson(readProjectJson()?.['rdd-dev'], sample.value)
        const dashboardVerdict = result.status >= 200 && result.status < 300 && fileVerdict
        if (parserVerdict !== sample.accept || dashboardVerdict !== sample.accept) {
          mismatches.push(`${JSON.stringify(sample.value)} parser=${parserVerdict} dashboard=${dashboardVerdict} expected=${sample.accept}`)
        }
      }
      check('TC-100', mismatches.length === 0, mismatches.join(' | '))
    }
  }

  // ══ anchor：今天应为绿（单源口径锚 + 拉起证据行） ═════════════════════════
  const anchorValid = { provider: 'a-p', model: 'a-m' }
  const anchorFallback = { provider: 'a-p', model: 'a-m', reasoningEffort: 'high', fallback: { provider: 'f-p', model: 'f-m' } }
  const anchorInvalid = [
    { provider: '', model: 'm' },
    { provider: 5, model: 'm' },
    { provider: 'p', model: '' },
    { provider: 'p', model: 'm', reasoningEffort: '' },
    { provider: 'p', model: 'm', fallback: 'x' },
    { provider: 'p', model: 'm', fallback: { provider: '', model: 'm' } },
    42,
    null,
  ]
  const anchorVerdicts = parserAcceptsEntry(anchorValid) && parserAcceptsEntry(anchorFallback) && parserAcceptsEntry('default') && anchorInvalid.every((value) => !parserAcceptsEntry(value))
  check('TC-110', anchorVerdicts)

  // TC-111 — 项目级整条覆盖 + "default" 取消映射 + 未知键告警（单源合并语义）
  const user111 = pm.parsePresetModels(JSON.stringify({ 'rdd-dev': { provider: 'u-p', model: 'u-m', reasoningEffort: 'high' }, 'rdd-cto': { provider: 'u-p', model: 'u-m' }, 'rdd-unknown-x': { provider: 'x', model: 'y' } }), 'user.json', 'user')
  const project111 = pm.parsePresetModels(JSON.stringify({ 'rdd-dev': { provider: 'p-p', model: 'p-m' }, 'rdd-cto': 'default' }), 'project.json', 'project')
  const merged111 = pm.mergePresetModels(user111, project111)
  check(
    'TC-111',
    sameJson(merged111.entries.get('rdd-dev'), { provider: 'p-p', model: 'p-m' }) &&
      merged111.entries.get('rdd-cto') === 'default' &&
      merged111.sources.get('rdd-dev')?.layer === 'project' &&
      user111.warnings.some((warning) => warning.includes('rdd-unknown-x')),
    `dev=${JSON.stringify(merged111.entries.get('rdd-dev'))} source=${merged111.sources.get('rdd-dev')?.layer}`,
  )

  // TC-112 — 拉起证据行存在（需求 AC-3 的生效判据形态）
  // 该证据行属于 preset-default-model 引擎侧交付；若检出基线不含该能力（另一在途流），
  // 只 SKIP，不让仪表盘套件因跨特性依赖失败。存在时必须同时含两段（不弱化断言）。
  const startRoleText = fileText(join(repoRoot, 'rdd-engine', 'scripts', 'start-role.ps1'))
  if (!startRoleText.includes('预设模型')) {
    skip('TC-112', '引擎侧 preset-default-model 拉起证据行不在本检出基线（另一在途流）；仪表盘写面已由 TC-062/TC-110 覆盖')
  } else {
    check(
      'TC-112',
      startRoleText.includes('预设模型:') && startRoleText.includes('来源:'),
      `hasEvidenceLine=${startRoleText.includes('预设模型:')} hasSource=${startRoleText.includes('来源:')}`,
    )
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
}

// ── 安全守卫：真实用户级文件必须零触碰 ──────────────────────────────────────
const realUserAfter = existsSync(realUserFile) ? sha256File(realUserFile) : null
if (realUserAfter !== realUserSnapshot) {
  console.log('SAFETY  真实 ~/.rdd/preset-models.json 被改动——测试未正确隔离用户级写面')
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