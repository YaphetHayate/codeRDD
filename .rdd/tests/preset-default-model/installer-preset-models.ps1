<#
.SYNOPSIS
    QA 验收套件 — 角色预设默认模型（preset-default-model）· 安装推荐值

.DESCRIPTION
    需求依据（AC6）：首次安装/升级且用户级配置不存在时，生成用户级推荐映射——
    PM/CTO/PLANNER（+AUDITOR 若存在）→ pro 档；UX/DEV/QA/EVAL/PSE + 探索 worker →
    flash 档；已存在则不覆盖；用户可手改；文档给出路径/格式/示例与强快说明。

    黑盒面：scripts/install-dsh-plugin.ps1 的组件安装器。用隔离 HOME（$env:USERPROFILE
    指向临时目录）+ PATH 上的 dsh 替身运行安装器，断言：
      TC-I01 首次安装写出 ~/.rdd/preset-models.json，10 个预设键齐全、强/快映射正确
      TC-I02 输出打印落盘路径（用户可据此手改）
      TC-I03 推荐值文件是合法 JSON 且以 UTF-8 无 BOM 落盘（可被配置解析器读入）
      TC-I04 已存在（手改过）→ 绝不覆盖（逐字节不变）
      TC-I05 手改后的映射在"升级重装"中原样保留

    运行：powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/preset-default-model/installer-preset-models.ps1
    退出码 0 = 全绿。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$installer = Join-Path $repoRoot 'scripts\install-dsh-plugin.ps1'
$tarball = Join-Path $repoRoot 'dist\plugin\dsh-rdd-explore.tgz'
if (-not (Test-Path -LiteralPath $installer)) { throw "installer not found: $installer" }
if (-not (Test-Path -LiteralPath $tarball)) { throw "tarball not found: $tarball" }

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

$Work = Join-Path $env:TEMP ('preset-models-installer-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$HomeRoot = Join-Path $Work 'home'
$FakeBin = Join-Path $Work 'bin'
New-Item -ItemType Directory -Path $HomeRoot, $FakeBin -Force | Out-Null
# `dsh plugin add` 替身：安装器只把 exit code 当判据（本轮验证的是配置生成，不是 pnpm 安装）
$fakeDsh = Join-Path $FakeBin 'dsh.cmd'
[System.IO.File]::WriteAllText($fakeDsh, "@echo off`r`nexit /b 0`r`n", (New-Object System.Text.UTF8Encoding($false)))

function Invoke-Installer {
    param([int]$Run)
    $env:USERPROFILE = $HomeRoot
    $env:PATH = $FakeBin + ';' + $env:PATH
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $installer -Tarball $tarball -Profile 'qa-probe' 2>&1 | Out-String
    return @{ exit = $LASTEXITCODE; raw = $out }
}

function Read-Mapping {
    param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    $obj = $text | ConvertFrom-Json
    return @{ bytes = $bytes; text = $text; obj = $obj }
}

try {
    $mappingFile = Join-Path $HomeRoot '.rdd\preset-models.json'
    $firstRun = Invoke-Installer -Run 1

    # ---------------- TC-I01 / TC-I02 / TC-I03 ----------------
    Assert-True (Test-Path -LiteralPath $mappingFile) 'TC-I01a 首次安装生成用户级推荐映射 ~/.rdd/preset-models.json'
    Assert-True ($firstRun.raw -match '\[seed\]' -and $firstRun.raw -match 'preset-models\.json') 'TC-I02 首次安装输出 [!] 打印落盘路径（用户可据此手改）' ($firstRun.raw)
    if (Test-Path -LiteralPath $mappingFile) {
        $first = Read-Mapping -Path $mappingFile
        $keys = @($first.obj.PSObject.Properties.Name)
        Assert-True ($keys.Count -eq 10) 'TC-I01b 映射覆盖 10 个预设（8 角色 + AUDITOR + 探索 worker）' ($keys -join ',')
        $strong = @('rdd-pm', 'rdd-cto', 'rdd-planner', 'rdd-auditor')
        $fast = @('rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-explore-worker')
        $strongOk = $true
        foreach ($k in $strong) {
            $e = $first.obj.$k
            if ($null -eq $e -or [string]$e.provider -ne 'deepseek' -or [string]$e.model -ne 'deepseek-v4-pro') { $strongOk = $false }
        }
        $fastOk = $true
        foreach ($k in $fast) {
            $e = $first.obj.$k
            if ($null -eq $e -or [string]$e.provider -ne 'deepseek' -or [string]$e.model -ne 'deepseek-v4-flash') { $fastOk = $false }
        }
        Assert-True $strongOk 'TC-I01c 强推理侧 PM/CTO/PLANNER/AUDITOR → deepseek/deepseek-v4-pro'
        Assert-True $fastOk 'TC-I01d 执行/探索侧 UX/DEV/QA/EVAL/PSE + rdd-explore-worker → deepseek/deepseek-v4-flash'
        # 无 BOM（配置解析器虽容忍 BOM，安装产物不应带）
        $hasBom = $first.bytes.Length -ge 3 -and $first.bytes[0] -eq 0xEF -and $first.bytes[1] -eq 0xBB -and $first.bytes[2] -eq 0xBF
        Assert-True (-not $hasBom) 'TC-I03 推荐值以 UTF-8 无 BOM 落盘且为合法 JSON'
    }

    # 第二跑：已存在 → 不覆盖（手改语义）
    if (Test-Path -LiteralPath $mappingFile) {
        $edited = Read-Mapping -Path $mappingFile
        $editedText = $edited.text -replace '"deepseek-v4-flash"', '"deepseek-v4-pro"'
        [System.IO.File]::WriteAllText($mappingFile, $editedText, (New-Object System.Text.UTF8Encoding($false)))
        $before = [System.IO.File]::ReadAllBytes($mappingFile)
        $second = Invoke-Installer -Run 2
        $after = [System.IO.File]::ReadAllBytes($mappingFile)

        # ---------------- TC-I04 / TC-I05 ----------------
        $sameBytes = ($before.Length -eq $after.Length) -and (@(for ($i = 0; $i -lt $before.Length; $i++) { if ($before[$i] -ne $after[$i]) { $i } }).Count -eq 0)
        Assert-True $sameBytes 'TC-I04 已存在的用户级配置在重装中逐字节不变（绝不覆盖手改）'
        Assert-True ($second.raw -match '\[skip\]' -and $second.raw -match 'preset-models\.json') 'TC-I05 安装输出显式说明保留既有映射（含路径）' ($second.raw)
    }
}
finally {
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

$failed = @($Results | Where-Object { -not $_.ok })
Write-Output ("`npreset-default-model (installer seed): {0}/{1} passed" -f ($Results.Count - $failed.Count), $Results.Count)
if ($failed.Count -gt 0) { exit 1 } else { exit 0 }