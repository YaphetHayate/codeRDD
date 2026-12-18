# 引擎定位链协议（engine-location）

> **定位**：rdd-engine CLI 定位方式的协议单源。所有角色技能 / dsh preset / 文档中的 `$rdd` 定义块必须逐字嵌入本文「规范 snippet」，不得自行改写。
> **同版本分发**：本文位于 `references/`，随引擎 tarball 与脚本同版本打包分发——协议文档永远与脚本配套（安装侧看 tarball 内副本，开发侧看本文件）。
> **维护规则**：链序 / 判据 / 失败语义任何变更只改本文 + 规范 snippet，再由各技能机械同步（旧 snippet 残留检查见 `scripts/build-engine-package.mjs --check`）。

## 三级定位链

调用 rdd-engine CLI 前，按以下顺序解析引擎根（`$rdd`）：

| 级 | 候选 | 说明 |
|----|------|------|
| ① | 项目内查找 | 依次检查 `rdd-engine`、`.rdd/skills/rdd-engine`、`.agents/skills/rdd-engine`、`.claude/skills/rdd-engine`、`.opencode/skills/rdd-engine`、`.zcode/skills/rdd-engine`。固定路径均未命中时再搜索项目内的历史布局 |
| ② | `$env:RDD_ENGINE_HOME` | 用户级自定义目录。只在项目查找失败后尝试，可指向具体版本目录（如 `~\.rdd\engine\1.0.0`）。未设置或路径无效时继续尝试③ |
| ③ | `~\.rdd\engine\current` | 用户级独立安装默认落点；`current` 是指向具体版本目录的 junction（见「用户级安装布局」） |

**判据**：三个候选统一以 `scripts\rdd-flow.cmd` 存在性判定有效。目录名不足以采信——防止无关同名目录误命中，也保证三候选之间无语义分叉。

项目有可用引擎时，角色始终使用项目版本。即使在当前进程中临时设置 `RDD_ENGINE_HOME`，也只能覆盖用户级默认目录。该变量不改变 `coderdd update` 的安装目标。DSH 探索插件的 `engineRoot` 是独立配置。

## 规范 snippet

**单行嵌入版**——技能 / preset / 文档逐字复制此行，置于命令调用之前：

```powershell
$rdd = & { $ErrorActionPreference='SilentlyContinue'; function Find-RddEngine($p) { if ($p -and (Test-Path -LiteralPath "$p\scripts\rdd-flow.cmd" -PathType Leaf)) { $p } }; $t=$env:RDD_PROJECT_ROOT; if (!$t) { try { $t=git rev-parse --show-toplevel 2>$null } catch {} }; if (!$t) { $t=$PWD.Path; for ($d=$PWD.Path; $d; $d=Split-Path $d -Parent) { if ((Test-Path -LiteralPath "$d\.rdd") -or (Test-Path -LiteralPath "$d\.git")) { $t=$d; break } } }; foreach ($s in 'rdd-engine','.rdd\skills\rdd-engine','.agents\skills\rdd-engine','.claude\skills\rdd-engine','.opencode\skills\rdd-engine','.zcode\skills\rdd-engine') { if ($x=Find-RddEngine "$t\$s") { return $x } }; if ($t -and (Split-Path $t -Parent)) { $q=@($t); for ($i=0; $i -lt 3 -and $q.Count; $i++) { $next=@(foreach ($d in Get-ChildItem -LiteralPath $q -Directory -ErrorAction SilentlyContinue) { if (!($d.Attributes -band 1024) -and $d.Name -notin 'dist','build','node_modules','outputs','work','vendor','assets','target') { $d.FullName } }); foreach ($p in $next) { if ($x=Find-RddEngine "$p\rdd-engine") { return $x } }; $q=$next } }; if ($x=Find-RddEngine $env:RDD_ENGINE_HOME) { return $x }; Find-RddEngine "$HOME\.rdd\engine\current" }; if (!$rdd) { throw "rdd-engine 未定位，请运行 coderdd update 或设置 RDD_ENGINE_HOME，详见 rdd-engine/references/engine-location.md" }
```

项目根优先使用 `RDD_PROJECT_ROOT`，其次使用 Git 顶层目录。没有 Git 时，从当前目录向上找包含 `.rdd` 或 `.git` 的目录，最后使用当前目录。已知路径全部未命中时，按层检查最多三层子目录里的 `rdd-engine`，跳过链接目录、构建产物、依赖目录、`outputs`、`work` 和无权读取的子目录。用户安装只在项目内查找失败后使用。

> snippet 刻意零 `|` 管道字符：嵌入 markdown 表格行时不破坏表格列。兼容 Windows PowerShell 5.1 / pwsh 7+ 与受限语言模式（ConstrainedLanguage）。

## 失败语义（fail-loud）

三级候选全 miss 时，snippet 以 `throw` 中止并输出可操作指引（安装通道 + 本协议文档路径），**绝不静默返回空值**——空值会把排障成本转嫁给后续每一条 `& "$rdd\scripts\..."` 调用。看到该错误时按序排查：

1. 确认当前项目路径正确，项目安装目录包含 scripts/rdd-flow.cmd，可用 RDD_PROJECT_ROOT 显式指定根目录。
2. **独立安装**：从 GitHub Release（codeRDD 仓库）下载 `rdd-engine.tgz` 与 `scripts/install-rdd-engine.ps1`，运行安装器落到 `~\.rdd\engine\`（详见 codeRDD README「引擎 CLI 独立安装」）；
3. 若用户级 junction 不可用，可执行 `setx RDD_ENGINE_HOME "<具体版本目录>"`（如 `C:\Users\<u>\.rdd\engine\1.0.0`）。新会话在项目未命中时会尝试该目录。
4. **版本诊断**：命中后可用 `& "$rdd\scripts\rdd-flow.cmd" -Command version` 输出 `version` + `engineRoot` 自检。

## 用户级安装布局

```
~\.rdd\engine\
├── <version>\            # 各版本目录共存（如 1.0.0\），内容 = tarball 解包（package.json + scripts\ + references\）
├── current               # junction → 当前版本目录（升级 = 翻转 junction，原子、免管理员）
└── manifest.json         # 版本账本：current 指针 + 已装版本清单 + 安装历史（供一体化 release 编排消费）
```

- 安装器：codeRDD 仓 `scripts/install-rdd-engine.ps1`（`-Tarball` 指定 tarball，`-AddToPath` 默认关闭）。
- 升级：对新版本 tarball 重跑安装器 → 新版本目录落位 → `current` 翻转 → `manifest.json` 记账；回滚 = 对旧版本 tarball 重跑安装器。
- 卸载：删除 `~\.rdd\engine\`（含 `current` junction 与 `manifest.json`）。
- PATH shim（`-AddToPath`）仅为人类终端便利，opt-in：PATH 变更对已运行会话不生效，技能定位一律走文件系统定位链（确定性）。

## 项目根定位链（repoRoot / 数据落点）

> **定位**：rdd-engine 数据面（`.rdd/changes|goal-trees|labs|exploration`）的项目根解析协议单源。与上文「三级定位链」正交：那条链回答"引擎在哪"，本链回答"数据落在哪"。

数据面脚本（explore / explore-store / goal-tree / goal-tree-leaf / delivery-bridge / rdd-flow / start-role / sync-ux-subagents / tips / openspec-sync 共 10 个）统一以 `Resolve-RepoRoot` 定位项目根，链序固定：

| 级 | 候选 | 说明 |
|----|------|------|
| ① | `$env:RDD_PROJECT_ROOT` | 显式指定项目根，最高优先级。指向不存在的目录时数据面脚本报错。建议仅在当前进程中设置，持久设置会影响其他项目。安装器不会自动写入 |
| ② | `git rev-parse --show-toplevel` | git 可用且在仓内 → 最准：worktree / submodule / `GIT_DIR` 语义全部继承 |
| ③ | 最近 `.git` 祖先 | ② 的纯文件系统孪生：git 二进制缺失、或 dubious-ownership 拒绝时兜底；`.git` 为文件（worktree/submodule 形态）同样命中 |
| ④ | 最近 `.rdd/install.json` 祖先 | 非 git 项目的锚点：`coderdd init` 写下的安装清单即"此目录为 RDD 项目根"的声明；从子目录运行时自动回到安装根 |
| ⑤ | 回退 cwd | 最后兜底——与 dsh 插件 `findRepoRoot` 同规则（生态一种心智模型；插件实现为其 ③+⑤ 子集） |

**链序约束**：②③ 在前，保证所有现存 git 项目的根解析**逐字节不变**（回归锚点，含"init 装进大仓子目录、数据落外层根"的历史形态——不迁移）；④⑤ 只救援 git 说"不是仓库"的树，那里此前是直接报错，不存在回归面。

**维护规则**：`Resolve-RepoRoot` 为冻结镜像（与 hot-zone 常量同款约定），10 个脚本逐字复制（新增数据面脚本时同步加入镜像清单与测试）；`tests/test-repo-root-fallback.ps1` 校验镜像一致性（全等 + 每脚本 `git rev-parse` 恰好出现一次）。链序 / 判据 / 失败语义任何变更只改本文 + 函数模板，再机械同步。

## 向后兼容声明

- **codeRDD 开发流**优先命中仓内 `rdd-engine/`。
- **v1 coderrdd 项目安装布局**直接命中 `.rdd/skills/rdd-engine`，无需扫描目录。
- **旧定位 snippet**（`Get-ChildItem -Filter 'rdd-engine' | Select-Object -First 1`）已被本文规范 snippet 取代：链序、判据（`scripts\rdd-flow.cmd` 存在性）与 fail-loud 语义均以本文为准；旧 snippet 在源码中残留 = 构建检查失败。

## 边界与适用范围

- **仅 Windows**（本期验收）：`.cmd` 包装器 + junction；pwsh 跨平台预留后续评估。
- **git 可选**：引擎数据落点（`.rdd/changes|goal-trees|labs|exploration`）按「项目根定位链」解析——git 仓内走 `git rev-parse`（与历史行为逐字节一致）；无 git / 非 git 项目依次回退 `.git` 祖先 → `.rdd/install.json` 祖先 → cwd，CLI 全量可用；`RDD_PROJECT_ROOT` 可显式覆盖（安装器不代写）。
- **start-role**：Plus 后端（`RDD_RUNTIME=app`）仅定制环境生效；标准 DSH 环境无此变量，脚本内建自动降级 CLI 后端，交接主载体是 handoff/start 输出——随包分发，零改动。
- **sync-ux-subagents**：opencode 流专用；标准 DSH 环境惰性（不调用即无影响）——随包分发，零改动。
