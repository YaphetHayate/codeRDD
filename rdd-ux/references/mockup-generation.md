# 视觉稿方法论（v2 · 基底协议 + 从小到大）

本文件定义视觉稿的完整生成协议：基底协议（稿基于什么）、Stage 1/2/3 三段推进（从小到大）、方案对比的 fork-join 并行、对比页与定稿索引。稿是 UX 的**主产物**——用户在稿上判断好坏，DEV 照定稿稿复刻。

## 设计理念

**判断发生在小对象上。** 判断单元越小（组件级），方案对比越清晰、迭代越快；整页是最贵的判断对象，只用于最后的确认（Stage 3）。

**所见即所议。** 没有图就没有方向讨论——布局/配色/风格取舍一律在稿上选，不在文字里选。**交互优先边界**：交互优先 / 混合任务先就交互方案（步骤/状态/反馈/异常与失败恢复）达成一致，再谈视觉；交互方案经用户确认前不进入视觉稿，且不得以换风格代替交互修正。**可点低模不属视觉稿**：它是交互确认阶段的过程产物（中性灰阶 / 线框、去风格化），在上游「交互方案确认」段由 UX 会话内基于固定模板自产——不写入 `manifest.json`、不写入 `final-index.json`、不进对比页、不作为视觉定稿候选、不做模型标注，也不参与下方的 fork-join 视觉派遣产物链；产出低模不构成「交互方案确认前产出视觉稿」。

**稿表达的是"这次变更落在真实页面上的效果"。** 脱离真实页面基底、从零复刻整页的"平行世界稿"，用户既无法判断真实效果，也无法据以决策（真实页面的底边栏/HUD/字体/间距必然与手工复刻漂移）——基底真实是稿有效的前提。

---

## 基底协议（每份稿必答"基于什么"）

| 场景 | 基底 | 稿的形态 |
|------|------|---------|
| 改现有页面 · Web 项目 | 真实页面 DOM/CSS | 以真实页面为底，只重做变更区域 |
| 改现有页面 · 引擎/游戏项目（Cocos/Unity/原生） | 真实页面截图 | 截图作底层 × 变更层叠加（变更区以 HTML/SVG 精确绘制覆盖） |
| 全新页面 | 无 | 从零 mock（**唯一允许从零的场景**） |

### 基底获取途径（按序降级）

1. **视觉基底库自库命中**：`.rdd/visual-base/` 是 UX 自持的跨需求基底库——先 `visual-base-capture.cmd --dry-run` 核查（missing / stale / skipped 一目了然），命中且新鲜（登记 build_commit = 当前 HEAD）即拷贝入档使用
2. **capture 引擎现采**：库缺或过期时用 `visual-base-capture.cmd` 现采（UX 自持工具：无头浏览器 CDP；伺服引擎构建产物或直连 Web dev server。入口声明、采集流程、新鲜度红线见 `visual-asset-management.md`）。引擎项目构建产物缺失 → 先申报 DEV 构建（申报的是"构建产物"，不是请人截图）；Web 项目 dev server 未起 → 用项目自身工具链起
3. **用户提供截图**：用户手头有真实页面截图（或现场截一张）——直接采用，归档入 `mockups/base/`
4. **降级：从零复刻 + 显式失真声明**。均不可得时允许从零 mock，但**改现有页面**走本级前必须向用户检查点确认（"基底不可得，将从零复刻，失真范围 X——确认继续？"）并 decisions.jsonl 留痕，且必须**显式声明失真范围**：

```
<!-- base: none (从零复刻) | 失真范围: 底边导航/HUD/字体渲染/间距节奏可能与真实页面不一致 | 原因: 基底库未建、构建产物缺失且用户未提供截图 | 用户检查点: 已确认(decisions.jsonl) -->
```

失真声明写在稿头部注释 + 附件「基底声明」中；Stage 3 效果试看在无真实截图时**不可省过**（见下），必须先补基底。

### 基底存放

`mockups/base/`：真实页面截图（`*.png`，命名如 `shop-16x9.png`）、Web 项目的 DOM 底（`dom.html`）、翻译者形态的参考图（同目录管理）。从视觉基底库拷入的截图：**库是真相源，归档拷贝是需求内不可变引用**——库后续更新不回改已归档需求。

### 参考图与基底的关系

翻译者形态下用户提供的参考图是**目标形态约束**（参数源），真实页面截图是**当前形态基底**（起点）——两者并存时：稿以真实基底为底，参数向参考图对齐。

---

## 素材类型匹配

| 产物 | 主素材 | 理由 |
|------|--------|------|
| Stage 1 判断单元稿 | `html`（默认） | 可 inspect 具体值、可演示状态、DEV 可直接复刻 |
| Stage 1 品牌氛围探索（风格焕新类） | `image` 可选 | 图片表达视觉气质效率高；选定后仍需落回 HTML 定稿 |
| Stage 2 布局稿 | `html` | 线框 + 已定组件嵌入，结构精确 |
| Stage 3 效果试看 | 截图底 + `html` 叠加层 | 表达"变更落在真实页面上的效果" |

### 图片生成工具检测（仅 image 素材时）

1. **关键词命中**：工具名或描述含 `generate` / `create` / `draw` / `render` / `paint` / `image` / `picture` 之一
2. **排除分析类**：工具名或描述含 `analyze` / `extract` / `ocr` / `describe` / `diff` / `read` / `recognize` 之一，即使含 `image` 也排除
3. **探测兜底**：以最小参数试调用，检查返回值是否为图片 URL/路径

全部不命中 → 降级为 HTML（告知用户"无图片生成工具，改用 HTML，视觉氛围表现力受限"）。

---

## Stage 1 · 判断单元方案对比（fork-join 并行）

> 适用：判断单元存在真实分歧空间（新样式/新形态/用户未表达偏好）。无分歧空间（微调/参数已由参考图或既有样式锁定）→ 直接单稿，跳过本节；**单稿同样走升级后的派遣简报**（`on` 态含「设计决策」「工艺规则」两段，见 fork-join 步骤 1.6 与下方派遣单模板）。

### 方案差异化原则

方案之间应回答**不同的设计问题**、主导不同的设计维度，不是"保守/平衡/激进"的同轴滑动；共享参数（文案、数据、基底、既有 Token）**逐字一致**，差异集中在判断单元本身——让用户在"不同的设计思路"之间做选择，而不是在噪音里找差异。

默认三侧重（完整定义含 prompt 骨架与差异化关键句，见下方「默认方向定义库」）：

| 方案 | 设计侧重 | 回答的设计问题 | 主变量 |
|------|---------|---------------|--------|
| **A · 信息优先** | 信息密度与任务效率 | 如何让用户在一屏内最高效地获取与操作信息？ | 信息密度 + 布局 |
| **B · 任务优先** | 任务引导与认知减负 | 如何让用户不被信息淹没、顺畅完成核心任务？ | 信息层级 + 焦点 |
| **C · 体验优先** | 视觉表现与品牌共鸣 | 如何让界面在视觉与情感上打动用户、传递品牌？ | 视觉气质 + 配色 |

**按需定制**：若需求浮现了更贴合的设计张力（如"列表 vs 卡片"、"数据展示 vs 操作引导"），可替换为三个针对该需求的假设。须满足：① 三个侧重互为不同维度；② 每个侧重能一句话说清"它优化的是什么"。

### 模型策略与运行时适配

**核心设计：方向是需求层概念，模型是基础设施层概念，两者解耦。**

- **方向定义**（设计哲学、主变量、prompt 骨架、差异化关键句）全部在「默认方向定义库」，是 UX 方法论的一部分——不随模型配置变化
- **模型策略**在 `rdd-ux/ux_subagent.json`（状态机：`uninitialized → inherit | random | pinned`），决定派遣时执行器用什么模型——**初始为空，不预绑任何模型**
- 执行器是纯执行体：只含通用生成指令，**不含任何方向定义**；dispatch 时由 UX 把方向简报（含完整生成指令）注入，模型按策略在派遣时解析

#### 批次对比口径（方向对比 / 模型对比 / 同批不混用）

> 单变量控制：同一批对比稿只允许变一个变量。**方向对比 = 同模型多方向**（默认）、**模型对比 = 同方向多模型**（按需）、**同批不混用**（未经用户显式指定，同一批不得同时变化方向与模型）。方向画像只作挑模型的软参考——**「按方向画像给同批不同方向分配不同模型」的旧规则已废止**（那会把「方向差异」与「模型差异」混在同一批里）。

| 对比类型 | 主变量 | 固定量（受控基准） | 触发时机 |
|---|---|---|---|
| **方向对比**（同模型多方向） | 设计方向（A/B/C） | **受控基准 = 共同模型**：同批 2–3 份方向稿（Stage 1）或布局稿（Stage 2）全部由同一个模型产出，`provider/model-id` 同值 | 默认：日常 Stage 1 / Stage 2 方案对比默认走方向对比 |
| **模型对比**（同方向多模型） | 产出模型 | **受控基准 = 共同方向**：同批 2–3 份稿使用逐字一致的同一份方向简报（仅输出路径不同），派给不同模型（跨 provider 优先 / pinned 展开清单） | 按需：仅当用户显式提出对比模型（如「换几个模型比比看」）时触发 |
| **混合批次**（用户显式指定方向 + 模型组合） | 方向 + 模型 | 无单一受控基准，以 `note` 如实写明组合 | 用户显式指定混用组合时 |

- **同批不混用**：未经用户显式指定，同一批对比稿不得同时变化方向与模型（单一变量）；方向对比按策略选定 1 个模型复用整批，模型对比才展开多模型。
- **默认与确认轮次**：日常 Stage 1 / Stage 2 方案对比默认走方向对比，不额外增加派遣前确认轮次、不默认连跑两批。
- **模型对比的共同方向前置**：未指定共同方向时先明确单一方向（沿用已选定方向，或向用户确认一个方向）再派遣；模型对比各路简报逐字一致，仅输出路径不同。
- **模型对比不叠加 skill 对照稿**：模型对比批次不叠加 skill 对照（避免再引入 skill 变量造成二次混淆），并向用户一行说明；方向对比下 skill 对照模式不受影响（对照稿与配对方向共享同一简报与同一模型）。
- **用户显式覆写**：若用户主动指定「A 用模型 X、B 用模型 Y」，以用户指令为准（最终决定权在用户），但 `manifest.json`、对比页顶部横幅与交付消息均须如实标注为混合批次，不得冒充纯方向对比或纯模型对比。
- **失败处置链**：方向对比某一路派遣失败 → 优先用同一模型重试（同模型重试）；该模型不可用时整批切到另一个单一模型重出；不得静默仅替换失败单路造成同批混用；确需混用须经用户同意并显式标注为降级批次。
- **受限场景不冒充**：inherit 模式下无法仅靠跟随会话模型完成多模型对比 → 须显式提示用户并引导（临时指定对比模型 / 调整策略），不得用同模型冒充模型对比；可用不同模型不足 2 个（pinned 仅 1 个或目录受限）时显式说明并引导可选路径。
- **豁免与叠加**：单稿（无分歧微调 / 翻译者复刻）与迭代轮不属于多方案对比批次，不强制标注对比类型；同批的方向稿、布局稿对比类型随 `manifest.json` 的 `comparison` 留痕（见下「对比框架」）。

**首次触发征询（mode=uninitialized）**：fork-join 触发前读到空策略，UX 必须先征询用户（dsh 经 `ask_user_question` 工具；其他 runtime 对话询问），选项：

- **允许 · 随机分配**：UX 每批从当前可用模型里自主选定 1 个模型复用于整批（方向对比单批内严格同一模型；模型对比才跨 provider 展开 2–3 个不同模型），不同批次可轮换
- **允许 · 我来指定**：用户点名模型清单（pinned）
- **不允许**：全部执行器跟随当前对话模型（inherit）

用户选择后 UX 把决策写入 `ux_subagent.json`（mode + 可选 pinned + history 留痕），此后按落定的 mode 执行、不再重复询问。用户（运营端）可随时直接编辑该文件改策略——UX 每次派遣前现读，不缓存、免重启；文件损坏或缺字段时安全回落为 uninitialized 重新征询。

**各 mode 的派遣语义（方向对比默认 / 模型对比按需）：**

| mode | 方向对比（默认）= 同模型多方向 | 模型对比（按需）= 同方向多模型 |
|------|-------------------------------|-------------------------------|
| `inherit` | 整批跟随当前对话模型（同一模型） | 无法构成多模型对比 → 显式提示用户并引导（临时指定对比模型 / 调整策略），不得用同模型冒充 |
| `random` | 每批选定 1 个模型复用于整批（需看图时优先视觉可用模型）；不同批次可轮换 | 跨 provider 选 2–3 个不同模型，派逐字一致的同一份方向简报 |
| `pinned` | 整批复用用户点名清单中的 1 个模型（默认首位或本轮用户指定的那 1 个） | 只用用户点名清单中的多个模型，派遣前校验路由仍有效，失效路由报错并提示改配置，不静默降级 |

> **为何 random 跨 provider 优先**：同一个 LLM 即便靠 prompt 区分方向，也容易在审美惯性下趋同；不同模型的训练分布差异天然产生风格分化。方向对比下该条只用于「挑哪 1 个模型复用整批」（不再用于同批内分散模型），可用模型不足 3 个时允许同模型复用，但须向用户明示差异化退化。模型对比时跨 provider 优先仍用于展开 2–3 个不同模型。

**运行时适配矩阵：**

| 契约操作 | dsh | opencode | 无目录源 runtime |
|---|---|---|---|
| 发现可用模型 | `rdd_models` 工具（宿主活目录，含 `inputModalities` 能力标注）；工具不存在 → random 不可用，回落征询用户改 inherit/pinned | 已配置模型 / 物化执行器清单 | 不支持——仅 inherit 可用 |
| 按模型派遣 | workflow 编排脚本 `agent(简报, { provider, model })` | Task 工具 `subagent_type`（执行器由 sync 脚本物化） | 跟随会话模型 |
| inherit 语义 | `agent(简报)` 不传覆盖对，子代理原生继承父会话路由 | 执行器定义去 model 绑定 | 默认行为 |
| 首次征询 | `ask_user_question` 工具 | 对话询问 | 对话询问 |
| 策略生效 | 实时（每次派遣前现读 json + 现查目录） | sync 物化 + 重启 opencode | 实时 |

**dsh 派遣通道细节：** 三方案的简报与「方案 → 模型」分配由 UX 在会话内先解析（策略 + `rdd_models` 目录），经 workflow 工具的 `args` 参数传入编排脚本；脚本内 `agent(简报, { provider, model })` 逐方案派遣——**provider 与 model 必须成对传**，只传 model 会沿用父会话的路由。目录条目的 `inputModalities` 含 `image` 即视觉可用：某方案需要看图（如基于参考图/基底截图生成）时优先分配视觉模型。对照模式下 `args` 另带 `comparison: { pair: "<配对方向 id>" }`，对照简报由编排脚本在脚本内派生（见「对照模式」小节）。

**opencode 降级说明：** Task 工具无法逐次改模型，`random` 在 opencode 下降级为"执行器无绑定 + 方向简报差异化"（等效 inherit）；需要精确控制时用户改用 `pinned`。

### 设计 skill 策略（三态 / 注入 / 安装）

设计 skill（Frontend Design / Impeccable / UI/UX Pro Max / apple-design）的开关与路由由 `.rdd/design-skills/policy.json` 控制，**未初始化 = 无配置行**（UX 首次启动询问一次是否初始化），`off` / `on` 仅表开关。Stage 1 派遣前调用读侧 CLI 机械判定：

```powershell
& "$rdd\scripts\ux-skill-policy.cmd" -Command Resolve -Root <项目根> -Json [-SignalSkill <id>] [-OverrideSkill <id>|off]
```

| 结果 | UX 动作 |
|---|---|
| `state=uninitialized` | 会话内**询问一次**（「初始化 · 保持关闭（推荐）/ 初始化 · 并开启 / 暂不初始化」）。同意 → 运行 `rdd-engine/scripts/ux-skill-install.cmd -Mode off|on` 后重新 Resolve；拒绝 → 视同 off、本会话不再问、不写文件；脚本失败 → 展示摘要、视同 off 继续、不重试 |
| `state=off`（含 `degraded=true`） | 早返回：不读规则记录、不改简报、不拒收；`degraded` 时把 `notice` 提示给用户 |
| `state=on` | 取 `effective` 三时刻 skill；风格信号（关键词命中）经 `-SignalSkill`、用户会话覆盖经 `-OverrideSkill` 传入（只替换 `pre_brief` / `during_generation`，`post_generation` 恒取默认；显式 `none` 不被改写） |
| 退出码 2 | **fail-loud**：`missing[]` 点名缺失 skill 与安装命令；中止派遣、不派任何子代理，提示用户自行运行安装脚本（UX 不代跑） |

`on` 态取规则行（只读，逐条原样使用）：

```powershell
& "$rdd\scripts\ux-skill-policy.cmd" -Command Layers -Skill <id> [-Layer craft|aesthetic] [-Usage think|inject|detect] -Json
```

- **简报前**：取 `usage` 含 `think` 的行（工艺 + 美学，美学仅作考量、让位方向主变量），用于本步骤的设计思考。
- **生成中**：取 `layer=craft` 且 `usage` 含 `inject` 的行，以「ID + text」写入简报「工艺规则」段；美学层仅当该 skill 由风格信号 / 用户覆盖选中且含 `inject` 时内联；默认 skill 的美学层永不进简报。
- **生成后**：取 impeccable `usage` 含 `detect` 的行，交 #4 规则门映射硬 / 软清单。
- 初始化后 UX 只读、不写、不征询；策略 / 安装回执 / 安装产物在 `.rdd/design-skills/`，**不在** `.agents/skills` 等自动发现根。完整契约（三态、优先级、预算、升级重做）见 `references/design-skills/README.md`。

### 注入预算与 token 口径

`on` 态单轮派遣 token 增幅 **≤ 50%**（非对照；按整次子代理调用口径在 S2 集成验收实测一次留证）。日常每轮自检锚定更机械的三条字符预算：每路派遣简报的注入增量 ≤ **1800** 字符（UTF-8 码点），其中「工艺规则」段 ≤ **1300** 字符（含 ID 前缀与标点，可由 `Layers.totals.chars` + ID 行长度机械算出）、「设计决策」段 ≤ **500** 字符（三条各 ≤120 + 依据行）。「工艺规则」段是三路共享常量——同一 skill 三路注入同一规则集、逐字一致，差异只落在「设计决策」与方向行。

- **测量方法**：工艺段量取值 = `Layers -Skill <during_generation> -Layer craft -Usage inject -Json` 的 `totals.chars` + 每条 ID 行固定开销；设计决策段取值 = 三条决策 + 依据行的字符数。相对幅 =（`on` 态整次子代理调用字符 − `off` 态同轮字符）/ `off` 态同轮字符；dsh `workflow agent()` 返回 usage 则直接读 token，否则以「输入字符 + 产出文件字符」为代理口径并在验收记录里声明代理口径。
- **当前实测**：`frontend-design` 工艺 `inject` 9 条 / 732 字符（含 ID 约 1100）→ 在预算内；按估算整次调用相对幅约 +20%，有余量。
- **自动重做计入方式**（#4 边界）：单轮 = 一次 fork-join 首次派遣 + 该轮触发的自动重做（≤1 次/稿）；重做复用同一简报 + 违规报告，其字符**计入单轮总量并记录**，判定锚取**首次派遣**（重做由 #4 的违规触发，不是本需求设计参数能控制的）。
- **对照模式不计入**（#3 对照路多出的 +1 路不计入验收 6 的"非对照"口径）。
- **可修订**：预算常量（1300 / 500 / 1800 字符）与阈值 50% 可按实测修订（需求授权），修订须同步改本节与 QA TC-055 锚定的声明行。

### fork-join 流程

0. **场景前置门（交互优先分叉）**：先校验本次需求已确认的主导面（口径见 `../SKILL.md`「需求解读 · 主导面判定与推进顺序」）。交互优先 / 混合任务：未取得用户对交互方案的明确确认前，**中止进入 fork-join**——不产出视觉稿、不派遣视觉子代理；**可点低模在上游交互方案段完成**（UX 会话内基于固定模板自产，见 `interaction-prototype.md`），不参与本流程的视觉派遣、模型策略征询与设计 skill 注入链路；视觉优先任务：直接进入步骤 1，既有交互规则作为硬约束；布局优先任务：先完成布局方案并取得用户显式排版决策（排版决策门）后再派遣。
1. **解析模型策略与本批对比类型**：读 `rdd-ux/ux_subagent.json`；同一轮判定本批对比类型（默认 `direction` 方向对比 = 同模型多方向；用户显式要求对比模型才 `model` 模型对比 = 同方向多模型；用户显式给出方向 + 模型组合才 `mixed` 混合批次）。`mode=uninitialized` → 先走首次触发征询；其余 mode 按上方「各 mode 的派遣语义」解析出本次的「方案 → 模型」分配（方向对比整批复用 1 个模型，模型对比展开多个模型，同批不混用）
1.5. **解析设计 skill 策略**：按上方「设计 skill 策略」段调用 `ux-skill-policy Resolve`——未初始化 → 询问一次；off → 早返回（零改动）；on → 取生效 skill 与 `Layers` 行；退出码 2 → 中止派遣
1.6. **简报前设计思考（`on` 态专用）**：① 取 `effective.pre_brief` 生效 skill，`Layers -Skill <id> -Usage think -Json` 取 `think` 行（工艺 + 美学都取，美学**仅作考量、让位方向主变量**）；② 对 A/B/C 每个方向：从「默认方向定义库」取该方向的主变量 / 布局倾向 / 配色倾向作为起点，逐条过 `think` 行问「对本方向意味着什么」，命中的写成**具体**决策（带区块名 / 数值 / 色角色，不是占位句），不命中跳过；与方向主变量冲突时方向胜；③ 产出「设计决策」段三条（布局 / 焦点 / 品牌调性各 ≥1 条、每条 ≤120 字符）+「依据」行（引用的 think 行 ID + 方向定义库条目）；④ `think` 行为空集（该 skill 对简报前时刻无 think 规则）→ 设计思考照常进行、以方向定义库为唯一依据，并在「依据」行注明「（pre_brief skill 无 think 行）」——不中止（简报前是 UX 自身的思考辅助，不产生「受 X 约束」的留痕声明）。无 shell 的 runtime 在 `on` 态按 `references/design-skills/README.md` 的判定表现读 `policy.json` + 记录 JSON、按 `layer` / `usage` 字段机械过滤，留痕 `source: "manual"` 并在会话提示一次「无 shell，按文档回退」。
1.7. **模型留痕口径（派遣后记录）**：步骤 3 实际派遣之后，按每一路实际派出的 `provider` / `model` 逐稿记录产出模型（含方向稿、对照稿）；模型信息不可得时按「未知（运行时未暴露）」口径如实记录。留痕只在实际派遣之后发生，不得为「先留痕」提前派遣；步骤 4.2 汇聚时落入 `manifest.json` 的 `variant.model`。
2. **构造方案简报**：UX 基于「默认方向定义库」（或本次定制方向）为每个方案生成完整简报——设计目标 + 主变量 + 驱动要素 + 共享参数（**含基底参数：基底类型/基底文件/失真声明**、文案与数据逐字稿、既有 Token 约束）+ 输出路径 + 完整生成指令。`on` 态另含步骤 1.6 产出的「设计决策」段与该次 `Layers` 输出逐条原样拷贝的「工艺规则」段（三路逐字一致）；`off` / 未初始化态两段整段省略，简报与升级前逐字一致。
3. **并行分发**：一次性派发 2-3 个子代理（派遣通道见上；**对照模式开启且策略为 `on` 时额外派出 1 路对照稿**，见下方「对照模式」小节，原 2-3 路不变）。每个子代理独立完成"构造产出 → 生成 → 存储到指定路径 → 返回一句话视觉特征"
4. **汇聚**
   4.1 **规则门（稿生成后自动运行；硬规则拒收 → 重做 ≤1 次 → 升级用户）**：UX 汇总前逐稿运行 `ux-mockup-rule-gate.cmd -Command Check -Html <稿> -Manifest manifest.json -Json`（批量：`-MockupsDir <目录> -Files a.html,b.html`；对照稿须**同时列入 `-Files`**并另以 `-BaselineFiles` 传入——`-BaselineFiles` 只把批次内该稿翻成 `baseline` 模式、不追加文件集，故不列 `-Files` 则不被扫描——只警示、不拒收、不触发自动重做）。门是代码判定、零 LLM：`on` 态硬规则违规 → **拒收**（退出码 3）→ 按 `redo_brief` 携违规报告回传子代理**重做**（自动重做最多 **1 次**，脚本机械执行上限）→ 仍**拒收** → 用 `ask_user_question` 让用户裁决（接受 / 手动修 / 放弃），**绝不静默放行**；软规则只警示不阻塞。`off` 态只跑警示基线、不拒收不重做（`extensions.rule_gate.warn_when_off=false` 时连基线也不跑）；未初始化态门不运行、不写任何文件。门结论与规则集版本写入每稿 `<稿名>.gate.json` 与 manifest 的 `gate` 块（`verdict` + `ruleset_version`，验收 7 留痕；对照稿走 `baseline` 模式——sidecar 照写、manifest `gate` 块不写，见「对照模式」小节）。本门与 `ux-deliverable-gate` 是**并列**关系：前者管稿内容、会话内运行；后者管交付完备、settle 时只读前者的 sidecar 结论（G5），不对规则做二次判定。自动重做计入 #2 成本预算（每违规稿 ≤1 路派遣）。完整契约与升级话术见 `references/mockup-rule-gate.md`。
   4.2 **汇聚产物**：生成 `manifest.json`（variants schema，含门后 `gate` 块，并按步骤 1.7 逐稿写入模型留痕 `variant.model`；同时把步骤 1 解析出的本批对比类型与受控基准写入顶层可选键 `comparison`）并复制对比框架模板为 `index.html`，会话直出可点路径、门摘要、逐稿「稿 → 模型」对照与本批对比类型声明

**UX 派遣单（每个子代理收到的 dispatch 输入）：**

```
## 方案简报
- 方案：[A 信息优先 / B 任务优先 / C 体验优先 / 本次定制方案名]
- 设计目标：[一句话]
- 主变量：[信息密度 / 信息层级 / 视觉气质]
- 驱动要素：[布局、配色、风格关键词]
- 共享参数：内容领域=[...]、判断单元=[...]、逐字文案与数据=[...]、
  基底=[类型 + mockups/base/ 文件名 + 失真声明（如有）]、既有 Token 约束=[...]

## 设计决策（on 态专用；off 态整段省略，不保留标题）
- 布局：[≥1 条具体布局决策：网格 / 栏数 / 区块顺序 / 密度，落在判断单元上，≤120 字符]
- 焦点：[≥1 条：第一眼落点、主操作如何突出、层级手段，≤120 字符]
- 品牌调性：[≥1 条：配色倾向落到的色角色 / 字体性格 / 质感与装饰度，≤120 字符]
- 依据：[pre_brief 生效 skill 的 think 行 ID（如 ui-ux-pro-max/A-001）+ 方向定义库该方向的布局 / 配色倾向；仅风格信号 / 用户覆盖选中时在此追加该 skill 的立场行：[ID] text 原样]

## 工艺规则（on 态专用；off 态整段省略，不保留标题。三路共享常量：同一 skill 三路注入同一规则集，逐字一致）
来源：[during_generation 生效 skill id] [ruleset_version@pinned_ref]；仅 layer=craft 且 usage 含 inject 的行，按「[ID] text」逐条原样写入，不改写、不增删、不排序：
- [frontend-design/C-001] [text 原样]
- [frontend-design/C-002] [text 原样]
- […直至该集合末条]

## 生成指令（html 素材）
[本方案的视觉气质对齐要求 + 通用 html 约束（见下）]

## 约束
- 输出路径：[direction-a-{slug}.html]
- 仅生成 1 份产物，严格围绕本方案侧重，不向其他方案趋同
- 稿 = 判断单元本身（+ 最小上下文环境），不是整页
- html：内联 CSS、CSS 自定义属性 Token、真实内容、含默认态与 hover 态
```

> 子代理执行器（`.opencode/agent/ux-mockup-*.md`）已内置通用生成约束（内联 CSS、Token、真实内容等），dispatch 简报只需传方案专属的 prompt 骨架与差异化关键句。

**填写规则（以下说明不进简报块，只约束 UX 如何填上面两段）：**

- 「设计决策」三条随方向不同而不同（它是方向主变量的具体化）；「工艺规则」三路**逐字一致**（同一 `Layers` 输出、保持记录顺序）。`off` / 未初始化态拼简报时两段整段省略，其余行与升级前逐字一致——这是简报侧零残留的保证，由 UX 拼简报时的「省略」动作 + QA 基线（两套 TC-001 子序列）+ S2 验收「实际派遣简报 diff 为空」三层守护。
- **工艺规则注入规则**：来源 = `Layers -Skill <effective.during_generation> -Layer craft -Usage inject -Json` 的 `rules[]`，逐条「[id] text」原样、保持输出顺序、不裁剪不排序；三路方向稿（及 Stage 2 多稿、单稿、迭代轮）同一规则集。**美学层**（`layer=aesthetic ∧ usage∋inject`）仅当该 skill 由风格信号 / 用户覆盖选中（`effective.source ∈ {style-signal:<id>, user-override}`）时内联，位置 = 「设计决策」段的「依据」行尾「立场行」（同样 [ID] text 原样）——**不进「工艺规则」段**（工艺段名实相符、只放工艺）。**显式 `none` 守卫**：`effective.during_generation` 为显式 `none` 时（#1 契约允许且不被改写），「工艺规则」段整段省略（注入面视同 off），**不**触发零规则 fail-loud；fail-loud 仅在「非 `none` 且 `rules[]` 为空」时触发。**零规则 fail-loud**：`totals.rules == 0` 且 `during_generation` 非 `none`（如显式选中 impeccable 这类 `moments` 不含生成中时刻、或记录无 inject 行的 skill）→ UX **中止派遣、不派任何子代理**，提示「所选 skill X 对生成中时刻无 craft∧inject 规则，请改选或去掉风格信号 / 覆盖」，不静默产出无约束稿。默认配置（`during_generation=frontend-design`，9 条 / 732 字符）不会触发；本规则补的是 `-SignalSkill` / `-OverrideSkill` 运行时传入面。

### 对照模式（带 / 不带 skill 并排验证）

> **适用范围**：**仅 Stage 1 fork-join 方向稿派遣**。Stage 2 布局稿、单稿、迭代轮均不派对照——布局稿已嵌入 Stage 1 定稿组件（控制不干净）、单稿无 fork-join、迭代轮是对已选稿的修订。

> **与批次对比口径的关系**：模型对比批次不叠加 skill 对照稿（避免再引入 skill 变量造成二次混淆），并向用户一行说明；方向对比批次下本小节规则照常生效（对照稿与配对方向共享同一简报与同一模型）。

**开关与生效前提**：对照模式是 `policy.json` 顶层的可选键 `comparison: { "enabled": false, "pair_with": "a" }`（写者 = 用户手改，UX 只读不写），经读侧 CLI `ux-skill-policy Resolve -Json` 的 `extensions.comparison` 透出（三态均透出、退出码不受影响）；无 shell 的 runtime 在 `on` 态按 `references/design-skills/README.md` 判定表现读 `policy.json`。**生效前提两条同时成立**：`Resolve.state = on` 且 `comparison.enabled = true`——缺一不派对照。已初始化项目缺键 = 关闭。

**派遣规则（验收 1 / 3）**：对照模式开启且策略为 `on` 时，fork-join 在 2-3 路方向稿之外额外派出 1 路对照稿：与策略指定的一路方向稿共享完全相同的方向简报与模型分配，仅不注入「设计决策」「工艺规则」两段。配对方向默认 `A`（manifest id `a`），经 `comparison.pair_with` 可配置为 `b` / `c`。对照路与配对路共用同一「方案 → 模型」分配（provider / model 成对相同，差异只来自 skill 注入），与 2-3 路方向稿同批并行派出（步骤 3 多一个 thunk）；共享参数（逐字文案 / 数据 / 基底 / 既有 Token）逐字一致由下条的「派生」保证，不靠人工抄录。

**对照简报的派生**：由配对方向的**完整简报**机械派生，其余行逐字不动。删除从 `## 设计决策` 行起、至下一个 `## 生成指令` 行之前的全部行（两段连同标题整段剥去、不保留标题）；允许的差异仅两处——① 两段缺失；②「约束」段的输出路径 `direction-{x}-{slug}.html` → `control-{x}-{slug}.html`（两稿不得互相覆盖）。对照简报其余部分**不得出现「对照 / control / 无 skill」字样**（子代理不应知道自己是对照路，避免行为偏移）。

**两 runtime 的派遣通道**：**dsh**——workflow `args` 增 `comparison: { pair: "<id>" }` 段，编排脚本**不接收手写对照简报**，而在脚本内由配对简报按上条规则派生，再以配对路同款 `provider` / `model` 派 `agent(对照简报, { provider, model })`，与其余路同批 `parallel` / `pipeline`；脚本不满足派生前提（找不到两段边界 / 配对 id 不存在）→ 抛错中止派遣、不派任何子代理（零成本 fail-loud）。**opencode**——对照路**复用配对方向的执行器**（对照 A → `Task(subagent_type = "ux-mockup-a", …)`），不新增第四名：执行器是纯执行体模板、每次 Task 都开全新子会话，复用即由构造保证同模型；`sync-ux-subagents` 约定集仍三名、无需重启、无 orphan 误判面。opencode 无编排脚本可挂派生，对照简报由 UX 复制配对简报、删两段、改输出路径（文档纪律）。

**守卫（fail-safe 到「不派对照 + 一行提示」，不报错）**：

- `Resolve.state ≠ on`（`off` / 未初始化 / 会话覆盖 `-OverrideSkill off` / 损坏回落）：对照模式不可用（互斥）——不多派、不报错；仅当 `extensions.comparison.enabled = true`（用户显式开过对照）时会话给**一行**提示「对照模式需策略为 on，本轮未多派对照稿」。纯 off 态（键缺省 / `false`）零文案。
- `pair_with` 不在本轮方向 id 集合（只派 2 路且不含该 id、或定制方向 id 不同）→ 不替用户改选方向，本轮不派 + 一行提示。
- `effective.pre_brief` 与 `effective.during_generation` 均为空或显式 `none`（两段都不会出现）→ 对照无差异可言，不派。
- **关闭对照模式**（改回 `false`）→ 不多派 fork、不产生额外成本，回到 2-3 路，后续轮次不再多派。

**留痕与成对标注（验收 2 / 6）**：对照稿作为独立 variant **紧随配对稿之后**写入 `variants[]`：`{ "id": "<配对稿 id>-control", "name": "<方向名> · 对照（无 skill）", "desc": "<子代理返回的一句话视觉特征>", "type": "html", "src": "control-{x}-{slug}.html", "focus": "对照", "pair": "<配对稿 id>", "skill": { "during_generation": "", "pre_brief": "", "rulesets": {}, "source": "control" } }`。`pair` 单向指向配对方向稿的 `id`（配对稿不加反向键——可推导不冗余；渲染按 `pair` 引用分组、不依赖数组顺序）；`skill.source = control` 是验收 6 的留痕标识，两个时刻写空串、`rulesets` 为空对象（口径同 #2「显式 `none` 写空串」）。对照开启时 `hint` 建议追加一句「对照稿（无 skill）仅作参照，不参与选择」。**对照稿不进入定稿候选**——不写 `final-index.json`、不参与「选 A/B/C」，仅作参照。

**规则门**：对照稿须**同时列入批量 `Check` 的 `-Files` 与 `-BaselineFiles`**（后者只把批次内该稿翻成 `baseline` 模式、不追加文件集）→ baseline 模式只警示、不拒收、不触发自动重做、不进升级询问；**其 sidecar 照写**（`<稿名>.gate.json`，含 `verdict=warn` / `mode=baseline` / 逐规则定位），baseline 模式**不写** manifest `gate` 块——对照的**机械旁证以 sidecar 为准**（如对照稿命中占位文案 / 缺 hover 而「受约束」稿没有）。门脚本零改动。

**对比页渲染**：gallery 按 `pair` 引用分组——存在 `pair` 指向某方向稿的对照 variant 时，两者包进一个**配对容器**（`.pair-group`：外层 `.gallery` 网格的一个网格项，内含两张**完整**卡片**并排**，每稿保留自己的名称 / 描述 / 独立打开），容器顶部一条说明带「对照验证：同一方向简报 · 同一模型，仅差「设计决策」「工艺规则」两段」+「并排 ⇄ 叠放」切换；悬空 `pair`（指向不存在的 id）按独立对照卡渲染、不丢弃。桌面宽度（≥1280px）下配对容器占两列宽，使每张卡与独立方向卡**等宽**（公平对比的前提：卡宽不一致 = iframe 视口不一致）；窄屏占满整行；「单列」布局下仍并排，窄于 600px 上下叠放。**对照卡**：类 `is-control`（中性虚线边框）、徽标「对照 · 无 skill」、**不渲染「选择此方案」**（以「仅作参照 · 不可选」文案替代）、保留「独立打开 ↗」；**带 skill 稿**徽标「受 <during_generation> 工艺规则约束」。守卫写法逐字 `v.skill && v.skill.during_generation`（真值守卫）、对照判定 `v.skill && v.skill.source === 'control'`；`off` 态 manifest（无 `pair`、无 `skill`）→ 无容器、无徽标，渲染路径与现状逐字一致（零残留，由 gallery 模板测试的冻结基线断言）。

> **效度边界**：对照是**单样本**对照——同模型同简报两次生成本身有采样差异，对照差异 ≠ 纯 skill 效应；建议至少看两轮，并以规则门对两稿的机械判定（占位 / hover / 对比度 / CDN 命中数）作旁证。

### 默认方向定义库

> 本节是方向定义的**单一真相源**。子代理执行器不持有方向知识，UX 派遣时从这里取完整生成指令注入 dispatch 简报。换 provider / 改 model 不动本节；要调整设计方向才动本节。

#### 方案 A · 信息优先

- **设计哲学**：如何让用户在一屏内最高效地获取与操作信息？
- **设计目标**：信息密度与任务效率
- **主变量**：信息密度 + 布局
- **视觉气质**：工具感、专业、克制
- **布局倾向**：高密度（多栏网格）、紧凑信息组织、数据可视化突出
- **配色倾向**：工具感专业配色（蓝灰 / 中性），最小化装饰
- **差异化关键句**：`Maximize information density and data visibility, dense grid, minimal decoration, utility-first professional aesthetic.`
- **html 素材方向要求**： 视觉气质对齐"紧凑、信息密集、工具感"。

**image 素材 prompt 骨架**（仅氛围探索用）：

```
A professional [内容领域] UI design for [判断单元].
Layout: dense multi-column grid. Information density: dense.
Visual style: utility-first, minimal decoration, professional aesthetic.
Color palette: [配色方向 × 工具感气质，蓝灰/中性].
[差异化关键句]
```

#### 方案 B · 任务优先

- **设计哲学**：如何让用户不被信息淹没、顺畅完成核心任务？
- **设计目标**：任务引导与认知减负
- **主变量**：信息层级 + 焦点
- **视觉气质**：清晰、温和、聚焦
- **布局倾向**：聚焦式 / 渐进式（主操作区放大居中）、清晰视觉层级、适度留白、主次分明
- **配色倾向**：引导性配色（主操作区视觉突出，其余克制）
- **差异化关键句**：`Clear visual hierarchy guiding the primary task, prominent main action area, progressive disclosure, calm and focused.`
- **html 素材方向要求**： 视觉气质对齐"聚焦、层级清晰、温和引导"。

**image 素材 prompt 骨架**：

```
A professional [内容领域] UI design for [判断单元].
Layout: focused / progressive with prominent main action area. Information density: focused.
Visual style: clear hierarchy, progressive disclosure, calm and focused.
Color palette: [配色方向 × 引导性气质，主操作区突出].
[差异化关键句]
```

#### 方案 C · 体验优先

- **设计哲学**：如何让界面在视觉与情感上打动用户、传递品牌？
- **设计目标**：视觉表现与品牌共鸣
- **主变量**：视觉气质 + 配色
- **视觉气质**：富表现力、有温度、品牌驱动
- **布局倾向**：富表现力（hero / 大留白）、大胆配色或质感、插画 / 渐变 / 动效暗示
- **配色倾向**：差异化视觉语言（可含深色模式、渐变、品牌色大胆运用）
- **差异化关键句**：`Expressive and brand-driven, generous whitespace, bold color and texture, immersive hero, distinctive visual language.`
- **html 素材方向要求**： 视觉气质对齐"富表现力、大留白、品牌驱动"，可使用渐变、动效暗示（CSS transition/animation）、深色模式等差异化手法。

**image 素材 prompt 骨架**：

```
A professional [内容领域] UI design for [判断单元].
Layout: expressive with generous whitespace. Information density: spacious.
Visual style: bold color, texture, brand-driven, distinctive visual language.
Color palette: [配色方向 × 富表现力气质，可含渐变/深色].
[差异化关键句]
```

### 方案定制（按需）

默认三方案覆盖大多数场景。若需求浮现了更贴合的设计张力，可替换为三个针对性假设。须满足：① 互为不同维度；② 每个能一句话说清"它优化的是什么"；③ 为每个定制方案补齐完整定义（哲学/目标/主变量/prompt 骨架/差异化关键句）。

---

## Stage 2 · 布局稿

基于已定核心出布局方案：

- **线框/灰块**表达区块划分与节奏 + **已定组件按真实尺寸嵌入**（不是重新设计组件，是组织它们）
- **基底约束**：页面骨架（导航/底边栏/HUD 等不动区）必须取自基底——Web 项目复用真实 DOM 结构，引擎项目以真实截图为底图
- 产物：`layout-{x}-{slug}.html`（有分歧时 2-3 稿并行，同 Stage 1 机制——**对照模式不适用于布局稿**，布局稿已嵌入 Stage 1 定稿组件，控制不干净；多布局方案对比同为方向对比（同模型多方案））或单稿 `layout.html`
- 布局无分歧空间时可直接并入 Stage 3（一句话说明）

---

## Stage 3 · 效果试看（截图底整合）

真实页面截图为底 × 定稿设计整合，回答"**变更落在真实页面上的效果**"：

1. 取 `base/` 下的真实截图作为底层（整页原图）
2. 变更区域以绝对定位的 HTML/SVG 覆盖层精确绘制（复用 Stage 1/2 定稿参数），边缘对齐真实截图的坐标系
3. 产物 `preview.html`；同时提供 before/after 入口（基底原图 `base/*.png` vs `preview.html`）——对比页的 `base` 字段即为此设计
4. 全新页面：本阶段即从零整页定稿稿（判断单元已在 Stage 1 定稿，此处组页）

> Stage 3 是确认面（"放在真实页面上的感觉对不对"），不是好坏判断面。无真实截图且获取途径均 miss 时，本阶段**不可静默跳过**——先回基底协议补基底，确实不可得才以失真声明从零整合并向用户明示。

---

## 定稿与迭代

### 定稿产物

- **`final.html` = 判断单元定稿稿**（任务核心是整页/全新页面时 = 整页定稿稿）——DEV 复刻的主要参考
- 翻译者形态（用户参考图直接复刻）：Stage 1 即为单稿精确复刻（`reference-mockup.html` 起步），无方案对比

### 迭代流程

```
用户在浏览器中查看稿（对比页 / 独立打开单稿）
  │
  ├── 满意 → 定稿为 final.html，进入收尾
  │
  └── 需调整 → 用户反馈（"间距再大一点" / "主色偏蓝" / "这个区域布局不对"）
      └── 每轮只调整反馈部分，重新生成 → 浏览器刷新即看变化
```

- 每轮迭代只调整用户反馈的部分，不重写整个稿
- **收尾门**：定稿清单（将进入 `final-index.json` 的全部 `.html`）在生成 `final-index.json` **之前**跑一次规则门（`-Trigger final`）——拒收**直接升级用户**（不走自动重做：定稿携带用户确认过的决策，盲目重做会覆盖），接受或修到通过后才生成定稿索引（契约见 `references/mockup-rule-gate.md`）
- 保留前一轮版本（`final-v1.html` / `final-v2.html`），便于回退；确认后最终版定名 `final.html`
- 迭代轮重新派遣同样使用**升级后的派遣简报**：设计决策只改用户反馈部分、工艺规则段逐字不变（同一 ruleset；策略或记录变更时以当次 `Resolve` 为准并更新留痕）

### HTML 稿生成约束

- 独立 HTML 文件，内联 `<style>`，不依赖外部 CDN 或框架运行时——浏览器打开即可正确渲染
- **视觉参数标注在稿内**：CSS 自定义属性（`var(--token)`）承载 Token 值，关键区域以注释标注（色值/间距/字号），DEV inspect 即得——附件文档不重复这些值
- 真实内容（从 requirement.md 的实际数据，非 Lorem Ipsum）
- 包含判断单元的默认态和 hover 态（CSS `:hover`）；focus/active/disabled 等状态以状态演示区呈现（可在稿尾附状态一览）
- 若项目用 Tailwind CSS，在元素上以注释标注等效类名（如 `<!-- class="bg-primary-500 px-4" -->`），渲染不依赖 CDN

### 一致性校验（仅 image 源素材）

image 源选定的方案落回 HTML 定稿后，对比 HTML 渲染效果与选定图片：配色方向一致（主色色相偏差 < 10%）、布局比例一致（区域占比偏差 < 15%）、视觉密度同档。**截图能力不可用时降级**：Token 数值比对（HTML Token vs image 分析提取值）+ 用户目测确认——不静默跳过校验。

---

## 对比框架（固定模板 + manifest 双 schema）

方案产物通过**固定模板**统一对比展示，UX 不重写框架 HTML，只填数据。

### 模板位置

`rdd-ux/templates/mockup-gallery.html`（内联 CSS + JS，支持 `image`(`<img>`) 与 `html`(`<iframe>`) 卡片混排）。

### manifest.json（方案对比页数据源，variants schema）

```json
{
  "title": "[判断单元] 方案对比",
  "hint": "选择最满意的方案后，在会话中告知 UX（如\"选 B\"）",
  "variants": [
    {
      "id": "a",
      "name": "A · 信息优先",
      "desc": "[一句话视觉特征，来自子代理返回]",
      "type": "html",
      "src": "direction-a-{slug}.html",
      "focus": "{slug}",
      "base": "base/shop-16x9.png",
      "skill": {
        "during_generation": "frontend-design",
        "pre_brief": "ui-ux-pro-max",
        "rulesets": { "frontend-design": "1.0.0@c82f95bc9d46711013adb11f692bcd915f559ce0", "ui-ux-pro-max": "1.0.0@ad81b313fe9708039bde40a286605540bab736e9" },
        "source": "policy"
      },
      "model": {
        "provider": "<provider>",
        "model": "<model-id>",
        "name": "<可选友好名>",
        "source": "dispatch"
      }
    },
    {
      "id": "a-control",
      "name": "A · 对照（无 skill）",
      "desc": "[一句话视觉特征，来自子代理返回]",
      "type": "html",
      "src": "control-a-{slug}.html",
      "focus": "对照",
      "pair": "a",
      "skill": {
        "during_generation": "",
        "pre_brief": "",
        "rulesets": {},
        "source": "control"
      },
      "model": {
        "provider": "<provider>",
        "model": "<model-id>",
        "name": "<可选友好名>",
        "source": "dispatch"
      }
    }
  ],
  "comparison": {
    "type": "direction",
    "baseline": "<provider>/<model-id>",
    "note": "<可选一句话说明；mixed 批次必填>"
  }
}
```

- `comparison`（**可选**顶层键，与 `title` / `hint` / `variants` 同级、置于 `variants` 之后；旧 manifest 缺失该键完全向后兼容、渲染零残留）：本批对比类型 + 受控基准的留痕——随步骤 4.2 汇聚一次性写入 `manifest.json`，与实际派遣同批次同源；`final-index.json` 不承载该键（批次级概念不进逐稿定稿索引）。
- `type` 为对比类型，取值 `direction` / `model` / `mixed`：
  - 取值 `direction` = 方向对比（同模型多方向）
  - 取值 `model` = 模型对比（同方向多模型）
  - 取值 `mixed` = 混合批次（用户显式指定方向 + 模型组合，以 `note` 说明）
- `baseline` 为受控基准：方向对比写共同模型的 `provider/model-id`，模型对比写共同方向名（如「B · 任务优先」）；`mixed` 省略 `baseline`，用 `note` 说明。
- `note`（可选）：一句话说明本批口径；`mixed` 批次必填。`comparison` 缺失或不可解析时对比页不渲染横幅（旧 manifest 零残留、不破坏既有冻结基线）。
- `type`: `image` / `html`；`base` 可选——提供时对比页卡片出现「对比基底」切换（before/after）
- `pair`（可选，对照模式）：对照稿单向指向配对方向稿的 `id`（配对稿不加反向键）；对比页按 `pair` 引用分组渲染配对容器，悬空 `pair` 按独立对照卡渲染。`off` / 未初始化 / 对照关闭时不写该键（零残留，见「对照模式」小节）。
- `skill`（可选）：本稿派遣所用 skill 的留痕——`during_generation`（本稿实际受其工艺规则约束的 skill = `Resolve.effective.during_generation`；显式 `none` 时写空串）/ `pre_brief`（驱动「设计决策」的 skill，该时刻为空时写空串）/ `rulesets`（`<ruleset_version>@<pinned_ref>`，直接拷自 `Resolve.rulesets`）/ `source`（`policy` | `style-signal:<id>` | `user-override` | `manual` | `control`；`control` = #3 对照稿）。`off` / 未初始化态**省略整键**（不写 `null`、不写空对象），旧 schema 消费方零感知；语义与写入点见下方「留痕字段契约」。
- `model`（可选）：记录产出该稿的模型留痕——`provider` / `model`（`provider/model-id`，与派遣路由一致），可选 `name` 友好名、`source`（`dispatch` / `inherit` / `derived` / `unknown`）、`unknown`、`derived_from`；对照稿与配对稿写同一个 `model`。不写则不出现，旧 schema 消费方零感知；完整口径见下方「模型留痕字段契约与诚实性口径」。
- **gallery 模板只消费本 schema**（variants 数组）

### final-index.json（定稿索引，mockups schema）

收尾时生成的**归档元数据**，索引本归档全部定稿稿（可跨需求件），供人工与工具读取——gallery 模板**不渲染**它：

```json
{
  "archive": "<归档名>",
  "note": "定稿稿索引。稿为视觉主产物，图表达不了的参数见各设计附件。",
  "mockups": [
    {
      "file": "design/mockups/final.html",
      "requirement": "#1 <需求标识>",
      "title": "<判断单元> 定稿（= vN）",
      "spec": "design/<name>-ux.md",
      "status": "定稿（D<n> 决策留痕）",
      "notes": ["<一句话备注：基底、共享文件、演示数据口径等>"],
      "skill": {
        "during_generation": "frontend-design",
        "pre_brief": "ui-ux-pro-max",
        "rulesets": { "frontend-design": "1.0.0@c82f95bc9d46711013adb11f692bcd915f559ce0", "ui-ux-pro-max": "1.0.0@ad81b313fe9708039bde40a286605540bab736e9" },
        "source": "policy"
      },
      "model": {
        "provider": "<provider>",
        "model": "<model-id>",
        "name": "<可选友好名>",
        "source": "dispatch"
      }
    }
  ]
}
```

- `skill`（可选）：与 `manifest.json` 同源同值的**留痕**——收尾时每条**原值拷贝**该稿（或其派生源稿）最近一次派遣的 skill 留痕；`off` / 未初始化态省略整键。UX 会话内自产、未经派遣的派生稿（如 `preview.html` / `final.html` 整合）沿用源稿留痕，不另造语义。
- `model`（可选）：与 `manifest.json` 同源同值的**模型留痕**——收尾时每条**原值拷贝**该稿（或其派生源稿）最近一次派遣的 `model` 对象，保证归档后仍可逐稿追溯产出模型；不写则不出现，旧 schema 消费方零感知。
- `comparison` **不写入** `final-index.json`（批次级概念；逐稿定稿索引不承载该键，`mockups[]` 既有键集零改动）。

> 两种文件两种用途，不得混用 schema：`manifest.json` 永远是方案对比页数据源（variants[]），`final-index.json` 永远是定稿索引（mockups[]）。

### 留痕字段契约（#3 / #4 交接面）

每份**经派遣简报派出**的稿在 `manifest.json`（variants）与 `final-index.json`（mockups）各带一条可选 `skill` 留痕，回答「这份稿受哪个 skill 的哪版规则约束」：

| 子键 | 取值 | 口径 |
|------|------|------|
| `during_generation` | skill id 或空串 | 本稿实际受其工艺规则约束的 skill = `Resolve.effective.during_generation`；显式 `none` 时写空串（注入面视同 off，不触发零规则 fail-loud） |
| `pre_brief` | skill id 或空串 | 驱动「设计决策」的 skill = `Resolve.effective.pre_brief`（该时刻显式 `none` 或为空时写空串） |
| `rulesets` | `{ "<skill>": "<ruleset_version>@<pinned_ref>" }` | 上述两个 skill 的版本钉住，直接拷自 `Resolve.rulesets`（供升级归因） |
| `source` | `policy` / `style-signal:<id>` / `user-override` / `manual` / `control` | `Resolve.effective.source`；无 shell 回退写 `manual`；`control` = #3 对照稿（`during_generation` / `pre_brief` 写空串、`rulesets` 空对象，另带 `pair`） |

- **写入点**：`manifest.json` 在汇聚时随 variants 一并写；`final-index.json` 在收尾生成时每条原值拷贝该稿最近一次派遣的留痕。显示名不在留痕里冗余（经 `design-skills/index.json` 的 `name` 可查）。
- **`off` / 未初始化态省略整键**（不写 `null`、不写空对象）——旧 schema 消费方字节级无感。
- **#3 对照模式**：对照稿 = 配对稿简报**仅剥去「设计决策」「工艺规则」两段**（两段即全部 skill 注入，别无其他注入点）；其留痕 = `skill.source = "control"` + `during_generation` / `pre_brief` 写空串 + `rulesets: {}`，同一 variant 另带 `pair`（单向指向配对稿 id）。对照稿**不进入定稿索引**（不写 `final-index.json`）——它只作参照，不是定稿候选。
- **#4 规则门**：门结论与规则集版本写入 `skill` 的**同级独立键** `gate`（`{ verdict, resolution, ruleset_version, skill_ruleset, hard, soft, report }`，由脚本经 `-Manifest` 机械写入，UX 不手改），不嵌进 `skill`、不改其键语义；每稿另有同目录 sidecar `<稿名>.gate.json`（全量轮次真相）。门的取态方式以 `design/mockup-rule-gate-cto.md` 决策 #7 为准——门自行经 `Resolve` 取态（state / post_generation / rulesets / extensions），**不**读 #2 留痕来判定是否运行；`off` / 未初始化态不写 `gate` 块与 sidecar（零残留）。
- **gallery 徽标**（#3 实现）：渲染 `skill` 徽标须用 `if (v.skill && v.skill.during_generation)` 形式的真值守卫，**不得**写成 `v.skill || '…'` 或 `!v.skill`；建议文案「受 <during_generation> 工艺规则约束」、对照稿「对照 · 无 skill」。

### 模型留痕字段契约与诚实性口径

每份**经派遣简报派出**的稿（方向稿、对照稿、布局稿、迭代稿）以及 UX 自行整合的派生稿，在 `manifest.json`（variants）与 `final-index.json`（mockups）各带一条**可选**对象键 `model`，记录产出该稿的模型，与派遣路由一致（`provider/model-id`，必要时附友好名）：

| 子键 | 取值 | 口径 |
|------|------|------|
| `provider` | provider 路由键 | 实际派遣路由的 provider；模型信息不可得时写空串 |
| `model` | model-id | 实际派遣路由的 model；模型信息不可得时写「未知（运行时未暴露）」 |
| `name` | 友好名（可选） | 模型友好显示名，仅作展示辅助，不替代 `provider/model-id` |
| `source` | `dispatch` / `inherit` / `derived` / `unknown` | 留痕来源：实际派遣 = `dispatch`；跟随会话模型且运行时未暴露具体路由 = `inherit`；UX 自行整合的派生稿 = `derived`；不可得 = `unknown` |
| `unknown` | `true`（仅不可得时出现） | 模型信息不可得时显式写 `true`，不省略、不编造 |
| `derived_from` | `["<provider/model-id>", ...]`（仅 `derived` 时出现） | 派生稿的全部源稿模型，逐条列出 |

- **留痕只在实际派遣之后发生**：不得为「先留痕」提前派遣（严守交互优先硬约束）——`manifest.json` 在每次汇聚（Stage 1 方向稿 / 对照稿、Stage 2 布局稿、迭代轮）按实际派遣路由逐稿写入；`final-index.json` 在收尾生成时原值拷贝该定稿（或其派生源稿）的 `model` 留痕，保证与 `manifest.json` 同源同值、归档后长期可追溯。
- **诚实性口径（六类边界，逐稿独立判定）**：
  1. **同批全部同模型**：每稿仍如实标注，不因相同而省略、折叠或只标一次。
  2. **对照稿**：对照稿标注与配对稿同模型（`model` 对象逐字一致）——差异只能归因于 skill 注入，不混入模型差异。
  3. **迭代稿**：迭代轮重新派遣时，留痕更新为该轮实际模型，不沿用上一轮。
  4. **UX 自行整合的派生稿**（如 `preview.html` / 整合版 `final.html`）：`source: "derived"`、`derived_from` 列出全部源稿模型，展示「UX 整合（源稿模型 X）」；多源时列出全部源稿模型，不冒充独立派遣产出。
  5. **`inherit` 模式**：能读到当前会话路由时标实际模型（`source: "dispatch"`）；运行时未暴露具体路由时 `source: "inherit"`、展示「跟随会话模型」，不写空值。
  6. **不可得与混合批次**：模型信息不可得时写 `source: "unknown"`、`unknown: true`、`provider: ""`、`model: "未知（运行时未暴露）"`；同批混有可解析与不可解析稿时逐稿如实标注、不整批降级为未知，**不得编造**、**不得静默缺失**。模型目录不可用 / 运行时未暴露模型时同样显式写「未知（运行时未暴露）」，绝不编造。
- **同源同值**：对比页卡片徽标、会话交付消息「稿 → 模型」对照与 `manifest.json` / `final-index.json` 留痕三处同源同值；交付消息中逐稿一行的对照须与留痕逐字一致。
- **零机制改动**：以上只记录并展示分配结果，模型策略（`inherit` / `random` / `pinned`）的分配逻辑与派遣通道（`provider` 与 `model` 必须成对）零改动。

### UX 产出步骤

1. **复制模板**为对比页：`cp rdd-ux/templates/mockup-gallery.html <mockups>/index.html`
2. **生成 `manifest.json`**（同目录，variants schema）；`on` 态同时把每条 variant 的 `skill` 留痕一并写入（`off` / 未初始化态省略整键）；对照模式开启时把对照 variant **紧随配对稿之后**写入（含 `pair` + `skill.source = "control"`），并在 `hint` 追加「对照稿（无 skill）仅作参照，不参与选择」；**同时把每稿实际派遣的模型留痕 `model` 一并写入**（与派遣路由一致；不可得按「未知（运行时未暴露）」），对照稿写与配对稿相同的 `model`；并把本批对比类型与受控基准写入顶层可选键 `comparison`（方向对比记共同模型 / 模型对比记共同方向；缺省时不写，旧 schema 零残留）
3. **过规则门**：逐稿 `ux-mockup-rule-gate.cmd -Command Check -Html <稿> -Manifest manifest.json -Json`，按第 4 步 4.1 的分级处置收敛（拒收 → 重做 ≤1 → 升级用户）；`gate` 块由脚本写入、每稿旁留 `<稿名>.gate.json`（`off` 态不写 manifest 字段）
4. **推荐**把**门后**的 manifest 内容粘贴进 `index.html` 的 `<script id="rdd-manifest">` 标签——file:// 双击即可查看，无需 server；`manifest.json` 文件仍保留（供归档与工具读取）
5. **会话直出可点路径**：对比页 + 各单稿 + 门摘要（硬违规 / 软警示 / 已裁决项），并附**逐稿一行「稿 → 模型」对照**（覆盖方向稿 / 对照稿 / 布局稿 / 迭代稿，与 `manifest.json` 留痕同源同值）；同一句声明**本批对比类型与受控基准**（与 `manifest.json` 的 `comparison`、对比页顶部横幅三处同源同值）

### 模板内置能力

- 卡片「选择此方案」→ 高亮 + 底部状态条提示回会话告知
- **每稿「独立打开 ↗」**：新窗口全屏查看单个稿（不受卡片/iframe 尺寸压缩）——多页/多状态稿以此独立浏览
- `base` 字段存在时「对比基底」切换（before/after）
- **对照模式配对容器**：`pair` 引用成立时把带 skill 稿与对照稿包进同一网格项并排（顶部说明带 + 并排/叠放切换）；对照卡虚线边框、徽标「对照 · 无 skill」、不可选（「仅作参照 · 不可选」）
- **模型徽标**（#4 实现）：每稿卡片名称旁渲染产出模型徽标——派遣态显示 `provider/model-id`（友好名可置于 `title`）；派生稿显示「UX 整合（源稿模型 X）」；`inherit` 未暴露具体路由显示「跟随会话模型」；不可得显示「未知（运行时未暴露）」。`model` 缺失时整枚不渲染（旧 manifest 零残留）
- **批次对比类型横幅**（#5 实现）：对比页顶部整行横幅按 `comparison.type` 显示「方向对比 · 同模型 <baseline>」「模型对比 · 同方向 <baseline>」「混合批次 · <note 或 baseline>」；`comparison` 缺失时横幅不渲染（旧 manifest 零残留、不破坏既有渲染基线）
- 布局切换：网格（3 列）/ 单列大图；全屏

---

## 文件组织

```
.rdd/changes/archive/.../design/
├── {name}-ux.md                    # 参数附件（只补图表达不了的）
└── mockups/
    ├── base/                        # 基底：真实截图 / Web DOM 底 / 参考图
    │   ├── shop-16x9.png
    │   └── reference-1.png
    ├── direction-a-{slug}.html      # Stage 1 方案（2-3 份；image 源时 direction-a-{slug}.png）
    ├── control-a-{slug}.html        # 对照稿（对照模式开启时；与配对稿同简报、仅剥两段）
    ├── layout-{slug}.html           # Stage 2 布局稿（或 layout-{x}-{slug}.html 多稿）
    ├── preview.html                 # Stage 3 效果试看（截图底整合）
    ├── final-v1.html                # 迭代版本（如有）
    ├── final.html                   # 定稿（DEV 主要参考）
    ├── final.html.gate.json         # 该稿规则门报告 sidecar（脚本写，含轮次与裁决）
    ├── manifest.json                # 方案对比页数据源（variants[]，on 态含 gate 块）
    ├── index.html                   # 对比页（模板副本，内嵌 manifest）
    └── final-index.json             # 定稿索引（mockups[]，收尾时生成）
```

> `final.html` 是 DEV 的主要参考；`preview.html` 回答"放在真实页面上的效果"；规格附件是图表达不了参数的唯一载体。

---

## 子代理配置维护（opencode 运行时）

> 本节定义 opencode 执行器的同步机制。策略真相源是 `rdd-ux/ux_subagent.json`，同步由脚本 `rdd-engine/scripts/sync-ux-subagents.cmd` 按 mode 自动完成，UX 不手改 agent 定义文件。dsh 运行时**不消费**本节——策略实时生效，无物化步骤。

**执行器约定集：** `ux-mockup-a` / `ux-mockup-b` / `ux-mockup-c`（固定三名，对应 fork-join 三方案；方向知识永不进入执行器）。frontmatter 的 model 绑定按 mode 推导：`pinned` → 第 i 条 pinned 绑到第 i 个执行器（清单不足 3 时其余执行器无绑定，清单超出只用前 3）；`inherit` / `random` / `uninitialized` → 全部执行器无 model 绑定。

**同步脚本管什么：**

| 操作 | 触发条件 | 脚本动作 |
|------|---------|---------|
| **Create** | 约定集有、磁盘无对应 .md | 从内嵌模板生成 agent 文件（frontmatter 按 mode 推导），加入 `managed` 列表 |
| **Update** | 磁盘有、但 frontmatter model 绑定与 mode 期望不一致 | 只替换 frontmatter 的 model 绑定行，正文不动 |
| **Delete** | `managed` 有、约定集无 | 删 agent 文件，从 `managed` 移除 |
| **Orphan 警告** | 磁盘有、`managed` 与约定集均无 | 警告，不自动删（防误删用户手建 agent） |

> `managed` 列表是脚本的所有权记录：只有曾由脚本创建过（在 `managed` 里）的 agent 才允许被脚本删除。

**何时运行脚本：**
- 首次使用 mockup 生成前（确保配置就绪）
- 用户明确告知换了 provider / model，或直接编辑过 `ux_subagent.json` 的策略（mode / pinned）
- `ux_subagent.json` 被修改后（UX Read 时发现不一致）

**运行方式：**

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }; & "$rdd\scripts\sync-ux-subagents.cmd"
```

UX 调用后读取脚本输出：
- **无变更** → 配置已是最新，继续 fork-join 流程
- **有变更** → 告知用户"agent 配置已变更（列出 created/updated/deleted），需**重启 opencode** 才能生效"，等待用户重启后再进入 mockup 生成
- **有 orphan 警告** → 向用户报告，询问是否纳入管理（加入 `managed`）或手动清理

**干跑预检（可选）：** 加 `-WhatIf` 参数只报告不执行。

**UX 不手改 agent 文件：** agent 定义（`.opencode/agent/ux-mockup-*.md`）由脚本全权管理——正文是通用执行器模板（固化在脚本内），frontmatter 由脚本从 json 的策略状态推导。UX 手改会被下次同步覆盖。`ux_subagent.json` 由用户（运营端）随时直接编辑；UX 仅在首次征询落定后写入一次决策结果（mode + 可选 pinned + history）。

---

## 与其他阶段的衔接

| 上下游 | 衔接点 |
|------|--------|
| 需求解读 | 三轴（类型/基底/验收）+ 判断单元是 Stage 1 的输入；基底获取在解读的内部准备中完成 |
| Stage 1（判断单元） | 定稿参数直接进入 Stage 2 布局稿与 Stage 3 整合 |
| 收尾（附件） | 定稿稿内已标注的参数不进附件；附件只写组合状态矩阵、动效时序、文案口径、边界行为 |
| DEV | final.html 是复刻的主要参考；preview.html 提供真实页面效果上下文；附件提供图外参数 |
