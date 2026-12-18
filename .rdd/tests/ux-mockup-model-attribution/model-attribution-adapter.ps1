#Requires -Version 5.1
# model-attribution-adapter.ps1 — 「视觉稿模型标注」QA 适配层
# （archive 2026-12-11-ux-flow-sequencing-gates，需求 #4 视觉稿模型标注 / 节点 n13）
#
# 用例套件与本需求实现只经本文件耦合。断言写在需求可观测面：
#   ① manifest.json variants / final-index.json mockups 的模型留痕（provider/model-id）
#   ② 对比页模板每卡渲染出的模型徽标
#   ③ 会话交付消息的「稿 → 模型」对照契约
#   ④ 边界口径（同批同模型 / 对照稿 / 迭代稿 / UX 整合派生稿 / 模型不可得）
#   ⑤ 模型策略机制（inherit / random / pinned）零改动
# 实现形态（键名 / 对象还是字符串 / 渲染函数内部）全部收口在本文件；VERIFY 期按实现形状重绑本文件，
# 不改用例断言语义。
#
# 绑定契约（三层，逐层降级）：
#   1) 文档契约：rdd-ux/references/mockup-generation.md 的 schema 示例 + 留痕契约段 + 边界口径声明
#   2) 模板渲染：rdd-ux/templates/mockup-gallery.html 经 gallery-model-render.mjs 在桩 DOM 真实执行
#      （无浏览器——受限沙箱下 headless 浏览器不可用，tips 20261202T073931Z-QA-0dc5）
#   3) 交付面：rdd-ux/SKILL.md / references/execution-strategy.md / references/self-check.md
#
# 模型留痕形状的探测（不预设 CTO 键名）：
#   记录里任一属性满足下列之一即认定为模型留痕：
#     a. 键名匹配 model / modelId / model_id / attribution / producer / producedBy / by / sourceModel
#     b. 值是对象且同时含 provider + model（modelId / model_id 同义）
#     c. 值是 "provider/model-id" 形式的字符串
#   归一化后 provider / model 非空 = 可解析；两者皆空或值含「未知」 = unknown。

$ErrorActionPreference = 'Stop'

function Get-AdapterRepoRoot {
    return (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
}

function Get-AdapterFixtureDir {
    return (Join-Path $PSScriptRoot 'fixtures')
}

function Get-AdapterTempDir {
    $d = Join-Path $PSScriptRoot '.tmp'
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    return $d
}

function Read-Utf8Text {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8JsonFile {
    param([string]$Path, $Object)
    $json = $Object | ConvertTo-Json -Depth 12
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $json, $enc)
    return $Path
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

function Read-JsonFileSafe {
    param([string]$Path)
    return (ConvertFrom-JsonSafe (Read-Utf8Text $Path))
}

# ---------------------------------------------------------------------------
# 文档入口
# ---------------------------------------------------------------------------
function Get-UxMockupDocPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\mockup-generation.md') }
function Get-UxSkillDocPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\SKILL.md') }
function Get-UxExecutionStrategyPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\execution-strategy.md') }
function Get-UxSelfCheckPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\references\self-check.md') }
function Get-UxGalleryTemplatePath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\templates\mockup-gallery.html') }
function Get-UxSubagentPolicyPath { return (Join-Path (Get-AdapterRepoRoot) 'rdd-ux\ux_subagent.json') }

function Get-UxMockupDocText { return (Read-Utf8Text (Get-UxMockupDocPath)) }
function Get-UxSkillDocText { return (Read-Utf8Text (Get-UxSkillDocPath)) }
function Get-UxExecutionStrategyText { return (Read-Utf8Text (Get-UxExecutionStrategyPath)) }
function Get-UxSelfCheckText { return (Read-Utf8Text (Get-UxSelfCheckPath)) }
function Get-UxGalleryTemplateText { return (Read-Utf8Text (Get-UxGalleryTemplatePath)) }

# 交付面全文（SKILL.md + execution-strategy.md）：交付消息契约可能落在任一处
function Get-UxDeliverySurfaceText {
    return ((Get-UxSkillDocText) + "`n" + (Get-UxExecutionStrategyText))
}

# ---------------------------------------------------------------------------
# 围栏块 / 段落解析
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

function Get-ManifestVariantsObj {
    foreach ($x in (Get-SchemaObjectBlocks)) {
        $names = @($x.obj.PSObject.Properties.Name)
        if ($names -contains 'variants' -and @($x.obj.variants).Count -gt 0) { return @($x.obj.variants) }
    }
    return @()
}

function Get-FinalIndexMockupsObj {
    foreach ($x in (Get-SchemaObjectBlocks)) {
        $names = @($x.obj.PSObject.Properties.Name)
        if ($names -contains 'mockups' -and @($x.obj.mockups).Count -gt 0) { return @($x.obj.mockups) }
    }
    return @()
}

function Get-ManifestVariantKeys {
    # schema 示例内全部 variant 记录的键并集（只增不减的基线比对用）
    $set = New-Object System.Collections.ArrayList
    foreach ($v in (Get-ManifestVariantsObj)) {
        foreach ($n in @($v.PSObject.Properties.Name)) { if (-not ($set -contains $n)) { [void]$set.Add($n) } }
    }
    return @($set)
}

function Get-FinalIndexMockupKeys {
    $set = New-Object System.Collections.ArrayList
    foreach ($m in (Get-FinalIndexMockupsObj)) {
        foreach ($n in @($m.PSObject.Properties.Name)) { if (-not ($set -contains $n)) { [void]$set.Add($n) } }
    }
    return @($set)
}

function Get-RecordKeyUnion {
    # 任意记录集合的键并集（旧夹具 / 运行时生成的 manifest 都用同一比对口径）
    param($Records)
    $set = New-Object System.Collections.ArrayList
    foreach ($r in @($Records)) {
        if ($null -eq $r) { continue }
        foreach ($n in @($r.PSObject.Properties.Name)) { if (-not ($set -contains $n)) { [void]$set.Add($n) } }
    }
    return @($set)
}

function Get-VariantKeysFromManifestObj {
    param($Manifest)
    if ($null -eq $Manifest) { return @() }
    return (Get-RecordKeyUnion -Records @($Manifest.variants))
}

function Get-MockupKeysFromFinalIndexObj {
    param($FinalIndex)
    if ($null -eq $FinalIndex) { return @() }
    return (Get-RecordKeyUnion -Records @($FinalIndex.mockups))
}

function Get-LineWindow {
    param([string[]]$Lines, [string]$Needle, [int]$Radius = 12)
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

# ---------------------------------------------------------------------------
# 模型留痕形状探测（不预设键名）
# ---------------------------------------------------------------------------
function Get-PropCI {
    param($Record, [string[]]$Names)
    if ($null -eq $Record) { return $null }
    $props = @($Record.PSObject.Properties)
    foreach ($want in $Names) {
        foreach ($p in $props) {
            if ($p.Name -ieq $want) { return $p }
        }
    }
    return $null
}

function Test-ModelFieldName {
    param([string]$Name)
    return ($Name -match '(?i)^(model|modelId|model_id|modelName|attribution|producer|producedBy|by|sourceModel)$')
}

function ConvertFrom-ModelString {
    # "provider/model-id" → 归一化；含「未知」→ unknown
    param([string]$Text)
    $t = ('' + $Text).Trim()
    if ($t.Length -eq 0) { return @{ provider = ''; model = ''; unknown = $true } }
    if ($t -match '未知') { return @{ provider = ''; model = ''; unknown = $true; raw = $t } }
    $idx = $t.IndexOf('/')
    if ($idx -gt 0 -and $idx -lt ($t.Length - 1)) {
        return @{ provider = $t.Substring(0, $idx).Trim(); model = $t.Substring($idx + 1).Trim(); unknown = $false; raw = $t }
    }
    return @{ provider = ''; model = $t; unknown = $false; raw = $t }
}

function Resolve-ModelTrace {
    # 在一条 variant / mockup 记录上探测模型留痕；找不到返回 @{ found = $false }
    param($Record)
    if ($null -eq $Record) { return @{ found = $false } }
    $props = @($Record.PSObject.Properties)

    # 第一优先：键名命中
    foreach ($p in $props) {
        if (Test-ModelFieldName $p.Name) { return (Resolve-ModelTraceValue -Key $p.Name -Value $p.Value) }
    }
    # 第二优先：值形状命中（对象含 provider + model）
    foreach ($p in $props) {
        $v = $p.Value
        if ($null -eq $v -or $v -is [string] -or $v -is [ValueType]) { continue }
        $pp = Get-PropCI $v @('provider', 'providerKey')
        $mm = Get-PropCI $v @('model', 'modelId', 'model_id')
        if ($null -ne $pp -and $null -ne $mm) { return (Resolve-ModelTraceValue -Key $p.Name -Value $v) }
    }
    return @{ found = $false }
}

function Resolve-ModelTraceValue {
    param([string]$Key, $Value)
    if ($null -eq $Value) { return @{ found = $false } }
    if ($Value -is [string]) {
        $norm = ConvertFrom-ModelString $Value
        return @{
            found = $true; key = $Key; kind = 'string'
            provider = $norm.provider; model = $norm.model; unknown = $norm.unknown
            name = $null; raw = $Value
        }
    }
    $pp = Get-PropCI $Value @('provider', 'providerKey')
    $mm = Get-PropCI $Value @('model', 'modelId', 'model_id')
    $nn = Get-PropCI $Value @('name', 'friendlyName', 'displayName')
    $uu = Get-PropCI $Value @('unknown', 'unavailable', 'resolved')
    $provider = ''
    $model = ''
    $name = $null
    if ($null -ne $pp -and $null -ne $pp.Value) { $provider = ('' + $pp.Value).Trim() }
    if ($null -ne $mm -and $null -ne $mm.Value) { $model = ('' + $mm.Value).Trim() }
    if ($null -ne $nn -and $null -ne $nn.Value) { $name = ('' + $nn.Value).Trim() }
    $unknown = ($provider.Length -eq 0 -and $model.Length -eq 0)
    if (($model -match '未知') -or ($provider -match '未知')) { $unknown = $true }
    if ($null -ne $uu -and $null -ne $uu.Value) {
        if ($uu.Name -ieq 'unknown' -and $uu.Value -eq $true) { $unknown = $true }
        if ($uu.Name -ieq 'unavailable' -and $uu.Value -eq $true) { $unknown = $true }
        if ($uu.Name -ieq 'resolved' -and $uu.Value -eq $false) { $unknown = $true }
    }
    return @{
        found = $true; key = $Key; kind = 'object'
        provider = $provider; model = $model; unknown = $unknown
        name = $name; raw = $Value
    }
}

function Test-ModelTraceResolvable {
    param($Trace)
    return ($null -ne $Trace) -and ($Trace.found) -and (-not $Trace.unknown) -and ($Trace.provider.Length -gt 0) -and ($Trace.model.Length -gt 0)
}

function Get-ManifestExampleTraceMap {
    # schema 示例里逐 variant 的留痕探测结果（「每稿留痕」的机械面：凡带 src 的示例稿都应有留痕）
    $out = New-Object System.Collections.ArrayList
    foreach ($v in (Get-ManifestVariantsObj)) {
        $t = Resolve-ModelTrace -Record $v
        [void]$out.Add(@{ id = [string]$v.id; src = [string]$v.src; found = $t.found; unknown = $t.unknown; provider = $t.provider; model = $t.model })
    }
    return @($out)
}

function Get-FinalIndexExampleTraceMap {
    $out = New-Object System.Collections.ArrayList
    foreach ($m in (Get-FinalIndexMockupsObj)) {
        $t = Resolve-ModelTrace -Record $m
        [void]$out.Add(@{ id = [string]$m.file; found = $t.found; unknown = $t.unknown; provider = $t.provider; model = $t.model })
    }
    return @($out)
}

function Get-PairTraceConsistency {
    # schema 示例内成对记录（pair 指向存在 id）的模型留痕是否一致
    $variants = @(Get-ManifestVariantsObj)
    $byId = @{}
    foreach ($v in $variants) { $byId[[string]$v.id] = $v }
    $checked = 0
    $violations = New-Object System.Collections.ArrayList
    foreach ($v in $variants) {
        if (-not $v.pair) { continue }
        $pairTargetId = [string]$v.pair
        if (-not $byId.ContainsKey($pairTargetId)) { continue }
        $t1 = Resolve-ModelTrace -Record $v
        $t2 = Resolve-ModelTrace -Record $byId[$pairTargetId]
        if (-not ($t1.found -and $t2.found)) { continue }
        $checked++
        $s1 = 'unknown'; $s2 = 'unknown'
        if (-not $t1.unknown) { $s1 = $t1.provider + '/' + $t1.model }
        if (-not $t2.unknown) { $s2 = $t2.provider + '/' + $t2.model }
        if ($s1 -ne $s2) { [void]$violations.Add([string]$v.id + ':' + $s1 + ' != ' + $s2) }
    }
    return @{ checked = $checked; violations = @($violations) }
}

# ---------------------------------------------------------------------------
# schema 契约（键名 + 可选性 + 语义段）
# ---------------------------------------------------------------------------
function Get-ModelTraceContract {
    param([ValidateSet('manifest', 'finalindex')][string]$Kind = 'manifest')
    $docText = Get-UxMockupDocText
    $docLines = Split-DocLines $docText
    $records = @()
    if ($Kind -eq 'manifest') { $records = Get-ManifestVariantsObj } else { $records = Get-FinalIndexMockupsObj }
    $key = $null
    $trace = $null
    foreach ($r in $records) {
        $t = Resolve-ModelTrace -Record $r
        if ($t.found) { $key = $t.key; $trace = $t; break }
    }
    $sectionText = ''
    if ($Kind -eq 'manifest') { $sectionText = Get-SubsectionText -Lines $docLines -HeadingNeedle '^#{2,4}\s*manifest\.json' }
    else { $sectionText = Get-SubsectionText -Lines $docLines -HeadingNeedle '^#{2,4}\s*final-index\.json' }

    $optional = $false
    if ($key) {
        foreach ($line in $docLines) {
            $mentions = ($line -match ('`' + [regex]::Escape($key) + '`')) -or
                ($line -match ('["'']' + [regex]::Escape($key) + '["'']\s*:')) -or
                ($line -match ([regex]::Escape($key) + '\s*[（(：:]'))
            if ($mentions -and ($line -match '可选')) { $optional = $true }
        }
    }
    return @{
        kind = $Kind
        key = $key
        documented = ($null -ne $key)
        kindOfValue = $(if ($null -ne $trace) { $trace.kind } else { $null })
        exampleTrace = $trace
        optional = $optional
        sectionText = $sectionText
        docText = $docText
        docLines = $docLines
    }
}

# ---------------------------------------------------------------------------
# 文档契约锚（边界口径 / 交付呈现 / 机制不变）
# ---------------------------------------------------------------------------
function Get-ModelAttributionAnchors {
    $mockText = Get-UxMockupDocText
    if ([string]::IsNullOrEmpty($mockText)) { $mockText = '' }
    $deliveryText = Get-UxDeliverySurfaceText
    if ([string]::IsNullOrEmpty($deliveryText)) { $deliveryText = '' }
    $selfText = Get-UxSelfCheckText
    if ([string]::IsNullOrEmpty($selfText)) { $selfText = '' }
    $all = $mockText + "`n" + $deliveryText + "`n" + $selfText

    $unknownMarker = ($all -match '未知\s*[（(]\s*运行时未暴露\s*[）)]')
    $noFabrication = ($all -match '不得编造') -or ($all -match '不编造') -or ($all -match '禁止编造')
    $noSilentGap = ($all -match '不得静默缺失') -or ($all -match '不静默缺失') -or ($all -match '不得静默[^\r\n]{0,6}缺失')

    $pairSameModel = ($mockText -match '对照稿[^\r\n]{0,80}(同模型|同一模型|同\s*provider|与配对稿[^\r\n]{0,30}(一致|相同))') -or
        ($mockText -match '配对稿[^\r\n]{0,80}(同模型|同一模型|同\s*provider)')
    $iterationActual = ($mockText -match '迭代稿[^\r\n]{0,80}(该轮|本轮)[^\r\n]{0,20}模型') -or
        ($mockText -match '以该轮实际模型为准')
    $uxDerived = ($mockText -match 'UX\s*整合[^\r\n]{0,60}(源稿模型|源稿的全部模型|源稿)') -or
        ($mockText -match '整合[^\r\n]{0,40}源稿模型')
    $sameBatchHonest = ($mockText -match '同批[^\r\n]{0,60}同模型[^\r\n]{0,60}(如实标注|也标注|仍标注|照常标注)') -or
        ($mockText -match '全部同模型[^\r\n]{0,60}(如实|照常)')
    $perDraftMixed = ($mockText -match '逐稿') -and ($mockText -match '(如实标注|逐稿标注|不整批)')
    $inheritDisposition = ($mockText -match 'inherit[^\r\n]{0,120}(跟随会话模型|实际模型|继承)') -or
        ($mockText -match '跟随会话模型[^\r\n]{0,80}(标注|写)')

    # 交付消息「稿 → 模型」对照（SKILL.md 交付呈现段 / execution-strategy 交付步）
    $deliveryMapping = $false
    foreach ($line in (Split-DocLines $deliveryText)) {
        if ($line -match '稿\s*(→|->|=>|—>)\s*模型') { $deliveryMapping = $true; break }
        if ($line -match '模型对照') { $deliveryMapping = $true; break }
        if (($line -match '模型') -and ($line -match '对照表')) { $deliveryMapping = $true; break }
    }
    $deliveryCoversAllKinds = ($deliveryText -match '方向稿') -and ($deliveryText -match '对照稿') -and
        ($deliveryText -match '布局稿') -and ($deliveryText -match '迭代稿') -and ($deliveryText -match '模型')
    $deliverySameSource = ($mockText -match '交付消息[^\r\n]{0,120}(同源|一致|manifest)') -or
        ($deliveryText -match '交付消息[^\r\n]{0,120}(留痕|manifest)')

    # 交付前自检项（架构约定 #4 归属：self-check.md 增模型标注检查项）
    $selfCheckItem = $false
    foreach ($line in (Split-DocLines $selfText)) {
        if ($line -match '^\s*\|' -and ($line -match '模型') -and (($line -match '标注') -or ($line -match '徽标') -or ($line -match '留痕'))) { $selfCheckItem = $true; break }
    }

    # 留痕发生在实际派遣之后（不提前派遣）
    $traceAfterDispatch = ($mockText -match '留痕[^\r\n]{0,80}(派遣后|派遣时|实际派遣)') -or
        ($mockText -match '(派遣时|实际派遣后)[^\r\n]{0,60}留痕')

    # 派遣计数与时序（#1 / #3 既有声明仍在）
    $dispatchCount2to3 = ($mockText -match '2-3\s*个子代理') -or ($mockText -match '2-3\s*路')
    $comparisonExtraRoute = ($mockText -match '额外派出\s*1\s*路对照稿') -or ($mockText -match '额外派出\s*1\s*路')

    # 成本口径未被留痕改写
    $costPctIntent = ($mockText -match 'token[^\r\n]{0,80}(≤|<=|不超过)\s*50\s*%')
    $comparisonCostExcluded = ($mockText -match '对照[^\r\n]{0,40}不计入')

    # 模板是否已消费模型字段（模型徽标落地信号）
    $templateText = Get-UxGalleryTemplateText
    if ([string]::IsNullOrEmpty($templateText)) { $templateText = '' }
    $templateModelConsumption = ($templateText -match 'v\.model\b') -or
        ($templateText -match 'provider') -or
        ($templateText -match 'modelId') -or
        ($templateText -match '徽标[^\r\n]{0,20}模型')
    $templateUnknownBranch = ($templateText -match '未知')

    return @{
        mockText = $mockText
        deliveryText = $deliveryText
        selfText = $selfText
        allText = $all
        unknownMarker = $unknownMarker
        noFabrication = $noFabrication
        noSilentGap = $noSilentGap
        pairSameModel = $pairSameModel
        iterationActual = $iterationActual
        uxDerived = $uxDerived
        sameBatchHonest = $sameBatchHonest
        perDraftMixed = $perDraftMixed
        inheritDisposition = $inheritDisposition
        deliveryMapping = $deliveryMapping
        deliveryCoversAllKinds = $deliveryCoversAllKinds
        deliverySameSource = $deliverySameSource
        selfCheckItem = $selfCheckItem
        traceAfterDispatch = $traceAfterDispatch
        dispatchCount2to3 = $dispatchCount2to3
        comparisonExtraRoute = $comparisonExtraRoute
        costPctIntent = $costPctIntent
        comparisonCostExcluded = $comparisonCostExcluded
        templateModelConsumption = $templateModelConsumption
        templateUnknownBranch = $templateUnknownBranch
        templateText = $templateText
    }
}

function Test-ModelAttributionDelivered {
    param($Anchors)
    $m = Get-ModelTraceContract -Kind 'manifest'
    $f = Get-ModelTraceContract -Kind 'finalindex'
    $signals = @()
    if ($m.documented) { $signals += 'manifest-schema' }
    if ($f.documented) { $signals += 'finalindex-schema' }
    if ($Anchors.deliveryMapping) { $signals += 'delivery-mapping' }
    if ($Anchors.templateModelConsumption) { $signals += 'template-consumption' }
    if ($Anchors.unknownMarker) { $signals += 'unknown-marker' }
    return @{ delivered = ($signals.Count -gt 0); signals = $signals }
}

# ---------------------------------------------------------------------------
# 模型策略机制锚（AC-4.5：只标注、不改机制）
# ---------------------------------------------------------------------------
function Get-ModelPolicyBaseline { return (Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'model-policy-baseline.json')) }

function Get-PolicyMechanismAnchors {
    $docText = Get-UxMockupDocText
    if ([string]::IsNullOrEmpty($docText)) { $docText = '' }
    $policy = Read-JsonFileSafe (Get-UxSubagentPolicyPath)
    $baseline = Get-ModelPolicyBaseline

    $modesDeclared = @()
    foreach ($m in [regex]::Matches($docText, '(?i)`?(uninitialized|inherit|random|pinned)`?')) {
        $v = $m.Groups[1].Value.ToLower()
        if (-not ($modesDeclared -contains $v)) { $modesDeclared += $v }
    }
    $baselineModes = @($baseline.modes)
    $modesOk = (@($baselineModes | Where-Object { $modesDeclared -notcontains $_ }).Count -eq 0)

    # 各 mode 派遣语义关键句仍在（机制未被改写）
    $semanticsOk = $true
    $missing = @()
    foreach ($k in @($baseline.modeSemantics.PSObject.Properties)) {
        foreach ($phrase in @($k.Value)) {
            if ($docText -notmatch [regex]::Escape([string]$phrase)) { $missing += ($k.Name + ':' + $phrase) }
        }
    }
    if ($missing.Count -gt 0) { $semanticsOk = $false }

    # 策略文件结构未被改（键集 ⊇ 基线；mode 值域；pinned 为数组）
    $policyKeys = @()
    if ($null -ne $policy) { $policyKeys = @($policy.PSObject.Properties.Name) }
    $lostKeys = @(@($baseline.policyFileKeys) | Where-Object { $policyKeys -notcontains $_ })
    $modeValid = ($null -ne $policy) -and ($baselineModes -contains $policy.mode)
    $pinnedIsArray = ($null -ne $policy) -and ($policy.pinned -is [System.Array])
    $pinnedShapeOk = $true
    if ($pinnedIsArray -and @($policy.pinned).Count -gt 0) {
        foreach ($p in @($policy.pinned)) {
            $names = @($p.PSObject.Properties.Name)
            foreach ($want in @($baseline.pinnedItemKeys)) { if ($names -notcontains $want) { $pinnedShapeOk = $false } }
        }
    }

    # 派遣通道 provider / model 必须成对（机制约束，不得被留痕实现改写）
    $pairChannelOk = ($docText -match 'provider\s*与\s*model\s*必须成对') -or
        ($docText -match 'provider`?\s*/\s*`?model`?\s*成对') -or
        ($docText -match '必须成对传')

    return @{
        docText = $docText
        policy = $policy
        baseline = $baseline
        modesDeclared = $modesDeclared
        modesOk = $modesOk
        semanticsOk = $semanticsOk
        missingSemantics = $missing
        policyKeys = $policyKeys
        lostKeys = $lostKeys
        modeValid = $modeValid
        pinnedIsArray = $pinnedIsArray
        pinnedShapeOk = $pinnedShapeOk
        pairChannelOk = $pairChannelOk
    }
}

# ---------------------------------------------------------------------------
# 模板渲染探针（无浏览器；node 桩 DOM）
# ---------------------------------------------------------------------------
function Find-NodeExe {
    $cmd = Get-Command node -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return $cmd.Source }
    return $null
}

function Invoke-GalleryRender {
    param([string]$ManifestPath)
    $node = Find-NodeExe
    if (-not $node) { return @{ ok = $false; unavailable = $true; error = 'node 不可用' } }
    $harness = Join-Path $PSScriptRoot 'gallery-model-render.mjs'
    if (-not (Test-Path -LiteralPath $harness)) { return @{ ok = $false; error = 'gallery-model-render.mjs 缺失' } }
    $template = Get-UxGalleryTemplatePath
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = (& $node $harness $template $ManifestPath 2>&1 | Out-String)
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prev }
    $obj = ConvertFrom-JsonSafe $raw
    if ($null -eq $obj) { return @{ ok = $false; error = ("渲染探针输出非 JSON（exit=" + $code + '）：' + $raw.Trim()) } }
    if (-not $obj.ok) { return @{ ok = $false; error = $obj.error; cards = @() } }
    return @{ ok = $true; cards = @($obj.cards); htmlLength = $obj.htmlLength; harnessErrors = @($obj.harnessErrors) }
}

# ---------------------------------------------------------------------------
# 夹具 / 运行时夹具生成（按探测到的契约形状构造，不预设键名）
# ---------------------------------------------------------------------------
function Get-BaselineVariantKeys { return @((Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'manifest-variant-baseline-keys.json')).keys) }
function Get-BaselineMockupKeys { return @((Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'final-index-mockup-baseline-keys.json')).keys) }
function Get-OldManifestFixture { return (Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'old-manifest-no-model.json')) }
function Get-OldFinalIndexFixture { return (Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'old-final-index-no-model.json')) }

function New-ModelTraceValue {
    # 按契约形状（对象 / 字符串）构造一条模型留痕值
    param([string]$Kind, [string]$Provider, [string]$Model, [bool]$Unknown = $false)
    if ($Kind -eq 'string') {
        if ($Unknown) { return '未知（运行时未暴露）' }
        return ($Provider + '/' + $Model)
    }
    $obj = [ordered]@{ provider = $Provider; model = $Model }
    if ($Unknown) {
        $obj = [ordered]@{ provider = ''; model = '未知（运行时未暴露）'; unknown = $true }
    }
    return $obj
}

function New-VariantRecord {
    param([hashtable]$Base, [string]$ModelKey, [string]$Kind, [string]$Provider, [string]$Model, [bool]$Unknown = $false)
    $rec = [ordered]@{
        id = $Base.id; name = $Base.name; desc = $Base.desc; type = 'html'; src = $Base.src; focus = $Base.focus
    }
    if ($Base.ContainsKey('skill')) { $rec['skill'] = $Base.skill }
    if ($Base.ContainsKey('pair')) { $rec['pair'] = $Base.pair }
    $rec[$ModelKey] = (New-ModelTraceValue -Kind $Kind -Provider $Provider -Model $Model -Unknown $Unknown)
    return $rec
}

function New-CustomManifestFile {
    # 直接写入任意 variants 记录（派生稿 / inherit 等需精确控制留痕对象的渲染用例）
    param([string]$Name, $Variants)
    $manifest = [ordered]@{ title = '模型标注探针'; hint = 'QA 探针夹具'; variants = @($Variants) }
    $path = Join-Path (Get-AdapterTempDir) ('manifest-' + $Name + '.json')
    return (Write-Utf8JsonFile -Path $path -Object $manifest)
}

function New-GalleryManifestFile {
    # 生成渲染探针用的 manifest；返回临时文件路径
    param(
        [string]$Name,
        [ValidateSet('distinct', 'same', 'pair', 'unknown', 'mixed')][string]$Scenario
    )
    $contract = Get-ModelTraceContract -Kind 'manifest'
    if (-not $contract.documented) { return $null }
    $key = $contract.key
    $kind = $contract.kindOfValue
    if ($kind -ne 'string') { $kind = 'object' }

    $aBase = @{ id = 'a'; name = 'A · 信息优先'; desc = '高密度信息组织'; src = 'direction-a.html'; focus = 'info-density' }
    $bBase = @{ id = 'b'; name = 'B · 任务优先'; desc = '聚焦主操作'; src = 'direction-b.html'; focus = 'task-focus' }
    $cBase = @{ id = 'c'; name = 'C · 体验优先'; desc = '品牌表现力'; src = 'direction-c.html'; focus = 'brand-expression' }

    $variants = @()
    switch ($Scenario) {
        'distinct' {
            $variants = @(
                (New-VariantRecord -Base $aBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro'),
                (New-VariantRecord -Base $bBase -ModelKey $key -Kind $kind -Provider 'moonshot' -Model 'kimi-k2'),
                (New-VariantRecord -Base $cBase -ModelKey $key -Kind $kind -Provider 'openrouter' -Model 'qwen3-max')
            )
        }
        'same' {
            $variants = @(
                (New-VariantRecord -Base $aBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro'),
                (New-VariantRecord -Base $bBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro'),
                (New-VariantRecord -Base $cBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro')
            )
        }
        'pair' {
            $ctrlBase = @{ id = 'a-control'; name = 'A · 对照（无 skill）'; desc = '同简报无 skill'; src = 'control-a.html'; focus = '对照';
                skill = [ordered]@{ during_generation = ''; pre_brief = ''; rulesets = @{}; source = 'control' }; pair = 'a' }
            $variants = @(
                (New-VariantRecord -Base $aBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro'),
                (New-VariantRecord -Base $ctrlBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro')
            )
        }
        'unknown' {
            $variants = @(
                (New-VariantRecord -Base $bBase -ModelKey $key -Kind $kind -Provider 'moonshot' -Model 'kimi-k2'),
                (New-VariantRecord -Base $aBase -ModelKey $key -Kind $kind -Provider '' -Model '' -Unknown $true)
            )
        }
        'mixed' {
            $variants = @(
                (New-VariantRecord -Base $aBase -ModelKey $key -Kind $kind -Provider 'deepseek-official' -Model 'deepseek-v4-pro'),
                (New-VariantRecord -Base $bBase -ModelKey $key -Kind $kind -Provider '' -Model '' -Unknown $true)
            )
        }
    }
    $manifest = [ordered]@{ title = '模型标注探针'; hint = 'QA 探针夹具'; variants = $variants }
    $path = Join-Path (Get-AdapterTempDir) ('manifest-' + $Scenario + '.json')
    return (Write-Utf8JsonFile -Path $path -Object $manifest)
}

function Get-TemplateHardcodedModelLiterals {
    $t = Get-UxGalleryTemplateText
    if ([string]::IsNullOrEmpty($t)) { return @() }
    $hits = @()
    foreach ($m in [regex]::Matches($t, '(?i)\b(deepseek[a-z0-9\-_.]*|kimi[a-z0-9\-_.]*|qwen[a-z0-9\-_.]*|gpt-[a-z0-9\-_.]+|claude[a-z0-9\-_.]*|gemini[a-z0-9\-_.]*)')) {
        $hits += $m.Value
    }
    return @($hits | Sort-Object -Unique)
}

function Get-GalleryModelBadgePatterns {
    $t = Get-UxGalleryTemplateText
    if ([string]::IsNullOrEmpty($t)) { return @{ truthyGuarded = $false; modelConsumed = $false; unknownBranch = $false } }
    $modelConsumed = ($t -match 'v\.model\b') -or ($t -match '\.model\b') -or ($t -match 'provider')
    $truthyGuarded = $true
    if ($t -match 'v\.model\b') {
        $truthyGuarded = ($t -match 'v\.model\s*&&') -or ($t -match 'Boolean\(v\.model') -or
            ($t -match 'v\.model\.provider') -or ($t -match 'v\.model\.model')
        if ($t -match 'v\.model\s*\|\|') { $truthyGuarded = $false }
    }
    $unknownBranch = ($t -match '未知')
    return @{ truthyGuarded = $truthyGuarded; modelConsumed = $modelConsumed; unknownBranch = $unknownBranch }
}