#Requires -Version 5.1
# ux-mockup-model-attribution QA 探针 — 视觉稿模型标注（每稿记录并展示产出模型）
# （archive 2026-12-11-ux-flow-sequencing-gates，需求 #4「视觉稿模型标注」/ 节点 n13）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/ux-mockup-model-attribution.md 验收标准 1–5 + 边界与异常
# + overview 整体验收判据 3（多模型批次：对比页模型徽标 / 会话「稿 → 模型」对照 / manifest·final-index 可追溯）。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面：manifest variants / final-index mockups 的模型留痕、对比页模板真实渲染出的
#     卡片徽标、交付消息「稿 → 模型」契约、边界口径声明、模型策略机制不变；实现形态（键名 / 值形状 /
#     渲染函数内部）全部收口在 model-attribution-adapter.ps1。
#   - 行为类用例在实现缺席时按「待 DEV 交付」skip 并记录（不制造假红）；同命令复跑即可在实现落地后
#     自动激活（-Mode full）。哨兵已证明探针自身可信。
#   - 现在即可真实运行的静态护网（先行基线回归护网，不随实现缺席而 skip）：
#     旧 schema 向后兼容、模板无硬编码模型字面量、旧 manifest 渲染零残留、模型策略机制不变、
#     派遣计数与成本口径不变。
#
# 运行模式：
#   -Mode full      全量（默认）：19 条 TC + 哨兵自检
#   -Mode baseline  回归子集：仅 5 条静态护网 + 哨兵自检（应全绿）
#
# TC 编号与 .rdd/tests/ux-mockup-model-attribution/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'model-attribution-adapter.ps1')

$Script:Mode        = $Mode
$Script:SuitePath   = $PSCommandPath
$Script:AdapterPath = Join-Path $PSScriptRoot 'model-attribution-adapter.ps1'
$Script:HarnessPath = Join-Path $PSScriptRoot 'gallery-model-render.mjs'
$Script:CasesPath   = Join-Path $PSScriptRoot 'cases.json'

$Script:Results  = New-Object System.Collections.ArrayList
$Script:Skipped  = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList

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

function Get-ModelBadge {
    # 卡片上承载「provider/model-id」的徽标文本（含 provider 与 model 两者即认定）
    param($Card, [string]$Provider, [string]$Model)
    if ($null -eq $Card) { return $null }
    foreach ($b in @($Card.badges)) {
        if (([string]$b -match [regex]::Escape($Provider)) -and ([string]$b -match [regex]::Escape($Model))) { return $b }
    }
    foreach ($b in @($Card.badges)) {
        if (([string]$b -match [regex]::Escape($Provider + '/' + $Model))) { return $b }
    }
    return $null
}

function Test-CardHasUnknownMarker {
    param($Card)
    if ($null -eq $Card) { return $false }
    if ($Card.hasUnknownMarker) { return $true }
    foreach ($b in @($Card.badges)) { if ([string]$b -match '未知') { return $true } }
    return $false
}

# ---------------------------------------------------------------------------
# 哨兵：先证明探针本身可信（BOM / 字面量 / 渲染 harness / 夹具 / 用例自洽）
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
    $ok = ($suite -match '视觉稿模型标注') -and ($suite -match '稿 → 模型') -and
        ($adapter -match '视觉稿模型标注') -and ($adapter -match '未知（运行时未暴露）')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（视觉稿模型标注 / 稿 → 模型 / 未知（运行时未暴露））' $ok '字面量缺失或乱码会导致断言静默失效'
}

function Test-SentinelHarness {
    $node = Find-NodeExe
    if (-not $node) { Add-Sentinel 'S3 对比页渲染探针可执行（node 桩 DOM）' $false 'node 不可用，渲染类断言将全部降级为 skip'; return }
    $oldPath = Join-Path (Get-AdapterFixtureDir) 'old-manifest-no-model.json'
    $r = Invoke-GalleryRender -ManifestPath $oldPath
    $ok = ($r.ok) -and (@($r.cards).Count -ge 2) -and ($null -ne (Find-CardById -Cards $r.cards -Id 'a'))
    Add-Sentinel 'S3 对比页渲染探针可执行且能解析真实模板卡片（当前模板无模型字段也应渲染成功）' $ok ("ok=" + $r.ok + " cards=" + @($r.cards).Count + " err=" + $r.error)
}

function Test-SentinelFixtures {
    $fdir = Get-AdapterFixtureDir
    $names = @('manifest-variant-baseline-keys.json', 'final-index-mockup-baseline-keys.json',
        'old-manifest-no-model.json', 'old-final-index-no-model.json', 'model-policy-baseline.json')
    $missing = @()
    foreach ($n in $names) {
        $p = Join-Path $fdir $n
        if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -le 0) { $missing += $n }
    }
    Add-Sentinel 'S4 冻结基线夹具齐全且非空' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))

    $v = Get-BaselineVariantKeys
    $m = Get-BaselineMockupKeys
    $ok = (@($v).Count -eq 9) -and (@($m).Count -eq 7) -and ($v -contains 'src') -and ($v -contains 'pair') -and
        ($m -contains 'file') -and ($m -contains 'skill')
    Add-Sentinel 'S4b 基线键集数量与关键键正确（variants=9 / mockups=7）' $ok ("variants=" + ($v -join ',') + " mockups=" + ($m -join ','))

    $oldM = Get-OldManifestFixture
    $oldF = Get-OldFinalIndexFixture
    $noTrace = $true
    if ($null -ne $oldM) { foreach ($r in @($oldM.variants)) { if ((Resolve-ModelTrace -Record $r).found) { $noTrace = $false } } }
    if ($null -ne $oldF) { foreach ($r in @($oldF.mockups)) { if ((Resolve-ModelTrace -Record $r).found) { $noTrace = $false } } }
    Add-Sentinel 'S4c 旧 schema 夹具确实不含模型留痕（向后兼容用例的前置）' (($null -ne $oldM) -and ($null -ne $oldF) -and $noTrace) '旧夹具含模型键或解析失败'

    $baseline = Get-ModelPolicyBaseline
    Add-Sentinel 'S4d 模型策略基线夹具合法（4 个 mode + 语义关键句 + pinned 条目形状）' (($null -ne $baseline) -and (@($baseline.modes).Count -eq 4) -and (@($baseline.pinnedItemKeys).Count -eq 2)) '策略基线夹具解析失败或结构不符'
}

function Test-SentinelModelProbe {
    # 留痕归一化与徽标匹配的自检（gated 用例的判定逻辑先被证明可用，避免实现落地后误判）
    $objRec = [pscustomobject]@{ id = 'a'; model = [pscustomobject]@{ provider = 'deepseek-official'; model = 'deepseek-v4-pro' } }
    $t1 = Resolve-ModelTrace -Record $objRec
    $ok1 = (Test-ModelTraceResolvable $t1) -and ($t1.kind -eq 'object') -and ($t1.key -eq 'model')

    $strRec = [pscustomobject]@{ id = 'b'; attribution = 'moonshot/kimi-k2' }
    $t2 = Resolve-ModelTrace -Record $strRec
    $ok2 = (Test-ModelTraceResolvable $t2) -and ($t2.provider -eq 'moonshot') -and ($t2.model -eq 'kimi-k2')

    $unkRec = [pscustomobject]@{ id = 'c'; model = [pscustomobject]@{ provider = ''; model = '未知（运行时未暴露）'; unknown = $true } }
    $t3 = Resolve-ModelTrace -Record $unkRec
    $ok3 = ($t3.found) -and ($t3.unknown) -and (-not (Test-ModelTraceResolvable $t3))

    $noneRec = [pscustomobject]@{ id = 'd'; src = 'x.html'; focus = 'info' }
    $t4 = Resolve-ModelTrace -Record $noneRec
    $ok4 = (-not $t4.found)

    $cardA = [pscustomobject]@{ id = 'a'; badges = @('info', 'deepseek-official/deepseek-v4-pro') }
    $cardB = [pscustomobject]@{ id = 'b'; badges = @('task', 'moonshot/kimi-k2') }
    $ok5 = ($null -ne (Get-ModelBadge -Card $cardA -Provider 'deepseek-official' -Model 'deepseek-v4-pro')) -and
        ($null -eq (Get-ModelBadge -Card $cardA -Provider 'moonshot' -Model 'kimi-k2')) -and
        ($null -ne (Get-ModelBadge -Card $cardB -Provider 'moonshot' -Model 'kimi-k2'))

    Add-Sentinel 'S6 留痕归一化探测自检（对象 / 字符串 / 未知 / 无留痕 + 徽标跨稿匹配）' ($ok1 -and $ok2 -and $ok3 -and $ok4 -and $ok5) ("obj=$ok1 str=$ok2 unknown=$ok3 none=$ok4 badge=$ok5")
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
    foreach ($n in 1..5) { $ac = "AC-4.$n"; if ($accs -notcontains $ac) { $uncovered += $ac } }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and ($cases.Count -ge 19)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-4.1–4.5 全覆盖 / 无孤立用例）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " count=" + $cases.Count)
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelHarness
    Test-SentinelFixtures
    Test-SentinelModelProbe
    Test-SentinelCasesJson
}

# ---------------------------------------------------------------------------
# 静态护网（现在即可真实运行）
# ---------------------------------------------------------------------------
function Test-Tc003 {
    $oldM = Get-OldManifestFixture
    $oldF = Get-OldFinalIndexFixture
    if (($null -eq $oldM) -or ($null -eq $oldF)) {
        Assert-True $false 'TC-003 旧 schema（无模型留痕）记录仍可解析且保留全部基线键' '旧夹具解析失败'
        return
    }
    $vKeys = Get-VariantKeysFromManifestObj -Manifest $oldM
    $mKeys = Get-MockupKeysFromFinalIndexObj -FinalIndex $oldF
    $lostV = @(Get-BaselineVariantKeys | Where-Object { $vKeys -notcontains $_ })
    $lostM = @(Get-BaselineMockupKeys | Where-Object { $mKeys -notcontains $_ })
    Assert-True (($lostV.Count -eq 0) -and ($lostM.Count -eq 0)) 'TC-003 旧 schema（无模型留痕）记录仍含全部基线键，可被旧消费方解析（向后兼容）' ("variants 缺：" + ($lostV -join ',') + " mockups 缺：" + ($lostM -join ','))

    $mc = Get-ModelTraceContract -Kind 'manifest'
    $fc = Get-ModelTraceContract -Kind 'finalindex'
    $requiredOk = $true
    if ($mc.documented) { $requiredOk = $requiredOk -and $mc.optional }
    if ($fc.documented) { $requiredOk = $requiredOk -and $fc.optional }
    Assert-True $requiredOk 'TC-003b 模型留痕不得成为必填：文档标注可选，旧记录不触发校验失败' '模型留痕键未标注「可选」'
}

function Test-Tc005 {
    $lits = Get-TemplateHardcodedModelLiterals
    Assert-True (@($lits).Count -eq 0) 'TC-005 对比页模板不含硬编码模型字面量（模型值只能来自每稿留痕，杜绝编造/张冠李戴）' ("硬编码命中：" + ($lits -join ', '))

    $contract = Get-ModelTraceContract -Kind 'manifest'
    if (-not $contract.documented) {
        Skip-Tc 'TC-005b' '多稿混合时各卡取各自留痕（不张冠李戴）' 'manifest 模型留痕 schema 未交付——待 DEV 交付'
        return
    }
    $fixture = New-GalleryManifestFile -Name 'distinct' -Scenario 'distinct'
    if (-not $fixture) { Skip-Tc 'TC-005b' '多稿混合时不张冠李戴' '运行时夹具生成失败'; return }
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-005b 多稿混合时各卡取各自留痕' ('渲染失败：' + $r.error); return }
    $expect = @(
        @{ id = 'a'; provider = 'deepseek-official'; model = 'deepseek-v4-pro' },
        @{ id = 'b'; provider = 'moonshot'; model = 'kimi-k2' },
        @{ id = 'c'; provider = 'openrouter'; model = 'qwen3-max' }
    )
    $bad = New-Object System.Collections.ArrayList
    foreach ($e in $expect) {
        $card = Find-CardById -Cards $r.cards -Id $e.id
        if ($null -eq $card) { [void]$bad.Add(($e.id + '(缺卡)')); continue }
        foreach ($o in $expect) {
            if ($o.id -eq $e.id) { continue }
            if (Get-ModelBadge -Card $card -Provider $o.provider -Model $o.model) { [void]$bad.Add(($e.id + '<-' + $o.id)) }
        }
    }
    Assert-True ($bad.Count -eq 0) 'TC-005b 多稿混合时每张卡片只标自己的模型（无跨稿串号 / 无共享常量兜底）' ("串号：" + ($bad -join ', '))
}

function Test-Tc006 {
    $oldPath = Join-Path (Get-AdapterFixtureDir) 'old-manifest-no-model.json'
    $r = Invoke-GalleryRender -ManifestPath $oldPath
    if (-not $r.ok) { Assert-True $false 'TC-006 无模型留痕的旧 manifest 渲染零残留' ('渲染失败：' + $r.error); return }
    $cards = @($r.cards)
    $leak = @($cards | Where-Object { $_.hasRuntimeLeak })
    Assert-True ($cards.Count -eq 2) 'TC-006 无模型留痕的旧 manifest 照常渲染全部卡片（off / 旧 schema 零残留）' ("cards=" + $cards.Count)
    Assert-True ($leak.Count -eq 0) 'TC-006b 渲染不泄漏 null / undefined / [object Object]（无模型字段时不崩）' ("泄漏卡：" + (($leak | ForEach-Object { $_.id }) -join ','))
    $modelBadges = @()
    foreach ($c in $cards) {
        foreach ($b in @($c.badges)) { if ([string]$b -match '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') { $modelBadges += $b } }
        if ($c.hasUnknownMarker) { $modelBadges += ('unknown@' + $c.id) }
    }
    Assert-True ($modelBadges.Count -eq 0) 'TC-006c 旧 manifest（无模型字段）不渲染任何模型徽标（不凭空编造 / 不显示未知占位）' ("多出徽标：" + ($modelBadges -join ', '))
    $ctrl = Find-CardById -Cards $cards -Id 'a-control'
    Assert-True (($null -ne $ctrl) -and $ctrl.hasControlBadge) 'TC-006d 旧 manifest 的对照卡照常渲染（模型留痕实现不得破坏既有对照徽标与判定）' '对照卡缺失或徽标丢失'
}

function Test-Tc017 {
    $p = Get-PolicyMechanismAnchors
    Assert-True $p.modesOk 'TC-017 模型策略 mode 值域不变：uninitialized / inherit / random / pinned 仍在文档声明中' ("缺失 mode：" + ((@($p.baseline.modes) | Where-Object { $p.modesDeclared -notcontains $_ }) -join ','))
    Assert-True $p.semanticsOk 'TC-017b 各 mode 派遣语义未被改写（inherit 跟随会话模型 / random 跨 provider 优先 / pinned 只用点名清单且失效报错不静默降级）' ("缺失语义：" + ($p.missingSemantics -join ' | '))
    Assert-True ($p.lostKeys.Count -eq 0) 'TC-017c 策略真相源文件（ux_subagent.json）基线键集不丢失，mode 值仍合法' ("丢键：" + ($p.lostKeys -join ',') + " mode=" + $p.policy.mode)
    Assert-True ($p.pinnedIsArray -and $p.pinnedShapeOk) 'TC-017d pinned 清单条目仍为 { provider, model } 成对结构（分配依据未被留痕实现替换）' ("pinned=" + ($p.policy.pinned | ConvertTo-Json -Compress))
    Assert-True $p.pairChannelOk 'TC-017e 派遣通道约束仍在：provider 与 model 必须成对传（只传 model 会走错路由）' '未找到「provider 与 model 必须成对」约束'
}

function Test-Tc018 {
    $a = Get-ModelAttributionAnchors
    Assert-True $a.dispatchCount2to3 'TC-018 派遣计数不变：fork-join 仍一次性派发 2-3 个子代理（模型留痕不得改变派遣面）' '未找到 2-3 路子代理派遣声明'
    Assert-True $a.comparisonExtraRoute 'TC-018b 对照模式额外 1 路声明不变（留痕不得顺手改变对照派遣计数）' '未找到「额外派出 1 路对照稿」声明'
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-018c' '留痕发生在视觉稿实际派遣之后' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.traceAfterDispatch 'TC-018c 模型留痕只在实际派遣之后发生（不得为「先留痕」提前派遣，不破坏交互优先硬约束）' '未找到「派遣后 / 实际派遣」留痕时序声明'
}

# ---------------------------------------------------------------------------
# 模型留痕 schema（AC-4.3）
# ---------------------------------------------------------------------------
function Test-Tc001 {
    $c = Get-ModelTraceContract -Kind 'manifest'
    if (-not $c.documented) {
        Skip-Tc 'TC-001' 'manifest variants 每稿模型留痕' 'manifest variants schema 未含模型留痕键——待 DEV 交付'
        return
    }
    Assert-True $c.documented ('TC-001 manifest variants 每稿带模型留痕（键「' + $c.key + '」，值形状 ' + $c.kindOfValue + '）') 'schema 示例未含模型留痕'
    $resolvable = Test-ModelTraceResolvable $c.exampleTrace
    $unknownOk = ($c.exampleTrace.found) -and ($c.exampleTrace.unknown)
    Assert-True ($resolvable -or $unknownOk) 'TC-001b 留痕内容可解析为 provider/model-id（或显式未知），不是占位空壳' ('示例留痕：' + ($c.exampleTrace | ConvertTo-Json -Compress -Depth 4))
    Assert-True $c.optional 'TC-001c 模型留痕为可选字段（旧 schema 消费方零感知，不产生新增必填）' '留痕键未标注「可选」'
    $map = @(Get-ManifestExampleTraceMap)
    $untraced = @($map | Where-Object { -not $_.found })
    Assert-True (($map.Count -gt 0) -and ($untraced.Count -eq 0)) 'TC-001e schema 示例内每份稿都带模型留痕（逐稿而非抽样，含对照稿）' ("缺留痕：" + (($untraced | ForEach-Object { $_.id }) -join ','))
    $sem = $c.sectionText
    $semOk = ($sem -match '模型') -and ($sem -match 'provider') -and ($sem -match '(留痕|记录)')
    Assert-True $semOk 'TC-001d manifest 段声明模型留痕语义：记录产出该稿的模型（provider/model-id，与派遣路由一致）' 'manifest 段未声明模型留痕语义'
}

function Test-Tc002 {
    $c = Get-ModelTraceContract -Kind 'finalindex'
    if (-not $c.documented) {
        Skip-Tc 'TC-002' 'final-index mockups 模型留痕' 'final-index mockups schema 未含模型留痕键——待 DEV 交付'
        return
    }
    Assert-True $c.documented ('TC-002 final-index mockups 每条带模型留痕（键「' + $c.key + '」）') 'schema 示例未含模型留痕'
    $resolvable = Test-ModelTraceResolvable $c.exampleTrace
    $unknownOk = ($c.exampleTrace.found) -and ($c.exampleTrace.unknown)
    Assert-True ($resolvable -or $unknownOk) 'TC-002b 定稿索引留痕内容可解析（归档后仍可追溯每稿模型）' ('示例留痕：' + ($c.exampleTrace | ConvertTo-Json -Compress -Depth 4))
    Assert-True $c.optional 'TC-002c final-index 模型留痕同样为可选字段（向后兼容）' '留痕键未标注「可选」'
    $map = @(Get-FinalIndexExampleTraceMap)
    $untraced = @($map | Where-Object { -not $_.found })
    Assert-True (($map.Count -gt 0) -and ($untraced.Count -eq 0)) 'TC-002e schema 示例内每条定稿记录都带模型留痕（归档后逐稿可追溯）' ("缺留痕：" + (($untraced | ForEach-Object { $_.id }) -join ','))
    $sem = $c.sectionText
    $sameSource = ($sem -match '(原值拷贝|同源同值|同源|沿用源稿)')
    Assert-True (($sem -match '模型') -and $sameSource) 'TC-002d final-index 留痕与 manifest 同源同值（原值拷贝，不另造口径）' 'final-index 段未声明与 manifest 同源'
}

# ---------------------------------------------------------------------------
# 对比页可见标注（AC-4.1）
# ---------------------------------------------------------------------------
function Test-Tc004 {
    $contract = Get-ModelTraceContract -Kind 'manifest'
    if (-not $contract.documented) {
        Skip-Tc 'TC-004' '对比页每卡可见模型徽标' 'manifest 模型留痕 schema 未交付——待 DEV 交付'
        return
    }
    $fixture = New-GalleryManifestFile -Name 'distinct' -Scenario 'distinct'
    if (-not $fixture) { Skip-Tc 'TC-004' '对比页每卡可见模型徽标' '运行时夹具生成失败'; return }
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-004 对比页每卡可见模型徽标（provider/model-id）' ('渲染失败：' + $r.error); return }
    $expect = @(
        @{ id = 'a'; provider = 'deepseek-official'; model = 'deepseek-v4-pro' },
        @{ id = 'b'; provider = 'moonshot'; model = 'kimi-k2' },
        @{ id = 'c'; provider = 'openrouter'; model = 'qwen3-max' }
    )
    $missing = New-Object System.Collections.ArrayList
    foreach ($e in $expect) {
        $card = Find-CardById -Cards $r.cards -Id $e.id
        if ($null -eq $card) { [void]$missing.Add(($e.id + '(缺卡)')); continue }
        $badge = Get-ModelBadge -Card $card -Provider $e.provider -Model $e.model
        if ($null -eq $badge) { [void]$missing.Add(($e.id + '(无模型徽标)')) }
    }
    Assert-True ($missing.Count -eq 0) 'TC-004 对比页每张稿卡片可见模型徽标（provider/model-id，与派遣路由一致）' ("缺标注：" + ($missing -join ', '))
}

# ---------------------------------------------------------------------------
# 会话交付消息「稿 → 模型」对照（AC-4.2）
# ---------------------------------------------------------------------------
function Test-Tc007 {
    $a = Get-ModelAttributionAnchors
    if (-not $a.deliveryMapping) {
        Skip-Tc 'TC-007' '会话交付消息「稿 → 模型」对照' '交付消息未含「稿 → 模型」对照契约——待 DEV 交付'
        return
    }
    Assert-True $a.deliveryMapping 'TC-007 会话交付消息给出「稿 → 模型」对照（用户不打开文件即可比较模型产出）' '未找到「稿 → 模型」对照声明'
    $perDraft = ($a.deliveryText -match '(逐稿|每稿|每份|每条)[^\r\n]{0,40}(模型|对照)') -or
        ($a.deliveryText -match '(对照|映射)[^\r\n]{0,20}(逐稿|每稿|每份)')
    Assert-True $perDraft 'TC-007b 对照粒度为逐稿一行（不是整批一句「多模型产出」）' '交付段未声明逐稿对照粒度'
}

function Test-Tc008 {
    $a = Get-ModelAttributionAnchors
    if (-not $a.deliveryMapping) {
        Skip-Tc 'TC-008' '交付对照覆盖全部经派遣稿' '交付消息「稿 → 模型」契约未交付——待 DEV 交付'
        return
    }
    $kinds = @('方向稿', '对照稿', '布局稿', '迭代稿')
    $missing = @($kinds | Where-Object { $a.deliveryText -notmatch $_ })
    Assert-True ($missing.Count -eq 0) 'TC-008 交付对照覆盖全部经派遣产出的稿类（方向稿 / 对照稿 / 布局稿 / 迭代稿）' ("交付段未覆盖：" + ($missing -join ','))
    Assert-True $a.deliverySameSource 'TC-008b 交付对照与 manifest / final-index 留痕同源同值（不出现两套模型口径）' '未找到交付对照与留痕同源声明'
}

function Test-Tc009 {
    $a = Get-ModelAttributionAnchors
    if (-not $a.deliveryMapping) {
        Skip-Tc 'TC-009' '交付前自检含模型标注检查项' '交付消息/留痕契约未交付——待 DEV 交付'
        return
    }
    Assert-True $a.selfCheckItem 'TC-009 交付前自检清单含模型标注检查项（交付动作可逐项复核，不依赖 UX 自觉）' 'self-check.md 未新增模型标注检查项'
}

# ---------------------------------------------------------------------------
# 边界情形口径（AC-4.4）
# ---------------------------------------------------------------------------
function Test-Tc010 {
    $a = Get-ModelAttributionAnchors
    $contract = Get-ModelTraceContract -Kind 'manifest'
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-010' '模型不可得时显式「未知（运行时未暴露）」' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.unknownMarker 'TC-010 模型不可得时显式写「未知（运行时未暴露）」（不得空缺）' '未找到「未知（运行时未暴露）」口径'
    Assert-True ($a.noFabrication -and $a.noSilentGap) 'TC-010b 诚实性硬约束：不得编造、不得静默缺失' ("不得编造=" + $a.noFabrication + " 不静默缺失=" + $a.noSilentGap)
    if (-not $contract.documented) {
        Skip-Tc 'TC-010c' '未知稿渲染显示「未知」而非空白' 'manifest 留痕 schema 未交付，渲染路径不可测'
        return
    }
    if (-not $a.templateUnknownBranch) {
        Skip-Tc 'TC-010c' '未知稿渲染显示「未知」' '模板未含未知分支——待 DEV 交付'
        return
    }
    $fixture = New-GalleryManifestFile -Name 'unknown' -Scenario 'unknown'
    if (-not $fixture) { Skip-Tc 'TC-010c' '未知稿渲染显示「未知」' '运行时夹具生成失败'; return }
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-010c 未知模型稿渲染显示「未知」' ('渲染失败：' + $r.error); return }
    $known = Find-CardById -Cards $r.cards -Id 'b'
    $unknown = Find-CardById -Cards $r.cards -Id 'a'
    $ok = ($null -ne $unknown) -and (Test-CardHasUnknownMarker $unknown) -and
        ($null -ne $known) -and ($null -ne (Get-ModelBadge -Card $known -Provider 'moonshot' -Model 'kimi-k2'))
    Assert-True $ok 'TC-010c 未知模型稿在卡片上显示「未知」，同批可解析稿照常显示自己的模型（逐稿如实）' ('未知卡=' + ($null -ne $unknown) + ' 可解析卡=' + ($null -ne $known))
}

function Test-Tc011 {
    $a = Get-ModelAttributionAnchors
    $contract = Get-ModelTraceContract -Kind 'manifest'
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-011' '混合可解析/不可解析时逐稿标注' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.perDraftMixed 'TC-011 混合批次逐稿如实标注，不整批降级为未知' '未找到「逐稿标注 / 不整批降级」声明'
    if (-not ($contract.documented -and $a.templateUnknownBranch)) {
        Skip-Tc 'TC-011b' '混合批次逐稿标注渲染验证' '留痕 schema 或模板未知分支未交付'
        return
    }
    $fixture = New-GalleryManifestFile -Name 'mixed' -Scenario 'mixed'
    if (-not $fixture) { Skip-Tc 'TC-011b' '混合批次逐稿标注渲染验证' '运行时夹具生成失败'; return }
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-011b 混合批次逐稿标注' ('渲染失败：' + $r.error); return }
    $known = Find-CardById -Cards $r.cards -Id 'a'
    $unknown = Find-CardById -Cards $r.cards -Id 'b'
    $okKnown = ($null -ne $known) -and ($null -ne (Get-ModelBadge -Card $known -Provider 'deepseek-official' -Model 'deepseek-v4-pro')) -and (-not (Test-CardHasUnknownMarker $known))
    $okUnknown = ($null -ne $unknown) -and (Test-CardHasUnknownMarker $unknown) -and ($null -eq (Get-ModelBadge -Card $unknown -Provider 'deepseek-official' -Model 'deepseek-v4-pro'))
    Assert-True ($okKnown -and $okUnknown) 'TC-011b 混合批次：可解析稿标自己的模型、不可解析稿标未知（不整批降级/不整批继承）' ("knownOk=" + $okKnown + " unknownOk=" + $okUnknown)
}

function Test-Tc012 {
    $a = Get-ModelAttributionAnchors
    $contract = Get-ModelTraceContract -Kind 'manifest'
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-012' '对照稿与配对稿模型一致' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.pairSameModel 'TC-012 对照稿标注与配对稿同模型（差异只能归因于 skill 注入，不混入模型差异）' '未找到对照稿与配对稿同模型声明'
    $pc = Get-PairTraceConsistency
    if ($pc.checked -gt 0) {
        Assert-True ($pc.violations.Count -eq 0) 'TC-012c schema 示例的对照稿留痕与配对稿一致（文档示例自身不自相矛盾）' ("不一致：" + ($pc.violations -join ', '))
    }
    else {
        Skip-Tc 'TC-012c' 'schema 示例成对记录留痕一致性' 'schema 示例未同时给出对照稿与配对稿的模型留痕——待 DEV 交付'
    }
    if (-not $contract.documented) {
        Skip-Tc 'TC-012b' '对照稿与配对稿模型徽标一致（渲染验证）' 'manifest 留痕 schema 未交付'
        return
    }
    $fixture = New-GalleryManifestFile -Name 'pair' -Scenario 'pair'
    if (-not $fixture) { Skip-Tc 'TC-012b' '对照稿模型徽标渲染验证' '运行时夹具生成失败'; return }
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-012b 对照稿与配对稿模型徽标一致' ('渲染失败：' + $r.error); return }
    $main = Find-CardById -Cards $r.cards -Id 'a'
    $ctrl = Find-CardById -Cards $r.cards -Id 'a-control'
    $mainSig = @($main.badges | Where-Object { [string]$_ -match 'deepseek-official' })
    $ctrlSig = @($ctrl.badges | Where-Object { [string]$_ -match 'deepseek-official' })
    $ok = ($null -ne $main) -and ($null -ne $ctrl) -and ($mainSig.Count -gt 0) -and
        (($mainSig -join '|') -eq ($ctrlSig -join '|'))
    Assert-True $ok 'TC-012b 对比页上对照稿与配对稿显示同一模型（并排卡片模型徽标逐字一致）' ("main=" + ($mainSig -join ',') + " control=" + ($ctrlSig -join ','))
}

function Test-Tc013 {
    $a = Get-ModelAttributionAnchors
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-013' '迭代稿以该轮实际模型为准' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.iterationActual 'TC-013 迭代轮重新派遣时留痕更新为该轮实际模型（不沿用上一轮）' '未找到「迭代稿以该轮实际模型为准」声明'
}

function Test-Tc014 {
    $a = Get-ModelAttributionAnchors
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-014' 'UX 自行整合的派生稿标注口径' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.uxDerived 'TC-014 UX 自行整合的派生稿标「UX 整合（源稿模型 X）」（不冒充独立派遣产出）' '未找到 UX 整合派生稿标注口径'
}

function Test-Tc015 {
    $a = Get-ModelAttributionAnchors
    $contract = Get-ModelTraceContract -Kind 'manifest'
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-015' '同批全部同模型时也如实标注' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.sameBatchHonest 'TC-015 同批全部同模型时也如实标注（不因「都一样」省略或折叠）' '未找到同批同模型仍如实标注声明'
    if (-not $contract.documented) {
        Skip-Tc 'TC-015b' '同模型批次每卡仍显示模型徽标（渲染验证）' 'manifest 留痕 schema 未交付'
        return
    }
    $fixture = New-GalleryManifestFile -Name 'same' -Scenario 'same'
    if (-not $fixture) { Skip-Tc 'TC-015b' '同模型批次渲染验证' '运行时夹具生成失败'; return }
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-015b 同模型批次每卡仍显示模型徽标' ('渲染失败：' + $r.error); return }
    $missing = @()
    foreach ($id in @('a', 'b', 'c')) {
        $card = Find-CardById -Cards $r.cards -Id $id
        if (($null -eq $card) -or ($null -eq (Get-ModelBadge -Card $card -Provider 'deepseek-official' -Model 'deepseek-v4-pro'))) { $missing += $id }
    }
    Assert-True ($missing.Count -eq 0) 'TC-015b 同模型批次三张卡都显示同一模型（未因去重省略）' ("缺标注：" + ($missing -join ','))
}

function Test-Tc016 {
    $a = Get-ModelAttributionAnchors
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-016' 'inherit 模式标注口径' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    Assert-True $a.inheritDisposition 'TC-016 inherit 模式（全部跟随会话模型）标注实际模型或显式「跟随会话模型」' '未找到 inherit 模式的模型标注口径'
}

# ---------------------------------------------------------------------------
# 验证期增量（只增不弱）：实现揭示的两个展示分支（派生稿 / inherit）
# ---------------------------------------------------------------------------
function Test-Tc020 {
    $contract = Get-ModelTraceContract -Kind 'manifest'
    $a = Get-ModelAttributionAnchors
    if (-not $contract.documented) {
        Skip-Tc 'TC-020' 'UX 整合派生稿的模型展示' 'manifest 模型留痕 schema 未交付——待 DEV 交付'
        return
    }
    if ($a.templateText -notmatch 'derived') {
        Skip-Tc 'TC-020' 'UX 整合派生稿的模型展示' '模板未含派生稿（derived）展示分支——待 DEV 交付'
        return
    }
    $variant = [ordered]@{
        id = 'a'; name = 'A · 整合定稿'; desc = 'UX 整合的定稿稿'; type = 'html'; src = 'final.html'; focus = 'derived'
        model = [ordered]@{
            provider = ''; model = ''; source = 'derived'
            derived_from = @('deepseek-official/deepseek-v4-pro', 'moonshot/kimi-k2')
        }
    }
    $fixture = New-CustomManifestFile -Name 'derived' -Variants @($variant)
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-020 派生稿显示「UX 整合（源稿模型 X）」' ('渲染失败：' + $r.error); return }
    $card = Find-CardById -Cards $r.cards -Id 'a'
    $text = ''
    if ($null -ne $card) { $text = (@($card.badges) -join ' | ') + ' || ' + [string]$card.text }
    $ok = ($null -ne $card) -and ($text -match 'UX\s*整合') -and
        ($text -match [regex]::Escape('deepseek-official/deepseek-v4-pro')) -and
        ($text -match [regex]::Escape('moonshot/kimi-k2')) -and ($text -notmatch '未知')
    Assert-True $ok 'TC-020 派生稿显示「UX 整合（源稿模型 X）」并列出全部源稿模型，不冒充独立派遣产出、不落未知' ("卡片文本：" + $text)
}

function Test-Tc021 {
    $contract = Get-ModelTraceContract -Kind 'manifest'
    $a = Get-ModelAttributionAnchors
    if (-not $contract.documented) {
        Skip-Tc 'TC-021' 'inherit 模式两种展示口径' 'manifest 模型留痕 schema 未交付——待 DEV 交付'
        return
    }
    if ($a.templateText -notmatch '跟随会话模型') {
        Skip-Tc 'TC-021' 'inherit 模式两种展示口径' '模板未含「跟随会话模型」分支——待 DEV 交付'
        return
    }
    $noRoute = [ordered]@{
        id = 'a'; name = 'A · 信息优先'; desc = '跟随会话模型'; type = 'html'; src = 'direction-a.html'; focus = 'info'
        model = [ordered]@{ provider = ''; model = ''; source = 'inherit' }
    }
    $withRoute = [ordered]@{
        id = 'b'; name = 'B · 任务优先'; desc = '会话可读路由'; type = 'html'; src = 'direction-b.html'; focus = 'task'
        model = [ordered]@{ provider = 'moonshot'; model = 'kimi-k2'; source = 'inherit' }
    }
    $fixture = New-CustomManifestFile -Name 'inherit' -Variants @($noRoute, $withRoute)
    $r = Invoke-GalleryRender -ManifestPath $fixture
    if (-not $r.ok) { Assert-True $false 'TC-021 inherit 两种展示口径' ('渲染失败：' + $r.error); return }
    $cardA = Find-CardById -Cards $r.cards -Id 'a'
    $cardB = Find-CardById -Cards $r.cards -Id 'b'
    $textA = ''
    if ($null -ne $cardA) { $textA = (@($cardA.badges) -join ' | ') + ' || ' + [string]$cardA.text }
    $okA = ($null -ne $cardA) -and ($textA -match '跟随会话模型') -and ($textA -notmatch '未知')
    $okB = ($null -ne $cardB) -and ($null -ne (Get-ModelBadge -Card $cardB -Provider 'moonshot' -Model 'kimi-k2')) -and
        (($cardB.text + (@($cardB.badges) -join '')) -notmatch '跟随会话模型')
    Assert-True ($okA -and $okB) 'TC-021 inherit 模式：未暴露具体路由显示「跟随会话模型」（不空不编造），路由可读时标实际模型' ("A=" + $okA + " B=" + $okB + " textA=" + $textA)
}

# ---------------------------------------------------------------------------
# 机制不变（AC-4.5）
# ---------------------------------------------------------------------------
function Test-Tc019 {
    $a = Get-ModelAttributionAnchors
    $deliv = Test-ModelAttributionDelivered -Anchors $a
    if (-not $deliv.delivered) {
        Skip-Tc 'TC-019' '留痕不新增必填字段 / 不改成本口径' '模型留痕实现未交付——待 DEV 交付'
        return
    }
    $mc = Get-ModelTraceContract -Kind 'manifest'
    $fc = Get-ModelTraceContract -Kind 'finalindex'
    $optionalOk = $true
    if ($mc.documented) { $optionalOk = $optionalOk -and $mc.optional }
    if ($fc.documented) { $optionalOk = $optionalOk -and $fc.optional }
    Assert-True $optionalOk 'TC-019 模型留痕一律可选：不新增必填字段、不改变既有键语义（旧消费方零感知）' '存在被标为必填的留痕字段'
    Assert-True ($a.costPctIntent -and $a.comparisonCostExcluded) 'TC-019b 成本口径未被留痕改写（token 增幅阈值与对照不计入口径仍在）' ("token阈值=" + $a.costPctIntent + " 对照不计入=" + $a.comparisonCostExcluded)
}

# ---------------------------------------------------------------------------
# 执行
# ---------------------------------------------------------------------------
$staticTc = @('TC-003', 'TC-005', 'TC-006', 'TC-017', 'TC-018')

if ($Mode -eq 'full') {
    $tcFuncs = @(
        'Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005',
        'Test-Tc006', 'Test-Tc007', 'Test-Tc008', 'Test-Tc009', 'Test-Tc010',
        'Test-Tc011', 'Test-Tc012', 'Test-Tc013', 'Test-Tc014', 'Test-Tc015',
        'Test-Tc016', 'Test-Tc017', 'Test-Tc018', 'Test-Tc019', 'Test-Tc020',
        'Test-Tc021'
    )
}
else {
    Write-Output ("MODE baseline —— 仅静态护网：{0}" -f ($staticTc -join ', '))
    $tcFuncs = @('Test-Tc003', 'Test-Tc005', 'Test-Tc006', 'Test-Tc017', 'Test-Tc018')
}

Invoke-Sentinels
Write-Output ''
foreach ($fn in $tcFuncs) { & $fn }
Write-Output ''
$passed = @($Script:Results | Where-Object { $_.ok }).Count
$failed = @($Script:Results | Where-Object { -not $_.ok }).Count
$sentFailed = @($Script:Sentinel | Where-Object { -not $_.ok }).Count
Write-Output ("RESULT: assert pass={0} fail={1} skip={2} tc={3} sentinel_fail={4}" -f $passed, $failed, $Script:Skipped.Count, $tcFuncs.Count, $sentFailed)
if ($Script:Skipped.Count -gt 0) {
    foreach ($s in $Script:Skipped) { Write-Output ("  SKIP {0}  {1}   [{2}]" -f $s.id, $s.name, $s.reason) }
}
if ($failed -gt 0 -or $sentFailed -gt 0) { exit 1 }
exit 0