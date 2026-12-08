<#
.SYNOPSIS
    QA 验收套件 — 角色预设默认模型（preset-default-model）· 既有会话复用边界

.DESCRIPTION
    需求依据（AC3 生效边界）：既有会话与 -ExistingSessionId 复用会话不被改写；
    部署默认模型不变；用户手动切换模型不受影响。

    黑盒面：真实 rdd-engine/scripts/start-role.ps1 + 本地 /api 替身（零真后端）。
    断言复用分支：
      TC-E01 -ExistingSessionId 分支成功投递指针，且完全没有 session.create
      TC-E02 指针只投给指定既有会话（sessionId + queue 模式）
      TC-E03 全链路没有任何"改默认模型"类 RPC（部署默认不被触碰）
      TC-E04 复用分支不携带 preset 钉模型标记（不重建会话，自然不改写既有会话）

    运行：powershell -NoProfile -ExecutionPolicy Bypass -File .rdd/tests/preset-default-model/startrole-existing-session.ps1
    退出码 0 = 全绿。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$EngineDir = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) | Join-Path -ChildPath 'rdd-engine\scripts'
$FlowPs1 = Join-Path $EngineDir 'rdd-flow.ps1'
$StartPs1 = Join-Path $EngineDir 'start-role.ps1'
if (-not (Test-Path -LiteralPath $StartPs1)) { throw "start-role not found: $StartPs1" }

$Results = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond; detail = $Detail }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) } else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Invoke-Ps1 { param([string]$Script, [string[]]$ArgList)
    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Script) + $ArgList
    $out = & powershell @all 2>&1 | Out-String
    return @{ exit = $LASTEXITCODE; raw = $out }
}

$Work = Join-Path $env:TEMP ('preset-models-reuse-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $Work -Force | Out-Null
$StubCalls = Join-Path $Work 'stub-calls.jsonl'

# --- local /api stub (same raw-TCP shape the engine talks to) -----------------
$tcp = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
$tcp.Start(); $port = ($tcp.LocalEndpoint).Port; $tcp.Stop()
$stubJob = Start-Job -ScriptBlock {
    param($Root, $Port)
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, $Port)
    $listener.Start()
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $sid = 0
    function Log-Call { param($Root, $Method, $Payload)
        $row = @{ at = (Get-Date).ToUniversalTime().ToString('o'); method = $Method; payload = $Payload }
        [System.IO.File]::AppendAllText((Join-Path $Root 'stub-calls.jsonl'), ((ConvertTo-Json $row -Depth 10 -Compress) + "`n"), $utf8NoBom)
    }
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 10000; $stream.WriteTimeout = 10000
            $headerBytes = New-Object System.Collections.Generic.List[byte]
            $b1 = 0; $b2 = 0; $b3 = 0; $b4 = 0
            while ($true) {
                $nb = $stream.ReadByte()
                if ($nb -lt 0) { throw 'eof' }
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
            $bodyText = ''
            if ($headers.ContainsKey('content-length')) {
                $len = [int]$headers['content-length']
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
            $jsonOut = '{}'
            if ($reqParts[0] -eq 'POST' -and $rawPath.StartsWith('/api/')) {
                $method = $rawPath.Substring(5)
                $params = if ($bodyJson -and $bodyJson.payload) { $bodyJson.payload } else { $bodyJson }
                Log-Call $Root $method $params
                $value = @{}
                switch ($method) {
                    'agentPreset.list' { $value = @{ presets = @(@{ id = 'rdd-qa' }, @{ id = 'rdd-dev' }) } }
                    'workspace.create' { $value = @{ workspace = @{ workspaceId = 'stub-ws-1' } } }
                    'session.create'   { $sid++; $value = @{ sessionId = "stub-s$sid" } }
                    default            { $value = @{} }
                }
                $jsonOut = @{ result = @{ ok = $true; value = $value } } | ConvertTo-Json -Depth 10 -Compress
            }
            $bytes = [System.Text.Encoding]::UTF8.GetBytes([string]$jsonOut)
            $head = "HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
            $hb = [System.Text.Encoding]::ASCII.GetBytes($head)
            $stream.Write($hb, 0, $hb.Length); $stream.Write($bytes, 0, $bytes.Length); $stream.Flush()
        }
        catch { }
        finally { try { $client.Close() } catch { } }
    }
} -ArgumentList $Work, $port

function Read-StubCalls {
    if (-not (Test-Path -LiteralPath $StubCalls)) { return @() }
    $rows = @()
    foreach ($l in @([System.IO.File]::ReadAllLines($StubCalls) | Where-Object { $_.Trim() -ne '' })) {
        try { $rows += ,($l | ConvertFrom-Json) } catch { }
    }
    return $rows
}

try {
    $stubUp = $false
    foreach ($try in 1..40) {
        try {
            $probe = @{ rpcId = [guid]::NewGuid().ToString(); method = 'agentPreset.list'; payload = @{} } | ConvertTo-Json -Compress
            $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$port/api/agentPreset.list")
            $req.Method = 'POST'; $req.ContentType = 'application/json'; $req.Timeout = 3000
            $bb = [System.Text.Encoding]::UTF8.GetBytes($probe)
            $req.ContentLength = $bb.Length
            $s = $req.GetRequestStream(); $s.Write($bb, 0, $bb.Length); $s.Close()
            $resp = $req.GetResponse(); $resp.Close(); $stubUp = $true; break
        }
        catch { Start-Sleep -Milliseconds 250 }
    }
    Assert-True $stubUp 'T0 本地 /api 替身就绪' "port $port"

    Push-Location $Work
    try {
        $null = git init -q $Work 2>$null
        $archRel = '.rdd/changes/archive/qa-reuse'
        $archDir = Join-Path $Work $archRel
        New-Item -ItemType Directory -Path (Join-Path $archDir 'requirements') -Force | Out-Null
        Write-Utf8NoBom (Join-Path $archDir 'requirements\overview.md') "# qa-reuse`n`n复用边界验收归档。`n"
        Write-Utf8NoBom (Join-Path $archDir 'requirements\t1.md') "# 需求 1`n`n- **描述**：复用边界探针`n- **验收标准**：复用不重建。`n"
        Write-Utf8NoBom (Join-Path $Work 'tasks-init.json') '[{"title":"复用边界","requirement":"requirements/t1.md","currentOwners":["QA"],"designDocs":[]}]'
        $init = Invoke-Ps1 $FlowPs1 @('-Command', 'init', '-Archive', $archRel, '-TasksFile', 'tasks-init.json')
        Assert-True ($init.exit -eq 0) 'T0 测试归档初始化成功' ($init.raw)

        $env:DSH_WEB_URL = "http://127.0.0.1:$port"
        $env:DSH_SESSION_ID = 'sess-caller'
        $r = Invoke-Ps1 $StartPs1 @('-Role', 'QA', '-TaskId', '1', '-TaskJson', (Join-Path $archRel 'task.json'), '-ExistingSessionId', 'sess-existing')
        $calls = @(Read-StubCalls)
        $creates = @($calls | Where-Object { $_.method -eq 'session.create' })
        $prompts = @($calls | Where-Object { $_.method -eq 'session.prompt' })

        Assert-True ($r.exit -eq 0) 'TC-E01a -ExistingSessionId 分支投递成功（exit 0）' ($r.raw)
        Assert-True ($creates.Count -eq 0) 'TC-E01b 复用分支完全不创建新会话（无 session.create）' ("creates=$($creates.Count)")
        Assert-True ($prompts.Count -eq 1) 'TC-E02a 只投递一次指针' ("prompts=$($prompts.Count)")
        if ($prompts.Count -eq 1) {
            Assert-True ([string]$prompts[0].payload.sessionId -eq 'sess-existing') 'TC-E02b 指针投给指定的既有会话' ([string]$prompts[0].payload.sessionId)
            Assert-True ([string]$prompts[0].payload.mode -eq 'queue') 'TC-E02c 指针以 queue 模式投递（不打断既有会话）'
        }
        $defaultCalls = @($calls | Where-Object { [string]$_.method -match 'defaultModel|DefaultModel' })
        Assert-True ($defaultCalls.Count -eq 0) 'TC-E03 全链路无改默认模型 RPC（部署默认不变）' (($defaultCalls | ForEach-Object { $_.method }) -join ',')
        $marked = @($calls | Where-Object { $null -ne $_.payload -and $null -ne $_.payload.PSObject.Properties['modelPolicy'] })
        Assert-True ($marked.Count -eq 0) 'TC-E04 复用分支不携带钉模型标记（既有会话不被改写）' ("marked=$($marked.Count)")
        Assert-True ($r.raw -match '既有会话' -or $r.raw -match '复用会话') 'TC-E04b 输出明示走的是既有会话复用路径' ($r.raw)
    }
    finally { Pop-Location }
}
finally {
    if ($stubJob) { Stop-Job -Job $stubJob -ErrorAction SilentlyContinue; Remove-Job -Job $stubJob -Force -ErrorAction SilentlyContinue }
    Remove-Item Env:\DSH_SESSION_ID -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

$failed = @($Results | Where-Object { -not $_.ok })
Write-Output ("`npreset-default-model (现有会话复用边界): {0}/{1} passed" -f ($Results.Count - $failed.Count), $Results.Count)
if ($failed.Count -gt 0) { exit 1 } else { exit 0 }