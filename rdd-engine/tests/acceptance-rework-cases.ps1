# Run through test-long-task-planning.ps1 -ReworkCase batch or recovery (uses its production CLI fixtures).
$run='deliver-acceptance'
$dir="$Work/.rdd/goal-trees/$run"
Write-Host "Rework fixture $Work"
function Check($ok,$label) {
    if (!$ok) { throw "FAIL $label" }
    Write-Host "PASS $label"
}
function Expect($r,$code='') {
    if (!$r.json -or ($code -and $r.json.error.code -ne $code) -or (!$code -and !$r.json.success)) { throw "Expected '$code', got $($r.raw)" }
    return $r.json.data
}
function Bridge($cmd,$id,[string[]]$flags=@(),$code='') {
    $a=@('-Command',$cmd,'-RunId',$run)
    if ($id) { $a+=@('-NodeId',$id) }
    Expect (Invoke-Bridge ($a+$flags)) $code
}
function Snapshot { Read-BridgeJson $run }
function Read-Tasks { (Get-Content "$arch/task.json" -Encoding UTF8 -Raw | ConvertFrom-Json).tasks }
function Send-Delivery($id,$role,$verdict='done',$expected='') {
    $claim=Bridge claim $id @('-Role',$role)
    if ($expected) { Check ($claim.rework.reason -eq $expected) "$id $role receives $expected" }
    $cb=New-Cb $id "$arch/requirements/t1.md" ($verdict -ne 'missing')
    if ($verdict -eq 'failed') {
        $payload=Get-Content $cb -Raw -Encoding utf8 | ConvertFrom-Json
        $payload.verdict='failed'
        $payload.summary='P0-1 reproduction'
        Write-Utf8NoBom $cb ($payload | ConvertTo-Json -Depth 6)
    } elseif ($role -eq 'QA' -and $verdict -eq 'done') {
        & "$PSScriptRoot/qa-test-fixture.ps1" $Work $run $id $cb
    }
    $script:lastReport=@('-Command','report','-RunId',$run,'-Worker',$role,'-ClaimId',$claim.claim_id,'-CallbackFile',$cb)
    $null=Expect (Invoke-Leaf $script:lastReport)
    $code=if ($verdict -ne 'done') { 'SETTLE_EVIDENCE_REJECTED' } else { '' }
    $null=Bridge settle $id @() $code
    Write-Host "settled $role $id $verdict $code"
}
if ($ReworkCase -eq 'recovery') {
    $arch=New-Archive 'acceptance' '[{"title":"A","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]},{"title":"B","requirement":"requirements/t2.md","currentOwners":["QA"],"designDocs":[]}]' $DeclaredBlock
    $plan=Write-TestPlan "$Work/plan.json" @(@{id='S1';tasks=@(1)},@{id='S2';tasks=@(2)}) @{}
    $null=Expect (Invoke-Bridge @('-Command','promulgate','-TaskJson',"$arch/task.json",'-PlanFile',$plan,'-NoPush','-Shape','wake'))
    $dev=(Snapshot).tasks.'1'.stages.DEV
    Send-Delivery $dev DEV
    Send-Delivery (Snapshot).tasks.'1'.stages.QA QA
    $acc=(Snapshot).plan.stages[0].acceptance_point.node
    $null=Bridge claim $acc @('-Role','QA')
    $reason=@('-Reason','retry')
    $p=Bridge recover $acc $reason
    Check ($p.in_flight.Count -eq 1) 'acceptance writer visible'
    $freeze=Bridge recover $acc ($reason+@('-PreviewVersion',$p.version))
    Check $freeze.frozen 'active writer frozen'
    $null=Bridge recover $acc ($reason+@('-PreviewVersion',$p.version,'-Stopped')) 'PREVIEW_STALE'
    $p=Bridge recover $acc $reason
    $null=Bridge recover $acc ($reason+@('-PreviewVersion',$p.version,'-Stopped'))
    Send-Delivery $acc QA failed retry
    $p=Bridge recover $dev $reason
    Check ($p.retired_nodes -contains $acc -and $p.invalidated_stages -contains 'S1') 'preview includes acceptance impact'
    $null=Bridge recover $dev ($reason+@('-PreviewVersion',$p.version))
    Check ((Read-Tasks)[0].phase -eq 'IMPL' -and (Find-TreeNode $run $acc).status -eq 'pruned') 'forced DEV recovery'
    Send-Delivery $dev DEV done retry
    Send-Delivery (Snapshot).tasks.'1'.stages.QA QA done retry
    $again=(Snapshot).plan.stages[0].acceptance_point.node
    Check ($again -and $again -ne $acc) 'recovered task gets a fresh gate'
    Send-Delivery $again QA
    $null=Bridge claim (Snapshot).tasks.'2'.stages.QA @('-Role','QA')
    Check ((Snapshot).plan.stages[0].acceptance_point.status -eq 'passed') 'next stage opens only after repeat verification'
    return
}
$tasks=1..5 | ForEach-Object { @{title="T$_";requirement="requirements/t$_.md";currentOwners=@('QA');designDocs=@()} }
$tasks[1].dep=1
$arch=New-Archive 'acceptance' ($tasks | ConvertTo-Json -Depth 5) $CriteriaBlock
$plan=Write-TestPlan "$Work/plan.json" @(@{id='S1';tasks=@(1,2,3,4)},@{id='S2';tasks=@(5)}) @{2=@(1)} 'check' 'requirements/overview.md#整体验收判据'
$null=Expect (Invoke-Bridge @('-Command','promulgate','-TaskJson',"$arch/task.json",'-PlanFile',$plan,'-NoPush','-Shape','wake'))
foreach ($i in 1..4) { Send-Delivery (Snapshot).tasks."$i".stages.QA QA }
$acc=(Snapshot).plan.stages[0].acceptance_point.node
Send-Delivery $acc QA missing
$stale=$lastReport
$null=Bridge reclaim $acc @('-Reason','repeat')
Check ((Find-TreeNode $run $acc).status -eq 'pending') 'retry returns to pending'
Send-Delivery $acc QA failed repeat
$null=Expect (Invoke-Leaf $stale) 'STALE_CLAIM'
$flag=(Bridge status).flagged_deliveries | Where-Object node -eq $acc
Check ($flag.cross_stage -match '-File' -and $flag.same_stage -match 'reclaim') 'status offers evidence retry and targeted rollback'
$null=Bridge rollback $acc @('-TaskId','1','-Phase','DESIGN','-To','CTO+DEV','-Reason','bad') 'PHASE_OWNER_MISMATCH'
$file="$Work/rework.json"
$targets=@(@{task_id=1;phase='DESIGN';roles=@('CTO','UX');reason='契约与交互'},@{task_id=2;phase='IMPL';roles=@('DEV');reason='dependent'},@{task_id=5;phase='VERIFY';roles=@('QA');reason='bad scope'})
Write-Utf8NoBom $file (@{targets=$targets} | ConvertTo-Json -Depth 6)
$null=Bridge rollback $acc @('-File',$file) 'REWORK_TARGET_INVALID'
Check ((Read-Tasks)[0].lifecycle -eq 'completed' -and (Find-TreeNode $run $acc).status -eq 'reported') 'invalid last target leaves everything untouched'
$targets[2].task_id=3
$targets[2].reason='independent'
Write-Utf8NoBom $file (@{targets=$targets} | ConvertTo-Json -Depth 6)
$result=Bridge rollback $acc @('-File',$file)
Check ($result.rebuilt_nodes.Count -eq 3 -and (Find-TreeNode $run $acc).status -eq 'pruned') 'parallel heads with old acceptance retired'
$b=Snapshot
Check ($b.acceptance_rework.targets[1].state -eq 'queued' -and (Read-Tasks)[1].lifecycle -eq 'completed') 'dependent waits'
Check ((Read-Tasks)[3].lifecycle -eq 'completed' -and (Find-TreeNode $run $b.tasks.'4'.stages.QA).status -eq 'done') 'untouched task preserved'
$null=Bridge claim $b.tasks.'5'.stages.QA @('-Role','QA') 'NODE_BLOCKED_BY_GATE'
$null=Bridge tick
Send-Delivery $b.tasks.'3'.stages.QA QA done independent
Send-Delivery $b.tasks.'1'.stages.CTO CTO done '契约与交互'
Check ((Read-Tasks)[0].phase -eq 'DESIGN') 'first peer does not start DEV'
Send-Delivery $b.tasks.'1'.stages.UX UX done '契约与交互'
$dev=(Snapshot).tasks.'1'.stages.DEV
Send-Delivery $dev DEV done '契约与交互'
Send-Delivery $b.tasks.'1'.stages.QA QA done '契约与交互'
Check ((Read-Tasks)[1].phase -eq 'IMPL') 'upstream completion releases dependent'
Send-Delivery (Snapshot).tasks.'2'.stages.DEV DEV done dependent
Send-Delivery $b.tasks.'2'.stages.QA QA done dependent
$new=(Snapshot).plan.stages[0].acceptance_point.node
Check ($new -and $new -ne $acc -and !(Snapshot).acceptance_rework) 'fresh stage verification'
Send-Delivery $new QA
Send-Delivery $b.tasks.'5'.stages.QA QA
$integ=(Snapshot).acceptance.integrate_node
Send-Delivery $integ DEV
$final=(Snapshot).acceptance.accept_node
Send-Delivery $final QA failed
$null=Bridge rollback $final @('-TaskId','5','-Phase','IMPL','-To','DEV','-Reason','final fix')
Check ((Snapshot).acceptance.status -eq 'planned' -and (Find-TreeNode $run $integ).status -eq 'pruned') 'overall acceptance invalidated'
Send-Delivery (Snapshot).tasks.'5'.stages.DEV DEV done 'final fix'
Send-Delivery $b.tasks.'5'.stages.QA QA done 'final fix'
$fresh=(Snapshot).acceptance.integrate_node
Check ($fresh -and $fresh -ne $integ) 'new integration chain'
Send-Delivery $fresh DEV
Write-AcceptanceReport $arch '不通过'
$rejected=(Snapshot).acceptance.accept_node
Send-Delivery $rejected QA
Check ((Snapshot).acceptance.conclusion -eq '不通过') 'negative written conclusion'
Write-Utf8NoBom $file (@{targets=@(@{task_id=1;phase='VERIFY';roles=@('QA');reason='first'},@{task_id=5;phase='VERIFY';roles=@('QA');reason='later'})} | ConvertTo-Json -Depth 6)
$lock=[IO.File]::Open("$Work/$arch/task.json",'Open','Read','Read')
try {
    $null=Bridge rollback $rejected @('-File',$file) 'REWORK_ROUTE_FAILED'
} finally { $lock.Dispose() }
Check ((Snapshot).acceptance_rework.targets[0].state -eq 'starting') 'durable intent after failed route'
$null=Bridge claim $b.tasks.'1'.stages.QA @('-Role','QA') 'REWORK_PENDING'
$null=Bridge tick
Check ((Snapshot).acceptance_rework.targets[1].state -eq 'queued') 'cross-stage target waits for gate'
Send-Delivery $b.tasks.'1'.stages.QA QA done first
$retry=(Snapshot).plan.stages[0].acceptance_point.node
Send-Delivery $retry QA failed
$null=Bridge rollback $retry @('-TaskId','4','-Phase','VERIFY','-To','QA','-Reason','again')
Send-Delivery $b.tasks.'4'.stages.QA QA done again
Send-Delivery (Snapshot).plan.stages[0].acceptance_point.node QA
Send-Delivery $b.tasks.'5'.stages.QA QA done later
Send-Delivery (Snapshot).acceptance.integrate_node DEV
Write-AcceptanceReport $arch '通过'
Send-Delivery (Snapshot).acceptance.accept_node QA
Check ((Snapshot).acceptance.conclusion -eq '通过') 'repeat rejection preserved queued work and required new acceptance'
$rulings=@(Get-Content "$arch/decisions.jsonl" -Encoding UTF8 | ConvertFrom-Json | Where-Object kind -eq 'ruling')
Check ($rulings[-1].decision -match '#4 VERIFY' -and $rulings[-1].decision -notmatch '#5') 'carried work retains original ruling'
