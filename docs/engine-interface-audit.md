# RDD 引擎接口盘点与交付链排查

2026-12-17 · 仓库工作区快照，HEAD `a9a217a`，引擎包标记 `1.5.1`。包含本地未提交改动。未核对用户机器实际加载的引擎和 DSH 插件版本。本文记录实施前的诊断和改造建议。实施情况见[交付优化清单](engine-execution-plan.md)。

## 先看结论

| 现象 | 核查结果 | 首选处理 |
|---|---|---|
| 交接到别的归档 | 已复现。省略路径和显式坏路径都会选全库名称倒序第一目录。不同归档可同时有任务 1 | 写操作和启动会话要求明确目标，坏路径立即失败 |
| 驳回后仍显示已完成 | 已分别复现路由与节点分叉、DSH 选择历史节点。另有跨阶段回退后原节点仍在执行的情况 | 桥接运行统一处理返工，DSH 按当前派发选择节点，历史裁定单列 |
| 轮换时两个 worker 都在做 | 正常第二次认领被拒。已复现新会话接手后旧会话的同角色回报仍被接受。发现重复投递窗口，未证明某次事故有两个普通认领同时成功 | 先校验本次认领身份，再统一派发、补派和轮换的去重 |
| 直交失联、另起规划者 | 当前协议允许树外直交，登记只关联会话。样本中 24 条直交登记均无节点 | 运行内委托先挂树，结果和阻塞回到同一运行的有效规划者 |

**现在就能采用的操作约定**

- 普通链单任务交接显式带 `-Archive <归档目录> -TaskId <正整数> -Role <角色>`。启动会话带 `-TaskJson <该目录下的 task.json> -TaskId <同一编号>`。先验证文件存在，并核对返回的归档、编号和标题。仅写对参数名仍无法防止错误路径回退。
- 桥接 worker 用 `delivery-bridge claim` 认领，确认成功后工作，以 `goal-tree-leaf report` 回报。不要在此之前再调一次 `rdd-flow claim`，也不要自行启动下游。收到重复指针先核对当前认领，不能因冲突改领别的节点。
- 只想排查时先看 `goal-tree status`、`goal-tree-leaf status`、明确归档的 `rdd-flow show` 和持久化记录。**桥接的默认命令就是 status，可能补派或轮换。** 手动补派前确认前一次投递结果。
- 运行内有独立交付物的协作优先走树内节点。需新需求、验收与路由时走 `derive`。已有直交先核对 `[result].roster` 与 `sessions.json`，再检查有没有具体节点、产物和回报记录。只补登记依然缺少节点。

## 1. 当前可调用接口

以 [scripts](../rdd-engine/scripts) 顶层 17 个 `.cmd` 为盘点范围。下表四个 `-Command` 枚举共 57 项，按各脚本分别计数。同名项的语义不同，未将参数组合、动作、角色或后端重复计数。

| 入口及默认行为 | 命令 | 使用边界 |
|---|---|---|
| [rdd-flow](../rdd-engine/scripts/rdd-flow.ps1) · 18 · 默认 handoff / DEV | 查询与交接 `show` `next` `validate` `handoff` `start` · 路由 `init` `add-task` `add-design` `claim` `set-route` `reject` `complete` `reopen` `deprecate` · 维护 `reentry` `check` `migrate` `version` | 归档内的任务、阶段、责任方与认领。start 生成启动材料，handoff 生成交接包。reject 写路由后还可能投递 |
| [goal-tree](../rdd-engine/scripts/goal-tree.ps1) · 16 · 默认 status / 建树默认 legacy | 结构 `start` `graft` `prune` `deps` · 轮次 `round-start` `round-end` · 执行 `dispatch` `redo` `reset` `rotate` `settle` · 治理 `status` `resume` `budget` `signoff` `conclude` | 通用树的规划者操作。直接 settle 只裁定树节点，无法替代桥接的证据核验和流转 |
| [goal-tree-leaf](../rdd-engine/scripts/goal-tree-leaf.ps1) · 4 · 默认 next | `next` `status` `claim` `report` | 通用树 worker 领活和回报。桥接也复用 report，接受回报仅代表进入 reported，仍待裁定 |
| [delivery-bridge](../rdd-engine/scripts/delivery-bridge.ps1) · 19 · 默认 status / 建树默认 wake | 启动与执行 `promulgate` `dispatch` `claim` `settle` `reclaim` `rollback` · 运维 `status` `resume` `lease` `register-session` · 决策与计划 `decide` `escalate` `replan` `conflict` `derive` `design-review` · 收尾与额度 `budget` `signoff` `conclude` | 关联归档、树、派发和规划者。claim 给 worker，其余主要给规划者。reclaim 同时服务于死认领回收和证据不合格重做 |

第五个核心入口 [start-role](../rdd-engine/scripts/start-role.ps1) 按参数组合启动或复用角色会话。支持 PM、CTO、UX、DEV、QA、EVAL、PSE、AUDITOR、PLANNER。普通任务用 `-TaskJson/-TaskId`，立项用 `-NoArchive`，直交可用 `-Handoff`，桥接传 `-GoalTreeRun/-GoalTreeNode`，通用树另有 `-GoalTreeWorker`，规划者续跑用 `-RunId`。DSH 支持 `-ExistingSessionId`。机器回执 `[result]` 包含 sessionId、父会话、血缘、运行、节点、登记情况及错误。投递成功、认领成功、回报成功、裁定通过是四个独立结果。

| 其余 12 个脚本 | 能力 |
|---|---|
| `explore`、`explore-store` | search 检索，register / persist / embed-backfill 写入、转正和补向量 |
| `tips`、`code-metrics` | add / list / target / collide / pin / unpin / supersede / migrate，scan 代码度量 |
| `openspec-sync` | enable / disable / stage / publish / sync-tasks / archive 单向导出 |
| `ux-skill-policy`、`ux-skill-install`、`sync-ux-subagents` | Resolve / Preflight / Check / Inventory / Layers，安装和同步 UX 配置 |
| `ux-mockup-rule-gate`、`visual-base-capture` | Check / SetResolution，采集视觉基底 |
| `rdd-changes`、`rdd-test` | 当前工作区新增，前者 record / list，后者 list / plan / run / history / register / update / deprecate。未假定已发布 |

**与引擎相连的服务接口**

- [DSH 插件](../dsh/rdd-goal-tree/src/index.ts#L341) 提供 `/rdd-goal-tree`、`/rdd-goal-tree/node`、`/rdd-goal-tree/liveness`，另有 `/rdd-badges`、`/rdd-lineage`。[/rdd-api](../dsh/rdd-goal-tree/src/rdd-api.ts#L758) 处理 agentPreset.list、workspace.create 和 session.create / rename / prompt / setBadges / archive。[watcher](../dsh/rdd-goal-tree/src/watcher.ts#L301) 投递账本回报及未关闭的升级事项。
- [Dashboard](../rdd-engine/dashboard/server.mjs#L617) 提供 `/api/projects`、`/api/overview`、归档详情和[各域查询](../rdd-engine/dashboard/lib/overview.mjs#L21)。写入口包括项目选择、切换、配置保存、UX 同步、预设模型校验与应用、探索缓存删除。日常任务调度以引擎 CLI 为准。

## 2. 四条异常路径

### 2.1 归档和任务怎样选错

[rdd-flow 的 Resolve-ArchivePath](../rdd-engine/scripts/rdd-flow.ps1#L333) 对不存在的路径、占位符发出警告，然后扫描 `.rdd/changes/archive` 全部子目录，按名称降序取第一项。没有当天过滤、修改时间排序、活跃任务筛选或运行归属判断。[命令分发](../rdd-engine/scripts/rdd-flow.ps1#L3294) 除 version 外先解析路径，故写操作也受影响。目录存在但内容无效是另一种情况，后续可能直接报错。

[Build-Handoff](../rdd-engine/scripts/rdd-flow.ps1#L1194) 在选定归档后先按角色筛选，再取 TaskId 或 TaskIndex，前者优先。索引跟着筛选结果变化。省略二者时可能返回多条，不能理解为“最新一条任务”。

**隔离复现**　先建 `2026-01-01-z`，再建 `2026-01-01-a`，两者都有 DEV 任务 1。运行 handoff 和 show，省略归档、传不存在的路径均返回 z，明确传 a 才返回 a。这样即使编号存在，交接也可静默落错业务目标。

另外，[start-role](../rdd-engine/scripts/start-role.ps1#L360) 省略 TaskJson 时会从实际存在的 task.json 中按路径倒序选取。[无锚 Handoff](../rdd-engine/scripts/start-role.ps1#L965) 只指向 brief，传 TaskId 却没给 TaskJson 时又可能进入归档解析。正常[桥接推送](../rdd-engine/scripts/delivery-bridge.ps1#L2017) 已传归档与节点，优先排查手工命令、普通链、缺少上下文的直交和失效路径。

### 2.2 驳回、回退与 DSH 的“已裁定完成”

需要分别核对归档里的当前责任人、节点本次执行状态、会话正在看的节点。三者今天可以不一致。

| 操作 | 实际效果与风险 |
|---|---|
| [rdd-flow reject](../rdd-engine/scripts/rdd-flow.ps1#L2834) | 改 currentOwners、phase、remark 并同步任务认领，可能向已有会话投递。没有同时重开树节点。隔离运行里直接用通用树 settle 将 CTO 节点置为 done，再从 PM reject 给 CTO，得到 DESIGN / CTO 与 n3 done 并存。该实验刻意混用了入口 |
| [bridge reclaim](../rdd-engine/scripts/delivery-bridge.ps1#L7150) | 对已回报但证据不合格的交付，可原地 redo 或剪枝重建。也处理失活认领。done 不接受 reclaim。另一条显式返工入口需要覆盖“先前已通过，后来验收推翻”的情形 |
| [bridge rollback](../rdd-engine/scripts/delivery-bridge.ps1#L7360) | 跨阶段回退需要选择目标阶段及角色。wake 分支注释期望失败节点回 pending，但[共用重开函数](../rdd-engine/scripts/delivery-bridge.ps1#L5814) 对有持有者的 reported 优先 redo。会令旧阶段继续 claimed，并消耗一次 wake |
| [DSH 选节点](../dsh/rdd-goal-tree/src/client/view-picker.ts#L49) | 读取[认领记录](../dsh/rdd-goal-tree/src/goaltrees.ts#L1455)后，按顺序取会话匹配的第一项。输入同一会话的旧 done、新 claimed，实测返回旧 done。[状态文案](../dsh/rdd-goal-tree/src/client/index.tsx#L2356) 对 done 显示“已裁定完成”，未单列的 pending 又落入“执行中” |

**独立验证**　临时工作区用 wake 和 `-NoPush` 建桥，CTO 提交 failed 后执行 `rollback -To PM -Phase REQ`。命令成功，task.json 为 REQ / PM，currentWorker 为空，PM 节点 pending，原 CTO 节点却为 claimed，段内 wake 从 1 增到 2，账本出现 `redo / wake-rollback`。此时旧 CTO 仍能提交回报。这条路径解释了残留认领，无法单独解释界面的 done。

**历史佐证**　运行 `deliver-2026-12-07-goal-tree-display-ux` 的 n4 在 `state/ledger.jsonl` 中先有失败报告 L7，再有 redo L8。L11 的人工重置理由记载回退后保留 claimed、原 QA 未收到复验指针，随后才有 L12 轮换、L13 复验。该记录与实测一致，未确定它就是用户观察到的那一次。

### 2.3 周期到顶时，重复投递、认领和回报需分开看

[普通认领](../rdd-engine/scripts/goal-tree-leaf.ps1#L1182) 在运行锁中读树、校验 pending、写入 claimed。配额按认领和 redo 次数计算，默认每段 3 次、跨段共 6 次，可由节点或运行覆盖。[自动派发](../rdd-engine/scripts/delivery-bridge.ps1#L1879) 跳过正常 claimed 和 reported，单段用尽在交接时轮换，总量用尽等待裁决。[rotate](../rdd-engine/scripts/goal-tree.ps1#L2597) 拒绝直接轮换 claimed 和 reported。单凭“同一个节点登记过两个会话”无法判定同时执行。

**已复现的错误**　通用树、wake 桥接树各测一次。A 领取后 B 普通认领得到 `NODE_NOT_CLAIMABLE`。重置、轮换、同角色 B 领取后，A 再用旧回报提交，仍得到 `accepted=true` 和 `reported`，认领文件仍写着 B。桥接实验用两个模拟 DSH 会话标识，未创建真实会话。[ROTATED_OUT](../rdd-engine/scripts/goal-tree-leaf.ps1#L1008) 在 claim 时依赖花名册，[report](../rdd-engine/scripts/goal-tree-leaf.ps1#L1334) 的持有人检查只比较状态和 Worker 标签。桥接把角色名当作该标签，A、B 同角色便难以区分。

**需继续针对实际事故核对的窗口**

1. [手动 bridge dispatch](../rdd-engine/scripts/delivery-bridge.ps1#L6487) 状态门只排除 done、pruned 和 missing，隔离实验对 reported 执行 `dispatch -DryRun -NoReuse` 成功。自动派发有更严格的状态门和推送去重。两条路径可以对同一工作给出不同决定。
2. [status](../rdd-engine/scripts/delivery-bridge.ps1#L9728) 与 [resume](../rdd-engine/scripts/delivery-bridge.ps1#L9942) 共用的 [Get-BridgeOverview](../rdd-engine/scripts/delivery-bridge.ps1#L9459) 会修复 pending_sync，resume 还登记规划者。status 可在取得租约后补派、轮换。其概览在补派前计算，返回的任务行和推送结果可能来自不同时间点。settle、reclaim、rollback 等也可自动派发。
3. [派发先调用 start-role，再记录结果](../rdd-engine/scripts/delivery-bridge.ps1#L2034)。[规划者租约](../rdd-engine/scripts/delivery-bridge.ps1#L2261) 允许同一持有者再次进入。若第二个触发器在首次结果落盘前进入，或外部调用成功后进程中断，存在重复发送窗口。另有[原地 reclaim 先发指针再 redo](../rdd-engine/scripts/delivery-bridge.ps1#L6986)，配额拒绝时旧会话可能已被通知。
4. [桥接认领](../rdd-engine/scripts/delivery-bridge.ps1#L6688) 先写树再写 flow，第二步失败会返回 `BRIDGE_CLAIM_HALF_FAILED`。回收占位 `planner-reclaim` 路径把预检结果转成 `-Steal`，而[锁内 steal](../rdd-engine/scripts/goal-tree-leaf.ps1#L1068) 只要求仍为 claimed。两个调用若都已读到旧占位，后一个可能覆盖刚取得的认领。这个并发时序尚未实测。

### 2.4 直交为什么容易脱离原规划者

[规划者指南](../rdd-engine/references/planner-guide.md#L293) 允许 EVAL、PSE 等树外直交，也允许小任务直接委托。[start-role](../rdd-engine/scripts/start-role.ps1#L1462) 对符合条件的 DSH 直交，在发起者是唯一可归属的活跃桥接运行规划者时尝试登记。多运行歧义、没有适用运行或写入失败都可继续交接。[直交指针](../rdd-engine/scripts/start-role.ps1#L999) 主要指向交接包。

只读统计本工作区 `.rdd/goal-trees` 与 `.rdd/goal-trees-archive` 下名称匹配 `deliver-2026-*` 的运行，筛选 `sessions.json` 中 `source=direct` 的条目，**24 条登记中 24 条 node 为空**。其中 `deliver-2026-12-11-ux-flow-sequencing-gates` 有 7 条，包含 QA、DEV、PM、CTO、UX。统计单位是会话登记，不能据此推算丢失回报的数量，也不覆盖从未登记的直交。

[交接协议](../rdd-engine/references/transition-guide.md#L115) 依靠指针标记或已认领的上下文识别桥接 worker。两者皆无会回落普通流转，可能继续启动角色。已有[重复规划者守卫](../rdd-engine/scripts/start-role.ps1#L1708) 面向特定归档的活跃运行，无法替缺失归属的委托确定原规划者。花名册和血缘支持查会话，DSH watcher 依靠结构化回报和升级事项通知规划者，单独登记不会产生这些事件。

引擎已有[树级 repair 节点识别](../rdd-engine/scripts/delivery-bridge.ps1#L2843)，支持无 TaskId 的工作进入 claim 和 settle。手动桥接 dispatch 仍要求映射，自动候选也只枚举特定类别。对一般委托，需要把创建、派发和回报接到同一条路径。

## 3. 接口怎么减，缺口怎么补

以下名称和状态为建议，尚未实现。优先缩小每种角色需要选择的入口，底层通用树、独立归档链和历史运行继续兼容。

| 优先级 | 对调用方做减法 | 引擎内部补齐 |
|---|---|---|
| P0 目标定位 | 去掉坏路径回退。TaskIndex 仅保留给列表浏览。把 next / show / validate 收拢到同一个查询实现，start 复用 handoff 的结果 | 统一解析 archive + taskId 或 runId + nodeId。同时提供时反查映射并验证一致。无明确目标只返回候选，不写入、不发会话。版本查询、立项和明确的批量预览保留独立语义 |
| P0 查询与调度 | status 默认只读，取消查询时补派。resume 只呈现断点。显式 tick 负责对账、修复、补派 | 所有自动触发与异常手派共用一个调度函数。旧调用方依赖 status 推进，先加只读模式并迁移轮询、规划者主循环及测试，再切默认值 |
| P0 认领与回报 | 桥接 worker 只需 claim 和 report。由运行映射推导角色，显式角色必须匹配。普通 worker 不可自行使用 Force、Steal 或代领 | 每次执行签发 attemptId 和 claimId，绑定会话或非 DSH 的认领凭据。认领、回报及回收在锁内比较当前持有人和代次。失效回报只留审计，不能推进节点 |
| P0 返工 | 桥接规划者只表达“同阶段重做、退回上游、恢复已通过工作、回收失联认领”。把 redo / reset / rotate / prune 留给状态机。阻止对活跃桥接任务绕过桥直接 reject、reopen、set-route 或 settle | 同阶段重做先验配额。跨阶段回退先撤销旧认领，让原节点等上游，重开目标角色。按依赖标记待复验范围，保留此前结论。部分写失败保存可重放操作及进度，修复前暂停相关派发 |
| P1 运行内委托 | 规划者通过统一 dispatch 委托。start-role 保留为会话启动工具。register-session 留作兼容补录。活动运行内禁止无归属转派和自行另启规划者 | 直交须在树内留痕、结束回调且不影响任何在跑工作。新功能设计、需求讨论与新增协作依赖走树的生长。详见[直交准入规则](engine-execution-plan.md#goal-模式下的直交准入与树的生长) |
| P1 阻塞与展示 | worker 复用 report 增加进展、阻塞和终结三类消息。DSH 和 Dashboard 消费同一份当前执行视图 | 阻塞带原因、所需决策、责任人、期限和最后进展，保留当前认领。超时提醒有效规划者，接管后继承待办。历史裁定、当前节点、待确认委托分开呈现 |

### 派发和回报的最小约束

1. **先决定谁有权执行。** 规划者在运行锁内复查节点、依赖、配额、当前认领和版本。对同一次执行只预留一个 dispatchId。手动重复请求返回已有派发结果。轮换或接管先使旧身份失效，再产生新一代。正常并行的不同节点互不阻塞。
2. **再投递。** 预留落盘后释放锁再启动会话。按同一 dispatchId 记录发送、确认和认领。宿主创建成功而回执丢失时先查证，不能确认时标记待核实，避免盲目重建。推送运行时故障不能直接视为 worker 已死。
3. **回报必须匹配认领。** report 校验 runId、nodeId、attemptId、claimId 和持有人。相同事件重试返回原结果。旧会话、旧轮次或角色不符时不改变当前状态。可借鉴工作区 [change-set 的绑定校验](../rdd-engine/scripts/change-set.mjs#L39)，由引擎生成统一的执行标识。
4. **回报必须有人接。** 运行内委托先创建可跟踪的树内记录，派发失败仍能从树上重试。worker 需要协作时回报请求，由规划者调整计划。结果和阻塞持久化到运行，回调当前有效规划者，保留原发起人。普通直交不阻断现有工作，需要新增阻断依赖时纳入计划。
5. **页面必须能说明当前在做什么。** 优先匹配显式派发和有效认领，其次显示待裁定报告。多个当前项并列展示，历史节点单列。pending、等上游、已驳回待重做、执行中、待裁定各有明确文案。界面同步展示任务阶段、当前责任人、执行轮次、退回原因和下一个动作。

### 建议先锁定的回归用例

| 用例 | 改造后应满足 |
|---|---|
| 两个归档同日同编号、路径错误、归档迁移、TaskId 与索引冲突 | 明确失败或只列候选，任何归档均无意外写入，无会话启动 |
| 对同一 pending 并发手派和自动补派，宿主成功后丢回执 | 仅一个有效派发。结果未知时可查、可恢复，不会自动开第二个会话 |
| A、B 同角色并发认领普通节点和回收占位节点 | 仅一位成功，后者无法覆盖已更新的持有人 |
| 第 3 次唤醒后返工、第 6 次唤醒后再请求重做 | 前者只换段一次，后者等待裁决。拒绝重做时原会话未提前收到指针 |
| B 接手后 A 迟报，同会话旧轮次迟报，当前结果重复提交 | 前两者无状态变更，当前结果只处理一次 |
| QA 驳回给 DEV，DEV 修复后再交 QA | QA 等待期间无执行权、不扣 wake。DEV 重开，QA 复验只触发一次，历史报告仍可查 |
| 同会话旧 done 加新 claimed，或 reset 后只剩旧绑定 | 优先展示当前项，不把未认领显示成执行中，也不让旧完成态覆盖返工 |
| 直交多运行歧义、阻塞、无回报、请求转派、规划者接管 | 歧义时不发。树上可见来源、去向和处置人。未处理事项可恢复，不另起独立交付链 |
| 重复查询 status，认领第二步失败，回退后写路由失败 | 查询无调度副作用，写入失败可对账重试，恢复前不重复派发 |

## 4. 实际验证范围

- 已运行 [接口文档对账测试](../rdd-engine/tests/test-interface-doc-alignment.ps1)，32 项断言全部通过。它检查命令枚举、文档、默认形态等，不覆盖上述跨命令时序。
- 归档选择、普通领用冲突、旧会话回报、跨阶段 rollback、混用 reject 在临时项目中验证。桥接建树关闭自动推送，手派只用 DryRun。DSH 用仓库的 pickGoalTreeView 函数和合成数据验证。实际运行样本仅读文件。
- 未启动真实 worker，未实测 DSH 多会话并发投递和用户当时的 UI。追查某一次双派时，按 runId、nodeId 和时间关联 `bridge.json` 的 pushes、`sessions.json`、`state/claims/<node>.json`、`state/tree.json`、`state/ledger.jsonl` 与 `plan-log.jsonl`。认领文件只保存当前绑定，不能凭最终快照还原两个并发认领的先后。
