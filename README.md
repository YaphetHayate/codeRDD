# codeRDD · 需求驱动的 AI 开发工作流

codeRDD 让多个 AI 会话围绕同一份需求协作。你和 PM 确认**要解决什么问题、怎样算完成**，开发角色据此实现，QA 按约定验收。需求、任务进度和验证结果保存在项目的 `.rdd/` 目录里，换会话后仍能接着做。

[快速开始](#快速开始) · [试跑一个需求](#试跑一个需求) · [让 AI 助手安装](./docs/dsh-install-llm.md) · [实战案例](./docs/case-ops-dashboard.md) · [完整安装指南](./docs/installation.md)

## 快速开始

| 你的使用场景 | 选择哪种安装方式 | 第一次从哪里开始 |
| --- | --- | --- |
| 在 Windows 上使用 DeepSeek Harness（DSH）Web，希望自动创建角色会话、查看目标树进度 | [DSH 完整安装](#dsh-完整安装) | 新建 **RDD-PLANNER** 会话 |
| 在 OpenCode、Claude Code、ZCode、Codex 或 Warp 中给某个代码仓库添加角色技能 | [项目级安装](#项目级安装) | 在目标项目中调用 **RDD-PM** 技能 |
| 让有本机终端权限的 AI 助手完成 DSH 安装 | 将 [安装手册](./docs/dsh-install-llm.md) 和完整 ZIP 交给助手 | 请助手检查安装结果，再重启 DSH |

### DSH 桌面端需求分组

将桌面配置中的 Goal Tree 更新到 [0.14.1](https://github.com/YaphetHayate/codeRDD/releases/download/v1.1.2/dsh-rdd-goal-tree.tgz) 后重启 DSH。展开左侧栏，在设置上方打开「需求分组」，即可搜索角色、折叠需求或点击标题跳转。同一工作区至少有一对有效、未归档的 codeRDD 父子会话时才显示入口。原会话列表保持不变。详见[分组说明](./dsh/rdd-goal-tree/README.md#桌面端需求分组)。

### DSH 完整安装

需要 Windows 10/11、PowerShell 5.1+、`tar.exe`、Node.js 22.19+、pnpm 和 DSH CLI。插件要求 DSH 0.2.3-alpha.2 或更高版本。命令行和 Web 应使用同一个 `DSH_HOME`。

1. 在 [GitHub Releases](https://github.com/YaphetHayate/codeRDD/releases) 中找到同时提供 `coderdd-dsh-windows.zip` 和 `SHA256SUMS` 的版本，下载并[校验压缩包](./docs/dsh-install-llm.md)。如果只有单独的 `.tgz`，请向维护者索取完整 ZIP，或按[构建说明](./docs/installation.md#一体化发布维护者)生成。
2. 将 ZIP 解压到新目录，双击 **`install.cmd`**。安装器会更新当前用户的引擎、9 个技能，以及默认 `web` profile 中的 Explore、Goal Tree 和 8 个角色预设。
3. 看到安装检查通过后，保存工作并重启 DSH Web。在目标项目中新建会话，选择 **RDD-PLANNER**。

**交给 AI 助手安装**时，可以直接复制这段话，并附上 [dsh-install-llm.md](./docs/dsh-install-llm.md) 和 ZIP。

> 请按 dsh-install-llm.md 为我安装 codeRDD。先确认我在用的 DSH Web 和数据目录，保留已有配置与模型映射。安装后检查插件和角色预设，告诉我还需要手动完成哪些步骤。

<details>
<summary>使用命令行安装，或检查指定的 profile</summary>

在解压目录中打开 PowerShell。使用其他 Web profile 时，将两条命令里的 `web` 换成实际名称。已双击安装的用户只需按需执行第二条。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install-rdd.ps1 -Offline . -Profile web
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install-rdd.ps1 -Status -Profile web
```

已注册新版 `coderdd` CLI 的用户也可以在解压目录中执行这组等价命令。

```powershell
coderdd dsh install --offline . --profile web
coderdd dsh status --profile web
```

`--offline` 表示从本地读取 codeRDD 发行包，pnpm 仍可能联网解析其他依赖。状态检查会核对引擎、技能、插件和预设。要验证模型访问，可在新会话中输入“只调用 `rdd_models` 列出可用模型，不创建任务”。

</details>

### 项目级安装

需要 Node.js 18+ 和 npm。下面的命令从源码注册 `coderdd`，首次使用时执行一次。请保留源码目录，全局命令会引用这里的构建产物。

```bash
git clone https://github.com/YaphetHayate/codeRDD.git
cd codeRDD
npm run register
```

接着，在**要开发的项目根目录**打开终端，执行以下命令并按提示选择客户端和角色。

```bash
coderdd init .
```

安装后可以查看 `.rdd/install.json` 确认安装选项。角色技能保存在 `.rdd/skills/`，客户端通过链接发现它们。

| 客户端 | 安装时的选择 | 技能发现目录 |
| --- | --- | --- |
| OpenCode | 选择 OpenCode | `.agents/skills/` |
| ZCode | 选择 OpenCode 创建共享技能目录。需要 ZCode 专用探索助手时再勾选 ZCode | `.agents/skills/` |
| Claude Code | 选择 Claude Code | `.claude/skills/` |
| Codex、Warp | 选择 OpenCode 以创建共享技能目录，同时会生成 OpenCode 配置 | `.agents/skills/` |

项目级安装提供角色技能。要在 DSH 中使用自动交接和目标树状态条，请完成上面的 DSH 完整安装。两种方式可以共存，项目中的同名技能优先。详见[安装布局与冲突处理](./docs/installation.md#冲突合并规则)。

## 试跑一个需求

假设你想给订单列表增加导出功能。在 DSH 中把下面的需求发给 **RDD-PLANNER**，它会先安排 PM 澄清需求。使用项目技能时，直接选择 **RDD-PM**，支持斜杠命令的客户端可输入 `/rdd-pm`。

> 给订单列表加一个“导出 CSV”按钮。导出结果要遵循当前筛选条件，中文在 Excel 里打开不能乱码。请先和我确认导出范围、空结果的处理和验收标准，等我确认后再开发。

这个例子里，“当前筛选条件”仍有两种解释。只导出屏幕上这一页，还是导出所有匹配的订单？这项决定会同时影响查询方式、界面提示和测试用例。

1. **确认需求**。假设你选择导出全部匹配订单，PM 就可以把它写成可验证的条件。例如，在每页 20 条、筛选后共 53 条的情况下，CSV 应包含 53 条数据记录。
2. **安排实现**。小改动可直接交给 DEV。需要协调接口、交互和测试时，PLANNER 用目标树记录依赖，安排 CTO、UX 和 QA 分别准备方案与用例，再由 DEV 实现。
3. **独立验收**。QA 检查记录数、筛选条件、中文编码和空结果。若文件里只有 20 条，DEV 根据复现步骤修复，QA 再次验证。

不同角色在各自的会话里工作，通过归档文件交接。普通流程会在切换前请你确认下一个角色。长任务由 PLANNER 跟踪节点进度，中断后可以从已保存的状态恢复。参见[角色交接协议](./rdd-engine/references/transition-guide.md)和[运营看板交付案例](./docs/case-ops-dashboard.md)。

## 角色与预设

codeRDD 提供 **8 个角色技能**，加上 `rdd-engine` 共 9 个技能。DSH 默认提供 **8 个预设**，由下表前 7 个角色和负责调度的 PLANNER 组成。AUDITOR 提供独立审视能力，默认由规划者安排审视，独立会话预设可按需生成。

| 角色 | 技能入口 | 主要产出 |
| --- | --- | --- |
| [PM](./rdd-pm/SKILL.md) | `/rdd-pm` | 需求范围、场景、任务和验收标准 |
| [CTO](./rdd-cto/SKILL.md) | `/rdd-cto` | 技术方案、接口约定与实现约束 |
| [UX](./rdd-ux/SKILL.md) | `/rdd-ux` | 交互流程、界面设计与原型 |
| [DEV](./rdd-dev/SKILL.md) | `/rdd-dev` | 代码实现、修复与自检结果 |
| [QA](./rdd-qa/SKILL.md) | `/rdd-qa` | 测试用例、复现步骤与独立验收结论 |
| [EVAL](./rdd-eval/SKILL.md) | `/rdd-eval` | 交付质量与协作效率复盘 |
| [PSE](./rdd-pse/SKILL.md) | `/rdd-pse` | README、项目上下文和代码规范 |
| [AUDITOR](./rdd-auditor/SKILL.md) | `/rdd-auditor` | 实现前对需求和设计的独立审视意见 |

## 核心能力

| 想解决的问题 | 可以使用的功能 |
| --- | --- |
| 新会话又在查同一段代码 | [探索缓存](./docs/exploration-cache.md)让多个角色复用已验证的代码摘要。DSH 中的 `rdd_explore` 可在未命中时派发探索任务。 |
| 长任务中断后，想知道谁在做什么、下一步做什么 | [目标树](./docs/goal-tree.md)记录任务依赖、认领、进度和预算，支持中断恢复。 |
| 多个任务同时改文件，很难分清归属 | [任务变更集](./rdd-engine/references/task-changes.md)记录每个任务涉及的文件，提示多个任务改动同一路径的情况。 |
| 想知道这次改动该跑哪些测试 | [测试中心](./rdd-engine/references/testing-center.md)按变更筛选用例，预览回归范围并查看执行历史。 |
| 想查看需求归档、交付进度或缓存命中率 | [运营看板](./docs/ops-dashboard.md)在本机读取项目数据，也提供配置管理入口。在 codeRDD 源码根目录运行 `.\ops-dashboard.cmd` 即可启动。 |
| 想为不同角色指定模型，或排查自动交接 | [DSH 适配指南](./docs/dsh-integration.md)介绍插件加载、预设模型、会话创建与回调。 |

## 更新与卸载

使用 `coderdd` CLI 时，在目标项目根目录先预览更新范围。Windows 上的默认更新也可能影响其他项目共用的用户级技能与 DSH 插件。

| 目的 | 命令 |
| --- | --- |
| 预览将更新的目录和组件 | `coderdd update --dry-run` |
| 仅更新当前项目安装清单里的内容 | `coderdd update --project-only` |
| 按组件更新，项目级优先，已有用户级组件兜底 | `coderdd update` |
| 卸载项目技能和链接，保留运行数据 | `coderdd uninstall .` |

使用 DSH 完整包时，解压新版 ZIP 并重新运行 `install.cmd` 即可升级。卸载 DSH 组件、切换 profile 或从指定发行包更新，见[更新与卸载指南](./docs/installation.md#更新与卸载)及 [DSH 安装手册](./docs/dsh-install-llm.md#4-验收并交接)。

## 源码导航

- [rdd-engine/](./rdd-engine/) 包含工作流脚本、[协议文档](./rdd-engine/references/)和本地看板。
- [dsh/](./dsh/) 包含 Explore、Goal Tree 和生成的角色预设。角色定义来自各自目录中的 `SKILL.md`。
- [src/](./src/) 包含 TypeScript 安装器，[bin/](./bin/) 提供命令入口。
- [scripts/](./scripts/) 包含构建、安装、发布和验证脚本。完整包的生成步骤见[维护者发布指南](./docs/installation.md#一体化发布维护者)。

[MIT 许可证](./LICENSE)
