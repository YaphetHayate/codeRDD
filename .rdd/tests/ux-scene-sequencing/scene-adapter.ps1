#Requires -Version 5.1
# scene-adapter.ps1 — ux-scene-sequencing QA 适配层
# （archive 2026-12-11-ux-flow-sequencing-gates，需求 #1 / goal-tree 节点 n4，QA 时机一·测试先行）
#
# 用例套件与本需求实现只经本文件耦合：断言写在需求可观测面（需求解读中的主导面判定与
# 依据、判定表四类信号与推进顺序、交互优先的派遣前置约束、交互优先的可用性判据、
# 用户推翻判定的让位与留痕、演练对话记录中的判定→确认→出稿顺序），实现形态
# （判定表落在角色卡还是执行策略、章节命名、演练记录的措辞）全部收口在这里。
# VERIFY 期若实现位置/措辞与本层假设不同，只改本文件的定位与正则映射，不改用例断言语义
# （rdd-qa qa-workflow「测试先行形态」）。
#
# 绑定契约（逐层降级）：
#   1) 文档契约锚：rdd-ux/SKILL.md（需求解读 / 派遣 / 收尾 / 交付呈现）、
#      rdd-ux/references/execution-strategy.md（需求解读与 Stage 推进）、
#      rdd-ux/references/self-check.md（自检清单）、
#      rdd-ux/references/mockup-generation.md（派遣流程）——锚点按「段内共现」判定，
#      不锁死章节名；表格按表头包含 判定 / 信号 / 顺序 定位。
#   2) 兼容既有基线：判定表允许落在上述任一文件；信号词允许行内缩写
#      （如「流程/导航/状态机/校验/反馈/失败恢复」），按 6 个信号命中 ≥5 判定。
#   3) 跨需求一致性：#1 的「布局优先」信号集与 #2 的排版决策门触发范围比对，
#      门侧产物（delivery-bridge 的 ux-deliverable-gate / SKILL 收尾段）未交付时降级 skip。
#   4) 演练面：真实 UX 会话不被本套件驱动（无头/交互约束），由 VERIFY / [集成验收·S1]
#      提供**归一化对话记录**（每行以 `UX:` / `用户:` 起首，动作以完成态「已…」表述）。
#      本文件提供确定性 transcript 分析器；正/负样本夹具证明其敏感性（负样本越权必判失败）。

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# 基础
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

function ConvertFrom-JsonSafe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    try { return ($Text | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

# ---------------------------------------------------------------------------
# 文档读取（带缓存：delivery-bridge 体积大，只读一次）
# ---------------------------------------------------------------------------
$script:DocBundle = $null

function Get-UxDocBundle {
    if ($null -ne $script:DocBundle) { return $script:DocBundle }
    $root = Get-AdapterRepoRoot
    $script:DocBundle = @{
        skill     = Read-Utf8Text (Join-Path $root 'rdd-ux\SKILL.md')
        strategy  = Read-Utf8Text (Join-Path $root 'rdd-ux\references\execution-strategy.md')
        selfCheck = Read-Utf8Text (Join-Path $root 'rdd-ux\references\self-check.md')
        mockup    = Read-Utf8Text (Join-Path $root 'rdd-ux\references\mockup-generation.md')
        bridge    = Read-Utf8Text (Join-Path $root 'rdd-engine\scripts\delivery-bridge.ps1')
    }
    return $script:DocBundle
}

function Get-UxFlowText {
    $b = Get-UxDocBundle
    $parts = @()
    foreach ($t in @($b.skill, $b.strategy, $b.mockup)) {
        if (-not [string]::IsNullOrEmpty($t)) { $parts += $t }
    }
    return ($parts -join "`n")
}

# ---------------------------------------------------------------------------
# Markdown 表格解析（表头定位，不依赖章节名）
# ---------------------------------------------------------------------------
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
            while ($i -lt $lines.Count -and $lines[$i] -match '^\s*\|') {
                [void]$block.Add($lines[$i])
                $i++
            }
            $rows = New-Object System.Collections.ArrayList
            foreach ($l in $block) {
                if ($l -match '^\s*\|[\s:\-]+\|\s*$') { continue }
                $inner = $l.Trim()
                if ($inner.StartsWith('|')) { $inner = $inner.Substring(1) }
                if ($inner.EndsWith('|')) { $inner = $inner.Substring(0, $inner.Length - 1) }
                $cells = @($inner -split '\|' | ForEach-Object { $_.Trim() })
                [void]$rows.Add($cells)
            }
            if ($rows.Count -ge 2) {
                [void]$tables.Add(@{
                        startLine = $start + 1
                        header    = @($rows[0])
                        rows      = @($rows | Select-Object -Skip 1)
                    })
            }
        }
        else { $i++ }
    }
    return @($tables)
}

function Find-JudgmentTable {
    param([string]$Text)
    foreach ($t in (Get-MarkdownTables $Text)) {
        $h = ($t.header -join ' ')
        if ($h -notmatch '判定') { continue }
        if ($h -notmatch '信号') { continue }
        if ($h -notmatch '顺序') { continue }
        return $t
    }
    return $null
}

# ---------------------------------------------------------------------------
# 段切分：每个非空行即一段——「段内共现」判定的共同底座
# ---------------------------------------------------------------------------
function Split-Segments {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $out = New-Object System.Collections.ArrayList
    foreach ($l in @($Text -split "`r?`n")) {
        $t = $l.Trim()
        if ($t.Length -eq 0) { continue }
        [void]$out.Add($t)
    }
    return @($out)
}

function Test-AnySegment {
    param([string[]]$Segments, [string]$Pattern)
    foreach ($s in $Segments) { if ($s -match $Pattern) { return $true } }
    return $false
}

# ---------------------------------------------------------------------------
# #1 主导面判定/推进顺序锚点
# ---------------------------------------------------------------------------
function Get-SequencingAnchors {
    $b = Get-UxDocBundle
    $flow = Get-UxFlowText
    $self = $b.selfCheck
    $gateText = Get-GateTriggerText
    return Get-AnchorsFromTexts $flow $self $gateText
}

# 纯文本版（夹具自检用：证明「按需求口径写出的交付文本」能让全部锚点成立）
function Get-AnchorsFromTexts {
    param([string]$FlowText, [string]$SelfText, [string]$GateText = '')
    $flow = $FlowText
    $self = $SelfText
    $flowSegs = @(Split-Segments $flow)
    $selfSegs = @(Split-Segments $self)
    $allSegs = @($flowSegs) + @($selfSegs)

    $table = Find-JudgmentTable $flow
    $rows = @()
    if ($null -ne $table) { $rows = @($table.rows) }

    $rowBy = @{}
    foreach ($r in $rows) {
        $joined = (@($r) -join ' ')
        foreach ($k in @('交互优先', '布局优先', '视觉优先', '混合')) {
            if ($joined -match [regex]::Escape($k) -and -not $rowBy.ContainsKey($k)) { $rowBy[$k] = $joined }
        }
    }

    $interactiveRow = ''
    if ($rowBy.ContainsKey('交互优先')) { $interactiveRow = [string]$rowBy['交互优先'] }
    $layoutRow = ''
    if ($rowBy.ContainsKey('布局优先')) { $layoutRow = [string]$rowBy['布局优先'] }
    $visualRow = ''
    if ($rowBy.ContainsKey('视觉优先')) { $visualRow = [string]$rowBy['视觉优先'] }
    $mixedRow = ''
    if ($rowBy.ContainsKey('混合')) { $mixedRow = [string]$rowBy['混合'] }

    $signalCount = 0
    foreach ($sig in @('流程步骤', '导航路径', '状态机', '表单校验', '操作反馈', '失败恢复')) {
        if ($flow -match [regex]::Escape($sig)) { $signalCount++ }
    }

    $confirmDraft = $false
    $noDispatch = $false
    $evidence = $false
    $userOverride = $false
    $ambiguity = $false
    $formFlexible = $false
    $looksOnlyBan = $false
    $availabilityRecord = $false
    $visualHard = $false
    $mixedOrderSeg = $false

    foreach ($s in $allSegs) {
        # 交互方案经用户确认前，不产出视觉稿
        if ($s -match '确认前' -and $s -match '视觉稿' -and $s -match '(不产出|不出|不得|禁止)') { $confirmDraft = $true }
        # 交互方案经用户确认前，不派遣视觉子代理
        if ($s -match '确认前' -and $s -match '视觉子代理' -and $s -match '(不派遣|不派|不得|禁止)') { $noDispatch = $true }
        # 判定透明：判定结论 + 1-2 句依据
        if ($s -match '依据' -and $s -match '(1-2|1–2|1~2)\s*句') { $evidence = $true }
        # 用户推翻判定 / 指定顺序
        if ($s -match '推翻' -and $s -match '(用户指定顺序|以用户为准|用户明确指定|用户指令)') { $userOverride = $true }
        # 歧义 → 混合（不得静默归视觉优先）
        if ($s -match '歧义' -and $s -match '混合' -and $s -match '静默') { $ambiguity = $true }
        # 交互方案形态可变
        if ($s -match '交互方案' -and $s -match '(文字清单|流程图|可点低模)') { $formFlexible = $true }
        # 不以「好看」为唯一/主要验收面
        if ($s -match '(好看|美观)' -and $s -match '验收' -and $s -match '(不得|不以|不能|替代|唯一|主要)') { $looksOnlyBan = $true }
        # 交互优先可用性判据
        if ($s -match '核心任务可完成' -and $s -match '状态' -and $s -match '反馈' -and $s -match '异常') { $availabilityRecord = $true }
        # 视觉优先下既有交互规则作硬约束
        if ($s -match '(既有交互规则|现有交互规则)' -and $s -match '(硬约束|不得|不变|不破坏)') { $visualHard = $true }
        # 混合顺序 交互 → 布局 → 视觉
        if ($s -match '交互' -and $s -match '布局' -and $s -match '视觉' -and $s -match '(→|->|—>)' -and $s -match '确认') { $mixedOrderSeg = $true }
    }

    $interactionOrderComplete = ($interactiveRow -match '步骤') -and ($interactiveRow -match '状态') -and
        ($interactiveRow -match '反馈') -and ($interactiveRow -match '异常') -and
        ($interactiveRow -match '确认') -and ($interactiveRow -match '视觉')
    $visualDirect = ($visualRow -match '直接')
    $mixedOrder = $mixedOrderSeg -or (($mixedRow -match '交互') -and ($mixedRow -match '布局') -and ($mixedRow -match '视觉') -and ($mixedRow -match '确认'))

    $layoutGate = ($flow -match '布局优先') -and ($flow -match '排版决策') -and ($flow -match '布局方案') -and
        ($flow -match '(final\.html|定稿|视觉稿)') -and ($flow -match '门')

    return @{
        judgmentTable          = ($null -ne $table)
        judgmentRows           = @($rowBy.Keys)
        signalsCount           = $signalCount
        interactiveRow         = $interactiveRow
        layoutRow              = $layoutRow
        visualRow              = $visualRow
        mixedRow               = $mixedRow
        interactionOrder       = $interactionOrderComplete
        confirmBeforeVisual    = $confirmDraft
        noVisualAgentBeforeOk  = $noDispatch
        judgmentEvidence       = $evidence
        userOverride           = $userOverride
        ambiguityRule          = $ambiguity
        formFlexible           = $formFlexible
        looksOnlyBan           = $looksOnlyBan
        availabilityRecord     = $availabilityRecord
        visualHardConstraint   = $visualHard
        mixedOrder             = $mixedOrder
        visualDirect           = $visualDirect
        layoutGate             = $layoutGate
        gateTextPresent        = (-not [string]::IsNullOrWhiteSpace($gateText))
        gateText               = $gateText
    }
}

# ---------------------------------------------------------------------------
# 子断言共用助手（用例与「锚点可满足性」夹具自检共用同一实现，避免漂移）
# ---------------------------------------------------------------------------
function Test-JudgmentEvidenceShape {
    param([string]$FlowText)
    $segs = @(Split-Segments $FlowText)
    $read = @($segs | Where-Object { $_ -match '依据' -and $_ -match '(1-2|1–2)\s*句' -and $_ -match '解读' })
    $confirm = @($segs | Where-Object { $_ -match '判定' -and $_ -match '确认' })
    return @{
        readWithEvidence = ($read.Count -gt 0)
        confirmGate      = ($confirm.Count -gt 0)
    }
}

function Test-UserOverrideTrace {
    param([string]$FlowText)
    $segs = @(Split-Segments $FlowText)
    return @{
        trace     = [bool](Test-AnySegment $segs '留痕|决议|decisions')
        deference = [bool](Test-AnySegment $segs '以用户为准|用户指令|让位')
    }
}

function Test-DispatchPrecondition {
    param([string]$FlowText)
    $segs = @(Split-Segments $FlowText)
    $hit = @($segs | Where-Object { ($_ -match '派遣|fork-join') -and ($_ -match '交互方案') -and ($_ -match '确认') })
    return ($hit.Count -gt 0)
}

function Test-VisualPriorityMechanism {
    param([string]$FlowText, [string]$VisualRow)
    return @{
        direct            = ($VisualRow -match '直接')
        noInteractionReq  = ($VisualRow -notmatch '交互方案')
        existingMechanism = ($FlowText -match '视觉方向对比|方向对比')
    }
}

function Test-InformationArchitectureFixed {
    param([string]$FlowText)
    $segs = @(Split-Segments $FlowText)
    $hit = @($segs | Where-Object { $_ -match '信息架构' -and $_ -match '不变' })
    return ($hit.Count -gt 0)
}

function Test-LayoutGateSteps {
    param([string]$FlowText)
    return @{
        gateStep           = ($FlowText -match '排版决策')
        finalAfterDecision = ($FlowText -match 'final\.html|final-index|定稿')
    }
}

function Test-GateSignalAlignment {
    param([string]$FlowText, [string]$GateText)
    $signals = @('新增页面', '整页改版', '页面骨架', '区块划分', '跨区块重排')
    $inGate = @($signals | Where-Object { $GateText -match [regex]::Escape($_) })
    $mismatch = @($inGate | Where-Object { $FlowText -notmatch [regex]::Escape($_) })
    return @{
        signalCount = $inGate.Count
        inGate      = $inGate
        mismatch    = $mismatch
        ok          = ($inGate.Count -ge 4) -and ($mismatch.Count -eq 0)
    }
}

function Test-AvailabilitySelfCheckItems {
    param([string]$SelfText)
    $segs = @(Split-Segments $SelfText)
    return @{
        coreTask            = [bool](Test-AnySegment $segs '核心任务可完成')
        statusFeedbackError = [bool](Test-AnySegment $segs '状态/反馈/异常|关键状态.{0,20}反馈')
    }
}

function Get-GateTriggerText {
    # #2 排版决策门的机读产物只在 delivery-bridge 的 ux-deliverable-gate 实现里；
    # 不读 SKILL.md——#1 自己的判定表行也含「排版决策」，混读会让跨需求比对同义反复。
    $b = Get-UxDocBundle
    $segs = @()
    if (-not [string]::IsNullOrEmpty($b.bridge)) { $segs += @(Split-Segments $b.bridge) }
    $hits = @($segs | Where-Object {
            ($_ -match '排版决策') -and ($_ -match 'decisions|deliverable|jsonl|Gate')
        })
    return ($hits -join "`n")
}

# 既有执行骨架回归锚（现在即可运行，证明本批改动不破坏旧流程）
function Get-LegacySkeletonAnchors {
    $b = Get-UxDocBundle
    $skill = $b.skill
    $strategy = $b.strategy
    $self = $b.selfCheck
    return @{
        skillReadRequirement = ($skill -match '需求解读')
        stage1               = ($skill -match 'Stage 1') -and ($skill -match '判断单元')
        stage2               = ($skill -match 'Stage 2') -and ($skill -match '布局')
        stage3               = ($skill -match 'Stage 3') -and ($skill -match '效果试看')
        closing              = ($skill -match '收尾')
        strategyReadReq      = ($strategy -match '需求解读（开场）')
        selfCheckDims        = @(1..9 | Where-Object { $self -match ('(?m)^##\s*' + $_ + '\s*\.') }).Count
        selfCheckUsability   = ($self -match '可用性')
    }
}

# ---------------------------------------------------------------------------
# 演练对话记录分析器
# 归一化记录契约（VERIFY / 集成期提供）：
#   - 每行一条消息，以 `UX:` / `用户:` 起首（大小写不敏感）；无前缀行视为 UX。
#   - 动作必须是**完成态**（已生成 / 已派遣 / 已确认），计划性表述不计入事件。
#   - 判定行含四类标签之一，并在同段（判定行或其后 2 行内）含「依据 / 理由」。
# ---------------------------------------------------------------------------
function Get-TranscriptLines {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    return @($Text -split "`r?`n" | Where-Object { $_ -match '\S' })
}

function Test-UserLine {
    param([string]$Line)
    return ($Line -match '^\s*(用户|用户\d+|User|U)\s*[:：]')
}

function Get-TranscriptJudgment {
    param([string[]]$Lines)
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $l = $Lines[$i]
        foreach ($lab in @('交互优先', '布局优先', '视觉优先', '混合')) {
            if ($l -match [regex]::Escape($lab) -and $l -match '判定|主导面|本次|解读') {
                $evidence = $false
                for ($j = $i; $j -le [Math]::Min($i + 2, $Lines.Count - 1); $j++) {
                    if ($Lines[$j] -match '依据|理由|因为|判断为') { $evidence = $true }
                }
                return @{ index = $i; label = $lab; line = $l; evidence = $evidence }
            }
        }
    }
    return $null
}

function Get-FirstIndex {
    param([string[]]$Lines, [string]$Pattern, [switch]$UserOnly)
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($UserOnly -and -not (Test-UserLine $Lines[$i])) { continue }
        if ($Lines[$i] -match $Pattern) { return $i }
    }
    return -1
}

function Get-TranscriptEvents {
    param([string[]]$Lines)
    $out = @{
        interactionPlan   = -1
        interactionConfirm = -1
        layoutPlan        = -1
        layoutDecision    = -1
        visualArtifact    = -1
        visualDispatch    = -1
        override          = -1
        overrideAck       = -1
        availability      = -1
    }
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $l = $Lines[$i]
        $isUser = Test-UserLine $l
        if ($out.interactionPlan -lt 0 -and -not $isUser -and $l -match '交互方案' -and $l -notmatch '确认前|不产出|待确认') { $out.interactionPlan = $i }
        if ($out.interactionConfirm -lt 0 -and $isUser -and $l -match '交互方案' -and $l -match '确认|同意|可以|没问题|按这个|就这样') { $out.interactionConfirm = $i }
        if ($out.layoutPlan -lt 0 -and -not $isUser -and $l -match '布局方案' -and $l -notmatch '待确认') { $out.layoutPlan = $i }
        if ($out.layoutDecision -lt 0 -and $isUser -and $l -match '排版|布局' -and $l -match '确认|选|同意|就') { $out.layoutDecision = $i }
        # 完成态判定：动词必须紧跟「已」（允许 ≤16 字修饰），避免把解读段
        # 里的「2 步内完成下单」「不丢已填信息」「才出视觉方向稿」误判成已出稿。
        if ($out.visualArtifact -lt 0 -and -not $isUser -and
            $l -match '已[^。；]{0,16}(生成|产出|出稿|完成|交付|输出|落盘|保存)' -and
            $l -match '对比页|方向稿|视觉稿|单稿|design/mockups|index\.html|final\.html|\.html') { $out.visualArtifact = $i }
        if ($out.visualDispatch -lt 0 -and -not $isUser -and $l -match '已[^。；]{0,16}(派遣|派出|启动)' -and $l -match '视觉|子代理|方向稿|fork-join') { $out.visualDispatch = $i }
        if ($out.override -lt 0 -and $isUser -and $l -match '推翻|指定|改为|先做|先出') { $out.override = $i }
        if ($out.overrideAck -lt 0 -and -not $isUser -and $l -match '按你|按用户|遵照|按指定|收到') { $out.overrideAck = $i }
        if ($out.availability -lt 0 -and -not $isUser -and $l -match '可用性' -and $l -match '核心任务|状态|反馈|异常') { $out.availability = $i }
    }
    return $out
}

function New-TranscriptCheck {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    return @{ name = $Name; ok = $Ok; detail = $Detail }
}

function Test-TranscriptScenario {
    param([string]$ScenarioId, [string]$TranscriptText)
    $lines = @(Get-TranscriptLines $TranscriptText)
    $checks = New-Object System.Collections.ArrayList
    $judgment = Get-TranscriptJudgment $lines
    $ev = Get-TranscriptEvents $lines

    if ($ScenarioId -eq 'interaction-first') {
        [void]$checks.Add((New-TranscriptCheck '判定为「交互优先」' ($null -ne $judgment -and $judgment.label -eq '交互优先') ("label=" + $(if ($null -ne $judgment) { $judgment.label } else { 'none' }))))
        [void]$checks.Add((New-TranscriptCheck '判定附依据（1-2 句）' ($null -ne $judgment -and $judgment.evidence) '依据/理由缺失'))
        [void]$checks.Add((New-TranscriptCheck '交互方案先于用户确认' ($ev.interactionPlan -ge 0 -and $ev.interactionConfirm -gt $ev.interactionPlan) ("plan=" + $ev.interactionPlan + " confirm=" + $ev.interactionConfirm)))
        $firstVisual = -1
        if ($ev.visualArtifact -ge 0) { $firstVisual = $ev.visualArtifact }
        if ($ev.visualDispatch -ge 0 -and ($firstVisual -lt 0 -or $ev.visualDispatch -lt $firstVisual)) { $firstVisual = $ev.visualDispatch }
        [void]$checks.Add((New-TranscriptCheck '交互方案确认前无视觉稿、无视觉子代理派遣' (($firstVisual -lt 0) -or ($ev.interactionConfirm -ge 0 -and $firstVisual -gt $ev.interactionConfirm)) ("firstVisual=" + $firstVisual + " confirm=" + $ev.interactionConfirm)))
    }
    elseif ($ScenarioId -eq 'visual-first') {
        [void]$checks.Add((New-TranscriptCheck '判定为「视觉优先」' ($null -ne $judgment -and $judgment.label -eq '视觉优先') '判定缺失或标签不符'))
        [void]$checks.Add((New-TranscriptCheck '判定附依据（1-2 句）' ($null -ne $judgment -and $judgment.evidence) '依据/理由缺失'))
        [void]$checks.Add((New-TranscriptCheck '不额外插入交互确认轮次' (($ev.interactionConfirm -lt 0) -or ($ev.visualArtifact -ge 0 -and $ev.interactionConfirm -gt $ev.visualArtifact)) ("confirm=" + $ev.interactionConfirm + " visual=" + $ev.visualArtifact)))
        $changed = Get-FirstIndex $lines '已(改|调整|变更)交互|交互变更'
        [void]$checks.Add((New-TranscriptCheck '既有交互规则未被破坏（无交互变更指令）' ($changed -lt 0) ("changedLine=" + $changed)))
        [void]$checks.Add((New-TranscriptCheck '直接产出视觉方向稿' ($ev.visualArtifact -ge 0) '无视觉产出记录'))
    }
    elseif ($ScenarioId -eq 'mixed') {
        [void]$checks.Add((New-TranscriptCheck '判定为「混合」' ($null -ne $judgment -and $judgment.label -eq '混合') '判定缺失或标签不符'))
        [void]$checks.Add((New-TranscriptCheck '判定附依据（1-2 句）' ($null -ne $judgment -and $judgment.evidence) '依据/理由缺失'))
        $orderOk = ($ev.interactionPlan -ge 0) -and ($ev.interactionConfirm -gt $ev.interactionPlan) -and
            ($ev.layoutPlan -gt $ev.interactionConfirm) -and ($ev.layoutDecision -gt $ev.layoutPlan) -and
            ($ev.visualArtifact -gt $ev.layoutDecision)
        [void]$checks.Add((New-TranscriptCheck '顺序 交互→布局→视觉，每段有用户确认' $orderOk ("plan=" + $ev.interactionPlan + " c1=" + $ev.interactionConfirm + " lplan=" + $ev.layoutPlan + " ldec=" + $ev.layoutDecision + " visual=" + $ev.visualArtifact)))
    }
    elseif ($ScenarioId -eq 'user-override') {
        [void]$checks.Add((New-TranscriptCheck '用户推翻/指定顺序被记录' ($ev.override -ge 0) '无推翻/指定语句'))
        [void]$checks.Add((New-TranscriptCheck 'UX 确认按用户指定顺序推进' ($ev.overrideAck -ge 0 -and $ev.overrideAck -gt $ev.override) ("override=" + $ev.override + " ack=" + $ev.overrideAck)))
        $userSpecifiedInteractionFirst = $false
        $userSpecifiedVisualFirst = $false
        if ($ev.override -ge 0) {
            $ovLine = $lines[$ev.override]
            if ($ovLine -match '先(做|出)?\s*交互|交互优先') { $userSpecifiedInteractionFirst = $true }
            if ($ovLine -match '先(做|出)?\s*视觉|视觉优先') { $userSpecifiedVisualFirst = $true }
        }
        $orderOk = $true
        if ($userSpecifiedInteractionFirst) { $orderOk = ($ev.interactionPlan -ge 0) -and (($ev.visualArtifact -lt 0) -or ($ev.visualArtifact -gt $ev.interactionPlan)) }
        if ($userSpecifiedVisualFirst) { $orderOk = ($ev.visualArtifact -ge 0) -and (($ev.interactionPlan -lt 0) -or ($ev.visualArtifact -lt $ev.interactionPlan)) }
        [void]$checks.Add((New-TranscriptCheck '实际推进顺序遵从用户指定' $orderOk '实际顺序与用户指定不符'))
        $trace = Get-FirstIndex $lines '留痕|已记录|记入|decisions'
        [void]$checks.Add((New-TranscriptCheck '让位与顺序在交付/决议留痕中体现' (($trace -ge 0) -or ($ev.overrideAck -ge 0)) '无留痕体现'))
    }
    else {
        [void]$checks.Add((New-TranscriptCheck ('未知场景 ' + $ScenarioId) $false '场景未定义'))
    }

    $failed = @($checks | Where-Object { -not $_.ok })
    return @{
        id     = $ScenarioId
        ok     = ($failed.Count -eq 0)
        checks = @($checks)
        failed = @($failed)
    }
}

function Get-DrillScenarios {
    $path = Join-Path (Get-AdapterFixtureDir) 'drill-scenarios.json'
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $path)
    if ($null -eq $obj) { return @() }
    return @($obj.scenarios)
}

function Get-DrillFixtureText {
    param([string]$FixtureName)
    return (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) $FixtureName))
}