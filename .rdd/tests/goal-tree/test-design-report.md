# 测试设计报告 — 目标树树形可视化改造（条带内联树）

- **归档**：`2026-12-07-goal-tree-display-ux`（任务 #1，桥接节点 n4）
- **需求**：`requirements/tree-visual-rework.md`（验收标准 1–9 +「影响范围」「边界与异常」）
- **整体判据**：`requirements/overview.md#整体验收判据` 第 1/2/3 条（本报告只做 #1 的子面；三判据串联属 [集成/联调] 与 [整体验收]）
- **QA 时机**：桥接 run 的 DESIGN 阶段节点（`n4`，与 UX `n3` 并行）→ **时机一：测试先行**。本会话不启动实现、不做代码质量检查、不 git 提交
- **功能归属**：复用 `goal-tree`（既有 57 条 active 用例；本需求的「DSH 条带树形渲染」是该功能的一代演进，不新建功能）
- **套件入口**：
  - 主体：`node .rdd/tests/goal-tree/tree-visual-qa-verify.mjs`
  - 适配层：`.rdd/tests/goal-tree/tree-visual-harness.mjs`（bundle 装配 + 微型 hooks 运行时 + 结构识别器）
  - 前置：先 `node scripts/build-dsh-goal-tree.mjs`（套件读 `dsh/rdd-goal-tree/lib/` 里已构建的 bundle，与 `dsh/rdd-goal-tree/tests/smoke.mjs` 同一纪律）

## 1. 功能识别与用例资产

| 项 | 结论 |
|----|------|
| 主触发功能 | `goal-tree`（复用；`dsh/rdd-goal-tree` 客户端半边的树形渲染与 CSS 注入） |
| 既有用例库 | `.rdd/tests/goal-tree/cases.json` 57 active（TC-001..TC-090，覆盖引擎原语 / 分档判定 / dispatch） |
| 本次用例数 | **31 条全部 `added`**：P0 17 / P1 12 / P2 2；positive 17 / negative 6 / boundary 8 |
| TC 编号 | 续编 **TC-091..TC-157**（按验收标准分块：091–099 回归、101–105 AC-1、111–114 AC-2、121–124 AC-3、131–133 AC-4、141 AC-5、151–157 AC-9） |
| 既有用例改动 | **零改动**（57 条逐字段比对一致；本次只追加，不删不改不弃） |
| 新增测试代码 | `tree-visual-qa-verify.mjs`（主体）+ `tree-visual-harness.mjs`（适配层） |

## 2. 需求 → 用例覆盖矩阵（无未覆盖项、无孤立用例）

| 验收标准 | 用例 | 覆盖状态 |
|----------|------|----------|
| AC-1 层级可辨（父子/兄弟关系由视觉结构表达，可从根走到任一叶子） | TC-101（DFS 前序：graft 顺序晚的深层节点落在父分支内）· TC-102（渲染标记可无损还原父子拓扑）· TC-103（链式节点归属不致漂到前一兄弟）· TC-104（根到叶可达 + 子树行连续）· TC-105（极深 depth 8 / 极宽 12 兄弟同样可还原） | ✅ 正向 + 反向 + 边界 |
| AC-2 整体可览（23 节点不需靠滚动找结构；超出须有可辨收敛手段） | TC-111（23 行一次可览，或 ≤1 次交互揭示余量并标注隐藏量）· TC-112（收敛控件激活后行数可观测变化）· TC-113（非仅靠滚动：固定高度滚动须与收敛并存）· TC-114（极深极宽可展开可收敛） | ✅ 正向 + 反向 + 边界 |
| AC-3 状态可读（五状态 + 结构类型可区分，进度分布可从结构读出） | TC-121（五状态视觉签名两两不同，pruned 仍渲染）· TC-122（goal/sub/accept/工作节点四分）· TC-123（条带计数 == 树内状态行）· TC-124（边界：全 pending 的刚起步 run 仍可读） | ✅ 正向 + 边界 |
| AC-4 视觉一致（颜色/字号/间距取自 DSH token，无第二套风格） | TC-131（零裸色值，全走 `var(--dsw-*)`）· TC-132（单一样式表 + 单一 `rdgt-` 命名空间）· TC-133（负向：不向 DSH 全局样式面伸手） | ✅ 正向 + 反向 |
| AC-5 视觉稿确认门（mockup 经用户确认后才实现） | TC-141（归档 `decisions.jsonl` 里须有 mockup 确认结论；「门禁规则本身」不算确认） | ✅ 门禁（单条，流程约束无反向面） |
| AC-6 分档不改（Worker 只看自己节点 / 规划者看全树 / 无关不渲染） | TC-091（规划者 23 行 + 待裁定提示）· TC-092（Worker 默认只见自己节点、不泄露全树）· TC-093（Worker 手动展开后同规划者）· TC-094（无关会话 null；首位无 sidecar 退化 plain） | ✅ 正向 + 反向 |
| AC-7 只读（条带不新增任何写操作） | TC-095（客户端零写原语：只读 GET、无写方法/写端点/旁路传输）· TC-096（宿主半边 GET 守卫在位、无写路由；载荷字段齐备） | ✅ 正向 + 反向 |
| AC-8 刷新（一个轮询周期内反映，现状 15s） | TC-097（15s 常量 + `visibilitychange` 立即刷新） | ✅ 边界（时间边界） |
| AC-9 稳健（中断/半写/缺字段不崩，降级可读；诚实呈现；长标题可读） | TC-151（缺 type/wake/segment/duty/lineage 降级无脏文本）· TC-152（空树零行 / 单节点一行）· TC-153（tree.json 半写不崩）· TC-154（pruned 分支 + 枯萎段落保留）· TC-155（长标题全文可悬浮获得）· TC-156（极旧载荷缺 blockedBy 不崩——交付硬化项）· TC-157（改造后空树/单节点仍不畸形） | ✅ 正向 + 反向 + 边界 |
| 影响范围（宿主半边零改动前提） | TC-096（载荷已含 id/parent/depth/status/type/claimedBy/blockedBy/wakeCount） | ✅ 事实断言 |

反向检查：31 条用例 `acceptance` 均非 null（无孤立用例）；每条验收标准至少一条正向 + 一条反向/边界（AC-5 为纯流程门禁、AC-8 为纯时间边界，符合其语义）。

## 3. 测试层级与形态

- **层级**：客户端 bundle 装配级（等价「SSR 一次 + 点击后重渲染」）+ 宿主聚合级（真 `aggregateGoalTrees`）+ 静态契约级（bundle/路由/CSS）。**不用浏览器**：本套件判定的是「结构是否可机读还原」，观感验收留给验证期的真实浏览器探针（见 §6）。
- **测试先行三约**：
  1. **绑行为不绑实现**：所有「渲染长什么样」的判定走 `tree-visual-harness.mjs`。元素树 + 结构识别器只认需求语义（谁挂在谁下面、点一下行数怎么变、颜色是不是 token），不认组件名 / class 名 / DOM 层级；改实现形态只动适配层。
  2. **实现缺席可跑**：结构面未交付时整组「待交付」（退出码 0、ERR 恒为 0），同一命令在 DEV 交付后复跑自动激活。
  3. **不得把 SKIP 当通过**：`--strict` 把交付面「待交付」升为 FAIL —— **验证期必须带 `--strict`**。
- **结构识别器接受四种编码**（需求把最终表达方式留给设计）：R1 显式父指针（`data-parent` / `data-path`）、R2 ARIA 树（`role="treeitem"` + `aria-level`，DFS 前序）、R3 语义嵌套（行元素真的互相嵌套）、R4 显式层级（`data-depth` / `data-level` / `aria-level`）。**显式拒绝**「只用行内 `padding-left` 表达深度」——那正是需求点名要淘汰的现状做法。
- **交互定位是启发式的**：展开/收敛控件靠「逐个试点可点元素，看行数是否变化」定位，不绑文案与 className；DEV 换控件形态不会误判。

## 4. 出厂自检与干跑结果（2026-12-07，实现未交付）

| 检查 | 结果 |
|------|------|
| 语法可解析 | `node --check` 两个文件均通过 |
| 装配 | 客户端 bundle 按 `window.__ModuleLoader__.load` 注册求值成功；插件面 `GoalTreeBar / WorkerNodeBar / orderOutlineNodes / apply` 齐备 |
| 干跑（实现未交付） | `PASS=19  FAIL=0  待交付=12`，退出码 **0** |
| `--strict` 干跑 | 退出码 **1**（12 条交付面转 FAIL）——证明 strict 门有效、不会被「没测到」蒙混 |
| 重复运行 | 两次结果一致；`%TEMP%` 零 `rdgt-tv*` 残留（夹具全部临时目录 + 用例内 `finally` 清理） |
| 用例库自检 | JSON 可解析；枚举合法；TC 编号无重复（88 条唯一）；`activeCount`/`deprecatedCount` 与实际一致；既有 57 条逐字段零改动 |
| 真实文件 | 未触碰业务代码、未写 `.rdd/goal-trees/`、未读 `design/` 任何内容（R13 相关只读归档根 `decisions.jsonl`） |

### 今天为绿的 19 条（改造后必须仍为绿）

TC-091..TC-097（分档/只读/刷新）、TC-101（DFS 前序）、TC-121..TC-124（状态可读）、TC-132/TC-133（单一视觉体系）、TC-151..TC-155（缺字段/空树/半写/诚实呈现/长标题）。

### 待交付的 12 条（结构面交付后激活，`--strict` 下必须转 PASS）

TC-102/103/104/105（AC-1 结构可还原）、TC-111/112/113/114（AC-2 整体可览/收敛）、TC-131（AC-4 改造后零裸色值）、TC-141（AC-5 mockup 确认留痕）、TC-156（AC-9 极旧载荷硬化）、TC-157（AC-9 改造后退化形态）。

## 5. 现状事实与风险发现（只报告，不修）

| 编号 | 类别 | 现象（改造前实测） | 处置 |
|------|------|--------------------|------|
| R-1 | 潜在缺陷（硬化项） | 客户端渲染直接读 `node.blockedBy.length`：载荷若缺 `blockedBy`（更旧宿主半边）会抛 `Cannot read properties of undefined`，与「字段缺失降级为可读呈现而非报错」不符 | 登记 **TC-156**：交付后必须转 PASS（`--strict` 下为硬门） |
| M-1 | 备忘（历史） | 既有 CSS 有 1 处裸色值：`.rdgt-lineageDead .rdgt-itemTitle` 的 `rgba(127,127,127,.5)` 删除线色（不在 `var()` 内） | 按「只看本次变更」不据此驳回；**TC-131** 在交付后要求归零（改造本就要动这块样式） |
| M-2 | 备忘（结构面现状） | 现状树是 `padding-left = depth×16px` 的平铺列表 + `max-height:240px; overflow:auto`，零结构编码 → AC-1/AC-2 面整组「待交付」属实 | 由实现补齐；测试已备好判据 |
| M-3 | 备忘（长标题） | 行的悬浮 `title` 取 `task ?? title`：若某节点只有长 `title` 而无 `task`，截断后全文不可得 | 夹具已按真实载荷形态（标题与任务同为长文本）设计；若 DEV 改为分栏显示，需保证长标题本体可悬浮 |
| M-4 | 门禁现状 | `decisions.jsonl` 8 条里只有「实现前须先出 mockup 并经用户确认」这条**规则**，尚无「某一版 mockup 被确认」的**结论** | **TC-141** 现为待交付；UX 出稿并经用户确认后应落一条 checkpoint 结论 |
| M-5 | 观察 | 条带头部计数此刻是 `◐4 ○7 ◆2 ✔4`（刻意不含 pruned），而树内 pruned 行可见（✕/线穿） | AC-3 只要求「分布可从结构读出」：TC-123 已按「树内普查 == counts」对齐；是否在头部补 pruned 计数属设计取舍，测试不预设 |

## 6. 验证期（时机二）激活须知

1. **先构建再跑**：`node scripts/build-dsh-goal-tree.mjs` → `node .rdd/tests/goal-tree/tree-visual-qa-verify.mjs --strict`。`--strict` 下任何交付面「待交付」都会被判 FAIL。
2. **适配层允许的必要修订**（属 `locator` 修订，不得弱化语义）：
   - 若实现用本文未覆盖的结构编码（例如纯 SVG 连线 + `aria-level` 组合），在 `decodeStructure` 里**扩识别器**，断言语义（父子逐边对齐）不变；
   - 若实现用了适配层未支持的 hook，套件会抛 `HarnessUnsupported` → 该组 SKIP；补齐 hooks 后复跑，**不得**为跳过而放宽断言；
   - 展开/收敛控件靠行数变化识别，不绑文案；若某设计把「概览/缩放」做成非点击式（如纯 CSS 缩放），需在适配层补对应观测手段。
3. **本套件不覆盖的面（验证期须另行补）**：
   - **真实浏览器冒烟**（观感、token 实际生效、hover 行为、深/宽树在真实视口下的可读性）：在 DSH `http://127.0.0.1:3080` 打开一条真实 23 节点 run，按整体判据 1 前半走一遍；
   - **整体判据 1/2/3 的串联场景**（看树 → 点节点 → 读结论 → 跳会话、三种会话形态、settle 后 ≤15s 同步）：属 [集成/联调] 与 [整体验收] 节点，本套件只提供 #1 子面的结构/状态/只读/刷新锚点；
   - **视觉稿门（R13）**：TC-141 若在验证期仍为「待交付」，即「实现前未经用户确认 mockup」的机械证据。
4. **不得反向解释的绿灯**：`PASS=19` 只说明「今天该绿的面没被现状带坏」，不代表 AC-1/AC-2/AC-4/AC-5 已通过——它们眼下全在「待交付」列。

## 7. 双写归档

- 功能用例库：`.rdd/tests/goal-tree/cases.json` → 88 active（既有 57 条零改动 + 本次 31 条 `added`，全部 `sourceChange=2026-12-07-goal-tree-display-ux`），写后自检通过。**注**：该文件原为 PS ConvertTo-Json 风格（CRLF + 对齐冒号），本次按 `references/test-case-guide.md` 的「UTF-8 / 2 空格缩进」规范统一序列化，内容逐字段比对确认零变化。
- 功能清单：`.rdd/tests/index.json` → `goal-tree.activeCount=88`、`lastUpdated=2026-12-07`、`lastChange=2026-12-07-goal-tree-display-ux`，`testCode` 追加两个新文件。
- 归档增量：`.rdd/changes/archive/2026-12-07-goal-tree-display-ux/tests/cases.json` → 31 条 `added`（极简时点快照）。