# bom-guard-acceptance.ps1 — 引擎脚本 BOM 守卫黑盒验收套件（#7 · archive 2026-12-11-ux-flow-sequencing-gates）
#
# 独立运行（零外部依赖、零网络；退出码 0 = 全部断言通过，1 = 有断言失败）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .rdd\tests\engine-script-bom-guard\bom-guard-acceptance.ps1
#
# 覆盖验收标准：1（存在 / 单条命令 / 输出可读 / 退出码即红绿）、2（缺 BOM 且含非 ASCII 才违规；
# 非中文的非 ASCII 同判；纯 ASCII 无 BOM 不误报）、3（递归全量、免白名单、事故文件均在覆盖内）、
# 4（当前工作树绿）、5（抹 BOM 即红、补回即绿、守卫自身不改字节）、6（运行命令登记进归档集成验收清单，
# 判定规则与用法在守卫头注释单源）、7（守卫自身带 BOM 且 PS5.1 可解析；T6 局部自检保留未降覆盖）。
#
# 红绿可逆验证在**字节等价的临时副本**上做（rdd-flow.ps1 与 recallers/lexical.ps1 的真实字节），
# 不碰共享工作树的在盘引擎脚本；副本在临时目录内被抹 BOM / 补回，结束后整树清理。

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$Guard = Join-Path $RepoRoot 'rdd-engine\tests\test-engine-script-bom-guard.ps1'
$EngineScripts = Join-Path $RepoRoot 'rdd-engine\scripts'
$IntegrationDoc = Join-Path $RepoRoot '.rdd\changes\archive\2026-12-11-ux-flow-sequencing-gates\tests\integration-acceptance.md'
$InterfaceTest = Join-Path $RepoRoot 'rdd-engine\tests\test-interface-doc-alignment.ps1'

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Get-FileText { param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Test-Utf8Bom { param([string]$Path)
    $b = [System.IO.File]::ReadAllBytes($Path)
    return ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
}

function New-FixtureFile { param([string]$Path, [string]$Text, [bool]$WithBom)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    $payload = [System.Text.Encoding]::UTF8.GetBytes($Text)
    if ($WithBom) {
        $all = New-Object 'byte[]' ($payload.Length + 3)
        $all[0] = 0xEF; $all[1] = 0xBB; $all[2] = 0xBF
        [System.Array]::Copy($payload, 0, $all, 3, $payload.Length)
        [System.IO.File]::WriteAllBytes($Path, $all)
    }
    else {
        [System.IO.File]::WriteAllBytes($Path, $payload)
    }
}

function Remove-Bom { param([string]$Path)
    $b = [System.IO.File]::ReadAllBytes($Path)
    if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) {
        $rest = New-Object 'byte[]' ($b.Length - 3)
        [System.Array]::Copy($b, 3, $rest, 0, $rest.Length)
        [System.IO.File]::WriteAllBytes($Path, $rest)
        return $true
    }
    return $false
}

function Add-Bom { param([string]$Path)
    $b = [System.IO.File]::ReadAllBytes($Path)
    if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { return $false }
    $all = New-Object 'byte[]' ($b.Length + 3)
    $all[0] = 0xEF; $all[1] = 0xBB; $all[2] = 0xBF
    [System.Array]::Copy($b, 0, $all, 3, $b.Length)
    [System.IO.File]::WriteAllBytes($Path, $all)
    return $true
}

function Get-Sha256 { param([string]$Path) return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

# 事故运行时 = Windows PowerShell 5.1（Desktop）。守卫一律在它里面跑，结论对 PS7 为同一字节判据。
$PsExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $PsExe)) { $PsExe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source }

function Invoke-Guard { param([string]$Root)
    $arg = ''
    if (-not [string]::IsNullOrEmpty($Root)) { $arg = ' -ScriptsRoot "' + $Root + '"' }
    $line = '"' + $PsExe + '" -NoProfile -ExecutionPolicy Bypass -File "' + $Guard + '"' + $arg + ' 2>&1'
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $raw = (& cmd /c $line | Out-String)
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev
    return [pscustomobject]@{ code = $code; text = $raw }
}

function Get-ViolationPaths { param([string]$Text)
    return @($Text -split "\r?\n" | Where-Object { $_ -match '^VIOLATION\s+(?<p>\S+)' } | ForEach-Object { $_ -replace '^VIOLATION\s+', '' -replace '\s{2,}.*$', '' })
}

function Get-ScannedCount { param([string]$Text)
    $m = [regex]::Match($Text, '(\d+) 个 \.ps1 扫描完成')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    return -1
}

$TempRoot = Join-Path $env:TEMP ('bom-guard-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

try {
    # ============ A. 守卫存在、可解析、自身带 BOM、单源说明 ============
    Assert-True (Test-Path -LiteralPath $Guard -PathType Leaf) 'A1 守卫测试文件在盘（单条命令入口）' $Guard
    Assert-True (Test-Utf8Bom $Guard) 'A2 守卫自身带 UTF-8 BOM（PS5.1 下守卫不先于被测对象瘫痪）' $Guard
    $parseErrors = $null
    $parseTokens = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($Guard, [ref]$parseTokens, [ref]$parseErrors)
    Assert-True (@($parseErrors).Count -eq 0) ('A3 守卫在 Windows PowerShell 5.1 下语法可解析（{0} 个 parse error）' -f @($parseErrors).Count) (($parseErrors | ForEach-Object { $_.Message }) -join ' | ')

    $guardText = Get-FileText $Guard
    Assert-True ($guardText -match '首 3 字节' -and $guardText -match '0x7F' -and $guardText -match '只检测不修复') 'A4 守卫头注释单源给出判定规则（首 3 字节 / >0x7F）与只检测不修复口径' ''

    # ============ B. 当前工作树绿 + 输出可读（AC-1 / AC-4） ============
    $realFiles = @(Get-ChildItem -LiteralPath $EngineScripts -Recurse -File -Filter '*.ps1')
    $runReal = Invoke-Guard -Root ''
    Assert-True ($runReal.code -eq 0) ('B1 当前工作树运行守卫退出码 0（{0} 个 .ps1）' -f $realFiles.Count) ("exit=$($runReal.code) text=$($runReal.text)")
    Assert-True ((Get-ScannedCount $runReal.text) -eq $realFiles.Count) ('B2 汇总行扫描数与盘上 .ps1 数一致（{0}）' -f $realFiles.Count) $runReal.text
    Assert-True ($runReal.text -match 'PASS\s+engine-script-bom-guard' -and $runReal.text -match '0 违规') 'B3 通过时输出含 PASS 与「0 违规」汇总（结果可读）' $runReal.text

    # 事故文件类型均在覆盖内（AC-3）：路径由 rdd-engine/scripts 递归扫描天然覆盖
    $accidentFiles = @(
        'lib\lineage.ps1',
        'start-role.ps1',
        'rdd-flow.ps1',
        'explore.ps1',
        'recallers\lexical.ps1',
        'recallers\vector.ps1'
    )
    $missingAccident = @($accidentFiles | Where-Object { -not (Test-Path -LiteralPath (Join-Path $EngineScripts $_)) })
    Assert-True ($missingAccident.Count -eq 0) 'B4 两次引擎瘫痪的事故脚本类型均在扫描范围内（6/6 在盘且递归可达）' ($missingAccident -join ',')

    # ============ C. 判定条件 = 缺 BOM 且含非 ASCII（AC-2 / AC-3） ============
    $fixture = Join-Path $TempRoot 'fixture'
    New-FixtureFile (Join-Path $fixture 'with-bom-cn.ps1') "Write-Output '中文内容'" $true
    New-FixtureFile (Join-Path $fixture 'no-bom-cn.ps1') "Write-Output '中文内容'" $false
    New-FixtureFile (Join-Path $fixture 'ascii-plain.ps1') "Write-Output 'ascii only'" $false
    New-FixtureFile (Join-Path $fixture 'with-bom-ascii.ps1') "Write-Output 'ascii only'" $true
    New-FixtureFile (Join-Path $fixture 'arrow-dash-only.ps1') "Write-Output '→—·'" $false
    New-FixtureFile (Join-Path $fixture 'lib\deep\nested\no-bom-cn-deep.ps1') "Write-Output '深层中文'" $false

    $runFixture = Invoke-Guard -Root $fixture
    $fixturePaths = Get-ViolationPaths $runFixture.text
    Assert-True ($runFixture.code -eq 1) 'C1 存在违规时退出码非 0（即红绿门）' ("exit=$($runFixture.code) text=$($runFixture.text)")
    Assert-True ((Get-ScannedCount $runFixture.text) -eq 6) 'C2 夹具 6 个 .ps1 全被扫描（递归、免白名单）' $runFixture.text
    Assert-True (@($fixturePaths | Where-Object { $_ -match 'no-bom-cn\.ps1$' }).Count -eq 1) 'C3 缺 BOM 且含非 ASCII → 违规且逐条点名（no-bom-cn.ps1）' ($fixturePaths -join ' | ')
    Assert-True (@($fixturePaths | Where-Object { $_ -match 'lib[/\\]deep[/\\]nested[/\\]no-bom-cn-deep\.ps1$' }).Count -eq 1) 'C4 任意深度新增子目录自动进入范围（lib/deep/nested）' ($fixturePaths -join ' | ')
    Assert-True (@($fixturePaths | Where-Object { $_ -match 'arrow-dash-only\.ps1$' }).Count -eq 1) 'C5 非中文的非 ASCII（箭头 / 破折号）缺 BOM 同样判违规' ($fixturePaths -join ' | ')
    Assert-True (@($fixturePaths | Where-Object { $_ -match 'with-bom-cn\.ps1$' }).Count -eq 0) 'C6 带 BOM 且含非 ASCII 不误报' ($fixturePaths -join ' | ')
    Assert-True (@($fixturePaths | Where-Object { $_ -match 'ascii-plain\.ps1$' }).Count -eq 0) 'C7 纯 ASCII 且无 BOM 不误报' ($fixturePaths -join ' | ')
    Assert-True (@($fixturePaths | Where-Object { $_ -match 'with-bom-ascii\.ps1$' }).Count -eq 0) 'C8 带 BOM 的纯 ASCII 不误报' ($fixturePaths -join ' | ')
    Assert-True (@($fixturePaths).Count -eq 3) 'C9 违规清单恰为 3 条（不含未改动文件）' ($fixturePaths -join ' | ')
    Assert-True ($runFixture.text -match '首 3 字节不是 UTF-8 BOM' -and $runFixture.text -match '含非 ASCII') 'C10 失败输出含原因（缺 UTF-8 BOM 且含非 ASCII 字节）' $runFixture.text

    # ============ D. 抹 BOM 即红、补回即绿、守卫不改字节（AC-5） ============
    $rg = Join-Path $TempRoot 'redgreen'
    $rgDirs = @((Join-Path $rg 'recallers'))
    foreach ($d in $rgDirs) { $null = New-Item -ItemType Directory -Path $d -Force }
    $rgFlow = Join-Path $rg 'rdd-flow.ps1'
    $rgLexical = Join-Path $rg 'recallers\lexical.ps1'
    $rgClean = Join-Path $rg 'clean-sibling.ps1'
    $null = New-Item -ItemType Directory -Path $rg -Force
    [System.IO.File]::Copy((Join-Path $EngineScripts 'rdd-flow.ps1'), $rgFlow, $true)
    [System.IO.File]::Copy((Join-Path $EngineScripts 'recallers\lexical.ps1'), $rgLexical, $true)
    [System.IO.File]::Copy((Join-Path $EngineScripts 'goal-tree.ps1'), $rgClean, $true)
    $hashFlow = Get-Sha256 $rgFlow
    $hashLexical = Get-Sha256 $rgLexical
    $hashClean = Get-Sha256 $rgClean

    $rgBase = Invoke-Guard -Root $rg
    Assert-True ($rgBase.code -eq 0) 'D1 字节等价副本基线（3 个含非 ASCII 且带 BOM）退出码 0' ("exit=$($rgBase.code) text=$($rgBase.text)")

    $null = Remove-Bom $rgFlow
    $rgRed1 = Invoke-Guard -Root $rg
    $red1Paths = Get-ViolationPaths $rgRed1.text
    Assert-True ($rgRed1.code -eq 1) 'D2 抹掉 rdd-flow.ps1（顶层大文件）BOM → 退出码非 0' ("exit=$($rgRed1.code)")
    Assert-True (@($red1Paths | Where-Object { $_ -match 'rdd-flow\.ps1$' }).Count -eq 1) 'D3 失败清单点名被抹文件 rdd-flow.ps1（仓库根相对路径 + 原因）' ($red1Paths -join ' | ')
    Assert-True (@($red1Paths | Where-Object { $_ -match 'lexical\.ps1$' }).Count -eq 0 -and @($red1Paths | Where-Object { $_ -match 'clean-sibling\.ps1$' }).Count -eq 0) 'D4 失败清单不含未改动的文件（无连带误报）' ($red1Paths -join ' | ')
    $null = Add-Bom $rgFlow
    $rgGreen1 = Invoke-Guard -Root $rg
    Assert-True ($rgGreen1.code -eq 0) 'D5 补回 rdd-flow.ps1 的 BOM → 退出码恢复 0（红绿可逆）' ("exit=$($rgGreen1.code)")

    $null = Remove-Bom $rgLexical
    $rgRed2 = Invoke-Guard -Root $rg
    $red2Paths = Get-ViolationPaths $rgRed2.text
    Assert-True ($rgRed2.code -eq 1 -and @($red2Paths | Where-Object { $_ -match 'recallers[/\\]lexical\.ps1$' }).Count -eq 1) 'D6 抹掉 recallers/lexical.ps1（事故文件）BOM → 红且点名该文件' ("exit=$($rgRed2.code) paths=$($red2Paths -join ' | ')")
    $null = Add-Bom $rgLexical
    $rgGreen2 = Invoke-Guard -Root $rg
    Assert-True ($rgGreen2.code -eq 0) 'D7 补回 recallers/lexical.ps1 的 BOM → 退出码恢复 0' ("exit=$($rgGreen2.code)")

    Assert-True ((Get-Sha256 $rgFlow) -eq $hashFlow -and (Get-Sha256 $rgLexical) -eq $hashLexical -and (Get-Sha256 $rgClean) -eq $hashClean) 'D8 守卫只读：四次运行后副本字节与运行前逐字节一致（守卫不得成为抹 BOM 的来源）' ''

    # ============ E. 登记与既有行为（AC-6 / AC-7） ============
    $docText = Get-FileText $IntegrationDoc
    Assert-True ($null -ne $docText -and $docText -match 'test-engine-script-bom-guard\.ps1') 'E1 运行命令已登记进本归档集成验收命令清单（tests/integration-acceptance.md）' $IntegrationDoc
    Assert-True ($null -ne $docText -and $docText -match 'engine-script-bom-guard' -and $docText -match 'exit 0') 'E2 集成验收清单给出退出码语义（0 = 无违规）' ''

    $ifaceText = Get-FileText $InterfaceTest
    Assert-True ($null -ne $ifaceText -and $ifaceText -match 'T6 本测试脚本 UTF-8 BOM' -and $ifaceText -match 'T6 tips\.ps1 UTF-8 BOM' -and $ifaceText -match 'T6 goal-tree\.ps1 UTF-8 BOM' -and $ifaceText -match 'T6 delivery-bridge\.ps1 UTF-8 BOM') 'E3 既有局部自检 T6 保留、四个固定文件断言未降覆盖（不因新守卫取代而降级）' ''

    $fails = @($Results | Where-Object { -not $_.ok })
    Write-Output ''
    Write-Output ("bom-guard-acceptance suite: {0} assertions, {1} failed" -f $Results.Count, $fails.Count)
    if ($fails.Count -gt 0) { exit 1 }
    exit 0
}
finally {
    if (Test-Path -LiteralPath $TempRoot) { Remove-Item -LiteralPath $TempRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
