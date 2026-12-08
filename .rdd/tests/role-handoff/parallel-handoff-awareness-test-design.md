# 上游交接并行感知 — QA 测试先行说明（DEV 实现契约）

> 需求：`requirements/parallel-handoff-awareness.md`（R11–R16 / 验收标准 1–7）
> 归档：`2026-12-07-dsh-session-grouping-and-parallel-handoff`
> 功能归属：`role-handoff`（复用既有用例库，未新建功能；TC-265–TC-350 共 18 条）
> 测试代码：`.rdd/tests/role-handoff/parallel-handoff-awareness-qa-verify.ps1`
> 本说明只依需求文档编写，不含 CTO 设计内容（QA 不读 `design/`）。

## 1. 测试先行形态与运行方式

| 模式 | 命令 | 含义 |
|------|------|------|
| 出厂自检 | `powershell -NoProfile -File .rdd/tests/role-handoff/parallel-handoff-awareness-qa-verify.ps1 -Mode baseline` | 只判定回归锚（6 条），新行为用例 SKIP；**当前必须 exit 0**，证明夹具/探针/引擎调用链可用 |
| 契约全量 | `powershell -NoProfile -File .rdd/tests/role-handoff/parallel-handoff-awareness-qa-verify.ps1 -Mode full` | 回归锚 + 新行为契约全量判定；**设计期为红属预期**，DEV 实现后应转全绿 |

退出码：`0` 全绿 / `1` 有用例失败 / `2` HARNESS ERROR（环境、夹具或脚本编码自检失败——红色若来自 exit 2 不是实现问题）。

脚本自检：文件必须带 UTF-8 BOM（PS 5.1 对无 BOM UTF-8 按 ANSI 解码）；另以字符码哨兵核对中文字面量未被误解码。夹具全部建在 `$env:TEMP` 的 throwaway git 仓库内，跑完自动清理。

## 2. 当前基线证据（2026-12-08，实现前）

- `-Mode baseline`：judged 6 / skipped 12 / failed 0 → **EXIT 0**
- `-Mode full`：judged 18 / failed 10（全部为 new-behavior）→ 红项 = 待实现契约：
  TC-265、TC-285、TC-310、TC-290、TC-300、TC-305、TC-330、TC-335、TC-340、TC-345

## 3. 契约面（测试断言什么 / 刻意不锚什么）

**断言（用户可感知面）**

1. `rdd-flow next -Format markdown` 对 DESIGN 多 owner 归档必须出现**显式分组语句**，同一语句内含「阶段」+ 阶段名 + 「可同时开始」+ 角色集（验收标准 1 原话）。
2. 该分组必须**逐组与 task.json 数据同源**：角色 ∈ 该阶段白名单、且是该阶段某任务的 `currentOwners` 成员；IMPL 单角色不产并行组；跨阶段不并集（R12）。
3. 单角色路由（`["CTO"]`）与 IMPL（`["DEV"]`）不得出现并行提示；单角色块的人读结构不变（AC-4 / AC-7 回归）。
4. `next` JSON 既有字段全部保留，并行信息只能增量（AC-7 回归锚）。
5. `transition-guide` Step 2（展示指引）/ Step 3（三选项话术：同时 / 子集 / 逐个 + 「由你定」）/ planner-takeover（并行替代路径）文案落实（AC-1/2/3/5）。
6. `archive-rules` 第 5 步 + `artifact-routing` 的并行提示口径使用「可同时开始」；`rdd-pm/SKILL.md` planner-takeover 并列并行路径（R11/R14）。
7. `rdd-cto` / `rdd-ux` / `rdd-qa` SKILL.md 交接段带并行指引（R16 对称性）。
8. preset 一致性：`node scripts/build-dsh-presets.mjs --check` 退出 0（角色卡/引擎段被内联时的部署面核对；源码仓只读，不装配用户域 `$DSH_HOME`）。

**刻意不锚（给设计留空间，避免过度规定实现）**

- 不锚 `next` JSON 新字段名/结构（只要求既有字段兼容 + markdown 可感知；若新增字段，命名由设计定）。
- 不锚角色数组的排序（只要求"显式分组"而非"字典序拼块"；DESIGN 组内 CTO/UX/QA 顺序不限）。
- 不锚分组渲染的具体句式，只要求同一分组语句同时含阶段名、标记词与角色集；列表续行也算同组。
- 不锚具体命令调用次数/后端（`start-role` 的并行循环语义由既有 transition-guide 注记保底，TC-295 守）。

## 4. 用例清单

| 用例 | 优先级 | 验收 | 断言面 |
|------|--------|------|--------|
| TC-265 | P0 | AC-1 | DESIGN 三 owner → next markdown 显式分组 |
| TC-270 | P0 | AC-1 | next JSON 角色集 = owners、task 带 phase（同源，回归锚） |
| TC-275 | P0 | AC-4 | 单角色不提并行、结构不变（回归锚） |
| TC-280 | P0 | AC-4 | IMPL 不产并行提示（回归锚） |
| TC-285 | P1 | AC-6 | CTO 上游 UX+QA 可同时开始 |
| TC-290 | P0 | AC-2 | Step 3 三选项话术 |
| TC-295 | P1 | AC-2 | 并行交接注记保留（回归锚） |
| TC-300 | P1 | AC-3 | 不默认并行、用户选择后启动 |
| TC-305 | P1 | AC-5 | planner-takeover 并行替代路径 |
| TC-310 | P1 | AC-5 | longTask 触发时双路径并列 |
| TC-315 | P1 | AC-7 | set-route 白名单校验不变（回归锚） |
| TC-320 | P1 | AC-7 | next JSON 向后兼容（回归锚） |
| TC-325 | P2 | AC-1 | R12 跨阶段一致性（边界） |
| TC-330 | P1 | AC-1 | transition-guide Step 2 展示指引 |
| TC-335 | P1 | AC-4 | PM 路由判定/产物路由口径 |
| TC-340 | P1 | AC-5 | PM SKILL planner-takeover 并列并行 |
| TC-345 | P1 | AC-6 | CTO/UX/QA 角色卡交接段并行指引 |
| TC-350 | P2 | AC-6 | preset 一致性 `--check` |

## 5. DEV 实现提示（来自需求与架构约定，不含设计）

- `transition-guide.md` 是唯一双触点文件：本次只动 `Step 2` / `Step 3` / `planner-takeover` 段（#1 动 dsh 后端段，勿互改）。
- 角色卡改动后需重建 preset（源码仓 `scripts/build-dsh-presets.mjs`），否则 TC-350 红；装配用户域 `$DSH_HOME` 不由 worker 执行。
- 并行信息产生源必须与 `currentOwners` + `phase` 同源（R12）：不要另建角色名单或在话术层硬编码 CTO/UX/QA。
- 长程任务与并行提醒并存（AC-5），二者不是互斥分支。