// QA VERIFY probe — 探索缓存 KPI 计数磁贴展开修复
// (requirements/exploration-kpi-expansion.md, archive 2026-12-02-ops-dashboard-project-home task #2)
// Feature: ops-dashboard-exploration-expansion.
//
// Why this probe exists: the regression that shipped here was layout-only —
// clicks flipped every state bit correctly, but the panels opened below the fold,
// so "clicked, nothing happened" was the honest user report. String-level SSR
// assertions and hand-written DOM stubs cannot see geometry. This probe therefore
// measures the REAL browser (headless Edge + CDP, real mouse/key events):
//
//   AC1  one `.stat-row` puts the four tiles on one line; each click opens its
//        panel INSIDE the viewport with visible height > 0 and rows == tile count
//   AC2  four tiles, repeat open/close, no cross-talk between panels
//   AC3  entry rows and pair rows expand in place with their detail fields and
//        the "open in editor" / "copy path" actions
//   AC4  Esc inside an open expansion collapses it and refocuses its tile
//   AC5  R / top-bar refresh swaps <main> and the expansion still works afterwards
//   AC6  the no-JS flat baseline (entries + pairs) survives the fix
//   AC7  the fix write-up names the breakpoint and why the old contracts missed it
//
// Independence: the fixture counts are asserted against the page's own tile
// numbers AND against the API ground truth; nothing is copied from DEV's notes.
//
// Run: node .rdd/tests/ops-dashboard-exploration-expansion/exploration-kpi-layout-qa-verify.mjs
import { spawn } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { startServer } from '../../../rdd-engine/dashboard/server.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const results = []
const cleanups = []

function pass(name) {
  results.push({ name, kind: 'PASS' })
  console.log(`PASS  ${name}`)
}
function fail(name, detail = '') {
  results.push({ name, kind: 'FAIL', detail })
  console.log(`FAIL  ${name}${detail ? `   ${detail}` : ''}`)
}
function check(condition, name, detail = '') {
  if (condition) pass(name)
  else fail(name, detail)
}

// ── fixture root: 2 hot + 2 persisted entries, 4 artifact pairs ────────
const FIX = {
  hot: [
    {
      key: 'kpi-layout-hot-alpha',
      tags: ['kpi-layout-zone-hot', 'auth'],
      brief: '热区条目阿尔法摘要 kpi-layout-brief-ha',
      path: '.rdd/exploration/artifacts/kpi-layout-hot-alpha.md',
      files: { '.rdd/exploration/artifacts/kpi-layout-hot-alpha.md': 'sha256:aaaa' },
      fileCount: 1,
      registeredAt: '2026-12-02T01:00:00Z',
    },
    {
      key: 'kpi-layout-hot-beta',
      tags: ['kpi-layout-zone-hot'],
      brief: '热区条目贝塔摘要 kpi-layout-brief-hb',
      path: '.rdd/exploration/artifacts/kpi-layout-hot-beta.md',
      files: { '.rdd/exploration/artifacts/kpi-layout-hot-beta.md': 'sha256:bbbb' },
      fileCount: 1,
      registeredAt: '2026-12-02T02:00:00Z',
    },
  ],
  index: [
    {
      key: 'kpi-layout-persist-gamma',
      tags: ['kpi-layout-zone-persist'],
      brief: '持久条目伽马摘要 kpi-layout-brief-pg',
      path: '.rdd/exploration/artifacts/kpi-layout-persist-gamma.md',
      files: { '.rdd/exploration/artifacts/kpi-layout-persist-gamma.md': 'sha256:cccc' },
      fileCount: 1,
      registeredAt: '2026-12-02T03:00:00Z',
    },
    {
      key: 'kpi-layout-persist-delta',
      tags: ['kpi-layout-zone-persist'],
      brief: '持久条目德尔塔摘要 kpi-layout-brief-pd',
      path: '.rdd/exploration/artifacts/kpi-layout-persist-delta.md',
      files: { '.rdd/exploration/artifacts/kpi-layout-persist-delta.md': 'sha256:dddd' },
      fileCount: 1,
      registeredAt: '2026-12-02T04:00:00Z',
    },
  ],
}
const ALL_ENTRIES = [...FIX.hot, ...FIX.index]

function write(root, relativePath, content) {
  const absolute = join(root, relativePath)
  mkdirSync(dirname(absolute), { recursive: true })
  writeFileSync(absolute, content, 'utf8')
}

const fixtureRoot = mkdtempSync(join(tmpdir(), 'rdd-expl-kpi-layout-'))
cleanups.push(() => rmSync(fixtureRoot, { recursive: true, force: true }))
write(fixtureRoot, '.rdd/exploration/hot.json', `${JSON.stringify({ entries: FIX.hot }, null, 2)}\n`)
write(fixtureRoot, '.rdd/exploration/index.json', `${JSON.stringify({ entries: FIX.index }, null, 2)}\n`)
for (const entry of ALL_ENTRIES) {
  const fileName = entry.key + '.md'
  write(fixtureRoot, join('.rdd', 'exploration', 'artifacts', fileName), `# full record ${entry.key}\n`)
  write(fixtureRoot, join('.rdd', 'exploration', 'artifacts', `${entry.key}.summary.md`), `summary ${entry.key}\n`)
}

// ── real service over the fixture root ───────────────────────────────
const server = await new Promise((resolveReady, rejectReady) => {
  const instance = startServer({ context: { projectRoot: fixtureRoot, rddRoot: join(fixtureRoot, '.rdd') }, port: 0, quiet: true, onReady: () => resolveReady(instance) })
  instance.on('error', rejectReady)
  cleanups.push(() => new Promise((resolveClose) => instance.close(() => resolveClose())))
})
const origin = `http://127.0.0.1:${server.address().port}`
const api = await (await fetch(`${origin}/api/exploration`)).json()
const EXPECT = {
  total: api.data.totalCount,
  hot: api.data.hotCount,
  index: api.data.indexCount,
  pairs: api.data.artifacts.count,
}
check(
  EXPECT.total === FIX.hot.length + FIX.index.length && EXPECT.hot === FIX.hot.length && EXPECT.index === FIX.index.length && EXPECT.pairs === ALL_ENTRIES.length,
  'fixture: API ground truth matches the fixture (4 total / 2 hot / 2 persisted / 4 artifacts)',
  JSON.stringify(EXPECT)
)

// ── AC6: no-JS baseline survives (strip <script>) ────────────────────
const ssrHtml = await (await fetch(`${origin}/exploration`)).text()
const noJs = ssrHtml.replace(/<script[\s\S]*?<\/script>/g, ' ')
const missingFlat = []
for (const marker of ['id="entries-flat"', 'id="pairs-flat"', 'id="kpi-total"', 'id="kpi-hot"', 'id="kpi-index"', 'id="kpi-pairs"']) {
  if (!noJs.includes(marker)) missingFlat.push(marker)
}
for (const entry of ALL_ENTRIES) {
  if (!noJs.includes(entry.key)) missingFlat.push(`entry:${entry.key}`)
  if (!noJs.includes(entry.brief)) missingFlat.push(`brief:${entry.key}`)
}
check(missingFlat.length === 0, 'AC6 no-JS baseline: flat entries/pairs panels + every entry key/brief stay in the script-stripped HTML', `missing=${missingFlat.join(',')}`)

// ── headless Edge + CDP ──────────────────────────────────────────────
const EDGE_CANDIDATES = [
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
]
const edgePath = EDGE_CANDIDATES.find((candidate) => existsSync(candidate))
if (edgePath === undefined) {
  console.log('SKIP  browser acceptance: no Edge/Chrome binary found on this host')
  await finish()
}
const profileDir = join(repoRoot, '.rdd', 'tmp', `qa-edge-kpi-${process.pid}`)
mkdirSync(profileDir, { recursive: true })
cleanups.push(() => {
  try {
    rmSync(profileDir, { recursive: true, force: true })
  } catch {
    /* profile may still be locked for a moment; harmless scratch dir */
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
    '--disable-gpu',
    '--disable-extensions',
    '--mute-audio',
    'about:blank',
  ],
  { stdio: 'ignore' }
)
cleanups.push(() => {
  try {
    browser.kill()
  } catch {
    /* already gone */
  }
})
const sleep = (ms) => new Promise((resolveWait) => setTimeout(resolveWait, ms))

/** Read the ephemeral DevTools port Chromium writes into the profile dir. */
async function devToolsPort() {
  const marker = join(profileDir, 'DevToolsActivePort')
  for (let attempt = 0; attempt < 80; attempt += 1) {
    if (existsSync(marker)) {
      const firstLine = readFileSync(marker, 'utf8').split(/\r?\n/)[0].trim()
      if (/^\d+$/.test(firstLine)) return Number(firstLine)
    }
    await sleep(150)
  }
  throw new Error('DevToolsActivePort never appeared (headless browser did not start)')
}

const cdpPort = await devToolsPort()
const created = await fetch(`http://127.0.0.1:${cdpPort}/json/new?${encodeURIComponent('about:blank')}`, { method: 'PUT' })
const target = await created.json()
const socket = new WebSocket(target.webSocketDebuggerUrl)
await new Promise((resolveOpen, rejectOpen) => {
  socket.addEventListener('open', resolveOpen, { once: true })
  socket.addEventListener('error', rejectOpen, { once: true })
})
let nextId = 1
const pending = new Map()
socket.addEventListener('message', (event) => {
  const message = JSON.parse(event.data)
  if (message.id !== undefined && pending.has(message.id)) {
    pending.get(message.id)(message)
    pending.delete(message.id)
  }
})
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
async function waitFor(predicate, label, timeoutMs = 8000) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (await predicate()) return true
    await sleep(120)
  }
  throw new Error(`timeout waiting for ${label}`)
}

await send('Runtime.enable')
await send('Page.enable')

/** Real mouse click at the centre of a selector (after scrolling it into view). */
async function clickSelector(selector) {
  const point = JSON.parse(
    await evaluate(`(function(){
      var el = document.querySelector(${JSON.stringify(selector)});
      if (el === null) return JSON.stringify({ found: false });
      el.scrollIntoView({ block: 'center', inline: 'center' });
      var r = el.getBoundingClientRect();
      return JSON.stringify({ found: true, x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2), top: Math.round(r.top), bottom: Math.round(r.bottom) });
    })()`)
  )
  if (point.found !== true) throw new Error(`selector not found: ${selector}`)
  if (point.top < 0 || point.bottom > (await evaluate('window.innerHeight'))) throw new Error(`selector not clickable in viewport: ${selector} top=${point.top} bottom=${point.bottom}`)
  await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: point.x, y: point.y, button: 'none', clickCount: 0 })
  await send('Input.dispatchMouseEvent', { type: 'mousePressed', x: point.x, y: point.y, button: 'left', clickCount: 1 })
  await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x: point.x, y: point.y, button: 'left', clickCount: 1 })
  await sleep(260)
}

/** One CDP key stroke (keydown + keyup) on the focused element. */
async function pressKey(key, code, windowsVirtualKeyCode) {
  await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key, code, windowsVirtualKeyCode })
  await send('Input.dispatchKeyEvent', { type: 'keyUp', key, code, windowsVirtualKeyCode })
  await sleep(260)
}

/** Set the viewport and (re)load /exploration, waiting until app.js upgraded the tiles. */
async function loadPage(width, height) {
  await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false })
  await send('Page.navigate', { url: `${origin}/exploration` })
  await waitFor(
    async () => (await evaluate(`document.readyState === 'complete' && document.querySelectorAll('.stat-tile.is-expandable[data-kpi]').length === 4`)) === true,
    'exploration page + KPI enhancement'
  )
  await sleep(200)
}

/** Measure the expansion state of one zone. */
async function zoneState(zone) {
  return JSON.parse(
    await evaluate(`(function(){
      var zone = ${JSON.stringify(zone)};
      var tile = document.getElementById('kpi-' + zone);
      var panel = document.getElementById('exp-' + zone);
      var r = panel.getBoundingClientRect();
      var valueText = tile.querySelector('.stat-value') === null ? '' : tile.querySelector('.stat-value').textContent;
      var rowSelector = zone === 'pairs' ? 'tbody tr[data-pair]' : 'tbody tr[data-entry]';
      var others = Array.prototype.filter.call(document.querySelectorAll('.kpi-expansion'), function (other) { return other.id !== panel.id; });
      return JSON.stringify({
        tileExpanded: tile.getAttribute('aria-expanded'),
        tileOpenClass: tile.classList.contains('is-open'),
        panelHidden: panel.hidden,
        panelTop: Math.round(r.top),
        panelBottom: Math.round(r.bottom),
        visibleHeight: Math.round(Math.max(0, Math.min(r.bottom, window.innerHeight) - Math.max(r.top, 0))),
        viewportHeight: window.innerHeight,
        rowCount: panel.querySelectorAll(rowSelector).length,
        tileNumber: parseInt(valueText.replace(/[^0-9]/g, ''), 10),
        othersHidden: others.every(function (other) { return other.hidden; })
      });
    })()`)
  )
}

for (const [width, height] of [
  [1366, 768],
  [800, 600],
]) {
  const viewport = `${width}x${height}`
  await loadPage(width, height)

  const layout = JSON.parse(
    await evaluate(`(function(){
      var row = document.querySelector('.stat-row');
      var tiles = Array.prototype.slice.call(document.querySelectorAll('.stat-tile[data-kpi]'));
      var tops = tiles.map(function (tile) { return Math.round(tile.getBoundingClientRect().top); });
      var distinctTops = tops.filter(function (top, index) { return tops.indexOf(top) === index; });
      var rowRect = row === null ? null : row.getBoundingClientRect();
      return JSON.stringify({
        rowCount: document.querySelectorAll('.stat-row').length,
        tileCount: tiles.length,
        rowChildren: row === null ? 0 : row.querySelectorAll(':scope > .stat-tile[data-kpi]').length,
        distinctTops: distinctTops.length,
        rowDisplay: row === null ? '' : window.getComputedStyle(row).display,
        rowBottom: rowRect === null ? null : Math.round(rowRect.bottom),
        viewportHeight: window.innerHeight
      });
    })()`)
  )
  // .stat-row is `repeat(auto-fit, minmax(180px, 1fr))`: one line is the desktop
  // contract (the shipped break stacked four full-width blocks = four lines).
  // Narrow viewports legitimately wrap to a 2x2 grid — still ONE row container.
  const singleLine = layout.distinctTops === 1
  const containedWrap = width >= 1024 ? singleLine : layout.distinctTops <= 2
  check(
    layout.rowCount === 1 && layout.tileCount === 4 && layout.rowChildren === 4 && containedWrap,
    `AC1 [${viewport}] layout: the four count tiles sit in ONE row container (${width >= 1024 ? 'single line' : 'auto-fit wrap <= 2 lines'}; the shipped break stacked four full-width blocks)`,
    JSON.stringify(layout)
  )
  check(/flex|grid/.test(layout.rowDisplay) && layout.rowBottom <= layout.viewportHeight, `AC1 [${viewport}] layout: the KPI row is visible above the fold (${layout.rowDisplay}, bottom=${layout.rowBottom} <= ${layout.viewportHeight})`, JSON.stringify(layout))

  for (const zone of ['total', 'hot', 'index', 'pairs']) {
    // open
    await clickSelector(`#kpi-${zone}`)
    const opened = await zoneState(zone)
    check(
      opened.tileExpanded === 'true' && opened.panelHidden === false && opened.visibleHeight >= 120,
      `AC1/AC5 [${viewport}] ${zone}: the panel opens VISIBLY inside the viewport (visible height ${opened.visibleHeight}px)`,
      JSON.stringify(opened)
    )
    const expectedTitle = { total: '条目明细 · 全部', hot: '热区条目', index: '持久条目', pairs: '产物对 · artifacts/' }[zone]
    const panelTitle = await evaluate(`((document.querySelector('#exp-${zone} .exp-title') ?? {}).textContent ?? '').trim()`)
    check(String(panelTitle).includes(expectedTitle), `AC1/AC2 [${viewport}] ${zone}: the opened panel is the expected panel (title contains 「${expectedTitle}」)`, String(panelTitle))
    check(
      opened.rowCount === EXPECT[zone] && opened.rowCount === opened.tileNumber,
      `AC1 [${viewport}] ${zone}: expanded row count equals the tile count (rows=${opened.rowCount}, tile=${opened.tileNumber}, truth=${EXPECT[zone]})`,
      JSON.stringify(opened)
    )
    check(opened.othersHidden === true, `AC2 [${viewport}] ${zone}: opening this tile leaves every other panel closed (no cross-talk)`, JSON.stringify(opened))

    // close by clicking the tile again, reopen, close by clicking the panel head
    await clickSelector(`#kpi-${zone}`)
    const closed = await zoneState(zone)
    check(closed.tileExpanded === 'false' && closed.panelHidden === true, `AC1/AC2 [${viewport}] ${zone}: clicking the tile again collapses it`, JSON.stringify(closed))

    await clickSelector(`#kpi-${zone}`)
    const reopened = await zoneState(zone)
    check(reopened.tileExpanded === 'true' && reopened.panelHidden === false && reopened.visibleHeight >= 120, `AC2 [${viewport}] ${zone}: the expand/collapse cycle can be repeated`, JSON.stringify(reopened))

    await clickSelector(`#exp-${zone} .exp-head`)
    const headClosed = await zoneState(zone)
    check(headClosed.panelHidden === true && headClosed.tileExpanded === 'false', `AC1 [${viewport}] ${zone}: clicking the panel head collapses it`, JSON.stringify(headClosed))

    // AC4 — Esc while focus is inside the open expansion collapses + refocuses the tile
    await clickSelector(`#kpi-${zone}`)
    await evaluate(`document.getElementById('exp-${zone}').querySelector('.exp-head').focus()`)
    await pressKey('Escape', 'Escape', 27)
    const escaped = await zoneState(zone)
    const focused = await evaluate('document.activeElement === null ? "" : document.activeElement.id')
    check(escaped.panelHidden === true && escaped.tileExpanded === 'false' && focused === `kpi-${zone}`, `AC4 [${viewport}] ${zone}: Esc collapses the expansion and hands focus back to its tile`, `hidden=${escaped.panelHidden} expanded=${escaped.tileExpanded} focus=${focused}`)
  }

  if (width === 1366) {
    // AC3 — entry row detail inside the total panel
    await clickSelector('#kpi-total')
    await clickSelector('#exp-total tbody tr[data-entry]')
    const entryDetail = JSON.parse(
      await evaluate(`(function(){
        var row = document.querySelector('#exp-total tbody tr[data-entry]');
        var detail = document.getElementById(row.getAttribute('aria-controls'));
        var r = detail.getBoundingClientRect();
        var text = detail.textContent;
        return JSON.stringify({
          visible: detail.hidden === false && Math.round(r.height) > 0 && Math.round(Math.max(0, Math.min(r.bottom, window.innerHeight) - Math.max(r.top, 0))) > 20,
          hasZone: text.indexOf('所属区') >= 0,
          hasTags: text.indexOf('tags') >= 0,
          hasFileCount: text.indexOf('涉及文件数') >= 0,
          hasPath: text.indexOf('记录路径') >= 0,
          hasRegisteredAt: text.indexOf('注册时间') >= 0,
          hasOpenAction: detail.querySelector('a[href^="vscode://file/"]') !== null && text.indexOf('在编辑器中打开') >= 0,
          hasCopyAction: detail.querySelector('button[data-copy]') !== null && text.indexOf('复制路径') >= 0
        });
      })()`)
    )
    check(
      entryDetail.visible && entryDetail.hasZone && entryDetail.hasTags && entryDetail.hasFileCount && entryDetail.hasPath && entryDetail.hasRegisteredAt && entryDetail.hasOpenAction && entryDetail.hasCopyAction,
      'AC3 entry detail: the row expands in place with 所属区/tags/涉及文件数/记录路径/注册时间 + editor-open + copy-path actions',
      JSON.stringify(entryDetail)
    )
    await clickSelector('#exp-total tbody tr[data-entry]')

    // AC3 — pair row detail inside the pairs panel
    await clickSelector('#kpi-pairs')
    await clickSelector('#exp-pairs tbody tr[data-pair]')
    const pairDetail = JSON.parse(
      await evaluate(`(function(){
        var row = document.querySelector('#exp-pairs tbody tr[data-pair]');
        var detail = document.getElementById(row.getAttribute('aria-controls'));
        var r = detail.getBoundingClientRect();
        var text = detail.textContent;
        return JSON.stringify({
          visible: detail.hidden === false && Math.round(r.height) > 0 && Math.round(Math.max(0, Math.min(r.bottom, window.innerHeight) - Math.max(r.top, 0))) > 20,
          hasOpenAction: detail.querySelector('a[href^="vscode://file/"]') !== null && text.indexOf('在编辑器中打开') >= 0,
          hasCopyAction: detail.querySelector('button[data-copy]') !== null && text.indexOf('复制路径') >= 0
        });
      })()`)
    )
    check(pairDetail.visible && pairDetail.hasOpenAction && pairDetail.hasCopyAction, 'AC3 pair detail: the pair row expands in place with its detail + editor-open + copy-path actions', JSON.stringify(pairDetail))
    await clickSelector('#exp-pairs tbody tr[data-pair]')

    // AC5 — top-bar refresh (swap <main>) then click again
    await evaluate(`document.getElementById('kpi-total').dataset.qaRefreshMark = '1'`)
    await clickSelector('#ops-refresh')
    await waitFor(
      async () => (await evaluate(`document.getElementById('kpi-total') !== null && document.getElementById('kpi-total').dataset.qaRefreshMark !== '1' && document.querySelectorAll('.stat-tile.is-expandable[data-kpi]').length === 4`)) === true,
      'refresh swap + KPI re-bind'
    )
    await clickSelector('#kpi-total')
    const afterRefresh = await zoneState('total')
    check(
      afterRefresh.tileExpanded === 'true' && afterRefresh.panelHidden === false && afterRefresh.visibleHeight >= 120 && afterRefresh.rowCount === EXPECT.total,
      'AC5 refresh: after the top-bar refresh swaps <main> the count tile still opens its panel visibly',
      JSON.stringify(afterRefresh)
    )
    await clickSelector('#kpi-total')

    // AC5 — keyboard R shortcut refresh, same assertion
    await evaluate(`document.getElementById('kpi-hot').dataset.qaRefreshMark = '1'`)
    await evaluate('document.activeElement && document.activeElement.blur ? document.activeElement.blur() : null')
    await pressKey('r', 'KeyR', 82)
    await waitFor(
      async () => (await evaluate(`document.getElementById('kpi-hot') !== null && document.getElementById('kpi-hot').dataset.qaRefreshMark !== '1' && document.querySelectorAll('.stat-tile.is-expandable[data-kpi]').length === 4`)) === true,
      'R-shortcut refresh swap + KPI re-bind'
    )
    await clickSelector('#kpi-hot')
    const afterShortcut = await zoneState('hot')
    check(
      afterShortcut.tileExpanded === 'true' && afterShortcut.panelHidden === false && afterShortcut.visibleHeight >= 120 && afterShortcut.rowCount === EXPECT.hot,
      'AC5 refresh: after the R shortcut refreshes the page the hot-zone tile still opens its panel visibly',
      JSON.stringify(afterShortcut)
    )
    await clickSelector('#kpi-hot')
  }
}

// ── AC7: the fix write-up names the breakpoint and why the old contracts missed it ──
const notesPath = join(repoRoot, '.rdd', 'changes', 'archive', '2026-12-02-ops-dashboard-project-home', 'dev', 'implementation-notes-exploration-kpi-expansion.md')
const notes = readFileSync(notesPath, 'utf8')
const notesRootCause = /根因定位结论/.test(notes) && /stat-row/.test(notes) && /(样式|装配)/.test(notes)
const notesMissed = /为什么现有契约测试没拦住/.test(notes) && /(stub|布局|几何)/.test(notes)
check(notesRootCause && notesMissed, 'AC7 root cause: the fix notes identify the breakpoint (missing .stat-row 样式/装配) and why the existing contract tests missed it (no layout/geometry dimension)', `rootCause=${notesRootCause} missed=${notesMissed}`)
const contractTest = readFileSync(join(repoRoot, 'rdd-engine', 'tests', 'test-dashboard-page-contract.mjs'), 'utf8')
check(/stat-row/.test(contractTest) && /checkExplorationKpiRow/.test(contractTest), 'AC7 regression anchor: the page-contract test now pins the KPI row itself (Section F), so deleting the wrapper turns the suite red')

await finish()

async function finish() {
  const failed = results.filter((result) => result.kind === 'FAIL').length
  const skipped = results.filter((result) => result.kind === 'SKIP').length
  console.log(`\nSUMMARY total=${results.length} pass=${results.length - failed - skipped} fail=${failed} skip=${skipped}`)
  for (const cleanup of cleanups.reverse()) {
    try {
      await cleanup()
    } catch {
      /* best-effort cleanup */
    }
  }
  process.exitCode = failed === 0 ? 0 : 1
  process.exit(failed === 0 ? 0 : 1)
}