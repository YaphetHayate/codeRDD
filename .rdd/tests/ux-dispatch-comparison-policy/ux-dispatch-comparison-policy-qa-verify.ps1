#Requires -Version 5.1
# ux-dispatch-comparison-policy QA 探针 — 派遣对比口径（方向对比同模型 / 模型对比同方向 / 同批不混用）
# （archive 2026-12-11-ux-flow-sequencing-gates，需求 #5 / 节点 n23，design 阶段 · 测试先行）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/ux-dispatch-comparison-policy.md 验收标准 1–5 + 边界与异常
# + overview 整体验收判据 6（派遣对比口径：方向对比各稿 model 完全一致 / 模型对比简报逐字一致且跨模型 /
#   三处对比类型留痕一致 / 受限场景显式提示）。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面：两类对比口径成文、三模式下「方向对比整批同模型」、按需触发与失败处置链、
#     manifest 顶层可选对比类型留痕、对比页顶部横幅真实渲染出的类型与受控基准、交付消息与自检口径、
#     旧规则废止（负向锚）、模型策略机制不变。
#   - **不预设键名与取值词汇**：实现形态（字段键名 / 类型枚举 / 横幅 DOM 落点 / 徽标文案）全部收口在
#     dispatch-comparison-adapter.ps1；VERIFY 期若实现形态与探测不一致，只重绑适配层，断言语义不动。
#   - 行为类用例在实现缺席时按「待交付」skip 并记录（不制造假红）；同命令复跑即可在实现落地后自动激活
#     （-Mode full）。哨兵已证明探针自身可信（含守卫内定位机构与判定器的 mock 演练，见 S6/S7/S8）。
#   - 现在即可真实运行的静态护网（先行基线回归护网，不随实现缺席而 skip）：
#     旧 manifest 渲染零残留、manifest 顶层既有键不丢失、模型策略机制不变、派遣计数不变、
#     skill 对照共存声明仍在。
#
# 运行模式：
#   -Mode full      全量（默认）：22 条 TC + 哨兵自检
#   -Mode baseline  回归子集：仅 5 条静态护网 + 哨兵自检（应全绿）
#
# TC 编号与 .rdd/tests/ux-dispatch-comparison-policy/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'dispatch-comparison-adapter.ps1')

$Script:Mode = $Mode
$Script:SuitePath = $PSCommandPath
$Script:AdapterPath = Join-Path $PSScriptRoot 'dispatch-comparison-adapter.ps1'
$Script:HarnessPath = Join-Path $PSScriptRoot 'gallery-comparison-probe.mjs'
$Script:CasesPath = Join-Path $PSScriptRoot 'cases.json'

$Script:Results = New-Object System.Collections.ArrayList
$Script:Skipped = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList
$Script:TcCount = 0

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

function Find-CardById {
    param($Cards, [string]$Id)
    foreach ($c in @($Cards)) { if ([string]$c.id -eq $Id) { return $c } }
    return $null
}

function Get-MissingAnchors {
    # 把「本批用例为何仍 skip」摊成缺失锚点清单（skip 原因逐项列出缺失键，是自证取样点已生效的最便宜证据）
    param($Anchors, [string[]]$Names)
    $missing = @()
    foreach ($n in $Names) { if (-not $Anchors.$n) { $missing += $n } }
    return $missing
}

function Test-BannerHasAnyLabel {
    param([string]$Text)
    return ($Text -match '(方向对比|模型对比|混合批次|自定义批次)')
}

# ---------------------------------------------------------------------------
# 哨兵：先证明探针本身可信
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    foreach ($p in @($Script:AdapterPath, $Script:SuitePath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $ok = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-Sentinel ("S1 UTF-8 BOM 完好：" + [System.IO.Path]::GetFileName($p)) $ok 'write/edit 工具会抹 BOM，落盘后须重补（PS5.1 无 BOM 按 ANSI 解码，中文断言会静默失效）'
    }
}

function Test-SentinelLiterals {
    $suite = Read-Utf8Text $Script:SuitePath
    $adapter = Read-Utf8Text $Script:AdapterPath
    $ok = ($suite -match '方向对比') -and ($suite -match '模型对比') -and ($suite -match '同批不混用') -and
        ($adapter -match '方向对比') -and ($adapter -match '受控基准') -and ($adapter -match '同批混用')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（方向对比 / 模型对比 / 同批不混用 / 受控基准）' $ok '字面量缺失或乱码会导致断言静默失效'
}

function Test-SentinelHarness {
    $node = Find-NodeExe
    if (-not $node) { Add-Sentinel 'S3 对比页渲染探针可执行（node 桩 DOM）' $false 'node 不可用，渲染类断言将全部降级为 skip'; return }
    $legacy = Join-Path (Get-AdapterFixtureDir) 'legacy-manifest-no-comparison.json'
    $r = Invoke-ComparisonRender -ManifestPath $legacy
    $ok = ($r.ok) -and (@($r.cards).Count -ge 2) -and (@($r.elements).Count -ge 3) -and ($null -ne (Find-CardById -Cards $r.cards -Id 'a'))
    Add-Sentinel 'S3 渲染探针可执行：解析真实模板卡片 + 回传全部被渲染元素（当前模板无横幅也应渲染成功）' $ok ("ok=" + $r.ok + " cards=" + @($r.cards).Count + " elements=" + @($r.elements).Count + " err=" + $r.error)
}

function Test-SentinelFixtures {
    $fdir = Get-AdapterFixtureDir
    $names = @('manifest-topkeys-baseline.json', 'policy-mechanism-baseline.json', 'legacy-manifest-no-comparison.json')
    $missing = @()
    foreach ($n in $names) {
        $p = Join-Path $fdir $n
        if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -le 0) { $missing += $n }
    }
    Add-Sentinel 'S4 冻结基线夹具齐全且非空' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))

    $topKeys = @(Get-BaselineManifestTopKeys)
    $ok = (@($topKeys).Count -eq 3) -and ($topKeys -contains 'variants') -and ($topKeys -contains 'title') -and ($topKeys -contains 'hint')
    Add-Sentinel 'S4b manifest 顶层键基线正确（title / hint / variants 三键）' $ok ("keys=" + ($topKeys -join ','))

    $legacy = Get-LegacyManifestFixture
    $legacyExtra = @(Get-ExtraTopKeys -TopKeys @($legacy.PSObject.Properties.Name) -Baseline $topKeys)
    $legacyOk = ($null -ne $legacy) -and (@($legacy.variants).Count -eq 3) -and ($legacyExtra.Count -eq 0)
    Add-Sentinel 'S4c 旧 manifest 夹具确实不含对比类型字段（向后兼容用例的前置）' $legacyOk ('extra=' + ($legacyExtra -join ','))

    $pb = Get-PolicyBaseline
    Add-Sentinel 'S4d 模型策略机制基线夹具合法（4 个 mode + pinned 成对键）' (($null -ne $pb) -and (@($pb.modes).Count -eq 4) -and (@($pb.pinnedItemKeys).Count -eq 2)) '策略基线夹具解析失败或结构不符'
}

function Test-SentinelCasesJson {
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $Script:CasesPath)
    if ($null -eq $obj) { Add-Sentinel 'S5 cases.json 可解析' $false 'JSON 解析失败'; return }
    $cases = @($obj.cases)
    $ids = @($cases | ForEach-Object { $_.id })
    $unique = (@($ids | Sort-Object -Unique)).Count -eq $ids.Count
    $suiteText = Read-Utf8Text $Script:SuitePath
    $dangling = @()
    foreach ($id in $ids) { if ($suiteText -notmatch [regex]::Escape($id)) { $dangling += $id } }
    $accs = @($cases | ForEach-Object { $_.acceptance } | Where-Object { $_ })
    $uncovered = @()
    foreach ($n in 1..5) { $ac = "AC-5.$n"; if ($accs -notcontains $ac) { $uncovered += $ac } }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and ($cases.Count -ge 22)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-5.1–5.5 全覆盖 / 无孤立用例）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " count=" + $cases.Count)
}

function Test-SentinelJudge {
    # 判定器自检（守卫内「同批不混用」判定机构先被 mock 演练证明可用，避免实现落地后误判）
    $contract = @{ key = 'comparison'; typeTokens = @{ direction = 'direction'; model = 'model' } }
    $same = @{ variants = @(@{ id = 'a'; model = @{ provider = 'p'; model = 'm' } }, @{ id = 'b'; model = @{ provider = 'p'; model = 'm' } }); comparison = @{ type = 'direction'; baselineModel = 'p/m' } }
    $mixed = @{ variants = @(@{ id = 'a'; model = @{ provider = 'p'; model = 'm1' } }, @{ id = 'b'; model = @{ provider = 'q'; model = 'm2' } }); comparison = @{ type = 'direction'; baselineModel = 'p/m1' } }
    $multi = @{ variants = @(@{ id = 'a'; model = @{ provider = 'p'; model = 'm1' } }, @{ id = 'b'; model = @{ provider = 'q'; model = 'm2' } }); comparison = @{ type = 'model'; baselineDirection = 'B · 任务优先' } }
    $fake = @{ variants = @(@{ id = 'a'; model = @{ provider = 'p'; model = 'm1' } }, @{ id = 'b'; model = @{ provider = 'p'; model = 'm1' } }); comparison = @{ type = 'model'; baselineDirection = 'B' } }
    $nocomp = @{ variants = @(@{ id = 'a'; model = @{ provider = 'p'; model = 'm' } }, @{ id = 'b'; model = @{ provider = 'p'; model = 'm' } }) }

    $r1 = Get-BatchConsistency -Manifest $same -Contract $contract
    $r2 = Get-BatchConsistency -Manifest $mixed -Contract $contract
    $r3 = Get-BatchConsistency -Manifest $multi -Contract $contract
    $r4 = Get-BatchConsistency -Manifest $fake -Contract $contract
    $r5 = Get-BatchConsistency -Manifest $nocomp -Contract $contract

    $ok1 = ($r1.declaredType -eq 'direction') -and $r1.sameModel -and ($r1.violations.Count -eq 0)
    $ok2 = ($r2.declaredType -eq 'direction') -and $r2.mixed -and ($r2.violations.Count -ge 1)
    $ok3 = ($r3.declaredType -eq 'model') -and $r3.mixed -and ($r3.violations.Count -eq 0)
    $ok4 = ($r4.declaredType -eq 'model') -and $r4.sameModel -and ($r4.violations.Count -ge 1)
    $ok5 = (-not $r5.hasComparison) -and $r5.sameModel
    Add-Sentinel 'S6 同批不混用判定器自检（方向同模型 / 方向混模型违规 / 模型对比多模型 / 模型同模型违规 / 无字段）' ($ok1 -and $ok2 -and $ok3 -and $ok4 -and $ok5) ("same=$ok1 mixed=$ok2 multi=$ok3 fake=$ok4 nocomp=$ok5")
}

function Test-SentinelBannerLocator {
    # 横幅定位机构自检（三级降级：显式横幅元素 → 标题/提示行 → gallery 顶部）
    $samples = @{
        explicitBanner = @{ ok = $true; elements = @(@{ id = 'comparison-banner'; text = '方向对比 · 同模型 deepseek-official/deepseek-v4-pro' }, @{ id = 'gallery'; text = 'A 信息优先' }); galleryTopText = '' }
        titleOrHint = @{ ok = $true; elements = @(@{ id = 'gallery-hint'; text = '模型对比 · 同方向 B · 任务优先' }, @{ id = 'gallery'; text = 'A 信息优先' }); galleryTopText = '' }
        galleryTop = @{ ok = $true; elements = @(@{ id = 'gallery'; text = '卡片正文' }); galleryTopText = '本批：方向对比 · 共同模型 p/m' }
        noBanner = @{ ok = $true; elements = @(@{ id = 'gallery'; text = 'A 信息优先' }); galleryTopText = '选择最满意的方案后告知 UX' }
    }
    $r1 = Get-BannerText -Render $samples.explicitBanner
    $r2 = Get-BannerText -Render $samples.titleOrHint
    $r3 = Get-BannerText -Render $samples.galleryTop
    $r4 = Get-BannerText -Render $samples.noBanner
    $ok1 = $r1.found -and ($r1.sourceId -eq 'comparison-banner') -and ($r1.level -eq 'explicit')
    $ok2 = $r2.found -and ($r2.sourceId -eq 'gallery-hint') -and ($r2.level -eq 'title-or-hint')
    $ok3 = $r3.found -and ($r3.level -eq 'gallery-top')
    $ok4 = (-not $r4.found)
    Add-Sentinel 'S7 顶部横幅定位机构自检（显式横幅 / 标题提示 / gallery 顶部 / 无横幅）' ($ok1 -and $ok2 -and $ok3 -and $ok4) ("explicit=$ok1 titleOrHint=$ok2 galleryTop=$ok3 none=$ok4")
}

function Test-SentinelContractProbe {
    # 契约探测自检：新增顶层键识别（不依赖真实文档当前状态）
    $baseline = @('title', 'hint', 'variants')
    $k1 = @(Get-ExtraTopKeys -TopKeys @('title', 'hint', 'variants', 'comparison') -Baseline $baseline)
    $k2 = @(Get-ExtraTopKeys -TopKeys @('title', 'hint', 'variants') -Baseline $baseline)
    $k3 = @(Get-ExtraTopKeys -TopKeys @('title', 'hint', 'variants', 'comparison', 'note') -Baseline $baseline)
    $ok = ($k1.Count -eq 1) -and ($k1[0] -eq 'comparison') -and ($k2.Count -eq 0) -and ($k3.Count -eq 2)
    Add-Sentinel 'S8 契约探测自检：新增顶层键识别（无新增 / 单新增 / 多新增）' $ok ("k1=" + ($k1 -join ',') + " k2=" + ($k2 -join ',') + " k3=" + ($k3 -join ','))
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelHarness
    Test-SentinelFixtures
    Test-SentinelCasesJson
    Test-SentinelJudge
    Test-SentinelBannerLocator
    Test-SentinelContractProbe
}

# ---------------------------------------------------------------------------
# 静态护网（现在即可真实运行）
# ---------------------------------------------------------------------------
function Test-Tc001 {
    $legacyPath = Join-Path (Get-AdapterFixtureDir) 'legacy-manifest-no-comparison.json'
    $r = Invoke-ComparisonRender -ManifestPath $legacyPath
    if (-not $r.ok) { Assert-True $false 'TC-001 旧 manifest（无对比类型字段）渲染零残留' ('渲染失败：' + $r.error); return }
    $cards = @($r.cards)
    Assert-True ($cards.Count -eq 3) 'TC-001 旧 manifest 照常渲染全部卡片（无对比类型字段时行为不变）' ("cards=" + $cards.Count)
    $leak = @($cards | Where-Object { $_.hasRuntimeLeak })
    Assert-True ($leak.Count -eq 0) 'TC-001b 渲染不泄漏 null / undefined / [object Object]（缺对比类型字段不崩）' ("泄漏卡：" + (($leak | ForEach-Object { $_.id }) -join ','))
    $banner = Get-BannerText -Render $r
    Assert-True (-not $banner.found) 'TC-001c 旧 manifest 不渲染任何对比类型标识（完全向后兼容、零残留）' ("多出标识：" + $banner.text)
    Assert-True (($null -ne (Find-CardById -Cards $cards -Id 'a')) -and ($null -ne (Find-CardById -Cards $cards -Id 'a-control'))) 'TC-001d 旧 manifest 的对照卡照常渲染（对比口径实现不得破坏既有对照分组）' '对照卡缺失'
}

function Test-Tc002 {
    $topKeys = @(Get-ManifestDocTopKeys)
    $baseline = @(Get-BaselineManifestTopKeys)
    $lost = @()
    foreach ($k in $baseline) {
        $has = $false
        foreach ($t in $topKeys) { if ($t -ieq $k) { $has = $true; break } }
        if (-not $has) { $lost += $k }
    }
    Assert-True ($topKeys.Count -ge $baseline.Count) 'TC-002 manifest.json schema 顶层键集不缩小（新增对比类型字段不得替换或删除既有键）' ("顶层键=" + ($topKeys -join ',') + " 缺失=" + ($lost -join ','))
    $legacy = Get-LegacyManifestFixture
    Assert-True (($null -ne $legacy) -and (@($legacy.variants).Count -ge 2) -and ($null -ne $legacy.title) -and ($null -ne $legacy.hint)) 'TC-002b 旧 schema 形态（title / hint / variants）仍被文档承认且夹具可解析（旧消费方零感知）' '旧 schema 形态缺失'
}

function Test-Tc003 {
    $m = Get-MechanismAnchors
    Assert-True $m.modesOk 'TC-003 模型策略 mode 值域不变：uninitialized / inherit / random / pinned 仍在规则自述中' ("缺失 mode：" + (($m.modesDeclared | ForEach-Object { $_ }) -join ','))
    Assert-True $m.modeValueLegal 'TC-003b 当前策略 mode 取值合法（四态状态机框架未被对比口径改写）' 'mode 取值非法'
    Assert-True $m.policyKeysOk 'TC-003c 策略真相源文件（ux_subagent.json）基线键集不丢失' ("丢键：" + ($m.lostKeys -join ','))
    Assert-True ($m.pinnedIsArray -and $m.pinnedShapeOk) 'TC-003d pinned 清单仍为 { provider, model } 成对结构（分配依据未被对比口径替换）' 'pinned 形状不符'
    Assert-True $m.firstConsultOk 'TC-003e 首次征询机制仍在（mode=uninitialized → 征询用户后写入决策）' '未找到首次征询声明'
    Assert-True $m.pairChannelOk 'TC-003f 派遣通道未变：provider 与 model 必须成对传' '未找到「provider 与 model 必须成对」约束'
}

function Test-Tc004 {
    $m = Get-MechanismAnchors
    Assert-True $m.dispatchCount2to3 'TC-004 派遣计数不变：fork-join 仍一次性派发 2-3 路子代理（对比口径不得新增派遣面）' '未找到 2-3 路子代理派遣声明'
    Assert-True $m.comparisonExtraRoute 'TC-004b 对照模式额外 1 路声明不变（对比口径不得顺手改变派遣计数）' '未找到「额外派出 1 路对照稿」声明'
}

function Test-Tc005 {
    Assert-True (Get-ComparisonAnchorForControlPair) 'TC-005 方向对比下 skill 对照模式仍有效：对照稿与配对稿同模型声明仍在（不乱入模型变量）' '未找到对照稿同模型声明'
}

# ---------------------------------------------------------------------------
# AC-5.1 两类对比口径与「方向对比同模型」
# ---------------------------------------------------------------------------
function Test-Tc006 {
    $a = $Script:Anchors
    Assert-True $a.bothTermsDefined 'TC-006 两类对比口径成文：「方向对比」与「模型对比」在策略文档中均有定义' '未同时定义两类对比'
    Assert-True $a.directionLabelDefined 'TC-006b 方向对比 = 同模型多方向（标签语义就地定义）' '方向对比未声明同模型/多方向'
    Assert-True $a.modelLabelDefined 'TC-006c 模型对比 = 同方向多模型（标签语义就地定义）' '模型对比未声明同方向/多模型'
    Assert-True $a.controlledBaselineDefined 'TC-006d 两类对比各带受控基准语义（方向对比记共同模型 / 模型对比记共同方向）' '缺受控基准语义'
}

function Test-Tc007 {
    $a = $Script:Anchors
    Assert-True $a.modeSingleModelOk 'TC-007 方向对比整批同一模型：inherit / random / pinned 三模式各自分配口径成文（整批复用 1 个模型）' ("缺模式口径：" + ($a.modeMissing -join ','))
}

function Test-Tc008 {
    $a = $Script:Anchors
    Assert-True $a.policyJsonSingleModel 'TC-008 ux_subagent.json 规则自述改为「单批同模型」语义（random 不再按方向分散模型）' 'rules.random 未见单批同模型语义'
    Assert-True $a.obsoleteAllocationClear 'TC-008b 旧规则废止：有效策略定义（策略文档全文 + ux_subagent.json comment/rules）不再定义「按方向画像给同批不同方向分配不同模型」（负向锚，废止语境除外）' ("残留：" + (@($a.obsoleteHits) -join ' | '))
    # 证据维度（tip 20261216T094345Z-QA-902e：红先定性夹具/取证面缺口，不改断言）：
    # 负向锚必须证明「旧规则靠废止声明退场」而非「靠删除审计假绿」——history 是 append-only 审计，须仍在且结构完好。
    Assert-True $a.historyIntact ('TC-008c 决策审计未被删改：ux_subagent.json history 仍为结构完好的 append-only 留痕（' + $a.historyCount + ' 条，old 规则措辞只允许作为审计原文保留）') ('异常条目：' + (@($a.historyBadEntries) -join ','))
}

function Test-Tc009 {
    $a = $Script:Anchors
    Assert-True $a.defaultDirection 'TC-009 默认走方向对比：日常 Stage 1 / Stage 2 方案对比不额外确认即按方向对比派遣' '未声明默认方向对比'
    Assert-True $a.noExtraConfirmRound 'TC-009b 不增加派遣前确认轮次、不默认连跑两批（日常不因对比口径多问一轮）' '未声明不额外确认/不连跑'
}

# ---------------------------------------------------------------------------
# AC-5.2 按需模型对比同方向
# ---------------------------------------------------------------------------
function Test-Tc010 {
    $a = $Script:Anchors
    Assert-True $a.modelOnDemand 'TC-010 模型对比按需触发：仅当用户显式提出对比模型时触发，日常不触发' '未声明按需触发条件'
    Assert-True $a.commonDirectionFirst 'TC-010b 未指定共同方向时先明确单一方向（沿用已选定方向或向用户确认）再派遣' '未声明共同方向前置'
}

function Test-Tc011 {
    $a = $Script:Anchors
    Assert-True $a.sameBriefVerbatim 'TC-011 模型对比各路简报逐字一致（同一方向简报，仅输出路径不同）' '未声明简报逐字一致'
    Assert-True $a.crossModel 'TC-011b 模型对比跨模型派遣（random 跨 provider 优先 / pinned 多模型清单）' '未声明跨模型派遣'
}

function Test-Tc012 {
    $a = $Script:Anchors
    Assert-True $a.modelCompareNoSkillControl 'TC-012 模型对比批次不叠加 skill 对照（避免再引入 skill 变量造成二次混淆）并向用户说明' '未声明模型对比不叠加 skill 对照'
}

# ---------------------------------------------------------------------------
# AC-5.3 同批不混用与失败处置
# ---------------------------------------------------------------------------
function Test-Tc013 {
    $a = $Script:Anchors
    Assert-True $a.noMixInBatch 'TC-013 同批不混用硬约束成文：未经用户显式指定，同一批对比稿禁止同时变化方向与模型（单一变量）' '未声明同批不混用'
    Assert-True $a.failureRetrySameModel 'TC-013b 方向对比单路失败优先用同一模型重试' '未声明同模型重试'
    Assert-True $a.failureWholeBatchSwitch 'TC-013c 该模型不可用时整批切到另一单一模型重出（不得只换失败单路）' '未声明整批切换'
    Assert-True $a.failureNoSilentPartial 'TC-013d 不得静默仅替换失败单路造成同批混用' '未声明不得静默混用'
    Assert-True $a.failureDegradeLabeled 'TC-013e 降级混用须经用户同意并显式标注为降级批次' '未声明降级标注口径'
}

function Test-Tc014 {
    $a = $Script:Anchors
    Assert-True $a.userOverrideMixedLabeled 'TC-014 用户显式指定混用组合时尊重指令并如实标注为混合 / 自定义批次（不冒充纯方向或纯模型对比）' '未声明用户覆写的混合批次标注口径'
}

# ---------------------------------------------------------------------------
# AC-5.4 对比类型留痕与三处呈现一致
# ---------------------------------------------------------------------------
function Test-Tc015 {
    $c = Get-ComparisonContract
    if (-not $c.documented) {
        Skip-Tc 'TC-015' 'manifest 顶层可选对比类型字段（类型 + 受控基准）' 'manifest schema 未出现新增顶层字段——待交付（缺失：manifest 顶层对比类型键）'
        return
    }
    Assert-True $c.documented ('TC-015 manifest 顶层新增对比类型留痕字段（键「' + $c.key + '」，值形状 ' + $c.valueKind + '）') 'schema 示例未含该字段'
    Assert-True $c.optional 'TC-015b 对比类型字段为可选（旧 manifest 缺该字段完全向后兼容、零残留）' '未标注可选 / 向后兼容'
    Assert-True $c.baselineSemantics 'TC-015c 字段携带受控基准语义（方向对比记录共同模型 / 模型对比记录共同方向）' '未见受控基准语义'
}

function Test-Tc016 {
    $c = Get-ComparisonContract
    if (-not $c.documented) {
        Skip-Tc 'TC-016' '对比页顶部横幅：方向对比批显示类型 + 共同模型' '契约未交付（缺失：manifest 顶层对比类型键）'
        return
    }
    $fx = New-ComparisonManifestFile -Scenario 'direction'
    $r = Invoke-ComparisonRender -ManifestPath $fx
    if (-not $r.ok) { Assert-True $false 'TC-016 对比页顶部横幅（方向对比批）' ('渲染失败：' + $r.error); return }
    $banner = Get-BannerText -Render $r
    Assert-True $banner.found 'TC-016 对比页顶部渲染本批对比类型标识（方向对比批，一眼可辨在比方向）' ('未定位到对比类型标识；galleryTop="' + $r.galleryTopText + '"')
    Assert-True (Test-BannerHasAnyLabel $banner.text) 'TC-016b 横幅文案含对比类型词（方向对比 / 模型对比）' ('banner="' + $banner.text + '"')

    # 受控基准可见 + 与 manifest 字段同源（模板不得自造基准）
    $manifest = Read-JsonFileSafe $fx
    $declared = ''
    foreach ($p in $manifest.PSObject.Properties) { if ($p.Name -ieq $c.key) { $declared = ($p.Value | ConvertTo-Json -Depth 8 -Compress) } }
    $declModel = $null
    foreach ($mm in [regex]::Matches($declared, '[A-Za-z0-9_\-\.]+/[A-Za-z0-9_\-\.]+')) { $declModel = $mm.Value; break }
    if ([string]::IsNullOrEmpty($declModel)) {
        Skip-Tc 'TC-016c' '横幅展示受控基准（共同模型）且与 manifest 字段同源' '探测不到字段内的基准模型取值（形态非 provider/model-id）'
    }
    else {
        Assert-True ($banner.text -match [regex]::Escape($declModel)) 'TC-016c 横幅展示受控基准（共同模型）且取自 manifest 字段（不硬编码、不自造）' ('banner="' + $banner.text + '" 期望含 ' + $declModel)
    }

    # 数据驱动：换一批（不同基准值）横幅应随之变化，证明不是固定文案
    $fx2 = New-ComparisonManifestFile -Scenario 'model'
    $r2 = Invoke-ComparisonRender -ManifestPath $fx2
    $banner2 = Get-BannerText -Render $r2
    if ($r2.ok -and $banner2.found) {
        Assert-True ($banner2.text -ne $banner.text) 'TC-016d 横幅由 manifest 字段驱动（不同批次渲染出不同标识，非固定文案）' ('两批横幅相同："' + $banner.text + '"')
    }
    else {
        Skip-Tc 'TC-016d' '横幅由 manifest 字段驱动' '模型对比批夹具无法构造（类型取值词汇未推断）或未渲染横幅'
    }
}

function Test-Tc017 {
    $c = Get-ComparisonContract
    if (-not $c.documented) {
        Skip-Tc 'TC-017' '对比页顶部横幅：模型对比批显示类型 + 共同方向' '契约未交付（缺失：manifest 顶层对比类型键）'
        return
    }
    $mtok = $c.typeTokens.model
    if ([string]::IsNullOrEmpty($mtok)) {
        Skip-Tc 'TC-017' '对比页顶部横幅（模型对比批：类型 + 共同方向）' '未从文档推断出「模型对比」的类型取值词汇（适配层可重绑）'
        return
    }
    $fx = New-ComparisonManifestFile -Scenario 'model'
    $r = Invoke-ComparisonRender -ManifestPath $fx
    if (-not $r.ok) { Assert-True $false 'TC-017 对比页顶部横幅（模型对比批）' ('渲染失败：' + $r.error); return }
    $banner = Get-BannerText -Render $r
    Assert-True $banner.found 'TC-017 模型对比批也在顶部渲染对比类型标识' '未定位到对比类型标识'
    Assert-True ($banner.text -match '模型对比') 'TC-017b 横幅标明本批在比模型（模型对比），不冒充方向对比' ('banner="' + $banner.text + '"')
    Assert-True ($banner.text -match '任务优先|B ·|方向') 'TC-017c 横幅展示受控基准（共同方向）' ('banner="' + $banner.text + '"')
}

function Test-Tc018 {
    $c = Get-ComparisonContract
    if (-not $c.documented) {
        Skip-Tc 'TC-018' '三处同源一致：manifest 字段 / 对比页横幅 / 交付消息声明' '契约未交付（缺失：manifest 顶层对比类型键）'
        return
    }
    $a = $Script:Anchors
    $fx = New-ComparisonManifestFile -Scenario 'direction'
    $banner = Get-BannerText -Render (Invoke-ComparisonRender -ManifestPath $fx)
    Assert-True $banner.found 'TC-018 对比页横幅可见（三处一致的第 2 处）' '横幅未渲染'
    Assert-True (Test-WindowNear -Text $c.sectionText -Anchor $c.key -Pattern '(方向对比|模型对比|对比类型|受控基准)' -Window 500) 'TC-018b manifest.json 段声明本字段承载对比类型与受控基准（第 1 处）' 'manifest 段未声明字段语义'
    Assert-True $a.deliveryDeclaresType 'TC-018c 交付消息声明本批对比类型（第 3 处），与 manifest / 对比页同源' '交付面未声明对比类型'
}

function Test-Tc019 {
    $a = $Script:Anchors
    Assert-True $a.deliveryDeclaresType 'TC-019 交付消息显式声明本批对比类型' '交付面未声明对比类型'
    Assert-True $a.deliveryKeepsModelTable 'TC-019b 交付消息保留 #4 逐稿「稿 → 模型」对照（对比口径不替换模型对照）' '未找到「稿 → 模型」对照'
    Assert-True $a.deliveryThreeWayConsistent 'TC-019c 交付面声明三处同源一致（manifest / 对比页 / 交付消息）' '未声明三处一致口径'
}

# ---------------------------------------------------------------------------
# AC-5.5 边界降级与自检闭环
# ---------------------------------------------------------------------------
function Test-Tc020 {
    $a = $Script:Anchors
    Assert-True $a.inheritCannotModelCompare 'TC-020 inherit 模式无法做多模型对比：显式提示并引导（临时指定模型 / 调整策略）' '未声明 inherit 边界'
    Assert-True $a.modelShortageExplicit 'TC-020b 可用不同模型不足 2 个（pinned 仅 1 个 / 目录受限）时显式说明并引导可选路径' '未声明模型不足边界'
    Assert-True $a.noFakeModelCompare 'TC-020c 禁止用同模型冒充模型对比（不以假对比误导用户）' '未声明禁止冒充'
}

function Test-Tc021 {
    $a = $Script:Anchors
    Assert-True $a.selfCheckItem 'TC-021 交付前自检清单含对比口径核验项' 'self-check.md 未见对比口径检查项'
    Assert-True $a.selfCheckConsistency 'TC-021b 自检项要求核对本批对比类型与各稿实际模型/方向一致、确认无静默混用' '自检项未含一致性核验语义'
}

function Test-Tc022 {
    $a = $Script:Anchors
    Assert-True $a.exemptionSingleAndIteration 'TC-022 豁免边界成文：单稿与迭代轮不属于多方案对比批次，不强制标注对比类型' '未声明适用批次豁免'
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
Write-Output ("== ux-dispatch-comparison-policy QA suite   mode=" + $Mode + "  ==")
Invoke-Sentinels

$Script:Anchors = Get-PolicyAnchors
$policyGateNames = @('bothTermsDefined', 'directionLabelDefined', 'modelLabelDefined')
$policyMissing = Get-MissingAnchors -Anchors $Script:Anchors -Names $policyGateNames

$plan = @(
    @{ id = 'TC-001'; fn = 'Test-Tc001'; baseline = $true },
    @{ id = 'TC-002'; fn = 'Test-Tc002'; baseline = $true },
    @{ id = 'TC-003'; fn = 'Test-Tc003'; baseline = $true },
    @{ id = 'TC-004'; fn = 'Test-Tc004'; baseline = $true },
    @{ id = 'TC-005'; fn = 'Test-Tc005'; baseline = $true },
    @{ id = 'TC-006'; fn = 'Test-Tc006'; baseline = $false },
    @{ id = 'TC-007'; fn = 'Test-Tc007'; baseline = $false },
    @{ id = 'TC-008'; fn = 'Test-Tc008'; baseline = $false },
    @{ id = 'TC-009'; fn = 'Test-Tc009'; baseline = $false },
    @{ id = 'TC-010'; fn = 'Test-Tc010'; baseline = $false },
    @{ id = 'TC-011'; fn = 'Test-Tc011'; baseline = $false },
    @{ id = 'TC-012'; fn = 'Test-Tc012'; baseline = $false },
    @{ id = 'TC-013'; fn = 'Test-Tc013'; baseline = $false },
    @{ id = 'TC-014'; fn = 'Test-Tc014'; baseline = $false },
    @{ id = 'TC-015'; fn = 'Test-Tc015'; baseline = $false },
    @{ id = 'TC-016'; fn = 'Test-Tc016'; baseline = $false },
    @{ id = 'TC-017'; fn = 'Test-Tc017'; baseline = $false },
    @{ id = 'TC-018'; fn = 'Test-Tc018'; baseline = $false },
    @{ id = 'TC-019'; fn = 'Test-Tc019'; baseline = $false },
    @{ id = 'TC-020'; fn = 'Test-Tc020'; baseline = $false },
    @{ id = 'TC-021'; fn = 'Test-Tc021'; baseline = $false },
    @{ id = 'TC-022'; fn = 'Test-Tc022'; baseline = $false }
)

foreach ($p in $plan) {
    if ($Mode -eq 'baseline' -and -not $p.baseline) { continue }
    $Script:TcCount++
    if (-not $p.baseline -and -not $Script:Anchors.delivered) {
        Skip-Tc $p.id ($p.id + ' 对比口径行为面') ('本需求策略面未交付（缺失锚点：' + ($policyMissing -join ' / ') + '）——待交付')
        continue
    }
    & $p.fn
}

$pass = @($Script:Results | Where-Object { $_.ok }).Count
$fail = @($Script:Results | Where-Object { -not $_.ok }).Count
$skip = @($Script:Skipped).Count
$sentFail = @($Script:Sentinel | Where-Object { -not $_.ok }).Count

Write-Output ''
Write-Output ("RESULT assert pass=" + $pass + " fail=" + $fail + " skip=" + $skip + " tc=" + $Script:TcCount + " sentinel_fail=" + $sentFail)
if ($skip -gt 0) {
    Write-Output 'SKIP LIST:'
    foreach ($s in $Script:Skipped) { Write-Output ("  " + $s.id + "  [" + $s.reason + "]") }
}
if ($fail -gt 0) {
    Write-Output 'FAIL LIST:'
    foreach ($r in $Script:Results) { if (-not $r.ok) { Write-Output ("  " + $r.name) } }
}

if ($fail -gt 0 -or $sentFail -gt 0) { exit 1 }
exit 0
