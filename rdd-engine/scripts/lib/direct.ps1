# A direct job consumes only its copied input and a private output directory.
# No repository path, shared service, downstream work or session reuse.
function Invoke-RddDirect($Dir) {
    $file = "$Dir/state/direct.json"
    $book = Read-RddState $file
    if (!$book) { $book = [pscustomobject]@{ jobs=@() } }
    $sid = [string]$env:DSH_SESSION_ID
    $planner = (Read-RddState "$Dir/state/planner.json").dsh_session_id
    if (!$DirectId) {
        Assert-RddActor $repoRoot $RunId 'planner' ''
        if (!$sid -or $planner -cne $sid -or !$env:DSH_WEB_URL -or (Read-RddState "$Dir/manifest.json").state -ne 'running') {
            Write-ErrorResult 'DIRECT_NO_OWNER' 'An active tree and a bound DSH Planner are required.' 1
        }
        if (!$Role -or !$BriefFile -or !$Independent -or !$Kind -or $DirectOutcome) {
            Write-ErrorResult 'DIRECT_SCOPE' 'Specify -Role -Kind query|execute|prepare|develop -BriefFile -Independent. Shared resources or dependencies require planning.' 1
        }
        $brief = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $BriefFile).Path)
        if (!$brief.Trim() -or $brief -match '(需求讨论|讨论需求|新功能设计|设计新功能|需求评审|共享环境|联调|返工|复验|转派|修改主线|new feature design|discuss requirements)') {
            Write-ErrorResult 'TREE_GROWTH_REQUIRED' 'Route design, coordination or rework through the tree.' 1
        }
        $id = 'd' + [guid]::NewGuid().ToString('N')
        $space = Join-Path $Dir "direct/$id"
        $engine = (Join-Path $script:ScriptDir 'goal-tree.ps1').Replace('\','/')
        if ($engine -match "[^a-zA-Z0-9 _.:/()\p{L}-]" -or $RunId -notmatch '^[\p{L}0-9_.-]+$') {
            Write-ErrorResult 'DIRECT_PATH' 'Unsupported characters for a portable isolated command.' 1
        }
        $job = [pscustomobject]@{
            command="powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$engine' -Command direct -RunId '$RunId' -DirectId $id"
            id=$id; run=$RunId; source=$sid; role=$Role; kind=$Kind; scope='private-snapshot'
            session=''; status='dispatching'; result=''; artifact=''; at=Get-UtcNowIso
        }
        if ($DryRun) { return @{success=$true;data=$job} }
        $book.jobs = @($book.jobs) + $job
        Save-RddState $file $book
        try {
            if (Test-Path -LiteralPath $space) { throw 'workspace already exists' }
            $parent = [IO.Directory]::CreateDirectory((Split-Path $space -Parent))
            if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Non-private workspace' }
            $null = [IO.Directory]::CreateDirectory($space)
            [IO.File]::WriteAllText("$space/input.txt",$brief,$script:Utf8NoBom)
            $r = Invoke-EngineCli (Join-Path $script:ScriptDir 'start-role.cmd') @('-Role',$Role,'-GoalTreeRun',$RunId,'-DirectId',$id)
            $book = Read-RddState $file
            $job = @($book.jobs | Where-Object id -eq $id)[0]
            if ($r.exit -ne 0 -and $r.text -match '(?m)^\[x\] (DIRECT_[A-Z_]+: [^\r\n]+)') { throw $Matches[1] }
            if ($r.exit -ne 0 -or !$job.session) { throw 'Unconfirmed delivery. Inspect the session before cancelling.' }
            $job.status = 'sent'
        } catch {
            $job.status = if ($job.session) { 'blocked' } else { 'failed' }
            $job.result = $_.Exception.Message
        }
    } else {
        $job = @($book.jobs | Where-Object id -eq $DirectId)[0]
        if (!$job -or !$sid) { Write-ErrorResult 'DIRECT_UNKNOWN' 'Unknown direct job or session.' 1 }
        $space = Join-Path $Dir "direct/$DirectId"
        $cancel = $DirectOutcome -eq 'cancelled' -and $sid -ceq $planner
        if (!$cancel -and $job.session -cne $sid) { Write-ErrorResult 'DIRECT_SESSION' 'Only the assigned session may respond.' 1 }
        if ($job.status -in @('done','cancelled','failed')) { return @{success=$true;data=$job} }
        if (!$DirectOutcome) {
            $others = @(Get-RddBindings $repoRoot $sid | Where-Object { $_.kind -ne 'direct' -or $_.node -ne $DirectId })
            if ($others.Count -or $job.status -ne 'sent' -or !(Test-Path -LiteralPath "$space/input.txt") -or
                ((Get-Item -LiteralPath $space).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                Write-ErrorResult 'DIRECT_BUSY' 'Isolation could not be confirmed. Stop and report blocked.' 1
            }
            $job.status='running'
        } else {
            if (!$Reason -or ($DirectOutcome -eq 'done' -and $job.status -ne 'running')) {
                Write-ErrorResult 'DIRECT_RESULT' 'Provide -Reason and claim before completing.' 1
            }
            $job.status=$DirectOutcome
            $job.result=$Reason
            if ([IO.File]::Exists("$space/output.txt")) { $job.artifact="direct/$DirectId/output.txt" }
        }
    }
    $job.at=Get-UtcNowIso
    Save-RddState $file $book
    return @{success=$true;data=$job}
}
