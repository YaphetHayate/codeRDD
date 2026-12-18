# 决策文件

## 需求裁定

TREE 由当前 Planner 统一登记影响其他角色的用户结论和已经确认的共享约定。专业判断留在设计和交付物。Worker 从派发和认领回执获取生效结论，无需逐条登记或反复查询。发现分歧或直接收到改变需求的用户指令时，及时用现有回报渠道说明原话、受影响节点和原因，必要时填 extras.conflict 或 extras.blocked。Planner 用既有冲突机制协调，仅暂停受影响节点。涉及用户取舍时先取得结论，再退回设计。如结论改变需求或验收标准，安排更新需求文档并复验相关产物。

~~~powershell
$bridge = "$rdd\scripts\delivery-bridge.cmd"
& $bridge -Command decide -Kind checkpoint -RunId $run -RequirementId skill-versioning -Topic rejection-state -File ".rdd/tmp/ruling.json"
~~~

~~~json
{"decision":"驳回后候选仍然开放，允许修改后再提交","userVerdict":"驳回后仍是候选，可以再编辑","reason":"统一审批与编辑行为"}
~~~

需求 ID 取归档内 requirements/<id>.md 的文件名去掉 .md。使用稳定的议题名。用户裁定保留 userVerdict 原话，Planner 权限内确认的共享约定省略此字段。用返回的 entry.entry_id 引用结论。修订时必须在文件中用 refEntry 引用该议题当前 D 编号，修改用户决定还必须附新的用户原话。旧编号失效后先核对现行依据。若 D25 是归档里已有的无议题用户 checkpoint，核实范围后 Planner 可在新议题文件中只写 {"refEntry":"D25"}，引擎沿用其结论并保留来源。

~~~powershell
& $bridge -Command decisions -RunId $run -RequirementId skill-versioning
& $bridge -Command decisions -RunId $run -RequirementId skill-versioning -Topic rejection-state
~~~

按需查看当前目录，指定议题可读生效条目的依据。旧提案和采纳记录仅留在归档 decisions.jsonl，既不唤醒 Planner，也不影响任务结算。

## 把结论交给返工角色

审查中有需要统一裁定的 blocking 项时，在该 finding 上写 requires_decision=true。Planner 确认后在同一项填 decision_ref，例如 D25，再提交审查。引擎在退回前校验编号属于该需求且仍有效。涉及多个需求时按各自文档拆分发现，分别绑定。普通缺陷直接按既有流程修复。

已有 C 编号冲突可用 conflict -Action resolve -ConflictId C1 -RefEntry D25 引用现行结论。跨需求冲突先分别登记适用结论，再用 -Ruling 说明协调结果。rollback 和 reclaim 可带 -RefEntry 校验返工依据，原有节点状态条件继续适用。派发读取该需求的当前结论，认领回执提供全文。已在执行的节点由 Planner 安排核对，旧消息不能覆盖新裁定。

## 建树前与 FLOW

建树前由 PM、FLOW 由当前责任角色记录用户决定。用 -Archive $archive 替代 -RunId $run，建树前 PM 在文件中附 "role":"PM"，FLOW 根据绑定推导身份。需求文件已建立时带 -RequirementId 和 -Topic。无具体需求的归档决定使用下面的检查点形式。直交不能登记。

## 归档检查点与专用决策

以下无议题的检查点形式保留给需求文档建立前或归档整体的决定。已有明确需求的决定按上节登记。排版门和自动模式的专用记录继续使用各自的命令。

在项目根使用 Windows .cmd 入口。保留 DSH_SESSION_ID，不需要修改执行策略。正文写入独立的 UTF-8 JSON 文件，路径可含空格，调用时加引号。归档路径和节点编号由命令行传入。

~~~powershell
& "$rdd\scripts\delivery-bridge.cmd" -Command decide -Kind checkpoint -Archive $archive -File ".rdd/tmp/pm-001.json"
~~~

~~~json
{"role":"PM","checkpoint":"首版范围","background":"首版需要离线可用","options":["离线","联网"],"decision":"离线","reason":"用户确认使用环境没有网络"}
~~~

FLOW 按会话绑定校验归档和角色。TREE 中的专用排版记录继续由 UX 按认领写入。

| 命令 | JSON 字段 |
|---|---|
| decide -Kind checkpoint | 必填 checkpoint、decision。可选 role、reason、background、options |
| decide -Kind layout_trigger | 必填 requirementId、layoutScope（structural 或 component）。可附 decision、reason、background、options |
| decide -Kind layout_decision | 必填 requirementId、decision。可附 checkpoint、reason、background、options、layoutScope（仅 structural） |
| decide -Kind auto | checkpoint、decision、ruleId |
| decide -Kind resolution 或 overturn | checkpoint、decision、refEntry |
| escalate | checkpoint、decision，可附 ruleId |

节点级命令仍需在命令行传 -RunId 和 -NodeId，可在文件中附 inputs、basis、risk。文件字段均为字符串，只有 options 使用字符串数组，每一项完整保留。选择文件后不能混用命令行正文字段。内联形式继续兼容简单参数。用户确认后再写入决定，成功返回 data.entry。

rdd-flow.cmd -Command init 的标准输出为单个 JSON 对象。data.lineage.state 表示 recorded、existing、no-env、optout、failed 或 unavailable。成功登记时 rootSessionId 表示会话根，plannerFirst 表示是否由规划者先发起。异常警告仍可写入标准错误。
