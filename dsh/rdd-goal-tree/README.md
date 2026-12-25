# @coderrdd/dsh-rdd-goal-tree

## 桌面端需求分组

Goal Tree 0.14.1 起，插件在 DSH 桌面端的展开侧栏底部提供「需求分组」。点击箭头展开或折叠，点击组头或成员标题跳转。组头置顶优先，其余需求按最近活动排列。搜索会临时展开匹配组，清空搜索后恢复原来的折叠状态。折叠偏好保存在本机。

分组使用 `/rdd-lineage/list` 中的直接归属和 DSH 的完整会话列表，独立于宿主分页。新派遣的关系在下次刷新时可见（前台每 15 秒刷新）。跨工作区、空白、已归档、侧会话和子代理会话不参与分组。缺少可用组头的会话仍可通过宿主列表查找。没有有效组时隐藏入口。

DSH 桌面版 0.3.0-rc.5 保留原列表及其搜索、拖动和归档操作。Web 端的行内折叠由支持该能力的 DSH 宿主提供。

## 目标树

独立的 **DSH Profile Bundle**：把 rdd-engine 的 goal-tree 运行状态做成输入框上方的**只读状态条**（`conversation.input.dock` 插槽，order 30，排在 todo/goal/queue 之后）。双半边：

- **宿主半边**（exports `.`，经 `cordis.patch.yml` 插入插件行）：`inject ['webServer']`，注册 `GET /rdd-goal-tree/runs?cwd=<会话工作区>` 与 `GET /rdd-goal-tree/node?cwd=&run=&node=`（单节点详情，v0.12.0）；按 dsh 的项目根规则（向上找 `.git`）定位仓库，纯文件读取聚合 `.rdd/goal-trees/<run-id>/{manifest.json, state/tree.json, state/round-log.jsonl}`。
- **浏览器半边**（exports `./client`，经 package.json `dsh.client: {platform:'web'}` 进 boot graph，浏览器从 `/plugins/@coderrdd/dsh-rdd-goal-tree/client.js` 加载）：`ctx.slots.inject('conversation.input.dock')` 注册 `GoalTreeDock`；`useSessions` 取当前会话 cwd，fetch 轮询（15s + 可见性恢复），渲染运行徽章、轮次 x/y、节点预算、状态计数与可展开的节点树。

状态条读接口不写入节点、认领记录或报告账本。宿主插件另行监听文件工具，仅在唯一匹配任务认领时向 `state/changes/` 写入[变更记录](../../rdd-engine/references/task-changes.md)。可通过 `captureTaskChanges: false` 关闭。构建命令自动复制引擎模块，避免从项目工作区动态加载代码。

**大树收敛（始终可达）**：条带卡片限高 `max(260px, 100vh − 200px)`，树体限高 `min(40vh, 400px)`，树体/桥接内容在卡内独立滚动；树工具条（census + 全部收起/展开）在滚动区 `position:sticky` 吸顶，条带头部（收起整树开关）作为卡内固定行——无论树多大、滚到哪，「收起」控制都可见可点。`全部收起` 会真正收起每个分支（此前的 cycle-leftover 兜底会把被折叠子树当成孤儿重新渲染，已修）。

## Worker 结构化文档行（v0.4.0，node-doc-links）

桥接 run 节点的 `node.task` 由引擎 `New-NodeTaskText` 冻结模板合成（目标句 + 需求/设计文档指针 + 归档名）。宿主半边按同一模板把它**结构化分解**（`parseNodeTask`，与引擎侧 `Get-NodeTaskBrief` 同款正则）并 join 出绝对路径与存在性（`.rdd/changes/archive/<归档名>/` 下 stat），经 wire 的 `nodes[].docs` 透出：

```json
{ "goal": "完成「…」的 DEV 阶段（编码实现）。", "stage": "DEV", "duty": "（编码实现）",
  "requirement": { "rel": "requirements/x.md", "abs": "D:\\…\\requirements\\x.md", "exists": true },
  "designs": [ { "rel": "design/x-cto.md", "abs": "…", "exists": true },
               { "rel": "design/x-qa.md",  "abs": "…", "exists": false } ] }
```

Worker 底栏默认两行。第一行显示角色、节点、标题和状态，右侧有回报与目标树按钮。空间充足时补充项目目标、执行人和轮次。第二行显示任务目标或回报摘要，右侧通常显示三个快捷文件，超宽栏可显示五个并补充节点完成进度。非 UX 节点优先展示需求和关联的 `final.html`。窄栏自动缩减快捷入口和按钮文字。点击文件在当前会话右侧栏预览，未产出的文档不可点。旧任务缺少结构化文档时展示原任务文本。

回报命令、节点回报、目标树和文件列表共用展开区，一次只打开一项。文件与回报内容最高占窗口高度的 32%，上限 260px。Planner 在收起时汇总直交任务数和待回调数，展开后可滚动查看各任务结果。

## UX 节点设计稿（v0.14.0）

UX 会话标题栏右侧显示设计稿图标、名称和数量。标题行宽度不超过 460px 时只显示图标和数量。打开后，对比页排在最前面，候选稿按清单顺序编号，原型、流程图等标注类型。列表独立滚动，顶部保留当前节点和关闭按钮。提问占用输入区时仍可打开列表，选择文件后收起列表，在当前会话右侧栏预览，保留未提交的答案。按 Esc 可收起列表。交互脚本需要 DSH 开启 Coding Tools。如果对比页的相对路径 iframe 无法加载，可以直接点各候选方案。

底栏优先展示方案对比和候选稿，点击「设计稿」可按可用宽度分列查看全部设计稿。详情浮窗优先展示当前 UX 节点的设计稿。节点卡片、详情浮窗和标题栏使用相同的设计稿列表，按方案对比、候选方案、视觉稿、交互原型、流程图和分支预览分组。需求和本任务的 UX 附件默认折叠。归属优先取 `bridge.json` 的节点任务映射，缺失时按任务容器或唯一匹配的需求路径恢复。无法归属的共享稿不列入 UX 列表。

- 多任务对比页和清单放在 `design/mockups/tasks/<taskId>/` 下。清单只引用同目录 HTML。旧归档兼容 `index-<slug>.html`、`manifest-<slug>.json`、`mockup-<slug>.html` 和匹配 UX 附件的 `taskindex-<slug>.json`。单任务还兼容根目录对比页和清单。
- 原型按需求文件名精确匹配 `design/prototypes/<slug>.html`、A/B 版本、流程图及补充说明。分支按当前归档和工作区内的任务号关联，只展示有效草稿或已合并分支的 `preview.html`。分支预览可能从应用首页开始，列表显示所属模块。
- 多任务归档的整体终稿不进入个人候选列表。下游节点根据 `final-index.json` 中的任务关联打开共享 `final.html`，交接资格仍由引擎判断。

构建后运行 `node tests/ux-docs.mjs` 和 `node tests/ux-header.mjs`。后者使用 `DSH_CHECKOUT` 指向的 pnpm 依赖和本机 Edge，可通过 `BROWSER_CHANNEL` 切换浏览器。

> **v0.5.1（头部溢出修复）**：卡片头部行的 `id · 任务标题`（`.rdgt-run`）与轮次/runId 等元信息（`.rdgt-meta`）原为 `flex:none` 不可收缩、无省略号——长任务标题或长 runId 会把内容顶出卡片圆角框。两者改为 `flex:0 1 auto` + `min-width:0` + 单行省略号：空间不足时按需截断（完整任务文本仍在头部悬停 tooltip 里），不再溢出。

## /runs 慢响应根治（v0.6.0，plugin-perf 三层）

症状：条带轮询 `GET /rdd-goal-tree/runs` 慢到等不到应答（11 run × ~84 节点 ≈ 300+ 次串行 fs 操作 ≈ 3s/请求，条带 + liveness 探针 + watcher 扫描全都触发全量聚合）。三层修复（产物行为对客户端兼容：字段只增不减语义）：

1. **L1 并行化**（`aggregateOneRun`）：run 之间 `Promise.all`；run 内 manifest/tree/round-log/planner/claims 并发读；节点共享同一次聚合中的目录与清单读取。输出与串行管线一致（同视图、同排序、同容错）。
2. **L2 缓存 + liveness 捷径**：per-run 聚合缓存，键 = `manifest.json`/`state/tree.json`/`state/round-log.jsonl`/`state/planner.json`/`state/claims/*` 的 mtime+size 指纹（任一变化才重聚合），2s TTL 防抖 floor（窗口内直接复用缓存对象，零 stat）；从 v0.14.0 开始还检查归档任务、清单、工作区和产物目录的变化。点击设计稿时主动请求刷新，正常轮询周期为 15 秒。节点键 liveness 探针改直读 `state/claims/<node>.json` 副车（不再全量聚合）；`state/ledger.jsonl` 与统一决策账本 `decisions.jsonl` 每次现读（不进指纹，追加即生效）——决策账本自 planner-midrun-derive 起位于**归档根** `.rdd/changes/archive/<归档名>/`（旧 run 目录位置仅作 legacy 兜底），路径经该 run 的 `bridge.json` → `archive_rel` 解析：watcher 必须读引擎实际写入的同一份账本，否则 AutoMode 升级投递会静默断链。
3. **L3 载荷瘦身**：`/runs` 默认只返回摘要——run 级标量全保留（state/census/budget/updatedAt），节点只带 census 字段（`id/title/type/status/claimedBy/claimSessionId/blockedBy/parent/depth/role`，视图门控与树列表所需；`role` 是角色芯片 duty 缺失回退的源，必须随 slim 下发），重字段（task 全文/docs/verdict/confidence）仅「有**活跃** claim 会话的 run」（claim 副车会话在 agents 注册表存活——worker 视图要渲染；历史 claim/死会话的 run 一律 slim）或 `?run=<runId>` 详情表单返回；响应加 `detail: true|false` 标记。**老客户端仍可用**（所读字段全在，slim 节点只是树列表 tooltip 退化到标题）；新客户端对展开的 slim run 经 `&run=` 回填详情（`useRunDetail`，按 runId 校验防串树——旧宿主应答全量列表时安全降级）。

构建环境修复（挂账⑤）：包内 devDependencies 固定 `typescript@5.9.3` + `@types/node`（此前检出链回退到 DSH checkout 的 tsc 6.x，报 `baseUrl` 弃用），host tsconfig 加 `"types": ["node"]`。

## 空白血统会话残留清理（v0.11.0，stale-blank-lineage）

事故（2026-11-27）：DEV 会话做 "anchoring check" 探针时经 `/rdd-api session.create` 在**真实工作区**创建了一个带 `parentSessionId` 的会话，断言完头部就没再管——不发提示词、不归档。2.5 小时后用户在该工作区点「新会话」，dsh 的 `createInWorkspace` 把"工作区内第一个符合条件的空白成员"当作新草稿复用了它（Host 的 `reusable` 只查归档与成员关系，不看血统也不看标题），于是用户的新对话被写进这个探针会话：侧栏按 `header.parentSession` 把它折到那个旧 CTO 会话下面，标题沿用探针钉住的 "[DEV probe - safe to delete] …"。复用规则属于宿主，插件改不了；插件能做的是**不让工作区里留下可被收编的残留**。两件事：

1. **`session.archive`**（`/rdd-api`，`{sessionId, stopActivity?}`）：复刻宿主的归档动作（`workspaceController.archiveSession`），行离开复用候选集与侧栏，仍可取消归档恢复。宿主的拒绝保留稳定错误码（`workspace/session-active`、`session/not-found`）与 details 透传，不再折叠成 `internal`；探针、引擎与运维都走这一个口子收尾。
2. **残留清扫器**（`src/sweeper.ts`，默认开启，每 60s 一轮）：把血统存储（`rdd-lineage.json`）里记录时间超过 `staleBlankLineageMinutes`（默认 30）的会话逐个判定，**只归档从未被触碰的空白会话**——日志里没有 `turn/start`（指针从未投递），也没有任何复开标记（`session/end-seed` 是宿主首次重开存储会话时盖的章，「新会话」收编也算；`agent-preset/selected` 是收编或切换 preset 时盖的章）。用户借「新会话」有意进入的空白会话因此必然带章、永不被归档；泄漏的探针两者皆无。每个会话的日志在一个 Host 生命周期内最多读一次（判定即定案）：已提示/已打开/已归档/日志已消失的行定案不动；宿主拒绝归档（仍在跑、id 未知）定案并告警；裸失败（I/O）下一轮重试。归档一律经宿主动作，与 GUI 归档完全同义。

探针纪律：在真实工作区做 `session.create` 探针，收尾必须 `session.archive`（或改用临时 cwd，像 bridge-wake-test 那批探针一样）；`start-role` 的 `prompt-failed` 路径现在会明示该会话仍是空白成员——「新会话」会直接复用它，这也正是重新打开它手动粘贴的最快方式；不打算投递就归档，否则清扫器会在阈值后归档从未被打开的它。

## 节点详情浮窗（v0.12.0，node-detail-float）

条带里每个节点行 / 阶段槽 / 孤儿行 / goal 根行都可点（Enter / Space 同义）→ 在 DSH **浮动面板**（sidebar-right 的 `float` destination）打开该节点的只读详情；再次点同一节点是 reveal（地址即 content id），不叠第二个窗。浮窗内容：身份带（id / 角色 / 阶段 / run / 执行会话）、吸顶判决条（verdict / confidence / 裁定时间）、执行轨迹（账本 report 行 + redo/reset/rotate/sweep 审计行，按账本真实顺序）、裁定结论**原文**（不截断；pruned 节点展示剪枝理由）、产出与引用（主报告 + 引用 + 返工报告 + 任务需求/设计/视觉稿 chip；`exists=false` 渲染为不可点的「未产出」）。面板内只有两个动作：打开文档（沿用 `dsh-resource://file/session/<sid>/<path>` 通道）与跳转到认领会话（`ctx.uiWorkspace.openSession`；会话已结束 → 显式降级文案，无认领会话 → 无入口）。纯只读、无 run 切换器（run 跟随 dock 已选 run）；15s 轮询 + 导航 `revision` 跳变立即重取 + 可见性恢复。

**地址契约**：`dsh-resource://rdd-goal-tree/node/<runId>/<nodeId>?title=<encodeURIComponent(节点标题)>`（`nodeDetailAddress` / `parseNodeDetailAddress`；run 合法字符 `[A-Za-z0-9._-]+`，nodeId `^n\d+$`，查询参数不参与校验）。

**浮窗几何（D18）**：默认**右上角 460×600**（right 44 / top 64），按视口用 `nodeDetailRect()` 合法化（与 dockkit `legalFloatRect` 同语义：尺寸随视口封顶、原点夹进边界）；同一地址再次点击是 reveal，保留用户拖动/缩放后的矩形。DSH 的寻址打开 API 不带矩形，因此首次打开先入 dock 再 `sidebarRight.float(tabId, rect)` 移交浮动面板（同一批同步提交，不闪 dock 列；若该次打开令侧栏由收起变展开则恢复原态）。无 tab 清单（单元装配/桩 sidebar）时退回寻址 float（载体正确、默认尺寸）。

**单实例与滚动**：一个会话只有一个节点详情浮窗——点另一个节点按 `replaceTab` 就地换内容（同面板、同矩形，不叠第二窗）。面板内容在窗内滚动：身份带与刷新页脚固定，判决条/时间线/裁定全文/产出区在 `flex:1;min-height:0;overflow-y:auto` 的正文区滚动，长结论（600+ 字）不溢出 460×600 边界、无横向溢出。

**端点**：`GET /rdd-goal-tree/node?cwd=<工作区>&run=<runId>&node=<nodeId>` → `{repoRoot, runId, nodeId, node: GoalNodeDetailView | null}`。与 `/runs` 同前缀、同鉴权；仅 GET/HEAD；缺参 400；run/node 不存在 → `node:null`（浮窗空态，永不业务 4xx）。载荷：身份与 census 透传 + `claimedAt/reportedAt/settledAt/prunedAt` + `verdict/confidence` + `settledNote`（全文）+ `prunedReason` + `note` + `docs` + `latest` + `history[]`（report 行含 `summary/verification` 全文/`citations`（上限 64）/`reworkReports`/`nextSuggestion`/`validation`；audit 行含 `action/reason/from/fromSegment/toSegment`）。

**客户端服务**：`inject` 由 `['slots','locale','sidebarRight']` 增 `'sidebarRightTabs'`（tab 类型注册）与 `'uiWorkspace'`（会话跳转）。载体两阶段注册：`sidebarRightTabs.register({id:'@coderrdd/dsh-rdd-goal-tree/node-detail', kind:'rdd-goal-tree-node', patterns:['dsh-resource://rdd-goal-tree/**'], canOpen, title})` + keyed `sidebar.right.pane.tab`（同一 id）。样式并入同一张注入样式表（`rdgt-` 命名空间、不依赖 `.rdgt-dock` 祖先）。

**边界**：旧宿主无 `/node` → 浮窗显示「当前宿主不支持节点详情，请升级宿主或插件」；节点/字段缺失一律显式空态（不出现 `undefined` / `NaN`）；宿主半边新增的 `/node` 聚合零写、零新依赖；条带既有 `report` digest 的 160 字 / 8 chip 预算逐字节不变（详情另有全文与 64 chip 预算）。

## 角色芯片回退 role + 引擎补 duty（v0.13.0，role-label-fallback）

症状：规划者中途用 `goal-tree graft -TasksFile` 补的工作节点（有 `role`、无 `duty`）在条带/桥接视图的角色芯片显示「?」，在节点详情浮窗的身份带角色芯片整段消失——看起来像「角色未知」。根因三层叠加：显示层只认 `duty`、`role` 不在 wire 上、通用 `graft`/`claim` 不补 `duty`（只有桥接自动槽会在 graft 时设 `duty = role.ToLower()`）。

1. **显示层回退链**（`src/client/role-label.ts` 纯解析器 `roleLabelOf(duty, role)`，无依赖、可直接单测）：`duty` 非空用 `duty`（既有桥接节点显示零变化），否则用 `role`，两者都空返回 `null` 由调用方保持原有「?」降级。条带 `roleLabel` 取回退值后大写（`UX`/`CTO`），浮窗身份带末级回退取小写（与引擎补写后的 `duty` 一致）；`BridgeSlot` 的 hover `title` 增一段角色（`id · 角色 · 标题`），`bridge.slotAria` 的 `{role}` 占位因此自动正确。
2. **wire**：`nodes[].role` 上 wire（slim 白名单同步包含——短标量，与 `duty` 同量级），随聚合载荷、`/node` 详情载荷、浮窗 seed 三条路径下发；客户端镜像 `role?: string | null` 可选，旧宿主缺字段经 `??`/`?.` 退化为现状「?」，不出现 `undefined`。
3. **引擎写时规范化**：wake 形状下 `goal-tree graft`（显式 duty 缺省且 role 非空 → `duty = role.Trim().ToLower()`，显式 duty 恒优先）与 `goal-tree-leaf claim`（对已存在的「有 role 无 duty」节点，在容器/goal 根拒绝之后、Steal/pending 分叉之前补写）对齐桥接自动槽规则；容器（`type=sub/accept`）永不带 duty，legacy 形状 run 行为逐字节不变。存量 run 不迁移不回改——装新版插件刷新即正确显示；`redo/reset -Duty <同角色>` 对这类节点由「换段」变为「不换段」（同 duty = 同一职责段，强制换段走 `rotate`），redo 账本 `duty` 由 `null` 变为角色小写（消费者按 `type=redo` 跳过）。

> 部署：moleme 等既有 run 需重装新版插件 tarball（`dsh plugin --profile web add dsh-rdd-goal-tree.tgz`）并重启 profile，宿主半边与浏览器半边同版后角色芯片即正确显示。

## 会话绑定与视图（v0.3.0，按会话角色收敛）

引擎在 dsh 环境里额外写两个**增量 sidecar**（文件仍是唯一权威）：

- `state/planner.json` — `goal-tree.cmd start` / `delivery-bridge.cmd promulgate` 发起时的 `DSH_SESSION_ID`。
- `state/claims/<node>.json` — `goal-tree-leaf.cmd claim` / bridge claim 认领时的 `DSH_SESSION_ID`。

条带按会话角色分档（判定表为无依赖纯函数 `pickGoalTreeView`，顺序敏感：Worker > 规划者 > 退化 > 不渲染）：

- **Worker 视图**：当前会话认领了任一 run 的某节点 → 只显示"我的节点"（节点 id/标题/任务全文/状态/回报下一步），整棵树折叠在"查看整棵树"之后。
- **规划者视图**：当前会话是任一 run 的发起者（全表扫 planner sidecar，首个命中——非首位 run 的发起者也看到自己的树）→ 全树条带 + 有 `reported` 未裁定时加一行高亮提示（◆ n 待裁定 → settle / prune）。
- **退化视图（普通全树）**：仅当排序最高 run（`runs[0]`）**无 planner sidecar**（旧 run / 非 dsh 终端发起）时，其余会话保持全树条带；不向后续 run 回退。
- **不渲染**：有 sidecar 的 run 下，与该 run 无关的会话不再渲染树条带（收敛项）。

同一会话既发起又认领时 Worker 视图胜出（判定表顺序）。

## Worker 回调（v0.2.0）

宿主半边带一个 ledger 监视器（默认 5s，仅扫描该端点服务过的仓库，LRU 上限 8 个；扫描互斥——慢扫描（冷缓存/夹具 run 洪峰）超过周期间时丢弃重叠节拍，不并发重入投递臂）：发现**新的 report 账目行**或（纯自动模式 run 的）**open 升级条目**且该 run 绑定了规划者会话时，唤醒式投递一条插件消息。空闲的 Planner 使用 `next-turn` 开轮，正在运行的 Planner 使用 `next-step`，在当前工具步骤结束后进入下一次推理。等待用户回答时不强行打断当前轮次。report 为节点/worker/verdict/confidence/账目号 + settle/prune/graft 行动提示；升级为 checkpoint/风险/规则 + 呈用户与 `decide -Kind resolution` 回填指引（`decision <id>` 去重命名空间，与 ledger `L<n>` 天然隔离）。**投递送达即唤醒**；按 entry 幂等——内存 set + 规划者 pending inbox 扫描（**精确 token 匹配**：`ledger L2` 不再误配 `ledger L21` 的前缀子串）+ run 级 `.callback-delivered.json` 持久 marker（**按 run 串行 + 临时文件原子替换**：并发写不再互相覆盖丢 marker、崩溃不再留下半文件导致重启全量重放）三重去重，插件/宿主重启不重放；共享同一归档账本的多条 run（replan/midrun-derive）对同一升级只投一次（按账本文件去重，首条 run 承载）。

## 构建与冒烟（codeRDD 仓）

```powershell
node scripts\build-dsh-goal-tree.mjs            # tsc ×2 → client bundle 包装 → npm pack → dist/plugin/dsh-rdd-goal-tree.tgz
node dsh\rdd-goal-tree\tests\smoke.mjs          # 聚合（自播种 legacy demo run）+ 回调产物行 + 视图分档判定表 + watcher 投递 harness（唤醒/幂等/重启去重）+ bundle 格式断言
node scripts\build-dsh-goal-tree.mjs --check    # 产物形状校验
```

构建期类型经 tsconfig `paths` 指向 DSH checkout 的 `lib/types/*.d.ts`，`@types/react` 以 junction 指入 checkout 的 pnpm store——**不修改 DSH checkout 的任何文件**。`DSH_CHECKOUT` 环境变量可覆盖 checkout 路径。

## 安装（标准 DSH）

```powershell
dsh plugin --profile web add dsh-rdd-goal-tree.tgz     # 装一次，该 profile 打开的任何项目可用
# 重启 profile（重开 dsh web / 新会话）后生效；项目侧零要求、零 rdd-engine 依赖
dsh plugin --profile web remove @coderrdd/dsh-rdd-goal-tree   # 卸载
```

升级 = 新版 tarball 重跑 add；回滚 = 旧版重跑。

## Config

| 字段 | 默认 | 说明 |
|---|---|---|
| `repoRoot` | 按请求从 cwd 向上找 `.git` | 仓库根覆盖（一般不需要） |
| `notifyPlanner` | `true` | Worker report 后向规划者会话投递回调消息 |
| `scanIntervalMs` | `5000` | ledger 扫描周期（毫秒）；`<= 0` 关闭监视器 |
| `staleBlankLineageMinutes` | `30` | 从未被提示、从未被打开的空白血统会话超过该分钟数后自动归档（残留清理）；`<= 0` 关闭清扫器，`session.archive` 不受影响 |

## 已知边界

- **插件升级需重启 profile 才双半边齐换**：宿主半边（`/rdd-goal-tree/runs`）随 `dsh web` 进程启动时加载进内存，浏览器半边（client.js）每次页面刷新从磁盘现取——**进程运行中重跑 `plugin add`** 会造成「新 client + 旧 host」偏斜：0.8.0 起 client 渲染 wake 徽章 `[k/K]·duty`，旧 host 的 wire 不带这三个字段，0.8.1 及之前会显示成 `[undefined/undefined]·undefined`（守卫 `!== null` 放过 undefined）；0.8.2 起字段缺失一律退化为不显徽章。治本 = 重启 profile 让宿主半边同版。
- 条带按 cwd 解析仓库：会话 cwd 不是 git 仓库时落到 cwd 本身（与 dsh-rdd-explore 同规则）。
- 多 run 并存时显示排序最高者（running 优先、updatedAt 新者优先）；完整列表切换留二期。
- 多 run 退化边界：`runs[0]` 为**有 sidecar** 的新 run 时，无关会话不向后续旧 run 回退（特定组合下旁观者看不到旧 run 全树——已裁定语义，随旧 run 清退归零）。
- 集群/远程工作区未经测试：本插件假设宿主与仓库同机（本机单用户 GUI 语义）。
- 会话绑定依赖**补丁后**的引擎脚本与新的认领/发起：旧 run（sidecar 缺失）退化为普通视图、无回调；Worker/规划者会话须与本插件同属一个 `dsh web` 进程（回调经该进程的 agents 注册表投递）。
- 引擎脚本 `goal-tree.ps1` / `goal-tree-leaf.ps1` 为 UTF-8 **带 BOM**（`powershell.exe` 5.1 按 ANSI 读无 BOM 的含中文脚本会解析失败）——改动这两个文件务必保持 BOM。
- 清扫器的边界：候选只来自本插件的血统存储（引擎经 `/rdd-api` 创建的全部角色会话），不经插件创建的空白会话不归它管；判定的是"从未被触碰"——用户经「新会话」收编过的空白即使一直没发提示词也视为用户草稿，永不归档；被归档的空白只能经侧栏「取消归档」或 `workspaces.unarchiveSession` 找回。

## 迁移说明（Manager→PLANNER 更名）

- 配置键 `notifyManager` 已更名 `notifyPlanner`（零兼容策略，旧键不再识别）：曾显式设置 `notifyManager: false` 的环境升级后需改配 `notifyPlanner: false`，否则回调回落默认开启。
- 引擎与插件需**同版本升级**：`state/planner.json` sidecar 由新版 `goal-tree.ps1` 写入，旧引擎 + 新插件的组合读不到 sidecar，表现为视图退化（普通视图、无回调），不报错。
- 存量旧 run（含 `state/manager.json`）不做兼容读取：按零兼容策略落入 legacy 降级分支（普通视图、无回调）。
