#Requires -Version 5.1
<#
.SYNOPSIS
  ux-skill-install — 设计 skill 一键安装（幂等、不自动运行、只写 .rdd/design-skills/）。

.DESCRIPTION
  按 rdd-ux/references/design-skills/index.json 的机读配方（source / pinned_ref / subpath / entry），
  用 git 按 40 位 commit 浅取上游子目录，落到 <根>/.rdd/design-skills/installed/<id>/，回写 lock.json；
  策略文件不存在时复制 policy.example.json 并把 mode 置为 -Mode（缺省 off），已存在不覆盖。
  退出码：0 全部就位 / 2 安装不完整 / 1 用法或前置错误。契约见 README。
#>
[CmdletBinding()]
param(
    [string]$Root,
    [string[]]$Skill,
    [ValidateSet('off', 'on')]
    [string]$Mode = 'off',
    [switch]$WhatIf,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

function Resolve-RepoRoot {
    $envRoot = [string]$env:RDD_PROJECT_ROOT
    if (-not [string]::IsNullOrWhiteSpace($envRoot)) {
        if (Test-Path -LiteralPath $envRoot -PathType Container) { return $envRoot }
        throw "RDD_PROJECT_ROOT does not exist: $envRoot"
    }
    $t = $null
    # 2>$null must stay inside try/catch: under PS5.1, redirected native stderr
    # plus $ErrorActionPreference=Stop raises NativeCommandError.
    try { $t = git rev-parse --show-toplevel 2>$null } catch { }
    if ($t) { return $t.Trim() }
    $start = (Get-Location).ProviderPath
    $dir = $start
    for (;;) {
        if (Test-Path -LiteralPath (Join-Path $dir ".git")) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    $dir = $start
    for (;;) {
        if (Test-Path -LiteralPath (Join-Path $dir ".rdd/install.json")) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $start
}

function Get-Prop {
    param($Object, [string[]]$Names)
    if ($null -eq $Object) { return $null }
    if ($Object -is [string] -or $Object -is [ValueType]) { return $null }
    $map = @{}
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in @($Object.Keys)) { $map[[string]$k] = $Object[$k] }
    } else {
        foreach ($p in @($Object.PSObject.Properties)) { $map[[string]$p.Name] = $p.Value }
    }
    foreach ($n in $Names) {
        foreach ($k in @($map.Keys)) {
            if ([string]::Equals($k, $n, [System.StringComparison]::OrdinalIgnoreCase)) { return $map[$k] }
        }
    }
    return $null
}

function Write-Utf8Text {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-Utf8Text {
    param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Invoke-Child {
    param([string]$FilePath, [string[]]$Arguments, [string]$WorkDir)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = (($Arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
    $psi.WorkingDirectory = $WorkDir
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return @{ exit = $proc.ExitCode; stdout = $stdout; stderr = $stderr }
}

function Invoke-Git {
    param([string]$WorkDir, [string[]]$Arguments)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        Push-Location $WorkDir
        $text = (& git @Arguments 2>&1 | Out-String)
        $code = $LASTEXITCODE
        return @{ exit = $code; text = $text }
    } finally {
        Pop-Location
        $ErrorActionPreference = $prev
    }
}

function Get-Inventory {
    param([string]$ProjectRoot)
    $policyPs1 = Join-Path $PSScriptRoot 'ux-skill-policy.ps1'
    if (-not (Test-Path -LiteralPath $policyPs1 -PathType Leaf)) {
        return @{ ok = $false; error = "读侧 CLI 不存在：$policyPs1" }
    }
    $r = Invoke-Child 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $policyPs1, '-Command', 'Inventory', '-Json', '-Root', $ProjectRoot) $ProjectRoot
    $json = $null
    try { $json = $r.stdout | ConvertFrom-Json } catch { }
    if ($null -eq $json) {
        return @{ ok = $false; error = ("Inventory 输出不可解析：" + $r.stderr.Trim() + $r.stdout.Trim()) }
    }
    return @{ ok = $true; data = $json }
}

function Test-Recipe {
    param($Recipe)
    if ($null -eq $Recipe) { return '缺少安装配方' }
    $pin = [string](Get-Prop $Recipe @('pinned_ref'))
    if ($pin -notmatch '^[0-9a-f]{40}$') { return "pinned_ref 非 40 位 commit：$pin" }
    if ([string]::IsNullOrWhiteSpace([string](Get-Prop $Recipe @('source')))) { return 'source 为空' }
    if ([string]::IsNullOrWhiteSpace([string](Get-Prop $Recipe @('subpath')))) { return 'subpath 为空' }
    if ([string]::IsNullOrWhiteSpace([string](Get-Prop $Recipe @('entry')))) { return 'entry 为空' }
    return $null
}

function Read-Lock {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @{ skills = @{} } }
    try {
        $obj = (Read-Utf8Text $Path) | ConvertFrom-Json
        $map = @{}
        $skills = Get-Prop $obj @('skills')
        if ($skills) {
            foreach ($p in @($skills.PSObject.Properties)) { $map[[string]$p.Name] = $p.Value }
        }
        return @{ skills = $map }
    } catch {
        return @{ skills = @{} }
    }
}

function Save-Lock {
    param([string]$Path, $Lock)
    $obj = @{ skills = $Lock.skills }
    Write-Utf8Text $Path (($obj | ConvertTo-Json -Depth 10) + "`n")
}

function Test-AlreadyInstalled {
    param([string]$Target, $Recipe, $LockEntry)
    $entry = [string](Get-Prop $Recipe @('entry'))
    $pin = [string](Get-Prop $Recipe @('pinned_ref'))
    if (-not (Test-Path -LiteralPath $Target -PathType Container)) { return $false }
    if (-not (Test-Path -LiteralPath (Join-Path $Target $entry) -PathType Leaf)) { return $false }
    $lockRef = [string](Get-Prop $LockEntry @('pinned_ref'))
    return ($lockRef -eq $pin)
}

function Get-SkillSource {
    param([string]$Source, [string]$Pin, [string]$Subpath, [string]$Tmp)
    if (Test-Path -LiteralPath $Source -PathType Container) {
        $g = Invoke-Git $Source @('rev-parse', 'HEAD')
        $head = ([string]$g.text).Trim()
        if ($g.exit -ne 0 -or $head -ne $Pin) { return @{ error = "本地 source HEAD 与 pinned_ref 不一致：$head" } }
        $localDir = Join-Path $Source $Subpath
        if (-not (Test-Path -LiteralPath $localDir -PathType Container)) { return @{ error = "本地 source 缺 subpath：$Subpath" } }
        return @{ dir = $localDir; local = $true; error = $null }
    }
    New-Item -ItemType Directory -Path $Tmp -Force | Out-Null
    foreach ($step in @(
        @('init', '-q'),
        @('remote', 'add', 'origin', $Source)
    )) {
        $g = Invoke-Git $Tmp $step
        if ($g.exit -ne 0) { return @{ error = "git $($step -join ' ') 失败：$(([string]$g.text).Trim())" } }
    }
    $fetch = @('fetch', '--depth', '1', 'origin', $Pin)
    $g = $null
    if ($env:OS -eq 'Windows_NT') {
        $g = Invoke-Git $Tmp (@('-c', 'http.sslBackend=openssl') + $fetch)
        if ($g.exit -ne 0) { $g = Invoke-Git $Tmp $fetch }
    } else {
        $g = Invoke-Git $Tmp $fetch
    }
    if ($g.exit -ne 0) { return @{ error = "git fetch 失败：$(([string]$g.text).Trim())" } }
    $checkout = Invoke-Git $Tmp @('-c', 'advice.detachedHead=false', 'checkout', 'FETCH_HEAD')
    if ($checkout.exit -ne 0) { return @{ error = "git checkout 失败：$(([string]$checkout.text).Trim())" } }
    return @{ dir = (Join-Path $Tmp $Subpath); local = $false; error = $null }
}

function Publish-Skill {
    param([string]$SrcDir, [string]$Target, [string]$Entry, [bool]$Local)
    if (-not (Test-Path -LiteralPath $SrcDir -PathType Container)) { return "上游子目录不存在：$SrcDir" }
    $srcEntry = Join-Path $SrcDir $Entry
    if (-not (Test-Path -LiteralPath $srcEntry -PathType Leaf)) {
        $fallback = Join-Path $SrcDir 'SKILL.src.md'
        if ($Entry -eq 'SKILL.md' -and (Test-Path -LiteralPath $fallback -PathType Leaf)) {
            Copy-Item -LiteralPath $fallback -Destination $srcEntry -Force
        } else {
            return "上游子目录缺 $Entry：$SrcDir"
        }
    }
    if (Test-Path -LiteralPath $Target) { Remove-Item -LiteralPath $Target -Recurse -Force }
    if ($Local) { Copy-Item -LiteralPath $SrcDir -Destination $Target -Recurse -Force }
    else { Move-Item -LiteralPath $SrcDir -Destination $Target -Force }
    return $null
}

function Install-One {
    param([string]$Id, $Recipe, [string]$InstallRoot, [string]$LockPath, $Lock, [switch]$DryRun)
    $target = Join-Path $InstallRoot $Id
    $status = @{ skill = $Id; status = 'skip'; path = $target; requested_ref = [string](Get-Prop $Recipe @('pinned_ref')); pinned_ref = ''; error = $null }
    if (Test-AlreadyInstalled $target $Recipe (Get-Prop $Lock.skills $Id)) { return $status }
    if ($DryRun) { $status.status = 'planned'; return $status }
    $invalid = Test-Recipe $Recipe
    if ($invalid) { $status.status = 'failed'; $status.error = $invalid; return $status }
    $source = [string](Get-Prop $Recipe @('source'))
    $pin = [string](Get-Prop $Recipe @('pinned_ref'))
    $subpath = [string](Get-Prop $Recipe @('subpath'))
    $entry = [string](Get-Prop $Recipe @('entry'))
    $tmp = Join-Path $InstallRoot ('.tmp-{0}-{1}' -f $Id, [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $src = Get-SkillSource $source $pin $subpath $tmp
        if ($src.error) { $status.status = 'failed'; $status.error = $src.error; return $status }
        $publishError = Publish-Skill $src.dir $target $entry ([bool]$src.local)
        if ($publishError) { $status.status = 'failed'; $status.error = $publishError; return $status }
        $status.status = 'installed'
        $status.pinned_ref = $pin
        $status.path = $target
        $Lock.skills[$Id] = @{
            source        = $source
            requested_ref = $pin
            pinned_ref    = $pin
            installed_at  = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
            path          = $target
        }
        Save-Lock $LockPath $Lock
        return $status
    } catch {
        $status.status = 'failed'
        $status.error = $_.Exception.Message
        return $status
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

function Write-PolicyIfMissing {
    param([string]$PolicyPath, [string]$ExamplePath, [string]$Mode, [switch]$DryRun)
    if (Test-Path -LiteralPath $PolicyPath -PathType Leaf) { return @{ status = 'kept'; mode = $null } }
    if ($DryRun) { return @{ status = 'planned'; mode = $Mode } }
    if (-not (Test-Path -LiteralPath $ExamplePath -PathType Leaf)) { return @{ status = 'failed'; error = "策略模板缺失：$ExamplePath" } }
    try {
        $obj = (Read-Utf8Text $ExamplePath) | ConvertFrom-Json
        $obj.mode = $Mode
        Write-Utf8Text $PolicyPath (($obj | ConvertTo-Json -Depth 12) + "`n")
        return @{ status = 'created'; mode = $Mode }
    } catch {
        return @{ status = 'failed'; error = $_.Exception.Message }
    }
}

function Write-Result {
    param($Result, [switch]$AsJson)
    if ($AsJson) { $Result | ConvertTo-Json -Depth 10; return }
    Write-Output ("root={0}" -f $Result.root)
    foreach ($s in @($Result.skills)) {
        $line = "{0}: {1}" -f $s.skill, $s.status
        if ($s.error) { $line += "  ERROR: $($s.error)" }
        Write-Output $line
    }
    Write-Output ("policy: {0} (mode={1})" -f $Result.policy.status, $Result.policy.mode)
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
$projectRoot = if (-not [string]::IsNullOrWhiteSpace($Root)) { [System.IO.Path]::GetFullPath($Root) } else { Resolve-RepoRoot }

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Result @{ success = $false; error = 'git 不在 PATH（安装需 git）' } -AsJson:$Json
    exit 1
}

$inv = Get-Inventory $projectRoot
if (-not $inv.ok) {
    Write-Result @{ success = $false; error = $inv.error } -AsJson:$Json
    exit 1
}
$data = $inv.data
$installRoot = [string](Get-Prop $data @('install_root'))
$lockPath = [string](Get-Prop $data @('lock_path'))
$policyPath = [string](Get-Prop $data @('policy_path'))
$examplePath = [string](Get-Prop $data @('policy_example_path'))
if ([string]::IsNullOrWhiteSpace($installRoot) -or [string]::IsNullOrWhiteSpace($lockPath)) {
    Write-Result @{ success = $false; error = 'Inventory 未给出 install_root / lock_path' } -AsJson:$Json
    exit 1
}
if (-not (Test-Path -LiteralPath $examplePath -PathType Leaf)) {
    Write-Result @{ success = $false; error = "策略模板缺失：$examplePath" } -AsJson:$Json
    exit 1
}

$all = @(Get-Prop $data @('skills'))
$selected = @()
foreach ($entry in $all) {
    $id = [string](Get-Prop $entry @('skill'))
    if ([string]::IsNullOrWhiteSpace($id)) { continue }
    if ($Skill -and ($Skill -notcontains $id)) { continue }
    $selected += @{ skill = $id; recipe = (Get-Prop $entry @('recipe')) }
}
if ($selected.Count -eq 0) {
    Write-Result @{ success = $false; error = '未选中任何已登记 skill' } -AsJson:$Json
    exit 1
}
foreach ($item in $selected) {
    $invalid = Test-Recipe $item.recipe
    if ($invalid) {
        Write-Result @{ success = $false; error = ("$($item.skill)：$invalid") } -AsJson:$Json
        exit 1
    }
}

if (-not $WhatIf) { New-Item -ItemType Directory -Path $installRoot -Force | Out-Null }
$lock = Read-Lock $lockPath
$results = @()
$failed = 0
foreach ($item in $selected) {
    $status = Install-One $item.skill $item.recipe $installRoot $lockPath $lock -DryRun:$WhatIf
    if ($status.status -eq 'failed') { $failed++ }
    $results += $status
}
$policy = @{ status = 'kept'; mode = $null }
if ($failed -eq 0) {
    $policy = Write-PolicyIfMissing $policyPath $examplePath $Mode -DryRun:$WhatIf
    if ($policy.status -eq 'failed') { $failed++ }
}
$changed = @($results | Where-Object { $_.status -in @('installed', 'updated') }).Count -gt 0
if ($policy.status -eq 'created') { $changed = $true }
$result = @{
    root         = $projectRoot
    install_root = $installRoot
    lock_path    = $lockPath
    policy_path  = $policyPath
    skills       = $results
    policy       = $policy
    changed      = $changed
}
Write-Result $result -AsJson:$Json
if ($failed -gt 0) { exit 2 }
exit 0
