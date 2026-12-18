# 测试中心

目标是让新增用例可以按任务精准召回、独立运行，并让使用同一台机器的开发者和 QA 查到验证证据。工作目录为目标项目根目录。Node 18.3+，建议使用项目现有的 Node 22 或 24。Windows 可直接运行引擎 scripts 目录下的 rdd-test.cmd，其他环境运行 node <引擎目录>/scripts/rdd-test.mjs。

DEV 和 QA 执行自动化用例必须使用 `rdd-test`。未纳管先登记，无匹配先检查筛选条件和映射。只有用户明确授权直接执行时，才可在授权范围内使用其他入口。单纯要求验证功能不等于允许绕过工具。纯 lint、类型检查和不触发测试的构建可正常执行。

## 目录与召回

桥接节点优先按[任务变更集](./task-changes.md)选例。运行 `rdd-test.cmd plan --run <RunId> --node <NodeId> --status ready` 查看范围、冲突和缓存命中，以相同参数运行 run。QA 自动继承同任务已完成的 DEV 文件。无记录时自动匹配零条。节点模式禁用工作区级 --changed。--file、--case、--feature、--ac、--source 任一显式范围会替换自动范围，其他筛选条件继续取交集。

项目在 .rdd/tests/<feature>/cases.json 维护用例，index.json 记录功能摘要。看板 /testing 在当前项目内查询，切换「本机已纳管项目」可同时查 Dashboard 项目清单。跨项目唯一标识由项目根目录、功能名、用例编号组成。无需后台扫描。看板显示最近结果与缓存来源，当前有效性由 plan 和 run 重新核对。

```powershell
$tool = '.\rdd-engine\scripts\rdd-test.cmd'
& $tool list --all --search '验收' --json
& $tool plan --changed --status ready
& $tool plan --source testing-center
& $tool plan --file rdd-engine/scripts/testing/runner.mjs --ac TEST-AC-2
& $tool run --feature testing-center --case TC-02
& $tool history --feature testing-center
& $tool run --feature testing-center --failed
```

--changed 取 Git HEAD 到工作区的变化（含暂存、新文件、删除与未忽略的未跟踪文件），需要已有提交。多个 --file 取并集，文件与 --symbol 必须命中同一 targets 条目，其他筛选项取交集。变更测试脚本时也召回它绑定的用例。符号需显式传入，不推测调用图。--failed 选择最近一次未通过的用例。桥接 plan/run 仅查当前认领的历史，补跑时保留原范围筛选条件。缺少可识别执行映射的历史用例按功能粗选，状态为 legacy。manual、legacy 和 invalid 均不自动执行。--status ready 仅看独立执行入口，缩小范围后仍须单独核对验收缺口。

## 新增与维护

用 register --input new.json 追加同一功能的一批用例。先落脚本，再登记。编号冲突时拒绝覆盖。update --input edit.json 按同一结构提交编号和要替换的字段，targets 和 execution 整项替换。deprecate --input retired.json 接收 {"feature":"cart","cases":[{"id":"TC-001","deprecatedReason":"需求移除"}]}，保留历史编号。下面的例子假定项目存在 src/cart.js 和 tests/cart.mjs。

```json
{
  "feature": "cart",
  "cases": [{
    "id": "TC-001", "title": "空购物车合计为零", "priority": "P0",
    "type": "boundary", "acceptance": "CART-AC-1", "sourceChange": "cart-total",
    "steps": ["以空列表计算合计"], "expected": "返回 0",
    "targets": [{"file": "src/cart.js", "symbol": "total"}],
    "cache": {"inputs": []},
    "execution": {"runner": "node", "file": "tests/cart.mjs", "selector": "empty", "isolated": true}
  }]
}
```

```js
import assert from 'node:assert/strict'
import { total } from '../src/cart.js'
const selector = process.argv[2]
if (selector !== 'empty') throw Error('unknown selector')
assert.equal(total([]), 0)
console.log('RDD_PASS ' + selector)
```

一个选择器只能运行一条用例。成功需退出码为 0 且标准输出末行严格为 RDD_PASS 加空格及原选择器。未知选择器必须失败。Node、python、powershell 分别接收脚本后第一个位置参数；手工用例填 execution.runner=manual 并写操作步骤。原生框架可包装成上述入口。仅对独立夹具、无共享写入且资源隔离的用例设置 isolated=true。单次 run 只执行一个项目。仅在可信项目运行，脚本以本机用户权限执行。脚本输出末尾会作为失败摘要保存在本机，请避免打印敏感数据。

## 原生 pytest

已有 `codeRef` 可直接使用项目相对路径，如 `apps/api/tests/test_cart.py::test_total`、`tests/test_cart.py::TestCart::test_total[empty]`。无需修改原脚本。新登记用例填写 targets。已有用例缺少 targets 时按功能 relatedCode 粗选，没有关联文件时只能按测试文件或显式范围选择。显式 execution（包括 manual）优先。ready 仅表示映射和文件可用，函数在实际运行时核实。

默认每条启动一个 Python 进程，依次选择 RDD_PYTHON 指定的解释器、从测试文件向项目根查找的最近 .venv、PATH 中的 python。工作目录取最近的 pytest 配置所在目录，找不到则用项目根。适配器清空 PYTEST_ADDOPTS 和配置中的 addopts，禁用缓存。应把必要插件与夹具放到项目测试配置中。收集到多条、选择器不符或没有执行均不能通过。参数化测试需明确参数 ID。跳过和预期失败保留为 unconfirmed。确认资源独立后可显式配置 `{"runner":"pytest","file":"tests/test_cart.py","selector":"test_total","isolated":true}`。

## 用例结果缓存

QA 独立选择完整的验收范围，照常调用 plan 和 run。缓存默认关闭。登记或 update 时，仅为确定性、可穷举输入的自动化用例添加顶层 `cache`。有额外依赖时可这样登记。

```json
{
  "feature": "cart",
  "cases": [{
    "id": "TC-001",
    "cache": {"inputs": ["src/pricing.js", "tests/fixtures/cart.json"], "env": ["PRICE_MODE"]}
  }]
}
```

- `inputs` 必填，列出 targets 和测试脚本以外的所有依赖文件（包括间接导入、共享夹具和数据）。路径相对项目根目录。没有额外依赖才用空数组。文件变化也会召回对应的用例。需要时用 `env` 指定影响结果的环境变量名，回执只存整体指纹。
- 引擎核对完整用例定义、执行参数、文件内容、执行器、解释器标识、常用环境变量，以及相关路径上存在的常见依赖锁文件、pytest 配置和 conftest.py。不推断完整调用图。无法穷举依赖，或涉及外部服务、真实数据库、时钟、随机性、UI 及端到端状态时，省略 cache 或设置 `cache: false`。isolated 只控制并发。
- 仅在同一用户数据目录和项目内共享。命中要求最近一次实跑通过、指纹一致、原始回执与历史逐条相符。失败、超时、跳过或未确认后不回退到更早的通过结果。缺失依赖、损坏记录和旧版无指纹记录均不命中。运行前后输入不一致时拒绝签发本批回执，待工作区稳定后重新验证。
- `plan --json` 返回 selected、cacheHits、toExecute 和按用例列出的 cachedFrom。run 在项目锁内复核输入。全命中时仍生成本次回执。run 返回 executed、cacheHits，每个命中行的 cachedFrom 指向原始实跑回执。history 和看板均可追溯。
- `--no-cache` 让 plan 预览全部实跑、run 强制实跑并更新历史。`--failed` 也始终实跑。需要对比时两步使用相同参数。

## 并发与记录

PowerShell 执行器优先使用 pwsh，Windows 缺少 pwsh 时回退到 powershell.exe。Windows 仅为测试子进程使用 RemoteSigned，不修改持久策略。来自网络的脚本可能需要签名。

在目标项目内，plan 和 run 根据 DSH_SESSION_ID 自动使用当前唯一认领的 DEV 或 QA 节点。若同时认领多个节点，必须带 --run <RunId> --node <NodeId> 指明自己的节点。引擎在获取项目锁后再次校验归属。策略文件在 ~/.rdd/testing/policy.json，支持 RDD_USER_ROOT 重定向。默认配置如下。

```json
{
  "slots": 4,
  "DEV": {"parallel":2},
  "QA": {"parallel":3},
  "local": {"parallel":2}
}
```

`slots` 控制本机共享槽位，角色的 `parallel` 控制单批并发，`--max-parallel` 可临时调低。只有明确标为独立的用例会并发执行，同一项目的批次串行。批次运行到所选用例全部结束，单条失败后继续执行。测试需要防止挂起时由用例或框架设置超时。项目锁和共享槽在执行器及其登记的直接子进程均已退出后自动回收，进程状态不明时保留锁。

损坏的历史行和变更记录会逐条跳过，并在 warnings 中标出。自动选例依据受损时，plan 展示可用结果和阻塞原因，run 拒绝执行。可修复记录，或去掉 --failed 并显式指定 --case 或 --file 等范围。

所有命令支持 --json。plan 的 blocks 表示阻塞原因。run 成功返回 0，存在未验证项、执行失败或计划阻塞返回 1，参数或读取错误返回 2。每次生成回执时在 ~/.rdd/testing/<项目摘要>/ 下写 history.jsonl 和 receipts/<id>.json。普通回调可引用记录路径并列出未验证项。

## 桥接任务的 QA 验收

QA 在 VERIFY 回报 done 时，`extras.verification.receipts` 填入本次认领内通过的 run 回执 ID 数组（取 `--json` 输出的 `projects[0].id`）。保留验收结论、手工证据和未覆盖项。report 前检查，缺失时返回 QA_TEST_EVIDENCE_REQUIRED，仍可在同一认领下补验。settle 再核对本机项目、任务、节点、认领代次、回执及执行历史。各进程须使用同一个用户数据目录。

仅 plan、零匹配、DEV 回执或其他认领的回执均无法通过。即使全命中也须提交 QA 自己的 run 回执。report 和 settle 会重新核对带指纹的结果及缓存来源。若一批中部分失败，针对未通过项及修复影响范围复验并提交通过的批次 ID。没有可执行用例时先补登记，纯手工且无法自动化时如实回报 inconclusive 并说明阻塞。DESIGN、缺陷驳回和树级集成验收沿用原证据协议。回执证明执行结果，验收标准覆盖度仍由 QA 核对。
