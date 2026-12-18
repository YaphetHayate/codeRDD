# 归档规则

> PM 专属：统一归档流程。标准流程和快速通道均引用本文档，各自以差异覆盖。

---

## 归档目录结构

```
.rdd/changes/archive/YYYY-MM-DD-short-name/
├── task.json                        (路由总览，真源)
├── requirements/                   (需求文档)
│   ├── overview.md                 (需求概览)
│   └── {name}.md                   (独立需求文件)
├── design/                         (CTO/UX 产出)
├── tests/                          (QA 产出)
└── eval/                           (EVAL 产出)
```

---

## 归档步骤

### 1. 创建目录

在 `.rdd/changes/archive/` 下创建 `YYYY-MM-DD-short-name` 文件夹（如 `2026-06-04-engine-adapter-modularization`）。

```powershell
New-Item -ItemType Directory -Path ".rdd/changes/archive/YYYY-MM-DD-short-name/requirements" -Force
```

### 2. 生成 overview.md

写入 `requirements/overview.md`，按 `references/overview-template.md` 模板格式。

**整体验收判据必填分层**（`## 整体验收判据` 固定段，引用锚全程稳定）：

- 拆分为 **≥2 条子需求**：判据**必填**（每条 = 用户可感知完整场景 + 可检验形态 + 覆盖子需求映射）——判据须在拆分时产出，后补即走过场；
- **单需求/快速通道**：可整段省略（其验收标准即整体判据，豁免）；
- 确无整体场景：以一行「无整体判据（理由：…）」**显式声明**（优于静默缺失）。

> 桥接 run 的 promulgate 机械校验本段：≥2 条子需求且判据缺失（既无条目也无显式声明）→ 硬拒 `ACCEPTANCE_CRITERIA_MISSING`，拒绝建树。

> **快速通道差异**：背景段简短即可。

**需求全貌段（标准流程）**：`## 需求全貌（确认版）` 必须是**拆解前经用户确认的版本**（对话中以草稿形态完成确认，见 `standard-flow.md` 第三步，归档时落盘）。快速通道豁免全貌段（见 `fast-track.md`）。

**归档前变更**：用户在拆解后补充/修改需求时，先回写全貌段（标注变更）并经用户确认，再增量更新需求件与索引/判据——禁止只改拆解件绕过全貌。

### 3. 生成需求文件

写入 `requirements/{name}.md`（文件名由 PM 确定简短主题名词），按 `references/requirement-item-template.md` 模板格式。

> **快速通道差异**：只生成一个需求文件；描述直接引用用户原文；如用户提供了验收标准直接采用，否则写一条最简标准；如用户提供了具体做法标注"用户预设方案"。

### 4. 生成 task.json

写入 `task.json`（归档根目录），通过 CLI 初始化。先准备 `tasks-init.json`（UTF-8 无 BOM），包含 tasks 数组，然后调用 `init`：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\rdd-flow.cmd" -Command init -Archive ".rdd/changes/archive/YYYY-MM-DD-short-name" -TasksFile ".rdd/changes/archive/YYYY-MM-DD-short-name/tasks-init.json"
```

字段填写指南见 `references/task-template.md`，路由判定规则见 `references/artifact-routing.md`。`currentOwners` 设为该需求的下一条处理角色。

### 5. 路由判定（已含于 task.json，不写文档侧）

路由目标随上一步 `init` 的 `currentOwners` 一并落盘（**路由单一真源在 task.json，需求文档不设置 `## 流转控制` 等流转字段**），按 `references/artifact-routing.md` 的判定规则：
- 简单需求、单一模块/功能、无架构影响 → `DEV`
- 涉及多模块/架构变更/技术选型 → `CTO`
- 涉及页面设计/UI/交互体验/前端界面 → `UX`
- 测试先行（验收用例设计先导）→ `["QA"]` 且**必须显式 `"phase": "DESIGN"`**（tasks-init.json 内逐条填写；缺省会被推断为 `VERIFY`——无任何实现的验收阶段，语义错误）
- 复合需求（技术+视觉）→ 耦合（UX 依赖 CTO 方案）：起步 `["CTO"]`，CTO 完成后 `set-route -To "UX"` 阶段内交接（串行由数据层保证，UX 抢跑无法 claim）；独立（可并行）：`["CTO","UX"]`（并行语义）或拆两个需求文档分别路由——详见 `references/artifact-routing.md`
- **并行形态的提示口径**：同阶段白名单内"可同时开始"的角色集由 `rdd-flow next` 的输出机械派生（task.json 的 `currentOwners` + `phase`，PM 不自行推导、不在话术层硬编码名单）——多角色 DESIGN 路由（如 `["CTO","UX","QA"]`）就是「阶段 DESIGN，可同时开始：CTO、UX、QA」，交接时按 transition-guide Step 2/3 并行分支展示「同时交全部 / 任选子集 / 逐个交」，由用户选择，不默认并行

> **快速通道差异**：不对目标角色做任何预设（可能是 DEV、CTO 或 UX）。

### 6. 委托 engine 探索代码（可选）

若需求需要理解现有代码，委托 rdd-engine 执行检索（产物缓存于全局双层索引——热区优先，下游角色可复用）：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\explore.cmd" -Type search -Query "分析 [需求简述] 涉及的代码模块"
```

> engine 按 `rdd-engine/references/exploration-guide.md` 的冻结协议执行：返回排序后的数据位置（已通过时效校验，热区优先），**两分支消费**——`results` 非空即命中（相关性已由精度管线判定，直接 Read 首条 `summaryPath`，需细节再读 `fullPath`）；为空则用返回体附带的 `dispatchPrompt` 派遣 `rdd-explore` 子代理（可写 worker，探索并注册入热区）。无需也不应再自行扫 tags 判断。
>
> 如果变更范围简单（单文件/单模块），可跳过此步骤。快速通道默认跳过。

### 7. 执行角色交接

确认归档完成后（task.json 路由已初始化），按 `rdd-engine/references/transition-guide.md` 的**上游协议 4 步硬流程**执行角色交接：

1. task.json 路由已设置（Step 4 已在归档步骤完成）
2. 运行 `next` 展示可流转角色
3. 推荐角色 + 请求用户确认（`next` 有 `parallelGroups` 时按并行分支给「同时交全部 / 任选子集 / 逐个交」三选项，名单照抄 `next`，由用户选——不默认并行、不替用户拉起未选角色）
4. 用户确认后调用交接脚本 `start-role.cmd -Role <目标角色> -TaskId <n>`——脚本按判据链（`RDD_RUNTIME` → `DSH_WEB_URL` → CLI）自动选择后端（Plus / dsh / CLI 三分支，agent 无需判断运行模式）

> 完整流程、后端判据链、交接包生成方式见 `rdd-engine/references/transition-guide.md`。

### 8. 完成后

告知归档位置，给出下一步建议，等待用户指令。

如果用户的问题还需要继续讨论，不要急着推进到归档。

---

## 历史兼容

- 旧归档结构（需求文件在根目录、无 requirements/ 子目录）各角色回退到旧逻辑处理
- 旧归档有 task.md 无 task.json：读侧命令不再回退解析 task.md（fail-loud `TASK_JSON_NOT_FOUND`）；先 `rdd-flow.cmd -Command migrate -Archive <path>` 一次性迁移为 task.json
- 旧 task.md 格式（无路由总览、含已废弃的「角色参与计划」章节或旧版 ✅⬜ 状态表）各角色忽略 `角色参与计划`，从路由总览派生参与信息
- 旧 rdd-flow 脚本会先在根目录查找需求文件，找不到时回退到 `requirements/` 子目录
