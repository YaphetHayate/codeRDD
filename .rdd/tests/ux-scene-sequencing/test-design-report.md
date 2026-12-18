# 测试设计报告 — UX 场景化推进顺序（交互/布局/视觉/混合）

- **归档**：`2026-12-11-ux-flow-sequencing-gates`（需求 #1，goal-tree 节点 `n4`）
- **需求**：`requirements/ux-scene-sequencing.md`（验收 1–6 + 边界与异常）；整体判据 `requirements/overview.md#整体验收判据`（判据 1 / 判据 5 的 #1 部分）；plan `S1` 验收切片
- **角色/时机**：QA · **时机一（DESIGN 段测试先行）**——本会话不执行代码质量检查、不 git 提交、不等待实现落地（完成协议见 rdd-qa「完成前置硬检查 · 测试先行完成」）
- **功能归属**：新建功能 `ux-scene-sequencing`（跨功能：`ux-layout-decision-gate` 排版决策门口径、`ux-comparison-mode` 视觉方向对比机制、`ux-dispatch-brief` 派遣前置）
- **产物**：`.rdd/tests/ux-scene-sequencing/`（套件 + 适配层 + cases.json + fixtures/ + 本报告）、`.rdd/tests/index.json`、归档 `tests/cases.json`
- **只读输入**：`requirements/`、`rdd-ux/SKILL.md`、`rdd-ux/references/{execution-strategy,self-check,mockup-generation}.md`、plan.json、架构约定、既有 QA 套件。**未读 `design/`**（CTO `n3` 并行设计中，读它会污染测试独立性）

---

## 1. 测试要素提取

| 来源 | 要素 | 数量 |
|---|---|---|
| 验收 1 | 交互类判定「交互优先」+ 依据可见；确认前不出稿/不派视觉子代理 | 4 组 |
| 验收 2 | 视觉优先直接方向对比、不插交互确认轮；既有交互规则不破坏 | 2 组 |
| 验收 3 | 布局优先先布局方案 + 触发排版决策门（#2），未决策不定稿 | 2 组 |
| 验收 4 | 混合顺序 交互→布局→视觉、逐段确认、顺序可见 | 2 组 |
| 验收 5 | 用户推翻判定 → 按用户指定顺序 + 留痕 | 2 组 |
| 验收 6 | 交互优先交付含可用性判据（核心任务可完成 / 关键状态·反馈·异常齐全），不以好看替代 | 2 组 |
| 边界与异常 | 歧义按混合；用户指定优先；交互方案形态可变；视觉优先下交互规则为硬约束 | 4 组 |

共 **20 条 TC**（P0 7 / P1 12 / P2 1），无孤立用例。每条验收标准至少 1 正向 + 1 反向/边界。

## 2. 覆盖矩阵（验收标准 → 用例）

| 验收 | 用例 | 覆盖状态 |
|---|---|---|
| AC-1.1 交互优先 + 依据 + 确认前不出稿/不派 | TC-001、002、003、005、006、015、016 | ✅ 正向 + 反向 + 边界（含演练） |
| AC-1.2 视觉优先直接方向对比、既有交互规则不破坏 | TC-007、008、017 | ✅ 正向 + 反向 + 演练 |
| AC-1.3 布局优先 + 排版决策门（#2） | TC-009、010 | ✅ 正向 + 跨需求边界 |
| AC-1.4 混合顺序 + 逐段确认 | TC-011、012、018 | ✅ 正向 + 歧义边界 + 演练 |
| AC-1.5 用户推翻判定 + 留痕 | TC-004、019 | ✅ 正向 + 演练 |
| AC-1.6 可用性判据 / 不以好看验收 | TC-013、014 | ✅ 正向 + 反向 |
| 回归护网 | TC-020 | ✅ 既有骨架 9 维不被破坏 |

反向核查：`acceptance` 为空用例 0 条；AC-1.1–1.6 均有用例（套件 S5 哨兵机械校验）。

## 3. 测试层级与「测试先行形态」约束

被测物是**文档驱动的角色行为**（UX 按角色卡/执行策略推进），不是可独立执行的业务函数。用例分三层，逐层降级，绝不预设 CTO 未裁定的形态：

| 层 | 面 | 现在可运行 | 形态变化时 |
|---|---|---|---|
| A 文档契约锚（15 条） | 判定表四类信号与推进顺序、确认前禁令、派遣前置、视觉优先直接性、布局门序、混合顺序、歧义规则、可用性判据、形态可变 | ⏳ 交付后自动激活 | 只改适配层定位/正则，不改断言语义 |
| B 演练记录分析（4 条） | 真实 UX 会话归一化记录的判定→确认→出稿顺序（含负样本越权判定） | ⏳ 待真实演练记录 | 记录归一化契约见 §4 |
| C 回归护网（1 条） | 既有执行骨架（需求解读/Stage 1-3/收尾）+ 自检 9 维 | ✅ 是 | 不随实现变化；被改坏即转红 |

形态纪律（rdd-qa `qa-workflow.md#测试先行形态`）：
- 实现缺席 → `SKIP` 并注明「待 DEV 交付」，退出码仍为 0（不制造假红）；同一命令实现落地后自动激活。
- 回归护网永不被 skip：它证明本批改动没有砸掉既有 UX 流程。
- 哨兵自检先行（8 项）：BOM、中文契约字面量、文档可读、夹具齐备、cases 结构、**分析器敏感性（负样本必败）**、**锚点可满足性（样例交付文本使全部锚点成立）**、路径可定位——先证明探针可信，再看业务断言。
- 交付门防误激活：所有文档锚用例以「判定表在盘」为 gating，未交付时整组 skip 而非零散假红。

## 4. 演练记录契约（交给 VERIFY / [集成验收·S1]）

真实 UX 会话不由本套件驱动（交互约束），记录由 QA 在演练后**归一化**为文本：

- 每行一条消息，以 `UX:` / `用户:` 起首（大小写不敏感）；无前缀行视为 UX。
- 动作必须是**完成态**（已生成 / 已派遣 / 已确认）；计划性表述不计入事件。
- 判定行含四类标签之一，同段（判定行或其后 2 行）含「依据 / 理由」。
- 目录经 `-DrillTranscriptDir <dir>` 传入，文件名 `interaction-first.md` / `visual-first.md` / `mixed.md` / `user-override.md`。

分析器判定规则（`scene-adapter.ps1` `Test-TranscriptScenario`）：
- 交互优先：判定+依据；交互方案先于用户确认；确认前无「已生成视觉稿/对比页」「已派遣视觉子代理」事件。
- 视觉优先：判定+依据；无交互方案确认轮先于视觉产出；无交互变更指令；有方向稿产出。
- 混合：交互方案 < 交互确认 < 布局方案 < 排版决策 < 视觉稿。
- 用户推翻：用户推翻/指定行 → UX 接受行 → 实际顺序遵从用户指定 → 留痕（或接受话术）在记录中可见。

自检样本见 `fixtures/transcript-*.txt`；其中 `transcript-visual-before-confirm.txt` 是**负样本**（确认前出稿+派遣），分析器必须判失败——S6 哨兵常驻校验这一点，保证演练用例不是空转。

## 5. 适配层绑定契约（交给 VERIFY 期 QA）

测试代码与实现只经 `.rdd/tests/ux-scene-sequencing/scene-adapter.ps1` 耦合。VERIFY 期若实现位置/措辞不同，**只改适配层、不改断言**：

| 位置 | 约定 |
|---|---|
| `Find-JudgmentTable` | 按表头同时含「判定 / 信号 / 顺序」定位判定表；允许落在 SKILL.md 或 execution-strategy.md |
| `Get-SequencingAnchors` | 段内共现判定（行级），不锁章节名；交互方案确认前禁令要求同一行共现「确认前 + 视觉稿/视觉子代理 + 不」 |
| `Get-GateTriggerText` | 从 delivery-bridge.ps1 / SKILL.md 中取含「排版决策」的段作为门侧触发范围；#2 未交付时 TC-010 skip |
| `Get-LegacySkeletonAnchors` | 既有骨架锚：SKILL 四段 + 执行策略需求解读段 + self-check 1–9 维标题 |
| `Test-TranscriptScenario` | 归一化记录契约（§4）；措辞演变只允许扩展事件短语表，不允许放宽顺序断言 |

## 6. 运行证据（2026-12-12）

命令：`powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-scene-sequencing/ux-scene-sequencing-qa-verify.ps1 -Mode full`

- 全量：`SUMMARY total=3 failed=0 skipped=19 sentinel_failed=0`（exit 0）
  - 实际执行 TC-020 三条断言（回归护网 PASS）；19 条 skip 与待交付面一一对应：15 条文档锚待 DEV 交付、4 条演练待真实记录。
  - 8/8 哨兵 OK，含 S6 负样本必败与 S8 锚点可满足性。
- 回归子集：`-Mode baseline` → `total=3 failed=0 skipped=0 sentinel_failed=0`（exit 0）。

> 如实说明：本轮是测试先行，**文档锚尚未在真实交付文本上跑过**；S8 用「按需求口径写出的样例文本」证明锚点可满足且不自相矛盾，降低 VERIFY 期批量假红风险，但不替代真实交付后的激活运行。

## 7. 双写归档

- 功能用例库：`.rdd/tests/ux-scene-sequencing/cases.json`（20 条，`sourceChange` = 本归档）
- 功能清单：`.rdd/tests/index.json` 追加 `ux-scene-sequencing`（与并行节点 `ux-path-output` / `ux-mockup-model-attribution` 增量合并，不整文件重写）
- 归档增量：`tests/cases.json` 追加本功能 20 条 added（沿用并行节点已写入的条目，合并写）

## 8. 已知缺口与备忘

- **文本锚的固有边界**：判定表/禁令句只能证明「角色卡写了」，不能单独证明「UX 会照做」——行为面由演练层（§4）与 [集成验收·S1] 真实演练补足；两层缺一不构成完整验收。
- **#1 → #2 口径一致性**：TC-010 依赖 #2 交付门侧触发范围；若 #2 选择不落 delivery-bridge 门（需求已钉死），该用例会一直 skip，需在 S2 验收时显式核对。
- **真实演练依赖用户在场**：混合场景与用户推翻场景需要用户确认事件，[整体验收] 判据 5 已预告用户在场（plan 风险 P3）。
- **壳层差异**：本仓 `dsh` 下 UX 行为受已安装 preset 影响，演练前须 `node scripts/build-dsh-presets.mjs --check` 一致（plan 风险 P2），否则演练载荷可能不是新版角色卡。
- 未读 CTO 设计文档 `design/`（独立性约束），本套件不含任何推导自设计方案的实现假设。

---

## 9. VERIFY 期复跑与验收结论（2026-12-12 · 节点 n4 wake 2）

### 9.1 基线复跑（同命令零改动）

`-Mode full` → `SUMMARY total=31 failed=0 skipped=5 sentinel_failed=0`（exit 0）：

- 15 条文档锚全部激活并通过（TC-001~015，含 TC-002b 信号 6/6、TC-005/006 确认前禁令、TC-009 门序、TC-013/014 可用性验收面）；TC-020 既有骨架 9 维回归 PASS；哨兵 8/8 OK。
- skip 5 条均为未闭合面：TC-016~019（真实 UX 演练 transcript，按 plan S1 slice 由 [集成验收·S1] 完成）+ TC-010（#2 排版决策门机读产物未交付）。
- 适配层在 VERIFY 期做了一处**收紧**（不改断言语义）：`Get-GateTriggerText` 原先混读 SKILL.md，而 #1 自己的布局优先行也含「排版决策」，会让 TC-010 变成同义反复；现只认 `delivery-bridge.ps1` 中带 `decisions|deliverable|jsonl|Gate` 的门实现段——#2 未交付 → TC-010 如实 skip，交 S2 验收。

### 9.2 功能核验（实现面，非仅文档锚）

对照 `git diff` 逐条核对需求验收 1–6 与边界：

- 验收 1：SKILL.md 新增判定表 + 五条硬规则（判定透明/歧义兜底/用户推翻/交互优先硬约束/可用性验收面）；解读呈现固定字段含「主导面判定 + 判定依据 1–2 句 + 推进顺序」；Stage 1 与 fork-join 步骤 0 双处前置门（确认前不产视觉稿、不派遣视觉子代理）。✅
- 验收 2：视觉优先行「直接进入既有视觉方向对比（不额外插入交互确认轮次）」+ 既有交互规则硬约束；self-check 第 4 维新增「视觉优先保留性」。✅
- 验收 3：布局优先行 + execution-strategy 门序（布局方案 → 用户显式排版决策 → 才可 final.html/final-index/附件）；机械门本体属 #2，TC-010 留待 S2。✅（门实现待 #2）
- 验收 4：混合行「交互 → 布局 → 视觉，逐段确认」+ Stage 映射表。✅
- 验收 5：用户推翻时以用户为准、不反复征询、复述并按指定顺序推进；留痕沿用既有决策记录表 + `delivery-bridge decide -Kind checkpoint`（未新造 decisions kind）。✅
- 验收 6：self-check 新增「交互优先可用性判据」「验收面不替代」两行，自检报告模板同步；不以「好看」为唯一/主要验收面。✅
- 边界：交互方案形态三选一且须可判断可完成性；歧义按混合不得静默归视觉优先；视觉优先下既有交互规则不破坏。✅
- 变更范围：`git diff` 仅 4 份 rdd-ux 文档 + `dsh/presets/dsh-agent-presets.patch.yml`（生成物），无脚本/业务代码改动，无范围外扩散（#4 的 schema/徽标、#3 的路径规范均未混入本任务改动面）。

### 9.3 回归与部署一致性

- 既有四个 UX 套件基线模式全绿（独立复跑，非引用 DEV 自述）：`ux-skill-policy` 4/4、`ux-dispatch-brief` pass=15 fail=0、`ux-comparison-mode` pass=9 fail=0、`ux-mockup-gate` 2/2；哨兵均 0 失败，exit 0。
- `node scripts/build-dsh-presets.mjs --check` → `CHECK OK` exit 0（preset 与技能源一致；装配动作未由 worker 代执行）。

### 9.4 质量门与提交门禁

- **代码质量检查**：本任务变更集无业务代码文件（4 Markdown + 1 生成 YAML），`docs/code-quality.md` 的量化规则（函数长度/嵌套/命名/循环依赖等）不适用 → 无硬性项；无驳回点。
- **提交**：未执行 git 提交。理由：工作树同时含跨归档、跨任务的未提交改动（`rdd-ux` 四文件随后续 #3/#4 DEV 还会增量叠加；另有 `rdd-engine/tests/test-session-lineage.ps1`、`.rdd/tests/session-group-collapse/cases.json`、`.rdd/review-ledger.jsonl`、`.rdd/tests/index.json` 等并行资产），无法以单一 commit 干净隔离 #1；且角色卡要求提交前经用户确认，本桥接 worker 会话无该确认。按 tips `20261207T190605Z-QA-8de3` 留痕移交规划者/集成结案裁决，未整文件 add。

### 9.5 共享聚合观察（tips 10 命中）

归档 `tests/cases.json`（mtime 2026-12-12 14:10）当前仅含 `ux-path-output`(13) + `ux-scene-sequencing`(20) = 33 条；`ux-mockup-model-attribution` 的 19 条归档增量已被并行整文件重写覆盖（n13 回调 L3 自称已写 19 条，当前文件无该 feature）。本会话未代改他功能账本，提请规划者在集成/结案前复核并按需重建（`.rdd/tests/ux-mockup-model-attribution/cases.json` 为全量真源）。

### 9.6 证据边界与结论

- 本轮结论边界 = 角色卡/执行策略/自检清单的机械锚 + 实现面语义核对 + 既有套件回归 + preset 一致性；**行为面（真实 UX 解读演练：判定可见、确认前无出稿/无派遣）未在 n4 执行**，按 plan S1 验收切片由 [集成验收·S1] 树外直交 UX 会话产出 transcript 后经 `-DrillTranscriptDir` 激活 TC-016~019。因此 n4 判 done 为「机制与文档层通过，行为层待 S1 集成演练闭合」，不是全量证据。
- 未读 `design/`；未修改任何业务代码/业务文档；未 git 提交。

## 10. [集成验收·S1] 演练激活与适配层假红修正（2026-12-15 · 节点 n18）

### 10.1 真实演练激活

命令：`ux-scene-sequencing-qa-verify.ps1 -Mode full -DrillTranscriptDir <归档>/report/drill-S1/transcripts`

- 首次运行 TC-016 **FAIL**：`交互方案确认前无视觉稿、无视觉子代理派遣` 判 False，明细 `firstVisual=0 confirm=3`。
- 定位（只读记录与适配层）：记录本身合规（判定 L1 → 确认 L2 → 交互方案 L3 → 确认 L4 → 出稿 L5），假红源自事件探测器把解读段里的「2 步内**完成**下单」「不丢**已**填信息」「才出**视觉方向稿**」三个词的**共现**当成「已出稿」事件（`visualArtifact=0`）。

### 10.2 适配层修正（不改断言语义 / 不改用例编号）

`scene-adapter.ps1` `Get-TranscriptEvents`：

- `visualArtifact`：原「行含 `已` + `生成|产出|出稿|完成` + 产物词」→ 改为「**动词须紧跟「已」**（允许 ≤16 字修饰）+ 产物词（补 `单稿` / `.html`）」；
- `visualDispatch`：`已(派遣|派出|启动)` → `已[^。；]{0,16}(派遣|派出|启动)`（覆盖「已用 workflow 三路并行派遣方向稿」这类真实表述）。

修正后：TC-016 **PASS**（`firstVisual=4 > confirm=3`）；负样本哨兵 S6 仍**必败**、S8 锚点可满足性 OK、`sentinel_failed=0`；`-Mode baseline` 3/3；兄弟套件 `ux-path-output` 22/22、`ux-mockup-model-attribution` 49 断言全过。BOM 首 3 字节 `EF BB BF` 自检通过、`PSParser` 语法零错误。

### 10.3 全量结果

`SUMMARY total=32 failed=0 skipped=4 sentinel_failed=0`；skip = TC-010（#2 门未交付）+ TC-017 / TC-018 / TC-019（真实演练缺 `visual-first.md` / `mixed.md` / `user-override.md`，如实 skip，不伪造）。
