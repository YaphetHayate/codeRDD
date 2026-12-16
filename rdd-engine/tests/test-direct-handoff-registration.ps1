# direct-handoff-registration-closure tests — 直交登记闭环（机器可读输出 · 派发即登记 · 花名册守卫）
# Covers requirements/direct-handoff-registration-closure.md acceptance 1-7
# (archive 2026-12-10-dsh-session-grouping-planner-subgroup, task #2):
#   AC-1 机器可读结果：dsh 后端 start-role 成功创建会话后输出一行可被
#        ConvertFrom-Json 直接解析的结果（sessionId / parentSessionId / 归组
#        outcome / 归档名 / 标题 / 指针消息）；失败路径（preset-missing /
#        business / prompt-failed / unreachable）与复用形态（-ExistingSessionId）
#        也有对应结构化状态；CLI/Plus 后端无会话 id 时以「无会话 id」状态输出
#   AC-2 派发即登记：规划者持活跃 run 时树外直交，花名册自动新增/更新该会话条目
#        （role / label / source=direct / title），无需再调 register-session
#   AC-3 自登记守卫：register-session -SessionId == DSH_SESSION_ID 且 -Role 为
#        工人角色 → 拒绝，错误码明确并指向 start-role 结果中的新会话 id
#   AC-4 角色覆盖守卫：登记操作不得把 role=PLANNER 的条目改写为工人角色，除非 -Force
#   AC-5 桥接回写去正则：Register-PushedSession 不再正则解析人类可读文本
#   AC-6 现有 [+] / [i] 人类可读输出行不删减
#   AC-7 文档：planner-guide / planner-scenarios 直交配方为一步形态；
#        register-session 保留为补登记/兜底入口并说明守卫
#
# Fixture form: a LOCAL STUB dsh endpoint (raw TCP, http.sys-free) + a throwaway
# git repo; the production interpreters (Windows PowerShell 5.1) run against it.
# Zero real backend touched. The active-run leg is a REAL bridge run created by
# `delivery-bridge -Command promulgate -NoPush` (no fake bridge.json hand-writing).
#
# 测试先行形态 (DESIGN-phase QA, implementation absent):
#   * 适配层：Get-ResultObject / Get-Field 以「语义」而非字段名取数——需求只钉
#     字段语义（sessionId / parentSessionId / 归组 outcome / 归档 / 标题 / 指针），
#     具体键名属 CTO 决策；实现落地后本文件零改动即可绑定真实入口。
#   * skip 守卫：未交付的能力探测不到 → Record-Skip（注明「待 DEV 交付」，实现落地后
#     同命令复跑自动激活）；已交付/本就存在的契约（AC-6 人类可读行、AC-5 行为面、
#     AC-3 反向对照）为实断言，防回归。
#   * 出厂自检：本文件先行形态跑一遍，failed 必须为 0。
#
# Exit code 0 = all green (free of FAIL).

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$StartPs1  = Join-Path $EngineDir 'start-role.ps1'
$BridgePs1 = Join-Path $EngineDir 'delivery-bridge.ps1'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$Work      = Join-Path $env:TEMP ('direct-handoff-registration-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
$Skips = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Record-Skip { param([string]$Name, [string]$Reason)
    $script:Skips += @{ name = $Name; reason = $Reason }
    Write-Output ("SKIP  {0}   {1}" -f $Name, $Reason)
}

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Read-Utf8 { param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

# --- invocation helpers -------------------------------------------------------
# start-role prints its human narration through Write-Host (stdout of the child
# process) and — after AC-1 lands — one machine-readable line on the same stream.
# Capture stdout and stderr SEPARATELY so JSON parsing stays exact.
function Invoke-Ps1Split { param([string]$Script, [string[]]$ArgList)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $errFile = Join-Path $Work ('err-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
        $out = & powershell @all 2> $errFile | Out-String
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevEap }
    $errText = Read-Utf8 $errFile
    return @{ exit = $code; out = $out; stderr = $errText; raw = ($out + $errText); json = (ConvertFrom-JsonLoose $out) }
}
function Invoke-Start  { param([string[]]$A) Invoke-Ps1Split $StartPs1 $A }
function Invoke-Bridge { param([string[]]$A) Invoke-Ps1Split $BridgePs1 $A }
function Invoke-Flow   { param([string[]]$A) Invoke-Ps1Split $FlowPs1 $A }

# ============================================================================
# 适配层（测试先行形态）——按「语义契约」取数，不绑定 CTO 未定的字段名/实现形态
# ============================================================================

function Get-JsonObjects { param([string]$Text)
    # 每行中可被 ConvertFrom-Json 直接解析的 JSON 对象（允许行首标记前缀）。
    $out = @()
    foreach ($line in @([string]$Text -split "`r?`n")) {
        $t = $line.Trim()
        $i = $t.IndexOf('{')
        $j = $t.LastIndexOf('}')
        if ($i -lt 0 -or $j -le $i) { continue }
        $sub = $t.Substring($i, ($j - $i + 1))
        $obj = $null
        try { $obj = $sub | ConvertFrom-Json } catch { continue }
        if ($null -eq $obj) { continue }
        if (@($obj.PSObject.Properties).Count -lt 2) { continue }
        $out += ,@{ line = $t; json = $sub; obj = $obj }
    }
    return ,$out
}

function ConvertFrom-JsonLoose { param([string]$Text)
    # CLI 的 stdout 可能夹带人类可读叙述行（如 rdd-flow init 的血统提示），
    # 整体解析失败时退化为「取第一个带 JSON 信封语义键的对象」。
    $t = [string]$Text
    if ($t.Trim()) {
        try {
            $o = $t.Trim() | ConvertFrom-Json
            if ($null -ne $o) { return $o }
        } catch { }
    }
    foreach ($c in @(Get-JsonObjects $t)) {
        $names = @($c.obj.PSObject.Properties | ForEach-Object { $_.Name })
        if ($names -contains 'success' -or $names -contains 'result' -or $names -contains 'error' -or $names -contains 'data') { return $c.obj }
    }
    return $null
}

function Test-Near { param([string]$Text, [string]$Anchor, [string]$Pattern, [int]$Window = 400)
    # Anchor 前后 $Window 字符内是否出现 Pattern（文档契约用，避免全文松匹配假绿）。
    $t = [string]$Text
    foreach ($m in [regex]::Matches($t, [regex]::Escape($Anchor), 'IgnoreCase')) {
        $start = [Math]::Max(0, $m.Index - $Window)
        $len = [Math]::Min($t.Length - $start, ($m.Length + 2 * $Window))
        if ($t.Substring($start, $len) -match $Pattern) { return $true }
    }
    return $false
}

function Test-OneStepRecipe { param([string]$Text)
    # 「直交配方一步形态」的能力标记：以 start-role 为锚，前后 300 字符内同时出现
    # 直交语境与「即登记 / 自动登记 / 自动落花名册 / 无需 register-session」。
    # 三个条件缺一不可——只说「一步」、或「自动登记」出现在无关段落，都不算。
    $t = [string]$Text
    foreach ($m in [regex]::Matches($t, 'start-role', 'IgnoreCase')) {
        $s = [Math]::Max(0, $m.Index - 300)
        $len = [Math]::Min($t.Length - $s, $m.Length + 600)
        $win = $t.Substring($s, $len)
        if ($win -match '直交' -and $win -match '(即登记|自动登记|自动落花名册|无需\s*register-session|不再需要\s*register-session|一步)') { return $true }
    }
    return $false
}

function Get-ResultObject { param([string]$Text)
    foreach ($c in @(Get-JsonObjects $Text)) {
        $names = @($c.obj.PSObject.Properties | ForEach-Object { $_.Name })
        $semantic = @($names | Where-Object {
            $_ -match '(?i)session|status|state|outcome|result|group|lineage|archive|title|pointer|prompt|parent|label|run'
        })
        if ($semantic.Count -gt 0) { return $c }
    }
    return $null
}

function Get-Field { param($Obj, [string[]]$Patterns, [int]$Depth = 1)
    # 按属性名正则取字段（顶层优先，未命中向对象型属性下探 $Depth 层）。
    if ($null -eq $Obj -or $Obj -is [string] -or $Obj -is [bool] -or $Obj -is [int] -or $Obj -is [long]) {
        return @{ present = $false; name = ''; value = $null }
    }
    $props = @()
    try { $props = @($Obj.PSObject.Properties) } catch { return @{ present = $false; name = ''; value = $null } }
    foreach ($p in $props) {
        foreach ($pat in $Patterns) {
            if ($p.Name -match $pat) { return @{ present = $true; name = $p.Name; value = $p.Value } }
        }
    }
    if ($Depth -gt 0) {
        foreach ($p in $props) {
            if ($null -eq $p.Value -or $p.Value -is [string] -or $p.Value -is [bool]) { continue }
            if ($p.Value -is [array]) { continue }
            $sub = Get-Field $p.Value $Patterns ($Depth - 1)
            if ($sub.present) { return @{ present = $true; name = "$($p.Name).$($sub.name)"; value = $sub.value } }
        }
    }
    return @{ present = $false; name = ''; value = $null }
}

function ConvertTo-Text { param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    try { return ($Value | ConvertTo-Json -Depth 6 -Compress) } catch { return [string]$Value }
}

function Get-SessionIdText { param($Obj)
    $f = Get-Field $Obj @('(?i)^(session_?id|sid)$', '(?i)^session$')
    if (-not $f.present) { return @{ present = $false; text = '' } }
    return @{ present = $true; text = (ConvertTo-Text $f.value) }
}

function Get-ParentIdText { param($Obj)
    $f = Get-Field $Obj @('(?i)parent.*(id|session)', '(?i)^parent$')
    if (-not $f.present) { return @{ present = $false; text = '' } }
    return @{ present = $true; text = (ConvertTo-Text $f.value) }
}

function Get-OutcomeText { param($Obj)
    # 归组 outcome：字符串字段，或 { state = ... } 子对象（两种形态都合法）
    $f = Get-Field $Obj @('(?i)^(grouping|groupingOutcome|lineage|lineageOutcome|outcome|group)', '(?i)group')
    if (-not $f.present) { return @{ present = $false; text = '' } }
    $v = $f.value
    if ($null -ne $v -and -not ($v -is [string]) -and -not ($v -is [bool])) {
        $sf = Get-Field $v @('(?i)^(state|outcome|status|grouping|group)$') 0
        if ($sf.present) { return @{ present = $true; text = (ConvertTo-Text $sf.value) } }
    }
    return @{ present = $true; text = (ConvertTo-Text $v) }
}

function Get-ArchiveField { param($Obj)
    $f = Get-Field $Obj @('(?i)^archive', '(?i)archive')
    if (-not $f.present) { return @{ present = $false; text = '' } }
    return @{ present = $true; text = (ConvertTo-Text $f.value) }
}

function Get-TitleText { param($Obj)
    $f = Get-Field $Obj @('(?i)^title$', '(?i)sessionTitle')
    if (-not $f.present) { return @{ present = $false; text = '' } }
    $v = $f.value
    if ($null -ne $v -and -not ($v -is [string])) {
        $sf = Get-Field $v @('(?i)^title$') 0
        if ($sf.present) { return @{ present = $true; text = (ConvertTo-Text $sf.value) } }
    }
    return @{ present = $true; text = (ConvertTo-Text $v) }
}

function Get-PointerText { param($Obj)
    $f = Get-Field $Obj @('(?i)pointer', '(?i)^message$', '(?i)prompt', '(?i)content')
    if (-not $f.present) { return @{ present = $false; text = '' } }
    return @{ present = $true; text = (ConvertTo-Text $f.value) }
}

function Get-StateText { param($Obj)
    # 结构化状态（成功/失败/复用/无会话 id 各形态）
    foreach ($pat in @('(?i)^(state|status|result|outcome|kind)$', '(?i)(state|status)')) {
        $f = Get-Field $Obj @($pat) 1
        if ($f.present) {
            $text = ConvertTo-Text $f.value
            if ($text -match '(?i)done|ok|success|reuse|existing|preset|business|prompt|unreachable|no.?session|grouped|caller|intake|optout|ungrouped|skip') {
                return @{ present = $true; text = $text; name = $f.name }
            }
            if ($pat -eq '(?i)^(state|status|result|outcome|kind)$') { return @{ present = $true; text = $text; name = $f.name } }
        }
    }
    return @{ present = $false; text = ''; name = '' }
}

# ============================================================================
# Stub endpoint (dsh /api carrier + Plus handoff) — control files under $Work
# ============================================================================
$StubPresets    = Join-Path $Work 'stub-presets.txt'     # allowed preset ids (empty file = default full list)
$StubCreateFail = Join-Path $Work 'stub-create-fail.json' # {"code","message"} -> session.create business error
$StubPromptFail = Join-Path $Work 'stub-prompt-fail.txt'  # session ids whose session.prompt MUST fail
$StubNextSid    = Join-Path $Work 'stub-next-sid.txt'     # force the next session.create id
$StubCalls      = Join-Path $Work 'stub-calls.jsonl'      # every /api call

New-Item -ItemType Directory -Path $Work -Force | Out-Null
Write-Utf8NoBom $StubPresets ''
Write-Utf8NoBom $StubPromptFail ''
$null = git init -q $Work 2>$null

$port = 0
$tcp = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
$tcp.Start(); $port = ($tcp.LocalEndpoint).Port; $tcp.Stop()

$stubJob = Start-Job -ScriptBlock {
    param($Root, $Port)
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $sidCounter = 0
    function Read-Lines { param($Path)
        if (-not (Test-Path -LiteralPath $Path)) { return @() }
        return @([System.IO.File]::ReadAllLines($Path) | Where-Object { $_.Trim() -ne '' })
    }
    function Read-FileText { param($Path)
        if (-not (Test-Path -LiteralPath $Path)) { return '' }
        return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    }
    function Log-Call { param($Root, $Method, $Payload, $Extra)
        $row = @{ at = (Get-Date).ToUniversalTime().ToString('o'); method = $Method; payload = $Payload }
        if ($null -ne $Extra) { foreach ($k in @($Extra.Keys)) { $row[$k] = $Extra[$k] } }
        [System.IO.File]::AppendAllText((Join-Path $Root 'stub-calls.jsonl'), ((ConvertTo-Json $row -Depth 10 -Compress) + "`n"), $utf8NoBom)
    }
    $defaultPresets = @('rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-planner')
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 15000
            $stream.WriteTimeout = 15000
            $headerBytes = New-Object System.Collections.Generic.List[byte]
            $b1 = 0; $b2 = 0; $b3 = 0; $b4 = 0
            while ($true) {
                $nb = $stream.ReadByte()
                if ($nb -lt 0) { throw 'eof-during-headers' }
                $headerBytes.Add([byte]$nb)
                $b1 = $b2; $b2 = $b3; $b3 = $b4; $b4 = $nb
                if ($b1 -eq 13 -and $b2 -eq 10 -and $b3 -eq 13 -and $b4 -eq 10) { break }
            }
            $headerText = [System.Text.Encoding]::ASCII.GetString($headerBytes.ToArray())
            $lines = @($headerText -split "`r`n")
            $reqParts = @(([string]$lines[0]).Split(' '))
            $verb = [string]$reqParts[0]
            $rawPath = if ($reqParts.Count -gt 1) { [string]$reqParts[1] } else { '/' }
            $headers = @{}
            foreach ($h in @($lines | Select-Object -Skip 1)) {
                if (-not $h) { continue }
                $idx = $h.IndexOf(':')
                if ($idx -gt 0) { $headers[$h.Substring(0, $idx).Trim().ToLower()] = $h.Substring($idx + 1).Trim() }
            }
            if ($headers.ContainsKey('expect') -and ([string]$headers['expect']).ToLower().Contains('100-continue')) {
                $cont = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n")
                $stream.Write($cont, 0, $cont.Length); $stream.Flush()
            }
            $bodyText = ''
            if ($headers.ContainsKey('content-length')) {
                $len = 0
                try { $len = [int]$headers['content-length'] } catch { $len = 0 }
                if ($len -gt 0) {
                    $bodyBytes = New-Object byte[] $len
                    $have = 0
                    while ($have -lt $len) {
                        $n = $stream.Read($bodyBytes, $have, $len - $have)
                        if ($n -le 0) { break }
                        $have += $n
                    }
                    $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyBytes, 0, $have)
                }
            }
            $pathOnly = $rawPath
            if ($rawPath.Contains('?')) { $pathOnly = $rawPath.Substring(0, $rawPath.IndexOf('?')) }
            $bodyJson = $null
            try { $bodyJson = $bodyText | ConvertFrom-Json } catch { }
            $jsonOut = '{"error":"not found"}'
            if ($verb -eq 'GET' -and $pathOnly -eq '/rdd-goal-tree/liveness') {
                $jsonOut = '{"session_id":"","liveness":"unknown","reason":"stub"}'
            }
            elseif ($verb -eq 'POST' -and $pathOnly -eq '/api/rdd/handoff') {
                # Plus handoff carrier — returns a conversation handle, NEVER a dsh session id
                [System.IO.File]::AppendAllText((Join-Path $Root 'stub-calls.jsonl'), ((ConvertTo-Json @{ at = (Get-Date).ToUniversalTime().ToString('o'); method = 'plus/rdd/handoff'; payload = $bodyJson } -Depth 8 -Compress) + "`n"), $utf8NoBom)
                $jsonOut = '{"conversation_id":"plus-c1","queued":false,"position":1}'
            }
            elseif ($verb -eq 'POST' -and $pathOnly.StartsWith('/api/')) {
                $method = $pathOnly.Substring(5)
                $params = if ($bodyJson -and $bodyJson.payload) { $bodyJson.payload } else { $bodyJson }
                $ok = $true; $code = $null; $message = $null
                $value = @{}
                switch ($method) {
                    'agentPreset.list' {
                        $custom = @(Read-Lines (Join-Path $Root 'stub-presets.txt'))
                        $ids = if ($custom.Count -gt 0) { $custom } else { $defaultPresets }
                        $value = @{ presets = @($ids | ForEach-Object { @{ id = $_ } }) }
                    }
                    'workspace.create' { $value = @{ workspace = @{ workspaceId = 'stub-ws-1' } } }
                    'session.create' {
                        $failPath = Join-Path $Root 'stub-create-fail.json'
                        if ((Test-Path -LiteralPath $failPath) -and ((Read-FileText $failPath).Trim() -ne '')) {
                            $inject = (Read-FileText $failPath) | ConvertFrom-Json
                            $ok = $false
                            $code = [string]$inject.code
                            $message = [string]$inject.message
                            $value = @{}
                        }
                        else {
                            $forced = ''
                            $forcePath = Join-Path $Root 'stub-next-sid.txt'
                            if (Test-Path -LiteralPath $forcePath) { $forced = (Read-FileText $forcePath).Trim() }
                            if ($forced) { $sid = $forced } else { $script:sidCounter++; $sid = "stub-s$($script:sidCounter)" }
                            $value = @{ sessionId = $sid }
                        }
                    }
                    'session.rename' { $value = @{ title = [string]$params.title } }
                    'session.setBadges' { $value = @{} }
                    'session.prompt' {
                        $target = if ($params -and $params.sessionId) { [string]$params.sessionId } else { '' }
                        $failSet = @(Read-Lines (Join-Path $Root 'stub-prompt-fail.txt'))
                        if ($target -and ($failSet -contains $target)) {
                            $ok = $false; $code = 'STUB_PROMPT_FAILED'; $message = 'stub injected session.prompt failure'
                        }
                        $value = @{}
                    }
                    default { $value = @{} }
                }
                $extra = $null
                if ($method -eq 'session.create' -and $ok) { $extra = @{ assigned_sid = $value['sessionId'] } }
                Log-Call $Root $method $params $extra
                if ($ok) { $jsonOut = ConvertTo-Json @{ result = @{ ok = $true; value = $value } } -Depth 10 -Compress }
                else { $jsonOut = ConvertTo-Json @{ result = @{ ok = $false; error = @{ code = $code; message = $message } } } -Depth 10 -Compress }
            }
            $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$jsonOut)
            $head = "HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
            $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
            $stream.Write($hb, 0, $hb.Length)
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()
        }
        catch { }
        finally { try { $client.Close() } catch { } }
    }
} -ArgumentList $Work, $port

# stub helpers (parent side)
function Read-StubCalls {
    $rows = @()
    if (-not (Test-Path -LiteralPath $StubCalls -PathType Leaf)) { return ,$rows }
    foreach ($l in @([System.IO.File]::ReadAllLines($StubCalls) | Where-Object { $_.Trim() -ne '' })) {
        try { $rows += ,($l | ConvertFrom-Json) } catch { }
    }
    return ,$rows
}
function Get-StubCreateSids { @((Read-StubCalls) | Where-Object { $_.method -eq 'session.create' } | ForEach-Object { [string]$_.assigned_sid }) }
function Get-StubCreateCount { @(Get-StubCreateSids).Count }
function Get-StubLastRenameTitle {
    $t = ''
    foreach ($r in (Read-StubCalls)) { if ($r.method -eq 'session.rename' -and $r.payload -and $r.payload.title) { $t = [string]$r.payload.title } }
    return $t
}
function Set-StubPresets { param([string[]]$Ids) Write-Utf8NoBom $StubPresets (($Ids | Where-Object { $_ }) -join "`n") }
function Clear-StubControls {
    Write-Utf8NoBom $StubCreateFail ''
    Write-Utf8NoBom $StubPromptFail ''
    if (Test-Path -LiteralPath $StubNextSid) { Remove-Item -LiteralPath $StubNextSid -Force }
    Set-StubPresets @()
}

# ============================================================================
# fixture helpers
# ============================================================================
$Script:CriteriaBlock = "## 整体验收判据`n`n| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |`n|---|------|------|------|`n| 1 | 端到端跑通完整场景 | demo 实证 | 需求 1 |`n"

function New-Archive { param([string]$Name, [string]$OwnerRole = 'DEV')
    $archDir = Join-Path $Work (".rdd/changes/archive/$Name")
    New-Item -ItemType Directory -Path (Join-Path $archDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir 'requirements/overview.md') ("# $Name`n`ndirect-handoff-registration 测试归档 $Name。`n`n$($Script:CriteriaBlock)")
    Write-Utf8NoBom (Join-Path $archDir 'requirements/t1.md') "# $Name 需求 1`n`n- **描述**：direct-handoff-registration 测试需求 $Name`n- **验收标准**：见 overview.md`n"
    $tf = Join-Path $Work ("$Name-init.json")
    Write-Utf8NoBom $tf ('[{"title":"' + $Name + '","requirement":"requirements/t1.md","currentOwners":["' + $OwnerRole + '"],"designDocs":[]}]')
    $r = Invoke-Flow @('-Command', 'init', '-Archive', ".rdd/changes/archive/$Name", '-TasksFile', ("$Name-init.json"))
    if ($null -eq $r.json -or $r.json.success -ne $true) { throw "init failed for $Name : $($r.raw)" }
    return $archDir
}

function Write-TestPlan { param([string]$Path, [int]$TaskId = 1)
    $ap = @{ criteria_items = @('smoke: core flow works'); slice = 'runnable single-command slice'; criteria_ref = 'requirements/overview.md#整体验收判据' }
    $stage = @{ id = 'S1'; goal = 'stage S1 目标'; milestone = 'stage S1 里程碑'; task_ids = @($TaskId); batches = @(, @($TaskId)); acceptance_point = $ap }
    $plan = [ordered]@{ planned_at = '2026-12-10T00:00:00Z'; planner = 'test'; stages = @(, $stage); risks = @() }
    Write-Utf8NoBom $Path ($plan | ConvertTo-Json -Depth 8)
    return $Path
}

function New-ActiveRun { param([string]$ArchiveName, [string]$PlannerSid, [string]$OwnerRole = 'DEV')
    # 真实活跃 run（promulgate，非手写 bridge.json）：写入 state/planner.json、
    # planner-lease.json、花名册 planner 行 —— start-role 判定「已知 run」的全部面。
    $env:DSH_SESSION_ID = $PlannerSid
    $arch = New-Archive $ArchiveName $OwnerRole
    $pf = Write-TestPlan (Join-Path $Work ("$ArchiveName-plan.json")) 1
    $r = Invoke-Bridge @('-Command', 'promulgate', '-TaskJson', (Join-Path $arch 'task.json'), '-PlanFile', $pf, '-NoPush', '-Shape', 'legacy')
    if ($null -eq $r.json -or $r.json.success -ne $true) { throw "promulgate failed for $ArchiveName : $($r.raw)" }
    return @{ run_id = [string]$r.json.data.run_id; archive = $arch; archive_name = $ArchiveName }
}

function Get-RunDir { param([string]$RunId) Join-Path $Work (".rdd/goal-trees/$RunId") }
function Get-RosterPathOf { param([string]$RunId) Join-Path (Get-RunDir $RunId) 'sessions.json' }
function Read-RosterSessions { param([string]$RunId)
    $p = Get-RosterPathOf $RunId
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return @() }
    $o = Read-Utf8 $p | ConvertFrom-Json
    if ($null -eq $o -or $null -eq $o.sessions) { return @() }
    return @($o.sessions)
}
function Get-RosterRow { param([string]$RunId, [string]$SessionId)
    foreach ($s in (Read-RosterSessions $RunId)) {
        if ($null -ne $s -and [string]$s.session_id -eq $SessionId) { return $s }
    }
    return $null
}
function Get-RosterSnapshot { param([string]$RunId) Read-Utf8 (Get-RosterPathOf $RunId) }
function Restore-RosterSnapshot { param([string]$RunId, [string]$Text)
    $p = Get-RosterPathOf $RunId
    if ($null -eq $Text -or $Text -eq '') { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force } }
    else { Write-Utf8NoBom $p $Text }
}

# ============================================================================
# environment isolation + stub bring-up
# ============================================================================
$savedWebUrl = $env:DSH_WEB_URL
$savedSessionId = $env:DSH_SESSION_ID
$savedRuntime = $env:RDD_RUNTIME
$env:DSH_WEB_URL = "http://127.0.0.1:$port"
$env:DSH_SESSION_ID = 'sess-fixture-planner'
Remove-Item Env:\RDD_RUNTIME -ErrorAction SilentlyContinue

# a definitely-closed port (for the unreachable leg)
$deadListener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
$deadListener.Start(); $deadPort = ($deadListener.LocalEndpoint).Port; $deadListener.Stop()

Push-Location $Work
$stubUp = $false
try {
    foreach ($try in 1..60) {
        try {
            $null = [System.Net.WebRequest]::Create("http://127.0.0.1:$port/rdd-goal-tree/liveness?session_id=ping").GetResponse()
            $stubUp = $true
            break
        }
        catch { Start-Sleep -Milliseconds 250 }
    }
    Assert-True $stubUp 'DHR-T0 stub dsh endpoint up (liveness + /api receiver + Plus carrier)' "port $port"

    # ========================================================================
    # 适配层出厂自检（防「实现落地后适配层取不到数」的假红，以及「人类可读行被
    # 误当 JSON」的假绿）：合成两种键名风格，六项语义都必须解析出来。
    # ========================================================================
    $shapeA = '{"at":"2026-12-10T00:00:00Z","sessionId":"s-a","parentSessionId":null,"grouping":{"outcome":"grouped","archive":"arch-a"},"archive":"arch-a","title":"T-a","pointerMessage":"请处理 arch-a 下的需求。"}'
    $shapeB = '[i] rdd-result: {"session_id":"s-b","parent_session_id":"p-b","lineage_outcome":"caller","archive_name":"arch-b","title":"T-b","pointer":"请处理 arch-b 下的需求。","status":"done"}'
    foreach ($shape in @(@{ text = $shapeA; sid = 's-a'; title = 'T-a'; arch = 'arch-a' }, @{ text = $shapeB; sid = 's-b'; title = 'T-b'; arch = 'arch-b' })) {
        $mrSelf = Get-ResultObject $shape.text
        $tag = if ($shape.sid -eq 's-a') { 'camelCase' } else { '标记前缀+snake_case' }
        if ($null -eq $mrSelf) {
            Assert-True $false ('DHR-T3 适配层自检：合成结果行可被识别（' + $tag + '）') $shape.text
            continue
        }
        $sidS = Get-SessionIdText $mrSelf.obj
        $parS = Get-ParentIdText $mrSelf.obj
        $outS = Get-OutcomeText $mrSelf.obj
        $archS = Get-ArchiveField $mrSelf.obj
        $titleS = Get-TitleText $mrSelf.obj
        $ptrS = Get-PointerText $mrSelf.obj
        Assert-True ($sidS.text -eq $shape.sid) ('DHR-T3a 适配层自检：sessionId 解析（' + $tag + '）') ("got=$($sidS.text)")
        Assert-True ($parS.present) ('DHR-T3b 适配层自检：parentSessionId 字段存在（' + $tag + '）') ''
        # 2026-12-15 M-B: same enum mirror as DHR-101e — keep planner in sync so the
        # two assertions cannot drift apart (synthetic samples stay grouped/caller).
        Assert-True ($outS.present -and $outS.text -match '(?i)grouped|planner|caller|intake|optout|ungrouped') ('DHR-T3c 适配层自检：归组 outcome 解析（' + $tag + '）') ("got=$($outS.text)")
        Assert-True ($archS.text -match $shape.arch) ('DHR-T3d 适配层自检：归档名解析（' + $tag + '）') ("got=$($archS.text)")
        Assert-True ($titleS.text -eq $shape.title) ('DHR-T3e 适配层自检：标题解析（' + $tag + '）') ("got=$($titleS.text)")
        Assert-True ($ptrS.text -match $shape.arch) ('DHR-T3f 适配层自检：指针消息解析（' + $tag + '）') ("got=$($ptrS.text)")
        Assert-True ($null -ne $mrSelf.json -or $mrSelf.line.IndexOf('{') -ge 0) ('DHR-T3g 适配层自检：结果行片段可直接 ConvertFrom-Json（' + $tag + '）') ''
    }
    $humanOnly = "[+] 已在 dsh 内为 DEV 创建会话（preset: rdd-dev, sessionId: sess-human）`n[i] 指针消息: 请处理 arch-a 下的需求。"
    Assert-True ($null -eq (Get-ResultObject $humanOnly)) 'DHR-T3h 适配层自检：纯人类可读行不被误判为机器可读结果（防假绿）' ''
    $failShape = '{"status":"preset-missing","preset":"rdd-dev","sessionId":null}'
    $mrFail = Get-ResultObject $failShape
    $stFail = if ($null -ne $mrFail) { Get-StateText $mrFail.obj } else { @{ text = ''; present = $false } }
    Assert-True ($stFail.present -and $stFail.text -match '(?i)preset') 'DHR-T3i 适配层自检：失败状态行可解析（preset-missing）' ("got=$($stFail.text)")
    Assert-True (Test-OneStepRecipe '直交配方：start-role 成功即登记入花名册，无需 register-session。register-session 仅作补登记/兜底（守卫：拒绝自登记）。') 'DHR-T3j 门自检：一步配方文本被判定为已更新' ''
    Assert-True (-not (Test-OneStepRecipe '写 brief 文件 → start-role -DryRun 验指针 → 实发 -Handoff <brief> → register-session 登入花名册')) 'DHR-T3k 门自检：旧两步配方不被误判为已更新（防假绿）' ''
    Assert-True (-not (Test-OneStepRecipe '这是一步到位的做法，与直交无关的其它句子里出现了自动登记四个字')) 'DHR-T3l 门自检：无关句子里的「一步/自动登记」不触发一步配方判定（缺 start-role 锚）' ''
    Assert-True (Test-Near 'aa register-session bb 补登记 cc' 'register-session' '补登记' 20) 'DHR-T3m 门自检：窗口内邻近匹配命中' ''
    Assert-True (-not (Test-Near 'register-session' 'register-session' '补登记' 5)) 'DHR-T3n 门自检：窗口外不误命中' ''

    # ========================================================================
    # 探针 A：机器可读结果行（AC-1 的准入探测；同时是 AC-6 人类可读行的实断言）
    # ========================================================================
    $archA1 = New-Archive 'dhr-a1'
    $env:DSH_SESSION_ID = 'sess-fixture-planner'
    $r = Invoke-Start @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', (Join-Path $archA1 'task.json'), '-Project', $Work)
    $probeA = $r
    $mr = Get-ResultObject $r.out
    $capOutput = ($null -ne $mr)
    $capReason = '待 DEV 交付：start-role 尚无机器可读结果行（AC-1）'
    $sidA1 = ''
    $createdA1 = @(Get-StubCreateSids)
    if ($createdA1.Count -gt 0) { $sidA1 = $createdA1[-1] }

    # ----- DHR-101 / AC-1 成功路径机器可读结果 -----
    if (-not $capOutput) {
        Record-Skip 'DHR-101 AC-1 成功路径：一行可 ConvertFrom-Json 的会话结果（sessionId/parent/outcome/归档/标题/指针）' $capReason
    }
    else {
        Assert-True ($r.exit -eq 0) 'DHR-101a AC-1 结果行伴随 exit 0（成功路径）' ("exit=$($r.exit)")
        $direct = $null
        try { $direct = $mr.json | ConvertFrom-Json } catch { $direct = $null }
        Assert-True ($null -ne $direct) 'DHR-101b AC-1 该行可被 ConvertFrom-Json 直接解析（不预处理）' $mr.line
        $sidF = Get-SessionIdText $mr.obj
        Assert-True ($sidF.present -and $sidF.text -ne '' -and ($sidA1 -eq '' -or $sidF.text -eq $sidA1)) 'DHR-101c AC-1 结果含 sessionId 且等于本次创建的会话 id' "field=$($sidF.text) created=$sidA1"
        $parF = Get-ParentIdText $mr.obj
        Assert-True ($parF.present) 'DHR-101d AC-1 结果含 parentSessionId 字段（值可为空=未分组）' ("field=$($parF.text)")
        $outF = Get-OutcomeText $mr.obj
        # 2026-12-15 M-A (S1 第 4 轮审查 advisory): planner 是 #1 新增的 outcome 值
        # （规划者发起的直交），#2 的结果行直接透传该枚举 —— 枚举镜像必须同步。
        Assert-True ($outF.present -and $outF.text -match '(?i)grouped|planner|caller|intake|optout|ungrouped') 'DHR-101e AC-1 结果含归组 outcome（grouped/planner/caller/intake/optout/ungrouped）' ("field=$($outF.text)")
        $archF = Get-ArchiveField $mr.obj
        Assert-True ($archF.present -and $archF.text -match 'dhr-a1') 'DHR-101f AC-1 结果含归档名' ("field=$($archF.text)")
        $titleF = Get-TitleText $mr.obj
        $pinnedTitle = Get-StubLastRenameTitle
        Assert-True ($titleF.present -and $titleF.text -ne '' -and ($pinnedTitle -eq '' -or $titleF.text.Contains($pinnedTitle))) 'DHR-101g AC-1 结果含标题（= 本次 session.rename 钉住的标题）' ("field=$($titleF.text) pinned=$pinnedTitle")
        $ptrF = Get-PointerText $mr.obj
        Assert-True ($ptrF.present -and $ptrF.text -match 'dhr-a1') 'DHR-101h AC-1 结果含指针消息（含归档路径）' ("field=$($ptrF.text)")
    }

    # ----- DHR-102 / AC-6 人类可读行不删减（实断言：现在就绿，且实现落地后不得回退）-----
    Assert-True ($r.out -match '\[\+\] 已在 dsh 内为 DEV 创建会话' -and $r.out -match 'sessionId: ') 'DHR-102a AC-6 成功路径 [+] 创建会话行保留（含 sessionId）' $r.out
    Assert-True ($r.out -match '\[i\] 指针消息:') 'DHR-102b AC-6 指针消息 [i] 行保留' $r.out
    Assert-True ($r.out -match '\[i\] 新会话已出现在 Web GUI 侧栏') 'DHR-102c AC-6 侧栏指引 [i] 行保留' $r.out
    Assert-True ($r.out -match '\[i\] 会话血统:') 'DHR-102d AC-6 归组叙述 [i] 行保留' $r.out

    # ========================================================================
    # DHR-103 / AC-1 复用形态（-ExistingSessionId）结构化状态
    # ========================================================================
    $archExisting = New-Archive 'dhr-existing'
    $createsBefore = Get-StubCreateCount
    $r = Invoke-Start @('-Role', 'QA', '-TaskId', '1', '-TaskJson', (Join-Path $archExisting 'task.json'), '-Project', $Work, '-ExistingSessionId', 'sess-existing-1')
    $mr = Get-ResultObject $r.out
    if ($null -eq $mr) {
        Record-Skip 'DHR-103 AC-1 复用形态：-ExistingSessionId 的结构化状态（复用标记 + sessionId）' $capReason
    }
    else {
        $sidF = Get-SessionIdText $mr.obj
        $stF = Get-StateText $mr.obj
        Assert-True ($r.exit -eq 0) 'DHR-103a AC-1 复用形态 exit 0' ("exit=$($r.exit)")
        Assert-True ($sidF.present -and $sidF.text -eq 'sess-existing-1') 'DHR-103b AC-1 复用形态 sessionId = 被复用会话 id' ("field=$($sidF.text)")
        $reuseFlag = Get-Field $mr.obj @('(?i)reus') 1
        $reuseText = (ConvertTo-Text $stF.text) + ' ' + (ConvertTo-Text $reuseFlag.value)
        Assert-True ($reuseText -match '(?i)reus|existing|done|ok|success') 'DHR-103c AC-1 复用形态有对应结构化状态（复用/成功标记）' ("state=$($stF.text) reuse=$($reuseFlag.value)")
        Assert-True ((Get-StubCreateCount) -eq $createsBefore) 'DHR-103d AC-1 复用形态零 session.create（结构状态对得上真实路径）' ("before=$createsBefore after=$((Get-StubCreateCount))")
    }
    Assert-True ($r.out -match '\[\+\] 已向角色 QA 的既有会话投递指针') 'DHR-103e AC-6 复用路径 [+] 投递行保留' $r.out

    # ========================================================================
    # DHR-110..113 / AC-1 失败路径结构化状态（每种失败对应一个结构化状态）
    # ========================================================================
    $archFail = New-Archive 'dhr-fail'

    # --- preset-missing ---
    Set-StubPresets @('rdd-pm', 'rdd-cto', 'rdd-qa')
    $r = Invoke-Start @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', (Join-Path $archFail 'task.json'), '-Project', $Work)
    $mr = Get-ResultObject $r.out
    if ($null -eq $mr) { Record-Skip 'DHR-110 AC-1 失败路径 preset-missing 的结构化状态' $capReason }
    else {
        $stF = Get-StateText $mr.obj
        Assert-True ($r.exit -ne 0 -and $stF.text -match '(?i)preset') 'DHR-110a AC-1 preset-missing → 结构化状态（preset）且 exit≠0' ("exit=$($r.exit) state=$($stF.text)")
        Assert-True ($r.out -match '目标角色 preset 不存在') 'DHR-110b AC-6 preset-missing 人类可读错误行保留' $r.out
    }
    Clear-StubControls

    # --- business ---
    Write-Utf8NoBom $StubCreateFail '{"code":"STUB_BUSINESS_FAIL","message":"stub injected session.create business error"}'
    $r = Invoke-Start @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', (Join-Path $archFail 'task.json'), '-Project', $Work)
    $mr = Get-ResultObject $r.out
    if ($null -eq $mr) { Record-Skip 'DHR-111 AC-1 失败路径 business 的结构化状态（含错误码）' $capReason }
    else {
        $stF = Get-StateText $mr.obj
        $codeF = Get-Field $mr.obj @('(?i)^code$', '(?i)error') 1
        $blob = (ConvertTo-Text $mr.obj)
        Assert-True ($r.exit -ne 0 -and $stF.text -match '(?i)business|error|fail') 'DHR-111a AC-1 business → 结构化失败状态且 exit≠0' ("exit=$($r.exit) state=$($stF.text)")
        Assert-True ($blob -match 'STUB_BUSINESS_FAIL') 'DHR-111b AC-1 business 状态携带引擎错误码' ("code=$($codeF.value) blob=$blob")
        Assert-True ($r.out -match 'dsh 交接失败（业务错误') 'DHR-111c AC-6 business 人类可读错误行保留' $r.out
    }
    Clear-StubControls

    # --- prompt-failed ---
    Write-Utf8NoBom $StubNextSid 'stub-forced-prompt-fail'
    Write-Utf8NoBom $StubPromptFail 'stub-forced-prompt-fail'
    $r = Invoke-Start @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', (Join-Path $archFail 'task.json'), '-Project', $Work)
    $mr = Get-ResultObject $r.out
    if ($null -eq $mr) { Record-Skip 'DHR-112 AC-1 失败路径 prompt-failed 的结构化状态（含已创建会话 id）' $capReason }
    else {
        $stF = Get-StateText $mr.obj
        $sidF = Get-SessionIdText $mr.obj
        Assert-True ($r.exit -ne 0 -and $stF.text -match '(?i)prompt') 'DHR-112a AC-1 prompt-failed → 结构化状态（prompt）且 exit≠0' ("exit=$($r.exit) state=$($stF.text)")
        Assert-True ($sidF.text -eq 'stub-forced-prompt-fail') 'DHR-112b AC-1 prompt-failed 状态携带已创建会话 id' ("field=$($sidF.text)")
        Assert-True ($r.out -match '会话已创建（stub-forced-prompt-fail）但指针消息发送失败') 'DHR-112c AC-6 prompt-failed 人类可读错误行保留' $r.out
    }
    Clear-StubControls

    # --- unreachable ---
    $r = Invoke-Start @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', (Join-Path $archFail 'task.json'), '-Project', $Work, '-DshUrl', "http://127.0.0.1:$deadPort")
    $mr = Get-ResultObject $r.out
    if ($null -eq $mr) { Record-Skip 'DHR-113 AC-1 失败路径 unreachable 的结构化状态' $capReason }
    else {
        $stF = Get-StateText $mr.obj
        Assert-True ($r.exit -ne 0 -and $stF.text -match '(?i)unreachable|connect|network') 'DHR-113a AC-1 unreachable → 结构化状态且 exit≠0' ("exit=$($r.exit) state=$($stF.text)")
        Assert-True ($r.out -match 'dsh 服务不可达') 'DHR-113b AC-6 unreachable 人类可读错误行保留' $r.out
    }

    # --- Plus backend: no dsh session id (edge) ---
    $env:RDD_RUNTIME = 'app'
    $r = Invoke-Start @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', (Join-Path $archFail 'task.json'), '-Project', $Work, '-EmployeeId', 'emp-1', '-PlusUrl', "http://127.0.0.1:$port")
    $env:RDD_RUNTIME = ''
    Remove-Item Env:\RDD_RUNTIME -ErrorAction SilentlyContinue
    $mr = Get-ResultObject $r.out
    if ($null -eq $mr) { Record-Skip 'DHR-114 AC-1 边界：Plus/CLI 后端无 dsh 会话 id → 「无会话 id」状态、不报错' $capReason }
    else {
        $sidF = Get-SessionIdText $mr.obj
        $stF = Get-StateText $mr.obj
        Assert-True ($r.exit -eq 0) 'DHR-114a AC-1 Plus 后端无会话 id 时 exit 0（不报错）' ("exit=$($r.exit)")
        Assert-True ((-not $sidF.present) -or ($sidF.text -eq '') -or ($sidF.text -match '(?i)none|null|no.?session|-')) 'DHR-114b AC-1 无 dsh 会话 id：sessionId 为空/无会话 id 状态' ("field=$($sidF.text) state=$($stF.text)")
        Assert-True ($r.out -match '\[\+\] 已在 Plus 内为 DEV 开启对话') 'DHR-114c AC-6 Plus 后端成功行保留' $r.out
    }

    # ========================================================================
    # 活跃 run 夹具（真实 promulgate）—— AC-2/3/4/5 的共同底座
    # ========================================================================
    $plannerSid = 'sess-run-planner-1'
    $runInfo = New-ActiveRun 'dhr-run' $plannerSid 'DEV'
    $runId = [string]$runInfo.run_id
    $bridgePath = Join-Path (Get-RunDir $runId) 'bridge.json'
    Assert-True (Test-Path -LiteralPath $bridgePath -PathType Leaf) 'DHR-T1 夹具：活跃 run 已建立（bridge.json）' $runId
    Assert-True ($null -ne (Get-RosterRow $runId $plannerSid)) 'DHR-T2 夹具：花名册已有 planner 行（promulgate 自登记）' (($runId))

    # 直交 brief 文件（树外直交形态的交接包）
    $briefRel = 'brief-dhr-run.md'
    Write-Utf8NoBom (Join-Path $Work $briefRel) "# 直交任务`n`n修一下 dhr-run 的某处行为。`n"

    # ---- 能力探测一：自登记守卫（AC-3）----
    $rosterSnap = Get-RosterSnapshot $runId
    $env:DSH_SESSION_ID = $plannerSid
    $r = Invoke-Bridge @('-Command', 'register-session', '-RunId', $runId, '-SessionId', $plannerSid, '-Role', 'DEV', '-Label', 'self-registration-probe')
    $capSelfGuard = $false
    $selfErrCode = ''
    if ($null -ne $r.json -and $r.json.success -eq $false -and [string]$r.json.error.code -ne '') {
        $selfErrCode = [string]$r.json.error.code
        $legacy = @('MISSING_SESSION_ID', 'SESSION_ID_INVALID', 'ROLE_INVALID', 'LABEL_REQUIRED', 'ROSTER_WRITE_FAILED', 'RUN_NOT_FOUND', 'INVALID_RUN_ID', 'MISSING_RUN_ID')
        if ($legacy -notcontains $selfErrCode) { $capSelfGuard = $true }
    }
    Restore-RosterSnapshot $runId $rosterSnap
    $selfReason = '待 DEV 交付：register-session 尚不拒绝「把本会话登记成工人」（AC-3）'

    # ----- DHR-130 / AC-3 自登记守卫 -----
    if (-not $capSelfGuard) {
        Record-Skip 'DHR-130 AC-3 自登记守卫：-SessionId == DSH_SESSION_ID 且工人角色 → 拒绝 + 错误码 + 指向 start-role 新会话 id' $selfReason
    }
    else {
        $msg = [string]$r.json.error.message
        Assert-True ($r.exit -ne 0) 'DHR-130a AC-3 自登记被拒（exit≠0）' ("exit=$($r.exit) code=$selfErrCode")
        Assert-True ($selfErrCode -ne '' -and $selfErrCode -match '(?i)self|planner|own|session') 'DHR-130b AC-3 错误码明确（自登记专用码）' ("code=$selfErrCode")
        Assert-True ($msg -match '(?i)start-role' -or $msg -match '新会话 id') 'DHR-130c AC-3 错误信息指向 start-role 结果中的新会话 id' $msg
        $row = Get-RosterRow $runId $plannerSid
        Assert-True ($null -ne $row -and [string]$row.role -eq 'PLANNER') 'DHR-130d AC-3 被拒后花名册 PLANNER 行原样（未被改写）' ("role=$($row.role)")
    }

    # ----- DHR-131 / AC-3 反向对照：非本会话 id 正常登记（不过度拦截）-----
    $env:DSH_SESSION_ID = $plannerSid
    $r = Invoke-Bridge @('-Command', 'register-session', '-RunId', $runId, '-SessionId', 'sess-direct-ok', '-Role', 'DEV', '-Label', 'legit-direct')
    Assert-True ($null -ne $r.json -and $r.json.success -eq $true) 'DHR-131 AC-3 反向对照：其他会话 id 的直交登记照常成功（守卫不过度拦截）' $r.raw
    $okRow = Get-RosterRow $runId 'sess-direct-ok'
    Assert-True ($null -ne $okRow -and [string]$okRow.role -eq 'DEV' -and [string]$okRow.source -eq 'direct') 'DHR-131b AC-3 反向对照：合法行 source=direct、role 正确' ("row=$(ConvertTo-Json $okRow -Depth 4 -Compress)")
    Restore-RosterSnapshot $runId $rosterSnap

    # ---- 能力探测二：PLANNER 角色覆盖守卫（AC-4）----
    # 独立 run：先释放租约，否则从其他会话调用 register-session 会先撞 LEASE_HELD
    # （那是租约门，不是本需求的角色覆盖守卫——探测必须把两道门分开）。
    $guardPlannerSid = 'sess-guard-planner'
    $guardRun = New-ActiveRun 'dhr-guard' $guardPlannerSid 'DEV'
    $guardRunId = [string]$guardRun.run_id
    $guardSnap = Get-RosterSnapshot $guardRunId
    $env:DSH_SESSION_ID = $guardPlannerSid
    $null = Invoke-Bridge @('-Command', 'lease', '-RunId', $guardRunId, '-Release')
    $env:DSH_SESSION_ID = 'sess-other-agent'
    $r = Invoke-Bridge @('-Command', 'register-session', '-RunId', $guardRunId, '-SessionId', $guardPlannerSid, '-Role', 'DEV', '-Label', 'planner-overwrite-probe')
    $capPlannerGuard = $false
    $plannerErrCode = ''
    if ($null -ne $r.json -and $r.json.success -eq $false -and [string]$r.json.error.code -ne '') {
        $plannerErrCode = [string]$r.json.error.code
        $legacy2 = @('MISSING_SESSION_ID', 'SESSION_ID_INVALID', 'ROLE_INVALID', 'LABEL_REQUIRED', 'ROSTER_WRITE_FAILED', 'RUN_NOT_FOUND', 'INVALID_RUN_ID', 'MISSING_RUN_ID', 'LEASE_HELD')
        if ($legacy2 -notcontains $plannerErrCode) { $capPlannerGuard = $true }
    }
    Restore-RosterSnapshot $guardRunId $guardSnap
    $plannerReason = '待 DEV 交付：登记尚不拦截「把 PLANNER 条目覆盖成工人角色」（AC-4）'

    # ----- DHR-140 / AC-4 角色覆盖守卫 -----
    if (-not $capPlannerGuard) {
        Record-Skip 'DHR-140 AC-4 角色覆盖守卫：PLANNER 条目不得被改写成工人角色（错误码明确）' $plannerReason
    }
    else {
        $msg = [string]$r.json.error.message
        Assert-True ($r.exit -ne 0) 'DHR-140a AC-4 覆盖 PLANNER 条目被拒（exit≠0）' ("exit=$($r.exit) code=$plannerErrCode")
        Assert-True ($plannerErrCode -ne '' -and $plannerErrCode -match '(?i)planner|role|overwrite|guard') 'DHR-140b AC-4 错误码明确' ("code=$plannerErrCode")
        Assert-True ($msg -match '(?i)-Force' -or $msg -match '强制') 'DHR-140c AC-4 错误信息给出 -Force 显式覆盖出口' $msg
        $row = Get-RosterRow $guardRunId $guardPlannerSid
        Assert-True ($null -ne $row -and [string]$row.role -eq 'PLANNER') 'DHR-140d AC-4 被拒后 PLANNER 行保持不变' ("role=$($row.role)")
    }

    # ----- DHR-141 / AC-4 -Force 显式覆盖 -----
    $env:DSH_SESSION_ID = 'sess-other-agent'
    $r = Invoke-Bridge @('-Command', 'register-session', '-RunId', $guardRunId, '-SessionId', $guardPlannerSid, '-Role', 'DEV', '-Label', 'planner-overwrite-forced', '-Force')
    if (-not $capPlannerGuard) {
        Record-Skip 'DHR-141 AC-4 -Force 显式覆盖：显式 -Force 时允许改写 PLANNER 条目' $plannerReason
    }
    else {
        $row = Get-RosterRow $guardRunId $guardPlannerSid
        Assert-True ($null -ne $r.json -and $r.json.success -eq $true) 'DHR-141a AC-4 -Force 后登记成功（显式覆盖出口）' $r.raw
        Assert-True ($null -ne $row -and [string]$row.role -eq 'DEV') 'DHR-141b AC-4 -Force 后角色确为工人（覆盖生效）' ("role=$($row.role)")
    }
    Restore-RosterSnapshot $guardRunId $guardSnap

    # ========================================================================
    # AC-2 派发即登记（规划者持活跃 run 时树外直交）
    # ========================================================================
    $env:DSH_SESSION_ID = $plannerSid
    $createsBefore = Get-StubCreateCount
    $r = Invoke-Start @('-Role', 'DEV', '-Handoff', $briefRel, '-SessionLabel', 'offtree-fix', '-Project', $Work)
    $newSid = ''
    $allSids = @(Get-StubCreateSids)
    if (@($allSids).Count -gt $createsBefore) { $newSid = $allSids[-1] }
    $rosterRows = @(Read-RosterSessions $runId)
    $autoRow = $null
    if ($newSid -ne '') { $autoRow = Get-RosterRow $runId $newSid }
    $capAutoRegister = ($null -ne $autoRow)
    $autoReason = '待 DEV 交付：start-role 尚不自动落花名册（AC-2 派发即登记）'

    # ----- DHR-120 / AC-2 树外直交即登记 -----
    if (-not $capAutoRegister) {
        Record-Skip 'DHR-120 AC-2 派发即登记：规划者持活跃 run 树外直交 → 花名册自动新增 source=direct 条目' $autoReason
    }
    else {
        Assert-True ($r.exit -eq 0) 'DHR-120a AC-2 树外直交 exit 0' ("exit=$($r.exit)")
        Assert-True ($newSid -ne '' -and [string]$autoRow.session_id -eq $newSid) 'DHR-120b AC-2 花名册行 session_id = 本次新建会话' ("sid=$newSid")
        Assert-True ([string]$autoRow.role -eq 'DEV') 'DHR-120c AC-2 花名册行 role 正确（工人角色）' ("role=$($autoRow.role)")
        Assert-True ([string]$autoRow.source -eq 'direct') 'DHR-120d AC-2 花名册行 source=direct' ("source=$($autoRow.source)")
        $labelBlob = ([string]$autoRow.label) + ' ' + ([string]$autoRow.title)
        Assert-True ($labelBlob -match 'offtree-fix') 'DHR-120e AC-2 花名册行带 label/title（-SessionLabel 透传）' $labelBlob
        Assert-True (@($rosterRows).Count -eq 2) 'DHR-120f AC-2 花名册仅新增一行（planner + 直交），零人工 register-session' ("rows=$(@($rosterRows).Count)")
    }

    # ----- DHR-121 / AC-2 同会话再登记为更新而非堆行（幂等）-----
    Write-Utf8NoBom $StubNextSid $newSid
    $env:DSH_SESSION_ID = $plannerSid
    $r2 = Invoke-Start @('-Role', 'DEV', '-Handoff', $briefRel, '-SessionLabel', 'offtree-fix-2', '-Project', $Work)
    if (-not $capAutoRegister) {
        Record-Skip 'DHR-121 AC-2 幂等：同一会话 id 再登记 → 更新行而非新增行' $autoReason
    }
    else {
        $rowsAfter = @(Read-RosterSessions $runId)
        $row2 = Get-RosterRow $runId $newSid
        Assert-True (@($rowsAfter).Count -eq @($rosterRows).Count) 'DHR-121a AC-2 重复登记不膨胀花名册（按 session_id 更新）' ("before=$(@($rosterRows).Count) after=$(@($rowsAfter).Count)")
        Assert-True ($null -ne $row2 -and [string]$row2.role -eq 'DEV') 'DHR-121b AC-2 更新后行仍在且角色正确' ("role=$($row2.role)")
    }
    if (Test-Path -LiteralPath $StubNextSid) { Remove-Item -LiteralPath $StubNextSid -Force }

    # ----- DHR-122 / AC-2 有锚直交同样即登记 -----
    $env:DSH_SESSION_ID = $plannerSid
    $createsBefore2 = Get-StubCreateCount
    $r = Invoke-Start @('-Role', 'QA', '-Handoff', $briefRel, '-TaskJson', (Join-Path $runInfo.archive 'task.json'), '-SessionLabel', 'offtree-anchored', '-Project', $Work)
    $sid2 = ''
    $sids2 = @(Get-StubCreateSids)
    if (@($sids2).Count -gt $createsBefore2) { $sid2 = $sids2[-1] }
    $rowAnchored = $null
    if ($sid2 -ne '') { $rowAnchored = Get-RosterRow $runId $sid2 }
    if (-not $capAutoRegister) {
        Record-Skip 'DHR-122 AC-2 有锚直交（-Handoff + -TaskJson）同样派发即登记' $autoReason
    }
    else {
        Assert-True ($null -ne $rowAnchored -and [string]$rowAnchored.role -eq 'QA') 'DHR-122a AC-2 有锚直交 → 花名册自动登记（role=QA）' ("row=$(ConvertTo-Json $rowAnchored -Depth 4 -Compress)")
    }

    # ----- DHR-123 / AC-2 降级：花名册写失败仅警告、不阻断交接 -----
    $rosterPath = Get-RosterPathOf $runId
    $rosterSnap2 = Get-RosterSnapshot $runId
    (Get-Item -LiteralPath $rosterPath).IsReadOnly = $true
    $env:DSH_SESSION_ID = $plannerSid
    $r = Invoke-Start @('-Role', 'DEV', '-Handoff', $briefRel, '-SessionLabel', 'offtree-ro', '-Project', $Work)
    (Get-Item -LiteralPath $rosterPath).IsReadOnly = $false
    if (-not $capAutoRegister) {
        Record-Skip 'DHR-123 AC-2 降级：花名册写失败 → 警告不阻断（exit 0、指针照常投递）' $autoReason
    }
    else {
        Assert-True ($r.exit -eq 0) 'DHR-123a AC-2 花名册写失败不阻断交接（exit 0）' ("exit=$($r.exit)")
        $mrWrite = Get-ResultObject $r.out
        Assert-True ($null -ne $mrWrite) 'DHR-123b AC-2 写失败时机器可读结果行照常输出' $r.out
        $restored = Get-RosterSnapshot $runId
        Restore-RosterSnapshot $runId $rosterSnap2
        Assert-True ($null -ne $restored) 'DHR-123c AC-2 写失败后花名册文件完好（未被截断）' $restored
    }

    # ----- DHR-124 / AC-2 边界：无活跃 run → 不自动登记，输出明示人工补登记 -----
    $archNoRun = New-Archive 'dhr-norun'
    $env:DSH_SESSION_ID = 'sess-lonely-planner'
    $r = Invoke-Start @('-Role', 'DEV', '-Handoff', $briefRel, '-Project', $Work)
    $runsOnDisk = @(Get-ChildItem -LiteralPath (Join-Path $Work '.rdd/goal-trees') -Directory -ErrorAction SilentlyContinue | Where-Object { (Read-Utf8 (Join-Path $_.FullName 'sessions.json')) -match 'sess-lonely-planner' })
    if (-not $capAutoRegister) {
        Record-Skip 'DHR-124 AC-2 边界：规划者无活跃 run → 不自动登记且输出明示人工 register-session' $autoReason
    }
    else {
        Assert-True ($r.exit -eq 0) 'DHR-124a AC-2 无活跃 run 时正常交接（exit 0）' ("exit=$($r.exit)")
        Assert-True (@($runsOnDisk).Count -eq 0) 'DHR-124b AC-2 无 run 可挂：不写任何花名册' ("hits=$(@($runsOnDisk).Count)")
        Assert-True ($r.out -match 'register-session') 'DHR-124c AC-2 输出明示人工补登记入口（register-session）' $r.out
    }

    # ----- DHR-142 / AC-4 自动登记不得改写 PLANNER 条目 -----
    $rosterSnap3 = Get-RosterSnapshot $runId
    Write-Utf8NoBom $StubNextSid $plannerSid
    $env:DSH_SESSION_ID = $plannerSid
    $r = Invoke-Start @('-Role', 'DEV', '-Handoff', $briefRel, '-SessionLabel', 'planner-collision', '-Project', $Work)
    if (Test-Path -LiteralPath $StubNextSid) { Remove-Item -LiteralPath $StubNextSid -Force }
    $plannerRowAfter = Get-RosterRow $runId $plannerSid
    if (-not $capAutoRegister) {
        Record-Skip 'DHR-142 AC-4 自动登记不得把 PLANNER 条目改写为工人角色' $autoReason
    }
    else {
        Assert-True ($null -ne $plannerRowAfter -and [string]$plannerRowAfter.role -eq 'PLANNER') 'DHR-142a AC-4 自动登记遇 PLANNER 条目：角色保持 PLANNER（不改写）' ("role=$($plannerRowAfter.role)")
    }
    Restore-RosterSnapshot $runId $rosterSnap3

    # ========================================================================
    # AC-5 桥接回写去正则
    # ========================================================================

    # ----- DHR-150 / AC-5 机制面：Register-PushedSession 不再正则解析人类可读文本 -----
    $bridgeText = Read-Utf8 $BridgePs1
    $fnBody = ''
    $m = [regex]::Match($bridgeText, '(?ms)^function Register-PushedSession \{.*?^\}')
    if ($m.Success) { $fnBody = $m.Value }
    if (-not $capOutput) {
        Record-Skip 'DHR-150 AC-5 Register-PushedSession 不再正则解析人类可读文本（改为消费机器可读结果）' '待 DEV 交付：机器可读结果行尚不存在，回写源无从替换'
    }
    elseif ($fnBody -eq '') {
        Record-Skip 'DHR-150 AC-5 Register-PushedSession 去正则' '适配层：未定位到 Register-PushedSession 函数体（函数被改名/内联时由验证会话重新绑定入口）'
    }
    else {
        $usesRegexOnId = ($fnBody -match 'sessionId\[：:\]' -or $fnBody -match 'regex\]::Match[^\r\n]*sessionId' -or $fnBody -match '-match\s+[''\"]sessionId')
        Assert-True (-not $usesRegexOnId) 'DHR-150a AC-5 回写函数体内不再用正则抓人类可读文本中的 sessionId' ''
        Assert-True ($fnBody -match '(?i)ConvertFrom-Json|Json|machine|机器可读') 'DHR-150b AC-5 回写改为消费机器可读结果（JSON 解析）' $fnBody.Substring(0, [Math]::Min(400, $fnBody.Length))
    }

    # ----- DHR-151 / AC-5 行为面：桥接派发仍把会话写进花名册 -----
    $runD2 = New-ActiveRun 'dhr-dispatch' 'sess-run-planner-2' 'DEV'
    $d2RunId = [string]$runD2.run_id
    $bridgeD2 = Read-Utf8 (Join-Path (Get-RunDir $d2RunId) 'bridge.json') | ConvertFrom-Json
    $targetNode = ''
    foreach ($p in @($bridgeD2.nodes.PSObject.Properties)) {
        $st = [string]$p.Value.stage
        if ($st -in @('DEV', 'QA', 'CTO', 'UX')) { $targetNode = [string]$p.Name; break }
    }
    $env:DSH_SESSION_ID = 'sess-run-planner-2'
    $rowsBefore = @(Read-RosterSessions $d2RunId).Count
    if ($targetNode -eq '') {
        Record-Skip 'DHR-151 AC-5 行为面：桥接 dispatch 成功派发后花名册仍落行（回写链路不因去正则而失效）' '夹具限制：该 run 未找到可派发的工人节点'
    }
    else {
        $r = Invoke-Bridge @('-Command', 'dispatch', '-RunId', $d2RunId, '-NodeId', $targetNode)
        $rowsAfter = @(Read-RosterSessions $d2RunId)
        if ($null -eq $r.json -or $r.json.success -ne $true) {
            Record-Skip 'DHR-151 AC-5 行为面：桥接 dispatch 花名册回写' ("夹具限制：dispatch 未成功（$($r.raw)）")
        }
        else {
            $dispatchSid = [string]$r.json.data.start_role.output
            $pushedSid = ''
            foreach ($row in $rowsAfter) { if ([string]$row.node -eq $targetNode) { $pushedSid = [string]$row.session_id } }
            Assert-True ($pushedSid -ne '') 'DHR-151a AC-5 派发成功后花名册含该节点行（回写链路存活）' ("node=$targetNode rows=$(@($rowsAfter).Count)")
            Assert-True (@($rowsAfter).Count -eq ($rowsBefore + 1)) 'DHR-151b AC-5 派发新增恰一行花名册条目' ("before=$rowsBefore after=$(@($rowsAfter).Count)")
            Assert-True ($pushedSid -like 'stub-*') 'DHR-151c AC-5 回写 session_id 取自 start-role 结果（stub 分配的会话 id）' ("sid=$pushedSid")
        }
    }
    Clear-StubControls

    # ========================================================================
    # AC-7 文档：一步配方 + register-session 降为补登记/兜底并说明守卫
    # ========================================================================
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $guidePath = Join-Path $repoRoot 'rdd-engine/references/planner-guide.md'
    $scenPath = Join-Path $repoRoot 'rdd-engine/references/planner-scenarios.md'
    $guideText = Read-Utf8 $guidePath
    $scenText = Read-Utf8 $scenPath

    # ----- DHR-170 / AC-7 planner-guide 直交配方一步形态 -----
    # 准入判断必须落在「直交配方」语境里：全文任意一句出现「一步/自动登记」不算能力，
    # 否则待交付的旧配方会被误当成已更新（先行形态假绿）。
    $oneStep = Test-OneStepRecipe $guideText
    if (-not $oneStep) {
        Record-Skip 'DHR-170 AC-7 planner-guide 直交配方更新为一步形态（start-role 即登记）' '待 DEV 交付文档更新（planner-guide 尚为「抄 sessionId → register-session」两步配方）'
    }
    else {
        Assert-True ($guideText -match '(?i)register-session') 'DHR-170a AC-7 register-session 保留为补登记/兜底入口（未被删）' ''
        Assert-True (Test-Near $guideText 'register-session' '(补登记|兜底)' 400) 'DHR-170b AC-7 register-session 明示为补登记/兜底' ''
        Assert-True (Test-Near $guideText 'register-session' '(守卫|自登记|拒绝|PLANNER)' 500) 'DHR-170c AC-7 文档说明花名册守卫（自登记拒绝 / PLANNER 覆盖需 -Force）' ''
    }

    # ----- DHR-171 / AC-7 planner-scenarios 同步更新 -----
    $oneStepS = Test-OneStepRecipe $scenText
    if (-not $oneStepS) {
        Record-Skip 'DHR-171 AC-7 planner-scenarios 直交配方同步为一步形态' '待 DEV 交付文档更新'
    }
    else {
        Assert-True ($scenText -match '(?i)register-session') 'DHR-171a AC-7 scenarios 保留 register-session 并说明其补登记定位' ''
        Assert-True ((Test-Near $scenText 'register-session' '(补登记|兜底)' 400) -or (Test-Near $scenText 'register-session' '(守卫|自登记|拒绝)' 400)) 'DHR-171b AC-7 scenarios 说明补登记/守卫语义' ''
    }

    # ----- DHR-172 / AC-7 register-session 用法面说明守卫（P2）-----
    $usageFace = Read-Utf8 $BridgePs1
    $usageGuard = (Test-Near $usageFace 'register-session' '(补登记|兜底|守卫|自登记|拒绝)' 300)
    if (-not $usageGuard) {
        Record-Skip 'DHR-172 AC-7 register-session 用法面/帮助说明守卫语义' '待 DEV 交付（用法面尚未说明自登记拒绝与 PLANNER 覆盖守卫）'
    }
    else {
        Assert-True ($usageFace -match '(?i)register-session') 'DHR-172a AC-7 用法面保留 register-session 入口' ''
        Assert-True (Test-Near $usageFace 'register-session' '(-Force|强制|自登记|拒绝)' 400) 'DHR-172b AC-7 用法面说明守卫与 -Force 出口' ''
    }
}
finally {
    Pop-Location
    if ($null -ne $stubJob) {
        Stop-Job -Job $stubJob -ErrorAction SilentlyContinue
        Remove-Job -Job $stubJob -Force -ErrorAction SilentlyContinue
    }
    if ($null -eq $savedWebUrl) { Remove-Item Env:\DSH_WEB_URL -ErrorAction SilentlyContinue } else { $env:DSH_WEB_URL = $savedWebUrl }
    if ($null -eq $savedSessionId) { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue } else { $env:DSH_SESSION_ID = $savedSessionId }
    if ($null -eq $savedRuntime) { Remove-Item Env:\RDD_RUNTIME -ErrorAction SilentlyContinue } else { $env:RDD_RUNTIME = $savedRuntime }
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================================
# summary + exit
# ============================================================================
$failCount = @($Results | Where-Object { -not $_.ok }).Count
$passCount = @($Results | Where-Object { $_.ok }).Count
$skipCount = @($Skips).Count
Write-Output '=== SUMMARY ==='
Write-Output ("total={0} passed={1} failed={2} skipped={3}" -f ($passCount + $failCount), $passCount, $failCount, $skipCount)
if ($failCount -gt 0) { exit 1 }
exit 0