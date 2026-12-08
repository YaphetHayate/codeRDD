#Requires -Version 5.1
# ux-mockup-gate QA 探针 — 视觉稿规则门（archive 2026-12-07-ux-design-skill-injection，任务 #4 / 节点 n13）
#
# QA 独立验收套件（与 CTO 设计 / DEV 交付零共享代码）。用例源于
# requirements/mockup-rule-gate.md 验收 1–7 + 边界与异常（image 素材不适用 / 重做计入成本预算 / 误报）
# + requirements/overview.md 整体验收判据 3（门兜底）与判据 1（off 门零拒收零重做）
# + plan.json S2 验收切片（两门结论一致 / 违规定位 / 自动重做 ≤1 / 升级用户）。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面（门运行产物 / 结构化报告 / 静态硬规则清单 / 流程接线），
#     不预设 CTO 尚未裁定的执行器落位 / 报告键名 / CLI 形态——形态耦合全部收口在 mockup-gate-adapter.ps1。
#   - 实现缺席时按「待 DEV 交付」skip 并记录，不制造假红；同命令复跑即可在实现落地后自动激活。
#   - 静态锚（两门判定域不重叠）现在即可真实运行，是先行基线的回归护网——不随实现缺席而 skip。
#
# 运行模式（tip 实证：先行套件全红无法区分「功能未实现」与「脚本/编码坏了」）：
#   -Mode full      全量（默认）：20 条 TC + 哨兵自检
#   -Mode baseline  回归子集：静态护网（TC-418 域不重叠）+ 哨兵自检，用来先证明探针本身可信（应全绿）
#
# TC 编号与 .rdd/tests/ux-mockup-gate/cases.json 一一对应（本功能起始编号 401，避开同归档 ux-skill-policy 的 001–125）。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'mockup-gate-adapter.ps1')

$Script:Mode         = $Mode
$Script:RepoRoot     = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
$Script:DocPath      = Join-Path $Script:RepoRoot 'rdd-ux\references\mockup-generation.md'
$Script:SkillPath    = Join-Path $Script:RepoRoot 'rdd-ux\SKILL.md'
$Script:CasesPath    = Join-Path $PSScriptRoot 'cases.json'
$Script:IndexPath    = Join-Path $Script:RepoRoot '.rdd\tests\index.json'
$Script:SuitePath    = $PSCommandPath
$Script:AdapterPath  = Join-Path $PSScriptRoot 'mockup-gate-adapter.ps1'

$Script:Results  = New-Object System.Collections.ArrayList
$Script:Skipped  = New-Object System.Collections.ArrayList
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
    if ($Ok) { Write-Output ("SENTINEL OK    {0}" -f $Name) }
    else { Write-Output ("SENTINEL FAIL  {0}   {1}" -f $Name, $Detail) }
}

# ---------------------------------------------------------------------------
# 用例驱动（隔离归档根 + 违规范本 + 门运行 + 报告归一化）
# ---------------------------------------------------------------------------
function Invoke-GateCase {
    param([string]$Name, [string]$Fixture, [string]$State = 'on', [string]$Manifest = '')
    $root = New-ArchiveRoot -Name $Name -State $State
    $target = Add-TargetFixture -Root $root -FixtureName $Fixture
    $run = Invoke-MockupGate -Root $root -Target $target -State $State -Manifest $Manifest
    $report = $null
    if ($run.report) { $report = ConvertFrom-GateReport -Json $run.report }
    return @{ run = $run; report = $report; root = $root; target = $target }
}

function Get-SoftGradientFinding {
    param($Report)
    if (-not $Report) { return @() }
    return @($Report.rules | Where-Object { ((@($_.id, $_.layer, $_.text)) -join ' ') -match 'gradient|渐变|background-clip' })
}

function Get-RuleSetPathExtension {
    param($RuleSet)
    if (-not $RuleSet.path) { return '' }
    return [System.IO.Path]::GetExtension($RuleSet.path).ToLowerInvariant()
}

# 文档锚的「就近语义」判定：要求概念与门提及落在同一段上下文窗口内，
# 避免全文档任意位置命中而变成空转断言（tip 实证：全文档子串匹配会被无关文本骗过）。
function Test-GateDocWindow {
    param([string]$Text, [string]$GatePattern, [string[]]$RequiredPatterns, [int]$Radius = 800)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    foreach ($m in [regex]::Matches($Text, $GatePattern)) {
        $start = [Math]::Max(0, $m.Index - $Radius)
        $len = [Math]::Min($Text.Length - $start, ($m.Length + 2 * $Radius))
        $win = $Text.Substring($start, $len)
        $all = $true
        foreach ($p in $RequiredPatterns) {
            if ($win -notmatch $p) { $all = $false; break }
        }
        if ($all) { return $true }
    }
    return $false
}

# ---------------------------------------------------------------------------
# 哨兵自检（探针本身可信性）
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    $bad = @()
    foreach ($p in @($Script:SuitePath, $Script:AdapterPath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $isBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        if (-not $isBom) { $bad += (Split-Path -Leaf $p) }
    }
    Add-Sentinel 'S1 .ps1 均带 UTF-8 BOM（PS 5.1 中文脚本必需）' ($bad.Count -eq 0) ('缺 BOM：' + ($bad -join ', '))
}

function Test-SentinelLiterals {
    $text = Read-Utf8Text -Path $Script:SuitePath
    $missing = @()
    foreach ($lit in @('视觉稿规则门', '拒收', '警示', '不适用', 'ux-deliverable-gate')) {
        if ($text.IndexOf($lit) -lt 0) { $missing += $lit }
    }
    $adapter = Read-Utf8Text -Path $Script:AdapterPath
    foreach ($lit in @('硬规则清单', '重做预算', '不适用', '规则集版本')) {
        if ($adapter.IndexOf($lit) -lt 0) { $missing += ('适配层缺 ' + $lit) }
    }
    Add-Sentinel 'S2 关键中文字面量可读（编码完好）' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))
}

function Test-SentinelAssets {
    $ok = $true
    $detail = @()
    $readCases = Read-JsonFileResult -Path $Script:CasesPath
    if (-not $readCases.ok) {
        $ok = $false
        $detail += ('cases.json 不可解析：' + $readCases.error)
    } else {
        $cases = @($readCases.value.cases)
        $ids = @($cases | ForEach-Object { $_.id })
        if ($ids.Count -eq 0) { $ok = $false; $detail += 'cases 为空' }
        if ($ids.Count -ne @($ids | Select-Object -Unique).Count) { $ok = $false; $detail += 'TC id 重复' }
        $badEnum = @($cases | Where-Object {
            ($_.type -notin @('positive', 'negative', 'boundary', 'exception')) -or
            ($_.priority -notin @('P0', 'P1', 'P2')) -or
            ($_.status -notin @('active', 'deprecated'))
        })
        if ($badEnum.Count -gt 0) { $ok = $false; $detail += ('枚举非法：' + (($badEnum | ForEach-Object { $_.id }) -join ', ')) }
        $readIndex = Read-JsonFileResult -Path $Script:IndexPath
        if ($readIndex.ok) {
            $entry = @($readIndex.value.features | Where-Object { $_.feature -eq 'ux-mockup-gate' })
            if ($entry.Count -ne 1) {
                $ok = $false
                $detail += 'index.json 缺 ux-mockup-gate 条目'
            } elseif ([int]$entry[0].activeCount -ne $ids.Count) {
                $ok = $false
                $detail += ('index activeCount=' + $entry[0].activeCount + ' 与 cases 数 ' + $ids.Count + ' 不一致')
            }
        }
    }
    Add-Sentinel 'S3 用例资产 JSON 自检（可解析/id 唯一/枚举/计数）' $ok ($detail -join '；')
}

function Test-SentinelFixtures {
    $dir = Join-Path $PSScriptRoot 'fixtures'
    $ok = $true
    $detail = @()
    $checks = @(
        @{ file = 'clean.html'; must = @(':hover'); mustNot = @('Lorem ipsum', 'https://cdn') },
        @{ file = 'lorem.html'; must = @('Lorem ipsum'); mustNot = @() },
        @{ file = 'no-hover.html'; must = @(); mustNot = @(':hover') },
        @{ file = 'low-contrast.html'; must = @('--fg: #d4d4d4'); mustNot = @('Lorem ipsum') },
        @{ file = 'cdn.html'; must = @('https://cdn.jsdelivr.net'); mustNot = @('Lorem ipsum') },
        @{ file = 'soft-gradient.html'; must = @('linear-gradient', 'background-clip: text'); mustNot = @('Lorem ipsum') },
        @{ file = 'asset.png.b64'; must = @('iVBORw0KGgo'); mustNot = @() }
    )
    foreach ($c in $checks) {
        $p = Join-Path $dir $c.file
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { $ok = $false; $detail += ('缺 ' + $c.file); continue }
        $text = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        foreach ($m in $c.must) { if ($text.IndexOf($m) -lt 0) { $ok = $false; $detail += ($c.file + ' 缺 ' + $m) } }
        foreach ($m in $c.mustNot) { if ($text.IndexOf($m) -ge 0) { $ok = $false; $detail += ($c.file + ' 意外含 ' + $m) } }
    }
    Add-Sentinel 'S4 违规范本谱齐备且缺陷标记准确（否则行为用例是假绿）' $ok ($detail -join '；')
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelAssets
    Test-SentinelFixtures
    $bad = @($Script:Sentinel | Where-Object { -not $_.ok })
    $Script:SentinelStats = @{ total = $Script:Sentinel.Count; failed = $bad.Count }
}

# ===========================================================================
# 组 A — 门运行与结构化报告（验收 1）
# ===========================================================================
function Test-Tc401 {
    $case = Invoke-GateCase -Name 'gate-clean' -Fixture 'clean.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) {
        Skip-Tc 'TC-401' '门在稿生成后可运行并输出结构化报告' '门执行入口未交付（候选链 / RDD_UX_MOCKUP_GATE 均 miss）'
        return
    }
    $verdicts = @($case.report.rules | ForEach-Object { $_.verdict } | Where-Object { $_ })
    Assert-True ($case.report.rules.Count -gt 0 -and $verdicts.Count -eq $case.report.rules.Count -and $null -ne $case.report.verdict) `
        'TC-401 门可对一份 HTML 机械运行，输出结构化报告：整体结论 + 每条规则结论（通过/警示/拒收枚举）' `
        ('verdict={0} rules={1} 有结论条目={2}' -f $case.report.verdict, $case.report.rules.Count, $verdicts.Count)
}

function Test-Tc402 {
    $case = Invoke-GateCase -Name 'gate-locators' -Fixture 'lorem.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) {
        Skip-Tc 'TC-402' '非通过规则给出违规定位（元素/行）' '门执行入口未交付'
        return
    }
    $bad = @($case.report.rules | Where-Object { $_.verdict -ne 'pass' -and @($_.locators).Count -eq 0 })
    Assert-True ($bad.Count -eq 0 -and @($case.report.rules | Where-Object { $_.verdict -ne 'pass' }).Count -gt 0) `
        'TC-402 每个非通过结论都带违规定位（元素 / 行号，便于回传定位）' `
        ('缺定位的规则：' + (($bad | ForEach-Object { $_.id }) -join ', '))
}

function Test-Tc403 {
    $case = Invoke-GateCase -Name 'gate-lorem' -Fixture 'lorem.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-403' 'Lorem ipsum 硬拒收' '门执行入口未交付'; return }
    $finding = @(Get-GateRuleFinding -Report $case.report -Kind 'lorem')
    $rejecting = @($finding | Where-Object { $_.verdict -eq 'reject' -and @($_.locators).Count -gt 0 })
    Assert-True ($case.report.verdict -eq 'reject' -and $rejecting.Count -ge 1) `
        'TC-403 含 Lorem ipsum / 占位文案的稿 → 硬规则拒收，且违规条目带定位（验收 2/3）' `
        ('verdict={0} lorem 条目={1} 拒收条目={2}' -f $case.report.verdict, $finding.Count, $rejecting.Count)
}

function Test-Tc404 {
    $case = Invoke-GateCase -Name 'gate-nohover' -Fixture 'no-hover.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-404' '缺 hover 态硬拒收' '门执行入口未交付'; return }
    $finding = @(Get-GateRuleFinding -Report $case.report -Kind 'hover')
    $rejecting = @($finding | Where-Object { $_.verdict -eq 'reject' -and @($_.locators).Count -gt 0 })
    Assert-True ($case.report.verdict -eq 'reject' -and $rejecting.Count -ge 1) `
        'TC-404 交互元素缺 hover 态的稿 → 硬规则拒收，且带定位（验收 2/3）' `
        ('verdict={0} hover 条目={1} 拒收条目={2}' -f $case.report.verdict, $finding.Count, $rejecting.Count)
}

function Test-Tc405 {
    $case = Invoke-GateCase -Name 'gate-contrast' -Fixture 'low-contrast.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-405' '对比度不达标硬拒收' '门执行入口未交付'; return }
    $finding = @(Get-GateRuleFinding -Report $case.report -Kind 'contrast')
    $rejecting = @($finding | Where-Object { $_.verdict -eq 'reject' -and @($_.locators).Count -gt 0 })
    Assert-True ($case.report.verdict -eq 'reject' -and $rejecting.Count -ge 1) `
        'TC-405 正文对比度不达标（#d4d4d4 on #ffffff）→ 硬规则拒收，且带定位（验收 2/3）' `
        ('verdict={0} contrast 条目={1} 拒收条目={2}' -f $case.report.verdict, $finding.Count, $rejecting.Count)
}

function Test-Tc406 {
    $case = Invoke-GateCase -Name 'gate-cdn' -Fixture 'cdn.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-406' '外部 CDN 依赖硬拒收' '门执行入口未交付'; return }
    $finding = @(Get-GateRuleFinding -Report $case.report -Kind 'cdn')
    $rejecting = @($finding | Where-Object { $_.verdict -eq 'reject' -and @($_.locators).Count -gt 0 })
    Assert-True ($case.report.verdict -eq 'reject' -and $rejecting.Count -ge 1) `
        'TC-406 依赖外部 CDN（jsdelivr）的稿 → 硬规则拒收，且带定位（验收 2/3）' `
        ('verdict={0} cdn 条目={1} 拒收条目={2}' -f $case.report.verdict, $finding.Count, $rejecting.Count)
}

function Test-Tc407 {
    $case = Invoke-GateCase -Name 'gate-pass' -Fixture 'clean.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-407' '合规稿全通过' '门执行入口未交付'; return }
    $missingPass = @()
    foreach ($kind in @('lorem', 'hover', 'contrast', 'cdn')) {
        $finding = @(Get-GateRuleFinding -Report $case.report -Kind $kind)
        if ($finding.Count -eq 0 -or @($finding | Where-Object { $_.verdict -eq 'pass' }).Count -eq 0) { $missingPass += $kind }
    }
    Assert-True ($case.report.verdict -ne 'reject' -and $case.report.counts.reject -eq 0 -and $missingPass.Count -eq 0) `
        'TC-407 合规稿（真实文案 / hover 态 / 达标对比度 / 无 CDN）→ 四类硬规则均判通过，整体不拒收（验收 1）' `
        ('verdict={0} reject={1} 未判通过的硬规则：{2}' -f $case.report.verdict, $case.report.counts.reject, ($missingPass -join ', '))
}

# ===========================================================================
# 组 B — 硬规则清单真相源（验收 2）
# ===========================================================================
function Test-Tc408 {
    $ruleSet = Get-MockupRuleSet -Root $Script:RepoRoot
    if (-not $ruleSet.available) {
        Skip-Tc 'TC-408' '硬规则清单显式落盘且覆盖四类' '硬规则清单未交付（候选链 miss：未找到静态 rules.json）'
        return
    }
    $cov = Get-HardRuleCoverage -RuleSet $ruleSet
    $missing = @(@('lorem', 'hover', 'contrast', 'cdn') | Where-Object { -not $cov[$_] })
    Assert-True ($ruleSet.rules.Count -gt 0 -and $missing.Count -eq 0) `
        'TC-408 硬规则清单显式落盘（静态文件），至少覆盖 Lorem/占位、缺 hover、对比度、外部 CDN 四类（验收 2）' `
        ('规则数={0} 缺类：{1}' -f $ruleSet.rules.Count, ($missing -join ', '))
}

function Test-Tc409 {
    $ruleSet = Get-MockupRuleSet -Root $Script:RepoRoot
    if (-not $ruleSet.available) {
        Skip-Tc 'TC-409' '清单为维护期静态数据且可审计' '硬规则清单未交付'
        return
    }
    $ruleSet2 = Get-MockupRuleSet -Root $Script:RepoRoot
    $ext = Get-RuleSetPathExtension -RuleSet $ruleSet
    $staticData = ($ext -in @('.json', '.md', '.yaml', '.yml'))
    $missingMeta = @()
    if ([string]::IsNullOrWhiteSpace($ruleSet.version)) { $missingMeta += '规则集版本' }
    if (-not $ruleSet.reviewed) { $missingMeta += '人工审阅元数据' }
    $sig1 = Get-RuleSetSignature -RuleSet $ruleSet
    $sig2 = Get-RuleSetSignature -RuleSet $ruleSet2
    Assert-True ($staticData -and $missingMeta.Count -eq 0 -and $sig1 -eq $sig2) `
        'TC-409 清单是静态数据文件（非运行时 LLM 判定）、带人工审阅元数据与规则集版本，两次读取逐条一致（验收 2/7）' `
        ('扩展名={0} 缺元数据={1} 签名一致={2}' -f $ext, ($missingMeta -join ', '), ($sig1 -eq $sig2))
}

# ===========================================================================
# 组 C — 分级处置：拒收 / 重做 ≤1 / 升级用户 / 软规则仅警示（验收 3/4）
# ===========================================================================
function Test-Tc410 {
    $case = Invoke-GateCase -Name 'gate-redo' -Fixture 'lorem.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-410' '拒收报告可回传重做' '门执行入口未交付'; return }
    $violations = @($case.report.rules | Where-Object { $_.verdict -eq 'reject' })
    $incomplete = @($violations | Where-Object { [string]::IsNullOrWhiteSpace($_.id) -or @($_.locators).Count -eq 0 })
    $budgetOk = ($null -eq $case.report.redo.max) -or ([int]$case.report.redo.max -le 1)
    Assert-True ($case.report.verdict -eq 'reject' -and $violations.Count -ge 1 -and $incomplete.Count -eq 0 -and $budgetOk) `
        'TC-410 拒收结论携带可回传子代理的违规报告（规则 id + 定位）；重做预算字段若存在则 ≤1 次（验收 3）' `
        ('违规数={0} 缺 id/定位={1} redo.max={2}' -f $violations.Count, $incomplete.Count, $case.report.redo.max)
}

function Test-Tc411 {
    $ruleSet = Get-MockupRuleSet -Root $Script:RepoRoot
    $gate = Get-MockupGateEntry -Root $Script:RepoRoot
    if (-not $gate) { Skip-Tc 'TC-411' '仍违规升级用户（不静默放行）' '门执行入口未交付'; return }
    $docs = Get-FlowDocTexts
    $hay = (@($docs.Values)) -join "`n"
    $retry = Test-GateDocWindow -Text $hay -GatePattern '规则门|ux-mockup-gate|mockup-rule-gate' `
        -RequiredPatterns @('重做|重生成|redo', '≤\s*1|最多\s*1|1\s*次|一次', 'ask_user_question|升级用户|用户裁决', '(?<!不)拒收')
    Assert-True $retry `
        'TC-411 流程接线：硬规则重做 ≤1 次，仍违规升级用户（ask_user_question 或等价），不静默放行（验收 3）' `
        ('门附近上下文未同时出现「拒收 / 重做 / ≤1 / 升级用户」（规则集可用={0}）' -f $ruleSet.available)
}

function Test-Tc412 {
    $ruleSet = Get-MockupRuleSet -Root $Script:RepoRoot
    $case = Invoke-GateCase -Name 'gate-soft' -Fixture 'soft-gradient.html' -State 'on'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-412' '软规则违规仅警示' '门执行入口未交付'; return }
    if ($ruleSet.available -and @($ruleSet.rules | Where-Object { $_.severity -eq 'soft' }).Count -eq 0) {
        Skip-Tc 'TC-412' '软规则违规仅警示' '规则清单未声明任何软规则（无法机械制造软违规）'
        return
    }
    $soft = @(Get-SoftGradientFinding -Report $case.report)
    $noLocator = @($soft | Where-Object { $_.verdict -eq 'warn' -and @($_.locators).Count -eq 0 })
    Assert-True ($case.report.verdict -ne 'reject' -and $soft.Count -ge 1 -and $noLocator.Count -eq 0) `
        'TC-412 软规则违规（渐变文字）→ 仅警示不拒收，报告随稿附上且带定位（验收 4）' `
        ('verdict={0} 软规则条目={1} 缺定位={2}' -f $case.report.verdict, $soft.Count, $noLocator.Count)
}

# ===========================================================================
# 组 D — 策略 off / 未初始化：零拒收零重做（验收 5 / R12 / 判据 1）
# ===========================================================================
function Test-Tc413 {
    $case = Invoke-GateCase -Name 'gate-off' -Fixture 'lorem.html' -State 'off'
    if (-not $case.run.available) { Skip-Tc 'TC-413' 'off 态门不拒收不重做' '门执行入口未交付'; return }
    if (-not $case.report) {
        Assert-True $false 'TC-413 off 态门不拒收不重做' ('off 态门未产出报告且退出码=' + $case.run.exit)
        return
    }
    Assert-True ($case.report.verdict -ne 'reject' -and $case.report.counts.reject -eq 0 -and $case.run.exit -eq 0) `
        'TC-413 策略 off 态：违规稿不被拒收、不触发重做、退出 0（默认关闭 = 现状零改动，验收 5）' `
        ('verdict={0} reject={1} exit={2}' -f $case.report.verdict, $case.report.counts.reject, $case.run.exit)
}

function Test-Tc414 {
    $case = Invoke-GateCase -Name 'gate-off-warn' -Fixture 'lorem.html' -State 'off'
    if (-not $case.run.available -or -not $case.report) { Skip-Tc 'TC-414' 'off 态警示级默认运行' '门执行入口未交付'; return }
    $warn = $case.report.counts.warn
    $warnRule = @($case.report.rules | Where-Object { $_.verdict -eq 'warn' }).Count
    Assert-True ($warn -ge 1 -or $warnRule -ge 1) `
        'TC-414 off 态警示级默认运行：违规稿仍产出警示级结论（供旧路径基线对照，验收 5）' `
        ('warn={0} 警示条目={1} verdict={2}' -f $warn, $warnRule, $case.report.verdict)
}

function Test-Tc415 {
    $case = Invoke-GateCase -Name 'gate-uninit' -Fixture 'lorem.html' -State 'uninitialized'
    if (-not $case.run.available) { Skip-Tc 'TC-415' '未初始化态视同 off' '门执行入口未交付'; return }
    if (-not $case.report) {
        Assert-True ($case.run.exit -eq 0) 'TC-415 未初始化态（无配置行）视同 off：不拒收、不报错' ('exit=' + $case.run.exit)
        return
    }
    Assert-True ($case.report.verdict -ne 'reject' -and $case.run.exit -eq 0) `
        'TC-415 未初始化态（无策略配置行）视同 off：门不拒收、不重做、不报错（R12 / 判据 1）' `
        ('verdict={0} exit={1}' -f $case.report.verdict, $case.run.exit)
}

# ===========================================================================
# 组 E — 边界：image 素材不适用（需求边界与异常）
# ===========================================================================
function Test-Tc416 {
    $root = New-ArchiveRoot -Name 'gate-image' -State 'on'
    $target = Add-ImageMaterial -Root $root -Name 'material.png'
    $run = Invoke-MockupGate -Root $root -Target $target -State 'on'
    if (-not $run.available) { Skip-Tc 'TC-416' 'image 素材不适用声明' '门执行入口未交付'; return }
    $report = $null
    if ($run.report) { $report = ConvertFrom-GateReport -Json $run.report }
    if (-not $report) {
        Assert-True $false 'TC-416 image 素材→门跳过并在报告声明不适用' ('未产出报告，exit=' + $run.exit)
        return
    }
    $declared = (($report.applicable -eq $false) -or (-not [string]::IsNullOrWhiteSpace($report.notApplicable)) -or $report.skipped)
    Assert-True ($declared -and $report.verdict -ne 'reject') `
        'TC-416 image 素材不适用：门跳过并在报告中声明「不适用」，不得误报拒收（需求边界与异常）' `
        ('applicable={0} 声明={1} verdict={2}' -f $report.applicable, $report.notApplicable, $report.verdict)
}

# ===========================================================================
# 组 F — 留痕（验收 7）与两门关系（验收 6）
# ===========================================================================
function Test-Tc417 {
    $ruleSet = Get-MockupRuleSet -Root $Script:RepoRoot
    $root = New-ArchiveRoot -Name 'gate-trace' -State 'on'
    $target = Add-TargetFixture -Root $root -FixtureName 'clean.html'
    $manifest = New-TraceManifest -Root $root -VariantFile 'clean.html'
    $run = Invoke-MockupGate -Root $root -Target $target -State 'on' -Manifest $manifest
    if (-not $run.available) { Skip-Tc 'TC-417' '门结论与规则集版本写入留痕' '门执行入口未交付'; return }
    $report = $null
    if ($run.report) { $report = ConvertFrom-GateReport -Json $run.report }
    $versionInReport = ($report -and -not [string]::IsNullOrWhiteSpace($report.rulesetVersion))
    $trace = Get-ManifestTrace -Path $manifest
    if ($trace.ok) {
        Assert-True $versionInReport `
            'TC-417 门结论与所用规则集版本写入留痕（manifest 留痕区含 verdict + ruleset_version；字段可选、向后兼容，验收 7）' `
            ('manifest 留痕=ok；规则集版本：{0}' -f $report.rulesetVersion)
        return
    }
    $docs = Get-FlowDocTexts
    $hay = (@($docs.Values)) -join "`n"
    $docDeclared = Test-GateDocWindow -Text $hay -GatePattern '规则门|ux-mockup-gate|mockup-rule-gate' `
        -RequiredPatterns @('manifest', '门结论|gate', 'ruleset_version|规则集版本')
    Assert-True ($versionInReport -and $docDeclared) `
        'TC-417 门结论与所用规则集版本写入留痕：报告携带规则集版本，且留痕落点（manifest 字段或等价文档约定）明确（验收 7）' `
        ('报告版本={0} manifest 留痕={1} 文档声明={2}' -f $report.rulesetVersion, $trace.ok, $docDeclared)
}

function Test-Tc418 {
    $facts = Get-UxDeliverableGateFacts
    $domainDisjoint = ($facts.exists -and @($facts.visualHits).Count -eq 0)
    Assert-True $domainDisjoint `
        'TC-418 与现有 ux-deliverable-gate 判定域不重叠：附件完备/定稿索引门不重复判定视觉硬规则（同一稿不会两套结论打架）' `
        ('UX 门存在={0} 视觉规则命中={1}' -f $facts.exists, (@($facts.visualHits) -join ', '))
    $gate = Get-MockupGateEntry -Root $Script:RepoRoot
    if ($gate) {
        $docs = Get-FlowDocTexts
        $hay = (@($docs.Values)) -join "`n"
        $relation = Test-GateDocWindow -Text $hay -GatePattern 'ux-deliverable-gate' -RequiredPatterns @('合并|并列|替换|关系')
        Assert-True $relation `
            'TC-418b 新门与 ux-deliverable-gate 的关系（合并/并列/替换）在流程文档中显式声明（验收 6）' `
            ('ux-deliverable-gate 附近未声明两门关系（门已存在：{0}）' -f $gate)
    }
}

# ===========================================================================
# 组 G — 生成后自动运行的接线锚（验收 1 / 判据 3）
# ===========================================================================
function Test-Tc419 {
    $gate = Get-MockupGateEntry -Root $Script:RepoRoot
    if (-not $gate) { Skip-Tc 'TC-419' '门在稿生成后自动运行' '门执行入口未交付'; return }
    $docs = Get-FlowDocTexts
    $docText = $docs['rdd-ux\references\mockup-generation.md']
    $skillText = $docs['rdd-ux\SKILL.md']
    $hay = $docText + "`n" + $skillText
    $wired = Test-GateDocWindow -Text $hay -GatePattern 'ux-mockup-gate|mockup-rule-gate|规则门' `
        -RequiredPatterns @('汇聚|生成后|稿生成后', '(?<!不)拒收', '重做|重生成', '运行|执行|调用')
    Assert-True $wired `
        'TC-419 门接入 fork-join 汇聚环节：稿生成后自动运行 → 拒收 → 携报告重做 → 升级用户的链路在流程文档可见（验收 1/3）' `
        '门附近上下文未同时出现「汇聚/生成后 + 运行 + 拒收 + 重做」'
}

function Test-Tc420 {
    $gate = Get-MockupGateEntry -Root $Script:RepoRoot
    if (-not $gate) { Skip-Tc 'TC-420' '自动重做计入 #2 成本预算' '门执行入口未交付'; return }
    $case = Invoke-GateCase -Name 'gate-budget' -Fixture 'lorem.html' -State 'on'
    $report = $case.report
    $budgetExposed = ($report -and ($null -ne $report.redo.max -or $null -ne $report.redo.attempt))
    if ($budgetExposed) {
        Assert-True ([int]$report.redo.max -le 1) `
            'TC-420 自动重做预算暴露为机械字段（attempt/max ≤1），供 #2 成本预算核算（需求边界：重做计入成本）' `
            ('redo.max={0} attempt={1}' -f $report.redo.max, $report.redo.attempt)
        return
    }
    $docs = Get-FlowDocTexts
    $hay = (@($docs.Values)) -join "`n"
    $declared = Test-GateDocWindow -Text $hay -GatePattern '规则门|ux-mockup-gate|mockup-rule-gate' -RequiredPatterns @('成本', '重做|重生成')
    Assert-True $declared `
        'TC-420 自动重做计入 #2 成本预算：门报告或流程文档声明重做计入成本（需求边界）' `
        '报告未暴露重做预算字段，门附近上下文也未声明重做计入成本预算'
}

# ===========================================================================
# 组 H — 两门单向引用（验收 6 · 验证期补强：G5 机械锚）
# ===========================================================================
function New-G5Fixture {
    param([string]$Name, [string]$State, [string]$Verdict, [string]$Resolution)
    $root = Join-Path $Script:Work $Name
    $dir = Join-Path $root 'design\mockups'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $html = Join-Path $dir 'final.html'
    Write-Utf8Text -Path $html -Text '<!DOCTYPE html><html><body><h1>定稿</h1></body></html>'
    $sidecar = [ordered]@{
        policy = [ordered]@{ state = $State }
        rounds = @([ordered]@{ round = 1; trigger = 'initial'; verdict = $Verdict })
        rules  = @([ordered]@{ id = 'gate/H-01'; verdict = $Verdict })
        final  = [ordered]@{ verdict = $Verdict; resolution = $Resolution }
    }
    Write-Utf8Text -Path ($html + '.gate.json') -Text ($sidecar | ConvertTo-Json -Depth 8)
    $indexPath = Join-Path $dir 'final-index.json'
    $body = [ordered]@{ mockups = @([ordered]@{ file = 'design/mockups/final.html'; title = '定稿' }) }
    Write-Utf8Text -Path $indexPath -Text ($body | ConvertTo-Json -Depth 6)
    return @{ root = $root; indexPath = $indexPath }
}

function Test-Tc421 {
    $bridge = Join-Path $Script:RepoRoot 'rdd-engine\scripts\delivery-bridge.ps1'
    $harness = Get-ArchiveGateHarnessText -BridgePath $bridge -FunctionNames $Script:G5FunctionNames
    if (-not $harness) {
        Skip-Tc 'TC-421' '交付门 G5 单向引用：两门对同一稿只有一套结论' 'delivery-bridge.ps1 未含 G5 函数（未交付）'
        return
    }
    $rejectCase = New-G5Fixture -Name 'g5-reject' -State 'on' -Verdict 'reject' -Resolution ''
    $r1 = Get-RuleGateG5Problems -ArchiveRoot $rejectCase.root -FinalIndexPath $rejectCase.indexPath
    $withId = @($r1.problems | Where-Object { $_ -match 'gate/H-01' })
    Assert-True ($r1.problems.Count -ge 1 -and $withId.Count -ge 1) `
        'TC-421 on 态未裁决拒收的定稿条目在交付门被拒（附规则 ID）——两门单向引用，交付门对规则无二次判定（验收 6）' `
        ('problems=' + $r1.problems.Count + '：' + ($r1.problems -join ' ; '))
    $acceptedCase = New-G5Fixture -Name 'g5-accepted' -State 'on' -Verdict 'reject' -Resolution 'accepted'
    $r2 = Get-RuleGateG5Problems -ArchiveRoot $acceptedCase.root -FinalIndexPath $acceptedCase.indexPath
    $offCase = New-G5Fixture -Name 'g5-off' -State 'off' -Verdict 'warn' -Resolution ''
    $r3 = Get-RuleGateG5Problems -ArchiveRoot $offCase.root -FinalIndexPath $offCase.indexPath
    Assert-True ($r2.problems.Count -eq 0 -and $r3.problems.Count -eq 0) `
        'TC-421b 已 SetResolution accepted → 放行；off 态 sidecar → 零残留不拒（同一稿不会拿到两套矛盾结论）' `
        ('accepted problems=' + $r2.problems.Count + '；off problems=' + $r3.problems.Count)
}

# ===========================================================================
# 主流程
# ===========================================================================
Write-Output ('MODE: {0}（工作根 {1}）' -f $Script:Mode, $Script:Work)
Write-Output ''

Invoke-Sentinels
$sentinelResult = $Script:SentinelStats
Write-Output ''

& Test-Tc418
if ($Script:Mode -eq 'full') {
    foreach ($fn in @(
        'Test-Tc401', 'Test-Tc402', 'Test-Tc403', 'Test-Tc404', 'Test-Tc405', 'Test-Tc406', 'Test-Tc407',
        'Test-Tc408', 'Test-Tc409', 'Test-Tc410', 'Test-Tc411', 'Test-Tc412', 'Test-Tc413', 'Test-Tc414',
        'Test-Tc415', 'Test-Tc416', 'Test-Tc417', 'Test-Tc419', 'Test-Tc420', 'Test-Tc421'
    )) { & $fn }
}

# ---------------------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------------------
$total = $Script:Results.Count + $Script:Skipped.Count
$failed = @($Script:Results | Where-Object { -not $_.ok })
$passed = @($Script:Results | Where-Object { $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2} skipped={3}' -f $total, $passed.Count, $failed.Count, $Script:Skipped.Count)
Write-Output ('SENTINEL total={0} failed={1}' -f $sentinelResult.total, $sentinelResult.failed)
if ($Script:Skipped.Count -gt 0) {
    Write-Output ('SKIPPED（待 DEV 交付，同命令复跑自动激活）：' + (($Script:Skipped | ForEach-Object { $_.id }) -join ', '))
}
if ($failed.Count -gt 0) {
    Write-Output ('FAILED：' + (($failed | ForEach-Object { $_.name }) -join ' | '))
    exit 1
}
if ($sentinelResult.failed -gt 0) {
    Write-Output 'FAILED：哨兵自检不通过（探针本身不可信，先修资产/编码再谈功能）'
    exit 1
}
Write-Output 'RESULT: GREEN（无失败）'