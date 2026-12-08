# openspec-sync.ps1 engine regression suite (house mode)
#
# Covers the engine-side contract of the one-way CodeRDD -> OpenSpec export CLI
# (archive 2026-11-26-openspec-one-way-sync, requirement #1): entry shape, the
# enable/disable switch and its .rdd/ localization, the stage mapping skeleton,
# stage re-run protection, publish copy + exact openspec argv, sync-tasks
# checkbox projection, every archive gate, and the write-face boundary.
#
# The QA acceptance contract lives outside the engine repo
# (.rdd/tests/openspec-sync/openspec-sync-contract.ps1) -- this suite is the
# engine-side regression, so both can evolve independently (precedent:
# .rdd/tests/code-metrics/ + rdd-engine/tests/test-code-metrics.ps1).
#
# Every scenario runs in a one-shot project under %TEMP% (RDD_PROJECT_ROOT
# injected, cwd = project root) and never touches the repository tree. The real
# openspec CLI is optional (R7); a stub openspec.cmd pins argv and exit codes.
#
# Usage: powershell -File rdd-engine/tests/test-openspec-sync.ps1
# Exit code 0 = all green.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$script:ScriptsDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$script:Entry = Join-Path $script:ScriptsDir 'openspec-sync.ps1'
$script:CmdEntry = Join-Path $script:ScriptsDir 'openspec-sync.cmd'
$script:Work = Join-Path $env:TEMP ('openspec-sync-engine-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:FullPath = $env:PATH
$script:NoCliPath = (@($env:PATH -split ';' | Where-Object {
    $item = $_.Trim()
    if (-not $item) { return $false }
    -not ((Test-Path -LiteralPath (Join-Path $item 'openspec.cmd')) -or
          (Test-Path -LiteralPath (Join-Path $item 'openspec.exe')))
}) -join ';')

$script:Results = @()
function Assert-True {
    param([bool]$Condition, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Condition }
    if ($Condition) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8NoBom)
}

function Read-AnyText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($bytes)
    }
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Get-TreeFiles {
    param([string]$Root)
    $relative = @()
    foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Force) {
        $relative += ($file.FullName.Substring($Root.Length).TrimStart('\', '/') -replace '\\', '/')
    }
    return @($relative | Sort-Object)
}

function Get-TreeHash {
    param([string]$Root)
    $lines = @()
    foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Force) {
        $relative = $file.FullName.Substring($Root.Length).TrimStart('\', '/') -replace '\\', '/'
        $lines += ($relative + '|' + (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash)
    }
    return (($lines | Sort-Object) -join "`n")
}

function New-StubCli {
    param([string]$Name, [int]$ExitCode = 0, [string]$StderrText = '')
    $directory = Join-Path $script:Work $Name
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $log = Join-Path $directory 'calls.log'
    $lines = @(
        '@echo off',
        'echo %*>>"%FAKE_OPENSPEC_LOG%"',
        'if not "%FAKE_OPENSPEC_STDERR%"=="" echo %FAKE_OPENSPEC_STDERR% 1>&2',
        ('exit /b ' + $ExitCode)
    )
    Write-Utf8NoBom (Join-Path $directory 'openspec.cmd') ((($lines -join "`r`n")) + "`r`n")
    return @{ dir = $directory; log = $log; stderr = $StderrText }
}

function Get-CliCalls {
    param([hashtable]$Stub)
    if (-not (Test-Path -LiteralPath $Stub.log)) { return @() }
    return @((Read-AnyText $Stub.log) -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
}

function New-TestProject {
    param([string]$Name, [switch]$WithOpenspec, [switch]$Enabled)
    $project = Join-Path $script:Work $Name
    New-Item -ItemType Directory -Path $project -Force | Out-Null
    if ($WithOpenspec) {
        New-Item -ItemType Directory -Path (Join-Path $project 'openspec/changes') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $project 'openspec/specs') -Force | Out-Null
    }
    if ($Enabled) {
        $config = [ordered]@{ enabled = $true; publishConfirm = $false; capabilityNaming = 'requirement-file'; overwritePolicy = 'skip' }
        Write-Utf8NoBom (Join-Path $project '.rdd/openspec/config.json') ((($config | ConvertTo-Json -Depth 5)) + "`n")
    }
    return $project
}

function New-TestArchive {
    param([string]$Project, [string]$Name = '2026-11-01-engine-fixture', [string]$Lifecycle = 'completed', [string]$CtoDesign = '', [array]$ExtraTasks = @())
    $archivePath = Join-Path $Project ('.rdd/changes/archive/' + $Name)
    $overview = @(
        '# Engine fixture overview', '',
        '## 背景', '', 'FI-LAYER-BACKGROUND-MARKER.', '',
        '## 需求全貌（确认版）', '', 'FI-LAYER-SCOPE-MARKER.', '',
        '## 需求索引', '', '| 1 | fi-item.md | Fixture item | 高 | R1 |', '',
        '## 关键约束', '', 'FI-LAYER-CONSTRAINT-MARKER.'
    )
    $requirement = @(
        '# Fixture item', '',
        '- **描述**：系统应保持夹具条目可导出。', '',
        '- **验收标准**：',
        '  1. 操作员点击导出时生成条目文件。',
        '  2. 缺少来源文件时明确报错。'
    )
    $task = [ordered]@{
        id = 1; title = 'Fixture task alpha'; requirement = 'requirements/fi-item.md'
        currentOwners = @('DEV'); phase = 'IMPL'; lifecycle = $Lifecycle
        designDocs = @(); currentWorker = @(); remark = ''
    }
    if ($CtoDesign) {
        $task.designDocs = @([ordered]@{ path = 'design/fi-cto.md'; status = 'ready' })
        Write-Utf8NoBom (Join-Path $archivePath 'design/fi-cto.md') $CtoDesign
    }
    Write-Utf8NoBom (Join-Path $archivePath 'requirements/overview.md') ((($overview -join "`n")) + "`n")
    Write-Utf8NoBom (Join-Path $archivePath 'requirements/fi-item.md') ((($requirement -join "`n")) + "`n")
    $taskJson = [ordered]@{ archive = $Name; generatedAt = '2026-11-01T00:00:00'; version = 1; tasks = @(@($task) + @($ExtraTasks)) }
    Write-Utf8NoBom (Join-Path $archivePath 'task.json') ((($taskJson | ConvertTo-Json -Depth 8)) + "`n")
    return $archivePath
}

# tasks.md numbering is a position projection that openspec validate --strict
# checks directly: the leading number must name the section's own index, items
# must run 1..n in id order inside a section, and no number may repeat.
function Get-TaskNumberingReport {
    param([string]$Markdown)
    $sectionNumber = 0
    $sectionItems = 0
    $seen = @()
    $mismatches = @()
    $gaps = @()
    foreach ($line in @($Markdown -split "`r?`n")) {
        if ($line -match '^## (\d+)\. ') { $sectionNumber = [int]$Matches[1]; $sectionItems = 0; continue }
        if ($line -notmatch '^- \[[ x]\] (\d+)\.(\d+) ') { continue }
        $groupNumber = [int]$Matches[1]
        $itemNumber = [int]$Matches[2]
        $sectionItems++
        $seen += ($Matches[1] + "." + $Matches[2])
        if ($groupNumber -ne $sectionNumber) { $mismatches += ($groupNumber.ToString() + "." + $itemNumber.ToString() + " under group " + $sectionNumber.ToString()) }
        if ($itemNumber -ne $sectionItems) { $gaps += ($groupNumber.ToString() + "." + $itemNumber.ToString() + " expected " + $sectionNumber.ToString() + "." + $sectionItems.ToString()) }
    }
    $duplicates = @($seen | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    return @{ count = $seen.Count; mismatches = @($mismatches); gaps = @($gaps); duplicates = @($duplicates) }
}

# Child-process harness: the CLI exits the process on every outcome, so it must
# run out-of-process. Project root and cwd are injected the same way the QA
# contract does it (no dependency on the caller's location).
function Invoke-SyncProcess {
    param([string]$Project, [string[]]$Argv, [string]$Answer, [switch]$NoCli, [hashtable]$Stub, [switch]$UseCmd)
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $script:Work ("out-$tag.txt")
    $errFile = Join-Path $script:Work ("err-$tag.txt")
    $savedRoot = $env:RDD_PROJECT_ROOT
    $savedPath = $env:PATH
    $savedCwd = (Get-Location).ProviderPath
    $env:RDD_PROJECT_ROOT = $Project
    $env:PATH = if ($NoCli) { $script:NoCliPath } else { $script:FullPath }
    if ($Stub.ContainsKey('dir')) { $env:PATH = $Stub.dir + ';' + $env:PATH }
    [System.Environment]::SetEnvironmentVariable('FAKE_OPENSPEC_LOG', [string]$Stub.log, 'Process')
    [System.Environment]::SetEnvironmentVariable('FAKE_OPENSPEC_STDERR', [string]$Stub.stderr, 'Process')
    Set-Location -LiteralPath $Project
    $savedPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $inputFile = $null
        if ($PSBoundParameters.ContainsKey('Answer') -and $null -ne $Answer) {
            $inputFile = Join-Path $script:Work ("in-$tag.txt")
            Write-Utf8NoBom $inputFile ($Answer + "`n")
        }
        if ($UseCmd) { $runnerArgs = $Argv } else { $runnerArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Entry) + $Argv }
        $command = if ($UseCmd) { $script:CmdEntry } else { 'powershell' }
        if ($null -ne $inputFile) {
            Get-Content -LiteralPath $inputFile -Raw -Encoding UTF8 | & $command @runnerArgs 1> $outFile 2> $errFile
        } else {
            & $command @runnerArgs 1> $outFile 2> $errFile
        }
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedPreference
        Set-Location -LiteralPath $savedCwd
        $env:RDD_PROJECT_ROOT = $savedRoot
        $env:PATH = $savedPath
        foreach ($name in @('FAKE_OPENSPEC_LOG', 'FAKE_OPENSPEC_STDERR')) {
            [System.Environment]::SetEnvironmentVariable($name, $null, 'Process')
        }
    }
    return @{ exit = $exitCode; stdout = (Read-AnyText $outFile); raw = ((Read-AnyText $outFile) + "`n" + (Read-AnyText $errFile)) }
}

function Invoke-Sync {
    param(
        [Parameter(Mandatory)][string]$SyncCommand,
        [Parameter(Mandatory)][string]$Project,
        [string]$ArchivePath = '',
        [string[]]$Extra = @(),
        [string]$Answer = '',
        [switch]$NoCli,
        [hashtable]$Stub = @{},
        [switch]$UseCmd
    )
    $argv = @('-Command', $SyncCommand)
    if ($ArchivePath) { $argv += @('-Archive', $ArchivePath) }
    $argv += $Extra
    $runParameters = @{ Project = $Project; Argv = $argv; NoCli = $NoCli; Stub = $Stub; UseCmd = $UseCmd }
    if ($PSBoundParameters.ContainsKey('Answer')) { $runParameters['Answer'] = $Answer }
    $run = Invoke-SyncProcess @runParameters
    $json = $null
    try { $json = ([string]$run.stdout).Trim().TrimStart([char]0xFEFF).Trim() | ConvertFrom-Json } catch { }
    $run.json = $json
    return $run
}

function Get-ErrorCode {
    param($Result)
    if ($null -eq $Result.json) { return '' }
    if ($null -eq $Result.json.error) { return '' }
    return [string]$Result.json.error.code
}

New-Item -ItemType Directory -Path $script:Work -Force | Out-Null

try {
    # ===== S1: entry shape (.ps1 BOM / .cmd forwarder / AST parse) =====
    $entryBytes = [System.IO.File]::ReadAllBytes($script:Entry)
    Assert-True ($entryBytes[0] -eq 0xEF -and $entryBytes[1] -eq 0xBB -and $entryBytes[2] -eq 0xBF) `
        'S1.1 entry openspec-sync.ps1 carries UTF-8 BOM' ('{0:X2} {1:X2} {2:X2}' -f $entryBytes[0], $entryBytes[1], $entryBytes[2])
    Assert-True (Test-Path -LiteralPath $script:CmdEntry) 'S1.2 thin .cmd entry present' $script:CmdEntry
    $cmdText = Read-AnyText $script:CmdEntry
    Assert-True ($cmdText -match '-File.*openspec-sync\.ps1') 'S1.3 .cmd forwards to the .ps1 via powershell -File' $cmdText
    $parseTokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($script:Entry, [ref]$parseTokens, [ref]$parseErrors)
    Assert-True ($parseErrors.Count -eq 0) 'S1.4 entry parses with zero AST errors' (($parseErrors | ForEach-Object { $_.Message }) -join ' | ')
    $coupled = @()
    foreach ($core in @('rdd-flow.ps1', 'delivery-bridge.ps1', 'start-role.ps1')) {
        if ((Read-AnyText (Join-Path $script:ScriptsDir $core)) -match '(?i)openspec') { $coupled += $core }
    }
    Assert-True ($coupled.Count -eq 0) 'S1.5 core router scripts stay openspec-free' ($coupled -join ',')

    # ===== S2: disabled project = zero writes =====
    $disabledProject = New-TestProject 's2-disabled' -WithOpenspec
    $disabledArchive = New-TestArchive $disabledProject
    $beforeHash = Get-TreeHash $disabledProject
    $result = Invoke-Sync -SyncCommand 'stage' -Project $disabledProject -ArchivePath $disabledArchive
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'SYNC_DISABLED') 'S2.1 stage refuses when the project is not enabled' $result.raw
    Assert-True ((Get-TreeHash $disabledProject) -eq $beforeHash) 'S2.2 refused stage writes nothing' ''

    # ===== S3: enable / disable switch and .rdd/ localization =====
    $noRootProject = New-TestProject 's3-noroot'
    $result = Invoke-Sync -SyncCommand 'enable' -Project $noRootProject
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'OPENSPEC_ROOT_MISSING') 'S3.1 enable refuses without an openspec/ root' $result.raw
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $noRootProject '.rdd/openspec/config.json'))) 'S3.2 refused enable writes no config' ''
    $switchProject = New-TestProject 's3-switch' -WithOpenspec
    $gitignorePath = Join-Path $switchProject '.rdd/.gitignore'
    Write-Utf8NoBom $gitignorePath ("user-rule-keep-me`n")
    $result = Invoke-Sync -SyncCommand 'enable' -Project $switchProject -Extra @('-PublishConfirm:$false')
    Assert-True ($result.exit -eq 0) 'S3.3 enable succeeds with openspec/ present' $result.raw
    $configPath = Join-Path $switchProject '.rdd/openspec/config.json'
    $config = (Read-AnyText $configPath) | ConvertFrom-Json
    Assert-True ([bool]$config.enabled -and ([bool]$config.publishConfirm -eq $false)) 'S3.4 config records enabled + publishConfirm=false' (Read-AnyText $configPath)
    Assert-True ([string]$config.schema -eq 'rdd-openspec/1' -and [string]$config.capabilityNaming -eq 'requirement-file' -and [string]$config.overwritePolicy -eq 'skip') 'S3.5 config carries schema + naming + overwrite defaults' (Read-AnyText $configPath)
    $gitignoreText = Read-AnyText $gitignorePath
    Assert-True ($gitignoreText.Contains('user-rule-keep-me') -and $gitignoreText.Contains('# >>> coderdd openspec-sync >>>')) 'S3.6 enable keeps user rules and adds the managed block' $gitignoreText
    $result = Invoke-Sync -SyncCommand 'enable' -Project $switchProject
    $blockCount = ([regex]::Matches((Read-AnyText $gitignorePath), [regex]::Escape('# >>> coderdd openspec-sync >>>'))).Count
    Assert-True ($result.exit -eq 0 -and $blockCount -eq 1) 'S3.7 enable re-run is idempotent (one managed block)' ("count=$blockCount")
    $result = Invoke-Sync -SyncCommand 'disable' -Project $switchProject
    $config = (Read-AnyText $configPath) | ConvertFrom-Json
    Assert-True ($result.exit -eq 0 -and -not [bool]$config.enabled) 'S3.8 disable writes enabled=false' $result.raw
    $gitignoreText = Read-AnyText $gitignorePath
    Assert-True ($gitignoreText.Contains('user-rule-keep-me') -and -not $gitignoreText.Contains('openspec-sync')) 'S3.9 disable removes only the managed block' $gitignoreText

    # ===== S4: stage mapping skeleton + re-run protection =====
    $stageProject = New-TestProject 's4-stage' -WithOpenspec -Enabled
    $stageArchive = New-TestArchive $stageProject -Name '2026-11-02-stage-fixture' -CtoDesign '# FI-CTO-DESIGN-MARKER'
    $stageRoot = Join-Path $stageArchive 'openspec'
    $beforeFiles = Get-TreeFiles $stageProject
    $result = Invoke-Sync -SyncCommand 'stage' -Project $stageProject -ArchivePath $stageArchive
    Assert-True ($result.exit -eq 0) 'S4.1 stage succeeds on a well-formed archive' $result.raw
    $proposal = Read-AnyText (Join-Path $stageRoot 'proposal.md')
    Assert-True ($proposal.Contains('FI-LAYER-BACKGROUND-MARKER') -and $proposal.Contains('## Why') -and $proposal.Contains('## What Changes') -and $proposal.Contains('FI-LAYER-CONSTRAINT-MARKER')) 'S4.2 proposal carries Why / What Changes / Constraints' $proposal
    $tasksText = Read-AnyText (Join-Path $stageRoot 'tasks.md')
    Assert-True ($tasksText -match '- \[x\][^\r\n]*Fixture task alpha[^\r\n]*owner: DEV') 'S4.3 tasks.md checkbox follows lifecycle=completed' $tasksText
    Assert-True ($tasksText -match '(?m)^## 1\. IMPL') 'S4.4 tasks.md groups by phase in fixed order' $tasksText
    $specPath = Join-Path $stageRoot 'specs/fi-item/spec.md'
    $specText = Read-AnyText $specPath
    Assert-True ($specText.Contains('## ADDED Requirements') -and $specText.Contains('SHALL') -and (([regex]::Matches($specText, '#### Scenario:')).Count -eq 2)) 'S4.5 spec skeleton has ADDED + SHALL + one Scenario per acceptance item' $specText
    Assert-True ((Read-AnyText (Join-Path $stageRoot 'design.md')).Contains('FI-CTO-DESIGN-MARKER')) 'S4.6 ready CTO design is merged into design.md' ''
    $added = @((Get-TreeFiles $stageProject) | Where-Object { $beforeFiles -notcontains $_ })
    $outside = @($added | Where-Object { $_ -notmatch '^\.rdd/' -and $_ -notmatch '^openspec/' })
    $outsideStaging = @($added | Where-Object { $_ -match '^\.rdd/' -and $_ -notlike '.rdd/changes/archive/2026-11-02-stage-fixture/openspec/*' -and $_ -notlike '.rdd/openspec/*' })
    Assert-True ($outside.Count -eq 0 -and $outsideStaging.Count -eq 0) 'S4.7 stage writes only inside the archive staging area' (($outside + $outsideStaging) -join ',')
    Write-Utf8NoBom $specPath ((Read-AnyText $specPath) + "`nENGINE-HAND-EDIT-MARKER`n")
    $result = Invoke-Sync -SyncCommand 'stage' -Project $stageProject -ArchivePath $stageArchive
    Assert-True ($result.exit -eq 0 -and (Read-AnyText $specPath).Contains('ENGINE-HAND-EDIT-MARKER')) 'S4.8 stage re-run protects a hand-edited spec' $result.raw
    Assert-True ($result.raw -match 'fi-item') 'S4.9 re-run names the skipped capability' $result.raw
    $result = Invoke-Sync -SyncCommand 'stage' -Project $stageProject -ArchivePath $stageArchive -Extra @('-RefreshSpecs')
    Assert-True ($result.exit -eq 0 -and -not (Read-AnyText $specPath).Contains('ENGINE-HAND-EDIT-MARKER')) 'S4.10 -RefreshSpecs regenerates the spec' $result.raw
    Assert-True ($result.raw -match '(?i)warning') 'S4.11 -RefreshSpecs warns before losing edits' $result.raw

    # ===== S5: publish plan / pure copy / CLI argv =====
    $publishProject = New-TestProject 's5-publish' -WithOpenspec -Enabled
    $publishArchive = New-TestArchive $publishProject -Name '2026-11-03-publish-fixture'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $publishProject -ArchivePath $publishArchive
    $beforeHash = Get-TreeHash $publishProject
    $stub = New-StubCli 's5-stub'
    $result = Invoke-Sync -SyncCommand 'publish' -Project $publishProject -ArchivePath $publishArchive -Extra @('-DryRun') -Stub $stub
    Assert-True ($result.exit -eq 0 -and (Get-TreeHash $publishProject) -eq $beforeHash) 'S5.1 publish -DryRun is zero-write' $result.raw
    Assert-True ($result.raw -match 'proposal\.md' -and $result.raw -match 'create') 'S5.2 -DryRun plan lists files with actions' $result.raw
    $result = Invoke-Sync -SyncCommand 'publish' -Project $publishProject -ArchivePath $publishArchive -Stub $stub
    Assert-True ($result.exit -eq 0) 'S5.3 publish succeeds' $result.raw
    $publishedDir = Join-Path $publishProject 'openspec/changes/publish-fixture'
    $missing = @((Get-TreeFiles (Join-Path $publishArchive 'openspec')) | Where-Object { -not (Test-Path -LiteralPath (Join-Path $publishedDir $_)) })
    Assert-True ($missing.Count -eq 0) 'S5.4 every staged file reaches openspec/changes/<short name>/' ($missing -join ',')
    $stagedHash = (Get-FileHash -LiteralPath (Join-Path $publishArchive 'openspec/tasks.md') -Algorithm SHA256).Hash
    $publishedHash = (Get-FileHash -LiteralPath (Join-Path $publishedDir 'tasks.md') -Algorithm SHA256).Hash
    Assert-True ($stagedHash -eq $publishedHash) 'S5.5 published copy is byte-identical to staging' ''
    $calls = Get-CliCalls $stub
    Assert-True (@($calls | Where-Object { $_ -match '(?i)^validate publish-fixture --strict$' }).Count -ge 1) 'S5.6 validate argv is exactly "validate <name> --strict"' ($calls -join ' / ')
    $failingProject = New-TestProject 's5-failing' -WithOpenspec -Enabled
    $failingArchive = New-TestArchive $failingProject -Name '2026-11-09-failing-fixture'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $failingProject -ArchivePath $failingArchive
    $failingStub = New-StubCli 's5-failing-stub' -ExitCode 1 -StderrText 'strict validate failed: scenario missing'
    $result = Invoke-Sync -SyncCommand 'publish' -Project $failingProject -ArchivePath $failingArchive -Stub $failingStub
    Assert-True ($result.exit -ne 0 -and (Get-ErrorCode $result) -eq 'VALIDATE_FAILED' -and $result.raw -match 'scenario missing') 'S5.7 a failing validate fails publish and echoes the output' $result.raw
    $noCliProject = New-TestProject 's5-nocli' -WithOpenspec -Enabled
    $noCliArchive = New-TestArchive $noCliProject -Name '2026-11-04-nocli-fixture'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $noCliProject -ArchivePath $noCliArchive
    $result = Invoke-Sync -SyncCommand 'publish' -Project $noCliProject -ArchivePath $noCliArchive -NoCli
    Assert-True ($result.exit -eq 0 -and $result.raw -match '(?i)skipped') 'S5.8 CLI absent still publishes and says validate/archive were skipped' $result.raw
    Assert-True (Test-Path -LiteralPath (Join-Path $noCliProject 'openspec/changes/nocli-fixture/proposal.md')) 'S5.9 CLI absent still writes all files' ''

    # ===== S6: sync-tasks projection =====
    $syncProject = New-TestProject 's6-sync' -WithOpenspec -Enabled
    $syncArchive = New-TestArchive $syncProject -Name '2026-11-05-sync-fixture' -Lifecycle 'active'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $syncProject -ArchivePath $syncArchive
    $syncStub = New-StubCli 's6-stub'
    $null = Invoke-Sync -SyncCommand 'publish' -Project $syncProject -ArchivePath $syncArchive -Stub $syncStub
    $stagedTasks = Join-Path $syncArchive 'openspec/tasks.md'
    Assert-True ((Read-AnyText $stagedTasks) -match '- \[ \][^\r\n]*Fixture task alpha') 'S6.1 active task starts unchecked' (Read-AnyText $stagedTasks)
    $taskPath = Join-Path $syncArchive 'task.json'
    $taskJson = (Read-AnyText $taskPath) | ConvertFrom-Json
    $taskJson.tasks[0].lifecycle = 'completed'
    Write-Utf8NoBom $taskPath ((($taskJson | ConvertTo-Json -Depth 8)) + "`n")
    $result = Invoke-Sync -SyncCommand 'sync-tasks' -Project $syncProject -ArchivePath $syncArchive
    Assert-True ($result.exit -eq 0 -and (Read-AnyText $stagedTasks) -match '- \[x\][^\r\n]*Fixture task alpha') 'S6.2 sync-tasks checks the completed task in staging' $result.raw
    Assert-True ((Read-AnyText (Join-Path $syncProject 'openspec/changes/sync-fixture/tasks.md')) -match '- \[x\][^\r\n]*Fixture task alpha') 'S6.3 sync-tasks updates the published copy too' ''
    $firstHash = (Get-FileHash -LiteralPath $stagedTasks -Algorithm SHA256).Hash
    $null = Invoke-Sync -SyncCommand 'sync-tasks' -Project $syncProject -ArchivePath $syncArchive
    Assert-True ($firstHash -eq (Get-FileHash -LiteralPath $stagedTasks -Algorithm SHA256).Hash) 'S6.4 sync-tasks is idempotent (no timestamps)' ''
    $stagingOnly = New-TestProject 's6-staging-only' -WithOpenspec -Enabled
    $stagingOnlyArchive = New-TestArchive $stagingOnly -Name '2026-11-06-staging-only'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $stagingOnly -ArchivePath $stagingOnlyArchive
    $result = Invoke-Sync -SyncCommand 'sync-tasks' -Project $stagingOnly -ArchivePath $stagingOnlyArchive
    Assert-True ($result.exit -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $stagingOnly 'openspec/changes/staging-only'))) 'S6.5 sync-tasks never creates a missing published copy' $result.raw

    # ===== S7: archive gates =====
    $gateProject = New-TestProject 's7-gates' -WithOpenspec -Enabled
    $gateArchive = New-TestArchive $gateProject -Name '2026-11-07-gate-fixture' -Lifecycle 'active'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $gateProject -ArchivePath $gateArchive
    $gateStub = New-StubCli 's7-stub'
    $null = Invoke-Sync -SyncCommand 'publish' -Project $gateProject -ArchivePath $gateArchive -Stub $gateStub
    $result = Invoke-Sync -SyncCommand 'archive' -Project $gateProject -ArchivePath $gateArchive -Answer 'y' -Stub $gateStub
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'TASKS_INCOMPLETE') 'S7.1 archive refuses while a task is not completed' $result.raw
    Assert-True (@((Get-CliCalls $gateStub) | Where-Object { $_ -match '(?i)^archive' }).Count -eq 0) 'S7.2 refused archive never calls the CLI archive verb' ((Get-CliCalls $gateStub) -join ' / ')
    $taskPath = Join-Path $gateArchive 'task.json'
    $taskJson = (Read-AnyText $taskPath) | ConvertFrom-Json
    $taskJson.tasks[0].lifecycle = 'completed'
    Write-Utf8NoBom $taskPath ((($taskJson | ConvertTo-Json -Depth 8)) + "`n")
    $result = Invoke-Sync -SyncCommand 'archive' -Project $gateProject -ArchivePath $gateArchive -Answer 'n' -Stub $gateStub
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'CONFIRM_REQUIRED') 'S7.3 archive confirmation cannot be answered "n"' $result.raw
    Assert-True (@((Get-CliCalls $gateStub) | Where-Object { $_ -match '(?i)^archive' }).Count -eq 0) 'S7.4 a refused confirmation never archives' ((Get-CliCalls $gateStub) -join ' / ')
    $noCliProject = New-TestProject 's7-nocli' -WithOpenspec -Enabled
    $noCliArchive = New-TestArchive $noCliProject -Name '2026-11-08-nocli-gate'
    $null = Invoke-Sync -SyncCommand 'stage' -Project $noCliProject -ArchivePath $noCliArchive
    $null = Invoke-Sync -SyncCommand 'publish' -Project $noCliProject -ArchivePath $noCliArchive -NoCli
    $result = Invoke-Sync -SyncCommand 'archive' -Project $noCliProject -ArchivePath $noCliArchive -Answer 'y' -NoCli
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'CLI_MISSING' -and $result.raw -match 'SkipValidate') 'S7.5 CLI absent needs an explicit -SkipValidate' $result.raw
    $result = Invoke-Sync -SyncCommand 'archive' -Project $noCliProject -ArchivePath $noCliArchive -Answer 'y' -NoCli -Extra @('-SkipValidate')
    Assert-True ($result.exit -eq 0 -and $result.raw -match '(?i)skip') 'S7.6 CLI absent + -SkipValidate + y degrades to a skip notice' $result.raw
    $archiveStub = New-StubCli 's7-archive-stub'
    $result = Invoke-Sync -SyncCommand 'archive' -Project $gateProject -ArchivePath $gateArchive -Answer 'y' -Stub $archiveStub
    Assert-True ($result.exit -eq 0) 'S7.7 archive succeeds once every gate passes' $result.raw
    Assert-True (@((Get-CliCalls $archiveStub) | Where-Object { $_ -match '(?i)^archive gate-fixture -y$' }).Count -ge 1) 'S7.8 archive argv is exactly "archive <name> -y"' ((Get-CliCalls $archiveStub) -join ' / ')

    # ===== S8: .cmd entry round-trip + command validation =====
    $cmdProject = New-TestProject 's8-cmd' -WithOpenspec -Enabled
    $result = Invoke-Sync -SyncCommand 'bogus' -Project $cmdProject -UseCmd
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'INVALID_COMMAND') 'S8.1 .cmd entry forwards argv and the JSON envelope' $result.raw
    $result = Invoke-Sync -SyncCommand 'stage' -Project $cmdProject
    Assert-True ($result.exit -eq 1 -and (Get-ErrorCode $result) -eq 'MISSING_ARCHIVE') 'S8.2 archive-bound commands require -Archive' $result.raw

    # ===== S9: tasks.md numbering is a position projection (F1 / CTO D16) =====
    # task.ids are deliberately out of document order and spread over phase and
    # owner-key groups: the leading number must follow the POSITION, not task.id.
    $numberProject = New-TestProject 's9-numbering' -WithOpenspec -Enabled
    $numberTasks = @(
        [ordered]@{ id = 7; title = 'Verify beta'; requirement = 'requirements/fi-item.md'; currentOwners = @('QA'); phase = 'VERIFY'; lifecycle = 'completed'; designDocs = @(); currentWorker = @(); remark = '' },
        [ordered]@{ id = 3; title = 'Impl beta'; requirement = 'requirements/fi-item.md'; currentOwners = @('DEV'); phase = 'IMPL'; lifecycle = 'active'; designDocs = @(); currentWorker = @(); remark = '' },
        [ordered]@{ id = 5; title = 'Impl gamma'; requirement = 'requirements/fi-item.md'; currentOwners = @('DEV'); phase = 'IMPL'; lifecycle = 'completed'; designDocs = @(); currentWorker = @(); remark = '' },
        [ordered]@{ id = 9; title = 'Owner section delta'; requirement = 'requirements/fi-item.md'; currentOwners = @('CTO'); phase = $null; lifecycle = 'completed'; designDocs = @(); currentWorker = @(); remark = '' }
    )
    $numberArchive = New-TestArchive $numberProject -Name '2026-11-10-numbering-fixture' -Lifecycle 'active' -ExtraTasks $numberTasks
    $result = Invoke-Sync -SyncCommand 'stage' -Project $numberProject -ArchivePath $numberArchive
    $numbering = Get-TaskNumberingReport (Read-AnyText (Join-Path $numberArchive 'openspec/tasks.md'))
    Assert-True ($result.exit -eq 0 -and $numbering.count -eq 5 -and $numbering.mismatches.Count -eq 0) 'S9.1 leading number equals the section (group) index' (($numbering.mismatches -join '; ') + ' count=' + $numbering.count)
    Assert-True ($numbering.gaps.Count -eq 0) 'S9.2 item numbers run 1..n in task.id order inside every section' ($numbering.gaps -join '; ')
    Assert-True ($numbering.duplicates.Count -eq 0) 'S9.3 every task number is unique across the whole file' ($numbering.duplicates -join '; ')

    # ===== summary =====
    $failed = @($script:Results | Where-Object { -not $_.ok })
    Write-Output ''
    Write-Output ("total: {0}  failed: {1}" -f $script:Results.Count, $failed.Count)
    if ($failed.Count -gt 0) { exit 1 }
    exit 0
}
finally {
    foreach ($name in @('RDD_PROJECT_ROOT', 'FAKE_OPENSPEC_LOG', 'FAKE_OPENSPEC_STDERR')) {
        Remove-Item ("Env:\" + $name) -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $script:Work) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}