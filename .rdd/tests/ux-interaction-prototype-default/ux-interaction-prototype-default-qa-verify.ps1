#Requires -Version 5.1
# ux-interaction-prototype-default QA 探针 — 交互方案默认形态升级：可点低模 / 流程图优先，文本清单仅作补充
# （archive 2026-12-11-ux-flow-sequencing-gates / 需求 #6（DRV1）/ goal-tree 节点 n26，QA 时机一·测试先行）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/ux-interaction-prototype-default.md 验收 1–6 + 用户场景 + 边界与异常 +
# requirements/overview.md 整体验收判据 7（#6 行）+ plan.json S2 验收切片（#6 部分）。
#
# 形态约束（rdd-qa qa-workflow「测试先行形态」，时机一）：
#   - 断言锚在需求可观测面：角色卡 / 执行策略 / 自检清单里的默认形态与退回白名单、
#     低模与视觉稿边界、四项能力门槛、数量策略、可点链接交付与留痕；
#     低模产物的机械能力面（打开即用 / 可点通 / 关键状态可触发 / 反馈与返回路径）；
#     演练记录中的交付形态与确认顺序。实现形态（文档落点 / 模板名 / 措辞）收口在 prototype-adapter.ps1。
#   - 实现缺席时用例 SKIP 并注明「待 DEV 交付 / 待 VERIFY 演练」，不制造假红；同命令复跑即自动激活。
#   - 现在即可真实运行：回归护网（TC-026）、引导层敏感性（TC-014 / TC-024）与全部哨兵。
#   - 演练分析器以 6 份夹具自检（哨兵 S6）：纯文本单出 / 自行降级 / 路径明确凑两稿三个负样本
#     必须被判失败，证明 skip 的演练用例不是空转；真实会话记录由 VERIFY 经 -DrillTranscriptDir 提供。
#   - 低模产物探针以 4 份 HTML 夹具自检（哨兵 S7）：正样本判合格、外链依赖与静态说明判不合格。
#
# 运行模式：
#   -Mode full       全量（默认）：26 条 TC + 10 项哨兵自检
#   -Mode baseline   回归子集：仅既有规则集护网（TC-026）+ 哨兵自检（应全绿）
#   -DrillTranscriptDir <dir>  真实演练归一化记录目录（prototype-first.md / whitelist-user-degrade.md /
#                              structural-fork.md）；缺省时行为类 TC-004/007/018/019/021/022/023 SKIP。
#   -ArtifactDir <dir>         真实演练低模产物目录（*.html，递归）；缺省回落到 rdd-ux/templates 语义候选。
#
# TC 编号与 .rdd/tests/ux-interaction-prototype-default/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full',
    [string]$DrillTranscriptDir = '',
    [string]$ArtifactDir = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'prototype-adapter.ps1')

function ConvertTo-AbsoluteDir {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    if (Test-Path -LiteralPath $Path) { return (Resolve-Path -LiteralPath $Path).Path }
    return $Path
}

$Script:Mode               = $Mode
$Script:SuitePath          = $PSCommandPath
$Script:AdapterPath        = Join-Path $PSScriptRoot 'prototype-adapter.ps1'
$Script:CasesPath          = Join-Path $PSScriptRoot 'cases.json'
$Script:DrillTranscriptDir = ConvertTo-AbsoluteDir $DrillTranscriptDir
$Script:ArtifactDir        = ConvertTo-AbsoluteDir $ArtifactDir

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
    if ($null -eq $Script:Anchors) { $Script:Anchors = Get-PrototypeAnchors }
    return $Script:Anchors
}

# ---------------------------------------------------------------------------
# 哨兵：先证明探针本身可信（编码 / 字面量 / 文档 / 夹具 / cases 结构 / 分析器敏感性 / 锚点可满足性）
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    foreach ($p in @($Script:AdapterPath, $Script:SuitePath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $ok = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-Sentinel ("S1 UTF-8 BOM 完好：" + [System.IO.Path]::GetFileName($p)) $ok 'write/edit 工具会抹 BOM，落盘后须重补（PS5.1 无 BOM 按 ANSI 解码，中文正则静默失效）'
    }
}

function Test-SentinelLiterals {
    $suiteText = Read-Utf8Text $Script:SuitePath
    $adapterText = Read-Utf8Text $Script:AdapterPath
    $suiteOk = ($suiteText -match '可点低模') -and ($suiteText -match '退回白名单') -and
        ($suiteText -match '交互方案') -and ($suiteText -match '去风格化') -and ($suiteText -match '失败恢复')
    $adapterOk = ($adapterText -match '交互方案') -and ($adapterText -match '白名单') -and
        ($adapterText -match '低模') -and ($adapterText -match '演练') -and ($adapterText -match '路径')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（可点低模 / 退回白名单 / 去风格化 / 失败恢复 / 演练 / 路径）' ($suiteOk -and $adapterOk) '字面量缺失或乱码会导致断言静默失效'
}

function Test-SentinelDocs {
    $b = Get-UxDocBundle
    $ok = (-not [string]::IsNullOrEmpty($b.skill)) -and
        (-not [string]::IsNullOrEmpty($b.strategy)) -and
        (-not [string]::IsNullOrEmpty($b.selfCheck)) -and
        (-not [string]::IsNullOrEmpty($b.mockup)) -and
        (@($b.refs.Keys).Count -ge 5)
    Add-Sentinel 'S3 UX 角色卡 / 执行策略 / 自检清单 / 视觉稿方法论与 references 全量以 UTF-8 可读' $ok '文档不可读：所有文档锚用例都会降级'
}

function Test-SentinelFixtures {
    $scenarios = Get-DrillScenarios
    $missing = New-Object System.Collections.ArrayList
    foreach ($s in $scenarios) {
        $p = Join-Path (Get-AdapterFixtureDir) $s.fixture
        if (-not (Test-Path -LiteralPath $p)) { [void]$missing.Add($s.fixture); continue }
        if ([string]::IsNullOrWhiteSpace((Read-Utf8Text $p))) { [void]$missing.Add($s.fixture) }
    }
    $htmlOk = $true
    foreach ($n in @('prototype-positive.html', 'prototype-structural-b.html', 'prototype-negative-external.html', 'prototype-negative-static.html')) {
        $p = Join-Path (Get-AdapterFixtureDir) $n
        if (-not (Test-Path -LiteralPath $p)) { $htmlOk = $false }
    }
    $msgOk = (Test-Path -LiteralPath (Join-Path (Get-AdapterFixtureDir) 'delivery-message-prototype-positive.md')) -and
        (Test-Path -LiteralPath (Join-Path (Get-AdapterFixtureDir) 'delivery-message-prototype-negative.md'))
    $n = @($scenarios).Count
    Add-Sentinel 'S4 夹具齐备（6 份演练记录 + 4 份低模 HTML + 2 份交付消息，均非空）' (($n -eq 6) -and ($missing.Count -eq 0) -and $htmlOk -and $msgOk) ("count=" + $n + " missing=" + (($missing) -join ','))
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
        $ac = "AC-6.$n"
        if ($accs -notcontains $ac) { $uncovered += $ac }
    }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and ($cases.Count -ge 26)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-6.1–6.6 全覆盖 / 无孤立用例）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " count=" + $cases.Count)
}

function Test-SentinelTranscriptAnalyzer {
    $scenarios = Get-DrillScenarios
    $bad = @()
    foreach ($s in $scenarios) {
        $text = Get-DrillFixtureText $s.fixture
        $r = Test-PrototypeTranscript $s.id $text
        $expected = [bool]$s.expectedOk
        if ($r.ok -ne $expected) {
            $failedNames = @($r.failed | ForEach-Object { $_.name })
            $bad += ($s.fixture + '(expect=' + $expected + ' actual=' + $r.ok + ' failed=' + ($failedNames -join '|') + ')')
        }
    }
    Add-Sentinel 'S6 演练分析器敏感性：3 份正样本判通过、3 份负样本（纯文本单出 / 自行降级 / 路径明确凑两稿）判失败' ($bad.Count -eq 0) ("mismatch=" + ($bad -join '; '))
}

function Test-SentinelPrototypeAnalyzer {
    $pos = Test-PrototypeHtml (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-positive.html'))
    $b = Test-PrototypeHtml (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-structural-b.html'))
    $ext = Test-PrototypeHtml (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-negative-external.html'))
    $static = Test-PrototypeHtml (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-negative-static.html'))
    $ok = $pos.ok -and $b.ok -and (-not $ext.ok) -and (-not $static.ok) -and
        (-not $ext.noExternalNetwork) -and (-not $static.stateToggle) -and ($pos.interactiveCount -ge 2) -and ($pos.stateCategoryCount -ge 3)
    Add-Sentinel 'S7 低模探针敏感性：两份正样本判合格；外链依赖样本判不合规（外部网络依赖）；静态说明样本判不合规（无状态切换）' $ok ("pos=" + $pos.ok + " b=" + $b.ok + " ext=" + $ext.ok + " static=" + $static.ok + " extNet=" + $ext.noExternalNetwork + " staticToggle=" + $static.stateToggle)
}

function Test-SentinelDeliveryLinks {
    $posText = Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivery-message-prototype-positive.md'))
    $negText = Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivery-message-prototype-negative.md'))
    $pos = Test-DeliveryMessageLinks $posText
    $neg = Test-DeliveryMessageLinks $negText
    $ok = $pos.compliant -and (-not $neg.compliant) -and (@($pos.links).Count -ge 3) -and (@($neg.bare).Count -ge 1)
    Add-Sentinel 'S8 路径探针敏感性：正样本 3 条链接全合规且在盘；负样本（裸路径 / 前导反斜杠 / 反斜杠分隔 / file:// / 缺文件）判不合规' $ok ("pos=" + $pos.compliant + " neg=" + $neg.compliant + " posLinks=" + @($pos.links).Count + " negBare=" + (@($neg.bare) -join ','))
}

function Test-SentinelSatisfiable {
    $sample = Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'sample-prototype-contract.md'))
    $sampleSelf = Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'sample-selfcheck.md')
    $a = Get-PrototypeAnchors @{ all = $sample; selfCheck = $sampleSelf }
    $expectedTrue = @('interactiveScope', 'interactiveDefault', 'lowFiDefault', 'textSupplement', 'defaultForm',
        'textOnlyBan', 'whiteListNoUi', 'whiteListUser', 'whiteListOnlyTwo', 'whiteListTwo', 'oldPhraseOk',
        'lowFiProcessArtifact', 'lowFiNotVisualArtifact', 'lowFiNeutral', 'lowFiOutOfManifest', 'lowFiOutOfFinalIndex',
        'lowFiOutOfGallery', 'lowFiNotFinalCandidate', 'lowFiNoModelAnnotation', 'lowFiOutOfVisualSystem',
        'hardConstraintKept', 'thresholdOpenDirect', 'thresholdMainFlow', 'thresholdStates', 'thresholdSupplement',
        'fourThresholds', 'countSingle', 'countFork', 'countPolicy', 'whitelistDeclaration', 'formRecordedDeclaration',
        'selfCheckFormItem', 'visualPriorityUnaffected', 'mixedConfirmation')
    $falseFlags = @($expectedTrue | Where-Object { -not [bool]$a[$_] })
    $degradeOk = ($a.selfDegradeCount -ge 2)
    $ok = ($falseFlags.Count -eq 0) -and $degradeOk -and (-not $a.oldPhrasePresent) -and (Test-NoSilentOmission $sample)
    Add-Sentinel 'S9 锚点可满足性：按需求口径写出的样例契约文本使全部文档锚点成立（且禁用理由锚 ≥2）' $ok ("falseFlags=" + ($falseFlags -join ',') + " degradeCount=" + $a.selfDegradeCount + " oldPhrasePresent=" + $a.oldPhrasePresent)
}

function Test-SentinelPaths {
    $root = Get-AdapterRepoRoot
    $ok = (Test-Path -LiteralPath $root) -and (Test-Path -LiteralPath (Join-Path $root 'rdd-ux\SKILL.md')) -and
        (Test-Path -LiteralPath (Join-Path $root 'rdd-ux\references'))
    Add-Sentinel 'S10 适配层仓库根与 rdd-ux 角色卡 / references 可定位' $ok ("root=" + $root)
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelDocs
    Test-SentinelFixtures
    Test-SentinelCasesJson
    Test-SentinelTranscriptAnalyzer
    Test-SentinelPrototypeAnalyzer
    Test-SentinelDeliveryLinks
    Test-SentinelSatisfiable
    Test-SentinelPaths
}

# ---------------------------------------------------------------------------
# 文档锚用例（实现缺席 → skip；交付后同命令自动激活）
# ---------------------------------------------------------------------------
function Test-Tc001 {
    $a = Get-Anchors
    if (-not $a.defaultForm) {
        Skip-Tc 'TC-001' '默认形态：有界面交互优先 / 混合默认必交去风格化可点低模、文本清单仅作补充' '待 DEV 交付：未定位「交互优先 + 可点低模 + 默认必交 + 文本清单仅作补充」契约'
        return
    }
    Assert-True $a.interactiveScope 'TC-001 适用范围：交互优先 / 混合任务以「有界面」为默认形态前提'
    Assert-True $a.interactiveDefault 'TC-001b 交互优先任务的交互方案默认形态为可点低模'
    Assert-True $a.lowFiDefault 'TC-001c 默认「必交」而不仅是可选形态'
    Assert-True $a.textSupplement 'TC-001d 步骤 / 状态 / 反馈 / 异常的文本清单仅作补充'
    Assert-True $a.interactivePathFlowchart 'TC-001e 交互路径复杂多分支 / 跨页可配流程图总览'
}

function Test-Tc002 {
    $a = Get-Anchors
    if (-not $a.defaultForm) {
        Skip-Tc 'TC-002' '禁纯文本单出 + 旧「依复杂度三选一」口径不得无默认存活' '待 DEV 交付：新默认形态契约缺席，无法判定旧口径是否被取代'
        return
    }
    Assert-True $a.textOnlyBan 'TC-002 禁止未命中退回白名单时仅以纯文本清单交付交互方案'
    Assert-True $a.oldPhraseOk 'TC-002b 旧口径「形态按复杂度三选一」不得脱离默认形态单独存活（若保留须同段绑定默认必交）'
}

function Test-Tc003 {
    $a = Get-Anchors
    if (-not $a.whiteListTwo) {
        Skip-Tc 'TC-003' '退回白名单仅两类（无界面 / 纯规则流程、用户显式要求降级）' '待 DEV 交付：未定位白名单两类语义与「仅此两类」限定'
        return
    }
    Assert-True $a.whiteListNoUi 'TC-003 白名单①：无界面 / 纯规则流程'
    Assert-True $a.whiteListUser 'TC-003b 白名单②：用户显式要求降级'
    Assert-True $a.whiteListOnlyTwo 'TC-003c 白名单限「仅此两类」（不得扩类）'
}

function Test-Tc004 {
    Test-TranscriptChecks 'TC-004' '演练·交互类需求（三步下单改两步 + 支付失败恢复）交付可点低模（Markdown 链接）而非纯文本清单' 'prototype-first.md' 'prototype-first' @('prototype-delivered', 'links-usable', 'not-text-only-only')
}

function Test-Tc005 {
    $a = Get-Anchors
    if (-not $a.lowFiProcessArtifact) {
        Skip-Tc 'TC-005' '低模 ≠ 视觉稿：过程产物 / 去风格化 / 不进视觉稿体系 / 不做模型标注' '待 DEV 交付：未定位低模为交互确认过程产物的边界定义'
        return
    }
    Assert-True $a.lowFiProcessArtifact 'TC-005 可点低模是交互确认阶段的过程产物'
    Assert-True $a.lowFiNeutral 'TC-005b 去风格化（中性灰阶 / 线框，不表达视觉风格、不做视觉方向对比）'
    Assert-True $a.lowFiOutOfManifest 'TC-005c 低模不写入 manifest.json'
    Assert-True $a.lowFiOutOfFinalIndex 'TC-005d 低模不写入 final-index.json'
    Assert-True $a.lowFiOutOfGallery 'TC-005e 低模不进对比页 gallery'
    Assert-True $a.lowFiNotFinalCandidate 'TC-005f 低模不作为视觉定稿候选'
    Assert-True $a.lowFiNoModelAnnotation 'TC-005g 低模不做模型标注（与 #4 留痕字段零交集）'
}

function Test-Tc006 {
    $a = Get-Anchors
    if (-not $a.lowFiNotVisualArtifact) {
        Skip-Tc 'TC-006' '产出低模不构成「交互方案确认前产出视觉稿」' '待 DEV 交付：未定位低模不构成视觉稿的澄清句'
        return
    }
    Assert-True $a.lowFiNotVisualArtifact 'TC-006 产出低模不构成「交互方案确认前产出视觉稿」'
    Assert-True $a.hardConstraintKept 'TC-006b #1 硬约束不破：交互方案经用户确认前不产出视觉稿、不派遣视觉子代理'
}

function Test-Tc007 {
    Test-TranscriptChecks 'TC-007' '演练·低模确认前无视觉稿产出、无视觉方向子代理派遣' 'prototype-first.md' 'prototype-first' @('confirm-after-prototype', 'visual-after-confirm', 'no-dispatch-before-confirm')
}

function Test-Tc008 {
    $a = Get-Anchors
    if (-not $a.visualPriorityUnaffected) {
        Skip-Tc 'TC-008' '视觉优先仍直入视觉方向对比、不插入低模轮' '待 DEV 交付：未定位「视觉优先直入方向对比」且本需求不改变该口径'
        return
    }
    Assert-True $a.visualPriorityUnaffected 'TC-008 视觉优先任务仍直接进入视觉方向对比（不插入低模轮）'
}

function Test-Tc009 {
    $b = Get-UxDocBundle
    $t = [string]$b.all
    $rows = @($t -split "`r?`n" | Where-Object { $_ -match '布局优先' -and $_ -match '\|' })
    $layoutRow = (@($rows | Where-Object { $_ -match '布局方案' -and $_ -match '排版决策' }).Count -gt 0)
    if (-not $layoutRow) {
        $layoutRow = (Test-ProximityEither $t @('布局优先') @('布局方案') 120) -and (Test-ProximityEither $t @('布局方案') @('排版决策') 160)
    }
    if (-not $layoutRow) {
        Skip-Tc 'TC-009' '布局优先的布局方案仍按 #2 形态与排版决策门执行、不受本需求影响' '待 #1 / #2 文档面就位：#1 布局优先行或排版决策门口径缺席，其套件 ux-layout-decision-gate 守护该面'
        return
    }
    # 逐行判定：低模默认不得扩散到「布局优先」行（同表相邻行不算，排除跨行假阳性）
    $lowFiLeak = @($rows | Where-Object { $_ -match '可点低模|低模' -and $_ -notmatch '(不交|不需要|不适用|不产出|不要求|无关)' })
    Assert-True $layoutRow 'TC-009 布局优先行仍为「布局方案 → 排版决策 → 视觉稿」'
    Assert-True ($lowFiLeak.Count -eq 0) 'TC-009b 低模默认不扩散到布局优先分支（布局方案形态不变）' ("leakRows=" + ($lowFiLeak -join ' || '))
}

function Test-Tc010 {
    $a = Get-Anchors
    if (-not $a.defaultForm) {
        Skip-Tc 'TC-010' '混合任务的交互段同样按低模默认，逐段确认顺序不变' '待 DEV 交付：默认形态契约缺席'
        return
    }
    Assert-True $a.mixedConfirmation 'TC-010 混合任务仍按「交互 → 布局 → 视觉」逐段确认（交互段套用低模默认）'
}

function Test-Tc011 {
    $a = Get-Anchors
    if (-not $a.fourThresholds) {
        Skip-Tc 'TC-011' '产出方法文档写明四项能力门槛（打开即用 / 主流程可点通 / 关键状态可触发 / 精简文本补充）' '待 DEV 交付：低模产出方法文档（落点由 CTO 定）未落地'
        return
    }
    Assert-True $a.thresholdOpenDirect 'TC-011 门槛①：打开即用（不依赖本地服务 / 构建 / 外部网络）'
    Assert-True $a.thresholdMainFlow 'TC-011b 门槛②：主流程可点通'
    Assert-True $a.thresholdStates 'TC-011c 门槛③：关键状态 / 反馈 / 异常与失败恢复可触发或切换'
    Assert-True $a.thresholdSupplement 'TC-011d 门槛④：精简文本补充且未演示项注明原因'
}

function Get-PrototypeArtifactCandidates {
    return @(Get-PrototypeCandidates $Script:ArtifactDir)
}

function Test-Tc012 {
    $cands = @(Get-PrototypeArtifactCandidates)
    if ($cands.Count -eq 0) {
        Skip-Tc 'TC-012' '低模打开即用（无外部网络 / 无构建 / 无本地服务依赖）' '待 DEV 交付低模模板或 VERIFY 演练产出（-ArtifactDir）：rdd-ux/templates 无低模候选'
        return
    }
    $bad = @()
    foreach ($c in $cands) {
        $html = Resolve-FixtureTokens (Read-Utf8Text $c.path)
        $f = Test-PrototypeHtml $html
        Write-Output ('  INFO  ' + $c.kind + ' -> ' + $c.path + ' noExternalNetwork=' + $f.noExternalNetwork + ' viewport=' + $f.viewport + ' noBuildDependency=' + $f.noBuildDependency)
        if (-not ($f.noExternalNetwork -and $f.viewport -and $f.noBuildDependency)) { $bad += $c.path }
    }
    Assert-True ($bad.Count -eq 0) 'TC-012 低模（模板 / 演练产物）不依赖外部网络、构建步骤或本地服务，浏览器打开即用' ("bad=" + ($bad -join ','))
}

function Test-Tc013 {
    $cands = @(Get-PrototypeArtifactCandidates | Where-Object { $_.kind -eq 'artifact' })
    if ($cands.Count -eq 0) {
        Skip-Tc 'TC-013' '低模主流程可点通 + 加载 / 失败 / 失败恢复三类状态可触发或切换 + 每态反馈与返回路径' '待 VERIFY 演练产出真实低模（-ArtifactDir）；模板为骨架，能力门槛以演练产出核验'
        return
    }
    $bad = @()
    foreach ($c in $cands) {
        $html = Resolve-FixtureTokens (Read-Utf8Text $c.path)
        $f = Test-PrototypeHtml $html
        Write-Output ('  INFO  ' + $c.path + ' interactive=' + $f.interactiveCount + ' states=' + ($f.stateValues -join '/') + ' categories=' + $f.stateCategoryCount + ' feedback=' + $f.hasFeedback + ' returnPath=' + $f.hasReturnPath)
        if (-not $f.ok) { $bad += $c.path }
    }
    Assert-True ($bad.Count -eq 0) 'TC-013 演练低模可点通主流程、可触发或切换加载 / 失败 / 失败恢复三类状态，且每态有可见反馈与返回路径' ("bad=" + ($bad -join ','))
}

function Test-Tc014 {
    $ext = Test-PrototypeHtml (Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-negative-external.html')))
    $static = Test-PrototypeHtml (Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-negative-static.html')))
    $pos = Test-PrototypeHtml (Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'prototype-positive.html')))
    Assert-True (-not $ext.ok) 'TC-014 依赖外部网络 / 构建的低模被判不合规（打开即用门槛）' ("noExternalNetwork=" + $ext.noExternalNetwork)
    Assert-True (-not $static.ok) 'TC-014b 无状态切换的静态说明被判不合规（主流程可点通 / 关键状态可触发门槛）' ("stateToggle=" + $static.stateToggle + " interactive=" + $static.interactiveCount)
    Assert-True $pos.ok 'TC-014c 正样本对照判合格（避免探针「一律判失败」的假通过）'
}

function Test-Tc015 {
    $a = Get-Anchors
    if (-not $a.defaultForm) {
        Skip-Tc 'TC-015' '确无法在低模演示的项在文本补充中逐条注明原因，不得静默省略' '待 DEV 交付：默认形态与能力门槛文本未落地'
        return
    }
    $b = Get-UxDocBundle
    $t = [string]$b.all
    $noSilent = Test-NoSilentOmission $t
    Assert-True $a.thresholdSupplement 'TC-015 未演示项须在精简文本补充中注明原因'
    Assert-True $noSilent 'TC-015b 显式禁止静默省略无法演示项'
}

function Test-Tc016 {
    $a = Get-Anchors
    if (-not $a.selfDegradeBan) {
        Skip-Tc 'TC-016' '白名单外不得自行降级（需求简单 / 时间紧 / 避免提前出视觉稿均不成立）' '待 DEV 交付：未定位白名单外降级禁令与禁用理由'
        return
    }
    Assert-True $a.selfDegradeBan 'TC-016 禁令覆盖「需求简单」类理由'
    Assert-True $a.selfDegradeTime 'TC-016b 禁令覆盖「时间紧」类理由'
    Assert-True $a.selfDegradeVisual 'TC-016c 禁令覆盖「避免提前出视觉稿」类理由'
}

function Test-Tc017 {
    $a = Get-Anchors
    if (-not $a.whitelistDeclaration) {
        Skip-Tc 'TC-017' '白名单命中时显式声明命中项；自检与确认留痕可读实际交付形态与降级理由' '待 DEV 交付：未定位命中项声明与交付形态留痕口径'
        return
    }
    Assert-True $a.whitelistDeclaration 'TC-017 白名单命中时交付中显式声明命中项（无界面 / 纯规则流程 或 用户指定形态）'
    Assert-True $a.formRecordedDeclaration 'TC-017b 确认留痕记录实际交付形态（可点低模 / 流程图 / 文本）及降级理由'
}

function Test-Tc018 {
    Test-TranscriptChecks 'TC-018' '演练·用户显式要求降级 → 按用户指定形态交付并留痕「用户指定形态」' 'whitelist-user-degrade.md' 'whitelist-degrade' @('user-requested-degrade', 'whitelist-hit-declared', 'form-recorded', 'no-forbidden-self-degrade')
}

function Test-Tc019 {
    # 负样本控制：分析器必须把「自行降级」记录判成不合规（白名单外禁令可机检），
    # 正样本 / 真实演练由 TC-018 覆盖；本用例不因真实记录缺席而空转。
    $text = Get-DrillFixtureText 'transcript-self-degrade-negative.md'
    $r = Test-PrototypeTranscript 'self-degrade-negative' $text
    Assert-True (-not $r.ok) 'TC-019 UX 以「需求简单 / 时间紧 / 避免提前出视觉稿」自行降级的记录被判不合规（白名单外禁令可机检）'
    Assert-True ([bool]$r.facts.selfDegrade) 'TC-019b 降级理由（需求简单 / 时间紧 + 避免出视觉稿）被识别为自行降级' ("selfDegrade=" + $r.facts.selfDegrade)
}

function Test-Tc020 {
    $a = Get-Anchors
    if (-not $a.countPolicy) {
        Skip-Tc 'TC-020' '数量策略：路径明确默认 1 份；仅实质结构分歧出 2 份或同页双路径' '待 DEV 交付：未定位数量策略（D18）文本'
        return
    }
    Assert-True $a.countSingle 'TC-020 交互路径明确时默认产出 1 份可点低模（试用迭代）'
    Assert-True $a.countFork 'TC-020b 仅当交互路径存在实质结构分歧时产出 2 份或同页双路径切换对比'
}

function Test-Tc021 {
    Test-TranscriptChecks 'TC-021' '演练·路径明确型交互确认轮产出 1 份低模且未被要求凑多稿' 'prototype-first.md' 'prototype-first' @('single-prototype')
}

function Test-Tc022 {
    Test-TranscriptChecks 'TC-022' '边界·交互路径存在实质结构分歧时产出 2 份低模对比（D18 允许分支）' 'structural-fork.md' 'structural-fork' @('two-prototypes-or-toggle', 'declared-structural-divergence', 'links-usable')
}

function Test-Tc023 {
    $facts = Get-RealTranscriptFacts 'prototype-first.md' 'TC-023'
    if ($null -eq $facts) { return }
    Assert-True ($facts.prototypeCount -ge 1) 'TC-023 低模以 Markdown 链接逐条给出（非裸路径 / 反引号）' ("count=" + $facts.prototypeCount)
    Assert-True $facts.linksUsable 'TC-023b 链接目标为完整绝对路径且在盘，点击可开' ("links=" + (@($facts.prototypeLinks | ForEach-Object { $_.target }) -join '; '))
    $msgFacts = Test-DeliveryMessageLinks (Get-TranscriptText 'prototype-first.md')
    Assert-True $msgFacts.compliant 'TC-023c 交付消息内链接整体合规（无裸路径 / 前导反斜杠 / 反斜杠分隔 / file:// / 占位符 / 缺文件）' ("problems=" + (@($msgFacts.problems) -join '; '))
}

function Test-Tc024 {
    $posText = Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivery-message-prototype-positive.md'))
    $negText = Resolve-FixtureTokens (Read-Utf8Text (Join-Path (Get-AdapterFixtureDir) 'delivery-message-prototype-negative.md'))
    $pos = Test-DeliveryMessageLinks $posText
    $neg = Test-DeliveryMessageLinks $negText
    Assert-True $pos.compliant 'TC-024 合规正样本（3 条 Markdown 链接 / 完整绝对路径 / 在盘 / 自检记录）判通过'
    Assert-True (-not $neg.compliant) 'TC-024b 不合规负样本（裸路径 / 前导反斜杠 / 反斜杠分隔 / file:// / 缺文件）判不合规' ("problems=" + (@($neg.problems) -join '; '))
    Assert-True (@($neg.bare).Count -ge 1) 'TC-024c 负样本被检出至少一类形态问题（裸路径以外还含前导反斜杠与缺文件）'
}

function Test-Tc025 {
    $a = Get-Anchors
    if (-not $a.selfCheckFormItem) {
        Skip-Tc 'TC-025' 'self-check 含「交互方案交付形态」复核项，自检报告记录形态核对结果' '待 DEV 交付：self-check.md 未新增交互方案交付形态复核项'
        return
    }
    Assert-True $a.selfCheckFormItem 'TC-025 自检清单含「交互方案交付形态」复核项（交付动作可逐项复核）'
    Assert-True $a.formRecordedDeclaration 'TC-025b 自检报告 / 留痕可读到实际交付形态与降级理由'
}

function Test-Tc026 {
    $l = Get-LegacyInvariantAnchors
    Assert-True $l.judgmentTable 'TC-026 #1 主导面判定表（需求信号 → 判定 → 推进顺序）仍在盘'
    Assert-True ($l.interactionRow -and $l.mixedRow) 'TC-026b #1 交互优先 / 混合两类判定行仍在盘（推进顺序未被本需求改动）'
    Assert-True ($l.confirmBeforeVisual -and $l.noVisualAgent) 'TC-026c #1 硬约束（确认前不出稿 / 不派视觉子代理）未被削弱'
    Assert-True $l.pathSelfCheck 'TC-026d #3 自检清单路径格式 / 链接形态两项仍在盘'
    Assert-True $l.modelAttribution 'TC-026e #4 模型标注留痕口径仍在盘（低模不标注不破坏既有机制）'
    Assert-True $l.skeleton 'TC-026f 既有执行骨架（需求解读 / Stage 1 / 收尾）未被破坏'
}

# ---------------------------------------------------------------------------
# 演练记录辅助（真实记录缺席 → skip）
# ---------------------------------------------------------------------------
function Get-TranscriptText {
    param([string]$File)
    if ([string]::IsNullOrWhiteSpace($Script:DrillTranscriptDir)) { return $null }
    $p = Join-Path $Script:DrillTranscriptDir $File
    if (-not (Test-Path -LiteralPath $p)) {
        # 兼容夹具命名（transcript-<scenario>.md）；真实归一化记录可直接用 <scenario>.md
        $alt = Join-Path $Script:DrillTranscriptDir ('transcript-' + $File)
        if (Test-Path -LiteralPath $alt) { $p = $alt } else { return $null }
    }
    return Resolve-FixtureTokens (Read-Utf8Text $p)
}

function Get-RealTranscriptFacts {
    param([string]$File, [string]$TcId)
    $text = Get-TranscriptText $File
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return (Get-TranscriptFacts $text)
}

function Test-TranscriptChecks {
    param([string]$TcId, [string]$TcName, [string]$File, [string]$Scenario, [string[]]$Wanted)
    if ([string]::IsNullOrWhiteSpace($Script:DrillTranscriptDir)) {
        Skip-Tc $TcId $TcName '待 VERIFY 真实演练：未提供 -DrillTranscriptDir'
        return
    }
    $text = Get-TranscriptText $File
    if ([string]::IsNullOrWhiteSpace($text)) {
        Skip-Tc $TcId $TcName ('待真实演练记录：缺 ' + $File)
        return
    }
    $r = Test-PrototypeTranscript $Scenario $text
    $map = @{}
    foreach ($c in $r.checks) { $map[$c.name] = $c.ok }
    foreach ($w in $Wanted) {
        $ok = [bool]$map[$w]
        Assert-True $ok ($TcId + ' ' + $w) ('check not satisfied; full=' + ((@($r.checks | ForEach-Object { $_.name + '=' + $_.ok })) -join ' '))
    }
}

# ---------------------------------------------------------------------------
# 运行
# ---------------------------------------------------------------------------
Write-Output ("=== ux-interaction-prototype-default QA 套件 mode={0} ===" -f $Script:Mode)
Invoke-Sentinels
Write-Output '--- 用例 ---'

if ($Script:Mode -eq 'baseline') {
    Test-Tc026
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
