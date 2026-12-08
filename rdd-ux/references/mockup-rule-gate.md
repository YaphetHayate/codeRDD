# 视觉稿规则门 — 契约文档

> 落地需求 `mockup-rule-gate`（归档 `2026-12-07-ux-design-skill-injection`，任务 #4）。
> 设计真相源：`design/mockup-rule-gate-cto.md`（v1.1）+ `design/mockup-rule-gate-cto-decisions.md`。
> 本文是运行期唯一契约：检查器判据 / 规则清单语义 / CLI 与报告 schema / 处置流程 / 误报闭环。

## 定位：两门并列，单向引用

规则门在 **UX 会话内、稿生成后**由代码机械运行，判稿的**内容**（硬 / 软规则清单），输出每稿一份结构化报告；
`ux-deliverable-gate`（既有）在 **settle 时**判交付物**齐不齐**（G1 附件必备段 / G2 定稿索引自洽 / G3 基底声明 / G4 manifest 可解析）。

两门是**并列**关系，判定域不重叠：交付门对视觉规则**没有自己的判断**，只在 G5 读规则门 sidecar 记录的结论
（`<稿名>.gate.json`）——「未裁决的拒收稿不得成为定稿」由引用保证，因此同一稿不可能拿到两套矛盾结论。
交付门 G5 的代码、注释、问题串不得出现视觉规则词（QA TC-418 静态护网），两门措辞互不侵入。

## 规则清单（静态真相源，只读）

- 路径：`rdd-ux/references/design-skills/mockup-rule-gate.json`（与 Impeccable 分层记录同目录，`Resolve.record_root` 优先、仓库兜底）。
- `$schema: "ux-mockup-rule-gate-ruleset"`；顶层 `owner / skill / ruleset_version / generated_at / generated_by / reviewed_by / reviewed_at / rules[] / excluded[]`。
- 每条规则：`id`（`gate/H-NNN` | `gate/S-NNN`，全仓唯一）/ `severity: hard|soft` / `impeccable_layer: craft|aesthetic` / `check`（检查器名，脚本内置实现）/ `title` / `text`（人读判据 + QA 识别词）/ `source[]`（Impeccable 规则 ID / 项目约束锚点——无出处不采纳）/ `params`（阈值与模式表）/ `fp_status`（误报留痕）。
- **增删改只发生在维护期且需人工审阅**：运行时脚本只读清单、永不改写。改 `params` / 级别 / 增删规则 → 更新 `ruleset_version` 与 `reviewed_by`。
- **v1 清单**：硬 4 条（`H-01` 占位文案 / `H-02` 缺 hover 态 / `H-03` 同块声明色对对比度 / `H-04` 外部 CDN 依赖）+ 软 8 条（`S-01` 跨块继承对比度 / `S-02` 可访问名 / `S-03` 标题跳级 / `S-04` reduced-motion / `S-05` 焦点指示 / `S-06` 排版越界 / `S-07` 字面色值 / `S-08` 渐变文字·美学提示）；`excluded[]` 逐条带理由（Impeccable `detect` 17 条每条要么映射、要么排除并写明原因）。

### 启动校验（fail-loud，退出 2）

清单缺失 / 不可解析 / `$schema` 不符 / `rules[]` 为空 / 规则 id 重复 / `severity` 非法 / **任一 `source` 以 `impeccable/` 开头但不在 `Layers -Skill impeccable -Usage detect` 的 ID 集合内** → 门不可运行、退出 2。
最后一条是 Impeccable 升级重蒸馏后的机械钩子：换 `pinned_ref` → 失效引用立刻被点名，强制人工重审清单。

## 检查器与三值语义

- **静态源码分析**：读 HTML 文本（`<style>` 块 + 标记），CSS 按 `}` 切块、`@media` 自然剥壳、`var()` 按 `:root` 自定义属性解析；不渲染、不联网、不调 LLM。
- 定位统一 `{ line（1 基）, selector, snippet（≤120 字符）, message }`。
- **每条规则 × 每份稿的 `result` ∈ `pass | violation | undetermined | not_applicable`**：
  - `undetermined`（含透明度的颜色对、`oklch()` / `color-mix` / 渐变背景、`color: transparent` 等解析不了的色彩）**既不算通过也不算违规**，单列进报告——避免「判不了就算过」；
  - `not_applicable` 只出现在「该稿不存在该规则可判的构造」（如整份 image 素材、样式表缺失）。
- `verdict` 映射：`hard × violation → reject`；`soft × violation → warn`；`baseline` 模式一切 violation → `warn`；`pass → pass`；`not_applicable → skip`；`undetermined → undetermined`。
- **image 素材**（`.png/.jpg/.jpeg/.webp/.gif/.svg`）：整份 `applicable=false`、`not_applicable="规则子集对 image 素材不适用"`，规则逐条 `skip`，绝不误报拒收（需求边界）。

## CLI 契约

包装器：`rdd-engine/scripts/ux-mockup-rule-gate.cmd` → `ux-mockup-rule-gate.ps1`（PS 5.1 + UTF-8 BOM）。

```
ux-mockup-rule-gate.cmd -Command Check|SetResolution [-Root <项目根>] [-Json]
  单文件：-Html <稿路径>（别名 -Input / -Path）
  批量：  -MockupsDir <dir> + -Files <f1,f2,…> [-BaselineFiles <f1,…>]
  可选：  -Manifest <manifest.json> [-State on|off|uninitialized] [-Trigger initial|auto_redo|manual_fix|final]
SetResolution：-Html（或 -MockupsDir + -File）+ -Resolution accepted|abandoned [-Note <文本>] [-Manifest …]
```

| 参数 | 语义 |
|---|---|
| `-Html` / `-Input` / `-Path` | 单文件形态；sidecar 与稿同目录 |
| `-MockupsDir` + `-Files` | 批量形态，`-Files` 相对 `-MockupsDir`（逗号分隔或多次传） |
| `-BaselineFiles` | 只警示不拒收的稿（`off` 基线采集 / #3 对照稿）：该稿强制 `baseline` 模式 |
| `-Manifest` | 检查后把匹配 `variants[].src` 的条目写入 `gate` 块（读 → 改 → 原子写回；无匹配只记 notice；`off` 态不写） |
| `-State` | **调用方声明的预期态，仅作一致性提示**：与实际态不一致时报告记 `policy.mismatch{expected, actual}`，判定仍以 `Resolve` 为准——不是覆盖口 |
| `-Trigger` | `initial`（缺省）/ `auto_redo`（机械执行 ≤1 次上限）/ `manual_fix`（UX 手动修后复检）/ `final`（定稿清单） |

**退出码**：`0` 判定完成、无拒收（含警示 / 不适用 / 跳过）· `3` 判定完成、存在拒收（是结论不是错误，便于会话与 QA 机械分支）· `2` 门不可运行（fail-loud：清单缺失/非法、ID 失配、`Resolve` 退出 2）· `1` 用法或内部错误（含第二次 `auto_redo` → `AUTO_REDO_LIMIT`、输入稿不存在）。

**输出**：`-Json` 输出裸对象——单文件形态 = 该稿报告（与 sidecar 同构）；批量形态 = `{ files: [<每稿报告>], summary }`。

## 报告 schema（sidecar `<稿名>.gate.json`）

| 键 | 说明 |
|---|---|
| `$schema` / `gate_version` | `ux-mockup-rule-gate-report` / 脚本版本 |
| `file` / `medium` | 稿相对项目根的路径 / `html` 或 `image` |
| `mode` | `gate`（on 态）/ `baseline`（off 态） |
| `applicable` / `not_applicable` | image 素材时 `false` + 声明文本 |
| **`verdict`** | 末轮结论 `pass / warn / reject`（会话与交付门首先读它） |
| `status` | `pass / warn / reject / not_applicable / skipped` |
| `ruleset_version` / `ruleset{id, version}` / `skill_ruleset` | 门清单版本；`skill_ruleset = "<ruleset_version>@<pinned_ref>"`（取自 `Resolve.rulesets.impeccable`，验收 7 双要素） |
| `policy{state, mode, post_generation, source, expected, mismatch}` | 取态事实（门自行调 `Resolve`，不读 #2 留痕） |
| **`rules[]`** | 逐规则 `{ id, severity, impeccable_layer, check, verdict, result, title, text, locators[] }`；**非 pass 条目至少一个定位** |
| `violations[]` | 违规平铺（hard 优先），即重做回传 payload |
| `summary` | `pass / warn / reject / skip / total` + `hard_violations / soft_warnings` |
| **`redo{max:1, attempt, payload}`** | 重做预算机械字段（#2 成本核算读它） |
| `escalate` | `gate` 模式 ∧ `verdict=reject` ∧ `auto_redo_count ≥ 1` ∧ 无裁决 → true |
| `rounds[]{round, trigger, at, verdict, rules[]}` | 轮次历史，只增不改 |
| `auto_redo_count` | 已用自动重做次数 |
| `final{verdict, resolution, resolved_at, note}` | 用户裁决（`SetResolution` 机械写回） |
| `redo_brief` | 脚本生成的 Markdown 片段（违规清单 + 「只修复以上条目，其余保持不变，覆盖同一文件」）——重做回传不靠 LLM 转述 |
| `generated_at` | UTC 时间戳 |

sidecar 每次 `Check` / `SetResolution` **原子覆写**（读旧 → 追加轮次 / 更新条目 → 临时文件替换）。
**manifest `variants[].gate` 块**（可选键，gallery 模板不消费）：`{ verdict, resolution, ruleset_version, skill_ruleset, hard, soft, report }`。

## 处置流程（写进 `mockup-generation.md` 第 4 步）

1. **UX 汇总生成 `manifest.json`**（variants 含 `src`）。
2. 逐稿调 `Check -Html <稿> -Manifest manifest.json [-Trigger initial]`（批量可一次传 `-Files`），按 `policy.state` 分支：
   - **未初始化**：门不运行、不写任何文件（stdout `{status: skipped, reason: uninitialized}`，退出 0）——与「拒绝则不装、不报错、本轮照常」一致；
   - **off**：全部按 `baseline` 只警示（硬违规也只记 warn），写 sidecar、不写 manifest 字段、会话一行摘要；`extensions.rule_gate.warn_when_off === false` 时等同未初始化；
   - **on**：完整门，写 sidecar 与 `gate` 块。
3. **on 态拒收处置**：对每个 `auto_redo_count = 0` 的拒收稿重派子代理（原简报 + 派遣段原样 + `redo_brief`）→ `Check -Trigger auto_redo`（脚本拒绝第二次 auto_redo：退出 1 `AUTO_REDO_LIMIT`）→ 仍拒收 → `ask_user_question`（dsh；其他 runtime 对话询问）三选一：
   - **接受**：`SetResolution accepted`（带违规标记进对比页，计入误报信号）；
   - **手动修**：UX 按清单最小修补 → `Check -Trigger manual_fix`，仍不过回到本询问；
   - **放弃**：`SetResolution abandoned`，UX 把该 variant 移出 manifest variants（文件与 sidecar 保留）。
4. 复制对比页模板为 `index.html`，把**门后**的 manifest 粘贴进内嵌标签 + 会话直出可点路径与门摘要。
5. **收尾**：定稿清单（将进入 `final-index.json` 的全部 `.html`）`Check -Trigger final`——拒收**直接升级用户**（不走自动重做：定稿携带用户确认过的决策，盲目重做会覆盖），接受或修到通过后才生成 `final-index.json`。

**升级话术**（示例）：「硬规则 ×2 违规，已自动重做 1 次，仍缺 hover 态——请裁决：接受 / 手动修 / 放弃。」

**成本**：自动重做每违规稿 ≤1 路派遣，计入 #2 的派遣成本预算（`redo.attempt` 供 #2 测量）。

## 无 shell 的 runtime

on 态无法运行脚本 → UX 会话内明示「规则门未运行（无 shell）」，manifest `gate` 块记 `{ verdict: null, status: skipped, reason: no_shell }`；
**不以 LLM 临场判规则代替**（R8）。settle 时无 on 态 sidecar → 交付门 G5 静默。off / 未初始化态与有无 shell 无关。

## 误报率评估闭环（需求边界要求）

1. **语料回放**：`-BaselineFiles <历史稿>` 回放仓内归档稿（警示模式）；凡在用户已定稿的 `final*.html` 上命中的硬违规 = 疑似误报，逐条归类（真问题 / 克制的设计 / 检查器缺陷）。
2. **线上计票**：每次升级后用户选「接受」= 该稿所涉硬规则各记 1 票误报信号（`final.resolution = accepted` + 末轮 `rules` 可回溯规则 ID）。
3. **处置阈值**：硬规则疑似误报率 > 20%（样本 ≥ 10）→ 经人工审阅把该条降为软或修检查器，清单 `fp_status` 记 `{ status, measured_at, samples, false_positives }`；软规则只计数不处置。
4. 种子数据（2026-12-08 粗扫 55 份历史稿）：`H-04` 0/55、`H-01` 0/55、`H-02` 7/55（2 份定稿）、`S-04` 21/55。

## 清单增删审阅流程

改清单 = 维护期动作，需人工审阅：① 主张变更的规则（含 `source` 出处）；② 改 `params` 阈值需附误报数据；③ 更新 `ruleset_version` 与 `reviewed_by` / `reviewed_at`；④ 跑 `test-ux-mockup-rule-gate.ps1` 与 QA 套件 `.rdd/tests/ux-mockup-gate/`。
运行时永不改清单（QA「两次读取签名一致」守护「非运行时 LLM 判定」）。

## 可观测面（QA / 会话分支锚）

- 报告顶层 `verdict` / `status` / `rules[].verdict` / `locators[]` / `redo{max,attempt}` / `ruleset_version` / `policy.state`。
- 退出码 `0 / 3 / 2 / 1`。
- sidecar 文件存在性（`<稿名>.gate.json`）是「门跑过」的机械证据。
- manifest `variants[].gate.verdict` + `ruleset_version` 是留痕的一眼可见摘要。