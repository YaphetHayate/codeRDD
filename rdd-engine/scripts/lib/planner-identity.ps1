# lib/planner-identity.ps1 — 规划者上下文识别（dsh 侧栏折叠中心 = 规划者会话）
#
# 单一实现，start-role.ps1 dot-source（#1 会话归组两层折叠与 #2 直交登记闭环
# 共用同一判据——Single Source of Truth）。**只读、零写入、fail-soft**：任何读取
# 异常都按「该信号缺失」处理，绝不抛出、绝不阻断交接（显示层状态）。
#
# 入参：-RepoRoot <仓库根> [-SessionId <dsh 会话 id>]（缺省 $env:DSH_SESSION_ID）
#       [-All]（全候选形态）
#
# 扫描面：.rdd/goal-trees/*/（目录修改时间降序），**先活跃过滤再判信号**：
#   manifest.json 的 state = concluded → 整个 run 排除、不作候选（已结案的 run
#   不再是任何派发的归属目标）；manifest 缺失 / 不可读 → state = 'unknown'，
#   保留为候选并在全候选形态中明示（绝不静默丢弃）。
#
# 三信号（同一 run 内按序取首个命中）：
#   ① state/planner.json 的 dsh_session_id 匹配              → signal = planner-binding
#      （与 bridge claim 守卫同判据；dsh 外为 null → 不命中）
#   ② sessions.json 花名册存在 session_id 匹配且 role=PLANNER → signal = roster
#   ③ planner-lease.json 的 holder = "dsh-<sid>"            → signal = lease
#      身份与活性分离：**不看 stale**（租约过期不改写「谁是规划者」）
#
# 两形态契约：
#   单返回形态（默认）：首个命中的活跃 run 即返回
#     @{ isPlanner; runId; runDir; signal; sessionId }
#     （runId 为首命中 run、不保证唯一；父判定只消费 isPlanner——父恒为当前
#      会话，命中哪个 run 都不改变归组结果，歧义对归组零影响）
#   -All 全候选形态：扫完全部活跃 run，返回
#     @{ isPlanner; sessionId; runs = @(@{ runId; runDir; signal; state }, …) }
#     （runs[] 按 mtime 降序、含 manifest state；isPlanner = runs.Count -gt 0）
#
# 无 run 目录 / 无会话 id → isPlanner=$false（-All 时 runs=@()）。
# 全部命中 run 皆 concluded → 视同非规划者（需求边界「规划者缺席按非规划者处理」
# 的 run 维度）。
#
# 文件为 UTF-8 **BOM**（中文注释与既有 lib 一致，改动后须自检首 3 字节）。

function Get-PlannerRunsRoot {
    param([string]$RepoRoot)
    return (Join-Path (Join-Path $RepoRoot ".rdd") "goal-trees")
}

function Read-PlannerRunManifestState {
    # manifest state under the 'concluded kills the candidate' contract: a
    # missing or unreadable manifest is 'unknown' (still a candidate), never an
    # error — the consumer decides what to do with the ambiguity.
    param([string]$RunDir)
    $p = Join-Path $RunDir "manifest.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return "unknown" }
    try {
        $m = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $s = [string]$m.state
        if ([string]::IsNullOrWhiteSpace($s)) { return "unknown" }
        return $s
    }
    catch { return "unknown" }
}

function Test-PlannerBindingSignal {
    # signal ①: the run's bound planner session (state/planner.json), same
    # criterion as the bridge claim guard.
    param([string]$RunDir, [string]$SessionId)
    $p = Join-Path (Join-Path $RunDir "state") "planner.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    try {
        $rec = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        return ([string]$rec.dsh_session_id -eq $SessionId)
    }
    catch { return $false }
}

function Test-PlannerRosterSignal {
    # signal ②: the run roster carries a role=PLANNER row for this session.
    param([string]$RunDir, [string]$SessionId)
    $p = Join-Path $RunDir "sessions.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    try {
        $roster = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($row in @($roster.sessions)) {
            if ($null -eq $row) { continue }
            if ([string]$row.session_id -eq $SessionId -and [string]$row.role -eq "PLANNER") { return $true }
        }
    }
    catch { }
    return $false
}

function Test-PlannerLeaseSignal {
    # signal ③: the lease holder is this session ("dsh-<sid>"). Identity vs
    # liveness separation — staleness says nothing about WHO the planner is.
    param([string]$RunDir, [string]$SessionId)
    $p = Join-Path $RunDir "planner-lease.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
    try {
        $lease = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        return ([string]$lease.holder -eq "dsh-$SessionId")
    }
    catch { return $false }
}

function Get-PlannerRunSignal {
    # First matching signal for this run ("" when the session is not its
    # planner). Never throws.
    param([string]$RunDir, [string]$SessionId)
    if (Test-PlannerBindingSignal -RunDir $RunDir -SessionId $SessionId) { return "planner-binding" }
    if (Test-PlannerRosterSignal -RunDir $RunDir -SessionId $SessionId) { return "roster" }
    if (Test-PlannerLeaseSignal -RunDir $RunDir -SessionId $SessionId) { return "lease" }
    return ""
}

function Get-PlannerContext {
    # The one planner-context resolver. Single-return form (default) and the
    # -All candidate-list form; both filter concluded runs FIRST (activity
    # before identity) and never throw.
    param([string]$RepoRoot, [string]$SessionId = "", [switch]$All)
    if ([string]::IsNullOrWhiteSpace($SessionId)) { $SessionId = [string]$env:DSH_SESSION_ID }
    if ([string]::IsNullOrWhiteSpace($SessionId)) {
        if ($All) { return @{ isPlanner = $false; sessionId = ""; runs = @() } }
        return @{ isPlanner = $false; runId = ""; runDir = ""; signal = ""; sessionId = "" }
    }
    $candidates = @()
    try {
        $runsRoot = Get-PlannerRunsRoot -RepoRoot $RepoRoot
        if (Test-Path -LiteralPath $runsRoot -PathType Container) {
            $candidates = @(Get-ChildItem -LiteralPath $runsRoot -Directory | Sort-Object -Property LastWriteTime -Descending)
        }
    }
    catch { $candidates = @() }
    $hits = @()
    foreach ($dir in $candidates) {
        $state = Read-PlannerRunManifestState -RunDir $dir.FullName
        if ($state -eq "concluded") { continue }
        $signal = Get-PlannerRunSignal -RunDir $dir.FullName -SessionId $SessionId
        if ([string]::IsNullOrWhiteSpace($signal)) { continue }
        $hits += @{ runId = $dir.Name; runDir = $dir.FullName; signal = $signal; state = $state }
        if (-not $All) { break }
    }
    if ($All) { return @{ isPlanner = ($hits.Count -gt 0); sessionId = $SessionId; runs = $hits } }
    if ($hits.Count -eq 0) { return @{ isPlanner = $false; runId = ""; runDir = ""; signal = ""; sessionId = $SessionId } }
    return @{
        isPlanner = $true
        runId     = [string]$hits[0].runId
        runDir    = [string]$hits[0].runDir
        signal    = [string]$hits[0].signal
        sessionId = $SessionId
    }
}
