# lib/signoff.ps1 — conclusion sign-off (conclusion 用户签字) shared plane.
#
# WHY (conclude-signoff): `conclude` is the ONE irreversible terminal transition
# (manifest.state = concluded; the engine has no reopen) and the planner used to
# be able to fire it on its own the moment the QA acceptance report said 通过 —
# when the user's own acceptance later disagreed, the only path left was a brand
# new tree. This plane adds a mechanical valve: `conclude` refuses to run
# without a USER sign-off bound to the CURRENT conclusion content.
#
# WHAT IS PROVEN (and what is not): the sign-off record is a consent / audit
# artifact, NOT a cryptographic proof — the planner runs as the same OS user and
# could fabricate the verdict text. What the valve DOES guarantee:
#   (a) 结案不可能"顺手"发生：没有签字文件就硬拒（SIGNOFF_MISSING），规划者被
#       迫向用户呈报并取得明确的话；
#   (b) 签字绑定签署时刻的内容：验收报告文件字节、任务终态表、阶段验收/设计审查
#       状态、节点状态表全部进摘要；签字后内容再变即失效（SIGNOFF_STALE）；
#   (c) 留痕：签字文件 + 归档决策账本条目（bridge 形态）记录"用户看到了什么、
#       在什么时候、说了什么"。
# 需要"不可伪造"（规划者即使想伪造也做不到）时，得换用户自持密钥（HMAC/GPG），
# 不在本平面范围。
#
# Canonical binding (signoff-canonical-v1): line-based, values escaped, NO JSON
# serialization — Windows PowerShell 5.1 and pwsh 7 escape non-ASCII differently,
# so hashing a ConvertTo-Json string could split the digest between the prepare
# and the conclude run. Plain concatenation keeps one digest across interpreters.
#
#   signoff-canonical-v1
#   run_id=<>
#   scope=<tree|bridge>
#   state=<manifest.state>
#   goal=<tree.goal>
#   node=<id>|<type>|<role>|<status>|<deps csv>        (one line per node, sorted)
#   archive_rel=<>                                     [bridge only]
#   acceptance_file=<sha256|absent>                     [bridge only]
#   acceptance_status=<>                                [bridge only]
#   task=<id>|<lifecycle>                               [bridge only, sorted]
#   stage=<id>|<acceptance_point.status>|<design_review.status>  [bridge only, sorted]
#
# Artifact path:
#   tree   run: <run>/state/signoff-conclude.json
#   bridge run: <archive>/signoff/conclude-<runId>.json   (long-lived, next to
#               decisions.jsonl — the archive is the long-term carrier)
#
# Functions return plain data (@{ ok; code; message; ... }) and never call the
# caller's Write-ErrorResult: goal-tree.ps1 and delivery-bridge.ps1 own their
# error surfaces.

function Get-SignoffUtf8 {
    return (New-Object System.Text.UTF8Encoding($false))
}

function Get-SignoffSha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash($Bytes) } finally { $sha.Dispose() }
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $hash) { [void]$sb.Append($b.ToString('x2')) }
    return $sb.ToString()
}

function Get-SignoffFileSha256 {
    # File-content hash or the literal 'absent' (a missing artifact still hashes
    # deterministically: "absent" vs a real sha256 both bind).
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 'absent' }
    try {
        return (Get-SignoffSha256Hex ([System.IO.File]::ReadAllBytes($Path)))
    }
    catch { return 'unreadable' }
}

function ConvertTo-SignoffScalar {
    # One canonical-field value: backslash / pipe / CR / LF are escaped so the
    # line-based format can never be spoofed by content (a goal string carrying
    # "|" or a newline cannot forge extra binding lines).
    param($Value)
    if ($null -eq $Value) { return '' }
    $s = [string]$Value
    $s = $s.Replace('\', '\\')
    $s = $s.Replace('|', '\p')
    $s = $s.Replace("`r", '\r')
    $s = $s.Replace("`n", '\n')
    return $s
}

function Read-SignoffJsonFile {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        return ([System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
    }
    catch { return $null }
}

function Get-SignoffScope {
    # A bridge run is identified by its bridge.json (the same probe the bridge
    # itself uses); everything else is a generic tree run.
    param([string]$RunDir)
    if (Test-Path -LiteralPath (Join-Path $RunDir 'bridge.json') -PathType Leaf) { return 'bridge' }
    return 'tree'
}

function Get-SignoffArchivePath {
    # Absolute archive path from the run's bridge.json (the bridge stores it
    # absolute); $null for tree runs / unreadable bridges.
    param([string]$RunDir)
    $b = Read-SignoffJsonFile (Join-Path $RunDir 'bridge.json')
    if ($null -eq $b) { return $null }
    $a = [string]$b.archive
    if ([string]::IsNullOrWhiteSpace($a)) { return $null }
    return $a
}

function Get-SignoffFilePath {
    param([string]$RunDir, [string]$Scope, [string]$ArchivePath)
    if ($Scope -eq 'bridge') {
        if ([string]::IsNullOrWhiteSpace($ArchivePath)) { return $null }
        $dir = Join-Path $ArchivePath 'signoff'
        $name = 'conclude-{0}.json' -f (Split-Path -Leaf $RunDir)
        return (Join-Path $dir $name)
    }
    return (Join-Path (Join-Path $RunDir 'state') 'signoff-conclude.json')
}

function Get-SignoffBinding {
    # Canonical binding string + a human-facing summary. $null when the run's
    # state files cannot be read (caller reports its own corruption error).
    param([string]$RunDir, [string]$Scope, [string]$ArchivePath)
    $tree = Read-SignoffJsonFile (Join-Path $RunDir 'state\tree.json')
    $man = Read-SignoffJsonFile (Join-Path $RunDir 'manifest.json')
    if ($null -eq $tree -or $null -eq $man) { return $null }

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('signoff-canonical-v1')
    $lines.Add('run_id=' + (ConvertTo-SignoffScalar $man.run_id))
    $lines.Add('scope=' + $Scope)
    $lines.Add('state=' + (ConvertTo-SignoffScalar $man.state))
    $lines.Add('goal=' + (ConvertTo-SignoffScalar $tree.goal))

    $nodes = @($tree.nodes)
    $nodeRows = New-Object System.Collections.Generic.List[string]
    $done = 0
    $pending = 0
    foreach ($n in $nodes) {
        $status = [string]$n.status
        if ($status -eq 'done') { $done++ }
        if ($status -eq 'pending') { $pending++ }
        $deps = @(@($n.depends_on) | ForEach-Object { [string]$_ } | Sort-Object)
        $row = 'node={0}|{1}|{2}|{3}|{4}' -f (ConvertTo-SignoffScalar $n.id), (ConvertTo-SignoffScalar $n.type), (ConvertTo-SignoffScalar $n.role), (ConvertTo-SignoffScalar $status), (ConvertTo-SignoffScalar ($deps -join ','))
        $nodeRows.Add($row)
    }
    $nodeSorted = @($nodeRows | Sort-Object)
    foreach ($row in $nodeSorted) { $lines.Add($row) }

    $summary = [ordered]@{
        run_id       = [string]$man.run_id
        scope        = $Scope
        state        = [string]$man.state
        goal         = [string]$tree.goal
        nodes_total  = $nodes.Count
        nodes_done   = $done
        nodes_pending = $pending
    }

    if ($Scope -eq 'bridge') {
        $bridge = Read-SignoffJsonFile (Join-Path $RunDir 'bridge.json')
        $archiveRel = ''
        $accStatus = ''
        if ($null -ne $bridge) {
            $archiveRel = [string]$bridge.archive_rel
            if ($null -ne $bridge.acceptance -and $null -ne $bridge.acceptance.status) { $accStatus = [string]$bridge.acceptance.status }
        }
        $lines.Add('archive_rel=' + (ConvertTo-SignoffScalar $archiveRel))
        $accPath = $null
        if (-not [string]::IsNullOrWhiteSpace($ArchivePath)) { $accPath = Join-Path $ArchivePath 'tests/integration-acceptance.md' }
        $accHash = Get-SignoffFileSha256 $accPath
        $lines.Add('acceptance_file=' + $accHash)
        $lines.Add('acceptance_status=' + (ConvertTo-SignoffScalar $accStatus))

        $tasks = @()
        if (-not [string]::IsNullOrWhiteSpace($ArchivePath)) {
            $tj = Read-SignoffJsonFile (Join-Path $ArchivePath 'task.json')
            if ($null -ne $tj) { $tasks = @($tj.tasks) }
        }
        $taskRows = New-Object System.Collections.Generic.List[string]
        $terminal = 0
        foreach ($t in $tasks) {
            $life = [string]$t.lifecycle
            if (@('completed', 'deprecated') -contains $life) { $terminal++ }
            $taskRows.Add(('task={0}|{1}' -f (ConvertTo-SignoffScalar $t.id), (ConvertTo-SignoffScalar $life)))
        }
        foreach ($row in @($taskRows | Sort-Object)) { $lines.Add($row) }

        $stages = @()
        if ($null -ne $bridge -and $null -ne $bridge.plan -and $null -ne $bridge.plan.stages) { $stages = @($bridge.plan.stages) }
        $stageRows = New-Object System.Collections.Generic.List[string]
        $stagesPassed = 0
        foreach ($st in $stages) {
            $ap = ''
            if ($null -ne $st.acceptance_point -and $null -ne $st.acceptance_point.status) { $ap = [string]$st.acceptance_point.status }
            $dr = ''
            if ($null -ne $st.design_review -and $null -ne $st.design_review.status) { $dr = [string]$st.design_review.status }
            if ($ap -eq 'passed') { $stagesPassed++ }
            $stageRows.Add(('stage={0}|{1}|{2}' -f (ConvertTo-SignoffScalar $st.id), (ConvertTo-SignoffScalar $ap), (ConvertTo-SignoffScalar $dr)))
        }
        foreach ($row in @($stageRows | Sort-Object)) { $lines.Add($row) }

        $summary['archive_rel'] = $archiveRel
        $summary['acceptance_file'] = $accHash
        $summary['acceptance_status'] = $accStatus
        $summary['tasks_total'] = $tasks.Count
        $summary['tasks_terminal'] = $terminal
        $summary['stages_total'] = $stages.Count
        $summary['stages_passed'] = $stagesPassed
    }

    return @{ canonical = (@($lines) -join "`n"); summary = $summary }
}

function Get-SignoffDigest {
    # @{ digest (64 hex); short (first 8); canonical; summary } or $null when the
    # run state is unreadable.
    param([string]$RunDir, [string]$Scope, [string]$ArchivePath)
    $binding = Get-SignoffBinding -RunDir $RunDir -Scope $Scope -ArchivePath $ArchivePath
    if ($null -eq $binding) { return $null }
    $hex = Get-SignoffSha256Hex ([System.Text.Encoding]::UTF8.GetBytes([string]$binding.canonical))
    return @{
        digest    = $hex
        short     = $hex.Substring(0, 8)
        canonical = $binding.canonical
        summary   = $binding.summary
    }
}

function Read-SignoffRecord {
    param([string]$Path)
    return (Read-SignoffJsonFile $Path)
}

function Write-SignoffRecord {
    param([string]$Path, $Record)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Record | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($Path, $json, (Get-SignoffUtf8))
}

function Set-SignoffConsumed {
    # Idempotent consume marker: a signature authorizes ONE conclusion. Called
    # after the manifest flip; a failure here never rolls back a finished run.
    param([string]$Path, [string]$Outcome, [string]$At)
    $rec = Read-SignoffRecord $Path
    if ($null -eq $rec) { return @{ ok = $false; code = 'SIGNOFF_MISSING' } }
    if (-not [string]::IsNullOrWhiteSpace([string]$rec.consumed_at)) { return @{ ok = $true; already = $true } }
    $rec | Add-Member -NotePropertyName consumed_at -NotePropertyValue $At -Force
    $rec | Add-Member -NotePropertyName consumed_outcome -NotePropertyValue $Outcome -Force
    Write-SignoffRecord -Path $Path -Record $rec
    return @{ ok = $true; already = $false }
}

function Get-SignoffCommandName {
    param([string]$CommandName)
    if ([string]::IsNullOrWhiteSpace($CommandName)) { return 'goal-tree' }
    return $CommandName
}

function New-SignoffMissingMessage {
    param([string]$CommandName)
    return ("结案（conclude）是**不可逆终局**：manifest.state=concluded 之后引擎没有任何 reopen，验收结论若事后被用户推翻，只剩'新建一棵树'。所以必须有**用户签字**（不是规划者自己写一句）。四步：① " +
        "$CommandName.cmd -Command signoff -RunId <id> -Action prepare —— 取 8 位短码与内容摘要；② 把摘要与短码呈用户，明确问'是否同意结案'；③ 用户给出原话后执行 " +
        "$CommandName.cmd -Command signoff -RunId <id> -Action sign -UserVerdict ""<用户原话>"" -Nonce <短码>；④ 重试 conclude。签字只授权一次结案，且绑定签署时刻的验收报告/任务/阶段/节点状态——内容再变即失效。")
}

function Test-SignoffValidity {
    # The conclude gate. Returns @{ ok = $true; record; digest } or
    # @{ ok = $false; code; message } with the instructive message the planner
    # needs (the valve's whole point is that a mistaken conclude attempt teaches
    # the planner that user review is missing).
    param([string]$RunDir, [string]$Scope, [string]$ArchivePath, [string]$CommandName, [string]$RunId)
    $cmd = Get-SignoffCommandName $CommandName
    $path = Get-SignoffFilePath -RunDir $RunDir -Scope $Scope -ArchivePath $ArchivePath
    if ([string]::IsNullOrWhiteSpace($path)) {
        return @{ ok = $false; code = 'SIGNOFF_ARCHIVE_UNRESOLVED'; message = "桥接 run 的归档路径无法解析（bridge.json archive 缺失）：签字无处落盘，结案拒绝。先修复 bridge.json 或改用 delivery-bridge 的受控通道。" }
    }
    $rec = Read-SignoffRecord $path
    if ($null -eq $rec) {
        return @{ ok = $false; code = 'SIGNOFF_MISSING'; message = (New-SignoffMissingMessage $cmd); signoff_file = $path }
    }
    if (-not [string]::IsNullOrWhiteSpace($RunId) -and [string]$rec.run_id -ne $RunId) {
        return @{ ok = $false; code = 'SIGNOFF_MISSING'; message = ("签字文件属于 run '$([string]$rec.run_id)'，不是当前 run '$RunId'。重新 prepare/sign。"); signoff_file = $path }
    }
    if ([string]$rec.scope -ne $Scope) {
        return @{ ok = $false; code = 'SIGNOFF_MISSING'; message = ("签字作用域 '$([string]$rec.scope)' 与当前 run 的 '$Scope' 不符 —— 重新 prepare/sign。"); signoff_file = $path }
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$rec.consumed_at)) {
        return @{ ok = $false; code = 'SIGNOFF_CONSUMED'; message = ("该签字已于 $([string]$rec.consumed_at) 被消费（outcome=$([string]$rec.consumed_outcome)）——一次签字只授权一次结案。如需再次结案（新 run），重新 signoff。"); signoff_file = $path }
    }
    if ([string]::IsNullOrWhiteSpace([string]$rec.verdict)) {
        return @{ ok = $false; code = 'SIGNOFF_MISMATCH'; message = "签字文件缺少用户原话（verdict 为空）——重新 sign 并逐字记录用户裁决。"; signoff_file = $path }
    }
    $d = Get-SignoffDigest -RunDir $RunDir -Scope $Scope -ArchivePath $ArchivePath
    if ($null -eq $d) {
        return @{ ok = $false; code = 'SIGNOFF_STATE_UNREADABLE'; message = "无法读取 run 状态（manifest.json / state/tree.json）来复算签字绑定。" }
    }
    if ([string]$rec.digest -ne $d.digest) {
        return @{ ok = $false; code = 'SIGNOFF_STALE'; message = ("签字已失效：签署后结案内容发生了变化（签字 $([string]$rec.nonce) / 当前 $($d.short)）。用户签字绑定的是签署那一刻的验收报告、任务终态、阶段与节点状态；任何一项变了都要重新呈报用户并重新签。"); signoff_file = $path; signed_nonce = [string]$rec.nonce; current_nonce = $d.short }
    }
    if (-not [string]::Equals([string]$rec.nonce, $d.short, [System.StringComparison]::OrdinalIgnoreCase)) {
        return @{ ok = $false; code = 'SIGNOFF_MISMATCH'; message = ("签字短码与当前内容不符（签字 $([string]$rec.nonce) / 当前 $($d.short)）——签的是旧内容。重新 prepare 并把新短码交用户确认。"); signoff_file = $path }
    }
    return @{ ok = $true; record = $rec; digest = $d; signoff_file = $path }
}