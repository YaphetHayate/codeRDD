#Requires -Version 5.1
# comparison-adapter.ps1 — ux-comparison-mode QA 适配层
# （archive 2026-12-07-ux-design-skill-injection，任务 #3 / 节点 n10，QA 时机一·测试先行）
#
# 用例套件与本需求实现只经本文件耦合：断言写在需求可观测面（对照模式流程声明、
# manifest 成对标注、留痕 source=control / 「对照 · 无 skill」、共享参数逐字一致、
# 独立开关与 off 互斥、执行器方案），实现形态（键名 / 落盘路径 / CLI 形态）全部收口在这里。
# VERIFY 期按实现形状重绑本文件，不改用例断言语义（qa-workflow「测试先行形态」）。
#
# 绑定契约（逐层降级）：
#   1) 文档契约锚：rdd-ux/references/mockup-generation.md 的 fork-join 流程 / 方案简报 /
#      manifest schema / 留痕契约；rdd-ux/references/design-skills/README.md 的 policy schema。
#   2) 机读开关：policy.example.json / ux_subagent.json / 文档 JSON 围栏中的顶层开关键
#      （键名匹配 compar|对照|pair；值形 bool / {enabled} / on-off 字符串均可）。
#   3) 读侧 CLI：rdd-engine/scripts/ux-skill-policy.cmd -Command Resolve -Root <隔离根> -Json
#      —— 只用于「off + 对照开关」互斥不报错的机械观测（退出码 0 / extensions 透出）。
#   4) brief composer（可选）：若 DEV 交付 `-Compose ... -Comparison` 能力，则实测对照简报
#      与配对简报的逐字差异；缺席时降级为文档契约锚，不制造假红。
#
# Compose 对照契约（VERIFY 期若形态不同，只改 Invoke-ComparisonCompose 内部映射）：
#   & <composer> -Compose -Mode on -Direction <a|b|c> -Comparison -Skill <id> -Json
#   输出 JSON（至少）：{ "comparison": true, "pair": "a", "mainVariable": "...",
#                        "sections": { "designDecisions": {}, "craftRules": [] } }
#   —— 对照稿与配对稿共享 mainVariable / 共享参数；sections 两段为空。

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# 基础路径与读取
# ---------------------------------------------------------------------------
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
function Get-UxSubagentPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\ux_subagent.json') }
function Get-PolicyExamplePath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\design-skills\policy.example.json') }
function Get-SkillReadmePath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\design-skills\README.md') }
function Get-ExecutorDir { return (Join-Path (Get-AdapterRepoRoot) '.opencode\agent') }

function Get-UxMockupDocText { return (Read-Utf8Text (Get-UxMockupDocPath)) }
function Get-UxSkillDocText { return (Read-Utf8Text (Get-UxSkillDocPath)) }

# ---------------------------------------------------------------------------
# 文档结构解析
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

function Get-JsonBlocksFromText {
    param([string]$Text)
    $out = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    foreach ($b in (Get-FencedBlocks -Lines (Split-DocLines $Text))) {
        if ($b.lang -notmatch '^json') { continue }
        $obj = ConvertFrom-JsonSafe ($b.lines -join "`n")
        if ($null -ne $obj) { [void]$out.Add(@{ block = $b; obj = $obj }) }
    }
    return @($out)
}

function Get-SchemaObjectBlocks {
    param([string]$DocText = $null)
    if ([string]::IsNullOrEmpty($DocText)) { $DocText = Get-UxMockupDocText }
    return @(Get-JsonBlocksFromText $DocText)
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

function Get-LineWindow {
    param([string[]]$Lines, [string]$Needle, [int]$Radius = 25)
    $idx = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match $Needle) { $idx = $i; break } }
    if ($idx -lt 0) { return '' }
    $from = [Math]::Max(0, $idx - $Radius)
    $to = [Math]::Min($Lines.Count - 1, $idx + $Radius)
    return (($Lines[$from..$to]) -join "`n")
}

function Get-SubsectionText {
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

function Get-ComparisonSectionText {
    # 对照模式的交付面文本：优先「含『对照』的独立小节」；未交付时退化为各「对照」行 ±4 行窗口
    param([string[]]$DocLines)
    $heading = -1
    for ($i = 0; $i -lt $DocLines.Count; $i++) {
        if ($DocLines[$i] -match '^#{2,4}\s*[^\r\n]*对照') { $heading = $i; break }
    }
    if ($heading -ge 0) {
        $level = ([regex]::Match($DocLines[$heading], '^(#+)')).Groups[1].Value.Length
        $end = $DocLines.Count - 1
        for ($i = $heading + 1; $i -lt $DocLines.Count; $i++) {
            $m = [regex]::Match($DocLines[$i], '^(#{1,6})\s')
            if ($m.Success -and $m.Groups[1].Value.Length -le $level) { $end = $i - 1; break }
        }
        return (($DocLines[$heading..$end]) -join "`n")
    }
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $DocLines.Count; $i++) {
        if ($DocLines[$i] -match '对照') {
            $from = [Math]::Max(0, $i - 4); $to = [Math]::Min($DocLines.Count - 1, $i + 4)
            [void]$sb.AppendLine((($DocLines[$from..$to]) -join "`n"))
            [void]$sb.AppendLine('')
        }
    }
    return $sb.ToString()
}

# ---------------------------------------------------------------------------
# 基线事实（执行器 / 方向定义库 / 共享参数）
# ---------------------------------------------------------------------------
function Get-ManagedExecutors {
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text (Get-UxSubagentPath))
    if ($null -eq $obj) { return @() }
    return @($obj.managed)
}

function Get-ExecutorFileNames {
    $dir = Get-ExecutorDir
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    return @(Get-ChildItem -LiteralPath $dir -Filter 'ux-mockup-*.md' -File | ForEach-Object { $_.Name })
}

function Get-UxExecutorTrio { return @('ux-mockup-a', 'ux-mockup-b', 'ux-mockup-c') }

function Get-DirectionMainVariables {
    $doc = Get-UxMockupDocText
    if ([string]::IsNullOrEmpty($doc)) { return @() }
    return @([regex]::Matches($doc, '-\s*\*\*主变量\*\*：\s*([^\r\n]+)') | ForEach-Object { $_.Groups[1].Value.Trim() })
}

function Test-ExecutorPurity {
    # 执行器是纯执行体：不持有方向定义（判断依据为执行器正文的显式声明，而非单词是否出现）
    param([string]$Text)
    return ($Text -match '不持有任何方向定义|纯执行体')
}

# ---------------------------------------------------------------------------
# 机读对照开关（policy.example / ux_subagent / 文档 JSON 围栏 / 文档散文声明）
# ---------------------------------------------------------------------------
function Test-ComparisonKeyName {
    param([string]$Name)
    return ($Name -match '(?i)compar|对照|pair_?mode|pairMode|paired')
}

function Test-ComparisonToggleValue {
    param($Value)
    if ($null -eq $Value) { return $false }
    if ($Value -is [bool]) { return [bool]$Value }
    if ($Value -is [string]) { return ([string]$Value -match '^(?i)(on|true|enabled|yes|1|开)$') }
    $names = @($Value.PSObject.Properties.Name)
    foreach ($n in @('enabled', 'on', 'enable')) {
        if ($names -contains $n) { return [bool]$Value.$n }
    }
    return $false
}

function Get-ComparisonSwitch {
    # 返回 @{ found; where; key; value }；where ∈ policy.example.json / ux_subagent.json / json-fence / doc-prose
    $result = @{ found = $false; where = ''; key = ''; value = $null }
    $fileSources = @(
        @{ where = 'policy.example.json'; text = (Read-Utf8Text (Get-PolicyExamplePath)) },
        @{ where = 'ux_subagent.json';    text = (Read-Utf8Text (Get-UxSubagentPath)) },
        @{ where = 'README.md';           text = (Read-Utf8Text (Get-SkillReadmePath)) }
    )
    foreach ($s in $fileSources) {
        if ([string]::IsNullOrEmpty($s.text)) { continue }
        $obj = ConvertFrom-JsonSafe $s.text
        if ($null -ne $obj) {
            foreach ($p in @($obj.PSObject.Properties)) {
                if (Test-ComparisonKeyName $p.Name) {
                    $result.found = $true; $result.where = $s.where; $result.key = $p.Name; $result.value = $p.Value
                    return $result
                }
            }
        }
        foreach ($x in (Get-JsonBlocksFromText $s.text)) {
            foreach ($p in @($x.obj.PSObject.Properties)) {
                if (Test-ComparisonKeyName $p.Name) {
                    $result.found = $true; $result.where = $s.where; $result.key = $p.Name; $result.value = $p.Value
                    return $result
                }
            }
        }
    }
    $docText = Get-UxMockupDocText
    if (-not [string]::IsNullOrEmpty($docText)) {
        foreach ($x in (Get-SchemaObjectBlocks -DocText $docText)) {
            foreach ($p in @($x.obj.PSObject.Properties)) {
                if (Test-ComparisonKeyName $p.Name) {
                    $result.found = $true; $result.where = 'json-fence'; $result.key = $p.Name; $result.value = $p.Value
                    return $result
                }
            }
        }
        if ($docText -match '(?i)(comparison[a-z_]*|对照[^\r\n]{0,10}(开关|模式))' -and $docText -match '开关|enabled') {
            # 散文回退也必须同句出现「对照 + 开关」，避免命中基线里互不相干的「开关」/「对照模式」句
            $switchLine = $null
            foreach ($l in $docLines) {
                if ($l -match '对照' -and $l -match '开关|enabled|toggle|配置项|on/off') { $switchLine = $l; break }
            }
            if ($null -ne $switchLine) {
                $result.found = $true; $result.where = 'doc-prose'; $result.key = 'comparison'; $result.value = $null
            }
        }
    }
    return $result
}

# ---------------------------------------------------------------------------
# 对照模式契约锚
# ---------------------------------------------------------------------------
function Get-ComparisonFlowFlags {
    # 流程面标志：独立小节 / 额外路声明（排除 #2 成本口径句）/ 仅剥两段契约
    param([string]$DocText, [string[]]$DocLines, [string]$ComparisonText)
    $hasComparisonHeading = $false
    foreach ($l in $DocLines) { if ($l -match '^#{2,4}\s*[^\r\n]*对照') { $hasComparisonHeading = $true; break } }

    $extraWords = '(额外|多派|多出|\+\s*1|第四|第\s*4|4\s*路|一路)'
    $extraPathLine = $null
    foreach ($l in $DocLines) {
        if ($l -match '对照' -and $l -match $extraWords -and ($l -notmatch '不计入|成本|token')) { $extraPathLine = $l; break }
    }
    $extraPathDeclared = ($null -ne $extraPathLine)
    $conditionalExtraPath = ($null -ne $extraPathLine) -and
        (($extraPathLine -match '(开启|on\s*态|仅[^\r\n]{0,10}开)') -or ($ComparisonText -match ('(开启|on\s*态|仅[^\r\n]{0,10}开)[^\r\n]{0,80}' + $extraWords)))

    $briefOnlyTwoSegments = ($DocText -match '剥去[^\r\n]{0,40}设计决策[^\r\n]{0,20}工艺规则') -or
        ($DocText -match '设计决策[^\r\n]{0,20}工艺规则[^\r\n]{0,20}(两段|省略)')
    $omitAllInjection = ($DocText -match '两段即全部[^\r\n]{0,30}注入') -or ($DocText -match '别无其他注入点')
    return @{
        hasComparisonHeading  = $hasComparisonHeading
        extraPathDeclared     = $extraPathDeclared
        conditionalExtraPath  = $conditionalExtraPath
        briefOnlyTwoSegments  = $briefOnlyTwoSegments
        omitAllInjection      = $omitAllInjection
    }
}

function Get-ComparisonDeliveryFlags {
    # 交付面标志：成对标注 / 模型 / 共享参数 / 定稿排除 / control 留痕 / 成本 / 互斥 / 执行器 / 开关与交付门
    param([string]$DocText, [string[]]$DocLines, [string]$ComparisonText, [string]$ManifestSectionText, [string[]]$VariantKeys)
    $pairAnnotation = ($ManifestSectionText -match '(?i)pair|配对|成对|linked') -or
        (@($VariantKeys | Where-Object { Test-ComparisonKeyName $_ }).Count -gt 0)
    $modelAligned = ($ComparisonText -match '模型') -and ($ComparisonText -match '(相同|一致|复用|沿用|同款|同一)')
    $sharedParamsVerbatim = ($ComparisonText -match '共享参数') -and ($ComparisonText -match '(逐字一致|完全一致|一致)')
    $noFinalCandidate = ($DocText -match '不进入定稿候选') -or ($DocText -match '不参与[^\r\n]{0,20}(A/B/C|选)') -or ($DocText -match '仅作参照')
    $traceControl = ($ComparisonText -match '(?i)control') -and (($DocText -match '对照[^\r\n]{0,10}无\s*skill') -or ($ComparisonText -match '对照[^\r\n]{0,10}无\s*skill'))
    $costExcluded = ($DocText -match '对照模式不计入')
    $mutualExclusion = ($DocText -match '对照[^\r\n]{0,100}(隐含|自动开启|拒绝|提示|不报错|互斥)') -or
        ($DocText -match '(off|关闭)[^\r\n]{0,60}对照[^\r\n]{0,60}(隐含|自动开启|拒绝|提示|不报错|互斥)')
    $executorLine = $null
    foreach ($l in $DocLines) {
        if ($l -match '对照' -and $l -match '(执行器|agent)' -and $l -match '(第四|第\s*4|复用|沿用|四名|4\s*名)') { $executorLine = $l; break }
    }
    $executorDecision = ($null -ne $executorLine)

    # 交付门由 Get-ComparisonAnchors 汇总 flow + delivery 标志后计算；此处只产出面标志
    $switchInfo = Get-ComparisonSwitch
    return @{
        pairAnnotation      = $pairAnnotation
        modelAligned        = $modelAligned
        sharedParamsVerbatim = $sharedParamsVerbatim
        noFinalCandidate    = $noFinalCandidate
        traceControl        = $traceControl
        costExcluded        = $costExcluded
        mutualExclusion     = $mutualExclusion
        executorDecision    = $executorDecision
        switch              = $switchInfo
        structuralDelivered = $structuralDelivered
    }
}

function Get-ComparisonAnchors {
    $docText = Get-UxMockupDocText
    if ([string]::IsNullOrEmpty($docText)) { $docText = '' }
    $docLines = Split-DocLines $docText
    $manifestSectionText = Get-SubsectionText -Lines $docLines -HeadingNeedle '^#{2,4}\s*manifest\.json'
    $finalIndexSectionText = Get-SubsectionText -Lines $docLines -HeadingNeedle '^#{2,4}\s*final-index\.json'
    $comparisonText = Get-ComparisonSectionText -DocLines $docLines
    $variantKeys = Get-ManifestVariantKeys -DocText $docText

    $flow = Get-ComparisonFlowFlags -DocText $docText -DocLines $docLines -ComparisonText $comparisonText
    $delivery = Get-ComparisonDeliveryFlags -DocText $docText -DocLines $docLines -ComparisonText $comparisonText -ManifestSectionText $manifestSectionText -VariantKeys $variantKeys
    # 交付门：至少一个 #3 结构性交付物才激活行为用例；仅 #2 交接面的两段/成本句不足以激活
    $structuralDelivered = $flow.hasComparisonHeading -or $delivery.pairAnnotation -or $delivery.switch.found -or
        $delivery.noFinalCandidate -or $delivery.modelAligned -or $delivery.sharedParamsVerbatim -or
        $delivery.executorDecision -or $flow.extraPathDeclared

    return @{
        docText = $docText
        docLines = $docLines
        manifestSectionText = $manifestSectionText
        finalIndexSectionText = $finalIndexSectionText
        comparisonText = $comparisonText
        hasComparisonHeading = $flow.hasComparisonHeading
        flowCountDeclared = $structuralDelivered
        structuralDelivered = $structuralDelivered
        extraPathDeclared = $flow.extraPathDeclared
        conditionalExtraPath = $flow.conditionalExtraPath
        briefOnlyTwoSegments = $flow.briefOnlyTwoSegments
        omitAllInjection = $flow.omitAllInjection
        pairAnnotation = $delivery.pairAnnotation
        modelAligned = $delivery.modelAligned
        sharedParamsVerbatim = $delivery.sharedParamsVerbatim
        noFinalCandidate = $delivery.noFinalCandidate
        traceControl = $delivery.traceControl
        costExcluded = $delivery.costExcluded
        mutualExclusion = $delivery.mutualExclusion
        executorDecision = $delivery.executorDecision
        variantKeys = $variantKeys
        switch = $delivery.switch
        manifestHasControl = ($manifestSectionText -match '(?i)control')
    }
}

# ---------------------------------------------------------------------------
# 读侧 CLI（隔离根）
# ---------------------------------------------------------------------------
function Invoke-PolicyResolve {
    param([string]$Root)
    $cmd = Join-Path (Get-AdapterRepoRoot) 'rdd-engine\scripts\ux-skill-policy.cmd'
    if (-not (Test-Path -LiteralPath $cmd)) { return @{ ok = $false; exit = -1; error = 'ux-skill-policy CLI 未定位'; data = $null } }
    $cliArgs = @('-Command', 'Resolve', '-Root', $Root, '-Json')
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = (& $cmd @cliArgs 2>&1 | Out-String); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    $obj = ConvertFrom-JsonSafe $raw
    return @{ ok = ($code -eq 0); exit = $code; error = $raw.Trim(); data = $obj }
}

function New-PolicyIsolationRoot {
    # 在临时根下写 .rdd/design-skills/policy.json：mode=off + 开启对照开关
    param([string]$ComparisonKey)
    $example = ConvertFrom-JsonSafe (Read-Utf8Text (Get-PolicyExamplePath))
    if ($null -eq $example) { return $null }
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('uxcmp-' + [guid]::NewGuid().ToString('N'))
    $dir = Join-Path $root '.rdd\design-skills'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $example.mode = 'off'
    if (-not [string]::IsNullOrEmpty($ComparisonKey)) {
        if (@($example.PSObject.Properties.Name) -contains $ComparisonKey) {
            $v = $example.$ComparisonKey
            if ($v -is [bool]) { $example.$ComparisonKey = $true }
            elseif ($v -is [string]) { $example.$ComparisonKey = 'on' }
            else {
                $names = @($v.PSObject.Properties.Name)
                if ($names -contains 'enabled') { $v.enabled = $true }
            }
        }
        else {
            $example | Add-Member -NotePropertyName $ComparisonKey -NotePropertyValue $true -Force
        }
    }
    $json = $example | ConvertTo-Json -Depth 8
    [System.IO.File]::WriteAllText((Join-Path $dir 'policy.json'), $json, (New-Object System.Text.UTF8Encoding($false)))
    return $root
}

function Remove-PolicyIsolationRoot {
    param([string]$Root)
    if (-not [string]::IsNullOrEmpty($Root) -and (Test-Path -LiteralPath $Root)) {
        Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
# 规则门机械旁证（VERIFY 补强：对照稿 baseline / sidecar / manifest gate 契约）
# ---------------------------------------------------------------------------
function Copy-GateSkillFixtures {
    # 隔离根只需「策略 on 且 4 skill 就位」；记录/规则集由脚本仓兜底解析，SKILL.md 桩即可
    param([string]$DesignRoot)
    foreach ($s in @('frontend-design', 'impeccable', 'ui-ux-pro-max', 'apple-design')) {
        $dir = Join-Path $DesignRoot ('installed\' + $s)
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $dir 'SKILL.md'), ('# ' + $s), (New-Object System.Text.UTF8Encoding($false)))
    }
}

function New-GateIsolationRoot {
    # 临时项目根：policy mode=on + comparison.enabled=true + 4 skill 占位文件
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('uxcmp-gate-' + [guid]::NewGuid().ToString('N'))
    $designRoot = Join-Path $root '.rdd\design-skills'
    New-Item -ItemType Directory -Path $designRoot -Force | Out-Null
    $pol = ConvertFrom-JsonSafe (Read-Utf8Text (Get-PolicyExamplePath))
    if ($null -eq $pol) { return $null }
    $pol.mode = 'on'
    if (@($pol.PSObject.Properties.Name) -contains 'comparison') { $pol.comparison.enabled = $true }
    else { $pol | Add-Member -NotePropertyName comparison -NotePropertyValue ([pscustomobject]@{ enabled = $true; pair_with = 'a' }) -Force }
    [System.IO.File]::WriteAllText((Join-Path $designRoot 'policy.json'), ($pol | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    Copy-GateSkillFixtures -DesignRoot $designRoot
    return $root
}

function New-GateFixtureMockups {
    # 方向稿：无交互元素、同块对比度合规、无 CDN；对照稿：含 Lorem（硬规则 H-01）→ baseline 只警示
    param([string]$Root)
    $mk = Join-Path $Root 'mockups'
    New-Item -ItemType Directory -Path $mk -Force | Out-Null
    $good = '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8"><title>A</title><style>body{color:#1f2329;background:#fff}</style></head><body><main><h1>商品列表</h1><p>共 24 件商品。</p></main></body></html>'
    $bad = '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="UTF-8"><title>C</title><style>body{color:#1f2329;background:#fff}</style></head><body><main><h1>商品列表</h1><p>Lorem ipsum dolor sit amet.</p></main></body></html>'
    [System.IO.File]::WriteAllText((Join-Path $mk 'direction-a.html'), $good, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText((Join-Path $mk 'control-a.html'), $bad, (New-Object System.Text.UTF8Encoding($false)))
    $manifest = @{
        title = '对照验证'
        variants = @(
            @{ id = 'a'; name = 'A'; type = 'html'; src = 'direction-a.html'; skill = @{ during_generation = 'frontend-design'; pre_brief = 'ui-ux-pro-max'; rulesets = @{}; source = 'policy' } },
            @{ id = 'a-control'; name = 'A · 对照'; type = 'html'; src = 'control-a.html'; pair = 'a'; skill = @{ during_generation = ''; pre_brief = ''; rulesets = @{}; source = 'control' } }
        )
    }
    [System.IO.File]::WriteAllText((Join-Path $mk 'manifest.json'), ($manifest | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
    return $mk
}

function Invoke-GateCli {
    param([string]$Root, [string]$MockupsDir, [string]$Files, [string]$BaselineFiles, [string]$ManifestPath)
    $cmd = Join-Path (Get-AdapterRepoRoot) 'rdd-engine\scripts\ux-mockup-rule-gate.cmd'
    if (-not (Test-Path -LiteralPath $cmd)) { return @{ ok = $false; unavailable = $true; error = 'ux-mockup-rule-gate CLI 未定位' } }
    $cliArgs = @('-Command', 'Check', '-Root', $Root, '-MockupsDir', $MockupsDir, '-Files', $Files,
        '-BaselineFiles', $BaselineFiles, '-Manifest', $ManifestPath, '-Json')
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = (& $cmd @cliArgs 2>&1 | Out-String); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    return @{ ok = ($code -eq 0); exit = $code; data = (ConvertFrom-JsonSafe $raw); raw = $raw }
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

function Invoke-ComparisonCompose {
    param([string]$Mode = 'on', [string]$Direction = 'a', [string]$Skill = $null)
    $composer = Find-BriefComposer
    if (-not $composer) { return @{ ok = $false; unavailable = $true; error = 'brief composer 未交付（文档驱动实现形态下无 CLI）' } }
    $cliArgs = @('-Compose', '-Mode', $Mode, '-Direction', $Direction, '-Comparison', '-Json')
    if ($Skill) { $cliArgs += @('-Skill', $Skill) }
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $raw = (& $composer @cliArgs 2>&1 | Out-String); $code = $LASTEXITCODE }
    finally { $ErrorActionPreference = $prev }
    if ($code -ne 0) { return @{ ok = $false; error = ('composer exit=' + $code + ' ' + $raw.Trim()) } }
    $obj = ConvertFrom-JsonSafe $raw
    if ($null -eq $obj) { return @{ ok = $false; error = 'composer 输出非 JSON' } }
    return @{ ok = $true; data = $obj }
}

# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------
function Get-ForkOffBaseline {
    return (ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'fork-off-baseline.json')))
}