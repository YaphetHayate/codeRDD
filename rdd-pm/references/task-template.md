# task.json Schema

> **定位**：PM 归档时 task.json 的字段定义与填写指南。完整的路由操作协议（CLI 命令、各角色用法、流转语义）见 `rdd-engine/references/task-routing.md`。
>
> **重要声明**：路由总览为 PM 参考建议，CTO/DEV 可在设计阶段重新组织工作划分（合并、拆分、重排优先级），不受此表约束。
>
> **单一信息源**：`currentOwners` 是角色参与/并行/完成状态的唯一来源。

---

## 位置

`.rdd/changes/archive/<archive-name>/task.json`

## Schema

```json
{
  "version": 1,
  "archive": "<archive-dir-name>",
  "generatedAt": "<ISO datetime, CLI 自动维护>",
  "tasks": [
    {
      "id": 1,
      "title": "需求标题",
      "requirement": "requirements/<name>.md",
      "currentOwners": ["CTO"],
      "phase": "DESIGN",
      "designDocs": [
        { "path": "design/<name>-cto.md", "status": "pending" }
      ],
      "currentWorker": [],
      "remark": "备注（可选）",
      "lifecycle": "active"
    }
  ]
}
```

## 字段填写指南

| 字段 | PM 归档时如何填 | 后续由谁更新 |
|------|----------------|-------------|
| `id` | 不填，CLI 自动编号 | CLI 维护 |
| `title` | 需求标题（对应需求文档一级标题） | — |
| `requirement` | 需求文件路径（归档相对，如 `requirements/fixbug.md`） | — |
| `currentOwners` | 该需求的下一条处理角色。单角色 `["DEV"]`，并行 `["CTO","UX"]` | CLI `set-route` |
| `phase` | 一般**不填**（CLI 按 owner 集自动推断：`["CTO"]`/`["CTO","UX"]`→`DESIGN`、`["DEV"]`→`IMPL`、`["PM"]`→`REQ`）。**唯一必填场景**：测试先行路由 `["QA"]` 必须显式 `"phase": "DESIGN"`——缺省会推断为 `VERIFY`（无实现的验收阶段，语义错误） | CLI `set-route`（跨阶段切换/回退时随 `-Phase` 原子更新） |
| `designDocs` | 预填预期设计文档位置，`status` 设为 `"pending"`；无设计文档填 `[]` | CLI `add-design`（CTO/UX 归档设计时） |
| `currentWorker` | 不填（CLI 维护，缺省 `[]` = 空闲）。运行期由各角色 `claim` 写入认领记录（`[{ "<角色>": "<认领时间>" }]`），表达"该任务的某责任人正在处理" | CLI `claim`（认领/`-Force` 抢占）；`reject`/`complete`/`reopen`/`deprecate`/`set-route` 自动剔除失效认领 |
| `remark` | 并行标注、特殊说明；无则空字符串 | CLI `reject` 追加驳回摘要 |
| `lifecycle` | 不填（默认 `"active"`） | CLI `complete`/`reopen`/`deprecate` |

## 路由判定（PM 归档时设置 `currentOwners`）

按 `references/artifact-routing.md` 的路由判定规则：
- 简单需求、单一模块/功能、无架构影响 → `["DEV"]`
- 涉及多模块/架构变更/技术选型 → `["CTO"]`
- 涉及页面设计/UI/交互体验 → `["UX"]`
- 测试先行（验收用例设计先导）→ `["QA"]` + 显式 `"phase": "DESIGN"`
- 复合需求（技术+视觉）→ 耦合（UX 依赖 CTO 方案）：先 `["CTO"]`，CTO 完成后 `set-route -To "UX"` 阶段内交接（串行由数据层保证）；独立可并行：`["CTO","UX"]`（并行语义，双方均可立即认领）或拆分两个需求文档分别路由

## 生成方式

PM 归档时调用 CLI 初始化（**不要手写 task.json**）：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\rdd-flow.cmd" -Command init -Archive ".rdd/changes/archive/<name>" -TasksFile ".rdd/changes/archive/<name>/tasks-init.json"
```

`tasks-init.json` 内容为 tasks 数组（UTF-8 无 BOM），示例：

```json
[
  {
    "title": "支持单需求多角色并行流转",
    "requirement": "requirements/multi-owner.md",
    "currentOwners": ["CTO", "UX"],
    "designDocs": [
      { "path": "design/multi-owner-cto.md", "status": "pending" }
    ],
    "remark": "复合需求（前后端独立），CTO+UX 并行"
  },
  {
    "title": "修复登录Bug",
    "requirement": "requirements/fix-bug.md",
    "currentOwners": ["DEV"],
    "designDocs": []
  },
  {
    "title": "支付链路验收用例设计",
    "requirement": "requirements/qa-first.md",
    "currentOwners": ["QA"],
    "phase": "DESIGN",
    "designDocs": [],
    "remark": "测试先行：phase 必须显式 DESIGN，缺省推断为 VERIFY"
  }
]
```

## 历史兼容

- 旧归档（有 task.md 无 task.json）：读侧命令**不再回退解析 task.md**（缺失即 fail-loud `TASK_JSON_NOT_FOUND`），先 `migrate` 一次性迁移后再读
- 迁移旧归档：`rdd-flow.cmd -Command migrate -Archive <path>` 将 task.md 转为 task.json
- 旧 task.md 的「角色参与计划」章节、✅⬜ 状态表一律忽略
