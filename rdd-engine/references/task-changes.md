# 任务变更集

共享工作区的桥接任务可以按实际文件操作选例。变更集不调用 Git，不需要独立分支。每次运行独立保存，默认只覆盖接入后的新改动。

## 在项目根目录操作

Windows 使用引擎 scripts 下的 cmd 入口，其他环境用 node 执行同名 mjs。可用 --project 指定目标根目录。下面假设当前运行是 deliver-demo，n3 为 DEV，n4 为同任务的 QA。

```powershell
$bin = '.\rdd-engine\scripts'
# Shell、代码生成器和没有宿主插件的编辑需要在报告节点前补登记
& "$bin\rdd-changes.cmd" record --run deliver-demo --node n3 --file src/cart.ts --file src/price.ts
& "$bin\rdd-changes.cmd" record --run deliver-demo --node n3 --operation delete --file src/old.ts
& "$bin\rdd-changes.cmd" list --run deliver-demo --node n3 --json
& "$bin\rdd-test.cmd" plan --run deliver-demo --node n3 --status ready
& "$bin\rdd-test.cmd" run --run deliver-demo --node n3 --status ready

# DEV 交付完成且 QA 已认领
& "$bin\rdd-test.cmd" plan --run deliver-demo --node n4 --status ready
# 规划者查看整次运行的当前变更与共享路径
& "$bin\rdd-changes.cmd" list --run deliver-demo --json
```

- record 仅接受已认领、关联任务的节点。操作可选 write、edit（默认）、delete。重命名登记原路径删除和新路径写入。声明记录不验证内容，支持已删除路径。只用项目相对路径，不经过符号链接，不登记 Git 和引擎运行目录。
- list --node 的 events 给出该任务各角色的有效证据。files 是当前节点的自动召回范围，包含本次认领改动。QA 还继承同任务已完成的 DEV 改动。其他角色的设计文档和其他任务的独占文件不扩展该范围。省略 --node 可查整次运行。
- conflicts 按同一运行中写过同一路径的不同任务汇总，包含 CLI 声明。出现共享提示后核实是否存在覆盖，必要时由规划者协调。顺序修改也可能命中。提示不阻断写入，不提供代码段归属、提交授权或执行环境隔离。
- [测试中心](./testing-center.md) 的 plan / run 默认使用 files。自动范围为空时匹配零条，run 返回 1。显式 --case、--ac、--file、--feature、--source 可以替换自动范围。--changed 仅供人工在节点外检查整个 Git 工作区。

## DSH 自动采集

使用包含此功能的 rdd-goal-tree 插件并重启对应 profile。默认启用，可在插件配置中设 captureTaskChanges 为 false。DSH 文件工具发出写入、编辑或删除意图后，插件按同一次工具调用和目标文件配对 fs/observed 结果。只读、无完成观察的意图、没有唯一有效任务认领的会话不会产生变更记录。多文件补丁即使部分失败也保留已经完成的文件事件。插件在同进程近期观察到跨任务写入时记录警告，list / plan / run 从磁盘汇总跨进程记录。

本地构建时把 DSH_CHECKOUT 指向已编译的 DSH 源码目录，运行 `node scripts/build-dsh-goal-tree.mjs`。引擎的 change-set.mjs 是唯一编辑源。构建器会同步插件 src/_vendor 下的副本，更新共享模块后需重新构建并将副本一同纳入版本控制。构建脚本的 --check 会检查两份内容是否一致。用 `node dsh/rdd-goal-tree/tests/change-host.mjs` 验证真实工具管线，使用相邻 DSH 工程的测试依赖。已有安装需更新插件和引擎。旧版插件或未安装时仍可用 record。

## 数据与有效期

每次工具调用或 CLI 登记独立写入 `.rdd/goal-trees/<run>/state/changes/<uuid>.json`，先写临时文件再改名。记录版本、运行、节点、任务、角色、认领标识、会话、来源、时间及文件事件。宿主提供版本标识时保存 before_version、after_version，不存源码。版本标识不作为跨任务复用测试结果的依据。

插件根据会话工作目录向上查找 .rdd/goal-trees，使用 state/claims、state/tree.json 和 bridge.json 的 nodes 映射。写入前复核归属。attempt 由认领时间、累计唤醒次数和抢占次数组成。返工、抢占、剪枝和任务重映射后旧记录留在磁盘，默认不参与召回。返工时仍保留的历史修改需在新认领内补登记。资料损坏或捕获不完整时核对插件警告与 list，不能以零条证明没有变化。

Shell、外部编辑器和未绑定子会话的写入不会自动归属。其他进程仍可能改变测试所读取的文件。当前边界是按文件召回与冲突提示，QA 仍需独立验收。
