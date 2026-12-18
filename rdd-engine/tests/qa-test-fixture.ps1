# Give synthetic bridge tasks one real isolated check. Tree-level and DESIGN
# workers keep their original evidence so the tests cover phase separation.
param($Project,$Run,$Id,$Callback)
$bridge=Get-Content -LiteralPath "$Project/.rdd/goal-trees/$Run/bridge.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$mapping=$bridge.nodes.$Id
if ($mapping.stage -ne 'QA') {return}
$tasks=(Get-Content -LiteralPath "$($bridge.archive)/task.json" -Raw -Encoding UTF8 | ConvertFrom-Json).tasks
if (($tasks | Where-Object id -eq $mapping.task_id).phase -eq 'DESIGN') { return }
$fixture=Join-Path $Project '.rdd/tests/fixture'
$null=New-Item -ItemType Directory -Path $fixture -Force
'Write-Output "RDD_PASS smoke"' | Set-Content "$fixture/check.ps1" -Encoding UTF8
'{"feature":"fixture","cases":[{"id":"smoke","status":"active","title":"smoke","priority":"P0","acceptance":"AC1","steps":["run"],"expected":"ok","targets":[{"file":"fixture.js"}],"execution":{"runner":"powershell","file":".rdd/tests/fixture/check.ps1","selector":"smoke"}}]}' | Set-Content "$fixture/cases.json" -Encoding UTF8
$env:RDD_USER_ROOT=Join-Path $Project 'home'
$raw=& node "$PSScriptRoot/../scripts/rdd-test.mjs" run --project $Project --run $Run --node $Id --feature fixture --json
$batch=($raw -join " " | ConvertFrom-Json).projects[0]
if (!$batch.ok) {throw "rdd-test fixture failed: $raw"}
$cb=Get-Content -LiteralPath $Callback -Raw -Encoding UTF8 | ConvertFrom-Json
$cb.extras.verification=@{receipts=@($batch.id)}
$cb | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Callback -Encoding UTF8
