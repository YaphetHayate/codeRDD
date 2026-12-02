# 测试设计报告 — 配置中心「预设默认模型」两层观测与编辑

- **归档**：`2026-12-02-ops-dashboard-project-home`（任务 #3）
- **需求**：`requirements/preset-models-config.md`（AC-1..AC-8 + 边界与异常）
- **整体判据**：`requirements/overview.md#整体验收判据` 第 4 条
- **QA 时机**：任务 `phase=DESIGN` → 时机一（测试先行）；本会话不启动实现、不做代码质量检查、不 git 提交
- **功能归属**：新建 `ops-dashboard-preset-models`（口径锚关联既有 `preset-default-model`、页面壳关联 `ops-dashboard`）
- **套件入口**：`node .rdd/tests/ops-dashboard-preset-models/preset-models-config-qa-verify.mjs`（退出码 0=无 FAIL）

## 1. 功能识别与用例资产

| 项 | 结论 |
|----|------|
| 主触发功能 | `ops-dashboard-preset-models`（新增；配置中心第 9 个模块的观测与两层写面） |
| 复用/锚定 | `preset-default-model`（`dsh/shared/preset-models.ts` 单源解析器：条目形态/default 哨兵/整条覆盖/未知忽略/fail-loud）；`ops-dashboard`（配置页既有模块与非回归面） |
| 现有用例库 | `preset-default-model/cases.json` 34 active；`ops-dashboard/cases.json` 35 active——本功能不复用其 TC 编号，另起 `TC-001..TC-112`（步长留空） |
| 本次用例数 | 37（P0 13 / P1 19 / P2 5），全部 `added` |

## 2. 需求 → 用例覆盖矩阵（无未覆盖项、无孤立用例）

| 验收标准 | 用例 | 覆盖状态 |
|----------|------|----------|
| AC-1 模块存在 + 用户级/项目级分区 + 条目 + 文件绝对路径 | TC-010（模块/两路径）· TC-011（三形态条目）· TC-012（用户级缺失）· TC-001/TC-002/TC-003（页面壳与只读不变量回归） | ✅ 正向 + 边界 |
| AC-2 合并视图有效值+来源；项目级整条覆盖 | TC-020（10/10 预设来源）· TC-021（整条覆盖、不继承 effort）· TC-022（default 与未配置可区分）· TC-023（未配置=跟随部署默认）· TC-111（单源合并口径锚） | ✅ 正向 + 边界 + 口径锚 |
| AC-3 两层可编辑保存；下一次拉起即新值 | TC-060（项目级保存+可解析）· TC-061（用户级保存）· TC-062（保存后引擎现读即新值、无缓存）· TC-063（编辑既有条目）· TC-112（拉起证据行「预设模型: … 来源: …」存在） | ✅ 正向 + 边界 |
| AC-4 非法输入拒绝：字段级错因 + 绝对路径 + 原文件字节不变 | TC-070 provider · TC-071 model · TC-072 reasoningEffort · TC-073 fallback 非对象 · TC-074 fallback 内层 · TC-075 非路由非 default · TC-076 请求体非 JSON · TC-100 与单源解析器 8 样本判定一致 · TC-110 解析器口径锚 | ✅ 全部非法形态（两条反向） |
| AC-5 文件本身非法：非法+路径+错因，不静默当空 | TC-030（项目级）· TC-031（用户级，不拖垮另一层） | ✅ 异常双覆盖 |
| AC-6 只改被编辑条目；未知 id/键保留并标注忽略 | TC-040（忽略标注）· TC-080（项目级保留）· TC-081（用户级保留）· TC-082（未知 id 跨保存留存 + 解析器告警） | ✅ 正向 + 边界 |
| AC-7 用户级不存在可新建；已存在绝不静默覆盖 | TC-090（新建）· TC-091（不覆盖） | ✅ 正向 + 反向 |
| AC-8 影响范围告知；不做模型可用性强断言 | TC-050（本机所有项目 vs 当前数据根）· TC-051（无「模型不可用」判定） | ✅ 正向 + 反向 |
| 边界与异常（并发写/写失败不破坏原文件；读不到活模型目录不阻断合法保存） | TC-095（并发写后文件仍可解析、无 tmp 残留）· TC-096（目标不可替换时拒绝且路径不被破坏）——映射 AC-9（需求「边界与异常」行） | ✅ 边界 + 异常 |

反向检查：37 条用例 `acceptance` 均非 null（无孤立用例）；每条验收标准至少一条正向 + 一条反向/边界（AC-1/2/3/4/6/7/8 均满足，AC-5 为纯异常面、AC-9 为纯边界面，符合其语义）。

## 3. 测试层级与形态

- **层级**：HTTP/SSR 黑盒（真实 `startServer` + 临时数据根 + 临时端口）+ 文件字节级断言 + 直接 import 单源解析器（Node 24 类型剥离）做口径对照。不 mock 被测算子。
- **测试先行三约束**：
  1. **绑行为契约**：模块/分区/合并视图用需求语义词族定位（`预设默认模型` / `用户级` / `项目级` / `未配置` / `跟随部署默认` / `被引擎忽略` / `来源` / `有效值` / `default`），不预设 DOM 结构、端点名或载荷形态；
  2. **实现侧入口隔离**：写端点与提交载荷形态全部收敛在 `preset-models-adapter.mjs`。auto 模式从 SSR HTML / `static/app.js` 抽取含 `preset` 的 `/api/config/*` 端点，并以「探针条目是否真的落盘」判定绑定；验证会话若发现设计形态不同，只改适配层（或传 `makeExplicitContract`），套件主体零改动；
  3. **实现缺席可跑**：未探测到模块 → observe+save 两组 31 条 SKIP 并注明「待 DEV 交付」；同命令在实现落地后复跑自动激活。
- **用户级写面隔离（安全硬约束）**：`USERPROFILE`/`HOME` 指向临时目录后才 import 看板模块；套件前后对真实 `~/.rdd/preset-models.json` 取 sha256 比对，漂移即退出码 2。

## 4. 出厂自检与先行形态干跑（2026-12-02）

| 检查 | 结果 |
|------|------|
| 语法级可解析 | `node --check` 两个文件均通过 |
| 解析器 import 探针 | `dsh/shared/preset-models.ts` 可直接 import（Node v24.22.3 类型剥离；仅无害 `MODULE_TYPELESS_PACKAGE_JSON` stderr 警告） |
| 干跑（实现未交付） | `total=37 pass=6 fail=0 skip=31`，退出码 0；重复运行结果一致且无临时目录残留 |
| 通过项 | TC-001/002/003（既有页面壳非回归、只读不变量、`/api/config` 信封）+ TC-110/111/112（单源解析器口径锚、合并语义、拉起证据行） |
| 跳过项 | TC-010..051（12 条观测面）+ TC-060..100（19 条写面）= 31 条，与「待 DEV 交付面」一致 |
| 噪声归一化 | 夹具时间戳为固定 ISO 串；只断言 `generatedAt` 类型不断言值；只读不变量比较文件字节而非响应字节 |
| 真实用户文件 | 未被创建/修改（安全守卫通过） |

## 5. 验证期（时机二）激活须知

1. 先跑本套件：若模块已交付，observe 组自动激活；save 组查看 `INFO save-probe` 行。
2. 若 `save-probe` 显示「适配层未绑定」，按 CTO 设计在 `preset-models-adapter.mjs` 的 `PAYLOAD_CANDIDATES` 补候选，或直接以 `makeExplicitContract({endpoints:{user,project}, buildPayload})` 注入——**不得改套件主体断言**。
3. 定位器说明（可在验证期修正，属 locator 修正而非基线弱化）：模块容器按 `config-module|ops-module` 标记的 `<details>` 定位；合并视图行取「含来源标注（项目级/用户级）的 id 窗口」，最后一处为合并行。若实现采用不同 DOM 组织，只允许调整定位启发式；断言语义（需求词族）不得弱化。
4. `TC-062` 以「引擎 `loadPresetModels` 现读即新值」代理 AC-3 的「下一次拉起即新值」；真实拉起证据行形态由 `TC-112` 静态锚定（完整拉起行为归 `preset-default-model` 套件）。
5. AC-3 的「无需重启 DSH」在本套件体现为：无进程内缓存（外部改写后二次现读）——验证期不得以重启后生效充数。

## 6. 双写归档

- 功能用例库：`.rdd/tests/ops-dashboard-preset-models/cases.json`（37 active，写后自检：JSON 合法、枚举合法、TC 无重复、P0/P1 均有 expected）
- 功能清单：`.rdd/tests/index.json` 新增 `ops-dashboard-preset-models`（activeCount=37）
- 归档增量：`.rdd/changes/archive/2026-12-02-ops-dashboard-project-home/tests/cases.json`（37 条 `added`）