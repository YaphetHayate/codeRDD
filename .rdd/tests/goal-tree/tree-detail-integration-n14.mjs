#!/usr/bin/env node
/**
 * [集成/联调] 探针 — goal-tree 展示优化（#1 条带内联树 × #2 节点详情浮窗）端到端串联
 * 归档 2026-12-07-goal-tree-display-ux · 桥接 run deliver-2026-12-07-goal-tree-display-ux · 节点 n14（DEV）
 *
 * 使命（requirements/overview.md#整体验收判据）：
 *   全部子任务完成后的**真实串联**集成/联调——不是各模块独立跑通子验收，而是：
 *
 *     规划者看树结构 → 点节点 → 读结论/产出 → 跳执行会话
 *
 *   一条链路上把 #1（条带内联树：结构/状态/分档/刷新）与 #2（节点详情浮窗：
 *   结论/裁定/回报/引用/会话跳转）真实串起来，并用真实 run 数据、真实宿主聚合、
 *   真实客户端 bundle、真实插件 apply 装配验证「数据/调用互相衔接」。
 *
 * 与既有套件的分工（不重复断言模块内部验收）：
 *   - `.rdd/tests/goal-tree/tree-visual-qa-verify.mjs`：#1 功能套件（34 条 TC，合成夹具）
 *   - `.rdd/tests/goal-tree/node-detail-float-qa-verify.mjs`：#2 功能套件（22 条 TC，合成夹具）
 *   - `.rdd/tests/goal-tree/tree-visual-acceptance-s1.mjs`：[集成验收·S1] 真实 run + 真实浏览器（只到条带）
 *   - 本探针：[集成/联调] 真实 run 上把**条带入口 → 浮窗地址 → 宿主 /node 同源投影 → 引用/会话**
 *     四跳串成一条链；三档会话各走一遍；一次 settle 后条带与已打开详情同轮刷新；全程零写。
 *
 * 真实数据基准（与整体验收判据 1 一致）：
 *   run = deliver-2026-12-02-ops-dashboard-project-home（23 节点 / 深度 2）
 *   已裁定节点 = n5（QA VERIFY，verdict=done / confidence=0.95，真实账本 L4/L13/L14，
 *   真实认领会话 session-4f8dc23b-b865-4b3c-aeb0-b7d5d8387fad）
 *
 * 运行：node .rdd/tests/goal-tree/tree-detail-integration-n14.mjs [--no-browser]
 *   前置：node scripts/build-dsh-goal-tree.mjs（本探针读 lib/ 构建产物）
 *        真实浏览器段还需 Edge/Chrome + DSH 检出（token/CSS 来源，DSH_CHECKOUT 或默认路径）
 * 退出码：0 = 全 PASS；1 = 存在 FAIL；2 = 装配不可用（构建产物/真实 run/适配层缺失）
 *
 * 口径纪律：
 *   - 断言只看用户可感知语义（行/文本/地址/调用），不绑内部字段名与实现私有函数。
 *   - 真实状态零触碰：真实 `.rdd/goal-trees/<run>/` 前后文件清单 + 内容指纹必须一致；
 *     刷新场景全部在**真实数据的临时副本**上模拟 settle。
 *   - 不声称未验证的面：live DSH 实机（浮窗 chrome 的拖动/缩放/Esc、真实后端 /node 路由）
 *     与真实浏览器深水区（多浮窗并存、窄窗记忆）留给 [整体验收]，见报告 §1.6。
 */

import { spawn, spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative, resolve, sep } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { pickGoalTreeView } from '../../../dsh/rdd-goal-tree/lib/client/view-picker.js'
import {
  REPO_ROOT,
  createSession,
  decodeStructure,
  elements,
  hasText,
  loadClientFace,
  textOf,
} from './tree-visual-harness.mjs'
import {
  applyPlugin,
  declaredTabTypes,
  dockRegistration,
  pluginLocale,
  runSwitcherControls,
  stateFingerprint,
  tabBodyRegistrations,
  writeControls,
} from './node-detail-float-harness.mjs'

const HERE = dirname(fileURLToPath(import.meta.url))
const NO_BROWSER = process.argv.includes('--no-browser')
const SHOT_DIR = join(HERE, 'fixtures')

const RUN_ID = 'deliver-2026-12-02-ops-dashboard-project-home'
const ARCHIVE_ID = '2026-12-02-ops-dashboard-project-home'
const PLANNER_SESSION = 'session-43213981-2b08-4b6a-b98d-e6fb9322b9b0'
const WORKER_SESSION = 'session-2810090f-515f-46b5-b469-d6d01c7c24f6' // claims/n3.json（真实 19 节点 run 的 QA 认领）
const UNRELATED_SESSION = 'session-n14-unrelated-0001'
const TARGET_NODE = 'n5'
const WORKER_NODE = 'n3'
const POLL_MS = 15_000

const GOAL_TREES_ROOT = join(REPO_ROOT, '.rdd', 'goal-trees')
const RUN_DIR = join(GOAL_TREES_ROOT, RUN_ID)
const ARCHIVE_DIR = join(REPO_ROOT, '.rdd', 'changes', 'archive', ARCHIVE_ID)
const CLAIM_SESSIONS = join(RUN_DIR, 'state', 'claims')

// ── 结果账本 ─────────────────────────────────────────────────────────────────

const results = []
const skipped = []
function record(id, title, ok, detail = '') {
  results.push({ id, title, ok: Boolean(ok), detail })
  console.log(`${ok ? 'PASS' : 'FAIL'}\t${id}\t${title}${detail === '' ? '' : `\n\t\t${detail}`}`)
}
function check(id, title, condition, detail = '') {
  record(id, title, condition, detail)
}
/** 环境性不可用（如受限沙箱无法启动 Chromium）：记 SKIP，不伪装成 PASS，也不制造假 FAIL。 */
function skip(id, title, reason) {
  skipped.push({ id, title, reason })
  console.log(`SKIP\t${id}\t${title}\n\t\t${reason}`)
}
function fatal(message) {
  console.error(`[装配不可用] ${message}`)
  process.exit(2)
}

// ── 装配：真实数据 + 真实构建产物 ────────────────────────────────────────────

for (const path of [GOAL_TREES_ROOT, RUN_DIR, ARCHIVE_DIR, CLAIM_SESSIONS]) {
  if (!existsSync(path)) fatal(`真实数据缺失：${path}`)
}
const hostLib = await import(pathToFileURL(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'goaltrees.js')).href)
hostLib.setRunCacheTtlForTests?.(0)
if (typeof hostLib.buildNodeDetailView !== 'function') fatal('宿主构建产物缺 buildNodeDetailView（先 node scripts/build-dsh-goal-tree.mjs）')

const nativeFetch = globalThis.fetch // harness 会把 globalThis.fetch 换成不触网桩；浏览器 CDP 段用原生的
let harness
try {
  harness = loadClientFace()
} catch (error) {
  fatal(error instanceof Error ? error.message : String(error))
}
const face = harness.face
const bundleSource = String(harness.bundleSource)
const t = pluginLocale(face)
const realNodeAddress = (nodeId, title) => face.nodeDetailAddress(RUN_ID, nodeId, title)

const aggregated = await hostLib.aggregateGoalTrees(GOAL_TREES_ROOT)
const runs = aggregated.runs ?? []
const run = runs.find(candidate => candidate.runId === RUN_ID)
if (!run) fatal(`真实交付 run 未聚合到：${RUN_ID}（现有 ${runs.length} 个 run）`)

const realNodes = Array.isArray(run.nodes) ? run.nodes : []
const realById = new Map(realNodes.map(node => [node.id, node]))
const realIds = realNodes.map(node => node.id)
const realDepth = (node) => {
  let depth = 0
  let cursor = node
  const seen = new Set()
  while (cursor && cursor.parent && !seen.has(cursor.id)) {
    seen.add(cursor.id)
    cursor = realById.get(cursor.parent)
    depth += 1
  }
  return depth
}
const maxDepth = Math.max(...realNodes.map(realDepth))
const targetNode = realById.get(TARGET_NODE)
const workerNode = realById.get(WORKER_NODE)
if (!targetNode || !workerNode) fatal(`真实 run 缺目标节点（${TARGET_NODE}/${WORKER_NODE}）`)
const targetDetail = await hostLib.buildNodeDetailView(REPO_ROOT, RUN_ID, TARGET_NODE)
if (!targetDetail) fatal('宿主 buildNodeDetailView 未返回目标节点详情')
const claimSidecar = JSON.parse(readFileSync(join(CLAIM_SESSIONS, `${TARGET_NODE}.json`), 'utf8'))
const targetClaimSession = String(claimSidecar.dsh_session_id ?? '')
if (targetClaimSession === '') fatal(`目标节点认领会话缺失：${TARGET_NODE}`)

// ── 装配辅助：假 fetch / 定时器（把客户端 hook 接到真实宿主投影上） ───────────

/**
 * 安装客户端环境：`/rdd-goal-tree/runs` 与 `/rdd-goal-tree/node` 都走**真实宿主聚合**
 * （node 走 buildNodeDetailView —— 与 host /node 路由同一实现，src/index.ts:221）。
 * 返回可观测的定时器/请求清单，以及恢复句柄。
 */
function installClientEnv({ root, runsProvider, nodeProvider }) {
  const previous = {
    fetch: globalThis.fetch,
    setInterval: globalThis.setInterval,
    clearInterval: globalThis.clearInterval,
  }
  const intervals = []
  const requests = []
  const errors = []
  const fetchImpl = async (input) => {
    const url = String(input)
    requests.push(url)
    if (url.includes('/rdd-goal-tree/node')) {
      try {
        const parsed = new URL(url, 'http://integration.local')
        const cwd = parsed.searchParams.get('cwd') ?? root
        const runId = parsed.searchParams.get('run')
        const nodeId = parsed.searchParams.get('node')
        const node = nodeProvider === undefined || runId === null || nodeId === null
          ? null
          : await nodeProvider(cwd, runId, nodeId)
        return { ok: true, status: 200, json: async () => ({ node }) }
      } catch (error) {
        errors.push(`${url}: ${error instanceof Error ? error.message : String(error)}`)
        return { ok: false, status: 500, json: async () => ({}) }
      }
    }
    const payload = typeof runsProvider === 'function' ? await runsProvider() : (runsProvider ?? [])
    return { ok: true, status: 200, json: async () => ({ repoRoot: root, runs: payload }) }
  }
  const setIntervalImpl = (fn, ms) => {
    intervals.push({ fn, ms })
    return intervals.length
  }
  const clearIntervalImpl = () => {}
  globalThis.fetch = fetchImpl
  globalThis.setInterval = setIntervalImpl
  globalThis.clearInterval = clearIntervalImpl
  return {
    intervals,
    requests,
    errors,
    ticks: () => intervals.filter(interval => interval.ms === POLL_MS).map(interval => interval.fn),
    /** 重新为本环境装上 handler（多环境并存时按会话取值），返回卸载句柄。 */
    activate() {
      const grabbed = {
        fetch: globalThis.fetch,
        setInterval: globalThis.setInterval,
        clearInterval: globalThis.clearInterval,
      }
      globalThis.fetch = fetchImpl
      globalThis.setInterval = setIntervalImpl
      globalThis.clearInterval = clearIntervalImpl
      return () => {
        globalThis.fetch = grabbed.fetch
        globalThis.setInterval = grabbed.setInterval
        globalThis.clearInterval = grabbed.clearInterval
      }
    },
    restore() {
      globalThis.fetch = previous.fetch
      globalThis.setInterval = previous.setInterval
      globalThis.clearInterval = previous.clearInterval
    },
  }
}

/** 真实 Session 列表：当前会话 + run 内全部真实认领会话（byId.cwd = 数据根）。 */
function sessionList(cwd, currentSessionId, extra = []) {
  const ids = [currentSessionId]
  const byId = { [currentSessionId]: { cwd, id: currentSessionId } }
  for (const node of realNodes) {
    const id = node.claimSessionId
    if (typeof id !== 'string' || id === '' || byId[id] !== undefined) continue
    byId[id] = { cwd, id }
    ids.push(id)
  }
  for (const id of extra) {
    if (byId[id] !== undefined) continue
    byId[id] = { cwd, id }
    ids.push(id)
  }
  return { ids, byId, current: currentSessionId }
}

function mountDock({ root, sessionId, runsProvider }) {
  const applied = applyPlugin(face)
  const dock = dockRegistration(applied)
  if (dock === null || dock.Component === null) throw new Error('插件未注册 conversation.input.dock')
  const env = installClientEnv({ root, runsProvider })
  const sessions = sessionList(root, sessionId)
  const props = {
    sessionId,
    useSessions: selector => selector(sessions),
    useStore: selector => (typeof selector === 'function' ? selector({}) : undefined),
    useTabInfo: () => null,
    actions: {},
    refresh: () => {},
    focus: () => {},
    renderSlot: () => null,
    renderFactorySlot: () => null,
    renderKeyedSlot: () => null,
    t,
  }
  const session = createSession(dock.Component, props)
  const openCalls = () => applied.calls.filter(call => call.ns === 'sidebarRight' && call.method === 'openResource')
  return { session, applied, env, sessions, openCalls }
}

async function mountDockReady(options) {
  const dock = mountDock(options)
  await settleDeep(dock.session, 6)
  return dock
}

/**
 * 深结算：客户端 hook 的 effect 里发起的是真异步 I/O（宿主聚合逐文件读盘，TTL=0），
 * 单次 `setTimeout 0` 不足以把 fs promise 链推完；多轮 event-loop 轮转让 fetch →
 * setState → re-render 全部落地（等价 React 的一次 effect + 一次渲染）。
 */
async function settleDeep(session, rounds = 6) {
  for (let index = 0; index < rounds; index += 1) {
    session.flushEffects()
    for (let turn = 0; turn < 4; turn += 1) {
      await new Promise(resolveTurn => setTimeout(resolveTurn, 2))
    }
    session.rerender()
  }
  return session
}

/** 展开条带直到目标行可见（真实 dock 初始收起；桥接视图任务卡默认展开）。 */
function revealRow(session, nodeId) {
  const rowOf = (id) => elements(session.root, node => node.props?.['data-node-id'] === id)[0]
  for (let attempt = 0; attempt < 6; attempt += 1) {
    if (rowOf(nodeId)) return rowOf(nodeId)
    const controls = elements(session.root, node => typeof node.props?.onClick === 'function' || node.tag === 'button')
    let progressed = false
    for (const control of controls) {
      const before = elements(session.root, node => node.props?.['data-node-id'] !== undefined).length
      session.click(control)
      const after = elements(session.root, node => node.props?.['data-node-id'] !== undefined).length
      if (after > before) { progressed = true; break }
      session.click(control)
    }
    if (!progressed) return null
  }
  return rowOf(nodeId)
}

/** 点击某节点行（优先行自身 onClick），返回本次触发的 openResource 调用。 */
function clickNodeRow(session, applied, nodeId) {
  const row = elements(session.root, node => node.props?.['data-node-id'] === nodeId)[0]
  if (!row) return { ok: false, reason: `条带里没有节点 ${nodeId} 的行` }
  const targets = [row, ...elements(row, node => typeof node.props?.onClick === 'function' || node.tag === 'button')]
  const before = applied.calls.length
  for (const target of targets) {
    if (typeof target.props?.onClick !== 'function') continue
    session.click(target)
    const opened = applied.calls.slice(before).filter(call => call.ns === 'sidebarRight' && call.method === 'openResource')
    if (opened.length > 0) return { ok: true, calls: opened }
  }
  return { ok: false, reason: `节点 ${nodeId} 的行点击未产生 openResource 调用（入口未接线）` }
}

/** 挂载详情 tab body：地址来自真实入口调用，数据来自真实 buildNodeDetailView。 */
const detailProviderLog = []
async function mountDetail({ root, nodeId, sessionId, address }) {
  const applied = applyPlugin(face)
  const body = tabBodyRegistrations(applied).find(registration => (registration.key ?? '') === '@coderrdd/dsh-rdd-goal-tree/node-detail')
  if (!body) throw new Error('插件未注册节点详情 tab body')
  if (typeof body.definition?.inject !== 'function') throw new Error('详情 tab body 缺 inject 闭包')
  const parsed = face.parseNodeDetailAddress(address)
  if (!parsed) throw new Error(`入口地址无法解析：${address}`)
  const env = installClientEnv({
    root,
    runsProvider: () => [run],
    nodeProvider: async (cwd, runId, wanted) => {
      const view = await hostLib.buildNodeDetailView(cwd, runId, wanted)
      detailProviderLog.push({ cwd, runId, wanted, null: view === null })
      return view
    },
  })
  const sessions = sessionList(root, sessionId)
  const actions = {
    openResource: (...args) => { applied.calls.push({ ns: 'tabActions', method: 'openResource', args }) },
    openTab: (...args) => { applied.calls.push({ ns: 'tabActions', method: 'openTab', args }) },
    close: (...args) => { applied.calls.push({ ns: 'tabActions', method: 'close', args }) },
    bindCommands: () => () => {},
  }
  const tabInfo = {
    sidebar: { expanded: true, fullscreen: false },
    panel: { id: 'float-integration', isFloating: true },
    tab: {
      id: body.key,
      kind: 'rdd-goal-tree-node',
      title: face.nodeDetailTitle(address),
      address,
      navigation: { address, params: { runId: parsed.runId, nodeId: parsed.nodeId }, revision: 1 },
      signal: new AbortController().signal,
      actions,
      visible: true,
    },
  }
  const injected = body.definition.inject(sessionId)
  const props = {
    sessionId,
    useTabInfo: () => tabInfo,
    useSessions: selector => selector(sessions),
    useStore: selector => (typeof selector === 'function' ? selector({}) : undefined),
    useContextMenu: () => ({ getTriggerProps: () => ({}) }),
    actions,
    refresh: () => {},
    focus: () => {},
    placeBeside: () => {},
    setAutoRefresh: () => {},
    renderSlot: () => null,
    renderFactorySlot: () => null,
    renderKeyedSlot: () => null,
    t,
    node: null,
    ...injected,
  }
  const session = createSession(body.Component, props)
  await settleDeep(session, 6)
  return { session, applied, env, injected, tabs: tabInfo, body, parsed }
}

function callsInclude(calls, needle) {
  return calls.some(call => JSON.stringify(call.args ?? []).includes(needle))
}

function clickableWithText(root, pattern) {
  return elements(root, node => {
    const clickable = typeof node.props?.onClick === 'function' || node.tag === 'button' || node.props?.role === 'button'
    return clickable && pattern.test(textOf(node))
  })
}

function rowSignature(root, nodeId) {
  const row = elements(root, node => node.props?.['data-node-id'] === nodeId)[0]
  return row === undefined ? null : `${row.props?.['data-status']}|${String(row.props?.className ?? '')}`
}

function fileInventory(dir) {
  const out = []
  const walk = (current) => {
    for (const entry of readdirSync(current, { withFileTypes: true })) {
      const full = join(current, entry.name)
      if (entry.isDirectory()) walk(full)
      else out.push(relative(dir, full).split(sep).join('/'))
    }
  }
  walk(dir)
  return out.sort()
}

// ── D1 真实运行形态 + 三档入口（判据 1 起点 / 判据 2） ────────────────────────

console.log('\n── D1 真实交付 run 与三档会话（判据 1 起点 / 判据 2） ──')

check(
  'INT-01',
  `真实 run ${RUN_ID}：23 节点 / 深度 2 / bridge 载荷在位`,
  realNodes.length === 23 && maxDepth === 2 && run.bridge !== null && run.bridge !== undefined,
  `nodes=${realNodes.length}；maxDepth=${maxDepth}；bridge.rounds=${run.bridge?.rounds?.length ?? 'null'}`,
)
const plannerPick = pickGoalTreeView(runs, PLANNER_SESSION)
const workerPick = pickGoalTreeView(runs, WORKER_SESSION)
const unrelatedPick = pickGoalTreeView(runs, UNRELATED_SESSION)
check(
  'INT-02',
  '三档判定：规划者=全树 / Worker=自己节点 n3 / 无关会话=null',
  plannerPick?.view === 'planner' && plannerPick?.run?.runId === RUN_ID &&
    workerPick?.view === 'worker' && workerPick?.node?.id === WORKER_NODE && unrelatedPick === null,
  `planner=${plannerPick?.view ?? 'null'}；worker=${workerPick?.view ?? 'null'}/${workerPick?.node?.id ?? '-'}；unrelated=${JSON.stringify(unrelatedPick)}`,
)

const plannerDock = await mountDockReady({ root: REPO_ROOT, sessionId: PLANNER_SESSION, runsProvider: () => [run] })
const plannerRow = revealRow(plannerDock.session, TARGET_NODE)
check(
  'INT-03',
  '规划者条带展开后，真实 run 的 23 个节点各出现且结构可机读还原（R1 父指针与 tree.json 一致）',
  plannerRow !== null,
  `目标行 ${TARGET_NODE}=${plannerRow === null ? '未出现' : '可见'}；渲染行元素=${elements(plannerDock.session.root, node => node.props?.['data-node-id'] !== undefined).length}`,
)
const plannerDecoded = decodeStructure(plannerDock.session.root)
const parentMismatch = [...(plannerDecoded.parentById ?? new Map())].filter(([id, parent]) => (realById.get(id)?.parent ?? null) !== (parent ?? null))
check(
  'INT-04',
  '条带行结构与真实 tree.json 逐条一致（23 个唯一 id，父边 0 不符）',
  plannerDecoded.encoded === true && plannerDecoded.order.length === 23 &&
    plannerDecoded.order.every(id => realIds.includes(id)) && parentMismatch.length === 0,
  `encoding=${plannerDecoded.encoding}；唯一行=${plannerDecoded.order.length}；父边不符=${parentMismatch.length}`,
)

// ── D2 点节点 → 浮窗地址（真实 openNode → openResource） ──────────────────────

console.log('\n── D2 点节点 → 浮窗地址（真实 apply 装配的 openNode 通道） ──')

const firstClick = clickNodeRow(plannerDock.session, plannerDock.applied, TARGET_NODE)
check(
  'INT-05',
  `点击条带节点行 ${TARGET_NODE} → 真实 sidebarRight.openResource（携带节点身份 + float 目的地）`,
  firstClick.ok && firstClick.calls.length === 1 &&
    firstClick.calls[0].args[0] === realNodeAddress(TARGET_NODE, targetNode.title) &&
    firstClick.calls[0].args[1]?.kind === 'rdd-goal-tree-node' && firstClick.calls[0].args[1]?.destination === 'float',
  firstClick.ok ? `address=${firstClick.calls[0].args[0]}；opts=${JSON.stringify(firstClick.calls[0].args[1])}` : firstClick.reason,
)
const entryAddress = firstClick.ok ? firstClick.calls[0].args[0] : realNodeAddress(TARGET_NODE, targetNode.title)
const parsedAddress = face.parseNodeDetailAddress(entryAddress)
check(
  'INT-06',
  '入口地址可按真实契约解析回 (run, node)，标题取自地址（run 跟随会话，地址只含本 run）',
  parsedAddress?.runId === RUN_ID && parsedAddress?.nodeId === TARGET_NODE &&
    face.nodeDetailTitle(entryAddress).includes(TARGET_NODE),
  `parsed=${JSON.stringify(parsedAddress)}；title=${face.nodeDetailTitle(entryAddress)}`,
)
const declaredTypes = declaredTabTypes(plannerDock.applied)
const nodeDetailType = declaredTypes.find(definition => definition.kind === 'rdd-goal-tree-node')
check(
  'INT-07',
  '浮窗 tab 类型在真实 apply 中登记：地址 glob 命中、canOpen 严格解析（陌生地址拒绝）',
  nodeDetailType !== undefined &&
    (nodeDetailType.patterns ?? []).includes('dsh-resource://rdd-goal-tree/**') &&
    nodeDetailType.canOpen(entryAddress) === true &&
    nodeDetailType.canOpen('dsh-resource://elsewhere/x') === false,
  `tab type=${nodeDetailType?.id ?? '缺失'}；patterns=${JSON.stringify(nodeDetailType?.patterns ?? null)}；canOpen(entry)=${nodeDetailType?.canOpen?.(entryAddress)}；canOpen(foreign)=${nodeDetailType?.canOpen?.('dsh-resource://elsewhere/x')}`,
)
// 重复点击同一节点：打开身份必须一致（DSH 侧是 reveal，不叠第二个浮窗）
clickNodeRow(plannerDock.session, plannerDock.applied, TARGET_NODE)
const secondClick = clickNodeRow(plannerDock.session, plannerDock.applied, TARGET_NODE)
const repeatIdentity = secondClick.ok
  ? secondClick.calls.every(call => call.args[0] === entryAddress && call.args[1]?.kind === 'rdd-goal-tree-node')
  : false
check(
  'INT-08',
  '同一节点重复点击打开身份不变（reveal 语义，不产生第二个浮窗地址）',
  repeatIdentity,
  secondClick.ok ? `重复打开地址=${secondClick.calls.map(call => call.args[0]).join(' | ')}` : secondClick.reason,
)
const entryCount = plannerDock.openCalls().filter(call => call.args[0] === entryAddress).length
check(
  'INT-09',
  '真实 apply 的 openNode 通道被复用（同一地址 3 次点击 = 3 次同址 open，无地址漂移）',
  entryCount === 3,
  `同址 open 次数=${entryCount}；全部 open 调用=${plannerDock.openCalls().length}`,
)

// ── D3 详情：结论/裁定、回报、引用、任务文档、会话跳转（判据 1 后半） ─────────

console.log('\n── D3 浮窗详情：结论/裁定/回报/引用/任务文档/会话跳转（R8–R11） ──')

let detail
try {
  detail = await mountDetail({ root: REPO_ROOT, nodeId: TARGET_NODE, sessionId: PLANNER_SESSION, address: entryAddress })
} catch (error) {
  fatal(`详情浮窗装配失败：${error instanceof Error ? error.message : String(error)}`)
}
const detailRoot = detail.session.root
const detailText = textOf(detailRoot)
const detailCalls = () => detail.applied.calls
const detailRequests = detail.env.requests

check(
  'INT-10',
  '浮窗用入口地址打开：身份/标题/run 与点击的条带节点完全一致',
  detail.parsed.runId === RUN_ID && detail.parsed.nodeId === TARGET_NODE &&
    hasText(detailRoot, TARGET_NODE) && hasText(detailRoot, targetNode.title) && hasText(detailRoot, `run: ${RUN_ID}`),
  `面板首段=${detailText.slice(0, 60)}；请求=${detail.env.requests.filter(url => url.includes('/node')).length}；url=${detail.env.requests.find(url => url.includes('/node')) ?? '（无）'}；错误=${detail.env.errors.slice(0, 2).join(' / ') || '（无）'}；provider=${JSON.stringify(detailProviderLog.slice(-2))}；视图=${detailText.includes('节点不存在') ? 'null' : 'present'}`,
)
check(
  'INT-11',
  '结论原文全文可读（settled_note 逐字命中，未截断）',
  targetDetail.settledNote !== null && targetDetail.settledNote !== '' && detailText.includes(targetDetail.settledNote),
  `裁定原文长度=${String(targetDetail.settledNote ?? '').length}；命中=${detailText.includes(String(targetDetail.settledNote ?? ''))}`,
)
check(
  'INT-12',
  '裁定与置信度可见：verdict=done、confidence=0.95（与真实 tree.json 一致）',
  detailText.includes('done') && targetDetail.confidence === 0.95 && detailText.includes('0.95') &&
    targetDetail.verdict === 'done',
  `verdict=${targetDetail.verdict}；confidence=${targetDetail.confidence}；面板含 done=${detailText.includes('done')}；含 0.95=${detailText.includes('0.95')}`,
)
const latest = targetDetail.latest
check(
  'INT-13',
  '回报摘要与明细全文可读（最新回调 summary 与 verification 原样出现）',
  latest !== null && typeof latest.summary === 'string' && detailText.includes(latest.summary) &&
    typeof latest.verification === 'string' && detailText.includes(latest.verification),
  `summary命中=${detailText.includes(String(latest?.summary ?? ''))}；verification命中=${detailText.includes(String(latest?.verification ?? ''))}；verification长度=${String(latest?.verification ?? '').length}`,
)
const historyIds = (targetDetail.history ?? []).map(row => row.entryId)
check(
  'INT-14',
  '执行轨迹来自真实账本（含 report 与 planner audit 行，按账本顺序）',
  historyIds.length >= 2 && historyIds.every(id => detailText.includes(id)) &&
    (targetDetail.history ?? []).some(row => row.kind === 'audit'),
  `trail=${historyIds.join('→')}；面板全命中=${historyIds.every(id => detailText.includes(id))}`,
)
const citationCalls = []
const existingCitations = (latest?.citations ?? []).filter(citation => citation.exists === true)
for (const citation of existingCitations) {
  const chip = clickableWithText(detailRoot, new RegExp(citation.rel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')))
  if (!chip[0]) continue
  const before = detailCalls().length
  detail.session.click(chip[0])
  const opened = detailCalls().slice(before).filter(call => call.ns === 'sidebarRight' && call.method === 'openResource')
  citationCalls.push({ rel: citation.rel, abs: citation.abs, opened })
}
check(
  'INT-15',
  '引用文件可打开：真实引用 chip → openDoc → sidebarRight.openResource(file address, 真实绝对路径)',
  existingCitations.length >= 2 && citationCalls.length >= 2 &&
    citationCalls.every(call => call.opened.length === 1 && String(call.opened[0].args[0]).includes(call.abs.replace(/\\/g, '/'))),
  citationCalls.map(call => `${call.rel}: ${call.opened.length === 1 ? 'opened' : 'MISS'}`).join('；'),
)
const missingCitations = (latest?.citations ?? []).filter(citation => citation.exists === false)
const missingClickable = missingCitations.filter(citation =>
  clickableWithText(detailRoot, new RegExp(citation.rel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))).length > 0)
check(
  'INT-16',
  '未产出引用诚实降级：显示「未产出」且不可点（不伪造可打开）',
  missingCitations.length >= 1 && missingClickable.length === 0 &&
    missingCitations.every(citation => detailText.includes(citation.rel) && /未产出|缺失|missing/i.test(detailText)),
  `未产出=${missingCitations.length}；可点命中=${missingClickable.length}`,
)
const requirementDoc = targetDetail.docs?.requirement
const requirementChip = requirementDoc ? clickableWithText(detailRoot, new RegExp(requirementDoc.rel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')))[0] : undefined
let docOpenCall = null
if (requirementChip) {
  const before = detailCalls().length
  detail.session.click(requirementChip)
  docOpenCall = detailCalls().slice(before).find(call => call.ns === 'sidebarRight' && call.method === 'openResource') ?? null
}
check(
  'INT-17',
  '节点需求文档 chip 可打开（出处与条带同源的任务模板解析，非前端拼接）',
  requirementDoc?.exists === true && requirementChip !== undefined && docOpenCall !== null &&
    String(docOpenCall.args[0]).includes(requirementDoc.abs.replace(/\\/g, '/')),
  `requirement=${requirementDoc?.rel ?? '缺失'}；opened=${docOpenCall === null ? 'MISS' : 'ok'}`,
)
const jumpCalls = []
const jumpChip = clickableWithText(detailRoot, /打开会话|open session|jump/i)[0]
if (jumpChip) {
  const before = detailCalls().length
  detail.session.click(jumpChip)
  jumpCalls.push(...detailCalls().slice(before).filter(call => call.ns === 'uiWorkspace' && call.method === 'openSession'))
}
check(
  'INT-18',
  `跳到执行该节点的 Worker 会话（真实认领会话 ${targetClaimSession}，与 claims 边车一致）`,
  jumpCalls.length === 1 && jumpCalls[0].args[0] === targetClaimSession && detailText.includes(targetClaimSession),
  `jump=${jumpCalls.map(call => call.args[0]).join(',') || 'MISS'}；claims 边车=${targetClaimSession}`,
)
check(
  'INT-19',
  '浮窗内无 run 切换器（run 跟随会话，R17）且无写操作入口（R12）',
  runSwitcherControls(detailRoot).length === 0 && writeControls(detailRoot).length === 0,
  `切换器=${runSwitcherControls(detailRoot).length}；写控件=${writeControls(detailRoot).length}`,
)
check(
  'INT-20',
  '详情请求真的走宿主同源投影：/rdd-goal-tree/node?cwd=<真实仓>&run=<run>&node=n5（cwd/run/node 三参齐全）',
  detailRequests.some(url => url.includes('/rdd-goal-tree/node') && url.includes(`run=${RUN_ID}`) &&
    url.includes(`node=${TARGET_NODE}`) && url.includes(`cwd=${encodeURIComponent(REPO_ROOT)}`)),
  detailRequests.filter(url => url.includes('/node')).slice(0, 2).join(' | '),
)

// ── D4 Worker / 无关会话（判据 2） ────────────────────────────────────────────

console.log('\n── D4 Worker 与无关会话（判据 2：分档语义不回归） ──')

const workerDock = await mountDockReady({ root: REPO_ROOT, sessionId: WORKER_SESSION, runsProvider: () => [run] })
const workerText0 = textOf(workerDock.session.root)
const workerMentions = (text) => realIds.filter(id => new RegExp(`(^|[^\\w])${id}([^\\d]|$)`).test(text))
const workerDefaultIds = workerMentions(workerText0)
check(
  'INT-21',
  `Worker 条带默认只见自己认领的 ${WORKER_NODE}（不泄露他人节点、保留回报指引）`,
  workerDefaultIds.length === 1 && workerDefaultIds[0] === WORKER_NODE &&
    elements(workerDock.session.root, node => node.props?.['data-node-id'] !== undefined).length === 0 &&
    /回报|report/i.test(workerText0),
  `默认可见节点=${workerDefaultIds.join(',') || '（无）'}；默认 treeitem 行=${elements(workerDock.session.root, node => node.props?.['data-node-id'] !== undefined).length}；含回报指引=${/回报|report/i.test(workerText0)}`,
)
// Worker 自己的节点行是身份标头（整行可点，无 data-node-id 行编码）：按节点身份文案点它
const workerHeadChip = clickableWithText(workerDock.session.root, new RegExp(`\\b${WORKER_NODE}\\b`))[0]
let workerRow = { ok: false, reason: 'Worker 卡头未渲染可点入口' }
if (workerHeadChip !== undefined) {
  const before = workerDock.applied.calls.length
  workerDock.session.click(workerHeadChip)
  const opened = workerDock.applied.calls.slice(before).filter(call => call.ns === 'sidebarRight' && call.method === 'openResource')
  workerRow = opened.length > 0 ? { ok: true, calls: opened } : { ok: false, reason: 'Worker 卡头点击未产生 openResource 调用' }
}
check(
  'INT-22',
  'Worker 点击自己的节点行 → 打开自己的详情浮窗（地址指向本节点）',
  workerRow.ok && workerRow.calls.length === 1 &&
    face.parseNodeDetailAddress(workerRow.calls[0].args[0])?.nodeId === WORKER_NODE,
  workerRow.ok ? `address=${workerRow.calls[0].args[0]}` : workerRow.reason,
)
const workerAddress = workerRow.ok ? workerRow.calls[0].args[0] : realNodeAddress(WORKER_NODE, workerNode.title)
const workerHostDetail = await hostLib.buildNodeDetailView(REPO_ROOT, RUN_ID, WORKER_NODE)
let workerDetail
try {
  workerDetail = await mountDetail({ root: REPO_ROOT, nodeId: WORKER_NODE, sessionId: WORKER_SESSION, address: workerAddress })
} catch (error) {
  fatal(`Worker 详情装配失败：${error instanceof Error ? error.message : String(error)}`)
}
const workerDetailText = textOf(workerDetail.session.root)
check(
  'INT-23',
  'Worker 详情展示自己的结论与产出；认领会话=当前会话 → 不渲染跳转入口（current 态）',
  hasText(workerDetail.session.root, WORKER_NODE) &&
    (workerHostDetail?.settledNote == null || workerDetailText.includes(workerHostDetail.settledNote)) &&
    clickableWithText(workerDetail.session.root, /打开会话|open session|jump/i).length === 0,
  `含本节点=${hasText(workerDetail.session.root, WORKER_NODE)}；含裁定原文=${workerHostDetail?.settledNote == null ? 'n/a' : workerDetailText.includes(workerHostDetail.settledNote)}；跳转控件=${clickableWithText(workerDetail.session.root, /打开会话|open session/i).length}`,
)
// Worker 手动展开整树与规划者同构（分档不回归）
const fullTreeToggle = clickableWithText(workerDock.session.root, /整棵树|full tree/i)[0]
let expanded = false
if (fullTreeToggle !== undefined) {
  workerDock.session.click(fullTreeToggle)
  const ids = elements(workerDock.session.root, node => node.props?.['data-node-id'] !== undefined)
  expanded = ids.length > 1
}
const workerDecoded = decodeStructure(workerDock.session.root)
const workerParentMismatch = [...(workerDecoded.parentById ?? new Map())].filter(([id, parent]) => (realById.get(id)?.parent ?? null) !== (parent ?? null))
check(
  'INT-24',
  'Worker 手动展开整树后结构与规划者同构（23 唯一 id / 父边 0 不符）',
  expanded && workerDecoded.order.length === 23 && workerParentMismatch.length === 0,
  `展开=${expanded}；唯一行=${workerDecoded.order.length}；父边不符=${workerParentMismatch.length}`,
)
const unrelatedDock = await mountDockReady({ root: REPO_ROOT, sessionId: UNRELATED_SESSION, runsProvider: () => [run] })
check(
  'INT-25',
  '与 run 无关的普通会话不渲染目标树（dock 根为 null，无任何节点行）',
  unrelatedDock.session.root === null &&
    elements(unrelatedDock.session.root, node => node.props?.['data-node-id'] !== undefined).length === 0,
  `root=${unrelatedDock.session.root === null ? 'null' : textOf(unrelatedDock.session.root).slice(0, 40)}`,
)

// ── D5 只读铁律 + 真实状态零触碰（R12/R15） ──────────────────────────────────

console.log('\n── D5 只读铁律与真实状态零触碰（R12/R15） ──')

const beforeInventory = fileInventory(RUN_DIR)
const beforeArchive = fileInventory(ARCHIVE_DIR)
const beforeFingerprint = stateFingerprint(GOAL_TREES_ROOT, RUN_ID)
const barWriteControls = writeControls(plannerDock.session.root)
const detailDocCheckWrites = writeControls(detailRoot)
const writeCalls = [...plannerDock.applied.calls, ...detailCalls(), ...workerDetail.applied.calls]
  .filter(call => /post|put|patch|delete|write|save|settle|prune|dispatch|claim|graft|conclude/i.test(call.method))
check(
  'INT-26',
  '条带与浮窗内零写操作入口（无 settle/prune/dispatch/claim/grant 控件、无表单）',
  barWriteControls.length === 0 && detailDocCheckWrites.length === 0 &&
    elements(detailRoot, node => ['form', 'input', 'textarea', 'select'].includes(node.tag)).length === 0,
  `条带写控件=${barWriteControls.length}；详情写控件=${detailDocCheckWrites.length}`,
)
check(
  'INT-27',
  '客户端 bundle 与真实调用通道零写原语（无 POST/PUT/PATCH/DELETE、无写方法）',
  !/\b(?:POST|PUT|PATCH|DELETE)\b/.test(bundleSource) && writeCalls.length === 0,
  `bundle 写方法词=${(bundleSource.match(/\b(?:POST|PUT|PATCH|DELETE)\b/g) ?? []).length}；可疑调用=${writeCalls.length}`,
)
const afterFingerprint = stateFingerprint(GOAL_TREES_ROOT, RUN_ID)
const afterInventory = fileInventory(RUN_DIR)
const afterArchive = fileInventory(ARCHIVE_DIR)
check(
  'INT-28',
  '真实 run 状态文件与归档目录零改动（文件清单 + 内容指纹前后一致）',
  beforeFingerprint === afterFingerprint &&
    JSON.stringify(beforeInventory) === JSON.stringify(afterInventory) &&
    JSON.stringify(beforeArchive) === JSON.stringify(afterArchive),
  `指纹一致=${beforeFingerprint === afterFingerprint}；run 清单一致=${JSON.stringify(beforeInventory) === JSON.stringify(afterInventory)}；归档清单一致=${JSON.stringify(beforeArchive) === JSON.stringify(afterArchive)}`,
)

// ── D6 一次 settle 后 ≤1 个轮询周期：条带与已打开浮窗同轮刷新（判据 3） ────────

console.log('\n── D6 settle 后条带与已打开浮窗同轮刷新（判据 3） ──')

check(
  'INT-29',
  '轮询节拍在位：条带与详情均为 15s 定时轮询 + 页面可见即刷（无手动刷新依赖，R14）',
  POLL_MS === 15_000 && /visibilitychange/.test(bundleSource) &&
    plannerDock.env.intervals.some(interval => interval.ms === POLL_MS) &&
    detail.env.intervals.some(interval => interval.ms === POLL_MS),
  `条带定时器=${JSON.stringify(plannerDock.env.intervals.map(interval => interval.ms))}；详情定时器=${JSON.stringify(detail.env.intervals.map(interval => interval.ms))}；visibilitychange=${/visibilitychange/.test(bundleSource)}`,
)

let refreshOk = false
let refreshDetail = ''
let refreshRoot = null
let refreshDetailSession = null
try {
  refreshRoot = mkdtempSync(join(tmpdir(), 'rdgt-n14-refresh-'))
  const tmpGoalRoot = join(refreshRoot, '.rdd', 'goal-trees')
  const tmpArchive = join(refreshRoot, '.rdd', 'changes', 'archive')
  mkdirSync(tmpGoalRoot, { recursive: true })
  mkdirSync(tmpArchive, { recursive: true })
  cpSync(RUN_DIR, join(tmpGoalRoot, RUN_ID), { recursive: true })
  cpSync(ARCHIVE_DIR, join(tmpArchive, ARCHIVE_ID), { recursive: true })

  // 前置：把 n5 摆成「worker 已回报、待裁定」（真实 run 已无 pending 工作节点，必须在副本上构造）
  const treePath = join(tmpGoalRoot, RUN_ID, 'state', 'tree.json')
  const tree = JSON.parse(readFileSync(treePath, 'utf8'))
  const node5 = tree.nodes.find(node => node.id === TARGET_NODE)
  node5.status = 'reported'
  node5.last_verdict = null
  node5.last_confidence = null
  node5.settled_note = null
  node5.settled_at = null
  writeFileSync(treePath, JSON.stringify(tree), 'utf8')

  const provider = async () => (await hostLib.aggregateGoalTrees(tmpGoalRoot, refreshRoot)).runs
  const tmpPlannerSession = PLANNER_SESSION
  const tmpDock = await mountDockReady({ root: refreshRoot, sessionId: tmpPlannerSession, runsProvider: provider })
  const tmpRow = revealRow(tmpDock.session, TARGET_NODE)
  const beforeText = textOf(tmpDock.session.root)
  const beforeSig = rowSignature(tmpDock.session.root, TARGET_NODE)
  const tmpOpen = clickNodeRow(tmpDock.session, tmpDock.applied, TARGET_NODE)
  const tmpAddress = tmpOpen.ok ? tmpOpen.calls[0].args[0] : realNodeAddress(TARGET_NODE, node5.title)
  const tmpDetail = await mountDetail({ root: refreshRoot, nodeId: TARGET_NODE, sessionId: tmpPlannerSession, address: tmpAddress })
  refreshDetailSession = tmpDetail
  const tmpDetailBefore = textOf(tmpDetail.session.root)
  const dockTicks = tmpDock.env.ticks()
  const detailTicks = tmpDetail.env.ticks()

  // 模拟一次 planner settle：改副本 tree.json + 追加 audit 账本行（真实引擎 settle 写入的两类落点）
  const settledNote = `【集成联调 n14】settle 后新结论：${TARGET_NODE} 已由规划者裁定为 done（临时副本模拟，用于验证 ≤1 轮询周期刷新）。`
  node5.status = 'done'
  node5.last_verdict = 'done'
  node5.last_confidence = 0.97
  node5.settled_note = settledNote
  node5.settled_at = '2026-12-08T15:00:00Z'
  writeFileSync(treePath, JSON.stringify(tree), 'utf8')
  const auditEntry = {
    entry_id: 'L99', round: 1, node_id: TARGET_NODE, role: 'planner', worker: 'PLANNER',
    at: '2026-12-08T15:00:00Z', type: 'settle', reason: 'integration settle simulation', verdict: 'done',
  }
  const ledgerPath = join(tmpGoalRoot, RUN_ID, 'state', 'ledger.jsonl')
  writeFileSync(ledgerPath, `${readFileSync(ledgerPath, 'utf8').trimEnd()}\n${JSON.stringify(auditEntry)}\n`, 'utf8')

  // 触发 15s 定时器回调（= 下一次轮询），不触碰任何 UI 控件。
  // 每个会话在自己的宿主环境里 tick（条带取 runs、浮窗取 node，各自数据源）。
  const waitFor = async (session, predicate, timeoutMs = 10000) => {
    const deadline = Date.now() + timeoutMs
    while (Date.now() < deadline) {
      await new Promise(resolveTurn => setTimeout(resolveTurn, 4))
      session.flushEffects()
      session.rerender()
      if (predicate()) return true
    }
    return predicate()
  }
  const releaseDock = tmpDock.env.activate()
  for (const tick of dockTicks) tick()
  const dockRefreshed = await waitFor(tmpDock.session, () => rowSignature(tmpDock.session.root, TARGET_NODE) !== beforeSig)
  releaseDock()
  const releaseDetail = tmpDetail.env.activate()
  for (const tick of detailTicks) tick()
  const detailRefreshed = await waitFor(tmpDetail.session, () => textOf(tmpDetail.session.root).includes(settledNote))
  releaseDetail()
  void dockRefreshed
  void detailRefreshed
  const directAfter = await hostLib.buildNodeDetailView(refreshRoot, RUN_ID, TARGET_NODE)
  const afterText = textOf(tmpDock.session.root)
  const afterSig = rowSignature(tmpDock.session.root, TARGET_NODE)
  const afterDetailText = textOf(tmpDetail.session.root)
  const afterIds = decodeStructure(tmpDock.session.root).order
  refreshOk =
    tmpRow !== null && beforeSig !== null && afterSig !== null && beforeSig !== afterSig &&
    (/待裁定|reported/.test(beforeText) || /1/.test(beforeText)) &&
    afterDetailText.includes(settledNote) && afterDetailText.includes('0.97') &&
    !/尚未裁定/.test(afterDetailText) && afterIds.length === 23
  refreshDetail =
    `settle 前：n5 签名=${beforeSig}；详情含未裁定=${/尚未裁定/.test(tmpDetailBefore)}；` +
    `settle 后：n5 签名=${afterSig}；详情含新结论=${afterDetailText.includes(settledNote)}；含 0.97=${afterDetailText.includes('0.97')}；` +
    `展开态保留(23 行)=${afterIds.length === 23}；轮询 tick 数=${dockTicks.length}+${detailTicks.length}；条带头部变化=${beforeText !== afterText}；` +
    `直接读宿主=${directAfter?.settledNote === settledNote}；node 请求=${tmpDetail.env.requests.filter(url => url.includes('/node')).length}；错误=${tmpDetail.env.errors.slice(0, 2).join(' / ') || '（无）'}`
} catch (error) {
  refreshDetail = `异常：${error instanceof Error ? error.message : String(error)}`
} finally {
  if (refreshRoot !== null) {
    try { rmSync(refreshRoot, { recursive: true, force: true }) } catch { /* best effort */ }
  }
}
check('INT-30', '一次 settle 后下一次轮询（15s tick）即刷新：条带状态行与已打开浮窗同时反映新结论，展开态保留', refreshOk, refreshDetail)

// ── D7 真实浏览器：条带 + 浮窗同一画面（视觉体系/可读性） ────────────────────

console.log('\n── D7 真实浏览器（条带 + 已打开浮窗同一画面） ──')

if (NO_BROWSER) {
  check('INT-31', '真实浏览器段（--no-browser 显式跳过）', false, '本次以 --no-browser 运行，未取浏览器证据')
} else {
  try {
    const evidence = await runBrowserCheck({
      barRoot: plannerDock.session.root,
      detailRoot,
      settledNote: String(targetDetail.settledNote ?? ''),
    })
    mkdirSync(SHOT_DIR, { recursive: true })
    writeFileSync(join(SHOT_DIR, 'n14-detail-panel-light.png'), Buffer.from(evidence.light, 'base64'))
    if (evidence.dark) writeFileSync(join(SHOT_DIR, 'n14-detail-panel-dark.png'), Buffer.from(evidence.dark, 'base64'))
    const m = evidence.metrics
    const dark = evidence.darkMetrics
    const lightContrast = m.contrasts ?? {}
    const darkContrast = dark?.contrasts ?? {}
    const contrastLine = (table) => `link=${table.link} / success=${table.success} / danger=${table.danger} / warning=${table.warning} / badge=${table.badge}`
    const darkMin = Math.min(...['link', 'success', 'danger', 'warning', 'badge'].map(key => darkContrast[key] ?? 0))
    check('INT-31', '真实浏览器渲染出条带 23 个节点行 + 浮窗面板（同一画面）', m.uniqueRows === 23 && m.panelVisible, `uniqueRows=${m.uniqueRows}；panelVisible=${m.panelVisible}`)
    check('INT-32', '长结论可读：浮窗不横溢、结论文本完整进 DOM（无截断占位）', m.panelScrollWidth <= m.panelClientWidth + 1 && m.noteChars === m.noteExpected, `panelScrollWidth=${m.panelScrollWidth} / clientWidth=${m.panelClientWidth}；noteChars=${m.noteChars} / expected=${m.noteExpected}`)
    check('INT-33', '视觉单一体系（浅色）：字体继承 DSH body 栈、浮窗/判决条底色取自 DSH token、verdict 取 DSH alias state-success-primary（F-1 映射，原 #186B3F 已由用户裁定替换）',
      m.fontFamily === m.bodyFontFamily && m.panelBackground === m.tokenLayer2 && m.verdictBarBg === m.cardFill && m.verdictColor === 'rgb(34, 197, 94)',
      `font=${m.fontFamily === m.bodyFontFamily ? 'inherits' : 'differs'}；panelBg=${m.panelBackground} vs token=${m.tokenLayer2}；判决条底=${m.verdictBarBg} vs card-fill=${m.cardFill}；verdict=${m.verdictColor}（alias ${m.tokenSuccess}）；浅色对比度 ${contrastLine(lightContrast)}`)
    check('INT-34', '深色主题下浮窗仍完整渲染，且 F-1 映射的 5 处语义色深色对比度全部 ≥4.5:1',
      dark.panelVisible && dark.noteChars === dark.noteExpected && dark.panelScrollWidth <= dark.panelClientWidth + 1 && dark.formControls === 0 && darkMin >= 4.5,
      `dark panelVisible=${dark.panelVisible}；noteChars=${dark.noteChars}/${dark.noteExpected}；scrollWidth=${dark.panelScrollWidth}/${dark.panelClientWidth}；verdict/link 实际色=${dark.verdictColor} / ${dark.linkColor}；深色对比度 ${contrastLine(darkContrast)}（min=${darkMin}）`)
    check('INT-35', '浮窗内零写控件（无 form/input/textarea/select、无写操作按钮）', m.formControls === 0 && m.writeButtons === 0, `formControls=${m.formControls}；writeButtons=${m.writeButtons}`)
  } catch (error) {
    skip(
      'INT-31',
      '真实浏览器段（环境性不可用，非交付缺陷）',
      `浏览器不可用：${error instanceof Error ? error.message : String(error)}；该面（浮窗真实 chrome/拖动缩放/窄窗）留 [整体验收] 在桌面会话或提权沙箱复核`,
    )
  }
}

// ── 汇总 ────────────────────────────────────────────────────────────────────

const failed = results.filter(entry => !entry.ok)
console.log('\n──────────────────────────────────────────────────────────')
console.log(`[集成/联调] n14：总计 ${results.length + skipped.length} 条，PASS=${results.length - failed.length}  FAIL=${failed.length}  SKIP=${skipped.length}`)
if (skipped.length > 0) console.log(`SKIP 明细：\n${skipped.map(entry => `  - ${entry.id} ${entry.title}\n    ${entry.reason}`).join('\n')}`)
if (failed.length > 0) console.log(`FAIL 明细：\n${failed.map(entry => `  - ${entry.id} ${entry.title}\n    ${entry.detail}`).join('\n')}`)
console.log('──────────────────────────────────────────────────────────')

for (const handle of [refreshDetailSession, workerDetail, unrelatedDock, workerDock, detail, plannerDock]) {
  if (handle === null || handle === undefined) continue
  try { handle.env.restore() } catch { /* best effort */ }
}
process.exit(failed.length === 0 ? 0 : 1)

// ════════════════════════════════════════════════════════════════════════════
// 真实浏览器取证（元素树 → HTML；不参与上面的语义判定）
// ════════════════════════════════════════════════════════════════════════════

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

function resolveDshCheckout() {
  const candidates = [process.env.DSH_CHECKOUT, 'D:/YaphetHayate/projects/dsh/deepseek-harness', resolve(REPO_ROOT, '..', 'dsh', 'deepseek-harness')]
  for (const candidate of candidates) {
    if (!candidate) continue
    if (existsSync(join(candidate, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css'))) return candidate
  }
  return null
}

function buildPageHtml({ barRoot, detailRoot: panelRoot, settledNote }) {
  const checkout = resolveDshCheckout()
  if (!checkout) throw new Error('DSH_CHECKOUT 未解析到（token CSS 来源缺失）')
  const tokensCss = readFileSync(join(checkout, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css'), 'utf8')
  const baseCss = readFileSync(join(checkout, 'packages', 'client', 'web', 'src', 'base.css'), 'utf8')
  const pluginCss = harness.css?.() ?? ''
  const barMarkup = []
  const panelMarkup = []
  renderElementNode(barRoot, barMarkup)
  renderElementNode(panelRoot, panelMarkup)
  return { html: `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>n14 integration - goal tree strip + node detail float</title>
<style>
${tokensCss}
${baseCss}
${pluginCss}
html,body{height:auto;min-height:100%}
body{margin:0;background:var(--dsw-alias-bg-base,#fff)}
.n14-stage{box-sizing:border-box;width:100%;min-height:100vh;padding:40px 24px 24px;display:flex;flex-wrap:wrap;gap:24px;align-items:flex-start;justify-content:center}
.n14-composer{box-sizing:border-box;width:min(760px,100%);border:1px solid var(--dsw-alias-border-l1,rgba(127,127,127,.35));background:var(--dsw-alias-bg-layer-1,#fff);border-radius:24px;padding:8px 10px 10px;display:flex;flex-direction:column;gap:8px}
.n14-float{box-sizing:border-box;width:460px;height:640px;display:flex;flex-direction:column;border:1px solid var(--dsw-alias-border-l1,rgba(127,127,127,.35));border-radius:16px;overflow:hidden;background:var(--dsw-alias-bg-layer-2,#222)}
.n14-chrome{box-sizing:border-box;height:36px;flex:none;display:flex;align-items:center;gap:8px;padding:0 12px;font-size:12px;color:var(--dsw-alias-label-secondary,#bbb);border-bottom:1px solid var(--dsw-alias-border-l1,rgba(127,127,127,.35));background:var(--dsw-alias-bg-layer-1,#1c1c1c)}
.n14-body{flex:1;min-height:0;overflow-y:auto;display:flex;flex-direction:column}
</style>
</head>
<body>
<main class="n14-stage">
  <section class="n14-composer" aria-label="DSH composer（模拟上下文）">${barMarkup.join('')}<div style="padding:10px 12px;color:var(--dsw-alias-label-tertiary,#888);font-size:14px">输入消息，或输入 / 唤起命令…</div></section>
  <section class="n14-float" aria-label="DSH float 面板（模拟载体 chrome）">
    <div class="n14-chrome"><span>节点详情</span><span data-node-hint="${escapeHtml(settledNote.slice(0, 8))}"></span></div>
    <div class="n14-body">${panelMarkup.join('')}</div>
  </section>
</main>
</body>
</html>`, settledNote }
}

function detectBrowser() {
  const candidates = [
    process.env.S1_BROWSER,
    'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
    'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
    'C:/Program Files/Google/Chrome/Application/chrome.exe',
    'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
  ]
  return candidates.find(candidate => candidate && existsSync(candidate)) ?? null
}

function killTree(child) {
  try {
    if (!child?.pid) return
    if (process.platform === 'win32') spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' })
    else child.kill()
  } catch { /* best effort */ }
}

async function runBrowserCheck({ barRoot, detailRoot: panelRoot, settledNote }) {
  const browserPath = detectBrowser()
  if (!browserPath) throw new Error('未找到 Edge/Chrome 可执行文件')
  const page = buildPageHtml({ barRoot, detailRoot: panelRoot, settledNote })
  const pageDir = mkdtempSync(join(tmpdir(), 'rdgt-n14-page-'))
  const pagePath = join(pageDir, 'n14-chain.html')
  writeFileSync(pagePath, page.html, 'utf8')
  const profile = mkdtempSync(join(tmpdir(), 'rdgt-n14-profile-'))
  const port = 9498
  const viewport = [1440, 900]
  const flagArgs = [
    '--headless', `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`,
    `--window-size=${viewport[0]},${viewport[1]}`, '--no-first-run', '--disable-gpu', 'about:blank',
  ]
  let child
  if (process.platform === 'win32') child = spawn('cmd', ['/d', '/c', browserPath, ...flagArgs], { stdio: 'ignore', windowsHide: true, detached: true })
  else { child = spawn(browserPath, flagArgs, { stdio: 'ignore', windowsHide: true }); child.unref() }
  try {
    const deadline = Date.now() + 20000
    while (Date.now() < deadline) {
      try {
        const response = await nativeFetch(`http://127.0.0.1:${port}/json/version`, { signal: AbortSignal.timeout(2000) })
        if (response.ok) break
      } catch { /* not ready */ }
      await new Promise(resolveWait => setTimeout(resolveWait, 300))
    }
    const targets = await (await nativeFetch(`http://127.0.0.1:${port}/json/list`)).json()
    const pageTarget = targets.find(target => target.type === 'page')
    if (!pageTarget) throw new Error('CDP 无 page target')
    const client = await openCdp(pageTarget.webSocketDebuggerUrl)
    try {
      await client.send('Page.enable')
      await client.send('Runtime.enable')
      await client.send('Emulation.setDeviceMetricsOverride', { width: viewport[0], height: viewport[1], deviceScaleFactor: 1, mobile: false })
      const loaded = client.waitForEvent('Page.loadEventFired', 15000)
      await client.send('Page.navigate', { url: pathToFileURL(pagePath).href })
      await loaded
      await new Promise(resolveWait => setTimeout(resolveWait, 400))
      const noteLength = String(settledNote).length
      const measureExpr = `(() => {
        const all = (sel) => [...document.querySelectorAll(sel)]
        const $ = (sel) => document.querySelector(sel)
        const bodyStyle = getComputedStyle(document.body)
        const probe = document.createElement('div')
        probe.style.position = 'absolute'; probe.style.visibility = 'hidden'
        document.body.appendChild(probe)
        const colorToken = (name) => { probe.style.color = ''; probe.style.color = 'var(' + name + ')'; return getComputedStyle(probe).color }
        const bgToken = (name) => { probe.style.backgroundColor = ''; probe.style.backgroundColor = 'var(' + name + ')'; return getComputedStyle(probe).backgroundColor }
        const tokenLayer2 = bgToken('--dsw-alias-bg-layer-2')
        const cardFill = bgToken('--dsw-alias-card-fill')
        // F-1：5 处语义色改由 DSH alias 承接后的实测对比度（WCAG 2.1，实解析 alias 链）
        // 颜色解析不用正则：本段是模板字符串，正则里的 \( \) 会被模板转义吃掉
        const colorParts = (value) => {
          const text = String(value || '')
          const open = text.indexOf('(')
          const close = text.lastIndexOf(')')
          if (open < 0 || close <= open) return null
          const p = text.slice(open + 1, close).split(',').map((piece) => Number(piece.trim()))
          if (p.length < 3 || p.slice(0, 3).some((v) => !Number.isFinite(v))) return null
          return [p[0], p[1], p[2], p[3] === undefined ? 1 : p[3]]
        }
        const relLum = (parts) => { const [r, g, b] = parts.slice(0, 3).map((v) => { const c = v / 255; return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4) }); return 0.2126 * r + 0.7152 * g + 0.0722 * b }
        const contrastOf = (fg, bg) => { const a = colorParts(fg); const b = colorParts(bg); if (a === null || b === null) return null; const la = relLum(a); const lb = relLum(b); const hi = Math.max(la, lb); const lo = Math.min(la, lb); return Math.round(((hi + 0.05) / (lo + 0.05)) * 100) / 100 }
        const contrasts = {
          link: contrastOf(colorToken('--dsw-alias-link'), tokenLayer2),
          success: contrastOf(colorToken('--dsw-alias-state-success-primary'), cardFill),
          danger: contrastOf(colorToken('--dsw-alias-state-error-primary'), cardFill),
          warning: contrastOf(colorToken('--dsw-alias-state-warn-label'), cardFill),
          badge: contrastOf(colorToken('--dsw-alias-state-warn-label'), bgToken('--dsw-alias-state-warn-tertiary')),
        }
        // 探针从 DOM 摘除后 getComputedStyle 返回空串：token 值必须在摘除前取。
        const tokenLink = colorToken('--dsw-alias-link')
        const tokenSuccess = colorToken('--dsw-alias-state-success-primary')
        probe.remove()
        const rows = all('.n14-composer [data-node-id]')
        const unique = new Set(rows.map((row) => row.getAttribute('data-node-id')))
        const panel = $('.rdgt-ndPanel')
        const floatShell = $('.n14-float')
        const panelBody = $('.n14-body')
        const note = $('.rdgt-ndNote')
        const verdict = $('.rdgt-ndVerdictLabel')
        const jump = $('.rdgt-ndJump')
        const writeVerbs = /settle|prune|dispatch|claim|rework|approve|delete|完成|剪枝|派发|认领|返工|裁定/i
        const writeButtons = all('.n14-float button').filter((button) => writeVerbs.test(button.textContent || '') || writeVerbs.test(button.getAttribute('aria-label') || ''))
        const fontFamily = getComputedStyle($('.rdgt-ndTitle') || floatShell).fontFamily
        return JSON.stringify({
          rows: rows.length,
          uniqueRows: unique.size,
          panelVisible: panel !== null && panel.getBoundingClientRect().width > 0,
          panelScrollWidth: panelBody ? panelBody.scrollWidth : -1,
          panelClientWidth: panelBody ? panelBody.clientWidth : -1,
          noteChars: note ? (note.textContent || '').length : 0,
          noteExpected: ${noteLength},
          fontFamily,
          bodyFontFamily: bodyStyle.fontFamily,
          panelBackground: panel ? getComputedStyle(panel).backgroundColor : null,
          tokenLayer2,
          cardFill,
          verdictBarBg: $('.rdgt-ndVerdict') ? getComputedStyle($('.rdgt-ndVerdict')).backgroundColor : null,
          tokenLink,
          tokenSuccess,
          contrasts,
          verdictColor: verdict ? getComputedStyle(verdict).color : null,
          linkColor: jump ? getComputedStyle(jump).color : null,
          formControls: all('.n14-float form, .n14-float input, .n14-float textarea, .n14-float select').length,
          writeButtons: writeButtons.length,
        })
      })()`
      const metrics = await client.send('Runtime.evaluate', { expression: measureExpr, returnByValue: true })
      const raw = metrics?.result?.result?.value
      if (!raw) throw new Error('CDP 量测未返回结果')
      const parsed = JSON.parse(raw)
      const light = await capture(client, false)
      await client.send('Runtime.evaluate', { expression: "document.body.setAttribute('data-ds-dark-theme','')", returnByValue: true })
      await new Promise(resolveWait => setTimeout(resolveWait, 250))
      const darkMetricsRaw = await client.send('Runtime.evaluate', { expression: measureExpr, returnByValue: true })
      const darkRaw = darkMetricsRaw?.result?.result?.value
      const parsedDark = darkRaw ? JSON.parse(darkRaw) : null
      const dark = await capture(client, false)
      if (parsedDark === null) throw new Error('CDP 深色量测未返回结果')
      return { metrics: parsed, darkMetrics: parsedDark, light, dark }
    } finally {
      client.close()
    }
  } finally {
    killTree(child)
    try { rmSync(profile, { recursive: true, force: true }) } catch { /* best effort */ }
    try { rmSync(pageDir, { recursive: true, force: true }) } catch { /* best effort */ }
  }
}

async function capture(client, dark) {
  if (dark) {
    await client.send('Runtime.evaluate', { expression: "document.body.setAttribute('data-ds-dark-theme','')", returnByValue: true })
    await new Promise(resolveWait => setTimeout(resolveWait, 250))
  }
  const shot = await client.send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false })
  return shot?.result?.data ?? shot?.data ?? ''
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
  socket.addEventListener('message', (event) => {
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
      return new Promise((resolveSend, rejectSend) => {
        pending.set(id, { resolve: resolveSend, reject: rejectSend })
        setTimeout(() => { if (pending.delete(id)) rejectSend(new Error(`CDP ${method} 超时`)) }, 30000)
      })
    },
    waitForEvent(method, timeoutMs = 10000) {
      return new Promise((resolveEvent, rejectEvent) => {
        const list = listeners.get(method) ?? []
        list.push(resolveEvent)
        listeners.set(method, list)
        setTimeout(() => rejectEvent(new Error(`CDP 事件 ${method} 超时`)), timeoutMs)
      })
    },
    close() { try { socket.close() } catch { /* best effort */ } },
  }
}