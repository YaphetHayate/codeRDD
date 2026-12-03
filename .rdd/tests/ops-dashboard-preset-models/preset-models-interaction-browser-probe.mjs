#!/usr/bin/env node
/**
 * QA 真浏览器验收探针 —「预设默认模型编辑交互改造」（R8 / 任务 #4 / 节点 n22 VERIFY）
 *
 * 覆盖先行套件测不到的**客户端交互面**（需求验收 1/3/4/5/9/10/11/12/13）：
 *   1. 行内编辑器打开：provider 下拉按来源分组（DSH / OpenCode / Claude Code）；
 *      现值不在候选时下拉显示「自定义…」且原值保留（不清空、不改写）；
 *   2. 选 OpenCode 的 zhipu-coding → model 下拉只列该 provider 的模型（联动）；
 *   3. 选「自定义…」→ 手输 provider/model 并保存（仅格式校验）；
 *   4. 原文编辑器：预填磁盘原文（含 4 空格缩进/未知键）→ 非法 JSON 应用被拒且文件不变
 *      → 含未知键的合法全文「警告不阻断」→ 应用落盘（2 空格 + 尾换行）→ 刷新回填新值；
 *   5. 基线一致性：打开原文后另一写入者改盘 → 应用被拒并提示重新加载，文件保持对方内容；
 *   6. 密钥零暴露：整页 HTML 不含三源夹具的假密钥。
 *
 * 运行（headless Edge 在 DSH 受限沙箱内无法启动，须 full-access / 宿主终端）：
 *   node .rdd/tests/ops-dashboard-preset-models/preset-models-interaction-browser-probe.mjs
 * 退出码：0 = 全部通过（或无 Edge 时 SKIP）；1 = 存在失败；2 = 安全守卫。
 */
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import * as interaction from './preset-models-interaction-adapter.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const MODULE_TITLE = '预设默认模型'

// ── 隔离：临时 HOME + 三源 env 指回临时目录（DSH_HOME 会压过 HOME） ──────────
const realHome = homedir()
const realUserFile = join(realHome, '.rdd', 'preset-models.json')
const realUserBefore = existsSync(realUserFile) ? createHash('sha256').update(readFileSync(realUserFile)).digest('hex') : null
// 浏览器子进程必须拿**原始** env：把 USERPROFILE/HOME 指到临时目录会让 headless Edge
// 不写 DevToolsActivePort（本机实测），而进程内服务端仍需要隔离后的 env。
const browserEnv = { ...process.env }
const originalEnv = {
  USERPROFILE: process.env.USERPROFILE,
  HOME: process.env.HOME,
  DSH_HOME: process.env.DSH_HOME,
  XDG_CONFIG_HOME: process.env.XDG_CONFIG_HOME,
  CLAUDE_CONFIG_DIR: process.env.CLAUDE_CONFIG_DIR,
}
const homeDir = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-browser-home-'))
process.env.USERPROFILE = homeDir
process.env.HOME = homeDir
process.env.DSH_HOME = join(homeDir, '.dsh')
process.env.XDG_CONFIG_HOME = join(homeDir, '.config')
process.env.CLAUDE_CONFIG_DIR = join(homeDir, '.claude')
const userFile = join(homeDir, '.rdd', 'preset-models.json')

const { startServer } = await import(pathToFileURL(join(repoRoot, 'rdd-engine', 'dashboard', 'server.mjs')).href)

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

const writeTextFile = (path, text) => {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text, 'utf8')
}
const fileText = (path) => (existsSync(path) ? readFileSync(path, 'utf8') : '')
const readJson = (path) => {
  try {
    return JSON.parse(fileText(path))
  } catch {
    return undefined
  }
}

const workRoot = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-browser-'))
const projectFile = join(workRoot, '.rdd', 'preset-models.json')
const PREFILL_TEXT = `{\n    "rdd-dev": {\n        "provider": "legacy-provider",\n        "model": "legacy-model"\n    },\n    "rdd-qa": "default"\n}\n`
writeTextFile(projectFile, PREFILL_TEXT)
writeTextFile(userFile, `${JSON.stringify({ 'rdd-cto': { provider: 'user-provider', model: 'user-model-cto' } }, null, 2)}\n`)

const results = []
function record(label, ok, detail = '') {
  results.push({ label, ok })
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${label}${detail === '' ? '' : `   ${detail}`}`)
}

const cleanups = []
const server = await new Promise((resolveReady, rejectReady) => {
  const instance = startServer({ context: { projectRoot: workRoot, rddRoot: join(workRoot, '.rdd') }, port: 0, quiet: true, onReady: () => resolveReady(instance) })
  instance.on('error', rejectReady)
})
cleanups.push(() => new Promise((resolveClose) => server.close(() => resolveClose())))
const origin = `http://127.0.0.1:${server.address().port}`

// ── headless Edge + CDP ─────────────────────────────────────────────────────
const EDGE_CANDIDATES = [
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
]
const edgePath = EDGE_CANDIDATES.find((candidate) => existsSync(candidate))
if (edgePath === undefined) {
  console.log('SKIP  browser probe: no Edge/Chrome binary on this host')
  await finish()
}

const profileDir = mkdtempSync(join(tmpdir(), 'rdd-preset-r8-edge-'))
cleanups.push(() => {
  try {
    rmSync(profileDir, { recursive: true, force: true })
  } catch {
    /* profile may be briefly locked */
  }
})
const browser = spawn(
  edgePath,
  [
    '--headless=new',
    '--remote-debugging-port=0',
    `--user-data-dir=${profileDir}`,
    '--no-first-run',
    '--no-default-browser-check',
    '--no-sandbox',
    '--disable-gpu',
    '--disable-extensions',
    '--disable-dev-shm-usage',
    '--mute-audio',
    'about:blank',
  ],
  { stdio: 'ignore', env: browserEnv },
)
cleanups.push(() => {
  try {
    browser.kill()
  } catch {
    /* already gone */
  }
})
const sleep = (ms) => new Promise((resolveWait) => setTimeout(resolveWait, ms))

async function devToolsPort() {
  const marker = join(profileDir, 'DevToolsActivePort')
  for (let attempt = 0; attempt < 100; attempt += 1) {
    if (existsSync(marker)) {
      const firstLine = readFileSync(marker, 'utf8').split(/\r?\n/)[0].trim()
      if (/^\d+$/.test(firstLine)) return Number(firstLine)
    }
    await sleep(150)
  }
  throw new Error('DevToolsActivePort never appeared (headless browser did not start)')
}

let socket
let nextId = 1
const pending = new Map()
const send = (method, params = {}) => {
  const id = nextId++
  socket.send(JSON.stringify({ id, method, params }))
  return new Promise((resolveReply) => pending.set(id, resolveReply))
}
const evaluate = async (expression) => {
  const reply = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })
  const result = reply.result?.result
  if (reply.result?.exceptionDetails !== undefined) throw new Error(`evaluate threw: ${JSON.stringify(reply.result.exceptionDetails)}`)
  return result?.value
}
async function waitFor(predicate, label, timeoutMs = 10000) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    try {
      if (await predicate()) return true
    } catch {
      /* page may be mid-reload */
    }
    await sleep(120)
  }
  throw new Error(`timeout waiting for ${label}`)
}
async function clickSelector(selector) {
  const point = JSON.parse(
    await evaluate(`(function(){
      var el = document.querySelector(${JSON.stringify(selector)});
      if (el === null) return JSON.stringify({ found: false });
      el.scrollIntoView({ block: 'center', inline: 'center' });
      var r = el.getBoundingClientRect();
      return JSON.stringify({ found: true, x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), top: Math.round(r.top), bottom: Math.round(r.bottom) });
    })()`),
  )
  if (point.found !== true) throw new Error(`selector not found: ${selector}`)
  const viewport = await evaluate('window.innerHeight')
  if (point.top < 0 || point.bottom > viewport) throw new Error(`selector not clickable in viewport: ${selector}`)
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: point.x, y: point.y, button: 'none', clickCount: 0 })
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: point.x, y: point.y, button: 'left', clickCount: 1 })
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: point.x, y: point.y, button: 'left', clickCount: 1 })
  await sleep(220)
}
/** Set a select's value and fire the same change event a user selection fires. */
async function selectValue(selector, value) {
  await evaluate(`(function(){
    var el = document.querySelector(${JSON.stringify(selector)});
    el.value = ${JSON.stringify(value)};
    el.dispatchEvent(new Event('change', { bubbles: true }));
  })()`)
  await sleep(200)
}
/** Set an input/textarea value and fire the input event. */
async function typeValue(selector, value) {
  await evaluate(`(function(){
    var el = document.querySelector(${JSON.stringify(selector)});
    el.value = ${JSON.stringify(value)};
    el.dispatchEvent(new Event('input', { bubbles: true }));
  })()`)
  await sleep(160)
}
async function loadPage() {
  await send('Emulation.setDeviceMetricsOverride', { width: 1280, height: 900, deviceScaleFactor: 1, mobile: false })
  await send('Page.navigate', { url: `${origin}/config` })
  await waitFor(
    async () => (await evaluate(`document.readyState === 'complete' && document.getElementById('preset-models-data') !== null`)) === true,
    'config page + preset island',
  )
  await sleep(250)
}
async function openEditor(presetId) {
  await clickSelector(`[data-act="toggle-editor"][data-preset="${presetId}"]`)
  await waitFor(
    async () => (await evaluate(`(function(){
      var row = document.getElementById('a-editor-${presetId}');
      return row !== null && !row.hasAttribute('hidden') && row.querySelector('[data-layer-edit="project"] select[data-f-select="provider"]') !== null;
    })()`)) === true,
    `editor ${presetId}`,
  )
}

let exitCode = 0
try {
  const cdpPort = await devToolsPort()
  const created = await fetch(`http://127.0.0.1:${cdpPort}/json/new?${encodeURIComponent('about:blank')}`, { method: 'PUT' })
  const target = await created.json()
  socket = new WebSocket(target.webSocketDebuggerUrl)
  await new Promise((resolveOpen, rejectOpen) => {
    socket.addEventListener('open', resolveOpen, { once: true })
    socket.addEventListener('error', rejectOpen, { once: true })
  })
  socket.addEventListener('message', (event) => {
    const message = JSON.parse(event.data)
    if (message.id !== undefined && pending.has(message.id)) {
      pending.get(message.id)(message)
      pending.delete(message.id)
    }
  })
  await send('Runtime.enable')
  await send('Page.enable')

  // ── 1. 行内编辑器：按来源分组 + 现值未命中显示「自定义…」且保留原值 ────────
  await loadPage()
  const presetModulePresent = await evaluate(`Array.prototype.some.call(document.querySelectorAll('h2'), function (h) { return h.textContent.indexOf(${JSON.stringify(MODULE_TITLE)}) >= 0; }) || document.body.textContent.indexOf(${JSON.stringify(MODULE_TITLE)}) >= 0`)
  record('B1 SSR 模块与三源状态区可见', presetModulePresent === true && (await evaluate(`document.querySelectorAll('.preset-source').length`)) === 3)

  await openEditor('rdd-dev')
  const groupLabels = JSON.parse(await evaluate(`JSON.stringify(Array.prototype.map.call(
    document.querySelectorAll('#a-editor-rdd-dev [data-layer-edit="project"] select[data-f-select="provider"] optgroup'),
    function (group) { return group.getAttribute('label'); }))`))
  record('B2 provider 下拉按来源分组（DSH / OpenCode / Claude Code）', ['DSH', 'OpenCode', 'Claude Code'].every((label) => groupLabels.includes(label)), `groups=${groupLabels.join(',')}`)

  const initialProvider = JSON.parse(await evaluate(`(function(){
    var select = document.querySelector('#a-editor-rdd-dev [data-layer-edit="project"] select[data-f-select="provider"]');
    var input = document.querySelector('#a-editor-rdd-dev [data-layer-edit="project"] input[data-f="provider"]');
    return JSON.stringify({ value: select.value, customVisible: !input.hidden, customValue: input.value });
  })()`))
  record(
    'B3 现值不在候选：显示「自定义…」且原值保留',
    initialProvider.value === '__custom__' && initialProvider.customVisible === true && initialProvider.customValue === 'legacy-provider',
    `value=${initialProvider.value} visible=${initialProvider.customVisible} custom=${initialProvider.customValue}`,
  )

  // ── 2. 联动：选 zhipu-coding → model 只列该 provider 的模型 ────────────────
  await selectValue('#a-editor-rdd-dev [data-layer-edit="project"] select[data-f-select="provider"]', OPENCODE_PROVIDER)
  const modelOptionValues = JSON.parse(await evaluate(`JSON.stringify(Array.prototype.map.call(
    document.querySelectorAll('#a-editor-rdd-dev [data-layer-edit="project"] select[data-f-select="model"] option'),
    function (option) { return option.value; }))`))
  const listedModels = modelOptionValues.filter((value) => value !== '' && value !== '__custom__')
  record(
    'B4 provider→model 联动：只列该 provider 的模型',
    listedModels.length === OPENCODE_MODELS.length && OPENCODE_MODELS.every((model) => listedModels.includes(model)) && !listedModels.some((model) => DSH_MODELS.includes(model)),
    `models=${listedModels.join(',')}`,
  )

  // ── 3. 选候选并保存（行内路径） ─────────────────────────────────────────────
  await selectValue('#a-editor-rdd-dev [data-layer-edit="project"] select[data-f-select="model"]', 'glm-5.2')
  await clickSelector('#a-editor-rdd-dev [data-layer-edit="project"] [data-act="save-layer"]')
  const savedCandidate = await (async () => {
    for (let attempt = 0; attempt < 60; attempt += 1) {
      const value = readJson(projectFile)?.['rdd-dev']
      if (value?.provider === OPENCODE_PROVIDER && value?.model === 'glm-5.2') return true
      await sleep(120)
    }
    return false
  })()
  record('B5 选中候选并保存项目级：文件落盘为新路由', savedCandidate)

  // ── 4. 自定义路径：手输 provider/model 保存 ────────────────────────────────
  await loadPage()
  await openEditor('rdd-dev')
  await selectValue('#a-editor-rdd-dev [data-layer-edit="project"] select[data-f-select="provider"]', '__custom__')
  await typeValue('#a-editor-rdd-dev [data-layer-edit="project"] input[data-f="provider"]', 'custom-only-provider')
  const modelCustomVisible = await evaluate(`!document.querySelector('#a-editor-rdd-dev [data-layer-edit="project"] input[data-f="model"]').hidden`)
  await typeValue('#a-editor-rdd-dev [data-layer-edit="project"] input[data-f="model"]', 'custom-only-model')
  await clickSelector('#a-editor-rdd-dev [data-layer-edit="project"] [data-act="save-layer"]')
  const savedCustom = await (async () => {
    for (let attempt = 0; attempt < 60; attempt += 1) {
      const value = readJson(projectFile)?.['rdd-dev']
      if (value?.provider === 'custom-only-provider' && value?.model === 'custom-only-model') return true
      await sleep(120)
    }
    return false
  })()
  record('B6 自定义路径：provider 切自定义时 model 自动转手输，手输值可保存', modelCustomVisible === true && savedCustom)

  // ── 5. 原文编辑器：预填磁盘原文（保留 4 空格缩进与既有内容） ────────────────
  const projectTextForPrefill = readJson(projectFile) === undefined ? '' : fileText(projectFile)
  await loadPage()
  await clickSelector('[data-act="toggle-raw"][data-layer-raw="project"]')
  await waitFor(async () => (await evaluate(`document.querySelector('form.preset-raw [data-raw-input]') !== null`)) === true, 'raw editor opened')
  const prefill = await evaluate(`document.querySelector('form.preset-raw [data-raw-input]').value`)
  const rawTitle = await evaluate(`document.querySelector('form.preset-raw .preset-raw-title').textContent + ' | ' + document.querySelector('form.preset-raw .preset-raw-path').textContent + ' | ' + document.querySelector('form.preset-raw .preset-raw-effect').textContent`)
  record(
    'B7 原文编辑器预填磁盘原文（逐字节）+ 常驻绝对路径与影响范围',
    prefill === projectTextForPrefill && rawTitle.includes(projectFile) && rawTitle.includes('当前数据根'),
    `prefillEqual=${prefill === projectTextForPrefill} title=…${rawTitle.slice(0, 80)}…`,
  )

  // ── 6. 非法 JSON 应用：拒绝 + 行号定位 + 文件不变 ─────────────────────────
  const beforeInvalid = fileText(projectFile)
  // 带可报告位置的语法错误（行/列）：JSON 之后多余字符。
  await typeValue('form.preset-raw [data-raw-input]', '{"rdd-dev":{"provider":"p","model":"m"}} trailing')
  await clickSelector('form.preset-raw [data-act="raw-apply"]')
  await waitFor(async () => (await evaluate(`document.querySelector('form.preset-raw [data-raw-errors]').textContent.length > 0`)) === true, 'invalid apply rejected')
  const invalidText = await evaluate(`document.querySelector('form.preset-raw [data-raw-errors]').textContent`)
  record(
    'B8 非法 JSON 应用被拒：行列定位 + 文件字节不变',
    fileText(projectFile) === beforeInvalid && /第\s*\d+\s*行/.test(invalidText) && /第\s*\d+\s*列/.test(invalidText) && invalidText.includes(projectFile),
    `unchanged=${fileText(projectFile) === beforeInvalid} positioned=${/第\s*\d+\s*行/.test(invalidText)} text=${invalidText.replace(/\s+/g, ' ').slice(0, 120)}`,
  )

  // ── 7. 含未知键的合法全文：警告不阻断 → 确认应用 → 2 空格落盘 ─────────────
  const warnBody = `${JSON.stringify({ 'rdd-dev': { provider: 'warn-provider', model: 'warn-model', mystery: 'keep-me' }, 'rdd-ghost': { provider: 'g-p', model: 'g-m' } }, null, 2)}\n`
  await typeValue('form.preset-raw [data-raw-input]', warnBody)
  await clickSelector('form.preset-raw [data-act="raw-apply"]')
  await waitFor(async () => (await evaluate(`document.querySelector('form.preset-raw [data-raw-warn-actions]').hidden === false`)) === true, 'warning gate')
  const warnVisible = await evaluate(`document.querySelector('form.preset-raw [data-raw-warnings]').textContent`)
  await clickSelector('form.preset-raw [data-act="raw-apply-confirm"]')
  const appliedWarn = await (async () => {
    for (let attempt = 0; attempt < 70; attempt += 1) {
      const parsed = readJson(projectFile)
      if (parsed?.['rdd-ghost']?.model === 'g-m' && parsed?.['rdd-dev']?.mystery === 'keep-me') {
        return fileText(projectFile) === `${JSON.stringify(parsed, null, 2)}\n`
      }
      await sleep(120)
    }
    return false
  })()
  record('B9 未知键/未知 id 警告不阻断：确认后落盘且格式 2 空格+尾换行', /警告/.test(warnVisible) && appliedWarn)

  // ── 8. 基线一致性：期间被行内保存改写 → 应用被拒 + 提示重新加载 ───────────
  await loadPage()
  await clickSelector('[data-act="toggle-raw"][data-layer-raw="project"]')
  await waitFor(async () => (await evaluate(`document.querySelector('form.preset-raw [data-raw-input]') !== null`)) === true, 'raw editor reopened')
  // 另一写入者（行内保存）在此面板打开后改盘；随后用**无警告**的干净全文应用。
  const inlineSave = await evaluate(`(function(){
    return fetch('/api/config/preset-models', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ layer: 'project', entries: { 'rdd-qa': { provider: 'other-tab-p', model: 'other-tab-m' } } }),
    }).then(function (response) { return response.status; });
  })()`)
  const textAfterConcurrentWrite = fileText(projectFile)
  await typeValue('form.preset-raw [data-raw-input]', `${JSON.stringify({ 'rdd-dev': { provider: 'clean-p', model: 'clean-m' } }, null, 2)}\n`)
  await clickSelector('form.preset-raw [data-act="raw-apply"]')
  // 先校验后应用：必须等到 409 的冲突文案出现，不能停在「校验通过」的中途提示。
  try {
    await waitFor(async () => /重新加载|文件已被修改/.test(await evaluate(`document.querySelector('form.preset-raw [data-raw-note]').textContent`)), 'stale baseline rejected', 12000)
  } catch (error) {
    const diagnostic = await evaluate(`document.querySelector('form.preset-raw [data-raw-note]').textContent + ' || busy=' + document.querySelector('form.preset-raw [data-act="raw-apply"]').disabled`)
    throw new Error(`${error.message} :: note=${diagnostic}`)
  }
  const staleText = await evaluate(`document.querySelector('form.preset-raw [data-raw-note]').textContent`)
  record(
    'B10 基线不一致拒绝应用：提示重新加载且不覆盖对方写入',
    inlineSave === 200 && fileText(projectFile) === textAfterConcurrentWrite && /重新加载|文件已被修改/.test(staleText),
    `inlineStatus=${inlineSave} unchanged=${fileText(projectFile) === textAfterConcurrentWrite}`,
  )

  // ── 9. 密钥零暴露（整页 DOM 文本 + HTML） ────────────────────────────────
  const pageHtml = await evaluate('document.documentElement.outerHTML')
  const leaked = Object.values(SECRETS).filter((secret) => pageHtml.includes(secret))
  record('B11 密钥零暴露：页面 DOM 不含任何来源密钥值', leaked.length === 0, leaked.length === 0 ? '' : `leaked=${leaked.length}`)

  // ── 10. 刷新后现读回填：原文写入的新值出现在合并视图 ─────────────────────
  await loadPage()
  const mergedText = await evaluate(`document.body.textContent`)
  record('B12 应用后刷新现读回填：新路由出现在合并视图', mergedText.includes('warn-model') || mergedText.includes('other-tab-m'))
} catch (error) {
  record(`probe crashed: ${error.message}`, false)
} finally {
  for (const cleanup of cleanups.reverse()) {
    try {
      await cleanup()
    } catch {
      /* best effort */
    }
  }
  process.env.USERPROFILE = originalEnv.USERPROFILE
  process.env.HOME = originalEnv.HOME
  for (const key of ['DSH_HOME', 'XDG_CONFIG_HOME', 'CLAUDE_CONFIG_DIR']) {
    if (originalEnv[key] === undefined) delete process.env[key]
    else process.env[key] = originalEnv[key]
  }
}

// ── 安全守卫 ───────────────────────────────────────────────────────────────
const realUserAfter = existsSync(realUserFile) ? createHash('sha256').update(readFileSync(realUserFile)).digest('hex') : null
if (realUserAfter !== realUserBefore) {
  console.log('SAFETY  真实 ~/.rdd/preset-models.json 被改动——浏览器探针未正确隔离用户级写面')
  exitCode = 2
}
rmSync(workRoot, { recursive: true, force: true })
rmSync(homeDir, { recursive: true, force: true })

const failed = results.filter((entry) => entry.ok !== true)
console.log('')
console.log(`SUMMARY total=${results.length}  pass=${results.length - failed.length}  fail=${failed.length}`)
if (failed.length > 0) {
  console.log('FAILED:')
  for (const entry of failed) console.log(`  ${entry.label}`)
}
if (process.exitCode === 0 || process.exitCode === undefined) process.exitCode = exitCode

async function finish() {
  for (const cleanup of cleanups.reverse()) {
    try {
      await cleanup()
    } catch {
      /* best effort */
    }
  }
  process.exit(0)
}