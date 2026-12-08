# 组件累积清单

> 已定义组件的跨需求复用清单。新设计 Phase 1 读取本文件避免重复定义；Phase 4 追加/更新。

| 组件 | 归属 | 用途 | 关键参数 | 来源设计 |
|------|------|------|---------|---------|
| **SessionBadges** | DSH `packages/client/ui-workspace/src/client/rows/`（渲染） | 会话行/搜索行内把 `sessionBadges` 投影数组渲染为「身份徽章 + 数值链」：首枚 18px 品牌色淡底胶囊（图标 12px + 文本 12px/16px），后续枚 label 连为数值链（12px/16px `·` 分隔）；未知 kind 通用徽章降级（label 首字符） | 身份徽章 18px 高/r9/底 state-business-tertiary；数值链 label-secondary；徽章组→标题 6px、max-width 55%；空数组不渲染（回归锚点） | design（2026-09-20-planner-enhancements）/session-list-badges-ux.md §5 |
| **AppShell** | `rdd-engine/dashboard/static/`（独立页面） | 侧边栏 220px（sticky 100vh）+ 顶栏 56px（sticky z=20）+ 主内容（max-w 1400px / padding 32px / gap 32px） | 侧边栏 <900px 收为 64px 图标条；主内容区为唯一滚动容器 | ops-dashboard-ux.md §5.1 |
| **SidebarNav** | 同上 | 7 项数据域导航 + 计数，任意域 ≤1 次点击可达 | 项高 38px/圆角 8px；默认 text-secondary；hover bg-subtle；选中 accent-tertiary + action-on-tertiary + 3px 左轨；0 值照常显示"0" | §5.2 |
| **TopBar** | 同上 | 数据根路径 + 最近更新 + 刷新（主按钮，含 loading 态）+ 主题切换 | 路径胶囊 13px 可省略；刷新按钮 loading 时 spinner + disabled + aria-busy | §5.3 |
| **HeroPanel** | 同上 | 品牌渐变沉浸区：eyebrow + h1 + 说明 + 4 个主数字 chip；**含折叠** | 展开 ≈293px / 折叠 58px（`is-collapsed`，localStorage 记忆）；白字对比度硬约束：装饰层 alpha ≤0.24 + scrim（实测 6.03:1 / 7.29:1） | §5.4 |
| **KpiCard** | 同上 | 每数据域一张：图标 + 标题 + 主数字 + 构成 chip + 迷你图 + 「进入 →」；**整卡为锚元素** | 内间距 24px/圆角 8px；hover translateY(-3px) + 阴影 + 强调轨；6 卡结构参数完全一致，仅内容与强调轨色不同 | §5.5 |
| **EmptyState** | 同上 | 三段式空态（事实 / 原因 / 行动）+ 可选出路行；域级 / 块级 / 错误级三档复用 | 底 bg-subtle + 边框 border-default；`.es-key` 40px 固定宽；行动行 action-on-tertiary；**禁写成单句"暂无数据"** | §5.6 |
| **NoteBar** | 同上 | 提示条五语义：warn（小样本）/ info（口径、取消）/ error（取数失败 + 重试、切换拒绝）/ fixture（夹具排除）/ **success（切换成功 flash）** | 左侧 4px 语义色条；fixture 变体改虚线边框 + accent-tertiary 徽章；语义色条为装饰冗余编码（文字承担识别，豁免 1.4.11） | §5.7 + project-switcher §5.6 |
| **ChartFrame** | 同上 | 图表面板容器，**强制承载降级判定**：0 条→块级空态；趋势 <3 天或 <5 条→禁折线改点阵；分布一律横向条形 | 最小高 280px；0 值行用虚线空轨不隐藏；Chart.js 不读 CSS 变量，需 `readTokens()` + 主题切换重建实例 | §5.8 |
| **DataTable** | 同上 | 域页第三层明细；表头 12px/bg-subtle，行 44px；支持可点行、选中行、空表、长文本省略、>20 行表头 sticky | 截断必须写「仅展示最近 N 条（共 M 条）」；状态列颜色 + 文字双编码 | §5.9 |
| **BarList** | 同上 | 横向排行（名称 + 轨道 + 值），用于 miss 高频 query、Owner/tag/角色分布、跨域规模对比 | 名称列固定 88–104px 保证数值对齐；条高 18px；hover opacity 0.78 | §5.10 |
| **Timeline** | 同上 | 跨域事件时间线（归档创建 / tip 记录 / 交付树创建） | 圆点 12px + 2px 竖线；**类型必须另有 Chip 文字**，不得只靠颜色区分 | §5.11 |
| **Chip / Badge** | 同上 | 构成计数、口径标签、状态徽章 | chip（bg-subtle + text-secondary）/ tag 与 fx-badge（accent-tertiary + action-on-tertiary）/ 状态 Badge（语义色）；带 swatch 时色点 + 文字双编码 | §5.12 |
| **Breadcrumb / FieldList** | 同上 | 详情页返回路径 + 「标签 + 值」字段列表 | 长值 `overflow-wrap:anywhere`；mono 路径带复制；空值渲染"—"不隐藏整行 | §5.13–5.14 |
| **Button** | 同上 | primary（唯一主操作）/ secondary / ghost | 高 32px/圆角 8px；primary 底 deepseek-600（白字 5.39:1），hover 底 deepseek-700（7.43:1）；hover/focus/active/disabled/loading + 组合矩阵齐备 | §5.15 |
| **SwitcherPanel** | 同上（TopBar 浮层） | 运行时切换数据根的浮层面板：当前根展示 + 浏览目录（服务端原生弹窗）+ 常驻粘贴路径兜底 + 反馈区 | 锚定 TopBar 下方（top:100%+8px/left:24px），z19，width min(560px,…)，shadow-pop，160ms ease-out 入场；**单飞原则**（切换在途全控件禁用）；light-dismiss + Esc + `P` 快捷键；焦点开→浏览钮/关→切换钮 | project-switcher-ux.md §5.2 |
| **PathInput** | 同上 | mono 路径/技术字符串输入框（可复用于任何路径输入场景） | h32/mono 13px/radius-card；focus=action-primary 边 + accent-tertiary 2px 光晕（非冷硬 outline）；错误不在框上着色、统一呈现于所属反馈区；Enter 提交 | 同上 §5.3 |
| **SwitchFlash** | 同上（`#ops-main` 顶部） | 跨页动作的一次性成功提示（sessionStorage 消费即清，再刷新不重现） | NoteBar note-success 变体 + 手动关闭；含新旧值对照（`旧 → 新`）保留「从哪来」信息 | 同上 §5.5 |
| **StatExpanderTile** | `rdd-engine/dashboard` /exploration（独立页面） | KPI 计数卡升级为「计数即入口」展开触发器：SSR 输出纯展示（无 JS = 现状外观），JS 注入 chevron + aria 升级（role=button / tabindex / aria-expanded / aria-controls） | hover 边框 action-primary；展开态 accent-tertiary 底 + label/hint 转 action-on-tertiary + chevron 旋转 180°；**chevron 由 JS 注入**（无 JS 零误导）；整卡为锚（对齐 KpiCard 约定） | exploration-entry-expansion-ux.md §5.1 |
| **KpiExpansionPanel** | 同上 | KPI 展开区容器：**头部行（标题+口径徽章+计数+收起指示）即原位收起开关** + dataTable/EmptyState + 口径脚注 | 容器与 `.panel` 同参（radius-panel 12px / padding 24px）；头部行热区 ≥32px、hover bg-subtle；**三等价收起入口**（头部行点击 / 同 KPI 卡再点 / Esc，收起后焦点回 KPI 卡）；高度界沿用 `.table-wrap` 560px + sticky 表头；入场 160ms 淡入下移（reduced-motion 禁用）；多展开区可并存 | 同上 §5.2 |
| **ExpandableRow** | 同上（DataTable 扩展） | 表格行**整行触发**详情展开/收起（无独立按钮）；行下插入详情行 `td[colspan]`；允许多开 | 行 tabindex=0 + Enter/Space；展开态 bg-subtle 底 + inset 3px action-primary 左轨（对齐 row-selected）；焦点环 inset -2px 防表格裁切；详情 = brief 正文 + fieldList（key/所属区/tags/涉及文件数/记录路径/注册时间）+ 动作行（vscode://file/ 跳转 + 复制路径兜底） | 同上 §5.3–5.4 |
| **PairStatusBadge** | 同上 /exploration | 产物对状态徽章：色点（8px 语义色圆点，aria-hidden）+ 达标文字（text-primary on bg-subtle）双编码；四态互斥穷尽（新鲜/不新鲜·X变更Y缺失/无清单/无条目） | 语义识别由文字承担→色点按 WCAG 1.4.11 装饰豁免；**语义色禁作文字、禁作 badge 淡底**（双禁令）；badge title 补全「无法现算」语义 | artifact-pair-observability-ux.md §5.3 |
| **PairDetail** | 同上（ExpandableRow 详情行变体） | 产物对详情行：判定行（色点+判定依据同句）→ 文件清单区（max-height 240px 内滚、分组 sticky 标题、变更/缺失排前、行内 mini 复制）→ fieldList（关联条目/生成时间双轨口径/artifact·summary 路径+行内复制）→ 动作行（打开 artifact + 打开 summary 双链接 + 复制兜底） | 清单区 240px 内层界叠 560px 表外层界；mtime 标注双落点（列表「≈」前缀 + 详情文字后缀）；缺 summary 不渲染死链接、如实标注异常配对 | 同上 §5.4 |
| **ProjectHomeHead** | `rdd-engine/dashboard/lib/views/home.mjs`（新增主页视图，独立页面） | 项目主页页头：复用 `domainHeader`（h1「项目主页」+ 说明）；无装饰 eyebrow、无页头常驻浏览按钮（纳管入口=空态 `#ops-home-pick` 或顶栏「切换」） | 说明 ≤82ch；与卡片网格同宽 | project-home-ux.md §0.2/§2/§4 |
| **ProjectCard** | 同上 | 已纳管项目卡：图标 + 项目名 + 「当前」徽标（仅当前项）/ 路径（mono 单行省略）/ RDD 版本 + 需求归档 / 「进入总览 →」；当前项 `<a href="/overview">`，其余 `<button data-project-path>`，失效项 `disabled` | grid 2 列、`grid-auto-rows:1fr` 四卡等高、padding 24px；`button.project-card` 视觉归零保证与 `a` 同观感；缺值 13px 弱化；hover 抬升 2px；不可达=虚线灰卡 + 红点徽标 + 可见原因，无卡内动作（按 CTO D17） | 同上 §3.1/§5 |
| **ProjectRow** | 同上（B 方案，已留档未采用） | 清单列表行：名称/路径/RDD 版本/归档数/进入；表头 36px、行 56px | 5 列 grid；不可达行灰底 + 徽标 + 末列「不再是数据根」；首轮方向稿，未随 CTO 契约更新 | 同上 D1 |
| **SwitcherProjectList** | `rdd-engine/dashboard/lib/layout.mjs`（面板内新增区） | 切换面板内的已纳管项目清单：容器 `#ops-project-list`，行 `.switcher-item[data-project-path]`；当前行 `aria-current` + 「当前」；不可达行 `disabled` + 徽标；行点击即切换；打开面板不再触发 pick | list `max-height:264px` 内滚；行 min-h 40px；浏览按钮在清单下方且是唯一 pick 触发点；保留 manual 路径区与 note 区；busy 禁用集含 `[data-project-path]` | 同上 §3.1–3.4 |
| **HomeNote** | 同上（主页，`views/home.mjs`） | 主页反馈区 `#ops-home-note`（aria-live）：浏览失败通用指引 / 清单文件损坏（绝对路径 + 错因）；空时隐藏 | `.note-bar` 同构 + `:empty{display:none}`；与面板 note 同语义但不同落点（主页无输入框，指向顶栏「切换」） | 同上 §3.4 C24/C25 |
| **EngineVersionTag** | 同上（页脚 `renderFooter`） | 页脚引擎自身版本标识：`引擎版本 <code>1.5.1</code>` + title「运行中的 rdd-engine 自身版本，不随所选项目变化」 | 12px 辅助字 + 700 等宽数字；值取 `ENGINE_VERSION`（`rdd-engine/package.json#version`）；位置 CTO D7 已定页脚 | 同上 §2/§4 C19 |
| **PresetModelsModule** | `rdd-engine/dashboard` /config（第 9 模块） | 配置中心「预设默认模型」模块容器：生效口径条 + 用户级/项目级两文件分区 + 合并生效表 + 配置项表；模块可编辑徽章 + 目录第 5 项 + 快捷键入口 | 模块体 `<details class="panel config-module" open>`；两分区 2 列等宽（≤1280px 叠 1 列）；合并表外层 `.preset-wrap` 放开 560px 高度界（行内编辑器更高）；零新增 Token | 2026-12-02 preset-models-config-ux.md §2 |
| **PresetMergedRow / PresetRouteCell** | 同上（PresetModelsModule 内） | 一条预设一行：有效值 / 来源 / 编辑；来源=色点+文字 chip（项目级/用户级/两层均无条目），覆盖用中性文字「覆盖用户级」；值单元格支持 route（provider/model/effort + 兜底行）/ `default`+「显式跟随部署默认」/「跟随部署默认」 | 分行机器可读钩子 `tr[data-preset][data-source][data-effective-kind]`；已配置优先、无条目置尾；行内编辑器按需生成；语义色禁作文字/淡底 | 同上 §2.3、§3.2 |
| **PresetFileCard** | 同上 | 单层文件分区：标题 + 影响范围徽章（用户级=本机所有项目 / 项目级=仅当前数据根）+ 文件状态（色点+文字）+ 绝对路径 + **可见的原始条目表**（含未知 id / 未知字段逐项标注）+ 汇总行 | 文件状态三态（存在·N 条 / 不存在·未配置 / 非法）；路径 mono 可任意换行；非法层不出条目表、不渲染编辑入口；条目表 220px 内滚 | 同上 §3.1、§6.1 |
| **PresetLayerEditor** | 同上 | 单层条目编辑器（JS 从 `<template>` + JSON 数据岛按需生成）：取值方式（指定路由 / `default`）+ provider/model/reasoningEffort + 兜底 fallback + 保存/移除 + 就近反馈区 | default 模式整体 `hidden` 路由字段（非 disabled）；字段级 `is-invalid` + 字段错误文字 + aria-invalid；错误条带文件绝对路径；单飞保存；用户级保存二次确认；无 JS 不生成（按钮 SSR disabled） | 同上 §3.4、§4.2–4.3 |

| **PresetSourceStrip** | `rdd-engine/dashboard` /config（预设模块内，文件分区与合并表之间） | 「模型候选来源」只读条：标题 + 每源一行（来源名 / 状态徽章 / 绝对路径 / 读取详情）+ 脚注；首批 DSH / OpenCode / Claude Code，行由数据渲染（形态可扩展） | 四态词族互不冒充：已读取（dot-success）/ patch 层为空（dot-warn，DSH 专属）/ 文件不存在（dot-neutral）/ 解析失败（dot-error）；DSH patch 空必须显式「内置路由未列出」；脚注承诺来源降级不阻断保存；零新增 Token | preset-models-editor-ux.md §4.1 |
| **PresetPickField** | 同上（PresetLayerEditor 内，四字段） | 「枚举 + 自定义输入」字段：原生 `<select>` + `optgroup` 按来源分组 + 显式「自定义…」项；**select 常显**，选自定义时额外展开文本输入（不替换 select）；下方来源行（chips + 非 DSH 中性提示） | `[data-pick][data-pick-mode=enum|custom]`；`[data-pick-select]` / `[data-pick-custom]` / `[data-pick-src]`；保存值按 mode 读取（不是取第一个 `[data-f]`）；现值未命中 → custom 保留原值；provider 改候选而 model 未命中 → 保留原值并提示，不自动选、不清空；provider 自定义 → model 自动 custom（需求 3） | 同上 §4.2、§5.1–5.3 |
| **PresetRawEditor** | 同上（文件分区卡下方 `#preset-raw-slot`，整宽） | 单层原文编辑器：头部（层名 / 影响范围 / 文件状态 / 收起）+ 绝对路径与影响范围 + 工具行（口径 hint / 重新载入）+ 440px 行号编辑区 + 反馈区（错误 / 警告 / 冲突 / 成功）+ 校验·应用·取消 + 警告确认行 | 入口按层状态取词（编辑原文 / 新建原文 / 修复原文），SSR disabled；预填磁盘原文（缺失空、非法也给原文）；「校验」= dry-run 同门；应用前警告确认（仍然应用）；409 基线冲突 → 拒绝 + 重新加载；用户级应用二次 confirm；成功 800ms 整页刷新；只写该层文件 | 同上 §4.3、§6、§8–§9 |

## kind → 图标映射（SessionBadges 附属资产）

| kind | 图标（dsh-client-ui-primitives 现有） |
|------|----------------------------------------|
| `rdd:planner` | IconAgentPresetOutline16 |
| `rdd:run` | IconChecklistOutline14 |
| `rdd:task` | IconEnhanceOutline16 |
| `rdd:stage` | IconPersonalizationOutline16 |
| `rdd:node` | IconBranchOutline16 |
| `rdd:direct` | IconSendOutline16 |
| `rdd:role` | IconUserOutline16 |
| 未知 kind | 无图标 → 通用徽章（label/kind 首字符） |

## 变更记录

- 2026-09-20 建立：SessionBadges 首次登记。
- 2026-10-08 ops-dashboard 登记：新增独立页面作用域组件 14 项（AppShell / SidebarNav / TopBar / HeroPanel / KpiCard / EmptyState / NoteBar / ChartFrame / DataTable / BarList / Timeline / Chip·Badge / Breadcrumb·FieldList / Button）。其中三处为**可跨需求复用的设计约定**：① KpiCard 整卡为锚元素（点击范围 = 视觉可点范围）；② EmptyState 必为三段式（事实/原因/行动）而非常态界面之外的单句兜底；③ ChartFrame 内置数据量降级判定（小样本禁趋势线），把"不误导"做成容器职责而非各处自觉。
- 2026-10-09 project-switcher 登记：① NoteBar 扩展第五语义 success（切换成功 flash）；② 新增 3 项（SwitcherPanel / PathInput / SwitchFlash）；③ 可复用约定两处：**单飞原则**（任一服务端动作请求在途，所属面板全控件禁用 + 服务端 409 防御）、**错误呈现位置唯一**（错误统一落在所属面板反馈区，不在输入框/角落分散着色）；④ TopBar 登记「数据根胶囊旁切换按钮」入口模式（入口与操作对象同域）。
- 2026-10-20 exploration-entry-expansion 登记：① 新增 3 项（StatExpanderTile / KpiExpansionPanel / ExpandableRow），全部零新建 Token；② 可复用约定两处：**行即开关**（行级容器的展开/收起触发器是行本体——KPI 卡/展开区头部行/条目行，不设独立展开按钮；键盘可达由行自身 tabindex + Enter/Space 承载）、**document 级事件委托**（行级交互绑定挂在 document 经 closest 定位，与 DOM 填充/刷新换 main 的时机解耦——逐元素绑定有时序失效面，视觉稿迭代实证）；③ **KpiExpander 模式**抽象为 #2/#3 挂接基线：`data-kpi` 卡 ↔ `kpi-expansion` 区经 aria-controls/id 配对 + 三等价收起入口 + 560px 高度界 + emptyState 三段式空态口径，新增展开区零 JS 改动。
- 2026-10-20 artifact-pair-observability 登记：① 新增 2 项（PairStatusBadge / PairDetail），零新建 Token——KpiExpander 模式按基线挂接成功（第四展开区 = SSR 多输出一个 section + `data-pair` 行词汇，委托监听器零改动）；② 可复用约定一处：**状态色双编码判定法**（语义识别由达标文字承担、色点仅装饰冗余 + aria-hidden；语义色禁作文字与淡底）——适用于一切「彩色状态」需求场景，先问「这个颜色承担唯一识别职责吗」再落笔。
- 2026-12-02 project-home 登记：① 新增 5 项（ProjectHomeHead / ProjectCard / ProjectRow / SwitcherProjectList / EngineVersionTag），零新建 Semantic Token；② SwitcherPanel 扩展：清单区 + 项目行，浏览按钮从「打开面板即触发」改为「显式点击才触发」（v1 组件契约保留 id `ops-project-*` 与单飞/flash 语义）；③ 可复用约定两处：**行即开关**（清单行整行可点）、**两处版本可辨识**（项目 RDD 版本 vs 引擎版本：标签/位置/来源三重区分）。2026-12-02 二次对齐（CTO n3 done）：当前卡=`<a>`/其余卡=`<button data-project-path>`/失效卡=disabled；面板清单 `#ops-project-list` + `.switcher-item`；页脚 `引擎版本 <code>`（去额外药丸）；新增 HomeNote `#ops-home-note`。
- 2026-12-02 预设默认模型登记：① 新增 4 项（PresetModelsModule / PresetMergedRow·PresetRouteCell / PresetFileCard / PresetLayerEditor），零新建 Token；② 可复用约定两处：**分层配置的合并视图范式**（一条键一行 × 各层值列 × 生效值 + 来源列，来源用色点+文字；「覆盖」用中性文字不用警示色）、**单层编辑器**（default 与路由二选一用 hidden 而非 disabled，避免提交隐藏值；错误就近落字段 + 文件绝对路径）；③ 状态徽章统一沿用「中性底 + 文字 + 装饰色点」，不新增语义淡底文字组合。
- 2026-12-03 预设默认模型编辑改造登记：① 新增 3 项（PresetSourceStrip / PresetPickField / PresetRawEditor），零新建 Token；② 可复用约定两处：**「枚举 + 自定义」用 select 常显 + 额外输入**（选自定义项展开文本输入而不替换控件，用户可随时切回候选且手输文本不丢——替换式下拉会让人找不到回候选的路）、**多来源候选用「分组 + 冗余名」表达合并**（同 provider/model 一项、选项文字列「亦见于 X」，选中后来源行 chips 再确认；来源状态四态词族互不冒充）；③ 状态徽章/来源色点继续沿用「中性底 + 文字 + 装饰色点」，非 DSH 提示用中性文字（非阻断）。

## 2026-12-08 节点详情浮窗登记（#2，node-detail-float）

> 归属：dsh/rdd-goal-tree/src/client/node-detail.tsx（CTO 冻结契约）。以下为可复用的组件级约定，视觉参数活在 design/mockups/node-detail/final.html。

| 组件 | 归属 | 用途 | 关键参数 | 来源设计 |
|---|---|---|---|---|
| **NodeDetailPanel** | 同上（浮窗 body） | 单节点只读详情：身份带 / 判决条 / 执行轨迹 / 产出与引用 / 底部状态行 | 面板 460×600（最小 360×420）；正文 428px；标题 14/22 600；正文 13/21；结论原文 13/22 不截断 | node-detail-float-ux.md §载体 |
| **NodeDetailVerdictBar**（判决条） | 同上 | verdict + confidence + 裁定时间，position:sticky 吸顶；点击折叠/展开结论区（原生 checkbox，无 JS 也能用） | 高 40px（10px 内边距 + 13/21 单行）；done 用 ill-success，failed 用 ill-danger，未裁定用 card-fill + 1px 内描边 | 同上 §内容与状态矩阵 |
| **NodeDetailTimeline**（执行轨迹） | 同上 | 按账本顺序渲染 history：report 行（圆点）+ audit 行（**方点**）+ 裁定行（实心方点结尾） | 左轴 1px order-l2、点 9px；行距 16px；report 可展开 summary/verification（原生 <details>） | 同上 §时间线行类型 |
| **DocRefRow**（引用行） | 同上 | 引用/任务文档一行：路径（11.5/18 等宽，overflow-wrap:anywhere）+ locator（11/16 次要）；整行 28px 高可点 | exists=false → 虚线 + 次要色 +「未产出」且不可点；同一路径与主报告重复时只出现一次 | 同上 §验收 4 |
| **SessionJumpRow**（会话行） | 同上（身份带内） | 执行会话三态：在列→「打开会话」；当前会话→「当前会话」纯文字；不在列/缺 id→「会话已结束或不在当前列表」/「无认领会话」 | 高 24px；等宽 id 可省略但保留 title | 同上 §验收 5 |
| **ReflowFooter**（底部状态行） | 同上 | 已更新 N 秒前 · 每 15 秒自动刷新 · 只读，固定不随内容滚动 | 11/16 label-secondary；上边 1px order-l1 | 同上 §验收 8 |

**可复用约定（跨需求）**

1. **「原文不可折叠」判定**：结论/裁定这类**判断对象本身**的文本不进 details、不 line-clamp——折叠等于二次截断；只有过程性材料（summary/verification/citations 余量）才折叠。
2. **report 圆点 / audit 方点**：时间线用形状区分「产出」与「动作」，颜色只做状态冗余；该法可直接复用到任何「事件流 + 动作流」并存的清单。
3. **单窗就地换内容**：详情面板不做「每节点一窗」，同容器换 key；标题 chip 常驻 id 承担「现在看的是谁」的提示，配合焦点不重建（防闪烁）。
4. **会话三态**：跳转入口必须能回答「现在能不能跳、为什么不能」，且**当前会话不给跳转**（点了无效果＝坏体验）。
5. **缺字段文案三档**：未提供（宿主没给）/ 未产出（给了但文件不在）/ 暂无记录（引擎确实没有）——三者不得互借，避免把「没有」说成「不支持」。

## 变更记录（续）

- 2026-12-08 节点详情浮窗登记：① 新增 6 项（NodeDetailPanel / NodeDetailVerdictBar / NodeDetailTimeline / DocRefRow / SessionJumpRow / ReflowFooter）；② 新建 7 组 --rdd-* 语义补位（见 tokens.md，--dsw-* 无对应位的成功/警示/危险文字色与可点文字色）；③ 可复用约定五处（见上）。