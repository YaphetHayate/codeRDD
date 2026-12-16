# start-role roster preview (直交登记闭环 #2 · 机读面 roster) tests
#
# 覆盖验收 1（机器可读结果行）+ 设计 R11 的**派发前可判定面**（DryRun 预告）：
#   P1 形态不命中（TaskId 模式，无 -Handoff/-SessionLabel） → roster.reason=not-applicable
#   P2 无任何活跃 run 绑定本会话                         → no-active-run
#   P3 恰一个活跃桥接 run（真 promulgate）               → dry-run + roster.target.run_id
#   P4 两个活跃桥接 run 同绑本会话（歧义，不猜）          → ambiguous + 两个 candidates
#   P5 仅活跃**非桥接** run（无 bridge.json）            → not-applicable
#   P6 仅 concluded run 绑定本会话（活跃过滤先于判信号）  → no-active-run
# 全部为 **DryRun**（零 POST / 零花名册写入），不需要 stub 端点；真实登记与守卫
# 面由 test-direct-handoff-registration.ps1（QA 验收套件）覆盖。
#
# Exit code 0 = all green (free of FAIL).

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$StartPs1  = Join-Path $EngineDir 'start-role.ps1'
$BridgePs1 = Join-Path $EngineDir 'delivery-bridge.ps1'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$Work      = Join-Path $env:TEMP ('start-role-roster-preview-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Read-Utf8 { param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Invoke-Ps1Split { param([string]$Script, [string[]]$ArgList)
    # stdout / stderr captured separately (stderr must never pollute the JSON line).
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $errFile = Join-Path $Work ('err-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
        $out = & powershell @all 2> $errFile | Out-String
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevEap }
    return @{ exit = $code; out = $out; stderr = (Read-Utf8 $errFile) }
}

function Get-ResultObject { param([string]$Text)
    # 取**最后**一行匹配 `[result] {json}` 且含 status 的行（与消费方同一规则）。
    $lines = @([string]$Text -split "`r?`n")
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        $line = $lines[$i].Trim()
        if ($line -notmatch '^\[result\]\s*(\{.*\})\s*$') { continue }
        try { $obj = $Matches[1] | ConvertFrom-Json } catch { continue }
        if ($null -ne $obj -and $null -ne $obj.PSObject.Properties['status']) { return $obj }
    }
    return $null
}

function Get-LastLine { param([string]$Text)
    $lines = @([string]$Text -split "`r?`n" | Where-Object { $_.Trim() -ne '' })
    if ($lines.Count -eq 0) { return '' }
    return $lines[-1].Trim()
}

$CriteriaBlock = "## 整体验收判据`n`n| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |`n|---|------|------|------|`n| 1 | 端到端跑通完整场景 | demo 实证 | 需求 1 |`n"

function New-Archive { param([string]$Name)
    $archDir = Join-Path $Work (".rdd/changes/archive/$Name")
    New-Item -ItemType Directory -Path (Join-Path $archDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir 'requirements/overview.md') ("# $Name`n`nroster-preview fixture $Name。`n`n$CriteriaBlock")
    Write-Utf8NoBom (Join-Path $archDir 'requirements/t1.md') "# $Name 需求 1`n`n- **描述**：roster preview fixture $Name`n- **验收标准**：见 overview.md`n"
    $tf = Join-Path $Work ("$Name-init.json")
    Write-Utf8NoBom $tf ('[{"title":"' + $Name + '","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]')
    $r = Invoke-Ps1Split $FlowPs1 @('-Command', 'init', '-Archive', ".rdd/changes/archive/$Name", '-TasksFile', ("$Name-init.json"))
    if ($r.exit -ne 0) { throw "init failed for $Name : $($r.out) $($r.stderr)" }
    return $archDir
}

function Write-TestPlan { param([string]$Path)
    $ap = @{ criteria_items = @('smoke: dry-run preview works'); slice = 'single dry-run slice'; criteria_ref = 'requirements/overview.md#整体验收判据' }
    $stage = @{ id = 'S1'; goal = 'S1 目标'; milestone = 'S1 里程碑'; task_ids = @(1); batches = @(, @(1)); acceptance_point = $ap }
    $plan = [ordered]@{ planned_at = '2026-12-10T00:00:00Z'; planner = 'test'; stages = @(, $stage); risks = @() }
    Write-Utf8NoBom $Path ($plan | ConvertTo-Json -Depth 8)
    return $Path
}

function New-BuiltRun { param([string]$ArchiveName, [string]$PlannerSid)
    # 真实活跃桥接 run（promulgate -NoPush，非手写 bridge.json）：planner.json /
    # planner-lease.json / 花名册 planner 行三面齐全。
    $env:DSH_SESSION_ID = $PlannerSid
    $arch = New-Archive $ArchiveName
    $pf = Write-TestPlan (Join-Path $Work ("$ArchiveName-plan.json"))
    $r = Invoke-Ps1Split $BridgePs1 @('-Command', 'promulgate', '-TaskJson', (Join-Path $arch 'task.json'), '-PlanFile', $pf, '-NoPush', '-Shape', 'legacy')
    if ($r.exit -ne 0) { throw "promulgate failed for $ArchiveName : $($r.out) $($r.stderr)" }
    return (Join-Path $Work (".rdd/goal-trees/deliver-$ArchiveName"))
}

function New-PlainRun { param([string]$RunIdText, [string]$PlannerSid, [string]$ManifestState = 'active')
    # 手写最小 run 目录（无 bridge.json）：只给「活跃过滤 + 规划者三信号」所需的
    # manifest.json + state/planner.json——非桥接 / concluded 过滤的判据面。
    $dir = Join-Path $Work (".rdd/goal-trees/$RunIdText")
    New-Item -ItemType Directory -Path (Join-Path $dir 'state') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $dir 'manifest.json') ('{"state":"' + $ManifestState + '"}')
    Write-Utf8NoBom (Join-Path $dir 'state/planner.json') ('{"dsh_session_id":"' + $PlannerSid + '"}')
    return $dir
}

function Test-Preview { param([string]$SessionId, [string[]]$ExtraArgs)
    $env:DSH_SESSION_ID = $SessionId
    $startArgs = @('-Role', 'EVAL', '-DryRun', '-Project', $Work) + $ExtraArgs
    return (Invoke-Ps1Split $StartPs1 $startArgs)
}

$savedWebUrl = $env:DSH_WEB_URL
$savedSessionId = $env:DSH_SESSION_ID
$savedRuntime = $env:RDD_RUNTIME
# dsh backend is selected by DSH_WEB_URL; DryRun never POSTs, so any URL works.
$env:DSH_WEB_URL = 'http://127.0.0.1:1'
Remove-Item Env:\RDD_RUNTIME -ErrorAction SilentlyContinue

New-Item -ItemType Directory -Path $Work -Force | Out-Null
$null = git init -q $Work 2>$null
$briefRel = 'brief-roster-preview.md'
Write-Utf8NoBom (Join-Path $Work $briefRel) "# 直交任务`n`nroster preview fixture brief。`n"

Push-Location $Work
try {
    # ---------------- P1 形态不命中（TaskId 模式） ----------------
    $archP1 = New-Archive 'preview-shape'
    $env:DSH_SESSION_ID = 'sess-preview-shape'
    $r = Invoke-Ps1Split $StartPs1 @('-Role', 'EVAL', '-TaskId', '1', '-TaskJson', (Join-Path $archP1 'task.json'), '-DryRun', '-Project', $Work)
    $mr = Get-ResultObject $r.out
    Assert-True ($null -ne $mr -and [string]$mr.status -eq 'dry-run') 'P1a 结果行存在且 status=dry-run' ("exit=$($r.exit) out=$($r.out)")
    Assert-True ($null -ne $mr -and [string]$mr.roster.reason -eq 'not-applicable') 'P1b 非直交形态（无 -Handoff/-SessionLabel）→ roster.reason=not-applicable' ("reason=$($mr.roster.reason)")
    Assert-True ((Get-LastLine $r.out) -match '^\[result\] ') 'P1c 结果行恒为最后一行' (Get-LastLine $r.out)

    # ---------------- P2 无任何活跃 run ----------------
    $r = Test-Preview 'sess-preview-no-run' @('-Handoff', $briefRel)
    $mr = Get-ResultObject $r.out
    Assert-True ($null -ne $mr -and [string]$mr.roster.reason -eq 'no-active-run') 'P2 无活跃 run 绑定本会话 → roster.reason=no-active-run' ("reason=$($mr.roster.reason)")
    Assert-True ($r.exit -eq 0 -and $r.out -notmatch '\[!\] 花名册') 'P2b DryRun 预告走结果行：无 run 时不打印 [!] 花名册误报' ''

    # ---------------- P3 恰一个活跃桥接 run ----------------
    $runP3 = New-BuiltRun 'preview-single' 'sess-preview-single'
    $runP3Id = Split-Path -Leaf $runP3
    $r = Test-Preview 'sess-preview-single' @('-Handoff', $briefRel)
    $mr = Get-ResultObject $r.out
    Assert-True ($null -ne $mr -and [string]$mr.roster.reason -eq 'dry-run') 'P3a 单一活跃桥接 run → roster.reason=dry-run' ("reason=$($mr.roster.reason)")
    Assert-True ($null -ne $mr -and [string]$mr.roster.target.run_id -eq $runP3Id) 'P3b roster.target 预告将登记的 run' ("target=$($mr.roster.target.run_id) want=$runP3Id")
    Assert-True ($null -ne $mr -and [string]$mr.roster.target.label -eq 'brief-roster-preview') 'P3c target.label = 直交标签（brief 文件名）' ("label=$($mr.roster.target.label)")
    Assert-True ($null -ne $mr -and $mr.roster.registered -eq $false) 'P3d DryRun 零写入：registered=false' ''
    $sessPath = Join-Path $runP3 'sessions.json'
    $rosterRows = 0
    try { $rosterRows = @((Read-Utf8 $sessPath | ConvertFrom-Json).sessions).Count } catch { $rosterRows = -1 }
    Assert-True ($rosterRows -eq 1) 'P3e 预演绝不写花名册（仍只有 planner 一行）' ("rows=$rosterRows")

    # ---------------- P4 两个活跃桥接 run（歧义，不猜） ----------------
    $runP4a = New-BuiltRun 'preview-amb-a' 'sess-preview-amb'
    $null = New-BuiltRun 'preview-amb-b' 'sess-preview-amb'
    $r = Test-Preview 'sess-preview-amb' @('-Handoff', $briefRel)
    $mr = Get-ResultObject $r.out
    Assert-True ($null -ne $mr -and [string]$mr.roster.reason -eq 'ambiguous') 'P4a 两个活跃桥接 run → roster.reason=ambiguous' ("reason=$($mr.roster.reason)")
    Assert-True ($null -ne $mr -and @($mr.roster.candidates).Count -eq 2) 'P4b candidates 恰含两个 run' ("n=$(@($mr.roster.candidates).Count)")
    Assert-True ($null -ne $mr -and $null -eq $mr.roster.PSObject.Properties['target']) 'P4c 歧义时无 target（不预告、不猜）' ''
    Assert-True ($r.out -notmatch '\[!\] 花名册') 'P4d DryRun 预告不做 [!] 级人类播报（歧义只体现在结果行）' ''
    $candIds = @()
    if ($null -ne $mr) { $candIds = @($mr.roster.candidates | ForEach-Object { [string]$_.run_id }) }
    Assert-True ($candIds -contains 'deliver-preview-amb-a' -and $candIds -contains 'deliver-preview-amb-b') 'P4f candidates 含两个真实 run_id（可据此显式补登记）' ("ids=$($candIds -join ',')")
    $runP4aRows = 0
    try { $runP4aRows = @((Read-Utf8 (Join-Path $runP4a 'sessions.json') | ConvertFrom-Json).sessions).Count } catch { $runP4aRows = -1 }
    Assert-True ($runP4aRows -eq 1) 'P4e 歧义预演零写入（两个 run 花名册均未动）' ("rows=$runP4aRows")

    # ---------------- P5 仅活跃非桥接 run ----------------
    $null = New-PlainRun 'plain-run-preview' 'sess-preview-plain'
    $r = Test-Preview 'sess-preview-plain' @('-Handoff', $briefRel)
    $mr = Get-ResultObject $r.out
    Assert-True ($null -ne $mr -and [string]$mr.roster.reason -eq 'not-applicable') 'P5 活跃 run 非桥接（无 bridge.json）→ roster.reason=not-applicable' ("reason=$($mr.roster.reason)")
    Assert-True ($r.out -notmatch '\[!\] 花名册') 'P5b 非桥接（预期内）不升级为 [!] 级播报' ''

    # ---------------- P6 仅 concluded run 绑定本会话 ----------------
    $null = New-PlainRun 'concluded-run-preview' 'sess-preview-concluded' 'concluded'
    $r = Test-Preview 'sess-preview-concluded' @('-Handoff', $briefRel)
    $mr = Get-ResultObject $r.out
    Assert-True ($null -ne $mr -and [string]$mr.roster.reason -eq 'no-active-run') 'P6 concluded run 不被命中（活跃过滤先于判信号）→ no-active-run' ("reason=$($mr.roster.reason)")

    # ---------------- P7 结果行字段面（AC-1 核心字段在 DryRun 亦齐全） ----------------
    $r = Test-Preview 'sess-preview-single' @('-Handoff', $briefRel)
    $mr = Get-ResultObject $r.out
    $names = @()
    if ($null -ne $mr) { $names = @($mr.PSObject.Properties | ForEach-Object { $_.Name }) }
    foreach ($need in @('status', 'sessionId', 'parentSessionId', 'lineage', 'archive', 'title', 'pointer_message', 'reused', 'backend', 'role', 'preset', 'run_id', 'node_id', 'roster', 'error')) {
        Assert-True ($names -contains $need) "P7 结果行含字段 $need" ("names=$($names -join ',')")
    }
    Assert-True ($null -ne $mr -and [string]$mr.backend -eq 'dsh' -and [string]$mr.role -eq 'EVAL' -and [string]$mr.preset -eq 'rdd-eval') 'P7b 形态回显 backend/role/preset' ("$($mr.backend)/$($mr.role)/$($mr.preset)")
    Assert-True ($null -ne $mr -and $null -eq $mr.error) 'P7c 成功态 error=null' ''
}
finally {
    Pop-Location
    if ($null -eq $savedWebUrl) { Remove-Item Env:\DSH_WEB_URL -ErrorAction SilentlyContinue } else { $env:DSH_WEB_URL = $savedWebUrl }
    if ($null -eq $savedSessionId) { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue } else { $env:DSH_SESSION_ID = $savedSessionId }
    if ($null -eq $savedRuntime) { Remove-Item Env:\RDD_RUNTIME -ErrorAction SilentlyContinue } else { $env:RDD_RUNTIME = $savedRuntime }
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

$failCount = @($Results | Where-Object { -not $_.ok }).Count
$passCount = @($Results | Where-Object { $_.ok }).Count
Write-Output '=== SUMMARY ==='
Write-Output ("total={0} passed={1} failed={2}" -f ($passCount + $failCount), $passCount, $failCount)
if ($failCount -gt 0) { exit 1 }
exit 0
