# 设计 skill 接入层 — 契约与维护手册

> 本目录是设计 skill（Frontend Design / Impeccable / UI/UX Pro Max / apple-design）的**引用契约 + 规则分层真相源 + 安装配方**。skill 本体不随框架分发，装在项目 `.rdd/design-skills/installed/` 下；运行时由 `ux-skill-policy` 机械判定策略，UX 只读消费。
>
> 相关脚本：`rdd-engine/scripts/ux-skill-policy.ps1`（读侧）、`rdd-engine/scripts/ux-skill-install.ps1`（一键安装）。本文与两个脚本共同构成契约单源。

## 1. 三态模型（策略开关）

状态由「策略文件是否存在」×「`mode` 取值」共同表达，不新增字段：

| 状态 | 判定 | UX 行为 | 下游（#2/#3/#4） |
|---|---|---|---|
| **未初始化** | `.rdd/design-skills/policy.json` 不存在 | 首次进入 Stage 1 询问一次是否初始化；同意 → 一键安装；拒绝 → 视同 off、本会话不再问 | 视同 `off`（读侧 `mode` 非 on），零激活 |
| **off** | 文件存在且 `mode=off` | 只读、不征询、不写 | 现状零改动 |
| **on** | 文件存在且 `mode=on` | 按 `moments` / 风格信号 / 用户覆盖路由 skill | 按三时刻规则注入 / 过门 |

- `on` / `off` **仅表开关**；「未初始化」不是 `off` 的同义词——它带一次初始化询问。
- **文件损坏 / 缺字段 / 枚举非法 / 未知 skill** → fail-safe 回落 `off` + `notice`，**不**回到未初始化（避免「问 → 装 → 文件仍坏 → 再问」的修复环）。用户删文件才会回到未初始化。
- `on` 而任一必需 skill 在既定落位缺失 → **fail-loud**：`Resolve` / `Preflight` 退出码 2，`missing[]` 逐条点名；UX 中止派遣、不派任何子代理，提示用户自行运行安装脚本（UX 不代跑）。
- 初始化后 UX **只读、不写、不征询**；唯一的写动作是一键安装脚本，且仅在未初始化态经用户显式同意后发生。

## 2. 落位与目录布局

```
<项目根>/.rdd/design-skills/
├── policy.json                  # 策略文件（运行时数据；不存在 = 未初始化）
├── lock.json                    # 安装回执（脚本写；实际安装 commit）
├── installed/
│   ├── frontend-design/         # skill 本体（不进 .agents/skills 等自动发现根）
│   ├── impeccable/
│   ├── ui-ux-pro-max/
│   └── apple-design/
└── .tmp-<id>-<guid>/            # 安装临时目录（成功后清理）
```

- 落位**不在** `.agents/skills` / `.dsh/skills` / `.opencode/skills` 等自动发现根，会话不会自动加载；只有策略 `on` 且 UX 按三时刻规则内联时才生效。
- `.rdd/` 是运行时数据目录，`coderdd update` 不会覆盖；本仓 `.gitignore` 忽略 `.rdd/design-skills/`（第三方本体 + 本仓验证用策略/回执不入框架仓）。
- 存在性检查 = `<项目根>/<install_path>/<entry>`（`install_path` 由 `index.json` 逐 skill 声明，当前取值 `.rdd/design-skills/installed/<skill_id>`；`entry` 默认 `SKILL.md`）。

## 3. `index.json` — 引用契约与安装配方

```json
{
  "$schema": "ux-design-skill-index",
  "skills": [
    {
      "skill": "frontend-design",
      "name": "Frontend Design",
      "source": "https://github.com/anthropics/skills",
      "pinned_ref": "<40 位 commit SHA>",
      "subpath": "skills/frontend-design",
      "entry": "SKILL.md",
      "install_path": ".rdd/design-skills/installed/frontend-design",
      "install_cmd": "rdd-engine/scripts/ux-skill-install.cmd -Skill frontend-design",
      "moments": ["pre_brief", "during_generation"],
      "ruleset_version": "1.0.0",
      "layered_at": "<ISO8601>",
      "reviewed_by": "<审阅人 / pending-user-review>",
      "record": "frontend-design.json"
    }
  ]
}
```

- `pinned_ref` 是**钉住权威**（40 位 commit SHA，维护期选定 = 规则分层基准）；`lock.json` 记录实际安装值，`Inventory` 比对两者报 `match`。上游更新不自动流入；升级 = 改 `pinned_ref` + 重做分层 + 重装。
- `source` 可为 `https` / `ssh` 仓库 URL；也可为**本地路径**（离线 / 自托管 / 单测夹具）。本地路径模式会先用 `git rev-parse HEAD` 校验 pin，再复制 `subpath`。
- `install_path` / `install_cmd` 为配置中心未来快捷安装入口的机读钩子；本批不实现入口。
- `moments[]` 声明该 skill 可被哪些时刻使用（`pre_brief` / `during_generation` / `post_generation`）；策略里引用不适用时刻 = 配置错误 → fail-safe off。

v1 四 skill 的默认时刻：

| skill | moments | 用途 |
|---|---|---|
| `frontend-design` | `pre_brief`, `during_generation` | 默认 skill：设计思考 + 工艺规则注入 |
| `impeccable` | `post_generation` | 生成后规则门（`detect` 行映射硬/软清单） |
| `ui-ux-pro-max` | `pre_brief`, `during_generation` | 方向定制素材源（只收规则，CSV/素材库不进记录） |
| `apple-design` | `pre_brief`, `during_generation` | 按需：风格信号 / 用户覆盖点名时才挂载 |

## 4. `<skill_id>.json` — 规则分层真相源

```json
{
  "$schema": "ux-design-skill-rules",
  "skill": "frontend-design",
  "ruleset_version": "1.0.0",
  "pinned_ref": "<40 位 commit SHA>",
  "generated_at": "<ISO8601>",
  "generated_by": "DEV maintenance-time distillation",
  "source_repo": "https://github.com/anthropics/skills",
  "reviewed_by": "<审阅人 / pending-user-review>",
  "rules": [
    {
      "id": "frontend-design/C-001",
      "layer": "craft",
      "usage": ["think", "inject"],
      "text": "……",
      "source": "SKILL.md#Design principles"
    }
  ]
}
```

- `layer`：`craft`（工艺，方向无关、无条件生效）/ `aesthetic`（美学立场，让位方向主变量）。
- `usage`：`think`（简报前设计思考）/ `inject`（生成中内联）/ `detect`（生成后规则门）。
- `id` 全仓唯一：`<skill>/<C|A>-NNN`；#2 留痕 / #4 硬软清单按 ID 引用。
- `source` 必填：上游 `文件#标题`；**无出处不采纳**（R8 可审计）。分层在维护期完成，运行时不由 LLM 判定归属。
- 预算（蒸馏后）：单 skill 工艺层 `inject` ≤25 条 / ≤2000 字符；美学层 `inject` ≤15 条 / ≤1200 字符；两者合计 ≤35 条 / ≤3000 字符。`Layers` 输出 `totals` 供测量；#2 可按实测修订阈值。

## 5. `policy.json` — 策略文件

```json
{
  "$schema": "ux-design-skill-policy",
  "mode": "on",
  "moments": {
    "pre_brief": "ui-ux-pro-max",
    "during_generation": "frontend-design",
    "post_generation": "impeccable"
  },
  "style_signals": [
    { "skill": "apple-design", "keywords": ["苹果风", "Linear 式"] }
  ],
  "rules": { "pre_brief": "……自说明块……" }
}
```

- `mode` 仅 `off` / `on`；值域外 / 缺字段 → fail-safe off + `notice`。
- `moments` 三键齐全；值为已知 skill 或显式 `"none"`（显式跳过 = 用户意图，信号 / 覆盖均不改写）。
- `style_signals[]` 可选；`styleMap`（关键词→skill 的对象）为兼容别名。UX 做关键词匹配后经 `-SignalSkill <id>` 传入单个命中。
- `comparison`（可选，#3 对照模式）：`{ "enabled": false, "pair_with": "a" }`——`enabled` 布尔缺省 `false`（缺键 = 关闭）；`pair_with` 为配对方向稿的 manifest id（`a` / `b` / `c`，缺省 `a`）。**生效前提**：`Resolve.state = on` 且 `comparison.enabled = true`，两者缺一不派对照稿；`off` / 未初始化 / 关闭时不多派、不报错、零残留（仅用户显式开过对照时给一行提示）。UX 只读不写，经 `Resolve -Json` 的 `extensions.comparison` 读取（三态均透出、退出码不受影响）。
- `override`（可选，测试 / 未来配置中心键）：`{ "moment": "during_generation", "skill": "apple-design" }` 或字符串 `off`；会话覆盖**不落盘**，正式流程经 `-OverrideSkill` 参数传入。

策略文件写者：一键脚本（仅首写、文件不存在时）/ 用户手改 / 配置中心（后续）。UX 不直接编辑。

## 6. `lock.json` — 安装回执

```json
{
  "skills": {
    "frontend-design": {
      "source": "https://github.com/anthropics/skills",
      "requested_ref": "<40 位 commit SHA>",
      "pinned_ref": "<40 位 commit SHA>",
      "installed_at": "<ISO8601>",
      "path": "<绝对安装目录>"
    }
  }
}
```

- 脚本每成功一个 skill 即写回执；失败不写策略、成功者保留回执（重跑自动跳过 → 天然续跑）。
- 幂等判据：目标目录 + `entry` 文件 + 回执 `pinned_ref` 三者齐且等于 `index.json` 的钉住值 → 跳过。

## 7. 读侧 CLI `ux-skill-policy`

定位引擎后调用：

```powershell
& "$rdd\scripts\ux-skill-policy.cmd" -Command Resolve -Root <项目根> -Json [-SignalSkill <id>] [-OverrideSkill <id>|off]
& "$rdd\scripts\ux-skill-policy.cmd" -Command Inventory -Root <项目根> -Json
& "$rdd\scripts\ux-skill-policy.cmd" -Command Layers -Skill <id> [-Layer craft|aesthetic] [-Usage think|inject|detect] -Json
```

- `-Command` 缺省 = `Resolve`；`Preflight` / `-Preflight` / `-Check` 为 Resolve 的派遣前置别名。
- `-Root` 覆盖项目根（策略文件、安装/存在性检查、解析链前三 link 均以其为根；服务测试隔离根与显式覆盖）。
- 退出码：`0` 判定完成 / `2` on 态缺必需 skill（fail-loud）/ `1` 用法或内部错误。
- `Resolve` 输出（裸对象，无包装键）：
  - `state`（`uninitialized` | `off` | `on`）、`mode`（`off` | `on` | `null`——未初始化时为 `null`，表示「无开关可言」）、`initialized`（bool，恒等于 `state ≠ uninitialized`）、`degraded`、`notice`
  - `root` / `record_root` / `policy_path` / `install_root` / `lock_path`
  - `moments{pre_brief,during_generation,post_generation}`（生效值；未初始化 / off 为空串；同时提供 `beforeBrief` / `duringGeneration` / `afterGeneration` 别名，供 QA 适配层映射，值相同）
  - `effective{pre_brief,during_generation,post_generation,source}`（`source`：`uninitialized` | `policy` | `style-signal:<id>` | `user-override`）
  - `styleMap`（关键词→skill）、`styleSignals[]`、`override`、`rulesets{skill:"<version>@<pinned_ref>"}`
  - `skills[]`（`skill` / `installed` / `install_path` / `path` / `entry` / `pinned_ref` / `lock_ref` / `match` / `layered` / `record` / `ruleset_version` / `moments` / `install_cmd` / `recipe`）
  - `missing[]`（`skill` / `expected_path` / `install_cmd`）、`installer`、`initialized`、`needsInitialization`
- `Inventory`：未初始化态亦可调用；输出路径 + `skills[]`（含 `recipe{source,pinned_ref,subpath,entry}` 与 `install_cmd`）+ `policy_example_path`，安装脚本据此取配方（`index.json` 的唯一读取点）。
- `Layers`：`-Layer` / `-Usage` 为 AND 过滤（`-Usage` 为包含语义）；空集返回 `rules: []` 不报错；`totals{rules,chars}` 为过滤后集合计。
- 记录解析链（首个含 `index.json` 者为准）：`<根>/.rdd/skills/rdd-ux/references/design-skills/` → `<根>/.agents/skills/rdd-ux/references/design-skills/` → `<根>/rdd-ux/references/design-skills/` → `$DSH_HOME/skills/rdd-ux/references/design-skills/` → `~/.dsh/skills/rdd-ux/references/design-skills/` →（只读兜底）脚本所在仓库/安装根的 `rdd-ux/references/design-skills/`。兜底用于测试隔离根与框架仓自测，不改变生产链语义。

## 8. 一键安装 CLI `ux-skill-install`

```powershell
& "$rdd\scripts\ux-skill-install.cmd" [-Root <项目根>] [-Skill <id>]... [-Mode off|on] [-WhatIf] [-Json]
```

流程：

1. 经 `ux-skill-policy -Command Inventory -Json [-Root]` 取 `record_root` / `install_root` / 配方（不自行解析 `index.json`）；
2. 前置检查：`git` 在 PATH、`pinned_ref` 为 40 位 commit、策略模板在盘；
3. 逐 skill：已满足幂等判据 → 跳过；否则按 `source` 取 `subpath`（远程仓库 `git fetch --depth 1 origin <pin>` + 检出；本地路径先校验 HEAD）；
4. 校验 `<subpath>/<entry>`；Impeccable 源树只有 `SKILL.src.md` 时，以 `SKILL.md` 为 `entry` 的配方会生成同名副本（构建产物，内容不改）；
5. 整目录替换到 `installed/<id>/`，写 `lock.json`；
6. **最后**：`policy.json` 不存在 → 复制 `policy.example.json` 并把 `mode` 置为 `-Mode`（缺省 `off`）；已存在不覆盖；
7. 任一 skill 失败 → 退出 2、不写策略、成功者保留回执（重跑续跑）。

`-WhatIf` 只读预演（零写入）；`-Json` 输出 `root` / `install_root` / `lock_path` / `policy_path` / `skills[]{skill,status,path,requested_ref,pinned_ref,error}` / `policy{status,mode}` / `changed`。**脚本不自动运行**：无 hook、不被派遣通道 / preset / 插件 / 看板自动调用；仅在未初始化态经用户显式同意后由 UX 触发，或用户自行运行。

## 9. 三时刻消费规则与优先级

| 时刻 | 取哪些行 | 消费方 |
|---|---|---|
| 简报前 | `usage` 含 `think`（工艺 + 美学；美学仅作考量、让位方向） | UX 做设计思考（#2 定义步骤） |
| 生成中 | `layer=craft ∧ usage` 含 `inject`；**美学层仅当该 skill 由风格信号 / 用户覆盖选中且含 `inject` 时内联** | UX 以「ID + text」逐条原样写入简报工艺规则段 |
| 生成后 | impeccable 记录中 `usage` 含 `detect` 的行 | #4 映射到硬 / 软清单 |

优先级：`-OverrideSkill <id>`（`source=user-override`）> `-SignalSkill <id>`（`source=style-signal:<id>`）> 时刻默认（`source=policy`）。信号与覆盖只替换 `pre_brief` / `during_generation`；`post_generation` 恒取时刻默认（门规则集不随会话漂移）；显式 `"none"` 不被信号 / 覆盖改写；`-OverrideSkill off` → 本次整体 off。多信号命中由 UX 询问用户后传单个 `-SignalSkill`；会话覆盖仅下一次派遣、不落盘。

## 10. 安装、升级与分层维护

- **首次初始化**：UX 在未初始化态询问（dsh 经 `ask_user_question`；选项「初始化 · 保持关闭（推荐）/ 初始化 · 并开启 / 暂不初始化」）。同意 → 运行一键脚本（`-Mode on` 仅当用户选「并开启」）→ 重新 Resolve；拒绝 → 视同 off、不写文件；脚本失败 → 展示摘要、视同 off 继续、不重试。
- **规则记录的前置输入**：记录每条须带上游 `source`。用户在框架仓（coderdd 根）显式同意后运行一次 `ux-skill-install.cmd`，把 4 skill 装到 `coderdd/.rdd/design-skills/installed/`（已 gitignore），DEV 只读蒸馏出 `index.json` + 4 份记录（`reviewed_by` 由用户审阅留痕）；入仓的是清单 + 记录，不是 skill 本体。
- **升级**：改 `index.json` 的 `pinned_ref` → 重跑安装（幂等补装）→ 按新上游重做 4 份记录（旧记录不保留）→ 用户审阅。上游更新不会自动流入。

## 11. 配置中心接入路径（本批只留钩子）

`Resolve -Json` 即只读探测面（三态 / 解析状态 / 安装状态）；`Inventory -Json` 的 `recipe` + `install_cmd` 与安装脚本的 `-Json` 回执即快捷安装的未来后端（用户在配置中心点「安装」= 调同一脚本）；策略写入为后续第四个可写点（校验复用 `Resolve` + 原子写）。本批不实现入口。

## 12. QA 适配层绑定清单

测试先行套件（`.rdd/tests/ux-skill-policy/`，28 TC）与实现只经 `policy-adapter.ps1` 耦合：

| 位置 | 约定 |
|---|---|
| `PolicyCandidatePaths` | 首位 `.rdd\design-skills\policy.json` |
| `ResolverCandidatePaths` / `PreflightCandidatePaths` | `rdd-engine\scripts\ux-skill-policy.ps1` 首位；`-Root <dir> -Json` / `-Preflight -Root <dir> -Json` |
| `InventoryCandidatePaths` | 首选 `-Command Inventory -Root <dir> -Json`；备选 `rdd-ux\references\design-skills\index.json`（钉住键 `pinned_ref`） |
| `LayerCandidatePaths` | 4 个 `rdd-ux\references\design-skills\<id>.json` |
| `ConvertTo-UxPolicyState` | 新增 `state`（`uninitialized` / `off` / `on`）；`pre_brief` → beforeBrief、`post_generation` → afterGeneration |
| 夹具布局 | 假 skill 放 `<Root>\.rdd\design-skills\installed\<id>\<entry>`；隔离根内需 `.rdd\skills\rdd-ux\references\design-skills\index.json` + 规则文件 + `policy.example.json`（解析链首位） |
| 安装脚本用例 | `rdd-engine\scripts\ux-skill-install.ps1`（离线夹具用本地 `source` 路径） |
