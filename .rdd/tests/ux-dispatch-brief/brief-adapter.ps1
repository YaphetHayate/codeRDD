#Requires -Version 5.1
# brief-adapter.ps1 — ux-dispatch-brief QA 适配层（archive 2026-12-07-ux-design-skill-injection，任务 #2 / 节点 n7）
#
# 用例套件与本需求实现只经本文件耦合：断言写在需求可观测面（简报契约、schema 文档、分层真相源、
# 留痕字段），实现形态（落盘路径 / 键名 / CLI 形态）全部收口在这里。VERIFY 期按实现形状重绑本文件，
# 不改用例断言语义。
#
# 绑定契约（三层，逐层降级）：
#   1) 简报契约锚：rdd-ux/references/mockup-generation.md 的「方案简报」围栏块（子代理实际收到的 dispatch 模板）
#      ——「设计决策」「工艺规则」两段是否进入简报，以该块原文为准。
#   2) 分层真相源：#1 已交付的 rdd-ux/references/design-skills/*.json + ux-skill-policy.cmd -Command Layers
#      ——工艺/美学归属、ID、text 的机械可审计来源（R8：禁止运行时 LLM 临场判定）。
#   3) brief composer（可选，DEV 若交付 CLI）：按下方 Compose 契约调用；缺席时行为类用例降级为
#      「文档契约锚」或明确 skip，不制造假红。
#
# Compose 契约（VERIFY 期若实现形态不同，只改 Invoke-BriefCompose 内部映射）：
#   & <composer> -Compose -Mode <on|off> -Direction <a|b|c|single|iteration> [-Skill <id>] [-SignalSkill <id>] -Json
#   输出 JSON：
#   {
#     "mode": "on", "direction": "a", "skill": "frontend-design", "ruleset_version": "1.0.0",
#     "mainVariable": "信息密度 + 布局",
#     "sections": {
#       "designDecisions": { "layout": "...", "focus": "...", "brandTone": "..." },
#       "craftRules":     [ { "id": "...", "text": "..." } ],
#       "aestheticRules": [ { "id": "...", "text": "..." } ]
#     },
#     "budget": { "offChars": 0, "onChars": 0, "threshold": 0.5, "method": "..." }
#   }

$ErrorActionPreference = 'Stop'

function Get-AdapterRepoRoot {
    return (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
}

function Get-AdapterFixtureDir {
    return (Join-Path $PSScriptRoot 'fixtures')
}

function Read-Utf8Text {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Split-DocLines {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    return @($Text -split "`r?`n")
}

function ConvertFrom-JsonSafe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    try { return ($Text | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

function Get-UxMockupDocPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\mockup-generation.md') }
function Get-UxSkillDocPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\SKILL.md') }
function Get-UxGalleryTemplatePath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\templates\mockup-gallery.html') }
function Get-UxSkillRecordDir { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\design-skills') }

function Get-UxMockupDocText { return (Read-Utf8Text (Get-UxMockupDocPath)) }
function Get-UxSkillDocText { return (Read-Utf8Text (Get-UxSkillDocPath)) }

# ---------------------------------------------------------------------------
# 围栏块与段落解析
# ---------------------------------------------------------------------------
function Get-FencedBlocks {
    param([string[]]$Lines)
    $blocks = New-Object System.Collections.ArrayList
    $cur = $null
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $l = $Lines[$i]
        if ($l -match '^\s*```') {
            if ($null -eq $cur) {
                $lang = ($l -replace '^\s*```', '').Trim()
                $cur = @{ lang = $lang; startLine = $i + 1; lines = (New-Object System.Collections.ArrayList) }
            }
            else {
                [void]$blocks.Add(@{ lang = $cur.lang; startLine = $cur.startLine; endLine = $i; lines = @($cur.lines) })
                $cur = $null
            }
        }
        elseif ($null -ne $cur) { [void]$cur.lines.Add($l) }
    }
    return @($blocks)
}

function Get-BriefBlock {
    # 「方案简报」围栏块 = 子代理实际收到的 dispatch 模板；找不到返回 $null
    $docText = Get-UxMockupDocText
    if ([string]::IsNullOrEmpty($docText)) { return $null }
    $lines = Split-DocLines $docText
    foreach ($b in (Get-FencedBlocks -Lines $lines)) {
        $joined = ($b.lines -join "`n")
        if ($joined -match '##\s*方案简报') { return $b }
    }
    return $null
}

function Get-BriefBaselineLines {
    $text = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'brief-off-baseline.md')
    if ($null -eq $text) { return @() }
    return @(Split-DocLines $text | Where-Object { $_.Trim().Length -gt 0 })
}

function Test-LineSubsequence {
    # 基线行是否按序全部出现在目标行集中（允许中间穿插新增行：升级只能纯增，不能改写/删除基线行）
    param([string[]]$Baseline, [string[]]$Actual)
    $missing = New-Object System.Collections.ArrayList
    $cursor = 0
    foreach ($b in $Baseline) {
        $found = -1
        for ($i = $cursor; $i -lt $Actual.Count; $i++) {
            if ($Actual[$i].Trim() -eq $b.Trim()) { $found = $i; break }
        }
        if ($found -lt 0) { [void]$missing.Add($b) } else { $cursor = $found + 1 }
    }
    return @{ ok = ($missing.Count -eq 0); missing = @($missing) }
}

function Get-SchemaObjectBlocks {
    param([string]$DocText = $null)
    if ([string]::IsNullOrEmpty($DocText)) { $DocText = Get-UxMockupDocText }
    $lines = Split-DocLines $DocText
    $out = New-Object System.Collections.ArrayList
    foreach ($b in (Get-FencedBlocks -Lines $lines)) {
        if ($b.lang -notmatch '^json') { continue }
        $obj = ConvertFrom-JsonSafe ($b.lines -join "`n")
        if ($null -ne $obj) { [void]$out.Add(@{ block = $b; obj = $obj }) }
    }
    return @($out)
}

function Get-ManifestVariantKeys {
    param([string]$DocText = $null)
    foreach ($x in (Get-SchemaObjectBlocks -DocText $DocText)) {
        $names = @($x.obj.PSObject.Properties.Name)
        if ($names -contains 'variants' -and @($x.obj.variants).Count -gt 0) {
            return @($x.obj.variants[0].PSObject.Properties.Name)
        }
    }
    return @()
}

function Get-FinalIndexMockupKeys {
    param([string]$DocText = $null)
    foreach ($x in (Get-SchemaObjectBlocks -DocText $DocText)) {
        $names = @($x.obj.PSObject.Properties.Name)
        if ($names -contains 'mockups' -and @($x.obj.mockups).Count -gt 0) {
            return @($x.obj.mockups[0].PSObject.Properties.Name)
        }
    }
    return @()
}

function Get-SchemaKeyLine {
    # 返回 schema 围栏块内含该键的行（用于「可选」标注就近判定）
    param([string]$Key, [string]$DocText = $null)
    foreach ($x in (Get-SchemaObjectBlocks -DocText $DocText)) {
        foreach ($l in $x.block.lines) { if ($l -match ('["'']' + [regex]::Escape($Key) + '["'']\s*:')) { return $l } }
    }
    return $null
}

function Get-LineWindow {
    # 以首个命中针的行号为锚，取 ±Radius 行的原文窗口
    param([string[]]$Lines, [string]$Needle, [int]$Radius = 25)
    $idx = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match $Needle) { $idx = $i; break } }
    if ($idx -lt 0) { return '' }
    $from = [Math]::Max(0, $idx - $Radius)
    $to = [Math]::Min($Lines.Count - 1, $idx + $Radius)
    return (($Lines[$from..$to]) -join "`n")
}

function Get-SubsectionText {
    # 取标题（如 '### manifest.json'）到下一个同级/更高级标题之间的原文；找不到返回 ''
    param([string[]]$Lines, [string]$HeadingNeedle)
    $start = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match $HeadingNeedle) { $start = $i; break } }
    if ($start -lt 0) { return '' }
    $level = ([regex]::Match($Lines[$start], '^(#+)')).Groups[1].Value.Length
    if ($level -le 0) { $level = 3 }
    $end = $Lines.Count - 1
    for ($i = $start + 1; $i -lt $Lines.Count; $i++) {
        $m = [regex]::Match($Lines[$i], '^(#{1,6})\s')
        if ($m.Success -and $m.Groups[1].Value.Length -le $level) { $end = $i - 1; break }
    }
    return (($Lines[$start..$end]) -join "`n")
}

# ---------------------------------------------------------------------------
# 分层真相源（#1 已交付；#2 只读消费）
# ---------------------------------------------------------------------------
function Get-UxSkillIndex {
    $path = Join-Path (Get-UxSkillRecordDir) 'index.json'
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $path)
    if ($null -eq $obj) { return $null }
    return $obj
}

function Get-TruthSourceRecords {
    $index = Get-UxSkillIndex
    if ($null -eq $index) { return @() }
    $out = New-Object System.Collections.ArrayList
    foreach ($s in @($index.skills)) {
        $recordName = $s.record
        if ([string]::IsNullOrEmpty($recordName)) { $recordName = ($s.skill + '.json') }
        $obj = ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path (Get-UxSkillRecordDir) $recordName))
        if ($null -eq $obj) { continue }
        [void]$out.Add(@{
            skill = $s.skill
            name = $s.name
            moments = @($s.moments)
            ruleset_version = $s.ruleset_version
            pinned_ref = $s.pinned_ref
            record_file = $recordName
            rules = @($obj.rules)
        })
    }
    return @($out)
}

function Get-TruthSourceRules {
    param([string]$Skill, [string]$Layer = $null, [string]$Usage = $null)
    $rec = @(Get-TruthSourceRecords | Where-Object { $_.skill -eq $Skill })
    if ($rec.Count -eq 0) { return @() }
    $rules = @($rec[0].rules)
    if ($Layer) { $rules = @($rules | Where-Object { $_.layer -eq $Layer }) }
    if ($Usage) { $rules = @($rules | Where-Object { @($_.usage) -contains $Usage }) }
    return @($rules)
}

function Invoke-LayersCli {
    # 首选读侧 CLI（#1 交付的机械判定入口）；CLI 缺席时由调用方回落记录 JSON
    param([string]$Skill, [string]$Layer = $null, [string]$Usage = $null)
    $cmd = Join-Path (Get-AdapterRepoRoot) 'rdd-engine\scripts\ux-skill-policy.cmd'
    if (-not (Test-Path -LiteralPath $cmd)) { return @{ ok = $false; error = 'ux-skill-policy CLI 未定位' } }
    $cliArgs = @('-Command', 'Layers', '-Skill', $Skill, '-Root', (Get-AdapterRepoRoot), '-Json')
    if ($Layer) { $cliArgs += @('-Layer', $Layer) }
    if ($Usage) { $cliArgs += @('-Usage', $Usage) }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = (& $cmd @cliArgs 2>&1 | Out-String); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { return @{ ok = $false; error = ("CLI exit=" + $code + ' ' + $raw.Trim()) } }
    $obj = ConvertFrom-JsonSafe $raw
    if ($null -eq $obj) { return @{ ok = $false; error = 'CLI 输出非 JSON' } }
    return @{ ok = $true; data = $obj; rules = @($obj.rules); totals = $obj.totals }
}

# ---------------------------------------------------------------------------
# 简报契约锚（gating：实现缺席 → 用例 skip，而非假红）
# ---------------------------------------------------------------------------
function Get-BriefBlockAnchors {
    # 简报模板契约锚：两段是否存在、是否标注 on-only（off 态零残留门）
    $docText = Get-UxMockupDocText
    if ([string]::IsNullOrEmpty($docText)) { $docText = '' }
    $docLines = Split-DocLines $docText
    $block = Get-BriefBlock
    $blockText = ''
    if ($null -ne $block) { $blockText = ($block.lines -join "`n") }
    $hasDesignDecisions = ($blockText -match '设计决策') -and ($blockText -match '布局') -and ($blockText -match '焦点') -and ($blockText -match '品牌')
    $hasCraftSection = ($blockText -match '工艺规则')
    $craftIdText = $hasCraftSection -and (($blockText -match '(?i)\bID\b') -or ($blockText -match 'id\+text') -or ($blockText -match 'ID \+ text'))
    $onOnlyMarked = ($blockText -notmatch '设计决策') -and ($blockText -notmatch '工艺规则')
    if (-not $onOnlyMarked) {
        $near = Get-LineWindow -Lines $docLines -Needle '##\s*方案简报' -Radius 18
        $onOnlyMarked = ($near -match 'on\s*态') -or ($near -match '仅\s*on') -or ($blockText -match 'on\s*态') -or ($blockText -match '仅\s*on')
    }
    return @{
        docText = $docText
        docLines = $docLines
        block = $block
        blockText = $blockText
        hasDesignDecisions = $hasDesignDecisions
        hasCraftSection = $hasCraftSection
        craftIdText = $craftIdText
        onOnlyMarked = $onOnlyMarked
    }
}

function Get-LayerDeclarationAnchors {
    # 两层拆分声明（#1 契约已交付，此处核对仍成立）
    param([string]$DocText)
    $aestheticYieldDecl = ($DocText -match '美学[^\r\n]{0,30}让位方向') -or ($DocText -match '美学层[^\r\n]{0,30}(永不进|不进简报|不内联)')
    $aestheticSignalMount = ($DocText -match '风格信号') -and ($DocText -match '用户覆盖') -and ($DocText -match '美学')
    return @{ aestheticYieldDecl = $aestheticYieldDecl; aestheticSignalMount = $aestheticSignalMount }
}

function Get-TraceFieldAnchors {
    # 留痕字段：schema 键 + 「可选」是否就近绑定到该键本身
    param([string]$DocText, [string[]]$DocLines)
    $variantKeys = Get-ManifestVariantKeys -DocText $DocText
    $mockupKeys = Get-FinalIndexMockupKeys -DocText $DocText
    $traceVariantKey = $null
    foreach ($k in $variantKeys) { if ($k -match '(?i)skill') { $traceVariantKey = $k; break } }
    $traceMockupKey = $null
    foreach ($k in $mockupKeys) { if ($k -match '(?i)skill') { $traceMockupKey = $k; break } }
    $manifestSectionText = Get-SubsectionText -Lines $DocLines -HeadingNeedle '^#{2,4}\s*manifest\.json'
    $finalIndexSectionText = Get-SubsectionText -Lines $DocLines -HeadingNeedle '^#{2,4}\s*final-index\.json'
    $traceOptional = $false
    if ($traceVariantKey -or $traceMockupKey) {
        $keyNames = @($traceVariantKey, $traceMockupKey) | Where-Object { $_ }
        foreach ($k in $keyNames) {
            foreach ($line in $DocLines) {
                $mentionsKey = ($line -match ('`' + [regex]::Escape($k) + '`')) -or
                    ($line -match ('["'']' + [regex]::Escape($k) + '["'']\s*:')) -or
                    ($line -match ([regex]::Escape($k) + '\s*[：:]'))
                if ($mentionsKey -and ($line -match '可选')) { $traceOptional = $true }
            }
        }
    }
    return @{
        variantKeys = $variantKeys
        mockupKeys = $mockupKeys
        manifestSectionText = $manifestSectionText
        finalIndexSectionText = $finalIndexSectionText
        traceVariantKey = $traceVariantKey
        traceMockupKey = $traceMockupKey
        traceOptional = $traceOptional
    }
}

function Get-FlowAndCostAnchors {
    # 单稿/迭代轮路径的升级引用 + 成本口径声明
    param([string]$DocText, [string[]]$DocLines)
    $singleAnchor = ($DocText -match '无分歧空间') -and ($DocText -match '单稿')
    $iterationAnchor = ($DocText -match '###\s*迭代流程')
    $singleUpgraded = $false
    $iterationUpgraded = $false
    if ($singleAnchor) {
        $w = Get-LineWindow -Lines $DocLines -Needle '无分歧空间' -Radius 12
        $singleUpgraded = ($w -match '简报') -and (($w -match '设计决策') -or ($w -match '工艺规则') -or ($w -match '升级'))
    }
    if ($iterationAnchor) {
        $w = Get-LineWindow -Lines $DocLines -Needle '###\s*迭代流程' -Radius 20
        $iterationUpgraded = ($w -match '简报') -and (($w -match '设计决策') -or ($w -match '工艺规则') -or ($w -match '升级'))
    }
    $costWindow = ''
    foreach ($l in $DocLines) {
        if ($l -match '(?<![A-Za-z])token(?![A-Za-z])' -and $l -match '(增幅|阈值|测量|预算|成本)') { $costWindow += $l + "`n" }
    }
    $costMethodDecl = ($costWindow.Trim().Length -gt 0)
    $costThreshold = $null
    $m = [regex]::Match($DocText, '(?<![A-Za-z])token(?![A-Za-z])[^\r\n]{0,80}?(≤|<=|不超过)\s*([0-9]+(?:\.[0-9]+)?)\s*%')
    if ($m.Success) { $costThreshold = [double]$m.Groups[2].Value / 100.0 }
    return @{
        singleAnchor = $singleAnchor
        iterationAnchor = $iterationAnchor
        singleUpgraded = $singleUpgraded
        iterationUpgraded = $iterationUpgraded
        costMethodDecl = $costMethodDecl
        costThreshold = $costThreshold
    }
}

function Get-BriefContractAnchors {
    # 组合锚：块级 / 声明级 / 留痕级 / 流程与成本级（保持单一返回值供用例消费）
    $blockA = Get-BriefBlockAnchors
    $declA = Get-LayerDeclarationAnchors -DocText $blockA.docText
    $traceA = Get-TraceFieldAnchors -DocText $blockA.docText -DocLines $blockA.docLines
    $flowA = Get-FlowAndCostAnchors -DocText $blockA.docText -DocLines $blockA.docLines
    return @{
        docText = $blockA.docText
        docLines = $blockA.docLines
        briefBlock = $blockA.block
        blockText = $blockA.blockText
        hasDesignDecisions = $blockA.hasDesignDecisions
        hasCraftSection = $blockA.hasCraftSection
        craftIdText = $blockA.craftIdText
        onOnlyMarked = $blockA.onOnlyMarked
        aestheticYieldDecl = $declA.aestheticYieldDecl
        aestheticSignalMount = $declA.aestheticSignalMount
        variantKeys = $traceA.variantKeys
        mockupKeys = $traceA.mockupKeys
        manifestSectionText = $traceA.manifestSectionText
        finalIndexSectionText = $traceA.finalIndexSectionText
        traceVariantKey = $traceA.traceVariantKey
        traceMockupKey = $traceA.traceMockupKey
        traceOptional = $traceA.traceOptional
        singleAnchor = $flowA.singleAnchor
        iterationAnchor = $flowA.iterationAnchor
        singleUpgraded = $flowA.singleUpgraded
        iterationUpgraded = $flowA.iterationUpgraded
        costMethodDecl = $flowA.costMethodDecl
        costThreshold = $flowA.costThreshold
    }
}

# ---------------------------------------------------------------------------
# brief composer（可选实现面）
# ---------------------------------------------------------------------------
function Find-BriefComposer {
    $root = Get-AdapterRepoRoot
    $candidates = New-Object System.Collections.ArrayList
    if ($env:RDD_UX_BRIEF_COMPOSER) { [void]$candidates.Add($env:RDD_UX_BRIEF_COMPOSER) }
    foreach ($rel in @(
            'rdd-engine\scripts\ux-dispatch-brief.cmd',
            'rdd-engine\scripts\ux-dispatch-brief.ps1',
            'rdd-engine\scripts\ux-brief-compose.cmd',
            'rdd-engine\scripts\ux-brief-compose.ps1',
            'rdd-engine\scripts\ux-brief.cmd',
            'rdd-ux\scripts\ux-brief.cmd')) {
        [void]$candidates.Add((Join-Path $root $rel))
    }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return $null
}

function Invoke-BriefCompose {
    param([string]$Mode = 'on', [string]$Direction = 'a', [string]$Skill = $null, [string]$SignalSkill = $null)
    $composer = Find-BriefComposer
    if (-not $composer) { return @{ ok = $false; unavailable = $true; error = 'brief composer 未交付（文档驱动实现形态下无 CLI）' } }
    $cliArgs = @('-Compose', '-Mode', $Mode, '-Direction', $Direction, '-Json')
    if ($Skill) { $cliArgs += @('-Skill', $Skill) }
    if ($SignalSkill) { $cliArgs += @('-SignalSkill', $SignalSkill) }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = (& $composer @cliArgs 2>&1 | Out-String); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { return @{ ok = $false; error = ("composer exit=" + $code + ' ' + $raw.Trim()) } }
    $obj = ConvertFrom-JsonSafe $raw
    if ($null -eq $obj) { return @{ ok = $false; error = 'composer 输出非 JSON' } }
    return @{ ok = $true; data = $obj }
}

# ---------------------------------------------------------------------------
# 夹具读取
# ---------------------------------------------------------------------------
function Get-BaselineVariantKeys { return @((ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'manifest-variant-baseline-keys.json'))).keys) }
function Get-BaselineMockupKeys { return @((ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'final-index-mockup-baseline-keys.json'))).keys) }
function Get-OldManifestFixture { return (ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'old-manifest-no-trace.json'))) }
function Get-OldFinalIndexFixture { return (ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'old-final-index-no-trace.json'))) }

function Get-GalleryConsumedKeys {
    $t = Read-Utf8Text (Get-UxGalleryTemplatePath)
    if ([string]::IsNullOrEmpty($t)) { return @() }
    $set = New-Object System.Collections.ArrayList
    foreach ($m in [regex]::Matches($t, '\bv\.([A-Za-z_][A-Za-z0-9_]*)')) {
        $k = $m.Groups[1].Value
        if (-not ($set -contains $k)) { [void]$set.Add($k) }
    }
    return @($set | Sort-Object)
}

function Get-GalleryVariantFilter {
    $t = Read-Utf8Text (Get-UxGalleryTemplatePath)
    if ([string]::IsNullOrEmpty($t)) { return $null }
    $m = [regex]::Match($t, '\.filter\(function\s*\(\s*v\s*\)\s*\{[^}]*\}')
    if ($m.Success) { return $m.Value }
    return $null
}
