# test-engine-script-bom-guard.ps1 — 引擎脚本 BOM 守卫（archive 2026-12-11-ux-flow-sequencing-gates / #7 单源说明）
#
# 为什么需要它：Windows PowerShell 5.1 对无 UTF-8 BOM 的文件按系统 ANSI 代码页（中文 Windows = GBK/936）
# 解码。引擎脚本含中文时，GBK 双字节的尾字节可能吞掉紧随其后的 ASCII 引号 / 反斜杠，脚本结构被破坏
# → ParseFile 失败 / 函数定义被静默吞掉（CommandNotFoundException）/ 中文输出乱码。本 run 编排期两次
# 引擎瘫痪（rdd-flow 与 delivery-bridge 全线不可用）即该根因；改脚本后抹掉 BOM 是唯一触发条件。
#
# 判定规则（基于字节，不解码文本，与代码页 / PowerShell 版本无关）：
#   扫描 rdd-engine/scripts 下递归到的全部 .ps1（含 lib/、recallers/ 与日后新增的任意深度子目录，免白名单）。
#   文件首 3 字节不是 UTF-8 BOM（EF BB BF）且文件内存在非 ASCII 字节（> 0x7F）→ 违规。
#   带 BOM 的文件不违规（无论内容）；纯 ASCII 且无 BOM 的文件不违规（无 BOM 也不会被误解码）。
#   只检测不修复：本守卫从不写任何被扫描文件（自动补写 BOM 属另一类风险，补 BOM 仍按既有落盘纪律人工完成）。
#
# 用法（单条命令、零外部依赖、零网络；退出码即红绿）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File rdd-engine\tests\test-engine-script-bom-guard.ps1
#   pwsh -NoProfile -File rdd-engine/tests/test-engine-script-bom-guard.ps1
#   退出码 0 = 扫描范围内无违规；1 = 存在违规（逐条打印违规文件的仓库根相对路径与原因）。
#   -ScriptsRoot <目录> 可选：改扫其他目录（仅供负样本自检 / 夹具演练，默认 = 本仓库 rdd-engine/scripts）。
#
# 守卫自身是含中文的 .ps1，必须自带 BOM（否则守卫先于被测对象瘫痪）——启动即自检，缺 BOM 直接 FAIL。

[CmdletBinding()]
param(
    [string]$ScriptsRoot = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$BomBytes = @(0xEF, 0xBB, 0xBF)
$EngineRoot = Split-Path -Parent $PSScriptRoot
$RepoRoot = Split-Path -Parent $EngineRoot
if ([string]::IsNullOrWhiteSpace($ScriptsRoot)) { $ScriptsRoot = Join-Path $EngineRoot 'scripts' }

function Get-RepoRelativePath {
    param([string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetFullPath($RepoRoot)
    if (-not $root.EndsWith('\')) { $root = $root + '\' }
    if ($full.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
        return ($full.Substring($root.Length) -replace '\\', '/')
    }
    return ($full -replace '\\', '/')
}

function Test-Utf8Bom {
    param([byte[]]$Bytes)
    return ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)
}

function Test-HasNonAsciiByte {
    param([byte[]]$Bytes)
    foreach ($b in $Bytes) { if ([int]$b -gt 0x7F) { return $true } }
    return $false
}

# ---- 守卫自身 BOM 自检（缺 BOM 的守卫在 PS5.1 下自身就会出事）----
$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
if (-not (Test-Utf8Bom $selfBytes)) {
    Write-Output ('FAIL  engine-script-bom-guard: 守卫自身缺 UTF-8 BOM — ' + (Get-RepoRelativePath $PSCommandPath))
    exit 1
}

if (-not (Test-Path -LiteralPath $ScriptsRoot -PathType Container)) {
    Write-Output ('FAIL  engine-script-bom-guard: 扫描根不存在或不是目录 — ' + (Get-RepoRelativePath $ScriptsRoot))
    exit 1
}

$files = @(Get-ChildItem -LiteralPath $ScriptsRoot -Recurse -File -Filter '*.ps1' | Sort-Object FullName)
$relRoot = Get-RepoRelativePath $ScriptsRoot
Write-Output ('engine-script-bom-guard  扫描根: {0}（递归）  规则: 首 3 字节非 UTF-8 BOM 且含非 ASCII 字节（>0x7F）即违规' -f $relRoot)

if ($files.Count -eq 0) {
    Write-Output ('FAIL  engine-script-bom-guard: 扫描根下没有任何 .ps1 — ' + $relRoot)
    exit 1
}

$violations = @()
foreach ($f in $files) {
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    if ((-not (Test-Utf8Bom $bytes)) -and (Test-HasNonAsciiByte $bytes)) {
        $violations += (Get-RepoRelativePath $f.FullName)
    }
}

if ($violations.Count -eq 0) {
    Write-Output ('PASS  engine-script-bom-guard: {0} 个 .ps1 扫描完成，0 违规' -f $files.Count)
    exit 0
}

Write-Output ('FAIL  engine-script-bom-guard: {0} 个 .ps1 扫描完成，{1} 违规' -f $files.Count, $violations.Count)
foreach ($v in $violations) {
    Write-Output ('VIOLATION  {0}  首 3 字节不是 UTF-8 BOM（EF BB BF）且文件含非 ASCII 字节 — Windows PowerShell 5.1 将按 ANSI 代码页（中文 Windows = GBK/936）误解码' -f $v)
}
exit 1
