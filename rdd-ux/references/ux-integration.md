# 共享原型与 DEV 交接

每个归档每轮使用一个工作区。PM 依据 task.json、需求与整体验收判据，在派发前和 UX 对齐模块边界。TREE 由 PM 核对，FLOW 由首个 UX 核对。没有额外的合稿角色。多个 UX 在同一份计划中声明各自的模块，按依赖领取、修改和提交。设计依赖只等待工作区提交，不要把它写成必须等对方开发验收完成的树依赖。

## 准备计划

在归档创建 `design/ux-plan.json`，参考 [三任务示例](ux-plan.example.json)。只填写业务上真实存在的关系。项目内工作区名唯一，模块、事件和场景使用稳定 ID。ID 使用小写字母、数字、连字符或下划线，以小写字母或数字开头，最多 80 个字符。

- `workspace` 指定本批唯一工作区。`entry` 是从业务入口开始验收的页面，如 `directory/default`。
- `modules` 必须覆盖当前所有 active 且含 UX 的任务。`id` 采用 `页面/状态` 或 `shared/组件`，同一模块只归一个 `task`。用 `scope` 列本任务要实现的行为及代码位置，用 `excludes` 列邻接任务的职责，用 `acceptance` 写可观察结果。`dependsOn` 只列必须先提交的模块。模块和任务两个层面都不得循环。
- `links` 每条都要指定 `from`、`to`、`payload`、`state`、`stateOwner`、`integrationOwner` 和 `result`。传递内容须说明字段、空值及失败行为。引擎从端点推导触发方、接收方，状态与联调各指定一个端点任务。若第三个任务提供状态服务，给它单独建模块并拆成两条联动。
- `tests` 从入口执行，每个模块至少一条，逐条对应本次需求的整体验收判据。在 `scenario` 记录判据编号和预期行为。每一步用 CSS 选择器指定 `click`、`fill`（带 value）、`visible` 或 `hidden`，可加 `route` 限定当前页面、`equals` 核对值或文字。最后用 `expect` 指定可见结果。每条路由和事件都要有带 `link` 的点击步骤。覆盖返回、状态保留、修改后失效、权限与异常路径。引擎按声明回放，UX 负责核对覆盖完整性。
- 若只改一个页面，也要声明入口、单个模块、空 links 和可执行的验收步骤。新增或改变计划时使用新的工作区，旧工作区不得继续发布。原 UX 可从原 proposal 复用已确认内容。

## 每个模块的 replica

新计划所有模块都声明 replica。老计划整批无该字段仍可执行，不享受范围校验。参考 [本地页面示例](ux-replica.example.json) 和 [三任务示例](ux-plan.example.json)。[基底管理](visual-asset-management.md) 说明三层范围、复刻命令和限制。

- `visualScope` 固定为 `full-page`。环境还原整页，交互覆盖需求链路，编辑只限本任务。shared 片段以宿主整页为准。
- `source` 用 `shared` 复用已发布模块，`runtime` 从本机测试页提取，`code` 由 UX 按源码还原，`new` 仅创建确实新增的模块。runtime 提供根相对 `route`（无查询参数和片段），推荐提供业务就绪选择器 `ready`。有共享版本优先直接复用。
- 项目已有页面时，新增整页必须设置 `"source":"new","from":"directory/default","reuse":["directory/default"]`（替换为最接近的母版）。若母版尚未发布，还须在模块 dependsOn 中声明它。首个空项目先在 proposal 建立业务骨架，同批后续同类页面优先从该页派生。新增 shared 只创建组件片段，在已有宿主内查看。
- `editable` 为可改区域 ID 数组，对应平级 HTML 标记。整模块归本人时可单列 `["whole"]`，仅无母版首建时必须用此值。没有对应标记的旧基底由整模块负责人先划分区域。`reuse` 列只读上下文的模块 ID，允许项目已有模块及本计划模块，不含自身，无则空数组。
- `states` 至少声明一个状态，`interactions` 列本次需走通的操作，无操作用空数组。在归属本模块的 tests.steps 中，用 `state` 标记 visible 或 hidden 断言，用 `interaction` 标记 click 或 fill。每个声明都须覆盖。经过其他模块的步骤可不打标。状态名不能代替真实断言，须核实选择器、操作结果和返回时保留的数据。

## 编写 HTML

方案说明与取舍写进会话或 manifest.variants[].desc，参数通过检查 CSS 变量和计算样式获取。禁止使用 data-ux-annotation、data-ux-review、data-ux-debug、data-ux-note 和 data-ux-state-panel。可用无显示效果的 data-ux-id 定位，在附件用选择器关联说明。

普通页面保留 html 和 body。组件提供 HTML 片段，可含内联 CSS、变量和脚本。样式限定在本组件容器内。使用可重复演示的数据与内联资源，禁止引用外部脚本、外部样式和真实账号数据。DOM、图片、字体及脚本处理结果须可在离线环境复现。

| 联动 | 触发方 | 接收方 |
|---|---|---|
| route | 按钮加 `data-ux-emit="intake"` | 按计划打开目标页面，已访问页面保留 DOM 和表单状态 |
| mount | 宿主页写 `<!-- shared:binding -->` | `shared/binding` 提供原位嵌入的片段 |
| event | 同一页面内按钮加 `data-ux-emit="bind" data-action="demo"` | 片段中 `data-ux-on="bind"` 的元素监听 `ux:bind`，通过 `event.detail.data.action` 获取值 |

```html
<dialog data-ux-on="bind">
  <p>绑定凭据</p>
  <button id="close" onclick="this.closest('dialog').close()">关闭</button>
</dialog>
<script>
  document.querySelector('[data-ux-on="bind"]').addEventListener('ux:bind', e => {
    e.currentTarget.showModal()
  })
</script>
```

同一页面中的可独立修改区域可用成对的 `<!-- ux:header -->` 与 `<!-- /ux -->` 标记。标记只能平级。同模块由同一个任务维护。跨任务复用必须拆出 shared 模块和挂载点。独立页面通过业务控件导航，弹窗和步骤使用原位组件。缺页按项目源码复刻，见 [HTML 基底管理](visual-asset-management.md)。

## 运行

需要 Node 22 或以上及 Edge / Chrome，非标准路径用 `RDD_UX_BROWSER` 指向浏览器程序。以下示例在项目根执行，`$rdd` 指向引擎目录，`$archive` 指向归档。TREE 各命令追加 `-RunId`，UX worker 还要带自身 `-NodeId` 和 `-ClaimId`。TREE 自动模式继承运行授权，FLOW 只有显式授权才在 init 加 `-AutoMode`。

```powershell
$bridge = Join-Path $rdd 'scripts/delivery-bridge.ps1'
$batch = @{ Command='ux-merge'; Workspace='intake' }
& $bridge @batch -Action init -Archive $archive
& $bridge @batch -Action status
& $bridge @batch -Action open -TaskId 1 -Branch catalog -Page directory
# needs_replica 为真时先执行 replica。空项目首建时先在空 proposal.html 写业务骨架。
$mine = @{TaskId=1; Branch='catalog'}
# 交互优先时先做低模。每次 draft 后只编辑其返回的 source，preview 后向用户展示返回的 preview。
& $bridge @batch @mine -Action draft -DraftId prototype
& $bridge @batch @mine -Action preview -DraftId prototype
# 交互确认后
& $bridge @batch @mine -Action adopt -DraftId prototype
# 视觉轮。当前 UX 先做单稿，展示 preview 时提示可选探索。
& $bridge @batch @mine -Action draft -DraftId visual-1
& $bridge @batch @mine -Action preview -DraftId visual-1
# 用户明确要求对比时保留原稿，用其他 ID 分别 draft 和 preview。以下假设用户确认原稿。
& $bridge @batch @mine -Action adopt -DraftId visual-1
& $bridge @batch -Action preview -Branch catalog
& $bridge @batch -Action submit -Branch catalog -UserVerdict $localDecision
# 同批其他 UX 各自在自己的分支重复这套步骤
& $bridge @batch -Action open -TaskId 2 -Branch flow -Page wizard
# 向导提交后才可以打开依赖它的组件
& $bridge @batch -Action open -TaskId 3 -Branch modal -Page shared -ViewState binding
# 全部模块提交完且附件已用 add-design 登记后
& $bridge @batch -Action prepare
# 展示 review.html 和 dev-handoff.md，手动模式取得本次用户签字后
& $bridge @batch -Action sign -Nonce $nonce -UserVerdict $userVerdict
& $bridge @batch -Action commit
```

1. `open` 在 `design/mockups/branches/<workspace>/<branch>/` 初始化 proposal.html。base.json 指向工作区内冻结的项目副本，context.html 用于查看已有环境。重复 open 保留编辑。绝不编辑项目版本、快照、预览、终稿或他人的文件。
   - `draft` 按当前 proposal 复制出 drafts/<id>.html。新计划的分支须采纳已预览的视觉稿才能 submit，直接改 proposal 无法替代采纳。只修改返回的 source，保留未授权区域、协议标记及已确认行为。shared 片段要在宿主里验收，先确保宿主可用。母版及上下文只读。
   - `preview -DraftId` 将这一份源码放回冻结环境。prototype、prototype-a、prototype-b 生成 design/prototypes/<需求名>[-a|-b].html。视觉稿用 direction-a、layout-a 等独立 ID，生成 design/mockups/<id>.html，多任务时放在其 tasks/<任务号>/ 下。每轮给不同模块和方向分配不同 ID。仅向用户、对比页、规则门和 DSH 提供返回的 preview。
   - `adopt` 校验来源、源码和预览摘要，备份上一版并把所选模块源码写回 proposal。交互确认后继续派生视觉稿，control- 前缀只供对照。采纳只影响本分支，不能替代整体验收签字。
   - 预览后有修改须重新预览与确认。父稿变更或 refresh 后保留旧稿，换 ID 从新父稿派生并移植仍有效的局部修改。低模固定名冲突时先核对归属，保留旧版再由原作者归档，禁止覆盖别人稿件。没有 DraftId 的 preview 用当前工作区试合并。
2. 提交前把选中源稿的模型与设计规则信息写入同分支 source.json。`preview` 和 `submit` 校验命名区域，`submit` 保存确认的源码和可运行场景的 DOM 摘要。状态中的 schedule 列出尚未提交的模块与等待项。TREE 在下一次 tick 时重新检查派发资格。已提交的 UX 保持等待，等本批统一发布后再办理正式交接。
3. `check` 只检查。全部模块齐备后，任一已有 UX 或 TREE PM 执行 `prepare`。实际运行 1440×900 和 390×844 两个视口的布局及交互测试，记录各页面和场景终态的 DOM、布局与计算样式摘要。已有项目场景和未改页面也会复验。只有这份整体验收稿及其 DEV 边界适用于签字。
4. 手动模式向用户呈现本次短码，请用户明确回复“同意合入”“确认合入”“批准合入”“approve”或“approved”。只记录真实原话。自动模式只免本轮合入签字。commit 复验代码、布局与交互，成功后生成唯一 `design/mockups/final.html`、`final-index.json`、`design/dev-handoff.md` 和 `design/base_merge_receipt.json`。所有确认后内容都由引擎维护。
5. FLOW 通过 handoff 或 claim 读取任务的 ux 字段，TREE 通过 claim 读取。DEV 按本任务 scope 实现，按 link 确认谁发起、谁消费、谁维护状态、谁负责联调。联调负责人报告场景、结果和受影响任务。不可从完整原型推断全部页面都归自己。QA 继续遵守需求侧验收协议。

## 冲突与恢复

- 需求内冲突用 `refresh -Branch <分支>` 保存原稿并取工作区版本，原任务修复。撤回未提交草稿用 `withdraw` 并记录原因。已提交的内容需新开分支更正。
- 项目版本推进时，prepare 自动三方合并。项目源码冲突用 `rebase`，查看 conflicts 里的任务和 before / incoming / latest 文件，由该任务重新 open 修复。接口或计划本身冲突时先协调新契约并新开工作区。任何重新准备都要重新签字。
- 视觉冲突按错误中的来源、页面或测试 ID 和视口定位，对比对应版本的 HTML、计算样式、可见元素位置和控件状态。先由引入变化的任务修复。经用户明确同意需要改变受保护效果时，受影响的模块和验收场景要一并纳入计划，重新确认。自动模式不得擅自改写确认决策。
- `check` 会尝试重放有冲突的基线，`previousRoute` 与 `route` 表示新旧场景的实际终点，`difference` 给出首处 DOM 差异。若 `replay` 报错或基线无法复现，先查明原因。新引擎提交前会等待有限动画并比较连续两次布局。旧分支若记录了动画中间帧，要用新分支重新提交已确认的模块源码。保留历史工作区、基线和签字。
- 仅在手动工作区，若本次改版影响历史场景的终态展示，且需保留原入口、归属、步骤和断言，在计划顶层逐条声明 `"reviewScenarios": [{"id":"return-home","view":"home/default"}]`，使用新工作区。这里的 view 必须是本批负责的页面，不能用共享片段。不得再在 tests 里定义同名测试。引擎会重放历史稿和新稿，只有旧证据可复现、新旧终点都等于指定页面时，差异才能列入 `candidate.reviews`。其他场景、分支证据、未改页面和断言仍受保护。
- 签字前展示整体验收稿、DEV 边界、`candidate.reviews` 中全部场景及视口的变化和本轮短码，说明用户确认的范围。出现预期外的变化先修正。仅按本轮真实授权执行 sign 和 commit。若返回 `cleanupWarnings`，浏览器临时目录可能仍被占用，按主结果判断业务成功与否。
- 历史版本中的数组和旧图片摘要不参与 DOM 比较。旧工作区已经 prepare 的稿件须重新 prepare 并按模式签字。新版本只比较同格式的 DOM 摘要，无法覆盖画布内部绘制等像素差异。
- 已有成品和历史回执保留。旧版独立静态稿缺少联动关系，需要按业务流程补计划和分支后重新验收。旧归档存在多份 final 或非受管终稿时，先保留原件，使用干净的新交付归档。
