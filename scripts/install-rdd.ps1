<#
.SYNOPSIS
    Install the codeRDD engine, two DSH plugins, role presets and user skills.
    Use -Offline <dir> with four release tarballs and SHA256SUMS, or -Release
    <tag> (default latest). -Status checks the selected profile without
    printing its configuration. -Remove targets this profile, retaining shared
    assets if another profile needs them. Re-run after a partial failure.
#>
[CmdletBinding(DefaultParameterSetName='Online')]
param(
    [Parameter(ParameterSetName='Online')]
    [ValidatePattern('^(latest|v\d+\.\d+\.\d+(-[\w.-]+)?)$')]
    [string]$Release = 'latest',
    [Parameter(Mandatory,ParameterSetName='Local')][string]$Offline,
    [Parameter(ParameterSetName='Local')][string]$UpdateParts,
    [Parameter(ParameterSetName='Local')][string]$SkillNames,
    [Parameter(Mandatory,ParameterSetName='Remove')][switch]$Remove,
    [Parameter(Mandatory,ParameterSetName='Status')][switch]$Status,
    [ValidatePattern('^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$')][string]$Profile = 'web',
    [string]$EngineHome = (Join-Path $HOME '.rdd\engine'),
    [string]$DshHome = $(if ($env:DSH_HOME) { $env:DSH_HOME } else { Join-Path $HOME '.dsh' }),
    [string]$LedgerHome = (Join-Path $HOME '.rdd\skills')
)
$ErrorActionPreference = 'Stop'
# npm and cmd shims can pass PowerShell 7 modules into a Windows PowerShell
# process. Prefer the current host's own Get-FileHash and JSON commands.
$env:PSModulePath = "$PSHOME\Modules;$env:PSModulePath"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Repo = 'YaphetHayate/codeRDD'
$DshHome = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DshHome)
$env:DSH_HOME = $DshHome
$profileRoot = Join-Path $DshHome "profiles\$Profile"
$profileFile = Join-Path $profileRoot 'package.json'
$engineFile = Join-Path $EngineHome 'manifest.json'
$skillsFile = Join-Path $LedgerHome 'manifest.json'
$engineInstaller = Join-Path $PSScriptRoot 'install-rdd-engine.ps1'
$skillsInstaller = Join-Path $PSScriptRoot 'install-rdd-skills.ps1'
$packages = [ordered]@{
    'rdd-engine.tgz' = '@coderrdd/rdd-engine'
    'dsh-rdd-explore.tgz' = '@coderrdd/dsh-rdd-explore'
    'dsh-rdd-goal-tree.tgz' = '@coderrdd/dsh-rdd-goal-tree'
    'rdd-skills.tgz' = '@coderrdd/rdd-skills'
}
$bundles = @($packages.Values | Where-Object { $_ -ne '@coderrdd/rdd-engine' })
$roles = @('pm','cto','ux','dev','qa','eval','pse')
$presetIds = @($roles + 'planner' | ForEach-Object { "preset-rdd-$_" })

# Only coderdd update selects individual components. Fresh installs retain
# the full release validation and status check.
$parts = $UpdateParts -split ','
$selectedBundles = @($bundles | Where-Object { !$UpdateParts -or ($_.Split('/')[-1] -in $parts) })
$needEngine = !$UpdateParts -or 'engine' -in $parts
$needSkills = !$UpdateParts -or 'skills' -in $parts
$needPatch = 'patch' -in $parts
$patchFile = Join-Path $DshHome 'cordis.patch.yml'

function Invoke-DshCli {
    # Source distributions can have a built CLI but no global dsh shim.
    if ($env:CODERDD_DSH_CLI) { & node $env:CODERDD_DSH_CLI @args }
    else { & dsh @args }
}

function Read-Manifest($Path) {
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    }
}

function Test-Installation {
    $engine = Read-Manifest $engineFile
    $skills = Read-Manifest $skillsFile
    $manifest = Read-Manifest $profileFile
    Write-Host "DSH profile '$Profile' at $profileRoot"
    Write-Host "Engine $($engine.current) [$($engine.releaseTag)] / skills $($skills.version) [$($skills.releaseTag)]"
    $issues = @()
    if (-not $engine.releaseTag -or $engine.releaseTag -ne $skills.releaseTag -or $skills.dshHome -ne $DshHome) {
        $issues += 'Missing or inconsistent release ledgers'
    }
    foreach ($file in 'scripts\rdd-flow.cmd','scripts\start-role.cmd','references\planner-guide.md') {
        if (-not (Test-Path -LiteralPath (Join-Path $EngineHome "current\$file") -PathType Leaf)) { $issues += "Missing engine/current/$file" }
    }
    foreach ($role in $roles + 'engine' + 'auditor') {
        if (-not (Test-Path -LiteralPath (Join-Path $DshHome "skills\rdd-$role\SKILL.md") -PathType Leaf)) { $issues += "Missing skill rdd-$role" }
    }
    foreach ($name in $bundles) {
        $expected = $skills.bundleHashes.$name
        if (-not $manifest.dependencies.$name -or $name -notin $manifest.dsh.profile.bundles) {
            $issues += "Bundle missing from profile: $name"
        } elseif (-not $expected -or -not $manifest.dependencies.$name.Contains($expected.Substring(0,16))) {
            $issues += "Profile dependency differs from the installed release: $name"
        } else {
            Write-Host "  $name $($manifest.dependencies.$name)"
        }
    }
    if ($manifest) {
        # Never print the dump: it can contain private application configuration.
        $dump = @(Invoke-DshCli --profile $Profile --dump-config)
        if ($LASTEXITCODE -ne 0) { $issues += "DSH --dump-config failed ($LASTEXITCODE)" }
        foreach ($id in @('rdd-explore','rdd-goal-tree') + $presetIds) {
            if (-not ($dump -cmatch "^-\s+id:\s+$id\s*$")) { $issues += "Missing DSH row: $id" }
        }
    }
    if ($issues.Count) {
        foreach ($issue in $issues) { Write-Host "[missing] $issue" }
        throw "Incomplete installation for '$Profile'. Re-run the same install command to repair."
    }
    Write-Host 'OK: engine, 9 skills, both DSH plugins and 8 preset rows. Runtime and model access require a live session.'
}

function Invoke-Component([string]$ScriptPath, [string[]]$Arguments) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$ScriptPath failed ($LASTEXITCODE). Re-run the same command to resume." }
}

function Remove-Installation {
    $manifest = Read-Manifest $profileFile
    $installed = @($bundles | Where-Object { $manifest.dependencies.$_ })
    if ($installed.Count) {
        Invoke-DshCli plugin --profile $Profile remove @installed
        if ($LASTEXITCODE -ne 0) { throw 'DSH removal failed. Shared files retained.' }
    }
    foreach ($dir in Get-ChildItem -LiteralPath (Join-Path $DshHome 'profiles') -Directory -ErrorAction SilentlyContinue) {
        $other = Read-Manifest (Join-Path $dir.FullName 'package.json')
        foreach ($name in $bundles) {
            if ($other.dependencies.$name) {
                Write-Host "Shared files retained: $($dir.Name) uses $name"
                return
            }
        }
    }
    $skills = Read-Manifest $skillsFile
    if ($skills.dshHome -ne $DshHome -or $skills.component -ne 'rdd-skills') {
        Write-Host 'No matching skills ledger. Shared files retained.'
        return
    }
    Invoke-Component $skillsInstaller @('-Remove','-DshHome',$DshHome,'-LedgerHome',$LedgerHome)
    $engine = Read-Manifest $engineFile
    if ($engine.current -and $engine.releaseTag -eq $skills.releaseTag) {
        $current = Join-Path $EngineHome 'current'
        $pointer = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
        if ($pointer.LinkType -eq 'Junction') { $pointer.Delete() }
        foreach ($version in $engine.installed.PSObject.Properties.Name) {
            if ($version -notmatch '^\d+\.\d+\.\d+(-[\w.-]+)?$') { continue }
            $dir = Join-Path $EngineHome $version
            if ((Read-Manifest (Join-Path $dir 'package.json')).name -eq '@coderrdd/rdd-engine' -and
                -not (Get-Item -LiteralPath $dir -Force).LinkType) {
                Remove-Item -LiteralPath $dir -Recurse -Force
            }
        }
        Remove-Item -LiteralPath $engineFile -Force
    }
    Write-Host "Removed managed components. Package cache, model configuration and project data retained."
}

function Install-Release($Source, $Tag) {
    $sums = Get-Content -LiteralPath (Join-Path $Source 'SHA256SUMS') -Encoding UTF8
    $verified = @{}
    $hashes = @{}
    foreach ($file in $packages.Keys) {
        if ($packages[$file] -notin $selectedBundles -and
            !($needEngine -and $file -eq 'rdd-engine.tgz') -and
            !(($needSkills -or $needPatch) -and $file -eq 'rdd-skills.tgz')) { continue }
        $path = Join-Path $Source $file
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        if (-not ($sums -match "^$hash\s+$([regex]::Escape($file))$")) { throw "SHA256SUMS mismatch: $file" }
        $raw = & tar.exe -xOf $path 'package/package.json'
        if ($LASTEXITCODE -ne 0) { throw "Cannot read $file" }
        $pkg = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
        if ($pkg.name -ne $packages[$file] -or $pkg.version -notmatch '^\d+\.\d+\.\d+(-[\w.-]+)?$') { throw "Invalid package: $file" }
        if ($pkg.name -in $bundles -and -not $pkg.dsh.bundle.patch) {
            throw "$file has no DSH bundle. Use a full codeRDD release with preset support (rdd-skills >= 1.1.0)."
        }
        $hashes[$file] = $hash
        $verified[$file] = $path
        Write-Host "Verified $file v$($pkg.version)"
    }
    foreach ($patch in @((Join-Path $DshHome 'cordis.patch.yml'), (Join-Path $profileRoot 'cordis.patch.yml'))) {
        if ('@coderrdd/rdd-skills' -notin $selectedBundles) { break }
        if ((Test-Path -LiteralPath $patch) -and (Select-String -LiteralPath $patch -Pattern '^\s*-\s+id:\s+([^a-zA-Z0-9])?preset-rdd-' -Quiet)) {
            throw "Existing codeRDD preset rows in $patch. Back up and migrate those rows first. No patch was overwritten."
        }
    }
    if ($needPatch) {
        $oldPatch = [IO.File]::ReadAllText($patchFile)
        $marker = '# Generated by scripts/build-dsh-presets.mjs — do not edit by hand.'
        $rows = @($oldPatch -split '\r?\n' | Where-Object { $_ -match '^(?: {0,4})[^ #\s]' })
        $expectedRows = @('- insert:') + @($presetIds | ForEach-Object { "    - id: $_" })
        if (!$oldPatch.StartsWith($marker) -or ($rows -join '|') -cne ($expectedRows -join '|') -or
            (Get-Item -LiteralPath $patchFile -Force).LinkType) {
            throw "Custom preset patch at $patchFile. Migrate it before updating."
        }
        $newPatch = (& tar.exe -xOf $verified['rdd-skills.tgz'] 'package/presets/cordis.patch.yml') -join "`n"
        if ($LASTEXITCODE -or !$newPatch.StartsWith($marker)) { throw 'Invalid preset patch' }
    }
    # pnpm stores file: references. A temporary download path breaks future
    # profile installs, and reusing paths can reuse a stale lockfile entry.
    $paths = @()
    $bundleHashes = @{}
    foreach ($file in $packages.Keys) {
        if ($packages[$file] -notin $selectedBundles) { continue }
        $bundleHashes[$packages[$file]] = $hashes[$file]
        $cache = Join-Path $LedgerHome "packages\$($hashes[$file].Substring(0,16))"
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        $dst = Join-Path $cache $file
        if (-not (Test-Path -LiteralPath $dst)) { Copy-Item -LiteralPath $verified[$file] -Destination $dst }
        if ((Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash -ne $hashes[$file]) { throw "Package cache mismatch: $dst" }
        $paths += (Resolve-Path -LiteralPath $dst).Path
    }
    if ($paths.Count) {
        Write-Host "Installing DSH bundles into '$Profile'"
        Invoke-DshCli plugin --profile $Profile add @paths
        if ($LASTEXITCODE -ne 0) { throw "DSH plugin installation failed ($LASTEXITCODE). Check DSH compatibility and pnpm." }
    }
    if ($needEngine) {
        Invoke-Component $engineInstaller @('-Tarball',$verified['rdd-engine.tgz'],'-EngineHome',$EngineHome)
        $engine = Read-Manifest $engineFile
        $engine | Add-Member -NotePropertyName releaseTag -NotePropertyValue $Tag -Force
        $engine | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $engineFile -Encoding UTF8
    }
    if ($needSkills) {
        $options = @('-Tarball',$verified['rdd-skills.tgz'],'-DshHome',$DshHome,'-LedgerHome',$LedgerHome,'-BundlePresets')
        if ($SkillNames) { $options += @('-SkillNames',$SkillNames) }
        Invoke-Component $skillsInstaller $options
    }
    if ($needPatch -and $newPatch.TrimEnd() -cne ($oldPatch -replace '\r\n',"`n").TrimEnd()) {
        Copy-Item -LiteralPath $patchFile -Destination "$patchFile.$([guid]::NewGuid().ToString('N')).bak"
        [IO.File]::WriteAllText($patchFile, $newPatch + "`n")
        Write-Host "Updated managed presets at $patchFile (backup saved alongside)"
    }
    $ledger = if ($needSkills -or $bundleHashes.Count) { Read-Manifest $skillsFile }
    if ($ledger -and $ledger.dshHome -eq $DshHome -and $ledger.component -eq 'rdd-skills') {
        if (!$UpdateParts -or ($needEngine -and $needSkills -and ($SkillNames -split ',').Count -eq $ledger.skillDirs.Count)) {
            $ledger | Add-Member -NotePropertyName releaseTag -NotePropertyValue $Tag -Force
        }
        if ($bundleHashes.Count) {
            if (!$ledger.bundleHashes) { $ledger | Add-Member -NotePropertyName bundleHashes -NotePropertyValue ([pscustomobject]@{}) -Force }
            foreach ($name in $bundleHashes.Keys) {
                $ledger.bundleHashes | Add-Member -NotePropertyName $name -NotePropertyValue $bundleHashes[$name] -Force
            }
        }
        if ($needSkills -or $bundleHashes.Count) {
            $ledger | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $skillsFile -Encoding UTF8
        }
    }
    if ($UpdateParts) {
        if ($paths.Count) {
            $manifest = Read-Manifest $profileFile
            $dump = @(Invoke-DshCli --profile $Profile --dump-config)
            if ($LASTEXITCODE) { throw "DSH --dump-config failed ($LASTEXITCODE)" }
            if ($needPatch) {
                foreach ($id in $presetIds) {
                    if (!($dump -cmatch "^-\s+id:\s+$id\s*$")) { throw "Missing preset: $id" }
                }
            }
            foreach ($name in $selectedBundles) {
                if (!$manifest.dependencies.$name -or !$manifest.dependencies.$name.Contains($bundleHashes[$name].Substring(0,16)) -or
                    $name -notin $manifest.dsh.profile.bundles) { throw "Profile did not load $name" }
                $ids = switch ($name) {
                    '@coderrdd/dsh-rdd-explore' { 'rdd-explore' }
                    '@coderrdd/dsh-rdd-goal-tree' { 'rdd-goal-tree' }
                    '@coderrdd/rdd-skills' { $presetIds }
                }
                foreach ($id in $ids) {
                    if (!($dump -cmatch "^-\s+id:\s+$id\s*$")) { throw "Missing DSH row: $id" }
                }
            }
        }
        Write-Host "Updated: $UpdateParts. Restart DSH and open a new session to reload."
        return
    }
    Test-Installation
    Write-Host "Restart DSH profile '$Profile' and open RDD-PLANNER. Existing model mappings were left untouched."
}

try {
    if (!$selectedBundles.Count) {
        # Standalone engine and skill updates do not require DSH.
    } elseif ($env:CODERDD_DSH_CLI) {
        $env:CODERDD_DSH_CLI = (Resolve-Path -LiteralPath $env:CODERDD_DSH_CLI).Path
    } elseif (-not (Get-Command dsh -ErrorAction SilentlyContinue)) {
        throw 'dsh not on PATH. Install DeepSeek Harness or set CODERDD_DSH_CLI to its built apps/cli/lib/bin.js.'
    }
    if ($Status) { Test-Installation; exit 0 }
    if ($Remove) { Remove-Installation; exit 0 }
    $commands = @('node','tar.exe','powershell.exe',$engineInstaller,$skillsInstaller)
    if ($selectedBundles.Count) { $commands += 'pnpm' }
    foreach ($cmd in $commands) {
        if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) { throw "Missing prerequisite: $cmd" }
    }
    if ($selectedBundles.Count -and [version](& node -p 'process.versions.node') -lt [version]'22.19.0') { throw 'Node.js 22.19+ required.' }
    if ($Offline) {
        $source = (Resolve-Path -LiteralPath $Offline).Path
        $digest = (Get-FileHash -LiteralPath (Join-Path $source 'SHA256SUMS') -Algorithm SHA256).Hash
        Install-Release $source "local-$($digest.Substring(0,16))"
    } else {
        $tag = $Release
        if ($Release -eq 'latest') {
            $tag = (Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest").tag_name
        }
        if ($tag -notmatch '^v\d+\.\d+\.\d+(-[\w.-]+)?$') { throw "Invalid release tag: $tag" }
        $staging = Join-Path $env:TEMP ('rdd-release-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $staging | Out-Null
        try {
            foreach ($file in @('SHA256SUMS') + @($packages.Keys)) {
                Write-Host "Downloading $tag/$file"
                Invoke-WebRequest -UseBasicParsing "https://github.com/$Repo/releases/download/$tag/$file" -OutFile (Join-Path $staging $file)
            }
            Install-Release $staging $tag
        } finally {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
} catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
exit 0
