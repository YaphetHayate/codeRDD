# TREE 节点执行

TREE 按派发和认领回执中的生效结论执行，按需查 decisions。专业判断留在产物，遇分歧或收到用户改动时及时回报原话和影响，由 Planner 登记共享结论。建树前 PM 和 FLOW 按 rdd-engine/references/decision-input.md 记录用户决定。 QA 保持测试先行的独立性。

只处理唤醒消息绑定的 run、node 和角色。目标缺失只查状态并核实。旧消息和设计广播不授予执行权。只有 UX 可写排版判定及方案决策。

1. 按指针选择桥接或通用树认领。手动认领无派发时省略 DispatchId。正式派发和重做的回报必须携带本次 ClaimId。仅保留无派发的首次手动认领兼容旧回报。冲突即停止。原地重做须核对新 claim_id，仍持有才继续。
2. 桥接 CTO、UX 以 `delivery-bridge.cmd -Command add-design -RunId <run> -NodeId <node> -ClaimId <claim_id> -DesignPath <归档相对路径>` 登记产物。保留审查、用户裁决和质量扫描。
3. 成功、失败、无法判断分别回报 done、failed、inconclusive，附真实路径和定位、验证结果，DEV 附质量扫描。任务 QA 在 VERIFY 回报 done 时附[测试中心回执](./testing-center.md#桥接任务的-qa-验收)。协作请求填 extras.request，阻塞填 extras.blocked。需要设计或范围变更时停止并说明原因。
4. QA 复验发现归属唯一的实现缺陷，填 failed、extras.reject_to=DEV、extras.defect=implementation，提供复现证据和验证结果。引擎按授权退回或提请 Planner 处理。
5. 阶段和整体验收失败时列出失败判据、复现证据及可能受影响的任务，由 Planner 裁定。返工时核对本次 claim 的 `rework`、最新裁定及上游产物。补报也须重新认领，旧回报保留用于审计。

```powershell
delivery-bridge.cmd -Command claim -RunId <run> -NodeId <node> -Role <role> -DispatchId <dispatch>
goal-tree-leaf.cmd -Command claim -RunId <run> -NodeId <node> -Worker <role> -DispatchId <dispatch>
goal-tree-leaf.cmd -Command report -RunId <run> -Worker <role> -ClaimId <claim_id> -CallbackFile <cb.json>
```

前两行按指针二选一。不得自行派发、修改 Flow 路由、恢复、裁定或另开 Planner。直交只用指针里的 direct 协议。
