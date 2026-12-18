# TREE 编排和恢复

**主循环**　获授权后新桥接树在 promulgate 追加 `-AutoAdvance`。AutoMode 单独控制决策策略。查看用 status，补偿 pending_sync、检查漏派用 `delivery-bridge.cmd -Command tick -RunId <run>`。接管用 `lease -Acquire -Takeover` 再 resume。用户签字和预算门继续生效。

**派发与唤醒**　新派通过 dispatch。回执未知先核实会话。授权运行由引擎在回报后检查和推进，明确的 QA 实现缺陷可回到同任务 DEV，修复后再交 QA。常规完成只记账。阶段材料就绪、需裁定、派发失败、阻塞或未能自动处理的报告会提醒 Planner。未授权或手动派发运行保留人工处理。设计广播继续独立运行。

## 验收返工

阶段集成验收、集成联调、整体验收的失败交给 Planner 归因。在 `status.flagged_deliveries` 查看证据缺口。按当前验收节点选择一种处置。

- **验收本身有误**。缺少验证结果、遗漏引用或需要重测时用 `reclaim`。原节点回到 pending，重新认领取得新 ClaimId 后再报。同一次认领重复 report 会返回旧结果。
- **产品缺陷**。验收回报为 `failed`，或整体验收节点已结算且总结论为「不通过」时，用 `rollback` 指定受影响的任务、最早需要重做的阶段和角色。阶段验收只选本阶段已完成任务。整体验收可以跨阶段选择。保持 TREE 独占归档。

```powershell
delivery-bridge.cmd -Command reclaim -RunId <run> -NodeId <验收节点> -Reason "缺少实际验证结果"
delivery-bridge.cmd -Command rollback -RunId <run> -NodeId <验收节点> -TaskId 1 -Phase DESIGN -To CTO+UX -Reason "接口与交互约定冲突"
delivery-bridge.cmd -Command rollback -RunId <run> -NodeId <验收节点> -File rework.json
```

批量方式用 UTF-8 JSON。每个任务只列一次，可附本需求的当前裁定 `ref_entry`。文件和内联目标参数互斥。

```json
{
  "targets": [
    {"task_id": 1, "phase": "DESIGN", "roles": ["CTO", "UX"], "reason": "接口与交互约定冲突"},
    {"task_id": 2, "phase": "IMPL", "roles": ["DEV"], "reason": "空值处理导致保存失败"}
  ]
}
```

同一任务的起点可选 REQ（PM）、DESIGN（CTO、UX、QA 用例设计的任意非空组合）、IMPL（DEV）或 VERIFY（QA 复验）。设计和实现都有问题时只选 DESIGN，在理由里写清下游修复要求。设计角色汇聚并满足审查门后才进入实现。后续角色从 claim 的 `rework` 读取原因和原回报引用。

引擎先校验全部目标，再失效受影响阶段及后续验收。独立任务可并行，依赖任务在 `status.acceptance_rework.targets` 中显示 queued，等待上游完成及前序验收通过。未选任务保持原状态。中断后先查 status，修复写入或预算问题后用 `tick` 继续。全部目标完成后重新验收。可在 plan-log 和归档决策账本追溯原裁定。

## 直交

仅支持已绑定 Planner 且启用回调的 DSH 运行。宿主须加载配套插件。DIRECT_GUARD 表示需检查插件版本及守卫，DIRECT_WORKSPACE 表示会话目录不匹配，DIRECT_CALLBACK 表示需启用 notifyPlanner 并设置正数 scanIntervalMs，重启插件以启动回调。投递前校验会话目录，工具调用仅放行本次认领与回报命令、读取 input.txt、写入 output.txt。只可基于固定快照做无干扰查询或明确执行，或在隔离目录做与所有在跑任务无关的准备或开发。禁止使用共享环境、服务、仓库写入或在跑会话。Planner 必须核实独立性才可传 Independent。无法确认则暂缓。新需求、设计讨论和新增依赖走树的生长，正式新增需求走 derive。已有缺陷走返工。

```powershell
goal-tree.cmd -Command direct -RunId <run> -Role DEV -Kind query -BriefFile <快照文本> -Independent -DryRun
goal-tree.cmd -Command direct -RunId <run> -Role DEV -Kind query -BriefFile <快照文本> -Independent
goal-tree.cmd -Command direct -RunId <run> -DirectId <id> -DirectOutcome cancelled -Reason <原因>
```

Kind 可选 query、execute、prepare、develop。引擎先登记到 state/direct.json。执行者以相同 run 和 DirectId 调用 direct 认领，仅处理私有目录 input.txt，产物写 output.txt。结束用 DirectOutcome 回报 done、failed、cancelled，阻塞报 blocked，附 Reason。成功回执静默入箱，异常和一小时未确认提醒当前 Planner。失联请核实后取消。DSH 从持久记录补送，主线结束后保留运行目录直至回调完成。宿主工具守卫不覆盖外部程序或操作者手工改文件。

## 误操作恢复

通用树用 goal-tree，桥接树用 delivery-bridge。用相同目标、原因运行两步。

```powershell
delivery-bridge.cmd -Command recover -RunId <run> -NodeId <node> -Reason <原因>
delivery-bridge.cmd -Command recover -RunId <run> -NodeId <node> -Reason <原因> -PreviewVersion <version>
```

预览列出关联节点和在途会话。版本不符须重新预览。存在写入者时先冻结，确认已停止或物理隔离后再预览并在执行命令附加 `-Stopped`。中断后沿用相同目标与原因继续。记录在 state/before-*、state/recovered-*。恢复保留历史和已用额度，不撤销文件、提交、外部动作。

桥接树误报可选择当前验收节点恢复。误完结可选已完成任务的当前角色槽，核对 `invalidated_stages` 和 `retired_nodes` 后确认，受影响的验收必须重做。QA 的已完成槽按 VERIFY 恢复。若需要 QA 重做用例，使用验收返工并显式指定 DESIGN。跨任务结构依赖、下游在途工作或映射失效时须先处置影响范围。已结案纠正需用户授权并重新签署。
