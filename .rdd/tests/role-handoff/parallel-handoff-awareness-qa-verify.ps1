# =============================================================================
# QA 测试先行套件 — 上游交接并行感知（需求 R11–R16 / 验收标准 1–7）
# archive : 2026-12-07-dsh-session-grouping-and-parallel-handoff
# feature : role-handoff   cases: .rdd/tests/role-handoff/cases.json TC-265..TC-345
#
# 测试先行形态（QA 时机一：与 CTO 设计同期，DEV 尚未实现）：
#   -Mode baseline  只判定回归锚（实现前就必须为绿）；新行为用例一律 SKIP。
#                   用途 = 出厂自检：证明夹具、探针、引擎调用链本身可用，
#                   避免"红是因为脚本坏了"而不是"红是因为功能未实现"。
#   -Mode full      默认。回归锚 + 新行为用例全量判定。
#                   设计期预期为红：红 = DEV 待实现的契约；实现后应转全绿。
#
# 断言口径（来自需求，不来自设计）：
#   AC-1 Step 2 展示可流转角色时明确标出「阶段 <PHASE>，可同时开始：<roles>」
#   AC-2 Step 3 推荐含并行三选项话术（同时 / 子集 / 逐个），用户答同时交才循环启动
#   AC-3 用户只交一个角色时只启动该角色（不默认并行，R15）
#   AC-4 陈述与 task.json currentOwners + phase 一致：单角色不列他人、IMPL 不提并行
#   AC-5 longTask.triggered=true 时接管路径与并行路径并列呈报
#   AC-6 同一机制对 CTO / UX / QA 作为上游角色生效（R16）
#   AC-7 单角色路由推荐/行为不变；set-route 白名单校验不变
#
# 退出码：0 全绿 / 1 有用例失败 / 2 HARNESS ERROR（环境·夹具·编码自检失败）
# 用法   ：powershell -NoProfile -File <本文件> [-Mode baseline|full]
# =============================================================================
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# --- 出厂自检 1：UTF-8 BOM ---------------------------------------------------
# PS 5.1 会把无 BOM 的 UTF-8 文件按 ANSI（GBK）解码；本文件含大量中文字面量，
# 一旦 BOM 丢失，断言字符串会被静默误解码（tip：write/edit 工具会抹掉 BOM）。
$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
if ($selfBytes.Length -lt 3 -or $selfBytes[0] -ne 0xEF -or $selfBytes[1] -ne 0xBB -or $selfBytes[2] -ne 0xBF) {
    [Console]::Error.WriteLine('HARNESS ERROR: 脚本必须带 UTF-8 BOM（PS 5.1 ANSI 解码守卫）。')
    exit 2
}

# 并行标记词 = 需求验收标准 1 的原话，全套件唯一来源（避免散落字面量漂移）。
$script:ParallelMarker = '可同时开始'
# --- 出厂自检 2：中文字面量在运行时未被 ANSI 误解码 -------------------------
$sentinel = [string]::Concat([char]0x53EF, [char]0x540C, [char]0x65F6, [char]0x5F00, [char]0x59CB)
if ($script:ParallelMarker -ne $sentinel) {
    [Console]::Error.WriteLine('HARNESS ERROR: 中文字面量被 ANSI 误解码（文件编码异常），断言不可信。')
    exit 2
}

# 阶段白名单镜像（与 rdd-flow.ps1 phase-model 同源；测试侧独立声明以便做一致性核对）
$script:PhaseRoles = @{
    'REQ'    = @('PM')
    'DESIGN' = @('CTO', 'UX', 'QA')
    'IMPL'   = @('DEV')
    'VERIFY' = @('QA')
}

$script:Results = New-Object System.Collections.Generic.List[object]
function Add-Case {
    param(
        [string]$Id,
        [string]$Tag,          # baseline = 回归锚 / new = 新行为契约
        [bool]$Ok,
        [string]$Name,
        [string]$Detail = ''
    )
    $script:Results.Add([pscustomobject]@{ Id = $Id; Tag = $Tag; Name = $Name; Ok = $Ok; Detail = $Detail })
    $skipInBaseline = ($Mode -eq 'baseline' -and $Tag -eq 'new')
    if ($skipInBaseline) {
        Write-Output ('SKIP  {0}  {1}' -f $Id, $Name)
    }
    elseif ($Ok) {
        Write-Output ('PASS  {0}  {1}' -f $Id, $Name)
    }
    else {
        Write-Output ('FAIL  {0}  {1}   {2}' -f $Id, $Name, $Detail)
    }
}

# --- 引擎调用（子进程 raw UTF-8 → 落文件再按 UTF-8 读回，规避控制台代码页） ---
function Invoke-Flow {
    param([string[]]$ArgList)
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $script:Work "flow-out-$tag.txt"
    $errFile = Join-Path $script:Work "flow-err-$tag.txt"
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:FlowPs1) + $ArgList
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

function Read-TextFile {
    param([string]$RelPath)
    $path = Join-Path $script:RepoRoot $RelPath
    if (-not (Test-Path -LiteralPath $path)) { return '' }
    return [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
}

function Find-RepoRoot {
    $dir = $PSScriptRoot
    while ($dir) {
        if (Test-Path -LiteralPath (Join-Path $dir 'rdd-engine/scripts/rdd-flow.ps1')) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $null
}

# 夹具归档：requirements/ + tasks-init.json + init 落盘，失败即 HARNESS ERROR（不入判定）
function New-Archive {
    param([string]$Name, [string]$TasksJson)
    $rel = ".rdd/changes/archive/$Name"
    $dir = Join-Path $script:Work $rel
    New-Item -ItemType Directory -Path (Join-Path $dir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $dir 'requirements/req.md') "# 并行感知夹具需求`n`n- **描述**：QA 测试先行夹具（$Name）`n"
    Write-Utf8NoBom (Join-Path $dir 'tasks-init.json') $TasksJson
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $rel, '-TasksFile', ($rel + '/tasks-init.json'))
    if ($r.exit -ne 0 -or -not $r.json -or $r.json.success -ne $true) {
        throw ("fixture init failed: {0} (exit={1}) {2} {3}" -f $Name, $r.exit, $r.raw, $r.err)
    }
    return $dir
}

# --- 可同时开始组抽取：命中标记词的行 + 其后连续非空、非标题行 -----------------
function Get-ParallelGroups {
    param([string]$Markdown)
    $marker = $script:ParallelMarker
    $lines = @($Markdown -split "\r?\n")
    $groups = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Contains($marker)) {
            $chunk = @($lines[$i])
            $j = $i + 1
            while ($j -lt $lines.Count) {
                $line = $lines[$j]
                if ([string]::IsNullOrWhiteSpace($line)) { break }
                if ($line -match '^\s*#') { break }
                $chunk += $line
                $j++
            }
            $groups += ($chunk -join "`n")
        }
    }
    return $groups
}

function Get-RoleTokens {
    param([string]$Text)
    $hits = [regex]::Matches($Text, '(?<![A-Z])(CTO|UX|QA|DEV|PM)(?![A-Z])')
    $tokens = @()
    foreach ($m in $hits) { $tokens += $m.Value }
    return @($tokens | Sort-Object -Unique)
}

function Get-PhaseTokens {
    param([string]$Text)
    $hits = [regex]::Matches($Text, '\b(REQ|DESIGN|IMPL|VERIFY)\b')
    $tokens = @()
    foreach ($m in $hits) { $tokens += $m.Value }
    return @($tokens | Sort-Object -Unique)
}

# R12 一致性：任一「可同时开始」组必须①带唯一显式阶段 ②角色∈该阶段白名单
# ③角色是该阶段某任务的 currentOwners 成员 ④不跨阶段（如 DESIGN 组不得含 DEV）。
function Get-ParallelViolations {
    param([string]$Markdown, $Tasks)
    $violations = @()
    foreach ($group in @(Get-ParallelGroups $Markdown)) {
        $phases = @(Get-PhaseTokens $group)
        $roles = @(Get-RoleTokens $group)
        if ($phases.Count -ne 1) {
            $violations += ("组未带唯一显式阶段（phases=[{0}]）: {1}" -f ($phases -join ','), ($group -replace "`n", ' / '))
            continue
        }
        $phase = $phases[0]
        $whitelist = @($script:PhaseRoles[$phase])
        $phaseOwners = @()
        foreach ($t in @($Tasks)) {
            if ([string]$t.phase -eq $phase) {
                foreach ($o in @($t.currentOwners)) { $phaseOwners += [string]$o }
            }
        }
        $phaseOwners = @($phaseOwners | Sort-Object -Unique)
        foreach ($role in $roles) {
            if ($whitelist -notcontains $role) {
                $violations += ("角色 {0} 不属于阶段 {1} 白名单 [{2}]" -f $role, $phase, ($whitelist -join '+'))
            }
            elseif ($roles.Count -gt 1 -and $phaseOwners -notcontains $role) {
                $violations += ("角色 {0} 不在阶段 {1} 任一任务的 currentOwners 内（owners=[{2}]）" -f $role, $phase, ($phaseOwners -join '+'))
            }
        }
    }
    return $violations
}

# --- 文档区段抽取（按行匹配起止标题，取半开区间） ----------------------------
function Get-Section {
    param([string]$Text, [string]$StartRegex, [string]$EndRegex)
    $lines = @($Text -split "\r?\n")
    $start = -1
    $end = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($start -lt 0) {
            if ($lines[$i] -match $StartRegex) { $start = $i }
            continue
        }
        if ($lines[$i] -match $EndRegex) { $end = $i; break }
    }
    if ($start -lt 0) { return '' }
    if ($end -le $start) { return '' }
    return (@($lines[$start..($end - 1)]) -join "`n")
}

# =============================== 主流程 =====================================
$script:RepoRoot = Find-RepoRoot
if (-not $script:RepoRoot) {
    [Console]::Error.WriteLine('HARNESS ERROR: 未定位仓库根（rdd-engine/scripts/rdd-flow.ps1 不存在）。')
    exit 2
}
$script:FlowPs1 = Join-Path $script:RepoRoot 'rdd-engine/scripts/rdd-flow.ps1'
$script:Work = Join-Path $env:TEMP ('pha-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $script:Work -Force | Out-Null

Push-Location $script:Work
try {
    git init -q 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'git init failed in throwaway repo' }

    # ---------------------------------------------------------------------
    # fixtures
    # ---------------------------------------------------------------------
    # fx-tri : 单任务 DESIGN，owners = CTO+UX+QA（验收 1 的正向主场景）
    New-Archive 'pha-tri' @'
[
  { "title": "三头并行需求", "requirement": "requirements/req.md", "currentOwners": ["CTO", "UX", "QA"], "phase": "DESIGN", "designDocs": [] }
]
'@ | Out-Null

    # fx-single : 单角色 DESIGN（AC-4 / AC-7 回归锚）
    New-Archive 'pha-single' @'
[
  { "title": "单角色需求", "requirement": "requirements/req.md", "currentOwners": ["CTO"], "phase": "DESIGN", "designDocs": [] }
]
'@ | Out-Null

    # fx-impl : IMPL 阶段单角色 DEV（AC-4：不得提示并行）
    New-Archive 'pha-impl' @'
[
  { "title": "实现阶段需求", "requirement": "requirements/req.md", "currentOwners": ["DEV"], "phase": "IMPL", "designDocs": [] }
]
'@ | Out-Null

    # fx-cto-upstream : CTO 归档后交 UX+QA（AC-6 / R16：同一机制对上游 CTO 生效）
    New-Archive 'pha-cto-upstream' @'
[
  { "title": "CTO 上游设计需求", "requirement": "requirements/req.md", "currentOwners": ["UX", "QA"], "phase": "DESIGN", "designDocs": [] }
]
'@ | Out-Null

    # fx-longtask : 3 条子需求（longTask 触发）+ 跨阶段（DESIGN 两人 / DESIGN 单 QA / IMPL DEV）
    #               AC-5 双路径并列 + R12 跨阶段不越权
    New-Archive 'pha-longtask' @'
[
  { "title": "长程子需求一（技术）", "requirement": "requirements/req.md", "currentOwners": ["CTO", "UX"], "phase": "DESIGN", "designDocs": [] },
  { "title": "长程子需求二（测试先行）", "requirement": "requirements/req.md", "currentOwners": ["QA"], "phase": "DESIGN", "designDocs": [] },
  { "title": "长程子需求三（实现）", "requirement": "requirements/req.md", "currentOwners": ["DEV"], "phase": "IMPL", "designDocs": [] }
]
'@ | Out-Null

    # fx-setroute : set-route 白名单校验回归（AC-7，独立夹具避免污染上面的读面断言）
    New-Archive 'pha-setroute' @'
[
  { "title": "白名单回归需求", "requirement": "requirements/req.md", "currentOwners": ["CTO", "UX"], "phase": "DESIGN", "designDocs": [] }
]
'@ | Out-Null

    # =====================================================================
    # 运行时读面：next 的 JSON + markdown
    # =====================================================================
    $triJson = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-tri')
    $triMd = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-tri', '-Format', 'markdown')
    $triData = $null
    if ($triJson.json) { $triData = $triJson.json.data }

    # TC-265（P0/new，AC-1）：DESIGN 三 owner → 明确标出「阶段 DESIGN，可同时开始：CTO、UX、QA」
    $triGroup = $null
    $triGroups = @(Get-ParallelGroups $triMd.raw)
    foreach ($g in $triGroups) {
        $rolesInGroup = @(Get-RoleTokens $g)
        if (($rolesInGroup -contains 'CTO') -and ($rolesInGroup -contains 'UX') -and ($rolesInGroup -contains 'QA')) {
            $triGroup = $g
            break
        }
    }
    $triGroupOk = ($null -ne $triGroup) -and ($triGroup -match '阶段') -and ($triGroup -match 'DESIGN')
    Add-Case 'TC-265' 'new' ([bool]($triMd.exit -eq 0 -and $triGroupOk)) `
        'DESIGN 三 owner 的 next markdown 明确标出「阶段 DESIGN，可同时开始：CTO、UX、QA」' `
        ("exit={0} groups=[{1}] md={2}" -f $triMd.exit, ($triGroups -join ' || '), $triMd.raw)

    # TC-270（P0/baseline，AC-1/R12）：JSON 读面与 task.json 同源——三个角色块各含同一 task(id=1, phase=DESIGN)
    $names = @()
    if ($triData) { $names = @($triData.roles | ForEach-Object { [string]$_.role } | Sort-Object) }
    $namesOk = (($names -join ',') -eq 'CTO,QA,UX')
    $phaseSourceOk = $true
    if ($triData) {
        foreach ($block in @($triData.roles)) {
            if ([string]$block.role -eq 'PLANNER') { continue }
            foreach ($t in @($block.tasks)) {
                if ([int]$t.id -ne 1) { $phaseSourceOk = $false }
                if ([string]$t.phase -ne 'DESIGN') { $phaseSourceOk = $false }
            }
        }
    }
    else { $phaseSourceOk = $false }
    Add-Case 'TC-270' 'baseline' ([bool]($triJson.exit -eq 0 -and $namesOk -and $phaseSourceOk)) `
        'next JSON：可流转角色集 = currentOwners，且每块 task 携带 phase=DESIGN（并行陈述同源）' `
        ("exit={0} roles=[{1}] phaseSource={2} raw={3}" -f $triJson.exit, ($names -join ','), $phaseSourceOk, $triJson.raw)

    # TC-275（P0/baseline，AC-4/AC-7）：单角色 ["CTO"] 不列 UX/QA、不提并行、markdown 结构不变
    $singleMd = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-single', '-Format', 'markdown')
    $singleJson = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-single')
    $singleNames = @()
    if ($singleJson.json) { $singleNames = @($singleJson.json.data.roles | ForEach-Object { [string]$_.role }) }
    $singleOnlyCto = (($singleNames -join ',') -eq 'CTO')
    $singleNoClaim = -not $singleMd.raw.Contains($script:ParallelMarker)
    $singleBlockShown = ($singleMd.raw -match '(?m)^### CTO\s*$') -and
        ($singleMd.raw -match '- Command:') -and ($singleMd.raw -match '- Skill:') -and ($singleMd.raw -match '- Task count: 1')
    Add-Case 'TC-275' 'baseline' ([bool]($singleJson.exit -eq 0 -and $singleOnlyCto -and $singleNoClaim -and $singleBlockShown)) `
        '单角色 ["CTO"]：只列 CTO、不提并行、单角色块结构不变（AC-4 + 回归锚）' `
        ("exit={0} roles=[{1}] noClaim={2} blockShown={3} md={4}" -f $singleJson.exit, ($singleNames -join ','), $singleNoClaim, $singleBlockShown, $singleMd.raw)

    # TC-280（P0/baseline，AC-4）：IMPL ["DEV"] 不提示任何并行选项
    $implMd = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-impl', '-Format', 'markdown')
    $implJson = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-impl')
    $implNames = @()
    if ($implJson.json) { $implNames = @($implJson.json.data.roles | ForEach-Object { [string]$_.role }) }
    $implOk = ($implJson.exit -eq 0) -and (($implNames -join ',') -eq 'DEV') -and (-not $implMd.raw.Contains($script:ParallelMarker))
    Add-Case 'TC-280' 'baseline' ([bool]$implOk) `
        'IMPL 阶段 ["DEV"]：next 不提示任何并行选项（AC-4）' `
        ("exit={0} roles=[{1}] md={2}" -f $implJson.exit, ($implNames -join ','), $implMd.raw)

    # TC-285（P1/new，AC-6/R16）：CTO 作为上游归档后，next 显示 UX 与 QA 可同时开始
    $ctoUpMd = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-cto-upstream', '-Format', 'markdown')
    $ctoGroup = $null
    foreach ($g in @(Get-ParallelGroups $ctoUpMd.raw)) {
        $rs = @(Get-RoleTokens $g)
        if (($rs -contains 'UX') -and ($rs -contains 'QA')) { $ctoGroup = $g; break }
    }
    $ctoUpOk = ($null -ne $ctoGroup) -and ($ctoGroup -notmatch '(?<![A-Z])CTO(?![A-Z])') -and ($ctoGroup -match 'DESIGN')
    Add-Case 'TC-285' 'new' ([bool]($ctoUpMd.exit -eq 0 -and $ctoUpOk)) `
        'CTO 上游（UX+QA DESIGN）：next 标出二者可同时开始且不把 CTO 自身列为可开始' `
        ("exit={0} group={1} md={2}" -f $ctoUpMd.exit, $ctoGroup, $ctoUpMd.raw)

    # TC-310（P1/new，AC-5）：longTask 触发时，接管建议与并行路径在 next 中并列
    $longJson = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-longtask')
    $longMd = Invoke-Flow @('-Command', 'next', '-Archive', '.rdd/changes/archive/pha-longtask', '-Format', 'markdown')
    $longTriggered = $false
    if ($longJson.json) { $longTriggered = ([bool]$longJson.json.data.longTask.triggered -eq $true) }
    $longGroups = @(Get-ParallelGroups $longMd.raw)
    $longHasParallel = $false
    foreach ($g in $longGroups) {
        $rs = @(Get-RoleTokens $g)
        if (($rs -contains 'CTO') -and ($rs -contains 'UX')) { $longHasParallel = $true }
    }
    $longHasTakeover = ($longMd.raw -match '规划者') -and ($longMd.raw -match '接管')
    Add-Case 'TC-310' 'new' ([bool]($longJson.exit -eq 0 -and $longTriggered -and $longHasTakeover -and $longHasParallel)) `
        'longTask.triggered=true：next 同时呈报「规划者接管」与「可同时开始」两条路径（AC-5）' `
        ("exit={0} triggered={1} takeover={2} parallel={3} md={4}" -f $longJson.exit, $longTriggered, $longHasTakeover, $longHasParallel, $longMd.raw)

    # TC-325（P2/new，AC-1/R12）：跨阶段混合归档——并行组不越权（无 IMPL 并行、DESIGN 组不含 DEV）
    $tasksForConsistency = @()
    if ($longJson.json) { $tasksForConsistency = @($longJson.json.data.roles | ForEach-Object { $_.tasks } | Sort-Object -Property id -Unique) }
    $violations = @(Get-ParallelViolations $longMd.raw $tasksForConsistency)
    $implGroup = $false
    $devInGroup = $false
    foreach ($g in $longGroups) {
        $ph = @(Get-PhaseTokens $g)
        if ($ph -contains 'IMPL') { $implGroup = $true }
        if (@(Get-RoleTokens $g) -contains 'DEV') { $devInGroup = $true }
    }
    Add-Case 'TC-325' 'new' ([bool]($violations.Count -eq 0 -and -not $implGroup -and -not $devInGroup)) `
        'R12 一致性：并行组逐组同源（阶段/owners），IMPL 不产并行组、DESIGN 组不含 DEV' `
        ("violations={0} implGroup={1} devInGroup={2} md={3}" -f ($violations -join ' ; '), $implGroup, $devInGroup, $longMd.raw)

    # =====================================================================
    # 回归锚：set-route 白名单校验不变（AC-7）
    # =====================================================================
    # TC-315（P1/baseline，AC-7）：白名单/阶段切换校验不吃本次并行展示改动
    $sr1 = Invoke-Flow @('-Command', 'set-route', '-Archive', '.rdd/changes/archive/pha-setroute', '-TaskId', '1', '-To', 'DEV')
    $sr1Code = ''
    if ($sr1.json -and $sr1.json.error) { $sr1Code = [string]$sr1.json.error.code }
    $sr2 = Invoke-Flow @('-Command', 'set-route', '-Archive', '.rdd/changes/archive/pha-setroute', '-TaskId', '1', '-To', 'DEV', '-Phase', 'DESIGN')
    $sr2Code = ''
    if ($sr2.json -and $sr2.json.error) { $sr2Code = [string]$sr2.json.error.code }
    $sr3 = Invoke-Flow @('-Command', 'set-route', '-Archive', '.rdd/changes/archive/pha-setroute', '-TaskId', '1', '-To', 'CTO+UX')
    $sr3Ok = ($sr3.exit -eq 0 -and $sr3.json -and $sr3.json.success -eq $true)
    $sr4 = Invoke-Flow @('-Command', 'set-route', '-Archive', '.rdd/changes/archive/pha-setroute', '-TaskId', '1', '-To', 'PM', '-Phase', 'DESIGN')
    $sr4Code = ''
    if ($sr4.json -and $sr4.json.error) { $sr4Code = [string]$sr4.json.error.code }
    Add-Case 'TC-315' 'baseline' ([bool]($sr1.exit -ne 0 -and $sr1Code -eq 'SET_PHASE_REQUIRED' -and $sr2.exit -ne 0 -and $sr2Code -eq 'PHASE_OWNER_MISMATCH' -and $sr3Ok -and $sr4.exit -ne 0 -and $sr4Code -eq 'PHASE_OWNER_MISMATCH')) `
        'set-route 白名单校验不变：跨阶段未带 -Phase 报 SET_PHASE_REQUIRED；阶段内非法 owner 报 PHASE_OWNER_MISMATCH；合法收窄成功' `
        ("sr1={0}/{1} sr2={2}/{3} sr3={4}/{5} sr4={6}" -f $sr1.exit, $sr1Code, $sr2.exit, $sr2Code, $sr3.exit, $sr3Ok, $sr4Code)

    # TC-320（P1/baseline，AC-7）：next JSON 既有字段向后兼容（阶段/并行组只能是增量）
    $compatOk = $false
    if ($triData) {
        $requiredData = @('type', 'archive', 'taskTracker', 'generatedAt', 'roles', 'completedCount', 'longTask', 'warnings', 'usage')
        $compatOk = $true
        foreach ($k in $requiredData) { if ($null -eq $triData.PSObject.Properties[$k]) { $compatOk = $false } }
        foreach ($block in @($triData.roles)) {
            foreach ($k in @('role', 'command', 'skill', 'taskCount', 'tasks')) {
                if ($null -eq $block.PSObject.Properties[$k]) { $compatOk = $false }
            }
            foreach ($t in @($block.tasks)) {
                foreach ($k in @('id', 'title', 'requirement', 'design', 'remark', 'phase')) {
                    if ($null -eq $t.PSObject.Properties[$k]) { $compatOk = $false }
                }
            }
        }
        foreach ($k in @('triggered', 'totalTaskCount', 'activeTaskCount', 'threshold', 'reason')) {
            if ($null -eq $triData.longTask.PSObject.Properties[$k]) { $compatOk = $false }
        }
    }
    Add-Case 'TC-320' 'baseline' ([bool]$compatOk) `
        'next JSON 既有契约（type/roles/tasks/longTask/taskTracker/warnings/usage）向后兼容' `
        ("raw={0}" -f $triJson.raw)

    # =====================================================================
    # 文档面：话术与口径（AGENTS 共用协议 = R16 生效前提）
    # =====================================================================
    $tg = Read-TextFile 'rdd-engine/references/transition-guide.md'
    $step2 = Get-Section $tg '^### Step 2 —' '^### Step 3 —'
    $step3 = Get-Section $tg '^### Step 3 —' '^### Step 4 —'
    $takeover = Get-Section $tg '^### 交接类型：planner-takeover' '^### 入口 B1'

    # TC-330（P1/new，AC-1）：Step 2 要求展示阶段 + 可同时开始分组
    Add-Case 'TC-330' 'new' ([bool](($step2 -match '阶段') -and ($step2 -match [regex]::Escape($script:ParallelMarker)) -and ($step2 -match '并行|分组'))) `
        'transition-guide Step 2：要求展示「阶段 + 可同时开始」分组（AC-1 的话术载体）' `
        ("step2={0}" -f $step2)

    # TC-290（P0/new，AC-2）：Step 3 推荐含并行三选项话术（同时 / 子集 / 逐个）
    Add-Case 'TC-290' 'new' ([bool](($step3 -match '同时') -and ($step3 -match '子集') -and ($step3 -match '逐个') -and ($step3 -match '并行'))) `
        'transition-guide Step 3：推荐话术含「同时交 / 任选子集 / 逐个交」三选项（AC-2，按三关键词断言）' `
        ("step3={0}" -f $step3)

    # TC-300（P1/new，AC-3/R15）：不默认并行、用户选择后才启动
    Add-Case 'TC-300' 'new' ([bool]($step3 -match '不默认|不替用户|由你定|由你选择|由你决定')) `
        'transition-guide Step 3：明确不默认并行、由用户选择后才启动（AC-3 / R15）' `
        ("step3={0}" -f $step3)

    # TC-295（P1/baseline，AC-2）：既有并行交接注记保留（循环 -Role / 独立会话 / 共享同一 task.json 指针）
    $parallelNoteOk = ($tg -match '并行交接') -and ($tg -match '循环调用') -and ($tg -match '-Role') -and ($tg -match '共享同一 task.json 指针')
    Add-Case 'TC-295' 'baseline' ([bool]$parallelNoteOk) `
        'transition-guide 保留并行交接注记：循环 -Role、各开独立会话、共享同一 task.json 指针（AC-2 后半，回归锚）' `
        ''

    # TC-305（P1/new，AC-5）：planner-takeover 段并列「不接管 → 并行交」替代路径
    Add-Case 'TC-305' 'new' ([bool](($takeover.Length -gt 0) -and ($takeover -match '并行'))) `
        'transition-guide planner-takeover：接管建议旁并列并行交接替代路径（AC-5）' `
        ("takeover={0}" -f $takeover)

    # TC-335（P1/new，AC-4/R12）：PM 归档路由判定与产物路由口径同步并行提示
    $archiveRules = Read-TextFile 'rdd-pm/references/archive-rules.md'
    $routing = Read-TextFile 'rdd-pm/references/artifact-routing.md'
    $archiveStep5 = Get-Section $archiveRules '^### 5\. 路由判定' '^### 6\.'
    $pmRoutingOk = ($archiveStep5 -match [regex]::Escape($script:ParallelMarker)) -and ($routing -match [regex]::Escape($script:ParallelMarker))
    Add-Case 'TC-335' 'new' ([bool]$pmRoutingOk) `
        'archive-rules 第 5 步 + artifact-routing：并行形态提示口径含「可同时开始」（AC-4 / R12）' `
        ("archiveStep5={0} routing={1}" -f $archiveStep5, $routing)

    # TC-340（P1/new，AC-5）：PM SKILL 的 planner-takeover 话术给出并行替代路径
    $pmSkill = Read-TextFile 'rdd-pm/SKILL.md'
    $pmTakeover = Get-Section $pmSkill '\*\*可选分支（planner-takeover' '^## '
    Add-Case 'TC-340' 'new' ([bool](($pmTakeover.Length -gt 0) -and ($pmTakeover -match '并行'))) `
        'rdd-pm/SKILL.md planner-takeover 话术：并行交接作为「不接管」替代路径一并呈报（AC-5）' `
        ("pmTakeover={0}" -f $pmTakeover)

    # TC-345（P1/new，AC-6/R16）：CTO / UX / QA 角色卡交接段同样带并行指引
    $cardOk = @{}
    foreach ($card in @('rdd-cto/SKILL.md', 'rdd-ux/SKILL.md', 'rdd-qa/SKILL.md')) {
        $text = Read-TextFile $card
        $cardOk[$card] = ($text -match [regex]::Escape($script:ParallelMarker) -or $text -match '可并行|并行交接')
    }
    $r16Ok = $true
    foreach ($k in $cardOk.Keys) { if (-not $cardOk[$k]) { $r16Ok = $false } }
    Add-Case 'TC-345' 'new' ([bool]$r16Ok) `
        'rdd-cto / rdd-ux / rdd-qa SKILL.md 交接段带并行指引（同一机制对三者生效，R16）' `
        (($cardOk.Keys | ForEach-Object { "$_=$($cardOk[$_])" }) -join ' ')

    # TC-350（P2/new，AC-6/R16）：角色卡 / 引擎文档改动后 dsh preset 一致性（源码仓只读核对）
    # 架构约定：preset 内联角色卡与引擎段时以 node scripts/build-dsh-presets.mjs --check 退出 0 核验；
    # 装配用户域 $DSH_HOME 不在 worker 职责内（R9/R11）。
    $presetScript = Join-Path $script:RepoRoot 'scripts/build-dsh-presets.mjs'
    $presetOk = $true
    $presetEvidence = 'skip: 源码仓生成器不存在（引擎安装形态无此脚本）'
    if (Test-Path -LiteralPath $presetScript) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        Push-Location $script:RepoRoot
        try {
            $presetOut = (& node $presetScript --check 2>&1 | Out-String)
            $presetCode = $LASTEXITCODE
        }
        finally {
            Pop-Location
            $ErrorActionPreference = $prevEap
        }
        $presetOk = ($presetCode -eq 0)
        $presetEvidence = ("exit={0} out={1}" -f $presetCode, $presetOut.Trim())
    }
    Add-Case 'TC-350' 'new' ([bool]$presetOk) `
        'preset 一致性：角色卡/引擎文档改动后 node scripts/build-dsh-presets.mjs --check 退出 0（R16 部署面）' `
        $presetEvidence

    # =====================================================================
    # 汇总
    # =====================================================================
    $counted = @($script:Results | Where-Object { -not ($Mode -eq 'baseline' -and $_.Tag -eq 'new') })
    $failed = @($counted | Where-Object { -not $_.Ok })
    $skipped = @($script:Results | Where-Object { $Mode -eq 'baseline' -and $_.Tag -eq 'new' })
    Write-Output ''
    Write-Output ('total: {0}  judged: {1}  skipped: {2}  failed: {3}  (mode={4})' -f $script:Results.Count, $counted.Count, $skipped.Count, $failed.Count, $Mode)
    if ($Mode -eq 'full') {
        $newRed = @($script:Results | Where-Object { $_.Tag -eq 'new' -and -not $_.Ok })
        Write-Output ('new-behavior RED (DEV 待实现契约): {0}' -f $newRed.Count)
        foreach ($f in $newRed) { Write-Output ('  - {0} {1}' -f $f.Id, $f.Name) }
    }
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
    if (Test-Path -LiteralPath $script:Work) {
        Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue
    }
}