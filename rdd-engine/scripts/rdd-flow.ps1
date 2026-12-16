[CmdletBinding()]
param(
    [ValidateSet("handoff", "validate", "next", "start", "show", "claim", "init", "add-task", "set-route", "add-design", "reject", "complete", "reopen", "deprecate", "check", "migrate", "reentry", "version")]
    [string]$Command = "handoff",

    [ValidateSet("PM", "CTO", "UX", "DEV", "QA")]
    [string]$Role = "DEV",

    [string]$Archive,

    [int]$TaskIndex = -1,
    [int]$TaskId = -1,

    [string]$Tasks,
    [string]$TasksFile,
    [string]$Title,
    [string]$Requirement,
    [string]$CurrentOwners,
    [string]$Remark,
    [string]$To,
    [string]$From,
    [string]$Phase,                 # REQ/DESIGN/IMPL/VERIFY (set-route phase switch/rollback target)
    [string]$QualityScanFile,       # set-route role handoff gate (dev-quality-prescan-gate):
                                    # quality_scan credential JSON, required when DEV
                                    # exits currentOwners (chain handoff scenario)
    [string]$BridgeRun,             # add-task bridge-run gate (planner-midrun-derive):
                                    # the delivery-bridge run id under whose authority this
                                    # add-task executes (controlled registration); REQUIRED
                                    # when the archive has an active (non-concluded) bridge run
    [Alias("Path")]
    [string]$DesignPath,
    [string]$Reason,

    [int]$RaiseTo = -1,             # reentry cap management (single-point-session-reuse):
                                    # task-level reentryMax raise target. Raise-only (must be
                                    # strictly greater than the current effective max) and
                                    # requires -UserVerdict; the adjudication lands in the
                                    # archive's decisions.jsonl
    [string]$UserVerdict = "",      # reentry adjudication verdict text (REQUIRED for any
                                    # reentry mutation -- raise/exempt; decider=user in the
                                    # ledger, R8: 裁决入决策账本)
    [switch]$Exempt,                # reentry one-shot exemption (single-point-session-reuse):
                                    # grants exactly one more reentry (reentryMax := max role
                                    # reentries + 1); same -UserVerdict + ledger contract as
                                    # -RaiseTo; mutually exclusive with it

    [switch]$Force,

    [ValidateSet("json", "markdown")]
    [string]$Format = "json",

    [string]$OutFile
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
# 项目根走 Resolve-RepoRoot 五级定位链（git 可选，协议见 engine-location.md）。
# version 命令不触碰 repoRoot，任意目录（含非 git）运行均不阻断（回归锚点）。
# Resolve-RepoRoot - project-root location chain (git-optional; protocol source:
# rdd-engine/references/engine-location.md, "Project-root location chain"). Fixed order:
#   1. $env:RDD_PROJECT_ROOT          explicit override; invalid path -> fail-loud
#   2. git rev-parse --show-toplevel  most accurate: worktree / submodule / GIT_DIR
#   3. nearest .git ancestor          filesystem twin of (2) when git is missing or
#                                     refuses the repo (dubious ownership)
#   4. nearest .rdd/install.json ancestor  anchors non-git projects back onto their
#                                     coderdd-init root when run from a subdirectory
#   5. cwd                            final fallback - same rule as the dsh plugin's
#                                     findRepoRoot (one mental model across the ecosystem)
# (2)+(3) keep every existing git project byte-identical (regression anchor);
# (4)+(5) only rescue trees where git says "not a repository".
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
$repoRoot = Resolve-RepoRoot

# --- single-point session-reuse shared library (single-point-session-reuse) ---
# lib/session-reuse.ps1: anchor sidecar CRUD / liveness probe mirror / reentry
# quota gate (default 3 + four exits + raise-only) / decision-ledger append.
# Fail-soft load: a missing library disables ONLY the reuse features (reject
# dsh delivery skips with a notice; the reentry command fails loud with
# REUSE_LIB_MISSING); every existing path, byte for byte, is untouched.
$script:SessionReuseLibLoaded = $false
$sessionReuseLibPath = Join-Path $PSScriptRoot "lib\session-reuse.ps1"
if (Test-Path -LiteralPath $sessionReuseLibPath -PathType Leaf) {
    . $sessionReuseLibPath
    $script:SessionReuseLibLoaded = $true
}

# --- session-group-root shared library (dsh 侧栏需求根登记) -------------------
# lib/lineage.ps1: 需求根注册表（archive -> 创建该归档的 PM 会话）。本脚本是
# **唯一写方**——Invoke-Init 在 task.json 落盘后登记（写时归属）；start-role
# 只读。Fail-soft load：库缺失只跳过登记（交接侧按「未分组」如实报告）。
$script:LineageLibLoaded = $false
$lineageLibPath = Join-Path $PSScriptRoot "lib\lineage.ps1"
if (Test-Path -LiteralPath $lineageLibPath -PathType Leaf) {
    . $lineageLibPath
    $script:LineageLibLoaded = $true
}

# === Phase routing model (references/phase-model.md — single authority) ===
# A task's route advances through ordered phases; roles inside a phase are a
# whitelist (parallel). Hard invariant: currentOwners ⊆ PhaseRoles[phase].
# ⚠ synced with delivery-bridge.ps1's same-name constants — changes go to BOTH.
$script:PhaseRoles = @{
    "REQ"    = @("PM")
    "DESIGN" = @("CTO", "UX", "QA")   # QA = test-case design (test-first)
    "IMPL"   = @("DEV")
    "VERIFY" = @("QA")                # QA = acceptance execution
}
$script:PhaseNext = @{ "REQ" = "DESIGN"; "DESIGN" = "IMPL"; "IMPL" = "VERIFY"; "VERIFY" = $null }
$script:PhaseOrder = @("REQ", "DESIGN", "IMPL", "VERIFY")

function Test-PhaseName {
    param([string]$Name)
    return ($script:PhaseOrder -contains $Name)
}

# Write-time phase initialization (init/add-task/reject/reopen): the LAST phase
# (REQ→…→VERIFY) whose whitelist covers every owner. Single-owner sets map to
# their canonical phase — ["QA"] -> VERIFY (a standalone QA task is acceptance
# execution, per the phase-model acceptance list); phase-pure multi-role sets
# are unique. "" when the set spans phases (cross-phase junk: callers reject it
# or conservatively degrade phase to null — never silently guess).
function Get-PhaseFromOwners {
    param($Owners)
    $list = @()
    foreach ($o in @($Owners)) {
        if ($null -ne $o -and -not [string]::IsNullOrWhiteSpace([string]$o)) { $list += [string]$o }
    }
    # Empty owner set is rejected outright: it is "covered" by every phase whitelist,
    # which used to silently mint phase=VERIFY for garbage input (the empty-set hole).
    if ($list.Count -eq 0) {
        Write-ErrorResult "PHASE_OWNER_MISMATCH" "cannot derive a phase from an empty owner set (the empty set would cover every phase whitelist)" 1
    }
    $hit = @()
    foreach ($p in $script:PhaseOrder) {
        $roles = @($script:PhaseRoles[$p])
        $isCovered = $true
        foreach ($o in $list) { if ($roles -notcontains $o) { $isCovered = $false; break } }
        if ($isCovered) { $hit += $p }
    }
    if ($hit.Count -eq 0) { return "" }
    return $hit[-1]
}

# Normalize a stored phase field to a real value or $null — absent key and
# empty string both mean "no phase" (legacy archives simply lack it).
function Get-PhaseOrNull {
    param($Phase)
    if ($null -ne $Phase -and ([string]$Phase) -ne "") { return [string]$Phase }
    return $null
}

# Explicit -Phase validation shared by add-task / set-route: enum check first,
# then the whitelist constraint (every owner must sit inside PhaseRoles[-Phase]).
# $Flag names the CLI parameter in the mismatch message ("To"/"CurrentOwners")
# and $Note appends caller-specific context, so historical messages stay verbatim.
function Test-ExplicitPhase {
    param([array]$Owners, [string]$Phase, [string]$Flag, [string]$Note = "")
    if (-not (Test-PhaseName $Phase)) {
        Write-ErrorResult "PHASE_INVALID" "-Phase '$Phase' not in $($script:PhaseOrder -join '/')" 1
    }
    $roles = @($script:PhaseRoles[$Phase])
    foreach ($o in $Owners) {
        if ($roles -notcontains $o) {
            Write-ErrorResult "PHASE_OWNER_MISMATCH" "-$Flag [$($Owners -join '+')] not ⊆ PhaseRoles[$Phase] = [$($roles -join '+')]$Note" 1
        }
    }
    return $Phase
}

# Phase-internal narrowing (set-route without -Phase): owners must stay inside
# the current phase's whitelist; leaving it is a phase switch, which has to be
# an explicit -Phase decision (the canonical next phase rides along as hint).
function Test-PhaseInternalNarrowing {
    param([array]$Owners, [string]$CurrentPhase)
    $roles = @($script:PhaseRoles[$CurrentPhase])
    foreach ($o in $Owners) {
        if ($roles -notcontains $o) {
            $nextHint = $script:PhaseNext[$CurrentPhase]
            $hintText = if ($nextHint) { " (e.g. -Phase $nextHint)" } else { "" }
            Write-ErrorResult "SET_PHASE_REQUIRED" "-To [$($Owners -join '+')] leaves phase '$CurrentPhase' (roles: [$($roles -join '+')]) — a phase switch/rollback must pass -Phase explicitly$hintText" 1
        }
    }
}

# Legacy task without a stored phase: conservative degrade — a unique covering
# candidate still keeps phase=null (no hidden inference on set-route; migrate
# is the designated filler), but cross-phase junk and ambiguous sets (QA spans
# DESIGN/VERIFY) fail loud.
function Get-LegacyRoutePhase {
    param([array]$Owners)
    $candidates = @()
    foreach ($p in $script:PhaseOrder) {
        $roles = @($script:PhaseRoles[$p])
        $isCovered = $true
        foreach ($o in $Owners) { if ($roles -notcontains $o) { $isCovered = $false; break } }
        if ($isCovered) { $candidates += $p }
    }
    if ($candidates.Count -eq 0) {
        Write-ErrorResult "PHASE_OWNER_MISMATCH" "-To [$($Owners -join '+')] spans multiple phases — whitelist model requires a single phase per task (see references/phase-model.md §3)" 1
    }
    if ($candidates.Count -gt 1) {
        Write-ErrorResult "SET_PHASE_REQUIRED" "-To [$($Owners -join '+')] is ambiguous across phases [$($candidates -join ', ')] — pass -Phase explicitly (legacy task without stored phase)" 1
    }
    return $null
}

# Write-time initialization (add-task): derive the phase from the owner set;
# spanning sets fail loud (single phase per task invariant).
function Get-InitialPhaseFromOwners {
    param([array]$Owners, [string]$Flag)
    $phase = Get-PhaseFromOwners $Owners
    if ($phase -eq "") {
        Write-ErrorResult "PHASE_OWNER_MISMATCH" "-$Flag [$($Owners -join '+')] spans multiple phases — whitelist model requires a single phase per task (see references/phase-model.md §3)" 1
    }
    return $phase
}

# init-time per-task phase resolution (Invoke-Init): explicit input phase wins
# (validated); absent -> write-time initialization (last covering phase; ["QA"]
# -> VERIFY). Cross-phase owner sets are whitelist violations -> fail loud at
# init, never silently stored. Terminal-lifecycle tasks carry phase=null by
# schema invariant.
function Get-InitialTaskPhase {
    param($Task, [array]$Owners)
    $lifecycle = if ($Task.lifecycle) { [string]$Task.lifecycle } else { "active" }
    if ($lifecycle -in @("completed", "deprecated")) { return $null }
    if ($null -ne $Task.phase -and ([string]$Task.phase) -ne "") {
        $phase = [string]$Task.phase
        if (-not (Test-PhaseName $phase)) { Write-ErrorResult "PHASE_INVALID" "task '$($Task.title)' carries phase '$phase' (expected one of: $($script:PhaseOrder -join ', '))" 1 }
        $roles = @($script:PhaseRoles[$phase])
        foreach ($o in $Owners) {
            if ($roles -notcontains $o) { Write-ErrorResult "PHASE_OWNER_MISMATCH" "task '$($Task.title)' currentOwners [$($Owners -join '+')] not ⊆ PhaseRoles[$phase] = [$($roles -join '+')]" 1 }
        }
        return $phase
    }
    $phase = Get-PhaseFromOwners $Owners
    if ($phase -eq "") { Write-ErrorResult "PHASE_OWNER_MISMATCH" "task '$($Task.title)' currentOwners [$($Owners -join '+')] spans multiple phases — whitelist model requires a single phase per task (see references/phase-model.md §3)" 1 }
    return $phase
}

# check-time phase validation (Invoke-Check, references/phase-model.md §8):
# phase=null on an ACTIVE task is the legacy conservative degrade — no issue,
# never a crash (migrate is the designated one-shot filler). Whenever a phase
# IS stored, the enum + whitelist + lifecycle invariants are enforced.
# Returns the issue strings found (empty = clean).
function Get-TaskPhaseIssues {
    param($Task, [string]$TaskLabel, [array]$ValidRoles)
    $found = @()
    $phase = Get-PhaseOrNull $Task.phase
    if ($null -eq $phase) { return @() }
    if (-not (Test-PhaseName $phase)) {
        $found += "${TaskLabel}: [PHASE_INVALID] phase '$phase' not in $($script:PhaseOrder -join '/')"
    }
    else {
        $phaseRoles = @($script:PhaseRoles[$phase])
        foreach ($o in @($Task.currentOwners)) {
            if ($ValidRoles -contains $o -and $phaseRoles -notcontains $o) {
                $found += "${TaskLabel}: [PHASE_OWNER_MISMATCH] currentOwners [$(@($Task.currentOwners) -join '+')] not ⊆ PhaseRoles[$phase] = [$($phaseRoles -join '+')]"
                break
            }
        }
    }
    if (@("completed", "deprecated") -contains [string]$Task.lifecycle) {
        $found += "${TaskLabel}: [PHASE_LIFECYCLE_CONFLICT] lifecycle='$($Task.lifecycle)' requires phase=null, got '$phase'"
    }
    return $found
}

# Write-time phase re-initialization for commands that wholesale-rewrite owners
# (reject): a task that already carries a phase re-derives it from the
# resulting owner set (phase-pure results adopt their canonical phase, e.g.
# ["QA"] -> VERIFY; spanning results degrade to null = legacy unconstrained);
# a null-phase task (pre-phase archive) STAYS null — byte-identical legacy
# chain (migrate is the one-shot filler).
function Update-PhaseFromOwners {
    param($CurrentPhase, $Owners)
    if ($null -eq $CurrentPhase) { return $null }
    $derivedPhase = Get-PhaseFromOwners $Owners
    if ($derivedPhase -ne "") { return $derivedPhase }
    return $null
}

function ConvertTo-PortableJson {
    param($Object, [int]$Depth = 6)
    return ($Object | ConvertTo-Json -Depth $Depth -Compress)
}

function Write-ErrorResult {
    param(
        [string]$Code,
        [string]$Message,
        [int]$ExitCode = 1
    )

    # Write the payload straight to STDOUT instead of the output pipeline: a caller that
    # invokes the emitting command inside an expression (@(...) capture) would swallow the
    # payload before `exit` lands. Fail-loud must stay visible at ANY call depth.
    [Console]::Out.WriteLine((ConvertTo-PortableJson @{
        success = $false
        error   = @{ code = $Code; message = $Message }
    } -Depth 3))
    exit $ExitCode
}

function Resolve-ArchivePath {
    param([string]$ArchiveArg)

    if (-not [string]::IsNullOrWhiteSpace($ArchiveArg)) {
        $candidate = $ArchiveArg
        if (-not [System.IO.Path]::IsPathRooted($candidate)) {
            $candidate = Join-Path $repoRoot $candidate
        }
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
        if ($ArchiveArg -match "\.\.\.$" -or $ArchiveArg -like "*<*>*") {
            $WarningPreference = "Continue"
            Write-Warning "Archive path '$ArchiveArg' contains placeholder, falling back to auto-discovery."
        }
        else {
            $WarningPreference = "Continue"
            Write-Warning "Archive directory not found: '$ArchiveArg', falling back to auto-discovery."
        }
    }

    $archiveRoot = Join-Path $repoRoot ".rdd/changes/archive"
    if (-not (Test-Path -LiteralPath $archiveRoot -PathType Container)) {
        Write-ErrorResult "ARCHIVE_ROOT_NOT_FOUND" "Archive root not found: .rdd/changes/archive" 2
    }

    $latest = Get-ChildItem -LiteralPath $archiveRoot -Directory |
        Sort-Object Name -Descending |
        Select-Object -First 1

    if ($null -eq $latest) {
        Write-ErrorResult "NO_ARCHIVES" "No archive directories found under .rdd/changes/archive" 2
    }

    return $latest.FullName
}

function Get-RelativePath {
    param([string]$Path)

    $fullPath = (Resolve-Path -LiteralPath $Path).Path
    $root = $repoRoot.TrimEnd("\", "/") + [System.IO.Path]::DirectorySeparatorChar
    if ($fullPath.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $fullPath.Substring($root.Length).Replace("\", "/")
    }
    return $fullPath.Replace("\", "/")
}

function Read-TextFile {
    param([string]$Path)
    return Get-Content -LiteralPath $Path -Raw -Encoding UTF8
}

function Clean-Cell {
    param([string]$Value)

    if ($null -eq $Value) {
        return ""
    }

    return ($Value -replace [regex]::Escape('`'), "" -replace '<br\s*/?>', " " -replace '\s+', " ").Trim()
}

# Markdown table parser for two consumer families: `migrate`'s one-shot task.md ->
# task.json route conversion (route rows), and the overview distilled context's
# two fixed tables (诉求清单 / 需求索引). The route read side (next/start/handoff/
# validate/claim) never parses routing rows again.
function Parse-MarkdownTable {
    param(
        [string[]]$Lines,
        [string]$RequiredHeader
    )

    $headerIndex = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match "^\s*\|" -and $Lines[$i].Contains($RequiredHeader)) {
            $headerIndex = $i
            break
        }
    }

    if ($headerIndex -lt 0 -or $headerIndex + 1 -ge $Lines.Count) {
        return @()
    }

    $headers = $Lines[$headerIndex].Trim().Trim("|").Split("|") | ForEach-Object { Clean-Cell $_ }
    $rows = @()

    for ($i = $headerIndex + 2; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]
        if ($line -notmatch "^\s*\|") {
            break
        }

        $cells = $line.Trim().Trim("|").Split("|") | ForEach-Object { Clean-Cell $_ }
        if ($cells.Count -lt $headers.Count) {
            continue
        }

        $row = [ordered]@{}
        for ($j = 0; $j -lt $headers.Count; $j++) {
            $row[$headers[$j]] = $cells[$j]
        }
        $rows += [pscustomobject]$row
    }

    return $rows
}

function Get-DocField {
    param(
        [string]$Content,
        [string]$Name
    )

    $escaped = [regex]::Escape($Name)
    $patterns = @(
        ('(?m)^\s*-\s*\*\*' + $escaped + '\*\*[：:]\s*(.+?)\s*$'),
        ('(?m)^\s*\*\*' + $escaped + '\*\*[：:]\s*(.+?)\s*$')
    )

    foreach ($pattern in $patterns) {
        $match = [regex]::Match($Content, $pattern)
        if ($match.Success) {
            return (Clean-Cell $match.Groups[1].Value)
        }
    }

    return $null
}

function Get-FirstHeading {
    param([string]$Content)

    $match = [regex]::Match($Content, '(?m)^#\s+(.+?)\s*$')
    if ($match.Success) {
        return (Clean-Cell $match.Groups[1].Value)
    }
    return $null
}

function Get-FlowControl {
    param([string]$Content)

    # Doc-side routing fields (当前责任人) are NOT parsed — task.json is the single
    # routing source. Only the doc lifecycle status and pending-rejection marker are
    # read here (both still gate handoff eligibility).
    $docStatus = Get-DocField -Content $Content -Name "文档状态"
    $frontStatus = $null
    $frontMatch = [regex]::Match($Content, '(?m)^status:\s*(.+?)\s*$')
    if ($frontMatch.Success) {
        $frontStatus = Clean-Cell $frontMatch.Groups[1].Value
    }

    $status = $null
    if ($docStatus) {
        $status = $docStatus
    }
    elseif ($frontStatus) {
        $status = $frontStatus
    }

    $hasPendingRejection = $Content -match "待回应|待裁决"

    return @{
        status = $status
        hasPendingRejection = $hasPendingRejection
    }
}

function Get-Section {
    param(
        [string]$Content,
        [string]$HeadingPattern
    )

    $pattern = '(?m)^##\s+' + $HeadingPattern + '[ \t]*\r?\n([\s\S]*?)(?=^##\s+|\z)'
    $match = [regex]::Match($Content, $pattern)
    if ($match.Success) {
        return $match.Groups[1].Value.Trim()
    }
    return $null
}

function Get-InvolvedFiles {
    param([string]$Content)

    $files = New-Object System.Collections.Generic.List[string]
    $section = Get-Section -Content $Content -HeadingPattern '.*涉及文件.*'
    if ([string]::IsNullOrWhiteSpace($section)) {
        return @()
    }

    foreach ($match in [regex]::Matches($section, '`([^`]+)`')) {
        $value = Clean-Cell $match.Groups[1].Value
        if ($value -and -not $files.Contains($value)) {
            $files.Add($value)
        }
    }

    return @($files.ToArray())
}

function Get-MockupPaths {
    param([string]$Content)

    $files = New-Object System.Collections.Generic.List[string]
    $section = Get-Section -Content $Content -HeadingPattern '.*视觉稿参考.*'
    if ([string]::IsNullOrWhiteSpace($section)) {
        return @()
    }

    foreach ($match in [regex]::Matches($section, '`([^`]+)`')) {
        $value = Clean-Cell $match.Groups[1].Value
        if ($value -and -not $files.Contains($value)) {
            $files.Add($value)
        }
    }

    return @($files.ToArray())
}

function Resolve-ArchiveFile {
    param(
        [string]$ArchivePath,
        [string]$CellValue
    )

    $value = Clean-Cell $CellValue
    if ([string]::IsNullOrWhiteSpace($value) -or $value -eq "-") {
        return $null
    }

    $value = ($value -replace '\s*\(.+?\)\s*$', "").Trim()
    if ([string]::IsNullOrWhiteSpace($value) -or $value -eq "-") {
        return $null
    }

    if ([System.IO.Path]::IsPathRooted($value)) {
        return $value
    }

    $directPath = Join-Path $ArchivePath $value
    if (Test-Path -LiteralPath $directPath -PathType Leaf) {
        return $directPath
    }

    $requirementsPath = Join-Path (Join-Path $ArchivePath "requirements") $value
    if (Test-Path -LiteralPath $requirementsPath -PathType Leaf) {
        return $requirementsPath
    }

    return $directPath
}

# === task.json data layer ===

function Get-TaskJsonPath { param([string]$ArchivePath); Join-Path $ArchivePath "task.json" }
function Get-TaskMdPath    { param([string]$ArchivePath); Join-Path $ArchivePath "task.md" }

function Test-TaskJsonExists {
    param([string]$ArchivePath)
    return (Test-Path -LiteralPath (Get-TaskJsonPath $ArchivePath) -PathType Leaf)
}

function Read-TaskJson {
    param([string]$ArchivePath)
    $p = Get-TaskJsonPath $ArchivePath
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
    return ($raw | ConvertFrom-Json)
}

# --- currentWorker (claim) helpers ---

# Normalize the currentWorker field (absent / JSON PSCustomObject entries / hashtables)
# into an array of single-key hashtables: @(@{ "DEV" = "2026-09-14T12:00:00" }, ...).
# Absent field -> empty array = task idle. Keep the split per-key so malformed multi-key
# entries never survive a rewrite.
function Convert-CurrentWorkerToArray {
    param($Worker)

    $entries = @()
    if ($Worker) {
        foreach ($w in @($Worker)) {
            if ($null -eq $w) { continue }
            if ($w -is [System.Collections.IDictionary]) {
                foreach ($k in @($w.Keys)) {
                    $entries += @{ "$k" = [string]$w[$k] }
                }
            }
            else {
                foreach ($p in $w.PSObject.Properties) {
                    $entries += @{ "$($p.Name)" = [string]$p.Value }
                }
            }
        }
    }
    return @($entries)
}

# Look up a role's claim timestamp inside normalized entries; $null = not claimed.
function Get-WorkerTimestamp {
    param($Entries, [string]$RoleKey)

    foreach ($e in @($Entries)) {
        if ($null -eq $e) { continue }
        foreach ($k in @($e.Keys)) {
            if ($k -eq $RoleKey) { return [string]$e[$k] }
        }
    }
    return $null
}

# tasks[] schema projection: emit ONLY the canonical fields (plus the normalized
# phase) so stray runtime keys never leak into task.json on rewrite.
function Convert-TaskToCleanEntry {
    param($Task)
    $designDocs = @()
    if ($Task.designDocs) {
        foreach ($d in $Task.designDocs) {
            $designDocs += @{ path = $d.path; status = $d.status }
        }
    }
    return @{
        id            = $Task.id
        title         = $Task.title
        requirement   = $Task.requirement
        currentOwners = @($Task.currentOwners)
        phase         = Get-PhaseOrNull $Task.phase
        designDocs    = $designDocs
        currentWorker = @(Convert-CurrentWorkerToArray $Task.currentWorker)
        remark        = $Task.remark
        lifecycle     = $Task.lifecycle
    }
}

function Write-TaskJson {
    param(
        [string]$ArchivePath,
        $Data
    )

    $dir = $ArchivePath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $cleanTasks = @()
    foreach ($t in $Data.tasks) {
        $cleanTasks += Convert-TaskToCleanEntry $t
    }

    $payload = @{
        version     = $Data.version
        archive     = $Data.archive
        generatedAt = (Get-Date).ToString("s")
        tasks       = $cleanTasks
    } | ConvertTo-Json -Depth 8

    [System.IO.File]::WriteAllText(
        (Get-TaskJsonPath $ArchivePath),
        $payload,
        (New-Object System.Text.UTF8Encoding($false))
    )
}

# Display projection for the `design` field of a task block (structured designDocs
# array -> readable "a.md + b.md (待产出)" string). Presentation only — routing and
# eligibility consume the array itself.
function Convert-DesignDocsToString {
    param([array]$DesignDocs)
    if (-not $DesignDocs -or $DesignDocs.Count -eq 0) { return "-" }
    $parts = @()
    foreach ($d in $DesignDocs) {
        if ($d.status -eq "pending") {
            $parts += "$($d.path) (待产出)"
        }
        else {
            $parts += $d.path
        }
    }
    return ($parts -join " + ")
}

# === Handoff building blocks ===

function Test-DocEligible {
    param(
        $FlowControl,
        [string]$TargetRole,
        [string]$Label
    )

    if ($FlowControl.status -eq "deprecated") {
        return @{ eligible = $false; reason = "$($Label)Status=deprecated" }
    }
    if ($FlowControl.hasPendingRejection) {
        return @{ eligible = $false; reason = "$($Label)HasPendingRejection" }
    }
    # Note: doc-side 当前责任人 is deprecated as a routing source; task.json is the
    # single source of truth. Owner mismatch no longer gates handoff eligibility.
    return @{ eligible = $true; reason = "" }
}

function Get-RequirementSummary {
    param(
        [string]$RequirementPath,
        [string]$Content
    )

    return @{
        path = (Get-RelativePath $RequirementPath)
        title = (Get-FirstHeading $Content)
        description = (Get-DocField -Content $Content -Name "描述")
        acceptance = (Get-DocField -Content $Content -Name "验收标准")
        priority = (Get-DocField -Content $Content -Name "优先级")
        impact = (Get-DocField -Content $Content -Name "影响范围")
        userScenario = (Get-DocField -Content $Content -Name "用户场景")
        edgeCases = (Get-DocField -Content $Content -Name "边界与异常")
        dependencies = (Get-DocField -Content $Content -Name "依赖关系")
    }
}

function Get-DesignSummary {
    param(
        [string]$DesignPath,
        [string]$Content
    )

    return @{
        path = (Get-RelativePath $DesignPath)
        title = (Get-FirstHeading $Content)
        overview = (Get-Section -Content $Content -HeadingPattern '.*需求概述.*')
        technicalPlan = (Get-Section -Content $Content -HeadingPattern '.*技术方案.*')
        risks = (Get-Section -Content $Content -HeadingPattern '.*风险提示.*')
        involvedFiles = @(Get-InvolvedFiles $Content)
        mockups = @(Get-MockupPaths $Content)
    }
}

# === Overview distilled context (requirements/overview.md live projection) ===
# One archive-level context shared by handoff/claim per command: five fixed
# sections + the claims table (R# rows) + the requirement index table (task id ->
# covered R# refs) + the reverse dependency map (依赖关系 fields of the routed
# requirement docs). Transmission-only view: never written back to the archive.
# Absent requirements/overview.md -> $null (field-level gate: zero injection, the
# no-overview handoff/claim output stays byte-identical).

function Get-OverviewH2Section {
    param([string]$Content, [string]$Heading)

    # Exact-heading H2 extractor (the bridge's acceptance-criteria anchor family:
    # a renamed heading is a miss -> null, never an error). The lookahead stops at
    # the next H2 line only, so H3 subsections (### 诉求清单 etc.) stay part of
    # their H2 parent section.
    $match = [regex]::Match($Content, ('(?ms)^##[ \t]*' + [regex]::Escape($Heading) + '[ \t]*\r?\n(.*?)(?=^##[ \t]|\z)'))
    if ($match.Success) { return $match.Groups[1].Value.Trim() }
    return $null
}

function Get-OverviewH3Section {
    param([string]$Content, [string]$Heading)

    # Same family at three hashes; the lookahead must stop at ANY ##-prefixed line
    # (## or ###), otherwise a same-level sibling (### 开放问题) would be
    # swallowed into the section.
    $match = [regex]::Match($Content, ('(?ms)^###[ \t]*' + [regex]::Escape($Heading) + '[ \t]*\r?\n(.*?)(?=^##|\z)'))
    if ($match.Success) { return $match.Groups[1].Value.Trim() }
    return $null
}

# 诉求清单 row -> {id, content, type, sourceAnchor} entry (columns per the PM
# overview-template: # / 内容（用户确认的原意） / 类型 / 来源锚点).
function Convert-ClaimRowToPoint {
    param($Row)

    return @{
        id          = [string]$Row.'#'
        content     = [string]$Row.'内容（用户确认的原意）'
        type        = [string]$Row.'类型'
        sourceAnchor = [string]$Row.'来源锚点'
    }
}

# Claims table (### 诉求清单) -> R# -> point entry map.
function Get-OverviewClaimsMap {
    param([string]$Content)

    $claimMap = @{}
    $claimsSection = Get-OverviewH3Section -Content $Content -Heading "诉求清单"
    if ($null -ne $claimsSection) {
        $claimRows = Parse-MarkdownTable -Lines ($claimsSection -split "\r?\n") -RequiredHeader "内容"
        foreach ($row in @($claimRows)) {
            $rid = [string]$row.'#'
            if ($rid -match '^R\d+$') { $claimMap[$rid] = (Convert-ClaimRowToPoint $row) }
        }
    }
    return $claimMap
}

# Requirement index (## 需求索引) -> @{ indexMap; indexSection }: task id ->
# 覆盖诉求 raw cell; the per-task parse happens in Get-TaskOverviewFields so a
# malformed cell rides that task's own resolution as a warning.
function Get-OverviewIndex {
    param([string]$Content)

    $indexMap = @{}
    $indexSection = Get-OverviewH2Section -Content $Content -Heading "需求索引"
    if ($null -ne $indexSection) {
        $indexRows = Parse-MarkdownTable -Lines ($indexSection -split "\r?\n") -RequiredHeader "覆盖诉求"
        foreach ($row in @($indexRows)) {
            $rowId = [string]$row.'#'
            if ($rowId -match '^\d+$') { $indexMap[[int]$rowId] = [string]$row.'覆盖诉求' }
        }
    }
    return @{ indexMap = $indexMap; indexSection = $indexSection }
}

# Reverse dependency map: scanned over the DISTINCT requirement docs of the
# routed tasks (task.json is the identity source; the first routed task
# represents a doc shared by several tasks, orphan docs outside the route never
# participate). Declaration parsing mirrors delivery-bridge's
# Get-RequirementDepTaskIds (bracket stripping then 需求/#N) with the FIRST
# bracket group kept as the note (调用上下文). Ids that do not exist as routed
# tasks are dropped silently (soft reference).
function Get-OverviewDependentsMap {
    param([string]$ArchivePath, $RouteTasks)

    $routeIds = @()
    foreach ($t in @($RouteTasks)) { $routeIds += [int]$t.id }

    $dependentsMap = @{}
    $seenDocs = @{}
    foreach ($task in @($RouteTasks)) {
        $reqCell = Clean-Cell ([string]$task.requirement)
        $reqPath = Resolve-ArchiveFile -ArchivePath $ArchivePath -CellValue $reqCell
        if ($null -eq $reqPath -or -not (Test-Path -LiteralPath $reqPath -PathType Leaf)) { continue }
        if ($seenDocs.ContainsKey($reqPath)) { continue }
        $seenDocs[$reqPath] = $true

        $reqContent = Read-TextFile $reqPath
        $depMatch = [regex]::Match($reqContent, '(?m)^\s*-\s*\*\*依赖关系\*\*[：:]\s*(.+?)\s*$')
        if (-not $depMatch.Success) { continue }

        $field = [string]$depMatch.Groups[1].Value
        $note = $null
        $noteMatch = [regex]::Match($field, '[（(]([^（）()]*)[）)]')
        if ($noteMatch.Success) { $note = $noteMatch.Groups[1].Value }

        $stripped = $field
        while ($stripped -match '[（(][^（）()]*[）)]') { $stripped = $stripped -replace '[（(][^（）()]*[）)]', '' }
        $stripped = $stripped -replace '[（(].*$', ''

        foreach ($mm in [regex]::Matches($stripped, '(?:需求|#)\s*(\d+)')) {
            $n = [int]$mm.Groups[1].Value
            if ($n -eq [int]$task.id) { continue }
            if ($routeIds -notcontains $n) { continue }
            if (-not $dependentsMap.ContainsKey($n)) { $dependentsMap[$n] = @() }
            $entry = @{ id = [int]$task.id; title = Clean-Cell ([string]$task.title) }
            if (-not [string]::IsNullOrWhiteSpace($note)) { $entry['note'] = $note }
            $dependentsMap[$n] += $entry
        }
    }
    return $dependentsMap
}

function Get-ArchiveOverviewContext {
    param([string]$ArchivePath, $RouteTasks)

    $overviewPath = Join-Path $ArchivePath "requirements\overview.md"
    if (-not (Test-Path -LiteralPath $overviewPath -PathType Leaf)) { return $null }

    $content = Read-TextFile $overviewPath
    $index = Get-OverviewIndex -Content $content

    return @{
        overview = @{
            path = (Get-RelativePath $overviewPath)
            background = Get-OverviewH2Section -Content $content -Heading "背景"
            index = $index.indexSection
            constraints = Get-OverviewH2Section -Content $content -Heading "关键约束"
            outOfScope = Get-OverviewH3Section -Content $content -Heading "范围外（明确排除）"
            acceptance = Get-OverviewH2Section -Content $content -Heading "整体验收判据"
        }
        claimMap = (Get-OverviewClaimsMap -Content $content)
        indexMap = $index.indexMap
        dependentsMap = (Get-OverviewDependentsMap -ArchivePath $ArchivePath -RouteTasks $RouteTasks)
    }
}

# Overview distilled fields for one resolved task (only called when the archive
# carries overview.md): the covered R# rows filtered to THIS task (not the full
# claims table) plus the reverse dependents. Returns @{ confirmedPoints;
# dependents; warnings }: warnings is the per-task channel folded into the
# top-level handoff warnings by Build-Handoff (claim drops it by design). A
# missing index row, an empty or an unparseable 覆盖诉求 cell yields an empty
# array and exactly one warning (edge-case 2 family); an R# without a matching
# claims row is skipped silently (selector truth vs content source).
function Get-TaskOverviewFields {
    param($OverviewContext, [int]$TaskId, [string]$Title)

    $confirmed = @()
    $warning = $null
    $rawRefs = $null
    if ($OverviewContext.indexMap.ContainsKey($TaskId)) {
        $rawRefs = $OverviewContext.indexMap[$TaskId]
    }

    if ($null -eq $rawRefs) {
        $warning = "Overview index has no row for task $TaskId '$Title': confirmedPoints is empty"
    }
    elseif ([string]::IsNullOrWhiteSpace($rawRefs) -or $rawRefs -eq "-") {
        $warning = "Task $TaskId '$Title' has an empty 覆盖诉求 cell in the overview index: confirmedPoints is empty"
    }
    else {
        $refs = @([regex]::Matches($rawRefs, 'R\d+') | ForEach-Object { $_.Value })
        if ($refs.Count -eq 0) {
            $warning = "Task $TaskId '$Title' carries an unparseable 覆盖诉求 cell in the overview index: confirmedPoints is empty"
        }
        else {
            foreach ($ref in $refs) {
                if ($OverviewContext.claimMap.ContainsKey($ref)) {
                    $confirmed += $OverviewContext.claimMap[$ref]
                }
            }
        }
    }

    $dependents = @()
    if ($OverviewContext.dependentsMap.ContainsKey($TaskId)) {
        $dependents = @($OverviewContext.dependentsMap[$TaskId])
    }

    $warnings = @()
    if ($warning) { $warnings = @($warning) }
    return @{ confirmedPoints = $confirmed; dependents = $dependents; warnings = $warnings }
}

# Task entry core: the eleven stock fields (identity, routing, requirement
# summary, design summary, involvedFiles, worker state) every resolved task
# carries verbatim — extracted from Resolve-TaskEntry so the overview injection
# tail keeps the function inside the code-metrics budget.
function Build-TaskEntryBase {
    param($Task, $Context, $Title, $Remark, $RequirementSummary, $Worker)

    return @{
        id          = if ($null -ne $Task.id) { [int]$Task.id } else { 0 }
        title       = $Title
        workMode    = $Context.workMode
        routeOwner  = ((@($Task.currentOwners) | ForEach-Object { [string]$_ }) -join "+")
        phase       = $(if ($null -ne $Task.phase -and ([string]$Task.phase) -ne "") { [string]$Task.phase } else { $null })
        remark      = $Remark
        requirement = $RequirementSummary
        design      = $Context.designSummary
        involvedFiles = @($Context.involvedFiles)
        currentWorker = $Worker
        running       = ($Worker.Count -gt 0)
    }
}

# Shared single-task assembly pipeline (requirement/design summaries, workMode, involvedFiles,
# currentWorker + running passthrough). Consumes the structured task object directly (no row
# projection). No owner gate here: handoff (Resolve-TaskForRole) treats non-owner tasks as
# ignored, while claim (Invoke-Claim) has its own ROLE_NOT_OWNER guard and must keep assembling
# info for parallel-owner tasks (currentOwners=["CTO","UX"] etc.).
# $OverviewContext (optional, from Get-ArchiveOverviewContext) attaches the task-level
# distilled fields (confirmedPoints / dependents); the warnings channel is folded into the
# top-level handoff warnings by Build-Handoff (claim ignores it by design).
function Resolve-TaskEntry {
    param(
        $Task,
        [string]$ArchivePath,
        [string]$TargetRole,
        $OverviewContext = $null
    )

    $requirementCell = Clean-Cell ([string]$Task.requirement)
    $title = Clean-Cell ([string]$Task.title)
    $remark = if ($Task.remark) { Clean-Cell ([string]$Task.remark) } else { "-" }

    $requirementPath = Resolve-ArchiveFile -ArchivePath $ArchivePath -CellValue $requirementCell
    if ($null -eq $requirementPath -or -not (Test-Path -LiteralPath $requirementPath -PathType Leaf)) {
        return @{ outcome = "warning"; entry = "Requirement file not found for row '$title': $requirementCell" }
    }

    $requirementContent = Read-TextFile $requirementPath
    $requirementFlow = Get-FlowControl $requirementContent
    $eligibility = Test-DocEligible -FlowControl $requirementFlow -TargetRole $TargetRole -Label "requirement"
    if (-not $eligibility.eligible) {
        return @{ outcome = "ignored"; entry = @{ requirement = (Get-RelativePath $requirementPath); reason = $eligibility.reason } }
    }

    # designDocs is a structured array — resolve EVERY listed doc directly (no cell
    # flattening/splitting). A listed doc that does not resolve to a file stays a
    # missing part and blocks DEV below.
    $designs = Resolve-DesignDocPaths -Task $Task -ArchivePath $ArchivePath

    if ($TargetRole -eq "DEV" -and $designs.missing.Count -gt 0) {
        return @{ outcome = "warning"; entry = "Design file not found for row '$title': $($designs.missing -join ' + ')" }
    }

    $context = Get-TaskDesignContext -DesignPaths $designs.paths -TargetRole $TargetRole -RequirementPath $requirementPath
    if ($context.outcome -eq "ignored") {
        return @{ outcome = "ignored"; entry = $context.entry }
    }

    $requirementSummary = Get-RequirementSummary -RequirementPath $requirementPath -Content $requirementContent
    $worker = @(Convert-CurrentWorkerToArray $Task.currentWorker)

    $entry = Build-TaskEntryBase -Task $Task -Context $context -Title $title -Remark $remark -RequirementSummary $requirementSummary -Worker $worker

    $entryWarnings = @()
    if ($null -ne $OverviewContext) {
        $ovFields = Get-TaskOverviewFields -OverviewContext $OverviewContext -TaskId ([int]$entry.id) -Title $title
        $entry.confirmedPoints = @($ovFields.confirmedPoints)
        $entry.dependents = @($ovFields.dependents)
        $entryWarnings = @($ovFields.warnings)
    }

    if ($entryWarnings.Count -gt 0) { return @{ outcome = "task"; entry = $entry; warnings = $entryWarnings } }
    return @{ outcome = "task"; entry = $entry }
}

# Resolve the structured designDocs array against the archive: every listed doc resolves
# to a real file or stays in `missing` (the caller decides what a missing part means per
# role). Pure resolution — no eligibility or summary work here.
function Resolve-DesignDocPaths {
    param($Task, [string]$ArchivePath)

    $paths = @()
    $missing = @()
    foreach ($d in @($Task.designDocs)) {
        if ($null -eq $d) { continue }
        $part = Clean-Cell ([string]$d.path)
        if (-not $part -or $part -eq "-") { continue }
        $resolvedPath = Resolve-ArchiveFile -ArchivePath $ArchivePath -CellValue $part
        if ($null -ne $resolvedPath -and (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
            $paths += $resolvedPath
        }
        else {
            $missing += $part
        }
    }
    return @{ paths = $paths; missing = $missing }
}

# Build the design-side context (summary, workMode, involvedFiles) for one task. Each
# listed design doc passes its own eligibility gate; a rejected doc yields
# outcome=ignored with the reason entry. QA never reads design docs (independence), and
# a task without design docs stays requirement-guided.
function Get-TaskDesignContext {
    param($DesignPaths, [string]$TargetRole, [string]$RequirementPath)

    $context = @{ outcome = "ok"; entry = $null; designSummary = $null; workMode = "requirement-guided"; involvedFiles = @() }
    if ($TargetRole -eq "QA" -or @($DesignPaths).Count -eq 0) { return $context }

    $designContents = @()
    $mergedMockups = @()
    foreach ($dp in @($DesignPaths)) {
        $designContent = Read-TextFile $dp
        $designFlow = Get-FlowControl $designContent
        $eligibility = Test-DocEligible -FlowControl $designFlow -TargetRole $TargetRole -Label "design"
        if (-not $eligibility.eligible) {
            $context.outcome = "ignored"
            $context.entry = @{ requirement = (Get-RelativePath $RequirementPath); design = (Get-RelativePath $dp); reason = $eligibility.reason }
            return $context
        }
        $designContents += $designContent
        foreach ($f in @(Get-InvolvedFiles $designContent)) {
            if ($context.involvedFiles -notcontains $f) { $context.involvedFiles += $f }
        }
        foreach ($m in @(Get-MockupPaths $designContent)) {
            if ($mergedMockups -notcontains $m) { $mergedMockups += $m }
        }
    }
    $context.workMode = "design-guided"
    # Sections are extracted over the concatenated docs so content that only lives in a
    # secondary doc (e.g. 风险提示 in a *-decisions.md) still surfaces; the per-doc scans
    # above keep involvedFiles/mockups a union instead of first-match-only.
    $designSummary = Get-DesignSummary -DesignPath (@($DesignPaths)[0]) -Content (($designContents -join "`n`n"))
    $designSummary.path = (@(@($DesignPaths) | ForEach-Object { Get-RelativePath $_ }) -join " + ")
    $designSummary.mockups = @($mergedMockups)
    $context.designSummary = $designSummary
    return $context
}

# Role gate over the structured task: currentOwners ARRAY membership (same semantics as
# show/claim). Multi-owner tasks fan out — every member role resolves the same task, so a
# parallel route (["CTO","UX"]) hands the task to BOTH CTO and UX. lifecycle=completed is
# decided by the lifecycle field itself (no legacy marker-string mapping): completed tasks
# are ignored for every role with the historical "currentOwner=已完成" reason (regression
# anchor — single-owner / completed / deprecated output stays byte-identical).
function Resolve-TaskForRole {
    param(
        $Task,
        [string]$ArchivePath,
        [string]$TargetRole,
        $OverviewContext = $null
    )

    $requirementCell = Clean-Cell ([string]$Task.requirement)
    $owners = @(@($Task.currentOwners) | ForEach-Object { [string]$_ })
    $lifecycle = if ($Task.lifecycle) { [string]$Task.lifecycle } else { "active" }

    if ($lifecycle -eq "completed") {
        return @{ outcome = "ignored"; entry = @{ requirement = $requirementCell; reason = "currentOwner=已完成" } }
    }

    if ($owners -notcontains $TargetRole) {
        $routeOwner = ($owners -join "+")
        return @{ outcome = "ignored"; entry = @{ requirement = $requirementCell; reason = "currentOwner=$routeOwner" } }
    }

    return (Resolve-TaskEntry -Task $Task -ArchivePath $ArchivePath -TargetRole $TargetRole -OverviewContext $OverviewContext)
}

# Handoff instructions: the four stock lines verbatim (wording and positions
# frozen), plus the overview appendix when the archive carries overview.md —
# the guide line (all executor roles) and the QA-only requirement-side note
# against the design/ ban. Append-only: a no-overview archive gets exactly the
# stock four, byte-identical to the pre-feature output.
function Get-HandoffInstructions {
    param([string]$TargetRole, $OverviewContext)

    $instructions = @(
        "Use this handoff packet as the entry context.",
        "Read only the listed requirement/design documents first.",
        "Do not scan unrelated archive documents unless a listed dependency is missing or unclear.",
        "Treat ignored items as out of scope for this role."
    )
    if ($null -ne $OverviewContext) {
        $instructions = @($instructions) + @(
            "overview 摘录已内联；完整文件在 $($OverviewContext.overview.path)，仅当摘录不足或与本件关系不清时查阅"
        )
        if ($TargetRole -eq "QA") {
            $instructions = @($instructions) + @(
                "QA 只能读取需求文档和项目代码，禁止读取 design/ 目录；overview 摘录属需求侧文档，不在禁读范围。"
            )
        }
    }
    return $instructions
}

function Build-Handoff {
    param(
        [string]$ArchivePath,
        [string]$TargetRole
    )

    $route = Get-RouteTasks -ArchivePath $ArchivePath

    # One overview parse per command: the top-level block and every task's
    # confirmedPoints/dependents share this single context (same-source
    # consistency). $null on archives without requirements/overview.md.
    $overviewContext = Get-ArchiveOverviewContext -ArchivePath $ArchivePath -RouteTasks $route.tasks

    $tasks = @()
    $ignored = @()
    $warnings = @()

    foreach ($task in $route.tasks) {
        $result = Resolve-TaskForRole -Task $task -ArchivePath $ArchivePath -TargetRole $TargetRole -OverviewContext $overviewContext
        switch ($result.outcome) {
            "task"    {
                $tasks += $result.entry
                if ($result.warnings) { $warnings += @($result.warnings) }
            }
            "ignored" { $ignored += $result.entry }
            "warning" { $warnings += $result.entry }
        }
    }

    if ($TaskId -ge 1) {
        $filtered = @($tasks | Where-Object { $_.id -eq $TaskId })
        if ($filtered.Count -eq 0) {
            Write-ErrorResult "TASK_ID_NOT_FOUND" "TaskId $TaskId not found among resolved tasks" 2
        }
        $tasks = $filtered
    }
    elseif ($TaskIndex -ge 0) {
        if ($TaskIndex -ge $tasks.Count) {
            Write-ErrorResult "TASK_INDEX_OUT_OF_RANGE" "TaskIndex $TaskIndex is out of range (max $($tasks.Count - 1))" 2
        }
        $tasks = @($tasks[$TaskIndex])
    }

    $data = @{
        type = "rdd-handoff"
        role = $TargetRole
        archive = (Get-RelativePath $ArchivePath)
        taskTracker = (Get-RelativePath $route.taskPath)
        generatedAt = (Get-Date).ToString("s")
        instructions = (Get-HandoffInstructions -TargetRole $TargetRole -OverviewContext $overviewContext)
        tasks = $tasks
        ignored = $ignored
        warnings = $warnings
    }
    if ($null -ne $overviewContext) { $data.overview = $overviewContext.overview }

    return @{ success = $true; data = $data }
}

function Get-RoleSkillPath {
    param([string]$TargetRole)

    $map = @{
        PM = "rdd-pm/SKILL.md"
        CTO = "rdd-cto/SKILL.md"
        UX = "rdd-ux/SKILL.md"
        DEV = "rdd-dev/SKILL.md"
        QA = "rdd-qa/SKILL.md"
    }

    return $map[$TargetRole]
}

function Get-RoleCommand {
    param([string]$TargetRole)
    return "/rdd-$($TargetRole.ToLower())"
}

# Route source = task.json ONLY (the row projection and the task.md fallback are retired).
# Read side never parses markdown rows again; a task.md-only legacy archive must run
# `migrate` once first — missing task.json fails loud instead of silently degrading.
function Get-RouteTasks {
    param([string]$ArchivePath)

    $jsonPath = Get-TaskJsonPath $ArchivePath
    if (-not (Test-Path -LiteralPath $jsonPath -PathType Leaf)) {
        Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found in archive: $ArchivePath. Run 'migrate' (task.md-only legacy archive) or 'init' first." 2
    }

    $data = Read-TaskJson -ArchivePath $ArchivePath
    $tasks = @()
    if ($null -ne $data -and $null -ne $data.tasks) { $tasks = @($data.tasks) }

    return @{
        taskPath = $jsonPath
        tasks    = $tasks
    }
}

# Long-task signal counting basis for one task (planner-takeover).
# task.json carries an explicit lifecycle (absent field on older files = active);
# terminal state comes from the lifecycle field itself — the read path no longer
# maps legacy marker strings (已完成) to lifecycle.
function Get-TaskLifecycle {
    param($Task)

    if ($null -ne $Task.lifecycle -and -not [string]::IsNullOrWhiteSpace([string]$Task.lifecycle)) {
        return ([string]$Task.lifecycle).Trim()
    }
    return "active"
}

# Task-block projection shared by the long-task signal list and the per-role
# candidate blocks (single mapping source — docs/code-quality.md §1: extract, never duplicate).
# `currentOwners` rides along (additive field) so consumers can mechanically verify that
# any parallel-group statement is same-sourced with the route (R12) — no second role list.
function Build-TaskBlock {
    param($Task)

    $owners = @()
    foreach ($o in @($Task.currentOwners)) {
        $name = Clean-Cell ([string]$o)
        if ($name -and $name -ne "-") { $owners += $name }
    }

    return [pscustomobject]@{
        id           = if ($null -ne $Task.id) { [int]$Task.id } else { 0 }
        title        = Clean-Cell ([string]$Task.title)
        requirement  = Clean-Cell ([string]$Task.requirement)
        design       = Clean-Cell (Convert-DesignDocsToString @($Task.designDocs))
        remark       = if ($Task.remark) { Clean-Cell ([string]$Task.remark) } else { "-" }
        phase        = $(if ($null -ne $Task.phase -and ([string]$Task.phase) -ne "") { [string]$Task.phase } else { $null })
        currentOwners = @($owners)
    }
}

# Long-task signal (planner-takeover, optional suggestion): one original requirement
# split into >=2 non-deprecated sub-requirements with at least one still active.
# Whole-delivery semantics: completed sub-requirements keep counting (the delivery
# bar is the final goal), so the signal never fades as parts finish; fully closed
# archives have no takeover target and do not trigger. Computed fresh per call — no state.
function Get-LongTaskSignal {
    param($Tasks)

    $threshold = 2
    $total = 0
    $active = 0
    $activeTaskBlocks = New-Object System.Collections.Generic.List[object]
    foreach ($task in @($Tasks)) {
        $lifecycle = Get-TaskLifecycle $task
        if ($lifecycle -eq "deprecated") { continue }
        $total++
        if ($lifecycle -eq "active") {
            $active++
            $activeTaskBlocks.Add((Build-TaskBlock $task))
        }
    }
    $triggered = ($total -ge $threshold -and $active -ge 1)
    $reason = if ($triggered) {
        "该原始需求被拆分为 $total 条子需求（$active 条进行中），属长程任务，建议交规划者（PLANNER）接管整批交付。确认后执行 ``start-role.cmd -Role PLANNER -TaskJson <task.json>``；不采纳则按 4 步硬流程逐条交接，行为不变。"
    }
    else {
        "非 deprecated 子需求 $total 条 / 进行中 $active 条，未达长程任务阈值 $threshold 或无进行中子需求，不触发规划者接管建议"
    }
    return @{ triggered = $triggered; total = $total; active = $active; threshold = $threshold; reason = $reason; activeBlocks = $activeTaskBlocks }
}

# Bucket routable tasks into per-role candidate blocks — one bucket per owner MEMBER of
# the currentOwners array (same membership semantics as show/claim): a multi-owner task
# lands in EVERY member's role block (each block is keyed by a single role, so
# Get-RoleCommand/Get-RoleSkillPath stay valid). lifecycle=completed is the closed marker
# (lifecycle field decides — no legacy "已完成" string mapping on the read side) and only
# feeds completedCount; a genuinely unknown member still warns — one warning per bad member.
function Build-RoleTaskMap {
    param($Tasks, [array]$ValidRoles)

    $roleMap = @{}
    $warnings = @()
    $completedCount = 0
    foreach ($task in @($Tasks)) {
        $title = Clean-Cell ([string]$task.title)

        if ((Get-TaskLifecycle $task) -eq "completed") {
            $completedCount++
            continue
        }

        $owners = @()
        foreach ($o in @($task.currentOwners)) {
            $name = Clean-Cell ([string]$o)
            if ($name -and $name -ne "-") { $owners += $name }
        }
        if ($owners.Count -eq 0) {
            $warnings += "Route row has no 当前责任人: $title"
            continue
        }

        foreach ($owner in $owners) {
            if ($ValidRoles -notcontains $owner) {
                $warnings += "Unknown 当前责任人 '$owner' in row '$title' (expected one of: $($ValidRoles -join ', '), 已完成)"
                continue
            }

            if (-not $roleMap.ContainsKey($owner)) {
                $roleMap[$owner] = New-Object System.Collections.Generic.List[object]
            }

            $roleMap[$owner].Add((Build-TaskBlock $task))
        }
    }
    return @{ roleMap = $roleMap; warnings = $warnings; completedCount = $completedCount }
}

# Distinct phases carried by one role's task blocks, ordered by PhaseOrder.
# Legacy phase-less rows contribute nothing — phase is a stored explicit value, never
# inferred from currentOwners (phase-model §2).
function Get-TaskBlockPhases {
    param($TaskBlocks)

    $seen = @()
    foreach ($block in @($TaskBlocks)) {
        $phase = Get-PhaseOrNull $block.phase
        if ($null -eq $phase) { continue }
        if (-not (Test-PhaseName $phase)) { continue }
        if ($seen -contains $phase) { continue }
        $seen += $phase
    }
    $phases = @()
    foreach ($p in $script:PhaseOrder) { if ($seen -contains $p) { $phases += $p } }
    return @($phases)
}

# Role-block ordering key: earliest phase first (phase-less rows last), then the
# whitelist order inside that phase (CTO∥UX∥QA — the phase diagram's order, not the
# alphabet), then the role name. A single zero-padded key string keeps the sort
# deterministic under PS 5.1 without leaking helper fields into the JSON contract.
function Get-RoleSortKey {
    param([string]$Role, $Phases)

    $phaseIndex = $script:PhaseOrder.Count
    foreach ($p in @($Phases)) {
        $i = [array]::IndexOf($script:PhaseOrder, [string]$p)
        if ($i -ge 0 -and $i -lt $phaseIndex) { $phaseIndex = $i }
    }
    $roleIndex = 99
    if ($phaseIndex -lt $script:PhaseOrder.Count) {
        $whitelist = @($script:PhaseRoles[$script:PhaseOrder[$phaseIndex]])
        $j = [array]::IndexOf($whitelist, $Role)
        if ($j -ge 0) { $roleIndex = $j }
    }
    return ("{0:00}|{1:00}|{2}" -f $phaseIndex, $roleIndex, $Role)
}

# Valid (known) owner names of one task, deduped and order-insensitive. Unknown members
# are warned per-member by Build-RoleTaskMap and never widen a parallel group.
function Get-ParallelOwners {
    param($Task, [array]$ValidRoles)

    $owners = @()
    foreach ($o in @($Task.currentOwners)) {
        $name = Clean-Cell ([string]$o)
        if (-not $name -or $name -eq "-") { continue }
        if ($ValidRoles -notcontains $name) { continue }
        if ($owners -contains $name) { continue }
        $owners += $name
    }
    return @($owners | Sort-Object)
}

# One group projection from a (phase, owner-set) bucket: roles in phase-whitelist order
# (CTO、UX、QA — never the alphabet), task ids ascending, tasks via the shared block
# projection. The sort* fields exist only for group ordering and are stripped by the caller.
function New-ParallelGroup {
    param($Phase, [array]$Owners, $Tasks)

    $roles = @()
    foreach ($whitelisted in @($script:PhaseRoles[$Phase])) {
        if ($Owners -contains $whitelisted) { $roles += $whitelisted }
    }
    $taskBlocks = @()
    $taskIds = @()
    foreach ($task in @($Tasks)) {
        $taskBlocks += (Build-TaskBlock $task)
        $taskIds += $(if ($null -ne $task.id) { [int]$task.id } else { 0 })
    }
    return [pscustomobject]@{
        phase = $Phase
        roles = $roles
        taskIds = @($taskIds | Sort-Object)
        tasks = $taskBlocks
        sortPhase = [array]::IndexOf($script:PhaseOrder, $Phase)
        sortMinTaskId = (@($taskIds) | Measure-Object -Minimum).Minimum
    }
}

# Same-phase parallel groups (upstream handoff awareness): a READ-SIDE projection
# computed fresh per `next` — nothing is persisted and no second role list exists.
# "Who can start together" is derived from task.json phase + currentOwners only, so
# any agent quoting it stays consistent with the route by construction (R11/R12).
# Bucket = (phase, valid-owner set): tasks sharing both land in ONE group, which lets
# an upstream role report them in one sentence. Only ACTIVE tasks with an explicit
# VALID phase and >=2 valid owners enter a group: completed/deprecated rows are closed,
# unknown members are already warned per-member by Build-RoleTaskMap, and a phase-less
# multi-owner row is excluded with an actionable warning instead of guessing a phase.
function Build-ParallelGroups {
    param($Tasks, [array]$ValidRoles)

    $warnings = @()
    $buckets = [ordered]@{}
    foreach ($task in @($Tasks)) {
        if ((Get-TaskLifecycle $task) -ne "active") { continue }
        $owners = @(Get-ParallelOwners -Task $task -ValidRoles $ValidRoles)
        if ($owners.Count -lt 2) { continue }

        $ownersLabel = ($owners -join "+")
        $phase = Get-PhaseOrNull $task.phase
        if ($null -eq $phase) {
            $warnings += ("Task #{0} '{1}' has no phase — excluded from parallel groups; fill the phase explicitly (set-route -TaskId {0} -To {2} -Phase <phase>)" -f ([int]$task.id), (Clean-Cell ([string]$task.title)), $ownersLabel)
            continue
        }
        if (-not (Test-PhaseName $phase)) { continue }

        $bucketKey = $phase + "|" + $ownersLabel
        if (-not $buckets.Contains($bucketKey)) {
            $buckets[$bucketKey] = [pscustomobject]@{
                phase = $phase
                owners = $owners
                tasks = New-Object System.Collections.Generic.List[object]
            }
        }
        $buckets[$bucketKey].tasks.Add($task)
    }

    $drafts = @()
    foreach ($key in $buckets.Keys) {
        $bucket = $buckets[$key]
        $drafts += (New-ParallelGroup -Phase $bucket.phase -Owners $bucket.owners -Tasks @($bucket.tasks.ToArray()))
    }
    $drafts = @($drafts | Sort-Object @{Expression = { $_.sortPhase } }, @{Expression = { $_.sortMinTaskId } }, @{Expression = { $_.phase } })

    # Emit only the documented shape (helper sort keys stay internal).
    $groups = @()
    foreach ($draft in $drafts) {
        $groups += [pscustomobject]@{
            phase = $draft.phase
            roles = @($draft.roles)
            taskIds = @($draft.taskIds)
            tasks = @($draft.tasks)
        }
    }
    return @{ groups = $groups; warnings = $warnings }
}

# Role candidate blocks ordered by phase (earliest phase → whitelist order → role name)
# so the blocks line up with the parallel-group lines above them. Each block carries its
# distinct phases (`phases`, additive field) plus the shared task-block projection; the
# ordering key is internal and never emitted.
function Build-NextRoleBlocks {
    param($RoleMap)

    $entries = @()
    foreach ($owner in $RoleMap.Keys) {
        $taskBlocks = @($RoleMap[$owner].ToArray())
        $phases = @(Get-TaskBlockPhases -TaskBlocks $taskBlocks)
        $entries += [pscustomobject]@{
            sortKey = (Get-RoleSortKey -Role $owner -Phases $phases)
            block   = [pscustomobject]@{
                role = $owner
                command = (Get-RoleCommand $owner)
                skill = (Get-RoleSkillPath $owner)
                phases = $phases
                taskCount = $taskBlocks.Count
                tasks = $taskBlocks
            }
        }
    }

    $blocks = @()
    foreach ($entry in @($entries | Sort-Object @{Expression = { $_.sortKey } })) { $blocks += $entry.block }
    return $blocks
}

function Build-NextFlow {
    param([string]$ArchivePath)

    $route = Get-RouteTasks -ArchivePath $ArchivePath
    $validRoles = @("PM", "CTO", "UX", "DEV", "QA")

    $signal = Get-LongTaskSignal -Tasks $route.tasks
    $grouped = Build-RoleTaskMap -Tasks $route.tasks -ValidRoles $validRoles
    $parallel = Build-ParallelGroups -Tasks $route.tasks -ValidRoles $validRoles
    $roles = @(Build-NextRoleBlocks -RoleMap $grouped.roleMap)

    if ($signal.triggered) {
        # Dedicated PLANNER candidate block — deliberately NOT built via
        # Get-RoleCommand/Get-RoleSkillPath: those generic maps serve per-task
        # handoff semantics (start/handoff), while planner takeover is a whole-archive
        # suggestion with no role card; mixing them would route `start -Role PLANNER`
        # down the wrong path. Rendered first: adopting it replaces per-task handoff.
        $plannerBlock = [pscustomobject]@{
            role = "PLANNER"
            command = "start-role.cmd -Role PLANNER -TaskJson <task.json>"
            skill = "rdd-engine/references/planner-guide.md"
            taskCount = $signal.active
            tasks = @($signal.activeBlocks.ToArray())
            note = "整批接管建议（可选，用户确认后才接管）：PLANNER 以归档为整体接管交付，promulgate 仍按 currentOwners 建阶段节点；TaskJson 指针即本输出 taskTracker 字段。不采纳则按 4 步硬流程逐条交接，行为不变。若本会话是桥接 run 的 worker（入口消息带 goal-tree-run 标记），或本会话由规划者经立项指针发起（入口消息带【立项回调协议】段，内含原会话 ID 与回投命令），本块不适用——完成即回投原规划者会话，勿新开 PLANNER。"
        }
        $roles = @($plannerBlock) + @($roles)
    }

    return @{
        success = $true
        data = @{
            type = "rdd-flow-next"
            archive = (Get-RelativePath $ArchivePath)
            taskTracker = (Get-RelativePath $route.taskPath)
            generatedAt = (Get-Date).ToString("s")
            roles = $roles
            parallelGroups = @($parallel.groups)
            completedCount = $grouped.completedCount
            longTask = @{
                triggered = $signal.triggered
                totalTaskCount = $signal.total
                activeTaskCount = $signal.active
                threshold = $signal.threshold
                reason = $signal.reason
            }
            warnings = @(@($grouped.warnings) + @($parallel.warnings))
            usage = "Choose a role, then /new to open a new session and run /rdd-<role> (auto-loads skill + handoff). Preview packet here: rdd-engine/scripts/rdd-flow.cmd -Command start -Role <ROLE> -Archive `"$((Get-RelativePath $ArchivePath))`""
        }
    }
}

function Build-StartGuide {
    param(
        [string]$ArchivePath,
        [string]$TargetRole
    )

    $handoff = Build-Handoff -ArchivePath $ArchivePath -TargetRole $TargetRole
    $skillPath = Get-RoleSkillPath $TargetRole
    $roleCommand = Get-RoleCommand $TargetRole
    $relativeArchive = Get-RelativePath $ArchivePath

    $scopeLine = "请使用以下 handoff packet 作为入口上下文，只读取其中列出的需求/设计文档。"
    if ($TargetRole -eq "QA") {
        $scopeLine = "请使用以下 handoff packet 作为入口上下文；QA 只能读取需求文档和项目代码，禁止读取 design/ 目录。"
        if ($handoff.data.ContainsKey("overview")) {
            $scopeLine = "请使用以下 handoff packet 作为入口上下文；QA 只能读取需求文档和项目代码，禁止读取 design/ 目录；overview 摘录属需求侧文档，不在禁读范围。"
        }
    }

    $promptLines = @(
        "角色交接：进入 $TargetRole 需要新的会话窗口，以保证上下文纯净。",
        "",
        "请在当前会话完成后：",
        "  1. 按 Ctrl+X N（或输入 /new）开新 session",
        "  2. 在新 session 输入 $roleCommand（自动加载 $skillPath + 本交接包）",
        "",
        $scopeLine,
        "不要默认扫描整个归档目录；ignored 项不属于本次处理范围。",
        "",
        "归档路径：$relativeArchive",
        "目标角色：$TargetRole",
        "",
        "新角色启动后执行要求：",
        "1. 第一件事调用 claim 认领锁定任务：rdd-flow.cmd -Command claim -Role $TargetRole -TaskId <n> -Archive <归档路径>，认领即获取任务信息（同角色冲突时向用户阐明认领角色与时间，由用户裁决 -Force 抢占或换任务；协议见 rdd-engine/references/task-routing.md「认领协议」）。",
        "2. 确认 handoff 中的 tasks 和 warnings。",
        "3. 按 task 的 workMode 进入对应工作模式。",
        "4. 如 handoff 为空或 warning 阻塞执行，先向用户说明并请求裁决。",
        "5. 流转状态只通过 rdd-flow CLI 更新 task.json；不修改文档侧流转字段（存量归档中的「当前责任人」已废弃，以 task.json 为准）。"
    )

    return @{
        success = $true
        data = @{
            type = "rdd-flow-start"
            role = $TargetRole
            command = $roleCommand
            skill = $skillPath
            archive = $relativeArchive
            generatedAt = (Get-Date).ToString("s")
            prompt = ($promptLines -join [System.Environment]::NewLine)
            handoff = $handoff.data
        }
    }
}

# "#1、#2" — task-id list used by every parallel statement. Group statements list ids
# only: titles stay in their role blocks (TC-124 anchor: one title per block).
function Format-TaskIdList {
    param($TaskIds)

    return (@($TaskIds) | ForEach-Object { "#$_" }) -join '、'
}

# One parallel-group line: phase + marker + whitelist-ordered roles + task ids only.
function Get-ParallelGroupLine {
    param($Group)

    return ("- 阶段 {0}，可同时开始：{1} —— 任务 {2}" -f $Group.phase, (@($Group.roles) -join '、'), (Format-TaskIdList -TaskIds $Group.taskIds))
}

# longTask + parallel groups: both paths side by side (R14), groups joined by '；'.
# Only rendered when the long-task signal fires AND groups exist — untagged archives
# stay byte-identical to the pre-signal output.
function Get-LongTaskAltPathLine {
    param($Groups)

    $alternatives = @()
    foreach ($group in @($Groups)) {
        $alternatives += ("阶段 {0}，可同时开始：{1}（任务 {2}）" -f $group.phase, (@($group.roles) -join '、'), (Format-TaskIdList -TaskIds $group.taskIds))
    }
    return ("> 不接管时的替代路径——按阶段并行交接：{0}；与「交规划者接管整批交付」二选一，由用户决定。" -f ($alternatives -join '；'))
}

# Role block markdown lines (Command/Skill/Phase(s)/Task count/note/tasks).
function Get-NextRoleBlockLines {
    param($Role)

    $lines = @(
        "",
        "### $($Role.role)",
        "",
        "- Command: ``$($Role.command)``",
        "- Skill: ``$($Role.skill)``"
    )
    $rolePhases = @()
    if ($Role.phases) { $rolePhases = @($Role.phases) }
    if ($rolePhases.Count -eq 1) { $lines += "- Phase: $($rolePhases[0])" }
    elseif ($rolePhases.Count -gt 1) { $lines += "- Phases: $($rolePhases -join ', ')" }
    $lines += "- Task count: $($Role.taskCount)"
    if ($Role.PSObject.Properties["note"] -and $Role.note) { $lines += "- Note: $($Role.note)" }
    foreach ($task in $Role.tasks) { $lines += "- $($task.title): ``$($task.requirement)``" }
    return $lines
}

function Convert-NextToMarkdown {
    param($Next)

    $data = $Next.data
    $lines = @(
        "# RDD Next Flow",
        "",
        "- Archive: ``$($data.archive)``",
        "- Task tracker: ``$($data.taskTracker)``",
        "- Generated at: $($data.generatedAt)",
        ""
    )

    $lines += "- Usage: ``$($data.usage)``"

    if ($data.completedCount -gt 0) {
        $lines += "- Completed (已闭环): $($data.completedCount) 个需求（当前责任人 = 已完成，不在可启动角色内）"
    }

    $lines += ""
    $lines += "## Available Roles"

    $parallelGroups = @()
    if ($data.parallelGroups) { $parallelGroups = @($data.parallelGroups) }

    if ($data.longTask -and $data.longTask.triggered) {
        # Long-task hint line + PLANNER block lead the Available Roles section
        # (whole-archive takeover should enter view before per-task candidates).
        $lines += ""
        $lines += "> $($data.longTask.reason)"
        if ($parallelGroups.Count -gt 0) { $lines += (Get-LongTaskAltPathLine -Groups $parallelGroups) }
    }

    if ($parallelGroups.Count -gt 0) {
        # R11/R12: the group statement is a direct read of task.json phase + currentOwners
        # (no second role list) — upstream roles quote it instead of guessing.
        $lines += ""
        $lines += "**同阶段并行组（可同时开始；同时交全部 / 任选子集 / 逐个交——由用户选择，不默认并行）**"
        foreach ($group in $parallelGroups) { $lines += (Get-ParallelGroupLine -Group $group) }
    }

    foreach ($role in $data.roles) { $lines += (Get-NextRoleBlockLines -Role $role) }

    if ($data.warnings.Count -gt 0) {
        $lines += ""
        $lines += "## Warnings"
        foreach ($warning in $data.warnings) {
            $lines += "- $warning"
        }
    }

    return ($lines -join [System.Environment]::NewLine)
}

function Convert-StartToMarkdown {
    param($Start)

    $data = $Start.data
    $lines = @(
        "# RDD Start: $($data.role)",
        "",
        "- Command: ``$($data.command)``",
        "- Skill: ``$($data.skill)``",
        "- Archive: ``$($data.archive)``",
        "- Generated at: $($data.generatedAt)",
        "",
        "## Prompt",
        "",
        '```text',
        $data.prompt,
        '```',
        "",
        "## Handoff Summary",
        "",
        "- Task count: $($data.handoff.tasks.Count)",
        "- Ignored count: $($data.handoff.ignored.Count)",
        "- Warning count: $($data.handoff.warnings.Count)"
    )

    foreach ($task in $data.handoff.tasks) {
        $lines += "- $($task.title): ``$($task.workMode)``"
    }

    return ($lines -join [System.Environment]::NewLine)
}

function Convert-HandoffToMarkdown {
    param($Handoff)

    $data = $Handoff.data
    $lines = @(
        "# RDD Handoff: $($data.role)",
        "",
        "- Archive: ``$($data.archive)``",
        "- Task tracker: ``$($data.taskTracker)``",
        "- Generated at: $($data.generatedAt)",
        "",
        "## Instructions"
    )

    foreach ($instruction in $data.instructions) {
        $lines += "- $instruction"
    }

    $lines += ""
    $lines += "## Tasks"

    foreach ($task in $data.tasks) {
        $lines += ""
        $lines += "### $($task.title)"
        $lines += ""
        $lines += "- Work mode: ``$($task.workMode)``"
        $lines += "- Phase: ``$(if ($task.phase) { $task.phase } else { 'null' })``"
        $lines += "- Requirement: ``$($task.requirement.path)``"
        if ($task.design) {
            $lines += "- Design: ``$($task.design.path)``"
        }
        if ($task.design -and $task.design.mockups.Count -gt 0) {
            $lines += "- Mockups: " + (($task.design.mockups | ForEach-Object { "``$_``" }) -join ", ")
        }
        if ($task.requirement.acceptance) {
            $lines += "- Acceptance: $($task.requirement.acceptance)"
        }
        if ($task.involvedFiles.Count -gt 0) {
            $lines += "- Involved files: " + (($task.involvedFiles | ForEach-Object { "``$_``" }) -join ", ")
        }
    }

    if ($data.ignored.Count -gt 0) {
        $lines += ""
        $lines += "## Ignored"
        foreach ($item in $data.ignored) {
            $target = if ($item.requirement) { $item.requirement } else { "-" }
            $lines += "- ``$target``: $($item.reason)"
        }
    }

    if ($data.warnings.Count -gt 0) {
        $lines += ""
        $lines += "## Warnings"
        foreach ($warning in $data.warnings) {
            $lines += "- $warning"
        }
    }

    return ($lines -join [System.Environment]::NewLine)
}

# === Output ===

function Write-FlowOutput {
    param(
        [string]$Output,
        [string]$OutFilePath
    )

    if (-not [string]::IsNullOrWhiteSpace($OutFilePath)) {
        $target = $OutFilePath
        if (-not [System.IO.Path]::IsPathRooted($target)) {
            $target = Join-Path $repoRoot $target
        }
        $parent = Split-Path -Parent $target
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent | Out-Null
        }
        Set-Content -LiteralPath $target -Value $Output -Encoding UTF8
    }

    $Output
}

# === task.json command handlers ===

function Parse-OwnersString {
    param([string]$OwnersStr)
    if ([string]::IsNullOrWhiteSpace($OwnersStr)) { return @() }
    return @(($OwnersStr -split "\+") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
}

function Get-NextTaskId {
    param($Tasks)
    $maxId = 0
    foreach ($t in $Tasks) { if ([int]$t.id -gt $maxId) { $maxId = [int]$t.id } }
    return $maxId + 1
}

function Find-TaskById {
    param($Tasks, [int]$Id)
    foreach ($t in $Tasks) { if ([int]$t.id -eq $Id) { return $t } }
    return $null
}

# Deep-copy PSCustomObject task data into clean hashtables for safe modification.
function Convert-TaskDataToHashtable {
    param($Data)
    $tasks = @()
    foreach ($t in $Data.tasks) {
        $designDocs = @()
        if ($t.designDocs) {
            foreach ($d in $t.designDocs) {
                $designDocs += @{ path = [string]$d.path; status = [string]$d.status }
            }
        }
        $tasks += @{
            id            = [int]$t.id
            title         = [string]$t.title
            requirement   = [string]$t.requirement
            currentOwners = @($t.currentOwners)
            phase         = $(if ($null -ne $t.phase -and ([string]$t.phase) -ne "") { [string]$t.phase } else { $null })
            designDocs    = $designDocs
            currentWorker = @(Convert-CurrentWorkerToArray $t.currentWorker)
            remark        = if ($t.remark) { [string]$t.remark } else { "" }
            lifecycle     = if ($t.lifecycle) { [string]$t.lifecycle } else { "active" }
        }
    }
    return @{
        version = if ($Data.version) { [int]$Data.version } else { 1 }
        archive = [string]$Data.archive
        tasks   = $tasks
    }
}

# Pure filter enforcing the claim invariant: currentWorker ⊆ currentOwners ∩ lifecycle=active.
# Called before persist by every routing write command (reject/complete/reopen/
# deprecate/set-route) so handing off or finishing work releases the claim automatically —
# roles never memorize an explicit release command. init/migrate never carry claims.
function Sync-TaskClaims {
    param($Tasks)

    foreach ($t in $Tasks) {
        $lifecycle = if ($t.lifecycle) { $t.lifecycle } else { "active" }
        $kept = @()
        if ($lifecycle -eq "active" -and $t.currentOwners) {
            foreach ($e in @(Convert-CurrentWorkerToArray $t.currentWorker)) {
                foreach ($k in @($e.Keys)) {
                    if (@($t.currentOwners) -contains $k) { $kept += $e; break }
                }
            }
        }
        $t.currentWorker = $kept
    }
}

function Read-TaskJsonEditable {
    param([string]$ArchivePath)
    $data = Read-TaskJson -ArchivePath $ArchivePath
    if ($null -eq $data) { return $null }
    return (Convert-TaskDataToHashtable $data)
}

# --- show ---

function Invoke-Show {
    param(
        [string]$ArchivePath,
        [string]$FilterRole
    )
    $data = Read-TaskJson -ArchivePath $ArchivePath
    if ($null -eq $data) {
        Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found in archive: $ArchivePath. Use 'init' to create one." 1
    }

    $tasks = @($data.tasks)

    if (-not [string]::IsNullOrWhiteSpace($FilterRole)) {
        $tasks = @($tasks | Where-Object {
            $_.lifecycle -ne "completed" -and $_.lifecycle -ne "deprecated" -and
            @($_.currentOwners) -contains $FilterRole
        })
    }

    if ($TaskId -ge 1) {
        $tasks = @($tasks | Where-Object { [int]$_.id -eq $TaskId })
    }

    # Raw task objects carry currentWorker as stored; attach the derived running boolean
    # (absent field on legacy archives = idle) plus the normalized phase (null on
    # legacy archives — conservative degrade, see phase-model.md §11) so consumers
    # need zero derivation.
    $tasks = @($tasks | ForEach-Object {
        $running = (@(Convert-CurrentWorkerToArray $_.currentWorker).Count -gt 0)
        $phaseVal = $null
        if ($_.PSObject.Properties["phase"] -and $null -ne $_.phase -and ([string]$_.phase) -ne "") { $phaseVal = [string]$_.phase }
        $_ | Add-Member -NotePropertyName running -NotePropertyValue $running -Force -PassThru |
            Add-Member -NotePropertyName phase -NotePropertyValue $phaseVal -Force -PassThru
    })

    return @{
        success = $true
        data    = @{
            type      = "rdd-task-show"
            archive   = $data.archive
            taskCount = $tasks.Count
            tasks     = $tasks
        }
    }
}

# --- claim ---

# Read-judge-write task claim — the FIRST action a role takes after receiving a task.
#   idle for this role   -> write currentWorker entry, claimed = true
#   same-role entry      -> no write, claimed = false + conflict { role, claimedAt }
#                           (normal protocol branch: success = true, NOT an error exit)
#   -Force               -> overwrite this role's timestamp (preempt; no history kept)
# Task info reuses the Resolve-TaskEntry pipeline, so claiming yields the start context
# (requirement summary, workMode, involvedFiles) in the same payload.
# Read-judge-write the claim merge for one role (pure Data mutation, no I/O): a same-role
# entry without -AllowPreempt yields a conflict and keeps every entry untouched; otherwise
# this role's entry is (re)stamped onto the task object (same reference the caller persists).
function Set-TaskClaimEntry {
    param($Task, [array]$Entries, [string]$RoleKey, [string]$ClaimedAt, [bool]$AllowPreempt)

    $existingTime = Get-WorkerTimestamp -Entries $Entries -RoleKey $RoleKey
    if ($null -ne $existingTime -and -not $AllowPreempt) {
        return @{ claimed = $false; conflict = @{ role = $RoleKey; claimedAt = $existingTime }; entries = $Entries }
    }
    $kept = @()
    foreach ($e in $Entries) {
        $isTarget = $false
        foreach ($k in @($e.Keys)) { if ($k -eq $RoleKey) { $isTarget = $true } }
        if (-not $isTarget) { $kept += $e }
    }
    $kept += @{ "$RoleKey" = $ClaimedAt }
    $Task.currentWorker = $kept
    return @{ claimed = $true; conflict = $null; entries = $kept }
}

function Invoke-Claim {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found. Use 'init' first." 1 }
    if ($TaskId -lt 1)   { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }

    $task = Find-TaskById -Tasks $data.tasks -Id $TaskId
    if ($null -eq $task) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $lifecycle = if ($task.lifecycle) { $task.lifecycle } else { "active" }
    if ($lifecycle -ne "active") {
        Write-ErrorResult "TASK_NOT_CLAIMABLE" "TaskId $TaskId lifecycle is '$lifecycle' (only active tasks can be claimed)" 1
    }

    $owners = @($task.currentOwners)
    if ($owners -notcontains $Role) {
        Write-ErrorResult "ROLE_NOT_OWNER" "'$Role' is not in currentOwners of TaskId $($TaskId): $($owners -join '+')" 1
    }

    # Doc-side gate + task info via the shared assembly pipeline. Deprecated docs or docs
    # with a pending rejection are not startable -> TASK_NOT_CLAIMABLE.
    $route = Get-RouteTasks -ArchivePath $ArchivePath
    $routeTask = Find-TaskById -Tasks $route.tasks -Id $TaskId
    if ($null -eq $routeTask) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found in route tasks" 1 }

    # Same overview context as handoff (zero extra route reads — $route.tasks is
    # already in hand). The warnings channel is intentionally dropped here: claim
    # reports the claim state, handoff surfaces the context warnings.
    $overviewContext = Get-ArchiveOverviewContext -ArchivePath $ArchivePath -RouteTasks $route.tasks
    $resolved = Resolve-TaskEntry -Task $routeTask -ArchivePath $ArchivePath -TargetRole $Role -OverviewContext $overviewContext
    if ($resolved.outcome -ne "task") {
        Write-ErrorResult "TASK_NOT_CLAIMABLE" "TaskId $TaskId cannot be claimed: $($resolved.entry)" 1
    }

    $entries = @(Convert-CurrentWorkerToArray $task.currentWorker)
    $claim = Set-TaskClaimEntry -Task $task -Entries $entries -RoleKey $Role -ClaimedAt ((Get-Date).ToString("s")) -AllowPreempt ([bool]$Force)
    if ($claim.claimed) { Write-TaskJson -ArchivePath $ArchivePath -Data $data }

    # Reflect post-operation claim state on the task entry (mechanical passthrough).
    $finalWorker = @(Convert-CurrentWorkerToArray $claim.entries)
    $resolved.entry.currentWorker = $finalWorker
    $resolved.entry.running = ($finalWorker.Count -gt 0)

    return @{
        success = $true
        data    = @{
            type          = "rdd-task-claim"
            taskId        = $TaskId
            role          = $Role
            claimed       = $claim.claimed
            forced        = [bool]$Force
            conflict      = $claim.conflict
            currentWorker = $finalWorker
            running       = ($finalWorker.Count -gt 0)
            task          = $resolved.entry
        }
    }
}

# --- init ---

# Shape + per-entry gate for init input (fail loud): the input MUST be a top-level JSON
# array of task objects and every entry must carry non-empty title/requirement/currentOwners.
# Validate EVERYTHING up front — the caller writes nothing unless the whole input passes, so
# malformed input can no longer silently produce empty tasks / empty-owner rows.
function ConvertFrom-InitTasksJson {
    param([string]$TasksJson)

    # Shape gate: the input MUST be a top-level JSON array of task objects. A wrapper object
    # ({"tasks": [...]}) or a bare scalar used to slip through as one garbage task — fail loud.
    if (-not $TasksJson.Trim().StartsWith("[")) {
        Write-ErrorResult "TASKS_SHAPE_INVALID" "tasks JSON must be a top-level array of task objects (e.g. [{...},{...}]); a wrapper object like {`"tasks`":[...]} is not accepted" 1
    }
    # NOTE: Do NOT wrap ConvertFrom-Json in @() — PS 5.1 merges array elements when piped through @().
    $inputTasks = ConvertFrom-Json $TasksJson
    if ($null -eq $inputTasks) { $inputTasks = @() }                    # '[]' parses to $null under PS 5.1
    elseif ($inputTasks -isnot [array]) { $inputTasks = @($inputTasks) } # single-element array unwraps in some hosts

    for ($i = 0; $i -lt $inputTasks.Count; $i++) {
        $t = $inputTasks[$i]
        if ($null -eq $t -or $t -is [string] -or $t -is [System.ValueType]) {
            Write-ErrorResult "TASKS_SHAPE_INVALID" "tasks[$i] must be a task object (got: $(if ($null -eq $t) { 'null' } else { $t.GetType().Name }))" 1
        }
        foreach ($field in @("title", "requirement", "currentOwners")) {
            if ($null -eq $t.PSObject.Properties[$field]) {
                Write-ErrorResult "TASK_MISSING_FIELD" "tasks[$i] is missing required field '$field'" 1
            }
        }
        if ([string]::IsNullOrWhiteSpace([string]$t.title)) {
            Write-ErrorResult "TASK_MISSING_FIELD" "tasks[$i] field 'title' must be a non-empty string" 1
        }
        if ([string]::IsNullOrWhiteSpace([string]$t.requirement)) {
            Write-ErrorResult "TASK_MISSING_FIELD" "tasks[$i] field 'requirement' must be a non-empty path" 1
        }
        $ownerCount = 0
        foreach ($o in @($t.currentOwners)) {
            if ($null -ne $o -and -not [string]::IsNullOrWhiteSpace([string]$o)) { $ownerCount++ }
        }
        if ($ownerCount -eq 0) {
            Write-ErrorResult "TASK_MISSING_FIELD" "tasks[$i] field 'currentOwners' must be a non-empty array" 1
        }
    }
    return $inputTasks
}

# Normalize validated init input into the persisted task schema (ids assigned in order).
function ConvertTo-CleanInitTasks {
    param($InputTasks)

    $cleanTasks = @()
    $nextId = 1
    foreach ($t in @($InputTasks)) {
        $designDocs = @()
        if ($t.designDocs) {
            foreach ($d in $t.designDocs) {
                $designDocs += @{ path = [string]$d.path; status = if ($d.status) { [string]$d.status } else { "pending" } }
            }
        }
        $owners = @()
        if ($t.currentOwners) { $owners = @($t.currentOwners) }
        # phase-model: explicit input phase wins (validated); absent -> write-time
        # initialization (last covering phase; ["QA"] -> VERIFY); cross-phase owner
        # sets fail loud; terminal lifecycle -> phase=null. Get-InitialTaskPhase.
        $taskPhase = Get-InitialTaskPhase -Task $t -Owners $owners
        $cleanTasks += @{
            id            = $nextId
            title         = [string]$t.title
            requirement   = [string]$t.requirement
            currentOwners = $owners
            phase         = $taskPhase
            designDocs    = $designDocs
            currentWorker = @(Convert-CurrentWorkerToArray $t.currentWorker)
            remark        = if ($t.remark) { [string]$t.remark } else { "" }
            lifecycle     = if ($t.lifecycle) { [string]$t.lifecycle } else { "active" }
        }
        $nextId++
    }
    return $cleanTasks
}

function Invoke-Init {
    param([string]$ArchivePath)

    if (Test-TaskJsonExists -ArchivePath $ArchivePath) {
        Write-ErrorResult "TASK_JSON_EXISTS" "task.json already exists. Use 'add-task' to append, or delete it first." 1
    }

    $tasksJson = $null
    if (-not [string]::IsNullOrWhiteSpace($TasksFile)) {
        $filePath = $TasksFile
        if (-not [System.IO.Path]::IsPathRooted($filePath)) { $filePath = Join-Path $repoRoot $filePath }
        if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
            Write-ErrorResult "TASKS_FILE_NOT_FOUND" "Tasks file not found: $filePath" 1
        }
        $tasksJson = [System.IO.File]::ReadAllText($filePath, [System.Text.Encoding]::UTF8)
    }
    else {
        $tasksJson = $Tasks
    }
    if ([string]::IsNullOrWhiteSpace($tasksJson)) {
        Write-ErrorResult "MISSING_TASKS" "-Tasks (inline JSON) or -TasksFile (file path) is required" 1
    }

    $inputTasks = @(ConvertFrom-InitTasksJson -TasksJson $tasksJson)
    $cleanTasks = @(ConvertTo-CleanInitTasks -InputTasks $inputTasks)

    $archiveName = Split-Path $ArchivePath -Leaf
    $data = @{ version = 1; archive = $archiveName; tasks = $cleanTasks }
    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    # session-group-root: 归档创建时刻登记需求根（写时归属）——在 PM 会话内执行
    # init 即把该会话登记为该需求唯一组头，与首个锚定交接者无关（R1/R3）；
    # EXCEPT planner-first intake: the intake-origin sidecar names the planner
    # session that launched this PM, so the recorded root is the PLANNER (the
    # sidebar collapse centre — PM and later workers hang under it side by side).
    # 非 dsh 会话（无 DSH_SESSION_ID）静默；已登记根不覆盖（R10）；任何失败只警告。
    # JSON 信封保持不变；登记叙述走 stderr（rdd-flow 的 stdout 只承载机器可解析
    # JSON，叙事混入会破坏 `| ConvertFrom-Json` 调用方）。
    if ($script:LineageLibLoaded) {
        $null = Register-LineageRootFromEnv -ArchiveName $archiveName -RepoRoot $repoRoot
    }

    return @{
        success = $true
        data    = @{
            initialized = $true
            archive     = $archiveName
            path        = (Get-RelativePath (Get-TaskJsonPath $ArchivePath))
            taskCount   = $cleanTasks.Count
        }
    }
}

# --- add-task ---

function Find-ActiveBridgeRunForArchive {
    # add-task bridge-run gate (planner-midrun-derive): scan .rdd/goal-trees/*/bridge.json
    # for an ACTIVE (non-concluded) bridge run bound to this archive. Read-only state
    # probes (bridge.json / manifest.json) — the engine never writes bridge state.
    # The conclude verdict lives in the run's TOP-LEVEL manifest.json (goal-tree's
    # Get-ManifestPath: state=concluded + concluded{outcome,concluded_at,...}) — the
    # gate reads exactly that file: probing state/manifest.json (a path no run ever
    # has) left the gate shut forever after a conclude, so post-run add-task could
    # never return to the legacy path (QA defect R2, 2026-10-08 reopen).
    # Returns @{ run_id; archive } or $null. Path matching is case-insensitive and
    # tolerant of trailing slashes (bridge.archive stores the same absolute form the
    # promulgate resolved, so an exact normalized compare suffices).
    param([string]$ArchivePath, [string]$RepoRoot)
    $treesDir = Join-Path $RepoRoot ".rdd/goal-trees"
    if (-not (Test-Path -LiteralPath $treesDir -PathType Container)) { return $null }
    $resolved = (Resolve-Path -LiteralPath $ArchivePath -ErrorAction SilentlyContinue).Path
    if (-not $resolved) { $resolved = $ArchivePath }
    $norm = ([string]$resolved).TrimEnd('\', '/')
    foreach ($dir in @(Get-ChildItem -LiteralPath $treesDir -Directory -ErrorAction SilentlyContinue)) {
        $bPath = Join-Path $dir.FullName "bridge.json"
        if (-not (Test-Path -LiteralPath $bPath -PathType Leaf)) { continue }
        try { $b = [System.IO.File]::ReadAllText($bPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { continue }
        $bArch = ([string]$b.archive).TrimEnd('\', '/')
        if ([string]::IsNullOrWhiteSpace($bArch)) { continue }
        if (-not [string]::Equals($bArch, $norm, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $mPath = Join-Path $dir.FullName "manifest.json"
        if (Test-Path -LiteralPath $mPath -PathType Leaf) {
            try {
                $m = [System.IO.File]::ReadAllText($mPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
                if (([string]$m.state) -eq 'concluded') { continue }
            } catch { }
        }
        return @{ run_id = [string]$b.run_id; archive = $bArch }
    }
    return $null
}

function Test-AddTaskBridgeRunGate {
    # The gate itself: an archive under an ACTIVE bridge run accepts add-task ONLY
    # with a matching -BridgeRun (the bridge's controlled registration is the single
    # write path — mid-run scope growth goes through derive, never around it).
    # No active run (or concluded) -> no gate (legacy add-task byte-identical).
    param([string]$ArchivePath, [string]$RepoRoot)
    $active = Find-ActiveBridgeRunForArchive -ArchivePath $ArchivePath -RepoRoot $RepoRoot
    if ($null -eq $active) { return }
    if ([string]::IsNullOrWhiteSpace($BridgeRun)) {
        Write-ErrorResult "ADD_TASK_BRIDGE_RUN_REQUIRED" "archive '$(Split-Path $ArchivePath -Leaf)' is under ACTIVE delivery-bridge run '$($active.run_id)' — mid-run add-task requires the bridge's controlled registration: pass -BridgeRun $($active.run_id) (delivery-bridge derive settle issues it; manual mid-run scope growth must go through derive, never around it)." 1
    }
    if (-not [string]::Equals($BridgeRun, $active.run_id, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-ErrorResult "ADD_TASK_BRIDGE_RUN_MISMATCH" "-BridgeRun '$BridgeRun' does not match the archive's active bridge run '$($active.run_id)' (case-insensitive)." 1
    }
}

function Invoke-AddTask {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found. Use 'init' first." 1 }

    if ([string]::IsNullOrWhiteSpace($Title))       { Write-ErrorResult "MISSING_TITLE" "-Title is required" 1 }
    if ([string]::IsNullOrWhiteSpace($Requirement)) { Write-ErrorResult "MISSING_REQUIREMENT" "-Requirement is required" 1 }
    if ([string]::IsNullOrWhiteSpace($CurrentOwners)) { Write-ErrorResult "MISSING_CURRENT_OWNERS" "-CurrentOwners is required (e.g. DEV or CTO+UX)" 1 }

    $owners = Parse-OwnersString $CurrentOwners
    if ($owners.Count -eq 0) { Write-ErrorResult "INVALID_CURRENT_OWNERS" "-CurrentOwners parsed to empty array" 1 }

    # bridge-run gate (planner-midrun-derive): an archive under an ACTIVE bridge
    # run accepts add-task only with a matching -BridgeRun. Gate runs before any
    # mutation; archives without an active run keep the legacy behavior.
    Test-AddTaskBridgeRunGate -ArchivePath $ArchivePath -RepoRoot $repoRoot

    # phase-model: optional explicit -Phase (validated); absent -> write-time
    # initialization from the owner set (["QA"] -> VERIFY). Cross-phase sets fail
    # loud (whitelist hard constraint). Branch bodies live in the phase helpers.
    if (-not [string]::IsNullOrWhiteSpace($Phase)) {
        $taskPhase = Test-ExplicitPhase $owners $Phase "CurrentOwners"
    }
    else {
        $taskPhase = Get-InitialPhaseFromOwners $owners "CurrentOwners"
    }

    $newId = Get-NextTaskId -Tasks $data.tasks
    $data.tasks += @{
        id            = $newId
        title         = $Title
        requirement   = $Requirement
        currentOwners = $owners
        phase         = $taskPhase
        designDocs    = @()
        currentWorker = @()
        remark        = if ($Remark) { $Remark } else { "" }
        lifecycle     = "active"
    }

    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{
        success = $true
        data    = @{
            added   = $true
            taskId  = $newId
            title   = $Title
            owners  = $owners
            phase   = $taskPhase
        }
    }
}

# === Role handoff gate (unified gate at BOTH handoff points) ===
# dev-quality-prescan-gate: quality self-scan discipline upgraded to a mechanical
# handoff gate. The gate is FIXED and runs unconditionally at every handoff
# point; WHICH roles actually get validated is registry dispatch (polymorphic):
#   bridge scenario (delivery-bridge.ps1, Test-SettleEvidence 4th check)
#     role source = mapped task's currentOwners (tree-level node -> node.role)
#   chain scenario (rdd-flow.ps1 set-route, before any write)
#     role source = exit-role set (currentOwners - To)
# An unregistered role is a no-op pass. A new role gate = a new validator
# function + one registry line; the gate and the dispatcher never change.
# ⚠ verbatim-synced copy — the SAME block lives in BOTH rdd-flow.ps1 and
# delivery-bridge.ps1; changes go to BOTH, verbatim (engine copy discipline,
# PhaseRoles precedent). tests/test-handoff-gate.ps1 locks the two copies
# identical (conformance extraction anchor: from this `# === Role handoff gate`
# marker line through the line before the next `# === `/`# --- ` section marker).

function Get-GateField {
    # credential field accessor tolerant of both hashtable and PSCustomObject
    # shapes (chain side parses JSON -> PSCustomObject; the bridge side may
    # carry either, depending on how the callback reached the ledger)
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) { return $Obj[$Name] }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $null
}

function ConvertTo-NormalizedScanPath {
    # R6 normalization: repo-root-relative + POSIX separators + case-insensitive
    param([string]$Path)
    $p = [string]$Path
    if ($null -eq $p) { return "" }
    $p = ($p -replace '\\', '/').Trim()
    while ($p.StartsWith('./')) { $p = $p.Substring(2) }
    return $p.ToLowerInvariant()
}

function Test-DevQualityScanSkipForm {
    # skip-form rules: the reason must be non-empty, and (bridge scenario) the
    # cited .ps1 set must be empty — a PowerShell change set cannot skip.
    param($Qs, [string[]]$Ps1Citations)
    $problems = @()
    $reason = [string](Get-GateField $Qs 'reason')
    if ([string]::IsNullOrWhiteSpace($reason)) {
        $problems += "quality_scan: skip form requires a non-empty reason (why no code-metrics scan applies to this change set)"
    }
    if ($Ps1Citations.Count -gt 0) {
        $problems += "quality_scan: skip contradicts the change list — citations contain PowerShell files ($($Ps1Citations -join ', ')); a PowerShell change set requires the full code-metrics credential, not skip"
    }
    return $problems
}

function Test-DevQualityScanFullForm {
    # full-form rules — structure (R2), counts (R3), exit-code agreement (R4)
    # and bridge coverage (R6). Returns problem strings.
    param($Qs, [string[]]$Ps1Citations)
    $problems = @()
    $missing = @()
    foreach ($f in @('tool', 'base', 'files', 'thresholds', 'threshold_source', 'violation_count', 'exit_code')) {
        if ($null -eq (Get-GateField $Qs $f)) { $missing += $f }
    }
    if ($missing.Count -gt 0) {
        return @("quality_scan: full form is missing required fields: $($missing -join ', ')")
    }
    foreach ($f in @('tool', 'base', 'threshold_source')) {
        if ([string]::IsNullOrWhiteSpace([string](Get-GateField $Qs $f))) {
            $problems += "quality_scan: field '$f' must be a non-empty string"
        }
    }
    if ([string]::IsNullOrWhiteSpace([string](Get-GateField $Qs 'thresholds'))) {
        $problems += "quality_scan: field 'thresholds' must carry the effective limits (e.g. the scan report header's limits line)"
    }
    $files = @(Get-GateField $Qs 'files')
    if ($files.Count -eq 1 -and $files[0] -is [string] -and $files[0].IndexOfAny(@(',', ';')) -ge 0) {
        # tolerate the comma/semicolon-separated spelling (code-metrics -Files CLI form)
        $files = @($files[0] -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    }
    foreach ($fe in $files) {
        if ($fe -isnot [string] -or [string]::IsNullOrWhiteSpace($fe)) {
            $problems += "quality_scan: 'files' entries must be non-empty strings"
            break
        }
    }
    $problems += @(Test-DevQualityScanCounts $Qs)
    # R6 — bridge coverage: every cited .ps1 must sit inside the scanned set
    if ($Ps1Citations.Count -gt 0) {
        $norm = @{}
        foreach ($fe in $files) { $norm[(ConvertTo-NormalizedScanPath ([string]$fe))] = $true }
        foreach ($ref in $Ps1Citations) {
            if (-not $norm.ContainsKey((ConvertTo-NormalizedScanPath $ref))) {
                $problems += "quality_scan: coverage gap — citation '$ref' (.ps1) is not inside the scanned files set; rescan with -Files covering every cited PowerShell file"
            }
        }
    }
    return $problems
}

function Test-DevQualityScanCounts {
    # R3 + R4 — counts and exit code (integer-typed: JSON numbers, not strings)
    param($Qs)
    $problems = @()
    $count = Get-GateField $Qs 'violation_count'
    $code = Get-GateField $Qs 'exit_code'
    $countIsInt = ($count -is [int] -or $count -is [long])
    $codeIsInt = ($code -is [int] -or $code -is [long])
    if (-not $countIsInt) {
        $problems += "quality_scan: violation_count must be a non-negative integer (got '$count')"
    }
    elseif ([int]$count -ne 0) {
        $problems += "quality_scan: violation_count is $count (must be 0) — fix the code-metrics violations (#1 parse / #4 function lines / #5 nesting depth) and rescan"
    }
    if (-not $codeIsInt) {
        $problems += "quality_scan: exit_code must be an integer (got '$code')"
    }
    elseif ($countIsInt -and (([int]$code -eq 0) -ne ([int]$count -eq 0))) {
        $problems += "quality_scan: exit_code $code contradicts violation_count $count (code-metrics exits 0 iff zero violations)"
    }
    return $problems
}

function Test-DevQualityScan {
    # DEV validator (dev-quality-prescan-gate): the code-metrics self-scan
    # discipline as a mechanical gate. Credential contract — extras.quality_scan
    # (bridge scenario) / -QualityScanFile JSON (chain scenario), one schema:
    #   full form : tool / tool_hash? / base / files / thresholds /
    #               threshold_source / violation_count / exit_code / report_ref?
    #   skip form : skip=true + reason (no applicable language in the change set)
    # Deterministic rules:
    #   R1 credential absent                                    -> reject
    #   R2 full form missing/invalid required fields            -> reject
    #   R3 violation_count not a non-negative integer, or != 0  -> reject
    #   R4 exit_code contradicts violation_count                -> reject
    #   R5 bridge: citations contain .ps1 but skip declared     -> reject
    #   R6 bridge: citations' .ps1 set not covered by files     -> reject
    # (the chain scenario has no reconciliation source for R5/R6 — the skip
    # declaration is trusted there and QA's re-scan is the safety net)
    # Returns an array of problem strings (empty = pass), each prefixed
    # "quality_scan:" so both scenario surfaces aggregate them uniformly.
    param($GatePayload)
    $qs = $GatePayload.quality_scan
    if ($null -eq $qs) {
        # R1 — credential absent
        return @("quality_scan: credential absent — run code-metrics.cmd -Command scan on the PowerShell change set and report the full credential, or skip+reason when no PowerShell file changed")
    }
    $skip = Get-GateField $qs 'skip'
    $isSkip = ($skip -is [bool] -and $skip)
    $ps1Cits = @()
    if ($GatePayload.scenario -eq 'bridge') {
        foreach ($c in @($GatePayload.citations)) {
            if ($null -eq $c) { continue }
            $ref = [string](Get-GateField $c 'ref')
            if (-not [string]::IsNullOrWhiteSpace($ref) -and $ref -match '\.ps1$') { $ps1Cits += $ref }
        }
    }
    if ($isSkip) { return @(Test-DevQualityScanSkipForm $qs $ps1Cits) }
    return @(Test-DevQualityScanFullForm $qs $ps1Cits)
}

$script:RoleHandoffValidators = @{
    "DEV" = ${function:Test-DevQualityScan}
}

function Invoke-RoleHandoffGate {
    # FIXED gate: runs unconditionally at every handoff point; a per-role
    # registry lookup decides what actually validates (polymorphic dispatch —
    # an unregistered role passes silently). $Roles is the scenario's role
    # source (bridge: mapped task currentOwners / tree node.role; chain:
    # exit-role set currentOwners - To). Returns an array of problem strings
    # (empty = pass).
    param([string[]]$Roles, $GatePayload)
    $problems = @()
    foreach ($role in @($Roles)) {
        if ($null -eq $role -or [string]::IsNullOrWhiteSpace([string]$role)) { continue }
        $validator = $script:RoleHandoffValidators[[string]$role]
        if ($null -eq $validator) { continue }
        $problems += @(& $validator $GatePayload)
    }
    return $problems
}

# --- set-route ---

function Invoke-SetRouteHandoffGate {
    # chain-side adapter for the unified role handoff gate (dev-quality-prescan-
    # gate): computes the exit-role set (currentOwners - To), loads the optional
    # -QualityScanFile credential and runs the registry-dispatched validators.
    # The chain scenario has no citation reconciliation source — the credential
    # declaration is trusted and QA's re-scan is the safety net. Returns the
    # aggregated problem array (empty = pass).
    param($Task, [string[]]$Owners, [string]$ScanFilePath)
    $exitRoles = @()
    foreach ($o in @($Task.currentOwners)) {
        if ($null -ne $o -and $Owners -notcontains [string]$o) { $exitRoles += [string]$o }
    }
    $problems = @()
    $scanCredential = $null
    if (-not [string]::IsNullOrWhiteSpace($ScanFilePath)) {
        if (Test-Path -LiteralPath $ScanFilePath -PathType Leaf) {
            try { $scanCredential = Get-Content -LiteralPath $ScanFilePath -Raw -Encoding UTF8 | ConvertFrom-Json }
            catch { $problems += "quality_scan: -QualityScanFile is not valid JSON: $($_.Exception.Message)" }
        }
        else {
            $problems += "quality_scan: -QualityScanFile not found: $ScanFilePath"
        }
    }
    $problems += @(Invoke-RoleHandoffGate -Roles $exitRoles -GatePayload @{ scenario = 'chain'; quality_scan = $scanCredential; citations = $null })
    return $problems
}

function Invoke-SetRoute {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }

    if ($TaskId -lt 1)                 { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($To)) { Write-ErrorResult "MISSING_TO" "-To is required (e.g. DEV or CTO+UX)" 1 }

    $task = $null
    $taskIndex = -1
    for ($i = 0; $i -lt $data.tasks.Count; $i++) {
        if ([int]$data.tasks[$i].id -eq $TaskId) { $task = $data.tasks[$i]; $taskIndex = $i; break }
    }
    if ($null -eq $task) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $owners = Parse-OwnersString $To
    if ($owners.Count -eq 0) { Write-ErrorResult "INVALID_TO" "-To parsed to empty array" 1 }

    # --- phase-model routing (references/phase-model.md §5.1) ---
    # Explicit -Phase  : atomic phase switch/rollback — validate -To ⊆ PhaseRoles[-Phase].
    # Absent -Phase    : phase-internal narrowing — validate -To ⊆ PhaseRoles[current phase];
    #                    leaving the current whitelist means a phase switch -> SET_PHASE_REQUIRED.
    # Legacy (phase=null): conservative degrade — no whitelist check, phase stays null
    #                    (never inferred here; `migrate` is the designated filler), EXCEPT
    #                    ambiguous sets (QA spans DESIGN/VERIFY) which demand -Phase.
    # Codes, messages and check order live verbatim in the phase helpers above.
    $curPhase = Get-PhaseOrNull $task.phase
    if (-not [string]::IsNullOrWhiteSpace($Phase)) {
        $newPhase = Test-ExplicitPhase $owners $Phase "To" " (whitelist hard constraint)"
    }
    elseif ($null -ne $curPhase) {
        Test-PhaseInternalNarrowing $owners $curPhase
        $newPhase = $curPhase
    }
    else {
        $newPhase = Get-LegacyRoutePhase $owners
    }

    # --- unified role handoff gate (dev-quality-prescan-gate) ---
    # Fixed gate BEFORE any write: a rejected handoff leaves task.json byte-
    # identical (zero residue). Exit-role set = currentOwners - To; the gate
    # dispatches per role via the registry, unregistered roles no-op. When DEV
    # exits, -QualityScanFile (the quality_scan credential JSON) is mandatory —
    # a DEV that marks its own work complete must carry the scan evidence.
    $gateProblems = @(Invoke-SetRouteHandoffGate -Task $task -Owners $owners -ScanFilePath $QualityScanFile)
    if ($gateProblems.Count -gt 0) {
        Write-ErrorResult "HANDOFF_GATE_REJECTED" "Role handoff gate rejected this routing — nothing written. Problems: $($gateProblems -join '; '). Fix (DEV): run code-metrics.cmd -Command scan on the PowerShell change set (exit code 0 required), write the quality_scan credential JSON (full form: tool/base/files/thresholds/threshold_source/violation_count/exit_code; skip form: skip+reason when no PowerShell file changed), then retry with -QualityScanFile <path>. Protocol: rdd-dev/references/execution-rules.md" 1
    }

    $data.tasks[$taskIndex].currentOwners = $owners
    $data.tasks[$taskIndex].phase = $newPhase
    if ($task.lifecycle -eq "completed") { $data.tasks[$taskIndex].lifecycle = "active" }
    Sync-TaskClaims -Tasks $data.tasks

    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{
        success = $true
        data    = @{
            taskId        = $TaskId
            currentOwners = $owners
            phase         = $newPhase
            lifecycle     = $data.tasks[$taskIndex].lifecycle
        }
    }
}

# --- add-design ---

function Invoke-AddDesign {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }

    if ($TaskId -lt 1)                           { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($DesignPath)) { Write-ErrorResult "MISSING_DESIGN_PATH" "-Path is required (design doc path)" 1 }

    $task = $null
    $taskIndex = -1
    for ($i = 0; $i -lt $data.tasks.Count; $i++) {
        if ([int]$data.tasks[$i].id -eq $TaskId) { $task = $data.tasks[$i]; $taskIndex = $i; break }
    }
    if ($null -eq $task) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $designDocs = @($task.designDocs)
    $found = $false
    for ($i = 0; $i -lt $designDocs.Count; $i++) {
        if ($designDocs[$i].path -eq $DesignPath) {
            $designDocs[$i].status = "ready"
            $found = $true
            break
        }
    }
    if (-not $found) {
        $designDocs += @{ path = $DesignPath; status = "ready" }
    }

    $data.tasks[$taskIndex].designDocs = $designDocs

    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{
        success = $true
        data    = @{
            taskId    = $TaskId
            designDocs = $designDocs
            added     = $true
        }
    }
}

# --- reject ---

# Session roles addressable by the start-role carrier (its ValidateSet) -- a
# -To outside this set cannot receive a session delivery and keeps the
# current behavior (manual handoff).
$script:RejectSessionRoles = @("PM", "CTO", "UX", "DEV", "QA", "EVAL", "PSE", "PLANNER", "AUDITOR")

function Invoke-StartRoleCarrier {
    # Spawn start-role.cmd as the reject delivery carrier (design decision #2:
    # the投递载波 is the SAME public CLI the bridge's Invoke-StartRolePush uses
    # (delivery-bridge.ps1 L1641-1694) -- -ExistingSessionId reuse branch,
    # -Appendix tail and prompt-failed semantics all come single-sourced; this
    # file never re-implements the RPC). EAP-relaxed spawn mirroring bridge
    # Invoke-EngineCli (L537-557): PS 5.1 turns native stderr lines into
    # NativeCommandError records under ErrorActionPreference=Stop.
    param([string[]]$ArgList)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $output = $null
    $exitCode = 0
    try {
        $output = & (Join-Path $PSScriptRoot "start-role.cmd") @ArgList 2>$null
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    return @{ exit = $exitCode; text = (($output | Out-String).Trim()) }
}

function Write-DeliveryNotice {
    # Delivery narration goes to STDERR: rdd-flow's stdout is the
    # machine-parseable JSON result (this CLI's whole output model), and a
    # child powershell's Write-Host lands on the captured stdout pipe —
    # mixing narration there breaks every `| ConvertFrom-Json` caller. The
    # actionable long texts (cap refusal / pointer-failure guidance) ALSO
    # ride the JSON (delivery.notice) so programmatic callers lose nothing;
    # stderr keeps them visible for interactive in-session agents.
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
}

function Invoke-RejectFallbackCreate {
    # Dead/unknown-anchor branch of Invoke-RejectDelivery: safe auto-fallback
    # to a fresh session via the -NoReuse carrier (the replacement re-anchors
    # with a reset reentry count -- 设计 落盘时机: 新建会话回退时重锚并清零).
    # A dead anchor BYPASSES the cap: the budget guards a LIVE session's
    # context, and the replacement session resets the count anyway.
    param([string]$ArchivePath, [int]$TaskIdNum, [string]$TargetRole, [string]$TaskJsonPath, $Live)
    Write-DeliveryNotice "[!] 原会话不可达（liveness=$($Live.liveness)：$($Live.reason)）——自动回退开新会话（新会话重新锚定并清零重入计数）。"
    $spawn = Invoke-StartRoleCarrier -ArgList @("-Role", $TargetRole, "-TaskId", "$TaskIdNum", "-TaskJson", $TaskJsonPath, "-NoReuse")
    if ($spawn.exit -ne 0) {
        Write-DeliveryNotice "[x] 回退新建失败（start-role 退出码 $($spawn.exit)）——路由已写好，送信按现状人工回退。"
        Write-DeliveryNotice "[!] 人工回退命令：start-role.cmd -Role $TargetRole -TaskId $TaskIdNum -TaskJson $TaskJsonPath -NoReuse"
        return @{ state = "spawn-failed"; reason = "fallback create exited $($spawn.exit)"; error = $spawn.text }
    }
    $reRead = Read-SessionAnchors -ArchivePath $ArchivePath
    $newEntry = Get-SessionAnchorEntry -Anchors $reRead.data -TaskIdNum $TaskIdNum -RoleName $TargetRole
    $newSid = if ($null -ne $newEntry) { $newEntry.sessionId } else { "" }
    Write-DeliveryNotice "[+] 已回退为 $TargetRole 开新会话（sessionId: $newSid）并重新锚定——指针已送达，新会话照常开工。"
    return @{ state = "new-session"; reason = "original session not alive (liveness=$($Live.liveness): $($Live.reason))"; sessionId = $newSid; reentries = 0 }
}

function Invoke-RejectReusePush {
    # Alive-and-under-cap branch of Invoke-RejectDelivery: ONE reuse delivery
    # through the -ExistingSessionId/-Appendix carrier. Pointer-class failure
    # discipline (design 硬约束 ②): a failed prompt onto the alive original
    # session NEVER auto-creates a replacement (the original may consume the
    # first delivery late -- the redo task would run twice); manual
    # two-choice only. The carrier's reuse branch ticks the count on success
    # (投递失败不计数); this side re-reads for the authoritative number.
    param([string]$ArchivePath, [int]$TaskIdNum, [string]$TargetRole, [string]$FromRole, [string]$ReasonText, [string]$TaskJsonPath, [string]$ArchiveRel, $Entry, [int]$ReentryMax)
    $appendix = "【打回重做】$FromRole 打回本任务。理由：$ReasonText。本会话已保有本任务全部上下文——第一动作重新认领：rdd-flow.cmd -Command claim -Role $TargetRole -TaskId $TaskIdNum -Archive $ArchiveRel（打回时认领已自动释放）；随后在原上下文内直接续修（无需重读已读文档/代码），完成后照常自测并按 4 步硬流程推进路由。"
    $spawn = Invoke-StartRoleCarrier -ArgList @("-Role", $TargetRole, "-TaskId", "$TaskIdNum", "-TaskJson", $TaskJsonPath, "-ExistingSessionId", $Entry.sessionId, "-Appendix", $appendix)
    if ($spawn.exit -ne 0) {
        $guidance = Get-ReusePointerFailureGuidance -Context @{
            role = $TargetRole; task_id = $TaskIdNum; task_json = $TaskJsonPath
            session_id = $Entry.sessionId; appendix_hint = " -Appendix `"$appendix`"" }
        Write-DeliveryNotice "[x] 复用投递失败（原会话探活为活但指针投递失败）——按 pointer 类失败纪律不自动新建，防原会话晚到消费+新会话重复处理。"
        Write-DeliveryNotice $guidance
        return @{ state = "pointer-failed"; sessionId = $Entry.sessionId; reentries = [int]$Entry.reentries; reentryMax = $ReentryMax; error = $spawn.text; notice = $guidance }
    }
    $reRead = Read-SessionAnchors -ArchivePath $ArchivePath
    $reEntry = Get-SessionAnchorEntry -Anchors $reRead.data -TaskIdNum $TaskIdNum -RoleName $TargetRole
    $newCount = if ($null -ne $reEntry) { [int]$reEntry.reentries } else { ([int]$Entry.reentries) + 1 }
    Write-DeliveryNotice "[+] 重做指针已投回 $TargetRole 的原会话（sessionId: $($Entry.sessionId)，重入计数 $newCount/$ReentryMax）——原会话在原上下文内直接续修，无需重读文档。"
    return @{ state = "reused"; sessionId = $Entry.sessionId; reentries = $newCount; reentryMax = $ReentryMax }
}

function Invoke-RejectDelivery {
    # dsh reject delivery (single-point-session-reuse) -- THREE states (design
    # 变更地图): reused (redo pointer back into the alive original session) /
    # new-session (original dead-or-unknown -> auto fallback create + reason;
    # no anchor -> CURRENT behavior, manual handoff) / capped (four-exit
    # adjudication point, no delivery). HARD ORDER (design 发现的问题 ①): the
    # route write has ALREADY succeeded in Invoke-Reject -- this branch is
    # best-effort, never rolls back, never blocks. Verdict order (决策 #5 B):
    # liveness FIRST (pre-delivery verdict), cap only on a LIVE anchor.
    param([string]$ArchivePath, [int]$TaskIdNum, [string]$TargetRole, [string]$FromRole, [string]$ReasonText, [string]$RejectTrail, [string]$RequirementRel)

    $taskJsonPath = Get-TaskJsonPath -ArchivePath $ArchivePath
    $archiveRel = Get-RelativePath $ArchivePath

    # (0) target must be a session role -- anything else keeps current behavior.
    if ($script:RejectSessionRoles -notcontains $TargetRole) {
        Write-DeliveryNotice "[i] 打回目标 '$TargetRole' 不在会话角色面（start-role 角色枚举），跳过自动送信——按现状手动交接。"
        return @{ state = "skipped"; reason = "target role not a session role: $TargetRole" }
    }

    # (1) anchor resolution: NO anchor = current behavior (bridged runs anchor
    # nothing on this sidecar -- reuse gate writes anchors only on non-bridge
    # calls; R7 zero-impact relies on this identity).
    $anchorRead = Read-SessionAnchors -ArchivePath $ArchivePath
    $entry = Get-SessionAnchorEntry -Anchors $anchorRead.data -TaskIdNum $TaskIdNum -RoleName $TargetRole
    if ($null -eq $entry) {
        Write-DeliveryNotice "[i] 无会话锚点（task $TaskIdNum × $TargetRole）：原会话未经单点复用流程建立（或属桥接 run），按现状手动交接——start-role.cmd -Role $TargetRole -TaskId $TaskIdNum -TaskJson $taskJsonPath（dsh 下新会话将自动锚定，此后打回可自动投回）。"
        return @{ state = "no-anchor"; reason = "no session anchor for task x role" }
    }
    $reentryMax = Get-EffectiveReentryMax -Anchors $anchorRead.data -TaskIdNum $TaskIdNum

    # (2) liveness verdict -> dead/unknown safely degrades to a fresh session.
    $live = Get-SessionLivenessProbe -SessionId $entry.sessionId -RepoRoot $repoRoot
    if ($live.liveness -ne "alive") {
        return (Invoke-RejectFallbackCreate -ArchivePath $ArchivePath -TaskIdNum $TaskIdNum -TargetRole $TargetRole -TaskJsonPath $taskJsonPath -Live $live)
    }

    # (3) alive but capped -> adjudication point (four exits, copyable
    # commands; no delivery, no auto-new -- R8: 触顶=裁决点非硬停).
    if (([int]$entry.reentries + 1) -gt $reentryMax) {
        $refusal = Get-ReentryCapRefusal -Context @{
            task_id = $TaskIdNum; role = $TargetRole; reentries = [int]$entry.reentries; reentry_max = $reentryMax
            archive_rel = $archiveRel; task_json = $taskJsonPath; requirement_rel = $RequirementRel; reject_trail = $RejectTrail }
        Write-DeliveryNotice ""
        Write-DeliveryNotice $refusal
        return @{ state = "capped"; sessionId = $entry.sessionId; reentries = [int]$entry.reentries; reentryMax = $reentryMax; notice = $refusal }
    }

    # (4) alive + under cap -> reuse delivery (appendix rides the carrier).
    return (Invoke-RejectReusePush -ArchivePath $ArchivePath -TaskIdNum $TaskIdNum -TargetRole $TargetRole -FromRole $FromRole -ReasonText $ReasonText -TaskJsonPath $taskJsonPath -ArchiveRel $archiveRel -Entry $entry -ReentryMax $reentryMax)
}

function Invoke-RejectDeliveryTail {
    # Reject's best-effort delivery tail (single-point-session-reuse). Returns
    # the delivery result hashtable, or $null on non-dsh backends -- the JSON
    # then stays byte-for-byte identical to the pre-feature shape (R6, no
    # delivery key at all). dsh detection mirrors start-role's
    # Resolve-RuntimeMode chain (RDD_RUNTIME=app wins, then DSH_WEB_URL).
    param([string]$ArchivePath, [int]$TaskIdNum, [string]$ToRole, [string]$FromRole, [string]$ReasonText, $TaskRow)
    $isDshDelivery = ($env:RDD_RUNTIME -ne "app") -and (-not [string]::IsNullOrWhiteSpace($env:DSH_WEB_URL))
    if (-not $isDshDelivery) { return $null }
    if (-not $script:SessionReuseLibLoaded) {
        Write-DeliveryNotice "[!] session-reuse 公共库缺失（lib/session-reuse.ps1），跳过自动送信——路由已写好，按现状手动交接。"
        return @{ state = "skipped"; reason = "session-reuse library missing" }
    }
    try {
        return (Invoke-RejectDelivery -ArchivePath $ArchivePath -TaskIdNum $TaskIdNum -TargetRole $ToRole -FromRole $FromRole -ReasonText $ReasonText -RejectTrail ([string]$TaskRow.remark) -RequirementRel ([string]$TaskRow.requirement))
    }
    catch {
        # best-effort tail: a delivery crash must never surface as a reject
        # failure (the route write in the caller has already succeeded).
        Write-DeliveryNotice "[!] 打回送信分支异常（$($_.Exception.Message)）——路由已写好，按现状手动交接。"
        return @{ state = "error"; reason = [string]$_.Exception.Message }
    }
}

function Invoke-Reject {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }

    if ($TaskId -lt 1)                   { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($From)) { Write-ErrorResult "MISSING_FROM" "-From is required (rejecting role)" 1 }
    if ([string]::IsNullOrWhiteSpace($To))   { Write-ErrorResult "MISSING_TO" "-To is required (rejected-to role)" 1 }
    if ([string]::IsNullOrWhiteSpace($Reason)) { Write-ErrorResult "MISSING_REASON" "-Reason is required" 1 }

    $task = $null
    $taskIndex = -1
    for ($i = 0; $i -lt $data.tasks.Count; $i++) {
        if ([int]$data.tasks[$i].id -eq $TaskId) { $task = $data.tasks[$i]; $taskIndex = $i; break }
    }
    if ($null -eq $task) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $data.tasks[$taskIndex].currentOwners = @($To)
    # phase-model: owners are wholesale-rewritten here — re-derive phase from the
    # target (write-time rule) so the whitelist invariant survives the rejection
    # hop. See Update-PhaseFromOwners above for the full decision record.
    $data.tasks[$taskIndex].phase = Update-PhaseFromOwners (Get-PhaseOrNull $task.phase) @($To)
    $rejectSummary = "$From 打回 $To：$Reason"
    if ([string]::IsNullOrWhiteSpace($task.remark) -or $task.remark -eq "-") {
        $data.tasks[$taskIndex].remark = $rejectSummary
    }
    else {
        $data.tasks[$taskIndex].remark = "$($task.remark) | $rejectSummary"
    }
    Sync-TaskClaims -Tasks $data.tasks

    # ROUTE WRITE FIRST (design hard order ①): the routing truth is persisted
    # before any delivery attempt; everything below is best-effort and never
    # rolls back or blocks this command.
    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    # --- dsh delivery branch (single-point-session-reuse) --------------------
    # Non-dsh backends (CLI/Plus) keep byte-for-byte current behavior: no
    # delivery key, no spawn (R6). The tail helper returns $null on non-dsh.
    $delivery = Invoke-RejectDeliveryTail -ArchivePath $ArchivePath -TaskIdNum $TaskId -ToRole $To -FromRole $From -ReasonText $Reason -TaskRow $data.tasks[$taskIndex]

    $resultData = @{
        taskId       = $TaskId
        currentOwners = @($To)
        phase        = $data.tasks[$taskIndex].phase
        rejectedBy   = $From
        rejectedTo   = $To
        remark       = $data.tasks[$taskIndex].remark
    }
    if ($null -ne $delivery) { $resultData.delivery = $delivery }

    return @{
        success = $true
        data    = $resultData
    }
}

# --- reentry (single-point-session-reuse) --------------------------------------

function Get-ReentryAnchorRows {
    # Anchor rows for the task's status view + exempt validation: one row per
    # anchored role (role/sessionId/reentries/anchoredAt) + whether the task
    # carries an explicit task-level reentryMax override.
    param($Anchors, [int]$TaskIdNum)
    $rows = @()
    $hasExplicitMax = $false
    $taskKey = "$TaskIdNum"
    if ($Anchors.Contains($taskKey) -and $null -ne $Anchors[$taskKey] -and ($Anchors[$taskKey] -is [System.Collections.IDictionary])) {
        $taskEntry = $Anchors[$taskKey]
        if ($taskEntry.Contains("reentryMax") -and $null -ne $taskEntry["reentryMax"]) { $hasExplicitMax = $true }
        if ($taskEntry.Contains("roles") -and $null -ne $taskEntry["roles"] -and ($taskEntry["roles"] -is [System.Collections.IDictionary])) {
            foreach ($roleName in @($taskEntry["roles"].Keys)) {
                $e = Get-SessionAnchorEntry -Anchors $Anchors -TaskIdNum $TaskIdNum -RoleName $roleName
                if ($null -ne $e) { $rows += @{ role = $roleName; sessionId = $e.sessionId; reentries = [int]$e.reentries; anchoredAt = $e.anchoredAt } }
            }
        }
    }
    return @{ rows = $rows; hasExplicitMax = $hasExplicitMax }
}

function Invoke-ReentryRaiseAction {
    # Adjudication exit ④ (raise-only numeric bump). Validations fail loud
    # BEFORE any write; the sidecar reentryMax is the operative change, the
    # decisions.jsonl append rides along (advisory at the caller).
    param([string]$ArchivePath, [int]$TaskIdNum, $Anchors, [int]$CurrentMax, [int]$RaiseToNum, [string]$Verdict)
    if ($RaiseToNum -le $CurrentMax) {
        Write-ErrorResult "REENTRY_RAISE_ONLY" "raise-only: -RaiseTo $RaiseToNum must be strictly greater than the current effective max $CurrentMax (只增不减, R8)" 1
    }
    $null = Set-TaskReentryMax -Anchors $Anchors -TaskIdNum $TaskIdNum -Max $RaiseToNum
    $write = Write-SessionAnchors -ArchivePath $ArchivePath -Data $Anchors
    if (-not $write.ok) { Write-ErrorResult "ANCHORS_WRITE_FAILED" "session-anchors.json write failed: $($write.error)" 1 }
    $ledger = Add-ReentryDecisionEntry -ArchivePath $ArchivePath -Action "raise" -TaskIdNum $TaskIdNum -DecisionText "reentry cap raised: $CurrentMax -> $RaiseToNum (task $TaskIdNum)" -ReasonText $Verdict -UserVerdict $Verdict -ReentryMaxAfter $RaiseToNum
    return @{ action = "raise"; newMax = $RaiseToNum; ledger = $ledger }
}

function Invoke-ReentryExemptAction {
    # Adjudication exit ③ (one-shot exemption): grant exactly ONE more reentry
    # (reentryMax := max role reentries + 1); only valid AT the cap.
    param([string]$ArchivePath, [int]$TaskIdNum, $Anchors, [int]$CurrentMax, $Rows, [string]$Verdict)
    if ($Rows.Count -eq 0) {
        Write-ErrorResult "REENTRY_EXEMPT_INVALID" "no session anchors for TaskId $TaskIdNum -- nothing to exempt (anchors appear after the first start-role dsh handoff)" 1
    }
    $maxReentries = 0
    foreach ($r in $Rows) { if ([int]$r.reentries -gt $maxReentries) { $maxReentries = [int]$r.reentries } }
    if (($maxReentries + 1) -le $CurrentMax) {
        Write-ErrorResult "REENTRY_EXEMPT_NOT_CAPPED" "task $TaskIdNum is not capped (max role reentries $maxReentries, effective max $CurrentMax) -- exemption applies only at the adjudication point" 1
    }
    $newMax = $maxReentries + 1
    $null = Set-TaskReentryMax -Anchors $Anchors -TaskIdNum $TaskIdNum -Max $newMax
    $write = Write-SessionAnchors -ArchivePath $ArchivePath -Data $Anchors
    if (-not $write.ok) { Write-ErrorResult "ANCHORS_WRITE_FAILED" "session-anchors.json write failed: $($write.error)" 1 }
    $ledger = Add-ReentryDecisionEntry -ArchivePath $ArchivePath -Action "exempt" -TaskIdNum $TaskIdNum -DecisionText "reentry cap exempted for one more reentry: $CurrentMax -> $newMax (task $TaskIdNum)" -ReasonText $Verdict -UserVerdict $Verdict -ReentryMaxAfter $newMax
    return @{ action = "exempt"; newMax = $newMax; ledger = $ledger }
}

function Get-ReentryStatusResult {
    # Read-only status view for the reentry command (no action flags, no
    # -UserVerdict needed): effective max + its source + one row per anchored
    # role.
    param([int]$TaskIdNum, [int]$CurrentMax, $RowsInfo)
    return @{
        success = $true
        data    = @{
            type       = "rdd-task-reentry-status"
            taskId     = $TaskIdNum
            reentryMax = $CurrentMax
            maxSource  = $(if ($RowsInfo.hasExplicitMax) { "task-level override" } else { "engine default ($script:SessionReuseDefaultReentryMax)" })
            roles      = $RowsInfo.rows
        }
    }
}

function Invoke-Reentry {
    # Reentry-cap management subcommand (design decision #7/#10): status view
    # (no action flags), raise-only -RaiseTo, or one-shot -Exempt; every
    # mutation REQUIRES -UserVerdict and lands in the archive's decisions.jsonl
    # (kind=reentry_verdict, decider=user) via the bridge-mirrored lock+append
    # chain. The sidecar reentryMax is the operative change; the ledger append
    # is advisory (a ledger failure warns, never fails the command).
    param([string]$ArchivePath)

    if (-not $script:SessionReuseLibLoaded) {
        Write-ErrorResult "REUSE_LIB_MISSING" "lib/session-reuse.ps1 not found next to this script -- the reentry command requires the session-reuse library." 1
    }

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }
    if ($TaskId -lt 1)   { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }
    $task = Find-TaskById -Tasks $data.tasks -Id $TaskId
    if ($null -eq $task) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $anchorRead = Read-SessionAnchors -ArchivePath $ArchivePath
    $currentMax = Get-EffectiveReentryMax -Anchors $anchorRead.data -TaskIdNum $TaskId
    $rowsInfo = Get-ReentryAnchorRows -Anchors $anchorRead.data -TaskIdNum $TaskId

    # --- status view (read-only): no action flags, no -UserVerdict needed ---
    if (-not $Exempt -and $RaiseTo -lt 1) {
        return (Get-ReentryStatusResult -TaskIdNum $TaskId -CurrentMax $currentMax -RowsInfo $rowsInfo)
    }

    # --- mutation gate: verdict required, actions mutually exclusive ---------
    if ([string]::IsNullOrWhiteSpace($UserVerdict)) {
        Write-ErrorResult "MISSING_USER_VERDICT" "-UserVerdict is required for every reentry mutation (adjudication lands in decisions.jsonl, decider=user)" 1
    }
    if ($Exempt -and $RaiseTo -ge 1) {
        Write-ErrorResult "REENTRY_ACTION_CONFLICT" "-Exempt and -RaiseTo are mutually exclusive (pick one adjudication exit)" 1
    }

    if ($RaiseTo -ge 1) {
        $result2 = Invoke-ReentryRaiseAction -ArchivePath $ArchivePath -TaskIdNum $TaskId -Anchors $anchorRead.data -CurrentMax $currentMax -RaiseToNum $RaiseTo -Verdict $UserVerdict
    }
    else {
        $result2 = Invoke-ReentryExemptAction -ArchivePath $ArchivePath -TaskIdNum $TaskId -Anchors $anchorRead.data -CurrentMax $currentMax -Rows $rowsInfo.rows -Verdict $UserVerdict
    }

    $ledgerEntry = $null
    if ($result2.ledger -is [System.Collections.IDictionary] -and -not ($result2.ledger.Contains("failed") -and [bool]$result2.ledger["failed"])) {
        $ledgerEntry = $result2.ledger["entry"]
    }
    else {
        Write-Host "[!] 裁决入账失败（advisory）：$([string]$result2.ledger['error'])——配额变更已生效，账本缺此条记录" -ForegroundColor Yellow
    }

    return @{
        success = $true
        data    = @{
            type        = "rdd-task-reentry"
            taskId      = $TaskId
            action      = $result2.action
            previousMax = $currentMax
            reentryMax  = $result2.newMax
            userVerdict = $UserVerdict
            ledgerEntry = $ledgerEntry
        }
    }
}

# --- complete / reopen / deprecate ---

function Invoke-Complete {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }
    if ($TaskId -lt 1)   { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }

    $taskIndex = -1
    for ($i = 0; $i -lt $data.tasks.Count; $i++) {
        if ([int]$data.tasks[$i].id -eq $TaskId) { $taskIndex = $i; break }
    }
    if ($taskIndex -lt 0) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    # phase-model invariant: terminal lifecycle => phase=null (生死与推进正交).
    $data.tasks[$taskIndex].lifecycle = "completed"
    $data.tasks[$taskIndex].phase = $null
    Sync-TaskClaims -Tasks $data.tasks
    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{ success = $true; data = @{ taskId = $TaskId; lifecycle = "completed"; phase = $null } }
}

function Invoke-Reopen {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }
    if ($TaskId -lt 1)   { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($To)) { Write-ErrorResult "MISSING_TO" "-To is required (role to reopen to)" 1 }

    $taskIndex = -1
    for ($i = 0; $i -lt $data.tasks.Count; $i++) {
        if ([int]$data.tasks[$i].id -eq $TaskId) { $taskIndex = $i; break }
    }
    if ($taskIndex -lt 0) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $reopenOwners = Parse-OwnersString $To
    # phase-model: reopen re-initializes phase from the target owner set (write-time
    # rule — ["QA"] -> VERIFY); a spanning set degrades to null (legacy unconstrained)
    # rather than blocking the recovery path.
    $reopenPhase = Get-PhaseFromOwners $reopenOwners
    $data.tasks[$taskIndex].lifecycle = "active"
    $data.tasks[$taskIndex].currentOwners = $reopenOwners
    $data.tasks[$taskIndex].phase = $(if ($reopenPhase -ne "") { $reopenPhase } else { $null })
    Sync-TaskClaims -Tasks $data.tasks
    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{ success = $true; data = @{ taskId = $TaskId; lifecycle = "active"; currentOwners = $data.tasks[$taskIndex].currentOwners; phase = $data.tasks[$taskIndex].phase } }
}

function Invoke-Deprecate {
    param([string]$ArchivePath)

    $data = Read-TaskJsonEditable -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found." 1 }
    if ($TaskId -lt 1)   { Write-ErrorResult "MISSING_TASK_ID" "-TaskId is required" 1 }

    $taskIndex = -1
    for ($i = 0; $i -lt $data.tasks.Count; $i++) {
        if ([int]$data.tasks[$i].id -eq $TaskId) { $taskIndex = $i; break }
    }
    if ($taskIndex -lt 0) { Write-ErrorResult "TASK_NOT_FOUND" "TaskId $TaskId not found" 1 }

    $data.tasks[$taskIndex].lifecycle = "deprecated"
    $data.tasks[$taskIndex].phase = $null
    Sync-TaskClaims -Tasks $data.tasks
    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{ success = $true; data = @{ taskId = $TaskId; lifecycle = "deprecated"; phase = $null } }
}

# --- check ---

function Invoke-Check {
    param([string]$ArchivePath)

    $data = Read-TaskJson -ArchivePath $ArchivePath
    if ($null -eq $data) { Write-ErrorResult "TASK_JSON_NOT_FOUND" "task.json not found. Use 'init' to create one." 1 }

    $issues = @()
    $validRoles = @("PM", "CTO", "UX", "DEV", "QA")
    $validLifecycle = @("active", "deprecated", "completed")
    $validStatus = @("pending", "ready")

    foreach ($t in $data.tasks) {
        $taskId = if ($t.id) { [int]$t.id } else { 0 }
        $taskLabel = "Task $taskId"

        if (-not $t.title) { $issues += "${taskLabel}: missing title" }
        if (-not $t.requirement) { $issues += "${taskLabel}: missing requirement path" }
        else {
            $reqAbs = Join-Path $ArchivePath $t.requirement
            if (-not (Test-Path -LiteralPath $reqAbs -PathType Leaf)) {
                $issues += "${taskLabel}: requirement file not found: $($t.requirement)"
            }
        }

        if (-not $t.currentOwners -and $t.lifecycle -ne "completed") {
            $issues += "${taskLabel}: currentOwners is empty but lifecycle is not 'completed'"
        }
        if ($t.currentOwners) {
            foreach ($o in $t.currentOwners) {
                if ($validRoles -notcontains $o) {
                    $issues += "${taskLabel}: invalid owner '$o' (expected one of: $($validRoles -join ', '))"
                }
            }
        }

        if ($t.lifecycle -and $validLifecycle -notcontains $t.lifecycle) {
            $issues += "${taskLabel}: invalid lifecycle '$($t.lifecycle)' (expected one of: $($validLifecycle -join ', '))"
        }

        # --- phase-model checks (references/phase-model.md §8) — Get-TaskPhaseIssues ---
        # phase=null on an ACTIVE task is the legacy conservative degrade (no issue);
        # whenever a phase IS stored, enum + whitelist + lifecycle invariants apply.
        $issues += @(Get-TaskPhaseIssues -Task $t -TaskLabel $taskLabel -ValidRoles $validRoles)

        if ($t.designDocs) {
            foreach ($d in $t.designDocs) {
                if ($validStatus -notcontains $d.status) {
                    $issues += "${taskLabel}: invalid designDoc status '$($d.status)' for $($d.path)"
                }
                if ($d.status -eq "ready") {
                    $docAbs = Join-Path $ArchivePath $d.path
                    if (-not (Test-Path -LiteralPath $docAbs -PathType Leaf)) {
                        $issues += "${taskLabel}: designDoc marked ready but file not found: $($d.path)"
                    }
                }
            }
        }

        if ($t.currentWorker) {
            $seenWorkerRoles = @()
            foreach ($w in @($t.currentWorker)) {
                if ($null -eq $w) { continue }
                if ($w -is [System.Collections.IDictionary]) { $workerKeys = @($w.Keys) }
                else { $workerKeys = @($w.PSObject.Properties | ForEach-Object { $_.Name }) }
                if ($workerKeys.Count -ne 1) {
                    $issues += "${taskLabel}: currentWorker entry must be a single {role: time} object, got $($workerKeys.Count) keys"
                    continue
                }
                $workerRole = [string]$workerKeys[0]
                if ($validRoles -notcontains $workerRole) {
                    $issues += "${taskLabel}: invalid currentWorker role '$workerRole' (expected one of: $($validRoles -join ', '))"
                    continue
                }
                if ($seenWorkerRoles -contains $workerRole) {
                    $issues += "${taskLabel}: duplicate currentWorker entry for role '$workerRole'"
                }
                else {
                    $seenWorkerRoles += $workerRole
                }
                if ($w -is [System.Collections.IDictionary]) { $claimedTime = [string]$w[$workerRole] }
                else { $claimedTime = [string]$w.$workerRole }
                if ([string]::IsNullOrWhiteSpace($claimedTime)) {
                    $issues += "${taskLabel}: currentWorker entry for role '$workerRole' has empty claim time"
                }
            }
        }
    }

    return @{
        success = $true
        data    = @{
            type        = "rdd-task-check"
            archive     = $data.archive
            taskCount   = @($data.tasks).Count
            issueCount  = $issues.Count
            issues      = $issues
        }
    }
}

# --- migrate ---

function Invoke-Migrate {
    param([string]$ArchivePath)

    if (Test-TaskJsonExists -ArchivePath $ArchivePath) {
        Write-ErrorResult "TASK_JSON_EXISTS" "task.json already exists. Delete it first if you want to re-migrate." 1
    }

    $taskMdPath = Get-TaskMdPath $ArchivePath
    if (-not (Test-Path -LiteralPath $taskMdPath -PathType Leaf)) {
        Write-ErrorResult "TASK_MD_NOT_FOUND" "task.md not found in archive: $ArchivePath" 1
    }

    $taskContent = Read-TextFile $taskMdPath
    $rows = Parse-MarkdownTable -Lines ($taskContent -split "\r?\n") -RequiredHeader "当前责任人"
    if ($rows.Count -eq 0) {
        Write-ErrorResult "ROUTE_TABLE_NOT_FOUND" "No route overview table with 当前责任人 was found in task.md" 2
    }

    $cleanTasks = @()
    $nextId = 1
    foreach ($row in $rows) {
        $ownerCell = Clean-Cell $row."当前责任人"
        $designCell = Clean-Cell $row."关联设计文档"

        $lifecycle = "active"
        $owners = @()
        if ($ownerCell -ieq "已完成") {
            $lifecycle = "completed"
        }
        else {
            $owners = Parse-OwnersString $ownerCell
        }

        $designDocs = @()
        if ($designCell -and $designCell -ne "-") {
            $parts = $designCell -split "\+"
            foreach ($part in $parts) {
                $trimmed = $part.Trim()
                $isPending = $false
                if ($trimmed -match '\(待产出\)') {
                    $isPending = $true
                    $trimmed = ($trimmed -replace '\s*\(待产出\)\s*', '').Trim()
                }
                if ($trimmed) {
                    $designDocs += @{ path = $trimmed; status = if ($isPending) { "pending" } else { "ready" } }
                }
            }
        }

        $remarkValue = Clean-Cell $row."备注"
        if ($remarkValue -eq "-") { $remarkValue = "" }

        # phase-model: write-time initialization for migrated rows (terminal rows
        # carry null by invariant; a spanning set degrades to null, conservative).
        $migPhase = ""
        if ($lifecycle -eq "active") { $migPhase = Get-PhaseFromOwners $owners }
        $cleanTasks += @{
            id            = $nextId
            title         = Clean-Cell $row."需求"
            requirement   = Clean-Cell $row."需求文件"
            currentOwners = $owners
            phase         = $(if ($migPhase -ne "") { $migPhase } else { $null })
            designDocs    = $designDocs
            currentWorker = @()
            remark        = $remarkValue
            lifecycle     = $lifecycle
        }
        $nextId++
    }

    $archiveName = Split-Path $ArchivePath -Leaf
    $data = @{ version = 1; archive = $archiveName; tasks = $cleanTasks }
    Write-TaskJson -ArchivePath $ArchivePath -Data $data

    return @{
        success = $true
        data    = @{
            migrated = $true
            archive  = $archiveName
            path     = (Get-RelativePath (Get-TaskJsonPath $ArchivePath))
            taskCount = $cleanTasks.Count
        }
    }
}

# === Command dispatch ===

# version：输出 version + engineRoot（安装器自检 / 诊断用）。
# 必须先于归档解析——该命令不依赖 git 仓库与 .rdd/changes 归档。
if ($Command -eq "version") {
    $engineRoot = Split-Path -Parent $PSScriptRoot
    $pkgPath = Join-Path $engineRoot "package.json"
    $engineVersion = "unknown"
    if (Test-Path -LiteralPath $pkgPath) {
        try { $engineVersion = (Get-Content -LiteralPath $pkgPath -Raw -Encoding UTF8 | ConvertFrom-Json).version } catch { }
    }
    ConvertTo-PortableJson @{
        success = $true
        data    = @{ version = $engineVersion; engineRoot = $engineRoot }
    } -Depth 4
    return
}

$archivePath = Resolve-ArchivePath $Archive

switch ($Command) {
    "handoff" {
        $result = Build-Handoff -ArchivePath $archivePath -TargetRole $Role
        $output = if ($Format -eq "markdown") { Convert-HandoffToMarkdown $result } else { ConvertTo-PortableJson $result -Depth 12 }
        Write-FlowOutput -Output $output -OutFilePath $OutFile
    }
    "validate" {
        $result = Build-Handoff -ArchivePath $archivePath -TargetRole $Role
        $output = ConvertTo-PortableJson @{
            success = $true
            data = @{
                archive = $result.data.archive
                role = $Role
                taskCount = $result.data.tasks.Count
                ignoredCount = $result.data.ignored.Count
                warningCount = $result.data.warnings.Count
                warnings = $result.data.warnings
            }
        } -Depth 8
        Write-FlowOutput -Output $output -OutFilePath $OutFile
    }
    "next" {
        $result = Build-NextFlow -ArchivePath $archivePath
        $output = if ($Format -eq "markdown") { Convert-NextToMarkdown $result } else { ConvertTo-PortableJson $result -Depth 12 }
        Write-FlowOutput -Output $output -OutFilePath $OutFile
    }
    "start" {
        $result = Build-StartGuide -ArchivePath $archivePath -TargetRole $Role
        $output = if ($Format -eq "markdown") { Convert-StartToMarkdown $result } else { ConvertTo-PortableJson $result -Depth 14 }
        Write-FlowOutput -Output $output -OutFilePath $OutFile
    }
    "show" {
        $filterRole = if ($PSBoundParameters.ContainsKey('Role')) { $Role } else { "" }
        $result = Invoke-Show -ArchivePath $archivePath -FilterRole $filterRole
        ConvertTo-PortableJson $result -Depth 8
    }
    "claim" {
        $result = Invoke-Claim -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 12
    }
    "init" {
        $result = Invoke-Init -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "add-task" {
        $result = Invoke-AddTask -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "set-route" {
        $result = Invoke-SetRoute -ArchivePath $ArchivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "add-design" {
        $result = Invoke-AddDesign -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "reject" {
        $result = Invoke-Reject -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "reentry" {
        $result = Invoke-Reentry -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 8
    }
    "complete" {
        $result = Invoke-Complete -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "reopen" {
        $result = Invoke-Reopen -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "deprecate" {
        $result = Invoke-Deprecate -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
    "check" {
        $result = Invoke-Check -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 8
    }
    "migrate" {
        $result = Invoke-Migrate -ArchivePath $archivePath
        ConvertTo-PortableJson $result -Depth 6
    }
}
