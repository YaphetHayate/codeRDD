# 任务路由协议（task-routing）

> **定位**：所有 RDD 角色对任务路由的读写操作的**唯一权威定义**。各角色 SKILL 不再重复定义路由操作细节，只引用本文档。
>
> **适用范围**：PM 归档初始化、CTO/UX/DEV/QA 流转推进、QA/EVAL/PSE 只读查询、任意角色发起驳回。

---

## 核心原则

1. **CLI 收敛**：路由字段的读写一律通过 `rdd-flow.cmd` 子命令完成。角色**禁止直接编辑 task.json**——手写 JSON 易 schema 漂移，且绕过写入门（认领联动、阶段白名单校验、角色交接门）。
2. **路由单一真源**：流转状态（`currentOwners` / `phase` / `lifecycle`）只存在于 task.json，一律经 CLI 读写。需求/设计文档是内容工件，**不承载流转字段**——存量归档中已有的 `## 流转控制 > 当前责任人` 是纯历史文本，引擎读面与 `check` 均已停读，无需回改（见 `transition-guide.md`「路由单一真源」）。
3. **结构化集合**：并行责任人、多设计文档用 JSON 数组表达，消灭旧的 `+` 分隔字符串约定和 `(待产出)` 文本占位。
4. **阶段白名单**：任务路由带 `phase` 字段（`REQ`/`DESIGN`/`IMPL`/`VERIFY` 全序阶段），硬不变量 `currentOwners ⊆ PhaseRoles[phase]`——阶段内角色并行，阶段间只能整组切换。完整模型见 `rdd-engine/references/phase-model.md`（唯一权威）。

### 阶段白名单（phase-model）

| 阶段 | 白名单角色 | 语义 |
|------|-----------|------|
| `REQ` | PM | 需求分析与拆解 |
| `DESIGN` | CTO ∥ UX ∥ QA | 设计阶段（含测试先行：QA 的测试用例设计） |
| `IMPL` | DEV | 编码实现 |
| `VERIFY` | QA | 验收执行 |

- 流转命令：`set-route`（唯一路径，`advance` 已移除）。阶段内收窄不传 `-Phase`；跨阶段切换/回退必须显式 `-Phase`。
- `phase` 是**显式存储值**：`lifecycle=active` 时必有值；`completed`/`deprecated` 时为 `null`。旧归档无 `phase` 视为 `null`（保守降级，`migrate` 可一次性补齐）。

---

## task.json

### 位置

`.rdd/changes/archive/<archive-name>/task.json`

### Schema

```json
{
  "version": 1,
  "archive": "2026-06-17-multi-owner-parallel-flow",
  "generatedAt": "2026-06-17T23:04:05",
  "tasks": [
    {
      "id": 1,
      "title": "支持单需求多角色并行流转",
      "requirement": "requirements/multi-owner.md",
      "currentOwners": ["CTO", "UX"],
      "phase": "DESIGN",
      "designDocs": [
        { "path": "design/multi-owner-cto.md", "status": "pending" },
        { "path": "design/multi-owner-ux.md", "status": "pending" }
      ],
      "currentWorker": [ { "CTO": "2026-06-18T09:30:00" } ],
      "remark": "复合需求，CTO+UX 并行",
      "lifecycle": "active"
    },
    {
      "id": 2,
      "title": "修复登录跳转 bug",
      "requirement": "requirements/fix-login-bug.md",
      "currentOwners": ["DEV"],
      "phase": "IMPL",
      "designDocs": [],
      "currentWorker": [],
      "remark": "",
      "lifecycle": "active"
    }
  ]
}
```

### 字段说明

| 字段 | 类型 | 说明 |
|------|------|------|
| `version` | number | schema 版本，当前固定 `1` |
| `archive` | string | 归档目录名（非完整路径） |
| `generatedAt` | string | ISO 8601 时间戳，由 CLI 维护 |
| `tasks[].id` | number | 任务序号，归档内唯一，从 1 递增 |
| `tasks[].title` | string | 需求标题（对应需求文档的一级标题） |
| `tasks[].requirement` | string | 需求文件路径，repo-relative，`/` 分隔（如 `requirements/fix-login-bug.md`） |
| `tasks[].currentOwners` | string[] | 当前责任人角色数组。单元素 = 单角色；多元素 = 并行。取值：`PM`/`CTO`/`UX`/`DEV`/`QA`（五角色枚举）——`AUDITOR` 是**非路由角色**，不进入 `currentOwners`，只经 ReviewFile 契约参与审视（见 `rejection-protocol.md`「AUDITOR 发起的驳回」） |
| `tasks[].phase` | string \| null | 阶段（phase-model）：`REQ`/`DESIGN`/`IMPL`/`VERIFY`。`lifecycle=active` 时必有值；`completed`/`deprecated` 时为 `null`；旧归档缺省 = `null`（保守降级）。硬不变量：`currentOwners ⊆ PhaseRoles[phase]` |
| `tasks[].designDocs` | object[] | 关联设计文档集合。每项含 `path`（repo-relative）和 `status`（`pending`/`ready`）。无设计文档时为空数组 `[]` |
| `tasks[].currentWorker` | object[] | 认领记录（工作状态 running 的存储单源）。每项为单键对象 `{ "<角色>": "<认领时间>" }`；每角色至多一条；同一任务可多条（并行责任人各自认领）。空数组 `[]` 或字段缺省 = 空闲。由 CLI `claim` 写入、流转命令自动剔除，角色不手填 |
| `tasks[].remark` | string | 自由文本备注（并行标注、驳回摘要等） |
| `tasks[].lifecycle` | string | 生命周期：`active`（流转中）/ `deprecated`（被驳回废弃）/ `completed`（已闭环） |

**`designDocs[].status` 取值**：
- `pending`：PM 归档时预填的占位（对应旧 `(待产出)`），路径仅为预期位置
- `ready`：设计文档已实际产出

**`lifecycle` 与路由的关系**：
- `completed` 的任务不会被 `next`/`handoff`/`start` 匹配给任何角色，天然跳过已闭环需求
- `deprecated` 的任务保留行用于审计追溯，不进入流转

**`currentWorker` 与 running 状态**：
- `running` 是**派生态**（非独立存储字段）：`currentWorker` 非空 = 该任务有人正在处理；CLI 读面（`show`/`handoff`/`start`/`claim`）机械附加 `currentWorker` + `running` 布尔，消费方零推导
- 判定收口在 CLI（`claim` 返回 `claimed`/`conflict`），存储单源无漂移

---

## CLI 命令

> **调用约定**：以下示例中 `$rdd` 指向 rdd-engine 目录，定义为：
> ```powershell
> $rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }
> ```
> 所有命令通过 `& "$rdd\scripts\rdd-flow.cmd" -Command <name> ...` 调用，输出 UTF-8 JSON。

### 读取类

#### `show` — 读取任务路由

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command show -Archive ".rdd/changes/archive/<name>"
& "$rdd\scripts\rdd-flow.cmd" -Command show -Archive ".rdd/changes/archive/<name>" -Role CTO
& "$rdd\scripts\rdd-flow.cmd" -Command show -Archive ".rdd/changes/archive/<name>" -TaskId 1
```

- 无过滤参数 → 返回全部 tasks
- `-Role <Role>` → 仅返回 `currentOwners` 含该角色且 `lifecycle=active` 的 tasks
- `-TaskId <n>` → 返回指定单条详情

各角色定位自己的任务一律用 `show -Role <本角色>`。

#### `claim` — 认领任务（收到任务后的第一件事）

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command claim -Archive ".rdd/changes/archive/<name>" -Role DEV -TaskId 1
& "$rdd\scripts\rdd-flow.cmd" -Command claim -Archive ".rdd/changes/archive/<name>" -Role DEV -TaskId 1 -Force
```

角色-任务级认领接口，读-判-写单进程闭环：

- **空闲**（本角色无认领记录）→ 写入 `currentWorker`（角色 + `(Get-Date).ToString("s")` 时间戳），返回 `claimed:true` + 任务完整信息（requirement 摘要、workMode、involvedFiles）——认领即得开工上下文
- **同角色重复认领**（该角色已有认领记录，典型场景：同角色第二窗口/旧窗口残留）→ 不写入，返回 `claimed:false` + `conflict:{role, claimedAt}`，任务信息照常返回（供换任务参考）。**冲突是正常协议分支（`success:true`），不是 error exit**；角色据此向用户阐明并由用户裁决
- **`-Force`**（用户确认抢占后）→ 覆盖本角色的认领时间戳，无留痕（用户极简裁定：完成即剔除、不留历史）
- **守卫**（均 exit 1）：`TASK_NOT_FOUND`（TaskId 不存在）/ `TASK_NOT_CLAIMABLE`（lifecycle 终态，或需求/设计文档侧 deprecated/待裁决）/ `ROLE_NOT_OWNER`（认领角色不在 `currentOwners` 中）
- **排斥语义**：写入排斥（同角色冲突拒写），不是可见性过滤——冲突任务仍完整返回，保证第二窗口能向用户阐明冲突
- **并行责任人互不阻塞**：`currentOwners=["CTO","UX"]` 时 CTO 认领后 UX 认领同一任务正常成功；冲突提示仅在**同角色重复认领**时触发

#### `version` — 输出引擎版本与安装根

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command version
```

- 无需归档、无需 git 仓库，任意目录可运行（安装器自检 / 环境诊断用）
- 返回 `data.version`（来自 `rdd-engine/package.json`，发行版本真相源）与 `data.engineRoot`（脚本所在引擎根）

### 初始化类（PM 归档用）

#### `init` — 创建 task.json

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command init -Archive ".rdd/changes/archive/<name>" -Tasks '<JSON>'
```

`-Tasks` 接收 tasks 数组的内联 JSON 字符串。中文内容通过 cmd 传参有编码风险，建议改用 `-TasksFile` 指向 JSON 文件（UTF-8 无 BOM）。PM 归档时一次性写入全部任务。每条 task 无需填 `id`（CLI 自动编号）和 `generatedAt`（CLI 自动写入），但须提供 `title`/`requirement`/`currentOwners`，可选 `designDocs`/`remark`/`phase`。

**输入形状 fail-loud**：顶层必须是 tasks 数组（`{"tasks":[...]}` 包装对象报 `TASKS_SHAPE_INVALID`）；元素必须是 task 对象且 `title`/`requirement`/`currentOwners` 齐全非空（缺失或为空报 `TASK_MISSING_FIELD`，指明条目与字段）。全部校验通过才落盘，不再静默生成空任务/空 owner 行。

**phase 初始化规则（写时一次）**：输入显式带 `phase` 时校验后采用（枚举 + 白名单双重校验，非法即 `PHASE_INVALID`/`PHASE_OWNER_MISMATCH` 拒绝）；缺省时按 owner 集合推断——取**最后一个**覆盖全部 owner 的阶段（单角色集合映射到规范阶段：`["QA"]` → `VERIFY`，即单独 QA 任务 = 验收执行；`["CTO","UX"]` → `DESIGN`）。跨阶段 owner 集合（如 `["UX","DEV"]`）直接拒绝（白名单硬约束，不静默存储）。

示例 `-TasksFile`（推荐，避免中文编码问题）：
```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command init -Archive ".rdd/changes/archive/<name>" -TasksFile ".rdd/changes/archive/<name>/tasks-init.json"
```

示例 `-Tasks`：
```json
[
  {
    "title": "支持单需求多角色并行流转",
    "requirement": "requirements/multi-owner.md",
    "currentOwners": ["CTO", "UX"],
    "designDocs": [
      { "path": "design/multi-owner-cto.md", "status": "pending" },
      { "path": "design/multi-owner-ux.md", "status": "pending" }
    ],
    "remark": "复合需求，CTO+UX 并行"
  }
]
```

#### `add-task` — 追加单条任务

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command add-task -Archive ".rdd/changes/archive/<name>" -Title "标题" -Requirement "requirements/x.md" -CurrentOwners "DEV"
```

向已有 task.json 追加一条。`-CurrentOwners` 多角色用 `+` 连接（如 `CTO+UX`），CLI 自动转为数组。可选 `-Remark "<备注>"` 写入任务 `remark`（并行标注、备注等自由文本）。

#### `set-route` — 覆盖路由（阶段白名单语义）

```powershell
# 阶段内收窄（phase 不变）：-To ⊆ PhaseRoles[当前phase]
& "$rdd\scripts\rdd-flow.cmd" -Command set-route -Archive ".rdd/changes/archive/<name>" -TaskId 1 -To "UX"

# 阶段切换/回退（原子更新 owners + phase）：-To ⊆ PhaseRoles[-Phase]
& "$rdd\scripts\rdd-flow.cmd" -Command set-route -Archive ".rdd/changes/archive/<name>" -TaskId 2 -To "DEV" -Phase "IMPL"
& "$rdd\scripts\rdd-flow.cmd" -Command set-route -Archive ".rdd/changes/archive/<name>" -TaskId 3 -To "CTO+UX" -Phase "DESIGN"

# DEV 退场（退出角色集 currentOwners - To 含 DEV）须携带质量扫描凭据（dev-quality-prescan-gate）
& "$rdd\scripts\rdd-flow.cmd" -Command set-route -Archive ".rdd/changes/archive/<name>" -TaskId 2 -To "QA" -Phase "VERIFY" -QualityScanFile ".rdd/changes/archive/<name>/report/quality-scan.json"
```

整组替换指定 task 的 `currentOwners`（显式传 `-Phase` 时同时原子更新 `phase`）。PM 归档时设置初始路由、被打回后重新路由、阶段间推进均用此命令。`-To` 多角色用 `+` 连接。

**统一交接门（dev-quality-prescan-gate）**：写入门——退出角色集（`currentOwners` − `-To` 集）经角色注册表分派校验，未注册角色（QA/CTO/UX…）空转放行；**DEV 退场必带 `-QualityScanFile <凭据JSON>`**（完整形 tool/base/files/thresholds/threshold_source/violation_count/exit_code 或 skip+reason，schema 与校验规则同桥接 settle 第四查单源；组装指引见 `rdd-dev/references/execution-rules.md`）。链式场景无 citations 对账源：skip 声明被信任，QA 复扫双保险兜底。凭据缺失/违规/文件不存在或非法 JSON → `HANDOFF_GATE_REJECTED`（exit 1，task.json 零残留）。

**白名单校验与错误码**：

| 错误码 | 触发 |
|--------|------|
| `PHASE_INVALID` | `-Phase` 枚举非法（不在 REQ/DESIGN/IMPL/VERIFY） |
| `PHASE_OWNER_MISMATCH` | `-To` 不 ⊆ `PhaseRoles[目标phase]`（显式或推断目标时）；或 `-To` 跨阶段无单一归属 phase |
| `SET_PHASE_REQUIRED` | 未传 `-Phase` 但 `-To` 越出当前阶段白名单（阶段切换必须显式）；或旧任务（phase=null）且 `-To` 跨阶段歧义（如单独 `QA` 同时落在 DESIGN/VERIFY） |
| `HANDOFF_GATE_REJECTED` | 角色交接门拒（DEV 退场而凭据缺失/违规/文件不可读；明细含 quality_scan 前缀问题清单与修复指引） |

旧归档（phase=null）兼容：不传 `-Phase` 时不做白名单校验、phase 保持 null（不隐性推断，`migrate` 是唯一补齐通道）；仅歧义集合（单独 `QA`）要求显式 `-Phase`。

### 流转类（CTO/UX/DEV/QA 完成产物后）

> **流转命令收敛（phase-model）**：流转统一走 `set-route`（阶段内收窄不传 `-Phase`，阶段切换传 `-Phase`）。`advance` 命令已移除（见「历史兼容」）。

#### `add-design` — 追加设计文档

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command add-design -Archive ".rdd/changes/archive/<name>" -TaskId 1 -Path "design/multi-owner-cto.md"
```

将设计文档登记到指定 task 的 `designDocs`：
- 若 `designDocs` 中已存在同 `path` 的 `pending` 占位 → 将其 `status` 改为 `ready`
- 否则追加新条目 `{path, status: "ready"}`
- 自动去重，不覆盖他人已登记的路径

CTO/UX 完成设计归档后，先 `add-design` 再 `set-route`（收窄或汇聚切换，见下方速查表）。

### 终态类

#### `complete` — 标记已闭环

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command complete -Archive ".rdd/changes/archive/<name>" -TaskId 1
```

将 `lifecycle` 改为 `completed`。QA 验证通过后，或用户显式跳过 QA 后调用。

#### `reopen` — 重新激活

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command reopen -Archive ".rdd/changes/archive/<name>" -TaskId 1 -To DEV
```

将 `lifecycle` 从 `completed` 改回 `active`，并设置 `currentOwners`（phase 按新 owner 集重初始化）。QA 或用户后续发现问题时调用，重启流转。

**桥接 run 注记（phase-model）**：run 进行中的跨阶段回退**不直接手调本命令**——经 `delivery-bridge.cmd -Command rollback -RunId <id> -NodeId <失败节点> -To <角色集> -Phase <阶段> -Reason "<理由>"` 承载（其 flow 侧内部即 `set-route -To -Phase`，另有树剪枝/重建/自动重推编排，协议见 `planner-guide.md`）。裸 `reopen` 仅适用于：非桥接流程，或桥接 run 结束/任务 completed 之后的返工。

#### `deprecate` — 标记废弃

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command deprecate -Archive ".rdd/changes/archive/<name>" -TaskId 1
```

将 `lifecycle` 改为 `deprecated`。驳回生效后旧文档对应的 task 调用，保留行用于审计。

### 驳回类

#### `reject` — 发起驳回

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command reject -Archive ".rdd/changes/archive/<name>" -TaskId 1 -From CTO -To PM -Reason "验收标准不可测试"
```

- `-From`：发起方角色（调用方自己）
- `-To`：被驳回方角色（路由指向谁）
- 将 `currentOwners` 改为 `[-To]`，`remark` 追加驳回摘要
- 规划者可用：PLANNER 在需求审查门（建树前）判定文档级不合理时以 `-From PLANNER -To PM` 发起（前置：需求文档「## 驳回记录」追加行；见 `rejection-protocol.md`「PLANNER 发起的驳回」与 `planner-guide.md` 硬约束 6）

驳回记录的完整表格仍写在文档自身的 `## 驳回记录` 章节（见 `rejection-protocol.md`）。本命令只同步路由状态。

**dsh 后端送信三态（single-point-session-reuse）**：路由写**先行**落盘，随后 best-effort 送信（失败不回滚不阻断，结果附在返回 JSON 的 `data.delivery`）：

| 状态 | 触发条件 | 行为 |
|------|---------|------|
| `reused` | 原会话锚点存活且未触重入上限 | 重做指针（含打回理由 `-Appendix` 尾段）自动投回该角色处理本任务的**原会话**，重入计数 +1；原会话在原上下文内直接续作 |
| `new-session` | 锚点探活为死/unknown | 自动回退 `start-role -NoReuse` 开新会话（新会话重新锚定、计数清零），输出明示回退原因 |
| `capped` | 重入计数触顶（默认 3，任务级可覆盖） | 不投递不新建，输出**裁决点四出口**（升级用户 / `-NoReuse` 换新会话 / `-Exempt` 显式豁免 / `-RaiseTo` 提额），裁决经 `reentry` 子命令入决策账本 |
| `no-anchor` | 无会话锚点（桥接 run / 原会话未经单点流程建立） | 现状行为：输出手动交接指引，不自动开新会话 |
| `pointer-failed` | 探活为活但投递 RPC 失败 | **禁止自动新建**（防原会话晚到消费 + 新会话重复处理），输出手动二选一（重推原会话 / `-NoReuse` 换新） |

- 会话锚点存于归档级边车 `<归档>/session-anchors.json`（`{"<taskId>": {"roles": {"<ROLE>": {"sessionId","reentries","anchoredAt"}}, "reentryMax": <int 可选>}}`），task.json 零改动；探活 unknown 一律按不可复用处理（保守降级）
- 非 dsh 后端（CLI/Plus）reject 行为与现状完全一致：无送信、无 `delivery` 键
- planner 桥接 run 不受影响：桥接派发的会话不写单点锚点（无锚点 = 现状行为）

#### `reentry` — 重入上限管理（裁决入账）

```powershell
# 状态视图（只读，无需 -UserVerdict）
& "$rdd\scripts\rdd-flow.cmd" -Command reentry -Archive ".rdd/changes/archive/<name>" -TaskId 1
# 裁决出口④：提额（只增不减，必带用户裁决原文）
& "$rdd\scripts\rdd-flow.cmd" -Command reentry -Archive <归档> -TaskId 1 -RaiseTo 5 -UserVerdict "<提额理由（用户裁决）>"
# 裁决出口③：显式豁免（豁免恰好一次重入）
& "$rdd\scripts\rdd-flow.cmd" -Command reentry -Archive <归档> -TaskId 1 -Exempt -UserVerdict "<豁免理由（用户裁决）>"
```

- 上限默认 3（引擎硬编码），任务级 `reentryMax` 覆盖存于 session-anchors.json
- `-RaiseTo` 严格大于当前生效上限，否则 `REENTRY_RAISE_ONLY` 拒绝（只增不减）
- `-Exempt` 仅在触顶时可用的单次豁免（上限提到 max 角色重入数 + 1），未触顶时 `REENTRY_EXEMPT_NOT_CAPPED` 拒绝
- 任何变更必带 `-UserVerdict`；裁决原文入归档 `decisions.jsonl`（kind=`reentry_verdict`，decider=`user`，与 checkpoint/auto/ruling 条目 kind 区分）

### 校验类

#### `check` — 校验 task.json

```powershell
& "$rdd\scripts\rdd-flow.cmd" -Command check -Archive ".rdd/changes/archive/<name>"
```

执行三项校验：
1. **schema 校验**：字段完整、类型正确、取值合法
2. **designDocs 校验**：`status=ready` 的文件是否存在（文档侧流转字段已停读——不解析、不报告）
3. **阶段白名单校验（phase-model）**：`phase` 存在时校验枚举（`[PHASE_INVALID]`）、`currentOwners ⊆ PhaseRoles[phase]`（`[PHASE_OWNER_MISMATCH]`）、终态任务 `phase=null`（`[PHASE_LIFECYCLE_CONFLICT]`）。`phase=null` 的 active 任务为旧归档保守降级——不报错不崩溃（`migrate` 是补齐通道）

返回所有不一致项。PM 归档后、每次流转后建议运行。

---

## 认领协议（claim）

### 动机

task.json 此前只有 `lifecycle`（生命周期）与 `currentOwners`（路由归属），"谁正在处理"在数据层不存在。多窗口/多会话并发处理同一任务时（两个窗口 start-role 同一 TaskId、交接后旧窗口残留继续干活），数据层无感知，产物互相覆盖。认领协议为并发冲突提供数据层防护：**乐观标记 + 人工裁决**，不追求严格锁（文件型存储无真正互斥，竞态窗口 ms 级，需求明示接受）。

### 第一件事 = claim

角色会话**锁定任务后、读取需求/设计文档前**，第一件事调用 `claim -Role <本角色> -TaskId <n>`：

1. `claimed:true` → 拿到任务信息，直接开工
2. `claimed:false` + `conflict` → 向用户阐明，等待裁决（见下）
3. error exit（守卫）→ 按错误码处理：换 TaskId / 修正路由 / 处理文档驳回

不 claim 直接开工不产生硬阻断，但会失去并发防护——同角色双窗口互斥完全依赖双方都遵守本协议。

### 冲突裁决话术

```
该任务已由 <conflict.role> 角色于 <conflict.claimedAt> 认领，可能正在处理。
- 认领时间明显久远且无进展 → 大概率是旧窗口残留（会话中断后卡 running）
- 刚刚认领 → 另一窗口很可能正在干活

请裁决：确认抢占继续（我将带 -Force 重新认领，覆盖原记录），或换一个任务？
```

- 抢占 = 再次调用 `claim -Force`，覆盖本角色时间戳；**无留痕**（被抢占信息不保留，极简裁定）
- 凭认领时间戳判断死窗口是唯一手段（CLI 后端无会话/窗口身份标识）

### 联动原则

认领解除无需记忆任何显式释放命令：**角色不再拥有该任务即解除其认领**。

- `reject` / `complete` / `reopen` / `deprecate` / `set-route` 五个写命令落盘前统一调用 `Sync-TaskClaims`，纯过滤不变式：`currentWorker ⊆ currentOwners ∩ lifecycle=active`
- 任务完成（`complete`）、废弃（`deprecate`）、流转（`set-route` 将本角色移出 owners 集）后，认领记录自动剔除
- 未来新增写命令自动继承该联动（共享函数收口）
- `init` / `migrate` 产生的新数据恒为空（空闲）

### 校验

`check` 命令对 `currentWorker` 增加三项字段合法性校验：键 ∈ 五角色枚举（`PM`/`CTO`/`UX`/`DEV`/`QA`）、同任务无重复角色键、每条为单键对象且时间值非空。

---

## 各角色操作速查

| 角色 | 典型场景 | 命令 |
|------|---------|------|
| **PM** | 归档初始化 | `init`（一次性写入全部任务） |
| **PM** | 追加需求 | `add-task` |
| **PM** | 设置/重派路由 | `set-route` |
| **PM** | 被打回后修订完成 | `set-route`（重新路由） |
| **任意角色** | 收到任务第一件事 | `claim -Role <自己> -TaskId <n>`（冲突 → 用户裁决 `-Force` 抢占或换任务） |
| **CTO** | 定位自己的任务 | `show -Role CTO` |
| **CTO** | 设计归档后推进 | `add-design` → `set-route`：同任务还有设计角色 → `-To "UX"` 阶段内收窄（不带 `-Phase`）；自己是最后一个 → `-To "DEV" -Phase IMPL` 汇聚切换 |
| **CTO** | L1 快速结论直接发开发 | `set-route -To DEV -Phase IMPL`（无设计文档则跳过 add-design） |
| **UX** | 定位自己的任务 | `show -Role UX` |
| **UX** | 设计归档后推进 | `add-design` → `set-route`：同任务还有设计角色 → 阶段内收窄；自己是最后一个 → `-To "DEV" -Phase IMPL` |
| **DEV** | 定位自己的任务 | `show -Role DEV` |
| **DEV** | 实现完成推进 QA | `set-route -To QA -Phase VERIFY`（DEV 退场须带 `-QualityScanFile` 质量扫描凭据，见 set-route 统一交接门） |
| **QA** | 定位自己的任务 | `show -Role QA` |
| **QA** | 验证通过闭环 | `complete` |
| **QA** | 发现问题回退 | `reopen -To DEV`（桥接 run 进行中改走 `delivery-bridge -Command rollback`，见 reopen 条目注记） |
| **任意角色** | 发起驳回 | `reject -From <自己> -To <被驳回方> -Reason` |
| **任意角色（dsh）** | 查看重入预算 / 触顶裁决提额或豁免 | `reentry -TaskId <n>`（状态视图）/ `reentry -TaskId <n> -RaiseTo <N> -UserVerdict "<裁决>"` / `reentry -TaskId <n> -Exempt -UserVerdict "<裁决>"` |
| **PLANNER** | 需求审查门驳回回流（建树前，AUDITOR 未部署 / 用户裁定跳过时的主路径） | `reject -From PLANNER -To PM -Reason`（见 `rejection-protocol.md`「PLANNER 发起的驳回」） |
| **AUDITOR** | 需求审视驳回回流（建树前，AUDITOR 已部署时的**主路径**，事前把关角色） | `reject -From AUDITOR -To PM -Reason`（见 `rejection-protocol.md`「AUDITOR 发起的驳回」；`-From AUDITOR` 是自由字符串，非五角色枚举——AUDITOR 非路由角色） |
| **EVAL/PSE** | 只读了解状态 | `show` |

---

## 关键语义

### 并行推进（阶段白名单语义）

`currentOwners` 含多个角色时，各角色必须同处一个阶段（白名单硬约束），每个角色**独立推进自己那份**，阶段内全部完成才整组切换：

```
初始：["CTO", "UX"] @ DESIGN
CTO 完成 → set-route -To "UX"            → ["UX"] @ DESIGN      （阶段内收窄，phase 不变）
UX 完成  → set-route -To "DEV" -Phase IMPL → ["DEV"] @ IMPL      （最后一个完成者触发整组切换）
```

- **阶段内收窄**：完成者从 owner 集合移除自己，`phase` 不变
- **汇聚切换**：最后一个完成者用 `-Phase` 把 owners 原子替换为下一阶段白名单
- **跨阶段中间态被禁止**：`["UX","DEV"]` 这类状态无法经任何流转命令达成（`set-route` 白名单校验 `PHASE_OWNER_MISMATCH`）
- 串行交接（CTO→UX 顺序流转）同样在阶段内：`set-route -To "CTO+UX"` 扩组 → CTO 完成收窄为 `["UX"]`，无需跨阶段

只有当 `currentOwners` 收敛为单一角色且该阶段完成时，任务才进入下一阶段单线流转。

### 路由单一真源

task.json 与文档的关系（与 `transition-guide.md`「路由单一真源」同口径）：

- **task.json 是路由唯一真源**：`currentOwners` / `phase` / `lifecycle` 只活在 task.json，一律经 CLI 读写
- **文档是内容工件**：需求/设计文档不承载流转字段；`## 驳回记录` 等内容章节照常维护（见 `rejection-protocol.md`），「当前责任人」类路由字段已废弃
- **存量兼容**：旧归档中已存在的 `## 流转控制 > 当前责任人` 是纯历史文本，引擎读面与 `check` 均已停读，无需回改
- **不双写**：角色推进路由只调 CLI 命令，不改任何文档侧路由字段

### 集合语义

- `currentOwners`：数组天然支持并行，无需字符串拼接
- `designDocs`：每个设计文档独立带状态，多人各自 `add-design` 不会互相覆盖
- `currentWorker`：认领粒度为**角色-任务级**——并行责任人各自独立认领互不阻塞；排斥仅在**同角色重复认领**时触发（写入排斥，非可见性过滤）

### 认领与并行的关系

`currentOwners` 表达"谁该做"（路由归属），`currentWorker` 表达"谁正在做"（工作状态）：

```
currentOwners = ["CTO", "UX"]，CTO 已认领：
  currentWorker = [ { "CTO": "T1" } ]   ← UX 仍可认领（并行互不阻塞）
  UX claim → [ { "CTO": "T1" }, { "UX": "T2" } ]   ← 正常成功
  CTO 第二窗口 claim → claimed:false + conflict{role:CTO, claimedAt:T1}
```

- `set-route -To "DEV" -Phase IMPL` 后：被移出 owners 集的角色（如 CTO）认领自动剔除，`currentWorker ⊆ currentOwners` 恒成立
- 会话中断后任务卡 running：新窗口 claim 触发冲突 → 用户凭 `claimedAt` 判断旧窗口已死 → `-Force` 抢占

---

## 历史兼容

- **`advance` 命令已移除**（原为兼容保留，2026-10 删除）：全部流转统一 `set-route`。桥接 legacy settle 尾部与 pending_sync 重放已改道 `set-route`（歧义目标 QA 显式 `-Phase VERIFY`，其余目标保持 null-phase 语义不变）。存量脚本中的 `advance` 调用会得到命令枚举拒绝，改写为 `set-route -To <目标> [-Phase <阶段>]` 即可。
- **旧归档（有 task.md 无 task.json）**：读侧（`next`/`start`/`handoff`/`validate`/`claim`）只读 task.json，缺失即 fail-loud（`TASK_JSON_NOT_FOUND`），**不再回退解析 task.md**。存量旧归档先 `migrate` 一次性迁移后再读
- **迁移工具**：`migrate -Archive <path>` 可将旧 task.md 转为 task.json（处理存量归档，一次性，**唯一存量迁移通道**）
- 旧 task.md 的「角色参与计划」章节、✅⬜ 状态表一律忽略，路由信息统一从 `currentOwners` 派生
