# Writers serialize on the project lock. Readers verify the release pointer and journal.
function Invoke-UxEngine($Request) {
    $Request.root = [IO.Path]::GetFullPath($repoRoot)
    $oldEncoding = $OutputEncoding
    $oldConsole = [Console]::OutputEncoding
    try {
        $OutputEncoding = [Text.UTF8Encoding]::new($false)
        [Console]::OutputEncoding = $OutputEncoding
        $json = ConvertTo-Json -InputObject $Request -Depth 12 -Compress
        $out = $json | & node "$PSScriptRoot/ux-merge.mjs"
        $code = $LASTEXITCODE
        $answer = $out | ConvertFrom-Json -ErrorAction Stop
        if (!$answer -or ($code -ne 0 -and $answer.success)) { throw 'Invalid UX engine response' }
        return $answer
    } finally { $OutputEncoding = $oldEncoding; [Console]::OutputEncoding = $oldConsole }
}

function Get-UxDesignWait($ArchiveDir,$Number) {
    $plan = Read-RddState (Join-Path $ArchiveDir 'design/ux-plan.json')
    if (!$plan) { return }
    if ($plan.workspace -cnotmatch '^[a-z0-9][a-z0-9_-]{0,79}$') { return 'invalid ux-plan.workspace' }
    $assigned = @($plan.modules | Where-Object { $_.task -eq $Number })
    if (!$assigned.Count) { return 'unassigned UX task' }
    $w = Read-RddState (Join-Path $repoRoot ".rdd/visual-workspaces/$($plan.workspace)/workspace.json")
    $done = @()
    if ($w -and $w.archive -eq $ArchiveDir -and !$w.receipt) {
        $done = @($w.branches | Where-Object { $_.status -eq 'merged' } | ForEach-Object { $_.view })
    }
    foreach ($m in $assigned) {
        foreach ($d in $m.dependsOn) {
            if ($assigned.id -notcontains $d -and $done -notcontains $d) { $d }
        }
    }
}

function Assert-UxDesignReady($ArchiveDir,$Number,$Stage) {
    if ($Stage -ne 'UX') { return }
    $waiting = @(Get-UxDesignWait $ArchiveDir $Number)
    if ($waiting.Count) { Write-ErrorResult 'UX_DEPENDENCY' "Waiting for UX modules: $($waiting -join ', ')" 1 }
}

function Get-UxTaskContext($ArchiveDir,$Number,$Stage) {
    if ($Stage -eq 'UX') {
        $plan = Read-RddState (Join-Path $ArchiveDir 'design/ux-plan.json')
        if ($plan) {
            return @{workspace=$plan.workspace; modules=@($plan.modules | Where-Object { $_.task -eq $Number }); waiting=@(Get-UxDesignWait $ArchiveDir $Number)}
        }
    }
    if ($Stage -ne 'DEV') { return }
    $index = Read-RddState (Join-Path $ArchiveDir 'design/mockups/final-index.json')
    if (!$index.boundaries -or @($index.boundaries.task) -notcontains $Number) { return }
    $answer = Invoke-UxEngine @{action='handoff';archive=$ArchiveDir;task=[int]$Number}
    if (!$answer.success) { Write-ErrorResult 'UX_HANDOFF_INVALID' $answer.error.message 1 }
    return $answer.data
}

function Test-UxFinalMergeReceipt($ArchiveDir,$Number) {
    try {
        $r = Invoke-UxEngine @{action='verify';archive=$ArchiveDir;task=[int]$Number}
        if ($r.success -ne $true) { return "ux_merge gate: $($r.error.code) $($r.error.message)" }
    } catch { return "ux_merge gate: $($_.Exception.Message)" }
}

function Assert-UxExit($Dir,$Row,$Dest) {
    if (@($Row.currentOwners) -notcontains 'UX' -or @($Dest) -contains 'UX') { return }
    $problem = Test-UxFinalMergeReceipt $Dir $Row.id
    if ($problem) { Write-ErrorResult 'HANDOFF_GATE_REJECTED' $problem 1 }
}

function Invoke-UxMerge {
    if (!$Workspace) { Write-ErrorResult 'UX_WORKSPACE_REQUIRED' 'Specify -Workspace.' 1 }
    if ($AutoMode -and $Action -ne 'init') { Write-ErrorResult 'UX_MODE' 'AutoMode only applies at init.' 1 }
    $sid = $env:DSH_SESSION_ID
    $boundArchive = ''
    $automatic = [bool]$AutoMode
    if ($RunId) {
        $dir = Get-BridgeRunDir $RunId
        $bridge = Require-Bridge $dir
        $boundArchive = $bridge.archive
        $automatic = $bridge.auto_mode.enabled -eq $true
        if ($AutoMode -and !$automatic) { Write-ErrorResult 'UX_MODE' 'This run is manual.' 1 }
        if ($NodeId) {
            Assert-RddActor $repoRoot $RunId 'worker' $NodeId
            $mapped = Get-NodeTaskStage $bridge $NodeId
            $claim = Read-RddState "$dir/state/claims/$NodeId.json"
            if ($mapped.stage -ne 'UX' -or !$ClaimId -or $claim.claim_id -cne $ClaimId -or $claim.dsh_session_id -cne $sid -or
                ($TaskId -and $mapped.task_id -ne $TaskId) -or (Read-TreeFullNode $dir $NodeId).status -ne 'claimed') {
                Write-ErrorResult 'CLAIM_REQUIRED' 'Use the active UX claim.' 1
            }
            $TaskId = [int]$mapped.task_id
        } else { Assert-RddActor $repoRoot $RunId 'planner' '' }
    } else {
        Assert-RddActor $repoRoot '' 'flow' ''
        if ($sid) {
            $binding = Read-RddState (Get-RddFlowSessionPath $repoRoot $sid)
            if ($binding) {
                if ($binding.role -ne 'UX' -or ($TaskId -and $binding.task -ne $TaskId) -or $AutoMode) {
                    Write-ErrorResult 'FLOW_TARGET_MISMATCH' 'Use the bound UX task. Workers cannot enable automatic approval.' 1
                }
                $boundArchive = $binding.archive
                $TaskId = [int]$binding.task
            }
        }
    }
    $target = if ($Archive) { $Archive } else { $boundArchive }
    if (!$target -and $Workspace -cmatch '^[a-z0-9][a-z0-9_-]{0,79}$') {
        $target = (Read-RddState (Join-Path $repoRoot ".rdd/visual-workspaces/$Workspace/workspace.json")).archive
    }
    if ($target -and ![IO.Path]::IsPathRooted($target)) { $target = Join-Path $repoRoot $target }
    if ($target -and !$RunId -and (Find-ActiveBridgeRunForArchive $target $repoRoot)) {
        Write-ErrorResult 'TREE_OWNS_ARCHIVE' 'Specify the active RunId.' 1
    }
    $request = @{
        action=$Action.ToLowerInvariant();workspace=$Workspace;archive=[string]$target;boundArchive=$boundArchive
        task=$TaskId;branch=$Branch;page=$Page;state=$ViewState;draftId=$DraftId;verdict=$UserVerdict;nonce=$Nonce
        auto=$automatic;actor=$(if ($sid) { $sid } else { [Environment]::UserName });run=[string]$RunId;reason=$Reason
    }
    return Invoke-UxEngine $request
}
