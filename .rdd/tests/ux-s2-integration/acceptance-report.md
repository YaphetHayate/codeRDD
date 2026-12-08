# [集成验收·S2] QA 阶段验收报告（#2 派遣简报升级 × #4 视觉稿规则门）

- **节点**：n19（parent n15 [分段验收] / role=qa / duty=qa / kind=stage_acceptance / segment=1）
- **运行**：deliver-2026-12-07-ux-design-skill-injection（goal-tree bridge run）
- **归档**：2026-12-07-ux-design-skill-injection ／ 阶段 S2 ／ 任务 #2 + #4 ／ 依赖 #1
- **需求真源**：`requirements/dispatch-brief-upgrade.md`（验收 1–7）、`requirements/mockup-rule-gate.md`（验收 1–7）、`requirements/skill-integration-policy.md`（验收 1/5/6）、`requirements/overview.md`（整体验收判据 3 / 4）、`plan.json` S2 `acceptance_point`
- **时间**：2026-12-08
- **模式**：桥接 run 阶段验收（测试执行 + 验收）；**未读 `design/`**、未改业务代码 / 归档需求与设计文档、未执行 git 操作。

## 1. 结论

**verdict = done / confidence = 0.87**——S2 验收判据子集（判据 4 差异化保持 + 判据 3 门兜底分级处置）在机械可断言面**全部通过**，且 #1 → #2 → #4 → 交付门 G5 的跨任务接缝被同一套连续切片实证：

| 证据面 | 结果 |
|---|---|
| 新增 S2 集成验收套件（19 TC / 19 断言） | **19/19 PASS，0 skip；哨兵 8/8；exit 0** |
| 任务级回归：#1 ux-skill-policy | 38/38 + 哨兵 4/4；exit 0 |
| 任务级回归：#2 ux-dispatch-brief | 39 断言 / 21 TC，0 fail 0 skip；exit 0 |
| 任务级回归：#4 ux-mockup-gate | 23/23 + 哨兵 4/4；exit 0 |
| D20 token 增幅 S2 实测留证（字符代理） | 注入增量均值 **1349** 字符；相对幅 **2.89%**（≤50%） |

「真实 UX 会话跑一轮 fork-join」「用户在对比页目测 A/B/C」「真实 `ask_user_question` 升级呈现」属运行时人工项，本节点记录为人工核对项（§6），不冒充通过。

## 2. 执行矩阵

| 套件 / 检查 | 命令（cwd = 仓根） | 结果 |
|---|---|---|
| S2 集成验收（本阶段） | `powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-s2-integration/ux-s2-integration-acceptance.ps1 -Mode full` | **19/19 PASS；哨兵 8/8；exit 0** |
| #1 任务级回归 | `... .rdd/tests/ux-skill-policy/ux-skill-policy-qa-verify.ps1 -Mode full` | 38/38；exit 0 |
| #2 任务级回归 | `... .rdd/tests/ux-dispatch-brief/ux-dispatch-brief-qa-verify.ps1 -Mode full` | 39 断言 / 21 TC；0 fail；exit 0 |
| #4 任务级回归 | `... .rdd/tests/ux-mockup-gate/ux-mockup-gate-qa-verify.ps1 -Mode full` | 23/23；exit 0 |

证据文件（本会话产物，均在 `.rdd/tests/ux-s2-integration/`）：
- `acceptance-run.log` — 集成套件逐条 PASS/FAIL + 哨兵输出；
- `acceptance-run.json` — 逐 TC 结果 + token 度量（`metrics`）；
- `regression-suites.log` — 任务级三套件复跑摘要。

**探针可信性**：「三路简报」由真实 `Resolve` / `Layers` 输出 + 「默认方向定义库」字段按 dispatch 模板拼装为**机械夹具**（形态诚实声明见套件头注释）。哨兵先证明探针本身可信：BOM / 中文契约字面量 / 违规范本缺陷标记 / 合规反向对照 / 真实 CLI 与真相源在盘 / 方向定义库可解析且主变量互异 / cases.json 与套件 id 一一对应。

## 3. 判据 4（#2：开启后三路方向稿仍各有侧重，简报无冲突美学立场）

| 可检验点 | 证据 | 结论 |
|---|---|---|
| 三路简报均含「设计决策」段（布局/焦点/品牌调性各 ≥1 + 依据） | 真实 Layers `think` 4 行驱动；三路决策行齐全、具体非占位、每条 ≤120 字符 | ✅ TC-503 |
| 三路简报均含「工艺规则」段且逐条可追溯 #1 分层真相源 | frontend-design `craft∧inject` 9 条；三路段内 `[ID] text` 与 Layers 输出逐字一致、顺序不变、条数相等 | ✅ TC-504 |
| 工艺段是共享常量、方向仍是唯一变量 | 三路「工艺规则」段逐字相同；「设计决策」段两两不同 | ✅ TC-505 / TC-506 |
| A/B/C 主变量可区分（机械代理锚） | 三方向主变量 / 差异化关键句各 3 个唯一值；三路决策互异 | ✅ TC-506 |
| 方向 C（体验优先）简报无「禁渐变」类美学立场规则 | 美学层 inject 3 条不进工艺段（id 与 text 均未泄漏）；C 简报无禁渐变措辞且自身保留渐变声明 | ✅ TC-507 |
| 注入预算可机械执行 | 每路增量 ≤1800、工艺段 ≤1300、决策段 ≤500 字符；记录层 craft∧inject 9 条 ≤25 / 732 ≤2000 字符 | ✅ TC-508 / TC-502 |
| token 增幅 S2 实测一次（D20） | 整次调用字符代理：on 1806 / off 458 / 增量 1349 / 产出代理 46260（归档真实视觉稿字符中位数）→ 相对幅 **2.89%** | ✅ TC-519 |
| manifest / final-index 每条留痕 | 三 variants + 三 mockups 的 during_generation / pre_brief / rulesets / source 与 Resolve **同源同值**；7/6 基线键全在 | ✅ TC-509 |
| 旧 schema 消费方不报错 | 旧记录（无 skill）可解析；gallery 过滤仅 `v && v.src`，不以 `v.skill` 为必需/真假分支 | ✅ TC-510 |

## 4. 判据 3（#4：门兜底——拒收定位 → 自动重做 ≤1 → 升级用户；软规则仅警示）

| 可检验点 | 证据 | 结论 |
|---|---|---|
| 汇聚后门自动运行且与 #2 留痕共存 | on 态对 manifest variant 跑门：写 sidecar + 同级 `gate` 块（verdict=reject / ruleset_version=1.0.0），**skill 留痕签名前后不变** | ✅ TC-511 |
| 违规稿 → 门拒收并定位 | 夹具同时含 Lorem ipsum 与缺 hover：exit 3、整体 reject、H-01 + H-02 均 reject，全部非通过条目带行号/元素定位 | ✅ TC-512 |
| 携违规报告自动重做恰 1 次，仍不过升级用户 | `auto_redo` 后 attempt=1、verdict=reject、escalate=true、redo_brief 含两条规则 ID；第三次 `auto_redo` 被 `AUTO_REDO_LIMIT` 机械拒绝（exit≠0），sidecar `auto_redo_count` 仍为 1 | ✅ TC-513 |
| 软规则仅警示不阻塞 | 渐变文字稿 verdict=warn、exit 0、reject=0、S-08 带定位 | ✅ TC-514 |
| 合规稿 / off 态 / 未初始化态 | 合规稿 pass；off 态 baseline warn、exit 0、reject=0、无重做、manifest 字节不变；未初始化态 skip、零 sidecar、manifest 字节不变 | ✅ TC-515 / TC-516 |
| 同一稿两门结论不矛盾（G5 单向引用） | 同目录三 sidecar：未裁决拒收 → 交付门拒（附 H-01 等 ID）；`SetResolution accepted` → 放行归零；off sidecar → 忽略 | ✅ TC-518 |
| 失败安全：on 态缺必需 skill / 零规则 | 缺 impeccable → 门 exit 2 + `POLICY_RESOLVE_FAILED`（不静默降级）；`OverrideSkill=impeccable` → Layers craft∧inject=0，可机械判定 #2 零规则 fail-loud 前置 | ✅ TC-517 |

## 5. 切片运行记录（隔离根 + 真实 CLI，2026-12-08）

隔离根由「4 skill 安装入口 + 分层记录 + 规则清单 + policy.json（on/off/未初始化）」组成；所有 CLI 经子进程执行，环境 `RDD_PROJECT_ROOT` 指回隔离根。主体链路：

```
A. on 态 Resolve : state=on effective=ui-ux-pro-max / frontend-design / impeccable
   Layers craft∨inject: 9 条 / 732 字符；Layers think(pre_brief): 4 条
   三路机械夹具简报: 设计决策(4 行) + 工艺规则(9 行) + 生成指令/约束
   → 工艺段逐字一致 / 决策段互异 / 方向 C 无美学泄漏 / 注入增量 1349 字符
B. manifest(variants)+final-index(mockups): 每条 skill 留痕与 Resolve 同源同值；旧 schema 夹具可解析
C. 门（on）对 direction-b（Lorem+缺 hover）: exit 3 / verdict=reject / H-01,H-02 + 行号
   → gate 块写入 manifest variant b；skill 留痕不变；sidecar 在盘
   → auto_redo: attempt=1 / escalate=true；再次 auto_redo: AUTO_REDO_LIMIT（机械上限）
   → direction-c（渐变文字）: warn / exit 0；direction-a（合规）: pass / exit 0
D. off 态: verdict=warn / policy.mode=baseline / reject=0 / 无重做 / manifest 哈希不变
   未初始化态: verdict=skip / reason=uninitialized / 零 sidecar / manifest 哈希不变
E. G5: 未裁决拒收定稿被交付门拒（附 H-01）；accepted / off 放行；裁决后 problems=0
```

## 6. 残余项与移交（不阻塞本节点判定）

1. **真实 Stage 1 fork-join 整轮生成未执行**（QA 不生成视觉稿、不写 `design/mockups/`）。本节点以「#1 真实 CLI 输出 → #2 简报两段机械拼装 → manifest/final-index 留痕 → #4 真门分级处置 → G5 单向一致」证明接缝；真实生成与三方向画面对比归整体验收/UX 运行时人工核对。判据 4 的「用户在对比页能区分 A/B/C」属 plan 已登记的 tree_adjudicated 目测项（风险 P3），机械锚（主变量/关键句/决策互异）已由 TC-506 覆盖。
2. **真实 `ask_user_question` 升级呈现**：分级处置的机械链路（拒收 → 重做 ≤1 → escalate=true → 再试被拒）已验证；会话内弹问属 UX 运行时，归人工确认。
3. **D20 token 口径为字符代理**：dsh 本会话无 usage 可读；按决策声明以「输入 + 产出」字符代理，产出取归档真实视觉稿 HTML 字符中位数（46260）。相对幅 2.89% 远低于 50%，且每路注入增量 ≤1800 / 工艺段 ≤1300 的机械预算同时成立。
4. **off 态足迹口径**：S2 设计汇聚审查 cross_design ② 已提示——#4 off 态默认仍跑警示基线（归档多一个 sidecar / 一行会话摘要，`rule_gate.warn_when_off=false` 可关），与判据 1「一切与现在一模一样」的字面阅读存在张力；按验收可检验形态三条机械检查（简报逐字一致 / manifest 无新增必填字段 / 门零拒收零重做）判定为通过，已按审查建议采纳机械口径。
5. **文档枚举滞后（advisory，非阻塞）**：`rdd-ux/references/execution-strategy.md` 收尾门枚举仍写 G1+G2，未含 G5；`rdd-ux/SKILL.md` L193 已完整写 G1–G5 且 G5 契约可执行（TC-518 机械验证）。建议下次维护 touch 同步 execution-strategy。
6. **规则清单人工审阅状态**：`mockup-rule-gate.json` 的 `reviewed_by=pending-user-review`（#4 已交付即如此），清单增删需人工审阅，属产品侧待办，非实现缺陷。
7. **提交未执行**：工作树跨归档混合（本归档 `mockup-generation.md` / `SKILL.md` / `.rdd/tests/index.json` 等共享文件含他归档改动，且当前分支属另一特性 `feat/goal-tree-tree-visual`）；按 tips `20261207T190605Z-QA-8de3` 不整文件 add、不 stash 硬拆，提交范围裁决移交集成/结案或用户。

## 7. 边界声明

- 未读取 `.rdd/changes/archive/2026-12-07-ux-design-skill-injection/design/`（CTO 设计文档）；
- 未修改业务代码（`rdd-engine/scripts`、`rdd-ux/*` 等）与归档 `requirements/`、`design/`；
- 仅新增/更新 QA 测试资产：`.rdd/tests/ux-s2-integration/`（套件 + 夹具 + 结果 + 本报告）、`.rdd/tests/index.json` 的 feature 登记、归档 `tests/cases.json` 增量；
- 未 `git add` / `git commit` / `git push`；未改 `task.json` 路由（桥接 run 由规划者驱动）。