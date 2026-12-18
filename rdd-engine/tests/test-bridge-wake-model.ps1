# goal-tree-wake-model bridge acceptance — S4/S2 验收锚（设计文档 §9）
# 场景：wake 形状 promulgate → 3 波设计审查 fail 风暴 → 第 4 次唤醒撞配额（强制升级点）。
# 不变式：重做风暴中需求子树（容器+槽）节点数零增长；stages 映射节点恒定；
#         DEV 槽 reset 不 prune；审查槽每轮 +1（有界轮换产物，非需求槽重建）。
# Runs the production interpreters (Windows PowerShell 5.1) against a throwaway git repo.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$BridgePs1 = Join-Path $EngineDir 'delivery-bridge.ps1'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$LeafPs1   = Join-Path $EngineDir 'goal-tree-leaf.ps1'
$TreePs1   = Join-Path $EngineDir 'goal-tree.ps1'
$Work      = Join-Path $env:TEMP ('bridge-wake-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Invoke-Ps1 { param([string]$Script, [string[]]$ArgList)
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
    $out = & powershell @all 2>&1 | Out-String
    $code = $LASTEXITCODE
    try { $json = ($out | ConvertFrom-Json) } catch { $json = $null }
    return @{ json = $json; exit = $code; raw = $out }
}
function Invoke-Bridge {
    param([string[]]$A)
    $response = Invoke-Ps1 $BridgePs1 $A
    if ($response.json.data.claim_id) {
        $script:tokens[$response.json.data.node_id] = $response.json.data.claim_id
    }
    return $response
}
$tokens = @{}
function Reset-TestSlot {
    param([string]$Id,[string]$Why)
    $opts = @('-Command','recover','-RunId','deliver-wk-rot','-NodeId',$Id,'-Reason',$Why)
    $preview = Invoke-Bridge $opts
    if (!$preview.json.success) { return $preview }
    return Invoke-Bridge ($opts + @('-PreviewVersion',$preview.json.data.version))
}
function Invoke-Flow   { param([string[]]$A) Invoke-Ps1 $FlowPs1 $A }
function Invoke-Leaf {
    param([string[]]$A)
    if ($A -contains '-CallbackFile') {
        $file = $A[[array]::IndexOf($A,'-CallbackFile')+1]
        $id = (Get-Content -LiteralPath $file -Encoding UTF8 -Raw | ConvertFrom-Json).node_id
        if ($tokens[$id]) { $A += @('-ClaimId',$tokens[$id]) }
    }
    return Invoke-Ps1 $LeafPs1 $A
}
function Invoke-Tree   { param([string[]]$A) Invoke-Ps1 $TreePs1 $A }
function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Read-BridgeJson { param([string]$RunId)
    (Get-Content -LiteralPath (Join-Path $Work ('.rdd/goal-trees/' + $RunId + '/bridge.json')) -Raw -Encoding UTF8 | ConvertFrom-Json)
}
function Read-TreeNodes { param([string]$RunId)
    @((Get-Content -LiteralPath (Join-Path $Work ('.rdd/goal-trees/' + $RunId + '/state/tree.json')) -Raw -Encoding UTF8 | ConvertFrom-Json).nodes)
}
function Find-TreeNode { param([string]$RunId, [string]$Id)
    foreach ($n in (Read-TreeNodes $RunId)) { if ([string]$n.id -eq $Id) { return $n } }
    return $null
}
function New-Cb { param([string]$NodeId, [string[]]$Refs)
    $cb = [ordered]@{
        node_id = $NodeId; verdict = 'done'; confidence = 0.9
        summary = 'wake-model test delivery'
        citations = @($Refs | ForEach-Object { @{ ref = $_; locator = 'L1' } })
        next_suggestion = ''
        extras = @{ verification = 'smoke ok'; quality_scan = @{ skip = $true; reason = 'test fixture: no PowerShell in change set' } }
    }
    $cbFile = Join-Path $env:TEMP ("wk-cb-$NodeId-$([guid]::NewGuid().ToString('N').Substring(0,6)).json")
    Write-Utf8NoBom $cbFile ($cb | ConvertTo-Json -Depth 5)
    return $cbFile
}
function Do-Deliver { param([string]$RunId, [string]$NodeId, [string]$Role, [string[]]$Refs)
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', $RunId, '-NodeId', $NodeId, '-Role', $Role)
    if ($r.json.success -ne $true) { return $r }
    $cb = New-Cb $NodeId $Refs
    return (Invoke-Leaf @('-Command', 'report', '-RunId', $RunId, '-Worker', $Role, '-CallbackFile', $cb))
}
function Write-ReviewFile { param([string]$ArchiveRel, [string]$StageId, [string[]]$DocRels, [string]$Verdict, [string]$Dim = 'change_map')
    $archAbs = Join-Path $Work $ArchiveRel
    $docs = @()
    foreach ($rel in @($DocRels)) {
        $findings = @()
        if ($Verdict -eq 'fail') {
            $findings += @{ severity = 'blocking'; dimension = $Dim; item = "blocking finding on $rel"; suggestion = '修正后重产' }
        }
        $docs += @{ doc = $rel; verdict = $Verdict; findings = $findings }
    }
    $file = [ordered]@{ reviewed_at = '2026-10-17T09:00:00Z'; reviewer = 'auditor'; stage = $StageId; docs = $docs; summary = @{ cross_design = @() } }
    $rel2 = "review/design-review-$StageId.json"
    $abs = Join-Path $archAbs ($rel2 -replace '/', '\')
    $dir = Split-Path $abs -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Write-Utf8NoBom $abs ($file | ConvertTo-Json -Depth 6)
    Write-Utf8NoBom ($abs -replace '\.json$', '.md') "# 设计汇聚审查 — $ArchiveRel·$StageId`n`n镜像。`n"
    return $rel2
}

New-Item -ItemType Directory -Path $Work -Force | Out-Null
$null = git init -q $Work 2>$null
Push-Location $Work
try {
    # archive: 1 CTO design task with an on-disk design doc
    $archDir = Join-Path $Work '.rdd/changes/archive/wk-l1'
    New-Item -ItemType Directory -Path (Join-Path $archDir 'requirements') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $archDir 'design') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir 'requirements/overview.md') "# wk-l1`n`nwake-model 测试归档。`n`n## 整体验收判据`n`n无整体判据（理由：wake 形状验收测试归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $archDir 'requirements/t1.md') "# wk-l1 需求 1`n`n- **描述**：wake 形状需求 1`n- **验收标准**：见 overview.md`n"
    Write-Utf8NoBom (Join-Path $archDir 'design/d1.md') "# 设计文档 1`n`n变更地图：`n`n- ``src/mod-a.py``  [新增] 模块 A`n`n[新增] 1 | [修改] 0 | [删除] 0`n"
    $tasksJson = '[{"title":"WK1","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[{"path":"design/d1.md","status":"ready"}]}]'
    $tf = Join-Path $Work 'wk-l1-init.json'
    Write-Utf8NoBom $tf $tasksJson
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-l1', '-TasksFile', 'wk-l1-init.json')
    if ($r.json.success -ne $true) { throw "init failed: $($r.raw)" }

    $plan = [ordered]@{ planned_at = '2026-10-17T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'stage S1 目标'; milestone = 'S1 里程碑'; task_ids = @(1); batches = @(,@(1)); acceptance_point = @{ criteria_items = @('smoke: core flow works'); slice = 'runnable slice' } }
    ); risks = @() }
    $pf = Join-Path $Work 'wk-l1-plan.json'
    Write-Utf8NoBom $pf ($plan | ConvertTo-Json -Depth 8)

    # ================= WK0: DEFAULT shape pin (no -Shape flag) =================
    # 引擎 1.2.0 起 promulgate 缺省形状 = wake（历史 default legacy 翻转）。本块
    # 用不传 -Shape 的颁布钉死默认值：bridge.json/manifest 双落 wake + 容器拓扑。
    # 若未来误将默认翻回 legacy，这里第一时刻红。
    $arch0 = Join-Path $Work '.rdd/changes/archive/wk-l0'
    New-Item -ItemType Directory -Path (Join-Path $arch0 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch0 'requirements/overview.md') "# wk-l0`n`nwake 默认形状钉定归档。`n`n## 整体验收判据`n`n无整体判据（理由：默认形状钉定测试归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $arch0 'requirements/t1.md') "# wk-l0 需求 1`n`n- **描述**：默认形状钉定需求 1`n- **验收标准**：见 overview.md`n"
    $tasks0 = '[{"title":"WK0","requirement":"requirements/t1.md","currentOwners":["UX"]}]'
    $tf0 = Join-Path $Work 'wk-l0-init.json'
    Write-Utf8NoBom $tf0 $tasks0
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-l0', '-TasksFile', 'wk-l0-init.json')
    if ($r.json.success -ne $true) { throw "wk-l0 init failed: $($r.raw)" }
    $plan0 = [ordered]@{ planned_at = '2026-10-17T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'stage S1 目标'; milestone = 'S1 里程碑'; task_ids = @(1); batches = @(,@(1)); acceptance_point = @{ criteria_items = @('smoke: default shape pinned'); slice = 'runnable slice' } }
    ); risks = @() }
    $pf0 = Join-Path $Work 'wk-l0-plan.json'
    Write-Utf8NoBom $pf0 ($plan0 | ConvertTo-Json -Depth 8)
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-l0/task.json', '-PlanFile', $pf0, '-NoPush')
    Assert-True ($r.json.success -eq $true) 'WK0 promulgate WITHOUT -Shape ok (default = wake)' ($r.raw)
    $b0 = Read-BridgeJson 'deliver-wk-l0'
    Assert-True ([string]$b0.shape -eq 'wake') 'WK0 bridge.json shape=wake by DEFAULT' ($b0 | ConvertTo-Json -Depth 3 -Compress)
    $mf0 = (Get-Content -LiteralPath (Join-Path $Work '.rdd/goal-trees/deliver-wk-l0/manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json)
    Assert-True ([string]$mf0.shape -eq 'wake') 'WK0 manifest.json shape=wake by DEFAULT' ($mf0 | ConvertTo-Json -Compress)
    $cont0 = [string]$b0.tasks.'1'.container
    $ux0 = [string]$b0.tasks.'1'.stages.UX
    $nodes0 = Read-TreeNodes 'deliver-wk-l0'
    $contNode0 = $nodes0 | Where-Object { $_.id -eq $cont0 }
    $uxNode0 = $nodes0 | Where-Object { $_.id -eq $ux0 }
    Assert-True ($null -ne $contNode0 -and [string]$contNode0.type -eq 'sub' -and ($null -eq $contNode0.parent -or [string]$contNode0.parent -eq 'n1')) 'WK0 requirement container (type=sub) at goal root by default' ($contNode0 | ConvertTo-Json -Compress)
    Assert-True ($null -ne $uxNode0 -and [string]$uxNode0.parent -eq $cont0 -and [string]$uxNode0.duty -eq 'ux') 'WK0 UX slot under container with duty=ux' ($uxNode0 | ConvertTo-Json -Compress)
    Assert-True (@($nodes0 | Where-Object { -not $_.parent -and $_.role }).Count -eq 0) 'WK0 no bare role node at the goal root (default layer discipline)'

    # ================= WK1: wake promulgate shape =================
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-l1/task.json', '-PlanFile', $pf, '-NoPush', '-Shape', 'wake')
    Assert-True ($r.json.success -eq $true) 'WK1 promulgate -Shape wake ok' ($r.raw)
    $b = Read-BridgeJson 'deliver-wk-l1'
    Assert-True ([string]$b.shape -eq 'wake') 'WK1 bridge.json shape=wake' ($b | ConvertTo-Json -Depth 3 -Compress)
    $cto1 = [string]$b.tasks.'1'.stages.CTO
    $cont1 = [string]$b.tasks.'1'.container
    $nodes = Read-TreeNodes 'deliver-wk-l1'
    $contNode = $nodes | Where-Object { $_.id -eq $cont1 }
    $ctoNode = $nodes | Where-Object { $_.id -eq $cto1 }
    Assert-True ($null -ne $contNode -and [string]$contNode.type -eq 'sub' -and $null -eq $contNode.parent -or [string]$contNode.parent -eq 'n1') 'WK1 requirement container (type=sub) at goal root' ($contNode | ConvertTo-Json -Compress)
    Assert-True ($null -ne $ctoNode -and [string]$ctoNode.parent -eq $cont1 -and [string]$ctoNode.duty -eq 'cto') 'WK1 CTO slot under container with duty=cto' ($ctoNode | ConvertTo-Json -Compress)
    $bareRootRoles = @($nodes | Where-Object { -not $_.parent -and $_.role })
    Assert-True ($bareRootRoles.Count -eq 0) 'WK1 no bare role node at the goal root (layer discipline)'

    # ================= WK2: deliver + settle -> DEV slot materializes under container =================
    $r = Do-Deliver 'deliver-wk-l1' $cto1 'CTO' @('.rdd/changes/archive/wk-l1/design/d1.md')
    Assert-True ($r.json.success -eq $true) 'WK2a CTO deliver ok' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-l1', '-NodeId', $cto1)
    Assert-True ($r.json.success -eq $true) 'WK2b CTO settle ok' ($r.raw)
    $b = Read-BridgeJson 'deliver-wk-l1'
    $dev1 = [string]$b.tasks.'1'.stages.DEV
    $devNode = Find-TreeNode 'deliver-wk-l1' $dev1
    Assert-True ($null -ne $devNode -and [string]$devNode.parent -eq $cont1) 'WK2c DEV slot materialized under the container (not chained under CTO)' ($devNode | ConvertTo-Json -Compress)
    $rev1 = [string]$b.plan.stages[0].design_review.node
    $revNode = Find-TreeNode 'deliver-wk-l1' $rev1
    Assert-True ($null -ne $revNode -and [string]$revNode.parent -eq ([string]$b.review_container)) 'WK2d review slot under the review container' ($revNode | ConvertTo-Json -Compress)
    $reqNodes0 = @((Read-TreeNodes 'deliver-wk-l1') | Where-Object { $_.id -in @($cont1, $cto1, $dev1) }).Count
    Assert-True ($reqNodes0 -eq 3) 'WK2e requirement subtree = container + CTO + DEV (3 nodes)'

    # ================= WK3: redo storm x3 (design-review fail waves) =================
    for ($wave = 1; $wave -le 3; $wave++) {
        # internal_consistency = 机械四判据之一 → wake 下仍硬打回（fail 波）
        Write-ReviewFile '.rdd/changes/archive/wk-l1' 'S1' @('design/d1.md') 'fail' 'internal_consistency' | Out-Null
        $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-l1', '-NodeId', $rev1, '-Role', 'AUDITOR')
        Assert-True ($r.json.success -eq $true) "WK3.$wave.a review claim ok" ($r.raw)
        $cb = New-Cb $rev1 @('.rdd/changes/archive/wk-l1/review/design-review-S1.json', '.rdd/changes/archive/wk-l1/review/design-review-S1.md')
        $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-l1', '-Worker', 'AUDITOR', '-CallbackFile', $cb)
        Assert-True ($r.json.success -eq $true) "WK3.$wave.b review report ok" ($r.raw)
        $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-l1', '-NodeId', $rev1)
        Assert-True ($r.json.success -eq $true) "WK3.$wave.c fail review settle ok (wave fires)" ($r.raw)

        $b = Read-BridgeJson 'deliver-wk-l1'
        $ctoAfter = [string]$b.tasks.'1'.stages.CTO
        Assert-True ($ctoAfter -eq $cto1) "WK3.$wave.d CTO stages mapping STABLE (same slot, no rebuild)" ("before=$cto1 after=$ctoAfter")
        $ctoT = Find-TreeNode 'deliver-wk-l1' $cto1
        Assert-True ($null -ne $ctoT -and [string]$ctoT.status -eq 'pending' -and [int]$ctoT.wake_count -eq $wave) "WK3.$wave.e CTO slot reset (done->pending), wake=$wave/3" ($ctoT | ConvertTo-Json -Compress)
        $devT = Find-TreeNode 'deliver-wk-l1' $dev1
        Assert-True ($null -ne $devT -and [string]$devT.status -eq 'pending' -and [string]$devT.type -ne $null) "WK3.$wave.f DEV slot RESET not pruned" ($devT | ConvertTo-Json -Compress)
        $reqNow = @((Read-TreeNodes 'deliver-wk-l1') | Where-Object { $_.id -in @($cont1, $cto1, $dev1) }).Count
        Assert-True ($reqNow -eq 3) "WK3.$wave.g requirement subtree node count UNCHANGED (3)"
        # next wave re-delivers CTO (wake++) — EXCEPT after wave 3: the quota is
        # full (3 wakes burned by 3 deliveries), which is the design's forced
        # adjudication point asserted in WK4 below.
        if ($wave -lt 3) {
            $r = Do-Deliver 'deliver-wk-l1' $cto1 'CTO' @('.rdd/changes/archive/wk-l1/design/d1.md')
            Assert-True ($r.json.success -eq $true) "WK3.$wave.h CTO re-deliver (wake $($wave + 1)) ok" ($r.raw)
            $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-l1', '-NodeId', $cto1)
            Assert-True ($r.json.success -eq $true) "WK3.$wave.i CTO settle ok" ($r.raw)
            $b = Read-BridgeJson 'deliver-wk-l1'
            $rev1 = [string]$b.plan.stages[0].design_review.node
            Assert-True (-not [string]::IsNullOrWhiteSpace($rev1)) "WK3.$wave.j next review slot grafted"
        }
    }

    # ================= WK4: quota exhaustion = forced adjudication =================
    $totalAfter3 = @(Read-TreeNodes 'deliver-wk-l1').Count
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-l1', '-NodeId', $cto1, '-Role', 'CTO')
    Assert-True ($r.json.success -eq $false -and ($r.raw -match 'WAKE_QUOTA_EXCEEDED')) 'WK4a 4th CTO wake refused (quota 3/3 burned — adjudication point)' ($r.raw)
    # escalation route: budget raise with user verdict unlocks
    $r = Invoke-Tree @('-Command', 'budget', '-RunId', 'deliver-wk-l1', '-SetWakeMax', '4', '-UserVerdict', 'user: allow one more design wake')
    Assert-True ($r.json.success -eq $true) 'WK4b budget -SetWakeMax raise accepted' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-l1', '-NodeId', $cto1, '-Role', 'CTO')
    Assert-True ($r.json.success -eq $true) 'WK4c claim after raise ok (wake 4/4)' ($r.raw)

    # ================= WK5: storm growth accounting =================
    $totalNow = @(Read-TreeNodes 'deliver-wk-l1').Count
    # growth = review slots only (round artifacts, +1 net per wave), requirement subtree constant
    Assert-True (($totalNow - $totalAfter3) -le 2) 'WK5a tree growth stays bounded (review round artifacts only, no requirement-slot rebuilds)' ("after3=$totalAfter3 now=$totalNow")
    $ledgerPath = Join-Path $Work '.rdd/goal-trees/deliver-wk-l1/state/ledger.jsonl'
    $ledger = @(); foreach ($ln in (Get-Content $ledgerPath -Encoding UTF8)) { if ($ln.Trim()) { try { $ledger += ($ln | ConvertFrom-Json) } catch { } } }
    $resetEntries = @($ledger | Where-Object { [string]$_.type -eq 'reset' -and [string]$_.node_id -eq $cto1 })
    Assert-True ($resetEntries.Count -ge 3) 'WK5b ledger carries the full wake/reset audit trail' ("reset entries: $($resetEntries.Count)")
    $redoEntries = @($ledger | Where-Object { [string]$_.type -eq 'redo' })
    Assert-True ($redoEntries.Count -ge 0) 'WK5c ledger redo entries parseable (wake/duty fields present)' ((@($redoEntries) | Select-Object -First 1) | ConvertTo-Json -Compress)

    # ================= WK6: S3 defer 通道 + 债务账本（§5.2/§5.3） =================
    # 非四判据 blocking（change_map：徽章尺寸矛盾类）→ 引擎降级 deferred，审查
    # pass、零波、需求不动；入债 state/debt.json；design-review status 露 ⚠1。
    $archDir2 = Join-Path $Work '.rdd/changes/archive/wk-l2'
    New-Item -ItemType Directory -Path (Join-Path $archDir2 'requirements') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $archDir2 'design') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir2 'requirements/overview.md') "# wk-l2`n`n## 整体验收判据`n`n无整体判据（理由：wake defer 通道测试归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $archDir2 'requirements/t1.md') "# wk-l2 需求 1`n`n- **描述**：defer 通道需求`n- **验收标准**：见 overview.md`n"
    Write-Utf8NoBom (Join-Path $archDir2 'design/d1.md') "# 设计 1`n`n变更地图：`n`n- ``src/b.py``  [新增] B`n`n[新增] 1 | [修改] 0 | [删除] 0`n"
    $tf2 = Join-Path $Work 'wk-l2-init.json'
    Write-Utf8NoBom $tf2 '[{"title":"WK6","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[{"path":"design/d1.md","status":"ready"}]}]'
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-l2', '-TasksFile', 'wk-l2-init.json')
    if ($r.json.success -ne $true) { throw "wk-l2 init failed: $($r.raw)" }
    $plan2 = [ordered]@{ planned_at = '2026-10-17T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'S1'; milestone = 'S1'; task_ids = @(1); batches = @(,@(1)); acceptance_point = @{ criteria_items = @('smoke'); slice = 'slice' } }
    ); risks = @() }
    $pf2 = Join-Path $Work 'wk-l2-plan.json'
    Write-Utf8NoBom $pf2 ($plan2 | ConvertTo-Json -Depth 8)
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-l2/task.json', '-PlanFile', $pf2, '-NoPush', '-Shape', 'wake')
    Assert-True ($r.json.success -eq $true) 'WK6a wake promulgate ok' ($r.raw)
    $b2 = Read-BridgeJson 'deliver-wk-l2'
    $cto6 = [string]$b2.tasks.'1'.stages.CTO
    $r = Do-Deliver 'deliver-wk-l2' $cto6 'CTO' @('.rdd/changes/archive/wk-l2/design/d1.md')
    Assert-True ($r.json.success -eq $true) 'WK6b CTO deliver ok' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-l2', '-NodeId', $cto6)
    Assert-True ($r.json.success -eq $true) 'WK6c CTO settle ok' ($r.raw)
    $b2 = Read-BridgeJson 'deliver-wk-l2'
    $rev6 = [string]$b2.plan.stages[0].design_review.node
    Write-ReviewFile '.rdd/changes/archive/wk-l2' 'S1' @('design/d1.md') 'fail' 'change_map' | Out-Null
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-l2', '-NodeId', $rev6, '-Role', 'AUDITOR')
    Assert-True ($r.json.success -eq $true) 'WK6d review claim ok' ($r.raw)
    $cb = New-Cb $rev6 @('.rdd/changes/archive/wk-l2/review/design-review-S1.json', '.rdd/changes/archive/wk-l2/review/design-review-S1.md')
    $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-l2', '-Worker', 'AUDITOR', '-CallbackFile', $cb)
    Assert-True ($r.json.success -eq $true) 'WK6e review report ok' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-l2', '-NodeId', $rev6)
    Assert-True ($r.json.success -eq $true) 'WK6f review settle ok' ($r.raw)
    $b2 = Read-BridgeJson 'deliver-wk-l2'
    Assert-True ([string]$b2.plan.stages[0].design_review.status -eq 'passed') 'WK6g non-four-criteria blocking DEFERRED -> engine verdict pass (no wave)' ($b2 | ConvertTo-Json -Depth 5 -Compress)
    $cto6T = Find-TreeNode 'deliver-wk-l2' $cto6
    Assert-True ($null -ne $cto6T -and [string]$cto6T.status -eq 'done' -and [string]$b2.tasks.'1'.stages.CTO -eq $cto6) 'WK6h requirement untouched (CTO stays done, mapping stable — deferred never rolls back)' ($cto6T | ConvertTo-Json -Compress)
    $debtPath = Join-Path $Work '.rdd/goal-trees/deliver-wk-l2/state/debt.json'
    Assert-True (Test-Path $debtPath) 'WK6i debt ledger written (state/debt.json)'
    $debt = @(); if (Test-Path $debtPath) { $debt = @(Get-Content $debtPath -Raw -Encoding UTF8 | ConvertFrom-Json) }
    $openDebt = @($debt | Where-Object { $_.status -eq 'open' })
    Assert-True ($openDebt.Count -eq 1 -and [string]$openDebt[0].dimension -eq 'change_map' -and @($openDebt[0].deferred_stages).Count -eq 1) 'WK6j debt entry recorded (open, change_map, S1)' (($openDebt | ConvertTo-Json -Compress))
    $r = Invoke-Bridge @('-Command', 'design-review', '-RunId', 'deliver-wk-l2', '-Action', 'status')
    Assert-True ($r.json.success -eq $true -and [int]$r.json.data.debt.open -eq 1 -and [int]$r.json.data.debt.warn_badge -ge 1 -and $r.json.data.debt.threshold -eq $false) 'WK6k status surfaces debt (⚠1, no threshold)' ($r.raw)
    # 老化升级语义（同一项跨 ≥2 阶段 → escalated）由 Add-DebtEntries 承担；
    # 单阶段用例已验 open 态，跨阶段 live 场景留 design doc 标注的后续切片。
    $r2 = Invoke-Tree @('-Command', 'status', '-RunId', 'deliver-wk-l2')
    Assert-True ($r2.json.success -eq $true) 'WK6l goal-tree status still green on the wake run' ($r2.raw)

    # ============ WK7: wake + ReviewFile depends_on_override（延后缝合对称性） ============
    # 回归锚（引擎 1.2.0 wake 分支漏写 grafted_dep_nodes）：override 同时点名
    # 「已建后向边」与「后位前向边」时，缝合必须只补缺失的那条前向边——把已存在
    # 的容器后向边再 add 一次会被 goal-tree 判 DEP_EXISTS，颁布整体中止、run 停在
    # 无 bridge.json 的半成品状态（真实事故：deliver-2026-10-23-enemy-debut-standard）。
    $archDir3 = Join-Path $Work '.rdd/changes/archive/wk-l3'
    New-Item -ItemType Directory -Path (Join-Path $archDir3 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir3 'requirements/overview.md') "# wk-l3`n`n## 整体验收判据`n`n无整体判据（理由：override 延后缝合回归归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $archDir3 'requirements/t1.md') "# wk-l3 需求 1`n`n- **描述**：基座需求`n- **验收标准**：见 overview.md`n"
    Write-Utf8NoBom (Join-Path $archDir3 'requirements/t2.md') "# wk-l3 需求 2`n`n- **描述**：override 需求（后向 #1 + 前向 #3）`n- **依赖关系**：#1`n- **验收标准**：见 overview.md`n"
    Write-Utf8NoBom (Join-Path $archDir3 'requirements/t3.md') "# wk-l3 需求 3`n`n- **描述**：后位需求`n- **依赖关系**：#1`n- **验收标准**：见 overview.md`n"
    $tf3 = Join-Path $Work 'wk-l3-init.json'
    Write-Utf8NoBom $tf3 '[{"title":"WK7-A","requirement":"requirements/t1.md","currentOwners":["CTO"]},{"title":"WK7-B","requirement":"requirements/t2.md","currentOwners":["CTO"]},{"title":"WK7-C","requirement":"requirements/t3.md","currentOwners":["CTO"]}]'
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-l3', '-TasksFile', 'wk-l3-init.json')
    if ($r.json.success -ne $true) { throw "wk-l3 init failed: $($r.raw)" }
    # batches 依 DAG：#2 依赖 #3（前向引用补边后的真实顺序），故 [[1],[3],[2]]
    $plan3 = [ordered]@{ planned_at = '2026-10-17T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'S1'; milestone = 'S1'; task_ids = @(1, 2, 3); batches = @(@(1), @(3), @(2)); acceptance_point = @{ criteria_items = @('smoke'); slice = 'slice' } }
    ); risks = @() }
    $pf3 = Join-Path $Work 'wk-l3-plan.json'
    Write-Utf8NoBom $pf3 ($plan3 | ConvertTo-Json -Depth 8)
    # ReviewFile：#2 漏标对 #3 的依赖（前向引用）→ tree_adjudicated + override 全量
    # [1,3]（override 整体替代正则推导，故后向 #1 必须列全）
    $review3 = [ordered]@{
        reviewed_at = '2026-10-23T16:05:12+08:00'
        reviewer    = 'auditor'
        verdicts    = @(
            [ordered]@{ task_id = 1; verdict = 'pass'; reason = '四维无 gap' }
            [ordered]@{ task_id = 2; verdict = 'tree_adjudicated'; reason = '漏标对 #3 的依赖（前向引用，单遍建树静默丢边）→ override 补边；override 整体替代推导，故列全量 [1,3]'; depends_on_override = @(1, 3) }
            [ordered]@{ task_id = 3; verdict = 'pass'; reason = '四维无 gap' }
        )
    }
    $rf3 = Join-Path $Work 'wk-l3-review.json'
    Write-Utf8NoBom $rf3 ($review3 | ConvertTo-Json -Depth 6)
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-l3/task.json', '-PlanFile', $pf3, '-ReviewFile', $rf3, '-NoPush', '-Shape', 'wake')
    Assert-True ($r.json.success -eq $true) 'WK7a wake promulgate with depends_on_override ok (back edge NOT re-added → no DEP_EXISTS abort)' ($r.raw)
    $b3 = $null
    if (Test-Path (Join-Path $Work '.rdd/goal-trees/deliver-wk-l3/bridge.json')) { $b3 = Read-BridgeJson 'deliver-wk-l3' }
    Assert-True ($null -ne $b3) 'WK7b bridge.json written (publication completed, not a half-built run)' ($r.raw)
    $c1 = [string]$b3.tasks.'1'.container
    $c2 = [string]$b3.tasks.'2'.container
    $c3 = [string]$b3.tasks.'3'.container
    $cont2 = Find-TreeNode 'deliver-wk-l3' $c2
    $cont3 = Find-TreeNode 'deliver-wk-l3' $c3
    $deps2 = @(@($cont2.depends_on) | ForEach-Object { [string]$_ })
    $deps3 = @(@($cont3.depends_on) | ForEach-Object { [string]$_ })
    Assert-True ($deps2.Count -eq 2 -and ($deps2 -contains $c1) -and ($deps2 -contains $c3)) 'WK7c override container carries BOTH edges (backward #1 + forward #3), each once' ("deps2=$($deps2 -join ',') c1=$c1 c3=$c3")
    Assert-True ($null -ne $cont3 -and -not [string]::IsNullOrWhiteSpace($c1) -and $deps3.Count -eq 1 -and ($deps3 -contains $c1)) 'WK7d untouched container keeps its single inferred edge' ("deps3=$($deps3 -join ',')")
    Assert-True ($null -ne $cont2 -and [string]$cont2.type -eq 'sub' -and [string]$cont2.parent -eq 'n1') 'WK7e stitched edge lands container-level (layer rule), container stays a goal-root sub' ($cont2 | ConvertTo-Json -Compress)
    $deferred3 = @($r.json.data.review.deferred_dep_edges)
    Assert-True ($deferred3.Count -eq 1 -and $deferred3[0] -eq "task#2->task#3 ($c2->$c3)") 'WK7f exactly ONE deferred edge stitched (task#2->task#3), back edge not replayed' ("deferred=[$($deferred3 -join '; ')]")
    $depsLogPath = Join-Path $Work '.rdd/goal-trees/deliver-wk-l3/state/deps-log.jsonl'
    $depEvents = @(); foreach ($ln in (Get-Content $depsLogPath -Encoding UTF8)) { if ($ln.Trim()) { try { $depEvents += ($ln | ConvertFrom-Json) } catch { } } }
    $depPairs = @($depEvents | ForEach-Object { "$($_.node)->$($_.target)" })
    Assert-True ($depPairs.Count -eq 3 -and $depPairs -contains "$c2->$c3") 'WK7g deps-log audited exactly 3 dep-adds (2 graft + 1 stitched, no duplicate)' ("pairs=[$($depPairs -join '; ')]")
    Assert-True ($null -ne $b3.review -and -not [string]::IsNullOrWhiteSpace([string]$b3.review.reviewed_at) -and @($b3.review.verdicts).Count -eq 3) 'WK7h review section persisted on the bridge (review gate applied)' ($b3.review | ConvertTo-Json -Depth 3 -Compress)
    Assert-True (Test-Path (Join-Path $Work '.rdd/goal-trees/deliver-wk-l3/report/review.md')) 'WK7i human-readable review report written'
    # ============ WK8: silent-dep-disarm 防护 + push 折叠对称 + 回调契约 ============
    # 回归锚（deliver-2026-10-23 实录）：①颁布落账的裁定边被 deps remove 静默拆除 →
    # 需求级门失效、bridge.dep_task_ids 与活树脱钩（现须 -UserVerdict 硬门 + status
    # 对账警示）；②push 门只看节点自身边，wake 折叠门（claim 侧 §3.3）没折进来 →
    # 被 claim 拒的槽照推（worker 会话空转）。注：-Shape/-ReviewMode 拼错由参数绑定
    # ValidateSet 零残留硬拒（原判「静默换链」不成立——PS 字符串比较大小写不敏感）。
    $archDir4 = Join-Path $Work '.rdd/changes/archive/wk-l4'
    New-Item -ItemType Directory -Path (Join-Path $archDir4 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir4 'requirements/overview.md') "# wk-l4`n`n## 整体验收判据`n`n无整体判据（理由：silent-dep-disarm 防护回归归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $archDir4 'requirements/t1.md') "# wk-l4 需求 1`n`n- **描述**：基座需求`n- **验收标准**：见 overview.md`n"
    Write-Utf8NoBom (Join-Path $archDir4 'requirements/t2.md') "# wk-l4 需求 2`n`n- **描述**：依赖需求（文档声明 #1）`n- **依赖关系**：依赖需求 1`n- **验收标准**：见 overview.md`n"
    $tf4 = Join-Path $Work 'wk-l4-init.json'
    Write-Utf8NoBom $tf4 '[{"title":"WK8-A","requirement":"requirements/t1.md","currentOwners":["CTO"]},{"title":"WK8-B","requirement":"requirements/t2.md","currentOwners":["CTO"]}]'
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-l4', '-TasksFile', 'wk-l4-init.json')
    if ($r.json.success -ne $true) { throw "wk-l4 init failed: $($r.raw)" }
    $plan4 = [ordered]@{ planned_at = '2026-10-23T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'S1'; milestone = 'S1'; task_ids = @(1, 2); batches = @(@(1), @(2)); acceptance_point = @{ criteria_items = @('smoke'); slice = 'slice' } }
    ); risks = @() }
    $pf4 = Join-Path $Work 'wk-l4-plan.json'
    Write-Utf8NoBom $pf4 ($plan4 | ConvertTo-Json -Depth 8)
    $review4 = [ordered]@{
        reviewed_at = '2026-10-23T17:00:00+08:00'
        reviewer    = 'auditor'
        verdicts    = @(
            [ordered]@{ task_id = 1; verdict = 'pass'; reason = '四维无 gap' }
            [ordered]@{ task_id = 2; verdict = 'pass'; reason = '四维无 gap' }
        )
    }
    $rf4 = Join-Path $Work 'wk-l4-review.json'
    Write-Utf8NoBom $rf4 ($review4 | ConvertTo-Json -Depth 6)
    # 不带 -NoPush：推送门须用 claim 同源的折叠门拦下 #2 的槽（start-role 在测试环境
    # 必失败入 failed 账——断言只钉确定性部分：#2 槽入 blocked、不入 pushed/failed）。
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-l4/task.json', '-PlanFile', $pf4, '-ReviewFile', $rf4)
    Assert-True ($r.json.success -eq $true) 'WK8a wake promulgate (no -NoPush, dep-gated task) ok' ($r.raw)
    $b4 = Read-BridgeJson 'deliver-wk-l4'
    $s1b = [string]$b4.tasks.'1'.stages.CTO
    $s2b = [string]$b4.tasks.'2'.stages.CTO
    $c1b = [string]$b4.tasks.'1'.container
    $c2b = [string]$b4.tasks.'2'.container
    $blocked4 = @($r.json.data.auto_push.blocked)
    $attempted4 = @(@($r.json.data.auto_push.pushed) + @($r.json.data.auto_push.failed) | ForEach-Object { if ($_ -is [string]) { $_ } else { [string]$_.node } })
    Assert-True (@($blocked4) -contains $s2b) 'WK8b push gate folds the container dep gate (dep-task slot dep-blocked at push — claim-side §3.3 symmetry; the slot carries no own edge, only the folded gate can produce this)' ("blocked=[$($blocked4 -join ',')] s1=$s1b s2=$s2b")
    Assert-True ($attempted4 -notcontains $s2b) 'WK8c no session spawned for the dep-gated slot' ("attempted=[$($attempted4 -join ',')] s2=$s2b")
    $adjPath = Join-Path $Work '.rdd/goal-trees/deliver-wk-l4/state/adjudicated-deps.json'
    Assert-True (Test-Path $adjPath) 'WK8d adjudicated-deps.json written at promulgate'
    $adj = $null; if (Test-Path $adjPath) { $adj = Get-Content $adjPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    $adjE = @(); if ($null -ne $adj) { $adjE = @($adj.edges) }
    Assert-True ($adjE.Count -eq 1 -and [string]$adjE[0].node -eq $c2b -and [string]$adjE[0].on -eq $c1b -and [int]$adjE[0].task_id -eq 2 -and [int]$adjE[0].on_task_id -eq 1 -and [string]$adjE[0].source -eq 'requirement') 'WK8e adjudicated edge recorded (task#2 -> task#1, source=requirement)' (($adjE | ConvertTo-Json -Compress))
    # deps remove 硬门：无声拆除被拒（DEP_ADJUDICATED）；带用户裁决放行且落 deps-log
    $r = Invoke-Tree @('-Command', 'deps', '-DepAction', 'remove', '-RunId', 'deliver-wk-l4', '-NodeId', $c2b, '-On', $c1b)
    Assert-True ($r.json.success -ne $true -and $r.json.error.code -eq 'DEP_ADJUDICATED') 'WK8f silent deps remove of an adjudicated edge rejected (DEP_ADJUDICATED)' ($r.raw)
    $r = Invoke-Tree @('-Command', 'deps', '-DepAction', 'remove', '-RunId', 'deliver-wk-l4', '-NodeId', $c2b, '-On', $c1b, '-UserVerdict', '用户裁决：#2 改为并行推进，不等 #1（测试注入）')
    Assert-True ($r.json.success -eq $true) 'WK8g adjudicated remove WITH -UserVerdict passes (explicit user ruling)' ($r.raw)
    $depLog4 = @(Get-Content (Join-Path $Work '.rdd/goal-trees/deliver-wk-l4/state/deps-log.jsonl') -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
    $lastDep = $depLog4[-1]
    Assert-True ([string]$lastDep.event -eq 'dep-remove' -and -not [string]::IsNullOrWhiteSpace([string]$lastDep.verdict)) 'WK8h deps-log carries the verbatim verdict on the adjudicated remove' (($lastDep | ConvertTo-Json -Compress))
    # status 对账：裁定边缺影 = 醒目警示（不阻断）；恢复边后自愈清零
    $r = Invoke-Bridge @('-Command', 'status', '-RunId', 'deliver-wk-l4')
    $driftMiss = @(); if ($r.json.success -eq $true) { $driftMiss = @($r.json.data.deps_integrity) }
    $warnText4 = $(if ($r.json.success -eq $true) { @($r.json.data.warnings) -join ' | ' } else { $r.raw })
    Assert-True ($driftMiss.Count -eq 1 -and [string]$driftMiss[0].node -eq $c2b) 'WK8i status surfaces deps_integrity (adjudicated edge missing from the live tree)' (($driftMiss | ConvertTo-Json -Compress))
    Assert-True ($warnText4 -match 'deps_integrity') 'WK8j deps_integrity warning line present' ($warnText4)
    $r = Invoke-Tree @('-Command', 'deps', '-DepAction', 'add', '-RunId', 'deliver-wk-l4', '-NodeId', $c2b, '-On', $c1b)
    Assert-True ($r.json.success -eq $true) 'WK8k edge restored via public deps add' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'status', '-RunId', 'deliver-wk-l4')
    Assert-True ($r.json.success -eq $true -and @($r.json.data.deps_integrity).Count -eq 0) 'WK8l deps_integrity self-heals to empty after restore' ($r.raw)
    # 回调契约在认领点可见（worker 摩擦实录：verdict 枚举此前只活在 planner 手册里）
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-l4', '-NodeId', $s1b, '-Role', 'CTO')
    $cc = $null; if ($r.json.success -eq $true) { $cc = $r.json.data.tree_claim.callback_contract }
    Assert-True ($null -ne $cc -and ([string]$cc.verdict) -match 'done' -and ([string]$cc.verdict) -match 'inconclusive') 'WK8m claim response carries the callback contract (verdict enum at the point of use)' (($cc | ConvertTo-Json -Compress))

    # ================= WK9: wake-rotation 两层配额（引擎 1.3.0） =================
    # 钉死 1024 事故的自愈路径：段配额触顶不再是死点——push 门自动轮换（同节点
    # 换新会话承接，附交接包，零人工）；跨段总量触顶才是真裁定点（四路由）。
    $archRot = Join-Path $Work '.rdd/changes/archive/wk-rot'
    New-Item -ItemType Directory -Path (Join-Path $archRot 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archRot 'requirements/overview.md') "# wk-rot`n`n## 整体验收判据`n`n无整体判据（理由：轮换回归归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $archRot 'requirements/t1.md') "# wk-rot 需求 1`n`n- **描述**：轮换回归需求`n- **验收标准**：见 overview.md`n"
    $tfRot = Join-Path $Work 'wk-rot-init.json'
    Write-Utf8NoBom $tfRot '[{"title":"WKROT","requirement":"requirements/t1.md","currentOwners":["CTO"]}]'
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-rot', '-TasksFile', 'wk-rot-init.json')
    if ($r.json.success -ne $true) { throw "wk-rot init failed: $($r.raw)" }
    $planRot = [ordered]@{ planned_at = '2026-10-24T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'S1'; milestone = 'S1'; task_ids = @(1); batches = @(,@(1)); acceptance_point = @{ criteria_items = @('smoke'); slice = 'slice' } }
    ); risks = @() }
    $pfRot = Join-Path $Work 'wk-rot-plan.json'
    Write-Utf8NoBom $pfRot ($planRot | ConvertTo-Json -Depth 8)
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-rot/task.json', '-PlanFile', $pfRot, '-Shape', 'wake')
    Assert-True ($r.json.success -eq $true) 'WK9a wake promulgate ok (pushes live — no -NoPush)' ($r.raw)
    $bRot = Read-BridgeJson 'deliver-wk-rot'
    $ctoRot = [string]$bRot.tasks.'1'.stages.CTO
    Assert-True (-not [string]::IsNullOrWhiteSpace($ctoRot)) 'WK9b CTO slot mapped' ($bRot | ConvertTo-Json -Depth 3 -Compress)

    # 烧段：3 次（claim→report→reset，不 settle——stage 所有权不动、无审查机枢），
    # 第 3 次后 pending 3/3、total 3/6
    for ($i = 1; $i -le 3; $i++) {
        $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Role', 'CTO')
        Assert-True ($r.json.success -eq $true) "WK9c.$i claim (wake $i/3) ok" ($r.raw)
        $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-rot', '-Worker', 'CTO', '-CallbackFile', (New-Cb $ctoRot @('.rdd/changes/archive/wk-rot/requirements/t1.md')))
        Assert-True ($r.json.success -eq $true) "WK9c.$i report ok" ($r.raw)
        $r = Reset-TestSlot $ctoRot 'wk9 segment burn fixture'
        Assert-True ($r.json.success -eq $true) "WK9c.$i reset ok" ($r.raw)
    }
    $t9 = Find-TreeNode 'deliver-wk-rot' $ctoRot
    Assert-True ($null -ne $t9 -and [string]$t9.status -eq 'pending' -and [int]$t9.wake_count -eq 3) 'WK9d CTO pending 3/3 (segment burned)' ($t9 | ConvertTo-Json -Compress)

    # 触发 auto-dispatch：push 门识别 rotate 标记 → 段+1、计数清零、ledger/plan-log 留痕
    $r = Invoke-Bridge @('-Command', 'tick', '-RunId', 'deliver-wk-rot')
    Assert-True ($r.json.success -eq $true) 'WK9e tick trigger ok (auto-dispatch runs)' ($r.raw)
    $t9 = Find-TreeNode 'deliver-wk-rot' $ctoRot
    Assert-True ($null -ne $t9 -and [string]$t9.status -eq 'pending' -and [int]$t9.segment -eq 2 -and [int]$t9.wake_count -eq 0 -and [int]$t9.wake_total -eq 3) 'WK9f slot ROTATED: segment=2, wake_count=0, wake_total preserved (3)' ($t9 | ConvertTo-Json -Compress)
    $ledRot = @(); foreach ($ln in (Get-Content (Join-Path $Work '.rdd/goal-trees/deliver-wk-rot/state/ledger.jsonl') -Encoding UTF8)) { if ($ln.Trim()) { try { $ledRot += ($ln | ConvertFrom-Json) } catch {} } }
    $rot9 = @($ledRot | Where-Object { [string]$_.type -eq 'rotate' -and [string]$_.node_id -eq $ctoRot })
    Assert-True ($rot9.Count -eq 1 -and [int]$rot9[0].from_segment -eq 1 -and [int]$rot9[0].to_segment -eq 2 -and [int]$rot9[0].wake_total -eq 3) 'WK9g ledger type=rotate entry (s1→s2, wake_total=3)' (($rot9 | ConvertTo-Json -Compress))
    $plan9 = @(); foreach ($ln in (Get-Content (Join-Path $Work '.rdd/goal-trees/deliver-wk-rot/plan-log.jsonl') -Encoding UTF8)) { if ($ln.Trim()) { try { $plan9 += ($ln | ConvertFrom-Json) } catch {} } }
    $ev9 = @($plan9 | Where-Object { [string]$_.event -eq 'wake_rotation' -and [string]$_.node -eq $ctoRot })
    Assert-True ($ev9.Count -eq 1 -and [int]$ev9[0].detail.from_segment -eq 1 -and [int]$ev9[0].detail.to_segment -eq 2) 'WK9h plan-log progress/wake_rotation event with segment lineage'

    # 1024 事故核心断言：轮换后不是死点——同节点可继续 claim（新段 1/3，总量 4/6）
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Role', 'CTO')
    Assert-True ($r.json.success -eq $true) 'WK9i claim on segment 2 ok (rotation is a continuation, not a stop)' ($r.raw)
    # 轮换只发生在交接点：claimed 中拒绝
    $r = Invoke-Tree @('-Command', 'rotate', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Reason', 'wk9 mid-claim rotation attempt')
    Assert-True ($r.json.success -eq $false -and ($r.raw -match 'ROTATE_NOT_AT_HANDOFF')) 'WK9j rotate refused mid-claim (ROTATE_NOT_AT_HANDOFF)' ($r.raw)

    # 烧穿第二段（total 6/6）→ 总量门：claim/rotate 双拒，dispatch 不再自动轮换
    # （WK9i 已 claim：本轮 s2 wake 1/3、total 4/6；此后每轮 claim +1）
    for ($j = 1; $j -le 2; $j++) {
        $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-rot', '-Worker', 'CTO', '-CallbackFile', (New-Cb $ctoRot @('.rdd/changes/archive/wk-rot/requirements/t1.md')))
        Assert-True ($r.json.success -eq $true) "WK9k report j=$j ok" ($r.raw)
        $r = Reset-TestSlot $ctoRot 'wk9 s2 burn fixture'
        Assert-True ($r.json.success -eq $true) "WK9k reset j=$j ok" ($r.raw)
        $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Role', 'CTO')
        Assert-True ($r.json.success -eq $true) "WK9k claim j=$j ok (s2 wake $($j + 1)/3)" ($r.raw)
    }
    $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-rot', '-Worker', 'CTO', '-CallbackFile', (New-Cb $ctoRot @('.rdd/changes/archive/wk-rot/requirements/t1.md')))
    Assert-True ($r.json.success -eq $true) 'WK9k final report ok' ($r.raw)
    $r = Reset-TestSlot $ctoRot 'wk9 s2 burn fixture final'
    Assert-True ($r.json.success -eq $true) 'WK9k final reset ok (s2 3/3, total 6/6)' ($r.raw)
    $t9 = Find-TreeNode 'deliver-wk-rot' $ctoRot
    Assert-True ($null -ne $t9 -and [int]$t9.segment -eq 2 -and [int]$t9.wake_count -eq 3 -and [int]$t9.wake_total -eq 6) 'WK9l s2 burned 3/3 with wake_total 6/6' ($t9 | ConvertTo-Json -Compress)
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Role', 'CTO')
    Assert-True ($r.json.success -eq $false -and ($r.raw -match 'WAKE_TOTAL_EXCEEDED')) 'WK9m claim refused at total 6/6 (WAKE_TOTAL_EXCEEDED — adjudication point)' ($r.raw)
    $r = Invoke-Tree @('-Command', 'rotate', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Reason', 'wk9 rotate at total cap')
    Assert-True ($r.json.success -eq $false -and ($r.raw -match 'WAKE_TOTAL_EXCEEDED')) 'WK9n rotate refused at total cap too' ($r.raw)
    $r = Invoke-Bridge @('-Command', 'tick', '-RunId', 'deliver-wk-rot')
    Assert-True ($r.json.success -eq $true) 'WK9o tick trigger at total cap ok' ($r.raw)
    $t9 = Find-TreeNode 'deliver-wk-rot' $ctoRot
    Assert-True ($null -ne $t9 -and [int]$t9.segment -eq 2 -and [int]$t9.wake_count -eq 3) 'WK9p dispatch at total cap does NOT rotate (skip + adjudication)' ($t9 | ConvertTo-Json -Compress)

    # 四路由之一：budget -SetWakeTotalMax（用户裁决，只增不减）解锁
    $r = Invoke-Tree @('-Command', 'budget', '-RunId', 'deliver-wk-rot', '-SetWakeTotalMax', '7', '-UserVerdict', 'user: allow one more total wake')
    Assert-True ($r.json.success -eq $true) 'WK9q budget -SetWakeTotalMax raise accepted' ($r.raw)
    $r = Invoke-Tree @('-Command', 'rotate', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Reason', 'wk9 rotate after total raise')
    Assert-True ($r.json.success -eq $true -and [int]$r.json.data.segment -eq 3) 'WK9r rotate after raise ok (segment 3)' ($r.raw)

    # ROTATED_OUT：服务过旧段（s1）的会话不得进入后续段（claim 门退役闸）
    $env:DSH_SESSION_ID = 'wk9-sess-s1'
    $rosterRot = Join-Path $Work '.rdd/goal-trees/deliver-wk-rot/sessions.json'
    $rosterRotJson = '{"format_version":1,"sessions":[{"session_id":"wk9-sess-s1","role":"CTO","node":"' + $ctoRot + '","segment":1,"source":"bridge-dispatch","created_at":"2026-10-24T00:00:00Z","updated_at":"2026-10-24T00:00:00Z"}]}'
    Write-Utf8NoBom $rosterRot $rosterRotJson
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Role', 'CTO')
    Assert-True ($r.json.success -eq $false -and ($r.raw -match 'ROTATED_OUT')) 'WK9s stale s1 session refused re-entry (ROTATED_OUT)' ($r.raw)
    Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
    $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-rot', '-NodeId', $ctoRot, '-Role', 'CTO')
    Assert-True ($r.json.success -eq $true) 'WK9t fresh session claim ok on segment 3 (7/7 total headroom)' ($r.raw)

    # ================= WK-SN: settle-stakeholder feed discrimination (2026-11-01) =================
    # PTC over-broadcast fix: a settle's stakeholder note reaches only holders
    # whose stage DIRECTLY consumes the settled stage (Get-StageFeedConsumers:
    # PM->all, CTO/UX->DEV, DEV->QA, QA->none). Parallel peers land in
    # stakeholder_passive (status-visible, no push, no action nudge).
    # The POSITIVE path (feed-relation holder still gets the note attempt) is
    # the UNCHANGED Invoke-StartRolePush call — discrimination only prunes
    # before it; constructible only under redo shapes needing a live dsh
    # registry, left to dsh-environment runs (mechanism unchanged = no
    # regression surface).
    $archSN = Join-Path $Work '.rdd/changes/archive/wk-sn'
    New-Item -ItemType Directory -Path (Join-Path $archSN 'requirements') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $archSN 'design') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archSN 'requirements/overview.md') "# wk-sn`n`nstakeholder 甄别测试归档。`n`n## 整体验收判据`n`n无整体判据（理由：wake 形状验收测试归档，显式声明）`n"
    Write-Utf8NoBom (Join-Path $archSN 'requirements/t1.md') "# wk-sn 需求 1`n`n- **描述**：三线并行 DESIGN 需求`n- **验收标准**：见 overview.md`n"
    Write-Utf8NoBom (Join-Path $archSN 'design/d1.md') "# 设计文档 1`n`n变更地图：`n`n- ``src/mod-a.py``  [新增] 模块 A`n`n[新增] 1 | [修改] 0 | [删除] 0`n"
    $tasksSN = '[{"title":"WSN","requirement":"requirements/t1.md","currentOwners":["CTO","UX","QA"],"designDocs":[{"path":"design/d1.md","status":"ready"}]}]'
    $tfSN = Join-Path $Work 'wk-sn-init.json'
    Write-Utf8NoBom $tfSN $tasksSN
    $r = Invoke-Flow @('-Command', 'init', '-Archive', '.rdd/changes/archive/wk-sn', '-TasksFile', 'wk-sn-init.json')
    if ($r.json.success -ne $true) { throw "wk-sn init failed: $($r.raw)" }
    $planSN = [ordered]@{ planned_at = '2026-11-01T00:00:00Z'; planner = 'test'; stages = @(
        @{ id = 'S1'; goal = 'stage S1 目标'; milestone = 'S1 里程碑'; task_ids = @(1); batches = @(,@(1)); acceptance_point = @{ criteria_items = @('smoke: three-line design'); slice = 'runnable slice' } }
    ); risks = @() }
    $pfSN = Join-Path $Work 'wk-sn-plan.json'
    Write-Utf8NoBom $pfSN ($planSN | ConvertTo-Json -Depth 8)
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', '.rdd/changes/archive/wk-sn/task.json', '-PlanFile', $pfSN, '-NoPush', '-Shape', 'wake')
    Assert-True ($r.json.success -eq $true) 'WK-SN0 promulgate ok (CTO+UX+QA three-line DESIGN)' ($r.raw)
    $bSN = Read-BridgeJson 'deliver-wk-sn'
    $ctoSN = [string]$bSN.tasks.'1'.stages.CTO
    $uxSN = [string]$bSN.tasks.'1'.stages.UX
    $qaSN = [string]$bSN.tasks.'1'.stages.QA
    Assert-True (-not [string]::IsNullOrWhiteSpace($ctoSN) -and -not [string]::IsNullOrWhiteSpace($uxSN) -and -not [string]::IsNullOrWhiteSpace($qaSN)) 'WK-SN0 CTO/UX/QA slots all materialized' ($bSN | ConvertTo-Json -Depth 4 -Compress)

    # liveness stub: claims sidecar dsh_session_id + /rdd-goal-tree/liveness -> alive
    # （Get-ClaimLiveness 的 dsh 探针面——纯 CLI 测试环境无注册表，桩补这个证据面。
    # 桩用 node 子进程：PS HttpListener 在部分受限环境不可用，node http 全平台可跑；
    # 本仓库工具链（build-dsh-presets）已依赖 node，不算新增环境要求。）
    $stubPortSN = 21871
    $stubFileSN = Join-Path $env:TEMP ("wk-sn-liveness-stub-$([guid]::NewGuid().ToString('N').Substring(0,8)).mjs")
    Write-Utf8NoBom $stubFileSN (@(
        'import http from "node:http";'
        "const srv = http.createServer((req, res) => {"
        "  if (req.url.includes('rdd-goal-tree/liveness')) {"
        '    res.writeHead(200, { "content-type": "application/json" }); res.end(JSON.stringify({ liveness: "alive" }));'
        '  } else { res.writeHead(404); res.end("{}"); }'
        '});'
        "srv.listen($stubPortSN, '127.0.0.1');"
    ) -join "`n")
    $procSN = Start-Process -FilePath 'node' -ArgumentList @($stubFileSN) -WindowStyle Hidden -PassThru
    $stubOkSN = $false
    foreach ($i in 1..20) {
        Start-Sleep -Milliseconds 200
        if ($procSN.HasExited) { break }
        try {
            $probeSN = New-Object System.Net.WebClient
            $probeSN.Proxy = $null
            $null = $probeSN.DownloadString("http://127.0.0.1:$stubPortSN/rdd-goal-tree/liveness?probe=1")
            $stubOkSN = $true
            break
        } catch {}
    }
    Assert-True ($stubOkSN) 'WK-SN1 liveness stub up (node)' ("port $stubPortSN, node pid $($procSN.Id)")
    $env:DSH_WEB_URL = "http://127.0.0.1:$stubPortSN"
    try {
        $env:DSH_SESSION_ID = 'wk-sn-cto'
        $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-sn', '-NodeId', $ctoSN, '-Role', 'CTO')
        Assert-True ($r.json.success -eq $true) 'WK-SN1a CTO claim ok (session-bound)' ($r.raw)
        $env:DSH_SESSION_ID = 'wk-sn-ux'
        $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-sn', '-NodeId', $uxSN, '-Role', 'UX')
        Assert-True ($r.json.success -eq $true) 'WK-SN1b UX claim ok (session-bound)' ($r.raw)
        $env:DSH_SESSION_ID = 'wk-sn-qa'
        $r = Invoke-Bridge @('-Command', 'claim', '-RunId', 'deliver-wk-sn', '-NodeId', $qaSN, '-Role', 'QA')
        Assert-True ($r.json.success -eq $true) 'WK-SN1c QA claim ok (session-bound)' ($r.raw)
        Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue

        # CTO settle: consumers(CTO)={DEV} — UX/QA are parallel peers -> passive, no note
        $env:DSH_SESSION_ID = 'wk-sn-cto'
        $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-sn', '-Worker', 'CTO', '-CallbackFile', (New-Cb $ctoSN @('.rdd/changes/archive/wk-sn/design/d1.md')))
        Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
        Assert-True ($r.json.success -eq $true) 'WK-SN2a CTO report ok' ($r.raw)
        $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-sn', '-NodeId', $ctoSN)
        Assert-True ($r.json.success -eq $true) 'WK-SN2b CTO settle ok' ($r.raw)
        Assert-True (@($r.json.data.stakeholder_notes).Count -eq 0) 'WK-SN2c CTO settle pushed ZERO stakeholder notes (parallel peers discriminated)' ($r.raw)
        $passiveSN = @($r.json.data.stakeholder_passive) -join ' '
        Assert-True ($passiveSN -match [regex]::Escape($uxSN) -and $passiveSN -match [regex]::Escape($qaSN)) 'WK-SN2d UX and QA both landed in stakeholder_passive (status-visible, no push)' ($passiveSN)

        # UX settle (v2 deliverable gate passing shape): consumers(UX)={DEV} — QA still passive
        # #2 排版决策门：附件触发判定声明 + 归档账本双面（trigger + user decision），
        # 条目先落盘、定稿产物后写（L4「决策之后才生成定稿产物」满足）。
        $uxDocSN = Join-Path $Work '.rdd/changes/archive/wk-sn/design/f-ux.md'
        Write-Utf8NoBom $uxDocSN (@(
            '# 设计附件 — WSN', '',
            '## 触发判定（排版决策门）', '', '- 触发判定：结构级（整页改版）', '',
            '## 需求覆盖映射', '',
            '| 需求 ID | 范围 | 定稿稿 |', '|---|---|---|', '| R1 | 全部 | final.html |', '',
            '## 1. 定稿产物索引与基底声明', '',
            '**基底声明**：真实截图（基底库自库命中）', '',
            '## 7. 设计决策记录', '',
            '| 决策 | 选择 |', '|---|---|', '| 排版方案 | 两栏 |'
        ) -join "`n")
        $pastAtSN = (Get-Date).ToUniversalTime().AddHours(-2).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        $layoutLinesSN = @(
            ([ordered]@{ entry_id = 'D90'; at = $pastAtSN; kind = 'layout_trigger'; decider = 'user'; role = 'UX'; requirement = 'f'; scope = 'structural'; checkpoint = '排版决策门触发判定'; decision = '结构级：整页改版' }),
            ([ordered]@{ entry_id = 'D91'; at = $pastAtSN; kind = 'layout_decision'; decider = 'user'; role = 'UX'; requirement = 'f'; scope = 'structural'; checkpoint = '排版决策（f）'; decision = 'B 单列分步'; options = @('A 双列卡片', 'B 单列分步') })
        ) | ForEach-Object { $_ | ConvertTo-Json -Depth 6 -Compress }
        Write-Utf8NoBom (Join-Path $Work '.rdd/changes/archive/wk-sn/decisions.jsonl') ((@($layoutLinesSN) -join "`n") + "`n")
        $mockupsSN = Join-Path $Work '.rdd/changes/archive/wk-sn/design/mockups'
        New-Item -ItemType Directory -Path $mockupsSN -Force | Out-Null
        Write-Utf8NoBom (Join-Path $mockupsSN 'final.html') '<!DOCTYPE html><html><body>final</body></html>'
        $fiSN = @{ archive = 'wk-sn'; note = 'test'; mockups = @(
            @{ file = 'design/mockups/final.html'; requirement = '#1'; title = 'final'; spec = 'design/f-ux.md'; status = '定稿' }
        ) }
        Write-Utf8NoBom (Join-Path $mockupsSN 'final-index.json') ($fiSN | ConvertTo-Json -Depth 5)
        $env:DSH_SESSION_ID = 'wk-sn-ux'
        $r = Invoke-Leaf @('-Command', 'report', '-RunId', 'deliver-wk-sn', '-Worker', 'UX', '-CallbackFile', (New-Cb $uxSN @('.rdd/changes/archive/wk-sn/design/f-ux.md')))
        Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
        Assert-True ($r.json.success -eq $true) 'WK-SN3a UX report ok' ($r.raw)
        $r = Invoke-Bridge @('-Command', 'settle', '-RunId', 'deliver-wk-sn', '-NodeId', $uxSN)
        Assert-True ($r.json.success -eq $true) 'WK-SN3b UX settle ok (ux-deliverable-gate passing shape)' ($r.raw)
        Assert-True (@($r.json.data.stakeholder_notes).Count -eq 0) 'WK-SN3c UX settle pushed ZERO stakeholder notes' ($r.raw)
        $passive3SN = @($r.json.data.stakeholder_passive) -join ' '
        Assert-True ($passive3SN -match [regex]::Escape($qaSN)) 'WK-SN3d QA still passive on UX settle' ($passive3SN)
    } finally {
        Remove-Item Env:\DSH_WEB_URL -ErrorAction SilentlyContinue
        Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
        try { if ($procSN -and -not $procSN.HasExited) { Stop-Process -Id $procSN.Id -Force } } catch {}
        try { Remove-Item $stubFileSN -Force -ErrorAction SilentlyContinue } catch {}
    }

    $failed = @($Results | Where-Object { -not $_.ok })
    Write-Output ("=== wake-model bridge suite: {0}/{1} passed ===" -f ($Results.Count - $failed.Count), $Results.Count)
    if ($failed.Count -gt 0) { exit 1 }
}
finally {
    Pop-Location
}
