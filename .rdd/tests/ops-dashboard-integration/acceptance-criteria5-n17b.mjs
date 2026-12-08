#!/usr/bin/env node
/**
 * ACCEPTANCE probe — 整体验收判据 5（#4 预设默认模型编辑交互改造）
 * archive 2026-12-02-ops-dashboard-project-home · 直交增量（n17 报告增补）
 *
 * 本轮验收口径（与 requirements/overview.md#整体验收判据 第 5 条逐项对应）：
 *   1. 真实服务 + **真实三源静态配置**（DSH / OpenCode / Claude Code）：来源区
 *      可见真实绝对路径与「如实」读取状态；候选（provider→models）与三源文件内容一致；
 *   2. 页面对真实来源的投影零密钥：页面 HTML / `/api/config` / 服务端日志不含
 *      真实来源文件中任何 secret 类字段的值（只比较、绝不打印）；
 *   3. 原文编辑器（项目级）真实走通：一次改多条 + 未知键 → 应用落盘（2 空格+尾换行）
 *      → 引擎单源 loadPresetModels 现读新值 → 刷新后页面与文件一致；
 *   4. 非法应用（provider 空）被拒 + 字段级定位 + 文件绝对路径 + 原文件字节不变；
 *      基线不一致被拒 + 提示重新加载 + 不覆盖对方写入；
 *   5. 把项目级文件手改坏（JSON 语法错）→ 页面仍 200、原文编辑器仍可打开
 *      （预填损坏原文）并修好（应用后文件合法、页面恢复）；
 *   6. 「自定义」非候选路由仍可保存（仅格式校验），引擎可解析；
 *   7. 隔离守卫（D41）：数据根与 HOME 均为临时目录，**绝不以本仓为数据根**；
 *      执行前后对真实 `<repo>/.rdd/preset-models.json`、真实 `~/.rdd/preset-models.json`
 *      与真实三源文件做 sha256 快照，证明零漂移。
 *
 * 说明：三源 env（DSH_HOME / XDG_CONFIG_HOME / CLAUDE_CONFIG_DIR）显式指向**真实**
 * 位置以读取本机 provider；这些文件在本轮全程只读。HOME/USERPROFILE 与数据根均为
 * 临时目录，所有写面只落在临时根。
 *
 * Run: node .rdd/tests/ops-dashboard-integration/acceptance-criteria5-n17b.mjs
 * Exit: 0 = 全绿；1 = 有 FAIL。
 */
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import * as interaction from '../ops-dashboard-preset-models/preset-models-interaction-adapter.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const results = []
const cleanups = []
let passCount = 0

function check(condition, name, detail = '') {
  if (condition) {
    passCount += 1
    results.push({ name, kind: 'PASS' })
    console.log(`PASS  ${name}`)
  } else {
    results.push({ name, kind: 'FAIL', detail })
    console.log(`FAIL  ${name}${detail === '' ? '' : `   ${detail}`}`)
  }
}
function sha256File(path) {
  return existsSync(path) ? createHash('sha256').update(readFileSync(path)).digest('hex') : null
}
function sha256Text(text) {
  return createHash('sha256').update(text).digest('hex')
}
function readText(path) {
  return existsSync(path) ? readFileSync(path, 'utf8') : ''
}
function writeText(path, text) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text, 'utf8')
}
function sameJson(left, right) {
  return JSON.stringify(left) === JSON.stringify(right)
}

/** 从真实三源文件里只提取「名字像密钥的字段值」（只用于比对，绝不打印）。 */
function collectSecretValues(paths) {
  const values = new Set()
  const secretKey = /(api[-_]?key|token|secret|authorization|password|auth[-_]?token)/i
  for (const path of paths) {
    if (!existsSync(path)) continue
    const text = readFileSync(path, 'utf8')
    for (const match of text.matchAll(/"([^"\n]+)"\s*:\s*"([^"\n]{8,})"/g)) {
      if (secretKey.test(match[1])) values.add(match[2])
    }
    for (const match of text.matchAll(/^\s*([A-Za-z0-9_.-]+)\s*:\s*([^\s#][^\n]*)$/gm)) {
      if (!secretKey.test(match[1])) continue
      const value = match[2].trim().replace(/^['"]|['"]$/g, '')
      if (value.length >= 8) values.add(value)
    }
  }
  // 过滤明显非密钥的占位/布尔/路径值，避免把普通文本当密钥误报。
  return [...values].filter((value) => !/^(true|false|null|Bearer|https?:)/i.test(value) && value.length >= 8)
}

async function main() {
  // ── 真实环境快照（在任何 env 覆盖之前） ────────────────────────────────────
  const realHome = homedir()
  const realDshHome = (process.env.DSH_HOME ?? '').trim() !== '' ? process.env.DSH_HOME.trim() : join(realHome, '.dsh')
  const realXdg = (process.env.XDG_CONFIG_HOME ?? '').trim() !== '' ? process.env.XDG_CONFIG_HOME.trim() : join(realHome, '.config')
  const realClaude = (process.env.CLAUDE_CONFIG_DIR ?? '').trim() !== '' ? process.env.CLAUDE_CONFIG_DIR.trim() : join(realHome, '.claude')
  const realSources = {
    dsh: join(realDshHome, 'profiles', 'web', 'cordis.patch.yml'),
    opencode: join(realXdg, 'opencode', 'opencode.jsonc'),
    claude: join(realClaude, 'settings.json'),
  }
  const repoPresetPath = join(repoRoot, '.rdd', 'preset-models.json')
  const realUserPresetPath = join(realHome, '.rdd', 'preset-models.json')
  const beforeSnapshot = {
    repoPreset: sha256File(repoPresetPath),
    repoPresetSize: existsSync(repoPresetPath) ? readFileSync(repoPresetPath).length : 0,
    repoPresetEntries: existsSync(repoPresetPath) ? Object.keys(JSON.parse(readFileSync(repoPresetPath, 'utf8'))).length : 0,
    userPreset: sha256File(realUserPresetPath),
    sources: Object.fromEntries(Object.entries(realSources).map(([key, path]) => [key, sha256File(path)])),
  }
  const secrets = collectSecretValues(Object.values(realSources))

  // 真实三源读取（在真实 env 下取值，作为页面「如实状态」的对照真值）
  const { readPresetModelCandidates } = await import(
    pathToFileURL(join(repoRoot, 'rdd-engine', 'dashboard', 'lib', 'readers', 'preset-model-sources.mjs')).href
  )
  const realCandidates = readPresetModelCandidates()
  console.log(`INFO  real sources: ${realCandidates.sources.map((s) => `${s.key}=${s.status}(${s.providers.length}p)`).join(' ')}; secret-values collected=${secrets.length}`)

  // ── 隔离：数据根 + HOME 临时；三源 env 指向真实位置（只读） ────────────────
  const originalEnv = {
    HOME: process.env.HOME,
    USERPROFILE: process.env.USERPROFILE,
    DSH_HOME: process.env.DSH_HOME,
    XDG_CONFIG_HOME: process.env.XDG_CONFIG_HOME,
    CLAUDE_CONFIG_DIR: process.env.CLAUDE_CONFIG_DIR,
  }
  const tempHome = mkdtempSync(join(tmpdir(), 'n17b-accept-home-'))
  const workRoot = mkdtempSync(join(tmpdir(), 'n17b-accept-work-'))
  cleanups.push(() => rmSync(tempHome, { recursive: true, force: true }))
  cleanups.push(() => rmSync(workRoot, { recursive: true, force: true }))
  mkdirSync(join(workRoot, '.rdd'), { recursive: true })
  process.env.HOME = tempHome
  process.env.USERPROFILE = tempHome
  process.env.DSH_HOME = realDshHome
  process.env.XDG_CONFIG_HOME = realXdg
  process.env.CLAUDE_CONFIG_DIR = realClaude

  const projectPresetPath = join(workRoot, '.rdd', 'preset-models.json')
  const userPresetPath = join(tempHome, '.rdd', 'preset-models.json')

  const { startServer } = await import(pathToFileURL(join(repoRoot, 'rdd-engine', 'dashboard', 'server.mjs')).href)
  const server = await new Promise((ready, reject) => {
    const instance = startServer({
      context: { projectRoot: workRoot, rddRoot: join(workRoot, '.rdd') },
      port: 0,
      quiet: true,
      userRoot: tempHome,
      onReady: () => ready(instance),
    })
    instance.on('error', reject)
  })
  cleanups.push(() => new Promise((done) => {
    if (typeof server.closeAllConnections === 'function') server.closeAllConnections()
    server.close(() => done())
  }))
  const origin = `http://127.0.0.1:${server.address().port}`

  const logs = interaction.captureProcessLogs()
  const getPage = async (path) => {
    const response = await fetch(origin + path)
    return { status: response.status, html: await response.text() }
  }
  const apiConfig = async () => {
    const response = await fetch(`${origin}/api/config`)
    return { status: response.status, text: await response.text() }
  }

  // ── 1. 来源区：真实三源路径 + 如实状态 + 候选一致 ─────────────────────────
  const config = await getPage('/config')
  check(config.status === 200, 'C5-01 GET /config 返回 200', `status=${config.status}`)
  const sourceRows = [...config.html.matchAll(/<li class="preset-source" data-source-key="([a-z]+)">([\s\S]*?)<\/li>/g)]
    .map((match) => ({ key: match[1], block: match[2] }))
  check(sourceRows.length === 3 && ['dsh', 'opencode', 'claude'].every((key) => sourceRows.some((row) => row.key === key)),
    'C5-02 页面列出三类来源（DSH / OpenCode / Claude Code）', `rows=${sourceRows.map((row) => row.key).join(',')}`)
  const hasPath = (text, absolutePath) => [absolutePath, absolutePath.replace(/\\/g, '/')]
    .some((variant) => text.toLowerCase().includes(variant.toLowerCase()))
  const pathVisible = Object.entries(realSources).every(([key, path]) => {
    const row = sourceRows.find((entry) => entry.key === key)
    return row !== undefined && hasPath(row.block, path)
  })
  check(pathVisible, 'C5-03 每个来源显示其真实文件的绝对路径')
  const statusLabel = (source) => {
    if (source.status === 'ok') return `已读取 ${source.providers.length} 个 provider`
    if (source.status === 'empty') return '文件存在 · 无候选'
    if (source.status === 'missing') return '文件不存在'
    return '读取或解析失败'
  }
  const statusTruthful = realCandidates.sources.every((source) => {
    const row = sourceRows.find((entry) => entry.key === source.key)
    return row !== undefined && row.block.includes(statusLabel(source))
  })
  check(statusTruthful, 'C5-04 读取状态与三源真实读取结果一致（read/empty/missing/error 不互相冒充）',
    realCandidates.sources.map((source) => `${source.key}=${source.status}->${statusLabel(source)}`).join(' | '))
  const surface = interaction.normalizeCandidateSurface(config.html)
  const realProviders = realCandidates.providers.map((provider) => provider.id)
  const missingProviders = realProviders.filter((id) => !surface.providers.has(id))
  const spot = realCandidates.providers.find((provider) => provider.id === 'qianwen-token-plan')
  const spotOk = spot === undefined || (surface.providers.get('qianwen-token-plan')?.models.has('deepseek-v4.1-flash-1017') ?? false)
  check(missingProviders.length === 0 && spotOk, 'C5-05 候选与三源文件内容一致（provider→models 全部入页面）',
    `real=${realProviders.length} missing=${missingProviders.join(',') || 'none'} spot=${spotOk}`)

  // ── 2. 真实来源密钥零暴露（页面 / 接口 / 日志） ────────────────────────────
  const configApi = await apiConfig()
  const leakInHtml = secrets.filter((value) => config.html.includes(value))
  const leakInApi = secrets.filter((value) => configApi.text.includes(value))
  const leakInLogs = secrets.filter((value) => logs.text().includes(value))
  check(leakInHtml.length === 0, 'C5-06 页面 HTML 不含真实来源文件内的任何密钥值', `leaked=${leakInHtml.length}/${secrets.length}`)
  check(leakInApi.length === 0, 'C5-07 /api/config 响应不含真实来源密钥值', `leaked=${leakInApi.length}/${secrets.length}`)
  check(leakInLogs.length === 0, 'C5-08 服务端日志不含真实来源密钥值', `leaked=${leakInLogs.length}/${secrets.length}`)

  // ── 3. 原文编辑器（项目级）：一次改多条 → 应用 → 引擎现读 → 刷新一致 ───────
  const appJs = readText(join(repoRoot, 'rdd-engine', 'dashboard', 'static', 'app.js'))
  const endpoints = interaction.discoverPresetEndpoints({ html: config.html, appJs })
  const contract = await interaction.bindRawApplyContract({
    origin,
    endpoints,
    level: 'project',
    reset: (text) => writeText(projectPresetPath, text),
    readText: () => readText(projectPresetPath),
    parseTarget: (text) => JSON.parse(text),
  })
  check(contract !== null, 'C5-09 原文应用端点绑定成功（写盘命中为准，非仅 2xx）')
  if (contract !== null) {
    // 多条目 + 未知键一次应用
    writeText(projectPresetPath, `${JSON.stringify({ 'rdd-dev': { provider: 'seed-p', model: 'seed-m' } }, null, 2)}\n`)
    const multiText = `${JSON.stringify({
      'rdd-dev': { provider: 'qianwen-token-plan', model: 'deepseek-v4.1-flash-1017', fallback: { provider: 'glm', model: 'glm-5.4' } },
      'rdd-qa': { provider: 'glm', model: 'glm-5.3-flash' },
      'rdd-cto': { provider: 'deepseek-official', model: 'deepseek-v4-pro' },
      'rdd-ghost': { provider: 'g-p', model: 'g-m' },
      'rdd-pm': { provider: 'custom-provider', model: 'custom-model', mystery: 'keep-me' },
    }, null, 2)}\n`
    const applyMulti = await interaction.applyRawText(origin, contract, multiText, readText(projectPresetPath))
    const diskAfter = readText(projectPresetPath)
    const normalized = `${JSON.stringify(JSON.parse(multiText), null, 2)}\n`
    check(applyMulti.status >= 200 && applyMulti.status < 300 && diskAfter === normalized,
      'C5-10 一次改多条 + 未知键：应用落盘为 2 空格缩进 + 尾换行，内容逐字段一致', `status=${applyMulti.status}`)

    const { loadPresetModels } = await import(pathToFileURL(join(repoRoot, 'dsh', 'shared', 'preset-models.ts')).href)
    const engineConfig = loadPresetModels({ userFile: userPresetPath, projectFile: projectPresetPath })
    const dev = engineConfig.entries.get('rdd-dev')
    const pm = engineConfig.entries.get('rdd-pm')
    check(dev?.provider === 'qianwen-token-plan' && dev?.model === 'deepseek-v4.1-flash-1017' &&
      dev?.fallback?.provider === 'glm' && engineConfig.entries.get('rdd-qa')?.model === 'glm-5.3-flash' &&
      engineConfig.entries.get('rdd-cto')?.model === 'deepseek-v4-pro' && pm?.model === 'custom-model',
      'C5-11 引擎单源 loadPresetModels 现读应用后的文件：多条新值 + 自定义路由全部生效',
      JSON.stringify({ dev, pm, warnings: engineConfig.warnings }))

    const refreshed = await getPage('/config')
    const refreshedShows = refreshed.status === 200 && refreshed.html.includes('deepseek-v4.1-flash-1017') &&
      refreshed.html.includes('glm-5.3-flash') && interaction.islandsContainText(refreshed.html, readText(projectPresetPath))
    check(refreshedShows, 'C5-12 刷新后页面与文件一致（合并视图新值 + 原文预填 = 磁盘原文）')

    // 非法应用：provider 空 → 字段级定位 + 路径 + 字节不变
    const beforeIllegal = readText(projectPresetPath)
    const illegalText = JSON.stringify({ 'rdd-dev': { provider: '', model: 'm' } })
    const applyIllegal = await interaction.applyRawText(origin, contract, illegalText, beforeIllegal)
    const located = /rdd-dev\.provider|rdd-dev.*provider/i.test(applyIllegal.text) && hasPath(applyIllegal.text, projectPresetPath)
    check((applyIllegal.status >= 400 && applyIllegal.status < 500) && located && readText(projectPresetPath) === beforeIllegal,
      'C5-13 非法应用被拒：字段级定位（rdd-dev.provider）+ 文件绝对路径，原文件字节不变',
      `status=${applyIllegal.status} located=${located}`)

    // 基线不一致：期间被别的写入者改写 → 拒绝 + 重新加载提示 + 不覆盖
    const baselineText = readText(projectPresetPath)
    const otherTabText = `${JSON.stringify({ 'rdd-dev': { provider: 'other-tab-p', model: 'other-tab-m' } }, null, 2)}\n`
    writeText(projectPresetPath, otherTabText)
    const staleText = `${JSON.stringify({ 'rdd-dev': { provider: 'stale-p', model: 'stale-m' } }, null, 2)}\n`
    const applyStale = await interaction.applyRawText(origin, contract, staleText, baselineText)
    const reloadHint = /重新加载|reload|重新载入/i.test(applyStale.text)
    check((applyStale.status >= 400 && applyStale.status < 500) && reloadHint && readText(projectPresetPath) === otherTabText,
      'C5-14 基线不一致拒绝应用：提示重新加载，且不覆盖对方写入',
      `status=${applyStale.status} hint=${reloadHint}`)

    // 把项目级文件手改坏 → 页面仍 200、原文编辑器可打开（预填损坏原文）→ 修好
    const brokenText = '{ "rdd-dev": '
    writeText(projectPresetPath, brokenText)
    const brokenPage = await getPage('/config')
    const brokenEntry = /编辑原文|修复原文|打开原文/.test(brokenPage.html)
    const brokenPrefill = brokenPage.html.includes(brokenText) || interaction.islandsContainText(brokenPage.html, brokenText)
    check(brokenPage.status === 200 && /文件非法/.test(brokenPage.html) && brokenEntry && brokenPrefill,
      'C5-15 文件手改坏：页面仍 200、「文件非法」可见、原文编辑器可打开并预填损坏原文',
      `status=${brokenPage.status} entry=${brokenEntry} prefill=${brokenPrefill}`)

    const fixedText = `${JSON.stringify({ 'rdd-dev': { provider: 'qianwen-token-plan', model: 'deepseek-v4.1-flash-1017' } }, null, 2)}\n`
    const applyFix = await interaction.applyRawText(origin, contract, fixedText, brokenText)
    const fixedPage = await getPage('/config')
    check(applyFix.status >= 200 && applyFix.status < 300 && sameJson(JSON.parse(readText(projectPresetPath)), JSON.parse(fixedText)) &&
      fixedPage.status === 200 && fixedPage.html.includes('deepseek-v4.1-flash-1017'),
      'C5-16 就地修复：应用修复后的全文 → 文件恢复合法且页面读回新值')

    // 自定义（非候选）路由仍可保存，引擎可解析（仅格式校验）
    const customText = `${JSON.stringify({ 'rdd-qa': { provider: 'not-in-any-candidate', model: 'hand-typed-model' } }, null, 2)}\n`
    const applyCustom = await interaction.applyRawText(origin, contract, customText, readText(projectPresetPath))
    const engineCustom = loadPresetModels({ userFile: userPresetPath, projectFile: projectPresetPath }).entries.get('rdd-qa')
    check(applyCustom.status >= 200 && applyCustom.status < 300 &&
      engineCustom?.provider === 'not-in-any-candidate' && engineCustom?.model === 'hand-typed-model',
      'C5-17 「自定义」非候选路由仍可保存（仅格式校验），引擎可解析')

    const finalLeak = secrets.filter((value) => logs.text().includes(value) || readText(projectPresetPath).includes(value))
    check(finalLeak.length === 0, 'C5-18 全部交互后仍零密钥（日志 / 落盘文件）', `leaked=${finalLeak.length}`)
  }
  logs.restore()

  // ── 4. 隔离守卫：真实文件前后零漂移 ────────────────────────────────────────
  const afterSnapshot = {
    repoPreset: sha256File(repoPresetPath),
    repoPresetSize: existsSync(repoPresetPath) ? readFileSync(repoPresetPath).length : 0,
    repoPresetEntries: existsSync(repoPresetPath) ? Object.keys(JSON.parse(readFileSync(repoPresetPath, 'utf8'))).length : 0,
    userPreset: sha256File(realUserPresetPath),
    sources: Object.fromEntries(Object.entries(realSources).map(([key, path]) => [key, sha256File(path)])),
  }
  check(beforeSnapshot.repoPreset === afterSnapshot.repoPreset && beforeSnapshot.repoPresetSize === afterSnapshot.repoPresetSize &&
    beforeSnapshot.repoPresetEntries === afterSnapshot.repoPresetEntries,
    `C5-19 真实仓 .rdd/preset-models.json 零漂移（sha256 前=后，${afterSnapshot.repoPresetSize}B / ${afterSnapshot.repoPresetEntries} 条）`,
    `before=${(beforeSnapshot.repoPreset ?? '').slice(0, 16)} after=${(afterSnapshot.repoPreset ?? '').slice(0, 16)}`)
  check(beforeSnapshot.userPreset === afterSnapshot.userPreset, 'C5-20 真实用户级 ~/.rdd/preset-models.json 零漂移',
    `before=${String(beforeSnapshot.userPreset).slice(0, 16)} after=${String(afterSnapshot.userPreset).slice(0, 16)}`)
  check(Object.keys(realSources).every((key) => beforeSnapshot.sources[key] === afterSnapshot.sources[key]),
    'C5-21 真实三源文件全程只读零漂移', JSON.stringify(afterSnapshot.sources))

  console.log(`INFO  real repo preset sha256=${afterSnapshot.repoPreset} size=${afterSnapshot.repoPresetSize} entries=${afterSnapshot.repoPresetEntries}`)
  const failed = results.filter((entry) => entry.kind === 'FAIL')
  console.log(`\nSUMMARY total=${results.length} pass=${passCount} fail=${failed.length}`)
  if (failed.length > 0) {
    for (const entry of failed) console.log(`  FAIL ${entry.name} ${entry.detail}`)
    process.exitCode = 1
  }
}

try {
  await main()
} finally {
  for (const cleanup of cleanups.reverse()) {
    try { await cleanup() } catch { /* best-effort */ }
  }
}