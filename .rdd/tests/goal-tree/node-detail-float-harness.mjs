#!/usr/bin/env node
/**
 * 测试先行适配层 — 节点详情浮窗（结论/产出/回报 + 会话跳转）的「可观测面」
 * 归档 2026-12-07-goal-tree-display-ux · 任务 #2 · 节点 n8（DESIGN 阶段 QA·时机一）
 *
 * 需求：requirements/node-detail-float.md（验收标准 1–10）。
 *
 * 为什么需要这一层
 * ----------------
 * #2 是**双半边**交付：宿主半边补节点详情载荷（裁定结论原文、账本回调明细、
 * 认领会话身份等），客户端半边注册浮动面板承载（DSH sidebar-right 的 tab 类型 +
 * float destination）并在节点行点击时打开、渲染详情、支持会话跳转。
 *
 * 套件主体只断言需求语义（详情里能看到什么、点什么会发生什么），不绑实现形态；
 * 所有「怎么拿到渲染结果 / 怎么模拟打开」都收进本文件：
 *
 *   1. **宿主载荷**：用**既有宿主半边** aggregateGoalTrees 聚合一份合成 run
 *      （manifest / state/tree.json / claims / planner / ledger / 归档文档），
 *      套件拿到的就是条带与详情真实消费的载荷 —— 同时验证「详情字段由宿主只读
 *      聚合补出」而不是客户端自己读盘。
 *
 *   2. **客户端插件面**：沿用 tree-visual-harness 的元素树渲染器（微型 hooks
 *      运行时），并在其上加两件装配：
 *        a. **apply 记录器**：用假 ctx 执行插件的 apply()，捕获它注册的 slot
 *           （sidebar.right.pane.tab / conversation.input.dock …）、声明的 tab
 *           类型（ctx.sidebarRightTabs.register）、以及对任意 ctx 服务的调用
 *           （ctx.sidebarRight.openTab / ctx.uiWorkspace.openSession …）。命名
 *           空间用 Proxy 兜底：实现用哪个 DSH 通道都记录得下来，不预设名字。
 *        b. **详情面渲染**：按 DSH sidebar-right 的**公开 slot 契约**（项目代码
 *           里的 SidebarRightTabBody 组合 props）渲染详情 tab body；也支持
 *           「详情直接渲染进条带」的形态（行点击后元素树里出现详情文本）。
 *
 *   3. **交付探针**：详情面拿不到（未交付/适配不了）时抛 HarnessUnsupported 语义，
 *      套件判 SKIP-待交付（普通运行退出码 0），DEV 交付后同命令复跑自动激活；
 *      --strict（VERIFY 期必带）把待交付升为 FAIL，避免「没测到」当「通过」。
 *
 * 适配层绑定口径（VERIFY 会话按真实实现形态补绑，测试主体零改动）：
 *   - 宿主载荷：节点详情字段以「原文/值能在该节点载荷里被原样找到」判定，
 *     不绑字段名；裁定结论原文、回调 summary/verification、引用 ref 均按值查找。
 *   - 打开详情：节点行上任意可点元素 → 记录到的 open 调用携带该 nodeId，或
 *     渲染树里出现详情文本，二者任一即算「打开」。
 *   - 详情内容：优先渲染 sidebar-right tab body（keyed slot，key = 插件注册的
 *     tab 定义 id）；退而取「行点击后就地出现」的详情文本。
 *
 * 运行纪律：bundle 是构建产物 —— 先 `node scripts/build-dsh-goal-tree.mjs`，
 * 再跑套件（与 smoke.mjs / tree-visual-qa-verify.mjs 相同）。
 */

import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve, dirname } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import {
  HarnessUnsupported,
  createSession,
  elements,
  hasText,
  loadClientFace,
  localeOf,
  textOf,
} from './tree-visual-harness.mjs'

const here = dirname(fileURLToPath(import.meta.url))
export const REPO_ROOT = resolve(here, '..', '..', '..')
export const PKG_DIR = join(REPO_ROOT, 'dsh', 'rdd-goal-tree')

/** 假窗口里 `document.hidden` 必须是 false：轮询 hook 的 visibility 分支依赖它。 */
const PLAN = {
  // 原文类断言全部按值查找：这些字符串一旦被截断/改写就对不上，天然防「截断冒充原文」。
  settledNote:
    '裁定结论原文（完整）：该节点已完成「节点详情浮窗」的宿主载荷只读聚合与会话跳转接线，'
    + '账本回调、引用文件与认领会话身份三类证据齐备，可进入集成联调。\n'
    + '第二段（同样必须原样可达）：未产出条目已如实标注，未裁定节点未伪装完成，剪枝分支保留理由。',
  summary:
    '完成节点详情浮窗的宿主载荷聚合与浮窗承载接线：三处引用文件已落盘，返工轮记录见 rework_round1_report。',
  verification:
    '探针通过：详情字段齐备、浮窗可开、会话跳转可达；未产出项降级显示而非静默空白。',
  pruneReason: '该分支目标已被需求变更取代，保留痕迹不再推进（剪枝理由须在详情可见）。',
  runId: 'deliver-ndf-node-detail',
  archive: 'ndf-node-detail-archive',
  claimSession: 'session-worker-n3',
  claimSessionDev: 'session-worker-n7',
  plannerSession: 'session-planner-ndf',
  fullReportRel: 'reports/main-report.md',
  citationOkRel: 'reports/evidence-a.md',
  citationMissingRel: 'reports/not-produced.md',
  reworkRel: 'reports/rework-round1.md',
  requirementRel: 'requirements/node-detail-float.md',
  designRel: 'design/ndf-fixture-design.md',
}

/** 详情面文本里可接受的「未裁定 / 无回报 / 未产出 / 会话结束」降级措辞（需求口径）。 */
export const EMPTY_MARKERS = {
  unsettled: /尚未裁定|未裁定|待裁定|not settled/i,
  noReport: /无回报|尚未回报|未回报|暂无回报|没有回报|no report/i,
  unproduced: /未产出|未生成|不存在|missing|not produced/i,
  sessionEnded: /会话已结束|会话不存在|已结束|不可用|离线|unavailable|not live/i,
}

/** 该节点的任务正文带桥接模板 → 宿主会解析出需求/设计文档 chips（AC4 的「关联文档」面）。 */
function bridgeTask(title) {
  return `目标：完成「${title}」的 QA 阶段。需求文档：${PLAN.requirementRel}；`
    + `设计文档：${PLAN.designRel}；归档：${PLAN.archive}。`
}

/**
 * 一份覆盖「已裁定 / 未裁定 / 空态 / pruned / 有认领无回报 / legacy 回报」六种证据形态的 run。
 * 每个节点只承担一种形态，用例之间互不借用状态。
 */
export function buildDetailSpec() {
  const nodes = [
    { id: 'n1', parent: null, type: 'goal', title: '节点详情浮窗（结论/产出/回报 + 会话跳转）', task: '原始需求：点节点看结论与产出', status: 'pending', depends_on: [] },
    { id: 'n2', parent: 'n1', type: 'sub', title: '任务 2：节点详情浮窗', task: '需求容器', status: 'pending', depends_on: [] },
    {
      id: 'n3',
      parent: 'n2',
      title: '已裁定节点：宿主载荷 + 浮窗承载 + 跳转',
      task: bridgeTask('节点详情浮窗'),
      status: 'done',
      claimed_by: 'QA',
      last_verdict: 'done',
      last_confidence: 0.88,
      settled_note: PLAN.settledNote,
      ledger_refs: ['L9'],
      depends_on: [],
    },
    {
      id: 'n4',
      parent: 'n2',
      title: '已回报未裁定节点',
      task: '回报已入账但规划者尚未裁定。',
      status: 'reported',
      claimed_by: 'QA',
      last_verdict: 'inconclusive',
      last_confidence: 0.4,
      ledger_refs: ['L10'],
      depends_on: [],
    },
    {
      id: 'n5',
      parent: 'n2',
      title: '尚未认领/未回报的空态节点',
      task: '还没人认领，也还没有任何回调。',
      status: 'pending',
      depends_on: [],
    },
    {
      id: 'n6',
      parent: 'n2',
      title: '剪枝节点',
      task: '被剪掉的分支，理由必须可读。',
      status: 'pruned',
      pruned_reason: PLAN.pruneReason,
      pruned_at: '2026-12-08T02:00:00Z',
      depends_on: [],
    },
    {
      id: 'n7',
      parent: 'n2',
      title: '已认领未回报节点',
      task: '认领会话在，但还没有回报。',
      status: 'claimed',
      claimed_by: 'DEV',
      depends_on: [],
    },
    {
      id: 'n8',
      parent: 'n2',
      title: 'legacy 回报条目节点',
      task: '账本条目是旧形态（无 callback 字段）。',
      status: 'done',
      last_verdict: 'done',
      last_confidence: 0.7,
      ledger_refs: ['L11'],
      depends_on: [],
    },
  ]
  return {
    runId: PLAN.runId,
    archive: PLAN.archive,
    plannerSessionId: PLAN.plannerSession,
    claims: { n3: PLAN.claimSession, n7: PLAN.claimSessionDev },
    manifest: {
      run_id: PLAN.runId,
      state: 'running',
      goal: 'goal-tree 目标树展示效果优化（节点详情浮窗）',
      archive: PLAN.archive,
      created_at: '2026-12-08T00:00:00Z',
      budget: { node_width: 8, max_rounds: 12, max_nodes: 40 },
    },
    nodes,
    ledger: [
      {
        entry_id: 'L9',
        node_id: 'n3',
        worker: 'QA',
        reported_at: '2026-12-08T01:00:00Z',
        callback: {
          verdict: 'done',
          confidence: 0.88,
          summary: PLAN.summary,
          full_report: PLAN.fullReportRel,
          citations: [
            { ref: PLAN.citationOkRel, locator: 'L12' },
            { ref: PLAN.citationMissingRel, locator: 'L3' },
          ],
          extras: {
            verification: PLAN.verification,
            rework_round1_report: PLAN.reworkRel,
          },
        },
      },
      {
        entry_id: 'L10',
        node_id: 'n4',
        worker: 'QA',
        reported_at: '2026-12-08T01:10:00Z',
        callback: { verdict: 'inconclusive', confidence: 0.4, summary: '未完成：等待宿主载荷字段落地。', citations: [] },
      },
      // legacy 形态：没有 callback（宿主应降级为「无回报」而不是编造内容）
      { entry_id: 'L11', node_id: 'n8', worker: 'DEV', reported_at: '2026-12-08T01:20:00Z', summary: 'legacy row' },
    ],
    /** 归档内应在盘的文件（未产出项刻意不建：exists=false 是 AC4 的降级素材）。 */
    docs: [
      PLAN.requirementRel,
      PLAN.designRel,
      PLAN.fullReportRel,
      PLAN.citationOkRel,
      PLAN.reworkRel,
    ],
  }
}

/** 把 fixture 物化到临时根（含归档文档），再用既有宿主半边聚合。 */
export async function aggregateDetailFixture(spec = buildDetailSpec()) {
  const lib = await import(pathToFileURL(join(PKG_DIR, 'lib', 'goaltrees.js')).href)
  // 真实仓库布局：<repo>/.rdd/goal-trees/<run>/ + <repo>/.rdd/changes/archive/<归档>/
  // 宿主按 dirname(dirname(rootDir)) 推 repoRoot —— 摆错一层会让所有 DocLink.exists=false。
  const repoRoot = mkdtempSync(join(tmpdir(), 'rdgt-ndf-'))
  const goalRoot = join(repoRoot, '.rdd', 'goal-trees')
  const runDir = join(goalRoot, spec.runId)
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify(spec.manifest), 'utf8')
  writeFileSync(
    join(stateDir, 'tree.json'),
    JSON.stringify({ format_version: 1, run_id: spec.runId, updated_at: '2026-12-08T00:00:00Z', nodes: spec.nodes }),
    'utf8',
  )
  if (spec.plannerSessionId !== undefined && spec.plannerSessionId !== null) {
    writeFileSync(
      join(stateDir, 'planner.json'),
      JSON.stringify({ format_version: 1, run_id: spec.runId, dsh_session_id: spec.plannerSessionId, recorded_at: '2026-12-08T00:00:00Z' }),
      'utf8',
    )
  }
  if (spec.claims !== undefined) {
    mkdirSync(join(stateDir, 'claims'), { recursive: true })
    for (const [nodeId, sessionId] of Object.entries(spec.claims)) {
      writeFileSync(
        join(stateDir, 'claims', `${nodeId}.json`),
        JSON.stringify({ format_version: 1, run_id: spec.runId, node_id: nodeId, worker: 'QA', dsh_session_id: sessionId, claimed_at: '2026-12-08T00:00:00Z' }),
        'utf8',
      )
    }
  }
  if (spec.ledger !== undefined) {
    writeFileSync(join(stateDir, 'ledger.jsonl'), `${spec.ledger.map((entry) => JSON.stringify(entry)).join('\n')}\n`, 'utf8')
  }
  for (const rel of spec.docs ?? []) {
    const abs = join(repoRoot, '.rdd', 'changes', 'archive', spec.archive ?? spec.runId, ...rel.split('/'))
    mkdirSync(dirname(abs), { recursive: true })
    writeFileSync(abs, `fixture: ${rel}\n`, 'utf8')
  }
  const { runs } = await lib.aggregateGoalTrees(goalRoot)
  const run = runs.find((candidate) => candidate.runId === spec.runId) ?? null
  return {
    root: repoRoot,
    goalRoot,
    run,
    spec,
    cleanup: () => rmSync(repoRoot, { recursive: true, force: true }),
  }
}

/** 节点查表（找不到返回 null，由用例按「夹具缺失」判 FAIL）。 */
export function nodeOf(run, nodeId) {
  return run?.nodes?.find((node) => node.id === nodeId) ?? null
}

/** 深度收集一份载荷里的全部字符串值（用于「原文是否原样出现」的按值断言）。 */
export function stringsDeep(value, out = []) {
  if (typeof value === 'string') out.push(value)
  else if (Array.isArray(value)) for (const item of value) stringsDeep(item, out)
  else if (value !== null && typeof value === 'object') for (const item of Object.values(value)) stringsDeep(item, out)
  return out
}

/** 原文是否原样存在于该节点载荷（任一字符串包含即算；不绑字段名）。 */
export function includesTextDeep(value, needle) {
  return stringsDeep(value).some((text) => text.includes(needle))
}

/**
 * 原文是否被截断：载荷里有该原文的前缀、但没有完整原文。
 * 用于区分「字段未交付」（prefix 也没有 → 待交付）与「交付了但截断」（FAIL）。
 */
export function truncatedTextDeep(value, fullText, probeLength = 24) {
  if (includesTextDeep(value, fullText)) return false
  const prefix = fullText.slice(0, probeLength)
  return stringsDeep(value).some((text) => text.includes(prefix))
}

// ── 客户端装配：apply 记录器 ──────────────────────────────────────────────────

/**
 * 执行插件 apply()，捕获 slot 注册、tab 类型声明与任意 ctx 服务调用。
 * 命名空间用 Proxy 兜底：实现走 ctx.sidebarRight / ctx.sidebarRightTabs /
 * ctx.uiWorkspace 或别的通道，都记录在 calls 里，不预设 API 名。
 */
export function applyPlugin(face) {
  const calls = []
  const registrations = []
  const errors = []
  const record = (ns, method, args) => {
    calls.push({ ns, method, args })
  }
  const namespaceRecorder = (ns) => new Proxy(function noop() {}, {
    get(_target, prop) {
      if (typeof prop !== 'string') return undefined
      if (prop === 'then') return undefined // 别让假 ctx 被当成 thenable
      return (...args) => {
        record(ns, prop, args)
        return undefined
      }
    },
    apply(_target, _this, args) {
      record(ns, '()', args)
      return undefined
    },
  })
  const slots = {
    inject(_name, factory) {
      try {
        factory()
      } catch (error) {
        errors.push(`slots.inject: ${String(error?.message ?? error)}`)
      }
      return () => {}
    },
    register(definition, Component) {
      registrations.push({
        slot: definition?.name ?? null,
        key: definition?.key ?? null,
        id: definition?.id ?? null,
        definition: definition ?? {},
        Component: Component ?? definition?.Component ?? null,
      })
      return { dispose() {} }
    },
  }
  const base = {
    slots,
    locale: { register: (...args) => { record('locale', 'register', args); return () => {} } },
    effect: (factory, label) => {
      try {
        const disposer = factory()
        return typeof disposer === 'function' ? () => disposer() : () => {}
      } catch (error) {
        errors.push(`effect(${String(label ?? '')}): ${String(error?.message ?? error)}`)
        return () => {}
      }
    },
  }
  const ctx = new Proxy(base, {
    get(target, prop) {
      if (prop in target) return target[prop]
      if (typeof prop !== 'string') return undefined
      if (prop === 'then') return undefined
      return namespaceRecorder(prop)
    },
  })
  try {
    face.apply(ctx)
  } catch (error) {
    errors.push(`apply: ${String(error?.message ?? error)}`)
  }
  return { calls, registrations, errors }
}

/** 插件声明的 tab 类型（ctx.sidebarRightTabs.register(def) 的参数）。 */
export function declaredTabTypes(applied) {
  return applied.calls
    .filter((call) => call.ns === 'sidebarRightTabs' && call.method === 'register')
    .map((call) => call.args[0])
    .filter((definition) => definition !== undefined && definition !== null)
}

/** 详情 tab body 的注册（keyed slot：key = 该 tab 定义的 id）。 */
export function tabBodyRegistrations(applied) {
  return applied.registrations.filter((registration) => (registration.slot ?? '').includes('sidebar.right.pane.tab')
    && (registration.slot ?? '').endsWith('.pane.tab'))
}

/** 条带 dock 的注册（conversation.input.dock）。 */
export function dockRegistration(applied) {
  return applied.registrations.find((registration) => registration.slot === 'conversation.input.dock') ?? null
}

/** 插件自己注册的中文文案表（`ctx.locale.register(NS, {zh,en})` 的 zh 段）——断言的唯一真源。 */
export function pluginLocale(face) {
  const applied = applyPlugin(face)
  for (const call of applied.calls) {
    if (call.ns !== 'locale' || call.method !== 'register') continue
    const dictionaries = call.args[1]
    if (dictionaries !== null && typeof dictionaries === 'object' && dictionaries.zh !== undefined) {
      return (key) => (typeof dictionaries.zh[key] === 'string' ? dictionaries.zh[key] : key)
    }
  }
  return localeOf()
}

/**
 * 会话列表的最小形态：当前会话 + 夹具里**仍在列表**的认领会话。
 * n3 的认领会话在列表中 → open 门控（可跳转）；n7 的认领会话刻意不放进列表
 * （AC-10 的「会话已结束」对照），不能为了 TC-241 放宽门控。
 */
function sessionListFor(root, sessionId) {
  const byId = {
    [sessionId]: { cwd: root, id: sessionId, displayTitle: '规划者会话' },
  }
  const ids = [sessionId]
  if (sessionId !== PLAN.claimSession) {
    byId[PLAN.claimSession] = { cwd: root, id: PLAN.claimSession, displayTitle: 'QA 工作会话 n3' }
    ids.push(PLAN.claimSession)
  }
  return { ids, byId, current: sessionId }
}

// ── 客户端装配：详情面渲染 ────────────────────────────────────────────────────

function recordedActions(calls) {
  return {
    openResource: (...args) => { calls.push({ ns: 'tabActions', method: 'openResource', args }) },
    openTab: (...args) => { calls.push({ ns: 'tabActions', method: 'openTab', args }) },
    close: (...args) => { calls.push({ ns: 'tabActions', method: 'close', args }) },
    bindCommands: () => () => {},
  }
}

function tabInfoFor(kind, nodeId, actions) {
  const address = `rdd-goal-tree://node-detail/${nodeId}`
  return {
    sidebar: { expanded: true, fullscreen: false },
    panel: { id: 'float1', isFloating: true },
    tab: {
      id: 'tab-node-detail',
      kind,
      title: '节点详情',
      address,
      navigation: { address, params: { runId: PLAN.runId, nodeId }, revision: 1 },
      signal: new AbortController().signal,
      actions,
      visible: true,
    },
  }
}

/** DSH sidebar-right tab body 的组合 props（公开 slot 契约；缺的钩子按最小语义 stub）。 */
function composedBodyProps({ root, run, sessionId, nodeId, calls, t, kind, injected = {} }) {
  const actions = recordedActions(calls)
  const tabInfo = tabInfoFor(kind, nodeId, actions)
  return {
    sessionId,
    useTabInfo: () => tabInfo,
    useSessions: (selector) => selector(sessionListFor(root, sessionId)),
    useStore: (selector) => (typeof selector === 'function' ? selector({}) : undefined),
    actions,
    refresh: () => {},
    focus: () => {},
    placeBeside: () => {},
    setAutoRefresh: () => {},
    renderSlot: () => null,
    renderFactorySlot: () => null,
    renderKeyedSlot: () => null,
    t,
    useContextMenu: () => ({ getTriggerProps: () => ({}) }),
    // 详情实现若从 props 直接取入口，也都给上（不被用则无副作用）
    params: { runId: PLAN.runId, nodeId },
    runId: PLAN.runId,
    nodeId,
    run,
    node: nodeOf(run, nodeId),
    tabInfo,
    tab: tabInfo.tab,
    // slot 框架按 inject(sessionId) 注入进 body 的真实闭包（openDoc / onOpenSession / pollMs）后置覆盖
    ...(injected ?? {}),
  }
}

/**
 * 假 fetch / 定时器：轮询 hook 在 Node 里跑起来，但不会真的挂住进程或触网。
 * `/rdd-goal-tree/node` 走**真实宿主投影** buildNodeDetailView（详情面板的主数据源）；
 * 其余请求回条带载荷。`detailFactory` 缺省时 `/node` 回 node:null（旧宿主降级路径）。
 */
function installClientEnv(root, run, detailFactory) {
  const previous = {
    fetch: globalThis.fetch,
    setInterval: globalThis.setInterval,
    clearInterval: globalThis.clearInterval,
  }
  globalThis.fetch = async (input) => {
    const url = String(input)
    if (url.includes('/rdd-goal-tree/node')) {
      try {
        const parsed = new URL(url, 'http://fixture.local')
        const runId = parsed.searchParams.get('run') ?? run?.runId ?? null
        const nodeId = parsed.searchParams.get('node')
        const node = detailFactory === undefined || nodeId === null || runId === null
          ? null
          : await detailFactory(runId, nodeId)
        return { ok: true, status: 200, json: async () => ({ node }) }
      } catch {
        return { ok: false, status: 500, json: async () => ({}) }
      }
    }
    return { ok: true, status: 200, json: async () => ({ repoRoot: root, runs: run === null ? [] : [run] }) }
  }
  globalThis.setInterval = () => 0
  globalThis.clearInterval = () => {}
  return () => {
    globalThis.fetch = previous.fetch
    globalThis.setInterval = previous.setInterval
    globalThis.clearInterval = previous.clearInterval
  }
}

/** 让异步 hook（轮询 fetch → setState）落地：flush effects、等微任务、再重渲染。 */
export async function settleSession(session, rounds = 4) {
  for (let index = 0; index < rounds; index += 1) {
    session.flushEffects()
    await new Promise((resolveTick) => setTimeout(resolveTick, 0))
    session.rerender()
  }
  return session
}

function rowCandidates(root) {
  return elements(root, (node) => {
    if (node.props?.['data-node-id'] !== undefined) return true
    if (node.props?.role === 'treeitem') return true
    return node.tag === 'li'
  })
}

function rowIdOf(node) {
  for (const attr of ['data-node-id', 'data-id', 'data-node']) {
    const value = node.props?.[attr]
    if (typeof value === 'string' && /^n\d+$/.test(value)) return value
  }
  const stripped = textOf(node).replace(/^[^\p{L}\p{N}]*/u, '')
  const match = /^(n\d+)\b/.exec(stripped)
  return match === null ? null : match[1]
}

function clickablesIn(node) {
  const found = []
  const walk = (child) => {
    if (child === null || typeof child !== 'object' || !Array.isArray(child.children)) return
    if (typeof child.props?.onClick === 'function' || child.tag === 'button' || child.props?.role === 'button') found.push(child)
    for (const grand of child.children) walk(grand)
  }
  walk(node)
  return found
}

/** 展开树：逐个试点可点元素，直到目标行可见（最多 6 次），找不到就原样返回。 */
function revealRows(session, nodeId) {
  for (let attempt = 0; attempt < 6; attempt += 1) {
    if (rowCandidates(session.root).some((row) => rowIdOf(row) === nodeId)) return session
    const controls = elements(session.root, (node) => typeof node.props?.onClick === 'function' || node.tag === 'button')
    let progressed = false
    for (const control of controls) {
      const before = rowCandidates(session.root).length
      session.click(control)
      const after = rowCandidates(session.root).length
      if (after > before) {
        progressed = true
        break
      }
      session.click(control) // 无变化：还原后继续
    }
    if (!progressed) return session
  }
  return session
}

/** 点击目标节点行：返回点击前后的 open 调用增量。 */
function clickNodeRow(session, nodeId, calls) {
  const row = rowCandidates(session.root).find((candidate) => rowIdOf(candidate) === nodeId)
  if (row === undefined) throw new HarnessUnsupported(`渲染树里没有节点 ${nodeId} 的行（树未展开或未渲染）`)
  const targets = clickablesIn(row)
  if (targets.length === 0) throw new HarnessUnsupported(`节点 ${nodeId} 的行上没有可点元素（AC1 入口未交付）`)
  const before = calls.length
  for (const target of targets) {
    session.click(target)
    const opened = calls.slice(before)
    if (opened.length > 0) return { session, calls: opened, restored: false }
  }
  // 都没触发 open：还原（最后一次点击可能改过状态）
  session.click(targets[targets.length - 1])
  return { session, calls: [], restored: true }
}

function openCallsWithNode(calls, nodeId) {
  return calls.filter((call) => JSON.stringify(call.args ?? []).includes(nodeId))
}

function textOfAll(node) {
  return textOf(node)
}

/**
 * 打开并取得某节点的详情面。
 *
 * 返回：
 *   available  —— 是否拿到详情面（false = 待交付/适配层未绑定）
 *   mechanism  —— 'tab-body' | 'inline' | 'callback' | 'none'
 *   text/root  —— 详情面文本与元素树（mechanism=callback 时为 null）
 *   calls      —— 打开/跳转/文档通道的全部记录
 *   tabTypes   —— 插件声明的 tab 类型（供入口断言）
 *
 * @param face 客户端插件面（loadClientFace().face）
 * @param fixture {root, run} aggregateDetailFixture 的产物
 * @param nodeId 目标节点
 * @param options { sessionId, marker }
 */
export async function probeDetail(face, fixture, nodeId, options = {}) {
  const { root, run } = fixture
  const t = options.t ?? localeOf()
  const target = nodeOf(run, nodeId)
  // 可用性判据按该节点自己的标识，不绑 n3 的裁定原文（各节点详情都要能被观测）
  const marker = options.marker ?? target?.title ?? nodeId
  const sessionId = options.sessionId ?? PLAN.plannerSession
  const applied = applyPlugin(face)
  const tabTypes = declaredTabTypes(applied)
  const bodies = tabBodyRegistrations(applied)
  const lib = await import(pathToFileURL(join(PKG_DIR, 'lib', 'goaltrees.js')).href)
  const detailFactory = (runId, wanted) => lib.buildNodeDetailView(root, runId, wanted)
  const restore = installClientEnv(root, run, detailFactory)
  const found = { available: false, mechanism: 'none', reason: '', text: '', root: null, calls: applied.calls, tabTypes, applied }
  try {
    // ① 详情 tab body（sidebar-right 浮动面板的承载面）
    for (const registration of bodies) {
      const kind = registration.key ?? registration.id ?? 'node-detail'
      const inject = registration.definition?.inject
      const injected = typeof inject === 'function' ? inject(sessionId) : {}
      const props = composedBodyProps({ root, run, sessionId, nodeId, calls: applied.calls, t, kind, injected })
      try {
        const session = createSession(registration.Component, props)
        await settleSession(session)
        const text = textOfAll(session.root)
        if (text.includes(marker) || (options.acceptAny === true && text.trim() !== '')) {
          return { ...found, available: true, mechanism: 'tab-body', text, root: session.root, session, registration }
        }
      } catch (error) {
        if (!(error instanceof HarnessUnsupported)) throw error
        found.reason = `tab body 渲染受阻：${String(error.message).slice(0, 120)}`
      }
    }

    // ② 行点击后就地出现的详情面（浮窗内容渲染进条带/对话区的形态）
    const dock = dockRegistration(applied)
    if (dock !== null && dock.Component !== null) {
      const props = {
        ...composedBodyProps({ root, run, sessionId, nodeId, calls: applied.calls, t, kind: 'dock' }),
        sessionId,
        useSessions: (selector) => selector(sessionListFor(root, sessionId)),
        t,
      }
      try {
        const session = createSession(dock.Component, props)
        await settleSession(session)
        revealRows(session, nodeId)
        const beforeText = textOfAll(session.root)
        const clicked = clickNodeRow(session, nodeId, applied.calls)
        await settleSession(session)
        const afterText = textOfAll(session.root)
        if (afterText.includes(marker) && (afterText.length > beforeText.length || !beforeText.includes(marker))) {
          return { ...found, available: true, mechanism: 'inline', text: afterText, root: session.root, session, openCalls: clicked.calls }
        }
        if (clicked.calls.length > 0) {
          return {
            ...found,
            available: true,
            mechanism: 'callback',
            reason: '打开请求已记录，但详情面渲染入口尚未由适配层绑定（VERIFY 期按实现形态补绑 tab body）',
            openCalls: clicked.calls,
            dockSession: session,
          }
        }
      } catch (error) {
        if (!(error instanceof HarnessUnsupported)) throw error
        found.reason = `条带渲染受阻：${String(error.message).slice(0, 120)}`
      }
    }

    // ③ 插件面直接导出的详情组件（不注册 slot、由宿主注入的另一种形态）
    for (const [name, Component] of Object.entries(face)) {
      if (typeof Component !== 'function') continue
      if (!/(detail|float|nodecard|nodepanel|drawer|popover)/i.test(name)) continue
      try {
        const session = createSession(Component, composedBodyProps({ root, run, sessionId, nodeId, calls: applied.calls, t, kind: name }))
        await settleSession(session)
        const text = textOfAll(session.root)
        if (text.includes(marker)) {
          return { ...found, available: true, mechanism: 'tab-body', text, root: session.root, session, exportedName: name }
        }
      } catch (error) {
        if (!(error instanceof HarnessUnsupported)) throw error
      }
    }
  } finally {
    restore()
  }
  if (found.reason === '') {
    found.reason = tabTypes.length === 0 && bodies.length === 0
      ? '详情面未交付：插件未声明详情 tab 类型/body（sidebarRightTabs.register + sidebar.right.pane.tab 均缺席）'
      : '详情面已注册但适配层拿不到内容（渲染受阻或数据源未绑定；VERIFY 期补绑）'
  }
  return found
}

/**
 * 入口探针：从条带（插件注册的 conversation.input.dock 组件）里点目标节点行，
 * 返回打开请求（任意 ctx 服务调用 / 注入回调）与渲染树变化。
 *
 * @param face 客户端插件面
 * @param fixture {root, run}
 * @param nodeId 目标节点
 * @param options { sessionId, repeat, cycle }
 *   repeat —— 连续点同一行 N 次（AC1 去重：每次的打开身份必须一致）
 *   cycle  —— 打开后点「关闭」，再点开一次（AC1 重开：关闭后仍能打开）
 */
export async function probeEntry(face, fixture, nodeId, options = {}) {
  const { root, run } = fixture
  const t = options.t ?? localeOf()
  const sessionId = options.sessionId ?? PLAN.plannerSession
  const repeat = Math.max(1, options.repeat ?? 1)
  const applied = applyPlugin(face)
  const dock = dockRegistration(applied)
  const lib = await import(pathToFileURL(join(PKG_DIR, 'lib', 'goaltrees.js')).href)
  const detailFactory = (runId, wanted) => lib.buildNodeDetailView(root, runId, wanted)
  const restore = installClientEnv(root, run, detailFactory)
  const result = {
    available: false,
    mechanism: 'none',
    openCalls: [],
    clickCalls: [],
    closeCalls: [],
    reopenCalls: [],
    text: '',
    reason: '',
    session: null,
    tabTypes: declaredTabTypes(applied),
  }
  try {
    if (dock === null || dock.Component === null) {
      result.reason = '插件未注册 conversation.input.dock 入口（条带不可渲染）'
      return result
    }
    const props = {
      ...composedBodyProps({ root, run, sessionId, nodeId, calls: applied.calls, t, kind: 'dock' }),
      sessionId,
      useSessions: (selector) => selector(sessionListFor(root, sessionId)),
      t,
    }
    const session = createSession(dock.Component, props)
    await settleSession(session)
    revealRows(session, nodeId)
    result.session = session

    const beforeText = textOfAll(session.root)
    for (let index = 0; index < repeat; index += 1) {
      const clicked = clickNodeRow(session, nodeId, applied.calls)
      await settleSession(session)
      result.openCalls.push(...clicked.calls)
      result.clickCalls.push({ index, calls: clicked.calls })
    }
    const afterText = textOfAll(session.root)
    result.text = afterText
    const marker = options.marker ?? PLAN.settledNote
    result.available = result.openCalls.length > 0 || (afterText.includes(marker) && !beforeText.includes(marker))

    if (options.cycle === true && result.available) {
      // 打开后关闭 → 再点开一次。浮窗关闭是 DSH sidebar-right 载体的 chrome
      // （body 不渲染关闭按钮），所以关闭走 tab 的 actions.close()；条带若自带
      // 关闭控件（就地浮层形态）则优先点它。
      const closeTarget = elements(session.root, (node) => {
        const clickable = typeof node.props?.onClick === 'function' || node.tag === 'button' || node.props?.role === 'button'
        return clickable && /关闭|close|收起详情|×/i.test(textOf(node))
      })[0]
      let closed = false
      if (closeTarget !== undefined) {
        session.click(closeTarget)
        await settleSession(session)
        closed = true
      } else if (props.actions !== undefined && typeof props.actions.close === 'function') {
        const beforeClose = applied.calls.length
        props.actions.close()
        result.closeCalls = applied.calls.slice(beforeClose)
        closed = true
      }
      if (!closed) {
        result.cycleReason = '关闭通道不可观测（既无关闭控件，也无 tab actions.close）'
      } else {
        try {
          revealRows(session, nodeId)
          const reopened = clickNodeRow(session, nodeId, applied.calls)
          await settleSession(session)
          result.reopenCalls.push(...reopened.calls)
        } catch (error) {
          if (!(error instanceof HarnessUnsupported)) throw error
          result.cycleReason = `关闭后重开受阻：${String(error.message).slice(0, 100)}`
        }
      }
    }

    if (!result.available) result.reason = '节点行点击未产生打开请求，且渲染树无变化（AC1 入口未交付）'
  } catch (error) {
    if (!(error instanceof HarnessUnsupported)) throw error
    result.reason = String(error.message).slice(0, 160)
  } finally {
    restore()
  }
  return result
}

/** 详情面是否只读：控件文案里不得出现写动作动词（只扫可点控件，正文里的「裁定」不算）。 */
const WRITE_CONTROL = /(?:^|\s)(?:settle|prune|dispatch|claim|graft|conclude|派发|剪枝|认领|裁定为|结算)(?:\s|$|：|:)/i

export function writeControls(root) {
  const found = []
  const walk = (node) => {
    if (node === null || typeof node !== 'object' || !Array.isArray(node.children)) return
    const clickable = typeof node.props?.onClick === 'function' || node.tag === 'button' || node.props?.role === 'button'
    if (clickable && WRITE_CONTROL.test(textOf(node))) found.push(textOf(node).slice(0, 40))
    for (const child of node.children) walk(child)
  }
  walk(root)
  return found
}

/** 元素树里是否出现可选的 run 切换控件（select / listbox / 「切换 run」文案）。 */
export function runSwitcherControls(root) {
  const found = []
  const walk = (node) => {
    if (node === null || typeof node !== 'object' || !Array.isArray(node.children)) return
    const isSelect = node.tag === 'select' || node.props?.role === 'listbox' || node.props?.role === 'combobox'
    const mentionsRunSwitch = /切换\s*(?:目标树|树|run)|run\s*切换|switch\s*run/i.test(textOf(node))
    if (isSelect || mentionsRunSwitch) found.push({ tag: String(node.tag ?? ''), text: textOf(node).slice(0, 40) })
    for (const child of node.children) walk(child)
  }
  walk(root)
  return found
}

/** 节点载荷里「详情字段是否齐备」的探针（值为准，字段名为辅）。 */
export function hostDetailProbe(run, nodeId) {
  const node = nodeOf(run, nodeId)
  if (node === null) return { present: false, missing: ['node'] }
  const missing = []
  if (!includesTextDeep(node, PLAN.settledNote)) missing.push('settledNote')
  if (!includesTextDeep(node, PLAN.summary)) missing.push('report.summary')
  if (!includesTextDeep(node, PLAN.verification)) missing.push('report.verification')
  if (!includesTextDeep(node, PLAN.citationOkRel)) missing.push('report.citations')
  if (!includesTextDeep(node, PLAN.prunedReason)) missing.push('prunedReason')
  return { present: missing.length === 0, missing, node }
}

/**
 * 出厂自检：用一份**已知可被探测**的合成插件面跑一遍 entry/detail 探针。
 * 探针一旦因适配层自身原因失效（元素树/apply 记录/渲染入口），先行运行会
 * 静默给出「待交付」而不是报错——这条自检把「适配层坏了」变成显式装配失败。
 * @returns {Promise<{ok: boolean, detail: string}>}
 */
export async function selfTestDetection() {
  const openLog = []
  const mockFace = {
    inject: [],
    apply(ctx) {
      ctx.sidebarRightTabs.register({ id: 'self-node-detail', kind: 'node-detail', title: () => '节点详情' })
      ctx.slots.inject('sidebar.right.pane.tab', () => ctx.slots.register(
        { name: 'sidebar.right.pane.tab', key: 'self-node-detail', locale: 'self' },
        (props) => {
          const params = props?.tabInfo?.tab?.navigation?.params ?? {}
          const node = (props?.run?.nodes ?? []).find((candidate) => candidate.id === params.nodeId)
          return {
            $$el: true,
            type: 'div',
            props: {
              children: [
                { $$el: true, type: 'pre', props: { children: String(node?.selfTestNote ?? '') } },
                { $$el: true, type: 'button', props: { onClick: () => props?.actions?.close(), children: '关闭' } },
              ],
            },
          }
        },
      ))
      ctx.slots.inject('conversation.input.dock', () => ctx.slots.register(
        { name: 'conversation.input.dock', id: 'self', order: 1 },
        (props) => {
          const run = props?.run ?? { runId: 'self', nodes: [] }
          return {
            $$el: true,
            type: 'ul',
            props: {
              children: (run.nodes ?? []).map((node) => ({
                $$el: true,
                type: 'li',
                props: {
                  'data-node-id': node.id,
                  onClick: () => {
                    openLog.push(node.id)
                    ctx.sidebarRight.openTab('node-detail', { destination: 'float', params: { runId: run.runId, nodeId: node.id } })
                  },
                  children: `${node.id} ${node.title ?? ''}`,
                },
              })),
            },
          }
        },
      ))
      ctx.effect(() => () => {}, 'self-test')
    },
  }
  const run = {
    runId: PLAN.runId,
    plannerSessionId: null,
    nodes: [
      { id: 'n1', title: '自检节点', claimSessionId: null, selfTestNote: 'SELF-OK-NOTE' },
      { id: 'n2', title: '自检兄弟', claimSessionId: null },
    ],
  }
  const entry = await probeEntry(mockFace, { root: tmpdir(), run }, 'n1', {})
  const detail = await probeDetail(mockFace, { root: tmpdir(), run }, 'n1', { marker: 'SELF-OK-NOTE' })
  const ok = openLog.includes('n1')
    && entry.available
    && entry.openCalls.length > 0
    && detail.available
    && detail.text.includes('SELF-OK-NOTE')
  return {
    ok,
    detail: `entry=${entry.available}(opens=${entry.openCalls.length},clicked=${openLog.join(',') || 'none'})；detail=${detail.available}/${detail.mechanism}；reason=${entry.reason || detail.reason || '（无）'}`,
  }
}

/** 宿主半边聚合前后状态文件指纹（只读证明：聚合不得改写落盘状态）。 */
export function stateFingerprint(root, runId) {
  const files = ['manifest.json', join('state', 'tree.json'), join('state', 'ledger.jsonl'), join('state', 'planner.json')]
  return files.map((rel) => {
    const path = join(root, runId, rel)
    try {
      const content = readFileSync(path, 'utf8')
      return `${rel}:${content.length}:${content}`
    } catch {
      return `${rel}:missing`
    }
  }).join('|')
}

export { PLAN }