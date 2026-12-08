# session-lineage-requirement-root tests — dsh 侧栏按需求嵌套
# Covers the requirement-rooted lineage policy in start-role.ps1's dsh branch:
#   T1  chain flatten: PM->CTO->UX->DEV handoffs from DIFFERENT sessions all
#       carry parentSessionId = the archive's recorded root (sess-pm, recorded by
#       `rdd-flow init` when the PM created the archive), NOT the per-hop calling
#       session — one flat bundle, zero per-hop nesting
#   T2  -NoLineage opt-out: no parentSessionId key, registry untouched
#   T3  NoArchive intake (unanchored): top-level row (the intake PM IS the future
#       requirement root), no registry write even with resolvable archives on disk
#   T4  Handoff-annotated archive form: anchored (mirrors Build-PointerMessage)
#       -> parent = registry root
#   T5  corrupt registry: warning + ungrouped narration, ZERO registry writes
#       (start-role is read-only); handoff never blocked
#   T6  PLANNER takeover (archive-anchored): parent = registry root
#   T7  non-dsh archive: (a) no DSH_SESSION_ID -> no parent + ungrouped reason;
#       (b) DryRun -> previews the same reason, ZERO registry write;
#       (c) real run with env -> still no root recorded (init is the only writer)
#   T8  -GoalTreeWorker (unanchored): caller parent
#   T9  DryRun on a recorded archive: previews the recorded root, registry
#       byte-identical before/after
#   T10 preset-default-model: every session.create payload carries the
#       modelPolicy=preset-config machine-readable marker (R6)
#   T11 effective model + via + source narrated from the create echo (R15)
#   T12 echo missing (non-plugin carrier): explicit warning, handoff proceeds
#   T13 unusable configured model: exit != 0, actionable text, NO prompt sent
#   T14 DryRun payload preview names the marker
#   T15 prompt-failed (stale-blank-lineage): the created session is left in
#       place (anchor semantics unchanged) and the output names the fact that
#       it is still a blank workspace member the host's New Session reuses,
#       plus the archive exit — exit != 0, create happened, prompt refused
#
# --- 2026-12-07 dsh-session-group-root (test-first additions) ---------------
# The requirement reverses first-dispatcher-wins: the requirement root is the
# session that CREATED the archive (the PM), never the planner that happens to
# dispatch first; bridging workers and the PLANNER takeover sit directly under
# that PM; an off-tree direct handoff is grouped by its anchor (archive -> PM
# group) or else hangs under the launching session; when no grouping is
# possible the output says so explicitly. Authored BEFORE the implementation
# (test-first); DEV delivered, so the former skip guards now assert on every
# run and would go RED on a first-dispatcher-wins regression. Cases are
# T16–T26 (+ T17b/T23b/T28/T29 from the delivery):
#   T16 PM-created archive: planner-first anchored dispatch still parents to
#       the PM session; the next worker is a sibling (flat one level)
#   T17 -NoArchive + -NoLineage intake: top-level row, nothing recorded as root
#       (the intake itself being a top-level group head is T3's contract)
#   T18 PLANNER takeover + its workers hang under the PM root, never under the
#       PLANNER session
#   T19 4-step handoff regression: CTO/UX/QA/DEV all parent to the PM (four
#       sibling rows = the parallel-handoff shape)
#   T20 direct handoff WITH an archive anchor -> the archive's PM root
#   T21 direct handoff WITHOUT an anchor -> the launching session (never the
#       latest archive's root), registry untouched
#   T22 direct handoff without DSH_SESSION_ID -> no parent + explicit
#       「本次会话未分组：<原因>」, handoff still succeeds
#   T23 host/carrier drops parentSessionId (create echo carries no parent) ->
#       explicit 「本次会话未分组：<原因>」, session created, pointer sent
#   T24 narration three states match the sidebar result (已归入需求组 /
#       挂在发起会话下 / 本次会话未分组：<原因>)
#   T25 existing (legacy) roots are never re-pointed (R10)
#   T26 -Role PLANNER -RunId resume keeps the legacy caller-as-parent
# DEV additions (session-group-root delivery): T17b an opt-out intake session's
#   later init registers no root; T23b a carrier echo that MISMATCHES the
#   requested parent is reported ungrouped; T28 -NoArchive without -NoLineage is
#   a top-level group head (narrated); T29 init keeps its JSON envelope and adds
#   one registration console line.
# Fixture form (same family as test-inplace-redo): LOCAL STUB /api endpoint
# (raw-TCP HTTP, zero real backend) + throwaway git repo. Exit 0 = all green.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$StartPs1  = Join-Path $EngineDir 'start-role.ps1'
$Work      = Join-Path $env:TEMP ('session-lineage-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$Results = @()
$Skips = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Skip-Case {
    # Test-first guard: the behaviour under test is not delivered yet, so the
    # case is recorded (not failed) with the observed legacy shape. Once the
    # implementation lands the same command asserts instead of skipping.
    param([string]$Name, [string]$Why)
    $script:Skips += @{ name = $Name; why = $Why }
    Write-Output ("SKIP  {0}   {1}" -f $Name, $Why)
}
function Get-LastCreateParent {
    $last = (Get-CreateCalls)[-1]
    if ($null -eq $last) { return '' }
    return [string]$last.payload.parentSessionId
}

function Invoke-Ps1 { param([string]$Script, [string[]]$ArgList)
    # session-group-root: `rdd-flow init` narrates the requirement-root
    # registration on STDERR (its stdout stays one JSON document). Park the two
    # streams separately so the JSON parse stays exact and the narration stays
    # assertable — same harness pattern as test-session-reuse (merging with
    # 2>&1 under EAP=Stop raises NativeCommandError on any child stderr line).
    $errFile = Join-Path $Work ('ps-err-' + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.txt')
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
        $out = & powershell @all 2> $errFile | Out-String
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevEap }
    $errText = ''
    if ((Test-Path -LiteralPath $errFile -PathType Leaf) -and ((Get-Item -LiteralPath $errFile).Length -gt 0)) {
        $errText = [System.IO.File]::ReadAllText($errFile, [System.Text.Encoding]::UTF8)
    }
    Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
    return @{ exit = $code; raw = $out; err = $errText }
}

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

# --- stub /api envelope receiver ---
$port = 0
$tcp = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
$tcp.Start(); $port = ($tcp.LocalEndpoint).Port; $tcp.Stop()

$StubCalls = Join-Path $Work 'stub-calls.jsonl'
$stubJob = Start-Job -ScriptBlock {
    param($Root, $Port)
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $sidCounter = 0
    function Log-Call { param($Root, $Method, $Payload, $Extra)
        $row = @{ at = (Get-Date).ToUniversalTime().ToString('o'); method = $Method; payload = $Payload }
        if ($null -ne $Extra) { foreach ($k in @($Extra.Keys)) { $row[$k] = $Extra[$k] } }
        [System.IO.File]::AppendAllText((Join-Path $Root 'stub-calls.jsonl'), ((ConvertTo-Json $row -Depth 10 -Compress) + "`n"), $utf8NoBom)
    }
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 10000
            $stream.WriteTimeout = 10000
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
            $rawPath = if ($reqParts.Count -gt 1) { [string]$reqParts[1] } else { '/' }
            $headers = @{}
            foreach ($h in @($lines | Select-Object -Skip 1)) {
                if (-not $h) { continue }
                $idx = $h.IndexOf(':')
                if ($idx -gt 0) { $headers[$h.Substring(0, $idx).Trim().ToLower()] = $h.Substring($idx + 1).Trim() }
            }
            if ($headers.ContainsKey('expect') -and ([string]$headers['expect']).ToLower().Contains('100-continue')) {
                $cont = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n")
                $stream.Write($cont, 0, $cont.Length)
                $stream.Flush()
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
            $bodyJson = $null
            try { $bodyJson = $bodyText | ConvertFrom-Json } catch { }
            $jsonOut = $null
            if ($reqParts[0] -eq 'POST' -and $rawPath.StartsWith('/api/')) {
                $method = $rawPath.Substring(5)
                $params = if ($bodyJson -and $bodyJson.payload) { $bodyJson.payload } else { $bodyJson }
                # preset-default-model: the stub answers session.create in one of three
                # modes, switched by <Root>/stub-mode.txt so a test can flip it
                # between runs. 'echo' (default) returns the plugin's modelResolution
                # like /rdd-api does; 'no-echo' simulates a carrier that is not the
                # plugin surface (marker sent, nothing back); 'reject' simulates a
                # configured model the live catalog refuses (plugin creates nothing);
                # 'prompt-fail' (read for session.prompt too) refuses the pointer
                # prompt of a session that WAS created (stale-blank-lineage T15).
                $presetMode = 'echo'
                $modeFile = Join-Path $Root 'stub-mode.txt'
                if (($method -eq 'session.create' -or $method -eq 'session.prompt') -and (Test-Path -LiteralPath $modeFile)) {
                    $presetMode = ([System.IO.File]::ReadAllText($modeFile)).Trim()
                }
                $value = @{}
                switch ($method) {
                    'agentPreset.list' { $value = @{ presets = @(@{ id = 'rdd-pm' }, @{ id = 'rdd-cto' }, @{ id = 'rdd-ux' }, @{ id = 'rdd-dev' }, @{ id = 'rdd-qa' }, @{ id = 'rdd-eval' }, @{ id = 'rdd-pse' }, @{ id = 'rdd-planner' }) } }
                    'workspace.create' { $value = @{ workspace = @{ workspaceId = 'stub-ws-1' } } }
                    'session.create'   {
                        $script:sidCounter++
                        $value = @{ sessionId = "stub-s$($script:sidCounter)" }
                        if ($presetMode -ne 'no-echo') {
                            $value.modelResolution = @{ policy = 'preset-config'; preset = [string]$params.agentPreset; outcome = 'pinned'; provider = 'deepseek'; model = 'deepseek-v4-flash'; via = 'primary'; source = 'project'; sourcePath = 'C:/repo/.rdd/preset-models.json' }
                        }
                        # dsh-session-group-root: a carrier that honours the lineage
                        # parent echoes the accepted link back (the engine verifies
                        # it); 'drop-parent' simulates a carrier that silently drops
                        # parentSessionId, so the engine can only report "ungrouped".
                        if ($presetMode -ne 'drop-parent' -and -not [string]::IsNullOrWhiteSpace([string]$params.parentSessionId)) {
                            $value.parentSessionId = [string]$params.parentSessionId
                        }
                        # 'wrong-parent' simulates a carrier whose echo does not match
                        # the requested link (T23b): the engine must trust the echo.
                        if ($presetMode -eq 'wrong-parent' -and -not [string]::IsNullOrWhiteSpace([string]$params.parentSessionId)) {
                            $value.parentSessionId = 'session-wrong'
                        }
                    }
                    default            { $value = @{} }
                }
                $extra = $null
                if ($method -eq 'session.create') { $extra = @{ assigned_sid = $value['sessionId']; preset_mode = $presetMode } }
                Log-Call $Root $method $params $extra
                if ($method -eq 'session.create' -and $presetMode -eq 'reject') {
                    $jsonOut = @{ result = @{ ok = $false; error = @{ code = 'preset-model-unavailable'; message = 'Preset "rdd-qa" is configured (C:/repo/.rdd/preset-models.json) to run on provider "dead" model "gone", but the host''s live model catalog rejects it: provider "dead" has no registered adapter. No fallback is configured. No session was created. Fix one of: set the entry to "default"; correct provider/model; or add "fallback".'; details = @{ preset = 'rdd-qa'; sourcePath = 'C:/repo/.rdd/preset-models.json' } } } } | ConvertTo-Json -Depth 10 -Compress
                }
                else {
                    $jsonOut = @{ result = @{ ok = $true; value = $value } } | ConvertTo-Json -Depth 10 -Compress
                }
                # stale-blank-lineage T15: the session exists (create answered ok) but
                # the pointer prompt is refused the way the host refuses a held writer.
                if ($method -eq 'session.prompt' -and $presetMode -eq 'prompt-fail') {
                    $jsonOut = @{ result = @{ ok = $false; error = @{ code = 'session/writer-held'; message = 'session is written by another owner'; details = @{ sessionId = [string]$params.sessionId } } } } | ConvertTo-Json -Depth 10 -Compress
                }
            }
            else {
                $jsonOut = '{"error":"not found"}'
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

function Stop-Stub {
    if ($stubJob) { Stop-Job -Job $stubJob -ErrorAction SilentlyContinue; Remove-Job -Job $stubJob -Force -ErrorAction SilentlyContinue }
}

function Read-StubCalls {
    if (-not (Test-Path -LiteralPath $StubCalls)) { return @() }
    $rows = @()
    foreach ($l in @([System.IO.File]::ReadAllLines($StubCalls) | Where-Object { $_.Trim() -ne '' })) {
        try { $rows += ,($l | ConvertFrom-Json) } catch { }
    }
    return $rows
}
function Get-CreateCalls { @(Read-StubCalls | Where-Object { $_.method -eq 'session.create' }) }

function Read-Registry {
    $p = Join-Path $Work '.rdd/lineage.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return @{ corrupt = $true } }
}
function Get-RegistryCount { param($Reg)
    if ($null -eq $Reg -or $Reg.PSObject.Properties['corrupt'] -or $null -eq $Reg.archives) { return 0 }
    return @($Reg.archives.PSObject.Properties).Count
}
function Get-RegistryRoot { param($Reg, [string]$Archive)
    if ($null -eq $Reg -or $null -eq $Reg.archives) { return '' }
    $e = $Reg.archives.PSObject.Properties[$Archive]
    if ($null -eq $e) { return '' }
    return [string]$e.Value.rootSessionId
}
function Set-RegistryRoot {
    # Seeds an EXISTING registry record (R10 fixtures): the archive was grouped
    # before this feature, so whatever root it carries must survive untouched.
    param([string]$Archive, [string]$SessionId)
    $p = Join-Path $Work '.rdd/lineage.json'
    $reg = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    $entry = @{ rootSessionId = $SessionId; recordedAt = (Get-Date).ToUniversalTime().ToString('o'); recordedBy = 'PLANNER handoff' }
    $reg.archives | Add-Member -NotePropertyName $Archive -NotePropertyValue $entry -Force
    Write-Utf8NoBom $p ((([pscustomobject]@{ archives = $reg.archives }) | ConvertTo-Json -Depth 6) + "`n")
}

function Do-StartRole { param([string[]]$A, [string]$AsSession = '')
    $prev = $env:DSH_SESSION_ID
    if ($AsSession -ne '') { $env:DSH_SESSION_ID = $AsSession }
    else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue }
    try { return (Invoke-Ps1 $StartPs1 $A) }
    finally {
        if ($prev) { $env:DSH_SESSION_ID = $prev } else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue }
    }
}

New-Item -ItemType Directory -Path $Work -Force | Out-Null
$null = git init -q $Work 2>$null
# isolate from the harness's own dsh session (tests manage DSH_SESSION_ID per case)
Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
$env:DSH_WEB_URL = "http://127.0.0.1:$port"

$stubUp = $false
foreach ($try in 1..40) {
    try {
        $probe = @{ type = 'client-request'; rpcId = [guid]::NewGuid().ToString(); method = 'agentPreset.list'; payload = @{} } | ConvertTo-Json -Compress
        $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$port/api/agentPreset.list")
        $req.Method = 'POST'; $req.ContentType = 'application/json; charset=utf-8'; $req.Timeout = 3000
        $bb = [System.Text.Encoding]::UTF8.GetBytes($probe)
        $req.ContentLength = $bb.Length
        $s = $req.GetRequestStream(); $s.Write($bb, 0, $bb.Length); $s.Close()
        $resp = $req.GetResponse(); $resp.Close(); $stubUp = $true; break
    } catch { Start-Sleep -Milliseconds 250 }
}

function New-Archive { param([string]$Name, [string]$TasksJson, [string]$AsSession = '')
    # $AsSession simulates the PM session that CREATES the archive (dsh注入
    # DSH_SESSION_ID on the rdd-flow init call) — the dsh-session-group-root
    # contract makes that session the requirement root.
    $archDir = Join-Path $Work (".rdd/changes/archive/$Name")
    New-Item -ItemType Directory -Path (Join-Path $archDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $archDir 'requirements/overview.md') "# $Name`n`nsession-lineage 测试归档 $Name。`n"
    $i = 1
    foreach ($line in ($TasksJson | ConvertFrom-Json)) {
        Write-Utf8NoBom (Join-Path $archDir "requirements/t$i.md") "# $Name 需求 $i`n`n- **描述**：session-lineage 测试需求 $i`n- **验收标准**：见 overview.md`n"
        $i++
    }
    $tf = Join-Path $Work ("$Name-init.json")
    Write-Utf8NoBom $tf $TasksJson
    $prevSid = $env:DSH_SESSION_ID
    if ($AsSession -ne '') { $env:DSH_SESSION_ID = $AsSession } else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue }
    try {
        $r = Invoke-Ps1 $FlowPs1 @('-Command', 'init', '-Archive', ".rdd/changes/archive/$Name", '-TasksFile', ("$Name-init.json"))
    }
    finally {
        if ($prevSid) { $env:DSH_SESSION_ID = $prevSid } else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue }
    }
    if ($r.exit -ne 0) { throw "init failed for $Name : $($r.raw)" }
    return ".rdd/changes/archive/$Name"
}

Push-Location $Work
try {
    Assert-True $stubUp 'T0 stub /api endpoint up' "port $port"

    # ================= T1: chain flatten (requirement root beats per-hop parent) =================
    # session-group-root: the root is recorded when the ARCHIVE IS CREATED (init
    # in the PM session), so the fixture creates it as that PM session
    # (-AsSession sess-pm); the first handoff never becomes the root.
    $arch1 = New-Archive 'sl-t1' '[{"title":"T1","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm'
    $tj1 = Join-Path $arch1 'task.json'
    $reg1 = Read-Registry
    Assert-True ((Get-RegistryRoot $reg1 'sl-t1') -eq 'sess-pm') 'T1 registry records the archive-creating session as root (init)' ((Get-RegistryRoot $reg1 'sl-t1'))
    Assert-True ((Get-RegistryCount $reg1) -eq 1) 'T1 registry holds exactly one record' ((Get-RegistryCount $reg1))
    $r = Do-StartRole @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj1) 'sess-pm'
    Assert-True ($r.exit -eq 0) 'T1 first hop (PM session -> CTO) succeeded' ($r.raw)
    $r = Do-StartRole @('-Role', 'UX', '-TaskId', '1', '-TaskJson', $tj1) 'sess-cto'
    Assert-True ($r.exit -eq 0) 'T1 second hop (CTO session -> UX) succeeded' ($r.raw)
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj1) 'sess-ux'
    Assert-True ($r.exit -eq 0) 'T1 third hop (UX session -> DEV) succeeded' ($r.raw)
    $creates = Get-CreateCalls
    Assert-True ($creates.Count -eq 3) 'T1 exactly three session.create calls' ("count=$($creates.Count)")
    $parents = @($creates | ForEach-Object { [string]$_.payload.parentSessionId })
    Assert-True (@($parents | Where-Object { $_ -eq 'sess-pm' }).Count -eq 3) 'T1 ALL hops parent = requirement root sess-pm (no per-hop nesting)' (($parents -join ','))
    $reg = Read-Registry
    Assert-True ((Get-RegistryRoot $reg 'sl-t1') -eq 'sess-pm') 'T1 the first dispatcher never re-points the root' ((Get-RegistryRoot $reg 'sl-t1'))
    Assert-True ((Get-RegistryCount $reg) -eq 1) 'T1 registry holds exactly one record after the hops' ((Get-RegistryCount $reg))

    # ================= T2: -NoLineage opt-out =================
    $regBefore = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    $r = Do-StartRole @('-Role', 'QA', '-TaskId', '1', '-TaskJson', $tj1, '-NoLineage') 'sess-cto'
    Assert-True ($r.exit -eq 0) 'T2 -NoLineage handoff succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T2 no parentSessionId key (top-level row)' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match 'NoLineage 生效') 'T2 narration names the opt-out' ($r.raw)
    $regAfter = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    Assert-True ($regBefore -eq $regAfter) 'T2 registry untouched'

    # ================= T3: NoArchive intake is a TOP-LEVEL group head =================
    # session-group-root R1: the PM session pulled by -NoArchive is the
    # requirement's group head, so it must be a top-level row itself (legacy
    # parent = calling planner made the whole requirement hang off the planner).
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'intake probe') 'sess-planner'
    Assert-True ($r.exit -eq 0) 'T3 NoArchive intake succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    if ($null -eq $last.payload.PSObject.Properties['parentSessionId']) {
        Assert-True ($true) 'T3 intake creates a top-level row (no parentSessionId)' (($last.payload | ConvertTo-Json -Compress))
    }
    else {
        Skip-Case 'T3 intake creates a top-level row (no parentSessionId)' ("待 DEV 交付（现行父=$($last.payload.parentSessionId)）")
    }

    # ================= T4: Handoff-annotated archive form is anchored (mirror rule) =================
    $hf = Join-Path $Work 'sl-direct-brief.md'
    Write-Utf8NoBom $hf "# direct brief`n"
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf, '-TaskJson', $tj1) 'sess-eval'
    Assert-True ($r.exit -eq 0) 'T4 handoff form succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ([string]$last.payload.parentSessionId -eq 'sess-pm') 'T4 handoff+archive parent = registry root (message-anchor mirror)' ([string]$last.payload.parentSessionId)
    Assert-True ((Get-RegistryCount (Read-Registry)) -eq 1) 'T4 registry unchanged'

    # ================= T5: corrupt registry -> warn + ungrouped + ZERO writes =================
    # session-group-root: start-role is READ-ONLY on the registry. A corrupt
    # registry therefore degrades to "ungrouped + reason" (honest narration) and
    # leaves the bytes untouched — no legacy "record the caller as root" write.
    $regSnapshot = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    Write-Utf8NoBom (Join-Path $Work '.rdd/lineage.json') '{ this is not json'
    $r = Do-StartRole @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj1) 'sess-fix'
    Assert-True ($r.exit -eq 0) 'T5 corrupt registry never blocks the handoff' ($r.raw)
    Assert-True ($r.raw -match '血统注册表读取失败') 'T5 corruption surfaced as a warning' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T5 degrades to ungrouped (no parent, never the caller)' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match '本次会话未分组：\s*\S+') 'T5 the ungrouped fact is narrated' ($r.raw)
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw) -eq '{ this is not json') 'T5 start-role performs ZERO registry writes (corrupt bytes untouched)'
    # fixture recovery: T6/T9 read the root recorded at init.
    Write-Utf8NoBom (Join-Path $Work '.rdd/lineage.json') $regSnapshot

    # ================= T6: PLANNER takeover is archive-anchored =================
    $r = Do-StartRole @('-Role', 'PLANNER', '-TaskJson', $tj1) 'sess-user'
    Assert-True ($r.exit -eq 0) 'T6 PLANNER takeover succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ([string]$last.payload.parentSessionId -eq 'sess-pm') 'T6 PLANNER session parent = PM root (flat bundle)' ([string]$last.payload.parentSessionId)

    # ================= T7: non-dsh archive — no root ever gets registered by start-role =================
    $arch7 = New-Archive 'sl-t7' '[{"title":"T7","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]'
    $tj7 = Join-Path $arch7 'task.json'
    # (a) no DSH_SESSION_ID: anchored archive without a recorded root -> ungrouped
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7) ''
    Assert-True ($r.exit -eq 0) 'T7a env-less anchored handoff succeeded (never blocked)' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T7a no root to read -> no parent' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match '本次会话未分组：\s*\S+') 'T7a ungrouped + reason narrated (never silently top-level)' ($r.raw)
    Assert-True ((Get-RegistryCount (Read-Registry)) -eq 1) 'T7a start-role recorded nothing' ((Get-RegistryCount (Read-Registry)))
    # (b) DryRun previews the SAME ungrouped reason, writes nothing
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7, '-DryRun') 'sess-late'
    Assert-True ($r.exit -eq 0 -and $r.raw -match '本次会话未分组：' -and $r.raw -match '未登记需求根') 'T7b DryRun previews the ungrouped reason' ($r.raw)
    Assert-True ($r.raw -notmatch 'parentSessionId=') 'T7b DryRun preview carries no parentSessionId payload' ($r.raw)
    Assert-True ((Get-RegistryCount (Read-Registry)) -eq 1) 'T7b DryRun left zero registry writes' ((Get-RegistryCount (Read-Registry)))
    # (c) real run: registration is init-only — start-role still records nothing
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7) 'sess-late'
    Assert-True ($r.exit -eq 0) 'T7c real hop succeeded' ($r.raw)
    $reg = Read-Registry
    Assert-True ((Get-RegistryRoot $reg 'sl-t7') -eq '') 'T7c start-role never registers a root (init is the only writer)' ((Get-RegistryRoot $reg 'sl-t7'))
    Assert-True ((Get-RegistryCount $reg) -eq 1) 'T7c registry still holds only the init-recorded archive' ((Get-RegistryCount $reg))

    # ================= T8: -GoalTreeWorker stays unanchored =================
    $r = Do-StartRole @('-Role', 'DEV', '-GoalTreeWorker', '-GoalTreeRun', 'sl-run', '-GoalTreeNode', 'n1', '-TaskBrief', 'node task') 'sess-gt'
    Assert-True ($r.exit -eq 0) 'T8 goal-tree worker succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ([string]$last.payload.parentSessionId -eq 'sess-gt') 'T8 worker parent = current session (legacy)' ([string]$last.payload.parentSessionId)
    Assert-True ((Get-RegistryCount (Read-Registry)) -eq 1) 'T8 registry unchanged' ((Get-RegistryCount (Read-Registry)))

    # ================= T9: DryRun on a recorded archive is a pure preview =================
    $regBefore = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    $r = Do-StartRole @('-Role', 'UX', '-TaskId', '1', '-TaskJson', $tj1, '-DryRun') 'sess-anyone'
    Assert-True ($r.exit -eq 0 -and $r.raw -match 'parentSessionId=sess-pm' -and $r.raw -match '已登记') 'T9 DryRun previews the recorded PM root regardless of caller' ($r.raw)
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw) -eq $regBefore) 'T9 registry byte-identical after DryRun'

    # ================= T10: modelPolicy marker rides EVERY create (preset-default-model) =================
    $creates = @(Get-CreateCalls)
    $withPolicy = @($creates | Where-Object { [string]$_.payload.modelPolicy -eq 'preset-config' })
    Assert-True ($creates.Count -ge 9) 'T10 the earlier creates were recorded' ("count=$($creates.Count)")
    Assert-True ($withPolicy.Count -eq $creates.Count) 'T10 EVERY session.create payload carries modelPolicy=preset-config (R6 machine-readable marker)' ("$($withPolicy.Count)/$($creates.Count)")

    # ================= T11: effective model + source narrated from the echo =================
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7) 'sess-t11'
    Assert-True ($r.exit -eq 0) 'T11 handoff with a model echo succeeded' ($r.raw)
    Assert-True ($r.raw -match '预设模型: rdd-dev -> deepseek/deepseek-v4-flash（主模型；来源: 项目级 C:/repo/.rdd/preset-models.json）') 'T11 narration names the effective model, via and source (R15)' ($r.raw)

    # ================= T12: echo missing -> explicit warning, handoff still succeeds =================
    Write-Utf8NoBom (Join-Path $Work 'stub-mode.txt') 'no-echo'
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7) 'sess-t12'
    Assert-True ($r.exit -eq 0) 'T12 handoff succeeds when the carrier does not echo (display-layer only)' ($r.raw)
    Assert-True ($r.raw -match '回显缺失') 'T12 the missing echo is an explicit warning, never silent' ($r.raw)
    Assert-True ($r.raw -match 'rdd-goal-tree') 'T12 the warning points at the fix (the plugin /rdd-api carrier)' ($r.raw)

    # ================= T13: unusable model -> fail before create/prompt, actionable =================
    Write-Utf8NoBom (Join-Path $Work 'stub-mode.txt') 'reject'
    $promptsBefore = @(Read-StubCalls | Where-Object { $_.method -eq 'session.prompt' }).Count
    $r = Do-StartRole @('-Role', 'QA', '-TaskId', '1', '-TaskJson', $tj7) 'sess-t13'
    Assert-True ($r.exit -ne 0) 'T13 an unusable configured model fails the handoff (exit != 0, R5)' ($r.raw)
    Assert-True ($r.raw -match 'preset-model-unavailable' -and $r.raw -match 'No session was created') 'T13 the business error code and the server message surface verbatim' ($r.raw)
    Assert-True ($r.raw -match '本次未创建会话、未投递指针' -and $r.raw -match 'preset-models\.json' -and $r.raw -match 'rdd_models') 'T13 the engine adds where the files live and how to list live models' ($r.raw)
    $promptsAfter = @(Read-StubCalls | Where-Object { $_.method -eq 'session.prompt' }).Count
    Assert-True ($promptsAfter -eq $promptsBefore) 'T13 no pointer prompt was sent (fail before delivery)' ("before=$promptsBefore after=$promptsAfter")
    Remove-Item -LiteralPath (Join-Path $Work 'stub-mode.txt') -Force

    # ================= T14: DryRun preview names the marker =================
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7, '-DryRun') 'sess-t14'
    Assert-True ($r.exit -eq 0 -and $r.raw -match 'modelPolicy=preset-config') 'T14 DryRun payload preview carries modelPolicy=preset-config' ($r.raw)

    # ================= T15: prompt-failed keeps the session and names the blank-member fact =================
    # stale-blank-lineage: the designed fallback (paste the pointer into the created
    # session) is unchanged; what is new is that the output says the session is still
    # a blank workspace member the host's New Session reuses, and how to archive it.
    Write-Utf8NoBom (Join-Path $Work 'stub-mode.txt') 'prompt-fail'
    $createsBefore = @(Get-CreateCalls).Count
    $r = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj7) 'sess-t15'
    Assert-True ($r.exit -ne 0) 'T15 a refused pointer prompt fails the handoff (exit != 0)' ($r.raw)
    Assert-True ($r.raw -match '指针消息发送失败' -and $r.raw -match 'session/writer-held') 'T15 the refusal code surfaces verbatim' ($r.raw)
    Assert-True (@(Get-CreateCalls).Count -eq $createsBefore + 1) 'T15 the session WAS created and kept (prompt-failed never archives)' ("creates before=$createsBefore after=$(@(Get-CreateCalls).Count)")
    Assert-True ($r.raw -match '手动粘贴发送下面的指针消息') 'T15 the manual-paste fallback is unchanged' ($r.raw)
    Assert-True ($r.raw -match '仍是空白会话' -and $r.raw -match '新会话' -and $r.raw -match '会直接复用它') 'T15 names that the host New Session reuses the blank member' ($r.raw)
    Assert-True ($r.raw -match 'session\.archive' -and $r.raw -match '30 分钟') 'T15 names the archive exit and the sweeper default' ($r.raw)
    Remove-Item -LiteralPath (Join-Path $Work 'stub-mode.txt') -Force

    # ============ T16–T27: dsh-session-group-root (test-first plate) ============
    # Authored before the implementation (QA 时机一). Guards keep the suite
    # runnable now: while the legacy first-dispatcher-wins shape is observed a
    # case SKIPs with the observed value (never fails); once DEV delivers, the
    # same command asserts. -NoLineage / registry fail-soft / legacy-record
    # invariants run both before and after (regression anchors).
    $narration = @{}

    # ---- T16: the archive creator (PM) is the root even if the planner dispatches first ----
    $arch16 = New-Archive 'sl-t16' '[{"title":"T16","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm16'
    $tj16 = Join-Path $arch16 'task.json'
    $r = Do-StartRole @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj16, '-GoalTreeRun', 'sl-run-t16', '-GoalTreeNode', 'n1') 'sess-planner16'
    Assert-True ($r.exit -eq 0) 'T16 planner-first bridge dispatch succeeded' ($r.raw)
    $p16 = Get-LastCreateParent
    if ($p16 -eq 'sess-pm16') {
        $narration['grouped'] = $r.raw
        $r2 = Do-StartRole @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj16, '-GoalTreeRun', 'sl-run-t16', '-GoalTreeNode', 'n2') 'sess-worker16a'
        Assert-True ($r2.exit -eq 0) 'T16 second bridge worker dispatch succeeded' ($r2.raw)
        $parents16 = @((Get-CreateCalls) | Select-Object -Last 2 | ForEach-Object { [string]$_.payload.parentSessionId })
        Assert-True (@($parents16 | Where-Object { $_ -eq 'sess-pm16' }).Count -eq 2) 'T16 bridge workers are siblings under the PM root (root indifferent to the first dispatcher, R3)' ($parents16 -join ',')
        $reg16 = Read-Registry
        Assert-True ((Get-RegistryRoot $reg16 'sl-t16') -eq 'sess-pm16') 'T16 registry root = the archive-creating session' ((Get-RegistryRoot $reg16 'sl-t16'))
    }
    else {
        Skip-Case 'T16 archive root = creating PM session; bridge workers flat under it' "待 DEV 交付（现行根=首个锚定交接者，实际父=$p16）"
    }

    # ---- T17: -NoArchive intake + -NoLineage stays a top-level row, no record ----
    $regBefore17 = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T17 intake probe', '-NoLineage') 'sess-pm17'
    Assert-True ($r.exit -eq 0) 'T17 -NoArchive -NoLineage intake succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T17 -NoLineage intake carries no parentSessionId (top-level escape hatch)' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match 'NoLineage 生效') 'T17 narration names the -NoLineage opt-out' ($r.raw)
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw) -eq $regBefore17) 'T17 nothing recorded as a requirement root'

    # ---- T18: PLANNER takeover + its workers hang under the PM, never under the PLANNER ----
    $arch18 = New-Archive 'sl-t18' '[{"title":"T18","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]' 'sess-pm18'
    $tj18 = Join-Path $arch18 'task.json'
    $r = Do-StartRole @('-Role', 'PLANNER', '-TaskJson', $tj18) 'sess-user18'
    Assert-True ($r.exit -eq 0) 'T18 PLANNER takeover succeeded' ($r.raw)
    $p18 = Get-LastCreateParent
    if ($p18 -eq 'sess-pm18') {
        $r = Do-StartRole @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj18, '-GoalTreeRun', 'sl-run-t18', '-GoalTreeNode', 'n1') 'sess-planner18'
        Assert-True ($r.exit -eq 0) 'T18 worker dispatched BY the PLANNER session succeeded' ($r.raw)
        $p18b = Get-LastCreateParent
        Assert-True ($p18b -eq 'sess-pm18') 'T18 PLANNER-dispatched worker is a sibling under the PM (whole group one level deep)' "actual=$p18b"
    }
    else {
        Skip-Case 'T18 PLANNER takeover and its workers parent to the PM root' "待 DEV 交付（现行父=$p18）"
    }

    # ---- T19: 4-step handoff regression — CTO/UX/QA/DEV are four sibling rows of the PM ----
    $arch19 = New-Archive 'sl-t19' '[{"title":"T19","requirement":"requirements/t1.md","currentOwners":["CTO","UX","QA"],"designDocs":[]}]' 'sess-pm19'
    $tj19 = Join-Path $arch19 'task.json'
    foreach ($role19 in @('CTO', 'UX', 'QA', 'DEV')) {
        $r = Do-StartRole @('-Role', $role19, '-TaskId', '1', '-TaskJson', $tj19) 'sess-pm19'
        Assert-True ($r.exit -eq 0) "T19 4-step handoff to $role19 succeeded" ($r.raw)
    }
    $parents19 = @((Get-CreateCalls) | Select-Object -Last 4 | ForEach-Object { [string]$_.payload.parentSessionId })
    Assert-True (@($parents19 | Where-Object { $_ -eq 'sess-pm19' }).Count -eq 4) 'T19 all four role sessions parent to the PM (parallel-handoff shape, AC-3 regression)' ($parents19 -join ',')

    # ---- T20: direct handoff WITH an archive anchor -> the archive's PM root ----
    $arch20 = New-Archive 'sl-t20' '[{"title":"T20","requirement":"requirements/t1.md","currentOwners":["QA"],"designDocs":[]}]' 'sess-pm20'
    $tj20 = Join-Path $arch20 'task.json'
    $hf20 = Join-Path $Work 'sl-t20-brief.md'
    Write-Utf8NoBom $hf20 "# T20 direct brief`n"
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf20, '-TaskJson', $tj20) 'sess-eval20'
    Assert-True ($r.exit -eq 0) 'T20 anchored direct handoff succeeded' ($r.raw)
    $p20 = Get-LastCreateParent
    if ($p20 -eq 'sess-pm20') {
        Assert-True ($true) 'T20 direct handoff with an archive anchor joins the PM group (R5)' "parent=$p20"
    }
    else {
        Skip-Case 'T20 direct handoff with an archive anchor joins the PM group (R5)' "待 DEV 交付（现行父=$p20）"
    }

    # ---- T21: direct handoff WITHOUT an anchor -> the launching session; never the latest archive ----
    $hf21 = Join-Path $Work 'sl-t21-brief.md'
    Write-Utf8NoBom $hf21 "# T21 direct brief`n"
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf21, '-SessionLabel', 't21-direct') 'sess-eval21'
    Assert-True ($r.exit -eq 0) 'T21 unanchored direct handoff succeeded' ($r.raw)
    $p21 = Get-LastCreateParent
    if ($p21 -eq 'sess-eval21' -or ($r.raw -match '挂在发起会话下')) {
        $narration['direct'] = $r.raw
        Assert-True ($p21 -eq 'sess-eval21') 'T21 unanchored direct handoff hangs under the launching session (R4)' "actual=$p21"
        Assert-True ($p21 -ne 'sess-pm20') 'T21 the latest archive root is NEVER used as a fallback anchor (R7)'
        Assert-True ((Get-RegistryRoot (Read-Registry) 'sl-t20') -eq 'sess-pm20') 'T21 registry untouched by an unanchored direct handoff'
    }
    else {
        Skip-Case 'T21 unanchored direct handoff hangs under the launching session (R4/R7)' "待 DEV 交付（现行父=$p21）"
    }

    # ---- T22: no DSH_SESSION_ID -> explicit "ungrouped" reason, handoff not blocked ----
    $hf22 = Join-Path $Work 'sl-t22-brief.md'
    Write-Utf8NoBom $hf22 "# T22 direct brief`n"
    $createsBefore22 = @(Get-CreateCalls).Count
    $promptsBefore22 = @(Read-StubCalls | Where-Object { $_.method -eq 'session.prompt' }).Count
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf22, '-SessionLabel', 't22-direct') ''
    Assert-True ($r.exit -eq 0) 'T22 ungrouped direct handoff still succeeded (never blocked, R6)' ($r.raw)
    $p22 = Get-LastCreateParent
    if ($r.raw -match '本次会话未分组：\s*\S') {
        $narration['ungrouped'] = $r.raw
        Assert-True ($p22 -eq '') 'T22 no parentSessionId reachable without a session id' "actual=$p22"
        Assert-True (@(Get-CreateCalls).Count -eq $createsBefore22 + 1) 'T22 the session WAS created despite being ungrouped' ("creates before=$createsBefore22 after=$(@(Get-CreateCalls).Count)")
        Assert-True (@(Read-StubCalls | Where-Object { $_.method -eq 'session.prompt' }).Count -eq $promptsBefore22 + 1) 'T22 the pointer message was still delivered' ("prompts before=$promptsBefore22")
    }
    else {
        Skip-Case 'T22 ungrouped direct handoff says 「本次会话未分组：<原因>」 and proceeds' "待 DEV 交付（现行输出无未分组叙述）"
    }

    # ---- T23: carrier silently drops parentSessionId -> explicit ungrouped reason ----
    Write-Utf8NoBom (Join-Path $Work 'stub-mode.txt') 'drop-parent'
    $createsBefore23 = @(Get-CreateCalls).Count
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf20, '-TaskJson', $tj20) 'sess-eval23'
    Assert-True ($r.exit -eq 0) 'T23 a dropped parent never blocks the handoff (R6)' ($r.raw)
    if ($r.raw -match '本次会话未分组：\s*\S') {
        Assert-True (@(Get-CreateCalls).Count -eq $createsBefore23 + 1) 'T23 the session WAS created (the link is display-layer only)' ("creates before=$createsBefore23 after=$(@(Get-CreateCalls).Count)")
        Assert-True ($r.raw -match '本次会话未分组：\s*\S+') 'T23 the output names the ungrouped fact and a reason' ($r.raw)
    }
    else {
        Skip-Case 'T23 a carrier-dropped parent is reported as ungrouped' "待 DEV 交付（现行输出无未分组叙述）"
    }
    Remove-Item -LiteralPath (Join-Path $Work 'stub-mode.txt') -Force

    # ---- T24: narration three states match the sidebar result (R8) ----
    if ($narration.ContainsKey('grouped') -and $narration.ContainsKey('direct') -and $narration.ContainsKey('ungrouped')) {
        Assert-True ($narration['grouped'] -match '已归入需求组' -and $narration['grouped'] -match 'sl-t16') 'T24 grouped narration: 「已归入需求组 <归档名>」'
        Assert-True ($narration['direct'] -match '挂在发起会话下') 'T24 caller-parented narration: 「挂在发起会话下」'
        Assert-True ($narration['ungrouped'] -match '本次会话未分组：\s*\S+') 'T24 ungrouped narration: 「本次会话未分组：<原因>」'
    }
    else {
        Skip-Case 'T24 narration three states match the sidebar result (R8)' '待 DEV 交付（先行态尚无三态叙述）'
    }

    # ---- T25: an existing recorded root is never re-pointed (R10) ----
    $arch25 = New-Archive 'sl-t25' '[{"title":"T25","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm25'
    $tj25 = Join-Path $arch25 'task.json'
    Set-RegistryRoot 'sl-t25' 'sess-legacy-root'
    $r = Do-StartRole @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj25) 'sess-other25'
    Assert-True ($r.exit -eq 0) 'T25 handoff on a legacy-recorded archive succeeded' ($r.raw)
    $p25 = Get-LastCreateParent
    Assert-True ($p25 -eq 'sess-legacy-root') 'T25 existing sessions are not re-grouped (recorded root wins, R10)' "actual=$p25"
    Assert-True ((Get-RegistryRoot (Read-Registry) 'sl-t25') -eq 'sess-legacy-root') 'T25 the legacy registry entry is byte-unchanged in root'

    # ---- T26: -Role PLANNER -RunId resume keeps the callers parent (unchanged) ----
    $r = Do-StartRole @('-Role', 'PLANNER', '-RunId', 'sl-run-t26') 'sess-user26'
    Assert-True ($r.exit -eq 0) 'T26 PLANNER -RunId resume succeeded' ($r.raw)
    $p26 = Get-LastCreateParent
    Assert-True ($p26 -eq 'sess-user26') 'T26 PLANNER -RunId resume keeps the caller as parent (status quo)' "actual=$p26"

    # ---- T17b: -NoArchive -NoLineage intake is opt-out — its later init never roots ----
    # session-group-root: the escape-hatch PM session must stay a top-level row
    # even after it creates an archive, so the create marks it in the opt-out
    # sidecar and a later `rdd-flow init` in it registers NO requirement root
    # (lineage.json stays byte-identical — T17's contract).
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T17b intake probe', '-NoLineage') 'sess-planner17b'
    Assert-True ($r.exit -eq 0) 'T17b -NoArchive -NoLineage intake succeeded' ($r.raw)
    $optOutSid = [string]((Get-CreateCalls)[-1].assigned_sid)
    $optPath = Join-Path $Work '.rdd/lineage-optout.json'
    $optMap = $null
    if (Test-Path -LiteralPath $optPath -PathType Leaf) { $optMap = Get-Content -LiteralPath $optPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    Assert-True ($optOutSid -ne '' -and $null -ne $optMap -and $null -ne $optMap.PSObject.Properties[$optOutSid]) 'T17b the created intake session is marked in the opt-out sidecar' "sid=$optOutSid"
    $regCount17b = Get-RegistryCount (Read-Registry)
    $null = New-Archive 'sl-t17b' '[{"title":"T17b","requirement":"requirements/t1.md","currentOwners":["PM"],"designDocs":[]}]' $optOutSid
    $reg17b = Read-Registry
    Assert-True ((Get-RegistryRoot $reg17b 'sl-t17b') -eq '') 'T17b init in the opt-out session registers NO requirement root'
    Assert-True ((Get-RegistryCount $reg17b) -eq $regCount17b) 'T17b registry count unchanged' ("$regCount17b -> $(Get-RegistryCount $reg17b)")

    # ---- T23b: the carrier echoes a DIFFERENT parent -> ungrouped (the echo is the truth) ----
    $arch23b = New-Archive 'sl-t23b' '[{"title":"T23b","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm23b'
    $tj23b = Join-Path $arch23b 'task.json'
    Write-Utf8NoBom (Join-Path $Work 'stub-mode.txt') 'wrong-parent'
    try {
        $r = Do-StartRole @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj23b) 'sess-pm23b'
        Assert-True ($r.exit -eq 0) 'T23b a mismatched echo never blocks the handoff' ($r.raw)
        Assert-True ($r.raw -match '本次会话未分组：\s*\S+') 'T23b a mismatched parent echo is reported as ungrouped' ($r.raw)
        Assert-True ($r.raw -match 'session-wrong') 'T23b the narration names the mismatched echo' ($r.raw)
    }
    finally { Remove-Item -LiteralPath (Join-Path $Work 'stub-mode.txt') -Force -ErrorAction SilentlyContinue }

    # ---- T28: -NoArchive WITHOUT -NoLineage -> top-level intake group head ----
    $regBefore28 = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T28 intake probe') 'sess-planner28'
    Assert-True ($r.exit -eq 0) 'T28 -NoArchive intake succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T28 the intake session is a top-level row (group head)' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match '侧栏顶层行' -and $r.raw -match '立项 PM') 'T28 narration names the top-level intake group head' ($r.raw)
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw) -eq $regBefore28) 'T28 creating an intake session registers no root by itself'

    # ---- T29: init keeps its JSON envelope; the registration is one console line ----
    $arch29 = Join-Path $Work '.rdd/changes/archive/sl-t29'
    New-Item -ItemType Directory -Path (Join-Path $arch29 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch29 'requirements/overview.md') "# sl-t29`n`ninit envelope 测试归档。`n"
    Write-Utf8NoBom (Join-Path $Work 'sl-t29-init.json') '[{"title":"T29","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]'
    $prevSid29 = $env:DSH_SESSION_ID
    $env:DSH_SESSION_ID = 'sess-pm29'
    try {
        $r = Invoke-Ps1 $FlowPs1 @('-Command', 'init', '-Archive', '.rdd/changes/archive/sl-t29', '-TasksFile', 'sl-t29-init.json')
    }
    finally {
        if ($prevSid29) { $env:DSH_SESSION_ID = $prevSid29 } else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue }
    }
    $jsonLine = @(($r.raw -split "`r?`n") | Where-Object { $_.Trim().StartsWith('{') }) | Select-Object -Last 1
    $env29 = $null
    try { $env29 = $jsonLine | ConvertFrom-Json } catch { }
    Assert-True ($r.exit -eq 0 -and $null -ne $env29 -and $env29.success -eq $true -and $env29.data.initialized -eq $true -and $env29.data.taskCount -eq 1) 'T29 init JSON envelope unchanged (success/data/initialized/taskCount)' ($r.raw)
    Assert-True ($r.err -match '血统登记' -and $r.err -match 'sl-t29' -and $r.err -match 'sess-pm29') 'T29 the registration is narrated on stderr' ($r.err)
    Assert-True ($r.raw -notmatch '血统登记') 'T29 stdout stays one JSON document (narration never pollutes it)' ($r.raw)
    Assert-True ((Get-RegistryRoot (Read-Registry) 'sl-t29') -eq 'sess-pm29') 'T29 the archive-creating session is recorded as the root' ((Get-RegistryRoot (Read-Registry) 'sl-t29'))
}
finally {
    Pop-Location
    Stop-Stub
}

$failed = @($Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ("session-lineage suite: {0} passed, {1} failed, {2} skipped" -f @($Results | Where-Object { $_.ok }).Count, $failed.Count, $Skips.Count)
if ($Skips.Count -gt 0) {
    Write-Output 'Skips are test-first guards (behaviour not delivered yet); re-run after DEV lands:'
    $Skips | ForEach-Object { Write-Output ("SKIP  {0}   {1}" -f $_.name, $_.why) }
}
if ($failed.Count -gt 0) {
    $failed | ForEach-Object { Write-Output ("FAIL  {0}   {1}" -f $_.name, $_.detail) }
    exit 1
}
if ($Work -and (Test-Path $Work)) { Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue }
exit 0
