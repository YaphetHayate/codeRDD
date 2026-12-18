# Integration smoke test. Requires npm run build, a staged Windows ZIP, dsh and pnpm on PATH.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$zip = Join-Path $repo 'dist\release\coderdd-dsh-windows.zip'
$cli = Join-Path $repo 'bin\coderdd.js'
$work = Join-Path $repo ('dist\dsh test ' + [guid]::NewGuid().ToString('N').Substring(0,8))
$dir = Join-Path $work 'zip files'
$originalHome = $env:USERPROFILE
$originalDsh = $env:DSH_HOME
function Assert-Result([bool]$Ok, [string]$Label) {
    if (-not $Ok) { throw "Failed: $Label ($work)" }
    Write-Host "PASS $Label"
}
try {
    Expand-Archive -LiteralPath $zip -DestinationPath $dir
    $env:USERPROFILE = Join-Path $work 'user'
    $env:DSH_HOME = Join-Path $work 'user\.dsh'
    New-Item -ItemType Directory -Path "$env:DSH_HOME\skills\rdd-custom" -Force | Out-Null
    New-Item -ItemType Directory -Path "$env:USERPROFILE\.rdd" -Force | Out-Null
    $models = "$env:USERPROFILE\.rdd\preset-models.json"
    Set-Content -LiteralPath $models -Value '{"rdd-dev":"default"}' -Encoding ASCII
    Assert-Result ((& powershell.exe -NoProfile -Command '$HOME') -eq $env:USERPROFILE) 'isolated home'
    $patch = Join-Path $env:DSH_HOME 'cordis.patch.yml'
    Set-Content -LiteralPath $patch -Value "- insert:","    - id: preset-rdd-dev" -Encoding ASCII
    $output = node $cli dsh install --offline $dir
    Assert-Result ($LASTEXITCODE -ne 0 -and ($output -match 'Existing codeRDD preset') -and !(Test-Path "$env:DSH_HOME\profiles")) 'existing preset conflict blocked'
    Set-Content -LiteralPath $patch -Value '# user patch','[]' -Encoding ASCII
    $hash = (Get-FileHash $patch).Hash
    $tgz = Join-Path $dir 'rdd-skills.tgz'
    Add-Content -LiteralPath $tgz -Value 'damaged'
    $output = node $cli dsh install --offline $dir
    Assert-Result ($LASTEXITCODE -ne 0 -and ($output -match 'SHA256SUMS mismatch') -and !(Test-Path "$env:DSH_HOME\profiles")) 'tampered archive blocked'
    Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
    '' | & "$dir\install.cmd"
    Assert-Result ($LASTEXITCODE -eq 0) 'ZIP install'
    node $cli dsh install --offline $dir
    Assert-Result ($LASTEXITCODE -eq 0) 'CLI reinstall'
    node $cli update $work --offline $dir
    Assert-Result ($LASTEXITCODE -eq 0) 'user fallback including engine and all bundles'
    $project = Join-Path $work 'managed project'
    New-Item -ItemType Directory -Path $project | Out-Null
    node $cli init $project --roles dev --tools opencode
    Assert-Result ($LASTEXITCODE -eq 0) 'project init'
    $beforeEngine = (Get-FileHash "$env:USERPROFILE\.rdd\engine\manifest.json").Hash
    node $cli update $project --offline $dir
    Assert-Result ($LASTEXITCODE -eq 0 -and $beforeEngine -eq (Get-FileHash "$env:USERPROFILE\.rdd\engine\manifest.json").Hash) 'mixed update preserves user engine'
    node $cli dsh status --profile other
    Assert-Result ($LASTEXITCODE -ne 0) 'wrong profile rejected'
    node $cli dsh status --profile web
    Assert-Result ($LASTEXITCODE -eq 0) 'profile composition verified'
    Assert-Result ((Get-FileHash $patch).Hash -eq $hash -and (Get-Content $models) -eq '{"rdd-dev":"default"}') 'patch and models preserved'
    Assert-Result (!(Test-Path "$env:DSH_HOME\.agent-presets")) 'no legacy preset folders'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$dir\install-rdd.ps1" -Remove -Profile web
    Assert-Result ($LASTEXITCODE -eq 0 -and !(Test-Path "$env:DSH_HOME\skills\rdd-dev") -and
        !(Test-Path "$env:USERPROFILE\.rdd\engine\current") -and (Test-Path "$env:DSH_HOME\skills\rdd-custom")) 'scoped uninstall'
} finally {
    $env:USERPROFILE = $originalHome
    $env:DSH_HOME = $originalDsh
    Write-Host "Fixture: $work"
}
