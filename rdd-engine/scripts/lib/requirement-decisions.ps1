# Requirement decisions are an archive ledger projection. Run and node are
# provenance, so a new run can read and reuse a decision from an earlier one.
function Initialize-RddDecisionTarget {
    if ($RunId) {
        $bridge = Require-Bridge (Get-BridgeRunDir $RunId)
        $boundArchive = Resolve-DecisionArchive $bridge.archive
        if ($Archive -and (Resolve-DecisionArchive $Archive) -ne $boundArchive) {
            Write-ErrorResult 'DECISION_TARGET' 'The run and the archive do not match.' 1
        }
        $script:Archive = $boundArchive
    }
    $script:Archive = Resolve-DecisionArchive $Archive
    $project = [IO.Path]::GetFullPath($repoRoot).TrimEnd('/','\') + [IO.Path]::DirectorySeparatorChar
    if (!$Archive.StartsWith($project, [StringComparison]::OrdinalIgnoreCase)) {
        Write-ErrorResult 'DECISION_TARGET' 'Use an archive inside the current project.' 1
    }
    if ($RequirementId -notmatch '^[\p{L}\p{N}][\p{L}\p{N}._-]{0,119}$' -or
        !(Test-Path -LiteralPath "$Archive/requirements/$RequirementId.md" -PathType Leaf)) {
        Write-ErrorResult 'DECISION_REQUIREMENT' 'Use the stable requirement ID from requirements/<id>.md.' 1
    }
    if (($script:topicDecision -or $Topic) -and $Topic -notmatch '^[a-z0-9][a-z0-9._-]{0,119}$') {
        Write-ErrorResult 'DECISION_TOPIC' 'Pass a stable topic ID such as rejection-state.' 1
    }
    $script:RequirementId = $RequirementId.ToLowerInvariant()
    if ($Topic) { $script:Topic = $Topic.ToLowerInvariant() }
}

function Assert-RddRequirementTarget([string]$Ref) {
    if (($Ref -replace '\\','/') -ne "requirements/$RequirementId.md") {
        Write-ErrorResult 'DECISION_REQUIREMENT_MISMATCH' 'The current assignment belongs to a different requirement.' 1
    }
}

# Only effective shared conclusions travel with a requirement. Legacy proposals,
# role-local records and adoptions remain in the archive for audit.
function Get-RddTaskDecisions([string]$Folder, [string]$Requirement, [string]$Key) {
    if (!$Folder -or !$Requirement) { return }
    $path = Join-Path $Folder 'decisions.jsonl'
    if (![IO.File]::Exists($path)) { return }
    $id = [IO.Path]::GetFileNameWithoutExtension($Requirement)
    $topics = [ordered]@{}
    foreach ($line in [IO.File]::ReadLines($path)) {
        if (!$line.Contains('requirement_decision')) { continue }
        try { $row = ConvertFrom-Json -InputObject $line -ErrorAction Stop }
        catch { continue }
        if ($row.kind -ne 'requirement_decision' -or $row.requirement_id -ne $id -or !$row.topic) { continue }
        if ($Key -and $row.topic -ne $Key) { continue }
        if ($row.decider -in @('user','planner')) { $topics[$row.topic] = $row }
    }
    foreach ($row in $topics.Values) {
        if ($Key) { $row; continue }
        [ordered]@{topic=$row.topic; entry_id=$row.entry_id; decider=$row.decider; decision=$row.decision}
    }
}

function Get-RddRequirementDecisions {
    $topics = @(Get-RddTaskDecisions $Archive "$RequirementId.md" $Topic)
    return @{success=$true;data=@{requirement_id=$RequirementId; topics=$topics}}
}

function Get-RddDecisionBrief([string]$Folder, [string]$Requirement) {
    $items = @(Get-RddTaskDecisions $Folder $Requirement)
    if (!$items.Count) { return '' }
    $id = [IO.Path]::GetFileNameWithoutExtension($Requirement)
    $body = ''
    $included = @()
    foreach ($item in $items) {
        $value = ([string]$item.decision -replace '\s+', ' ').Trim()
        $line = " [$($item.entry_id) $($item.decider) $($item.topic)] $value"
        if (($body.Length + $line.Length) -gt 1200) { continue }
        $body += $line
        $included += $item.entry_id
    }
    $script:sentDecisionRefs = $included
    if ($included.Count -lt $items.Count) {
        $body += " 尚有未展开的裁定，执行前须阅读认领回执中的 decisions 或用 delivery-bridge.cmd -Command decisions -RunId $GoalTreeRun -RequirementId $id 核对。"
    }
    return "【需求裁定 $id】按生效结论执行，评审建议只用于定位问题。$body"
}

# Compare under the ledger append lock. Linking pre-tree checkpoints is explicit.
function Test-RddRequirementEntry($Entries, $Entry) {
    $old = $null
    $source = $null
    foreach ($e in $Entries) {
        if ($e.entry_id -eq $Entry.ref_entry) { $source = $e }
        if ($e.kind -eq 'requirement_decision' -and $e.requirement_id -eq $Entry.requirement_id -and
            $e.topic -eq $Entry.topic -and $e.decider -in @('user','planner')) { $old = $e }
    }
    if ($old) {
        if ($old.decision -ceq $Entry.decision -and $old.decider -eq $Entry.decider) {
            Write-ErrorResult 'DECISION_ALREADY_EFFECTIVE' "Use $($old.entry_id) directly." 1
        }
        if ($Entry.ref_entry -ne $old.entry_id) {
            Write-ErrorResult 'DECISION_VERSION_STALE' "Review $($old.entry_id) and reference it explicitly before changing the conclusion." 1
        }
        if ($old.decider -eq 'user' -and !$Entry.user_verdict) {
            Write-ErrorResult 'DECISION_USER_REQUIRED' 'Changing a user decision requires the new user verdict.' 1
        }
        $Entry['supersedes'] = $old.entry_id
    } elseif ($Entry.ref_entry) {
        if (!$Entry.run_id -or $Entry.decision -or $Entry.user_verdict -or $source.kind -ne 'checkpoint' -or
            $source.decider -ne 'user' -or !$source.decision -or $source.requirement_id) {
            Write-ErrorResult 'DECISION_REF_INVALID' 'Only an existing archive checkpoint can be linked to a new topic.' 1
        }
        $Entry.decision = $source.decision
        $Entry.decider = 'user'
    }
    if (!$Entry.decision) { Write-ErrorResult 'DECISION_REQUIRED' 'Record a final conclusion.' 1 }
}

function Write-RddRequirementDecision {
    if ($RunId) {
        $dir = Get-BridgeRunDir $RunId
        $bridge = Require-Bridge $dir
        if ((Read-RddState "$dir/manifest.json").state -eq 'concluded') {
            Write-ErrorResult 'RUN_CONCLUDED' 'A concluded run cannot change shared decisions.' 1
        }
        if ($env:DSH_SESSION_ID -and (Read-RddState "$dir/state/planner.json").dsh_session_id -cne $env:DSH_SESSION_ID) {
            Write-ErrorResult 'PLANNER_MISMATCH' 'Only the bound Planner may register a shared decision.' 1
        }
        if ($Role -or $NodeId) { Write-ErrorResult 'DECISION_TARGET' 'Use the Planner run and requirement only.' 1 }
        if (!@($bridge.tasks.Values | Where-Object { ($_.requirement -replace '\\','/') -eq "requirements/$RequirementId.md" }).Count) {
            Write-ErrorResult 'DECISION_REQUIREMENT_MISMATCH' 'The run has no task for this requirement.' 1
        }
        $null = Enter-PlannerLease $dir
        $script:Role = 'PLANNER'
    } elseif ($Role -notin @('PM','CTO','UX','DEV','QA','PSE','EVAL','AUDITOR')) {
        Write-ErrorResult 'ROLE_MISMATCH' 'Specify the role for a manual archive checkpoint.' 1
    }
    $actor = if ($RunId -and !$UserVerdict.Trim()) { 'planner' } else { 'user' }
    $extra = [ordered]@{ requirement_id=$RequirementId; topic=$Topic; checkpoint=$Checkpoint; role=$Role; session_id=$env:DSH_SESSION_ID }
    if ($UserVerdict.Trim()) { $extra['user_verdict'] = $UserVerdict }
    $entry = New-LedgerEntryPayload -KindText 'requirement_decision' -RunIdText $RunId -BackgroundText $Background -OptionsArr @(Get-DecisionOptions $Options) -DecisionText $Decision.Trim() -ReasonText $Reason -DeciderText $actor -RefEntryOut $RefEntry -Extra $extra
    $written = Add-DecisionEntry -LedgerPath (Get-ArchiveDecisionsPath $Archive) -LockDir $Archive -Entry $entry -ValidateCallback ${function:Test-RddRequirementEntry} -ValidateContext $entry
    return @{success=$true;data=@{requirement_id=$RequirementId;entry=$written}}
}

function Get-RddReworkDecision($Bridge, $TaskNumber, [string]$Reference) {
    $task = $Bridge.tasks["$TaskNumber"]
    $match = @(Get-RddTaskDecisions $Bridge.archive $task.requirement | Where-Object { $_.entry_id -eq $Reference })
    if ($match.Count -ne 1) {
        Write-ErrorResult 'DECISION_REF_INVALID' "Task $TaskNumber requires a current shared decision for its own requirement. Check decisions before returning work." 1
    }
    return $match[0]
}
