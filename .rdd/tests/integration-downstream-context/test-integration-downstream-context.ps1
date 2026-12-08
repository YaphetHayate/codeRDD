# Integration harness — downstream-context-enhancement n10 [集成/联调]
# Archive: 2026-11-26-downstream-context-enhancement (requirements/overview.md#整体验收判据)
#
# Mission: REAL end-to-end chaining across the two delivered requirements —
#   #1 handoff overview distilled context (rdd-flow.ps1, committed 41edecd)
#   #2 CTO Mermaid sequence-diagram library (design-template/design-guide, worktree)
# NOT a re-run of the per-requirement sub-acceptance suites: this harness drives
# the live CLI chain (init -> start -> handoff -> claim -> set-route -> QA handoff)
# on a fixture COPY (decision D5) and cross-checks that the data handed between
# modules is mechanically same-source (overview.md -> packet; requirement files
# -> dependents; template -> sample design doc -> real mermaid.parse, D8 anchor).
#
# Criteria coverage:
#   S1 = 判据 1 设计者开箱即有全景   S2 = 判据 2 非执行者零感知
#   S3 = 判据 3 不命中触发条件零负担
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File test-integration-downstream-context.ps1
# No git commits; no writes to any real archive; throwaway git repo under %TEMP%.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$RepoRoot   = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$FlowPs1    = Join-Path $RepoRoot 'rdd-engine/scripts/rdd-flow.ps1'
$MermaidCli = Join-Path $RepoRoot '.rdd/tests/cto-sequence-diagram/mermaid-parse.mjs'
$FixtureArc = Join-Path $RepoRoot '.rdd/changes/archive/2026-11-26-openspec-one-way-sync'
$FixtureReq = Join-Path $FixtureArc 'requirements'
$FixHit     = Join-Path $RepoRoot '.rdd/tests/cto-sequence-diagram/fixtures/openspec-sync-engine-tech-direction.md'
$FixMiss    = Join-Path $RepoRoot '.rdd/tests/cto-sequence-diagram/fixtures/two-party-sync-tech-direction.md'
$Template   = Join-Path $RepoRoot 'rdd-cto/design-template.md'
$Guide      = Join-Path $RepoRoot 'rdd-cto/references/design-guide.md'
$LiveDesign = Join-Path $RepoRoot '.rdd/changes/archive/2026-11-26-downstream-context-enhancement/design/handoff-overview-context-cto.md'
$Work       = Join-Path $env:TEMP ('itd-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
$Skips = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Record-Skip { param([string]$Name, [string]$Reason)
    $script:Skips += @{ name = $Name; reason = $Reason }
    Write-Output ("SKIP  {0}   {1}" -f $Name, $Reason)
}
function Read-Utf8 { param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}
function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Normalize-Lf { param([string]$Text) return ($Text -replace "`r`n", "`n") }

# Child CLI probe: stdout/stderr to SEPARATE files (tip DEV-ec2c: never merge
# native stderr into PS 5.1 streams), read back as UTF-8 so JSON never sees warnings.
function Invoke-Flow { param([string[]]$ArgList, [string]$Script = $FlowPs1)
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $Work "flow-out-$tag.txt"
    $errFile = Join-Path $Work "flow-err-$tag.txt"
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
        & powershell @all 1> $outFile 2> $errFile
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevEap }
    $out = Read-Utf8 $outFile
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $json = $null
    try { $json = ($out | ConvertFrom-Json) } catch { }
    return @{ json = $json; exit = $code; raw = $out }
}

# Raw-byte git output via cmd redirection (preserves the UTF-8 BOM of extracted
# blobs; a PS pipeline would re-encode). stderr silenced under EAP Continue.
function Invoke-GitToFile { param([string]$GitArgs, [string]$Dest)
    $line = 'git -C "' + $RepoRoot + '" ' + $GitArgs + ' > "' + $Dest + '"'
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & cmd /c $line 2> $null } catch { }
    finally { $ErrorActionPreference = $prevEap }
}

function Get-TreeHash { param([string]$Dir)
    $parts = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File | Sort-Object FullName)) {
        $parts += ($f.FullName.Substring($Dir.Length) + '=' + (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash)
    }
    return ($parts -join ';')
}

# Every ```mermaid fenced block, tolerating indentation (template nests at 2sp).
# Group 1 = indentation, Group 2 = body (same caliber as the QA verify suite).
function Get-MermaidBlocks { param([string]$Text)
    return [regex]::Matches($Text, '(?ms)^([ \t]*)```mermaid\r?\n(.*?)^\1```[ \t]*\r?$')
}
function Remove-MermaidBlocks { param([string]$Text)
    $rx = [regex]'(?ms)^([ \t]*)```mermaid\r?\n(.*?)^\1```[ \t]*\r?\n?'
    return $rx.Replace($Text, '')
}
function Get-BodyLineCount { param([string]$DocText)
    return @((Normalize-Lf (Remove-MermaidBlocks $DocText)) -split "`n").Count
}

# Real-parser anchor (D8): diagram text -> node mermaid-parse.mjs -> result JSON.
function Invoke-MermaidParse { param([string]$DiagramText, [string]$Tag)
    $inFile  = Join-Path $Work ("mm-$Tag.txt")
    $outFile = Join-Path $Work ("mm-$Tag.json")
    $errFile = Join-Path $Work ("mm-$Tag.err.txt")
    Write-Utf8NoBom $inFile $DiagramText
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & node $MermaidCli $inFile $outFile 1> $null 2> $errFile } catch { }
    finally { $ErrorActionPreference = $prevEap }
    if (-not (Test-Path -LiteralPath $outFile)) {
        $err = ''
        if (Test-Path -LiteralPath $errFile) { $err = Read-Utf8 $errFile }
        return @{ ok = $null; skipped = $true; reason = ('node/helper 未产出结果（stderr: ' + $err.Trim() + '）') }
    }
    $j = Read-Utf8 $outFile | ConvertFrom-Json
    return @{ ok = $j.ok; diagramType = $j.diagramType; error = $j.error; skipped = ($j.skipped -eq $true); reason = $j.reason }
}

# Expected confirmedPoints R# set — derived from the fixture overview INDEX row
# (mechanical same-source anchor: the packet must equal what the source says).
function Get-IndexClaimIds { param([string]$OverviewText, [int]$TaskNum)
    $pat = '(?m)^\|\s*' + $TaskNum + '\s*\|[^|]*\|[^|]*\|[^|]*\|([^|]*)\|'
    $m = [regex]::Match($OverviewText, $pat)
    if (-not $m.Success) { return @() }
    $ids = @()
    foreach ($x in [regex]::Matches($m.Groups[1].Value, 'R\d+')) { $ids += $x.Value }
    return $ids
}

# Expected dependents for $TargetId — derived from the route's requirement files'
# 依赖关系 declarations (first full-width paren group = note): the SOURCE side of
# the engine's mechanical reverse derivation, independent of the engine code.
function Get-ExpectedDependents { param([string]$ReqDir, $InitTasks, [int]$TargetId)
    $expected = @()
    for ($i = 0; $i -lt @($InitTasks).Count; $i++) {
        $reqPath = Join-Path $ReqDir (Split-Path -Leaf ([string]$InitTasks[$i].requirement))
        if (-not (Test-Path -LiteralPath $reqPath)) { continue }
        $m = [regex]::Match((Read-Utf8 $reqPath), '依赖：#(\d+)（([^）]*)）')
        if ($m.Success -and [int]$m.Groups[1].Value -eq $TargetId) {
            $expected += @{ id = ($i + 1); note = $m.Groups[2].Value }
        }
    }
    return $expected
}

# Remove the optional sequence entry (bullet + its indented mermaid placeholder
# fence) from the template -> the pre-#2 document shape (判据 3 zero-burden proof).
function Remove-TemplateSeqEntry { param([string]$Text)
    $lines = @((Normalize-Lf $Text) -split "`n")
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^- \*\*关键交互时序\*\*') { $start = $i; break }
    }
    if ($start -lt 0) { return ($lines -join "`n") }
    $end = $start
    $inFence = $false
    for ($j = $start + 1; $j -lt $lines.Count; $j++) {
        if ($lines[$j] -match '^\s*```mermaid') { $inFence = $true; continue }
        if ($inFence -and $lines[$j] -match '^\s*```\s*$') { $end = $j; break }
    }
    $kept = @()
    for ($k = 0; $k -lt $lines.Count; $k++) {
        if ($k -ge $start -and $k -le $end) { continue }
        $kept += $lines[$k]
    }
    return ($kept -join "`n")
}

# --- machinery self check: own BOM (tip QA-4183 — PS5.1 Chinese literals) ---
$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
Assert-True ($selfBytes.Length -ge 3 -and $selfBytes[0] -eq 0xEF -and $selfBytes[1] -eq 0xBB -and $selfBytes[2] -eq 0xBF) `
    'machinery: 套件自身 UTF-8 BOM 三字节在场（PS5.1 中文解析前提）' `
    ('first3=' + (($selfBytes | Select-Object -First 3 | ForEach-Object { $_.ToString('X2') }) -join ' '))

New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location $Work
try {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { git init -q 2>$null | Out-Null } catch { }
    finally { $ErrorActionPreference = $prevEap }

    # ---- fixture COPY + init (D5: the in-flight real archive is never touched) ----
    $ArcName = 'itd-openspec'
    $ArcDir  = Join-Path $Work ".rdd/changes/archive/$ArcName"
    $ReqDir  = Join-Path $ArcDir 'requirements'
    New-Item -ItemType Directory -Path $ReqDir -Force | Out-Null
    foreach ($f in @('overview.md', 'openspec-sync-engine.md', 'openspec-sync-role-flow.md', 'openspec-sync-install-option.md')) {
        Copy-Item -LiteralPath (Join-Path $FixtureReq $f) -Destination (Join-Path $ReqDir $f)
    }
    Copy-Item -LiteralPath (Join-Path $FixtureArc 'tasks-init.json') -Destination (Join-Path $ArcDir 'tasks-init.json')
    $initTasks = Read-Utf8 (Join-Path $ArcDir 'tasks-init.json') | ConvertFrom-Json
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $ArcDir, '-TasksFile', (Join-Path $ArcDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 3) 'setup: 夹具副本 init 3 tasks（D5 复制副本策略，真实在途归档零触碰）' $r.raw
    $hash0 = Get-TreeHash $ArcDir
    $reqHash0 = Get-TreeHash $ReqDir

    # =========================================================================
    # S1 — 判据 1：设计者开箱即有全景（#1 handoff 上下文 × #2 新模板时序图）
    # =========================================================================
    Write-Output '--- S1: 设计者开箱即有全景（判据 1）---'

    $rs = Invoke-Flow @('-Command', 'start', '-Role', 'CTO', '-TaskId', '1', '-Archive', $ArcDir)
    Assert-True ($rs.exit -eq 0 -and $rs.json.data.handoff.PSObject.Properties.Name -contains 'overview') 'S1: start -Role CTO 嵌 handoff 自动携带 overview 块（start-role 入口上下文 hop）' ("exit=" + $rs.exit)

    $rh = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $ArcDir)
    $d = $rh.json.data
    Assert-True ($rh.exit -eq 0) 'S1: handoff -Role CTO -TaskId 1 exit 0' ("exit=" + $rh.exit)
    $ov = $d.overview
    $fields = @('path', 'background', 'index', 'constraints', 'outOfScope', 'acceptance')
    $missing = @($fields | Where-Object { $ov.PSObject.Properties.Name -notcontains $_ })
    Assert-True ($missing.Count -eq 0) 'S1: overview 块六键齐备（段缺失=null 键恒在语义）' ($missing -join ',')
    $nullSecs = @($fields | Where-Object { $_ -ne 'path' -and $null -eq $ov.$_ })
    Assert-True ($nullSecs.Count -eq 0) 'S1: 五段全部提取非 null（背景/索引/约束/范围外/整体验收）' ($nullSecs -join ',')
    Assert-True (([string]$ov.path).IndexOf($ArcName) -ge 0 -and ([string]$ov.path).IndexOf('overview.md') -ge 0) 'S1: path = Get-RelativePath 现状形态（D12：含归档目录名+文件名）' ([string]$ov.path)
    $lineTotal = 0
    foreach ($f in @('background', 'index', 'constraints', 'outOfScope', 'acceptance')) {
        $v = $ov.$f
        if ($null -ne $v -and ([string]$v).Length -gt 0) { $lineTotal += @(([string]$v) -split "\r?\n").Count }
    }
    Assert-True ($lineTotal -le 60) 'S1: overview 块内容行数 ≤ 60（R10 预算）' ("实际 {0} 行" -f $lineTotal)

    # confirmedPoints: packet == overview index row (mechanical same-source)
    $ovText = Read-Utf8 (Join-Path $ReqDir 'overview.md')
    $expectRs = Get-IndexClaimIds $ovText 1
    $t = @($d.tasks)[0]
    $gotRs = @(@($t.confirmedPoints) | ForEach-Object { [string]$_.id })
    $sameSet = ($gotRs.Count -eq $expectRs.Count)
    if ($sameSet) { foreach ($x in $expectRs) { if ($gotRs -notcontains $x) { $sameSet = $false } } }
    Assert-True ($sameSet -and $expectRs.Count -eq 13) 'S1: confirmedPoints == overview 索引行 #1 覆盖诉求机械推导（13 项，非全量）' ($gotRs -join ',')
    $r1 = @(@($t.confirmedPoints) | Where-Object { [string]$_.id -eq 'R1' })[0]
    Assert-True ($null -ne $r1 -and ([string]$r1.content).IndexOf('完整产出') -ge 0) 'S1: R1 content 取诉求清单内容列（同源保真）' ([string]$r1.content)

    # dependents: packet == requirement files' 依赖关系 reverse derivation
    $expDeps = Get-ExpectedDependents $ReqDir $initTasks 1
    $deps = @($t.dependents)
    $depOk = ($deps.Count -eq $expDeps.Count -and $expDeps.Count -eq 2)
    foreach ($e in $expDeps) {
        $hit = @($deps | Where-Object { [int]$_.id -eq $e.id })
        if ($hit.Count -ne 1 -or [string]$hit[0].note -ne $e.note) { $depOk = $false }
    }
    Assert-True $depOk 'S1: dependents == 各需求件依赖关系字段反推（恰 id 2/3 + 括号备注逐字）' (($deps | ConvertTo-Json -Compress -Depth 4))
    $dep2 = @($deps | Where-Object { [int]$_.id -eq 2 })[0]
    Assert-True (([string]$dep2.title).IndexOf('角色流程') -ge 0) 'S1: dependents.title 取路由任务标题（task.json 同源）' ([string]$dep2.title)

    $ins = @($d.instructions)
    Assert-True ($ins.Count -eq 5 -and $ins[0].IndexOf('entry context') -ge 0 -and $ins[3].IndexOf('out of scope') -ge 0) 'S1: 既有 4 条 instructions 原文与位置不动（追加式扩容）' (($ins | ConvertTo-Json -Compress))
    Assert-True ($ins[4].IndexOf('摘录已内联') -ge 0 -and $ins[4].IndexOf('完整文件在') -ge 0 -and $ins[4].IndexOf('overview.md') -ge 0) 'S1: 第 5 条 overview 指引（内联+完整路径溯源兜底）' $ins[4]

    # #2 side: sample tech-direction doc written per the NEW template (QA fixture)
    $hitText = Read-Utf8 $FixHit
    $blocks = @(Get-MermaidBlocks $hitText)
    Assert-True ($blocks.Count -eq 1) 'S1: 命中夹具恰一张 Mermaid 时序图（一张为限）' ("count=" + $blocks.Count)
    $techSec = [regex]::Match($hitText, '(?ms)^## 技术方案\r?$.*?(?=^## )')
    Assert-True ($techSec.Success -and $techSec.Value.IndexOf('关键交互时序') -ge 0 -and $techSec.Value.IndexOf('```mermaid') -ge 0) 'S1: 时序条目+图内联主文档「技术方案」下（DEV 读主文档直接看到调用顺序）' ''
    if ($blocks.Count -eq 1) {
        $body = $blocks[0].Groups[2].Value
        $names = @()
        foreach ($m in [regex]::Matches($body, '(?m)^[ \t]*participant[ \t]+\w+[ \t]+as[ \t]+(.+?)[ \t]*\r?$')) { $names += $m.Groups[1].Value }
        $fourOk = ($names -contains 'PM' -and $names -contains 'Engine' -and $names -contains 'CTO' -and $names -contains 'openspec CLI')
        Assert-True $fourOk 'S1: 四方 PM/Engine/CTO/openspec CLI（≥3 方触发条件命中）' ($names -join ',')
        $pr = Invoke-MermaidParse $body 'hit'
        if ($pr.skipped) { Record-Skip 'S1: 命中夹具 mermaid.parse 真实解析（D8 语法锚）' ([string]$pr.reason) }
        else { Assert-True ($pr.ok -eq $true -and $pr.diagramType -eq 'sequence') 'S1: 命中夹具 mermaid.parse 真实解析 diagramType=sequence（D8 语法锚）' ([string]$pr.error) }
    }
    $hitBodyLines = Get-BodyLineCount $hitText
    Assert-True ($hitBodyLines -le 60) 'S1: 命中夹具主体（除图）行数代理 ≤ 60（1 页纸纪律机械代理，口径见报告）' ("实际 {0} 行" -f $hitBodyLines)

    $tmplText = Read-Utf8 $Template
    $guideText = Read-Utf8 $Guide
    $entryLine = '- **关键交互时序**：（可选，仅在触发条件命中时保留；未命中删除此条）'
    Assert-True ((Normalize-Lf $tmplText).IndexOf($entryLine) -ge 0 -and (Normalize-Lf $guideText).IndexOf($entryLine) -ge 0) 'S1: 模板与 guide 内联展示同享可选条目行（单源纪律）' ''

    # =========================================================================
    # S2 — 判据 2：非执行者零感知（show 真实差分 + QA 包形状 + 归档零写入）
    # =========================================================================
    Write-Output '--- S2: 非执行者零感知（判据 2）---'

    $hashReads = Get-TreeHash $ArcDir
    Assert-True ($hashReads -eq $hash0) 'S2: start/handoff 后归档树 hash 不变（R9 摘录传输态，零落盘）' ''

    # show differential: current engine vs PRE-#1 engine (41edecd~1), same fixture.
    $prePath = Join-Path $Work 'pre-change-rdd-flow.ps1'
    Invoke-GitToFile 'show 41edecd~1:rdd-engine/scripts/rdd-flow.ps1' $prePath
    $preBytes = [System.IO.File]::ReadAllBytes($prePath)
    Assert-True ($preBytes.Length -gt 3 -and $preBytes[0] -eq 0xEF -and $preBytes[1] -eq 0xBB -and $preBytes[2] -eq 0xBF) 'S2: 改前引擎 blob BOM 完整（cmd 原始字节导出）' ('len=' + $preBytes.Length)
    $showNew = Invoke-Flow @('-Command', 'show', '-Archive', $ArcDir)
    $showOld = Invoke-Flow @('-Command', 'show', '-Archive', $ArcDir) $prePath
    Assert-True ($showNew.exit -eq 0 -and $showOld.exit -eq 0) 'S2: show 新旧引擎均 exit 0' ("new=$($showNew.exit) old=$($showOld.exit)")
    Assert-True ((Normalize-Lf $showNew.raw) -eq (Normalize-Lf $showOld.raw)) 'S2: show 输出改前/改后逐字一致（审视者/编排者路径零感知，真实差分）' ("lenNew=$($showNew.raw.Length) lenOld=$($showOld.raw.Length)")

    # claim shares the two fields with handoff (cross-command same-source)
    $rc = Invoke-Flow @('-Command', 'claim', '-Role', 'CTO', '-TaskId', '1', '-Archive', $ArcDir)
    $ct = $rc.json.data.task
    $cRs = @(@($ct.confirmedPoints) | ForEach-Object { [string]$_.id })
    $claimSame = ($rc.json.data.claimed -eq $true -and $cRs.Count -eq $gotRs.Count -and @($ct.dependents).Count -eq $deps.Count)
    Assert-True $claimSame 'S2: claim task 条目与 handoff 同享 confirmedPoints/dependents（跨命令同源）' ("claimed=" + $rc.json.data.claimed)

    # real routing hop: task 2 CTO(DESIGN) -> QA(VERIFY), then the QA packet
    $rr = Invoke-Flow @('-Command', 'set-route', '-TaskId', '2', '-To', 'QA', '-Phase', 'VERIFY', '-Archive', $ArcDir)
    Assert-True ($rr.exit -eq 0 -and $rr.json.success -eq $true -and $rr.json.data.phase -eq 'VERIFY') 'S2: set-route task 2 CTO→QA（VERIFY）真实路由成功' $rr.raw
    $rq = Invoke-Flow @('-Command', 'handoff', '-Role', 'QA', '-TaskId', '2', '-Archive', $ArcDir)
    $qt = @($rq.json.data.tasks)[0]
    Assert-True ($rq.exit -eq 0 -and $null -eq $qt.design) 'S2: QA 包 tasks[0].design=null（独立性禁读 design/）' ("exit=" + $rq.exit)
    Assert-True ($rq.json.data.PSObject.Properties.Name -contains 'overview') 'S2: QA 包 overview 块在场（需求侧上下文，不违反独立性）' ''
    $qins = @($rq.json.data.instructions)
    Assert-True ($qins.Count -eq 6 -and $qins[5].IndexOf('禁止读取 design/') -ge 0 -and $qins[5].IndexOf('需求侧') -ge 0) 'S2: QA instructions 6 条，第 6 条=禁读 design/ + overview 属需求侧' (($qins | ConvertTo-Json -Compress))

    # requirements (incl. overview.md) byte-immutable across the WHOLE chain
    $reqHashNow = Get-TreeHash $ReqDir
    Assert-True ($reqHashNow -eq $reqHash0) 'S2: requirements/*（含 overview.md）全链逐字不变（AUDITOR/EVAL/PLANNER 全量路径零感知）' ''

    # no-overview archive: field-level gate on the same live chain
    $PlainDir = Join-Path $Work '.rdd/changes/archive/itd-plain'
    $PlainReq = Join-Path $PlainDir 'requirements'
    New-Item -ItemType Directory -Path $PlainReq -Force | Out-Null
    foreach ($f in @('openspec-sync-engine.md', 'openspec-sync-role-flow.md')) {
        Copy-Item -LiteralPath (Join-Path $FixtureReq $f) -Destination (Join-Path $PlainReq $f)
    }
    Write-Utf8NoBom (Join-Path $PlainDir 'tasks-init.json') @'
[
  { "title": "无 overview 归档的 CTO 任务", "requirement": "requirements/openspec-sync-engine.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "itd-plain #1" }
]
'@
    $rpi = Invoke-Flow @('-Command', 'init', '-Archive', $PlainDir, '-TasksFile', (Join-Path $PlainDir 'tasks-init.json'))
    Assert-True ($rpi.json.success -eq $true) 'S2: 无 overview 副本 init 成功' $rpi.raw
    $rp = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $PlainDir)
    Assert-True ($rp.exit -eq 0 -and $rp.json.data.PSObject.Properties.Name -notcontains 'overview') 'S2: 无 overview 归档 handoff 零注入（overview 键缺失，字段级门控）' ("exit=" + $rp.exit)
    $pt = @($rp.json.data.tasks)[0]
    Assert-True ($pt.PSObject.Properties.Name -notcontains 'confirmedPoints' -and $pt.PSObject.Properties.Name -notcontains 'dependents' -and @($rp.json.data.instructions).Count -eq 4) 'S2: 无 overview 归档 task 条目零注入 + instructions 4 条原文' ''

    # commit change-set anchor: #1 commit touched exactly the 5 declared files
    $diffFile = Join-Path $Work 'commit-files.txt'
    Invoke-GitToFile 'diff --name-only 41edecd~1 41edecd' $diffFile
    $commitFiles = @((Normalize-Lf (Read-Utf8 $diffFile)) -split "`n" | Where-Object { $_.Trim() })
    Assert-True ($commitFiles.Count -eq 5 -and $commitFiles -contains 'rdd-engine/scripts/rdd-flow.ps1') 'S2: #1 提交变更集恰 5 文件（外科拆分，41edecd）' ($commitFiles -join ',')
    $forbidden = @($commitFiles | Where-Object { $_ -match 'delivery-bridge\.ps1$|SKILL\.md$|overview-template\.md$' })
    Assert-True ($forbidden.Count -eq 0) 'S2: 提交零触碰 delivery-bridge/角色 SKILL/overview-template（AC-9 零改动清单）' ($forbidden -join ',')

    # =========================================================================
    # S3 — 判据 3：不命中触发条件零负担（模板减法 == HEAD + 两方夹具 + 真实实例）
    # =========================================================================
    Write-Output '--- S3: 不命中触发条件零负担（判据 3）---'

    $headTmplPath = Join-Path $Work 'head-design-template.md'
    Invoke-GitToFile 'show HEAD:rdd-cto/design-template.md' $headTmplPath
    $stripped = (Remove-TemplateSeqEntry $tmplText).TrimEnd("`n")
    $headTmpl = (Normalize-Lf (Read-Utf8 $headTmplPath)).TrimEnd("`n")
    Assert-True ($stripped -eq $headTmpl) 'S3: 模板减去可选条目 == HEAD 模板逐字一致（不命中文档形状零新增负担）' ("lenStripped=$($stripped.Length) lenHead=$($headTmpl.Length)")

    $missText = Read-Utf8 $FixMiss
    $missEntry = [regex]::Match($missText, '(?m)^- \*\*关键交互时序\*\*')
    Assert-True ((-not $missEntry.Success) -and @(Get-MermaidBlocks $missText).Count -eq 0) 'S3: 不命中夹具零时序条目零图（两方同步调用、单模块）' ''
    $missBodyLines = Get-BodyLineCount $missText
    Assert-True ($missBodyLines -le 60) 'S3: 不命中夹具主体行数代理 ≤ 60（页数与现状一致）' ("实际 {0} 行" -f $missBodyLines)
    $headsHit = @([regex]::Matches($hitText, '(?m)^## .+$') | ForEach-Object { $_.Value.Trim() })
    $headsMiss = @([regex]::Matches($missText, '(?m)^## .+$') | ForEach-Object { $_.Value.Trim() })
    $sameSkeleton = ($headsHit.Count -eq $headsMiss.Count)
    if ($sameSkeleton) { for ($i = 0; $i -lt $headsHit.Count; $i++) { if ($headsHit[$i] -ne $headsMiss[$i]) { $sameSkeleton = $false } } }
    Assert-True $sameSkeleton 'S3: 命中/不命中夹具章节骨架一致（同一模板，仅可选条目差异）' (($headsHit -join '|') + ' vs ' + ($headsMiss -join '|'))

    # live non-hit instance: THIS archive's real #1 design doc (single-script
    # synchronous dataflow -> trigger not hit -> entry omitted by the real CTO)
    $liveText = Read-Utf8 $LiveDesign
    $liveEntry = [regex]::Match($liveText, '(?m)^- \*\*关键交互时序\*\*')
    Assert-True ((-not $liveEntry.Success) -and @(Get-MermaidBlocks $liveText).Count -eq 0) 'S3: 本归档 #1 真实设计文档不命中无时序条目（单脚本同步数据流，真实实例）' ''
    Assert-True ((Normalize-Lf $guideText).IndexOf('主体文档，1 页纸以内（时序图不计入页数）。') -ge 0) 'S3: guide 一页纸豁免行在场（时序图不计入页数）' ''
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================================
# summary + exit
# ============================================================================
$failCount = @($Results | Where-Object { -not $_.ok }).Count
$passCount = @($Results | Where-Object { $_.ok }).Count
$skipCount = @($Skips).Count
Write-Output '=== SUMMARY ==='
Write-Output ("total={0} passed={1} failed={2} skipped={3}" -f ($passCount + $failCount), $passCount, $failCount, $skipCount)
if ($failCount -gt 0) { exit 1 }
exit 0
