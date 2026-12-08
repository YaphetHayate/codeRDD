#!/usr/bin/env node
/**
 * QA 测试先行套件 — 目标树树形可视化改造（条带内联树）
 * 归档 2026-12-07-goal-tree-display-ux · 任务 #1 · 节点 n4（DESIGN 阶段 QA·时机一）
 *
 * 需求依据：requirements/tree-visual-rework.md 验收标准 1–9 +「影响范围」「边界与异常」；
 * 整体判据：requirements/overview.md#整体验收判据 第 1/2/3 条（本套件只覆盖 #1 的子面，
 * 三判据的整体串联在 [集成/联调] 与 [整体验收] 节点执行）。
 * 功能归属：`goal-tree`（复用；本需求的「DSH 条带树形渲染」是它的一代演进，不新建功能）。
 *
 * 套件分组（TC 编号与 .rdd/tests/goal-tree/cases.json 一一对应）：
 *   regression  TC-091..TC-097 —— 今天应为绿：分档判定（Worker/规划者/无关/退化）、
 *               只读铁律、刷新周期、DFS 渲染顺序。改造必须零回归。
 *   structure   TC-101..TC-105 —— 结构面（AC-1）：渲染标记可无损还原父子拓扑、
 *               深层节点归属、根到叶可达、极深极宽同样成立。**交付前整组待交付（SKIP）**。
 *   overview    TC-111..TC-114 —— 整体可览与收敛（AC-2）：23 节点骨架一次可览、
 *               收敛控件可观测、非仅靠滚动、极深极宽可收敛。同属交付后激活面。
 *   status      TC-121..TC-123 —— 状态可读（AC-3）：五状态可区分、类型四分、
 *               进度分布与树内状态一致。今天为绿，改造后必须仍为绿。
 *   visual      TC-131..TC-132 —— 视觉一致（AC-4）：全部颜色取 DSH token、
 *               单一视觉体系（单一注入表 + 单一命名空间）。
 *   gate        TC-141 —— 视觉稿确认门（AC-5）：归档 decisions 里须有用户对
 *               mockup 的确认留痕（R13）。未留痕则 SKIP「待用户确认」。
 *   robustness  TC-151..TC-157 —— 稳健（AC-9）：缺字段降级、空树/单节点不畸形、
 *               tree.json 半写不崩、pruned/枯萎诚实呈现、长标题可读；
 *               TC-156 是改造前已复现的既有缺陷（更旧载荷缺 blockedBy 会抛异常），
 *               按「交付后必须硬化」登记，交付前 SKIP、VERIFY 期 --strict 必为 PASS。
 *
 * 测试先行形态（rdd-qa/references/qa-workflow.md「测试先行形态」）：
 *   - **绑行为不绑实现**：所有「渲染长什么样」的判定走 tree-visual-harness.mjs 的
 *     元素树 + 结构识别器；套件主体只说需求语义（谁挂在谁下面、点一下会怎样、
 *     颜色是不是 token），不假设组件名、class 名或 DOM 层级。改实现形态只动适配层。
 *   - **实现缺席可跑**：结构面未交付时整组 SKIP 且退出码 0（failed 恒为 0），
 *     同一命令在 DEV 交付后复跑自动激活。
 *   - **不得把 SKIP 当通过**：VERIFY 期必须带 `--strict`，交付面 SKIP 升为 FAIL。
 *
 * 运行：node .rdd/tests/goal-tree/tree-visual-qa-verify.mjs [--strict]
 *       先构建产物：node scripts/build-dsh-goal-tree.mjs（套件读的是 lib/ 里已构建的 bundle）
 * 退出码：0 = 无 FAIL（SKIP 属待交付/待确认面）；1 = 存在 FAIL；2 = 装配不可用（缺构建产物等）
 */

import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

// 分档判定表是纯函数，宿主/客户端半边共用同一份构建产物（dependency-free）
import { pickGoalTreeView } from '../../../dsh/rdd-goal-tree/lib/client/view-picker.js'

import {
  REPO_ROOT,
  CHAIN,
  HarnessUnsupported,
  aggregateCorruptFixture,
  aggregateFixture,
  buildBridgeSpec,
  buildLegacyView,
  buildRun23,
  buildRunEmpty,
  buildRunExtreme,
  buildRunSingle,
  buildVeryOldView,
  createSession,
  decodeStructure,
  elements,
  hasText,
  loadClientFace,
  localeOf,
  renderedNodeIds,
  rowSignature,
  textOf,
  truthDfsOrder,
  truthEdges,
  uniqueIds,
} from './tree-visual-harness.mjs'

const STRICT = process.argv.includes('--strict')
const ARCHIVE_DIR = join(REPO_ROOT, '.rdd', 'changes', 'archive', '2026-12-07-goal-tree-display-ux')

// ── 结果账本 ─────────────────────────────────────────────────────────────────

const results = []
function record(id, acceptance, kind, title, detail = '') {
  results.push({ id, acceptance, kind, title, detail })
  const label = { pass: 'PASS', fail: 'FAIL', skip: 'SKIP', pending: '待交付' }[kind] ?? kind.toUpperCase()
  console.log(`${label}\t${id}\t[${acceptance}] ${title}${detail === '' ? '' : `\n\t\t${detail}`}`)
}
function pass(id, acceptance, title, detail = '') { record(id, acceptance, 'pass', title, detail) }
function fail(id, acceptance, title, detail = '') { record(id, acceptance, 'fail', title, detail) }

/** 交付面（实现尚未落地/尚未满足前置门）：普通运行记「待交付」，--strict 记 FAIL。 */
function deliveryPending(id, acceptance, title, detail) {
  if (STRICT) fail(id, acceptance, title, `${detail}（--strict：交付面不可 SKIP）`)
  else record(id, acceptance, 'pending', title, detail)
}

function check(id, acceptance, title, condition, detail = '') {
  if (condition) pass(id, acceptance, title, detail)
  else fail(id, acceptance, title, detail)
}

// ── 装配 ─────────────────────────────────────────────────────────────────────

let harness
try {
  harness = loadClientFace()
} catch (error) {
  if (error instanceof HarnessUnsupported) {
    console.error(`[装配不可用] ${error.message}`)
    process.exit(2)
  }
  throw error
}
const { face, css, bundleSource } = harness
for (const required of ['GoalTreeBar', 'WorkerNodeBar', 'orderOutlineNodes']) {
  if (typeof face[required] !== 'function') {
    console.error(`[装配不可用] 插件面缺少导出 ${required}（bundle 形态变了？先更新适配层）`)
    process.exit(2)
  }
}
const t = localeOf()

// ── 装配层工具（只做「把组件摆成某个状态」，不含需求判定） ────────────────────

/** 当前渲染树里出现的行 id（优先用行元素编码，退回落文本识别）。 */
function rowIds(session, knownIds) {
  const decoded = decodeStructure(session.root)
  if (decoded.order.length > 0) return decoded.order.filter((id) => knownIds.includes(id))
  return uniqueIds(renderedNodeIds(session.root, knownIds))
}

/**
 * 把树展开到「尽可能多的行可见」：逐个试点可点元素，选中「点完行数变多」的那个。
 * 不绑 className、不绑文案 —— 展开控件的形态由设计定。
 */
function revealTree(session, knownIds) {
  let before = rowIds(session, knownIds).length
  if (before > 1) return { session, control: null, rows: before }
  const candidates = elements(session.root, (node) => typeof node.props?.onClick === 'function')
  for (const control of candidates) {
    session.click(control)
    const after = rowIds(session, knownIds).length
    if (after > before) return { session, control, rows: after }
    session.click(control) // 没变化：还原后继续试下一个控件
    before = rowIds(session, knownIds).length
  }
  return { session, control: null, rows: rowIds(session, knownIds).length }
}

/** 再试一次额外交互，返回是否让行数变多（AC-2 的「≤1 次交互揭示余量」）。 */
function tryOneMoreInteraction(session, knownIds) {
  const before = rowIds(session, knownIds).length
  const candidates = elements(session.root, (node) => typeof node.props?.onClick === 'function')
  for (const control of candidates) {
    session.click(control)
    const after = rowIds(session, knownIds).length
    if (after > before) return { ok: true, control, rows: after }
    session.click(control)
  }
  return { ok: false, rows: before }
}

/** 每个用例独立夹具，避免用例间耦合。 */
async function withRun23(handler) {
  const spec = buildRun23()
  const aggregated = await aggregateFixture(spec)
  try {
    return await handler(spec, aggregated.run)
  } finally {
    aggregated.cleanup()
  }
}

async function withExtreme(handler) {
  const spec = buildRunExtreme()
  const aggregated = await aggregateFixture(spec)
  try {
    return await handler(spec, aggregated.run)
  } finally {
    aggregated.cleanup()
  }
}

async function withBridge(handler) {
  const spec = buildBridgeSpec()
  const aggregated = await aggregateFixture(spec)
  try {
    return await handler(spec, aggregated.run)
  } finally {
    aggregated.cleanup()
  }
}

// ── 1. regression：分档 / 只读 / 刷新 / 渲染顺序（今天必须为绿） ──────────────

console.log('\n── regression（改造零回归锚点） ──')

await withRun23((spec, run) => {
  const ids = run.nodes.map((node) => node.id)

  // TC-091 规划者视图：展开后全树 23 行 + 待裁定提示
  const planner = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  const revealed = revealTree(planner, ids)
  const plannerRows = rowIds(planner, ids)
  const plannerText = textOf(planner.root)
  const verdictHint = /planner\.hint/.test(plannerText) || /待裁定|待判/.test(plannerText)
  check('TC-091', 'TVR-AC-6', '规划者会话看全树：展开后 23 行齐备，reported>0 的待裁定提示保留',
    revealed.rows === 23 && plannerRows.length === 23 && verdictHint,
    `rows=${revealed.rows}（期望 23）；待裁定提示=${verdictHint}；行 id 抽样=${plannerRows.slice(0, 4).join(',')}`)

  // TC-092 Worker 默认只看自己那条节点
  const workerNode = run.nodes.find((node) => node.id === 'n4')
  const worker = createSession(face.WorkerNodeBar, { run, node: workerNode, t })
  const workerText = textOf(worker.root)
  const leaked = ids.filter((id) => id !== 'n4' && new RegExp(`(^|[^\\w])${id}([^\\d]|$)`).test(workerText))
  const workerRows = rowIds(worker, ids)
  check('TC-092', 'TVR-AC-6', 'Worker 会话默认只见自己认领的节点（含任务/回报指引），不泄露全树',
    workerRows.length === 1 && workerRows[0] === 'n4' && leaked.length === 0 && workerText.includes('n4') && /回报|report/.test(workerText),
    `默认行数=${workerRows.length}（期望 1）；他人节点泄露=${leaked.length}；回报指引=${/回报|report/.test(workerText)}`)

  // TC-093 Worker 手动展开整树：结构同规划者
  const workerReveal = revealTree(worker, ids)
  const workerOrder = rowIds(worker, ids).join(',')
  check('TC-093', 'TVR-AC-6', 'Worker 手动展开整棵树后行数/顺序与规划者一致（结构同样清楚）',
    workerReveal.rows === 23 && workerOrder === plannerRows.join(','),
    `展开后行数=${workerReveal.rows}；顺序一致=${workerOrder === plannerRows.join(',')}`)

  // TC-094 无关会话不渲染 + runs[0] 无 sidecar 的退化全树
  const unrelated = pickGoalTreeView([run], 'session-nobody')
  const fallbackRun = { ...run, plannerSessionId: null }
  const degraded = pickGoalTreeView([fallbackRun], 'session-nobody')
  check('TC-094', 'TVR-AC-6', '无关会话不渲染（null）；首位 run 无 planner sidecar 时退化为 plain 全树',
    unrelated === null && degraded?.view === 'plain',
    `无关会话=${JSON.stringify(unrelated)}；退化视图=${degraded?.view ?? 'null'}`)

  // TC-101 渲染顺序 = DFS 前序（链式节点 n22 必须落在其父 n2 的分支内，而不是漂到 n21 之后）
  const order = plannerRows
  const truthOrder = truthDfsOrder(spec)
  const chainIndex = order.indexOf(CHAIN.nodes[0])
  const chainParentIndex = order.indexOf(CHAIN.parent)
  const predecessorIndex = order.indexOf('n21')
  const nextHeadIndex = order.indexOf('n6')
  check('TC-101', 'TVR-AC-1', '渲染顺序为 DFS 前序：graft 顺序晚的深层节点落在其父分支内（不会被读成前一兄弟的子节点）',
    chainIndex > chainParentIndex
      && chainIndex < predecessorIndex
      && chainIndex < nextHeadIndex
      && order.join(',') === truthOrder.join(','),
    `${CHAIN.parent}@${chainParentIndex} ${CHAIN.nodes[0]}@${chainIndex} n21@${predecessorIndex} 下一分支@${nextHeadIndex}；整体顺序与 DFS 真值一致=${order.join(',') === truthOrder.join(',')}`)
  return null
})

// TC-095 客户端零写原语
{
  const fetchSites = [...bundleSource.matchAll(/fetch\(/g)].map((match) => bundleSource.slice(match.index, match.index + 200))
  const runsFetch = fetchSites.filter((site) => site.includes('/rdd-goal-tree/runs')).length
  // 任何给 fetch 显式指定写方法的调用都算写原语；只读请求不带 method（默认 GET）或显式 GET/HEAD
  const writeMethod = fetchSites.some((site) => /\bmethod\s*:\s*(?!['"](?:GET|HEAD)['"])/.test(site))
  const mutatingTransport = /\b(?:sendBeacon|XMLHttpRequest|new\s+WebSocket)\b/.test(bundleSource)
  const writePath = fetchSites.some((site) => /(?:settle|prune|dispatch|graft|conclude)/.test(site))
  check('TC-095', 'TVR-AC-7', '客户端零写原语：请求全部走只读 GET（无写方法、无写端点、无旁路传输）',
    runsFetch >= 1 && !writeMethod && !mutatingTransport && !writePath,
    `fetch 调用点=${fetchSites.length}（只读 runs=${runsFetch}）；写方法=${writeMethod}；写端点=${writePath}；旁路传输=${mutatingTransport}`)
}

// TC-096 宿主半边只读 + 载荷字段齐备
await withRun23((spec, run) => {
  const hostBundle = readFileSync(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'index.js'), 'utf8')
  const readOnlyGuard = (hostBundle.match(/req\.method\s*!==\s*'GET'/g) ?? []).length
  const writeRoute = /\bmethod\s*:\s*['"](?:POST|PUT|PATCH|DELETE)['"]/i.test(hostBundle)
  const sample = run.nodes.find((node) => node.id === 'n4')
  const requiredFields = ['id', 'parent', 'depth', 'status', 'type', 'claimedBy', 'blockedBy', 'wakeCount']
  const missing = requiredFields.filter((field) => !(field in sample))
  check('TC-096', 'TVR-AC-7', '宿主半边只读（GET 守卫在位、无写路由）；条带载荷已含渲染所需字段（宿主零改动前提）',
    readOnlyGuard >= 1 && !writeRoute && missing.length === 0,
    `GET 守卫=${readOnlyGuard}；写路由=${writeRoute}；载荷缺字段=${missing.join(',') || '（无）'}`)
  return null
})

// TC-097 刷新周期
{
  const poll = /POLL_MS\s*=\s*15_000|15000/.test(bundleSource)
  const visibility = bundleSource.includes('visibilitychange')
  check('TC-097', 'TVR-AC-8', '刷新保持 15s 轮询 + 页面可见时立即刷新（改造不得改周期、不得引入手动刷新依赖）',
    poll && visibility,
    `15s 常量=${poll}；visibilitychange=${visibility}`)
}

// ── 2. status：状态可读（今天为绿，改造后必须仍为绿） ────────────────────────

console.log('\n── status（状态/类型/进度分布：改造前后都必须是绿） ──')

await withRun23((spec, run) => {
  const ids = run.nodes.map((node) => node.id)
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  revealTree(session, ids)
  const root = session.root

  // TC-121 五状态视觉可区分
  const byStatus = new Map()
  for (const node of run.nodes) {
    if (node.type === 'goal' || node.type === 'sub' || node.type === 'accept') continue
    const signature = rowSignature(node.id)(root)
    if (signature === null) continue
    const bucket = byStatus.get(node.status) ?? new Set()
    bucket.add(signature)
    byStatus.set(node.status, bucket)
  }
  const statuses = ['pending', 'claimed', 'reported', 'done', 'pruned']
  const missingStatus = statuses.filter((status) => !byStatus.has(status))
  const signatures = new Map()
  for (const [status, bucket] of byStatus) signatures.set(status, [...bucket][0])
  const distinct = new Set([...signatures.values()]).size
  check('TC-121', 'TVR-AC-3', '五种状态（pending/claimed/reported/done/pruned）在树形行上可区分，pruned 仍渲染',
    missingStatus.length === 0 && distinct === statuses.length,
    `缺状态行=${missingStatus.join(',') || '（无）'}；状态→视觉签名去重=${distinct}/5；${[...signatures.entries()].map(([key, value]) => `${key}=${value.slice(0, 40)}`).join(' ; ')}`)

  // TC-122 类型四分（goal / sub / accept / 普通工作节点）
  const goalNode = spec.nodes.find((node) => node.type === 'goal')
  const subNode = spec.nodes.find((node) => node.type === 'sub')
  const acceptNode = spec.nodes.find((node) => node.type === 'accept')
  const plainNode = spec.nodes.find((node) => node.type === null && node.status === 'done')
  const typeSigs = [goalNode, subNode, acceptNode, plainNode].map((node) => (node === undefined ? null : rowSignature(node.id)(root)))
  check('TC-122', 'TVR-AC-3', '结构类型可区分：goal 根 / sub 容器 / accept 容器 / 普通工作节点四种姿态各不相同',
    typeSigs.every((signature) => signature !== null) && new Set(typeSigs).size === 4,
    `goal=${String(typeSigs[0]).slice(0, 46)}；sub=${String(typeSigs[1]).slice(0, 46)}；accept=${String(typeSigs[2]).slice(0, 46)}`)

  // TC-123 进度分布可读：条带计数 == 树内状态行实际计数
  const census = { pending: 0, claimed: 0, reported: 0, done: 0, pruned: 0 }
  for (const node of run.nodes) {
    if (node.type === 'goal' || node.type === 'sub' || node.type === 'accept') continue
    if (node.status in census) census[node.status] += 1
  }
  const countsMatch = ['pending', 'claimed', 'reported', 'done', 'pruned']
    .every((status) => (run.counts[status] ?? 0) === census[status])
  const prunedVisible = run.counts.pruned === 0 || hasText(root, '✕') || hasText(root, 'pruned')
  check('TC-123', 'TVR-AC-3', '进度分布在结构上可直接读出：条带计数与树内状态行一一对上（含 pruned）',
    countsMatch && prunedVisible,
    `counts=${JSON.stringify(run.counts)}；树内普查=${JSON.stringify(census)}；pruned 在树上有呈现=${prunedVisible}`)
  return null
})

// TC-124 边界：整棵树都是 pending（刚起步的 run）时状态仍可读
await withExtreme((spec, run) => {
  const ids = run.nodes.map((node) => node.id)
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  revealTree(session, ids)
  const walkNodes = run.nodes.filter((node) => node.type !== 'goal')
  const signatures = walkNodes.map((node) => rowSignature(node.id)(session.root))
  const allDistinctFromGoal = signatures.every((signature) => signature !== null && signature !== rowSignature('n1')(session.root))
  const pendingCount = walkNodes.filter((node) => node.status === 'pending').length
  check('TC-124', 'TVR-AC-3', '边界：整棵树都是 pending 的刚起步 run 仍能读出状态分布（不只给"非 pending"上色）',
    signatures.every((signature) => signature !== null) && allDistinctFromGoal && run.counts.pending === pendingCount,
    `pending 行=${walkNodes.length}；签名齐备=${signatures.every((signature) => signature !== null)}；与根区分=${allDistinctFromGoal}；counts.pending=${run.counts.pending}（期望 ${pendingCount}）`)
  return null
})

// ── 3. visual：视觉一致（今天为绿，改造后必须仍为绿） ────────────────────────

// 结构面交付探针（AC-1/AC-2/AC-4 新增样式面共用）：渲染标记能否无损还原父子拓扑。
const structureProbe = await withRun23((spec, run) => {
  const ids = run.nodes.map((node) => node.id)
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  revealTree(session, ids)
  const decoded = decodeStructure(session.root)
  return { decoded, rows: decoded.order.length, ids }
})

console.log('\n── visual（DSH token / 单一视觉体系） ──')

/** 剥掉所有平衡的 var(...) 组（含其 fallback），剩下的裸色值才是「第二套视觉风格」。 */
function stripVarGroups(source) {
  let out = ''
  let index = 0
  while (index < source.length) {
    const start = source.indexOf('var(', index)
    if (start === -1) { out += source.slice(index); break }
    out += source.slice(index, start)
    let depth = 0
    let cursor = start + 3
    while (cursor < source.length) {
      const char = source[cursor]
      if (char === '(') depth += 1
      else if (char === ')') {
        depth -= 1
        if (depth === 0) { cursor += 1; break }
      }
      cursor += 1
    }
    index = cursor
  }
  return out
}

{
  const cssText = css()
  const bare = stripVarGroups(cssText)
  const bareHex = bare.match(/#[0-9a-fA-F]{3,8}\b/g) ?? []
  const bareRgb = bare.match(/\b(?:rgba?|hsla?)\s*\(/g) ?? []
  const tokenRefs = (cssText.match(/var\(--dsw-/g) ?? []).length
  // AC-4 的判定范围 = 改造后的树形样式面（「只看本次变更，不评判历史」）：
  // 现状有一条历史裸 rgba（.rdgt-lineageDead 的删除线颜色）登记在报告备忘里，
  // 改造交付时必须一并归零 —— 故本用例交付前为待交付、交付后为硬门。
  if (!structureProbe.decoded.encoded) {
    deliveryPending('TC-131', 'TVR-AC-4', '视觉一致：改造后的树形样式全部取自 DSH token（var(--dsw-*)），无裸色值',
      `结构面未交付；现状 token 引用=${tokenRefs}，历史裸色值=${bareHex.length + bareRgb.length} 处（见报告备忘 M-1）`)
  } else {
    check('TC-131', 'TVR-AC-4', '视觉一致：改造后的树形样式全部取自 DSH token（var(--dsw-*)），无裸色值',
      bareHex.length === 0 && bareRgb.length === 0 && tokenRefs > 0,
      `token 引用=${tokenRefs}；裸 hex=${bareHex.slice(0, 4).join(',') || '（无）'}；裸 rgb/hsl=${bareRgb.length}`)
  }

  // 单一视觉体系：样式表只注入一次（一张表）+ 类名单一 rdgt- 命名空间
  const injected = harness.injectedStyles()
  const singleNamespace = (cssText.match(/\.([a-zA-Z][\w-]*)/g) ?? [])
    .map((selector) => selector.slice(1))
    .filter((name) => !name.startsWith('rdgt-'))
  check('TC-132', 'TVR-AC-4', '单一视觉体系：只注入一张样式表、类名单一 rdgt- 命名空间、不引入第二套风格',
    injected.length <= 1 && singleNamespace.length === 0,
    `注入样式表=${injected.length} 张${injected.length > 0 ? `（${String(injected[0].pluginCss ?? '')}）` : ''}；命名空间外类名=${singleNamespace.slice(0, 5).join(',') || '（无）'}`)

  // TC-133 负向：不得给 DSH 全局元素/类打补丁（那是「第二套风格」的另一种落法）
  const selectors = [...cssText.matchAll(/([^{}]+)\{/g)]
    .map((match) => match[1].trim())
    .filter((selector) => !selector.startsWith('@') && selector !== '')
    .flatMap((selector) => selector.split(',').map((part) => part.trim()))
  const globalTargets = selectors.filter((selector) => {
    const first = selector.split(/[\s>+~]+/)[0]
    if (first.startsWith(':root') || first.startsWith('*') || /^[a-zA-Z]/.test(first)) return true
    const className = /^\.([\w-]+)/.exec(first)
    return className === null || !className[1].startsWith('rdgt-')
  })
  check('TC-133', 'TVR-AC-4', '负向：不向 DSH 全局样式面伸手（选择器只落在 rdgt- 命名空间内，不打全局补丁）',
    globalTargets.length === 0,
    `越界选择器=${globalTargets.slice(0, 4).join(' | ') || '（无）'}（共 ${selectors.length} 条规则）`)
}

// ── 4. structure：结构面（AC-1）——交付前待交付 ──────────────────────────────

console.log('\n── structure（AC-1 层级可辨：交付后激活） ──')

if (!structureProbe.decoded.encoded) {
  for (const [id, title] of [
    ['TC-102', '渲染标记可无损还原父子拓扑（结构编码不再只靠 padding 缩进）'],
    ['TC-103', '深层节点归属正确：graft 顺序晚的链式节点还原到其真父（不会漂到前一兄弟名下）'],
    ['TC-104', '根到叶可达 + 子树行连续（沿结构可从根走到任一叶子）'],
    ['TC-105', '极深（depth 8）/极宽（12 兄弟）fixture 拓扑同样可无损还原'],
  ]) deliveryPending(id, 'TVR-AC-1', title, `结构面未交付：${structureProbe.decoded.reason}；当前行数=${structureProbe.rows}`)
} else {
  await withRun23((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    const decoded = decodeStructure(session.root)
    const truth = truthEdges(spec)
    const mismatches = []
    if (decoded.parentById === null) mismatches.push('（无法还原父边）')
    else {
      for (const [id, parent] of truth) {
        if (decoded.parentById.get(id) !== parent) mismatches.push(`${id}: 期望父=${parent} 实际=${decoded.parentById.get(id)}`)
      }
    }
    check('TC-102', 'TVR-AC-1', '渲染标记可无损还原父子拓扑（结构编码不再只靠 padding 缩进）',
      decoded.parentById !== null && mismatches.length === 0,
      `编码=${decoded.encoding}；行数=${decoded.order.length}；父边不符=${mismatches.slice(0, 4).join(' | ') || '（无）'}`)

    const chainId = CHAIN.nodes[0]
    const chainParent = decoded.parentById?.get(chainId)
    const predecessorParent = decoded.parentById?.get('n21')
    check('TC-103', 'TVR-AC-1', '深层节点归属正确：graft 顺序晚的链式节点还原到其真父，不会被读成前一兄弟的子节点',
      chainParent === CHAIN.parent && predecessorParent === 'n1',
      `${chainId} 还原父=${chainParent ?? '（不可还原）'}（真值 ${CHAIN.parent}）；n21 还原父=${predecessorParent ?? '（不可还原）'}（真值 n1）`)

    const order = decoded.order
    const reachable = []
    const structuralErrors = []
    if (decoded.parentById !== null) {
      const children = new Map()
      for (const [id, parent] of decoded.parentById) {
        if (parent === null) continue
        const bucket = children.get(parent) ?? []
        bucket.push(id)
        children.set(parent, bucket)
      }
      const visit = (id) => {
        if (reachable.includes(id)) return
        reachable.push(id)
        for (const child of children.get(id) ?? []) visit(child)
      }
      const roots = [...decoded.parentById.entries()].filter(([, parent]) => parent === null).map(([id]) => id)
      for (const rootId of roots) visit(rootId)
      // 子树行连续：子节点不得渲染在其父节点之前
      for (const [id, parent] of decoded.parentById) {
        if (parent === null) continue
        const parentIndex = order.indexOf(parent)
        const childIndex = order.indexOf(id)
        if (parentIndex === -1 || childIndex <= parentIndex) structuralErrors.push(`${id} 未渲染在父 ${parent} 之后`)
      }
    }
    check('TC-104', 'TVR-AC-1', '根到叶可达 + 子树行连续（沿结构可从根走到任一叶子）',
      decoded.parentById !== null && reachable.length === ids.length && structuralErrors.length === 0,
      `可达=${reachable.length}/${ids.length}；结构性错位=${structuralErrors.slice(0, 3).join(' | ') || '（无）'}`)
    return null
  })

  await withExtreme((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    const decoded = decodeStructure(session.root)
    const truth = truthEdges(spec)
    const wrong = []
    if (decoded.parentById === null) wrong.push('（无法还原父边）')
    else for (const [id, parent] of truth) if (decoded.parentById.get(id) !== parent) wrong.push(`${id}→${decoded.parentById.get(id)}≠${parent}`)
    check('TC-105', 'TVR-AC-1', '极深（depth 8）/极宽（12 兄弟）fixture 拓扑同样可无损还原',
      decoded.parentById !== null && wrong.length === 0,
      `行数=${decoded.order.length}/${ids.length}；父边不符=${wrong.slice(0, 4).join(' | ') || '（无）'}`)
    return null
  })
}

// ── 5. overview：整体可览与收敛（AC-2）——交付前待交付 ──────────────────────

console.log('\n── overview（AC-2 整体可览/收敛：交付后激活） ──')

if (!structureProbe.decoded.encoded) {
  for (const [id, title] of [
    ['TC-111', '23 节点展开后骨架一次可览（全行可见，或 ≤1 次交互揭示余量且标注隐藏数量）'],
    ['TC-112', '收敛手段可辨：存在折叠/概览/缩放类控件，激活后行数可观测地变化'],
    ['TC-113', '非仅靠滚动：固定高度滚动区必须与收敛控件并存'],
    ['TC-114', '极深/极宽 run 同样具备收敛手段，不因规模畸形'],
  ]) deliveryPending(id, 'TVR-AC-2', title, `结构面未交付：${structureProbe.decoded.reason}`)
} else {
  await withRun23((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    const firstRows = rowIds(session, ids).length
    const firstText = textOf(session.root)
    let finalRows = firstRows
    let usedExtraInteraction = false
    if (firstRows < 23) {
      const extra = tryOneMoreInteraction(session, ids)
      finalRows = extra.rows
      usedExtraInteraction = extra.ok
    }
    const hidden = 23 - firstRows
    const labelsHiddenCount = hidden <= 0
      || firstText.includes(String(hidden))
      || /\d+\s*(?:个|项|行|nodes?|more|收起|折叠|隐藏)/.test(firstText)
    check('TC-111', 'TVR-AC-2', '23 节点展开后骨架一次可览（全行可见，或 ≤1 次交互揭示余量且标注隐藏数量）',
      finalRows === 23 && (firstRows === 23 || (usedExtraInteraction && labelsHiddenCount)),
      `首屏行数=${firstRows} 最终行数=${finalRows}（期望 23）；额外交互=${usedExtraInteraction}；隐藏数量标注=${labelsHiddenCount}`)

    // 收敛控件：找一个「点完行数变少」的控件
    const beforeConverge = rowIds(session, ids).length
    let converged = false
    for (const control of elements(session.root, (node) => typeof node.props?.onClick === 'function')) {
      session.click(control)
      const after = rowIds(session, ids).length
      if (after < beforeConverge) { converged = true; break }
      session.click(control)
    }
    check('TC-112', 'TVR-AC-2', '收敛手段可辨：存在折叠/概览/缩放类控件，激活后行数可观测地变化',
      converged,
      `收敛前行数=${beforeConverge}；找到行数下降的控件=${converged}`)
    return null
  })

  await withRun23((spec, run) => {
    const cssText = css()
    const scrollRules = [...cssText.matchAll(/([^{}]+)\{([^}]*)\}/g)]
      .filter((match) => /max-height\s*:\s*\d+px/.test(match[2]) && /overflow(?:-y)?\s*:\s*(?:auto|scroll)/.test(match[2]))
      .map((match) => match[1].trim())
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    let convergenceControl = false
    const baseline = rowIds(session, ids).length
    for (const control of elements(session.root, (node) => typeof node.props?.onClick === 'function')) {
      session.click(control)
      if (rowIds(session, ids).length < baseline) { convergenceControl = true; break }
      session.click(control)
    }
    check('TC-113', 'TVR-AC-2', '非仅靠滚动：固定高度滚动区（max-height + overflow）必须与收敛控件并存',
      scrollRules.length === 0 || convergenceControl,
      `固定高度滚动规则=${scrollRules.join(' | ') || '（无）'}；收敛控件=${convergenceControl}`)
    return null
  })

  // TC-158（复验增补，只增不改既有断言）：「全部收起」必须是真收起——折叠后的子树不得被
  // 「父链不可达」兜底当成 depth-0 孤儿重新渲染（DEV live2 §5.3 指出的既有缺陷：23 节点树
  // 收起后行数不变）。TC-112/113 由「点完行数变少」的任意控件满足（条带头部收起即可），
  // 覆盖不到这条路径，故补一条点名 plain 树工具条的收起/展开往返断言。
  await withRun23((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    const expandedRows = rowIds(session, ids).length
    const clickable = elements(session.root, (node) => typeof node.props?.onClick === 'function')
    const collapseAll = clickable.find((node) => textOf(node).trim() === t('tree.collapseAll'))
    const expandAll = clickable.find((node) => textOf(node).trim() === t('tree.expandAll'))
    let collapsedRows = expandedRows
    if (collapseAll !== undefined) {
      session.click(collapseAll)
      collapsedRows = rowIds(session, ids).length
    }
    let restoredRows = collapsedRows
    if (expandAll !== undefined) {
      session.click(expandAll)
      restoredRows = rowIds(session, ids).length
    }
    // 「显著下降」：收起后行数必须落到展开态的 1/4 以内（真收起只剩根/顶层行；
    // 兜底回填会让行数基本不变，旧实现即 25→25）——用比例而非定值，兼容根数变化。
    const significant = collapsedRows <= Math.max(1, Math.floor(expandedRows / 4))
    check('TC-158', 'TVR-AC-2', '「全部收起」为真收起：plain 树行数显著下降（子节点不以顶层孤儿回填），「全部展开」恢复到展开态行数',
      collapseAll !== undefined && expandAll !== undefined && significant && restoredRows === expandedRows,
      `展开行数=${expandedRows}；全部收起后=${collapsedRows}（阈值≤${Math.max(1, Math.floor(expandedRows / 4))}）；全部展开后=${restoredRows}；控件定位=${collapseAll === undefined ? '缺收起' : '有收起'}/${expandAll === undefined ? '缺展开' : '有展开'}`)
    return null
  })

  await withExtreme((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    const revealed = revealTree(session, ids)
    const decoded = decodeStructure(session.root)
    check('TC-114', 'TVR-AC-2', '极深/极宽 run 同样具备收敛手段，不因规模畸形',
      revealed.rows === ids.length && decoded.encoded && (decoded.parentById?.size ?? 0) === ids.length,
      `行数=${revealed.rows}/${ids.length}；结构编码=${decoded.encoding ?? '（缺）'}`)
    return null
  })
}

// ── 6. bridge：桥接 run 的任务卡视图（交付后新增的承载面） ────────────────────

console.log('\n── bridge（桥接 run：轮→任务卡→三阶段槽，同一份 AC 判据） ──')

if (!structureProbe.decoded.encoded) {
  for (const [id, acceptance, title] of [
    ['TC-161', 'TVR-AC-1', '桥接 run 任务卡视图：全部节点（容器=任务卡、工作节点=阶段槽）结构编码可无损还原'],
    ['TC-162', 'TVR-AC-2', '桥接 run 任务卡视图：全部收起/展开可观测（大规模 run 的收敛手段）'],
    ['TC-163', 'TVR-AC-3', '桥接 run 任务卡视图：三阶段列留位 + 槽沿用状态视觉'],
  ]) deliveryPending(id, acceptance, title, `结构面未交付：${structureProbe.decoded.reason}`)
} else {
  await withBridge((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    const revealed = revealTree(session, ids)
    const decoded = decodeStructure(session.root)
    const truth = truthEdges(spec)
    const mismatches = []
    if (decoded.parentById === null) mismatches.push('（无法还原父边）')
    else {
      for (const [id, parent] of truth) {
        if (decoded.parentById.get(id) !== parent) mismatches.push(`${id}: 期望父=${parent} 实际=${decoded.parentById.get(id)}`)
      }
    }
    const allOnce = decoded.order.length === ids.length && new Set(decoded.order).size === ids.length
    check('TC-161', 'TVR-AC-1', '桥接 run 任务卡视图：全部节点（容器=任务卡、工作节点=阶段槽）结构编码可无损还原',
      run.bridge !== null && revealed.rows === ids.length && allOnce && mismatches.length === 0,
      `bridge 载荷=${run.bridge === null ? '缺' : '在位'}；行数=${revealed.rows}/${ids.length}；每个节点恰一次=${allOnce}；父边不符=${mismatches.slice(0, 3).join(' | ') || '（无）'}`)
    return null
  })

  await withBridge((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    const expandedRows = rowIds(session, ids).length
    let collapsedRows = expandedRows
    let collapseControl = false
    for (const control of elements(session.root, (node) => typeof node.props?.onClick === 'function')) {
      session.click(control)
      const after = rowIds(session, ids).length
      if (after < expandedRows) { collapsedRows = after; collapseControl = true; break }
      session.click(control)
    }
    let restoredRows = collapsedRows
    if (collapseControl) {
      for (const control of elements(session.root, (node) => typeof node.props?.onClick === 'function')) {
        session.click(control)
        const after = rowIds(session, ids).length
        if (after > collapsedRows) { restoredRows = after; break }
        session.click(control)
      }
    }
    check('TC-162', 'TVR-AC-2', '桥接 run 任务卡视图：全部收起/展开可观测（大规模 run 的收敛手段）',
      collapseControl && collapsedRows < expandedRows && restoredRows === expandedRows,
      `展开行数=${expandedRows} 收起后=${collapsedRows} 再展开=${restoredRows}；找到收起控件=${collapseControl}`)
    return null
  })

  await withBridge((spec, run) => {
    const ids = run.nodes.map((node) => node.id)
    const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
    revealTree(session, ids)
    const stageColumns = elements(session.root, (node) => typeof node.props?.['data-stage'] === 'string').length
    const workNodes = spec.nodes.filter((node) => node.type !== 'goal' && node.type !== 'sub')
    const signatures = workNodes.map((node) => ({ id: node.id, status: node.status, signature: rowSignature(node.id)(session.root) }))
    const missing = signatures.filter((entry) => entry.signature === null).map((entry) => entry.id)
    const byStatus = new Map()
    for (const entry of signatures) {
      if (entry.signature === null) continue
      const bucket = byStatus.get(entry.status) ?? new Set()
      bucket.add(entry.signature)
      byStatus.set(entry.status, bucket)
    }
    const distinct = new Set([...byStatus.values()].map((bucket) => [...bucket][0])).size
    // 每个任务卡固定三列（DESIGN/IMPL/VERIFY），空列也留位——2 个任务 → 6 列
    check('TC-163', 'TVR-AC-3', '桥接 run 任务卡视图：三阶段列留位 + 槽沿用状态视觉',
      stageColumns === 6 && missing.length === 0 && distinct === byStatus.size,
      `阶段列=${stageColumns}（期望 6）；缺视觉签名的槽=${missing.join(',') || '（无）'}；状态→签名去重=${distinct}/${byStatus.size}`)
    return null
  })
}

// ── 7. gate：视觉稿确认门（AC-5） ────────────────────────────────────────────

console.log('\n── gate（AC-5 视觉稿用户确认） ──')

{
  const ledgerPath = join(ARCHIVE_DIR, 'decisions.jsonl')
  const ledger = existsSync(ledgerPath)
    ? readFileSync(ledgerPath, 'utf8').split(/\r?\n/).filter((line) => line.trim() !== '')
    : []
  const confirmation = ledger
    .map((line) => { try { return JSON.parse(line) } catch { return null } })
    .filter((entry) => entry !== null)
    // 「门已设定」（实现前须先出稿确认）不等于「稿已被确认」：checkpoint 名里必须
    // 出现 mockup/视觉稿，且 decision 必须是确认结论而不是那条门禁规则本身。
    .find((entry) => /mockup|视觉稿|visual/i.test(String(entry.checkpoint ?? ''))
      && /确认|通过|同意|批准|approved/i.test(String(entry.decision ?? ''))
      && !/实现前先产出|须先产出|先出.{0,12}再/.test(String(entry.decision ?? '')))
  if (confirmation === undefined) {
    deliveryPending('TC-141', 'TVR-AC-5', '视觉稿确认门：用户对 visual mockup 的确认留痕在位（R13）',
      `decisions.jsonl 共 ${ledger.length} 条，未见 mockup/视觉稿确认记录`)
  } else {
    pass('TC-141', 'TVR-AC-5', '视觉稿确认门：用户对 visual mockup 的确认留痕在位（R13）',
      `留痕=${JSON.stringify(confirmation).slice(0, 140)}`)
  }
}

// ── 7. robustness：稳健（AC-9） ──────────────────────────────────────────────

console.log('\n── robustness（AC-9 稳健：缺字段/空树/半写/诚实呈现/长标题） ──')

// TC-151 需求点名的缺失字段降级
{
  const session = createSession(face.GoalTreeBar, { run: buildLegacyView(), t })
  revealTree(session, ['n1', 'n2'])
  const text = textOf(session.root)
  const bad = /undefined|NaN|\[object /.test(text)
  const rows = rowIds(session, ['n1', 'n2'])
  check('TC-151', 'TVR-AC-9', '旧载荷缺 type/wake/segment/duty/lineage 时降级呈现：不出现 undefined/NaN、无多余 badge',
    !bad && rows.length === 2,
    `行数=${rows.length}；脏文本=${bad}`)
}

// TC-152 空树 / 单节点不畸形
{
  const emptyAgg = await aggregateFixture(buildRunEmpty())
  const emptyRun = emptyAgg.run
  emptyAgg.cleanup()
  const emptySession = createSession(face.GoalTreeBar, { run: emptyRun, t })
  revealTree(emptySession, [])
  const emptyRows = rowIds(emptySession, [])
  const emptyText = textOf(emptySession.root)

  const singleAgg = await aggregateFixture(buildRunSingle())
  const singleRun = singleAgg.run
  singleAgg.cleanup()
  const singleSession = createSession(face.GoalTreeBar, { run: singleRun, t })
  revealTree(singleSession, ['n1'])
  const singleRows = rowIds(singleSession, ['n1'])
  check('TC-152', 'TVR-AC-9', '空树 / 单节点 run 不渲染畸形结构（空树零行、单节点恰一行、不出现悬空连接线）',
    emptyRows.length === 0 && !/undefined|NaN/.test(emptyText) && singleRows.length === 1,
    `空树行数=${emptyRows.length}；单节点行数=${singleRows.length}`)
}

// TC-153 tree.json 半写不崩
{
  let thrown = null
  let runs = []
  try {
    const corrupt = await aggregateCorruptFixture()
    runs = corrupt.runs
  } catch (error) {
    thrown = error
  }
  let renderOk = true
  let renderDetail = ''
  if (thrown === null && runs.length > 0) {
    try {
      const session = createSession(face.GoalTreeBar, { run: runs[0], t })
      revealTree(session, runs[0].nodes.map((node) => node.id))
    } catch (error) {
      renderOk = false
      renderDetail = String(error?.message ?? error).slice(0, 80)
    }
  }
  check('TC-153', 'TVR-AC-9', 'tree.json 半写/损坏时聚合不抛、条带照常渲染（降级为可读呈现）',
    thrown === null && renderOk,
    `聚合异常=${thrown === null ? '（无）' : String(thrown.message).slice(0, 60)}；渲染异常=${renderDetail || '（无）'}；run 数=${runs.length}`)
}

// TC-154 pruned 分支与枯萎段落诚实呈现
await withRun23((spec, run) => {
  const ids = run.nodes.map((node) => node.id)
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  revealTree(session, ids)
  const text = textOf(session.root)
  const prunedNodes = run.nodes.filter((node) => node.status === 'pruned')
  const renderedRows = rowIds(session, ids)
  const prunedVisible = prunedNodes.every((node) => renderedRows.includes(node.id))
  const withered = /s1|withered|枯萎|✂/.test(text)
  check('TC-154', 'TVR-AC-9', 'pruned 分支与枯萎（rotated-out）段落的诚实呈现语义保留：剪枝不隐藏、旧代仍可见',
    prunedVisible && withered,
    `pruned 行可见=${prunedVisible}（${prunedNodes.length} 个）；枯萎段落呈现=${withered}`)
  return null
})

// TC-155 长标题悬浮可读
await withRun23((spec, run) => {
  const ids = run.nodes.map((node) => node.id)
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  revealTree(session, ids)
  const longNode = run.nodes.find((node) => (node.task ?? node.title ?? '').length > 60)
  const carriers = elements(session.root, (node) => typeof node.props?.title === 'string' && node.props.title.length > 60)
  check('TC-155', 'TVR-AC-9', '长标题在树上可读：截断渲染的同时，全文通过悬浮（title）或详情可获得',
    longNode !== undefined && carriers.length > 0,
    `长文本节点=${longNode?.id ?? '（夹具缺失）'}；承载全文的悬浮元素=${carriers.length}`)
  return null
})

// TC-156 更旧载荷（连 blockedBy 都缺）不崩 —— 改造前已复现的既有缺陷，交付后必须硬化
{
  let crashed = null
  try {
    const session = createSession(face.GoalTreeBar, { run: buildVeryOldView(), t })
    revealTree(session, ['n1', 'n2'])
    if (rowIds(session, ['n1', 'n2']).length !== 2) crashed = new Error('行数不为 2（降级渲染不完整）')
  } catch (error) {
    crashed = error
  }
  if (crashed === null) {
    pass('TC-156', 'TVR-AC-9', '更旧载荷（blockedBy/claimSessionId 缺席）也不崩，降级为可读呈现', '渲染成功且两行齐备')
  } else {
    deliveryPending('TC-156', 'TVR-AC-9', '更旧载荷（blockedBy/claimSessionId 缺席）也不崩，降级为可读呈现',
      `改造前已复现的既有缺陷：${String(crashed.message).slice(0, 90)}（登记为改造硬化项，交付后必须转 PASS）`)
  }
}

// TC-157 结构门槛下空树/单节点仍不畸形
if (!structureProbe.decoded.encoded) {
  deliveryPending('TC-157', 'TVR-AC-9', '改造后空树/单节点仍不渲染畸形结构（结构调整不得带坏退化形态）',
    `结构面未交付：${structureProbe.decoded.reason}`)
} else {
  let ok = true
  const detail = []
  for (const spec of [buildRunEmpty(), buildRunSingle()]) {
    const aggregated = await aggregateFixture(spec)
    try {
      const session = createSession(face.GoalTreeBar, { run: aggregated.run, t })
      const ids = aggregated.run.nodes.map((node) => node.id)
      revealTree(session, ids)
      const rendered = rowIds(session, ids)
      if (rendered.length !== ids.length) { ok = false; detail.push(`${spec.runId}: ${rendered.length}/${ids.length}`) }
      const decoded = decodeStructure(session.root)
      if (ids.length > 0 && (!decoded.encoded || (decoded.parentById?.size ?? 0) !== ids.length)) {
        ok = false
        detail.push(`${spec.runId}: 结构不可还原`)
      }
    } finally {
      aggregated.cleanup()
    }
  }
  check('TC-157', 'TVR-AC-9', '改造后空树/单节点仍不渲染畸形结构（结构调整不得带坏退化形态）', ok, detail.join(' | ') || '空树零行 / 单节点拓扑可还原')
}

// ── 汇总 ─────────────────────────────────────────────────────────────────────

const passed = results.filter((entry) => entry.kind === 'pass').length
const failed = results.filter((entry) => entry.kind === 'fail')
const skipped = results.filter((entry) => entry.kind === 'skip')
const pending = results.filter((entry) => entry.kind === 'pending')
const total = results.length

console.log('\n──────────────────────────────────────────────────────────')
console.log(`总计 ${total} 条：PASS=${passed}  FAIL=${failed.length}  SKIP=${skipped.length}  待交付=${pending.length}${STRICT ? '（--strict）' : ''}`)
if (failed.length > 0) {
  console.log('FAIL 清单：')
  for (const entry of failed) console.log(`  - ${entry.id} [${entry.acceptance}] ${entry.title}：${entry.detail}`)
}
if (pending.length > 0) {
  console.log(`待交付清单（交付后复跑自动激活）：${pending.map((entry) => entry.id).join(',')}`)
}
console.log('──────────────────────────────────────────────────────────')

process.exit(failed.length === 0 ? 0 : 1)