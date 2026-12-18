# 产物路径可直接使用 — 测试设计报告（时机一测试先行 + 时机二 VERIFY 返工重绑）

- 归档：`.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates`
- 需求：`requirements/ux-path-output.md`（R5；覆盖诉求 R5）
- 节点：`n10`（T3·QA，父节点 `n8`）/ run `deliver-2026-12-11-ux-flow-sequencing-gates`
- 并行关系：CTO 节点 `n9` 同期独立设计；QA 全程**未读取** `design/`（需求文档 + 项目代码独立设计）
- **口径版本：D6（2026-12-12）+ D10（2026-12-14 返工）**
  - D6：验收 2「格式统一」由「项目根起相对路径 + 正斜杠」改为**「完整绝对路径 + 正斜杠」**。
  - D10：S1 集成演练实证「裸完整绝对路径在 DSH 渲染为纯文本、不可点」，用户裁决 reopen 返工——**Markdown / DSH 宿主必须** `[文件名](<完整绝对路径>)` 链接形态（裸路径 / 反引号包裹判不合规）；**非 Markdown 宿主**直出完整绝对路径 + 正斜杠（D6 不变）；校验对象 = 从链接提取出的目标；五类禁止项与归档内 `final-index.json` / `manifest.json` 相对基准的作用域区分不变。
  - 对齐依据仅为归档 `decisions.jsonl` D6 / D10 条目、规划者交接单与需求文档；**未读取任何 `design/` 文档**（测试独立性不变）。

## 1. 模式判定与轮次

- 首轮（节点 n10）：`phase=DESIGN`，按**时机一（测试先行）**做用例设计与先行形态测试代码 + 双写归档。
- D6 对齐轮（树外直交）：口径修订，不新增用例、计数不变。
- **本轮（VERIFY 返工）**：任务 #3 经 D10 `rdd-flow reopen` → DEV 实现完成并过交接门，当前 `active @ VERIFY / owner QA`。按**时机二**执行：重绑测试资产（口径变更，允许改判定并在本报告记录版本）+ 复跑 + 实现面核对 + 通过后 `complete`。本任务不 commit（统一提交在集成期）。

## 2. 功能识别

| 需求 | 功能 | 类型 | 说明 |
|------|------|------|------|
| 产物路径可直接使用 | `ux-path-output` | 新建 | 交付消息产物路径的可用性与统一格式 / 链接形态（跨迭代能力：对比页 / 单稿 / 附件 / 定稿索引 / 自检记录）。既有 `ux-skill-policy`（SKILL.md 策略接入）、`ux-mockup-gate`（视觉规则门）都不承载「交付路径格式与可点性」这一能力，故新建 |

## 3. 测试要素提取

| 来源 | 要素 | 落点 |
|------|------|------|
| 验收 1 | 交付消息中对比页 / 单稿 / 附件路径逐条可直接打开（Markdown / DSH 宿主 = 可点链接），无前导 `\` 或转义前缀 | TC-001 / TC-002 / TC-006b / TC-014 / TC-015 / TC-017 |
| 验收 2（D6 + D10） | 完整绝对路径 + 正斜杠（禁前导 `\`、禁反斜杠分隔 / 转义、禁裸相对路径），文件确实存在；Markdown 宿主以链接形态给出且链接目标满足上述格式 | TC-001 / TC-003 / TC-004 / TC-005 / TC-006a / TC-007 / TC-014 / TC-016 |
| 验收 3 | 自检清单含路径格式（+ 链接形态）检查项，检查结果可复核 | TC-008 / TC-009 / TC-011 |
| 验收 4 | 问题不再复现：抽查至少一次含对比页链接的交付消息，全部路径可用 | TC-012（正向真实样本）+ TC-018（返工前真实样本负面回归）+ TC-010（规范契约） |
| 边界与异常 | 前导 `\` 包裹绝对路径仍不可用；文件不存在不得输出看似可用路径；Markdown 转义变形；裸路径 / 反引号在 Markdown 宿主不可点；链接外壳不洗白目标；宿主分叉不可省 | TC-006b / TC-005 / TC-007 / TC-015 / TC-016 / TC-017 |
| overview 判据 4 | 交付消息路径逐条可直接打开 + 自检记录含路径格式检查 | 全部用例的验收面收敛点 |
| 回归 | 既有「交付即链接 / 交付必附路径」指引未被移除且升级为链接形态句 | TC-013 |

## 4. 覆盖矩阵（验收标准 → 用例）

| 验收标准 | 正向 | 反向 / 边界 | 状态 |
|----------|------|-------------|------|
| AC-1 路径逐条可直接打开、无前导 `\`（Markdown 宿主须可点链接） | TC-001、TC-010、TC-014 | TC-002（前导反斜杠）、TC-006b（前导反斜杠包裹绝对路径）、TC-015（裸路径 / 反引号）、TC-017b（Markdown 宿主下直出） | ✅ 正 + 反 |
| AC-2 完整绝对路径 + 正斜杠 + 文件在盘（D6），Markdown 宿主链接形态（D10） | TC-001、TC-010、TC-014 | TC-003（反斜杠分隔）、TC-004（`./` 前缀）、TC-005（不存在）、TC-006a（裸相对目标）、TC-007（Markdown 转义）、TC-016（外壳不洗白 / 混排聚合） | ✅ 正 + 反 |
| AC-3 自检清单含路径格式（+ 链接形态）检查、结果可复核 | TC-008、TC-009、TC-011 | TC-011 内含缺失检查结果的反例（判不通过） | ✅ 正 + 反 |
| AC-4 问题不再复现（真实交付消息抽查） | TC-012（正向真实样本，待 UX 重发） | TC-018（返工前裸路径真实样本必须判不合规） | ✅ 正 + 反（正向样本待激活） |

反向检查（用例 → 验收标准）：18 条用例均有 `acceptance` 映射，无孤立用例。TC-013 为回归保护，映射 AC-1。

## 5. 测试层级与判定口径

- **判定双层**（口径版本 D6 + D10）：
  - **路径层**（`Test-ArtifactPath`）：`usable` = 无前导反斜杠、无反斜杠分隔、非 URL / 占位、文件在盘；`compliant` = usable 且为完整绝对路径（盘符 `^[A-Za-z]:/` 或主目录根 `^/`）+ 全正斜杠 + 无多余前缀。
  - **形态层**（`New-PathEntryResult`，按宿主分叉）：
    - `markdown` 宿主（DSH 默认）：仅链接形态 `[名](<目标>)` 合规；裸路径 → `bare-path`、反引号包裹 → `code-wrapped`，两者 usable / compliant 均 false（DSH 中不可点）。
    - `plain` 宿主（终端 / 纯文本）：仅直出路径文本合规；链接形态 → `link-form`、反引号 → `code-wrapped`（D6 直出判定保留）。
  - **链接外壳不洗白目标**：形态只是必要条件，目标仍须过路径层——`[x](design/...)`、`[x](D:\...)`、`[x](D:/不存在.html)` 全部判不合规。
- **行为契约层（现在可跑）**：路径候选抽取（link / code / bare 三形态）、双层判定、消息级聚合、自检记录可复核判定。正反夹具（TC-001..007、011、013..017）在先行阶段即真实运行，构成探针自证。
- **文档契约层（已随 DEV 交付激活）**：TC-008 / TC-009（`self-check.md` 路径格式 + 链接形态检查项与报告模板行）、TC-010（`SKILL.md` 宿主区分 / 链接形态 / 完整绝对路径 / 正斜杠 / 禁前导反斜杠 / 绝对路径示例 / 禁裸路径 / 禁反引号八项事实）。
- **集成样本层**：TC-012 扫描正向真实交付消息（`fixtures/delivery-messages/` 非 `negative-*`，无则 skip）；TC-018 扫描负样本 `negative-*`（返工前裸路径版本必须判不合规，文件存在即运行）。
- **形态隔离**：文档落点收口在适配层 `$Script:GuidanceDocRel` / `$Script:SelfCheckDocRel`；宿主语义收口在 `-HostMode` 参数；CTO / DEV 换落点或措辞只需改适配层。

## 6. 用例清单（18 条）

| TC | 优先级 | 类型 | 标题 | 状态 |
|----|--------|------|------|------|
| TC-001 | P0 | positive | 四类产物 Markdown 链接形态、合规可点 | 现在运行 |
| TC-002 | P0 | negative | 前导反斜杠包裹的链接目标不可用 | 现在运行 |
| TC-003 | P0 | negative | 反斜杠分隔的链接目标不可用 | 现在运行 |
| TC-004 | P1 | negative | `./` 前缀的链接目标不合规 | 现在运行 |
| TC-005 | P0 | negative | 不存在文件的链接目标不可用 | 现在运行 |
| TC-006 | P1 | boundary | 链接目标裸相对不合规 / 前导反斜杠包裹绝对路径不可用 | 现在运行 |
| TC-007 | P1 | negative | 链接目标混入 Markdown 转义变形不可用 | 现在运行 |
| TC-008 | P0 | positive | 自检清单含路径格式检查项 | 已激活通过 |
| TC-009 | P0 | positive | 自检报告模板含路径格式 / 链接形态检查结果 | 已激活通过 |
| TC-010 | P0 | positive | 交付呈现规范含宿主区分 + 链接形态 + 完整绝对路径等八项 | 已激活通过 |
| TC-011 | P1 | positive | 自检记录可复核性判定 | 现在运行 |
| TC-012 | P0 | positive | 真实正向交付消息逐条链接形态可点可用 | 待 UX 重发样本 |
| TC-013 | P2 | positive | 既有交付指引仍在且升级为链接形态句（回归） | 现在运行 |
| TC-014 | P0 | positive | 链接形态正例（含空格 `<...>` 包裹） | 现在运行 |
| TC-015 | P0 | negative | Markdown 宿主裸路径 / 反引号包裹判不合规 | 现在运行 |
| TC-016 | P0 | boundary | 链接外壳不洗白目标 / 混合消息聚合 | 现在运行 |
| TC-017 | P1 | boundary | 非 Markdown 宿主直出合规；Markdown 宿主下硬判不合规 | 现在运行 |
| TC-018 | P0 | negative | 返工前真实样本（裸路径版）必须判不合规 | 现在运行（负样本已就位） |

## 7. 出厂自检与干跑（D10 重绑后）

- **BOM + 语法**：两个 `.ps1` 落盘后重补 UTF-8 BOM（首 3 字节 `EF BB BF` 断言通过；本轮再次实证 write/edit 会抹 BOM——`edit` 改一行后必须补 BOM），`[Parser]::ParseFile` 零语法错误。
- **探针自证（baseline）**：`SUMMARY total=17 passed=17 failed=0 skipped=0`；`SENTINEL total=9 failed=0`；`RESULT: GREEN`。
- **全量（full）**：`SUMMARY total=22 passed=21 failed=0 skipped=1`（skip = TC-012 待正向真实样本）；`SENTINEL total=9 failed=0`；`RESULT: GREEN`。
- **哨兵清单（9 条）**：仓库根与两份 UX 文档在盘；适配层函数齐备；夹具根不含空白字符；不假红（完整绝对路径 + 链接形态判可用合规）；不假绿（前导反斜杠不可用）；不假绿（裸相对路径不合规）；不假绿（不存在文件不可用）；不假绿（Markdown 宿主裸路径直出 → bare-path）。
- **skip 守卫内代码演练**（防「干跑全绿对守卫内代码零覆盖」）：临时投放一条链接形态的正向样本（指向 S1 演练对比页真实文件）→ TC-012 由 SKIP 转 **PASS**（`total=22 passed=22 skipped=0`），随后移除样本、复跑回到 SKIP。演练同时暴露并修正一处真实缺陷：对比页匹配原先只认 `design/mockups/index.html` 单层，S1 演练的 `design/mockups/drill-S1/<稿>/index.html` 多层布局会被漏判 → 改为 `design/mockups/.*index\.html$`。
- **夹具口径**：`New-ArtifactFixtureRoot` 正例为「正斜杠根目录拼接的完整绝对路径」，另备含空格目录（专供 `<...>` 包裹正例）与裸相对路径（反例）；负样本 `negative-drill-S1-delivery-01.md` 逐字节复制自 `report/drill-S1/delivery-messages/delivery-01.md`（SHA256 一致）。
- **噪声归一化**：临时夹具落 `%TEMP%` 一次性根，不断言时间戳 / 行号绝对值；固定夹具不依赖执行顺序。

## 8. 已知缺口与后续验证面

1. **TC-012 正向面仍 skip**：需要用户重部署 preset 后 UX 重发的**链接形态**真实交付消息（规划者投放到 `fixtures/delivery-messages/`）。激活条件与判定口径见该目录 README；本轮已用临时正向样本验证过判定机构可用（见 §7）。
2. **TC-018 已就位**：`negative-drill-S1-delivery-01.md` 是返工前裸路径版本，长期留档作为「问题不再复现」的反面证据，不得修正或删除。
3. **归档内部相对基准**（`final-index.json` / `manifest.json`）不在本套件判定面——需要时由 `ux-mockup-gate` / G2 自洽门覆盖，本套件不越界。
4. dsh preset 与技能源一致性（`node scripts/build-dsh-presets.mjs --check`）属打包 / 集成面，由本轮的机械检查与 S1 集成验收核验，本套件不重复实现。
5. 需求文档未规定「交付消息中路径的排列顺序 / 链接文字用文件名还是稿名」——本套件只判定路径本身可用性与形态，不判定排版与链接文案。

## 9. 回归风险提示

- 改 `SKILL.md` 交付呈现段时若同步 preset / staging 副本，需按构建脚本核验，防止角色卡与 deployment 面漂移。
- 修改 `self-check.md` 时若重排「交付物检查」表头或「自检报告输出」模板，TC-008 / TC-009 解析依赖段标题与首列表头「路径 / 交付物 / 链接形态」；重排需同步适配层。
- Markdown 链接解析只认 `[名](目标)` / `[名](<目标>)`：若未来 UX 用引用式链接（`[名][ref]`）或行内 HTML 链接，需扩适配层（测试主体零改动）。
- 口径门行为：仍输出裸路径 / 反引号 / 相对路径的实现会被 TC-001 / TC-015 / TC-016 / TC-018 判失败，这是预期门禁，不是假红。

## 10. 口径与变更记录

| 轮次 | 日期 | 变更 |
|------|------|------|
| 首轮（n10） | 2026-12-11 | 建立 13 条用例（相对路径口径）+ 先行形态测试代码 + 双写归档 |
| D6 对齐 | 2026-12-12 | 「格式统一」翻转为完整绝对路径 + 正斜杠；TC-001~007 / 010 / 012 与哨兵改锚；计数不变 13 |
| **D10 重绑（本轮）** | 2026-12-14 | 新增形态层判定（`Get-DeliveryPathEntries` / `New-PathEntryResult` / `-HostMode`）；13 条既有用例改锚链接形态；新增 TC-014（链接正例 + 空格包裹）、TC-015（裸路径 / 反引号）、TC-016（外壳不洗白 / 混排聚合）、TC-017（宿主分叉）、TC-018（返工前真实样本负面回归）；计数 13 → 18；负样本夹具落盘；对比页匹配兼容多层 `mockups/` 布局 |

### 本轮改动文件（逐条）

| 文件 | 变更 |
|------|------|
| `.rdd/tests/ux-path-output/path-adapter.ps1` | 新增 `Get-DeliveryPathEntries`（link / code / bare 三形态抽取）、`New-PathEntryResult`（形态 + 路径双层判定，`-HostMode` 分 markdown / plain）、`Get-NegativeDeliverySamples`；`Test-DeliveryMessage` 增加 `-HostMode` 与形态门；`Get-DeliveryGuidanceFacts` 增加宿区分 / 链接形态 / 禁裸路径 / 禁反引号四项事实；`Get-SelfCheckFacts` 增加 `hasLinkFormItem`；夹具增加含空格目录与 `paths.spaced`；对比页匹配兼容多层 `mockups/` |
| `.rdd/tests/ux-path-output/ux-path-output-qa-verify.ps1` | TC-001~007 / 011 / 012 / 013 改锚链接形态；新增 TC-014~018；哨兵 8 → 9（新增形态门不假绿）；baseline 子集扩到 13 个函数 / 17 断言；头注释补 D10 口径版本 |
| `.rdd/tests/ux-path-output/fixtures/delivery-messages/negative-drill-S1-delivery-01.md` | 新增负样本（S1 演练真实交付消息原文，逐字节复制） |
| `.rdd/tests/ux-path-output/fixtures/delivery-messages/README.md` | 补 positive / negative 命名约定与 D10 判定口径 |
| `.rdd/tests/ux-path-output/fixtures/self-check-record-*.md` | 自检结论措辞对齐 D6 + D10（可点链接口径） |
| `.rdd/tests/ux-path-output/cases.json` | 13 → 18 条；标题 / 前置 / 步骤 / 期望 / `codeRef` / note 按 D10 重写 |
| `.rdd/tests/index.json` | `ux-path-output`：`activeCount` 13 → 18、`lastUpdated` → 2026-12-14（`deprecatedCount` 仍 0） |
| `.rdd/changes/archive/2026-12-11-ux-flow-sequencing-gates/tests/cases.json` | 12 条 title 同步 + 5 条新增（`ux-path-output` 13 → 18；保留并行任务的 `ux-scene-sequencing` 20 条与 `ux-mockup-model-attribution` 21 条，总计 54 → 59） |