# 安装指南

> 本文档承接 README「安装」节的全部细节。README 只保留形态速查表,安装操作、布局规则与维护者发布流程都在这里。

## 安装形态选型

| 形态 | 适用人群 | 一句话入口 | 章节 |
|------|---------|-----------|------|
| **DSH 一体化安装**(主入口) | Windows + DSH Web 用户，安装全部四件 | `install-rdd.ps1` 统一安装器 | [下文](#一体化安装dsh-用户主入口) |
| **源码安装**(推荐) | 开发者 / 贡献者,改源码即时生效 | `npm run register` → `coderdd init .` | [下文](#方式一源码安装推荐) |
| **npm 安装**(规划中) | 待发布 | `npm i -g coderdd` | [下文](#方式二npm-安装规划中) |
| 引擎 CLI 独立安装 | 只要 rdd-engine 命令行(技能已由其他渠道安装) | `rdd-engine.tgz` + `install-rdd-engine.ps1` | [下文](#引擎-cli-独立安装rdd-enginetgz免克隆-coderdd) |
| 角色体系用户级安装 | 单独安装 9 个技能 | `rdd-skills.tgz` + `install-rdd-skills.ps1` | [下文](#角色体系用户级安装rdd-skillstgz) |

## 一体化安装（DSH 用户主入口）

**推荐使用 ZIP**。从含完整包的 GitHub Release 下载 `coderdd-dsh-windows.zip`，核对同一发布的 `SHA256SUMS`，解压，双击 `install.cmd`。默认安装到当前用户的 `web` profile，结束后保存工作、重启 DSH 并新建 RDD-PLANNER 会话。v1.0.1 不具备这个安装入口。开发者可按本文末尾步骤构建完整包。

**让助手代装**时，提供 [LLM 安装手册](./dsh-install-llm.md) 和完整包。手册内有给用户复制的提示词、下载校验、迁移注意事项及验收步骤。

要求 Windows 10/11、PowerShell 5.1+、tar.exe、Node.js 22.19+、pnpm、与 Web 使用同一数据目录的 dsh 命令。插件声明 DSH ≥ 0.2.3-alpha.2。安装器使用 `DSH_HOME` 或默认的 `~\.dsh`。源码启动的 DSH 可在当前终端将 `$env:CODERDD_DSH_CLI` 设为已构建的 `apps/cli/lib/bin.js` 绝对路径，在同一终端执行下方命令。

在解压目录中也可以使用以下命令。指定其他 Web profile 时，每条命令都要传入相同的 `-Profile`。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-rdd.ps1 -Offline . -Profile web
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-rdd.ps1 -Status -Profile web
```

已有本仓新版 CLI 时，下面的命令调用同一个安装器。在线模式要求目标 Release 提供四个固定名 tgz、带预设补丁的 rdd-skills 1.1.0+ 和 SHA256SUMS。默认先将 latest 解析为具体标签，也可以用 `--release vX.Y.Z` 固定版本。

```powershell
coderdd dsh install --offline . --profile web
coderdd dsh status --profile web
# 完整发布上线后可以使用在线模式
coderdd dsh install --profile web
```

- **安装范围**包括用户引擎、9 个技能、Explore、Goal Tree 和 8 个默认角色预设。三个 bundle 由 DSH 统一登记，预设随 profile 生效。项目级 `coderdd init .` 独立使用，项目内同名技能优先。
- **升级**时用新版包重跑。安装器会替换同名技能，保留已有模型映射，不自动写入特定提供商。预先备份手改文件。若遇到 home 或 profile 补丁中已有 `preset-rdd-*` 插入行，先备份、对照并迁移重复行，保留其他设置。不要覆盖整份用户补丁。
- **排障**时先看第一个错误。校验失败或旧包缺少 bundle 时会在注册前停止。部分安装后可以重跑。保留 `~\.rdd\skills\packages` 下的包供 pnpm 使用。`-Offline` 仅表示从本地读取 codeRDD 发行文件，pnpm 的其他依赖可能需要联网。
- **卸载**时在解压目录执行 `powershell -NoProfile -ExecutionPolicy Bypass -File .\install-rdd.ps1 -Remove -Profile web`。同一 DSH_HOME 的其他 profile 仍引用组件时保留共享文件。安装包缓存、模型配置和项目数据保留。
- **检查边界**见 [DSH 适配](./dsh-integration.md)。`-Status` 会核对账本、落盘文件、profile 登记和实际组合配置。模型路由与跨会话投递需要启动宿主另测。

## 方式一：源码安装（推荐）

分两步：先在 codeRDD 仓根注册全局 `coderdd` 命令（一次性），之后在任意目标项目里安装。

**第 1 步：注册全局命令**（在 codeRDD 仓库根执行）

```bash
git clone https://github.com/YaphetHayate/codeRDD.git
cd codeRDD
npm run register     # 依赖检查 -> 构建 -> npm link -> 自检，输出后续指引
```

**第 2 步：安装到目标项目**（在任意目标项目根执行）

```bash
coderdd init .                                # 交互式：选择 AI 客户端与角色
coderdd init . --tools opencode,claude --yes  # 非交互（CI / 脚本）
coderdd init . --roles pm,cto,dev --yes       # 只装部分角色（engine 必装）
```

register 的行为与约定：

- 在目标项目根运行 `coderdd update`。源码链接版先编译 CLI，再按需构建和安装已有组件。编译失败时停止更新。预览和帮助使用上次编译的 CLI。
- 只有制作完整发行包时才需要 `node scripts/build-release.mjs`。多项目批量更新可在源仓运行 `scripts\update-projects.ps1`。
- **移除全局命令**：仓根 `npm run unregister`
- **源仓移动/重命名后链接失效**：回仓根重新 `npm run register`
- 与 `npm i -g coderdd` 占用同一命令槽位，后装者覆盖；历史命令名 `coderrdd` 保留为 bin 别名（等价 `coderdd`）
- PowerShell 若提示"无法加载脚本"：改用 `coderdd.cmd` 或执行 `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

## 方式二：npm 安装（规划中）

安装器已按 npm 包标准组织（`bin`/`files` 字段完备，`npm pack` 体积约 200 kB），待发布后即可：

```bash
npm i -g coderdd     # 或 npx coderdd init .
```

## 备选：直接调用（不注册全局命令）

在 codeRDD 仓库根执行 `npm install && npm run build` 后：

```bash
node /path/to/codeRDD/bin/coderdd.js init .
```

## 安装布局（唯一真实源 + 链接）

```
<target>/
├── .rdd/skills/rdd-<role>/          # 唯一真实源（8 个角色 skill 目录）
├── .agents/skills/rdd-<role>        # junction/symlink -> .rdd/skills/rdd-<role>
│                                    # OpenCode / ZCode / Codex / Warp 共享的中立发现路径
├── .opencode/                       # 仅 OpenCode 专属薄文件与配置
│   ├── agent/rdd-explore.md
│   ├── agent/ux-mockup-*.md         # UX mockup 子代理（装 ux 角色时由 sync-ux-subagents 同步管理）
│   └── package.json                 # 合并（备份后追加，不覆盖）
├── .claude/skills/rdd-<role>        # junction/symlink（Claude Code 不读 .agents/）
│   └── agents/rdd-explore.md
├── .zcode/agents/rdd-explore.md     # ZCode 子代理（选 zcode 时写入）
└── opencode.json                    # 合并（备份后追加，不覆盖）
```

ZCode 的 skill 发现同样走 `.agents/skills/`（与 OpenCode 共享，无需单独链接）；`--tools zcode` 只负责安装 `.zcode/agents/rdd-explore.md` 子代理。

Windows 下链接为 junction（无需管理员权限），macOS/Linux 为相对 symlink。`.rdd/` 下的 `changes/`、`handoff/` 等运行时数据由脚本自行创建，init 不会触碰；其中 `.rdd/exploration/` 为探索缓存运行时数据：`hot.json`（热区，新探索结果先落此，保留 7 天 / 容量 50 条，超期由 sweep 保底转正）+ `index.json`（持久层）+ `artifacts/`（配对产物）+ `search-config.json`（检索调参，可省，全字段有默认值）+ `vectors.json`（向量 sidecar，gitignore 的派生数据，可随时用 `explore-store.cmd -Type embed-backfill` 重建）。旧版安装过 OpenCode MCP 工具 `.opencode/tools/rdd_explore.ts` 的项目，该工具已废弃删除（与现行协议断裂且无人使用）：`coderdd uninstall` 会按安装清单清理，或手动删除该文件。

## 冲突合并规则

目标项目已有配置时，**合并而非覆盖**：

| 目标文件 | 策略 |
|---------|------|
| `.opencode/package.json` | `dependencies` 取并集，已存在的依赖保留目标版本 |
| `opencode.json` | `instructions` 追加 `docs/code-quality.md`（已存在则跳过），其他字段不动 |
| `docs/code-quality.md` | 已存在则跳过（用户可能已定制） |
| `.rdd/skills/` 与薄文件 | 内容相同跳过；内容不同且未 `--force` 则跳过并警告 |

## 更新与卸载

```bash
coderdd update .                # 按组件更新，项目级优先，用户级兜底
coderdd update --dry-run        # 预览目录、角色和插件，不构建、不写入
coderdd update --project-only   # 仅按项目清单更新
coderdd update --profile web --offline D:\release  # 用户组件使用指定发行包
coderdd uninstall .  # 删链接/薄文件/角色目录，还原合并配置；保留 .rdd 运行时数据
```

在目标项目根运行。项目有 `.rdd/install.json` 时，沿用已选客户端和角色，直接复制当前 CLI 所在仓库的引擎与技能，包含尚未提交的改动。项目级引擎和同名角色优先，用户目录中对应副本保留。仅当项目内找不到可用引擎时，才尝试 `RDD_ENGINE_HOME` 指定的用户目录。该目录无效时继续尝试 `~/.rdd/engine/current`。项目清单损坏时先修复清单。

Windows 下还会根据用户安装账本刷新项目未覆盖的技能。无项目清单时只更新已有用户组件，包括账本登记的用户引擎。DSH 插件和内嵌角色正文的预设由 profile 加载，项目已安装同名角色时仍会更新这些共享组件。默认检查 `$env:DSH_HOME`（未设置时为 `~/.dsh`）和 `web`，只更新已登记的插件与预设。旧版生成的标准八角色 home 补丁会先备份再刷新。手写补丁需自行维护。更新影响共用这些组件的其他项目，重启 DSH 并开新会话加载。

若未设置 `DSH_HOME` 且 `~/.dsh` 不存在，更新会沿用技能账本登记的现有目录。构建插件需要已编译的 DSH 源码，优先使用 `DSH_CHECKOUT` 或 `RDD_DSH_CHECKOUT`，也会从 codeRDD 源仓依次查找 `../dsh/deepseek-harness` 和 `../dsh/deepseek-harness-master`。可用 `CODERDD_DSH_CLI` 指定 DSH CLI。使用不含构建脚本的 CLI 时，用 `--offline` 指定已解压的发行目录。用户级更新失败会返回非零，已完成的项目更新保留，修复后可重跑。首次安装仍用 `init` 或 `dsh install`。

多项目一键批量更新只处理项目清单，避免反复更新共享组件（在源仓执行；显式列表或自动发现同级受管项目，永远走本仓 `dist/` 构建——不吃陈旧的全局链接）：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\update-projects.ps1              # 自动发现：源仓父目录下 3 层内带 .rdd\install.json 的项目
powershell -ExecutionPolicy Bypass -File scripts\update-projects.ps1 -Projects D:\projA,D:\projB
powershell -ExecutionPolicy Bypass -File scripts\update-projects.ps1 -Depth 5     # 更深的嵌套布局
powershell -ExecutionPolicy Bypass -File scripts\update-projects.ps1 -ListOnly    # 只列发现结果，不更新
```

## init 参数

| 参数 | 默认 | 说明 |
|------|------|------|
| `[target]` | `.` | 目标项目根 |
| `--tools` | 交互选择 | 逗号分隔：`opencode,claude`；已检测到的客户端会预选 |
| `--roles` | 全部 | 逗号分隔：`engine,pm,cto,ux,dev,qa,eval,pse`（engine 必装） |
| `--force` | — | 覆盖内容不同的受管理文件 |
| `--yes` | — | 跳过交互，使用默认值 |

## 运行时依赖

- **Node.js 18+**（仅安装器需要）
- **git**（可选——rdd-engine 用它精确定位项目根；缺失或目标非 git 仓时按五级定位链降级：`RDD_PROJECT_ROOT` → `git rev-parse` → `.git` 祖先 → `.rdd/install.json` 祖先 → cwd，非 git 项目全量可用。协议见 [`rdd-engine/references/engine-location.md`](../rdd-engine/references/engine-location.md)）

## 旧版安装脚本（已移除）

`install.ps1` / `install.cmd` / `install.sh` 为旧版安装方式，安装布局与当前 CLI 不一致（角色目录平铺在项目根、仅适配 OpenCode），**不再维护，已从仓库删除**（追溯见 `git show a49105d:install.ps1`）。请改用 `coderdd init`。

旧脚本装过的项目没有自动卸载入口了，手工清理后重新 init：删项目根的 `rdd-*` 角色目录（含 `rdd-engine`）、`.opencode/` 下的旧脚本残留（`.rdd-install.json` 清单、`.rdd-install-backup/` 备份目录）及其写入的薄文件，再从 `opencode.json` / `.opencode/package.json` 里摘掉合并进去的条目。

## 引擎 CLI 独立安装（rdd-engine.tgz，免克隆 codeRDD）

只需要 rdd-engine 命令行工具（角色技能已由其他渠道安装，或只想在任意项目里直接用流转 / goal-tree 目标树 / 探索缓存 CLI）时，走独立分发通道：GitHub Release 提供固定名 `rdd-engine.tgz` 与配套安装器，**用户侧零 node/npm 依赖**。

**前置**：Windows 10 1803+（自带 `tar.exe`）、PowerShell 5.1+（git 可选：缺失或非 git 项目按五级定位链降级，数据落点回退安装根/cwd，见[运行时依赖](#运行时依赖)）。

```powershell
# 1) 从 GitHub Release 下载 rdd-engine.tgz 与 scripts/install-rdd-engine.ps1
# 2) 安装到用户级引擎落点（~\.rdd\engine\<版本>\ + current junction + manifest.json 账本）
powershell -ExecutionPolicy Bypass -File install-rdd-engine.ps1 -Tarball .\rdd-engine.tgz
# 3) 自检（安装器末尾会自动执行一次；也可手动验证）
& "$HOME\.rdd\engine\current\scripts\rdd-flow.cmd" -Command version
```

安装后，技能 / 文档中的 `$rdd` 三级定位链 snippet 在任意项目自动命中引擎（项目内 `rdd-engine` → `RDD_ENGINE_HOME` → `~\.rdd\engine\current`），无需手工配置路径；链序 / 判据 / 失败语义的协议单源见 [`rdd-engine/references/engine-location.md`](../rdd-engine/references/engine-location.md)（随 tarball 与脚本同版本分发）。

- **升级**：对新版本 tarball 重跑安装器（`current` junction 原子翻转，多版本目录共存）
- **回滚**：对旧版本 tarball 重跑安装器
- **卸载**：删除 `~\.rdd\engine\`（含 `current` junction 与 `manifest.json` 账本）
- **PATH shim**：`-AddToPath` 开关 opt-in 把 `current\scripts` 加入用户 PATH，仅为人类终端便利——PATH 变更不影响运行中的会话，技能定位始终走文件系统定位链（确定性）
- **junction 失败的降级**（OneDrive 重定向等特殊 profile）：安装器会打印 `setx RDD_ENGINE_HOME "<版本目录>"` 指引，新会话在项目引擎缺失时会尝试该目录
- **适用边界**：`start-role` 的 Plus 后端仅定制环境生效（标准 DSH 环境自动降级 CLI 后端，交接主载体是 handoff/start 输出）；`sync-ux-subagents` 为 opencode 流专用（标准 DSH 惰性）
- **构建（维护者）**：仓根 `node scripts/build-engine-package.mjs` 产出 `dist/engine/rdd-engine.tgz`（固定名）+ `dist/engine/rdd-engine-<版本>.tgz`（带版本名归档）双产物；`--check` 为 CI 校验模式（含旧定位 snippet 残留零容忍检查）

## 角色体系用户级安装（rdd-skills.tgz）

独立脚本 `scripts/install-rdd-skills.ps1 -Tarball .\rdd-skills.tgz` 会把 9 个技能放到 `$DSH_HOME\skills` 并保留旧版 `.agent-presets` 文件布局。DSH 0.2 起，预设需通过补丁层注册，单独运行此脚本无法激活预设。完整安装器会将同一个技能包作为 `@coderrdd/rdd-skills` bundle 注册，并跳过旧目录。包内的 `rdd-engine` 技能仅提供 SKILL.md，脚本和协议文档由独立引擎包提供。

## 一体化发布（维护者）

在 Windows 下准备已安装依赖并构建好类型声明的兼容 DSH 源码。两个历史构建脚本读取不同的变量，指向同一份源码。普通使用者不需要 DSH 源码。

```powershell
$env:DSH_CHECKOUT = (Resolve-Path ..\dsh\deepseek-harness).Path
$env:RDD_DSH_CHECKOUT = $env:DSH_CHECKOUT
npm run build
node scripts\build-release.mjs
node scripts\build-release.mjs --check
# 使用全新测试目录执行 ZIP、CLI、配置冲突、校验失败和卸载测试
./scripts/test-dsh-install.ps1
```

默认标签来自根 package.json，另可指定 `--tag vX.Y.Z`。用隔离 profile 验证 ZIP 后，将 `dist/release` 下的 8 个 tgz（四个固定名与四个带版本名）、`coderdd-dsh-windows.zip` 和 `SHA256SUMS` 一起上传到同一个 GitHub Release，正文使用 `release-notes.md`。根 npm 包只带安装脚本，在线安装仍依赖 GitHub 资产。发布前请检查本地未提交文件是否应该进入发布包。

### DSH 市场的分发边界

[官方索引格式](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/user/guide/plugin-market.md) 的来源是 npm 或固定 Git 提交，可指定子目录。GitHub Release 的 tgz URL 可用于手工安装插件，不能直接用作该索引的 source。根包 `coderdd` 是 CLI，两个插件目录依赖本地 DSH 类型声明，Git 中未跟踪 `lib/`。将仓库根地址填进市场无法得到完整运行环境。

建议先分发 ZIP。若要接入市场，发布预编译的 Web bundle，组合两个插件和八个预设，并保留客户端入口。引擎和角色引用目前仍依赖用户目录，下一步可以把它们打进包并调整路径解析，或提供用户明确触发的初始化命令。用干净 profile 验证升级、卸载、模型路由和交接，再按实际发布的 npm 版本或 Git 提交生成索引。当前这一版没有发布市场条目。
