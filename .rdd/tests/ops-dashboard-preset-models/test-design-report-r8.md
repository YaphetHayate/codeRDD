# 测试设计报告 —「预设默认模型编辑交互改造」（R8 / 任务 #4）

- **归档**：`2026-12-02-ops-dashboard-project-home`
- **需求**：`requirements/preset-models-edit-interaction.md`（验收标准 1–16；整体判据 `requirements/overview.md` 第 5 条）
- **QA 节点**：`n22`（DESIGN 阶段 · 测试先行形态）
- **功能归属**：`ops-dashboard-preset-models`（复用 #3 功能用例库，TC 编号续编 `TC-200..TC-234`）
- **套件**：
  - `.rdd/tests/ops-dashboard-preset-models/preset-models-interaction-qa-verify.mjs`
  - `.rdd/tests/ops-dashboard-preset-models/preset-models-interaction-adapter.mjs`（测试先行适配层）
- **用例库**：`.rdd/tests/ops-dashboard-preset-models/cases.json`（38 → 65 条 active，本次新增 27 条）

> 模式判定：任务 `phase=DESIGN` → **时机一（测试先行）**。本会话只做测试设计 + 先行形态测试代码 + 双写归档；
> 不做代码质量检查、不 git 提交、不等待 DEV 实现落地。

---

## 一、功能归属与历史用例

| 需求 | 功能 | 类型 | 说明 |
|------|------|------|------|
| R8 编辑交互改造（枚举+自定义、原文编辑器、应用校验） | `ops-dashboard-preset-models` | 复用 | #3 已建库 38 条 active（TC-001..TC-112）；本需求是同一模块的编辑交互演进，不新建功能 |

- 复用 #3 的口径锚（`dsh/shared/preset-models.ts` 单源解析器）、写面（`readers/preset-models.mjs`）与行内保存端点语义；
- 未废弃任何既有用例：R8 验收 16 明确要求 #3 验收 1–8 回归成立，既有 38 条保持 active 作为回归基线。

## 二、测试要素提取

| 来源 | 要素 | 落点 |
|------|------|------|
| 验收 1 | 四字段枚举+自定义控件、选中回填、自定义仅格式校验 | TC-200 / TC-201 / TC-202 |
| 验收 2 | 三源候选：绝对路径 + 读取状态（已读取 N provider / M 模型 · 不存在 · 解析失败+原因）、三态如实、空 patch 层诚实说明 | TC-210 / TC-211 / TC-212 |
| 验收 3 | provider → model 联动（数据契约，客户端据此过滤） | TC-203 |
| 验收 4 | 现值未命中候选时显示「自定义」且原值不丢、不被改写 | TC-204 |
| 验收 5 | 候选来源标注；非 DSH 非阻断提示；可选择可保存 | TC-215 |
| 验收 6 | 密钥零暴露（页面 / 接口 / 日志 / 错误信息） | TC-214 |
| 验收 7 | 单源缺失/不可读降级：标不可用+原因，编辑器照常可用 | TC-213 / TC-217 |
| 验收 8 | 同一校验门；来源非法值（空 model id）不得经枚举提交 | TC-216（+ TC-202 既有门回归） |
| 验收 9 | 两层独立原文编辑器入口 + 常驻绝对路径 + 影响范围 | TC-220 |
| 验收 10 | 预填磁盘原文；文件非法时同样可用；文件不存在预填空（新建语义） | TC-221 / TC-234 |
| 验收 11 | 应用时校验：JSON 语法（位置/行号）+ 字段级 JSON 路径；非法不落盘；警告不阻断 | TC-222 / TC-223 / TC-224 |
| 验收 12 | 原子写、2 空格缩进+尾换行、无 tmp 残留、刷新现读回填 | TC-225 / TC-226 |
| 验收 13 | 基线一致性：期间被改写 → 拒绝 + 提示重新加载 | TC-227 |
| 验收 14 | 原文应用与行内保存同一解析器镜像（契约测试） | TC-228（+ TC-225 落盘格式） |
| 验收 15 | 写面不扩大；下一次拉起现读即新值 | TC-229（+ TC-231 只读不变量） |
| 验收 16 | #3 验收 1–8 回归；无 JS 基线不退化、不出假入口 | TC-230 / TC-231 / TC-232 |
| 用户场景 1–4 | 零手输切模型、自定义兜底、整文件一次改多处、非法文件就地修复 | TC-203/215、TC-201、TC-223/225、TC-221/222 |
| 边界与异常 | 来源格式漂移、DSH patch 为空、三源全缺失、写失败、并发基线 | TC-217、TC-212、TC-213、TC-226、TC-227 |

## 三、测试层级与先行形态

| 层级 | 内容 | 说明 |
|------|------|------|
| SSR 行为面 | `/config` 页面文本（模块内三源状态区、原文入口、影响范围、非 DSH 提示） | 需求要求「页面可见」，不绑具体 DOM 结构 |
| 数据契约面 | JSON 数据岛中的候选 provider→models 分组、现值保留 | 客户端联动的必要数据；适配层归一化四种候选形状 |
| 接口行为面 | 原文应用端点（校验/原子写/基线/口径一致/写面） | 端点与载荷形态全部隔离在适配层 |
| 文件可观测面 | 文件字节、缩进/尾换行、tmp 残留、树快照、单源解析器判定 | 客观判据，不猜实现 |

先行形态三约束的落实：

1. **绑行为契约，不绑实现形态**：断言锚定需求语义词族（DSH / OpenCode / Claude Code / 已读取 / 文件不存在 / 解析失败 / 非 DSH 路由 id / 编辑原文 / 自定义 / 被引擎修改），端点路径、载荷字段名、数据岛形状、三源 YAML/JSONC 夹具形状全部集中在 `preset-models-interaction-adapter.mjs`，验证会话只改适配层。
2. **实现缺席时套件可跑**：`/config` 未出现三类来源绝对路径 → R8 面整组 `SKIP`（22 条），同命令在交付后自动激活；今日应绿的 5 条（#3 回归 3 + 自定义保存 2）保持 PASS。
3. **出厂自检**：语法 `node --check` 通过；干跑留证（见第七节）；噪声归一化——夹具时间戳为固定文本，不断言 `generatedAt`，只比较文件字节与归一化 JSON。

## 四、新增用例清单（27 条）

| TC | 标题（简） | 类型 | 优先级 | 验收 |
|----|-----------|------|--------|------|
| TC-200 | 四字段枚举+自定义控件、显式「自定义…」项 | positive | P0 | AC4-1 |
| TC-201 | 自定义手输非候选值可保存（仅格式校验） | positive | P1 | AC4-1 |
| TC-202 | 自定义路径空 provider 仍被既有校验门拒绝 | negative | P1 | AC4-1 |
| TC-203 | provider→models 分组；zhipu-coding 只挂自身模型 | positive | P1 | AC4-3 |
| TC-204 | 现值未命中候选时原值保留、不被清空/改写 | positive | P1 | AC4-4 |
| TC-210 | 三源标签+绝对路径+读取状态+候选值 | positive | P0 | AC4-2 |
| TC-211 | 有效/不存在/解析失败三态不互相冒充 | negative | P0 | AC4-2 |
| TC-212 | DSH patch 层为空显式说明（不静默空列表） | boundary | P1 | AC4-2 |
| TC-213 | 三源全缺失降级：标不可用、编辑器可用、保存不阻断 | negative | P1 | AC4-7 |
| TC-214 | 密钥零暴露（页面/接口/日志/错误信息） | positive | P0 | AC4-6 |
| TC-215 | 来源标注 + 非 DSH 非阻断提示 + 可保存 | positive | P1 | AC4-5 |
| TC-216 | 来源空 model id 不进候选面；同值被门拒绝 | negative | P1 | AC4-8 |
| TC-217 | 单源损坏只影响自身，其它源与编辑器不受影响 | exception | P1 | AC4-7 |
| TC-220 | 两层原文入口 + 绝对路径 + 影响范围 | positive | P0 | AC4-9 |
| TC-221 | 预填磁盘原文（含非法文件时预填原文） | positive | P0 | AC4-10 |
| TC-222 | 非法 JSON：位置/行号+路径+字节不变 | negative | P0 | AC4-11 |
| TC-223 | 语义非法字段级定位；`default` 合法 | negative | P0 | AC4-11 |
| TC-224 | 未知键/未知 id 警告不阻断；页面仍标「被引擎忽略」 | positive | P1 | AC4-11 |
| TC-225 | 合法应用：2 空格+尾换行、刷新读回新值 | positive | P0 | AC4-12/14 |
| TC-226 | 写失败拒绝、原对象不破坏、无 tmp 残留 | exception | P1 | AC4-12 |
| TC-227 | 基线不一致拒绝 + 提示重新加载 + 文件不变 | negative | P0 | AC4-13 |
| TC-228 | 原文应用与行内保存判定一致（三方矩阵） | positive | P0 | AC4-14 |
| TC-229 | 只写该层文件；下一次拉起现读新值 | positive | P1 | AC4-15 |
| TC-230 | #3 基线：模块/两分区/合并视图/路径 | positive | P1 | AC4-16 |
| TC-231 | 只读不变量（预设文件 + 三源文件零漂移） | positive | P1 | AC4-16 |
| TC-232 | 无 JS 基线：SSR 可读、无可用假入口 | boundary | P1 | AC4-16 |
| TC-234 | 用户级文件不存在时新建：只写提交内容 | positive | P1 | AC4-10 |

## 五、覆盖率追溯矩阵（验收标准 → 用例）

| 验收 | 正向 | 反向/边界 | 状态 |
|------|------|-----------|------|
| AC4-1 枚举+自定义 | TC-200、TC-201 | TC-202 | ✅ 正+反 |
| AC4-2 候选来源/状态 | TC-210 | TC-211、TC-212 | ✅ 正+反+边界 |
| AC4-3 联动 | TC-203 | —（模型过滤在客户端，数据契约已锁） | ⚠️ 仅数据契约 |
| AC4-4 现值不丢 | TC-204 | TC-204（候选面不含原值） | ✅ 正+边界 |
| AC4-5 来源标注/非阻断 | TC-215 | —（提示文案 + 可保存双断言） | ✅ 正 |
| AC4-6 密钥零暴露 | TC-214 | TC-214（含解析失败路径） | ✅ 正+异常路径 |
| AC4-7 来源降级 | TC-213 | TC-217 | ✅ 正+异常 |
| AC4-8 同一校验门 | TC-216 | TC-202、TC-216 | ✅ 正+反 |
| AC4-9 原文入口 | TC-220 | —（路径/影响范围双断言） | ✅ 正 |
| AC4-10 预填/新建 | TC-221、TC-234 | TC-221（非法文件） | ✅ 正+边界 |
| AC4-11 应用校验 | TC-224 | TC-222、TC-223 | ✅ 正+反 |
| AC4-12 落盘/原子写 | TC-225 | TC-226 | ✅ 正+异常 |
| AC4-13 基线一致性 | TC-227 | TC-227 | ✅ 反 |
| AC4-14 口径一致 | TC-228 | TC-228（非法样本） | ✅ 正+反 |
| AC4-15 写面不扩大 | TC-229、TC-231 | —（树快照差异） | ✅ 正 |
| AC4-16 回归/无 JS | TC-230、TC-231、TC-232 | TC-232（假入口） | ✅ 正+边界 |

孤立用例：0（27 条全部映射到 AC4-1..16）。

## 六、夹具与安全隔离

- **三源夹具**（写入临时 HOME，绝不触碰真实 `~/.dsh` / `~/.config/opencode` / `~/.claude`）：
  - DSH：`~/.dsh/profiles/web/cordis.patch.yml` — 顶层 loader patch 数组 + `llm-pi-ai` 的 `providers` 字典（provider + models）；
  - OpenCode：`~/.config/opencode/opencode.jsonc` — `provider.<id>.models.<modelId>`，含 JSONC 注释；
  - Claude Code：`~/.claude/settings.json` — `env.ANTHROPIC_DEFAULT_{HAIKU,SONNET,OPUS}_MODEL`。
- **密钥零暴露夹具**：三源各含唯一假密钥（`apiKey` / mcp `Authorization` / `ANTHROPIC_AUTH_TOKEN`），断言页面、`/api/config`、服务端 stdout/stderr、解析失败页面均不出现。
- **用户级写面隔离**：import `server.mjs` 前把 `HOME`/`USERPROFILE` 指向临时目录；运行前后对真实 `~/.rdd/preset-models.json` 与真实三源文件做 sha256 快照，守卫失败退出码 2。
- **预设文件夹具**：临时数据根项目级 + 临时 HOME 用户级；含命中候选/未命中候选（`legacy-provider`）/非法文件/缺文件等多态。

## 七、干跑结果（出厂自检留证，2026-12-03）

```
$ node --check .rdd/tests/ops-dashboard-preset-models/preset-models-interaction-qa-verify.mjs
$ node --check .rdd/tests/ops-dashboard-preset-models/preset-models-interaction-adapter.mjs
（均退出 0）

$ node .rdd/tests/ops-dashboard-preset-models/preset-models-interaction-qa-verify.mjs
PASS  TC-230 / TC-231 / TC-232 / TC-201 / TC-202
INFO  dev-probe: 三类来源状态区 未交付（R8 面整组 SKIP）
SKIP  TC-200,203,204,210..217,220..229,234  （22 条，均注明「待 DEV 交付」）
SUMMARY total=27  pass=5  fail=0  skip=22
退出码 0
```

- `fail=0`：符合测试先行形态要求；
- `skip=22`：恰好等于待交付面（R8 新增 27 条 − 今日可验的 5 条），无漏挂/多挂；
- 既有 #3 基线同步复跑：`preset-models-config-qa-verify.mjs` → `total=38 pass=38 fail=0 skip=0`（R8 未落地前无回归）。

**适配层桩自检**（临时 stub 服务，非提交物）：`bindRawApplyContract` 成功绑定 `layer+text` 载荷并自动探测到基线字段（hash 形态）；`applyRawText` 合法应用 200、同基线二次应用 409 且文件不变；`normalizeCandidateSurface` 对扁平/来源分组/字典三种候选形状均正确归一。验证会话可直接复用该绑定逻辑。

## 八、验证会话（VERIFY）待办与风险

1. **适配层绑定**（若 DEV 交付形态与探测不一致，只改适配层）：
   - 原文应用端点候选：`preset-models-interaction-adapter.mjs#discoverPresetEndpoints` / `bindRawApplyContract`（载荷字段名矩阵、基线字段名矩阵）；
   - 候选数据岛形状：`normalizeCandidateSurface`（已兼容扁平/分组/字典；如实现用 SSR `<option>` 渲染需补 SSR 解析）；
   - 三源夹具形状：`dshPatchFixture` / `opencodeFixture` / `claudeFixture`（DSH 只在 `llm-pi-ai.providers`；若设计纳 `llm-deepseek` 需补夹具）。
2. **JS 客户端交互（选中回填 / 自定义切换 / 联动即时过滤）**：已验证——VERIFY 阶段新增真浏览器探针 `preset-models-interaction-browser-probe.mjs`（headless Edge + CDP，12/12 PASS），覆盖分组下拉、现值保留、联动过滤、自定义保存、原文预填/非法拒绝/警告不阻断/基线冲突/密钥零暴露。注意 headless Edge 须在 full-access/宿主终端跑（受限沙箱会拒绝命名管道），且浏览器子进程须继承**原始** HOME/USERPROFILE（隔离后的 HOME 会让 Edge 不写 DevToolsActivePort）。
3. **基线一致性字段语义**：适配层按「hash / 全文」两类候选值探测；若 CTO 设计用 mtime/revision 等其它形态，需在适配层补 `BASELINE_KEYS` / `valueFor`。
4. **来源读取性能/超时**（需求边界交 CTO）：本套件不断言具体超时值，只要求单源异常不拖垮页面（TC-217）。
5. **不测项**（需求明确排除）：来源文件写入、模型可用性预检、跨机同步、`reasoningEffort` 枚举、宿主活模型目录 HTTP/RPC 读取。

## 九、双写归档

- 功能用例库：`.rdd/tests/ops-dashboard-preset-models/cases.json`（65 active；新增 27 条，`sourceChange` = 本归档）
- 功能清单：`.rdd/tests/index.json`（`activeCount=65`，`testCode` 增补本套件、适配层与真浏览器探针）
- 归档增量：`.rdd/changes/archive/2026-12-02-ops-dashboard-project-home/tests/cases.json`（新增 27 条 `added` 记录）
- 本报告：`.rdd/tests/ops-dashboard-preset-models/test-design-report-r8.md`