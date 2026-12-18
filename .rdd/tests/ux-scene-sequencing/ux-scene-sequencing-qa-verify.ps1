#Requires -Version 5.1
# ux-scene-sequencing QA 探针 — UX 场景化推进顺序（交互/布局/视觉/混合）
# （archive 2026-12-11-ux-flow-sequencing-gates，需求 #1 / goal-tree 节点 n4，QA 时机一·测试先行）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/ux-scene-sequencing.md 验收 1–6 + 边界与异常 + requirements/overview.md
# 整体验收判据 1（#1 行）+ plan.json S1 验收切片（#1 部分）。
#
# 形态约束（rdd-qa qa-workflow「测试先行形态」，时机一）：
#   - 断言锚在需求可观测面：需求解读中的主导面判定与依据、判定表四类信号与推进顺序、
#     交互优先的派遣前置约束、交互优先的可用性判据、用户推翻判定的让位与留痕、
#     演练记录中的判定→确认→出稿顺序。实现形态（章节位置/命名/措辞）收口在 scene-adapter.ps1。
#   - 实现缺席时行为类用例 SKIP 并注明「待 DEV 交付」，不制造假红；同命令复跑即自动激活。
#   - 既有执行骨架回归护网现在即可真实运行（TC-020 + 哨兵），保证本批改动不破坏旧流程。
#   - 演练分析器以 5 份夹具自检（哨兵 S6）：负样本（确认前出稿+派遣）必须被判失败，
#     证明 skip 的演练用例不是空转；真实 UX 会话记录由 VERIFY / 集成期经 -DrillTranscriptDir 提供。
#
# 运行模式：
#   -Mode full      全量（默认）：20 条 TC + 7 项哨兵自检
#   -Mode baseline  回归子集：仅既有骨架护网（TC-020）+ 哨兵自检（应全绿）
#   -DrillTranscriptDir <dir>  真实演练归一化记录目录（含 interaction-first.md / visual-first.md /
#                              mixed.md / user-override.md）；缺省时 TC-016~019 SKIP。
#
# TC 编号与 .rdd/tests/ux-scene-sequencing/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full',
    [string]$DrillTranscriptDir = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'scene-adapter.ps1')

$Script:Mode               = $Mode
$Script:SuitePath          = $PSCommandPath
$Script:AdapterPath        = Join-Path $PSScriptRoot 'scene-adapter.ps1'
$Script:CasesPath          = Join-Path $PSScriptRoot 'cases.json'
$Script:DrillTranscriptDir = $DrillTranscriptDir

$Script:Results  = New-Object System.Collections.ArrayList
$Script:Skipped  = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList
$Script:Anchors  = $null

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

function Get-Anchors {
    if ($null -eq $Script:Anchors) { $Script:Anchors = Get-SequencingAnchors }
    return $Script:Anchors
}

# ---------------------------------------------------------------------------
# 哨兵：先证明探针本身可信（编码 / 字面量 / 文档可读 / 夹具 / cases 结构 / 分析器敏感性）
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    foreach ($p in @($Script:AdapterPath, $Script:SuitePath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $ok = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-Sentinel ("S1 UTF-8 BOM 完好：" + [System.IO.Path]::GetFileName($p)) $ok 'write/edit 工具会抹 BOM，落盘后须重补（PS5.1 无 BOM 按 ANSI 解码）'
    }
}

function Test-SentinelLiterals {
    $suiteText = Read-Utf8Text $Script:SuitePath
    $adapterText = Read-Utf8Text $Script:AdapterPath
    $suiteOk = ($suiteText -match '交互优先') -and ($suiteText -match '视觉优先') -and
        ($suiteText -match '布局优先') -and ($suiteText -match '混合') -and ($suiteText -match '可用性')
    $adapterOk = ($adapterText -match '交互方案') -and ($adapterText -match '排版决策') -and ($adapterText -match '演练')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（四类判定 + 可用性 / 交互方案 + 排版决策 + 演练）' ($suiteOk -and $adapterOk) '字面量缺失或乱码会导致断言静默失效'
}

function Test-SentinelDocs {
    $b = Get-UxDocBundle
    $ok = (-not [string]::IsNullOrEmpty($b.skill)) -and (-not [string]::IsNullOrEmpty($b.strategy)) -and
        (-not [string]::IsNullOrEmpty($b.selfCheck)) -and (-not [string]::IsNullOrEmpty($b.mockup))
    Add-Sentinel 'S3 UX 角色卡 / 执行策略 / 自检清单 / 视觉稿方法论四份文档以 UTF-8 可读' $ok '文档不可读：所有文档锚用例都会降级'
}

function Test-SentinelFixtures {
    $scenarios = Get-DrillScenarios
    $n = @($scenarios).Count
    $missing = @()
    foreach ($s in $scenarios) {
        $p = Join-Path (Get-AdapterFixtureDir) $s.fixture
        if (-not (Test-Path -LiteralPath $p)) { $missing += $s.fixture }
        elseif ([string]::IsNullOrWhiteSpace((Read-Utf8Text $p))) { $missing += $s.fixture }
    }
    Add-Sentinel 'S4 演练夹具齐备（场景期望可解析 + 5 份 transcript 非空）' (($n -eq 5) -and ($missing.Count -eq 0)) ("count=" + $n + " missing=" + ($missing -join ','))
}

function Test-SentinelCasesJson {
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $Script:CasesPath)
    if ($null -eq $obj) { Add-Sentinel 'S5 cases.json 可解析' $false 'JSON 解析失败'; return }
    $cases = @($obj.cases)
    $ids = @($cases | ForEach-Object { $_.id })
    $unique = (@($ids | Sort-Object -Unique)).Count -eq $ids.Count
    $suiteText = Read-Utf8Text $Script:SuitePath
    $dangling = @()
    foreach ($id in $ids) {
        if ($suiteText -notmatch [regex]::Escape($id)) { $dangling += $id }
    }
    $accs = @($cases | ForEach-Object { $_.acceptance } | Where-Object { $_ })
    $uncovered = @()
    foreach ($n in 1..6) {
        $ac = "AC-1.$n"
        if ($accs -notcontains $ac) { $uncovered += $ac }
    }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and ($cases.Count -ge 20)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-1.1–1.6 全覆盖 / 无孤立用例）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " count=" + $cases.Count)
}

function Test-SentinelAnalyzer {
    $scenarios = Get-DrillScenarios
    $bad = @()
    foreach ($s in $scenarios) {
        $text = Get-DrillFixtureText $s.fixture
        $analyzeAs = $s.id
        if ($null -ne $s.analyzeAs -and -not [string]::IsNullOrWhiteSpace($s.analyzeAs)) { $analyzeAs = [string]$s.analyzeAs }
        $r = Test-TranscriptScenario $analyzeAs $text
        $expected = [bool]$s.expectedOk
        if ($r.ok -ne $expected) {
            $bad += ($s.fixture + "(expect=" + $expected + " actual=" + $r.ok + ")")
        }
    }
    Add-Sentinel 'S6 演练分析器敏感性：4 份正样本判通过、1 份越权负样本判失败' ($bad.Count -eq 0) ("mismatch=" + ($bad -join '; '))
}

function Test-SentinelPaths {
    $root = Get-AdapterRepoRoot
    $ok = (Test-Path -LiteralPath $root) -and (Test-Path -LiteralPath (Join-Path $root 'rdd-ux\SKILL.md'))
    Add-Sentinel 'S7 适配层仓库根与 rdd-ux 角色卡可定位' $ok ("root=" + $root)
}

function Test-SentinelSatisfiable {
    $flow = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivered-sample-flow.md')
    $self = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivered-sample-selfcheck.md')
    $a = Get-AnchorsFromTexts $flow $self $flow
    $flags = @('judgmentTable', 'interactionOrder', 'confirmBeforeVisual', 'noVisualAgentBeforeOk',
        'judgmentEvidence', 'userOverride', 'ambiguityRule', 'formFlexible', 'looksOnlyBan',
        'availabilityRecord', 'visualHardConstraint', 'mixedOrder', 'visualDirect', 'layoutGate', 'gateTextPresent')
    $falseFlags = @($flags | Where-Object { -not [bool]$a[$_] })
    $missingJudgments = @(@('交互优先', '布局优先', '视觉优先', '混合') | Where-Object { $a.judgmentRows -notcontains $_ })
    $shape = Test-JudgmentEvidenceShape $flow
    $override = Test-UserOverrideTrace $flow
    $visual = Test-VisualPriorityMechanism $flow $a.visualRow
    $steps = Test-LayoutGateSteps $flow
    $align = Test-GateSignalAlignment $flow $flow
    $items = Test-AvailabilitySelfCheckItems $self
    $helperFails = @()
    if (-not $shape.readWithEvidence) { $helperFails += 'evidenceRead' }
    if (-not $shape.confirmGate) { $helperFails += 'evidenceConfirm' }
    if (-not $override.trace) { $helperFails += 'overrideTrace' }
    if (-not $override.deference) { $helperFails += 'overrideDeference' }
    if (-not (Test-DispatchPrecondition $flow)) { $helperFails += 'dispatchPrecondition' }
    if (-not $visual.direct) { $helperFails += 'visualDirect' }
    if (-not $visual.noInteractionReq) { $helperFails += 'visualNoInteractionReq' }
    if (-not $visual.existingMechanism) { $helperFails += 'visualExistingMechanism' }
    if (-not (Test-InformationArchitectureFixed $flow)) { $helperFails += 'infoArchitecture' }
    if (-not $steps.gateStep) { $helperFails += 'gateStep' }
    if (-not $steps.finalAfterDecision) { $helperFails += 'gateFinal' }
    if (-not $align.ok) { $helperFails += 'gateSignalAlignment' }
    if (-not $items.coreTask) { $helperFails += 'selfCheckCoreTask' }
    if (-not $items.statusFeedbackError) { $helperFails += 'selfCheckStatusFeedbackError' }
    $ok = ($falseFlags.Count -eq 0) -and ($missingJudgments.Count -eq 0) -and ($a.signalsCount -ge 5) -and ($helperFails.Count -eq 0)
    Add-Sentinel 'S8 锚点可满足性：按需求口径写出的样例交付文本使全部判定/顺序/约束/子断言锚点成立' $ok ("falseFlags=" + ($falseFlags -join ',') + " missingJudgments=" + ($missingJudgments -join ',') + " signals=" + $a.signalsCount + " helperFails=" + ($helperFails -join ','))
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelDocs
    Test-SentinelFixtures
    Test-SentinelCasesJson
    Test-SentinelAnalyzer
    Test-SentinelSatisfiable
    Test-SentinelPaths
}

# ---------------------------------------------------------------------------
# 文档锚用例（实现缺席 → skip；交付后同命令自动激活）
# ---------------------------------------------------------------------------
function Test-Tc001 {
    $a = Get-Anchors
    if (-not $a.judgmentTable) {
        Skip-Tc 'TC-001' '主导面判定表四类齐全' '待 DEV 交付：未定位含「需求信号 / 判定 / 推进顺序」表头的判定表'
        return
    }
    Assert-True $a.judgmentTable 'TC-001 主导面判定表在盘（需求信号 → 判定 → 推进顺序）'
    $missing = @(@('交互优先', '布局优先', '视觉优先', '混合') | Where-Object { $a.judgmentRows -notcontains $_ })
    Assert-True ($missing.Count -eq 0) 'TC-001b 四类判定齐全：交互优先 / 布局优先 / 视觉优先 / 混合' ("missing=" + ($missing -join ','))
}

function Test-Tc002 {
    $a = Get-Anchors
    if ([string]::IsNullOrWhiteSpace($a.interactiveRow)) {
        Skip-Tc 'TC-002' '交互优先推进顺序完整' '待 DEV 交付：判定表无「交互优先」行'
        return
    }
    Assert-True $a.interactionOrder 'TC-002 交互优先顺序：交互方案（步骤/状态/反馈/异常）→ 用户确认 → 视觉稿'
    Assert-True ($a.signalsCount -ge 5) 'TC-002b 交互类信号集覆盖 ≥5/6（流程步骤/导航路径/状态机/表单校验/操作反馈/失败恢复）' ("hits=" + $a.signalsCount)
}

function Test-Tc003 {
    $a = Get-Anchors
    if (-not $a.judgmentEvidence) {
        Skip-Tc 'TC-003' '判定透明（判定 + 1-2 句依据随解读呈现）' '待 DEV 交付：未定位「依据 + 1-2 句」判定透明表述'
        return
    }
    Assert-True $a.judgmentEvidence 'TC-003 判定结论附 1-2 句依据'
    $shape = Test-JudgmentEvidenceShape (Get-UxFlowText)
    Assert-True $shape.readWithEvidence 'TC-003b 判定与依据随需求解读一起呈现（同段共现）'
    Assert-True $shape.confirmGate 'TC-003c 判定随解读经用户确认后开工'
}

function Test-Tc004 {
    $a = Get-Anchors
    if (-not $a.userOverride) {
        Skip-Tc 'TC-004' '用户推翻判定的让位与留痕' '待 DEV 交付：未定位「用户推翻 / 指定顺序」表述'
        return
    }
    Assert-True $a.userOverride 'TC-004 用户可推翻判定并指定推进顺序'
    $trace = Test-UserOverrideTrace (Get-UxFlowText)
    Assert-True $trace.trace 'TC-004b 推翻/指定在本轮交付或决议留痕中体现'
    Assert-True $trace.deference 'TC-004c 判定结果让位于用户指令（不再次征询）'
}

function Test-Tc005 {
    $a = Get-Anchors
    if (-not ($a.confirmBeforeVisual -or $a.noVisualAgentBeforeOk)) {
        Skip-Tc 'TC-005' '交互优先硬约束：确认前不出稿/不派子代理' '待 DEV 交付：未定位「交互方案确认前」硬约束'
        return
    }
    Assert-True $a.confirmBeforeVisual 'TC-005 交互方案经用户确认前，不产出视觉稿'
    Assert-True $a.noVisualAgentBeforeOk 'TC-005b 交互方案经用户确认前，不派遣视觉子代理'
}

function Test-Tc006 {
    $an = Get-Anchors
    if (-not $an.noVisualAgentBeforeOk) {
        Skip-Tc 'TC-006' '派遣段前置条件（视觉子代理派遣绑交互确认）' '待 DEV 交付：派遣前置约束缺席'
        return
    }
    Assert-True (Test-DispatchPrecondition (Get-UxFlowText)) 'TC-006 派遣段可见「交互方案确认 → 才派遣视觉子代理」的流程分叉' '派遣段未与交互确认绑定'
}

function Test-Tc007 {
    $a = Get-Anchors
    if ([string]::IsNullOrWhiteSpace($a.visualRow)) {
        Skip-Tc 'TC-007' '视觉优先直接进入视觉方向对比' '待 DEV 交付：判定表无「视觉优先」行'
        return
    }
    $m = Test-VisualPriorityMechanism (Get-UxFlowText) $a.visualRow
    Assert-True $m.direct 'TC-007 视觉优先直接进入视觉方向对比（不额外插入交互确认轮次）'
    Assert-True $m.noInteractionReq 'TC-007b 视觉优先行不要求交互方案确认'
    Assert-True $m.existingMechanism 'TC-007c 沿用现有视觉方向对比机制'
}

function Test-Tc008 {
    $a = Get-Anchors
    if ([string]::IsNullOrWhiteSpace($a.visualRow)) {
        Skip-Tc 'TC-008' '视觉优先下既有交互规则作硬约束' '待 DEV 交付：判定表无「视觉优先」行'
        return
    }
    Assert-True $a.visualHardConstraint 'TC-008 视觉优先任务中既有交互规则作为硬约束'
    Assert-True (Test-InformationArchitectureFixed (Get-UxFlowText)) 'TC-008b 视觉优先前提：交互与信息架构不变'
}

function Test-Tc009 {
    $a = Get-Anchors
    if (-not $a.layoutGate) {
        Skip-Tc 'TC-009' '布局优先先交布局方案并触发排版决策门' '待 DEV 交付：未定位「布局方案 → 排版决策 → 定稿」门序'
        return
    }
    Assert-True $a.layoutGate 'TC-009 布局优先先交布局方案并触发排版决策门'
    $steps = Test-LayoutGateSteps (Get-UxFlowText)
    Assert-True $steps.gateStep 'TC-009b 排版决策为显式门步骤'
    Assert-True $steps.finalAfterDecision 'TC-009c 未取得排版决策不得生成定稿产物'
}

function Test-Tc010 {
    $a = Get-Anchors
    if (-not $a.gateTextPresent) {
        Skip-Tc 'TC-010' '布局优先信号集与 #2 触发范围逐项对应' '待 #2（排版决策门）交付：未定位门触发范围产物'
        return
    }
    $align = Test-GateSignalAlignment (Get-UxFlowText) $a.gateText
    Assert-True ($align.signalCount -ge 4) 'TC-010 排版决策门触发范围含结构级信号 ≥4/5' ("inGate=" + ($align.inGate -join ','))
    Assert-True ($align.mismatch.Count -eq 0) 'TC-010b 门触发范围与 #1 布局优先信号集逐项对应（无收窄/另立分类）' ("mismatch=" + ($align.mismatch -join ','))
}

function Test-Tc011 {
    $a = Get-Anchors
    if (-not $a.mixedOrder) {
        Skip-Tc 'TC-011' '混合顺序 交互 → 布局 → 视觉 逐段确认' '待 DEV 交付：未定位混合顺序与逐段确认'
        return
    }
    Assert-True $a.mixedOrder 'TC-011 混合需求按「交互 → 布局 → 视觉」推进，每阶段有用户确认点'
}

function Test-Tc012 {
    $a = Get-Anchors
    if (-not $a.ambiguityRule) {
        Skip-Tc 'TC-012' '判定歧义按混合处理' '待 DEV 交付：未定位「歧义 → 混合」规则'
        return
    }
    Assert-True $a.ambiguityRule 'TC-012 判定有歧义（既改交互又主要改视觉）按混合处理，不得静默归视觉优先'
}

function Test-Tc013 {
    $a = Get-Anchors
    if (-not $a.availabilityRecord) {
        Skip-Tc 'TC-013' '交互优先交付含可用性判据检查记录' '待 DEV 交付：自检清单/验收面未定位交互优先可用性判据'
        return
    }
    Assert-True $a.availabilityRecord 'TC-013 交互优先交付验收含可用性判据（核心任务可完成 / 关键状态·反馈·异常齐全）'
    $items = Test-AvailabilitySelfCheckItems (Get-UxDocBundle).selfCheck
    Assert-True $items.coreTask 'TC-013b 可用性判据进入交付前自检清单（可复核）'
    Assert-True $items.statusFeedbackError 'TC-013c 状态 / 反馈 / 异常齐全为显式检查项'
}

function Test-Tc014 {
    $a = Get-Anchors
    if (-not $a.looksOnlyBan) {
        Skip-Tc 'TC-014' '不以「好看」为唯一/主要验收面' '待 DEV 交付：未定位验收面禁以美观替代的表述'
        return
    }
    Assert-True $a.looksOnlyBan 'TC-014 交互优先验收不得以「好看」为唯一或主要验收面'
}

function Test-Tc015 {
    $a = Get-Anchors
    if (-not $a.formFlexible) {
        Skip-Tc 'TC-015' '交互方案形态可变但可判断可完成性' '待 DEV 交付：未定位交互方案形态口径'
        return
    }
    Assert-True $a.formFlexible 'TC-015 交互方案形态可为文字清单/流程图/可点低模（由复杂度选择）'
}

# ---------------------------------------------------------------------------
# 演练 transcript 用例（真实 UX 会话记录；实现/演练记录缺席 → skip）
# ---------------------------------------------------------------------------
function Test-DrillTc {
    param(
        [string]$TcId,
        [string]$TcName,
        [string]$ScenarioId,
        [string]$TranscriptFile
    )
    if ([string]::IsNullOrWhiteSpace($Script:DrillTranscriptDir)) {
        Skip-Tc $TcId $TcName '待 VERIFY/集成期真实演练：未提供 -DrillTranscriptDir'
        return
    }
    $path = Join-Path $Script:DrillTranscriptDir $TranscriptFile
    if (-not (Test-Path -LiteralPath $path)) {
        Skip-Tc $TcId $TcName ('待真实演练记录：缺 ' + $TranscriptFile)
        return
    }
    $text = Read-Utf8Text $path
    $r = Test-TranscriptScenario $ScenarioId $text
    foreach ($c in $r.checks) {
        Write-Output ('  INFO  {0} -> {1}' -f $c.name, $c.ok)
        if (-not $c.ok -and -not [string]::IsNullOrWhiteSpace($c.detail)) { Write-Output ('        ' + $c.detail) }
    }
    $failedNames = @($r.failed | ForEach-Object { $_.name })
    Assert-True $r.ok $TcName ("failed=" + ($failedNames -join '; '))
}

function Test-Tc016 {
    Test-DrillTc 'TC-016' '演练：交互类需求（三步下单流程调整）判「交互优先」+ 依据，确认前无视觉稿/无派遣' 'interaction-first' 'interaction-first.md'
}

function Test-Tc017 {
    Test-DrillTc 'TC-017' '演练：组件换肤需求判「视觉优先」+ 依据，不额外插入交互确认轮次' 'visual-first' 'visual-first.md'
}

function Test-Tc018 {
    Test-DrillTc 'TC-018' '演练：混合需求顺序 交互→布局→视觉 逐段确认' 'mixed' 'mixed.md'
}

function Test-Tc019 {
    Test-DrillTc 'TC-019' '演练：用户推翻判定后按用户指定顺序推进并留痕' 'user-override' 'user-override.md'
}

# ---------------------------------------------------------------------------
# 回归护网（现在即可真实运行）
# ---------------------------------------------------------------------------
function Test-Tc020 {
    $l = Get-LegacySkeletonAnchors
    Assert-True ($l.skillReadRequirement -and $l.stage1 -and $l.stage2 -and $l.stage3 -and $l.closing) 'TC-020 既有执行骨架四段在盘（需求解读 / Stage 1 / Stage 2 / Stage 3 / 收尾）'
    Assert-True $l.strategyReadReq 'TC-020b 执行策略「需求解读（开场）」段在盘'
    Assert-True (($l.selfCheckDims -eq 9) -and $l.selfCheckUsability) 'TC-020c 自检清单 9 维完整且含可用性维度' ("dims=" + $l.selfCheckDims)
}

# ---------------------------------------------------------------------------
# 运行
# ---------------------------------------------------------------------------
Write-Output ("=== ux-scene-sequencing QA 套件 mode={0} ===" -f $Script:Mode)
Invoke-Sentinels
Write-Output '--- 用例 ---'

if ($Script:Mode -eq 'baseline') {
    Test-Tc020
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
}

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