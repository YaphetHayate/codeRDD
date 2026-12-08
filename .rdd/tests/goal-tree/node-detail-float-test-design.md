# 测试设计报告 — 节点详情浮窗（结论/产出/回报 + 会话跳转）

- **归档**：`2026-12-07-goal-tree-display-ux`
- **任务**：#2 · 节点 n8（DESIGN 阶段 QA · 测试先行 / 时机一）
- **需求**：`requirements/node-detail-float.md`（验收标准 1–10、边界与异常）
- **整体判据**：`requirements/overview.md#整体验收判据` 第 1–3 条（本报告只覆盖 #2 子面；整体串联在集成/联调与整体验收节点执行）
- **功能归属**：`goal-tree`（复用）；用例库 `.rdd/tests/goal-tree/cases.json`（本次续编 TC-201..TC-293）
- **套件**：`.rdd/tests/goal-tree/node-detail-float-qa-verify.mjs`（主体）+ `node-detail-float-harness.mjs`（适配层）
- **运行**：`node scripts/build-dsh-goal-tree.mjs` → `node .rdd/tests/goal-tree/node-detail-float-qa-verify.mjs [--strict]`

---

## 1. 测试要素提取

| 需求条目 | 测试要素 | 用例数 |
|---|---|---|
| AC-1 入口 | 节点行可点 → 浮动面板打开；重复点击幂等；关闭后重开 | 3（TC-201..203） |
| AC-2 结论与裁定 | 宿主载荷供原文 + verdict/confidence；详情展示原文非截断；未裁定如实 | 3（TC-211..213） |
| AC-3 回报摘要与明细 | summary / verification / 返工轮记录；无回报显式说明 | 3（TC-221..223） |
| AC-4 产出与引用 | 引用与报告可点开；未产出不可点；关联需求/设计文档可开 | 3（TC-231..233） |
| AC-5 会话跳转 | 有认领会话可跳；无认领无入口 | 2（TC-241..242） |
| AC-6 run 跟随会话 | 分档判定不变；浮窗无 run 切换器 | 1（TC-251） |
| AC-7 只读 | 客户端零写原语；宿主聚合零写落盘状态 | 2（TC-261..262） |
| AC-8 刷新 | 15s 轮询 + 可见即刷；无手动刷新依赖 | 1（TC-271） |
| AC-9 分档不改 | Worker / 规划者 / 无关会话判定零回归 | 1（TC-281） |
| AC-10 稳健 | 旧载荷降级无占位符；pruned 剪枝理由；会话结束降级原因 | 3（TC-291..293） |

测试层级：宿主载荷面（真实 `aggregateGoalTrees` 聚合，接口级）+ 客户端渲染/交互面（插件 bundle 元素树渲染，组件级）+ 只读静态扫描（bundle/路由）。

## 2. 覆盖追溯矩阵（验收标准 → 用例）

| 验收标准 | 正向 | 反向/边界 | 覆盖 |
|---|---|---|---|
| AC-1 | TC-201、TC-203 | TC-202（重复点击幂等） | ✅ 双向 |
| AC-2 | TC-211、TC-212 | TC-213（未裁定不得伪装完成） | ✅ 双向 |
| AC-3 | TC-221、TC-222 | TC-223（无回报显式说明） | ✅ 双向 |
| AC-4 | TC-231、TC-233 | TC-232（未产出不可点） | ✅ 双向 |
| AC-5 | TC-241 | TC-242（无认领无入口） | ✅ 双向 |
| AC-6 | TC-251 | 同条含负向（无 run 切换器） | ✅ 双向 |
| AC-7 | TC-262 | TC-261（客户端零写） | ✅ 双向 |
| AC-8 | TC-271 | 同条含负向（无手动刷新） | ✅ 双向 |
| AC-9 | TC-281 | —（回归锚点） | ⚠️ 单条（需求即回归语义） |
| AC-10 | TC-292 | TC-291、TC-293 | ✅ 双向 |

反向扫描：22 条全部带 `acceptance`（NDF-AC-1..10），无孤立用例。

## 3. 夹具：六种证据形态（每个节点只承担一种）

| 节点 | 形态 | 用途 |
|---|---|---|
| n3 | 已裁定 + 完整回报 + 引用（1 在盘 / 1 未产出）+ 返工轮 + 认领会话 + 需求/设计文档 | AC-2/3/4/5 主素材 |
| n4 | 已回报未裁定（verdict=inconclusive） | AC-2 反向（不得伪装完成） |
| n5 | 从未认领 / 从未回报 | AC-3/5 空态 |
| n6 | pruned + `pruned_reason` | AC-10 剪枝理由 |
| n7 | 有认领会话、无回报 | AC-10 会话结束/不可达降级 |
| n8 | legacy 账本条目（无 callback） | AC-10 旧载荷降级 |

引用文件按需落盘到 fixture 归档根（`reports/not-produced.md` 刻意不建，`exists=false` 是 AC-4 的降级素材）。

## 4. 测试先行形态与适配层

- **绑行为不绑实现**：详情内容一律按「原文/值是否原样出现」判定（不绑字段名）；打开动作一律按「记录到的 open 调用是否携带该 nodeId」判定（不绑 API 名）。实现改名/换通道只动适配层。
- **apply 记录器**：用假 ctx 执行插件 `apply()`，捕获 slot 注册、tab 类型声明（`sidebarRightTabs.register`）与任意 ctx 服务调用（`sidebarRight.openTab` / `uiWorkspace.openSession` …）。命名空间用 Proxy 兜底，不预设 DSH 通道名。
- **详情面渲染**：优先渲染 DSH sidebar-right 的 keyed tab body 槽（`sidebar.right.pane.tab`，key = 插件声明的 tab id，按公开组合 props 渲染）；退而取「行点击后就地出现」的详情文本。
- **出厂自检**：套件启动先用一份**已知可探测**的合成插件面跑 entry/detail 探针；探针自身失效 → 退出码 2（装配不可用），避免把「适配层坏了」伪装成「待交付」。
- **SKIP 不当通过**：普通运行把未交付面记「待交付」且退出码 0；VERIFY 期 `--strict` 把待交付升为 FAIL。

## 5. 本次先行运行结果（测试先行干跑）

```
总计 22 条：PASS=5  FAIL=0  待交付=17
[装配自检] entry=true(opens=1) detail=true/tab-body
```

| 状态 | 用例 | 说明 |
|---|---|---|
| PASS | TC-221、TC-261、TC-262、TC-271、TC-281 | 宿主回调明细已齐备；客户端零写；宿主聚合零写；15s 轮询；三档分档零回归 |
| 待交付 | TC-201..203、TC-211..213、TC-222、TC-223、TC-231..233、TC-241、TC-242、TC-251、TC-291..293 | 详情载荷/浮窗承载未交付 |

## 6. 交付面清单（供 DEV 对照，VERIFY 复跑自动激活）

宿主半边（实测当前载荷缺口）：

- **`settled_note` 原文未投影到节点载荷**（`GoalTreeNodeView` 有 verdict/confidence，无裁定结论原文）→ TC-211/212/291 的硬前置。
- **`pruned_reason` 未投影** → TC-292 的硬前置。
- 已具备（本轮 TC-221 PASS）：`report.summary` / `report.verification` / `report.citations`（含 exists 解析）/ `report.fullReport` / `report.reworkReports` / `claimSessionId` / `docs`（需求与设计文档，含 exists）。

客户端半边（当前实测）：

- 条带节点行**尚无可点打开入口**（AC-1 未交付）→ TC-201..203、TC-212 等整组待交付。
- 详情浮窗承载（tab 类型注册 + float destination）尚不存在 → 详情内容类用例待交付。

## 7. VERIFY 期适配指引（测试主体零改动）

若 DEV 的实现形态与预期不同，只改 `node-detail-float-harness.mjs`：

1. **详情 tab body 的 key**：若 key ≠ 声明 id，调整 `tabBodyRegistrations` 的匹配。
2. **tab body 的数据来源**：若 body 经 store/自定义注入取数而非 `fetch`/props，在 `composedBodyProps` 里补该注入；`installClientEnv` 的假 fetch 已按 `?run=` 形态供全量 run。
3. **行的打开方式**：若经槽注入回调（而非 apply 闭包）打开，给 `probeEntry` 的 dock props 补同名回调（会进 `applied.calls`，断言口径不变）。
4. **会话跳转通道**：`uiWorkspace.openSession` 只是候选之一；断言是「调用参数里出现认领会话 id」，任意通道皆可命中。

## 8. 留待实测 / 已知残余风险

- **窄窗口可用性**（需求边界）：元素树可断言「有布局收敛标记」，但真实可用性需浏览器实测；建议在集成/验收的浏览器探针里覆盖。
- **真实 DSH 浮窗生命周期**（关闭/聚焦/多节点并存、会话切换后浮窗归属）：本套件在组件级验证打开身份幂等与重开，浏览器级留集成验收。
- **认领会话 liveness**：TC-293 采用「降级文案 / 跳转不可用」的宽容判据；真实 liveness 路由（`/rdd-goal-tree/liveness`）与 `ctx.agents` 的接线需在真实宿主验证。
- **AC-6 的 run 归属**：分档判定（pickGoalTreeView）已是既有纯函数，TC-251/281 覆盖；浮窗内 run 身份的最终确认依赖详情面渲染入口落地。