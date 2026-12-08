# OpenSpec 单向同步导出（openspec-sync）

> **定位**：CodeRDD 归档 → OpenSpec 产出的**适配规则单源**。命令手册、配置 schema、映射表、capability 命名、delta 默认、覆盖策略、错误码都在本文；角色会话只经 CLI 调用，不自行拼装 openspec/ 文件。
> **归属**：归档 `2026-11-26-openspec-one-way-sync` 需求 #1（引擎侧）。#2 的角色流程接入、#3 的安装期选项都以本文为命令接口来源；`rdd-flow` 指针只读配置，不复制本文常量。
> **边界**：单向（CodeRDD → OpenSpec）、可选（未开启项目零变化）、`openspec` CLI 为可选外部依赖。

## 1. 心智模型

- **写面归引擎**：PM/CTO 永不直接写 `openspec/`。角色改写落在**归档内暂存区** `.rdd/changes/archive/<归档>/openspec/`，`publish` 把暂存区**纯复制**到 `openspec/changes/<归档短名>/` —— 与 task.json / decisions.jsonl 的「引擎写、角色只经 CLI」同模式。
- **两阶段**：PM 归档后 `stage`（proposal + specs 骨架）→ 改写 spec → `publish`；CTO 设计完成后 `stage`（补 design、刷新 tasks）→ `publish`。
- **归档不可逆**：完工信号 = 用户显式 `archive`。历史 change 一旦进 `openspec/changes/archive/`，同名 `publish` 直接拒绝。
- **单向**：不回写 `.rdd/`；`openspec/specs/` 的合并由 `openspec archive` 完成，引擎不模拟合并。
- **本地化整目录**：`enable` 会把 `.rdd/` 整目录标记为本地化（团队标准是 OpenSpec 时，CodeRDD 需求/设计稿只是工作底稿，不作为第二份 spec 入仓）。

## 2. 命令手册

入口：`rdd-engine/scripts/openspec-sync.cmd`（薄壳，等价 `.ps1`）。stdout 恒为**单个 JSON 信封**：

```
{ "success": true,  "data": { ... } }
{ "success": false, "error": { "code": "<ASCII 错误码>", "message": "<ASCII 一句话>" } }
```

| 命令 | 必需参数 | 可选开关 | 作用 |
|------|---------|---------|------|
| `enable` | — | `-PublishConfirm:$false` | 要求项目已 `openspec init`；写 `.rdd/openspec/config.json` 并维护 `.rdd/.gitignore` 托管块 |
| `disable` | — | — | 写回 `enabled=false`（拒绝被记住），摘掉托管块；不要求 `openspec/` 存在 |
| `stage` | `-Archive` | `-RefreshSpecs` | 归档 → 归档内暂存区（proposal / tasks / specs / 条件性 design） |
| `publish` | `-Archive` | `-DryRun` `-Force` `-Confirmed` | 暂存区 → `openspec/changes/<短名>/` + `openspec validate <短名> --strict` |
| `sync-tasks` | `-Archive` | — | task.json lifecycle → tasks.md 复选框（暂存区 + 已发布副本） |
| `archive` | `-Archive` | `-SkipValidate` `-Confirmed` | 前置校验 + 二次确认 + `openspec archive <短名> -y` |

- `-Archive` 接受**归档目录名**（在 `.rdd/changes/archive/` 下解析）或**绝对路径**；**不自动取最新归档**（同日多归档必然歧义，取错代价不可逆）。
- 归档短名 = 归档目录名去掉 `^\d{4}-\d{2}-\d{2}-` 前缀（避免 `openspec archive` 再叠一层日期）。

### agent 调用规范

1. `publish -DryRun` 看清单（`data.plan[]`，零写盘、不 validate）。
2. 把清单呈给用户，得到点头。
3. 带 `-Confirmed` 执行 `publish`（或让用户回答 stdin 的 `y`）。
4. `archive` 的二次确认**不可关**：`-Confirmed` 或 stdin `y`，二者必居其一。

## 3. 配置 `.rdd/openspec/config.json`

schema `rdd-openspec/1`。读侧**缺键取默认、未知键往返保留**（后续需求扩展不破读侧）。配置缺失 / `enabled=false` / JSON 损坏**同口径**：按未开启拒绝（fail-safe）——损坏的配置绝不放行任何写面。

| 键 | 默认 | 含义 |
|----|------|------|
| `schema` | `rdd-openspec/1` | 配置版本（未来扩展锚点） |
| `enabled` | `false` | 项目开关；`stage/publish/sync-tasks/archive` 的唯一开启门 |
| `publishConfirm` | `true` | publish 是否要确认；`enable -PublishConfirm:$false` 一次定下（R17） |
| `capabilityNaming` | `requirement-file` | capability 命名策略（当前唯一值：需求件文件名去 `.md`） |
| `overwritePolicy` | `skip` | 覆盖策略（`skip`；`-Force` 单次覆盖） |
| `openspecRoot` | `openspec` | openspec 根（相对项目根） |
| `excludeArchives` | `[]` | 显式排除的归档名；`stage` 见到即拒 `ARCHIVE_EXCLUDED`（预留给 #2/#3 的排除机制） |

`.rdd/.gitignore` 托管块（整目录本地化；用户原有规则不动、重跑幂等）：

```
# >>> coderdd openspec-sync >>>
*
# <<< coderdd openspec-sync <<<
```

git 可用且 `.rdd` 已有被跟踪文件时，`enable` 额外给一行 WARNING（脚本不动 git，需手动 `git rm -r --cached .rdd`）；最小 PATH（无 git）时静默跳过。

## 4. 映射表（stage 硬约束：有验收标准的骨架必须 `--strict` 可过）

| 产物 | 来源 | 规则 |
|------|------|------|
| `proposal.md` | `requirements/overview.md` | `# <overview 标题>`；`## Why` ← 整段搬移 `## 背景`（标题降一级为 `###`）；`## What Changes` ← `## 需求全貌…` + `## 需求索引`；`## Constraints` ← `## 关键约束`。`## Why` / `## What Changes` **无条件输出**（validate 硬门），来源段缺失时保留头 + 一行占位说明 |
| `tasks.md` | `task.json` | **分组**：键 = `phase`（REQ / DESIGN / IMPL / VERIFY 固定序）非空，否则 `currentOwners` 排序后 `+` 连接（legacy `phase=null` → `## 1. QA`，**不出现 null 分节**）；组序 = phase 组按固定序在前、owner 键组按字典序在后；标题 `## <组序号>. <键>`。**条目** `- [x]\|- [ ] <组序号>.<组内序号> <title> - owner: <owners>`：前导编号的**第一位必须等于所在组序号**（OpenSpec `--strict`：`Task "2.2" is under group 1, but its leading number points to group 2` → S1 集成验收 F1），组内序号按 `task.id` 升序从 1 连续递增，编号**全文件唯一**（重复 ID 同为 strict warning）；`task.id` **不进编号**（稳定身份在 task.json，编号是位置投影，阶段迁移会重编号）；`completed` → `[x]`，其余 `[ ]`；内容不含时间戳（幂等）。整文件重生成、引擎所有，不支持手工加任务（细化走 task.json） |
| `specs/<capability>/spec.md` | 需求件（`task.json tasks[].requirement` 的文件名集合；`overview.md` 永不是 capability） | capability = 需求件文件名去 `.md`（R10）；`# <capability>` + `## ADDED Requirements` + `### Requirement: <需求件标题>` + 正文一句含 **`SHALL`**（取 `- **描述**：` 首句）；**每条验收标准 → `#### Scenario: 验收标准 <n>`**，`- **WHEN** …` / `- **THEN** …`（首个「时」或「后，」处切分；切不开则 WHEN=通用触发语、THEN=标准全文）。验收列表识别 2/3 空格缩进编号与全角冒号。无验收标准 → 空 `## ADDED Requirements` + 注释 + WARNING「validate --strict 将失败直到补写 Requirement」 |
| `design.md` | `design/*-cto.md` + `*-cto-decisions.md`（仅 `designDocs[].status=ready` 登记者；主文档在前、decisions 在后） | `# Design` + 每文档 `## <相对路径>` + 原文；无已登记 CTO 设计则**不生成**（已有旧文件不动）。UX 设计不入（HTML mockup 无对应物） |

- **delta 默认全 `ADDED`**：依赖 OpenSpec 合并时「已存在 → 隐式 MODIFIED」兜底（R12）。MODIFIED 自动判定是范围外演进项。
- **stage 重跑**：`proposal.md` / `tasks.md` / `design.md` 覆盖刷新；已存在的 `specs/*/spec.md` **跳过并列出**（`data.skipped[]` 点名 capability）；`-RefreshSpecs` 先 WARNING「将丢失已改写内容」再全量重生成。
- **写面**：仅归档暂存区；`.rdd/` 内新增文件 ⊆ 暂存区 ∪ `.rdd/openspec/`。

## 5. publish 清单语义与 validate

- 递归遍历暂存区；目标相对路径 = `<openspecRoot>/changes/<短名>/<相对路径>`。
- `tasks.md` **每次都写**（引擎投影，R11）；其余文件：目标不存在 → `create`；存在且 `-Force` → `overwrite`；存在 → `skip`。
- `-DryRun` 只输出 `data.plan[]`（含 `path` / `action` / `target`），不写、不 validate、退出 0。
- 信封：`data.plan / written[] / skipped[] / overwritten[] / cli{found,path} / validate{skipped,exitCode,output[]} / notes[]`。
- CLI 在场：写完自动 `openspec validate <短名> --strict`，输出逐行进 `data.validate.output[]`；失败时整段拼进 `error.message`（`VALIDATE_FAILED`），退出码原样透传（CLI 返 0 而判定失败 → 1）。
- CLI 缺失：仍完成全部写入，`data.notes[]` 给出 `SKIPPED validate / archive (openspec CLI not found on PATH)`，退出 0。
- **确认门**（受 `publishConfirm` 控制）：`-Confirmed` 直接通过；给了 stdin 但答非 `y/yes` → `CONFIRM_REQUIRED` 且零写入；完全没有 stdin 通道（agent/CI 无管道）→ 不阻塞、继续发布并在 `notes[]` 记录「确认被跳过」。交互式终端下按配置询问。

## 6. sync-tasks 与 archive

- `sync-tasks` 重生成 `tasks.md` 写回暂存区；`openspec/changes/<短名>/` 已存在则同步已发布副本，不存在**只记 note、不创建**（不擅自补发布区）。幂等：重复执行字节一致（无时间戳）。
- `archive` 守卫顺序（**全部在写入前**）：

  | 门 | 判据 | 失败码 |
  |----|------|--------|
  | G1 | 项目已开启 | `SYNC_DISABLED` / `CONFIG_INVALID` |
  | G2 | 归档存在 + `task.json` 可解析 | `ARCHIVE_NOT_FOUND` / `TASK_JSON_INVALID`(exit 3) |
  | G3 | `openspec/changes/<短名>/` 存在（先 publish） | `STAGING_MISSING` |
  | G4 | `task.json` 全部 lifecycle = `completed` | `TASKS_INCOMPLETE` |
  | G5 | `validate --strict` 通过；CLI 缺失须显式 `-SkipValidate` | `VALIDATE_FAILED` / `CLI_MISSING` |
  | G6 | 二次确认（**不可通过配置关闭**） | `CONFIRM_REQUIRED` |

- 末步：CLI 在场 → `openspec archive <短名> -y`（`-y` 免交互，agent/脚本环境必需），退出码透传（失败 `CLI_ARCHIVE_FAILED`）；CLI 缺失且已 `-SkipValidate` → 打印 `SKIPPED archive (openspec CLI not found on PATH)`、退出 0、**不动任何文件**。
- 本 CLI **永不**执行 `openspec init`，永不创建 `openspec/` 或 `openspec/config.yaml`。

## 7. openspec CLI 调用

- 定位：`Get-Command` 按 `openspec.cmd` / `openspec.exe` / `openspec.bat` 白名单首个命中（**跳过 `.ps1`**，`docs/code-quality.md` §6.3）。
- 调用：工作目录 = 项目根（CLI 作用于最近 `openspec/` 根）；stdout/stderr 异步双读避免管道死锁；逐行按序拼接，退出码取子进程真实值。
- 命令：`validate <短名> --strict`；`archive <短名> -y`。

## 8. 错误码

| 码 | 退出码 | 含义 |
|----|-------|------|
| `INVALID_COMMAND` | 1 | `-Command` 缺失/未知 |
| `MISSING_ARCHIVE` | 1 | 该命令要求 `-Archive` |
| `ARCHIVE_NOT_FOUND` | 1 | 归档目录不存在 |
| `ARCHIVE_EXCLUDED` | 1 | 归档被 `excludeArchives` 排除 |
| `SYNC_DISABLED` | 1 | 配置缺失 / `enabled=false`（含一行 enable 指引） |
| `CONFIG_INVALID` | 1 | 配置 JSON 损坏（按未开启处理，fail-safe） |
| `OPENSPEC_ROOT_MISSING` | 1 | `openspec/` 根不存在（不补建，提示先 init） |
| `OVERVIEW_MISSING` | 1 | 归档缺 `requirements/overview.md`（stage 需要它建 proposal） |
| `TASK_JSON_INVALID` | 3 | task.json 缺失/不可解析（数据损坏） |
| `STAGING_MISSING` | 1 | 暂存区 / 已发布 change 不存在（先 stage / 先 publish） |
| `PUBLISH_TARGET_ARCHIVED` | 1 | 历史已归档同名 change（归档不可逆，不覆盖历史） |
| `TASKS_INCOMPLETE` | 1 | 仍有任务 lifecycle 非 completed |
| `CLI_MISSING` | 1 | CLI 缺失且未给 `-SkipValidate`（archive 门） |
| `VALIDATE_FAILED` | CLI 原值 | `validate --strict` 未通过（失败项进 message） |
| `CONFIRM_REQUIRED` | 1 | 未给出确认（答非 y / stdin EOF / 显式拒绝） |
| `CLI_LAUNCH_FAILED` | 2 | CLI 在场但无法启动（环境错） |
| `CLI_ARCHIVE_FAILED` | CLI 原值 | `openspec archive` 返回非零 |

## 9. 编码与环境

- 产出 `.md` / `.json` 一律 **UTF-8 无 BOM + LF**（BOM 会污染 `# 标题` 首行；CRLF 破坏「重跑字节一致」）。脚本本体 UTF-8 **带 BOM**（`docs/code-quality.md` §6.1）。
- 信封与错误消息**纯 ASCII**（Windows cmd 参数链会吞中文，§6.4）；中文解释只在本文。
- 非 git / 非 dsh 环境全量可运行：项目根按 `engine-location.md` 的「项目根定位链」解析（`RDD_PROJECT_ROOT` → git → `.git` 祖先 → `.rdd/install.json` 祖先 → cwd）。
- 不修改 `rdd-flow.ps1` / `delivery-bridge.ps1` / `start-role.ps1`；本 CLI 是独立数据面脚本（`Resolve-RepoRoot` 冻结镜像第 10 个成员）。