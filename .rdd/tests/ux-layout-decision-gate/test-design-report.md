# 测试报告（验证模式）— 整页/结构级排版决策门（#2）

- **归档**：`2026-12-11-ux-flow-sequencing-gates`（S2）
- **需求文档**：`requirements/ux-layout-decision-gate.md`
- **整体验收判据**：`requirements/overview.md#整体验收判据`（判据 2 覆盖本需求；判据 5 混合场景由 `[集成/联调]` 串联）
- **QA 时机**：**时机二 · 验证模式**（task `phase=VERIFY`，CTO 设计 n6 已 settle、DEV 实现已落盘；**未读取 `design/`**）
- **goal-tree 节点**：`n7`（bridge run `deliver-2026-12-11-ux-flow-sequencing-gates`）
- **结论**：功能 **46/46 通过、0 失败、0 skip**；代码质量硬性项 **0 违规**；**未提交**（跨归档工作树不可单一 commit，按用户裁决移交集成/结案）

## 1. 总览与阻塞判断

| 维度 | 结果 |
|---|---|
| 功能测试 | **通过 46/46（100%）**，failed=0，skipped=0 |
| 哨兵自检 | **S1–S9 全绿**（9/9） |
| 回归子集（baseline） | **10/10 通过** |
| 代码质量硬性项 | **0 违规**（code-metrics exit 0） |
| 阻塞判断 | 🟢 无 P0 失败、无硬性质量违规 → **可标记完成** |

## 2. 用例清单与追溯

28 条用例（P0 14 / P1 14），编号 TC-001 ~ TC-028，与 `.rdd/tests/ux-layout-decision-gate/cases.json` 一一对应。

| 验收标准 | 正向 | 反向 / 边界 |
|---|---|---|
| AC-2.1 门序 / 未决策不定稿 | TC-001、TC-018、TC-019 | TC-002、TC-017、TC-027 |
| AC-2.2 留痕可核验 / 缺决策拒收 | TC-003、TC-008、TC-009 | TC-004、TC-005、TC-006、TC-007、TC-020、TC-021 |
| AC-2.3 判定透明 / 可检出不一致 | TC-010 | TC-011、TC-012、TC-022、TC-023、TC-026 |
| AC-2.4 结构锁定 / 重新过门 | TC-013 | TC-014、TC-025 |
| AC-2.5 组件级豁免 | TC-016 | TC-015、TC-024、TC-028 |

无 `acceptance` 为空的孤立用例。

## 3. 基线复跑与增量补充（时机二快速道）

**基线零改动复跑**：先行 21 条用例原样执行，15 条 skip 守卫随实现落地**自动激活**。首轮暴露 4 条失败 + 1 条哨兵失败，逐条定性后处置：

| 失败项 | 定性 | 处置（附需求依据） |
|---|---|---|
| TC-006 / TC-015 / TC-018 / S6 | **夹具缺口**（非实现缺陷）：门要求「触发判定声明」与「账本 layout_trigger」双证据，原夹具只落声明未落 trigger | 补全夹具（`trigger-structural` / `trigger-component` 条目），断言不变。依据：验收 3「声明随解读经用户确认」→ 确认留痕即账本条目 |
| TC-021 | **验收口径改定**：原假设「无声明 → 放行」被 L0① 判据推翻 | 改判「缺声明 → 拒收」，**经用户裁决确认**（决策账本 **D34**）；向后兼容面改由新增 TC-028 承接。依据：验收 3 + 验收 5 |

**增量补充 7 条**（只增不弱，覆盖实现揭示的机械面）：TC-022 缺 layout_trigger / TC-023 声明-账本 scope 矛盾 / TC-024 组件级缺固定短语 / TC-025 组件级声明却有后续排版决策 / TC-026 多声明 / TC-027 定稿产物早于决策（L4 时序）/ TC-028 无附件空产物静默通过。

## 4. 实现规则与用例映射（门内五判据 → 机械可核）

| 门内判据 | 语义 | 用例 |
|---|---|---|
| L0① 声明面 | 附件须有「## 触发判定」段 + 恰一条 `- 触发判定：结构级/组件级` | TC-021、TC-026 |
| L0② trigger 证据 | 账本须有该需求的可识别 `layout_trigger`（decider=user） | TC-022 |
| L1 声明-账本一致 | 附件 scope ≠ 账本最新 trigger.scope → 拒（事后自行降级的检出点） | TC-023 |
| L2 结构级决策 | structural 须有 `layout_decision`（decider=user；单方案也合法） | TC-002、TC-004、TC-005、TC-007、TC-018、TC-019、TC-006 |
| L3 组件级豁免 | 须含固定短语「无排版结构变化」；声明组件级却有后续排版决策 → 拒 | TC-015、TC-024、TC-025 |
| L4 门序时序 | 定稿产物 mtime 早于决策超过 60 秒容差 → 拒 | TC-027 |

## 5. 代码质量检查

检查范围：本次 DEV 变更的业务代码（`rdd-engine/scripts/delivery-bridge.ps1` 的 G6 排版决策门 + `rdd-ux/` 四份规范文档）。测试代码（`.rdd/tests/**`）不在审查面（QA 不审自己）。

| 检查项 | 结果 | 说明 |
|---|---|---|
| 构建 / 编译 | ✅ 通过 | 无构建配置；PowerShell AST 解析 0 错误（code-metrics 兜底 #1） |
| Lint | ✅ 通过 | 项目无 lint 配置，按规则跳过 |
| TypeCheck | ✅ 通过 | 项目无 typecheck 配置，按规则跳过 |
| 函数长度 ≤50 行 | ✅ 合规 | `code-metrics scan -Files rdd-engine/scripts/delivery-bridge.ps1` → 违规 0 项 |
| 嵌套 ≤5 层 | ✅ 合规 | 同上，违规 0 项 |
| 重复逻辑抽取 | ✅ 合规 | 五判据各自独立成函数（`Get-UxGateLayoutDeclaration` / `Get-UxGateLayoutLedger` / `Get-UxGateLayoutEntryItem` / `Test-UxGateLayoutTiming` / `Get-UxGateLayoutAttachmentProblems`），无重复实现 |
| 命名规范 | ✅ 合规 | 新函数沿用 `Get-/Test-/Invoke-` + `UxGateLayout*` 前缀；布尔量 `isTrigger` / `isDecision` 带 is 前缀；集合 `triggers` / `decisions` / `problems` 为复数 |
| 新引入循环依赖 / 跨层 | ✅ 合规 | PowerShell 单文件引擎脚本，无模块依赖图 |

**代码质量备忘（软性，不阻塞）**：
- `Get-UxGateLayoutAttachmentProblems` 内的局部缩写 `$decl` / `$led` / `$req` 属短作用域局部变量，可读性可接受；若后续该函数继续增长，建议改为 `$declaration` / `$ledger` / `$requirement`。
- `delivery-bridge.ps1` 存在 14 个历史超限函数（`Invoke-BridgeSignoff` 116 行、`Invoke-BridgeStatus` 107 行等），**非本次触及**，按规则只记备忘、建议后续立重构需求。

## 6. 回归风险与已跑套件

本次变更落在 settle 时点的 `ux-deliverable-gate`（新增 G6），影响面为 UX 角色交接。已实跑回归：

| 套件 | 结果 |
|---|---|
| `ux-layout-decision-gate`（本需求） | 46/46 通过，哨兵 9/9 |
| `ux-mockup-gate` | 23/23 + 哨兵 4/4 |
| `ux-s2-integration` | 19/19 |
| `test-decision-ledger.ps1` | 44/44 |
| `test-bridge-acceptance.ps1` | 75/75 |
| `test-bridge-conflicts.ps1` | 79/79 |
| `test-bridge-design-review.ps1` | 179 断言 / 0 失败 |
| `test-bridge-wake-model.ps1` | 132/132 |
| `test-goal-tree-gates.ps1` | 109/109 |
| `test-task-claim.ps1` | 64/64 |

结论：新增 G6 未放松既有 G1/G2/G5（TC-020/020b 实测仍拒收），未破坏 settle 四查与既有桥接行为。

## 7. 提交门禁：未提交（移交集成/结案）

| 前提 | 判定 |
|---|---|
| 功能测试通过 | ✅ 46/46 |
| 代码质量硬性项通过 | ✅ 0 违规 |
| 可单一 commit | ❌ **不可**（见下） |

**不可提交的原因**（tips「桥接 run 跨归档工作树」口径）：

- `rdd-engine/scripts/delivery-bridge.ps1` 同一文件内交织**两个 archive** 的未提交改动：本 archive（#2 G6 排版决策门，`Test-UxGateLayoutDecision` / `Invoke-BridgeLayoutDecide` 等）与 `2026-12-10-dsh-session-grouping-planner-subgroup`（roster / register-session 守卫）。`git add` 是文件粒度，必然把另一 archive 的成果混入本 commit。
- `rdd-ux/SKILL.md` 等四份文档同理，与本 archive 内 #1/#3/#4/#5 任务同文件交织。
- 整文件 add 会违背「每个 commit 聚焦一个逻辑改动」，并使回归定位失真。

**处置**（用户裁决）：本节点**不执行 `git add` / `git commit`**，在回调 `extras.commit_disposition` 留痕，提交移交 `[集成/联调]` 在全 archive 终态时统一处理。

## 8. 风险与遗留

- **TC-021 口径改定已闭环**：决策账本 D34（decider=user）记录改判依据与向后兼容承接（TC-028）。
- **文本锚语义上限**：文档锚只能证明「规范写到了」，不证明 UX 实际照做；后者由 `[集成/联调]` 的真实「设置页整页改版」演练（判据 2 场景 / 判据 5 混合场景）闭合。
- **L4 时序容差**：60 秒容差为实现的抖动豁免；若 CI 上产物与决策落在同一分钟，仍按实现口径判定。
- **范围外**：未改设计工艺标准与视觉稿生成技术；未读 `design/`；未修改任何业务代码。
