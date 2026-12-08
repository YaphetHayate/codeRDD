# 测试设计报告 — dsh 会话分组归属修正（PM 为需求组唯一组头）

- **归档**：`2026-12-07-dsh-session-grouping-and-parallel-handoff`（QA 时机一 / 测试先行）
- **需求**：`requirements/session-group-root.md`（覆盖 R1–R10；整体判据见 `requirements/overview.md#整体验收判据` 第 2 条）
- **功能归属**：复用 feature `session-group-collapse`（同一能力的跨迭代演进），用例续编 TC-013 起
- **设计文档**：按角色边界未读取（测试独立于设计方案）

## 1. 测试范围与层级

| 层级 | 载体 | 覆盖内容 |
|------|------|---------|
| 引擎契约（集成） | `rdd-engine/tests/test-session-lineage.ps1` T16–T26（T3 随行为更新） | 血统父判定 / 直交三路径 / 三态叙述 / 边界不变量；本地 stub `/api` 载体 + 临时 git 仓，零真实后端 |
| 宿主侧栏验收（端到端） | `.rdd/tests/session-group-collapse/group-root-ownership-qa-verify.mjs` | 真实 dsh 会话 header（`parentSession` / `agentPreset`）、`.rdd/lineage.json`、插件 store 与 `/rdd-lineage/list` 读面 |
| 回归基线 | 既有 T1–T15、TC-001–TC-012 | 归档锚定扁平组、折叠、徽章、`-NoLineage`、fail-soft、模型策略 |

用例总数：**27 条 active**（新增 15 条）。新增用例优先级分布：P0 6 / P1 6 / P2 3。
类型分布：positive 7 / negative 1 / boundary 4 / exception 3。

## 2. 覆盖率追溯（验收标准 → 用例）

| 验收标准 | 覆盖用例 | 状态 |
|---------|---------|------|
| 1 立项流（PM 为唯一组头，worker 直挂 PM，规划者顶层） | TC-013（正）、TC-014（边界）、TC-027（端到端）、TC-024/TC-025（存量与续跑边界） | ✅ 正向 + 边界 |
| 2 接管流（PLANNER 与 worker 同挂 PM，一层） | TC-015（正）、TC-027（端到端） | ✅ |
| 3 4 步交接回归（CTO/UX/QA/DEV 挂 PM） | TC-016 | ✅ 回归锚 |
| 4 直交有锚（归 PM 组） | TC-017 | ✅ |
| 5 直交无锚（挂发起会话，不被最新归档兜底） | TC-018（正）、TC-019（反向：注册表不被改写） | ✅ 正向 + 反向 |
| 6 无法分组（显式「本次会话未分组：<原因>」且不阻断） | TC-020（无 env）、TC-021（载体丢 parent）、TC-026（注册表损坏 fail-soft 回归） | ✅ 异常 + 异常回归 |
| 7 叙述三态与侧栏一致 | TC-022 | ✅ 三态逐句断言 |
| 8 `-NoLineage` 逃生阀不变 | TC-023 | ✅ 边界（行为保持型验收，无正反二分） |

反向覆盖检查：无 `acceptance` 为空的孤立用例；每条验收标准至少一条对应用例。
说明：验收 3 / 8 是「现有行为不变」的保持型判据，用正/边界单测覆盖即可，不强行凑反向用例。

## 3. 测试先行形态（时机一硬约束的落法）

1. **绑行为契约**：断言只落在需求可观测面——`session.create` payload 的 `parentSessionId`、`.rdd/lineage.json` 的根、stub 载体回显、`start-role` 输出叙述行。不预设 CTO 未裁定的函数名/存储选型。
2. **实现缺席可跑**：所有新行为用例带 skip 守卫——观测到现行 first-dispatcher-wins 形态即 `SKIP` 并记录实测值；实现落地后**同命令复跑自动断言**。回归型不变量（T17/T19/T25/T26）新旧两态都必须通过。
3. **出厂自检**：①文件 UTF-8 **含 BOM**（PS 5.1 无 BOM 会把 UTF-8 中文按 GBK 解码吞引号，已落首 3 字节断言）；②不断言毫秒级时间戳，失败详情只记观测值；③先行态干跑留证（下节）。

## 4. 先行态干跑结果（2026-12-07）

```
引擎契约套件 rdd-engine/tests/test-session-lineage.ps1
  → 73 passed, 0 failed, 8 skipped   (exit 0)
  skip 面 = 待交付的 8 个新行为面（T3/T16/T18/T20/T21/T22/T23/T24）

宿主侧栏探针 group-root-ownership-qa-verify.mjs
  → 1 passed, 0 failed, 9 skipped   (exit 0)
  观测：现行归档根 agentPreset=standard（非 rdd-pm）→ 组头归属未交付
```

**现行缺陷实证（先行态观测，供 DEV 定位）**：

- 本归档 `.rdd/lineage.json` 的根 = 用户会话 `session-8a6f1320…`（`agentPreset=standard`，`recordedBy=PLANNER handoff`），不是 PM 会话。
- 无锚直交在既有归档存在时被「最新归档」兜底：实测父 = 上一归档的根 `sess-late`（T21 skip 观测值），对应 R7。
- `-NoArchive` 立项 PM 实测父 = 规划者会话（T3 skip 观测值），PM 从未成为组头。

## 5. 先行契约口径（用户已确认并留痕 decisions.jsonl）

- **R3 落点**：需求根 = 创建该归档的 dsh 会话。机械可测面：`rdd-flow init` 在 PM 会话内执行（注入 `DSH_SESSION_ID`）后，任何首个锚定交接（含规划者发起）都不得改根。
- **R6 感知面**：`session.create` 回显须确认父链被接受（字段 `parentSessionId`）。载体不回显/回显不符 → `start-role` 输出「本次会话未分组：<原因>」且交接不阻断。若 CTO 设计采用不同回显字段，验证期按需求依据（R6）修正断言形态，**不得弱化**为静默通过。

## 6. VERIFY 阶段执行指引

1. 零改动复跑 `rdd-engine/tests/test-session-lineage.ps1`：skip 应全部转为 PASS（预期 81 passed / 0 failed / 0 skipped；T3 的 intake 断言亦应转为断言态）。
2. 真实侧栏探针**不能指向本归档**：R10 下本归档是存量错分组，修复不回修。验证前需在修复后的引擎上新建一条需求链（规划者立项 → PM 归档 → promulgate 派 worker），再以 `SGR_ARCHIVE=<新归档> SGR_RUN=<新run>` 运行探针。
3. 探针在命名管道受限沙箱内不可用真实浏览器，本次只用宿主磁盘 header + HTTP 读面（无浏览器依赖）。
4. 代码质量检查与提交门禁按验证模式流程执行（本次为时机一，不执行）。