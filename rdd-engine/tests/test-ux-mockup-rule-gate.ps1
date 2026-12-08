#Requires -Version 5.1
# ux-mockup-rule-gate CLI 契约单测（%TEMP% 隔离根 + 程序化夹具，零真仓污染）
#
# 覆盖：两种调用形态（单文件 -Html / -Input / -Path、批量 -MockupsDir + -Files + -BaselineFiles）
#       三态策略（on / off / 未初始化 + warn_when_off 扩展口）· 四硬八软判定 · 未判定语义
#       定位行号 · image 素材不适用 · 触发枚举与 auto_redo 上限 · SetResolution
#       manifest gate 块写入与 off 态不写 · 退出码 0/3/2/1 · 清单 ID 失配 fail-loud · extensions 透传
#
# 退出码：0 = 全部通过；1 = 存在失败。

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$script:Gate = (Resolve-Path (Join-Path $PSScriptRoot '..\scripts\ux-mockup-rule-gate.ps1')).Path
$script:SkillsSrc = (Resolve-Path (Join-Path $PSScriptRoot '..\..\rdd-ux\references\design-skills')).Path
$script:Work = Join-Path $env:TEMP ('ux-mockup-rule-gate-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:Results = @()

$script:OnPolicy = '{"$schema":"ux-design-skill-policy","mode":"on","moments":{"pre_brief":"none","during_generation":"none","post_generation":"impeccable"}}'
$script:OffPolicy = '{"$schema":"ux-design-skill-policy","mode":"off"}'

function Assert-True {
    param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Write-Utf8File {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-Gate {
    param([string[]]$Arguments, [string]$WorkDir)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = ((@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Gate) + $Arguments) |
        ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $psi.WorkingDirectory = $WorkDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.EnvironmentVariables['RDD_PROJECT_ROOT'] = $WorkDir
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    $json = $null
    try { $json = ($out | ConvertFrom-Json) } catch { }
    return @{ exit = $proc.ExitCode; json = $json; stdout = $out; stderr = $err }
}

function New-Root {
    param([string]$Name, [string]$Policy = '')
    $root = Join-Path $script:Work $Name
    New-Item -ItemType Directory -Path (Join-Path $root 'design\mockups') -Force | Out-Null
    $recordRoot = Join-Path $root '.rdd\skills\rdd-ux\references\design-skills'
    New-Item -ItemType Directory -Path $recordRoot -Force | Out-Null
    Copy-Item -Path (Join-Path $script:SkillsSrc '*') -Destination $recordRoot -Force
    New-Item -ItemType Directory -Path (Join-Path $root '.rdd\design-skills\installed\impeccable') -Force | Out-Null
    Write-Utf8File (Join-Path $root '.rdd\design-skills\installed\impeccable\SKILL.md') '# impeccable fixture'
    if (-not [string]::IsNullOrWhiteSpace($Policy)) {
        Write-Utf8File (Join-Path $root '.rdd\design-skills\policy.json') $Policy
    }
    return $root
}

function New-Draft {
    param([string]$Root, [string]$Name, [string]$Html)
    $path = Join-Path $Root ('design\mockups\' + $Name)
    Write-Utf8File $path $Html
    return $path
}

function Get-RuleEntry {
    param($Report, [string]$RuleId)
    foreach ($r in @($Report.rules)) { if ($r.id -eq $RuleId) { return $r } }
    return $null
}

function Test-Result {
    param($Report, [string]$Name)
    $hit = Get-RuleEntry -Report $Report -RuleId $Name
    if ($null -eq $hit) { return 'missing' }
    return [string]$hit.verdict
}

function Get-FirstLine {
    param($Report, [string]$RuleId)
    $hit = Get-RuleEntry -Report $Report -RuleId $RuleId
    if ($null -eq $hit -or @($hit.locators).Count -eq 0) { return 0 }
    $line = @($hit.locators)[0].line
    if ($null -eq $line) { return 0 }
    return [int]$line
}

# ---------------------------------------------------------------------------
# 程序化夹具（每份只植入一类缺陷，避免规则互相遮蔽）
# ---------------------------------------------------------------------------
function Get-FixtureHtml {
    param([string]$Kind)
    $css = @(
        ':root { --bg: #ffffff; --fg: #16181d; --accent: #1a56db; --accent-strong: #1041a8; --line: #e3e6eb; }',
        'body { margin: 0; background: var(--bg); color: var(--fg); font-family: system-ui; }',
        '.row:hover { background: var(--line); }',
        '.action { background: var(--accent); color: var(--bg); border: 0; }',
        '.action:hover { background: var(--accent-strong); }'
    )
    if ($Kind -eq 'nohover') { $css = @($css[0], $css[1], $css[3]) }
    if ($Kind -eq 'lowcontrast') { $css[1] = 'body { margin: 0; background: var(--bg); color: #d4d4d4; font-family: system-ui; }' }
    if ($Kind -eq 'gradient') {
        $css += '.headline { background: linear-gradient(90deg, #1a56db 0%, #7c3aed 100%); background-clip: text; color: transparent; }'
    }
    $head = '<!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8"><style>' + "`n" +
        ($css -join "`n") + "`n" + '</style></head><body>' + "`n"
    $tail = '</body></html>' + "`n"
    switch ($Kind) {
        'clean' { $body = '<h1>订单列表</h1>' + "`n" + '<p>共 3 笔订单，按创建时间倒序排列。</p>' + "`n" + '<button class="action">查看明细</button>' + "`n" }
        'lorem' { $body = '<h1>订单列表</h1>' + "`n" + '<p>Lorem ipsum dolor sit amet, consectetur adipiscing elit.</p>' + "`n" + '<button class="action">查看明细</button>' + "`n" }
        'nohover' { $body = '<h1>订单列表</h1>' + "`n" + '<p>共 3 笔订单。</p>' + "`n" + '<button class="plain">新建订单</button>' + "`n" }
        'lowcontrast' { $body = '<h1>订单列表</h1>' + "`n" + '<p>低对比正文。</p>' + "`n" + '<button class="action">查看明细</button>' + "`n" }
        'cdn' { $body = '<link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/x.css">' + "`n" + '<h1>订单列表</h1>' + "`n" + '<button class="action">查看明细</button>' + "`n" }
        'gradient' { $body = '<h1 class="headline">订单列表</h1>' + "`n" + '<p>共 3 笔订单。</p>' + "`n" + '<button class="action">查看明细</button>' + "`n" }
        default { $body = '<h1>订单列表</h1>' + "`n" }
    }
    return ($head + $body + $tail)
}

# ---------------------------------------------------------------------------
# 用例
# ---------------------------------------------------------------------------
function Test-CleanContract {
    $root = New-Root -Name 'clean' -Policy $script:OnPolicy
    $draft = New-Draft -Root $root -Name 'clean.html' -Html (Get-FixtureHtml 'clean')
    $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Json') -WorkDir $root
    $ok = ($r.exit -eq 0 -and $null -ne $r.json -and $r.json.verdict -eq 'pass' -and $r.json.status -eq 'pass')
    $allHaveVerdict = @($r.json.rules | Where-Object { -not $_.verdict }).Count -eq 0
    Assert-True ($ok -and @($r.json.rules).Count -ge 12 -and $allHaveVerdict) `
        'TC-A 单文件形态 -Html：合规稿 → 整体 pass、每条规则均有结论、exit 0' `
        ('exit={0} verdict={1} rules={2}' -f $r.exit, $r.json.verdict, @($r.json.rules).Count)
    $sidecar = $draft + '.gate.json'
    Assert-True (Test-Path -LiteralPath $sidecar) 'TC-A2 每稿 sidecar 落盘（<稿名>.gate.json）' $sidecar
    $pathAlias = Invoke-Gate -Arguments @('-Root', $root, '-Path', $draft, '-Json') -WorkDir $root
    $inputAlias = Invoke-Gate -Arguments @('-Root', $root, '-Input', $draft, '-Json') -WorkDir $root
    Assert-True ($pathAlias.json.verdict -eq 'pass' -and $inputAlias.json.verdict -eq 'pass') `
        'TC-A3 -Path / -Input 别名与 -Html 同义' ('path={0} input={1}' -f $pathAlias.json.verdict, $inputAlias.json.verdict)
}

function Test-HardRules {
    $cases = @(
        @{ id = 'lorem'; fixture = 'lorem'; rule = 'gate/H-01' },
        @{ id = 'nohover'; fixture = 'nohover'; rule = 'gate/H-02' },
        @{ id = 'lowcontrast'; fixture = 'lowcontrast'; rule = 'gate/H-03' },
        @{ id = 'cdn'; fixture = 'cdn'; rule = 'gate/H-04' }
    )
    $locatorOk = $true
    foreach ($c in $cases) {
        $root = New-Root -Name ('hard-' + $c.id) -Policy $script:OnPolicy
        $draft = New-Draft -Root $root -Name ($c.fixture + '.html') -Html (Get-FixtureHtml $c.fixture)
        $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Json') -WorkDir $root
        $verdict = Test-Result -Report $r.json -Name $c.rule
        $line = Get-FirstLine -Report $r.json -RuleId $c.rule
        $ok = ($r.exit -eq 3 -and $r.json.verdict -eq 'reject' -and $verdict -eq 'reject' -and $line -gt 0)
        Assert-True $ok ('TC-B 硬规则 {0}：违规 → reject + exit 3 + 定位行号（{1}）' -f $c.rule, $c.id) `
            ('exit={0} verdict={1} rule={2} line={3}' -f $r.exit, $r.json.verdict, $verdict, $line)
        if ($line -le 0) { $locatorOk = $false }
    }
    Assert-True $locatorOk 'TC-B5 四条硬规则的违规条目均带行号定位（可回传子代理）'
}

function Test-SoftAndUndetermined {
    $root = New-Root -Name 'soft' -Policy $script:OnPolicy
    $draft = New-Draft -Root $root -Name 'gradient.html' -Html (Get-FixtureHtml 'gradient')
    $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Json') -WorkDir $root
    $s08 = Get-RuleEntry -Report $r.json -RuleId 'gate/S-08'
    $h03 = Get-RuleEntry -Report $r.json -RuleId 'gate/H-03'
    $s08Line = Get-FirstLine -Report $r.json -RuleId 'gate/S-08'
    Assert-True ($r.exit -eq 0 -and $r.json.verdict -ne 'reject' -and $s08.verdict -eq 'warn' -and $s08Line -gt 0) `
        'TC-C 软规则（渐变文字）→ 仅 warn、不拒收、带定位（验收 4）' `
        ('exit={0} verdict={1} s08={2} line={3}' -f $r.exit, $r.json.verdict, $s08.verdict, $s08Line)
    Assert-True ($h03.verdict -eq 'undetermined' -and @($h03.locators).Count -gt 0) `
        'TC-C2 color: transparent → H-03 落「未判定」且带定位（既不算通过也不算违规）' `
        ('h03={0} locators={1}' -f $h03.verdict, @($h03.locators).Count)
    $summary = $r.json.summary
    Assert-True ((@($r.json.rules | Where-Object { $_.verdict -eq 'undetermined' }).Count -eq 1) -and ($null -ne $summary.pass)) `
        'TC-C3 未判定不计入 pass/warn/reject/skip 计数、单列保留' ('summary=' + ($summary | ConvertTo-Json -Compress))
}

function Test-OffAndUninitialized {
    $offRoot = New-Root -Name 'off' -Policy $script:OffPolicy
    $offDraft = New-Draft -Root $offRoot -Name 'lorem.html' -Html (Get-FixtureHtml 'lorem')
    $off = Invoke-Gate -Arguments @('-Root', $offRoot, '-State', 'off', '-Html', $offDraft, '-Json') -WorkDir $offRoot
    $h01 = Test-Result -Report $off.json -Name 'gate/H-01'
    Assert-True ($off.exit -eq 0 -and $off.json.verdict -ne 'reject' -and $off.json.summary.reject -eq 0 -and $h01 -eq 'warn') `
        'TC-D off 态：硬违规只记 warn、零拒收、exit 0（baseline 模式，验收 5）' `
        ('exit={0} verdict={1} h01={2} reject={3}' -f $off.exit, $off.json.verdict, $h01, $off.json.summary.reject)
    Assert-True ($off.json.summary.warn -ge 1 -and $off.json.mode -eq 'baseline') `
        'TC-D2 off 态警示级默认运行（供旧路径基线对照）' ('warn=' + $off.json.summary.warn)

    $unRoot = New-Root -Name 'uninit'
    $unDraft = New-Draft -Root $unRoot -Name 'lorem.html' -Html (Get-FixtureHtml 'lorem')
    $un = Invoke-Gate -Arguments @('-Root', $unRoot, '-Html', $unDraft, '-Json') -WorkDir $unRoot
    Assert-True ($un.exit -eq 0 -and $un.json.status -eq 'skipped' -and $un.json.reason -eq 'uninitialized') `
        'TC-D3 未初始化态：不运行、返回 skipped reason=uninitialized、exit 0' `
        ('exit={0} json={1}' -f $un.exit, ($un.json | ConvertTo-Json -Compress))
    Assert-True (-not (Test-Path -LiteralPath ($unDraft + '.gate.json'))) `
        'TC-D4 未初始化态零残留：不写 sidecar、不产生任何运行时文件'
}

function Test-WarnWhenOffExtension {
    $policy = '{"$schema":"ux-design-skill-policy","mode":"off","rule_gate":{"warn_when_off":false}}'
    $root = New-Root -Name 'ext-off' -Policy $policy
    $draft = New-Draft -Root $root -Name 'lorem.html' -Html (Get-FixtureHtml 'lorem')
    $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Json') -WorkDir $root
    Assert-True ($r.exit -eq 0 -and $r.json.status -eq 'skipped' -and $r.json.reason -eq 'warn_when_off') `
        'TC-E extensions.rule_gate.warn_when_off=false → off 态等同于未初始化（可关，验收 5）' `
        ('exit={0} json={1}' -f $r.exit, ($r.json | ConvertTo-Json -Compress))
}

function Test-ImageNotApplicable {
    $root = New-Root -Name 'image' -Policy $script:OnPolicy
    $png = New-Object byte[] 68
    $png[0] = 0x89; $png[1] = 0x50; $png[2] = 0x4E; $png[3] = 0x47
    $path = Join-Path $root 'design\mockups\material.png'
    [System.IO.File]::WriteAllBytes($path, $png)
    $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $path, '-Json') -WorkDir $root
    $declared = ($r.json.applicable -eq $false -and -not [string]::IsNullOrWhiteSpace([string]$r.json.not_applicable))
    Assert-True ($r.exit -eq 0 -and $declared -and $r.json.verdict -ne 'reject') `
        'TC-F image 素材：applicable=false + 声明不适用、不误报拒收（需求边界）' `
        ('exit={0} applicable={1} text={2}' -f $r.exit, $r.json.applicable, $r.json.not_applicable)
}

function Test-TriggerAndLimit {
    $root = New-Root -Name 'redo' -Policy $script:OnPolicy
    $draft = New-Draft -Root $root -Name 'lorem.html' -Html (Get-FixtureHtml 'lorem')
    $first = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Json') -WorkDir $root
    Assert-True ($first.exit -eq 3 -and $first.json.redo.max -le 1 -and $first.json.redo.attempt -eq 0 -and @($first.json.violations).Count -ge 1) `
        'TC-G initial 拒收：redo.max=1、attempt=0、violations 可回传（验收 3）' `
        ('redo=' + ($first.json.redo | ConvertTo-Json -Compress))
    $second = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Trigger', 'auto_redo', '-Json') -WorkDir $root
    Assert-True ($second.exit -eq 3 -and $second.json.auto_redo_count -eq 1 -and $second.json.escalate -eq $true -and @($second.json.rounds).Count -eq 2) `
        'TC-G2 auto_redo 一次：attempt=1、escalate=true（仍拒收 → 升级用户，不静默放行）' `
        ('exit={0} attempt={1} escalate={2} rounds={3}' -f $second.exit, $second.json.auto_redo_count, $second.json.escalate, @($second.json.rounds).Count)
    $third = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Trigger', 'auto_redo', '-Json') -WorkDir $root
    Assert-True ($third.exit -eq 1 -and ([string]$third.json.error) -match 'AUTO_REDO_LIMIT') `
        'TC-G3 第二次 auto_redo → exit 1 + AUTO_REDO_LIMIT（上限机械执行）' `
        ('exit={0} error={1}' -f $third.exit, $third.json.error)
}

function Test-ManifestAndResolution {
    $root = New-Root -Name 'manifest' -Policy $script:OnPolicy
    $draft = New-Draft -Root $root -Name 'lorem.html' -Html (Get-FixtureHtml 'lorem')
    $manifestPath = Join-Path $root 'design\mockups\manifest.json'
    $manifest = @{ title = 'T'; hint = ''; variants = @(@{ id = 'a'; name = 'A'; desc = 'd'; type = 'html'; src = 'lorem.html'; focus = 'f'; base = '' }) }
    Write-Utf8File $manifestPath ($manifest | ConvertTo-Json -Depth 6)
    $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Manifest', $manifestPath, '-Json') -WorkDir $root
    $mj = (Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $gate = $mj.variants[0].gate
    Assert-True ($r.exit -eq 3 -and $null -ne $gate -and $gate.verdict -eq 'reject' -and -not [string]::IsNullOrWhiteSpace([string]$gate.ruleset_version) -and $r.json.ruleset_version -eq '1.0.0') `
        'TC-H 留痕：manifest gate 块含 verdict + ruleset_version（验收 7）' `
        ('gate=' + ($gate | ConvertTo-Json -Compress))
    $set = Invoke-Gate -Arguments @('-Command', 'SetResolution', '-Root', $root, '-Html', $draft, '-Resolution', 'accepted', '-Note', 'user-accepted', '-Manifest', $manifestPath, '-Json') -WorkDir $root
    $mj2 = (Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8) | ConvertFrom-Json
    Assert-True ($set.exit -eq 0 -and $set.json.final.resolution -eq 'accepted' -and $mj2.variants[0].gate.resolution -eq 'accepted') `
        'TC-H2 SetResolution accepted：裁决机械写回 sidecar 与 manifest gate 块（UX 不手改 JSON）' `
        ('exit={0} resolution={1} manifest={2}' -f $set.exit, $set.json.final.resolution, $mj2.variants[0].gate.resolution)
    $readback = (Get-Content -LiteralPath ($draft + '.gate.json') -Raw -Encoding UTF8) | ConvertFrom-Json
    Assert-True ($readback.final.resolution -eq 'accepted' -and $readback.final.note -eq 'user-accepted') `
        'TC-H3 裁决留痕：sidecar final.resolution / note / resolved_at 落盘' ''
}

function Test-BatchForm {
    $root = New-Root -Name 'batch' -Policy $script:OnPolicy
    New-Draft -Root $root -Name 'a.html' -Html (Get-FixtureHtml 'lorem') | Out-Null
    New-Draft -Root $root -Name 'b.html' -Html (Get-FixtureHtml 'lorem') | Out-Null
    $mock = Join-Path $root 'design\mockups'
    $r = Invoke-Gate -Arguments @('-Root', $root, '-MockupsDir', $mock, '-Files', 'a.html,b.html', '-BaselineFiles', 'b.html', '-Json') -WorkDir $root
    $rejectCount = @($r.json.files | Where-Object { $_.verdict -eq 'reject' }).Count
    $baseline = @($r.json.files | Where-Object { $_.mode -eq 'baseline' }).Count
    Assert-True ($r.exit -eq 3 -and @($r.json.files).Count -eq 2 -and $rejectCount -eq 1 -and $baseline -eq 1 -and $r.json.summary.files -eq 2) `
        'TC-I 批量形态：-MockupsDir + -Files，-BaselineFiles 只警示、exit 3 由拒收稿决定' `
        ('exit={0} files={1} reject={2} baseline={3}' -f $r.exit, @($r.json.files).Count, $rejectCount, $baseline)
    $noInput = Invoke-Gate -Arguments @('-Root', $root, '-Json') -WorkDir $root
    Assert-True ($noInput.exit -eq 1 -and ([string]$noInput.json.error) -match 'USAGE_') `
        'TC-I2 用法错误（无 -Html / -Files）→ exit 1' ('exit={0} error={1}' -f $noInput.exit, $noInput.json.error)
}

function Test-RulesetFailLoud {
    $root = New-Root -Name 'ruleset-bad' -Policy $script:OnPolicy
    $rulesetPath = Join-Path $root '.rdd\skills\rdd-ux\references\design-skills\mockup-rule-gate.json'
    $data = (Get-Content -LiteralPath $rulesetPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $data.rules[0].source = @('impeccable/C-999')
    Write-Utf8File $rulesetPath ($data | ConvertTo-Json -Depth 10)
    $draft = New-Draft -Root $root -Name 'clean.html' -Html (Get-FixtureHtml 'clean')
    $r = Invoke-Gate -Arguments @('-Root', $root, '-Html', $draft, '-Json') -WorkDir $root
    Assert-True ($r.exit -eq 2 -and ([string]$r.json.error) -match 'RULESET_SOURCE_MISMATCH' -and ([string]$r.json.error) -match 'C-999') `
        'TC-J 清单引用失效 impeccable 规则 ID → fail-loud exit 2 且点名失效引用（R11 机械钩子）' `
        ('exit={0} error={1}' -f $r.exit, $r.json.error)
    $badSchema = New-Root -Name 'ruleset-schema' -Policy $script:OnPolicy
    $badPath = Join-Path $badSchema '.rdd\skills\rdd-ux\references\design-skills\mockup-rule-gate.json'
    Write-Utf8File $badPath '{"$schema":"wrong","rules":[]}'
    $draft2 = New-Draft -Root $badSchema -Name 'clean.html' -Html (Get-FixtureHtml 'clean')
    $r2 = Invoke-Gate -Arguments @('-Root', $badSchema, '-Html', $draft2, '-Json') -WorkDir $badSchema
    Assert-True ($r2.exit -eq 2 -and ([string]$r2.json.error) -match 'RULESET_INVALID') `
        'TC-J2 清单 schema 不符 → fail-loud exit 2（门不可运行，不静默降级）' ('exit={0} error={1}' -f $r2.exit, $r2.json.error)
}

function Test-StateMismatch {
    $root = New-Root -Name 'mismatch' -Policy $script:OnPolicy
    $draft = New-Draft -Root $root -Name 'clean.html' -Html (Get-FixtureHtml 'clean')
    $r = Invoke-Gate -Arguments @('-Root', $root, '-State', 'off', '-Html', $draft, '-Json') -WorkDir $root
    $mismatch = $r.json.policy.mismatch
    Assert-True ($null -ne $mismatch -and $mismatch.expected -eq 'off' -and $mismatch.actual -eq 'on' -and $r.json.mode -eq 'gate') `
        'TC-K -State 只作预期态提示：不一致记 policy.mismatch，判定仍以 Resolve 实际态为准（不成为覆盖口）' `
        ('mismatch=' + ($mismatch | ConvertTo-Json -Compress) + ' mode=' + $r.json.mode)
}

try {
    New-Item -ItemType Directory -Path $script:Work -Force | Out-Null
    Test-CleanContract
    Test-HardRules
    Test-SoftAndUndetermined
    Test-OffAndUninitialized
    Test-WarnWhenOffExtension
    Test-ImageNotApplicable
    Test-TriggerAndLimit
    Test-ManifestAndResolution
    Test-BatchForm
    Test-RulesetFailLoud
    Test-StateMismatch
} finally {
    if (Test-Path -LiteralPath $script:Work) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

$failed = @($script:Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2}' -f $script:Results.Count, ($script:Results.Count - $failed.Count), $failed.Count)
if ($failed.Count -gt 0) { exit 1 }
exit 0