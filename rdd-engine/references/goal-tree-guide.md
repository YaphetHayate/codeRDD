# Goal-Tree 协议（goal-tree-guide）

> **定位**：树形长程任务循环引擎能力的**唯一权威协议**。规划者 循环协议、worker 派发契约、恢复流程、审计与保留策略均以本文档为准。
>
> **适用场景**：任意角色遇到长程任务（根因调查、批量审计、深度评估等需要多轮"派发 → 回写 → 再规划"的场景）时，启动一次 goal-tree run。
>
> **与现有体系的关系**：与 task.json 平铺流转、explore 探索链**三重正交**（目录 / 命令 / 数据零共享）。goal-tree 不替代 rdd-flow 的需求流转——它是角色在执行某条任务**期间**可用的执行引擎。
>
> **与 rdd-flow 的受控交汇（交付编排）**：`delivery-bridge.cmd`（见 `planner-guide.md`）作为第三组件黑盒编排两侧公开 CLI，将归档任务集颁布为 run 节点并同步 task.json 生命周期。交汇只经桥接协议：goal-tree 核心命令不感知桥接（对 run 目录内的 `bridge.json` / `planner-lease.json` 零读写），两侧语义互不渗透；非桥接 run 的行为与交汇引入前完全一致。

---

## 节点标识（NodeId）与 run 标识（RunId）

- **NodeId**：树内节点的稳定短标识，格式 `n<十进制序号>`（`n1`、`n2`…）。`n1` 恒为 `start` 创建的根节点（`-GoalRoot` 模式下 type=goal）；`graft` 新节点按建树顺序单调递增分配，**永不复用**（剪枝后序号不回收）。三个获取口：`graft` 返回值 `data.grafted[].id` / `status` 的 `data.nodes.{pending|claimed|reported|done|pruned}` 清单 / 消费面 `next` 的可领清单。一切节点寻址（deps / dispatch / settle / prune / redo / rollback）都以 NodeId 为准。
- **根节点（`n1`）**：start 创建的树的根。树视图每行显示「编号 · 标题」（`{node.id} · {node.title}`）；`-GoalRoot` 模式且未传 `-Title` 时根标题默认为字符串 "goal"（故根行常显示 `n1 · goal`——传 `-Title` 可换成有意义的名字）。type=goal 的根是目标锚而非工作单元：承载 `-GoalFile` 目标全文，不可 claim / 不可 dispatch（`GOAL_NODE_NOT_DISPATCHABLE`）/ 不入依赖；第一层子任务经 `graft -Parent n1` 挂根下；conclude 以根为锚时要求全部直接子节点终态。非 `-GoalRoot` 的根为普通节点，可作工作单元（无 `-Title` 时标题默认 "root"）。
- **RunId**：run 的稳定标识，正则 `^[A-Za-z0-9][A-Za-z0-9._-]*$`；一个 run 对应 `.rdd/goal-trees/<run-id>/` 一个目录（目录名清单 = 全部 run）。桥接 run（delivery-bridge promulgate）固定 `deliver-<归档名>`。

## 节点依赖（depends_on）与 ref 指针

节点 schema 含两个透传字段（旧 tree.json 读取时自动规整为空值）：

| 字段 | 形态 | 语义 |
|------|------|------|
| `depends_on` | 节点 id 数组（默认 `[]`） | **显式依赖边**——排序约束，与 parent（结构分解）正交；跨分支依赖（面板↔风格）父子表达不了 |
| `ref` | opaque 字符串 ≤128 | 交付指针（如 `deliver-bridge` 的 `<归档名>#<TaskId>`）；引擎不解释 |

**门禁**：claim 前置"依赖全满足"，满足判定 = 全部目标 `status ∈ {done, pruned}`。**pruned 视为满足 + 显式警告**（prune=义务解除，可见不静默）；未满足时 claim 报 `NODE_BLOCKED_BY_DEPS` 并附阻塞源清单。`next` 排除阻塞节点、单列 blocked 组。已 claimed 的在途节点不受后加依赖回溯影响。

**机械校验（双入口，不静默接受）**：graft 与 `deps` 命令都跑全图 DAG 校验——环形 / 自依 / 目标不存在 / 层级越界一律**原子拒绝**，统一错误码 `DEP_GRAPH_INVALID`（消息内以 环形 / 自依 / 目标不存在 等前缀区分具体判据；wake 形状边只落 WBS 容器层，槽位不存边——`DEP_LAYER_MISMATCH`）。`deps` 变更限开放轮内（与 graft 纪律对齐）；**remove 命中 promulgate 落账的裁定边（`state/adjudicated-deps.json`：需求依赖 / 审查 override / 合并重定向）须 `-UserVerdict <用户裁决原文>` 硬门**（`DEP_ADJUDICATED`——静默拆除会解除需求级排序门）。

**审计**：`state/deps-log.jsonl` 只追加，每变更一行 `{event: dep-add|dep-remove, node, target, round, at}`（graft 声明的依赖同样入账；裁定边的 remove 额外携带 `verdict` 字段 = 用户裁决原文）。桥接 run 的 `delivery-bridge status` 另有树-桥依赖对账（`deps_integrity`）：裁定边在活树缺影即警示。

**渲染**：树形 outline 节点行阻塞标记（`⏸[阻塞源]`）；status / resume / 轮快照（round-NN.md）/ 结案报告（final-report.md）含「依赖关系」区，未满足依赖明显标记。

**声明方式**：

```powershell
# graft 时：任务条目字段（depends_on 数组 / ref 字符串），或 CLI 级默认（对整批生效，条目级优先）
[{"title":"面板A","task":"...","ref":"arch#2","depends_on":["n3"]}]
& "$rdd\scripts\goal-tree.cmd" -Command graft -RunId <id> -Parent n1 -TasksFile <path> [-DependsOn "n3,n4"] [-Ref "<=128"]

# 运行中维护（规划者）
& "$rdd\scripts\goal-tree.cmd" -Command deps -DepAction add    -RunId <id> -NodeId n5 -On n3
& "$rdd\scripts\goal-tree.cmd" -Command deps -DepAction remove -RunId <id> -NodeId n5 -On n3
& "$rdd\scripts\goal-tree.cmd" -Command deps -DepAction list   -RunId <id>
```

> 双面白名单同步（硬性实现约束）：goal-tree.ps1 与 goal-tree-leaf.ps1 各自实现节点白名单（claim/report 会整节点重写），两面的 `depends_on`/`ref` 必须同步——leaf 写路径抹掉字段 = 依赖门禁静默失效。goal-tree-verify 有专门 TC 断言字段经 claim/report 后存活。

---

## 目标根节点（type=goal）

`start -GoalRoot -GoalFile <路径>` 以**目标根模式**建 run：根 n1 变为 `type=goal` 的目标节点——承载原始需求（title=标题、task=描述，经文件通道防编码损伤），是整棵树的**终局锚点**而非工作单元。不带开关时 start 与旧版逐字节一致（回归锚）。

| 维度 | 语义 |
|------|------|
| 创建入口 | **仅** `start -GoalRoot -GoalFile`（成对出现；graft 载荷声明 `type=goal` 报 `GOAL_GRAFT_FORBIDDEN`） |
| 认领 | 永不可认领——leaf claim 报 `GOAL_NODE_NOT_CLAIMABLE`（-Steal 同拒）；`next` 清单与 `pending_all` 排除 goal 节点 |
| 依赖 | 不参与 depends_on 两侧：依赖 goal 或 goal 依赖他者均报 `DEP_GOAL_FORBIDDEN`（graft 全图校验 + deps add 双侧预检） |
| 终局 | conclude achieved 以 goal 为锚时，"锚点须 done"替换为"**全部直接子节点终态**（done/pruned）"，未达报 `ANCHOR_NOT_DONE` 附非终态清单；R4 沿用 |
| 结案呈现 | final-report 含「根目标达成状态」区（原始需求标题 + 各子需求节点终态） |

> 桥接 run（delivery-bridge promulgate）固定以目标根模式建树：goal 根=归档原始需求，一级子节点=PM 拆分的子需求链头（ref 绑 `<归档名>/<需求文档路径>`）。非桥接 run 的根 n1 无 type，行为不变。

---

## 双接口分权

引擎提供两个物理隔离的 CLI：

| 面 | CLI | 使用者 | 能做什么 | 不能做什么 |
|----|-----|--------|---------|-----------|
| **管理面** | `goal-tree.cmd` | 规划者 会话（发起长程任务的角色） | start / graft / prune / settle / redo / reset / conclude / round-start / round-end / deps / status / resume / **dispatch（为 pending 节点拉角色会话，见 §dispatch 派发命令）** | 不产生证据回调（不采证） |
| **消费面** | `goal-tree-leaf.cmd` | 子代理 worker | next / claim / report / status（本节点） | 物理上无法改动树结构（CLI 硬编码字段白名单，只更新本节点 claim/status 字段） |

> 调用约定与 rdd-flow 相同：`$rdd` 指向 rdd-engine 目录（见 `task-routing.md`），输出 UTF-8 JSON。

---

## 运行数据布局（文件为唯一权威）

```
.rdd/goal-trees/<run-id>/            # gitignore，不入版本库
├── manifest.json                    # 预算 / 终局 / 引用范围(-RefRoots)
├── state/
│   ├── tree.json                    # 权威树快照（写前 .bak + 写后 read-back；损坏自动回退 .bak）
│   ├── ledger.jsonl                 # 回写账本（只追加；坏行隔离到 .corrupt，不静默丢行）
│   ├── ledger.jsonl.corrupt         # 隔离区（保留原始坏行文本）
│   ├── round-log.jsonl              # 轮日志（只追加；每轮 start/end 两行制）
│   ├── deps-log.jsonl               # 依赖变更审计（dep-add/dep-remove 逐行）
│   ├── dispatch-log.jsonl           # 派发审计（dispatch 逐行；status dispatches 段数据源）
│   └── claims/                      # 认领边车（逐节点 worker×dsh 会话绑定，供状态条 join）
├── .lock                            # 每 run 一把互斥锁（所有写原语；持有者崩溃后 60s 可被接管）
└── report/
    ├── rounds/round-NN.md           # 每轮人类可读快照
    └── final-report.md              # 结案报告（三种终局均产出）
```

**节点生命周期**：`pending → claimed → reported → done`（或任一状态 `→ pruned`，剪枝级联整棵子树）。
已 `reported` 的节点**永远不可被重新消费**——claim 只接受 `pending`；这是"中断恢复不重复消费"的机械保证。

**回写账本条目**（`ledger.jsonl` 每行一条）：

```json
{
  "entry_id": "L1",
  "round": 1,
  "node_id": "n2",
  "worker": "w1-db",
  "reported_at": "2026-09-02T09:10:00Z",
  "callback": { "node_id": "...", "verdict": "...", "confidence": 0.85, "summary": "...", "citations": [{"ref": "...", "locator": "..."}], "next_suggestion": "...", "extras": {} },
  "validation": { "status": "valid|downgraded|invalid", "notes": [], "confidence_clamped": false, "range_check_failures": [], "verdict_downgraded": false }
}
```

---

## 规划者 循环协议

一次标准 goal-tree 的完整循环：

```
1. start          创建运行（根目标节点 n1 + 预算 + 引用范围；`-GoalRoot -GoalFile` 时 n1 为 type=goal 目标根，见上方「目标根节点」）
2. round-start    开第 1 轮
3. graft          在选定父节点下颁布子任务节点（首批通常挂在 n1 下）
4. 派发 worker    按下方「worker 派发模板」扇出子代理，每个 worker：
   next → claim → 干活（读证据）→ report（结构化回调）
5. 整合           阅读 ledger 本轮新条目，逐个决策：
   - 证实/有用        → settle（reported → done）
   - 证伪/无关        → prune（附理由，级联子树）
   - 需要下探         → graft 新子节点
6. round-end       收轮（落 round-NN.md 快照，记录 summary/decision）
7. 判定            达标 → conclude achieved（锚点节点须 done；type=goal 锚=全部直接子节点终态）
                   预算尽 → conclude budget_exhausted（引擎校验预算确实耗尽）
                   空间尽 → conclude space_exhausted（树无 pending+claimed）
   否则 → 回到 2
```

**轮次纪律**：树生长（graft）与消费（claim/report）都只发生在**开放轮内**。每轮恰好一对 `round-start` / `round-end`；漏收轮会被 `status` 体检暴露为"悬挂轮"。

**预算**（start 时声明，引擎机械强制）：

- `max_rounds`：轮数上限，超出时 `round-start` 报 `ROUNDS_EXCEEDED`
- `node_width`：单父节点子节点数上限，超出时 graft 报 `WIDTH_EXCEEDED`
- `max_nodes`：全树节点数上限，超出时 graft 报 `NODES_EXCEEDED`
- `wake_max`：**段唤醒上限**（默认 3；节点级 `wake_max` > run 级 budget > 3）。段满不是死点——push 门自动轮换（见下节）。
- `wake_total_max`：**跨段唤醒总量上限**（默认 6；节点级 > run 级 > 6）。触顶 = 真裁定点（升级用户 / 拆分回 PM / 带债放行 / 提额），claim/rotate/push 三门同拒 `WAKE_TOTAL_EXCEEDED`。
- "达标即停"类智能判定**留给 规划者**——引擎只管机械终局前置

**唤醒两层模型与段轮换（wake-rotation，引擎 1.3.0）**：

- 节点携带 `segment`（会话世代，默认 1）/ `wake_count`（段内）/ `wake_total`（跨段单调；存量节点按现有 wake_count 起算）。徽章 `[k/K]·s<N>`。
- **段满轮换（自动、零人工）**：push 门（delivery-bridge auto-dispatch）识别段满且总量有余量 → `goal-tree rotate`（段+1、段计数清零、wake_total 保留、ledger `type=rotate`、plan-log `progress/wake_rotation`）→ 强制新同角色会话（禁复用）+ 交接包（上一段轨迹尾 3 条 + 报告摘要 + 新会话契约）。重做波内 redo 撞段配额自动落 reset 走同一路径。
- **手工轮换**：`goal-tree.cmd -Command rotate -RunId <id> -NodeId <n> -Reason <原因>`（planner 提前换会话用——不必等段满；仅交接点可用：claimed/reported 拒 `ROTATE_NOT_AT_HANDOFF`；总量触顶拒 `WAKE_TOTAL_EXCEEDED`）。
- **旧会话退役**：服务过旧段的会话（roster 行 segment < 节点当前段）claim 拒 `ROTATED_OUT`，复用解析同判排除——上下文新鲜度就是轮换的全部意义。

**运行期预算扩展（planner-budget-extend）**：预算耗尽且工作未完时，可经 `budget` 命令**只增**扩展——`goal-tree.cmd -Command budget -RunId <id> -SetMaxRounds <n> [-SetNodeWidth <n>] [-SetMaxNodes <n>] [-SetWakeMax <n>] [-SetWakeTotalMax <n>] [-SetReuseMax <n>] -UserVerdict <用户裁决原文>`（`-SetReuseMax` = dispatch 会话复用重入上限，默认 3，见 §dispatch 会话复用）。硬门与纪律：

- **人工审批硬门**：`-UserVerdict`（用户裁决原文逐字）就是批准记录本体——无记录不执行（缺省报 `BUDGET_VERDICT_MISSING`；与桥接派生 confirm 同形）。裁决逐字落 `state/budget-log.jsonl`（append-only 审计）。
- **只增不减**：每个目标值必须**严格大于**现天花板（`BUDGET_RAISE_ONLY`）——mid-run 下调会让在途状态压线、闸门失效。
- 扩展即生效：graft / round-start 自动解锁；`conclude -Outcome budget_exhausted` 的诚实门按**新**上限重挂（`BUDGET_NOT_EXHAUSTED`）。
- 结案后的 run 拒绝扩展（`RUN_CONCLUDED`）——先规划后花钱，结案不追认。

**终局**（三种均为正常终结，均产出 final-report.md）：

| 终局 | 机械前置 | 语义 |
|------|---------|------|
| `achieved` | `-AnchorNodeId` 指向的节点 status=done（type=goal 锚：全部直接子节点终态） | 最终目标达成 |
| `budget_exhausted` | 轮数或节点数预算确实耗尽 | 诚实报告当前最佳进展，**不伪造完成** |
| `space_exhausted` | 树无 pending 且无 claimed 节点 | 任务空间耗尽 |

预算未耗尽时调用 `budget_exhausted` 会被引擎拒绝（`BUDGET_NOT_EXHAUSTED`）——诚实性由引擎背书。

**预算耗尽后的续作（跨 run 承接）**：优先评估 `budget` 命令**同 run 获批扩展**（见上节——上下文/节点连续性最好）；确需换 run 时开**新 run**（新 RunId、重新声明预算）承接未完成工作——开工前先读旧 run 的 `report/final-report.md` 与 `state/ledger.jsonl` 摘要**继承上下文**，未完成的工作按新树重新 graft（节点/状态不迁移，reported 永不可重复消费）。旧 run 目录**永不迁移、永不删除**（审计资产），随时 `status -RunId <旧>` 回查；全部 run 清单 = `.rdd/goal-trees/` 目录名。「新 run 看不见旧记录」不是引擎行为——是没去读旧目录。

---

## 回调契约（引擎强制）

worker 的 `report` 必须提交固定核心 schema（引擎机械校验，领域字段进 `extras` 透传不校验）：

| 字段 | 类型 | 约束 |
|------|------|------|
| `node_id` | string | 必填，须为本人 claimed 的节点 |
| `verdict` | enum | 必填：`done` / `failed` / `inconclusive` |
| `confidence` | number | 必填 ∈ [0,1]；越界**截断**并记入 notes |
| `summary` | string | 必填非空，**≤600 字符**（超长报 `SUMMARY_TOO_LONG` 拒收） |
| `full_report` | string | 可选：完整发现的文件路径（repo 相对或绝对）；提供时必须存在，否则报 `FULL_REPORT_NOT_FOUND` 拒收 |
| `citations` | array | 必填：`[{ref, locator}]`；ref 必须落在声明范围内 |
| `next_suggestion` | string | 必填（允许空串） |
| `extras` | object | 可选，领域字段透传 |

**上下文预算（B2 通道分离，硬约束）**：`summary` 只装判定层——verdict、confidence、关键时间戳、≤3 条核心发现、`full_report` 指针。完整调查过程/数据表/逐行证据**必须**写进 run 目录下的文件（约定 `report/workers/<node-id>.md`），经 `full_report` 引用。worker 的最终消息同样 ≤10 行摘要——它会被完成通知全文推送给 规划者，长文本走消息 = 上下文压力直传。规划者 侧读取纪律：settle/嫁接默认只读 summary 层；verdict 冲突或某细节是判定支柱时才按指针打开 full_report（pull 模型）；**node.task 禁止复述上游发现**，只引用账本条目（如"依据 L1/L3"）。

**引用范围（RefRoots）**：start 时声明允许引用的 repo 内根路径（`,` 分隔；`.` 表示全仓库）。report 时的机械判定：

- ref 是 repo 相对路径且落在某根下 → 采
- ref 是相对根的路径（如 `plane/logs/x.log`）或带 repo 根前缀的全路径 → 引擎**机械归一**后采（PoC 教训下沉）
- 含 `..` 穿越 → 拒
- 其余 → **拒采**并原样记入 `range_check_failures`（不静默丢弃）

**降级规则**（不破坏运行）：

1. 结构不符（缺字段 / verdict 非法 / citations 非数组…）→ 账本记 `invalid` 条目，节点**不流转**（保持 claimed，可重报或 `-Steal` 回收）
2. confidence 越界 → 截断 + 记 notes → `downgraded`
3. 越界 citation 拒采 → 记 `range_check_failures` → `downgraded`
4. 拒采后无有效 citation 且 verdict=done → **降级为 inconclusive** → `downgraded`

**协议误用**（非回调质量问题）直接报错退出、不记账：重复 claim、非持有者 report、对非 claimed 节点 report、无开放轮操作等。

---

## worker 派发模板

给每个子代理的派发 prompt 模板（宿主扇出时逐 worker 填充）：

> **两种派发形态**：角色会话型（下文 §dispatch 派发命令，拉 preset 角色会话，适用于 PM/CTO/UX/DEV/QA/AUDITOR/EVAL/PSE 承接的任务）与本模板的宿主扇出型（调查角色族卡片嵌入，适用于 data-prep 等无 preset 的卡片角色）。同一 run 内可混用；派发形态是运输方式，claim/report 消费契约两侧一致。

> **角色卡嵌入点**：组装派发 prompt 时，按节点任务的承接性质取对应角色卡（调查类任务见 `rdd-engine/references/investigation-roles.md` 总览表 → `investigation-roles/<role-id>.md`）整卡嵌入本模板第 2 步之前，或按路径引用——worker 按卡中方法预设执行、按卡中交付 schema 回写（extras 结构与附录 A / 角色卡一致）。规划者不即兴改写卡内容；方法变更走权威文件同步（先权威后卡）。

```text
你是 goal-tree「<run-id>」的 worker，标签 <worker-label>。按以下硬顺序工作：

1. 领任务（一次只领一个节点）：
   & "$rdd\scripts\goal-tree-leaf.cmd" -Command claim -RunId <run-id> -NodeId <node-id> -Worker <worker-label>
   失败（NODE_NOT_CLAIMABLE）说明该节点已被他人领走：改用 -Command next 重新挑一个 pending 节点。

2. 执行节点 task 描述的调查任务。证据只允许读取以下范围（越界引用会被引擎拒采）：
   <ref-roots 列表>

3. 回写（结构化回调，写入临时 JSON 文件后用 -CallbackFile 提交，避免命令行转义问题）：
   {
     "node_id": "<node-id>",
     "verdict": "done|failed|inconclusive",
     "confidence": 0.0~1.0,
     "summary": "<≤600 字符：结论 + 关键时间戳 + ≤3 条发现>",
     "full_report": "report/workers/<node-id>.md（完整发现的文件，先写文件后引用）",
     "citations": [ { "ref": "<范围内文件路径>", "locator": "<行号/时间窗等定位>" } ],
     "next_suggestion": "<建议的下一步下探方向>",
     "extras": { <领域字段自由透传> }
   }
   & "$rdd\scripts\goal-tree-leaf.cmd" -Command report -RunId <run-id> -Worker <worker-label> -CallbackFile <cb.json>
   注意：完整调查过程（数据表、逐行证据、方法细节）写进 full_report 文件，summary 超过 600 字符会被
   SUMMARY_TOO_LONG 拒收。你的最终回复消息同样保持 ≤10 行摘要——全文只存在于文件里。

4. 回读输出的 validation 字段：invalid 时按 reasons 修正后重新 report；downgraded 属正常入账。
   你不能也不需要修改树结构——claim/report 之外的任何树变更都由 规划者 负责。
```

## dispatch 派发命令（planner-tree-dispatch，管理面）

**语义**：为**通用 run**（模块 / 运维任务——树后无 task.json 归档）的一个 pending 节点拉起角色会话。**角色 × 任务 × 节点三绑定**：`-Role` 与 `-NodeId` 显式指定，任务**不是参数**——取自节点本身（graft 写入的 title/task，单源）注入 worker 指针（`start-role -GoalTreeWorker` 模式，免归档解析；三后端一致）。worker label = 角色小写，派发指针规定新会话第一动作 = `goal-tree-leaf claim`，与消费面契约无缝衔接。

**前置门（与 leaf claim 同源，提前确定性反馈）**：开放轮（`NO_OPEN_ROUND`）→ 节点存在（`NODE_NOT_FOUND`）→ 非 goal 根（`GOAL_NODE_NOT_DISPATCHABLE`——目标根是终局锚不是工作单元）→ 非 WBS 容器（`CONTAINER_NODE_NOT_DISPATCHABLE`——type=sub/accept 是需求分解层，不可派发，其角色槽才可）→ 恰 pending（`NODE_NOT_DISPATCHABLE`——卡死 claimed 由下一 worker `claim -Steal` 回收；reported 等你 settle/prune）→ 依赖满足（`NODE_BLOCKED_BY_DEPS`——避免拉起一个第一动作必失败的会话）。

**工单文件通道（dispatch-brief-file）**：dispatch 在锁内把节点完整工单（title + task 全文）落盘 `state/briefs/<node-id>.md`，以 ASCII 路径经 `-TaskBriefFile` 传给 start-role——goal-tree → start-role 一跳跨 cmd.exe 参数重解析，富文本走 CLI 有静默损伤风险（同一纪律：graft `-TasksFile` / report `-CallbackFile` / start `-GoalFile`）。写入失败降级回 360 字符内联 brief（fail-soft，dispatch 不因运输失败而死）。claim 响应的 node 视图仍是全文正典读；指针消息中的预注入副本在 claim 被拒时作废（改领以 `next`/claim 返回为准）。`-DryRun` 亦写该文件（内容幂等，不动审计与节点状态）。

**审计与可见性**：真实派发（非 `-DryRun`）逐行落 `state/dispatch-log.jsonl`（node/role/worker/round/exit/at），status 新增 `dispatches` 段（total/failed/逐节点末次派发）+ 失败派发告警——这是通用 run 的"谁被派去哪个节点、何时"观测面（桥接 run 的对应物 = bridge pushes 账）。锁为两段式：校验持锁 → 释放后拉会话（dsh HTTP 调用不占 run 锁）→ 短锁记账；并发派发同一节点的竞态由 leaf claim 串行化（后者收 `NODE_NOT_CLAIMABLE` 按 next 清单改领）。

**会话复用（dispatch-reuse-from-node）**：`-ReuseFrom <nodeId>` 把本节点的工作指针**投进源节点 claims 边车绑定的存活会话**而非开新会话——典型场景是 QA 测试先行（设计阶段写用例的 done 节点 → 验收节点 `-ReuseFrom` 回原 QA 会话，上下文连续）；`-ReuseFrom <本节点>` 则是断链重推 / reset 后重锚的自复用形态。**节点寻址是刻意设计**：会话 id 由引擎从边车（claim 真相）解析、规划者只想 NodeId。门禁链：源节点存在（`REUSE_SOURCE_NOT_FOUND`）→ 边车有 `dsh_session_id`（`REUSE_SOURCE_NO_SESSION`）→ 运行级重入预算（`REUSE_REENTRY_EXCEEDED`——本 run 内该会话成功复用次数已达 `budget.reuse_max`，默认 3，只增不减经 `budget -SetReuseMax` + `-UserVerdict`）→ 探活**仅认 alive**（dead/unknown 一律 `REUSE_SESSION_DEAD`，unknown 永不作复用裁决；复用意图绝不静默降级开新会话）。投递经 start-role `-ExistingSessionId`（仅 dsh 后端，其余后端 `SESSION_REUSE_UNSUPPORTED` 硬拒）；成功才在 dispatch-log 落 `reused_from_node`/`reused_session_id`（失败不计数）。角色与目标节点不同不拒绝，但响应置 `reuse.role_match=false` 并在 next_step 提示核对。status 的 `reuse_hints` 段（advisory，只提示不自动）：pending 节点存在**同角色 done 上游依赖**且其边车绑定存活会话时给出可复制的 `-ReuseFrom` 建议——单次 status 最多探活 3 个（HTTP 探针有成本），任何探测失败静默降级为不提示。

**边界**：桥接 run（`deliver-<归档名>`，promulgate 颁布）不适用本命令——阶段闸门/冲突门/task.json 锚定归 `delivery-bridge dispatch` 承载（桥接面的会话复用走其自身的 task×role 花名册，两套互不可见）。`-DryRun` 零副作用（不落审计、节点不动；复用解析与探照常执行供预览）。CLI/Plus/dsh 三后端经 start-role 自动选择；Plus 需 `-EmployeeId`。

## 宿主 workflow 扇出模板

子代理的拉起是宿主能力（如 DSH `workflow` 的 `agent()` 扇出）。规划者 每轮：
1. `goal-tree-leaf.cmd -Command next -RunId <id>` 拿 pending 节点清单
2. 对每个节点组装上述派发模板（`workflow` 的 `pipeline`/`parallel` 钩子逐节点扇出 worker）
3. 全部 worker 返回后，`goal-tree.cmd -Command status -RunId <id>` 查看本轮回写与校验状态
4. 按「规划者 循环协议」第 5 步整合

```javascript
// workflow 扇出示意（每轮调用一次；结果汇入 规划者 整合）
await pipeline(pendingNodes, [
  async (node) => agent(renderDispatchPrompt(runId, node), { label: `w-${node.id}` }),
]);
```

---

## 恢复流程（任意一轮中断后）

新 规划者 会话凭状态文件恢复，三步：

1. **定位断点**：`goal-tree.cmd -Command resume -RunId <id>`
   - 报告悬挂轮（round-start 未配 round-end）→ 继续派发剩余 pending，或直接 round-end 收轮
   - 报告下一轮编号；预算尽则提示走 budget_exhausted
   - 列出 claimed（可能死 claim，用 `goal-tree-leaf claim -Steal` 回收）与 reported（待 settle）
2. **核对健康**：`goal-tree.cmd -Command status -RunId <id>` 全量体检
   - read-back / tree.json 损坏自动从 .bak 回退（丢失窗口 ≤ 最近一个写原语）
   - ledger 坏行自动隔离到 `.corrupt`（原行保留）
   - 悬挂轮、未 settle 节点、死 claim 全部显式列出
3. **继续循环**：从 规划者 循环协议的对应步骤续跑。已回写节点不会重复消费（claim 只接受 pending；reported/done 永不可再 claim）。

**锁**：所有写原语互斥（每 run 一把 `.lock`）。争用时引擎独占重试 10s 后报 `LOCK_TIMEOUT`——调用方退避重试即可；持有者崩溃遗留的锁 60s 后被自动接管。

---

## 命令速查

### 管理面（goal-tree.cmd）

```powershell
# 创建运行（RefRoots 必填；预算默认 5 轮 / 宽 4 / 30 节点）
& "$rdd\scripts\goal-tree.cmd" -Command start -RunId <id> -Goal "<长程目标>" -RefRoots "<repo相对路径,...>" -CreatedBy <角色> [-MaxRounds 5] [-NodeWidth 4] [-MaxNodes 30] [-Notes "..."]

# 开轮 / 收轮（收轮自动落 report/rounds/round-NN.md）
& "$rdd\scripts\goal-tree.cmd" -Command round-start -RunId <id>
& "$rdd\scripts\goal-tree.cmd" -Command round-end -RunId <id> -Summary "<本轮整合摘要>" -Decision "<continue|conclude...>"

# 颁布子任务（-TasksFile 推荐，避免中文/引号经命令行转义；数组元素 {title, task, note?, depends_on?, ref?}）
& "$rdd\scripts\goal-tree.cmd" -Command graft -RunId <id> -Parent <nodeId> -TasksFile <path> [-DependsOn "<id,...>"] [-Ref "<=128"]

# 依赖维护（add/remove 限开放轮；环形/自依/目标不存在原子拒绝）
& "$rdd\scripts\goal-tree.cmd" -Command deps -DepAction add|remove|list -RunId <id> -NodeId <nodeId> -On <targetId>

# 派发（planner-tree-dispatch：为 pending 节点拉一个角色会话——角色×任务×节点三绑定；
# 任务取自节点单源注入 worker 指针；worker label = 角色小写；前置门与 claim 同源；
# 真实派发（非 -DryRun）落 state/dispatch-log.jsonl 审计，status dispatches 段透出）
& "$rdd\scripts\goal-tree.cmd" -Command dispatch -RunId <id> -NodeId <nodeId> -Role <PM|CTO|UX|DEV|QA|EVAL|PSE|AUDITOR> [-ReuseFrom <nodeId>] [-SessionLabel <标签>] [-EmployeeId <uuid>] [-DryRun]
#   -ReuseFrom <节点>：指针投进该节点边车绑定的存活会话（跨节点上下文续用 / 断链重推；
#   死会话/未知活性一律拒；重入预算默认 3，budget -SetReuseMax 只增不减调整）

# 剪枝（级联子树，理由必填，入审计）
& "$rdd\scripts\goal-tree.cmd" -Command prune -RunId <id> -NodeId <nodeId> -Reason "<证伪/放弃理由>"

# 确认整合（reported → done）
& "$rdd\scripts\goal-tree.cmd" -Command settle -RunId <id> -NodeId <nodeId> [-Note "<整合结论>"]

# 结案签字（conclude-signoff 硬门：conclude 前必须有用户签字，见下节）
& "$rdd\scripts\goal-tree.cmd" -Command signoff -RunId <id> -Action prepare                 # 取 digest + 8 位短码（呈用户）
& "$rdd\scripts\goal-tree.cmd" -Command signoff -RunId <id> -Action sign -UserVerdict "<用户原话>" -Nonce <短码>
& "$rdd\scripts\goal-tree.cmd" -Command signoff -RunId <id> -Action status                  # 查签字是否仍与当前内容一致

# 终结（三终局；achieved 需 -AnchorNodeId 且该节点 done；三种 outcome 都需有效签字）
& "$rdd\scripts\goal-tree.cmd" -Command conclude -RunId <id> -Outcome achieved -AnchorNodeId <nodeId> -Summary "<结案摘要>"
& "$rdd\scripts\goal-tree.cmd" -Command conclude -RunId <id> -Outcome budget_exhausted -Summary "<诚实进展>"
& "$rdd\scripts\goal-tree.cmd" -Command conclude -RunId <id> -Outcome space_exhausted -Summary "<...>"

# 体检 / 恢复
& "$rdd\scripts\goal-tree.cmd" -Command status -RunId <id>
& "$rdd\scripts\goal-tree.cmd" -Command resume -RunId <id>
```

### 消费面（goal-tree-leaf.cmd）

```powershell
& "$rdd\scripts\goal-tree-leaf.cmd" -Command next   -RunId <id> [-Limit <n>]   # -Limit 缺省 0 = 不限（截断只作用于 pending 组；blocked 组恒全量）
& "$rdd\scripts\goal-tree-leaf.cmd" -Command claim  -RunId <id> -NodeId <nodeId> -Worker <label> [-Steal] [-OnBehalfOf <label>]
& "$rdd\scripts\goal-tree-leaf.cmd" -Command report -RunId <id> -Worker <label> -CallbackFile <path>   # -Callback 仅建议纯 ASCII 短串
& "$rdd\scripts\goal-tree-leaf.cmd" -Command status -RunId <id> [-NodeId <nodeId>]
```

**角色标签回退（role-label fallback，写时补 `duty`）**：wake 形状 run 里，`graft` 的任务条目若声明了 `role` 却未显式给 `duty`，新节点自动落 `duty = role.Trim().ToLower()`；`goal-tree-leaf claim` 对**已存在的**「有 role、无 duty」节点（早于本次补齐的存量 payload / 手工 graft 节点）在认领时同样补写 `duty`——与桥接自动槽 graft 时即设 duty 的行为对齐。两处同一谓词、同一规范化，且仅在 `manifest.shape = wake` 生效：容器（`type=sub/accept`）永不带 duty（结构层），legacy 形状 run 的数据模型与行为逐字节不变，显式 `duty` 恒优先于 role 回退。**对齐后果（预期收敛，非回归）**：这类节点 claim 后 `duty` 已有值，因此 `redo/reset -Duty <同角色>` 由「换段 +1」变为「不换段」（同 duty = 同一职责段；强制换段走 `rotate`），`-Duty <不同角色>` 仍换段；redo 账本的 `duty` 字段由 `null` 变为角色小写（消费者按 `type=redo` 跳过）。插件显示层另有 `duty → role` 的回退兜存量节点（状态文件不手改，装新版插件刷新即正确显示）。

**身份门（planner-claim-guard）**：claim 的会话绑定（边车 `dsh_session_id`）语义是「执行这条命令的会话」，而插件条带的 worker 视图与 dispatch/repush 的会话复用都以它作真源。因此**执行者是本 run 规划者会话**时（`state/planner.json` 的 `dsh_session_id`），claim/steal 必须显式 `-OnBehalfOf <label>` 声明代跑，否则硬拒 `PLANNER_CANNOT_CLAIM`——认领是 worker 自己的第一动作，规划者要动节点走 dispatch/reclaim。**代跑声明不占用 worker 身份**：边车 `dsh_session_id` 落 null、执行者另记 `actor_session_id` + `on_behalf_of`（留痕但不劫持 worker 视图，也不成为重推的复用目标）。规划者会话不存在或非 dsh shell（`planner.json.dsh_session_id` 为 null）时本门不生效（纯 CLI / legacy run 逐字节不变）。

### 错误码约定

`0` 成功（含回调被拒收但已降级记账：`accepted=false`）；`1` 校验/前置失败（usage）；`2` 运行或节点不存在；`3` 锁超时/状态损坏（read-back 失败、tree.json 与 .bak 均不可解析）。

---

## 结案签字（conclude-signoff）

`conclude` 是引擎**唯一不可逆终局**：`manifest.state=concluded` 之后没有任何 reopen（`resume` 只回 "Nothing to resume"），验收结论事后被用户推翻时，剩余路径只有"新建一棵树"或删除 run 目录重建（销毁审计）。因此 `conclude` 前置一道用户签字硬门：

| 步骤 | 命令 | 说明 |
|------|------|------|
| ① 准备 | `signoff -Action prepare` | 打印内容摘要（binding）与 8 位短码；**不落盘** |
| ② 呈用户 | — | 规划者把摘要与短码原样呈用户，明确问"是否同意结案"；**禁止代签/代拟用户原话** |
| ③ 落签 | `signoff -Action sign -UserVerdict "<用户原话>" -Nonce <短码>` | 用户原话逐字记录；短码必须等于**当前**内容的短码（旧短码即拒，防"签了旧内容"） |
| ④ 结案 | `conclude ...` | 校验签字存在、未消费、digest 与当前内容一致，通过后才翻转 manifest |

**签字绑定内容**（canonical v1：run_id / scope / manifest.state / goal / 每个节点的 id·type·role·status·depends_on；桥接 run 另加 archive_rel、`tests/integration-acceptance.md` 整文件 sha256、验收状态、任务 `(id, lifecycle)` 表、阶段 `(id, 验收点状态, 设计审查状态)` 表）。签署后任何一项变化 → `SIGNOFF_STALE`，必须重新呈用户。一次签字只授权一次结案（成功后落 `consumed_at`）。

**产物与错误码**：tree run 落 `<run>/state/signoff-conclude.json`；bridge run 落 `<归档>/signoff/conclude-<runId>.json`，并向归档决策账本追加 `kind=signoff`（decider=user）条目。错误码：`SIGNOFF_MISSING` / `SIGNOFF_VERDICT_MISSING` / `SIGNOFF_NONCE_MISMATCH` / `SIGNOFF_STALE` / `SIGNOFF_CONSUMED`；库缺失时 `SIGNOFF_LIB_UNAVAILABLE`（fail-closed，结案不放行）。

> **信任边界（明示）**：签字是**同意记录与审计工件**，不是密码学证明——规划者与用户同机同权限，理论上可代写文本。此门保证的是"结案不会顺手发生、内容不会被悄悄调包、用户看到了什么有据可查"。需要不可伪造时，得换用户自持密钥（HMAC/GPG），不在本机制范围。

## 审计与保留

- **审计三件**：轮快照（round-NN.md）+ 结案报告（final-report.md）+ 账本（ledger.jsonl，含全部 invalid/downgraded 原始回调与越界引用记录）全部落在运行目录
- **版本库留痕**：`.rdd/goal-trees/` 整体 gitignore（与 `.rdd/changes/` 惯例一致）。需要入库的结论由 规划者 将结案摘要记入发起会话产物（如归档文档或探索缓存）
- **保留策略**：引擎不强制清理。建议：结案运行保留 final-report.md + rounds/ 供追溯，空间紧张时可删 state/*.bak 与 .corrupt（账本本体建议永久保留）
- **并发规模**：锁为每 run 粒度，worker 数量不受引擎限制；写原语均为秒级，10s 锁超时足以应对常规扇出
