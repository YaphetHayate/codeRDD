# QA test-first contract suite — OpenSpec 单向同步导出引擎
# Archive : 2026-11-26-openspec-one-way-sync (requirements/openspec-sync-engine.md, task #1)
# Feature : openspec-sync   Cases: .rdd/tests/openspec-sync/cases.json (TC-005 .. TC-205)
# Timing  : DESIGN / test-first (QA 先行). The engine is NOT implemented yet by contract.
#
# ADAPTER (the only place to re-bind at VERIFY): the suite probes the real entry below.
# When the entry is absent every behavioral case records SKIP "待 DEV 交付"; once DEV
# lands, the SAME command re-runs and the cases activate with zero test-body changes.
# Bind-at-verify knobs (env): OPENSPEC_SYNC_ENTRY / OPENSPEC_SYNC_COMMAND_PARAM /
#   OPENSPEC_SYNC_ARCHIVE_PARAM / OPENSPEC_SYNC_CONFIRM_ARGS
#
# Contract basis: requirement acceptance #1..#10 (see requirement doc), plus overview R1-R22.
# Environment-sensitive: the real `openspec` CLI is optional (R7). TC-120/125/165 use a
# fake `openspec.cmd` on PATH to pin the CLI-present contract; TC-130/160/175 pin the
# CLI-absent degradation; TC-180 (real validate --strict) SKIPs when the CLI is missing.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File openspec-sync-contract.ps1
#        [-EntryOverride <ps1|cmd path>] [-KeepWork] [-ProbeAdapter]
# exit 0 = no FAIL (SKIP allowed); exit 1 = at least one FAIL.

param(
    [string]$EntryOverride = '',
    [switch]$KeepWork,
    [switch]$ProbeAdapter
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
# Pipe input to native commands (the confirmation answer) must NOT carry a UTF-8
# preamble: [Encoding]::UTF8 emits EF BB BF, which Read-Host would see as part of
# the answer and turn a legit "y" into a cancelled confirmation.
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Bom   = New-Object System.Text.UTF8Encoding($true)
$FeatureDir = $PSScriptRoot
$script:RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $FeatureDir))
$script:FixtureArchiveName = '2026-10-20-exploration-cache-ux'
$script:FixtureDir = Join-Path $FeatureDir ('fixtures/legacy-archive/' + $script:FixtureArchiveName)
$script:Work = Join-Path $env:TEMP ('openspec-sync-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$sysRoot = $env:SystemRoot
$script:MinimalPath = @(
    (Join-Path $sysRoot 'System32\WindowsPowerShell\v1.0'),
    (Join-Path $sysRoot 'System32'),
    $sysRoot
) -join ';'
$script:FullPath = $env:PATH
$script:NoCliPath = (@($env:PATH -split ';' | Where-Object {
    $e = $_.Trim()
    if (-not $e) { return $false }
    -not ((Test-Path -LiteralPath (Join-Path $e 'openspec.cmd')) -or
          (Test-Path -LiteralPath (Join-Path $e 'openspec.exe')))
}) -join ';')

$script:Results = @()
$script:Skips = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Record-Skip { param([string]$Name, [string]$Detail = '')
    $script:Skips += @{ name = $Name; detail = $Detail }
    Write-Output ("SKIP  {0}   {1}" -f $Name, $Detail)
}
function Assert-FileContains { param([string]$Path, [string]$Needle, [string]$Name, [string]$Detail = '')
    $ok = (Test-Path -LiteralPath $Path) -and ((Read-Utf8Text $Path).Contains($Needle))
    Assert-True $ok $Name (($Detail + ' path=' + $Path + ' needle=' + $Needle))
}
function Assert-TextMatch { param([string]$Text, [string]$Pattern, [string]$Name, [string]$Detail = '')
    Assert-True ($Text -match $Pattern) $Name (($Detail + ' pattern=' + $Pattern))
}

# ---- IO helpers -------------------------------------------------------------
# Explicit UTF-8 reads (tip QA-9402): engine data files are UTF-8 without BOM.
function Remove-LeadingBom { param([string]$Text)
    if ($Text -and $Text.Length -gt 0 -and $Text[0] -eq [char]0xFEFF) { return $Text.Substring(1) }
    return $Text
}
function Read-Utf8Text { param([string]$Path)
    return (Remove-LeadingBom ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)))
}
# Child stdout is raw UTF-8 (a BOM may lead when the child sets UTF-8 console output);
# PS5.1 native stderr redirection may land as UTF-16. Normalize both before parsing.
function Read-TextFileAny { param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return (Remove-LeadingBom ([System.Text.Encoding]::Unicode.GetString($bytes)))
    }
    return (Remove-LeadingBom ([System.Text.Encoding]::UTF8.GetString($bytes)))
}
function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8NoBom)
}
function Write-JsonFile { param([string]$Path, $Obj)
    Write-Utf8NoBom $Path (($Obj | ConvertTo-Json -Depth 12) + "`n")
}
function Get-TreeHash { param([string]$Root)
    $lines = @()
    foreach ($f in Get-ChildItem -LiteralPath $Root -Recurse -File -Force) {
        $rel = $f.FullName.Substring($Root.Length).TrimStart('\', '/') -replace '\\', '/'
        $lines += ($rel + '|' + (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash)
    }
    return (($lines | Sort-Object) -join "`n")
}
function Get-TreeFiles { param([string]$Root)
    $rel = @()
    foreach ($f in Get-ChildItem -LiteralPath $Root -Recurse -File -Force) {
        $rel += ($f.FullName.Substring($Root.Length).TrimStart('\', '/') -replace '\\', '/')
    }
    return @($rel | Sort-Object)
}
function Compare-DirBytes { param([string]$A, [string]$B)
    $diffs = @()
    foreach ($f in Get-ChildItem -LiteralPath $A -Recurse -File -Force) {
        $rel = $f.FullName.Substring($A.Length).TrimStart('\', '/')
        $t = Join-Path $B $rel
        if (-not (Test-Path -LiteralPath $t)) { $diffs += ('missing:' + $rel); continue }
        $ha = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
        $hb = (Get-FileHash -LiteralPath $t -Algorithm SHA256).Hash
        if ($ha -ne $hb) { $diffs += ('diff:' + $rel) }
    }
    return $diffs
}

# ---- adapter ----------------------------------------------------------------
$script:CommandParam = if ($env:OPENSPEC_SYNC_COMMAND_PARAM) { [string]$env:OPENSPEC_SYNC_COMMAND_PARAM } else { '-Command' }
$script:ArchiveParam = if ($env:OPENSPEC_SYNC_ARCHIVE_PARAM) { [string]$env:OPENSPEC_SYNC_ARCHIVE_PARAM } else { '-Archive' }
$script:Entry = $null
function Resolve-SyncEntry {
    if ($EntryOverride) {
        if (Test-Path -LiteralPath $EntryOverride) { return (Resolve-Path -LiteralPath $EntryOverride).Path }
        return $null
    }
    if ($env:OPENSPEC_SYNC_ENTRY -and (Test-Path -LiteralPath $env:OPENSPEC_SYNC_ENTRY)) {
        return (Resolve-Path -LiteralPath $env:OPENSPEC_SYNC_ENTRY).Path
    }
    $candidates = @(
        (Join-Path $script:RepoRoot 'rdd-engine/scripts/openspec-sync.ps1'),
        (Join-Path $script:RepoRoot 'rdd-engine/scripts/openspec-sync.cmd'),
        (Join-Path $script:RepoRoot 'rdd-engine/scripts/openspec.ps1'),
        (Join-Path $script:RepoRoot 'rdd-engine/scripts/openspec.cmd')
    )
    foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
    return $null
}

# Child invocation. EAP=Continue for native stderr (PS5.1 NativeCommandError trap);
# stdout/stderr redirect to files and read back so JSON never mixes with warnings.
function Push-SyncContext { param([string]$Project, [switch]$NoCli, [switch]$MinimalPath, [string]$FakeCliDir, [hashtable]$ExtraEnv)
    $ctx = @{ root = $env:RDD_PROJECT_ROOT; path = $env:PATH; cwd = (Get-Location).ProviderPath; env = @{} }
    foreach ($k in $ExtraEnv.Keys) {
        $ctx.env[$k] = [System.Environment]::GetEnvironmentVariable($k, 'Process')
        [System.Environment]::SetEnvironmentVariable($k, [string]$ExtraEnv[$k], 'Process')
    }
    $env:RDD_PROJECT_ROOT = $Project
    $basePath = if ($MinimalPath) { $script:MinimalPath } elseif ($NoCli) { $script:NoCliPath } else { $script:FullPath }
    if ($FakeCliDir) { $env:PATH = ($FakeCliDir + ';' + $basePath) } else { $env:PATH = $basePath }
    Set-Location -LiteralPath $Project
    return $ctx
}
function Pop-SyncContext { param([hashtable]$Ctx)
    Set-Location -LiteralPath $Ctx.cwd
    $env:RDD_PROJECT_ROOT = $Ctx.root
    $env:PATH = $Ctx.path
    foreach ($k in $Ctx.env.Keys) { [System.Environment]::SetEnvironmentVariable($k, $Ctx.env[$k], 'Process') }
}
function Invoke-Sync {
    param(
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][string]$Project,
        [string]$Archive = '',
        [string[]]$Extra = @(),
        [string]$StdinText = $null,
        [switch]$NoCli,
        [switch]$MinimalPath,
        [string]$FakeCliDir = '',
        [hashtable]$ExtraEnv = @{}
    )
    if (-not $script:Entry) { throw 'adapter: no entry resolved' }
    $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Entry, $script:CommandParam, $Command)
    if ($Archive) { $argv += @($script:ArchiveParam, $Archive) }
    $argv += $Extra
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $script:Work ("io-$tag.out.txt")
    $errFile = Join-Path $script:Work ("io-$tag.err.txt")
    $ctx = Push-SyncContext -Project $Project -NoCli:$NoCli -MinimalPath:$MinimalPath -FakeCliDir $FakeCliDir -ExtraEnv $ExtraEnv
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($null -ne $StdinText) {
            $inFile = Join-Path $script:Work ("io-$tag.in.txt")
            Write-Utf8NoBom $inFile $StdinText
            Get-Content -LiteralPath $inFile -Raw -Encoding UTF8 | & powershell @argv 1> $outFile 2> $errFile
        } else {
            & powershell @argv 1> $outFile 2> $errFile
        }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEap
        Pop-SyncContext $ctx
    }
    $stdout = Read-TextFileAny $outFile
    $stderr = Read-TextFileAny $errFile
    return @{ exit = $code; stdout = $stdout; stderr = $stderr; raw = ($stdout + "`n" + $stderr) }
}

# ---- fixtures ---------------------------------------------------------------
function New-Project { param([string]$Name, [switch]$WithOpenspec, [switch]$Enabled)
    $p = Join-Path $script:Work $Name
    New-Item -ItemType Directory -Path $p -Force | Out-Null
    if ($WithOpenspec) {
        New-Item -ItemType Directory -Path (Join-Path $p 'openspec/changes') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $p 'openspec/specs') -Force | Out-Null
    }
    if ($Enabled) {
        Write-JsonFile (Join-Path $p '.rdd/openspec/config.json') ([ordered]@{
            enabled = $true; publishConfirm = $false
            capabilityNaming = 'requirement-file'; overwritePolicy = 'skip'
        })
    }
    return $p
}
function New-Archive { param([string]$Project, [string]$Name = $script:FixtureArchiveName)
    $arch = Join-Path $Project ('.rdd/changes/archive/' + $Name)
    New-Item -ItemType Directory -Path (Join-Path $arch 'requirements') -Force | Out-Null
    Copy-Item -Path (Join-Path $script:FixtureDir 'requirements/*.md') -Destination (Join-Path $arch 'requirements') -Force
    Copy-Item -LiteralPath (Join-Path $script:FixtureDir 'task.json') -Destination (Join-Path $arch 'task.json') -Force
    return $arch
}
function New-SyntheticTask { param([int]$Id, [string]$Title, [string]$Requirement = '', [string]$Lifecycle = 'active', [string]$Phase = 'IMPL', [string[]]$Owners = @('DEV'), [array]$DesignDocs = @())
    if (-not $Requirement) { $Requirement = ('requirements/req-' + $Id + '.md') }
    return [ordered]@{
        id = $Id; title = $Title; requirement = $Requirement; currentOwners = $Owners
        phase = $Phase; lifecycle = $Lifecycle; designDocs = $DesignDocs; currentWorker = @(); remark = ''
    }
}
function New-SyntheticArchive {
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][array]$Tasks,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Requirements,
        [string]$Overview = '',
        [System.Collections.IDictionary]$Design = @{}
    )
    $arch = Join-Path $Project ('.rdd/changes/archive/' + $Name)
    New-Item -ItemType Directory -Path (Join-Path $arch 'requirements') -Force | Out-Null
    if ($Overview) { Write-Utf8NoBom (Join-Path $arch 'requirements/overview.md') $Overview }
    foreach ($k in $Requirements.Keys) { Write-Utf8NoBom (Join-Path $arch ('requirements/' + $k)) ([string]$Requirements[$k]) }
    foreach ($k in $Design.Keys) {
        $dp = Join-Path $arch ('design/' + $k)
        New-Item -ItemType Directory -Path (Split-Path -Parent $dp) -Force | Out-Null
        Write-Utf8NoBom $dp ([string]$Design[$k])
    }
    Write-JsonFile (Join-Path $arch 'task.json') ([ordered]@{
        archive = $Name; generatedAt = '2026-11-26T00:00:00'; version = 1; tasks = $Tasks
    })
    return $arch
}
function New-FakeOpenspec { param([string]$Name = 'fakecli', [int]$ExitCode = 0, [string]$StderrText = '')
    $dir = Join-Path $script:Work $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $log = Join-Path $dir 'calls.log'
    $cmd = @(
        '@echo off',
        'echo %*>>"%FAKE_OPENSPEC_LOG%"',
        'if not "%FAKE_OPENSPEC_STDERR%"=="" echo %FAKE_OPENSPEC_STDERR% 1>&2',
        'exit /b %FAKE_OPENSPEC_EXIT%'
    ) -join "`r`n"
    Write-Utf8NoBom (Join-Path $dir 'openspec.cmd') $cmd
    return @{ dir = $dir; log = $log; exit = $ExitCode; stderr = $StderrText }
}
function Get-FakeEnv { param($Fake, [int]$ExitCode = -1)
    $code = if ($ExitCode -ge 0) { $ExitCode } else { [int]$Fake.exit }
    return @{ FAKE_OPENSPEC_LOG = $Fake.log; FAKE_OPENSPEC_EXIT = [string]$code; FAKE_OPENSPEC_STDERR = [string]$Fake.stderr }
}
function Get-CliCalls { param($Fake)
    if (-not (Test-Path -LiteralPath $Fake.log)) { return @() }
    return @((Read-Utf8Text $Fake.log) -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
}

# ---- case runner ------------------------------------------------------------
function Invoke-Case { param([string]$Id, [string]$Title, [scriptblock]$Body)
    if (-not $script:Entry) {
        Record-Skip ("$Id $Title") '待 DEV 交付：未探测到 rdd-engine/scripts/openspec-sync.ps1|.cmd'
        return
    }
    try { & $Body }
    catch { Assert-True $false ("$Id " + $Title) ('用例异常: ' + $_.Exception.Message) }
}

# ============================================================================
# Phase 0 — 出厂自检（BOM / 夹具 / 核心脚本零改动 / 适配层探针）
# ============================================================================
New-Item -ItemType Directory -Path $script:Work -Force | Out-Null

$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
Assert-True ($selfBytes[0] -eq 0xEF -and $selfBytes[1] -eq 0xBB -and $selfBytes[2] -eq 0xBF) `
    'SC-01 套件自身 UTF-8 BOM（中文正则/断言前提，tip QA-4183）' `
    ('{0:X2} {1:X2} {2:X2}' -f $selfBytes[0], $selfBytes[1], $selfBytes[2])

foreach ($rel in @('requirements/overview.md', 'requirements/artifact-deletion.md', 'requirements/artifact-pair-observability.md', 'requirements/exploration-entry-expansion.md', 'task.json')) {
    Assert-True (Test-Path -LiteralPath (Join-Path $script:FixtureDir $rel)) ('SC-02 冻结夹具在场: ' + $rel) $script:FixtureDir
}

foreach ($rel in @('rdd-engine/scripts/rdd-flow.ps1', 'rdd-engine/scripts/delivery-bridge.ps1', 'rdd-engine/scripts/start-role.ps1')) {
    $corePath = Join-Path $script:RepoRoot $rel
    $coreText = Read-Utf8Text $corePath
    Assert-True ($coreText -notmatch '(?i)openspec') ('SC-03 核心脚本零 OpenSpec 耦合: ' + $rel) 'requirement AC-10（#1 不改这三个脚本）'
}

$script:Entry = Resolve-SyncEntry
Write-Output ("INFO  适配层入口: " + $(if ($script:Entry) { $script:Entry } else { '(未探测到，行为用例将 SKIP)' }))

if ($true) {
    # adapter plumbing probe (stub entry): proves argv + env + cwd are wired before
    # any real implementation exists — a broken harness must fail here, not at VERIFY.
    $probe = Join-Path $script:Work 'probe-entry.ps1'
    Write-Utf8NoBom $probe @'
param([string]$Command, [string]$Archive)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[ordered]@{ command=$Command; archive=$Archive; root=$env:RDD_PROJECT_ROOT; cwd=(Get-Location).ProviderPath } | ConvertTo-Json -Compress
exit 0
'@
    $probeProject = New-Project 'probe-project'
    $savedEntry = $script:Entry
    $script:Entry = $probe
    $pr = Invoke-Sync -Command 'stage' -Project $probeProject -Archive 'C:\tmp\probe-archive'
    $script:Entry = $savedEntry
    $pj = $null
    try { $pj = $pr.stdout | ConvertFrom-Json } catch { }
    Assert-True ($null -ne $pj -and $pj.command -eq 'stage' -and $pj.archive -eq 'C:\tmp\probe-archive') `
        'SC-04 适配层传递命令与归档参数' $pr.raw
    Assert-True ($null -ne $pj -and $pj.root -eq $probeProject -and $pj.cwd -eq $probeProject) `
        'SC-05 适配层注入 RDD_PROJECT_ROOT 与 cwd' $pr.raw
}

# ============================================================================
# AC-1 项目级开关：enable / disable 与 .rdd/openspec/config.json
# ============================================================================
Invoke-Case 'TC-005' 'enable 在含 openspec/ 项目写出配置（enabled/publishConfirm/命名/覆盖策略）' {
    $p = New-Project 'tc005' -WithOpenspec
    $r = Invoke-Sync -Command 'enable' -Project $p
    Assert-True ($r.exit -eq 0) 'TC-005.a enable 退出码 0' $r.raw
    $cfg = Join-Path $p '.rdd/openspec/config.json'
    Assert-True (Test-Path -LiteralPath $cfg) 'TC-005.b 写出 .rdd/openspec/config.json' $r.raw
    if (Test-Path -LiteralPath $cfg) {
        $j = $null
        try { $j = Read-Utf8Text $cfg | ConvertFrom-Json } catch { }
        Assert-True ($null -ne $j) 'TC-005.c 配置为合法 JSON' (Read-Utf8Text $cfg)
        if ($null -ne $j) {
            $keys = @($j.PSObject.Properties.Name)
            Assert-True ($j.enabled -eq $true) 'TC-005.d enabled=true' (Read-Utf8Text $cfg)
            Assert-True ($keys -contains 'publishConfirm') 'TC-005.e publishConfirm 字段在场' ($keys -join ',')
            Assert-True (($keys | Where-Object { $_ -match '(?i)capabilit' }).Count -ge 1) 'TC-005.f capability 命名策略在场' ($keys -join ',')
            Assert-True (($keys | Where-Object { $_ -match '(?i)(overwrite|skip|publish)' }).Count -ge 1) 'TC-005.g 覆盖策略默认值在场' ($keys -join ',')
        }
    }
}

Invoke-Case 'TC-010' '项目无 openspec/ 时 enable 拒绝并给一行提示、不写配置' {
    $p = New-Project 'tc010'
    $r = Invoke-Sync -Command 'enable' -Project $p
    Assert-True ($r.exit -ne 0) 'TC-010.a enable 拒绝（非零退出）' $r.raw
    Assert-TextMatch $r.raw '(?i)openspec' 'TC-010.b 提示含 openspec' $r.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p '.rdd/openspec/config.json'))) 'TC-010.c 不写配置文件' ''
}

Invoke-Case 'TC-015' 'disable 写回 enabled=false 并保留其他字段（拒绝被记住）' {
    $p = New-Project 'tc015' -WithOpenspec -Enabled
    $cfg = Join-Path $p '.rdd/openspec/config.json'
    $before = $null
    try { $before = Read-Utf8Text $cfg | ConvertFrom-Json } catch { }
    $r = Invoke-Sync -Command 'disable' -Project $p
    Assert-True ($r.exit -eq 0) 'TC-015.a disable 退出码 0' $r.raw
    $after = $null
    try { $after = Read-Utf8Text $cfg | ConvertFrom-Json } catch { }
    Assert-True ($null -ne $after -and $after.enabled -eq $false) 'TC-015.b enabled 写回 false' (Read-Utf8Text $cfg)
    if ($null -ne $after -and $null -ne $before) {
        Assert-True ($after.publishConfirm -eq $before.publishConfirm) 'TC-015.c publishConfirm 保留' (Read-Utf8Text $cfg)
    }
}

Invoke-Case 'TC-020' '损坏配置按未开启处理（fail-safe，不静默开启、不产生文件）' {
    $p = New-Project 'tc020' -WithOpenspec
    Write-Utf8NoBom (Join-Path $p '.rdd/openspec/config.json') '{ this is not valid json'
    $arch = New-Archive $p
    $before = Get-TreeHash $p
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-020.a 损坏配置下 stage 拒绝（非零）' $r.raw
    Assert-True ((Get-TreeHash $p) -eq $before) 'TC-020.b 损坏配置不产生任何文件' ''
}

# ============================================================================
# AC-2 未开启（配置缺失 / enabled=false）→ 四命令全部拒绝，零文件
# ============================================================================
Invoke-Case 'TC-025' '未开启时 stage 拒绝、一行开启指引、零文件' {
    $p = New-Project 'tc025' -WithOpenspec
    $arch = New-Archive $p
    $before = Get-TreeHash $p
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-025.a stage 拒绝（非零）' $r.raw
    Assert-TextMatch $r.raw '(?i)openspec' 'TC-025.b 一行开启指引' $r.raw
    Assert-True ((Get-TreeHash $p) -eq $before -and -not (Test-Path -LiteralPath (Join-Path $arch 'openspec'))) 'TC-025.c 不产生任何文件' ''
    # enabled=false 与配置缺失同口径
    Write-JsonFile (Join-Path $p '.rdd/openspec/config.json') ([ordered]@{ enabled = $false; publishConfirm = $false })
    $before2 = Get-TreeHash $p
    $r2 = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r2.exit -ne 0) 'TC-025.d enabled=false 时 stage 同样拒绝' $r2.raw
    Assert-True ((Get-TreeHash $p) -eq $before2 -and -not (Test-Path -LiteralPath (Join-Path $arch 'openspec'))) 'TC-025.e enabled=false 同样零文件' ''
}

Invoke-Case 'TC-030' '未开启时 publish 拒绝、一行开启指引、零文件' {
    $p = New-Project 'tc030' -WithOpenspec
    $arch = New-Archive $p
    $before = Get-TreeHash $p
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-030.a publish 拒绝（非零）' $r.raw
    Assert-TextMatch $r.raw '(?i)openspec' 'TC-030.b 一行开启指引' $r.raw
    Assert-True ((Get-TreeHash $p) -eq $before) 'TC-030.c 不产生任何文件' ''
}

Invoke-Case 'TC-035' '未开启时 sync-tasks 拒绝、一行开启指引、零文件' {
    $p = New-Project 'tc035' -WithOpenspec
    $arch = New-Archive $p
    $before = Get-TreeHash $p
    $r = Invoke-Sync -Command 'sync-tasks' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-035.a sync-tasks 拒绝（非零）' $r.raw
    Assert-TextMatch $r.raw '(?i)openspec' 'TC-035.b 一行开启指引' $r.raw
    Assert-True ((Get-TreeHash $p) -eq $before) 'TC-035.c 不产生任何文件' ''
}

Invoke-Case 'TC-040' '未开启时 archive 拒绝（不触碰 openspec CLI）、零文件' {
    $p = New-Project 'tc040' -WithOpenspec
    $arch = New-Archive $p
    $fake = New-FakeOpenspec 'fake-tc040'
    $before = Get-TreeHash $p
    $r = Invoke-Sync -Command 'archive' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -ne 0) 'TC-040.a archive 拒绝（非零）' $r.raw
    Assert-TextMatch $r.raw '(?i)openspec' 'TC-040.b 一行开启指引' $r.raw
    Assert-True ((Get-CliCalls $fake).Count -eq 0) 'TC-040.c 未开启时不调用 openspec CLI' ((Get-CliCalls $fake) -join ' / ')
    Assert-True ((Get-TreeHash $p) -eq $before) 'TC-040.d 不产生任何文件' ''
}



# ============================================================================
# AC-3 stage：proposal / tasks / specs 骨架，CTO 阶段补 design
# ============================================================================
Invoke-Case 'TC-045' 'stage 生成 proposal/tasks/specs 三件产物（夹具 3 子需求）' {
    $p = New-Project 'tc045' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-045.a stage 退出码 0' $r.raw
    $stage = Join-Path $arch 'openspec'
    $prop = Join-Path $stage 'proposal.md'
    $tasks = Join-Path $stage 'tasks.md'
    Assert-True (Test-Path -LiteralPath $prop) 'TC-045.b proposal.md 生成' $r.raw
    Assert-FileContains $prop '运营端' 'TC-045.c proposal 含 overview 背景' ''
    Assert-FileContains $prop '需求全貌' 'TC-045.d proposal 含 overview 全貌' ''
    Assert-FileContains $prop '关键约束' 'TC-045.e proposal 含 overview 关键约束' ''
    Assert-True (Test-Path -LiteralPath $tasks) 'TC-045.f tasks.md 生成' ''
    Assert-FileContains $tasks '探索缓存页 KPI 层级式展开交互' 'TC-045.g tasks 含任务标题' ''
    Assert-TextMatch (Read-Utf8Text $tasks) '- \[x\][^\r\n]*探索缓存页 KPI 层级式展开交互' 'TC-045.h completed → [x]' (Read-Utf8Text $tasks)
    $spec = Join-Path $stage 'specs/artifact-deletion/spec.md'
    Assert-True (Test-Path -LiteralPath $spec) 'TC-045.i specs/artifact-deletion/spec.md 生成' $r.raw
    Assert-FileContains $spec '## ADDED Requirements' 'TC-045.j spec 骨架为 ADDED Requirements' ''
}

Invoke-Case 'TC-050' 'capability 命名 = 需求件名（三个 specs 目录精确匹配）' {
    $p = New-Project 'tc050' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $specDir = Join-Path $arch 'openspec/specs'
    $names = @()
    if (Test-Path -LiteralPath $specDir) {
        $names = @(Get-ChildItem -LiteralPath $specDir -Directory | Sort-Object Name | ForEach-Object { $_.Name })
    }
    Assert-True (($names -join ',') -eq 'artifact-deletion,artifact-pair-observability,exploration-entry-expansion') `
        'TC-050.a specs 目录 = 需求件名（无日期/标题）' ($names -join ',')
}

Invoke-Case 'TC-055' 'CTO 阶段（designDocs ready）追加 design.md 并合并 design/*-cto*.md' {
    $p = New-Project 'tc055' -WithOpenspec -Enabled
    $req = "# 需求甲`n`n- **描述**：设计合并用例。`n- **验收标准**：`n  1. 条件甲成立时返回甲。`n"
    $tasks = @(
        (New-SyntheticTask -Id 1 -Title '设计合并任务' -Requirement 'requirements/req-a.md' -Lifecycle 'completed' -Owners @('CTO') -DesignDocs @(
            [ordered]@{ path = 'design/foo-cto.md'; status = 'ready' },
            [ordered]@{ path = 'design/bar-cto.md'; status = 'ready' }
        ))
    )
    $arch = New-SyntheticArchive -Project $p -Name '2026-11-01-cto-ready' -Tasks $tasks `
        -Requirements ([ordered]@{ 'req-a.md' = $req }) `
        -Overview "# 概述`n`n## 背景`n`n设计合并夹具。`n`n## 关键约束`n`n无。`n" `
        -Design ([ordered]@{ 'foo-cto.md' = '# CTO-DESIGN-MARKER-ALPHA'; 'bar-cto.md' = '# CTO-DESIGN-MARKER-BETA' })
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-055.a CTO 阶段 stage 退出码 0' $r.raw
    $design = Join-Path $arch 'openspec/design.md'
    Assert-True (Test-Path -LiteralPath $design) 'TC-055.b design.md 生成' $r.raw
    Assert-FileContains $design 'CTO-DESIGN-MARKER-ALPHA' 'TC-055.c 合并 foo-cto.md' ''
    Assert-FileContains $design 'CTO-DESIGN-MARKER-BETA' 'TC-055.d 合并 bar-cto.md' ''
}

Invoke-Case 'TC-060' '归档无 overview.md → stage 拒绝且不建暂存区' {
    $p = New-Project 'tc060' -WithOpenspec -Enabled
    $req = "# 需求乙`n`n- **描述**：无 overview 夹具。`n- **验收标准**：`n  1. 条件乙。`n"
    $tasks = @((New-SyntheticTask -Id 1 -Title '无 overview 任务' -Requirement 'requirements/req-b.md' -Lifecycle 'completed'))
    $arch = New-SyntheticArchive -Project $p -Name 'no-overview' -Tasks $tasks -Requirements ([ordered]@{ 'req-b.md' = $req })
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-060.a 无 overview 时 stage 拒绝（非零）' $r.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $arch 'openspec'))) 'TC-060.b 不建暂存区' ''
    Assert-TextMatch $r.raw '(?i)(overview|总览|概览|背景)' 'TC-060.c 提示指向缺失 overview' $r.raw
}

Invoke-Case 'TC-065' '需求件无验收标准 → 空 ADDED 段 + 警告，仍产出骨架' {
    $p = New-Project 'tc065' -WithOpenspec -Enabled
    $req = "# 需求丙`n`n- **描述**：本需求件故意缺少验收条款，用于验证空 ADDED 段。`n"
    $tasks = @((New-SyntheticTask -Id 1 -Title '无验收标准任务' -Requirement 'requirements/req-c.md' -Lifecycle 'completed'))
    $arch = New-SyntheticArchive -Project $p -Name 'no-acceptance' -Tasks $tasks `
        -Requirements ([ordered]@{ 'req-c.md' = $req }) `
        -Overview "# 概述`n`n## 背景`n`n无验收夹具。`n`n## 关键约束`n`n无。`n"
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-065.a stage 仍成功（警告非阻断）' $r.raw
    $spec = Join-Path $arch 'openspec/specs/req-c/spec.md'
    Assert-FileContains $spec '## ADDED Requirements' 'TC-065.b 空 ADDED 段骨架在场' $r.raw
    Assert-TextMatch $r.raw '(?i)(警告|warning|验收标准)' 'TC-065.c 输出含空验收警告' $r.raw
}

Invoke-Case 'TC-070' 'legacy 归档 phase=null → tasks.md 按 owner 分节不崩' {
    $p = New-Project 'tc070' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-070.a legacy 归档 stage 退出码 0' $r.raw
    $tasks = Join-Path $arch 'openspec/tasks.md'
    $text = if (Test-Path -LiteralPath $tasks) { Read-Utf8Text $tasks } else { '' }
    Assert-TextMatch $text 'QA' 'TC-070.b 按 owner 出现分节（QA）' $text
    Assert-True ($text -notmatch '(?m)^#+\s*null\s*$') 'TC-070.c 不出现 null 分节' $text
    foreach ($t in @('探索缓存页 KPI 层级式展开交互', 'artifact/summary 合并产物条目与状态可观测', '探索缓存产物删除能力（写路径）')) {
        Assert-True ($text.Contains($t)) ('TC-070.d 任务标题在场: ' + $t) $text
    }
}

# ============================================================================
# AC-4 stage 重跑：proposal/design/tasks 覆盖刷新；改写的 spec 默认跳过
# ============================================================================
Invoke-Case 'TC-075' 'stage 重跑保护已改写 spec：跳过并列出，不覆盖' {
    $p = New-Project 'tc075' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $spec = Join-Path $arch 'openspec/specs/artifact-deletion/spec.md'
    $edited = (Read-Utf8Text $spec) + "`n`nQA-EDITED-MARKER`n"
    Write-Utf8NoBom $spec $edited
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-075.a 重跑 stage 退出码 0' $r.raw
    Assert-FileContains $spec 'QA-EDITED-MARKER' 'TC-075.b 已改写 spec 未被覆盖' ''
    Assert-TextMatch $r.raw '(?i)(跳过|skip)' 'TC-075.c 输出列出跳过项' $r.raw
    Assert-TextMatch $r.raw 'artifact-deletion' 'TC-075.d 跳过项点名 artifact-deletion' $r.raw
}

Invoke-Case 'TC-080' '-RefreshSpecs 先警告"将丢失已改写内容"再重生成 spec' {
    $p = New-Project 'tc080' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $spec = Join-Path $arch 'openspec/specs/artifact-deletion/spec.md'
    Write-Utf8NoBom $spec ((Read-Utf8Text $spec) + "`n`nQA-EDITED-MARKER`n")
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch -Extra @('-RefreshSpecs')
    Assert-True ($r.exit -eq 0) 'TC-080.a -RefreshSpecs 退出码 0' $r.raw
    Assert-True (-not (Read-Utf8Text $spec).Contains('QA-EDITED-MARKER')) 'TC-080.b spec 已重生成（改写内容消失）' ''
    Assert-TextMatch $r.raw '(?i)(丢失|警告|warn)' 'TC-080.c 重生成前给出丢失警告' $r.raw
}

Invoke-Case 'TC-085' '-RefreshSpecs 在无既有 spec 时不阻断正常生成' {
    $p = New-Project 'tc085' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $r = Invoke-Sync -Command 'stage' -Project $p -Archive $arch -Extra @('-RefreshSpecs')
    Assert-True ($r.exit -eq 0) 'TC-085.a 首次带 -RefreshSpecs 退出码 0' $r.raw
    Assert-True (Test-Path -LiteralPath (Join-Path $arch 'openspec/specs/artifact-deletion/spec.md')) 'TC-085.b spec 正常生成' $r.raw
}

# ============================================================================
# AC-5 publish：-DryRun 清单零写盘 / 纯复制 / 默认跳过 / -Force / 边界拒绝
# ============================================================================
Invoke-Case 'TC-090' 'publish -DryRun 列出清单且不写任何文件' {
    $p = New-Project 'tc090' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $before = Get-TreeHash $p
    $fake = New-FakeOpenspec 'fake-tc090'
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -Extra @('-DryRun') -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-090.a -DryRun 退出码 0' $r.raw
    Assert-True ((Get-TreeHash $p) -eq $before) 'TC-090.b -DryRun 零写盘' ''
    Assert-TextMatch $r.raw 'proposal\.md' 'TC-090.c 清单含 proposal.md' $r.raw
    Assert-TextMatch $r.raw 'tasks\.md' 'TC-090.d 清单含 tasks.md' $r.raw
    Assert-TextMatch $r.raw '(?i)(新建|新增|create|add)' 'TC-090.e 清单标注新建' $r.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p 'openspec/changes/exploration-cache-ux'))) 'TC-090.f 未创建 change 目录' ''
}

Invoke-Case 'TC-095' 'publish 把暂存区纯复制到 openspec/changes/<归档短名>/' {
    $p = New-Project 'tc095' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc095'
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-095.a publish 退出码 0' $r.raw
    $target = Join-Path $p 'openspec/changes/exploration-cache-ux'
    Assert-True (Test-Path -LiteralPath $target) 'TC-095.b 目标 change 目录 = 归档短名' $r.raw
    $diffs = @()
    if (Test-Path -LiteralPath $target) { $diffs = Compare-DirBytes (Join-Path $arch 'openspec') $target }
    Assert-True ($diffs.Count -eq 0) 'TC-095.c 暂存区与发布区逐字节一致' ($diffs -join ',')
}

Invoke-Case 'TC-100' 'publish 默认跳过已存在文件并列出，不覆盖' {
    $p = New-Project 'tc100' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc100'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $stagedProp = Join-Path $arch 'openspec/proposal.md'
    Write-Utf8NoBom $stagedProp ((Read-Utf8Text $stagedProp) + "`nQA-PUBLISH-MARKER`n")
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-100.a 二次 publish 退出码 0' $r.raw
    $publishedProp = Join-Path $p 'openspec/changes/exploration-cache-ux/proposal.md'
    Assert-True (-not (Read-Utf8Text $publishedProp).Contains('QA-PUBLISH-MARKER')) 'TC-100.b 已存在文件未被覆盖' ''
    Assert-TextMatch $r.raw '(?i)(跳过|skip)' 'TC-100.c 输出列出跳过项' $r.raw
    Assert-TextMatch $r.raw 'proposal\.md' 'TC-100.d 跳过项点名 proposal.md' $r.raw
}

Invoke-Case 'TC-105' 'publish -Force 覆盖已存在文件' {
    $p = New-Project 'tc105' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc105'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $stagedProp = Join-Path $arch 'openspec/proposal.md'
    Write-Utf8NoBom $stagedProp ((Read-Utf8Text $stagedProp) + "`nQA-PUBLISH-MARKER`n")
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -Extra @('-Force') -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-105.a -Force publish 退出码 0' $r.raw
    $publishedProp = Join-Path $p 'openspec/changes/exploration-cache-ux/proposal.md'
    Assert-True ((Read-Utf8Text $publishedProp).Contains('QA-PUBLISH-MARKER')) 'TC-105.b 已存在文件被覆盖' ''
}

Invoke-Case 'TC-110' '配置已开启但 openspec/ 根缺失 → publish 拒绝并提示先初始化' {
    $p = New-Project 'tc110' -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-110.a publish 拒绝（非零）' $r.raw
    Assert-TextMatch $r.raw '(?i)(openspec)' 'TC-110.b 提示含 openspec' $r.raw
    Assert-TextMatch $r.raw '(?i)(初始化|init)' 'TC-110.c 提示先初始化 openspec/' $r.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p 'openspec'))) 'TC-110.d 不自动创建 openspec/' ''
}

Invoke-Case 'TC-115' '同名 change 已归档 → publish 拒绝（归档不可逆）' {
    $p = New-Project 'tc115' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    New-Item -ItemType Directory -Path (Join-Path $p ('openspec/changes/archive/' + $script:FixtureArchiveName)) -Force | Out-Null
    $fake = New-FakeOpenspec 'fake-tc115'
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -ne 0) 'TC-115.a 同名历史归档时 publish 拒绝' $r.raw
    Assert-TextMatch $r.raw '(?i)(归档|archive|历史|exists)' 'TC-115.b 提示归档冲突' $r.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p 'openspec/changes/exploration-cache-ux'))) 'TC-115.c 未创建 change 目录' ''
}

# ============================================================================
# AC-6 openspec CLI 可选：present → validate --strict；absent → 写入并跳过
# ============================================================================
Invoke-Case 'TC-120' 'CLI 在场：publish 后执行 openspec validate <name> --strict' {
    $p = New-Project 'tc120' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc120'
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-120.a validate 通过时 publish 退出码 0' $r.raw
    $calls = Get-CliCalls $fake
    $hit = @($calls | Where-Object { $_ -match '(?i)validate' -and $_ -match '--strict' -and $_ -match 'exploration-cache-ux' })
    Assert-True ($hit.Count -ge 1) 'TC-120.b 调用 openspec validate <name> --strict' ($calls -join ' / ')
}

Invoke-Case 'TC-125' 'CLI 在场但 validate 失败 → 失败项回显且 publish 返回非零' {
    $p = New-Project 'tc125' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc125' -ExitCode 1 -StderrText 'strict validate failed: requirement has no scenario'
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -ne 0) 'TC-125.a validate 失败时 publish 非零' $r.raw
    Assert-TextMatch $r.raw 'strict validate failed' 'TC-125.b 失败项原样回显' $r.raw
}

Invoke-Case 'TC-130' 'CLI 缺失：仍完成写入，提示已跳过 validate/archive，返回零' {
    $p = New-Project 'tc130' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -NoCli
    Assert-True ($r.exit -eq 0) 'TC-130.a 无 CLI 时 publish 退出码 0' $r.raw
    Assert-True (Test-Path -LiteralPath (Join-Path $p 'openspec/changes/exploration-cache-ux/proposal.md')) 'TC-130.b 文件仍全部写入' $r.raw
    Assert-TextMatch $r.raw '(?i)(已跳过|skip)' 'TC-130.c 明确提示已跳过' $r.raw
    Assert-TextMatch $r.raw '(?i)openspec' 'TC-130.d 提示说明未检测到 openspec CLI' $r.raw
}

# ============================================================================
# AC-7 sync-tasks：复选框 ← task.json lifecycle（暂存区与已发布双写）
# ============================================================================
Invoke-Case 'TC-135' 'sync-tasks 把 lifecycle 映射为复选框并同步暂存区+发布区' {
    $p = New-Project 'tc135' -WithOpenspec -Enabled
    $req = "# 需求丁`n`n- **描述**：任务同步夹具。`n- **验收标准**：`n  1. 条件丁。`n"
    $tasks = @(
        (New-SyntheticTask -Id 1 -Title '任务完成甲' -Requirement 'requirements/req-d.md' -Lifecycle 'completed'),
        (New-SyntheticTask -Id 2 -Title '任务进行乙' -Requirement 'requirements/req-d.md' -Lifecycle 'active'),
        (New-SyntheticTask -Id 3 -Title '任务完成丙' -Requirement 'requirements/req-d.md' -Lifecycle 'completed')
    )
    $arch = New-SyntheticArchive -Project $p -Name 'sync-tasks-fixture' -Tasks $tasks `
        -Requirements ([ordered]@{ 'req-d.md' = $req }) `
        -Overview "# 概述`n`n## 背景`n`n任务同步夹具。`n`n## 关键约束`n`n无。`n"
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $staged = Join-Path $arch 'openspec/tasks.md'
    $before = Read-Utf8Text $staged
    Assert-TextMatch $before '- \[ \][^\r\n]*任务进行乙' 'TC-135.a 初始 active → [ ]' $before
    $fake = New-FakeOpenspec 'fake-tc135'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $taskJson = Join-Path $arch 'task.json'
    $j = Read-Utf8Text $taskJson | ConvertFrom-Json
    foreach ($t in @($j.tasks)) { if ([int]$t.id -eq 2) { $t.lifecycle = 'completed' } }
    Write-JsonFile $taskJson $j
    $r = Invoke-Sync -Command 'sync-tasks' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-135.b sync-tasks 退出码 0' $r.raw
    $stagedAfter = Read-Utf8Text $staged
    Assert-TextMatch $stagedAfter '- \[x\][^\r\n]*任务进行乙' 'TC-135.c 暂存区 completed → [x]' $stagedAfter
    $pub = Join-Path $p 'openspec/changes/sync-tasks-fixture/tasks.md'
    Assert-TextMatch (Read-Utf8Text $pub) '- \[x\][^\r\n]*任务进行乙' 'TC-135.d 已发布 tasks.md 同步更新' (Read-Utf8Text $pub)
}

Invoke-Case 'TC-140' 'sync-tasks 在尚无已发布副本时只更新暂存区且不报错' {
    $p = New-Project 'tc140' -WithOpenspec -Enabled
    $req = "# 需求戊`n`n- **描述**：无发布副本夹具。`n- **验收标准**：`n  1. 条件戊。`n"
    $tasks = @((New-SyntheticTask -Id 1 -Title '暂存同步任务' -Requirement 'requirements/req-e.md' -Lifecycle 'active'))
    $arch = New-SyntheticArchive -Project $p -Name 'staging-only' -Tasks $tasks `
        -Requirements ([ordered]@{ 'req-e.md' = $req }) `
        -Overview "# 概述`n`n## 背景`n`n无发布副本夹具。`n`n## 关键约束`n`n无。`n"
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $r = Invoke-Sync -Command 'sync-tasks' -Project $p -Archive $arch
    Assert-True ($r.exit -eq 0) 'TC-140.a sync-tasks 退出码 0' $r.raw
    Assert-True (Test-Path -LiteralPath (Join-Path $arch 'openspec/tasks.md')) 'TC-140.b 暂存区 tasks.md 仍在' ''
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p 'openspec/changes/staging-only'))) 'TC-140.c 未擅自创建已发布副本' ''
}

Invoke-Case 'TC-145' 'sync-tasks 重复执行幂等（第二次字节一致）' {
    $p = New-Project 'tc145' -WithOpenspec -Enabled
    $req = "# 需求己`n`n- **描述**：幂等夹具。`n- **验收标准**：`n  1. 条件己。`n"
    $tasks = @((New-SyntheticTask -Id 1 -Title '幂等任务' -Requirement 'requirements/req-f.md' -Lifecycle 'completed'))
    $arch = New-SyntheticArchive -Project $p -Name 'idem' -Tasks $tasks `
        -Requirements ([ordered]@{ 'req-f.md' = $req }) `
        -Overview "# 概述`n`n## 背景`n`n幂等夹具。`n`n## 关键约束`n`n无。`n"
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc145'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $null = Invoke-Sync -Command 'sync-tasks' -Project $p -Archive $arch
    $staged = Join-Path $arch 'openspec/tasks.md'
    $pub = Join-Path $p 'openspec/changes/idem/tasks.md'
    $h1 = if (Test-Path -LiteralPath $staged) { (Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash } else { '' }
    $p1 = if (Test-Path -LiteralPath $pub) { (Get-FileHash -LiteralPath $pub -Algorithm SHA256).Hash } else { '' }
    $null = Invoke-Sync -Command 'sync-tasks' -Project $p -Archive $arch
    $h2 = if (Test-Path -LiteralPath $staged) { (Get-FileHash -LiteralPath $staged -Algorithm SHA256).Hash } else { '' }
    $p2 = if (Test-Path -LiteralPath $pub) { (Get-FileHash -LiteralPath $pub -Algorithm SHA256).Hash } else { '' }
    Assert-True ($h1 -ne '' -and $h1 -eq $h2) 'TC-145.a 暂存区二次一致' ("$h1 / $h2")
    Assert-True ($p1 -ne '' -and $p1 -eq $p2) 'TC-145.b 发布区二次一致' ("$p1 / $p2")
}

# ============================================================================
# AC-8 archive：显式调用、前置校验、二次确认不可关
# ============================================================================
function Invoke-ArchiveSync { param([string]$Project, [string]$Archive, [string]$Answer, [string[]]$Extra = @(), [string]$FakeCliDir = '', [hashtable]$ExtraEnv = @{}, [switch]$NoCli)
    $argvExtra = @($Extra)
    if ($env:OPENSPEC_SYNC_CONFIRM_ARGS) { $argvExtra += @($env:OPENSPEC_SYNC_CONFIRM_ARGS -split '\s+') }
    return Invoke-Sync -Command 'archive' -Project $Project -Archive $Archive -Extra $argvExtra -StdinText ($Answer + "`n") -NoCli:$NoCli -FakeCliDir $FakeCliDir -ExtraEnv $ExtraEnv
}

Invoke-Case 'TC-150' 'archive 前置校验：task.json 未全部 completed → 拒绝' {
    $p = New-Project 'tc150' -WithOpenspec -Enabled
    $req = "# 需求庚`n`n- **描述**：未完成夹具。`n- **验收标准**：`n  1. 条件庚。`n"
    $tasks = @(
        (New-SyntheticTask -Id 1 -Title '未完成任务甲' -Requirement 'requirements/req-g.md' -Lifecycle 'active'),
        (New-SyntheticTask -Id 2 -Title '完成任务乙' -Requirement 'requirements/req-g.md' -Lifecycle 'completed')
    )
    $arch = New-SyntheticArchive -Project $p -Name 'incomplete' -Tasks $tasks `
        -Requirements ([ordered]@{ 'req-g.md' = $req }) `
        -Overview "# 概述`n`n## 背景`n`n未完成夹具。`n`n## 关键约束`n`n无。`n"
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc150'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $r = Invoke-ArchiveSync -Project $p -Archive $arch -Answer 'y' -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -ne 0) 'TC-150.a 未全部完成时 archive 拒绝' $r.raw
    Assert-True (@((Get-CliCalls $fake) | Where-Object { $_ -match '(?i)archive' }).Count -eq 0) 'TC-150.b 未调用 openspec archive' ((Get-CliCalls $fake) -join ' / ')
    Assert-TextMatch $r.raw '(?i)(completed|完成|lifecycle)' 'TC-150.c 提示指向未完成任务' $r.raw
}

Invoke-Case 'TC-155' 'archive 前置校验：validate 未通过 → 拒绝' {
    $p = New-Project 'tc155' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc155' -ExitCode 1 -StderrText 'strict validate failed: scenario missing'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $r = Invoke-ArchiveSync -Project $p -Archive $arch -Answer 'y' -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -ne 0) 'TC-155.a validate 失败时 archive 拒绝' $r.raw
    Assert-True (@((Get-CliCalls $fake) | Where-Object { $_ -match '(?i)^archive' }).Count -eq 0) 'TC-155.b 未调用 openspec archive' ((Get-CliCalls $fake) -join ' / ')
    Assert-TextMatch $r.raw 'strict validate failed' 'TC-155.c 校验失败原样回显' $r.raw
}

Invoke-Case 'TC-160' 'CLI 缺失且未给 -SkipValidate → archive 拒绝' {
    $p = New-Project 'tc160' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -NoCli
    $r = Invoke-ArchiveSync -Project $p -Archive $arch -Answer 'y' -NoCli
    Assert-True ($r.exit -ne 0) 'TC-160.a 缺 CLI 无 -SkipValidate 时拒绝' $r.raw
    Assert-TextMatch $r.raw '(?i)SkipValidate' 'TC-160.b 提示需显式 -SkipValidate' $r.raw
}

Invoke-Case 'TC-165' '全部完成 + validate 通过 + 确认 → 调用 openspec archive <name>' {
    $p = New-Project 'tc165' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc165'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $r = Invoke-ArchiveSync -Project $p -Archive $arch -Answer 'y' -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-165.a archive 退出码 0' $r.raw
    $calls = Get-CliCalls $fake
    Assert-True (@($calls | Where-Object { $_ -match '(?i)\barchive\b' -and $_ -match 'exploration-cache-ux' }).Count -ge 1) `
        'TC-165.b 调用 openspec archive <name>' ($calls -join ' / ')
}

Invoke-Case 'TC-170' '二次确认不可通过配置关闭：publishConfirm=false 时 archive 仍询问，拒绝则中止' {
    $p = New-Project 'tc170' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc170'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $r = Invoke-ArchiveSync -Project $p -Archive $arch -Answer 'n' -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True (@((Get-CliCalls $fake) | Where-Object { $_ -match '(?i)^archive' }).Count -eq 0) `
        'TC-170.a 拒绝确认后未调用 openspec archive' ((Get-CliCalls $fake) -join ' / ')
}

Invoke-Case 'TC-175' 'CLI 缺失 + -SkipValidate + 全部完成 → 前置通过并明确提示跳过 archive' {
    $p = New-Project 'tc175' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -NoCli
    $r = Invoke-ArchiveSync -Project $p -Archive $arch -Answer 'y' -Extra @('-SkipValidate') -NoCli
    Assert-True ($r.exit -eq 0) 'TC-175.a 显式跳过 validate 后 archive 退出码 0' $r.raw
    Assert-TextMatch $r.raw '(?i)(已跳过|skip)' 'TC-175.b 明确提示跳过 archive' $r.raw
}

# ============================================================================
# AC-9 夹具端到端：开启 → stage → 改写 spec → publish → validate --strict
# ============================================================================
Invoke-Case 'TC-180' '夹具全流程走通真实 openspec validate --strict（CLI 在场才可执行）' {
    $realCli = Get-Command openspec -ErrorAction SilentlyContinue
    if (-not $realCli) {
        Record-Skip 'TC-180 夹具全流程真实 validate --strict' '本机未安装 openspec CLI（R7 可选依赖）——留待集成环境复跑'
        return
    }
    $p = New-Project 'tc180' -WithOpenspec
    $arch = New-Archive $p
    $r0 = Invoke-Sync -Command 'enable' -Project $p
    Assert-True ($r0.exit -eq 0) 'TC-180.a enable 退出码 0' $r0.raw
    $r1 = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    Assert-True ($r1.exit -eq 0) 'TC-180.b stage 退出码 0' $r1.raw
    $spec = Join-Path $arch 'openspec/specs/artifact-deletion/spec.md'
    if (Test-Path -LiteralPath $spec) {
        Write-Utf8NoBom $spec @'
## ADDED Requirements

### Requirement: Artifact pair deletion SHALL be atomic

The system SHALL remove an artifact pair atomically.

#### Scenario: delete an existing pair

- **WHEN** the operator confirms deletion of an existing artifact pair
- **THEN** both files are removed and the pair no longer appears
'@
    }
    $r2 = Invoke-Sync -Command 'publish' -Project $p -Archive $arch
    Assert-True ($r2.exit -eq 0) 'TC-180.c publish + validate 退出码 0' $r2.raw
    $v = $null
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    # The CLI resolves the nearest openspec/ root from its working directory
    # (guide section 7); validating from the suite's own cwd would answer
    # "Unknown item". Run it inside the fixture project, as the engine does.
    try {
        Push-Location -LiteralPath $p
        try { $v = & openspec validate exploration-cache-ux --strict 2>&1 | Out-String; $vc = $LASTEXITCODE }
        finally { Pop-Location }
    }
    finally { $ErrorActionPreference = $oldEap }
    Assert-True ($vc -eq 0) 'TC-180.d 独立复跑 openspec validate --strict 通过' ([string]$v)
}

Invoke-Case 'TC-185' 'stage 只写在归档暂存区（.rdd/ 与 openspec/ 之外零写入）' {
    $p = New-Project 'tc185' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $before = Get-TreeFiles $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $after = Get-TreeFiles $p
    $added = @($after | Where-Object { $before -notcontains $_ })
    $outside = @($added | Where-Object { $_ -notmatch '^\.rdd/' -and $_ -notmatch '^openspec/' })
    Assert-True ($outside.Count -eq 0) 'TC-185.a 新增文件全部位于 .rdd/ 或 openspec/' ($outside -join ',')
    $stagingRoot = ('.rdd/changes/archive/' + $script:FixtureArchiveName + '/openspec/')
    $wrong = @($added | Where-Object { $_ -match '^\.rdd/' -and $_ -notlike ($stagingRoot + '*') -and $_ -notlike '.rdd/openspec/*' })
    Assert-True ($wrong.Count -eq 0) 'TC-185.b stage 写面限定归档暂存区' ($wrong -join ',')
}

Invoke-Case 'TC-190' '暂存区镜像 OpenSpec change 结构（proposal/tasks/specs）' {
    $p = New-Project 'tc190' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $stage = Join-Path $arch 'openspec'
    Assert-True ((Test-Path -LiteralPath (Join-Path $stage 'proposal.md')) -and (Test-Path -LiteralPath (Join-Path $stage 'tasks.md'))) `
        'TC-190.a proposal.md + tasks.md 在场' ''
    $specFiles = @()
    if (Test-Path -LiteralPath (Join-Path $stage 'specs')) { $specFiles = @(Get-ChildItem -LiteralPath (Join-Path $stage 'specs') -Recurse -File -Filter 'spec.md') }
    Assert-True ($specFiles.Count -eq 3) 'TC-190.b 三个 specs/<cap>/spec.md' ($specFiles.FullName -join ',')
}

# ============================================================================
# AC-10 非 git / 非 dsh 可运行；不执行 openspec init；实现与核心脚本分离
# ============================================================================
Invoke-Case 'TC-195' '非 git、无 dsh 环境（最小 PATH）下 enable/stage/publish 可运行' {
    $p = New-Project 'tc195' -WithOpenspec
    $fake = New-FakeOpenspec 'fake-tc195'
    $r1 = Invoke-Sync -Command 'enable' -Project $p -MinimalPath
    Assert-True ($r1.exit -eq 0) 'TC-195.a enable 在非 git 环境成功' $r1.raw
    $arch = New-Archive $p
    $r2 = Invoke-Sync -Command 'stage' -Project $p -Archive $arch -MinimalPath
    Assert-True ($r2.exit -eq 0) 'TC-195.b stage 在非 git 环境成功' $r2.raw
    $r3 = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -MinimalPath -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r3.exit -eq 0) 'TC-195.c publish 在非 git 环境成功' $r3.raw
}

Invoke-Case 'TC-200' '不执行 openspec init：openspec/ 缺失时拒绝且不补建根目录' {
    $p = New-Project 'tc200' -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch
    Assert-True ($r.exit -ne 0) 'TC-200.a publish 拒绝（非零）' $r.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p 'openspec'))) 'TC-200.b 未自动 openspec init' ''
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $p 'openspec/config.yaml'))) 'TC-200.c 未生成 openspec/config.yaml' ''
}

Invoke-Case 'TC-205' '实现独立成脚本（含 .cmd 入口与 BOM），不内联进核心路由脚本' {
    $entry = $script:Entry
    if (-not ($entry -like (Join-Path $script:RepoRoot 'rdd-engine/scripts/*'))) {
        Record-Skip 'TC-205 实现独立成脚本（含 .cmd 入口与 BOM），不内联进核心路由脚本' 'EntryOverride 指向仓外/临时替身，改由仓内真实入口验证'
        return
    }
    $rel = $entry.Substring($script:RepoRoot.Length).TrimStart('\', '/') -replace '\\', '/'
    Assert-True ($rel -like 'rdd-engine/scripts/*') 'TC-205.a 入口位于 rdd-engine/scripts/' $rel
    $coreRel = @('rdd-engine/scripts/rdd-flow.ps1', 'rdd-engine/scripts/delivery-bridge.ps1', 'rdd-engine/scripts/start-role.ps1')
    Assert-True ($coreRel -notcontains $rel) 'TC-205.b 入口不是三个核心脚本之一' $rel
    if ($entry -like '*.ps1') {
        $bytes = [System.IO.File]::ReadAllBytes($entry)
        Assert-True ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'TC-205.c 入口 .ps1 带 UTF-8 BOM' ('{0:X2} {1:X2} {2:X2}' -f $bytes[0], $bytes[1], $bytes[2])
        $cmd = [System.IO.Path]::ChangeExtension($entry, '.cmd')
        Assert-True (Test-Path -LiteralPath $cmd) 'TC-205.d 配套 .cmd 入口在场' $cmd
        if (Test-Path -LiteralPath $cmd) {
            Assert-TextMatch (Read-Utf8Text $cmd) '-File' 'TC-205.e .cmd 经 powershell -File 转发' (Read-Utf8Text $cmd)
        }
    }
}

# ============================================================================
# VERIFY 增量（2026-11-30）：实现揭示 + 用户裁决（D11）后补的基线缺口
# ============================================================================
Invoke-Case 'TC-210' 'enable 维护 .rdd/.gitignore 托管块（保留用户规则、重跑幂等、disable 摘除）' {
    $p = New-Project 'tc210' -WithOpenspec
    $gi = Join-Path $p '.rdd/.gitignore'
    Write-Utf8NoBom $gi "user-rule.txt`n"
    $r1 = Invoke-Sync -Command 'enable' -Project $p
    Assert-True ($r1.exit -eq 0) 'TC-210.a enable 退出码 0' $r1.raw
    $t1 = if (Test-Path -LiteralPath $gi) { Read-Utf8Text $gi } else { '' }
    Assert-True ($t1.Contains('# >>> coderdd openspec-sync >>>') -and $t1.Contains('# <<< coderdd openspec-sync <<<')) 'TC-210.b 托管块在场' $t1
    Assert-True ($t1.Contains('user-rule.txt')) 'TC-210.c 用户既有规则保留' $t1
    $r2 = Invoke-Sync -Command 'enable' -Project $p
    $t2 = Read-Utf8Text $gi
    $begins = ([regex]::Matches($t2, [regex]::Escape('# >>> coderdd openspec-sync >>>'))).Count
    Assert-True ($r2.exit -eq 0 -and $begins -eq 1) 'TC-210.d 重跑幂等（托管块恰一个）' $t2
    $r3 = Invoke-Sync -Command 'disable' -Project $p
    $t3 = if (Test-Path -LiteralPath $gi) { Read-Utf8Text $gi } else { '' }
    Assert-True ($r3.exit -eq 0 -and -not $t3.Contains('coderdd openspec-sync')) 'TC-210.e disable 摘除托管块' $t3
    Assert-True ($t3.Contains('user-rule.txt')) 'TC-210.f disable 保留用户规则' $t3
    $p2 = New-Project 'tc210b' -WithOpenspec
    $null = Invoke-Sync -Command 'enable' -Project $p2
    $gi2 = Join-Path $p2 '.rdd/.gitignore'
    $null = Invoke-Sync -Command 'disable' -Project $p2
    Assert-True (-not (Test-Path -LiteralPath $gi2)) 'TC-210.g 仅托管块时 disable 删除 .rdd/.gitignore' ''
}

Invoke-Case 'TC-215' 'publish 确认门：有 stdin 答 n → CONFIRM_REQUIRED 零写入；-Confirmed 放行' {
    $p = New-Project 'tc215' -WithOpenspec
    Write-JsonFile (Join-Path $p '.rdd/openspec/config.json') ([ordered]@{ enabled = $true; publishConfirm = $true })
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc215'
    $target = Join-Path $p 'openspec/changes/exploration-cache-ux'
    $r1 = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -StdinText "n`n" -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r1.exit -ne 0) 'TC-215.a 答 n 时 publish 拒绝（非零）' $r1.raw
    Assert-True (-not (Test-Path -LiteralPath $target)) 'TC-215.b 答 n 时零写入' ''
    Assert-TextMatch $r1.raw '(?i)(CONFIRM_REQUIRED|confirmation)' 'TC-215.c 错误码/提示指向确认缺失' $r1.raw
    $r2 = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -Extra @('-Confirmed') -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r2.exit -eq 0) 'TC-215.d -Confirmed 显式确认后 publish 成功' $r2.raw
    Assert-True (Test-Path -LiteralPath (Join-Path $target 'proposal.md')) 'TC-215.e -Confirmed 后文件写入' $r2.raw
}

Invoke-Case 'TC-220' 'publishConfirm=true 且完全无 stdin 通道 → 放行并在 notes 记录确认被跳过（D11 裁决）' {
    $p = New-Project 'tc220' -WithOpenspec
    Write-JsonFile (Join-Path $p '.rdd/openspec/config.json') ([ordered]@{ enabled = $true; publishConfirm = $true })
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc220'
    $r = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -StdinText '' -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -eq 0) 'TC-220.a 无 stdin 通道时 publish 放行（退出 0）' $r.raw
    Assert-True (Test-Path -LiteralPath (Join-Path $p 'openspec/changes/exploration-cache-ux/proposal.md')) 'TC-220.b 文件已写入' $r.raw
    Assert-TextMatch $r.raw '(?i)(confirmation skipped|skipped.*confirm)' 'TC-220.c notes 明示确认被跳过' $r.raw
}

Invoke-Case 'TC-225' 'archive 无任何 stdin 回答（EOF）→ CONFIRM_REQUIRED，不调用 openspec archive' {
    $p = New-Project 'tc225' -WithOpenspec -Enabled
    $arch = New-Archive $p
    $null = Invoke-Sync -Command 'stage' -Project $p -Archive $arch
    $fake = New-FakeOpenspec 'fake-tc225'
    $null = Invoke-Sync -Command 'publish' -Project $p -Archive $arch -Extra @('-Confirmed') -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    $r = Invoke-Sync -Command 'archive' -Project $p -Archive $arch -StdinText '' -FakeCliDir $fake.dir -ExtraEnv (Get-FakeEnv $fake)
    Assert-True ($r.exit -ne 0) 'TC-225.a EOF 时 archive 拒绝（非零）' $r.raw
    Assert-True (@((Get-CliCalls $fake) | Where-Object { $_ -match '(?i)^archive' }).Count -eq 0) 'TC-225.b 未调用 openspec archive' ((Get-CliCalls $fake) -join ' / ')
    Assert-TextMatch $r.raw '(?i)(CONFIRM_REQUIRED|confirmation)' 'TC-225.c 提示确认缺失' $r.raw
}

# ============================================================================
# summary
# ============================================================================
$failed = @($script:Results | Where-Object { -not $_.ok }).Count
$asserts = $script:Results.Count
$total = $asserts + $script:Skips.Count
Write-Output ''
Write-Output ("总结: total={0}  asserts={1}  skipped={2}  failed={3}" -f $total, $asserts, $script:Skips.Count, $failed)
if ($script:Skips.Count -gt 0) {
    Write-Output 'SKIP 清单（待 DEV 交付的行为面；实现落地后同命令自动激活）:'
    foreach ($s in $script:Skips) { Write-Output ('  - ' + $s.name) }
}
if (-not $KeepWork -and (Test-Path -LiteralPath $script:Work)) {
    Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed -gt 0) { exit 1 } else { exit 0 }