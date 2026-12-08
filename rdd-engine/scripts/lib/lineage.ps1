# lib/lineage.ps1 — dsh 侧栏需求根注册表（session-group-root）
#
# 单一实现，两个宿主脚本 dot-source（同 lib/session-reuse.ps1 先例）：
#   rdd-flow.ps1   —— Invoke-Init 在归档创建时刻**写时登记**需求根
#   start-role.ps1 —— 交接时**只读**需求根（首个锚定交接不得改根，R3）
#
# 语义（用户 D1/D2/D6；归档 2026-12-07-dsh-session-grouping-and-parallel-handoff）：
#   - 需求组唯一组头 = 创建该归档的 PM 会话：init 在 PM 会话内执行即登记为根，
#     此后该需求全部角色会话（PLANNER / 桥接 worker / 直交 / 4 步角色）一层
#     平铺在它下面（R1/R3）。
#   - 已登记根不回修（R10）：Write-LineageRoot 是 write-if-absent，且只有
#     init 调用；start-role 永不写根。
#   - -NoArchive -NoLineage 的立项 PM 记入独立 sidecar
#     `.rdd/lineage-optout.json`（保证 `lineage.json` 字节不变是既有契约）。
#   - 全部 fail-soft：读写失败只警告（显示层状态，machine-local、gitignored），
#     绝不阻断 init 或交接（与标题/徽章同策略）。
#
# 所有函数显式接收 -RepoRoot（两个宿主的仓库根变量名不同：$root / $repoRoot）；
# 文件为 UTF-8 **BOM**（中文正则与提示语依赖 BOM，改动后须自检首 3 字节）。

function Get-LineageRegistryPath {
    # Machine-local display-layer registry: archive name -> the root dsh
    # session id that every same-requirement session nests under.
    param([string]$RepoRoot)
    return (Join-Path $RepoRoot ".rdd\lineage.json")
}

function Get-LineageOptOutPath {
    # Separate sidecar (never lineage.json): sessions created with
    # -NoArchive -NoLineage must not become requirement roots, and writing that
    # fact into lineage.json would break its byte-identity contracts.
    param([string]$RepoRoot)
    return (Join-Path $RepoRoot ".rdd\lineage-optout.json")
}

function Read-LineageRegistry {
    # Read the registry once. Returns @{ archives = <PSObject|null>; error = <msg|""> }.
    # Absent file / section / unparsable shape are normal misses (archives null);
    # a PARSE failure is an error the caller reports (never a silent reset).
    param([string]$RepoRoot)
    $path = Get-LineageRegistryPath -RepoRoot $RepoRoot
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @{ archives = $null; error = "" } }
    try {
        $reg = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        return @{ archives = $null; error = $_.Exception.Message }
    }
    if ($null -eq $reg -or $null -eq $reg.archives) { return @{ archives = $null; error = "" } }
    return @{ archives = $reg.archives; error = "" }
}

function Read-LineageRoot {
    # The archive's recorded requirement root. Returns @{ root = <id|"">; error = <msg|""> }.
    # A corrupt registry warns once (display-layer fact) and answers "no root".
    param([string]$ArchiveName, [string]$RepoRoot)
    $state = Read-LineageRegistry -RepoRoot $RepoRoot
    if ($state.error) {
        Write-Host "[!] 血统注册表读取失败（$($state.error)），本次会话按未分组如实报告" -ForegroundColor Yellow
        return @{ root = ""; error = $state.error }
    }
    if ([string]::IsNullOrWhiteSpace($ArchiveName) -or $null -eq $state.archives) { return @{ root = ""; error = "" } }
    $entry = $state.archives.PSObject.Properties[$ArchiveName]
    if ($null -eq $entry) { return @{ root = ""; error = "" } }
    $sid = [string]$entry.Value.rootSessionId
    if ([string]::IsNullOrWhiteSpace($sid)) { return @{ root = ""; error = "" } }
    return @{ root = $sid; error = "" }
}

function Write-LineageRoot {
    # Write-if-absent (R10: a recorded root is never re-pointed). ONLY init calls
    # this; start-role never writes the registry. Read-modify-write keeps other
    # archives intact; a corrupt file restarts from an empty map (recovery write,
    # warned by the caller). Returns @{ written = <bool>; error = <msg|""> }.
    param([string]$ArchiveName, [string]$SessionId, [string]$RepoRoot, [string]$RecordedBy = "rdd-flow init")
    if ([string]::IsNullOrWhiteSpace($ArchiveName) -or [string]::IsNullOrWhiteSpace($SessionId)) { return @{ written = $false; error = "" } }
    $state = Read-LineageRegistry -RepoRoot $RepoRoot
    if ($null -ne $state.archives) {
        $existing = $state.archives.PSObject.Properties[$ArchiveName]
        if ($null -ne $existing -and -not [string]::IsNullOrWhiteSpace([string]$existing.Value.rootSessionId)) {
            return @{ written = $false; error = "" }
        }
    }
    $archivesObj = if ($null -ne $state.archives) { $state.archives } else { New-Object System.Management.Automation.PSObject }
    $entry = @{
        rootSessionId = $SessionId
        recordedAt    = (Get-Date).ToUniversalTime().ToString("o")
        recordedBy    = $RecordedBy
    }
    $archivesObj | Add-Member -NotePropertyName $ArchiveName -NotePropertyValue $entry -Force
    $path = Get-LineageRegistryPath -RepoRoot $RepoRoot
    try {
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $json = ([pscustomobject]@{ archives = $archivesObj }) | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($path, ($json + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    catch {
        return @{ written = $false; error = $_.Exception.Message }
    }
    return @{ written = $true; error = "" }
}

function Test-LineageOptOut {
    # Has this session been marked "-NoLineage intake" (never a requirement root)?
    param([string]$SessionId, [string]$RepoRoot)
    if ([string]::IsNullOrWhiteSpace($SessionId)) { return $false }
    $path = Get-LineageOptOutPath -RepoRoot $RepoRoot
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    try { $map = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $false }
    if ($null -eq $map) { return $false }
    return ($null -ne $map.PSObject.Properties[$SessionId])
}

function Add-LineageOptOut {
    # Mark one created session as an explicit top-level escape-hatch intake
    # (`start-role -NoArchive -NoLineage`): its later `rdd-flow init` must NOT
    # register it as the requirement root. Sidecar write, fail-soft.
    param([string]$SessionId, [string]$RepoRoot, [string]$RecordedBy = "start-role -NoArchive -NoLineage")
    if ([string]::IsNullOrWhiteSpace($SessionId)) { return @{ ok = $false; error = "" } }
    $path = Get-LineageOptOutPath -RepoRoot $RepoRoot
    $map = New-Object System.Management.Automation.PSObject
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        try {
            $existing = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -ne $existing) { $map = $existing }
        }
        catch { }
    }
    $entry = @{ at = (Get-Date).ToUniversalTime().ToString("o"); by = $RecordedBy }
    $map | Add-Member -NotePropertyName $SessionId -NotePropertyValue $entry -Force
    try {
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $json = ([pscustomobject]$map) | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($path, ($json + "`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
    catch {
        return @{ ok = $false; error = $_.Exception.Message }
    }
    return @{ ok = $true; error = "" }
}

function Write-LineageNotice {
    # Registration narration goes to STDERR: rdd-flow's stdout is the
    # machine-parseable JSON result (this CLI's whole output model), and a child
    # powershell's Write-Host lands on the captured stdout pipe — mixing
    # narration there breaks every `| ConvertFrom-Json` caller (same policy as
    # Write-DeliveryNotice).
    param([string]$Message)
    [Console]::Error.WriteLine($Message)
}

function Register-LineageRootFromEnv {
    # rdd-flow init hook (the ONLY writer): the dsh session creating the archive
    # is that requirement's group head. Order of precedence: no env (non-dsh
    # archive, silent) -> opt-out session (skip + narrate) -> already recorded
    # (R10, narrate) -> record. Any failure warns and never blocks init.
    # Returns @{ registered = <bool>; state = no-env|optout|existing|failed|recorded }.
    param([string]$ArchiveName, [string]$RepoRoot)
    $sid = [string]$env:DSH_SESSION_ID
    if ([string]::IsNullOrWhiteSpace($sid)) { return @{ registered = $false; state = "no-env" } }
    if (Test-LineageOptOut -SessionId $sid -RepoRoot $RepoRoot) {
        Write-LineageNotice "[i] 血统登记：会话 $sid 为 -NoLineage 立项（显式顶层逃生阀），归档 $ArchiveName 不登记需求根"
        return @{ registered = $false; state = "optout" }
    }
    $state = Read-LineageRegistry -RepoRoot $RepoRoot
    if ($state.error) {
        Write-LineageNotice "[!] 血统注册表读取失败（$($state.error)），按空表重建并登记归档 $ArchiveName 的需求根"
    }
    elseif ($null -ne $state.archives) {
        $existing = $state.archives.PSObject.Properties[$ArchiveName]
        if ($null -ne $existing -and -not [string]::IsNullOrWhiteSpace([string]$existing.Value.rootSessionId)) {
            Write-LineageNotice "[i] 血统登记：归档 $ArchiveName 已登记需求根 $($existing.Value.rootSessionId)（存量不回修）"
            return @{ registered = $false; state = "existing" }
        }
    }
    $write = Write-LineageRoot -ArchiveName $ArchiveName -SessionId $sid -RepoRoot $RepoRoot -RecordedBy "rdd-flow init"
    if ($write.error) {
        Write-LineageNotice "[!] 血统登记失败（$($write.error)）——归档与路由不受影响，后续交接按未分组如实报告"
        return @{ registered = $false; state = "failed" }
    }
    if (-not $write.written) { return @{ registered = $false; state = "existing" } }
    Write-LineageNotice "[i] 血统登记：归档 $ArchiveName 的需求根 = 本会话 $sid（该需求后续角色会话平铺在它下面）"
    return @{ registered = $true; state = "recorded"; rootSessionId = $sid }
}
