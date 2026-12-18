#Requires -Version 5.1
# ux-path-output QA 探针 — 产物路径可直接使用（archive 2026-12-11-ux-flow-sequencing-gates，任务 #3 / 节点 n10 / VERIFY 返工轮）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/ux-path-output.md 验收 1–4 + 边界与异常（前导反斜杠 / 混合分隔符 /
# 多余前缀 / 文件不存在 / Markdown 转义变形 / 路径格式 / 链接形态），以及
# requirements/overview.md 整体验收判据 4。
#
# 口径版本：
#   - D6（2026-12-12，用户裁决）：验收 2「格式统一」由「项目根起相对路径」改为
#     「完整绝对路径 + 正斜杠」（禁前导 \、禁反斜杠分隔 / 转义、禁裸相对路径、禁不存在文件）。
#   - D10（2026-12-14，用户裁决 reopen 返工）：S1 集成演练实证——裸完整绝对路径在 DSH 渲染为
#     纯文本、不可点。新口径：**Markdown / DSH 宿主必须** `[文件名](<完整绝对路径>)`
#     链接形态（裸路径与反引号包裹判不合规）；**非 Markdown 宿主**（终端 / 纯文本）直出
#     完整绝对路径 + 正斜杠（D6 不变）。校验对象 = 从链接提取出的目标；链接外壳不洗白目标。
#     归档内部 final-index.json / manifest.json 保持各自相对基准（不在本套件判定面）。
#   本套件仍不读取任何 design/ 文档（测试独立性不变）。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面：交付消息中的路径原文与形态（逐条可点可用 + 统一格式 + 链接形态）、
#     UX 交付规范与自检清单的行为契约、自检记录的可复核性。形态耦合全部收口在 path-adapter.ps1。
#   - 实现缺席时按「待 DEV 交付」skip 并记录，不制造假红；同命令复跑即可在实现落地后自动激活。
#   - 路径判定器自带正反夹具：先行阶段就能证明探针「不假红（合规链接通过）也不假绿（错误形态被判出）」。
#
# 运行模式：
#   -Mode full      全量（默认）：18 条 TC + 哨兵自检
#   -Mode baseline  探针自证子集：路径 / 形态判定器正反夹具 + 自检记录可复核 + 既有交付指引回归 + 哨兵
#                   （不含文档契约、真实样本正 / 负面），用来先证明探针本身可信（应全绿）
#
# TC 编号与 .rdd/tests/ux-path-output/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'path-adapter.ps1')

$Script:Mode = $Mode
$Script:RepoRoot = Get-RepoRoot
$Script:Results = New-Object System.Collections.ArrayList
$Script:Skipped = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList
$Script:SentinelStats = @{ total = 0; failed = 0 }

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
    $Script:SentinelStats.total++
    if (-not $Ok) { $Script:SentinelStats.failed++ }
    if ($Ok) { Write-Output ("SENTINEL OK    {0}" -f $Name) }
    else { Write-Output ("SENTINEL FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Format-PathProblems {
    param($Results)
    $items = @()
    foreach ($r in $Results) {
        $items += ('{0} [{1}] form={2}' -f $r.target, (($r.reasons) -join ','), $r.form)
    }
    return ($items -join ' ; ')
}

function New-MessageText {
    param(
        $Fx,
        [string[]]$PathList,
        [ValidateSet('link', 'bracket', 'bare', 'code')]
        [string]$Form = 'link'
    )
    $lines = @('交付完成，浏览器打开即可看：')
    foreach ($p in $PathList) {
        $name = Split-Path ($p -replace '/', '\') -Leaf
        switch ($Form) {
            'link' { $lines += ('- [{0}]({1})' -f $name, $p) }
            'bracket' { $lines += ('- [{0}](<{1}>)' -f $name, $p) }
            'bare' { $lines += ('- {0}' -f $p) }
            'code' { $lines += ('- `{0}`' -f $p) }
        }
    }
    return ($lines -join "`r`n")
}

# ===========================================================================
# 用例
# ===========================================================================

function Test-Tc001 {
    $fx = New-ArtifactFixtureRoot -Name 'tc001'
    $msg = New-MessageText -Fx $fx -PathList @($fx.paths.index, $fx.paths.direction, $fx.paths.spec, $fx.paths.finalIndex) -Form 'link'
    $r = Test-DeliveryMessage -Text $msg -Root $fx.root
    $nonLink = @($r.paths | Where-Object { $_.form -ne 'link' })
    Assert-True ($r.count -eq 4 -and $r.allCompliant -and $r.allUsable -and $r.hasComparisonPage -and $nonLink.Count -eq 0) `
        'TC-001 一次交付消息中对比页 / 单稿 / 附件 / 定稿索引四条完整绝对路径均以 Markdown 链接给出、合规且可点（验收 1、2 · D6+D10）' `
        ('total=' + $r.count + ' bad=' + (Format-PathProblems $r.bad))
}

function Test-Tc002 {
    $fx = New-ArtifactFixtureRoot -Name 'tc002'
    $badPath = '\' + $fx.relative.index
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($badPath)) -Root $fx.root
    $entry = @($r.paths | Where-Object { $_.reasons -contains 'leading-backslash' })
    Assert-True ($r.count -eq 1 -and -not $r.allUsable -and -not $r.allCompliant -and $entry.Count -eq 1) `
        'TC-002 前导反斜杠包裹的链接目标（\.rdd/...）判为不可直接打开、不合规（验收 1 反向）' `
        (Format-PathProblems $r.paths)
}

function Test-Tc003 {
    $fx = New-ArtifactFixtureRoot -Name 'tc003'
    $badPath = $fx.paths.index -replace '/', '\'
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($badPath)) -Root $fx.root
    $entry = @($r.paths | Where-Object { $_.reasons -contains 'backslash-separator' })
    Assert-True ($r.count -eq 1 -and -not $r.allUsable -and $entry.Count -eq 1) `
        'TC-003 反斜杠分隔的链接目标（D:\...）判为不可直接打开、不合规（验收 2 反向：统一正斜杠）' `
        (Format-PathProblems $r.paths)
}

function Test-Tc004 {
    $fx = New-ArtifactFixtureRoot -Name 'tc004'
    $prefixed = './' + $fx.relative.index
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($prefixed)) -Root $fx.root
    $entry = @($r.paths | Where-Object { $_.reasons -contains 'extra-prefix' })
    Assert-True ($r.count -eq 1 -and -not $r.allCompliant -and $entry.Count -eq 1) `
        'TC-004 多余前缀的链接目标（./.rdd/...）判为不合规（验收 2：不得带 ./ 等多余前缀）' `
        (Format-PathProblems $r.paths)
}

function Test-Tc005 {
    $fx = New-ArtifactFixtureRoot -Name 'tc005'
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($fx.paths.missing)) -Root $fx.root
    $entry = @($r.paths | Where-Object { $_.reasons -contains 'not-found' })
    Assert-True ($r.count -eq 1 -and -not $r.allUsable -and -not $r.allCompliant -and $entry.Count -eq 1) `
        'TC-005 指向不存在文件的链接目标判为不可用、不合规（边界：文件不存在不得输出看似可用的路径）' `
        (Format-PathProblems $r.paths)
}

function Test-Tc006 {
    $fx = New-ArtifactFixtureRoot -Name 'tc006'
    # D6 翻转：链接目标为项目根起裸相对路径 → 外壳合规也不能洗白
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($fx.relative.index)) -Root $fx.root
    $relEntry = @($r.paths | Where-Object { $_.reasons -contains 'relative-path' })
    Assert-True ($r.count -eq 1 -and $relEntry.Count -eq 1 -and -not $r.allCompliant) `
        'TC-006a 链接目标为裸相对路径（.rdd/...）判为不合规（D6：统一格式为完整绝对路径 + 正斜杠）' `
        (Format-PathProblems $r.paths)

    $leadingBackslashAbsolute = '\' + $fx.paths.index
    $r2 = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($leadingBackslashAbsolute)) -Root $fx.root
    $entry2 = @($r2.paths | Where-Object { $_.reasons -contains 'leading-backslash' })
    Assert-True ($r2.count -eq 1 -and $entry2.Count -eq 1 -and -not $r2.allUsable) `
        'TC-006b 前导反斜杠包裹的绝对路径判为不可直接打开（边界：绝对路径也不得用前导反斜杠破坏可用性）' `
        (Format-PathProblems $r2.paths)
}

function Test-Tc007 {
    $fx = New-ArtifactFixtureRoot -Name 'tc007'
    $escaped = $fx.paths.index -replace '2026-12-11-demo', '2026-12-11-ux\_flow'
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($escaped)) -Root $fx.root
    $entry = @($r.paths | Where-Object { $_.reasons -contains 'backslash-separator' })
    Assert-True ($r.count -eq 1 -and $entry.Count -eq 1 -and -not $r.allCompliant) `
        'TC-007 链接目标混入 Markdown 转义字符（\_）导致目标变形的路径判为不可用（边界：路径不得混入转义字符）' `
        (Format-PathProblems $r.paths)
}

function Test-Tc008 {
    $text = Get-UxDocText -RelativePath 'rdd-ux/references/self-check.md'
    $facts = Get-SelfCheckFacts -SelfCheckText $text
    if (-not $facts.delivered) {
        Skip-Tc 'TC-008' '交付前自检清单含路径格式检查项' 'self-check.md 尚未含路径格式检查项（待 DEV 交付）'
        return
    }
    Assert-True ($facts.hasPathItem) `
        'TC-008 交付物检查清单含路径格式检查项（验收 3：自检清单增加路径格式检查）' `
        '交付物检查段未找到含「路径」的检查项'
}

function Test-Tc009 {
    $text = Get-UxDocText -RelativePath 'rdd-ux/references/self-check.md'
    $facts = Get-SelfCheckFacts -SelfCheckText $text
    if (-not $facts.delivered) {
        Skip-Tc 'TC-009' '自检报告模板含路径格式检查结果行' 'self-check.md 尚未含路径格式检查项（待 DEV 交付）'
        return
    }
    Assert-True ($facts.hasPathReportRow) `
        'TC-009 自检报告输出模板的交付物行含路径格式 / 链接形态检查结果（验收 3：检查结果可复核）' `
        '自检报告模板「交付物」行未出现路径格式检查结果措辞'
}

function Test-Tc010 {
    $text = Get-UxDocText -RelativePath 'rdd-ux/SKILL.md'
    $facts = Get-DeliveryGuidanceFacts -SkillText $text
    if (-not $facts.delivered) {
        Skip-Tc 'TC-010' '交付呈现规范含统一路径格式与链接形态（完整绝对路径 + 正斜杠 + Markdown 链接）' 'SKILL.md 尚未含完整绝对路径 / 链接形态规范（待 DEV 交付）'
        return
    }
    Assert-True ($facts.hasAbsoluteRule -and $facts.hasForwardSlashRule -and `
        $facts.prohibitsLeadingBackslash -and $facts.hasCanonicalExample -and `
        $facts.hasHostSplit -and $facts.hasLinkFormRule -and `
        $facts.prohibitsBarePath -and $facts.prohibitsCodeWrap) `
        'TC-010 交付呈现规范含「宿主区分 + Markdown 链接形态 + 完整绝对路径 + 正斜杠 + 禁前导反斜杠 + 绝对路径示例 + 禁裸路径 / 反引号」（验收 1、2 正向契约 · D6+D10）' `
        ('absolute=' + $facts.hasAbsoluteRule + ' slash=' + $facts.hasForwardSlashRule + `
            ' noLeadingBackslash=' + $facts.prohibitsLeadingBackslash + ' example=' + $facts.hasCanonicalExample + `
            ' hostSplit=' + $facts.hasHostSplit + ' linkForm=' + $facts.hasLinkFormRule + `
            ' noBare=' + $facts.prohibitsBarePath + ' noCodeWrap=' + $facts.prohibitsCodeWrap)
}

function Test-Tc011 {
    $good = Read-Utf8Text -Path (Join-Path $PSScriptRoot 'fixtures\self-check-record-compliant.md')
    $bad = Read-Utf8Text -Path (Join-Path $PSScriptRoot 'fixtures\self-check-record-deficient.md')
    $goodOk = Test-SelfCheckRecord -Text $good
    $badOk = Test-SelfCheckRecord -Text $bad
    Assert-True ($goodOk -and -not $badOk) `
        'TC-011 自检记录可复核性判定：含路径格式 / 链接形态检查结果判通过、缺失判不通过（验收 3）' `
        ('compliant=' + $goodOk + ' deficient=' + $badOk)
}

function Test-Tc012 {
    $samples = @(Get-DeliverySamples)
    if ($samples.Count -eq 0) {
        Skip-Tc 'TC-012' '真实正向交付消息抽查全部路径可点可用（问题不再复现）' `
            '尚无链接形态的正向真实交付消息样本（待用户重部署 preset 后 UX 重发，规划者投放到 fixtures/delivery-messages/）'
        return
    }

    $problems = New-Object System.Collections.ArrayList
    $hasComparison = $false
    foreach ($sample in $samples) {
        $r = Test-DeliveryMessage -Text (Read-Utf8Text -Path $sample.FullName) -Root $Script:RepoRoot
        if ($r.hasComparisonPage) { $hasComparison = $true }
        if (-not $r.allCompliant) {
            [void]$problems.Add(('{0}: {1}' -f $sample.Name, (Format-PathProblems $r.bad)))
        }
    }
    Assert-True ($problems.Count -eq 0 -and $hasComparison) `
        'TC-012 真实交付消息样本逐条以 Markdown 链接给出且目标合规可用、含对比页链接（验收 4：问题不再复现 · D10）' `
        ('样本=' + $samples.Count + ' 问题=' + ($problems -join ' | '))
}

function Test-Tc013 {
    $skill = Get-UxDocText -RelativePath 'rdd-ux/SKILL.md'
    $selfCheck = Get-UxDocText -RelativePath 'rdd-ux/references/self-check.md'
    $hasSkillAnchor = [bool]($skill -match '交付即链接') -and [bool]($skill -match '交付必附路径')
    $hasSkillLinkForm = [bool]($skill -match '\[文件名\]\(\s*<?完整绝对路径')
    $hasSelfLinkForm = [bool]($selfCheck -match '链接形态')
    Assert-True ($hasSkillAnchor -and $hasSkillLinkForm -and $hasSelfLinkForm) `
        'TC-013 既有「交付即链接 / 交付必附路径」指引仍在，且已升级为链接形态句（回归保护 · D10）' `
        ('skillAnchor=' + $hasSkillAnchor + ' skillLinkForm=' + $hasSkillLinkForm + ' selfLinkForm=' + $hasSelfLinkForm)
}

function Test-Tc014 {
    $fx = New-ArtifactFixtureRoot -Name 'tc014'
    $msg = "- [index.html]($($fx.paths.index))`r`n- [spec.md](<$($fx.paths.spaced)>)"
    $r = Test-DeliveryMessage -Text $msg -Root $fx.root
    $spacedEntry = @($r.paths | Where-Object { $_.target -eq $fx.paths.spaced })
    $plainEntry = @($r.paths | Where-Object { $_.target -eq $fx.paths.index })
    Assert-True ($r.count -eq 2 -and $r.allCompliant -and $r.allUsable -and $r.hasComparisonPage -and `
        $spacedEntry.Count -eq 1 -and $plainEntry.Count -eq 1) `
        'TC-014 链接形态正例：无空格链接目标与含空格 `<...>` 包裹目标均判合规、可点（D10：链接目标 = 完整绝对路径）' `
        ('total=' + $r.count + ' bad=' + (Format-PathProblems $r.bad))
}

function Test-Tc015 {
    $fx = New-ArtifactFixtureRoot -Name 'tc015'
    $rBare = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($fx.paths.index) -Form 'bare') -Root $fx.root
    $bareEntry = @($rBare.paths | Where-Object { $_.form -eq 'bare' })
    Assert-True ($rBare.count -eq 1 -and $bareEntry.Count -eq 1 -and `
        ($bareEntry[0].reasons -contains 'bare-path') -and -not $bareEntry[0].compliant -and -not $bareEntry[0].usable) `
        'TC-015a Markdown 宿主下裸路径直出判不合规、不可点（D10：裸路径在 DSH 渲染为纯文本）' `
        (Format-PathProblems $rBare.paths)

    $rCode = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($fx.paths.index) -Form 'code') -Root $fx.root
    $codeEntry = @($rCode.paths | Where-Object { $_.form -eq 'code' })
    Assert-True ($rCode.count -eq 1 -and $codeEntry.Count -eq 1 -and `
        ($codeEntry[0].reasons -contains 'code-wrapped') -and -not $codeEntry[0].compliant -and -not $codeEntry[0].usable) `
        'TC-015b Markdown 宿主下反引号包裹路径判不合规、不可点（D10：子代理产物不在 DSH 可点词表）' `
        (Format-PathProblems $rCode.paths)
}

function Test-Tc016 {
    $fx = New-ArtifactFixtureRoot -Name 'tc016'
    # 链接外壳不洗白目标：链接形态成立但目标为裸相对路径
    $target = 'design/mockups/index.html'
    $r = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($target)) -Root $fx.root
    $entry = @($r.paths | Where-Object { $_.form -eq 'link' -and $_.reasons -contains 'relative-path' })
    Assert-True ($r.count -eq 1 -and $entry.Count -eq 1 -and -not $r.allCompliant) `
        'TC-016a 链接外壳合规但链接目标为裸相对路径（design/...）仍判不合规（链接形态不豁免路径格式）' `
        (Format-PathProblems $r.paths)

    # 聚合面：一条好消息里混一条裸路径，整体不得判通过
    $mixed = (New-MessageText -Fx $fx -PathList @($fx.paths.index, $fx.paths.spec)) + "`r`n" + `
        ('- {0}' -f $fx.paths.finalIndex)
    $r2 = Test-DeliveryMessage -Text $mixed -Root $fx.root
    Assert-True ($r2.count -eq 3 -and -not $r2.allCompliant -and @($r2.bad).Count -eq 1 -and `
        (@($r2.bad)[0].reasons -contains 'bare-path')) `
        'TC-016b 混合消息聚合判定：合规链接 + 裸路径混排整体判不通过（坏的形态不被好消息稀释）' `
        (Format-PathProblems $r2.paths)
}

function Test-Tc017 {
    $fx = New-ArtifactFixtureRoot -Name 'tc017'
    # 非 Markdown 宿主（终端 / 纯文本）：D6 口径直出完整绝对路径
    $msg = New-MessageText -Fx $fx -PathList @($fx.paths.index, $fx.paths.spec) -Form 'bare'
    $rPlain = Test-DeliveryMessage -Text $msg -Root $fx.root -HostMode plain
    Assert-True ($rPlain.count -eq 2 -and $rPlain.allCompliant -and $rPlain.allUsable -and $rPlain.hasComparisonPage) `
        'TC-017a 非 Markdown 宿主：直出完整绝对路径 + 正斜杠判合规（D6 口径保留）' `
        ('total=' + $rPlain.count + ' bad=' + (Format-PathProblems $rPlain.bad))

    # 同一消息在 Markdown / DSH 宿主下必须链接形态 → 直出判不合规（宿主语义是硬分叉，不是二选一）
    $rMarkdown = Test-DeliveryMessage -Text $msg -Root $fx.root -HostMode markdown
    $bareEntries = @($rMarkdown.paths | Where-Object { $_.reasons -contains 'bare-path' })
    Assert-True ($rMarkdown.count -eq 2 -and -not $rMarkdown.allCompliant -and $bareEntries.Count -eq 2) `
        'TC-017b 同一内容在 Markdown 宿主下按链接形态硬判：直出完整绝对路径仍判不合规（宿主区分不可省）' `
        (Format-PathProblems $rMarkdown.paths)
}

function Test-Tc018 {
    $samples = @(Get-NegativeDeliverySamples)
    if ($samples.Count -eq 0) {
        Skip-Tc 'TC-018' '返工前真实交付样本（裸路径）必须判不合规' 'fixtures/delivery-messages/ 下无 negative-* 负样本'
        return
    }

    $problems = New-Object System.Collections.ArrayList
    foreach ($sample in $samples) {
        $r = Test-DeliveryMessage -Text (Read-Utf8Text -Path $sample.FullName) -Root $Script:RepoRoot
        if ($r.count -eq 0) { [void]$problems.Add(('{0}: 未抽到产物路径（夹具损坏）' -f $sample.Name)); continue }
        if ($r.allCompliant) { [void]$problems.Add(('{0}: 负样本被判合规（假绿）' -f $sample.Name)); continue }
        foreach ($entry in $r.paths) {
            if (-not ($entry.reasons -contains 'bare-path' -or $entry.reasons -contains 'code-wrapped')) {
                [void]$problems.Add(('{0}: {1} 未被形态判定拦下 [reasons={2}]' -f $sample.Name, $entry.target, ($entry.reasons -join ',')))
            }
        }
    }
    Assert-True ($problems.Count -eq 0) `
        'TC-018 返工前真实交付样本（S1 演练裸路径版）在新口径下必须判不合规——「问题不再复现」的反面证据' `
        ('负样本=' + $samples.Count + ' 问题=' + ($problems -join ' | '))
}

# ===========================================================================
# 哨兵自检（探针本身可信性）
# ===========================================================================
function Invoke-Sentinels {
    $repoOk = Test-Path -LiteralPath (Join-Path $Script:RepoRoot 'rdd-ux\SKILL.md') -PathType Leaf
    Add-Sentinel '仓库根与 rdd-ux/SKILL.md 在盘' $repoOk
    $selfOk = Test-Path -LiteralPath (Join-Path $Script:RepoRoot 'rdd-ux\references\self-check.md') -PathType Leaf
    Add-Sentinel 'rdd-ux/references/self-check.md 在盘' $selfOk

    $adapterOk = $true
    foreach ($fn in @('Get-DeliveryGuidanceFacts', 'Get-SelfCheckFacts', 'Get-ArtifactPathCandidates',
            'Get-DeliveryPathEntries', 'Test-ArtifactPath', 'New-PathEntryResult', 'Test-DeliveryMessage',
            'Test-SelfCheckRecord', 'New-ArtifactFixtureRoot', 'Get-NegativeDeliverySamples')) {
        if (-not (Get-Command -Name $fn -CommandType Function -ErrorAction SilentlyContinue)) { $adapterOk = $false }
    }
    Add-Sentinel '适配层函数齐备（实现形态耦合收口）' $adapterOk

    $fx = New-ArtifactFixtureRoot -Name 'sentinel'
    Add-Sentinel '夹具根不含空白字符（路径候选抽取的前提）' (-not ($fx.root -match '\s')) $fx.root

    $good = Test-ArtifactPath -Path $fx.paths.index -Root $fx.root
    $goodMsg = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($fx.paths.index)) -Root $fx.root
    Add-Sentinel '探针不假红：完整绝对路径（链接形态）判为可用且合规' `
        ([bool]$good.usable -and [bool]$good.compliant -and [bool]$good.absolute -and [bool]$goodMsg.allCompliant) `
        ((Format-PathProblems @($good)) + ' msgBad=' + (Format-PathProblems $goodMsg.bad))

    $bad = Test-ArtifactPath -Path ('\' + $fx.paths.index) -Root $fx.root
    Add-Sentinel '探针不假绿：前导反斜杠路径判为不可用' ((-not $bad.usable) -and ($bad.reasons -contains 'leading-backslash')) `
        (Format-PathProblems @($bad))

    $rel = Test-ArtifactPath -Path $fx.relative.index -Root $fx.root
    Add-Sentinel '探针不假绿：裸相对路径判为不合规（D6 口径翻转）' ((-not $rel.compliant) -and ($rel.reasons -contains 'relative-path')) `
        (Format-PathProblems @($rel))

    $missing = Test-ArtifactPath -Path $fx.paths.missing -Root $fx.root
    Add-Sentinel '探针不假绿：不存在文件判为不可用' ((-not $missing.usable) -and ($missing.reasons -contains 'not-found')) `
        (Format-PathProblems @($missing))

    $bareMsg = Test-DeliveryMessage -Text (New-MessageText -Fx $fx -PathList @($fx.paths.index) -Form 'bare') -Root $fx.root
    Add-Sentinel '探针不假绿：Markdown 宿主下裸路径直出判不合规（D10 形态门）' `
        ((-not $bareMsg.allCompliant) -and (@($bareMsg.bad)[0].reasons -contains 'bare-path')) `
        (Format-PathProblems $bareMsg.paths)
}

# ===========================================================================
# 主流程
# ===========================================================================
Write-Output ('MODE: {0}（仓库根 {1}）' -f $Script:Mode, $Script:RepoRoot)
Write-Output ''

Invoke-Sentinels
Write-Output ''

$baselineTcs = @('Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005', 'Test-Tc006',
    'Test-Tc007', 'Test-Tc011', 'Test-Tc013', 'Test-Tc014', 'Test-Tc015', 'Test-Tc016', 'Test-Tc017')
$fullTcs = @('Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005', 'Test-Tc006',
    'Test-Tc007', 'Test-Tc008', 'Test-Tc009', 'Test-Tc010', 'Test-Tc011', 'Test-Tc012',
    'Test-Tc013', 'Test-Tc014', 'Test-Tc015', 'Test-Tc016', 'Test-Tc017', 'Test-Tc018')

if ($Script:Mode -eq 'baseline') {
    foreach ($fn in $baselineTcs) { & $fn }
} else {
    foreach ($fn in $fullTcs) { & $fn }
}

# ---------------------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------------------
$total = $Script:Results.Count + $Script:Skipped.Count
$failed = @($Script:Results | Where-Object { -not $_.ok })
$passed = @($Script:Results | Where-Object { $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2} skipped={3}' -f $total, $passed.Count, $failed.Count, $Script:Skipped.Count)
Write-Output ('SENTINEL total={0} failed={1}' -f $Script:SentinelStats.total, $Script:SentinelStats.failed)
if ($Script:Skipped.Count -gt 0) {
    Write-Output ('SKIPPED（待实现/演练，同命令复跑自动激活）：' + (($Script:Skipped | ForEach-Object { $_.id }) -join ', '))
}
if ($failed.Count -gt 0) {
    Write-Output ('FAILED：' + (($failed | ForEach-Object { $_.name }) -join ' | '))
    exit 1
}
if ($Script:SentinelStats.failed -gt 0) {
    Write-Output 'FAILED：哨兵自检不通过（探针本身不可信，先修资产/编码再谈功能）'
    exit 1
}
Write-Output 'RESULT: GREEN（无失败）'