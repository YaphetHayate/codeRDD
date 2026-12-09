# wake 形态四判据收窄（alignment 错名缺陷）— QA 验证报告

- **归档**：`.rdd/changes/archive/2026-12-08-design-review-wake-alignment-fix/`（TaskId=1，phase=VERIFY）
- **需求**：`requirements/fix-wake-alignment-dim.md`
- **被测变更**：`rdd-engine/scripts/delivery-bridge.ps1` `Get-DesignReviewVerdict` 的 `$script:DebtBlockingDimensions` 数组（`requirement_alignment` → `alignment`，清掉两个枚举外死条目）；`rdd-engine/tests/test-bridge-design-review.ps1` 新增 DRW1~DRW3
- **验证时间**：2026-12-08
- **结论**：功能 + 质量双通过

## 一、总览

| 项 | 结果 |
|---|---|
| 验收标准 | 6/6 通过（AC1~AC6） |
| QA 独立探针 | 24/24 断言通过（`wake-narrowing-qa-verify.ps1`） |
| 引擎回归套件 `test-bridge-design-review.ps1` | 170 断言 / 0 失败 |
| 相邻 wake 套件 `test-bridge-wake-model.ps1` | 132/132 通过（交叉回归） |
| code-metrics（函数 ≤50 行 / 嵌套 ≤5 层） | 0 违规（备忘 14 项，均为历史未触及函数） |
| 阻塞判断 | 无 P0 失败，可标记已完成 |

## 二、验收标准逐条

| AC | 判据 | 结果 | 证据 |
|----|------|------|------|
| AC1 | 数组含 `alignment`、移除 `requirement_alignment` | ✅ | 探针 A1/A2/A3/A4；AST 读取实得 `internal_consistency,cross_design,alignment`；**附加不变量**：数组元素必须是 `DesignReviewDims` 契约枚举子集，故换任何臆造名同样判红（A3） |
| AC2 | wake 下 `alignment` blocking → `verdict=fail` 且入 `blocking`、不入 `deferred` | ✅ | 探针 B1/B2/B3；`blocking` 含 1 条 `dimension=alignment`、doc 归属正确，`deferred` 空；B4 负向对照（还原成 `requirement_alignment` 的缺陷参照）得 `pass`+`deferred`，自证探针有检出力 |
| AC3 | wake 下 `change_map` / `completeness` blocking → `deferred`、不翻 fail | ✅ | 探针 B5/B6（两维各 1 条 deferred、blocking 空、verdict=pass）；`rdd-auditor/references/design-review.md` L16 规范原文一致 |
| AC4 | wake 下 `internal_consistency` blocking → 翻 fail + 入 `blocking` | ✅ | 探针 B7 |
| AC5 | legacy 形态既有用例全通过、行为逐字节不变 | ✅ | 探针 C1（八组夹具 legacy 输出在「修复版 vs 修复前实现」下逐字节一致——数组改名对 legacy 路径零影响）、C2/C3/C4；引擎套件 DR1~DR7 legacy 用例全绿 |
| AC6 | `rdd-engine/tests/test-bridge-design-review.ps1` 全套通过 | ✅ | `170 assertions, 0 failed`，含新增 DRW1~DRW3（alignment 翻 fail + fail 波注入 `[alignment]` 重做指针 + 不落 debt + 账本 `gap_type=alignment`；change_map/completeness 降级；internal_consistency 保持） |

补充覆盖（AC 之外的边界，均由本探针锁定）：

- **B8 收窄粒度是维度而非文档/阶段**：同一 stage 混装夹具（docA alignment、docB change_map+completeness）→ `blocking=1`、`deferred=2`，两种处置并存不互相吞没。
- **B9** `summary.cross_design` blocking 仍按 `involved_docs` 展开为多条并翻 fail（收窄未波及跨设计专节）。
- **B10** doc `verdict=fail` 但零 blocking → wake 下推导 `pass`（声明通道被引擎推导收编，语义未回退）。
- **B11** advisory 发现永不翻 fail。
- **D1/D2/D3 接线**：`Get-DesignReviewVerdict` 全部 3 处调用点显式传 `-WakeShape`（settle 门 / fail 波任务映射 / `design-review -Action submit`），无写死 `$false`；`Test-WakeShapeBridge` 形状判定 `wake→true / legacy→false / 缺键→false / null→false`——避免「函数修好了但调用方没传开关」的空转。

## 三、失败用例

无。

## 四、代码质量检查（验证模式）

范围：本次变更两文件（任务基线 `89ba2c5` 的 tree = 工作树剔除本任务 hunk，用于把他人在途改动排除在触及集外）。

| 检查项 | 结果 | 说明 |
|---|---|---|
| 构建 / 编译 | ✅ 通过 | 无构建步骤；两文件 AST 解析零错误（`Parser::ParseFile`） |
| Lint | — 跳过 | 仓库无 .ps1 lint 配置（无 PSScriptAnalyzerSettings / 无 lint 脚本） |
| TypeCheck | — 跳过 | PowerShell 项目无 typecheck 配置 |
| 函数 ≤50 行 | ✅ 合规 | `code-metrics -Command scan -Base 89ba2c5 -Files <两文件>`：违规 0 项（`Get-DesignReviewVerdict` 新增仅 5 行注释，不计净代码行） |
| 嵌套 ≤5 层 | ✅ 合规 | 同上，0 项 |
| 重复逻辑抽取 | ✅ 合规 | 主实现仅改 1 行数组字面量，无重复逻辑 |
| 命名规范 | ✅ 合规 | 无新增标识符；数组元素为契约枚举字面量 |
| 新引入循环依赖 / 跨层访问 | ✅ 合规 | 无新增 import/依赖 |

### 代码质量备忘（软性，不阻塞）

- `rdd-engine/tests/test-bridge-design-review.ps1` 新增的夹具函数 `Write-DrwReview` 与既有 `Write-ReviewFile` 职责重叠（后者可参数化覆盖多维 finding：`Write-ReviewFile` 只支持单维 blocking + 固定 advisory）。属「两个函数做相近事」，不构成 #6（未抽取的重复逻辑）——建议后续把两者合并成一个可传 `Findings` 数组的夹具函数。
- `delivery-bridge.ps1` 备忘区列出 14 个历史超限函数（`Invoke-BridgeStatus` 107 行、`Invoke-BridgeSignoff` 116 行等），本次未触及，属历史遗留，不计违规、不进驳回。

## 五、回归风险提示

- 本次只改 `Get-DesignReviewVerdict` 内一处数组字面量，触及面 = wake 形态收窄分支；legacy / 缺键路径已由差分探针证明逐字节不变。
- 若后续调整 `DesignReviewDims` 契约枚举，需同步核对 `DebtBlockingDimensions` 子集不变量（探针 A3/A5 会直接判红）。
- 建议回归范围：`test-bridge-design-review.ps1` 全量（必跑）+ `test-bridge-wake-model.ps1`（本次已跑，132/132）。

## 六、执行证据

```
# QA 独立探针
powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/delivery-bridge/wake-narrowing-qa-verify.ps1
== 汇总: 24/24 通过，0 失败 ==        (exit 0)

# 引擎回归套件
powershell -NoProfile -ExecutionPolicy Bypass -File rdd-engine/tests/test-bridge-design-review.ps1
design-review suite: 170 assertions, 0 failed     (exit 0)

# 相邻 wake 套件（交叉回归）
powershell -NoProfile -ExecutionPolicy Bypass -File rdd-engine/tests/test-bridge-wake-model.ps1
=== wake-model bridge suite: 132/132 passed ===   (exit 0)

# 代码度量（本任务触及集）
rdd-engine/scripts/code-metrics.cmd -Command scan -Base 89ba2c5 -Files "rdd-engine/scripts/delivery-bridge.ps1,rdd-engine/tests/test-bridge-design-review.ps1"
-- 汇总: 违规 0 项 | 备忘 14 项 --                   (exit 0)
```

## 七、提交情况与留痕

验证完成时（2026-12-08 23:5x）工作树已被另一并发流（goal-tree 展示优化）批量提交为 `9950bbc`，本任务的两处代码改动（`delivery-bridge.ps1` 数组修正、`test-bridge-design-review.ps1` DRW1~DRW3）与 QA 探针/用例库更新 `cases.json`(181 条) 一并落库；工作树已 clean，无可单独提交的残留。归档目录 `.rdd/changes/` 按 `.gitignore` 约定不入库。

- 影响：提交内容正确（已核对 HEAD 内数组为 `internal_consistency, cross_design, alignment`、DRW 用例在位），但 commit message 只描述 goal-tree 展示优化，未覆盖本缺陷修复——已在决策账本留痕，供集成/结案侧知悉。