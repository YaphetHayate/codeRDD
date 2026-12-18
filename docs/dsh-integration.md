# DSH 适配（DeepSeek Harness）

> codeRDD 平台无关（角色技能经 `.agents/skills/` / `.claude/skills/` 中立发现路径挂载到 OpenCode / Claude Code / ZCode / Codex / Warp），DSH 是其中获得**最深增强**的宿主：两个插件 + 一组 presets + 用户级安装形态。本文讲装了什么、怎么协作;安装操作见[安装指南](./installation.md)。

## 组件总览

| 组件 | 形态 | 提供的能力 |
|------|------|-----------|
| [dsh-rdd-explore](../dsh/dsh-rdd-explore/) 插件 | DSH 插件（完整安装默认包含） | 模型工具 `rdd_explore`（缓存优先探索）+ `rdd_models`（活模型目录）；探索缓存的 TS 字面镜像 |
| [dsh-rdd-goal-tree](../dsh/rdd-goal-tree/) 插件 | DSH 插件（完整安装默认包含） | goal-tree 只读状态条 + 规划者回调自动唤醒 + 引擎交接的 `/rdd-api` 载体（会话创建 / 徽章 / 重命名 / 投递；`session.create` 的**预设默认模型**钉住在此落地） |
| rdd presets ×8 | `@coderrdd/rdd-skills` profile bundle | 7 个角色与 `rdd-planner`，独立 auditor 预设按需生成 |

## rdd-explore 插件

全套安装时，DSH 在同一个 profile 中加载探索插件和依赖它的角色预设。探索语义见[探索缓存](./exploration-cache.md)。

- **模型工具 `rdd_explore`**：两分支工具（命中读摘要 / 未命中派 worker），worker 为最小权限纯研究者（toolFilter 只放行 read / read_image / glob / grep 四读工具），结构化输出六字段由插件代写代注册
- **模型工具 `rdd_models`**：枚举 `ctx.llm` 注册路由的可服务模型，条目 `{provider,id}` 与派遣覆盖一一对应——规划者派发前用它选模型，避免硬编码模型名落错路由
- **探索 worker 的模型**：每次未命中派遣前按[预设默认模型](#预设默认模型强快场景)的 `rdd-explore-worker` 条目解析（主 → 显式降级），命中则 `startActivation({ agentOptions })` 让 worker 首轮即落在配置模型上；均不可用则工具返回可操作错误且不派遣
- **周期维护**：维护定时器（默认 60 分钟）做双区新鲜度清理 + 热区 sweep（仅插件有定时器；引擎 PS CLI 调用驱动）
- **engineRoot 六级候选链**：config → `.rdd/skills/rdd-engine` → `.agents/skills/rdd-engine` → `rdd-engine` → 包内 vendored `assets/rdd-engine`（任意项目开箱即用）→ `~/.rdd/engine/current`
- **插件装完需重启 profile**（bundle 层启动时组合），其中包括预设补丁

## rdd-goal-tree 状态条插件

宿主插件也会为桥接任务采集[文件变更记录](../rdd-engine/references/task-changes.md)。采集在文件工具执行期间进行，使用当前会话绑定的认领信息。状态条 HTTP 查询仍为只读。需要关闭采集时将插件配置 captureTaskChanges 设为 false。

goal-tree 的 DSH 呈现层，**独立构建与分发**（`node scripts/build-dsh-goal-tree.mjs` → `dsh plugin --profile web add dsh-rdd-goal-tree.tgz`），功能语义见 [goal-tree](./goal-tree.md)。双半边结构：

- **宿主半边**：注册 `GET /rdd-goal-tree/runs?cwd=`（聚合 `.rdd/goal-trees` 状态文件，零写原语零锁）与 `GET /rdd-goal-tree/liveness`（会话活性，供 delivery-bridge reclaim 预检）；三层性能设计——并行聚合、per-run mtime+size 指纹缓存（2s TTL）、载荷瘦身（默认只回摘要，活跃 claim 或 `?run=` 才回全量）
- **浏览器半边**：`conversation.input.dock` 插槽渲染 GoalTreeBar（15s 轮询），视图按会话角色分档：Worker 视图（自己的节点 + 任务全文 + 文档 chips）> 规划者视图（全树 + 待裁定提示）> 退化全树 > 不渲染
- **PlannerCallbackWatcher**：监视回写账本新行，经 `agent.send(msg,'next-turn',true)` 投递规划者 inbox **并唤醒会话**；exactly-once 三层去重（内存 set + pending inbox 扫描 + run 级持久 marker）

## presets 体系

`scripts/build-dsh-presets.mjs` 从角色技能与规划者引导生成 `dsh/presets/dsh-agent-presets.patch.yml`。构建时将它原样放入 `rdd-skills.tgz` 的 `presets/cordis.patch.yml`。完整安装通过 DSH 的 `dsh.bundle.patch` 加载该文件，保留用户的 home 和 profile 补丁。旧的 `.agent-presets` 目录只为兼容保留。

- **移除裸 tool-subagent 工具行、替换为 rdd-explore 工具行**——装配层保证不存在绕过探索缓存的派遣路径
- **persona 内联 SKILL.md 正文**（含 dsh 环境适配节：路径基准 / rdd_explore 探索 / write 白名单 / start-role 交接）
- **forbiddenSkills 硬拒 rdd-\* 经 skill 工具加载**——角色卡只经 preset 装配，防双重人格
- `rdd-planner` 是第 8 组引导 preset：规划者（PLANNER）为引擎编排形态非角色卡，preset 仅作自举指针；`rdd-auditor` 默认退出产品面（评审内生于规划者会话，`--with-auditor` 按需重建）

**分层发现**：项目 `.agents\skills\` 同名技能自动覆盖用户级（DSH 原生机制，零配置）——`coderdd init` 项目布局与用户级安装并存不冲突。

## 预设默认模型（强/快场景）

codeRDD 自动拉起的角色会话（`start-role` / delivery-bridge / goal-tree dispatch）与探索 worker 默认跑在 DSH **部署默认模型**上；本功能让"每个预设用哪个模型"成为可手改的配置——重推理侧（PM / CTO / PLANNER）跑强模型，执行/探索侧（UX / DEV / QA / EVAL / PSE + 探索 worker）跑快模型——并且**在首轮请求之前**就生效，无需人工进会话切换。

**生效边界（确定性，不靠猜测）**：`start-role` 的 `session.create` 请求携带机读标记 `modelPolicy: "preset-config"`，**只有带该标记的请求**才解析配置；GUI 手动新建走网关 `/api`、不经插件的 `/rdd-api`，结构上不会被钉——手动新建的同预设会话、既有会话、`-ExistingSessionId` 复用会话、部署默认模型本身一律不变。钉模型走 `agents.create({ agentOptions })` + setup 内 `agent.model.select()`（会话级 `model/selection` 记录），**不触碰**会改写部署默认的 `agentDefaultModel.saveSelection`。

### 配置文件

两层**同构 JSON**，按预设 id 键控；项目级同预设条目**整体覆盖**用户级（不做字段级合并——换了 provider 不会沿用旧 model/effort，与 `git config` 的整键覆盖同理）：

| 层级 | 路径 | 说明 |
|------|------|------|
| 用户级 | `~/.rdd/preset-models.json` | 完整安装沿用部署默认值，保留已有文件。单独使用旧的 `install-dsh-plugin.ps1` 时会在首次安装写入推荐值 |
| 项目级 | `<仓库根>/.rdd/preset-models.json` | 仓库根取会话 workspace 的目录；默认随仓库走（团队共享），想私有化自行 `.gitignore` |

文件或条目**缺失** → 跟随部署默认（与未安装本功能时逐字节一致）。**每次创建/派遣现读文件**，改完即生效，无需重启 DSH。

**运维端可管理**：这两层文件在运营看板配置中心「预设默认模型」模块里**对等展示 + 合并有效值视图 + 逐层编辑**（用户级 / 项目级各自保存、原子写、非法输入 422 拒绝且原文件字节不变）——见[运营看板 · 写面 API](./ops-dashboard.md#写面-api配置域--受控删除)。

**键** = 预设 id：`rdd-pm` / `rdd-cto` / `rdd-ux` / `rdd-dev` / `rdd-qa` / `rdd-eval` / `rdd-pse` / `rdd-planner` / `rdd-auditor`（若部署存在）/ `rdd-explore-worker`。未知键与未知 preset id **忽略并告警**（随拉起输出透出）。

**值** = 路由对象，或字符串 `"default"`（显式"回落到部署默认"，用于项目级取消用户级映射）：

```jsonc
{
  // 强推理侧
  "rdd-pm":      { "provider": "deepseek", "model": "deepseek-v4-pro" },
  "rdd-cto":     { "provider": "deepseek", "model": "deepseek-v4-pro" },
  "rdd-planner": { "provider": "deepseek", "model": "deepseek-v4-pro" },

  // 执行/探索侧：可选 reasoningEffort，可选显式降级模型 fallback
  "rdd-dev": {
    "provider": "deepseek",
    "model": "deepseek-v4-flash",
    "reasoningEffort": "high",
    "fallback": { "provider": "deepseek", "model": "deepseek-v4-pro" }
  },
  "rdd-qa":             { "provider": "deepseek", "model": "deepseek-v4-flash" },
  "rdd-explore-worker": { "provider": "deepseek", "model": "deepseek-v4-flash" },

  // 项目级专用写法：取消用户级映射，本仓库的 UX 跟随部署默认
  "rdd-ux": "default"
}
```

### 可用性判定、降级与错误

模型是否可用**只以宿主活模型目录为准**（`llm.resolveCallConfig`：provider 路由未注册 / 模型不在活目录 / 不支持该 `reasoningEffort` 三类不合法一次判出）。顺序：**主模型可用 → 用主模型；不可用 → 用显式 `fallback`；两者皆不可用或未配 `fallback` → 报错**。解析与校验在**创建会话之前**完成——失败即拉起报错、**不创建会话、不投递指针**，绝不静默跑默认模型（配置损坏——JSON 非法、已知字段非法——同样 fail loud；这与探索缓存 `.rdd/exploration/search-config.json` 的"告警 + 用默认"语义**不同**，是有意为之：整条交付链跑错模型的代价远高于阻断一次拉起）。

错误文案会指出预设、配置来源绝对路径、不可用的 provider/model、降级结果，并给出三条修法：改 `"default"` / 修正路由 / 补 `fallback`。拉起输出示例：

```
[i] 预设模型: rdd-dev -> deepseek/deepseek-v4-flash (effort high)（主模型；来源: 项目级 D:\repo\.rdd\preset-models.json）
[i] 预设模型: rdd-dev -> deepseek/deepseek-v4-pro（降级模型——主模型 deepseek/deepseek-v4-flash 不可用；来源: 用户级 C:\Users\me\.rdd\preset-models.json）
[i] 预设模型: rdd-ux -> 部署默认（显式回落（"default"），来源: 项目级 D:\repo\.rdd\preset-models.json）
[i] 预设模型: rdd-qa -> 部署默认（未配置，跟随部署默认）
[!] 预设模型：已发送 modelPolicy=preset-config 但 session.create 回显缺失——本会话运行在部署默认模型上（…）
```

### 探索 worker

每次 `rdd_explore` **未命中派遣前**解析 `rdd-explore-worker` 条目，命中则 `startActivation({ agentOptions })`——worker 首轮请求即配置模型；主/降级均不可用则工具返回可操作错误且**不派遣**；未配置或 `"default"` 维持"继承父会话路由"。这是插件内部的装配层派遣，**不经** `subagent` 工具的"agent 可派遣模型白名单"，两者边界不同、互不改变。

### 排障

| 现象 | 原因 | 处理 |
|------|------|------|
| 拉起报 `preset-model-unavailable`，提示 provider 无 adapter | 推荐值（`deepseek/deepseek-v4-*`）与本机路由不匹配——需求已接受该语义 | 在任一角色会话用 `rdd_models` 查当前可派遣模型，改配置里的 provider/model；或给条目补 `fallback`；或改 `"default"` |
| 拉起报 `preset-models-invalid` | JSON 非法 / 已知字段非法（provider 空、`fallback` 写成字符串…） | 按错误里的绝对路径与字段名修正 |
| 拉起报 `preset-model-pin-failed` | 配了模型但插件自建路径失败（workspace 对插件不可见 / 无 agent registry / `agents.create` 被拒）——为避免回落到丢模型的宿主路径，**不创建会话** | 按错误内的 cause 处理后重跑；或临时改 `"default"` |
| 输出带 `回显缺失` 告警 | 请求打到了网关 `/api` 而非插件 `/rdd-api`（未安装 rdd-goal-tree 插件，或 `DshApiBase` 指向网关） | 钉模型仅 `/rdd-api` 载体生效——安装 goal-tree 插件；该次会话已按部署默认创建 |
| 会话起来了但工具调用失败 | 所配模型不支持 tool-calling（目录推断不出） | 换模型；挑模型时确认支持工具调用 |
| 改了配置没生效 | — | 每次 create/派遣现读，无需重启；检查改的是否是**当前仓库根**下的项目级文件，以及是否被项目级条目覆盖 |

**实现单源**：解析器只有 [`dsh/shared/preset-models.ts`](../dsh/shared/preset-models.ts) 一份源码，两个插件各持一份逐字节一致的副本（`src/_vendor/preset-models.ts`），构建脚本复制并校验（`--check` 漂移即失败）——改配置解析逻辑只改单源，勿手改副本。

## start-role 后端判据链

角色交接（4 步硬流程的最后一步）由 `start-role.cmd -Role <角色> -TaskId <n>` 承载，脚本按判据链**自动选后端**（agent 不判断模式）：

```
RDD_RUNTIME（显式覆盖）
  → DSH_WEB_URL（dsh 后端：自动创建 preset 绑定的会话并投递交接指针消息）
  → CLI 后端（自动开新终端窗口，预填 /rdd-<角色> 入口）
```

角色切换必须开新会话——上游长对话会污染下游，各后端都以新会话承载交接。协议细节见 [`rdd-engine/references/transition-guide.md`](../rdd-engine/references/transition-guide.md)。

dsh 后端的 `session.create` 请求携带机读标记 `modelPolicy: "preset-config"`，由 goal-tree 插件的 `/rdd-api` 载体按[预设默认模型](#预设默认模型强快场景)配置钉住新会话的模型并回显生效模型与来源（拉起输出 `[i] 预设模型: …` 行）；回显缺失时显式告警，不静默。

goal-tree 场景的扩展参数：`-GoalTreeRun` / `-GoalTreeNode`（桥接回调标记）、`-TaskBrief` / `-TaskBriefFile`（工单文件通道）、`-GoalTreeWorker`（通用 run worker 指针）、`-ExistingSessionId`（立项回投）。

## 相关安装形态

- **一体化安装**（主入口，四件同 release）：见[安装指南 · 一体化安装](./installation.md#一体化安装dsh-用户主入口)
- **角色体系用户级安装**（单独部署技能文件）：见[安装指南 · 角色体系用户级安装](./installation.md#角色体系用户级安装rdd-skillstgz)
- **goal-tree 状态条插件**（完整安装自带，也可独立分发）：见[安装指南 · 一体化安装](./installation.md#一体化安装dsh-用户主入口)末尾
