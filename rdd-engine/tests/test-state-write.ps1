$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/lib/execution.ps1"
$dir = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('rdd-save-' + [guid]::NewGuid().ToString('N')))).FullName
$path = Join-Path $dir 'direct.json'
try {
    Save-RddState $path @{status='sent';reason='before'}
    function Replace-RddStateFile { throw [UnauthorizedAccessException]::new('replace denied') }
    Save-RddState $path @{status='running'}
    if ((Read-RddState $path).status -ne 'running' -or (Read-RddState "$path.bak").status -ne 'sent') { throw 'Incorrect state or backup' }
    function Replace-RddStateFile { throw [IO.IOException]::new('disk error') }
    $caught = $false
    try { Save-RddState $path @{status='done'} } catch [IO.IOException] { $caught = $true }
    if (!$caught -or (Read-RddState $path).status -ne 'running') { throw 'I/O failure must preserve last valid state' }
    if ([IO.Directory]::GetFiles($dir,'*.tmp').Count) { throw 'Temporary file leaked' }
    'PASS denied replacement, shorter write, backup, I/O error and cleanup'
} finally {
    [IO.File]::Delete($path)
    [IO.File]::Delete("$path.bak")
    [IO.Directory]::Delete($dir)
}
