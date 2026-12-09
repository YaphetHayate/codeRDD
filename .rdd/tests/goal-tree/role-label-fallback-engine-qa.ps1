# QA 验证套件 — 角色芯片/身份带 duty 缺失回退 role（引擎半边）
# 归档 2026-12-09-goal-tree-duty-missing-qmark · 需求件 #1 · 时机二（VERIFY）
#
# 需求依据（requirements/goal-tree-role-label-fallback.md 验收标准 3、4）：
#   AC3 引擎：goal-tree graft 条目有 role 无 duty → 新节点 duty = role 小写；
#       goal-tree-leaf claim 对 duty 空、role 非空的节点 → claim 后 duty = role 小写；
#       容器（goal/sub/accept）与显式带 duty 的条目行为不变（R4）
#   AC4 回归：wake 配额/段/总量判定结果、redo/reset -Duty 换段、redo 账本行为不变（R6）
#
# 用例分组（TC 编号与 .rdd/tests/goal-tree/cases.json 一一对应）：
#   graft  TC-303 wake 形状 graft：role-only 补 duty；显式 duty 恒优先；容器永不补 duty
#   claim  TC-304 claim 对存量「有 role 无 duty」节点补 duty（小写规范化）；
#          容器认领被拒且不落 duty
#   legacy TC-305 legacy 形状零变化：graft 不补、claim 不补
#   parity TC-306 写时补 duty 不扰动记账：claim 的 wake_count/wake_total/segment 与
#          普通节点一致；同 duty redo 不换段、账本记录补写后的 duty
#
# 与 DEV 自测（rdd-engine/tests/test-goal-tree-gates.ps1 场景 RW）的关系：
#   本套件是按需求验收标准独立设计的探针，夹具与断言不复制 RW；RW 全绿另由既有套件承担。
#
# 运行：powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/goal-tree/role-label-fallback-engine-qa.ps1
# 退出码：0 = 全绿；1 = 存在 FAIL

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 套件在 dsh 会话内运行时，DSH_SESSION_ID 会让 fixture claim 被判成规划者代跑（同既有套件惯例）
Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue

$RepoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$EngineDir = Join-Path $RepoRoot 'rdd-engine\scripts'
$RunPs1 = Join-Path $EngineDir 'goal-tree.ps1'
$LeafPs1 = Join-Path $EngineDir 'goal-tree-leaf.ps1'
$Work = Join-Path $env:TEMP ('goal-tree-role-label-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Invoke-GoalTree { param([string[]]$ArgList)
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $RunPs1) + $ArgList
    $out = & powershell @all 2>&1 | Out-String
    try { return ($out | ConvertFrom-Json) } catch { return $null }
}
function Invoke-GoalTreeLeaf { param([string[]]$ArgList)
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $LeafPs1) + $ArgList
    $out = & powershell @all 2>&1 | Out-String
    try { return ($out | ConvertFrom-Json) } catch { return $null }
}

function Write-TasksJson { param([string]$Name, $Obj)
    # 原始 JSON 落盘：PS5.1 ConvertTo-Json 会把单元素嵌套数组展开，形状会漂
    $p = Join-Path $Work $Name
    [System.IO.File]::WriteAllText($p, ($Obj | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
    return $p
}

function Get-TreeNode { param([string]$RunId, [string]$NodeId)
    $p = Join-Path $Work ".rdd/goal-trees/$RunId/state/tree.json"
    $t = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    return (@($t.nodes) | Where-Object { $_.id -eq $NodeId } | Select-Object -First 1)
}

function Set-TreeNodeFields { param([string]$RunId, [string]$NodeId, [hashtable]$Fields)
    $p = Join-Path $Work ".rdd/goal-trees/$RunId/state/tree.json"
    $t = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($n in @($t.nodes)) {
        if ($n.id -ne $NodeId) { continue }
        foreach ($key in $Fields.Keys) { $n.$key = $Fields[$key] }
    }
    [System.IO.File]::WriteAllText($p, (ConvertTo-Json $t -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
}

function New-Callback { param([string]$NodeId)
    return [ordered]@{
        node_id = $NodeId; verdict = 'done'; confidence = 0.8; summary = 'role-label qa callback'
        citations = @(@{ ref = 'notes.md'; locator = 'L1' }); next_suggestion = ''
    }
}

# ── 夹具仓 ────────────────────────────────────────────────────────────────────

New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location $Work
try {
    git init -q 2>$null | Out-Null
    Set-Content -Path (Join-Path $Work 'notes.md') -Value 'fixture note' -Encoding UTF8
    $goalFile = Join-Path $Work 'goal.txt'
    [System.IO.File]::WriteAllText($goalFile, 'role label fallback goal', (New-Object System.Text.UTF8Encoding($false)))

    # ===== 场景 A：wake 形状 graft 补 duty（AC3 / R4） =====
    $null = Invoke-GoalTree @('-Command','start','-RunId','rl-wake','-Goal','role label fallback','-RefRoots','.','-Shape','wake','-GoalRoot','-GoalFile',$goalFile)
    $null = Invoke-GoalTree @('-Command','round-start','-RunId','rl-wake')

    $tf = Write-TasksJson 'a-container.json' @(@{ title='container one'; task='container body'; type='sub' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-wake','-Parent','n1','-TasksFile',$tf)
    $container = $r.data.grafted[0].id
    Assert-True ($r.success -eq $true -and $null -eq (Get-TreeNode 'rl-wake' $container).duty) 'RLG1 wake 容器不补 duty（结构层保持无 duty）'

    $tf = Write-TasksJson 'a-role.json' @(@{ title='ux slot'; task='ux writeback'; role='ux' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-wake','-Parent',$container,'-TasksFile',$tf)
    $ux = $r.data.grafted[0].id
    $uxNode = Get-TreeNode 'rl-wake' $ux
    Assert-True ($r.success -eq $true -and $uxNode.role -eq 'ux' -and $uxNode.duty -eq 'ux') 'RLG2 graft 条目 role 有、duty 无 → 新节点 duty = role 小写'

    $tf = Write-TasksJson 'a-explicit.json' @(@{ title='cto slot'; task='cto review'; role='cto'; duty='custom-review' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-wake','-Parent',$container,'-TasksFile',$tf)
    Assert-True ($r.success -eq $true -and (Get-TreeNode 'rl-wake' $r.data.grafted[0].id).duty -eq 'custom-review') 'RLG3 显式 duty 恒优先于 role 回退（条目行为不变）'

    $tf = Write-TasksJson 'a-container-duty.json' @(@{ title='container two'; task='c2'; type='sub'; duty='ignored-on-containers' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-wake','-Parent','n1','-TasksFile',$tf)
    Assert-True ($r.success -eq $true -and $null -eq (Get-TreeNode 'rl-wake' $r.data.grafted[0].id).duty) 'RLG4 容器即使声明 duty 也不带 duty（结构层不变）'

    # ===== 场景 B：claim 对存量「有 role 无 duty」节点补 duty（AC3 / R4） =====
    # 复现存量落盘形状：把 graft 已补的 duty 抹回 null、role 改成大写（存量数据可来自
    # 任何手工来源，claim 的写时规范化必须 Lower）+ 容器拒绝后不落 duty 的顺序。
    $tf = Write-TasksJson 'b-qa.json' @(@{ title='qa slot'; task='qa verify'; role='qa' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-wake','-Parent',$container,'-TasksFile',$tf)
    $qa = $r.data.grafted[0].id
    Set-TreeNodeFields 'rl-wake' $qa @{ duty = $null; role = 'QA' }
    $before = Get-TreeNode 'rl-wake' $qa
    $r = Invoke-GoalTreeLeaf @('-Command','claim','-RunId','rl-wake','-NodeId',$qa,'-Worker','qa')
    Assert-True ($null -eq $before.duty -and $r.success -eq $true -and $r.data.node.duty -eq 'qa') 'RLC1 claim 对 duty 空、role 非空的存量节点补 duty = role 小写（claim 后可见）'

    $r = Invoke-GoalTreeLeaf @('-Command','claim','-RunId','rl-wake','-NodeId',$container,'-Worker','qa')
    Assert-True ($r.success -eq $false -and $r.error.code -eq 'CONTAINER_NODE_NOT_CLAIMABLE' -and $null -eq (Get-TreeNode 'rl-wake' $container).duty) 'RLC2 容器 claim 被拒且不落 duty（补写位于拒绝门之后）'

    # ===== 场景 C：legacy 形状零变化（AC3 / R4 回归面） =====
    $null = Invoke-GoalTree @('-Command','start','-RunId','rl-legacy','-Goal','legacy run','-RefRoots','.')
    $null = Invoke-GoalTree @('-Command','round-start','-RunId','rl-legacy')
    $tf = Write-TasksJson 'c-role.json' @(@{ title='legacy slot'; task='legacy body'; role='ux' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-legacy','-Parent','n1','-TasksFile',$tf)
    $legacy = $r.data.grafted[0].id
    Assert-True ($r.success -eq $true -and $null -eq (Get-TreeNode 'rl-legacy' $legacy).duty) 'RLL1 legacy 形状 graft 不补 duty（数据模型逐字节不变）'
    $r = Invoke-GoalTreeLeaf @('-Command','claim','-RunId','rl-legacy','-NodeId',$legacy,'-Worker','ux')
    Assert-True ($r.success -eq $true -and $null -eq $r.data.node.duty) 'RLL2 legacy 形状 claim 不补 duty（行为逐字节不变）'

    # ===== 场景 D：记账 parity + redo -Duty（AC4 / R6） =====
    # 同一次 claim 下，role-only 节点（被补 duty）与普通节点（无 role）的
    # wake_count / wake_total / segment 必须完全一致——补写不扰动配额、段、总量。
    $tf = Write-TasksJson 'd-plain.json' @(@{ title='plain slot'; task='plain body' })
    $r = Invoke-GoalTree @('-Command','graft','-RunId','rl-wake','-Parent',$container,'-TasksFile',$tf)
    $plain = $r.data.grafted[0].id
    $rPlain = Invoke-GoalTreeLeaf @('-Command','claim','-RunId','rl-wake','-NodeId',$plain,'-Worker','plain')
    $roleNode = Get-TreeNode 'rl-wake' $qa
    $plainNode = Get-TreeNode 'rl-wake' $plain
    Assert-True ($rPlain.success -eq $true `
        -and [int]$roleNode.wake_count -eq [int]$plainNode.wake_count `
        -and [int]$roleNode.wake_total -eq [int]$plainNode.wake_total `
        -and [int]$roleNode.segment -eq [int]$plainNode.segment `
        -and [int]$roleNode.segment -eq 1) 'RLP1 补 duty 节点与普通节点的 wake_count / wake_total / segment 一致（配额与段判定不受影响）'

    $cf = Write-TasksJson 'q3-cb.json' (New-Callback $qa)
    $r = Invoke-GoalTreeLeaf @('-Command','report','-RunId','rl-wake','-Worker','qa','-CallbackFile',$cf)
    Assert-True ($r.success -eq $true -and $r.data.accepted -eq $true) 'RLP2 补 duty 后 report 正常受理（不扰动回报路径）'

    $segBefore = [int](Get-TreeNode 'rl-wake' $qa).segment
    $r = Invoke-GoalTree @('-Command','redo','-RunId','rl-wake','-NodeId',$qa,'-Worker','qa','-FailureRef','qa: same duty rework','-Duty','qa')
    $segAfter = [int](Get-TreeNode 'rl-wake' $qa).segment
    Assert-True ($r.success -eq $true -and $r.data.duty_switched -eq $false -and $segBefore -eq $segAfter) 'RLP3 同 duty redo 不换段（duty 已补，与桥接自动槽对齐；换段走 rotate）'

    $redoEntry = @(Get-Content -LiteralPath (Join-Path $Work '.rdd/goal-trees/rl-wake/state/ledger.jsonl') -Encoding UTF8 |
        Where-Object { $_.Trim() -ne '' } |
        ForEach-Object { $_ | ConvertFrom-Json } |
        Where-Object { $_.type -eq 'redo' })[0]
    Assert-True ($null -ne $redoEntry -and $redoEntry.duty -eq 'qa') 'RLP4 redo 账本 duty 记录补写后的角色小写（预期收敛）'
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

$failed = @($Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ("==== 角色回退引擎套件：{0}/{1} passed ====" -f ($Results.Count - $failed.Count), $Results.Count)
if ($failed.Count -gt 0) {
    foreach ($entry in $failed) { Write-Output ("  - {0}：{1}" -f $entry.name, $entry.detail) }
    exit 1
}
exit 0