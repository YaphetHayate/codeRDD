#!/usr/bin/env node
/**
 * QA 测试先行套件 — 节点详情浮窗（结论/产出/回报 + 会话跳转）
 * 归档 2026-12-07-goal-tree-display-ux · 任务 #2 · 节点 n8（DESIGN 阶段 QA·时机一）
 *
 * 需求依据：requirements/node-detail-float.md 验收标准 1–10 +「边界与异常」；
 * 整体判据：requirements/overview.md#整体验收判据 第 1/2/3 条（本套件只覆盖 #2 的
 * 子面，三判据的完整串联在 [集成/联调] 与 [整体验收] 节点执行）。
 * 功能归属：`goal-tree`（复用；节点详情浮窗是它的一代演进，不新建功能）。
 *
 * 套件分组（TC 编号与 .rdd/tests/goal-tree/cases.json 一一对应）：
 *   entry    TC-201..TC-203 — 入口（AC-1）：节点行可点打开详情、重复点击不产生
 *            重复浮窗、关闭后可再次打开。
 *   verdict  TC-211..TC-213 — 结论与裁定（AC-2）：宿主载荷供原文、详情展示原文
 *            与 verdict/confidence、未裁定节点如实显示「尚未裁定」。
 *   report   TC-221..TC-223 — 回报摘要与明细（AC-3）：summary / verification /
 *            返工轮记录；无回报显式说明。
 *   outputs  TC-231..TC-233 — 产出与引用（AC-4）：引用文件与报告可点开、未产出
 *            条目显示为不可点、节点关联的需求/设计文档可见可开。
 *   jump     TC-241..TC-242 — 会话跳转（AC-5）：有认领会话可跳、无认领不提供入口。
 *   follow   TC-251 — run 跟随会话（AC-6）：分档判定不变 + 浮窗无 run 切换器。
 *   readonly TC-261..TC-262 — 只读（AC-7）：客户端零写原语、宿主聚合零写落盘状态。
 *   refresh  TC-271 — 刷新（AC-8）：15s 轮询 + 可见即刷；浮窗无手动刷新依赖。
 *   tiers    TC-281 — 分档不改（AC-9）：Worker / 规划者 / 无关会话判定零回归。
 *   robust   TC-291..TC-293 — 稳健（AC-10）：旧载荷降级无占位符、pruned 剪枝理由、
 *            认领会话已结束给原因而非静默空白。
 *
 * 测试先行形态（rdd-qa/references/qa-workflow.md「测试先行形态」）：
 *   - **绑行为不绑实现**：详情内容一律按「原文/值是否原样出现」判定（不绑字段名），
 *     打开动作一律按「记录到的 open 调用是否携带该 nodeId」判定（不绑 API 名）。
 *     改名/换通道只动 node-detail-float-harness.mjs 适配层，套件主体零改动。
 *   - **实现缺席可跑**：详情面未交付时该用例记「待交付」且退出码 0（FAIL 恒为 0），
 *     同一命令在 DEV 交付后复跑自动激活。
 *   - **不得把待交付当通过**：VERIFY 期必须带 `--strict`，待交付升为 FAIL。
 *
 * 运行：node .rdd/tests/goal-tree/node-detail-float-qa-verify.mjs [--strict]
 *       先构建产物：node scripts/build-dsh-goal-tree.mjs（套件读 lib/ 里已构建的 bundle）
 * 退出码：0 = 无 FAIL（待交付属未启用面）；1 = 存在 FAIL；2 = 装配不可用（缺构建产物等）
 */

import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { pickGoalTreeView } from '../../../dsh/rdd-goal-tree/lib/client/view-picker.js'

import {
  HarnessUnsupported,
  buildVeryOldView,
  elements,
  loadClientFace,
  textOf,
} from './tree-visual-harness.mjs'

import {
  EMPTY_MARKERS,
  PLAN,
  aggregateDetailFixture,
  hostDetailProbe,
  includesTextDeep,
  nodeOf,
  pluginLocale,
  probeDetail,
  probeEntry,
  runSwitcherControls,
  selfTestDetection,
  stateFingerprint,
  truncatedTextDeep,
  writeControls,
} from './node-detail-float-harness.mjs'

const STRICT = process.argv.includes('--strict')
const REPO_ROOT = join(import.meta.dirname, '..', '..', '..')

// ── 结果账本 ─────────────────────────────────────────────────────────────────

const results = []
function record(id, acceptance, kind, title, detail = '') {
  results.push({ id, acceptance, kind, title, detail })
  const label = { pass: 'PASS', fail: 'FAIL', skip: 'SKIP', pending: '待交付' }[kind] ?? kind.toUpperCase()
  console.log(`${label}\t${id}\t[${acceptance}] ${title}${detail === '' ? '' : `\n\t\t${detail}`}`)
}
function pass(id, acceptance, title, detail = '') { record(id, acceptance, 'pass', title, detail) }
function fail(id, acceptance, title, detail = '') { record(id, acceptance, 'fail', title, detail) }

/** 交付面（实现尚未落地 / 适配层尚未绑定）：普通运行记「待交付」，--strict 记 FAIL。 */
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
const { face, bundleSource } = harness
const t = pluginLocale(face)

// 出厂自检：适配层自身失效会把「没测到」伪装成「待交付」，先证明探针能探测到
// 一份已知可探测的合成插件面（详情 tab body + 行点击打开）。
{
  const selfTest = await selfTestDetection()
  if (!selfTest.ok) {
    console.error(`[装配不可用] 适配层自检失败：${selfTest.detail}`)
    process.exit(2)
  }
  console.log(`[装配自检] 探针可探测已知形态：${selfTest.detail}`)
}

const fixture = await aggregateDetailFixture()
const lib = await import(pathToFileURL(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'goaltrees.js')).href)

// ── 装配层工具（只做「把视图摆成某个状态」，不含需求判定） ────────────────────

function clickablesMatching(root, pattern) {
  return elements(root, (node) => {
    const clickable = typeof node.props?.onClick === 'function' || node.tag === 'button' || node.props?.role === 'button'
    return clickable && pattern.test(textOf(node))
  })
}

/** 点一个控件并返回它触发的通道调用（空数组 = 点了什么都没发生）。 */
function clickAndCollect(surface, element) {
  const before = surface.calls.length
  surface.session.click(element)
  return surface.calls.slice(before)
}

/** 任意通道调用里是否携带这段文本（地址/参数/会话 id 都能被按值命中）。 */
function callsInclude(calls, needle) {
  return calls.some((call) => JSON.stringify(call.args ?? []).includes(needle))
}

function hasPlaceholder(text) {
  return /undefined|NaN|\[object Object\]/.test(text)
}

async function surfaceOf(nodeId, options = {}) {
  return probeDetail(face, { root: fixture.root, run: fixture.run }, nodeId, { t, ...options })
}

try {
  const run = fixture.run
  if (run === null) throw new HarnessUnsupported('夹具聚合失败：aggregateGoalTrees 未返回本 run（宿主半边形态变了？先更新适配层）')

  // ── entry：入口（AC-1） ───────────────────────────────────────────────────

  console.log('\n── entry（节点行可点 → 浮窗打开 / 去重 / 重开） ──')

  const entry = await probeEntry(face, { root: fixture.root, run }, 'n3', { t, repeat: 2, cycle: true })

  // TC-201 行点击打开详情
  if (!entry.available) {
    deliveryPending('TC-201', 'NDF-AC-1', '点击条带内联树节点行 → 在浮动面板打开该节点详情（打开请求携带节点身份）', entry.reason)
  } else {
    const targetsNode = entry.openCalls.length === 0
      ? entry.text.includes(PLAN.settledNote) // 就地渲染形态：内容出现即命中
      : callsInclude(entry.openCalls, 'n3')
    check('TC-201', 'NDF-AC-1', '点击条带内联树节点行 → 在浮动面板打开该节点详情（打开请求携带节点身份）',
      targetsNode,
      `机制=${entry.mechanism}；打开调用=${entry.openCalls.length}；携带 n3=${callsInclude(entry.openCalls, 'n3')}`)
  }

  // TC-202 重复点击不产生重复浮窗
  if (!entry.available) {
    deliveryPending('TC-202', 'NDF-AC-1', '同一节点重复点击不产生重复浮窗（打开身份幂等）', entry.reason)
  } else {
    const identity = (call) => JSON.stringify({ ns: call.ns, method: call.method, args: call.args })
    const first = entry.clickCalls[0]?.calls.map(identity).sort().join('|') ?? ''
    const later = entry.clickCalls.slice(1).flatMap((click) => click.calls.map(identity).sort().join('|'))
    const deduped = later.every((id) => id === '' || id === first)
    check('TC-202', 'NDF-AC-1', '同一节点重复点击不产生重复浮窗（打开身份幂等）',
      deduped,
      `首次打开身份=${first === '' ? '（未记录到打开调用：就地渲染形态）' : first.slice(0, 120)}；重复点击打开身份=${later.length === 0 ? '（无新打开）' : later.join(' ; ').slice(0, 160)}`)
  }

  // TC-203 关闭后可再次打开
  if (!entry.available) {
    deliveryPending('TC-203', 'NDF-AC-1', '关闭详情后再点同一节点仍可再次打开', entry.reason)
  } else if (entry.cycleReason !== undefined) {
    deliveryPending('TC-203', 'NDF-AC-1', '关闭详情后再点同一节点仍可再次打开', entry.cycleReason)
  } else {
    check('TC-203', 'NDF-AC-1', '关闭详情后再点同一节点仍可再次打开',
      entry.reopenCalls.length > 0,
      `关闭后重开调用=${entry.reopenCalls.length}`)
  }

  // ── verdict：结论与裁定（AC-2） ───────────────────────────────────────────

  console.log('\n── verdict（裁定结论原文 / verdict / confidence / 未裁定如实） ──')

  // TC-211 宿主载荷供结论原文 + verdict/confidence
  {
    const node = nodeOf(run, 'n3')
    const notePresent = node !== null && includesTextDeep(node, PLAN.settledNote)
    const verdictOk = node?.verdict === 'done' && node?.confidence === 0.88
    const truncated = node !== null && truncatedTextDeep(node, PLAN.settledNote)
    if (notePresent && verdictOk) {
      pass('TC-211', 'NDF-AC-2', '宿主半边节点载荷供裁定结论原文（非截断）+ verdict + confidence', `verdict=done confidence=0.88 原文完整`)
    } else if (truncated) {
      fail('TC-211', 'NDF-AC-2', '宿主半边节点载荷供裁定结论原文（非截断）+ verdict + confidence',
        '载荷里只有结论原文的前缀：疑似截断，需求要求原文非截断')
    } else if (verdictOk) {
      deliveryPending('TC-211', 'NDF-AC-2', '宿主半边节点载荷供裁定结论原文（非截断）+ verdict + confidence',
        'verdict/confidence 已在载荷，但 settled_note 原文未投影到节点载荷（详情载荷待交付）')
    } else {
      fail('TC-211', 'NDF-AC-2', '宿主半边节点载荷供裁定结论原文（非截断）+ verdict + confidence',
        `verdict=${String(node?.verdict)} confidence=${String(node?.confidence)}（期望 done / 0.88）`)
    }
  }

  // TC-212 详情展示结论原文
  const surfaceN3 = await surfaceOf('n3')
  if (!surfaceN3.available || surfaceN3.mechanism === 'callback') {
    deliveryPending('TC-212', 'NDF-AC-2', '详情展示该节点裁定结论原文（完整、非截断）',
      surfaceN3.available ? `详情面内容不可观测：${surfaceN3.reason}` : surfaceN3.reason)
  } else if (surfaceN3.text.includes(PLAN.settledNote)) {
    pass('TC-212', 'NDF-AC-2', '详情展示该节点裁定结论原文（完整、非截断）', `机制=${surfaceN3.mechanism}；原文 ${PLAN.settledNote.length} 字完整`)
  } else if (PLAN.settledNote.slice(0, 24) !== '' && surfaceN3.text.includes(PLAN.settledNote.slice(0, 24))) {
    fail('TC-212', 'NDF-AC-2', '详情展示该节点裁定结论原文（完整、非截断）', '详情里只出现结论前缀：原文被截断')
  } else {
    fail('TC-212', 'NDF-AC-2', '详情展示该节点裁定结论原文（完整、非截断）', '详情文本里没有裁定结论原文')
  }

  // TC-213 未裁定节点如实显示
  {
    const surfaceN4 = await surfaceOf('n4')
    if (!surfaceN4.available || surfaceN4.mechanism === 'callback') {
      deliveryPending('TC-213', 'NDF-AC-2', '未裁定节点如实显示「尚未裁定」一类状态，不伪装成已完成',
        surfaceN4.available ? `详情面内容不可观测：${surfaceN4.reason}` : surfaceN4.reason)
    } else {
      const saysUnsettled = EMPTY_MARKERS.unsettled.test(surfaceN4.text)
      const fakeDone = /(?<!未)已完成/.test(surfaceN4.text)
      check('TC-213', 'NDF-AC-2', '未裁定节点如实显示「尚未裁定」一类状态，不伪装成已完成',
        saysUnsettled && !fakeDone,
        `未裁定措辞=${saysUnsettled}；出现「已完成」伪称=${fakeDone}；片段=${surfaceN4.text.slice(0, 120).replace(/\s+/g, ' ')}`)
    }
  }

  // ── report：回报摘要与明细（AC-3） ────────────────────────────────────────

  console.log('\n── report（summary / verification / 返工记录 / 无回报空态） ──')

  // TC-221 宿主载荷供回报明细
  {
    const node = nodeOf(run, 'n3')
    const missing = []
    if (node === null || !includesTextDeep(node, PLAN.summary)) missing.push('summary')
    if (node === null || !includesTextDeep(node, PLAN.verification)) missing.push('verification')
    if (node === null || !includesTextDeep(node, PLAN.citationOkRel)) missing.push('citations')
    if (node === null || !includesTextDeep(node, PLAN.reworkRel)) missing.push('reworkReports')
    check('TC-221', 'NDF-AC-3', '宿主载荷供账本回调明细：summary / verification / 引用 / 返工轮记录',
      missing.length === 0,
      `缺字段=${missing.join(',') || '（无）'}；report 非空=${node?.report !== null && node?.report !== undefined}`)
  }

  // TC-222 详情展示 summary + verification + 返工轮记录
  if (!surfaceN3.available || surfaceN3.mechanism === 'callback') {
    deliveryPending('TC-222', 'NDF-AC-3', '详情展示回报 summary、verification 与返工轮次记录',
      surfaceN3.available ? `详情面内容不可观测：${surfaceN3.reason}` : surfaceN3.reason)
  } else {
    const missing = []
    if (!surfaceN3.text.includes(PLAN.summary)) missing.push('summary')
    if (!surfaceN3.text.includes(PLAN.verification)) missing.push('verification')
    if (!surfaceN3.text.includes(PLAN.reworkRel.split('/').pop())) missing.push('rework')
    check('TC-222', 'NDF-AC-3', '详情展示回报 summary、verification 与返工轮次记录',
      missing.length === 0,
      `详情缺=${missing.join(',') || '（无）'}；文本片段=${surfaceN3.text.slice(0, 120).replace(/\s+/g, ' ')}`)
  }

  // TC-223 无回报显式说明
  {
    const surfaceN5 = await surfaceOf('n5')
    if (!surfaceN5.available || surfaceN5.mechanism === 'callback') {
      deliveryPending('TC-223', 'NDF-AC-3', '无回报节点显式说明「无回报」而非留空',
        surfaceN5.available ? `详情面内容不可观测：${surfaceN5.reason}` : surfaceN5.reason)
    } else {
      const explicit = EMPTY_MARKERS.noReport.test(surfaceN5.text) && surfaceN5.text.trim() !== ''
      check('TC-223', 'NDF-AC-3', '无回报节点显式说明「无回报」而非留空',
        explicit,
        `空态措辞=${EMPTY_MARKERS.noReport.test(surfaceN5.text)}；文本片段=${surfaceN5.text.slice(0, 120).replace(/\s+/g, ' ')}`)
    }
  }

  // ── outputs：产出与引用（AC-4） ───────────────────────────────────────────

  console.log('\n── outputs（引用可开 / 未产出不可点 / 关联文档） ──')

  // TC-231 引用文件与报告可点开（沿用既有文档通道）
  if (!surfaceN3.available || surfaceN3.mechanism === 'callback') {
    deliveryPending('TC-231', 'NDF-AC-4', '回报引用的文件与报告在详情中可点开（沿用 DSH 现有文档打开通道）',
      surfaceN3.available ? `详情面内容不可观测：${surfaceN3.reason}` : surfaceN3.reason)
  } else {
    const chip = clickablesMatching(surfaceN3.root, new RegExp(PLAN.citationOkRel.split('/').pop().replace('.', '\\.')))
    if (chip.length === 0) {
      fail('TC-231', 'NDF-AC-4', '回报引用的文件与报告在详情中可点开（沿用 DSH 现有文档打开通道）',
        `详情里找不到引用文件入口 ${PLAN.citationOkRel}`)
    } else {
      const calls = clickAndCollect(surfaceN3, chip[0])
      check('TC-231', 'NDF-AC-4', '回报引用的文件与报告在详情中可点开（沿用 DSH 现有文档打开通道）',
        callsInclude(calls, PLAN.citationOkRel.split('/').pop()),
        `点击后通道调用=${calls.length}；命中引用=${callsInclude(calls, PLAN.citationOkRel.split('/').pop())}`)
    }
  }

  // TC-232 未产出条目显示为不可点
  if (!surfaceN3.available || surfaceN3.mechanism === 'callback') {
    deliveryPending('TC-232', 'NDF-AC-4', '未产出的引用条目显示为不可点的「未产出」（不得伪装成可打开）',
      surfaceN3.available ? `详情面内容不可观测：${surfaceN3.reason}` : surfaceN3.reason)
  } else {
    const missingBase = PLAN.citationMissingRel.split('/').pop()
    const markerPresent = surfaceN3.text.includes(missingBase) && EMPTY_MARKERS.unproduced.test(surfaceN3.text)
    const wronglyClickable = clickablesMatching(surfaceN3.root, new RegExp(missingBase.replace('.', '\\.'))).length > 0
    check('TC-232', 'NDF-AC-4', '未产出的引用条目显示为不可点的「未产出」（不得伪装成可打开）',
      markerPresent && !wronglyClickable,
      `未产出条目可见=${markerPresent}；被误做成可点=${wronglyClickable}；文本片段=${surfaceN3.text.slice(0, 140).replace(/\s+/g, ' ')}`)
  }

  // TC-233 节点关联的需求/设计文档
  if (!surfaceN3.available || surfaceN3.mechanism === 'callback') {
    deliveryPending('TC-233', 'NDF-AC-4', '详情展示该节点关联的需求/设计文档并可打开',
      surfaceN3.available ? `详情面内容不可观测：${surfaceN3.reason}` : surfaceN3.reason)
  } else {
    const docBase = PLAN.requirementRel.split('/').pop()
    const chip = clickablesMatching(surfaceN3.root, new RegExp(docBase.replace('.', '\\.')))
    if (chip.length === 0) {
      fail('TC-233', 'NDF-AC-4', '详情展示该节点关联的需求/设计文档并可打开', `详情里找不到关联文档入口 ${PLAN.requirementRel}`)
    } else {
      const calls = clickAndCollect(surfaceN3, chip[0])
      check('TC-233', 'NDF-AC-4', '详情展示该节点关联的需求/设计文档并可打开',
        callsInclude(calls, docBase),
        `点击后通道调用=${calls.length}；命中文档=${callsInclude(calls, docBase)}`)
    }
  }

  // ── jump：会话跳转（AC-5） ───────────────────────────────────────────────

  console.log('\n── jump（有认领会话可跳 / 无认领不提供入口） ──')

  const JUMP = /跳转|打开会话|查看会话|前往会话|跳到会话/

  // TC-241 有认领会话 → 跳转入口可切到该 Worker 会话
  if (!surfaceN3.available || surfaceN3.mechanism === 'callback') {
    deliveryPending('TC-241', 'NDF-AC-5', '可从详情跳转到执行该节点的 Worker 会话（当前 DSH 窗口内切换）',
      surfaceN3.available ? `详情面内容不可观测：${surfaceN3.reason}` : surfaceN3.reason)
  } else {
    const jumpControls = clickablesMatching(surfaceN3.root, JUMP)
    let jumped = false
    const collected = []
    for (const control of jumpControls) {
      collected.push(...clickAndCollect(surfaceN3, control))
      if (callsInclude(collected, PLAN.claimSession)) { jumped = true; break }
    }
    check('TC-241', 'NDF-AC-5', '可从详情跳转到执行该节点的 Worker 会话（当前 DSH 窗口内切换）',
      jumped,
      `跳转控件=${jumpControls.length}；通道调用=${collected.length}；命中认领会话=${callsInclude(collected, PLAN.claimSession)}`)
  }

  // TC-242 无认领会话 → 不提供跳转入口
  {
    const surfaceN5 = await surfaceOf('n5')
    if (!surfaceN5.available || surfaceN5.mechanism === 'callback') {
      deliveryPending('TC-242', 'NDF-AC-5', '无认领会话的节点不提供会话跳转入口',
        surfaceN5.available ? `详情面内容不可观测：${surfaceN5.reason}` : surfaceN5.reason)
    } else {
      const jumpControls = clickablesMatching(surfaceN5.root, JUMP)
      const mentionsClaim = surfaceN5.text.includes(PLAN.claimSession)
      check('TC-242', 'NDF-AC-5', '无认领会话的节点不提供会话跳转入口',
        jumpControls.length === 0 && !mentionsClaim,
        `跳转控件=${jumpControls.length}；文本提及认领会话=${mentionsClaim}`)
    }
  }

  // ── follow：run 跟随会话（AC-6） ─────────────────────────────────────────

  console.log('\n── follow（run 跟随会话：分档不变 + 无 run 切换器） ──')

  // TC-251
  {
    const worker = pickGoalTreeView([run], PLAN.claimSession)
    const planner = pickGoalTreeView([run], PLAN.plannerSession)
    const unrelated = pickGoalTreeView([run], 'session-unrelated')
    const tiersOk = worker?.view === 'worker' && worker?.node?.id === 'n3'
      && planner?.view === 'planner'
      && unrelated === null
    if (!surfaceN3.available) {
      deliveryPending('TC-251', 'NDF-AC-6', '浮窗展示的 run 由当前会话决定（Worker=自己节点所在 run / 规划者=自己主理 run），不提供 run 切换器',
        `分档判定=${tiersOk ? 'pass' : 'fail'}；详情面未交付，无法核验浮窗内无 run 切换器`)
    } else {
      const switchers = runSwitcherControls(surfaceN3.root)
      check('TC-251', 'NDF-AC-6', '浮窗展示的 run 由当前会话决定（Worker=自己节点所在 run / 规划者=自己主理 run），不提供 run 切换器',
        tiersOk && switchers.length === 0,
        `分档判定=${tiersOk}（worker=${worker?.view ?? 'null'} planner=${planner?.view ?? 'null'} unrelated=${String(unrelated)}）；run 切换控件=${switchers.length}`)
    }
  }

  // ── readonly：只读（AC-7） ───────────────────────────────────────────────

  console.log('\n── readonly（客户端零写 / 宿主聚合零写） ──')

  // TC-261 客户端零写原语
  {
    const fetchSites = [...bundleSource.matchAll(/fetch\(/g)].map((match) => bundleSource.slice(match.index, match.index + 220))
    const runsFetch = fetchSites.filter((site) => site.includes('/rdd-goal-tree/')).length
    const writeMethod = fetchSites.some((site) => /\bmethod\s*:\s*(?!['"](?:GET|HEAD)['"])/.test(site))
    const mutatingTransport = /\b(?:sendBeacon|XMLHttpRequest|new\s+WebSocket)\b/.test(bundleSource)
    const writePath = fetchSites.some((site) => /(?:settle|prune|dispatch|graft|conclude)/.test(site))
    check('TC-261', 'NDF-AC-7', '详情浮窗纯只读：客户端请求全为 GET，无写方法 / 写端点 / 旁路传输',
      runsFetch >= 1 && !writeMethod && !mutatingTransport && !writePath,
      `fetch 调用点=${fetchSites.length}（goal-tree=${runsFetch}）；写方法=${writeMethod}；写端点=${writePath}；旁路传输=${mutatingTransport}`)
  }

  // TC-262 宿主聚合零写落盘状态
  {
    const before = stateFingerprint(fixture.goalRoot, fixture.spec.runId)
    await lib.aggregateGoalTrees(fixture.goalRoot)
    const after = stateFingerprint(fixture.goalRoot, fixture.spec.runId)
    const hostBundle = readFileSync(join(REPO_ROOT, 'dsh', 'rdd-goal-tree', 'lib', 'index.js'), 'utf8')
    const getGuard = (hostBundle.match(/req\.method\s*!==\s*'GET'/g) ?? []).length
    const writeRoute = /\bmethod\s*:\s*['"](?:POST|PUT|PATCH|DELETE)['"]/i.test(hostBundle)
    check('TC-262', 'NDF-AC-7', '宿主半边只读：详情聚合不改写落盘状态（聚合前后状态文件一致）且无写路由',
      before === after && getGuard >= 1 && !writeRoute,
      `状态指纹一致=${before === after}；GET 守卫=${getGuard}；写路由=${writeRoute}`)
  }

  // ── refresh：刷新（AC-8） ────────────────────────────────────────────────

  console.log('\n── refresh（15s 轮询 / 可见即刷 / 无手动刷新依赖） ──')

  // TC-271
  {
    const poll = /POLL_MS\s*=\s*15_000|15000/.test(bundleSource)
    const visibility = bundleSource.includes('visibilitychange')
    let manualRefresh = 0
    if (surfaceN3.available && surfaceN3.root !== null) manualRefresh = clickablesMatching(surfaceN3.root, /刷新|refresh/i).length
    check('TC-271', 'NDF-AC-8', '浮窗打开期间按定时轮询刷新（15s + 可见即刷），不要求手动刷新',
      poll && visibility && manualRefresh === 0,
      `15s 常量=${poll}；visibilitychange=${visibility}；详情内手动刷新控件=${manualRefresh}`)
  }

  // ── tiers：分档不改（AC-9） ──────────────────────────────────────────────

  console.log('\n── tiers（Worker / 规划者 / 无关会话分档零回归） ──')

  // TC-281
  {
    const worker = pickGoalTreeView([run], PLAN.claimSession)
    const planner = pickGoalTreeView([run], PLAN.plannerSession)
    const unrelated = pickGoalTreeView([run], 'session-unrelated')
    const workerOnlyOwn = worker?.view === 'worker' && worker.node?.id === 'n3' && worker.run.runId === run.runId
    check('TC-281', 'NDF-AC-9', '现有按会话角色收敛的分档语义不变：Worker 只看自己节点 / 规划者看全树 / 无关会话不渲染',
      workerOnlyOwn && planner?.view === 'planner' && unrelated === null,
      `worker=${worker?.view ?? 'null'}(${worker?.node?.id ?? '-'})；planner=${planner?.view ?? 'null'}；unrelated=${String(unrelated)}`)
  }

  // ── robust：稳健（AC-10） ────────────────────────────────────────────────

  console.log('\n── robust（旧载荷降级 / 剪枝理由 / 会话已结束） ──')

  // TC-291 旧载荷缺字段 → 降级显示、无占位符
  {
    const surfaceN8 = await surfaceOf('n8')
    const legacySurface = await probeDetail(face, { root: fixture.root, run: buildVeryOldView() }, 'n2', { t })
    if (!surfaceN8.available || surfaceN8.mechanism === 'callback') {
      deliveryPending('TC-291', 'NDF-AC-10', '字段缺失 / 引用不存在 / 旧载荷时详情降级为可显示的部分，不出现 [undefined] 类占位文本',
        surfaceN8.available ? `详情面内容不可观测：${surfaceN8.reason}` : surfaceN8.reason)
    } else {
      const placeholders = hasPlaceholder(surfaceN8.text)
      const legacyOk = !legacySurface.available || !hasPlaceholder(legacySurface.text)
      check('TC-291', 'NDF-AC-10', '字段缺失 / 引用不存在 / 旧载荷时详情降级为可显示的部分，不出现 [undefined] 类占位文本',
        !placeholders && legacyOk,
        `legacy 回报节点占位符=${placeholders}；更旧载荷详情占位符=${!legacyOk}；片段=${surfaceN8.text.slice(0, 140).replace(/\s+/g, ' ')}`)
    }
  }

  // TC-292 pruned 节点展示剪枝理由
  {
    const node = nodeOf(run, 'n6')
    const reasonInPayload = node !== null && includesTextDeep(node, PLAN.pruneReason)
    const surfaceN6 = await surfaceOf('n6')
    if (!reasonInPayload && (!surfaceN6.available || surfaceN6.mechanism === 'callback')) {
      deliveryPending('TC-292', 'NDF-AC-10', 'pruned 节点在详情展示剪枝理由',
        '宿主载荷未投影 pruned_reason（详情载荷待交付）')
    } else if (!surfaceN6.available || surfaceN6.mechanism === 'callback') {
      deliveryPending('TC-292', 'NDF-AC-10', 'pruned 节点在详情展示剪枝理由',
        surfaceN6.available ? `详情面内容不可观测：${surfaceN6.reason}` : surfaceN6.reason)
    } else {
      check('TC-292', 'NDF-AC-10', 'pruned 节点在详情展示剪枝理由',
        surfaceN6.text.includes(PLAN.pruneReason),
        `载荷含理由=${reasonInPayload}；详情含理由=${surfaceN6.text.includes(PLAN.pruneReason)}`)
    }
  }

  // TC-293 认领会话已结束 → 降级原因，不静默空白
  {
    const surfaceN7 = await surfaceOf('n7')
    if (!surfaceN7.available || surfaceN7.mechanism === 'callback') {
      deliveryPending('TC-293', 'NDF-AC-10', '认领会话已结束 / 不存在时不崩溃，降级显示原因（如「会话已结束」）',
        surfaceN7.available ? `详情面内容不可观测：${surfaceN7.reason}` : surfaceN7.reason)
    } else {
      const jumpControls = clickablesMatching(surfaceN7.root, JUMP)
      const disabledOnly = jumpControls.length > 0
        && jumpControls.every((node) => node.props?.disabled === true || node.props?.['aria-disabled'] === 'true')
      const reasonShown = EMPTY_MARKERS.sessionEnded.test(surfaceN7.text)
      check('TC-293', 'NDF-AC-10', '认领会话已结束 / 不存在时不崩溃，降级显示原因（如「会话已结束」）',
        reasonShown || jumpControls.length === 0 || disabledOnly,
        `降级原因=${reasonShown}；跳转控件=${jumpControls.length}（全部禁用=${disabledOnly}）；片段=${surfaceN7.text.slice(0, 140).replace(/\s+/g, ' ')}`)
    }
  }
} finally {
  fixture.cleanup()
}

// ── 汇总 ─────────────────────────────────────────────────────────────────────

const passed = results.filter((entry) => entry.kind === 'pass').length
const failed = results.filter((entry) => entry.kind === 'fail')
const pending = results.filter((entry) => entry.kind === 'pending')
const total = results.length

console.log('\n──────────────────────────────────────────────────────────')
console.log(`总计 ${total} 条：PASS=${passed}  FAIL=${failed.length}  待交付=${pending.length}${STRICT ? '（--strict）' : ''}`)
if (failed.length > 0) {
  console.log('FAIL 清单：')
  for (const entry of failed) console.log(`  - ${entry.id} [${entry.acceptance}] ${entry.title}：${entry.detail}`)
}
if (pending.length > 0) {
  console.log(`待交付清单（交付后复跑自动激活）：${pending.map((entry) => entry.id).join(',')}`)
}
console.log('──────────────────────────────────────────────────────────')

process.exit(failed.length === 0 ? 0 : 1)