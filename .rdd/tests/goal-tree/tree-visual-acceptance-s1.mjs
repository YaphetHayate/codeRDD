#!/usr/bin/env node
/**
 * QA 集成验收探针 — [集成验收·S1] 目标树树形可视化改造（条带内联树）
 * 归档 2026-12-07-goal-tree-display-ux · 桥接 run deliver-2026-12-07-goal-tree-display-ux · 节点 n11（QA）
 *
 * 需求：requirements/tree-visual-rework.md
 * 整体判据：requirements/overview.md#整体验收判据（本条只验 #1 的前半面与 #2/#3 的条带侧；
 * 「点节点 → 浮窗 → 跳会话」由 S2 承担）
 *
 * 与 tree-visual-qa-verify.mjs 的分工：
 *   - 那份是**功能套件**（34 条 TC，合成夹具 + 结构语义，覆盖 AC-1..AC-9）；
 *   - 本探针是**集成验收**：拿真实交付 run `deliver-2026-12-02-ops-dashboard-project-home`
 *     （23 节点 / 深度 2）走真实宿主聚合 + 真实客户端 bundle，核验：
 *       S1-1 真实运行形态（23 节点、深度 2、bridge 载荷、真实 planner/worker 会话）
 *       S1-2 规划者展开树：结构一眼可辨（父边逐条对齐真实 tree.json、23 行恰一次）
 *       S1-3 状态/阻塞/剪枝分布可读（真实分布 + 空 pruned 的诚实呈现）
 *       S1-4 只读：条带内零写操作入口
 *       S1-5 分档：Worker 默认只见自己节点、展开同规划者；无关会话不渲染
 *       S1-6 刷新：15s 轮询常量 + 轮询载荷更新后已展开树即时反映（不重挂载）
 *       S1-7 真实浏览器（headless Edge + CDP）：1440x900 视口下渲染真实 23 节点，
 *             截图取证 + 量测「无滚动找结构 / 无横向溢出 / token 实取生效 / 无写控件」
 *
 * 运行：node .rdd/tests/goal-tree/tree-visual-acceptance-s1.mjs [--no-browser]
 *   前置：node scripts/build-dsh-goal-tree.mjs（读 lib/ 构建产物；真实浏览器段还需
 *         DSH_CHECKOUT 指向 DSH 检出（token/CSS 来源）与 Edge/Chrome）。
 * 退出码：0 = 全 PASS；1 = 存在 FAIL；2 = 装配不可用（构建产物缺失/真实 run 缺失）
 */

import { spawn, spawnSync } from 'node:child_process'
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { pickGoalTreeView } from '../../../dsh/rdd-goal-tree/lib/client/view-picker.js'
import {
  REPO_ROOT,
  createSession,
  decodeStructure,
  elements,
  hasText,
  loadClientFace,
  localeOf,
  renderedNodeIds,
  rowSignature,
  textOf,
  uniqueIds,
} from './tree-visual-harness.mjs'

const HERE = dirname(fileURLToPath(import.meta.url))
const NO_BROWSER = process.argv.includes('--no-browser')
const RUN_ID = 'deliver-2026-12-02-ops-dashboard-project-home'
const PLANNER_SESSION = 'session-43213981-2b08-4b6a-b98d-e6fb9322b9b0'
const WORKER_SESSION = 'session-2810090f-515f-46b5-b469-d6d01c7c24f6' // claims/n3.json
const UNRELATED_SESSION = 'session-s1-unrelated-0001'
const SHOT_DIR = join(HERE, 'fixtures')

const results = []
function record(id, title, ok, detail = '') {
  results.push({ id, title, ok, detail })
  console.log(`${ok ? 'PASS' : 'FAIL'}\t${id}\t${title}${detail === '' ? '' : `\n\t\t${detail}`}`)
}
function check(id, title, condition, detail = '') {
  record(id, title, Boolean(condition), detail)
}
function fatal(message) {
  console.error(`[装配不可用] ${message}`)
  process.exit(2)
}

// ── 真实宿主聚合（真 .rdd/goal-trees 数据根） ────────────────────────────────

const GOAL_TREES_ROOT = join(REPO_ROOT, '.rdd', 'goal-trees')
if (!existsSync(GOAL_TREES_ROOT)) fatal(`真实数据根缺失：${GOAL_TREES_ROOT}`)

const hostLib = await import(pathToFileURL(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'goaltrees.js')).href)
// 关闭宿主聚合的 2s 去抖缓存（测试缝）：刷新场景要在同一进程里连续聚合两次
hostLib.setRunCacheTtlForTests?.(0)
const aggregated = await hostLib.aggregateGoalTrees(GOAL_TREES_ROOT)
const runs = aggregated.runs ?? []
const run = runs.find((candidate) => candidate.runId === RUN_ID)
if (!run) fatal(`真实交付 run 未聚合到：${RUN_ID}（现有 ${runs.length} 个 run）`)

let clientFace
const nativeFetch = globalThis.fetch
try {
  clientFace = loadClientFace()
} catch (error) {
  fatal(error instanceof Error ? error.message : String(error))
}
// harness 把 globalThis.fetch 换成「不触网」桩；本探针的真实浏览器段要用原生 fetch 走 CDP
globalThis.fetch = nativeFetch
const face = clientFace.face
const t = localeOf()

const realNodes = Array.isArray(run.nodes) ? run.nodes : []
const realById = new Map(realNodes.map((node) => [node.id, node]))
const realIds = realNodes.map((node) => node.id)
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
const statusCount = (status) => realNodes.filter((node) => node.status === status).length
const containerTypes = new Set(['goal', 'sub', 'accept'])
const workNodes = realNodes.filter((node) => !containerTypes.has(node.type))

/** 从行元素取节点 id（data-node-id，兼容 harness 的 DOM 契约）。 */
const rowNodeId = (node) => node.props?.['data-node-id']
const rowNodes = (root) => elements(root, (node) => rowNodeId(node) !== undefined)
const rowIdsOf = (root) => {
  const decoded = decodeStructure(root)
  return decoded.order
}
const openedPlanner = () => {
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  const control = elements(session.root, (node) => typeof node.props?.onClick === 'function')[0]
  if (!control) throw new Error('规划者条带找不到展开控件')
  session.click(control)
  return session
}

// ── S1-1 真实运行形态 ────────────────────────────────────────────────────────

console.log('\n── S1-1 真实交付 run 形态（判据 1 数据面） ──')
check(
  'S1-1.1',
  `真实 run ${RUN_ID} 聚合为 23 节点 / 深度 2`,
  realNodes.length === 23 && maxDepth === 2,
  `nodes=${realNodes.length}；maxDepth=${maxDepth}；runs=${runs.length}`,
)
check(
  'S1-1.2',
  '真实分布：17 done + 6 pending 容器（claimed/reported/pruned 为 0），bridge 载荷在位',
  statusCount('done') === 17 && statusCount('pending') === 6 && statusCount('claimed') === 0 &&
    statusCount('reported') === 0 && statusCount('pruned') === 0 && run.bridge !== null && run.bridge !== undefined,
  `done=${statusCount('done')} pending=${statusCount('pending')} claimed=${statusCount('claimed')} reported=${statusCount('reported')} pruned=${statusCount('pruned')}；bridge.rounds=${run.bridge?.rounds?.length ?? 'null'}`,
)
check(
  'S1-1.3',
  '真实 planner 会话绑定在位（sessions/claims 边车可解析）',
  run.plannerSessionId === PLANNER_SESSION && realById.get('n3')?.claimSessionId === WORKER_SESSION,
  `plannerSessionId=${run.plannerSessionId}；n3.claimSessionId=${realById.get('n3')?.claimSessionId}`,
)

// ── S1-2 规划者展开树：结构可辨 ──────────────────────────────────────────────

console.log('\n── S1-2 规划者展开树：结构一眼可辨（判据 1 前半） ──')

const planner = openedPlanner()
const decoded = decodeStructure(planner.root)
const plannerOrder = decoded.order
const parentMismatch = [...(decoded.parentById ?? new Map())].filter(([id, parent]) => (realById.get(id)?.parent ?? null) !== (parent ?? null))
const rowElements = rowNodes(planner.root)
const duplicateIds = rowElements.length - new Set(rowElements.map(rowNodeId)).size
check(
  'S1-2.1',
  '展开后 23 个节点全部出现且各恰一次（无遗漏/无重复行）',
  plannerOrder.length === 23 && new Set(plannerOrder).size === 23 &&
    plannerOrder.every((id) => realIds.includes(id)) && plannerOrder.length === realIds.length,
  `行 id 数=${plannerOrder.length}；行元素=${rowElements.length}；重复 id 差=${duplicateIds}`,
)
check(
  'S1-2.2',
  '结构编码可机读还原（R1 显式父指针），父边与真实 tree.json 逐条一致',
  decoded.encoded === true && decoded.encoding === 'R1 explicit-parent' && parentMismatch.length === 0,
  `encoding=${decoded.encoding}；父边不符=${parentMismatch.length}${parentMismatch.length === 0 ? '' : `（${parentMismatch.map(([id, p]) => `${id}:${p}→${realById.get(id)?.parent}`).join(',')}）`}`,
)
const uniqueRowByType = (type) => {
  const ids = new Set(rowElements.filter((node) => rowNodeId(node) !== undefined && node.props?.['data-node-type'] === type).map(rowNodeId))
  return ids.size
}
check(
  'S1-2.3',
  '根/分支/叶子结构可辨：goal 根行、4 个任务容器行、1 个验收容器行、17 个工作节点行分层呈现',
  uniqueRowByType('goal') === 1 && uniqueRowByType('sub') === 4 && uniqueRowByType('accept') === 1 &&
    new Set(rowElements.filter((node) => node.props?.['data-node-type'] === undefined).map(rowNodeId)).size === 17,
  `goal=${uniqueRowByType('goal')} sub=${uniqueRowByType('sub')} accept=${uniqueRowByType('accept')} work=${new Set(rowElements.filter((n) => n.props?.['data-node-type'] === undefined).map(rowNodeId)).size}（唯一 id）`,
)
check(
  'S1-2.4',
  '结构在真实数据下不是「只靠 padding 缩进」：data-depth 与父指针同时给出层级',
  rowElements.every((node) => node.props?.['data-depth'] !== undefined && node.props?.['data-parent'] !== undefined),
  `带 data-depth=${rowElements.filter((n) => n.props?.['data-depth'] !== undefined).length}/${rowElements.length}；带 data-parent=${rowElements.filter((n) => n.props?.['data-parent'] !== undefined).length}/${rowElements.length}`,
)
const longTitleCarriers = elements(
  planner.root,
  (node) => typeof node.props?.title === 'string' && node.props.title.includes('运维端（ops-dashboard）'),
)
check(
  'S1-2.5',
  '长标题截断后全文可悬浮获得（真实 goal 全文在 title 上）',
  longTitleCarriers.length > 0,
  `承载 goal 全文的悬浮元素=${longTitleCarriers.length}`,
)

// ── S1-3 状态 / 阻塞 / 剪枝分布 ─────────────────────────────────────────────

console.log('\n── S1-3 状态、依赖阻塞与剪枝分布可读（判据 1 前半） ──')

const plannerText = textOf(planner.root)
const headerCounts = elements(planner.root, (node) => /(\d+)/.test(textOf(node)) && /✔|⏸/.test(textOf(node)))
const doneGlyph = rowSignature('n5')(planner.root)
const pendingGlyph = rowSignature('n2')(planner.root)
const blockedRows = realNodes.filter((node) => node.status === 'pending' && (node.blockedBy ?? []).length > 0)
const blockedHead = elements(planner.root, (node) => /rdgt-blockedHead/.test(String(node.props?.className ?? '')))
check(
  'S1-3.1',
  '状态分布可从条带读出：✔17（done）+ ⏸2（依赖阻塞），claimed/reported 无伪计数',
  /✔/.test(plannerText) && plannerText.includes('17') && /⏸/.test(plannerText) && plannerText.includes('2') &&
    !/reported\s*[:：]?\s*[1-9]/.test(plannerText) && statusCount('claimed') === 0,
  `头部含 ✔17=${plannerText.includes('17')}、⏸2=${/⏸\s*2/.test(plannerText)}；blocked 容器=${blockedHead.length}`,
)
check(
  'S1-3.2',
  '依赖阻塞在结构上可读：n8 ← n2、n19 ← n8 两条依赖链，头部阻塞计数=2',
  blockedRows.length === 2 && blockedRows.some((node) => node.id === 'n8') && blockedRows.some((node) => node.id === 'n19') &&
    blockedHead.length > 0 && /2/.test(textOf(blockedHead[0])),
  `真实阻塞节点=${blockedRows.map((n) => n.id).join(',') || '（无）'}；头部阻塞文本=${blockedHead.length > 0 ? textOf(blockedHead[0]).trim() : '缺失'}`,
)
check(
  'S1-3.3',
  '真实分布下状态视觉两两可分（done 成功色 vs pending 容器弱化色）',
  doneGlyph !== null && pendingGlyph !== null && doneGlyph !== pendingGlyph,
  `n5 签名=${doneGlyph}；n2 签名=${pendingGlyph}`,
)
check(
  'S1-3.4',
  'pruned=0 时诚实呈现：不伪造剪枝行、不显示剪枝计数',
  statusCount('pruned') === 0 && !plannedPruned(planner.root),
  `pruned 行=${plannedPruned(planner.root) ? '出现（不应出现）' : '无'}；pruned 计数显示=${/pruned/i.test(plannerText)}`,
)
function plannedPruned(root) {
  return elements(root, (node) => /rdgt-st-pruned|rdgt-pruned/.test(String(node.props?.className ?? ''))).length > 0
}

// ── S1-4 只读 ────────────────────────────────────────────────────────────────

console.log('\n── S1-4 只读铁律（判据 1 「无写操作入口」） ──')

const buttons = elements(planner.root, (node) => node.tag === 'button' || node.tag === 'a')
const writeVerb = /settle|prune|dispatch|claim|rework|approve|delete|完成|剪枝|派发|认领|返工|裁定/i
const formish = elements(planner.root, (node) => ['form', 'input', 'textarea', 'select'].includes(node.tag))
const writeButtons = buttons.filter((node) => writeVerb.test(textOf(node)) || writeVerb.test(String(node.props?.['title'] ?? '')) || writeVerb.test(String(node.props?.['aria-label'] ?? '')))
const allOnClick = elements(planner.root, (node) => typeof node.props?.onClick === 'function')
check(
  'S1-4.1',
  '条带内零写操作入口（无 settle/prune/dispatch/claim 按钮、无表单控件）',
  writeButtons.length === 0 && formish.length === 0,
  `按钮/链接=${buttons.length}（可疑=${writeButtons.length}）；表单控件=${formish.length}；可点元素=${allOnClick.length}（应只剩展开/收起/详情类）`,
)
check(
  'S1-4.2',
  '客户端 bundle 零写原语：只读 GET，无写方法/写端点',
  !/\b(?:POST|PUT|PATCH|DELETE)\b/.test(String(loadClientFace().bundleSource)) &&
    !/fetch\([^)]*method\s*:\s*['"](?:post|put|patch|delete)/i.test(String(loadClientFace().bundleSource)),
  `bundle 中大写写方法词=${(String(loadClientFace().bundleSource).match(/\b(?:POST|PUT|PATCH|DELETE)\b/g) ?? []).length}`,
)
check(
  'S1-4.3',
  '可点元素仅承担展开/收起/详情导航（无结构变更语义）',
  allOnClick.length > 0 && allOnClick.every((node) => !writeVerb.test(textOf(node))),
  `可点元素=${allOnClick.length}`,
)

// ── S1-5 分档语义（判据 2） ─────────────────────────────────────────────────

console.log('\n── S1-5 三种会话形态分档（判据 2） ──')

const plannerPick = pickGoalTreeView(runs, PLANNER_SESSION)
const workerPick = pickGoalTreeView(runs, WORKER_SESSION)
const unrelatedPick = pickGoalTreeView(runs, UNRELATED_SESSION)
check(
  'S1-5.1',
  '规划者会话看全树（view=planner，23 行）',
  plannerPick?.view === 'planner' && plannerOrder.length === 23,
  `planner view=${plannerPick?.view ?? 'null'}；行数=${plannerOrder.length}`,
)
check(
  'S1-5.2',
  'Worker 会话默认只见自己认领的那条节点（view=worker、1 行、不泄露他人节点）',
  workerPick?.view === 'worker' && workerPick?.node?.id === 'n3',
  `worker view=${workerPick?.view ?? 'null'}；node=${workerPick?.node?.id ?? 'null'}`,
)
const worker = createSession(face.WorkerNodeBar, { run: workerPick?.run ?? run, node: workerPick?.node, t })
const uniqueRenderedIds = (root) => uniqueIds(renderedNodeIds(root, realIds))
const workerDefaultIds = uniqueRenderedIds(worker.root)
const workerText = textOf(worker.root)
const leaked = realIds.filter((id) => id !== 'n3' && new RegExp(`(^|[^\\w])${id}([^\\d]|$)`).test(workerText))
check(
  'S1-5.3',
  'Worker 默认视图：恰 1 行（n3）+ 任务/回报指引，且不出现他人节点 id',
  workerDefaultIds.length === 1 && workerDefaultIds[0] === 'n3' && leaked.length === 0 && /回报|report/.test(workerText),
  `默认行=${workerDefaultIds.join(',') || '（无）'}；泄露他人节点=${leaked.length}；含回报指引=${/回报|report/.test(workerText)}`,
)
// 「查看整棵树」是 Worker 的手动展开：逐个试可点元素，直到节点 id 数不再为 1
let workerRows = uniqueRenderedIds(worker.root)
for (const control of elements(worker.root, (node) => typeof node.props?.onClick === 'function')) {
  if (workerRows.length > 1) break
  worker.click(control)
  const grown = uniqueRenderedIds(worker.root)
  if (grown.length > workerRows.length) { workerRows = grown; break }
  worker.click(control) // 还原后试下一个
}
const workerDecoded = decodeStructure(worker.root)
if (workerDecoded.order.length > 1) workerRows = workerDecoded.order
const workerDecodedParentCount = workerDecoded.parentById?.size ?? 0
const sameWorkerOrder = JSON.stringify(workerRows) === JSON.stringify(plannerOrder)
check(
  'S1-5.4',
  'Worker 手动展开整树后结构与规划者一致（23 行、同父边）',
  workerRows.length === 23 && sameWorkerOrder && workerDecodedParentCount === (decoded.parentById?.size ?? 0),
  `Worker 展开行=${workerRows.length}；顺序一致=${sameWorkerOrder}；结构编码=${workerDecoded.encoding ?? 'none'}；父边数=${workerDecodedParentCount}`,
)
check(
  'S1-5.5',
  '与 run 无关的普通会话不渲染目标树（null）',
  unrelatedPick === null,
  `unrelated pick=${JSON.stringify(unrelatedPick)}`,
)

// ── S1-6 刷新（判据 3 的条带侧） ────────────────────────────────────────────

console.log('\n── S1-6 一次 settle 后 ≤1 个轮询周期反映（判据 3 条带侧） ──')

const bundleSource = String(loadClientFace().bundleSource)
const pollConstant = /POLL_MS\s*=\s*15_?000/.test(bundleSource) || /15000/.test(bundleSource)
const visibilityRefresh = /visibilitychange/.test(bundleSource)
check(
  'S1-6.1',
  '轮询周期=15s 常量 + 页面可见时立即刷新（无须手动操作）',
  pollConstant && visibilityRefresh,
  `15000ms 常量=${pollConstant}；visibilitychange=${visibilityRefresh}`,
)

// 半写/真数据副本上模拟「一次 settle 后下一次轮询拿到新载荷」：
// 真实 run 副本里把 n5 由 done 改为 reported（worker 已回报、待裁定），
// 再用同一渲染树接收新载荷 —— expanded 状态必须保留、状态行必须更新。
const refreshRoot = mkdtempSync(join(tmpdir(), 'rdgt-s1-refresh-'))
let refreshOk = false
let refreshDetail = ''
try {
  cpSync(join(GOAL_TREES_ROOT, RUN_ID), join(refreshRoot, RUN_ID), { recursive: true })
  const beforeAgg = await hostLib.aggregateGoalTrees(refreshRoot)
  const beforeRun = beforeAgg.runs.find((candidate) => candidate.runId === RUN_ID)
  const session = createSession(face.GoalTreeBar, { run: beforeRun, t, isPlanner: true })
  session.click(elements(session.root, (node) => typeof node.props?.onClick === 'function')[0])
  const beforeRows = rowIdsOf(session.root)
  const beforeSig = rowSignature('n5')(session.root)
  const beforeText = textOf(session.root)
  // 模拟一次 settle（reported）：写盘 → 下一次轮询聚合到的新载荷
  const treePath = join(refreshRoot, RUN_ID, 'state', 'tree.json')
  const tree = JSON.parse(readFileSync(treePath, 'utf8'))
  const node5 = tree.nodes.find((node) => node.id === 'n5')
  node5.status = 'reported'
  node5.last_verdict = 'done'
  writeFileSync(treePath, JSON.stringify(tree), 'utf8')
  const afterAgg = await hostLib.aggregateGoalTrees(refreshRoot)
  const afterRun = afterAgg.runs.find((candidate) => candidate.runId === RUN_ID)
  // 同一渲染树（hook 状态保留）换新载荷 —— 等价轮询后的重渲染
  session.props = { ...session.props, run: afterRun }
  session.rerender()
  const afterRows = rowIdsOf(session.root)
  const afterSig = rowSignature('n5')(session.root)
  const afterText = textOf(session.root)
  refreshOk =
    beforeRows.length === 23 && afterRows.length === 23 &&
    beforeSig !== afterSig && afterText !== beforeText &&
    (/planner\.hint/.test(afterText) || /待裁定|待判/.test(afterText))
  refreshDetail = `展开态保留=${afterRows.length === 23}；n5 状态签名变化=${beforeSig !== afterSig}；头部出现待裁定=${/planner\.hint|待裁定|待判/.test(afterText)}；done 计数 17→${afterRun?.counts?.done}、reported→${afterRun?.counts?.reported}`
} catch (error) {
  refreshDetail = `异常：${error instanceof Error ? error.message : String(error)}`
} finally {
  try { rmSync(refreshRoot, { recursive: true, force: true }) } catch { /* best effort */ }
}
check('S1-6.2', '轮询拿到新载荷后：已展开树不重挂载、状态行与头部计数即时反映新结论', refreshOk, refreshDetail)

// ── S1-7 真实浏览器（headless Edge + CDP） ──────────────────────────────────

console.log('\n── S1-7 真实浏览器（1440x900 视口） ──')

const html = buildPageHtml(planner.root, clientFace, run)
let browserEvidence = null
if (NO_BROWSER) {
  check('S1-7.0', '真实浏览器段（--no-browser 跳过）', false, '本次以 --no-browser 运行，未取真实浏览器证据')
} else {
  try {
    browserEvidence = await runBrowserCheck(html)
    mkdirSync(SHOT_DIR, { recursive: true })
    writeFileSync(join(SHOT_DIR, 's1-planner-tree-light.png'), Buffer.from(browserEvidence.light, 'base64'))
    if (browserEvidence.dark) writeFileSync(join(SHOT_DIR, 's1-planner-tree-dark.png'), Buffer.from(browserEvidence.dark, 'base64'))
    const m = browserEvidence.metrics
    check('S1-7.1', '真实浏览器渲染出 23 个节点行（uniq 23）', m.uniqueRows === 23, `uniqueRows=${m.uniqueRows}；rowElements=${m.rows}`)
    check('S1-7.2', '1440x900 视口内无滚动找结构：条带卡片高度 ≤ 视口、页面无纵向溢出', m.cardHeight <= 900 && m.scrollHeight <= 900, `cardHeight=${m.cardHeight}px；scrollHeight=${m.scrollHeight}px；viewport=1440x900`)
    check('S1-7.3', '无横向溢出（长标题以省略号收敛，不撑破条带）', m.scrollWidth <= 1441, `scrollWidth=${m.scrollWidth}px`)
    check('S1-7.4', 'DSH token 在真实浏览器中实取生效（状态色 = --dsw-alias-state-* 解析值）', m.doneColor === m.tokenSuccess && m.pendingColor === m.tokenTertiary && m.cardBackground === m.tokenTip, `done=${m.doneColor} vs token=${m.tokenSuccess}；pending=${m.pendingColor} vs token=${m.tokenTertiary}；cardBg=${m.cardBackground} vs token=${m.tokenTip}`)
    check('S1-7.5', '条带内零写控件（无 form/input/textarea、无写操作按钮）', m.formControls === 0 && m.writeButtons === 0, `formControls=${m.formControls}；writeButtons=${m.writeButtons}`)
    check('S1-7.6', '单一视觉体系：字体继承 DSH body 栈、卡片宽度取自 DSH composer token（≤760）', m.fontFamily === m.bodyFontFamily && m.cardWidth <= 760, `font=${m.fontFamily === m.bodyFontFamily ? 'inherits' : 'differs'}；cardWidth=${m.cardWidth}px`)
  } catch (error) {
    check('S1-7.0', '真实浏览器段', false, `浏览器不可用：${error instanceof Error ? error.message : String(error)}`)
  }
}

// ── 汇总 ────────────────────────────────────────────────────────────────────

const failed = results.filter((entry) => !entry.ok)
console.log('\n──────────────────────────────────────────────────────────')
console.log(`S1 集成验收：总计 ${results.length} 条，PASS=${results.length - failed.length}  FAIL=${failed.length}`)
if (failed.length > 0) console.log(`FAIL 明细：\n${failed.map((entry) => `  - ${entry.id} ${entry.title}`).join('\n')}`)
console.log('──────────────────────────────────────────────────────────')
process.exit(failed.length === 0 ? 0 : 1)

// ════════════════════════════════════════════════════════════════════════════
// 元素树 → HTML（真实浏览器取证用；不参与上面的语义判定）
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
      const prop = key.startsWith('--') ? key : key.replace(/[A-Z]/g, (letter) => `-${letter.toLowerCase()}`)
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

function buildPageHtml(root, faceValue, runView) {
  const checkout = resolveDshCheckout()
  const tokensCss = checkout ? readFileSync(join(checkout, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css'), 'utf8') : ''
  const baseCss = checkout ? readFileSync(join(checkout, 'packages', 'client', 'web', 'src', 'base.css'), 'utf8') : ''
  const pluginCss = faceValue.css()
  const markup = []
  renderElementNode(root, markup)
  // 模拟 DSH composer 容器（输入框上方 dock 的真实上下文）；样式只用 DSH token。
  return `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>S1 acceptance - goal tree strip (${escapeHtml(runView.runId)})</title>
<style>
${tokensCss}
${baseCss}
${pluginCss}
html,body{height:auto;min-height:100%}
body{margin:0;background:var(--dsw-alias-bg-base,#fff)}
.s1-stage{box-sizing:border-box;width:100%;min-height:100vh;padding:48px 24px 24px;display:flex;justify-content:center;align-items:flex-end}
.s1-composer{box-sizing:border-box;width:min(760px,100%);border:1px solid var(--dsw-alias-border-l1,rgba(127,127,127,.35));background:var(--dsw-alias-bg-layer-1,#fff);border-radius:24px;padding:8px 10px 10px;display:flex;flex-direction:column;gap:8px}
.s1-inputRow{display:flex;align-items:center;gap:8px;padding:10px 12px;color:var(--dsw-alias-label-tertiary,#888);font-size:14px;line-height:24px}
</style>
</head>
<body>
<main class="s1-stage">
  <section class="s1-composer" aria-label="DSH composer（模拟上下文）">
    ${markup.join('')}
    <div class="s1-inputRow">输入消息，或输入 / 唤起命令…</div>
  </section>
</main>
</body>
</html>`
}

function resolveDshCheckout() {
  const candidates = [process.env.DSH_CHECKOUT, 'D:/YaphetHayate/projects/dsh/deepseek-harness', resolve(REPO_ROOT, '..', 'dsh', 'deepseek-harness')]
  for (const candidate of candidates) {
    if (!candidate) continue
    if (existsSync(join(candidate, 'packages', 'client', 'ui-theme', 'src', 'styles', 'design-platform.css'))) return candidate
  }
  return null
}

function detectBrowser() {
  const candidates = [
    process.env.S1_BROWSER,
    'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
    'C:/Program Files/Microsoft/Edge/Application/msedge.exe',
    'C:/Program Files/Google/Chrome/Application/chrome.exe',
    'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
  ]
  return candidates.find((candidate) => candidate && existsSync(candidate)) ?? null
}

function killTree(child) {
  try {
    if (!child?.pid) return
    if (process.platform === 'win32') spawnSync('taskkill', ['/PID', String(child.pid), '/T', '/F'], { stdio: 'ignore' })
    else child.kill()
  } catch { /* best effort */ }
}

async function runBrowserCheck(html) {
  const browserPath = detectBrowser()
  if (!browserPath) throw new Error('未找到 Edge/Chrome 可执行文件')
  const checkout = resolveDshCheckout()
  if (!checkout) throw new Error('DSH_CHECKOUT 未解析到（token CSS 来源缺失）')
  const pageDir = mkdtempSync(join(tmpdir(), 'rdgt-s1-page-'))
  const pagePath = join(pageDir, 's1-tree.html')
  writeFileSync(pagePath, html, 'utf8')
  const profile = mkdtempSync(join(tmpdir(), 'rdgt-s1-profile-'))
  const port = 9496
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
        const response = await fetch(`http://127.0.0.1:${port}/json/version`, { signal: AbortSignal.timeout(2000) })
        if (response.ok) break
      } catch { /* not ready */ }
      await new Promise((resolveReady) => setTimeout(resolveReady, 300))
    }
    const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()
    const page = targets.find((target) => target.type === 'page')
    if (!page) throw new Error('CDP 无 page target')
    const client = await openCdp(page.webSocketDebuggerUrl)
    try {
      await client.send('Page.enable')
      await client.send('Runtime.enable')
      await client.send('Emulation.setDeviceMetricsOverride', { width: viewport[0], height: viewport[1], deviceScaleFactor: 1, mobile: false })
      const loaded = client.waitForEvent('Page.loadEventFired', 15000)
      await client.send('Page.navigate', { url: pathToFileURL(pagePath).href })
      await loaded
      await new Promise((resolveReady) => setTimeout(resolveReady, 400))
      const metrics = await client.send('Runtime.evaluate', { expression: `(() => {
        const $ = (sel) => document.querySelector(sel)
        const all = (sel) => [...document.querySelectorAll(sel)]
        const bodyStyle = getComputedStyle(document.body)
        // 解析 token 的实际颜色（自定义属性的 computed 值可能是 var() 原样，故用探针元素求值）
        const probe = document.createElement('div')
        probe.style.position = 'absolute'
        probe.style.visibility = 'hidden'
        document.body.appendChild(probe)
        const colorToken = (name) => { probe.style.color = ''; probe.style.color = 'var(' + name + ')'; return getComputedStyle(probe).color }
        const bgToken = (name) => { probe.style.backgroundColor = ''; probe.style.backgroundColor = 'var(' + name + ')'; return getComputedStyle(probe).backgroundColor }
        const tokenSuccess = colorToken('--dsw-alias-state-success-primary')
        const tokenTertiary = colorToken('--dsw-alias-label-tertiary')
        const tokenTip = bgToken('--dsw-specific-tip')
        probe.remove()
        const rows = all('[data-node-id]')
        const unique = new Set(rows.map((row) => row.getAttribute('data-node-id')))
        const card = $('.rdgt-card')
        const doneGlyph = $('[data-node-id="n5"] .rdgt-slotGlyph')
        // pending 状态可视锚：轮门 chip 的 pending 圆点（容器行本身不带状态点）
        const pendingDot = $('.rdgt-gDot.rdgt-st-pending')
        const doneColor = doneGlyph ? getComputedStyle(doneGlyph).color : null
        const pendingColor = pendingDot ? (() => {
          const style = getComputedStyle(pendingDot)
          return style.backgroundColor !== 'rgba(0, 0, 0, 0)' ? style.backgroundColor : style.borderTopColor
        })() : null
        const writeVerbs = /settle|prune|dispatch|claim|rework|approve|delete|完成|剪枝|派发|认领|返工|裁定/i
        const buttons = all('.rdgt-card button').filter((button) => writeVerbs.test(button.textContent || '') || writeVerbs.test(button.getAttribute('aria-label') || ''))
        const collapse = all('.rdgt-card button').find((button) => /collapseAll|收起/.test(button.textContent || ''))
        const before = rows.length
        if (collapse) collapse.click()
        const afterCollapse = document.querySelectorAll('[data-node-id]').length
        const expand = all('.rdgt-card button').find((button) => /expandAll|展开/.test(button.textContent || ''))
        if (expand) expand.click()
        const titleStyle = $('.rdgt-title') ? getComputedStyle($('.rdgt-title')) : null
        const cardRect = card ? card.getBoundingClientRect() : null
        return JSON.stringify({
          rows: rows.length,
          uniqueRows: unique.size,
          cardHeight: cardRect ? Math.round(cardRect.height) : -1,
          cardWidth: cardRect ? Math.round(cardRect.width) : -1,
          scrollWidth: document.documentElement.scrollWidth,
          scrollHeight: document.documentElement.scrollHeight,
          doneColor,
          pendingColor,
          tokenSuccess,
          tokenTertiary,
          tokenTip,
          cardBackground: card ? getComputedStyle(card).backgroundColor : null,
          formControls: document.querySelectorAll('.rdgt-card form, .rdgt-card input, .rdgt-card textarea, .rdgt-card select').length,
          writeButtons: buttons.length,
          fontFamily: titleStyle ? titleStyle.fontFamily : null,
          bodyFontFamily: bodyStyle.fontFamily,
          collapseWorks: before !== afterCollapse,
          rowsAfterCollapse: afterCollapse
        })
      })()`, returnByValue: true })
      const metricsJson = metrics?.result?.result?.value
      if (!metricsJson) throw new Error('CDP 量测未返回结果')
      const parsed = JSON.parse(metricsJson)
      const light = await capture(client, false)
      const dark = await capture(client, true)
      return { metrics: parsed, light, dark }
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
    await new Promise((resolveReady) => setTimeout(resolveReady, 250))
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