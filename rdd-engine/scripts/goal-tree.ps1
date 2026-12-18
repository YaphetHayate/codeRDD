# goal-tree.ps1 — goal-tree management plane CLI (Planner sessions only)
#
# Drives the lifecycle of a tree-shaped long-running task run:
#   start / graft / prune / settle / conclude / round-start / round-end / status / resume
#   dispatch — pull a role session for ONE pending node (generic runs: no
#              task.json archive behind the tree; bridge runs keep using
#              delivery-bridge dispatch, which owns stage/conflict gating)
#
# Layout (per the archived tree-run engine CTO design):
#   .rdd/goal-trees/<run-id>/
#   ├── manifest.json          budget / outcome / ref roots
#   ├── state/
#   │   ├── tree.json          authoritative snapshot (pre-write .bak + read-back)
#   │   ├── ledger.jsonl       append-only callback ledger (bad lines -> .corrupt)
#   │   └── round-log.jsonl    round log (start/end two-line scheme, append-only)
#   ├── .lock                  one exclusive lock per run (all write primitives)
#   └── report/
#       ├── rounds/round-NN.md per-round human-readable snapshot
#       └── final-report.md    conclusion artifact (all three outcomes)
#
# Structure-change rights (graft/prune/settle/conclude) live ONLY here.
# Worker sessions use goal-tree-leaf.ps1 (consumption plane: next/claim/report).
# Fully orthogonal to task.json routing and the explore chain — zero shared data.

[CmdletBinding()]
param(
    [ValidateSet("start", "graft", "prune", "redo", "reset", "rotate", "settle", "conclude", "round-start", "round-end", "status", "resume", "deps", "dispatch", "budget", "signoff", "direct", "recover")]
    [string]$Command = "status",

    [string]$PreviewVersion,
    [switch]$Stopped,
    [string]$DirectId,
    [string]$BriefFile,
    [ValidateSet('query','execute','prepare','develop')]
    [string]$Kind,
    [ValidateSet('done','failed','blocked','cancelled')]
    [string]$DirectOutcome,
    [switch]$Independent,
    [string]$RunId,

    # start
    [string]$Goal,
    [string]$Title,
    [ValidateRange(1, 1000)]
    [int]$MaxRounds = 5,
    [ValidateRange(1, 100)]
    [int]$NodeWidth = 4,
    [ValidateRange(1, 10000)]
    [int]$MaxNodes = 30,
    [string]$RefRoots,
    [string]$CreatedBy,
    [string]$Notes,

    # start (goal root mode — goal-tree-goal-root): root becomes the unclaimable
    # type=goal conclude anchor carrying the original requirement; without the
    # switch the start path is byte-identical (regression anchor)
    [switch]$GoalRoot,
    [string]$GoalFile,

    # graft / prune / redo / settle
    [string]$Parent,
    [string]$NodeId,
    [string]$Tasks,
    [string]$TasksFile,
    [string]$Reason,
    [string]$Note,

    # redo (inplace-redo-session-reuse): same-stage in-place redo primitive —
    # returns a reported node to claimed for ITS ORIGINAL holder, preserving the
    # dsh session binding (the bridge's rejected-delivery reclaim delivers the
    # redo pointer into that session first, then migrates here — prompt-first
    # ordering). -FailureRef is mandatory audit input: the rejection's failure
    # list reference (ledger redo entries never exist without one).
    [string]$Worker,
    [string]$FailureRef,
    [string]$Trigger,

    # graft (dependency/ref passthrough; per-task depends_on / ref win over the CLI defaults)
    [string]$DependsOn,
    [string]$Ref,

    # deps command
    [ValidateSet("add", "remove", "list")]
    [string]$DepAction = "list",
    [string]$On,

    # dispatch (planner-tree-dispatch): pull a role session for ONE pending
    # node of a NON-bridge run (module/ops subjects — no task.json). Role and
    # node are explicit params; the task is NOT a parameter — it rides the
    # node itself (graft wrote it, single source) into the worker pointer via
    # start-role -TaskBrief, binding role+task+node in the dispatched message.
    [ValidateSet("PM", "CTO", "UX", "DEV", "QA", "EVAL", "PSE", "AUDITOR")]
    [string]$Role,
    [string]$SessionLabel,
    [string]$EmployeeId,
    [switch]$DryRun,

    # dispatch (dispatch-reuse-from-node): re-deliver this node's pointer into
    # the ALIVE session bound to another node's claims sidecar. Cross-node use:
    # QA design (done) -> QA verify — the test-case author keeps its context;
    # self use: -ReuseFrom <本节点> re-prompts the node's own bound session
    # (pointer-failure re-push / post-reset re-prompt). Node-addressed on
    # purpose: the planner thinks in NodeIds (the tree's universal address),
    # the engine resolves the session id from the sidecar (claim truth) and
    # probes liveness — dead/unknown refuses, a reuse intent never silently
    # degrades to a fresh session. Absent = byte-identical legacy dispatch.
    [string]$ReuseFrom,

    # conclude / round-end
    [ValidateSet("achieved", "budget_exhausted", "space_exhausted")]
    [string]$Outcome,
    [string]$Summary,
    [string]$AnchorNodeId,
    [string]$Decision,

    # signoff (conclude-signoff): the 用户签字 valve in front of conclude —
    # prepare (print the content digest + 8-hex short code) / sign (record the
    # user's verdict verbatim against that digest) / status (show the record
    # and whether it still matches the current content). See lib/signoff.ps1
    # for what the gate does (and does not) prove.
    [ValidateSet("prepare", "sign", "status")]
    [string]$Action,
    [string]$Nonce,

    # budget (planner-budget-extend): raise-only mid-run budget extension behind
    # a hard user-approval gate. -Set* names (0 = not provided) keep start's
    # defaulted -MaxRounds/-NodeWidth/-MaxNodes byte-untouched (regression
    # anchor); -UserVerdict is the approval record itself (derive-confirm shape).
    [ValidateRange(0, 1000)]
    [int]$SetMaxRounds = 0,
    [ValidateRange(0, 100)]
    [int]$SetNodeWidth = 0,
    [ValidateRange(0, 10000)]
    [int]$SetMaxNodes = 0,
    [ValidateRange(0, 1000)]
    [int]$SetWakeMax = 0,
    # budget (wake-rotation): the node-level cross-segment total ceiling. A
    # segment burn (wake_max) rotates the handoff to a fresh same-role session
    # automatically; the TOTAL burn is the true adjudication point (four
    # routes) — rotation never crosses it. Same raise-only + -UserVerdict gate.
    [ValidateRange(0, 10000)]
    [int]$SetWakeTotalMax = 0,
    # budget (dispatch-reuse-from-node): the run-level session-reuse ceiling —
    # how many SUCCESSFUL reuse deliveries one session may receive within this
    # run (counted from dispatch-log reused_session_id rows; failed deliveries
    # never tick). The session-side twin of the node-side wake quota: re-entry
    # piles context into one conversation, so past the ceiling a fresh session
    # is the honest continuation. Same raise-only + -UserVerdict gate;
    # 0 = engine default (3).
    [ValidateRange(0, 1000)]
    [int]$SetReuseMax = 0,
    [string]$UserVerdict,

    # start (wake-model shape — goal-tree-wake-model): 'wake' builds the run in
    # the new shape discipline — sub/accept container nodes (unclaimable WBS
    # layer, planner-owned grafts) with engine-materialized role slots beneath
    # them, redo/reset lifecycle instead of rebuild-on-rollback, per-slot wake
    # quotas, and WBS-layer-only dependency edges. Default 'legacy' keeps the
    # historical behavior byte-identical (regression anchor); the layering and
    # dep gates below fire only when manifest.shape = 'wake'.
    [ValidateSet("legacy", "wake")]
    [string]$Shape = "legacy",

    # start / budget: default per-duty-segment wake quota for role slots
    # (wake-model). Graft payloads may override per node; 0 = engine default (3).
    [ValidateRange(0, 1000)]
    [int]$WakeMax = 0,

    # start / budget (wake-rotation): default cross-segment wake TOTAL per node
    # (two-tier cap, goal-tree-wake-model §4.2 v2). Segment burn → rotation;
    # total burn → adjudication. 0 = engine default (6).
    [ValidateRange(0, 10000)]
    [int]$WakeTotalMax = 0,

    # redo / reset (wake-model): switch the node onto a NEW duty segment —
    # quota accounting restarts for the segment (the per-duty budget the
    # design mandates), history stays in the ledger. Empty = keep current duty.
    [string]$Duty,

    # start (coverage gates, task-dispatch-guide R1/R4)
    [string]$DomainJson,
    [string]$DomainJsonFile,
    [int]$CoverageToleranceS,
    [string]$GateMode,

    # settle / conclude one-shot gate override (warn|enforce)
    [string]$Override,

    # 用法面（start-role-usage 同款契约）：打印命令速览后退出 0。不改变无参默认
    # （-Command 缺省仍为 status，现行行为字节不变——回归锚）。
    [switch]$Usage,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

# --- 用法面（start-role-usage）--------------------------------------------------
function Show-UsageFace {
    Write-Host @"
goal-tree.cmd — 树管理面 CLI（仅规划者会话；worker 消费面是 goal-tree-leaf.cmd）
用法: goal-tree.cmd -Command <命令> -RunId <id> [选项]     （-Usage / -Help 打印本说明）

命令速览（完整签名、参数字典与前置门见 references/planner-guide.md §二 命令面板）:
  start        -Goal <目标> [-Title <标题>] -RefRoots <引用根,…> [-GoalRoot -GoalFile <f>] [-Shape legacy|wake] [-MaxRounds/-NodeWidth/-MaxNodes -CreatedBy]
               （-Shape 缺省 legacy；桥接 promulgate 缺省 wake——同一树形状开关，两入口默认值不同）
  graft        -Parent <n> (-TasksFile <f> | -Task <文本> -Title <t>) [-DependsOn n,n]
  dispatch     -NodeId <pending节点> -Role <PM|CTO|UX|DEV|QA|EVAL|PSE|AUDITOR> [-ReuseFrom <nodeId>] [-SessionLabel -EmployeeId -DryRun]
               （-ReuseFrom <节点>：指针投进该节点边车绑定的存活会话——跨节点上下文续用/断链重推；死会话/未知活性一律拒）
  settle       -NodeId <n> -Verdict <useful|useless> [-Evidence]
  redo         -NodeId <n> -Worker <角色小写> -FailureRef <失败清单文件>   （打回原持有者原地重做）
  reset        -NodeId <n>                                              （无持有者重置回 pending：wake 模型 rollback 原语，不删节点）
  prune        -NodeId <n> [-Reason]                                        （级联剪枝）
  deps         -DepAction add|remove|list -NodeId <n> -On <m> [-UserVerdict <用户裁决原文>]
               （add/remove 走 DAG 校验 + deps-log 审计；remove 命中 promulgate 落账的裁定边
                 （state/adjudicated-deps.json：需求依赖/审查 override/合并重定向）须 -UserVerdict 硬门）
  direct       -Role <role> -Kind query|execute|prepare|develop -Independent -BriefFile <快照> [-DryRun]
               -DirectId <id> [-DirectOutcome done|blocked|failed|cancelled -Reason <结果>]
  recover      -NodeId <n> -Reason <原因> [-PreviewVersion <版本> [-Stopped]]
  round-start  （开轮）
  round-end    [-Summary <本轮结论> -Decision <下轮方向>]
  status       [-View summary|dispatches]                                  （对齐态势）
  resume       （断点续跑）
  signoff      -Action prepare|sign|status [-UserVerdict <用户原话> -Nonce <8位短码>]
               （结案签字硬门：conclude 不可由规划者独自触发——先 prepare 取短码呈用户，
                 用户给原话后 sign 落签；签字绑定签署时刻的验收/任务/阶段/节点内容，变了即失效）
  conclude     -Outcome <achieved|budget_exhausted|space_exhausted> [-Summary]   （必须有有效签字）
  budget       -SetMaxRounds/-SetNodeWidth/-SetMaxNodes <n> -UserVerdict <用户裁决原文>   （只增不减；人工审批硬门）
               -SetWakeMax/-SetWakeTotalMax/-SetReuseMax <n> -UserVerdict <用户裁决原文>   （唤醒/会话复用上限，只增不减；人工审批硬门）
  rotate       -NodeId <n> -Reason <轮换原因>   （段满轮换：切新段+新同角色会话承接；总量触顶时拒）
worker 侧: goal-tree-leaf.cmd -Command next|claim|report ...
"@ 
}

if ($Usage -or $Help) { Show-UsageFace; exit 0 }
# Resolve-RepoRoot - project-root location chain (git-optional; protocol source:
# rdd-engine/references/engine-location.md, "Project-root location chain"). Fixed order:
#   1. $env:RDD_PROJECT_ROOT          explicit override; invalid path -> fail-loud
#   2. git rev-parse --show-toplevel  most accurate: worktree / submodule / GIT_DIR
#   3. nearest .git ancestor          filesystem twin of (2) when git is missing or
#                                     refuses the repo (dubious ownership)
#   4. nearest .rdd/install.json ancestor  anchors non-git projects back onto their
#                                     coderdd-init root when run from a subdirectory
#   5. cwd                            final fallback - same rule as the dsh plugin's
#                                     findRepoRoot (one mental model across the ecosystem)
# (2)+(3) keep every existing git project byte-identical (regression anchor);
# (4)+(5) only rescue trees where git says "not a repository".
function Resolve-RepoRoot {
    # DSH runs direct receipts inside the job directory, including non-git projects.
    if ($Command -eq 'direct' -and $DirectId -match '^d[0-9a-f]{32}$' -and $RunId -match '^[\p{L}0-9_.-]+$') {
        $here = (Get-Location).ProviderPath
        $suffix = [IO.Path]::DirectorySeparatorChar + ".rdd\goal-trees\$RunId\direct\$DirectId".Replace('\',[IO.Path]::DirectorySeparatorChar)
        if ($here.EndsWith($suffix,[StringComparison]::OrdinalIgnoreCase)) {
            return [IO.Path]::GetFullPath((Join-Path $here '../../../../..'))
        }
    }
    $envRoot = [string]$env:RDD_PROJECT_ROOT
    if (-not [string]::IsNullOrWhiteSpace($envRoot)) {
        if (Test-Path -LiteralPath $envRoot -PathType Container) { return $envRoot }
        throw "RDD_PROJECT_ROOT does not exist: $envRoot"
    }
    $t = $null
    # 2>$null must stay inside try/catch: under PS5.1, redirected native stderr
    # plus $ErrorActionPreference=Stop raises NativeCommandError.
    try { $t = git rev-parse --show-toplevel 2>$null } catch { }
    if ($t) { return $t.Trim() }
    $start = (Get-Location).ProviderPath
    $dir = $start
    for (;;) {
        if (Test-Path -LiteralPath (Join-Path $dir ".git")) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    $dir = $start
    for (;;) {
        if (Test-Path -LiteralPath (Join-Path $dir ".rdd/install.json")) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $start
}
$repoRoot = Resolve-RepoRoot
. "$PSScriptRoot/lib/execution.ps1"
. "$PSScriptRoot/lib/recovery.ps1"

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:GoalTreesRoot = Join-Path $repoRoot ".rdd/goal-trees"
$script:LockStream = $null
$script:LockPath = $null
$script:ScriptDir = $PSScriptRoot

# session-reuse lib (dispatch-reuse-from-node): the liveness probe single
# source — same probe start-role/rdd-flow use. Fail-soft load: without the lib
# only the reuse feature refuses cleanly (library-unavailable branch); every
# other command is untouched. NOTE the reentry budget stays RUN-SCOPED here
# (dispatch-log derived, see Get-SessionReentryCount) — deliberately NOT this
# lib's archive-scoped anchor plane (Test-AnchorPlaneTaskScope excludes
# GoalTreeWorker dispatches, R7: the two anchor systems stay invisible).
$script:SessionReuseLibLoaded = $false
$sessionReuseLibPath = Join-Path $PSScriptRoot "lib\session-reuse.ps1"
if (Test-Path -LiteralPath $sessionReuseLibPath -PathType Leaf) {
    . $sessionReuseLibPath
    $script:SessionReuseLibLoaded = $true
}

# signoff lib (conclude-signoff): the conclusion sign-off valve shared with
# delivery-bridge — canonical content binding + record I/O. Fail-soft load: when
# the lib is absent, conclude fails CLOSED (SIGNOFF_LIB_UNAVAILABLE) instead of
# silently allowing an unsigned terminal transition; every other command is
# untouched.
$script:SignoffLibLoaded = $false
$signoffLibPath = Join-Path $PSScriptRoot "lib\signoff.ps1"
if (Test-Path -LiteralPath $signoffLibPath -PathType Leaf) {
    . $signoffLibPath
    $script:SignoffLibLoaded = $true
}

# === Engine-CLI invocation (dispatch shells out to start-role) =================
# Same discipline as delivery-bridge's Invoke-EngineCli: capture stdout + exit
# code; EAP is relaxed around the call (PS 5.1 turns native stderr lines into
# NativeCommandError records under ErrorActionPreference=Stop).

function Invoke-EngineCli {
    param([string]$Script, [string[]]$ArgList)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $output = $null
    $exitCode = 0
    try {
        $oldPermit = $env:RDD_CHILD_PERMIT
        $env:RDD_CHILD_PERMIT = "rdd-child-" + [guid]::NewGuid().ToString("N")
        $permit = [Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$env:RDD_CHILD_PERMIT)
        try { $output = & $Script @ArgList 2>$null }
        finally { $permit.Dispose(); $env:RDD_CHILD_PERMIT = $oldPermit }
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    $text = ($output | Out-String).Trim()
    return @{ exit = $exitCode; text = $text }
}

# === Generic helpers ===

function ConvertTo-PortableJson {
    param($Object, [int]$Depth = 6)
    return ($Object | ConvertTo-Json -Depth $Depth -Compress)
}

function Write-ErrorResult {
    param(
        [string]$Code,
        [string]$Message,
        [int]$ExitCode = 1
    )
    ConvertTo-PortableJson @{
        success = $false
        error   = @{ code = $Code; message = $Message }
    } -Depth 3
    exit $ExitCode
}

function Get-UtcNowIso {
    return (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
}

function Convert-PSObjectToHashtable {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $Value.PSObject.Properties) {
            $h[$p.Name] = Convert-PSObjectToHashtable $p.Value
        }
        return $h
    }
    if ($Value -is [array]) {
        $arr = @()
        foreach ($v in $Value) { $arr += ,(Convert-PSObjectToHashtable $v) }
        return $arr
    }
    return $Value
}

function Convert-ToSafeArray {
    param($Value)
    if ($null -eq $Value) { return @() }
    return @($Value)
}

# === Run directory layout ===

function Get-RunDir       { param([string]$Id); Join-Path $script:GoalTreesRoot $Id }
function Get-ManifestPath { param([string]$RunDir); Join-Path $RunDir "manifest.json" }
function Get-StateDir     { param([string]$RunDir); Join-Path $RunDir "state" }
function Get-TreePath     { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "tree.json" }
function Get-LedgerPath   { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "ledger.jsonl" }
function Get-CorruptPath  { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "ledger.jsonl.corrupt" }
function Get-RoundLogPath { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "round-log.jsonl" }
function Get-LockPath     { param([string]$RunDir); Join-Path $RunDir ".lock" }
function Get-ReportDir    { param([string]$RunDir); Join-Path $RunDir "report" }
function Get-RoundsDir    { param([string]$RunDir); Join-Path (Get-ReportDir $RunDir) "rounds" }
function Get-FinalPath    { param([string]$RunDir); Join-Path (Get-ReportDir $RunDir) "final-report.md" }

# === Coverage manifest sidecars (task-dispatch-guide: R1/R4 gates) ===

function Get-ManifestsDir     { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "manifests" }
function Get-NodeManifestPath { param([string]$RunDir, [string]$NodeId); Join-Path (Get-ManifestsDir $RunDir) "$NodeId.json" }

function Test-PropPresent {
    # works for both PSCustomObject (ConvertFrom-Json) and IDictionary (ordered manifest)
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $false }
    if ($Obj -is [System.Collections.IDictionary]) { return $Obj.Contains($Name) }
    return ($null -ne $Obj.PSObject.Properties[$Name])
}

function ConvertTo-CoverageDatetime {
    param([string]$Value)
    $v = if ($Value) { $Value.Trim() } else { '' }
    try { return [datetime]::ParseExact($v, 'yyyy-MM-dd HH:mm:ss', $null) } catch { return $null }
}

function Test-CoverageCells {
    param($Cells)
    $problems = @()
    if ($null -eq $Cells) { return @("cells is required") }
    $arr = @($Cells)
    if ($arr.Count -eq 0) { return @("cells must be a non-empty array") }
    $seen = @{}
    $i = 0
    foreach ($c in $arr) {
        if ($null -eq $c -or $c -isnot [System.Management.Automation.PSCustomObject]) { $problems += "cells[$i] must be an object"; $i++; continue }
        $cid = [string]$c.id
        if ([string]::IsNullOrWhiteSpace($cid)) { $problems += "cells[$i].id must be non-empty" }
        elseif ($seen.ContainsKey($cid)) { $problems += "duplicate cell id '$cid'" }
        else { $seen[$cid] = $true }
        $iv = $c.interval
        if ($null -eq $iv) { $problems += "cells[$i].interval is required" }
        else {
            $ivArr = @($iv)
            if ($ivArr.Count -ne 2) { $problems += "cells[$i].interval must be [start, end]" }
            else {
                $s = ConvertTo-CoverageDatetime ([string]$ivArr[0])
                $e = ConvertTo-CoverageDatetime ([string]$ivArr[1])
                if ($null -eq $s -or $null -eq $e) { $problems += "cells[$i].interval must use 'YYYY-MM-DD HH:mm:ss' (got [$($ivArr[0]), $($ivArr[1])])" }
                elseif ($e -le $s) { $problems += "cells[$i].interval end must be after start" }
            }
        }
        $i++
    }
    return $problems
}

function Read-NodeManifest {
    # returns $null when the node has no sidecar; fail-loud on a corrupt sidecar
    param([string]$RunDir, [string]$NodeId)
    $p = Get-NodeManifestPath $RunDir $NodeId
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    try {
        return ([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    }
    catch {
        Write-ErrorResult "NODE_MANIFEST_CORRUPT" "coverage manifest for node $NodeId failed to parse: $p" 3
    }
}

function Write-NodeManifest {
    param([string]$RunDir, $Sidecar)
    $dir = Get-ManifestsDir $RunDir
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $p = Get-NodeManifestPath $RunDir ([string]$Sidecar.node_id)
    [System.IO.File]::WriteAllText($p, (ConvertTo-Json $Sidecar -Depth 10), $script:Utf8NoBom)
}

function Get-ManifestPendingCells {
    # declared cell ids without a valid terminal fill (found/clean/escalated)
    param($Sidecar)
    $pending = @()
    if ($null -eq $Sidecar) { return $pending }
    $filled = $null
    if ((Test-PropPresent $Sidecar 'filled') -and $null -ne $Sidecar.filled) { $filled = $Sidecar.filled }
    foreach ($c in @($Sidecar.declared.cells)) {
        $cid = [string]$c.id
        $status = ''
        if ($null -ne $filled -and (Test-PropPresent $filled $cid) -and $null -ne $filled.$cid) { $status = [string]$filled.$cid.status }
        if (@('found', 'clean', 'escalated') -notcontains $status) { $pending += $cid }
    }
    return $pending
}

function Get-CoveredIntervals {
    # merged closed intervals (DateTime pairs) of all found/clean cells across sidecars
    param([string]$RunDir)
    $spans = @()
    $dir = Get-ManifestsDir $RunDir
    if (Test-Path -LiteralPath $dir -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File)) {
            $sc = Read-NodeManifest $RunDir $f.BaseName
            if ($null -eq $sc) { continue }
            if (-not (Test-PropPresent $sc 'declared')) { continue }
            $filled = $null
            if ((Test-PropPresent $sc 'filled') -and $null -ne $sc.filled) { $filled = $sc.filled }
            foreach ($c in @($sc.declared.cells)) {
                $cid = [string]$c.id
                $status = ''
                if ($null -ne $filled -and (Test-PropPresent $filled $cid) -and $null -ne $filled.$cid) { $status = [string]$filled.$cid.status }
                if (@('found', 'clean') -notcontains $status) { continue }
                $ivArr = @($c.interval)
                $s = ConvertTo-CoverageDatetime ([string]$ivArr[0])
                $e = ConvertTo-CoverageDatetime ([string]$ivArr[1])
                if ($null -ne $s -and $null -ne $e -and $e -gt $s) { $spans += ,@($s, $e) }
            }
        }
    }
    $merged = @()
    if ($spans.Count -gt 0) {
        $sorted = @($spans | Sort-Object { $_[0] })
        $curS = $sorted[0][0]; $curE = $sorted[0][1]
        for ($k = 1; $k -lt $sorted.Count; $k++) {
            $s2 = $sorted[$k][0]; $e2 = $sorted[$k][1]
            if ($s2 -le $curE) { if ($e2 -gt $curE) { $curE = $e2 } }
            else { $merged += ,@($curS, $curE); $curS = $s2; $curE = $e2 }
        }
        $merged += ,@($curS, $curE)
    }
    # emit each pair as ONE pipeline item; caller's @() then yields a flat array of pairs
    # (a bare `return ,$merged` gets re-nested by PS5.1 pipeline collection)
    foreach ($pair in $merged) { Write-Output -NoEnumerate $pair }
}

function Get-PrunedNodeIds {
    # node ids whose subtree was abandoned via prune; their coverage obligations are
    # discharged (R1's documented escape hatch: "fill every cell ... or prune/re-dispatch")
    param($Tree)
    return @(@($Tree.nodes) | Where-Object { $_.status -eq 'pruned' } | ForEach-Object { [string]$_.id })
}

function Get-ManifestUnfilledCells {
    # R4 audit fix (rca-212114, Issue 2): declared cells that never reached a TERMINAL
    # fill (found/clean/escalated). Each one counts as uncovered AT CELL LEVEL — another
    # sweep's fill over the same interval cannot discharge it (a declared modality that
    # silently evaporates is exactly the fake coverage R4 exists to catch). escalated
    # stays terminal (settle-legal; its interval stays R4-uncovered and healable by a
    # later sweep). Pruned sweeps are excluded: prune is the documented way out.
    param([string]$RunDir, [string[]]$PrunedNodeIds = @())
    $unfilled = @()
    $dir = Get-ManifestsDir $RunDir
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $unfilled }
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File)) {
        $nodeId = $f.BaseName
        if ($PrunedNodeIds -contains $nodeId) { continue }
        $sc = Read-NodeManifest $RunDir $nodeId
        if ($null -eq $sc) { continue }
        if (-not (Test-PropPresent $sc 'declared')) { continue }
        $filled = $null
        if ((Test-PropPresent $sc 'filled') -and $null -ne $sc.filled) { $filled = $sc.filled }
        foreach ($c in @($sc.declared.cells)) {
            $cid = [string]$c.id
            $status = ''
            if ($null -ne $filled -and (Test-PropPresent $filled $cid) -and $null -ne $filled.$cid) { $status = [string]$filled.$cid.status }
            if (@('found', 'clean', 'escalated') -notcontains $status) {
                $ivArr = @($c.interval)
                $unfilled += @{
                    node_id  = $nodeId
                    cell_id  = $cid
                    interval = @("$($ivArr[0])", "$($ivArr[1])")
                    modality = if ($c.modality) { [string]$c.modality } else { '' }
                }
            }
        }
    }
    return $unfilled
}

function Get-R4Result {
    # coverage union vs the run's declared query domain
    # + unfilled declarations (cell-level obligation, see Get-ManifestUnfilledCells)
    param($Manifest, [string]$RunDir, [int]$ToleranceSec = 0, [string[]]$PrunedNodeIds = @())
    $hasDomain = $false
    $domainIntervals = @()
    if ((Test-PropPresent $Manifest 'domain') -and $null -ne $Manifest.domain) {
        if ((Test-PropPresent $Manifest.domain 'intervals')) {
            $domainIntervals = @($Manifest.domain.intervals)
            if ($domainIntervals.Count -gt 0) { $hasDomain = $true }
        }
    }
    $sweepCount = 0
    $dir = Get-ManifestsDir $RunDir
    if (Test-Path -LiteralPath $dir -PathType Container) { $sweepCount = @(Get-ChildItem -LiteralPath $dir -Filter '*.json' -File).Count }
    $covered = @(Get-CoveredIntervals $RunDir)
    $unfilled = @(Get-ManifestUnfilledCells $RunDir $PrunedNodeIds)
    $gaps = @()
    if ($hasDomain) {
        foreach ($d in $domainIntervals) {
            $dArr = @($d)
            if ($dArr.Count -ne 2) { continue }
            $ds = ConvertTo-CoverageDatetime ([string]$dArr[0])
            $de = ConvertTo-CoverageDatetime ([string]$dArr[1])
            if ($null -eq $ds -or $null -eq $de) { continue }
            $cursor = $ds
            foreach ($c in $covered) {
                if ($c[1] -lt $cursor) { continue }
                if ($c[0] -gt $de) { break }
                if ($c[0] -gt $cursor -and (($c[0] - $cursor).TotalSeconds -gt $ToleranceSec)) { $gaps += ,@($cursor, $c[0]) }
                if ($c[1] -gt $cursor) { $cursor = $c[1] }
                if ($cursor -ge $de) { break }
            }
            if ($cursor -lt $de -and (($de - $cursor).TotalSeconds -gt $ToleranceSec)) { $gaps += ,@($cursor, $de) }
        }
    }
    return @{ has_domain = $hasDomain; sweeps = $sweepCount; covered = $covered; gaps = $gaps; unfilled = $unfilled }
}

function Resolve-GateMode {
    # one-shot -Override wins; then run-level gates.<name>; default warn (legacy fail-open)
    param($Manifest, [string]$GateName)
    if (-not [string]::IsNullOrWhiteSpace($Override)) {
        if (@('warn', 'enforce') -notcontains $Override) { Write-ErrorResult "INVALID_OVERRIDE" "-Override must be warn or enforce" 1 }
        return $Override
    }
    if ($null -ne $Manifest -and (Test-PropPresent $Manifest 'gates') -and $null -ne $Manifest.gates) {
        $g = $Manifest.gates
        $mode = $null
        if ($g -is [System.Collections.IDictionary]) { if ($g.Contains($GateName)) { $mode = $g[$GateName] } }
        elseif ($null -ne $g.PSObject.Properties[$GateName]) { $mode = $g.$GateName }
        if ($mode) { return [string]$mode }
    }
    return 'warn'
}

function ConvertTo-GapText {
    param($Gaps)
    return (@($Gaps) | ForEach-Object { "[$($_[0].ToString('yyyy-MM-dd HH:mm:ss')) .. $($_[1].ToString('yyyy-MM-dd HH:mm:ss'))]" }) -join ', '
}

function ConvertTo-UnfilledText {
    # one line per declared-but-unfilled cell: interval + modality + owner (audit trail)
    param($Unfilled)
    return @(@($Unfilled) | ForEach-Object {
        $mod = if ($_.modality) { $_.modality } else { 'unknown' }
        "[$($_.interval[0]) .. $($_.interval[1])] $mod ($($_.node_id).$($_.cell_id))"
    })
}

function Resolve-RunDir {
    param([string]$Id)
    if ([string]::IsNullOrWhiteSpace($Id)) {
        Write-ErrorResult "MISSING_RUN_ID" "-RunId is required" 1
    }
    if ($Id -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
        Write-ErrorResult "INVALID_RUN_ID" "RunId must match ^[A-Za-z0-9][A-Za-z0-9._-]*$ : $Id" 1
    }
    $dir = Get-RunDir $Id
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        Write-ErrorResult "RUN_NOT_FOUND" "Goal tree run not found: .rdd/goal-trees/$Id" 2
    }
    return $dir
}

# === Per-run exclusive lock (all write primitives) ===
# CreateNew+FileShare::None gives an OS-level mutex. Holders that crash leave a
# stale file; anything older than STALE_SEC is taken over. Waiting writers retry
# until LOCK_TIMEOUT_SEC then fail loud (caller backs off and retries).

function Enter-RunLock {
    param([string]$RunDir, [int]$TimeoutSec = 10, [int]$StaleSec = 60)

    $script:LockPath = Get-LockPath $RunDir
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $stolen = $false

    while ($true) {
        try {
            $fs = [System.IO.File]::Open($script:LockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $info = "cmd=$Command pid=$PID at=$(Get-Date -Format s)"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($info)
            $fs.Write($bytes, 0, $bytes.Length)
            $fs.Flush()
            $script:LockStream = $fs
            return @{ path = $script:LockPath; stale_taken_over = $stolen }
        }
        catch [System.IO.IOException], [System.UnauthorizedAccessException] {
            if (Test-Path -LiteralPath $script:LockPath -PathType Leaf) {
                $age = ((Get-Date) - (Get-Item -LiteralPath $script:LockPath).LastWriteTime).TotalSeconds
                if ($age -gt $StaleSec) {
                    # stale holder (crashed process) — take over
                    try { Remove-Item -LiteralPath $script:LockPath -Force -ErrorAction SilentlyContinue } catch {}
                    $stolen = $true
                    continue
                }
            }
            else {
                continue
            }
            if ((Get-Date) -gt $deadline) {
                Write-ErrorResult "LOCK_TIMEOUT" "Run lock held by another writer for > ${TimeoutSec}s: $script:LockPath. Back off and retry." 3
            }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Exit-RunLock {
    if ($null -ne $script:LockStream) {
        try { $script:LockStream.Close() } catch {}
        $script:LockStream = $null
    }
    if ($script:LockPath -and (Test-Path -LiteralPath $script:LockPath -PathType Leaf)) {
        # best-effort release: only delete if no one else re-created it after our close
        try {
            $raw = [System.IO.File]::ReadAllText($script:LockPath, [System.Text.Encoding]::UTF8)
            if ($raw -match "pid=$PID ") { Remove-Item -LiteralPath $script:LockPath -Force -ErrorAction SilentlyContinue }
        } catch {}
    }
}

# === manifest.json ===

function Read-ManifestEditable {
    param([string]$RunDir)
    $p = Get-ManifestPath $RunDir
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
        Write-ErrorResult "MANIFEST_NOT_FOUND" "manifest.json not found in run: $RunDir" 2
    }
    try {
        $m = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    }
    catch {
        Write-ErrorResult "MANIFEST_CORRUPT" "manifest.json failed to parse: $($_.Exception.Message)" 3
    }
    $concluded = $null
    if ($m.concluded) {
        $concluded = [ordered]@{
            outcome      = [string]$m.concluded.outcome
            concluded_at = [string]$m.concluded.concluded_at
            anchor_node  = if ($null -ne $m.concluded.anchor_node) { [string]$m.concluded.anchor_node } else { $null }
            summary      = [string]$m.concluded.summary
        }
    }
    $domain = $null
    if ($m.domain) {
        $ivs = @()
        foreach ($iv in @($m.domain.intervals)) { $ivs += ,@([string]@($iv)[0], [string]@($iv)[1]) }
        $domain = @{
            intervals = $ivs
            scope     = @(Convert-ToSafeArray $m.domain.scope)
        }
    }
    $gates = $null
    if ($m.gates) {
        $gates = @{
            r1_settle   = if ($m.gates.r1_settle) { [string]$m.gates.r1_settle } else { 'warn' }
            r4_conclude = if ($m.gates.r4_conclude) { [string]$m.gates.r4_conclude } else { 'warn' }
        }
    }
    return [ordered]@{
        format_version = [int]$m.format_version
        run_id         = [string]$m.run_id
        goal           = [string]$m.goal
        created_at     = [string]$m.created_at
        created_by     = if ($m.created_by) { [string]$m.created_by } else { "unknown" }
        budget         = @{
            max_rounds = [int]$m.budget.max_rounds
            node_width = [int]$m.budget.node_width
            max_nodes  = [int]$m.budget.max_nodes
            wake_max   = if ((Test-PropPresent $m.budget 'wake_max') -and $null -ne $m.budget.wake_max) { [int]$m.budget.wake_max } else { 3 }
            wake_total_max = if ((Test-PropPresent $m.budget 'wake_total_max') -and $null -ne $m.budget.wake_total_max) { [int]$m.budget.wake_total_max } else { 6 }
            # dispatch-reuse-from-node: session-reuse reentry ceiling (default 3).
            # MUST ride the reconstruction — budget is rebuilt field-by-field on
            # every read, a field missing here is silently reset to the engine
            # default and the raise-only budget gate reads the WRONG ceiling.
            reuse_max  = if ((Test-PropPresent $m.budget 'reuse_max') -and $null -ne $m.budget.reuse_max) { [int]$m.budget.reuse_max } else { 3 }
        }
        ref_roots      = @(Convert-ToSafeArray $m.ref_roots)
        state          = [string]$m.state
        concluded      = $concluded
        notes          = if ($m.notes) { [string]$m.notes } else { "" }
        domain         = $domain
        gates          = $gates
        coverage_tolerance_s = if ($null -ne $m.coverage_tolerance_s) { [int]$m.coverage_tolerance_s } else { 0 }
        shape          = if ((Test-PropPresent $m 'shape') -and $m.shape) { [string]$m.shape } else { "legacy" }
    }
}

function Write-ManifestFile {
    param([string]$RunDir, $Manifest)
    $p = Get-ManifestPath $RunDir
    $json = ConvertTo-Json $Manifest -Depth 8
    [System.IO.File]::WriteAllText($p, $json, $script:Utf8NoBom)
    try {
        $null = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    }
    catch {
        Write-ErrorResult "MANIFEST_WRITE_READBACK_FAILED" "manifest.json read-back failed after write: $($_.Exception.Message)" 3
    }
}

# === state/tree.json ===

function Convert-NodeToHashtable {
    param($Node)
    return [ordered]@{
        id              = [string]$Node.id
        parent          = if ($Node.parent) { [string]$Node.parent } else { $null }
        title           = [string]$Node.title
        task            = [string]$Node.task
        type            = if ($Node.type) { [string]$Node.type } else { $null }
        role            = if ($Node.role) { [string]$Node.role } else { $null }
        falsification_duty = if ($Node.falsification_duty) { [string]$Node.falsification_duty } else { $null }
        depends_on      = @(ConvertTo-NodeIdList $Node.depends_on)
        ref             = if ($Node.ref) { [string]$Node.ref } else { $null }
        status          = [string]$Node.status
        created_round   = if ($null -ne $Node.created_round) { [int]$Node.created_round } else { 0 }
        claimed_by      = if ($Node.claimed_by) { [string]$Node.claimed_by } else { $null }
        claimed_at      = if ($Node.claimed_at) { [string]$Node.claimed_at } else { $null }
        steal_count     = if ($null -ne $Node.steal_count) { [int]$Node.steal_count } else { 0 }
        reported_at     = if ($Node.reported_at) { [string]$Node.reported_at } else { $null }
        settled_at      = if ($Node.settled_at) { [string]$Node.settled_at } else { $null }
        settled_note    = if ($Node.settled_note) { [string]$Node.settled_note } else { $null }
        # rearm-repush（fix b）：本节点最近一次回到 pending 的时刻（reset / rotate
        # 的 done→pending 重开在真实转移时落盘；缺失 = 存量节点 / 从未重臂）。
        # 桥接推送门对照推送台账的 last_ok_at 判定 already_pushed 是否过期。
        reset_at        = if ($Node.reset_at) { [string]$Node.reset_at } else { $null }
        pruned_at       = if ($Node.pruned_at) { [string]$Node.pruned_at } else { $null }
        pruned_reason   = if ($Node.pruned_reason) { [string]$Node.pruned_reason } else { $null }
        last_verdict    = if ($Node.last_verdict) { [string]$Node.last_verdict } else { $null }
        last_confidence = if ($null -ne $Node.last_confidence) { [double]$Node.last_confidence } else { $null }
        wake_count      = if ($null -ne $Node.wake_count) { [int]$Node.wake_count } else { 0 }
        wake_max        = if ($null -ne $Node.wake_max) { [int]$Node.wake_max } else { $null }
        # wake-rotation 两层配额字段（1.3.0）：段号 + 跨段累计（缺失=存量节点，
        # 读取侧按 1/wake_count 迁移语义解释；此处原样透传，不做洗写）。
        segment         = if ($null -ne $Node.segment) { [int]$Node.segment } else { $null }
        wake_total      = if ($null -ne $Node.wake_total) { [int]$Node.wake_total } else { $null }
        wake_total_max  = if ($null -ne $Node.wake_total_max) { [int]$Node.wake_total_max } else { $null }
        duty            = if ($Node.duty) { [string]$Node.duty } else { $null }
        ledger_refs     = @(Convert-ToSafeArray $Node.ledger_refs)
        note            = if ($Node.note) { [string]$Node.note } else { $null }
        children        = @(Convert-ToSafeArray $Node.children)
    }
}

function Read-TreeEditable {
    param([string]$RunDir)
    $p = Get-TreePath $RunDir
    $bak = "$p.bak"
    $usedBak = $false
    $obj = $null

    foreach ($candidate in @($p, $bak)) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { continue }
        try {
            $obj = [System.IO.File]::ReadAllText($candidate, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($candidate -eq $bak) { $usedBak = $true }
            break
        }
        catch { continue }
    }
    if ($null -eq $obj) {
        Write-ErrorResult "TREE_CORRUPT" "tree.json (and .bak) failed to parse under $RunDir" 3
    }

    $nodes = @()
    foreach ($n in @(Convert-ToSafeArray $obj.nodes)) { $nodes += ,(Convert-NodeToHashtable $n) }
    return @{
        used_backup = $usedBak
        tree        = [ordered]@{
            format_version = [int]$obj.format_version
            run_id         = [string]$obj.run_id
            goal           = [string]$obj.goal
            updated_at     = [string]$obj.updated_at
            nodes          = $nodes
        }
    }
}

function Write-TreeFile {
    param([string]$RunDir, $Tree)
    $p = Get-TreePath $RunDir
    $Tree.updated_at = Get-UtcNowIso
    $json = ConvertTo-Json $Tree -Depth 10
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        Copy-Item -LiteralPath $p -Destination "$p.bak" -Force
    }
    [System.IO.File]::WriteAllText($p, $json, $script:Utf8NoBom)
    try {
        $null = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    }
    catch {
        if (Test-Path -LiteralPath "$p.bak" -PathType Leaf) {
            Copy-Item -LiteralPath "$p.bak" -Destination $p -Force
        }
        Write-ErrorResult "TREE_WRITE_READBACK_FAILED" "tree.json read-back failed after write; previous snapshot restored from .bak" 3
    }
}

# === state/ledger.jsonl (append-only; consumption plane writes, both planes read) ===

function Read-Ledger {
    param([string]$RunDir)
    $p = Get-LedgerPath $RunDir
    $entries = @()
    $badLines = @()
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return @{ entries = $entries; bad_lines = $badLines } }
    $lines = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    foreach ($line in $lines) {
        try {
            $e = $line | ConvertFrom-Json
            if (-not $e.entry_id) { throw "missing entry_id" }
            $entries += ,(Convert-PSObjectToHashtable $e)
        }
        catch {
            $badLines += $line
        }
    }
    return @{ entries = $entries; bad_lines = $badLines }
}

function Invoke-LedgerQuarantine {
    # rewrite ledger.jsonl without bad lines; move them to ledger.jsonl.corrupt
    # (wrapped, original raw text preserved — never silently dropped). Lock must be held.
    param([string]$RunDir, [array]$Entries, [array]$BadLines)

    $p = Get-LedgerPath $RunDir
    $corrupt = Get-CorruptPath $RunDir
    $goodJson = @()
    foreach ($e in $Entries) { $goodJson += (ConvertTo-Json $e -Depth 10 -Compress) }

    foreach ($bad in $BadLines) {
        $wrap = ConvertTo-Json @{ quarantined_at = (Get-UtcNowIso); run_id = (Split-Path $RunDir -Leaf); raw = $bad } -Depth 6 -Compress
        [System.IO.File]::AppendAllText($corrupt, $wrap + "`n", $script:Utf8NoBom)
    }
    $tmp = "$p.tmp"
    [System.IO.File]::WriteAllText($tmp, ($(if ($goodJson.Count -gt 0) { $goodJson -join "`n" } else { "" }) + "`n"), $script:Utf8NoBom)
    Copy-Item -LiteralPath $tmp -Destination $p -Force
    Remove-Item -LiteralPath $tmp -Force
}

function Get-LedgerStats {
    param([array]$Entries)
    $stats = @{ total = $Entries.Count; valid = 0; downgraded = 0; invalid = 0; range_failures = 0 }
    foreach ($e in $Entries) {
        # type-carrying entries are planner-side audit rows (redo), not worker
        # reports — they carry no callback/validation and never count (the same
        # guard the plugin watcher applies)
        if ($e -is [System.Collections.IDictionary] -and $e.Contains('type') -and $e['type']) { continue }
        $st = [string]$e.validation.status
        if ($st -eq "valid") { $stats.valid++ }
        elseif ($st -eq "downgraded") { $stats.downgraded++ }
        else { $stats.invalid++ }
        if ($e.validation.range_check_failures) { $stats.range_failures += @($e.validation.range_check_failures).Count }
    }
    return $stats
}

# === state/round-log.jsonl (start/end two-line scheme) ===

function Read-RoundLog {
    param([string]$RunDir)
    $p = Get-RoundLogPath $RunDir
    $lines = @()
    if (Test-Path -LiteralPath $p -PathType Leaf) {
        $lines = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    }
    return $lines
}

function Add-RoundLogLine {
    param([string]$RunDir, $LineHashtable)
    $p = Get-RoundLogPath $RunDir
    $json = ConvertTo-Json $LineHashtable -Depth 8 -Compress
    [System.IO.File]::AppendAllText($p, $json + "`n", $script:Utf8NoBom)
    # read-back finish: last non-empty line must parse
    $all = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    if ($all.Count -eq 0) { Write-ErrorResult "ROUNDLOG_READBACK_FAILED" "round-log.jsonl empty after append" 3 }
    try { $null = $all[-1] | ConvertFrom-Json }
    catch { Write-ErrorResult "ROUNDLOG_READBACK_FAILED" "round-log.jsonl last line failed to parse after append" 3 }
}

function Get-RoundState {
    param([string]$RunDir)
    $lines = Read-RoundLog $RunDir
    $lastRound = 0
    $openRound = 0
    $openStartedAt = $null
    $closedRounds = @()
    $parseWarnings = @()
    foreach ($line in $lines) {
        try {
            $o = $line | ConvertFrom-Json
            if ($o.event -eq "round-start") {
                $lastRound = [int]$o.round
                $openRound = [int]$o.round
                $openStartedAt = [string]$o.started_at
            }
            elseif ($o.event -eq "round-end") {
                $openRound = 0
                $closedRounds += [int]$o.round
            }
        }
        catch {
            $parseWarnings += "unparseable round-log line: $line"
        }
    }
    return @{
        last_round     = $lastRound
        open_round     = $openRound
        open_started_at = $openStartedAt
        closed_rounds  = $closedRounds
        warnings       = $parseWarnings
    }
}

# === state/deps-log.jsonl (append-only dependency change audit) ===

function Get-DepsLogPath { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "deps-log.jsonl" }

function Add-DepsLogLine {
    # one line per dependency change: {event: dep-add|dep-remove, node, target, round, at};
    # dep-remove of an adjudicated edge additionally carries the verbatim user verdict.
    param([string]$RunDir, [string]$Event, [string]$Node, [string]$Target, [int]$Round, [string]$Verdict = '')
    $p = Get-DepsLogPath $RunDir
    $fields = [ordered]@{
        event  = $Event
        node   = $Node
        target = $Target
        round  = $Round
        at     = (Get-UtcNowIso)
    }
    if ($Verdict -ne '') { $fields['verdict'] = $Verdict }
    $line = ConvertTo-Json $fields -Depth 4 -Compress
    [System.IO.File]::AppendAllText($p, $line + "`n", $script:Utf8NoBom)
    # read-back finish: last non-empty line must parse (same contract as ledger/round-log)
    $all = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    if ($all.Count -eq 0) { Write-ErrorResult "DEPSLOG_READBACK_FAILED" "deps-log.jsonl empty after append" 3 }
    try { $null = $all[-1] | ConvertFrom-Json }
    catch { Write-ErrorResult "DEPSLOG_READBACK_FAILED" "deps-log.jsonl last line failed to parse after append" 3 }
}

# === state/budget-log.jsonl (append-only budget-extension audit) ===============
# One line per approved extension: {event: budget-extend, fields, old, new,
# verdict, round, at} — the verdict rides VERBATIM (it IS the approval record;
# bridge runs also land a ruling entry in the archive decision ledger with
# decider=user).

function Get-BudgetLogPath { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "budget-log.jsonl" }

function Add-BudgetLogLine {
    param([string]$RunDir, $LineHashtable)
    $p = Get-BudgetLogPath $RunDir
    $json = ConvertTo-Json $LineHashtable -Depth 6 -Compress
    [System.IO.File]::AppendAllText($p, $json + "`n", $script:Utf8NoBom)
    # read-back finish: last non-empty line must parse (same contract as deps-log)
    $all = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    if ($all.Count -eq 0) { Write-ErrorResult "BUDGETLOG_READBACK_FAILED" "budget-log.jsonl empty after append" 3 }
    try { $null = $all[-1] | ConvertFrom-Json }
    catch { Write-ErrorResult "BUDGETLOG_READBACK_FAILED" "budget-log.jsonl last line failed to parse after append" 3 }
}

# === state/dispatch-log.jsonl (append-only dispatch audit) =====================
# One line per REAL (non-dry) dispatch: {event: dispatch, node, role, worker,
# round, exit, at}. Gives the Planner's status view its "who was pulled for
# which node, when" face — the generic-run twin of the bridge pushes ledger.

function Get-DispatchLogPath { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "dispatch-log.jsonl" }

function Add-DispatchLogLine {
    param([string]$RunDir, $Entry)
    $p = Get-DispatchLogPath $RunDir
    $line = ConvertTo-Json $Entry -Depth 5 -Compress
    [System.IO.File]::AppendAllText($p, $line + "`n", $script:Utf8NoBom)
    # read-back finish: last non-empty line must parse (same contract as deps-log)
    $all = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    if ($all.Count -eq 0) { Write-ErrorResult "DISPATCHLOG_READBACK_FAILED" "dispatch-log.jsonl empty after append" 3 }
    try { $null = $all[-1] | ConvertFrom-Json }
    catch { Write-ErrorResult "DISPATCHLOG_READBACK_FAILED" "dispatch-log.jsonl last line failed to parse after append" 3 }
}

function Read-DispatchLog {
    # fail-soft read for status surfacing: missing/unparseable lines are skipped
    # (the log is an observability sidecar, never a gate)
    param([string]$RunDir)
    $p = Get-DispatchLogPath $RunDir
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return @() }
    $out = @()
    foreach ($line in @([System.IO.File]::ReadAllLines($p))) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $out += ($line | ConvertFrom-Json) } catch { }
    }
    return @($out)
}

# === Node dependency graph (depends_on[]) ===
#
# Explicit dependency edges — orthogonal to the parent/children structure:
# parent = structural decomposition, depends_on = ordering constraint. Satisfaction
# judgment: every target must be status in {done, pruned}; pruned satisfies the
# gate but is surfaced as an explicit warning (prune discharges the obligation,
# visible never silent). Mechanical DAG validation (cycle / self / missing
# target) runs at BOTH write entry points: graft and deps.

function ConvertTo-NodeIdList {
    # normalize a depends_on payload (array of strings, single string, $null) into a clean string array
    param($Value)
    $ids = @()
    foreach ($v in @(Convert-ToSafeArray $Value)) {
        $s = ([string]$v).Trim()
        if ($s -ne '') { $ids += $s }
    }
    return @($ids)
}

function Test-DependencyGraph {
    # Full-graph mechanical validation over an edge map {nodeId -> string[] targets}.
    # The map must carry EVERY node id as a key (nodes without deps get an empty
    # array) so target-existence checks see the whole node set, not just
    # dep-carrying nodes. Returns problems like "DEP_TARGET_NOT_FOUND: n9 depends on missing n42".
    param($EdgeMap)
    $problems = @()
    foreach ($nodeId in @($EdgeMap.Keys)) {
        foreach ($target in @($EdgeMap[$nodeId])) {
            if ($target -eq $nodeId) {
                $problems += "DEP_SELF: node $nodeId depends on itself"
            }
            elseif (-not $EdgeMap.ContainsKey($target)) {
                $problems += "DEP_TARGET_NOT_FOUND: node $nodeId depends on missing node $target"
            }
        }
    }
    # cycle detection: DFS with colors (0=white, 1=gray, 2=black) over node -> depends_on edges
    $color = @{}
    foreach ($k in @($EdgeMap.Keys)) { $color[$k] = 0 }
    foreach ($start in @($EdgeMap.Keys)) {
        if ($color[$start] -ne 0) { continue }
        $stack = @(@{ id = $start; iter = 0; path = @($start) })
        $color[$start] = 1
        while ($stack.Count -gt 0) {
            $frame = $stack[-1]
            $targets = @($EdgeMap[$frame.id])
            if ($frame.iter -lt $targets.Count) {
                $next = $targets[$frame.iter]
                $frame.iter++
                if (-not $EdgeMap.ContainsKey($next)) { continue }
                if ($color[$next] -eq 1) {
                    $problems += "DEP_CYCLE: dependency cycle detected: $(($frame.path + $next) -join ' -> ')"
                }
                elseif ($color[$next] -eq 0) {
                    $color[$next] = 1
                    $stack += @{ id = $next; iter = 0; path = @($frame.path) + $next }
                }
            }
            else {
                $color[$frame.id] = 2
                $stack = @($stack | Select-Object -First ($stack.Count - 1))
            }
        }
    }
    return $problems
}

function Get-TreeEdgeMap {
    # every node id as a key (empty target lists included) — the Test-DependencyGraph contract
    param($Tree)
    $map = @{}
    foreach ($n in $Tree.nodes) { $map[[string]$n.id] = @(ConvertTo-NodeIdList $n.depends_on) }
    return $map
}

function Test-GoalDepExclusivity {
    # goal nodes never appear on EITHER side of a depends_on edge (goal-tree-goal-root:
    # the goal root is the unclaimable conclude anchor, not a work unit). Shared by
    # graft (post-build whole-tree check) and deps add (both sides checked pre-write).
    param($Tree)
    $goalIds = @{}
    foreach ($n in @($Tree.nodes)) { if ([string]$n.type -eq 'goal') { $goalIds[[string]$n.id] = $true } }
    $problems = @()
    foreach ($n in @($Tree.nodes)) {
        foreach ($t in @(ConvertTo-NodeIdList $n.depends_on)) {
            if ($goalIds.ContainsKey($t)) {
                $problems += "DEP_GOAL_FORBIDDEN: node $($n.id) depends on goal node $t (goal nodes never participate in depends_on)"
            }
        }
    }
    return $problems
}

function Get-NodeBlockedDeps {
    # returns @{ blocked = @(unsatisfied target ids); via_prune = @(satisfied-by-prune target ids) }
    # satisfaction = every target status in {done, pruned}; pruned satisfies with an explicit warning
    # wake-model fold-in (goal-tree-wake-model §3.3): a slot inherits its PARENT
    # container's dep gate; a container dep target is satisfied iff its subtree is
    # terminal. Legacy runs (no containers) are unaffected.
    param($Tree, $Node)
    $blocked = @()
    $viaPrune = @()
    $depSources = @(ConvertTo-NodeIdList $Node.depends_on)
    if ($Node.parent) {
        $p = Find-Node $Tree ([string]$Node.parent)
        if ($null -ne $p -and @('sub', 'accept') -contains [string]$p.type) {
            $depSources = @($depSources + @(ConvertTo-NodeIdList $p.depends_on) | Select-Object -Unique)
        }
    }
    foreach ($target in $depSources) {
        $tn = Find-Node $Tree $target
        if ($null -eq $tn) { $blocked += $target; continue }
        if (@('sub', 'accept') -contains [string]$tn.type) {
            if (Test-SubtreeTerminal $Tree $tn) { continue }
            $blocked += $target; continue
        }
        if ($tn.status -eq 'done') { continue }
        if ($tn.status -eq 'pruned') { $viaPrune += $target; continue }
        $blocked += $target
    }
    return @{ blocked = @($blocked); via_prune = @($viaPrune) }
}

function Get-TreeDependencyView {
    # readable dependency overview for status/resume/report rendering
    param($Tree)
    $edges = @()
    $blockedPending = @()
    foreach ($n in $Tree.nodes) {
        $deps = @(ConvertTo-NodeIdList $n.depends_on)
        if ($deps.Count -eq 0) { continue }
        $states = @()
        $unsatisfied = @()
        $pruneWarn = @()
        foreach ($t in $deps) {
            $tn = Find-Node $Tree $t
            $st = if ($null -ne $tn) { [string]$tn.status } else { 'missing' }
            $states += @{ target = $t; status = $st }
            if ($st -eq 'pruned') { $pruneWarn += $t }
            elseif ($st -ne 'done') { $unsatisfied += $t }
        }
        $edges += @{
            node         = $n.id
            title        = $n.title
            status       = $n.status
            depends_on   = $states
            unsatisfied  = @($unsatisfied)
            via_prune    = @($pruneWarn)
        }
        if ($n.status -eq 'pending' -and $unsatisfied.Count -gt 0) {
            $blockedPending += @{ id = $n.id; title = $n.title; blocked_by = @($unsatisfied) }
        }
    }
    return @{ edges = $edges; blocked_pending = $blockedPending }
}

function ConvertTo-DependencySectionText {
    # markdown block for round snapshots / final report (empty string when the run has no deps)
    param($Tree)
    $view = Get-TreeDependencyView $Tree
    if ($view.edges.Count -eq 0) { return "" }
    $lines = @()
    $lines += "## 依赖关系"
    $lines += ""
    foreach ($e in $view.edges) {
        $marks = @()
        foreach ($st in $e.depends_on) {
            if ($st.status -eq 'done') { $marks += "$($st.target)(done)" }
            elseif ($st.status -eq 'pruned') { $marks += "$($st.target)(pruned ⚠ 满足但经剪枝)" }
            else { $marks += "$($st.target)($($st.status) ⏸ 未满足)" }
        }
        $lines += "- $($e.node) [$($e.status)] 依赖: $($marks -join ', ')"
    }
    if ($view.blocked_pending.Count -gt 0) {
        $lines += ""
        $lines += "阻塞中的待认领节点:"
        foreach ($b in $view.blocked_pending) {
            $lines += "- ⏸ $($b.id) 被 $($b.blocked_by -join ', ') 阻塞"
        }
    }
    $lines += ""
    return ($lines -join "`n")
}

# === Tree analysis helpers ===

function Find-Node {
    param($Tree, [string]$Id)
    foreach ($n in $Tree.nodes) {
        if ($n.id -eq $Id) { return $n }
    }
    return $null
}

function Get-NextNodeId {
    param($Tree)
    $max = 0
    foreach ($n in $Tree.nodes) {
        if ($n.id -match '^n(\d+)$') {
            $num = [int]$Matches[1]
            if ($num -gt $max) { $max = $num }
        }
    }
    return "n$($max + 1)"
}

function Get-TreeCensus {
    param($Tree)
    $census = @{ pending = @(); claimed = @(); reported = @(); done = @(); pruned = @() }
    foreach ($n in $Tree.nodes) {
        # structure is not work (goal-tree-wake-model §3.1): the goal root and
        # sub/accept containers never enter the work buckets — they stay
        # status=pending forever by design, and counting them would make
        # space_exhausted unreachable in wake-shape (and goal-root) runs.
        if (@('goal', 'sub', 'accept') -contains [string]$n.type) { continue }
        if ($census.ContainsKey($n.status)) { $census[$n.status] += $n.id }
    }
    return $census
}

function Test-SubtreeTerminal {
    # 容器终态判定（goal-tree-wake-model §3.4）：容器自身永 pending，其终态
    # = 全部后代进入 done/pruned；递归穿透（嵌套容器同理）。非容器节点按
    # 自身状态判定。
    param($Tree, $Node, $NodeById = $null)
    if (@('sub', 'accept') -contains [string]$Node.type) {
        foreach ($cid in @($Node.children)) {
            $c = if ($NodeById) { $NodeById[[string]$cid] } else { Find-Node $Tree ([string]$cid) }
            if ($null -eq $c) { continue }
            if (-not (Test-SubtreeTerminal $Tree $c $NodeById)) { return $false }
        }
        return $true
    }
    return @('done', 'pruned') -contains [string]$Node.status
}

function Get-NodeDescendants {
    param($Tree, [string]$Id)
    $childrenOf = @{}
    foreach ($n in $Tree.nodes) {
        if ($n.parent) {
            if (-not $childrenOf.ContainsKey($n.parent)) { $childrenOf[$n.parent] = @() }
            $childrenOf[$n.parent] += $n.id
        }
    }
    $result = @()
    $queue = @(Convert-ToSafeArray $childrenOf[$Id])
    while ($queue.Count -gt 0) {
        $cur = $queue[0]
        $queue = @($queue | Select-Object -Skip 1)
        $result += $cur
        $queue += @(Convert-ToSafeArray $childrenOf[$cur])
    }
    return $result
}

function Render-TreeOutline {
    param($Tree, $Manifest)
    $defWakeMax = if ($null -ne $Manifest -and (Test-PropPresent $Manifest 'budget') -and $null -ne $Manifest.budget -and (Test-PropPresent $Manifest.budget 'wake_max') -and $null -ne $Manifest.budget.wake_max) { [int]$Manifest.budget.wake_max } else { 3 }
    $nodeById = @{}
    $childrenOf = @{}
    foreach ($n in $Tree.nodes) {
        $nodeById[$n.id] = $n
        if ($n.parent) {
            if (-not $childrenOf.ContainsKey($n.parent)) { $childrenOf[$n.parent] = @() }
            $childrenOf[$n.parent] += $n.id
        }
    }
    # pre-compute unsatisfied dependency markers (short ⏸[ids] on the node line; details live in the dependency section)
    $blockedOf = @{}
    foreach ($n in $Tree.nodes) {
        $blocked = @(Get-NodeBlockedDeps $Tree $n).blocked
        if ($blocked.Count -gt 0) { $blockedOf[$n.id] = ($blocked -join ',') }
    }
    $lines = @()
    foreach ($root in @($Tree.nodes | Where-Object { -not $_.parent })) {
        $stack = @(@{ id = $root.id; depth = 0 })
        while ($stack.Count -gt 0) {
            $cur = $stack[0]
            $stack = @($stack | Select-Object -Skip 1)
            $n = $nodeById[$cur.id]
            $mark = if ($blockedOf.ContainsKey($n.id)) { " ⏸[$($blockedOf[$n.id])]" } else { "" }
            # wake-model markers (goal-tree-wake-model §3.4/§4): containers render
            # as {sub}/{accept} structure rows; work slots carry the wake badge
            # [status k/K] when a quota is stamped on the node.
            $typeMark = if (@('sub', 'accept') -contains [string]$n.type) { "{$($n.type)} " } else { "" }
            $effWakeMax = if ($null -ne $n.wake_max) { [int]$n.wake_max } else { $defWakeMax }
            # wake-rotation: segment>1 carries the ·s<N> suffix — the planner
            # sees at a glance that this slot is on its Nth session generation.
            $segMark = if ((Get-NodeSegment $n) -gt 1) { "·s$(Get-NodeSegment $n)" } else { "" }
            $wakeBadge = if (([string]$n.type -ne 'goal') -and $effWakeMax -gt 0) { " $([int]$n.wake_count)/$effWakeMax$segMark" } else { "" }
            $lines += (("  " * $cur.depth) + "- $($n.id) $($typeMark)[$($n.status)$wakeBadge]$mark $($n.title)")
            $kids = @(Convert-ToSafeArray $childrenOf[$cur.id])
            if ($kids.Count -eq 0) { continue }
            [array]::Reverse($kids)
            foreach ($k in $kids) {
                $stack = @(@{ id = $k; depth = ($cur.depth + 1) }) + $stack
            }
        }
    }
    return ($lines -join "`n")
}

function Get-BudgetUsage {
    param($Manifest, $Tree, $RoundState)
    return @{
        rounds_used  = [int]$RoundState.last_round
        max_rounds   = [int]$Manifest.budget.max_rounds
        nodes_used   = @($Tree.nodes).Count
        max_nodes    = [int]$Manifest.budget.max_nodes
        node_width   = [int]$Manifest.budget.node_width
    }
}

# === Report artifacts ===

function Get-RoundEntriesTable {
    # 本轮回写表（Write-RoundSnapshot 的行块）：type 携带行（redo 审计等）
    # 已在调用方的筛选层剔除，这里只渲染 worker 报告行。
    param($RoundEntries)
    $entries = @($RoundEntries)
    if ($entries.Count -eq 0) { return @("- （无）") }
    $rows = @(
        "| entry | node | worker | verdict | confidence | 校验 |"
        "|-------|------|--------|---------|------------|------|"
    )
    foreach ($e in $entries) {
        $cb = $e.callback
        $rows += "| $($e.entry_id) | $($e.node_id) | $($e.worker) | $($cb.verdict) | $($cb.confidence) | $($e.validation.status) |"
    }
    return $rows
}

function Write-RoundSnapshot {
    param([string]$RunDir, $Manifest, $Tree, $Round, [string]$StartedAt, [string]$EndedAt, [string]$SummaryText, [string]$DecisionText, [bool]$Auto)

    $dir = Get-RoundsDir $RunDir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $ledger = Read-Ledger $RunDir
    $roundEntries = @($ledger.entries | Where-Object { [int]$_.round -eq [int]$Round -and -not ($_.Contains('type') -and $_['type']) })

    $census = Get-TreeCensus $Tree
    $budget = Get-BudgetUsage $Manifest $Tree @{ last_round = [int]$Round }

    $lines = @()
    $lines += "# Round $("{0:D2}" -f [int]$Round) 快照 — $($Manifest.run_id)"
    $lines += ""
    $lines += "- 窗口: $StartedAt → $EndedAt$(if ($Auto) { ' (由 conclude 自动收轮)' } else { '' })"
    $lines += "- 目标: $($Manifest.goal)"
    $lines += "- 预算: rounds $($budget.rounds_used)/$($budget.max_rounds) · nodes $($budget.nodes_used)/$($budget.max_nodes) · width ≤ $($budget.node_width)"
    $lines += ""
    $lines += "## 本轮回写（$($roundEntries.Count) 条）"
    $lines += ""
    $lines += Get-RoundEntriesTable $roundEntries
    $lines += ""
    $lines += "## 规划者整合"
    $lines += ""
    $lines += "- summary: $(if ($SummaryText) { $SummaryText } else { '-' })"
    $lines += "- decision: $(if ($DecisionText) { $DecisionText } else { '-' })"
    $lines += ""
    $lines += "## 树状态"
    $lines += ""
    $lines += "- pending: $($census.pending -join ', ')"
    $lines += "- claimed: $($census.claimed -join ', ')"
    $lines += "- reported(未 settle): $($census.reported -join ', ')"
    $lines += "- done: $($census.done -join ', ')"
    $lines += "- pruned: $($census.pruned -join ', ')"
    $lines += ""
    $lines += "## 树形结构"
    $lines += ""
    $lines += '```'
    $lines += (Render-TreeOutline $Tree $Manifest)
    $lines += '```'
    $lines += ""
    $depSection = ConvertTo-DependencySectionText $Tree
    if ($depSection -ne "") { $lines += $depSection }

    $path = Join-Path $dir ("round-{0:D2}.md" -f [int]$Round)
    [System.IO.File]::WriteAllText($path, ($lines -join "`n"), $script:Utf8NoBom)
    return $path
}

function Write-FinalReport {
    # $AnchorNode is the anchor NODE object (or $null): a type=goal anchor renders the
    # root-goal achievement section (goal-tree-goal-root), a work anchor keeps the
    # classic "anchor done" line.
    param([string]$RunDir, $Manifest, $Tree, [string]$Outcome, [string]$SummaryText, $AnchorNode)

    $dir = Get-ReportDir $RunDir
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }

    $roundLines = Read-RoundLog $RunDir
    $rounds = @()
    foreach ($l in $roundLines) {
        try { $o = $l | ConvertFrom-Json; if ($o.event -eq "round-start") { $rounds += [int]$o.round } } catch {}
    }
    $ledger = Read-Ledger $RunDir
    $stats = Get-LedgerStats $ledger.entries
    $census = Get-TreeCensus $Tree

    $outcomeText = @{
        achieved         = "最终目标达成"
        budget_exhausted = "预算耗尽（诚实报告当前最佳进展）"
        space_exhausted  = "任务空间耗尽（树无可消费/在途节点）"
    }[$Outcome]

    $lines = @()
    $lines += "# Goal-Tree 结案报告 — $($Manifest.run_id)"
    $lines += ""
    $lines += "- 终局: **$Outcome**（$outcomeText）"
    $lines += "- 结案时间: $(Get-UtcNowIso) · 创建时间: $($Manifest.created_at) · 发起: $($Manifest.created_by)"
    $lines += "- 目标: $($Manifest.goal)"
    if ($AnchorNode -and [string]$AnchorNode.type -eq 'goal') {
        $lines += "- 锚点节点: $($AnchorNode.id)（type=goal 目标根，全部直接子节点终态 ⇒ 根目标达成）"
    }
    elseif ($AnchorNode) { $lines += "- 锚点节点: $($AnchorNode.id)（status=done）" }
    $lines += ""
    if ($AnchorNode -and [string]$AnchorNode.type -eq 'goal' -and $Outcome -eq 'achieved') {
        $lines += "## 根目标达成状态"
        $lines += ""
        $lines += "- 原始需求: $($AnchorNode.title)"
        foreach ($cid in @($AnchorNode.children)) {
            $cnode = $null
            foreach ($n in @($Tree.nodes)) { if ([string]$n.id -eq [string]$cid) { $cnode = $n; break } }
            if ($null -eq $cnode) { continue }
            $lines += "- 子需求节点 $($cnode.id): $($cnode.title) — $($cnode.status)"
        }
        $lines += ""
    }
    $lines += "## 规划者结案摘要"
    $lines += ""
    $lines += $SummaryText
    $lines += ""
    $lines += "## 预算使用"
    $lines += ""
    $lines += "- rounds: $($rounds.Count)/$($Manifest.budget.max_rounds)（已开轮: $(($rounds | Sort-Object) -join ', ')）"
    $lines += "- nodes: $(@($Tree.nodes).Count)/$($Manifest.budget.max_nodes)（width 上限 $($Manifest.budget.node_width)）"
    $lines += ""
    $lines += "## 节点统计"
    $lines += ""
    $lines += "- done: $($census.done.Count)（$($census.done -join ', ')）"
    $lines += "- reported 未 settle: $($census.reported.Count)（$($census.reported -join ', ')）"
    $lines += "- claimed 在途: $($census.claimed.Count)（$($census.claimed -join ', ')）"
    $lines += "- pending: $($census.pending.Count)（$($census.pending -join ', ')）"
    $lines += "- pruned: $($census.pruned.Count)（$($census.pruned -join ', ')）"
    $lines += ""
    $lines += "## 回写账本统计"
    $lines += ""
    $lines += "- 总回调: $($stats.total)（valid $($stats.valid) / downgraded $($stats.downgraded) / invalid $($stats.invalid)）"
    $lines += "- 引用越界拒采: $($stats.range_failures) 处（详见 ledger 对应 entry 的 range_check_failures）"
    $corruptPath = Get-CorruptPath $RunDir
    if (Test-Path -LiteralPath $corruptPath -PathType Leaf) {
        $lines += "- 坏行隔离: ledger.jsonl.corrupt 存在（读取时已隔离的坏行）"
    }
    $lines += ""
    $lines += "## 最终树形结构"
    $lines += ""
    $lines += '```'
    $lines += (Render-TreeOutline $Tree $Manifest)
    $lines += '```'
    $lines += ""
    $depSection = ConvertTo-DependencySectionText $Tree
    if ($depSection -ne "") { $lines += $depSection }
    $lines += "## 过程产物"
    $lines += ""
    $lines += "- 每轮快照: report/rounds/round-NN.md"
    $lines += "- 回写账本: state/ledger.jsonl（只追加）"
    $lines += "- 轮日志: state/round-log.jsonl（起止两行制）"
    $lines += "- 引用范围: $($Manifest.ref_roots -join '; ')"
    $lines += ""

    $path = Get-FinalPath $RunDir
    [System.IO.File]::WriteAllText($path, ($lines -join "`n"), $script:Utf8NoBom)
    return $path
}

# === Guards ===

function Assert-Running {
    param($Manifest)
    if ($Manifest.state -eq "concluded") {
        Write-ErrorResult "RUN_CONCLUDED" "Run concluded at $($Manifest.concluded.concluded_at) (outcome=$($Manifest.concluded.outcome)). No further mutations." 1
    }
}

function Assert-OpenRound {
    param($RoundState)
    if ($RoundState.open_round -eq 0) {
        Write-ErrorResult "NO_OPEN_ROUND" "No open round. Run 'round-start' first (tree growth and callbacks happen inside rounds)." 1
    }
}

# === Command: start ===

function Invoke-Start {
    if ([string]::IsNullOrWhiteSpace($RunId)) { Write-ErrorResult "MISSING_RUN_ID" "-RunId is required" 1 }
    if ($RunId -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Write-ErrorResult "INVALID_RUN_ID" "RunId must match ^[A-Za-z0-9][A-Za-z0-9._-]*$ : $RunId" 1 }
    if ([string]::IsNullOrWhiteSpace($Goal)) { Write-ErrorResult "MISSING_GOAL" "-Goal is required" 1 }
    if ([string]::IsNullOrWhiteSpace($RefRoots)) { Write-ErrorResult "MISSING_REF_ROOTS" "-RefRoots is required (comma-separated repo-relative paths allowed as citation roots; use '.' to allow the whole repo)" 1 }

    $runDir = Get-RunDir $RunId
    if (Test-Path -LiteralPath $runDir -PathType Container) {
        Write-ErrorResult "RUN_EXISTS" "Goal tree run already exists: .rdd/goal-trees/$RunId" 1
    }

    # normalize ref roots: forward slashes, trimmed; each must exist (typo guard)
    $roots = @()
    foreach ($r in ($RefRoots -split '[,;]')) {
        $t = ($r.Trim() -replace '\\', '/')
        if ($t -ne '') { $roots += $t }
    }
    if ($roots.Count -eq 0) { Write-ErrorResult "MISSING_REF_ROOTS" "-RefRoots parsed to empty" 1 }
    foreach ($r in $roots) {
        if ($r -eq '.') { continue }
        $abs = Join-Path $repoRoot ($r -replace '/', '\')
        if (-not (Test-Path -LiteralPath $abs)) {
            Write-ErrorResult "REF_ROOT_NOT_FOUND" "RefRoot does not exist under repo root: $r" 1
        }
    }

    $now = Get-UtcNowIso
    # goal root mode (goal-tree-goal-root): -GoalRoot and -GoalFile are a pair —
    # the file carries the original requirement description (file channel keeps
    # non-ASCII/long text safe through the cmd -> powershell hop); -Title carries
    # the original requirement title. Root node then gets type=goal (unclaimable
    # conclude anchor). Without the pair, root semantics stay exactly as before.
    $goalRootType = $null
    $goalRootTask = $null
    if ($GoalRoot -or -not [string]::IsNullOrWhiteSpace($GoalFile)) {
        if (-not $GoalRoot) { Write-ErrorResult "GOAL_FILE_REQUIRES_GOAL_ROOT" "-GoalFile is only valid together with -GoalRoot (goal root mode: root = unclaimable type=goal conclude anchor)" 1 }
        if ([string]::IsNullOrWhiteSpace($GoalFile)) { Write-ErrorResult "MISSING_GOAL_FILE" "-GoalFile (file carrying the original requirement description) is required with -GoalRoot" 1 }
        $gf = $GoalFile
        if (-not [System.IO.Path]::IsPathRooted($gf)) { $gf = Join-Path $repoRoot $gf }
        if (-not (Test-Path -LiteralPath $gf -PathType Leaf)) { Write-ErrorResult "GOAL_FILE_NOT_FOUND" "Goal file not found: $gf" 1 }
        $goalRootTask = ([System.IO.File]::ReadAllText($gf, [System.Text.Encoding]::UTF8)).Trim()
        if ([string]::IsNullOrWhiteSpace($goalRootTask)) { Write-ErrorResult "GOAL_FILE_EMPTY" "Goal file is empty: $gf" 1 }
        $goalRootType = "goal"
    }
    $rootTitle = if ($GoalRoot) {
        if ([string]::IsNullOrWhiteSpace($Title)) { "goal" } else { $Title }
    }
    elseif ([string]::IsNullOrWhiteSpace($Title)) { "root" } else { $Title }
    $rootTask = if ($null -ne $goalRootTask) { $goalRootTask } else { $Goal }

    # --- coverage gates (task-dispatch-guide): optional query domain + gate defaults ---
    if (-not [string]::IsNullOrWhiteSpace($GateMode) -and @('warn', 'enforce') -notcontains $GateMode) {
        Write-ErrorResult "INVALID_GATE_MODE" "-GateMode must be warn or enforce" 1
    }
    if ($CoverageToleranceS -lt 0) {
        Write-ErrorResult "INVALID_TOLERANCE" "-CoverageToleranceS must be >= 0 (seconds of edge slack allowed in R4 gap arithmetic)" 1
    }
    $domain = $null
    $domainSource = $null
    if (-not [string]::IsNullOrWhiteSpace($DomainJsonFile)) {
        $df = $DomainJsonFile
        if (-not [System.IO.Path]::IsPathRooted($df)) { $df = Join-Path $repoRoot $df }
        if (-not (Test-Path -LiteralPath $df -PathType Leaf)) { Write-ErrorResult "DOMAIN_FILE_NOT_FOUND" "Domain file not found: $df" 1 }
        $domainSource = [System.IO.File]::ReadAllText($df, [System.Text.Encoding]::UTF8)
    }
    elseif (-not [string]::IsNullOrWhiteSpace($DomainJson)) {
        # NOTE: inline JSON loses its double quotes through powershell -File / cmd argument
        # passing; prefer -DomainJsonFile (mirrors -TasksFile/-CallbackFile conventions).
        $domainSource = $DomainJson
    }
    if ($null -ne $domainSource) {
        try { $domainObj = $domainSource | ConvertFrom-Json } catch { Write-ErrorResult "DOMAIN_UNPARSEABLE" "domain JSON is not valid (if you used -DomainJson inline, quoting may have stripped the double quotes — use -DomainJsonFile): $($_.Exception.Message)" 1 }
        $domainProblems = @()
        $ivs = @()
        if ($null -eq $domainObj -or $null -eq $domainObj.PSObject.Properties['intervals'] -or $null -eq $domainObj.intervals) {
            $domainProblems += 'domain.intervals must be a non-empty array of [start, end]'
        }
        else {
            foreach ($iv in @($domainObj.intervals)) {
                $ivArr = @($iv)
                if ($ivArr.Count -ne 2) { $domainProblems += 'each interval must be [start, end]'; continue }
                $ds = ConvertTo-CoverageDatetime ([string]$ivArr[0])
                $de = ConvertTo-CoverageDatetime ([string]$ivArr[1])
                if ($null -eq $ds -or $null -eq $de) { $domainProblems += "interval must use 'YYYY-MM-DD HH:mm:ss': [$($ivArr[0]), $($ivArr[1])]" }
                elseif ($de -le $ds) { $domainProblems += "interval end must be after start: [$($ivArr[0]), $($ivArr[1])]" }
                else { $ivs += ,@([string]$ivArr[0], [string]$ivArr[1]) }
            }
        }
        if ($domainProblems.Count -gt 0) { Write-ErrorResult "DOMAIN_UNPARSEABLE" ($domainProblems -join '; ') 1 }
        $domain = @{
            intervals = $ivs
            scope     = if ($null -ne $domainObj.PSObject.Properties['scope'] -and $null -ne $domainObj.scope) { @($domainObj.scope | ForEach-Object { [string]$_ }) } else { @() }
        }
    }

    $manifest = [ordered]@{
        format_version = 1
        run_id         = $RunId
        goal           = $Goal
        created_at     = $now
        created_by     = if ([string]::IsNullOrWhiteSpace($CreatedBy)) { "unknown" } else { $CreatedBy }
        budget         = @{ max_rounds = $MaxRounds; node_width = $NodeWidth; max_nodes = $MaxNodes; wake_max = $(if ($WakeMax -gt 0) { $WakeMax } else { 3 }); wake_total_max = $(if ($WakeTotalMax -gt 0) { $WakeTotalMax } else { 6 }) }
        ref_roots      = $roots
        state          = "running"
        concluded      = $null
        notes          = if ([string]::IsNullOrWhiteSpace($Notes)) { "" } else { $Notes }
        domain         = $domain
        gates          = if ($GateMode) { @{ r1_settle = $GateMode; r4_conclude = $GateMode } } else { $null }
        coverage_tolerance_s = if ($CoverageToleranceS -gt 0) { $CoverageToleranceS } else { 0 }
        shape          = $Shape
    }

    $tree = [ordered]@{
        format_version = 1
        run_id         = $RunId
        goal           = $Goal
        updated_at     = $now
        nodes          = @(
            [ordered]@{
                id              = "n1"
                parent          = $null
                title           = $rootTitle
                task            = $rootTask
                type            = $goalRootType
                role            = $null
                falsification_duty = $null
                depends_on      = @()
                ref             = $null
                status          = "pending"
                created_round   = 0
                claimed_by      = $null
                claimed_at      = $null
                steal_count     = 0
                reported_at     = $null
                settled_at      = $null
                settled_note    = $null
                pruned_at       = $null
                pruned_reason   = $null
                last_verdict    = $null
                last_confidence = $null
                wake_count      = 0
                wake_max        = $null
                duty            = $null
                ledger_refs     = @()
                note            = $null
                children        = @()
            }
        )
    }

    # atomic create: manifest.json via CreateNew prevents concurrent double-start
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    New-Item -ItemType Directory -Path (Get-StateDir $runDir) -Force | Out-Null
    New-Item -ItemType Directory -Path (Get-ReportDir $runDir) -Force | Out-Null
    New-Item -ItemType Directory -Path (Get-RoundsDir $runDir) -Force | Out-Null
    $manifestPath = Get-ManifestPath $runDir
    try {
        $fs = [System.IO.File]::Open($manifestPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $bytes = $script:Utf8NoBom.GetBytes((ConvertTo-Json $manifest -Depth 8))
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.Close()
    }
    catch [System.IO.IOException] {
        Write-ErrorResult "RUN_EXISTS" "Goal tree run already exists (manifest.json race-lost): .rdd/goal-trees/$RunId" 1
    }
    Write-TreeFile $RunDir $tree
    [System.IO.File]::WriteAllText((Get-LedgerPath $runDir), "", $script:Utf8NoBom)
    [System.IO.File]::WriteAllText((Get-RoundLogPath $runDir), "", $script:Utf8NoBom)

    # --- dsh session binding (additive sidecar; the DSH GoalTreeBar uses it to
    #     route worker-report callbacks back to the Planner session's inbox).
    #     Absent outside dsh shells (plain CLI usage writes dsh_session_id=null).
    $plannerRecord = [ordered]@{
        format_version = 1
        run_id         = $RunId
        dsh_session_id = if ([string]::IsNullOrWhiteSpace($env:DSH_SESSION_ID)) { $null } else { [string]$env:DSH_SESSION_ID }
        worker_label   = if ([string]::IsNullOrWhiteSpace($CreatedBy)) { $null } else { [string]$CreatedBy }
        recorded_at    = $now
    }
    [System.IO.File]::WriteAllText((Join-Path (Get-StateDir $runDir) "planner.json"), (ConvertTo-Json $plannerRecord -Depth 4), $script:Utf8NoBom)

    return @{
        success = $true
        data    = @{
            started   = $true
            run_id    = $RunId
            directory = ".rdd/goal-trees/$RunId"
            root_node = "n1"
            root_type = $goalRootType
            budget    = $manifest.budget
            ref_roots = $roots
            state     = "running"
            domain    = $domain
            gates     = $manifest.gates
            coverage_tolerance_s = $manifest.coverage_tolerance_s
            next_step = "goal-tree.cmd -Command round-start -RunId $RunId"
        }
    }
}

# === Command: graft ===

function Read-GraftTasks {
    # Task payload ingestion: -TasksFile wins over inline -Tasks (both carry the
    # same JSON array). Returns the parsed array (a single task collapses to one
    # element; every consumer iterates with foreach / @()).
    param([string]$TasksFile, [string]$Tasks, [string]$RepoRoot)

    $tasksJson = $null
    if (-not [string]::IsNullOrWhiteSpace($TasksFile)) {
        $tf = $TasksFile
        if (-not [System.IO.Path]::IsPathRooted($tf)) { $tf = Join-Path $RepoRoot $tf }
        if (-not (Test-Path -LiteralPath $tf -PathType Leaf)) { Write-ErrorResult "TASKS_FILE_NOT_FOUND" "Tasks file not found: $tf" 1 }
        $tasksJson = [System.IO.File]::ReadAllText($tf, [System.Text.Encoding]::UTF8)
    }
    else {
        $tasksJson = $Tasks
    }
    if ([string]::IsNullOrWhiteSpace($tasksJson)) { Write-ErrorResult "MISSING_TASKS" "-Tasks (inline JSON array) or -TasksFile is required" 1 }
    $inputTasks = ConvertFrom-Json $tasksJson
    if ($inputTasks -isnot [array]) { $inputTasks = @($inputTasks) }
    if ($inputTasks.Count -eq 0) { Write-ErrorResult "EMPTY_TASKS" "Graft batch is empty" 1 }
    return $inputTasks
}

function Assert-GraftTaskPayload {
    # ONE task's structural contract, checked before the run lock is taken:
    # title/task body, the engine-generic role id format (kebab-case, vocabulary
    # authority = references/investigation-roles.md), the ref pointer length and
    # depends_on node-id shape, the type=goal refusal, the probe falsification
    # obligation (task-dispatch-guide R5) and the sweep coverage manifest (R1).
    param($Task)

    if ([string]::IsNullOrWhiteSpace([string]$Task.title)) { Write-ErrorResult "INVALID_TASK" "Every grafted task requires a non-empty title" 1 }
    if ([string]::IsNullOrWhiteSpace([string]$Task.task)) { Write-ErrorResult "INVALID_TASK" "Every grafted task requires a non-empty task body (title: $($Task.title))" 1 }
    $tRole = ''
    if ($null -ne $Task.PSObject.Properties['role'] -and $null -ne $Task.role) { $tRole = [string]$Task.role }
    if ($tRole.Trim() -ne '') {
        if ($tRole.Length -gt 64 -or $tRole -CNotMatch '^[a-z0-9]+(-[a-z0-9]+)*$') {
            Write-ErrorResult "ROLE_INVALID" "task '$($Task.title)' role '$tRole' must be kebab-case ^[a-z0-9]+(-[a-z0-9]+)*$ and <=64 chars (the engine checks format only — role vocabulary is defined by the role cards, not validated here)" 1
        }
    }
    $tRef = ''
    if ($null -ne $Task.PSObject.Properties['ref'] -and $null -ne $Task.ref) { $tRef = [string]$Task.ref }
    if ($tRef.Length -gt 128) {
        Write-ErrorResult "REF_TOO_LONG" "task '$($Task.title)' ref exceeds 128 chars (got $($tRef.Length)); ref is an opaque pointer, keep it short" 1
    }
    if ($null -ne $Task.PSObject.Properties['depends_on'] -and $null -ne $Task.depends_on) {
        foreach ($d in @(ConvertTo-NodeIdList $Task.depends_on)) {
            if ($d -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
                Write-ErrorResult "DEP_TARGET_INVALID" "task '$($Task.title)' depends_on entry '$d' is not a valid node id" 1
            }
        }
    }
    $tType = if ($null -ne $Task.PSObject.Properties['type']) { [string]$Task.type } else { '' }
    if ($tType -eq 'goal') {
        Write-ErrorResult "GOAL_GRAFT_FORBIDDEN" "task '$($Task.title)' declares type=goal; the goal root is created only by 'start -GoalRoot' (unclaimable conclude anchor) and can never be a graft payload" 1
    }
    if ($tType -eq 'probe') {
        $tDuty = ''
        if ($null -ne $Task.PSObject.Properties['falsification_duty'] -and $null -ne $Task.falsification_duty) { $tDuty = [string]$Task.falsification_duty }
        if ([string]::IsNullOrWhiteSpace($tDuty)) {
            Write-ErrorResult "GRAFT_FALSIFICATION_REQUIRED" "task '$($Task.title)' declares type=probe; a non-empty falsification_duty is required so the falsification obligation travels with the node and the worker reconciles extras.probe against it (task-dispatch-guide R5). Fix the task and re-graft." 1
        }
    }
    if ($tType -eq 'sweep') {
        if ($null -eq $Task.PSObject.Properties['manifest'] -or $null -eq $Task.manifest) {
            Write-ErrorResult "GRAFT_MANIFEST_REQUIRED" "task '$($Task.title)' declares type=sweep; a manifest {granularity, cells} is required so coverage can be reconciled at settle/conclude (task-dispatch-guide R1)" 1
        }
        $cellProblems = @(Test-CoverageCells $Task.manifest.cells)
        if ($cellProblems.Count -gt 0) { Write-ErrorResult "GRAFT_MANIFEST_INVALID" "task '$($Task.title)' manifest cells invalid: $($cellProblems -join '; ')" 1 }
    }
}

function Get-GraftLayerContext {
    # wake-model shape layering flags (goal-tree-wake-model §3.2; fires only when
    # manifest.shape = 'wake'). The tree is a static WBS: containers (type=sub/
    # accept) are the planner-owned WBS layer, role slots hang off containers and
    # are engine-materialized — the planner grafts containers only, the bridge
    # materializes slots. A pm slot is the one slot allowed at the goal root (the
    # 分解者 worker of a bridge run). Legacy runs (shape absent / 'legacy') keep
    # the free-form graft semantics byte-for-byte.
    param($Manifest, $ParentNode)

    $isRoot = [string]$ParentNode.type -eq 'goal'
    $isContainer = @('sub', 'accept') -contains [string]$ParentNode.type
    return @{
        is_wake_shape       = ((Test-PropPresent $Manifest 'shape') -and [string]$Manifest.shape -eq 'wake')
        parent_is_root      = $isRoot
        parent_is_container = $isContainer
        parent_is_pm_slot   = ($isContainer -eq $false -and $isRoot -eq $false -and [string]$ParentNode.role -eq 'pm')
    }
}

function Assert-WakeGraftLayer {
    # wake-shape payload layering + the dep layer rule, one loop over the batch
    # (containers hang under the goal root / another container / the PM slot and
    # never declare a role; work units hang under containers; wake_max sanity;
    # dependency edges live on the WBS layer only).
    param($Tasks, $Layer, $Tree, [string]$Parent, $CliDeps)

    foreach ($t in $Tasks) {
        $tType = if ($null -ne $t.PSObject.Properties['type']) { [string]$t.type } else { '' }
        $tRole = ''
        if ($null -ne $t.PSObject.Properties['role'] -and $null -ne $t.role) { $tRole = [string]$t.role }
        $tIsContainer = (@('sub', 'accept') -contains $tType)
        $tTitle = [string]$t.title
        if ($tIsContainer) {
            if ($tRole.Trim() -ne '') {
                Write-ErrorResult "GRAFT_LAYER_INVALID" "Container task '$tTitle' (type=$tType) must not declare a role — containers are the unclaimable WBS layer (goal-tree-wake-model §3.1)" 1
            }
            if (-not ($Layer.parent_is_root -or $Layer.parent_is_container -or $Layer.parent_is_pm_slot)) {
                Write-ErrorResult "GRAFT_LAYER_INVALID" "Container task '$tTitle' (type=$tType) may only hang under the goal root, another container, or the PM slot; parent $Parent is none of these" 1
            }
        }
        elseif (-not $Layer.parent_is_container) {
            # work unit (role slot / probe / sweep): lives under a container; the
            # single exception is the PM slot itself, which hangs at the root
            if (-not ($Layer.parent_is_root -and $tRole.Trim() -eq 'pm')) {
                Write-ErrorResult "ROLE_LAYER_LOCKED" "Work task '$tTitle' must hang under a container node (type=sub/accept); the role-slot layer is engine-materialized (goal-tree-wake-model §3.2). Parent $Parent is not a container." 1
            }
        }
        if ($null -ne $t.PSObject.Properties['wake_max'] -and $null -ne $t.wake_max) {
            $wm = 0
            if (-not [int]::TryParse([string]$t.wake_max, [ref]$wm) -or $wm -lt 1 -or $wm -gt 1000) {
                Write-ErrorResult "WAKE_MAX_INVALID" "task '$tTitle' wake_max must be an integer 1..1000" 1
            }
        }
        $tDepsList = @()
        if ($null -ne $t.PSObject.Properties['depends_on'] -and $null -ne $t.depends_on) { $tDepsList = @(ConvertTo-NodeIdList $t.depends_on) }
        foreach ($d in @(($tDepsList + $CliDeps) | Select-Object -Unique)) {
            $depNode = Find-Node $Tree $d
            if ($null -eq $depNode) {
                Write-ErrorResult "DEP_TARGET_NOT_FOUND" "task '$tTitle' depends_on '$d' — node not found in tree" 1
            }
            elseif (-not (@('sub', 'accept') -contains [string]$depNode.type)) {
                Write-ErrorResult "DEP_LAYER_MISMATCH" "task '$tTitle' depends_on '$d' — wake-shape dependency edges live on the WBS layer (type=sub/accept containers only); role-level ordering is derived from the container route" 1
            }
        }
    }
}

function Assert-GraftBudget {
    # 宽度预算只计在途（并发面）子节点: prune 作废该分支并释放宽度, done 同样释放
    # (width-done-release) —— 宽度是并发上限, 不是总量上限: 运行期增员会吃掉颁布时
    # 给验收链预留的槽位, 但 run 收口时全部 done、在途并发面 = 0, 结构收口节点应
    # 立即可挂（挡 done 是把并发上限错用成总量上限）。
    param($Manifest, $Tree, $ParentNode, [int]$Incoming, [string]$Parent)

    $activeChildren = 0
    foreach ($cid in @($ParentNode.children)) {
        $cnode = Find-Node $Tree ([string]$cid)
        if ($null -ne $cnode -and @('pending', 'claimed', 'reported') -contains [string]$cnode.status) { $activeChildren++ }
    }
    if (($activeChildren + $Incoming) -gt [int]$Manifest.budget.node_width) {
        Write-ErrorResult "WIDTH_EXCEEDED" "Graft would exceed node_width $($Manifest.budget.node_width): parent $Parent has $activeChildren in-flight children (pending/claimed/reported; done/pruned release their slots), incoming $Incoming" 1
    }
    if ((@($Tree.nodes).Count + $Incoming) -gt [int]$Manifest.budget.max_nodes) {
        Write-ErrorResult "NODES_EXCEEDED" "Graft would exceed max_nodes $($Manifest.budget.max_nodes): tree already has $(@($Tree.nodes).Count) nodes, incoming $Incoming. Consider concluding with budget_exhausted." 1
    }
}

function Get-GraftTaskFields {
    # Per-task derived fields, CLI-level defaults folded in (per-task
    # depends_on / ref win when present), plus the wake-model fields: the payload
    # wake_max is the ONLY thing stamped at graft time (a per-node override — the
    # run default resolves at runtime so 'budget -SetWakeMax' raises reach every
    # unpinned slot); contexts carry neither quota nor duty.
    param($Task, $CliDeps, $CliRef, [bool]$IsWakeShape)

    $role = ''
    if ($null -ne $Task.PSObject.Properties['role'] -and $null -ne $Task.role) { $role = [string]$Task.role }
    $gType = if ($null -ne $Task.PSObject.Properties['type']) { [string]$Task.type } else { '' }
    $falsificationDuty = ''
    if ($gType -eq 'probe' -and $null -ne $Task.PSObject.Properties['falsification_duty'] -and $null -ne $Task.falsification_duty) { $falsificationDuty = [string]$Task.falsification_duty }
    $deps = @($CliDeps)
    if ($null -ne $Task.PSObject.Properties['depends_on'] -and $null -ne $Task.depends_on) { $deps = @(ConvertTo-NodeIdList $Task.depends_on) }
    $ref = $CliRef
    if ($null -ne $Task.PSObject.Properties['ref'] -and $null -ne $Task.ref -and -not [string]::IsNullOrWhiteSpace([string]$Task.ref)) { $ref = ([string]$Task.ref).Trim() }
    $wakeMax = $null
    $nodeDuty = $null
    $isContainer = (@('sub', 'accept') -contains $gType)
    if ($IsWakeShape -and -not $isContainer) {
        if ($null -ne $Task.PSObject.Properties['wake_max'] -and $null -ne $Task.wake_max) { $wakeMax = [int]$Task.wake_max }
        if ($null -ne $Task.PSObject.Properties['duty'] -and $null -ne $Task.duty -and -not [string]::IsNullOrWhiteSpace([string]$Task.duty)) { $nodeDuty = ([string]$Task.duty).Trim() }
        # role-label fallback（写时规范化）: 显式 duty 缺省而 role 非空时补 duty =
        # role.ToLower()——与桥接自动槽 graft 时的规则对齐, 使插件显示层的
        # duty → role 回退只兜存量节点; 容器是结构层, 永不带 duty。
        if ($null -eq $nodeDuty -and -not [string]::IsNullOrWhiteSpace($role)) { $nodeDuty = $role.Trim().ToLower() }
    }
    return [pscustomobject]@{
        role = $role; type = $gType; falsificationDuty = $falsificationDuty; deps = $deps; ref = $ref
        wakeMax = $wakeMax; duty = $nodeDuty
    }
}

function New-GraftNodeRecord {
    # The engine node record for one grafted task (fixed field order — tree.json
    # stays byte-stable). Pure construction: the caller appends it to the tree.
    param($Task, [string]$NewId, [string]$Parent, [int]$Round, $Fields)

    return [ordered]@{
        id              = $NewId
        parent          = $Parent
        title           = [string]$Task.title
        task            = [string]$Task.task
        type            = if ($Fields.type.Trim() -ne '') { $Fields.type.Trim() } else { $null }
        role            = if ($Fields.role.Trim() -ne '') { $Fields.role.Trim() } else { $null }
        falsification_duty = if ($Fields.falsificationDuty.Trim() -ne '') { $Fields.falsificationDuty.Trim() } else { $null }
        depends_on      = @($Fields.deps)
        ref             = $Fields.ref
        status          = "pending"
        created_round   = $Round
        claimed_by      = $null
        claimed_at      = $null
        steal_count     = 0
        reported_at     = $null
        settled_at      = $null
        settled_note    = $null
        pruned_at       = $null
        pruned_reason   = $null
        last_verdict    = $null
        last_confidence = $null
        wake_count      = 0
        wake_max        = $Fields.wakeMax
        duty            = $Fields.duty
        ledger_refs     = @()
        note            = if ($Task.note) { [string]$Task.note } else { $null }
        children        = @()
    }
}

function Write-GraftSweepSidecar {
    # sweep tasks get a frozen coverage sidecar (declared cells, statuses
    # pending; the worker fills it via report). Returns $true when one was
    # written so the caller can report sweep_manifests.
    param($Task, [string]$NewId, [string]$RunDir)

    $tType = if ($null -ne $Task.PSObject.Properties['type']) { [string]$Task.type } else { '' }
    if ($tType -ne 'sweep') { return $false }
    $granularity = @{}
    if ($null -ne $Task.manifest.PSObject.Properties['granularity'] -and $null -ne $Task.manifest.granularity) {
        $granularity = Convert-PSObjectToHashtable $Task.manifest.granularity
    }
    $cells = @()
    foreach ($c in @($Task.manifest.cells)) {
        $ivArr = @($c.interval)
        $cells += [ordered]@{
            id        = [string]$c.id
            interval  = @([string]$ivArr[0], [string]$ivArr[1])
            modality  = if ($null -ne $c.PSObject.Properties['modality']) { [string]$c.modality } else { '' }
            scope     = @(Convert-ToSafeArray $c.scope)
        }
    }
    $sidecar = [ordered]@{
        manifest_version = 1
        node_id          = $NewId
        run_id           = $RunId
        type             = 'sweep'
        declared         = [ordered]@{
            domain_ref  = 'run'
            granularity = $granularity
            cells       = $cells
        }
        filled     = @{}
        updated_at = Get-UtcNowIso
    }
    $null = Write-NodeManifest $RunDir $sidecar
    return $true
}

function Assert-GraftDependencyGraph {
    # dependency graph mechanical validation (whole resulting tree, atomic
    # reject). goal nodes never participate in depends_on (goal-tree-goal-root —
    # catches both per-task payloads and the CLI -DependsOn default, existing
    # targets included).
    param($Tree)

    $edgeMap = Get-TreeEdgeMap $Tree
    $depProblems = @(Test-DependencyGraph $edgeMap)
    if ($depProblems.Count -gt 0) {
        Write-ErrorResult "DEP_GRAPH_INVALID" "graft rejected (nothing written): $($depProblems -join '; ')" 1
    }
    $goalDepProblems = @(Test-GoalDepExclusivity $Tree)
    if ($goalDepProblems.Count -gt 0) {
        Write-ErrorResult "DEP_GOAL_FORBIDDEN" "graft rejected (nothing written): $($goalDepProblems -join '; ')" 1
    }
}

function New-GraftResponseData {
    # The graft response payload: the created nodes (a light projection — duty /
    # wake fields stay tree-side) plus the batch census the planner reads.
    param($Created, [int]$Round, $Tree, $Manifest, [int]$SweepManifestCount, $LockInfo)

    return @{
        run_id     = $RunId
        grafted    = @($Created | ForEach-Object { @{ id = $_.id; title = $_.title; parent = $_.parent; status = $_.status; type = $_.type; role = $_.role; depends_on = @($_.depends_on); ref = $_.ref } })
        count      = $Created.Count
        round      = $Round
        nodes_used = "$(@($Tree.nodes).Count)/$($Manifest.budget.max_nodes)"
        sweep_manifests = $SweepManifestCount
        lock       = $LockInfo
    }
}

function Invoke-Graft {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($Parent)) { Write-ErrorResult "MISSING_PARENT" "-Parent (parent node id) is required" 1 }

    $inputTasks = Read-GraftTasks -TasksFile $TasksFile -Tasks $Tasks -RepoRoot $repoRoot
    foreach ($t in $inputTasks) { Assert-GraftTaskPayload $t }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        Assert-OpenRound $roundState

        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $parentNode = Find-Node $Tree $Parent
        if ($null -eq $parentNode) { Write-ErrorResult "NODE_NOT_FOUND" "Parent node not found: $Parent" 2 }
        if ($parentNode.status -eq "pruned") { Write-ErrorResult "PARENT_PRUNED" "Parent $Parent is pruned; grafting onto a pruned subtree is not allowed" 1 }

        # CLI-level defaults (per-task depends_on / ref win when present)
        $cliDeps = @(ConvertTo-NodeIdList $DependsOn)
        $cliRef = if ([string]::IsNullOrWhiteSpace($Ref)) { $null } else { $Ref.Trim() }

        $layer = Get-GraftLayerContext -Manifest $manifest -ParentNode $parentNode
        if ($layer.is_wake_shape) { Assert-WakeGraftLayer -Tasks $inputTasks -Layer $layer -Tree $tree -Parent $Parent -CliDeps $cliDeps }
        Assert-GraftBudget -Manifest $manifest -Tree $tree -ParentNode $parentNode -Incoming (@($inputTasks).Count) -Parent $Parent

        $created = @()
        $sweepManifestCount = 0
        $graftedDeps = @()   # @{ node; target } pairs for the deps audit log
        $round = [int]$roundState.open_round
        foreach ($t in $inputTasks) {
            $newId = Get-NextNodeId $tree
            $fields = Get-GraftTaskFields -Task $t -CliDeps $cliDeps -CliRef $cliRef -IsWakeShape ([bool]$layer.is_wake_shape)
            $node = New-GraftNodeRecord -Task $t -NewId $newId -Parent $Parent -Round $round -Fields $fields
            $tree.nodes += ,$node
            $parentNode.children = @($parentNode.children) + $newId
            $created += $node
            foreach ($dep in @($fields.deps)) { $graftedDeps += @{ node = $newId; target = $dep } }
            if (Write-GraftSweepSidecar -Task $t -NewId $newId -RunDir $RunDir) { $sweepManifestCount++ }
        }

        Assert-GraftDependencyGraph -Tree $tree

        Write-TreeFile $RunDir $tree

        foreach ($pair in $graftedDeps) {
            Add-DepsLogLine $RunDir "dep-add" $pair.node $pair.target $round
        }

        return @{
            success = $true
            data    = (New-GraftResponseData -Created $created -Round $round -Tree $tree -Manifest $manifest -SweepManifestCount $sweepManifestCount -LockInfo $lockInfo)
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: prune ===

# ----------------------------------------------------------------------------
# prune 的 claimed 节点活性门（planner-reconcile-throttle 同族机械门）：剪枝不
# 打断 worker——对 claimed 节点 prune + 重挂 = 双 worker 并行同一任务（n49→n52
# 事故）。门语义与 reclaim 家族（delivery-bridge Test-ReclaimLiveness）同形：
#   alive            → PRUNE_TARGET_ALIVE 硬拒（等 report，处置走 reclaim）
#   unknown + 未过阈 → PRUNE_UNPROVEN_DEAD 拒（超时标记 ≠ 死亡证明）
#   unknown + 过阈值 → 需 -UserVerdict 用户裁决原文（时间阈值永远不构成放行）
# pending/reported/done 节点的 prune 不受影响（证伪/放弃/裁定是正常用途）。
# ----------------------------------------------------------------------------

$script:PruneClaimThresholdMinutes = 60

function Get-TreeClaimLiveness {
    # 轻量探针（与 delivery-bridge Get-ClaimLiveness 同源同语义）：claims 边车的
    # dsh_session_id → 插件 liveness 端点（DSH_WEB_URL）。无绑定 / 非 dsh shell /
    # 端点不可达 → unknown（降级不阻断——门对 unknown 有自己的保守路径）。
    param([string]$RunDirText, [string]$NodeIdText)
    $claimsPath = Join-Path (Join-Path $RunDirText "state") ("claims\$NodeIdText.json")
    $sessionId = $null
    if (Test-Path -LiteralPath $claimsPath -PathType Leaf) {
        try {
            $claim = [System.IO.File]::ReadAllText($claimsPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($claim.dsh_session_id) { $sessionId = [string]$claim.dsh_session_id }
        } catch {}
    }
    if ([string]::IsNullOrWhiteSpace($sessionId)) {
        return @{ liveness = "unknown"; session_id = $null; reason = "no dsh session binding on the claim sidecar (CLI claim or legacy run)" }
    }
    if ([string]::IsNullOrWhiteSpace($env:DSH_WEB_URL)) {
        return @{ liveness = "unknown"; session_id = $sessionId; reason = "not a dsh shell (DSH_WEB_URL absent) — registry unverifiable here" }
    }
    try {
        $url = "$($env:DSH_WEB_URL.TrimEnd('/'))/rdd-goal-tree/liveness?run=$([uri]::EscapeDataString($RunId))&node=$([uri]::EscapeDataString($NodeIdText))"
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 5
        $probe = $resp.Content | ConvertFrom-Json
        $live = "unknown"
        if ($probe.PSObject.Properties['liveness']) { $live = [string]$probe.liveness }
        return @{ liveness = $live; session_id = $sessionId; reason = "plugin liveness endpoint" }
    } catch {
        return @{ liveness = "unknown"; session_id = $sessionId; reason = "liveness endpoint unreachable: $($_.Exception.Message)" }
    }
}

function Assert-PruneClaimGate {
    # 门本体：仅对 claimed 目标生效；返回 $true = 放行（错误路径已 Write-ErrorResult）。
    param($Target)
    if ([string]$Target.status -ne "claimed") { return $true }
    $NodeId = $Target.id
    $live = Get-TreeClaimLiveness $RunDir $NodeId
    if ($live.liveness -eq "alive") {
        Write-ErrorResult "PRUNE_TARGET_ALIVE" "Node $NodeId is claimed by a LIVE session (session_id=$($live.session_id), $($live.reason)). Pruning does not interrupt the worker — prune + re-graft means TWO workers on the same task. Long-running work is not prunable: wait for its report, or recover through the reclaim command family (delivery-bridge reclaim applies the same liveness evidence and repush semantics)." 1
    }
    $ageMin = $null
    if ($Target.claimed_at) {
        try { $ageMin = [int]((Get-Date).ToUniversalTime() - [datetime]::Parse($Target.claimed_at, $null, [System.Globalization.DateTimeStyles]::RoundtripKind)).TotalMinutes } catch {}
    }
    if ($null -eq $ageMin -or $ageMin -lt $script:PruneClaimThresholdMinutes) {
        $shownAge = if ($null -ne $ageMin) { $ageMin } else { "?" }
        Write-ErrorResult "PRUNE_UNPROVEN_DEAD" "Node $NodeId is claimed, its worker liveness is unknown ($($live.reason)), and the claim is only $shownAge min old (< $($script:PruneClaimThresholdMinutes) min threshold). A timeout mark is not proof of death — refusing to prune. Wait for the report, or recover via reclaim." 1
    }
    if ([string]::IsNullOrWhiteSpace($UserVerdict)) {
        Write-ErrorResult "PRUNE_DEATH_UNPROVEN_NEEDS_VERDICT" "Node $NodeId has been claimed for $ageMin min but its worker liveness stays UNPROVABLE ($($live.reason)). Pruning a possibly-live worker creates silent duplicate work. 长任务纪律：等 > 询问用户 > 回收. Present the situation to the user; only their ruling authorizes this prune: goal-tree.cmd -Command prune -RunId $RunId -NodeId $NodeId -Reason <理由> -UserVerdict `"<用户裁决原文>`" (recorded in the prune audit)." 1
    }
    return $true
}

function Invoke-Prune {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($Reason)) { Write-ErrorResult "MISSING_REASON" "-Reason is required (audit trail)" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $target = Find-Node $tree $NodeId
        if ($null -eq $target) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }
        if ($target.status -eq "pruned") { Write-ErrorResult "ALREADY_PRUNED" "Node $NodeId is already pruned" 1 }
        # claimed 节点活性门：见 Assert-PruneClaimGate 头注（n49→n52 双跑事故的根修）
        foreach ($affectedId in (@($NodeId) + @(Get-NodeDescendants $tree $NodeId))) {
            Assert-RddOpen $RunDir $affectedId
            Assert-RddNoFlight $RunDir $affectedId
            $null = Assert-PruneClaimGate (Find-Node $tree $affectedId)
        }
        if (-not [string]::IsNullOrWhiteSpace($UserVerdict)) {
            $Reason = "$Reason（用户裁决：$UserVerdict）"
        }

        $now = Get-UtcNowIso
        $prunedIds = @()
        $target.status = "pruned"
        $target.pruned_at = $now
        $target.pruned_reason = $Reason
        $prunedIds += $target.id

        foreach ($descId in (Get-NodeDescendants $tree $NodeId)) {
            $d = Find-Node $tree $descId
            if ($d.status -ne "pruned") {
                $d.status = "pruned"
                $d.pruned_at = $now
                $d.pruned_reason = "cascade from ${NodeId}: $Reason"
                $prunedIds += $d.id
            }
        }

        Write-TreeFile $RunDir $tree

        return @{
            success = $true
            data    = @{ run_id = $RunId; pruned = $prunedIds; cascade_count = ($prunedIds.Count - 1); reason = $Reason; lock = $lockInfo }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: redo (inplace-redo-session-reuse: reported -> claimed, same holder) ===
#
# The lifecycle exception the PLANNER-side reclaim calls after delivering a redo
# pointer into the ORIGINAL worker session (prompt-first: the bridge prompts,
# then migrates — a crash between the two leaves a retryable reported node, never
# a live session holding a claim lock without instructions). Idempotent: a rerun
# against a node already claimed by the SAME worker is a no-op success (crash-
# window self-heal); done/pruned reject (terminal), other holders reject.
# The claims sidecar's claimed_at is renewed so the 60-min dead-claim clock
# restarts from the new round, while dsh_session_id is preserved verbatim — the
# original session binding is the whole point of in-place redo (a deliberate
# leaf-domain file touched from the structure plane; declared in the design's
# shared-touch list). Ledger gets a type=redo audit entry (node/worker/
# session_id/failure_ref/trigger) — NOT a worker report: the plugin watcher and
# Get-LedgerStats skip type-carrying entries.

function Update-RedoClaimSidecar {
    # redo 的边车刷新（Invoke-Redo 的叶子域步骤）：claimed_at 换新钟，
    # dsh_session_id 原样保留——复用判定的真相源就在这个字段上。
    param([string]$RunDir, [string]$Node, [string]$At)
    $claimsPath = Join-Path (Get-StateDir $RunDir) ("claims\$Node.json")
    $sessionOfClaim = $null
    if (Test-Path -LiteralPath $claimsPath -PathType Leaf) {
        try {
            $claim = [System.IO.File]::ReadAllText($claimsPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($claim.PSObject.Properties['dsh_session_id'] -and $claim.dsh_session_id) { $sessionOfClaim = [string]$claim.dsh_session_id }
            $claim.claimed_at = $At
            $claim | Add-Member NoteProperty claim_id ([guid]::NewGuid().ToString('N')) -Force
            $claim | Add-Member NoteProperty entry_id $null -Force
            $claim | Add-Member NoteProperty requires_token $true -Force
            [System.IO.File]::WriteAllText($claimsPath, (ConvertTo-Json $claim -Depth 4), $script:Utf8NoBom)
        } catch { }
    }
    return $sessionOfClaim
}

function Add-RedoLedgerEntry {
    # redo 的台账审计行（Invoke-Redo 的留痕步骤）：type=redo 的结构化行——
    # 不是 worker 报告；下游消费方按 type 字段跳过（Get-LedgerStats /
    # Write-RoundSnapshot / 插件 parseLedgerEntry）。追加后读回校验。
    # wake 模型字段（goal-tree-wake-model §4.4）：wake=本次进入的唤醒序号，
    # duty=所处职责段——审计等价的数据面。
    param([string]$RunDir, [int]$Round, $Node, [string]$Worker, [string]$At, $SessionId, [string]$FailureRef, [string]$Trigger, [int]$Wake = 0, [string]$Duty = '')
    $entryId = "L$((@(Read-Ledger $RunDir).entries).Count + 1)"
    $entry = [ordered]@{
        entry_id    = $entryId
        type        = "redo"
        round       = $Round
        node_id     = [string]$Node.id
        role        = if ($Node.role) { [string]$Node.role } else { $null }
        worker      = $Worker
        at          = $At
        session_id  = $SessionId
        failure_ref = $FailureRef
        trigger     = if ([string]::IsNullOrWhiteSpace($Trigger)) { $null } else { $Trigger }
        wake        = $Wake
        duty        = if ([string]::IsNullOrWhiteSpace($Duty)) { $null } else { $Duty }
    }
    $line = ConvertTo-Json $entry -Depth 8 -Compress
    [System.IO.File]::AppendAllText((Get-LedgerPath $RunDir), $line + "`n", $script:Utf8NoBom)
    $all = @([System.IO.File]::ReadAllLines((Get-LedgerPath $RunDir)) | Where-Object { $_.Trim() -ne "" })
    try { $null = $all[-1] | ConvertFrom-Json } catch { Write-ErrorResult "LEDGER_READBACK_FAILED" "ledger.jsonl last line failed to parse after append" 3 }
}

function Get-EffectiveWakeMax {
    # 配额解析（goal-tree-wake-model §4.2）：节点显式 wake_max 优先，
    # 其次 run 级 budget.wake_max，最后引擎默认 3。
    param($Manifest, $Node)
    if ($null -ne $Node -and $null -ne $Node.wake_max) { return [int]$Node.wake_max }
    if ($null -ne $Manifest -and (Test-PropPresent $Manifest 'budget') -and $null -ne $Manifest.budget -and (Test-PropPresent $Manifest.budget 'wake_max') -and $null -ne $Manifest.budget.wake_max) { return [int]$Manifest.budget.wake_max }
    return 3
}

function Get-NodeSegment {
    # 段号（wake-rotation）：显式 segment 优先，缺失（存量 run）按 1。
    # 段 = 同一 duty 下的一个会话世代；rotate/-Duty 换段时 +1。
    param($Node)
    if ($null -ne $Node -and $null -ne $Node.segment) { return [int]$Node.segment }
    return 1
}

function Get-NodeWakeTotal {
    # 跨段累计唤醒（wake-rotation 二层配额）：单调不减，永不随换段清零。
    # 存量 run 迁移语义：缺失时以现有 wake_count 起算（不洗历史）。
    param($Node)
    if ($null -ne $Node -and $null -ne $Node.wake_total) { return [int]$Node.wake_total }
    if ($null -ne $Node -and $null -ne $Node.wake_count) { return [int]$Node.wake_count }
    return 0
}

function Get-EffectiveWakeTotalMax {
    # 二层配额解析（wake-rotation）：节点显式 wake_total_max 优先，
    # 其次 run 级 budget.wake_total_max，最后引擎默认 6（两段余量）。
    param($Manifest, $Node)
    if ($null -ne $Node -and $null -ne $Node.wake_total_max) { return [int]$Node.wake_total_max }
    if ($null -ne $Manifest -and (Test-PropPresent $Manifest 'budget') -and $null -ne $Manifest.budget -and (Test-PropPresent $Manifest.budget 'wake_total_max') -and $null -ne $Manifest.budget.wake_total_max) { return [int]$Manifest.budget.wake_total_max }
    return 6
}

function Get-WakeAdjudicationRefusal {
    # 二层触顶的拒绝文本（wake-rotation）：段满轮换（自动、零人工），
    # 总量触顶才是真裁定点——两个独立会话先后失败是需求有问题的硬证据。
    param($Manifest, $Node)
    $dutyText = if ($Node.duty) { " (duty=$($Node.duty))" } else { "" }
    $total = Get-NodeWakeTotal $Node
    $totalMax = Get-EffectiveWakeTotalMax $Manifest $Node
    return "Node $($Node.id)$dutyText has burned its cross-segment wake TOTAL [$total/$totalMax] across " +`
        "$(Get-NodeSegment $Node) segment(s) — multiple independent sessions failed here, which is hard evidence the REQUIREMENT (not the worker) is the problem. " +`
        "This is the adjudication point: (a) escalate to the user with the wake trail, (b) split the requirement and re-plan via PM, " +`
        "(c) explicit debt-pass waiver with user consent, or raise the total with 'goal-tree budget -SetWakeTotalMax <n> -UserVerdict <ruling>' (raise-only, user-approved)."
}

function Get-WakeQuotaRefusal {
    # 段配额拒绝文本（wake-rotation v2）：段满不再是裁决点——下次交接自动
    # 轮换到新同角色会话（上下文新鲜度）。这里只拦"在段外强行进入"。
    param($Node, [int]$WakeMax)
    $dutyText = if ($Node.duty) { " (duty=$($Node.duty))" } else { "" }
    return "Node $($Node.id)$dutyText has burned its segment wake quota [$([int]$Node.wake_count)/$WakeMax] — every wake counts against the segment, regardless of mode. Segment exhaustion is a ROTATION point, not a stop: the next handoff auto-dispatches a fresh same-role session (wake-rotation). For a manual continuation use 'rotate' (reopen the segment, fresh session) or redo/reset -Duty <new> (new duty segment); raising the ceiling needs 'budget -SetWakeMax <n> -UserVerdict <ruling>' (raise-only, user-approved)."
}

function Invoke-Redo {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($Worker)) { Write-ErrorResult "MISSING_WORKER" "-Worker (the current claim holder) is required" 1 }
    if ([string]::IsNullOrWhiteSpace($FailureRef)) { Write-ErrorResult "MISSING_FAILURE_REF" "-FailureRef is required (audit trail: the rejection's failure list reference — a redo without one makes the worker guess)" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        $round = [int]$roundState.open_round
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $target = Find-Node $tree $NodeId
        if ($null -eq $target) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }

        if ($target.status -eq "claimed") {
            if ([string]$target.claimed_by -eq $Worker) {
                return @{
                    success = $true
                    data    = @{ run_id = $RunId; node_id = $NodeId; status = "claimed"; idempotent_noop = $true; worker = $Worker; failure_ref = $FailureRef; lock = $lockInfo }
                }
            }
            Write-ErrorResult "REDO_OWNER_MISMATCH" "Node $NodeId is claimed by '$($target.claimed_by)', not '$Worker'. redo returns a reported node to its ORIGINAL holder only (in-place same-session redo); use the leaf claim -Steal channel for ownership changes." 1
        }
        if ($target.status -ne "reported") {
            Write-ErrorResult "REDO_REQUIRES_REPORTED" "Node $NodeId is '$($target.status)'; redo only returns reported nodes to claimed (pending -> claim instead; pruned is terminal; for done nodes use 'reset' — the wake-model rollback primitive that returns the node to pending without deleting it)." 1
        }

        # --- duty segment switch FIRST (§4.2): a NEW duty restarts segment
        #     accounting, so the quota gate below judges the FRESH segment —
        #     switching onto a new duty is the model's intended continuation,
        #     not a violation of the exhausted one (wake-rotation: the switch
        #     bumps the segment counter; wake_total stays monotonic).
        $dutySwitched = $false
        if (-not [string]::IsNullOrWhiteSpace($Duty)) {
            if ([string]$target.duty -ne $Duty.Trim()) {
                $target.duty = $Duty.Trim()
                $target.segment = (Get-NodeSegment $target) + 1
                $target.wake_count = 0
                $target.wake_total = Get-NodeWakeTotal $target
                $dutySwitched = $true
            }
        }
        else {
            # 物化迁移（wake-rotation）：旧节点首次触碰时补齐段字段。
            $target.segment = Get-NodeSegment $target
            $target.wake_total = Get-NodeWakeTotal $target
        }
        # --- two-tier wake gate (wake-rotation): redo IS a wake. The segment
        #     ceiling rotates at handoff (push gate / rotate cmd); the
        #     cross-segment TOTAL is the adjudication point and gates EVERY
        #     entry — including this one.
        $target.wake_total = Get-NodeWakeTotal $target
        $totalMax = Get-EffectiveWakeTotalMax $manifest $target
        if ((([int]$target.wake_total) + 1) -gt $totalMax) {
            Write-ErrorResult "WAKE_TOTAL_EXCEEDED" (Get-WakeAdjudicationRefusal $manifest $target) 1
        }
        # --- wake quota gate (goal-tree-wake-model §4.2): this redo IS a wake ---
        $wakeMax = Get-EffectiveWakeMax $manifest $target
        if (([int]$target.wake_count + 1) -gt $wakeMax) {
            Write-ErrorResult "WAKE_QUOTA_EXCEEDED" (Get-WakeQuotaRefusal $target $wakeMax) 1
        }
        $target.wake_count = [int]$target.wake_count + 1
        $target.wake_total = [int]$target.wake_total + 1
        $newWake = [int]$target.wake_count

        # --- migration: reported -> claimed, same holder, fresh clock ---
        $now = Get-UtcNowIso
        $target.status = "claimed"
        $target.reported_at = $null
        $target.claimed_at = $now
        # claimed_by / steal_count stay untouched: same-stage redo is not a steal
        # (the holder never changed; only the round did)

        # --- sidecar refresh (leaf-domain file; see the command header) ---
        $sessionOfClaim = Update-RedoClaimSidecar -RunDir $RunDir -Node $NodeId -At $now

        Write-TreeFile $RunDir $tree

        # --- ledger audit entry (append-only; type=redo — not a worker report) ---
        Add-RedoLedgerEntry -RunDir $RunDir -Round $round -Node $target -Worker $Worker -At $now -SessionId $sessionOfClaim -FailureRef $FailureRef -Trigger $Trigger -Wake $newWake -Duty ([string]$target.duty)

        return @{
            success = $true
            data    = @{ run_id = $RunId; node_id = $NodeId; status = "claimed"; worker = $Worker; claim_id = (Read-RddState "$RunDir/state/claims/$NodeId.json").claim_id; session_id = $sessionOfClaim; failure_ref = $FailureRef; trigger = $Trigger; round = $round; wake = $newWake; wake_max = $wakeMax; duty = $target.duty; duty_switched = $dutySwitched; lock = $lockInfo }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: reset (wake-model rollback primitive — goal-tree-wake-model §4.1) ===
#
# Returns a claimed/reported/done WORK node to pending WITHOUT deleting it: the
# route rolls back, the slot stays. wake_count is preserved (a reset is not a
# wake — the next claim is); an optional -Duty switches the segment and restarts
# segment accounting. Claims sidecar is left in place deliberately: the original
# dsh session binding stays available for the bridge's session-reuse dispatch.
# Idempotent on pending (crash-window self-heal). Containers (sub/accept) and
# the goal root are structure, not work — never resettable.

function Invoke-Reset {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($Reason)) { Write-ErrorResult "MISSING_REASON" "-Reason is required (audit trail)" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        $round = [int]$roundState.open_round
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $target = Find-Node $tree $NodeId
        if ($null -eq $target) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }
        if (@('goal', 'sub', 'accept') -contains [string]$target.type) {
            Write-ErrorResult "CONTAINER_NODE_NOT_RESETTABLE" "Node $NodeId (type=$($target.type)) is structure, not work — containers and the goal root are never reset; reset targets the role-slot layer." 1
        }
        if ($target.status -eq "pruned") {
            Write-ErrorResult "ALREADY_PRUNED" "Node $NodeId is pruned (terminal); a pruned slot is re-planned, not reset." 1
        }
        Assert-RddNoFlight $RunDir $NodeId
        if ($target.status -eq 'claimed' -and !(Test-RddChild)) {
            Write-ErrorResult 'RECOVER_REQUIRED' 'Freeze and confirm the active writer has stopped with recover.' 1
        }
        if ($target.status -eq "pending") {
            return @{
                success = $true
                data    = @{ run_id = $RunId; node_id = $NodeId; status = "pending"; idempotent_noop = $true; reason = $Reason; wake = [int]$target.wake_count; lock = $lockInfo }
            }
        }

        $now = Get-UtcNowIso
        $prevStatus = [string]$target.status
        $prevWorker = [string]$target.claimed_by

        # duty segment switch: new duty => segment accounting restarts (§4.2;
        # wake-rotation: segment++ keeps the lineage honest, wake_total monotonic)
        $dutySwitched = $false
        if (-not [string]::IsNullOrWhiteSpace($Duty) -and [string]$target.duty -ne $Duty.Trim()) {
            $target.duty = $Duty.Trim()
            $target.segment = (Get-NodeSegment $target) + 1
            $target.wake_count = 0
            $target.wake_total = Get-NodeWakeTotal $target
            $dutySwitched = $true
        }

        $target.status = "pending"
        $target.claimed_by = $null
        $target.claimed_at = $null
        $target.reported_at = $null
        $target.settled_at = $null
        $target.settled_note = $null
        $target.last_verdict = $null
        $target.last_confidence = $null
        # rearm-repush（fix b）：pending 世代起点时间戳——桥接推送门用它判定
        # already_pushed 是否过期（重臂后旧 last_ok_at 不得再压住新轮推送）。
        # 只有真实转移落盘（pending 幂等 no-op 在上方提前返回，不刷新），
        # 语义恒为「当前 pending 世代起点」。
        $target.reset_at = $now
        Close-RddDispatch $RunDir $NodeId 'revoked'
        # wake_count / steal_count / ledger_refs stay: history is the node's own.

        Write-TreeFile $RunDir $tree

        # --- ledger audit entry (type=reset — not a worker report) ---
        $entryId = "L$((@(Read-Ledger $RunDir).entries).Count + 1)"
        $entry = [ordered]@{
            entry_id = $entryId
            type     = "reset"
            round    = $round
            node_id  = [string]$target.id
            role     = if ($target.role) { [string]$target.role } else { $null }
            worker   = if ($prevWorker) { $prevWorker } else { $null }
            at       = $now
            reason   = $Reason
            wake     = [int]$target.wake_count
            duty     = if ($target.duty) { [string]$target.duty } else { $null }
            from     = $prevStatus
        }
        $line = ConvertTo-Json $entry -Depth 8 -Compress
        [System.IO.File]::AppendAllText((Get-LedgerPath $RunDir), $line + "`n", $script:Utf8NoBom)

        return @{
            success = $true
            data    = @{ run_id = $RunId; node_id = $NodeId; status = "pending"; from = $prevStatus; worker = $prevWorker; reason = $Reason; wake = [int]$target.wake_count; wake_max = (Get-EffectiveWakeMax $manifest $target); duty = $target.duty; duty_switched = $dutySwitched; lock = $lockInfo }
        }
    }
    finally {
        Exit-RunLock
    }
}

function Invoke-Rotate {
    # === wake-rotation（goal-tree-wake-model §4.2 v2）===
    # 段满轮换：把节点切到新段（segment+1、wake_count 清零、wake_total 保留），
    # 语义 = "换一个新同角色会话承接"——上下文新鲜度轮换，不是需求裁决。
    # 只在交接时刻发生（pending / done）；claimed/reported 是在役/待裁，
    # 绝不强抢（settle 或 reset 先行）。二层总量门在这里强制：总量触顶时
    # 轮换被拒（WAKE_TOTAL_EXCEEDED）——轮换永远不得绕过真裁定点。
    # 自动触发：delivery-bridge push 门在段满时调用（自动派遣零人工）；
    # 手动触发：规划者判定旧会话上下文已毒化时可提前 rotate，不等段满。
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($Reason)) { Write-ErrorResult "MISSING_REASON" "-Reason is required (audit trail: why the session rotates)" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        $round = [int]$roundState.open_round
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $target = Find-Node $tree $NodeId
        if ($null -eq $target) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }
        if (@('goal', 'sub', 'accept') -contains [string]$target.type) {
            Write-ErrorResult "CONTAINER_NODE_NOT_ROTATABLE" "Node $NodeId (type=$($target.type)) is structure, not work — containers and the goal root are never rotated; rotation targets the role-slot layer." 1
        }
        if ($target.status -eq "pruned") {
            Write-ErrorResult "ALREADY_PRUNED" "Node $NodeId is pruned (terminal); a pruned slot is re-planned, not rotated." 1
        }
        if (@('claimed', 'reported') -contains [string]$target.status) {
            Write-ErrorResult "ROTATE_NOT_AT_HANDOFF" "Node $NodeId is '$($target.status)' — rotation happens at handoff only (never mid-claim): settle the report or reset the claim first, then rotate." 1
        }
        Assert-RddNoFlight $RunDir $NodeId
        # pending 是幂等重入（已是交接态）；done 需要按 reset 语义先重开。
        # 二层总量门（权威判定在锁内）：+1 预留新段首唤，触顶即拒。
        $wakeTotal = Get-NodeWakeTotal $target
        $totalMax = Get-EffectiveWakeTotalMax $manifest $target
        if (($wakeTotal + 1) -gt $totalMax) {
            Write-ErrorResult "WAKE_TOTAL_EXCEEDED" (Get-WakeAdjudicationRefusal $manifest $target) 1
        }

        $now = Get-UtcNowIso
        $prevStatus = [string]$target.status
        $prevWorker = [string]$target.claimed_by
        $prevSegment = Get-NodeSegment $target

        if ($prevStatus -eq "done") {
            # done → pending 重开（同 reset 的字段清理；段史与计数按轮换语义走）
            $target.status = "pending"
            $target.claimed_by = $null
            $target.claimed_at = $null
            $target.reported_at = $null
            $target.settled_at = $null
            $target.settled_note = $null
            $target.last_verdict = $null
            $target.last_confidence = $null
            # rearm-repush（fix b）：rotate 的 done→pending 重开同样记 pending 世代
            # 起点（rotate 尾随即强制新会话推送；此戳让崩溃窗口后的补扫也能
            # 识别过期的 already_pushed）。
            $target.reset_at = $now
        }
        # 段切换：新世代会话，段内计数重开，跨段总量与 steal_count/ledger_refs 保留。
        $target.segment = $prevSegment + 1
        $target.wake_count = 0
        $target.wake_total = $wakeTotal

        Write-TreeFile $RunDir $tree

        # --- ledger audit entry (type=rotate — not a worker report) ---
        $entryId = "L$((@(Read-Ledger $RunDir).entries).Count + 1)"
        $entry = [ordered]@{
            entry_id     = $entryId
            type         = "rotate"
            round        = $round
            node_id      = [string]$target.id
            role         = if ($target.role) { [string]$target.role } else { $null }
            worker       = if ($prevWorker) { $prevWorker } else { $null }
            at           = $now
            reason       = $Reason
            wake         = [int]$target.wake_count
            wake_total   = $wakeTotal
            duty         = if ($target.duty) { [string]$target.duty } else { $null }
            from_segment = $prevSegment
            to_segment   = [int]$target.segment
            from         = $prevStatus
        }
        $line = ConvertTo-Json $entry -Depth 8 -Compress
        [System.IO.File]::AppendAllText((Get-LedgerPath $RunDir), $line + "`n", $script:Utf8NoBom)

        return @{
            success = $true
            data    = @{
                run_id       = $RunId
                node_id      = $NodeId
                status       = "pending"
                from         = $prevStatus
                worker       = $prevWorker
                reason       = $Reason
                segment      = [int]$target.segment
                from_segment = $prevSegment
                wake         = [int]$target.wake_count
                wake_total   = $wakeTotal
                wake_max     = (Get-EffectiveWakeMax $manifest $target)
                wake_total_max = (Get-EffectiveWakeTotalMax $manifest $target)
                duty         = $target.duty
                lock         = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: settle ===

function Invoke-Settle {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $target = Find-Node $tree $NodeId
        if ($null -eq $target) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }
        if ($target.status -ne "reported") {
            Write-ErrorResult "SETTLE_REQUIRES_REPORTED" "Node $NodeId is '$($target.status)'; settle only accepts reported nodes (pending → claim → reported → done). Use prune or re-dispatch instead." 1
        }

        # --- R1 gate (task-dispatch-guide): coverage manifest completeness ---
        # no sidecar -> legacy fail-open (no behavior change for pre-gate runs)
        $r1Warn = $null
        $sidecar = Read-NodeManifest $RunDir $NodeId
        if ($null -ne $sidecar) {
            $pendingCells = @(Get-ManifestPendingCells $sidecar)
            if ($pendingCells.Count -gt 0) {
                $detail = "coverage cells pending: $($pendingCells -join ', ')"
                $mode = Resolve-GateMode $manifest 'r1_settle'
                if ($mode -eq 'enforce') {
                    Write-ErrorResult "SETTLE_MANIFEST_INCOMPLETE" "Node $NodeId $detail. Fill every cell (found/clean/escalated) via goal-tree-leaf report extras.manifest, or prune/re-dispatch the node." 1
                }
                $r1Warn = "[R1-WARN] $detail"
            }
        }

        $target.status = "done"
        $target.settled_at = Get-UtcNowIso
        $finalNote = @()
        if (-not [string]::IsNullOrWhiteSpace($Note)) { $finalNote += $Note }
        if ($r1Warn) { $finalNote += $r1Warn }
        $target.settled_note = if ($finalNote.Count -gt 0) { $finalNote -join " | " } else { $null }

        Write-TreeFile $RunDir $tree

        return @{
            success = $true
            data    = @{ run_id = $RunId; node_id = $NodeId; status = "done"; ledger_refs = @($target.ledger_refs); settled_note = $target.settled_note; r1_warning = $r1Warn; lock = $lockInfo }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: round-start / round-end ===

function Invoke-RoundStart {
    param([string]$RunDir)

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        if ($roundState.open_round -ne 0) {
            Write-ErrorResult "ROUND_ALREADY_OPEN" "Round $($roundState.open_round) is already open (started $($roundState.open_started_at)). Run 'round-end' first." 1
        }
        $next = [int]$roundState.last_round + 1
        if ($next -gt [int]$manifest.budget.max_rounds) {
            Write-ErrorResult "ROUNDS_EXCEEDED" "Next round $next would exceed max_rounds $($manifest.budget.max_rounds). Conclude with budget_exhausted." 1
        }

        $now = Get-UtcNowIso
        Add-RoundLogLine $RunDir @{ event = "round-start"; round = $next; started_at = $now; note = $Note }

        return @{
            success = $true
            data    = @{ run_id = $RunId; round = $next; started_at = $now; rounds_used = "$next/$($manifest.budget.max_rounds)"; lock = $lockInfo }
        }
    }
    finally {
        Exit-RunLock
    }
}

function Invoke-RoundEnd {
    param([string]$RunDir, [bool]$Auto = $false, $AutoStartedAt = $null)

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        if ($roundState.open_round -eq 0) {
            Write-ErrorResult "NO_OPEN_ROUND" "No open round to end." 1
        }
        $round = [int]$roundState.open_round
        $startedAt = if ($AutoStartedAt) { [string]$AutoStartedAt } else { [string]$roundState.open_started_at }
        $endedAt = Get-UtcNowIso

        # render the snapshot BEFORE appending the round-end line: a render
        # failure leaves the round open (retry-able) instead of ended-without-snapshot
        $readBack = Read-TreeEditable $RunDir
        $snapshotPath = Write-RoundSnapshot $RunDir $manifest $readBack.tree $round $startedAt $endedAt $Summary $Decision $Auto
        Add-RoundLogLine $RunDir @{ event = "round-end"; round = $round; ended_at = $endedAt; summary = $Summary; decision = $Decision; auto = $Auto }

        return @{
            success = $true
            data    = @{
                run_id        = $RunId
                round         = $round
                ended_at      = $endedAt
                auto          = $Auto
                snapshot      = ".rdd/goal-trees/$RunId/report/rounds/$(Split-Path $snapshotPath -Leaf)"
                next_round    = ($round + 1)
                budget_hint   = $(if (($round + 1) -gt [int]$manifest.budget.max_rounds) { "max_rounds reached — conclude (budget_exhausted) when appropriate" } else { "round-start to continue" })
                lock          = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: signoff (conclude-signoff) ======================================
# The conclusion sign-off valve. `conclude` is irreversible (manifest.state =
# concluded, no reopen), so the terminal transition requires the USER's verdict,
# bound to the content the user actually reviewed (canonical digest):
#   prepare -> prints digest + 8-hex short code
#   sign    -> records the user's verbatim verdict against that digest
#   conclude-> refuses without a matching, unconsumed record
# The planner may run these commands, but it cannot conjure the user's words:
# the short code ties the signature to the exact current content, so any later
# change (acceptance report edit, task flip, stage/review state, node status)
# invalidates it (SIGNOFF_STALE) and forces a fresh round of user review.

function Get-SignoffContext {
    # Resolve scope (tree | bridge), archive path, digest and artifact path for
    # one run. Returns @{ ok; scope; archive; digest; path } or @{ ok=$false;
    # code; message } when the lib is missing / state unreadable.
    param([string]$RunDir)
    if (-not $script:SignoffLibLoaded) {
        return @{ ok = $false; code = 'SIGNOFF_LIB_UNAVAILABLE'; message = "签字库不可用（scripts/lib/signoff.ps1 缺失）：结案签字是硬门，安装不完整时拒绝签发/结案。重新安装引擎后再试。" }
    }
    $scope = Get-SignoffScope $RunDir
    $archivePath = if ($scope -eq 'bridge') { Get-SignoffArchivePath $RunDir } else { $null }
    if ($scope -eq 'bridge' -and [string]::IsNullOrWhiteSpace($archivePath)) {
        return @{ ok = $false; code = 'SIGNOFF_ARCHIVE_UNRESOLVED'; message = "bridge.json 的 archive 缺失/不可读：桥接 run 的签字无处落盘，结案拒绝。" }
    }
    $digest = Get-SignoffDigest -RunDir $RunDir -Scope $scope -ArchivePath $archivePath
    if ($null -eq $digest) {
        return @{ ok = $false; code = 'SIGNOFF_STATE_UNREADABLE'; message = "无法读取 run 状态（manifest.json / state/tree.json），签字绑定无法计算。" }
    }
    $path = Get-SignoffFilePath -RunDir $RunDir -Scope $scope -ArchivePath $archivePath
    return @{ ok = $true; scope = $scope; archive = $archivePath; digest = $digest; path = $path }
}

function Invoke-Signoff {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($Action)) {
        Write-ErrorResult "MISSING_SIGNOFF_ACTION" "-Action is required: prepare | sign | status" 1
    }
    $ctx = Get-SignoffContext $RunDir
    if (-not $ctx.ok) { Write-ErrorResult $ctx.code $ctx.message 3 }

    switch ($Action) {
        "prepare" {
            return @{
                success = $true
                data    = [ordered]@{
                    run_id       = $RunId
                    scope        = $ctx.scope
                    digest       = $ctx.digest.digest
                    short        = $ctx.digest.short
                    binding      = $ctx.digest.summary
                    signoff_file = $ctx.path
                    next_step    = "把 binding 摘要与短码 $($ctx.digest.short) 呈用户；用户确认后执行 sign -UserVerdict ""<用户原话>"" -Nonce $($ctx.digest.short)，再 conclude。内容一变短码即失效，需重新 prepare。"
                }
            }
        }
        "sign" {
            if ([string]::IsNullOrWhiteSpace($UserVerdict)) {
                Write-ErrorResult "SIGNOFF_VERDICT_MISSING" "签字必须有用户原话：-UserVerdict ""<用户裁决原文>""（规划者不得代签、不得改写）。" 1
            }
            if ([string]::IsNullOrWhiteSpace($Nonce)) {
                Write-ErrorResult "SIGNOFF_NONCE_MISMATCH" "缺少短码：先 signoff -Action prepare 取当前结案内容的 8 位短码，再连同用户原话一起 sign。" 1
            }
            if (-not [string]::Equals($Nonce.Trim(), [string]$ctx.digest.short, [System.StringComparison]::OrdinalIgnoreCase)) {
                Write-ErrorResult "SIGNOFF_NONCE_MISMATCH" "短码与当前结案内容不符（给的是 '$($Nonce.Trim())'，当前是 $($ctx.digest.short)）——你看到的摘要已经过期（验收报告/任务/阶段/节点有变化），重新 prepare 并把新短码呈用户。" 1
            }
            $existing = Read-SignoffRecord $ctx.path
            if ($null -ne $existing -and -not [string]::IsNullOrWhiteSpace([string]$existing.consumed_at)) {
                Write-ErrorResult "SIGNOFF_CONSUMED" "该签字已于 $([string]$existing.consumed_at) 被消费（一次签字只授权一次结案）。" 1
            }
            $history = @()
            if ($null -ne $existing) {
                $history = @($existing.history)
                $history += ,([ordered]@{
                    digest        = [string]$existing.digest
                    nonce         = [string]$existing.nonce
                    verdict       = [string]$existing.verdict
                    signed_at     = [string]$existing.signed_at
                    superseded_at = Get-UtcNowIso
                })
            }
            $now = Get-UtcNowIso
            $record = [ordered]@{
                schema           = 1
                run_id           = $RunId
                scope            = $ctx.scope
                digest           = $ctx.digest.digest
                nonce            = $ctx.digest.short
                verdict          = $UserVerdict
                signer           = 'user'
                signed_at        = $now
                binding          = $ctx.digest.summary
                consumed_at      = $null
                consumed_outcome = $null
                history          = $history
            }
            Write-SignoffRecord -Path $ctx.path -Record $record
            return @{
                success = $true
                data    = [ordered]@{
                    signed       = $true
                    run_id       = $RunId
                    scope        = $ctx.scope
                    digest       = $ctx.digest.digest
                    short        = $ctx.digest.short
                    signoff_file = $ctx.path
                    signed_at    = $now
                    next_step    = "签字已落盘，可以 conclude；结案内容之后再变则该签字失效（SIGNOFF_STALE），需重新呈用户。"
                }
            }
        }
        "status" {
            $rec = Read-SignoffRecord $ctx.path
            $v = Test-SignoffValidity -RunDir $RunDir -Scope $ctx.scope -ArchivePath $ctx.archive -CommandName 'goal-tree' -RunId $RunId
            return @{
                success = $true
                data    = [ordered]@{
                    run_id         = $RunId
                    scope          = $ctx.scope
                    signoff_file   = $ctx.path
                    current_digest = $ctx.digest.digest
                    current_short  = $ctx.digest.short
                    record         = $rec
                    valid          = $v.ok
                    code           = $(if ($v.ok) { $null } else { [string]$v.code })
                    message        = $(if ($v.ok) { $null } else { [string]$v.message })
                }
            }
        }
    }
}

function Test-ConcludeSignoffGate {
    # The conclude gate (called LAST, after every mechanical gate passed: asking
    # the user to sign a state that cannot conclude anyway would be noise).
    param([string]$RunDir)
    if (-not $script:SignoffLibLoaded) {
        return @{ ok = $false; code = 'SIGNOFF_LIB_UNAVAILABLE'; message = "签字库不可用（scripts/lib/signoff.ps1 缺失）：结案是硬门，缺库时拒绝结案。" }
    }
    $ctx = Get-SignoffContext $RunDir
    if (-not $ctx.ok) { return @{ ok = $false; code = $ctx.code; message = $ctx.message } }
    return (Test-SignoffValidity -RunDir $RunDir -Scope $ctx.scope -ArchivePath $ctx.archive -CommandName 'goal-tree' -RunId $RunId)
}

# === Command: conclude ===

function Invoke-Conclude {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($Summary)) { Write-ErrorResult "MISSING_SUMMARY" "-Summary is required (honest closing summary; for budget_exhausted report real best progress)" 1 }
    if ([string]::IsNullOrWhiteSpace($Outcome)) { Write-ErrorResult "MISSING_OUTCOME" "-Outcome achieved|budget_exhausted|space_exhausted is required" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree
        $roundState = Get-RoundState $RunDir

        $anchor = $null
        $r4Warn = $null
        switch ($Outcome) {
            "achieved" {
                if ([string]::IsNullOrWhiteSpace($AnchorNodeId)) {
                    Write-ErrorResult "MISSING_ANCHOR" "-AnchorNodeId is required for outcome=achieved (the done node that proves the goal)" 1
                }
                $anchor = Find-Node $tree $AnchorNodeId
                if ($null -eq $anchor) { Write-ErrorResult "ANCHOR_NOT_FOUND" "Anchor node not found: $AnchorNodeId" 2 }
                if ([string]$anchor.type -eq 'goal') {
                    # goal-root terminal semantics (goal-tree-goal-root): the anchor is the
                    # original-requirement root — never a work node, so "achieved" replaces
                    # "anchor done" with "every direct child (sub-requirement chain head)
                    # reached a terminal state". Wake-model extension (goal-tree-wake-model
                    # §3.4): sub/accept containers are themselves never work — a container
                    # counts as terminal iff its whole subtree is (recursively) done/pruned.
                    # R4 gate below applies unchanged.
                    $nodeById = @{}
                    foreach ($n in $tree.nodes) { $nodeById[$n.id] = $n }
                    $nonTerminal = @()
                    foreach ($cid in @($anchor.children)) {
                        $cnode = Find-Node $tree ([string]$cid)
                        if ($null -eq $cnode) { continue }
                        $terminal = if (@('sub', 'accept') -contains [string]$cnode.type) { Test-SubtreeTerminal $tree $cnode $nodeById } else { @('done', 'pruned') -contains [string]$cnode.status }
                        if (-not $terminal) { $nonTerminal += "$($cnode.id)($($cnode.status))" }
                    }
                    if ($nonTerminal.Count -gt 0) {
                        Write-ErrorResult "ANCHOR_NOT_DONE" "Goal anchor $AnchorNodeId requires every direct child in a terminal state (done/pruned; containers count as terminal when their whole subtree is); non-terminal: $($nonTerminal -join ', ')." 1
                    }
                }
                elseif ($anchor.status -ne "done") {
                    Write-ErrorResult "ANCHOR_NOT_DONE" "Anchor $AnchorNodeId is '$($anchor.status)'; achieved requires a settled (done) anchor. settle it first." 1
                }

                # --- R4 gate (task-dispatch-guide): coverage union over the query domain ---
                # no declared domain -> fail-open (generic long-horizon tasks without a temporal scope)
                if ((Test-PropPresent $manifest 'domain') -and $null -ne $manifest.domain) {
                    $tolerance = 0
                    if ((Test-PropPresent $manifest 'coverage_tolerance_s') -and $null -ne $manifest.coverage_tolerance_s) { $tolerance = [int]$manifest.coverage_tolerance_s }
                    $r4 = Get-R4Result $manifest $RunDir $tolerance (Get-PrunedNodeIds $tree)
                    $gapText = ConvertTo-GapText $r4.gaps
                    $unfilledText = (ConvertTo-UnfilledText $r4.unfilled) -join ', '
                    if (@($r4.gaps).Count -gt 0 -or @($r4.unfilled).Count -gt 0) {
                        $detailParts = @()
                        if (@($r4.gaps).Count -gt 0) { $detailParts += "domain gaps: $gapText" }
                        if (@($r4.unfilled).Count -gt 0) { $detailParts += "declared-but-unfilled sweep cells (count as uncovered): $unfilledText" }
                        $detail = $detailParts -join '; '
                        $mode = Resolve-GateMode $manifest 'r4_conclude'
                        if ($mode -eq 'enforce') {
                            Write-ErrorResult "CONCLUDE_COVERAGE_GAPS" "Query domain not fully covered by sweep cells (found/clean): $detail. Declared-but-unfilled cells stay uncovered even when another sweep covers the same interval — fill every declared cell (found/clean/escalated) via report extras.manifest, prune abandoned sweeps, graft sweep nodes for open domain gaps and settle them, or conclude honestly with budget_exhausted/space_exhausted." 1
                        }
                        $r4Warn = "[R4-WARN] $detail"
                    }
                    else { $r4Warn = "covered (sweep manifests: $($r4.sweeps))" }
                }
            }
            "budget_exhausted" {
                $roundsHit = ([int]$roundState.last_round -ge [int]$manifest.budget.max_rounds)
                $nodesHit = (@($tree.nodes).Count -ge [int]$manifest.budget.max_nodes)
                if (-not ($roundsHit -or $nodesHit)) {
                    Write-ErrorResult "BUDGET_NOT_EXHAUSTED" "Budget not exhausted (rounds $($roundState.last_round)/$($manifest.budget.max_rounds), nodes $(@($tree.nodes).Count)/$($manifest.budget.max_nodes)). budget_exhausted must be honest — keep working, or conclude achieved/space_exhausted." 1
                }
            }
            "space_exhausted" {
                $census = Get-TreeCensus $tree
                if (($census.pending.Count + $census.claimed.Count) -gt 0) {
                    Write-ErrorResult "SPACE_NOT_EXHAUSTED" "Task space not exhausted: pending=[$($census.pending -join ',')] claimed=[$($census.claimed -join ',')]. space_exhausted requires a tree with no pending+claimed nodes." 1
                }
            }
        }

        # conclude-signoff (hard valve, conclude-signoff): the irreversible
        # terminal transition requires a USER signature bound to the CURRENT
        # conclusion content. Checked LAST — every mechanical gate above already
        # passed, so the user is only ever asked to sign a concludable state.
        $signoffGate = Test-ConcludeSignoffGate $RunDir
        if (-not $signoffGate.ok) {
            Write-ErrorResult $signoffGate.code $signoffGate.message 1
        }

        # auto-close a hanging round so the two-line scheme stays consistent
        $autoClosed = $false
        if ($roundState.open_round -ne 0) {
            $null = Invoke-RoundEndAuto $RunDir $manifest ("auto round-end by conclude ($Outcome)")
            $autoClosed = $true
        }

        $concludedAt = Get-UtcNowIso
        $manifest.state = "concluded"
        $manifest.concluded = [ordered]@{
            outcome      = $Outcome
            concluded_at = $concludedAt
            anchor_node  = if ($anchor) { $anchor.id } else { $null }
            summary      = $Summary
        }

        # render the final report BEFORE flipping the manifest on disk: a render
        # failure leaves the run retry-able instead of concluded-without-report
        $finalTree = (Read-TreeEditable $RunDir).tree
        $reportPath = Write-FinalReport $RunDir $manifest $finalTree $Outcome $Summary $anchor
        Write-ManifestFile $RunDir $manifest

        # one signature authorizes exactly one conclusion (advisory bookkeeping:
        # the run is already terminal, so a consume-write failure must not turn
        # a finished conclude into an error)
        if (-not [string]::IsNullOrWhiteSpace([string]$signoffGate.signoff_file)) {
            try { $null = Set-SignoffConsumed -Path ([string]$signoffGate.signoff_file) -Outcome $Outcome -At $concludedAt } catch { }
        }

        return @{
            success = $true
            data    = @{
                run_id        = $RunId
                outcome       = $Outcome
                concluded_at  = $concludedAt
                anchor_node   = $(if ($anchor) { $anchor.id } else { $null })
                auto_round_closed = $autoClosed
                r4            = $r4Warn
                final_report  = ".rdd/goal-trees/$RunId/report/final-report.md"
                lock          = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: budget (planner-budget-extend) ===

function Invoke-Budget {
    # Raise-only mid-run budget extension behind a hard user-approval gate:
    # -UserVerdict (the user's ruling VERBATIM) IS the approval record — no
    # record, no extension (final adjudication stays with the user; the same
    # hard-gate shape as the bridge derive-confirm gate). Raise-only on
    # purpose: lowering ceilings that in-flight state may already exceed
    # would invalidate the graft/round-start gates mid-flight — "too much
    # budget" is conclude's problem, not a lowering problem.
    param([string]$RunDir)
    if ([string]::IsNullOrWhiteSpace($UserVerdict)) {
        Write-ErrorResult "BUDGET_VERDICT_MISSING" "the user-approval gate is a HARD gate: -UserVerdict (the user's ruling verbatim) is the approval record itself — no record, no extension (final adjudication stays with the user)" 1
    }
    $provided = @()
    if ($SetMaxRounds -gt 0) { $provided += 'max_rounds' }
    if ($SetNodeWidth -gt 0) { $provided += 'node_width' }
    if ($SetMaxNodes -gt 0) { $provided += 'max_nodes' }
    if ($SetWakeMax -gt 0) { $provided += 'wake_max' }
    if ($SetWakeTotalMax -gt 0) { $provided += 'wake_total_max' }
    if ($SetReuseMax -gt 0) { $provided += 'reuse_max' }
    if ($provided.Count -eq 0) {
        Write-ErrorResult "BUDGET_TARGET_MISSING" "nothing to extend: pass at least one of -SetMaxRounds / -SetNodeWidth / -SetMaxNodes / -SetWakeMax / -SetWakeTotalMax / -SetReuseMax (raise-only: each value must EXCEED the current ceiling)" 1
    }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $old = @{
            max_rounds    = [int]$manifest.budget.max_rounds
            node_width    = [int]$manifest.budget.node_width
            max_nodes     = [int]$manifest.budget.max_nodes
            wake_max      = if ($null -ne $manifest.budget.wake_max) { [int]$manifest.budget.wake_max } else { 3 }
            wake_total_max = if ($null -ne $manifest.budget.wake_total_max) { [int]$manifest.budget.wake_total_max } else { 6 }
            reuse_max     = Get-EffectiveReuseMax $manifest
        }
        foreach ($pair in @(@('max_rounds', $SetMaxRounds), @('node_width', $SetNodeWidth), @('max_nodes', $SetMaxNodes), @('wake_max', $SetWakeMax), @('wake_total_max', $SetWakeTotalMax), @('reuse_max', $SetReuseMax))) {
            $field = [string]$pair[0]
            $val = [int]$pair[1]
            if ($val -le 0) { continue }
            if ($val -le $old[$field]) {
                Write-ErrorResult "BUDGET_RAISE_ONLY" "$field extension must EXCEED the current ceiling (current $($old[$field]), given $val): lowering mid-run would invalidate in-flight graft/round gates — conclude honestly instead" 1
            }
            $manifest.budget[$field] = $val
        }
        Write-ManifestFile $RunDir $manifest
        $roundState = Get-RoundState $RunDir
        $newBudget = @{ max_rounds = [int]$manifest.budget.max_rounds; node_width = [int]$manifest.budget.node_width; max_nodes = [int]$manifest.budget.max_nodes; wake_max = if ($null -ne $manifest.budget.wake_max) { [int]$manifest.budget.wake_max } else { 3 }; wake_total_max = if ($null -ne $manifest.budget.wake_total_max) { [int]$manifest.budget.wake_total_max } else { 6 }; reuse_max = Get-EffectiveReuseMax $manifest }
        Add-BudgetLogLine $RunDir @{
            event   = "budget-extend"
            round   = [int]$roundState.last_round
            fields  = $provided
            old     = $old
            new     = $newBudget
            verdict = $UserVerdict
            at      = Get-UtcNowIso
        }
        return @{
            success = $true
            data    = @{
                run_id    = $RunId
                extended  = $provided
                old       = $old
                new       = $newBudget
                approval  = "user verdict recorded verbatim in state/budget-log.jsonl"
                next_step = "ceilings lifted: graft / round-start unlock automatically; conclude -Outcome budget_exhausted re-arms its honesty check against the new ceilings; raised wake_max applies to every slot still following the run default; raised reuse_max lets dispatch -ReuseFrom keep re-entering sessions past the old ceiling"
                lock      = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# auto round-end inside conclude: shares the already-held lock, so it must not re-enter
function Invoke-RoundEndAuto {
    param([string]$RunDir, $Manifest, [string]$Why)

    $roundState = Get-RoundState $RunDir
    if ($roundState.open_round -eq 0) { return $null }
    $round = [int]$roundState.open_round
    $startedAt = [string]$roundState.open_started_at
    $endedAt = Get-UtcNowIso
    # snapshot first, log line second (same crash-ordering contract as round-end)
    $tree = (Read-TreeEditable $RunDir).tree
    $null = Write-RoundSnapshot $RunDir $Manifest $tree $round $startedAt $endedAt $Why "auto" $true
    Add-RoundLogLine $RunDir @{ event = "round-end"; round = $round; ended_at = $endedAt; summary = $Why; decision = "auto"; auto = $true }
    return $round
}

# === Command: status (full health check) ===

function Invoke-Status {
    param([string]$RunDir)

    $lockInfo = Enter-RunLock $RunDir
    try {
        $warnings = @()
        $manifest = Read-ManifestEditable $RunDir
        $readBack = Read-TreeEditable $RunDir
        if ($readBack.used_backup) { $warnings += "tree.json primary read failed; recovered from tree.json.bak" }
        $tree = $readBack.tree
        if ($tree.run_id -ne $manifest.run_id) { $warnings += "tree/manifest run_id mismatch: tree=$($tree.run_id) manifest=$($manifest.run_id)" }

        # ledger integrity + quarantine (only for still-running runs; concluded runs are frozen)
        $quarantined = 0
        if ($manifest.state -eq "running") {
            $ledger = Read-Ledger $RunDir
            if ($ledger.bad_lines.Count -gt 0) {
                $warnings += "$($ledger.bad_lines.Count) unparseable ledger line(s), ledger left intact"
            }
        }
        $ledger2 = Read-Ledger $RunDir
        $stats = Get-LedgerStats $ledger2.entries

        $roundState = Get-RoundState $RunDir
        $warnings += @($roundState.warnings)
        $hangingRound = if ($roundState.open_round -ne 0) { $roundState.open_round } else { $null }

        $census = Get-TreeCensus $tree
        $budget = Get-BudgetUsage $manifest $tree $roundState

        $depView = Get-TreeDependencyView $tree
        if ($depView.blocked_pending.Count -gt 0 -and $manifest.state -eq 'running') {
            $warnings += "$( $depView.blocked_pending.Count ) pending node(s) blocked by unsatisfied dependencies: $(($depView.blocked_pending | ForEach-Object { "$($_.id)⇽$($_.blocked_by -join '+')" }) -join ', ')"
        }

        $coverageView = $null
        if ((Test-PropPresent $manifest 'domain') -and $null -ne $manifest.domain) {
            $tolerance = 0
            if ((Test-PropPresent $manifest 'coverage_tolerance_s') -and $null -ne $manifest.coverage_tolerance_s) { $tolerance = [int]$manifest.coverage_tolerance_s }
            $r4v = Get-R4Result $manifest $RunDir $tolerance (Get-PrunedNodeIds $tree)
            $coverageView = [ordered]@{
                domain        = $manifest.domain
                gates         = if (Test-PropPresent $manifest 'gates') { $manifest.gates } else { $null }
                sweeps        = $r4v.sweeps
                covered_spans = @($r4v.covered | ForEach-Object { "$($_[0].ToString('yyyy-MM-dd HH:mm:ss'))..$($_[1].ToString('yyyy-MM-dd HH:mm:ss'))" })
                gaps          = @($r4v.gaps | ForEach-Object { "$($_[0].ToString('yyyy-MM-dd HH:mm:ss'))..$($_[1].ToString('yyyy-MM-dd HH:mm:ss'))" })
                unfilled      = @(ConvertTo-UnfilledText $r4v.unfilled)
            }
            if ($coverageView.gaps.Count -gt 0 -and $manifest.state -eq 'running') {
                $warnings += "coverage gaps vs query domain: $($coverageView.gaps -join ', ')"
            }
            if (@($coverageView.unfilled).Count -gt 0 -and $manifest.state -eq 'running') {
                $warnings += "declared-but-unfilled cells (R4 counts them uncovered): $($coverageView.unfilled -join ', ')"
            }
        }

        $unsettled = @()
        foreach ($id in $census.reported) {
            $n = Find-Node $tree $id
            $unsettled += @{ id = $n.id; title = $n.title; type = $n.type; role = $n.role; reported_at = $n.reported_at; ledger_refs = @($n.ledger_refs) }
        }
        $inFlight = @()
        foreach ($id in $census.claimed) {
            $n = Find-Node $tree $id
            $ageSec = $null
            if ($n.claimed_at) {
                try { $ageSec = [int]((Get-Date).ToUniversalTime() - [datetime]::Parse($n.claimed_at, $null, [System.Globalization.DateTimeStyles]::RoundtripKind)).TotalSeconds } catch {}
            }
            $inFlight += @{ id = $n.id; title = $n.title; type = $n.type; role = $n.role; claimed_by = $n.claimed_by; claimed_at = $n.claimed_at; steal_count = $n.steal_count; age_seconds = $ageSec; depends_on = @(ConvertTo-NodeIdList $n.depends_on) }
        }
        if ($unsettled.Count -gt 0) { $warnings += "$($unsettled.Count) reported node(s) awaiting settle: $(($unsettled | ForEach-Object { $_.id }) -join ', ')" }
        # wake-rotation visibility: pending slots split by two-tier state —
        # segment-burned = rotation queued at the next handoff (self-healing,
        # zero human); total-burned = the true adjudication point (four routes).
        $rotationQueued = @()
        $adjudicationDue = @()
        foreach ($n in @($tree.nodes)) {
            if ([string]$n.status -ne 'pending' -or @('goal', 'sub', 'accept') -contains [string]$n.type) { continue }
            $segMax = Get-EffectiveWakeMax $manifest $n
            $totalMax = Get-EffectiveWakeTotalMax $manifest $n
            $total = Get-NodeWakeTotal $n
            if ($total -ge $totalMax) {
                $adjudicationDue += @{ id = [string]$n.id; title = $n.title; wake_total = $total; wake_total_max = $totalMax; segment = (Get-NodeSegment $n) }
            }
            elseif ($segMax -gt 0 -and ([int]$n.wake_count) -ge $segMax) {
                $rotationQueued += @{ id = [string]$n.id; title = $n.title; wake = [int]$n.wake_count; wake_max = $segMax; segment = (Get-NodeSegment $n) }
            }
        }
        if ($adjudicationDue.Count -gt 0 -and $manifest.state -eq 'running') {
            $warnings += "wake TOTAL exhausted (adjudication due — escalate/split/debt-pass/raise): $(($adjudicationDue | ForEach-Object { "$($_.id)[$($_.wake_total)/$($_.wake_total_max)·s$($_.segment)]" }) -join ', ')"
        }
        if ($rotationQueued.Count -gt 0 -and $manifest.state -eq 'running') {
            $warnings += "segment quota burned (rotation queued at next handoff — fresh session auto-dispatches): $(($rotationQueued | ForEach-Object { "$($_.id)[$($_.wake)/$($_.wake_max)·s$($_.segment)]" }) -join ', ')"
        }
        if ($hangingRound) { $warnings += "round $hangingRound open since $($roundState.open_started_at) (round-start without round-end)" }
        if ($manifest.state -eq "running" -and $census.pending.Count -eq 0 -and $census.claimed.Count -eq 0 -and $census.reported.Count -eq 0) {
            $warnings += "no pending/claimed/reported nodes left — consider conclude (space_exhausted or achieved); 结案需用户签字：signoff -Action prepare 取短码呈用户"
        }

        # conclude-signoff visibility: status shows whether the user signature
        # in hand still matches the current content (missing / valid / stale /
        # consumed) so the planner knows before attempting the terminal step.
        $signoffView = $null
        if ($manifest.state -eq 'running' -and $script:SignoffLibLoaded) {
            $sctx = Get-SignoffContext $RunDir
            if ($sctx.ok) {
                $sv = Test-SignoffValidity -RunDir $RunDir -Scope $sctx.scope -ArchivePath $sctx.archive -CommandName 'goal-tree' -RunId $RunId
                $signoffView = [ordered]@{
                    valid         = $sv.ok
                    state         = $(if ($sv.ok) { 'valid' } else { [string]$sv.code })
                    current_short = $sctx.digest.short
                    signoff_file  = $sctx.path
                    signed_at     = $(if ($sv.record) { [string]$sv.record.signed_at } else { $null })
                    verdict       = $(if ($sv.record) { [string]$sv.record.verdict } else { $null })
                }
            }
            else {
                $signoffView = [ordered]@{ valid = $false; state = [string]$sctx.code; signoff_file = $null; signed_at = $null; verdict = $null }
            }
        }

        # dispatch audit view (planner-tree-dispatch): last pull per node — the
        # "who was dispatched where, when" face for generic runs (bridge runs
        # surface their own pushes ledger via delivery-bridge status). Fail-soft
        # by construction: no log file -> null view, nothing surfaced.
        # NOTE the @() wrap: a single-entry log unrolls to a bare PSCustomObject
        # on return, and PS 5.1's .Count on such an object is $null (not 1) —
        # without the wrap a one-dispatch run would surface as "no dispatches".
        $dispatchLines = @(Read-DispatchLog $RunDir)
        $dispatchView = $null
        if ($dispatchLines.Count -gt 0) {
            $lastDispatch = @{}
            $failedDispatches = @()
            foreach ($d in $dispatchLines) {
                if ($null -eq $d -or [string]::IsNullOrWhiteSpace([string]$d.node)) { continue }
                $lastDispatch[[string]$d.node] = $d
                if ([int]$d.exit -ne 0) { $failedDispatches += $d }
            }
            $dispatchView = [ordered]@{
                total  = $dispatchLines.Count
                failed = @($failedDispatches)
                nodes  = @($lastDispatch.Keys | Sort-Object | ForEach-Object { $lastDispatch[$_] })
            }
            if ($failedDispatches.Count -gt 0 -and $manifest.state -eq "running") {
                $warnings += "$($failedDispatches.Count) failed dispatch(es): $(($failedDispatches | ForEach-Object { "node $($_.node)->$($_.role) exit=$($_.exit)" }) -join ', ')"
            }
        }

        $statusResult = @{
            success = $true
            data    = [ordered]@{
                run_id         = $RunId
                mode           = 'TREE'
                direct         = @((Read-RddState "$RunDir/state/direct.json").jobs | Where-Object { $_ })
                recovery       = Read-RddState "$RunDir/state/recover.json"
                waiting        = @(Get-ChildItem -LiteralPath "$RunDir/state" -Filter 'wait-n*.json' | ForEach-Object { $_.BaseName.Substring(5) })
                state          = $manifest.state
                concluded      = $manifest.concluded
                goal           = $manifest.goal
                created_by     = $manifest.created_by
                budget         = $budget
                round          = @{ last = $roundState.last_round; open = $hangingRound; open_started_at = $roundState.open_started_at }
                nodes          = [ordered]@{
                    total    = @($tree.nodes).Count
                    pending  = @($census.pending)
                    claimed  = $inFlight
                    reported = $unsettled
                    done     = @($census.done)
                    pruned   = @($census.pruned)
                }
                # wake-rotation two-tier state (status self-healing visibility):
                # segment-burned pending slots rotate at the next handoff;
                # total-burned ones await the four-route adjudication.
                wake_rotation  = [ordered]@{
                    rotation_queued   = $rotationQueued
                    adjudication_due  = $adjudicationDue
                }
                ledger         = [ordered]@{
                    entries     = $stats.total
                    valid       = $stats.valid
                    downgraded  = $stats.downgraded
                    invalid     = $stats.invalid
                    range_failures = $stats.range_failures
                    quarantined_now = $quarantined
                }
                coverage       = $coverageView
                dependencies   = $depView
                dispatches     = $dispatchView
                signoff        = $signoffView
                integrity      = @{ tree_read_from_backup = $readBack.used_backup; warnings = $warnings }
                lock           = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
    # reuse hint layer (dispatch-reuse-from-node): computed AFTER the lock is
    # released — probes are HTTP (3s timeout each, hard cap 3 per call) and
    # status is the planner's highest-frequency command; the run lock must
    # never wait on them. Fail-soft by construction (Get-ReuseHints returns
    # @() on any precondition miss — non-dsh shell, missing lib, concluded run).
    $statusResult.data['reuse_hints'] = @(Get-ReuseHints -RunDir $RunDir -Tree $tree -Manifest $manifest)
    return $statusResult
}

# === Command: resume (breakpoint location for a fresh session) ===

function Invoke-Resume {
    param([string]$RunDir)

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree
        $roundState = Get-RoundState $RunDir
        $census = Get-TreeCensus $tree

        if ($manifest.state -eq "concluded") {
            return @{
                success = $true
                data    = @{
                    run_id = $RunId
                    state  = "concluded"
                    concluded = $manifest.concluded
                    message = "Run already concluded (outcome=$($manifest.concluded.outcome) at $($manifest.concluded.concluded_at)). Nothing to resume. Final report: report/final-report.md"
                }
            }
        }

        $hangingRound = $roundState.open_round
        $nextRound = [int]$roundState.last_round + 1
        $roundsExhausted = ($nextRound -gt [int]$manifest.budget.max_rounds)

        $pendingNodes = @()
        $blockedPending = @()
        foreach ($id in $census.pending) {
            $n = Find-Node $tree $id
            $entry = @{ id = $n.id; title = $n.title; type = $n.type; role = $n.role }
            $blocked = @(Get-NodeBlockedDeps $tree $n).blocked
            if ($blocked.Count -gt 0) {
                $entry['blocked_by'] = @($blocked)
                $blockedPending += $entry
            }
            $pendingNodes += $entry
        }
        $claimedNodes = @()
        foreach ($id in $census.claimed) {
            $n = Find-Node $tree $id
            $ageSec = $null
            if ($n.claimed_at) {
                try { $ageSec = [int]((Get-Date).ToUniversalTime() - [datetime]::Parse($n.claimed_at, $null, [System.Globalization.DateTimeStyles]::RoundtripKind)).TotalSeconds } catch {}
            }
            $claimedNodes += @{ id = $n.id; title = $n.title; type = $n.type; role = $n.role; claimed_by = $n.claimed_by; age_seconds = $ageSec }
        }
        $reportedNodes = @()
        foreach ($id in $census.reported) {
            $n = Find-Node $tree $id
            $reportedNodes += @{ id = $n.id; title = $n.title; type = $n.type; role = $n.role; ledger_refs = @($n.ledger_refs) }
        }

        $steps = @()
        if ($hangingRound -ne 0) {
            $steps += "Round $hangingRound is OPEN (started $($roundState.open_started_at)) — either keep dispatching remaining pending nodes (goal-tree-leaf next/claim) or close it with: goal-tree.cmd round-end -RunId $RunId -Summary <...>"
        }
        elseif ($roundsExhausted) {
            $steps += "Rounds budget exhausted (next would be $nextRound > max_rounds $($manifest.budget.max_rounds)) — conclude with: goal-tree.cmd conclude -RunId $RunId -Outcome budget_exhausted -Summary <honest progress>"
        }
        else {
            $steps += "No hanging round — continue with: goal-tree.cmd round-start -RunId $RunId (round $nextRound)"
        }
        if ($reportedNodes.Count -gt 0) {
            $steps += "Settle reported node(s) before re-planning: $(($reportedNodes | ForEach-Object { $_.id }) -join ', ') → goal-tree.cmd settle"
        }
        if ($claimedNodes.Count -gt 0) {
            $steps += "In-flight claim(s) exist ($(($claimedNodes | ForEach-Object { $_.id }) -join ', ')); workers may still be running — verify, or steal stale claims via goal-tree-leaf.cmd claim -Steal"
        }
        if ($blockedPending.Count -gt 0) {
            $steps += "Blocked pending node(s) (unsatisfied depends_on, claim will be rejected with NODE_BLOCKED_BY_DEPS): $(($blockedPending | ForEach-Object { "$($_.id)⇽$($_.blocked_by -join '+')" }) -join ', ')"
        }
        $steps += "Already-reported nodes are never re-consumed: claim only succeeds on pending (or steal on claimed)."

        $resumeCoverage = $null
        if ((Test-PropPresent $manifest 'domain') -and $null -ne $manifest.domain) {
            $tolerance = 0
            if ((Test-PropPresent $manifest 'coverage_tolerance_s') -and $null -ne $manifest.coverage_tolerance_s) { $tolerance = [int]$manifest.coverage_tolerance_s }
            $r4r = Get-R4Result $manifest $RunDir $tolerance (Get-PrunedNodeIds $tree)
            $resumeCoverage = [ordered]@{
                domain = $manifest.domain
                gates  = if (Test-PropPresent $manifest 'gates') { $manifest.gates } else { $null }
                sweeps = $r4r.sweeps
                gaps   = @($r4r.gaps | ForEach-Object { "$($_[0].ToString('yyyy-MM-dd HH:mm:ss'))..$($_[1].ToString('yyyy-MM-dd HH:mm:ss'))" })
                unfilled = @(ConvertTo-UnfilledText $r4r.unfilled)
            }
            if ($r4r.gaps.Count -gt 0) {
                $steps += "Coverage gaps vs query domain: $($resumeCoverage.gaps -join ', ') — plan sweep nodes for them before concluding achieved."
            }
            if (@($r4r.unfilled).Count -gt 0) {
                $steps += "Declared-but-unfilled cells (R4 counts them uncovered even if other sweeps cover the interval): $($resumeCoverage.unfilled -join ', ') — fill them via report extras.manifest or prune the sweep."
            }
        }

        return @{
            success = $true
            data    = [ordered]@{
                run_id         = $RunId
                state          = $manifest.state
                goal           = $manifest.goal
                budget         = (Get-BudgetUsage $manifest $tree $roundState)
                coverage       = $resumeCoverage
                breakpoint     = [ordered]@{
                    hanging_round    = $(if ($hangingRound -ne 0) { $hangingRound } else { $null })
                    hanging_since    = $(if ($hangingRound -ne 0) { $roundState.open_started_at } else { $null })
                    next_round       = $nextRound
                    rounds_exhausted = $roundsExhausted
                }
                pending        = $pendingNodes
                claimed        = $claimedNodes
                reported_unsettle = $reportedNodes
                recovery_steps = $steps
                lock           = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: deps (add / remove / list) ===
#
# Planner-maintained dependency edges with mechanical DAG validation at the write
# entry (graft is the other one): self / missing-target / cycle are rejected, never
# silently accepted. Changes are limited to open rounds (same discipline as graft)
# and audited to state/deps-log.jsonl (append-only, one line per change).

function Read-AdjudicatedDeps {
    # state/adjudicated-deps.json (written by delivery-bridge promulgate): the
    # ADJUDICATED requirement-level edge set {node, on, task_id, on_task_id,
    # source}. Absent on non-bridge runs (plain goal-tree runs) and on bridge
    # runs promulgated before this file existed — both return $null (guard off).
    param([string]$RunDir)
    $p = Join-Path (Get-StateDir $RunDir) "adjudicated-deps.json"
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try {
        $obj = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -eq $obj -or $null -eq $obj.edges) { return $null }
        return @($obj.edges)
    }
    catch { return $null }
}

function Invoke-Deps {
    param([string]$RunDir)

    if ($DepAction -eq "list") {
        $readBack = Read-TreeEditable $RunDir
        $view = Get-TreeDependencyView $readBack.tree
        return @{
            success = $true
            data    = [ordered]@{
                run_id         = $RunId
                dependencies   = $view.edges
                blocked_pending = $view.blocked_pending
                deps_log       = ".rdd/goal-trees/$RunId/state/deps-log.jsonl"
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required for deps $DepAction" 1 }
    if ([string]::IsNullOrWhiteSpace($On))    { Write-ErrorResult "MISSING_DEP_TARGET" "-On (dependency target node id) is required for deps $DepAction" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        Assert-OpenRound $roundState
        $round = [int]$roundState.open_round

        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree
        $node = Find-Node $tree $NodeId
        if ($null -eq $node) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }

        $current = @(ConvertTo-NodeIdList $node.depends_on)

        if ($DepAction -eq "add") {
            if ($current -contains $On) {
                Write-ErrorResult "DEP_EXISTS" "Node $NodeId already depends on $On" 1
            }
            # goal nodes never take part in depends_on — either side (goal-tree-goal-root)
            $goalSides = @()
            if ([string]$node.type -eq 'goal') { $goalSides += "node $NodeId is the goal root" }
            $depTarget = Find-Node $tree $On
            if ($null -ne $depTarget -and [string]$depTarget.type -eq 'goal') { $goalSides += "target $On is a goal node" }
            if ($goalSides.Count -gt 0) {
                Write-ErrorResult "DEP_GOAL_FORBIDDEN" "deps add rejected (nothing written): $($goalSides -join '; and ') — goal nodes never participate in depends_on" 1
            }
            # wake-shape layer rule (goal-tree-wake-model §3.3): dependency edges
            # live on the WBS layer — both endpoints must be sub/accept containers;
            # role-level ordering is derived from the container route, never stored.
            $isWakeShape = ((Test-PropPresent $manifest 'shape') -and [string]$manifest.shape -eq 'wake')
            if ($isWakeShape) {
                $layerSides = @()
                if (-not (@('sub', 'accept') -contains [string]$node.type)) { $layerSides += "node $NodeId (type=$($node.type)) is not a container" }
                if ($null -ne $depTarget -and -not (@('sub', 'accept') -contains [string]$depTarget.type)) { $layerSides += "target $On (type=$($depTarget.type)) is not a container" }
                if ($null -eq $depTarget) { $layerSides += "target $On not found" }
                if ($layerSides.Count -gt 0) {
                    Write-ErrorResult "DEP_LAYER_MISMATCH" "deps add rejected (nothing written): $($layerSides -join '; and ') — wake-shape dependency edges live on the WBS layer (sub/accept containers only)" 1
                }
            }
            $newDeps = @($current) + $On
        }
        else {
            if ($current -notcontains $On) {
                Write-ErrorResult "DEP_NOT_FOUND" "Node $NodeId does not depend on $On (nothing to remove)" 1
            }
            # adjudicated-edge hard gate (silent-dep-disarm regression): edges the
            # delivery bridge established from the ADJUDICATED dependency set
            # (requirement deps + review override + merge redirects — recorded by
            # promulgate in state/adjudicated-deps.json) ARE the requirement-level
            # ordering gate. A silent remove disarms every dependent claim behind
            # the edge with zero decision trace (deliver-2026-10-23 incident: all
            # three container edges stripped 26 minutes after promulgate — tasks
            # #2/#3 unlocked ahead of their adjudicated order, bridge.dep_task_ids
            # left inconsistent with the live tree). Route an intentional removal
            # through replan, or record the user ruling verbatim.
            $adjudicated = Read-AdjudicatedDeps $RunDir
            if ($null -ne $adjudicated) {
                $hit = @($adjudicated | Where-Object { ([string]$_.node) -eq $NodeId -and ([string]$_.on) -eq $On })
                if ($hit.Count -gt 0 -and [string]::IsNullOrWhiteSpace($UserVerdict)) {
                    $e = $hit[0]
                    Write-ErrorResult "DEP_ADJUDICATED" "deps remove rejected (nothing written): edge $NodeId -> $On was adjudicated (task #$([int]$e.task_id) depends on task #$([int]$e.on_task_id), source '$($e.source)') — it IS the requirement-level ordering gate; removing it silently disarms every dependent claim (wake shape: the slot gate inherits the container edge). Use replan (re-adjudication) or record the user ruling verbatim with -UserVerdict <用户裁决原文> (written into deps-log)." 1
                }
            }
            $newDeps = @($current | Where-Object { $_ -ne $On })
        }

        # apply to an in-memory copy of the whole edge map, then validate mechanically
        $edgeMap = Get-TreeEdgeMap $tree
        $edgeMap[[string]$NodeId] = $newDeps
        $problems = @(Test-DependencyGraph $edgeMap)
        if ($problems.Count -gt 0) {
            Write-ErrorResult "DEP_GRAPH_INVALID" "deps $DepAction rejected (nothing written): $($problems -join '; ')" 1
        }

        $node.depends_on = $newDeps
        Write-TreeFile $RunDir $tree
        Add-DepsLogLine $RunDir $(if ($DepAction -eq "add") { "dep-add" } else { "dep-remove" }) $NodeId $On $round $(if ($DepAction -eq "remove") { [string]$UserVerdict } else { '' })

        $depView = Get-TreeDependencyView $tree
        return @{
            success = $true
            data    = @{
                run_id     = $RunId
                action     = $DepAction
                node       = $NodeId
                target     = $On
                depends_on = @($node.depends_on)
                blocked_pending = @($depView.blocked_pending | ForEach-Object { $_.id })
                round      = $round
                lock       = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Dispatch (planner-tree-dispatch) ==========================================
#
# The generic-tree growth lever: pull a ROLE session for one pending node
# (subjects without a task.json archive behind them — module work, ops tasks).
# Role and node are explicit; the TASK is not a parameter — it rides the node
# (graft wrote it, single source) into the worker pointer via start-role
# -TaskBrief, so one dispatch binds role + task + node. The dispatched
# session's first action is goal-tree-leaf claim (worker label = role
# lowercase, dictated by the pointer), so the round/dep/goal gates that guard
# leaf claim are pre-checked here for deterministic EARLY feedback (a dispatch
# that would pull a session into an immediate claim failure is rejected
# up front). Bridge runs (delivery-bridge promulgate) keep their own dispatch:
# stage/conflict gates + task.json anchoring live there.
#
# Locking is two-phase on purpose: validation holds the run lock (tree read is
# consistent), then the lock is RELEASED before shelling out to start-role
# (dsh handoffs make HTTP calls — holding the run mutex across them would
# starve concurrent leaf writers), and a short second lock covers the audit
# append. Race window between phases is benign: leaf claim remains the
# serialization point (a second claimer gets NODE_NOT_CLAIMABLE and moves on).

# === dispatch-reuse-from-node helpers =========================================
# Run-scoped session reuse for the generic tree: the session id lives in the
# claims sidecar (claim truth, written by the leaf), the reuse ceiling lives in
# the manifest budget, and the reentry count is DERIVED from the dispatch audit
# log (single source — no second sidecar to keep in sync). The liveness probe
# is the shared lib's (same endpoint/verdicts as start-role/rdd-flow).

$script:ReuseDefaultMax = 3

function Get-ClaimSidecarSession {
    # read-only claims-sidecar session getter: returns the bound dsh session id
    # or "" (missing/corrupt sidecar degrades to "" = no session — the same
    # file Update-RedoClaimSidecar writes; read never throws).
    param([string]$RunDir, [string]$Node)
    $claimsPath = Join-Path (Get-StateDir $RunDir) ("claims\$Node.json")
    if (-not (Test-Path -LiteralPath $claimsPath -PathType Leaf)) { return "" }
    try {
        $claim = [System.IO.File]::ReadAllText($claimsPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($claim.PSObject.Properties['dsh_session_id'] -and $claim.dsh_session_id) { return [string]$claim.dsh_session_id }
    } catch { }
    return ""
}

function Get-EffectiveReuseMax {
    # reuse ceiling resolution: manifest budget.reuse_max first (raise-only via
    # the budget command), engine default 3 — mirrors Get-EffectiveWakeMax's
    # two-level shape (node level does not exist here: the ceiling is per RUN,
    # not per slot, because the reused thing is the SESSION, not the node).
    param($Manifest)
    if ($null -ne $Manifest -and (Test-PropPresent $Manifest 'budget') -and $null -ne $Manifest.budget -and (Test-PropPresent $Manifest.budget 'reuse_max') -and $null -ne $Manifest.budget.reuse_max) { return [int]$Manifest.budget.reuse_max }
    return $script:ReuseDefaultMax
}

function Get-SessionReentryCount {
    # run-scoped reentry count: prior SUCCESSFUL reuse deliveries into this
    # session, derived from dispatch-log reused_session_id rows. The log gains
    # those rows only after start-role exit 0 (see the audit block in
    # Invoke-Dispatch), so the count is the success-ticked budget the design
    # mandates (投递成功后计数，失败不计数) — with zero extra state to persist.
    param([string]$RunDir, [string]$SessionId)
    $count = 0
    foreach ($d in (Read-DispatchLog $RunDir)) {
        if ($null -eq $d) { continue }
        if ([string]$d.reused_session_id -eq $SessionId) { $count++ }
    }
    return $count
}

function Get-ReuseHints {
    # dispatch-reuse-from-node advisory hints (status read face): for each
    # PENDING work node with a same-role DONE upstream dep whose claims sidecar
    # binds a session, surface a copyable -ReuseFrom suggestion. Discipline:
    #   * the deps edge is the tree-layer key for "same work item" — a pending
    #     QA node declaring its design node is the reuse-worthy shape;
    #   * probes are HTTP (3s timeout) and status is the planner's
    #     highest-frequency command, so: candidate filter first (file reads
    #     only), unique-session probe cache, hard cap 3 probes per call;
    #   * any probe miss (dead/unknown) degrades to NO hint — advisory never
    #     blocks, never warns, never throws (fail-soft read face).
    param([string]$RunDir, $Tree, $Manifest)
    if ([string]::IsNullOrWhiteSpace($env:DSH_WEB_URL)) { return @() }
    if (-not $script:SessionReuseLibLoaded) { return @() }
    if ($null -eq $Manifest -or [string]$Manifest.state -ne 'running') { return @() }
    $nodesById = @{}
    foreach ($n in @($Tree.nodes)) { $nodesById[[string]$n.id] = $n }
    $candidates = @()
    foreach ($n in @($Tree.nodes)) {
        if ([string]$n.status -ne 'pending' -or @('goal', 'sub', 'accept') -contains [string]$n.type) { continue }
        foreach ($dep in (ConvertTo-NodeIdList $n.depends_on)) {
            $up = $nodesById[$dep]
            if ($null -eq $up -or [string]$up.status -ne 'done' -or [string]$up.role -ne [string]$n.role) { continue }
            $sid = Get-ClaimSidecarSession -RunDir $RunDir -Node $dep
            if ([string]::IsNullOrWhiteSpace($sid)) { continue }
            $candidates += @{ node = [string]$n.id; source_node = $dep; session_id = $sid }
            break   # one source per pending node is enough for an advisory
        }
    }
    $hints = @()
    $aliveBySession = @{}
    $probes = 0
    foreach ($c in $candidates) {
        if ($probes -ge 3) { break }
        if (-not $aliveBySession.ContainsKey($c.session_id)) {
            $probes++
            $live = Get-SessionLivenessProbe -SessionId $c.session_id -RepoRoot $repoRoot
            $aliveBySession[$c.session_id] = ([string]$live.liveness -eq 'alive')
        }
        if (-not $aliveBySession[$c.session_id]) { continue }
        $hints += [ordered]@{
            node        = $c.node
            source_node = $c.source_node
            session_id  = $c.session_id
            suggestion  = "goal-tree.cmd -Command dispatch -RunId $RunId -NodeId $($c.node) -ReuseFrom $($c.source_node)"
        }
    }
    return @($hints)
}

function Invoke-Dispatch {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required for dispatch" 1 }
    if ([string]::IsNullOrWhiteSpace($Role))   { Write-ErrorResult "MISSING_ROLE" "-Role (PM/CTO/UX/DEV/QA/EVAL/PSE/AUDITOR) is required for dispatch" 1 }

    # --- phase 1: gated validation under the run lock -----------------------
    $lockInfo = $null
    $round = 0
    $brief = ""
    $title = ""
    $workerLabel = $Role.ToLower()
    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-ManifestEditable $RunDir
        Assert-Running $manifest
        $roundState = Get-RoundState $RunDir
        Assert-OpenRound $roundState
        $round = [int]$roundState.open_round

        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree
        $node = Find-Node $tree $NodeId
        if ($null -eq $node) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }
        if ([string]$node.type -eq 'goal') {
            Write-ErrorResult "GOAL_NODE_NOT_DISPATCHABLE" "Node $NodeId is the goal root (type=goal — the run's final objective anchor): it is never a work unit. Graft sub-nodes under it and dispatch those." 1
        }
        if (@('sub', 'accept') -contains [string]$node.type) {
            Write-ErrorResult "CONTAINER_NODE_NOT_DISPATCHABLE" "Node $NodeId is a WBS container (type=$($node.type)): containers are never dispatched — they are the requirement decomposition layer (goal-tree-wake-model §3.1); dispatch their role slots." 1
        }
        if ($node.status -ne "pending") {
            Write-ErrorResult "NODE_NOT_DISPATCHABLE" "Node $NodeId is '$($node.status)'; dispatch targets open work only (pending). Stuck 'claimed' nodes are recovered via goal-tree-leaf claim -Steal by the next worker; 'reported' nodes await your settle/prune; 'done'/'pruned' are terminal." 1
        }
        if ($node.role -and $node.role -ne $Role) { Write-ErrorResult 'ROLE_MISMATCH' 'Node belongs to another role.' 1 }
        $depState = Get-NodeBlockedDeps $tree $node
        if ($depState.blocked.Count -gt 0) {
            Write-ErrorResult "NODE_BLOCKED_BY_DEPS" "Node $NodeId is blocked by unsatisfied dependencies: [$($depState.blocked -join ', ')] — dispatch would pull a session whose first claim fails. Settle or prune the blockers first (or dispatch them)." 1
        }

        # task binding: the node IS the task source (single source); the brief
        # rides the pointer in TWO channels (dispatch-brief-file):
        #   * full text (title + untrimmed task) → state/briefs/<node>.md,
        #     passed to start-role as an ASCII -TaskBriefFile path — the
        #     goal-tree → start-role hop crosses cmd.exe %* re-parsing, where
        #     unbounded rich text (%, &, |, quotes, CJK) risks silent mangling;
        #     a short path is gauntlet-proof (same discipline as graft
        #     -TasksFile / report -CallbackFile / start -GoalFile).
        #   * legacy inline -TaskBrief (360-char trimmed) survives as the
        #     fail-soft fallback when the file write fails — dispatch never
        #     dies on brief transport. The claim response's node view remains
        #     the canonical full-text read either way.
        # Written also under -DryRun: the artifact is content-idempotent (task
        # text is immutable post-graft), touches no audit log and no node
        # state — start-role -DryRun needs it to render the message.
        $title = [string]$node.title
        $taskText = [string]$node.task
        $briefFull = $title
        $brief = $title
        if (-not [string]::IsNullOrWhiteSpace($taskText)) {
            $t = $taskText.Trim()
            # brief file: title line + blank line + task body (structured two-
            # section form — no colon-glue, no title/body doubling when a task
            # opens by echoing its own title). The INLINE fallback below keeps
            # the legacy single-line "title：task" shape (newline-free by
            # design: it still rides the CLI argument channel).
            if ($t -ne $title) { $briefFull = "$title`n`n$t" }
            if ($t.Length -gt 360) { $t = $t.Substring(0, 360).TrimEnd() + "…" }
            if ($t -ne $title) { $brief = "${title}：$t" }
        }
        $briefFile = ""
        try {
            $briefsDir = Join-Path (Get-StateDir $RunDir) "briefs"
            New-Item -ItemType Directory -Path $briefsDir -Force | Out-Null
            $briefFile = Join-Path $briefsDir "$NodeId.md"
            [System.IO.File]::WriteAllText($briefFile, $briefFull, $script:Utf8NoBom)
        } catch {
            $briefFile = ""   # write failed → inline fallback keeps dispatch alive
        }

        # --- reuse resolution (dispatch-reuse-from-node, phase 1: cheap checks
        #     under the lock; the liveness PROBE is deliberately phase 2 — an
        #     HTTP call must never extend the run-lock hold). Node-addressed:
        #     the session id comes from the source node's claims sidecar
        #     (claim truth), never from CLI text.
        $reusePlan = $null
        if (-not [string]::IsNullOrWhiteSpace($ReuseFrom)) {
            $reuseSrc = Find-Node $tree $ReuseFrom
            if ($null -eq $reuseSrc) { Write-ErrorResult "REUSE_SOURCE_NOT_FOUND" "-ReuseFrom node not found in this run's tree: $ReuseFrom" 1 }
            $reuseSession = Get-ClaimSidecarSession -RunDir $RunDir -Node $ReuseFrom
            if ([string]::IsNullOrWhiteSpace($reuseSession)) {
                Write-ErrorResult "REUSE_SOURCE_NO_SESSION" "node $ReuseFrom carries no dsh session binding (claims sidecar missing/empty — never claimed, claimed outside a dsh shell, or cleared). Reuse needs a live session to re-enter; dispatch without -ReuseFrom to pull a fresh one." 1
            }
            $reuseMax = Get-EffectiveReuseMax $manifest
            $reentries = Get-SessionReentryCount -RunDir $RunDir -SessionId $reuseSession
            if (($reentries + 1) -gt $reuseMax) {
                Write-ErrorResult "REUSE_REENTRY_EXCEEDED" "session $reuseSession has received $reentries reuse deliveries this run (max $reuseMax) — every re-entry piles context into one conversation; past the ceiling a fresh session is the honest continuation. Raise-only escape: goal-tree.cmd -Command budget -RunId $RunId -SetReuseMax <n> -UserVerdict '<用户裁决原文>'" 1
            }
            $reusePlan = @{
                from_node   = $ReuseFrom
                session_id  = $reuseSession
                reentries   = $reentries
                reentry_max = $reuseMax
                role_match  = ([string]$reuseSrc.role -eq [string]$node.role)
            }
        }
    }
    finally {
        Exit-RunLock
    }

    # --- phase 2: pull the role session (NO run lock held) -------------------
    $startArgs = @(
        "-Role", $Role,
        "-GoalTreeRun", $RunId,
        "-GoalTreeNode", $NodeId,
        "-GoalTreeWorker"
    )
    if (-not [string]::IsNullOrWhiteSpace($briefFile)) {
        # file channel: full task text rides the UTF-8 file; only its ASCII
        # path crosses the CLI gauntlet
        $startArgs += @("-TaskBriefFile", $briefFile)
    }
    else {
        # fallback: legacy inline brief (360-char trimmed)
        $startArgs += @("-TaskBrief", $brief)
    }
    if (-not [string]::IsNullOrWhiteSpace($SessionLabel)) { $startArgs += @("-SessionLabel", $SessionLabel) }
    else { $startArgs += @("-SessionLabel", "$RunId/$NodeId/$Role") }
    if (-not [string]::IsNullOrWhiteSpace($title)) { $startArgs += @("-TaskSummary", "$title（$RunId/$NodeId）") }
    if (-not [string]::IsNullOrWhiteSpace($EmployeeId)) { $startArgs += @("-EmployeeId", $EmployeeId) }
    if ($DryRun) { $startArgs += @("-DryRun") }

    # --- reuse liveness gate (phase 2, NO lock held): probe BEFORE any
    #     start-role work — dead/unknown refuses (unknown is never a reuse
    #     verdict, lib discipline), so a reuse intent never silently degrades
    #     to a fresh session; the caller reruns without -ReuseFrom instead.
    #     The delivery itself is start-role -ExistingSessionId (dsh-only; its
    #     backend gate rejects other modes up front with
    #     SESSION_REUSE_UNSUPPORTED, which surfaces via DISPATCH_FAILED).
    if ($null -ne $reusePlan) {
        $live = if ($script:SessionReuseLibLoaded) { Get-SessionLivenessProbe -SessionId $reusePlan.session_id -RepoRoot $repoRoot } else { @{ liveness = "unknown"; reason = "session-reuse library missing" } }
        if ([string]$live.liveness -ne "alive") {
            Write-ErrorResult "REUSE_SESSION_DEAD" "source node $($reusePlan.from_node)'s session $($reusePlan.session_id) is not reusable (probe: $($live.liveness) — $($live.reason)). Rerun without -ReuseFrom to pull a fresh session, or restore that session first." 1
        }
        $reusePlan.liveness = [string]$live.liveness
        $startArgs += @("-ExistingSessionId", $reusePlan.session_id)
    }

    if (!$DryRun) {
        $reservation = New-RddDispatch $RunDir $NodeId $Role $reusePlan.session_id
        if (!$reservation) { Write-ErrorResult 'DISPATCH_EXISTS' 'Check the outstanding delivery before retrying.' 1 }
    }
    $r = Invoke-EngineCli (Join-Path $script:ScriptDir "start-role.cmd") $startArgs
    if (!$DryRun) { Complete-RddDispatch $RunDir $reservation $r }

    # --- phase 3: audit append (real dispatches only — dry runs touch nothing)
    if (-not $DryRun) {
        $lockInfo = Enter-RunLock $RunDir
        try {
            $dispatchEntry = [ordered]@{
                event  = "dispatch"
                node   = [string]$NodeId
                role   = $Role
                worker = $workerLabel
                round  = $round
                exit   = [int]$r.exit
                at     = (Get-UtcNowIso)
            }
            # reuse audit (dispatch-reuse-from-node): rows carry the reuse
            # fields ONLY on success — Get-SessionReentryCount derives the
            # run-scoped budget from these rows, so a failed delivery must
            # not tick (投递成功后计数，失败不计数).
            if ($null -ne $reusePlan -and [int]$r.exit -eq 0) {
                $dispatchEntry['reused_from_node'] = $reusePlan.from_node
                $dispatchEntry['reused_session_id'] = $reusePlan.session_id
            }
            Add-DispatchLogLine $RunDir $dispatchEntry
        }
        finally {
            Exit-RunLock
        }
    }

    if ($r.exit -ne 0) {
        Write-ErrorResult "DISPATCH_FAILED" "start-role exited $($r.exit): $($r.text)" 1
    }

    $nextStep = "the dispatched session's first action: goal-tree-leaf.cmd -Command claim -RunId $RunId -NodeId $NodeId -Worker $workerLabel"
    if ($null -ne $reusePlan) {
        $roleNote = if ($reusePlan.role_match) { "" } else { "; NOTE: source node role differs from this node's role — verify the reuse intent was meant" }
        $nextStep = "pointer delivered into existing session $($reusePlan.session_id) (source node $($reusePlan.from_node)$roleNote) — the session continues in place with its prior context; its first action for THIS node: goal-tree-leaf.cmd -Command claim -RunId $RunId -NodeId $NodeId -Worker $workerLabel"
    }

    return @{
        success = $true
        data    = @{
            run_id       = $RunId
            node_id      = $NodeId
            role         = $Role
            worker_label = $workerLabel
            task_brief      = $brief
            task_brief_file = $briefFile
            round        = $round
            dry_run      = [bool]$DryRun
            reuse        = $reusePlan
            start_role   = @{ exit = $r.exit; output = $r.text }
            next_step    = $nextStep
            lock         = $lockInfo
        }
    }
}

# === Dispatch ===

if ($RunId -match '[\\/]|^\.\.?$' -or ($NodeId -and $NodeId -notmatch '^n[0-9]+$')) { Write-ErrorResult 'INVALID_TARGET' 'Invalid run or node identifier.' 1 }
try {
if ($Command -notin @('status','resume') -and !(Test-RddChild)) {
    Enter-RddOperation $repoRoot $RunId
    if ($Command -ne 'direct') { Assert-RddActor $repoRoot $RunId 'planner' $NodeId }
    if ($Command -ne "recover" -and $RunId -and $NodeId) { Assert-RddOpen (Get-RunDir $RunId) $NodeId }
    if ($RunId -and (Test-Path -LiteralPath "$(Get-RunDir $RunId)/bridge.json") -and $Command -in @('dispatch','settle','conclude','redo','reset','prune','recover')) {
        Write-ErrorResult 'BRIDGE_REQUIRED' 'Use delivery-bridge for managed nodes.' 1
    }
}
switch ($Command) {
    "recover"     { $result = Invoke-RddRecovery (Resolve-RunDir $RunId) }
    "direct"      { . "$PSScriptRoot/lib/direct.ps1"; $result = Invoke-RddDirect (Resolve-RunDir $RunId) }
    "start"       { $result = Invoke-Start }
    "graft"       { $runDir = Resolve-RunDir $RunId; $result = Invoke-Graft $runDir }
    "prune"       { $runDir = Resolve-RunDir $RunId; $result = Invoke-Prune $runDir }
    "redo"        { $runDir = Resolve-RunDir $RunId; $result = Invoke-Redo $runDir }
    "reset"       { $runDir = Resolve-RunDir $RunId; $result = Invoke-Reset $runDir }
"rotate"      { $runDir = Resolve-RunDir $RunId; $result = Invoke-Rotate $runDir }
    "settle"      { $runDir = Resolve-RunDir $RunId; $result = Invoke-Settle $runDir }
    "round-start" { $runDir = Resolve-RunDir $RunId; $result = Invoke-RoundStart $runDir }
    "round-end"   { $runDir = Resolve-RunDir $RunId; $result = Invoke-RoundEnd $runDir }
    "conclude"    { $runDir = Resolve-RunDir $RunId; $result = Invoke-Conclude $runDir }
    "status"      { $runDir = Resolve-RunDir $RunId; $result = Invoke-Status $runDir }
    "resume"      { $runDir = Resolve-RunDir $RunId; $result = Invoke-Resume $runDir }
    "deps"        { $runDir = Resolve-RunDir $RunId; $result = Invoke-Deps $runDir }
    "dispatch"    { $runDir = Resolve-RunDir $RunId; $result = Invoke-Dispatch $runDir }
    "budget"      { $runDir = Resolve-RunDir $RunId; $result = Invoke-Budget $runDir }
    "signoff"     { $runDir = Resolve-RunDir $RunId; $result = Invoke-Signoff $runDir }
}

} finally { Exit-RddOperation }
ConvertTo-PortableJson $result -Depth 14
exit 0
