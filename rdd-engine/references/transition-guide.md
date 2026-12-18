# 角色交接协议

> **定位**：所有 RDD 角色在完成产物后、引导下一角色时的标准流程。
> 上游角色（PM/CTO/UX/QA）完成归档后**必须**按本协议执行交接，不走"直接告知用户输入斜杠命令"的捷径。
> 下游角色（DEV/CTO/QA）按本协议识别三种入口，统一以 handoff packet 为上下文边界开工。
>
> **路由单一真源**：流转状态（当前处理角色、任务生命周期）只存在于 task.json，一律通过 `rdd-flow` CLI 读写。需求/设计文档是内容工件——任何角色都有权阅读，但只有作者角色有维护义务，**文档不承载流转字段**。存量归档中已有的「当前责任人」视为废弃历史痕迹，一律以 task.json 为准，无需回改。

---

## 模式检测

RDD 有三种运行环境，交接行为不同。**判据链由 `start-role.ps1` 在脚本层按固定顺序读取**——agent 不自行判断模式：

| 判断条件（按序） | 模式 | 说明 |
|---------|------|------|
| `RDD_RUNTIME=app` | **app-driven**（Plus） | 运行在 Plus 应用内（opencode server 由 Plus 启动并注入该 env），脚本走 Plus 后端调 `/api/rdd/handoff` |
| `DSH_WEB_URL` 非空 | **dsh-driven**（dsh Web GUI） | 运行在 dsh 会话内（harness 向 shell 子进程注入该变量），脚本走 dsh 后端经 `/api` 载波自动建会话 |
| 两者均未设置 | **self-driven**（CLI） | 独立终端窗口跑 opencode，脚本走 CLI 后端开新 wt/PowerShell 窗口 |

> `DSH_WEB_URL` 的值即 dsh Web GUI 本地服务地址（如 `http://127.0.0.1:3080`），dsh 后端直接以它为请求基地址（可用 `-DshUrl` 覆盖）。判据链顺序固定：`RDD_RUNTIME` 优先，保证 Plus/CLI 语义不变，也避免 Plus 环境变量泄漏进 dsh shell 时走错分支。

> **判据演进**：旧版用 `.rdd/roles.json` 是否存在判断——但装了 Plus 后 `roles.json` 永久存在，导致用户用 CLI 时 agent 仍误判为 app-driven。现在 `roles.json` 降级为"Plus 能力声明文件"（存储角色配置），**不再决定交接分支**；真正的判据是 `RDD_RUNTIME` / `DSH_WEB_URL` 判据链，它精确反映"当前这次会话从哪个入口发起"。
>
> `RDD_RUNTIME=app` 由 Plus 在启动 opencode server 时注入（`server.py` 的 `create_subprocess_exec` 传 `env`），子进程链继承，所以 agent/脚本都能读到。`DSH_WEB_URL` 由 dsh harness 向 shell 子进程注入（Web GUI 服务地址）。独立 CLI 窗口两者皆无人注入 → 自动 self-driven。

---

## 上游协议（4 步硬流程）

适用于 PM 归档需求、CTO/UX 归档设计、QA 归档测试用例后的"引导下一步"。

### Step 1 — 推进 task.json 路由

将已完成产物的需求行路由推进到下一处理角色，调用 `rdd-flow set-route` 一步完成：阶段内收窄不传 `-Phase`（如 `set-route -To "UX"`），跨阶段切换显式 `-Phase`（如 `set-route -To "DEV" -Phase IMPL`，owners 与 phase 原子更新）。**不修改任何文档侧的流转字段**——文档是内容工件，路由状态只活在 task.json；存量归档中已存在的「当前责任人」字段已废弃，以 task.json 为准。完整命令参考见 `rdd-engine/references/task-routing.md`。

> phase-model：阶段白名单（REQ→DESIGN→IMPL→VERIFY）硬约束 `currentOwners ⊆ PhaseRoles[phase]`；`advance` 已移除，流转统一 `set-route`。

### Step 2 — 运行 next，展示可流转角色

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\rdd-flow.cmd" -Command next -Format markdown
```

将输出的可流转角色列表展示给用户。

**阶段与"可同时开始"分组（上游交接并行感知）**：`next` 的输出已把这两件事机械派生好——`roles[].phases` 给出每个角色所处的阶段，`parallelGroups[]` 给出**同阶段可同时开始**的角色集（markdown 里是 `**同阶段并行组…**` 段，每行形如 `- 阶段 DESIGN，可同时开始：CTO、UX —— 任务 #1`）。展示可流转角色时**必须明确标出阶段与"可同时开始"的分组**（例："阶段 DESIGN，可同时开始：CTO、UX、QA"），**不要**把三个角色当成互不关联、按字典序排列的角色块。名单与顺序**照抄 `next` 输出**，不增删、不凭记忆改写——并行组由 task.json 的 `currentOwners` + `phase` 每次现算，agent 不自行推导名单、不白名单先验；单角色路由 / IMPL 阶段没有并行组，就按单角色展示（对"谁能并行"的陈述必须与 `next` 输出一致）。

### Step 3 — 推荐角色 + 请求用户确认

根据 `next` 输出的 roles 和当前流程状态，推荐目标角色并请求确认：

```
建议进入 <角色>，有 N 个待处理任务。
是否确认进入？
```

**并行分支（`next` 输出 `parallelGroups` 时优先）**：同阶段可同时开始的角色集已在 `parallelGroups` 里（典型：DESIGN 阶段 CTO / UX / QA）。推荐时按组呈报并给三选项，由用户决定：

```
<roles> 都在 <phase> 阶段，可同时开始——同时交全部（N 个）、任选子集、还是逐个交？由你定。
```

**不默认并行（R15）**：用户答"同时交全部"才在 Step 4 对所选角色**循环**调用 `start-role.cmd -Role <角色> -TaskId <n> -TaskJson <归档/task.json>`（各角色独立会话，共享同一 task.json 指针）；答"任选子集"只交所选的那几个；答"只交 X"/"逐个交"就只启动 X 或按顺序逐个启动——**绝不替用户拉起其余角色**。无并行组时按上面的单角色话术原文推荐，行为不变。

> 与下方重入分支并存：先按并行组呈报可同时开始的角色集；本角色在集内时，本角色的入口是 `/new` 重入新会话（不经 `start-role`——避免 single-point-session-reuse 把指针投回本会话），其余角色照常交。

**单条深耕模式下的重入分支**：CTO/UX/DEV 一次会话只深耕一条需求。归档单条后若 `next` 显示**本角色**仍有 `taskCount > 0`（其余待处理需求），优先推荐**重入本角色**（新会话）处理下一条，而非直接交下游：

```
本次需求已闭环。<本角色> 还有 N 条待处理，建议 /new 开新会话继续本角色处理下一条；
若希望先推进已就绪的下游任务，也可选择进入 <下游角色>。
```

仅当本角色已清空，或用户主动选择推进下游时，才按正常下游推荐。

### Step 4 — 用户确认后，调用交接脚本

无论哪种运行模式，上游 agent **统一调用交接脚本**，由脚本按判据链（`RDD_RUNTIME` → `DSH_WEB_URL` → CLI）自动选择后端：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\start-role.cmd" -Role <目标角色> -TaskId <n> -TaskJson <归档/task.json>
```

> app-driven 模式下还需 `-EmployeeId <uuid>`（目标角色对应的员工，从交接包/路由取）。脚本会 POST 到 Plus 的 `/api/rdd/handoff`，由 Plus 创建对话并自动驱动目标角色。
> dsh-driven 模式下无需任何额外参数：脚本经 dsh 现有 `/api` 载波建会话并投递 B2 指针消息（`-EmployeeId` 属 Plus 语义，dsh 分支显式忽略）。

**脚本行为按后端分支**：

#### CLI 后端（判据链均未命中）

脚本开启新 Windows Terminal 窗口（检测不到 `wt.exe` 时降级为 PowerShell 窗口），用 `opencode --prompt` 预填 `/rdd-<角色> ...` 入口命令。用户在新窗口按回车发送即进入角色。**同会话切换已废弃**——上游长对话会污染下游上下文。

#### Plus 后端（`RDD_RUNTIME=app`）

脚本 **不开外部窗口**，而是 POST 到 `127.0.0.1:8000/api/rdd/handoff`：Plus 创建该员工的新对话，发送指针消息（`请处理 .rdd/changes/archive/<name>/ 下的需求。`），由 `agent_mode` 绑定的角色 SKILL 拉起 handoff 开工。若目标员工当前有进行中的会话，handoff 进入服务端 FIFO 队列，待当前会话结束自动启动。脚本收到 200 返回即完成交接。

> Plus 后端不可达（连接失败）时，脚本打印警告并降级到 CLI 后端开窗，确保用户不被阻塞。

#### dsh 后端（`DSH_WEB_URL` 非空）

脚本 **不开外部窗口，也不需要 `-EmployeeId`**，而是复用 dsh 现有 `/api` 载波四连发：`agentPreset.list` 预检 preset 存在性 → `workspace.create {path}` resolve-or-create 项目 workspace（realpath 规范化，幂等）→ `session.create {workspaceId, agentPreset: rdd-<角色>, parentSessionId?}` 创建会话并入账 workspace（session-group-root：**以规划者为折叠中心**——规划者发起的会话（桥接 worker / 独立直交 / 规划者先行立项的 PM）一律挂在规划者会话下（**规划者子组**），PM 组下只剩规划者一行，折叠规划者即收起其下全部会话、而规划者自身始终可见；无规划者的 4 步流程组头 = 创建该归档的 PM 会话——`rdd-flow init` 在 PM 会话内执行时登记 `.rdd/lineage.json` 的需求根，`start-role` 只读、**首个锚定交接不改根**；规划者先行立项时记录根 = 规划者会话（intake-origin 边车）。直交只有显式 `-TaskJson` / `-TaskId` 才算锚定——非规划者无锚直交挂发起会话并以 `[!]` 附修法（规划者发起的直交不出现该警告），**绝不落「最新归档」兜底**；`-NoArchive` 立项 PM 在非规划者上下文建为顶层组头（自身即未来需求根）；`-NoLineage` 显式顶层逃生阀。**分组结果以 `session.create` 回显为准**（回执确认），交接叙述四态如实报告：已归入需求组 `<归档名>` / 已归入规划者子组 / 挂在发起会话下 / 本次会话未分组：`<原因>`；注册表读写失败只警告、不阻断交接）→ `session.prompt` 发送指针消息（B2 语义）。preset 按命名约定 `rdd-<角色小写>` 绑定，miss 时报错并列出可用 preset。新会话直接出现在 Web GUI 侧栏的项目 workspace 文件夹内（cwd-only 创建不进任何 workspace 账，只会落入侧栏底部的 Ungrouped 区）；指针消息被接受即自动驱动目标角色跑完整个 turn——全程无手动建会话/选 preset 操作。

失败回退：业务错误 → 报错退出（含服务端错误码）；dsh 不可达（服务未启动/超时/403）→ 报错 + 打印人工指引（侧栏手动建会话选 preset + 指针消息全文）；create 成功但 prompt 失败 → 报错 + 打印指针消息，可点开侧栏已有会话手动粘贴。**不降级 CLI 开窗**（Web GUI 用户面前开本地终端窗无意义）。

> **会话复用（single-point-session-reuse）**：dsh 下 `start-role` 对**同任务×同角色**的存活原会话自动复用——判定门全条件：dsh 后端 ∧ 任务作用域（`-TaskId` + 可解析 task.json）∧ 未显式传 `-ExistingSessionId` ∧ 无 `-GoalTreeRun` 桥接标记 ∧ 未给 `-NoReuse` ∧ 锚点探活为活 ∧ 未触重入上限。命中即把指针投回原会话（保留其完整上下文，第 4 步照常调用即可，无需任何新参数）；未命中照常新建。会话锚点存于归档边车 `session-anchors.json`（新建会话即写锚、复用投递成功计数 +1、回退新建重锚清零）。**重入上限**默认 3、任务级可覆盖：触顶时 start-role 输出裁决点四出口（升级用户 / `-NoReuse` 换新会话 / 豁免 / 提额）并退出——提额/豁免经 `rdd-flow reentry` 子命令（`-RaiseTo`/`-Exempt` + `-UserVerdict`，裁决入 decisions.jsonl）。完整打回循环（QA reject 打回 → 原会话重做 → 再交 QA）中 dev/qa 各只占一个会话；`-NoReuse` 为强制新建的逃生开关（新会话仍会重新锚定）。CLI/Plus 后端无此行为（保持现状）。

> **DryRun**：`-DryRun` 在 dsh 分支打印模式/基地址/preset 与三个 RPC payload，不发送。
>
> **重要**：app-driven 模式下，agent 的职责到"调用脚本"为止。不越权直接加载目标 SKILL、不宣布上下文边界——这些由脚本 + Plus 接管。dsh-driven 同理，由脚本 + 目标角色 preset 接管。

### goal-tree 模式分支（桥接 run）

> 本小节是 4 步硬流程的**模式变体**，不是新协议；上方 4 步原文对其零改动。仅桥接 run（规划者经 `delivery-bridge promulgate` 颁布的交付 run）内的 worker 会话命中。

**判据（双通道，命中任一即桥接 run）**：

1. **指针消息标记**：入口指针（A0 CLI 预填 / B2 应用层指针）尾部带 `goal-tree-run=<RunId> node=<NodeId>` 标记段——`start-role` 的可选参数 `-GoalTreeRun/-GoalTreeNode` 由桥接 dispatch/自动推送注入，三后端同构；不传时消息逐字节与旧格式一致。A0/B2 的指针模式识别按前缀语义匹配，容忍该可选后缀。
2. **claim 上下文**：本会话经 `delivery-bridge -Command claim` 认领了当前任务节点（含手工开窗认领场景）。

> **任务目标段（2026-09-20 dispatch-task-goal-anchoring）**：桥接指针消息在主体与标记段之间可含可选目标段——` 本次唯一任务：完成「<需求标题>」的 <阶段> 阶段（<阶段职责>）。需求文档：<rel>。开工先领取节点：delivery-bridge.cmd -Command claim … -NodeId <id> -Role <阶段>。`——由 delivery-bridge 派发时从已落盘 `node.task`（`New-NodeTaskText` 单源合成，目标为主、claim 命令退居辅助）派生并经 `start-role -TaskBrief` 注入，三后端一致；**marker 仍居最末**，A0/B2 前缀语义识别对目标段零感知。无该段时（含存量旧格式 `Execute TaskId` 节点的保守降级）消息与旧形态逐字节一致。

缺少工作模式或目标时停止交接，核实当前绑定。

**动作**：完成节点任务后**不执行 4 步硬流程直交**，而是立即回调规划者：

1. `goal-tree-leaf.cmd -Command report -RunId <RunId> -Worker <角色> -ClaimId <claim_id> -CallbackFile <cb.json>`——回调在既有字段之上携带产物位置：`citations` = 改动清单（真实路径）、`full_report` = 主产物文档指针（设计文档 / 实现说明，桥接 run 内规范必填）、`extras.verification` = 验证结果。
2. 核对回执。按 advance 的实际结果说明自动推进或待裁定，避免重复交接。

**禁止直交**：不经 `start-role` 拉起下游角色；task.json 流转由桥接引擎检查和执行（`rdd-engine/references/planner-guide.md` 硬约束 2）。**不启动 PLANNER**：`rdd-flow next` 输出的 PLANNER 候选块/接管建议不适用于桥接 worker——忽略；误启将收到启动拒绝（`PLANNER_RUN_ACTIVE`，附 `-RunId` 续跑指引），接管路径经 `-RunId` 续跑 + `lease -Takeover` 留痕。

协作意图通过 extras.request 回报所属运行。

---

## 下游协议（入口识别）

下游角色（DEV/CTO/UX/QA）进入时，按部署模式识别入口来源：

### 入口 B0 — 交接脚本（通用，优先）

上游 agent 完成路由推进后，**统一调用交接脚本**为目标角色开启下游会话。脚本按判据链（`RDD_RUNTIME` → `DSH_WEB_URL`）自动选择后端，agent 无需判断模式：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\start-role.cmd" -Role <下游角色> -TaskId <n> -TaskJson <归档/task.json>
```

> app-driven（Plus）模式下追加 `-EmployeeId <uuid>`，其余参数不变；dsh 模式无需任何额外参数。

脚本行为按后端分支：
- **CLI 后端**（判据链均未命中）：开新 Windows Terminal 窗口（检测不到 `wt.exe` 时降级为 PowerShell 窗口），`opencode --prompt` 预填 `/rdd-<角色> ...` 入口消息，用户在新窗口按回车发送即进入角色
- **Plus 后端**（`RDD_RUNTIME=app`）：不开窗口，POST 到 Plus `/api/rdd/handoff`，Plus 创建对话并自动发送指针消息驱动目标角色（见入口 B2）；目标员工忙碌时服务端排队
- **dsh 后端**（`DSH_WEB_URL` 非空）：不开窗口，经 dsh `/api` 载波 `workspace.create` + `session.create {workspaceId, parentSessionId?}`（绑定 `rdd-<角色>` preset 并入账；**规划者发起的会话挂规划者子组，其余按需求根**——无规划者时组头 = 创建该归档的 PM 会话（归档创建时由 `rdd-flow init` 登记需求根，首个锚定交接不改根），4 步流程的角色会话仍是并列的直接子级；规划者先行立项时记录根 = 规划者会话；有锚直交归该需求组、非规划者无锚直交挂发起会话并以 `[!]` 附修法、规划者发起的直交统一归规划者子组，`-NoLineage` 建顶层行；分组叙述以 create 回显为准四态如实报告）+ `session.prompt`（指针消息，见入口 B2）自动创建会话并开工；新会话直接出现在 Web GUI 侧栏的项目 workspace 文件夹内

脚本参数模式（各后端共用）：
- **TaskId 模式**（推荐）：`-TaskId <n>`，CLI 后端预填 `/rdd-<角色> TaskId=<n> task=<task.json绝对路径>`；Plus/dsh 后端据此定位归档生成指针消息
- **Handoff 模式**（上游预生成交接包时）：`-Handoff <文件路径>`
- **纯角色模式**：不传 `-TaskId` / `-Handoff`，由目标角色自行拉 handoff（仅 CLI 后端支持；Plus/dsh 后端必须能定位归档，或以 `-TaskBrief` 携带自足任务文本——**PM 立项通道**：立项时归档尚不存在（由 PM 创建），规划者把用户原始意图**原文透传**给 PM 会话，无归档可锚也合法）

**TaskId 由执行者校验**：脚本不校验 TaskId 有效性。目标角色拉 handoff 时若发现 TaskId 不存在（已被他人完成 / 被废弃），自行判断并告知用户。

**并行交接**：同一归档需要同时交多个角色时（如 PM 同时交 CTO+QA），上游 agent 循环调用脚本，每次指定不同 `-Role`，各自开独立窗口 / 各自建独立对话。TaskId 相同时多角色共享同一 task.json 指针。**"可同时开始"的角色集以 `next` 的 `parallelGroups` 为准**（同阶段白名单内由 task.json `currentOwners`+`phase` 机械派生，agent 不自行编造名单）：先按 Step 3 并行分支让用户选「同时交全部 / 任选子集 / 逐个交」，再对所选集合逐个调用——用户没选的角色不启动。

### 交接类型：planner-takeover（PM 可选分支，单入口）

PM 归档完成后 `rdd-flow next` 输出 `longTask.triggered=true`（归档含 ≥2 条非 deprecated 子需求且 ≥1 条进行中——原始需求被拆分为多条子需求的长程任务显式信号，机械可判、每次 next 现算）时，可不逐条交接下游，而是把整批交付交给规划者（PLANNER，引擎编排形态，非第六角色）。**单入口话术**（auditor-subagent-review：需求审查门内生于规划者会话——接管时序从「① AUDITOR 会话 ② PLANNER」两跳简化为单入口）：启动规划者后，由规划者会话内派**需求审视子代理**（独立上下文，输入 = `rdd-engine/references/review-input-template.md` 机械清单）产出 ReviewFile，结论呈用户（最终裁决权在用户）后机械消费建树。

推荐话术（N/M 取 next 输出 `longTask.totalTaskCount`/`activeTaskCount`）：

> 该原始需求被拆分为 N 条子需求（M 条进行中），属长程任务，建议交规划者接管整批交付：执行 `start-role.cmd -Role PLANNER -TaskJson <task.json>`——规划者按 `review-input-template.md` 机械模板派需求审视子代理（独立上下文，禁转述），结论呈你确认后机械消费 ReviewFile（reviewer: "auditor-delegated"）接管建树。
>
> 强形态（可选，需显式要求）：仍可用独立会话评审——先执行 `start-role.cmd -Role AUDITOR -TaskJson <task.json>` 产出 ReviewFile（reviewer: "auditor"，dsh 后端需 preset `rdd-auditor`；重建脚本 `build-dsh-presets.mjs --with-auditor` 属源码仓 `scripts/`，**不随引擎包分发**——引擎安装内无此脚本时回落单入口子代理形态即可，勿手工装配 preset），确认后再启动规划者（`promulgate -ReviewFile` 契约不变）；不采纳接管分支则按 4 步硬流程逐条交接，行为不变。

**与并行交接并列呈报（R14）**：`next` 同时给出 `parallelGroups`（同阶段可同时开始的角色集）时，接管话术**不是唯一推荐**——两条路径并列呈报，由用户选哪条走哪条，不预选、不默认并行：

1. **交规划者接管整批交付**：上面的推荐话术（`start-role.cmd -Role PLANNER -TaskJson <task.json>`）。
2. **不接管、按阶段并行交接**：`next` 的 markdown 已紧跟 `longTask.reason` 给出「不接管时的替代路径——按阶段并行交接：阶段 X，可同时开始：…」一行；照抄该行名单（不增删），并按 Step 3 并行分支呈报「同时交全部 / 任选子集 / 逐个交」三选项。

`next` 没有 `parallelGroups` 时本段不适用，上面的原文话术不变（接管分支纯可选，未采用即走 4 步逐条交接）。

```powershell
# 单入口：PLANNER 接管（会话内派评审子代理，无需独立 AUDITOR 会话）
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\start-role.cmd" -Role PLANNER -TaskJson <归档 task.json>
```

- **单入口启动 PLANNER**：脚本投递的是**自举式指针消息**（"请以规划者（PLANNER）身份接管 … 先读 planner-guide.md，按 review-input-template.md 机械模板派需求审视子代理 … 随后执行 delivery-bridge promulgate **-ReviewMode subagent** …"——`-ReviewMode` 已内置在指针里，不可省：省略即 legacy 链，审查节点需 AUDITOR 会话结算，dsh 默认 preset 面不可派发）——规划者无角色卡，身份由消息 + `rdd-engine/references/planner-guide.md` 装载；三后端（CLI/Plus/dsh）一致。dsh 后端需 preset `rdd-planner`（部署前提见 planner-guide）。规划者经 `promulgate -ReviewFile <归档>/review/requirement-review.json` 机械消费（消费端契约零改动）。
- **需求审查门内生**：审视由规划者会话内的独立上下文子代理生产（reviewer: `auditor-delegated`），输入只含模板机械清单（路径/常量），禁止规划者转述与裁定倾向注入（协议纪律见模板禁令段）。原「AUDITOR 未部署 → 规划者自产审查（reviewer: "planner"）」降级分支**整体消失**——`planner` 署名仅存量只读，不再产出。
- **强形态分支保留**（用户显式配置 `review_mode=session` 或显式要求独立会话评审时）：`start-role.cmd -Role AUDITOR -TaskJson <task.json>` 仍可开会话按同一模板生产同一契约产物（reviewer: `auditor`），确认后由规划者 `promulgate -ReviewFile` 入链——这是一条**手动**动作（AUDITOR 会话不再被引擎自动推送/管理）。
- 中断续跑：`start-role.cmd -Role PLANNER -RunId <run-id>`。
- 该分支**纯可选**：未采用时按正常 4 步硬流程逐条交接，行为不变。任务路由仍先按 Step 1 推进到首个下游角色（promulgate 按当前 currentOwners 建阶段节点）。

### 入口 B1 — 手动新会话角色命令（self-driven，降级）

当脚本自动开窗不可用（非 Windows / 无 wt / opencode CLI 缺失），或用户偏好手动操作时，回退到手动流程。用户在上游引导下：

1. `/new`（Ctrl+X N）开新 session
2. 输入 `/rdd-<角色>` —— 命令自动加载角色 SKILL，并通过 `$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\rdd-flow.cmd" -Command handoff` 拉取最新交接包

该入口由 `.opencode/commands/rdd-<角色>.md` 实现。**旧版"同会话宣布边界 / Agent 直接交接"已废弃**——无法真正隔离上游上下文。若用户坚持在同会话进入角色，按命令中的检查清单执行，并提示下次走脚本开窗或 `/new`。

### 入口 B2 — 应用层指针消息（app-driven）

收到形如以下的消息：

```
请处理 .rdd/changes/archive/<archive-name>/ 下的需求。
```

识别为应用层交接触发。这条消息由脚本的应用层后端自动发送——Plus 经 `/api/rdd/handoff` 端点（`RDD_RUNTIME=app`），dsh 经 `session.prompt`（`DSH_WEB_URL` 非空）；用户也可在 Plus 对话框手动输入。提取归档路径，主动拉取交接包：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\rdd-flow.cmd" -Command handoff -Role <self> -Archive ".rdd/changes/archive/<archive-name>"
```

用 packet 作为上下文边界开工。**不要将指针消息当作"用户直接下达的开发指令"（优先级 E）处理**——它是一个交接信号，背后有完整的 task.json 路由和交接包。

> **定向 tips 段（2026-10-06 role-tips-mechanism；2026-10-08 序号摘要形态；tips v2 碰撞驱动席位制）**：B2 消息在主体句（含交接包括注）之后、任务目标段之前可携带可选定向 tips 段——首行 `【定向 tips（<角色>）——开工前先通读：以下 N 条为踩坑教训（E 条碰撞验证/置顶的常青教训 + T 条待碰撞验证的最新教训），详情按序号查末行指针】`，其后每条一行 `<序号>. <标题>`：先 E 条**常青席位**（status active|pinned，即 count≥2 独立碰撞或显式 pin；次序 = list 序：碰撞次数降序→新旧），后 T 条**试销席位**（最新 latent，行首带 `[新] ` 前缀，给新教训被认出重复的见面机会）；常青 cap=8、试销 cap=2（零配置内嵌常量）；序号即 LLM 引用键，长条目 id 不进入阅读流。末行 `详情指针：1=.rdd/tips/entries/<id>.json；2=…` 把序号→文件映射冻结在消息内（会话中途新增条目不会静默改变本段序号；该行同时冻结"本会话见过哪些条目"——后续 `collide -SawTip` 盖章以此为准，未注入期碰撞=价值证明、注入后碰撞=注入无效信号两分），超限时附全量查询指引行。**注入资格由 tips v2 生命周期决定，记录≠注入**：新条目出生 latent（仅试销席位可见），独立碰撞（`collide`，count≥2）或显式置顶（`pin`，稀有高价教训逃生阀）才入常青池；`superseded`（已固化进工具，terminal）不入段不入 list 默认视图。由 `start-role` 构造 B2 时经 `tips.cmd -Command list -Role <角色>` 自动注入（Plus/dsh 双后端共用构造器同构生效；A0 CLI 预填与 PLANNER 自举消息不注入；tips 查询失败或条目损坏 → 控制台警告 + 零注入，绝不阻断交接；条目缺 status 字段的旧 CLI 兼容读=常青池）。A0/B2 的指针模式识别按前缀语义匹配，对该段零感知；无定向 tips 时消息与旧形态逐字节一致（回归锚）。段自身即自描述——首行「开工前先通读」与序号指针协议由段内文案承载，不依赖角色卡重复开工读指令；角色卡「项目 tips 双向规则」只约定沉淀/碰撞/固化协议（条目入口仅注入段指针与 add candidates，不通读全量列表）。

---

## 上下文边界规则

无论哪种入口，下游角色必须遵守（详见 `handoff-guide.md`）：

1. 只读 handoff packet 列出的需求/设计文档
2. 不扫描整个归档目录
3. 不读取 `ignored` 中的文档（除非用户明确要求）
4. 代码探索从 `involvedFiles` 起步，深入时委托 `$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\explore.cmd" -Type search`
5. 角色切换走新会话（脚本入口 B0 自动选后端，或手动 `/new` 入口 B1）；同会话内不切换，避免上游对话污染

---

## 各角色速查

按阶段白名单对齐（phase-model：REQ→DESIGN→IMPL→VERIFY 全序，阶段内并行、阶段间整组切换，`set-route [-Phase]` 为唯一流转命令）：

| 当前角色（阶段） | 典型下游（阶段） | 交接触发条件 | 下游入口命令 |
|---------|---------|-------------|-------------|
| PM（REQ） | CTO / UX / QA（DESIGN）/ DEV（IMPL） | 需求归档完成，task.json 路由已设置 | `/rdd-cto` `/rdd-ux` `/rdd-qa` `/rdd-dev` |
| CTO（DESIGN） | UX / QA（同阶段可同时开始，名单取 `next` 的 `parallelGroups`）/ DEV（IMPL，整组汇聚后） | 设计文档归档完成：同组还有角色 → 按 Step 2/3 并行分支呈报「阶段 DESIGN，可同时开始：…」由用户选（`set-route` 只收窄自己的路由，其余角色保持 owner）；自己是最后一个 → `set-route -To "DEV" -Phase IMPL` | `/rdd-ux` `/rdd-qa` `/rdd-dev` |
| UX（DESIGN） | DEV（IMPL，整组汇聚后） | 同上：收窄或汇聚切换 | `/rdd-dev` |
| QA（DESIGN 测试先行） | DEV（IMPL，整组汇聚后） | 测试用例归档完成，收窄或汇聚切换 | `/rdd-dev` |
| QA（VERIFY 验收） | 已完成 / DEV（reopen 回 IMPL） | 功能+质量双通过 → 提交 → 标记已完成；任一硬性项不通过 → reopen 回 DEV（阶段由 `-To` 推导：`reopen -To DEV` 即回 IMPL；`reopen` 不接收 `-Phase`） | `/rdd-dev` |
| DEV（IMPL） | QA（VERIFY） | 实现完成并自测通过，`set-route -To "QA" -Phase VERIFY`（DEV 不再自行提交） | `/rdd-qa` |

> 进入下游优先用交接脚本（入口 B0，`start-role.cmd -Role <下游> -TaskId <n> -TaskJson <归档/task.json>`，脚本按 `RDD_RUNTIME` → `DSH_WEB_URL` → CLI 判据链自动选后端）；脚本不可用时手动 `/new` + 入口命令（B1）。
> app-driven（Plus）模式下脚本追加 `-EmployeeId <uuid>`。
> 同一归档中多个需求路由到同一角色时，用 `-TaskId` 逐条独立启动（一需求一会话并行）。

### 单条深耕与 handoff 语义

CTO/UX/DEV 采用单条深耕：每会话锁定一条需求做透。引擎返回的完整 handoff（含本角色全部 tasks）由 agent 在 SKILL 层负责锁定一条——这些"同角色但本会话不做"的需求**不属于** packet 的 `ignored`（`ignored` 指派给其他角色），而是本角色待办、留待后续会话。

- agent 锁定一条后，剩余 task 不需要重新拉 packet，靠 task.json 路由自然延续：归档一条推进一行，下个会话 `handoff` 自然读到剩余待办
- 多条 L2/L3 想并行时，可开多个新会话，各自用 `-TaskIndex` 指定不同索引独立启动（一需求一会话）；不想并行则按重入分支逐条串行
