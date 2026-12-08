#Requires -Version 5.1
# ux-skill-policy QA 探针 — 设计 skill 接入层与策略开关（archive 2026-12-07-ux-design-skill-injection，任务 #1 / 节点 n4）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/skill-integration-policy.md 验收 1–8（[变更 12-07] 三态模型 / .rdd 落位 / 一键安装脚本）
# + 边界与异常（EC-1/2/3）+ overview 整体验收判据 1 / 5，以及 plan.json S1 验收切片。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面（策略三态生效值、派遣前置校验结果、静态真相源内容、基线文档契约），
#     不预设 CTO 尚未裁定的落盘路径 / 键名 / CLI 形态——形态耦合全部收口在 policy-adapter.ps1。
#   - 实现缺席时按「待 DEV 交付」skip 并记录，不制造假红；同命令复跑即可在实现落地后自动激活。
#   - 静态锚（off 态零残留、manifest 基线键集、模板消费面、清单落位、安装脚本不自动运行）现在即可
#     真实运行，是先行基线的回归护网——它们不随实现缺席而 skip。
#
# 运行模式（tip 实证：先行套件全红无法区分「功能未实现」与「脚本/编码坏了」）：
#   -Mode full      全量（默认）：28 条 TC + 哨兵自检
#   -Mode baseline  回归子集：仅 4 条静态护网 + 哨兵自检，用来先证明探针本身可信（应全绿）
#
# TC 编号与 .rdd/tests/ux-skill-policy/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'policy-adapter.ps1')

$Script:Mode          = $Mode
$Script:RepoRoot      = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
$Script:DocPath       = Join-Path $Script:RepoRoot 'rdd-ux\references\mockup-generation.md'
$Script:TemplatePath  = Join-Path $Script:RepoRoot 'rdd-ux\templates\mockup-gallery.html'
$Script:BaselineBrief = Join-Path $PSScriptRoot 'fixtures\brief-baseline.md'
$Script:BaselineKeys  = Join-Path $PSScriptRoot 'fixtures\gallery-variant-baseline-keys.json'
$Script:CasesPath     = Join-Path $PSScriptRoot 'cases.json'
$Script:IndexPath     = Join-Path $Script:RepoRoot '.rdd\tests\index.json'
$Script:SuitePath     = $PSCommandPath
$Script:AdapterPath   = Join-Path $PSScriptRoot 'policy-adapter.ps1'
$Script:Work          = Join-Path $env:TEMP ('ux-skill-policy-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Script:Results  = New-Object System.Collections.ArrayList
$Script:Skipped  = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList
$Script:SentinelStats = @{ total = 0; failed = 0 }

function Assert-True {
    param([bool]$Cond, [string]$Name, [string]$Detail = '')
    [void]$Script:Results.Add(@{ name = $Name; ok = $Cond })
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Skip-Tc {
    param([string]$Id, [string]$Name, [string]$Reason)
    [void]$Script:Skipped.Add(@{ id = $Id; name = $Name; reason = $Reason })
    Write-Output ("SKIP  {0}  {1}   [{2}]" -f $Id, $Name, $Reason)
}

function Add-Sentinel {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    [void]$Script:Sentinel.Add(@{ name = $Name; ok = $Ok })
    if ($Ok) { Write-Output ("SENTINEL OK    {0}" -f $Name) }
    else { Write-Output ("SENTINEL FAIL  {0}   {1}" -f $Name, $Detail) }
}

# ---------------------------------------------------------------------------
# 夹具（全部落 %TEMP% 一次性根，零真仓污染）
# ---------------------------------------------------------------------------
function New-IsolatedRoot {
    param([string]$Name)
    $root = Join-Path $Script:Work $Name
    foreach ($sub in @('.rdd', '.rdd\design-skills', '.rdd\skills', 'rdd-ux', 'rdd-engine\scripts', '.agents\skills', '.dsh\skills', '.dsh-home\skills')) {
        New-Item -ItemType Directory -Path (Join-Path $root $sub) -Force | Out-Null
    }
    return $root
}

function New-SkillDir {
    param([string]$Dir, [string]$Name)
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $body = "---`nname: $Name`nversion: 0.0.0-fixture`npinned_ref: fixture-$Name`n---`n`n# $Name（QA 夹具）`n"
    Write-Utf8Text -Path (Join-Path $Dir 'SKILL.md') -Text $body
}

function New-SkillSetInPlacement {
    param([string]$Root, [string[]]$Names, [string[]]$Placements = $null)
    # 既定落位（.rdd/ 下）多个候选全写：CTO 选哪个子路径都能读到（AC-1.8）。
    if (-not $Placements) { $Placements = Get-UxSkillPlacementCandidates -Root $Root }
    foreach ($rel in $Placements) {
        foreach ($n in $Names) { New-SkillDir -Dir (Join-Path $Root (Join-Path $rel $n)) -Name $n }
    }
}

function New-SkillSetInAutoDiscovery {
    param([string]$Root, [string]$DshHome, [string[]]$Names)
    # 自动发现根（会话/AI 工具会自动加载；验收 8 要求 skill 不得仅存在于这里）
    foreach ($n in $Names) {
        New-SkillDir -Dir (Join-Path $Root ".agents\skills\$n") -Name $n
        New-SkillDir -Dir (Join-Path $DshHome "skills\$n") -Name $n
    }
}

$Script:RequiredSkills = @('frontend-design', 'impeccable', 'ui-ux-pro-max', 'apple-design')

# ---------------------------------------------------------------------------
# 一键安装的离线夹具（本地裸仓库当安装源：零联网验证幂等与 pinned_ref 回写）
# ---------------------------------------------------------------------------
function Invoke-GitExt {
    param([string]$Dir, [string[]]$GitArgs)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        Push-Location $Dir
        $text = (& git @GitArgs 2>&1 | Out-String)
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        $ErrorActionPreference = $prev
    }
    return @{ exit = $code; text = $text }
}

function New-SkillRepoFixture {
    param([string]$Dir)
    # 本地安装源：四个 skill 各一个 subpath，HEAD 即钉住的 40 位 commit。
    $files = @{
        'skills\frontend-design\SKILL.md'              = "# frontend-design（QA 夹具）`n"
        'skill\SKILL.md'                               = "# impeccable（QA 夹具）`n"
        '.claude\skills\ui-ux-pro-max\SKILL.md'        = "# ui-ux-pro-max（QA 夹具）`n"
        'skills\apple-design\SKILL.md'                 = "# apple-design（QA 夹具）`n"
    }
    foreach ($rel in $files.Keys) {
        Write-Utf8Text -Path (Join-Path $Dir $rel) -Text $files[$rel]
    }
    [void](Invoke-GitExt $Dir @('init', '-q'))
    [void](Invoke-GitExt $Dir @('add', '-A'))
    $commit = Invoke-GitExt $Dir @('-c', 'user.email=qa@example.invalid', '-c', 'user.name=QA', '-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'qa fixture skills')
    if ($commit.exit -ne 0) { throw ('安装源夹具 commit 失败：' + $commit.text) }
    $head = Invoke-GitExt $Dir @('rev-parse', 'HEAD')
    return ([string]$head.text).Trim()
}

function New-UxInstallFixture {
    param([string]$Root, [string]$RepoDir)
    $head = New-SkillRepoFixture -Dir $RepoDir
    $recordRoot = Join-Path $Root 'rdd-ux\references\design-skills'
    $specs = @(
        @{ skill = 'frontend-design'; name = 'Frontend Design'; subpath = 'skills/frontend-design'; moments = @('pre_brief', 'during_generation') },
        @{ skill = 'impeccable'; name = 'Impeccable'; subpath = 'skill'; moments = @('post_generation') },
        @{ skill = 'ui-ux-pro-max'; name = 'UI/UX Pro Max'; subpath = '.claude/skills/ui-ux-pro-max'; moments = @('pre_brief', 'during_generation') },
        @{ skill = 'apple-design'; name = 'Apple Design'; subpath = 'skills/apple-design'; moments = @('pre_brief', 'during_generation') }
    )
    $skills = @()
    foreach ($s in $specs) {
        $skills += [ordered]@{
            skill          = $s.skill
            name           = $s.name
            source         = $RepoDir
            pinned_ref     = $head
            subpath        = $s.subpath
            entry          = 'SKILL.md'
            install_path   = ('.rdd/design-skills/installed/' + $s.skill)
            install_cmd    = ('rdd-engine/scripts/ux-skill-install.cmd -Skill ' + $s.skill)
            moments        = @($s.moments)
            ruleset_version = '1.0.0'
            layered_at     = '2026-12-08T00:00:00Z'
            reviewed_by    = 'qa-fixture'
            record         = ($s.skill + '.json')
        }
        $record = [ordered]@{
            '$schema'        = 'ux-design-skill-rules'
            skill            = $s.skill
            ruleset_version  = '1.0.0'
            pinned_ref       = $head
            generated_at     = '2026-12-08T00:00:00Z'
            generated_by     = 'QA fixture'
            reviewed_by      = 'qa-fixture'
            rules            = @([ordered]@{ id = ($s.skill + '/C-001'); layer = 'craft'; usage = @('inject'); text = 'QA fixture craft rule'; source = 'SKILL.md#fixture' })
        }
        Write-Utf8Text -Path (Join-Path $recordRoot ($s.skill + '.json')) -Text ($record | ConvertTo-Json -Depth 8)
    }
    $index = [ordered]@{ '$schema' = 'ux-design-skill-index'; generated_at = '2026-12-08T00:00:00Z'; skills = $skills }
    Write-Utf8Text -Path (Join-Path $recordRoot 'index.json') -Text ($index | ConvertTo-Json -Depth 12)
    $example = [ordered]@{
        mode          = 'on'
        moments       = [ordered]@{ pre_brief = 'ui-ux-pro-max'; during_generation = 'frontend-design'; post_generation = 'impeccable' }
        style_signals = @()
        override      = $null
    }
    Write-Utf8Text -Path (Join-Path $recordRoot 'policy.example.json') -Text ($example | ConvertTo-Json -Depth 8)
    return @{ head = $head; recordRoot = $recordRoot }
}

function Get-InstalledSkillHits {
    param([string]$Root)
    $found = @()
    foreach ($rel in @(Get-UxSkillPlacementCandidates -Root $Root)) {
        foreach ($n in $Script:RequiredSkills) {
            $p = Join-Path $Root (Join-Path $rel (Join-Path $n 'SKILL.md'))
            if (Test-Path -LiteralPath $p -PathType Leaf) { $found += ($rel + '/' + $n) }
        }
    }
    return $found
}

function Test-InstallLockPins {
    param([string]$Root, [string]$ExpectedRef)
    $read = Read-JsonFileResult -Path (Join-Path $Root '.rdd\design-skills\lock.json')
    if (-not $read.ok) { return @{ ok = $false; detail = ('lock.json 不可解析：' + $read.error) } }
    $bad = @()
    foreach ($n in $Script:RequiredSkills) {
        $entry = Get-PropValue (Get-PropValue $read.value @('skills')) @($n)
        $pin = [string](Get-PropValue $entry @('pinned_ref'))
        if ([string]::IsNullOrWhiteSpace($pin) -or $pin -ne $ExpectedRef) { $bad += ($n + '=' + $pin) }
    }
    return @{ ok = ($bad.Count -eq 0); detail = ('回执不符：' + ($bad -join ', ')) }
}

function New-OnPolicyJson {
    param([string]$During = 'frontend-design', [string]$OverrideSkill = '')
    $override = 'null'
    if ($OverrideSkill) { $override = '{"moment":"duringGeneration","skill":"' + $OverrideSkill + '"}' }
    return @"
{
  "schema": "ux-skill-policy/1",
  "mode": "on",
  "moments": {
    "beforeBrief": "ui-ux-pro-max",
    "duringGeneration": "$During",
    "afterGeneration": "impeccable"
  },
  "styleMap": { "苹果风": "apple-design", "Linear 式": "apple-design" },
  "override": $override
}
"@
}

$Script:OffPolicyJson = @"
{
  "schema": "ux-skill-policy/1",
  "mode": "off",
  "moments": {},
  "styleMap": {},
  "override": null
}
"@

function Get-BaselineKeys {
    $read = Read-JsonFileResult -Path $Script:BaselineKeys
    if (-not $read.ok) { return @() }
    return @($read.value.keys)
}

function Get-VariantsSchemaObject {
    # 从 mockup-generation.md 的 ```json 围栏里挑出 variants schema。
    $text = Read-Utf8Text -Path $Script:DocPath
    $fences = [regex]::Matches($text, '(?s)```json\s*\r?\n(.*?)```')
    foreach ($m in $fences) {
        try { $obj = $m.Groups[1].Value | ConvertFrom-Json } catch { continue }
        if (Get-PropValue $obj @('variants')) { return $obj }
    }
    return $null
}

function Get-ActiveMoments {
    param($State)
    return @($State.moments.Values | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
}

# ===========================================================================
# 哨兵自检（探针可信性：BOM / 字面量 / JSON 资产 / 夹具）
# 目的：把「编码或资产坏了」与「功能未实现」区分开，避免全红时误判。
# ===========================================================================
function Test-SentinelBom {
    # S1 —— 两份 .ps1 必须是 UTF-8 BOM（PS 5.1 无 BOM 会把中文按 ANSI 解码）
    $ok = $true
    $detail = @()
    foreach ($p in @($Script:SuitePath, $Script:AdapterPath)) {
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $ok = $false; $detail += "$p 不存在"; continue }
        $bytes = [System.IO.File]::ReadAllBytes($p)
        if ($bytes.Length -lt 3 -or $bytes[0] -ne 0xEF -or $bytes[1] -ne 0xBB -or $bytes[2] -ne 0xBF) {
            $ok = $false
            $detail += ((Split-Path -Leaf $p) + ' 首 3 字节缺 BOM')
        }
    }
    Add-Sentinel 'S1 UTF-8 BOM（套件 + 适配层）' $ok ($detail -join '；')
}

function Test-SentinelLiterals {
    # S2 —— 关键中文字面量可读（若按 ANSI 解码会变乱码，字面量比对失败）
    $suiteText = Read-Utf8Text -Path $Script:SuitePath
    $adapterText = Read-Utf8Text -Path $Script:AdapterPath
    $missing = @()
    foreach ($l in @('未初始化', '一键安装', '幂等', '落位')) { if ($suiteText.IndexOf($l) -lt 0) { $missing += $l } }
    foreach ($l in @('uninitialized', 'needsInitPrompt', 'Get-UxInstallerInfo', 'Get-UxSnapshot')) {
        if ($adapterText.IndexOf($l) -lt 0) { $missing += $l }
    }
    Add-Sentinel 'S2 关键中/英字面量可读（编码完好）' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))
}

function Test-SentinelAssets {
    # S3 —— 用例资产 JSON 自检（可解析 / id 唯一 / 枚举合法 / index 计数一致）
    $ok = $true
    $detail = @()
    $readCases = Read-JsonFileResult -Path $Script:CasesPath
    if (-not $readCases.ok) {
        $ok = $false
        $detail += ('cases.json 不可解析：' + $readCases.error)
    } else {
        $ids = @($readCases.value.cases | ForEach-Object { $_.id })
        if ($ids.Count -ne @($ids | Select-Object -Unique).Count) { $ok = $false; $detail += 'TC id 重复' }
        $badEnum = @($readCases.value.cases | Where-Object {
            ($_.type -notin @('positive', 'negative', 'boundary', 'exception')) -or
            ($_.priority -notin @('P0', 'P1', 'P2')) -or
            ($_.status -notin @('active', 'deprecated'))
        })
        if ($badEnum.Count -gt 0) { $ok = $false; $detail += ('枚举非法：' + (($badEnum | ForEach-Object { $_.id }) -join ', ')) }
        $readIndex = Read-JsonFileResult -Path $Script:IndexPath
        if ($readIndex.ok) {
            $entry = @($readIndex.value.features | Where-Object { $_.feature -eq 'ux-skill-policy' })
            if ($entry.Count -ne 1) {
                $ok = $false
                $detail += 'index.json 缺 ux-skill-policy 条目'
            } elseif ([int]$entry[0].activeCount -ne $ids.Count) {
                $ok = $false
                $detail += ('index activeCount=' + $entry[0].activeCount + ' 与 cases 数 ' + $ids.Count + ' 不一致')
            }
        }
    }
    Add-Sentinel 'S3 用例资产 JSON 自检（可解析/id 唯一/枚举/计数）' $ok ($detail -join '；')
}

function Test-SentinelFixtures {
    # S4 —— 静态锚夹具齐全且非空（否则 TC-001/002 的护网是假绿）
    $briefLines = @()
    if (Test-Path -LiteralPath $Script:BaselineBrief -PathType Leaf) {
        $briefLines = @([System.IO.File]::ReadAllLines($Script:BaselineBrief, [System.Text.Encoding]::UTF8) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }
    $ok = (Test-Path -LiteralPath $Script:BaselineKeys -PathType Leaf) -and $briefLines.Count -gt 0 -and (Get-BaselineKeys).Count -gt 0
    Add-Sentinel 'S4 静态锚夹具齐备非空（brief-baseline / gallery-variant-keys）' $ok '夹具缺失或为空'
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelAssets
    Test-SentinelFixtures
    $bad = @($Script:Sentinel | Where-Object { -not $_.ok })
    $Script:SentinelStats = @{ total = $Script:Sentinel.Count; failed = $bad.Count }
}

# ===========================================================================
# 组 A — 零残留静态锚（现在即真实运行；验收 3 / overview 判据 1）
# ===========================================================================
function Test-Tc001 {
    $block = @(Get-UxFencedBlock -Path $Script:DocPath -Marker 'UX 派遣单')
    $baseline = @([System.IO.File]::ReadAllLines($Script:BaselineBrief, [System.Text.Encoding]::UTF8))
    $missingLines = New-Object System.Collections.ArrayList
    $cursor = 0
    foreach ($line in $baseline) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $found = -1
        for ($i = $cursor; $i -lt $block.Count; $i++) {
            if ($block[$i].TrimEnd() -eq $line.TrimEnd()) { $found = $i; break }
        }
        if ($found -lt 0) { [void]$missingLines.Add($line) } else { $cursor = $found + 1 }
    }
    Assert-True ($block.Count -gt 0 -and $missingLines.Count -eq 0) `
        'TC-001 off 态派遣单基线：UX 派遣单围栏块仍逐行保留原有契约行（顺序不变，允许纯新增段）' `
        ('缺失或乱序行：' + ($missingLines -join ' | '))
}

function Test-Tc002 {
    $schemaObj = Get-VariantsSchemaObject
    $schemaKeys = @()
    if ($schemaObj) {
        $firstVariant = @($schemaObj.variants)[0]
        if ($firstVariant) {
            if ($firstVariant -is [System.Collections.IDictionary]) { $schemaKeys = @($firstVariant.Keys) }
            else { $schemaKeys = @($firstVariant.PSObject.Properties | ForEach-Object { $_.Name }) }
        }
    }
    $baselineKeys = Get-BaselineKeys
    $lostKeys = @($baselineKeys | Where-Object { $schemaKeys -notcontains $_ })
    Assert-True ($schemaKeys.Count -gt 0 -and $lostKeys.Count -eq 0) `
        'TC-002 manifest variants schema 基线键集只增不减（id/name/desc/type/src/focus/base 全在）' `
        ('消失的基线键：' + ($lostKeys -join ', ') + '；现有关键：' + ($schemaKeys -join ', '))
}

function Test-Tc003 {
    $tmplText = Read-Utf8Text -Path $Script:TemplatePath
    $absentKeys = @()
    foreach ($k in (Get-BaselineKeys)) {
        if ($tmplText -notmatch ('v\.' + [regex]::Escape($k) + '\b')) { $absentKeys += $k }
    }
    Assert-True ($absentKeys.Count -eq 0) `
        'TC-003 gallery 模板仍消费 manifest 基线键集（旧 manifest 不会被新字段要求所绑死）' `
        ('模板未消费的基线键：' + ($absentKeys -join ', '))
}

function Test-Tc004 {
    $tmplText = Read-Utf8Text -Path $Script:TemplatePath
    $srcOnly = ($tmplText -match 'filter\(function \(v\) \{ return v && v\.src; \}\)')
    $noSkillRequired = -not ($tmplText -match 'v\.skill\s*\|\|' -or $tmplText -match '!\s*v\.skill\b')
    Assert-True ($srcOnly -and $noSkillRequired) `
        'TC-004 variants 渲染条件仅要求 src：不含 skill 留痕字段的旧 manifest 不被拒渲染' `
        ('srcOnly={0} noSkillRequired={1}' -f $srcOnly, $noSkillRequired)
}

# ===========================================================================
# 组 B — 三态读面（验收 3 [变更 12-07] / 4 / 5 / 6）
# ===========================================================================
function Test-Tc005 {
    $root = New-IsolatedRoot 'uninitialized'
    $state = Get-UxPolicyState -Root $root
    if (-not $state.resolverAvailable) {
        Skip-Tc 'TC-005' '无配置行 = 未初始化（区别于 off）' '策略解析入口未交付（无 resolver，候选链 miss）——三态读面无法机械观测'
        return
    }
    $activeMoments = Get-ActiveMoments -State $state
    Assert-True ($state.state -eq 'uninitialized') `
        'TC-005 无配置行时读侧给出「未初始化」态，不得静默当成 off（三态模型，[变更 12-07]）' `
        ('state={0}（期望 uninitialized）；raw 提示：{1}' -f $state.state, $state.notice)
    Assert-True ((-not $state.degraded) -and $activeMoments.Count -eq 0) `
        'TC-005b 未初始化态不激活任何时刻 skill、也不进入降级提示（normal 未初始化 ≠ fail-safe 回落）' `
        ('degraded={0} moments={1}' -f $state.degraded, ($activeMoments -join ','))
}

function Test-Tc080 {
    $root = New-IsolatedRoot 'uninitialized-ask'
    $state = Get-UxPolicyState -Root $root
    if (-not $state.resolverAvailable) {
        Skip-Tc 'TC-080' '未初始化态暴露初始化询问信号' '策略解析入口未交付——询问/只读语义无法机械观测'
        return
    }
    Assert-True ($state.state -eq 'uninitialized' -and $state.needsInitPrompt -and -not $state.initialized) `
        'TC-080 未初始化态可派生「需要询问是否初始化」信号（UX 首次启动唯一一次征询的读侧锚）' `
        ('state={0} needsInitPrompt={1} initialized={2}' -f $state.state, $state.needsInitPrompt, $state.initialized)
}

function Test-Tc085 {
    $root = New-IsolatedRoot 'uninitialized-reject'
    $first = Get-UxPolicyState -Root $root
    $filesAfterRead = @(Get-UxPolicyConfigFiles -Root $root)
    $second = Get-UxPolicyState -Root $root
    if (-not $first.resolverAvailable) {
        Skip-Tc 'TC-085' '拒绝初始化后保持未初始化（不写配置行、不报错、下次仍询问）' '策略解析入口未交付'
        return
    }
    Assert-True ($first.state -eq 'uninitialized' -and $second.state -eq 'uninitialized' -and
                 (-not $first.degraded) -and (-not $second.degraded) -and
                 @($filesAfterRead).Count -eq 0) `
        'TC-085 拒绝初始化后：保持未初始化、读侧不落盘任何策略配置行、不报错（下次启动仍询问）' `
        ('state1={0} state2={1} degraded={2} 落盘文件={3}' -f $first.state, $second.state, $first.degraded, (@($filesAfterRead) -join ', '))
}

function Test-Tc090 {
    $root = New-IsolatedRoot 'initialized-off'
    Set-UxPolicyFixture -Root $root -Json $Script:OffPolicyJson
    $state = Get-UxPolicyState -Root $root
    if (-not $state.available) {
        Skip-Tc 'TC-090' '初始化后 off 态不再询问初始化' ('策略读面未交付：' + $state.error)
        return
    }
    Assert-True ($state.state -eq 'off' -and $state.initialized -and (-not $state.needsInitPrompt) -and (-not $state.degraded)) `
        'TC-090 初始化后的 off 态：state=off、不再询问初始化（与未初始化态可区分）' `
        ('state={0} initialized={1} needsInitPrompt={2} degraded={3}' -f $state.state, $state.initialized, $state.needsInitPrompt, $state.degraded)
}

function Test-Tc010 {
    $root = New-IsolatedRoot 'on-read'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson)
    $state = Get-UxPolicyState -Root $root
    if (-not $state.available) {
        Skip-Tc 'TC-010' '策略生效值对 UX 可机读' ('解析入口与策略文件均未探到：' + $state.error)
        return
    }
    $ok = ($state.state -eq 'on') -and
          (-not [string]::IsNullOrWhiteSpace($state.moments.beforeBrief)) -and
          (-not [string]::IsNullOrWhiteSpace($state.moments.duringGeneration)) -and
          (-not [string]::IsNullOrWhiteSpace($state.moments.afterGeneration)) -and
          (-not [string]::IsNullOrWhiteSpace([string]$state.source))
    Assert-True $ok `
        'TC-010 生效值（state + 简报前/生成中/生成后 skill + 真相源位置）对 UX 可机读' `
        ('state={0} moments={1} source={2}' -f $state.state, ($state.moments.Values -join ','), $state.source)
}

function Test-Tc015 {
    $root = New-IsolatedRoot 'on-config'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson -During 'ui-ux-pro-max')
    $state = Get-UxPolicyState -Root $root
    if (-not $state.available) {
        Skip-Tc 'TC-015' '每时刻默认 skill 可配置' '策略读面未交付'
        return
    }
    Assert-True ($state.moments.beforeBrief -eq 'ui-ux-pro-max' -and
                 $state.moments.duringGeneration -eq 'ui-ux-pro-max' -and
                 $state.moments.afterGeneration -eq 'impeccable') `
        'TC-015 三时刻默认 skill 按策略文件取值（配置驱动，非硬编码）' `
        ('before={0} during={1} after={2}' -f $state.moments.beforeBrief, $state.moments.duringGeneration, $state.moments.afterGeneration)
}

function Test-Tc020 {
    $root = New-IsolatedRoot 'on-style'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson)
    $state = Get-UxPolicyState -Root $root
    if (-not $state.available) {
        Skip-Tc 'TC-020' '风格信号映射可配置且 apple-design 非默认' '策略读面未交付'
        return
    }
    $mappedToApple = @($state.styleMap.Keys | Where-Object { (Get-NormalizedSkillName $state.styleMap[$_]) -eq 'appledesign' })
    $defaults = @($state.moments.beforeBrief, $state.moments.duringGeneration, $state.moments.afterGeneration)
    $appleInDefaults = @($defaults | Where-Object { (Get-NormalizedSkillName $_) -eq 'appledesign' }).Count -gt 0
    Assert-True ($mappedToApple.Count -gt 0 -and -not $appleInDefaults) `
        'TC-020 风格信号（苹果风 / Linear 式）映射到 apple-design，而三时刻默认不含 apple-design' `
        ('mappedBy=' + ($mappedToApple -join ',') + ' defaults=' + ($defaults -join ','))
}

function Test-Tc025 {
    $root = New-IsolatedRoot 'on-override'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson -During 'frontend-design' -OverrideSkill 'apple-design')
    $state = Get-UxPolicyState -Root $root
    if (-not $state.resolverAvailable) {
        Skip-Tc 'TC-025' '用户覆盖生效' '解析入口未交付（覆盖优先级属运行时行为，不能只看文件）'
        return
    }
    Assert-True ($state.moments.duringGeneration -eq 'apple-design') `
        'TC-025 用户覆盖（duringGeneration→apple-design）压过默认 skill' `
        ('duringGeneration=' + $state.moments.duringGeneration)
}

function Test-Tc030 {
    $root = New-IsolatedRoot 'on-reload'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson -During 'frontend-design')
    $first = Get-UxPolicyState -Root $root
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson -During 'ui-ux-pro-max')
    $second = Get-UxPolicyState -Root $root
    if (-not $first.resolverAvailable -or -not $second.resolverAvailable) {
        Skip-Tc 'TC-030' '配置变更下次派遣即生效（免重启）' '解析入口未交付'
        return
    }
    Assert-True ($first.moments.duringGeneration -eq 'frontend-design' -and
                 $second.moments.duringGeneration -eq 'ui-ux-pro-max') `
        'TC-030 同一进程内先后两次解析反映配置文件变更（无缓存、免重启、免改代码）' `
        ('first={0} second={1}' -f $first.moments.duringGeneration, $second.moments.duringGeneration)
}

function Test-Tc035 {
    $root = New-IsolatedRoot 'broken-json'
    Set-UxPolicyFixture -Root $root -Json '{ "mode": "on", "moments": { "duringGeneration": "frontend-design"'
    $state = Get-UxPolicyState -Root $root
    if (-not $state.resolverAvailable) {
        Skip-Tc 'TC-035' '坏 JSON 回落 off 并提示' '解析入口未交付（回落行为不能只看文件内容）'
        return
    }
    Assert-True ($state.state -eq 'off' -and $state.degraded -and -not [string]::IsNullOrWhiteSpace($state.notice)) `
        'TC-035 策略文件 JSON 损坏时回落 mode=off 且给出用户可读提示（不抛异常、不静默）' `
        ('state={0} degraded={1} notice={2}' -f $state.state, $state.degraded, $state.notice)
}

function Test-Tc040 {
    $root = New-IsolatedRoot 'bad-mode'
    Set-UxPolicyFixture -Root $root -Json '{ "mode": "active", "moments": { "duringGeneration": "frontend-design" } }'
    $state = Get-UxPolicyState -Root $root
    if (-not $state.resolverAvailable) {
        Skip-Tc 'TC-040' 'mode 枚举非法回落 off' '解析入口未交付'
        return
    }
    Assert-True ($state.state -eq 'off' -and $state.degraded -and -not [string]::IsNullOrWhiteSpace($state.notice)) `
        'TC-040 mode 取非法枚举值时回落 off 并提示（不得把非法值当 on 用，也不得当未初始化）' `
        ('state={0} degraded={1} notice={2}' -f $state.state, $state.degraded, $state.notice)
}

# ===========================================================================
# 组 C — 派遣 fail-loud / fail-safe / 三态分工（验收 1 / 3 / 8）
# ===========================================================================
function Test-Tc045 {
    $root = New-IsolatedRoot 'preflight-ok'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson)
    $dshHome = Join-Path $Script:Work 'dsh-ok'
    New-SkillSetInPlacement -Root $root -Names $Script:RequiredSkills
    $pf = Invoke-UxSkillPreflight -Root $root -DshHome $dshHome
    if (-not $pf.available) {
        Skip-Tc 'TC-045' 'on 且四 skill 齐备时前置校验通过' '派遣前置校验入口未交付（候选链 miss）'
        return
    }
    Assert-True (-not $pf.failed) `
        'TC-045 on 态四 skill 在 .rdd 既定落位齐备时派遣前置校验通过' `
        ('exit={0} text={1}' -f $pf.exit, ($pf.text.Trim()))
}

function Test-Tc050 {
    $root = New-IsolatedRoot 'preflight-missing'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson)
    $dshHome = Join-Path $Script:Work 'dsh-missing'
    New-SkillSetInPlacement -Root $root -Names @('frontend-design', 'ui-ux-pro-max', 'apple-design')
    $pf = Invoke-UxSkillPreflight -Root $root -DshHome $dshHome
    if (-not $pf.available) {
        Skip-Tc 'TC-050' 'on 而缺必需 skill 时 fail-loud' '派遣前置校验入口未交付（候选链 miss）'
        return
    }
    $named = ($pf.text -match 'impeccable')
    Assert-True ($pf.failed -and $named) `
        'TC-050 on 态缺 impeccable：前置校验非零失败并点名缺失 skill（不静默降级为无 skill）' `
        ('failed={0} exit={1} named={2} text={3}' -f $pf.failed, $pf.exit, $named, ($pf.text.Trim()))
}

function Test-Tc055 {
    $root = New-IsolatedRoot 'preflight-empty'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson)
    $dshHome = Join-Path $Script:Work 'dsh-empty'
    $pf = Invoke-UxSkillPreflight -Root $root -DshHome $dshHome
    if (-not $pf.available) {
        Skip-Tc 'TC-055' 'on 而 skills 全缺时 fail-loud' '派遣前置校验入口未交付（候选链 miss）'
        return
    }
    Assert-True ($pf.failed) `
        'TC-055 on 态既定落位为空：派遣前置校验失败（不得静默降级）' `
        ('failed={0} exit={1} text={2}' -f $pf.failed, $pf.exit, ($pf.text.Trim()))
}

function Test-Tc060 {
    $root = New-IsolatedRoot 'preflight-off'
    Set-UxPolicyFixture -Root $root -Json $Script:OffPolicyJson
    $dshHome = Join-Path $Script:Work 'dsh-off-empty'
    $pf = Invoke-UxSkillPreflight -Root $root -DshHome $dshHome
    if (-not $pf.available) {
        Skip-Tc 'TC-060' 'off 态缺 skill 不拒派遣' '派遣前置校验入口未交付（候选链 miss）'
        return
    }
    Assert-True (-not $pf.failed) `
        'TC-060 初始化后 off 态即使 skill 全缺，前置校验也放行（默认关闭 = 现状零改动，不得 fail-loud）' `
        ('failed={0} exit={1} text={2}' -f $pf.failed, $pf.exit, ($pf.text.Trim()))
}

function Test-Tc095 {
    $root = New-IsolatedRoot 'preflight-uninitialized'
    $dshHome = Join-Path $Script:Work 'dsh-uninit'
    $pf = Invoke-UxSkillPreflight -Root $root -DshHome $dshHome
    if (-not $pf.available) {
        Skip-Tc 'TC-095' '未初始化态视同 off：不拒收不多派' '派遣前置校验入口未交付（候选链 miss）'
        return
    }
    Assert-True ((-not $pf.failed) -and ($pf.exit -eq 0 -or $null -eq $pf.exit)) `
        'TC-095 未初始化态（无配置行、无 skill）派遣前置校验放行：不拒收、不多派、不报错' `
        ('failed={0} exit={1} text={2}' -f $pf.failed, $pf.exit, ($pf.text.Trim()))
}

function Test-Tc120 {
    $root = New-IsolatedRoot 'preflight-autodiscovery'
    Set-UxPolicyFixture -Root $root -Json (New-OnPolicyJson)
    $dshHome = Join-Path $Script:Work 'dsh-autodiscovery'
    New-SkillSetInAutoDiscovery -Root $root -DshHome $dshHome -Names $Script:RequiredSkills
    $pf = Invoke-UxSkillPreflight -Root $root -DshHome $dshHome
    if (-not $pf.available) {
        Skip-Tc 'TC-120' 'on + skill 只在自动发现根 → fail-loud' '派遣前置校验入口未交付（候选链 miss）'
        return
    }
    Assert-True ($pf.failed) `
        'TC-120 on 态 skill 仅存在于自动发现根（.agents/skills / $DSH_HOME/skills）：前置校验仍须失败（落位真相源唯一）' `
        ('failed={0} exit={1} text={2}' -f $pf.failed, $pf.exit, ($pf.text.Trim()))
}

# ===========================================================================
# 组 D — 版本钉住 / 机读安装钩子 / 规则分层真相源（验收 1 / 2 / 7，边界 EC-1 / EC-3）
# ===========================================================================
function Test-Tc065 {
    $inv = Get-UxSkillInventory -Root $Script:RepoRoot
    if (-not $inv.available) {
        Skip-Tc 'TC-065' 'skill 清单与版本钉住可审计' 'skill 清单文件未交付（候选链 miss，或文件不可解析）'
        return
    }
    $covered = @()
    foreach ($e in $inv.entries) { $covered += $e.normalized }
    $notCovered = @()
    foreach ($req in $Script:RequiredSkills) {
        if ($covered -notcontains (Get-NormalizedSkillName $req)) { $notCovered += $req }
    }
    $unpinned = @($inv.entries | Where-Object { [string]::IsNullOrWhiteSpace($_.pin) })
    Assert-True ($notCovered.Count -eq 0) `
        'TC-065 v1 接入集四个 skill（Frontend Design / Impeccable / UI·UX Pro Max / apple-design）全部登记在案' `
        ('未登记：' + ($notCovered -join ', '))
    Assert-True ($unpinned.Count -eq 0) `
        'TC-065b 清单每条含版本钉住字段（pinned_ref / version / tag / commit——上游更新不自动流入）' `
        ('无钉住字段条目：' + (($unpinned | ForEach-Object { $_.name }) -join ', '))
    $noInstallPath = @($inv.entries | Where-Object { [string]::IsNullOrWhiteSpace($_.installPath) })
    $hookOk = (-not [string]::IsNullOrWhiteSpace($inv.installCmd)) -or
              (@($inv.entries | Where-Object { -not [string]::IsNullOrWhiteSpace($_.installCmd) }).Count -gt 0)
    Assert-True ($noInstallPath.Count -eq 0 -and $hookOk) `
        'TC-065c 清单含机读安装信息（install_path 逐条 + install_cmd 钩子，供一键安装与配置中心入口复用）' `
        ('缺 install_path 条目：' + (($noInstallPath | ForEach-Object { $_.name }) -join ', ') + '；install_cmd 钩子=' + $hookOk)
}

function Test-Tc070 {
    $layers = Get-UxRuleLayers -Root $Script:RepoRoot
    if (-not $layers.available) {
        Skip-Tc 'TC-070' '规则两层分层真相源可审计' '规则分层记录未交付（候选链 miss，或文件不可解析）'
        return
    }
    $badLayer = @($layers.rules | Where-Object { $_.layer -ne 'craft' -and $_.layer -ne 'aesthetic' })
    $noSkill = @($layers.rules | Where-Object { [string]::IsNullOrWhiteSpace($_.skill) })
    Assert-True ($layers.rules.Count -gt 0) `
        'TC-070 分层真相源存在且含规则条目' ('规则数=' + $layers.rules.Count)
    Assert-True ($badLayer.Count -eq 0) `
        'TC-070b 每条规则的层归属合法（仅「工艺/craft」与「美学/aesthetic」两种）' `
        ('非法层规则：' + (($badLayer | ForEach-Object { '{0}/{1}' -f $_.id, $_.rawLayer }) -join ', '))
    Assert-True ($noSkill.Count -eq 0) `
        'TC-070c 每条规则明确归属到某个 skill（真相源可反查来源）' `
        ('无 skill 归属规则数：' + $noSkill.Count)
}

function Test-Tc075 {
    $layers = Get-UxRuleLayers -Root $Script:RepoRoot
    $layers2 = Get-UxRuleLayers -Root $Script:RepoRoot
    if (-not $layers.available -or -not $layers2.available) {
        Skip-Tc 'TC-075' '分层记录为维护期静态数据且读取稳定' '分层记录未交付'
        return
    }
    $records = @($layers.records)
    $missingMeta = @()
    foreach ($r in $records) {
        if (($r.metaKeys -join '|') -notmatch 'generated|updated|maintenance|review|version|source|pin|schema|layered') { $missingMeta += $r.skill }
    }
    $sig1 = @($layers.rules | ForEach-Object { '{0}|{1}|{2}' -f $_.skill, $_.id, $_.layer } | Sort-Object) -join ';'
    $sig2 = @($layers2.rules | ForEach-Object { '{0}|{1}|{2}' -f $_.skill, $_.id, $_.layer } | Sort-Object) -join ';'
    Assert-True ($records.Count -gt 0 -and $missingMeta.Count -eq 0) `
        'TC-075 每份分层记录携带维护期元数据（生成/更新/版本/来源/钉住/审阅/schema 之一）——分层在维护期完成' `
        ('记录数={0}；缺元数据：{1}' -f $records.Count, ($missingMeta -join ', '))
    Assert-True ($sig1 -eq $sig2) `
        'TC-075b 连续两次读取的分层结果逐条一致（归属不由运行时 LLM 临场判定）' `
        '两次读取的规则签名不一致'
}

# ===========================================================================
# 组 E — 一键安装脚本（验收 7 [变更 12-07]）
# ===========================================================================
function Test-Tc100 {
    $inst = Get-UxInstallerInfo -Root $Script:RepoRoot
    if (-not $inst.available) {
        Skip-Tc 'TC-100' '一键安装脚本可探测' '安装脚本未交付（候选链 + 清单 install_cmd 均 miss）'
        return
    }
    Assert-True ($inst.syntaxOk) `
        'TC-100 一键安装脚本存在且 PowerShell 语法可解析（不靠每次派遣 DEV 安装）' `
        ('path={0} syntaxError={1}' -f $inst.path, $inst.syntaxError)
}

function Test-Tc105 {
    $root = New-IsolatedRoot 'install-idempotent'
    $inst = Get-UxInstallerInfo -Root $Script:RepoRoot
    if (-not $inst.available) {
        Skip-Tc 'TC-105' '一键安装脚本幂等' '安装脚本未交付'
        return
    }
    $fixture = New-UxInstallFixture -Root $root -RepoDir (Join-Path $Script:Work 'install-src-repo')
    $first = Invoke-UxInstaller -Root $root -InstallerPath $inst.path
    if ($first.network -and $first.exit -ne 0) {
        Skip-Tc 'TC-105' '一键安装脚本幂等' '安装源在当前环境不可达（无网络/离线）——幂等性待有网络或本地源环境复跑'
        return
    }
    if ($first.exit -ne 0) {
        Assert-True $false `
            'TC-105 一键安装脚本首次执行成功（把 4 skill 装到 .rdd 既定落位、回写 pinned_ref）' `
            ('exit={0} text={1}' -f $first.exit, ($first.text.Trim()))
        return
    }
    $hits = @(Get-InstalledSkillHits -Root $root)
    Assert-True ($hits.Count -ge $Script:RequiredSkills.Count) `
        'TC-105b 安装后 4 个 skill 就位于 .rdd/ 既定落位（不在自动发现根）' `
        ('已就位：' + ($hits -join ', '))
    $lock = Test-InstallLockPins -Root $root -ExpectedRef $fixture.head
    Assert-True $lock.ok `
        'TC-105c 安装回写 pinned_ref（lock.json 每个 skill 的钉住 ref 等于清单 pinned_ref，上游更新不自动流入）' `
        $lock.detail
    $state = Get-UxPolicyState -Root $root
    Assert-True ($state.state -eq 'off' -and [bool]$state.initialized) `
        'TC-105d 初始化完成 → 策略行存在且为 off（安装不自动开启，判据 5）' `
        ('state={0} initialized={1} notice={2}' -f $state.state, $state.initialized, $state.notice)
    $snap1 = Get-UxSnapshot -Path (Join-Path $root '.rdd')
    $second = Invoke-UxInstaller -Root $root -InstallerPath $inst.path
    $snap2 = Get-UxSnapshot -Path (Join-Path $root '.rdd')
    Assert-True ($second.exit -eq 0 -and $snap1.Length -gt 0 -and $snap1 -eq $snap2) `
        'TC-105 一键安装脚本幂等：连续执行两次退出 0 且 .rdd/ 产物快照逐字节一致（可重复执行不覆盖）' `
        ('exit2={0} 快照一致={1} 快照长度={2}' -f $second.exit, ($snap1 -eq $snap2), $snap1.Length)
}

function Test-Tc110 {
    $inst = Get-UxInstallerInfo -Root $Script:RepoRoot
    if (-not $inst.available) {
        Skip-Tc 'TC-110' '安装脚本不自动运行（无自动调用点）' '安装脚本未交付'
        return
    }
    $hits = @(Get-UxInstallerAutoRunHits -Root $Script:RepoRoot -InstallerName $inst.name)
    Assert-True ($hits.Count -eq 0) `
        'TC-110 一键安装脚本不自动运行：派遣通道 / preset / 插件 / 看板中零自动调用点（仅未初始化态经用户同意后由 UX 触发）' `
        ('自动调用点：' + ($hits -join ', '))
}

# ===========================================================================
# 组 F — .rdd 落位（验收 8 [变更 12-07] / 整体判据 5）
# ===========================================================================
function Test-Tc115 {
    $inv = Get-UxSkillInventory -Root $Script:RepoRoot
    if (-not $inv.available) {
        Skip-Tc 'TC-115' 'skill 落位在 .rdd/ 下且非自动发现根' 'skill 清单未交付'
        return
    }
    $entries = @($inv.entries | Where-Object { -not [string]::IsNullOrWhiteSpace($_.installPath) })
    if ($entries.Count -eq 0 -and -not [string]::IsNullOrWhiteSpace($inv.installPath)) {
        $entries = @(@{ name = '(清单级)'; installPath = $inv.installPath })
    }
    if ($entries.Count -eq 0) {
        Assert-True $false 'TC-115 skill 落位在 .rdd/ 下且非自动发现根' '清单未记录任何 install_path'
        return
    }
    $badRoot = @()
    $badAuto = @()
    foreach ($e in $entries) {
        $p = ([string]$e.installPath).Replace('/', '\').TrimEnd('\')
        if ($p -notmatch '^\.rdd(\\|$)') { $badRoot += ('{0}={1}' -f $e.name, $e.installPath) }
        foreach ($ar in $Script:AutoDiscoveryRoots) {
            if ($p -match ('(^|\\)' + [regex]::Escape($ar) + '(\\|$)')) { $badAuto += ('{0}={1}' -f $e.name, $e.installPath) }
        }
    }
    Assert-True ($badRoot.Count -eq 0 -and $badAuto.Count -eq 0) `
        'TC-115 skill 落位在 .rdd/ 下（不在 .agents/skills 等自动发现根）：会话不自动发现，暴露时机受控' `
        ('不在 .rdd 下：' + ($badRoot -join ', ') + '；命中自动发现根：' + ($badAuto -join ', '))
}

function Test-Tc125 {
    $doc = Read-Utf8Text -Path $Script:DocPath
    $skill = Read-Utf8Text -Path (Join-Path $Script:RepoRoot 'rdd-ux\SKILL.md')
    $missing = @()
    foreach ($t in @('state=uninitialized', 'state=off', 'state=on', '询问', 'ux-skill-install', 'fail-loud', '中止派遣', '.rdd/design-skills/')) {
        if ($doc.IndexOf($t) -lt 0) { $missing += ('mockup-generation.md 缺「' + $t + '」') }
    }
    foreach ($t in @('设计 skill 策略职责', '未初始化', '只读', '.rdd/design-skills/')) {
        if ($skill.IndexOf($t) -lt 0) { $missing += ('SKILL.md 缺「' + $t + '」') }
    }
    Assert-True ($missing.Count -eq 0) `
        'TC-125 三态策略已接入派遣流程：未初始化询问一次 / off 早返回 / on 注入 / 退出码 2 中止派遣，且 .rdd/design-skills/ 为唯一写动作（验收 3 / 7 / 判据 5 的接线锚）' `
        ($missing -join '；')
}

# ===========================================================================
# 主流程
# ===========================================================================
Write-Output ('MODE: {0}（工作根 {1}）' -f $Script:Mode, $Script:Work)
Write-Output ''

Invoke-Sentinels
$sentinelResult = $Script:SentinelStats
Write-Output ''

foreach ($fn in @('Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004')) { & $fn }
if ($Script:Mode -eq 'full') {
    foreach ($fn in @(
        'Test-Tc005', 'Test-Tc080', 'Test-Tc085', 'Test-Tc090', 'Test-Tc010', 'Test-Tc015',
        'Test-Tc020', 'Test-Tc025', 'Test-Tc030', 'Test-Tc035', 'Test-Tc040',
        'Test-Tc045', 'Test-Tc050', 'Test-Tc055', 'Test-Tc060', 'Test-Tc095', 'Test-Tc120',
        'Test-Tc065', 'Test-Tc070', 'Test-Tc075',
        'Test-Tc100', 'Test-Tc105', 'Test-Tc110',
        'Test-Tc115', 'Test-Tc125'
    )) { & $fn }
}

# ---------------------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------------------
$total = $Script:Results.Count + $Script:Skipped.Count
$failed = @($Script:Results | Where-Object { -not $_.ok })
$passed = @($Script:Results | Where-Object { $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2} skipped={3}' -f $total, $passed.Count, $failed.Count, $Script:Skipped.Count)
Write-Output ('SENTINEL total={0} failed={1}' -f $sentinelResult.total, $sentinelResult.failed)
if ($Script:Skipped.Count -gt 0) {
    Write-Output ('SKIPPED（待 DEV 交付，同命令复跑自动激活）：' + (($Script:Skipped | ForEach-Object { $_.id }) -join ', '))
}
if ($failed.Count -gt 0) {
    Write-Output ('FAILED：' + (($failed | ForEach-Object { $_.name }) -join ' | '))
    exit 1
}
if ($sentinelResult.failed -gt 0) {
    Write-Output 'FAILED：哨兵自检不通过（探针本身不可信，先修资产/编码再谈功能）'
    exit 1
}
Write-Output 'RESULT: GREEN（无失败）'
exit 0