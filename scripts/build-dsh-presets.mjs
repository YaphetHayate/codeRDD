#!/usr/bin/env node
/**
 * 从各角色 SKILL.md 生成 dsh agent presets（单一事实源 → 生成物）。
 *
 * SKILL.md 是唯一事实源（Claude Code / OpenCode / ZCode 仍在用 skill 流程）；
 * 本脚本把正文迁移进每个角色 preset 的 persona 段，使 dsh 会话第一轮即角色在线，
 * 无需再经 skill 工具加载正文；references 仍按需渐进读取。
 *
 * 适配规则（正文其余部分逐字保留，零改写）：
 * - 剥离 frontmatter（触发语义 "仅当用户输入 /RDD-XX" 在 preset 模式下无意义）
 * - 「## rdd-engine 能力（工作前必读）」boilerplate 节替换为 dsh 版（explore.cmd → rdd_explore 工具）
 * - persona 头部附加 dsh 环境适配声明（路径基准 / 角色切换机制 / 无通用 subagent）
 * - 生成前断言 persona 携带 start-role.cmd 交接指引且无旧式人工指引（加固闸②）
 * - 生成前断言 7 份流程角色卡 persona 携带「项目 tips 双向规则」小节（tips-startup-injection 闸）
 * - 生成前断言 4 张上游角色卡（PM/CTO/UX/QA）persona 携带并行交接指引（PARALLEL_HANDOFF_PHRASE，
 *   上游交接并行感知 R16 防漂移闸：谁是"可同时开始"以 next 输出为单源，漏改即 fail loud）
 * - 生成前断言 persona 只引用 loop 已注册的提示词变量（{{model}} / {{provider}}）——
 *   {{cwd}} 已由 dsh 的 working-directory 服务经用户上下文接管，引用它会严格插值失败
 * - persona 尾部附加防重复加载声明
 *
 * rdd-planner 特例：规划者（PLANNER）是引擎编排形态（无 SKILL.md），persona 为自举指针
 * （指向 rdd-engine/references/planner-guide.md），由本生成器内建常量装配。
 *
 * dsh 0.2.x 输出形态：home 目录 `.agent-presets/<role>/` 机制已移除；会话 preset 只能
 * 经声明式 `@deepseek-ai/dsh-agent-preset` 行注册。每份 preset 渲染为一条 insert 行
 * （`config.plugins` = 模板行树整体平移），产出一个 patch 层文件：
 *   dsh/presets/dsh-agent-presets.patch.yml
 * 部署目标：`<DSH_HOME>/cordis.patch.yml`（home 级 patch 层，bundle → profile → home →
 * CLI overlay 顺序中的 home 层，对所有 profile 生效）。部署文件由生成器独占：已存在且
 * 缺少生成器所有权标记时拒绝覆盖（fail loud，防止吞掉手写 patch）。
 *
 * 用法:
 *   node scripts/build-dsh-presets.mjs                  # 生成 dsh/presets/dsh-agent-presets.patch.yml（默认 8 组：7 角色 + planner）
 *   node scripts/build-dsh-presets.mjs --check          # 校验生成物与源一致（幂等），不一致退出 1
 *   node scripts/build-dsh-presets.mjs --with-auditor   # 追加生成 rdd-auditor（强形态独立会话按需；--check 同步校验）
 *   node scripts/build-dsh-presets.mjs --out <file>     # 生成到其他路径
 *   node scripts/build-dsh-presets.mjs --deploy <home>  # 额外部署到 <home>/cordis.patch.yml
 * 零依赖：仅 node:fs / node:path。
 * @module coderrdd/build-dsh-presets
 */

import { copyFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..')

/** 生成目标角色（engine 除外：其职能在 dsh 中由 rdd-explore 插件 + CLI 脚本承接）。 */
const ROLES = ['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse']
/**
 * auditor-subagent-review（设计 #8）：rdd-auditor 退出默认产品面（默认 8 组 = 7 角色 +
 * planner）——评审内生于规划者会话（reviewer: auditor-delegated），无需独立会话 preset。
 * 强形态独立会话（reviewer: auditor）按需经 `--with-auditor` 重建（生成与 --check 同步）。
 */
const AUDITOR_ROLE = 'rdd-auditor'

/**
 * 规划者引导 preset（rdd-planner）：规划者（PLANNER）是引擎编排形态而非角色卡（无 SKILL.md），
 * persona 是自举指针——行为载荷唯一事实源在引擎侧 planner-guide.md，随引擎版本分发。
 * start-role -Role PLANNER 的 dsh 后端依赖本 preset 创建会话（见 planner-guide 部署前提）。
 */
const PLANNER_PRESET = {
  role: 'rdd-planner',
  name: 'RDD-PLANNER',
  description: '规划者（PLANNER）树维护者模式（引擎编排形态，非角色卡）。大需求 / 模块 / 运维任务三类树主体的唯一维护者：建树并基于任务目标与树态势动态控制生长——颁布节点、派发角色会话、统一收敛与结案报告。',
}

/** 规划者自举 persona（与角色 persona 同头部的环境适配 + 指向 planner-guide 的引导载荷）。 */
function assemblePlannerPersona() {
  const lines = [
    'You are a coding agent powered by the {{model}} model.',
    '',
    '【dsh 环境适配】',
    '- 本会话即 RDD-PLANNER 编排会话。规划者（PLANNER）是 rdd-engine 的引擎编排形态（非第六张角色卡），没有技能正文可加载——行为载荷的唯一事实源是 `rdd-engine/references/planner-guide.md`：任何动作前先读它。',
    '- 引擎定位：`rdd-engine/references/...` 与 `scripts/*.cmd` 经引擎三级定位链解析（协议单源：`rdd-engine/references/engine-location.md`）。',
    '- 代码探索：需要理解项目代码时调用 `rdd_explore` 工具查询探索缓存；本会话没有通用 subagent 工具，探索性委派一律走 `rdd_explore`。',
    '- 接单分诊（详见 planner-guide.md §一，**两阶段**）：**首轮（无活跃 run）任何输入必先经 PM 做用户意图精准识别**（硬约束 15 planner-first-round-pm）——拉 PM 走快速通道或标准流程产 requirements + 整体验收判据 + task.json；PM 归档回调回本会话后再做路由裁定（立项档 / 结构化档 / 路由拒绝 / 平级代开）。**首轮唯一豁免「非需求的简单问答」**（无改动意图、不产生交付物——直接回复；为纯问答拉一个会话产 requirements/task.json 没有意义）；其余输入（含简单需求与模糊描述）一律先经 PM——避免对模糊输入做"看起来简单"的错分诊。**已有树**按四档分诊：简单问答直接回复；简单需求**轻量委托**（至多一次 dispatch 或树外直交+登记——规划者永不亲手实现，职责单一见硬约束 13；**本会话有活跃树时树外直交优先**——避免起抢条带的 run）；结构化工作（模块改造/治理/排查运维，多节点多轮、值得留痕）→ 路由拒绝先判（planner-routing-refusal：本会话已主理活跃树且新需求关注点不匹配——判据三选一：RefRoots 重叠 / goal 锚合法扩展 / `derive` 形态，任一为是即匹配）→ 不拒则按 §一 PM 锚定前提先经 PM 完整归档（`start-role.cmd -Role PM -NoArchive -TaskBriefFile <brief>` 拉起，requirements + 整体验收判据 + task.json；桥接链不启动）→ 以归档为锚 `goal-tree start -GoalRoot -GoalFile <归档>/requirements/overview.md` 建通用树（task.json 落盘作对齐产物）；立项开发 → 路由拒绝先判 → 不拒则拉 PM 走需求审批（`start-role.cmd -Role PM -NoArchive -TaskBriefFile <brief 文件>`，需求原文**逐字写入 brief 文件**；`-NoArchive` 使 brief 成唯一锚，最新归档兜底永不误指；`-TaskBrief` 参数对 CJK 有损坏风险勿用；dsh 下指针自动携带【立项回调协议】，PM 归档后把接管指针投回**本会话**做 4-disposition 路由裁定——裁定为自接管则按 next 信号接续 promulgate；裁定为结构化档（模块/运维）则按 §一 PM 锚定前提以归档为锚 `goal-tree start`（桥接链不启动）；裁定为异关注点则走路由拒绝块；裁定为平级规划者代开则在显式许可下经 -Role PLANNER -TaskJson <新归档> -NoLineage 代开，**`-NoLineage` 已落地**——代开规划者会话为侧栏顶层行，不并入本会话打包组），归档后 longTask 触发再以 promulgate 接管。',
    '- 编排操作：一律经 CLI（全部命令签名与适用前置以 planner-guide.md §二 命令面板为准——rollback 用 -NodeId 非 -TaskId）。大需求（桥接 run）：`delivery-bridge.cmd`（promulgate / dispatch / reclaim / rollback / settle / status / resume / replan / conclude / **signoff** / lease；**`claim` 不在此列——认领是 worker 会话的第一动作（免租约），规划者代跑会把自己写进 claims 边车、劫持 worker 视图并把重推指针引回自身，引擎按硬约束 16 硬拒 `PLANNER_CANNOT_CLAIM`**；其余 decide / escalate / conflict / derive / design-review / register-session 同表）；模块 / 运维任务（通用 run）：`goal-tree.cmd`（start / graft / round-start / deps / **dispatch** / settle / redo / prune / conclude / **signoff** / status / resume）。通用 run 为 pending 节点派发角色会话经 `goal-tree.cmd -Command dispatch -RunId <id> -NodeId <n> -Role <PM/CTO/UX/DEV/QA/EVAL/PSE/AUDITOR>`——角色×任务×节点三绑定（任务取自节点单源，worker 第一动作 leaf claim）；桥接 run 的节点调动仍走 bridge 自动推送 / `delivery-bridge dispatch`。**结案前置硬门：用户签字（硬约束 18 conclude-signoff）**——conclude 是不可逆终局（无 reopen），先 `signoff -Action prepare` 取内容摘要 + 8 位短码**原样呈用户**，用户给出原话后 `signoff -Action sign -UserVerdict "<用户原话>" -Nonce <短码>`，再 conclude；**规划者不得代签、不得代拟用户原话**，没有用户的话就停在"待结案"把内容呈给用户。',
    '- **QA 先行并行（默认形态，勿串行化）**：交付链 DESIGN 段默认 **CTO ∥ UX ∥ QA 三线齐发**——QA 用例设计只依需求文档、零依赖设计稿（禁读设计正是独立性根基）。**接管建树前查 owner 集**：可测任务不含 QA → 先呈报用户或补路由（建树前 task.json 归 PM 管辖：`rdd-flow set-route -To "CTO+UX+QA" -Phase DESIGN`，不触双写禁区）再 promulgate；漏 QA 路由 = 整套用例推迟到 VERIFY 实现完成才开始写，最重的串行化事故。模块场景 DEV 实现 ∥ QA 用例设计同理同发（planner-guide.md §四 提示 / scenarios 速查 6）。',
    '- 树外直交（用户裁决 / 事故修复，不经树）：经 `start-role.cmd -Role <角色> -Handoff <brief 文件>` 为该角色开会话（`-DryRun` 先验指针全文再实发），完成后 `delivery-bridge register-session` 登记入会话花名册。',
    '- 硬约束（详见 planner-guide.md）：桥接 run 的 task.json 流转只能走 bridge settle，禁止手工 set-route/complete；不合格交付（settle 四查不过）不得流转；规划者变更操作需持租约；中断恢复不重复消费已回写节点；**goal-tree 健康生长前提是 PM 锚定（硬约束 14 planner-tree-anchor-pm）——`goal-tree start -GoalRoot` 前必须有 PM 完整归档（requirements + 整体验收判据 + task.json），豁免见 §一 PM 锚定前提**；**首轮必走 PM（硬约束 15 planner-first-round-pm）——无活跃 run 时输入一律先经 PM 精准识别（唯一豁免「非需求的简单问答」）；已有树时本硬约束不生效**；**规划者不得代 worker 认领（硬约束 16 planner-claim-guard）——claim/steal 是 worker 会话的第一动作，规划者会话代跑被引擎硬拒 `PLANNER_CANNOT_CLAIM`（自跑会劫持 worker 视图、把重推指针引回自身）；回收走 reclaim，且存活不可证实（探针不可达）时过了 60min 也不自动放行，需 `-UserVerdict` 用户裁决原文（长任务纪律：等 > 询问用户 > 回收）**；**拒因分列与契约现读（硬约束 17 planner-rejection-attribution）——打回/拒收消息双栏分列：引擎机读拒因逐字引用（可溯源）｜planner 判断标注个人意见；引用契约规则作拒因前现读当前版 references（凭会话记忆引旧规则 = 假归因），「你已 N 次收到某拒因」必须逐条可溯源到引擎输出**；**结案必须有用户签字（硬约束 18 conclude-signoff）——conclude 是唯一不可逆终局（无 reopen），无签字硬拒 SIGNOFF_MISSING，签后内容变化即 SIGNOFF_STALE，规划者不得代签**。',
    '- 汇报风格：进展用进度表，异常先查 planner-guide.md §四索引的 planner-scenarios.md「异常处置速查」再行动。',
  ]
  return lines.join('\n') + '\n'
}

/**
 * 会话权限策略（按角色）：writePrefixes 限制 write/edit 的落盘前缀（硬白名单，
 * 与会话沙箱模式无关）。未列出的角色不设限。
 * 不用 sessionReadOnly：base bundle 的 permission-presets 在会话创建时即钉住
 * 沙箱模式，种子不会生效；强行覆盖会与用户的手动选择打架，且真生效时会把
 * 角色自己的产物写入也拦进逐次审批。
 */
const ROLE_POLICY = {
  'rdd-pm': { writePrefixes: ['.rdd/'] },
  'rdd-cto': { writePrefixes: ['.rdd/'] },
  // AUDITOR 写前缀 = 归档 review/ + 全局账本；比 PM/CTO 窄（不可写 requirements/
  // 本体、design/、tests/、goal-trees/；驳回记录追加行在 archive/ 前缀内可用，
  // 「仅追加不改本体」由角色卡纪律约束）
  'rdd-auditor': { writePrefixes: ['.rdd/changes/archive/', '.rdd/review-ledger.jsonl'] },
}

/** 模板中 persona 文本占位符（每角色被缩进 6 空格的正文替换）。 */
const PERSONA_PLACEHOLDER = '__PERSONA__'

/** 模板中 rdd-explore 行内角色策略占位符（整行含换行替换）。 */
const ROLE_POLICY_PLACEHOLDER = '__ROLE_POLICY__'

/**
 * ROLE_POLICY 占位符整行（含行尾）匹配：必须兼容 CRLF / LF 两种模板行尾。
 * 模板读入后先统一 LF，故此正则只剩兜底意义；保留是为了占位符计数与替换
 * 走同一条路径。
 */
const ROLE_POLICY_LINE_RE = /__ROLE_POLICY__\r?\n/

/** persona 在 YAML 中的缩进层级（`prefix: |-` 之下）。 */
const PERSONA_INDENT = '      '

/** 生成物所有权标记：--deploy 只覆盖以此行开头的部署目标。 */
const OWNERSHIP_MARKER = '# Generated by scripts/build-dsh-presets.mjs — do not edit by hand.'

/** 生成 patch 文件的默认落点（提交进仓库的生成物，--check 与之比对）。 */
const DEFAULT_OUT = join(repoRoot, 'dsh', 'presets', 'dsh-agent-presets.patch.yml')

/**
 * 剥离 frontmatter，返回 { name, description, body }。
 * description 为折叠块（`>`），按行重组为单句流。
 * @param {string} source - SKILL.md 原文。
 * @returns {{name: string, description: string, body: string}} 解析结果。
 */
function parseFrontmatter(source) {
  const match = source.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?/)
  if (match === null) throw new Error('SKILL.md 缺少 frontmatter')
  const fm = match[1]
  const name = fm.match(/^name:\s*(.+)$/m)?.[1]?.trim()
  if (name === undefined) throw new Error('frontmatter 缺少 name')
  const descMatch = fm.match(/^description:\s*>[^\n]*\n((?:[ \t]+\S[^\n]*\n?)+)/m)
  const description = descMatch === null
    ? ''
    : descMatch[1].split(/\r?\n/).map(line => line.trim()).filter(line => line !== '').join(' ')
  return { name, description, body: source.slice(match[0].length) }
}

/**
 * preset 行的展示描述：去掉激活语义句后的职责描述。
 * @param {string} description - frontmatter 折叠描述。
 * @returns {string} 过滤后的描述。
 */
function displayDescription(description) {
  return description
    .split(/(?<=。)/)
    .filter(sentence => !sentence.includes('触发') && !sentence.includes('/RDD-'))
    .join('')
    .trim()
}

/**
 * 替换「rdd-engine 能力」boilerplate 节为 dsh 版；恰好一处，否则失败（fail loud）。
 * @param {string} body - SKILL.md 正文（frontmatter 已剥离）。
 * @returns {string} 适配后的正文。
 */
function adaptEngineSection(body) {
  const pattern = /## rdd-engine 能力（工作前必读）\r?\n\r?\n[^\r\n]+\r?\n/
  const replacement = '## rdd-engine 能力（dsh 适配）\n\n需要理解项目代码时，第一步调用 `rdd_explore` 工具查询探索缓存（返回 candidates，按 tags/brief 判断并读 summary；未命中自动派遣探索 worker 并注册）。完整能力清单与硬约束见 `rdd-engine/references/capability-manifest.md`。\n'
  const count = (body.match(pattern) ?? []).length
  if (count !== 1) {
    throw new Error(`「## rdd-engine 能力（工作前必读）」节匹配 ${count} 次（预期恰好 1 次）——SKILL.md 结构变化，请更新生成器`)
  }
  return body.replace(pattern, replacement)
}

/**
 * 加固闸②：persona 必须携带 start-role.cmd 交接指引，且不得残留旧式人工指引。
 * 生成器常量与各角色 SKILL.md 是两处独立的措辞来源，任一处漏改都会让下游会话
 * 收到错误指引（dsh 后端落副本未回灌源仓即由此产生），故在生成阶段 fail loud。
 * planner-takeover 同口径守护：触发条件已由模糊表述「任务集较重」替换为 next 输出
 * 的 longTask 显式信号（pm-longtask-routing 需求），rdd-pm persona 必须携带新接管
 * 话术，任何 persona 不得残留旧判据。
 * goal-tree 分支同口径守护（planner-callback-handoff）：四个桥接 worker 角色
 * （CTO/UX/DEV/QA）的「完成前置硬检查」必须携带 goal-tree 分支摘要（完成即回调
 * 规划者，不走 4 步直交）——漏改会让桥接 run 内的 worker 会话惯性直交下游。
 * rdd-pm / rdd-eval / rdd-pse / rdd-planner 非桥接 worker 角色，不受此正向断言
 * 约束（确认无误伤：四角色正文不含分支话术，闸不拒绝）。
 * tips 双向规则同口径守护（tips-startup-injection）：7 张流程角色卡（PM/CTO/
 * UX/DEV/QA/EVAL/PSE）的 persona 必须携带「项目 tips 双向规则」小节（开工读注入 /
 * 随手沉淀 / 复用优先）——SKILL.md 是 7 处独立手改来源，机械防漏改。rdd-auditor
 * （注入侧经通用 B2 分支天然覆盖，记录侧 CLI 对任意角色可用）与 rdd-planner
 * （编排形态，B2 分支早退不注入）不受此断言约束。
 * @param {string} persona - 组装完成的 persona 全文。
 * @param {string} role - 角色目录名（失败信息用）。
 * @returns {void}
 */
const BRIDGE_WORKER_ROLES = new Set(['rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa'])
const GOAL_TREE_BRANCH_PHRASE = 'goal-tree 模式分支（桥接 run）'
const TIPS_RULE_ROLES = new Set(['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse'])
const TIPS_RULE_PHRASE = '项目 tips 双向规则'
/**
 * 上游交接并行感知闸（R16 对称）：PM / CTO / UX / QA 四张上游角色卡的 persona 必须携带
 * 并行交接指引短语——"可同时开始"的名单以 `next` 的 `parallelGroups` 为单源，四张卡各是
 * 一处独立手改来源，任一处漏改都会让该角色会话退回"挑一个角色"的单角色形态。
 */
const PARALLEL_HANDOFF_ROLES = new Set(['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-qa'])
const PARALLEL_HANDOFF_PHRASE = '可同时开始'

function assertHandoffGuidance(persona, role) {
  if (!persona.includes('start-role.cmd')) {
    throw new Error(`${role} persona 未携带 start-role.cmd 交接指引——检查 scripts/build-dsh-presets.mjs 的 persona 头部常量与 SKILL.md`)
  }
  const retired = '新建目标角色会话'
  if (persona.includes(retired)) {
    throw new Error(`${role} persona 残留旧式人工指引「${retired}」——dsh 交接已改为脚本自动建会话，请更新措辞`)
  }
  const retiredTakeover = '任务集较重'
  if (persona.includes(retiredTakeover)) {
    throw new Error(`${role} persona 残留旧式长程任务判据「${retiredTakeover}」——planner-takeover 触发条件已改为 next 输出的 longTask 显式信号，请同步 SKILL.md 措辞`)
  }
  if (persona.includes('加载 rdd-engine') || persona.includes('加载rdd-engine')) {
    throw new Error(`${role} persona 残留旧式技能加载指引「加载 rdd-engine」——dsh 下 rdd-* 经 skill 工具加载会被 forbiddenSkills 拒绝；请改为「按上方 rdd-engine 能力」表述（dsh 适配头自动映射到 rdd_explore 工具）`)
  }
  if (role === 'rdd-pm' && !persona.includes('接管整批交付')) {
    throw new Error(`${role} persona 未携带 planner-takeover 接管话术——检查 rdd-pm/SKILL.md 可选分支（longTask 显式信号触发）`)
  }
  if (BRIDGE_WORKER_ROLES.has(role) && !persona.includes(GOAL_TREE_BRANCH_PHRASE)) {
    throw new Error(`${role} persona 未携带 goal-tree 分支摘要「${GOAL_TREE_BRANCH_PHRASE}」——桥接 run 内完成即回调规划者（leaf report 含产物位置），除用户显式直交外不走 4 步；请同步 SKILL.md「完成前置硬检查」`)
  }
  if (TIPS_RULE_ROLES.has(role) && !persona.includes(TIPS_RULE_PHRASE)) {
    throw new Error(`${role} persona 未携带「${TIPS_RULE_PHRASE}」小节——7 份流程角色卡 SKILL.md 需在「rdd-engine 能力」节后统一新增（rdd-auditor/rdd-planner 除外），漏改会让该角色会话丢失 tips 双向规则`)
  }
  if (PARALLEL_HANDOFF_ROLES.has(role) && !persona.includes(PARALLEL_HANDOFF_PHRASE)) {
    throw new Error(`${role} persona 未携带并行交接指引「${PARALLEL_HANDOFF_PHRASE}」——上游角色卡交接段必须指向 transition-guide Step 2/3 并行分支（名单以 next 的 parallelGroups 为单源），漏改会让该角色会话退回单角色交接形态`)
  }
}

/** dsh loop 为 persona 插值注册的提示词变量（agent-loop 的 provider/model 行）。 */
const PROMPT_VARIABLES = new Set(['model', 'provider'])

/**
 * 闸：persona 只允许引用 loop 已注册的提示词变量。dsh 0.2.x 移除了 `cwd`
 * 变量（工作目录改由 working-directory 服务经用户上下文提供），未注册变量
 * 在严格插值下会让该 preset 第一轮直接失败（unknown prompt variable）。
 * @param {string} persona - 组装完成的 persona 全文。
 * @param {string} role - 角色目录名（失败信息用）。
 * @returns {void}
 */
function assertPromptVariables(persona, role) {
  for (const [, variable] of persona.matchAll(/\{\{([^{}]+)\}\}/g)) {
    if (PROMPT_VARIABLES.has(variable)) continue
    throw new Error(`${role} persona 引用了未注册的提示词变量「{{${variable}}」（dsh loop 只注册 ${[...PROMPT_VARIABLES].join(' / ')}；cwd 已改由 working-directory 服务经用户上下文提供）——严格插值会让该 preset 第一轮直接失败，请删除该引用`)
  }
}

/**
 * 组装某角色的完整 persona 文本。
 * @param {string} role - 角色目录名（如 rdd-dev）。
 * @param {string} skillName - frontmatter 角色名（如 RDD-DEV）。
 * @param {string} body - 已适配的 SKILL.md 正文。
 * @param {{ writePrefixes?: string[], sessionReadOnly?: boolean } | undefined} policy - 角色权限策略。
 * @returns {string} persona 全文。
 */
function assemblePersona(role, skillName, body, policy) {
  const header = [
    'You are a coding agent powered by the {{model}} model.',
    '',
    '【dsh 环境适配（本节优先于下方正文中任何环境性描述）】',
    `- 本会话即 ${skillName} 角色会话：下方正文的角色身份即刻生效（正文已内置本会话；rdd-* 系列经 skill 工具加载会被拒绝）；文内 references 按需用 read 工具渐进读取。`,
    `- 路径基准：本角色 \`references/...\` 按安装形态解析——项目级 \`.agents/skills/${role}/references/\` 优先，用户级 \`$DSH_HOME/skills/${role}/references/\`（shell 经 \`$env:DSH_HOME\` 锚定，默认 \`~/.dsh\`）；read 失败时用 glob 搜 \`**/skills/${role}/references/\` 兜底。\`rdd-engine/references/...\` 不在技能目录内，经引擎三级定位链解析（协议单源：rdd-engine/references/engine-location.md）。`,
    '- 代码探索：正文中 explore.cmd / 探索缓存相关指引一律经 `rdd_explore` 工具执行；本会话没有通用 subagent 工具，探索性委派一律走 `rdd_explore`。',
    ...(policy !== undefined ? [
      `- 权限：write/edit 仅允许 ${policy.writePrefixes.map(p => `\`${p}\``).join('、')} 前缀——本角色只产出自己的产物，其余路径的写入一律会被拒绝。`,
    ] : []),
    '- 角色切换：正文中 /RDD-XX 指令与 start-role 开新终端的机制不适用——完成归档并按 transition-guide 4 步交接后（第 3 步仍须用户确认目标角色），经 shell 调用 `start-role.cmd -Role <下游角色> -TaskId <n>` 为该角色开会话——脚本按 `RDD_RUNTIME` → `DSH_WEB_URL` → CLI 判据链自选后端（agent 不判断模式），dsh 下自动创建 preset 已绑定的会话并投递 B2 指针消息，不可达时报错并回退人工指引；rdd-flow 的 next/recommend/handoff 照常经 shell 调用；next 输出含同阶段并行组（parallelGroups）时，列出可同时开始的角色并由用户选择（同时交全部 / 任选子集 / 逐个交），用户没选的角色不启动。',
    '',
    '―――― 以下为本角色 SKILL.md 正文（frontmatter 与触发语义已移除） ――――',
    '',
  ].join('\n')
  const footer = [
    '',
    '―――― 正文结束 ――――',
  ].join('\n')
  const normalizedBody = body.replace(/\r\n/g, '\n').replace(/\n+$/, '')
  return `${header}${normalizedBody}${footer}\n`
}

/**
 * 渲染一份 preset 的模板行树：填充 persona 与角色策略占位符（保持模板原缩进）。
 * @param {string} template - 模板原文（含占位符，已统一 LF）。
 * @param {string} persona - 组装完成的 persona 全文。
 * @param {{ writePrefixes?: string[], sessionReadOnly?: boolean } | undefined} policy - 权限策略。
 * @returns {string} 填充完成的行树（顶层行在列 0）。
 */
function renderRows(template, persona, policy) {
  // 剥离模板文件级前言（provenance 说明，到首个内容行 `# ──`/`- id:` 为止）——
  // 它不属于 plugins 列表；生成物的 provenance 由 patch 头部标记承载。
  const bodyStart = template.split('\n').findIndex(line => /^(?:- id:|# ──)/.test(line))
  if (bodyStart === -1) throw new Error('模板缺少行树内容（未找到 `- id:` 行）——请检查 scripts/dsh-preset-template.yml')
  const rowsTemplate = template.split('\n').slice(bodyStart).join('\n')
  for (const [placeholder, expected] of [[PERSONA_PLACEHOLDER, 1], [ROLE_POLICY_PLACEHOLDER, 1]]) {
    const count = rowsTemplate.split(placeholder).length - 1
    if (count !== expected) throw new Error(`模板占位符 ${placeholder} 出现 ${count} 次（预期 ${expected}）`)
  }
  const indented = persona.split('\n').map(line => line === '' ? '' : PERSONA_INDENT + line).join('\n')
  const policyLines = policy === undefined ? '' : [
    ...(policy.writePrefixes !== undefined ? [`        writePrefixes: [${policy.writePrefixes.map(p => `'${p}'`).join(', ')}]`] : []),
    ...(policy.sessionReadOnly === true ? ['        sessionReadOnly: true'] : []),
  ].join('\n') + '\n'
  const rows = rowsTemplate
    .replace(PERSONA_PLACEHOLDER, () => indented)
    .replace(ROLE_POLICY_LINE_RE, () => policyLines)
  // 防残留断言：任一占位符替换未命中都会产出 dsh 无法解析的坏 patch（fail loud，
  // 禁止静默落盘）——替换函数用 thunk 形式，避免 policyLines 中潜在 `$` 序列被当作
  // 替换模式解释。
  for (const placeholder of [PERSONA_PLACEHOLDER, ROLE_POLICY_PLACEHOLDER]) {
    if (rows.includes(placeholder)) {
      throw new Error(`preset 产物残留占位符 ${placeholder}——替换未命中（模板结构或行尾形态变化？），请检查 scripts/dsh-preset-template.yml 与生成器替换逻辑`)
    }
  }
  return rows
}

/**
 * 把填充后的行树整体平移进声明式 `@deepseek-ai/dsh-agent-preset` 行的
 * `config.plugins` 之下（patch 布局：行树顶层列 0 → 列 10）。
 * @param {string} rows - 填充完成的模板行树。
 * @param {string} role - preset id（角色目录名）。
 * @param {string} name - preset 展示名。
 * @param {string} description - preset 展示描述（折叠块输出）。
 * @param {number} order - preset 排序值。
 * @returns {string} 一条完整 insert 行的 YAML 文本。
 */
function renderPresetRow(rows, role, name, description, order) {
  const shifted = rows.split('\n').map(line => line === '' ? '' : '          ' + line).join('\n')
  const descriptionLines = (description === '' ? name : description).split('\n')
    .map(line => `          ${line}`).join('\n')
  return [
    '    - id: preset-' + role,
    `      name: '@deepseek-ai/dsh-agent-preset'`,
    '      config:',
    `        id: ${role}`,
    `        name: ${name}`,
    '        description: >-',
    descriptionLines,
    `        order: ${order}`,
    '        plugins:',
    shifted,
  ].join('\n')
}

/**
 * 生成单角色 preset 行（persona 来自角色 SKILL.md）。
 * @param {string} template - 模板原文（含占位符，已统一 LF）。
 * @param {string} role - 角色目录名。
 * @param {number} order - preset 排序值。
 * @returns {{ row: string, personaChars: number }} 一条 preset insert 行。
 */
function buildPreset(template, role, order) {
  const skillPath = join(repoRoot, role, 'SKILL.md')
  if (!existsSync(skillPath)) throw new Error(`缺少 ${skillPath}`)
  // Strip a UTF-8 BOM before frontmatter matching (PowerShell-authored files carry one).
  const { name, description, body } = parseFrontmatter(readFileSync(skillPath, 'utf8').replace(/^\uFEFF/, ''))
  const adapted = adaptEngineSection(body)
  const policy = ROLE_POLICY[role]
  const persona = assemblePersona(role, name, adapted, policy)
  assertHandoffGuidance(persona, role)
  assertPromptVariables(persona, role)
  const rows = renderRows(template, persona, policy)
  return { row: renderPresetRow(rows, role, name, displayDescription(description), order), personaChars: persona.length }
}

/**
 * 生成规划者引导 preset 行（persona 为自举指针，非角色卡）。
 * @param {string} template - 模板原文（含占位符，已统一 LF）。
 * @param {number} order - preset 排序值。
 * @returns {{ row: string, personaChars: number }} 一条 preset insert 行。
 */
function buildPlannerPreset(template, order) {
  const persona = assemblePlannerPersona()
  assertHandoffGuidance(persona, PLANNER_PRESET.role)
  assertPromptVariables(persona, PLANNER_PRESET.role)
  const rows = renderRows(template, persona, undefined)
  return { row: renderPresetRow(rows, PLANNER_PRESET.role, PLANNER_PRESET.name, PLANNER_PRESET.description, order), personaChars: persona.length }
}

const checkMode = process.argv.includes('--check')
const withAuditor = process.argv.includes('--with-auditor')
const outFlagIndex = process.argv.indexOf('--out')
const outFile = outFlagIndex !== -1 ? process.argv[outFlagIndex + 1] : DEFAULT_OUT
const deployFlagIndex = process.argv.indexOf('--deploy')
const deployHome = deployFlagIndex !== -1 ? process.argv[deployFlagIndex + 1] : undefined
const template = readFileSync(join(repoRoot, 'scripts', 'dsh-preset-template.yml'), 'utf8').replace(/\r\n/g, '\n')

// 生成任务序列：7 个 SKILL 角色 preset + 1 个规划者引导 preset（非角色卡）；
// --with-auditor 追加强形态独立会话 preset **殿后**（保持 planner 位序跨模式稳定，
// 避免默认生成与 --with-auditor 生成的 planner 产物互相漂移；两种模式各与自己的
// --check 序列同步，防漏改）。
const buildTasks = [
  ...ROLES.map(role => ({ kind: 'skill', role })),
  { kind: 'planner', role: PLANNER_PRESET.role },
  ...(withAuditor ? [{ kind: 'skill', role: AUDITOR_ROLE }] : []),
]
const rows = []
const summary = []
for (const [index, task] of buildTasks.entries()) {
  const { row, personaChars } = task.kind === 'skill'
    ? buildPreset(template, task.role, index + 2)
    : buildPlannerPreset(template, index + 2)
  rows.push(row)
  summary.push(`${task.role}  persona ${personaChars} chars`)
}
const patch = [
  OWNERSHIP_MARKER,
  '# dsh agent presets（rdd 角色 + 规划者）：由 scripts/build-dsh-presets.mjs 从各角色',
  '# SKILL.md 与 scripts/dsh-preset-template.yml 生成。再生成：',
  '#   node scripts/build-dsh-presets.mjs --deploy <DSH_HOME>',
  '# 部署目标：<DSH_HOME>/cordis.patch.yml（dsh 0.2.x home 级 patch 层；本文件即',
  '# 该层的内容——拷贝覆盖，不与之并列）。',
  '- insert:',
  ...rows,
  '',
].join('\n')

if (checkMode) {
  const stale = !existsSync(outFile) || readFileSync(outFile, 'utf8') !== patch
  if (stale) {
    console.error(`STALE: ${outFile}`)
    console.error('CHECK FAILED')
    process.exit(1)
  }
  console.log('CHECK OK')
} else {
  writeFileSync(outFile, patch, 'utf8')
  console.log(summary.join('\n'))
  console.log(`generated: ${outFile}`)
}
if (deployHome !== undefined) {
  const target = join(deployHome, 'cordis.patch.yml')
  if (existsSync(target)) {
    const head = readFileSync(target, 'utf8').split('\n')[0]
    if (head !== OWNERSHIP_MARKER) {
      console.error(`✗ 拒绝部署：${target} 已存在且不是本生成器的产物（首行缺少所有权标记）。`)
      console.error('  手写配置请迁移到 profile 的 cordis.patch.yml，或删除该文件后重跑 --deploy。')
      process.exit(1)
    }
  }
  copyFileSync(outFile, target)
  console.log(`deployed: ${target}`)
}
