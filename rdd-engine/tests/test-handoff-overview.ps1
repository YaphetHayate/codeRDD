# DEV self-test suite — handoff overview distilled context
# Archive: 2026-11-26-downstream-context-enhancement (requirements/handoff-overview-context.md)
#
# Complements test-handoff-overview-qa.ps1 (the QA guard suite): this file covers
# the claim-side injection (decisions D4), the start-guide QA scope note (D5 dual
# landing), and the no-overview byte-gates on claim/start (the QA suite anchors
# the handoff side only), plus the design doc's fixture acceptance surface
# (AC-1..AC-8 spot anchors + the three edge-case fixtures).
#
# Fixture strategy per decision D5: COPY the real openspec archive (frozen
# 2026-11-26 snapshot) into a throwaway git repo, then rdd-flow init — the
# in-flight real archive is never touched.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File test-handoff-overview.ps1

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$RepoRoot  = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Work      = Join-Path $env:TEMP ('hox-dev-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

# Child stdout/stderr are raw UTF-8 bytes; redirect to files and read back as
# UTF-8 so JSON parsing never sees stderr warnings and survives any codepage.
function Invoke-Flow { param([string[]]$ArgList)
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $Work "flow-out-$tag.txt"
    $errFile = Join-Path $Work "flow-err-$tag.txt"
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $FlowPs1) + $ArgList
        & powershell @all 1> $outFile 2> $errFile
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevEap }
    $out = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8)
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $json = $null
    try { $json = ($out | ConvertFrom-Json) } catch { }
    return @{ json = $json; exit = $code; raw = $out }
}

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

# BOM guard (tip QA-4183): the engine file is UTF-8 BOM — losing it silently
# breaks every Chinese regex/literal in the file, including the overview
# section extractors this suite depends on.
$bom = [System.IO.File]::ReadAllBytes($FlowPs1)
Assert-True ($bom[0] -eq 0xEF -and $bom[1] -eq 0xBB -and $bom[2] -eq 0xBF) 'BOM: rdd-flow.ps1 首三字节 EF BB BF（中文正则前提）' ('{0:X2} {1:X2} {2:X2}' -f $bom[0], $bom[1], $bom[2])

# ============================================================================
# fixtures
# ============================================================================
New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location $Work
try {
    git init -q 2>$null | Out-Null

    # ---- hox-dev: copy of the real openspec archive (snapshot, verbatim files) ----
    $realReq = Join-Path $RepoRoot '.rdd/changes/archive/2026-11-26-openspec-one-way-sync/requirements'
    $SnapDir = Join-Path $Work '.rdd/changes/archive/hox-dev'
    New-Item -ItemType Directory -Path (Join-Path $SnapDir 'requirements') -Force | Out-Null
    foreach ($f in @('overview.md', 'openspec-sync-engine.md', 'openspec-sync-role-flow.md', 'openspec-sync-install-option.md')) {
        Copy-Item -LiteralPath (Join-Path $realReq $f) -Destination (Join-Path $SnapDir "requirements/$f")
    }
    Write-Utf8NoBom (Join-Path $SnapDir 'tasks-init.json') @'
[
  { "title": "OpenSpec 单向同步导出引擎", "requirement": "requirements/openspec-sync-engine.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "hox-dev #1" },
  { "title": "OpenSpec 同步的角色流程接入", "requirement": "requirements/openspec-sync-role-flow.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "hox-dev #2" },
  { "title": "OpenSpec 同步的安装期选项", "requirement": "requirements/openspec-sync-install-option.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "hox-dev #3" },
  { "title": "QA 独立验证探针任务", "requirement": "requirements/openspec-sync-role-flow.md", "currentOwners": ["QA"], "designDocs": [], "remark": "hox-dev #4 QA probe" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $SnapDir, '-TasksFile', (Join-Path $SnapDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 4) 'setup hox-dev: 复制真实归档副本 init 4 tasks' $r.raw

    # ---- hox-plain-dev: same copy WITHOUT overview.md (no-overview gate) ----
    $PlainDir = Join-Path $Work '.rdd/changes/archive/hox-plain-dev'
    New-Item -ItemType Directory -Path (Join-Path $PlainDir 'requirements') -Force | Out-Null
    foreach ($f in @('openspec-sync-engine.md', 'openspec-sync-role-flow.md')) {
        Copy-Item -LiteralPath (Join-Path $realReq $f) -Destination (Join-Path $PlainDir "requirements/$f")
    }
    Write-Utf8NoBom (Join-Path $PlainDir 'tasks-init.json') @'
[
  { "title": "无 overview 归档的 CTO 任务", "requirement": "requirements/openspec-sync-engine.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "plain #1" },
  { "title": "无 overview 归档的 QA 任务", "requirement": "requirements/openspec-sync-role-flow.md", "currentOwners": ["QA"], "designDocs": [], "remark": "plain #2" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $PlainDir, '-TasksFile', (Join-Path $PlainDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 2) 'setup hox-plain-dev: 无 overview 副本 init 2 tasks' $r.raw

    # ---- hox-edge: missing section + malformed claims cell + ghost dependency ----
    $EdgeDir = Join-Path $Work '.rdd/changes/archive/hox-edge'
    New-Item -ItemType Directory -Path (Join-Path $EdgeDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $EdgeDir 'requirements/overview.md') @'
# 边界夹具

## 背景

边界夹具背景：段改名 / 覆盖诉求异常 / 幽灵依赖三合一。

### 诉求清单

| # | 内容（用户确认的原意） | 类型 | 来源锚点 |
|---|----------------------|------|---------|
| R1 | 边界诉求一 | 诉求 | 锚一 |
| R2 | 边界诉求二 | 诉求 | 锚二 |

## 需求索引

| # | 文件 | 标题 | 优先级 | 覆盖诉求 |
|---|------|------|--------|---------|
| 1 | req-edge.md | 边界任务一 | 高 | R1 |
| 2 | req-ghost.md | 边界任务二 | 高 | RXX |

### 范围外（明确排除）

- 无

## 整体验收判据

| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |
|---|------------------|-----------|-----------|
| 1 | 边界兜底 | null/空数组/忽略 | #1、#2 |

## 关键约束改名了（miss 探针）

- 本段标题已改名，constraints 应为 null。
'@
    Write-Utf8NoBom (Join-Path $EdgeDir 'requirements/req-edge.md') @'
# 边界需求一

- **描述**：hox-edge #1（覆盖诉求正常）。
- **优先级**：高
'@
    Write-Utf8NoBom (Join-Path $EdgeDir 'requirements/req-ghost.md') @'
# 边界需求二

- **描述**：hox-edge #2（覆盖诉求 RXX + 幽灵依赖 #99）。
- **优先级**：高
- **依赖关系**：依赖：#99（幽灵任务备注）
'@
    Write-Utf8NoBom (Join-Path $EdgeDir 'tasks-init.json') @'
[
  { "title": "边界任务一", "requirement": "requirements/req-edge.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "edge #1" },
  { "title": "边界任务二", "requirement": "requirements/req-ghost.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "edge #2" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $EdgeDir, '-TasksFile', (Join-Path $EdgeDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 2) 'setup hox-edge: 边界夹具 init 2 tasks' $r.raw

    # =========================================================================
    # handoff acceptance surface (AC-1..AC-6 spot anchors; QA suite owns the
    # full guard set — these are the DEV-side fast lanes)
    # =========================================================================
    Write-Output '--- handoff surface ---'

    $probe = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    $d = $probe.json.data
    Assert-True ($probe.exit -eq 0) 'H1: handoff -Role CTO -TaskId 1 exit 0' ("exit=" + $probe.exit)
    Assert-True ($d.PSObject.Properties.Name -contains 'overview') 'H1: data.overview 键存在' ($probe.raw.Substring(0, 80))
    $ov = $d.overview
    $reqFields = @('path', 'background', 'index', 'constraints', 'outOfScope', 'acceptance')
    $missing = @($reqFields | Where-Object { $ov.PSObject.Properties.Name -notcontains $_ })
    Assert-True ($missing.Count -eq 0) 'H1: overview 块六字段齐备（段缺失=null 键恒在）' ($missing -join ',')
    Assert-True (([string]$ov.path).IndexOf('overview.md') -ge 0 -and ([string]$ov.path).IndexOf('hox-dev') -ge 0) 'H1: path 指向本归档 overview.md（含目录名+文件名）' ([string]$ov.path)
    Assert-True (([string]$ov.background).IndexOf('团队交付门禁要求 OpenSpec 格式') -ge 0) 'H1: background 取自 ## 背景' ([string]$ov.background)
    Assert-True (([string]$ov.outOfScope).IndexOf('双向同步') -ge 0 -and ([string]$ov.outOfScope).IndexOf('开放问题') -lt 0) 'H1: outOfScope 取自 ### 范围外且不吞并 ### 开放问题（H3 lookahead）' ([string]$ov.outOfScope)

    $t = @($d.tasks)[0]
    $expectedRs = @('R1','R3','R4','R5','R7','R8','R9','R10','R11','R12','R17','R19','R21')
    $gotIds = @(@($t.confirmedPoints) | ForEach-Object { $_.id })
    $same = ($gotIds.Count -eq $expectedRs.Count)
    if ($same) { foreach ($x in $expectedRs) { if ($gotIds -notcontains $x) { $same = $false } } }
    Assert-True $same 'H2: tasks[0].confirmedPoints 恰 13 项（索引行 #1 过滤，非全量）' ($gotIds -join ',')
    $cp0 = @($t.confirmedPoints)[0]
    Assert-True ($cp0.PSObject.Properties.Name -contains 'sourceAnchor' -and $cp0.PSObject.Properties.Name -contains 'type' -and $cp0.PSObject.Properties.Name -contains 'content') 'H2: confirmedPoints 条目四字段（id/content/type/sourceAnchor）' (($cp0 | ConvertTo-Json -Compress -Depth 4))
    Assert-True ((@($t.confirmedPoints) | Where-Object { ([string]$_.id) -eq 'R1' })[0].content.IndexOf('完整产出') -ge 0) 'H2: R1 条目 content 取诉求清单内容列' ($cp0 | ConvertTo-Json -Compress -Depth 4)

    $deps = @($t.dependents)
    $depIds = @($deps | ForEach-Object { [int]$_.id })
    Assert-True ($depIds.Count -eq 2 -and $depIds -contains 2 -and $depIds -contains 3) 'H3: tasks[0].dependents 恰含 id 2/3' ($depIds -join ',')
    $dep2 = @($deps | Where-Object { [int]$_.id -eq 2 })[0]
    $dep3 = @($deps | Where-Object { [int]$_.id -eq 3 })[0]
    Assert-True ($dep2.note.IndexOf('指针读取') -ge 0 -and $dep3.note.IndexOf('选项落到') -ge 0) 'H3: dependents note = 依赖关系字段首个括号组（调用上下文）' ("note2=$($dep2.note)")
    Assert-True ($dep2.title.IndexOf('角色流程') -ge 0 -and $dep2.PSObject.Properties.Name -contains 'title') 'H3: dependents title 取路由任务标题' ($dep2.title)

    $ins = @($d.instructions)
    Assert-True ($ins.Count -eq 5 -and $ins[0].IndexOf('entry context') -ge 0 -and $ins[3].IndexOf('out of scope') -ge 0) 'H4: 既有 4 条 instructions 原文与位置不动（追加式）' (($ins | ConvertTo-Json -Compress))
    Assert-True ($ins[4].IndexOf('摘录已内联') -ge 0 -and $ins[4].IndexOf('完整文件在') -ge 0 -and $ins[4].IndexOf('overview.md') -ge 0) 'H4: 第 5 条 overview 指引（内联+完整路径）' $ins[4]

    # QA packet: sixth instruction + design=null + overview block (判据 2)
    $rq = Invoke-Flow @('-Command', 'handoff', '-Role', 'QA', '-TaskId', '4', '-Archive', $SnapDir)
    $qaIns = @($rq.json.data.instructions)
    Assert-True ($rq.exit -eq 0 -and $qaIns.Count -eq 6) 'H5: QA 包 instructions 6 条（4 原文 + overview 指引 + QA 需求侧说明）' ($qaIns.Count)
    Assert-True ($qaIns[5].IndexOf('禁止读取 design/') -ge 0 -and $qaIns[5].IndexOf('需求侧') -ge 0) 'H5: QA 第 6 条含禁读 design/ + overview 属需求侧' $qaIns[5]
    Assert-True ($null -eq (@($rq.json.data.tasks)[0]).design -and $rq.json.data.PSObject.Properties.Name -contains 'overview') 'H5: QA 包 design=null（独立性）+ overview 块在' ($rq.raw.Substring(0, 80))

    # multi-task packet: one top-level block, per-task fields
    $rm = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-Archive', $SnapDir)
    $mt = @($rm.json.data.tasks)
    Assert-True ($mt.Count -eq 3 -and $rm.json.data.PSObject.Properties.Name -contains 'overview') 'H6: 多 task 包（无 TaskId）overview 块只出一次（顶层）' ($mt.Count)
    $got2 = @(@($mt[1].confirmedPoints) | ForEach-Object { $_.id })
    Assert-True ($got2.Count -eq 9 -and $got2 -contains 'R2' -and $got2 -contains 'R22') 'H6: task 2 confirmedPoints 各自过滤（9 项）' ($got2 -join ',')
    $got3 = @(@($mt[2].confirmedPoints) | ForEach-Object { $_.id })
    Assert-True ($got3.Count -eq 6 -and $got3 -contains 'R14' -and $got3 -notcontains 'R1') 'H6: task 3 confirmedPoints 各自过滤（6 项）' ($got3 -join ',')

    # overview block line budget (AC-6)
    $lineTotal = 0
    foreach ($f in @('background', 'index', 'constraints', 'outOfScope', 'acceptance')) {
        $v = $ov.$f
        if ($null -ne $v -and ([string]$v).Length -gt 0) { $lineTotal += @(([string]$v) -split "\r?\n").Count }
    }
    Assert-True ($lineTotal -le 60) 'H7: 夹具 overview 块内容行数 ≤ 60' ("实际 {0} 行" -f $lineTotal)

    # handoff writes nothing into the archive dir
    $beforeTree = (Get-ChildItem -LiteralPath $SnapDir -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($SnapDir.Length) + '=' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }) -join ';'
    $null = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    $afterTree = (Get-ChildItem -LiteralPath $SnapDir -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName.Substring($SnapDir.Length) + '=' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }) -join ';'
    Assert-True ($beforeTree -eq $afterTree) 'H8: handoff 不向归档目录写入任何文件（树 hash 前后一致）' ''

    # =========================================================================
    # edge cases (design doc's three fixtures)
    # =========================================================================
    Write-Output '--- edge cases ---'
    $re = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-Archive', $EdgeDir)
    $et = @($re.json.data.tasks)
    Assert-True ($re.exit -eq 0) 'E1: 边界夹具 handoff exit 0（改名段不阻塞）' ("exit=" + $re.exit)
    $eov = $re.json.data.overview
    Assert-True ($null -eq $eov.constraints) 'E1: 段改名（## 关键约束改名了）→ constraints 为 null 不报错' ([string]$eov.constraints)
    Assert-True ($null -ne $eov.background -and ([string]$eov.background).IndexOf('边界夹具背景') -ge 0) 'E1: 其余段正常提取（背景锚）' ([string]$eov.background)
    $cpE1 = @($et[0].confirmedPoints)
    Assert-True ($cpE1.Count -eq 1 -and $cpE1[0].id -eq 'R1') 'E2: 覆盖诉求正常行 → 1 项（R1）' (($cpE1 | ConvertTo-Json -Compress))
    $cpE2 = @($et[1].confirmedPoints)
    Assert-True ($cpE2.Count -eq 0) 'E2: 覆盖诉求格式异常（RXX）→ confirmedPoints 空数组' (($cpE2 | ConvertTo-Json -Compress))
    $wCount = @($re.json.data.warnings).Count
    Assert-True ($wCount -eq 1) 'E2: 每异常 task 恰 1 条 warning（RXX 行）' ($re.json.data.warnings -join ' | ')
    $depE1 = @($et[0].dependents)
    Assert-True ($depE1.Count -eq 0) 'E3: 依赖 #99（不存在 task）被忽略——task 1 无幽灵 dependent' (($depE1 | ConvertTo-Json -Compress))

    # =========================================================================
    # claim-side injection (decisions D4 — QA suite blind spot)
    # =========================================================================
    Write-Output '--- claim side (D4) ---'
    $rc = Invoke-Flow @('-Command', 'claim', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    Assert-True ($rc.exit -eq 0 -and $rc.json.success -eq $true -and $rc.json.data.claimed -eq $true) 'C1: claim -Role CTO -TaskId 1 exit 0 + claimed' ($rc.raw.Substring(0, 120))
    $ct = $rc.json.data.task
    Assert-True ($ct.PSObject.Properties.Name -contains 'confirmedPoints' -and $ct.PSObject.Properties.Name -contains 'dependents') 'C1: claim task 条目同享两字段（D4 裁定）' (($ct.PSObject.Properties.Name -join ','))
    $cIds = @(@($ct.confirmedPoints) | ForEach-Object { $_.id })
    Assert-True ($cIds.Count -eq 13 -and $cIds -contains 'R1' -and $cIds -notcontains 'R2') 'C1: claim confirmedPoints 同 handoff（13 项同源）' ($cIds -join ',')
    $cDeps = @(@($ct.dependents) | ForEach-Object { [int]$_.id })
    Assert-True ($cDeps.Count -eq 2 -and $cDeps -contains 2 -and $cDeps -contains 3) 'C1: claim dependents 同 handoff（id 2/3 同源）' ($cDeps -join ',')
    Assert-True ($rc.json.data.PSObject.Properties.Name -notcontains 'warnings') 'C1: claim 输出不带 warnings 通道（仅 handoff 呈现）' (($rc.json.data.PSObject.Properties.Name -join ','))

    # claim on the no-overview archive: zero injection (keys absent)
    $rcp = Invoke-Flow @('-Command', 'claim', '-Role', 'CTO', '-TaskId', '1', '-Archive', $PlainDir)
    Assert-True ($rcp.exit -eq 0 -and $rcp.json.data.claimed -eq $true) 'C2: 无 overview 归档 claim exit 0' ($rcp.raw.Substring(0, 120))
    $pt = $rcp.json.data.task
    Assert-True ($pt.PSObject.Properties.Name -notcontains 'confirmedPoints' -and $pt.PSObject.Properties.Name -notcontains 'dependents') 'C2: 无 overview 归档 claim task 条目零注入（两键缺失）' (($pt.PSObject.Properties.Name -join ','))

    # =========================================================================
    # start-guide surface (D5 dual landing — QA suite anchors the stock line only)
    # =========================================================================
    Write-Output '--- start side (D5) ---'
    $rs = Invoke-Flow @('-Command', 'start', '-Role', 'QA', '-TaskId', '4', '-Archive', $SnapDir)
    Assert-True ($rs.exit -eq 0) 'S1: start -Role QA exit 0' ("exit=" + $rs.exit)
    $prompt = [string]$rs.json.data.prompt
    Assert-True ($prompt.IndexOf('禁止读取 design/') -ge 0) 'S1: QA scope 行保留「禁止读取 design/」（现状锚）' ($prompt.Substring(0, [Math]::Min(160, $prompt.Length)))
    Assert-True ($prompt.IndexOf('overview 摘录属需求侧文档，不在禁读范围') -ge 0) 'S1: overview 命中时 QA scope 行加注（overview 属需求侧）' $prompt
    Assert-True ($rs.json.data.handoff.PSObject.Properties.Name -contains 'overview') 'S1: start 嵌 handoff 自动携带 overview 块' (($rs.json.data.handoff.PSObject.Properties.Name -join ','))

    $rsc = Invoke-Flow @('-Command', 'start', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    $promptCto = [string]$rsc.json.data.prompt
    Assert-True ($promptCto.IndexOf('请使用以下 handoff packet 作为入口上下文，只读取其中列出的需求/设计文档。') -ge 0) 'S2: 非 QA 角色 scope 行原样（不加注）' ($promptCto.Substring(0, [Math]::Min(160, $promptCto.Length)))

    # no-overview archive: QA start prompt keeps the stock wording byte-for-byte
    $rsp = Invoke-Flow @('-Command', 'start', '-Role', 'QA', '-TaskId', '2', '-Archive', $PlainDir)
    $promptPlain = [string]$rsp.json.data.prompt
    $stockLine = '请使用以下 handoff packet 作为入口上下文；QA 只能读取需求文档和项目代码，禁止读取 design/ 目录。'
    $lines = @($promptPlain -split "`r?`n")
    Assert-True (($lines | Where-Object { $_ -eq $stockLine }).Count -eq 1 -and $promptPlain.IndexOf('需求侧') -lt 0) 'S3: 无 overview 归档 QA scope 行逐字保持原文（无加注）' ($promptPlain.Substring(0, [Math]::Min(200, $promptPlain.Length)))
    Assert-True ($rsp.json.data.handoff.PSObject.Properties.Name -notcontains 'overview') 'S3: 无 overview 归档 start 嵌 handoff 零注入' (($rsp.json.data.handoff.PSObject.Properties.Name -join ','))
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
Write-Output '=== SUMMARY ==='
Write-Output ("total={0} passed={1} failed={2}" -f ($passCount + $failCount), $passCount, $failCount)
if ($failCount -gt 0) { exit 1 }
exit 0
