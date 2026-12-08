#Requires -Version 5.1
<#
.SYNOPSIS
  ux-mockup-gate 测试适配层——隔离「实现形态」，让测试主体在 DEV 交付前可跑、交付后零改动绑定。

.DESCRIPTION
  本文件是本功能测试与实现之间的**唯一形态耦合点**。测试主体
  （ux-mockup-gate-qa-verify.ps1）只调用下面的函数，不直接摸路径 / 键名 / CLI 形态：

    Get-MockupGateEntry        门执行入口探测（候选链 / RDD_UX_MOCKUP_GATE）
    Invoke-MockupGate          在隔离归档根上对一份稿运行门（状态由 fixture 策略决定）
    ConvertFrom-GateReport     结构化报告归一化（逐规则结论 / 定位 / 规则集版本 / 重做预算）
    Get-GateRuleFinding        按规则种类（lorem / hover / contrast / cdn）取结论条目
    Get-MockupRuleSet          硬规则清单真相源（静态落盘 + 人工审阅元数据）
    Get-HardRuleCoverage       四条必备硬规则是否各有条目
    Get-RuleSetSignature       清单签名（两次读取一致 = 非运行时 LLM 判定）
    Get-UxDeliverableGateFacts 现有 ux-deliverable-gate 的判定域（验收 6 不矛盾的机械锚）
    Get-FlowDocTexts           生成后汇聚段的流程文档文本（自动运行 / 重做 ≤1 / 升级用户接线锚）
    New-ArchiveRoot            隔离归档根（策略行 off / on / 未初始化 + 规则清单副本）
    Add-TargetFixture          把违规范本放进隔离归档的 design/mockups/
    Add-ImageMaterial          image 素材夹具（边界：不适用声明）
    New-TraceManifest          对比页 manifest 夹具（验收 7 留痕落点）
    Get-ManifestTrace          校验门结论 + 规则集版本是否写入留痕

  需求侧契约（requirements/mockup-rule-gate.md 验收 1–7 + overview 整体验收判据 3，
  以及 .rdd/changes/archive/2026-12-07-ux-design-skill-injection/report/architecture-conventions.md
  「#4 规则门」段）只说「行为」，不说实现形态；CTO 定执行器落位 / 报告 schema / CLI 形态后，
  验证会话只改本文件的候选链或经环境变量绑定真实入口，测试主体零改动：

    1) 环境变量 RDD_UX_MOCKUP_GATE 指向门执行脚本（.ps1）；RDD_UX_MOCKUP_RULES 指向规则清单
    2) 实现落在下方候选路径链的任一位（命中即用）
    3) （无实现时）一律返回 available=$false，测试主体按「待 DEV 交付」skip，不计失败

  约定语义（实现侧应对齐，命名差异由本文件映射层适配）：
    - 门在稿生成后**可机械运行**：接受一份 HTML（或 image 素材）路径，输出**结构化报告**；
      每条规则给出 通过 / 警示 / 拒收 结论，非通过项带违规定位（元素 / 行）。
    - 硬规则清单**显式落盘**为静态数据（JSON/MD），至少含 lorem 占位文案、缺 hover 态、
      对比度不达标、外部 CDN 依赖四类；清单带人工审阅元数据，增删不得由运行时 LLM 判定。
    - 硬规则违规 → 拒收；拒收结论携带可回传子代理的违规报告（规则 id + 定位），
      重做预算 ≤1 次；仍违规 → 升级用户（ask_user_question 或等价），不静默放行。
    - 软规则违规 → 仅警示，不阻塞定稿。
    - 策略 off / 未初始化：门不拒收、不重做；警示级默认运行用于采集基线（AC 5 / R12）。
    - image 素材不适用：门跳过并在报告中声明「不适用」。
    - 门结论与规则集版本写入留痕（manifest 留痕区，字段可选、向后兼容）。

  本文件不写仓库任何位置；夹具只落 %TEMP% 一次性根（零真仓污染）。
#>

$ErrorActionPreference = 'Stop'

# 框架仓根（本文件位于 <RepoRoot>/.rdd/tests/ux-mockup-gate/）。
$Script:RepoRoot = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
$Script:FixtureDir = Join-Path $PSScriptRoot 'fixtures'
$Script:Work = Join-Path $env:TEMP ('ux-mockup-gate-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
if (-not (Test-Path -LiteralPath $Script:Work)) { New-Item -ItemType Directory -Path $Script:Work -Force | Out-Null }

# ---------------------------------------------------------------------------
# 候选链（验证会话只需改这里）
# ---------------------------------------------------------------------------
$Script:GateCandidatePaths = @(
    'rdd-engine\scripts\ux-mockup-rule-gate.ps1',
    'rdd-engine\scripts\ux-mockup-gate.ps1',
    'rdd-engine\scripts\mockup-rule-gate.ps1',
    'rdd-engine\scripts\ux-rule-gate.ps1',
    'rdd-engine\scripts\mockup-gate.ps1',
    'rdd-ux\scripts\ux-mockup-gate.ps1',
    'rdd-ux\scripts\mockup-gate.ps1',
    'rdd-ux\scripts\ux-rule-gate.ps1'
)

$Script:RuleSetCandidatePaths = @(
    'rdd-ux\references\design-skills\mockup-rule-gate.json',
    'rdd-ux\references\mockup-gate\rules.json',
    'rdd-ux\references\mockup-gate\hard-rules.json',
    'rdd-ux\references\design-skills\mockup-rules.json',
    'rdd-ux\references\design-skills\hard-rules.json',
    'rdd-ux\references\mockup-rules.json',
    'rdd-engine\references\mockup-gate\rules.json',
    'rdd-engine\references\mockup-rules.json'
)

# 硬规则四类的识别词（清单文本 / 报告条目文本均可命中）
$Script:HardRuleKinds = @{
    'lorem'    = '\blorem\b|\bipsum\b|placeholder|占位'
    'hover'    = 'hover|悬停|交互态'
    'contrast' = 'contrast|对比度|WCAG'
    'cdn'      = 'cdn|external|外链|远程|unpkg|jsdelivr|第三方'
}

# ---------------------------------------------------------------------------
# 通用工具
# ---------------------------------------------------------------------------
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

function Read-Utf8Text {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8Text {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $Text, $enc)
}

function Read-JsonFileResult {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{ ok = $false; value = $null; error = ('missing: ' + $Path) }
    }
    $text = Read-Utf8Text -Path $Path
    if ($text.Length -gt 0 -and [int]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    try { return @{ ok = $true; value = ($text | ConvertFrom-Json); error = '' } }
    catch { return @{ ok = $false; value = $null; error = $_.Exception.Message } }
}

function Get-FirstExistingPath {
    param([string]$Root, [string[]]$RelPaths)
    foreach ($rel in $RelPaths) {
        if (-not [string]::IsNullOrWhiteSpace($Root)) {
            $p = Join-Path $Root $rel
            if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
        }
        $p2 = Join-Path $Script:RepoRoot $rel
        if (Test-Path -LiteralPath $p2 -PathType Leaf) { return $p2 }
    }
    return $null
}

function ConvertFrom-JsonLoose {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $start = $Text.IndexOf('{')
    $end = $Text.LastIndexOf('}')
    if ($start -lt 0 -or $end -le $start) { return $null }
    $slice = $Text.Substring($start, $end - $start + 1)
    try { return ($slice | ConvertFrom-Json) } catch { return $null }
}

# ---------------------------------------------------------------------------
# 子进程驱动（环境隔离：HOME / USERPROFILE / DSH_HOME 指回临时根）
# ---------------------------------------------------------------------------
function Invoke-ChildPowerShell {
    param([string]$ScriptPath, [string[]]$ArgList, [string]$WorkDir, [hashtable]$Environment)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    foreach ($a in $ArgList) {
        $argLine += ' '
        if ([string]$a -match '\s') { $argLine += '"' + [string]$a + '"' } else { $argLine += [string]$a }
    }
    $psi.Arguments = $argLine
    $psi.WorkingDirectory = $WorkDir
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.EnvironmentVariables['RDD_PROJECT_ROOT'] = $WorkDir
    $psi.EnvironmentVariables['HOME'] = $WorkDir
    $psi.EnvironmentVariables['USERPROFILE'] = $WorkDir
    $psi.EnvironmentVariables['XDG_CONFIG_HOME'] = (Join-Path $WorkDir '.xdg-config')
    $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = (Join-Path $WorkDir '.claude-config')
    if ($Environment) {
        foreach ($k in @($Environment.Keys)) {
            if ([string]::IsNullOrEmpty([string]$Environment[$k])) {
                [void]$psi.EnvironmentVariables.Remove($k)
            } else {
                $psi.EnvironmentVariables[$k] = [string]$Environment[$k]
            }
        }
    }

    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    $finished = $proc.WaitForExit(30000)
    if (-not $finished) { try { $proc.Kill() } catch { } }
    $text = $out + "`n" + $err
    return @{
        exit       = $(if ($finished) { $proc.ExitCode } else { -1 })
        stdout     = $out
        stderr     = $err
        text       = $text
        timedOut   = (-not $finished)
        bindFailed = ($text -match 'ParameterBindingException|A parameter cannot be found|无法找到接受参数|不接受位置参数')
    }
}

# ---------------------------------------------------------------------------
# 隔离归档根（策略三态 + 规则清单副本 + design/mockups/）
# ---------------------------------------------------------------------------
function Set-GatePolicyFixture {
    param([string]$Root, [string]$State)
    if ([string]::IsNullOrWhiteSpace($State) -or $State -eq 'uninitialized') { return }
    $repoPolicy = Join-Path $Script:RepoRoot '.rdd\design-skills\policy.json'
    $policy = $null
    if (Test-Path -LiteralPath $repoPolicy -PathType Leaf) {
        $read = Read-JsonFileResult -Path $repoPolicy
        if ($read.ok -and $read.value) { $policy = $read.value }
    }
    if (-not $policy) {
        $policy = [ordered]@{ '$schema' = 'ux-design-skill-policy'; mode = $State }
    } else {
        $policy | Add-Member -NotePropertyName 'mode' -NotePropertyValue $State -Force
    }
    Write-Utf8Text -Path (Join-Path $Root '.rdd\design-skills\policy.json') -Text ($policy | ConvertTo-Json -Depth 10)
}

function New-ArchiveRoot {
    param([string]$Name, [string]$State = '')
    $root = Join-Path $Script:Work $Name
    foreach ($sub in @('.rdd\design-skills', 'design\mockups', '.rdd\mockup-gate')) {
        New-Item -ItemType Directory -Path (Join-Path $root $sub) -Force | Out-Null
    }
    foreach ($rel in $Script:RuleSetCandidatePaths) {
        $src = Join-Path $Script:RepoRoot $rel
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            $dst = Join-Path $root $rel
            New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
    }
    # on 态 Resolve 会 fail-loud 检查四 skill 就位（#1 验收 1）：隔离根需自带各自 SKILL.md 入口。
    foreach ($skill in @('frontend-design', 'impeccable', 'ui-ux-pro-max', 'apple-design')) {
        $srcEntry = Join-Path $Script:RepoRoot ('.rdd\design-skills\installed\' + $skill + '\SKILL.md')
        if (Test-Path -LiteralPath $srcEntry -PathType Leaf) {
            $dstDir = Join-Path $root ('.rdd\design-skills\installed\' + $skill)
            New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
            Copy-Item -LiteralPath $srcEntry -Destination (Join-Path $dstDir 'SKILL.md') -Force
        }
    }
    Set-GatePolicyFixture -Root $root -State $State
    return $root
}

function Add-TargetFixture {
    param([string]$Root, [string]$FixtureName, [string]$TargetName = '')
    if ([string]::IsNullOrWhiteSpace($TargetName)) { $TargetName = $FixtureName }
    $src = Join-Path $Script:FixtureDir $FixtureName
    $dst = Join-Path $Root ('design\mockups\' + $TargetName)
    Copy-Item -LiteralPath $src -Destination $dst -Force
    return $dst
}

function Add-ImageMaterial {
    param([string]$Root, [string]$Name = 'material.png')
    $b64 = (Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'asset.png.b64')).Trim()
    $dst = Join-Path $Root ('design\mockups\' + $Name)
    [System.IO.File]::WriteAllBytes($dst, [System.Convert]::FromBase64String($b64))
    return $dst
}

function New-TraceManifest {
    param([string]$Root, [string]$VariantFile)
    $body = [ordered]@{
        title    = 'QA 夹具对比'
        hint     = ''
        variants = @([ordered]@{ id = 'a'; name = 'A · 夹具'; desc = 'QA 夹具'; type = 'html'; src = $VariantFile; focus = 'fixture'; base = '' })
    }
    $path = Join-Path $Root 'design\mockups\manifest.json'
    Write-Utf8Text -Path $path -Text ($body | ConvertTo-Json -Depth 6)
    return $path
}

# ---------------------------------------------------------------------------
# 门执行入口 + 调用（多参数形态尝试；实现缺席时 available=$false）
# ---------------------------------------------------------------------------
function Get-MockupGateEntry {
    param([string]$Root)
    $envPath = $env:RDD_UX_MOCKUP_GATE
    if (-not [string]::IsNullOrWhiteSpace($envPath) -and (Test-Path -LiteralPath $envPath -PathType Leaf)) { return $envPath }
    return (Get-FirstExistingPath -Root $Root -RelPaths $Script:GateCandidatePaths)
}

function New-GateArgAttempts {
    param([string]$Root, [string]$Target, [string]$State, [string]$Manifest)
    $sets = @()
    if (-not [string]::IsNullOrWhiteSpace($Manifest)) {
        $sets += , @('-Root', $Root, '-Html', $Target, '-Manifest', $Manifest, '-Json')
        $sets += , @('-Root', $Root, '-Input', $Target, '-Manifest', $Manifest, '-Json')
        $sets += , @('-Root', $Root, '-Path', $Target, '-Manifest', $Manifest, '-Json')
        $sets += , @('-Html', $Target, '-Manifest', $Manifest, '-Json')
    }
    if (-not [string]::IsNullOrWhiteSpace($State)) {
        $sets += , @('-Root', $Root, '-State', $State, '-Html', $Target, '-Json')
        $sets += , @('-Root', $Root, '-State', $State, '-Path', $Target, '-Json')
        $sets += , @('-Html', $Target, '-State', $State, '-Json')
    }
    $sets += , @('-Root', $Root, '-Html', $Target, '-Json')
    $sets += , @('-Root', $Root, '-Input', $Target, '-Json')
    $sets += , @('-Root', $Root, '-Path', $Target, '-Json')
    $sets += , @('-Html', $Target, '-Json')
    $sets += , @('-Path', $Target, '-Json')
    return $sets
}

function Get-GateSidecarReport {
    param([string]$TargetPath, [datetime]$Since)
    $dir = Split-Path -Parent $TargetPath
    $leaf = Split-Path -Leaf $TargetPath
    $names = @(($leaf + '.gate.json'), ($leaf + '.report.json'), 'gate-report.json', 'mockup-gate.json')
    $best = $null
    foreach ($n in $names) {
        $p = Join-Path $dir $n
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        $read = Read-JsonFileResult -Path $p
        if (-not $read.ok) { continue }
        if (-not $best -or (Get-Item -LiteralPath $p).LastWriteTime -ge $best.time) {
            $best = @{ time = (Get-Item -LiteralPath $p).LastWriteTime; value = $read.value }
        }
    }
    if ($best) { return $best.value }
    return $null
}

function Invoke-MockupGate {
    param([string]$Root, [string]$Target, [string]$State = '', [string]$Manifest = '')
    $entry = Get-MockupGateEntry -Root $Root
    if (-not $entry) {
        return @{ available = $false; exit = $null; text = ''; report = $null; script = $null; args = $null }
    }
    $envs = @{ RDD_PROJECT_ROOT = $Root }
    foreach ($argSet in (New-GateArgAttempts -Root $Root -Target $Target -State $State -Manifest $Manifest)) {
        $since = Get-Date
        $r = Invoke-ChildPowerShell -ScriptPath $entry -ArgList $argSet -WorkDir $Root -Environment $envs
        if ($r.bindFailed -or $r.timedOut) { continue }
        $json = ConvertFrom-JsonLoose -Text $r.stdout
        if (-not $json) { $json = Get-GateSidecarReport -TargetPath $Target -Since $since }
        return @{ available = $true; exit = $r.exit; text = $r.text; report = $json; script = $entry; args = ($argSet -join ' ') }
    }
    return @{ available = $false; exit = $null; text = ''; report = $null; script = $entry; args = $null }
}

# ---------------------------------------------------------------------------
# 报告归一化（逐规则结论 / 定位 / 规则集版本 / 重做预算 / 不适用声明）
# ---------------------------------------------------------------------------
function ConvertTo-GateVerdict {
    param($Raw)
    if ($null -eq $Raw) { return $null }
    $t = ([string]$Raw).Trim().ToLowerInvariant()
    if ($t -match 'reject|blocked|block$|violation|拒收|驳回|拦截|不通过') { return 'reject' }
    if ($t -match 'warn|警示|提醒|advisory') { return 'warn' }
    if ($t -match 'skip|skipped|不适用|跳过|n/a|^na$') { return 'skip' }
    if ($t -match 'pass|ok|success|通过|适用') { return 'pass' }
    return $t
}

function Format-GateLocator {
    param($Item)
    if ($null -eq $Item) { return '' }
    if ($Item -is [string]) { return $Item }
    $parts = @()
    foreach ($k in @('line', 'lines', 'row', 'element', 'selector', 'locator', 'file', 'path', 'snippet', 'reason', 'message')) {
        $v = Get-PropValue $Item @($k)
        if ($null -ne $v -and $v -isnot [bool]) { $parts += ($k + '=' + [string]$v) }
    }
    if ($parts.Count -eq 0) { return ($Item | ConvertTo-Json -Compress -Depth 3) }
    return ($parts -join '; ')
}

function Get-GateLocators {
    param($Rule)
    $raw = Get-PropValue $Rule @('locators', 'locations', 'violations', 'hits', 'spots', 'evidence', 'evidences', 'details', 'positions')
    $out = @()
    if ($raw) {
        foreach ($x in @($raw)) {
            $s = Format-GateLocator -Item $x
            if (-not [string]::IsNullOrWhiteSpace($s)) { $out += $s }
        }
    }
    if ($out.Count -eq 0) {
        foreach ($k in @('line', 'lines', 'rows', 'element', 'selector', 'locator', 'snippet', 'position')) {
            $v = Get-PropValue $Rule @($k)
            if ($null -ne $v -and $v -isnot [bool]) { $out += ($k + '=' + [string]$v) }
        }
    }
    return @($out)
}

function ConvertTo-GateRuleEntry {
    param($Raw)
    $verdictRaw = Get-PropValue $Raw @('verdict', 'status', 'result', 'outcome', 'decision', 'conclusion')
    return [pscustomobject]@{
        id       = [string](Get-PropValue $Raw @('id', 'rule', 'ruleId', 'rule_id', 'code', 'name'))
        verdict  = (ConvertTo-GateVerdict $verdictRaw)
        layer    = [string](Get-PropValue $Raw @('layer', 'severity', 'tier', 'kind', 'category', 'class', 'group'))
        text     = [string](Get-PropValue $Raw @('text', 'title', 'desc', 'description', 'message', 'requirement', 'detail'))
        locators = @(Get-GateLocators -Rule $Raw)
    }
}

function ConvertTo-GateCounts {
    param($Rules, $Summary)
    $counts = @{
        pass   = @($Rules | Where-Object { $_.verdict -eq 'pass' }).Count
        warn   = @($Rules | Where-Object { $_.verdict -eq 'warn' }).Count
        reject = @($Rules | Where-Object { $_.verdict -eq 'reject' }).Count
        skip   = @($Rules | Where-Object { $_.verdict -eq 'skip' }).Count
        total  = @($Rules).Count
    }
    if ($Summary) {
        foreach ($k in @('pass', 'warn', 'reject', 'skip')) {
            $v = Get-PropValue $Summary @($k, ($k + 'Count'), ($k + 'ed'))
            if ($null -ne $v) { $counts[$k] = [int]$v }
        }
    }
    return $counts
}

function ConvertTo-GateRedo {
    param($Raw)
    $redo = @{ max = $null; attempt = $null; payload = $null }
    if ($Raw -is [int] -or $Raw -is [double]) { $redo.max = [int]$Raw; return $redo }
    if (-not $Raw -or $Raw -is [string]) { return $redo }
    $mx = Get-PropValue $Raw @('max', 'maxRedo', 'maxAttempts', 'budget', 'limit')
    $at = Get-PropValue $Raw @('attempt', 'attempts', 'count', 'used')
    if ($null -ne $mx) { $redo.max = [int]$mx }
    if ($null -ne $at) { $redo.attempt = [int]$at }
    $redo.payload = (Get-PropValue $Raw @('payload', 'report', 'violations', 'carry'))
    return $redo
}

function Get-VerdictFromRules {
    param($Rules)
    if (@($Rules | Where-Object { $_.verdict -eq 'reject' }).Count -gt 0) { return 'reject' }
    if (@($Rules | Where-Object { $_.verdict -eq 'warn' }).Count -gt 0) { return 'warn' }
    return 'pass'
}

function ConvertFrom-GateReport {
    param($Json)
    if ($null -eq $Json) { return $null }
    $container = $Json
    $inner = Get-PropValue $Json @('data', 'report', 'gate')
    if ($inner -and $inner -isnot [string]) { $container = $inner }
    $rules = @()
    $rawRules = Get-PropValue $container @('rules', 'checks', 'results', 'findings', 'items')
    if ($rawRules) { foreach ($r in @($rawRules)) { if ($r -isnot [string]) { $rules += ConvertTo-GateRuleEntry -Raw $r } } }
    $verdict = ConvertTo-GateVerdict (Get-PropValue $container @('verdict', 'result', 'decision', 'status', 'outcome', 'conclusion', 'gate'))
    if (-not $verdict -and $rules.Count -gt 0) { $verdict = Get-VerdictFromRules -Rules $rules }
    $applicableRaw = Get-PropValue $container @('applicable', 'isApplicable', 'supported')
    $skipRaw = Get-PropValue $container @('notApplicable', 'not_applicable', 'skipped', 'skipReason', 'reason', 'naReason')
    $escalateRaw = Get-PropValue $container @('escalate', 'escalation', 'needsUserDecision', 'userDecision', 'askUser')
    return @{
        ok             = $true
        raw            = $Json
        verdict        = $verdict
        rules          = @($rules)
        counts         = (ConvertTo-GateCounts -Rules $rules -Summary (Get-PropValue $container @('summary', 'counts', 'stats', 'totals')))
        rulesetVersion = [string](Get-PropValue $container @('ruleset_version', 'rulesetVersion', 'ruleSetVersion', 'rules_version', 'ruleset'))
        applicable     = $(if ($null -eq $applicableRaw) { $null } else { [bool]$applicableRaw })
        notApplicable  = [string](Get-PropValue $container @('notApplicable', 'not_applicable', 'skipReason', 'naReason', 'reason'))
        skipped        = ($null -ne $skipRaw -and [string]$skipRaw -ne '' -and [string]$skipRaw -ne 'False')
        redo           = (ConvertTo-GateRedo -Raw (Get-PropValue $container @('redo', 'retry', 'retries', 'attempt', 'redoBudget', 'retryBudget')))
        escalate       = ([string]$escalateRaw -match '^(true|1|yes|escalate|ask)$' -or [string]$escalateRaw -match '升级|裁决')
    }
}

function Get-GateRuleFinding {
    param($Report, [string]$Kind)
    if (-not $Report -or -not $Script:HardRuleKinds.ContainsKey($Kind)) { return @() }
    $pattern = $Script:HardRuleKinds[$Kind]
    return @($Report.rules | Where-Object { ((@($_.id, $_.layer, $_.text)) -join ' ') -match $pattern })
}

# ---------------------------------------------------------------------------
# 硬规则清单真相源（验收 2）
# ---------------------------------------------------------------------------
function ConvertTo-NormalizedRule {
    param($Raw, [string]$DefaultSeverity)
    $sev = $DefaultSeverity
    $sevRaw = Get-PropValue $Raw @('severity', 'level', 'tier', 'grade', 'class', 'severityClass')
    if ($sevRaw) {
        $t = ([string]$sevRaw).ToLowerInvariant()
        if ($t -match 'hard|reject|block|fatal|硬') { $sev = 'hard' }
        elseif ($t -match 'soft|warn|advisory|软|美学') { $sev = 'soft' }
    }
    $id = [string](Get-PropValue $Raw @('id', 'rule', 'ruleId', 'code', 'name'))
    $text = [string](Get-PropValue $Raw @('text', 'title', 'desc', 'description', 'message', 'requirement'))
    $kind = ''
    foreach ($k in @('lorem', 'hover', 'contrast', 'cdn')) {
        if ((($id + ' ' + $text) -match $Script:HardRuleKinds[$k])) { $kind = $k; break }
    }
    return [pscustomobject]@{ id = $id; severity = $sev; text = $text; kind = $kind }
}

function Get-MockupRuleSet {
    param([string]$Root)
    $envRules = $env:RDD_UX_MOCKUP_RULES
    $file = $null
    if (-not [string]::IsNullOrWhiteSpace($envRules) -and (Test-Path -LiteralPath $envRules -PathType Leaf)) {
        $file = $envRules
    } else {
        $file = Get-FirstExistingPath -Root $Root -RelPaths $Script:RuleSetCandidatePaths
    }
    if (-not $file) { return @{ available = $false; path = $null; version = ''; rules = @(); reviewed = $false; error = '规则清单未落盘（候选链 miss）' } }
    $read = Read-JsonFileResult -Path $file
    if (-not $read.ok) { return @{ available = $false; path = $file; version = ''; rules = @(); reviewed = $false; error = $read.error } }
    $raw = $read.value
    $rules = @()
    $hard = Get-PropValue $raw @('hard_rules', 'hardRules', 'hard')
    if ($hard) { foreach ($r in @($hard)) { $rules += ConvertTo-NormalizedRule -Raw $r -DefaultSeverity 'hard' } }
    $soft = Get-PropValue $raw @('soft_rules', 'softRules', 'soft')
    if ($soft) { foreach ($r in @($soft)) { $rules += ConvertTo-NormalizedRule -Raw $r -DefaultSeverity 'soft' } }
    $common = Get-PropValue $raw @('rules', 'checks', 'items', 'entries')
    if ($common) {
        $commonDefault = 'auto'
        $leaf = (Split-Path -Leaf $file).ToLowerInvariant()
        if ($leaf -match 'hard') { $commonDefault = 'hard' }
        elseif ($leaf -match 'soft') { $commonDefault = 'soft' }
        foreach ($r in @($common)) { $rules += ConvertTo-NormalizedRule -Raw $r -DefaultSeverity $commonDefault }
    }
    $version = [string](Get-PropValue $raw @('ruleset_version', 'rulesetVersion', 'ruleSetVersion', 'version', 'rules_version'))
    $reviewed = ($null -ne (Get-PropValue $raw @('reviewed_by', 'reviewed', 'review', 'reviewer', 'maintainer', 'updated_at', 'generated_by', 'source_rule_ids', 'pinned_ref', 'source')))
    return @{ available = $true; path = $file; version = $version; rules = @($rules); reviewed = $reviewed; error = '' }
}

function Get-HardRuleCoverage {
    param($RuleSet)
    $cov = @{ lorem = $false; hover = $false; contrast = $false; cdn = $false }
    foreach ($r in @($RuleSet.rules)) {
        if ($r.severity -ne 'hard') { continue }
        foreach ($k in @('lorem', 'hover', 'contrast', 'cdn')) {
            if ((($r.id + ' ' + $r.text) -match $Script:HardRuleKinds[$k])) { $cov[$k] = $true }
        }
    }
    return $cov
}

function Get-RuleSetSignature {
    param($RuleSet)
    return (@($RuleSet.rules | ForEach-Object { '{0}|{1}|{2}' -f $_.id, $_.severity, $_.text } | Sort-Object) -join ';')
}

# ---------------------------------------------------------------------------
# 现有 ux-deliverable-gate 判定域（验收 6：两门不矛盾）
# ---------------------------------------------------------------------------
function Get-UxDeliverableGateFacts {
    $path = Join-Path $Script:RepoRoot 'rdd-engine\scripts\delivery-bridge.ps1'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return @{ exists = $false; visualHits = @(); ruleGateMentioned = $false; source = $path }
    }
    $text = Read-Utf8Text -Path $path
    $visual = @()
    $patterns = @(
        @{ label = 'lorem'; pattern = '\bLorem ipsum\b|\bLorem\b|占位文案|placeholder (copy|text)' },
        @{ label = 'hover'; pattern = 'hover|悬停态' },
        @{ label = 'contrast'; pattern = 'contrast|对比度' },
        @{ label = 'cdn'; pattern = 'unpkg|jsdelivr|cdnjs|外部 CDN' }
    )
    foreach ($p in $patterns) {
        if ($text -match $p.pattern) { $visual += $p.label }
    }
    return @{
        exists             = ($text -match 'function Test-RoleUxDeliverableGate')
        visualHits         = @($visual)
        ruleGateMentioned  = ($text -match 'mockup-rule-gate|ux-mockup-gate|规则门|mockupRuleGate')
        source             = $path
    }
}

function Get-FlowDocTexts {
    $map = [ordered]@{}
    foreach ($rel in @('rdd-ux\references\mockup-generation.md', 'rdd-ux\SKILL.md', 'rdd-ux\references\execution-strategy.md')) {
        $map[$rel] = Read-Utf8Text -Path (Join-Path $Script:RepoRoot $rel)
    }
    return $map
}

# ---------------------------------------------------------------------------
# 交付门 G5（两门单向引用，验收 6）：从 delivery-bridge.ps1 AST 抽取 G5 函数并就地执行。
# 只读 sidecar、不解析稿——验证「同一稿不会拿到两套矛盾结论」的机械面。
# ---------------------------------------------------------------------------
$Script:G5FunctionNames = @(
    'Get-GateField', 'Convert-ToSafeArray', 'Read-RuleGateSidecar', 'Get-RuleGateSidecarState',
    'Get-RuleGateLastVerdict', 'Get-RuleGateRejectIds', 'Test-UxDeliverableRuleGateSidecars'
)

function Get-ArchiveGateHarnessText {
    param([string]$BridgePath, [string[]]$FunctionNames)
    if (-not (Test-Path -LiteralPath $BridgePath -PathType Leaf)) { return $null }
    $tokens = $null
    $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($BridgePath, [ref]$tokens, [ref]$errs)
    if ($errs -and @($errs).Count -gt 0) { return $null }
    $parts = @()
    foreach ($n in $FunctionNames) {
        $f = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $n }, $true) | Select-Object -First 1
        if (-not $f) { return $null }
        $parts += $f.Extent.Text
    }
    return ($parts -join "`r`n`r`n")
}

function Get-RuleGateG5Problems {
    param([string]$ArchiveRoot, [string]$FinalIndexPath)
    $bridge = Join-Path $Script:RepoRoot 'rdd-engine\scripts\delivery-bridge.ps1'
    $harness = Get-ArchiveGateHarnessText -BridgePath $bridge -FunctionNames $Script:G5FunctionNames
    if (-not $harness) { return @{ available = $false; problems = @() } }
    $code = "param([string]`$ArchiveRootPath, [string]`$FinalIndexFile)`r`n" + $harness + "`r`n" +
            "`$fi = [System.IO.File]::ReadAllText(`$FinalIndexFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json`r`n" +
            "Write-Output (@(Test-UxDeliverableRuleGateSidecars -ArchiveRoot `$ArchiveRootPath -FinalIndex `$fi) | ConvertTo-Json -Compress)"
    $raw = & ([scriptblock]::Create($code)) $ArchiveRoot $FinalIndexPath
    $arr = @()
    if (-not [string]::IsNullOrWhiteSpace([string]$raw)) {
        try { $parsed = ([string]$raw).Trim() | ConvertFrom-Json; $arr = @($parsed) } catch { $arr = @([string]$raw) }
    }
    return @{ available = $true; problems = @($arr) }
}

function Get-ManifestTrace {
    param([string]$Path)
    $read = Read-JsonFileResult -Path $Path
    if (-not $read.ok) { return @{ ok = $false; verdict = $false; version = $false; detail = 'manifest 不可解析' } }
    $variants = Get-PropValue $read.value @('variants')
    if (-not $variants) { return @{ ok = $false; verdict = $false; version = $false; detail = 'manifest 缺 variants' } }
    $verdictFound = $false
    $versionFound = $false
    foreach ($v in @($variants)) {
        $gate = Get-PropValue $v @('gate', 'ruleGate', 'mockupRuleGate', 'gate_result', 'rule_gate', 'ruleGateResult')
        if (-not $gate) { continue }
        if (Get-PropValue $gate @('verdict', 'result', 'status', 'decision', 'conclusion')) { $verdictFound = $true }
        if (Get-PropValue $gate @('ruleset_version', 'rulesetVersion', 'version')) { $versionFound = $true }
    }
    return @{ ok = ($verdictFound -and $versionFound); verdict = $verdictFound; version = $versionFound; detail = '' }
}