# 测试设计报告 — 视觉稿模型标注（需求 #4 / R6）

- **归档**：`.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates`
- **节点**：n13（QA / DESIGN 阶段 · 时机一 测试先行）
- **需求**：`requirements/ux-mockup-model-attribution.md`（验收标准 1–5 + 边界与异常）
- **整体判据**：`requirements/overview.md#整体验收判据` 第 3 条（多模型批次：对比页徽标 / 会话「稿 → 模型」对照 / manifest·final-index 可追溯）
- **关联架构约定**：`report/architecture-conventions.md` §1（#4 独占 诚实性口径、manifest/final-index 留痕、gallery 徽标）、§2（只标注不改机制 / 留痕可选向后兼容）、§3（QA 先行独立性）
- **独立性声明**：本设计只读 `requirements/` 与项目代码，未读取 `design/`（CTO 设计文档）；全部产物写入 `tests/` 与本功能用例库。

## 一、功能归属识别

| 需求 | 功能 | 类型 | 说明 |
|------|------|------|------|
| #4 视觉稿模型标注 | `ux-mockup-model-attribution` | 新建 | 既有功能均不覆盖「每稿产出模型」这一能力：`ux-dispatch-brief` 管 skill 留痕、`ux-comparison-mode` 管对照分组、`ux-skill-policy` 管规则策略；模型标注是独立的可观测面（manifest/final-index 新留痕 + 对比页徽标 + 交付对照）。 |

跨功能关联（`crossFeature`）：`ux-dispatch-brief`（同一 variants/mockups schema 家族，留痕只可可选新增）、`ux-comparison-mode`（对照稿与配对稿同模型、成对渲染）。

## 二、测试要素提取

| 验收标准 | 提取要素 | 覆盖 |
|----------|----------|------|
| AC-1 对比页每卡可见模型标注，与派遣路由一致 | 卡片渲染徽标、多稿不串号、无硬编码、旧 schema 零残留 | TC-004 / 005 / 006 |
| AC-2 会话交付消息给出「稿 → 模型」对照 | 交付契约、逐稿粒度、覆盖全部稿类、同源同值、自检项 | TC-007 / 008 / 009 |
| AC-3 manifest / final-index 留痕可追溯 | 两侧 schema、每稿留痕、可选/向后兼容、同源同值 | TC-001 / 002 / 003 |
| AC-4 边界口径（同批同模型 / 对照稿 / 迭代稿 / UX 整合 / 不可得） | 未知口径与诚实性、混合逐稿、对照同模型、迭代实际值、派生稿来源、同模型不省略、inherit 口径；派生稿与 inherit 的**渲染分支**由 TC-020 / 021 补强 | TC-010 ~ 016 + TC-020 / 021 |
| AC-5 模型策略机制不变 | mode 值域 / 语义关键句 / 策略文件结构 / pinned 成对 / 派遣通道成对；派遣计数与留痕时序；留痕可选不改成本 | TC-017 / 018 / 019 |

共 **21 条** TC：P0 9 条、P1 11 条、P2 1 条；覆盖 AC-4.1–AC-4.5 全部，无孤立用例（`acceptance` 全非空）。TC-020 / TC-021 为 VERIFY 期按实现揭示的渲染分支增量补充（只增不弱，先引用需求 AC-4 边界口径）。

## 三、测试层级与形态（测试先行）

| 层 | 手法 | 说明 |
|----|------|------|
| 文档契约层 | 解析 `mockup-generation.md` 的 schema 示例 + 留痕契约段 + 边界口径声明；`SKILL.md` / `execution-strategy.md` 交付呈现段；`self-check.md` 检查表 | 静态锚，实现落地即真实判定 |
| 数据 schema 层 | 探测 variant / mockup 记录里的模型留痕（键名命中 / 对象含 provider+model / `provider/model-id` 字符串三种形状自适应），归一化为 provider / model / unknown | **不预设 CTO 键名**，VERIFY 期零语义改动 |
| 渲染行为层 | `gallery-model-render.mjs` 在桩 DOM 中**真实执行** `templates/mockup-gallery.html` 的渲染脚本，取回每卡 badge 文本 | 无浏览器（受限沙箱 headless 浏览器不可用）；可判断「每卡可见」「不串号」「未知显示」「对照同模型」 |
| 机制不变层 | 冻结策略基线夹具 + 文档语义关键句 + `ux_subagent.json` 结构 | 只标注、不改机制 |

**测试先行硬约束落实：**

1. **绑行为契约、不绑实现形态** — 模型留痕键名、值形状（对象 / 字符串）、徽标 CSS 类、渲染函数内部结构全部收口在 `model-attribution-adapter.ps1`；断言只要求「卡片可见 provider 与 model」「未知显式可见」「各卡取各自留痕」。
2. **实现缺席时套件可跑** — 行为类用例以「文档态 / 模板消费」为 gating 锚 skip 并记录；实现落地后**同命令复跑自动激活**。当前全量 dry-run：`pass=14 / fail=0 / skip=16`（16 个 skip 全为待交付的模型标注行为面，静态护网 5 条 TC 全绿）。
3. **出厂自检** — 10 项哨兵：UTF-8 BOM×2、中文契约字面量、渲染 harness 可执行（对**当前模板**真实渲染成功）、夹具齐全与基线键数、旧 schema 无留痕、策略基线合法、**留痕归一化探测自检**（对象/字符串/未知/无留痕 + 徽标跨稿匹配，证明 gated 判定逻辑本身可用）、cases.json 结构自洽。

## 四、回归护网（先行基线，现在即真实运行）

| TC | 护的是什么 | 现状 |
|----|-----------|------|
| TC-003 | 旧 manifest / final-index（无模型留痕）仍含全部基线键（variants 9 / mockups 7）、可解析；留痕不得成必填 | ✅ |
| TC-005 | 模板无硬编码模型字面量（deepseek/kimi/qwen/gpt/claude/gemini） | ✅ |
| TC-006 | 旧 manifest 渲染零残留：卡片照常、无模型徽标、无 null/undefined 泄漏、对照卡判定不破 | ✅ |
| TC-017 | 模型策略机制零改动（4 mode 值域 / 语义关键句 / 策略文件结构 / pinned 成对 / provider+model 成对通道） | ✅ |
| TC-018 | 派遣计数不变：仍 2-3 路子代理 + 对照额外 1 路（留痕时序断言待交付后激活） | ✅ |

## 五、dry-run 记录（测试先行形态）

```
运行命令（同命令在实现落地后复跑自动激活）：
  powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-mockup-model-attribution/ux-mockup-model-attribution-qa-verify.ps1 -Mode full

-Mode baseline ：RESULT assert pass=14 fail=0 skip=2  tc=5  sentinel_fail=0
-Mode full     ：RESULT assert pass=14 fail=0 skip=16 tc=19 sentinel_fail=0

跳过清单（16 个断言级 skip，全部为「待 DEV 交付」的模型标注行为面）：
  TC-001 / TC-002 / TC-004 / TC-005b / TC-007 / TC-008 / TC-009 / TC-010 /
  TC-011 / TC-012 / TC-013 / TC-014 / TC-015 / TC-016 / TC-018c / TC-019
```

## 六、判定口径与已知边界

- **「与实际派遣路由一致（抽样核对）」**：机械面拆为三层可判据——① 留痕记录的是派遣时解析出的 provider/model（文档语义 + schema 每稿留痕，TC-001/002）；② 卡片不串号、无硬编码兜底（TC-004/005 渲染验证）；③ 交付对照与留痕同源同值（TC-008）。**最终的真实多模型批次抽样核对**属于整体验收判据 3 的集成面，由真实 UX 会话产生样本后在 `[集成验收·S1]` 执行，本套件提供机械护网而非替代人眼抽样。
- **交付消息「稿 → 模型」**：属会话文本契约，机械可验证其声明与粒度（TC-007/008/009）；真实会话产出的对照文本需真实 UX 会话样本，不在单测可覆盖范围。
- **渲染探针的边界**：桩 DOM 只执行模板自身渲染逻辑，不覆盖浏览器 CSS 布局效果；「徽标可见」以渲染出的卡片 HTML 中存在对应 badge 文本为准（与既有 `ux-dispatch-brief` / `ux-comparison-mode` 的静态锚一致口径，并更强——真实执行模板）。
- **键名未知的处置**：若 CTO 采用非 `model` 的键名或字符串形态，适配层自动探测；若既非标准键名也非 provider+model 对象形状，TC-001/002 会 skip 而非误判——此时需在 VERIFY 期按实现形状重绑适配层并复核（属适配层改造，不改断言语义）。
- **未读取 CTO 设计**：本套件不依赖任何设计文档决策，故不覆盖实现选型（键名、徽标文案细节、未知标记形态），只覆盖需求可观测行为。

## 七、上游反馈

无阻塞项。需求文档的验收标准与边界口径可机械判定；`inherit` 模式保留「实际模型 **或** 显式跟随会话模型」二选一口径（TC-016 按需求原文接受两者）。

---

# VERIFY 阶段（时机二）复跑与验收记录

- **任务阶段**：节点 n13 由 DESIGN 重入为 `phase=VERIFY`（DEV 节点 n15 已交付；账本 L16 reset）。
- **判定**：功能验收通过（49 断言 / 21 TC 全 PASS，0 fail / 0 skip），代码质量无硬性违规；未执行 git 提交（跨任务共享工作树，见 §八.5）。

## 八.1 基线复跑（零改动快速道）

1. **适配层缺陷修复（先行资产自身缺陷，非弱化基线）**：`model-attribution-adapter.ps1` 的 `Get-PairTraceConsistency` 用局部变量名 `$pid`，与 PowerShell 只读自动变量 `$PID`（大小写不敏感）冲突，在 `$ErrorActionPreference='Stop'` 下抛 `Cannot overwrite variable PID`，导致 TC-012 后中止。改为 `$pairTargetId`，断言语义零改动。该缺陷由 DEV n15 在临时副本取证时发现并留痕（L15），QA 独立复核并修复。
2. **零改动复跑**（修复适配层后，同命令）：
   - `-Mode baseline`：`pass=16 fail=0 skip=0 tc=5 sentinel_fail=0`
   - `-Mode full`：`pass=49 fail=0 skip=0 tc=21 sentinel_fail=0`
   - 先行期的 16 条 skip **全部自动激活并通过**（无需改断言）。

## 八.2 基线缺口增量（只增不弱）

实现揭示两个边界展示分支未被渲染级断言覆盖，按需求 AC-4 边界口径续编：

| 新增 | 覆盖 | 依据 |
|------|------|------|
| TC-020 | 派生稿卡片显示「UX 整合（源稿模型 X）」并列出全部源稿模型，不冒充独立派遣、不落未知 | 需求 AC-4「UX 自行整合的派生稿标「UX 整合（源稿模型 X）」」 |
| TC-021 | inherit 未暴露路由显示「跟随会话模型」（不空不编造）；路由可读时标实际模型 | 需求 AC-4「inherit 模式标注实际模型，或显式写「跟随会话模型」」 |

## 八.3 实现审查（独立于 CTO 设计；只读实现代码）

| 验收标准 | 实现核对 | 判定 |
|----------|----------|------|
| AC-4.1 对比页每卡可见模型 | `mockup-gallery.html` 新增 `modelIdText` / `derivedModelText` / `modelBadge`，`cardHtml` 名称行接入徽标；真值守卫 `if (!v.model) return ""`（model 缺失整枚不渲染，旧 manifest 零残留）；无硬编码模型字面量 | ✅（TC-004/005/006 渲染实测） |
| AC-4.2 交付「稿 → 模型」对照 | `SKILL.md` 交付风格「交付附模型对照」（逐稿一行、四类稿、与留痕同源同值）；`execution-strategy.md` Stage 1 交付与收尾第 6 步同口径；`self-check.md` 第 10 项新增「模型标注」检查行 | ✅（TC-007/008/009） |
| AC-4.3 manifest / final-index 留痕 | `mockup-generation.md` 两侧 schema 逐稿新增可选 `model` 对象；final-index「原值拷贝」同源同值；旧 schema 消费方零感知 | ✅（TC-001/002/003） |
| AC-4.4 边界口径 | 六类口径成文（同批同模型 / 对照稿同模型 / 迭代该轮 / 派生稿 `derived_from` / inherit 双分支 / 不可得与混合逐稿）；模板按 `unknown` / `derived` / `inherit` 分支渲染 | ✅（TC-010~016/020/021） |
| AC-4.5 机制不变 | 模型策略段语义与派遣通道未改；`ux_subagent.json` 零变更（git status 空）；派遣计数仍 2-3 路 + 对照 +1；留痕时序「实际派遣后」成文 | ✅（TC-017/018/019） |

- **范围**：DEV n15 改动 7 文件（5 份 rdd-ux 文档/模板 + 1 个引擎侧测试 `.mjs` + 1 个 preset 生成物），均在需求「影响范围」内；未越界改模型策略机制、未改视觉稿生成技术。
- **未读设计**：全程未读 `design/`（含 `design/ux-mockup-model-attribution-cto.md`）。

## 八.4 代码质量检查（docs/code-quality.md 量化规则）

| 项 | 结果 |
|----|------|
| 检查范围 | 本次 DEV 变更中的代码面：`rdd-ux/templates/mockup-gallery.html`（模板 JS）；测试文件 `rdd-engine/tests/test-ux-mockup-gallery.mjs` 按流程排除出业务代码审查（另以 js-quality-metrics 度量） |
| 函数 ≤50 行 | ✅ 模板全部函数 ≤35 行（新增 `modelIdText` 8 / `derivedModelText` 12 / `modelBadge` 20；最长 `buildGalleryHtml` 37） |
| 嵌套 ≤5 层 | ✅ 最深 2 层 |
| 公共逻辑抽取 | ✅ `modelIdText` 被 `derivedModelText` 与 `modelBadge` 复用，已抽为独立函数 |
| 命名规范 | ✅ camelCase 动词/名词语义化，布尔 `isUnknown`；沿用模板既有 `v`/`m` 短作用域风格 |
| 新引入循环依赖 | ✅ 无（模板单文件、引擎测试独立） |
| 客观门 | ✅ 无 `.ps1` 变更（QA 侧无需 code-metrics 凭据）；`js-quality-metrics.mjs` 对 DEV 新增测试文件 `violations=0`（最长 44 行 / 深度 0 / import cycles 0） |
| 主观坏味道 | 无阻塞项；备忘：模板渲染函数均为字符串拼接（既有风格），未在本任务引入新范式 |

**结论：硬性项全通过，无驳回。**

## 八.5 提交门禁

**未执行 git 提交**，移交集成/结案统一裁决。依据与证据：

- 工作树跨任务共享：同一批 `rdd-ux/SKILL.md` / `references/*.md` / `dsh/presets/dsh-agent-presets.patch.yml` 同时承载 #1（场景化推进顺序）与 #3（产物路径）与 #4（模型标注）的改动，preset 由合并后 SKILL 生成、不可拆分；
- `.rdd/tests/index.json` 含三个功能条目、`.rdd/changes/archive/.../tests/cases.json` 为跨任务聚合增量，无法按单任务干净隔离；
- 另存在其他并行会话未提交改动（`rdd-engine/tests/test-session-lineage.ps1`、`.rdd/tests/session-group-collapse/cases.json`、`.rdd/review-ledger.jsonl`）；
- 按既有处置口径（tips 20261207T190605Z-QA-8de3）：不整文件 add，留痕移交 `[集成验收·S1]`/结案统一提交。

## 八.6 聚合资产修复（并行覆盖）

`.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates/tests/cases.json` 在先行期写入的 21 条 #4 增量被并行角色整文件重写覆盖（tips 20261211T022732Z-QA-5875；DEV n15 亦观察到）。本轮**重读后合并**：保留并行角色的 33 条（ux-path-output 13 + ux-scene-sequencing 20），追加本功能 21 条，现共 **54 条 / 3 功能**；`.rdd/tests/index.json` 同步刷新本功能 `activeCount=21`、`lastUpdated=2026-12-12`，35 个功能条目零丢失（写后校验）。

## 八.7 残余与移交

- **真实 UX 会话抽样**（AC-4.1「与实际派遣路由一致」的人眼核对、AC-4.2 交付消息实样）：需真实多模型批次样本，属整体验收判据 3 的 `[集成验收·S1]` 面；本套件已提供机械护网（逐稿留痕、徽标不串号、无编造/无静默缺失、派生与 inherit 分支），不替代抽样。
- **preset 一致性**：DEV 已重建 `dsh-agent-presets.patch.yml` 并 `--check` OK；本轮未代装配用户域 preset（协议要求用户执行或显式授权）。
