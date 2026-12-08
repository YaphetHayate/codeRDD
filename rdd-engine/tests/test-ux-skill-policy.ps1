#Requires -Version 5.1
<#
.SYNOPSIS
  ux-skill-policy CLI 契约单测（%TEMP% 隔离根，零真仓污染）。

.DESCRIPTION
  覆盖：未初始化三态 / 坏 JSON 与 schema / 非法 mode 回落 / on 齐备 / on 缺 skill
  退出 2 点名 / 初始化后 off 放行 / 信号与覆盖优先级 / 显式 none 不改写 /
  post_generation 恒默认 / moments 适用性 / Inventory 钉住与 match / Layers 过滤与空集 /
  解析链首个含 index.json 者胜出 / off 态无 manual 留痕。
  退出码：0 全绿 / 1 有失败。
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$script:Work = Join-Path $env:TEMP ('test-ux-skill-policy-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:Cli = (Resolve-Path (Join-Path $PSScriptRoot '..\scripts\ux-skill-policy.ps1')).Path
$script:Results = New-Object System.Collections.ArrayList
$script:Pin = 'a' * 40

function Assert-True {
    param([bool]$Cond, [string]$Name, [string]$Detail = '')
    [void]$script:Results.Add(@{ name = $Name; ok = $Cond })
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Write-Utf8File {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-Cli {
    param([string[]]$Arguments, [string]$WorkDir)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Cli) + $Arguments |
        ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $psi.WorkingDirectory = $WorkDir
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.EnvironmentVariables['RDD_PROJECT_ROOT'] = $WorkDir
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    $json = $null
    try { $json = $stdout | ConvertFrom-Json } catch { }
    return @{ exit = $proc.ExitCode; stdout = $stdout; stderr = $stderr; json = $json }
}

function New-Fixture {
    param([string]$Name)
    $root = Join-Path $script:Work $Name
    $records = Join-Path $root '.rdd\skills\rdd-ux\references\design-skills'
    $skills = @(
        @{ skill = 'frontend-design'; moments = @('pre_brief', 'during_generation'); layer = 'craft'; usage = @('think', 'inject') },
        @{ skill = 'impeccable'; moments = @('post_generation'); layer = 'aesthetic'; usage = @('detect') },
        @{ skill = 'ui-ux-pro-max'; moments = @('pre_brief', 'during_generation'); layer = 'craft'; usage = @('think') },
        @{ skill = 'apple-design'; moments = @('pre_brief', 'during_generation'); layer = 'aesthetic'; usage = @('inject') }
    )
    $entries = @()
    foreach ($s in $skills) {
        $entries += @{
            skill = $s.skill; name = $s.skill; source = 'https://example.invalid/repo'
            pinned_ref = $script:Pin; subpath = 'skills/' + $s.skill; entry = 'SKILL.md'
            install_path = '.rdd/design-skills/installed/' + $s.skill
            install_cmd = 'ux-skill-install.cmd -Skill ' + $s.skill
            moments = $s.moments; ruleset_version = '1.0.0'
            reviewed_by = 'test'; record = $s.skill + '.json'
        }
        $rule = @{
            id = ($s.skill + '/C-001'); layer = $s.layer; usage = $s.usage
            text = ('rule for ' + $s.skill); source = 'SKILL.md#Test'
        }
        Write-Utf8File (Join-Path $records ($s.skill + '.json')) ((@{ skill = $s.skill; ruleset_version = '1.0.0'; generated_at = '2026-12-08T00:00:00Z'; rules = @($rule) } | ConvertTo-Json -Depth 8))
        New-Item -ItemType Directory -Path (Join-Path $root ('.rdd/design-skills/installed/' + $s.skill)) -Force | Out-Null
        Write-Utf8File (Join-Path $root ('.rdd/design-skills/installed/' + $s.skill + '/SKILL.md')) ('# ' + $s.skill)
    }
    Write-Utf8File (Join-Path $records 'index.json') ((@{ '$schema' = 'ux-design-skill-index'; skills = $entries } | ConvertTo-Json -Depth 8))
    Write-Utf8File (Join-Path $records 'policy.example.json') '{ "$schema": "ux-design-skill-policy", "mode": "off", "moments": {} }'
    return $root
}

function Set-Policy {
    param([string]$Root, [string]$Json)
    Write-Utf8File (Join-Path $Root '.rdd/design-skills/policy.json') $Json
}

function Get-OnPolicy {
    param([string]$During = 'frontend-design')
    return (@{
        '$schema' = 'ux-design-skill-policy'; mode = 'on'
        moments = @{ pre_brief = 'ui-ux-pro-max'; during_generation = $During; post_generation = 'impeccable' }
        style_signals = @(@{ skill = 'apple-design'; keywords = @('苹果风') })
    } | ConvertTo-Json -Depth 8)
}

function Test-Uninitialized {
    $root = New-Fixture 'uninitialized'
    $r = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($r.exit -eq 0 -and $r.json.state -eq 'uninitialized' -and $null -eq $r.json.mode -and (-not $r.json.degraded)) `
        '未初始化：无配置行 → state=uninitialized、mode=null、不降级、退出 0' $r.stdout
    Assert-True ($r.json.needsInitialization -eq $true -and $r.json.initialized -eq $false) `
        '未初始化：可派生初始化询问信号' $r.stdout
    $active = @($r.json.moments.PSObject.Properties | Where-Object { $_.Value })
    Assert-True ($active.Count -eq 0) `
        '未初始化：不激活任何时刻 skill' $r.stdout
}

function Test-BadPolicy {
    $root = New-Fixture 'bad-json'
    Set-Policy $root '{ "mode": "on"'
    $r = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($r.json.state -eq 'off' -and $r.json.degraded -and $r.json.notice) `
        '坏 JSON：回落 off + degraded + notice（不抛异常、不静默、不回未初始化）' $r.stdout
    $root2 = New-Fixture 'bad-schema'
    Set-Policy $root2 '{ "$schema": "wrong-schema", "mode": "on", "moments": { "pre_brief": "none", "during_generation": "none", "post_generation": "none" } }'
    $r2 = Invoke-Cli @('-Command', 'Resolve', '-Root', $root2, '-Json') $root2
    Assert-True ($r2.json.state -eq 'off' -and $r2.json.degraded) 'schema 非法：回落 off + degraded' $r2.stdout
    $root3 = New-Fixture 'bad-mode'
    Set-Policy $root3 '{ "mode": "active", "moments": {} }'
    $r3 = Invoke-Cli @('-Command', 'Resolve', '-Root', $root3, '-Json') $root3
    Assert-True ($r3.json.state -eq 'off' -and $r3.json.degraded) 'mode 非法：回落 off（不得当 on 或未初始化）' $r3.stdout
}

function Test-OnAndMissing {
    $root = New-Fixture 'on-ok'
    Set-Policy $root (Get-OnPolicy)
    $r = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($r.exit -eq 0 -and $r.json.state -eq 'on' -and $r.json.moments.during_generation -eq 'frontend-design') `
        'on 齐备：退出 0、三时刻生效值可读' $r.stdout
    $root2 = New-Fixture 'on-missing'
    Set-Policy $root2 (Get-OnPolicy)
    Remove-Item -Recurse -Force (Join-Path $root2 '.rdd/design-skills/installed/impeccable')
    $r2 = Invoke-Cli @('-Command', 'Preflight', '-Root', $root2, '-Json') $root2
    $named = @($r2.json.missing | ForEach-Object { $_.skill }) -contains 'impeccable'
    Assert-True ($r2.exit -eq 2 -and $named) 'on 缺 skill：Preflight 退出 2 并点名 missing' ($r2.stdout + $r2.stderr)
}

function Test-OffAllowsMissing {
    $root = New-Fixture 'off-missing'
    Set-Policy $root '{ "mode": "off" }'
    Remove-Item -Recurse -Force (Join-Path $root '.rdd/design-skills/installed')
    $r = Invoke-Cli @('-Preflight', '-Root', $root, '-Json') $root
    Assert-True ($r.exit -eq 0 -and $r.json.success -eq $true) '初始化后 off：skill 全缺也放行（不 fail-loud）' ($r.stdout + $r.stderr)
    $text = $r.stdout
    Assert-True ($text -notmatch 'manual') 'off 态无 shell 回退「manual」留痕' $text
}

function Test-Priority {
    $root = New-Fixture 'priority'
    Set-Policy $root (Get-OnPolicy)
    $r = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json', '-OverrideSkill', 'apple-design') $root
    Assert-True ($r.json.moments.during_generation -eq 'apple-design' -and $r.json.effective.source -eq 'user-override') `
        '用户覆盖优先：during_generation→apple-design、source=user-override' $r.stdout
    $policy = (Get-OnPolicy) | ConvertFrom-Json
    $policy.moments.during_generation = 'none'
    Set-Policy $root ($policy | ConvertTo-Json -Depth 8)
    $r2 = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json', '-OverrideSkill', 'apple-design') $root
    Assert-True ($r2.json.moments.during_generation -eq 'none') '显式 none 不被覆盖改写' $r2.stdout
    Set-Policy $root (Get-OnPolicy)
    $r3 = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json', '-SignalSkill', 'apple-design') $root
    Assert-True ($r3.json.moments.post_generation -eq 'impeccable' -and $r3.json.moments.pre_brief -eq 'apple-design') `
        '信号只替换 pre_brief / during_generation，post_generation 恒取默认' $r3.stdout
}

function Test-Applicability {
    $root = New-Fixture 'applicability'
    Set-Policy $root (Get-OnPolicy -During 'impeccable')
    $r = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($r.json.state -eq 'off' -and $r.json.degraded) 'moments 适用性：impeccable 不适用于 during_generation → fail-safe off' $r.stdout
}

function Test-InventoryAndLayers {
    $root = New-Fixture 'inventory'
    Write-Utf8File (Join-Path $root '.rdd/design-skills/lock.json') ((@{ skills = @{ 'frontend-design' = @{ pinned_ref = $script:Pin } } } | ConvertTo-Json -Depth 6))
    $r = Invoke-Cli @('-Command', 'Inventory', '-Root', $root, '-Json') $root
    $fd = @($r.json.skills | Where-Object { $_.skill -eq 'frontend-design' })[0]
    Assert-True ($r.json.record_root -and $fd.match -eq $true -and $fd.pinned_ref -eq $script:Pin) `
        'Inventory：输出解析根、钉住字段与 lock 比对 match' $r.stdout
    $l = Invoke-Cli @('-Command', 'Layers', '-Skill', 'frontend-design', '-Layer', 'craft', '-Usage', 'inject', '-Json') $root
    Assert-True ($l.exit -eq 0 -and @($l.json.rules).Count -eq 1 -and $l.json.totals.chars -gt 0) `
        'Layers：Layer / Usage AND 过滤与 totals' $l.stdout
    $empty = Invoke-Cli @('-Command', 'Layers', '-Skill', 'impeccable', '-Layer', 'craft', '-Json') $root
    Assert-True ($empty.exit -eq 0 -and @($empty.json.rules).Count -eq 0) 'Layers：空集返回 rules=[] 不报错' $empty.stdout
}

function Test-ManifestInstallPath {
    $root = New-Fixture 'manifest-path'
    $idxPath = Join-Path $root '.rdd\skills\rdd-ux\references\design-skills\index.json'
    $idx = Get-Content $idxPath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($e in @($idx.skills)) {
        $rel = '.custom/skills/' + $e.skill
        $e.install_path = $rel
        New-Item -ItemType Directory -Path (Join-Path $root $rel) -Force | Out-Null
        Write-Utf8File (Join-Path $root ($rel + '/SKILL.md')) ('# ' + $e.skill)
        Remove-Item -Recurse -Force (Join-Path $root ('.rdd/design-skills/installed/' + $e.skill))
    }
    Write-Utf8File $idxPath ($idx | ConvertTo-Json -Depth 8)
    Set-Policy $root (Get-OnPolicy)
    $r = Invoke-Cli @('-Preflight', '-Root', $root, '-Json') $root
    Assert-True ($r.exit -eq 0 -and $r.json.success -eq $true) `
        '存在性检查按 index.json 的 install_path（清单驱动，而非硬编码 installed/）' ($r.stdout + $r.stderr)
}

function Test-RecordChain {
    $root = New-Fixture 'chain'
    $shadow = Join-Path $root 'rdd-ux\references\design-skills'
    Write-Utf8File (Join-Path $shadow 'index.json') '{ "$schema": "ux-design-skill-index", "skills": [ { "skill": "shadow", "pinned_ref": "' + $script:Pin + '" } ] }'
    $r = Invoke-Cli @('-Command', 'Inventory', '-Root', $root, '-Json') $root
    $names = @($r.json.skills | ForEach-Object { $_.skill })
    Assert-True (($names -contains 'frontend-design') -and ($names -notcontains 'shadow')) `
        '解析链：多候选并存时首个含 index.json 者胜出' ($names -join ',')
}

function Test-PolicyExtensions {
    $root = New-Fixture 'extensions'
    $u = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    $props = @($u.json.extensions.PSObject.Properties)
    Assert-True ($u.exit -eq 0 -and $null -ne $u.json.extensions -and $props.Count -eq 0) `
        'extensions：未初始化态为空对象（#4 规则门读面不因缺键报错）' $u.stdout
    Set-Policy $root (@{
        '$schema' = 'ux-design-skill-policy'; mode = 'off'
        rule_gate = @{ warn_when_off = $false }
        third_party_toggle = 'kept'
    } | ConvertTo-Json -Depth 6)
    $o = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($o.json.state -eq 'off' -and $o.json.extensions.rule_gate.warn_when_off -eq $false -and $o.json.extensions.third_party_toggle -eq 'kept') `
        'extensions：off 态未知顶层键原值透传（rule_gate.warn_when_off 等扩展口经 CLI 单读面）' $o.stdout
    $on = Get-OnPolicy
    $onObj = $on | ConvertFrom-Json
    $onObj | Add-Member -NotePropertyName 'rule_gate' -NotePropertyValue (@{ warn_when_off = $true }) -Force
    Set-Policy $root ($onObj | ConvertTo-Json -Depth 8)
    $n = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($n.json.state -eq 'on' -and $n.json.extensions.rule_gate.warn_when_off -eq $true -and $n.json.moments.during_generation -eq 'frontend-design') `
        'extensions：on 态既有键语义不变、扩展键并存（只增不减）' $n.stdout
    Set-Policy $root '{ "mode": "on", broken'
    $b = Invoke-Cli @('-Command', 'Resolve', '-Root', $root, '-Json') $root
    Assert-True ($b.json.state -eq 'off' -and $b.json.degraded -and @($b.json.extensions.PSObject.Properties).Count -eq 0) `
        'extensions：策略损坏态回落 off + degraded 且 extensions 为空对象（不把半解析内容当扩展）' $b.stdout
}

try {
    New-Item -ItemType Directory -Path $script:Work -Force | Out-Null
    Test-Uninitialized
    Test-BadPolicy
    Test-OnAndMissing
    Test-OffAllowsMissing
    Test-Priority
    Test-Applicability
    Test-InventoryAndLayers
    Test-ManifestInstallPath
    Test-RecordChain
    Test-PolicyExtensions
} finally {
    if (Test-Path -LiteralPath $script:Work) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

$failed = @($script:Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2}' -f $script:Results.Count, ($script:Results.Count - $failed.Count), $failed.Count)
if ($failed.Count -gt 0) { exit 1 }
exit 0
