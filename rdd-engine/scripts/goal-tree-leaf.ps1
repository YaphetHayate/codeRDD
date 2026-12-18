# goal-tree-leaf.ps1 — goal-tree consumption plane CLI (worker/subagent sessions only)
#
# Workers consume LEAF tasks of a goal-tree run created by a Planner session:
#   next    — locate claimable pending nodes (read-only)
#   claim   — atomically take a pending node (lock-protected read-modify-write);
#             -Steal recovers a node stuck in claimed state
#   report  — submit the engine-enforced structured callback (schema + citation
#             range validation; invalid callbacks are recorded as-is and degraded,
#             never breaking the run)
#   status  — read-only view of the run / a single node
#
# Separation of powers: this CLI can only update claim/status fields of the node
# it owns (hardcoded whitelist). Tree structure changes (graft/prune/settle/
# conclude) are physically impossible here — they live in goal-tree.ps1.
#
# Node lifecycle: pending → claimed → reported → done (or → pruned).
# Reported nodes are never re-claimable: interruption + resume cannot
# double-consume a node whose callback is already in the ledger.

[CmdletBinding()]
param(
    [ValidateSet("next", "claim", "report", "status")]
    [string]$Command = "next",

    [string]$RunId,
    [string]$NodeId,
    [string]$Worker,
    [string]$ClaimId,
    [string]$DispatchId,
    [string]$Callback,
    [string]$CallbackFile,
    [switch]$Steal,
    # planner-claim-guard: 代跑声明。执行者是本 run 的规划者会话时，claim/steal 必须
    # 显式声明代跑（否则 PLANNER_CANNOT_CLAIM 硬拒）；声明后代跑**不占用 worker 身份**
    # ——边车 dsh_session_id 落 null，执行者另记 actor_session_id（留痕不劫持视图）。
    [string]$OnBehalfOf,
    [int]$Limit = 0
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8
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

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:GoalTreesRoot = Join-Path $repoRoot ".rdd/goal-trees"
$script:LockStream = $null
$script:LockPath = $null

# === Generic helpers (same contract as goal-tree.ps1) ===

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

function Get-RunDir       { param([string]$Id); Join-Path $script:GoalTreesRoot $Id }
function Get-ManifestPath { param([string]$RunDir); Join-Path $RunDir "manifest.json" }
function Get-StateDir     { param([string]$RunDir); Join-Path $RunDir "state" }
function Get-TreePath     { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "tree.json" }
function Get-LedgerPath   { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "ledger.jsonl" }
function Get-RoundLogPath { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "round-log.jsonl" }
function Get-LockPath     { param([string]$RunDir); Join-Path $RunDir ".lock" }

# === Claim actor guard (planner-claim-guard) ===

function Get-PlannerSessionId {
    # 本 run 的规划者会话绑定（state/planner.json，goal-tree start / bridge promulgate
    # 写入；dsh 外写 null）。缺失/损坏/无绑定 → $null = 无法判定代跑，身份门退化为
    # 放行（legacy run 与纯 CLI 用法零回归——与 view-picker 的 planner 行同源）。
    param([string]$RunDir)
    $p = Join-Path (Get-StateDir $RunDir) "planner.json"
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $null }
    try {
        $rec = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($rec.dsh_session_id) { return [string]$rec.dsh_session_id }
    }
    catch { }
    return $null
}

function Assert-ClaimActorGuard {
    # planner-claim-guard（身份门）：claims 边车绑定的语义是「执行了本命令的会话」，
    # 而 DSH GoalTreeBar 的视图判定（view-picker 行① worker）与 dispatch/repush 的
    # 会话复用（Resolve-DispatchReuse sidecar 优先）都拿它当真源 —— 且 worker 视图
    # 优先于规划者视图。规划者会话一旦代跑 claim/steal：自身视图翻成「我的节点（含
    # report 模板）」、真 worker 会话失绑（条带空白）、该 bind 还会把 worker 的活指针
    # 引回规划者。故：执行者 == 本 run 规划者会话 → 必须显式 -OnBehalfOf 声明代跑。
    # 返回 $true = 代跑（调用方**不得写会话绑定**）。
    param([string]$RunDir, [string]$OnBehalfOf)
    $plannerSession = Get-PlannerSessionId $RunDir
    if ([string]::IsNullOrWhiteSpace($plannerSession)) { return $false }
    $actor = [string]$env:DSH_SESSION_ID
    if ([string]::IsNullOrWhiteSpace($actor) -or $actor -ne $plannerSession) { return $false }
    if (-not [string]::IsNullOrWhiteSpace($OnBehalfOf)) { return $true }
    Write-ErrorResult "PLANNER_CANNOT_CLAIM" "This shell belongs to run $RunId's PLANNER session ($actor): claim/steal is the worker's own first action (免租约), never the planner's. A planner-side claim writes the planner session into state/claims/$NodeId.json — the planner's own dock strip then flips to the WORKER view (『我的节点』 + report template), the real worker session loses its binding (blank strip), and re-push session reuse would target the planner itself. Hand the node to a worker instead: delivery-bridge.cmd -Command dispatch -RunId $RunId -NodeId $NodeId. A genuine on-behalf operation (reclaim parking / recovery) must declare itself: -OnBehalfOf <label> — the sidecar then carries NO session binding." 1
}

# === Coverage manifest sidecars (task-dispatch-guide R1'; mirrors goal-tree.ps1 helpers) ===

function Get-ManifestsDir     { param([string]$RunDir); Join-Path (Get-StateDir $RunDir) "manifests" }
function Get-NodeManifestPath { param([string]$RunDir, [string]$NodeId); Join-Path (Get-ManifestsDir $RunDir) "$NodeId.json" }

function Test-PropPresent {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $false }
    if ($Obj -is [System.Collections.IDictionary]) { return $Obj.Contains($Name) }
    return ($null -ne $Obj.PSObject.Properties[$Name])
}

function Read-NodeManifest {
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

function ConvertTo-CoverageDatetime {
    param([string]$Value)
    $v = if ($Value) { $Value.Trim() } else { '' }
    try { return [datetime]::ParseExact($v, 'yyyy-MM-dd HH:mm:ss', $null) } catch { return $null }
}

function ConvertTo-DayMinute {
    # 'HH:MM(:SS)' -> minutes of day (for fold/spotcheck arithmetic); $null when unparseable
    param([string]$Ts)
    if ([string]::IsNullOrWhiteSpace($Ts)) { return $null }
    $parts = $Ts.Split(':')
    if ($parts.Count -lt 2) { return $null }
    $h = 0; $mi = 0
    if (-not [int]::TryParse($parts[0], [ref]$h)) { return $null }
    if (-not [int]::TryParse($parts[1], [ref]$mi)) { return $null }
    if ($h -lt 0 -or $h -gt 23 -or $mi -lt 0 -or $mi -gt 59) { return $null }
    return $h * 60 + $mi
}

function Get-FoldPair {
    # R2: two HH:MM(:SS) joined by & / / , inside ONE text field, more than 2 minutes apart,
    # is the folded-peaks antipattern ("14:39 & 14:57" names two distinct peaks). Adjacent pairs and
    # hyphen/'to' ranges are legitimate interval writing and are not flagged.
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $m = [regex]::Match($Text, '(\d{1,2}:\d{2}(?::\d{2})?)\s*(?:&|/|,)\s*(\d{1,2}:\d{2}(?::\d{2})?)')
    if (-not $m.Success) { return $null }
    $t1 = ConvertTo-DayMinute $m.Groups[1].Value
    $t2 = ConvertTo-DayMinute $m.Groups[2].Value
    if ($null -eq $t1 -or $null -eq $t2) { return $null }
    if ([Math]::Abs($t2 - $t1) -le 2) { return $null }
    return @{ t1 = $m.Groups[1].Value; t2 = $m.Groups[2].Value }
}

function Invoke-EvidenceSpotCheck {
    # M2 D2 (note-only observation period): declared tmin/tmax must at least overlap the
    # timestamp range observable in the artifact's head+tail (50 lines each, <=10MB text).
    # Anti-lie telemetry check: reconciliation costs ~100 lines of reading, never a re-run.
    # Returns '' or a note. Never invalidates the cell (upgrade decision deferred to post-M5).
    param($Ev, [string]$AbsPath)
    try {
        if (-not (Test-Path -LiteralPath $AbsPath -PathType Leaf)) { return '' }
        if ((Get-Item -LiteralPath $AbsPath).Length -gt 10MB) { return '' }
        $all = [System.IO.File]::ReadAllLines($AbsPath)
        $sample = @()
        if ($all.Count -le 100) { $sample = $all }
        else { $sample = @($all[0..49]) + @($all[($all.Count - 50)..($all.Count - 1)]) }
        $obs = @{}
        foreach ($ln in $sample) {
            foreach ($mm in [regex]::Matches($ln, '\b(\d{1,2}:\d{2}(?::\d{2})?)\b')) {
                $mins = ConvertTo-DayMinute $mm.Groups[1].Value
                if ($null -ne $mins) { $obs[$mins] = $mm.Groups[1].Value }
            }
        }
        if ($obs.Count -lt 2) { return '' }
        $sorted = @($obs.Keys | Sort-Object)
        $obsMinRaw = $obs[$sorted[0]]; $obsMaxRaw = $obs[$sorted[-1]]
        $declMin = ConvertTo-DayMinute (([string]$Ev.tmin) -replace '^\d{4}-\d{2}-\d{2}\s+', '')
        $declMax = ConvertTo-DayMinute (([string]$Ev.tmax) -replace '^\d{4}-\d{2}-\d{2}\s+', '')
        if ($null -eq $declMin -or $null -eq $declMax) { return '' }
        if ($sorted[0] -gt $declMax -or $sorted[-1] -lt $declMin) {
            return "spotcheck_mismatch: artifact '$($Ev.ref)' shows ${obsMinRaw}..${obsMaxRaw} but evidence declares $($Ev.tmin)..$($Ev.tmax); note-only (D2 observation period)"
        }
    }
    catch { return '' }
    return ''
}

function Test-EvidenceEntry {
    # R8: returns $null when the evidence entry backs the claim, else a rejection reason.
    # clean claims REQUIRE an objectized entry {ref, tmin, tmax} whose artifact exists
    # under RefRoots and whose scanned range covers the cell interval. found claims may
    # use bare refs (the finding itself is the evidence) but objects are fully checked.
    param($Ev, [string]$CellStart, [string]$CellEnd, [array]$RefRoots, [string]$Mode, [ref]$SpotNote)
    $isObj = $Ev -is [System.Collections.IDictionary]
    if (-not $isObj) {
        if ($Mode -eq 'clean') { return 'clean claim needs objectized evidence {ref, tmin, tmax} — a bare ref proves nothing was scanned (R8)' }
        # rca-212114 audit fix (Issue 1): a blank bare-ref used to pass silently; now it
        # rejects with a note so the cell bounces back to pending instead of landing empty
        if ([string]::IsNullOrWhiteSpace([string]$Ev)) { return 'bare-ref evidence is empty/blank — a found claim needs at least one non-empty artifact ref (A.2)' }
        return $null
    }
    $ref = if ($Ev.Contains('ref')) { [string]$Ev.ref } else { '' }
    if ([string]::IsNullOrWhiteSpace($ref)) { return 'evidence object missing ref' }
    $res = Resolve-CitationRange $ref $RefRoots
    if (-not $res.in_range) { return "evidence ref '$ref' not under RefRoots ($($res.reason))" }
    $abs = Join-Path $repoRoot (($res.normalized_ref) -replace '/', '\')
    if (-not (Test-Path -LiteralPath $abs -PathType Leaf)) { return "evidence ref '$($res.normalized_ref)' does not exist on disk" }
    $hasTele = ($Ev.Contains('tmin') -and $Ev.tmin) -and ($Ev.Contains('tmax') -and $Ev.tmax)
    if (-not $hasTele) {
        if ($Mode -eq 'clean') { return 'clean claim requires tmin/tmax telemetry so the engine can reconcile artifact range vs cell (R8)' }
        return $null
    }
    $d1 = ConvertTo-CoverageDatetime ([string]$Ev.tmin)
    $d2 = ConvertTo-CoverageDatetime ([string]$Ev.tmax)
    if ($null -eq $d1 -or $null -eq $d2) { return "evidence tmin/tmax must use 'YYYY-MM-DD HH:mm:ss'" }
    $cs = ConvertTo-CoverageDatetime $CellStart
    $ce = ConvertTo-CoverageDatetime $CellEnd
    if ($null -ne $cs -and $null -ne $ce -and ($d1 -gt $cs -or $d2 -lt $ce)) {
        return "artifact range [$($Ev.tmin) .. $($Ev.tmax)] does not cover cell [$CellStart .. $CellEnd]"
    }
    $SpotNote.Value = Invoke-EvidenceSpotCheck $Ev $abs
    return $null
}

function Update-NodeManifestFill {
    # R1' (task-dispatch-guide): merge extras.manifest.filled into the node's sidecar.
    # declared cells are read-only (frozen at graft); statuses must be found|clean|escalated.
    # M2: R2 (findings/fold) + R8 (evidence reconciliation) are FILL-VALIDITY rules —
    # invalid cells stay pending; the only enforcement points remain settle (R1) / conclude (R4).
    # Returns validation notes; never rejects the report itself.
    param([string]$RunDir, [string]$NodeId, $Cb, [string]$Now, [array]$RefRoots)
    $notes = @()
    $sidecar = Read-NodeManifest $RunDir $NodeId
    if ($null -eq $sidecar) { return $notes }   # legacy node without a manifest: nothing to do

    $fill = $null
    if ((Test-PropPresent $Cb 'extras') -and $null -ne $Cb.extras -and (Test-PropPresent $Cb.extras 'manifest') -and $null -ne $Cb.extras.manifest) {
        $fill = $Cb.extras.manifest
    }
    if ($null -eq $fill) {
        $notes += 'manifest_missing: node has a coverage manifest but callback extras.manifest is absent; cells stay pending (settle gate R1 will flag)'
        return $notes
    }
    if (Test-PropPresent $fill 'declared') {
        $notes += 'declared_readonly: extras.manifest.declared ignored (cells are frozen at graft time)'
    }
    $fillMap = $null
    if ((Test-PropPresent $fill 'filled') -and $null -ne $fill.filled) { $fillMap = $fill.filled }
    if ($null -eq $fillMap) {
        $notes += 'manifest_missing: extras.manifest present but filled map absent; cells stay pending'
        return $notes
    }

    # --- R2: findings rows (one row per episode; folded peaks are discarded) ---
    $findingsRaw = @()
    if ((Test-PropPresent $Cb 'extras') -and $null -ne $Cb.extras -and (Test-PropPresent $Cb.extras 'findings') -and $null -ne $Cb.extras.findings) {
        $findingsRaw = @($Cb.extras.findings)
    }
    $validFindings = @()
    $ri = 0
    foreach ($row in $findingsRaw) {
        if ($null -eq $row -or $row -isnot [System.Management.Automation.PSCustomObject]) {
            $notes += "findings_row_invalid: findings[$ri] must be an object; discarded"; $ri++; continue
        }
        $entity = if (Test-PropPresent $row 'entity') { [string]$row.entity } else { '' }
        $rowNote = if (Test-PropPresent $row 'note') { [string]$row.note } else { '' }
        $iv = @()
        if (Test-PropPresent $row 'interval') { $iv = @($row.interval) }
        if ($iv.Count -ne 2) {
            $notes += "findings_row_invalid: findings[$ri] '$entity' must carry its own interval [start, end]; discarded (R2: one row per episode)"; $ri++; continue
        }
        $rowS = ConvertTo-CoverageDatetime ([string]$iv[0])
        $rowE = ConvertTo-CoverageDatetime ([string]$iv[1])
        if ($null -eq $rowS -or $null -eq $rowE -or $rowE -le $rowS) {
            $notes += "findings_row_invalid: findings[$ri] '$entity' interval must be 'YYYY-MM-DD HH:mm:ss' with end after start; discarded"; $ri++; continue
        }
        $fold = Get-FoldPair ("$entity $rowNote")
        if ($null -ne $fold) {
            $notes += "fold_detected: findings[$ri] '$entity' folds $($fold.t1) & $($fold.t2) into one row — split into one row per episode (R2); row discarded and linked cells stay pending"
            $ri++; continue
        }
        $rowEv = @()
        if (Test-PropPresent $row 'evidence') { $rowEv = @($row.evidence | ForEach-Object { [string]$_ }) }
        if ($rowEv.Count -eq 0) {
            $notes += "findings_row_invalid: findings[$ri] '$entity' has no evidence ref; discarded"; $ri++; continue
        }
        $validFindings += @{ entity = $entity; interval = @([string]$iv[0], [string]$iv[1]); evidence = $rowEv; note = $rowNote }
        $ri++
    }

    # --- per-cell fill validation (R1' status + R8 evidence + D1 findings association) ---
    $declaredIds = @()
    foreach ($c in @($sidecar.declared.cells)) { $declaredIds += [string]$c.id }

    $updated = @{}
    foreach ($cid in $declaredIds) {
        if (-not (Test-PropPresent $fillMap $cid)) { continue }
        $entry = $fillMap.$cid
        $status = ''
        if ($null -ne $entry -and (Test-PropPresent $entry 'status')) { $status = [string]$entry.status }
        if (@('found', 'clean', 'escalated') -notcontains $status) {
            $notes += "bad_status: cell '$cid' status '$status' not in found|clean|escalated; cell stays pending"
            continue
        }
        $cell = @()
        foreach ($c in @($sidecar.declared.cells)) { if ([string]$c.id -eq $cid) { $cell = @($c.interval) } }
        $cellStart = [string]$cell[0]; $cellEnd = [string]$cell[1]

        if ($status -ne 'escalated') {
            # evidence reconciliation (R8)
            $evArr = @()
            if ($null -ne $entry -and (Test-PropPresent $entry 'evidence')) {
                $evArr = @($entry.evidence | ForEach-Object { if ($_ -is [System.Collections.IDictionary] -or $_ -is [string]) { $_ } else { Convert-PSObjectToHashtable $_ } })
            }
            if ($evArr.Count -eq 0) {
                $notes += "r8_evidence_rejected: cell '$cid' ($status) carries no evidence; cell stays pending"
                continue
            }
            $evOk = $true
            foreach ($ev in $evArr) {
                $spotNote = ''
                $reason = Test-EvidenceEntry $ev $cellStart $cellEnd $RefRoots $status ([ref]$spotNote)
                if ($spotNote -ne '') { $notes += $spotNote }
                if ($null -ne $reason) {
                    $notes += "r8_evidence_rejected: cell '$cid' ($status) — $reason; cell stays pending"
                    $evOk = $false
                }
            }
            if (-not $evOk) { continue }

            # D1: found claims must hang off a findings row inside the cell interval
            if ($status -eq 'found') {
                $linked = $false
                foreach ($vf in $validFindings) {
                    $fs = ConvertTo-CoverageDatetime ([string]$vf.interval[0])
                    $fe = ConvertTo-CoverageDatetime ([string]$vf.interval[1])
                    $cs = ConvertTo-CoverageDatetime $cellStart
                    $ce = ConvertTo-CoverageDatetime $cellEnd
                    if ($null -ne $fs -and $null -ne $fe -and $null -ne $cs -and $null -ne $ce -and $fs -ge $cs -and $fe -le $ce) { $linked = $true; break }
                }
                if (-not $linked) {
                    $notes += "findings_missing: cell '$cid' filled found but no valid findings row falls inside [$cellStart .. $CellEnd]; cell stays pending (D1: findings rows are the sweep deliverable)"
                    continue
                }
            }
        }

        $storedEv = @()
        if ($null -ne $entry -and (Test-PropPresent $entry 'evidence')) {
            $storedEv = @($entry.evidence | ForEach-Object { if ($_ -is [string]) { $_ } else { Convert-PSObjectToHashtable $_ } })
        }
        $updated[$cid] = @{
            status   = $status
            evidence = $storedEv
            note     = if ($null -ne $entry -and (Test-PropPresent $entry 'note')) { [string]$entry.note } else { '' }
        }
    }
    foreach ($p in @($fillMap.PSObject.Properties)) {
        if ($declaredIds -notcontains $p.Name) { $notes += "unknown_cell: filled key '$($p.Name)' has no declared cell; ignored" }
    }

    if ($updated.Count -gt 0 -or $validFindings.Count -gt 0) {
        $merged = @{}
        if ((Test-PropPresent $sidecar 'filled') -and $null -ne $sidecar.filled) {
            foreach ($p in @($sidecar.filled.PSObject.Properties)) { $merged[$p.Name] = $p.Value }
        }
        foreach ($k in @($updated.Keys)) { $merged[$k] = $updated[$k] }
        $sidecar | Add-Member -Force -NotePropertyName filled -NotePropertyValue $merged
        $existingFindings = @()
        if ((Test-PropPresent $sidecar 'findings') -and $null -ne $sidecar.findings) { $existingFindings = @($sidecar.findings) }
        $sidecar | Add-Member -Force -NotePropertyName findings -NotePropertyValue (@($existingFindings) + @($validFindings))
        $sidecar | Add-Member -Force -NotePropertyName updated_at -NotePropertyValue $Now
        Write-NodeManifest $RunDir $sidecar
    }
    return $notes
}

function Get-ProbeReconciliationNotes {
    # R5 (task-dispatch-guide / investigation role cards): probe nodes reconcile extras.probe against
    # the three-valued contract {verdict: upheld|refuted|inconclusive, falsification_attempted: [..]}.
    # Note-only observation period (mirrors spotcheck / manifest_missing precedent): notes land in
    # validation.notes, the report is never rejected and the node still transitions.
    # Legacy/non-probe nodes (type null) -> nothing to do (fail-open).
    param($Node, $Cb)
    $notes = @()
    if ([string]$Node.type -ne 'probe') { return $notes }

    $probe = $null
    if ((Test-PropPresent $Cb 'extras') -and $null -ne $Cb.extras -and (Test-PropPresent $Cb.extras 'probe') -and $null -ne $Cb.extras.probe) {
        $probe = $Cb.extras.probe
    }
    if ($null -eq $probe) {
        $notes += 'probe_extras_missing: node is type=probe but callback extras.probe is absent (expected {verdict: upheld|refuted|inconclusive, falsification_attempted: [...]}); note-only'
        return $notes
    }
    $verdict = ''
    if (Test-PropPresent $probe 'verdict') { $verdict = [string]$probe.verdict }
    if ([string]::IsNullOrWhiteSpace($verdict)) {
        $notes += 'probe_verdict_missing: extras.probe.verdict absent; expected upheld|refuted|inconclusive; note-only'
    }
    elseif (@('upheld', 'refuted', 'inconclusive') -notcontains $verdict) {
        $notes += "probe_verdict_invalid: extras.probe.verdict '$verdict' not in upheld|refuted|inconclusive; note-only"
    }
    $attempts = @()
    if ((Test-PropPresent $probe 'falsification_attempted') -and $null -ne $probe.falsification_attempted) { $attempts = @($probe.falsification_attempted) }
    if ($attempts.Count -eq 0) {
        $notes += 'probe_falsification_not_recorded: extras.probe.falsification_attempted absent or empty — a pure confirmation probe violates R5; note-only'
    }
    return $notes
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

function Enter-RunLock {
    param([string]$RunDir, [int]$TimeoutSec = 10, [int]$StaleSec = 60)
    $script:LockPath = Get-LockPath $RunDir
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $stolen = $false
    while ($true) {
        try {
            $fs = [System.IO.File]::Open($script:LockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $info = "cmd=$Command worker=$Worker pid=$PID at=$(Get-Date -Format s)"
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
        try {
            $raw = [System.IO.File]::ReadAllText($script:LockPath, [System.Text.Encoding]::UTF8)
            if ($raw -match "pid=$PID ") { Remove-Item -LiteralPath $script:LockPath -Force -ErrorAction SilentlyContinue }
        } catch {}
    }
}

# === Readers ===

function Read-Manifest {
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
    return @{
        run_id    = [string]$m.run_id
        goal      = [string]$m.goal
        created_by = if ($m.created_by) { [string]$m.created_by } else { "unknown" }
        budget    = @{
            max_rounds = [int]$m.budget.max_rounds
            node_width = [int]$m.budget.node_width
            max_nodes  = [int]$m.budget.max_nodes
            wake_max   = if ($null -ne $m.budget.PSObject.Properties['wake_max'] -and $null -ne $m.budget.wake_max) { [int]$m.budget.wake_max } else { 3 }
            wake_total_max = if ($null -ne $m.budget.PSObject.Properties['wake_total_max'] -and $null -ne $m.budget.wake_total_max) { [int]$m.budget.wake_total_max } else { 6 }
        }
        shape     = if ($null -ne $m.PSObject.Properties['shape'] -and $m.shape) { [string]$m.shape } else { "legacy" }
        ref_roots = @(Convert-ToSafeArray $m.ref_roots)
        state     = [string]$m.state
        concluded = $m.concluded
    }
}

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
        pruned_at       = if ($Node.pruned_at) { [string]$Node.pruned_at } else { $null }
        pruned_reason   = if ($Node.pruned_reason) { [string]$Node.pruned_reason } else { $null }
        last_verdict    = if ($Node.last_verdict) { [string]$Node.last_verdict } else { $null }
        last_confidence = if ($null -ne $Node.last_confidence) { [double]$Node.last_confidence } else { $null }
        wake_count      = if ($null -ne $Node.wake_count) { [int]$Node.wake_count } else { 0 }
        wake_max        = if ($null -ne $Node.wake_max) { [int]$Node.wake_max } else { $null }
        # wake-rotation 两层配额字段（1.3.0）——与 goal-tree.ps1 的白名单硬同步。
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

function Read-LedgerEntries {
    param([string]$RunDir)
    $p = Get-LedgerPath $RunDir
    $count = 0
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return 0 }
    $lines = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    return $lines.Count
}

function Get-OpenRound {
    param([string]$RunDir)
    $p = Get-RoundLogPath $RunDir
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return 0 }
    $lines = @([System.IO.File]::ReadAllLines($p) | Where-Object { $_.Trim() -ne "" })
    $open = 0
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        try {
            $o = $lines[$i] | ConvertFrom-Json
            if ($o.event -eq "round-start") { $open = [int]$o.round }
            break
        }
        catch { continue }
    }
    return $open
}

function Find-Node {
    param($Tree, [string]$Id)
    foreach ($n in $Tree.nodes) {
        if ($n.id -eq $Id) { return $n }
    }
    return $null
}

# === Node dependency gate (depends_on[]) — mirrors goal-tree.ps1 helpers ===
#
# HARD SYNC CONSTRAINT: Convert-NodeToHashtable above is a DUPLICATED whitelist on
# both planes (claim/report rewrite whole nodes). depends_on / ref must survive the
# leaf write path — a whitelist desync silently erases the fields and the gate
# stops working. goal-tree-verify asserts field survival through claim/report.

function ConvertTo-NodeIdList {
    param($Value)
    $ids = @()
    foreach ($v in @(Convert-ToSafeArray $Value)) {
        $s = ([string]$v).Trim()
        if ($s -ne '') { $ids += $s }
    }
    return @($ids)
}

function Test-SubtreeTerminalLeaf {
    # 容器终态（goal-tree-wake-model §3.4，leaf 侧副本）：容器 = 全部后代 done/pruned
    param($Tree, $Node)
    if (@('sub', 'accept') -contains [string]$Node.type) {
        foreach ($cid in @($Node.children)) {
            $c = Find-Node $Tree ([string]$cid)
            if ($null -eq $c) { continue }
            if (-not (Test-SubtreeTerminalLeaf $Tree $c)) { return $false }
        }
        return $true
    }
    return @('done', 'pruned') -contains [string]$Node.status
}

function Get-NodeBlockedDeps {
    # returns @{ blocked = @(unsatisfied target ids); via_prune = @(satisfied-by-prune target ids) }
    # satisfaction = every target status in {done, pruned}; pruned satisfies with an explicit warning
    # wake-model fold-in (goal-tree-wake-model §3.3): a slot inherits its PARENT
    # container's dependency gate — deps live on the WBS layer, the engine derives
    # the role-level gate from the parent; a container dep target is satisfied iff
    # its whole subtree is terminal. Legacy runs (no containers) are unaffected.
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
            if (Test-SubtreeTerminalLeaf $Tree $tn) { continue }
            $blocked += $target; continue
        }
        if ($tn.status -eq 'done') { continue }
        if ($tn.status -eq 'pruned') { $viaPrune += $target; continue }
        $blocked += $target
    }
    return @{ blocked = @($blocked); via_prune = @($viaPrune) }
}

function Get-NodeDependencyDetail {
    # per-target state rows for the leaf status view
    param($Tree, $Node)
    $rows = @()
    foreach ($target in @(ConvertTo-NodeIdList $Node.depends_on)) {
        $tn = Find-Node $Tree $target
        $st = if ($null -ne $tn) { [string]$tn.status } else { 'missing' }
        $rows += [ordered]@{
            target    = $target
            status    = $st
            satisfied = ($st -eq 'done' -or $st -eq 'pruned')
            via_prune = ($st -eq 'pruned')
        }
    }
    return $rows
}

# === Citation range check ===
#
# A citation ref is IN RANGE when either:
#   (a) its normalized repo-relative form equals / is prefixed by a declared
#       RefRoot, or
#   (b) joining it under a RefRoot yields an existing path — a PoC-era
#       lesson: workers echo refs relative to the case root (plane/logs/x.log)
#       or as absolute paths; the engine normalizes both mechanically instead
#       of leaving that to the Planner. Existence is the mechanical witness
#       that a relative ref truly lives under the root.
# Path traversal (../ segments) can never be in range.

function Normalize-Ref {
    param([string]$Ref)
    $r = $Ref.Trim() -replace '\\', '/'
    $r = $r -replace '^\./', ''
    # strip absolute repo-root prefix (observed lesson: workers echo full paths)
    $rootFwd = ($repoRoot -replace '\\', '/')
    $rootBak = $repoRoot
    foreach ($form in @($rootFwd, $rootBak)) {
        if ($r.Length -gt $form.Length -and $r.ToLowerInvariant().StartsWith($form.ToLowerInvariant())) {
            $r = $r.Substring($form.Length).TrimStart('/')
        }
    }
    $r = $r.TrimStart('/')
    return $r
}

function Test-RefTraversal {
    param([string]$NormRef)
    if ($NormRef -eq '..' -or $NormRef -like '../*' -or $NormRef -like '*/../*' -or $NormRef -like '*/..') { return $true }
    return $false
}

function Resolve-CitationRange {
    # returns @{ in_range = bool; normalized_ref = string; reason = string }
    param([string]$RawRef, [array]$Roots)

    $norm = Normalize-Ref $RawRef
    if ($norm -eq '') {
        return @{ in_range = $false; normalized_ref = $norm; reason = "empty ref" }
    }
    if (Test-RefTraversal $norm) {
        return @{ in_range = $false; normalized_ref = $norm; reason = "path traversal (..) is never in range" }
    }

    foreach ($r in $Roots) {
        $rn = ([string]$r).Trim() -replace '\\', '/'
        $rn = $rn.TrimEnd('/')
        if ($rn -eq '.' -or $rn -eq '') {
            return @{ in_range = $true; normalized_ref = $norm; reason = "" }
        }
        if ($norm -eq $rn -or $norm.ToLowerInvariant().StartsWith($rn.ToLowerInvariant() + '/')) {
            return @{ in_range = $true; normalized_ref = $norm; reason = "" }
        }
    }

    # relative-to-root join, witnessed by existence on disk
    foreach ($r in $Roots) {
        $rn = ([string]$r).Trim() -replace '\\', '/'
        $rn = $rn.TrimEnd('/')
        if ($rn -eq '.' -or $rn -eq '') { continue }
        $joined = "$rn/$norm"
        $abs = Join-Path $repoRoot ($joined -replace '/', '\')
        if (Test-Path -LiteralPath $abs) {
            return @{ in_range = $true; normalized_ref = $joined; reason = "normalized from root-relative '$RawRef'" }
        }
    }

    return @{ in_range = $false; normalized_ref = $norm; reason = "outside declared RefRoots: $($Roots -join ', ')" }
}

# === Callback validation (fixed core schema, engine-enforced) ===
#
#   node_id        string   required, must reference an existing node
#   verdict        enum     required: done | failed | inconclusive
#   confidence     number   required, clamped into [0,1] with a note when out of range
#   summary        string   required, non-empty
#   citations      array    required: [{ref, locator}] — ref must fall under a
#                           declared RefRoot; out-of-range citations are rejected
#                           (kept in range_check_failures), never silently dropped
#   next_suggestion string  required (may be empty)
#   extras         object   optional, passed through unvalidated (domain fields)
#
# Structural failures -> entry recorded with validation.status=invalid and the
# node is NOT transitioned (stays claimed; Planner re-dispatches or steals).
# Designed degradations -> validation.status=downgraded and the node advances.

function Test-CallbackStructure {
    param($Cb)
    # $Cb is a ConvertFrom-Json PSCustomObject (not yet converted)
    $problems = @()
    if ($null -eq $Cb) { return @("callback is not a JSON object") }
    if ($null -eq $Cb.PSObject.Properties["node_id"] -or [string]::IsNullOrWhiteSpace([string]$Cb.node_id)) { $problems += "missing/empty node_id" }
    if ($null -eq $Cb.PSObject.Properties["verdict"]) { $problems += "missing verdict" }
    else {
        $v = [string]$Cb.verdict
        if (@("done", "failed", "inconclusive") -notcontains $v) { $problems += "verdict must be done|failed|inconclusive, got '$v'" }
    }
    if ($null -eq $Cb.PSObject.Properties["confidence"]) { $problems += "missing confidence" }
    else {
        $c = $Cb.confidence
        if ($null -eq $c -or ($c -isnot [double] -and $c -isnot [int] -and $c -isnot [long] -and $c -isnot [decimal])) { $problems += "confidence must be a number, got '$c'" }
    }
    if ($null -eq $Cb.PSObject.Properties["summary"] -or [string]::IsNullOrWhiteSpace([string]$Cb.summary)) { $problems += "missing/empty summary" }
    if ($null -eq $Cb.PSObject.Properties["citations"]) { $problems += "missing citations" }
    else {
        if ($Cb.citations -isnot [array]) { $problems += "citations must be an array of {ref, locator}" }
        else {
            $i = 0
            foreach ($c in $Cb.citations) {
                if ($null -eq $c -or $c -isnot [System.Management.Automation.PSCustomObject] -or [string]::IsNullOrWhiteSpace([string]$c.ref)) {
                    $problems += "citations[$i] must be an object with non-empty ref"
                }
                $i++
            }
        }
    }
    if ($null -eq $Cb.PSObject.Properties["next_suggestion"]) { $problems += "missing next_suggestion (empty string allowed)" }
    if ($null -ne $Cb.PSObject.Properties["extras"] -and $null -ne $Cb.extras -and $Cb.extras -isnot [System.Management.Automation.PSCustomObject]) {
        $problems += "extras must be a JSON object when present"
    }
    return $problems
}

function Convert-NodeToPublicView {
    param($Node)
    return [ordered]@{
        id              = $Node.id
        parent          = $Node.parent
        title           = $Node.title
        task            = $Node.task
        type            = $Node.type
        role            = $Node.role
        falsification_duty = $Node.falsification_duty
        depends_on      = @(ConvertTo-NodeIdList $Node.depends_on)
        ref             = $Node.ref
        status          = $Node.status
        created_round   = $Node.created_round
        claimed_by      = $Node.claimed_by
        claimed_at      = $Node.claimed_at
        steal_count     = $Node.steal_count
        reported_at     = $Node.reported_at
        last_verdict    = $Node.last_verdict
        last_confidence = $Node.last_confidence
        wake_count      = if ($null -ne $Node.wake_count) { [int]$Node.wake_count } else { 0 }
        wake_max        = if ($null -ne $Node.wake_max) { [int]$Node.wake_max } else { $null }
        # wake-rotation two-tier fields (absent on legacy nodes -> 1 / wake_count)
        segment         = if ($null -ne $Node.segment) { [int]$Node.segment } else { 1 }
        wake_total      = if ($null -ne $Node.wake_total) { [int]$Node.wake_total } elseif ($null -ne $Node.wake_count) { [int]$Node.wake_count } else { 0 }
        wake_total_max  = if ($null -ne $Node.wake_total_max) { [int]$Node.wake_total_max } else { $null }
        duty            = $Node.duty
        ledger_refs     = @($Node.ledger_refs)
        note            = $Node.note
        children        = @($Node.children)
    }
}

# === Command: next ===

function Invoke-Next {
    param([string]$RunDir)
    $manifest = Read-Manifest $RunDir
    $readBack = Read-TreeEditable $RunDir
    $tree = $readBack.tree
    $openRound = Get-OpenRound $RunDir

    $pending = @()
    $blocked = @()
    foreach ($n in $tree.nodes) {
        if ([string]$n.type -eq 'goal') { continue }   # goal root: conclude anchor, not claimable work (goal-tree-goal-root)
        if (@('sub', 'accept') -contains [string]$n.type) { continue }  # WBS containers: structure, not claimable work (goal-tree-wake-model §3.1)
        if ($n.status -eq "pending") {
            if (Test-RddWaiting $RunDir $n.id) { continue }
            $entry = [ordered]@{ id = $n.id; parent = $n.parent; title = $n.title; task = $n.task; type = $n.type; role = $n.role; grafted_round = $n.created_round; depends_on = @(ConvertTo-NodeIdList $n.depends_on); ref = $n.ref }
            $blockedBy = @(Get-NodeBlockedDeps $tree $n).blocked
            if ($blockedBy.Count -gt 0) {
                # dependency gate: unsatisfied depends_on — excluded from claimable, listed with sources
                $entry['blocked_by'] = @($blockedBy)
                $blocked += $entry
            }
            else {
                $pending += $entry
            }
        }
    }
    if ($Limit -gt 0 -and $pending.Count -gt $Limit) {
        $pending = @($pending | Select-Object -First $Limit)
    }

    return @{
        success = $true
        data    = [ordered]@{
            run_id      = $RunId
            goal        = $manifest.goal
            state       = $manifest.state
            round_open  = ($openRound -ne 0)
            round       = $openRound
            budget      = $manifest.budget
            ref_roots   = @($manifest.ref_roots)
            pending     = $pending
            blocked     = $blocked
            pending_all = @($tree.nodes | Where-Object { $_.status -eq "pending" -and [string]$_.type -ne 'goal' -and @('sub','accept') -notcontains [string]$_.type }).Count
            hint        = $(if ($openRound -eq 0) { "no open round — claim will be rejected until the Planner runs round-start" } elseif ($blocked.Count -gt 0 -and $pending.Count -eq 0) { "all pending nodes are blocked by unsatisfied dependencies (NODE_BLOCKED_BY_DEPS); wait for the Planner or dependency completion" } else { "claim one node with: goal-tree-leaf.cmd -Command claim -RunId $RunId -NodeId <id> -Worker <label>" })
        }
    }
}

# === Command: claim ===

function Test-ClaimRotatedOut {
    # ROTATED_OUT gate (wake-rotation): a session that served an OLD segment of
    # this node may never re-enter a LATER segment — the rotation exists
    # precisely to retire its stale context. Sessions of the CURRENT segment and
    # brand-new sessions pass untouched. Fail-open on missing roster (generic
    # non-bridge runs, CLI shells).
    param([string]$RunDir, $Node)

    $mySession = if ([string]::IsNullOrWhiteSpace($env:DSH_SESSION_ID)) { $null } else { [string]$env:DSH_SESSION_ID }
    if ($null -eq $mySession) { return }
    $curSegment = 1
    if ($null -ne $Node.segment) { $curSegment = [int]$Node.segment }
    $old = Read-RddState "$RunDir/state/claims/$($Node.id).json"
    if ($old.dsh_session_id -ceq $mySession -and $old.segment -and $old.segment -lt $curSegment) {
        Write-ErrorResult 'ROTATED_OUT' 'Retired session cannot claim the next segment.' 1
    }
    $rosterPath = Join-Path $RunDir "sessions.json"
    if (-not (Test-Path -LiteralPath $rosterPath -PathType Leaf)) { return }
    try {
        $rosterObj = [System.IO.File]::ReadAllText($rosterPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($row in @($rosterObj.sessions)) {
            if ($null -eq $row) { continue }
            if ([string]$row.node -ne [string]$Node.id) { continue }
            if ([string]$row.session_id -ne $mySession) { continue }
            $rowSeg = 1
            if ($null -ne $row.segment) { $rowSeg = [int]$row.segment }
            if ($rowSeg -lt $curSegment) {
                Write-ErrorResult "ROTATED_OUT" "Session $mySession served segment $rowSeg of node $($Node.id) and was rotated out (segment now $curSegment) — stale-context sessions never re-enter a later segment. The node's next handoff goes to a fresh same-role session (wake-rotation)." 1
            }
        }
    } catch {}
}

function Assert-ClaimNodeLayer {
    # goal root (goal-tree-goal-root): the original requirement's final objective
    # — an unclaimable conclude anchor, never a work unit, on both claim paths
    # (-Steal included). WBS container (goal-tree-wake-model §3.1): the
    # requirement decomposition layer, never a work unit.
    param($Node)

    if ([string]$Node.type -eq 'goal') {
        Write-ErrorResult "GOAL_NODE_NOT_CLAIMABLE" "Node $($Node.id) is the goal root (type=goal — the original requirement's final objective and conclude anchor): it is never claimable. Pick a sub-requirement node from next instead." 1
    }
    if (@('sub', 'accept') -contains [string]$Node.type) {
        Write-ErrorResult "CONTAINER_NODE_NOT_CLAIMABLE" "Node $($Node.id) is a WBS container (type=$($Node.type)): containers are the requirement decomposition layer and never claimable. Claim its role slots via next." 1
    }
}

function Add-ClaimDutyBackfill {
    # role-label fallback（写时规范化）: 声明了 role 却没有 duty 的工作节点,
    # claim 时补 duty = role.ToLower()——与桥接自动槽 graft 时的规则对齐,
    # 使插件显示层的 duty → role 回退只兜存量节点。调用点放在 Steal/pending 分叉
    # 之前（两条 claim 路径共用一处）, 且在各拒绝门之后——被拒走 exit 不落盘
    # （Write-TreeFile 在 wake 门之后）。wake 形状门控: duty 是 wake 模型字段,
    # legacy 形状 run 的数据模型与行为逐字节不变。
    param($Manifest, $Node)

    if ([string]$Manifest.shape -ne 'wake') { return }
    $claimRole = [string]$Node.role
    if ([string]::IsNullOrWhiteSpace([string]$Node.duty) -and -not [string]::IsNullOrWhiteSpace($claimRole)) {
        $Node.duty = $claimRole.Trim().ToLower()
    }
}

function Invoke-ClaimSteal {
    # -Steal recovers a node stuck in 'claimed': the edge is re-homed (claimed_by
    # / steal_count tick, fresh clock) while wake accounting stays untouched —
    # the next claim is the wake. Only 'claimed' is stealable (reported/done are
    # never re-consumed; pending claims normally).
    param($Node, [string]$Worker)

    if ($Node.status -ne "claimed") {
        Write-ErrorResult "STEAL_REQUIRES_CLAIMED" "-Steal only recovers nodes stuck in 'claimed' state; node $($Node.id) is '$($Node.status)'." 1
    }
    $Node.claimed_by = $Worker
    $Node.claimed_at = Get-UtcNowIso
    $Node.steal_count = [int]$Node.steal_count + 1
}

function Invoke-ClaimPending {
    # Normal claim path: state gate -> dependency gate -> two-tier wake gates ->
    # the claimed mutation. This claim IS a wake (segment + cross-segment total).
    # Returns the prune note (deps satisfied via pruned targets) for the
    # response's dep_note.
    param($Tree, $Node, $Manifest, [string]$Worker)

    if ($Node.status -ne "pending") {
        Write-ErrorResult "NODE_NOT_CLAIMABLE" "Node $($Node.id) is '$($Node.status)'; only pending nodes can be claimed (reported/done nodes are never re-consumed; stuck claimed nodes need -Steal)." 1
    }
    # --- dependency gate: unsatisfied depends_on blocks the claim (deterministic feedback with sources) ---
    $pruneNote = $null
    $depState = Get-NodeBlockedDeps $Tree $Node
    if ($depState.blocked.Count -gt 0) {
        Write-ErrorResult "NODE_BLOCKED_BY_DEPS" "Node $($Node.id) is blocked by unsatisfied dependencies: [$($depState.blocked -join ', ')] (current status: $(($depState.blocked | ForEach-Object { $tn = Find-Node $Tree $_; if ($tn) { "$_" + '=' + $tn.status } else { "$_=missing" } }) -join ', ')). Wait for those nodes to settle (done) or be pruned, or pick another node via next." 1
    }
    if ($depState.via_prune.Count -gt 0) {
        # pruned targets satisfy the gate but are surfaced loudly, never silently
        $pruneNote = "deps satisfied via pruned targets: [$($depState.via_prune -join ', ')] (prune discharges the obligation — visible, not silent)"
    }
    # --- two-tier wake gates (wake-rotation, goal-tree-wake-model §4.2 v2):
    #     the SEGMENT ceiling rotates at handoff (auto-dispatch opens a fresh
    #     same-role session); the cross-segment TOTAL is the adjudication point
    #     and gates every entry.
    $wakeTotal = 0
    if ($null -ne $Node.wake_total) { $wakeTotal = [int]$Node.wake_total }
    elseif ($null -ne $Node.wake_count) { $wakeTotal = [int]$Node.wake_count }
    $totalMax = if ($null -ne $Node.wake_total_max) { [int]$Node.wake_total_max } elseif ($null -ne $Manifest.budget.wake_total_max) { [int]$Manifest.budget.wake_total_max } else { 6 }
    if (($wakeTotal + 1) -gt $totalMax) {
        $dutyTextT = if ($Node.duty) { " (duty=$($Node.duty))" } else { "" }
        Write-ErrorResult "WAKE_TOTAL_EXCEEDED" "Node $($Node.id)$dutyTextT has burned its cross-segment wake TOTAL [$wakeTotal/$totalMax] — multiple independent sessions failed here, which is hard evidence the REQUIREMENT (not the worker) is the problem. This is the adjudication point: (a) escalate to the user with the wake trail, (b) split the requirement and re-plan via PM, (c) explicit debt-pass waiver with user consent, or raise the total with 'goal-tree budget -SetWakeTotalMax <n> -UserVerdict <ruling>' (raise-only, user-approved)." 1
    }
    # --- wake quota gate (goal-tree-wake-model §4.2): this claim IS a wake ---
    $wakeMax = if ($null -ne $Node.wake_max) { [int]$Node.wake_max } elseif ($null -ne $Manifest.budget.wake_max) { [int]$Manifest.budget.wake_max } else { 3 }
    if (([int]$Node.wake_count + 1) -gt $wakeMax) {
        $dutyText = if ($Node.duty) { " (duty=$($Node.duty))" } else { "" }
        Write-ErrorResult "WAKE_QUOTA_EXCEEDED" "Node $($Node.id)$dutyText has burned its segment wake quota [$([int]$Node.wake_count)/$wakeMax] — every wake counts against the segment, regardless of mode. Segment exhaustion is a ROTATION point, not a stop: the next handoff auto-dispatches a fresh same-role session (wake-rotation). For a manual continuation use 'goal-tree rotate' (reopen the segment) or redo/reset -Duty <new> (new duty segment); raising the ceiling needs 'goal-tree budget -SetWakeMax <n> -UserVerdict <ruling>'." 1
    }
    $Node.status = "claimed"
    $Node.claimed_by = $Worker
    $Node.claimed_at = Get-UtcNowIso
    $Node.wake_count = [int]$Node.wake_count + 1
    $Node.wake_total = $wakeTotal + 1
    if ($null -eq $Node.segment) { $Node.segment = 1 }
    return $pruneNote
}

function Write-ClaimSidecar {
    # dsh session binding (additive sidecar; the DSH GoalTreeBar joins it to
    # show a worker session its own node instead of the whole tree). Absent
    # outside dsh shells (plain CLI usage writes dsh_session_id=null).
    # planner-claim-guard: 代跑（$OnBehalf）不占用 worker 身份——绑定落 null，
    # 执行者仅记 actor_session_id/on_behalf_of 留痕（视图与复用面零劫持）。
    param([string]$RunDir, $Node, $OnBehalf, [bool]$Stole)

    $claimsDir = Join-Path (Get-StateDir $RunDir) "claims"
    New-Item -ItemType Directory -Path $claimsDir -Force | Out-Null
    $script:claimToken = [guid]::NewGuid().ToString('N')
    $claimRecord = [ordered]@{
        claim_id       = $script:claimToken
        dispatch_id    = $DispatchId
        segment        = [int]$Node.segment
        attempt        = [int]$Node.wake_total
        format_version = 1
        run_id         = $RunId
        node_id        = [string]$Node.id
        worker         = [string]$Worker
        dsh_session_id = if ($OnBehalf -or [string]::IsNullOrWhiteSpace($env:DSH_SESSION_ID)) { $null } else { [string]$env:DSH_SESSION_ID }
        claimed_at     = [string]$Node.claimed_at
        stolen         = [bool]$Stole
    }
    if ($OnBehalf) {
        $claimRecord['actor_session_id'] = if ([string]::IsNullOrWhiteSpace($env:DSH_SESSION_ID)) { $null } else { [string]$env:DSH_SESSION_ID }
        $claimRecord['on_behalf_of'] = [string]$OnBehalfOf
    }
    [System.IO.File]::WriteAllText((Join-Path $claimsDir "$([string]$Node.id).json"), (ConvertTo-Json $claimRecord -Depth 4), $script:Utf8NoBom)
}

function New-ClaimResponseData {
    # The claim response payload: identity echo + the callback contract at the
    # point of use (worker friction: verdict enums live only in planner-side
    # docs — workers guessed 'pass' and burned 3 invalid report attempts.
    # Mirror of the enforced schema in Test-CallbackStructure).
    param([int]$OpenRound, [bool]$Stole, $Node, $PruneNote, $LockInfo)

    return @{
        run_id  = $RunId
        round   = $OpenRound
        stolen  = $Stole
        node    = (Convert-NodeToPublicView $Node)
        dep_note = $(if ($PruneNote) { $PruneNote } else { $null })
        mode = 'TREE'
        claim_id = $script:claimToken
        allowed_actions = @('status','report')
        report_options = @{request='extras.request';blocked='extras.blocked'}
        callback_contract = @{
            claim_id = $script:claimToken
            verdict     = "done | failed | inconclusive (structural failures keep the node claimed — no transition)"
            confidence  = "number in [0,1] (out-of-range is clamped with a note)"
            summary     = "non-empty text: what was delivered"
            citations   = "@({ ref, locator }) — ref must be a real path under the run's RefRoots; out-of-range citations fail the range check (never silently dropped)"
            next_suggestion = "string, required (may be empty)"
            extras      = "optional domain fields, passed through unvalidated"
        }
        report_next = "goal-tree-leaf.cmd -Command report -RunId $RunId -Worker $Worker -ClaimId $script:claimToken -CallbackFile <path-to-callback.json>"
        lock    = $LockInfo
    }
}

function Invoke-Claim {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($NodeId)) { Write-ErrorResult "MISSING_NODE_ID" "-NodeId is required" 1 }
    if ([string]::IsNullOrWhiteSpace($Worker)) { Write-ErrorResult "MISSING_WORKER" "-Worker (your label) is required" 1 }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-Manifest $RunDir
        if ($manifest.state -eq "concluded") {
            Write-ErrorResult "RUN_CONCLUDED" "Run concluded (outcome=$($manifest.concluded.outcome)); no further consumption." 1
        }
        $openRound = Get-OpenRound $RunDir
        if ($openRound -eq 0) { Write-ErrorResult "NO_OPEN_ROUND" "No open round; claims are only valid inside an open round." 1 }

        # planner-claim-guard: 规划者会话不得代跑认领（-OnBehalfOf 显式声明的回收族例外）
        $onBehalf = Assert-ClaimActorGuard -RunDir $RunDir -OnBehalfOf $OnBehalfOf

        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree
        $node = Find-Node $tree $NodeId
        if ($null -eq $node) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }

        Assert-RddOpen $RunDir $NodeId
        $d = Read-RddState "$RunDir/state/dispatch-$NodeId.json"
        if ($d -and $d.state -in @('reserved','unknown','sent')) {
            if ($d.state -ne 'sent'  -or $d.role -ne $Worker -or ($d.session -and $env:DSH_SESSION_ID -cne $d.session) -or
                $DispatchId -cne $d.id) {
                Write-ErrorResult 'DISPATCH_MISMATCH' 'No verified dispatch for this session and attempt.' 1
            }
        } elseif ($DispatchId) { Write-ErrorResult 'DISPATCH_EXPIRED' 'Dispatch no longer current.' 1 }
        if ($Steal -and (Test-RddChild) -and $node.claimed_by -ne 'planner-reclaim' -and $Worker -ne 'planner-reclaim') {
            Write-ErrorResult 'NOT_PARKED' 'Only a parked claim may be retaken.' 1
        }
        if ($node.role -and $Worker -in @('PM','CTO','UX','QA','DEV','EVAL','PSE','AUDITOR') -and $node.role -ne $Worker) {
            Write-ErrorResult 'ROLE_MISMATCH' 'Worker role does not match the slot.' 1
        }
        Test-ClaimRotatedOut -RunDir $RunDir -Node $node
        Assert-ClaimNodeLayer -Node $node
        Add-ClaimDutyBackfill -Manifest $manifest -Node $node

        if ($Steal) {
            Invoke-ClaimSteal -Node $node -Worker $Worker
            $stole = $true
            $pruneNote = $null
        }
        else {
            $pruneNote = Invoke-ClaimPending -Tree $tree -Node $node -Manifest $manifest -Worker $Worker
            $stole = $false
        }

        Write-TreeFile $RunDir $tree
        Write-ClaimSidecar -RunDir $RunDir -Node $node -OnBehalf $onBehalf -Stole $stole
        Close-RddDispatch $RunDir $NodeId 'claimed'

        return @{
            success = $true
            data    = (New-ClaimResponseData -OpenRound $openRound -Stole $stole -Node $node -PruneNote $pruneNote -LockInfo $lockInfo)
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: report ===

function Invoke-Report {
    param([string]$RunDir)

    if ([string]::IsNullOrWhiteSpace($Worker)) { Write-ErrorResult "MISSING_WORKER" "-Worker (your label) is required" 1 }

    $cbJson = $null
    if (-not [string]::IsNullOrWhiteSpace($CallbackFile)) {
        $cf = $CallbackFile
        if (-not [System.IO.Path]::IsPathRooted($cf)) { $cf = Join-Path $repoRoot $cf }
        if (-not (Test-Path -LiteralPath $cf -PathType Leaf)) { Write-ErrorResult "CALLBACK_FILE_NOT_FOUND" "Callback file not found: $cf" 1 }
        $cbJson = [System.IO.File]::ReadAllText($cf, [System.Text.Encoding]::UTF8)
    }
    else {
        $cbJson = $Callback
    }
    if ([string]::IsNullOrWhiteSpace($cbJson)) { Write-ErrorResult "MISSING_CALLBACK" "-Callback (inline JSON) or -CallbackFile (recommended for non-ASCII) is required" 1 }

    try {
        $cb = $cbJson | ConvertFrom-Json
    }
    catch {
        Write-ErrorResult "CALLBACK_NOT_JSON" "Callback is not valid JSON: $($_.Exception.Message)" 1
    }

    # --- B2 channel separation (usage errors: not recorded, caller retries) ---
    # summary is a SUMMARY: full findings belong in a file referenced by full_report.
    # Without the cap, 2k+ char reports ride every status read / completion notice
    # into the Planner's context (the B2 pressure source observed in early evaluation replays).
    $summaryText = if ($null -ne $cb.PSObject.Properties["summary"]) { [string]$cb.summary } else { "" }
    if ($summaryText.Length -gt 600) {
        Write-ErrorResult "SUMMARY_TOO_LONG" "callback.summary is $($summaryText.Length) chars (limit 600). Write the FULL findings to a file under the run dir (e.g. report/workers/<node-id>.md), reference it via callback.full_report, and keep summary to verdict + key timestamps + <=3 findings." 1
    }
    $fullReport = $null
    if ($null -ne $cb.PSObject.Properties["full_report"] -and -not [string]::IsNullOrWhiteSpace([string]$cb.full_report)) {
        $fr = [string]$cb.full_report
        $frAbs = $fr
        if (-not [System.IO.Path]::IsPathRooted($frAbs)) { $frAbs = Join-Path $repoRoot $fr }
        if (-not (Test-Path -LiteralPath $frAbs -PathType Leaf)) { Write-ErrorResult "FULL_REPORT_NOT_FOUND" "callback.full_report not found: $frAbs" 1 }
        $fullReport = $fr
    }

    $lockInfo = Enter-RunLock $RunDir
    try {
        $manifest = Read-Manifest $RunDir
        if ($manifest.state -eq "concluded") {
            Write-ErrorResult "RUN_CONCLUDED" "Run concluded (outcome=$($manifest.concluded.outcome)); no further consumption." 1
        }
        $openRound = Get-OpenRound $RunDir
        if ($openRound -eq 0) { Write-ErrorResult "NO_OPEN_ROUND" "No open round; callbacks are only valid inside an open round." 1 }

        $readBack = Read-TreeEditable $RunDir
        $tree = $readBack.tree

        $entryId = "L$((Read-LedgerEntries $RunDir) + 1)"
        $now = Get-UtcNowIso
        $cbNodeId = if ($null -ne $cb.PSObject.Properties["node_id"]) { [string]$cb.node_id } else { $null }

        $node = $null
        if ($cbNodeId) { $node = Find-Node $tree $cbNodeId }

        if ($NodeId -and $NodeId -ne $cbNodeId) { Write-ErrorResult 'TARGET_CONFLICT' 'Callback node differs from NodeId.' 1 }
        if ($node) {
            Assert-RddOpen $RunDir $cbNodeId
            $binding = Read-RddState "$RunDir/state/claims/$cbNodeId.json"
            $token = if ($ClaimId) { $ClaimId } else { [string]$cb.claim_id }
            if (!$binding -or [string]$binding.dsh_session_id -cne [string]$env:DSH_SESSION_ID -or $binding.on_behalf_of) {
                Write-ErrorResult 'CLAIM_SESSION_MISMATCH' 'Reply from the owning session only.' 1
            }
            if (($token -or $binding.dispatch_id -or $binding.attempt -gt 1 -or $binding.stolen -or $binding.requires_token) -and (!$token -or $token -cne $binding.claim_id)) {
                Write-ErrorResult 'STALE_CLAIM' 'Use the claim_id issued for this attempt.' 1
            }
            if ($binding.worker -ne $Worker) { Write-ErrorResult 'CLAIM_OWNER_MISMATCH' 'Worker label does not match the current claim.' 1 }
            if ($binding.claim_id -and $binding.entry_id -and $node.status -in @('reported','done')) {
                return @{success=$true;data=@{accepted=$true;duplicate=$true;entry_id=$binding.entry_id}}
            }
        }
        # --- structural validation ---
        $problems = @(Test-CallbackStructure $cb)
        if ($problems.Count -gt 0 -or $null -eq $node) {
            if ($null -eq $node -and $problems.Count -eq 0) { $problems = @("node_id '$cbNodeId' does not exist in this run") }
            $entry = [ordered]@{
                entry_id    = $entryId
                round       = $openRound
                node_id     = $cbNodeId
                role        = if ($null -ne $node -and $node.role) { [string]$node.role } else { $null }
                worker      = $Worker
                reported_at = $now
                callback    = (Convert-PSObjectToHashtable $cb)
                validation  = [ordered]@{
                    status               = "invalid"
                    reasons               = $problems
                    confidence_clamped    = $false
                    range_check_failures  = @()
                    verdict_downgraded    = $false
                }
            }
            $line = ConvertTo-Json $entry -Depth 12 -Compress
            [System.IO.File]::AppendAllText((Get-LedgerPath $RunDir), $line + "`n", $script:Utf8NoBom)
            # read-back finish
            $all = @([System.IO.File]::ReadAllLines((Get-LedgerPath $RunDir)) | Where-Object { $_.Trim() -ne "" })
            try { $null = $all[-1] | ConvertFrom-Json } catch { Write-ErrorResult "LEDGER_READBACK_FAILED" "ledger.jsonl last line failed to parse after append" 3 }

            return @{
                success = $true
                data    = @{
                    run_id     = $RunId
                    entry_id   = $entryId
                    accepted   = $false
                    validation = $entry.validation
                    node_status = $(if ($node) { $node.status } else { "unknown-node" })
                    message    = "Callback rejected (structural). It is recorded in the ledger for audit; the node was NOT transitioned. Fix the callback and report again."
                    lock       = $lockInfo
                }
            }
        }

        # --- protocol state checks (usage errors: not recorded, caller must retry correctly) ---
        if ($node.status -ne "claimed") {
            Write-ErrorResult "NODE_NOT_CLAIMED" "Node $cbNodeId is '$($node.status)'; report requires the node to be claimed by you. done/reported nodes are never re-consumed." 1
        }
        if ([string]$node.claimed_by -ne $Worker) {
            Write-ErrorResult "CLAIM_OWNER_MISMATCH" "Node $cbNodeId is claimed by '$($node.claimed_by)', not '$Worker'. Only the current holder may report; a Planner can recover the node via claim -Steal." 1
        }

        # --- designed degradations ---
        $notes = @()
        $clamped = $false
        $downgradedVerdict = $false

        $confidence = [double]$cb.confidence
        if ($confidence -lt 0) { $confidence = 0.0; $clamped = $true; $notes += "confidence $($cb.confidence) < 0 clamped to 0" }
        if ($confidence -gt 1) { $confidence = 1.0; $clamped = $true; $notes += "confidence $($cb.confidence) > 1 clamped to 1" }

        $validCitations = @()
        $rangeFailures = @()
        foreach ($c in @($cb.citations)) {
            $res = Resolve-CitationRange ([string]$c.ref) @($manifest.ref_roots)
            if ($res.in_range) {
                $validCitations += @{ ref = $res.normalized_ref; locator = [string]$c.locator }
                if ($res.reason -ne '') { $notes += "citation '$($c.ref)' $res.reason" }
            }
            else {
                $rangeFailures += @{ ref = [string]$c.ref; locator = [string]$c.locator; reason = $res.reason }
            }
        }

        $verdict = [string]$cb.verdict
        if ($verdict -eq "done" -and $validCitations.Count -eq 0) {
            $verdict = "inconclusive"
            $downgradedVerdict = $true
            $notes += "verdict done downgraded to inconclusive: no in-range citation survived range check"
        }

        # Keep the worker claimed on missing evidence so it can retry in place.
        if ($verdict -eq 'done' -and $node.role -eq 'qa') {
            $issue = Get-RddQaEvidenceProblem $repoRoot $RunDir $cbNodeId $binding.claim_id $cb.extras.verification
            if ($issue) { Write-ErrorResult 'QA_TEST_EVIDENCE_REQUIRED' $issue 1 }
        }

        # --- R1' coverage manifest fill (task-dispatch-guide): notes only, never rejects ---
        $notes += @(Update-NodeManifestFill $RunDir ([string]$cb.node_id) $cb $now @($manifest.ref_roots))

        # --- R5 probe reconciliation (task-dispatch-guide): notes only, never rejects ---
        $notes += @(Get-ProbeReconciliationNotes $node $cb)

        # validation.status reflects actual DEGRADATIONS only (clamp / rejected
        # citations / verdict downgrade). Citation normalization notes are the
        # engine doing its job, not a callback defect.
        $validationStatus = "valid"
        if ($clamped -or $rangeFailures.Count -gt 0 -or $downgradedVerdict) { $validationStatus = "downgraded" }

        $finalCallback = [ordered]@{
            node_id        = [string]$cb.node_id
            verdict        = $verdict
            confidence     = $confidence
            summary        = [string]$cb.summary
            full_report    = $fullReport
            citations      = $validCitations
            next_suggestion = [string]$cb.next_suggestion
            extras         = (Convert-PSObjectToHashtable $cb.extras)
        }
        $entry = [ordered]@{
            entry_id    = $entryId
            round       = $openRound
            node_id     = [string]$cb.node_id
            role        = if ($node.role) { [string]$node.role } else { $null }
            auto_advance = [bool](Read-RddState "$RunDir/bridge.json").auto_advance
            claim_id    = $binding.claim_id
            worker      = $Worker
            reported_at = $now
            wake        = if ($null -ne $node.wake_count) { [int]$node.wake_count } else { 0 }
            duty        = if ($node.duty) { [string]$node.duty } else { $null }
            callback    = $finalCallback
            validation  = [ordered]@{
                status              = $validationStatus
                notes               = $notes
                confidence_clamped  = $clamped
                range_check_failures = $rangeFailures
                verdict_downgraded  = $downgradedVerdict
            }
        }

        # --- ledger append (append-only) + read-back ---
        $line = ConvertTo-Json $entry -Depth 12 -Compress
        [System.IO.File]::AppendAllText((Get-LedgerPath $RunDir), $line + "`n", $script:Utf8NoBom)
        $all = @([System.IO.File]::ReadAllLines((Get-LedgerPath $RunDir)) | Where-Object { $_.Trim() -ne "" })
        try { $null = $all[-1] | ConvertFrom-Json } catch { Write-ErrorResult "LEDGER_READBACK_FAILED" "ledger.jsonl last line failed to parse after append" 3 }

        # --- node transition (hardcoded whitelist: status/claim/report summary fields only) ---
        $node.status = "reported"
        $node.reported_at = $now
        $node.last_verdict = $verdict
        $node.last_confidence = $confidence
        $node.ledger_refs = @($node.ledger_refs) + $entryId
        Write-TreeFile $RunDir $tree
        $binding | Add-Member NoteProperty entry_id $entryId -Force
        Save-RddState "$RunDir/state/claims/$cbNodeId.json" $binding

        return @{
            success = $true
            data    = @{
                run_id     = $RunId
                entry_id   = $entryId
                accepted   = $true
                validation = $entry.validation
                node       = (Convert-NodeToPublicView $node)
                lock       = $lockInfo
            }
        }
    }
    finally {
        Exit-RunLock
    }
}

# === Command: status (read-only worker view) ===

function Invoke-LeafStatus {
    param([string]$RunDir)
    $manifest = Read-Manifest $RunDir
    $readBack = Read-TreeEditable $RunDir
    $tree = $readBack.tree
    $openRound = Get-OpenRound $RunDir

    if (-not [string]::IsNullOrWhiteSpace($NodeId)) {
        $node = Find-Node $tree $NodeId
        if ($null -eq $node) { Write-ErrorResult "NODE_NOT_FOUND" "Node not found: $NodeId" 2 }
        $nodeManifest = Read-NodeManifest $RunDir $NodeId
        $depDetail = @(Get-NodeDependencyDetail $tree $node)
        $blockedBy = @($depDetail | Where-Object { -not $_.satisfied } | ForEach-Object { $_.target })
        return @{
            success = $true
            data    = [ordered]@{
                run_id   = $RunId
                state    = $manifest.state
                round    = $openRound
                node     = (Convert-NodeToPublicView $node)
                waiting_upstream = Read-RddState "$RunDir/state/wait-$NodeId.json"
                frozen = ((Read-RddState "$RunDir/state/recover.json").nodes -contains $NodeId)
                dependencies = [ordered]@{
                    detail     = $depDetail
                    blocked_by = @($blockedBy)
                    satisfied  = ($blockedBy.Count -eq 0 -and $depDetail.Count -ge 0)
                }
                manifest = $nodeManifest
            }
        }
    }

    $nodes = @()
    foreach ($n in $tree.nodes) {
        $view = Convert-NodeToPublicView $n
        if ($n.status -eq 'pending') {
            $view['blocked_by'] = @((Get-NodeBlockedDeps $tree $n).blocked)
        }
        $nodes += $view
    }
    $blockedPending = @($nodes | Where-Object { $_.status -eq 'pending' -and @($_.blocked_by).Count -gt 0 })
    return @{
        success = $true
        data    = [ordered]@{
            run_id        = $RunId
            goal          = $manifest.goal
            state         = $manifest.state
            round         = $openRound
            budget        = $manifest.budget
            ref_roots     = @($manifest.ref_roots)
            nodes         = $nodes
            blocked_pending = @($blockedPending | ForEach-Object { $_.id })
            tree_read_from_backup = $readBack.used_backup
        }
    }
}

# === Dispatch ===

$runDir = Resolve-RunDir $RunId

if ($RunId -match '[\\/]|^\.\.?$' -or ($NodeId -and $NodeId -notmatch '^n[0-9]+$')) { Write-ErrorResult 'INVALID_TARGET' 'Invalid run or node identifier.' 1 }
try {
if ($Command -in @('claim','report')) {
    Enter-RddOperation $repoRoot $RunId
    Assert-RddActor $repoRoot $RunId 'worker' $NodeId
    if ($Command -eq 'claim' -and !(Test-RddChild)) {
        if (Test-Path -LiteralPath "$runDir/bridge.json") { Write-ErrorResult 'BRIDGE_CLAIM_REQUIRED' 'Use delivery-bridge claim for this run.' 1 }
        if ($Steal) { Assert-RddActor $repoRoot $RunId 'planner' $NodeId }
    }
}
switch ($Command) {
    "next"    { $result = Invoke-Next $runDir }
    "claim"   { $result = Invoke-Claim $runDir }
    "report"  {
        $result = Invoke-Report $runDir
        if ($result.data.accepted -and !$result.data.duplicate -and (Read-RddState "$runDir/bridge.json").auto_advance) {
            $env:RDD_CHILD_PERMIT = 'rdd-child-' + [guid]::NewGuid().ToString('N')
            $permit = [Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$env:RDD_CHILD_PERMIT)
            $advance = @{notice='attention';route='planner'}
            try {
                $raw = & "$PSScriptRoot/delivery-bridge.cmd" -Command tick -RunId $RunId -NodeId $result.data.node.id
                $reply = ($raw -join " ") | ConvertFrom-Json
                if ($reply.success) { $advance=$reply.data }
                else { $advance['error']=$reply.error }
            } catch { $advance['error']=$_.Exception.Message }
            finally { $permit.Dispose(); $env:RDD_CHILD_PERMIT=$null }
            Save-RddState "$runDir/state/advance-$($result.data.entry_id).json" $advance
            $result.data['advance']=$advance
        }
    }
    "status"  { $result = Invoke-LeafStatus $runDir }
}

} finally { Exit-RddOperation }
ConvertTo-PortableJson $result -Depth 14
exit 0
