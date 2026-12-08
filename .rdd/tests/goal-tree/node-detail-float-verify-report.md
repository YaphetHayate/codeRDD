# 验证报告 — 节点详情浮窗（结论/产出/回报 + 会话跳转）

- **归档**：`2026-12-07-goal-tree-display-ux` · **任务**：#2 · **节点**：n8（QA·VERIFY 时机二）
- **实现节点**：n12（DEV，L18）· **设计**：CTO n6（L16）/ UX n7（L17）
- **需求**：`requirements/node-detail-float.md` 验收标准 1–10；整体判据 `requirements/overview.md#整体验收判据`（本节点只对 #2 子面负责）
- **结论**：**功能 22/22 通过 + 代码质量硬性项通过**；未执行提交（工作树跨归档纠缠，提交范围留集成/结案裁决）。

---

## 1. 验证范围与环境

- 基线套件：`.rdd/tests/goal-tree/node-detail-float-qa-verify.mjs`（测试先行冻结基线 22 条，TC-201..TC-293 / NDF-AC-1..10）
- 构建产物：`dsh/rdd-goal-tree/lib/`（`applied` 独立重建，`DSH_CHECKOUT=<deepseek-harness>`，bundle 0.12.0）
- 数据面：真实仓库布局 fixture（`.rdd/goal-trees/<run>` + `.rdd/changes/archive/<归档>`），经**真实宿主投影** `aggregateGoalTrees` / `buildNodeDetailView` 喂给**真实客户端 bundle**（元素树渲染，不触网）
- 本节点无 `.ps1` 变更（变更集：`.tsx/.ts/README/package.json`）

## 2. 基线复跑：适配层绑定真实入口（测试主体零改动）

先行基线 22 条用例、断言与预期均未改动；仅按 VERIFY 期允许的方式把适配层绑到实现入口（`.rdd/tests/goal-tree/node-detail-float-harness.mjs`）：

| # | 绑定项 | 原因 | 是否弱化断言 |
|---|--------|------|-------------|
| 1 | fixture 改为真实仓库布局，`aggregateGoalTrees(goalRoot)` 正确推出 repoRoot | 原夹具把归档文档放在错误层级，全部 `DocLink.exists=false` → 引用 chip 不可点 | 否（修正夹具，不改预期） |
| 2 | 详情面可用性 marker 取「该节点自己的标题/`id`」 | 原 marker 绑死 n3 裁定原文，其它节点详情即使渲染也判不可用 | 否（可用性判定与内容断言分离） |
| 3 | 详情数据源绑真实 `buildNodeDetailView`（假 fetch 回 `/rdd-goal-tree/node` 载荷） | 面板主数据源是宿主详情端点，非条带种子 | 否（比种子更接近真实链路） |
| 4 | 会话列表注入夹具认领会话（n3 在列、n7 刻意不在列） | 验证 open 门控可跳转；ended 门控仍由 n7 对照 | 否（n7 保留 ended 对照，TC-293 仍验降级） |
| 5 | 关闭走 tab `actions.close()`（浮窗关闭是 DSH 载体 chrome） | body 不渲染关闭按钮；条带自带关闭控件时仍优先点控件 | 否（TC-203 仍断言关闭后重开产生打开请求） |
| 6 | 文案 `t` 取插件 `ctx.locale.register(NS,{zh,en})` 的 zh 字典 | 断言的中文措辞以插件字典为唯一真源 | 否（比手抄文案表更严格） |

适配层出厂自检在位：套件启动用已知可探测的合成插件面跑 entry/detail 探针（`entry=true / detail=tab-body`），失败即退出码 2，杜绝「适配层坏了 → 伪装成待交付」。

## 3. 功能验证结果

```
node .rdd/tests/goal-tree/node-detail-float-qa-verify.mjs --strict
总计 22 条：PASS=22  FAIL=0  待交付=0（--strict）   退出码 0
```

| 验收 | 用例 | 结果 | 关键证据 |
|---|---|---|---|
| AC-1 入口 | TC-201..203 | PASS | 行点击 → `sidebarRight.openResource(dsh-resource://rdd-goal-tree/node/<run>/<node>…, {destination:'float'})`；重复点击同一地址同一身份；关闭后再开仍产生打开请求 |
| AC-2 结论与裁定 | TC-211..213 | PASS | 节点载荷含 119 字 settled_note 全文 + verdict=done/0.88；详情原文完整；未裁定节点「尚未裁定」且无「已完成」伪称 |
| AC-3 回报明细 | TC-221..223 | PASS | summary / verification / 返工报告 chip 齐备；无回报节点「尚无回报（暂无账本记录）」 |
| AC-4 产出与引用 | TC-231..233 | PASS | 引用 chip 点击走 `ctx.sidebarRight.openResource(dsh-resource://file/session/…)`；未产出条目 `<span data-missing>` 不可点；需求/设计文档 chip 可开 |
| AC-5 会话跳转 | TC-241..242 | PASS | 「打开会话」→ `uiWorkspace.openSession('session-worker-n3')`；无认领节点零跳转控件 |
| AC-6 run 跟随会话 | TC-251 | PASS | 分档判定 worker/planner/null 零回归；详情内 0 个 select/listbox/combobox、无「切换 run」 |
| AC-7 只读 | TC-261..262 | PASS | 客户端 fetch 全 GET/无写端点/无旁路传输；宿主详情聚合前后状态指纹一致、GET 守卫在位、无写路由 |
| AC-8 刷新 | TC-271 | PASS | 15s 常量 + visibilitychange 在位；详情内 0 个手动刷新控件 |
| AC-9 分档不改 | TC-281 | PASS | Worker 只看自己节点 / 规划者全树 / 无关会话 null |
| AC-10 稳健 | TC-291..293 | PASS | legacy 回报与极旧载荷无 undefined/NaN/[object Object]；pruned 显示剪枝理由；认领会话结束显示「会话已结束或不在当前列表」且无跳转 |

回归与客观检查（QA 独立执行）：

| 检查 | 命令 | 结果 |
|---|---|---|
| 构建 / typecheck | `node scripts/build-dsh-goal-tree.mjs`（`DSH_CHECKOUT`） | 通过（tsc×2 + bundle + pack 0.12.0，exit 0） |
| 冒烟（含新增 4 段详情/路由用例） | `node dsh/rdd-goal-tree/tests/smoke.mjs` | all green（exit 0） |
| #1 条带套件回归 | `node .rdd/tests/goal-tree/tree-visual-qa-verify.mjs --strict` | 34/34 PASS（exit 0） |
| 证据日志 | `.rdd/tests/goal-tree/node-detail-float-verify.log` | 上述 strict 运行全文 |

## 4. 代码质量检查（硬性项）

检查范围：本次变更触及的运行时代码（`dsh/rdd-goal-tree/src/client/node-detail.tsx` 新增、`src/client/index.tsx`、`src/goaltrees.ts`、`src/index.ts`），排除测试与文档。

| # | 检查项 | 结果 | 说明 |
|---|--------|------|------|
| 1 | 构建 | ✅ 通过 | 见 §3 |
| 2 | Lint | ➖ 无配置 | 插件无 lint 配置，按规则跳过 |
| 3 | TypeCheck | ✅ 通过 | 构建内 tsc×2 零错误 |
| 4 | 函数 ≤50 净行 | ✅ 0 违规 | `ts-quality-probe`：4 文件 323 个触及函数（新增文件 53 全量计量），最长 `BridgeGateChip=49`、`digestOfEntry=45` |
| 5 | 嵌套 ≤5 层 | ✅ 0 违规 | 最深 `countNodeStatus=5` 层（=阈值内） |
| 6 | 重复逻辑抽取 | ✅ 未见新增功能重复 | 条带/详情共用 `digestOfEntry` 单一抽取；`send` 响应闭包在 `serve/serveNode/serveLiveness` 各有一份（历史既有 2 份，本次新增 1 份）——见备忘 |
| 7 | 命名规范 | ✅ 无「无意义缩写/拼音」；布尔/集合前缀见备忘 | 项目既有风格中布尔前缀长期未强制执行（同文件 #1 已验收代码有 27 处同类命名），本次不据此单独驳回；建议 PSE 统一口径 |
| 8 | 新引入循环依赖 / 跨层 | ✅ 合规 | `node-detail.tsx` 仅 `import type { GoalTreeKey } from './index.js'`（类型导入，运行期擦除，不构成运行循环）；客户端只走 HTTP，宿主只读文件系统 |

代码质量备忘（软性，不阻塞）：

- `src/index.ts` 的 `send` 响应闭包在 `serve`(:141) / `serveNode`(:202) / `serveLiveness`(:246) 三处逐字重复；建议后续抽为模块级 `sendJson(res,status,body)`（本次新增第三份，历史既有两份）。
- `node-detail.tsx` 布尔局部名 `alive`(:321)、`known`(:383)、`settled`(:558)、`pruned`(:559/:666)、`detailless`(:609) 与 Set 名 `seen`(:714) 未按 `docs/code-quality.md §2` 的 `is*/has*` 前缀 / 集合复数规范；与仓库既有风格一致（同文件历史代码同类命名 27 处、全插件源码 300 处），建议 PSE 对「规则 vs 现状」做一次统一（要么全量整改，要么更新规范），不建议单点返工。
- `node-detail.tsx` 反向往 `./index.js` 引 `GoalTreeKey` 类型（仅为复用 locale key 类型）；无运行期影响，后续可把共享 key 类型下沉到独立 types 模块。

## 5. 提交门禁：未执行提交（留集成/结案裁决）

- 本次变更集与 #1（n9）、preset-default-model 等**未提交跨归档工作树**共享同一批文件（`src/client/index.tsx`、`src/goaltrees.ts`、`src/index.ts` 同时承载 #1 改动），无法按文件干净归属单一逻辑提交；整文件 `git add` 会把无关归档改动一并夹带。
- 未创建/切换分支、未 push、未执行任何破坏性 git 操作。
- 提交范围与时机建议随集成联调/结案节点统一裁决（与 n4/n11/n12 的既有口径一致）。

## 6. 残余风险（不阻塞本节点，留集成/整体验收）

- 真实浏览器浮窗的拖动/缩放记忆、Esc 回焦、窄窗（360×420）观感、多节点浮窗并存——组件级套件不覆盖，需在真实 DSH 或 full-access 浏览器探针实测（受限沙箱 headless 浏览器不可用，见 tips 20261202T073931Z-QA-0dc5）。
- 认领会话 liveness：面板以宿主会话列表成员判定「已结束」，未接 `/rdd-goal-tree/liveness`；真实 DSH 的 `ctx.agents` 接线需实测。
- 浮窗标题不随节点标题变更（引擎无 rename 原语）；同节点地址不变，旧浮窗与新内容会 reveal 同一 tab，不崩。

## 7. 结论

**功能与质量硬性项双通过**：AC-1..10 全部用例 strict 通过（22/22），#1 零回归（34/34），构建/冒烟/类型检查全绿，函数/嵌套/循环依赖硬性项 0 违规。软性备忘已记录，提交门禁按「跨归档纠缠」留待集成/结案。可转集成联调（DEV）串联整体场景，并进入整体验收。