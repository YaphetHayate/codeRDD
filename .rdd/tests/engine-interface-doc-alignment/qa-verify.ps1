# qa-verify.ps1 — 引擎接口文档对账 QA 独立复验（archive 2026-12-10-dsh-session-grouping-planner-subgroup #3）
#
# QA 独立口径（不复用 DEV 测试的断言逻辑）：
#   Q1  SKILL.md rdd-flow `-Command` 行的命令清单 == rdd-flow.ps1 ValidateSet（18，含 reentry）
#   Q2  capability-manifest goal-tree 命令集 == goal-tree.ps1 ValidateSet（16，含 rotate/signoff）
#   Q3  capability-manifest delivery-bridge 命令集 == delivery-bridge.ps1 ValidateSet（19）
#   Q4  tips.ps1 -Command ValidateSet 黑盒：非法值参数绑定期拒（exit 1，无 JSON），
#       缺省 -Command 仍 MISSING_COMMAND JSON，合法值正常出信封
#   Q5  -Shape 默认值（bridge=wake / goal-tree=legacy）与两处用法面互指文案
#   Q6  漂移即红：把最小引擎树复制到临时目录，实跑 DEV 对账测试——
#       未漂移 = exit 0（对照）；SKILL.md 删 reentry 行 = exit 1；manifest 删 rotate = exit 1
#   Q7  UTF-8 BOM（write/edit 工具抹 BOM 的坑，tip #1）
#   Q8  本次 delivery-bridge.ps1 / goal-tree.ps1 的 diff 新增行全部落在 Show-UsageFace
#       用法面 here-string 内（段落归属约束：不触函数体）
# Exit 0 = all green.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot   = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$EngineRoot = Join-Path $RepoRoot 'rdd-engine'
$SkillMd    = Join-Path $EngineRoot 'SKILL.md'
$ManifestMd = Join-Path $EngineRoot 'references/capability-manifest.md'
$FlowPs1    = Join-Path $EngineRoot 'scripts/rdd-flow.ps1'
$TreePs1    = Join-Path $EngineRoot 'scripts/goal-tree.ps1'
$BridgePs1  = Join-Path $EngineRoot 'scripts/delivery-bridge.ps1'
$TipsPs1    = Join-Path $EngineRoot 'scripts/tips.ps1'
$TipsCmd    = Join-Path $EngineRoot 'scripts/tips.cmd'
$DevTest    = Join-Path $EngineRoot 'tests/test-interface-doc-alignment.ps1'

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Read-Text { param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Get-ValidateSet { param([string]$Path)
    # 独立解析：定位 [CmdletBinding()] param 块里的 [ValidateSet(...)] 后跟 [string]$Command
    $src = Read-Text $Path
    $pattern = '\[ValidateSet\((?<v>[^\)]*)\)\]\s*(?:\r?\n\s*)?\[string\]\$Command\b'
    $m = [regex]::Match($src, $pattern)
    if (-not $m.Success) { return $null }
    return @([regex]::Matches($m.Groups['v'].Value, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
}

function Get-SkillRowList { param([string]$Text)
    # rdd-flow `-Command` 参数行内反引号枚举
    $row = @($Text -split "\r?\n" | Where-Object { $_ -match '^\| `-Command` \|' } | Select-Object -First 1)
    if ($row.Count -eq 0) { return $null }
    return @([regex]::Matches($row[0], '`([a-z][a-z-]*)`') | ForEach-Object { $_.Groups[1].Value })
}

function Get-SkillTableList { param([string]$Text)
    # `| Command | 说明 |` 表头下的首列命令行
    $rows = @()
    $inside = $false
    foreach ($ln in ($Text -split "\r?\n")) {
        if ($ln -match '^\| Command \| 说明 \|') { $inside = $true; continue }
        if (-not $inside) { continue }
        $m = [regex]::Match($ln, '^\| `(?<c>[a-z][a-z-]*)` \|')
        if ($m.Success) { $rows += $m.Groups['c'].Value; continue }
        if ([string]::IsNullOrWhiteSpace($ln)) { break }
    }
    return @($rows)
}

function Get-ManifestSet { param([string]$Text, [string]$ScriptName)
    $line = @($Text -split "\r?\n" | Where-Object { $_.Contains($ScriptName) -and $_.Contains('命令集（') } | Select-Object -First 1)
    if ($line.Count -eq 0) { return $null }
    $m = [regex]::Match($line[0], '命令集（(?<n>\d+) 个）\*{0,2}：(?<list>[^。]+)')
    if (-not $m.Success) { return $null }
    $items = @($m.Groups['list'].Value -split '/' | ForEach-Object { $_.Trim().Trim('*').Trim('`').Trim() } | Where-Object { $_ })
    return @{ count = [int]$m.Groups['n'].Value; items = $items }
}

function Assert-SetEqual { param([string[]]$Actual, [string[]]$Expected, [string]$Name)
    $a = @($Actual | Sort-Object -Unique)
    $e = @($Expected | Sort-Object -Unique)
    $same = (($a.Count -eq $e.Count) -and (@(Compare-Object $a $e).Count -eq 0))
    $detail = 'actual=[' + ($a -join ',') + '] expected=[' + ($e -join ',') + ']'
    Assert-True $same $Name $detail
}

function Get-ThreeBytes { param([string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 3) { return @(0, 0, 0) }
    return @([int]$bytes[0], [int]$bytes[1], [int]$bytes[2])
}

function Invoke-CmdLine { param([string]$CmdLine)
    # cmd /c 合并 stderr（PS5.1 直接 2>&1 抓子进程 stderr 会抛 NativeCommandError，tip #3）
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = (& cmd /c "$CmdLine 2>&1" | Out-String)
        return @{ exit = $LASTEXITCODE; raw = $raw }
    }
    finally { $ErrorActionPreference = $prevEap }
}

# ---- Q1: rdd-flow ----
$flowSet = Get-ValidateSet $FlowPs1
Assert-True ($null -ne $flowSet) 'Q1 rdd-flow.ps1 -Command ValidateSet 可解析' $FlowPs1
Assert-True (@($flowSet).Count -eq 18) ('Q1 rdd-flow ValidateSet == 18（实际 {0}）' -f @($flowSet).Count) ''
Assert-True (@($flowSet | Where-Object { $_ -eq 'reentry' }).Count -eq 1) 'Q1 rdd-flow ValidateSet 含 reentry' ''
$skillRow = Get-SkillRowList (Read-Text $SkillMd)
Assert-True ($null -ne $skillRow -and @($skillRow).Count -gt 0) 'Q1 SKILL.md -Command 参数行可读' ''
Assert-SetEqual $skillRow $flowSet 'Q1 SKILL.md -Command 行清单 == rdd-flow ValidateSet'
$skillTable = Get-SkillTableList (Read-Text $SkillMd)
Assert-SetEqual $skillTable $flowSet 'Q1 SKILL.md Command 表行集合 == rdd-flow ValidateSet'

# ---- Q2: goal-tree ----
$treeSet = Get-ValidateSet $TreePs1
Assert-True ($null -ne $treeSet) 'Q2 goal-tree.ps1 -Command ValidateSet 可解析' $TreePs1
Assert-True (@($treeSet).Count -eq 16) ('Q2 goal-tree ValidateSet == 16（实际 {0}）' -f @($treeSet).Count) ''
$treeDoc = Get-ManifestSet (Read-Text $ManifestMd) 'goal-tree.cmd'
Assert-True ($null -ne $treeDoc) 'Q2 capability-manifest goal-tree 命令集可解析' ''
if ($null -ne $treeDoc) {
    Assert-True ($treeDoc.count -eq @($treeSet).Count) ('Q2 manifest 声明数 {0} == ValidateSet {1}' -f $treeDoc.count, @($treeSet).Count) ''
    Assert-SetEqual $treeDoc.items $treeSet 'Q2 manifest goal-tree 命令集 == ValidateSet'
}
Assert-True (@($treeSet | Where-Object { $_ -eq 'rotate' }).Count -eq 1) 'Q2 goal-tree ValidateSet 含 rotate' ''
Assert-True (@($treeSet | Where-Object { $_ -eq 'signoff' }).Count -eq 1) 'Q2 goal-tree ValidateSet 含 signoff' ''

# ---- Q3: delivery-bridge ----
$bridgeSet = Get-ValidateSet $BridgePs1
Assert-True ($null -ne $bridgeSet) 'Q3 delivery-bridge.ps1 -Command ValidateSet 可解析' $BridgePs1
Assert-True (@($bridgeSet).Count -eq 19) ('Q3 delivery-bridge ValidateSet == 19（实际 {0}）' -f @($bridgeSet).Count) ''
$bridgeDoc = Get-ManifestSet (Read-Text $ManifestMd) 'delivery-bridge.cmd'
Assert-True ($null -ne $bridgeDoc) 'Q3 capability-manifest delivery-bridge 命令集可解析' ''
if ($null -ne $bridgeDoc) {
    Assert-True ($bridgeDoc.count -eq @($bridgeSet).Count) ('Q3 manifest 声明数 {0} == ValidateSet {1}' -f $bridgeDoc.count, @($bridgeSet).Count) ''
    Assert-SetEqual $bridgeDoc.items $bridgeSet 'Q3 manifest delivery-bridge 命令集 == ValidateSet'
}

# ---- Q4: tips ValidateSet 黑盒 ----
$tipsSet = Get-ValidateSet $TipsPs1
Assert-True ($null -ne $tipsSet -and @($tipsSet).Count -eq 8) ('Q4 tips ValidateSet == 8（实际 {0}）' -f @($tipsSet).Count) ''
$probeRoot = Join-Path $env:TEMP ('qa-iface-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$null = New-Item -ItemType Directory -Path $probeRoot -Force
$prevRoot = $env:RDD_PROJECT_ROOT
$env:RDD_PROJECT_ROOT = $probeRoot
try {
    $bad = Invoke-CmdLine ('"' + $TipsCmd + '" -Command __no_such_command__')
    Assert-True ($bad.exit -eq 1) ('Q4 非法 -Command exit 1（实际 {0}）' -f $bad.exit) $bad.raw
    Assert-True ($bad.raw -match 'does not belong to the set') 'Q4 非法 -Command 报参数绑定错误（stderr 列合法集合）' $bad.raw
    Assert-True ($bad.raw -notmatch '"success"\s*:') 'Q4 非法 -Command 不产 JSON 信封（参数绑定期先死）' $bad.raw
    $missing = Invoke-CmdLine ('"' + $TipsCmd + '"')
    Assert-True ($missing.exit -eq 1 -and $missing.raw -match 'MISSING_COMMAND') 'Q4 缺省 -Command 仍 MISSING_COMMAND JSON 信封' $missing.raw
    $ok = Invoke-CmdLine ('"' + $TipsCmd + '" -Command list')
    $okJson = $null
    try { $okJson = $ok.raw | ConvertFrom-Json } catch { }
    Assert-True ($ok.exit -eq 0 -and $null -ne $okJson -and $okJson.success -eq $true) 'Q4 合法 -Command list 正常出 JSON 信封' $ok.raw
}
finally {
    if ($null -eq $prevRoot) { Remove-Item Env:\RDD_PROJECT_ROOT -ErrorAction SilentlyContinue }
    else { $env:RDD_PROJECT_ROOT = $prevRoot }
    if (Test-Path -LiteralPath $probeRoot) { Remove-Item -LiteralPath $probeRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

# ---- Q5: -Shape 默认值与两处用法面 ----
$bridgeSrc = Read-Text $BridgePs1
$treeSrc = Read-Text $TreePs1
$bridgeDefault = [regex]::Match($bridgeSrc, '\[string\]\$Shape\s*=\s*"(?<d>[a-z]+)"').Groups['d'].Value
$treeDefault = [regex]::Match($treeSrc, '\[string\]\$Shape\s*=\s*"(?<d>[a-z]+)"').Groups['d'].Value
Assert-True ($bridgeDefault -eq 'wake') 'Q5 delivery-bridge -Shape 默认 wake' ('default=' + $bridgeDefault)
Assert-True ($treeDefault -eq 'legacy') 'Q5 goal-tree -Shape 默认 legacy' ('default=' + $treeDefault)
Assert-True ($bridgeSrc -match 'Shape 缺省 wake；goal-tree start 缺省 legacy') 'Q5 delivery-bridge 用法面明示两入口默认差异' ''
Assert-True ($treeSrc -match 'Shape 缺省 legacy；桥接 promulgate 缺省 wake') 'Q5 goal-tree 用法面明示两入口默认差异' ''

# ---- Q6: 漂移即红（临时副本实跑 DEV 对账测试） ----
function New-MinimalEngineCopy { param([string]$Dest)
    $null = New-Item -ItemType Directory -Path $Dest -Force
    Copy-Item -LiteralPath (Join-Path $EngineRoot 'SKILL.md') -Destination (Join-Path $Dest 'SKILL.md') -Force
    $refs = Join-Path $Dest 'references'
    $null = New-Item -ItemType Directory -Path $refs -Force
    Copy-Item -LiteralPath $ManifestMd -Destination (Join-Path $refs 'capability-manifest.md') -Force
    Copy-Item -LiteralPath (Join-Path $EngineRoot 'scripts') -Destination (Join-Path $Dest 'scripts') -Recurse -Force
    $tests = Join-Path $Dest 'tests'
    $null = New-Item -ItemType Directory -Path $tests -Force
    Copy-Item -LiteralPath $DevTest -Destination (Join-Path $tests 'test-interface-doc-alignment.ps1') -Force
    return $Dest
}

function Invoke-DevTestInCopy { param([string]$CopyRoot)
    $testPath = Join-Path $CopyRoot 'tests/test-interface-doc-alignment.ps1'
    $line = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $testPath + '"'
    return Invoke-CmdLine $line
}

$copyRoots = @()
try {
    $copyBase = Join-Path $env:TEMP ('qa-iface-tree-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $copyBase -Force

    $control = Join-Path $copyBase 'control'
    $copyRoots += (New-MinimalEngineCopy $control)
    $r0 = Invoke-DevTestInCopy $control
    Assert-True ($r0.exit -eq 0) ('Q6 对照：未漂移副本对账测试 exit 0（实际 {0}）' -f $r0.exit) $r0.raw

    $driftFlow = Join-Path $copyBase 'drift-flow'
    $copyRoots += (New-MinimalEngineCopy $driftFlow)
    $skillText = Read-Text (Join-Path $driftFlow 'SKILL.md')
    $skillMutated = [regex]::Replace($skillText, '(?m)^\| `reentry` \| .*\r?\n', '')
    [System.IO.File]::WriteAllText((Join-Path $driftFlow 'SKILL.md'), $skillMutated, (New-Object System.Text.UTF8Encoding($false)))
    $r1 = Invoke-DevTestInCopy $driftFlow
    Assert-True ($r1.exit -ne 0 -and $r1.raw -match 'FAIL') ('Q6 SKILL.md 删 reentry 行 -> 对账测试红（exit {0}）' -f $r1.exit) $r1.raw

    $driftTree = Join-Path $copyBase 'drift-tree'
    $copyRoots += (New-MinimalEngineCopy $driftTree)
    $manifestPath = Join-Path $driftTree 'references/capability-manifest.md'
    $manifestText = Read-Text $manifestPath
    $manifestMutated = $manifestText.Replace('redo / reset / rotate / settle', 'redo / reset / settle')
    [System.IO.File]::WriteAllText($manifestPath, $manifestMutated, (New-Object System.Text.UTF8Encoding($false)))
    $r2 = Invoke-DevTestInCopy $driftTree
    Assert-True ($r2.exit -ne 0 -and $r2.raw -match 'FAIL') ('Q6 manifest 删 rotate -> 对账测试红（exit {0}）' -f $r2.exit) $r2.raw

    $driftBridge = Join-Path $copyBase 'drift-bridge'
    $copyRoots += (New-MinimalEngineCopy $driftBridge)
    $bridgeManifestPath = Join-Path $driftBridge 'references/capability-manifest.md'
    $bridgeManifestText = Read-Text $bridgeManifestPath
    $bridgeManifestMutated = $bridgeManifestText.Replace('conclude / signoff / lease', 'conclude / lease')
    [System.IO.File]::WriteAllText($bridgeManifestPath, $bridgeManifestMutated, (New-Object System.Text.UTF8Encoding($false)))
    $r3 = Invoke-DevTestInCopy $driftBridge
    Assert-True ($r3.exit -ne 0 -and $r3.raw -match 'FAIL') ('Q6 manifest 删 delivery-bridge signoff -> 对账测试红（exit {0}）' -f $r3.exit) $r3.raw
}
finally {
    foreach ($d in $copyRoots) { if ($d -and (Test-Path -LiteralPath $d)) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
}

# ---- Q7: UTF-8 BOM ----
$bom = @(239, 187, 191)
foreach ($f in @($TipsPs1, $TreePs1, $BridgePs1, $DevTest, $PSCommandPath)) {
    $got = Get-ThreeBytes $f
    Assert-True (($got[0] -eq $bom[0]) -and ($got[1] -eq $bom[1]) -and ($got[2] -eq $bom[2])) ('Q7 BOM 首 3 字节 ' + (Split-Path -Leaf $f)) ($got -join ',')
}

# ---- Q8: diff 段落归属（只落 Show-UsageFace 用法面） ----
function Get-DiffAddedNewLines { param([string]$RelPath)
    # 解析 git diff -U0 的 @@ -a,b +c,d @@，收集新增侧行号
    $out = & git -C $RepoRoot diff -U0 -- $RelPath 2>&1
    $numbers = @()
    foreach ($ln in $out) {
        $m = [regex]::Match($ln, '^@@ -\d+(?:,\d+)? \+(?<start>\d+)(?:,(?<count>\d+))? @@')
        if ($m.Success) {
            $start = [int]$m.Groups['start'].Value
            $count = if ($m.Groups['count'].Success) { [int]$m.Groups['count'].Value } else { 1 }
            if ($count -gt 0) { $numbers += ($start..($start + $count - 1)) }
        }
    }
    return @($numbers)
}

function Get-UsageFaceRange { param([string]$Path)
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)
    $start = -1; $end = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($start -lt 0 -and $lines[$i] -match 'function Show-UsageFace') { $start = $i }
        if ($start -ge 0 -and $i -gt $start -and $lines[$i] -match '^\s*"@\s*$') { $end = $i; break }
    }
    return @{ start = $start + 1; end = $end + 1 }
}

foreach ($rel in @('rdd-engine/scripts/delivery-bridge.ps1', 'rdd-engine/scripts/goal-tree.ps1')) {
    $abs = Join-Path $RepoRoot $rel
    $range = Get-UsageFaceRange $abs
    Assert-True ($range.start -gt 0 -and $range.end -ge $range.start) ('Q8 ' + (Split-Path -Leaf $rel) + ' 用法面区间可定位') ($range.start.ToString() + '-' + $range.end.ToString())
    $added = Get-DiffAddedNewLines $rel
    $inside = @($added | Where-Object { $_ -ge $range.start -and $_ -le $range.end })
    Assert-True ($added.Count -gt 0 -and $inside.Count -eq $added.Count) ('Q8 ' + (Split-Path -Leaf $rel) + ' diff 新增行全部落在用法面') (('added=' + $added.Count) + ' inside=' + $inside.Count)
    $addedText = @(& git -C $RepoRoot diff -U0 -- $rel 2>&1 | Where-Object { $_ -match '^\+' -and $_ -notmatch '^\+\+\+' } | ForEach-Object { $_.Substring(1) })
    $codeLike = @($addedText | Where-Object { $_ -match '^\s*function\s+[A-Za-z]' -or $_ -match '^\s*\[Parameter' -or $_ -match '^\s*\[CmdletBinding' })
    Assert-True ($codeLike.Count -eq 0) ('Q8 ' + (Split-Path -Leaf $rel) + ' 新增行无函数/参数定义（不触函数体）') ($codeLike -join ' | ')
}

# ---- 汇总 ----
$fails = @($Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ('qa-verify suite: {0} assertions, {1} failed' -f $Results.Count, $fails.Count)
if ($fails.Count -gt 0) { exit 1 }
exit 0