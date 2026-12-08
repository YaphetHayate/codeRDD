# 测试设计报告 — 派遣简报升级：简报前设计思考 + 工艺规则注入 + 留痕

- **归档**：`2026-12-07-ux-design-skill-injection`（任务 #2，goal-tree 节点 `n7`）
- **需求**：`requirements/dispatch-brief-upgrade.md`（验收 1–7 + 边界与异常）；整体判据 `requirements/overview.md#整体验收判据`（判据 1 / 4）
- **角色/时机**：QA · **时机一（DESIGN 段测试先行）**——本会话不执行代码质量检查、不提交、不等待实现落地
- **功能归属**：新建功能 `ux-dispatch-brief`（跨功能：`ux-skill-policy` —— 规则分层真相源与三态策略由 #1 提供，本任务只读消费）
- **产物**：`.rdd/tests/ux-dispatch-brief/`（`ux-dispatch-brief-qa-verify.ps1` + `brief-adapter.ps1` + `cases.json` + `fixtures/`）、`.rdd/tests/index.json`、归档 `tests/cases.json`
- **只读输入**：`requirements/`、`rdd-ux/references/mockup-generation.md`、`rdd-ux/SKILL.md`、`rdd-ux/templates/mockup-gallery.html`、`rdd-ux/references/design-skills/*`（#1 交付）、`plan.json`。**未读 `design/`**（CTO 设计文档对本任务并行创作中，读它会污染测试独立性）

---

## 1. 测试要素提取

| 来源 | 要素 | 数量 |
|---|---|---|
| 验收 1 | 「设计决策」段（布局/焦点/品牌调性各≥1）+「工艺规则」段（逐条可追溯 #1 分层真相源） | 3 组 |
| 验收 2 | 简报不含与方向主变量冲突的美学立场；冲突判定依据真相源（禁运行时临判） | 2 组 |
| 验收 3 | 三路方向稿主变量仍可辨差异（不收敛成同一种「得体极简」） | 1 组（见 §7 限制） |
| 验收 4 | manifest / final-index 每条含 skill 留痕；off 态空/省略；旧 schema 消费方不报错 | 3 组 |
| 验收 5 | 单稿与迭代轮同样走升级后简报 | 2 组 |
| 验收 6 | on 态单轮 token 增幅 ≤ 阈值（提议 50%，CTO 可修订但须给测量方法） | 2 组 |
| 验收 7 | off 态简报格式与现状逐字一致 | 1 组 |
| 边界与异常 | apple-design 美学层仅按需挂载；重 skill 不进快速环（#1 预算侧） | 2 组 |

共 **21 条 TC**（P0 11 / P1 10），无孤立用例。其中 2 条为 VERIFY 期按交付实现补强（TC-060/065，见 §9）。

---

## 2. 覆盖矩阵（验收标准 → 用例）

| 验收 | 用例 | 覆盖状态 |
|---|---|---|
| AC-2.1 两段齐全且可追溯 | TC-010（设计决策三要素）、TC-015（工艺规则 ID+text 逐字一致）、TC-060（显式 none 守卫）、TC-065（零规则 fail-loud） | ✅ 正向 + 反向（TC-007 缺段时 skip 而非假绿） |
| AC-2.2 无冲突美学立场 / 真相源判定 | TC-006（分层合法性 + craft 层无禁令）、TC-009（让位声明 + 方向 C 反例）、TC-020（注入集合无 /A- 编号、aestheticRules 空）、TC-025（apple-design 按需） | ✅ 正向 + 反向 |
| AC-2.3 三路差异化保持 | TC-005（三方案主变量互异）、TC-030（工艺段逐字一致 + 主变量互异） | ⚠️ 机械代理锚（用户目测项见 §7） |
| AC-2.4 留痕字段 + 向后兼容 | TC-002 / TC-003（两处 schema 基线键只增不减）、TC-004（gallery 消费面）、TC-035 / TC-040（留痕可选 + 值语义）、TC-045（旧 schema 可解析、非必填） | ✅ 正向 + 反向 + 边界 |
| AC-2.5 单稿与迭代轮同样生效 | TC-007（锚点存在）、TC-050（两处流程引用升级段） | ✅ 正向 + 边界 |
| AC-2.6 成本 ≤ 阈值且可测量 | TC-008（craft∧inject ≤25 条/≤2000 字符，Layers totals）、TC-055（测量方法 + 阈值声明；有 composer 时实测增幅比） | ✅ 边界 |
| AC-2.7 off 态简报逐字一致 | TC-001（基线 16 行按序保留 + 升级段 on-only 标注门） | ✅ 边界（零残留护网） |

反向核查：`acceptance` 为空的用例 0 条；AC-2.1–2.7 每条至少 1 条用例（套件 S5 哨兵机械校验）。

---

## 3. 测试层级与「测试先行形态」约束

被交付物是**文档驱动的生成链路**（UX 按 `mockup-generation.md` 构造简报、按模板派发子代理），不是可独立执行的业务函数。因此用例分三层，逐层降级、绝不预设 CTO 未裁定的形态：

| 层 | 面 | 现在可运行 | 形态变化时 |
|---|---|---|---|
| A 静态护网（9 条） | 冻结基线 + 现状 schema + gallery 模板 + #1 真相源 + Layers CLI | ✅ 是 | 不随实现变化；被改坏即转红 |
| B 简报契约锚（实现缺席时 skip） | 「方案简报」围栏块是否含两段、variance 声明、留痕键与「可选」标注、单稿/迭代引用 | ⏳ 交付后自动激活 | 只认「子代理实际收到的模板」，不认旁白段落（#1 已描述过 Layers 消费，若只看全文会把「已声明」误判为「已落地」——故 gating 一律锚在围栏块/schema 块内） |
| C composer 实测（可选实现面） | 若 DEV 交付 brief composer CLI，按契约实测简报内容、三路共享常量、留痕值、增幅比 | ⏳ 交付后自动激活 | 只在 `brief-adapter.ps1#Invoke-BriefCompose` 内部映射，用例断言不变 |

形态纪律（对应本角色 `qa-workflow.md#测试先行形态`）：
- 实现缺席 → `SKIP` 并记录原因，退出码仍为 0（不制造假红）；同一命令在实现落地后复跑即自动激活。
- 静态护网永不被 skip：它们证明「改造没有破坏 off 态与旧 schema 消费方」——这是 R12 零残留的回归底线。
- 哨兵自检先行（8 条）：BOM 完好、中文关键契约字面量未乱码、简报模板可定位、夹具齐全、`cases.json` 结构与 AC 覆盖矩阵——先证明探针本身可信，再看业务断言。

---

## 4. 用例清单

| TC | 优先级 | 类型 | 标题 | gating / 现在可运行 |
|---|---|---|---|---|
| TC-001 | P0 | boundary | off 态简报基线按序保留 + 升级段 on-only 标注门 | ✅ 现在 |
| TC-002 | P0 | boundary | manifest variants 基线键集只增不减 | ✅ 现在 |
| TC-003 | P0 | boundary | final-index mockups 基线键集只增不减 | ✅ 现在 |
| TC-004 | P0 | negative | gallery 消费面不因留痕字段失明（仅 `v && v.src`） | ✅ 现在 |
| TC-005 | P1 | positive | 三方案主变量互异（差异化代理锚） | ✅ 现在 |
| TC-006 | P1 | positive | 分层真相源合法 + craft 层无渐变/禁色立场 | ✅ 现在 |
| TC-007 | P1 | boundary | 单稿/迭代锚点存在 | ✅ 现在 |
| TC-008 | P0 | boundary | craft∧inject 注入预算 ≤25 条/≤2000 字符 | ✅ 现在 |
| TC-009 | P1 | positive | 美学让位声明 + 方向 C 冲突反例 | ✅ 现在 |
| TC-010 | P0 | positive | 「设计决策」三要素各≥1 且非占位 | ⏳ 简报块两段 / composer |
| TC-015 | P0 | positive | 「工艺规则」逐条 ID+text 与真相源逐字一致 | ⏳ 同上 |
| TC-020 | P0 | negative | 工艺段不含美学层规则（/A- 不入、aestheticRules 空） | ⏳ 同上 |
| TC-025 | P1 | boundary | apple-design 美学立场仅按需挂载 | ⏳ 同上 |
| TC-030 | P0 | positive | 三路工艺段逐字一致 + 主变量互异 | ⏳ 同上 |
| TC-035 | P0 | positive | manifest 留痕可选 + 值=生效 during_generation skill | ⏳ 留痕键 |
| TC-040 | P0 | positive | final-index 留痕可选 + 与 manifest 同源同值 | ⏳ 留痕键 |
| TC-045 | P1 | boundary | 旧 schema（无留痕）可解析、非必填 | ⏳ 留痕键 |
| TC-050 | P1 | positive | 单稿/迭代轮引用升级后简报 | ⏳ 简报段 |
| TC-055 | P1 | boundary | token 增幅测量方法 + 阈值声明，按声明口径实测 | ⏳ 成本口径 / composer |
| TC-060 | P1 | boundary | 显式 `during_generation=none` 守卫：段省略 / 不触发零规则 fail-loud / 留痕空串 | ⏳ 简报段（VERIFY 补强） |
| TC-065 | P1 | negative | 零规则 fail-loud：非 none 且 craft∧inject 为空 → 中止派遣 | ⏳ 简报段（VERIFY 补强） |

---

## 5. 适配层绑定契约（交给 VERIFY 期 QA）

测试代码与实现只经 `.rdd/tests/ux-dispatch-brief/brief-adapter.ps1` 耦合。VERIFY 期若实现形态与假设不同，**只改适配层、不改断言**：

| 位置 | 约定 |
|---|---|
| `Get-BriefBlock` | 定锚「含 `## 方案简报` 的围栏块」——即 dispatch 模板原文 |
| `Get-ManifestVariantKeys` / `Get-FinalIndexMockupKeys` | 从文档 `json` 围栏解析首个记录键集（不预设键名） |
| `Get-TruthSourceRecords` / `Invoke-LayersCli` | 首选 `ux-skill-policy.cmd -Command Layers -Root <repo> -Json`；CLI 缺席时回落 `rdd-ux/references/design-skills/<skill>.json` |
| `Find-BriefComposer` / `Invoke-BriefCompose` | 候选：`$env:RDD_UX_BRIEF_COMPOSER` → `rdd-engine/scripts/ux-{dispatch-brief,brief-compose,brief}(.cmd/.ps1)` → `rdd-ux/scripts/ux-brief.cmd`。Compose 契约见适配层头部注释（`-Compose -Mode -Direction [-Skill] [-SignalSkill] -Json` → `sections.designDecisions/craftRules/aestheticRules` + `budget`） |
| `Get-BriefContractAnchors` | gating 判定：两段/留痕键/可选标注/单稿与迭代引用/成本口径 |
| 冻结夹具 | `fixtures/brief-off-baseline.md`（16 行）、`manifest-variant-baseline-keys.json`（7 键）、`final-index-mockup-baseline-keys.json`（6 键）、`old-*-no-trace.json`（向后兼容） |

---

## 6. 运行与证据

```powershell
# 静态护网 + 哨兵（应全绿，任何时刻都可跑）
powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-dispatch-brief/ux-dispatch-brief-qa-verify.ps1 -Mode baseline
# 全量（实现落地后：期望 19 TC 全绿 0 skip）
powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-dispatch-brief/ux-dispatch-brief-qa-verify.ps1 -Mode full
```

本会话实测（真仓，交付前）：

| 命令 | 结果 |
|---|---|
| `-Mode baseline` | 15 断言 PASS / 0 FAIL / 0 skip；哨兵 8/8 OK |
| `-Mode full` | 15 断言 PASS / 0 FAIL / **10 skip**（全部为「待 DEV 交付」的 B/C 层用例）；哨兵 8/8 OK |

> 交付后 VERIFY 复跑结果（21 TC / 39 断言全绿 0 skip）见 §9。

**变异验证（临时隔离副本，真仓文档零改动）**：

| 场景 | 期望 | 实测 |
|---|---|---|
| 模拟实现落地（简报块补齐两段 + on-only 标注 + 两处 schema 加可选 `skill` 键 + 单稿/迭代引用升级段 + token 成本口径声明） | 19 TC 全绿、0 skip | 33 断言 PASS / 0 FAIL / 0 skip ✅ |
| 变异 1：去掉 on-only 标注、工艺段混入「美学立场：禁渐变」 | TC-001b、TC-020b 转红 | ✅ 转红 |
| 变异 2：留痕字段改「必填」 | TC-035、TC-040、TC-045b 转红 | ✅ 转红 |
| 变异 3：删除迭代轮升级声明 | TC-050b 转红 | ✅ 转红 |

> 变异验证的意义：证明 10 条 gated 用例并非「永远 skip 的死锚」——实现落地即激活，违约即转红。

---

## 7. 已知边界与限制（不做过度断言的地方）

1. **AC-2.3 的「用户在对比页能区分 A/B/C」是需求审视判定项**：`plan.json` 风险 P3 已登记为 `tree_adjudicated`（用户确认放行），自动化只覆盖机械代理锚（三方案主变量互异、工艺段三路逐字一致），用户目测项由 S2 集成验收判据 4 覆盖。本套件不为该项伪造通过信号。
2. **AC-2.6 的 token 口径以 CTO 声明方法为准**：QA 不自行设定字符代理阈值（简报基线仅 412 字符，craft 层 732 字符，字符比不能代表 token 实测口径）。TC-055 只断言「方法与阈值有声明且可机械执行」；有 composer 时按实现声明的 `budget` 实测。阈值可按实测修订，但修订必须留下测量方法（验收 6 明文允许）。
3. **off 态「逐字一致」由简报模板基线代理**：文档驱动链路无法在 CI 里跑真实 LLM 派遣，故以「dispatch 模板基线行按序保留 + 升级段 on-only 标注」为可机械复核的充分代理；真实 off 态整轮一致性在 S1 集成验收已用 SHA256 基线验证，本任务只需保证不破坏该基线。
4. **composer 缺席时的灰度**：B 层用例降级为「文档契约锚」（模板/流程声明两段与留痕语义），C 层 skip。若实现形态是纯文档改造，VERIFY 期应把 B 层视为有效证据并在报告中注明；若 CTO 决定交付 composer，只需在适配层重绑。
5. **未覆盖（本任务范围外）**：#3 对照模式的路数与成对标注、#4 规则门对注入规则的硬/软映射——分别由 n9/n10、n12/n13 的套件覆盖；本套件只保证 #2 定义的留痕字段与简报形态可被它们消费。

---

## 8. 本会话改动清单

| 文件 | 说明 |
|---|---|
| `.rdd/tests/ux-dispatch-brief/ux-dispatch-brief-qa-verify.ps1` | 19 TC + 8 哨兵探针（新增） |
| `.rdd/tests/ux-dispatch-brief/brief-adapter.ps1` | 适配层：简报块/schema/真相源/gating/composer 契约（新增） |
| `.rdd/tests/ux-dispatch-brief/cases.json` | 功能级用例规约 19 条（新增） |
| `.rdd/tests/ux-dispatch-brief/fixtures/*` | 5 份冻结基线/旧 schema 夹具（新增） |
| `.rdd/tests/ux-dispatch-brief/test-design-report.md` | 本报告（新增） |
| `.rdd/tests/index.json` | 追加 `ux-dispatch-brief` 功能条目（activeCount 19） |
| `.rdd/changes/archive/2026-12-07-ux-design-skill-injection/tests/cases.json` | 追加本任务 19 条增量（`op=added`），保留 #1 的 29 条 |

> 未触碰 `requirements/`、`design/`、任何业务代码或模板（QA 红线）。

VERIFY 增量（2026-12-08，节点 n7 二次唤醒）：套件 `+2 TC`（TC-060 显式 none 守卫 / TC-065 零规则 fail-loud，只增不弱）；`cases.json` 21 条；`.rdd/tests/index.json` activeCount 19→21；归档增量 `+2`（与 #1/#4 的 70 条合并保留）；本报告追加 §9。

---

## 9. 验证模式复跑记录（时机二 · VERIFY，2026-12-08）

### 9.1 进入判定与上游状态

- 节点 `n7` 由 `done` 重置为 `claimed`（ledger `L21`，`stage re-entry: QA`），任务 `phase=VERIFY`；上游：CTO `n6` 设计 settle（含用户裁定 D20 token 口径），DEV `n18` 交付（`L18` 报告 → `L19` 因 quality_scan/citations 自洽性被规划者 reclaim → `L20` 原地重做 done）。
- 交付形态：**纯文档契约**（`rdd-ux/references/mockup-generation.md`、`rdd-ux/SKILL.md` + 再生成的 `dsh/presets/dsh-agent-presets.patch.yml`），零新增脚本、零 `.ps1` 改动；执行器模板 / dsh 派遣通道 / gallery 模板 / #1 规则记录均零改动（与架构约定「#2 不改通道脚本」一致）。

### 9.2 套件复跑（同命令、用例主体零改动）

| 命令 | 结果 |
|---|---|
| `ux-dispatch-brief-qa-verify.ps1 -Mode full` | **21 TC / 39 断言 PASS，0 FAIL，0 SKIP**；哨兵 8/8；exit 0 |
| `ux-dispatch-brief-qa-verify.ps1 -Mode baseline` | 9 TC / 15 断言 PASS，0 FAIL；哨兵 8/8 |
| `ux-skill-policy-qa-verify.ps1 -Mode full`（#1 回归） | `total=38 passed=38 failed=0 skipped=0`，GREEN |
| `ux-mockup-gate-qa-verify.ps1 -Mode full`（#4 回归） | `1 passed / 19 skipped / 0 failed`（19 skip 为 #4 待交付面，无新增红） |
| `node scripts/build-dsh-presets.mjs --check` | CHECK OK（SKILL.md 变更后生成物无漂移） |

### 9.3 独立对抗核验（不依赖套件锚点，直接查交付文档）

| 核验项 | 结果 |
|---|---|
| 方案简报围栏块 vs 冻结基线（16 行） | 基线 **missing=0**；块内仅 **+14 行纯增**（两段标题/三要素/依据/来源行/两条示例/空行），无改写、无删除 |
| 两段 off 语义 | 「设计决策」「工艺规则」标题均含「on 态专用；off 态整段省略，不保留标题」 |
| 设计决策三要素 | 布局 / 焦点 / 品牌调性 各 ≥1 条 + 依据行（think 行 ID + 方向定义库），每条 ≤120 字符 |
| 工艺规则注入 | 明确「仅 layer=craft 且 usage 含 inject」「[ID] text 逐条原样、不改写、不增删、不排序」「三路共享常量、逐字一致」「来源行含 ruleset_version@pinned_ref」 |
| 美学层边界 | 仅 `effective.source ∈ {style-signal:<id>, user-override}` 时内联，位置=设计决策「依据」行尾立场行，**不进工艺规则段**；默认 skill 美学层不进简报 |
| 边界语义 | 显式 `none` 守卫（段省略、不触发 fail-loud、留痕空串）+ 零规则 fail-loud（`totals.rules==0` 且非 none → 中止派遣、不派子代理） |
| 留痕契约 | manifest variants / final-index mockups 各含可选 `skill{during_generation,pre_brief,rulesets,source}`；off 省略整键（不写 null/空对象）；`rulesets` 为 `版本@钉住`；`source` 含 #3 `control` 预留 |
| AC-2.5 单稿/迭代 | L67 单稿句 + L333 迭代 bullet 均显式引用升级后简报（设计决策只改反馈部分、工艺段逐字不变） |
| AC-2.6 成本口径 | ≤50%（整调用、非对照、S2 实测一次）+ 每路注入 ≤1800 / 工艺 ≤1300 / 决策 ≤500 + 测量方法（Layers.totals.chars + ID 行开销）+ 重做计入 + 对照不计入 + 修订须同步声明 |
| 注入量精算 | `Layers frontend-design craft∧inject` = 9 条 / 文本 732 字符；含 `[ID] ` 前缀合计约 **957** 字符 ≤1300 ✅ |
| 文档一致性/质量 | 两份文档纯 LF（CRLF=0）、无尾随空白、无 BOM、无 mojibake；所有 `json` 围栏可解析（套件 S3 + 解析器）；SKILL.md Stage 1 新增两行与预设生成物 L743-L744 一致 |

### 9.4 代码质量检查（验证模式）

- 本次 DEV 变更集为 `*.md` + 再生成的 `*.yml`，**零 `.ps1` / 零业务代码**——`docs/code-quality.md` 的量化硬项（函数 ≤50 行 / 嵌套 ≤5 层 / 命名 / 循环依赖）无适用对象（`dev-quality-prescan-gate` 的 skip 形态成立）。
- 替代检查按文档面执行：Markdown 结构完整性、JSON schema 围栏可解析、EOL/尾部空白、`.md` 与 #1 `README.md` 契约一致性、`build-dsh-presets --check` 幂等——全通过；未发现需要驳回的硬性项。
- QA 侧本轮改动（套件 +2 TC）经 `code-metrics scan` 复核：违规 0、exit 0。

### 9.5 提交门禁（未执行，留痕移交）

- **功能 + 质量双通过**，但**未执行 git commit**：`rdd-ux/references/mockup-generation.md` 与 `rdd-ux/SKILL.md` 的工作树同时含有**另一在途归档的 v2 基底协议重写**（diff 内可见 `visual-base` / `基底协议` / `visual-asset-management` / `交付即链接` 标记），`dsh/presets/dsh-agent-presets.patch.yml` 为该混合 SKILL.md 的再生成物 → 整文件 add 会夹带无关变更，hunk 级拆分无法保证再生成物一致。
- 依 tips `20261207T190605Z-QA-8de3`（跨归档未提交工作树不整文件 add）与前序节点（n4 §8 / n16 §6）同一裁定：**提交范围移交集成/结案或用户裁定**。可独立成组的最小集合为 `rdd-ux/references/design-skills/` + `.rdd/tests/ux-dispatch-brief/` + `.rdd/tests/index.json` 的 #2 相关 diff（index.json 亦被他归档条目混合）。

### 9.6 残余与交接（S2 集成验收 / 用户动作）

1. **真实派遣面**：off 态实际派遣简报 diff=0（UX 省略两段的动作）、on 态整次子代理调用 token 相对幅 ≤50%——设计已给测量方法，需真实 fork-join 在 S2 实测一次（本节点机械面以模板基线 + on-only 标注 + 注入量精算为充分代理）。
2. **UX 抄录保真**：LLM 按契约拼简报是否逐字（[ID] text 不裁剪）属运行时行为，S2 以 `Layers` 输出逐条比对。
3. **AC-2.3**（用户对比页目测区分 A/B/C）依 `plan.json` 风险 P3 仍为用户目测项（S2 判据 4）。
4. **AC-2.6 修订权**：阈值/预算常量修订需同步改文档声明行，套件 TC-055 会重新校验声明存在性。
5. **用户动作**：`rdd-ux` preset 需重部署后 dsh 会话才读到新增两行（未部署时 on 态行为等于 off，属安全侧失败）。
6. **非阻塞观察**：① 交付文档交叉引用 `design/mockup-rule-gate-cto.md` 决策 #7（#4 交接面），长期建议将结论固化进 `references/design-skills/README.md` 或 #4 交付后收敛；② 工作树中 `rdd-ux/SKILL.md` 去除了 HEAD 原有 BOM（他归档重写副产物，Markdown 语义无影响，提交时知悉）；③ DEV 报告「含 ID 约 1100 字符」为粗估，精算约 957，仍 ≤1300 预算，不构成偏差；④ 两段之间的空行在 off 态是否逐字省略未在模板层逐字规定，由 S2 实际 diff 兜底。