#Requires -Version 5.1
# ux-layout-decision-gate QA 探针 — 整页/结构级排版决策门
# （archive 2026-12-11-ux-flow-sequencing-gates，需求 #2 / goal-tree 节点 n7，QA 时机一·测试先行）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/ux-layout-decision-gate.md 验收 1–5 + 边界与异常 + requirements/overview.md
# 整体验收判据 2 + plan.json S2 验收切片 + report/architecture-conventions.md §1「#2」行。
#
# 形态约束（rdd-qa qa-workflow「测试先行形态」，时机一）：
#   - 断言锚在需求可观测面：门序（布局方案 → 用户显式决策 → 入账 → 才可生成定稿产物）、
#     决策账本条目的机读可识别性与「不是 PM 策略检查点」的区分、交付门对缺决策交付的拒收、
#     触发判定声明随解读确认、结构锁定与重新过门、组件级豁免、触发范围与 #1 布局优先信号集对齐。
#     实现形态（章节位置/命名/条目字段组合/门内落位）收口在 layout-gate-adapter.ps1。
#   - 实现缺席时行为类用例 SKIP 并注明「待 DEV 交付」，不制造假红；同命令复跑即自动激活
#     （skip 守卫挂在 Get-GateProbe / 文档锚的缺席判定上）。
#   - 交付门类用例走真实 ux-deliverable-gate：AST 提取 Test-RoleUxDeliverableGate 传递闭包 +
#     注入夹具上下文（覆盖 Get-UxGateBridgeContext），无需真实 bridge run。
#   - 现在即可真实运行且必须全绿的护网：账本分类器（TC-003）、有决策/组件级/单方案/旧归档四类
#     放行（TC-006 / 015 / 018 / 021）、既有 G1/G2 不放松（TC-020）、哨兵自检（S1–S9）。
#
# 运行模式：
#   -Mode full      全量（默认）：21 条 TC + 9 项哨兵自检
#   -Mode baseline  回归子集：仅现在可真实运行的 6 条（003/006/015/018/020/021）+ 哨兵（应全绿）
#
# TC 编号与 .rdd/tests/ux-layout-decision-gate/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'layout-gate-adapter.ps1')

$Script:Mode        = $Mode
$Script:SuitePath   = $PSCommandPath
$Script:AdapterPath = Join-Path $PSScriptRoot 'layout-gate-adapter.ps1'
$Script:CasesPath   = Join-Path $PSScriptRoot 'cases.json'

$Script:Results  = New-Object System.Collections.ArrayList
$Script:Skipped  = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList
$Script:FixtureCache = @{}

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

function Get-GateFixtureResult {
    param([string]$Variant)
    if (-not $Script:FixtureCache.ContainsKey($Variant)) {
        $r = Invoke-GateFixture -Variant $Variant
        $Script:FixtureCache[$Variant] = $r
        if ($null -ne $r.fixture) { [void]$Script:Fixtures.Add($r.fixture) }
    }
    return $Script:FixtureCache[$Variant]
}

$Script:Fixtures = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------------------
# 哨兵：先证明探针本身可信
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    foreach ($p in @($Script:AdapterPath, $Script:SuitePath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $ok = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-Sentinel ("S1 UTF-8 BOM 完好：" + [System.IO.Path]::GetFileName($p)) $ok 'write/edit 工具会抹 BOM，落盘后须重补（PS5.1 无 BOM 按 ANSI 解码）'
    }
}

function Test-SentinelLiterals {
    $suite = Read-Utf8Text $Script:SuitePath
    $adapter = Read-Utf8Text $Script:AdapterPath
    $suiteOk = ($suite -match '排版决策') -and ($suite -match '结构锁定') -and
        ($suite -match '无排版结构变化') -and ($suite -match 'decisions\.jsonl')
    $adapterOk = ($adapter -match '排版决策') -and ($adapter -match '区块划分') -and
        ($adapter -match 'components|组件级') -and ($adapter -match '决策账本')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（排版决策 / 结构锁定 / 无排版结构变化 / 决策账本）' ($suiteOk -and $adapterOk) '字面量缺失或乱码会导致断言静默失效'
}

function Test-SentinelDocs {
    $b = Get-UxDocBundle
    $ok = (-not [string]::IsNullOrWhiteSpace($b.skill)) -and (-not [string]::IsNullOrWhiteSpace($b.strategy)) -and
        (-not [string]::IsNullOrWhiteSpace($b.selfCheck)) -and (-not [string]::IsNullOrWhiteSpace($b.specTemplate)) -and
        (-not [string]::IsNullOrWhiteSpace($b.bridge))
    Add-Sentinel 'S3 UX 角色卡 / 执行策略 / 自检清单 / 附件模板 / 交付门源码均以 UTF-8 可读' $ok '文档不可读：所有文档锚用例都会降级'
}

function Test-SentinelSatisfiable {
    $flow = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivered-sample-flow.md')
    $self = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivered-sample-selfcheck.md')
    $spec = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivered-sample-spec.md')
    if ([string]::IsNullOrWhiteSpace($flow) -or [string]::IsNullOrWhiteSpace($self) -or [string]::IsNullOrWhiteSpace($spec)) {
        Add-Sentinel 'S4 锚点可满足性' $false '样例交付文本夹具缺失'
        return
    }
    $go = Get-GateOrderAnchors -FlowText $flow -SelfText $self
    $dec = Get-DeclarationAnchors -FlowText $flow -SelfText $self
    $lock = Get-StructureLockAnchors -FlowText $flow -SelfText $self
    $trig = Get-TriggerScopeAnchors -FlowText $flow
    $sc = Get-SelfCheckAnchors $self
    $sp = Test-SpecDecisionSection $spec
    $fails = @()
    foreach ($k in @('planChoice', 'userDecision', 'ledgered', 'finalAfterDecision', 'noPremature')) { if (-not $go[$k]) { $fails += ('gate.' + $k) } }
    foreach ($k in @('structuralDecl', 'componentDecl', 'declaredWithRead', 'noDowngrade', 'exemptionWording', 'consistencyCheck')) { if (-not $dec[$k]) { $fails += ('decl.' + $k) } }
    foreach ($k in @('lock', 'regate', 'noSilentReuse')) { if (-not $lock[$k]) { $fails += ('lock.' + $k) } }
    if ($trig.signalCount -lt 5) { $fails += ('trig.signals=' + $trig.signalCount) }
    if (-not $trig.hasResponsive) { $fails += 'trig.responsive' }
    if (-not $trig.componentExempt) { $fails += 'trig.componentExempt' }
    if (-not $trig.newPageStructural) { $fails += 'trig.newPageStructural' }
    if (@($trig.mismatchWithLayout).Count -gt 0) { $fails += ('trig.mismatch=' + ($trig.mismatchWithLayout -join ',')) }
    foreach ($k in @('decisionTraceItem', 'consistencyItem', 'exemptionItem')) { if (-not $sc[$k]) { $fails += ('self.' + $k) } }
    if (-not $sp.mentionsLayoutDecision) { $fails += 'spec.decisionSection' }
    Add-Sentinel 'S4 锚点可满足性：按需求口径写出的样例交付文本使门序/声明/锁定/触发范围/自检/附件段全部锚点成立' ($fails.Count -eq 0) ("fails=" + ($fails -join ','))
}

function Test-SentinelCasesJson {
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $Script:CasesPath)
    if ($null -eq $obj) { Add-Sentinel 'S5 cases.json 可解析' $false 'JSON 解析失败'; return }
    $cases = @($obj.cases)
    $ids = @($cases | ForEach-Object { $_.id })
    $unique = ((@($ids | Sort-Object -Unique)).Count -eq $ids.Count)
    $suiteText = Read-Utf8Text $Script:SuitePath
    $dangling = @()
    foreach ($id in $ids) { if ($suiteText -notmatch [regex]::Escape($id)) { $dangling += $id } }
    $accs = @($cases | ForEach-Object { $_.acceptance } | Where-Object { $_ })
    $uncovered = @()
    foreach ($n in 1..5) { $ac = "AC-2.$n"; if ($accs -notcontains $ac) { $uncovered += $ac } }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $enumBad = @($cases | Where-Object {
            @('positive', 'negative', 'boundary', 'exception') -notcontains $_.type -or
            @('P0', 'P1', 'P2') -notcontains $_.priority -or
            @('active', 'deprecated') -notcontains $_.status
        })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and
        ($enumBad.Count -eq 0) -and ($obj.feature -eq 'ux-layout-decision-gate') -and ($cases.Count -ge 28)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-2.1–2.5 全覆盖 / 无孤立用例 / 枚举合法）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " enumBad=" + $enumBad.Count + " count=" + $cases.Count)
}

function Test-SentinelGateRunnable {
    $r = Get-GateFixtureResult 'structural-with-decision'
    if (-not $r.available) {
        Add-Sentinel 'S6 交付门夹具运行器可运行' $false ('门闭包/夹具运行不可用：' + [string]$r.error)
        return
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$r.error)) {
        Add-Sentinel 'S6 交付门夹具运行器可运行' $false ([string]$r.error)
        return
    }
    Add-Sentinel 'S6 交付门夹具运行器可运行：AST 提取 + 上下文注入后门对「结构级 + 用户决策入账」完备夹具返回 0 问题' (@($r.problems).Count -eq 0) ("problems=" + (@($r.problems) -join ' | '))
}

function Test-SentinelGateSensitivity {
    $bad = @()
    foreach ($v in @('g1-missing-section', 'g2-dead-link')) {
        $r = Get-GateFixtureResult $v
        if ($r.available -and @($r.problems).Count -eq 0) { $bad += $v }
        if (-not $r.available) { $bad += ($v + '(unavailable)') }
    }
    Add-Sentinel 'S7 交付门夹具运行器敏感性：既有 G1（附件缺段）与 G2（索引死链）两损坏夹具必须被判出问题' ($bad.Count -eq 0) ("missed=" + ($bad -join ','))
}

function Test-SentinelLedgerClassifier {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('ledger-cls-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $archive = Join-Path $dir 'archive'
    New-Item -ItemType Directory -Path $archive -Force | Out-Null
    $checks = @()
    try {
        $p = Join-Path $archive 'decisions.jsonl'
        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'decision-user') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $r1 = Invoke-LedgerClassification -LedgerPath $p
        $checks += @{ n = 'decision-user→有用户决策'; ok = ($r1.available -and $r1.hasUserDecision) }

        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'pm-policy' -EntryId 'D91') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $r2 = Invoke-LedgerClassification -LedgerPath $p
        $checks += @{ n = 'pm-policy→不算决策'; ok = ($r2.available -and (-not $r2.hasUserDecision) -and (-not $r2.hasTrigger)) }

        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'decision-agent' -EntryId 'D92') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $r3 = Invoke-LedgerClassification -LedgerPath $p
        $checks += @{ n = 'decision-agent→不算决策'; ok = ($r3.available -and (-not $r3.hasUserDecision)) }

        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'decision-single' -EntryId 'D93') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $r4 = Invoke-LedgerClassification -LedgerPath $p
        $checks += @{ n = 'decision-single→算决策'; ok = ($r4.available -and $r4.hasUserDecision) }

        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'trigger-component' -EntryId 'D94') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $r5 = Invoke-LedgerClassification -LedgerPath $p
        $checks += @{ n = 'trigger-component→scope=component'; ok = ($r5.available -and $r5.hasTrigger -and $r5.triggerScope -eq 'component' -and (-not $r5.hasUserDecision)) }

        Write-Utf8Text $p ''
        $r6 = Invoke-LedgerClassification -LedgerPath $p
        $checks += @{ n = '空账本→无决策无触发'; ok = ($r6.available -and (-not $r6.hasUserDecision) -and (-not $r6.hasTrigger)) }
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    $bad = @($checks | Where-Object { -not $_.ok } | ForEach-Object { $_.n })
    Add-Sentinel 'S8 账本分类器敏感性（门内真实分类器）：用户决策可识别 / PM 策略检查点与代理决策不算 / 单方案确认算 / 组件级 trigger 与结构级决策互不冒充 / 空账本判缺失' ($bad.Count -eq 0) ("bad=" + ($bad -join ','))
}

function Test-SentinelPaths {
    $root = Get-AdapterRepoRoot
    $ok = (Test-Path -LiteralPath $root) -and (Test-Path -LiteralPath (Join-Path $root 'rdd-ux\SKILL.md')) -and
        (Test-Path -LiteralPath (Join-Path $root 'rdd-engine\scripts\delivery-bridge.ps1'))
    Add-Sentinel 'S9 适配层仓库根与关键被测文件可定位' $ok ("root=" + $root)
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelDocs
    Test-SentinelSatisfiable
    Test-SentinelCasesJson
    Test-SentinelGateRunnable
    Test-SentinelGateSensitivity
    Test-SentinelLedgerClassifier
    Test-SentinelPaths
}

# ---------------------------------------------------------------------------
# 交付门夹具用例助手
# ---------------------------------------------------------------------------
function Test-GateFixtureExpectation {
    param([string]$TcId, [string]$TcName, [string]$Variant, [string]$Expectation, [bool]$RequireProbe)
    $probe = Get-GateProbe
    if ($RequireProbe -and -not $probe.available) {
        Skip-Tc $TcId $TcName '待 DEV 交付：交付门尚未实现排版决策核验（Get-GateProbe 未命中）'
        return
    }
    $r = Get-GateFixtureResult $Variant
    if (-not $r.available) {
        Skip-Tc $TcId $TcName ('交付门夹具运行器不可用：' + [string]$r.error)
        return
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$r.error)) {
        Assert-True $false $TcName ([string]$r.error)
        return
    }
    $n = @($r.problems).Count
    if ($Expectation -eq 'reject') {
        Assert-True ($n -gt 0) $TcName ("夹具=$Variant 期望被拒收、实际 problems=" + $n)
        if ($n -gt 0) { Write-Output ('        ' + (@($r.problems) -join ' | ')) }
    } else {
        Assert-True ($n -eq 0) $TcName ("夹具=$Variant 期望放行、实际 problems=" + $n + "：" + (@($r.problems) -join ' | '))
    }
}

# ---------------------------------------------------------------------------
# 用例
# ---------------------------------------------------------------------------
function Test-Tc001 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-001' '门序：布局方案 → 用户显式决策 → 入账 → 才可生成定稿产物' '待 DEV 交付：#2 未落地（门探针与判定/留痕锚点均未命中）'
        return
    }
    $b = Get-UxDocBundle
    $a = Get-GateOrderAnchors -FlowText (Get-UxFlowText) -SelfText $b.selfCheck
    foreach ($f in @('planChoice', 'userDecision', 'ledgered', 'finalAfterDecision', 'noPremature')) {
        Assert-True ([bool]$a[$f]) ('TC-001 门序锚 ' + $f) '角色卡/执行策略缺该门序要素'
    }
}

function Test-Tc002 {
    Test-GateFixtureExpectation 'TC-002' 'TC-002 结构级交付缺排版决策 → 交付完备门拒收（可模拟缺失）' 'structural-no-decision' 'reject' $true
}

function Test-Tc003 {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('ledger-tc3-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $archive = Join-Path $dir 'archive'
    New-Item -ItemType Directory -Path $archive -Force | Out-Null
    try {
        $p = Join-Path $archive 'decisions.jsonl'
        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'decision-user') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $u = Invoke-LedgerClassification -LedgerPath $p
        if (-not $u.available) {
            Skip-Tc 'TC-003' '排版决策条目在 decisions.jsonl 中可机械识别' ('待 DEV 交付：' + [string]$u.error)
            return
        }
        Assert-True ($u.exists -and $u.hasUserDecision) 'TC-003 排版决策条目在 decisions.jsonl 中可机械识别（门内真实分类器：kind=layout_decision + decider=user）'
        Assert-True ($u.decisionScope -eq 'structural') 'TC-003b 结构级排版决策的 scope 被正确解析为 structural' ("scope=" + $u.decisionScope)

        Write-Utf8Text $p (((New-LedgerEntryObject -Mode 'pm-policy' -EntryId 'D91') | ConvertTo-Json -Depth 8 -Compress) + "`r`n")
        $pm = Invoke-LedgerClassification -LedgerPath $p
        Assert-True ((-not $pm.hasUserDecision) -and (-not $pm.hasTrigger)) 'TC-003c 与 PM 检查点条目可区分（D1 风格「排版决策门的覆盖范围」既不算 trigger 也不算 decision）'

        Write-Utf8Text $p ''
        $e = Invoke-LedgerClassification -LedgerPath $p
        Assert-True (-not $e.hasUserDecision) 'TC-003d 空账本判无排版决策（缺决策以账本记录为准）'
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Test-Tc004 {
    Test-GateFixtureExpectation 'TC-004' 'TC-004 归档只有 PM 策略检查点（checkpoint 含「排版决策门范围」）时仍判缺失并拒收' 'pm-checkpoint-only' 'reject' $true
}

function Test-Tc005 {
    Test-GateFixtureExpectation 'TC-005' 'TC-005 附件口头声称已取得决策但账本无条目 → 拒收（以归档账本为准，不以口头声明为准）' 'verbal-claim-only' 'reject' $true
}

function Test-Tc006 {
    Test-GateFixtureExpectation 'TC-006' 'TC-006 结构级 + 用户排版决策入账 → 交付门放行（防一律拒收的假通过）' 'structural-with-decision' 'accept' $false
}

function Test-Tc007 {
    Test-GateFixtureExpectation 'TC-007' 'TC-007 decider≠user 的排版条目不计用户决策 → 拒收（显式决策须由用户做出）' 'agent-decider' 'reject' $true
}

function Test-Tc008 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-008' '自检清单含排版决策留痕检查项（结构级触发时）' '待 DEV 交付：自检清单未定位排版决策留痕检查项'
        return
    }
    $sc = Get-SelfCheckAnchors (Get-UxDocBundle).selfCheck
    Assert-True $sc.decisionTraceItem 'TC-008 交付前自检清单含排版决策留痕检查项（decisions.jsonl 可识别条目 + 定稿产物生成于决策之后）'
}

function Test-Tc009 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-009' '附件「设计决策记录」段承载排版决策' '待 DEV 交付：附件模板尚未承载排版决策口径'
        return
    }
    $sp = Test-SpecDecisionSection (Get-UxDocBundle).specTemplate
    Assert-True $sp.exists 'TC-009 附件模板「设计决策记录」段在盘'
    Assert-True $sp.mentionsLayoutDecision 'TC-009b 该段承载排版决策（排版/布局 + 方案/决策口径，结构级任务必填）'
}

function Test-Tc010 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-010' '触发判定声明随需求解读经用户确认' '待 DEV 交付：需求解读段未定位结构级/组件级触发判定声明'
        return
    }
    $b = Get-UxDocBundle
    $a = Get-DeclarationAnchors -FlowText (Get-UxFlowText) -SelfText $b.selfCheck
    Assert-True $a.structuralDecl 'TC-010 需求解读段声明「结构级」触发本门'
    Assert-True $a.componentDecl 'TC-010b 需求解读段包含组件级判定'
    Assert-True $a.declaredWithRead 'TC-010c 触发判定随需求解读一起呈现、经用户确认后开工'
    Assert-True $a.noDowngrade 'TC-010d 不得事后自行降级豁免（判定透明）'
}

function Test-Tc011 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-011' '判定与实际改动不一致可被检出（一致性复核）' '待 DEV 交付：未定位「声明/判定 vs 实际改动」一致性复核项'
        return
    }
    $b = Get-UxDocBundle
    $a = Get-DeclarationAnchors -FlowText (Get-UxFlowText) -SelfText $b.selfCheck
    $sc = Get-SelfCheckAnchors $b.selfCheck
    Assert-True ($a.consistencyCheck -or $sc.consistencyItem) 'TC-011 交付/自检含触发判定与实际改动的一致性复核（自述结构级而实改页面结构、或自降组件级而实改骨架均可被检出）'
}

function Test-Tc012 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-012' '不得事后自行降级豁免' '待 DEV 交付：未定位「不得事后自行降级」表述'
        return
    }
    $a = Get-DeclarationAnchors -FlowText (Get-UxFlowText) -SelfText (Get-UxDocBundle).selfCheck
    Assert-True $a.noDowngrade 'TC-012 不得事后自行把结构级降级为组件级以绕门（禁止事后自行降级豁免）'
}

function Test-Tc013 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-013' '结构锁定：已确认排版后视觉迭代不得改变区块划分/布局结构' '待 DEV 交付：未定位结构锁定表述'
        return
    }
    $b = Get-UxDocBundle
    $a = Get-StructureLockAnchors -FlowText (Get-UxFlowText) -SelfText $b.selfCheck
    Assert-True $a.iterHit 'TC-013 存在「视觉迭代」语境锚'
    Assert-True $a.lockHit 'TC-013b 区块划分/布局结构不得改变（结构锁定）'
}

function Test-Tc014 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-014' '需改变结构时重新过门并留痕（不静默沿用旧决策）' '待 DEV 交付：未定位重新过门/不静默沿用表述'
        return
    }
    $b = Get-UxDocBundle
    $a = Get-StructureLockAnchors -FlowText (Get-UxFlowText) -SelfText $b.selfCheck
    Assert-True $a.regate 'TC-014 确需改变排版结构时重新过门并留痕'
    Assert-True $a.noSilentReuse 'TC-014b 决策与后续迭代冲突时以重新过门为准，不静默沿用旧决策'
}

function Test-Tc015 {
    Test-GateFixtureExpectation 'TC-015b' 'TC-015b 组件级仅有附件声明，缺 layout_trigger → 拒收' 'component-no-trigger' 'reject' $true
    Test-GateFixtureExpectation 'TC-015' 'TC-015 组件级声明与 layout_trigger 一致，无 layout_decision → 放行' 'component-declared' 'accept' $false
}

function Test-Tc016 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-016' '组件级豁免声明口径「无排版结构变化」' '待 DEV 交付：未定位豁免声明口径'
        return
    }
    $a = Get-DeclarationAnchors -FlowText (Get-UxFlowText) -SelfText (Get-UxDocBundle).selfCheck
    $sc = Get-SelfCheckAnchors (Get-UxDocBundle).selfCheck
    Assert-True ($a.exemptionWording -or $sc.exemptionItem) 'TC-016 组件级任务交付中显式声明「无排版结构变化」即视为豁免声明'
}

function Test-Tc017 {
    if (-not (Test-FeatureDelivered)) {
        Skip-Tc 'TC-017' '触发范围 5 类结构性信号 + 与 #1 布局优先信号集逐项对应' '待 DEV 交付：角色卡/执行策略未落地 #2 触发范围'
        return
    }
    $trig = Get-TriggerScopeAnchors (Get-UxFlowText)
    Assert-True ($trig.signalCount -ge 5) 'TC-017 触发范围含 5 类结构性信号（新增页面 / 整页改版 / 页面骨架 / 区块划分 / 跨区块重排）' ("hits=" + ($trig.signals -join ','))
    Assert-True $trig.hasResponsive 'TC-017b 跨区块重排含响应式断点级排布变化'
    Assert-True $trig.componentExempt 'TC-017c 组件级微调豁免排版方案确认'
    Assert-True $trig.newPageStructural 'TC-017d 全新页面按结构级处理，必须走门'
    Assert-True (@($trig.mismatchWithLayout).Count -eq 0) 'TC-017e 触发范围与 #1「布局优先」信号集逐项对应（无收窄/另立分类）' ("mismatch=" + ($trig.mismatchWithLayout -join ','))
}

function Test-Tc018 {
    Test-GateFixtureExpectation 'TC-018' 'TC-018 单方案确认也视为显式决策（不强制多方案）→ 交付门放行' 'single-option' 'accept' $false
}

function Test-Tc019 {
    Test-GateFixtureExpectation 'TC-019' 'TC-019 全新页面按结构级处理，未取得排版决策 → 拒收' 'new-page-no-decision' 'reject' $true
}

function Test-Tc020 {
    Test-GateFixtureExpectation 'TC-020' 'TC-020 新增排版决策核验不得放松既有 G1：有决策但附件缺「设计决策记录」段 → 仍拒收' 'g1-missing-section' 'reject' $false
    Test-GateFixtureExpectation 'TC-020b' 'TC-020b 新增排版决策核验不得放松既有 G2：定稿索引条目死链 → 仍拒收' 'g2-dead-link' 'reject' $false
}

function Test-Tc021 {
    Test-GateFixtureExpectation 'TC-021' 'TC-021 附件缺「触发判定」声明行 → 拒收（声明面是用户可见的解读产物，账本条目不能替代；判定透明不可省）' 'no-declaration' 'reject' $true
}

function Test-Tc022 {
    Test-GateFixtureExpectation 'TC-022' 'TC-022 有触发判定声明但账本缺 layout_trigger → 拒收（判定须经用户确认后当轮入账）' 'trigger-missing' 'reject' $true
}

function Test-Tc023 {
    Test-GateFixtureExpectation 'TC-023' 'TC-023 声明 scope 与账本最新 layout_trigger 不一致（附件组件级 / 账本结构级）→ 拒收（事后自行降级的机械检出点）' 'scope-mismatch' 'reject' $true
}

function Test-Tc024 {
    Test-GateFixtureExpectation 'TC-024' 'TC-024 组件级声明缺固定短语「无排版结构变化」→ 拒收（组件级豁免的唯一口径）' 'component-no-phrase' 'reject' $true
}

function Test-Tc025 {
    Test-GateFixtureExpectation 'TC-025' 'TC-025 声明组件级却存在晚于触发判定的排版决策 → 拒收（声明与实际不符）' 'component-with-decision' 'reject' $true
}

function Test-Tc026 {
    Test-GateFixtureExpectation 'TC-026' 'TC-026 出现多条「触发判定」声明 → 拒收（全文只允许一条，避免两处各说各话）' 'multi-declaration' 'reject' $true
}

function Test-Tc027 {
    Test-GateFixtureExpectation 'TC-027' 'TC-027 定稿产物早于用户排版决策超过容差 → 拒收（门序「决策之后才生成定稿产物」的时序机械面）' 'stale-artifact' 'reject' $true
}

function Test-Tc028 {
    Test-GateFixtureExpectation 'TC-028' 'TC-028 无 UX 附件（空产物）→ 静默通过（门不泛化到无附件交付，向后兼容）' 'no-attachment' 'accept' $false
}

# ---------------------------------------------------------------------------
# 运行
# ---------------------------------------------------------------------------
Write-Output ("=== ux-layout-decision-gate QA 套件 mode={0} ===" -f $Script:Mode)
Invoke-Sentinels
Write-Output '--- 用例 ---'

if ($Script:Mode -eq 'baseline') {
    Test-Tc003
    Test-Tc006
    Test-Tc015
    Test-Tc018
    Test-Tc020
    Test-Tc028
}
else {
    Test-Tc001
    Test-Tc002
    Test-Tc003
    Test-Tc004
    Test-Tc005
    Test-Tc006
    Test-Tc007
    Test-Tc008
    Test-Tc009
    Test-Tc010
    Test-Tc011
    Test-Tc012
    Test-Tc013
    Test-Tc014
    Test-Tc015
    Test-Tc016
    Test-Tc017
    Test-Tc018
    Test-Tc019
    Test-Tc020
    Test-Tc021
    Test-Tc022
    Test-Tc023
    Test-Tc024
    Test-Tc025
    Test-Tc026
    Test-Tc027
    Test-Tc028
}

foreach ($f in @($Script:Fixtures)) { Remove-GateFixture $f }
Clear-AdapterWorkRoot

$failed = @($Script:Results | Where-Object { -not $_.ok })
$sentinelFailed = @($Script:Sentinel | Where-Object { -not $_.ok })
$total = $Script:Results.Count
$skipCount = $Script:Skipped.Count

Write-Output ''
if ($skipCount -gt 0) {
    Write-Output ('--- SKIP ({0}) ---' -f $skipCount)
    foreach ($s in $Script:Skipped) { Write-Output ('  ' + [string]$s.id + '  ' + [string]$s.name + '   [' + [string]$s.reason + ']') }
}
Write-Output ''
Write-Output ('SUMMARY total={0} failed={1} skipped={2} sentinel_failed={3}' -f $total, $failed.Count, $skipCount, $sentinelFailed.Count)
if ($failed.Count -gt 0) {
    Write-Output 'FAILED CASES:'
    foreach ($f in $failed) { Write-Output ('  - ' + $f.name) }
}

if ($failed.Count -gt 0 -or $sentinelFailed.Count -gt 0) { exit 1 }
exit 0
