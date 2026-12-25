/**
 * rdd-goal-tree, browser half: the GoalTreeBar entry in the
 * `conversation.input.dock` strip (order 30, after todo/goal/queue). The bar is
 * a READ-ONLY surface over the host half's `/rdd-goal-tree/runs` endpoint: it
 * polls the session repository's goal-tree runs (15s + on visibility) and
 * renders the most relevant one — glyph, run id, state badge, round x/y, node
 * budget, status counts, and an expandable node list. No goal-tree write
 * primitive exists here; management stays on the Planner session's CLI.
 *
 * Session-scoped views (both joined from the engine's additive sidecars via
 * the host payload): a session whose id matches a node's claim sidecar gets
 * the WORKER view — its own node, its task, and the report next-step — with
 * the full tree collapsed behind a chevron; a session whose id matches a
 * run's planner sidecar (any run, not just the lead one) gets the full tree
 * plus a settle/prune action hint whenever nodes are reported. Everyone else
 * renders nothing — except when the lead run carries no planner sidecar
 * (legacy run / started outside dsh), where the plain full-tree strip stays
 * as the degradation. The order-sensitive gating lives in view-picker.ts
 * (pickGoalTreeView), asserted row by row in the smoke suite.
 *
 * Structured doc rows (node-doc-links): when the node's task text carries the
 * bridge template (delivery-bridge's New-NodeTaskText), the worker view
 * renders the goal sentence, the requirement doc, and the design docs as
 * dedicated rows; doc chips open the file through ctx.sidebarRight.openResource
 * with a file resource address (the same channel the chat view's own file
 * references use — the Sidebar's document tab claims the address), and a
 * not-yet-produced doc (design pending) renders disabled.
 * Every non-matching task keeps the legacy single-line rendering.
 *
 * UX sessions can also reach their designs from the header utilities while
 * the composer is occupied by a question. Both surfaces share the run feed.
 *
 * Loading, absent, and empty states render nothing at all (the GoalBar
 * posture). All framework imports are type-only except React (baseline module
 * table) — the bundle's runtime requires are `react` and `react/jsx-runtime`.
 */
import { useEffect, useRef, useState } from 'react'
import type { Context as ClientContext } from '@deepseek-ai/cordis'
import type { PropsLocale, PropsRuntime } from '@deepseek-ai/dsh-client-ui-slots'
// Type-only: pulls the ui-conversation SlotMap merge (the conversation.input.dock seat),
// the ui-renderer Context merge (ctx.slots), the ui-session standard-kit merge (useSessions
// over SessionListState), the sidebar-right Context merge (ctx.sidebarRight), and the
// locale plugin's Context merge (ctx.locale).
import type {} from '@deepseek-ai/dsh-client-ui-conversation/client'
import type {} from '@deepseek-ai/dsh-client-ui-renderer/client'
import type {} from '@deepseek-ai/dsh-client-ui-session/client'
import type {} from '@deepseek-ai/dsh-client-ui-sidebar-right/client'
import type { TabId } from '@deepseek-ai/dsh-client-ui-sidebar-right/client'
import type {} from '@deepseek-ai/dsh-client-ui-workspace/client'
import type {} from '@deepseek-ai/dsh-client-locale/client'
import { pickGoalTreeView } from './view-picker.js'
import { roleLabelOf } from './role-label.js'
import { SessionBadgeHover, SessionBadgeMark, SessionNodeMark } from './session-badges.js'
import { SessionGroups, GROUPS_CSS, type GroupProps } from './session-groups.js'
import { UxDesigns, designGroups, DesignMenu, DESIGN_CSS } from './designs.js'
import { DETAIL_CSS, NODE_DETAIL_KIND, nodeDetailAddress, nodeDetailRect, registerNodeDetailTab } from './node-detail.js'

// Test-facing surface of the detail float (node-detail-float): the address
// contract, the D18 rectangle math and the pure panel are exported from the
// plugin face so harnesses can pin them without reaching into the bundle's
// module graph.
export {
  NODE_DETAIL_FLOAT,
  NODE_DETAIL_KIND,
  NODE_DETAIL_TAB_ID,
  NodeDetailPanel,
  currentViewport,
  nodeDetailAddress,
  nodeDetailRect,
  nodeDetailTitle,
  parseNodeDetailAddress,
} from './node-detail.js'

// ── locale ────────────────────────────────────────────────────────────────────

const zh = {
  'groups.title': '需求分组',
  'groups.search': '搜索需求、角色或会话',
  'groups.empty': '没有匹配的需求组',
  'title': '目标树',
  'state.running': '运行中',
  'state.other': '已结案',
  'round': '轮次',
  'nodes': '节点',
  'expand': '展开节点',
  'collapse': '收起节点',
  'count.pending': '待认领',
  'count.claimed': '进行中',
  'count.reported': '待裁定',
  'count.done': '完成',
  'count.pruned': '已剪枝',
  'blocked': '被依赖阻塞',
  'mine': '我的节点',
  'mine.pending': '待认领',
  'mine.upstream': '等待上游返工',
  'mine.claimed': '执行中',
  'mine.reported': '已回报·待裁定',
  'mine.done': '已裁定完成',
  'mine.pruned': '已被剪枝',
  'task': '任务',
  'mine.goal': '目标',
  'mine.req': '需求文档',
  'mine.design': '设计文档',
  'mine.mockup': '视觉稿',
  'ux.title': '设计稿',
  'ux.close': '关闭设计稿',
  'dock.command': '回报命令',
  'dock.report': '节点回报',
  'dock.files': '文件',
  'dock.waiting': '等待上游返工',
  'dock.direct': '直交',
  'dock.delivered': '已回调',
  'dock.undelivered': '待回调',
  'ux.empty': '当前节点还没有可预览的设计稿',
  'ux.gallery': '方案对比',
  'ux.variant': '候选方案',
  'ux.prototype': '交互原型',
  'ux.branch': '分支预览',
  'ux.draft': '视觉稿',
  'ux.flow': '流程图',
  'ux.refs': '需求与附件',
  'docs.open': '点击打开',
  'docs.missing': '未产出',
  'task.reportNext': '完成后回报：goal-tree-leaf.cmd -Command report -RunId {run} -Worker {worker} -ClaimId <claim_id> -CallbackFile <callback.json>',
  'task.reportedHint': '已回报，等待规划者裁定（settle / prune / graft）',
  'planner.hint': '个节点已回报，等待你的裁定 → settle / prune',
  'fulltree': '查看整棵树',
  'fulltree.hide': '收起整棵树',
  'report.digest': '回报成果',
  'report.expand': '展开回报明细',
  'report.collapse': '收起回报明细',
  'report.verdict': '裁定',
  'report.confidence': '置信',
  'report.verified': '核验',
  'report.citations': '引用',
  'report.rework': '返工报告',
  'report.none': '（无摘要）',
  'lineage.withered': '枯萎',
  'lineage.active': '在役',
  'lineage.rotatedOut': '轮换出',
  'tree.empty': '暂无节点 · 目标拆解后显示任务与角色',
  'tree.collapseAll': '全部收起',
  'tree.expandAll': '全部展开',
  'tree.branchOff': '收起分支',
  'tree.branchOn': '展开分支',
  'tree.summary': '{total} 个节点 · 完成 {done} · 进行中 {active} · 待裁定 {reported} · 待认领 {pending} · 已剪枝 {pruned}',
  'tree.hidden': '已收起 {n} 个',
  'tree.children': '{n} 个子节点',
  'bridge.roundNote': '按前置关系分轮（拓扑层级，不冒充引擎轮次）；同轮任务可并行',
  'bridge.round': '第 {n} 轮',
  'bridge.roundAria': '第 {n} 轮 · 按前置关系分组',
  'bridge.stage.design': '设计',
  'bridge.stage.impl': '实现',
  'bridge.stage.verify': '验证',
  'bridge.stage.unknown': '阶段未知',
  'bridge.stage.none': '无节点',
  'bridge.taskDone': '{done}/{total} 完成',
  'bridge.taskNoSlot': '无工作槽',
  'bridge.prunedCount': '{n} 剪枝',
  'bridge.wait': '等待 {id} · {title}',
  'bridge.needDeps': '需全部前置放行：',
  'bridge.locate': '定位',
  'bridge.gate.integrate': '集成联调',
  'bridge.gate.accept': '集成验收',
  'bridge.gate.treeIntegrate': '全树集成联调',
  'bridge.gate.treeAccept': '整体验收',
  'bridge.gateAria': '{scope} · {kind} · {status}',
  'bridge.gateOpen': '查看{scope}·{kind}只读记录',
  'bridge.gatePanel': '{scope}·{kind}只读记录',
  'bridge.gateClose': '关闭记录',
  'bridge.gateStatus': '状态',
  'bridge.gateVerdict': '裁定',
  'bridge.gateNote': '记录',
  'bridge.gateLedger': '账本引用',
  'bridge.gateWaiting': '等待前置',
  'bridge.gateNoNote': '（无记录）',
  'bridge.gateWaitingNone': '（无）',
  'bridge.treeGates': '全树验收记录',
  'bridge.orphans': '直属目标 · 独立节点',
  'bridge.roundCollapse': '收起本轮',
  'bridge.roundExpand': '展开本轮',
  'bridge.roundSummary': '{tasks} 个任务 · 完成 {done} · 进行中 {active} · 等待 {waiting}',
  'bridge.taskAria': '任务 {id} · {title} · {done}/{total} 完成',
  'bridge.slotAria': '任务 {task} · {stage} · {role} · {status}',
  'bridge.unknownSlots': '阶段未知（不以角色名猜测）',
  'bridge.taskToggleOff': '收起任务明细',
  'bridge.taskToggleOn': '展开任务明细',
  'bridge.roundStatus': '{id} · {title}（{status}）',
  'st.pending': '待认领',
  'st.claimed': '进行中',
  'st.reported': '待裁定',
  'st.done': '完成',
  'st.pruned': '已剪枝',
  'st.planned': '计划中',
  'st.unknown': '暂无记录',
  'nd.title': '节点详情',
  'nd.run': 'run',
  'nd.session': '执行会话',
  'nd.noSession': '无认领会话，不提供跳转',
  'nd.currentSession': '当前会话',
  'nd.sessionEnded': '会话已结束或不在当前列表',
  'nd.openSession': '打开会话',
  'nd.unsettled': '尚未裁定',
  'nd.pruned': '已剪枝',
  'nd.noConfidence': '置信度未提供',
  'nd.confidence': '置信度',
  'nd.settledTitle': '裁定结论',
  'nd.settledMissing': '尚未裁定（宿主未提供结论原文）',
  'nd.pruneTitle': '剪枝理由',
  'nd.pruneMissing': '剪枝理由未记录',
  'nd.timeline': '执行轨迹',
  'nd.noHistory': '尚无回报（暂无账本记录）',
  'nd.noReportDetail': '该回报条目未携带回调明细（旧载荷）',
  'nd.verification': '核验结果',
  'nd.nextSuggestion': '下一步建议：',
  'nd.downgraded': '已降级',
  'nd.invalid': '无效',
  'nd.action.redo': '返工',
  'nd.action.reset': '重置',
  'nd.action.rotate': '换代',
  'nd.action.sweep': '清理',
  'nd.action.segment': '段',
  'nd.artifacts': '产出与引用',
  'nd.noArtifacts': '尚无产出引用（该节点还没有回报）',
  'nd.noTaskDocs': '宿主未提供任务文档',
  'nd.notFound': '节点不存在或已随 run 变化',
  'nd.hostUnsupported': '当前宿主不支持节点详情，请升级宿主或插件',
  'nd.loading': '正在获取…',
  'nd.updated': '{n} 秒前更新',
  'nd.autoRefresh': '每 15 秒自动刷新',
  'nd.readonly': '只读',
} as const

const en = {
  'groups.title': 'Requirement groups',
  'groups.search': 'Search requirements, roles or sessions',
  'groups.empty': 'No matching groups',
  'title': 'Goal tree',
  'state.running': 'running',
  'state.other': 'concluded',
  'round': 'round',
  'nodes': 'nodes',
  'expand': 'expand nodes',
  'collapse': 'collapse nodes',
  'count.pending': 'pending',
  'count.claimed': 'in flight',
  'count.reported': 'reported',
  'count.done': 'done',
  'count.pruned': 'pruned',
  'blocked': 'blocked by deps',
  'mine': 'my node',
  'mine.pending': 'waiting for claim',
  'mine.upstream': 'waiting for upstream rework',
  'mine.claimed': 'in flight',
  'mine.reported': 'reported · awaiting verdict',
  'mine.done': 'settled done',
  'mine.pruned': 'pruned',
  'task': 'task',
  'mine.goal': 'goal',
  'mine.req': 'requirement',
  'mine.design': 'design',
  'mine.mockup': 'mockups',
  'ux.title': 'Designs',
  'ux.close': 'Close designs',
  'dock.command': 'Report command',
  'dock.report': 'Report',
  'dock.files': 'Files',
  'dock.waiting': 'Awaiting rework',
  'dock.direct': 'Direct',
  'dock.delivered': 'Delivered',
  'dock.undelivered': 'Awaiting delivery',
  'ux.empty': 'No designs yet for this node',
  'ux.gallery': 'Compare',
  'ux.variant': 'Options',
  'ux.prototype': 'Prototype',
  'ux.branch': 'Branch preview',
  'ux.draft': 'Mockup',
  'ux.flow': 'Flow',
  'ux.refs': 'Requirement and notes',
  'docs.open': 'click to open',
  'docs.missing': 'not produced',
  'task.reportNext': 'when done, report: goal-tree-leaf.cmd -Command report -RunId {run} -Worker {worker} -ClaimId <claim_id> -CallbackFile <callback.json>',
  'task.reportedHint': 'reported — awaiting Planner verdict (settle / prune / graft)',
  'planner.hint': 'node(s) reported, awaiting your verdict → settle / prune',
  'fulltree': 'show full tree',
  'fulltree.hide': 'hide full tree',
  'report.digest': 'report outcome',
  'report.expand': 'expand report detail',
  'report.collapse': 'collapse report detail',
  'report.verdict': 'verdict',
  'report.confidence': 'confidence',
  'report.verified': 'verified',
  'report.citations': 'citations',
  'report.rework': 'rework reports',
  'report.none': '(no summary)',
  'lineage.withered': 'withered',
  'lineage.active': 'serving',
  'lineage.rotatedOut': 'rotated out',
  'tree.empty': 'no nodes yet · tasks and roles appear once the goal is decomposed',
  'tree.collapseAll': 'collapse all',
  'tree.expandAll': 'expand all',
  'tree.branchOff': 'collapse branch',
  'tree.branchOn': 'expand branch',
  'tree.summary': '{total} nodes · {done} done · {active} in flight · {reported} reported · {pending} pending · {pruned} pruned',
  'tree.hidden': '{n} hidden',
  'tree.children': '{n} child nodes',
  'bridge.roundNote': 'Grouped by task prerequisites (topological levels — not engine round numbers); same-round tasks may run in parallel',
  'bridge.round': 'round {n}',
  'bridge.roundAria': 'round {n} · grouped by prerequisites',
  'bridge.stage.design': 'design',
  'bridge.stage.impl': 'implement',
  'bridge.stage.verify': 'verify',
  'bridge.stage.unknown': 'stage unknown',
  'bridge.stage.none': 'no node',
  'bridge.taskDone': '{done}/{total} done',
  'bridge.taskNoSlot': 'no work slots',
  'bridge.prunedCount': '{n} pruned',
  'bridge.wait': 'waiting {id} · {title}',
  'bridge.needDeps': 'needs every prerequisite released: ',
  'bridge.locate': 'locate',
  'bridge.gate.integrate': 'integration',
  'bridge.gate.accept': 'acceptance',
  'bridge.gate.treeIntegrate': 'tree integration',
  'bridge.gate.treeAccept': 'overall acceptance',
  'bridge.gateAria': '{scope} · {kind} · {status}',
  'bridge.gateOpen': 'open the read-only {scope} · {kind} record',
  'bridge.gatePanel': '{scope} · {kind} read-only record',
  'bridge.gateClose': 'close record',
  'bridge.gateStatus': 'status',
  'bridge.gateVerdict': 'verdict',
  'bridge.gateNote': 'record',
  'bridge.gateLedger': 'ledger refs',
  'bridge.gateWaiting': 'waiting on',
  'bridge.gateNoNote': '(no record)',
  'bridge.gateWaitingNone': '(none)',
  'bridge.treeGates': 'whole-tree acceptance records',
  'bridge.orphans': 'direct goal · standalone nodes',
  'bridge.roundCollapse': 'collapse this round',
  'bridge.roundExpand': 'expand this round',
  'bridge.roundSummary': '{tasks} tasks · {done} done · {active} in flight · {waiting} waiting',
  'bridge.taskAria': 'task {id} · {title} · {done}/{total} done',
  'bridge.slotAria': 'task {task} · {stage} · {role} · {status}',
  'bridge.unknownSlots': 'stage unknown (never guessed from the role name)',
  'bridge.taskToggleOff': 'collapse task detail',
  'bridge.taskToggleOn': 'expand task detail',
  'bridge.roundStatus': '{id} · {title} ({status})',
  'st.pending': 'pending',
  'st.claimed': 'in flight',
  'st.reported': 'reported',
  'st.done': 'done',
  'st.pruned': 'pruned',
  'st.planned': 'planned',
  'st.unknown': 'no record',
  'nd.title': 'node detail',
  'nd.run': 'run',
  'nd.session': 'claiming session',
  'nd.noSession': 'no claiming session — no jump offered',
  'nd.currentSession': 'this session',
  'nd.sessionEnded': 'session ended or not in the current list',
  'nd.openSession': 'open session',
  'nd.unsettled': 'not settled yet',
  'nd.pruned': 'pruned',
  'nd.noConfidence': 'confidence not provided',
  'nd.confidence': 'confidence',
  'nd.settledTitle': 'settled verdict',
  'nd.settledMissing': 'not settled yet (the host provided no verdict text)',
  'nd.pruneTitle': 'prune reason',
  'nd.pruneMissing': 'prune reason not recorded',
  'nd.timeline': 'execution trail',
  'nd.noHistory': 'no report yet (no ledger records)',
  'nd.noReportDetail': 'this ledger entry carries no callback detail (legacy payload)',
  'nd.verification': 'verification',
  'nd.nextSuggestion': 'next suggestion: ',
  'nd.downgraded': 'downgraded',
  'nd.invalid': 'invalid',
  'nd.action.redo': 'rework',
  'nd.action.reset': 'reset',
  'nd.action.rotate': 'rotate',
  'nd.action.sweep': 'sweep',
  'nd.action.segment': 'segment',
  'nd.artifacts': 'outputs and references',
  'nd.noArtifacts': 'no artifact references yet (this node has no report)',
  'nd.noTaskDocs': 'the host provided no task documents',
  'nd.notFound': 'node does not exist or changed with the run',
  'nd.hostUnsupported': 'this host does not support node detail — upgrade the host or the plugin',
  'nd.loading': 'loading…',
  'nd.updated': 'updated {n}s ago',
  'nd.autoRefresh': 'auto-refresh every 15s',
  'nd.readonly': 'read-only',
} as const

export type GoalTreeKey = keyof typeof zh

declare module '@deepseek-ai/dsh-client-ui-slots' {
  interface LocaleNamespaceMap {
    /** The goal-tree strip's copy. */
    rddGoalTree: GoalTreeKey
  }
}

/** Dictionary namespace owned by this plugin. */
const NS = 'rddGoalTree'

// ── wire view (mirrors the host half's aggregateGoalTrees output) ────────────

type DocLinkView = import('./node-detail.js').NodeDocLink

interface NodeDocsView {
  goal: string
  stage: string
  duty: string | null
  requirement: DocLinkView | null
  designs: DocLinkView[]
  mockups: DocLinkView[]
}

interface GoalTreeNodeView {
  id: string
  parent: string | null
  title: string
  /**
   * Heavy fields (task/docs/verdict/confidence) are ABSENT on slim runs
   * (plugin-perf L3): the default /runs payload omits them for runs without
   * a live claim session — optional here, every render site null-tolerates.
   */
  task?: string | null
  /** Structured goal/doc slots when the task carries the bridge template. */
  docs?: NodeDocsView | null
  /** Engine node type: 'goal' = original-requirement root (rendered with the ◎ glyph). */
  type: string | null
  status: string
  claimedBy: string | null
  verdict?: string | null
  confidence?: number | null
  claimSessionId: string | null
  blockedBy: string[]
  /**
   * Wake-model fields (goal-tree-wake-model): segment usage badge [k/K].
   * Optional like the heavy fields above: a plugin tarball re-added while
   * the dsh process is still running serves the NEW client bundle from disk
   * against the OLD in-memory host half, whose wire predates these fields —
   * absent must degrade to "no badge", never "[undefined/undefined]·undefined".
   */
  wakeCount?: number
  wakeMax?: number | null
  /**
   * Wake-rotation two-tier fields (goal-tree-wake-model §4.2 v2): the node's
   * current session generation (segment; 1/absent on legacy runs) and the
   * cross-segment monotonic total. Optional like the wake fields above — an
   * old host half serves neither, and the render degrades to no segment mark.
   */
  segment?: number
  wakeTotal?: number | null
  /** Honest segment lineage: past generations render withered (枯萎). */
  lineage?: SegmentRowView[] | null
  /** The node's latest accepted report digest; detail payloads only. */
  report?: ReportDigestView | null
  /**
   * Node-detail-float projections (detail payloads only, additive): the settled
   * verdict TEXT in full, the prune reason, the engine note and the lifecycle
   * timestamps. Absent on slim runs / old hosts → the detail float falls back
   * to its empty states, never `undefined`.
   */
  settledNote?: string | null
  prunedReason?: string | null
  note?: string | null
  claimedAt?: string | null
  reportedAt?: string | null
  settledAt?: string | null
  prunedAt?: string | null
  duty?: string | null
  /**
   * The node's declared role (engine tree.json `role`, e.g. 'UX' / 'CTO').
   * Optional like the fields above — an old host half's wire predates it — and
   * the display falls back duty → role (role-label fallback), so a manually
   * grafted node without a duty still shows its real role instead of `?`.
   */
  role?: string | null
  depth: number
}

/** One segment-generation row (withered rendering of rotated-out segments). */
interface SegmentRowView {
  segment: number
  active: boolean
  note: string | null
}

/** The click-expandable digest of the node's latest worker report. */
interface ReportDigestView {
  entryId: string
  worker: string | null
  verdict: string | null
  confidence: number | null
  summary: string | null
  verification: string | null
  fullReport: DocLinkView | null
  citations: DocLinkView[]
  reworkReports: DocLinkView[]
}

/** One task card's stage columns (node ids; the client joins run.nodes). */
interface GoalTreeBridgeTaskView {
  taskId: number
  title: string
  phase: string | null
  depTaskIds: number[]
  unmetDepTaskIds: number[]
  containerId: string | null
  stageNodeIds: {
    DESIGN: string[]
    IMPL: string[]
    VERIFY: string[]
    UNKNOWN: string[]
  }
  workNodeIds: string[]
  doneCount: number
  prunedCount: number
  blockedNodeIds: string[]
}

/** One round/tree acceptance record (read-only pointer, never fabricated). */
interface GoalTreeBridgeGateView {
  key: string
  scope: 'round' | 'tree'
  kind: 'integrate' | 'accept'
  nodeId: string | null
  status: string
  verdict: string | null
  settledNote: string | null
  ledgerRefs: string[]
  waitingOnTaskIds: number[]
  note: string | null
}

interface GoalTreeBridgeRoundView {
  round: number
  stageId: string | null
  taskIds: number[]
  tasks: GoalTreeBridgeTaskView[]
  gates: GoalTreeBridgeGateView[]
}

interface GoalTreeBridgeView {
  rounds: GoalTreeBridgeRoundView[]
  orphanNodeIds: string[]
  gates: GoalTreeBridgeGateView[]
  treeContainerId: string | null
}

interface GoalTreeRunView {
  waiting?: string[]
  direct?: { id: string; role: string; kind: string; status: string; session: string; result: string; artifact: string; delivered?: boolean }[]
  runId: string
  state: string
  goal: string
  outcome: string | null
  createdAt: string | null
  updatedAt: string | null
  maxRounds: number
  maxNodes: number
  roundsUsed: number
  openRound: number | null
  counts: { pending: number; claimed: number; reported: number; done: number; pruned: number }
  nodes: GoalTreeNodeView[]
  plannerSessionId: string | null
  /** Read-only bridge aggregation; absent on non-bridge runs (degradation path). */
  bridge?: GoalTreeBridgeView | null
  /**
   * false = this run's nodes are slim (plugin-perf L3); absent on old-host
   * payloads (treated as slim, and the detail backfill degrades safely).
   */
  detail?: boolean
}

// ── polling hook ──────────────────────────────────────────────────────────────

const POLL_MS = 15_000

// One in-flight request and one timer per feed, even with several sessions
// sharing a repository. Discard a feed as soon as the last surface unmounts.
type RunListener = (value: GoalTreeRunView[]) => void
interface RunFeed {
  listeners: Set<RunListener>
  value?: GoalTreeRunView[]
  load: () => void
  dispose: () => void
}
const runFeeds = new Map<string, RunFeed>()

function startRunFeed(url: string, poll: boolean): RunFeed {
  let busy = false
  const load = async (): Promise<void> => {
    if (busy) return
    busy = true
    try {
      const res = await fetch(url)
      if (!res.ok) return
      const json = await res.json() as { runs?: GoalTreeRunView[] }
      if (Array.isArray(json.runs)) {
        feed.value = json.runs
        for (const listener of feed.listeners) listener(json.runs)
      }
    } catch {
      // Keep this feed's last good snapshot during transient transport errors.
    } finally {
      busy = false
    }
  }
  const timer = poll ? setInterval(load, POLL_MS) : undefined
  const onVisible = (): void => { if (!document.hidden) void load() }
  if (poll) document.addEventListener('visibilitychange', onVisible)
  const feed: RunFeed = {
    listeners: new Set(), load,
    dispose() {
      clearInterval(timer)
      document.removeEventListener('visibilitychange', onVisible)
      runFeeds.delete(url)
    },
  }
  runFeeds.set(url, feed)
  void load()
  return feed
}

function useRunFeed(url: string | undefined, poll = true): GoalTreeRunView[] | undefined {
  const [snapshot, setSnapshot] = useState<{ url: string; runs: GoalTreeRunView[] }>()
  useEffect(() => {
    if (!url) return
    const feed = runFeeds.get(url) ?? startRunFeed(url, poll)
    const receive: RunListener = runs => setSnapshot({ url, runs })
    feed.listeners.add(receive)
    if (feed.value) receive(feed.value)
    return () => {
      feed.listeners.delete(receive)
      if (!feed.listeners.size) feed.dispose()
    }
  }, [url, poll])
  return snapshot?.url === url ? snapshot?.runs : undefined
}

function usePickedRun(cwd: string | undefined, sessionId: string) {
  const url = cwd ? '/rdd-goal-tree/runs?cwd=' + encodeURIComponent(cwd) : undefined
  const runs = useRunFeed(url)
  const picked = runs && pickGoalTreeView(runs, sessionId)
  const extra = url && picked && picked.run.detail === false
    ? url + '&run=' + encodeURIComponent(picked.run.runId) : undefined
  const detail = useRunFeed(extra, picked?.view === 'worker')?.[0]
  if (!picked) return undefined
  const run = detail && detail.runId === picked.run.runId ? enrichWithDetail(picked.run, detail) : picked.run
  const node = picked.view === 'worker' ? run.nodes.find(n => n.id === picked.node.id) : undefined
  const refresh = (): void => {
    if (url) runFeeds.get(url)?.load()
    if (extra) runFeeds.get(extra)?.load()
  }
  return { run, node, view: picked.view, refresh }
}

/**
 * Merge a detail backfill into the freshest slim snapshot (plugin-perf L3):
 * run-level scalars and per-node census fields (status!) stay from the
 * poll; only the heavy fields (task text, doc rows) come from the detail
 * fetch, matched by node id — a node that appeared after the detail fetch
 * keeps its slim rendering.
 */
function enrichWithDetail(slim: GoalTreeRunView, full: GoalTreeRunView): GoalTreeRunView {
  return {
    ...slim,
    bridge: full.bridge ?? slim.bridge,
    nodes: slim.nodes.map(node => {
      const detailed = full.nodes.find(candidate => candidate.id === node.id)
      return detailed === undefined ? node : { ...node, task: detailed.task, docs: detailed.docs }
    }),
  }
}

// ── strip ─────────────────────────────────────────────────────────────────────

/** Stage/status tone vocabulary shared by the rail and the node status dots. */
type StageTone = 'done' | 'run' | 'hold' | 'idle' | 'cut' | 'none'

/**
 * Node status → the accepted final.html dot (`.sd-*`, 6px): done = solid
 * circle (success), run = solid business circle, hold = 45° warning square,
 * idle = hollow ring, cut = hollow diamond. The old character glyphs
 * (○◐◆✔✕) are retired by the user's F-2 finding; the dot shape + colour pair
 * keeps all five states distinguishable, and every row keeps a readable
 * status name for screen readers (`rdgt-srOnly`), so meaning never rests on
 * colour alone.
 */
const STATUS_VISUAL: Record<string, { tone: StageTone; className: string }> = {
  pending: { tone: 'idle', className: 'rdgt-st-pending' },
  claimed: { tone: 'run', className: 'rdgt-st-claimed' },
  reported: { tone: 'hold', className: 'rdgt-st-reported' },
  done: { tone: 'done', className: 'rdgt-st-done' },
  pruned: { tone: 'cut', className: 'rdgt-st-pruned' },
}

const CSS = `
.rdgt-dock{
  --dock-ink:var(--dsw-alias-label-primary,CanvasText);
  --dock-sub:var(--dsw-alias-label-secondary,#717785);
  --dock-muted:var(--dsw-alias-label-tertiary,#888);
  --dock-line:var(--dsw-alias-border-l2,#8883);
  --dock-link:var(--dsw-alias-link,#4868b2);
  --dock-tint:color-mix(in srgb,var(--dock-link) 9%,transparent);
  box-sizing:border-box;width:calc(100% - 2*var(--dsh-composer-side-clearance,0px));margin:0 auto;
}
.rdgt-card{
  box-sizing:border-box;width:100%;max-width:var(--dsh-composer-card-max-width,760px);
  border:1px solid var(--dock-line);background:var(--dsw-specific-tip,#8881);color:var(--dock-ink);
  border-radius:12px;margin:0 auto;padding:6px 8px 6px 12px;container:rdgt-dock / inline-size;
  display:flex;flex-direction:column;max-height:max(260px,calc(100vh - 200px));min-height:0;overflow:hidden;
}
.rdgt-head,.rdgt-toolbar,.rdgt-actions,.rdgt-context,.rdgt-headLine,.rdgt-headInfo,.rdgt-counts,.rdgt-quickFiles{
  display:flex;align-items:center;gap:9px;min-width:0;white-space:nowrap;line-height:20px;font-size:12px;
}
.rdgt-toolbar,.rdgt-context{flex:none}
.rdgt-head,.rdgt-action,.rdgt-quickFile{
  cursor:pointer;box-sizing:border-box;font-family:inherit;background:none;border:none;
  color:inherit;text-align:left;margin:0;padding:0;border-radius:7px;
}
.rdgt-head{flex:1;height:28px;font-size:13px}
.rdgt-head svg,.rdgt-action svg,.rdgt-quickFile svg{flex:none}
.rdgt-title{display:inline-flex;align-items:center;gap:5px;color:var(--dock-link);font-weight:600;font-size:12px}
.rdgt-goal,.rdgt-brief,.rdgt-owner,.rdgt-run,.rdgt-quickFile>span{min-width:0;overflow:hidden;text-overflow:ellipsis}
.rdgt-goal{font-weight:600;font-size:13px}
.rdgt-head:hover .rdgt-goal{color:var(--dock-link)}
.rdgt-badge{display:inline-flex;align-items:center;gap:5px;font-size:12px;color:var(--dock-sub);margin-right:auto}
.rdgt-badge::before{content:"";height:6px;width:6px;background:var(--rdgt-dot,currentColor);border-radius:50%}
.rdgt-badge[data-running='1'],.rdgt-badge[data-mine='1']{--rdgt-dot:var(--dsw-alias-state-business-primary,#4c8dff)}
.rdgt-badge[data-mine='2']{--rdgt-dot:var(--dsw-alias-state-warning-primary,#e0a23a)}
.rdgt-badge[data-mine='3']{--rdgt-dot:var(--dsw-alias-state-success-primary,#3fb96f)}
.rdgt-owner,.rdgt-roundInfo,.rdgt-headInfo{color:var(--dock-muted);font-size:12px;font-variant-numeric:tabular-nums}
.rdgt-owner{max-width:17%}
.rdgt-roundInfo{padding-right:4px}
.rdgt-run{font:12px/18px ui-monospace,Consolas,monospace;color:var(--dock-muted)}
.rdgt-toolbar .rdgt-run{flex:none;max-width:16%}
.rdgt-actions{gap:5px;flex:none}
.rdgt-action,.rdgt-quickFile{
  display:inline-flex;align-items:center;justify-content:center;gap:5px;height:27px;
  padding:0 8px;line-height:18px;font-size:12px;font-weight:500;color:var(--dock-sub);
}
.rdgt-action{
  flex:none;background:var(--dsw-alias-bg-layer-2,Canvas);border:1px solid var(--dock-line);
  box-shadow:0 1px 2px color-mix(in srgb,var(--dock-line) 30%,transparent);
}
.rdgt-action svg:last-child{width:12px;color:var(--dock-muted)}
.rdgt-action:hover,.rdgt-planHead:hover .rdgt-action{border-color:color-mix(in srgb,var(--dock-link) 40%,transparent);color:var(--dock-link)}
.rdgt-action[aria-expanded=true],.rdgt-planHead[aria-expanded=true] .rdgt-action{
  background:var(--dock-tint);border-color:color-mix(in srgb,var(--dock-link) 25%,transparent);color:var(--dock-link);box-shadow:none;
}
.rdgt-action[aria-expanded=true] svg:last-child,.rdgt-planHead[aria-expanded=true] .rdgt-action svg:last-child{transform:rotate(180deg);color:inherit}
.rdgt-head:focus-visible,.rdgt-action:focus-visible,.rdgt-quickFile:focus-visible,.rdgt-doc:focus-visible{outline:2px solid var(--dock-link);outline-offset:1px}
.rdgt-context{height:24px;margin-top:3px;gap:8px;color:var(--dock-sub)}
.rdgt-brief{flex:1;line-height:20px}
.rdgt-brief>span{color:var(--dock-muted);margin-right:7px}
.rdgt-quickFiles{gap:4px;max-width:59%}
.rdgt-progress{display:inline-flex;align-items:center;gap:6px;font-size:12px;color:var(--dock-sub);font-variant-numeric:tabular-nums}
.rdgt-progress>span{width:64px;height:5px;border-radius:4px;overflow:hidden;background:var(--dock-line)}
.rdgt-progress i{display:block;height:100%;background:var(--dock-link);border-radius:inherit}
.rdgt-quickFile{min-width:0;height:23px;padding:0 6px;font-weight:400}
.rdgt-quickFile[data-kind=gallery]{flex:none;background:var(--dock-tint);color:var(--dock-link)}
.rdgt-quickFile[data-kind=variant]>span:first-child,.rdgt-action b{
  flex:none;min-width:16px;border-radius:4px;background:var(--dsw-alias-bg-layer-2,Canvas);
  font:500 11px/16px ui-monospace,Consolas,monospace;text-align:center;
}
.rdgt-quickFile:enabled:hover,.rdgt-action[data-panel=files]:hover{background:var(--dock-tint);color:var(--dock-link)}
.rdgt-quickFile:disabled{color:var(--dock-muted);cursor:default}
.rdgt-action[data-panel=files]{height:23px;box-shadow:none}
.rdgt-action[data-panel=files]:not([aria-expanded=true]){background:none;border-color:transparent}
.rdgt-planHead{flex:none;width:100%}
.rdgt-headLine{flex:1}
.rdgt-headInfo .rdgt-run{max-width:20cqi}
.rdgt-project{max-width:32%;overflow:hidden;text-overflow:ellipsis;font-size:12px;color:var(--dock-muted)}
.rdgt-head .rdgt-title{max-width:18%;overflow:hidden;flex:none}
.rdgt-counts>span{display:inline-flex;align-items:center;gap:4px;font-variant-numeric:tabular-nums}
.rdgt-counts>span::before{content:"";width:6px;height:6px;border-radius:50%;background:var(--rdgt-status,var(--dock-muted))}
.rdgt-counts .rdgt-st-reported::before{border-radius:1px;transform:rotate(45deg)}
.rdgt-counts .rdgt-st-pending::before{background:none;box-shadow:inset 0 0 0 1px var(--dock-muted)}
.rdgt-counts .rdgt-blockedHead::before{background:var(--dsw-alias-state-error-primary,#c53b40)}
@container rdgt-dock (max-width:1020px){
  .rdgt-counts .rdgt-countLabel,.rdgt-progress,.rdgt-quickFile:nth-child(n+4){display:none}
}
@container rdgt-dock (max-width:830px){
  .rdgt-project{display:none}
}
.rdgt-counts{gap:8px;color:var(--dock-sub)}
.rdgt-counts:empty{display:none}
@container rdgt-dock (max-width:790px){
  .rdgt-headInfo .rdgt-run{display:none}
  .rdgt-headInfo{gap:6px}
}
@container rdgt-dock (max-width:625px){
  .rdgt-owner,.rdgt-roundInfo,.rdgt-actions svg:last-child{display:none}
  .rdgt-planHead{height:auto;display:grid;grid-template-columns:minmax(0,1fr) auto;gap:2px 6px}
  .rdgt-planHead>.rdgt-action{grid-column:2;grid-row:1/3}
  .rdgt-headInfo{gap:10px;font-size:11px}
  .rdgt-headInfo .rdgt-counts{font-size:11px;gap:4px}
  .rdgt-quickFile:nth-child(n+3){display:none}
  .rdgt-quickFiles{max-width:52%}
}
@container rdgt-dock (max-width:465px){
  .rdgt-toolbar,.rdgt-head,.rdgt-headLine,.rdgt-context{gap:6px}
  .rdgt-action>span,.rdgt-title svg{display:none}
  .rdgt-action{padding:0 6px}
  .rdgt-context:has(.rdgt-quickFiles) .rdgt-brief{display:none}
  .rdgt-quickFiles{max-width:none;flex:1}
  .rdgt-quickFile:nth-child(3){display:inline-flex}
  .rdgt-headInfo{grid-column:1/-1;gap:5px}
  .rdgt-planHead>.rdgt-action{grid-row:1}
  .rdgt-planHead>.rdgt-action svg:last-child{display:none}
  .rdgt-head .rdgt-title{max-width:22%}
}
@container rdgt-dock (max-width:335px){
  .rdgt-quickFile:nth-child(n+2){display:none}
  .rdgt-headInfo{flex-wrap:wrap;gap:0 6px}
  .rdgt-toolbar .rdgt-badge{width:6px;overflow:hidden;flex:none}
  .rdgt-badge::before{flex:none}
}
.rdgt-body{margin:1px 0 2px;padding:0 2px;display:flex;flex-direction:column;gap:1px;flex:0 1 auto;min-height:0;overflow-y:auto;overscroll-behavior:contain}
.rdgt-row{display:flex;align-items:baseline;gap:2px 8px;min-width:0}
.rdgt-rowWrap{flex-wrap:wrap}
.rdgt-rowLabel{color:var(--dsw-alias-label-tertiary,#888);flex:none;font-size:11px;line-height:19px}
.rdgt-rowText{color:var(--dsw-alias-label-primary,#ddd);font-size:12px;line-height:19px;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rdgt-doc{flex:0 1 auto;min-width:0;max-width:min(300px,100%);overflow:hidden;text-overflow:ellipsis;white-space:nowrap;background:none;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.4));border-radius:6px;color:var(--dsw-alias-state-business-primary,#4c8dff);cursor:pointer;font:inherit;font-size:11px;line-height:18px;padding:0 8px;margin:1px 6px 1px 0}
.rdgt-doc:hover{border-color:currentColor}
.rdgt-doc[data-missing='1']{color:var(--dsw-alias-label-tertiary,#666);border-style:dashed;cursor:default}
.rdgt-hint{color:var(--dsw-alias-label-tertiary,#888);font-size:11px;line-height:18px;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;flex:none}
.rdgt-hint[data-kind='reported']{color:var(--dock-sub);font-size:12px;margin-bottom:4px}
.rdgt-notices{display:flex;align-items:center;gap:12px;min-width:0;flex:none;margin:1px 2px 2px;color:var(--dock-sub);font-size:12px;line-height:18px}
.rdgt-notices>span{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.rdgt-notices>span:last-child{flex:none;max-width:50%}
.rdgt-notices>span:only-child{max-width:100%}
.rdgt-directList{max-height:min(16vh,128px);overflow:auto;overscroll-behavior:contain;scrollbar-width:thin;display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,320px),1fr));gap:4px 12px}
.rdgt-directList>div{font-size:12px;line-height:18px;overflow-wrap:anywhere;color:var(--dock-sub)}
.rdgt-dock[data-view=worker] .rdgt-body{max-height:min(32vh,260px);margin:6px 0 0;padding:6px 2px 2px;border-top:1px solid var(--dock-line);scrollbar-width:thin}
.rdgt-command{color:var(--dock-sub);font-size:12px;line-height:19px;overflow-wrap:anywhere}
.rdgt-reportBody{display:grid;gap:4px 12px;grid-template-columns:minmax(0,1fr)}
@container rdgt-dock (min-width:650px){
  .rdgt-reportBody{grid-template-columns:minmax(0,1fr) minmax(0,1fr)}
  .rdgt-reportBody .rdgt-row:first-child,.rdgt-reportBody .rdgt-rowWrap{grid-column:1/-1}
  .rdgt-body:has(>.rdgt-row){display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:6px 12px}
}
.rdgt-reportBody .rdgt-rowText{white-space:pre-wrap;overflow-wrap:anywhere;color:var(--dock-ink)}
.rdgt-reportBody .rdgt-rowLabel{min-width:50px}
.rdgt-card>.rdgt-tree,.rdgt-card>.rdgt-bridge{max-height:min(40vh,400px);scrollbar-width:thin}
.rdgt-tree{margin:6px 0 0;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.32));border-radius:8px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.03));flex:1 1 auto;min-height:0;max-height:none;overflow:auto;overscroll-behavior:contain}
.rdgt-treeBar{position:sticky;top:0;z-index:2;display:flex;align-items:center;gap:8px;padding:5px 10px;border-bottom:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.25));background:var(--dsw-alias-bg-layer-1,#fff);color:var(--dsw-alias-label-tertiary,#888);font-size:11px;line-height:16px}
.rdgt-treeSummary{min-width:0;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-variant-numeric:tabular-nums}
.rdgt-treeToggle{display:inline-flex;align-items:center;gap:4px;flex:none;background:var(--dsw-alias-bg-layer-2,Canvas);border:1px solid var(--dock-line);border-radius:6px;color:var(--dock-sub);cursor:pointer;font:inherit;line-height:20px;padding:0 6px}
.rdgt-treeToggle svg{width:13px;height:13px}
.rdgt-treeToggle:first-of-type{margin-left:auto}
.rdgt-treeToggle:hover{color:var(--dsw-alias-label-primary,#eee);border-color:currentColor}
.rdgt-treeToggle:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-treeEmpty{display:flex;align-items:center;justify-content:center;min-height:40px;padding:8px 12px}
.rdgt-emptyText{color:var(--dsw-alias-label-tertiary,#888);font-size:12px;line-height:20px}
.rdgt-treeList{margin:0;padding:3px 0;list-style:none;display:flex;flex-direction:column}
.rdgt-node{display:flex;align-items:center;gap:6px;min-height:24px;padding:1px 10px 1px 4px;font-size:12px;line-height:22px;color:var(--dsw-alias-label-primary-dimmed,#bbb);position:relative}
.rdgt-node:hover{background:var(--dsw-alias-interactive-bg-hover,rgba(127,127,127,.10))}
.rdgt-nodeGoal{font-weight:600}
.rdgt-nodeGoal .rdgt-itemTitle{color:var(--dsw-alias-label-primary,#eee)}
.rdgt-nodeContainer .rdgt-itemTitle{color:var(--dsw-alias-label-secondary,#ccc)}
.rdgt-node[data-status='pruned'] .rdgt-itemTitle{text-decoration:line-through;text-decoration-color:var(--dsw-alias-label-tertiary,#777)}
.rdgt-guides{display:inline-flex;align-self:stretch;flex:none;order:-3}
.rdgt-guideCol{position:relative;width:14px;flex:none;align-self:stretch}
.rdgt-guideCol::before{content:"";position:absolute;left:6px;top:0;bottom:0;width:1px;background:var(--dsw-alias-border-l2,rgba(127,127,127,.35))}
.rdgt-guideColEnd::before{display:none}
.rdgt-guideElbow{position:relative;width:14px;flex:none;align-self:stretch}
.rdgt-guideElbow::before{content:"";position:absolute;left:6px;top:0;bottom:0;width:1px;background:var(--dsw-alias-border-l2,rgba(127,127,127,.35))}
.rdgt-guideElbow::after{content:"";position:absolute;left:6px;top:50%;right:2px;height:1px;background:var(--dsw-alias-border-l2,rgba(127,127,127,.35))}
.rdgt-guideElbowEnd::before{bottom:50%}
.rdgt-branch{order:-2;flex:none;width:16px;height:18px;padding:0;border:0;border-radius:4px;background:none;color:var(--dsw-alias-label-tertiary,#888);cursor:pointer;font:inherit;font-size:10px;line-height:18px;text-align:center}
.rdgt-branch:hover{background:var(--dsw-alias-interactive-bg-hover,rgba(127,127,127,.14));color:var(--dsw-alias-label-primary,#eee)}
.rdgt-branch:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-branchSpacer{order:-2;display:inline-block;flex:none;width:16px;height:18px}
.rdgt-glyphNode{order:-1;flex:none;display:inline-flex;align-items:center;justify-content:center;width:14px;height:22px;font-size:11px;line-height:22px;color:var(--rdgt-status,var(--dsw-alias-label-tertiary,#888))}
.rdgt-glyphType{color:var(--rdgt-status,var(--dsw-alias-label-tertiary,#888))}
.rdgt-sdDot{display:inline-block;width:6px;height:6px;flex:none;border-radius:50%;background:var(--rdgt-status,var(--dsw-alias-label-tertiary,#888))}
.rdgt-srOnly{position:absolute;width:1px;height:1px;margin:-1px;padding:0;overflow:hidden;clip:rect(0 0 0 0);clip-path:inset(50%);white-space:nowrap;border:0}
.rdgt-glyphLineage{color:var(--dsw-alias-label-tertiary,#777)}
.rdgt-nodeId{flex:none;font-family:ui-monospace,Consolas,monospace;font-size:10.5px;line-height:20px;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-typeTag{flex:none;font-size:10px;line-height:16px;padding:0 4px;border-radius:4px;color:var(--dsw-alias-label-secondary,#bbb);background:var(--dsw-alias-markdown-tag,rgba(127,127,127,.14))}
.rdgt-itemTitle{min-width:0;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rdgt-nodeHit{background:none;border:0;padding:0;margin:0;font:inherit;color:inherit;text-align:left;cursor:pointer}
.rdgt-nodeHit:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:-2px}
.rdgt-branchSummary{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-hiddenCount{color:var(--dsw-alias-state-business-primary,#4c8dff)}
.rdgt-wake{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-itemWorker{color:var(--dsw-alias-label-tertiary,#777);flex:none;font-family:ui-monospace,Consolas,monospace;font-size:11px}
.rdgt-blocked{color:var(--dsw-alias-state-warning-primary,#e0a23a);flex:none;font-size:11px}
.rdgt-st-pending{--rdgt-status:var(--dsw-alias-label-tertiary,#888)}
.rdgt-st-goal{--rdgt-status:var(--dsw-alias-state-business-primary,#4c8dff)}
.rdgt-st-claimed{--rdgt-status:var(--dsw-alias-state-business-primary,#4c8dff)}
.rdgt-st-reported{--rdgt-status:var(--dsw-alias-state-warning-primary,#e0a23a)}
.rdgt-st-done{--rdgt-status:var(--dsw-alias-state-success-primary,#3fb96f)}
.rdgt-st-pruned{--rdgt-status:var(--dsw-alias-label-tertiary,#666)}
.rdgt-lineageRow{font-size:11px;line-height:18px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-lineageNote{color:var(--dsw-alias-label-tertiary,#666);font-size:10px;min-width:0;text-overflow:ellipsis;white-space:nowrap;overflow:hidden;flex:1}
.rdgt-lineageDead{opacity:.85}
.rdgt-lineageDead .rdgt-itemTitle{text-decoration:line-through;text-decoration-color:var(--dsw-alias-label-tertiary,#777)}
.rdgt-bridge{display:flex;flex-direction:column;flex:1 1 auto;min-height:0;overflow-y:auto;overflow-x:hidden;overscroll-behavior:contain}
.rdgt-bridge>*+*{margin-top:6px}
.rdgt-bridgeBar{position:sticky;top:0;z-index:2;display:flex;align-items:center;gap:8px;padding:4px 2px 6px;background:var(--dsw-alias-bg-layer-1,#fff);color:var(--dsw-alias-label-tertiary,#888);font-size:10px;line-height:16px}
.rdgt-bridgeHint{min-width:0;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rdgt-goalRow{display:flex;align-items:center;gap:6px;min-width:0;padding:3px 8px;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.28));border-radius:8px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.04));color:var(--dsw-alias-label-primary,#eee);font-size:12px;line-height:20px}
.rdgt-goalGlyph{flex:none;color:var(--dsw-alias-state-business-primary,#4c8dff);font-weight:600}
.rdgt-goalText{min-width:0;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:600}
.rdgt-round{border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.28));border-radius:8px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.03))}
.rdgt-roundHead{display:flex;align-items:center;gap:8px;flex-wrap:wrap;padding:4px 8px;border-bottom:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.2));background:var(--dsw-alias-markdown-tag,rgba(127,127,127,.1))}
.rdgt-roundToggle{display:inline-flex;align-items:center;gap:4px;flex:none;background:none;border:0;padding:0;color:var(--dsw-alias-label-secondary,#bbb);cursor:pointer;font:inherit;font-size:11px;line-height:18px}
.rdgt-roundToggle:hover{color:var(--dsw-alias-label-primary,#eee)}
.rdgt-roundToggle:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-roundTitle{font-weight:600;font-size:11px;line-height:18px;color:var(--dsw-alias-label-primary,#eee)}
.rdgt-roundGates{display:inline-flex;align-items:center;gap:4px;flex-wrap:wrap;margin-left:auto}
.rdgt-gateWrap{position:relative;display:inline-flex;flex-direction:column;align-items:flex-end;gap:2px}
.rdgt-gateChip{display:inline-flex;align-items:center;gap:4px;height:18px;padding:0 6px;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.32));border-radius:6px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.04));color:var(--dsw-alias-label-secondary,#bbb);cursor:pointer;font:inherit;font-size:10px;line-height:18px}
.rdgt-gateChip:hover{border-color:currentColor;color:var(--dsw-alias-label-primary,#eee)}
.rdgt-gateChip:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-gateChip[data-status='unknown']{border-style:dashed;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-gateChip[data-status='planned']{border-style:dashed}
.rdgt-gateName{white-space:nowrap}
.rdgt-gDot{display:inline-flex;align-items:center;justify-content:center;width:8px;height:8px;flex:none;border-radius:50%;font-size:0;line-height:0}
.rdgt-gDot.rdgt-st-done{background:var(--dsw-alias-state-success-primary,#3fb96f);color:var(--dsw-alias-label-on-color,#fff);font-size:7px;line-height:8px}
.rdgt-gDot.rdgt-st-claimed{background:var(--dsw-alias-state-business-primary,#4c8dff)}
.rdgt-gDot.rdgt-st-reported{background:var(--dsw-alias-state-warning-primary,#e0a23a);border-radius:1px;transform:rotate(45deg)}
.rdgt-gDot.rdgt-st-pending{border:1.5px solid var(--dsw-alias-label-tertiary,#888);background:none}
.rdgt-gDot.rdgt-st-pruned{position:relative;overflow:hidden;border:1.5px solid var(--dsw-alias-label-tertiary,#888);background:none}
.rdgt-gDot.rdgt-st-pruned::after{content:"";position:absolute;left:50%;top:50%;width:9px;height:1px;background:var(--dsw-alias-label-tertiary,#888);transform:translate(-50%,-50%) rotate(-45deg)}
.rdgt-gatePanel{position:absolute;top:calc(100% + 2px);right:0;z-index:20;width:min(380px, calc(100vw - 40px));box-sizing:border-box;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.32));border-radius:8px;background:var(--dsw-alias-bg-layer-2,rgba(127,127,127,.1));padding:6px 8px;color:var(--dsw-alias-label-secondary,#bbb);font-size:11px;line-height:18px;outline:none;box-shadow:0 8px 24px var(--dsw-alias-bg-mask-1,rgba(0,0,0,.28))}
.rdgt-gatePanel:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-gateMeta{display:flex;align-items:baseline;gap:6px;flex-wrap:wrap;min-width:0}
.rdgt-gateValue{color:var(--dsw-alias-label-primary,#eee);min-width:0;overflow-wrap:anywhere}
.rdgt-gateNote{margin:3px 0;max-height:120px;overflow:auto;white-space:pre-wrap;overflow-wrap:anywhere;color:var(--dsw-alias-label-secondary,#bbb);border-left:2px solid var(--dsw-alias-border-l2,rgba(127,127,127,.3));padding-left:6px}
.rdgt-gateWait{display:flex;align-items:baseline;gap:6px;flex-wrap:wrap;margin-top:3px}
.rdgt-locate{background:none;border:0;padding:0;color:var(--dsw-alias-state-business-primary,#4c8dff);cursor:pointer;font:inherit;font-size:11px;line-height:18px;text-align:left;text-decoration:underline;text-underline-offset:2px}
.rdgt-locate:hover{color:var(--dsw-alias-label-primary,#eee)}
.rdgt-locate:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-gateClose{margin-top:4px;background:none;border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.32));border-radius:6px;padding:0 8px;color:var(--dsw-alias-label-secondary,#bbb);cursor:pointer;font:inherit;font-size:10px;line-height:18px}
.rdgt-gateClose:hover{color:var(--dsw-alias-label-primary,#eee);border-color:currentColor}
.rdgt-gateClose:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-roundSummary{padding:4px 8px 6px;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-taskCard{position:relative;padding:4px 0 2px;border-top:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.18))}
.rdgt-taskCard:first-of-type{border-top:0}
.rdgt-taskCard:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:-2px}
.rdgt-taskHead{display:flex;align-items:center;gap:6px;min-width:0;padding:2px 8px;font-size:12px;line-height:20px;color:var(--dsw-alias-label-primary,#eee)}
.rdgt-taskIdx{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-taskTitle{min-width:0;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:500}
.rdgt-taskCounts{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-secondary,#bbb);font-variant-numeric:tabular-nums}
.rdgt-taskPruned{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-taskBlocked{flex:none;font-size:10px;line-height:16px;color:var(--dsw-alias-state-warning-primary,#e0a23a);max-width:40%;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rdgt-taskToggle{flex:none;width:16px;height:18px;padding:0;border:0;border-radius:4px;background:none;color:var(--dsw-alias-label-tertiary,#888);cursor:pointer;font:inherit;font-size:10px;line-height:18px;text-align:center}
.rdgt-taskToggle:hover{background:var(--dsw-alias-interactive-bg-hover,rgba(127,127,127,.14));color:var(--dsw-alias-label-primary,#eee)}
.rdgt-taskToggle:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-why{margin:2px 8px 2px 26px;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888);display:flex;align-items:baseline;gap:4px;flex-wrap:wrap}
.rdgt-why .rdgt-locate{font-size:10px;line-height:16px;max-width:100%;white-space:normal;overflow-wrap:anywhere}
.rdgt-rail{display:grid;grid-template-columns:1.22fr 1fr 1fr;align-items:center;min-width:0;padding:2px 8px 6px 26px;isolation:isolate}
.rdgt-stageCol{position:relative;display:flex;align-items:center;gap:3px;min-width:0;align-self:stretch;justify-self:start;padding-right:5px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.03))}
.rdgt-stageCol[data-stage='DESIGN']{grid-area:1/1}
.rdgt-stageCol[data-stage='IMPL']{grid-area:1/2}
.rdgt-stageCol[data-stage='VERIFY']{grid-area:1/3}
.rdgt-stageName{font-size:11px;line-height:20px;color:var(--dsw-alias-label-secondary,#bbb);white-space:nowrap}
.rdgt-stageDot{display:inline-block;width:6px;height:6px;flex:none;border-radius:50%;background:var(--dsw-alias-label-tertiary,#888)}
.rdgt-sd-done{background:var(--dsw-alias-state-success-primary,#3fb96f)}
.rdgt-sd-run{background:var(--dsw-alias-state-business-primary,#4c8dff)}
.rdgt-sd-hold{border-radius:1px;background:var(--dsw-alias-state-warning-primary,#e0a23a);transform:rotate(45deg)}
.rdgt-sd-idle{border:1.5px solid var(--dsw-alias-label-tertiary,#888);background:none}
.rdgt-sd-none{border:1.5px solid var(--dsw-alias-border-l2,rgba(127,127,127,.4));background:none}
.rdgt-sd-cut{position:relative;overflow:hidden;border:1.5px solid var(--dsw-alias-label-tertiary,#888);background:none}
.rdgt-sd-cut::after{content:"";position:absolute;left:50%;top:50%;width:8px;height:1.5px;margin:-.75px 0 0 -4px;background:var(--dsw-alias-label-tertiary,#888);transform:rotate(-45deg)}
.rdgt-stageSlots{display:inline-flex;align-items:center;gap:4px;min-width:0;flex-wrap:nowrap;overflow:hidden}
.rdgt-stageEmpty{font-size:10px;line-height:18px;color:var(--dsw-alias-label-tertiary,#888);white-space:nowrap}
.rdgt-slot{display:inline-flex;align-items:center;gap:4px;max-width:100%;min-width:0;height:20px;padding:0 6px;border-radius:6px;background:var(--dsw-alias-card-fill,rgba(127,127,127,.12));color:var(--dsw-alias-label-secondary,#bbb);font-size:11px;line-height:20px;white-space:nowrap}
.rdgt-slot:hover{background:var(--dsw-alias-interactive-bg-hover,rgba(127,127,127,.18))}
.rdgt-slot:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:1px}
.rdgt-slotGlyph{flex:none;display:inline-flex;align-items:center;justify-content:center;width:10px;height:20px;color:var(--rdgt-status,var(--dsw-alias-label-tertiary,#888))}
.rdgt-slotRole{flex:none;font-weight:600;color:var(--dsw-alias-label-primary,#eee)}
.rdgt-wk{flex:none;color:var(--dsw-alias-label-tertiary,#888);font-variant-numeric:tabular-nums}
.rdgt-slotBlocked{flex:0 1 auto;min-width:0;max-width:90px;color:var(--dsw-alias-state-warning-primary,#e0a23a);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.rdgt-slotCut .rdgt-slotRole{text-decoration:line-through;text-decoration-color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-unknownStage{display:flex;align-items:center;gap:4px;flex-wrap:wrap;padding:0 8px 6px 26px;font-size:10px;line-height:16px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-conn{position:relative;grid-row:1;align-self:center;width:100%;min-width:0;margin:0;height:1px;overflow:hidden;z-index:-1;background:var(--dsw-alias-border-l2,rgba(127,127,127,.35))}
.rdgt-conn:first-of-type{grid-column:1}
.rdgt-conn:last-of-type{grid-column:2}
.rdgt-conn[data-done='1']{background:var(--dsw-alias-state-success-primary,#3fb96f)}
.rdgt-conn[data-active='1']{height:3px;border-radius:2px;background:var(--dsw-alias-state-business-tertiary,rgba(76,141,255,.45))}
.rdgt-wave{position:absolute;inset:0 auto 0 0;width:85%;border-radius:2px;background:linear-gradient(90deg,var(--dsw-alias-state-business-tertiary,rgba(76,141,255,.4)),var(--dsw-alias-state-business-primary,#4c8dff) 69%,var(--dsw-alias-state-business-tertiary,rgba(76,141,255,.4)));will-change:transform}
.rdgt-treeGates{border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.28));border-radius:8px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.03))}
.rdgt-treeGates .rdgt-roundHead{border-bottom:0;border-radius:8px}
.rdgt-orphans{border:1px solid var(--dsw-alias-border-l2,rgba(127,127,127,.28));border-radius:8px;background:var(--dsw-alias-bg-layer-1,rgba(127,127,127,.03))}
.rdgt-orphanList{display:flex;flex-direction:column;gap:1px;padding:2px 0 4px}
.rdgt-orphanRow{display:flex;align-items:center;gap:6px;min-width:0;padding:1px 8px;font-size:12px;line-height:20px;color:var(--dsw-alias-label-primary-dimmed,#bbb)}
.rdgt-orphanRow:hover{background:var(--dsw-alias-interactive-bg-hover,rgba(127,127,127,.1))}
.rdgt-orphanRow:focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:-2px}
.rdgt-orphanId{flex:none;font-family:ui-monospace,Consolas,monospace;font-size:10px;line-height:20px;color:var(--dsw-alias-label-tertiary,#888)}
.rdgt-orphanTitle{min-width:0;flex:1;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
@media (prefers-reduced-motion: reduce){.rdgt-wave{transform:translateX(28%)}}
`

let cssInjected = false

/** One-time style injection (the manual twin of a CSS module's bundle hook). */
function ensureCss(): void {
  if (cssInjected || typeof document === 'undefined') return
  cssInjected = true
  const tagId = '@coderrdd/dsh-rdd-goal-tree/css'
  if (document.querySelector(`style[data-plugin-css=${JSON.stringify(tagId)}]`) === null) {
    const tag = document.createElement('style')
    tag.dataset.plugin = '@coderrdd/dsh-rdd-goal-tree'
    tag.dataset.pluginCss = tagId
    tag.textContent = CSS + DETAIL_CSS + DESIGN_CSS + GROUPS_CSS
    document.head.appendChild(tag)
  }
}

function Count({ label, status, value }: { label: string; status: string; value: number }): null | JSX.Element {
  if (value <= 0) return null
  return (
    <span className={`rdgt-st-${status}`} title={label} aria-label={`${label} ${value}`}>
      <span className="rdgt-countLabel">{label}</span>{value}
    </span>
  )
}

/**
 * Display order for the outline renderer: DFS pre-order rebuilt from the
 * parent links, children by numeric id. The wire list arrives in tree.json's
 * GRAFT order (not a DFS traversal), and NodeList communicates nesting purely
 * through (order, depth) — without this re-derivation a deep node created
 * before its shallower successors' siblings (n8 under n2 vs the later n1-heads)
 * renders visually nested under the wrong predecessor (n7). Also hardens the
 * strip against old hosts that predate the host-side ordering. Twin of
 * orderOutlineNodes in the host half (src/goaltrees.ts); both stay
 * dependency-free so each half compiles standalone.
 */
export function orderOutlineNodes<T extends { id: string; parent: string | null }>(nodes: readonly T[]): T[] {
  const inputIndex = new Map<string, number>()
  for (const [i, node] of nodes.entries()) if (!inputIndex.has(node.id)) inputIndex.set(node.id, i)
  const known = new Set(inputIndex.keys())
  const numericId = (id: string): number => (/^n\d+$/.test(id) ? Number.parseInt(id.slice(1), 10) : Number.MAX_SAFE_INTEGER)
  const byOutline = (a: T, b: T): number => {
    const delta = numericId(a.id) - numericId(b.id)
    return delta !== 0 ? delta : (inputIndex.get(a.id) ?? 0) - (inputIndex.get(b.id) ?? 0)
  }
  const childrenOf = new Map<string, T[]>()
  const roots: T[] = []
  for (const node of nodes) {
    if (node.parent === null || !known.has(node.parent)) roots.push(node)
    else {
      const bucket = childrenOf.get(node.parent)
      if (bucket === undefined) childrenOf.set(node.parent, [node])
      else bucket.push(node)
    }
  }
  const out: T[] = []
  const seen = new Set<string>()
  const visit = (node: T): void => {
    if (seen.has(node.id)) return
    seen.add(node.id)
    out.push(node)
    const children = childrenOf.get(node.id)
    if (children === undefined) return
    children.sort(byOutline)
    for (const child of children) visit(child)
  }
  roots.sort(byOutline)
  for (const root of roots) visit(root)
  // cycle leftovers (parent chain never reaching a root): keep them visible
  if (out.length !== nodes.length) for (const node of nodes) visit(node)
  return out
}

/** One DFS outline row plus the guide flags its connector columns need. */
interface OutlineRow {
  node: GoalTreeNodeView
  depth: number
  /** Last-child flag of every ancestor, outermost first (index 0 = root). */
  ancestorLast: boolean[]
  isLast: boolean
  childCount: number
  hiddenCount: number
  collapsed: boolean
}

/** Work-node census (goal/sub/accept are structure, not work slots). */
interface WorkCensus {
  total: number
  done: number
  active: number
  reported: number
  pending: number
  pruned: number
}

function isStructureType(type: string | null | undefined): boolean {
  return type === 'goal' || type === 'sub' || type === 'accept'
}

function countWorkNode(census: WorkCensus, status: string): void {
  census.total += 1
  if (status === 'done') census.done += 1
  else if (status === 'claimed') census.active += 1
  else if (status === 'reported') census.reported += 1
  else if (status === 'pruned') census.pruned += 1
  else census.pending += 1
}

/** Census of one row's subtree (self included when it is a work node). */
function subtreeCensus(root: GoalTreeNodeView, childrenOf: Map<string, GoalTreeNodeView[]>): WorkCensus {
  const census: WorkCensus = { total: 0, done: 0, active: 0, reported: 0, pending: 0, pruned: 0 }
  const seen = new Set<string>()
  const visit = (node: GoalTreeNodeView): void => {
    if (seen.has(node.id)) return
    seen.add(node.id)
    if (!isStructureType(node.type)) countWorkNode(census, node.status)
    for (const child of childrenOf.get(node.id) ?? []) visit(child)
  }
  visit(root)
  return census
}

/** DFS row ordering: first-seen index + numeric-id comparator (orderOutlineNodes twin). */
interface OutlineOrder {
  unique: GoalTreeNodeView[]
  byOutline: (a: GoalTreeNodeView, b: GoalTreeNodeView) => number
}

function outlineOrder(nodes: readonly GoalTreeNodeView[]): OutlineOrder {
  const firstIndex = new Map<string, number>()
  for (const [index, node] of nodes.entries()) if (!firstIndex.has(node.id)) firstIndex.set(node.id, index)
  const numericId = (id: string): number => (/^n\d+$/.test(id) ? Number.parseInt(id.slice(1), 10) : Number.MAX_SAFE_INTEGER)
  const byOutline = (a: GoalTreeNodeView, b: GoalTreeNodeView): number => {
    const delta = numericId(a.id) - numericId(b.id)
    return delta !== 0 ? delta : (firstIndex.get(a.id) ?? 0) - (firstIndex.get(b.id) ?? 0)
  }
  const unique: GoalTreeNodeView[] = []
  const seenIds = new Set<string>()
  for (const node of nodes) {
    if (seenIds.has(node.id)) continue
    seenIds.add(node.id)
    unique.push(node)
  }
  return { unique, byOutline }
}

/** Group the unique nodes under their parents; parentless/unknown-parent rows are roots. */
function groupOutlineChildren(
  unique: readonly GoalTreeNodeView[],
  known: ReadonlySet<string>,
  byOutline: (a: GoalTreeNodeView, b: GoalTreeNodeView) => number,
): { childrenOf: Map<string, GoalTreeNodeView[]>; roots: GoalTreeNodeView[] } {
  const childrenOf = new Map<string, GoalTreeNodeView[]>()
  const roots: GoalTreeNodeView[] = []
  for (const node of unique) {
    if (node.parent === null || node.parent === undefined || !known.has(node.parent)) roots.push(node)
    else {
      const bucket = childrenOf.get(node.parent)
      if (bucket === undefined) childrenOf.set(node.parent, [node])
      else bucket.push(node)
    }
  }
  roots.sort(byOutline)
  for (const bucket of childrenOf.values()) bucket.sort(byOutline)
  return { childrenOf, roots }
}

/** Total descendants hidden by collapsing one branch (cycle-guarded). */
function countHiddenBelow(childrenOf: ReadonlyMap<string, GoalTreeNodeView[]>, id: string): number {
  let total = 0
  const stack = [...(childrenOf.get(id) ?? [])]
  const guard = new Set<string>()
  while (stack.length > 0) {
    const next = stack.pop()!
    if (guard.has(next.id)) continue
    guard.add(next.id)
    total += 1
    const grand = childrenOf.get(next.id)
    if (grand !== undefined) stack.push(...grand)
  }
  return total
}

/** One DFS row push; nested so the recursive walk keeps its own net-line budget. */
interface OutlineWalkState {
  childrenOf: Map<string, GoalTreeNodeView[]>
  collapsed: ReadonlySet<string>
  rows: OutlineRow[]
  seen: Set<string>
}

function walkOutline(
  node: GoalTreeNodeView,
  depth: number,
  ancestorLast: boolean[],
  isLast: boolean,
  state: OutlineWalkState,
): void {
  if (state.seen.has(node.id)) return
  state.seen.add(node.id)
  const children = state.childrenOf.get(node.id) ?? []
  const isCollapsed = children.length > 0 && state.collapsed.has(node.id)
  state.rows.push({
    node,
    depth,
    ancestorLast,
    isLast,
    childCount: children.length,
    hiddenCount: isCollapsed ? countHiddenBelow(state.childrenOf, node.id) : 0,
    collapsed: isCollapsed,
  })
  if (isCollapsed) return
  children.forEach((child, index) => walkOutline(child, depth + 1, [...ancestorLast, isLast], index === children.length - 1, state))
}

/**
 * Flatten the wire nodes into DFS pre-order rows for the inline tree.
 *
 * Structure encoding for the visual surface is explicit (data-node-id /
 * data-parent / data-depth / role=treeitem) — the old `paddingLeft = depth×16`
 * list made readers infer nesting from indentation, which is exactly what the
 * requirement retired. The guide flags below only drive the connector drawing;
 * the topology itself is never re-derived from the pixels.
 *
 * The tree is parent-driven (the wire list arrives in graft order): children
 * sort by numeric id exactly like orderOutlineNodes, so a deep node created
 * before its shallower successors' siblings still renders inside its true
 * parent's branch.
 */
/**
 * Every node structurally reachable from a root, independent of the collapse
 * state. The leftover pass below must use THIS (not `walkOutline`'s `seen`):
 * a collapsed subtree is deliberately not rendered, and treating its members
 * as "cycle leftovers" used to re-add them as depth-0 rows — i.e. `全部收起`
 * and every branch toggle silently failed to hide anything.
 * @param childrenOf - parent → ordered children.
 * @param roots - the forest's roots.
 * @returns the reachable node ids.
 */
function collectReachable(
  childrenOf: ReadonlyMap<string, GoalTreeNodeView[]>,
  roots: readonly GoalTreeNodeView[],
): Set<string> {
  const reachable = new Set<string>()
  const visit = (node: GoalTreeNodeView): void => {
    if (reachable.has(node.id)) return
    reachable.add(node.id)
    for (const child of childrenOf.get(node.id) ?? []) visit(child)
  }
  for (const root of roots) visit(root)
  return reachable
}

function buildOutline(
  nodes: readonly GoalTreeNodeView[],
  collapsed: ReadonlySet<string>,
): { rows: OutlineRow[]; childrenOf: Map<string, GoalTreeNodeView[]> } {
  const { unique, byOutline } = outlineOrder(nodes)
  const known = new Set(unique.map(node => node.id))
  const { childrenOf, roots } = groupOutlineChildren(unique, known, byOutline)
  const state: OutlineWalkState = { childrenOf, collapsed, rows: [], seen: new Set<string>() }
  roots.forEach((root, index) => walkOutline(root, 0, [], index === roots.length - 1, state))
  // Cycle/broken-parent leftovers only (never a collapsed descendant): keep them visible.
  const reachable = collectReachable(childrenOf, roots)
  for (const node of unique) {
    if (!reachable.has(node.id)) walkOutline(node, 0, [], true, state)
  }
  return { rows: state.rows, childrenOf }
}

/** The DFS guide columns for one row: [ancestor continuation flags] + elbow. */
function OutlineGuides({ columns, elbow }: { columns: boolean[]; elbow: boolean | null }): JSX.Element {
  return (
    <span className="rdgt-guides" aria-hidden>
      {columns.map((last, index) => (
        <span key={index} className={last ? 'rdgt-guideCol rdgt-guideColEnd' : 'rdgt-guideCol'} />
      ))}
      {elbow !== null && <span className={elbow ? 'rdgt-guideElbow rdgt-guideElbowEnd' : 'rdgt-guideElbow'} />}
    </span>
  )
}

/** Everything one outline row's DOM needs, derived once per row. */
interface OutlineRowModel {
  isGoal: boolean
  isContainer: boolean
  statusClass: string
  /** Status dot tone (final.html `.sd-*`), used for work rows. */
  tone: StageTone
  /** Readable status name for the row's screen-reader text. */
  statusLabel: string
  typeToken: string
  wakeBadge: string
  duty: string | null
  blockedBy: string[]
  claimedBy: string | null
  fullText: string
  summary: WorkCensus | null
  summaryTitle: string | undefined
  branchTitle: string
  lineage: SegmentRowView[]
}

/**
 * Derive one row's render state. type=goal root: the original requirement's
 * final objective — its own glyph (◎) and posture. type=sub/accept containers
 * (wake-model WBS layer) render as structure rows (▤) excluded from claim
 * posture; work slots carry the wake badge [k/K]·s<N> from their duty-segment
 * quota when stamped/known. Every optional field coalesces here — an old host
 * half omits them, and raw !== null guards would let undefined through as
 * literal "[undefined/undefined]·undefined".
 */
function outlineRowModel(
  row: OutlineRow,
  childrenOf: Map<string, GoalTreeNodeView[]>,
  t: (key: GoalTreeKey) => string,
): OutlineRowModel {
  const node = row.node
  const status = STATUS_VISUAL[node.status] ?? STATUS_VISUAL.pending!
  const isGoal = node.type === 'goal'
  const isContainer = node.type === 'sub' || node.type === 'accept'
  const typeToken = typeof node.type === 'string' && node.type !== ''
    ? node.type.replace(/[^A-Za-z0-9-]/g, '') || 'work'
    : 'work'
  const wakeCount = node.wakeCount ?? 0
  const wakeMax = node.wakeMax ?? null
  const segment = node.segment ?? 1
  const segMark = segment > 1 ? `·s${segment}` : ''
  const summary = row.childCount > 0 ? subtreeCensus(node, childrenOf) : null
  return {
    isGoal,
    isContainer,
    statusClass: isGoal ? 'rdgt-st-goal' : status.className,
    tone: status.tone,
    statusLabel: statusText(node.status, t),
    typeToken,
    wakeBadge: !isGoal && !isContainer && (wakeCount > 0 || wakeMax !== null || segment > 1)
      ? ` [${wakeCount}${wakeMax !== null ? `/${wakeMax}` : ''}]${segMark}`
      : '',
    duty: node.duty ?? null,
    blockedBy: Array.isArray(node.blockedBy) ? node.blockedBy : [],
    claimedBy: node.claimedBy ?? null,
    fullText: node.task ?? node.title ?? '',
    summary,
    summaryTitle: summary === null
      ? undefined
      : `${t('tree.children').replace('{n}', String(row.childCount))} · ${t('count.done')} ${summary.done}/${summary.total}`,
    branchTitle: row.collapsed
      ? `${t('tree.branchOn')} · ${t('tree.hidden').replace('{n}', String(row.hiddenCount))}`
      : t('tree.branchOff'),
    lineage: Array.isArray(node.lineage) ? node.lineage : [],
  }
}

/** One outline node row (structure markers + connector guides + badges + toggle). */
/**
 * Opens one node's detail float. Bound in the plugin's apply scope (the node
 * rows receive it through the tree components) so the addressed open goes
 * through `ctx.sidebarRight.openResource` exactly like a doc chip does.
 */
type OpenNode = (node: GoalTreeNodeView) => void

/** The row's trailing cells: branch census, wake badge, owner, blocked-by, branch toggle. */
function OutlineRowTail({ row, model, t, onToggle }: {
  row: OutlineRow
  model: OutlineRowModel
  t: (key: GoalTreeKey) => string
  onToggle: (id: string) => void
}): JSX.Element {
  const node = row.node
  return (
    <>
      {model.summary !== null && model.summary.total > 0 && (
        <span className="rdgt-branchSummary" title={model.summaryTitle}>{model.summary.done}/{model.summary.total}</span>
      )}
      {row.collapsed && row.hiddenCount > 0 && (
        <span className="rdgt-branchSummary rdgt-hiddenCount">+{row.hiddenCount}</span>
      )}
      {model.wakeBadge !== '' && <span className="rdgt-wake" data-duty={model.duty ?? undefined}>{model.wakeBadge}{model.duty !== null ? `·${model.duty}` : ''}</span>}
      {model.claimedBy !== null && model.claimedBy !== '' && <span className="rdgt-itemWorker">@{model.claimedBy}</span>}
      {model.blockedBy.length > 0 && <span className="rdgt-blocked">{t('blocked')} ← {model.blockedBy.join('+')}</span>}
      {row.childCount > 0
        ? (
          <button
            type="button"
            className="rdgt-branch"
            aria-expanded={!row.collapsed}
            aria-label={model.branchTitle}
            title={model.branchTitle}
            onClick={(event) => { event.stopPropagation(); onToggle(node.id) }}
          >
            {row.collapsed ? '▸' : '▾'}
          </button>
        )
        : <span className="rdgt-branchSpacer" aria-hidden />}
    </>
  )
}

function OutlineNodeRow({ row, model, t, onToggle, onOpenNode }: {
  row: OutlineRow
  model: OutlineRowModel
  t: (key: GoalTreeKey) => string
  onToggle: (id: string) => void
  onOpenNode: OpenNode
}): JSX.Element {
  const node = row.node
  return (
    <li
      role="treeitem"
      aria-level={row.depth + 1}
      aria-expanded={row.childCount > 0 ? !row.collapsed : undefined}
      tabIndex={0}
      data-node-id={node.id}
      data-parent={node.parent ?? 'null'}
      data-depth={row.depth}
      data-status={node.status}
      data-node-type={node.type ?? undefined}
      className={`rdgt-node ${model.statusClass} rdgt-type-${model.typeToken}${model.isGoal ? ' rdgt-nodeGoal' : ''}${model.isContainer ? ' rdgt-nodeContainer' : ''}${row.collapsed ? ' rdgt-nodeCollapsed' : ''}`}
      title={model.fullText !== '' ? model.fullText : undefined}
      onClick={() => { onOpenNode(node) }}
      onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); onOpenNode(node) } }}
    >
      <OutlineGuides columns={row.ancestorLast.slice(1)} elbow={row.depth === 0 ? null : row.isLast} />
      {model.isGoal || model.isContainer
        ? <span className="rdgt-glyphNode rdgt-glyphType" aria-hidden>{model.isGoal ? '◎' : '▤'}</span>
        : <span className="rdgt-glyphNode" aria-hidden><span className={`rdgt-sdDot rdgt-sd-${model.tone}`} /></span>}
      <span className="rdgt-nodeId">{node.id}</span>
      {model.isContainer && <span className="rdgt-typeTag">{`{${node.type}}`}</span>}
      <button
        type="button"
        className="rdgt-itemTitle rdgt-nodeHit"
        title={model.fullText !== '' ? model.fullText : undefined}
        onClick={(event) => { event.stopPropagation(); onOpenNode(node) }}
      >
        {node.title ?? ''}
      </button>
      <span className="rdgt-srOnly">{model.statusLabel}</span>
      <OutlineRowTail row={row} model={model} t={t} onToggle={onToggle} />
    </li>
  )
}

/**
 * Honest growth (诚实呈现): rotated-out generations stay on the tree as withered
 * sub-rows — dead branches are decision archaeology, not noise; the active
 * topology is unchanged (same node id).
 */
function OutlineLineageRows({ row, lineage, t }: {
  row: OutlineRow
  lineage: SegmentRowView[]
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  return (
    <>
      {lineage.length > 1
        ? lineage.map(entry => (
          <li
            key={`${row.node.id}-s${entry.segment}`}
            className={`rdgt-node rdgt-lineageRow${entry.active ? '' : ' rdgt-lineageDead'}`}
            title={entry.note ?? undefined}
          >
            <OutlineGuides columns={[...row.ancestorLast.slice(1), row.isLast]} elbow />
            <span className="rdgt-glyphNode rdgt-glyphLineage" aria-hidden>{entry.active ? '◉' : '✂'}</span>
            <span className="rdgt-itemTitle">s{entry.segment} · {entry.active ? t('lineage.active') : t('lineage.withered')}{!entry.active ? `（${t('lineage.rotatedOut')}）` : ''}</span>
            {!entry.active && entry.note !== null && entry.note !== '' && (
              <span className="rdgt-lineageNote">{entry.note.length > 64 ? `${entry.note.slice(0, 64)}…` : entry.note}</span>
            )}
            <span className="rdgt-branchSpacer" aria-hidden />
          </li>
        ))
        : []}
    </>
  )
}

/** One outline row unit: the node row plus its withered lineage rows. */
function OutlineRowItem({ row, model, t, onToggle, onOpenNode }: {
  row: OutlineRow
  model: OutlineRowModel
  t: (key: GoalTreeKey) => string
  onToggle: (id: string) => void
  onOpenNode: OpenNode
}): JSX.Element {
  return (
    <>
      <OutlineNodeRow row={row} model={model} t={t} onToggle={onToggle} onOpenNode={onOpenNode} />
      <OutlineLineageRows row={row} lineage={model.lineage} t={t} />
    </>
  )
}

/** The list's census + collapse/expand toolbar. */
function TreeCensusBar({ censusLine, t, onCollapseAll, onExpandAll }: {
  censusLine: string
  t: (key: GoalTreeKey) => string
  onCollapseAll: () => void
  onExpandAll: () => void
}): JSX.Element {
  return (
    <div className="rdgt-treeBar">
      <span className="rdgt-treeSummary">{censusLine}</span>
      <button type="button" className="rdgt-treeToggle" onClick={onCollapseAll}><DockIcon name="fold" />{t('tree.collapseAll')}</button>
      <button type="button" className="rdgt-treeToggle" onClick={onExpandAll}><DockIcon name="unfold" />{t('tree.expandAll')}</button>
    </div>
  )
}

/** Census sentence for the tree toolbar (defensive against a missing counts slot). */
function treeCensusLine(counts: GoalTreeRunView['counts'], t: (key: GoalTreeKey) => string): string {
  const count = (value: number | undefined): number => (typeof value === 'number' && Number.isFinite(value) ? value : 0)
  const pending = count(counts.pending)
  const active = count(counts.claimed)
  const reported = count(counts.reported)
  const done = count(counts.done)
  const pruned = count(counts.pruned)
  return t('tree.summary')
    .replace('{total}', String(pending + active + reported + done + pruned))
    .replace('{done}', String(done))
    .replace('{active}', String(active))
    .replace('{reported}', String(reported))
    .replace('{pending}', String(pending))
    .replace('{pruned}', String(pruned))
}

/**
 * The expandable whole-tree list, shared by the full bar and the worker bar.
 *
 * Rows carry BOTH the visible structure (connector guides + branch toggles)
 * and explicit machine-readable topology markers (data-node-id / data-parent /
 * data-depth / role=treeitem). Branch toggles collapse a subtree in place and
 * label the hidden count, so an oversized tree has a real convergence control
 * instead of a fixed-height scroll box. Every field an old host half may omit
 * (blockedBy / claimedBy / wake / lineage / depth) is coalesced — missing
 * fields degrade to plain rows, never to `undefined` text or a crash.
 */
function NodeList({ run, t, onOpenNode = () => {} }: {
  run: GoalTreeRunView
  t: (key: GoalTreeKey) => string
  onOpenNode?: OpenNode
}) {
  const [collapsed, setCollapsed] = useState<Set<string>>(() => new Set<string>())
  const nodes = Array.isArray(run.nodes) ? run.nodes : []
  const rawCounts = run.counts ?? { pending: 0, claimed: 0, reported: 0, done: 0, pruned: 0 }
  const { rows, childrenOf } = buildOutline(nodes, collapsed)

  const toggleBranch = (id: string): void => {
    setCollapsed(previous => {
      const next = new Set(previous)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }
  const collapseAll = (): void => { setCollapsed(new Set(childrenOf.keys())) }
  const expandAll = (): void => { setCollapsed(new Set<string>()) }

  if (nodes.length === 0) {
    return (
      <div className="rdgt-tree rdgt-treeEmpty" data-empty="1">
        <span className="rdgt-emptyText">{t('tree.empty')}</span>
      </div>
    )
  }

  return (
    <div className="rdgt-tree">
      <TreeCensusBar censusLine={treeCensusLine(rawCounts, t)} t={t} onCollapseAll={collapseAll} onExpandAll={expandAll} />
      <ul className="rdgt-treeList" role="tree" aria-label={t('title')}>
        {rows.map(row => (
          <OutlineRowItem
            key={row.node.id}
            row={row}
            model={outlineRowModel(row, childrenOf, t)}
            t={t}
            onToggle={toggleBranch}
            onOpenNode={onOpenNode}
          />
        ))}
      </ul>
    </div>
  )
}

// ── bridge task-card surface (D11 mockup) ────────────────────────────────────
//
// The bridge payload (read in the host half from bridge.json + the archive
// task.json + tree.json) groups the flat tree into the mockup's shape:
// dependency rounds → task cards → fixed design/implement/verify rail, plus
// read-only acceptance records. A run without that payload never reaches this
// surface — its `bridge` slot is absent and the parent-driven outline above
// stays the degradation path (no fabricated rounds or stages).

type BridgeStageName = 'DESIGN' | 'IMPL' | 'VERIFY' | 'UNKNOWN'

const BRIDGE_STAGE_LABEL: Record<BridgeStageName, GoalTreeKey> = {
  DESIGN: 'bridge.stage.design',
  IMPL: 'bridge.stage.impl',
  VERIFY: 'bridge.stage.verify',
  UNKNOWN: 'bridge.stage.unknown',
}

/** Visible status word (five node states + the honest planned/unknown pair). */
function statusText(status: string, t: (key: GoalTreeKey) => string): string {
  if (status === 'pending' || status === 'claimed' || status === 'reported' || status === 'done' || status === 'pruned') {
    return t(`st.${status}` as GoalTreeKey)
  }
  if (status === 'planned') return t('st.planned')
  return t('st.unknown')
}

/** Status tone/class for a gate or slot; unknown shapes render neutral idle. */
function bridgeStatusVisual(status: string): { tone: StageTone; className: string } {
  return STATUS_VISUAL[status] ?? STATUS_VISUAL.pending!
}

/** Slowest status among one stage's slots; pruned never blocks a stage. */
function stageTone(statuses: readonly string[]): StageTone {
  const live = statuses.filter(status => status !== 'pruned')
  if (live.length === 0) return statuses.length === 0 ? 'none' : 'cut'
  if (live.includes('claimed')) return 'run'
  if (live.includes('reported')) return 'hold'
  if (live.includes('pending')) return 'idle'
  if (live.every(status => status === 'done')) return 'done'
  return 'none'
}

function nodeBlockedBy(node: GoalTreeNodeView): string[] {
  return Array.isArray(node.blockedBy) ? node.blockedBy : []
}

// role-label fallback: duty wins, role is the last resort (a manually grafted
// node may carry role without duty); both blank degrades to the existing '?'.
function roleLabel(node: GoalTreeNodeView): string {
  const source = roleLabelOf(node.duty, node.role)
  return source === null ? '?' : source.toUpperCase()
}

function isGoalTreeNode(value: GoalTreeNodeView | undefined): value is GoalTreeNodeView {
  return value !== undefined
}

/** Scroll/focus one task card from a waiting list (read-only locator). */
function locateTask(taskId: number): void {
  if (typeof document === 'undefined' || typeof document.getElementById !== 'function') return
  const element = document.getElementById(`rdgt-task-${taskId}`)
  if (element === null) return
  element.scrollIntoView?.({ block: 'nearest' })
  element.focus?.()
}

/** One role slot on a task card's stage rail (read-only; opens the detail float). */
function BridgeSlot({ node, taskId, stage, t, onOpenNode }: {
  node: GoalTreeNodeView
  taskId: number
  stage: BridgeStageName
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  const visual = bridgeStatusVisual(node.status)
  const role = roleLabel(node)
  const blocked = nodeBlockedBy(node)
  const wake = node.wakeCount ?? 0
  const wakeMax = node.wakeMax ?? null
  const wakeBadge = wake > 0 || wakeMax !== null ? `[${wake}${wakeMax !== null ? `/${wakeMax}` : ''}]` : ''
  const stageLabel = t(BRIDGE_STAGE_LABEL[stage])
  const label = t('bridge.slotAria')
    .replace('{task}', String(taskId))
    .replace('{stage}', stageLabel)
    .replace('{role}', role)
    .replace('{status}', statusText(node.status, t))
  return (
    <span
      role="treeitem"
      tabIndex={0}
      className={`rdgt-slot ${visual.className}${node.status === 'pruned' ? ' rdgt-slotCut' : ''}`}
      data-node-id={node.id}
      data-parent={node.parent ?? 'null'}
      data-depth={node.depth ?? 0}
      data-status={node.status}
      data-node-type={node.type ?? undefined}
      aria-level={(node.depth ?? 0) + 1}
      aria-label={label}
      title={`${node.id} · ${role} · ${node.title}${blocked.length > 0 ? ` · ${t('blocked')} ← ${blocked.join('+')}` : ''}`}
      onClick={() => { onOpenNode(node) }}
      onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); onOpenNode(node) } }}
    >
      <span className="rdgt-slotGlyph" aria-hidden><span className={`rdgt-sdDot rdgt-sd-${visual.tone}`} /></span>
      <b className="rdgt-slotRole">{role}</b>
      {wakeBadge !== '' && <span className="rdgt-wk" aria-hidden>{wakeBadge}</span>}
      {blocked.length > 0 && <span className="rdgt-slotBlocked" aria-hidden>{`← ${blocked.join('+')}`}</span>}
    </span>
  )
}

/**
 * One fixed stage column: the accepted final.html rail cell — status dot +
 * stage name + role chips on one line, sitting on an opaque surface so the
 * connector behind it only shows after the stage's content ends.
 */
function BridgeStageColumn({ stage, nodeIds, byId, taskId, t, onOpenNode }: {
  stage: BridgeStageName
  nodeIds: string[]
  byId: Map<string, GoalTreeNodeView>
  taskId: number
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  const slots = nodeIds.map(id => byId.get(id)).filter(isGoalTreeNode)
  const tone = stageTone(slots.map(node => node.status))
  const stageLabel = t(BRIDGE_STAGE_LABEL[stage])
  return (
    <div className="rdgt-stageCol" data-stage={stage} title={stageLabel}>
      <span className={`rdgt-stageDot rdgt-sd-${tone}`} aria-hidden />
      <span className="rdgt-stageName">{stageLabel}</span>
      <span className="rdgt-stageSlots">
        {slots.length === 0
          ? <span className="rdgt-stageEmpty">{t('bridge.stage.none')}</span>
          : slots.map(node => <BridgeSlot key={node.id} node={node} taskId={taskId} stage={stage} t={t} onOpenNode={onOpenNode} />)}
      </span>
    </div>
  )
}

/**
 * Stage connector: a green base line once the upstream stage is complete; an
 * active (claimed) stage streams one colored wave toward the next stage —
 * 0–580ms left→right, 580–1000ms resting (Web Animations, not @keyframes, so
 * the single-namespace CSS surface stays keyframe-free). Reduced motion keeps
 * the static line.
 */
function BridgeConnector({ active, done }: { active: boolean; done: boolean }): JSX.Element {
  const waveRef = useRef<HTMLSpanElement | null>(null)
  useEffect(() => {
    if (!active || waveRef.current === null) return
    const win = typeof window === 'undefined' ? undefined : window
    if (win !== undefined && typeof win.matchMedia === 'function' && win.matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const element = waveRef.current as HTMLSpanElement & {
      animate?: (keyframes: Keyframe[], options?: KeyframeAnimationOptions) => Animation
    }
    if (typeof element.animate !== 'function') return
    const animation = element.animate(
      [
        { transform: 'translateX(-100%)' },
        { transform: 'translateX(120%)', offset: 0.58 },
        { transform: 'translateX(120%)', offset: 1 },
      ],
      { duration: 1000, iterations: Infinity, easing: 'linear' },
    )
    return () => { animation.cancel() }
  }, [active])
  return (
    <span className="rdgt-conn" data-active={active ? '1' : undefined} data-done={done ? '1' : undefined} aria-hidden>
      {active && <span className="rdgt-wave" ref={waveRef} />}
    </span>
  )
}

/** Focus discipline: the panel takes focus on open, the trigger regains it on close. */
function useGateFocusChain(
  open: boolean,
  panelRef: { current: HTMLDivElement | null },
  triggerRef: { current: HTMLButtonElement | null },
): void {
  const wasOpen = useRef(false)
  useEffect(() => {
    if (open) {
      wasOpen.current = true
      panelRef.current?.focus()
    } else if (wasOpen.current) {
      wasOpen.current = false
      triggerRef.current?.focus()
    }
  }, [open, panelRef, triggerRef])
}

/** Open-task locator list inside a gate panel (read-only jump to the task card). */
function GateWaitList({ waiting, t }: {
  waiting: GoalTreeBridgeTaskView[]
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  return (
    <div className="rdgt-gateWait">
      <span className="rdgt-rowLabel">{t('bridge.gateWaiting')}</span>
      {waiting.length === 0
        ? <span className="rdgt-gateValue">{t('bridge.gateWaitingNone')}</span>
        : waiting.map(task => (
          <button
            key={task.taskId}
            type="button"
            className="rdgt-locate"
            onClick={() => { locateTask(task.taskId) }}
          >
            {t('bridge.roundStatus')
              .replace('{id}', String(task.taskId).padStart(2, '0'))
              .replace('{title}', task.title)
              .replace('{status}', `${task.doneCount}/${task.workNodeIds.length} ${t('count.done')}`)}
          </button>
        ))}
    </div>
  )
}

/** The opened acceptance-record panel (status/verdict/note/ledger/waiting + close). */
function BridgeGatePanel({ gate, panelId, status, scopeLabel, kindLabel, waiting, panelRef, onClose, t }: {
  gate: GoalTreeBridgeGateView
  panelId: string
  status: string
  scopeLabel: string
  kindLabel: string
  waiting: GoalTreeBridgeTaskView[]
  panelRef: { current: HTMLDivElement | null }
  onClose: () => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  return (
    <div
      id={panelId}
      ref={panelRef}
      className="rdgt-gatePanel"
      role="region"
      aria-label={t('bridge.gatePanel').replace('{scope}', scopeLabel).replace('{kind}', kindLabel)}
      tabIndex={-1}
      onKeyDown={(event) => {
        if (event.key === 'Escape') {
          event.stopPropagation()
          onClose()
        }
      }}
    >
      <div className="rdgt-gateMeta">
        <span className="rdgt-rowLabel">{t('bridge.gateStatus')}</span>
        <span className="rdgt-gateValue">{status}</span>
        {gate.verdict !== null && (
          <span className="rdgt-gateValue">{t('bridge.gateVerdict')}: {gate.verdict}</span>
        )}
      </div>
      {gate.note !== null && (
        <div className="rdgt-gateMeta">
          <span className="rdgt-rowLabel">{t('bridge.gateNote')}</span>
          <span className="rdgt-gateValue">{gate.note}</span>
        </div>
      )}
      <div className="rdgt-gateNote">
        {gate.settledNote !== null && gate.settledNote !== '' ? gate.settledNote : t('bridge.gateNoNote')}
      </div>
      {gate.ledgerRefs.length > 0 && (
        <div className="rdgt-gateMeta">
          <span className="rdgt-rowLabel">{t('bridge.gateLedger')}</span>
          <span className="rdgt-gateValue">{gate.ledgerRefs.join(' · ')}</span>
        </div>
      )}
      <GateWaitList waiting={waiting} t={t} />
      <button type="button" className="rdgt-gateClose" onClick={onClose}>{t('bridge.gateClose')}</button>
    </div>
  )
}

/** A gate's open-task locator targets (unknown ids degrade to absent rows). */
function gateWaitingTasks(gate: GoalTreeBridgeGateView, tasks: Map<number, GoalTreeBridgeTaskView>): GoalTreeBridgeTaskView[] {
  return gate.waitingOnTaskIds
    .map(id => tasks.get(id))
    .filter((task): task is GoalTreeBridgeTaskView => task !== undefined)
}

/** The chip's accessible name: scope + kind + status (never a bare "已通过" label). */
function gateAriaText(scopeLabel: string, kindLabel: string, status: string, t: (key: GoalTreeKey) => string): string {
  return t('bridge.gateAria')
    .replace('{scope}', scopeLabel)
    .replace('{kind}', kindLabel)
    .replace('{status}', status)
}

/** The gate chip trigger button: native button, aria carries scope+kind+status. */
function GateChipTrigger({ triggerRef, visual, kindLabel, aria, panelId, open, scopeLabel, t, onToggle }: {
  triggerRef: { current: HTMLButtonElement | null }
  visual: { tone: StageTone; className: string }
  kindLabel: string
  aria: string
  panelId: string
  open: boolean
  scopeLabel: string
  t: (key: GoalTreeKey) => string
  onToggle: () => void
}): JSX.Element {
  return (
    <button
      type="button"
      ref={triggerRef}
      className="rdgt-gateChip"
      aria-expanded={open}
      aria-controls={panelId}
      aria-label={aria}
      title={`${aria} · ${t('bridge.gateOpen').replace('{scope}', scopeLabel).replace('{kind}', kindLabel)}`}
      onClick={onToggle}
    >
      <span className={`rdgt-gDot ${visual.className}`} aria-hidden />
      <span className="rdgt-gateName">{kindLabel}</span>
    </button>
  )
}

/**
 * One read-only acceptance record trigger (round or whole-tree). The chip is a
 * native button (Enter/Space opens), the panel takes focus on open and the
 * trigger regains it on Esc/close. The status rides the accessible name and
 * the icon — never a "已通过" text beside the label (D11).
 */
function BridgeGateChip({ gate, scopeLabel, kindLabel, tasks, byId, t }: {
  gate: GoalTreeBridgeGateView
  scopeLabel: string
  kindLabel: string
  tasks: Map<number, GoalTreeBridgeTaskView>
  byId: Map<string, GoalTreeNodeView>
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  const [open, setOpen] = useState(false)
  const triggerRef = useRef<HTMLButtonElement | null>(null)
  const panelRef = useRef<HTMLDivElement | null>(null)
  const gateNode = gate.nodeId === null ? undefined : byId.get(gate.nodeId)
  const visual = bridgeStatusVisual(gate.status)
  const status = statusText(gate.status, t)
  const aria = gateAriaText(scopeLabel, kindLabel, status, t)
  const panelId = `rdgt-gate-${gate.key}`
  useGateFocusChain(open, panelRef, triggerRef)
  const waiting = gateWaitingTasks(gate, tasks)
  return (
    <span
      className="rdgt-gateWrap"
      role={gateNode === undefined ? undefined : 'treeitem'}
      aria-level={gateNode === undefined ? undefined : (gateNode.depth ?? 0) + 1}
      data-node-id={gateNode?.id}
      data-parent={gateNode?.parent ?? undefined}
      data-depth={gateNode?.depth}
      data-status={gateNode?.status ?? gate.status}
      data-node-type={gateNode?.type ?? undefined}
    >
      <GateChipTrigger
        triggerRef={triggerRef}
        visual={visual}
        kindLabel={kindLabel}
        aria={aria}
        panelId={panelId}
        open={open}
        scopeLabel={scopeLabel}
        t={t}
        onToggle={() => { setOpen(value => !value) }}
      />
      {open && (
        <BridgeGatePanel
          gate={gate}
          panelId={panelId}
          status={status}
          scopeLabel={scopeLabel}
          kindLabel={kindLabel}
          waiting={waiting}
          panelRef={panelRef}
          onClose={() => { setOpen(false) }}
          t={t}
        />
      )}
    </span>
  )
}

/** One unmet prerequisite of a task card (the task may be unknown on legacy runs). */
interface WaitDep {
  id: number
  task: GoalTreeBridgeTaskView | undefined
}

/** The task card header: id/title/counts + wait reason + collapse toggle. */
function TaskCardHead({ task, container, doneText, waitDeps, collapsed, onToggle, t }: {
  task: GoalTreeBridgeTaskView
  container: GoalTreeNodeView | undefined
  doneText: string
  waitDeps: WaitDep[]
  collapsed: boolean
  onToggle: () => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  const firstWait = waitDeps[0]
  const firstWaitTitle = firstWait === undefined ? '' : firstWait.task?.title ?? t('st.unknown')
  const total = task.workNodeIds.length
  return (
    <div
      className="rdgt-taskHead"
      role="treeitem"
      aria-level={(container?.depth ?? 1) + 1}
      data-node-id={task.containerId ?? undefined}
      data-parent={container?.parent ?? 'null'}
      data-depth={container?.depth ?? 1}
      data-status={container?.status ?? 'pending'}
      data-node-type={container?.type ?? undefined}
      aria-label={t('bridge.taskAria')
        .replace('{id}', String(task.taskId))
        .replace('{title}', task.title)
        .replace('{done}', String(task.doneCount))
        .replace('{total}', String(total))}
      title={`${task.title} · ${doneText}`}
    >
      <span className="rdgt-taskIdx">{String(task.taskId).padStart(2, '0')}</span>
      {container !== undefined && container.type !== null && container.type !== '' && (
        <span className="rdgt-typeTag">{`{${container.type}}`}</span>
      )}
      <span className="rdgt-taskTitle">{task.title}</span>
      <span className="rdgt-taskCounts" title={doneText}>{doneText}</span>
      {task.prunedCount > 0 && (
        <span className="rdgt-taskPruned">{t('bridge.prunedCount').replace('{n}', String(task.prunedCount))}</span>
      )}
      {waitDeps.length > 0 && (
        <span className="rdgt-taskBlocked">
          {t('bridge.wait').replace('{id}', String(firstWait.id).padStart(2, '0')).replace('{title}', firstWaitTitle)}
        </span>
      )}
      <button
        type="button"
        className="rdgt-taskToggle"
        aria-expanded={!collapsed}
        aria-label={collapsed ? t('bridge.taskToggleOn') : t('bridge.taskToggleOff')}
        title={collapsed ? t('bridge.taskToggleOn') : t('bridge.taskToggleOff')}
        onClick={onToggle}
      >
        {collapsed ? '▸' : '▾'}
      </button>
    </div>
  )
}

/** The task card's wait reason line: each unmet prerequisite with a locator. */
function TaskWaitDeps({ waitDeps, t }: {
  waitDeps: WaitDep[]
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  return (
    <p className="rdgt-why">
      {t('bridge.needDeps')}
      {waitDeps.map((dep, index) => (
        <span key={dep.id}>
          {index > 0 ? ' · ' : ''}
          {dep.task === undefined
            ? <span className="rdgt-gateValue">{String(dep.id).padStart(2, '0')} · {t('st.unknown')}</span>
            : (
              <button type="button" className="rdgt-locate" onClick={() => { locateTask(dep.id) }}>
                {t('bridge.roundStatus')
                  .replace('{id}', String(dep.id).padStart(2, '0'))
                  .replace('{title}', dep.task.title)
                  .replace('{status}', `${dep.task.doneCount}/${dep.task.workNodeIds.length} ${t('count.done')}`)}
              </button>
            )}
        </span>
      ))}
    </p>
  )
}

/** The fixed DESIGN → IMPL → VERIFY rail with its two connectors. */
function TaskStageRail({ task, byId, t, onOpenNode }: {
  task: GoalTreeBridgeTaskView
  byId: Map<string, GoalTreeNodeView>
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  const slotsOf = (stage: BridgeStageName): GoalTreeNodeView[] =>
    task.stageNodeIds[stage].map(id => byId.get(id)).filter(isGoalTreeNode)
  const hasClaimed = (stage: BridgeStageName): boolean => slotsOf(stage).some(node => node.status === 'claimed')
  const stageComplete = (stage: BridgeStageName): boolean => {
    const slots = slotsOf(stage)
    return slots.length > 0 && slots.every(node => node.status === 'done' || node.status === 'pruned')
  }
  return (
    <div className="rdgt-rail">
      <BridgeStageColumn stage="DESIGN" nodeIds={task.stageNodeIds.DESIGN} byId={byId} taskId={task.taskId} t={t} onOpenNode={onOpenNode} />
      <BridgeConnector active={hasClaimed('DESIGN')} done={stageComplete('DESIGN')} />
      <BridgeStageColumn stage="IMPL" nodeIds={task.stageNodeIds.IMPL} byId={byId} taskId={task.taskId} t={t} onOpenNode={onOpenNode} />
      <BridgeConnector active={hasClaimed('IMPL')} done={stageComplete('IMPL')} />
      <BridgeStageColumn stage="VERIFY" nodeIds={task.stageNodeIds.VERIFY} byId={byId} taskId={task.taskId} t={t} onOpenNode={onOpenNode} />
    </div>
  )
}

/** The honest "阶段未知" bucket: unresolved slots stay visible, never guessed. */
function UnknownStageSlots({ task, byId, t, onOpenNode }: {
  task: GoalTreeBridgeTaskView
  byId: Map<string, GoalTreeNodeView>
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  return (
    <div className="rdgt-unknownStage">
      <span className="rdgt-rowLabel">{t('bridge.unknownSlots')}</span>
      {task.stageNodeIds.UNKNOWN.map(id => byId.get(id)).filter(isGoalTreeNode).map(node => (
        <BridgeSlot key={node.id} node={node} taskId={task.taskId} stage="UNKNOWN" t={t} onOpenNode={onOpenNode} />
      ))}
    </div>
  )
}

/** One task card: count + wait reason, then the fixed three-stage rail. */
function BridgeTaskCard({ task, byId, tasks, t, collapsed, onToggle, onOpenNode }: {
  task: GoalTreeBridgeTaskView
  byId: Map<string, GoalTreeNodeView>
  tasks: Map<number, GoalTreeBridgeTaskView>
  t: (key: GoalTreeKey) => string
  collapsed: boolean
  onToggle: () => void
  onOpenNode: OpenNode
}): JSX.Element {
  const container = task.containerId === null ? undefined : byId.get(task.containerId)
  const total = task.workNodeIds.length
  const doneText = total === 0
    ? t('bridge.taskNoSlot')
    : t('bridge.taskDone').replace('{done}', String(task.doneCount)).replace('{total}', String(total))
  const waitDeps: WaitDep[] = task.unmetDepTaskIds.map(id => ({ id, task: tasks.get(id) }))
  return (
    <article className="rdgt-taskCard" id={`rdgt-task-${task.taskId}`} data-task-id={task.taskId} tabIndex={-1}>
      <TaskCardHead task={task} container={container} doneText={doneText} waitDeps={waitDeps} collapsed={collapsed} onToggle={onToggle} t={t} />
      {!collapsed && (
        <>
          {waitDeps.length > 0 && <TaskWaitDeps waitDeps={waitDeps} t={t} />}
          <TaskStageRail task={task} byId={byId} t={t} onOpenNode={onOpenNode} />
          {task.stageNodeIds.UNKNOWN.length > 0 && <UnknownStageSlots task={task} byId={byId} t={t} onOpenNode={onOpenNode} />}
        </>
      )}
    </article>
  )
}

/** Immutable toggle: returns a new set with `value` flipped. */
function toggledSet<T>(previous: ReadonlySet<T>, value: T): Set<T> {
  const next = new Set(previous)
  if (next.has(value)) next.delete(value)
  else next.add(value)
  return next
}

/** The bridge view's toolbar: the honest rounds note + collapse/expand controls. */
function BridgeViewBar({ t, onCollapseAll, onExpandAll }: {
  t: (key: GoalTreeKey) => string
  onCollapseAll: () => void
  onExpandAll: () => void
}): JSX.Element {
  return (
    <div className="rdgt-bridgeBar">
      <span className="rdgt-bridgeHint">{t('bridge.roundNote')}</span>
      <button type="button" className="rdgt-treeToggle" onClick={onCollapseAll}><DockIcon name="fold" />{t('tree.collapseAll')}</button>
      <button type="button" className="rdgt-treeToggle" onClick={onExpandAll}><DockIcon name="unfold" />{t('tree.expandAll')}</button>
    </div>
  )
}

/** The goal root row above the rounds (type=goal, depth 0). */
function BridgeGoalRow({ goalNode, onOpenNode }: { goalNode: GoalTreeNodeView; onOpenNode: OpenNode }): JSX.Element {
  return (
    <div
      className="rdgt-goalRow"
      role="treeitem"
      aria-level={1}
      tabIndex={0}
      data-node-id={goalNode.id}
      data-parent="null"
      data-depth={0}
      data-status={goalNode.status}
      data-node-type={goalNode.type ?? undefined}
      title={goalNode.task ?? goalNode.title}
      onClick={() => { onOpenNode(goalNode) }}
      onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); onOpenNode(goalNode) } }}
    >
      <span className="rdgt-goalGlyph" aria-hidden>◎</span>
      <span className="rdgt-goalText">{goalNode.title}</span>
    </div>
  )
}

/** Collapsed-round summary sentence (task/active/waiting counts). */
function bridgeRoundSummary(round: GoalTreeBridgeRoundView, byId: Map<string, GoalTreeNodeView>, t: (key: GoalTreeKey) => string): string {
  const tasks = round.tasks
  const done = tasks.filter(task => task.workNodeIds.length > 0 && task.doneCount === task.workNodeIds.length).length
  const active = tasks.filter(task => task.workNodeIds.some(id => {
    const status = byId.get(id)?.status
    return status === 'claimed' || status === 'reported'
  })).length
  const waiting = tasks.filter(task => task.unmetDepTaskIds.length > 0).length
  return t('bridge.roundSummary')
    .replace('{tasks}', String(tasks.length))
    .replace('{done}', String(done))
    .replace('{active}', String(active))
    .replace('{waiting}', String(waiting))
}

/** One round's header: title toggle + its [集成联调, 集成验收] gate chips. */
function RoundHead({ round, collapsed, roundTitle, taskById, byId, onToggle, t }: {
  round: GoalTreeBridgeRoundView
  collapsed: boolean
  roundTitle: string
  taskById: Map<number, GoalTreeBridgeTaskView>
  byId: Map<string, GoalTreeNodeView>
  onToggle: () => void
  t: (key: GoalTreeKey) => string
}): JSX.Element {
  return (
    <div className="rdgt-roundHead">
      <button
        type="button"
        className="rdgt-roundToggle"
        aria-expanded={!collapsed}
        aria-label={t('bridge.roundAria').replace('{n}', String(round.round))}
        title={collapsed ? t('bridge.roundExpand') : t('bridge.roundCollapse')}
        onClick={onToggle}
      >
        <span aria-hidden>{collapsed ? '▸' : '▾'}</span>
        <b className="rdgt-roundTitle">{roundTitle}</b>
      </button>
      <div className="rdgt-roundGates">
        {round.gates.map(gate => (
          <BridgeGateChip
            key={gate.key}
            gate={gate}
            scopeLabel={roundTitle}
            kindLabel={gate.kind === 'integrate' ? t('bridge.gate.integrate') : t('bridge.gate.accept')}
            tasks={taskById}
            byId={byId}
            t={t}
          />
        ))}
      </div>
    </div>
  )
}

/** One dependency round: its gate header, then its task cards (or the summary). */
function BridgeRoundSection({ round, collapsed, collapsedTasks, taskById, byId, onToggleRound, onToggleTask, t, onOpenNode }: {
  round: GoalTreeBridgeRoundView
  collapsed: boolean
  collapsedTasks: ReadonlySet<number>
  taskById: Map<number, GoalTreeBridgeTaskView>
  byId: Map<string, GoalTreeNodeView>
  onToggleRound: (round: number) => void
  onToggleTask: (taskId: number) => void
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  const roundTitle = t('bridge.round').replace('{n}', String(round.round))
  return (
    <section className="rdgt-round" data-round={round.round}>
      <RoundHead
        round={round}
        collapsed={collapsed}
        roundTitle={roundTitle}
        taskById={taskById}
        byId={byId}
        onToggle={() => { onToggleRound(round.round) }}
        t={t}
      />
      {collapsed
        ? <div className="rdgt-roundSummary">{bridgeRoundSummary(round, byId, t)}</div>
        : round.tasks.map(task => (
          <BridgeTaskCard
            key={task.taskId}
            task={task}
            byId={byId}
            tasks={taskById}
            t={t}
            collapsed={collapsedTasks.has(task.taskId)}
            onToggle={() => { onToggleTask(task.taskId) }}
            onOpenNode={onOpenNode}
          />
        ))}
    </section>
  )
}

/** The whole-tree gate section (its accept container carries the structure markers). */
function TreeGatesSection({ gates, treeContainer, taskById, byId, t, onOpenNode }: {
  gates: GoalTreeBridgeGateView[]
  treeContainer: GoalTreeNodeView | undefined
  taskById: Map<number, GoalTreeBridgeTaskView>
  byId: Map<string, GoalTreeNodeView>
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  return (
    <section className="rdgt-treeGates">
      <div
        className="rdgt-roundHead"
        role={treeContainer === undefined ? undefined : 'treeitem'}
        tabIndex={treeContainer === undefined ? undefined : 0}
        aria-level={treeContainer === undefined ? undefined : (treeContainer.depth ?? 0) + 1}
        data-node-id={treeContainer?.id}
        data-parent={treeContainer?.parent ?? undefined}
        data-depth={treeContainer?.depth}
        data-status={treeContainer?.status}
        data-node-type={treeContainer?.type ?? undefined}
        title={treeContainer?.title}
        onClick={treeContainer === undefined ? undefined : () => { onOpenNode(treeContainer) }}
        onKeyDown={treeContainer === undefined ? undefined : (event) => {
          if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); onOpenNode(treeContainer) }
        }}
      >
        <b className="rdgt-roundTitle">{t('bridge.treeGates')}</b>
        {treeContainer !== undefined && treeContainer.type !== null && treeContainer.type !== '' && (
          <span className="rdgt-typeTag">{`{${treeContainer.type}}`}</span>
        )}
        <div className="rdgt-roundGates">
          {gates.map(gate => (
            <BridgeGateChip
              key={gate.key}
              gate={gate}
              scopeLabel={t('bridge.treeGates')}
              kindLabel={gate.kind === 'integrate' ? t('bridge.gate.treeIntegrate') : t('bridge.gate.treeAccept')}
              tasks={taskById}
              byId={byId}
              t={t}
            />
          ))}
        </div>
      </div>
    </section>
  )
}

/** One direct-goal orphan row (outside every task card / gate container). */
function OrphanRow({ node, t, onOpenNode }: {
  node: GoalTreeNodeView
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  const visual = bridgeStatusVisual(node.status)
  const blocked = nodeBlockedBy(node)
  return (
    <div
      className={`rdgt-orphanRow ${visual.className}`}
      role="treeitem"
      tabIndex={0}
      aria-level={(node.depth ?? 0) + 1}
      data-node-id={node.id}
      data-parent={node.parent ?? 'null'}
      data-depth={node.depth ?? 0}
      data-status={node.status}
      data-node-type={node.type ?? undefined}
      title={node.task ?? node.title}
      onClick={() => { onOpenNode(node) }}
      onKeyDown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); onOpenNode(node) } }}
    >
      <span className="rdgt-slotGlyph" aria-hidden><span className={`rdgt-sdDot rdgt-sd-${visual.tone}`} /></span>
      <span className="rdgt-orphanId">{node.id}</span>
      <span className="rdgt-orphanTitle">{node.title}</span>
      {node.claimedBy !== null && <span className="rdgt-itemWorker">@{node.claimedBy}</span>}
      {blocked.length > 0 && <span className="rdgt-slotBlocked">{t('blocked')} ← {blocked.join('+')}</span>}
    </div>
  )
}

/** The "直属目标 · 独立节点" section: direct-goal nodes that fit no card. */
function OrphanSection({ orphanNodeIds, byId, t, onOpenNode }: {
  orphanNodeIds: string[]
  byId: Map<string, GoalTreeNodeView>
  t: (key: GoalTreeKey) => string
  onOpenNode: OpenNode
}): JSX.Element {
  return (
    <section className="rdgt-orphans">
      <div className="rdgt-roundHead"><b className="rdgt-roundTitle">{t('bridge.orphans')}</b></div>
      <div className="rdgt-orphanList">
        {orphanNodeIds.map(id => byId.get(id)).filter(isGoalTreeNode).map(node => (
          <OrphanRow key={node.id} node={node} t={t} onOpenNode={onOpenNode} />
        ))}
      </div>
    </section>
  )
}

/**
 * The bridge task-card tree (rounds → tasks → stage rail + gate records).
 * Rounds come from task-level prerequisites (a topological grouping, never the
 * engine's round counter); a run with no bridge payload never mounts this view.
 */
function BridgeTree({ run, t, onOpenNode = () => {} }: {
  run: GoalTreeRunView
  t: (key: GoalTreeKey) => string
  onOpenNode?: OpenNode
}): JSX.Element {
  const bridge = run.bridge ?? null
  const nodes = Array.isArray(run.nodes) ? run.nodes : []
  const byId = new Map(nodes.map(node => [node.id, node]))
  const [collapsedRounds, setCollapsedRounds] = useState<Set<number>>(() => new Set<number>())
  const [collapsedTasks, setCollapsedTasks] = useState<Set<number>>(() => new Set<number>())
  const taskById = new Map<number, GoalTreeBridgeTaskView>()
  for (const round of bridge?.rounds ?? []) for (const task of round.tasks) taskById.set(task.taskId, task)
  if (bridge === null || bridge.rounds.length === 0) return <NodeList run={run} t={t} onOpenNode={onOpenNode} />
  const goalNode = nodes.find(node => node.parent === null)
  const treeContainer = bridge.treeContainerId === null ? undefined : byId.get(bridge.treeContainerId)
  const toggleRound = (round: number): void => { setCollapsedRounds(previous => toggledSet(previous, round)) }
  const toggleTask = (taskId: number): void => { setCollapsedTasks(previous => toggledSet(previous, taskId)) }
  const collapseAll = (): void => {
    setCollapsedRounds(new Set(bridge.rounds.map(round => round.round)))
    setCollapsedTasks(new Set(taskById.keys()))
  }
  const expandAll = (): void => {
    setCollapsedRounds(new Set<number>())
    setCollapsedTasks(new Set<number>())
  }
  return (
    <div className="rdgt-bridge">
      <BridgeViewBar t={t} onCollapseAll={collapseAll} onExpandAll={expandAll} />
      {goalNode !== undefined && <BridgeGoalRow goalNode={goalNode} onOpenNode={onOpenNode} />}
      {bridge.rounds.map(round => (
        <BridgeRoundSection
          key={round.round}
          round={round}
          collapsed={collapsedRounds.has(round.round)}
          collapsedTasks={collapsedTasks}
          taskById={taskById}
          byId={byId}
          onToggleRound={toggleRound}
          onToggleTask={toggleTask}
          t={t}
          onOpenNode={onOpenNode}
        />
      ))}
      <TreeGatesSection gates={bridge.gates} treeContainer={treeContainer} taskById={taskById} byId={byId} t={t} onOpenNode={onOpenNode} />
      {bridge.orphanNodeIds.length > 0 && <OrphanSection orphanNodeIds={bridge.orphanNodeIds} byId={byId} t={t} onOpenNode={onOpenNode} />}
    </div>
  )
}
 /**
 * One document chip (node-doc-links): existing docs open through the
 * Sidebar's document tab — the same resource-address channel the chat view's
 * own file references use (ctx.sidebarRight.openResource); a doc the archive
 * does not carry yet (design pending) renders disabled with a "not produced"
 * marker instead of a dead click.
 */
function DocChip({ doc, open, t }: { doc: DocLinkView; open: (abs: string) => void; t: (key: GoalTreeKey) => string }) {
  if (!doc.exists) {
    return <span className="rdgt-doc" data-missing="1" title={doc.abs}>{doc.rel} · {t('docs.missing')}</span>
  }
  return (
    <button
      type="button"
      className="rdgt-doc"
      title={`${t('docs.open')}: ${doc.abs}`}
      onClick={() => { open(doc.abs) }}
    >
      {doc.rel}
    </button>
  )
}

/** Latest report detail, shown in the toolbar's shared expansion area. */
function ReportDigestBlock({ report, t, openDoc = () => {} }: {
  report: ReportDigestView
  t: (key: GoalTreeKey) => string
  openDoc?: (abs: string) => void
}) {
  return (
    <div className="rdgt-reportBody">
      <div className="rdgt-row">
        <span className="rdgt-rowLabel">{t('report.digest')}</span>
        <span className="rdgt-rowText">{report.summary || t('report.none')}</span>
      </div>
      <div className="rdgt-row">
        <span className="rdgt-rowLabel">{t('report.verdict')}</span>
        <span className="rdgt-rowText">{report.verdict ?? '—'}{report.confidence != null ? ` · ${t('report.confidence')} ${report.confidence}` : ''}</span>
      </div>
      {report.verification != null && (
        <div className="rdgt-row" title={report.verification}>
          <span className="rdgt-rowLabel">{t('report.verified')}</span>
          <span className="rdgt-rowText">{report.verification}</span>
        </div>
      )}
      {report.fullReport != null && (
        <div className="rdgt-row">
          <span className="rdgt-rowLabel">{t('dock.report')}</span>
          <DocChip doc={report.fullReport} open={openDoc} t={t} />
        </div>
      )}
      {report.citations?.length > 0 && (
        <div className="rdgt-row rdgt-rowWrap">
          <span className="rdgt-rowLabel">{t('report.citations')}</span>
          {report.citations.map(doc => <DocChip key={doc.abs} doc={doc} open={openDoc} t={t} />)}
        </div>
      )}
      {report.reworkReports?.length > 0 && (
        <div className="rdgt-row rdgt-rowWrap">
          <span className="rdgt-rowLabel">{t('report.rework')}</span>
          {report.reworkReports.map(doc => <DocChip key={doc.abs} doc={doc} open={openDoc} t={t} />)}
        </div>
      )}
    </div>
  )
}

/** The worker bar's status badge text + data-mine marker. */
function workerBadge(node: GoalTreeNodeView, t: (key: GoalTreeKey) => string): { text: string; data: string } {
  if (node.status === 'claimed') return { text: t('mine.claimed'), data: '1' }
  if (node.status === 'reported') return { text: t('mine.reported'), data: '2' }
  if (node.status === 'done') return { text: t('mine.done'), data: '3' }
  if (node.status === 'pruned') return { text: t('mine.pruned'), data: '0' }
  return { text: t('mine.pending'), data: '0' }
}

const dockIcons = {
  fold: 'M7 4l5 5 5-5 M7 20l5-5 5 5',
  unfold: 'M7 9l5-5 5 5 M7 15l5 5 5-5',
  tree: 'M9 3h6v5H9z M12 8v4 M5 16v-4h14v4 M2 16h6v5H2z M16 16h6v5h-6z',
  report: 'M5 3h10l4 4v14H5z M14 3v5h5 M9 14l2 2 4-5',
  command: 'M3 4h18v16H3z M7 9l3 3-3 3 M13 15h4',
  files: 'M2 6h8l2 2h10v12H2z M2 11h20',
  compare: 'M3 5h18v14H3z M12 5v14 M6 9h3 M15 9h3',
  up: 'M6 15l6-6 6 6',
  node: 'M12 2l9 5v10l-9 5-9-5V7z M3 7l9 5 9-5 M12 12v10',
}

function DockIcon({ name }: { name: keyof typeof dockIcons }) {
  return <svg width="15" height="15" aria-hidden="true" viewBox="0 0 24 24" fill="none"
    stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round">
    <path d={dockIcons[name]} />
  </svg>
}

type DockPanel = 'tree' | 'report' | 'command' | 'files'

/** Single-line shortcuts. The files drawer always has the full task-scoped list. */
function dockFiles(docs: NodeDocsView) {
  if (docs.stage === 'UX') return designGroups(docs.mockups).flatMap(({ group }) => group)
  const final = docs.mockups.find(doc => /(?:^|\/)final\.html$/.test(doc.rel))
  return [
    ...(docs.requirement ? [docs.requirement] : []), ...(final ? [final] : []),
    ...docs.designs, ...docs.mockups.filter(doc => doc !== final),
  ]
}

function QuickFiles({ files, t, openDoc }: {
  files: DocLinkView[]
  t: (key: GoalTreeKey) => string
  openDoc: (abs: string) => void
}) {
  return (
    <div className="rdgt-quickFiles">
      {files.slice(0, 5).map((doc, i) => {
        const compare = doc.kind === 'gallery'
        const label = compare ? t('ux.gallery') : doc.label || doc.rel.split('/').pop()
        return (
          <button key={doc.abs} type="button" className="rdgt-quickFile" data-kind={doc.kind}
            title={doc.rel} disabled={!doc.exists} onClick={() => openDoc(doc.abs)}>
            {compare && <DockIcon name="compare" />}
            {doc.kind === 'variant' && <span aria-hidden>{i + (files[0]?.kind === 'gallery' ? 0 : 1)}</span>}
            <span>{label}</span>
            {!doc.exists && <span>{t('docs.missing')}</span>}
          </button>
        )
      })}
    </div>
  )
}

function WorkerDocsBody({ docs, t, openDoc }: {
  docs: NodeDocsView
  t: (key: GoalTreeKey) => string
  openDoc: (abs: string) => void
}): JSX.Element {
  if (docs.stage === 'UX') return <UxDesigns docs={docs} onOpenDoc={openDoc} t={t} />
  return (
    <>
      {docs.requirement !== null && (
        <div className="rdgt-row">
          <span className="rdgt-rowLabel">{t('mine.req')}</span>
          <DocChip doc={docs.requirement} open={openDoc} t={t} />
        </div>
      )}
      {docs.designs.length > 0 && (
        <div className="rdgt-row rdgt-rowWrap">
          <span className="rdgt-rowLabel">{t('mine.design')}</span>
          {docs.designs.map(doc => <DocChip key={doc.abs} doc={doc} open={openDoc} t={t} />)}
        </div>
      )}
      {docs.mockups.length > 0 && (
        <div className="rdgt-row rdgt-rowWrap">
          <span className="rdgt-rowLabel">{t('mine.mockup')}</span>
          {docs.mockups.map(doc => <DocChip key={doc.abs} doc={doc} open={openDoc} t={t} />)}
        </div>
      )}
    </>
  )
}

function activeNodeCount(counts: GoalTreeRunView['counts']) {
  return (counts.pending ?? 0) + (counts.claimed ?? 0) + (counts.reported ?? 0) + (counts.done ?? 0)
}

/** The dock shows one node and at most one expanded surface at a time. */
export function WorkerNodeBar({ run, node, t, openDoc = () => {}, onOpenNode = () => {} }: {
  run: GoalTreeRunView
  node: GoalTreeNodeView
  t: (key: GoalTreeKey) => string
  /** Opens one absolute doc path (bound to the dock's Session in GoalTreeDock). */
  openDoc?: (abs: string) => void
  /** Opens one node's detail float (bound in the plugin's apply scope). */
  onOpenNode?: OpenNode
}) {
  ensureCss()
  const [panel, setPanel] = useState<DockPanel | null>(null)
  const badge = run.waiting?.includes(node.id)
    ? { text: t('mine.upstream'), data: '0' }
    : workerBadge(node, t)
  const docs = node.docs ?? null
  const ux = docs?.stage === 'UX'
  const nodesUsed = run.counts ? activeNodeCount(run.counts) : 0
  const files = docs ? dockFiles(docs) : []
  const count = files.length
  const finished = node.status === 'reported' || node.status === 'done'
  const report = finished ? node.report : null
  const goal = docs?.goal || node.task || run.goal || node.title
  const digest = panel !== 'report' && report?.summary
  const summary = digest || goal
  const role = docs?.stage || node.role?.toUpperCase() || t('mine')
  const command = t('task.reportNext').replace('{run}', run.runId).replace('{worker}', node.claimedBy ?? '?')
  const action = (name: DockPanel, label: string, title = label) => (
    <button type="button" className="rdgt-action" data-panel={name} title={title}
      aria-label={title} aria-expanded={panel === name}
      onClick={() => setPanel(current => current === name ? null : name)}>
      <DockIcon name={name} />
      <span>{label}</span>
      {name === 'files' ? <b>{count}</b> : <DockIcon name="up" />}
    </button>
  )

  return (
    <div className="rdgt-dock" data-rdd-goal-tree="" data-view="worker">
      <div className="rdgt-card">
        <div className="rdgt-toolbar">
          <button type="button" className="rdgt-head" title={[node.title, goal, run.goal, run.runId].join('\n')}
            onClick={() => onOpenNode(node)}>
            <span className="rdgt-title"><DockIcon name="node" />{role}</span>
            <span className="rdgt-run">{node.id}</span>
            <span className="rdgt-goal">{node.title}</span>
            <span className="rdgt-badge" data-mine={badge.data}
              title={node.status === 'reported' ? t('task.reportedHint') : badge.text}>{badge.text}</span>
            {run.goal && run.goal !== goal && run.goal !== node.title &&
              <span className="rdgt-project" title={run.runId}>{run.goal}</span>}
            {nodesUsed > 0 && (
              <span className="rdgt-progress">
                <span aria-hidden><i style={{ width: 100 * (run.counts.done ?? 0) / nodesUsed + '%' }} /></span>
                {t('count.done')} {run.counts.done ?? 0}/{nodesUsed}
              </span>
            )}
            {node.claimedBy && <span className="rdgt-owner" title={node.claimedBy}>@{node.claimedBy}</span>}
            <span className="rdgt-roundInfo">{t('round')} {run.roundsUsed}/{run.maxRounds}</span>
          </button>
          <div className="rdgt-actions">
            {node.status === 'claimed' && action('command', t('dock.command'))}
            {finished && !report && (
              <button type="button" className="rdgt-action" title={t('dock.report')} aria-label={t('dock.report')}
                onClick={() => onOpenNode(node)}>
                <DockIcon name="report" /><span>{t('dock.report')}</span>
              </button>
            )}
            {report && action('report', t('dock.report'), t(panel === 'report' ? 'report.collapse' : 'report.expand'))}
            {action('tree', t('title'), t(panel === 'tree' ? 'fulltree.hide' : 'fulltree'))}
          </div>
        </div>
        <div className="rdgt-context">
          <span className="rdgt-brief" title={summary}>
            <span>{t(digest ? 'report.digest' : docs ? 'mine.goal' : 'task')}</span>
            {summary}
          </span>
          {docs && (ux || count > 0) && (
            <>
              {count > 0 && panel !== 'files' && <QuickFiles files={files} t={t} openDoc={openDoc} />}
              {action('files', t(ux ? 'ux.title' : 'dock.files'))}
            </>
          )}
        </div>
        {panel === 'command' && node.status === 'claimed' && (
          <div className="rdgt-body"><code className="rdgt-command">{command}</code></div>
        )}
        {panel === 'report' && report && (
          <div className="rdgt-body">
            {node.status === 'reported' && <div className="rdgt-hint" data-kind="reported">{t('task.reportedHint')}</div>}
            <ReportDigestBlock report={report} t={t} openDoc={openDoc} />
          </div>
        )}
        {panel === 'files' && docs && (
          <div className="rdgt-body"><WorkerDocsBody docs={docs} t={t} openDoc={openDoc} /></div>
        )}
        {panel === 'tree' && (run.bridge != null
          ? <BridgeTree run={run} t={t} onOpenNode={onOpenNode} />
          : <NodeList run={run} t={t} onOpenNode={onOpenNode} />)}
      </div>
    </div>
  )
}

/** Unfinished, blocked work nodes — the header-level "which branches are stuck" signal. */
function countBlockedNodes(nodes: readonly GoalTreeNodeView[] | undefined): number {
  return (Array.isArray(nodes) ? nodes : [])
    .filter(node => node.status !== 'done' && node.status !== 'pruned' && (Array.isArray(node.blockedBy) ? node.blockedBy : []).length > 0)
    .length
}

/** The run bar's header: posture, budget, census, blocked warning, goal, chevron. */
function GoalTreeHead({ run, t, expanded, running, counts, nodesUsed, hanging, blockedCount, onToggle }: {
  run: GoalTreeRunView
  t: (key: GoalTreeKey) => string
  expanded: boolean
  running: boolean
  counts: GoalTreeRunView['counts']
  nodesUsed: number
  hanging: boolean
  blockedCount: number
  onToggle: () => void
}): JSX.Element {
  return (
    <button
      type="button"
      className="rdgt-head rdgt-planHead"
      aria-expanded={expanded}
      aria-label={expanded ? t('collapse') : t('expand')}
      title={run.goal}
      onClick={onToggle}
    >
      <span className="rdgt-headLine">
        <span className="rdgt-title"><DockIcon name="node" />{t('title')}</span>
        <span className="rdgt-goal">{run.goal}</span>
        <span className="rdgt-badge" data-running={running ? '1' : '0'}>
          {running ? t('state.running') : (run.outcome ?? t('state.other'))}
        </span>
      </span>
      <span className="rdgt-headInfo">
        <span className="rdgt-run" title={run.runId}>{run.runId}</span>
        <span>{t('round')} {run.roundsUsed}/{run.maxRounds}{hanging ? '⏳' : ''}</span>
        <span>{t('nodes')} {nodesUsed}/{run.maxNodes}</span>
        <span className="rdgt-counts">
          <Count label={t('count.claimed')} status="claimed" value={counts.claimed} />
          <Count label={t('count.pending')} status="pending" value={counts.pending} />
          <Count label={t('count.reported')} status="reported" value={counts.reported} />
          <Count label={t('count.done')} status="done" value={counts.done} />
          {blockedCount > 0 && <span className="rdgt-blockedHead" title={t('blocked')}>{blockedCount}</span>}
        </span>
      </span>
      <span className="rdgt-action"><DockIcon name="tree" /><span>{t(expanded ? 'collapse' : 'expand')}</span><DockIcon name="up" /></span>
    </button>
  )
}

/**
 * The run bar: full-tree posture (Planner and plain sessions). A Planner
 * session additionally gets an inline settle/prune hint while any node is
 * reported but unsettled.
 */
export function GoalTreeBar({ run, t, isPlanner = false, onOpenNode = () => {} }: {
  run: GoalTreeRunView
  t: (key: GoalTreeKey) => string
  isPlanner?: boolean
  /** Opens one node's detail float (bound in the plugin's apply scope). */
  onOpenNode?: OpenNode
}) {
  ensureCss()
  const [expanded, setExpanded] = useState(false)
  const running = run.state === 'running'
  const counts = run.counts ?? { pending: 0, claimed: 0, reported: 0, done: 0, pruned: 0 }
  const nodesUsed = activeNodeCount(counts)
  const hanging = running && run.openRound !== null
  const verdictDue = isPlanner && (counts.reported ?? 0) > 0
  const jobs = run.direct ?? []
  const finished = (status: string) => ['done', 'failed', 'cancelled', 'blocked'].includes(status)
  const undelivered = jobs.filter(job => finished(job.status) && !job.delivered).length
  const waiting = run.waiting?.length ? t('dock.waiting') + ' · ' + run.waiting.join(', ') : ''
  const hint = verdictDue ? counts.reported + ' ' + t('planner.hint') : ''
  // Unfinished work waiting on depends_on: the header-level signal for the
  // overview requirement ("which branches are blocked"), row-level badges
  // carry the exact predecessors.
  const blockedCount = countBlockedNodes(run.nodes)

  return (
    <div className="rdgt-dock" data-rdd-goal-tree="" data-view={isPlanner ? 'planner' : 'plain'}>
      <div className="rdgt-card">
        <GoalTreeHead
          run={run}
          t={t}
          expanded={expanded}
          running={running}
          counts={counts}
          nodesUsed={nodesUsed}
          hanging={hanging}
          blockedCount={blockedCount}
          onToggle={() => { setExpanded(v => !v) }}
        />
        {(hint || waiting || jobs.length > 0) && (
          <div className="rdgt-notices">
            {hint && <span title={hint}>{hint}</span>}
            {waiting && <span title={waiting}>{waiting}</span>}
            {jobs.length > 0 && <span>{t('dock.direct')} {jobs.length} · {t('dock.undelivered')} {undelivered}</span>}
          </div>
        )}
        {expanded && jobs.length > 0 && (
          <div className="rdgt-directList">
            {jobs.map(job => (
              <div key={job.id} title={job.id + ' · ' + job.session}>
                {t('dock.direct')} {job.role} · {job.kind} · {job.status} · {job.id.slice(0, 9)}
                {finished(job.status) && ' · ' + t(job.delivered ? 'dock.delivered' : 'dock.undelivered')}
                <div>{job.result} {job.artifact}</div>
              </div>
            ))}
          </div>
        )}
        {expanded && (run.bridge !== undefined && run.bridge !== null ? <BridgeTree run={run} t={t} onOpenNode={onOpenNode} /> : <NodeList run={run} t={t} onOpenNode={onOpenNode} />)}
      </div>
    </div>
  )
}

/** Full props of the dock entry: session standard kit + global seat + the locale seat. */
export type GoalTreeDockProps = PropsRuntime<'conversation.input.dock'> & PropsLocale<'rddGoalTree'> & {
  /** Opens one absolute doc path through the sidebar of one Session; injected from ctx.sidebarRight in apply. */
  openDoc?: (sessionId: string, abs: string) => void
  /** Opens one node's detail float; injected from ctx.sidebarRight in apply (run id bound). */
  openNode?: (runId: string, nodeId: string, title: string) => void
}

/**
 * Dock adapter: resolves the dock's bound Session (the session-scoped standard
 * prop `sessionId` — the 0.2.x SessionListState dropped its `current` member,
 * and the slot renders per Session binding anyway, so the prop is the
 * authoritative identity), reads that Session's repository cwd from the list's
 * byId row (the Host list always carries one: session.create resolves
 * workspace path ?? request cwd ?? deployment default into the Session
 * header), polls the repository's runs, and picks the view through the gating
 * table in view-picker.ts — worker (this session claims a node) > planner
 * (this session created a run) > plain degradation (lead run without a
 * planner sidecar) > nothing. A planner/plain pick on a slim run backfills
 * its full detail once (plugin-perf L3) so the expandable tree
 * carries the task texts the summary payload omits.
 */
export function GoalTreeDock({ useSessions, sessionId, t, openDoc, openNode }: GoalTreeDockProps) {
  const cwd = useSessions(list => list.byId[sessionId]?.cwd)
  const picked = usePickedRun(cwd, sessionId)
  if (picked === undefined) return null
  const runId = picked.run.runId
  // The row opener binds this run: the address only ever names a node of the
  // run the dock already decided to show (run follows the session).
  const open = openNode === undefined
    ? undefined
    : (node: GoalTreeNodeView): void => { openNode(runId, node.id, node.title ?? '') }
  if (picked.node) {
    // The chip's opener is bound to the Session the dock renders in: the
    // sidebar address is session-scoped, so a Session-less dock opens nothing.
    const openDocBound = openDoc !== undefined
      ? (abs: string) => openDoc(sessionId, abs)
      : undefined
    return <WorkerNodeBar key={JSON.stringify([cwd, sessionId, runId, picked.node.id])} run={picked.run} node={picked.node} t={t} openDoc={openDocBound} onOpenNode={open} />
  }
  return <GoalTreeBar run={picked.run} t={t} isPlanner={picked.view === 'planner'} onOpenNode={open} />
}

// A native, non-modal popover reaches the top layer even in a clipped header.
// DSH owns the composer and the user's in-progress answer throughout.
type DesignHeaderProps = PropsRuntime<'conversation.session.header.utilities'> & PropsLocale<'rddGoalTree'> & {
  openDoc: (sessionId: string, abs: string) => void
}

function DesignHeader({ sessionId, useSessions, t, openDoc }: DesignHeaderProps) {
  const cwd = useSessions(list => list.byId[sessionId]?.cwd)
  const picked = usePickedRun(cwd, sessionId)
  const node = picked?.node
  if (!node || (node.docs?.stage ?? node.role?.toUpperCase()) !== 'UX') return null
  ensureCss()
  return (
    <DesignMenu key={JSON.stringify([cwd, sessionId, picked.run.runId, node.id])}
      nodeId={node.id} title={node.title ?? ''} docs={node.docs} t={t}
      refresh={picked.refresh} onOpenDoc={abs => openDoc(sessionId, abs)} />
  )
}

// ── plugin body ───────────────────────────────────────────────────────────────

/**
 * Component-encode one id or path segment, keeping `:` literal for drive
 * letters — the grammar of `@deepseek-ai/dsh-util-workspace-path`'s address
 * builders, inlined because a plugin bundle's require only reaches baseline
 * packages.
 */
function encodeAddressSegment(segment: string): string {
  return encodeURIComponent(segment).replace(/%3A/gi, ':')
}

/**
 * The `dsh-resource://file/session/<sessionId>/<path>` address the Sidebar's
 * document tab claims (backslashes normalized, leading `./` dropped).
 * @param sessionId - the Session whose Host workspace resolves the path.
 * @param path - absolute path.
 * @returns the resource address.
 */
function sessionFileAddress(sessionId: string, path: string): string {
  const normalized = path.replace(/\\/g, '/').replace(/^(?:\.\/)+/, '')
  return `dsh-resource://file/session/${encodeAddressSegment(sessionId)}/${normalized.split('/').map(encodeAddressSegment).join('/')}`
}

/**
 * Required services: the slot registry, the locale registry, the sidebar (doc
 * chips and the detail float's addressed opens go through
 * ctx.sidebarRight.openResource — the same resource-address channel the chat
 * view's own file references use), the tab-type registry (the float's stage
 * one), and the workspace navigator (jump to the claiming Worker Session).
 */
export const inject = ['slots', 'locale', 'sidebarRight', 'sidebarRightTabs', 'uiWorkspace']

/**
 * Whether the right sidebar exposes a readable open-tab inventory (a real
 * layout store). A unit/headless assembly that stubs the sidebar has none —
 * the detail open then falls back to the plain addressed float.
 * @param ctx - client root context.
 * @returns true when `ctx.sidebarRight.openTabs.getSnapshot` is callable.
 */
function hasTabInventory(ctx: ClientContext): boolean {
  return typeof ctx.sidebarRight.openTabs?.getSnapshot === 'function'
}

/**
 * The single open node-detail tab of the on-screen Session (D18: ONE panel,
 * content swapped in place — never one window per node). Read from the right
 * sidebar's open-tab inventory by KIND only, so a tab showing node A is what
 * node B's open replaces. Undefined when no detail tab is open, or when the
 * inventory is unavailable (a headless/unit assembly that stubs the sidebar);
 * the caller then keeps the plain addressed float.
 * @param ctx - client root context.
 * @returns the open tab's id and the node address it currently shows.
 */
function findNodeDetailTab(ctx: ClientContext): { tabId: TabId; contentId: string } | undefined {
  const inventory = ctx.sidebarRight.openTabs
  if (inventory === undefined || inventory === null || typeof inventory.getSnapshot !== 'function') return undefined
  const entries: unknown = inventory.getSnapshot()
  if (!Array.isArray(entries)) return undefined
  const sessionId = typeof ctx.sidebarRight.mounted?.getSnapshot === 'function'
    ? ctx.sidebarRight.mounted.getSnapshot()
    : undefined
  for (let index = entries.length - 1; index >= 0; index -= 1) {
    const entry = entries[index] as { kind?: unknown; contentId?: unknown; sessionId?: unknown; tabId?: unknown }
    if (entry === null || typeof entry !== 'object') continue
    if (entry.kind !== NODE_DETAIL_KIND) continue
    if (sessionId !== undefined && entry.sessionId !== sessionId) continue
    if (typeof entry.tabId === 'string' && typeof entry.contentId === 'string') {
      return { tabId: entry.tabId as TabId, contentId: entry.contentId }
    }
  }
  return undefined
}

/**
 * Open (or reveal) one node's detail float at D18's rectangle — ONE panel per
 * session (D18: content swaps in place; a second node must never stack a new
 * window over the first).
 *
 * DSH's addressed open takes no rectangle, and the only rect-bearing public
 * call (`sidebarRight.float`) floats a *docked* tab. So the FIRST open claims
 * the addressed tab docked and immediately hands it to a floating pane with the
 * D18 rectangle — synchronous commits inside one batch, so the docked step
 * never paints; the column's expanded state is restored if this open changed it.
 * A later open either REVEALS the same node (keeping the rectangle the user last
 * dragged/resized it to) or REPLACES the panel in place through the documented
 * `replaceTab` placement (same pane, same rectangle, no second window). Without
 * a readable layout inventory (unit assembly / a stub sidebar) the shipped
 * addressed float open is used instead: right carrier, default dockkit size.
 * @param ctx - client root context (sidebar face with the tab inventory).
 * @param runId - goal-tree run id.
 * @param nodeId - node id.
 * @param title - node title for the tab chip.
 */
export function openNodeDetail(ctx: ClientContext, runId: string, nodeId: string, title: string): void {
  const sidebar = ctx?.sidebarRight
  if (sidebar === undefined || sidebar === null) return
  const address = nodeDetailAddress(runId, nodeId, title)
  if (!hasTabInventory(ctx)) {
    sidebar.openResource(address, { kind: NODE_DETAIL_KIND, destination: 'float' })
    return
  }
  const rect = nodeDetailRect()
  const existing = findNodeDetailTab(ctx)
  if (existing === undefined) {
    // First panel: address the open, then hand the fresh tab its D18 rectangle.
    const wasExpanded = sidebar.isExpanded()
    sidebar.openResource(address, { kind: NODE_DETAIL_KIND })
    const opened = findNodeDetailTab(ctx)
    if (opened !== undefined) sidebar.float(opened.tabId, rect)
    if (!wasExpanded && sidebar.isExpanded()) sidebar.toggleExpanded()
    return
  }
  if (existing.contentId === address) {
    // Same node: reveal where it is. A floating panel keeps its own rectangle
    // (`float` no-ops); one the user docked is floated again at the D18 rect.
    sidebar.float(existing.tabId, rect)
    sidebar.openResource(address, { kind: NODE_DETAIL_KIND, destination: 'float' })
    return
  }
  // Another node: replace this single panel in place (same pane, same rect).
  sidebar.openResource(address, { kind: NODE_DETAIL_KIND, replaceTab: existing.tabId })
  const next = findNodeDetailTab(ctx)
  // `replaceTab` keeps a floating panel's geometry; this only floats the new tab
  // if the replaced one had been docked (or closed mid-open) — no-op otherwise.
  if (next !== undefined) sidebar.float(next.tabId, rect)
}

/**
 * Client plugin body: register the dictionaries, the dock entry, and the
 * node-detail float (tab type + keyed body).
 * @param ctx - client root context.
 */
export function apply(ctx: ClientContext): void {
  ensureCss()
  ctx.effect(() => ctx.locale.register(NS, { zh, en }), 'rdd-goal-tree: dictionaries')

  // Doc chips open in the Sidebar's document tab through the file resource
  // address — the exact channel the chat view's own openFile uses. The
  // Sidebar decides which tab type claims the address; a path it cannot
  // preview surfaces there, never as an error inside the dock.
  const openDoc = (sessionId: string, abs: string): void => {
    ctx.sidebarRight.openResource(sessionFileAddress(sessionId, abs))
  }

  // Node detail float (D18): see openNodeDetail.
  const openNode = (runId: string, nodeId: string, title: string): void => {
    openNodeDetail(ctx, runId, nodeId, title)
  }

  // The float's body is registered next to the type (two stages, one id); its
  // two actions are bound here so the pure panel owns no service handle. The
  // claim sidecar carries the session id as plain state text; the navigator's
  // branded target type is restored at this single boundary.
  registerNodeDetailTab(ctx, {
    locale: NS,
    openDoc,
    openSession: (sessionId: string) => {
      ctx.uiWorkspace.openSession(sessionId as Parameters<typeof ctx.uiWorkspace.openSession>[0])
    },
    pollMs: POLL_MS,
  })

  ctx.effect(() => ctx.slots.inject('conversation.session.header.utilities', () => ctx.slots.register({
    name: 'conversation.session.header.utilities', id: 'rdd-ux-designs', order: 30, locale: NS,
  }, (props: Omit<DesignHeaderProps, 'openDoc'>) => <DesignHeader {...props} openDoc={openDoc} />)), 'rdd-goal-tree: UX designs')

  ctx.slots.inject('conversation.input.dock', () => ctx.slots.register({
    name: 'conversation.input.dock',
    id: 'rdd-goal-tree',
    order: 30,
    locale: NS,
  }, (props: GoalTreeDockProps) => <GoalTreeDock {...props} openDoc={openDoc} openNode={openNode} />))

  // Desktop preload marks the platform. Keep the custom Web workspace's
  // existing inline groups and the stock session list untouched.
  if (typeof document !== 'undefined' && document.documentElement?.dataset?.platform) {
    ctx.effect(() => ctx.slots.inject('sidebar.footer.action', () => ctx.slots.register({
      name: 'sidebar.footer.action', id: 'rdd-session-groups', order: 5, locale: NS,
    }, (props: GroupProps) => props.wide && typeof props.useWorkspaces === 'function'
      ? <SessionGroups {...props} openSession={id => ctx.uiWorkspace.openSession(id)} />
      : null)), 'rdd-goal-tree: desktop session groups')
  }

  // Role badges: the compact mark in the row's leading cell plus the full chip
  // list in its hover card. Both read the host badge store through one shared
  // poll, so a dispatch pin lands on every open row without a second request.
  ctx.effect(() => ctx.slots.inject('sidebar.session.row.leading', () => ctx.slots.register({
    name: 'sidebar.session.row.leading',
    id: 'rdd-badges',
    order: 5,
  }, SessionBadgeMark)), 'rdd-goal-tree: role badge mark')
  ctx.effect(() => ctx.slots.inject('sidebar.session.row.trailing', () => ctx.slots.register({
    name: 'sidebar.session.row.trailing',
    id: 'rdd-badges-node',
    order: 5,
  }, SessionNodeMark)), 'rdd-goal-tree: goal node mark')
  ctx.effect(() => ctx.slots.inject('sidebar.session.row.hover', () => ctx.slots.register({
    name: 'sidebar.session.row.hover',
    id: 'rdd-badges',
    order: 5,
  }, SessionBadgeHover)), 'rdd-goal-tree: role badge hover')
}
