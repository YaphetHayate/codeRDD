#!/usr/bin/env node
/**
 * QA 验证套件 — 角色芯片/身份带 duty 缺失回退 role（插件半边）
 * 归档 2026-12-09-goal-tree-duty-missing-qmark · 需求件 #1 · 时机二（VERIFY）
 *
 * 需求依据（requirements/goal-tree-role-label-fallback.md 验收标准）：
 *   AC1 条带/桥接视图：role 有、duty 无的节点在 pending / claimed / reported / done
 *       各状态角色芯片显示 role 大写，aria-label 与 hover 含正确角色名（R1、R2）
 *   AC2 节点详情浮窗：同类节点身份带显示角色芯片；缺 stage 时仅省略阶段芯片（R3）
 *   AC4 回归：桥接自动槽显示不变（显式 duty 恒优先）——既有套件全绿另由 smoke.mjs 承担
 *   AC5 存量：不改状态文件，显示层回退即正确（R5）
 *
 * 用例分组（TC 编号与 .rdd/tests/goal-tree/cases.json 一一对应）：
 *   strip  TC-294..TC-297 pending/claimed/reported/done 四状态回退 role
 *   prefer TC-298 显式 duty 恒优先（桥接自动槽零变化）；TC-299 两者皆空维持「?」
 *   wire   TC-300 旧宿主 wire 无 role 字段 → 退化显示，无 undefined 字面
 *   detail TC-301 role-only 节点身份带显示角色芯片、无阶段芯片；
 *          TC-302 无角色节点不显示角色芯片（空态），显式 duty 节点显示 duty
 *   glyph  TC-307 容器不经角色芯片（◎/▤ 结构行零回归，R8）
 *   stock  TC-308 聚合只读：存量 role-only 节点刷新即正确显示，状态文件逐字节不变（R5）
 *
 * 适配层（复用既有 goal-tree 套件，不绑实现细节）：
 *   - 载荷：tree-visual-harness.aggregateFixture（既有宿主半边 aggregateGoalTrees）
 *   - 渲染：tree-visual-harness 元素树渲染器 + 插件注册的中文文案表（pluginLocale）
 *   - 详情：node-detail-float-harness.probeDetail（走真实 sidebar.right.pane.tab 注册）
 *
 * 运行：node .rdd/tests/goal-tree/role-label-fallback-qa-verify.mjs
 *       先构建产物：node scripts/build-dsh-goal-tree.mjs（套件读 lib/ 已构建 bundle）
 * 退出码：0 = 全绿；1 = 存在 FAIL；2 = 装配不可用（缺构建产物等）
 */

import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import {
  HarnessUnsupported,
  aggregateFixture,
  createSession,
  elements,
  expandBar,
  loadClientFace,
  textOf,
} from './tree-visual-harness.mjs'
import { pluginLocale, probeDetail } from './node-detail-float-harness.mjs'

const REPO_ROOT = join(import.meta.dirname, '..', '..', '..')
const PKG_DIR = join(REPO_ROOT, 'dsh', 'rdd-goal-tree')

// ── 结果账本 ─────────────────────────────────────────────────────────────────

const results = []
function record(id, acceptance, kind, title, detail = '') {
  results.push({ id, acceptance, kind, title, detail })
  const label = { pass: 'PASS', fail: 'FAIL' }[kind] ?? kind.toUpperCase()
  console.log(`${label}\t${id}\t[${acceptance}] ${title}${detail === '' ? '' : `\n\t\t${detail}`}`)
}
function check(id, acceptance, title, condition, detail = '') {
  if (condition) record(id, acceptance, 'pass', title, detail)
  else record(id, acceptance, 'fail', title, detail)
}

// ── 装配 ─────────────────────────────────────────────────────────────────────

let face
let t
let bundleSource
try {
  const harness = loadClientFace()
  face = harness.face
  bundleSource = harness.bundleSource
  t = pluginLocale(face)
} catch (error) {
  if (error instanceof HarnessUnsupported) {
    console.error(`[装配不可用] ${error.message}`)
    process.exit(2)
  }
  throw error
}

/**
 * 一份「手动 graft 节点」夹具：同类工作节点在四种状态下都声明 role、不带 duty。
 * 容器 n2 是 WBS 结构层（R8 回归守护），n24 显式带 duty（R6 优先序），
 * n25 角色与 duty 皆空（边界：不得猜角色）。
 */
function buildFallbackSpec() {
  const nodes = [
    { id: 'n1', parent: null, type: 'goal', title: '角色回退目标', task: '角色回退目标', status: 'pending', depends_on: [] },
    { id: 'n2', parent: 'n1', type: 'sub', title: '任务 1：角色芯片回退', task: '任务 1', status: 'claimed', depends_on: [] },
    { id: 'n20', parent: 'n2', title: 'UX 回写（待认领）', task: 'UX 回写', role: 'UX', status: 'pending', depends_on: [] },
    { id: 'n21', parent: 'n2', title: 'CTO 回写（进行中）', task: 'CTO 回写', role: 'CTO', status: 'claimed', claimed_by: 'cto', depends_on: [] },
    { id: 'n22', parent: 'n2', title: 'QA 回报（待裁定）', task: 'QA 回报', role: 'QA', status: 'reported', depends_on: [] },
    { id: 'n23', parent: 'n2', title: 'DEV 完成', task: 'DEV 完成', role: 'DEV', status: 'done', depends_on: [] },
    { id: 'n24', parent: 'n2', title: '桥接自动槽（显式 duty）', task: '显式 duty', role: 'UX', duty: 'accessibility', status: 'claimed', claimed_by: 'ux', depends_on: [] },
    { id: 'n25', parent: 'n2', title: '无角色节点', task: '无角色节点', status: 'pending', depends_on: [] },
  ]
  const stageOf = { n20: 'UX', n21: 'CTO', n22: 'QA', n23: 'DEV', n24: 'UX', n25: 'UX' }
  return {
    runId: 'role-label-fallback-run',
    plannerSessionId: 'session-planner-rlf',
    manifest: {
      run_id: 'role-label-fallback-run',
      state: 'running',
      goal: '角色回退夹具',
      budget: { node_width: 9, max_rounds: 12, max_nodes: 40 },
    },
    nodes,
    bridge: {
      format_version: 2,
      run_id: 'role-label-fallback-run',
      goal_root: 'n1',
      archive: 'fixtures/role-label-fallback',
      archive_rel: 'fixtures/role-label-fallback',
      shape: 'wake',
      created_by: 'planner',
      promulgated_at: '2026-12-09T00:00:00Z',
      tasks: {
        '1': {
          initial_group: ['UX', 'CTO', 'QA', 'DEV'],
          stages: { UX: 'n20', CTO: 'n21', QA: 'n22', DEV: 'n23' },
          container: 'n2',
          requirement: 'requirements/goal-tree-role-label-fallback.md',
          dep_task_ids: [],
          title: '角色芯片回退',
          nodes: [],
        },
      },
      nodes: {
        n20: { task_id: 1, stage: stageOf.n20 },
        n21: { task_id: 1, stage: stageOf.n21 },
        n22: { task_id: 1, stage: stageOf.n22 },
        n23: { task_id: 1, stage: stageOf.n23 },
        n24: { task_id: 1, stage: stageOf.n24 },
        n25: { task_id: 1, stage: stageOf.n25 },
      },
      plan: {
        revision: 1,
        stages: [{ id: 'S1', batches: [[1]], acceptance_point: { node: null, status: 'planned' } }],
      },
      acceptance: { status: 'planned', integrate_node: null, accept_node: null, conclusion: null },
      pushes: {},
      pending_sync: [],
    },
  }
}

function slotOf(root, nodeId) {
  const matches = elements(root, (node) => node.props?.['data-node-id'] === nodeId)
  return matches[0] ?? null
}

function ariaOf(slot) {
  return String(slot?.props?.['aria-label'] ?? '')
}

function titleOf(slot) {
  return String(slot?.props?.title ?? '')
}

// ── strip：四状态角色芯片回退 role（AC1 / R1、R2） ───────────────────────────

const aggregated = await aggregateFixture(buildFallbackSpec())
const run = aggregated.run
if (run === null) {
  console.error('[装配不可用] 夹具聚合失败：run 为 null')
  process.exit(2)
}
const wireRoles = new Map((run.nodes ?? []).map((node) => [node.id, node.role ?? null]))

console.log('\n── strip：四状态角色芯片回退 role ──')
{
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  expandBar(session)

  const expectations = [
    ['TC-294', 'n20', 'UX', 'pending（未认领，claimed_by 为空）'],
    ['TC-295', 'n21', 'CTO', 'claimed（进行中）'],
    ['TC-296', 'n22', 'QA', 'reported（待裁定）'],
    ['TC-297', 'n23', 'DEV', 'done（已结算）'],
  ]
  for (const [tc, nodeId, role, label] of expectations) {
    const slot = slotOf(session.root, nodeId)
    const chip = textOf(slot ?? { children: [] }).trim()
    check(tc, 'RLF-AC-1', `${label} 的同类节点角色芯片显示 ${role}（aria-label 与 hover 同步）`,
      slot !== null
        && chip === role
        && ariaOf(slot).includes(role)
        && titleOf(slot).includes(role),
      `slot=${slot === null ? '缺' : '在位'}；chip=${JSON.stringify(chip)}；aria=${JSON.stringify(ariaOf(slot))}；title=${JSON.stringify(titleOf(slot))}`)
  }

  // TC-298 显式 duty 恒优先：桥接自动槽显示零变化（R6）
  {
    const slot = slotOf(session.root, 'n24')
    const chip = textOf(slot ?? { children: [] }).trim()
    check('TC-298', 'RLF-AC-1', '显式带 duty 的节点仍显示 duty（大写），不被 role 覆盖——桥接自动槽显示零变化',
      slot !== null
        && chip === 'ACCESSIBILITY'
        && ariaOf(slot).includes('ACCESSIBILITY')
        && titleOf(slot).includes('ACCESSIBILITY')
        && !chip.includes('UX'),
      `chip=${JSON.stringify(chip)}；aria=${JSON.stringify(ariaOf(slot))}`)
  }

  // TC-299 两者皆空维持「?」：不猜角色（边界）
  {
    const slot = slotOf(session.root, 'n25')
    check('TC-299', 'RLF-AC-1', 'role 与 duty 均为空的工作节点维持显示「?」（不猜角色）',
      slot !== null && textOf(slot).trim() === '?' && titleOf(slot).includes('?'),
      `chip=${JSON.stringify(textOf(slot ?? { children: [] }).trim())}；title=${JSON.stringify(titleOf(slot))}`)
  }
}

// ── wire：旧宿主载荷退化（AC1 / R2 边界） ───────────────────────────────────

console.log('\n── wire：旧宿主无 role 字段的退化 ──')
{
  const legacyRun = {
    ...run,
    nodes: (run.nodes ?? []).map((node) => {
      const clone = { ...node }
      delete clone.role
      return clone
    }),
  }
  const session = createSession(face.GoalTreeBar, { run: legacyRun, t, isPlanner: true })
  expandBar(session)
  const slot = slotOf(session.root, 'n20')
  const rendered = `${textOf(session.root)}\n${JSON.stringify(session.root, (key, value) => (key === 'children' ? undefined : value))}`
  check('TC-300', 'RLF-AC-1', '旧宿主 wire（无 role 字段）退化为原有「?」显示，渲染面不出现 undefined 字面',
    slot !== null
      && textOf(slot).trim() === '?'
      && !/undefined/.test(rendered),
    `chip=${JSON.stringify(textOf(slot ?? { children: [] }).trim())}；undefined 字面=${/undefined/.test(rendered)}`)
}

// ── detail：身份带角色芯片（AC2 / R3） ──────────────────────────────────────

console.log('\n── detail：节点详情浮窗身份带 ──')
{
  const detail = await probeDetail(face, { root: aggregated.root, run }, 'n20', { marker: 'UX 回写（待认领）', t })
  const roleChips = detail.root === null
    ? []
    : elements(detail.root, (node) => String(node.props?.className ?? '').split(/\s+/).includes('rdgt-ndRole'))
  const stageChips = detail.root === null
    ? []
    : elements(detail.root, (node) => String(node.props?.className ?? '').split(/\s+/).includes('rdgt-ndStage'))
  const roleText = roleChips.map((chip) => textOf(chip).trim()).join(',')
  check('TC-301', 'RLF-AC-2', 'role-only 节点详情身份带显示角色芯片（role 名），缺 stage 时仅省略阶段芯片',
    detail.available
      && roleChips.length === 1
      && roleText.toLowerCase() === 'ux'
      && stageChips.length === 0,
    `detail=${detail.available}/${detail.mechanism}；role 芯片=${JSON.stringify(roleText)}；阶段芯片=${stageChips.length}`)

  const roleless = await probeDetail(face, { root: aggregated.root, run }, 'n25', { marker: '无角色节点', t })
  const rolelessChips = roleless.root === null
    ? []
    : elements(roleless.root, (node) => String(node.props?.className ?? '').split(/\s+/).includes('rdgt-ndRole'))
  const dutyChip = await probeDetail(face, { root: aggregated.root, run }, 'n24', { marker: '桥接自动槽（显式 duty）', t })
  const dutyChips = dutyChip.root === null
    ? []
    : elements(dutyChip.root, (node) => String(node.props?.className ?? '').split(/\s+/).includes('rdgt-ndRole'))
  check('TC-302', 'RLF-AC-2', '无角色节点不显示角色芯片（空态不猜角色）；显式 duty 节点显示 duty（与条带一致）',
    roleless.available
      && rolelessChips.length === 0
      && dutyChip.available
      && dutyChips.map((chip) => textOf(chip).trim()).join(',') === 'accessibility',
    `无角色节点角色芯片=${rolelessChips.length}；显式 duty 节点角色芯片=${JSON.stringify(dutyChips.map((chip) => textOf(chip).trim()))}`)
}

// ── glyph：容器不经角色芯片（AC4 / R8） ────────────────────────────────────

console.log('\n── glyph：容器行零回归 ──')
{
  const session = createSession(face.GoalTreeBar, { run, t, isPlanner: true })
  expandBar(session)
  const container = slotOf(session.root, 'n2')
  const containerRoleChips = container === null
    ? []
    : elements(container, (node) => String(node.props?.className ?? '').split(/\s+/).includes('rdgt-slotRole'))
  check('TC-307', 'RLF-AC-4', '容器（WBS 结构层）不经角色芯片渲染——◎/▤ 结构行零回归',
    container !== null
      && container.tag !== 'span'
      && containerRoleChips.length === 0,
    `容器=${container === null ? '缺' : container.tag}；容器内角色芯片=${containerRoleChips.length}`)
}

// ── stock：存量只读（AC5 / R5） ────────────────────────────────────────────

console.log('\n── stock：存量 run 只读刷新 ──')
{
  const treePath = join(aggregated.root, 'role-label-fallback-run', 'state', 'tree.json')
  const before = readFileSync(treePath, 'utf8')
  const stored = JSON.parse(before).nodes.find((node) => node.id === 'n20')
  // 再聚合一次同一根：宿主半边只读，状态文件不得被回退逻辑/投影改写（R5）
  const lib = await import(pathToFileURL(join(PKG_DIR, 'lib', 'goaltrees.js')).href)
  const { runs } = await lib.aggregateGoalTrees(aggregated.root)
  const after = readFileSync(treePath, 'utf8')
  const roleOnlyOnDisk = stored?.role === 'UX' && (stored?.duty === null || stored?.duty === undefined)
  const wireRole = runs.find((candidate) => candidate.runId === 'role-label-fallback-run')?.nodes
    ?.find((node) => node.id === 'n20')?.role === 'UX'
  const storeUnchanged = before === after
  check('TC-308', 'RLF-AC-5', '存量 role-only 节点不改状态文件、仅靠显示层回退即正确显示（聚合前后文件逐字节一致）',
    roleOnlyOnDisk && wireRole && storeUnchanged,
    `落盘 role=${JSON.stringify(stored?.role)} duty=${JSON.stringify(stored?.duty)}；wire role=${JSON.stringify(wireRole)}；聚合前后一致=${storeUnchanged}`)
}

aggregated.cleanup()

// ── 汇总 ─────────────────────────────────────────────────────────────────────

const failed = results.filter((entry) => entry.kind === 'fail')
console.log(`\n==== 角色回退插件套件：${results.length - failed.length}/${results.length} passed ====`)
if (failed.length > 0) {
  for (const entry of failed) console.log(`  - ${entry.id} [${entry.acceptance}] ${entry.title}：${entry.detail}`)
  process.exit(1)
}
process.exit(0)