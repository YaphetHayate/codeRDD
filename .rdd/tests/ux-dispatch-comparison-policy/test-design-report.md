# 测试设计报告 — 派遣对比口径：方向对比同模型、模型对比同方向、同批不混用（需求 #5 / DRV2）

- **归档**：`.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates`
- **节点**：n23（QA / DESIGN 阶段 · 时机一 测试先行；bridge run `deliver-2026-12-11-ux-flow-sequencing-gates`）
- **需求**：`requirements/ux-dispatch-comparison-policy.md`（验收标准 1–5 + 边界与异常 + 用户场景）
- **整体判据**：`requirements/overview.md#整体验收判据` 第 6 条（方向对比各稿 model 完全一致 / 模型对比简报逐字一致且跨模型 / 三处对比类型留痕一致 / 受限场景显式提示）
- **上游裁决口径**：`decisions.jsonl` D14（派生确认）/ D15（默认方向对比、模型对比按需触发）/ D16（按策略选 1 个模型复用整批）
- **独立性声明**：本设计只读 `requirements/` 与项目代码，**未读取 `design/`**（CTO 设计文档）；全部产物写入 `tests/` 与本功能用例库，未改任何业务代码。

## 一、功能归属识别

| 需求 | 功能 | 类型 | 说明 |
|------|------|------|------|
| #5 派遣对比口径 | `ux-dispatch-comparison-policy` | 新建 | 既有功能均不覆盖「一批对比稿是否单变量受控」：`ux-mockup-model-attribution` 管**逐稿模型可观测性**（留痕 / 徽标 / 对照），`ux-comparison-mode` 管 **skill 变量**对照，`ux-dispatch-brief` 管简报与 skill 留痕；本功能管**批次级受控变量选择**（方向 or 模型）与其三处呈现一致 + 旧规则废止。 |

跨功能关联（`crossFeature`）：`ux-mockup-model-attribution`（复用逐稿 `model` 留痕与「稿 → 模型」对照，三处一致的第二半是它）、`ux-comparison-mode`（skill 对照与模型对比不得叠加）、`ux-dispatch-brief`（同一 variants schema 家族，只允许新增可选顶层键）。

## 二、测试要素提取（AC 编号约定）

需求验收标准编号在此映射为 `AC-5.1` ~ `AC-5.5`（需求 #5 的第 n 条验收标准），便于与整体判据 6 对齐：

| 验收标准 | 提取要素 | 覆盖 |
|----------|----------|------|
| AC-5.1 默认方向对比同模型 | 两类口径定义、三模式（inherit/random/pinned）单批同模型口径、旧规则废止（负向锚）、默认触发且不增确认轮次、机制不变 | TC-003 / 004 / 006 / 007 / 008 / 009 |
| AC-5.2 按需模型对比同方向 | 按需触发条件、共同方向前置、简报逐字一致 + 跨模型、不叠加 skill 对照 | TC-010 / 011 / 012 |
| AC-5.3 同批不混用与失败处置 | 单一变量硬约束、同模型重试 → 整批切换 → 用户同意后标注降级、用户显式混用如实标注 | TC-013 / 014 |
| AC-5.4 对比类型留痕与三处一致 | manifest 顶层可选字段（类型 + 受控基准、向后兼容）、对比页顶部横幅（两类批次 + 受控基准 + 数据驱动）、三处同源、交付消息声明 + 保留「稿 → 模型」 | TC-001 / 002 / 015 / 016 / 017 / 018 / 019 |
| AC-5.5 边界降级与自检闭环 | inherit / 模型不足 / 运行时受限显式提示不冒充、skill 对照共存、自检项、单稿与迭代豁免 | TC-005 / 020 / 021 / 022 |

共 **22 条** TC：P0 12 条、P1 8 条、P2 2 条；`acceptance` 全非空（无孤立用例），AC-5.1–5.5 全覆盖。

## 三、测试层级与形态（测试先行）

| 层 | 手法 | 说明 |
|----|------|------|
| 文档契约层 | 解析 `mockup-generation.md` 的 manifest schema 与策略段；`execution-strategy.md` / `SKILL.md` 交付面；`self-check.md` 检查表；`ux_subagent.json` 规则自述 | 静态锚，实现落地即真实判定；负向锚（旧规则废止）用「句内必有废止语境」避免误伤注释/历史说明 |
| 数据 schema 层 | **不预设键名**：以冻结基线的 manifest 顶层键集（title / hint / variants）为参照，把「新增顶层键」识别为本批对比类型字段；类型取值词汇由文档就地推断 | CTO/DEV 可自由命名（`comparison` / `batchComparison` / …），VERIFY 期只重绑适配层 |
| 渲染行为层 | `gallery-comparison-probe.mjs` 在桩 DOM 中**真实执行** `templates/mockup-gallery.html`，回传全部被渲染元素与卡片 | 无浏览器（受限沙箱 headless 不可用，tips 20261202T073931Z-QA-0dc5）；横幅落点不预设，适配层三级定位（显式横幅元素 → 标题/提示行 → 首个卡片之前的文本） |
| 判定器层 | `Get-BatchConsistency`：方向对比同模型 / 混模型违规 / 模型对比多模型 / 同模型冒充违规 / 无字段 | 供哨兵自证，也供 VERIFY 与集成期对**真实批次 manifest** 做同批不混用机械核对 |
| 机制不变层 | 冻结 `policy-mechanism-baseline.json` + 文档语义关键句 + 派遣计数与 provider+model 成对通道 | 只改分配规则话术，不改状态机框架 |

**测试先行硬约束落实：**

1. **绑行为契约、不绑实现形态** — 字段键名、类型枚举词汇、横幅 DOM 落点、CSS 类、渲染函数内部结构全部收口在 `dispatch-comparison-adapter.ps1`；断言只要求「顶部可见本批对比类型与受控基准」「旧 manifest 零残留」「新旧规则话术符合单变量口径」。
2. **实现缺席时套件可跑** — 行为类用例以「策略面未交付」为 gating 锚 skip，skip 原因**逐项列出缺失锚点**；实现落地后同命令复跑自动激活。当前全量 dry-run：`pass=15 / fail=0 / skip=17`（17 个 skip 全为待交付的对比口径行为面，静态护网 5 条 TC 全绿）。
3. **出厂自检（8 项哨兵）** — UTF-8 BOM×2、中文契约字面量、渲染 harness 可执行（对**当前模板**真实渲染成功并回传元素表）、夹具齐全与基线键数、旧 manifest 无对比字段、策略机制基线合法、**判定器自检**、**横幅定位三级自检**、**新增顶层键识别自检**、cases.json 结构自洽。
4. **守卫内机构 mock 预验证（本节点重点，tips 20261020T152049Z-QA-a30f）** — 见 §五。

## 四、dry-run 记录（真实仓库当前态）

```
运行命令（实现落地后同命令复跑自动激活）：
  powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-dispatch-comparison-policy/ux-dispatch-comparison-policy-qa-verify.ps1 -Mode full

-Mode baseline ：RESULT assert pass=15 fail=0 skip=0  tc=5  sentinel_fail=0
-Mode full     ：RESULT assert pass=15 fail=0 skip=17 tc=22 sentinel_fail=0

跳过清单（17 条 gated TC，全部为「策略面未交付」缺失锚点：bothTermsDefined / directionLabelDefined / modelLabelDefined）：
  TC-006 / 007 / 008 / 009 / 010 / 011 / 012 / 013 / 014 / 015 / 016 / 017 / 018 / 019 / 020 / 021 / 022
```

## 五、守卫内机构的 mock 演练（先行期必做）

先行期 17 条 gated 用例全部 skip ⇒ 守卫内的**契约探测 / 运行时夹具生成 / 横幅定位 / 三处一致断言 / 负向锚**从未执行。演练做法（脚本：`.rdd/tmp/ux-dispatch-rehearsal/mock-delivery.ps1`，树外模拟根，`.rdd/tmp` 已被 gitignore）：

1. 在模拟根搭一份**已交付形态**的 mock 交付面：`mockup-generation.md`（两类口径 + `comparison` 顶层字段示例 + 三模式表格 + 失败处置 + 豁免）、`execution-strategy.md` / `SKILL.md`（交付声明对比类型 + 稿 → 模型 + 三处同源）、`self-check.md`（对比口径一致性项）、`ux_subagent.json`（random 单批同模型）、`mockup-gallery.html`（横幅由 `manifest.comparison` 驱动，落点显式 `#comparison-banner`）。
2. 把同一套件复制进模拟根（零改动）跑 `-Mode full`。
3. 演练结果：**pass=57 fail=0 skip=0 tc=22 sentinel_fail=0**（全部 gated 用例真实执行并转绿）。

演练抓到并已修复的 3 个守卫内缺陷（干跑发现不了，全部在实现落地后才暴露）：

| # | 缺陷 | 修复（断言语义不改） |
|---|------|----------------------|
| 1 | 合成 manifest 用 hashtable，判定器/取属性只走 `PSObject.Properties` → 判定器自检全 false | 适配层加 `Get-PropCI` / `Get-PropNames` / `Get-LeafPairs`，同时支持 PSCustomObject 与 IDictionary |
| 2 | 「类型取值」用整段 JSON 子串匹配 → 键名 `baselineModel` 含 model，被误判成「模型对比」（正是本需求要消除的语义混淆） | 改为拍平叶子对 + 只认「类型叶」值精确相等；无类型叶再退回全值精确匹配 |
| 3 | 运行时夹具靠字符串替换文档示例 → 示例常带 `<provider>/<model-id>` 占位，替换静默失效，横幅仍显式方向对比（TC-017b 假绿风险/假红） | 改为**结构化重建**对比类型值（识别类型叶 + 基准叶），示例不可解析则原样返回并由用例 skip，不误判 |

## 六、回归护网（先行基线，现在即真实运行）

| TC | 护的是什么 | 现状 |
|----|-----------|------|
| TC-001 | 旧 manifest（无对比类型字段）照常渲染、零残留、不显示任何对比标识、对照卡不破 | ✅ |
| TC-002 | manifest 顶层既有键集不缩小（新增字段不得替换/删除 title / hint / variants） | ✅ |
| TC-003 | 模型策略机制零改动（四态值域 / 策略文件键集 / pinned 成对 / 首次征询 / provider+model 成对） | ✅ |
| TC-004 | 派遣计数不变（2-3 路 + 对照 +1），对比口径不增派遣面 | ✅ |
| TC-005 | 方向对比下 skill 对照仍有效（对照稿与配对稿同模型声明仍在） | ✅ |

## 七、VERIFY 期（时机二）执行指引

1. 直接 `-Mode full` 复跑；预期 skip 从 17 降到 0，全部转 PASS。
2. 若出现 skip：先看 SKIP 原因列出的缺失锚点——`bothTermsDefined / directionLabelDefined / modelLabelDefined` 缺失 ⇒ 策略面未交付（**需求缺失**，不是套件失效，按第四步报告要素报现象）；`TC-015+` 单独 skip ⇒ manifest 对比类型字段未交付。
3. 若实现形态与探测不一致（字段名不规则 / 类型取值非枚举形态 / 横幅落在非预期元素）：只重绑适配层（`Get-ComparisonContract` / `Get-ComparisonTypeTokens` / `Get-BannerText` / `New-ComparisonValue`），**断言语义不动**；重绑后必须复跑 mock 演练确认仍全绿。
4. 真实批次抽样（AC-5.1「同批方向稿 model 完全一致」、AC-5.2「各路简报逐字一致」的人眼/对话面）：把真实批次 `manifest.json` 喂 `Get-BatchConsistency -Manifest <obj> -Contract <Get-ComparisonContract 结果>`，机械核对 declaredType / sameModel / mixed / violations；对话面（交付消息实际声明）由 `[集成验收·S2]` 抽样。
5. 代码质量检查与 git 提交属时机二职责；本节点未做（时机一硬边界）。

## 八、判定口径与已知边界

- **「方向对比同模型」的机械面与语义面**：机械可核的是 ① 文档把「整批同一模型」写成三模式的口径（TC-007）、② 旧「按方向画像分散配模型」规则被废止（TC-008b）、③ 真实批次 manifest 的逐稿 `model` 一致性判定器（§七.4）。**实际派遣路由是否真按该口径执行**需真实 UX 会话样本（`[集成/联调]`），单测不替代。
- **「模型对比简报逐字一致」**：简报是派遣输入（不进 manifest/final-index），机械面只能覆盖「文档要求逐字一致 + 类型与受控基准留痕」（TC-010/011/015/017）；逐字比对需真实派遣参数样本，属集成面。
- **对比页「顶部」的口径**：以「打开对比页首屏可见」为主观面，机械面用三级定位（显式横幅元素 / 标题提示行 / 首个卡片之前的文本）+ 类型词校验代替；CSS 布局位置不在单测覆盖范围。
- **横幅类型词**：需求用户场景明确写了「方向对比 · 同模型 `<provider/model-id>`」「模型对比 · 同方向 B · 任务优先」，故断言要求横幅出现「方向对比 / 模型对比」字样（TC-016b / 017b）。若实现改用等价措辞（如「同模型对比」），属适配层重绑范围。
- **字段必填性**：需求钉死可选 + 向后兼容，缺字段的旧 manifest（含既有冻结基线）不得报错、不得渲染多余标识（TC-001 / TC-015b）；`ux-deliverable-gate` / `ux-mockup-rule-gate` 只读 variants 既有键，本夹具保持旧 variant 键集不变。
- **未读 CTO 设计**：本套件不覆盖实现选型（键名、类型枚举、横幅文案细节、落点元素），只覆盖需求可观测行为。

## 九、上游反馈

无阻塞项。需求验收标准 1–5 与边界条款均可机械或半机械判定；命令面已给三档口径（文档锚 / schema / 渲染）并有 mock 演练兜底。

---

# VERIFY 阶段（时机二）复跑与验收记录

- **任务阶段**：节点 `n23` 由 DESIGN 重入为 `phase=VERIFY`（DEV 节点 `n30` 已 settle，账本 **L39**）；本会话未读 `design/`、未改业务代码。
- **判定**：功能验收通过（**58 断言 / 22 TC 全 PASS，0 fail / 0 skip**、哨兵 8 组全绿），代码质量硬性项 0 违规；**未执行 git 提交**（跨归档共享工作树不可单一 commit，留痕移交集成/结案，见 §十.6）。
- **完成时间**：2026-12-16（UTC）。

## 十.1 基线复跑（零改动快速道）

先行期 17 条 gated 用例**全部自动激活**，无需改断言；首轮 `pass=56 fail=1 skip=0`。

唯一红 **TC-008b** 定性（tips 20261216T094345Z-QA-902e「期望放行门类用例转红先定性取证面缺口」）：

| 项 | 内容 |
|---|---|
| 现象 | `ux_subagent.json:11` 命中「按方向画像」，即 `history[0].reason`（2026-12-07 首次征询的 append-only 审计原文） |
| 定性 | **取证面（夹具维度）缺口，非实现越界**：负向锚的语义是「有效策略定义里不得再保留该规则」，原实现按整份 JSON 文本逐行扫，把审计历史也算作「当前规则」 |
| 依据 | 需求 AC-5.1 只约束 `ux_subagent.json` 规则自述与策略文档；审计历史 append-only（改写历史等于篡改审计），CTO 设计决策 «history 一字不改»，本套件设计报告 §七.3 亦预先授权 VERIFY 期收窄该扫描面 |
| 处置 | **适配层重绑**（`Get-PolicyAnchors`：扫描面收窄为 `mockup-generation.md` 全文 + `ux_subagent.json` 的 `comment` / `rules`），断言语义零改动 |
| 补强（只增不弱） | 新增 **TC-008c**：`history` 仍为结构完好的 append-only 留痕（time/decider/mode 齐备）——证明旧规则靠**废止声明**退场，而非靠**删除审计**假绿。用例库 TC-008 `expected` 同步扩展（archive 增量 `op=modified`） |

## 十.2 复跑结果（DEV 交付后）

```
-Mode full     ：RESULT assert pass=58 fail=0 skip=0  tc=22 sentinel_fail=0   exit 0
-Mode baseline ：RESULT assert pass=15 fail=0 skip=0  tc=5  sentinel_fail=0   exit 0
```

- 哨兵 8 组全绿：BOM×2 / 中文契约字面量 / 渲染探针（对**改动后真实模板**渲染成功并回传元素表）/ 夹具齐全 / 旧 manifest 无对比字段 / 策略机制基线 / 判定器自检 / 横幅三级定位自检 / 新增顶层键识别自检。
- gated 断言全部由 skip 转 PASS（首轮 56 pass + 1 red → 收窄取证面后再补 TC-008c = 58 pass）。

## 十.3 mock 演练复跑（适配层改动后回归）

按本报告 §七.2 纪律「改完适配层必须复跑 mock 演练」：

```
.rdd/tmp/ux-dispatch-rehearsal/mock-delivery.ps1 → RESULT assert pass=58 fail=0 skip=0 tc=22 sentinel_fail=0   exit 0
```

## 十.4 实现审查（独立于 CTO 设计；只读实现代码）

| 验收标准 | 实现核对（DEV n30 变更集） | 判定 |
|---|---|---|
| AC-5.1 默认方向对比同模型 + 旧规则废止 | `mockup-generation.md` 新增「批次对比口径」段（对比类型 × 主变量 × 受控基准 × 触发时机表 + 八条规则），旧「方向画像分配」块被替换并以带废止语一行留痕；各 mode 派遣语义改为双列（方向对比整批复用 1 个 / 模型对比展开多模型）；`ux_subagent.json` `rules.random/pinned/inherit` 与 `comment` 改写，`history` 一字未动 | ✅（TC-006/007/008/008b/008c/009） |
| AC-5.2 按需模型对比同方向 | 按需触发 + 共同方向前置 + 简报逐字一致（仅输出路径不同）+「不额外增加派遣前确认轮次、不默认连跑两批」；模型对比不叠加 skill 对照并向用户一行说明 | ✅（TC-010/011/012） |
| AC-5.3 同批不混用与失败处置 | 单一变量硬约束 + 失败处置链（同模型重试 → 整批切换重出 → 不得静默仅替换单路 → 经用户同意显式标注降级）+ 用户覆写如实标混合批次 | ✅（TC-013/014） |
| AC-5.4 留痕与三处一致 | `manifest.json` 顶层可选 `comparison { type, baseline, note? }`（`variants` 之后、四条 bullet 声明可选/向后兼容/受控基准语义）；模板 `#comparison-banner`（`</header>` 与 `<main>` 之间、`#gallery` 之外、默认 `hidden`）+ `comparisonBannerText` 真值守卫（三取值各自文案、缺失/不可解析/未知取值 → 空串且保持 hidden）；交付面 SKILL/execution 声明 + self-check「对比口径」行；`final-index.json` 不承载该键 | ✅（TC-001/002/015/016/016b/016c/016d/017/017b/017c/018/018b/018c/019/019b/019c） |
| AC-5.5 边界降级与自检 | inherit / 模型不足 2 个 / 运行时受限 → 显式提示引导、不得同模型冒充；单稿与迭代轮豁免；用户显式混用 → 混合批次 | ✅（TC-005/020/020b/020c/021/021b/022） |
| 向后兼容 | 旧 manifest 渲染零残留（卡片照常、无横幅、无 null 泄漏、对照卡不破）；`#gallery` DOM 与冻结基线逐字节一致（DEV E4 组 + 本套件 TC-001 双向护网） | ✅（TC-001/001b/001c/001d、TC-002） |

- **范围**：DEV 变更 8 文件（`rdd-ux/` 6 + `rdd-engine/tests/` 1 + `dsh/presets/` 1），均在需求「影响范围」内；未越界改模型策略机制（`mode` / `pinned` / `managed` / `history` 数据零改动）、未改 `final-index.json` schema。
- **回归**：`ux-mockup-model-attribution` 49/0（零回退）、`node rdd-engine/tests/test-ux-mockup-gallery.mjs` 45/45、`ux-comparison-mode` 32/0、`node scripts/build-dsh-presets.mjs --check` CHECK OK、`npx tsc -p tsconfig.json` exit 0。
- **未读设计**：全程未读 `design/`（含 `design/ux-dispatch-comparison-policy-cto.md`）。

## 十.5 代码质量检查（docs/code-quality.md 量化规则）

| 项 | 结果 |
|---|---|
| 检查范围 | 本次 DEV 变更的**业务代码**：`rdd-ux/templates/mockup-gallery.html`（模板运行时 JS）。排除：5 份 `.md` 规范文档、`ux_subagent.json`（配置数据）、`dsh/presets/*.yml`（`SKILL.md` 单源生成物）、`rdd-engine/tests/test-ux-mockup-gallery.mjs`（测试文件，按 `code-quality-check.md` 范围口径排除出业务代码审查，另以 `js-quality-metrics.mjs` 度量记录） |
| #1 编译/构建 | ✅ `npx tsc -p tsconfig.json` exit 0（模板为纯 HTML，无项目编译面） |
| #2/#3 Lint / TypeCheck | ✅ 项目无 lint 配置，按规则跳过；`node rdd-engine/tests/test-ux-mockup-gallery.mjs` 45/45（模板 JS 可执行性由其桩 DOM 真实执行） |
| #4 函数 ≤50 行 | ✅ 本次新增 `modelIdText` 7 / `derivedModelText` 12 / `modelBadge` 20 / `comparisonBannerText` 11，全部达标；模板最长函数（既有）≤37 |
| #5 嵌套 ≤5 层 | ✅ 最深 2 层 |
| #6 公共逻辑抽取 | ✅ `modelIdText` 被 `derivedModelText` / `modelBadge` 复用（已抽独立函数）；`comparisonBannerText` 单一职责、被 `render()` 单点调用 |
| #7 命名规范 | ✅ camelCase 动词/名词；布尔 `isUnknown`、`control` 语义化；无 a/b/tmp/data 类无意义缩写 |
| #8 新引入循环依赖/跨层访问 | ✅ 无（模板单文件、无新增 import 关系） |
| 主观坏味道（只报告） | ① 模板渲染仍为字符串拼接（既有风格，未在本任务引入新范式）；② **DEV 测试文件** `rdd-engine/tests/test-ux-mockup-gallery.mjs:484 runComparisonBannerGroup` 55 行 > 50（`js-quality-metrics.mjs` violations=1）——属测试文件、按范围口径不计入硬性门，建议后续抽子函数（并入下文移交） |

**结论：业务代码硬性项全通过，无驳回。**

## 十.6 提交门禁：未提交（移交集成/结案）

按 tips 20261207T190605Z-QA-8de3（桥接 run 跨归档未提交工作树）与同 run 既有口径（`n7-verify` 同一处置），本节点**不执行 `git add` / `git commit`**。证据：

- `rdd-ux/SKILL.md`、`references/execution-strategy.md`、`references/self-check.md`、`references/mockup-generation.md`、`templates/mockup-gallery.html`、`rdd-engine/tests/test-ux-mockup-gallery.mjs` 同一文件内交织 **#1 / #2 / #3 / #4 / #5 / #6** 多个任务（含 S1 三条需求 DEV 节点 n14/n15/n16 至今未提交的改动）；
- `dsh/presets/dsh-agent-presets.patch.yml` 由 `SKILL.md` 单源生成（`build-dsh-presets.mjs`），只提 `SKILL.md` 或只提 preset 都会让 `--check` 变红——不可拆分；
- `ux_subagent.json` 虽仅 #5 改动，但 `git add` 为文件粒度，同批其余 7 文件无法按任务切分。

## 十.7 双写与增量

- 功能用例库：`.rdd/tests/ux-dispatch-comparison-policy/cases.json` 22 条（TC-008 `expected` 扩展取证维度；P0 12 / P1 8 / P2 2）。
- 归档增量：`.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates/tests/cases.json` 本功能 22 条（21 `added` + 1 `modified`），合并后全档 148 条 / 7 功能（并行角色条目零丢失，写后校验）。
- 功能清单：`.rdd/tests/index.json` `ux-dispatch-comparison-policy` activeCount=22、lastUpdated=2026-12-16；40 功能条目零丢失（写后校验）。

## 十.8 遗留与移交

| 项 | 归属 | 说明 |
|---|---|---|
| 真实 UX 批次抽样（AC-5.1 同批各稿 model 完全一致 / AC-5.2 各路简报逐字一致 / AC-5.4 交付消息实样） | `[集成验收·S2]` | 需真实 UX 会话样本；机械面已由 `Get-BatchConsistency` 判定器 + 文档锚覆盖，抽样不替代 |
| 统一提交（本功能 8 文件） | `[集成/联调]` / 结案 | 见 §十.6 |
| `rdd-engine/tests/test-ux-mockup-gallery.mjs:484` 55 行函数 | DEV（非阻塞，备忘） | 测试文件、不计入硬性门；建议抽子函数 |
| `ux-scene-sequencing` 套件 TC-010 红（`inGate=` 空，33/1 fail/4 skip） | **非本需求**（#1 套件 × #2 门产物） | 该用例读 `delivery-bridge.ps1` 的排版决策门触发范围文本，与本节点零文件交集（本节点无 `.ps1` 变更）；属 #1 适配层 × #2 实现的对接面，建议规划者指派对口角色在集成期收敛 |
