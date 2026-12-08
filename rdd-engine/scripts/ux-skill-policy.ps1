#Requires -Version 5.1
<#
.SYNOPSIS
  ux-skill-policy — 设计 skill 策略读侧 CLI（三态：uninitialized / off / on）。

.DESCRIPTION
  机械判定设计 skill 策略：无策略配置行 = 未初始化；存在且 mode=off/on = 已初始化。
  子命令：Resolve（缺省；Preflight / -Check 别名）、Inventory、Layers。
  输出 JSON（-Json）；退出码 0 判定完成 / 2 on 态必需 skill 缺失（fail-loud）/ 1 用法或内部错误。
  本脚本只读，不写任何文件。契约见 rdd-ux/references/design-skills/README.md。
#>
[CmdletBinding()]
param(
    [ValidateSet('Resolve', 'Preflight', 'Check', 'Inventory', 'Layers')]
    [string]$Command = 'Resolve',
    [string]$Root,
    [switch]$Json,
    [switch]$Preflight,
    [switch]$Check,
    [string]$SignalSkill,
    [string]$OverrideSkill,
    [string]$Skill,
    [string]$Layer,
    [string]$Usage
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

$script:MomentKeys = @('pre_brief', 'during_generation', 'post_generation')
$script:MomentAliases = @{
    pre_brief        = @('pre_brief', 'beforeBrief', 'before_brief', 'preBrief')
    during_generation = @('during_generation', 'duringGeneration', 'during')
    post_generation  = @('post_generation', 'afterGeneration', 'after_generation', 'postGeneration')
}
$script:KnownSchemas = @('ux-design-skill-policy', 'ux-skill-policy/1')

function Get-FullPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    return [System.IO.Path]::GetFullPath($Path)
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

function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{ exists = $false; ok = $false; value = $null; error = "not found: $Path" }
    }
    try {
        $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        $value = $text | ConvertFrom-Json
        return @{ exists = $true; ok = $true; value = $value; error = $null }
    } catch {
        return @{ exists = $true; ok = $false; value = $null; error = $_.Exception.Message }
    }
}

function Write-JsonResult {
    param($Object)
    $Object | ConvertTo-Json -Depth 12
}

function Get-RecordRoot {
    param([string]$ProjectRoot, [string]$ScriptRepo)
    $candidates = @()
    $candidates += (Join-Path $ProjectRoot '.rdd/skills/rdd-ux/references/design-skills')
    $candidates += (Join-Path $ProjectRoot '.agents/skills/rdd-ux/references/design-skills')
    $candidates += (Join-Path $ProjectRoot 'rdd-ux/references/design-skills')
    if (-not [string]::IsNullOrWhiteSpace([string]$env:DSH_HOME)) {
        $candidates += (Join-Path $env:DSH_HOME 'skills/rdd-ux/references/design-skills')
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$env:USERPROFILE)) {
        $candidates += (Join-Path $env:USERPROFILE '.dsh/skills/rdd-ux/references/design-skills')
    }
    if (-not [string]::IsNullOrWhiteSpace($ScriptRepo)) {
        $candidates += (Join-Path $ScriptRepo 'rdd-ux/references/design-skills')
    }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'index.json') -PathType Leaf) { return $c }
    }
    return $null
}

function Get-IndexInfo {
    param([string]$RecordRoot)
    if ([string]::IsNullOrWhiteSpace($RecordRoot)) {
        return @{ available = $false; path = $null; skills = @(); error = 'index.json 不可达（记录解析链未命中）' }
    }
    $path = Join-Path $RecordRoot 'index.json'
    $read = Read-JsonFile $path
    if (-not $read.ok) {
        return @{ available = $false; path = $path; skills = @(); error = $read.error }
    }
    $list = Get-Prop $read.value @('skills', 'inventory', 'entries')
    if ($null -eq $list) { $list = @() }
    return @{ available = $true; path = $path; skills = @($list); error = $null; raw = $read.value }
}

function Get-IndexEntry {
    param($Index, [string]$SkillId)
    if (-not $Index.available) { return $null }
    foreach ($e in @($Index.skills)) {
        if ([string]::Equals([string](Get-Prop $e @('skill', 'id', 'name')), $SkillId, [System.StringComparison]::OrdinalIgnoreCase)) { return $e }
    }
    return $null
}

function Get-RecordInfo {
    param([string]$RecordRoot, $Entry)
    if ($null -eq $Entry) { return @{ ok = $false; path = $null; rules = @(); version = $null; error = 'skill 未登记' } }
    $recordName = [string](Get-Prop $Entry @('record'))
    if ([string]::IsNullOrWhiteSpace($recordName)) { $recordName = ([string](Get-Prop $Entry @('skill'))) + '.json' }
    $path = Join-Path $RecordRoot $recordName
    $read = Read-JsonFile $path
    if (-not $read.ok) { return @{ ok = $false; path = $path; rules = @(); version = $null; error = $read.error } }
    $rules = Get-Prop $read.value @('rules')
    if ($null -eq $rules) { $rules = @() }
    return @{ ok = $true; path = $path; rules = @($rules); version = (Get-Prop $read.value @('ruleset_version', 'version')); error = $null }
}

function Test-KnownSkill {
    param($Index, [string]$RecordRoot, [string]$SkillId)
    if ([string]::IsNullOrWhiteSpace($SkillId) -or $SkillId -eq 'none') { return $true }
    $entry = Get-IndexEntry $Index $SkillId
    if ($null -eq $entry) { return $false }
    return (Get-RecordInfo $RecordRoot $entry).ok
}

function Get-InstallRoot {
    param([string]$ProjectRoot)
    return (Join-Path $ProjectRoot '.rdd/design-skills/installed')
}

function Get-SkillEntryPath {
    param($Entry, [string]$SkillId, [string]$ProjectRoot, [string]$InstallRoot)
    $entryFile = [string](Get-Prop $Entry @('entry'))
    if ([string]::IsNullOrWhiteSpace($entryFile)) { $entryFile = 'SKILL.md' }
    $installPath = [string](Get-Prop $Entry @('install_path'))
    if (-not [string]::IsNullOrWhiteSpace($installPath)) {
        $base = if ([System.IO.Path]::IsPathRooted($installPath)) { $installPath } else { Join-Path $ProjectRoot $installPath }
    } else {
        $base = Join-Path $InstallRoot $SkillId
    }
    return (Join-Path $base $entryFile)
}

function Get-LockInfo {
    param([string]$LockPath)
    $read = Read-JsonFile $LockPath
    if (-not $read.ok) { return @{ skills = @{} } }
    $skills = Get-Prop $read.value @('skills')
    $map = @{}
    if ($skills) {
        if ($skills -is [System.Collections.IDictionary]) {
            foreach ($k in @($skills.Keys)) { $map[[string]$k] = $skills[$k] }
        } else {
            foreach ($p in @($skills.PSObject.Properties)) { $map[[string]$p.Name] = $p.Value }
        }
    }
    return @{ skills = $map }
}

function Build-SkillViews {
    param($Index, [string]$RecordRoot, [string]$ProjectRoot, [string]$InstallRoot, $Lock)
    $out = @()
    foreach ($e in @($Index.skills)) {
        $id = [string](Get-Prop $e @('skill', 'id'))
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $record = Get-RecordInfo $RecordRoot $e
        $expected = Get-SkillEntryPath $e $id $ProjectRoot $InstallRoot
        $lockEntry = Get-Prop $Lock.skills $id
        $lockRef = [string](Get-Prop $lockEntry @('pinned_ref'))
        $pin = [string](Get-Prop $e @('pinned_ref'))
        $installPath = [string](Get-Prop $e @('install_path'))
        $recipe = @{
            source     = [string](Get-Prop $e @('source'))
            pinned_ref = $pin
            subpath    = [string](Get-Prop $e @('subpath'))
            entry      = [string](Get-Prop $e @('entry'))
        }
        $out += @{
            skill           = $id
            name            = [string](Get-Prop $e @('name'))
            installed       = (Test-Path -LiteralPath $expected -PathType Leaf)
            install_path    = $installPath
            path            = $expected
            entry           = $recipe.entry
            pinned_ref      = $pin
            lock_ref        = $lockRef
            match           = (-not [string]::IsNullOrWhiteSpace($pin)) -and ($pin -eq $lockRef)
            layered         = $record.ok
            record          = $record.path
            ruleset_version = [string](Get-Prop $e @('ruleset_version'))
            moments         = @(Get-Prop $e @('moments'))
            install_cmd     = [string](Get-Prop $e @('install_cmd'))
            recipe          = $recipe
        }
    }
    return $out
}

function Get-PolicyState {
    param([string]$PolicyPath)
    $read = Read-JsonFile $PolicyPath
    if (-not $read.exists) {
        return @{ state = 'uninitialized'; degraded = $false; notice = ''; policy = $null; error = $null }
    }
    if (-not $read.ok) {
        return @{ state = 'off'; degraded = $true; notice = "策略文件解析失败：$($read.error)"; policy = $null; error = $read.error }
    }
    $schema = Get-Prop $read.value @('$schema', 'schema')
    if ($null -ne $schema -and ($script:KnownSchemas -notcontains [string]$schema)) {
        return @{ state = 'off'; degraded = $true; notice = "策略文件 schema 非法：$schema（期望 ux-design-skill-policy）"; policy = $null; error = 'schema' }
    }
    $mode = [string](Get-Prop $read.value @('mode'))
    if ($mode -ne 'off' -and $mode -ne 'on') {
        return @{ state = 'off'; degraded = $true; notice = "策略文件 mode 缺失或非法：'$mode'（期望 off|on）"; policy = $null; error = 'mode' }
    }
    if ($mode -eq 'off') {
        return @{ state = 'off'; degraded = $false; notice = ''; policy = $read.value; error = $null }
    }
    return @{ state = 'on'; degraded = $false; notice = ''; policy = $read.value; error = $null }
}

function Get-MomentValue {
    param($Moments, [string]$Moment)
    $aliases = $script:MomentAliases[$Moment]
    $value = Get-Prop $Moments $aliases
    if ($null -eq $value) { return $null }
    return ([string]$value).Trim()
}

function Get-ConfiguredMoments {
    param($Policy)
    $momentsRaw = Get-Prop $Policy @('moments', 'slots', 'byMoment')
    $result = @{}
    $errors = @()
    foreach ($m in $script:MomentKeys) {
        $value = Get-MomentValue $momentsRaw $m
        if ([string]::IsNullOrWhiteSpace($value)) { $errors += "moments.$m 缺失"; continue }
        $result[$m] = $value
    }
    return @{ values = $result; errors = $errors }
}

function Get-StyleRouting {
    param($Policy)
    $map = @{}
    $list = @()
    $signals = Get-Prop $Policy @('style_signals', 'styleSignals', 'signals')
    if ($null -ne $signals) {
        foreach ($s in @($signals)) {
            $skill = [string](Get-Prop $s @('skill'))
            $keywords = @(Get-Prop $s @('keywords'))
            if (-not [string]::IsNullOrWhiteSpace($skill)) { $list += @{ skill = $skill; keywords = $keywords } }
            foreach ($kw in $keywords) {
                if (-not [string]::IsNullOrWhiteSpace([string]$kw)) { $map[[string]$kw] = $skill }
            }
        }
    }
    $legacy = Get-Prop $Policy @('styleMap')
    if ($null -ne $legacy -and $legacy -isnot [string]) {
        if ($legacy -is [System.Collections.IDictionary]) {
            foreach ($k in @($legacy.Keys)) { $map[[string]$k] = [string]$legacy[$k] }
        } else {
            foreach ($p in @($legacy.PSObject.Properties)) { $map[[string]$p.Name] = [string]$p.Value }
        }
    }
    return @{ map = $map; list = $list }
}

function Get-OverrideRequest {
    param($Policy, [string]$CliOverride)
    if (-not [string]::IsNullOrWhiteSpace($CliOverride)) {
        if ($CliOverride -eq 'off') { return @{ kind = 'off'; moment = $null; skill = $null } }
        return @{ kind = 'moment'; moment = 'pre_brief+during_generation'; skill = $CliOverride }
    }
    $raw = Get-Prop $Policy @('override')
    if ($null -eq $raw) { return $null }
    if ($raw -is [string]) {
        if ($raw -eq 'off') { return @{ kind = 'off'; moment = $null; skill = $null } }
        return @{ kind = 'moment'; moment = 'pre_brief+during_generation'; skill = $raw }
    }
    $skill = [string](Get-Prop $raw @('skill'))
    $moment = [string](Get-Prop $raw @('moment'))
    if ([string]::IsNullOrWhiteSpace($skill)) { return $null }
    if ($skill -eq 'off') { return @{ kind = 'off'; moment = $null; skill = $null } }
    return @{ kind = 'moment'; moment = $moment; skill = $skill }
}

function ConvertTo-MomentKey {
    param([string]$Moment)
    if ([string]::IsNullOrWhiteSpace($Moment)) { return $Moment }
    foreach ($canonical in $script:MomentKeys) {
        foreach ($alias in @($script:MomentAliases[$canonical])) {
            if ([string]::Equals($alias, $Moment, [System.StringComparison]::OrdinalIgnoreCase)) { return $canonical }
        }
    }
    return $Moment
}

function Test-MomentApplicable {
    param($Index, [string]$RecordRoot, [string]$SkillId, [string]$Moment)
    $entry = Get-IndexEntry $Index $SkillId
    if ($null -eq $entry) { return $false }
    if (-not (Get-RecordInfo $RecordRoot $entry).ok) { return $false }
    $moments = @(Get-Prop $entry @('moments'))
    return ($moments -contains $Moment)
}

function Resolve-Effective {
    param($Index, [string]$RecordRoot, $Configured, $Override, [string]$SignalSkill)
    $effective = @{}
    foreach ($m in $script:MomentKeys) { $effective[$m] = $Configured[$m] }
    $source = 'policy'
    if (-not [string]::IsNullOrWhiteSpace($SignalSkill)) {
        if (Test-KnownSkill $Index $RecordRoot $SignalSkill) {
            foreach ($m in @('pre_brief', 'during_generation')) {
                if ($effective[$m] -ne 'none') { $effective[$m] = $SignalSkill }
            }
            $source = "style-signal:$SignalSkill"
        }
    }
    if ($null -ne $Override) {
        if ($Override.kind -eq 'off') { return @{ off = $true; values = $effective; source = 'user-override' } }
        $moments = @('pre_brief', 'during_generation')
        if ($Override.moment -and $Override.moment -notmatch 'pre_brief\+during_generation') {
            $moments = @(ConvertTo-MomentKey $Override.moment)
        }
        foreach ($m in $moments) {
            if ($effective.ContainsKey($m) -and $effective[$m] -ne 'none') { $effective[$m] = $Override.skill }
        }
        $source = 'user-override'
    }
    return @{ off = $false; values = $effective; source = $source }
}

function Get-MissingSkills {
    param($Index, [string]$RecordRoot, [string]$ProjectRoot, [string]$InstallRoot, $Effective)
    $missing = @()
    foreach ($m in $script:MomentKeys) {
        $id = [string]$Effective[$m]
        if ([string]::IsNullOrWhiteSpace($id) -or $id -eq 'none') { continue }
        $entry = Get-IndexEntry $Index $id
        $expected = Get-SkillEntryPath $entry $id $ProjectRoot $InstallRoot
        if (-not (Test-Path -LiteralPath $expected -PathType Leaf)) {
            $missing += @{
                skill         = $id
                expected_path = $expected
                install_cmd   = [string](Get-Prop $entry @('install_cmd'))
            }
        }
    }
    return $missing
}

function Get-RulesetMap {
    param($Index, [string]$RecordRoot)
    $map = @{}
    foreach ($e in @($Index.skills)) {
        $id = [string](Get-Prop $e @('skill', 'id'))
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $record = Get-RecordInfo $RecordRoot $e
        if (-not $record.ok) { continue }
        $map[$id] = ('{0}@{1}' -f [string](Get-Prop $e @('ruleset_version')), [string](Get-Prop $e @('pinned_ref')))
    }
    return $map
}

function New-ResultBase {
    param([string]$ProjectRoot, [string]$RecordRoot, [string]$PolicyPath, [string]$InstallRoot, [string]$LockPath)
    return @{
        root          = $ProjectRoot
        record_root   = $RecordRoot
        policy_path   = $PolicyPath
        install_root  = $InstallRoot
        lock_path     = $LockPath
        installer     = @{
            path    = (Join-Path $PSScriptRoot 'ux-skill-install.cmd')
            command = 'ux-skill-install.cmd'
        }
    }
}

function New-EmptyMoments {
    return @{
        pre_brief = ''; during_generation = ''; post_generation = ''
        beforeBrief = ''; duringGeneration = ''; afterGeneration = ''
    }
}

function Get-PolicyExtensions {
    # 透传 policy.json 顶层未知键原值（#4 规则门的 rule_gate.warn_when_off 等扩展口）：
    # 策略文件仍只有本 CLI 一个读面，门不自行解析 policy.json。缺省 / 未初始化 / 损坏态 = {}。
    param($PolicyInfo)
    $out = @{}
    if ($null -eq $PolicyInfo -or $null -eq $PolicyInfo.policy) { return $out }
    $known = @('$schema', 'schema', 'mode', 'moments', 'slots', 'byMoment', 'style_signals', 'styleSignals', 'signals', 'styleMap', 'override')
    $map = @{}
    if ($PolicyInfo.policy -is [System.Collections.IDictionary]) {
        foreach ($k in @($PolicyInfo.policy.Keys)) { $map[[string]$k] = $PolicyInfo.policy[$k] }
    } else {
        foreach ($p in @($PolicyInfo.policy.PSObject.Properties)) { $map[[string]$p.Name] = $p.Value }
    }
    foreach ($k in @($map.Keys)) {
        $isKnown = $false
        foreach ($n in $known) {
            if ([string]::Equals([string]$k, $n, [System.StringComparison]::OrdinalIgnoreCase)) { $isKnown = $true; break }
        }
        if (-not $isKnown) { $out[[string]$k] = $map[$k] }
    }
    return $out
}

function Set-BaseResultState {
    param($Result, [string]$State, $PolicyInfo)
    $Result.state = $State
    $Result.mode = $(if ($State -eq 'uninitialized') { $null } else { $State })
    $Result.degraded = [bool]$PolicyInfo.degraded
    $Result.notice = [string]$PolicyInfo.notice
    $Result.initialized = ($State -ne 'uninitialized')
    $Result.needsInitialization = ($State -eq 'uninitialized')
    $Result.moments = New-EmptyMoments
    $Result.styleMap = @{}
    $Result.styleSignals = @()
    $Result.override = $null
    $Result.missing = @()
    $Result.effective = @{ pre_brief = ''; during_generation = ''; post_generation = ''; source = $State }
    $Result.extensions = Get-PolicyExtensions $PolicyInfo
    if ($State -ne 'on') {
        $Result.effective.source = $(if ($State -eq 'uninitialized') { 'uninitialized' } else { 'policy' })
    }
}

function Get-PolicyConfigErrors {
    param($Index, [string]$RecordRoot, $Configured, $Style)
    $errors = @()
    $errors += $Configured.errors
    foreach ($m in $script:MomentKeys) {
        $value = [string]$Configured.values[$m]
        if ($value -eq 'none') { continue }
        if (-not (Test-KnownSkill $Index $RecordRoot $value)) { $errors += "moments.$m=$value 未登记或记录不可解析"; continue }
        if (-not (Test-MomentApplicable $Index $RecordRoot $value $m)) { $errors += "moments.$m=$value 不适用于该时刻" }
    }
    foreach ($kw in @($Style.map.Keys)) {
        if (-not (Test-KnownSkill $Index $RecordRoot ([string]$Style.map[$kw]))) { $errors += "style_signals 引用未知 skill：$($Style.map[$kw])" }
    }
    return $errors
}

function Set-EffectiveFields {
    param($Result, $Effective, $Style, $OverrideReq)
    $Result.moments = @{
        pre_brief = $Effective.values['pre_brief']; during_generation = $Effective.values['during_generation']; post_generation = $Effective.values['post_generation']
        beforeBrief = $Effective.values['pre_brief']; duringGeneration = $Effective.values['during_generation']; afterGeneration = $Effective.values['post_generation']
    }
    $Result.effective = @{
        pre_brief         = $Effective.values['pre_brief']
        during_generation = $Effective.values['during_generation']
        post_generation   = $Effective.values['post_generation']
        source            = $Effective.source
    }
    $Result.styleMap = $Style.map
    $Result.styleSignals = $Style.list
    $Result.override = $OverrideReq
}

function Invoke-ResolveCommand {
    param([string]$ProjectRoot, [string]$RecordRoot, $Index, $PolicyInfo, [string]$InstallRoot, [string]$LockPath, [string]$PolicyPath, [string]$SignalSkill, [string]$OverrideSkill)
    $result = New-ResultBase $ProjectRoot $RecordRoot $PolicyPath $InstallRoot $LockPath
    $result.skills = @(Build-SkillViews $Index $RecordRoot $ProjectRoot $InstallRoot (Get-LockInfo $LockPath))
    $result.rulesets = Get-RulesetMap $Index $RecordRoot
    Set-BaseResultState $result $PolicyInfo.state $PolicyInfo
    if ($PolicyInfo.state -ne 'on') { return @{ result = $result; exit = 0 } }
    $configured = Get-ConfiguredMoments $PolicyInfo.policy
    $style = Get-StyleRouting $PolicyInfo.policy
    $overrideReq = Get-OverrideRequest $PolicyInfo.policy $OverrideSkill
    $errors = @(Get-PolicyConfigErrors $Index $RecordRoot $configured $style)
    if ($errors.Count -gt 0) {
        $result.state = 'off'; $result.mode = 'off'; $result.degraded = $true
        $result.notice = ('策略配置非法，已回落 off：' + ($errors -join '；'))
        $result.initialized = $true; $result.needsInitialization = $false
        return @{ result = $result; exit = 0 }
    }
    $effective = Resolve-Effective $Index $RecordRoot $configured.values $overrideReq $SignalSkill
    if ($effective.off) {
        $result.state = 'off'; $result.mode = 'off'
        $result.effective = @{ pre_brief = ''; during_generation = ''; post_generation = ''; source = 'user-override' }
        return @{ result = $result; exit = 0 }
    }
    Set-EffectiveFields $result $effective $style $overrideReq
    $result.missing = @(Get-MissingSkills $Index $RecordRoot $ProjectRoot $InstallRoot $effective.values)
    if ($result.missing.Count -gt 0) { return @{ result = $result; exit = 2 } }
    return @{ result = $result; exit = 0 }
}

function Invoke-InventoryCommand {
    param([string]$ProjectRoot, [string]$RecordRoot, $Index, [string]$InstallRoot, [string]$LockPath, [string]$PolicyPath)
    $result = New-ResultBase $ProjectRoot $RecordRoot $PolicyPath $InstallRoot $LockPath
    $result.index_path = $(if ($Index.available) { $Index.path } else { $null })
    $result.policy_example_path = $(if ($RecordRoot) { Join-Path $RecordRoot 'policy.example.json' } else { $null })
    $result.degraded = $false
    $result.notice = $(if ($Index.available) { '' } else { [string]$Index.error })
    $lock = Get-LockInfo $LockPath
    $result.skills = @(Build-SkillViews $Index $RecordRoot $ProjectRoot $InstallRoot $lock)
    return $result
}

function Invoke-LayersCommand {
    param([string]$RecordRoot, $Index, [string]$SkillId, [string]$LayerFilter, [string]$UsageFilter)
    if ([string]::IsNullOrWhiteSpace($SkillId)) {
        return @{ error = 'Layers 需要 -Skill <id>'; exit = 1 }
    }
    $entry = Get-IndexEntry $Index $SkillId
    if ($null -eq $entry) { return @{ error = "skill 未登记：$SkillId"; exit = 1 } }
    $record = Get-RecordInfo $RecordRoot $entry
    if (-not $record.ok) { return @{ error = "记录不可解析：$($record.path)（$($record.error)）"; exit = 1 } }
    $rules = @()
    foreach ($r in @($record.rules)) {
        $ruleLayer = [string](Get-Prop $r @('layer'))
        $usage = @(Get-Prop $r @('usage'))
        if ($LayerFilter -and $ruleLayer -ne $LayerFilter) { continue }
        if ($UsageFilter -and ($usage -notcontains $UsageFilter)) { continue }
        $rules += @{
            id     = [string](Get-Prop $r @('id'))
            layer  = $ruleLayer
            usage  = $usage
            text   = [string](Get-Prop $r @('text'))
            source = [string](Get-Prop $r @('source'))
        }
    }
    $chars = 0
    foreach ($r in $rules) { $chars += $r.text.Length }
    return @{
        skill           = $SkillId
        ruleset_version = [string](Get-Prop $entry @('ruleset_version'))
        pinned_ref      = [string](Get-Prop $entry @('pinned_ref'))
        layer_filter    = $(if ($LayerFilter) { $LayerFilter } else { $null })
        usage_filter    = $(if ($UsageFilter) { $UsageFilter } else { $null })
        rules           = $rules
        totals          = @{ rules = $rules.Count; chars = $chars }
        exit            = 0
    }
}

function Invoke-PreflightCommand {
    param($Resolved)
    $result = $Resolved.result
    $out = @{
        success = ($Resolved.exit -eq 0)
        state   = $result.state
        mode    = $result.mode
        notice  = $result.notice
        effective = $result.effective
        extensions = $result.extensions
        missing = $result.missing
    }
    return @{ result = $out; exit = $Resolved.exit }
}

function Write-HumanResult {
    param([string]$EffectiveCommand, $Result)
    if ($EffectiveCommand -eq 'Layers') {
        Write-Output ("skill={0} ruleset={1}" -f $Result.skill, $Result.ruleset_version)
        foreach ($r in @($Result.rules)) { Write-Output ("[{0}] {1} :: {2}" -f $r.layer, $r.id, $r.text) }
        Write-Output ("totals rules={0} chars={1}" -f $Result.totals.rules, $Result.totals.chars)
        return
    }
    if ($EffectiveCommand -eq 'Inventory') {
        Write-Output ("record_root={0}" -f $Result.record_root)
        Write-Output ("install_root={0}" -f $Result.install_root)
        foreach ($s in @($Result.skills)) {
            Write-Output ("{0}: installed={1} match={2} pinned={3}" -f $s.skill, $s.installed, $s.match, $s.pinned_ref)
        }
        return
    }
    Write-Output ("state={0} mode={1} degraded={2}" -f $Result.state, $Result.mode, $Result.degraded)
    if ($Result.notice) { Write-Output ("notice={0}" -f $Result.notice) }
    if ($Result.effective) {
        Write-Output ("effective: pre_brief={0} during_generation={1} post_generation={2} source={3}" -f `
            $Result.effective.pre_brief, $Result.effective.during_generation, $Result.effective.post_generation, $Result.effective.source)
    }
    if (@($Result.missing).Count -gt 0) {
        foreach ($m in @($Result.missing)) { Write-Output ("missing: {0} -> {1}" -f $m.skill, $m.expected_path) }
    }
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
$projectRoot = if (-not [string]::IsNullOrWhiteSpace($Root)) { Get-FullPath $Root } else { Resolve-RepoRoot }
$scriptRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$recordRoot = Get-RecordRoot $projectRoot $scriptRepo
$index = Get-IndexInfo $recordRoot
$designRoot = Join-Path $projectRoot '.rdd/design-skills'
$policyPath = Join-Path $designRoot 'policy.json'
$lockPath = Join-Path $designRoot 'lock.json'
$installRoot = Get-InstallRoot $projectRoot

$effectiveCommand = $Command
if ($Preflight -or $Check) { $effectiveCommand = 'Preflight' }
if ($effectiveCommand -eq 'Check') { $effectiveCommand = 'Preflight' }

$output = $null
$exitCode = 0
switch ($effectiveCommand) {
    'Inventory' {
        $output = Invoke-InventoryCommand $projectRoot $recordRoot $index $installRoot $lockPath $policyPath
        $exitCode = 0
    }
    'Layers' {
        $layers = Invoke-LayersCommand $recordRoot $index $Skill $Layer $Usage
        if ($layers.ContainsKey('error')) {
            $output = @{ success = $false; error = $layers.error }
            $exitCode = 1
        } else {
            $layers.Remove('exit')
            $output = $layers
            $exitCode = 0
        }
    }
    default {
        $policyInfo = Get-PolicyState $policyPath
        $resolved = Invoke-ResolveCommand $projectRoot $recordRoot $index $policyInfo $installRoot $lockPath $policyPath $SignalSkill $OverrideSkill
        if ($effectiveCommand -eq 'Preflight') {
            $pf = Invoke-PreflightCommand $resolved
            $output = $pf.result
            $exitCode = $pf.exit
        } else {
            $output = $resolved.result
            $exitCode = $resolved.exit
        }
    }
}

if ($Json) { Write-JsonResult $output } else { Write-HumanResult $effectiveCommand $output }
exit $exitCode
