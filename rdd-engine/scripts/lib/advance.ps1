# Called only as a child of an accepted report while the run mutex is held.
function Invoke-RddAdvance {
    $dir = Get-BridgeRunDir $RunId
    $bridge = Require-Bridge $dir
    if ($bridge.acceptance_rework) { Assert-ReworkOpen $bridge.acceptance_rework }
    $node = Read-TreeFullNode $dir $NodeId
    $claim = Read-RddState "$dir/state/claims/$NodeId.json"
    $map = Get-NodeTaskStage $bridge $NodeId
    if (!(Test-RddChild) -or !$bridge.auto_advance -or !$claim.entry_id -or !$map -or $node.status -ne 'reported' -or
        @($node.ledger_refs)[-1] -ne $claim.entry_id -or @(Convert-ToSafeArray $bridge.pending_sync).Count -or
        (Test-Path "$dir/state/recover.json")) {
        Write-ErrorResult 'PLANNER_REQUIRED' 'Advance requires a current report with a clean routing state.' 1
    }
    $cb = (Find-AcceptedCallback $dir $node).callback
    if ($cb.extras.request -or $cb.extras.blocked -or $cb.extras.scope_change -or $cb.extras.conflict) {
        Write-ErrorResult 'PLANNER_REQUIRED' 'Scope, conflict or support request.' 1
    }
    $task = Find-ArchiveTask (Read-ArchiveTasks $bridge.archive).tasks $map.task_id
    $stage = Get-PlanStageOfTask $bridge.plan $map.task_id
    $planner = (Read-RddState "$dir/state/planner.json").dsh_session_id
    $env:DSH_SESSION_ID = $planner
    $script:Session = if ($planner) { "dsh-$planner" } else { 'engine' }
    $script:automatic = $true
    $route = 'settle'
    if ($cb.verdict -eq 'failed' -and $cb.extras.reject_to -eq 'DEV' -and $map.stage -eq 'QA' -and $task.phase -eq 'VERIFY' -and
        $cb.extras.defect -eq 'implementation' -and $cb.extras.verification -and @($task.currentOwners).Count -eq 1) {
        $dev = $bridge.tasks["$($map.task_id)"].stages.DEV
        $prior = Read-TreeFullNode $dir $dev
        if (!$dev -or $prior.status -ne 'done' -or [int]$node.wake_total -gt 2 -or !$cb.citations) {
            Write-ErrorResult 'PLANNER_REQUIRED' 'No unique completed DEV or repeated failure.' 1
        }
        foreach ($c in $cb.citations) {
            if (!$c.ref -or !$c.locator -or ![IO.File]::Exists((Join-Path $repoRoot $c.ref))) { Write-ErrorResult 'PLANNER_REQUIRED' 'Missing defect evidence.' 1 }
        }
        Test-SettleConflictGate -RunDir $dir -Bridge $bridge -NodeIdText $NodeId
        $script:To='DEV'
        $script:Phase='IMPL'
        $script:Reason=$cb.summary
        $result = Invoke-BridgeRollback
        $route = 'rework'
    } elseif ($cb.verdict -eq 'done' -and !$cb.extras.reject_to) {
        $result = Invoke-BridgeSettle
    } else { Write-ErrorResult 'PLANNER_REQUIRED' 'Unresolved delivery.' 1 }
    $next = Require-Bridge $dir
    $updated = Get-PlanStageOfTask $next.plan $map.task_id
    $tasks = (Read-ArchiveTasks $next.archive).tasks
    $remaining = @($tasks | Where-Object { $_.id -in $updated.task_ids -and $_.lifecycle -eq 'active' })
    $review = $updated.design_review
    $decision = ($review -and $review.status -in @('pending','ready','planned') -and
        !@($remaining | Where-Object { $_.phase -in @('REQ','DESIGN') }).Count)
    $issues = @($result.data.warnings | Where-Object { $_ }) + @($result.data.auto_push.failed | Where-Object { $_ }) +
        @(Convert-ToSafeArray $next.pending_sync) + @($result.data.auto_push.skipped | Where-Object { $_ -match 'wake_total_exhausted|dispatch_unknown|dispatch_reserved|conflict' })
    if ($next.no_push) { $issues += 'manual_dispatch_required' }
    $notice = if ($issues.Count) { 'attention' } elseif (!$remaining.Count -or $decision) { 'stage' } else { 'quiet' }
    return @{success=$true;data=@{route=$route;notice=$notice;stage=$stage.id;remaining=$remaining.Count;issues=$issues}}
}
