# Recover a work branch only. Never restore whole-run snapshots over siblings.
function Invoke-RddRecovery($Dir) {
    $pending = "$Dir/state/recover.json"
    $treeFile = "$Dir/state/tree.json"
    $bridgeFile = "$Dir/bridge.json"
    $tree = Read-RddState $treeFile
    $manifest = Read-RddState "$Dir/manifest.json"
    if ($manifest.state -ne 'running') { Write-ErrorResult 'RUN_CONCLUDED' 'Create a linked correction with user approval.' 1 }
    $bound = Test-Path -LiteralPath $bridgeFile
    $acceptance = $null
    $wave = $null
    $files = @($treeFile,"$Dir/manifest.json","$Dir/state/planner.json","$Dir/state/recover.json")
    if ($bound) {
        $bridge = Require-Bridge $Dir
        $map = Get-NodeTaskStage $bridge $NodeId
        $acceptance = Get-ReworkSource $bridge $NodeId
        $archiveFile = Join-Path $bridge.archive 'task.json'
        $files += @($archiveFile,$bridgeFile)
        if ($acceptance) {
            Assert-AcceptanceRecovery $Dir $bridge $acceptance
        } elseif (!$map -or $bridge.tasks["$($map.task_id)"].stages[$map.stage] -ne $NodeId) {
            Write-ErrorResult 'REPLAN_REQUIRED' 'Select the current mapped slot. Superseded or structural mappings require replanning.' 1
        }
    }
    if ($bound -and !$acceptance) {
        $stage = Get-PlanStageOfTask $bridge.plan $map.task_id
        $archive = Read-RddState $archiveFile
        $task = @($archive.tasks | Where-Object id -eq $map.task_id)[0]
        if (!$task -or $task.lifecycle -eq 'deprecated') { Write-ErrorResult 'REPLAN_REQUIRED' 'Missing or deprecated task.' 1 }
        $phase = Get-RolePhase $map.stage ([bool]$bridge.tasks["$($map.task_id)"].stages.DEV) $task.phase
        if ($stage.acceptance_point.status -in @('passed','accepted','grafted') -or $bridge.acceptance.status -in @('grafted','passed','accepted')) {
            if ($map.stage -eq 'QA') { $phase='VERIFY' }
            $item=@{task_id=$map.task_id;phase=$phase;roles=@($map.stage);reason=$Reason}
            $wave=New-ReworkWave $Dir $bridge @{kind='recovery';stage_id=$stage.id} @($item) 'recover'
            Assert-RecoveryScope $Dir $bridge $wave.invalidate $wave.gates
        }
    }
    $target = @($tree.nodes | Where-Object id -eq $NodeId)[0]
    if (!$target -or $target.type -eq 'goal' -or !$target.parent) { Write-ErrorResult 'RECOVERY_TARGET' 'Select an existing branch below the root.' 1 }
    $ids = @($NodeId)
    if ($wave) { $ids += $wave.gates }
    if ($bound -and !$acceptance) {
        foreach ($pair in $bridge.tasks["$($map.task_id)"].stages.GetEnumerator()) {
            $other = Get-RolePhase $pair.Key ([bool]$bridge.tasks["$($map.task_id)"].stages.DEV) $task.phase
            if ([array]::IndexOf($script:PhaseOrder,$other) -gt [array]::IndexOf($script:PhaseOrder,$phase)) { $ids += $pair.Value }
        }
    }
    do {
        $count = $ids.Count
        foreach ($n in $tree.nodes) {
            if ($ids -contains $n.id) { continue }
            if ($ids -contains $n.parent -or @($n.depends_on | Where-Object { $ids -contains $_ }).Count) { $ids += $n.id }
        }
    } while ($ids.Count -gt $count)
    $affected = @($tree.nodes | Where-Object { $ids -contains $_.id })
    $busy = @()
    $unsupported = @()
    foreach ($n in $affected) {
        $file = "$Dir/state/dispatch-$($n.id).json"
        $claim = "$Dir/state/claims/$($n.id).json"
        $files += @($file,$claim,"$Dir/state/wait-$($n.id).json")
        $sent = Read-RddState $file
        if ($n.status -eq 'claimed' -or $sent.state -in @('reserved','unknown','sent')) {
            $busy += @{node=$n.id;session=(Read-RddState $claim).dsh_session_id;delivery=$sent}
        }
        if ($bound -and !$acceptance -and $n.id -notin $wave.gates) {
            $child = Get-NodeTaskStage $bridge $n.id
            if (!$child -or $child.task_id -ne $map.task_id -or $bridge.tasks["$($child.task_id)"].stages[$child.stage] -ne $n.id) { $unsupported += $n.id }
        }
    }
    $signature = @($files | ForEach-Object { if ([IO.File]::Exists($_)) { [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($_))) } else { '-' } }) -join '/'
    $key = [Text.Encoding]::UTF8.GetBytes("$RunId/$NodeId/$Reason/$signature")
    $version = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($key)).Replace('-','')
    $operation = Read-RddState $pending
    $plan = @{run=$RunId;target=$NodeId;reason=$Reason;nodes=$ids;in_flight=$busy;requires_plan=$unsupported;version=$version;pending=$operation;phase=$phase;after='pending';effects='Does not undo code or external actions.'}
    if ($wave) { $plan['invalidated_stages']=$wave.invalidate; $plan['retired_nodes']=$wave.gates; $plan['after']='reopen task and repeat acceptance' }
    if ($acceptance) { $plan['after']='repeat acceptance' }
    if (!$PreviewVersion) { return @{success=$true;data=$plan} }
    if ($PreviewVersion -ne $version -or !$Reason) { Write-ErrorResult 'PREVIEW_STALE' 'Preview again with the same reason.' 1 }
    if ($unsupported.Count) { Write-ErrorResult 'REPLAN_REQUIRED' 'Dependent tasks or acceptance gates require an explicit revised plan.' 1 }
    if ($bound) { $null = Enter-PlannerLease $Dir }
    if ($operation -and ($operation.target -ne $NodeId -or $operation.reason -ne $Reason)) {
        Write-ErrorResult 'RECOVERY_PENDING' 'Resume the previous operation first.' 1
    }
    if (!$operation) {
        $operation = @{id=[guid]::NewGuid().ToString('N');target=$NodeId;nodes=$ids;reason=$Reason;actor=$env:DSH_SESSION_ID;version=$version}
        Save-RddState "$Dir/state/before-$($operation.id).json" @{operation=$operation;nodes=$affected;task=$task;in_flight=$busy}
        Save-RddState $pending $operation
    }
    if ($busy.Count -and !$Stopped) { return @{success=$true;data=@{frozen=$true;operation=$operation;next='Confirm host writer stopped or isolated, preview again and use -Stopped.'}} }
    if ($wave -or $acceptance) {
        return Complete-AcceptanceRecovery $Dir $bridge $operation $busy $wave $acceptance
    }
    foreach ($n in $affected) {
        $n.status='pending'
        foreach ($key in @('claimed_by','claimed_at','reported_at','settled_at','settled_note','last_verdict','last_confidence','pruned_at','pruned_reason')) {
            if ($n.PSObject.Properties[$key]) { $n.$key=$null }
        }
        $n | Add-Member NoteProperty reset_at (Get-UtcNowIso) -Force
        Close-RddDispatch $Dir $n.id 'revoked'
        $wait = "$Dir/state/wait-$($n.id).json"
        if ($bound -and $n.id -ne $NodeId) { Save-RddState $wait @{upstream=$map.stage;reason=$Reason} }
        elseif ([IO.File]::Exists($wait)) { [IO.File]::Delete($wait) }
        if ($bound -and $bridge.pushes -and $bridge.pushes.Contains($n.id)) { $bridge.pushes[$n.id]['needs_repush']=$true }
    }
    Save-RddState $treeFile $tree
    if ($bound) {
        $keep = @($task.currentOwners | Where-Object { $_ -ne $map.stage -and $task.phase -eq $phase -and $_ -in $script:PhaseRoles[$phase] })
        $task.currentWorker=@($task.currentWorker | Where-Object { $_ -and $_.PSObject.Properties.Name -in $keep })
        $task.currentOwners=@($keep)+@($map.stage)
        $task.phase=$phase
        $task.lifecycle='active'
        Save-RddState $archiveFile $archive
        $bridge.pending_sync=@(Convert-ToSafeArray $bridge.pending_sync | Where-Object { $ids -notcontains $_.node })
        Write-BridgeFile $Dir $bridge
        $check = Read-RddState $archiveFile
        if (!@($check.tasks | Where-Object { $_.id -eq $map.task_id -and $_.currentOwners -contains $map.stage -and $_.lifecycle -eq 'active' }).Count) { throw 'Archive recovery incomplete' }
    }
    if (@((Read-RddState $treeFile).nodes | Where-Object { $ids -contains $_.id -and $_.status -ne 'pending' }).Count) { throw 'Tree recovery incomplete' }
    Save-RddState "$Dir/state/recovered-$($operation.id).json" @{operation=$operation;completed=Get-UtcNowIso;stopped=[bool]$Stopped;actor=$env:DSH_SESSION_ID}
    [IO.File]::Delete($pending)
    return @{success=$true;data=@{operation=$operation;recovered=$ids;next='Review status before dispatch.'}}
}
