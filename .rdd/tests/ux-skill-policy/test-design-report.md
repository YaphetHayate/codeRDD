# 测试设计报告 — 设计 skill 接入层与策略开关（#1 · S1 · QA 时机一）

- **归档**：`2026-12-07-ux-design-skill-injection` ／ 任务 #1 ／ 桥接节点 `n4`（role=qa，phase=DESIGN）
- **需求真源**：`requirements/skill-integration-policy.md`（验收 1–8，[变更 12-07] 三态模型 / `.rdd/` 落位 / 一键安装脚本）＋ `requirements/overview.md#整体验收判据`（判据 1、判据 5）＋ 归档决策账本 `D13`（用户需求修订裁决）＋ `plan.json` S1 验收切片
- **模式判定**：任务 `phase=DESIGN` → **时机一（测试先行）**。先行会话**不做**业务代码质量检查、不做 git 提交、不调用 `complete`。**例外**：先行会话自身交付物含 `.ps1`（测试探针），按 `dev-quality-prescan-gate` 对**测试代码变更集**跑 `code-metrics` 并带凭据出报（非业务代码审查）。
- **验证段（2026-12-08，任务 phase=VERIFY）**：同归档 QA 验证节点按「基线复跑快速道」执行——先行套件绑定真实实现入口（适配层候选链 + 双根解析），同命令复跑 **38/38 断言全绿、0 skip**；业务代码质量门（`code-metrics` + 人工 diff 审查）通过；**提交未执行**：工作树跨归档混合，按既有约定留痕移交集成/结案裁决（见 §8）。
- **返工依据**：节点 n4 因 `rollback -NodeId n14 -To "CTO+QA"`（DEV 侧 B1/B2/B3 阻塞，见 `report/reclaim-n3-requirement-amendment.md`）退回重做。本版相对上一版（19 条两态用例）的整改：
  1. **三态模型**（B2）：无配置行 = **未初始化**（≠ `off`）；新增 TC-005/080/085/090/095 覆盖三态区分、询问信号、拒绝分支、初始化后 off、未初始化视同 off；
  2. **`.rdd/` 落位**（B1，验收 8）：skill 夹具从 `$DSH_HOME/skills` 迁到项目 `.rdd/` 既定落位候选；新增 TC-115（落位静态校验）与 TC-120（只在自动发现根 → 仍 fail-loud）；
  3. **一键安装脚本**（B3，验收 7）：新增 TC-100（脚本可探测/可解析）、TC-105（幂等）、TC-110（不自动运行）、TC-065c（清单机读安装钩子）；
  4. **探针可信性**（tip #9）：新增 `-Mode baseline` 回归子集与 4 项哨兵自检，并用「两态实现 / 三态参考实现」双向对照证明用例既非空转也未过约束。
- **功能归属**：`ux-skill-policy`（既有功能，本归档新建；`.rdd/tests/index.json` 已登记 `activeCount=28`，`crossFeature` 标明与 mockup 链路关联）。
- **产物**：`.rdd/tests/ux-skill-policy/cases.json`（长期规约，28 条）＋ `ux-skill-policy-qa-verify.ps1`（可执行套件，28 TC）＋ `policy-adapter.ps1`（适配层）＋ `fixtures/`（冻结基线）；归档增量 `tests/cases.json`（28 条：21 added / 7 modified）。

## 1. 出厂自检（先行形态硬检查）

| # | 检查项 | 结果 |
|---|--------|------|
| ① | 语法级可解析（`[Parser]::ParseFile`） | 套件 0 error、适配层 0 error |
| ① | 编码（UTF-8 BOM，PS 5.1 中文 .ps1 必需） | 两文件首 3 字节 `EF BB BF`；哨兵 S1 每次运行机械断言 |
| ② | 噪声源归一化 | 零时间戳断言；夹具为固定字面量；隔离根按 GUID 命名且不回写断言值；两次读取仅比较规则签名（排序后字符串）；幂等比对用路径+SHA256 快照（不含 mtime） |
| ③ | 先行形态干跑留证 | 见 §3（full：total=28 / passed=8 / failed=0 / skipped=20；baseline：4/4 全绿 + 4 哨兵全绿） |
| ④ | 代码度量（测试代码变更集） | `code-metrics 1.0`：2 个 `.ps1`、违规 0、exit 0（阈值 50 行 / 5 层，源 `docs/code-quality.md §1`） |
| ⑤ | 探针可信性（tip #9） | 负向对照（两态实现）→ 6 条红、exit 1；正向对照（三态参考实现）→ 26 条绿、0 红、exit 0 |

## 2. 覆盖追溯矩阵（验收标准 → 用例）

| 验收标准 | 覆盖用例 | 覆盖状态 |
|---|---|---|
| **AC-1.1** 四 skill 可引用 + 版本钉住；`on` 而必需 skill **在 `.rdd/` 既定落位**缺 → fail-loud 不静默降级 | TC-045（齐备通过）、TC-050（缺 impeccable 点名）、TC-055（全缺）、TC-065（+065b 钉住字段、+065c 机读安装钩子） | ✅ 正向 + 反向 |
| **AC-1.2** 每条规则归属工艺/美学，维护期完成，运行时不由 LLM 判定 | TC-070（+070b 枚举合法、+070c skill 归属）、TC-075（维护期元数据 + 两次读取稳定） | ✅ 正向 + 边界 |
| **AC-1.3** 三态：无配置行 = **未初始化**（询问一次，不静默安装）；初始化后 `off` = 零残留；未初始化视同 `off` | TC-005（未初始化 ≠ off + 零激活）、TC-080（询问信号可派生）、TC-085（拒绝后不落盘/不报错/下次仍询问）、TC-090（初始化后 off 不再询问）、TC-095（未初始化视同 off 放行）、TC-060（off 态缺 skill 放行）、TC-001..TC-004（简报/manifest/模板零残留静态锚） | ✅ 正向 + 反向 + 边界 |
| **AC-1.4** `on` 下三时刻默认 skill / 风格信号映射 / 用户覆盖 / 下次派遣即生效 | TC-015、TC-020、TC-025、TC-030 | ✅ 正向 + 边界 |
| **AC-1.5** 策略损坏或缺字段 → 安全回落 `off` 并提示 | TC-035（坏 JSON）、TC-040（非法枚举） | ✅ 异常 |
| **AC-1.6** 生效值（三态 state + 各时刻 skill）对 UX 可读 | TC-010 | ✅ 正向 |
| **AC-1.7** 一键安装脚本：装到 `.rdd/` 既定落位、钉住、回写 `pinned_ref`、**幂等**、**不自动运行** | TC-100（存在性/可解析）、TC-105（+105b 幂等快照 + 4 skill 就位）、TC-110（零自动调用点）、TC-065c（清单 `install_path` / `install_cmd` 钩子） | ✅ 正向 + 反向 |
| **AC-1.8** skill 落位在 `.rdd/` 下（非自动发现根），暴露时机受控 | TC-115（清单 `install_path` 前缀 + 自动发现根排除）、TC-120（只在自动发现根 → 仍 fail-loud） | ✅ 正向 + 反向 |
| 边界 **EC-1** 上游更新不自动流入（版本钉住） | TC-065b | ✅ |
| 边界 **EC-2** apple-design 非默认、未命中不产生成本 | TC-020 | ✅ |
| 边界 **EC-3** 多写者风险：读侧 fail-safe（不抛异常、回落带提示） | TC-035 / TC-040 | ✅ |
| overview **判据 5**（首次启动初始化流程） | TC-005（无配置行 → 未初始化）+ TC-080（询问信号）+ TC-085（拒绝分支）+ TC-090（有配置行再启动不询问）+ TC-105（幂等）+ TC-115/TC-120（`.rdd/` 落位、会话不自动发现） | ⚠️ 读侧机械面全覆盖；「询问」的**呈现形态**（对话提问）属 UX 会话行为，见 §5 张力 1 |
| overview **判据 1**（初始化后 off 态跑完整轮 = 现状零改动） | TC-001..TC-004（文档契约护网）+ TC-005/TC-060/TC-090 | ⚠️ 部分：真实「fork-join 整轮」属 S1 集成验收与 VERIFY 会话，本套件只护可机械断言的面 |

**反向检查（孤立用例）**：28 条全部映射到 AC-1.x / EC / 判据，无 `acceptance=null` 的孤立用例。

## 3. 先行形态干跑结果（2026-12-08，实现未交付）

```
-Mode full      SUMMARY total=28 passed=8 failed=0 skipped=20 ；SENTINEL total=4 failed=0 ；RESULT: GREEN
-Mode baseline  SUMMARY total=4  passed=4 failed=0 skipped=0  ；SENTINEL total=4 failed=0 ；RESULT: GREEN
```

| 现即真实运行（8 条） | 说明 |
|---|---|
| TC-001～TC-004 | off 态零残留静态锚（派遣单行集 / manifest 键集 / 模板消费 / 无新增必填字段） |
| TC-090 / TC-010 / TC-015 / TC-020 | 策略文件级三态与配置可读（off 态区分、on 态生效值、配置驱动、风格映射） |

**skipped 与待交付面对照（20 条，全部因实现缺席而非缺陷）**：

| 缺口 | 缺失的可探入口 | 覆盖的 skip 用例 |
|---|---|---|
| 三态读面（未初始化/询问/回落/覆盖/热更） | 策略解析入口（`RDD_UX_SKILL_POLICY_RESOLVER` 或候选链） | TC-005、TC-080、TC-085、TC-025、TC-030、TC-035、TC-040 |
| 派遣前置校验（fail-loud / 三态分工 / 落位真相源） | preflight 入口 | TC-045、TC-050、TC-055、TC-060、TC-095、TC-120 |
| skill 清单（钉住 + 机读安装钩子 + 落位） | `rdd-ux/references/design-skills/index.json` 类清单 | TC-065、TC-115 |
| 规则分层真相源 | 静态分层记录 | TC-070、TC-075 |
| 一键安装脚本（幂等 / 不自动运行） | 安装脚本（候选链 + 清单 `install_cmd`） | TC-100、TC-105、TC-110 |

> **这就是先行基线的价值**：20 条 skip 是「DEV/CTO 必须交付哪些可机械观测的面」的清单。实现落地后同一条命令复跑，skip 自动转 PASS 或 FAIL——无需改测试主体。

## 4. 探针可信性双向对照（tip #9 实证）

先行套件若全红，无法区分「功能未实现」与「脚本/编码坏了」；若全绿，又可能是断言空转。用 %TEMP% 内的一次性 stub 做双向对照（**stub 未进仓库**）：

| 对照 | stub 形态 | 结果 | 结论 |
|---|---|---|---|
| **负向**：两态实现（需求修订前语义，无配置行 = `off` 静默） | resolver 只输出 `mode=off/on` | TC-005 / TC-080 / TC-085 / TC-020 / TC-025 / TC-040 共 6 条 **FAIL**，exit 1 | 上一版两态语义在本套件下必然红——B2 的整改是真断言，不是文案调整 |
| **正向**：三态参考实现（未初始化 + 三时刻 + 覆盖 + 回落 + `.rdd/` 落位 fail-loud + 幂等安装） | resolver / preflight / installer 三入口 | 26 条 **PASS**、0 FAIL、4 条 skip（仅缺仓库侧清单与分层记录），exit 0 | 28 条用例在合理三态实现下可满足，未过约束（不制造「怎么写都红」的死局） |

## 5. 适配层约定（验证会话的唯一改动点）

`policy-adapter.ps1` 是测试与实现之间**唯一**的形态耦合点，测试主体只调用它的函数（三态读面 / 前置校验 / 清单 / 分层 / 落位候选 / 安装脚本 / 快照 / 自动运行扫描）。验证会话只需：

1. 改适配层顶部 `$Script:*CandidatePaths` 候选链（策略文件 / 解析 / 前置校验 / 清单 / 分层 / **安装脚本** / **`.rdd/` 落位**），**或**
2. 经环境变量 `RDD_UX_SKILL_POLICY_RESOLVER` / `RDD_UX_SKILL_PREFLIGHT` / `RDD_UX_SKILL_INSTALLER` 绑定实现入口，**或**
3. 命名差异在 `Resolve-UxStateName` / `ConvertTo-UxPolicyState` / `Add-UxRuleNodes` / `Get-UxSkillInventory` 四处映射函数收口。

测试主体（28 条 TC 的断言与步骤）零改动。

**对实现的最小形态期待（需求可观测面的直接翻译，不是技术方案）**：

- **三态读面**：必须能区分「未初始化 / off / on」。若把无配置行当 `off` 静默处理，TC-005/080/085 必然红——这是验收 3 的硬边界，不是测试口径问题。
- **派遣前置校验**：需要一个**可执行入口**（`on` + 必需 skill 在 `.rdd/` 落位缺失 → 非零退出并点名）。D13 裁决允许 fail-loud / fail-safe 走「UX 按读侧文档步骤现读」形态；那样 TC-045/050/055/060/095/120 在验证期保持 skip——**届时应记入「手工核对项」而非「通过」**（见 §6 张力 2）。
- **一键安装脚本**：需支持在隔离根（`-Root` / `RDD_PROJECT_ROOT`）内执行，且**幂等**（重复执行不重复下载、不覆盖已就位产物）。离线环境不可达时 TC-105 走环境 skip 并记录原因。
- **清单与分层记录**：必须是**静态数据文件**，含 `pinned_ref` / `install_path` / `install_cmd` 与每条规则的 `layer` + `skill` 归属；运行时由 LLM 判定分层即违反 R8，TC-070/075 必然红。

## 6. 已识别的口径张力（移交验证会话 / 规划者）

1. **「首次启动询问」的呈现形态**：需求判据 5 要求「出现询问且仅一次」，但对话提问本身属 UX 会话行为，无法由脚本断言。本套件把机械面收敛为「读侧能派生 `needsInitPrompt` 且未初始化 ≠ off」（TC-080），呈现形态（读侧字段 / SKILL.md 步骤）归 CTO；若 CTO 只在 SKILL.md 写步骤，验证期该条仍需人工核对一次真实首启会话。
2. **D13 的「文档步骤形态」与机械可验收面**：用户裁决允许不补 resolver / preflight 脚本。该形态下三态读面与 fail-loud 只剩文档步骤，20 条 skip 将持续 skip——验证会话必须显式记录「未机械化验证，人工核对」清单，禁止把 skip 当通过。
3. **「off 态简报逐字一致」的机械边界**：本套件以「基线契约行集在文档中保持不变」为文档侧护网（TC-001），真实简报渲染属 VERIFY / S1 集成验收面。若后续任务改写了派遣单既有行（而非纯新增段），TC-001 会红——这是设计意图上的正确红灯。
4. **manifest 留痕字段由 #2 定义**：TC-002/003/004 只锁「基线键只增不减 + 无新增必填」，与架构约定 §1「#2 先定字段、#4 沿用」一致，不预设字段名。
5. **安装动作的用户域边界**：`pinned_ref` 回写与真实安装由一键脚本在用户显式同意后执行；本套件只用 %TEMP% 隔离根造夹具与做幂等快照，**不代装配、不联网**（`RDD_UX_SKILL_OFFLINE=1` 仅作提示）。TC-105 的「4 skill 就位」断言在隔离根成立即通过，不触碰真实 `$DSH_HOME`。

## 7. 验证模式复跑记录（2026-12-08 · 任务 phase=VERIFY）

**绑定真实实现（适配层改动，测试主体零改动）**：策略读侧 `rdd-engine/scripts/ux-skill-policy.ps1`（`Resolve` / `-Preflight` / `Inventory` / `Layers`，三态 + 退出码 0/2/1）、一键安装 `rdd-engine/scripts/ux-skill-install.ps1`、清单 `rdd-ux/references/design-skills/index.json`（4 条含 `pinned_ref` / `install_path` / `install_cmd`）、分层记录（每 skill 一份 `<skill>.json`，由 `record` 字段反查）。适配层新增：双根解析（隔离根 → 框架仓根）、`.rdd/design-skills/installed` 落位候选、逐份记录聚合 + 维护期元数据、离线安装夹具（本地裸仓库当安装源）、`DSH_HOME` 子进程隔离。

| 检查 | 结果 |
|---|---|
| 先行套件全量复跑 | `SUMMARY total=38 passed=38 failed=0 skipped=0`（**29 条 TC 全绿，0 skip**） |
| `-Mode baseline` 回归子集 | 4/4 + 哨兵 4/4 |
| 交付方自测套件 | `test-ux-skill-policy.ps1` 19/19、`test-ux-skill-install.ps1` 9/9、`test-repo-root-fallback.ps1` 38/38 |
| 代码度量（7 个 `.ps1`） | `code-metrics 1.0`：违规 0、exit 0（50 行 / 5 层，源 `docs/code-quality.md §1`） |
| 预设生成物幂等门 | `node scripts/build-dsh-presets.mjs --check` → `CHECK OK`、exit 0 |

验证期对先行用例的修正是**只增不弱**：TC-075 改为逐份记录元数据（原设计为单一记录文件）；TC-105 改用离线夹具并新增 105b/c/d（4 skill 就位 / `lock.json` 回写 `pinned_ref` / 策略行落 `off`，覆盖判据 5 的「同意后初始化完成」）；新增 TC-125（三态接入派遣流程的接线锚，覆盖判据 5 的「询问」落点与验收 3 的三分支）。

## 8. 提交未执行（工作树跨归档混合，留痕移交）

提交门禁在此轮**不能单一 commit**：本归档改动的共享文件同时含其他在途归档的改动，整文件 `git add` 会夹带无关变更：

| 文件 | 本归档改动 | 同文件内的他归档改动（标记） |
|---|---|---|
| `.gitignore` | `.rdd/design-skills/` 忽略行 | `lineage-optout` / `tsconfig*.gen.json` |
| `rdd-ux/SKILL.md` | 设计 skill 策略职责段 + 白名单例外 | 视觉基底 v2 重写（`visual-base` / `visual-asset-management` / `基底`） |
| `rdd-ux/references/mockup-generation.md` | 「设计 skill 策略」段 + 步骤 1.5 | v2 基底协议整体重写（269+/286-） |
| `rdd-engine/tests/test-repo-root-fallback.ps1` | `$MirrorFiles` 扩列 + 注释 10→12 | `DSH_SESSION_ID` 清理 hunk |
| `.rdd/tests/index.json` | `ux-skill-policy` activeCount=29 | 其他 4+ 归档的 feature 条目（`goal-tree-display-ux` / `preset-default-model` / `session-group` / `openspec`…） |
| `dsh/presets/dsh-agent-presets.patch.yml` | SKILL.md 生成物 | 由混合后的 SKILL.md 生成（同含 v2 内容） |

按既有 QA 约定（tips `20261207T190605Z-QA-8de3`）：纠缠时**不整文件 add、不 stash 硬拆**，把提交范围裁决移交集成/结案节点或用户（回调 `extras.commit` 留痕）。功能与质量双通过结论不受影响。

## 9. S1 集成验收记录（2026-12-08 · 节点 n16 · 判据 5 + 判据 1-S1）

**结论：verdict = done（confidence 0.86）**——判据子集机械面全绿；真实首启对话询问与整轮 fork-join 生成属 UX 运行时，登记为人工核对项（§9.4）。QA 只读验收：未读 `design/`、未改业务代码/归档文档、未 git 操作。

### 9.1 判据 5（首次启动初始化）

| 可检验点 | 证据 | 用例 |
|---|---|---|
| 无配置行 → 未初始化 + 询问信号 | 隔离根 `state=uninitialized, initialized=false, needsInitialization=true`；Preflight exit 0（视同 off） | TC-005/005b/080/095 |
| 拒绝 → 不装/不报错/零落盘/下次仍询问 | 解析前后候选 `policy.json` 数 = 0；两次解析均 uninitialized | TC-085 |
| 同意 → 4 skill 就位 + pinned_ref 回写 + 策略 off | 真实仓 `.rdd/design-skills/installed/` 四 skill 就位、`lock.json` 4 条 `pinned_ref` 与清单逐条一致、`policy.json` `mode=off`；隔离根两次安装 exit 0、快照逐字节一致 | TC-105/105b/105c/105d + 实查 |
| 初始化后再启动不再询问 | 真实仓 Resolve `state=off, initialized=true, needsInitialization=false` | TC-090 |
| 会话不自动发现 | `.agents/skills`/`.opencode/skills`/`.claude/skills` 不存在；`$DSH_HOME/skills` 仅 rdd-*；本会话 skill 目录无设计 skill | TC-115 + 实查 |
| 幂等 + 不自动运行 | 本地裸仓库离线夹具两次执行快照一致；全仓自动执行面命中 0 | TC-105/110 |
| fail-safe / fail-loud | 坏 JSON → `off + degraded + notice`；`on` 缺 impeccable → Preflight exit 2 点名 | TC-035/050/055/120 |

### 9.2 判据 1（S1 范围：off = 现状零改动）

- **派遣单逐字一致**：当前「UX 派遣单」围栏块 vs `fixtures/brief-baseline.md` 规范化后 SHA256 相同（`F552879D…FD352CC`）、diff 0 行（TC-001 + 字节比对）。
- **生效值零激活**：真实仓 off 态 `effective` 三时刻全空；on 态（隔离根）取 `ui-ux-pro-max / frontend-design / impeccable`，`Layers` 可读（TC-010/015/070）。
- **manifest 无新增必填字段**：schema variants 7 键 = 基线；模板过滤仍 `v && v.src`、无 `v.skill` 强制（TC-002/003/004）。
- **门零拒收零重做**：#4 未交付，按判据原文顺延 S2/S3 复验。

### 9.3 执行矩阵

`-Mode full`：**38/38 断言、0 skip、哨兵 4/4、exit 0**；`-Mode baseline`：4/4 + 哨兵 4/4；交付自测 19/19、9/9；`code-metrics` 7 个 `.ps1` 违规 0、exit 0。

### 9.4 残余项（不阻塞机械面判定）

1. 真实首启"对话询问"呈现形态 → UX 会话人工确认（机械锚 + 接线已验，同 §6 张力 1）；
2. 真实 Stage 1 fork-join 整轮生成未执行（QA 不生成视觉稿）→ 零改动由模板字节一致 + effective 全空 + 静态锚证明，生成冒烟归整体验收；
3. 提交未执行：工作树跨归档混合 → 范围裁决移交集成/结案（同 §8）；
4. 非阻塞：`cases.json` / `index.json` 的 `relatedCode` 仍列未实现的 `ux-skill-preflight.ps1`（并入 `ux-skill-policy.ps1`，适配层兼容）→ 下次维护校正。
