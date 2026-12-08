#Requires -Version 5.1
# ux-s2-integration QA 探针 — 阶段 S2 集成验收（#2 派遣简报升级 × #4 视觉稿规则门 × #1 策略层）
# （archive 2026-12-07-ux-design-skill-injection，阶段验收点节点 n19）
#
# QA 独立验收套件（与 CTO 设计 / DEV 交付零共享代码；与各任务级套件只共享“已交付 CLI + 归档夹具”）。
# 用例源于 requirements/overview.md 整体验收判据 3 / 4 + requirements/dispatch-brief-upgrade.md 验收 1–7
# + requirements/mockup-rule-gate.md 验收 1–7 + plan.json S2 acceptance_point.slice。
#
# 本套件只做**跨任务接缝**，不重复任务级套件已经覆盖的单任务细节：
#   - #1 → #2：#1 的 Resolve / Layers 真实输出驱动 #2 简报两段（可追溯 / 预算 / 美学让位方向）
#   - #2 → #4：同一 manifest 里 #2 的 skill 留痕与 #4 的 gate 块共存且互不改写
#   - #4 → 交付门：sidecar 结论被 ux-deliverable-gate G5 单向引用，同一稿不出现两套矛盾结论
#   - 三态：on 完整门 / off 仅警示基线不拒收 / 未初始化 skipped 零落盘
#
# 形态诚实声明：
#   - 「三路派遣简报」由真实 Resolve / Layers 输出 + 「默认方向定义库」字段按 dispatch 模板拼装为**机械夹具**，
#     用于证明两段契约 / 注入可追溯 / 预算 / 方向差异化的机械面；真实 UX 会话里“设计决策”的内容质量与
#     用户在对比页对 A/B/C 的目测判断属运行时人工项，本脚本不冒充通过（见验收报告 §6）。
#   - 所有夹具只落 %TEMP% 一次性根；不写仓库任何产物，真实仓只读。
#
# 运行：powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/ux-s2-integration/ux-s2-integration-acceptance.ps1
# 退出码：0 = 全绿；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$Script:Mode       = $Mode
$Script:RepoRoot   = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
$Script:FixtureDir = Join-Path $PSScriptRoot 'fixtures'
$Script:SuitePath  = $PSCommandPath
$Script:CasesPath  = Join-Path $PSScriptRoot 'cases.json'
$Script:Work       = Join-Path $env:TEMP ('ux-s2-integration-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$Script:Results    = New-Object System.Collections.ArrayList
$Script:Sentinel   = New-Object System.Collections.ArrayList

if (-not (Test-Path -LiteralPath $Script:Work)) { New-Item -ItemType Directory -Path $Script:Work -Force | Out-Null }

# ---------------------------------------------------------------------------
# 通用工具
# ---------------------------------------------------------------------------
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

function ConvertFrom-JsonSafe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $s = $Text.Trim()
    $start = $s.IndexOf('{')
    $arrStart = $s.IndexOf('[')
    if ($arrStart -ge 0 -and ($start -lt 0 -or $arrStart -lt $start)) { $start = $arrStart }
    $end = $s.LastIndexOf('}')
    $arrEnd = $s.LastIndexOf(']')
    if ($arrEnd -ge 0 -and $arrEnd -gt $end) { $end = $arrEnd }
    if ($start -lt 0 -or $end -le $start) { return $null }
    try { return ($s.Substring($start, $end - $start + 1) | ConvertFrom-Json) } catch { return $null }
}

function Get-Prop {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    if ($Object -is [System.Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] }; return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

function Get-PropNames {
    param($Object)
    if ($null -eq $Object) { return @() }
    if ($Object -is [System.Collections.IDictionary]) { return @($Object.Keys) }
    return @($Object.PSObject.Properties | ForEach-Object { $_.Name })
}

function Assert-Tc {
    param([string]$Id, [string]$Name, [bool]$Ok, [string]$Detail = '')
    [void]$Script:Results.Add(@{ id = $Id; name = $Name; ok = $Ok; detail = $Detail })
    if ($Ok) { Write-Output ("PASS  {0}  {1}" -f $Id, $Name) }
    else { Write-Output ("FAIL  {0}  {1}   {2}" -f $Id, $Name, $Detail) }
}

function Add-Sentinel {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    [void]$Script:Sentinel.Add(@{ name = $Name; ok = $Ok; detail = $Detail })
    if ($Ok) { Write-Output ("SENTINEL OK    {0}" -f $Name) }
    else { Write-Output ("SENTINEL FAIL  {0}   {1}" -f $Name, $Detail) }
}

# ---------------------------------------------------------------------------
# 子进程驱动（真实 CLI；环境隔离，RDD_PROJECT_ROOT 指回隔离根）
# ---------------------------------------------------------------------------
function Invoke-ChildPowerShell {
    param([string]$ScriptPath, [string[]]$ArgList, [string]$WorkDir, [hashtable]$Environment)
    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        return @{ exit = 1; stdout = ''; stderr = ''; text = ('missing script: ' + $ScriptPath); timedOut = $false }
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    foreach ($a in @($ArgList)) {
        $argLine += ' '
        $s = [string]$a
        if ($s -match '\s') { $argLine += '"' + $s.Replace('"', '\"') + '"' } else { $argLine += $s }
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
            if ([string]::IsNullOrEmpty([string]$Environment[$k])) { [void]$psi.EnvironmentVariables.Remove($k) }
            else { $psi.EnvironmentVariables[$k] = [string]$Environment[$k] }
        }
    }
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    $finished = $proc.WaitForExit(60000)
    if (-not $finished) { try { $proc.Kill() } catch { } }
    return @{
        exit     = $(if ($finished) { $proc.ExitCode } else { -1 })
        stdout   = $out
        stderr   = $err
        text     = ($out + "`n" + $err)
        timedOut = (-not $finished)
    }
}

# ---------------------------------------------------------------------------
# 隔离根（#1 三态 + 分层记录 + 已安装 skill 入口 + #4 规则清单）
# ---------------------------------------------------------------------------
function New-IsolatedRoot {
    param([string]$Name, [string]$State = 'on', [string]$DropSkill = '')
    $root = Join-Path $Script:Work $Name
    foreach ($sub in @('.rdd\design-skills\installed', 'rdd-ux\references\design-skills', 'design\mockups')) {
        New-Item -ItemType Directory -Path (Join-Path $root $sub) -Force | Out-Null
    }
    $records = Join-Path $Script:RepoRoot 'rdd-ux\references\design-skills'
    Copy-Item -Path (Join-Path $records '*.json') -Destination (Join-Path $root 'rdd-ux\references\design-skills') -Force
    foreach ($skill in @('frontend-design', 'impeccable', 'ui-ux-pro-max', 'apple-design')) {
        $srcEntry = Join-Path $Script:RepoRoot ('.rdd\design-skills\installed\' + $skill + '\SKILL.md')
        if (Test-Path -LiteralPath $srcEntry -PathType Leaf) {
            $dstDir = Join-Path $root ('.rdd\design-skills\installed\' + $skill)
            New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
            Copy-Item -LiteralPath $srcEntry -Destination (Join-Path $dstDir 'SKILL.md') -Force
        }
    }
    if ($State -ne 'uninitialized') {
        $repoPolicy = Join-Path $Script:RepoRoot '.rdd\design-skills\policy.json'
        if (Test-Path -LiteralPath $repoPolicy -PathType Leaf) {
            $policy = ConvertFrom-JsonSafe (Read-Utf8Text -Path $repoPolicy)
            if ($null -eq $policy) { $policy = [ordered]@{ '$schema' = 'ux-design-skill-policy'; mode = $State } }
            $policy | Add-Member -NotePropertyName 'mode' -NotePropertyValue $State -Force
        } else {
            $policy = [ordered]@{ '$schema' = 'ux-design-skill-policy'; mode = $State }
        }
        Write-Utf8Text -Path (Join-Path $root '.rdd\design-skills\policy.json') -Text ($policy | ConvertTo-Json -Depth 10)
    }
    if (-not [string]::IsNullOrWhiteSpace($DropSkill)) {
        Remove-Item -LiteralPath (Join-Path $root ('.rdd/design-skills/installed/' + $DropSkill + '/SKILL.md')) -Force -ErrorAction SilentlyContinue
    }
    return $root
}

function Copy-FixtureToRoot {
    param([string]$Root, [string]$FixtureName, [string]$TargetName = '')
    if ([string]::IsNullOrWhiteSpace($TargetName)) { $TargetName = $FixtureName }
    $dst = Join-Path $Root ('design\mockups\' + $TargetName)
    Copy-Item -LiteralPath (Join-Path $Script:FixtureDir $FixtureName) -Destination $dst -Force
    return $dst
}

# ---------------------------------------------------------------------------
# 真实 CLI 包装
# ---------------------------------------------------------------------------
function Invoke-PolicyCli {
    param([string]$Root, [string[]]$ArgList)
    $scriptPath = Join-Path $Script:RepoRoot 'rdd-engine\scripts\ux-skill-policy.ps1'
    $all = @('-Root', $Root, '-Json') + @($ArgList)
    $r = Invoke-ChildPowerShell -ScriptPath $scriptPath -ArgList $all -WorkDir $Root
    return @{ exit = $r.exit; json = (ConvertFrom-JsonSafe $r.stdout); text = $r.text }
}

function Invoke-GateCli {
    param([string]$Root, [string]$Draft, [string]$Manifest = '', [string]$Trigger = 'initial')
    $scriptPath = Join-Path $Script:RepoRoot 'rdd-engine\scripts\ux-mockup-rule-gate.ps1'
    $all = @('-Root', $Root, '-Html', $Draft, '-Trigger', $Trigger, '-Json')
    if (-not [string]::IsNullOrWhiteSpace($Manifest)) { $all += @('-Manifest', $Manifest) }
    $r = Invoke-ChildPowerShell -ScriptPath $scriptPath -ArgList $all -WorkDir $Root
    return @{ exit = $r.exit; json = (ConvertFrom-JsonSafe $r.stdout); text = $r.text }
}

function Invoke-GateResolution {
    param([string]$Root, [string]$Draft, [string]$Resolution = 'accepted', [string]$Manifest = '')
    $scriptPath = Join-Path $Script:RepoRoot 'rdd-engine\scripts\ux-mockup-rule-gate.ps1'
    $all = @('-Command', 'SetResolution', '-Root', $Root, '-Html', $Draft, '-Resolution', $Resolution, '-Json')
    if (-not [string]::IsNullOrWhiteSpace($Manifest)) { $all += @('-Manifest', $Manifest) }
    $r = Invoke-ChildPowerShell -ScriptPath $scriptPath -ArgList $all -WorkDir $Root
    return @{ exit = $r.exit; json = (ConvertFrom-JsonSafe $r.stdout); text = $r.text }
}

# 交付门 G5：与任务级套件同一做法（AST 抽取 delivery-bridge 的 G5 函数就地执行，只读 sidecar）
function Invoke-G5Probe {
    param([string]$ArchiveRoot, [string]$FinalIndexPath)
    $adapter = Join-Path $Script:RepoRoot '.rdd\tests\ux-mockup-gate\mockup-gate-adapter.ps1'
    if (-not (Test-Path -LiteralPath $adapter -PathType Leaf)) { return @{ available = $false; problems = @('adapter missing') } }
    $child = Join-Path $Script:Work ('g5-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.ps1')
    $code = @(
        'param([string]$AdapterPath, [string]$ArchiveRoot, [string]$FinalIndexFile)',
        '. $AdapterPath',
        '$r = Get-RuleGateG5Problems -ArchiveRoot $ArchiveRoot -FinalIndexPath $FinalIndexFile',
        '@{ available = $r.available; problems = @($r.problems) } | ConvertTo-Json -Compress'
    ) -join "`r`n"
    Write-Utf8Text -Path $child -Text $code
    $r = Invoke-ChildPowerShell -ScriptPath $child -ArgList @($adapter, $ArchiveRoot, $FinalIndexPath) -WorkDir $ArchiveRoot
    $obj = ConvertFrom-JsonSafe $r.stdout
    if ($null -eq $obj) { return @{ available = $false; problems = @('probe unparsable: ' + $r.text) } }
    return @{ available = [bool](Get-Prop $obj 'available'); problems = @(Get-Prop $obj 'problems') }
}

# ---------------------------------------------------------------------------
# 方向定义库 + 机械夹具简报（真实 Layers 输出 + 文档方向定义库）
# ---------------------------------------------------------------------------
function Get-DirectionLibrary {
    $doc = Read-Utf8Text -Path (Join-Path $Script:RepoRoot 'rdd-ux\references\mockup-generation.md')
    if ([string]::IsNullOrWhiteSpace($doc)) { return @{ ok = $false; error = 'mockup-generation.md 不可读' } }
    $rx = New-Object System.Text.RegularExpressions.Regex('(?m)^#### 方案 (A|B|C) · ([^\r\n]+)\r?\n')
    $all = $rx.Matches($doc)
    if ($all.Count -ne 3) { return @{ ok = $false; error = ('方向定义库标题数=' + $all.Count) } }
    $map = [ordered]@{}
    for ($i = 0; $i -lt 3; $i++) {
        $m = $all[$i]
        $start = $m.Index + $m.Length
        if ($i -lt 2) { $end = $all[$i + 1].Index }
        else {
            $end = $doc.Length
            $tail = $doc.IndexOf('### 方案定制', $start)
            if ($tail -gt $start) { $end = $tail }
        }
        $sec = $doc.Substring($start, $end - $start)
        $field = {
            param([string]$Label)
            $fm = [regex]::Match($sec, '(?m)^- \*\*' + [regex]::Escape($Label) + '\*\*：(.*?)\r?$')
            if (-not $fm.Success) { return '' }
            return ($fm.Groups[1].Value -replace '`', '').Trim()
        }
        $id = $m.Groups[1].Value
        $map[$id] = [ordered]@{
            id          = $id
            label       = $m.Groups[2].Value.Trim()
            goal        = (& $field '设计目标')
            variable    = (& $field '主变量')
            vibe        = (& $field '视觉气质')
            layout      = (& $field '布局倾向')
            color       = (& $field '配色倾向')
            keySentence = (& $field '差异化关键句')
            html        = (& $field 'html 素材方向要求')
        }
    }
    return @{ ok = $true; directions = $map }
}

function New-MechanicalBrief {
    param($Direction, $CraftRules, $ThinkIds, $Resolve, $RulesetMap)
    switch ($Direction.id) {
        'A' {
            $layout = '布局：4 栏卡片网格、区块序 图→标题→价→操作、密度紧凑（8px 间距阶梯）'
            $focus = '焦点：价格与库存为第一眼落点，加购按钮与指标同区并以 accent 强调'
            $brand = '品牌调性：工具感蓝灰/中性色，accent 仅用于主操作，装饰度最低'
        }
        'B' {
            $layout = '布局：单列聚焦、主操作区居中放大、渐进披露次级信息、留白 32px 阶梯'
            $focus = '焦点：主操作“立即购买”居中放大为唯一主 CTA，次级链接降为 text-muted'
            $brand = '品牌调性：温和引导色，主操作区视觉突出、其余克制，字体清晰'
        }
        default {
            $layout = '布局：hero 大留白 + 双栏品牌叙事，区块序 品牌图→卖点→CTA，可用渐变背景'
            $focus = '焦点：品牌主视觉为第一眼落点，CTA 用品牌色渐变边框强化记忆点'
            $brand = '品牌调性：品牌色大胆运用，可含深色模式与渐变，质感丰富'
        }
    }
    $during = [string](Get-Prop (Get-Prop $Resolve 'effective') 'during_generation')
    $duringRuleset = [string](Get-Prop $RulesetMap $during)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## 方案简报')
    [void]$sb.AppendLine('- 方案：' + $Direction.label)
    [void]$sb.AppendLine('- 设计目标：' + $Direction.goal)
    [void]$sb.AppendLine('- 主变量：' + $Direction.variable)
    [void]$sb.AppendLine('- 驱动要素：' + $Direction.layout + '；' + $Direction.color)
    [void]$sb.AppendLine('- 共享参数：内容领域=电商商品卡；判断单元=商品卡片；逐字文案与数据=QA 机械夹具；基底=无（从零 mock）；既有 Token 约束=内联 CSS 自定义属性')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 设计决策')
    [void]$sb.AppendLine('- ' + $layout)
    [void]$sb.AppendLine('- ' + $focus)
    [void]$sb.AppendLine('- ' + $brand)
    [void]$sb.AppendLine('- 依据：' + ($ThinkIds -join '、') + '；方向定义库 ' + $Direction.id + ' 的布局 / 配色倾向')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 工艺规则')
    [void]$sb.AppendLine('来源：' + $during + ' ' + $duringRuleset + '；仅 layer=craft 且 usage 含 inject 的行，按「[ID] text」逐条原样写入')
    foreach ($r in @($CraftRules)) { [void]$sb.AppendLine('- [' + $r.id + '] ' + $r.text) }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 生成指令（html 素材）')
    [void]$sb.AppendLine($Direction.html + '；内联 CSS、CSS 自定义属性 Token、真实内容；方向 C 允许渐变与动效暗示')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 约束')
    [void]$sb.AppendLine('- 输出路径：direction-' + $Direction.id.ToLowerInvariant() + '-card.html')
    [void]$sb.AppendLine('- 仅生成 1 份产物，严格围绕本方案侧重，不向其他方案趋同')
    [void]$sb.AppendLine('- 稿 = 判断单元本身（+ 最小上下文环境），不是整页')
    [void]$sb.AppendLine('- html：内联 CSS、CSS 自定义属性 Token、真实内容、含默认态与 hover 态')
    return $sb.ToString()
}

function Get-BriefSection {
    param([string]$Text, [string]$Heading)
    $m = [regex]::Match($Text, '(?m)^## ' + [regex]::Escape($Heading) + '\s*\r?$')
    if (-not $m.Success) { return $null }
    $start = $m.Index + $m.Length
    $rest = $Text.Substring($start)
    $next = [regex]::Match($rest, '(?m)^## ')
    if ($next.Success) { $len = $next.Index } else { $len = $rest.Length }
    return $rest.Substring(0, $len).Trim()
}

function Get-CraftRuleLines {
    param([string]$Section)
    $out = @()
    if ($null -eq $Section) { return $out }
    $rx = New-Object System.Text.RegularExpressions.Regex('(?m)^- \[([^\]]+)\]\s+(.+?)\r?$')
    foreach ($m in $rx.Matches($Section)) {
        $out += @{ id = $m.Groups[1].Value.Trim(); text = $m.Groups[2].Value.Trim() }
    }
    return $out
}

function Get-TraceSignature {
    param($Trace)
    if ($null -eq $Trace) { return '' }
    $during = [string](Get-Prop $Trace 'during_generation')
    $pre = [string](Get-Prop $Trace 'pre_brief')
    $source = [string](Get-Prop $Trace 'source')
    $parts = @()
    foreach ($name in @(Get-PropNames (Get-Prop $Trace 'rulesets'))) {
        $parts += ($name + '=' + [string](Get-Prop (Get-Prop $Trace 'rulesets') $name))
    }
    $parts = @($parts | Sort-Object)
    return ('during=' + $during + ';pre=' + $pre + ';source=' + $source + ';rulesets=' + ($parts -join ','))
}

# ---------------------------------------------------------------------------
# 哨兵自检（先证明探针本身可信）
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    $bad = @()
    foreach ($p in @($Script:SuitePath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $isBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        if (-not $isBom) { $bad += (Split-Path -Leaf $p) }
    }
    Add-Sentinel 'S1 .ps1 带 UTF-8 BOM（PS 5.1 中文脚本必需）' ($bad.Count -eq 0) ('缺 BOM：' + ($bad -join ', '))
}

function Test-SentinelLiterals {
    $suite = Read-Utf8Text -Path $Script:SuitePath
    $ok = ($suite -match '设计决策') -and ($suite -match '工艺规则') -and ($suite -match '方案简报') -and ($suite -match '规则门')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（设计决策 / 工艺规则 / 方案简报 / 规则门）' $ok '字面量缺失或乱码会导致断言静默失效'
}

function Test-SentinelFixtures {
    $names = @('lorem-no-hover.html', 'clean.html', 'soft-gradient.html', 'old-manifest-no-trace.json', 'old-final-index-no-trace.json', 'manifest-variant-baseline-keys.json', 'final-index-mockup-baseline-keys.json')
    $missing = @()
    foreach ($n in $names) { $p = Join-Path $Script:FixtureDir $n; if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -le 0) { $missing += $n } }
    Add-Sentinel 'S3 夹具齐全且非空' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))
    $bad = Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'lorem-no-hover.html')
    $ok = ($bad -match '(?i)lorem ipsum') -and ($bad -notmatch ':hover') -and ($bad -match '<button')
    Add-Sentinel 'S3b 违规夹具确实同时含 Lorem 与缺 hover 态（否则判据 3 用例是假绿）' $ok '夹具缺陷标记与用例预期不符'
    $clean = Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'clean.html')
    Add-Sentinel 'S3c 合规夹具含 hover 态（反向对照）' ($clean -match ':hover') '合规夹具缺 hover'
}

function Test-SentinelRepoArtifacts {
    $arts = @('rdd-engine\scripts\ux-skill-policy.ps1', 'rdd-engine\scripts\ux-mockup-rule-gate.ps1', 'rdd-ux\references\design-skills\index.json', 'rdd-ux\references\design-skills\frontend-design.json', 'rdd-ux\references\design-skills\mockup-rule-gate.json', 'rdd-ux\references\mockup-generation.md')
    $missing = @()
    foreach ($rel in $arts) { if (-not (Test-Path -LiteralPath (Join-Path $Script:RepoRoot $rel) -PathType Leaf)) { $missing += $rel } }
    Add-Sentinel 'S4 真实 CLI / 真相源 / 流程文档均在盘' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))
    $lib = Get-DirectionLibrary
    Add-Sentinel 'S5 方向定义库可解析出 A/B/C 且主变量互异（差异化断言的真相源前置）' ($lib.ok -and (@(@($lib.directions.values | ForEach-Object { $_.variable }) | Sort-Object -Unique).Count -eq 3)) $(if ($lib.ok) { '' } else { $lib.error })
}

function Test-SentinelCases {
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text -Path $Script:CasesPath)
    if ($null -eq $obj) { Add-Sentinel 'S6 cases.json 可解析' $false 'JSON 解析失败'; return }
    $cases = @(Get-Prop $obj 'cases')
    $ids = @($cases | ForEach-Object { [string](Get-Prop $_ 'id') })
    $unique = (@($ids | Sort-Object -Unique)).Count -eq $ids.Count
    $suite = Read-Utf8Text -Path $Script:SuitePath
    $dangling = @()
    foreach ($id in $ids) { if ($suite -notmatch ('\b' + [regex]::Escape($id) + '\b')) { $dangling += $id } }
    Add-Sentinel 'S6 cases.json 合法：id 唯一且与套件一一对应' ($unique -and $dangling.Count -eq 0 -and $ids.Count -eq 19) ('unique=' + $unique + ' dangling=' + ($dangling -join ',') + ' count=' + $ids.Count)
}

function Invoke-Sentinels {
    foreach ($fn in @('Test-SentinelBom', 'Test-SentinelLiterals', 'Test-SentinelFixtures', 'Test-SentinelRepoArtifacts', 'Test-SentinelCases')) {
        & $fn
    }
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
Write-Output ('MODE: {0}（工作根 {1}）' -f $Script:Mode, $Script:Work)
Invoke-Sentinels

$sentinelFail = @($Script:Sentinel | Where-Object { -not $_.ok }).Count

# --- 基线模式：只跑哨兵，先证明探针可信 --------------------------------------
if ($Script:Mode -eq 'baseline') {
    $sf = $sentinelFail
    $resultPath = Join-Path $PSScriptRoot 'acceptance-run.json'
    $payload = [ordered]@{
        mode = 'baseline'; at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ');
        sentinel_fail = $sf; tc_total = 0; tc_pass = 0; tc_fail = 0; work = $Script:Work
    }
    Write-Utf8Text -Path $resultPath -Text ($payload | ConvertTo-Json -Depth 8)
    Write-Output ('RESULT: baseline sentinel_fail={0}' -f $sf)
    if ($sf -gt 0) { exit 1 }
    exit 0
}

# --- 切片 A：#1 on 态 → #2 三路简报 -----------------------------------------
$rootBrief = New-IsolatedRoot -Name 'brief-trace' -State 'on'
$resolve = Invoke-PolicyCli -Root $rootBrief -ArgList @('-Command', 'Resolve')
$resolveOk = ($resolve.exit -eq 0) -and ($null -ne $resolve.json) -and ((Get-Prop $resolve.json 'state') -eq 'on')
$eff = Get-Prop $resolve.json 'effective'
$rulesets = Get-Prop $resolve.json 'rulesets'
$effDuring = [string](Get-Prop $eff 'during_generation')
$effPre = [string](Get-Prop $eff 'pre_brief')
$effPost = [string](Get-Prop $eff 'post_generation')
$traceOk = ($effPre -eq 'ui-ux-pro-max') -and ($effDuring -eq 'frontend-design') -and ($effPost -eq 'impeccable') -and
    ($null -ne (Get-Prop $rulesets $effDuring)) -and ($null -ne (Get-Prop $rulesets $effPre))
Assert-Tc 'TC-501' '#1 → #2 接线：on 态 Resolve 三时刻生效值可读且 rulesets 含 used skill 版本钉住' $traceOk ('state=' + (Get-Prop $resolve.json 'state') + ' eff=' + $effPre + '/' + $effDuring + '/' + $effPost + ' exit=' + $resolve.exit)

$layersCraft = Invoke-PolicyCli -Root $rootBrief -ArgList @('-Command', 'Layers', '-Skill', $effDuring, '-Layer', 'craft', '-Usage', 'inject')
$craftRules = @(Get-Prop $layersCraft.json 'rules')
$craftTotals = Get-Prop $layersCraft.json 'totals'
$craftChars = [int](Get-Prop $craftTotals 'chars')
$craftOk = ($layersCraft.exit -eq 0) -and ($craftRules.Count -eq 9) -and ($craftRules.Count -le 25) -and ($craftChars -le 2000)
Assert-Tc 'TC-502' '工艺注入集合可机械取到且在记录层预算内（craft∧inject 9 条 / chars≤2000）' $craftOk ('rules=' + $craftRules.Count + ' chars=' + $craftChars + ' exit=' + $layersCraft.exit)

$layersThink = Invoke-PolicyCli -Root $rootBrief -ArgList @('-Command', 'Layers', '-Skill', $effPre, '-Usage', 'think')
$thinkRules = @(Get-Prop $layersThink.json 'rules')
$thinkIds = @($thinkRules | ForEach-Object { [string](Get-Prop $_ 'id') })

# 只取 during/pre 两个 skill 的版本钉住，作为 manifest / final-index 的 rulesets 子键
$traceRulesets = [ordered]@{}
$traceRulesets[$effDuring] = [string](Get-Prop $rulesets $effDuring)
$traceRulesets[$effPre] = [string](Get-Prop $rulesets $effPre)
$trace = [ordered]@{
    during_generation = $effDuring
    pre_brief         = $effPre
    rulesets          = $traceRulesets
    source            = [string](Get-Prop $eff 'source')
}
$traceSig = Get-TraceSignature $trace

$lib = Get-DirectionLibrary
$briefs = [ordered]@{}
foreach ($id in @('A', 'B', 'C')) { $briefs[$id] = New-MechanicalBrief -Direction $lib.directions[$id] -CraftRules $craftRules -ThinkIds $thinkIds -Resolve $resolve.json -RulesetMap $rulesets }

# D20 裁决：token 增幅按「整次子代理调用（输入 + 产出）」口径在 S2 集成验收实测一次留证；
# dsh 无 usage 可读 → 以字符代理并在验收记录声明（产出取归档真实视觉稿的字符中位数作代理）。
$sizes = @(Get-ChildItem -LiteralPath (Join-Path $Script:RepoRoot '.rdd\changes\archive') -Recurse -File -Filter '*.html' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\design\\mockups\\' } | ForEach-Object { [int]$_.Length })
if ($sizes.Count -eq 0) { $sizes = @(10000) }
$sortedSizes = @($sizes | Sort-Object)
$outputProxy = [int]$sortedSizes[[int][Math]::Floor($sortedSizes.Count / 2)]
$onCharsList = @(); $offCharsList = @(); $deltaList = @()
foreach ($id in @('A', 'B', 'C')) {
    $onChars = $briefs[$id].Length
    $offChars = [regex]::Replace($briefs[$id], '(?ms)^## 设计决策\r?\n.*?(?=^## 生成指令)', '').Length
    $onCharsList += $onChars
    $offCharsList += $offChars
    $deltaList += ($onChars - $offChars)
}
$avgOn = [int](($onCharsList | Measure-Object -Average).Average)
$avgOff = [int](($offCharsList | Measure-Object -Average).Average)
$avgDelta = [int](($deltaList | Measure-Object -Average).Average)
$relativeAmplification = [Math]::Round(($avgDelta / [double]($avgOff + $outputProxy)), 4)

# A1：两段齐全 + 决策三要素非占位
$decisionProblems = @()
foreach ($id in @('A', 'B', 'C')) {
    $dec = Get-BriefSection -Text $briefs[$id] -Heading '设计决策'
    $craft = Get-BriefSection -Text $briefs[$id] -Heading '工艺规则'
    if ($null -eq $dec) { $decisionProblems += ($id + ':缺设计决策段'); continue }
    if ($null -eq $craft) { $decisionProblems += ($id + ':缺工艺规则段') }
    foreach ($label in @('布局', '焦点', '品牌调性')) { if ($dec -notmatch ('(?m)^- ' + $label + '：')) { $decisionProblems += ($id + ':缺' + $label) } }
    if ($dec -notmatch '(?m)^- 依据：') { $decisionProblems += ($id + ':缺依据行') }
    foreach ($line in @($dec -split "`r?`n" | Where-Object { $_ -match '^- ' -and $_ -notmatch '^- 依据：' })) {
        $body = ($line -replace '^- ', '').Trim()
        if ($body.Length -gt 120) { $decisionProblems += ($id + ':决策行超 120 字符(' + $body.Length + ')') }
        if ($body -match '(?i)lorem|todo|待定|占位|placeholder|xxx') { $decisionProblems += ($id + ':决策行含占位文案') }
    }
}
Assert-Tc 'TC-503' '三路简报各含「设计决策」（布局/焦点/品牌调性各≥1 + 依据）与「工艺规则」段，决策具体非占位' ($decisionProblems.Count -eq 0) ($decisionProblems -join ' | ')

# A2：工艺段逐条可追溯（id+text 与 Layers 输出逐字一致、顺序一致）
$traceProblems = @()
foreach ($id in @('A', 'B', 'C')) {
    $craftSec = Get-BriefSection -Text $briefs[$id] -Heading '工艺规则'
    $lines = @(Get-CraftRuleLines -Section $craftSec)
    if ($lines.Count -ne $craftRules.Count) { $traceProblems += ($id + ':条数' + $lines.Count + '≠' + $craftRules.Count); continue }
    for ($i = 0; $i -lt $craftRules.Count; $i++) {
        $rid = [string](Get-Prop $craftRules[$i] 'id')
        $rtext = [string](Get-Prop $craftRules[$i] 'text')
        if ($lines[$i].id -ne $rid) { $traceProblems += ($id + ':第' + ($i + 1) + '条 id ' + $lines[$i].id + '≠' + $rid) }
        if ($lines[$i].text -ne $rtext) { $traceProblems += ($id + ':第' + ($i + 1) + '条 text 与真相源不一致') }
    }
}
Assert-Tc 'TC-504' '工艺规则段逐条可追溯 #1 分层真相源（[ID] text 与 Layers 输出逐字一致、顺序不变）' ($traceProblems.Count -eq 0) ($traceProblems -join ' | ')

# A3：三路工艺段逐字一致（共享常量）
$craftSections = @('A', 'B', 'C') | ForEach-Object { Get-BriefSection -Text $briefs[$_] -Heading '工艺规则' }
$craftIdentical = ($craftSections.Count -eq 3) -and ($craftSections[0] -eq $craftSections[1]) -and ($craftSections[1] -eq $craftSections[2])
Assert-Tc 'TC-505' '三路「工艺规则」段逐字一致（fork-join 共享质量常量，R6）' $craftIdentical '三路工艺段存在差异（注入随方向漂移）'

# A4：三路设计决策 + 主变量 / 差异化关键句互异（判据 4 机械锚）
$decSections = @('A', 'B', 'C') | ForEach-Object { Get-BriefSection -Text $briefs[$_] -Heading '设计决策' }
$decUnique = (@($decSections | Sort-Object -Unique)).Count -eq 3
$varUnique = (@(@('A', 'B', 'C') | ForEach-Object { $lib.directions[$_].variable }) | Sort-Object -Unique).Count -eq 3
$keyUnique = (@(@('A', 'B', 'C') | ForEach-Object { $lib.directions[$_].keySentence }) | Sort-Object -Unique).Count -eq 3
Assert-Tc 'TC-506' '三路设计决策互异 + 方向主变量/差异化关键句互不相同（A/B/C 可区分的机械锚）' ($decUnique -and $varUnique -and $keyUnique) ('decUnique=' + $decUnique + ' varUnique=' + $varUnique + ' keyUnique=' + $keyUnique)

# A5：方向 C 无冲突美学规则；美学层不进工艺段；C 方向自身允许渐变
$craftC = Get-BriefSection -Text $briefs['C'] -Heading '工艺规则'
$aestheticInject = Invoke-PolicyCli -Root $rootBrief -ArgList @('-Command', 'Layers', '-Skill', $effDuring, '-Layer', 'aesthetic', '-Usage', 'inject')
$aestheticRules = @(Get-Prop $aestheticInject.json 'rules')
$aestheticIds = @($aestheticRules | ForEach-Object { [string](Get-Prop $_ 'id') })
$aestheticLeak = @()
foreach ($aid in $aestheticIds) { if ($craftC -match [regex]::Escape($aid)) { $aestheticLeak += $aid } }
$aestheticLeakAll = @()
foreach ($id in @('A', 'B', 'C')) {
    $sec = Get-BriefSection -Text $briefs[$id] -Heading '工艺规则'
    foreach ($r in $aestheticRules) { if ($sec -match [regex]::Escape([string](Get-Prop $r 'text'))) { $aestheticLeakAll += ($id + ':' + [string](Get-Prop $r 'id')) } }
}
$cOk = ($aestheticIds.Count -ge 1) -and ($aestheticLeak.Count -eq 0) -and ($aestheticLeakAll.Count -eq 0) -and ($craftC -notmatch '禁渐变|不要使用渐变|禁止渐变|不得使用渐变') -and ($briefs['C'] -match '渐变')
Assert-Tc 'TC-507' '方向 C 简报无「禁渐变」类美学立场规则（美学层不进工艺段；C 方向自身允许渐变，判据 4）' $cOk ('aestheticRules=' + $aestheticIds.Count + ' leak=' + ($aestheticLeakAll -join ','))

# A6：注入预算（每路增量 ≤1800 / 工艺 ≤1300 / 决策 ≤500）
$budgetProblems = @()
foreach ($id in @('A', 'B', 'C')) {
    $craftSec = Get-BriefSection -Text $briefs[$id] -Heading '工艺规则'
    $decSec = Get-BriefSection -Text $briefs[$id] -Heading '设计决策'
    $craftLen = ('## 工艺规则').Length + 2 + $craftSec.Length
    $decLen = ('## 设计决策').Length + 2 + $decSec.Length
    if ($craftLen -gt 1300) { $budgetProblems += ($id + ':工艺段' + $craftLen + '>1300') }
    if ($decLen -gt 500) { $budgetProblems += ($id + ':决策段' + $decLen + '>500') }
    if (($craftLen + $decLen) -gt 1800) { $budgetProblems += ($id + ':增量' + ($craftLen + $decLen) + '>1800') }
}
Assert-Tc 'TC-508' '注入预算可机械核验：每路增量≤1800 / 工艺段≤1300 / 决策段≤500 字符（验收 6 口径）' ($budgetProblems.Count -eq 0) ($budgetProblems -join ' | ')

$tokenOk = ($avgDelta -le 1800) -and ($relativeAmplification -le 0.5)
Assert-Tc 'TC-519' ('token 增幅口径在 S2 实测一次留证（D20：整次调用输入+产出字符代理；相对幅=' + $relativeAmplification + ' ≤50%）') $tokenOk ('on=' + $avgOn + ' off=' + $avgOff + ' delta=' + $avgDelta + ' outputProxy=' + $outputProxy + ' relative=' + $relativeAmplification)

# --- 切片 B：#2 manifest / final-index 留痕 + 旧 schema ----------------------
$manifestDrafts = [ordered]@{}
$manifestVariants = @()
foreach ($id in @('A', 'B', 'C')) {
    $src = 'direction-' + $id.ToLowerInvariant() + '-card.html'
    $manifestDrafts[$id] = Join-Path $rootBrief ('design\mockups\' + $src)
    Copy-Item -LiteralPath (Join-Path $Script:FixtureDir 'clean.html') -Destination $manifestDrafts[$id] -Force
    $manifestVariants += [ordered]@{
        id = $id.ToLowerInvariant(); name = $lib.directions[$id].label; desc = $lib.directions[$id].goal
        type = 'html'; src = $src; focus = 'card'; base = ''
        skill = [ordered]@{ during_generation = $trace.during_generation; pre_brief = $trace.pre_brief; rulesets = $traceRulesets; source = $trace.source }
    }
}
$manifest = [ordered]@{ title = '商品卡片 · 三方向方案对比'; hint = '选择最满意的方案后在会话中告知 UX'; variants = $manifestVariants }
$manifestPath = Join-Path $rootBrief 'design\mockups\manifest.json'
Write-Utf8Text -Path $manifestPath -Text ($manifest | ConvertTo-Json -Depth 10)

$finalMockups = @()
foreach ($id in @('A', 'B', 'C')) {
    $finalMockups += [ordered]@{
        file = ('design/mockups/' + 'direction-' + $id.ToLowerInvariant() + '-card.html')
        requirement = '#2 派遣简报升级'
        title = ($lib.directions[$id].label + ' 定稿')
        spec = 'design/dispatch-brief-upgrade-ux.md'
        status = '定稿（D1 决策留痕）'
        notes = @('QA 机械夹具')
        skill = [ordered]@{ during_generation = $trace.during_generation; pre_brief = $trace.pre_brief; rulesets = $traceRulesets; source = $trace.source }
    }
}
$finalIndex = [ordered]@{ archive = '2026-12-07-ux-design-skill-injection'; note = '定稿稿索引。'; mockups = $finalMockups }
$finalIndexPath = Join-Path $rootBrief 'design\mockups\final-index.json'
Write-Utf8Text -Path $finalIndexPath -Text ($finalIndex | ConvertTo-Json -Depth 10)

$traceProblems = @()
foreach ($v in @($manifestVariants)) {
    $sig = Get-TraceSignature (Get-Prop $v 'skill')
    if ($sig -ne $traceSig) { $traceProblems += ('variant ' + (Get-Prop $v 'id') + ' 留痕≠Resolve 生效值') }
}
foreach ($m in @($finalMockups)) {
    $sig = Get-TraceSignature (Get-Prop $m 'skill')
    if ($sig -ne $traceSig) { $traceProblems += ('final-index ' + (Get-Prop $m 'file') + ' 留痕≠manifest 同源同值') }
}
$baselineV = @((Get-Prop (ConvertFrom-JsonSafe (Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'manifest-variant-baseline-keys.json'))) 'keys'))
$baselineM = @((Get-Prop (ConvertFrom-JsonSafe (Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'final-index-mockup-baseline-keys.json'))) 'keys'))
foreach ($v in @($manifestVariants)) { foreach ($k in $baselineV) { if ($null -eq (Get-Prop $v $k)) { $traceProblems += ('variant 缺基线键 ' + $k) } } }
foreach ($m in @($finalMockups)) { foreach ($k in $baselineM) { if ($null -eq (Get-Prop $m $k)) { $traceProblems += ('final-index 缺基线键 ' + $k) } } }
Assert-Tc 'TC-509' 'manifest(variants) 与 final-index(mockups) 每条 skill 留痕与 Resolve 同源同值，基线键集只增不减' ($traceProblems.Count -eq 0) ($traceProblems -join ' | ')

$oldManifest = ConvertFrom-JsonSafe (Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'old-manifest-no-trace.json'))
$oldFinal = ConvertFrom-JsonSafe (Read-Utf8Text -Path (Join-Path $Script:FixtureDir 'old-final-index-no-trace.json'))
$gallery = Read-Utf8Text -Path (Join-Path $Script:RepoRoot 'rdd-ux\templates\mockup-gallery.html')
$oldVariants = @(Get-Prop $oldManifest 'variants')
$oldMockups = @(Get-Prop $oldFinal 'mockups')
$oldKeys = @(Get-PropNames $oldVariants[0])
$oldFinalKeys = @(Get-PropNames $oldMockups[0])
$oldOk = ($null -ne $oldManifest) -and ($null -ne $oldFinal) -and
    (@($oldKeys | Where-Object { $_ -match '(?i)skill' }).Count -eq 0) -and
    (@($oldFinalKeys | Where-Object { $_ -match '(?i)skill' }).Count -eq 0) -and
    (@($baselineV | Where-Object { $oldKeys -notcontains $_ }).Count -eq 0) -and
    ($gallery -match 'return v && v\.src;') -and ($gallery -notmatch '!v\.skill') -and ($gallery -notmatch 'v\.skill\s*\|\|')
Assert-Tc 'TC-510' '旧 schema 消费方零感知：无留痕记录可解析、基线键覆盖、gallery 过滤仅要求 src（不以 v.skill 为必需）' $oldOk ('oldKeys=' + ($oldKeys -join ',') + ' galleryFilter=' + ($gallery -match 'return v && v\.src;'))

# --- 切片 C：#4 门在汇聚后自动运行（与 #2 manifest 同一份数据） ---------------
$rootGate = New-IsolatedRoot -Name 'gate-slice' -State 'on'
$draftA = Copy-FixtureToRoot -Root $rootGate -FixtureName 'clean.html' -TargetName 'direction-a-card.html'
$draftB = Copy-FixtureToRoot -Root $rootGate -FixtureName 'lorem-no-hover.html' -TargetName 'direction-b-card.html'
$draftC = Copy-FixtureToRoot -Root $rootGate -FixtureName 'soft-gradient.html' -TargetName 'direction-c-card.html'
$gateVariants = @()
foreach ($id in @('A', 'B', 'C')) {
    $src = 'direction-' + $id.ToLowerInvariant() + '-card.html'
    $gateVariants += [ordered]@{
        id = $id.ToLowerInvariant(); name = $lib.directions[$id].label; desc = $lib.directions[$id].goal
        type = 'html'; src = $src; focus = 'card'; base = ''
        skill = [ordered]@{ during_generation = $trace.during_generation; pre_brief = $trace.pre_brief; rulesets = $traceRulesets; source = $trace.source }
    }
}
$gateManifest = [ordered]@{ title = '商品卡片 · 三方向方案对比'; hint = ''; variants = $gateVariants }
$gateManifestPath = Join-Path $rootGate 'design\mockups\manifest.json'
Write-Utf8Text -Path $gateManifestPath -Text ($gateManifest | ConvertTo-Json -Depth 10)
$bSkillBefore = Get-TraceSignature (Get-Prop (@($gateVariants)[1]) 'skill')

$runB1 = Invoke-GateCli -Root $rootGate -Draft $draftB -Manifest $gateManifestPath -Trigger 'initial'
$reportB1 = $runB1.json
$sidecarB = $draftB + '.gate.json'
$manifestAfterB1 = ConvertFrom-JsonSafe (Read-Utf8Text -Path $gateManifestPath)
$variantB = @((Get-Prop $manifestAfterB1 'variants'))[1]
$gateBlock = Get-Prop $variantB 'gate'
$bSkillAfter = Get-TraceSignature (Get-Prop $variantB 'skill')
$gateWrote = (Test-Path -LiteralPath $sidecarB) -and ($null -ne $gateBlock) -and ((Get-Prop $gateBlock 'verdict') -eq 'reject') -and ((Get-Prop $gateBlock 'ruleset_version') -eq '1.0.0') -and ($bSkillAfter -eq $bSkillBefore)
Assert-Tc 'TC-511' '门在汇聚后自动运行：on 态写 sidecar + manifest 同级 gate 块，且不改写 #2 的 skill 留痕（#2×#4 接缝）' $gateWrote ('sidecar=' + (Test-Path -LiteralPath $sidecarB) + ' gate=' + (Get-Prop $gateBlock 'verdict') + ' skill不变=' + ($bSkillAfter -eq $bSkillBefore))

$ruleIds = @($reportB1.rules | Where-Object { (Get-Prop $_ 'verdict') -eq 'reject' } | ForEach-Object { [string](Get-Prop $_ 'id') })
$locProblems = @()
foreach ($r in @($reportB1.rules)) {
    if ((Get-Prop $r 'verdict') -notin @('reject', 'warn')) { continue }
    $locs = @(Get-Prop $r 'locators')
    if ($locs.Count -eq 0) { $locProblems += ([string](Get-Prop $r 'id') + ':无定位') }
    else { foreach ($l in $locs) { if (($null -eq (Get-Prop $l 'line')) -and [string]::IsNullOrWhiteSpace([string](Get-Prop $l 'selector'))) { $locProblems += ([string](Get-Prop $r 'id') + ':定位缺元素/行') } } }
}
$rejectOk = ($runB1.exit -eq 3) -and ((Get-Prop $reportB1 'verdict') -eq 'reject') -and ($ruleIds -contains 'gate/H-01') -and ($ruleIds -contains 'gate/H-02') -and ($locProblems.Count -eq 0)
Assert-Tc 'TC-512' '违规稿（Lorem + 缺 hover）→ 拒收 exit 3：报告逐规则给结论，H-01/H-02 拒收且带元素/行定位（判据 3）' $rejectOk ('exit=' + $runB1.exit + ' verdict=' + (Get-Prop $reportB1 'verdict') + ' rejectIds=' + ($ruleIds -join ',') + ' locProblems=' + ($locProblems -join ','))

$runB2 = Invoke-GateCli -Root $rootGate -Draft $draftB -Manifest $gateManifestPath -Trigger 'auto_redo'
$redo2 = Get-Prop $runB2.json 'redo'
$reportB2 = $runB2.json
$runB3 = Invoke-GateCli -Root $rootGate -Draft $draftB -Manifest $gateManifestPath -Trigger 'auto_redo'
$sidecarAfter = ConvertFrom-JsonSafe (Read-Utf8Text -Path $sidecarB)
$redoOk = ($runB2.exit -eq 3) -and ((Get-Prop $reportB2 'verdict') -eq 'reject') -and ([int](Get-Prop $redo2 'attempt') -eq 1) -and ([int](Get-Prop $redo2 'max') -eq 1) -and ([bool](Get-Prop $reportB2 'escalate')) -and
    ($runB3.exit -ne 0) -and ($runB3.text -match 'AUTO_REDO_LIMIT') -and ([int](Get-Prop $sidecarAfter 'auto_redo_count') -eq 1) -and
    ([string](Get-Prop $reportB2 'redo_brief') -match 'gate/H-01') -and ([string](Get-Prop $reportB2 'redo_brief') -match 'gate/H-02')
Assert-Tc 'TC-513' '拒收 → 携违规报告自动重做恰 1 次 → 仍拒收 escalate=true；再试被机械拒绝（≤1 上限，不静默放行）' $redoOk ('redoExit=' + $runB2.exit + ' attempt=' + (Get-Prop $redo2 'attempt') + ' escalate=' + (Get-Prop $reportB2 'escalate') + ' thirdExit=' + $runB3.exit + ' thirdText=' + $runB3.text.Substring(0, [Math]::Min(120, $runB3.text.Length)))

$runC = Invoke-GateCli -Root $rootGate -Draft $draftC -Manifest $gateManifestPath -Trigger 'initial'
$warnIds = @($runC.json.rules | Where-Object { (Get-Prop $_ 'verdict') -eq 'warn' } | ForEach-Object { [string](Get-Prop $_ 'id') })
$warnLocsOk = $true
foreach ($r in @($runC.json.rules)) { if ((Get-Prop $r 'verdict') -ne 'warn') { continue }; if (@(Get-Prop $r 'locators').Count -eq 0) { $warnLocsOk = $false } }
$softOk = ($runC.exit -eq 0) -and ((Get-Prop $runC.json 'verdict') -eq 'warn') -and ([int](Get-Prop (Get-Prop $runC.json 'summary') 'reject') -eq 0) -and ($warnIds -contains 'gate/S-08') -and $warnLocsOk
Assert-Tc 'TC-514' '软规则违规（渐变文字）仅警示：verdict=warn / exit 0 / 带定位 / 不拒收不阻塞（#4 验收 4）' $softOk ('exit=' + $runC.exit + ' verdict=' + (Get-Prop $runC.json 'verdict') + ' warnIds=' + ($warnIds -join ','))

$runA = Invoke-GateCli -Root $rootGate -Draft $draftA -Manifest $gateManifestPath -Trigger 'initial'
$cleanOk = ($runA.exit -eq 0) -and ((Get-Prop $runA.json 'verdict') -eq 'pass') -and ([int](Get-Prop (Get-Prop $runA.json 'summary') 'reject') -eq 0) -and ([int](Get-Prop (Get-Prop $runA.json 'summary') 'warn') -eq 0)

$rootOff = New-IsolatedRoot -Name 'off-slice' -State 'off'
$draftOff = Copy-FixtureToRoot -Root $rootOff -FixtureName 'lorem-no-hover.html' -TargetName 'direction-b-card.html'
$offManifest = [ordered]@{ title = 'off 基线'; hint = ''; variants = @([ordered]@{ id = 'b'; name = 'B · 任务优先'; desc = 'off 基线'; type = 'html'; src = 'direction-b-card.html'; focus = 'card'; base = '' }) }
$offManifestPath = Join-Path $rootOff 'design\mockups\manifest.json'
Write-Utf8Text -Path $offManifestPath -Text ($offManifest | ConvertTo-Json -Depth 8)
$offHashBefore = (Get-FileHash -LiteralPath $offManifestPath -Algorithm SHA256).Hash
$runOff = Invoke-GateCli -Root $rootOff -Draft $draftOff -Manifest $offManifestPath -Trigger 'initial'
$offHashAfter = (Get-FileHash -LiteralPath $offManifestPath -Algorithm SHA256).Hash
$offNoRedo = (-not [bool](Get-Prop $runOff.json 'escalate')) -and ([int](Get-Prop (Get-Prop $runOff.json 'redo') 'attempt') -eq 0)
$offOk = ($runOff.exit -eq 0) -and ((Get-Prop $runOff.json 'verdict') -eq 'warn') -and ((Get-Prop (Get-Prop $runOff.json 'policy') 'mode') -eq 'baseline') -and ([int](Get-Prop (Get-Prop $runOff.json 'summary') 'reject') -eq 0) -and $offNoRedo -and ($offHashBefore -eq $offHashAfter)
Assert-Tc 'TC-515' '合规稿 pass；off 态违规稿不拒收不重做（baseline warn / exit 0 / manifest 字节不变，判据 1 S2 范围）' ($cleanOk -and $offOk) ('cleanExit=' + $runA.exit + ' cleanVerdict=' + (Get-Prop $runA.json 'verdict') + ' offExit=' + $runOff.exit + ' offVerdict=' + (Get-Prop $runOff.json 'verdict') + ' offMode=' + (Get-Prop (Get-Prop $runOff.json 'policy') 'mode') + ' manifestUnchanged=' + ($offHashBefore -eq $offHashAfter))

$rootUninit = New-IsolatedRoot -Name 'uninit-slice' -State 'uninitialized'
$draftUn = Copy-FixtureToRoot -Root $rootUninit -FixtureName 'lorem-no-hover.html' -TargetName 'direction-b-card.html'
$unManifest = [ordered]@{ title = 'uninit'; hint = ''; variants = @([ordered]@{ id = 'b'; name = 'B'; desc = 'uninit'; type = 'html'; src = 'direction-b-card.html'; focus = 'card'; base = '' }) }
$unManifestPath = Join-Path $rootUninit 'design\mockups\manifest.json'
Write-Utf8Text -Path $unManifestPath -Text ($unManifest | ConvertTo-Json -Depth 8)
$unHashBefore = (Get-FileHash -LiteralPath $unManifestPath -Algorithm SHA256).Hash
$runUn = Invoke-GateCli -Root $rootUninit -Draft $draftUn -Manifest $unManifestPath -Trigger 'initial'
$unHashAfter = (Get-FileHash -LiteralPath $unManifestPath -Algorithm SHA256).Hash
$uninitOk = ($runUn.exit -eq 0) -and ((Get-Prop $runUn.json 'verdict') -eq 'skip') -and ((Get-Prop $runUn.json 'reason') -eq 'uninitialized') -and (-not (Test-Path -LiteralPath ($draftUn + '.gate.json'))) -and ($unHashBefore -eq $unHashAfter)
Assert-Tc 'TC-516' '未初始化态门 skipped / exit 0 / 零 sidecar 零 manifest 写入（R12：未初始化视同 off、零残留）' $uninitOk ('exit=' + $runUn.exit + ' verdict=' + (Get-Prop $runUn.json 'verdict') + ' sidecar=' + (Test-Path -LiteralPath ($draftUn + '.gate.json')))

# --- 切片 D：#1 fail-loud 与 #2 零规则守卫 -----------------------------------
$rootMissing = New-IsolatedRoot -Name 'missing-skill' -State 'on' -DropSkill 'impeccable'
$draftMissing = Copy-FixtureToRoot -Root $rootMissing -FixtureName 'lorem-no-hover.html' -TargetName 'direction-b-card.html'
$runMissing = Invoke-GateCli -Root $rootMissing -Draft $draftMissing -Trigger 'initial'
$missingOk = ($runMissing.exit -eq 2) -and ($runMissing.text -match 'POLICY_RESOLVE_FAILED')

$resolveOverride = Invoke-PolicyCli -Root $rootBrief -ArgList @('-Command', 'Resolve', '-OverrideSkill', 'impeccable')
$ovDuring = [string](Get-Prop (Get-Prop $resolveOverride.json 'effective') 'during_generation')
$layersZero = Invoke-PolicyCli -Root $rootBrief -ArgList @('-Command', 'Layers', '-Skill', $ovDuring, '-Layer', 'craft', '-Usage', 'inject')
$zeroRules = [int](Get-Prop (Get-Prop $layersZero.json 'totals') 'rules')
$zeroOk = ($resolveOverride.exit -eq 0) -and ($ovDuring -eq 'impeccable') -and ($layersZero.exit -eq 0) -and ($zeroRules -eq 0)
Assert-Tc 'TC-517' 'on 态缺必需 skill → 门 fail-loud exit 2（不静默降级）；非 none 零规则（Layers=0）可机械判定 → #2 fail-loud 前置成立' ($missingOk -and $zeroOk) ('missingExit=' + $runMissing.exit + ' text=' + $runMissing.text.Substring(0, [Math]::Min(120, $runMissing.text.Length)) + ' overrideDuring=' + $ovDuring + ' zeroRules=' + $zeroRules)

# --- 切片 E：两门单向一致（G5） ---------------------------------------------
$rootG5 = New-IsolatedRoot -Name 'g5-slice' -State 'on'
$draftRejected = Copy-FixtureToRoot -Root $rootG5 -FixtureName 'lorem-no-hover.html' -TargetName 'final-rejected.html'
$draftAccepted = Copy-FixtureToRoot -Root $rootG5 -FixtureName 'lorem-no-hover.html' -TargetName 'final-accepted.html'
$draftOffSidecar = Copy-FixtureToRoot -Root $rootG5 -FixtureName 'lorem-no-hover.html' -TargetName 'final-off.html'
$g5Manifest = [ordered]@{ title = 'g5'; hint = ''; variants = @() }
$g5ManifestPath = Join-Path $rootG5 'design\mockups\manifest.json'
Write-Utf8Text -Path $g5ManifestPath -Text ($g5Manifest | ConvertTo-Json -Depth 6)
$gRunRejected = Invoke-GateCli -Root $rootG5 -Draft $draftRejected -Trigger 'initial'
$gRunAccepted = Invoke-GateCli -Root $rootG5 -Draft $draftAccepted -Trigger 'initial'
$gRes = Invoke-GateResolution -Root $rootG5 -Draft $draftAccepted -Resolution 'accepted'
# off sidecar：临时切 off 跑一份，再切回 on（G5 只读 sidecar 状态，不 Resolve）
function Set-RootPolicyMode {
    param([string]$Root, [string]$State)
    $p = Join-Path $Root '.rdd\design-skills\policy.json'
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text -Path $p)
    $obj | Add-Member -NotePropertyName 'mode' -NotePropertyValue $State -Force
    Write-Utf8Text -Path $p -Text ($obj | ConvertTo-Json -Depth 10)
}
Set-RootPolicyMode -Root $rootG5 -State 'off'
$gRunOff = Invoke-GateCli -Root $rootG5 -Draft $draftOffSidecar -Trigger 'initial'
Set-RootPolicyMode -Root $rootG5 -State 'on'
$g5Index = [ordered]@{
    archive = '2026-12-07-ux-design-skill-injection'; note = 'g5'
    mockups = @(
        [ordered]@{ file = 'design/mockups/final-rejected.html'; requirement = '#2'; title = 'rejected'; spec = 'design/x-ux.md'; status = '定稿'; notes = @() },
        [ordered]@{ file = 'design/mockups/final-accepted.html'; requirement = '#2'; title = 'accepted'; spec = 'design/x-ux.md'; status = '定稿'; notes = @() },
        [ordered]@{ file = 'design/mockups/final-off.html'; requirement = '#2'; title = 'off'; spec = 'design/x-ux.md'; status = '定稿'; notes = @() }
    )
}
$g5IndexPath = Join-Path $rootG5 'design\mockups\final-index.json'
Write-Utf8Text -Path $g5IndexPath -Text ($g5Index | ConvertTo-Json -Depth 8)
$g5Before = Invoke-G5Probe -ArchiveRoot $rootG5 -FinalIndexPath $g5IndexPath
$g5ProblemsBefore = @($g5Before.problems)
$rejectedFlagged = (@($g5ProblemsBefore | Where-Object { $_ -match 'final-rejected\.html' -and $_ -match 'H-01' }).Count -ge 1)
$acceptedIgnored = (@($g5ProblemsBefore | Where-Object { $_ -match 'final-accepted\.html' }).Count -eq 0)
$offIgnored = (@($g5ProblemsBefore | Where-Object { $_ -match 'final-off\.html' }).Count -eq 0)
# 接受裁决后，同一稿不再被 G5 拒
$gRes2 = Invoke-GateResolution -Root $rootG5 -Draft $draftRejected -Resolution 'accepted'
$g5After = Invoke-G5Probe -ArchiveRoot $rootG5 -FinalIndexPath $g5IndexPath
$g5ProblemsAfter = @($g5After.problems)
$g5Ok = [bool]$g5Before.available -and $rejectedFlagged -and $acceptedIgnored -and $offIgnored -and ($g5ProblemsBefore.Count -eq 1) -and [bool]$g5After.available -and ($g5ProblemsAfter.Count -eq 0)
Assert-Tc 'TC-518' '两门单向一致 G5：未裁决拒收定稿被交付门拒（附规则 ID），accepted / off sidecar 放行；同一稿无两套矛盾结论（#4 验收 6）' $g5Ok ('available=' + $g5Before.available + ' before=' + ($g5ProblemsBefore -join ' || ') + ' afterCount=' + $g5ProblemsAfter.Count)

# ---------------------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------------------
$tcTotal = @($Script:Results).Count
$tcPass = @($Script:Results | Where-Object { $_.ok }).Count
$tcFail = $tcTotal - $tcPass
$sentinelFail = @($Script:Sentinel | Where-Object { -not $_.ok }).Count

$payload = [ordered]@{
    mode = 'full'
    at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    work = $Script:Work
    tc_total = $tcTotal
    tc_pass = $tcPass
    tc_fail = $tcFail
    sentinel_fail = $sentinelFail
    metrics = [ordered]@{
        avg_on_brief_chars = $avgOn
        avg_off_brief_chars = $avgOff
        avg_injection_delta = $avgDelta
        output_char_proxy = $outputProxy
        relative_amplification = $relativeAmplification
        relative_amplification_method = 'D20：整次子代理调用（输入+产出）字符代理；产出=归档真实视觉稿 HTML 字符中位数；dsh 无 usage 可读'
    }
    cases = @($Script:Results | ForEach-Object { [ordered]@{ id = $_.id; ok = $_.ok; name = $_.name; detail = $_.detail } })
}
Write-Utf8Text -Path (Join-Path $PSScriptRoot 'acceptance-run.json') -Text ($payload | ConvertTo-Json -Depth 8)

Write-Output ''
Write-Output ('RESULT: assert pass={0} fail={1} tc={2} sentinel_fail={3}' -f $tcPass, $tcFail, $tcTotal, $sentinelFail)
if ($tcFail -gt 0 -or $sentinelFail -gt 0) { exit 1 }
Write-Output 'RESULT: GREEN（阶段 S2 集成验收切片全绿）'
exit 0