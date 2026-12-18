# Shared by the four entry points. Child permits exist only for the duration
# of a synchronous engine call. Filesystem access still requires host isolation.
function Read-RddState($Path) {
    if ([IO.File]::Exists($Path)) { return ([IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop) }
}
function Replace-RddStateFile($TempFile,$Destination,$Backup) {
    [IO.File]::Replace($TempFile,$Destination,$Backup)
}
function Save-RddState($Path,$Value) {
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    $json = ConvertTo-Json -InputObject $Value -Depth 60 -ErrorAction Stop
    $encoding = [Text.UTF8Encoding]::new($false)
    try {
        [IO.File]::WriteAllText($tmp,$json,$encoding)
        $null = Read-RddState $tmp
        if (![IO.File]::Exists($Path)) {
            [IO.File]::Move($tmp,$Path)
        } else {
            $previous = [IO.File]::ReadAllBytes($Path)
            try {
                Replace-RddStateFile $tmp $Path "$Path.bak"
            } catch [UnauthorizedAccessException], [NotSupportedException] {
                # Some sandboxes allow writing an existing file but not replacing it.
                # Never truncate if Replace partly committed or another writer won.
                if (![IO.File]::Exists($tmp) -or ![IO.File]::Exists($Path) -or
                    ![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($previous,[IO.File]::ReadAllBytes($Path))) { throw }
                [IO.File]::WriteAllBytes("$Path.bak",$previous)
                if (![Collections.StructuralComparisons]::StructuralEqualityComparer.Equals($previous,[IO.File]::ReadAllBytes("$Path.bak"))) {
                    throw "Backup verification failed: $Path.bak"
                }
                # Open exclusively before modifying any bytes. Restore on short writes.
                $stream = [IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
                try {
                    $bytes = $encoding.GetBytes($json)
                    try {
                        $stream.Write($bytes,0,$bytes.Length)
                        $stream.SetLength($bytes.Length)
                        $stream.Flush($true)
                    } catch {
                        $stream.Position = 0
                        $stream.Write($previous,0,$previous.Length)
                        $stream.SetLength($previous.Length)
                        $stream.Flush($true)
                        throw
                    }
                } finally { $stream.Dispose() }
            }
        }
        if (![string]::Equals([IO.File]::ReadAllText($Path),$json,[StringComparison]::Ordinal)) {
            throw "State verification failed: $Path"
        }
    } finally {
        if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
    }
}
function Test-RddChild {
    if ($env:RDD_CHILD_PERMIT -notmatch '^rdd-child-[a-f0-9]{32}$') { return $false }
    try {
        $permit = [Threading.EventWaitHandle]::OpenExisting($env:RDD_CHILD_PERMIT)
        $permit.Dispose()
        return $true
    } catch { return $false }
}
function Enter-RddOperation($Root,$Id) {
    if (Test-RddChild) { return }
    $canonical = [IO.Path]::GetFullPath($Root).TrimEnd('/','\')
    $key = [Text.Encoding]::UTF8.GetBytes("$canonical/$Id".ToLowerInvariant())
    $name = 'rdd-op-' + [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($key))
    $script:rddOperation = [Threading.Mutex]::new($false,$name)
    try { $held = $script:rddOperation.WaitOne(45000) }
    catch [Threading.AbandonedMutexException] { $held = $true }
    if (!$held) { Write-ErrorResult 'RUN_BUSY' 'A write is in flight. Read status and retry.' 1 }
}
function Exit-RddOperation {
    if ($script:rddOperation) {
        $script:rddOperation.ReleaseMutex()
        $script:rddOperation.Dispose()
        $script:rddOperation = $null
    }
}
# DESIGN and VERIFY can share one QA node. Read the actual phase, never the callback's.
function Get-RddQaEvidenceProblem($Root,$Dir,$Id,$ClaimToken,$Verification) {
    $bridge = Read-RddState "$Dir/bridge.json"
    $mapping = $bridge.nodes.$Id
    if (!$mapping -or $mapping.stage -ne 'QA') { return }
    $taskFile = Join-Path $bridge.archive 'task.json'
    $task = @((Read-RddState $taskFile).tasks | Where-Object id -eq $mapping.task_id)[0]
    if (!$task) { return 'rdd-test: cannot resolve QA task phase.' }
    if ($task.phase -eq 'DESIGN') { return }
    if (!$task.phase -and @($task.currentOwners).Count -gt 1) { return }
    $ids = @($Verification.receipts)
    if (!$ids.Count -or @($ids | Where-Object { $_ -isnot [string] -or $_ -notmatch '^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$' }).Count) {
        return 'rdd-test: QA VERIFY 需要 extras.verification.receipts。用 rdd-test run --run <RunId> --node <NodeId> --status ready 定向验证并填入通过的回执 ID 数组。'
    }
    try {
        $run = Split-Path $Dir -Leaf
        $result = & node "$PSScriptRoot/../testing/verify-qa.mjs" $Root $run $Id $ClaimToken @ids
        if ($LASTEXITCODE -ne 0 -or ($result -join '') -ne 'OK') { return "rdd-test: $($result -join ' ')" }
    } catch { return "rdd-test: $($_.Exception.Message)" }
}

function Get-RddBindings($Root,$Sid) {
    if (!$Sid) { return }
    $base = Join-Path $Root '.rdd/goal-trees'
    if (![IO.Directory]::Exists($base)) { return }
    foreach ($dir in [IO.Directory]::GetDirectories($base)) {
        $id = Split-Path $dir -Leaf
        $planner = Read-RddState "$dir/state/planner.json"
        if ($planner.dsh_session_id -ceq $Sid) { [pscustomobject]@{kind='planner';run=$id} }
        foreach ($file in @(Get-ChildItem -LiteralPath "$dir/state" -Filter 'dispatch-*.json' -ErrorAction SilentlyContinue)) {
            $delivery = Read-RddState $file.FullName
            if ($delivery.session -ceq $Sid) { [pscustomobject]@{kind='worker';run=$id;node=$delivery.node;role=$delivery.role} }
        }
        foreach ($job in (Read-RddState "$dir/state/direct.json").jobs) {
            if ($job.session -ceq $Sid) { [pscustomobject]@{kind='direct';run=$id;node=$job.id} }
        }
        foreach ($item in (Read-RddState "$dir/sessions.json").sessions) {
            if ($item.session_id -ceq $Sid -and $item.role -ne 'PLANNER') {
                [pscustomobject]@{kind='worker';run=$id;node=$item.node;role=$item.role}
            }
        }
        if (![IO.Directory]::Exists("$dir/state/claims")) { continue }
        foreach ($file in [IO.Directory]::GetFiles("$dir/state/claims",'*.json')) {
            $claim = Read-RddState $file
            if ($claim.dsh_session_id -ceq $Sid) {
                [pscustomobject]@{kind='worker';run=$id;node=$claim.node_id;role=$claim.worker}
            }
        }
    }
}
function Assert-RddActor($Root,$Id,$Kind,$Target) {
    if (Test-RddChild) { return }
    $sid = $env:DSH_SESSION_ID
    $dir = Join-Path $Root ".rdd/goal-trees/$Id"
    if ($sid -and $Kind -ne 'flow' -and (Read-RddState (Get-RddFlowSessionPath $Root $sid))) {
        Write-ErrorResult 'MODE_MISMATCH' 'This session belongs to FLOW.' 1
    }
    $bound = @(Get-RddBindings $Root $sid)
    foreach ($b in $bound) {
        if ($Kind -eq 'planner' -and $b.kind -eq 'planner' -and $Id) { continue }
        if ($b.kind -eq 'direct' -or $b.run -ne $Id -or ($Kind -ne 'worker' -and $b.kind -ne $Kind)) {
            Write-ErrorResult 'MODE_MISMATCH' "Session is bound to TREE $($b.run) $($b.kind)." 1
        }
    }
    if ($Kind -eq 'worker' -and $bound.kind -contains 'planner' -and $Command -ne 'claim') {
        Write-ErrorResult 'PLANNER_CANNOT_CLAIM' 'Planner cannot perform worker actions.' 1
    }
    if ($Kind -eq 'planner') {
        $planner = Read-RddState "$dir/state/planner.json"
        if ($planner.dsh_session_id -and $planner.dsh_session_id -cne $sid -and !($Command -eq 'lease' -and $Acquire -and $Takeover -and $sid)) {
            Write-ErrorResult 'PLANNER_MISMATCH' 'Only the current Planner can write. Take over the lease explicitly.' 1
        }
    }
    if ($Kind -eq 'worker' -and $Target -and $bound.Count -and $bound.kind -contains 'worker' -and $bound.node -notcontains $Target) {
        $delivery = Read-RddState "$dir/state/dispatch-$Target.json"
        if (!$delivery -or $delivery.session -cne $sid) { Write-ErrorResult 'NODE_MISMATCH' 'Session has no dispatch for this node.' 1 }
    }
}
function New-RddDispatch($Dir,$Id,$RoleName,$SessionId) {
    $file = "$Dir/state/dispatch-$Id.json"
    $prior = Read-RddState $file
    if ($prior -and $prior.state -in @('reserved','sent','unknown')) { return $null }
    $rec = [ordered]@{id=[guid]::NewGuid().ToString('N'); node=$Id; role=$RoleName; session=$SessionId; state='reserved'; at=[datetime]::UtcNow.ToString('o')}
    Save-RddState $file $rec
    return $rec
}
function Complete-RddDispatch($Dir,$Rec,$Result) {
    $file = "$Dir/state/dispatch-$($Rec.node).json"
    $last = @(([string]$Result.text).Trim() -split '\r?\n')[-1]
    $receipt = $null
    if ($last -match '^\[result\]\s*(\{.*\})$') {
        try { $receipt = $Matches[1] | ConvertFrom-Json } catch {}
    }
    if ($receipt.sessionId) { $Rec.session=$receipt.sessionId }
    $Rec.state = if ($Result.exit -eq 0) { 'sent' }
        elseif (!$Rec.session -and $receipt.status -in @('rejected','preset-missing','no-session')) { 'unsent' }
        else { 'unknown' }
    Save-RddState $file $Rec
}
function Close-RddDispatch($Dir,$Id,$State) {
    $file = "$Dir/state/dispatch-$Id.json"
    $record = Read-RddState $file
    if ($record) { $record.state=$State; Save-RddState $file $record }
}
function Test-RddWaiting($Dir,$Id) {
    return [IO.File]::Exists("$Dir/state/wait-$Id.json")
}
function Assert-RddNoFlight($Dir,$Id) {
    if ((Read-RddState "$Dir/state/dispatch-$Id.json").state -in @('reserved','sent','unknown')) {
        Write-ErrorResult 'DISPATCH_IN_FLIGHT' 'Dispatch outstanding. Verify the session and use recover first.' 1
    }
}
function Assert-RddOpen($Dir,$Id) {
    if (Test-RddWaiting $Dir $Id) { Write-ErrorResult 'WAITING_UPSTREAM' 'Waiting for the preceding stage.' 1 }
    $freeze = Read-RddState "$Dir/state/recover.json"
    if ($freeze -and $freeze.nodes -contains $Id) { Write-ErrorResult 'RECOVERY_PENDING' 'Branch frozen for recovery.' 1 }
}

function Get-RddFlowSessionPath($Root,$Sid) {
    $digest = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$Sid))
    return Join-Path $Root ".rdd/flow-sessions/$([BitConverter]::ToString($digest)).json"
}
function Set-RddFlowSession($Root,$ArchiveDir,$Number,$RoleName,$Sid) {
    if (!$Sid -or !$Number -or $Number -lt 1) { return }
    $path = Get-RddFlowSessionPath $Root $Sid
    $null = [IO.Directory]::CreateDirectory((Split-Path $path -Parent))
    Save-RddState $path @{archive=$ArchiveDir;task=$Number;role=$RoleName}
}

function Find-ActiveBridgeRunForArchive {
    # add-task bridge-run gate (planner-midrun-derive): scan .rdd/goal-trees/*/bridge.json
    # for an ACTIVE (non-concluded) bridge run bound to this archive. Read-only state
    # probes (bridge.json / manifest.json) — the engine never writes bridge state.
    # The conclude verdict lives in the run's TOP-LEVEL manifest.json (goal-tree's
    # Get-ManifestPath: state=concluded + concluded{outcome,concluded_at,...}) — the
    # gate reads exactly that file: probing state/manifest.json (a path no run ever
    # has) left the gate shut forever after a conclude, so post-run add-task could
    # never return to the legacy path (QA defect R2, 2026-10-08 reopen).
    # Returns @{ run_id; archive } or $null. Path matching is case-insensitive and
    # tolerant of trailing slashes (bridge.archive stores the same absolute form the
    # promulgate resolved, so an exact normalized compare suffices).
    param([string]$ArchivePath, [string]$RepoRoot)
    $treesDir = Join-Path $RepoRoot ".rdd/goal-trees"
    if (-not (Test-Path -LiteralPath $treesDir -PathType Container)) { return $null }
    $resolved = (Resolve-Path -LiteralPath $ArchivePath -ErrorAction SilentlyContinue).Path
    if (-not $resolved) { $resolved = $ArchivePath }
    $norm = ([string]$resolved).TrimEnd('\', '/')
    foreach ($dir in @(Get-ChildItem -LiteralPath $treesDir -Directory -ErrorAction SilentlyContinue)) {
        $bPath = Join-Path $dir.FullName "bridge.json"
        if (-not (Test-Path -LiteralPath $bPath -PathType Leaf)) { continue }
        try { $b = [System.IO.File]::ReadAllText($bPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json }
        catch {
            if ($dir.Name -eq ('deliver-' + (Split-Path $ArchivePath -Leaf))) { Write-ErrorResult 'BRIDGE_CORRUPT' 'Cannot verify archive ownership.' 1 }
            continue
        }
        $bArch = ([string]$b.archive).TrimEnd('\', '/')
        if ([string]::IsNullOrWhiteSpace($bArch)) { continue }
        if (-not [string]::Equals($bArch, $norm, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $mPath = Join-Path $dir.FullName "manifest.json"
        if (Test-Path -LiteralPath $mPath -PathType Leaf) {
            try {
                $m = [System.IO.File]::ReadAllText($mPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
                if (([string]$m.state) -eq 'concluded') { continue }
            } catch { }
        }
        return @{ run_id = [string]$b.run_id; archive = $bArch }
    }
    return $null
}
