#Requires -Version 5.1
<#
.SYNOPSIS
  skills-package-integrity 验收探针（需求 2026-12-10-skills-package-missing-files）。

.DESCRIPTION
  覆盖验收标准 1-6（正向 + 反向/边界）：
    TC-010  --check 不落盘（border）       —— CI 模式零副产物、不重写已产出 tarball
    TC-001  全量构建退 0（AC1 pos）        —— node scripts/build-skills-package.mjs
    TC-002  staging 含四个漏包文件（AC1 pos）—— CTO 两模板 + UX 配置/资产
    TC-003  源 → staging 全量一致（AC2 pos）—— 8 流程角色 68 件逐字节 + engine 仅 SKILL.md
    TC-004  tarball 成员覆盖（AC4 pos）    —— 四个目标文件在 tarball 内
    TC-005  S5 防回归闸（AC3 neg）         —— 拷贝规则被收窄 → 退 1 并点名缺失文件
    TC-006  S4 成员校验闸（AC4 neg）       —— tarball 漏成员 → 退 1 并点名
    TC-007  内嵌模板同步（AC6 pos）        —— design-guide.md 副本 == design-template.md
    TC-008  隔离 DshHome 重装（AC5 pos）   —— 装到 %TEMP% 隔离 home 退 0 + 逐字节
    TC-009  真实 DshHome 装后态（AC5 border）—— 需求指定的 .dsh-0.2 四件与源码仓一致（只读）

  负向探针（TC-005 / TC-006）用构建脚本的临时副本实施：副本把 repoRoot pin 到本仓、
  把 staging/产物目录指向 %TEMP%、再注入一处退化改动——不改主线文件，也不写仓内产物。

  退出码：0 全绿 / 1 有失败。零联网（npm pack 走本地 staging）。
#>
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$script:BuildScript = Join-Path $script:RepoRoot 'scripts\build-skills-package.mjs'
$script:Staging = Join-Path $script:RepoRoot 'dist\skills-staging'
$script:Tarball = Join-Path $script:RepoRoot 'dist\skills\rdd-skills.tgz'
$script:RealDshHome = 'C:\Users\12892\.dsh-0.2'
$script:Work = Join-Path $env:TEMP ('qa-skills-pkg-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:Results = New-Object System.Collections.ArrayList

# 技能目录排除集（与 build-skills-package.mjs SKILL_ENTRY_EXCLUDES 独立声明：
# 测试侧不复用实现常量，避免"实现改了测试跟着错"）
$script:Excludes = @('.git', 'node_modules', '.DS_Store', 'Thumbs.db', 'desktop.ini')
$script:ProcessRoles = @('rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-auditor')
$script:TargetFiles = @(
    @{ Repo = 'rdd-cto\design-template.md';             Installed = 'skills\rdd-cto\design-template.md' },
    @{ Repo = 'rdd-cto\design-decisions-template.md';   Installed = 'skills\rdd-cto\design-decisions-template.md' },
    @{ Repo = 'rdd-ux\ux_subagent.json';                Installed = 'skills\rdd-ux\ux_subagent.json' },
    @{ Repo = 'rdd-ux\templates\mockup-gallery.html';   Installed = 'skills\rdd-ux\templates\mockup-gallery.html' }
)

function Assert-True {
    param([bool]$Cond, [string]$Name, [string]$Detail = '')
    [void]$script:Results.Add(@{ name = $Name; ok = $Cond })
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Read-Utf8 {
    param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function New-WorkDir {
    param([string]$Name)
    $dir = Join-Path $script:Work $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Get-Sha256 {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

# 外部进程以重定向方式运行（不依赖管道 stdio，PS5.1 下 stdout/stderr 分开取证）
function Invoke-Proc {
    param([string]$FilePath, [string[]]$ArgList, [string]$Cwd)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (($ArgList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
    $psi.WorkingDirectory = $Cwd
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    # 两条流必须并发读：npm pack 的 stderr 有十余 KB，串行 ReadToEnd 会写满管道缓冲死锁
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()
    $stdout = $stdoutTask.Result
    $stderr = $stderrTask.Result
    return @{ exit = $proc.ExitCode; stdout = $stdout; stderr = $stderr; all = ($stdout + "`n" + $stderr) }
}

function Invoke-Build {
    param([string]$ScriptPath, [switch]$CheckOnly)
    $argList = @($ScriptPath)
    if ($CheckOnly) { $argList += '--check' }
    return Invoke-Proc 'node' $argList $script:RepoRoot
}

# 目录内容指纹（仓库根相对路径 + SHA-256），用于证明某次操作没有改动既有产物
function Get-TreeStamp {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 'ABSENT' }
    $rows = @(Get-ChildItem -LiteralPath $Path -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
        ($_.FullName.Substring($Path.Length + 1) -replace '\\', '/') + ':' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    })
    return ($rows -join '|')
}

# 源目录文件清单（仓库根相对，剔除排除集）——独立实现，不复用构建脚本的 listEntries
function Get-RepoFiles {
    param([string]$Role)
    $root = Join-Path $script:RepoRoot $Role
    $out = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
        $rel = $f.FullName.Substring($root.Length + 1)
        $segments = $rel.Split('\')
        $skipped = $false
        foreach ($seg in $segments) { if ($script:Excludes -contains $seg) { $skipped = $true; break } }
        if (-not $skipped) { $out += ($rel -replace '\\', '/') }
    }
    return @($out | Sort-Object)
}

# 构建脚本临时副本：repoRoot pin 到本仓，staging/产物落 TEMP，再注入一处退化改动
function New-BuildProbe {
    param([string]$Name, [string]$Anchor, [string]$Replacement, [switch]$RedirectOutputs)
    $dir = New-WorkDir $Name
    $text = Read-Utf8 $script:BuildScript
    $repoPosix = $script:RepoRoot -replace '\\', '/'
    $rootLine = "const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..')"
    if (-not $text.Contains($rootLine)) { throw "探针锚点失效（repoRoot 行）：$rootLine" }
    $text = $text.Replace($rootLine, "const repoRoot = '$repoPosix'")
    if ($RedirectOutputs) {
        $stagingLine = ": join(repoRoot, 'dist', 'skills-staging')"
        $outDirLine = "const outDir = join(repoRoot, 'dist', 'skills')"
        if (-not $text.Contains($stagingLine)) { throw "探针锚点失效（staging 行）：$stagingLine" }
        if (-not $text.Contains($outDirLine)) { throw "探针锚点失效（outDir 行）：$outDirLine" }
        $text = $text.Replace($stagingLine, (": '" + (($dir -replace '\\', '/') + "/staging'") ))
        $text = $text.Replace($outDirLine, ("const outDir = '" + (($dir -replace '\\', '/') + "/out'") ))
    }
    if (-not $text.Contains($Anchor)) { throw "探针锚点失效（退化改动点）：$Anchor" }
    $text = $text.Replace($Anchor, $Replacement)
    $probeFile = Join-Path $dir 'build-skills-package.mjs'
    Write-Utf8NoBom $probeFile $text
    return $probeFile
}

function Get-TarballMembers {
    param([string]$Path)
    $r = Invoke-Proc 'tar' @('-tzf', $Path) $script:RepoRoot
    if ($r.exit -ne 0) { throw "tar -tzf 失败: $($r.stderr)" }
    return @($r.stdout -split "`r?`n" | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_.Trim() -replace '^package/', '' })
}

# ---------------------------------------------------------------------------
# TC-010（边界）：--check 是 CI 模式，不 pack、不落盘、不改写已产出 tarball
# ---------------------------------------------------------------------------
$tarBefore = Get-Sha256 $script:Tarball
$stagingBefore = Get-TreeStamp $script:Staging
$chk = Invoke-Build $script:BuildScript -CheckOnly
Assert-True ($chk.exit -eq 0) 'TC-010.a --check 退出码 0' $chk.all
Assert-True ($chk.all.Contains('CHECK OK')) 'TC-010.b --check 输出 CHECK OK' $chk.all
Assert-True ((Get-Sha256 $script:Tarball) -eq $tarBefore) 'TC-010.c --check 不改写已产出 tarball（哈希不变）' ('before=' + $tarBefore + ' after=' + (Get-Sha256 $script:Tarball))
Assert-True ((Get-TreeStamp $script:Staging) -eq $stagingBefore) 'TC-010.d --check 不改写仓内 dist\skills-staging（产物目录零副作用）' ''

# ---------------------------------------------------------------------------
# TC-001 / TC-002（AC1 正向）：全量构建 + 四个漏包文件落 staging
# ---------------------------------------------------------------------------
$build = Invoke-Build $script:BuildScript
Assert-True ($build.exit -eq 0) 'TC-001.a 全量构建退出码 0' $build.all
Assert-True ($build.all.Contains('built: dist/skills/rdd-skills.tgz')) 'TC-001.b 构建日志含双产物行' $build.all
Assert-True (Test-Path -LiteralPath $script:Tarball) 'TC-001.c dist\skills\rdd-skills.tgz 产出' ''

foreach ($tf in $script:TargetFiles) {
    $staged = Join-Path $script:Staging ('skills\' + ($tf.Installed -replace '^skills\\', ''))
    Assert-True (Test-Path -LiteralPath $staged) ('TC-002 staging 含 ' + ($tf.Installed -replace '^skills\\', '')) $staged
}

# ---------------------------------------------------------------------------
# TC-003（AC2 正向）：源 → staging 全量逐字节一致；engine 子树仅 SKILL.md
# ---------------------------------------------------------------------------
$totalSource = 0
$missingInStaging = @()
$differingStaging = @()
$extraInStaging = @()
foreach ($role in $script:ProcessRoles) {
    $repoFiles = Get-RepoFiles $role
    $stagingRoot = Join-Path $script:Staging ('skills\' + $role)
    $stagingFiles = @()
    if (Test-Path -LiteralPath $stagingRoot) {
        $stagingFiles = @(Get-ChildItem -LiteralPath $stagingRoot -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($stagingRoot.Length + 1) -replace '\\', '/' } | Sort-Object)
    }
    foreach ($rel in $repoFiles) {
        $totalSource++
        $dst = Join-Path $stagingRoot ($rel -replace '/', '\')
        if (-not (Test-Path -LiteralPath $dst)) { $missingInStaging += ($role + '/' + $rel); continue }
        if ((Get-Sha256 (Join-Path $script:RepoRoot ($role + '\' + ($rel -replace '/', '\')))) -ne (Get-Sha256 $dst)) { $differingStaging += ($role + '/' + $rel) }
    }
    foreach ($rel in $stagingFiles) { if ($repoFiles -notcontains $rel) { $extraInStaging += ($role + '/' + $rel) } }
}
Assert-True ($totalSource -eq 68) 'TC-003.a 8 流程角色源文件 68 件（基线口径）' ('total=' + $totalSource)
Assert-True ($missingInStaging.Count -eq 0) 'TC-003.b 源有 → staging 有（零缺失）' ($missingInStaging -join ', ')
Assert-True ($differingStaging.Count -eq 0) 'TC-003.c 源与 staging 逐字节一致' ($differingStaging -join ', ')
Assert-True ($extraInStaging.Count -eq 0) 'TC-003.d staging 无源外多余文件（排除集之外）' ($extraInStaging -join ', ')
$engineEntries = @(Get-ChildItem -LiteralPath (Join-Path $script:Staging 'skills\rdd-engine') -Force | ForEach-Object { $_.Name })
Assert-True ($engineEntries.Count -eq 1 -and $engineEntries[0] -eq 'SKILL.md') 'TC-003.e skills/rdd-engine 子树仅 SKILL.md（S2 不放松）' ($engineEntries -join ',')

# ---------------------------------------------------------------------------
# TC-004（AC4 正向）：tarball 成员覆盖四个目标文件
# ---------------------------------------------------------------------------
$members = Get-TarballMembers $script:Tarball
foreach ($tf in $script:TargetFiles) {
    $rel = $tf.Installed -replace '\\', '/'
    Assert-True ($members -contains $rel) ('TC-004 tarball 成员含 ' + $rel) ('members=' + $members.Count)
}
Assert-True ($members -contains 'skills/rdd-engine/SKILL.md') 'TC-004.e tarball 含 skills/rdd-engine/SKILL.md' ''
Assert-True (-not ($members | Where-Object { $_ -like 'skills/rdd-engine/references/*' })) 'TC-004.f tarball 无 engine references 泄漏' ''

# ---------------------------------------------------------------------------
# TC-005（AC3 反向）：拷贝规则被收窄成白名单 → S5 退 1 并点名缺失文件
# ---------------------------------------------------------------------------
$cpAnchor = "cpSync(join(repoRoot, role), dst, { recursive: true, filter: src => !SKILL_ENTRY_EXCLUDES.has(basename(src)) })"
$cpRegress = "copyFileSync(join(repoRoot, role, 'SKILL.md'), join(dst, 'SKILL.md'))"
$probe5 = New-BuildProbe 'probe-s5' $cpAnchor $cpRegress
$neg5 = Invoke-Build $probe5 -CheckOnly
Assert-True ($neg5.exit -ne 0) 'TC-005.a 拷贝规则收窄后 --check 非零退出' ('exit=' + $neg5.exit)
Assert-True ($neg5.all.Contains('S5')) 'TC-005.b 失败信息点名 S5 闸' $neg5.all
Assert-True ($neg5.all.Contains('未进技能包')) 'TC-005.c 失败信息说明缺失语义' $neg5.all
Assert-True ($neg5.all -match 'rdd-pm/references/') 'TC-005.d 点名具体缺失文件（rdd-pm/references/*）' $neg5.all

# ---------------------------------------------------------------------------
# TC-006（AC4 反向）：tarball 丢掉 presets/ → S4 成员校验退 1 并点名
# ---------------------------------------------------------------------------
$filesAnchor = "files: ['skills/', 'presets/'],"
$filesRegress = "files: ['skills/'],"
$probe6 = New-BuildProbe 'probe-s4' $filesAnchor $filesRegress -RedirectOutputs
$patchBefore = Get-Sha256 (Join-Path $script:RepoRoot 'dsh\presets\dsh-agent-presets.patch.yml')
$neg6 = Invoke-Build $probe6
Assert-True ($neg6.exit -ne 0) 'TC-006.a tarball 漏成员时全量构建非零退出' ('exit=' + $neg6.exit)
Assert-True ($neg6.all.Contains('tarball 缺少')) 'TC-006.b 失败信息点名 tarball 缺少成员' $neg6.all
Assert-True ($neg6.all.Contains('staging 成员')) 'TC-006.c 失败信息说明成员来源（staging 全量）' $neg6.all
Assert-True ($neg6.all -match 'presets/rdd-') 'TC-006.d 点名具体缺失成员（presets/rdd-*）' $neg6.all
Assert-True ((Get-Sha256 (Join-Path $script:RepoRoot 'dsh\presets\dsh-agent-presets.patch.yml')) -eq $patchBefore) 'TC-006.e 探针构建未改写仓内 preset 单源（副作用为零）' ''

# ---------------------------------------------------------------------------
# TC-007（AC6 正向）：design-guide.md 内嵌「技术方向文档模板」== design-template.md
# ---------------------------------------------------------------------------
$guide = (Read-Utf8 (Join-Path $script:RepoRoot 'rdd-cto\references\design-guide.md')).Replace("`r`n", "`n")
$template = (Read-Utf8 (Join-Path $script:RepoRoot 'rdd-cto\design-template.md')).Replace("`r`n", "`n")
$headingAt = $guide.IndexOf('## 技术方向文档模板')
$fenceStart = if ($headingAt -ge 0) { $guide.IndexOf('````markdown', $headingAt) } else { -1 }
$fenceEnd = if ($fenceStart -ge 0) { $guide.IndexOf('````', $fenceStart + 4) } else { -1 }
Assert-True ($headingAt -ge 0 -and $fenceStart -ge 0 -and $fenceEnd -gt $fenceStart) 'TC-007.a design-guide 存在内嵌模板代码块' ("heading=$headingAt fence=$fenceStart..$fenceEnd")
$embedded = ''
if ($fenceStart -ge 0 -and $fenceEnd -gt $fenceStart) {
    $embedded = $guide.Substring($fenceStart + '````markdown'.Length, $fenceEnd - $fenceStart - '````markdown'.Length)
    $embedded = $embedded.TrimStart("`n").TrimEnd("`n")
}
$templateBody = $template.TrimEnd("`n")
Assert-True ($embedded -ne '' -and $embedded -eq $templateBody) 'TC-007.b 内嵌副本与 design-template.md 主体逐字符一致' ("embedded=" + $embedded.Length + " template=" + $templateBody.Length)
Assert-True ($templateBody.Contains('关键交互时序')) 'TC-007.c 模板主体含「关键交互时序（可选 mermaid）」条目' ''

# ---------------------------------------------------------------------------
# TC-008（AC5 正向）：隔离 DshHome 重装退 0 + 四件逐字节 + engine 子树
# ---------------------------------------------------------------------------
$isoHome = Join-Path (New-WorkDir 'install') 'dshhome'
$isoLedger = Join-Path (New-WorkDir 'install') 'ledger'
$inst = Invoke-Proc 'powershell' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $script:RepoRoot 'scripts\install-rdd-skills.ps1'), '-Tarball', $script:Tarball, '-DshHome', $isoHome, '-LedgerHome', $isoLedger) $script:RepoRoot
Assert-True ($inst.exit -eq 0) 'TC-008.a 隔离 DshHome 重装退出码 0' $inst.all
Assert-True (Test-Path -LiteralPath (Join-Path $isoLedger 'manifest.json')) 'TC-008.b 版本账本落盘' $isoLedger
foreach ($tf in $script:TargetFiles) {
    $installedPath = Join-Path $isoHome $tf.Installed
    Assert-True (Test-Path -LiteralPath $installedPath) ('TC-008 装后存在 ' + $tf.Installed) $installedPath
    if (Test-Path -LiteralPath $installedPath) {
        Assert-True ((Get-Sha256 (Join-Path $script:RepoRoot $tf.Repo)) -eq (Get-Sha256 $installedPath)) ('TC-008 装后逐字节一致 ' + $tf.Installed) ''
    }
}
$isoEngine = @(Get-ChildItem -LiteralPath (Join-Path $isoHome 'skills\rdd-engine') -Recurse -File -Force | ForEach-Object { $_.FullName.Substring((Join-Path $isoHome 'skills\rdd-engine').Length + 1) -replace '\\', '/' })
Assert-True ($isoEngine.Count -eq 1 -and $isoEngine[0] -eq 'SKILL.md') 'TC-008.e 装后 skills/rdd-engine 仅 SKILL.md' ($isoEngine -join ',')

# ---------------------------------------------------------------------------
# TC-009（AC5 边界）：需求指定的真实 DSH home 装后态（只读核对，缺失则 SKIP 计通过）
# ---------------------------------------------------------------------------
if (Test-Path -LiteralPath $script:RealDshHome) {
    foreach ($tf in $script:TargetFiles) {
        $realPath = Join-Path $script:RealDshHome $tf.Installed
        $ok = (Test-Path -LiteralPath $realPath) -and ((Get-Sha256 (Join-Path $script:RepoRoot $tf.Repo)) -eq (Get-Sha256 $realPath))
        Assert-True $ok ('TC-009 真实 DshHome 装后态 ' + $tf.Installed) $realPath
    }
    $realEngine = @(Get-ChildItem -LiteralPath (Join-Path $script:RealDshHome 'skills\rdd-engine') -Recurse -File -Force -ErrorAction SilentlyContinue)
    Assert-True ($realEngine.Count -eq 1 -and $realEngine[0].Name -eq 'SKILL.md') 'TC-009.e 真实 DshHome engine 子树仅 SKILL.md' ''
} else {
    Write-Output ("SKIP  TC-009 真实 DshHome 不存在（{0}），按验收 5 环境外处理" -f $script:RealDshHome)
}

# ---------------------------------------------------------------------------
try { Remove-Item -LiteralPath $script:Work -Recurse -Force } catch { Write-Output ('WARN  临时目录清理失败: ' + $script:Work) }

$failed = @($script:Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2}' -f $script:Results.Count, ($script:Results.Count - $failed.Count), $failed.Count)
if ($failed.Count -gt 0) {
    foreach ($f in $failed) { Write-Output ('  FAILED: ' + $f.name) }
    exit 1
}
exit 0