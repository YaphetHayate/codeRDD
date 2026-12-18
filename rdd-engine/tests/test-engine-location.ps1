$ErrorActionPreference='Stop'
$source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../references/engine-location.md'))
$line = @($source -split "\r?\n" | Where-Object { $_.StartsWith('$rdd = & {') })[0]
if (!$line) { throw 'Missing locator' }
$installer = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../../scripts/install-rdd-skills.ps1'))
$probe = $line.Split(@('; if (!$rdd)'),[StringSplitOptions]::None)[0].Replace('$rdd =', '$engine =')
if (!$installer.Contains($probe)) { throw 'Skill installer locator differs from engine-location.md' }
$oldHome = $env:RDD_ENGINE_HOME
$oldRoot = $env:RDD_PROJECT_ROOT
$work = Join-Path $PSScriptRoot ('../../.rdd/tmp/find-'+[guid]::NewGuid().ToString('N'))
$work = [IO.Directory]::CreateDirectory($work).FullName
$project = Join-Path $work 'sample project'
$profileRoot = Join-Path $work 'home'
function New-FixtureEngine($path) {
    $null = [IO.Directory]::CreateDirectory("$path/scripts")
    [IO.File]::WriteAllText("$path/scripts/rdd-flow.cmd",'')
}
function Assert-Location($expected,[switch]$NoScan) {
    $script:scanned=$false
    if ($NoScan) { function Get-ChildItem { $script:scanned=$true } }
    $result = & ([scriptblock]::Create($line.Replace('$HOME\', '$profileRoot\') + '; $rdd'))
    if ($script:scanned -or [IO.Path]::GetFullPath($result) -ne [IO.Path]::GetFullPath($expected)) {
        throw "Expected $expected, got $result (scan=$script:scanned)"
    }
}
try {
    $env:RDD_ENGINE_HOME=''
    $env:RDD_PROJECT_ROOT=$project
    New-FixtureEngine "$profileRoot/.rdd/engine/current"
    foreach ($d in 'outputs','work','dist','node_modules','assets') { New-FixtureEngine "$project/$d/temp/rdd-engine" }
    Assert-Location "$profileRoot/.rdd/engine/current"
    $env:RDD_ENGINE_HOME="$profileRoot/custom engine"
    $null = [IO.Directory]::CreateDirectory($env:RDD_ENGINE_HOME)
    Assert-Location "$profileRoot/.rdd/engine/current"
    New-FixtureEngine $env:RDD_ENGINE_HOME
    Assert-Location $env:RDD_ENGINE_HOME
    New-FixtureEngine "$project/legacy/plugins/rdd-engine"
    Assert-Location "$project/legacy/plugins/rdd-engine"
    foreach ($d in '.zcode/skills/rdd-engine','.opencode/skills/rdd-engine','.claude/skills/rdd-engine','.agents/skills/rdd-engine','.rdd/skills/rdd-engine','rdd-engine') {
        New-FixtureEngine "$project/$d"
        Assert-Location "$project/$d" -NoScan
    }
    $env:RDD_PROJECT_ROOT=''
    Push-Location "$project/legacy"
    try {
        function git { throw 'git unavailable' }
        Assert-Location "$project/rdd-engine" -NoScan
    } finally { Pop-Location }
    Write-Output 'RDD_PASS engine location'
} finally {
    $env:RDD_ENGINE_HOME=$oldHome
    $env:RDD_PROJECT_ROOT=$oldRoot
    Remove-Item -LiteralPath $work -Recurse -Force
}
