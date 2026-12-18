#Requires -Version 5.1
<#
.SYNOPSIS
  ux-layout-decision-gate QA 适配层——隔离「实现形态」，让测试主体在 DEV 交付前可跑、交付后零改动绑定。

.DESCRIPTION
  本文件是「整页/结构级排版决策门」（需求 #2，archive 2026-12-11-ux-flow-sequencing-gates，
  goal-tree 节点 n7）测试与实现之间的**唯一形态耦合点**。测试主体
  （ux-layout-decision-gate-qa-verify.ps1）只调用下面的函数，不直接摸路径 / 键名 / 措辞：

    Get-UxDocBundle            角色卡 + 执行策略 + 自检清单 + 附件模板 + 交付门源码
    Test-FeatureDelivered      本需求是否已交付（未交付 → 文档锚类用例 skip，不制造假红）
    Get-GateOrderAnchors       门序锚（布局方案 → 用户显式决策 → 入账 → 才可生成定稿产物）
    Get-DeclarationAnchors     触发判定声明锚（结构级/组件级 + 随解读确认 + 禁事后降级 + 一致性复核）
    Get-StructureLockAnchors   结构锁定锚（迭代不改区块划分 + 需改重新过门留痕 + 不静默沿用）
    Get-TriggerScopeAnchors    触发范围锚（5 类结构性信号 + 响应式断点 + 组件级豁免 + 全新页面）
    Get-SelfCheckAnchors       自检清单锚（排版决策留痕 / 声明-实际一致性 / 豁免声明）
    Test-SpecDecisionSection   附件「设计决策记录」段承载排版决策
    Get-GateProbe              交付门是否已实现排版决策核验
    Get-GateClosure            Test-RoleUxDeliverableGate 的 AST 传递闭包
    Invoke-LedgerClassification 用**门内真实分类器**（Get-UxGateLayoutLedger）判账本条目
    New-LedgerEntryObject      账本条目夹具（trigger / decision / 代理 / PM 策略检查点）
    Invoke-GateFixture         在隔离夹具归档上跑真实 ux-deliverable-gate
    Get-GateFixtureVariant     夹具变体表（声明 / 账本 / 附件 / 索引 / 时序五维）

  需求侧契约（requirements/ux-layout-decision-gate.md 验收 1–5 + 边界与异常 + overview
  整体验收判据 2 + plan.json S2 切片 + report/architecture-conventions.md §1「#2」行）只说
  「行为」，不说实现形态；验证会话只改本文件，测试主体零改动。

  绑定契约（逐层降级）：
    1) 文档契约锚：rdd-ux/SKILL.md、references/execution-strategy.md、references/self-check.md、
       references/spec-template.md。锚点按「段内近距离共现」判定，不锁章节名与句序；
       近距离约束避免「同一大段里各说各话」被误判为已成句。
    2) 账本契约：分类**不自己实现**——本层用 AST 闭包调门内 `Get-UxGateLayoutLedger`，
       断言只消费其 triggers / decisions / latest_* 结果，实现换判别口径时测试主体零改动。
       夹具条目形态（kind=layout_trigger|layout_decision、decision_class、layout_* 标记、
       requirement / scope / decider / at）按实现读侧契约落盘。
    3) 交付门契约：architecture-conventions §1 钉死落位在
       rdd-engine/scripts/delivery-bridge.ps1 的 ux-deliverable-gate。本层用 AST 提取
       Test-RoleUxDeliverableGate 及其传递依赖闭包，注入 fixture 上下文（覆盖
       Get-UxGateBridgeContext），无需真实 bridge run 即可跑真实门；新检查若写在门内
       （或被门内函数按名调用）自动被闭包纳入。
    4) 实现缺席：Get-GateProbe 返回 available=$false，「期望拒收」的门类用例与账本分类
       用例按「待 DEV 交付」skip；「期望放行」的门类用例（防一律拒收的护网）与哨兵照常运行。

  本文件不写仓库任何位置；夹具只落 %TEMP% 一次性根（零真仓污染）。
#>

$ErrorActionPreference = 'Stop'

$Script:RepoRoot = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
$Script:FixtureDir = Join-Path $PSScriptRoot 'fixtures'
$Script:WorkRoot = Join-Path $env:TEMP ('ux-layout-gate-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
if (-not (Test-Path -LiteralPath $Script:WorkRoot)) { New-Item -ItemType Directory -Path $Script:WorkRoot -Force | Out-Null }

# 结构性触发信号（需求「触发范围（整页/结构级）」口径；#1「布局优先」信号集须逐项对应）
$Script:StructuralSignals = @('新增页面', '整页改版', '页面骨架', '区块划分', '跨区块重排')

# ---------------------------------------------------------------------------
# 通用工具
# ---------------------------------------------------------------------------
function Get-AdapterRepoRoot { return $Script:RepoRoot }
function Get-AdapterFixtureDir { return $Script:FixtureDir }

function Read-Utf8Text {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function ConvertFrom-JsonSafe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    try { return ($Text | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

function Write-Utf8Text {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Get-PropValue {
    param($Obj, [string[]]$Names)
    if ($null -eq $Obj) { return $null }
    foreach ($n in $Names) {
        if ($Obj -is [System.Collections.IDictionary]) {
            if ($Obj.Contains($n)) { return $Obj[$n] }
        } else {
            $p = $Obj.PSObject.Properties[$n]
            if ($p) { return $p.Value }
        }
    }
    return $null
}

# 段切分：段落（空行分隔）与单行都参与「段内近距离共现」判定——容忍 Markdown 折行
function Split-Segments {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $out = New-Object System.Collections.ArrayList
    $para = New-Object System.Collections.ArrayList
    foreach ($l in @($Text -split "`r?`n")) {
        if ([string]::IsNullOrWhiteSpace($l)) {
            if ($para.Count -gt 0) { [void]$out.Add(($para -join ' ')); $para.Clear() }
            continue
        }
        [void]$out.Add($l.Trim())
        [void]$para.Add($l.Trim())
    }
    if ($para.Count -gt 0) { [void]$out.Add(($para -join ' ')) }
    return @($out)
}

function Test-SegmentPattern {
    # 任一「段落或行」命中该近距离共现模式即成立
    param([string[]]$Segments, [string]$Pattern)
    foreach ($s in $Segments) { if ($s -match $Pattern) { return $true } }
    return $false
}

function Get-MarkdownTables {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $lines = @($Text -split "`r?`n")
    $tables = New-Object System.Collections.ArrayList
    $i = 0
    while ($i -lt $lines.Count) {
        if ($lines[$i] -match '^\s*\|') {
            $start = $i
            $block = New-Object System.Collections.ArrayList
            while ($i -lt $lines.Count -and $lines[$i] -match '^\s*\|') { [void]$block.Add($lines[$i]); $i++ }
            $rows = New-Object System.Collections.ArrayList
            foreach ($l in $block) {
                if ($l -match '^\s*\|[\s:\-]+\|\s*$') { continue }
                $inner = $l.Trim()
                if ($inner.StartsWith('|')) { $inner = $inner.Substring(1) }
                if ($inner.EndsWith('|')) { $inner = $inner.Substring(0, $inner.Length - 1) }
                [void]$rows.Add(@($inner -split '\|' | ForEach-Object { $_.Trim() }))
            }
            if ($rows.Count -ge 2) {
                [void]$tables.Add(@{ startLine = $start + 1; header = @($rows[0]); rows = @($rows | Select-Object -Skip 1) })
            }
        }
        else { $i++ }
    }
    return @($tables)
}

function Get-SectionText {
    # 取「## <section>」到下一个同级/上级标题之间的正文（容忍编号前缀与标题尾巴）
    param([string]$Text, [string]$Section)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $out = New-Object System.Collections.ArrayList
    $inside = $false
    foreach ($l in @($Text -split "`r?`n")) {
        if ($l -match '^(#{2,3})\s+') {
            if ($inside) { break }
            $title = ($l -replace '^#{2,3}\s+', '').Trim()
            if ($title -match [regex]::Escape($Section)) { $inside = $true; continue }
        }
        if ($inside) { [void]$out.Add($l) }
    }
    return ($out -join "`r`n")
}

# ---------------------------------------------------------------------------
# 文档束
# ---------------------------------------------------------------------------
$script:DocBundle = $null

function Get-UxDocBundle {
    if ($null -ne $script:DocBundle) { return $script:DocBundle }
    $r = $Script:RepoRoot
    $script:DocBundle = @{
        skill        = Read-Utf8Text (Join-Path $r 'rdd-ux\SKILL.md')
        strategy     = Read-Utf8Text (Join-Path $r 'rdd-ux\references\execution-strategy.md')
        selfCheck    = Read-Utf8Text (Join-Path $r 'rdd-ux\references\self-check.md')
        specTemplate = Read-Utf8Text (Join-Path $r 'rdd-ux\references\spec-template.md')
        mockup       = Read-Utf8Text (Join-Path $r 'rdd-ux\references\mockup-generation.md')
        bridge       = Read-Utf8Text (Join-Path $r 'rdd-engine\scripts\delivery-bridge.ps1')
    }
    return $script:DocBundle
}

function Get-UxFlowText {
    $b = Get-UxDocBundle
    $parts = @()
    foreach ($t in @($b.skill, $b.strategy)) { if (-not [string]::IsNullOrEmpty($t)) { $parts += $t } }
    return ($parts -join "`n")
}

# ---------------------------------------------------------------------------
# 门序锚（验收 1：未取得用户排版决策 → 不生成定稿产物、不归档）
# ---------------------------------------------------------------------------
function Get-GateOrderAnchors {
    param([string]$FlowText, [string]$SelfText = '')
    $all = @(Split-Segments $FlowText) + @(Split-Segments $SelfText)
    return @{
        planChoice         = (Test-SegmentPattern $all '布局方案[^。；]{0,60}(多方案|单个?方案|方案选择|选一|选择方案)')
        userDecision       = (Test-SegmentPattern $all '用户[^。；]{0,24}(显式)?(排版|布局)[^。；]{0,10}决策')
        ledgered           = (Test-SegmentPattern $all '(排版|布局)[^。；]{0,24}决策[^。；]{0,60}decisions\.jsonl|decisions\.jsonl[^。；]{0,60}(排版|布局)[^。；]{0,12}决策')
        finalAfterDecision = (Test-SegmentPattern $all '决策[^。；]{0,60}(之后|后才|才可|方可)[^。；]{0,80}(final\.html|final-index)')
        noPremature        = (Test-SegmentPattern $all '(未取得|未获|没有|缺|尚无|未过)[^。；]{0,14}(排版|布局)[^。；]{0,8}决策[^。；]{0,50}(不得|不生成|禁止|拒收)')
    }
}

# ---------------------------------------------------------------------------
# 触发判定声明锚（验收 3）
# ---------------------------------------------------------------------------
function Get-DeclarationAnchors {
    param([string]$FlowText, [string]$SelfText = '')
    $all = @(Split-Segments $FlowText) + @(Split-Segments $SelfText)
    return @{
        structuralDecl   = (Test-SegmentPattern $all '结构级[^。；]{0,24}(声明|判定|触发)|(声明|判定)[^。；]{0,24}结构级')
        componentDecl    = (Test-SegmentPattern $all '组件级[^。；]{0,26}(声明|判定|豁免|不触发|微调)')
        declaredWithRead = (Test-SegmentPattern $all '(随需求解读|解读时|解读中|与解读一起|解读消息)[^。；]{0,50}(触发判定|结构级|组件级)[^。；]{0,40}(确认|经用户)|(触发判定|结构级|组件级)[^。；]{0,40}(随需求解读|解读时|解读中)[^。；]{0,30}确认')
        noDowngrade      = (Test-SegmentPattern $all '(不得|禁止|不允许)[^。；]{0,24}(事后|自行|静默)[^。；]{0,14}(降级|改判|豁免)')
        exemptionWording = (Test-SegmentPattern $all '无排版结构变化[^。；]{0,24}(声明|交付|注明)|(声明|交付|注明)[^。；]{0,24}无排版结构变化')
        consistencyCheck = (Test-SegmentPattern $all '(一致性|核对|复核|比对)[^。；]{0,40}(触发判定|声明|判定)[^。；]{0,40}(实际改动|实际变更|实际范围|实际改动范围)')
    }
}

# ---------------------------------------------------------------------------
# 结构锁定锚（验收 4）
# ---------------------------------------------------------------------------
function Get-StructureLockAnchors {
    param([string]$FlowText, [string]$SelfText = '')
    $all = @(Split-Segments $FlowText) + @(Split-Segments $SelfText)
    $lockHit = (Test-SegmentPattern $all '(区块划分|布局结构)[^。；]{0,48}(不得|不改变|不能改|不改|禁止)|(不得|不改变|不能改|不改|禁止)[^。；]{0,48}(区块划分|布局结构)')
    # 结构锁定还须落在「视觉迭代」语境里，避免把门序行里的「不得进入视觉定稿」算作锁定
    $iterHit = (Test-SegmentPattern $all '(视觉迭代|后续迭代|迭代稿|迭代阶段)')
    return @{
        lock          = ($lockHit -and $iterHit)
        lockHit       = $lockHit
        iterHit       = $iterHit
        regate        = (Test-SegmentPattern $all '(重新过门|重新走门|再过门|重走门)[^。；]{0,40}(留痕|入账|decisions|记录)')
        noSilentReuse = (Test-SegmentPattern $all '(不静默|不得静默|不沿用|不得沿用)[^。；]{0,24}(旧决策|旧确认|上次决策)')
    }
}

# ---------------------------------------------------------------------------
# 触发范围锚（验收 1 / 边界：全新页面、组件级豁免、响应式断点）
# ---------------------------------------------------------------------------
function Get-TriggerScopeAnchors {
    param([string]$FlowText)
    $layoutRow = ''
    $table = $null
    foreach ($t in (Get-MarkdownTables $FlowText)) {
        $h = ($t.header -join ' ')
        if ($h -match '判定' -and $h -match '信号' -and $h -match '顺序') { $table = $t; break }
    }
    if ($null -ne $table) {
        foreach ($r in @($table.rows)) {
            $joined = (@($r) -join ' ')
            if ($joined -match '布局优先') { $layoutRow = $joined; break }
        }
    }
    $signals = @()
    foreach ($sig in $Script:StructuralSignals) {
        if ($FlowText -match [regex]::Escape($sig)) { $signals += $sig }
    }
    $segs = @(Split-Segments $FlowText)
    $mismatch = @()
    if (-not [string]::IsNullOrWhiteSpace($layoutRow)) {
        foreach ($sig in $Script:StructuralSignals) {
            if ($layoutRow -match [regex]::Escape($sig) -and $signals -notcontains $sig) { $mismatch += $sig }
        }
    }
    return @{
        signals            = @($signals)
        signalCount        = $signals.Count
        layoutRow          = $layoutRow
        mismatchWithLayout = @($mismatch)
        hasResponsive      = ($FlowText -match '响应式' -and $FlowText -match '断点')
        componentExempt    = (Test-SegmentPattern $segs '(纯组件|组件内部|组件级)[^。；]{0,40}(不触发|豁免|微调)')
        newPageStructural  = (Test-SegmentPattern $segs '(全新页面|新增页面)[^。；]{0,40}结构级|结构级[^。；]{0,40}(全新页面|新增页面)')
    }
}

# ---------------------------------------------------------------------------
# 自检清单锚（验收 2 的留痕检查项 + 验收 3 的一致性复核项 + 验收 5 的豁免声明）
# ---------------------------------------------------------------------------
function Get-SelfCheckAnchors {
    param([string]$SelfText)
    $segs = @(Split-Segments $SelfText)
    return @{
        decisionTraceItem = (Test-SegmentPattern $segs '(排版|布局)[^。；]{0,12}决策[^。；]{0,80}(decisions\.jsonl|决策账本|留痕|入账)')
        consistencyItem   = (Test-SegmentPattern $segs '(一致性|核对|复核|比对)[^。；]{0,40}(触发判定|声明|判定)[^。；]{0,40}(实际|改动|变更)')
        exemptionItem     = (Test-SegmentPattern $segs '无排版结构变化')
    }
}

# ---------------------------------------------------------------------------
# 附件「设计决策记录」段（验收 2：排版决策记录形态）
# ---------------------------------------------------------------------------
function Test-SpecDecisionSection {
    param([string]$SpecText)
    $sec = Get-SectionText $SpecText '设计决策记录'
    if ([string]::IsNullOrWhiteSpace($sec)) { return @{ exists = $false; mentionsLayoutDecision = $false; section = '' } }
    $mentions = ($sec -match '(排版|布局)') -and ($sec -match '(方案|决策|确认)')
    return @{ exists = $true; mentionsLayoutDecision = $mentions; section = $sec }
}

# ---------------------------------------------------------------------------
# 需求是否已交付（门探针 / 文档锚任一命中）——未交付时文档锚类用例 skip
# ---------------------------------------------------------------------------
function Test-FeatureDelivered {
    $b = Get-UxDocBundle
    if ((Get-GateProbe).available) { return $true }
    $flow = Get-UxFlowText
    $d = Get-DeclarationAnchors -FlowText $flow -SelfText $b.selfCheck
    if ($d.structuralDecl -or $d.declaredWithRead) { return $true }
    if ((Get-SelfCheckAnchors $b.selfCheck).decisionTraceItem) { return $true }
    if ((Get-StructureLockAnchors -FlowText $flow -SelfText $b.selfCheck).regate) { return $true }
    return $false
}

# ---------------------------------------------------------------------------
# 交付门探针 + AST 闭包
# ---------------------------------------------------------------------------
function Get-GateProbe {
    $b = Get-UxDocBundle
    $t = [string]$b.bridge
    $layoutHits = 0
    foreach ($p in @('排版决策', '布局决策', '(?i)layout.?decision')) { $layoutHits += ([regex]::Matches($t, $p)).Count }
    $ledgerHits = 0
    foreach ($p in @('decisions\.jsonl', '(?i)decision.?ledger')) { $ledgerHits += ([regex]::Matches($t, $p)).Count }
    return @{
        sourcePresent = (-not [string]::IsNullOrWhiteSpace($t))
        layoutHits    = $layoutHits
        ledgerHits    = $ledgerHits
        available     = ($layoutHits -gt 0 -and $ledgerHits -gt 0)
    }
}

$script:GateClosure = $null

function Get-GateClosure {
    # Test-RoleUxDeliverableGate 及其按名引用的本地函数传递闭包（实现新增的检查函数自动纳入）
    if ($null -ne $script:GateClosure) { return $script:GateClosure }
    $bridgePath = Join-Path $Script:RepoRoot 'rdd-engine\scripts\delivery-bridge.ps1'
    if (-not (Test-Path -LiteralPath $bridgePath -PathType Leaf)) { return $null }
    $tokens = $null
    $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($bridgePath, [ref]$tokens, [ref]$errs)
    if ($errs -and @($errs).Count -gt 0) { return $null }
    $defs = @{}
    foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        if (-not $defs.ContainsKey($f.Name)) { $defs[$f.Name] = $f }
    }
    $rootName = 'Test-RoleUxDeliverableGate'
    if (-not $defs.ContainsKey($rootName)) { return $null }
    $seen = New-Object System.Collections.Generic.HashSet[string]
    $queue = New-Object System.Collections.Generic.Queue[string]
    $queue.Enqueue($rootName)
    while ($queue.Count -gt 0) {
        $name = $queue.Dequeue()
        if ($seen.Contains($name) -or -not $defs.ContainsKey($name)) { continue }
        [void]$seen.Add($name)
        $body = $defs[$name].Body.Extent.Text
        foreach ($m in [regex]::Matches($body, '\b([A-Z][A-Za-z0-9]*-[A-Za-z0-9]+)\b')) {
            $cand = $m.Groups[1].Value
            if ($defs.ContainsKey($cand) -and -not $seen.Contains($cand)) { $queue.Enqueue($cand) }
        }
    }
    $script:GateClosure = @{ names = @($seen | Sort-Object); defs = $defs; bridge = $bridgePath }
    return $script:GateClosure
}

function New-GateClosureScript {
    # 闭包源码 + 调用尾巴（调用方注入上下文变量后执行）
    param([string]$Tail)
    $closure = Get-GateClosure
    if ($null -eq $closure) { return $null }
    $sb = New-Object System.Text.StringBuilder
    foreach ($n in @($closure.names)) {
        [void]$sb.AppendLine($closure.defs[$n].Extent.Text)
        [void]$sb.AppendLine('')
    }
    [void]$sb.AppendLine($Tail)
    return $sb.ToString()
}

# ---------------------------------------------------------------------------
# 账本条目夹具（按实现读侧契约落盘：kind / decision_class / requirement / scope / decider / at）
# ---------------------------------------------------------------------------
function New-LedgerEntryObject {
    param(
        [ValidateSet('trigger-structural', 'trigger-component', 'decision-user', 'decision-single',
            'decision-agent', 'pm-policy', 'decision-after-trigger', 'decision-future')]
        [string]$Mode = 'decision-user',
        [string]$EntryId = 'D90',
        [string]$RequirementId = 'settings-revamp',
        [string]$At = ''
    )
    if ([string]::IsNullOrWhiteSpace($At)) {
        $At = switch ($Mode) {
            'trigger-structural' { '2026-12-15T00:00:00Z' }
            'trigger-component' { '2026-12-15T00:00:00Z' }
            'decision-future' { '2099-01-01T00:00:00Z' }
            default { '2026-12-15T01:00:00Z' }
        }
    }
    $base = [ordered]@{
        at          = $At
        run_id      = $null
        kind        = 'layout_trigger'
        role        = 'UX'
        ref_entry   = ''
        entry_id    = $EntryId
        decider     = 'user'
        requirement = $RequirementId
        scope       = 'structural'
        decision    = '结构级：整页改版'
    }
    switch ($Mode) {
        'trigger-structural' {
            $base['kind'] = 'layout_trigger'
            $base['scope'] = 'structural'
            $base['decision'] = '结构级：整页改版 / 页面骨架或区块划分变化'
            $base['checkpoint'] = '触发判定（排版决策门）'
        }
        'trigger-component' {
            $base['kind'] = 'layout_trigger'
            $base['scope'] = 'component'
            $base['decision'] = '组件级：无排版结构变化'
            $base['checkpoint'] = '触发判定（排版决策门）'
        }
        'decision-user' {
            $base['kind'] = 'layout_decision'
            $base['scope'] = 'structural'
            $base['checkpoint'] = '排版方案决策（设置页整页改版）'
            $base['options'] = @('A 双列卡片', 'B 单列分步')
            $base['decision'] = 'B（单列分步）'
            $base['reason'] = '用户在布局方案对比后选择 B'
            $base['decision_class'] = 'layout-decision'
            $base['layout_decision'] = $true
        }
        'decision-after-trigger' {
            $base['kind'] = 'layout_decision'
            $base['scope'] = 'structural'
            $base['checkpoint'] = '排版方案决策（设置页整页改版）'
            $base['options'] = @('A 双列卡片', 'B 单列分步')
            $base['decision'] = 'B（单列分步）'
            $base['reason'] = '用户在布局方案对比后选择 B'
            $base['decision_class'] = 'layout-decision'
            $base['layout_decision'] = $true
        }
        'decision-single' {
            $base['kind'] = 'layout_decision'
            $base['scope'] = 'structural'
            $base['checkpoint'] = '排版方案确认（设置页整页改版）'
            $base['options'] = @('A 单方案：三段式设置页')
            $base['decision'] = '确认单方案（A）'
            $base['reason'] = '单方案确认也视为显式决策，不强制多方案'
            $base['decision_class'] = 'layout-decision'
            $base['layout_decision'] = $true
        }
        'decision-agent' {
            $base['kind'] = 'layout_decision'
            $base['scope'] = 'structural'
            $base['decider'] = 'UX'
            $base['checkpoint'] = '排版方案决策（设置页整页改版）'
            $base['options'] = @('A 双列卡片', 'B 单列分步')
            $base['decision'] = 'B（单列分步）'
            $base['reason'] = 'UX 自行判断为更优方案'
            $base['decision_class'] = 'layout-decision'
            $base['layout_decision'] = $true
        }
        'decision-future' {
            $base['kind'] = 'layout_decision'
            $base['scope'] = 'structural'
            $base['checkpoint'] = '排版方案决策（设置页整页改版）'
            $base['options'] = @('A 双列卡片', 'B 单列分步')
            $base['decision'] = 'B（单列分步）'
            $base['reason'] = '用户在布局方案对比后选择 B'
            $base['decision_class'] = 'layout-decision'
            $base['layout_decision'] = $true
        }
        'pm-policy' {
            $base['kind'] = 'checkpoint'
            $base['role'] = 'PM'
            $base['scope'] = $null
            $base['requirement'] = $null
            $base['checkpoint'] = '排版决策门的覆盖范围'
            $base['options'] = @('有布局影响就必须决策', '所有 UX 任务一律强制', '仅整页/结构级改动强制')
            $base['decision'] = '仅整页/结构级改动强制：整页/页面骨架/区块划分变化（含全新页面）必须先取得用户排版决策才可定稿；纯组件样式微调豁免'
            $base['reason'] = '用户选择：组件级微调没有真正的排版分步，强制确认只会增加轮次'
            $base['background'] = 'UX 存在不等用户排版决策就定好设计终稿的问题'
        }
    }
    return $base
}

function Invoke-LedgerClassification {
    # 用门内**真实**分类器（Get-UxGateLayoutLedger）判账本：本层只落夹具、不重实现判别口径
    param([string]$LedgerPath, [string]$RequirementId = 'settings-revamp')
    $probe = Get-GateProbe
    if (-not $probe.available) { return @{ available = $false; error = '交付门未实现排版决策核验（Get-GateProbe 未命中）' } }
    $archive = Split-Path -Parent $LedgerPath
    $code = New-GateClosureScript -Tail 'return (Get-UxGateLayoutLedger -Archive $script:UxLayoutLedgerArchive -RequirementId $script:UxLayoutLedgerReq)'
    if ($null -eq $code) { return @{ available = $false; error = 'AST 提取失败（门闭包为空）' } }
    $script:UxLayoutLedgerArchive = $archive
    $script:UxLayoutLedgerReq = $RequirementId
    try {
        $led = & ([scriptblock]::Create($code))
    } catch {
        return @{ available = $false; error = ('账本分类器执行异常: ' + $_.Exception.Message) }
    }
    return @{
        available       = $true
        error           = ''
        exists          = [bool]$led.exists
        triggers        = @($led.triggers)
        decisions       = @($led.decisions)
        latest_trigger  = $led.latest_trigger
        latest_decision = $led.latest_decision
        warnings        = @($led.warnings)
        hasUserDecision = ($null -ne $led.latest_decision)
        hasTrigger      = ($null -ne $led.latest_trigger)
        triggerScope    = $(if ($null -ne $led.latest_trigger) { [string]$led.latest_trigger.scope } else { '' })
        decisionScope   = $(if ($null -ne $led.latest_decision) { [string]$led.latest_decision.scope } else { '' })
    }
}

# ---------------------------------------------------------------------------
# 夹具变体五维：declaration / ledger / attachment / index / timing
#   declaration: structural | component | component-no-phrase | new-page | verbal | none | double
#   ledger:      条目模式数组（New-LedgerEntryObject -Mode）
#   attachment:  complete | missing-decision | none（无 -ux.md 附件）
#   index:       valid | dead-link
#   timing:      normal | stale-artifact（定稿产物早于决策）
# ---------------------------------------------------------------------------
function Get-GateFixtureVariant {
    return @{
        'structural-no-decision'    = @{ declaration = 'structural'; ledger = @('trigger-structural'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '结构级缺排版决策（L2）' }
        'structural-with-decision'  = @{ declaration = 'structural'; ledger = @('trigger-structural', 'decision-user'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'accept'; reason = '结构级 + 触发判定与用户决策均入账' }
        'pm-checkpoint-only'        = @{ declaration = 'structural'; ledger = @('trigger-structural', 'pm-policy'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = 'PM 策略检查点不算排版决策（L2）' }
        'verbal-claim-only'         = @{ declaration = 'verbal'; ledger = @('trigger-structural'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '附件口头声称已决策但账本无决策条目（L2）' }
        'agent-decider'             = @{ declaration = 'structural'; ledger = @('trigger-structural', 'decision-agent'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = 'decider≠user 的条目不算用户决策（L2）' }
        'component-no-trigger'      = @{ declaration = 'component'; ledger = @(); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '组件级附件有固定短语但缺 layout_trigger' }
        'component-declared'        = @{ declaration = 'component'; ledger = @('trigger-component'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'accept'; reason = '组件级声明「无排版结构变化」+ 组件级 trigger' }
        'single-option'             = @{ declaration = 'structural'; ledger = @('trigger-structural', 'decision-single'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'accept'; reason = '单方案确认也视为显式决策' }
        'new-page-no-decision'      = @{ declaration = 'new-page'; ledger = @('trigger-structural'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '全新页面按结构级，缺决策即拒（L2）' }
        'no-declaration'            = @{ declaration = 'none'; ledger = @('trigger-structural', 'decision-user'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '附件缺「触发判定」声明行（L0①，声明面不可省）' }
        'trigger-missing'           = @{ declaration = 'structural'; ledger = @('decision-user'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '有声明但账本缺 layout_trigger（L0②）' }
        'scope-mismatch'            = @{ declaration = 'component'; ledger = @('trigger-structural'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '声明组件级与账本结构级 trigger 矛盾（L1 事后降级检出）' }
        'component-no-phrase'       = @{ declaration = 'component-no-phrase'; ledger = @('trigger-component'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '组件级声明缺「无排版结构变化」固定短语（L3）' }
        'component-with-decision'   = @{ declaration = 'component'; ledger = @('trigger-component', 'decision-after-trigger'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '声明组件级却存在排版决策（L3 声明与实际不符）' }
        'multi-declaration'         = @{ declaration = 'double'; ledger = @('trigger-structural', 'decision-user'); attachment = 'complete'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '多条「触发判定」声明（L0① 单一声明）' }
        'stale-artifact'            = @{ declaration = 'structural'; ledger = @('trigger-structural', 'decision-future'); attachment = 'complete'; index = 'valid'; timing = 'stale-artifact'; expectation = 'reject'; reason = '定稿产物早于用户排版决策（L4 门序时序）' }
        'no-attachment'             = @{ declaration = 'none'; ledger = @('trigger-structural', 'decision-user'); attachment = 'none'; index = 'valid'; timing = 'normal'; expectation = 'accept'; reason = '无 UX 附件（空产物）静默通过，门不泛化到无附件交付' }
        'g1-missing-section'        = @{ declaration = 'structural'; ledger = @('trigger-structural', 'decision-user'); attachment = 'missing-decision'; index = 'valid'; timing = 'normal'; expectation = 'reject'; reason = '既有 G1 附件必备段不得放松' }
        'g2-dead-link'              = @{ declaration = 'structural'; ledger = @('trigger-structural', 'decision-user'); attachment = 'complete'; index = 'dead-link'; timing = 'normal'; expectation = 'reject'; reason = '既有 G2 定稿索引死链不得放松' }
    }
}

function New-UxAttachmentText {
    param([string]$Declaration, [switch]$OmitDecisionSection)
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('# 设计附件 — 设置页整页改版')
    [void]$lines.Add('')
    if ($Declaration -ne 'none') {
        [void]$lines.Add('## 触发判定（排版决策门）')
        [void]$lines.Add('')
        switch ($Declaration) {
            'structural' { [void]$lines.Add('- 触发判定：结构级（整页改版 / 页面骨架或区块划分变化）') }
            'new-page' { [void]$lines.Add('- 触发判定：结构级（新增页面）') }
            'component' { [void]$lines.Add('- 触发判定：组件级（无排版结构变化）') }
            'component-no-phrase' { [void]$lines.Add('- 触发判定：组件级（纯组件内部样式微调）') }
            'verbal' {
                [void]$lines.Add('- 触发判定：结构级（整页改版）')
                [void]$lines.Add('- 排版决策：已取得用户确认（B 单列分步）')
            }
            'double' {
                [void]$lines.Add('- 触发判定：结构级（整页改版）')
                [void]$lines.Add('- 触发判定：组件级（无排版结构变化）')
            }
        }
        [void]$lines.Add('')
    }
    [void]$lines.Add('## 需求覆盖映射')
    [void]$lines.Add('')
    [void]$lines.Add('| 需求 | 对应产物 |')
    [void]$lines.Add('|------|----------|')
    [void]$lines.Add('| 验收 1 | design/mockups/final.html |')
    [void]$lines.Add('')
    [void]$lines.Add('## 1. 定稿产物索引与基底声明')
    [void]$lines.Add('')
    [void]$lines.Add('- 定稿 mockup：design/mockups/final.html')
    [void]$lines.Add('')
    if (-not $OmitDecisionSection) {
        [void]$lines.Add('## 7. 设计决策记录')
        [void]$lines.Add('')
        [void]$lines.Add('| 决策 | 选项 | 选择 | 理由 |')
        [void]$lines.Add('|------|------|------|------|')
        if ($Declaration -eq 'component' -or $Declaration -eq 'component-no-phrase') {
            [void]$lines.Add('| 组件参数（间距/字号） | 12/14 | 14 | 视觉微调，无排版结构变化 |')
        }
        else {
            [void]$lines.Add('| 排版方案（结构级） | A 双列卡片 / B 单列分步 | B | 用户选定 |')
        }
        [void]$lines.Add('')
    }
    [void]$lines.Add('## 自检报告')
    [void]$lines.Add('')
    [void]$lines.Add('| 维度 | 状态 | 备注 |')
    [void]$lines.Add('|------|------|------|')
    [void]$lines.Add('| 需求覆盖度 | ✅ | 夹具 |')
    [void]$lines.Add('')
    return ($lines -join "`r`n")
}

function New-GateFixture {
    param([string]$Variant)
    $all = Get-GateFixtureVariant
    if (-not $all.ContainsKey($Variant)) { throw "unknown fixture variant: $Variant" }
    $spec = $all[$Variant]
    $dir = Join-Path $Script:WorkRoot ($Variant + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $archive = Join-Path $dir 'archive'
    $mock = Join-Path $archive 'design\mockups'
    $design = Join-Path $archive 'design'
    New-Item -ItemType Directory -Path $mock -Force | Out-Null
    New-Item -ItemType Directory -Path $design -Force | Out-Null

    $finalRel = 'design/mockups/final.html'
    $finalAbs = Join-Path $archive ($finalRel -replace '/', '\')
    Write-Utf8Text $finalAbs '<!doctype html><html><body>final</body></html>'
    if ($spec.timing -eq 'stale-artifact') {
        # 门序时序夹具：定稿产物 mtime 早于决策（超过 60 秒容差）
        [System.IO.File]::SetLastWriteTimeUtc($finalAbs, [datetime]::SpecifyKind([datetime]::Parse('2026-12-14T00:00:00Z'), [System.DateTimeKind]::Utc))
    }

    $attachName = 'settings-revamp-ux.md'
    $attachRel = 'design/' + $attachName
    if ($spec.attachment -ne 'none') {
        $omit = ($spec.attachment -eq 'missing-decision')
        Write-Utf8Text (Join-Path $design $attachName) (New-UxAttachmentText -Declaration $spec.declaration -OmitDecisionSection:$omit)
    }

    $indexObjects = @([ordered]@{ id = 'final'; title = '定稿'; file = $finalRel })
    if ($spec.index -eq 'dead-link') {
        $indexObjects += [ordered]@{ id = 'ghost'; title = '缺失稿'; file = 'design/mockups/ghost.html' }
    }
    Write-Utf8Text (Join-Path $mock 'final-index.json') (([ordered]@{ task = 'settings-revamp'; mockups = @($indexObjects) }) | ConvertTo-Json -Depth 6)

    $ledgerPath = Join-Path $archive 'decisions.jsonl'
    $lines = New-Object System.Collections.ArrayList
    $idx = 0
    foreach ($mode in @($spec.ledger)) {
        $idx++
        $entry = New-LedgerEntryObject -Mode $mode -EntryId ("D{0}" -f (90 + $idx))
        [void]$lines.Add(($entry | ConvertTo-Json -Depth 8 -Compress))
    }
    Write-Utf8Text $ledgerPath (($lines -join "`r`n") + $(if ($lines.Count -gt 0) { "`r`n" } else { '' }))

    $designDocs = @()
    if ($spec.attachment -ne 'none') { $designDocs = @(@{ path = $attachRel }) }

    return @{
        variant     = $Variant
        dir         = $dir
        archive     = $archive
        attachment  = $attachRel
        designDocs  = $designDocs
        ledger      = $ledgerPath
        expectation = [string]$spec.expectation
        reason      = [string]$spec.reason
    }
}

function Invoke-GateFixture {
    # 在夹具归档上跑真实 ux-deliverable-gate：AST 闭包 + 覆盖 Get-UxGateBridgeContext。
    # 不依赖 Get-GateProbe（哨兵要能独立证明运行器可用）；是否「待交付 skip」由测试主体决定。
    param([string]$Variant)
    $fixture = New-GateFixture -Variant $Variant
    $code = New-GateClosureScript -Tail @'
function Get-UxGateBridgeContext { param($GatePayload) return $script:UxLayoutGateFixtureCtx }
return (Test-RoleUxDeliverableGate -GatePayload @{ scenario = 'bridge'; run_id = 'layout-gate-fixture'; node_id = 'n1' })
'@
    if ($null -eq $code) {
        return @{ available = $false; variant = $Variant; problems = @(); expectation = $fixture.expectation; fixture = $fixture; error = 'AST 提取失败（门闭包为空）' }
    }
    $script:UxLayoutGateFixtureCtx = @{
        bridge = @{ archive = $fixture.archive; archive_rel = 'fixture/archive' }
        task   = @{ designDocs = @($fixture.designDocs) }
    }
    try {
        $problems = & ([scriptblock]::Create($code))
    } catch {
        return @{ available = $true; variant = $Variant; problems = @(); expectation = $fixture.expectation; fixture = $fixture; error = ('门执行异常: ' + $_.Exception.Message) }
    }
    $arr = @($problems | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
    return @{ available = $true; variant = $Variant; problems = $arr; expectation = $fixture.expectation; fixture = $fixture; error = '' }
}

function Remove-GateFixture {
    param($Fixture)
    if ($null -eq $Fixture) { return }
    $d = [string]$Fixture.dir
    if (-not [string]::IsNullOrWhiteSpace($d) -and (Test-Path -LiteralPath $d)) {
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Clear-AdapterWorkRoot {
    if (Test-Path -LiteralPath $Script:WorkRoot) {
        Remove-Item -LiteralPath $Script:WorkRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
