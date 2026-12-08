# openspec-sync.ps1 -- one-way CodeRDD -> OpenSpec export CLI (engine 6th CLI class)
#
# Projects one CodeRDD archive into OpenSpec change artifacts. This is an
# anti-corruption layer on purpose: the two models never bleed into each other,
# every conversion rule lives in this one file, and the router scripts
# (rdd-flow / delivery-bridge / start-role) stay untouched -- requirement #1 of
# archive 2026-11-26-openspec-one-way-sync, acceptance 1-10.
#
# Command set:
#   enable      write .rdd/openspec/config.json (project switch) + localize .rdd/
#   disable     write enabled=false back (a refusal is remembered)
#   stage       archive -> archive-local staging area
#               (.rdd/changes/archive/<x>/openspec/, mirrors the change layout)
#   publish     staging -> openspec/changes/<short name>/ (pure copy) + validate
#   sync-tasks  task.json lifecycle -> tasks.md checkboxes (staging + published)
#   archive     explicit only: prerequisite gates, immutable confirmation, then
#               "openspec archive <name> -y"
#
# Write-face ownership: PM/CTO never write openspec/ directly. Roles edit the
# archive-local staging area; this CLI is the only writer of openspec/ -- the
# same "engine writes, roles only call the CLI" shape as task.json. The openspec
# CLI itself is an OPTIONAL dependency: when it is absent every file is still
# produced, validate/archive are skipped with an explicit line, exit stays 0.
#
# Interface, config schema, mapping tables, capability naming, delta defaults,
# overwrite policy and the error-code glossary: single source is
# rdd-engine/references/openspec-sync-guide.md (requirement #2 reads the command
# interface from that file).
#
# Exit codes (rdd-flow layering): 0 success (CLI-absent degradation included) /
# 1 invocation, guard and validation refusal / 2 environment error (openspec CLI
# present but not launchable) / 3 data corruption (task.json unparsable).
# validate/archive CLI exit codes pass through unchanged (CLI exit 0 while the
# verdict failed -> 1). Every outcome emits exactly one JSON envelope on stdout:
# {success,data} or {success:false,error:{code,message}}. Messages stay pure
# ASCII because this CLI travels the Windows cmd arg chain
# (docs/code-quality.md section 6.4); the Chinese explanations are in the guide.
#
# Usage:
#   openspec-sync.cmd -Command enable [-PublishConfirm:$false]
#   openspec-sync.cmd -Command stage   -Archive <name|abs path> [-RefreshSpecs]
#   openspec-sync.cmd -Command publish -Archive <...> [-DryRun] [-Force] [-Confirmed]
#   openspec-sync.cmd -Command sync-tasks -Archive <...>
#   openspec-sync.cmd -Command archive -Archive <...> [-SkipValidate] [-Confirmed]

[CmdletBinding()]
param(
    [string]$Command,
    [string]$Archive,
    # Deliberately a string: `-PublishConfirm:$false` reaches a -File invocation
    # as the literal text "$false", and a [bool] parameter cannot bind it.
    [string]$PublishConfirm = '',
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Confirmed,
    [switch]$RefreshSpecs,
    [switch]$SkipValidate
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = New-Object System.Text.UTF8Encoding($false)

# Resolve-RepoRoot - project-root location chain (git-optional; protocol source:
# rdd-engine/references/engine-location.md, "Project-root location chain"). The
# explicit RDD_PROJECT_ROOT override (link 1) is also what lets the QA contract
# suite point every command at a throwaway project root.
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

# === Constants (single source for the values documented in the guide) ===

$script:ConfigSchema = "rdd-openspec/1"
$script:DefaultOpenspecRoot = "openspec"
$script:DefaultCapabilityNaming = "requirement-file"
$script:DefaultOverwritePolicy = "skip"
$script:PhaseOrder = @("REQ", "DESIGN", "IMPL", "VERIFY")
$script:GitignoreBegin = "# >>> coderdd openspec-sync >>>"
$script:GitignoreEnd = "# <<< coderdd openspec-sync <<<"
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# === JSON envelope ===

function ConvertTo-PortableJson {
    param($Object, [int]$Depth = 6)
    return ($Object | ConvertTo-Json -Depth $Depth -Compress)
}

function Write-ResultEnvelope {
    param($Data)
    [Console]::Out.WriteLine((ConvertTo-PortableJson @{ success = $true; data = $Data }))
    exit 0
}

function Write-ErrorResult {
    param([string]$Code, [string]$Message, [int]$ExitCode = 1)
    [Console]::Out.WriteLine((ConvertTo-PortableJson @{ success = $false; error = @{ code = $Code; message = $Message } } -Depth 3))
    exit $ExitCode
}

# === Text IO (produced .md/.json are always UTF-8 WITHOUT BOM and LF-only: a
# BOM would poison the leading "# title" line, CRLF would break byte-identical
# re-runs -- requirement AC-4/AC-7 idempotency) ===

function Read-TextFile {
    param([string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { return $text.Substring(1) }
    return $text
}

function Write-TextFile {
    param([string]$Path, [string]$Text)
    $directory = Split-Path -Parent $Path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $normalized = ($Text -replace "`r`n", "`n") -replace "`r", "`n"
    [System.IO.File]::WriteAllText($Path, $normalized, $script:Utf8NoBom)
}

function ConvertTo-RelativeDisplay {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetFullPath($repoRoot).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    if ($full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return ($full.Substring($root.Length) -replace '\\', '/')
    }
    return ($full -replace '\\', '/')
}

# === Configuration (.rdd/openspec/config.json, schema rdd-openspec/1) ===
# Read side: a missing key falls back to its default, unknown keys round-trip
# untouched (later requirements extend this file without breaking readers).
# Missing file / enabled=false / corrupt JSON are the SAME outcome -- treated as
# "not enabled" (fail-safe): a broken config must never silently enable writes.

function Get-ConfigPath { return (Join-Path $repoRoot ".rdd/openspec/config.json") }

function New-DefaultConfig {
    return [ordered]@{
        schema           = $script:ConfigSchema
        enabled          = $false
        publishConfirm   = $true
        capabilityNaming = $script:DefaultCapabilityNaming
        overwritePolicy  = $script:DefaultOverwritePolicy
        openspecRoot     = $script:DefaultOpenspecRoot
        excludeArchives  = @()
    }
}

function ConvertTo-ConfigBool {
    param($Value, [bool]$Default)
    if ($Value -is [bool]) { return $Value }
    if ($null -eq $Value) { return $Default }
    # A -File invocation hands "$false" over verbatim, so the leading sigil is
    # part of the literal text and must be dropped before comparison.
    $text = ([string]$Value).Trim().ToLowerInvariant().TrimStart([char]'$')
    if ($text -eq "true" -or $text -eq "1" -or $text -eq "yes") { return $true }
    if ($text -eq "false" -or $text -eq "0" -or $text -eq "no") { return $false }
    return $Default
}

function Complete-SyncConfig {
    param([System.Collections.IDictionary]$Data)
    $defaults = New-DefaultConfig
    foreach ($key in @($defaults.Keys)) {
        if (-not $Data.Contains($key)) { $Data[$key] = $defaults[$key] }
    }
}

function Read-SyncConfig {
    $path = Get-ConfigPath
    $data = New-DefaultConfig
    $result = @{ exists = $false; valid = $false; path = $path; data = $data }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $result }
    $result.exists = $true
    $parsed = $null
    try { $parsed = Read-TextFile $path | ConvertFrom-Json } catch { return $result }
    if ($null -eq $parsed -or $parsed -isnot [System.Management.Automation.PSCustomObject]) { return $result }
    foreach ($property in $parsed.PSObject.Properties) { $data[$property.Name] = $property.Value }
    Complete-SyncConfig $data
    $data["enabled"] = ConvertTo-ConfigBool $data["enabled"] $false
    $data["publishConfirm"] = ConvertTo-ConfigBool $data["publishConfirm"] $true
    $result.valid = $true
    return $result
}

function Save-SyncConfig {
    param([System.Collections.IDictionary]$Data)
    $json = $Data | ConvertTo-Json -Depth 8
    Write-TextFile (Get-ConfigPath) ($json.TrimEnd() + "`n")
}

function Copy-SyncConfigData {
    param([System.Collections.IDictionary]$Source)
    $data = New-DefaultConfig
    if ($null -ne $Source) {
        foreach ($key in @($Source.Keys)) { $data[$key] = $Source[$key] }
    }
    return $data
}

function Get-OpenSpecRootPath {
    param($SyncConfig)
    $relative = [string]$SyncConfig.data["openspecRoot"]
    if ([string]::IsNullOrWhiteSpace($relative)) { $relative = $script:DefaultOpenspecRoot }
    if ([System.IO.Path]::IsPathRooted($relative)) { return $relative }
    return (Join-Path $repoRoot $relative)
}

# === Guards (all of them run BEFORE any write; any failure = zero files) ===

function Write-DisabledError {
    param([string]$Reason)
    Write-ErrorResult "SYNC_DISABLED" ("openspec sync is not enabled for this project (" + $Reason + "). Run: openspec-sync.cmd -Command enable to switch it on") 1
}

function Assert-SyncEnabled {
    $config = Read-SyncConfig
    if (-not $config.exists) { Write-DisabledError "no .rdd/openspec/config.json" }
    if (-not $config.valid) {
        Write-ErrorResult "CONFIG_INVALID" "openspec sync config .rdd/openspec/config.json is not valid JSON; treated as not enabled (fail-safe). Fix the file or re-run: openspec-sync.cmd -Command enable" 1
    }
    if (-not [bool]$config.data["enabled"]) { Write-DisabledError "enabled=false" }
    return $config
}

function Resolve-ArchiveContext {
    param([string]$ArchiveValue)
    if ([string]::IsNullOrWhiteSpace($ArchiveValue)) {
        Write-ErrorResult "MISSING_ARCHIVE" "-Archive is required for this command (archive directory name or absolute path)" 1
    }
    $candidates = @()
    if ([System.IO.Path]::IsPathRooted($ArchiveValue)) {
        $candidates += $ArchiveValue
    } else {
        $candidates += (Join-Path (Join-Path $repoRoot ".rdd/changes/archive") $ArchiveValue)
        $candidates += (Join-Path $repoRoot $ArchiveValue)
    }
    $resolved = $null
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Container) { $resolved = $candidate; break }
    }
    if (-not $resolved) {
        Write-ErrorResult "ARCHIVE_NOT_FOUND" ("archive not found: " + $ArchiveValue + " (looked under .rdd/changes/archive)") 1
    }
    $full = (Resolve-Path -LiteralPath $resolved).Path.TrimEnd('\', '/')
    return @{ path = $full; name = (Split-Path -Leaf $full) }
}

function Read-ArchiveTasks {
    param([string]$ArchivePath)
    $taskPath = Join-Path $ArchivePath "task.json"
    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) {
        Write-ErrorResult "TASK_JSON_INVALID" ("task.json not found in archive: " + $ArchivePath) 3
    }
    $parsed = $null
    try { $parsed = Read-TextFile $taskPath | ConvertFrom-Json } catch {
        Write-ErrorResult "TASK_JSON_INVALID" ("task.json is not valid JSON: " + $_.Exception.Message) 3
    }
    if ($null -eq $parsed -or $null -eq $parsed.tasks) {
        Write-ErrorResult "TASK_JSON_INVALID" "task.json carries no tasks array" 3
    }
    return @($parsed.tasks)
}

function Get-ArchiveShortName {
    param([string]$ArchiveName)
    return ($ArchiveName -replace '^\d{4}-\d{2}-\d{2}-', '')
}

function Assert-ArchiveNotExcluded {
    param($Config, [string]$ArchiveName)
    $excluded = @($Config.data["excludeArchives"])
    if ($excluded -contains $ArchiveName) {
        Write-ErrorResult "ARCHIVE_EXCLUDED" ("archive is excluded by .rdd/openspec/config.json excludeArchives: " + $ArchiveName) 1
    }
}

# === Markdown source parsing (overview / requirement files) ===

function Read-MarkdownSections {
    param([string]$Text)
    $title = "Untitled"
    $sections = @()
    $current = $null
    foreach ($line in @($Text -split "`r?`n")) {
        if ($line -match '^#\s+(.+?)\s*$') {
            if ($title -eq "Untitled") { $title = $Matches[1] }
            continue
        }
        if ($line -match '^##\s+(.+?)\s*$') {
            if ($null -ne $current) { $sections += $current }
            $current = @{ heading = $Matches[1]; lines = @() }
            continue
        }
        if ($null -ne $current) { $current.lines += $line }
    }
    if ($null -ne $current) { $sections += $current }
    return @{ title = $title; sections = $sections }
}

function Get-MarkdownSection {
    param($Sections, [string]$Needle)
    foreach ($section in @($Sections.sections)) {
        if ($section.heading.Contains($Needle)) { return $section }
    }
    return $null
}

function Trim-BlankLines {
    param([array]$Lines)
    $start = 0
    $end = $Lines.Count - 1
    while ($start -le $end -and [string]::IsNullOrWhiteSpace($Lines[$start])) { $start++ }
    while ($end -ge $start -and [string]::IsNullOrWhiteSpace($Lines[$end])) { $end-- }
    if ($start -gt $end) { return @() }
    return @($Lines[$start..$end])
}

function New-SectionBlock {
    param($Sections, [string]$Needle)
    $section = Get-MarkdownSection $Sections $Needle
    if ($null -eq $section) {
        return ("### " + $Needle + "`n`n_(no matching section in requirements/overview.md)_")
    }
    $body = Trim-BlankLines @($section.lines)
    return ("### " + $section.heading + "`n`n" + (($body -join "`n").TrimEnd()))
}

# proposal.md: whole-section搬移 from overview.md. Why / What Changes are
# unconditional -- openspec validate --strict requires both headings even when
# the source archive predates them (a placeholder line keeps the skeleton valid).
function New-ProposalMarkdown {
    param([string]$OverviewText)
    $sections = Read-MarkdownSections $OverviewText
    $lines = @(
        ("# " + $sections.title), "",
        "## Why", "",
        (New-SectionBlock $sections "背景"), "",
        "## What Changes", "",
        (New-SectionBlock $sections "需求全貌"), "",
        (New-SectionBlock $sections "需求索引"), "",
        "## Constraints", "",
        (New-SectionBlock $sections "关键约束")
    )
    return ((($lines -join "`n").TrimEnd()) + "`n")
}

# === tasks.md (engine-owned projection of task.json) ===

function Get-TaskTitle {
    param($Task)
    $title = [string]$Task.title
    if ([string]::IsNullOrWhiteSpace($title)) { return ("task " + [string]$Task.id) }
    return $title.Trim()
}

function Get-TaskSectionKey {
    param($Task)
    $phase = [string]$Task.phase
    if (-not [string]::IsNullOrWhiteSpace($phase)) { return $phase.Trim() }
    $owners = @($Task.currentOwners | Where-Object { $_ } | ForEach-Object { [string]$_ })
    if ($owners.Count -gt 0) { return (($owners | Sort-Object) -join "+") }
    return "UNASSIGNED"
}

function Group-TasksBySection {
    param([array]$Tasks)
    $byKey = [ordered]@{}
    foreach ($task in $Tasks) {
        $key = Get-TaskSectionKey $task
        if (-not $byKey.Contains($key)) { $byKey[$key] = @() }
        $byKey[$key] = @($byKey[$key]) + @($task)
    }
    $groups = @()
    foreach ($phase in $script:PhaseOrder) {
        if ($byKey.Contains($phase)) { $groups += @{ key = $phase; tasks = @($byKey[$phase] | Sort-Object { [int]$_.id }) } }
    }
    foreach ($key in @($byKey.Keys | Where-Object { $script:PhaseOrder -notcontains $_ } | Sort-Object)) {
        $groups += @{ key = [string]$key; tasks = @($byKey[$key] | Sort-Object { [int]$_.id }) }
    }
    return $groups
}

function New-TasksMarkdown {
    param([array]$Tasks)
    $groups = @(Group-TasksBySection $Tasks)
    $lines = @("# Tasks", "")
    $sectionNumber = 0
    foreach ($group in $groups) {
        $sectionNumber++
        $lines += ("## " + $sectionNumber + ". " + $group.key)
        $lines += ""
        $itemNumber = 0
        foreach ($task in $group.tasks) {
            $itemNumber++
            $box = if ([string]$task.lifecycle -eq "completed") { "[x]" } else { "[ ]" }
            $owners = @($task.currentOwners | Where-Object { $_ } | ForEach-Object { [string]$_ })
            $ownerText = if ($owners.Count -gt 0) { $owners -join ", " } else { "unassigned" }
            # The leading number is a POSITION projection (group.item), never
            # task.id: openspec validate --strict rejects a task whose leading
            # number points at another group ("Task 2.2 is under group 1"). The
            # stable identity stays in task.json -- a phase migration renumbers.
            $lines += ("- " + $box + " " + $sectionNumber + "." + $itemNumber + " " + (Get-TaskTitle $task) + " - owner: " + $ownerText)
        }
        $lines += ""
    }
    return ((($lines -join "`n").TrimEnd()) + "`n")
}

function Save-TasksMarkdown {
    param([string]$StageRoot, [array]$Tasks)
    $markdown = New-TasksMarkdown $Tasks
    Write-TextFile (Join-Path $StageRoot "tasks.md") $markdown
    return $markdown
}

# === spec skeletons (requirement file -> specs/<capability>/spec.md) ===

function Get-CapabilityTargets {
    param([array]$Tasks)
    $targets = [ordered]@{}
    foreach ($task in $Tasks) {
        $relative = [string]$task.requirement
        if ([string]::IsNullOrWhiteSpace($relative)) { continue }
        $fileName = Split-Path -Leaf ($relative -replace '\\', '/').Replace('/', '\')
        if ($fileName -ieq "overview.md") { continue }
        $capability = [System.IO.Path]::GetFileNameWithoutExtension($fileName)
        if (-not $targets.Contains($capability)) { $targets[$capability] = $relative }
    }
    return $targets
}

function Read-RequirementDocument {
    param([string]$Text)
    $title = "Requirement"
    $description = ""
    $rawAcceptance = @()
    $inAcceptance = $false
    foreach ($line in @($Text -split "`r?`n")) {
        if ($title -eq "Requirement" -and $line -match '^#\s+(.+?)\s*$') { $title = $Matches[1]; continue }
        if ($line -match '^- \*\*(描述|Desc)\*\*\s*[：:]\s*(.+)$') { $description = $Matches[2].Trim(); $inAcceptance = $false; continue }
        if ($line -match '^- \*\*验收标准\*\*\s*[：:]?\s*(.*)$') {
            $inAcceptance = $true
            if ($Matches[1].Trim()) { $rawAcceptance += $Matches[1].Trim() }
            continue
        }
        if ($line -match '^#{1,6}\s') { $inAcceptance = $false; continue }
        if ($line -match '^- \*\*') { $inAcceptance = $false; continue }
        if ($inAcceptance) { $rawAcceptance += $line }
    }
    return @{ title = $title; description = $description; acceptance = @(ConvertTo-AcceptanceItems $rawAcceptance) }
}

function ConvertTo-AcceptanceItems {
    param([array]$RawLines)
    $items = @()
    $current = $null
    foreach ($line in $RawLines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^\s*(\d+)\s*[\.、：:]\s*(.+)$') {
            if ($null -ne $current) { $items += $current }
            $current = @{ number = $Matches[1]; text = $Matches[2].Trim() }
            continue
        }
        if ($null -ne $current -and $line -match '^\s+\S') {
            $current.text = ($current.text + " " + $line.Trim())
        }
    }
    if ($null -ne $current) { $items += $current }
    return $items
}

function Get-FirstSentence {
    param([string]$Text)
    $trimmed = $Text.Trim()
    foreach ($marker in @("。", ". ")) {
        $index = $trimmed.IndexOf($marker, [System.StringComparison]::Ordinal)
        if ($index -gt 0) { return $trimmed.Substring(0, $index + $marker.Length).Trim() }
    }
    return $trimmed
}

function New-RequirementStatement {
    param([string]$Description)
    if ([string]::IsNullOrWhiteSpace($Description)) { return "The system SHALL implement this requirement." }
    $sentence = Get-FirstSentence $Description
    if ($sentence -match 'SHALL') { return $sentence }
    return ("The system SHALL: " + $sentence)
}

function Trim-LeadingPunctuation {
    param([string]$Text)
    return $Text.TrimStart([char[]]@('，', ',', '：', ':', '；', ';', ' '))
}

# Heuristic WHEN/THEN split: the first trigger boundary ("XX时" or "XX后，") ends
# the WHEN clause. An unsplittable criterion still yields a valid Scenario with
# a generic trigger -- strict validate only requires both fields to be present.
function Split-AcceptanceScenario {
    param([string]$Text)
    $trimmed = $Text.Trim()
    $index = $trimmed.IndexOf([char]'时')
    if ($index -gt 1 -and $index -lt ($trimmed.Length - 1)) {
        return @{ when = $trimmed.Substring(0, $index + 1); then = (Trim-LeadingPunctuation $trimmed.Substring($index + 1)) }
    }
    $marker = [string]'后，'
    $markerIndex = $trimmed.IndexOf($marker, [System.StringComparison]::Ordinal)
    if ($markerIndex -gt 1 -and $markerIndex -lt ($trimmed.Length - $marker.Length)) {
        return @{ when = $trimmed.Substring(0, $markerIndex + $marker.Length); then = (Trim-LeadingPunctuation $trimmed.Substring($markerIndex + $marker.Length)) }
    }
    return @{ when = "the operator performs the operation described in this scenario"; then = $trimmed }
}

function New-SpecMarkdown {
    param([string]$Capability, [string]$RequirementPath)
    $parsed = Read-RequirementDocument (Read-TextFile $RequirementPath)
    $warnings = @()
    $lines = @(("# " + $Capability), "", "## ADDED Requirements", "")
    if ($parsed.acceptance.Count -eq 0) {
        $warnings += ("WARNING: requirement " + $Capability + " has no acceptance criteria; the ADDED Requirements section stays empty and openspec validate --strict will fail until a Requirement is written")
        $lines += ("<!-- TODO: no acceptance criteria found in " + (Split-Path -Leaf $RequirementPath) + " -->")
    } else {
        $lines += ("### Requirement: " + $parsed.title)
        $lines += ""
        $lines += (New-RequirementStatement $parsed.description)
        foreach ($item in $parsed.acceptance) {
            $scenario = Split-AcceptanceScenario $item.text
            $lines += ""
            $lines += ("#### Scenario: 验收标准 " + $item.number)
            $lines += ""
            $lines += ("- **WHEN** " + $scenario.when)
            $lines += ("- **THEN** " + $scenario.then)
        }
    }
    return @{ text = ((($lines -join "`n").TrimEnd()) + "`n"); warnings = $warnings }
}

function Write-SpecFiles {
    param($Config, $Context, [array]$Tasks)
    $result = @{ written = @(); skipped = @(); warnings = @() }
    $targets = Get-CapabilityTargets $Tasks
    foreach ($capability in @($targets.Keys)) {
        $relative = [string]$targets[$capability]
        $requirementPath = Join-Path $Context.path ($relative -replace '/', '\')
        if (-not (Test-Path -LiteralPath $requirementPath -PathType Leaf)) {
            $result.warnings += ("WARNING: requirement file missing for capability " + $capability + ": " + $relative)
            continue
        }
        $specPath = Join-Path (Join-Path $Context.path "openspec") ("specs/" + $capability + "/spec.md")
        $specExists = Test-Path -LiteralPath $specPath -PathType Leaf
        if ($specExists -and -not $RefreshSpecs) { $result.skipped += $capability; continue }
        if ($specExists) { $result.warnings += ("WARNING: -RefreshSpecs regenerates specs/" + $capability + "/spec.md and will lose any hand-edited content") }
        $built = New-SpecMarkdown -Capability $capability -RequirementPath $requirementPath
        Write-TextFile $specPath $built.text
        $result.written += ("specs/" + $capability + "/spec.md")
        $result.warnings += $built.warnings
    }
    return $result
}

# === design.md (CTO design merge; UX mockups have no OpenSpec counterpart) ===

function Get-DesignDocPaths {
    param([array]$Tasks)
    $main = @()
    $decisions = @()
    foreach ($task in $Tasks) {
        foreach ($doc in @($task.designDocs)) {
            if ($null -eq $doc) { continue }
            if ([string]$doc.status -ne "ready") { continue }
            $relative = ([string]$doc.path) -replace '\\', '/'
            if ([string]::IsNullOrWhiteSpace($relative)) { continue }
            $isDecisions = ($relative -match '(?i)-cto-decisions\.md$')
            if (-not $isDecisions -and $relative -notmatch '(?i)-cto\.md$') { continue }
            if ($isDecisions) { if ($decisions -notcontains $relative) { $decisions += $relative } }
            elseif ($main -notcontains $relative) { $main += $relative }
        }
    }
    return @($main + $decisions)
}

function New-DesignMarkdown {
    param($Context, [array]$Tasks)
    $blocks = @()
    foreach ($relative in @(Get-DesignDocPaths $Tasks)) {
        $absolute = Join-Path $Context.path ($relative -replace '/', '\')
        if (-not (Test-Path -LiteralPath $absolute -PathType Leaf)) { continue }
        $blocks += ("## " + $relative)
        $blocks += ""
        $blocks += ((Read-TextFile $absolute).TrimEnd())
        $blocks += ""
    }
    if ($blocks.Count -eq 0) { return @{ generated = $false; text = "" } }
    $lines = @("# Design", "") + $blocks
    return @{ generated = $true; text = ((($lines -join "`n").TrimEnd()) + "`n") }
}

# === stage ===

function Write-StagingContent {
    param($Context, [array]$Tasks, [string]$OverviewPath)
    $stageRoot = Join-Path $Context.path "openspec"
    $written = @()
    $skipped = @()
    $warnings = @()
    Write-TextFile (Join-Path $stageRoot "proposal.md") (New-ProposalMarkdown (Read-TextFile $OverviewPath))
    $written += "proposal.md"
    $null = Save-TasksMarkdown -StageRoot $stageRoot -Tasks $Tasks
    $written += "tasks.md"
    $design = New-DesignMarkdown -Context $Context -Tasks $Tasks
    if ($design.generated) {
        Write-TextFile (Join-Path $stageRoot "design.md") $design.text
        $written += "design.md"
    }
    $specResult = Write-SpecFiles -Config $null -Context $Context -Tasks $Tasks
    $written += $specResult.written
    $skipped += $specResult.skipped
    $warnings += $specResult.warnings
    return [ordered]@{
        archive     = $Context.name
        archivePath = (ConvertTo-RelativeDisplay $Context.path)
        staging     = (ConvertTo-RelativeDisplay $stageRoot)
        written     = @($written)
        skipped     = @($skipped)
        warnings    = @($warnings)
    }
}

function Invoke-StageCommand {
    $config = Assert-SyncEnabled
    $context = Resolve-ArchiveContext $Archive
    $tasks = Read-ArchiveTasks $context.path
    Assert-ArchiveNotExcluded $config $context.name
    $overviewPath = Join-Path $context.path "requirements/overview.md"
    if (-not (Test-Path -LiteralPath $overviewPath -PathType Leaf)) {
        Write-ErrorResult "OVERVIEW_MISSING" ("archive has no requirements/overview.md; stage needs the overview to build proposal.md: " + $context.path) 1
    }
    Write-ResultEnvelope (Write-StagingContent -Context $context -Tasks $tasks -OverviewPath $overviewPath)
}

# === publish (plan -> pure copy -> validate) ===

function Assert-PublishTargetNotArchived {
    param([string]$OpenSpecRootPath, [string]$ShortName)
    $archivedChanges = Join-Path $OpenSpecRootPath "changes/archive"
    if (-not (Test-Path -LiteralPath $archivedChanges -PathType Container)) { return }
    $hits = @(Get-ChildItem -LiteralPath $archivedChanges -Directory -Force | Where-Object {
        $_.Name -eq $ShortName -or $_.Name -like ("*-" + $ShortName)
    })
    if ($hits.Count -gt 0) {
        Write-ErrorResult "PUBLISH_TARGET_ARCHIVED" ("a change with this name is already archived under openspec/changes/archive/: " + $hits[0].Name + " - archived changes are immutable, publish refuses to overwrite history") 1
    }
}

function New-PublishPlan {
    param([string]$StageRoot, [string]$TargetRoot)
    $entries = @()
    $files = @(Get-ChildItem -LiteralPath $StageRoot -Recurse -File -Force | Sort-Object FullName)
    foreach ($file in $files) {
        $relative = ($file.FullName.Substring($StageRoot.Length).TrimStart('\', '/')) -replace '\\', '/'
        $target = Join-Path $TargetRoot ($relative -replace '/', '\')
        $targetExists = Test-Path -LiteralPath $target -PathType Leaf
        $action = "create"
        # tasks.md is the engine-owned projection and is re-written on every
        # publish (R11); everything else follows the overwrite policy.
        if ($relative -eq "tasks.md") { $action = if ($targetExists) { "overwrite" } else { "create" } }
        elseif ($targetExists) { $action = if ($Force) { "overwrite" } else { "skip" } }
        $entries += [ordered]@{ path = $relative; action = $action; source = $file.FullName; target = $target }
    }
    return $entries
}

function Invoke-PublishPlan {
    param([array]$Plan)
    $result = @{ written = @(); skipped = @(); overwritten = @() }
    foreach ($entry in $Plan) {
        if ($entry.action -eq "skip") { $result.skipped += $entry.path; continue }
        $directory = Split-Path -Parent $entry.target
        if ($directory -and -not (Test-Path -LiteralPath $directory)) {
            New-Item -ItemType Directory -Path $directory -Force | Out-Null
        }
        [System.IO.File]::WriteAllBytes($entry.target, [System.IO.File]::ReadAllBytes($entry.source))
        if ($entry.action -eq "overwrite") { $result.overwritten += $entry.path }
        else { $result.written += $entry.path }
    }
    return $result
}

function Get-OpenspecCliPath {
    # Whitelist suffix lookup: a .ps1 cannot be launched as an executable
    # (docs/code-quality.md section 6.3), so it is never a candidate.
    foreach ($name in @("openspec.cmd", "openspec.exe", "openspec.bat")) {
        $found = Get-Command $name -ErrorAction SilentlyContinue
        if ($found) { return $found.Source }
    }
    return $null
}

function Invoke-OpenspecCli {
    param([string]$CliPath, [string[]]$Arguments, [string]$WorkingDirectory)
    $comspec = [string]$env:ComSpec
    if ([string]::IsNullOrWhiteSpace($comspec)) { $comspec = Join-Path $env:SystemRoot "System32/cmd.exe" }
    $processInfo = New-Object System.Diagnostics.ProcessStartInfo
    $processInfo.FileName = $comspec
    $processInfo.Arguments = '/d /c ""' + $CliPath + '" ' + ($Arguments -join ' ') + '"'
    $processInfo.WorkingDirectory = $WorkingDirectory
    $processInfo.UseShellExecute = $false
    $processInfo.RedirectStandardOutput = $true
    $processInfo.RedirectStandardError = $true
    $processInfo.CreateNoWindow = $true
    $process = $null
    try { $process = [System.Diagnostics.Process]::Start($processInfo) }
    catch { Write-ErrorResult "CLI_LAUNCH_FAILED" ("openspec CLI found at " + $CliPath + " but could not be started: " + $_.Exception.Message) 2 }
    # Both streams are drained asynchronously: reading them in sequence can
    # deadlock when the CLI fills one buffer while we wait on the other.
    $stdoutTask = $process.StandardOutput.ReadToEndAsync()
    $stderrTask = $process.StandardError.ReadToEndAsync()
    $process.WaitForExit()
    $lines = @()
    foreach ($chunk in @($stdoutTask.Result, $stderrTask.Result)) {
        if ([string]::IsNullOrWhiteSpace($chunk)) { continue }
        foreach ($line in @($chunk -split "`r?`n")) {
            if ($line.Trim() -ne "") { $lines += $line.TrimEnd() }
        }
    }
    return @{ exitCode = $process.ExitCode; output = @($lines) }
}

function Invoke-ValidateStrict {
    param([string]$CliPath, [string]$ShortName)
    return (Invoke-OpenspecCli -CliPath $CliPath -Arguments @("validate", $ShortName, "--strict") -WorkingDirectory $repoRoot)
}

function Get-NonZeroExit {
    param([int]$ExitCode)
    if ($ExitCode -gt 0) { return $ExitCode }
    return 1
}

function Invoke-PublishValidate {
    param([string]$CliPath, [string]$ShortName)
    if (-not $CliPath) {
        return @{
            cli      = [ordered]@{ found = $false; path = $null }
            validate = [ordered]@{ skipped = $true; exitCode = $null; output = @() }
            notes    = @("SKIPPED validate / archive (openspec CLI not found on PATH)")
        }
    }
    $result = Invoke-ValidateStrict -CliPath $CliPath -ShortName $ShortName
    if ($result.exitCode -ne 0) {
        Write-ErrorResult "VALIDATE_FAILED" ("openspec validate " + $ShortName + " --strict failed (exit " + $result.exitCode + "): " + ($result.output -join " | ")) (Get-NonZeroExit $result.exitCode)
    }
    return @{
        cli      = [ordered]@{ found = $true; path = $CliPath }
        validate = [ordered]@{ skipped = $false; exitCode = $result.exitCode; output = @($result.output) }
        notes    = @()
    }
}

function Assert-PublishConfirm {
    # publishConfirm is a project decision taken at enable time (R17). A caller
    # that supplies no stdin at all (agent / CI invocation with no pipe) gets no
    # question and no block: it proceeds and the envelope spells that out. A
    # caller that DOES answer "n" is refused -- that is the documented refusal
    # path, and -Confirmed remains the explicit non-interactive way in.
    param([array]$Plan, [string]$ShortName)
    if (-not [bool](Read-SyncConfig).data["publishConfirm"]) { return "" }
    if ($Confirmed) { return "" }
    $summary = (@($Plan | ForEach-Object { $_.action + " " + $_.path }) -join "; ")
    [Console]::Error.WriteLine("About to publish change " + $ShortName + ": " + $summary)
    $answer = Read-ConfirmationAnswer
    if ($null -eq $answer) { return "publish confirmation skipped: no stdin answer was available (pass -Confirmed in non-interactive use)" }
    if ($answer -ne "y" -and $answer -ne "yes") {
        Write-ErrorResult "CONFIRM_REQUIRED" "publish confirmation was not given (answer y or pass -Confirmed); nothing was written" 1
    }
    return ""
}

function Invoke-PublishCommand {
    $config = Assert-SyncEnabled
    $context = Resolve-ArchiveContext $Archive
    $null = Read-ArchiveTasks $context.path
    $stageRoot = Join-Path $context.path "openspec"
    if (-not (Test-Path -LiteralPath $stageRoot -PathType Container)) {
        Write-ErrorResult "STAGING_MISSING" ("staging area not found: " + $stageRoot + " (run -Command stage first)") 1
    }
    $openspecRootPath = Get-OpenSpecRootPath $config
    if (-not (Test-Path -LiteralPath $openspecRootPath -PathType Container)) {
        Write-ErrorResult "OPENSPEC_ROOT_MISSING" ("openspec root not found: " + $openspecRootPath + " (run openspec init in this project first; this command never creates it)") 1
    }
    $shortName = Get-ArchiveShortName $context.name
    Assert-PublishTargetNotArchived $openspecRootPath $shortName
    $targetRoot = Join-Path $openspecRootPath ("changes/" + $shortName)
    $plan = @(New-PublishPlan -StageRoot $stageRoot -TargetRoot $targetRoot)
    if ($DryRun) {
        Write-ResultEnvelope ([ordered]@{
            archive = $context.name; name = $shortName; dryRun = $true
            target  = (ConvertTo-RelativeDisplay $targetRoot); plan = @($plan)
        })
    }
    $confirmNote = Assert-PublishConfirm -Plan $plan -ShortName $shortName
    $applied = Invoke-PublishPlan -Plan $plan
    $validation = Invoke-PublishValidate -CliPath (Get-OpenspecCliPath) -ShortName $shortName
    $notes = @($validation.notes)
    if ($confirmNote) { $notes += $confirmNote }
    Write-ResultEnvelope ([ordered]@{
        archive   = $context.name; name = $shortName; dryRun = $false
        target    = (ConvertTo-RelativeDisplay $targetRoot)
        written   = @($applied.written); skipped = @($applied.skipped); overwritten = @($applied.overwritten)
        cli       = $validation.cli; validate = $validation.validate; notes = @($notes)
    })
}

# === sync-tasks ===

function Invoke-SyncTasksCommand {
    $config = Assert-SyncEnabled
    $context = Resolve-ArchiveContext $Archive
    $tasks = Read-ArchiveTasks $context.path
    $stageRoot = Join-Path $context.path "openspec"
    if (-not (Test-Path -LiteralPath $stageRoot -PathType Container)) {
        Write-ErrorResult "STAGING_MISSING" ("staging area not found: " + $stageRoot + " (run -Command stage first)") 1
    }
    $markdown = Save-TasksMarkdown -StageRoot $stageRoot -Tasks $tasks
    $shortName = Get-ArchiveShortName $context.name
    $publishedDir = Join-Path (Get-OpenSpecRootPath $config) ("changes/" + $shortName)
    $notes = @()
    $publishedUpdated = $false
    if (Test-Path -LiteralPath $publishedDir -PathType Container) {
        Write-TextFile (Join-Path $publishedDir "tasks.md") $markdown
        $publishedUpdated = $true
    } else {
        $notes += ("published copy not found under openspec/changes/" + $shortName + "; only the staging area was updated")
    }
    Write-ResultEnvelope ([ordered]@{
        archive = $context.name; name = $shortName
        staging = (ConvertTo-RelativeDisplay (Join-Path $stageRoot "tasks.md"))
        publishedUpdated = $publishedUpdated; notes = @($notes)
    })
}

# === archive (explicit only; immutable confirmation) ===

function Assert-TasksCompleted {
    param([array]$Tasks)
    $pending = @($Tasks | Where-Object { [string]$_.lifecycle -ne "completed" } |
        ForEach-Object { "#" + [string]$_.id + "(" + [string]$_.lifecycle + ")" })
    if ($pending.Count -eq 0) { return }
    Write-ErrorResult "TASKS_INCOMPLETE" ("archive requires every task lifecycle to be completed; still open: " + ($pending -join ", ")) 1
}

function Assert-ArchiveValidateGate {
    param([string]$CliPath, [string]$ShortName)
    if ($SkipValidate) {
        return [ordered]@{ skipped = $true; exitCode = $null; output = @(); note = "SkipValidate" }
    }
    if (-not $CliPath) {
        Write-ErrorResult "CLI_MISSING" "openspec CLI not found on PATH; re-run with -SkipValidate to archive without validation (nothing was changed)" 1
    }
    $result = Invoke-ValidateStrict -CliPath $CliPath -ShortName $ShortName
    if ($result.exitCode -ne 0) {
        Write-ErrorResult "VALIDATE_FAILED" ("openspec validate " + $ShortName + " --strict failed (exit " + $result.exitCode + "): " + ($result.output -join " | ")) (Get-NonZeroExit $result.exitCode)
    }
    return [ordered]@{ skipped = $false; exitCode = $result.exitCode; output = @($result.output); note = "" }
}

function Read-ConfirmationAnswer {
    # One stdin line, U+FEFF stripped first: a caller that pipes through
    # [Encoding]::UTF8 prepends a preamble, and a BOM-y "y" must not read as a
    # refusal (QA 2026-11-30 lesson). $null means EOF (no answer channel).
    $answer = [Console]::In.ReadLine()
    if ($null -eq $answer) { return $null }
    if ($answer.Length -gt 0 -and $answer[0] -eq [char]0xFEFF) { $answer = $answer.Substring(1) }
    return $answer.Trim().ToLowerInvariant()
}

function Assert-ArchiveConfirmed {
    # archive confirmation is NEVER configurable (R9): -Confirmed or an explicit
    # "y" on stdin, and EOF counts as a refusal.
    param([string]$ShortName, [int]$TaskCount)
    if ($Confirmed) { return }
    [Console]::Error.WriteLine("About to archive openspec change " + $ShortName + " (tasks=" + $TaskCount + "); this is not reversible. Type y to confirm:")
    $answer = Read-ConfirmationAnswer
    if ($null -eq $answer -or ($answer -ne "y" -and $answer -ne "yes")) {
        Write-ErrorResult "CONFIRM_REQUIRED" "archive confirmation was not given (answer y or pass -Confirmed); nothing was changed" 1
    }
}

function Invoke-ArchiveCommand {
    $config = Assert-SyncEnabled
    $context = Resolve-ArchiveContext $Archive
    $tasks = Read-ArchiveTasks $context.path
    $shortName = Get-ArchiveShortName $context.name
    $publishedDir = Join-Path (Get-OpenSpecRootPath $config) ("changes/" + $shortName)
    if (-not (Test-Path -LiteralPath $publishedDir -PathType Container)) {
        Write-ErrorResult "STAGING_MISSING" ("published change not found: " + $publishedDir + " (run -Command publish first)") 1
    }
    Assert-TasksCompleted $tasks
    $cliPath = Get-OpenspecCliPath
    $validation = Assert-ArchiveValidateGate -CliPath $cliPath -ShortName $shortName
    Assert-ArchiveConfirmed -ShortName $shortName -TaskCount $tasks.Count
    if (-not $cliPath) {
        Write-ResultEnvelope ([ordered]@{
            archive = $context.name; name = $shortName; archived = $false
            validate = $validation; cli = [ordered]@{ found = $false; path = $null }
            notes = @("SKIPPED archive (openspec CLI not found on PATH); no files were changed")
        })
    }
    $result = Invoke-OpenspecCli -CliPath $cliPath -Arguments @("archive", $shortName, "-y") -WorkingDirectory $repoRoot
    if ($result.exitCode -ne 0) {
        Write-ErrorResult "CLI_ARCHIVE_FAILED" ("openspec archive " + $shortName + " failed (exit " + $result.exitCode + "): " + ($result.output -join " | ")) (Get-NonZeroExit $result.exitCode)
    }
    Write-ResultEnvelope ([ordered]@{
        archive = $context.name; name = $shortName; archived = $true
        validate = $validation; cli = [ordered]@{ found = $true; path = $cliPath }
        archiveOutput = @($result.output); notes = @()
    })
}

# === enable / disable ===

function Remove-ManagedBlockLines {
    param([array]$Lines)
    $kept = @()
    $inside = $false
    foreach ($line in $Lines) {
        if ($line.Trim() -eq $script:GitignoreBegin) { $inside = $true; continue }
        if ($inside) {
            if ($line.Trim() -eq $script:GitignoreEnd) { $inside = $false }
            continue
        }
        $kept += $line
    }
    return $kept
}

function Trim-BlankLinesArray {
    param([array]$Lines)
    $start = 0
    $end = $Lines.Count - 1
    while ($start -le $end -and [string]::IsNullOrWhiteSpace($Lines[$start])) { $start++ }
    while ($end -ge $start -and [string]::IsNullOrWhiteSpace($Lines[$end])) { $end-- }
    if ($start -gt $end) { return @() }
    return @($Lines[$start..$end])
}

# .rdd/ is localized as a whole: when the team standard is OpenSpec, the CodeRDD
# requirement/design drafts are working papers, not a second spec in the repo
# (user ruling 2026-11-30). The managed block keeps user rules untouched and
# re-runs idempotent.
function Update-GitignoreBlock {
    param([bool]$Removing)
    $path = Join-Path $repoRoot ".rdd/.gitignore"
    $lines = @()
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $lines = @((Read-TextFile $path) -split "`r?`n")
        $lines = @(Remove-ManagedBlockLines $lines)
    }
    if (-not $Removing) { $lines = @($lines) + @($script:GitignoreBegin, "*", $script:GitignoreEnd) }
    $kept = @(Trim-BlankLinesArray $lines)
    if ($Removing -and $kept.Count -eq 0) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
        return [ordered]@{ path = (ConvertTo-RelativeDisplay $path); removed = $true }
    }
    Write-TextFile $path ((($kept -join "`n").TrimEnd()) + "`n")
    return [ordered]@{ path = (ConvertTo-RelativeDisplay $path); removed = $false }
}

function Get-TrackedFilesWarning {
    # The script never touches git: it only reports that the ignore marker
    # cannot untrack what git already tracks. A minimal PATH (no git) is silent.
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return @() }
    $output = @()
    $exitCode = 1
    try {
        $savedPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        Push-Location -LiteralPath $repoRoot
        try {
            $output = @(& git ls-files -- ".rdd" 2>$null)
            $exitCode = $LASTEXITCODE
        } finally { Pop-Location }
        $ErrorActionPreference = $savedPreference
    } catch { return @() }
    if ($exitCode -ne 0) { return @() }
    $count = @($output | Where-Object { $_ -and $_.Trim() -ne "" }).Count
    if ($count -eq 0) { return @() }
    return @("WARNING: " + $count + " file(s) under .rdd are already tracked by git; the local-only marker cannot untrack them (run: git rm -r --cached .rdd)")
}

function Invoke-EnableCommand {
    $config = Read-SyncConfig
    $openspecRootPath = Get-OpenSpecRootPath $config
    if (-not (Test-Path -LiteralPath $openspecRootPath -PathType Container)) {
        Write-ErrorResult "OPENSPEC_ROOT_MISSING" ("openspec/ not found at " + $openspecRootPath + "; run openspec init in this project first (this command never creates it)") 1
    }
    $data = Copy-SyncConfigData $(if ($config.valid) { $config.data } else { $null })
    $confirmValue = ConvertTo-ConfigBool $PublishConfirm $true
    $data["schema"] = $script:ConfigSchema
    $data["enabled"] = $true
    $data["publishConfirm"] = $confirmValue
    Save-SyncConfig $data
    $gitignore = Update-GitignoreBlock -Removing $false
    Write-ResultEnvelope ([ordered]@{
        enabled = $true; publishConfirm = $confirmValue; schema = $script:ConfigSchema
        configPath = (ConvertTo-RelativeDisplay (Get-ConfigPath)); gitignore = $gitignore
        warnings = @(Get-TrackedFilesWarning)
    })
}

function Invoke-DisableCommand {
    $config = Read-SyncConfig
    $data = Copy-SyncConfigData $(if ($config.valid) { $config.data } else { $null })
    $data["schema"] = $script:ConfigSchema
    $data["enabled"] = $false
    Save-SyncConfig $data
    $gitignore = Update-GitignoreBlock -Removing $true
    Write-ResultEnvelope ([ordered]@{
        enabled = $false; configPath = (ConvertTo-RelativeDisplay (Get-ConfigPath)); gitignore = $gitignore
    })
}

# === dispatch ===

$commandName = ([string]$Command).Trim().ToLowerInvariant()
if ($commandName -eq "") {
    Write-ErrorResult "INVALID_COMMAND" "missing -Command; expected one of enable|disable|stage|publish|sync-tasks|archive" 1
} elseif ($commandName -eq "enable") {
    Invoke-EnableCommand
} elseif ($commandName -eq "disable") {
    Invoke-DisableCommand
} elseif ($commandName -eq "stage") {
    Invoke-StageCommand
} elseif ($commandName -eq "publish") {
    Invoke-PublishCommand
} elseif ($commandName -eq "sync-tasks") {
    Invoke-SyncTasksCommand
} elseif ($commandName -eq "archive") {
    Invoke-ArchiveCommand
} else {
    Write-ErrorResult "INVALID_COMMAND" ("unknown -Command: " + $Command + "; expected one of enable|disable|stage|publish|sync-tasks|archive") 1
}