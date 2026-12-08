# 测试设计报告 — 视觉稿规则门（#4 · S2 · QA）

- **归档**：`2026-12-07-ux-design-skill-injection` ／ 任务 #4 ／ 桥接节点 `n13`
- **需求真源**：`requirements/mockup-rule-gate.md`（验收 1–7 + 边界与异常）＋ `requirements/overview.md#整体验收判据`（判据 3「门兜底」、判据 1「off 零改动含门零拒收零重做」）＋ `plan.json` S2 验收切片
- **架构约定**：`.rdd/goal-trees/deliver-2026-12-07-ux-design-skill-injection/report/architecture-conventions.md`
- **模式判定**：`task.phase=VERIFY`（DEV 节点 n17 已交付）→ **时机二（验证模式）**。本会话**未读** `design/`；质量审查只覆盖 #4 变更集；提交因工作树跨归档混合未执行（见 §6）。
- **功能归属**：`ux-mockup-gate`（`.rdd/tests/index.json` activeCount=21，`crossFeature` 关联 `ux-skill-policy` 的策略三态）。

## 1. 产物

| 产物 | 位置 | 说明 |
|---|---|---|
| 功能用例库（长期资产） | `.rdd/tests/ux-mockup-gate/cases.json` | 21 条，TC-401~TC-421，全部 `active` |
| 可执行套件 | `.rdd/tests/ux-mockup-gate/ux-mockup-gate-qa-verify.ps1` | 21 TC / 23 断言 + 4 哨兵；`-Mode full` / `-Mode baseline` |
| 形态适配层 | `.rdd/tests/ux-mockup-gate/mockup-gate-adapter.ps1` | 测试与实现之间的**唯一**形态耦合点 |
| 违规范本谱 | `.rdd/tests/ux-mockup-gate/fixtures/` | clean / lorem / no-hover / low-contrast / cdn / soft-gradient + image 素材（b64） |
| 归档增量 | `.rdd/changes/archive/2026-12-07-ux-design-skill-injection/tests/cases.json` | `ux-mockup-gate` 21 added（与 #1 / #2 增量合并，共 71 changes） |
| 功能清单总览 | `.rdd/tests/index.json` | `ux-mockup-gate` activeCount=21 |

## 2. 覆盖追溯矩阵（验收标准 → 用例）

| 验收标准 | 覆盖用例 | 覆盖状态 |
|---|---|---|
| **AC-4.1** 门在稿生成后自动运行，输出结构化报告：每条规则 通过/警示/拒收 + 违规定位（元素/行） | TC-401（结构）、TC-402（定位）、TC-407（合规稿不误报）、TC-416（image 不适用声明）、TC-419（生成后自动运行接线） | ✅ 正向 + 边界 |
| **AC-4.2** 硬规则清单显式落盘，至少覆盖 Lorem/占位、缺 hover、对比度、外部 CDN；增删人工审阅、不在运行时由 LLM 判定 | TC-403/404/405/406（四类各自拒收+定位）、TC-407（反向：合规稿不误报）、TC-408（四类覆盖）、TC-409（静态数据 + 审阅元数据 + 两次读取一致） | ✅ 正向 + 反向 |
| **AC-4.3** 硬违规 → 拒收 → 携违规报告自动重做 ≤1 次 → 仍违规升级用户，不静默放行 | TC-410（可回传 payload：id+定位；redo.max≤1）、TC-411（流程锚：拒收/重做/≤1/升级用户同窗）、TC-420（重做计入成本预算） | ✅ 正向 + 异常 |
| **AC-4.4** 软规则违规仅警示、报告随稿、不阻塞定稿 | TC-412（渐变文字=美学软规则 → 不拒收、警示带定位） | ✅ 反向 |
| **AC-4.5** off 态门不拒收不重做；警示级是否运行由策略配置（默认开，采基线） | TC-413（off 零拒收零重做 exit 0）、TC-414（off 警示级默认产出）、TC-415（未初始化视同 off） | ✅ 边界 |
| **AC-4.6** 与现有 ux-deliverable-gate 关系明确，同一稿不得两套矛盾结论 | TC-418（判定域不重叠）、TC-418b（两门关系在流程文档显式声明）、**TC-421（G5 单向引用：未裁决拒收被交付门拒、accepted/off 放行）** | ✅ 静态 + 机械组合 |
| **AC-4.7** 门结论与规则集版本写入留痕，便于归因 | TC-417（报告携带 ruleset_version；manifest gate 块含 verdict + ruleset_version；字段可选向后兼容） | ✅ 正向 |
| 边界 **EC-1** image 素材不适用 → 跳过并声明 | TC-416 | ✅ 异常 |
| 边界 **EC-2** 自动重做计入 #2 成本预算 | TC-420 | ✅ 边界 |
| overview **判据 3**（违规稿 → 定位 → 重做 ≤1 → 升级用户；软规则仅警示） | TC-403/404（定位）、TC-410/411（重做/升级）、TC-412（软规则） | ✅ 正向 + 反向 |
| overview **判据 1**（初始化后 off = 现状零改动，门零拒收零重做） | TC-413/414/415 | ✅ 边界 |

**反向检查（孤立用例）**：21 条全部映射到 AC-4.x / EC / 判据，无 `acceptance=null` 的孤立用例。

## 3. 验证模式复跑记录（2026-12-08 · 任务 phase=VERIFY · 节点 n13）

**适配层绑定真实实现（测试主体零改动）**：
1. 门入口候选链新增 `rdd-engine/scripts/ux-mockup-rule-gate.ps1`（实际落位）；规则清单候选链新增 `rdd-ux/references/design-skills/mockup-rule-gate.json`；
2. on 态隔离根策略夹具改为「复制仓库 policy.json + 覆写 mode」，并补 `$schema` 校验要求（否则策略解析回落 off）；
3. on 态 Resolve 会 fail-loud 检查四 skill 就位（#1 验收 1）→ 隔离根逐 skill 复制 `installed/<skill>/SKILL.md` 入口；
4. 新增 `Get-ArchiveGateHarnessText` / `Get-RuleGateG5Problems`（AST 抽取交付门 G5 函数就地执行）供 TC-421。

| 检查 | 结果 |
|---|---|
| 先行套件全量复跑 | `SUMMARY total=23 passed=23 failed=0 skipped=0`（**21 TC 全绿，0 skip**）；哨兵 4/4 |
| `-Mode baseline` 回归子集 | 1/1 + 哨兵 4/4 |
| DEV 交付自测 `test-ux-mockup-rule-gate.ps1` | **28/28 PASS**，exit 0 |
| `test-handoff-gate.ps1`（交付门通用回归） | **30 passed / 0 failed**，exit 0 |
| 预设生成物幂等门 | `node scripts/build-dsh-presets.mjs --check` → `CHECK OK`、exit 0 |
| 代码度量（#4 业务代码） | `ux-mockup-rule-gate.ps1`：违规 **0**、exit **0**（50 行 / 5 层，源 `docs/code-quality.md §1`） |

**先行形态（时机一，2026-12-08 上午）干跑留证**：实现未交付时 `total=20 passed=1 skipped=19`、baseline 1/1；参考 stub 18/21 绿（3 条文档锚红）、空心 stub 16/21 红——证明断言非空转。本次交付后 19 条 skip 全部转 PASS。

## 4. 不依赖套件锚点的对抗核验（tip #9）

直接调用真实 CLI（非套件断言）逐条复核：

| 探针 | 结果 |
|---|---|
| on 态初始判定（lorem） | `verdict=reject`、`exit=3`、`summary.hard_violations=1`、`redo.max=1`、`attempt=0`、`escalate=false`；违规定位 `line` 22/23 |
| 自动重做第 1 次 | 允许：`auto_redo_count=1`、仍 reject、`escalate=true`、`rounds=2` |
| 自动重做第 2 次 | `exit=1` + `AUTO_REDO_LIMIT`（机械上限，不静默重试） |
| `SetResolution -Resolution accepted` | `exit=0`、`final.resolution=accepted` 写回 sidecar |
| 未初始化态 | `status=skipped`、`reason=uninitialized`、`exit=0`、**无 sidecar 落盘**（零残留） |
| off 态（lorem / clean / soft） | 分别 `warn / pass / warn`、`reject=0`、`exit=0`（基线采集） |
| on 态合规稿 | `verdict=pass`，四条硬规则 **4/4 pass**（不误报） |
| image 素材 | `applicable=false`、`not_applicable=规则子集对 image 素材不适用`、`verdict=pass` |
| manifest 留痕 | `manifest.matched=1`，variant `gate={verdict,ruleset_version,report}` 落盘 |
| 交付门 G5（AST 抽取后就地执行） | 未裁决拒收 → 拒（附规则 ID `gate/H-01`）；accepted → 放行；off 态 sidecar → 零残留放行；sidecar 不可解析 → 拒；定稿无 sidecar 但同目录有 on 态 sidecar → 拒 |
| **真实稿假阳性抽样** | 8 份历史 UX 定稿稿（planner-enhancements / ops-dashboard 等）跑门：**硬规则误报 0**（均仅软规则 warn） |
| 规则清单 vs 需求四类 | `gate/H-01` 占位文案、`H-02` hover、`H-03` 对比度、`H-04` 外部 CDN 全部命中；`ruleset_version=1.0.0`；`skill_ruleset=1.0.0@9a3b105…`（钉住） |
| 性能边界（推理项） | 纯静态文本扫描，零 LLM / 零浏览器 / 零联网；在 1.5K 行稿上单次运行秒级 |

**对抗核验发现的已知精度取舍（备忘，不阻塞）**：
- hover 规则按「样式表无**任何** `:hover` 且无类态演示」判定：一个无关元素的 `:hover` 即可让规则通过（探针 G2 复现）。清单 `fp_status` 记录 55 样本 7 误报，属设计明示的静态启发式取舍。
- 对比度硬规则只判「同块声明的文字色 + 背景色」；跨块继承（文字色在块内、背景继承页面）落软规则 S-01 只警示（探针 G3 复现）。清单文本已明示该边界。
- 报告在 通过/警示/拒收 之外另有 `undetermined`（不可机械判定，如 `color: transparent`）与 `skip`（规则不适用）两态，均带定位、不静默计为通过；契约 `rdd-ux/references/mockup-rule-gate.md` 已声明。

## 5. 代码质量检查（#4 变更集）

| 检查项 | 结论 |
|---|---|
| 客观检查（语法 / 编码 / 包装层） | 门脚本 `Parser` 0 error；`.ps1` 首 3 字节 `EF BB BF`；`.cmd` 符合 6.2 薄壳约定（`chcp 65001` + `-File`） |
| 函数行数 / 嵌套深度（硬性） | 门脚本 `code-metrics` 违规 **0**；G5 五个函数均 ≤50 行、嵌套 ≤5 |
| 公共逻辑抽取 / 命名 / 单一职责 | 12 个 checker 各自独立、按 `check` 名注册；工具函数（读写 JSON / 行索引 / 色彩计算）复用；命名动词开头、语义化 |
| 循环依赖 | 门单向引用 `ux-skill-policy.ps1`（策略读面），策略侧不引用门，无环 |
| 交付门 G5 hunk | 只读 sidecar、不解析稿；问题串用 `ux_deliverable gate:` 前缀，与规则门措辞不互侵（TC-418 域检查保持绿） |
| 同文件他归档改动（记备忘，不驳回） | `code-metrics` 对 `delivery-bridge.ps1` 报 3 项超限（`Invoke-BridgeStatus` 85→107、`Invoke-BridgeSignoff` new→116、`Read-DesignChangeMap` 69→86），经 diff hunk 核对**均属其他在途归档**（conclude-signoff / design-map 措辞），不在 #4 变更集内；#4 的 G5 新增函数未超限 |
| 文档/生成物一致性 | `mockup-generation.md` 4.1 门段 / `SKILL.md` / 契约 `mockup-rule-gate.md` 三处口径一致；preset 生成物 `--check` OK |

**质量结论：硬性项全部通过**（超出 #4 变更集的 3 项备忘已在 §6 移交）。

## 6. 提交未执行（工作树跨归档混合，留痕移交）

提交门禁本轮**不能单一 commit**：
- 当前分支是 `feat/goal-tree-tree-visual`（另一特性的在途分支），不是 #4 的交付分支；
- #4 的共享文件同时含其他在途归档改动——`rdd-ux/SKILL.md`（179 行变更，含视觉基底 v2 重写）、`rdd-ux/references/mockup-generation.md`（617 行，含 #2 与视觉基底重写）、`rdd-engine/scripts/delivery-bridge.ps1`（492 行，含 signoff / bridge-status / design-map 等他归档改动）；
- 整文件 `git add` 会夹带无关变更，按既有 QA 约定（tips `20261207T190605Z-QA-8de3`）**不整文件 add、不 stash 硬拆**，提交范围裁决移交集成/结案节点或用户（回调 `extras.commit` 留痕）。功能与质量双通过结论不受影响。

**#4 变更集清单（供集成/结案按路径范围裁决）**：
- 新增：`rdd-engine/scripts/ux-mockup-rule-gate.ps1` / `.cmd`、`rdd-engine/tests/test-ux-mockup-rule-gate.ps1`、`rdd-ux/references/mockup-rule-gate.md`、`rdd-ux/references/design-skills/mockup-rule-gate.json`
- 修改（共享，需按 hunk 拆）：`rdd-ux/references/mockup-generation.md`（4.1 门段 / 收尾门 / manifest gate 块 / trace）、`rdd-ux/SKILL.md`（汇聚后规则门行 + 契约索引）、`rdd-ux/references/execution-strategy.md`（收尾门）、`rdd-engine/scripts/delivery-bridge.ps1`（G5 + 5 个函数）
- 生成物：`dsh/presets/dsh-agent-presets.patch.yml`（由混合后的 SKILL.md 生成）

## 7. 残余项 / 备忘（不阻塞机械面判定）

1. **硬规则清单人工审阅**：`mockup-rule-gate.json` 的 `reviewed_by="pending-user-review"`、`reviewed_at` 为空——清单增删的「人工审阅」流程尚未留痕完成；与 #1 的 `impeccable.json` 同状态。建议用户在整体验收前确认一次（不影响门行为正确性）。
2. **真实首启/整轮 fork-join 未执行**：门在真实 UX 会话中的自动运行链路由文档接线锚（TC-419）+ 真实 CLI 原子能力证明；完整一轮「生成 → 门 → 重做 → 对比页」属 S2 集成验收/用户目测。
3. **精度取舍**：hover 全样式表级判定、对比度同块判定、`undetermined` 第五态（详见 §4 备忘）——均为设计明示的静态启发式边界，风险在误漏而非误拒。
4. **off 警示级默认开**：与 AC-4.5 一致；`extensions.rule_gate.warn_when_off=false` 可关（DEV 自测 TC-E 覆盖）。
5. **他归档质量问题**：`delivery-bridge.ps1` 三处超限函数属其他在途归档（§5），建议其 VERIFY/结案节点处理。

## 8. 双写归档记录

- **功能用例库**（当前态）：`.rdd/tests/ux-mockup-gate/cases.json` 21 条（TC-401~421）；`index.json` `activeCount=21`、`lastChange=2026-12-07-ux-design-skill-injection`。
- **归档增量**（时点快照）：`archive/.../tests/cases.json` 追加 `ux-mockup-gate` 21 条（含验证期新增 TC-421），保留 #1 / #2 增量；写后校验：changes=71、features=ux-skill-policy(29)/ux-dispatch-brief(21)/ux-mockup-gate(21)、无重复 `(feature,id)`。
- **本会话未执行**：git 提交（§6）；未读 `design/`；未改业务代码 / 归档需求文档。