# 运营端（ops-dashboard）

> 解决的问题：RDD 全链路的数据都落盘可审计（`.rdd/` 下的账本与索引），但缺一个人类可读的观测面。运营看板把这些数据聚合为七个域的只读视图 + 一个受控写面（配置域，外加产物对删除这一经确认的只读原则例外——见「写面 API」节），零 npm 依赖、本地启动。

## 启动

```powershell
# 仓库根的便捷别名（委托 rdd-engine\dashboard\dashboard.cmd，参数透传）
.\ops-dashboard.cmd            # 默认 http://127.0.0.1:8787
.\ops-dashboard.cmd -Port 9000 # 自定义端口

# 或引擎入口（用户级安装形态）
& "$HOME\.rdd\engine\current\dashboard\dashboard.cmd"
```

实现要点：**零 npm 依赖**的 Node 本地只读服务；每请求重读 `.rdd/`、无缓存层（正确性优先的设计决策）；SSR 渲染（无 JS 也有数字）+ `/api/*` 同数据 JSON 面（envelope `{domain,available,meta,data}`，单域故障降级 `available:false` 不倒页）。

## 七个数据域

| 域 | 路由 | 数据源 |
|----|------|--------|
| 需求归档 | `/requirements` | `.rdd/changes/archive/**` |
| 探索缓存 | `/exploration` | `.rdd/exploration/**` |
| 命中率 | `/hit-rate` | `.rdd/exploration/query-log.jsonl`（六字段流水；趋势图 / miss 高频 query） |
| 检索质量 | `/quality` | `.rdd/tests/explore-search/results.json` |
| Tips | `/tips` | `.rdd/tips/entries/*.json` |
| 交付树 | `/goal-trees` | `.rdd/goal-trees/**` + `goal-trees-archive/**`（只读轻量文件 manifest / tree / round-log） |
| 配置中心 | `/config` | env + `search-config.json` + `preset-models.json`（用户级/项目级两层 + 合并有效值视图 + 条目级编辑） + 内置镜像常量（含向量就绪度、跨模块影响、ux-subagents 编辑） |

交付树域只读轻量树文件，`report/` 与 `claims/` 不进聚合——聚合规模随树数增长、不随节点数增长。goal-tree 本身的运行语义见 [goal-tree](./goal-tree.md)。

启动落地页是**项目主页**（`/`），七个数据域在选中项目之后经由 `/overview`（六域总览）与侧栏进入——见下节。

## 项目主页与已纳管项目清单

「项目」是运维端的一等公民：默认落地页 `/` 是**项目主页**，直接列出**已纳管项目**（在本机运维端打开过的项目），每项展示项目名、路径、该项目自己的 RDD 版本（取自该项目 `.rdd/install.json` 的 `version`）与需求归档数；点其中一项即切换到该项目并进入其六域总览。原 `/` 的总览内容迁至 `/overview`，其余域路由不变。

| 路由 | 内容 |
|------|------|
| `/` | 项目主页（已纳管项目卡片，当前项目带「当前」标记；无清单时给出「浏览目录选择…」降级引导） |
| `/overview` | 六域总览（原 `/` 内容，语义与数字口径零改动） |
| `GET /api/projects` | 已纳管项目清单的 JSON 数据面（信封 `{domain,available,meta,data}`；`data` 含 `projects[]`、`engineVersion`、`cap`、`listPath`、`currentRoot`） |

**持久化**：清单是本机**用户级**状态，落在 `~/.rdd/dashboard/projects.json`（`RDD_USER_ROOT` 可覆盖用户级根，用于漫游/重定向 profile），**从不写入任何被纳管项目的 `.rdd/`**。文件形状 `{ "$schema": "rdd-dashboard-projects/1", "projects": [{ projectRoot, addedAt, lastUsedAt }] }`（ISO-8601 UTC），容量上限 50（超限按最久未用淘汰），排序固定为**最近使用优先**。写入时机只有两处——服务启动（记录启动根）与切换校验通过（记录新根），写失败为 fail-soft（stderr 一行警告，切换本身不受影响）；读取每次请求实时读盘、不缓存，清单损坏/不可读时按空清单展示并在页面给出可见提示，下次写入自愈。

**切换入口**：顶栏「切换」（快捷键 `P`）只展开已纳管项目清单，**不再自动弹系统目录选择框**；只有面板内「浏览目录…」（或主页空态引导）才触发 Windows 目录对话框，手动粘贴路径入口保留。切换成功后统一落到 `/overview`（整页加载），一次性成功提示经 sessionStorage 在场消费。清单项失效（目录已删除/移动、或不再是 RDD 数据根）只在读取时探测并**标注不可达**，不移除、不影响其它项目。

**引擎自身版本**：页脚固定展示 `引擎版本 <version>`，取值来自 `rdd-engine/package.json` 的 `version`（运行中引擎的属性，不随所选项目变化）；它与项目卡片上的「RDD 版本」（该项目 `.rdd/install.json` 的安装时版本）是两个不同口径。

## 写面 API（配置域 + 受控删除）

只读原则下唯一的写面曾集中在配置域；产物对删除端点是经用户确认的**首个数据面写路径**（只读原则的受控例外，引擎脚本零改动——设计要点见归档 `2026-10-20-exploration-cache-ux/design/artifact-deletion-cto.md`）：

| 端点 | 职责 |
|------|------|
| `/api/config/search-config` | 探索检索参数 patch（校验 + 原子写）——参数语义见[探索缓存](./exploration-cache.md) |
| `/api/config/ux-subagents` | UX 子代理配置（`+sync` 触发 ux-sync） |
| `/api/config/preset-models` | 预设默认模型**两层**条目级 patch：`POST {"layer":"user"\|"project","entries":{"<presetId>":<路由对象\|"default">},"remove":["<presetId>"]}`（`layer` 是枚举不是路径；`remove` 删除该层该键）。读 → 校验 → 行级合并 → 原子写 → 回读，只改提交的条目，**其它条目与未知键原样保留（含被编辑条目自身的未知子键：已知字段以提交值为准，`fallback` 整体移除时其内部未知键不复活）**；非法输入 422（`unknown-preset` / `invalid-field` / `invalid-file`，带目标文件绝对路径与字段级错因）且原文件字节不变。项目级写 `<数据根>/.rdd/preset-models.json`，用户级写 `~/.rdd/preset-models.json`——**首个跨出数据根的写面**（影响本机所有项目，前端二次确认）；条目值只接受路由对象或 `"default"`（`null` 是非法条目值，删除走 `remove`） |
| `/api/project/pick` / `/api/project/switch` | 原生目录对话框切换数据根 |
| `/api/config/preset-models/raw/validate` | 预设默认模型**原文编辑器 dry-run**：`POST {"layer":"user"\|"project","text":"<该层 preset-models.json 全文>"}` → `200 {ok:true, code:"valid"\|"invalid", path, errors[], parserMessage, warnings[]}`，**不落盘**。`errors[].path` 是 JSON 路径（`rdd-dev.provider`；顶层非对象 `<root>`；JSON 语法错 `$json` 并带 `line`/`column`），`parserMessage` 是引擎单源解析器镜像的原消息；未知键 / 未知预设 id 只进 `warnings`（不阻断）。`400 invalid-payload` / `413 payload-too-large`（沿用 8192 字节上限） |
| `/api/config/preset-models/raw/apply` | 预设默认模型**原文整文件写面**：`POST {"layer","text","baseline":"<sha256 hex>"\|null}`。读 → **基线门**（`baseline` = 编辑器加载时的磁盘 SHA-256，文件缺失时为 `null`；不一致 `409 stale-baseline`，原文件不动）→ 校验门（与行内 patch 同一解析器镜像，失败 `422 invalid-raw` 带 `errors`/`parserMessage`）→ 原子写 → 回读；`200 {ok:true, code:"applied", layer, path, bytes, writtenAt, warnings, layerView, merged}`。落盘内容 = `JSON.parse(text)` 经 `writeJsonAtomic` 序列化（2 空格缩进 + 尾换行），键顺序 / 未知键 / 未知预设 id 原样保留；缺失文件应用即新建（只含提交内容）。`500 write-failed` 时原文件不动 |
| `/api/exploration/pair/delete` | 产物对**成对删除**（`POST {"slug": "..."}`）：移除 artifact 与 summary 两文件并同步移除 hot.json / index.json 对应条目，全删或全留（失败回滚）；前端二次确认在触发路径上；孤儿产物对拒绝（422）；条目匹配对齐引擎 Get-PathIdentity 语义，zone 写面为引擎同款紧凑形状（往返兼容） |

### 预设默认模型：候选来源与两条编辑路径

页面每次请求**现读**三类 agent 工具的静态配置文件，只做**白名单投影**（只提取 provider / model id 与展示名，绝不读取密钥字段；运维端对这三个文件**只读**，没有任何写入口）：

| 来源 | 路径（可用 env 改读取位置，写面不受影响） | 提取 |
|------|------|------|
| DSH | `$DSH_HOME/profiles/web/cordis.patch.yml`（`DSH_HOME` 为空则 `~/.dsh`） | 自写 fail-closed 块 YAML 子集读取器：`llm-pi-ai` 的 `config.providers.<id>.models[].id` + `llm-deepseek` 的 `config.models[].id`；`disabled: true` 条目跳过，同 id 多条按文档顺序取并集 |
| OpenCode | `$XDG_CONFIG_HOME/opencode/opencode.jsonc`（默认 `~/.config`） | JSONC 解析后仅 `provider.<id>.models.<modelId>`；不读 `options` / `mcp` / `npm` |
| Claude Code | `$CLAUDE_CONFIG_DIR/settings.json`（默认 `~/.claude`） | 仅 `env.ANTHROPIC_DEFAULT_{HAIKU,SONNET,OPUS}_MODEL`；provider 为推断值 `anthropic`；不读 token / baseURL |

四态**互不冒充**：`ok`（已读取 N 个 provider · M 个模型）/ `empty`（文件存在 · 无候选；DSH patch 层为空时附「内置路由未列出」说明）/ `missing`（文件不存在）/ `error`（读取或解析失败 + 原因类别）。任一来源异常都不阻断保存：行内编辑器的「枚举 + 自定义…」控件退化为手输，仅做格式校验。

两条编辑路径共用**同一校验口径**与**同一原子写面**：① 合并表逐行「编辑」——`provider` / `model` / `fallback.provider` / `fallback.model` 是原生分组下拉（按来源 `optgroup`）+ 显式「自定义…」项，provider→model 联动，现值未命中候选时保留原值并显示为自定义；② 文件卡「编辑原文 / 新建原文 / 修复原文」——整份 JSON 内联编辑，「校验」走 dry-run，「应用」经基线门 + 校验门后原子落盘（用户级先二次确认）。行内保存后整页刷新，原文编辑器随刷新重载（不做实时双向同步）。

## 配套 CLI

| 命令 | 职责 |
|------|------|
| `code-metrics.cmd` / `.ps1` | 代码度量（确定性质量数据源） |
| `tips.cmd` / `.ps1` | 项目 tips 记录 / 碰撞 / pin / supersede |

均位于 `rdd-engine\scripts\`（用户级安装形态在 `~\.rdd\engine\current\scripts\`）。
