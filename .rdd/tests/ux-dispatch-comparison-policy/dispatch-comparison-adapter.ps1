#Requires -Version 5.1
# dispatch-comparison-adapter.ps1 — 「派遣对比口径（方向对比同模型 / 模型对比同方向 / 同批不混用）」QA 适配层
#
# 归属：.rdd/tests/ux-dispatch-comparison-policy（archive 2026-12-11-ux-flow-sequencing-gates，需求 #5，节点 n23）
#
# 分层职责（把「实现形态」全部收口在本文件，断言语义不动）：
#   ① 文档入口与文本读取（rdd-ux 四份策略文档 + ux_subagent.json + 对比页模板）
#   ② 围栏块 / schema 解析：从 mockup-generation.md 的 manifest.json schema 提取**顶层键集**，
#      以「冻结基线键集（title / hint / variants）」为参照，把**新增顶层键**识别为「本批对比类型」
#      留痕字段——不预设键名（键名由 DEV/CTO 决定，VERIFY 期可重绑本文件而不改断言）
#   ③ 契约探测：类型 / 受控基准 / 可选性 / 类型取值词汇（就地方向对比·模型对比两组词邻近推断）
#   ④ 文档语义锚：两类对比口径、三模式单批同模型、默认与按需触发、失败处置、边界降级、
#      交付消息与自检清单、旧规则废止（负向锚）
#   ⑤ 机制不变基线：mode 值域 / pinned 条目形状 / 首次征询 / provider+model 成对派遣通道
#   ⑥ 渲染探针（node 桩 DOM，无浏览器）与「顶部横幅」定位：显式横幅元素 → 标题/提示行 →
#      gallery 首个卡片之前的文本（三级降级，不预设落点）
#   ⑦ 批次一致性判定器（Get-BatchConsistency）：供哨兵自证判定逻辑、供 VERIFY/集成期
#      对真实批次样本做「方向对比同模型 / 模型对比同方向 / 同批不混用」机械核对
#
# 独立性与边界：本文件只读 requirements/ 与项目代码，**不读 design/**；不改业务代码。

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# 基础工具
# ---------------------------------------------------------------------------
function Get-AdapterRepoRoot {
    return (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
}

function Get-AdapterFixtureDir {
    return (Join-Path $PSScriptRoot 'fixtures')
}

function Get-AdapterTempDir {
    # 运行时夹具落在 .rdd/tmp/（gitignore 覆盖），不污染交付树
    $d = Join-Path (Get-AdapterRepoRoot) '.rdd\tmp\ux-dispatch-comparison-policy'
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

function Get-PropCI {
    # 大小写不敏感取属性值（同时支持 PSCustomObject 与 hashtable / OrderedDictionary——
    # 哨兵里的合成样本是 hashtable，真实 manifest 是 PSCustomObject，判定器两处共用）
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        foreach ($k in $Obj.Keys) { if ([string]$k -ieq $Name) { return $Obj[$k] } }
        return $null
    }
    foreach ($p in $Obj.PSObject.Properties) { if ($p.Name -ieq $Name) { return $p.Value } }
    return $null
}

function Get-PropNames {
    param($Obj)
    if ($null -eq $Obj) { return @() }
    if ($Obj -is [System.Collections.IDictionary]) { return @($Obj.Keys | ForEach-Object { [string]$_ }) }
    return @($Obj.PSObject.Properties | ForEach-Object { $_.Name })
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
function Get-UxSubagentPolicyText { return (Read-Utf8Text (Get-UxSubagentPolicyPath)) }

# 策略面全文：两类对比口径与分配规则可落在 mockup-generation.md 或 execution-strategy.md
function Get-UxPolicySurfaceText {
    return ((Get-UxMockupDocText) + "`n" + (Get-UxExecutionStrategyText))
}

# 交付面全文：交付消息契约可能落在 SKILL.md 或 execution-strategy.md
function Get-UxDeliverySurfaceText {
    return ((Get-UxSkillDocText) + "`n" + (Get-UxExecutionStrategyText))
}

# ---------------------------------------------------------------------------
# 围栏块 / schema 解析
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

# manifest.json schema 示例对象（顶层含 variants 的那块）
function Get-ManifestSchemaObj {
    foreach ($x in (Get-SchemaObjectBlocks)) {
        $names = @($x.obj.PSObject.Properties.Name)
        if ($names -contains 'variants') { return $x }
    }
    return $null
}

function Get-ManifestDocTopKeys {
    $x = Get-ManifestSchemaObj
    if ($null -eq $x) { return @() }
    return @($x.obj.PSObject.Properties.Name)
}

function Get-BaselineManifestTopKeys {
    $f = Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'manifest-topkeys-baseline.json')
    if ($null -eq $f) { return @() }
    return @($f.keys)
}

function Get-ExtraTopKeys {
    # 相对冻结基线新增的顶层键（纯函数：供契约探测与自检共用）
    param([string[]]$TopKeys, [string[]]$Baseline)
    $extra = @()
    foreach ($k in @($TopKeys)) {
        $hit = $false
        foreach ($b in @($Baseline)) { if ($b -ieq $k) { $hit = $true; break } }
        if (-not $hit) { $extra += $k }
    }
    return @($extra)
}

# manifest.json 段正文（用于「可选 / 向后兼容 / 受控基准」语义判定）
function Get-ManifestDocSectionText {
    $lines = Split-DocLines (Get-UxMockupDocText)
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^#{2,4}\s*manifest\.json') { $start = $i; break }
    }
    if ($start -lt 0) { return '' }
    $buf = New-Object System.Collections.ArrayList
    for ($i = $start; $i -lt $lines.Count; $i++) {
        if ($i -gt $start -and $lines[$i] -match '^#{2,4}\s') { break }
        [void]$buf.Add($lines[$i])
    }
    return ($buf -join "`n")
}

# ---------------------------------------------------------------------------
# 比对口径契约探测（不预设键名 / 取值词汇）
# ---------------------------------------------------------------------------
function Find-NearestEnumToken {
    # 在标签（方向对比 / 模型对比 / 混合批次）附近找最近的枚举形态 token：
    # 先向后 40 字符（「\`direction\`（方向对比）」这种写法），再向前 20 字符（「方向对比：direction」）。
    # 限定窗口是必要的：窗口一放宽，字段键（如 comparison）或表格相邻行的 mode 值（如 inherit）会被误认成类型取值。
    param([string]$Line, [int]$LabelIndex, [int]$Back = 40, [int]$Forward = 20)
    $best = $null
    $bestDist = 1000
    foreach ($m in [regex]::Matches($Line, '`([A-Za-z][A-Za-z0-9_\-]{1,29})`')) {
        $start = $m.Index
        $end = $m.Index + $m.Length
        if ($end -le $LabelIndex) {
            $d = $LabelIndex - $end
            if ($d -le $Back -and $d -lt $bestDist) { $best = $m.Groups[1].Value; $bestDist = $d }
        }
        elseif ($start -ge $LabelIndex) {
            $d = $start - $LabelIndex
            if ($d -le $Forward -and $d -lt $bestDist) { $best = $m.Groups[1].Value; $bestDist = $d }
        }
    }
    return $best
}

function Get-ComparisonTypeTokens {
    # 从文档里就地推断「方向对比 / 模型对比 / 混合批次」三类取值词汇。
    # 做法：找中文标签出现点，取其附近最近的反引号枚举 token（见 Find-NearestEnumToken 的窗口约束）。
    # 两轮扫描：① 优先「取值 / 枚举 / 可选值 / 对比类型」行（枚举声明行）；② 再扫其余行。
    $doc = Get-UxPolicySurfaceText
    $res = @{ direction = $null; model = $null; mixed = $null; labels = @(); source = 'none' }
    if ([string]::IsNullOrEmpty($doc)) { return $res }

    $lines = Split-DocLines $doc
    $enumLines = @()
    $otherLines = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '(取值|枚举|可选值|对比类型)') { $enumLines += $lines[$i] }
        else { $otherLines += $lines[$i] }
    }

    foreach ($scope in @(@{ name = 'enum'; lines = $enumLines }, @{ name = 'any'; lines = $otherLines })) {
        foreach ($line in @($scope.lines)) {
            if ([string]::IsNullOrEmpty($line)) { continue }
            foreach ($pair in @(@{ slot = 'direction'; label = '方向对比' }, @{ slot = 'model'; label = '模型对比' }, @{ slot = 'mixed'; label = '(混合|自定义)批次' })) {
                if ($null -ne $res[$pair.slot]) { continue }
                foreach ($m in [regex]::Matches($line, $pair.label)) {
                    $tok = Find-NearestEnumToken -Line $line -LabelIndex $m.Index
                    if (-not [string]::IsNullOrEmpty($tok)) {
                        $res[$pair.slot] = $tok
                        $res.source = $scope.name
                        break
                    }
                }
            }
        }
        if ($null -ne $res.direction -and $null -ne $res.model) { break }
    }
    $res.labels = @('方向对比', '模型对比')
    return $res
}

function Get-ComparisonContract {
    # 契约 = manifest 顶层新增键（相对冻结基线）承载的「本批对比类型 + 受控基准」
    $topKeys = @(Get-ManifestDocTopKeys)
    $baseline = @(Get-BaselineManifestTopKeys)
    $extra = @(Get-ExtraTopKeys -TopKeys $topKeys -Baseline $baseline)

    $section = Get-ManifestDocSectionText
    $key = $null
    $example = $null
    if ($extra.Count -eq 1) { $key = $extra[0] }
    elseif ($extra.Count -gt 1) {
        foreach ($k in $extra) {
            if ($k -match '(?i)compar|对比|contrast|batch|dispatch') { $key = $k; break }
        }
        if ($null -eq $key) { $key = $extra[0] }
    }

    if ($null -ne $key) {
        $x = Get-ManifestSchemaObj
        $prop = $null
        foreach ($p in $x.obj.PSObject.Properties) { if ($p.Name -ieq $key) { $prop = $p; break } }
        if ($null -ne $prop) { $example = $prop.Value }
    }

    $valueKind = 'unknown'
    if ($example -is [string]) { $valueKind = 'string' }
    elseif ($null -ne $example -and $example.PSObject.Properties.Count -gt 0) { $valueKind = 'object' }

    # 可选 / 向后兼容：manifest 段正文里该键附近须出现「可选」或「向后兼容」
    $optional = $false
    $keyMentioned = $false
    if ($null -ne $key) {
        $keyMentioned = ($section -match [regex]::Escape($key))
        $idx = $section.IndexOf($key)
        if ($idx -ge 0) {
            $from = [Math]::Max(0, $idx - 260)
            $len = [Math]::Min(520, $section.Length - $from)
            $win = $section.Substring($from, $len)
            if ($win -match '(可选|可选键|可选字段|向后兼容|零感知)') { $optional = $true }
        }
        if (-not $optional -and $section -match '(可选|向后兼容)') { $optional = $true }
    }

    # 受控基准：方向对比记共同模型、模型对比记共同方向
    $baselineSemantics = $false
    $baselineText = ''
    if ($null -ne $key) {
        $idx = $section.IndexOf($key)
        if ($idx -ge 0) {
            $from = [Math]::Max(0, $idx - 400)
            $len = [Math]::Min(900, $section.Length - $from)
            $baselineText = $section.Substring($from, $len)
            if ($baselineText -match '(受控基准|共同模型|共同方向|对照基准|基准模型|基准方向)') { $baselineSemantics = $true }
        }
    }

    # 示例里的「基准模型」取值（用于验证横幅确实取自本字段，而非模板硬编码）
    $exampleModel = $null
    if ($null -ne $example) {
        foreach ($m in [regex]::Matches(($example | ConvertTo-Json -Depth 8 -Compress), '[A-Za-z0-9_\-\.]+/[A-Za-z0-9_\-\.]+')) {
            $exampleModel = $m.Value; break
        }
    }

    $tokens = Get-ComparisonTypeTokens
    return @{
        documented       = ($null -ne $key -and $null -ne $example)
        key              = $key
        extraKeys        = @($extra)
        example          = $example
        valueKind        = $valueKind
        optional         = $optional
        keyMentioned     = $keyMentioned
        baselineSemantics = $baselineSemantics
        exampleModel     = $exampleModel
        typeTokens       = $tokens
        sectionText      = $section
    }
}

# ---------------------------------------------------------------------------
# 文档语义锚（两类对比官方口径）
# ---------------------------------------------------------------------------
function Test-WindowNear {
    # anchor 任一出现点 ±Window 字符内是否命中 Pattern（跨块判定，不拘泥单行）
    param([string]$Text, [string]$Anchor, [string]$Pattern, [int]$Window = 200)
    if ([string]::IsNullOrEmpty($Text) -or [string]::IsNullOrEmpty($Anchor)) { return $false }
    foreach ($m in [regex]::Matches($Text, [regex]::Escape($Anchor))) {
        $from = [Math]::Max(0, $m.Index - $Window)
        $len = [Math]::Min($Window * 2, $Text.Length - $from)
        $win = $Text.Substring($from, $len)
        if ($win -match $Pattern) { return $true }
    }
    return $false
}

function Test-WindowNearAny {
    param([string]$Text, [string[]]$Anchors, [string]$Pattern, [int]$Window = 200)
    foreach ($a in $Anchors) { if (Test-WindowNear -Text $Text -Anchor $a -Pattern $Pattern -Window $Window) { return $true } }
    return $false
}

function Get-PolicyAnchors {
    $doc = Get-UxMockupDocText
    $policy = Get-UxPolicySurfaceText
    $policyJson = Read-JsonFileSafe (Get-UxSubagentPolicyPath)
    $rulesText = ''
    if ($null -ne $policyJson -and $null -ne $policyJson.rules) {
        $rulesText = ($policyJson.rules | ConvertTo-Json -Depth 6 -Compress)
    }
    $jsonText = Get-UxSubagentPolicyText
    $selfCheck = Get-UxSelfCheckText
    $delivery = Get-UxDeliverySurfaceText
    $contract = Get-ComparisonContract

    $a = @{}

    # AC-5.1 两类口径定义
    $a.bothTermsDefined = (($doc -match '方向对比') -and ($doc -match '模型对比'))
    $a.directionLabelDefined = (Test-WindowNearAny -Text $policy -Anchors @('方向对比') -Pattern '(同模型|同一模型|多方向)' -Window 120)
    $a.modelLabelDefined = (Test-WindowNearAny -Text $policy -Anchors @('模型对比') -Pattern '(同方向|同一方向|多模型|多个模型|跨模型)' -Window 120)
    $a.controlledBaselineDefined = ((Test-WindowNearAny -Text $policy -Anchors @('方向对比') -Pattern '(共同模型|受控基准|对照基准)' -Window 200) -and
        (Test-WindowNearAny -Text $policy -Anchors @('模型对比') -Pattern '(共同方向|受控基准|同一方向)' -Window 200))

    # AC-5.1 方向对比整批同一模型（三模式各自口径成文）
    $modeTokens = @{ inherit = '`inherit`'; random = '`random`'; pinned = '`pinned`' }
    $missingModes = @()
    foreach ($mode in @('inherit', 'random', 'pinned')) {
        $ok = (Test-WindowNearAny -Text $policy -Anchors @($mode) -Pattern '(同一模型|同模型|1 个模型|一个模型|复用|整批|单批|全部方向|全部跟随)' -Window 220)
        if (-not $ok) { $missingModes += $mode }
    }
    $a.modeSingleModelOk = ($missingModes.Count -eq 0)
    $a.modeMissing = $missingModes

    # AC-5.1 ux_subagent.json 规则自述同样改为「单批同模型」语义
    $a.policyJsonSingleModel = ($jsonText -match '(?s)("random"\s*:[^}]{0,900}?(同一模型|同模型|整批|单批|1 个模型|一个模型))')

    # AC-5.1 旧规则废止（负向锚）：凡出现「按方向画像…分配/就近/匹配」的句子必须同时是废止语境。
    # 扫描面 = **有效策略定义面**：mockup-generation.md 全文 + ux_subagent.json 的 comment / rules 自述。
    # 不计入 history[]（append-only 审计原文：改写历史等于篡改审计，历史里的旧决策措辞不构成「当前规则」）
    # 与 managed[]（agent 名清单）——断言语义不变：有效规则里不得再保留「按方向画像分散配模型」口径。
    $jsonPolicyText = ''
    $historyEntries = @()
    if ($null -ne $policyJson) {
        $cm = Get-PropCI -Obj $policyJson -Name 'comment'
        if (-not [string]::IsNullOrEmpty([string]$cm)) { $jsonPolicyText += ([string]$cm + "`n") }
        $rj = Get-PropCI -Obj $policyJson -Name 'rules'
        if ($null -ne $rj) {
            foreach ($rn in @(Get-PropNames $rj)) {
                $rv = Get-PropCI -Obj $rj -Name $rn
                if (-not [string]::IsNullOrEmpty([string]$rv)) { $jsonPolicyText += ([string]$rv + "`n") }
            }
        }
        $hj = Get-PropCI -Obj $policyJson -Name 'history'
        if ($null -ne $hj) { $historyEntries = @($hj) }
    }
    $a.jsonPolicyText = $jsonPolicyText

    $obsolete = @()
    foreach ($src in @(@{ name = 'mockup-generation.md'; text = $doc }, @{ name = 'ux_subagent.json(comment/rules)'; text = $jsonPolicyText })) {
        $lines = Split-DocLines $src.text
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $l = $lines[$i]
            if ($l -notmatch '按方向画像') { continue }
            $scopeOk = ($l -match '(废止|不再|取消|不得|禁止|已移除|替代|不用于|不作为)')
            if (-not $scopeOk) { $obsolete += ($src.name + ':' + ($i + 1) + ' ' + $l.Trim().Substring(0, [Math]::Min(60, $l.Trim().Length))) }
        }
    }
    $a.obsoleteAllocationClear = ($obsolete.Count -eq 0)
    $a.obsoleteHits = $obsolete

    # AC-5.1 审计完整性（负向锚的证据维度）：history 是 append-only 审计，必须仍在且结构完好——
    # 证明「旧规则不再成立」是靠废止声明而非删改历史（否则负向锚可以用删审计的方式假绿）。
    $histOk = ($null -ne $policyJson)
    $badHist = @()
    $idx = 0
    foreach ($h in @($historyEntries)) {
        $t = [string](Get-PropCI -Obj $h -Name 'time')
        $d = [string](Get-PropCI -Obj $h -Name 'decider')
        $m = [string](Get-PropCI -Obj $h -Name 'mode')
        if ([string]::IsNullOrEmpty($t) -or [string]::IsNullOrEmpty($d) -or [string]::IsNullOrEmpty($m)) { $badHist += ('#' + $idx); $histOk = $false }
        $idx++
    }
    $a.historyIntact = $histOk
    $a.historyBadEntries = $badHist
    $a.historyCount = @($historyEntries).Count

    # AC-5.1 默认方向对比 / AC-5.2 模型对比按需触发
    $a.defaultDirection = ((Test-WindowNearAny -Text $policy -Anchors @('方向对比') -Pattern '(默认|日常)' -Window 160) -or
        (Test-WindowNearAny -Text $policy -Anchors @('默认', '日常') -Pattern '方向对比' -Window 160))
    $a.modelOnDemand = ((Test-WindowNearAny -Text $policy -Anchors @('模型对比') -Pattern '(按需|显式|用户[^。]{0,40}(提出|要求|指定|主动))' -Window 200) -or
        (Test-WindowNearAny -Text $policy -Anchors @('按需', '显式') -Pattern '模型对比' -Window 120))
    $a.commonDirectionFirst = ($policy -match '(未指定[^\n。]{0,60}共同方向[^\n。]{0,60}(明确|确认|沿用))|(先[^\n。]{0,20}明确[^\n。]{0,20}(共同)?方向)|(沿用已选定方向)')
    $a.noExtraConfirmRound = ($policy -match '(不[^。\n]{0,20}(增加|额外)[^。\n]{0,20}(确认|征询|轮次)|不默认连跑两批|无需额外确认|不额外增加)')

    # AC-5.2 模型对比：同一方向简报逐字一致 + 跨模型
    $a.sameBriefVerbatim = (Test-WindowNearAny -Text $policy -Anchors @('模型对比') -Pattern '(逐字一致|同一份简报|同一方向简报|简报逐字)' -Window 260)
    $a.crossModel = (Test-WindowNearAny -Text $policy -Anchors @('模型对比') -Pattern '(跨 provider|不同模型|多个模型|多模型)' -Window 260)
    $a.modelCompareNoSkillControl = (($policy -match '模型对比[^\n]{0,220}(不叠加|不叠加 skill|不叠加对照)') -or
        ($policy -match '不叠加[^\n]{0,120}(skill )?对照'))

    # AC-5.3 同批不混用 + 失败处置
    $a.noMixInBatch = (($policy -match '(同批[^\n。]{0,40}(混用|禁止|不得))') -or ($policy -match '(不混用|不得同时变化|单一变量)'))
    $a.failureRetrySameModel = ($policy -match '(同模型重试|用同一模型重试|以同一模型重试|先用[^\n。]{0,20}重试)')
    $a.failureWholeBatchSwitch = ($policy -match '(整批[^\n。]{0,30}(切换|重出|换))')
    $a.failureNoSilentPartial = (($policy -match '(不静默[^\n。]{0,40}(替换|混用|仅替换))') -or ($policy -match '(不得静默)'))
    $a.failureDegradeLabeled = ($policy -match '(降级|经用户同意|用户同意|显式标注)')
    $a.userOverrideMixedLabeled = ($policy -match '(用户[^\n。]{0,60}(指定|覆写)[^\n。]{0,160}(混合|自定义)批次)')

    # AC-5.5 边界降级（inherit / 模型不足 / 运行时受限 → 显式说明，不冒充）
    $a.inheritCannotModelCompare = (Test-WindowNearAny -Text $policy -Anchors @('inherit') -Pattern '(无法|不能|不足以|须显式提示|显式提示|引导)' -Window 260)
    $a.modelShortageExplicit = (($policy -match '(不足\s*2\s*个|不足两个|少于\s*2\s*个|仅\s*1\s*个|只有一个)') -and
        ($policy -match '(提示|说明|引导)'))
    $a.noFakeModelCompare = ($policy -match '(不得|禁止|不)[^\n。]{0,30}冒充')
    $a.exemptionSingleAndIteration = ($policy -match '(单稿|迭代)[^\n。]{0,80}(不强制|不属于|豁免|不标注)')

    # AC-5.4 交付消息声明 + 自检项
    $a.deliveryDeclaresType = (($delivery -match '(对比类型|对比口径)') -and ($delivery -match '(交付消息|交付)'))
    $a.deliveryKeepsModelTable = ($delivery -match '稿 → 模型')
    $a.deliveryThreeWayConsistent = ($delivery -match '(同源同值|三处|一致)')
    $a.selfCheckItem = ($null -ne $selfCheck -and $selfCheck -match '(对比类型|对比口径)')
    $a.selfCheckConsistency = ($null -ne $selfCheck -and $selfCheck -match '(一致|相符|无静默混用|核对)')

    # 契约层（manifest 顶层对比类型留痕）
    $a.manifestContractDocumented = $contract.documented
    $a.manifestContractKey = $contract.key
    $a.manifestContractOptional = $contract.optional
    $a.manifestBaselineSemantics = $contract.baselineSemantics

    # 判定「本需求策略面已交付」的总闸（用于 gated 用例的 skip/激活）
    $a.delivered = ($a.bothTermsDefined -and ($a.directionLabelDefined -or $a.modelLabelDefined))
    return $a
}

# ---------------------------------------------------------------------------
# 机制不变基线
# ---------------------------------------------------------------------------
function Get-PolicyBaseline {
    return (Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'policy-mechanism-baseline.json'))
}

function Get-MechanismAnchors {
    $json = Read-JsonFileSafe (Get-UxSubagentPolicyPath)
    $doc = Get-UxMockupDocText
    $baseline = Get-PolicyBaseline
    $res = @{}

    $res.policyParsed = ($null -ne $json)
    $modesDeclared = @()
    if ($null -ne $json -and $null -ne $json.rules -and $null -ne $json.rules.mode) {
        foreach ($m in @($baseline.modes)) { if (([string]$json.rules.mode) -match [regex]::Escape($m)) { $modesDeclared += $m } }
    }
    $res.modesDeclared = $modesDeclared
    $res.modesOk = ($modesDeclared.Count -eq @($baseline.modes).Count)

    $res.modeValueLegal = ($null -ne $json -and (@($baseline.modes) -contains [string]$json.mode))

    $lostKeys = @()
    if ($null -ne $json) {
        foreach ($k in @($baseline.policyFileKeys)) {
            $has = $false
            foreach ($p in $json.PSObject.Properties) { if ($p.Name -ieq $k) { $has = $true; break } }
            if (-not $has) { $lostKeys += $k }
        }
    }
    else { $lostKeys = @($baseline.policyFileKeys) }
    $res.lostKeys = $lostKeys
    $res.policyKeysOk = ($lostKeys.Count -eq 0)

    # pinned 条目仍为 { provider, model } 成对结构
    $pinnedOk = $true
    if ($null -ne $json -and @($json.pinned).Count -gt 0) {
        foreach ($it in @($json.pinned)) {
            $names = @($it.PSObject.Properties.Name)
            foreach ($k in @($baseline.pinnedItemKeys)) {
                $has = $false
                foreach ($n in $names) { if ($n -ieq $k) { $has = $true; break } }
                if (-not $has) { $pinnedOk = $false }
            }
        }
    }
    $res.pinnedShapeOk = $pinnedOk
    $res.pinnedIsArray = ($null -ne $json -and $json.pinned -is [System.Array])

    # 首次征询机制仍在（uninitialized → 征询用户）
    $res.firstConsultOk = (($null -ne $json) -and ($json.rules.mode -match 'uninitialized') -and
        ((Get-UxSubagentPolicyText) -match '(征询|询问)' ))
    if (-not $res.firstConsultOk) {
        $res.firstConsultOk = ($doc -match '(uninitialized)[^\n。]{0,80}(征询|询问)')
    }

    # 派遣通道：provider 与 model 必须成对
    $res.pairChannelOk = ($doc -match '(provider 与 model 必须成对|成对传|provider/model 成对)')
    # 派遣计数：2-3 路 + 对照 +1
    $res.dispatchCount2to3 = ($doc -match '(2-3 个子代理|2–3 个子代理|2-3 路|2–3 路)')
    $res.comparisonExtraRoute = ($doc -match '(额外派出 1 路对照稿|额外 1 路对照)')
    return $res
}

function Get-ComparisonAnchorForControlPair {
    # 方向对比下 skill 对照仍有效：#4 既有「对照稿与配对稿同模型」声明仍在（机制零改动）
    $doc = Get-UxMockupDocText
    return ($doc -match '(对照稿[^\n。]{0,60}同模型|与配对稿同模型|对照稿与配对稿写同一个)')
}

# ---------------------------------------------------------------------------
# 渲染探针与「顶部横幅」定位
# ---------------------------------------------------------------------------
function Find-NodeExe {
    $cmd = Get-Command node -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return $cmd.Source }
    return $null
}

function Invoke-ComparisonRender {
    param([string]$ManifestPath)
    $node = Find-NodeExe
    if (-not $node) { return @{ ok = $false; unavailable = $true; error = 'node 不可用'; cards = @(); elements = @() } }
    $harness = Join-Path $PSScriptRoot 'gallery-comparison-probe.mjs'
    if (-not (Test-Path -LiteralPath $harness)) { return @{ ok = $false; error = 'gallery-comparison-probe.mjs 缺失'; cards = @(); elements = @() } }
    $template = Get-UxGalleryTemplatePath
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = (& $node $harness $template $ManifestPath 2>&1 | Out-String)
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prev }
    $obj = ConvertFrom-JsonSafe $raw
    if ($null -eq $obj) { return @{ ok = $false; error = ("渲染探针输出非 JSON（exit=" + $code + '）：' + $raw.Trim()); cards = @(); elements = @() } }
    if (-not $obj.ok) { return @{ ok = $false; error = $obj.error; cards = @(); elements = @(); elementsRaw = @() } }
    return @{
        ok            = $true
        cards         = @($obj.cards)
        elements      = @($obj.elements)
        galleryTopText = [string]$obj.galleryTopText
        htmlLength    = $obj.htmlLength
        harnessErrors = @($obj.harnessErrors)
    }
}

function Get-BannerText {
    # 三级定位「对比页顶部」的本批对比类型标识：显式横幅元素 → 标题/提示行 → 首个卡片之前的文本
    param($Render)
    $res = @{ found = $false; text = ''; sourceId = ''; level = '' }
    if ($null -eq $Render -or -not $Render.ok) { return $res }
    $pattern = '(方向对比|模型对比|混合批次|自定义批次)'

    $explicit = @()
    foreach ($el in @($Render.elements)) {
        $id = [string]$el.id
        if ($id -match '(?i)banner|compar|contrast|meta|summary|note|head') {
            if ([string]$el.text -match $pattern) { $explicit += $el }
        }
    }
    if ($explicit.Count -gt 0) {
        $pick = $explicit[0]
        return @{ found = $true; text = [string]$pick.text; sourceId = [string]$pick.id; level = 'explicit' }
    }

    foreach ($id in @('gallery-title', 'gallery-hint')) {
        foreach ($el in @($Render.elements)) {
            if ([string]$el.id -eq $id -and [string]$el.text -match $pattern) {
                return @{ found = $true; text = [string]$el.text; sourceId = $id; level = 'title-or-hint' }
            }
        }
    }

    if ([string]$Render.galleryTopText -match $pattern) {
        return @{ found = $true; text = [string]$Render.galleryTopText; sourceId = 'gallery-top'; level = 'gallery-top' }
    }
    return $res
}

# ---------------------------------------------------------------------------
# 批次一致性判定器（供哨兵与 VERIFY/集成期真实样本核对）
# ---------------------------------------------------------------------------
function Get-LeafPairs {
    # 把对象/数组拍平成 (key,value) 叶子对（判定「类型取值」时不能用整段 JSON 子串匹配——
    # 键名 baselineModel 里含 model 会被误判成「模型对比」，这正是要避免的语义混淆）
    param($Obj, [string]$Prefix = '')
    $out = New-Object System.Collections.ArrayList
    if ($null -eq $Obj) { return @() }
    if ($Obj -is [string] -or $Obj -is [ValueType]) {
        [void]$out.Add(@{ key = $Prefix; value = [string]$Obj })
        return @($out)
    }
    foreach ($name in @(Get-PropNames $Obj)) {
        $v = Get-PropCI -Obj $Obj -Name $name
        $key = if ([string]::IsNullOrEmpty($Prefix)) { $name } else { $Prefix + '.' + $name }
        if ($null -ne $v -and ($v -is [string] -or $v -is [ValueType])) {
            [void]$out.Add(@{ key = $key; value = [string]$v })
        }
        elseif ($null -ne $v -and $v -isnot [System.Collections.IDictionary] -and $v.PSObject.Properties.Count -gt 0 -and -not ($v -is [System.Array])) {
            foreach ($c in @(Get-LeafPairs -Obj $v -Prefix $key)) { [void]$out.Add($c) }
        }
        elseif ($v -is [System.Array]) {
            $i = 0
            foreach ($item in @($v)) {
                if ($item -is [string] -or $item -is [ValueType]) { [void]$out.Add(@{ key = ($key + '[' + $i + ']'); value = [string]$item }) }
                else { foreach ($c in @(Get-LeafPairs -Obj $item -Prefix ($key + '[' + $i + ']'))) { [void]$out.Add($c) } }
                $i++
            }
        }
        elseif ($v -is [System.Collections.IDictionary]) {
            foreach ($c in @(Get-LeafPairs -Obj $v -Prefix $key)) { [void]$out.Add($c) }
        }
    }
    return @($out)
}

function Get-VariantModelId {
    param($Variant)
    if ($null -eq $Variant) { return $null }
    $m = Get-PropCI -Obj $Variant -Name 'model'
    if ($null -eq $m) { return $null }
    if ($m -is [string]) { return $m }
    $prov = [string](Get-PropCI -Obj $m -Name 'provider')
    $mod = [string](Get-PropCI -Obj $m -Name 'model')
    if ([string]::IsNullOrEmpty($mod)) { return $null }
    return ($prov + '/' + $mod).Trim('/')
}

function Get-BatchConsistency {
    # 纯判定器（不做 IO）：入参为 manifest 根对象 + 契约（键名/类型取值）
    param($Manifest, $Contract)
    $out = @{ hasComparison = $false; declaredType = $null; declaredBaseline = $null; models = @(); sameModel = $false; mixed = $false; violations = @() }
    if ($null -eq $Manifest) { $out.violations += 'manifest 为空'; return $out }

    $models = @()
    $variants = Get-PropCI -Obj $Manifest -Name 'variants'
    if ($null -ne $variants) {
        foreach ($v in @($variants)) {
            $mid = Get-VariantModelId -Variant $v
            if (-not [string]::IsNullOrEmpty($mid)) { $models += $mid }
        }
    }
    $out.models = $models
    $uniq = @($models | Sort-Object -Unique)
    $out.sameModel = ($models.Count -gt 0 -and $uniq.Count -eq 1)
    $out.mixed = ($uniq.Count -gt 1)

    if ($null -eq $Contract -or [string]::IsNullOrEmpty($Contract.key)) { return $out }
    $cmp = Get-PropCI -Obj $Manifest -Name $Contract.key
    if ($null -eq $cmp) { return $out }
    $out.hasComparison = $true
    $flat = ($cmp | ConvertTo-Json -Depth 8 -Compress)
    $out.declaredBaseline = $flat
    $tokens = Get-PropCI -Obj $Contract -Name 'typeTokens'
    $leaves = @(Get-LeafPairs -Obj $cmp)
    $typeLeafValues = @()
    $allValues = @()
    foreach ($lf in $leaves) {
        $allValues += $lf.value
        if ($lf.key -match '(?i)(type|kind|mode|compare|comparison|对比|类型)') { $typeLeafValues += $lf.value }
    }
    foreach ($t in @('direction', 'model')) {
        $tok = $null
        if ($null -ne $tokens) { $tok = Get-PropCI -Obj $tokens -Name $t }
        if ([string]::IsNullOrEmpty($tok)) { continue }
        $hit = $false
        foreach ($v in $typeLeafValues) { if ($v -ieq $tok) { $hit = $true; break } }
        if (-not $hit) { foreach ($v in $allValues) { if ($v -ieq $tok) { $hit = $true; break } } }
        if ($hit) { $out.declaredType = $t; break }
    }
    if ($null -eq $out.declaredType) {
        if ($flat -match '方向对比|(?i)"direction"') { $out.declaredType = 'direction' }
        elseif ($flat -match '模型对比|(?i)"model"') { $out.declaredType = 'model' }
    }

    if ($out.declaredType -eq 'direction' -and $out.mixed) {
        $out.violations += ('方向对比批次出现不同模型：' + ($uniq -join ' / ') + '（同批混用）')
    }
    if ($out.declaredType -eq 'model' -and $out.sameModel) {
        $out.violations += ('模型对比批次全部为同一模型（' + ($models | Select-Object -First 1) + '），不构成多模型对比')
    }
    return $out
}

# ---------------------------------------------------------------------------
# 夹具 / 运行时夹具生成（按探测到的契约形状构造，不预设键名）
# ---------------------------------------------------------------------------
function New-ComparisonValue {
    # 按契约形状**结构化构造**一批的对比类型值（不靠字符串替换文档示例——示例常带 <placeholder> 占位，
    # 替换会静默失效，正是 mock 演练抓到的坑）：
    #   - 字符串形态：该值本身即受控基准 → 直接取 BaselineValue
    #   - 对象形态：识别「类型叶」（值等于任一已知枚举 token）与「基准叶」（其余第一个叶）后重建
    #   - 识别不出类型叶 → 原样返回示例（调用方据此 skip，不误判）
    param($Contract, [string]$TypeToken, [string]$BaselineValue)
    $example = $Contract.example
    if ($null -eq $example) { return $null }
    if ($example -is [string]) { return $BaselineValue }

    $leaves = @(Get-LeafPairs -Obj $example)
    if ($leaves.Count -eq 0) { return $example }

    $tokens = @()
    foreach ($t in @('direction', 'model', 'mixed')) {
        $tok = Get-PropCI -Obj $Contract.typeTokens -Name $t
        if (-not [string]::IsNullOrEmpty($tok)) { $tokens += $tok }
    }
    $typeKey = $null
    foreach ($lf in $leaves) { if ($tokens -contains $lf.value) { $typeKey = $lf.key; break } }
    if ($null -eq $typeKey) { return $example }

    $baselineKey = $null
    foreach ($lf in $leaves) { if ($lf.key -ne $typeKey) { $baselineKey = $lf.key; break } }

    $obj = [ordered]@{}
    $obj[$typeKey] = $TypeToken
    if ($null -ne $baselineKey -and -not [string]::IsNullOrEmpty($BaselineValue)) { $obj[$baselineKey] = $BaselineValue }
    return $obj
}

function Get-LegacyManifestFixture { return (Read-JsonFileSafe (Join-Path (Get-AdapterFixtureDir) 'legacy-manifest-no-comparison.json')) }

function New-VariantRecord {
    param([hashtable]$Base, [string]$Provider, [string]$Model)
    $rec = [ordered]@{
        id    = $Base.id
        name  = $Base.name
        desc  = $Base.desc
        type  = 'html'
        src   = $Base.src
        focus = $Base.focus
        model = [ordered]@{ provider = $Provider; model = $Model; source = 'dispatch' }
    }
    return $rec
}

function New-ComparisonManifestFile {
    # 依据探测到的契约形状生成运行时夹具；名称隔离，避免与冻结夹具混淆
    param([ValidateSet('direction', 'model', 'no-comparison')][string]$Scenario)
    $dir = Get-AdapterTempDir
    $contract = Get-ComparisonContract

    $bases = @(
        @{ id = 'a'; name = 'A · 信息优先'; desc = '信息密度优先'; src = 'direction-a-demo.html'; focus = 'info' },
        @{ id = 'b'; name = 'B · 任务优先'; desc = '任务引导优先'; src = 'direction-b-demo.html'; focus = 'task' },
        @{ id = 'c'; name = 'C · 体验优先'; desc = '视觉表现优先'; src = 'direction-c-demo.html'; focus = 'brand' }
    )

    # 方向对比：整批同一模型（取契约示例里的基准模型，取不到用固定样本）
    $sharedProvider = 'deepseek-official'; $sharedModel = 'deepseek-v4-pro'
    if (-not [string]::IsNullOrEmpty($contract.exampleModel) -and $contract.exampleModel -match '/') {
        $parts = $contract.exampleModel -split '/', 2
        $sharedProvider = $parts[0]; $sharedModel = $parts[1]
    }

    $variants = New-Object System.Collections.ArrayList
    if ($Scenario -eq 'direction') {
        foreach ($b in $bases) { [void]$variants.Add((New-VariantRecord -Base $b -Provider $sharedProvider -Model $sharedModel)) }
    }
    else {
        $pairs = @(
            @{ p = 'deepseek-official'; m = 'deepseek-v4-pro' },
            @{ p = 'moonshot'; m = 'kimi-k2' },
            @{ p = 'openrouter'; m = 'qwen3-max' }
        )
        for ($i = 0; $i -lt $bases.Count; $i++) {
            [void]$variants.Add((New-VariantRecord -Base $bases[$i] -Provider $pairs[$i].p -Model $pairs[$i].m))
        }
    }

    $manifest = [ordered]@{
        title    = '[演示判断单元] 方案对比'
        hint     = '选择最满意的方案后，在会话中告知 UX（如"选 B"）'
        variants = @($variants)
    }

    if ($Scenario -ne 'no-comparison' -and $contract.documented) {
        $value = $contract.example
        if ($Scenario -eq 'direction') {
            $tok = $contract.typeTokens.direction
            if ([string]::IsNullOrEmpty($tok)) { $value = $contract.example }
            else { $value = (New-ComparisonValue -Contract $contract -TypeToken $tok -BaselineValue ($sharedProvider + '/' + $sharedModel)) }
        }
        if ($Scenario -eq 'model') {
            $mtok = $contract.typeTokens.model
            if ([string]::IsNullOrEmpty($mtok)) { $value = $contract.example }
            else { $value = (New-ComparisonValue -Contract $contract -TypeToken $mtok -BaselineValue 'B · 任务优先') }
        }
        $manifest[$contract.key] = $value
    }

    $name = 'manifest-' + $Scenario + '.json'
    $path = Join-Path $dir $name
    [void](Write-Utf8JsonFile -Path $path -Object $manifest)
    return $path
}
