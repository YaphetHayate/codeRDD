#!/usr/bin/env node
/**
 * [整体验收] 独立探针 — 直接以真实 run 数据 + 插件宿主投影核验 overview#整体验收判据 1–3 的数据面与调用面。
 *
 * 与 n14 联调 harness 的关系：本探针不复用其断言代码，只复用被测的生产实现
 * （dsh/rdd-goal-tree/lib/*，即本次交付的构建产物），因此可作为「同一结论的第二个独立观测」。
 *
 * 只读：真实 `.rdd/goal-trees/<run>/` 全程不写；结束时输出前后指纹比对结果。
 *
 * 用法：node .rdd/tests/goal-tree/acceptance-overall-probe.mjs
 * 退出码：0 = 全部 PASS；1 = 存在 FAIL；2 = 运行错误（数据缺失/构建缺失）。
 */
import { createHash } from 'node:crypto'
import { readdirSync, readFileSync, statSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(HERE, '..', '..', '..')
/** 判据 1 指定的真实交付 run（23 节点 / 深度 2）。 */
const RUN_ID = 'deliver-2026-12-02-ops-dashboard-project-home'
/** 该 run 中一个已裁定节点（含 334 字结论原文、6 条引用、真实认领会话）。 */
const TARGET_NODE = 'n5'
/** 有剪枝节点的另一条真实 run（判据 1「哪些已剪枝」的观测样本）。 */
const PRUNED_RUN_ID = 'deliver-2026-11-26-openspec-one-way-sync'
const GOAL_ROOT = join(REPO_ROOT, '.rdd', 'goal-trees')
const RUN_DIR = join(GOAL_ROOT, RUN_ID)

const results = []
function check(id, title, ok, detail) {
  results.push({ id, title, ok: ok === true, detail: String(detail ?? '') })
  console.log(`${ok === true ? 'PASS' : 'FAIL'}\t${id}\t${title}\n\t\t${detail ?? ''}`)
}
function fatal(message) {
  console.error(`FATAL\t${message}`)
  process.exit(2)
}

/** Deterministic fingerprint of a directory tree (paths + sizes + content hash). */
function fingerprint(root) {
  const rows = []
  const walk = (dir, prefix) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name)
      const rel = `${prefix}${entry.name}`
      if (entry.isDirectory()) { walk(full, `${rel}/`); continue }
      const stat = statSync(full)
      const digest = createHash('sha256').update(readFileSync(full)).digest('hex').slice(0, 16)
      rows.push(`${rel}\t${String(stat.size)}\t${digest}`)
    }
  }
  walk(root, '')
  return createHash('sha256').update(rows.sort().join('\n')).digest('hex')
}

const before = fingerprint(RUN_DIR)

const hostLib = await import(pathToFileURL(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'goaltrees.js')).href)
const pickerLib = await import(pathToFileURL(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'client', 'view-picker.js')).href)
const clientBundle = readFileSync(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'client.js'), 'utf8')

const { runs } = await hostLib.aggregateGoalTrees(GOAL_ROOT, REPO_ROOT)
const run = runs.find(candidate => candidate.runId === RUN_ID)
if (run === undefined) fatal(`真实 run 未出现在宿主聚合结果：${RUN_ID}`)

// ── 判据 1 数据面：真实 run 规模 / 结构 / 状态分布 ─────────────────────────────
const depth = Math.max(...run.nodes.map(node => node.depth ?? 0))
check(
  'OA-01',
  '判据1 前提：真实 run 规模与深度（23 节点 / 深度 2）由宿主投影完整还原',
  run.nodes.length === 23 && depth === 2,
  `nodes=${run.nodes.length}；depth=${depth}；容器节点=${run.nodes.filter(node => ['goal', 'sub', 'accept'].includes(node.type)).length}`,
)
const statusCount = {}
for (const node of run.nodes) statusCount[node.status] = (statusCount[node.status] ?? 0) + 1
const statusLabels = ['st.pending', 'st.claimed', 'st.reported', 'st.done', 'st.pruned'].every(key => clientBundle.includes(key))
check(
  'OA-02',
  '判据1：树上状态可区分 —— 该 run 的真实状态分布被投影，五态标签齐备（完成/在跑/待裁定/待认领/已剪枝）',
  Object.keys(statusCount).every(status => ['pending', 'claimed', 'reported', 'done', 'pruned'].includes(status)) &&
    Object.keys(statusCount).length >= 2 && statusLabels,
  `真实分布=${JSON.stringify(statusCount)}；客户端五态标签齐备=${statusLabels}`,
)
const blocked = run.nodes.filter(node => (node.blockedBy ?? []).length > 0)
check(
  'OA-03',
  '判据1：被依赖阻塞的节点可从树上识别（blockedBy 进入投影 + 客户端“被依赖阻塞”标签）',
  blocked.length > 0 && clientBundle.includes('blocked'),
  `阻塞节点=${blocked.map(node => `${node.id}<-${(node.blockedBy ?? []).join('|')}`).join(' / ')}；标签在位=${clientBundle.includes('blocked')}`,
)
const prunedRun = runs.find(candidate => candidate.runId === PRUNED_RUN_ID)
const prunedNodes = prunedRun === undefined ? [] : prunedRun.nodes.filter(node => node.status === 'pruned')
check(
  'OA-04',
  '判据1：已剪枝节点诚实呈现（pruned 状态 + 剪枝理由字段 + 客户端“剪枝理由”文案）',
  prunedNodes.length > 0 && clientBundle.includes('剪枝理由') &&
    prunedNodes.every(node => typeof node.prunedReason === 'string' && node.prunedReason.length > 0),
  `样本 run=${PRUNED_RUN_ID}；pruned=${prunedNodes.map(node => `${node.id}:${node.prunedReason?.slice(0, 12) ?? '无理由'}`).join(' / ')}`,
)
const parentsClosed = run.nodes.every(node => node.parent === null || run.nodes.some(candidate => candidate.id === node.parent))
check(
  'OA-05',
  '判据1：父边闭合 —— 每条 parent 都指向本 run 内节点，结构可无歧义还原（不依赖深度缩进猜测）',
  parentsClosed,
  `节点=${run.nodes.length}；顶层节点=${run.nodes.filter(node => node.parent === null).length}；含 data-node-id/parent/depth 三键=${['data-node-id', 'data-parent', 'data-depth'].every(token => clientBundle.includes(token))}`,
)

// ── 判据 1 后半：点开已裁定节点 → 结论原文 / verdict / confidence / 回报 / 引用 / 会话 ──
const detail = await hostLib.buildNodeDetailView(REPO_ROOT, RUN_ID, TARGET_NODE)
if (detail === null) fatal(`真实节点详情投影为空：${RUN_ID}/${TARGET_NODE}`)
const ledgerRows = readFileSync(join(RUN_DIR, 'state', 'ledger.jsonl'), 'utf8').trim().split('\n').map(line => JSON.parse(line))
const treeNode = JSON.parse(readFileSync(join(RUN_DIR, 'state', 'tree.json'), 'utf8')).nodes.find(node => node.id === TARGET_NODE)
check(
  'OA-06',
  '判据1：已裁定节点的结论原文与 tree.json 逐字一致（334 字符，非截断/非摘要）',
  typeof treeNode.settled_note === 'string' && detail.settledNote === treeNode.settled_note && detail.settledNote.length >= 300,
  `结论字符=${detail.settledNote?.length ?? 0}；与 tree.json 一致=${detail.settledNote === treeNode.settled_note}`,
)
check(
  'OA-07',
  '判据1：verdict 与 confidence 取自该节点裁定（done / 0.95）',
  detail.verdict === 'done' && detail.confidence === 0.95,
  `verdict=${detail.verdict}；confidence=${detail.confidence}；tree.json last_verdict=${treeNode.last_verdict ?? '-'} / last_confidence=${treeNode.last_confidence}`,
)
const callbackRow = ledgerRows.filter(row => row.node_id === TARGET_NODE && row.callback !== undefined).at(-1)
const callbackVerification = callbackRow?.callback?.extras?.verification ?? ''
check(
  'OA-08',
  '判据1：最新回报 summary 与 verification 全文进入详情（与账本回调逐字一致）',
  callbackRow !== undefined && detail.latest?.summary === callbackRow.callback.summary && detail.latest?.verification === callbackVerification,
  `summary字符=${detail.latest?.summary?.length ?? 0}；verification字符=${detail.latest?.verification?.length ?? 0}；summary一致=${detail.latest?.summary === callbackRow?.callback?.summary}；verification一致=${detail.latest?.verification === callbackVerification}`,
)
const citations = detail.latest?.citations ?? []
const openable = citations.filter(citation => citation.exists === true).length
check(
  'OA-09',
  '判据1：引用文件存在性由宿主真实判读（存在可开 / 未产出显示不可点）',
  citations.length > 0 && openable > 0 && openable < citations.length,
  `引用=${citations.length}；可开=${openable}；未产出=${citations.length - openable}；绝对路径=${citations.filter(citation => typeof citation.abs === 'string' && citation.abs.length > 0).length}`,
)
const docLinks = [detail.docs?.requirement, ...(detail.docs?.designs ?? []), ...(detail.docs?.mockups ?? [])].filter(link => link !== null && link !== undefined)
check(
  'OA-10',
  '判据1：节点关联的需求/设计文档解析为可打开链接（archive 内真实文件存在）',
  docLinks.length > 0 && docLinks.every(link => link.exists === true && typeof link.abs === 'string'),
  `文档=${docLinks.map(link => `${link.rel}:${link.exists === true ? '存在' : '缺失'}`).join(' | ')}`,
)
const claim = JSON.parse(readFileSync(join(RUN_DIR, 'state', 'claims', `${TARGET_NODE}.json`), 'utf8'))
check(
  'OA-11',
  '判据1：跳转目标 = 该节点真实认领会话（与 claims sidecar 逐字一致）',
  detail.claimSessionId !== null && detail.claimSessionId === claim.dsh_session_id,
  `详情=${detail.claimSessionId}；claims=${claim.dsh_session_id}`,
)
const ledgerTrail = ledgerRows.filter(row => row.node_id === TARGET_NODE).map(row => `${row.callback === undefined ? 'audit' : 'report'}#${row.entry_id}`)
const historyTrail = (detail.history ?? []).map(row => `${row.kind}#${row.entryId}`)
check(
  'OA-12',
  '判据1：执行轨迹按真实账本时序回放（轨迹序列与 ledger 该节点记录逐项一致）',
  historyTrail.length === ledgerTrail.length && historyTrail.every((row, index) => row === ledgerTrail[index]),
  `轨迹=${historyTrail.join(' → ')}；账本=${ledgerTrail.join(' → ')}`,
)

// ── 判据 2：三档会话判定（真实 sidecar 会话 id vs 真实树） ────────────────────
const plannerSession = JSON.parse(readFileSync(join(RUN_DIR, 'state', 'planner.json'), 'utf8')).dsh_session_id
const pickerRuns = runs.map(candidate => ({
  runId: candidate.runId,
  plannerSessionId: candidate.plannerSessionId,
  nodes: candidate.nodes.map(node => ({ id: node.id, claimSessionId: node.claimSessionId })),
}))
const plannerView = pickerLib.pickGoalTreeView(pickerRuns, plannerSession)
const workerView = pickerLib.pickGoalTreeView(pickerRuns, claim.dsh_session_id)
const unrelatedView = pickerLib.pickGoalTreeView(pickerRuns, 'session-00000000-0000-4000-8000-000000000000')
check(
  'OA-13',
  '判据2：规划者会话 → 全树（planner 档，命中本 run）',
  plannerView?.view === 'planner' && plannerView.run.runId === RUN_ID,
  `view=${plannerView?.view}；run=${plannerView?.run?.runId ?? '-'}`,
)
check(
  'OA-14',
  '判据2：Worker 会话 → 默认只收敛到自己的节点（worker 档，不泄露全树为默认视图）',
  workerView?.view === 'worker' && workerView.node.id === TARGET_NODE,
  `view=${workerView?.view}；node=${workerView?.node?.id ?? '-'}`,
)
check(
  'OA-15',
  '判据2：无关会话 → 不渲染（该 run 有 planner sidecar 时严格 null；plain 降级只对无 sidecar 的首个 run 开放）',
  unrelatedView === null,
  `runs[0].plannerSessionId=${pickerRuns[0]?.plannerSessionId ?? 'null'}；无关会话判定=${unrelatedView === null ? 'null' : unrelatedView.view}`,
)
const workerExpandEntry = clientBundle.includes('查看整棵树')
check(
  'OA-16',
  '判据2：Worker 视图保留“查看整棵树”手动展开入口，且展开树与规划者共用同一节点行编码（data-node-id/parent/depth）',
  workerExpandEntry && ['data-node-id', 'data-parent', 'data-depth'].every(token => clientBundle.includes(token)),
  `展开入口文案=${workerExpandEntry}；行编码三键=${['data-node-id', 'data-parent', 'data-depth'].every(token => clientBundle.includes(token))}；同构明细由 INT-21..24 覆盖`,
)

// ── 判据 3：轮询周期与同轮刷新语义 ───────────────────────────────────────────
const pollTokens = (clientBundle.match(/15_?000/gu) ?? []).length
check(
  'OA-17',
  '判据3：15s 轮询周期常量在位，条带与浮窗各自注册（两份定时器）',
  pollTokens >= 2 && (clientBundle.match(/setInterval\(/gu) ?? []).length >= 2,
  `15s 常量出现=${pollTokens}；setInterval 次数=${(clientBundle.match(/setInterval\(/gu) ?? []).length}`,
)
check(
  'OA-18',
  '判据3：无手动刷新按钮（R14），刷新只由定时轮询 + visibilitychange 驱动',
  !/刷新按钮|refreshButton|manualRefresh/u.test(clientBundle) && clientBundle.includes('visibilitychange'),
  `含手动刷新控件=${/刷新按钮|refreshButton|manualRefresh/u.test(clientBundle)}；含 visibilitychange=${clientBundle.includes('visibilitychange')}`,
)

// ── 只读铁律：真实数据零改动 ─────────────────────────────────────────────────
const after = fingerprint(RUN_DIR)
check(
  'OA-19',
  '只读铁律：真实 run 目录（state/ledger/claims）核验前后逐字节指纹一致',
  before === after,
  `before=${before.slice(0, 16)}；after=${after.slice(0, 16)}`,
)
const detailValues = Object.values(detail)
check(
  'OA-20',
  '只读铁律：详情投影为纯数据（无函数/写原语/回调入口），只承载身份·裁定·回报·引用',
  detailValues.every(value => typeof value !== 'function'),
  `字段=${Object.keys(detail).join(',')}；函数值=${detailValues.filter(value => typeof value === 'function').length}`,
)

const failed = results.filter(result => !result.ok)
console.log(`\n[整体验收独立探针] 总计 ${results.length} 条：PASS=${results.length - failed.length}  FAIL=${failed.length}`)
if (failed.length > 0) console.log(`FAIL 明细：${failed.map(result => result.id).join(', ')}`)
process.exit(failed.length > 0 ? 1 : 0)