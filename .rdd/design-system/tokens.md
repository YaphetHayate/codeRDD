# 设计 Token 累积资产

> 跨需求复用的设计资产。首个设计建立基线；后续设计在 Phase 1 读取本文件作为约束基线，Phase 4 追加/更新。

## 基线说明

本项目（codeRDD）自身无前端渲染；RDD 相关 UI 全部落在 **DSH（deepseek-harness）渲染端**，其权威 Token 体系为 `--dsw-*`（`ui-theme/src/styles/design-platform.css`：static Primitive + alias Semantic，`body[data-ds-dark-theme]` 切深浅主题）。**RDD 设计不新建全局 Token，一律消费既有 alias**；本文件记录各设计消费的 alias 集与组件级映射。

## 作用域说明（2026-10-08 新增，重要）

上面那条"不新建全局 Token"的规则有**作用域边界**：它约束的是 **在 DSH 页面内渲染** 的 UI——`--dsw-*` 变量定义在 DSH 页面的 `body` 上，只有跑在 DSH 内的渲染端才取得到。

**独立浏览器页面**（如 `node:http` 伺服、浏览器直接打开的看板/报告页）**技术上取不到 `--dsw-*`**，强行要求消费将导致样式无从落笔。这类页面按以下规则处理：

1. 建立**页面自有命名空间**的三层 Token（如看板的 `--ops-*`）
2. **Primitive 层按值镜像**本文件登记的 DSH 品牌色板（是"值镜像"，不是变量引用——因此零跨进程依赖、离线可用）
3. 语义层/组件层在该命名空间内自建，并在本文件**按作用域分节登记**，不得与 DSH alias 作用域混表
4. 品牌同族性由"值镜像"保证：看板与 RDD 在 DSH 内的 UI 使用同一套色值

## Primitive 层（引用登记）

> 值唯一来源是 DSH design-platform.css，此处仅登记被 RDD 设计消费的条目。

| Token | 值 | 首次登记 |
|-------|-----|---------|
| deepseek-100 | rgb(228, 237, 253) | session-list-badges（2026-09-20） |
| deepseek-800 | rgb(52, 65, 91) | 同上 |
| deepseek-500 | rgb(65, 118, 230) | 同上 |
| deepseek-400 | rgb(103, 158, 254) | 同上 |
| neutral-bluish-1000 | rgb(15, 17, 21) | 同上 |
| neutral-bluish-50 | rgb(249, 250, 251) | 同上 |
| neutral-bluish-700 | rgb(97, 102, 107) | 同上 |
| neutral-bluish-300 | rgb(207, 211, 214) | 同上 |
| neutral-bluish-75 | rgb(241, 243, 245) | 同上 |
| neutral-bluish-850 | rgb(44, 44, 46) | 同上 |
| deepseek-300 | rgb(183, 200, 254) | ops-dashboard（2026-10-08） |
| deepseek-600 | rgb(72, 104, 178) | 同上 |
| neutral-bluish-60 | rgb(245, 246, 247) | 同上 |
| neutral-bluish-400 | rgb(173, 178, 184) | 同上（**仅装饰/图表系列，禁承载文字**：白底对比度 2.31:1） |
| neutral-bluish-600 | rgb(129, 133, 140) | 同上 |
| blue-450 | rgb(77, 147, 248) | 同上（图表分类色） |
| green-500 | rgb(34, 197, 94) | 同上（成功/通过语义） |
| amber-500 | rgb(245, 158, 11) | 同上（警告/小样本语义） |
| red-500 | rgb(239, 68, 68) | 同上（失败/打回语义） |
| red-400 | rgb(242, 90, 90) | 同上（深色主题 error） |
| **deepseek-700** | **rgb(58, 84, 140)** | **同上 —— ⚠️ UX 新增值（非 DSH 现有条目）**：品牌色阶深档补位，白字对比度 7.43:1。DSH 现有 `deepseek-700-delete rgb(47, 76, 143)` 带 delete 语义，不作通用档复用 |

## Semantic 层（消费登记）

| Semantic Token（DSH alias） | 浅 → 深 | RDD 用途 | 首次登记 |
|------------------------------|---------|----------|---------|
| `--dsw-alias-state-business-tertiary` | deepseek-100 → deepseek-800 | 徽章身份底色 | session-list-badges |
| `--dsw-alias-state-business-primary` | deepseek-500 → deepseek-400 | 徽章身份图标 | 同上 |
| `--dsw-alias-label-primary` | bluish-1000 → bluish-50 | 徽章身份文本 | 同上 |
| `--dsw-alias-label-secondary` | bluish-700 → bluish-300 | 数值链/通用徽章文本 | 同上 |
| `--dsw-alias-markdown-tag` | bluish-75 → bluish-850 | 未知 kind 通用徽章底 | 同上 |

## Semantic 层（独立页面作用域登记：`--ops-*`）

> 作用域：`rdd-engine/dashboard/static/style.css`（独立浏览器页面，见「作用域说明」）。浅色为默认，`body[data-theme="dark"]` 覆盖。**该命名空间只在看板页面内有效，不得被 DSH 渲染端消费**（跨作用域混用会让"改一处全局生效"失效）。

| Semantic Token（`--ops-*`） | 浅 → 深 | 用途 | 来源设计 |
|------------------------------|---------|------|---------|
| `bg-app` | bluish-60 → rgb(21,21,23) | 页面底 | ops-dashboard |
| `bg-surface` | #FFFFFF → rgb(35,35,36) | 卡片/面板底 | 同上 |
| `bg-subtle` | bluish-75 → rgb(44,44,46) | 表头/空态底/chip 底 | 同上 |
| `border-subtle` / `border-default` | rgba(0,0,0,0.06/0.10) → rgba(255,255,255,0.08/0.12) | 边框与分割线 | 同上 |
| `text-primary` | bluish-1000 → rgb(249,250,251) | 主文字/数值 | 同上 |
| `text-secondary` | bluish-700 → rgb(207,211,214) | 次要文字/表头/轴标签 | 同上 |
| `action-primary` | deepseek-500 → deepseek-400 | 链接/图标/聚焦环（**非文字**） | 同上 |
| **`action-on-tertiary`** | deepseek-600 → deepseek-300 | **品牌蓝文字落在品牌淡底/浅底上时专用** | 同上 |
| `action-fill` / `action-fill-hover` | deepseek-600 / deepseek-700 | 填充按钮底 / hover 底 | 同上 |
| `text-on-action` | #FFFFFF | 填充底上的文字 | 同上 |
| `accent-tertiary` | deepseek-100 → rgb(52,65,91) | 选中项底/行 hover 底/tag 底 | 同上 |
| `success` / `warn` / `error` | green-500 / amber-500 / red-500（深色 error 用 red-400） | 状态语义 | 同上 |
| `hero-grad` / `hero-scrim` | `linear-gradient(118deg, rgb(64,92,160), rgb(48,70,120), rgb(37,55,96))` / `rgba(0,0,0,0.10→0.18)` | 品牌 Hero 底 / 文字区压暗层 | 同上 |
| `chart-1` … `chart-6` | deepseek-500 / blue-450 / green-500 / amber-500 / red-500 / bluish-400 | 图表分类色（最多 6 系列） | 同上 |
| **`shadow-pop`** | `0 10px 28px rgba(15,17,21,0.14)` → `0 10px 28px rgba(0,0,0,0.5)` | 浮层面板投影（TopBar 下拉/弹出件） | project-switcher（2026-10-09） |

> **可复用教训（跨设计通用）**：品牌主色作为**文字**落在品牌淡底上通常不达 AA（实测 `deepseek-500` on `deepseek-100` 仅 **3.60:1**）。凡"淡底 + 品牌蓝文字"的组合，必须另取一档更深的品牌色（本设计取 `deepseek-600` → 4.57:1；深色主题取 `deepseek-300` → 6.19:1）。这类组合在 tag、选中导航项、chip hover、空态行动行上都会出现，容易系统性漏检。

## 组件级映射

| Component Token（逻辑名） | → Semantic | 组件 | 来源设计 |
|---------------------------|-----------|------|---------|
| sessionBadge-ident-bg | state-business-tertiary | SessionBadges · 身份徽章底 | session-list-badges-ux.md §1.3 |
| sessionBadge-ident-icon | state-business-primary | SessionBadges · 身份徽章图标 | 同上 |
| sessionBadge-ident-text | label-primary | SessionBadges · 身份徽章文本 | 同上 |
| sessionBadge-chain-text | label-secondary | SessionBadges · 数值链文本 | 同上 |
| sessionBadge-generic-bg | markdown-tag | SessionBadges · 通用徽章底 | 同上 |
| sessionBadge-generic-text | label-secondary | SessionBadges · 通用徽章文本 | 同上 |
| kpiCard-bg / border / radius / shadow | bg-surface / border-subtle / radius-card 8px / shadow-card | KpiCard · 容器（**整卡为锚元素**） | ops-dashboard-ux.md §5.5 |
| kpiCard-value | text-primary + font-kpi 36px + tabular-nums | KpiCard · 主数字 | 同上 |
| cardLink-color | action-on-tertiary | KpiCard · 「进入 →」行动行 | 同上 |
| emptyState-key / fact / action | text-primary / text-primary / action-on-tertiary | EmptyState · 三段式空态（事实/原因/行动） | §5.6 |
| noteBar-warn / fixture | warn 左边框 / 虚线边框 + accent-tertiary 徽章 | NoteBar · 小样本提示 / 夹具排除声明 | §5.7 |
| chartSeries-1..6 | chart-1 … chart-6 | ChartFrame · 系列色（**分布=条形，趋势才折线**） | §5.8 |
| table-head / row-hover / row-selected | bg-subtle + text-secondary / accent-tertiary / accent-tertiary + 左边框 | DataTable · 表头/行态 | §5.9 |
| navItem-* | bg-subtle(hover) / accent-tertiary+action-on-tertiary(选中) | SidebarNav · 导航项 | §5.2 |
| focusRing | action-primary 2px + offset 2px | 全部可交互元素 · 聚焦环 | §5.16 |
| switcherPanel-* | bg-surface / border-default / radius-panel 12px / padding 16px / width min(560px,100%-40px) / shadow-pop / 锚定 top:100%+8px left:24px | SwitcherPanel · 浮层切换面板容器 | project-switcher-ux.md §5.2 |
| pathInput-* | h32 / mono 13px / bg-surface / border-default / radius-card / focus=action-primary 边+accent-tertiary 2px 光晕 | PathInput · 路径输入框 | 同上 §5.3 |
| panelNote-* | 同 NoteBar（bg-subtle+4px 语义左条+radius-card） | PanelNote · 面板内反馈区（info/error/success） | 同上 §5.4 |
| switchFlash-* | NoteBar note-success + sessionStorage 一次性消费 | SwitchFlash · 切换成功提示 | 同上 §5.5 |
| statExpander-hover-border / open-bg / open-label | action-primary / accent-tertiary / action-on-tertiary | StatExpanderTile · hover 边框 / 展开态底 / 展开态 label·hint 字色 | exploration-entry-expansion-ux.md §5.1 |
| statExpander-chevron | text-secondary → hover action-primary / open action-on-tertiary | StatExpanderTile · 指示箭头（JS 注入） | 同上 |
| kpiExpansion-* | bg-surface / border-subtle / radius-panel / shadow-card / padding 24px | KpiExpansionPanel · 容器（与 panel 组件同参） | 同上 §5.2 |
| expHead-hover-bg | bg-subtle | KpiExpansionPanel 头部行 · hover 底 | 同上 |
| rowDetail-bg / rail | bg-subtle / inset 3px action-primary | ExpandableRow 详情行 · 底 / 左轨（对齐 row-selected 模式） | 同上 §5.3 |
| pairStatusBadge-* | bg-subtle 底 / text-primary 字 / dot 8px success·warn·error·neutral-400 | PairStatusBadge · 状态徽章（**色点+文字双编码**：语义识别由达标文字承担，色点为装饰冗余编码按 1.4.11 豁免——语义色禁作文字/淡底） | artifact-pair-observability-ux.md §5.3 |
| pairVerdict-* | dot 同上 / text-primary 14px/1.7 | PairDetail · 判定行（判定+依据同句自证口径） | 同上 §5.4 |
| pairFiles-* | bg-surface / border-subtle / radius-card / max-height 240px 内滚 / 组标题 sticky bg-subtle+text-secondary | PairDetail · 文件清单区（变更/缺失/其余匹配分组，不新鲜组排前） | 同上 |
| pairFileRow-* | mono 12px text-primary / dot 6px / btn-copy-mini 高 22px ghost | PairDetail · 清单行（mini 复制按钮闪变 ✓/× 反馈） | 同上 |
| pairTimeApprox | text-secondary「≈」前缀 + title/aria-label 全文字 | 生成时间 · 近似标注（mtime 双轨口径） | 同上 §5.5 |
| pairPathCopy | field-val-mono + btn-copy-mini + copy-hint | PairDetail · 路径行内复制（动作行之外的第二复制落点） | 同上 §5.4 |
| projectHome-head / card-grid | `--ops-space-5` 内距 / `grid-auto-rows: 1fr` / `repeat(2, minmax(0,1fr))` / gap 16px | ProjectHome · 页头与卡片网格（行等高，≤1024px 单列） | project-home-ux.md §2 |
| projectCard-* | bg-surface / border-subtle / radius-card 8px / padding 24px / shadow-card；hover `translateY(-2px)` + `shadow-card-hover` + 边框 action-primary | ProjectCard · 容器（整卡为锚） | 同上 §3.1 |
| projectMetric-* | label 12px text-secondary / value 16px·700 text-primary·tabular-nums / 缺值 13px·600 text-secondary | ProjectCard · RDD 版本 / 需求归档 | 同上 §2 |
| unreachableCard-* | bg-subtle 底 + dashed border-default + 无阴影 + 名称/数值 text-secondary | ProjectCard · 不可达态（只标注不移除） | 同上 §3.1 |
| unreachableBadge-* | 白底 pill + border-default + 8px error 圆点（装饰）+ text-primary 文字 | 不可达徽标（色点冗余编码，文字承担识别） | 同上 §6 |
| switcherItem-* | min-h 40px / padding 8px 10px / radius-card / hover bg-subtle / 当前行 accent-tertiary；unreachable 原生 disabled | SwitcherPanel · 项目清单行（行即开关；对齐 CTO `.switcher-item`） | 同上 §3.1 |
| homeNote-* | `.note-bar` 同构 + `:empty{display:none}` | 主页反馈区 `#ops-home-note`（浏览失败/清单损坏） | 同上 §2 |
| engineVersion-* | 12px text-secondary label + 值 text-primary·700·tabular-nums（`code`）；title 说明 | 页脚 EngineVersionTag（与项目 RDD 版本可辨识区分） | 同上 §2 |
| switcherProjectList-max | `max-height: 264px` 内滚 | 面板清单容器（容量上限由 CTO 定） | 同上 §5 |
| switcherPanel-width-v2 | `min(600px, calc(100% - 40px))`（v1 560px） | SwitcherPanel · 宽度（为右侧「RDD 版本 · 归档数」留位） | 同上 §2 |
| presetModule-* | `.preset-filebars` 2 列（≤1280 单列）/ `.preset-wrap` max-height:none / `.preset-editor-grid` 2 列（≤1280 单列） | PresetModelsModule · 分区与编辑器网格（仅布局，零色值） | preset-models-config-ux.md §2.2 |
| presetRoute-* | text-secondary(provider) / text-primary(mono model) / border-default(effort 胶囊) / text-secondary(兜底行) | PresetRouteCell · 路由值三态（route / default / 未配置） | 同上 §3.2 |
| presetSourceChip | `.chip` + `.chip-swatch`（项目级 action-primary 色点 / 用户级 neutral-400 色点）/ 覆盖文字 text-secondary | PresetMergedRow · 来源列（色点+文字双编码，覆盖不用警示色） | 同上 §2.3 |
| presetFileStatus | `.badge`(bg-subtle + text-secondary) + `.dot` success/neutral/error 8px | PresetFileCard · 文件状态三态（语义色仅作装饰点） | 同上 §3.1 |
| presetEditor-* | bg-surface / border-subtle / radius-card / padding 12px；.config-input 复用；`is-invalid` = error 边框 + error-tint 2px 光晕 | PresetLayerEditor · 容器与字段错误态 | 同上 §3.4、§4.3 |
| presetFieldError | text-primary 12px + 「!」前缀（不依赖红色单独表意） | PresetLayerEditor · 字段级错误文字 | 同上 §4.3 |

| presetSources-* | bg-surface / border-subtle / radius-card / padding 12px 16px；行间 dashed 分隔 | PresetSourceStrip · 容器与来源行（零色值新增） | preset-models-editor-ux.md §4.1 |
| presetPick-* | select 与自定义输入均 `.config-input`（h32 / radius-card / border-default）；自定义输入宽度 100%；来源 chip 11px text-secondary + border-default pill | PresetPickField · 枚举控件与来源行 | 同上 §4.2 |
| presetRaw-* | 面板 bg-surface / border-subtle / radius-card；编辑区 440px 高、12px mono、line-height 1.6；gutter text-secondary on bg-subtle、右对齐；textarea text-primary on bg-surface | PresetRawEditor · 容器 / 行号 / 编辑区（行号为 text-secondary on bg-subtle 5.21:1） | 同上 §4.3 |
## 变更记录

- 2026-09-20 建立：session-list-badges 首次登记（全部为既有 alias 消费，无新建全局 Token）。
- 2026-10-08 ops-dashboard 登记：① 新增「作用域说明」——"消费既有 alias"规则的作用域边界（DSH 页面内 vs 独立页面），独立页面按"值镜像"建自有命名空间；② 新增 Primitive 登记 11 项，其中 **deepseek-700 rgb(58,84,140) 为 UX 新增值**（品牌色阶深档补位，DSH 无通用对应档）；③ 新增「独立页面作用域 Semantic 层（`--ops-*`）」分节（14 项）并附"淡底品牌蓝文字系统性不达 AA"的可复用教训；④ 新增看板组件级映射 11 项；⑤ 本次登记中验证的对比度数据见表内注明（19 组 ≥4.5:1）。
- 2026-10-09 project-switcher 登记：① Semantic 零新增（全部消费既有 `--ops-*`）；② 新增 `shadow-pop`（浮层投影档，浅深两值）；③ 新增组件级映射 4 组（switcherPanel/pathInput/panelNote/switchFlash）；④ 教训补录：**语义功能色作"文字"落浅底普遍不达 AA**——green-500 on bg-subtle 仅 2.05:1、amber-500 仅 1.93:1，语义色只可用于装饰性冗余编码（左边条/图标），文字一律 text-primary/secondary；success 左条 2.05:1 按装饰豁免与既有 warn/info 同模式处理（完整实测数据见该归档 design/project-switcher-ux.md 附录 A：16 项强制全 PASS）。
- 2026-10-20 exploration-entry-expansion 登记：① Semantic 零新增（全部消费既有 `--ops-*`，本次组合复用既有实测：action-on-tertiary on accent-tertiary 4.57:1 / 深色 6.19:1 等）；② 新增组件级映射 5 组（statExpander 三态 / kpiExpansion 容器 / expHead / rowDetail）；③ 实现教训固化：**行级交互组件的事件绑定用 document 级委托**——视觉稿 v2 逐元素绑定实测存在时序失效面（tbody 填充/刷新换 main 后绑定丢失、点击静默无反应），v3 委托重构根治，已写为规格 §6.2 实现约束。
- 2026-10-20 artifact-pair-observability 登记：① Semantic 零新增（全组合内联脚本实测：文字 10 组全 ≥4.5:1，色点 8 组按 1.4.11 装饰豁免如实记录；green-500 on bg-subtle 2.05:1 回归锚点复现验证脚本正确性）；② 新增组件级映射 6 组（pairStatusBadge/pairVerdict/pairFiles/pairFileRow/pairTimeApprox/pairPathCopy）；③ **状态色判定法**升级为显式规格：语义识别由达标文字承担、色点仅作冗余编码通道（8px/6px + aria-hidden），语义色禁作文字与淡底双禁令落规格 §1.2。
- 2026-12-02 project-home 登记：① Semantic 零新增（全部消费既有 `--ops-*`；浅/深共 19 组对比度脚本实测全 PASS，深色 7 组）；② 新增组件级映射 10 组（projectHome-head/card-grid、projectCard、projectCard-button-reset、projectMetric、currentFlag、unreachableCard、unreachableBadge、switcherItem、switcherProjectList-max、switcherPanel-width-v2、homeNote、engineVersion）；③ 修改一处既有值：SwitcherPanel 宽度 560→600px（面板新增项目清单右侧元信息）；④ 可复用约定两处：**行即开关**（清单行整行触发切换，不设独立动作按钮）、**两处版本必须可辨识**（项目 `.rdd/install.json` 版本 vs 引擎 `package.json` 版本，标签不同、位置不同）。2026-12-02 二次对齐：`.switcher-row` 更名 `.switcher-item`、引擎版本去额外药丸、新增 `homeNote`（按 CTO n3 契约）。
- 2026-12-02 预设默认模型登记：① Semantic 零新增（全部消费既有 `--ops-*`；实测新组合 9 组全 ≥4.5:1：text-secondary on bg-subtle 5.21 / action-on-tertiary on accent-tertiary 4.57 / text-on-action on action-fill 5.39 / 深色 10.42·6.19 等）；② 新增组件级映射 6 组（presetModule 布局 / presetRoute 值 / presetSourceChip 来源 / presetFileStatus 文件态 / presetEditor 容器 / presetFieldError 字段错误）；③ 教训补录：语义色淡底徽章（badge-success 等）在既有体系里文字对比度不足（green-500 on success-tint ≈2.0:1），本设计的状态徽章一律改为「中性底 + 文字 + 8px 装饰色点」，不新增语义淡底文字组合。
- 2026-12-02 v2（QA 测试先行基线对齐）：① Semantic 仍零新增；② 合并视图行收敛为「有效值 + 来源」，分层原值只在两文件分区与编辑器出现（同一事实不在同一行重复两次）；③ 编辑器改为 JS 按需从模板 + JSON 数据岛生成，无 JS 不生成假入口；④ 状态徽章/来源措辞延续「中性底 + 文字 + 装饰色点」与「两层均无条目」口径（口径条保留「未配置」映射）。
- 2026-12-03 预设默认模型编辑改造登记：① Semantic 零新增（全部消费既有 `--ops-*`；沿用 #3 已实测组合：text-secondary on bg-subtle 5.21:1 / text-primary on bg-surface 18.90:1 / action-on-tertiary on accent-tertiary 4.57:1；新增 gutter 用 text-secondary on bg-subtle 5.21:1，chip 11px 文字同为 text-secondary on bg-surface 5.80:1）；② 新增组件级映射 3 组（presetSources / presetPick / presetRaw）；③ 实现教训固化：`.config-input` 的 `flex: 0 1 200px` 在**纵向 flex** 容器里 flex-basis 会变成高度（200px）——枚举控件的 select/input 必须显式 `flex: 0 0 auto; height: var(--ops-hit)`；纵向 flex 里的长 hint 必须 `flex: 1 1 100%; min-width: 0` 才会换行，否则以 max-content 宽度溢出列宽。

## Semantic 层补充登记：--rdd-*（DSH 页面内渲染，2026-12-08 节点详情浮窗）

> 作用域：DSH 页面内的 RDD 插件渲染端（与 --dsw-* alias 同一作用域，故不另起命名空间，只补 DSH alias **缺失**的语义位）。
> 首次登记：2026-12-07-goal-tree-display-ux / #2 节点详情浮窗（design/node-detail-float-ux.md）。
> 触发原因：DSH alias 里没有任何「可承载正文的成功/警示/危险文字色」（--dsw-alias-state-success-primary 白底仅 2.2:1、无 warning alias），直接用会在小字号正文上跌破 AA。
> **F-1 承接（2026-12-08，用户裁定）**：实现层已不再定义/消费 `--rdd-*`——改由 DSH 设计平台既有 alias 承接（link → `--dsw-alias-link`；text-success → `--dsw-alias-state-success-primary`；text-warning → `--dsw-alias-state-warn-label`；text-danger → `--dsw-alias-state-error-primary`；fill-warning → `--dsw-alias-state-warn-tertiary`）。本表保留为历史设计值与对比度记录；深色 5 处实测 ≥4.5:1，浅色 success/warning 受 alias 集缺口限制低于 AA（已知取舍）。详见 `2026-12-07-goal-tree-display-ux/design/node-detail-float-ux.md`「Token 与可访问性」实现映射列。

| Token（--rdd-*） | 浅 → 深 | 对比度（浅/深） | 用途 | 备注 |
|---|---|---|---|---|
| link | #4868B2 → #7AAAFF | 5.39 / 5.99 | 可点正文（引用路径、打开会话） | deepseek-600；deepseek-500 #4176E6 白底仅 4.23，不足 |
| link-strong | #3A548C → #B7C8FE | 7.43 / — | 选中/强调态可点文字 | deepseek-700 补位 |
| 	ext-success | #186B3F → #4ED17E | 6.4 / 6.9 | 「done / 复验通过」文字与图标 | 品牌绿 #22C55E 白底 2.2，仅供图形 |
| 	ext-warning | #8A5A00 → #F7AD31 | 5.9 / 7.2 | 「未裁定 / 等待」文字 | 沿用 #1 的 #E0A23A 仅作图标/描边（白底 2.13） |
| 	ext-danger | #B91C1C → #FF7B7B | 6.47 / 5.4 | 「failed / 驳回」文字 | ed-600 #EC1313 白底恰 4.5，取更深一档 |
| ill-success / ill-warning / ill-danger | #E6FAED / #FEF5E7 / #FEF2F2 → #233C2C / #27241F / #570C0C | — | 判决徽章底 | 与对应 text-* 配对使用 |
| s-title / lh-title | 14px / 22px（两主题同） | — | 面板内标题 | 对应 DSH ont-s-strong-14 档 |

**同时消费的 DSH alias（不新建）**：g-base / g-layer-1 / g-layer-2 / order-l1..l4 / label-primary（及 -dimmed）/ label-secondary / label-tertiary / label-caption / state-business-primary / state-business-tertiary / state-success-primary / state-error-primary / card-fill / interactive-bg-hover / markdown-tag / adius-xs..panel / elevation-prominent。