$ErrorActionPreference='Stop'
$env:RDD_PROJECT_ROOT = (New-Item -ItemType Directory -Path (Join-Path ([io.path]::GetTempPath()) ('rdd-inspect-'+[guid]::NewGuid().ToString('N')))).FullName
$root = $env:RDD_PROJECT_ROOT
$env:RDD_USER_ROOT=Join-Path $root 'home'
"isolated root $root"
$env:DSH_SESSION_ID=''
$env:DSH_WEB_URL=''
$env:RDD_RUNTIME=''
function Invoke-Probe($tool,$action,[string[]]$flags,[string]$expect=''){

 $raw = & (Join-Path $PSScriptRoot "../scripts/$tool.cmd") -Command $action @flags
 $r = (($raw -join " ") -replace '(?s)^.*?(?=\{)','') | ConvertFrom-Json
 "$tool $action $($env:DSH_SESSION_ID) success=$($r.success) code=$($r.error.code) status=$($r.data.node.status) accepted=$($r.data.accepted) archive=$($r.data.archive) $($r.data.tasks.title)" -replace '\s+$','' | Write-Host
 if(!$r.success){$r.error.message|Write-Host}
 if (!$r -or (!$expect -and !$r.success) -or ($expect -and $r.error.code -ne $expect)) { throw "Unexpected $tool $action (expected $expect): $raw" }
 $script:lastResult=$r
}

try {
$archRel='.rdd/changes/archive/wk-audit'
$archRot=Join-Path $root $archRel
New-Item -ItemType Directory -Path (Join-Path $archRot 'requirements') -Force | Out-Null
"# wk-rot`n`n## 整体验收判据`n`n无整体判据（理由：轮换回归归档，显式声明）`n" |Set-Content -Encoding UTF8 "$archRot/requirements/overview.md"
"# wk-rot 需求 1`n`n- **描述**：轮换回归需求`n- **验收标准**：见 overview.md`n"| Set-Content -Encoding UTF8 "$archRot/requirements/t1.md"
'[{"title":"WKROT","requirement":"requirements/t1.md","currentOwners":["DEV"]}]' | Set-Content -Encoding UTF8 "$root/wk-rot-init.json"
Invoke-Probe rdd-flow show @('-TaskId','1') 'ARCHIVE_REQUIRED'
Invoke-Probe rdd-flow show @('-Archive','bad','-TaskId','1') 'ARCHIVE_NOT_FOUND'
Invoke-Probe rdd-flow init @('-Archive',$archRel,'-TasksFile','wk-rot-init.json')
$env:DSH_SESSION_ID='flow-worker'
$second='.rdd/changes/archive/wk-other'
Copy-Item -LiteralPath $archRot -Destination (Join-Path $root $second) -Recurse
Invoke-Probe rdd-flow claim @('-Archive',$second,'-TaskId','1','-Role','DEV')
if (!$lastResult.data.claimed) {throw 'FLOW claim not acquired'}
Invoke-Probe rdd-flow claim @('-Archive',$archRel,'-TaskId','1','-Role','DEV') 'FLOW_TARGET_MISMATCH'
Invoke-Probe rdd-flow claim @('-Archive',$second,'-TaskId','1','-Role','QA') 'FLOW_TARGET_MISMATCH'
Invoke-Probe goal-tree start @('-RunId','forbidden','-Goal','blocked','-RefRoots','.') 'MODE_MISMATCH'
$env:DSH_SESSION_ID=''
$planRot = [ordered]@{ planned_at = '2026-10-24T00:00:00Z'; planner = 'test'; stages = @(
    @{ id = 'S1'; goal = 'S1'; milestone = 'S1'; task_ids = @(1); batches = @(,@(1)); acceptance_point = @{ criteria_items = @('smoke'); slice = 'slice' } }
); risks = @() }
$planRot|ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 "$root/plan.json"
Invoke-Probe delivery-bridge promulgate @('-TaskJson',"$root/$second/task.json",'-PlanFile',"$root/plan.json",'-NoPush') 'FLOW_BUSY'
Invoke-Probe delivery-bridge promulgate @('-TaskJson',"$archRot/task.json" ,'-PlanFile',"$root/plan.json",'-AutoAdvance','-Shape','wake','-NoPush')

$run='deliver-wk-audit'
$dir="$root/.rdd/goal-trees/$run"
$id=(Get-Content -Encoding UTF8 "$dir/bridge.json" -Raw | ConvertFrom-Json).tasks.'1'.stages.DEV
@{node_id=$id;verdict='done';extras=@{verification='ok';quality_scan=@{skip=$true;reason='no powershell files'}};confidence=0.9;summary='test evidence';citations=@(@{ref="$archRel/requirements/t1.md";locator='L1'});next_suggestion='retry'} | ConvertTo-Json -Depth 4 |Set-Content -Encoding UTF8 "$root/cb.json"
$target=@('-RunId',$run,'-NodeId',$id)
$claim=$target+@('-Role','DEV')
$report=@('-RunId',$run,'-Worker','DEV','-CallbackFile',"$root/cb.json")
$env:DSH_SESSION_ID='test-A'
Invoke-Probe delivery-bridge claim ($target+@('-Role','QA')) 'ROLE_MISMATCH'
Invoke-Probe delivery-bridge claim $claim
$old=$lastResult.data.claim_id
Invoke-Probe rdd-flow complete @('-Archive',$archRel,'-TaskId','1') 'TREE_OWNS_ARCHIVE'
Invoke-Probe goal-tree reset ($target+@('-Reason','illegal')) 'MODE_MISMATCH'
$env:DSH_SESSION_ID='test-B'
Invoke-Probe goal-tree-leaf report ($report+@('-ClaimId',$old)) 'CLAIM_SESSION_MISMATCH'
$env:DSH_SESSION_ID=''
$opts=$target+@('-Reason','incorrect claim')
Invoke-Probe delivery-bridge recover $opts
$version=$lastResult.data.version
Invoke-Probe delivery-bridge recover ($opts+@('-PreviewVersion','wrong')) 'PREVIEW_STALE'
Invoke-Probe delivery-bridge recover ($opts+@('-PreviewVersion',$version))
if(!$lastResult.data.frozen){throw 'did not freeze'}
$env:DSH_SESSION_ID='test-A'
Invoke-Probe goal-tree-leaf report ($report+@('-ClaimId',$old)) 'RECOVERY_PENDING'
$env:DSH_SESSION_ID=''
Invoke-Probe delivery-bridge recover $opts
Invoke-Probe delivery-bridge recover ($opts+@('-PreviewVersion',$lastResult.data.version,'-Stopped'))
$env:DSH_SESSION_ID='test-A'
Invoke-Probe delivery-bridge claim $claim
$token=$lastResult.data.claim_id
Invoke-Probe goal-tree-leaf report ($report+@('-ClaimId',$old)) 'STALE_CLAIM'
Invoke-Probe goal-tree-leaf report ($report+@('-ClaimId',$token))
if($lastResult.data.advance.route -ne 'settle'){throw ($lastResult.data.advance|ConvertTo-Json)}
Invoke-Probe goal-tree-leaf report ($report+@('-ClaimId',$token))
if(!$lastResult.data.duplicate){throw 'duplicate not recognized'}
$qa=(Get-Content -Encoding UTF8 "$dir/bridge.json" -Raw | ConvertFrom-Json).tasks.'1'.stages.QA
if (!$qa){throw 'no QA'}
Copy-Item "$root/cb.json" "$root/dev.json"
$env:DSH_SESSION_ID='qa-run'
Invoke-Probe delivery-bridge claim @('-RunId',$run,'-NodeId',$qa,'-Role','QA')
@{node_id=$qa;verdict='failed';confidence=0.9;summary='observed mismatch';citations=@(@{ref="$archRel/requirements/t1.md";locator='L1'});next_suggestion='retry';extras=@{reject_to='DEV';defect='implementation';verification='actual vs expected'}}|ConvertTo-Json -Depth 5 |Set-Content -Encoding UTF8 "$root/cb.json"
Invoke-Probe goal-tree-leaf report @('-RunId',$run,'-Worker','QA','-CallbackFile',"$root/cb.json",'-ClaimId',$lastResult.data.claim_id)

if ($lastResult.data.advance.route -ne 'rework'){throw ($lastResult.data.advance|ConvertTo-Json)}
$n=(Get-Content -Encoding UTF8 "$dir/state/tree.json" -Raw | ConvertFrom-Json).nodes | Where-Object id -eq $qa
if ($n.status -ne 'pending' -or $n.wake_count -ne 1 -or $n.claimed_by){throw 'bad rollback'}
$env:DSH_SESSION_ID=''
$leaseBefore=[IO.File]::ReadAllText("$dir/planner-lease.json")
$before=[IO.File]::ReadAllText("$dir/bridge.json")
Invoke-Probe delivery-bridge status @('-RunId',$run)
if ($before -cne [IO.File]::ReadAllText("$dir/bridge.json") -or $leaseBefore -cne [IO.File]::ReadAllText("$dir/planner-lease.json")) {throw 'status is not read-only'}
Invoke-Probe delivery-bridge dispatch @('-RunId',$run,'-NodeId',$qa,'-DryRun') 'WAITING_UPSTREAM'
$env:DSH_SESSION_ID='test-A'
Invoke-Probe delivery-bridge claim $claim
$cacheDir=Join-Path $root '.rdd/tests/cached'
$null=New-Item -ItemType Directory -Path $cacheDir -Force
'Write-Output "RDD_PASS probe"' | Set-Content "$cacheDir/probe.ps1" -Encoding UTF8
'{"feature":"cached","cases":[{"id":"probe","status":"active","title":"probe","priority":"P0","acceptance":"AC1","steps":["run"],"expected":"ok","targets":[{"file":"wk-rot-init.json"}],"cache":{"inputs":[]},"execution":{"runner":"powershell","file":".rdd/tests/cached/probe.ps1","selector":"probe"}}]}' | Set-Content "$cacheDir/cases.json" -Encoding UTF8
$tool="$PSScriptRoot/../scripts/rdd-test.mjs"
$devBatch=(& node $tool run --project $root --run $run --node $id --feature cached --json | ConvertFrom-Json).projects[0]
if (!$devBatch.ok -or !$devBatch.results[0].fingerprint) {throw 'Missing DEV fingerprint'}
Copy-Item "$root/dev.json" "$root/cb.json" -Force
Invoke-Probe goal-tree-leaf report ($report+@('-ClaimId',$lastResult.data.claim_id))
if($lastResult.data.advance.route -ne 'settle'){throw ($lastResult.data.advance|ConvertTo-Json)}
$env:DSH_SESSION_ID='qa-run'
Invoke-Probe delivery-bridge claim @('-RunId',$run,'-NodeId',$qa,'-Role','QA')
$qaToken=$lastResult.data.claim_id
$qaReport=@('-RunId',$run,'-Worker','QA','-CallbackFile',"$root/cb.json",'-ClaimId',$qaToken)
$callback=@{node_id=$qa;verdict='done';confidence=0.9;summary='checked';citations=@(@{ref="$archRel/requirements/t1.md";locator='L1'});next_suggestion='';extras=@{verification='looks good'}}
$callback | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 "$root/cb.json"
Invoke-Probe goal-tree-leaf report $qaReport 'QA_TEST_EVIDENCE_REQUIRED'
$callback.extras.verification=@{receipts=@([guid]::NewGuid().ToString())}
$callback | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 "$root/cb.json"
Invoke-Probe goal-tree-leaf report $qaReport 'QA_TEST_EVIDENCE_REQUIRED'
& "$PSScriptRoot/qa-test-fixture.ps1" $root $run $qa "$root/cb.json"
$qaBatch=(& node $tool run --project $root --run $run --node $qa --feature cached --json | ConvertFrom-Json).projects[0]
if (!$qaBatch.ok -or $qaBatch.results[0].cachedFrom -ne $devBatch.id) {throw 'Expected DEV cache hit'}
$callback=Get-Content -LiteralPath "$root/cb.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$callback.extras.verification.receipts+=@($qaBatch.id)
$callback | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 "$root/cb.json"
# Pause auto advance in this isolated fixture so receipt loss between report
# and settle is observable. The first DEV deliveries already cover auto settle.
$snapshot=[IO.File]::ReadAllText("$dir/bridge.json")
$paused = $snapshot -replace '("auto_advance"\s*:\s*)true', '$1false'
if ($paused -ceq $snapshot) {throw 'Expected auto_advance fixture'}
[IO.File]::WriteAllText("$dir/bridge.json",$paused)
Invoke-Probe goal-tree-leaf report $qaReport
$env:DSH_SESSION_ID=''
$env:RDD_USER_ROOT=Join-Path $root 'empty-history'
$settle=@('-RunId',$run,'-NodeId',$qa)
Invoke-Probe delivery-bridge settle $settle 'SETTLE_EVIDENCE_REJECTED'
if ($lastResult.error.message -notmatch 'rdd-test') {throw 'Expected QA receipt check'}
$env:RDD_USER_ROOT=Join-Path $root 'home'
Invoke-Probe delivery-bridge settle $settle
'PASS automatic DEV delivery, QA rejection, receipt gate and re-verification'
} finally {
    if ($root -and (Split-Path $root -Leaf) -match '^rdd-inspect-[0-9a-f]{32}$' -and
        (Split-Path $root -Parent) -eq [IO.Path]::GetTempPath().TrimEnd('\','/')) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
