# 测试设计报告 — 交互方案默认形态升级：可点低模 / 流程图优先，文本清单仅作补充（#6 / DRV1）

- **归档**：`2026-12-11-ux-flow-sequencing-gates`（S2）
- **需求文档**：`requirements/ux-interaction-prototype-default.md`（用户裁决 D13 / D17 / D18）
- **整体验收判据**：`requirements/overview.md#整体验收判据` 判据 7（#6 行）；判据 5（混合端到端）在 `[集成/联调]` 串联
- **QA 时机**：**时机一 · 测试先行**（任务 `phase=DESIGN`，`CTO ∥ QA` 并行；CTO 设计与 QA 用例互不读取——**本会话未读取 `design/`**）
- **goal-tree 节点**：`n26`（bridge run `deliver-2026-12-11-ux-flow-sequencing-gates`）
- **功能归属**：新建 `ux-interaction-prototype-default`；`crossFeature` 关联 `ux-scene-sequencing`（#1 判定与硬约束）、`ux-layout-decision-gate`（#2 布局分支）、`ux-path-output`（#3 链接口径）、`ux-mockup-model-attribution`（#4 标注边界）

## 1. 测试要素提取

| 需求面 | 测试要素 | 落点 |
|---|---|---|
| 验收 1（默认形态 / 禁纯文本单出） | 有界面交互优先 / 混合默认必交可点低模（复杂多分支可配流程图）、文本清单仅作补充；白名单仅两类；旧「依复杂度三选一」口径不得脱离默认存活 | TC-001 / TC-002 / TC-003 / TC-004 |
| 验收 2（低模 ≠ 视觉稿 / #1 硬约束不破） | 过程产物 + 去风格化；不进 manifest / final-index / 对比页、不作定稿候选、不做模型标注；产出低模不构成确认前出稿；确认前无视觉稿与派遣；视觉优先 / 布局优先分支不受影响；混合任务同用低模 | TC-005 ~ TC-010 |
| 验收 3（能力门槛可检验） | 四项门槛文档化（打开即用 / 主流程可点通 / 关键状态可触发 / 精简文本补充）；机械探针核验打开即用、可点通、三类状态、反馈与返回路径；未演示项注明原因 | TC-011 ~ TC-015 |
| 验收 4（白名单可复核 / 不得自行降级） | 白名单外自行降级禁止（三类理由不成立）；命中项显式声明 + 交付形态留痕；用户指定形态演练；自行降级负样本判出 | TC-016 ~ TC-019 |
| 验收 5（数量策略对齐 D18） | 路径明确默认 1 份；仅实质结构分歧出 2 份或同页双路径；演练单份不凑稿；分歧分支不误伤 | TC-020 ~ TC-022 |
| 验收 6（可点链接交付与自检闭环） | Markdown 链接逐条送达 + 目标在盘；不合规形态判出；self-check 含「交互方案交付形态」复核项；旧规则集回归护网 | TC-023 ~ TC-026 |

## 2. 用例清单与优先级

- 共 **26** 条：P0 **15** 条、P1 **9** 条、P2 **2** 条。
- `type` 分布：`positive` 13 / `negative` 6 / `boundary` 7（均为 Schema 枚举值；无 `exception`——本需求无独立异常类型，异常面并入边界与反向）。
- 编号 TC-001 ~ TC-026，与 `.rdd/tests/ux-interaction-prototype-default/cases.json` 一一对应。

## 3. 覆盖追溯矩阵（验收标准 → 用例）

| 验收标准 | 正向用例 | 反向 / 边界用例 | 覆盖状态 |
|---|---|---|---|
| AC-6.1 默认形态 / 禁纯文本单出 | TC-001、TC-004 | TC-002、TC-003 | ✅ 正向+反向 |
| AC-6.2 低模 ≠ 视觉稿 / #1 硬约束不破 | TC-005、TC-006 | TC-007、TC-008、TC-009、TC-010 | ✅ 正向+反向 |
| AC-6.3 能力门槛可检验 | TC-011、TC-012、TC-013 | TC-014、TC-015 | ✅ 正向+反向 |
| AC-6.4 白名单可复核 / 不得自行降级 | TC-017、TC-018 | TC-016、TC-019 | ✅ 正向+反向 |
| AC-6.5 数量策略对齐 D18 | TC-020 | TC-021、TC-022 | ✅ 正向+反向 |
| AC-6.6 可点链接交付与自检闭环 | TC-023、TC-025、TC-026 | TC-024 | ✅ 正向+反向 |

反向视角：无 `acceptance` 为空的孤立用例（S5 哨兵机械核验）。

## 4. 测试形态与实现耦合面（时机一约束）

本需求是**行为类规则需求**（UX 会话行为 + 角色卡文本 + 低模产物形态），无传统单元可测入口。四类锚覆盖：

1. **文档契约锚**（TC-001/002/003/005/006/008/009/010/011/015/016/017/020/025/026）：扫描 `rdd-ux/SKILL.md` + `rdd-ux/references/*.md` **全量**（低模产出方法文档落点由 CTO 定，不预设文件名），按「段内近距离共现 + 否定式成句」判定，不锁章节名与句序。锚的可满足性由哨兵 S9 用按需求口径写成的样例契约文本反向证明（全部锚点在样例上成立），避免「正则写得连正确实现都过不了」。
2. **低模产物探针**（TC-012/013/014）：优先 `-ArtifactDir`（VERIFY 期真实演练低模目录）；缺省回落到 `rdd-ux/templates/*.html` 中语义命中「交互方案 / 低模 / prototype」的模板（排除视觉对比页 `mockup-gallery.html`）。核验：无外部网络 / 无构建 / viewport（打开即用）、交互控制 ≥2 且状态切换取值 ≥2（主流程可点通）、加载 / 失败 / 恢复三类语义、反馈元素与返回路径。
3. **演练记录分析器**（TC-004/007/018/021/022/023）：吃归一化对话记录（`UX:` / `用户:` 起首）。判定交付形态（原型链接 vs 纯文本单出）、链接完整性与在盘、确认与视觉事件的先后（prototype < confirm < visual，确认前零派遣）、份数策略（路径明确 1 份 / 实质分歧 ≥2 份）、白名单声明与自行降级。真实记录由 VERIFY 经 `-DrillTranscriptDir` 提供；本报告的负样本（纯文本单出、自行降级、路径明确凑两稿）证明分析器不空转。
4. **路径契约探针**（TC-023/024）：按 #3 口径（D6 + D10）逐条核验 Markdown 链接：完整绝对路径 + 正斜杠 + 在盘；裸路径 / 前导反斜杠 / 反斜杠分隔 / `file://` / 占位符 / 缺文件均判不合规。夹具以 `__REPO__` 令牌代替仓库根（读取时替换为当前机器绝对路径），保证夹具跨机器可复用且仍是完整绝对路径。

**跨需求一致性**：TC-009 钉住「低模默认不扩散到布局优先行」（表行粒度，避免同表相邻行造成假阳性）；TC-005 与 #4 的留痕字段零交集；TC-026 回归护网覆盖 #1 判定表 / 硬约束、#3 路径自检项、#4 模型留痕与既有骨架。

**演练面（延后）**：真实「三步下单改两步 + 支付失败恢复」UX 会话（产出可点低模 → 浏览器点通 → 确认 → 才出视觉稿）属 VERIFY / `[集成/联调]`，本套件不伪造会话记录；其机械可核部分（低模能力门槛、链接形态、份数策略、白名单留痕）已由探针与夹具覆盖。

## 5. 先行形态运行结果（时机一，实现未落地）

命令（Windows PowerShell 5.1）：

```
powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-interaction-prototype-default/ux-interaction-prototype-default-qa-verify.ps1 -Mode full
```

| 场景 | 命令 | 结果 |
|---|---|---|
| 交付前全量（默认，无实现 / 无演练） | `-Mode full` | `SUMMARY total=17 failed=0 skipped=19 sentinel_failed=0`（exit 0） |
| 回归子集 | `-Mode baseline` | `SUMMARY total=6 failed=0 skipped=0 sentinel_failed=0`（exit 0） |
| 守卫内机构演练（模拟交付后） | `-Mode full -DrillTranscriptDir <fixtures> -ArtifactDir <临时目录，含两份正样本 HTML>` | `SUMMARY total=36 failed=0 skipped=12 sentinel_failed=0`（exit 0） |

- **交付前 17 条断言真实通过**：TC-008（视觉优先直入）、TC-009 + TC-009b（布局优先行不被低模扩散）、TC-014 / 014b / 014c（低模门槛探针双向敏感）、TC-019 / 019b（自行降级负样本被判出）、TC-024 / 024b / 024c（路径探针双向敏感）、TC-026 + 026b~026f（既有规则集与骨架护网）。
- **19 条 skip**：TC-001/002/003/005/006/010/011/015/016/017/020/025（#6 文档面未落地）+ TC-004/007/018/021/022/023（真实演练记录未提供）+ TC-012/013（低模模板 / 演练产物未产出）。全部标注具体待交付面，实现 / 演练落地后**同命令自动激活**。
- **守卫内机构演练（模拟交付后）**：把 fixtures 作为演练记录目录、两份正样本 HTML 作为产物目录复跑 → 演练类 12 条 TC 全部激活转绿（含链接在盘、确认顺序、份数策略、白名单留痕、低模能力门槛），证明 skip 中的执行机构不是空转。文档面锚的可满足性由 S9 样例覆盖。
- **哨兵 S1–S10 全绿**：BOM 完好（两份脚本首 3 字节 0xEF 0xBB 0xBF）、中文契约字面量未乱码、UX 文档可读、夹具齐备（6 演练 + 4 HTML + 2 交付消息）、`cases.json` 结构（id 唯一 / 套件引用一致 / AC-6.1–6.6 全覆盖 / 无孤立用例 / 26 条）、演练分析器敏感性、低模探针敏感性、路径探针敏感性、锚点可满足性、仓库根可定位。

## 6. 移交 VERIFY 的绑定点（适配层单点，测试主体零改动）

| 绑定项 | 当前（时机一） | VERIFY 若实现形态不同，改这里 |
|---|---|---|
| 文档锚扫描范围 | `rdd-ux/SKILL.md` + `references/*.md` 全量 | `Get-UxDocBundle`（若 CTO 把低模方法文档放到 `templates/` 或独立目录，须纳入读取面） |
| 低模候选发现 | `-ArtifactDir` 优先；否则 `templates/*.html` 语义命中「交互方案 / 低模 / prototype」 | `Get-PrototypeCandidates`（模板命名 / 目录） |
| 状态切换机制 | `data-(state\|step\|view\|screen\|panel\|scene)` 或事件监听 + 三类状态语义 | `Test-PrototypeHtml` 的状态识别正则（若模板用其它属性名，必须同步，否则假红） |
| 演练记录命名 | `<scenario>.md`，兼容 `transcript-<scenario>.md` | `Get-TranscriptText` 的命名兼容（记录格式必须 `UX:` / `用户:` 起首） |
| 白名单机读标识 | 语义（「用户指定形态」/「无界面 / 纯规则流程」+ 命中声明） | `Get-TranscriptFacts` 的声明识别 |

> **不得**在 VERIFY 期通过放宽断言让套件变绿：修正预期必须引用需求依据（验收标准 / 边界条目），并在 archive 增量记 `op: "modified"`。

## 7. 风险与假设

- **低模落点未定（P2，需求侧已声明由 CTO 决定）**：可点低模是「会话内自产」还是「模板 + 填内容」会影响 TC-012/013 是否激活。本套件两种落点都能接（`-ArtifactDir` / `templates` 语义候选）；若 CTO 选择纯会话内自产且不留模板，TC-012 将保持 skip 直到 VERIFY 提供演练产物——这属**如实 skip**，不是失败。
- **文本锚的语义上限**：文档锚只能证明「规范写到了」，不能证明「UX 实际照做」。后者由演练记录（VERIFY / `[集成/联调]`）与低模产物探针共同闭合；本报告不把文本锚当行为证据。
- **状态语义探针为启发式**：以中文语义词（加载 / 失败 / 重试）+ 结构属性判定，可能对非常规命名漏判。缓解：TC-013 逐项输出实测值（`interactive` / `states` / `categories` / `feedback` / `returnPath`），失败时可一眼定位是产物问题还是探针口径问题；探针口径调整须记 `op: "modified"`。
- **D18 的「实质结构分歧」判定**：机检只能依据记录中的声明（「实质结构分歧」/「双路径」字样）+ 份数；无法判断 UX 是否真在结构层面存在分歧。该判定依赖需求解读确认的透明性（#1 口径），本套件只核验「声明了才允许多份、未声明必须单份」。
- **低模不进 manifest / final-index 目前只有文档锚**：低模产物探针不检查目录归属（CTO 尚未定低模目录）。若 VERIFY 发现低模被写入视觉稿体系，应补机械核验并回写本套件（增量 TC）。
- **范围外**：不改设计工艺标准、不改视觉稿生成技术；本套件不触碰 `design/`（未读取 CTO 设计文档）。

## 8. 双写归档

- 功能用例库：`.rdd/tests/ux-interaction-prototype-default/cases.json`（26 条，全部 `status=active`，`sourceChange=2026-12-11-ux-flow-sequencing-gates`）
- 归档增量：`.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates/tests/cases.json`（26 条 `op=added`）
- 功能清单：`.rdd/tests/index.json` 追加 `ux-interaction-prototype-default`（activeCount 26）

## 9. VERIFY 期复跑（节点 n26 二次进入，2026-12-16T14:1xZ）

> 用户裁决（`report/nudge-n26-verify6.md`）：**演练留到 `[集成验收·S2]`**，本次 VERIFY 不做树外直连 UX 会话。基线零改动复跑（`qa-workflow.md`「基线复跑快速道」），断言 / 用例编号 / 归档增量均未变。

| 场景 | 命令 | 结果 |
|---|---|---|
| 全量 | `-Mode full` | `SUMMARY total=53 failed=0 skipped=6 sentinel_failed=0`（exit 0）；哨兵 S1–S10 全绿 |
| 回归子集 | `-Mode baseline` | `total=6 failed=0 skipped=0 sentinel_failed=0`（exit 0） |
| 模板自测（DEV 交付） | `node rdd-engine/tests/test-ux-interaction-prototype.mjs` | `pass=37 fail=0 total=37`（exit 0） |

**与测试先行期的差异（skip 由 19 → 6）**：13 条文档 / 产物面用例随 DEV n29 落地自动激活转绿（TC-001/002/003/005/006/010/011/012/015/016/017/020/025）；剩余 6 条**全为演练面**（TC-004 / 007 / 013 / 018 / 021 / 022），归属 `[集成验收·S2]` 树外直连 UX 会话，激活输入见 `tests/integration-acceptance.md §6.6`。

**模板面实测**：`rdd-ux/templates/interaction-prototype.html` 零外部引用 / 有 viewport / 6 个 `data-state` 状态块（default / loading / invalid / failure / retrying / success）/ 6 处 `role=status|alert` —— TC-012 三项基础门槛实测全绿。

**质量面**：变更集无业务 PowerShell / 无业务 TS·JS（`.mjs` 为测试文件、`code-metrics` 对 JS 报语法错属工具误用），无 `docs/code-quality.md` 量化规则的适用对象 → 无硬性驳回项。详见 `tests/integration-acceptance.md §6.4`。

**未提交**：工作树为跨归档共享未提交态（多任务交织，无法单一 commit），按 nudge「统一移交集成」——本次未 `git add` / `commit`。
