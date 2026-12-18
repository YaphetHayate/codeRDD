# Bridge-owned acceptance rework. Persist the decision before changing either
# state machine. Only the current wave lives in bridge.json; plan-log retains history.
function Get-ReworkSource($Bridge,$Id) {
    $source = Get-AcceptanceNodeInfo $Bridge $Id
    if ($source) { return $source }
    return Get-StageAcceptanceNodeInfo $Bridge $Id
}

function Test-ChainAwaitingStages($Bridge) {
    if ($Bridge.acceptance.status -ne 'planned') { return $false }
    foreach ($st in $Bridge.plan.stages) {
        if ($st.id -ne $Bridge.plan.stages[-1].id -and $st.acceptance_point.status -ne 'passed') { return $true }
    }
    return $false
}

function Assert-ReworkOpen($Wave) {
    if ($wave.state -eq 'prepared' -or $wave.targets.state -contains 'starting') {
        Write-ErrorResult 'REWORK_PENDING' 'Rework setup interrupted. Run tick before changing or claiming work.' 1
    }
}

function Read-ReworkTargets {
    if (!$File) {
        if (!$TaskId) { Write-ErrorResult 'MISSING_TASK_ID' 'Acceptance rollback needs -TaskId or -File with explicit targets.' 1 }
        return @{task_id=$TaskId;phase=$Phase;roles=@($To -split '\+');reason=$Reason;ref_entry=$RefEntry}
    }
    if ($TaskId -or $To -or $Phase -or $Reason -or $RefEntry) {
        Write-ErrorResult 'REWORK_FILE_CONFLICT' 'Use either -File or inline rollback fields.' 1
    }
    try {
        $path = (Resolve-Path -LiteralPath $File -ErrorAction Stop).ProviderPath
        $raw = [Text.UTF8Encoding]::new($false,$true).GetString([IO.File]::ReadAllBytes($path)).TrimStart([char]0xFEFF)
        $body = ConvertFrom-Json -InputObject $raw -ErrorAction Stop
        if (!$raw.TrimStart().StartsWith('{') -or $body.targets -isnot [array] -or !$body.targets.Count -or
            @($body.PSObject.Properties | Where-Object Name -ne 'targets').Count) { throw 'Expected {"targets":[...]}.' }
        foreach ($t in $body.targets) {
            if ($t -isnot [pscustomobject] -or @($t.PSObject.Properties | Where-Object { $_.Name -notin @('task_id','phase','roles','reason','ref_entry') }).Count -or
                ($t.task_id -isnot [int] -and $t.task_id -isnot [long]) -or $t.task_id -gt [int]::MaxValue -or $t.task_id -lt 1 -or $t.roles -isnot [array] -or
                $t.phase -isnot [string] -or $t.reason -isnot [string] -or ($null -ne $t.ref_entry -and $t.ref_entry -isnot [string])) { throw 'Invalid target fields.' }
            foreach ($r in $t.roles) { if ($r -isnot [string] -or $r -notmatch '^[a-z]+$') { throw 'Expected individual role names.' } }
        }
    } catch { Write-ErrorResult 'REWORK_FILE_INVALID' "Expected UTF-8 JSON with explicit targets. $_" 1 }
    return $body.targets
}

function Get-ReworkUpstream($Bridge,$Tid,$Selected) {
    $seen=@{}
    $queue=@($Tid)
    while ($queue.Count) {
        $next=@()
        foreach ($key in $queue) {
            if ($seen[$key]) { continue }
            $seen[$key]=$true
            foreach ($d in @(Convert-ToSafeArray $Bridge.tasks["$key"].dep_task_ids)) {
                if ($Selected -contains [int]$d) { [int]$d }
                $next += [int]$d
            }
        }
        $queue=$next
    }
}

function Resolve-ReworkTargets($Dir,$Bridge,$Source,$Items) {
    $flow = Read-ArchiveTasks $Bridge.archive
    $out=@()
    $chosen=@()
    foreach ($item in $Items) {
        $tid=[int]$item.task_id
        $stageInfo=Get-PlanStageOfTask $Bridge.plan $tid
        $task=Find-ArchiveTask $flow.tasks $tid
        if ($tid -lt 1 -or $chosen -contains $tid -or !$Bridge.tasks.Contains("$tid") -or !$stageInfo -or
            ($Source.stage_id -and $stageInfo.id -ne $Source.stage_id) -or $task.lifecycle -ne 'completed') {
            Write-ErrorResult 'REWORK_TARGET_INVALID' "Task #$tid must be unique, completed, mapped and in the failed acceptance scope." 1
        }
        if ([string]::IsNullOrWhiteSpace($item.reason)) { Write-ErrorResult 'MISSING_REASON' "Provide the failure reason for task #$tid." 1 }
        $roles=@(Test-RollbackTarget (($item.roles -join '+').ToUpperInvariant()) $item.phase)
        if ($roles.Count -ne $item.roles.Count) { Write-ErrorResult 'REWORK_TARGET_INVALID' 'Duplicate or empty role.' 1 }
        if ($item.ref_entry) { $null=Get-RddReworkDecision $Bridge $tid $item.ref_entry }
        foreach ($id in @($Bridge.tasks["$tid"].stages.Values)) {
            $slot=Read-TreeFullNode $Dir $id
            if ($slot.status -notin @('done','pruned') -or ($slot.status -eq 'pruned' -and (Test-WakeShapeBridge $Bridge))) {
                Write-ErrorResult 'REWORK_SLOT_INVALID' "Review task #$tid slot $id before rework." 1
            }
            Assert-RddNoFlight $Dir $id
        }
        $chosen+=$tid
        $out+=@{task_id=$tid;stage=$stageInfo.id;phase=$item.phase.ToUpperInvariant();roles=$roles;reason=$item.reason.Trim();ref_entry=$item.ref_entry;state='queued'}
    }
    foreach ($t in $out) {
        $t['upstream']=@(Get-ReworkUpstream $Bridge $t.task_id $chosen | Sort-Object -Unique)
    }
    return $out
}

function New-ReworkWave($Dir,$Bridge,$Source,$Items,$Origin) {
    if ((Read-RddState "$Dir/manifest.json").state -ne 'running') { Write-ErrorResult 'RUN_CONCLUDED' 'A concluded run cannot be reopened.' 1 }
    $prior=$Bridge.acceptance_rework
    if (($prior -and ($prior.state -ne 'running' -or $prior.targets.state -contains 'active' -or
        $prior.targets.state -contains 'starting' -or !$Source.stage_id)) -or @(Convert-ToSafeArray $Bridge.pending_sync).Count) {
        Write-ErrorResult 'REWORK_PENDING' 'Finish the current rework or pending sync first. See status and tick.' 1
    }
    $node=Read-TreeFullNode $Dir $NodeId
    $entry=Find-AcceptedCallback $Dir $node
    $targets=@(Resolve-ReworkTargets $Dir $Bridge $Source $Items)
    # A repeat stage verification can itself fail while later stages are
    # queued. Preserve their original evidence and dependency constraints.
    foreach ($t in $prior.targets) {
        if ($t.state -ne 'queued') { continue }
        if ($t.task_id -in $targets.task_id) { Write-ErrorResult 'REWORK_PENDING' 'Task already queued.' 1 }
        if (!$t.context) { $t['context']=@{source=$prior.source;entry_id=$prior.entry_id;summary=$prior.summary;kind=$prior.kind} }
        $targets+=$t
    }
    $invalid=@()
    foreach ($st in $Bridge.plan.stages) {
        if ($invalid.Count -or $st.id -in $targets.stage) { $invalid+=$st.id }
    }
    $gates=@($Bridge.plan.stages | Where-Object { $_.id -in $invalid -and $_.acceptance_point.node } | ForEach-Object { $_.acceptance_point.node })
    $gates+=@($Bridge.acceptance.accept_node,$Bridge.acceptance.integrate_node | Where-Object { $_ })
    $summary=[string]$entry.callback.summary
    if ($summary.Length -gt 1500) { $summary=$summary.Substring(0,1500) }
    return @{id=[guid]::NewGuid().ToString('N');source=$NodeId;origin=$Origin;kind=$Source.kind;entry_id=$entry.entry_id;continues=$prior.id
        summary=$summary;targets=$targets;invalidate=$invalid;gates=@($gates | Select-Object -Unique);state='prepared'}
}

function Clear-ReworkGates($Dir,$Bridge,$Wave) {
    foreach ($id in $Wave.gates) {
        $node=Read-TreeFullNode $Dir $id
        if ($node.status -eq 'pruned') { continue }
        $r=Invoke-GoalTree @('-Command','prune','-RunId',$Bridge.run_id,'-NodeId',$id,'-Reason',"acceptance invalidated: $($Wave.source) rework $($Wave.id)")
        if (!$r.json.success) { Write-ErrorResult 'INVALIDATION_PRUNE_FAILED' "Cannot invalidate $id. Retry with tick. $($r.text)" 1 }
    }
    foreach ($st in $Bridge.plan.stages) {
        if ($st.id -notin $Wave.invalidate) { continue }
        $ap=$st.acceptance_point
        if ($ap.status -ne 'planned') {
            $null=Add-PlanEvent $Dir 'deviation' 'acceptance_invalidated' $ap.node $null $st.id @{trigger=$Wave.origin;wave=$Wave.id}
        }
        $ap.status='planned'
        $ap.node=$null
    }
    $a=$Bridge.acceptance
    if ($Bridge.acceptance_retry.source -in $Wave.gates) { $Bridge.Remove('acceptance_retry') }
    if ($a -and $a.status -ne 'none') {
        $a.status='planned'
        foreach ($k in @('integrate_node','accept_node','conclusion','recorded_at','last_error','last_error_at')) { $a[$k]=$null }
    }
    $Wave.state='running'
    Write-BridgeFile $Dir $Bridge
}

function Get-ReworkContext($Bridge,$Tid) {
    $wave=$Bridge.acceptance_rework
    if (!$wave) { return }
    foreach ($t in $wave.targets) {
        if ($t.task_id -eq $Tid -and $t.state -in @('starting','active')) {
            $context=if ($t.context) { $t.context } else { $wave }
            return @{from_stage="$($context.kind) $($context.source)";reason=$t.reason;problems=@($context.summary | Where-Object { $_ })
                source=$context.source;entry_id=$context.entry_id;phase=$t.phase;roles=$t.roles;ref_entry=$t.ref_entry}
        }
    }
}

function Start-ReworkTarget($Dir,$Bridge,$Target,$Task) {
    $tid=$Target.task_id
    $st=Get-PlanStageOfTask $Bridge.plan $tid
    $dr=$st.design_review
    if ($dr -and $Target.phase -in @('REQ','DESIGN') -and $dr.status -ne 'planned') {
        Remove-InvalidatedDesignReviewNode $Bridge $dr.node $st.id
        $null=Add-PlanEvent $Dir 'deviation' 'design_review_invalidated' $dr.node $tid $st.id @{trigger='acceptance_rework'}
        $st.design_review=@{status='planned';node=$null;verdict=$null;reviewed_at=$null;basis=$null}
    }
    $Target.state='starting'
    Write-BridgeFile $Dir $Bridge
    $toRoles=$Target.roles -join '+'
    if ($Task.lifecycle -eq 'completed') {
        $route=Invoke-RddFlow @('-Command','set-route','-TaskId',"$tid",'-To',$toRoles,'-Phase',$Target.phase,'-Archive',$Bridge.archive)
        if (!$route.json.success) { Write-ErrorResult 'REWORK_ROUTE_FAILED' "Task #$tid remains pending. Retry with tick. $($route.text)" 1 }
    } elseif ($Task.lifecycle -ne 'active' -or $Task.phase -ne $Target.phase -or ($Task.currentOwners -join '+') -ne $toRoles) {
        Write-ErrorResult 'REWORK_ROUTE_CONFLICT' "Task #$tid changed during rework. Inspect status." 1
    }
    $script:DesignReviewFlowTasksCache=$null
    $redo=Get-ReworkContext $Bridge $tid
    $ids=@()
    foreach ($r in $Target.roles) {
        $old=$Bridge.tasks["$tid"].stages[$r]
        $status=if ($old) { (Read-TreeFullNode $Dir $old).status }
        if ($status -in @('claimed','reported')) { Write-ErrorResult 'REWORK_SLOT_INVALID' "Task #$tid has a live $r writer." 1 }
        if ($status -eq 'pending') {
            $Bridge=Set-WakeRedoAppendix $Dir $Bridge $old (New-WakeRedoAppendix $redo)
            $ids+=$old
            continue
        }
        $g=Invoke-GraftNextStage $Dir $Bridge $Task $Bridge.goal_root $r -RedoContext $redo
        if (!$g.success) { Write-ErrorResult 'REWORK_GRAFT_FAILED' "Task #$tid role $r. Retry with tick. $($g.error)" 1 }
        $ids+=$g.node_id
    }
    $Target['nodes']=$ids
    $Target.state='active'
    Write-BridgeFile $Dir $Bridge
}

function Update-AcceptanceRework($Dir,$Bridge) {
    $wave=$Bridge.acceptance_rework
    if (!$wave) { return }
    if ($wave.state -eq 'prepared') { Clear-ReworkGates $Dir $Bridge $wave }
    $flow=Read-ArchiveTasks $Bridge.archive
    $changed=$false
    foreach ($t in $wave.targets) {
        $task=Find-ArchiveTask $flow.tasks $t.task_id
        if ($t.state -eq 'active' -and $task.lifecycle -eq 'completed') { $t.state='done'; $changed=$true }
    }
    $waiting=@($wave.targets | Where-Object state -ne 'done' | ForEach-Object { $_.task_id })
    if (!$waiting.Count) {
        $null=Add-PlanEvent $Dir 'progress' 'rework_completed' $wave.source $null $null @{wave=$wave.id}
        $Bridge.Remove('acceptance_rework')
        Write-BridgeFile $Dir $Bridge
        return
    }
    foreach ($t in $wave.targets) {
        if ($t.state -notin @('starting','queued')) { continue }
        if (@($t.upstream | Where-Object { $_ -in $waiting }).Count) { continue }
        if (@(Get-PlanGateBlockers $Bridge $t.task_id).Count) { continue }
        $task=Find-ArchiveTask $flow.tasks $t.task_id
        Start-ReworkTarget $Dir $Bridge $t $task
        $changed=$false
    }
    if ($changed) { Write-BridgeFile $Dir $Bridge }
}

function Assert-ReworkGates($Dir,$Wave) {
    $tree=Read-RddState "$Dir/state/tree.json"
    if (@($tree.nodes | Where-Object { $_.parent -in $Wave.gates -and $_.status -ne 'pruned' }).Count) {
        Write-ErrorResult 'REPLAN_REQUIRED' 'Review the acceptance child branches before invalidating their parent.' 1
    }
    foreach ($id in $Wave.gates) {
        Assert-RddOpen $Dir $id
        Assert-RddNoFlight $Dir $id
        $node=Read-TreeFullNode $Dir $id
        if (!$node -or $node.status -eq 'claimed') { Write-ErrorResult 'RECOVER_REQUIRED' "Review acceptance writer $id with recover first." 1 }
    }
}

function Start-AcceptanceRework($Dir,$Bridge,$Wave) {
    Assert-ReworkGates $Dir $Wave
    # Carried work keeps its original ruling, including the original source entry.
    $decided=@($Wave.targets | Where-Object { !$_.context })
    $names=@($decided | ForEach-Object { "#$($_.task_id) $($_.phase) $($_.roles -join '+')" }) -join ', '
    $why=@($decided | ForEach-Object { "#$($_.task_id) $($_.reason)" }) -join ' / '
    $Bridge['acceptance_rework']=$Wave
    Write-BridgeFile $Dir $Bridge
    $null=Add-PlanEvent $Dir 'deviation' 'acceptance_rework' $Wave.source $null $null $Wave
    $audit=Add-OrchestrationRuling $Bridge.archive $Bridge.run_id $Wave.origin "Acceptance $($Wave.source) ($($Wave.entry_id)) -> $names" $why @('reclaim','rollback','recover')
    $push=Invoke-AutoDispatch $Dir $Bridge $Wave.origin $false
    $ids=@($Wave.targets | ForEach-Object { $_.nodes } | Where-Object { $_ })
    $push.Remove('bridge')
    return @{success=$true;data=@{run_id=$Bridge.run_id;mode='acceptance_rework';node_id=$Wave.source;rebuilt_nodes=$ids
        targets=$Wave.targets;auto_push=$push;warnings=@($audit.warning | Where-Object { $_ })}}
}

function Invoke-AcceptanceRollback($Dir,$Bridge,$Source) {
    $n=Read-TreeFullNode $Dir $NodeId
    $negative=$Source.kind -eq 'accept' -and $n.status -eq 'done' -and
        ($Bridge.acceptance.conclusion -eq '不通过' -or (Read-AcceptanceConclusion $Bridge.archive) -eq '不通过')
    if (!$negative -and ($n.status -ne 'reported' -or $n.last_verdict -ne 'failed')) {
        Write-ErrorResult 'ACCEPTANCE_FAILURE_REQUIRED' 'Use rollback for failed acceptance. Use reclaim for a rejected report or recover for misoperation.' 1
    }
    if (Test-Path "$Dir/state/recover.json") { Write-ErrorResult 'RECOVERY_PENDING' 'Finish recovery first.' 1 }
    $wave=New-ReworkWave $Dir $Bridge $Source @(Read-ReworkTargets) 'rollback'
    $null=Enter-PlannerLease $Dir
    return Start-AcceptanceRework $Dir $Bridge $wave
}

function Invoke-AcceptanceReclaim($Dir,$Bridge,$Source,[switch]$Recovery) {
    $node=Read-TreeFullNode $Dir $NodeId
    if ($Source.kind -eq 'integrate' -and $Bridge.acceptance.accept_node) {
        Write-ErrorResult 'REPLAN_REQUIRED' 'Select the current overall acceptance node.' 1
    }
    $why=$Reason
    $issues=@()
    if ($RefEntry -and !$Recovery) { Write-ErrorResult 'DECISION_REF_INVALID' 'Set ref_entry on the affected rollback target.' 1 }
    if (!$Recovery) {
        if ($node.status -eq 'claimed') {
            $null=Test-ReclaimLiveness $RunId $NodeId $node $Dir $UserVerdict
        } elseif ($node.status -eq 'reported') {
            $issues=@(Test-SettleEvidence $Dir $node $NodeId $Bridge)
            if (!$issues.Count) { Write-ErrorResult 'RECLAIM_NOT_NEEDED' 'Evidence passed. Settle the delivery or preview recover.' 1 }
            if (!$why) { $why=$issues -join ' / ' }
        } else { Write-ErrorResult 'RECLAIM_NOT_POSSIBLE' 'Select a claimed or rejected acceptance node.' 1 }
    }
    if (!$why) { $why='Repeat acceptance with a fresh claim.' }
    $record=Find-AcceptedCallback $Dir $node
    $r=Invoke-GoalTree @('-Command','reset','-RunId',$RunId,'-NodeId',$NodeId,'-Reason',$why)
    if (!$r.json.success) { Write-ErrorResult 'RECLAIM_TREE_FAILED' $r.text 1 }
    if ($Source.kind -eq 'accept') {
        $Bridge.acceptance.conclusion=$null
        $Bridge.acceptance.recorded_at=$null
    }
    foreach ($st in $Bridge.plan.stages) {
        if ($st.acceptance_point.node -eq $NodeId) { $st.acceptance_point.status='grafted' }
    }
    $Bridge['acceptance_retry']=@{source=$NodeId;entry_id=$record.entry_id;reason=$why;problems=@($issues | Where-Object { $_ })}
    $Bridge=Set-WakeRedoAppendix $Dir $Bridge $NodeId "重新执行验收并提交新回报。$why"
    $null=Add-PlanEvent $Dir 'deviation' 'acceptance_retry' $NodeId $null $Source.stage_id $Bridge.acceptance_retry
    $audit=Add-OrchestrationRuling $Bridge.archive $RunId $Command "Repeat acceptance $NodeId ($($record.entry_id))" $why @('reclaim','rollback','recover')
    $push=Invoke-AutoDispatch $Dir $Bridge $Command (-not [bool]$NoReuse)
    $push.Remove('bridge')
    return @{success=$true;data=@{node_id=$NodeId;mode='acceptance_retry';auto_push=$push;warnings=@($audit.warning | Where-Object { $_ })}}
}

# Share the normal recovery preview, version fence, writer freeze and snapshots.
function Assert-RecoveryScope($Dir,$Bridge,$Stages,$Gates) {
    $tree=Read-RddState "$Dir/state/tree.json"
    foreach ($n in $tree.nodes) {
        if ($n.parent -in $Gates -and $n.status -ne 'pruned') {
            Write-ErrorResult 'REPLAN_REQUIRED' "Acceptance has a child $($n.id). Review that branch first." 1
        }
        $mapped=Get-NodeTaskStage $Bridge $n.id
        if (!$mapped) { continue }
        $st=Get-PlanStageOfTask $Bridge.plan $mapped.task_id
        if ($st.id -notin $Stages) { continue }
        if ($n.status -in @('reported','claimed')) {
            Write-ErrorResult 'REPLAN_REQUIRED' "Resolve downstream work $($n.id) before invalidating its gate." 1
        }
        Assert-RddNoFlight $Dir $n.id
    }
}

function Assert-AcceptanceRecovery($Dir,$Bridge,$Source) {
    if ($Source.kind -eq 'integrate' -and $Bridge.acceptance.accept_node) {
        Write-ErrorResult 'REPLAN_REQUIRED' 'Select the current overall acceptance node.' 1
    }
    if ($Source.stage_id) {
        $st=@($Bridge.plan.stages | Where-Object id -eq $Source.stage_id)[0]
        if ($st.acceptance_point.status -eq 'passed') {
            Write-ErrorResult 'REPLAN_REQUIRED' 'Preview recovery on the affected completed task to invalidate downstream gates.' 1
        }
    }
}

function Complete-AcceptanceRecovery($Dir,$Bridge,$Operation,$Busy,$Wave,$Source) {
    foreach ($writer in $Busy) {
        Close-RddDispatch $Dir $writer.node 'revoked'
        if ($Wave) {
            $reset=Invoke-GoalTree @('-Command','reset','-RunId',$RunId,'-NodeId',$writer.node,'-Reason',$Reason)
            if (!$reset.json.success) { Write-ErrorResult 'RECOVERY_PENDING' $reset.text 1 }
        }
    }
    # Keep the run mutex through the handoff. The new wave is durable before
    # the first prune, and tick resumes any incomplete task routes.
    [IO.File]::Delete("$Dir/state/recover.json")
    if ($Wave) { $result=Start-AcceptanceRework $Dir $Bridge $Wave }
    else { $result=Invoke-AcceptanceReclaim $Dir $Bridge $Source -Recovery }
    Save-RddState "$Dir/state/recovered-$($Operation.id).json" @{operation=$Operation;completed=Get-UtcNowIso;stopped=[bool]$Stopped;actor=$env:DSH_SESSION_ID}
    $result.data['operation']=$Operation
    $result.data['recovered']=$Operation.nodes
    return $result
}
