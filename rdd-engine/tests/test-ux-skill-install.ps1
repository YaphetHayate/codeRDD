#Requires -Version 5.1
<#
.SYNOPSIS
  ux-skill-install 单测（%TEMP% 隔离根 + 本地 source 仓库；零联网）。

.DESCRIPTION
  覆盖：首装 4→2 个 skill 就位 + lock 回执 + policy 落 off / 二次执行逐字节一致（幂等）/
  -Skill 子集 / 已有 policy 不被覆盖 / 任一 skill 拉取失败 → 退出 2、policy 不写、成功者留回执 /
  -WhatIf 零写入 / 非 40 位 pinned_ref → 退出 1。
  本地路径 source 会先用 git rev-parse 校验 HEAD；真实生产配方仍是 https 仓库。
  退出码：0 全绿 / 1 有失败。
#>
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$script:Work = Join-Path $env:TEMP ('test-ux-skill-install-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:Installer = (Resolve-Path (Join-Path $PSScriptRoot '..\scripts\ux-skill-install.ps1')).Path
$script:Results = New-Object System.Collections.ArrayList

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

function Invoke-Installer {
    param([string]$Root, [string[]]$Extra)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:Installer, '-Root', $Root, '-Json') + @($Extra)
    $psi.Arguments = (($argList | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
    $psi.WorkingDirectory = $Root
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    $json = $null
    try { $json = $stdout | ConvertFrom-Json } catch { }
    return @{ exit = $proc.ExitCode; stdout = $stdout; stderr = $stderr; json = $json }
}

function New-SourceRepo {
    param([string]$Path, [string[]]$Names)
    foreach ($n in $Names) {
        Write-Utf8File (Join-Path $Path ("skills/$n/SKILL.md")) ("# " + $n)
    }
    Push-Location $Path
    try {
        git init -q | Out-Null
        git config user.email 'test@example.invalid'
        git config user.name 'test'
        git add . | Out-Null
        git commit -qm 'fixture' | Out-Null
        return (git rev-parse HEAD).Trim()
    } finally { Pop-Location }
}

function New-Fixture {
    param([string]$Name, [string]$Sha, [string[]]$Skills, [string]$BadSkill)
    $root = Join-Path $script:Work $Name
    $source = Join-Path $root 'source'
    New-Item -ItemType Directory -Path $source -Force | Out-Null
    $names = @($Skills | ForEach-Object { $_ })
    $sha = New-SourceRepo $source $names
    $records = Join-Path $root '.rdd\skills\rdd-ux\references\design-skills'
    $entries = @()
    foreach ($s in $Skills) {
        $pin = if ($s -eq $BadSkill) { 'b' * 40 } else { $sha }
        $entries += @{
            skill = $s; name = $s; source = $source; pinned_ref = $pin
            subpath = ('skills/' + $s); entry = 'SKILL.md'
            install_path = ('.rdd/design-skills/installed/' + $s)
            install_cmd = ('ux-skill-install.cmd -Skill ' + $s)
            moments = @('pre_brief'); ruleset_version = '1.0.0'; record = ($s + '.json')
        }
        Write-Utf8File (Join-Path $records ($s + '.json')) '{"skill":"' + $s + '","rules":[]}'
    }
    Write-Utf8File (Join-Path $records 'index.json') ((@{ '$schema' = 'ux-design-skill-index'; skills = $entries } | ConvertTo-Json -Depth 8))
    Write-Utf8File (Join-Path $records 'policy.example.json') '{ "$schema": "ux-design-skill-policy", "mode": "on", "moments": { "pre_brief": "none", "during_generation": "none", "post_generation": "none" } }'
    return $root
}

function Get-Snapshot {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)
    return (($files | ForEach-Object {
        $_.FullName.Substring($Path.Length) + ':' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
    }) -join '|')
}

function Test-FirstInstall {
    $root = New-Fixture 'first' $null @('foo', 'bar')
    $r = Invoke-Installer $root @()
    $policy = Join-Path $root '.rdd/design-skills/policy.json'
    $installed = @($r.json.skills | Where-Object { $_.status -eq 'installed' }).Count
    Assert-True ($r.exit -eq 0 -and $installed -eq 2 -and (Test-Path $policy)) `
        '首装：2 个 skill 就位、退出 0、policy 创建' ($r.stdout + $r.stderr)
    $lock = Get-Content (Join-Path $root '.rdd/design-skills/lock.json') -Raw | ConvertFrom-Json
    Assert-True ($lock.skills.foo.pinned_ref -eq (Get-Content (Join-Path $root '.rdd/skills/rdd-ux/references/design-skills/index.json') -Raw | ConvertFrom-Json).skills[0].pinned_ref) `
        '首装：lock 回写实际 pinned_ref' $r.stdout
    $r.json.policy.mode | Out-Null
    $p = Get-Content $policy -Raw | ConvertFrom-Json
    Assert-True ($p.mode -eq 'off') '首装：policy 默认落 off' ($p | ConvertTo-Json)
    $snap1 = Get-Snapshot (Join-Path $root '.rdd')
    $r2 = Invoke-Installer $root @()
    $snap2 = Get-Snapshot (Join-Path $root '.rdd')
    Assert-True ($r2.exit -eq 0 -and $snap1 -eq $snap2) '幂等：二次执行退出 0 且 .rdd 快照逐字节一致' $r2.stdout
}

function Test-SubsetAndPolicyKept {
    $root = New-Fixture 'subset' $null @('foo', 'bar')
    $r = Invoke-Installer $root @('-Skill', 'foo')
    $bar = Join-Path $root '.rdd/design-skills/installed/bar'
    $foo = Join-Path $root '.rdd/design-skills/installed/foo'
    Assert-True ($r.exit -eq 0 -and (Test-Path $foo) -and -not (Test-Path $bar)) '-Skill 子集：只装指定 skill' $r.stdout
    Write-Utf8File (Join-Path $root '.rdd/design-skills/policy.json') '{ "mode": "on" }'
    $r2 = Invoke-Installer $root @('-Mode', 'off')
    $p = Get-Content (Join-Path $root '.rdd/design-skills/policy.json') -Raw | ConvertFrom-Json
    Assert-True ($r2.exit -eq 0 -and $p.mode -eq 'on') '已有 policy 不被覆盖（-Mode off 不生效）' $r2.stdout
}

function Test-FailureKeepsSuccess {
    $root = New-Fixture 'failure' $null @('foo', 'bar') 'bar'
    $r = Invoke-Installer $root @()
    $policy = Join-Path $root '.rdd/design-skills/policy.json'
    $foo = Join-Path $root '.rdd/design-skills/installed/foo'
    Assert-True ($r.exit -eq 2 -and (Test-Path $foo) -and -not (Test-Path $policy)) `
        '失败：退出 2、成功者保留、policy 不写（可续跑）' ($r.stdout + $r.stderr)
}

function Test-WhatIf {
    $root = New-Fixture 'whatif' $null @('foo')
    $before = Get-Snapshot (Join-Path $root '.rdd')
    $r = Invoke-Installer $root @('-WhatIf')
    $after = Get-Snapshot (Join-Path $root '.rdd')
    Assert-True ($r.exit -eq 0 -and $before -eq $after -and -not (Test-Path (Join-Path $root '.rdd/design-skills/policy.json'))) `
        '-WhatIf：零写入' ($r.stdout + $r.stderr)
}

function Test-BadPin {
    $root = Join-Path $script:Work 'badpin'
    $records = Join-Path $root '.rdd\skills\rdd-ux\references\design-skills'
    Write-Utf8File (Join-Path $records 'index.json') '{ "$schema": "ux-design-skill-index", "skills": [ { "skill": "foo", "source": "C:/nope", "pinned_ref": "abc", "subpath": "skills/foo", "entry": "SKILL.md", "record": "foo.json" } ] }'
    Write-Utf8File (Join-Path $records 'foo.json') '{"skill":"foo","rules":[]}'
    Write-Utf8File (Join-Path $records 'policy.example.json') '{ "mode": "off" }'
    $r = Invoke-Installer $root @()
    Assert-True ($r.exit -eq 1) '非 40 位 pinned_ref：退出 1（用法/配置错误）' ($r.stdout + $r.stderr)
}

try {
    New-Item -ItemType Directory -Path $script:Work -Force | Out-Null
    Test-FirstInstall
    Test-SubsetAndPolicyKept
    Test-FailureKeepsSuccess
    Test-WhatIf
    Test-BadPin
} finally {
    if (Test-Path -LiteralPath $script:Work) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

$failed = @($script:Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ('SUMMARY total={0} passed={1} failed={2}' -f $script:Results.Count, ($script:Results.Count - $failed.Count), $failed.Count)
if ($failed.Count -gt 0) { exit 1 }
exit 0
