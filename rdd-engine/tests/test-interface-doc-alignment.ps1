# test-interface-doc-alignment.ps1 — 引擎接口文档对账（archive 2026-12-10-dsh-session-grouping-planner-subgroup #3）
#
# 机械对账（漂移即红）：
#   T1  rdd-engine/SKILL.md 的 rdd-flow `-Command` 行 + Command 表 vs rdd-flow.ps1 ValidateSet（18）
#   T2  capability-manifest.md 的 goal-tree 条目命令集 vs goal-tree.ps1 ValidateSet（16）
#   T3  capability-manifest.md 的 delivery-bridge 条目命令集 vs delivery-bridge.ps1 ValidateSet（19）
#   T4  tips.ps1 `-Command` 有 ValidateSet，且与 dispatch 白名单同源；非法值在参数绑定期报错
#   T5  -Shape 默认值差异（delivery-bridge wake / goal-tree legacy）在两处用法面明示
#   T6  编码自检（write 工具抹 BOM → 落盘后重补；tip #6）
# Pure file-content assertions + one black-box binding probe. Exit code 0 = all green.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$EngineRoot = Split-Path -Parent $PSScriptRoot
$EngineDir  = Join-Path $EngineRoot 'scripts'
$RefsDir    = Join-Path $EngineRoot 'references'
$SkillMd    = Join-Path $EngineRoot 'SKILL.md'
$ManifestMd = Join-Path $RefsDir 'capability-manifest.md'
$FlowPs1    = Join-Path $EngineDir 'rdd-flow.ps1'
$TreePs1    = Join-Path $EngineDir 'goal-tree.ps1'
$BridgePs1  = Join-Path $EngineDir 'delivery-bridge.ps1'
$TipsPs1    = Join-Path $EngineDir 'tips.ps1'
$TipsCmd    = Join-Path $EngineDir 'tips.cmd'

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Get-FileText { param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Test-FirstThreeBytes { param([string]$Path, [int[]]$Expected)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 3) { return $false }
    for ($i = 0; $i -lt 3; $i++) { if ([int]$bytes[$i] -ne $Expected[$i]) { return $false } }
    return $true
}

# -Command's ValidateSet literal: the attribute directly above `[string]$Command`.
function Get-CommandValidateSet { param([string]$Path)
    $src = Get-FileText $Path
    if ($null -eq $src) { return $null }
    $m = [regex]::Match($src, '\[ValidateSet\((?<v>[^)]*)\)\]\s*(?:\r?\n\s*)?\[string\]\$Command\b')
    if (-not $m.Success) { return $null }
    return @([regex]::Matches($m.Groups['v'].Value, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
}

function Split-DocList { param([string]$Text)
    return @($Text -split '/' | ForEach-Object { $_.Trim().Trim('*').Trim('`').Trim() } | Where-Object { $_ -ne '' })
}

function Assert-SetEqual { param([string[]]$Actual, [string[]]$Expected, [string]$Name)
    $a = @($Actual | Sort-Object -Unique)
    $e = @($Expected | Sort-Object -Unique)
    $same = (($a.Count -eq $e.Count) -and (@(Compare-Object $a $e).Count -eq 0))
    Assert-True $same $Name ("actual=[{0}] expected=[{1}]" -f ($a -join ','), ($e -join ','))
}

# Markdown table body under a `| Command | 说明 |`-style header: first cell must be `cmd`.
function Get-TableCommandList { param([string]$Text, [string]$HeaderPattern)
    $lines = @($Text -split "\r?\n")
    $rows = @()
    $inside = $false
    foreach ($ln in $lines) {
        if ($ln -match $HeaderPattern) { $inside = $true; continue }
        if (-not $inside) { continue }
        $m = [regex]::Match($ln, '^\| `(?<c>[a-z][a-z-]*)` \|')
        if ($m.Success) { $rows += $m.Groups['c'].Value; continue }
        if ([string]::IsNullOrWhiteSpace($ln)) { break }
    }
    return @($rows)
}

# `命令集（N 个）：a / b / c。` inside the manifest entry line of one script.
function Get-ManifestCommandSet { param([string]$Text, [string]$ScriptName)
    $line = @($Text -split "\r?\n" | Where-Object { $_.Contains($ScriptName) -and $_.Contains('命令集（') } | Select-Object -First 1)
    if ($line.Count -eq 0) { return $null }
    $m = [regex]::Match($line[0], '命令集（(?<n>\d+) 个）\*{0,2}：(?<list>[^。]+)')
    if (-not $m.Success) { return $null }
    return @{ count = [int]$m.Groups['n'].Value; list = (Split-DocList $m.Groups['list'].Value) }
}

# ---- T1: rdd-flow — SKILL.md `-Command` row + Command table vs ValidateSet ----
$skill = Get-FileText $SkillMd
Assert-True ($null -ne $skill) 'T1 SKILL.md readable' $SkillMd
$flowSet = Get-CommandValidateSet $FlowPs1
Assert-True ($null -ne $flowSet) 'T1 rdd-flow.ps1 -Command ValidateSet present' $FlowPs1
$cmdRow = @($skill -split "\r?\n" | Where-Object { $_ -match '^\| `-Command` \|' } | Select-Object -First 1)
Assert-True ($cmdRow.Count -eq 1) 'T1 SKILL.md -Command parameter row present' ''
if ($cmdRow.Count -eq 1) {
    $rowText = $cmdRow[0]
    $countMatch = [regex]::Match($rowText, '(\d+) 个命令')
    Assert-True ($countMatch.Success) 'T1 SKILL.md -Command row declares a command count' $rowText
    if ($countMatch.Success) { Assert-True ([int]$countMatch.Groups[1].Value -eq $flowSet.Count) ('T1 declared count {0} == ValidateSet count {1}' -f $countMatch.Groups[1].Value, $flowSet.Count) '' }
    $rowList = @([regex]::Matches($rowText, '`([a-z][a-z-]*)`') | ForEach-Object { $_.Groups[1].Value })
    Assert-SetEqual $rowList $flowSet 'T1 SKILL.md -Command row list == rdd-flow ValidateSet'
}
$tableList = Get-TableCommandList $skill '^\| Command \| 说明 \|'
Assert-SetEqual $tableList $flowSet 'T1 SKILL.md Command table rows == rdd-flow ValidateSet'
Assert-True (@($flowSet | Where-Object { $_ -eq 'reentry' }).Count -eq 1) 'T1 rdd-flow ValidateSet contains reentry' ''

# ---- T2: goal-tree — capability-manifest entry list vs ValidateSet ----
$manifest = Get-FileText $ManifestMd
Assert-True ($null -ne $manifest) 'T2 capability-manifest.md readable' $ManifestMd
$treeSet = Get-CommandValidateSet $TreePs1
Assert-True ($null -ne $treeSet) 'T2 goal-tree.ps1 -Command ValidateSet present' $TreePs1
$treeDoc = Get-ManifestCommandSet $manifest 'goal-tree.cmd'
Assert-True ($null -ne $treeDoc) 'T2 capability-manifest goal-tree 命令集 present' ''
if ($null -ne $treeDoc) {
    Assert-True ($treeDoc.count -eq $treeSet.Count) ('T2 declared count {0} == ValidateSet count {1}' -f $treeDoc.count, $treeSet.Count) ''
    Assert-SetEqual $treeDoc.list $treeSet 'T2 capability-manifest goal-tree 命令集 == goal-tree ValidateSet'
}
Assert-True (@($treeSet | Where-Object { $_ -eq 'rotate' }).Count -eq 1) 'T2 goal-tree ValidateSet contains rotate' ''
Assert-True (@($treeSet | Where-Object { $_ -eq 'signoff' }).Count -eq 1) 'T2 goal-tree ValidateSet contains signoff' ''

# ---- T3: delivery-bridge — capability-manifest entry list vs ValidateSet ----
$bridgeSet = Get-CommandValidateSet $BridgePs1
Assert-True ($null -ne $bridgeSet) 'T3 delivery-bridge.ps1 -Command ValidateSet present' $BridgePs1
$bridgeDoc = Get-ManifestCommandSet $manifest 'delivery-bridge.cmd'
Assert-True ($null -ne $bridgeDoc) 'T3 capability-manifest delivery-bridge 命令集 present' ''
if ($null -ne $bridgeDoc) {
    Assert-True ($bridgeDoc.count -eq $bridgeSet.Count) ('T3 declared count {0} == ValidateSet count {1}' -f $bridgeDoc.count, $bridgeSet.Count) ''
    Assert-SetEqual $bridgeDoc.list $bridgeSet 'T3 capability-manifest delivery-bridge 命令集 == delivery-bridge ValidateSet'
}

# ---- T4: tips.ps1 ValidateSet (binding-time rejection) ----
$tipsSet = Get-CommandValidateSet $TipsPs1
Assert-True ($null -ne $tipsSet) 'T4 tips.ps1 -Command ValidateSet present' $TipsPs1
$tipsSrc = Get-FileText $TipsPs1
$dispatchMatch = [regex]::Match($tipsSrc, '\$validCommands = @\((?<v>[^)]*)\)')
Assert-True ($dispatchMatch.Success) 'T4 tips.ps1 dispatch whitelist present' ''
if ($dispatchMatch.Success -and $null -ne $tipsSet) {
    $dispatchList = @([regex]::Matches($dispatchMatch.Groups['v'].Value, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    Assert-SetEqual $dispatchList $tipsSet 'T4 tips dispatch whitelist == -Command ValidateSet'
}
$ProbeRoot = Join-Path $env:TEMP ('iface-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $ProbeRoot -Force
$prevRoot = $env:RDD_PROJECT_ROOT
$prevEap = $ErrorActionPreference
$env:RDD_PROJECT_ROOT = $ProbeRoot
try {
    $ErrorActionPreference = 'Continue'
    # cmd /c merge (tip #3): PS5.1 raises NativeCommandError when capturing a
    # child's stderr through 2>&1 inside the outer test script.
    $raw = (& cmd /c "`"$TipsCmd`" -Command __no_such_command__ 2>&1" | Out-String)
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    Assert-True ($code -eq 1 -and $raw -match 'does not belong to the set') 'T4 unknown -Command dies at parameter binding (ValidateSet, exit 1)' ("exit=$code raw=$raw")
    $ErrorActionPreference = 'Continue'
    $rawOk = (& cmd /c "`"$TipsCmd`" -Command list 2>&1" | Out-String)
    $codeOk = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $okJson = $null
    try { $okJson = $rawOk | ConvertFrom-Json } catch { }
    Assert-True ($codeOk -eq 0 -and $null -ne $okJson -and $okJson.success -eq $true) 'T4 legal -Command list still dispatches (JSON envelope, exit 0)' ("exit=$codeOk raw=$rawOk")
}
finally {
    $ErrorActionPreference = $prevEap
    if ($null -eq $prevRoot) { Remove-Item Env:\RDD_PROJECT_ROOT -ErrorAction SilentlyContinue }
    else { $env:RDD_PROJECT_ROOT = $prevRoot }
    if (Test-Path -LiteralPath $ProbeRoot) { Remove-Item -LiteralPath $ProbeRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---- T5: -Shape default difference stated on both usage faces ----
$bridgeShape = [regex]::Match((Get-FileText $BridgePs1), '\[string\]\$Shape = "(?<d>[a-z]+)"').Groups['d'].Value
$treeShape = [regex]::Match((Get-FileText $TreePs1), '\[string\]\$Shape = "(?<d>[a-z]+)"').Groups['d'].Value
Assert-True ($bridgeShape -eq 'wake') 'T5 delivery-bridge -Shape default = wake' ("default=$bridgeShape")
Assert-True ($treeShape -eq 'legacy') 'T5 goal-tree -Shape default = legacy' ("default=$treeShape")
Assert-True ((Get-FileText $BridgePs1) -match '（-Shape 缺省 wake；goal-tree start 缺省 legacy' ) 'T5 delivery-bridge 用法面明示两入口默认差异' ''
Assert-True ((Get-FileText $TreePs1) -match '（-Shape 缺省 legacy；桥接 promulgate 缺省 wake' ) 'T5 goal-tree 用法面明示两入口默认差异' ''

# ---- T6: encoding self-check (write tool wipes BOM -> re-add; tip #1/#6) ----
$bom = @(239, 187, 191)
Assert-True (Test-FirstThreeBytes $PSCommandPath $bom) 'T6 本测试脚本 UTF-8 BOM' $PSCommandPath
Assert-True (Test-FirstThreeBytes $TipsPs1 $bom) 'T6 tips.ps1 UTF-8 BOM' $TipsPs1
Assert-True (Test-FirstThreeBytes $TreePs1 $bom) 'T6 goal-tree.ps1 UTF-8 BOM' $TreePs1
Assert-True (Test-FirstThreeBytes $BridgePs1 $bom) 'T6 delivery-bridge.ps1 UTF-8 BOM' $BridgePs1

$fails = @($Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ("interface-doc-alignment suite: {0} assertions, {1} failed" -f $Results.Count, $fails.Count)
if ($fails.Count -gt 0) { exit 1 }
exit 0