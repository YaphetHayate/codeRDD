# 背景输入 · goal-tree 手动 graft 节点显示「?」（duty 缺失）

> 用途：单独立项修复的需求背景输入。来源：规划者对 moleme 项目 `deliver-2026-12-02-worktime-coins-life` 树的只读排查（2026-12-08）。修复源码在 codeRDD（插件 `dsh/rdd-goal-tree` + 引擎 `rdd-engine`）。

## 1. 问题现象
goal-tree 交付树（DSH 条带 / 桥接视图）中，部分节点的角色名显示为「?」。实例：moleme `deliver-2026-12-02-worktime-coins-life`（51 节点）里 6 个工作节点 n26/n27/n29（UX 回写）、n46（CTO 回写）、n47/n51（UX 补完）显示「?」。

## 2. 根因（三层叠加）
1. **显示层**：插件 `roleLabel(node)` 只读 `node.duty`，`duty` 为空即返回「?」，**不回退 `node.role` / `node.claimed_by`**。
   - 源：`dsh/rdd-goal-tree/src/client/index.tsx` `roleLabel`（`const duty = node.duty ?? ''; return duty === '' ? '?' : duty.toUpperCase()`）。
2. **数据层（通用路径不补 duty）**：
   - 通用 graft 默认 `duty = $null`（`rdd-engine/scripts/goal-tree.ps1` ~L1951 `$gNodeDuty = $null`，仅当 TasksFile 条目显式带 duty 才设）。
   - 通用 leaf claim 只设 `claimed_by = $Worker`，**不设 duty**（`rdd-engine/scripts/goal-tree-leaf.ps1` `Invoke-Claim` ~L1110）。
3. **对照（桥接路径会补 duty）**：桥接自动物化的角色槽在 graft 时设 `duty = role.ToLower()`（`rdd-engine/scripts/delivery-bridge.ps1` ~L5851 / L10961 / L8809）。所以桥接自动建的正常节点有 duty，规划者**中途手动 graft** 的节点没 duty。

**结论**：桥接自动槽自带 duty；规划者手动 graft 的回写/补完节点（经 `goal-tree dispatch` 派发）只带 role 不带 duty，通用 graft/claim 不从 role 补 duty，插件又只认 duty → 显示「?」。

## 3. 证据（节点字段对比，moleme tree.json）
| 节点 | role | duty | claimed_by | 来源 |
|---|---|---|---|---|
| n3 / n16（正常） | cto / qa | cto / qa | CTO / QA | 桥接自动物化角色槽 |
| n26 / n46 / n51（?） | ux / cto / ux | **空** | ux / cto / ux（小写） | 手动 graft + goal-tree dispatch（dispatch-log 有记录） |

- 结构容器（goal/sub/accept：n1/n2/n5/n8/n11/n14/n17/n20/n30/n32/n36/n48）duty 本就空，属结构层，应显示类型标记（◎/▤）而非「?」——若容器也显示「?」属另一显示问题，需一并核对。

## 4. 影响范围
- 任何桥接 run 中**规划者手动 graft 且未显式带 duty** 的节点（中途回写/补完/派生手工节点）都会显示「?」。非 moleme 独有，是通用机制缺口。
- 不影响节点实际执行/结算（duty 仅用于显示与 wake 段记账）；纯显示缺陷，但误导用户以为节点角色未知。

## 5. 复现
1. 任一桥接 run，规划者 `goal-tree graft -Parent <容器> -TasksFile <含 role 无 duty 的条目>`。
2. `goal-tree dispatch -NodeId <新节点> -Role UX` → worker `goal-tree-leaf claim -Worker ux`。
3. DSH 条带桥接视图看该节点角色芯片 → 显示「?」。

## 6. 修复方向（建议，供 PM/CTO 裁定）
- **A 插件治本（推荐）**：`roleLabel` 在 duty 空时回退 `node.role`（再回退 `claimed_by`），全大写显示。兼容历史数据，任何有 role 的节点不再「?」。
- **B 引擎治本**：通用 graft/claim 在 duty 空且 role 非空时自动 `duty = role.ToLower()`，与桥接槽行为对齐。
- 建议 A+B 一起治本；存量 run 数据靠 A 即可正常显示，**不必手改引擎状态文件**（R15）。
- 容器「?」（若存在）单独核对类型标记渲染。

## 7. 验收建议
- 手动 graft（role 有、duty 无）节点在条带/桥接视图显示正确角色名（非「?」）。
- 桥接自动槽、容器类型标记、wake 段记账不回归。
- 存量含「?」节点的 run（如 moleme 该树）刷新后正常显示。
- 既有 goal-tree 测试套件全绿；新增「duty 空回退 role」断言。

## 8. 边界 / 注意
- moleme 用的是其自身安装的插件/引擎副本；改 codeRDD 源后需重新打包并安装到 moleme（及任何受影响项目）才生效。
- 引擎参考版本：codeRDD rdd-engine 1.5.1（行号为排查时近似定位，立项后以现读源码为准）。
- 纯显示/数据补全缺陷，不涉及树结构变更或写路径扩张。
