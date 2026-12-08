#!/usr/bin/env node
/**
 * 保真度取证探针 — #1 条带 vs 验收终稿 final.html + #2 浮窗 D18 几何（DEV 直交 F-2）
 *
 * 用途（brief §验证 6）：把**用户验收通过的终稿** `final.html`（其「运行中示例」
 * `#flow-demo` 卡片，含 sd-done/sd-run/sd-idle 三种阶段点、is-done 连线与执行中
 * 波）与**修复后的真实渲染条带**（插件 bundle 元素树 → HTML）并排渲染在同一页面，
 * 对齐两条 rail 的纵坐标后做对照截图：
 *   - fidelity-strip-compare-{light,dark}.png   整卡并排
 *   - fidelity-rail-{light,dark}.png            状态点 / 角色轨 / 连接线区域 2x 放大
 * 同一页面第二段按 `nodeDetailRect(1440×900)` 画出浮窗 D18 矩形（右上角 460×600），
 * 并在其中渲染真实 NodeDetailPanel：
 *   - fidelity-float-d18-{light,dark}.png
 *
 * 口径：
 *   - 终稿是**唯一视觉真源**；final.html 只提供浅色（其 :root 变量不随 DSH 深色切换），
 *     深色对照图只呈现本实现侧，如实标注。
 *   - 颜色/形状均按最终实现（DSH alias + final.html `.sd-*` 形状）实测截图，不做纸面推导。
 *   - DOM 只读：渲染的是本仓库构建产物 lib/client.js 的插件面，不触碰真实 run 状态。
 *
 * 运行：node .rdd/tests/goal-tree/fidelity-verify.mjs [--no-browser]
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
  createSession,
  elements,
  loadClientFace,
  localeOf,
} from './tree-visual-harness.mjs'

const HERE = dirname(fileURLToPath(import.meta.url))
const FIXTURES = join(HERE, 'fixtures')
const NO_BROWSER = process.argv.includes('--no-browser')

// ── 渲染真实条带 ────────────────────────────────────────────────────────────

/** The real transport, captured before loadClientFace replaces globalThis.fetch. */
const nativeFetch = globalThis.fetch
const harness = loadClientFace()
const face = harness.face
const t = localeOf()
const spec = buildBridgeSpec()
// 与终稿「运行中示例」对齐：设计完成 / 实现进行中 / 验证空 —— 让 active 波与三种阶段点同时出现在对照裁切内。
const devNode = spec.nodes.find(node => node.id === 'n9')
if (devNode !== undefined) devNode.status = 'claimed'
const fixture = await aggregateFixture(spec)
if (fixture.run === null) {
  console.error('FATAL 桥接夹具聚合失败（buildBridgeSpec）')
  process.exit(2)
}
const session = createSession(face.GoalTreeBar, { run: fixture.run, t, isPlanner: true })
const headButton = elements(session.root, node => (node.props?.className ?? '').includes('rdgt-head'))[0]
if (headButton === undefined) {
  console.error('FATAL 条带头部展开按钮缺失')
  process.exit(2)
}
session.click(headButton)
session.rerender()
const stripRoot = session.root

const floatRect = face.nodeDetailRect({ width: 1440, height: 900 })
const panelView = {
  id: 'n5',
  parent: 'n2',
  title: '项目主页与已纳管项目清单（切换入口不再自动弹窗）',
  type: null,
  status: 'done',
  duty: 'qa',
  depth: 2,
  claimedBy: 'QA',
  claimSessionId: 'session-4f8dc23b-b865-4b3c-aeb0-b7d5d8387fad',
  claimedAt: '2026-12-08T01:00:00Z',
  reportedAt: '2026-12-08T02:00:00Z',
  settledAt: '2026-12-08T03:00:00Z',
  prunedAt: null,
  verdict: 'done',
  confidence: 0.95,
  settledNote: '验收通过：条带树形结构、状态点、角色轨与连接线与终稿一致；节点详情浮窗按 D18 定位于窗口右上角（460×600），引用可开、会话可跳。',
  prunedReason: null,
  note: null,
  docs: {
    goal: '完成「目标树展示优化」的 QA 阶段（验证）。',
    stage: 'VERIFY',
    duty: '（验证）',
    requirement: { rel: 'requirements/overview.md', abs: '/repo/.rdd/changes/archive/x/requirements/overview.md', exists: true },
    designs: [{ rel: 'design/tree-visual-rework-ux.md', abs: '/repo/.rdd/changes/archive/x/design/tree-visual-rework-ux.md', exists: true }],
    mockups: [],
  },
  history: [
    {
      kind: 'report', entryId: 'L4', worker: 'QA', verdict: 'done', confidence: 0.95,
      summary: '验收通过：结构/状态/分档/刷新四项全绿。', verification: '树形套件 34/34、详情套件 22/22。',
      nextSuggestion: null, reportedAt: '2026-12-08T02:00:00Z', validation: 'valid',
      fullReport: { rel: 'reports/qa-verify.md', abs: '/repo/.rdd/changes/archive/x/reports/qa-verify.md', exists: true },
      citations: [{ rel: 'reports/tree-visual.md', abs: '/repo/.rdd/changes/archive/x/reports/tree-visual.md', exists: true }],
      reworkReports: [],
    },
    { kind: 'audit', entryId: 'L7', action: 'rotate', worker: 'QA', at: '2026-12-08T02:30:00Z', reason: '段耗尽，换代', from: 'reported', fromSegment: 1, toSegment: 2 },
  ],
  latest: null,
}
panelView.latest = panelView.history[0]
const panelRoot = createSession(face.NodeDetailPanel, {
  view: panelView, error: null, runId: 'deliver-2026-12-02-ops-dashboard-project-home', updatedAt: Date.now(),
  session: { kind: 'open', sessionId: 'session-4f8dc23b-b865-4b3c-aeb0-b7d5d8387fad', title: 'QA · n5' },
  t, onOpenDoc: () => {}, onJump: () => {},
}).root

// ── HTML 序列化（元素树 → 真实标签） ─────────────────────────────────────────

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

const markup = (root) => { const out = []; renderElementNode(root, out); return out.join('') }

// ── 终稿：抽取「运行中示例」卡片（#flow-demo）作为唯一真源片段 ────────────────

function extractFinalFragment() {
  const source = readFileSync(join(HERE, '..', '..', 'changes', 'archive', '2026-12-07-goal-tree-display-ux', 'design', 'mockups', 'final.html'), 'utf8')
  const style = /<style>([\s\S]*?)<\/style>/.exec(source)
  const symbols = /<svg width="0" height="0"[\s\S]*?<\/svg>/.exec(source)
  // 「运行中示例」是 <section class="sec" id="flow-demo">（卡片本身无 id）——按标签配对抽整段。
  const start = source.indexOf('<section class="sec" id="flow-demo">')
  if (style === null || symbols === null || start === -1) throw new Error('final.html 结构变化：找不到 style / symbols / #flow-demo section')
  let depth = 0
  let index = start
  while (index < source.length) {
    const open = source.indexOf('<section', index)
    const close = source.indexOf('</section>', index)
    if (close === -1) break
    if (open !== -1 && open < close) { depth += 1; index = open + 8 } else { depth -= 1; index = close + 10; if (depth === 0) break }
  }
  return { style: style[1], symbols: symbols[0], card: source.slice(start, index) }
}

const finalFragment = extractFinalFragment()

// ── 页面组装 ────────────────────────────────────────────────────────────────

function tokenCss() {
  const checkout = [process.env.DSH_CHECKOUT, 'D:/YaphetHayate/projects/dsh/deepseek-harness', resolve(REPO_ROOT, '..', 'dsh', 'deepseek-harness')]
    .find(candidate => candidate && (() => { try { return readFileSync(join(candidate, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css')).length > 0 } catch { return false } })())
  if (checkout === undefined) throw new Error('DSH_CHECKOUT 未解析到（token CSS 来源缺失）')
  return {
    tokens: readFileSync(join(checkout, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css'), 'utf8'),
    base: readFileSync(join(checkout, 'packages', 'client', 'web', 'src', 'base.css'), 'utf8'),
  }
}

function buildCompareHtml() {
  const css = tokenCss()
  const pluginCss = harness.css()
  return { html: `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>fidelity — final.html vs implementation</title>
<style>${finalFragment.style}</style>
<style>${css.tokens}</style>
<style>${css.base}</style>
<style>${pluginCss}</style>
<style>
html,body{margin:0;padding:0;background:var(--dsw-alias-bg-base,#fff)}
body{font-family:system-ui,-apple-system,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif}
.fid-root{display:flex;gap:28px;align-items:flex-start;padding:16px 20px}
.fid-col{flex:none;min-width:0}
.fid-label{margin:0 0 6px;font:600 11px/16px system-ui;color:var(--dsw-alias-label-tertiary,#81858c);letter-spacing:.02em}
.fid-label span{font-weight:400}
.fid-final .card{width:774px}
.fid-impl .rdgt-dock{width:760px}
.fid-impl .rdgt-card{max-width:760px}
.fid-float-stage{position:relative;width:1440px;height:900px;overflow:hidden;margin:8px 20px 24px;background:var(--dsw-alias-bg-base,#f5f6f7);border:1px solid var(--dsw-alias-border-l1,rgba(0,0,0,.12));border-radius:12px}
.fid-float-stage::before{content:"DSH 视口 1440 × 900 · 浮窗左上角 = nodeDetailRect() = {x:${floatRect.x}, y:${floatRect.y}, ${floatRect.width}×${floatRect.height}}";position:absolute;left:12px;top:8px;font:11px/16px ui-monospace,Consolas,monospace;color:var(--dsw-alias-label-tertiary,#81858c)}
.fid-float{position:absolute;left:${floatRect.x}px;top:${floatRect.y}px;width:${floatRect.width}px;height:${floatRect.height}px;display:flex;flex-direction:column;overflow:hidden;border:1px solid var(--dsw-alias-border-l1,rgba(0,0,0,.16));border-radius:16px;background:var(--dsw-alias-bg-layer-2,#fff);box-shadow:0 18px 48px rgba(15,17,21,.18)}
.fid-float-chrome{display:flex;align-items:center;gap:8px;height:36px;flex:none;padding:0 12px;border-bottom:1px solid var(--dsw-alias-border-l1,rgba(0,0,0,.12));background:var(--dsw-alias-bg-layer-1,#fff);color:var(--dsw-alias-label-secondary,#61666b);font-size:12px}
.fid-float-chrome b{font-weight:600;color:var(--dsw-alias-label-primary,#0f1115)}
.fid-float-chrome .x{margin-left:auto;width:20px;height:20px;display:grid;place-items:center;border-radius:6px;color:var(--dsw-alias-label-tertiary,#81858c)}
.fid-float-body{flex:1;min-height:0;overflow:hidden}
.fid-float-note{position:absolute;left:${floatRect.x - 8}px;top:${floatRect.y + floatRect.height + 6}px;font:11px/16px ui-monospace,Consolas,monospace;color:var(--dsw-alias-label-tertiary,#81858c)}
</style></head>
<body>
<div class="fid-root">
  <div class="fid-col fid-final" id="finalCol">
    <p class="fid-label">验收终稿 final.html <span>· 运行中示例（design/mockups/final.html #flow-demo）</span></p>
    ${finalFragment.symbols}
    ${finalFragment.card}
  </div>
  <div class="fid-col fid-impl" id="implCol">
    <p class="fid-label">修复后实机条带 <span>· 插件 bundle 真实渲染（桥接夹具：设计完成 / 实现进行中 / 验证空）</span></p>
    ${markup(stripRoot)}
  </div>
</div>
<div class="fid-float-stage" id="floatStage">
  <div class="fid-float" id="fidFloat">
    <div class="fid-float-chrome"><b>n5 · 节点详情</b><span>${escapeHtml(panelView.title)}</span><span class="x">×</span></div>
    <div class="fid-float-body" id="fidFloatBody">${markup(panelRoot)}</div>
  </div>
  <div class="fid-float-note">D18：固定右上角 · 默认 460×600 · 不跟随节点行 · 单实例就地换内容</div>
</div>
</body></html>` }
}

// ── 浏览器（headless Edge / Chrome + CDP） ──────────────────────────────────

function detectBrowser() {
  const candidates = [
    process.env.S1_BROWSER,
    'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
    'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
    'C:/Program Files/Google/Chrome/Application/chrome.exe',
  ]
  return candidates.find(candidate => candidate !== undefined && existsSync(candidate)) ?? null
}

function killTree(child) {
  if (!child?.pid) return
  if (process.platform === 'win32') {
    try { spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' }) } catch { /* best effort */ }
  } else child.kill()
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

async function main() {
  const browserPath = detectBrowser()
  if (browserPath === null) throw new Error('未找到 Edge/Chrome 可执行文件')
  const page = buildCompareHtml()
  const pageDir = mkdtempSync(join(tmpdir(), 'rdgt-fidelity-'))
  const pagePath = join(pageDir, 'fidelity.html')
  writeFileSync(pagePath, page.html, 'utf8')
  const profile = mkdtempSync(join(tmpdir(), 'rdgt-fidelity-profile-'))
  const port = 9541
  const width = 1660
  const height = 1560
  const args = ['--headless=new', `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`,
    `--window-size=${width},${height}`, '--no-first-run', '--disable-gpu', '--allow-file-access-from-files', 'about:blank']
  let child
  if (process.platform === 'win32') child = spawn('cmd', ['/d', '/c', browserPath, ...args], { stdio: 'ignore', windowsHide: true, detached: true })
  else { child = spawn(browserPath, args, { stdio: 'ignore', windowsHide: true }); child.unref() }
  try {
    const deadline = Date.now() + 25000
    while (Date.now() < deadline) {
      try {
        const response = await nativeFetch(`http://127.0.0.1:${port}/json/version`, { signal: AbortSignal.timeout(2000) })
        if (response.ok) break
      } catch { /* not ready */ }
      await new Promise(wait => setTimeout(wait, 300))
    }
    const targets = await (await nativeFetch(`http://127.0.0.1:${port}/json/list`)).json()
    const target = targets.find(entry => entry.type === 'page')
    if (target === undefined) throw new Error('CDP 无 page target')
    const client = await openCdp(target.webSocketDebuggerUrl)
    try {
      await client.send('Page.enable')
      await client.send('Runtime.enable')
      await client.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
      const loaded = client.waitForEvent('Page.loadEventFired', 20000)
      await client.send('Page.navigate', { url: pathToFileURL(pagePath).href })
      await loaded
      await new Promise(wait => setTimeout(wait, 450))
      mkdirSync(FIXTURES, { recursive: true })

      // 对齐两条 rail 的纵坐标（终稿与实现的行高不同，靠 padding 平移后同 y 对照）
      const aligned = await evaluate(client, `(() => {
        const finalRail = document.querySelector('#finalCol .rail')
        const implRail = document.querySelector('#implCol .rdgt-rail')
        if (finalRail === null || implRail === null) return null
        const ft = finalRail.getBoundingClientRect().top
        const it = implRail.getBoundingClientRect().top
        const target = Math.max(ft, it)
        document.getElementById('finalCol').style.paddingTop = (target - ft) + 'px'
        document.getElementById('implCol').style.paddingTop = (target - it) + 'px'
        const f = document.querySelector('#finalCol .rail').getBoundingClientRect()
        const o = document.querySelector('#implCol .rdgt-rail').getBoundingClientRect()
        return { f: { left: f.left, top: f.top, right: f.right, bottom: f.bottom }, o: { left: o.left, top: o.top, right: o.right, bottom: o.bottom } }
      })()`)
      if (aligned === null) throw new Error('对齐失败：终稿或实现的 rail 缺失')
      const clip = {
        x: Math.max(0, Math.min(aligned.f.left, aligned.o.left) - 10),
        y: Math.max(0, Math.min(aligned.f.top, aligned.o.top) - 10),
        width: Math.max(aligned.f.right, aligned.o.right) - Math.min(aligned.f.left, aligned.o.left) + 20,
        height: Math.max(aligned.f.bottom, aligned.o.bottom) - Math.min(aligned.f.top, aligned.o.top) + 20,
        scale: 2,
      }

      // 量测（浅色）：实现侧状态点形状/颜色、rail 网格几何、连接线几何、浮窗矩形
      const metrics = await evaluate(client, `(() => {
        const styleOf = (el) => {
          if (el === null) return null
          const s = getComputedStyle(el)
          return { width: s.width, height: s.height, background: s.backgroundColor, border: s.borderTopWidth + ' ' + s.borderTopStyle + ' ' + s.borderTopColor, transform: s.transform, borderRadius: s.borderRadius, fontSize: s.fontSize }
        }
        const dots = [...document.querySelectorAll('#implCol .rdgt-slot .rdgt-sdDot')].map((el) => ({ tone: [...el.classList].find(c => c.startsWith('rdgt-sd-')), ...styleOf(el) }))
        const stageDots = [...document.querySelectorAll('#implCol .rdgt-stageDot')].map((el) => ({ tone: [...el.classList].find(c => c.startsWith('rdgt-sd-')), ...styleOf(el) }))
        const rail = document.querySelector('#implCol .rdgt-rail')
        const conns = [...document.querySelectorAll('#implCol .rdgt-conn')].map((el) => ({ done: el.getAttribute('data-done'), active: el.getAttribute('data-active'), wave: el.querySelector('.rdgt-wave') !== null, ...styleOf(el) }))
        const grid = rail === null ? null : getComputedStyle(rail).gridTemplateColumns
        const slots = [...document.querySelectorAll('#implCol .rdgt-slot')].slice(0, 2).map(el => styleOf(el))
        const stageNames = [...document.querySelectorAll('#implCol .rdgt-stageName')].map(el => el.textContent)
        const slotAria = [...document.querySelectorAll('#implCol .rdgt-slot')].map(el => el.getAttribute('aria-label') ?? '')
        const srLabels = [...document.querySelectorAll('#implCol .rdgt-node .rdgt-srOnly')].slice(0, 3).map(el => el.textContent)
        const finalRail = document.querySelector('#finalCol .rail')
        const finalStages = finalRail === null ? -1 : finalRail.querySelectorAll('.stage').length
        const floatShell = document.getElementById('fidFloat')
        const floatInStage = floatShell === null ? null : { x: floatShell.offsetLeft, y: floatShell.offsetTop, width: Math.round(floatShell.offsetWidth), height: Math.round(floatShell.offsetHeight) }
        return JSON.stringify({ dots, stageDots, grid, conns, slots, stageNames, slotAria, srLabels, finalStages, floatInStage })
      })()`)
      const parsed = JSON.parse(metrics)
      const tones = new Set(parsed.stageDots.map(dot => dot.tone))
      const columns = (parsed.grid ?? '').split(' ').map(value => Number.parseFloat(value)).filter(Number.isFinite)
      const ratio = columns.length === 3 && columns[1] > 0 ? columns[0] / columns[1] : 0
      const activeConn = parsed.conns.find(conn => conn.active === '1')
      const checks = [
        ['A1 状态点为 6px 圆形/方点（非字符字形）', parsed.dots.length > 0 && parsed.dots.every(dot => dot.width === '6px' && dot.height === '6px') && parsed.stageDots.every(dot => dot.width === '6px')],
        ['A1 阶段点至少覆盖 done/run/none 三态', tones.has('rdgt-sd-done') && tones.has('rdgt-sd-run') && tones.has('rdgt-sd-none')],
        ['A1 可访问名称在（每个角色槽 aria-label 非空）', parsed.slotAria.length > 0 && parsed.slotAria.every(label => label.trim() !== '') && parsed.stageNames.length === 6],
        ['A2 rail 三列比例 = 1.22 : 1 : 1', columns.length === 3 && Math.abs(ratio - 1.22) < 0.02],
        ['A2 角色 chip 高 20px / 圆角 6px / 字号 11px', parsed.slots.every(slot => slot.height === '20px' && slot.borderRadius === '6px' && slot.fontSize === '11px')],
        ['A3 连接线 = 1px 满列宽（终稿 grid override 语义）', parsed.conns.length === 4 && parsed.conns.every(conn => conn.height === '1px' || conn.active === '1')],
        ['A3 执行中阶段连接线 = 3px 有色波', activeConn !== undefined && activeConn.height === '3px' && activeConn.wave === true],
        ['B 浮窗矩形 = 右上角 460×600（x=936, y=64 @1440×900）', parsed.floatInStage !== null && parsed.floatInStage.x === 936 && parsed.floatInStage.y === 64 && parsed.floatInStage.width === 460 && parsed.floatInStage.height === 600],
        ['对照：终稿节段在位（3 阶段 rail）', parsed.finalStages === 3],
      ]
      let failed = 0
      for (const [title, ok] of checks) {
        if (!ok) failed += 1
        console.log(`${ok ? 'PASS' : 'FAIL'}\t${title}`)
      }
      console.log('[fidelity] 量测：')
      console.log('  阶段点：', JSON.stringify(parsed.stageDots))
      console.log('  角色槽点：', JSON.stringify(parsed.dots))
      console.log('  rail 列宽：', parsed.grid, `（比值 ${ratio.toFixed(3)}）`)
      console.log('  连接线：', JSON.stringify(parsed.conns))
      console.log('  角色 chip：', JSON.stringify(parsed.slots))
      console.log('  浮窗矩形：', JSON.stringify(parsed.floatInStage), '· 期望', JSON.stringify(floatRect))
      console.log(`[fidelity] ${failed === 0 ? '全部 PASS' : `FAIL=${failed}`}；截图写入 ${FIXTURES}`)
      if (failed > 0) process.exitCode = 1

      // 浅色对照截图
      const floatBox = await evaluate(client, `(() => { const el = document.getElementById('fidFloat'); const r = el.getBoundingClientRect(); return { left: r.left, top: r.top, width: r.width, height: r.height } })()`)
      writeFileSync(join(FIXTURES, 'fidelity-strip-compare-light.png'), Buffer.from(await capture(client), 'base64'))
      writeFileSync(join(FIXTURES, 'fidelity-rail-light.png'), Buffer.from(await capture(client, clip), 'base64'))
      writeFileSync(join(FIXTURES, 'fidelity-float-d18-light.png'), Buffer.from(await capture(client, {
        x: floatBox.left - 24, y: floatBox.top - 24, width: floatBox.width + 48, height: floatBox.height + 48, scale: 1.4,
      }), 'base64'))

      // 深色（终稿是浅色稿：本实现侧单独取深色对照；final.html :root 不随 DSH 主题切换）
      await client.send('Runtime.evaluate', { expression: "document.body.setAttribute('data-ds-dark-theme','')", returnByValue: true })
      await new Promise(wait => setTimeout(wait, 300))
      writeFileSync(join(FIXTURES, 'fidelity-strip-compare-dark.png'), Buffer.from(await capture(client), 'base64'))
      writeFileSync(join(FIXTURES, 'fidelity-rail-dark.png'), Buffer.from(await capture(client, clip), 'base64'))
      writeFileSync(join(FIXTURES, 'fidelity-float-d18-dark.png'), Buffer.from(await capture(client, {
        x: floatBox.left - 24, y: floatBox.top - 24, width: floatBox.width + 48, height: floatBox.height + 48, scale: 1.4,
      }), 'base64'))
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
  if (NO_BROWSER) {
    console.log('[fidelity] --no-browser：跳过浏览器取证')
  } else {
    await main()
  }
} finally {
  fixture.cleanup()
}