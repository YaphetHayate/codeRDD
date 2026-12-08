# next — same-phase parallel groups (upstream handoff awareness) acceptance tests
# archive 2026-12-07-dsh-session-grouping-and-parallel-handoff (requirement #2)
#
# What this locks (requirement R11-R16 / acceptance 1-7):
#   PG1 grouping   : DESIGN owners CTO+UX+QA -> one group, whitelist order, tasks bucketed
#                    by (phase, owner set) with task ids only (no title repetition)
#   PG2 sorting    : roles[] ordered by phase (earliest phase -> whitelist order -> name);
#                    groups ordered by (phase order, min task id); phases[] deduped/ordered
#   PG3 zero       : single-owner DESIGN / IMPL produce NO group, NO markdown marker
#   PG4 longTask   : triggered signal and the parallel alternative are shown side by side
#   PG5 null phase : active multi-owner row without phase -> excluded + actionable warning
#   PG6 exclusions : completed / deprecated / unknown-member rows never enter a group
#   PG7 contract   : existing next JSON fields unchanged (parallel info is additive only)
#   PG8 docs       : transition-guide / handoff-guide / phase-model carry the new read face
#
# Fixtures are written as task.json directly: the read face (next) is what is under test,
# and direct writes let the fixtures express rows init would legitimately reject
# (unknown member, phase-less multi-owner row).
#
# Usage: powershell -NoProfile -File test-next-parallel-groups.ps1   (exit 0 = all green)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# Factory self-check: PS 5.1 decodes BOM-less UTF-8 as ANSI, silently mangling the CJK
# literals every assertion below depends on. (write/edit tooling drops the BOM.)
$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
if ($selfBytes.Length -lt 3 -or $selfBytes[0] -ne 0xEF -or $selfBytes[1] -ne 0xBB -or $selfBytes[2] -ne 0xBF) {
    [Console]::Error.WriteLine('HARNESS ERROR: 脚本必须带 UTF-8 BOM（PS 5.1 ANSI 解码守卫）。')
    exit 2
}
$marker = '可同时开始'
$sentinel = [string]::Concat([char]0x53EF, [char]0x540C, [char]0x65F6, [char]0x5F00, [char]0x59CB)
if ($marker -ne $sentinel) {
    [Console]::Error.WriteLine('HARNESS ERROR: 中文字面量被 ANSI 误解码（文件编码异常），断言不可信。')
    exit 2
}

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$FlowPs1 = Join-Path $EngineDir 'rdd-flow.ps1'
if (-not (Test-Path -LiteralPath $FlowPs1)) {
    [Console]::Error.WriteLine("HARNESS ERROR: rdd-flow.ps1 不存在（$FlowPs1）。")
    exit 2
}
$Work = Join-Path $env:TEMP ('next-parallel-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True {
    param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

# Child stdout/stderr are raw UTF-8 bytes; redirect to files and read back as UTF-8 so the
# assertions survive any parent console codepage.
function Invoke-Flow {
    param([string[]]$ArgList)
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
    finally {
        $ErrorActionPreference = $prevEap
    }
    $out = ''
    $err = ''
    if (Test-Path -LiteralPath $outFile) { $out = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8) }
    if (Test-Path -LiteralPath $errFile) { $err = [System.IO.File]::ReadAllText($errFile, [System.Text.Encoding]::UTF8) }
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $json = $null
    try { $json = ($out | ConvertFrom-Json) } catch { }
    return @{ json = $json; exit = $code; raw = $out; err = $err }
}

function Write-Utf8NoBom {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

# Write a fixture archive: requirements/r.md + task.json (tasks JSON array text).
function New-Fixture {
    param([string]$Name, [string]$TasksJson)
    $rel = ".rdd/changes/archive/$Name"
    $dir = Join-Path $Work $rel
    New-Item -ItemType Directory -Path (Join-Path $dir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $dir 'requirements/r.md') ("# 并行组夹具{0}`n`n- **描述**：next 同阶段并行组回归夹具（{0}）`n" -f $Name)
    $taskJson = '{ "version": 1, "archive": "' + $Name + '", "tasks": ' + $TasksJson + ' }'
    Write-Utf8NoBom (Join-Path $dir 'task.json') $taskJson
    return $rel
}

function Get-RoleBlock {
    param($Data, [string]$RoleName)
    foreach ($r in @($Data.roles)) { if ($r.role -eq $RoleName) { return $r } }
    return $null
}

function Get-Group {
    param($Data, [string]$Phase, [string]$RolesJoined)
    foreach ($g in @($Data.parallelGroups)) {
        if ([string]$g.phase -ne $Phase) { continue }
        if ((@($g.roles) -join ',') -eq $RolesJoined) { return $g }
    }
    return $null
}

function Get-MarkdownGroupLine {
    param([string]$Markdown, [string]$Phase, [string]$RolesJoined)
    $needle = '- 阶段 ' + $Phase + '，可同时开始：' + $RolesJoined
    foreach ($line in @($Markdown -split "\r?\n")) {
        if ($line.StartsWith($needle)) { return $line }
    }
    return $null
}

New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location $Work
try {
    git init -q 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'git init failed in throwaway repo' }

    # ---------------------------------------------------------------------
    # fixtures
    # ---------------------------------------------------------------------
    # fx-multi: two tasks share (DESIGN, CTO+UX+QA) -> one bucket; a different owner set
    # under the same phase -> its own group; singles / terminal / unknown / phase-less
    # rows are excluded; QA spans DESIGN + VERIFY.
    $multiRel = New-Fixture 'np-multi' @'
[
  { "id": 1, "title": "三角色并行需求", "requirement": "requirements/r.md", "currentOwners": ["CTO", "UX", "QA"], "phase": "DESIGN", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 2, "title": "同组第二条", "requirement": "requirements/r.md", "currentOwners": ["QA", "CTO", "UX"], "phase": "DESIGN", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 3, "title": "二人并行需求", "requirement": "requirements/r.md", "currentOwners": ["UX", "CTO"], "phase": "DESIGN", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 4, "title": "单角色需求", "requirement": "requirements/r.md", "currentOwners": ["CTO"], "phase": "DESIGN", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 5, "title": "已完成并行", "requirement": "requirements/r.md", "currentOwners": ["CTO", "UX"], "phase": "DESIGN", "lifecycle": "completed", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 6, "title": "废弃并行", "requirement": "requirements/r.md", "currentOwners": ["CTO", "UX"], "phase": "DESIGN", "lifecycle": "deprecated", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 7, "title": "未知成员并行", "requirement": "requirements/r.md", "currentOwners": ["CTO", "XX"], "phase": "DESIGN", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 8, "title": "IMPL 单角色", "requirement": "requirements/r.md", "currentOwners": ["DEV"], "phase": "IMPL", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 9, "title": "无阶段并行", "requirement": "requirements/r.md", "currentOwners": ["CTO", "UX"], "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 10, "title": "验收阶段任务", "requirement": "requirements/r.md", "currentOwners": ["QA"], "phase": "VERIFY", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" }
]
'@

    # fx-one: single-role DESIGN + IMPL -> zero groups, no parallel marker anywhere
    $oneRel = New-Fixture 'np-one' @'
[
  { "id": 1, "title": "单角色设计", "requirement": "requirements/r.md", "currentOwners": ["CTO"], "phase": "DESIGN", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" },
  { "id": 2, "title": "实现阶段", "requirement": "requirements/r.md", "currentOwners": ["DEV"], "phase": "IMPL", "lifecycle": "active", "designDocs": [], "currentWorker": [], "remark": "" }
]
'@

    # =====================================================================
    # runtime faces
    # =====================================================================
    $multi = Invoke-Flow @('-Command', 'next', '-Archive', $multiRel)
    $multiMd = Invoke-Flow @('-Command', 'next', '-Archive', $multiRel, '-Format', 'markdown')
    $d = $null
    if ($multi.json) { $d = $multi.json.data }

    # =====================================================================
    # PG1 — grouping: bucket by (phase, valid owner set), whitelist order, ids only
    # =====================================================================
    $triGroup = $null
    if ($d) { $triGroup = Get-Group $d 'DESIGN' 'CTO,UX,QA' }
    $triOk = ($null -ne $triGroup) -and ((@($triGroup.taskIds) -join ',') -eq '1,2') -and (@($triGroup.tasks).Count -eq 2)
    Assert-True ([bool]($multi.exit -eq 0 -and $d -and $triOk)) `
        'PG1 同 (DESIGN, CTO+UX+QA) 的两条任务合成一个组，roles 按白名单序 CTO、UX、QA，taskIds=1,2' `
        ("exit={0} groups={1}" -f $multi.exit, ($multi.raw))

    $triBlockQa = $null
    if ($d) { $triBlockQa = Get-RoleBlock $d 'QA' }
    $namesInGroup = @()
    if ($triGroup) { $namesInGroup = @($triGroup.roles) }
    Assert-True ([bool](($namesInGroup -join ',') -eq 'CTO,UX,QA' -and $triBlockQa -and (@($triBlockQa.tasks).Count -eq 3))) `
        'PG1 组内角色顺序 = PhaseRoles[DESIGN] 白名单序；QA 角色块含 3 条任务（1、2、10）' `
        ("roles={0} qaTasks={1}" -f ($namesInGroup -join ','), $(if ($triBlockQa) { @($triBlockQa.tasks).Count } else { 'n/a' }))

    # group line in markdown: phase + marker + roles, task ids only (titles stay in blocks)
    $triLine = $null
    if ($multiMd.raw) { $triLine = Get-MarkdownGroupLine $multiMd.raw 'DESIGN' 'CTO、UX、QA' }
    $titleCount = [regex]::Matches([string]$multiMd.raw, '三角色并行需求').Count
    $lineRepeatsTitle = ($null -ne $triLine) -and $triLine.Contains('三角色并行需求')
    Assert-True ([bool]($null -ne $triLine -and $triLine.Contains('任务 #1、#2'))) `
        'PG1 markdown 组行 = `- 阶段 DESIGN，可同时开始：CTO、UX、QA —— 任务 #1、#2`（只列 id）' `
        ("line={0}" -f $triLine)
    # Long-task archives also list every active task in the PLANNER block, so the title
    # appears in PLANNER + CTO + UX + QA = 4 blocks; the group line itself repeats none.
    Assert-True ([bool](-not $lineRepeatsTitle -and $titleCount -eq 4)) `
        'PG1 并行组行不复述任务标题（标题只在 PLANNER + CTO/UX/QA 角色块内各一次，共 4 次）' `
        ("count={0} line={1}" -f $titleCount, $triLine)

    # =====================================================================
    # PG2 — sorting: groups by (phase order, min task id); roles by phase; phases[] ordered
    # =====================================================================
    $groupOrder = @()
    $groupKeys = @()
    if ($d) {
        foreach ($g in @($d.parallelGroups)) {
            $groupOrder += ((@($g.roles) -join '') + ':' + ((@($g.taskIds) | Sort-Object) -join ','))
        }
    }
    $pairGroup = $null
    if ($d) { $pairGroup = Get-Group $d 'DESIGN' 'CTO,UX' }
    $pairOk = ($null -ne $pairGroup) -and ((@($pairGroup.taskIds) -join ',') -eq '3')
    Assert-True ([bool](($groupOrder -join ' | ') -eq 'CTOUXQA:1,2 | CTOUX:3' -and $pairOk)) `
        'PG2 组按（阶段序、最小 taskId）排序：先三角色组（#1、#2）再二人组（#3）' `
        ("order={0}" -f ($groupOrder -join ' | '))

    $roleOrder = @()
    if ($d) { $roleOrder = @($d.roles | ForEach-Object { [string]$_.role }) }
    Assert-True ([bool](($roleOrder -join ',') -eq 'PLANNER,CTO,UX,QA,DEV')) `
        'PG2 roles[] 按阶段序 → 白名单序 → 角色名排序（DESIGN 的 CTO、UX、QA 在 IMPL 的 DEV 之前；PLANNER 前置）' `
        ("order={0}" -f ($roleOrder -join ','))

    $qaPhases = @()
    $ctoPhases = @()
    $devPhases = @()
    if ($d) {
        $qaBlock = Get-RoleBlock $d 'QA'
        $ctoBlock = Get-RoleBlock $d 'CTO'
        $devBlock = Get-RoleBlock $d 'DEV'
        if ($qaBlock) { $qaPhases = @($qaBlock.phases) }
        if ($ctoBlock) { $ctoPhases = @($ctoBlock.phases) }
        if ($devBlock) { $devPhases = @($devBlock.phases) }
    }
    Assert-True ([bool](($qaPhases -join ',') -eq 'DESIGN,VERIFY' -and ($ctoPhases -join ',') -eq 'DESIGN' -and ($devPhases -join ',') -eq 'IMPL')) `
        'PG2 roles[].phases 去重并按 PhaseOrder 排序（QA 跨 DESIGN+VERIFY，DEV 只 IMPL）' `
        ("qa={0} cto={1} dev={2}" -f ($qaPhases -join ','), ($ctoPhases -join ','), ($devPhases -join ','))

    # =====================================================================
    # PG3 — zero groups: single-owner DESIGN + IMPL -> no group, no marker
    # =====================================================================
    $one = Invoke-Flow @('-Command', 'next', '-Archive', $oneRel)
    $oneMd = Invoke-Flow @('-Command', 'next', '-Archive', $oneRel, '-Format', 'markdown')
    $oneGroups = @()
    if ($one.json) { $oneGroups = @($one.json.data.parallelGroups) }
    Assert-True ([bool]($one.exit -eq 0 -and $oneGroups.Count -eq 0 -and -not $oneMd.raw.Contains($marker))) `
        'PG3 单角色 DESIGN + IMPL：parallelGroups 为空、markdown 无"可同时开始"提示（验收 4/7）' `
        ("exit={0} groups={1} md={2}" -f $one.exit, $oneGroups.Count, $oneMd.raw)

    $ctoOnly = $null
    $devOnly = $null
    if ($one.json) {
        $ctoOnly = Get-RoleBlock $one.json.data 'CTO'
        $devOnly = Get-RoleBlock $one.json.data 'DEV'
    }
    Assert-True ([bool]($ctoOnly -and $devOnly -and (@($one.json.data.roles).Count -eq 3))) `
        'PG3 零并行时角色块照常输出（PLANNER + CTO + DEV，各含 phases/taskCount）' `
        ("raw={0}" -f $one.raw)

    # =====================================================================
    # PG4 — longTask: takeover hint and the parallel alternative coexist
    # =====================================================================
    $longTriggered = $false
    if ($multi.json) { $longTriggered = [bool]$multi.json.data.longTask.triggered }
    $altLine = $null
    foreach ($line in @([string]$multiMd.raw -split "\r?\n")) {
        if ($line.Contains('不接管时的替代路径')) { $altLine = $line; break }
    }
    $altOk = ($null -ne $altLine) -and $altLine.Contains($marker) -and $altLine.Contains('阶段 DESIGN') -and $altLine.Contains('规划者')
    Assert-True ([bool]($multi.exit -eq 0 -and $longTriggered -and $altOk)) `
        'PG4 longTask.triggered=true：markdown 在接管建议后并列「不接管时的替代路径——按阶段并行交接」行（验收 5）' `
        ("triggered={0} alt={1}" -f $longTriggered, $altLine)

    # =====================================================================
    # PG5 — null-phase active multi-owner row: excluded + actionable warning
    # =====================================================================
    $warnText = ''
    if ($d) { $warnText = (@($d.warnings) -join ' | ') }
    $warnOk = $warnText.Contains('Task #9') -and $warnText.Contains('has no phase') -and $warnText.Contains('set-route -TaskId 9')
    Assert-True ([bool]$warnOk) `
        'PG5 无 phase 的多 owner 活跃任务不入组，并给可操作 warning（含 Task #9 + set-route 回填提示）' `
        ("warnings={0}" -f $warnText)

    $nineInGroups = $false
    if ($d) {
        foreach ($g in @($d.parallelGroups)) { if (@($g.taskIds) -contains 9) { $nineInGroups = $true } }
    }
    $nineInBlocks = $false
    if ($d) {
        foreach ($r in @($d.roles)) { foreach ($t in @($r.tasks)) { if ([int]$t.id -eq 9) { $nineInBlocks = $true } } }
    }
    Assert-True ([bool](-not $nineInGroups -and $nineInBlocks)) `
        'PG5 无 phase 任务仍进角色块（既有口径不变），只是不进并行组' `
        ("inGroup={0} inBlocks={1}" -f $nineInGroups, $nineInBlocks)

    # =====================================================================
    # PG6 — exclusions: completed / deprecated / unknown member never in a group
    # =====================================================================
    $allGroupIds = @()
    if ($d) { foreach ($g in @($d.parallelGroups)) { $allGroupIds += @($g.taskIds) } }
    $terminalOut = @($allGroupIds | Where-Object { @(5, 6) -contains [int]$_ }).Count -eq 0
    $unknownWarned = $warnText -match 'Unknown' -and $warnText -match 'XX'
    $noXxBlock = $true
    if ($d) { $noXxBlock = ($null -eq (Get-RoleBlock $d 'XX')) }
    $noOwnersAsRole = -not $warnText.Contains("'CTO+UX'")
    Assert-True ([bool]($terminalOut -and $unknownWarned -and $noXxBlock -and $noOwnersAsRole)) `
        'PG6 completed/deprecated 不入组；未知成员逐个警告且不产角色块、不被当成"CTO+UX"单一角色名' `
        ("ids=[{0}] warnings={1}" -f ($allGroupIds -join ','), $warnText)

    $completedCount = $null
    if ($d) { $completedCount = [int]$d.completedCount }
    Assert-True ([bool]($completedCount -eq 1)) `
        'PG6 completedCount 仍只计 completed（=1），deprecated 不计入' `
        ("completedCount={0}" -f $completedCount)

    # =====================================================================
    # PG7 — additive contract: existing next JSON fields unchanged
    # =====================================================================
    $compatOk = $false
    if ($d) {
        $compatOk = $true
        foreach ($k in @('type', 'archive', 'taskTracker', 'generatedAt', 'roles', 'completedCount', 'longTask', 'warnings', 'usage', 'parallelGroups')) {
            if ($null -eq $d.PSObject.Properties[$k]) { $compatOk = $false }
        }
        foreach ($r in @($d.roles)) {
            foreach ($k in @('role', 'command', 'skill', 'taskCount', 'tasks')) {
                if ($null -eq $r.PSObject.Properties[$k]) { $compatOk = $false }
            }
            # PLANNER is the whole-archive suggestion block (no phase of its own).
            if ([string]$r.role -ne 'PLANNER' -and $null -eq $r.PSObject.Properties['phases']) { $compatOk = $false }
            foreach ($t in @($r.tasks)) {
                foreach ($k in @('id', 'title', 'requirement', 'design', 'remark', 'phase', 'currentOwners')) {
                    if ($null -eq $t.PSObject.Properties[$k]) { $compatOk = $false }
                }
            }
        }
        foreach ($k in @('triggered', 'totalTaskCount', 'activeTaskCount', 'threshold', 'reason')) {
            if ($null -eq $d.longTask.PSObject.Properties[$k]) { $compatOk = $false }
        }
    }
    Assert-True ([bool]$compatOk) `
        'PG7 next JSON 既有字段全部保留（并行信息只做加法：parallelGroups / roles[].phases / tasks[].currentOwners）' `
        ("raw={0}" -f $multi.raw)

    $markerInSingle = $false
    if ($oneMd.raw) { $markerInSingle = $oneMd.raw.Contains($marker) }
    Assert-True ([bool](-not $markerInSingle)) `
        'PG7 无并行组时不渲染任何并行相关行（既有单角色输出保持稳定）' `
        ("md={0}" -f $oneMd.raw)

    # =====================================================================
    # PG8 — docs carry the read face (single source: next output)
    # =====================================================================
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $tgPath = Join-Path $repoRoot 'rdd-engine/references/transition-guide.md'
    $hgPath = Join-Path $repoRoot 'rdd-engine/references/handoff-guide.md'
    $pmPath = Join-Path $repoRoot 'rdd-engine/references/phase-model.md'
    $tg = ''
    $hg = ''
    $pm = ''
    if (Test-Path -LiteralPath $tgPath) { $tg = [System.IO.File]::ReadAllText($tgPath, [System.Text.Encoding]::UTF8) }
    if (Test-Path -LiteralPath $hgPath) { $hg = [System.IO.File]::ReadAllText($hgPath, [System.Text.Encoding]::UTF8) }
    if (Test-Path -LiteralPath $pmPath) { $pm = [System.IO.File]::ReadAllText($pmPath, [System.Text.Encoding]::UTF8) }
    Assert-True ([bool]($tg.Contains($marker) -and $hg.Contains('parallelGroups') -and $pm.Contains('parallelGroups'))) `
        'PG8 文档读面：transition-guide 话术 / handoff-guide 与 phase-model 的 next 输出说明同步并行组（引擎安装形态存在即核对）' `
        ("tg={0} hg={1} pm={2}" -f $tg.Contains($marker), $hg.Contains('parallelGroups'), $pm.Contains('parallelGroups'))

    # ==================== summary ====================
    $failed = @($Results | Where-Object { -not $_.ok })
    Write-Output ''
    Write-Output ("total: {0}  failed: {1}" -f $Results.Count, $failed.Count)
    if ($failed.Count -gt 0) { exit 1 }
    exit 0
}
catch {
    [Console]::Error.WriteLine(('HARNESS ERROR: {0}' -f $_.Exception.Message))
    [Console]::Error.WriteLine(([string]$_.ScriptStackTrace))
    exit 2
}
finally {
    Pop-Location
    if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue }
}