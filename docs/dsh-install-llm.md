# 让 AI 助手安装 codeRDD for DSH Web

把本文件连同 `coderdd-dsh-windows.zip` 交给能使用本机 PowerShell 的助手，或发送下面这段话。

> 请按 codeRDD 的 docs/dsh-install-llm.md 为当前用户安装 DSH Web 完整版。优先使用我给的 ZIP，或从 YaphetHayate/codeRDD 的同一份正式 Release 获取完整包。先看本机 DSH 的启动方式和已有配置，不动项目文件或已有模型映射。完成后报告安装位置、版本、实际加载的预设和仍需要我操作的步骤。如果没有完整包、找不到我在用的 DSH 或遇到配置冲突，请停在对应步骤并给出具体原因。

## 1. 确定宿主

适用于 Windows 10/11，以及命令行与 Web 共用同一个 DSH_HOME 的 DSH。以下命令在 PowerShell 执行。默认选 `web`，用户指定其他 Web profile 时统一替换。若用户用独立桌面版、源码启动器或自定义目录，先从其启动设置确认 CLI 和数据目录。不要为了让检查通过而新装另一份 DSH。不要输出密钥、整份配置或完整的 `--dump-config`。

```powershell
$profileName = 'web'
Get-Command pnpm,node,tar.exe,powershell.exe -ErrorAction Stop
# 源码部署且没有 dsh 命令时，先将下行改成实际路径并去掉注释
# $env:CODERDD_DSH_CLI = (Resolve-Path 'D:\path\to\deepseek-harness\apps\cli\lib\bin.js').Path
if ($env:CODERDD_DSH_CLI) { node $env:CODERDD_DSH_CLI --version } else { dsh --version }
pnpm --version
node --version
$homeDir = if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $HOME '.dsh' }
$homeDir
```

要求 Node.js ≥ 22.19、PowerShell 5.1+、pnpm 和 DSH CLI。两个插件声明 DSH ≥ 0.2.3-alpha.2，实际兼容性由 DSH 判断。安装会更新选定 profile 的三个包，替换用户级同名技能和引擎版本目录。已有手改内容先备份。遇到同名 junction、旧版 `preset-rdd-*` 补丁或非标准部署，保留原文件，确认迁移方式。无需管理员权限，不改变系统执行策略。

## 2. 获取一份完整包

**已有本地可信 ZIP** 时，先与提供者给出的 SHA-256 核对，再解压到新目录。以下用 `$dir` 表示里面含 `install-rdd.ps1` 的目录。若已经解压，在该目录执行 `$dir = (Get-Location).Path`，跳到第 3 步。

**从公开 Release 获取** 时，以下脚本会先检查附件。旧版 v1.0.1 没有完整 ZIP，不能拿旧包搭配新安装器。如果最新发布也没有完整 ZIP，报告缺件并请提供维护者构建的 ZIP。不要执行分支上的远程脚本。

```powershell
$ErrorActionPreference = 'Stop'
$rel = Invoke-RestMethod 'https://api.github.com/repos/YaphetHayate/codeRDD/releases/latest'
$zip = 'coderdd-dsh-windows.zip'
if ($zip -notin $rel.assets.name -or 'SHA256SUMS' -notin $rel.assets.name) {
    throw "Release $($rel.tag_name) 缺少完整包或校验清单"
}
$work = Join-Path $env:TEMP ("coderdd-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
foreach ($file in @('SHA256SUMS', $zip)) {
    $url = ($rel.assets | Where-Object name -eq $file).browser_download_url
    Invoke-WebRequest -UseBasicParsing $url -OutFile (Join-Path $work $file)
}
$archive = Join-Path $work $zip
$hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
if (-not (Get-Content (Join-Path $work 'SHA256SUMS') -Encoding UTF8 |
    Where-Object { $_ -match "^$hash\s+coderdd-dsh-windows\.zip$" })) { throw 'ZIP 校验失败' }
$dir = Join-Path $work 'installer'
Expand-Archive -LiteralPath $archive -DestinationPath $dir
```

同一发布的校验清单可以发现下载损坏或混包。只信任已确认的发布来源。

## 3. 执行一次并检查

```powershell
$installer = Join-Path $dir 'install-rdd.ps1'
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -Offline $dir -Profile $profileName
if ($LASTEXITCODE -ne 0) { throw '安装未完成，先检查上面的第一个错误' }
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -Status -Profile $profileName
if ($LASTEXITCODE -ne 0) { throw '配置检查未通过' }
```

若已注册带 `dsh` 子命令的新版 CLI，也可直接用 `coderdd dsh install --offline "$dir" --profile web` 和 `coderdd dsh status --profile web`。两条路线任选其一。缺少 ZIP 而只有 CLI 时，`coderdd dsh install --release <tag>` 要求该 Release 同时提供四件新版 tgz 和 SHA256SUMS。不要用 `coderdd init .` 代替用户级安装。

安装器先校验四个 tgz，再调用 DSH 的包管理器。即使使用本地包，pnpm 仍可能为已有依赖访问网络。失败后修复报错，使用同一目录重跑，部分成功的步骤不会自动回滚。

## 4. 验收并交接

- `-Status` 应返回 0，显示引擎和技能账本一致、9 个 SKILL.md、Explore 和 Goal Tree、8 个预设。默认包含 PM、CTO、UX、DEV、QA、EVAL、PSE、PLANNER。Auditor 提供技能，独立预设未默认开启。
- 报告实际的 profile、DSH_HOME、版本、检查结果。引擎位于 `~\.rdd\engine\current`，技能位于 `$DSH_HOME\skills`。保留 `~\.rdd\skills\packages`，pnpm 的本地引用依赖它。项目技能可能覆盖用户技能。
- 请用户保存工作并重启目标 DSH profile。避免中断正在运行的会话。在新会话选 RDD-PLANNER，输入“仅调用 rdd_models 列出可用模型，不创建任务、不改文件”。如有可用运行记录，再核对 Goal Tree 状态条。空项目不显示状态条也可能是正常的。
- 配置检查无法验证模型调用和跨会话回调。没有进行在线测试时明确标为未测。遇到模型路由报错，检查用户级或项目级 `.rdd/preset-models.json` 的对应条目，未经许可不改映射、不创建会话。完整安装默认沿用部署配置。
- DSH 0.2.3-alpha.2 测试环境中，pnpm 可能提示宿主提供的 peer 依赖缺失，`--dump-config-schema` 对自带预设和扩展预设均可能报 `unrecognized Loader tree carrier`。检查 `-Status`、实际 Web 启动情况与角色列表。不要据此自动给 profile 安装另一套宿主依赖。
- 不自动卸载。用户明确要求时才执行 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -Remove -Profile $profileName`。同一 DSH_HOME 内其他 profile 仍引用组件时保留共享安装。若多个 DSH_HOME 共用同一个 Windows 账户，卸载前先核对共享引擎和技能账本。

