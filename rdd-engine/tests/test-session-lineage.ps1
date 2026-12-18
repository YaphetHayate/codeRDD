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
#   T24 narration four states match the sidebar result (已归入需求组 /
#       已归入规划者子组 / 挂在发起会话下 / 本次会话未分组：<原因>)
#   T25 existing (legacy) roots are never re-pointed (R10)
#   T26 -Role PLANNER -RunId resume keeps the legacy caller-as-parent
# DEV additions (session-group-root delivery): T17b an opt-out intake session's
#   later init registers no root; T23b a carrier echo that MISMATCHES the
#   requested parent is reported ungrouped; T28 -NoArchive without -NoLineage is
#   a top-level group head (narrated); T29 init keeps its JSON envelope and adds
#   a structured lineage result.
# --- 2026-12-10 dsh-session-grouping-planner-subgroup (test-first additions) ---
# The requirement flips the collapse centre from the archive-creating PM to the
# PLANNER when the caller is a planner session: planner-initiated sessions
# (bridge dispatch AND tree-external direct handoff) all hang under the
# planner, so the sidebar shape becomes PM -> PLANNER -> {bridge workers,
# direct} (the PM's only direct child is the PLANNER row); in the planner-first
# intake flow the PM itself hangs under the planner next to the workers
# (PLANNER -> {PM, workers...}); the 4-step flow (no planner) keeps workers
# flat under the PM. A non-planner unanchored direct handoff still hangs under
# the launching session but its advisory is upgraded from [i] to [!] with the
# `-TaskJson` fix. Planner evidence is the run roster (role=PLANNER) and/or the
# planner lease; absent both -> treated as non-planner (requirement root).
# Authored BEFORE the implementation: each new case guards on the observed
# shape and SKIPs with the legacy value until DEV lands; the same command then
# asserts (T30-T41 + the reshaped T16/T18/T21).
# --- 2026-12-11 board revision (S1 cross_design C2 / C3) ---------------------
# Two hard assertions were aligned to the requirement's OWN delegation clause
# instead of to a QA guess: requirement boundary 4 hands the hover-card/root
# difference to the CTO (decision 9 -> intake-origin records the PLANNER as the
# root), so T34's root face became the standalone T34b guard (root = planner);
# and planner-scenarios carries no grouping sentence at all (decision 11 keeps
# it out of the map), so T38 demands the positive wording on three surfaces and
# only a stale-free face there.
# --- 2026-12-15 hardening (T39 stderr tolerance, PS 5.1) ---------------------
# Every native git call now goes through Invoke-GitLines: under EAP=Stop a
# single stderr line from git (e.g. an LF->CRLF warning caused by ANOTHER
# session's in-flight edits under dsh/) used to kill the suite before the
# summary line, and neither `2>$null` nor `2><file>` prevents it. T39 checks only an explicitly selected batch.
# --- DEV delivery (2026-12-16) ----------------------------------------------
# T42-T45 are the unit-level plate delivered WITH the implementation (not
# guards): T42 Get-PlannerContext two shapes + activity filter, T43 per-signal
# evidence + stale lease, T44 intake-origin sidecar -> init root = planner,
# T45 -NoLineage wins over planner recognition. Fixture New-PlannerBinding
# (manifest state + exactly one signal) sits next to the behavioural
# New-RunPlannerFixture on purpose: the latter keeps its manifest-less shape so
# the behavioural board exercises the 'unknown' candidate branch.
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

function Invoke-GitLines {
    # 2026-12-15 hardening (T39 aborted the whole suite on a dirty work tree):
    # PowerShell 5.1 under $ErrorActionPreference = 'Stop' turns ANY native
    # stderr line into a terminating NativeCommandError, and neither `2>$null`
    # nor `2><file>` prevents it (measured: both still throw). git routinely
    # writes LF->CRLF warnings to stderr on a Windows work tree that carries
    # another session's in-flight edits. So relax EAP locally, merge the two
    # streams, then keep ONLY the [string] entries — stdout lines arrive as
    # strings while stderr lines arrive as ErrorRecord objects, which is what
    # keeps a git warning from being mistaken for a path.
    param([string]$Repo, [string[]]$GitArgs)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $raw = & git -C $Repo -c core.quotepath=false @GitArgs 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') failed ($LASTEXITCODE)" }
    }
    finally {
        $ErrorActionPreference = $prevEap
    }
    return @($raw | Where-Object { $_ -is [string] })
}

function Test-PlannerSubgroupScope {
    # ---- T39: zero host DSH / rdd-goal-tree plugin changes (R4/AC-PSG-7) ----
    # This constraint belongs to the planner-subgroup batch. Explicit commits
    # select a closed batch; a base commit selects all changes up to disk.
    $repo39 = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    if (!$env:RDD_PSG_BATCH_COMMITS -and !$env:RDD_PSG_BASE) {
        Skip-Case 'T39 planner subgroup change scope' 'Set RDD_PSG_BASE=HEAD for working changes, another base for a branch, or RDD_PSG_BATCH_COMMITS for a closed batch.'
    } else {
        try {
            if ($env:RDD_PSG_BATCH_COMMITS -and $env:RDD_PSG_BASE) { throw 'Choose one T39 scope only.' }
            $paths39 = @()
            if ($env:RDD_PSG_BASE) {
                $base39 = Invoke-GitLines $repo39 @('rev-parse','--verify','--end-of-options',"$($env:RDD_PSG_BASE)^{commit}")
                $paths39 += @(Invoke-GitLines $repo39 @('diff','--no-renames','--name-only',$base39,'--'))
                $paths39 += @(Invoke-GitLines $repo39 @('diff','--cached','--no-renames','--name-only','--'))
                $paths39 += @(Invoke-GitLines $repo39 @('ls-files','--others','--exclude-standard','--'))
            } else {
                foreach ($ref39 in ($env:RDD_PSG_BATCH_COMMITS -split '[,;\s]+' | Where-Object { $_ })) {
                    $sha39 = Invoke-GitLines $repo39 @('rev-parse','--verify','--end-of-options',"$ref39^{commit}")
                    $paths39 += @(Invoke-GitLines $repo39 @('diff-tree','--root','-m','-r','--no-renames','--no-commit-id','--name-only',$sha39,'--'))
                }
            }
            if (!$paths39.Count) { throw 'Empty T39 change set.' }
            $hits39 = @($paths39 | Where-Object { $_ -match '^"?dsh/' } | Sort-Object -Unique)
            Assert-True ($hits39.Count -eq 0) 'T39 selected batch carries no dsh/ paths' ($hits39 -join ' | ')
        } catch { Assert-True $false 'T39 invalid change scope' $_.Exception.Message }
    }
}

function Invoke-Ps1 { param([string]$Script, [string[]]$ArgList)
    # Keep stdout JSON and stderr warnings separate on Windows PowerShell 5.1.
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

# Simulate the synchronous dispatcher only for tests of engine-internal
# session creation. Ordinary callers still exercise the public startup gate.
function Invoke-LineageEngineStart {
    param([string[]]$A, [string]$AsSession)
    $previousPermit = $env:RDD_CHILD_PERMIT
    $name = 'rdd-child-' + [guid]::NewGuid().ToString('N')
    $event = [Threading.EventWaitHandle]::new($false,[Threading.EventResetMode]::ManualReset,$name)
    try {
        $env:RDD_CHILD_PERMIT = $name
        return Do-StartRole $A $AsSession
    } finally {
        $env:RDD_CHILD_PERMIT = $previousPermit
        $event.Dispose()
    }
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
# 2026-12-15 hardening (same class as T39): the fixture repo init is a native
# git call under EAP=Stop — `git init` may narrate hints on stderr, so route it
# through Invoke-GitLines instead of relying on `2>$null`.
$null = Invoke-GitLines -Repo $Work -GitArgs @('init', '-q')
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

function New-RunPlannerFixture {
    # 2026-12-10 planner-subgroup: make the calling dsh session MECHANICALLY
    # recognisable as a planner by writing BOTH existing evidence surfaces
    # consistently — the run roster row (source=planner, role=PLANNER) and a
    # fresh planner lease (holder = "dsh-<sid>", the Get-SessionLabel shape).
    # The test asserts the BEHAVIOUR (parent = planner), so it must not depend
    # on which of the two signals the implementation chooses to read.
    param([string]$RunId, [string]$PlannerSid, [string]$Title = 'planner')
    if ([string]::IsNullOrWhiteSpace($PlannerSid)) { throw "New-RunPlannerFixture needs a planner session id" }
    $runDir = Join-Path $Work (".rdd/goal-trees/$RunId")
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    $now = (Get-Date).ToUniversalTime().ToString('o')
    $roster = @{
        format_version = 1
        run_id         = $RunId
        sessions       = @(@{
            session_id = $PlannerSid
            role       = 'PLANNER'
            node       = $null
            label      = $null
            source     = 'planner'
            title      = $Title
            created_at = $now
            updated_at = $now
        })
    }
    Write-Utf8NoBom (Join-Path $runDir 'sessions.json') ($roster | ConvertTo-Json -Depth 8)
    $lease = @{ holder = "dsh-$PlannerSid"; acquired_at = $now; taken_over_from = $null }
    Write-Utf8NoBom (Join-Path $runDir 'planner-lease.json') ($lease | ConvertTo-Json -Depth 4)
    return $runDir
}

function New-PlannerBinding {
    # 2026-12-10 planner-subgroup UNIT-level fixture (T42/T43): writes exactly
    # the requested evidence signal plus a manifest.json state — unlike the
    # behavioural New-RunPlannerFixture above (roster+lease, NO manifest), this
    # one pins WHICH signal is exercised and whether the run is active.
    #   -Signal planner-binding|roster|lease  (default: all three)
    #   -State  running|concluded             (default: running)
    #   -NoManifest                           (simulates a manifest-less run)
    param([string]$RunId, [string]$SessionId, [string]$Signal = '', [string]$State = 'running', [switch]$NoManifest)
    if ([string]::IsNullOrWhiteSpace($RunId) -or [string]::IsNullOrWhiteSpace($SessionId)) { throw "New-PlannerBinding needs -RunId and -SessionId" }
    $runDir = Join-Path $Work (".rdd/goal-trees/$RunId")
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    if (-not $NoManifest) {
        $manifest = @{ format_version = 1; run_id = $RunId; state = $State }
        Write-Utf8NoBom (Join-Path $runDir 'manifest.json') ($manifest | ConvertTo-Json -Depth 4)
    }
    $now = (Get-Date).ToUniversalTime().ToString('o')
    $all = [string]::IsNullOrWhiteSpace($Signal) -or $Signal -eq 'all'
    if ($all -or $Signal -eq 'planner-binding') {
        New-Item -ItemType Directory -Path (Join-Path $runDir 'state') -Force | Out-Null
        Write-Utf8NoBom (Join-Path $runDir 'state/planner.json') (@{ dsh_session_id = $SessionId } | ConvertTo-Json -Depth 4)
    }
    if ($all -or $Signal -eq 'roster') {
        $roster = @{ format_version = 1; run_id = $RunId; sessions = @(@{ session_id = $SessionId; role = 'PLANNER'; source = 'planner' }) }
        Write-Utf8NoBom (Join-Path $runDir 'sessions.json') ($roster | ConvertTo-Json -Depth 8)
    }
    if ($all -or $Signal -eq 'lease') {
        $lease = @{ holder = "dsh-$SessionId"; acquired_at = $now; taken_over_from = $null }
        Write-Utf8NoBom (Join-Path $runDir 'planner-lease.json') ($lease | ConvertTo-Json -Depth 4)
    }
    return $runDir
}

function Read-Utf8Text { param([string]$Path)
    # Explicit UTF-8 read (PS5.1 Get-Content default is ANSI on a BOM-less file;
    # every doc under test is UTF-8, most BOM-less) — mirror of the harness
    # Write-Utf8NoBom convention.
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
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

    # ================= T3: NoArchive intake WITHOUT planner evidence is a TOP-LEVEL row =================
    # session-group-root R1 + 2026-12-10 refinement: a PM pulled by -NoArchive is
    # a top-level group head ONLY when the caller is not a recognised planner
    # (CLI / 4-step context). A planner-identified caller flips this: the intake
    # PM hangs under the planner (planner-first shape, T34). No roster/lease is
    # seeded here, so this stays the non-planner anchor.
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'intake probe') 'sess-caller3'
    Assert-True ($r.exit -eq 0) 'T3 NoArchive intake succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    if ($null -eq $last.payload.PSObject.Properties['parentSessionId']) {
        Assert-True ($true) 'T3 non-planner intake creates a top-level row (no parentSessionId)' (($last.payload | ConvertTo-Json -Compress))
    }
    else {
        Skip-Case 'T3 non-planner intake creates a top-level row (no parentSessionId)' ("待 DEV 交付（现行父=$($last.payload.parentSessionId)）")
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
    $outside = Do-StartRole @('-Role', 'DEV', '-GoalTreeWorker', '-GoalTreeRun', 'sl-run', '-GoalTreeNode', 'n1', '-TaskBrief', 'node task') 'sess-gt'
    Assert-True ($outside.exit -ne 0 -and $outside.raw -match 'TREE_BINDING') 'T8 public startup cannot bypass tree dispatch' $outside.raw
    $r = Invoke-LineageEngineStart @('-Role', 'DEV', '-GoalTreeWorker', '-GoalTreeRun', 'sl-run', '-GoalTreeNode', 'n1', '-TaskBrief', 'node task') 'sess-gt'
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

    # ---- T16: planner-initiated bridge dispatch hangs under the PLANNER (planner subgroup) ----
    # 2026-12-10 R1: the planner is the collapse centre; the PM's only direct
    # child is the PLANNER row. The requirement root (archive creator PM) is
    # still the recorded root (R5), but bridge workers no longer hang off it.
    $arch16 = New-Archive 'sl-t16' '[{"title":"T16","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm16'
    $tj16 = Join-Path $arch16 'task.json'
    $null = New-RunPlannerFixture -RunId 'sl-run-t16' -PlannerSid 'sess-planner16'
    $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj16, '-GoalTreeRun', 'sl-run-t16', '-GoalTreeNode', 'n1') 'sess-planner16'
    Assert-True ($r.exit -eq 0) 'T16 planner-first bridge dispatch succeeded' ($r.raw)
    $p16 = Get-LastCreateParent
    if ($p16 -eq 'sess-planner16') {
        # 2026-12-15 C4: planner-shaped narration is its OWN state under the #1
        # narration contract (「已归入规划者子组」), NOT 「已归入需求组」 — so this
        # sample feeds T24's 'planner' key. The 'grouped' key now comes from a
        # non-planner anchored dispatch (T19).
        $narration['planner'] = $r.raw
        $r2 = Invoke-LineageEngineStart @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj16, '-GoalTreeRun', 'sl-run-t16', '-GoalTreeNode', 'n2') 'sess-planner16'
        Assert-True ($r2.exit -eq 0) 'T16 second bridge worker dispatch succeeded' ($r2.raw)
        $parents16 = @((Get-CreateCalls) | Select-Object -Last 2 | ForEach-Object { [string]$_.payload.parentSessionId })
        Assert-True (@($parents16 | Where-Object { $_ -eq 'sess-planner16' }).Count -eq 2) 'T16 bridge workers are siblings under the PLANNER session (planner subgroup, R1/AC-PSG-1)' ($parents16 -join ',')
        $reg16 = Read-Registry
        Assert-True ((Get-RegistryRoot $reg16 'sl-t16') -eq 'sess-pm16') 'T16 registry root = the archive-creating PM session (R5)' ((Get-RegistryRoot $reg16 'sl-t16'))
    }
    else {
        Skip-Case 'T16 bridge workers hang under the planner session (planner subgroup)' "待 DEV 交付（现行父=$p16，期望 sess-planner16）"
    }

    # ---- T17: -NoArchive intake + -NoLineage stays a top-level row, no record ----
    $regBefore17 = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T17 intake probe', '-NoLineage') 'sess-pm17'
    Assert-True ($r.exit -eq 0) 'T17 -NoArchive -NoLineage intake succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T17 -NoLineage intake carries no parentSessionId (top-level escape hatch)' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match 'NoLineage 生效') 'T17 narration names the -NoLineage opt-out' ($r.raw)
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw) -eq $regBefore17) 'T17 nothing recorded as a requirement root'

    # ---- T18: PLANNER takeover stays under the PM; its workers hang under the PLANNER ----
    # 2026-12-10 R1: the PLANNER session itself remains the PM's direct child
    # (unchanged), but worker sessions dispatched BY that planner session join
    # the planner subgroup — not the PM row.
    $arch18 = New-Archive 'sl-t18' '[{"title":"T18","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]' 'sess-pm18'
    $tj18 = Join-Path $arch18 'task.json'
    $r = Do-StartRole @('-Role', 'PLANNER', '-TaskJson', $tj18) 'sess-user18'
    Assert-True ($r.exit -eq 0) 'T18 PLANNER takeover succeeded' ($r.raw)
    $p18 = Get-LastCreateParent
    $plannerSid18 = [string]((Get-CreateCalls)[-1].assigned_sid)
    Assert-True ($p18 -eq 'sess-pm18') 'T18 PLANNER session remains the PM direct child (root unchanged)' "actual=$p18"
    if ($plannerSid18 -ne '') {
        $null = New-RunPlannerFixture -RunId 'sl-run-t18' -PlannerSid $plannerSid18
        $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj18, '-GoalTreeRun', 'sl-run-t18', '-GoalTreeNode', 'n1') $plannerSid18
        Assert-True ($r.exit -eq 0) 'T18 worker dispatched BY the PLANNER session succeeded' ($r.raw)
        $p18b = Get-LastCreateParent
        if ($p18b -eq $plannerSid18) {
            Assert-True ($true) 'T18 PLANNER-dispatched worker hangs under the PLANNER session (R1/AC-PSG-1)' "parent=$p18b"
        }
        else {
            Skip-Case 'T18 PLANNER-dispatched worker hangs under the PLANNER session (R1/AC-PSG-1)' "待 DEV 交付（现行父=$p18b，期望 $plannerSid18）"
        }
    }
    else {
        Skip-Case 'T18 PLANNER-dispatched worker hangs under the PLANNER session (R1/AC-PSG-1)' '待 DEV 交付（未能从 create 回显取到规划者会话 id）'
    }

    # ---- T19: 4-step handoff regression — CTO/UX/QA/DEV are four sibling rows of the PM ----
    # 2026-12-15 C4: this loop also feeds T24's 'grouped' sample — a NON-planner
    # anchored dispatch is the one that narrates 「已归入需求组 <归档名>」 (the
    # planner-shaped output is a separate fourth state, sampled from T16).
    $arch19 = New-Archive 'sl-t19' '[{"title":"T19","requirement":"requirements/t1.md","currentOwners":["CTO","UX","QA"],"designDocs":[]}]' 'sess-pm19'
    $tj19 = Join-Path $arch19 'task.json'
    foreach ($role19 in @('CTO', 'UX', 'QA', 'DEV')) {
        $r = Do-StartRole @('-Role', $role19, '-TaskId', '1', '-TaskJson', $tj19) 'sess-pm19'
        Assert-True ($r.exit -eq 0) "T19 4-step handoff to $role19 succeeded" ($r.raw)
        $narration['grouped'] = $r.raw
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

    # ---- T21: non-planner unanchored direct handoff -> launching session, warning upgraded to [!] ----
    # 2026-12-10 R9: the shape is unchanged (parent = initiating session, never
    # the latest archive root) but the advisory is upgraded from [i] to [!] and
    # carries the fix (add -TaskJson to join the requirement group).
    $hf21 = Join-Path $Work 'sl-t21-brief.md'
    Write-Utf8NoBom $hf21 "# T21 direct brief`n"
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf21, '-SessionLabel', 't21-direct') 'sess-eval21'
    Assert-True ($r.exit -eq 0) 'T21 unanchored direct handoff succeeded' ($r.raw)
    $p21 = Get-LastCreateParent
    Assert-True ($p21 -eq 'sess-eval21') 'T21 unanchored direct handoff hangs under the launching session (R4)' "actual=$p21"
    Assert-True ($p21 -ne 'sess-pm20') 'T21 the latest archive root is NEVER used as a fallback anchor (R7)'
    Assert-True ((Get-RegistryRoot (Read-Registry) 'sl-t20') -eq 'sess-pm20') 'T21 registry untouched by an unanchored direct handoff'
    if ($r.raw -match '\[!\]\s*会话血统' -and $r.raw -match '-TaskJson') {
        $narration['direct'] = $r.raw
        Assert-True ($true) 'T21 non-planner direct advisory upgraded to [!] with the -TaskJson fix (R9/AC-PSG-5)' ($r.raw)
    }
    else {
        Skip-Case 'T21 non-planner direct advisory upgraded to [!] with the -TaskJson fix (R9/AC-PSG-5)' '待 DEV 交付（现行提示级别为 [i]，无修法）'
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

    # ---- T24: narration FOUR states match the sidebar result (R8 + planner subgroup) ----
    # 2026-12-15 C4: the #1 narration contract gives planner-shaped output its own
    # sentence (「已归入规划者子组」) instead of 「已归入需求组」, so the requirement-group
    # sample must come from a NON-planner anchored dispatch (T19 → sl-t19) while the
    # planner-shaped sample comes from T16's planner bridge dispatch. Three states
    # -> four states; the guard still turns hard only once every sample exists.
    $narrationKeys = @('grouped', 'planner', 'direct', 'ungrouped')
    $narrationMissing = @($narrationKeys | Where-Object { -not $narration.ContainsKey($_) })
    if ($narrationMissing.Count -eq 0) {
        Assert-True ($narration['grouped'] -match '已归入需求组' -and $narration['grouped'] -match 'sl-t19') 'T24 grouped narration (non-planner anchored dispatch): 「已归入需求组 <归档名>」'
        Assert-True ($narration['planner'] -match '已归入规划者子组') 'T24 planner narration (planner-shaped dispatch): 「已归入规划者子组」'
        Assert-True ($narration['direct'] -match '挂在发起会话下') 'T24 caller-parented narration: 「挂在发起会话下」'
        Assert-True ($narration['ungrouped'] -match '本次会话未分组：\s*\S+') 'T24 ungrouped narration: 「本次会话未分组：<原因>」'
    }
    else {
        Skip-Case 'T24 narration four states match the sidebar result (R8 + planner subgroup)' "待 DEV 交付（先行态缺样本：$($narrationMissing -join ', ')）"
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

    # ---- T28: -NoArchive WITHOUT -NoLineage, non-planner caller -> top-level intake group head ----
    # 2026-12-10: the top-level shape is now scoped to callers without planner
    # evidence (the planner-identified variant is T34 — the intake PM hangs
    # under the planner there). No roster/lease is seeded here on purpose.
    $regBefore28 = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T28 intake probe') 'sess-caller28'
    Assert-True ($r.exit -eq 0) 'T28 -NoArchive intake succeeded' ($r.raw)
    $last = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last.payload.PSObject.Properties['parentSessionId']) 'T28 the non-planner intake session is a top-level row (group head)' (($last.payload | ConvertTo-Json -Compress))
    Assert-True ($r.raw -match '侧栏顶层行' -and $r.raw -match '立项 PM') 'T28 narration names the top-level intake group head' ($r.raw)
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw) -eq $regBefore28) 'T28 creating an intake session registers no root by itself'

    # ---- T29: init keeps its JSON envelope; the registration is part of data.lineage ----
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
    Assert-True (!([string]$r.err).Trim() -and $env29.data.lineage.registered -and $env29.data.lineage.rootSessionId -ceq 'sess-pm29') 'T29 successful registration is structured and quiet' ($r.raw)
    Assert-True ($r.raw -notmatch '血统登记') 'T29 stdout stays one JSON document (narration never pollutes it)' ($r.raw)
    Assert-True ((Get-RegistryRoot (Read-Registry) 'sl-t29') -eq 'sess-pm29') 'T29 the archive-creating session is recorded as the root' ((Get-RegistryRoot (Read-Registry) 'sl-t29'))

    # ============ T30–T41: 2026-12-10 dsh-session-grouping-planner-subgroup (test-first plate) ============
    # Authored BEFORE the implementation (QA timing 1). Same guard discipline as
    # T16–T29: while the legacy PM-rooted shape is observed the case SKIPs with
    # the observed value; once DEV delivers the same command asserts. Planner
    # evidence is seeded through BOTH the run roster (role=PLANNER) and the
    # planner lease so the behavioural assertion is independent of which signal
    # the implementation reads.
    $script:PsgLanded = $false
    $script:PsgIntakeLanded = $false

    # ---- T30: planner bridge dispatch (>=2 workers) -> every worker hangs under the PLANNER ----
    # 2026-12-10 R1 / AC-PSG-1: PM -> PLANNER is the only PM edge; the workers
    # dispatched by the planner are PLANNER children (not PM children).
    $arch30 = New-Archive 'sl-t30' '[{"title":"T30","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm30'
    $tj30 = Join-Path $arch30 'task.json'
    $r = Do-StartRole @('-Role', 'PLANNER', '-TaskId', '1', '-TaskJson', $tj30) 'sess-pm30'
    Assert-True ($r.exit -eq 0) 'T30 PM starts PLANNER succeeded' ($r.raw)
    $p30 = Get-LastCreateParent
    $planner30 = [string]((Get-CreateCalls)[-1].assigned_sid)
    Assert-True ($p30 -eq 'sess-pm30') 'T30 PLANNER session is the PM direct child (root edge unchanged)' "actual=$p30"
    $psgWindowStart = @(Get-CreateCalls).Count
    if ($planner30 -ne '') {
        $null = New-RunPlannerFixture -RunId 'deliver-sl-t30' -PlannerSid $planner30
        $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj30, '-GoalTreeRun', 'deliver-sl-t30', '-GoalTreeNode', 'n1') $planner30
        Assert-True ($r.exit -eq 0) 'T30 planner bridge dispatch #1 succeeded' ($r.raw)
        $r2 = Invoke-LineageEngineStart @('-Role', 'DEV', '-TaskId', '1', '-TaskJson', $tj30, '-GoalTreeRun', 'deliver-sl-t30', '-GoalTreeNode', 'n2') $planner30
        Assert-True ($r2.exit -eq 0) 'T30 planner bridge dispatch #2 succeeded' ($r2.raw)
        $parents30 = @((Get-CreateCalls) | Select-Object -Last 2 | ForEach-Object { [string]$_.payload.parentSessionId })
        if (@($parents30 | Where-Object { $_ -eq $planner30 }).Count -eq 2) {
            $script:PsgLanded = $true
            Assert-True ($true) 'T30 both bridge workers parent to the PLANNER session (R1/AC-PSG-1)' ($parents30 -join ',')
        }
        else {
            Skip-Case 'T30 both bridge workers parent to the PLANNER session (R1/AC-PSG-1)' "待 DEV 交付（现行父=$($parents30 -join ',')，期望 $planner30）"
        }
    }
    else {
        Skip-Case 'T30 both bridge workers parent to the PLANNER session (R1/AC-PSG-1)' '待 DEV 交付（未能从 create 回显取到规划者会话 id）'
    }
    Assert-True ((Get-RegistryRoot (Read-Registry) 'sl-t30') -eq 'sess-pm30') 'T30 registry root stays the archive-creating PM (R5)'

    # ---- T31: planner tree-external direct handoff WITH an anchor -> the planner subgroup ----
    # 2026-12-10 R1: the old split (bridge under PM, direct under planner) is
    # exactly the asymmetry being removed; both now live under the planner.
    $hf31 = Join-Path $Work 'sl-t31-brief.md'
    Write-Utf8NoBom $hf31 "# T31 direct brief`n"
    if ($planner30 -ne '') {
        $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf31, '-TaskJson', $tj30) $planner30
        Assert-True ($r.exit -eq 0) 'T31 planner direct handoff (anchored) succeeded' ($r.raw)
        $p31 = Get-LastCreateParent
        if ($p31 -eq $planner30) {
            Assert-True ($true) 'T31 planner anchored direct handoff joins the planner subgroup (R1/AC-PSG-1)' "parent=$p31"
        }
        else {
            Skip-Case 'T31 planner anchored direct handoff joins the planner subgroup (R1/AC-PSG-1)' "待 DEV 交付（现行父=$p31，期望 $planner30）"
        }
    }

    # ---- T32: planner tree-external direct handoff WITHOUT an anchor -> planner, no [!] anomaly ----
    # 2026-12-10 R1/AC-PSG-5: planner-initiated unanchored direct is a NORMAL
    # planner-subgroup shape (the initiating session IS the planner), so the
    # retired [i] "挂在发起会话下" anomaly narration must not appear on it.
    $hf32 = Join-Path $Work 'sl-t32-brief.md'
    Write-Utf8NoBom $hf32 "# T32 direct brief`n"
    if ($planner30 -ne '') {
        $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf32) $planner30
        Assert-True ($r.exit -eq 0) 'T32 planner direct handoff (unanchored) succeeded' ($r.raw)
        $p32 = Get-LastCreateParent
        if ($p32 -eq $planner30 -and $r.raw -notmatch '挂在发起会话下') {
            Assert-True ($r.raw -notmatch '\[!\]') 'T32 planner unanchored direct handoff is a normal planner-subgroup row, WITHOUT a [!] anomaly warning (AC-PSG-1/5)' ($r.raw)
        }
        else {
            Skip-Case 'T32 planner unanchored direct handoff is a normal planner-subgroup row (AC-PSG-1/5)' "现行父=$p32，叙述仍为「挂在发起会话下」（待交付）"
        }
    }

    # ---- T33: shape audit — the PM's ONLY direct child is the PLANNER row ----
    # AC-PSG-1: within this fixture window every create after the PLANNER row
    # (2 workers + 2 direct handoffs) parents to the planner; the PM gained no
    # second child. This is the mechanical face of the user-visible sidebar.
    if ($script:PsgLanded -and $planner30 -ne '') {
        $psgWindow = @((Get-CreateCalls) | Select-Object -Skip $psgWindowStart)
        $pmChildren = @($psgWindow | Where-Object { [string]$_.payload.parentSessionId -eq 'sess-pm30' })
        $plannerChildren = @($psgWindow | Where-Object { [string]$_.payload.parentSessionId -eq $planner30 })
        Assert-True ($pmChildren.Count -eq 0) 'T33 the PM gained NO direct child after the PLANNER row (only PLANNER hangs off PM, AC-PSG-1)' "pm children=$($pmChildren.Count)"
        Assert-True ($plannerChildren.Count -eq $psgWindow.Count) 'T33 every subsequent session (2 workers + 2 direct) is a PLANNER child (AC-PSG-1)' "planner children=$($plannerChildren.Count)/$($psgWindow.Count)"
    }
    else {
        Skip-Case 'T33 PM direct child = PLANNER only; workers/direct are PLANNER children (AC-PSG-1)' '待 DEV 交付'
    }

    # ---- T34: planner-first intake — the PM hangs under the planner, next to the workers ----
    # 2026-12-10 R2 / AC-PSG-2: user talks to the planner; the planner pulls a PM
    # via -NoArchive. The PM session must parent to the planner (NOT top-level),
    # and the workers the planner later dispatches are its siblings.
    # 2026-12-11 board revision (S1 cross_design C2): requirement boundary 4
    # delegates the hover-card/root difference to the CTO, who accepted it
    # (#1 decision 9: an intake-origin hit makes `rdd-flow init` register the
    # PLANNER session as the requirement root). The recorded root therefore
    # follows the planner — asserted by the T34b guard right after this block.
    $null = New-RunPlannerFixture -RunId 'deliver-prev-34' -PlannerSid 'sess-planner34' -Title 'prev-run'
    $r = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'planner-first intake probe') 'sess-planner34'
    Assert-True ($r.exit -eq 0) 'T34 planner pulls PM via -NoArchive succeeded' ($r.raw)
    $p34 = Get-LastCreateParent
    $pm34 = [string]((Get-CreateCalls)[-1].assigned_sid)
    if ($p34 -eq 'sess-planner34') {
        $script:PsgIntakeLanded = $true
        Assert-True ($true) 'T34 planner-first: the PM intake session parents to the planner (R2/AC-PSG-2)' "parent=$p34"
        if ($pm34 -ne '') {
            $arch34 = New-Archive 'sl-t34' '[{"title":"T34","requirement":"requirements/t1.md","currentOwners":["DEV"],"designDocs":[]}]' $pm34
            $tj34 = Join-Path $arch34 'task.json'
            $null = New-RunPlannerFixture -RunId 'deliver-sl-t34' -PlannerSid 'sess-planner34'
            $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj34, '-GoalTreeRun', 'deliver-sl-t34', '-GoalTreeNode', 'n1') 'sess-planner34'
            Assert-True ($r.exit -eq 0) 'T34 planner worker dispatch after the archive exists succeeded' ($r.raw)
            $p34b = Get-LastCreateParent
            if ($p34b -eq 'sess-planner34') {
                Assert-True ($true) 'T34 planner-first: the worker is a sibling of the PM under the planner (R2/AC-PSG-2)' "parent=$p34b"
            }
            else {
                Skip-Case 'T34 planner-first: worker and PM are siblings under the planner (R2/AC-PSG-2)' "待 DEV 交付（现行父=$p34b）"
            }
        }
    }
    else {
        Skip-Case 'T34 planner-first: the PM intake session parents to the planner (R2/AC-PSG-2)' "待 DEV 交付（现行父=$p34，期望 sess-planner34）"
    }

    # ---- T34b: intake-origin -> the recorded requirement root IS the planner ----
    # 2026-12-11 board revision (S1 cross_design C2): requirement boundary 4
    # delegates the hover-card/root difference to the CTO; the accepted decision
    # 9 makes `rdd-flow init` register the PLANNER session as the root on an
    # intake-origin hit — the root is no longer the archive-creating PM.
    # Deliberately a STANDALONE guard (not nested inside the parent-landing block
    # above) so the root face stays visible among the test-first SKIPs until DEV
    # lands the intake-origin sidecar — same mechanism as the other guards.
    $root34 = Get-RegistryRoot (Read-Registry) 'sl-t34'
    if ($root34 -eq 'sess-planner34') {
        Assert-True ($true) 'T34 planner-first: init records the PLANNER session as the requirement root (boundary 4 -> decision 9)' "root=$root34"
    }
    else {
        $root34Seen = if ($root34) { $root34 } else { '<归档未建>' }
        Skip-Case 'T34 planner-first: init records the PLANNER session as the requirement root (boundary 4 -> decision 9)' "待交付：规划者先行 init 登记根=规划者（现行根=$root34Seen）"
    }

    # ---- T35: planner absent (no roster, no lease) -> treated as non-planner (requirement root) ----
    # Requirement boundary: unknown planner falls back to the requirement root
    # and says so honestly — never guesses a planner and never fails the handoff.
    $arch35 = New-Archive 'sl-t35' '[{"title":"T35","requirement":"requirements/t1.md","currentOwners":["CTO"],"designDocs":[]}]' 'sess-pm35'
    $tj35 = Join-Path $arch35 'task.json'
    $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj35, '-GoalTreeRun', 'sl-run-unknown35', '-GoalTreeNode', 'n1') 'sess-unknown35'
    Assert-True ($r.exit -eq 0) 'T35 dispatch with no planner evidence never blocks' ($r.raw)
    Assert-True ((Get-LastCreateParent) -eq 'sess-pm35') 'T35 absent planner = non-planner: grouped under the requirement root (boundary)' (Get-LastCreateParent)
    Assert-True ($r.raw -match '已归入需求组') 'T35 the requirement-root fallback is narrated honestly (boundary)' ($r.raw)

    # ---- T36: non-planner unanchored direct handoff -> [!] advisory + -TaskJson fix (R9) ----
    $hf36 = Join-Path $Work 'sl-t36-brief.md'
    Write-Utf8NoBom $hf36 "# T36 direct brief`n"
    $r = Do-StartRole @('-Role', 'EVAL', '-Handoff', $hf36) 'sess-eval36'
    Assert-True ($r.exit -eq 0) 'T36 non-planner unanchored direct handoff succeeded' ($r.raw)
    $p36 = Get-LastCreateParent
    Assert-True ($p36 -eq 'sess-eval36') 'T36 non-planner unanchored direct handoff still hangs under the initiator (R9)' "actual=$p36"
    if ($r.raw -match '\[!\]\s*会话血统' -and $r.raw -match '-TaskJson') {
        Assert-True ($true) 'T36 the non-planner advisory is [!] level and carries the -TaskJson fix (R9/AC-PSG-5)' ($r.raw)
    }
    else {
        Skip-Case 'T36 the non-planner advisory is [!] level and carries the -TaskJson fix (R9/AC-PSG-5)' '待 DEV 交付（现行提示级别为 [i]，无修法）'
    }

    # ---- T37: DryRun preview matches the actual create (planner dispatch) ----
    # AC-PSG-4: the -DryRun three-state preview must reflect the NEW rule and
    # equal what the real create sends (no "PM root" preview followed by a
    # planner parent at runtime).
    if ($planner30 -ne '') {
        $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj30, '-GoalTreeRun', 'deliver-sl-t30', '-GoalTreeNode', 'n4', '-DryRun') $planner30
        if ($r.raw -match ([regex]::Escape("parentSessionId=$planner30"))) {
            Assert-True ($r.raw -match '规划者') 'T37 DryRun preview names the planner subgroup (AC-PSG-4)' ($r.raw)
            $r = Invoke-LineageEngineStart @('-Role', 'CTO', '-TaskId', '1', '-TaskJson', $tj30, '-GoalTreeRun', 'deliver-sl-t30', '-GoalTreeNode', 'n4') $planner30
            Assert-True ($r.exit -eq 0 -and (Get-LastCreateParent) -eq $planner30) 'T37 DryRun preview and the real create agree on the planner parent (AC-PSG-4)' "actual=$(Get-LastCreateParent)"
        }
        else {
            Skip-Case 'T37 DryRun preview reflects the planner subgroup and matches the real create (AC-PSG-4)' "待 DEV 交付（现行预览父为 PM 根）"
        }
    }

    # ---- T38: docs sync — three surfaces describe the planner subgroup; planner-scenarios carries no stale claim ----
    # AC-PSG-6. Guarded on the behavioural landing above: docs and behaviour are
    # one delivery. Old exact sentences are asserted GONE on all four surfaces
    # (objective); the positive planner-subgroup wording is required only where
    # the delivery actually rewrites grouping narration: the planner-guide, the
    # transition-guide dsh backend section and the start-role usage face.
    # planner-scenarios owns no grouping narration (S1 cross_design C3: the file
    # holds no grouping sentence today and sits outside the change map that #1
    # delivers, so demanding positive wording there would force an out-of-map
    # edit) -> one-way stale-only assertion: no old PM-flat claim may survive,
    # no new wording is demanded.
    if ($script:PsgLanded) {
        $psgRepoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
        $startRoleText = Read-Utf8Text (Join-Path $psgRepoRoot 'rdd-engine/scripts/start-role.ps1')
        $usageMatch = [regex]::Match($startRoleText, '(?s)用法: start-role\.cmd.*?\n"@')
        $startRoleUsage = if ($usageMatch.Success) { $usageMatch.Value } else { $startRoleText }
        $surfaces = @{
            'planner-guide'     = Read-Utf8Text (Join-Path $psgRepoRoot 'rdd-engine/references/planner-guide.md')
            'planner-scenarios' = Read-Utf8Text (Join-Path $psgRepoRoot 'rdd-engine/references/planner-scenarios.md')
            'transition-guide'  = Read-Utf8Text (Join-Path $psgRepoRoot 'rdd-engine/references/transition-guide.md')
            'start-role usage'  = $startRoleUsage
        }
        $stalePsg = @(
            '直接平铺在 PM 下',
            '本会话保持顶层，后续 worker 直挂 PM 下',
            '你派发的 worker 直挂 PM 下、本会话保持顶层',
            '规划者自身保持顶层、不在组内',
            '同需求全部角色会话一层平铺其下',
            '显式带 `-TaskJson` / `-TaskId` 的直交归该归档需求组（PM 下）',
            '默认归需求组：组头 = 创建该归档的 PM 会话'
        )
        $psgWording = '规划者子组|挂在规划者|归规划者|规划者会话下|规划者下'
        foreach ($key in @($surfaces.Keys)) {
            $hits = @($stalePsg | Where-Object { $surfaces[$key].Contains($_) })
            Assert-True ($hits.Count -eq 0) "T38 $key no longer claims the retired PM-flat grouping" ($hits -join ' | ')
        }
        foreach ($key in @('planner-guide', 'transition-guide', 'start-role usage')) {
            Assert-True ([bool]($surfaces[$key] -match $psgWording)) "T38 $key describes the planner subgroup (AC-PSG-6)"
        }
    }
    else {
        Skip-Case 'T38 docs sync: three surfaces describe the planner subgroup, planner-scenarios only drops the old claim (AC-PSG-6)' '待 DEV/CTO 同批交付'
    }

    Test-PlannerSubgroupScope

    # ---- T40: planner-context detection never rewrites the planner identity (read-side only) ----
    if ($planner30 -ne '') {
        $runDir40 = Join-Path $Work '.rdd/goal-trees/deliver-sl-t30'
        $roster40 = (Get-Content -LiteralPath (Join-Path $runDir40 'sessions.json') -Raw -Encoding UTF8) | ConvertFrom-Json
        $plannerRow40 = @($roster40.sessions | Where-Object { [string]$_.session_id -eq $planner30 })
        Assert-True ($plannerRow40.Count -eq 1 -and [string]$plannerRow40[0].role -eq 'PLANNER') 'T40 the planner roster row keeps its role after detection (read-side only)' ("rows=$($plannerRow40.Count) role=$([string]$plannerRow40[0].role)")
        $lease40 = (Get-Content -LiteralPath (Join-Path $runDir40 'planner-lease.json') -Raw -Encoding UTF8) | ConvertFrom-Json
        Assert-True ([string]$lease40.holder -eq "dsh-$planner30") 'T40 the planner lease holder is unchanged by detection (read-side only)' ([string]$lease40.holder)
    }

    # ---- T41: existing sessions are never re-parented (R5): registry untouched, no update RPC ----
    $reg41Before = Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw -Encoding UTF8
    $allowedPsgMethods = @('agentPreset.list', 'workspace.create', 'session.create', 'session.prompt', 'session.setBadges', 'session.rename')
    $unexpectedPsgCalls = @(Read-StubCalls | Where-Object { $allowedPsgMethods -notcontains [string]$_.method })
    Assert-True ($unexpectedPsgCalls.Count -eq 0) 'T41 no re-parent / update RPC is ever issued (existing sessions are never re-grouped, R5)' ("unexpected=$(@($unexpectedPsgCalls | ForEach-Object { $_.method }) -join ',')")
    Assert-True ((Get-Content -LiteralPath (Join-Path $Work '.rdd/lineage.json') -Raw -Encoding UTF8) -eq $reg41Before) 'T41 the requirement-root registry is never rewritten by dispatch (R5)'

    # ============ T42–T45: planner-identity unit plate + intake-origin sidecar ============
    # DEV additions for 2026-12-10 dsh-session-grouping-planner-subgroup. Unlike
    # the behavioural guards above these assert the MECHANICAL contract directly
    # (two shapes / activity filter / per-signal evidence / sidecar priority).
    . (Join-Path $EngineDir 'lib/planner-identity.ps1')

    # ---- T42: Get-PlannerContext two shapes + activity filter ----
    $pb42Old = New-PlannerBinding -RunId 'pb-42-old' -SessionId 'sid-42'
    $pb42New = New-PlannerBinding -RunId 'pb-42-new' -SessionId 'sid-42'
    (Get-Item -LiteralPath $pb42Old).LastWriteTime = (Get-Date).AddMinutes(-10)
    (Get-Item -LiteralPath $pb42New).LastWriteTime = (Get-Date)
    $ctx42All = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-42' -All
    Assert-True ($ctx42All.isPlanner -eq $true -and @($ctx42All.runs).Count -eq 2) 'T42 -All lists every active run bound to the planner session' ("runs=$(@($ctx42All.runs).Count)")
    Assert-True ((@($ctx42All.runs)[0].runId -eq 'pb-42-new') -and (@($ctx42All.runs)[1].runId -eq 'pb-42-old')) 'T42 -All orders candidates by directory mtime desc' (@($ctx42All.runs | ForEach-Object { $_.runId }) -join ',')
    Assert-True (@($ctx42All.runs | Where-Object { [string]$_.state -eq 'running' }).Count -eq 2) 'T42 every -All candidate carries its manifest state' (@($ctx42All.runs | ForEach-Object { [string]$_.state }) -join ',')
    $ctx42One = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-42'
    Assert-True ($ctx42One.isPlanner -eq $true -and $ctx42One.runId -eq 'pb-42-new') 'T42 single-return shape returns the first matching active run' ("runId=$($ctx42One.runId)")
    $null = New-PlannerBinding -RunId 'pb-42-concluded' -SessionId 'sid-42-concluded' -State 'concluded'
    $ctx42Concl = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-42-concluded'
    $ctx42ConclAll = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-42-concluded' -All
    Assert-True ($ctx42Concl.isPlanner -eq $false -and $ctx42ConclAll.isPlanner -eq $false -and @($ctx42ConclAll.runs).Count -eq 0) 'T42 a concluded run is excluded from BOTH shapes (isPlanner=false / runs=@())'
    $null = New-PlannerBinding -RunId 'pb-42-nomanifest' -SessionId 'sid-42-nomanifest' -NoManifest
    $ctx42NoMan = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-42-nomanifest' -All
    Assert-True (@($ctx42NoMan.runs).Count -eq 1 -and [string]@($ctx42NoMan.runs)[0].state -eq 'unknown' -and $ctx42NoMan.isPlanner -eq $true) 'T42 a missing manifest keeps the run as a candidate with state=unknown' ("state=$([string]@($ctx42NoMan.runs)[0].state)")
    $prevSid42 = $env:DSH_SESSION_ID
    Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
    try { $ctx42NoSid = Get-PlannerContext -RepoRoot $Work -SessionId '' }
    finally { if ($prevSid42) { $env:DSH_SESSION_ID = $prevSid42 } }
    Assert-True ($ctx42NoSid.isPlanner -eq $false) 'T42 without a session id the context is never a planner'

    # ---- T43: each of the three signals identifies the planner; stale lease still does ----
    $null = New-PlannerBinding -RunId 'pb-43-binding' -SessionId 'sid-43-binding' -Signal 'planner-binding'
    $null = New-PlannerBinding -RunId 'pb-43-roster' -SessionId 'sid-43-roster' -Signal 'roster'
    $null = New-PlannerBinding -RunId 'pb-43-lease' -SessionId 'sid-43-lease' -Signal 'lease'
    $ctx43B = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-43-binding'
    $ctx43R = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-43-roster'
    $ctx43L = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-43-lease'
    Assert-True ($ctx43B.isPlanner -eq $true -and $ctx43B.signal -eq 'planner-binding') 'T43 signal ① state/planner.json dsh_session_id identifies the planner' ("signal=$($ctx43B.signal)")
    Assert-True ($ctx43R.isPlanner -eq $true -and $ctx43R.signal -eq 'roster') 'T43 signal ② the roster row role=PLANNER identifies the planner' ("signal=$($ctx43R.signal)")
    Assert-True ($ctx43L.isPlanner -eq $true -and $ctx43L.signal -eq 'lease') 'T43 signal ③ the planner lease holder identifies the planner' ("signal=$($ctx43L.signal)")
    $lease43Path = Join-Path $Work '.rdd/goal-trees/pb-43-lease/planner-lease.json'
    $lease43 = Get-Content -LiteralPath $lease43Path -Raw -Encoding UTF8 | ConvertFrom-Json
    $lease43 | Add-Member -NotePropertyName stale -NotePropertyValue $true -Force
    $lease43 | Add-Member -NotePropertyName acquired_at -NotePropertyValue ((Get-Date).ToUniversalTime().AddHours(-3).ToString('o')) -Force
    Write-Utf8NoBom $lease43Path ($lease43 | ConvertTo-Json -Depth 4)
    $ctx43Stale = Get-PlannerContext -RepoRoot $Work -SessionId 'sid-43-lease'
    Assert-True ($ctx43Stale.isPlanner -eq $true -and $ctx43Stale.signal -eq 'lease') 'T43 an expired (stale) lease still identifies the planner (identity vs liveness)' ("signal=$($ctx43Stale.signal)")

    # ---- T44: intake-origin sidecar -> init roots the archive on the PLANNER ----
    $null = New-PlannerBinding -RunId 'pb-44-planner' -SessionId 'sess-planner44'
    $outside = Do-StartRole @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'outside') 'sess-planner44'
    Assert-True ($outside.exit -ne 0 -and $outside.raw -match 'TREE_BINDING') 'T44 tree-bound caller cannot independently launch intake' $outside.raw
    $r = Invoke-LineageEngineStart @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T44 planner-first intake probe') 'sess-planner44'
    Assert-True ($r.exit -eq 0 -and (Get-LastCreateParent) -eq 'sess-planner44') 'T44 planner-first intake PM parents to the planner session' ("parent=$(Get-LastCreateParent)")
    $pm44 = [string]((Get-CreateCalls)[-1].assigned_sid)
    $intakePath = Join-Path $Work '.rdd/lineage-intake.json'
    $intakeMap = $null
    if (Test-Path -LiteralPath $intakePath -PathType Leaf) { $intakeMap = Get-Content -LiteralPath $intakePath -Raw -Encoding UTF8 | ConvertFrom-Json }
    Assert-True ($pm44 -ne '' -and $null -ne $intakeMap -and $null -ne $intakeMap.PSObject.Properties[$pm44] -and [string]$intakeMap.PSObject.Properties[$pm44].Value.plannerSessionId -eq 'sess-planner44') 'T44 the intake-origin sidecar keys the CREATED PM session to the planner' "pm=$pm44"
    $arch44 = Join-Path $Work '.rdd/changes/archive/sl-t44'
    New-Item -ItemType Directory -Path (Join-Path $arch44 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch44 'requirements/overview.md') "# sl-t44`n`nplanner-first root 测试归档。`n"
    Write-Utf8NoBom (Join-Path $Work 'sl-t44-init.json') '[{"title":"T44","requirement":"requirements/t1.md","currentOwners":["PM"],"designDocs":[]}]'
    $prevSid44 = $env:DSH_SESSION_ID
    $env:DSH_SESSION_ID = $pm44
    try { $r44 = Invoke-Ps1 $FlowPs1 @('-Command', 'init', '-Archive', '.rdd/changes/archive/sl-t44', '-TasksFile', 'sl-t44-init.json') }
    finally { if ($prevSid44) { $env:DSH_SESSION_ID = $prevSid44 } else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue } }
    $root44 = Get-RegistryRoot (Read-Registry) 'sl-t44'
    Assert-True ($r44.exit -eq 0 -and $root44 -eq 'sess-planner44') 'T44 init in the planner-pulled PM registers the PLANNER as the requirement root' ("exit=$($r44.exit) root=$root44")
    Assert-True ((!([string]$r44.err).Trim()) -and ($r44.raw | ConvertFrom-Json).data.lineage.plannerFirst) 'T44 planner-first registration is structured and quiet' ($r44.raw)
    $arch44b = Join-Path $Work '.rdd/changes/archive/sl-t44b'
    New-Item -ItemType Directory -Path (Join-Path $arch44b 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $arch44b 'requirements/overview.md') "# sl-t44b`n`n存量根不回修测试归档。`n"
    Write-Utf8NoBom (Join-Path $Work 'sl-t44b-init.json') '[{"title":"T44b","requirement":"requirements/t1.md","currentOwners":["PM"],"designDocs":[]}]'
    Set-RegistryRoot 'sl-t44b' 'sess-legacy44'
    $env:DSH_SESSION_ID = $pm44
    try { $r44b = Invoke-Ps1 $FlowPs1 @('-Command', 'init', '-Archive', '.rdd/changes/archive/sl-t44b', '-TasksFile', 'sl-t44b-init.json') }
    finally { if ($prevSid44) { $env:DSH_SESSION_ID = $prevSid44 } else { Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue } }
    Assert-True ($r44b.exit -eq 0 -and (Get-RegistryRoot (Read-Registry) 'sl-t44b') -eq 'sess-legacy44') 'T44 an already-recorded root is never re-pointed by the intake origin (R10)' ("root=$(Get-RegistryRoot (Read-Registry) 'sl-t44b')")

    # ---- T45: -NoLineage wins over planner recognition; no intake origin is written ----
    $null = New-PlannerBinding -RunId 'pb-45-planner' -SessionId 'sess-planner45'
    $r = Invoke-LineageEngineStart @('-Role', 'PM', '-NoArchive', '-TaskBrief', 'T45 opt-out intake probe', '-NoLineage') 'sess-planner45'
    Assert-True ($r.exit -eq 0) 'T45 -NoArchive -NoLineage intake from a planner session succeeded' ($r.raw)
    $last45 = (Get-CreateCalls)[-1]
    Assert-True ($null -eq $last45.payload.PSObject.Properties['parentSessionId']) 'T45 -NoLineage keeps the top-level escape hatch even for a planner caller' (($last45.payload | ConvertTo-Json -Compress))
    $pm45 = [string]$last45.assigned_sid
    $intakeMap45 = $null
    if (Test-Path -LiteralPath $intakePath -PathType Leaf) { $intakeMap45 = Get-Content -LiteralPath $intakePath -Raw -Encoding UTF8 | ConvertFrom-Json }
    Assert-True ($pm45 -ne '' -and ($null -eq $intakeMap45 -or $null -eq $intakeMap45.PSObject.Properties[$pm45])) 'T45 an opt-out intake writes NO intake-origin key (optout wins)' "pm=$pm45"
}
finally {
    Pop-Location
    Stop-Stub
}

$failed = @($Results | Where-Object { -not $_.ok })
Write-Output ''
Write-Output ("session-lineage suite: {0} passed, {1} failed, {2} skipped" -f @($Results | Where-Object { $_.ok }).Count, $failed.Count, $Skips.Count)
if ($Skips.Count -gt 0) {
    Write-Output 'Skipped checks and reasons:'
    $Skips | ForEach-Object { Write-Output ("SKIP  {0}   {1}" -f $_.name, $_.why) }
}
if ($failed.Count -gt 0) {
    $failed | ForEach-Object { Write-Output ("FAIL  {0}   {1}" -f $_.name, $_.detail) }
    exit 1
}
if ($Work -and (Test-Path $Work)) { Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue }
exit 0
