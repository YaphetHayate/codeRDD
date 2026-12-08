#!/usr/bin/env node
/**
 * 实机二轮取证探针 — 条带收起可达 / 浮窗长文本内滚动 / 浮窗单实例（DEV 直交 F-3）
 *
 * 三个问题的可观测判据（headless Edge 实测，非纸面推导）：
 *   ① 大树：把内联树滚到底后，「全部收起/展开」工具条仍 sticky 在滚动区顶部、
 *      条带头部（收起整树开关）仍在卡内可见 → 程序化点击「全部收起」行数下降；
 *   ② 长结论浮窗：460×600 外壳内 `.rdgt-ndBody` 可滚动（scrollHeight>clientHeight）、
 *      面板无横向溢出、footer 与身份带在外壳内可见；滚到底后两者仍可见；
 *   ③ 单实例：同一时刻只有一个详情浮窗（结构性证据 = smoke 的 openNodeDetail
 *      序列断言；本探针给出浮窗在 D18 位置的实机画面）。
 *
 * 运行：node .rdd/tests/goal-tree/live2-verify.mjs [--no-browser]
 *   前置：node scripts/build-dsh-goal-tree.mjs；需要 Edge/Chrome + DSH 检出（token CSS）。
 */

import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { spawn, spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import {
  REPO_ROOT,
  aggregateFixture,
  buildBridgeSpec,
  buildRun23,
  createSession,
  elements,
  loadClientFace,
  localeOf,
  textOf,
} from './tree-visual-harness.mjs'

const HERE = dirname(fileURLToPath(import.meta.url))
const FIXTURES = join(HERE, 'fixtures')
const NO_BROWSER = process.argv.includes('--no-browser')

/** The real transport, captured before loadClientFace replaces globalThis.fetch. */
const nativeFetch = globalThis.fetch
const harness = loadClientFace()
const face = harness.face
const t = localeOf()

// ── 夹具：23 节点普通树 + 12 任务桥接树 ──────────────────────────────────────

const run23 = buildRun23()
// 撑大普通树（≥60 节点），让 72vh/卡限高下必然出现内联滚动。
for (let index = 0; index < 40; index += 1) {
  run23.nodes.push({
    id: `n${100 + index}`,
    parent: 'n2',
    type: null,
    title: `大树子任务 ${index + 1}：滚动可达性验证`,
    task: '大树滚动验证',
    status: index % 4 === 0 ? 'claimed' : 'pending',
    depends_on: [],
  })
}
const plainFixture = await aggregateFixture(run23)
if (plainFixture.run === null) {
  console.error('FATAL 普通树夹具聚合失败（buildRun23）')
  process.exit(2)
}

/** buildBridgeSpec + 追加 10 个任务（12 任务的大桥接 run）。 */
function buildBigBridgeSpec() {
  const spec = buildBridgeSpec()
  spec.runId = 'tv-run-bridge-big'
  spec.manifest.run_id = spec.runId
  spec.bridge.run_id = spec.runId
  let nodeSeq = 100
  const statuses = ['done', 'claimed', 'pending', 'reported']
  for (let task = 3; task <= 12; task += 1) {
    const container = `nb${task}`
    spec.nodes.push({ id: container, parent: 'n1', type: 'sub', title: `任务 ${task}：大树滚动验证`, task: `任务 ${task}`, status: 'pending', depends_on: [] })
    const stages = {}
    for (const [stage, role] of [['CTO', 'CTO'], ['DEV', 'DEV'], ['QA', 'QA']]) {
      nodeSeq += 1
      const id = `nx${nodeSeq}`
      const status = statuses[(task + nodeSeq) % statuses.length]
      spec.nodes.push({ id, parent: container, title: `${role} ${task}`, task: `${role} ${task}`, status, claimed_by: status === 'claimed' ? role : null, depends_on: [] })
      stages[stage] = id
      spec.bridge.nodes[id] = { task_id: task, stage }
    }
    spec.bridge.tasks[String(task)] = {
      initial_group: ['CTO', 'DEV', 'QA'],
      stages,
      container,
      requirement: 'requirements/overview.md',
      dep_task_ids: [task - 1],
      title: `大树任务 ${task}`,
      nodes: [],
    }
  }
  spec.bridge.plan.stages = [{ id: 'S1', batches: Array.from({ length: 12 }, (_, index) => [index + 1]), acceptance_point: { node: null, status: 'planned' } }]
  return spec
}

const bridgeFixture = await aggregateFixture(buildBigBridgeSpec())
if (bridgeFixture.run === null) {
  console.error('FATAL 大桥接夹具聚合失败（buildBigBridgeSpec）')
  process.exit(2)
}

// ── 渲染 ────────────────────────────────────────────────────────────────────

function expandStrip(run) {
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  const head = elements(session.root, node => (node.props?.className ?? '').includes('rdgt-head'))[0]
  if (head === undefined) throw new Error('条带头部展开按钮缺失')
  session.click(head)
  session.rerender()
  return session.root
}

const plainRoot = expandStrip(plainFixture.run)
const bridgeRoot = expandStrip(bridgeFixture.run)

/**
 * A tree already collapsed through the real control (element-tree click), so the
 * static browser page can SHOW the collapsed state the click produces.
 * @returns the collapsed strip root.
 */
function collapsedRoot(run, kind) {
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  const head = elements(session.root, node => (node.props?.className ?? '').includes('rdgt-head'))[0]
  session.click(head)
  session.rerender()
  const barClass = kind === 'bridge' ? 'rdgt-bridgeBar' : 'rdgt-treeBar'
  const bar = elements(session.root, node => (node.props?.className ?? '').includes(barClass))[0]
  const toggle = elements(bar ?? session.root, node => (node.props?.className ?? '').includes('rdgt-treeToggle'))[0]
  if (toggle !== undefined) session.click(toggle)
  session.rerender()
  return session.root
}
const plainCollapsedRoot = collapsedRoot(plainFixture.run, 'plain')
const bridgeCollapsedRoot = collapsedRoot(bridgeFixture.run, 'bridge')

const longSettled = Array.from({ length: 8 }, (_, index) => `第 ${index + 1} 段结论：验收通过，账本回调、引用文件与认领会话身份三类证据齐备，可进入集成联调；未产出条目已如实标注，未裁定节点未伪装完成，剪枝分支保留理由。`).join('\n')
const history = Array.from({ length: 6 }, (_, index) => (index % 3 === 2
  ? {
      kind: 'audit', entryId: `L${10 + index}`, action: 'rotate', worker: 'QA',
      at: `2026-12-08T0${index}:00:00Z`, reason: '段耗尽，换代', from: 'reported', fromSegment: 1, toSegment: 2,
    }
  : {
      kind: 'report', entryId: `L${10 + index}`, worker: 'QA', verdict: 'done', confidence: 0.9,
      summary: `第 ${index + 1} 轮回报摘要：${'长摘要文本用于撑高时间线；'.repeat(3)}`,
      verification: '树形套件 34/34、详情套件 22/22、长文本在窗内滚动。',
      nextSuggestion: null, reportedAt: `2026-12-08T0${index}:00:00Z`, validation: 'valid',
      fullReport: { rel: 'reports/qa-verify.md', abs: '/repo/.rdd/changes/archive/x/reports/qa-verify.md', exists: true },
      citations: Array.from({ length: 3 }, (_unused, citation) => ({ rel: `reports/evidence-${citation}.md`, abs: `/repo/.rdd/changes/archive/x/reports/evidence-${citation}.md`, exists: citation !== 2 })),
      reworkReports: [],
    }))
const panelView = {
  id: 'n4', parent: 'n2', title: '长结论节点：浮窗内滚动验证（600+ 字结论 + 多轮返工时间线）', type: null, status: 'done',
  duty: 'qa', depth: 2, claimedBy: 'QA', claimSessionId: 'session-4f8dc23b-b865-4b3c-aeb0-b7d5d8387fad',
  claimedAt: '2026-12-08T01:00:00Z', reportedAt: '2026-12-08T02:00:00Z', settledAt: '2026-12-08T03:00:00Z', prunedAt: null,
  verdict: 'done', confidence: 0.95, settledNote: longSettled, prunedReason: null, note: null,
  docs: {
    goal: '完成「目标树展示优化」的 QA 阶段（验证）。', stage: 'VERIFY', duty: '（验证）',
    requirement: { rel: 'requirements/overview.md', abs: '/repo/.rdd/changes/archive/x/requirements/overview.md', exists: true },
    designs: [{ rel: 'design/tree-visual-rework-ux.md', abs: '/repo/.rdd/changes/archive/x/design/tree-visual-rework-ux.md', exists: true }],
    mockups: [],
  },
  history,
  latest: history[0],
}
const panelRoot = createSession(face.NodeDetailPanel, {
  view: panelView, error: null, runId: 'deliver-2026-12-02-ops-dashboard-project-home', updatedAt: Date.now(),
  session: { kind: 'open', sessionId: 'session-4f8dc23b-b865-4b3c-aeb0-b7d5d8387fad', title: 'QA · n4' },
  t, onOpenDoc: () => {}, onJump: () => {},
}).root
const floatRect = face.nodeDetailRect({ width: 1440, height: 900 })

/**
 * 元素树层验证「全部收起」控件确实生效（浏览器页是静态 DOM，onClick 不序列化；
 * 交互行为由 harness 的元素树点击验证，与 QA TC-112/TC-162 同口径）。
 * @returns {{before:number, after:number, toggleText:string}}
 */
function collapseBehavior(run, kind) {
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  const head = elements(session.root, node => (node.props?.className ?? '').includes('rdgt-head'))[0]
  session.click(head)
  session.rerender()
  const rowCount = () => (kind === 'bridge'
    ? elements(session.root, node => node.props?.['data-node-id'] !== undefined).length
    : elements(session.root, node => node.tag === 'li').length)
  const barClass = kind === 'bridge' ? 'rdgt-bridgeBar' : 'rdgt-treeBar'
  const bar = elements(session.root, node => (node.props?.className ?? '').includes(barClass))[0]
  const toggles = elements(bar ?? session.root, node => (node.props?.className ?? '').includes('rdgt-treeToggle'))
  const before = rowCount()
  const toggle = toggles[0]
  if (toggle === undefined) return { before, after: before, toggleText: '（缺失）' }
  session.click(toggle)
  session.rerender()
  return { before, after: rowCount(), toggleText: textOf(toggle) }
}

// ── HTML 序列化 ─────────────────────────────────────────────────────────────

function escapeHtml(value) {
  return String(value).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
}
function styleToCss(style) {
  if (style === null || typeof style !== 'object') return ''
  const unitless = new Set(['lineHeight', 'fontWeight', 'opacity', 'zIndex', 'flexGrow', 'flexShrink', 'order', 'zoom', 'columnCount'])
  return Object.entries(style)
    .filter(([, value]) => value !== null && value !== undefined && value !== false)
    .map(([key, value]) => {
      const prop = key.startsWith('--') ? key : key.replace(/[A-Z]/g, letter => `-${letter.toLowerCase()}`)
      const rendered = typeof value === 'number' && !unitless.has(key) && !key.startsWith('--') ? `${value}px` : String(value)
      return `${prop}:${rendered}`
    })
    .join(';')
}
function renderElementNode(node, out) {
  const voidTags = new Set(['area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'source', 'track', 'wbr'])
  if (node === null || node === undefined || node === false) return
  if (typeof node === 'string') { out.push(escapeHtml(node)); return }
  if (Array.isArray(node)) { for (const child of node) renderElementNode(child, out); return }
  if (!node || typeof node.tag !== 'string') return
  const props = node.props ?? {}
  const attrs = []
  for (const [key, value] of Object.entries(props)) {
    if (value === null || value === undefined || value === false) continue
    if (key === 'children' || key === 'onClick' || key === 'key' || key === 'ref') continue
    if (/^on[A-Z]/.test(key) || key === 'dangerouslySetInnerHTML') continue
    if (key === 'style') {
      const css = styleToCss(value)
      if (css !== '') attrs.push(`style="${escapeHtml(css)}"`)
      continue
    }
    const name = key === 'className' ? 'class' : key === 'htmlFor' ? 'for' : key
    if (value === true) attrs.push(name)
    else attrs.push(`${name}="${escapeHtml(value)}"`)
  }
  const tag = node.tag
  out.push(`<${tag}${attrs.length > 0 ? ` ${attrs.join(' ')}` : ''}>`)
  if (voidTags.has(tag)) return
  renderElementNode(node.children, out)
  out.push(`</${tag}>`)
}
const markup = root => { const out = []; renderElementNode(root, out); return out.join('') }

function tokenCss() {
  const checkout = [process.env.DSH_CHECKOUT, 'D:/YaphetHayate/projects/dsh/deepseek-harness', resolve(REPO_ROOT, '..', 'dsh', 'deepseek-harness')]
    .find(candidate => candidate !== undefined && existsSync(join(candidate, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css')))
  if (checkout === undefined) throw new Error('DSH_CHECKOUT 未解析到（token CSS 来源缺失）')
  return {
    tokens: readFileSync(join(checkout, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css'), 'utf8'),
    base: readFileSync(join(checkout, 'packages', 'client', 'web', 'src', 'base.css'), 'utf8'),
  }
}

function buildPageHtml() {
  const css = tokenCss()
  const pluginCss = harness.css()
  return `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>live2 — collapse reachability / panel scroll / single float</title>
<style>${css.tokens}</style>
<style>${css.base}</style>
<style>${pluginCss}</style>
<style>
html,body{margin:0;padding:0;background:var(--dsw-alias-bg-base,#fff)}
body{font-family:system-ui,-apple-system,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif}
#stage{position:relative;width:1440px;height:900px;overflow:hidden;background:var(--dsw-alias-bg-base,#f5f6f7)}
.case{position:absolute;inset:0;display:none}
.case.on{display:block}
.cap{position:absolute;left:16px;top:8px;margin:0;font:600 12px/18px system-ui;color:var(--dsw-alias-label-secondary,#61666b)}
.composer{position:absolute;left:24px;bottom:8px;width:780px;display:flex;flex-direction:column;gap:8px}
.floatShell{position:absolute;left:${floatRect.x}px;top:${floatRect.y}px;width:${floatRect.width}px;height:${floatRect.height}px;display:flex;flex-direction:column;overflow:hidden;border:1px solid var(--dsw-alias-border-l1,rgba(0,0,0,.16));border-radius:16px;background:var(--dsw-alias-bg-layer-2,#fff);box-shadow:0 18px 48px rgba(15,17,21,.18)}
.floatChrome{display:flex;align-items:center;gap:8px;height:36px;flex:none;padding:0 12px;border-bottom:1px solid var(--dsw-alias-border-l1,rgba(0,0,0,.12));background:var(--dsw-alias-bg-layer-1,#fff);color:var(--dsw-alias-label-secondary,#61666b);font-size:12px}
.floatChrome b{font-weight:600;color:var(--dsw-alias-label-primary,#0f1115)}
.floatBody{flex:1;min-height:0;overflow:hidden}
</style></head>
<body><div id="stage">
  <section class="case" id="casePlain">
    <p class="cap">问题 1 · 大树（23 节点）展开后滚到树底：工具条 sticky、头部收起开关仍可见可点</p>
    <div class="composer">${markup(plainRoot)}</div>
  </section>
  <section class="case" id="caseBridge">
    <p class="cap">问题 1 · 桥接大树（12 任务）展开后滚到底：工具条 sticky、头部收起开关仍可见可点</p>
    <div class="composer">${markup(bridgeRoot)}</div>
  </section>
  <section class="case" id="casePlainCollapsed">
    <p class="cap">问题 1 · 同一棵大树「全部收起」后（真实点击产物）：工具条与头部仍在位</p>
    <div class="composer">${markup(plainCollapsedRoot)}</div>
  </section>
  <section class="case" id="caseBridgeCollapsed">
    <p class="cap">问题 1 · 同一棵桥接大树「全部收起」后（真实点击产物）：节点行收敛为 1</p>
    <div class="composer">${markup(bridgeCollapsedRoot)}</div>
  </section>
  <section class="case" id="casePanel">
    <p class="cap">问题 2a · 长结论浮窗（460×600）：身份带固定、正文窗内滚动、footer 固定；单实例（仅此一个浮窗）</p>
    <div class="floatShell" id="floatShell">
      <div class="floatChrome"><b>n4 · 节点详情</b><span>${escapeHtml(panelView.title)}</span></div>
      <div class="floatBody" id="floatBody">${markup(panelRoot)}</div>
    </div>
  </section>
</div></body></html>`
}

// ── CDP 浏览器 ──────────────────────────────────────────────────────────────

function detectBrowser() {
  const candidates = [process.env.S1_BROWSER, 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', 'C:/Program Files/Microsoft/Edge/Application/msedge.exe', 'C:/Program Files/Google/Chrome/Application/chrome.exe']
  return candidates.find(candidate => candidate !== undefined && existsSync(candidate)) ?? null
}
function killTree(child) {
  if (!child?.pid) return
  if (process.platform === 'win32') { try { spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' }) } catch { /* best effort */ } } else child.kill()
}
async function openCdp(url) {
  const socket = new WebSocket(url)
  const pending = new Map()
  const listeners = new Map()
  let sequence = 0
  await new Promise((resolveOpen, rejectOpen) => {
    socket.addEventListener('open', resolveOpen, { once: true })
    socket.addEventListener('error', () => rejectOpen(new Error('CDP WebSocket 连接失败')), { once: true })
  })
  socket.addEventListener('message', event => {
    let message
    try { message = JSON.parse(String(event.data)) } catch { return }
    if (message.id !== undefined) {
      const entry = pending.get(message.id)
      if (entry) { pending.delete(message.id); entry.resolve(message) }
      return
    }
    const waiting = listeners.get(message.method)
    if (waiting) for (const resolveEvent of waiting.splice(0)) resolveEvent(message)
  })
  return {
    send(method, params = {}) {
      sequence += 1
      const id = sequence
      socket.send(JSON.stringify({ id, method, params }))
      return new Promise((resolveCall, rejectCall) => {
        pending.set(id, { resolve: resolveCall, reject: rejectCall })
        setTimeout(() => { if (pending.has(id)) { pending.delete(id); rejectCall(new Error(`CDP timeout: ${method}`)) } }, 20000)
      })
    },
    waitForEvent(method, timeoutMs) {
      return new Promise((resolveEvent, rejectEvent) => {
        const bucket = listeners.get(method) ?? []
        bucket.push(resolveEvent)
        listeners.set(method, bucket)
        setTimeout(() => rejectEvent(new Error(`CDP event timeout: ${method}`)), timeoutMs)
      })
    },
    close() { socket.close() },
  }
}
async function evaluate(client, expression) {
  const result = await client.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })
  if (result?.result?.exceptionDetails !== undefined) throw new Error(`page evaluate failed: ${JSON.stringify(result.result.exceptionDetails).slice(0, 240)}`)
  return result?.result?.result?.value
}
async function capture(client, clip) {
  const shot = await client.send('Page.captureScreenshot', clip === undefined ? { format: 'png' } : { format: 'png', clip, captureBeyondViewport: false })
  return shot?.result?.data ?? shot?.data ?? ''
}

// ── 检查与取证 ──────────────────────────────────────────────────────────────

const checks = []
function check(id, title, ok, detail) {
  checks.push({ id, title, ok: ok === true, detail: String(detail ?? '') })
  console.log(`${ok === true ? 'PASS' : 'FAIL'}\t${id}\t${title}\n\t\t${detail ?? ''}`)
}

async function activate(client, id) {
  await evaluate(client, `(() => { for (const el of document.querySelectorAll('.case')) el.classList.toggle('on', el.id === '${id}'); return true })()`)
  await new Promise(wait => setTimeout(wait, 180))
}
async function shot(client, name, clip) {
  writeFileSync(join(FIXTURES, name), Buffer.from(await capture(client, clip), 'base64'))
}

async function main() {
  const browserPath = detectBrowser()
  if (browserPath === null) throw new Error('未找到 Edge/Chrome 可执行文件')
  const page = buildPageHtml()
  const pageDir = mkdtempSync(join(tmpdir(), 'rdgt-live2-'))
  const pagePath = join(pageDir, 'live2.html')
  writeFileSync(pagePath, page, 'utf8')
  const profile = mkdtempSync(join(tmpdir(), 'rdgt-live2-profile-'))
  const port = 9561
  const viewport = [1440, 900]
  const args = ['--headless=new', `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, `--window-size=${viewport[0]},${viewport[1]}`, '--no-first-run', '--disable-gpu', 'about:blank']
  let child
  if (process.platform === 'win32') child = spawn('cmd', ['/d', '/c', browserPath, ...args], { stdio: 'ignore', windowsHide: true, detached: true })
  else { child = spawn(browserPath, args, { stdio: 'ignore', windowsHide: true }); child.unref() }
  try {
    const deadline = Date.now() + 25000
    while (Date.now() < deadline) {
      try { if ((await nativeFetch(`http://127.0.0.1:${port}/json/version`, { signal: AbortSignal.timeout(2000) })).ok) break } catch { /* not ready */ }
      await new Promise(wait => setTimeout(wait, 300))
    }
    const targets = await (await nativeFetch(`http://127.0.0.1:${port}/json/list`)).json()
    const target = targets.find(entry => entry.type === 'page')
    if (target === undefined) throw new Error('CDP 无 page target')
    const client = await openCdp(target.webSocketDebuggerUrl)
    try {
      await client.send('Page.enable')
      await client.send('Runtime.enable')
      await client.send('Emulation.setDeviceMetricsOverride', { width: viewport[0], height: viewport[1], deviceScaleFactor: 1, mobile: false })
      const loaded = client.waitForEvent('Page.loadEventFired', 20000)
      await client.send('Page.navigate', { url: pathToFileURL(pagePath).href })
      await loaded
      mkdirSync(FIXTURES, { recursive: true })

      // ① 普通树：滚到底 → 工具条 + 收起按钮 sticky / 头部可见（行为由元素树点击验证）
      await activate(client, 'casePlain')
      const plain = JSON.parse(await evaluate(client, `(() => {
        const box = document.getElementById('casePlain')
        const tree = box.querySelector('.rdgt-tree')
        tree.scrollTop = tree.scrollHeight
        const head = box.querySelector('.rdgt-head').getBoundingClientRect()
        const bar = box.querySelector('.rdgt-treeBar').getBoundingClientRect()
        const toggle = box.querySelector('.rdgt-treeBar .rdgt-treeToggle').getBoundingClientRect()
        const treeRect = tree.getBoundingClientRect()
        return JSON.stringify({
          headTop: Math.round(head.top), headBottom: Math.round(head.bottom), headVisible: head.top >= 0 && head.bottom <= innerHeight,
          barTop: Math.round(bar.top), treeTop: Math.round(treeRect.top), scrollTop: Math.round(tree.scrollTop), maxScroll: Math.round(tree.scrollHeight - tree.clientHeight),
          toggleTop: Math.round(toggle.top), toggleBottom: Math.round(toggle.bottom),
          toggleVisible: toggle.top >= treeRect.top - 1 && toggle.bottom <= treeRect.top + 40,
          barPosition: getComputedStyle(box.querySelector('.rdgt-treeBar')).position,
        })
      })()`))
      const plainCollapse = collapseBehavior(plainFixture.run, 'plain')
      check('L2-01', '大树滚到底：工具条 sticky 在滚动区顶部（不被滚走）', plain.scrollTop > 0 && plain.barPosition === 'sticky' && Math.abs(plain.barTop - plain.treeTop) <= 2, `scrollTop=${plain.scrollTop}/${plain.maxScroll}；barTop=${plain.barTop} vs treeTop=${plain.treeTop}；position=${plain.barPosition}`)
      check('L2-02', '大树滚到底：条带头部（收起整树开关）仍在视口内', plain.headVisible, `headTop=${plain.headTop} / headBottom=${plain.headBottom}（视口 900）`)
      check('L2-03', '滚到底仍可点「全部收起」：按钮随 sticky 工具条可达，点击后行数下降', plain.toggleVisible && plainCollapse.after < plainCollapse.before, `按钮=${JSON.stringify(plainCollapse.toggleText)}；行数 ${plainCollapse.before} → ${plainCollapse.after}；浏览器内按钮顶=${plain.toggleTop}（容器顶=${plain.treeTop}）`)
      await shot(client, 'live2-tree-bottom-light.png')
      await activate(client, 'casePlainCollapsed')
      await shot(client, 'live2-tree-collapsed-light.png')

      // ② 桥接大树：滚到底 → 工具条 sticky / 头部可见 / 收起行为（元素树点击）
      await activate(client, 'caseBridge')
      const bridge = JSON.parse(await evaluate(client, `(() => {
        const box = document.getElementById('caseBridge')
        const scroll = box.querySelector('.rdgt-bridge')
        scroll.scrollTop = scroll.scrollHeight
        const head = box.querySelector('.rdgt-head').getBoundingClientRect()
        const bar = box.querySelector('.rdgt-bridgeBar').getBoundingClientRect()
        const toggle = box.querySelector('.rdgt-bridgeBar .rdgt-treeToggle').getBoundingClientRect()
        const scrollRect = scroll.getBoundingClientRect()
        return JSON.stringify({
          headTop: Math.round(head.top), headBottom: Math.round(head.bottom), headVisible: head.top >= 0 && head.bottom <= innerHeight,
          barTop: Math.round(bar.top), scrollTop: Math.round(scrollRect.top), scrollY: Math.round(scroll.scrollTop), maxScroll: Math.round(scroll.scrollHeight - scroll.clientHeight),
          toggleVisible: toggle.top >= scrollRect.top - 1 && toggle.bottom <= scrollRect.top + 40,
          cardMaxHeight: getComputedStyle(box.querySelector('.rdgt-card')).maxHeight,
          overflow: getComputedStyle(scroll).overflowY,
          barPosition: getComputedStyle(box.querySelector('.rdgt-bridgeBar')).position,
        })
      })()`))
      const bridgeCollapse = collapseBehavior(bridgeFixture.run, 'bridge')
      check('L2-04', '桥接大树滚到底：工具条 sticky 在滚动区顶部', bridge.scrollY > 0 && bridge.barPosition === 'sticky' && Math.abs(bridge.barTop - bridge.scrollTop) <= 2, `scrollTop=${bridge.scrollY}/${bridge.maxScroll}；barTop=${bridge.barTop} vs 容器顶=${bridge.scrollTop}；overflowY=${bridge.overflow}；position=${bridge.barPosition}`)
      check('L2-05', '桥接大树滚到底：条带头部仍在视口内', bridge.headVisible, `headTop=${bridge.headTop} / headBottom=${bridge.headBottom}；card maxHeight=${bridge.cardMaxHeight}`)
      check('L2-06', '桥接大树「全部收起」可用：按钮随 sticky 工具条可达，点击后节点行下降', bridge.toggleVisible && bridgeCollapse.after < bridgeCollapse.before, `节点行 ${bridgeCollapse.before} → ${bridgeCollapse.after}；浏览器内按钮可见=${bridge.toggleVisible}`)
      await shot(client, 'live2-bridge-bottom-light.png')
      await activate(client, 'caseBridgeCollapsed')
      await shot(client, 'live2-bridge-collapsed-light.png')

      // ③ 长结论浮窗：正文窗内滚动、无横向溢出、身份带/footer 在窗内
      await activate(client, 'casePanel')
      await shot(client, 'live2-panel-long-top-light.png')
      const panel = JSON.parse(await evaluate(client, `(() => {
        const shell = document.getElementById('floatShell')
        const panel = shell.querySelector('.rdgt-ndPanel')
        const body = shell.querySelector('.rdgt-ndBody')
        const identity = shell.querySelector('.rdgt-ndIdentity')
        const footer = shell.querySelector('.rdgt-ndFooter')
        const shellRect = shell.getBoundingClientRect()
        const topShot = { bodyScrollHeight: body.scrollHeight, bodyClientHeight: body.clientHeight, footerInside: footer.getBoundingClientRect().bottom <= shellRect.bottom + 1, identityInside: identity.getBoundingClientRect().top >= shellRect.top - 1 }
        body.scrollTop = body.scrollHeight
        const footerAfter = footer.getBoundingClientRect()
        const identityAfter = identity.getBoundingClientRect()
        return JSON.stringify({
          ...topShot,
          bodyScrollTop: Math.round(body.scrollTop),
          maxScroll: Math.round(body.scrollHeight - body.clientHeight),
          horizontalOverflow: panel.scrollWidth > panel.clientWidth + 1,
          panelScrollWidth: panel.scrollWidth, panelClientWidth: panel.clientWidth,
          footerInsideAfter: footerAfter.bottom <= shellRect.bottom + 1,
          identityInsideAfter: identityAfter.top >= shellRect.top - 1,
          footerPosition: getComputedStyle(footer).position,
          bodyOverflowY: getComputedStyle(body).overflowY,
        })
      })()`))
      check('L2-07', '长结论浮窗：正文区可滚动（内容高度 > 窗内高度）', panel.bodyScrollHeight > panel.bodyClientHeight && panel.bodyOverflowY === 'auto', `body scrollHeight=${panel.bodyScrollHeight} / clientHeight=${panel.bodyClientHeight}；overflowY=${panel.bodyOverflowY}`)
      check('L2-08', '长结论浮窗：无横向溢出（panel scrollWidth ≤ clientWidth）', !panel.horizontalOverflow, `scrollWidth=${panel.panelScrollWidth} / clientWidth=${panel.panelClientWidth}`)
      check('L2-09', '长结论浮窗：身份带固定、footer 固定在窗内（滚到底后仍可见）', panel.identityInside && panel.identityInsideAfter && panel.footerInside && panel.footerInsideAfter, `identity 顶内=${panel.identityInside}/${panel.identityInsideAfter}；footer 底内=${panel.footerInside}/${panel.footerInsideAfter}；footer position=${panel.footerPosition}`)
      check('L2-10', '长结论浮窗：正文滚动到位（scrollTop 达到最大值）', panel.bodyScrollTop >= panel.maxScroll - 1, `scrollTop=${panel.bodyScrollTop}/${panel.maxScroll}`)
      await shot(client, 'live2-panel-long-bottom-light.png')

      // 深色复取三张关键图
      await client.send('Runtime.evaluate', { expression: "document.body.setAttribute('data-ds-dark-theme','')", returnByValue: true })
      await new Promise(wait => setTimeout(wait, 250))
      await activate(client, 'casePlain')
      await evaluate(client, `(() => { const tree = document.querySelector('#casePlain .rdgt-tree'); tree.scrollTop = tree.scrollHeight; return true })()`)
      await shot(client, 'live2-tree-bottom-dark.png')
      await activate(client, 'caseBridge')
      await evaluate(client, `(() => { const scroll = document.querySelector('#caseBridge .rdgt-bridge'); scroll.scrollTop = scroll.scrollHeight; return true })()`)
      await shot(client, 'live2-bridge-bottom-dark.png')
      await activate(client, 'casePanel')
      await evaluate(client, `(() => { const body = document.querySelector('#casePanel .rdgt-ndBody'); body.scrollTop = body.scrollHeight; return true })()`)
      await shot(client, 'live2-panel-long-bottom-dark.png')

      const failed = checks.filter(entry => !entry.ok)
      console.log(`\n[live2] 总计 ${checks.length} 条：PASS=${checks.length - failed.length} FAIL=${failed.length}`)
      console.log(`[live2] 截图目录 ${FIXTURES}`)
      if (failed.length > 0) process.exitCode = 1
    } finally {
      client.close()
    }
  } finally {
    killTree(child)
    try { rmSync(profile, { recursive: true, force: true }) } catch { /* best effort */ }
    try { rmSync(pageDir, { recursive: true, force: true }) } catch { /* best effort */ }
  }
}

try {
  if (NO_BROWSER) console.log('[live2] --no-browser：跳过浏览器取证')
  else await main()
} finally {
  plainFixture.cleanup()
  bridgeFixture.cleanup()
}