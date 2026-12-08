# QA acceptance probe — downstream-context-enhancement n11 [整体验收]
# Archive: 2026-11-26-downstream-context-enhancement (requirements/overview.md#整体验收判据)
#
# INDEPENDENT QA acceptance. Expectations are derived from the fixture SOURCE
# files (overview.md sections / 诉求清单 rows / 依赖关系 fields / tasks-init.json)
# and the requirement docs — NOT from the engine implementation nor the n10
# harness. Complements the n10 integration harness with full-fidelity anchors:
#   A = 判据1 全景链（五段全文保真 / 13 项 confirmedPoints 逐行保真 / dependents
#       反推 / instructions 逐字 / start-role DryRun 入口 hop / mermaid 真实解析）
#   B = 判据2 零感知（show 真实差分 / 归档零写入 / QA 包形状 / 多 task 过滤 /
#       无 overview 门控 / 提交变更集）
#   C = 判据3 零负担（模板减法==HEAD / 不命中夹具 / 一页纸豁免）
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File acceptance-n11-qa-probe.ps1
# No git commits; no writes to any real archive; throwaway git repo under %TEMP%.
#
# Caliber note: confirmedPoints content/type/sourceAnchor fidelity is compared
# after the engine's PRE-EXISTING Clean-Cell normalization (backtick strip +
# whitespace collapse; verified byte-identical at 41edecd~1) — semantic fidelity,
# not raw markdown bytes. overview section fields are compared verbatim (LF+trim).

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot   = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$FlowPs1    = Join-Path $RepoRoot 'rdd-engine/scripts/rdd-flow.ps1'
$StartPs1   = Join-Path $RepoRoot 'rdd-engine/scripts/start-role.ps1'
$MermaidCli = Join-Path $RepoRoot '.rdd/tests/cto-sequence-diagram/mermaid-parse.mjs'
$FixtureArc = Join-Path $RepoRoot '.rdd/changes/archive/2026-11-26-openspec-one-way-sync'
$FixtureReq = Join-Path $FixtureArc 'requirements'
$FixHit     = Join-Path $RepoRoot '.rdd/tests/cto-sequence-diagram/fixtures/openspec-sync-engine-tech-direction.md'
$FixMiss    = Join-Path $RepoRoot '.rdd/tests/cto-sequence-diagram/fixtures/two-party-sync-tech-direction.md'
$Template   = Join-Path $RepoRoot 'rdd-cto/design-template.md'
$Guide      = Join-Path $RepoRoot 'rdd-cto/references/design-guide.md'
$Work       = Join-Path $env:TEMP ('n11-acc-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Read-Utf8 { param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}
function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Normalize-Lf { param([string]$Text) return ($Text -replace "`r`n", "`n") }
function Normalize-Cell { param([string]$Value)
    return ($Value -replace '`', '' -replace '<br\s*/?>', ' ' -replace '\s+', ' ').Trim()
}

# Child CLI probe: stdout/stderr to SEPARATE files, read back as UTF-8 so the
# JSON envelope never sees native stderr warnings (tips QA-c3de / QA-9402).
function Invoke-Flow { param([string[]]$ArgList, [string]$Script = $FlowPs1)
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $Work "out-$tag.txt"; $errFile = Join-Path $Work "err-$tag.txt"
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
        & powershell @all 1> $outFile 2> $errFile
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $prev }
    $out = Read-Utf8 $outFile
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $json = $null; try { $json = ($out | ConvertFrom-Json) } catch { }
    return @{ json = $json; exit = $code; raw = $out }
}

# Raw-byte git output via cmd redirection (preserves the UTF-8 BOM of blobs).
function Invoke-GitToFile { param([string]$GitArgs, [string]$Dest)
    $line = 'git -C "' + $RepoRoot + '" ' + $GitArgs + ' > "' + $Dest + '"'
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & cmd /c $line 2> $null } catch { } finally { $ErrorActionPreference = $prev }
}
function Get-TreeHash { param([string]$Dir)
    $parts = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File | Sort-Object FullName)) {
        $parts += ($f.FullName.Substring($Dir.Length) + '=' + (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash)
    }
    return ($parts -join ';')
}
function Get-MermaidBlocks { param([string]$Text)
    return [regex]::Matches($Text, '(?ms)^([ \t]*)```mermaid\r?\n(.*?)^\1```[ \t]*\r?$')
}
function Invoke-MermaidParse { param([string]$DiagramText, [string]$Tag)
    $inFile = Join-Path $Work "mm-$Tag.txt"; $outFile = Join-Path $Work "mm-$Tag.json"
    Write-Utf8NoBom $inFile $DiagramText
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & node $MermaidCli $inFile $outFile 1> $null 2> $null } catch { }
    finally { $ErrorActionPreference = $prev }
    if (-not (Test-Path -LiteralPath $outFile)) { return @{ ok = $null; skipped = $true } }
    $j = Read-Utf8 $outFile | ConvertFrom-Json
    return @{ ok = $j.ok; diagramType = $j.diagramType; skipped = ($j.skipped -eq $true) }
}

# --- independent source-side extractors (expectations come from the FILES) ---
function Get-SectionBody { param([string]$Text, [int]$Level, [string]$Heading)
    $t = Normalize-Lf $Text
    $hashes = '#' * $Level
    $stop = '(?=^##[ \t]|\z)'; if ($Level -eq 3) { $stop = '(?=^##|\z)' }
    $pat = '(?ms)^' + $hashes + '[ \t]*' + [regex]::Escape($Heading) + '[ \t]*\n(.*?)' + $stop
    $m = [regex]::Match($t, $pat)
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return $null
}
function Get-IndexClaimIds { param([string]$OvText, [int]$TaskNum)
    $sec = Get-SectionBody $OvText 2 '需求索引'
    if ($null -eq $sec) { return @() }
    $m = [regex]::Match($sec, ('(?m)^\|\s*' + $TaskNum + '\s*\|[^\n]*$'))
    if (-not $m.Success) { return @() }
    $cells = $m.Value.Trim().Trim('|').Split('|')
    if ($cells.Count -lt 5) { return @() }
    $ids = @(); foreach ($x in [regex]::Matches($cells[4], 'R\d+')) { $ids += $x.Value }
    return $ids
}
function Get-ClaimRow { param([string]$OvText, [string]$Rid)
    $sec = Get-SectionBody $OvText 3 '诉求清单'
    if ($null -eq $sec) { return $null }
    $m = [regex]::Match($sec, ('(?m)^\|\s*' + [regex]::Escape($Rid) + '\s*\|[^\n]*$'))
    if (-not $m.Success) { return $null }
    $cells = $m.Value.Trim().Trim('|').Split('|') | ForEach-Object { Normalize-Cell $_ }
    if ($cells.Count -lt 4) { return $null }
    return @{ content = $cells[1]; type = $cells[2]; anchor = $cells[3] }
}
function Get-ExpectedDeps { param([string]$ReqDir, $InitTasks, [int]$TargetId)
    $exp = @()
    for ($i = 0; $i -lt @($InitTasks).Count; $i++) {
        $p = Join-Path $ReqDir (Split-Path -Leaf ([string]$InitTasks[$i].requirement))
        if (-not (Test-Path -LiteralPath $p)) { continue }
        $m = [regex]::Match((Read-Utf8 $p), '依赖：#(\d+)（([^）]*)）')
        if ($m.Success -and [int]$m.Groups[1].Value -eq $TargetId) {
            $exp += @{ id = ($i + 1); note = $m.Groups[2].Value; title = [string]$InitTasks[$i].title }
        }
    }
    return $exp
}
function Remove-SeqEntry { param([string]$Text)
    $lines = @((Normalize-Lf $Text) -split "`n"); $keep = @(); $i = 0
    while ($i -lt $lines.Count) {
        if ($lines[$i] -match '^- \*\*关键交互时序\*\*') {
            $i++
            while ($i -lt $lines.Count -and $lines[$i] -notmatch '^\s*```\s*$') { $i++ }
            if ($i -lt $lines.Count) { $i++ }
            continue
        }
        $keep += $lines[$i]; $i++
    }
    return ($keep -join "`n")
}
function Test-PointsFidelity { param($Points, [string]$OvText, [string[]]$Ids)
    $pts = @($Points)
    if ($pts.Count -ne $Ids.Count) { return $false }
    foreach ($id in $Ids) {
        $hit = @($pts | Where-Object { [string]$_.id -eq $id })
        if ($hit.Count -ne 1) { return $false }
        $row = Get-ClaimRow $OvText $id
        if ($null -eq $row) { return $false }
        if ((Normalize-Cell ([string]$hit[0].content)) -ne $row.content) { return $false }
        if ((Normalize-Cell ([string]$hit[0].type)) -ne $row.type) { return $false }
        if ((Normalize-Cell ([string]$hit[0].sourceAnchor)) -ne $row.anchor) { return $false }
    }
    return $true
}

# --- machinery self check: own BOM (tip QA-4183 — PS5.1 Chinese literals) ---
$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
Assert-True ($selfBytes.Length -ge 3 -and $selfBytes[0] -eq 0xEF -and $selfBytes[1] -eq 0xBB -and $selfBytes[2] -eq 0xBF) `
    'machinery: 探针自身 UTF-8 BOM 三字节在场（PS5.1 中文解析前提）' `
    ('first3=' + (($selfBytes | Select-Object -First 3 | ForEach-Object { $_.ToString('X2') }) -join ' '))

New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location $Work
try {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { git init -q 2>$null | Out-Null } catch { } finally { $ErrorActionPreference = $prev }

    $ArcName = Split-Path -Leaf $Work
    $ArcDir  = Join-Path $Work ".rdd/changes/archive/$ArcName"
    $ReqDir  = Join-Path $ArcDir 'requirements'
    New-Item -ItemType Directory -Path $ReqDir -Force | Out-Null
    foreach ($f in @('overview.md', 'openspec-sync-engine.md', 'openspec-sync-role-flow.md', 'openspec-sync-install-option.md')) {
        Copy-Item -LiteralPath (Join-Path $FixtureReq $f) -Destination (Join-Path $ReqDir $f)
    }
    Copy-Item -LiteralPath (Join-Path $FixtureArc 'tasks-init.json') -Destination (Join-Path $ArcDir 'tasks-init.json')
    $initTasks = Read-Utf8 (Join-Path $ArcDir 'tasks-init.json') | ConvertFrom-Json
    $OvText = Read-Utf8 (Join-Path $ReqDir 'overview.md')
    $ri = Invoke-Flow @('-Command', 'init', '-Archive', $ArcDir, '-TasksFile', (Join-Path $ArcDir 'tasks-init.json'))
    Assert-True ($ri.json.success -eq $true -and $ri.json.data.taskCount -eq 3) 'setup: 夹具副本 init 3 tasks（D5 复制副本，真实在途归档零触碰）' $ri.raw
    $hash0 = Get-TreeHash $ArcDir; $reqHash0 = Get-TreeHash $ReqDir
    $files0 = @(Get-ChildItem -LiteralPath $ArcDir -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($ArcDir.Length) })

    # ================= A — 判据1 设计者开箱即有全景 =================
    Write-Output '--- A: 判据1 全景链（全文保真独立锚）---'

    # A0 entry hop: start-role DryRun on the pristine copy (before any mutation)
    $hashPreSr = Get-TreeHash $ArcDir
    $sr = Invoke-Flow @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', (Join-Path $ArcDir 'task.json'), '-DryRun') $StartPs1
    Assert-True ($sr.exit -eq 0) 'A0: start-role -Role CTO -TaskId 1 -DryRun exit 0（start-role 入口 hop）' ("exit=" + $sr.exit)
    Assert-True ($sr.raw.IndexOf('rdd-cto') -ge 0 -and $sr.raw.IndexOf($ArcName) -ge 0) 'A0: DryRun 预览锚定 preset rdd-cto + 夹具归档名' ($sr.raw.Substring(0, [Math]::Min(160, $sr.raw.Length)))
    Assert-True ((Get-TreeHash $ArcDir) -eq $hashPreSr) 'A0: DryRun 零副作用（夹具 task.json 树 hash 不变）' ''
    $realRdd = Join-Path $RepoRoot '.rdd'
    $residue = @(Get-ChildItem -LiteralPath $realRdd -Recurse -File -Force |
        Where-Object { $_.Extension -in '.json', '.jsonl', '.md', '.txt' } |
        Select-String -SimpleMatch $ArcName -List)
    Assert-True ($residue.Count -eq 0) 'A0: 真实仓 .rdd 零残留（DryRun 不写会话锚/注册表）' ("hits=" + $residue.Count)

    $rh = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $ArcDir)
    $d = $rh.json.data; $ov = $d.overview; $t = @($d.tasks)[0]
    Assert-True ($rh.exit -eq 0) 'A1: handoff -Role CTO -TaskId 1 exit 0' ("exit=" + $rh.exit)

    # A2 five-section FULL-TEXT fidelity (packet field == source section body)
    $secMap = @{ background = @(2, '背景'); index = @(2, '需求索引'); constraints = @(2, '关键约束'); outOfScope = @(3, '范围外（明确排除）'); acceptance = @(2, '整体验收判据') }
    foreach ($k in @('background', 'index', 'constraints', 'outOfScope', 'acceptance')) {
        $expect = Get-SectionBody $OvText $secMap[$k][0] $secMap[$k][1]
        $got = Normalize-Lf ([string]$ov.$k).Trim()
        Assert-True ($null -ne $expect -and $got -eq (Normalize-Lf $expect)) ("A2: overview.{0} == 源段全文逐字保真（LF+trim）" -f $k) ("lenGot=" + $got.Length + " lenSrc=" + ([string]$expect).Length)
    }
    Assert-True (([string]$ov.outOfScope).IndexOf('开放问题') -lt 0) 'A2: outOfScope 未吞并同级 H3「开放问题」（H3 边界）' ''
    Assert-True (([string]$ov.background).IndexOf('需求全貌') -lt 0) 'A2: background 未越界到下一 H2「需求全貌」（H2 边界）' ''
    $lineTotal = 0
    foreach ($k in @('background', 'index', 'constraints', 'outOfScope', 'acceptance')) {
        $v = [string]$ov.$k; if ($v.Length -gt 0) { $lineTotal += @($v -split "\r?\n").Count }
    }
    Assert-True ($lineTotal -le 60) 'A2: overview 块内容行数 ≤ 60（R10 预算）' ("实际 {0} 行" -f $lineTotal)
    Assert-True (([string]$ov.path).IndexOf($ArcName) -ge 0 -and ([string]$ov.path).IndexOf('overview.md') -ge 0) 'A2: path 含归档目录名+文件名（D12 Get-RelativePath 现状形态）' ([string]$ov.path)

    # A3 confirmedPoints: full per-row fidelity for ALL 13 (not just an anchor)
    $ids1 = Get-IndexClaimIds $OvText 1
    $gotIds = @(@($t.confirmedPoints) | ForEach-Object { [string]$_.id })
    $setOk = ($gotIds.Count -eq $ids1.Count -and $ids1.Count -eq 13)
    foreach ($x in $ids1) { if ($gotIds -notcontains $x) { $setOk = $false } }
    Assert-True $setOk 'A3: confirmedPoints id 集合 == 索引行 #1 覆盖诉求（恰 13 项，非全量）' ($gotIds -join ',')
    Assert-True ($gotIds -notcontains 'R2') 'A3: 非本件覆盖的 R2 不在 confirmedPoints（过滤而非全量）' ''
    Assert-True (Test-PointsFidelity $t.confirmedPoints $OvText $ids1) 'A3: 13 项 content/type/sourceAnchor 逐行 == 诉求清单源行（既有 Clean-Cell 归一化口径）' ''

    # A4 dependents: reverse derivation from 依赖关系 fields (independent)
    $expDeps = Get-ExpectedDeps $ReqDir $initTasks 1
    $deps = @($t.dependents)
    $depOk = ($deps.Count -eq $expDeps.Count -and $expDeps.Count -eq 2)
    foreach ($e in $expDeps) {
        $hit = @($deps | Where-Object { [int]$_.id -eq $e.id })
        if ($hit.Count -ne 1 -or [string]$hit[0].note -ne $e.note -or [string]$hit[0].title -ne $e.title) { $depOk = $false }
    }
    Assert-True $depOk 'A4: dependents == 需求件依赖字段反推（恰 id 2/3，note+title 逐字同源）' (($deps | ConvertTo-Json -Compress -Depth 4))

    # A5 instructions: existing 4 unchanged + 5th verbatim AC-4 wording with path
    $ins = @($d.instructions)
    $expect5 = 'overview 摘录已内联；完整文件在 ' + [string]$ov.path + '，仅当摘录不足或与本件关系不清时查阅'
    Assert-True ($ins.Count -eq 5 -and [string]$ins[4] -eq $expect5) 'A5: instructions 第 5 条 == AC-4 文案逐字（path 插值一处真源）' ([string]$ins[4])

    # A6 start embeds handoff + claim shares fields (cross-command same-source)
    $rs = Invoke-Flow @('-Command', 'start', '-Role', 'CTO', '-TaskId', '1', '-Archive', $ArcDir)
    $shOv = $rs.json.data.handoff.overview
    Assert-True ($rs.exit -eq 0 -and $null -ne $shOv -and @($rs.json.data.handoff.tasks[0].confirmedPoints).Count -eq 13) 'A6: start -Role CTO 嵌 handoff 同携带 overview + 13 项（start/handoff 同源）' ("exit=" + $rs.exit)
    # R9 read-only phase: start/handoff/DryRun must not write the archive at all
    Assert-True ((Get-TreeHash $ArcDir) -eq $hash0) 'A6: 只读命令阶段（DryRun/start/handoff）归档树 hash 不变（R9 摘录零落盘）' ''
    $rc = Invoke-Flow @('-Command', 'claim', '-Role', 'CTO', '-TaskId', '1', '-Archive', $ArcDir)
    $ct = $rc.json.data.task
    Assert-True ($rc.json.data.claimed -eq $true -and @($ct.confirmedPoints).Count -eq 13 -and @($ct.dependents).Count -eq 2) 'A6: claim task 条目同享 confirmedPoints/dependents（跨命令同源）' ("claimed=" + $rc.json.data.claimed)

    # A7 #2 side: hit fixture per NEW template, one diagram inline, real parse
    $hitText = Read-Utf8 $FixHit
    $blocks = @(Get-MermaidBlocks $hitText)
    $techSec = [regex]::Match((Normalize-Lf $hitText), '(?ms)^## 技术方案\n.*?(?=^## )')
    Assert-True ($blocks.Count -eq 1 -and $techSec.Success -and $techSec.Value.IndexOf('关键交互时序') -ge 0 -and $techSec.Value.IndexOf('```mermaid') -ge 0) 'A7: 命中夹具恰一张图内联主文档「技术方案」下（DEV 读主文档直接看到调用顺序）' ("blocks=" + $blocks.Count)
    if ($blocks.Count -eq 1) {
        $body = $blocks[0].Groups[2].Value; $names = @()
        foreach ($m in [regex]::Matches($body, '(?m)^[ \t]*participant[ \t]+\w+[ \t]+as[ \t]+(.+?)[ \t]*\r?$')) { $names += $m.Groups[1].Value }
        Assert-True ($names -contains 'PM' -and $names -contains 'Engine' -and $names -contains 'CTO' -and $names -contains 'openspec CLI') 'A7: 四方 PM/Engine/CTO/openspec CLI（≥3 方触发命中）' ($names -join ',')
        $pr = Invoke-MermaidParse $body 'hit'
        if ($pr.skipped) { Assert-True $false 'A7: 命中夹具 mermaid.parse 真实解析（D8 语法锚）' 'node/helper 未产出结果（SKIP 视为不通过）' }
        else { Assert-True ($pr.ok -eq $true -and $pr.diagramType -eq 'sequence') 'A7: 命中夹具 mermaid.parse ok=true diagramType=sequence（D8 语法锚）' ([string]$pr.diagramType) }
    }

    # B3 multi-task packet BEFORE any routing mutation (all 3 tasks still CTO-owned)
    $rm = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-Archive', $ArcDir)
    $mt = @($rm.json.data.tasks)
    $ids3 = Get-IndexClaimIds $OvText 3
    $t3 = @($mt | Where-Object { [int]$_.id -eq 3 })[0]
    Assert-True ($rm.exit -eq 0 -and $mt.Count -eq 3 -and $rm.json.data.PSObject.Properties.Name -contains 'overview') 'B3: 多 task 包（不带 TaskId）3 条 task + overview 顶层单块' ("count=" + $mt.Count)
    Assert-True (Test-PointsFidelity $t3.confirmedPoints $OvText $ids3) 'B3: task3 confirmedPoints == 索引行 #3（6 项逐行保真，各自过滤）' ($ids3 -join ',')

    # ================= B — 判据2 非执行者零感知 =================
    Write-Output '--- B: 判据2 零感知（真实差分 + QA 包 + 门控）---'

    $prePath = Join-Path $Work 'pre-rdd-flow.ps1'
    Invoke-GitToFile 'show 41edecd~1:rdd-engine/scripts/rdd-flow.ps1' $prePath
    $preBytes = [System.IO.File]::ReadAllBytes($prePath)
    Assert-True ($preBytes.Length -gt 3 -and $preBytes[0] -eq 0xEF -and $preBytes[1] -eq 0xBB -and $preBytes[2] -eq 0xBF) 'B1: 改前引擎 blob BOM 完整（cmd 原始字节导出）' ('len=' + $preBytes.Length)
    $showNew = Invoke-Flow @('-Command', 'show', '-Archive', $ArcDir)
    $showOld = Invoke-Flow @('-Command', 'show', '-Archive', $ArcDir) $prePath
    Assert-True ($showNew.exit -eq 0 -and $showOld.exit -eq 0 -and (Normalize-Lf $showNew.raw) -eq (Normalize-Lf $showOld.raw)) 'B1: show 改前/改后输出逐字一致（审视者/编排者零感知，真实差分）' ("new=" + $showNew.exit + " old=" + $showOld.exit)
    Assert-True ($showNew.raw.IndexOf('confirmedPoints') -lt 0 -and $showNew.raw.IndexOf('overview') -lt 0) 'B1: show 输出零 overview/confirmedPoints 注入' ''

    # real routing hop CTO->QA(VERIFY) then the QA packet shape
    $rr = Invoke-Flow @('-Command', 'set-route', '-TaskId', '2', '-To', 'QA', '-Phase', 'VERIFY', '-Archive', $ArcDir)
    Assert-True ($rr.exit -eq 0 -and $rr.json.data.phase -eq 'VERIFY') 'B2: set-route task 2 CTO→QA（VERIFY）真实路由成功' $rr.raw
    $rq = Invoke-Flow @('-Command', 'handoff', '-Role', 'QA', '-TaskId', '2', '-Archive', $ArcDir)
    $qt = @($rq.json.data.tasks)[0]; $qins = @($rq.json.data.instructions)
    Assert-True ($rq.exit -eq 0 -and $null -eq $qt.design) 'B2: QA 包 tasks[0].design=null（独立性禁读 design/）' ("exit=" + $rq.exit)
    Assert-True ($rq.json.data.PSObject.Properties.Name -contains 'overview') 'B2: QA 包 overview 块在场（需求侧上下文，不违反独立性）' ''
    Assert-True ($qins.Count -eq 6 -and $qins[5].IndexOf('禁止读取 design/') -ge 0 -and $qins[5].IndexOf('需求侧') -ge 0) 'B2: QA instructions 6 条，第 6 条=禁读 design/ + overview 属需求侧' (($qins | ConvertTo-Json -Compress))
    $ids2 = Get-IndexClaimIds $OvText 2
    Assert-True (Test-PointsFidelity $qt.confirmedPoints $OvText $ids2) 'B2: QA task2 confirmedPoints == 索引行 #2（9 项逐行保真）' ($ids2 -join ',')
    $expDeps2 = Get-ExpectedDeps $ReqDir $initTasks 2
    Assert-True (@($qt.dependents).Count -eq 0 -and $expDeps2.Count -eq 0) 'B2: task2 无依赖方 -> dependents 空数组（源文件无 依赖：#2）' ''

    # no-overview archive: field-level gate + instructions cross-anchor
    $PlainDir = Join-Path $Work '.rdd/changes/archive/n11-plain'; $PlainReq = Join-Path $PlainDir 'requirements'
    New-Item -ItemType Directory -Path $PlainReq -Force | Out-Null
    foreach ($f in @('openspec-sync-engine.md', 'openspec-sync-role-flow.md')) {
        Copy-Item -LiteralPath (Join-Path $FixtureReq $f) -Destination (Join-Path $PlainReq $f)
    }
    Write-Utf8NoBom (Join-Path $PlainDir 'tasks-init.json') '[{ "title": "无 overview 归档任务", "requirement": "requirements/openspec-sync-engine.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "n11-plain" }]'
    $rpi = Invoke-Flow @('-Command', 'init', '-Archive', $PlainDir, '-TasksFile', (Join-Path $PlainDir 'tasks-init.json'))
    $rp = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $PlainDir)
    $pt = @($rp.json.data.tasks)[0]; $pins = @($rp.json.data.instructions)
    Assert-True ($rpi.json.success -eq $true -and $rp.exit -eq 0 -and $rp.json.data.PSObject.Properties.Name -notcontains 'overview') 'B4: 无 overview 归档 handoff 零注入（overview 键缺失，字段级门控）' ("exit=" + $rp.exit)
    Assert-True ($pt.PSObject.Properties.Name -notcontains 'confirmedPoints' -and $pt.PSObject.Properties.Name -notcontains 'dependents' -and $pins.Count -eq 4) 'B4: 无 overview task 条目零注入 + instructions 4 条' ''
    Assert-True ((($ins | Select-Object -First 4) -join '|') -eq (($pins | Select-Object -First 4) -join '|')) 'B4: 有 overview 包前 4 条 instructions == 无 overview 包 4 条逐字（追加式扩容，既有原文不动）' ''

    # commit change-set anchor
    $diffFile = Join-Path $Work 'commit-files.txt'
    Invoke-GitToFile 'diff --name-only 41edecd~1 41edecd' $diffFile
    $commitFiles = @((Normalize-Lf (Read-Utf8 $diffFile)) -split "`n" | Where-Object { $_.Trim() })
    $forbidden = @($commitFiles | Where-Object { $_ -match 'delivery-bridge\.ps1$|SKILL\.md$|overview-template\.md$' })
    Assert-True ($commitFiles.Count -eq 5 -and $commitFiles -contains 'rdd-engine/scripts/rdd-flow.ps1' -and $forbidden.Count -eq 0) 'B5: #1 提交恰 5 文件，零触碰 delivery-bridge/SKILL/overview-template（AC-9）' ($commitFiles -join ',')

    # ================= C — 判据3 不命中触发条件零负担 =================
    Write-Output '--- C: 判据3 零负担（模板减法==HEAD + 不命中夹具）---'

    $headTmplPath = Join-Path $Work 'head-design-template.md'
    Invoke-GitToFile 'show HEAD:rdd-cto/design-template.md' $headTmplPath
    $stripped = (Remove-SeqEntry (Read-Utf8 $Template)).TrimEnd("`n")
    $headTmpl = (Normalize-Lf (Read-Utf8 $headTmplPath)).TrimEnd("`n")
    Assert-True ($stripped -eq $headTmpl) 'C1: 模板减去可选条目 == HEAD 模板逐字一致（不命中文档形状零新增负担）' ("lenStripped=" + $stripped.Length + " lenHead=" + $headTmpl.Length)
    $missText = Read-Utf8 $FixMiss
    Assert-True ((-not [regex]::Match($missText, '(?m)^- \*\*关键交互时序\*\*').Success) -and @(Get-MermaidBlocks $missText).Count -eq 0) 'C2: 不命中夹具零时序条目零图（两方同步调用、单模块）' ''
    Assert-True ((Normalize-Lf (Read-Utf8 $Guide)).IndexOf('主体文档，1 页纸以内（时序图不计入页数）。') -ge 0) 'C3: guide 一页纸豁免行在场（时序图不计入页数）' ''

    # R9 transmission-only: claim/set-route legitimately mutate task.json in place
    # (routing state), so the invariant is NO new archive file (excerpt never lands)
    # + requirements/* byte-immutable. File SET must be unchanged across the chain.
    $filesNow = @(Get-ChildItem -LiteralPath $ArcDir -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($ArcDir.Length) })
    Assert-True (($filesNow -join '|') -eq ($files0 -join '|')) 'B6: 全链后归档文件集合不增不减（R9 摘录传输态，无新文件落盘；task.json 仅路由原地写）' ("files0=" + $files0.Count + " now=" + $filesNow.Count)
    Assert-True ((Get-TreeHash $ReqDir) -eq $reqHash0) 'B6: requirements/*（含 overview.md）全链逐字不变（全量路径零感知）' ''
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

$failCount = @($Results | Where-Object { -not $_.ok }).Count
$passCount = @($Results | Where-Object { $_.ok }).Count
Write-Output '=== SUMMARY ==='
Write-Output ("total={0} passed={1} failed={2}" -f ($passCount + $failCount), $passCount, $failCount)
if ($failCount -gt 0) { exit 1 }
exit 0
