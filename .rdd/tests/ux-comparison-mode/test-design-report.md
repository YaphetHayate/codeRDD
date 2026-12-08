# 测试设计报告 — 对照模式：带 / 不带 skill 并排验证

- **归档**：`2026-12-07-ux-design-skill-injection`（任务 #3，goal-tree 节点 `n10`）
- **需求**：`requirements/skill-comparison-mode.md`（验收 1–6 + 边界与异常）；整体判据 `requirements/overview.md#整体验收判据`（判据 2 + 判据 1 的 off 零残留回归面）；plan `S3` 验收切片
- **角色/时机**：QA · **时机一（DESIGN 段测试先行）**——本会话不执行代码质量检查、不 git 提交、不等待实现落地（完成协议见 rdd-qa「完成前置硬检查 · 测试先行完成」）
- **功能归属**：新建功能 `ux-comparison-mode`（跨功能：`ux-skill-policy` 提供三态策略/开关通道、`ux-dispatch-brief` 提供简报与留痕契约）
- **产物**：`.rdd/tests/ux-comparison-mode/`（`ux-comparison-mode-qa-verify.ps1` + `comparison-adapter.ps1` + `cases.json` + `fixtures/`）、`.rdd/tests/index.json`、归档 `tests/cases.json`
- **只读输入**：`requirements/`、`rdd-ux/references/mockup-generation.md`、`rdd-ux/SKILL.md`、`rdd-ux/templates/mockup-gallery.html`、`rdd-ux/ux_subagent.json`、`rdd-ux/references/design-skills/*`（#1/#2 已交付）、`plan.json`、既有 QA 套件。**未读 `design/`**（CTO `n9` 设计并行走，读它会污染测试独立性）

---

## 1. 测试要素提取

| 来源 | 要素 | 数量 |
|---|---|---|
| 验收 1 | 额外 1 路对照稿；与指定方向（默认 A、可配）同简报同模型；仅不注入两段 | 4 组 |
| 验收 2 | manifest 成对标注；对比页并排 / 同卡片切换 | 2 组 |
| 验收 3 | 共享参数（逐字文案 / 数据 / 基底 / Token）逐字一致，差异仅来自 skill 注入 | 2 组 |
| 验收 4 | 对照独立开关；关闭时不多派 fork、无额外成本 | 2 组 |
| 验收 5 | off 态对照不可用：自动隐含 on 或拒绝并提示，不报错 | 2 组 |
| 验收 6 | 对照稿留痕「对照 · 无 skill」，与带 skill 稿区分 | 2 组 |
| 边界与异常 | 不进入定稿候选 / 执行器第四名或复用 / 对照成本不计入 #2 口径 / 执行器纯执行体 | 4 组 |

共 **16 条 TC**（P0 8 / P1 8），无孤立用例。验收 1–6 每条至少 1 正向 + 1 反向/边界。

---

## 2. 覆盖矩阵（验收标准 → 用例）

| 验收 | 用例 | 覆盖状态 |
|---|---|---|
| AC-3.1 额外 1 路对照 + 同简报同模型 + 仅剥两段 | TC-010（路数 + 配对方向默认 A/可配）、TC-011（仅剥两段契约 + composer 实测）、TC-012（模型分配相同）、TC-019（两段整段省略） | ✅ 正向 + 边界 |
| AC-3.2 manifest 成对标注 + 对比页并排 | TC-013（pair 标注 + gallery 配对/同卡片） | ✅ 正向 |
| AC-3.3 共享参数逐字一致 | TC-003（基线原则）、TC-014（对照对逐字一致） | ✅ 正向 + 边界 |
| AC-3.4 独立开关 / 关闭零成本 | TC-001（off 默认零残留，含 001b 开启条件门）、TC-016（开关 + off 不派 + 默认关） | ✅ 边界 + 反向 |
| AC-3.5 off 态互斥且不报错 | TC-017（文档互斥声明 + 隔离根 Resolve exit 0 + extensions 透出） | ✅ 边界 |
| AC-3.6 留痕「对照 · 无 skill」 | TC-002（control 预留 + 文案 + gallery 真值守卫）、TC-018（对照段留痕 + 徽标文案） | ✅ 正向 |
| AC-3.7 边界与异常 | TC-004（成本口径分离）、TC-005（执行器纯执行体）、TC-015（不进定稿候选）、TC-020（执行器方案 + 三名不破坏） | ✅ 边界 |

反向核查：`acceptance` 为空的用例 0 条；AC-3.1–3.7 每条至少 1 条用例（套件 S5 哨兵机械校验）。

---

## 3. 测试层级与「测试先行形态」约束

被交付物是**文档驱动的生成链路**（UX 按 `mockup-generation.md` 拼简报、按 `ux_subagent.json` 派遣、按模板出对比页），不是可独立执行的业务函数。用例分三层、逐层降级，绝不预设 CTO 未裁定的形态：

| 层 | 面 | 现在可运行 | 形态变化时 |
|---|---|---|---|
| A 静态护网（6 条） | off/默认态零残留（2-3 路 + 三名执行器）、留痕 control 预留与文案、共享参数原则、成本口径、执行器纯执行体 | ✅ 是 | 不随实现变化；被改坏即转红 |
| B 交付面契约锚（10 条，实现缺席时 skip） | 对照流程段：额外路 / 配对方向 / 模型分配 / pair 标注 / 共享参数 / 定稿候选排除 / 开关 / 互斥 / control 留痕 / 执行器方案 | ⏳ 交付后自动激活 | 只认「对照模式交付物」（独立小节 / pair 键 / 机读开关 / 结构性声明），#2 交接面留下的两段与成本句不足以激活 |
| C 机读实测（可选实现面） | `ux-skill-policy Resolve`（隔离根 off+对照开 → exit 0 / extensions 透出）；可选 brief composer `-Comparison` | ⏳ 交付后自动激活 | 只改适配层内部映射，不改断言 |

形态纪律（rdd-qa `qa-workflow.md#测试先行形态`）：
- 实现缺席 → `SKIP` 并记录原因，退出码仍为 0（不制造假红）；同一命令实现落地后复跑自动激活。
- 静态护网永不被 skip：它们证明「对照模式没有破坏 off 态基线、留痕契约与 #2 成本口径」——R12 零残留的回归底线。
- 哨兵自检先行（9 条）：BOM、中文关键契约字面量、文档可读、冻结夹具、执行器三名与方向主变量、`cases.json` 结构与 AC 覆盖、读侧 CLI 可定位——先证明探针可信，再看业务断言。
- **交付门防误激活**：`flowCountDeclared` 需至少一个 #3 结构性交付物（独立小节 / pair 键 / 机读开关 / 定稿候选排除 / 模型分配 / 共享参数 / 执行器方案 / 额外路声明）；#2 已有的「对照路多出的 +1 路不计入验收 6」不计为交付（已纳入变异自检）。

---

## 4. 用例清单

| TC | 优先级 | 类型 | 标题 | gating / 现在可运行 |
|---|---|---|---|---|
| TC-001 | P0 | boundary | off/默认态零残留：2-3 路 + 三名纯执行体（+001b 开启条件门） | ✅ 现在 |
| TC-002 | P0 | positive | 留痕 control 预留 + 「对照 · 无 skill」文案 + gallery 真值守卫 | ✅ 现在 |
| TC-003 | P1 | positive | 共享参数逐字一致原则 + 三方案主变量互异 | ✅ 现在 |
| TC-004 | P1 | boundary | 对照成本不计入 #2 非对照 token 口径 | ✅ 现在 |
| TC-005 | P1 | boundary | 执行器纯执行体（不持有方向定义） | ✅ 现在 |
| TC-011 | P0 | boundary | 对照稿简报仅剥去两段（含 composer 实测分支） | ✅ 现在（契约） |
| TC-010 | P0 | positive | 额外 1 路对照 + 配对方向默认 A/可配 | ⏳ 对照流程段 |
| TC-012 | P0 | positive | 对照与配对模型分配相同 | ⏳ 对照流程段 |
| TC-013 | P0 | positive | manifest pair 标注 + 对比页成对呈现 | ⏳ pair 键 / gallery |
| TC-014 | P0 | boundary | 共享参数逐字一致（对照对） | ⏳ 对照流程段 |
| TC-015 | P0 | negative | 对照稿不进入定稿候选 | ⏳ 对照流程段 |
| TC-016 | P1 | positive | 独立开关 + off 零额外派遣 + 默认关 | ⏳ 机读开关 |
| TC-017 | P1 | boundary | off 态开对照：互斥且不报错（机读 exit 0） | ⏳ 开关 / 隔离根 |
| TC-018 | P0 | positive | 对照留痕「对照 · 无 skill」+ 徽标文案 | ⏳ 对照流程段 |
| TC-019 | P1 | boundary | 两段整段省略（不保留标题） | ⏳ 对照流程段 |
| TC-020 | P1 | boundary | 执行器第四名或复用 + a/b/c 不破坏 | ⏳ 对照流程段 |

---

## 5. 适配层绑定契约（交给 VERIFY 期 QA）

测试代码与实现只经 `.rdd/tests/ux-comparison-mode/comparison-adapter.ps1` 耦合。VERIFY 期若实现形态与假设不同，**只改适配层、不改断言**：

| 位置 | 约定 |
|---|---|
| `Get-ComparisonSectionText` | 优先「含『对照』的独立小节」；未交付时退化为「对照」行 ±4 行窗口 |
| `Get-ComparisonAnchors` | 交付门 `flowCountDeclared`（结构性交付物任一）；各验收标志（pair / 模型 / 共享参数 / 定稿排除 / control / 互斥 / 执行器） |
| `Get-ComparisonSwitch` | 机读开关候选：`policy.example.json` 顶层 → `ux_subagent.json` 顶层 → README / 文档 JSON 围栏顶层 → 散文声明（须同句「对照 + 开关」）；键名匹配 `compar\|对照\|pair`，值形 bool / `{enabled}` / on-off 字符串 |
| `Invoke-PolicyResolve` / `New-PolicyIsolationRoot` | 开关位于 policy.json 时：临时根写 `mode=off` + 开关开 → 校验 exit 0 与 `extensions` 透出；其余落位降级为文档契约锚 |
| `Invoke-ComparisonCompose` | 候选：`$env:RDD_UX_BRIEF_COMPOSER` → `rdd-engine/scripts/ux-{dispatch-brief,brief-compose,brief}(.cmd/.ps1)` → `rdd-ux/scripts/ux-brief.cmd`；契约 `-Compose -Mode on -Direction <a|b|c> -Comparison -Json` → `comparison/pair/mainVariable/sections`；缺席时降级 |
| 冻结夹具 | `fixtures/fork-off-baseline.json`（2-3 路 / 三方向主变量 / 三名执行器 / 共享参数关键词 / 默认配对 A） |

**VERIFY 期只需重绑、不需重写**：若对照开关落在 `ux_subagent.json` 或新配置文件，改 `Get-ComparisonSwitch` 的候选源；若 pair 字段名为 `counterpart` / `comparison_of` 等，适配层正则已按 `pair|compar` 覆盖（必要时补一个别名）。

---

## 6. 运行与证据

```powershell
# 静态护网 + 哨兵（应全绿，任何时刻都可跑）
powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-comparison-mode/ux-comparison-mode-qa-verify.ps1 -Mode baseline
# 全量（实现落地后：期望 16 TC 全绿 0 skip）
powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-comparison-mode/ux-comparison-mode-qa-verify.ps1 -Mode full
```

本会话实测（真仓，交付前）：

| 命令 | 结果 |
|---|---|
| `-Mode baseline` | **7 断言 PASS / 0 FAIL / 0 skip**；哨兵 9/9 OK；exit 0 |
| `-Mode full` | **7 断言 PASS / 0 FAIL / 10 skip**（全部为「待 DEV 交付」的 B/C 层用例）；哨兵 9/9 OK；exit 0 |

**隔离副本变异验证（真仓零改动）**：

| 场景 | 期望 | 实测 |
|---|---|---|
| 模拟 #3 交付落地（对照小节 + policy `comparison` 开关 + manifest `pair` 键 + gallery 配对/徽标） | 16 TC 全绿、0 skip | **27 断言 PASS / 0 FAIL / 0 skip** ✅ |
| 变异：删模型分配 / 共享参数 / 定稿候选 / 关闭零成本 / off 互斥 / 执行器方案句，开关默认改 true，删 gallery「对照 · 无 skill」文案 | 对应用例转红 | **11 FAIL**（TC-010b/012/014/015/016b/016c/017/018/018b/019/020）✅ |

> 变异验证的意义：证明 10 条 gated 用例不是「永远 skip 的死锚」——实现落地即激活，违约即转红；且 #2 交接面已有的「+1 路不计入成本」句不会被误判为 #3 交付。

---

## 7. 已知边界与限制（不做过度断言的地方）

1. **文档驱动链路的运行时保真**：套件以文档/schema/开关/CLI 为机械锚，不跑真实 LLM fork-join。「UX 按契约实际拼出对照稿」属运行时行为，由 S3 集成验收/用户真实跑一轮兜底（本节点不伪造该信号）。
2. **对比页视觉成对**：TC-013b 只校验模板配对标记/文档呈现声明（并排或同卡片切换）；真实浏览器视觉并排属用户面，如 S3 需要可加浏览器探针（受 tip `0dc5` 约束：须在 full-access/宿主终端跑）。
3. **模型分配「完全相同」**：以文档/编排契约声明为锚；dsh `workflow agent()` 的 provider/model 对未在本节点实际执行。
4. **开关落位由 CTO 定**：适配层对 policy / ux_subagent / 文档 JSON 围栏三种落位都接受；TC-017 的机读实测仅在开关位于 `policy.json` 时执行（其余降级文档锚）。
5. **off 互斥的实现自由度**：需求允许「自动隐含 on」或「拒绝并提示」两种实现；TC-017 只断言不报错 + 有明确声明，不强制二选一。
6. **CTO 设计未落盘**：`design/skill-comparison-mode-cto.md` 当前不存在（`n9` 并行走），本套件因此只基于需求与已交付契约设计；VERIFY 期若设计引入新形态，按 §5 重绑适配层。
7. **未覆盖（本任务范围外）**：#2 简报两段内容正确性、#4 规则门对对照稿的处置（对照稿无 skill 约束时的门行为）——前者由 `ux-dispatch-brief` 覆盖；后者属 #4 契约（本次未要求对照稿过门），若 S3 需要再补。

---

## 8. 本会话改动清单

| 文件 | 说明 |
|---|---|
| `.rdd/tests/ux-comparison-mode/ux-comparison-mode-qa-verify.ps1` | 16 TC + 9 哨兵探针（新增） |
| `.rdd/tests/ux-comparison-mode/comparison-adapter.ps1` | 适配层：对照流程/schema/开关/隔离 Resolve/composer 契约（新增） |
| `.rdd/tests/ux-comparison-mode/cases.json` | 功能级用例规约 16 条（新增） |
| `.rdd/tests/ux-comparison-mode/fixtures/fork-off-baseline.json` | 冻结基线夹具（新增） |
| `.rdd/tests/ux-comparison-mode/test-design-report.md` | 本报告（新增） |
| `.rdd/tests/index.json` | 追加 `ux-comparison-mode` 功能条目（activeCount 16） |
| `.rdd/changes/archive/2026-12-07-ux-design-skill-injection/tests/cases.json` | 追加本任务 16 条增量（`op=added`），保留既有 90 条 |

> 未触碰 `requirements/`、`design/`、任何业务代码或模板（QA 红线）。本会话未执行代码质量检查与 git 提交（时机一职责边界）。

---

## 9. 交接（VERIFY 期 QA / 规划者）

1. **交付后复跑**：`ux-comparison-mode-qa-verify.ps1 -Mode full` 期望从 `7 pass / 10 skip` 转为 **16 TC / 27 断言全绿 0 skip**；若仍有 skip，按 §5 重绑适配层（不是实现缺陷）。
2. **重点核对 VERIFY**：对照开关的落位与默认值（R12 默认关）、pair 字段实际键名、gallery 是否真的按 pair 成对渲染、`Resolve.extensions` 是否透出开关、对照稿是否被排除在定稿候选之外。
3. **建议 S3 真实跑一轮**：on + 对照开 → 2-3 方向稿 + 1 对照稿；对比页并排；manifest pair 双向指向一致；对照稿 `source=control`；关闭对照后下一轮不多派。真实派遣面（token/模型）由 S3 集成验收留证。
4. **回归**：本套件为新增功能，不替换既有套件；#1/#2/#4 套件不受影响（本会话未改业务代码与既有测试）。