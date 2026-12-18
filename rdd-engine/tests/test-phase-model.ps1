# phase-model acceptance tests — 交付编排桥接的阶段白名单模型
# Covers references/phase-model.md §9 regression points 1-8 + multi-anchor deps:
#   S1 single-owner full chain ["CTO"]->["DEV"]->["QA"]->complete (behavior-equivalent)
#   S2 parallel ["CTO","UX"]: 2 heads -> CTO settle narrows (no graft) -> UX settle grafts ONE DEV
#   S3 serial within DESIGN: ["CTO"] expanded to CTO+UX -> CTO settle grafts UX immediately
#   S4 QA test-first ["CTO","UX","QA"]: QA settle narrows only; QA re-entry in VERIFY gets a fresh node
#   S5 rollback -To "CTO+UX" -Phase DESIGN: prune IMPL -> rebuild both heads -> set-route back
#   S6 promulgate gates: cross-phase owners (no phase) -> GROUP_DIVERGENT_NEXT; stored junk -> PHASE_OWNER_MISMATCH
#   S7 standalone ["QA"] = VERIFY: settle completes the task
#   S8 legacy null-phase archive: promulgate + settle degrade to the legacy set-route path (byte-identical semantics)
#   S9 multi-anchor deps: dependent's heads depend on BOTH upstream heads; unlocks only when both terminal
# Runs the production interpreters (Windows PowerShell 5.1) against a throwaway git repo.
# Exit code 0 = all green.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# planner-claim-guard: 夹具里的 claim/report 是 worker 侧动作 —— 套件若在 dsh 会话里运行，
# 环境里的 DSH_SESSION_ID 会被 start/promulgate 写进 run 的 state/planner.json，随后每次
# fixture claim 都会被身份门判成「规划者代跑」而拒（PLANNER_CANNOT_CLAIM）。显式清空以保
# 确定性（与 test-long-task-planning / test-handoff-gate 同惯例）。
Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$BridgePs1 = Join-Path $EngineDir 'delivery-bridge.ps1'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$LeafPs1   = Join-Path $EngineDir 'goal-tree-leaf.ps1'
$TreePs1   = Join-Path $EngineDir 'goal-tree.ps1'
$Work      = Join-Path $env:TEMP ('phase-model-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Invoke-Ps1 { param([string]$Script, [string[]]$ArgList)
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
    $out = & powershell @all 2>&1 | Out-String
    $code = $LASTEXITCODE
    try { $json = ($out | ConvertFrom-Json) } catch { $json = $null }
    return @{ json = $json; exit = $code; raw = $out }
}
function Invoke-Bridge { param([string[]]$A)
    # bridge 默认形状翻转（promulgate legacy→wake）：本套件按旧链 chain-head 拓扑
    # 书写——promulgate 未显式带 -Shape 时机械补 legacy（显式 -Shape 优先，
    # 非 promulgate 命令零影响）。
    if ($A -contains 'promulgate' -and -not ($A -contains '-Shape')) { $A = @($A) + @('-Shape', 'legacy') }
    Invoke-Ps1 $BridgePs1 $A }
function Invoke-Flow   { param([string[]]$A) Invoke-Ps1 $FlowPs1 $A }
function Invoke-Leaf   { param([string[]]$A) Invoke-Ps1 $LeafPs1 $A }
function Invoke-Tree   { param([string[]]$A) Invoke-Ps1 $TreePs1 $A }

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-BridgeJson { param([string]$RunId)
    $p = Join-Path $Work ('.rdd/goal-trees/' + $RunId + '/bridge.json')
    (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json)
}
# tree ground truth: state/tree.json nodes carry full objects (id/parent/depends_on/status).
# (goal-tree status view buckets carry plain node-id strings.)
function Read-TreeNodes { param([string]$RunId)
    $p = Join-Path $Work ('.rdd/goal-trees/' + $RunId + '/state/tree.json')
    @((Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).nodes)
}
function Find-TreeNode { param([string]$RunId, [string]$Id)
    foreach ($n in (Read-TreeNodes $RunId)) { if ([string]$n.id -eq $Id) { return $n } }
    return $null
}
function Read-Tasks { param([string]$ArchiveRel)
    $p = Join-Path $Work ($ArchiveRel + '/task.json')
    (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).tasks
}
function Find-Task { param($Tasks, [int]$Id)
    foreach ($t in $Tasks) { if ([int]$t.id -eq $Id) { return $t } }
    return $null
}

# New archive: overview + task docs + init via rdd-flow (phase stored). Returns archive rel path.
function New-Archive { param([string]$Name, [string]$TasksJson)
    $archDir = Join-Path $Work (".rdd/changes/archive/$Name")
    New-Item -ItemType Directory -Path (Join-Path $archDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir 'requirements/overview.md') "# $Name`n`nphase-model 测试归档 $Name。`n`n## 整体验收判据`n`n无整体判据（理由：phase-model 行为等价性测试归档，无整体验收场景）`n"
    $i = 1
    foreach ($line in ($TasksJson | ConvertFrom-Json)) {
        $doc = "requirements/t$i.md"
        $depLine = ''
        if ($line.dep) { $depLine = "- **依赖关系**：依赖需求 $($line.dep)`n" }
        Write-Utf8NoBom (Join-Path $archDir $doc) "# $Name 需求 $i`n`n- **描述**：phase-model 测试需求 $i`n- **验收标准**：见 phase-model.md`n$depLine"
        $i++
    }
    $tf = Join-Path $Work ("$Name-init.json")
    Write-Utf8NoBom $tf $TasksJson
    $r = Invoke-Flow @('-Command', 'init', '-Archive', ".rdd/changes/archive/$Name", '-TasksFile', ("$Name-init.json"))
    if ($r.json.success -ne $true) { throw "init failed for $Name : $($r.raw)" }
    return ".rdd/changes/archive/$Name"
}

function New-Cb { param([string]$NodeId, [string]$Ref, [bool]$Qualified = $true)
    $cb = [ordered]@{
        node_id = $NodeId; verdict = 'done'; confidence = 0.9
        summary = 'phase-model test delivery'
        citations = @(@{ ref = $Ref; locator = 'L1' })
        next_suggestion = ''
    }
    if ($Qualified) { $cb['extras'] = @{ verification = 'smoke ok'; quality_scan = @{ skip = $true; reason = 'test fixture: cited change set carries no PowerShell files' } } }
    $cbFile = Join-Path $env:TEMP ("pm-cb-$NodeId.json")
    Write-Utf8NoBom $cbFile ($cb | ConvertTo-Json -Depth 5)
    return $cbFile
}

# Minimal PlanFile writer (long-task-planning): stages = the given task sets;
# each stage's batches = topological layers of its tasks under the dep map.
function Write-TestPlan { param([string]$Path, $Stages, $Deps, [string]$CriteriaItem = 'smoke: core flow works')
    $stageObjs = @()
    foreach ($st in $Stages) {
        $pending = @($st.tasks | ForEach-Object { [int]$_ })
        $batches = @()
        while ($pending.Count -gt 0) {
            $batch = @($pending | Where-Object {
                $t = [int]$_
                @(@($Deps[$t]) | Where-Object { $pending -contains [int]$_ }).Count -eq 0
            })
            if ($batch.Count -eq 0) { throw "Write-TestPlan: cyclic deps in stage $($st.id)" }
            $batches += ,@($batch | Sort-Object)
            $pending = @($pending | Where-Object { $batch -notcontains [int]$_ })
        }
        $stageObjs += ,@{
            id = [string]$st.id
            goal = "stage $($st.id) 目标"
            milestone = "stage $($st.id) 里程碑"
            task_ids = @($st.tasks | ForEach-Object { [int]$_ } | Sort-Object)
            batches = $batches
            acceptance_point = @{ criteria_items = @($CriteriaItem); slice = 'runnable single-command slice' }
        }
    }
    $plan = [ordered]@{ planned_at = '2026-09-25T00:00:00Z'; planner = 'test'; stages = $stageObjs; risks = @() }
    Write-Utf8NoBom $Path ($plan | ConvertTo-Json -Depth 8)
    return $Path
}

# claim -> report (qualified by default). Returns nothing; throws on hard failure.
function Do-Deliver { param([string]$RunId, [string]$NodeId, [string]$Role, [string]$Ref, [bool]$Qualified = $true)
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', $RunId, '-NodeId', $NodeId, '-Role', $Role)
    if ($r.json.success -ne $true) { throw "claim failed ($NodeId/$Role): $($r.raw)" }
    $cb = New-Cb $NodeId $Ref $Qualified
    if ($Role -eq 'QA') { & "$PSScriptRoot/qa-test-fixture.ps1" $Work $RunId $NodeId $cb }
    $r = Invoke-Leaf @('-Command', 'report', '-RunId', $RunId, '-Worker', $Role, '-CallbackFile', $cb)
    if ($r.json.success -ne $true) { throw "report failed ($NodeId/$Role): $($r.raw)" }
}
function Do-Settle { param([string]$RunId, [string]$NodeId)
    Invoke-Bridge @('-Command', 'settle', '-RunId', $RunId, '-NodeId', $NodeId)
}

New-Item -ItemType Directory -Path $Work -Force | Out-Null
$null = git init -q $Work 2>$null
Push-Location $Work
try {
    # ================= S1: single-owner full chain (behavior-equivalent) =================
    $arch1 = New-Archive 'pm-s1' '[{"title":"S1 单链","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]'
    $ref1 = "$arch1/requirements/t1.md"
    $pf1 = Write-TestPlan (Join-Path $Work 'pm-s1-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch1 + '/task.json'), '-PlanFile', $pf1, '-NoPush')
    Assert-True ($r.json.success -eq $true) 'S1 promulgate ok'
    $b = Read-BridgeJson 'deliver-pm-s1'
    $cto = [string]$b.tasks.'1'.stages.CTO
    Assert-True ($cto -eq 'n2') 'S1 CTO head grafted under goal root' ("cto=$cto")
    Do-Deliver 'deliver-pm-s1' $cto 'CTO' $ref1
    $r = Do-Settle 'deliver-pm-s1' $cto
    Assert-True ($r.json.success -eq $true -and $r.json.data.phase -eq 'DESIGN' -and $r.json.data.flow_operation -like 'set-route DESIGN->IMPL*') 'S1 CTO settle switches to IMPL' ($r.raw)
    $t = Find-Task (Read-Tasks $arch1) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'DEV' -and [string]$t.phase -eq 'IMPL') 'S1 owners=[DEV] phase=IMPL'
    $dev = [string]$b.tasks.'1'.stages.DEV
    $b = Read-BridgeJson 'deliver-pm-s1'
    $dev = [string]$b.tasks.'1'.stages.DEV
    Assert-True ($dev -ne '' -and $null -ne $dev) 'S1 DEV node grafted after CTO settle'
    Do-Deliver 'deliver-pm-s1' $dev 'DEV' $ref1
    $r = Do-Settle 'deliver-pm-s1' $dev
    Assert-True ($r.json.success -eq $true -and $r.json.data.phase -eq 'IMPL') 'S1 DEV settle switches to VERIFY'
    $t = Find-Task (Read-Tasks $arch1) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'QA' -and [string]$t.phase -eq 'VERIFY') 'S1 owners=[QA] phase=VERIFY'
    $b = Read-BridgeJson 'deliver-pm-s1'
    $qa = [string]$b.tasks.'1'.stages.QA
    Do-Deliver 'deliver-pm-s1' $qa 'QA' $ref1
    $r = Do-Settle 'deliver-pm-s1' $qa
    Assert-True ($r.json.success -eq $true -and $r.json.data.task_lifecycle -eq 'completed') 'S1 QA settle completes task'
    $t = Find-Task (Read-Tasks $arch1) 1
    Assert-True ([string]$t.lifecycle -eq 'completed' -and $null -eq $t.phase) 'S1 lifecycle=completed phase=null'
    $chk = Invoke-Flow @('-Command', 'check', '-Archive', $arch1)
    Assert-True ($chk.json.data.issueCount -eq 0) 'S1 check clean' ($chk.raw)

    # ================= S2: parallel ["CTO","UX"] convergence =================
    $arch2 = New-Archive 'pm-s2' '[{"title":"S2 并行","requirement":"requirements/t1.md","currentOwners":["CTO","UX"],"designDocs":[]}]'
    $ref2 = "$arch2/requirements/t1.md"
    $pf2 = Write-TestPlan (Join-Path $Work 'pm-s2-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch2 + '/task.json'), '-PlanFile', $pf2, '-NoPush')
    Assert-True ($r.json.success -eq $true) 'S2 promulgate ok'
    $b = Read-BridgeJson 'deliver-pm-s2'
    $cto2 = [string]$b.tasks.'1'.stages.CTO
    $ux2  = [string]$b.tasks.'1'.stages.UX
    Assert-True ($cto2 -eq 'n2' -and $ux2 -eq 'n3' -and $cto2 -ne $ux2) 'S2 TWO heads built (CTO+UX)' ("cto=$cto2 ux=$ux2")
    Do-Deliver 'deliver-pm-s2' $cto2 'CTO' $ref2
    $r = Do-Settle 'deliver-pm-s2' $cto2
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 0) 'S2 CTO settle grafts NOTHING (remaining=[UX])' ($r.raw)
    $t = Find-Task (Read-Tasks $arch2) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'UX' -and [string]$t.phase -eq 'DESIGN') 'S2 narrowed to [UX] phase=DESIGN'
    $b = Read-BridgeJson 'deliver-pm-s2'
    Assert-True ($null -eq $b.tasks.'1'.stages.DEV) 'S2 no DEV node yet'
    Do-Deliver 'deliver-pm-s2' $ux2 'UX' $ref2
    $r = Do-Settle 'deliver-pm-s2' $ux2
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 1) 'S2 UX settle grafts exactly ONE DEV (convergence)' ($r.raw)
    $t = Find-Task (Read-Tasks $arch2) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'DEV' -and [string]$t.phase -eq 'IMPL') 'S2 owners=[DEV] phase=IMPL'
    $b = Read-BridgeJson 'deliver-pm-s2'
    $dev2 = [string]$b.tasks.'1'.stages.DEV
    # chain parent: DEV hangs under the last-settled node (UX)
    $devNode = Find-TreeNode 'deliver-pm-s2' $dev2
    $devParent = ''
    if ($null -ne $devNode) { $devParent = [string]$devNode.parent }
    Assert-True ($devParent -eq $ux2) 'S2 DEV grafted under last-settled UX node' ("dev=$dev2 parent=$devParent expected=$ux2")

    # ================= S3: serial within DESIGN (mid-flow expansion) =================
    $arch3 = New-Archive 'pm-s3' '[{"title":"S3 串行","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]'
    $ref3 = "$arch3/requirements/t1.md"
    $pf3 = Write-TestPlan (Join-Path $Work 'pm-s3-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $null = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch3 + '/task.json'), '-PlanFile', $pf3, '-NoPush')
    $b = Read-BridgeJson 'deliver-pm-s3'
    $cto3 = [string]$b.tasks.'1'.stages.CTO
    # planner expands the owner set within DESIGN (set-route no -Phase = narrowing against whitelist)
    $r = Invoke-Flow @('-Command', 'set-route', '-Archive', $arch3, '-TaskId', '1', '-To', 'CTO+UX')
    Assert-True ($r.json.success -eq $true -and [string]$r.json.data.phase -eq 'DESIGN') 'S3 expand to CTO+UX keeps DESIGN' ($r.raw)
    Do-Deliver 'deliver-pm-s3' $cto3 'CTO' $ref3
    $r = Do-Settle 'deliver-pm-s3' $cto3
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 1) 'S3 CTO settle grafts UX immediately (in-phase downstream)' ($r.raw)
    $t = Find-Task (Read-Tasks $arch3) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'UX' -and [string]$t.phase -eq 'DESIGN') 'S3 owners=[UX] still DESIGN'
    $b = Read-BridgeJson 'deliver-pm-s3'
    $ux3 = [string]$b.tasks.'1'.stages.UX
    Assert-True ($ux3 -ne '' -and $null -ne $ux3) 'S3 UX node exists after CTO settle'

    # ================= S4: QA test-first (3-way DESIGN) + QA re-entry in VERIFY =================
    $arch4 = New-Archive 'pm-s4' '[{"title":"S4 测试先行","requirement":"requirements/t1.md","currentOwners":["CTO","UX","QA"],"designDocs":[]}]'
    $ref4 = "$arch4/requirements/t1.md"
    $pf4 = Write-TestPlan (Join-Path $Work 'pm-s4-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $null = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch4 + '/task.json'), '-PlanFile', $pf4, '-NoPush')
    $b = Read-BridgeJson 'deliver-pm-s4'
    $cto4 = [string]$b.tasks.'1'.stages.CTO; $ux4 = [string]$b.tasks.'1'.stages.UX; $qa4 = [string]$b.tasks.'1'.stages.QA
    Assert-True ($cto4 -and $ux4 -and $qa4 -and ($cto4 -ne $ux4) -and ($ux4 -ne $qa4)) 'S4 THREE heads built (CTO+UX+QA)'
    Do-Deliver 'deliver-pm-s4' $qa4 'QA' $ref4
    $r = Do-Settle 'deliver-pm-s4' $qa4
    Assert-True ($r.json.success -eq $true -and $r.json.data.flow_operation -like 'set-route narrow*') 'S4 QA settle narrows only (no phase switch)' ($r.raw)
    $t = Find-Task (Read-Tasks $arch4) 1
    Assert-True ((@($t.currentOwners | Sort-Object) -join '+') -eq 'CTO+UX' -and [string]$t.phase -eq 'DESIGN') 'S4 owners=[CTO,UX] phase=DESIGN'
    Do-Deliver 'deliver-pm-s4' $cto4 'CTO' $ref4
    $null = Do-Settle 'deliver-pm-s4' $cto4
    Do-Deliver 'deliver-pm-s4' $ux4 'UX' $ref4
    $r = Do-Settle 'deliver-pm-s4' $ux4
    Assert-True ($r.json.success -eq $true) 'S4 UX settle (last of DESIGN) switches to IMPL'
    $b = Read-BridgeJson 'deliver-pm-s4'
    $dev4 = [string]$b.tasks.'1'.stages.DEV
    Do-Deliver 'deliver-pm-s4' $dev4 'DEV' $ref4
    $r = Do-Settle 'deliver-pm-s4' $dev4
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 1) 'S4 DEV settle grafts fresh QA (verify) node' ($r.raw)
    $b = Read-BridgeJson 'deliver-pm-s4'
    $qa4b = [string]$b.tasks.'1'.stages.QA
    Assert-True ($qa4b -ne $qa4) 'S4 QA verify node differs from done QA design node' ("design=$qa4 verify=$qa4b")
    $t = Find-Task (Read-Tasks $arch4) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'QA' -and [string]$t.phase -eq 'VERIFY') 'S4 owners=[QA] phase=VERIFY'

    # ================= S5: rollback -To CTO+UX -Phase DESIGN =================
    # reuse S2's run: task 1 is now owners=[DEV] phase=IMPL with $dev2 pending.
    # Deliver DEV with UNQUALIFIED evidence (no extras.verification) -> rollback target.
    Do-Deliver 'deliver-pm-s2' $dev2 'DEV' $ref2 $false
    $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-pm-s2', '-NodeId', $dev2)
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'SETTLE_EVIDENCE_REJECTED') 'S5 settle refuses unqualified delivery' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'rollback', '-RunId', 'deliver-pm-s2', '-NodeId', $dev2, '-To', 'CTO+UX', '-Phase', 'DESIGN', '-Reason', 'S5 设计缺陷回退')
    Assert-True ($r.json.success -eq $true) 'S5 rollback ok' ($r.raw)
    Assert-True (@($r.json.data.rebuilt_nodes).Count -eq 2) 'S5 rebuilt BOTH heads (CTO+UX)'
    $t = Find-Task (Read-Tasks $arch2) 1
    Assert-True ((@($t.currentOwners | Sort-Object) -join '+') -eq 'CTO+UX' -and [string]$t.phase -eq 'DESIGN') 'S5 set-route back to [CTO,UX] @ DESIGN'
    $tree = Invoke-Tree @('-Command', 'status', '-RunId', 'deliver-pm-s2')
    $rebuiltParents = @()
    foreach ($rn in @($r.json.data.rebuilt_nodes)) {
        $rnNode = Find-TreeNode 'deliver-pm-s2' ([string]$rn)
        if ($null -ne $rnNode) { $rebuiltParents += [string]$rnNode.parent }
    }
    $nonRoot = @($rebuiltParents | Where-Object { $_ -ne 'n1' })
    Assert-True ($nonRoot.Count -eq 0) 'S5 rebuilt heads sibling-attached at head layer (parent=n1)' ("parents=$($rebuiltParents -join ',')")
    # redo loop closes: settle both rebuilt heads -> DEV regrafted (fresh id), then full chain completes
    $b = Read-BridgeJson 'deliver-pm-s2'
    $cto5 = [string]$b.tasks.'1'.stages.CTO; $ux5 = [string]$b.tasks.'1'.stages.UX
    Do-Deliver 'deliver-pm-s2' $cto5 'CTO' $ref2
    $null = Do-Settle 'deliver-pm-s2' $cto5
    Do-Deliver 'deliver-pm-s2' $ux5 'UX' $ref2
    $r = Do-Settle 'deliver-pm-s2' $ux5
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 1) 'S5 redo converges back to ONE DEV'
    $b = Read-BridgeJson 'deliver-pm-s2'
    $dev5 = [string]$b.tasks.'1'.stages.DEV
    Assert-True ($dev5 -ne $dev2) 'S5 regrafted DEV differs from pruned node' ("old=$dev2 new=$dev5")
    Do-Deliver 'deliver-pm-s2' $dev5 'DEV' $ref2
    $null = Do-Settle 'deliver-pm-s2' $dev5
    $b = Read-BridgeJson 'deliver-pm-s2'
    $qa5 = [string]$b.tasks.'1'.stages.QA
    Do-Deliver 'deliver-pm-s2' $qa5 'QA' $ref2
    $r = Do-Settle 'deliver-pm-s2' $qa5
    Assert-True ($r.json.success -eq $true -and $r.json.data.task_lifecycle -eq 'completed') 'S5 loop closes after rollback redo'

    # ================= S6: promulgate phase gates =================
    # 6a: cross-phase owners, no stored phase -> GROUP_DIVERGENT_NEXT
    $arch6 = Join-Path $Work '.rdd/changes/archive/pm-s6a'
    New-Item -ItemType Directory -Path (Join-Path $arch6 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch6 'requirements/overview.md') "# pm-s6a`n`nS6a 归档`n"
    Write-Utf8NoBom (Join-Path $arch6 'requirements/t1.md') "# S6a 需求`n`n- **描述**：跨阶段 owner 集`n"
    Write-Utf8NoBom (Join-Path $arch6 'task.json') '{"version":1,"archive":"pm-s6a","tasks":[{"id":1,"title":"S6a 跨阶段","requirement":"requirements/t1.md","currentOwners":["UX","DEV"],"designDocs":[],"currentWorker":[],"remark":"","lifecycle":"active"}]}'
    $pf6a = Write-TestPlan (Join-Path $Work 'pm-s6a-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch6.Replace('\', '/') + '/task.json'), '-PlanFile', $pf6a, '-NoPush')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'GROUP_DIVERGENT_NEXT') 'S6a cross-phase owners -> GROUP_DIVERGENT_NEXT' ($r.raw)
    # 6b: stored junk phase -> PHASE_OWNER_MISMATCH
    $arch6b = Join-Path $Work '.rdd/changes/archive/pm-s6b'
    New-Item -ItemType Directory -Path (Join-Path $arch6b 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch6b 'requirements/overview.md') "# pm-s6b`n`nS6b 归档`n"
    Write-Utf8NoBom (Join-Path $arch6b 'requirements/t1.md') "# S6b 需求`n`n- **描述**：存量 phase 与 owner 冲突`n"
    Write-Utf8NoBom (Join-Path $arch6b 'task.json') '{"version":1,"archive":"pm-s6b","tasks":[{"id":1,"title":"S6b 冲突","requirement":"requirements/t1.md","currentOwners":["CTO","UX"],"phase":"IMPL","designDocs":[],"currentWorker":[],"remark":"","lifecycle":"active"}]}'
    $pf6b = Write-TestPlan (Join-Path $Work 'pm-s6b-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch6b.Replace('\', '/') + '/task.json'), '-PlanFile', $pf6b, '-NoPush')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'PHASE_OWNER_MISMATCH') 'S6b stored phase conflicts owners -> PHASE_OWNER_MISMATCH' ($r.raw)
    # 6c: flow check flags owners outside the stored phase (design test point 6)
    $arch6c = Join-Path $Work '.rdd/changes/archive/pm-s6c'
    New-Item -ItemType Directory -Path (Join-Path $arch6c 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch6c 'requirements/overview.md') "# pm-s6c`n`nS6c 归档`n"
    Write-Utf8NoBom (Join-Path $arch6c 'requirements/t1.md') "# S6c 需求`n`n- **描述**：UX+DEV 跨阶段集带 DESIGN phase`n"
    Write-Utf8NoBom (Join-Path $arch6c 'task.json') '{"version":1,"archive":"pm-s6c","tasks":[{"id":1,"title":"S6c 白名单违例","requirement":"requirements/t1.md","currentOwners":["UX","DEV"],"phase":"DESIGN","designDocs":[],"currentWorker":[],"remark":"","lifecycle":"active"}]}'
    $chk = Invoke-Flow @('-Command', 'check', '-Archive', '.rdd/changes/archive/pm-s6c')
    $phaseIssues = @(@($chk.json.data.issues) | Where-Object { $_ -like '*PHASE_OWNER_MISMATCH*' })
    Assert-True ($chk.json.data.issueCount -ge 1 -and $phaseIssues.Count -ge 1) 'S6c check reports PHASE_OWNER_MISMATCH for [UX,DEV]@DESIGN' ($chk.raw)
    # 6d: legacy null-phase cross-phase set stays silent (conservative degrade)
    $chk = Invoke-Flow @('-Command', 'check', '-Archive', '.rdd/changes/archive/pm-s6a')
    Assert-True ($chk.json.data.issueCount -eq 0) 'S6d check silent on legacy null-phase [UX,DEV]' ($chk.raw)

    # ================= S7: standalone ["QA"] = VERIFY =================
    $arch7 = New-Archive 'pm-s7' '[{"title":"S7 独立QA","requirement":"requirements/t1.md","currentOwners":["QA"],"designDocs":[]}]'
    $ref7 = "$arch7/requirements/t1.md"
    $t = Find-Task (Read-Tasks $arch7) 1
    Assert-True ([string]$t.phase -eq 'VERIFY') 'S7 init infers VERIFY for ["QA"]'
    $pf7 = Write-TestPlan (Join-Path $Work 'pm-s7-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $null = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch7 + '/task.json'), '-PlanFile', $pf7, '-NoPush')
    $b = Read-BridgeJson 'deliver-pm-s7'
    $qa7 = [string]$b.tasks.'1'.stages.QA
    Assert-True ($qa7 -eq 'n2') 'S7 QA head grafted'
    Do-Deliver 'deliver-pm-s7' $qa7 'QA' $ref7
    $r = Do-Settle 'deliver-pm-s7' $qa7
    Assert-True ($r.json.success -eq $true -and $r.json.data.task_lifecycle -eq 'completed') 'S7 QA settle completes (VERIFY is terminal)'
    $t = Find-Task (Read-Tasks $arch7) 1
    Assert-True ([string]$t.lifecycle -eq 'completed') 'S7 lifecycle completed'

    # ================= S8: legacy null-phase degrade (byte-identical old path) =================
    $arch8 = Join-Path $Work '.rdd/changes/archive/pm-s8'
    New-Item -ItemType Directory -Path (Join-Path $arch8 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch8 'requirements/overview.md') "# pm-s8`n`nS8 旧归档`n"
    Write-Utf8NoBom (Join-Path $arch8 'requirements/t1.md') "# S8 需求`n`n- **描述**：无 phase 旧格式`n"
    Write-Utf8NoBom (Join-Path $arch8 'task.json') '{"version":1,"archive":"pm-s8","tasks":[{"id":1,"title":"S8 存量","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[],"currentWorker":[],"remark":"","lifecycle":"active"}]}'
    $pf8 = Write-TestPlan (Join-Path $Work 'pm-s8-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch8.Replace('\', '/') + '/task.json'), '-PlanFile', $pf8, '-NoPush')
    Assert-True ($r.json.success -eq $true) 'S8 legacy promulgate ok (conservative degrade)' ($r.raw)
    $t = Find-Task (Read-Tasks '.rdd/changes/archive/pm-s8') 1
    Assert-True ($null -eq $t.phase) 'S8 task.json phase stays null (no hidden inference)'
    $b = Read-BridgeJson 'deliver-pm-s8'
    $cto8 = [string]$b.tasks.'1'.stages.CTO
    Do-Deliver 'deliver-pm-s8' $cto8 'CTO' "$($arch8.Replace('\','/'))/requirements/t1.md"
    $r = Do-Settle 'deliver-pm-s8' $cto8
    Assert-True ($r.json.success -eq $true -and $r.json.data.flow_operation -eq 'set-route CTO->DEV') 'S8 legacy settle walks the set-route legacy path' ($r.raw)
    $t = Find-Task (Read-Tasks '.rdd/changes/archive/pm-s8') 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'DEV' -and $null -eq $t.phase) 'S8 legacy semantics unchanged (owners=[DEV], phase null)'

    # ================= S9: multi-anchor deps =================
    $arch9 = New-Archive 'pm-s9' '[{"title":"S9 上游","requirement":"requirements/t1.md","currentOwners":["CTO","UX"],"designDocs":[]},{"title":"S9 下游","requirement":"requirements/t2.md","currentOwners":["CTO"],"designDocs":[],"dep":1}]'
    $ref9 = "$arch9/requirements/t1.md"
    $pf9 = Write-TestPlan (Join-Path $Work 'pm-s9-plan.json') @(@{ id = 'S1'; tasks = @(1, 2) }) @{ 2 = @(1) }
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch9 + '/task.json'), '-PlanFile', $pf9, '-NoPush')
    Assert-True ($r.json.success -eq $true) 'S9 promulgate ok'
    $b = Read-BridgeJson 'deliver-pm-s9'
    $upCto = [string]$b.tasks.'1'.stages.CTO; $upUx = [string]$b.tasks.'1'.stages.UX; $down = [string]$b.tasks.'2'.stages.CTO
    $downNode = Find-TreeNode 'deliver-pm-s9' $down
    $downDeps = @()
    if ($null -ne $downNode) { $downDeps = @($downNode.depends_on) | ForEach-Object { [string]$_ } }
    Assert-True ((@($downDeps | Sort-Object) -join '+') -eq (@(@($upCto, $upUx) | Sort-Object) -join '+')) 'S9 downstream depends on BOTH upstream heads' ("down=$down deps=$($downDeps -join '+') expected=$upCto+$upUx")
    Do-Deliver 'deliver-pm-s9' $upCto 'CTO' $ref9
    $rSettle9a = Do-Settle 'deliver-pm-s9' $upCto
    $nx = Invoke-Leaf @('-Command', 'next', '-RunId', 'deliver-pm-s9')
    $blockedHits = @(@($nx.json.data.blocked) | Where-Object { [string]$_.id -eq $down })
    Assert-True ($blockedHits.Count -ge 1) 'S9 downstream still blocked after ONE upstream head settled' ("down=$down settleOk=$($rSettle9a.json.success) blocked=$(@($nx.json.data.blocked) | ForEach-Object { $_.id })")
    Do-Deliver 'deliver-pm-s9' $upUx 'UX' $ref9
    $rSettle9b = Do-Settle 'deliver-pm-s9' $upUx
    $nx = Invoke-Leaf @('-Command', 'next', '-RunId', 'deliver-pm-s9')
    $pendingHits = @(@($nx.json.data.pending) | Where-Object { [string]$_.id -eq $down })
    Assert-True ($pendingHits.Count -ge 1) 'S9 downstream unlocked after BOTH upstream heads terminal' ("down=$down settleOk=$($rSettle9b.json.success) pending=$(@($nx.json.data.pending) | ForEach-Object { $_.id })")

    # ================= S10: set-route whitelist hard constraint (AC-1) =================
    $arch10 = New-Archive 'pm-s10' '[{"title":"S10 白名单","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]'
    # 10a: leaving the current phase without -Phase -> SET_PHASE_REQUIRED
    $r = Invoke-Flow @('-Command', 'set-route', '-Archive', $arch10, '-TaskId', '1', '-To', 'CTO+DEV')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'SET_PHASE_REQUIRED') 'S10a cross-phase -To without -Phase -> SET_PHASE_REQUIRED' ($r.raw)
    # 10b: explicit -Phase but owner outside its whitelist -> PHASE_OWNER_MISMATCH
    $r = Invoke-Flow @('-Command', 'set-route', '-Archive', $arch10, '-TaskId', '1', '-To', 'CTO+UX', '-Phase', 'IMPL')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'PHASE_OWNER_MISMATCH') 'S10b -To CTO+UX not in PhaseRoles[IMPL] -> PHASE_OWNER_MISMATCH' ($r.raw)
    # 10c: rejected writes must not pollute task.json (owners/phase unchanged)
    $t = Find-Task (Read-Tasks $arch10) 1
    Assert-True ((@($t.currentOwners) -join '+') -eq 'CTO' -and [string]$t.phase -eq 'DESIGN') 'S10c task.json untouched after guard rejections' ("owners=$(@($t.currentOwners) -join '+') phase=$($t.phase)")
    # 10d: explicit atomic phase switch is the legal path
    $r = Invoke-Flow @('-Command', 'set-route', '-Archive', $arch10, '-TaskId', '1', '-To', 'QA', '-Phase', 'VERIFY')
    Assert-True ($r.json.success -eq $true -and [string]$r.json.data.phase -eq 'VERIFY') 'S10d -Phase VERIFY -To QA switches atomically' ($r.raw)
    $t = Find-Task (Read-Tasks $arch10) 1
    Assert-True ((@($t.currentOwners) -join '+') -eq 'QA' -and [string]$t.phase -eq 'VERIFY') 'S10d owners=[QA] phase=VERIFY persisted'
    # 10e/10f: legacy null-phase task without -Phase
    $r = Invoke-Flow @('-Command', 'set-route', '-Archive', '.rdd/changes/archive/pm-s8', '-TaskId', '1', '-To', 'CTO+DEV')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'PHASE_OWNER_MISMATCH') 'S10e legacy spanning set (no stored phase) -> PHASE_OWNER_MISMATCH' ($r.raw)
    $r = Invoke-Flow @('-Command', 'set-route', '-Archive', '.rdd/changes/archive/pm-s8', '-TaskId', '1', '-To', 'QA')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'SET_PHASE_REQUIRED') 'S10f legacy ambiguous QA (DESIGN/VERIFY) without -Phase -> SET_PHASE_REQUIRED' ($r.raw)

    # ================= S11: terminal lifecycle forces phase=null (AC-1, write side + check guard) =================
    $arch11 = New-Archive 'pm-s11' '[{"title":"S11 终态","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]'
    $r = Invoke-Flow @('-Command', 'deprecate', '-Archive', $arch11, '-TaskId', '1')
    Assert-True ($r.json.success -eq $true) 'S11a deprecate ok' ($r.raw)
    $t = Find-Task (Read-Tasks $arch11) 1
    Assert-True ([string]$t.lifecycle -eq 'deprecated' -and $null -eq $t.phase) 'S11a deprecated task carries phase=null' ("lifecycle=$($t.lifecycle) phase=$($t.phase)")
    # hand-written archives violating the invariant are flagged by check (both terminal values)
    $arch11b = Join-Path $Work '.rdd/changes/archive/pm-s11b'
    New-Item -ItemType Directory -Path (Join-Path $arch11b 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch11b 'requirements/overview.md') "# pm-s11b`n`nS11b 归档`n"
    Write-Utf8NoBom (Join-Path $arch11b 'requirements/t1.md') "# S11b 需求`n`n- **描述**：终态残留 phase`n"
    Write-Utf8NoBom (Join-Path $arch11b 'task.json') '{"version":1,"archive":"pm-s11b","tasks":[{"id":1,"title":"S11b deprecated 残留","requirement":"requirements/t1.md","currentOwners":["CTO"],"phase":"DESIGN","designDocs":[],"currentWorker":[],"remark":"","lifecycle":"deprecated"},{"id":2,"title":"S11b completed 残留","requirement":"requirements/t1.md","currentOwners":["QA"],"phase":"VERIFY","designDocs":[],"currentWorker":[],"remark":"","lifecycle":"completed"}]}'
    $chk = Invoke-Flow @('-Command', 'check', '-Archive', '.rdd/changes/archive/pm-s11b')
    $conflicts = @(@($chk.json.data.issues) | Where-Object { $_ -like '*PHASE_LIFECYCLE_CONFLICT*' })
    Assert-True ($chk.json.data.issueCount -ge 2 -and $conflicts.Count -ge 2) 'S11b check flags phase residue on deprecated AND completed tasks' ($chk.raw)

    # ================= S12: show read side exposes normalized phase (AC-4/AC-8) =================
    # (use arch10: still active at QA@VERIFY after S10d; arch2 went completed in S5)
    $r = Invoke-Flow @('-Command', 'show', '-Archive', $arch10)
    $shown = @($r.json.data.tasks)[0]
    Assert-True ($r.json.success -eq $true -and [string]$shown.phase -eq 'VERIFY') 'S12a show exposes phase=VERIFY for phase-aware archive' ("phase=$($shown.phase)")
    $r = Invoke-Flow @('-Command', 'show', '-Archive', '.rdd/changes/archive/pm-s8')
    Assert-True ($r.json.success -eq $true) 'S12b show on legacy archive does not crash' ($r.raw)
    $shown8 = @($r.json.data.tasks)[0]
    Assert-True ($null -eq $shown8.phase) 'S12b legacy show phase=null (conservative degrade)' ("phase=$($shown8.phase)")

    # ================= S13: rollback demands explicit -Phase (edge E2) =================
    $arch13 = New-Archive 'pm-s13' '[{"title":"S13 歧义","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]'
    $pf13 = Write-TestPlan (Join-Path $Work 'pm-s13-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $null = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch13 + '/task.json'), '-PlanFile', $pf13, '-NoPush')
    $r = Invoke-Bridge @('-Command', 'rollback', '-RunId', 'deliver-pm-s13', '-NodeId', 'n2', '-To', 'CTO+UX', '-Reason', 'no phase given')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'SET_PHASE_REQUIRED') 'S13 rollback without -Phase -> SET_PHASE_REQUIRED' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'rollback', '-RunId', 'deliver-pm-s13', '-NodeId', 'n2', '-To', 'QA', '-Phase', 'DESIGN', '-Reason', 'pending guard check')
    Assert-True ($r.json.success -eq $false -and $r.json.error.code -eq 'ROLLBACK_REQUIRES_REPORTED') 'S13 pending node still guarded after explicit -To/-Phase (guards ordered)' ($r.raw)

    # ================= S14: machine-readable 依赖关系 notation (依赖：#N) =================
    # spec: rdd-pm/references/requirement-item-template.md「依赖关系标注规范」—
    # canonical form derives deps; prose form derives EMPTY (why the spec exists);
    # bracketed remarks are stripped whole before matching (TC-B105 fix: a number
    # inside a remark — flat or after an unclosed bracket — never derives).
    $arch14 = New-Archive 'pm-s14' '[{"title":"S14 上游","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]},{"title":"S14 下游单依赖","requirement":"requirements/t2.md","currentOwners":["CTO"],"designDocs":[]},{"title":"S14 下游多依赖","requirement":"requirements/t3.md","currentOwners":["CTO"],"designDocs":[]},{"title":"S14 散文依赖","requirement":"requirements/t4.md","currentOwners":["CTO"],"designDocs":[]},{"title":"S14 备注异编号","requirement":"requirements/t5.md","currentOwners":["CTO"],"designDocs":[]},{"title":"S14 未闭合括号","requirement":"requirements/t6.md","currentOwners":["CTO"],"designDocs":[]}]'
    # rewrite the dep fields in the NEW canonical notation (New-Archive only writes the legacy form)
    Write-Utf8NoBom (Join-Path $Work ($arch14 + '/requirements/t2.md')) "# S14 下游单依赖`n`n- **描述**：机读单依赖`n- **验收标准**：见 phase-model.md`n- **依赖关系**：依赖：#1（数据由 #1 提供）`n"
    Write-Utf8NoBom (Join-Path $Work ($arch14 + '/requirements/t3.md')) "# S14 下游多依赖`n`n- **描述**：机读多依赖`n- **验收标准**：见 phase-model.md`n- **依赖关系**：依赖：#1、#2`n"
    Write-Utf8NoBom (Join-Path $Work ($arch14 + '/requirements/t4.md')) "# S14 散文依赖`n`n- **描述**：旧式散文标注`n- **验收标准**：见 phase-model.md`n- **依赖关系**：粗粒度可并行批次来自 R3`n"
    Write-Utf8NoBom (Join-Path $Work ($arch14 + '/requirements/t5.md')) "# S14 备注异编号`n`n- **描述**：备注含不同编号(规范: 备注剥离, 不参与推导)`n- **验收标准**：见 phase-model.md`n- **依赖关系**：依赖：#1（上游 #2 提供数据）`n"
    Write-Utf8NoBom (Join-Path $Work ($arch14 + '/requirements/t6.md')) "# S14 未闭合括号`n`n- **描述**：括号未闭合(规范: 自该括号起视为备注)`n- **验收标准**：见 phase-model.md`n- **依赖关系**：依赖：#1（另参考需求 3`n"
    $ref14 = "$arch14/requirements/t1.md"
    $pf14 = Write-TestPlan (Join-Path $Work 'pm-s14-plan.json') @(@{ id = 'S1'; tasks = @(1, 2, 3, 4, 5, 6) }) @{ 2 = @(1); 3 = @(1, 2); 5 = @(1); 6 = @(1) }
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch14 + '/task.json'), '-PlanFile', $pf14, '-NoPush')
    Assert-True ($r.json.success -eq $true) 'S14 promulgate ok (plan DAG matches derived deps)' ($r.raw)
    $b = Read-BridgeJson 'deliver-pm-s14'
    Assert-True ((@($b.tasks.'2'.dep_task_ids) -join '+') -eq '1') 'S14 canonical single dep derived (依赖：#1)' ("dep_task_ids=$(@($b.tasks.'2'.dep_task_ids) -join '+')")
    Assert-True ((@($b.tasks.'3'.dep_task_ids) | Sort-Object) -join '+' -eq '1+2') 'S14 canonical multi dep derived (依赖：#1、#2)' ("dep_task_ids=$(@($b.tasks.'3'.dep_task_ids) -join '+')")
    Assert-True (@(@($b.tasks.'4'.dep_task_ids)).Count -eq 0) 'S14 prose dep derives EMPTY (notation is what the parser reads)' ("dep_task_ids=$(@($b.tasks.'4'.dep_task_ids) -join '+')")
    Assert-True ((@($b.tasks.'5'.dep_task_ids) -join '+') -eq '1') 'S14 remark number NOT derived (依赖：#1（上游 #2 提供数据）→ @(1), TC-B105)' ("dep_task_ids=$(@($b.tasks.'5'.dep_task_ids) -join '+')")
    Assert-True ((@($b.tasks.'6'.dep_task_ids) -join '+') -eq '1') 'S14 unclosed bracket: tail is remark (依赖：#1（另参考需求 3 → @(1))' ("dep_task_ids=$(@($b.tasks.'6'.dep_task_ids) -join '+')")
    $h1 = [string]$b.tasks.'1'.stages.CTO; $h2 = [string]$b.tasks.'2'.stages.CTO; $h3 = [string]$b.tasks.'3'.stages.CTO; $h4 = [string]$b.tasks.'4'.stages.CTO
    $n2 = Find-TreeNode 'deliver-pm-s14' $h2
    $n2Deps = @()
    if ($null -ne $n2) { $n2Deps = @($n2.depends_on) | ForEach-Object { [string]$_ } }
    Assert-True (($n2Deps -join '+') -eq $h1) 'S14 backward dep EDGE materialized (downstream head depends_on upstream head)' ("deps=$($n2Deps -join '+') expected=$h1")
    $nx = Invoke-Leaf @('-Command', 'next', '-RunId', 'deliver-pm-s14')
    $blockedIds = @(@($nx.json.data.blocked) | ForEach-Object { [string]$_.id })
    Assert-True (($blockedIds -contains $h2) -and ($blockedIds -contains $h3)) 'S14 dependents BLOCKED before upstream settles (no wrong-order push)' ("blocked=$($blockedIds -join '+')")
    Assert-True (-not ($blockedIds -contains $h4)) 'S14 prose-dep task NOT blocked (empty derivation grants no edge)' ("blocked=$($blockedIds -join '+')")
    Do-Deliver 'deliver-pm-s14' $h1 'CTO' $ref14
    $r14 = Do-Settle 'deliver-pm-s14' $h1
    Assert-True ($r14.json.success -eq $true) 'S14 upstream settles' ($r14.raw)
    $nx = Invoke-Leaf @('-Command', 'next', '-RunId', 'deliver-pm-s14')
    $pendingIds = @(@($nx.json.data.pending) | ForEach-Object { [string]$_.id })
    $blockedIds = @(@($nx.json.data.blocked) | ForEach-Object { [string]$_.id })
    Assert-True ($pendingIds -contains $h2) 'S14 single-dep dependent UNLOCKED after upstream terminal' ("pending=$($pendingIds -join '+')")
    Assert-True ($blockedIds -contains $h3) 'S14 multi-dep dependent still blocked (also needs #2)' ("blocked=$($blockedIds -join '+')")

    # ================= S15: settle narrowing with CLAIMED/REPORTED peers (settle-route-narrow-duplicate-graft) =================
    # incident 2026-10-09 ops-dashboard-project-switcher: Get-LiveStageNode read .status
    # off the RAW status-view shapes — claimed/reported buckets carry rich objects
    # WITHOUT a status field (bucket membership IS the status), so every claimed or
    # reported peer looked dead and Invoke-EnsureStageNodes re-grafted live owners at
    # each settle narrowing (duplicate nodes + duplicate dispatches, pruned as
    # "重复 graft" three times in that run, bridge.tasks.stages poisoned by the
    # whitelist overwrite). S2/S4 keep peers PENDING at settle time (string buckets
    # synthesize status fine) — S15 pins the claimed AND reported peer shapes.
    $arch15 = New-Archive 'pm-s15' '[{"title":"S15 并行三头","requirement":"requirements/t1.md","currentOwners":["CTO","UX","QA"],"designDocs":[]}]'
    $ref15 = "$arch15/requirements/t1.md"
    $pf15 = Write-TestPlan (Join-Path $Work 'pm-s15-plan.json') @(@{ id = 'S1'; tasks = @(1) }) @{}
    $null = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', ($arch15 + '/task.json'), '-PlanFile', $pf15, '-NoPush')
    $b = Read-BridgeJson 'deliver-pm-s15'
    $cto15 = [string]$b.tasks.'1'.stages.CTO
    $ux15  = [string]$b.tasks.'1'.stages.UX
    $qa15  = [string]$b.tasks.'1'.stages.QA
    Assert-True ($cto15 -and $ux15 -and $qa15 -and ((@($cto15, $ux15, $qa15) | Sort-Object -Unique).Count -eq 3)) 'S15 THREE heads built (CTO+UX+QA)' ("cto=$cto15 ux=$ux15 qa=$qa15")
    # peers in flight, exactly the shapes the old guard misread: UX claimed (worker
    # active), QA claimed-then-reported (awaiting settle)
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-pm-s15', '-NodeId', $ux15, '-Role', 'UX')
    Assert-True ($r.json.success -eq $true) 'S15 UX peer claimed (in-flight shape)' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-pm-s15', '-NodeId', $qa15, '-Role', 'QA')
    Assert-True ($r.json.success -eq $true) 'S15 QA peer claimed' ($r.raw)
    $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-pm-s15', '-Worker', 'QA', '-CallbackFile', (New-Cb $qa15 $ref15 $true))
    Assert-True ($r.json.success -eq $true) 'S15 QA peer reported (awaiting-settle shape)' ($r.raw)
    # first narrowing: CTO settles while UX claimed & QA reported -> ZERO grafts
    Do-Deliver 'deliver-pm-s15' $cto15 'CTO' $ref15
    $r = Do-Settle 'deliver-pm-s15' $cto15
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 0) 'S15 CTO settle grafts NOTHING while UX claimed & QA reported' ($r.raw)
    $b = Read-BridgeJson 'deliver-pm-s15'
    Assert-True ([string]$b.tasks.'1'.stages.UX -eq $ux15) 'S15 UX mapping UNCHANGED (no duplicate graft / no whitelist poisoning)' ("ux=$($b.tasks.'1'.stages.UX) expected=$ux15")
    Assert-True ([string]$b.tasks.'1'.stages.QA -eq $qa15) 'S15 QA mapping UNCHANGED' ("qa=$($b.tasks.'1'.stages.QA) expected=$qa15")
    $extra15 = @((Read-TreeNodes 'deliver-pm-s15') | ForEach-Object { [string]$_.id } | Where-Object { $_ -notin @('n1', $cto15, $ux15, $qa15) })
    Assert-True ($extra15.Count -eq 0) 'S15 tree grew ZERO extra nodes' ("extra=$($extra15 -join '+')")
    # second narrowing (incident shape n5-settle): QA settles while UX still claimed
    $r = Do-Settle 'deliver-pm-s15' $qa15
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 0) 'S15 QA settle grafts NOTHING while UX claimed' ($r.raw)
    $b = Read-BridgeJson 'deliver-pm-s15'
    Assert-True ([string]$b.tasks.'1'.stages.UX -eq $ux15) 'S15 UX mapping still UNCHANGED after second narrowing' ("ux=$($b.tasks.'1'.stages.UX) expected=$ux15")
    # convergence intact: last DESIGN owner settles -> phase switch grafts exactly ONE DEV
    # (UX is ALREADY claimed by the setup above — report directly, no re-claim)
    $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-pm-s15', '-Worker', 'UX', '-CallbackFile', (New-Cb $ux15 $ref15 $true))
    Assert-True ($r.json.success -eq $true) 'S15 UX reports (already claimed by setup)' ($r.raw)
    $r = Do-Settle 'deliver-pm-s15' $ux15
    Assert-True ($r.json.success -eq $true -and @($r.json.data.next_stage_nodes).Count -eq 1) 'S15 UX settle grafts exactly ONE DEV (convergence intact)' ($r.raw)
    $t = Find-Task (Read-Tasks $arch15) 1
    Assert-True (@($t.currentOwners) -join '+' -eq 'DEV' -and [string]$t.phase -eq 'IMPL') 'S15 owners=[DEV] phase=IMPL' ("owners=$($t.currentOwners -join '+') phase=$($t.phase)")
}
finally {
    Pop-Location
}

$failed = @($Results | Where-Object { -not $_.ok })
Write-Output ('total: {0}  failed: {1}' -f $Results.Count, $failed.Count)
if ($failed.Count -gt 0) { exit 1 }
exit 0
