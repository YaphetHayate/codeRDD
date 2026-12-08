# wake 形态四判据收窄（alignment 错名缺陷）— QA 独立验证探针
#
# 归档：.rdd/changes/archive/2026-12-08-design-review-wake-alignment-fix/
# 需求：requirements/fix-wake-alignment-dim.md
# 验收映射：
#   AC1 数组含 'alignment' 且移除 'requirement_alignment'      -> §A
#   AC2 wake 下 alignment blocking 翻 fail 且入 blocking 清单   -> §B（B1~B3）
#   AC3 wake 下 change_map / completeness blocking 留在 deferred -> §B（B5~B7）
#   AC4 wake 下 internal_consistency blocking 仍翻 fail         -> §B（B8）
#   AC5 legacy 形态行为逐字节不变                              -> §C
#   AC6 引擎回归套件全绿（test-bridge-design-review.ps1）       -> 不在本脚本内（黑盒套件，见归档报告）
#
# 与 DEV 套件的独立性（本探针的设计取舍）：
#   DEV 用 e2e 夹具（promulgate -Shape wake → deliver → settle → submit）验证同一批 AC。
#   QA 换两个角度，专打 e2e 照不到的面：
#     1) 契约面取样：需求把 AC 写成“Get-DesignReviewVerdict -WakeShape 的返回值”，
#        故按 AST 从被测源文件抽取该函数文本，在独立 runspace 内直接喂夹具——
#        不 import 整个 CLI、不复用 DEV 夹具，避免“同一套假设再验一遍”。
#     2) 差分 oracle + 负向对照：把修复版数组字面量还原成缺陷形态（mutation），
#        作为“修复前实现”的参照。先要求本探针在缺陷参照上**必须失败**（证明探针有
#        检出能力，不是恒真绿），再要求修复版通过；legacy 形态在两种实现下输出必须
#        逐字节一致——这就是“数组改动不可能影响 legacy”的机械证明（比逐例对比更严）。
#   静态不变量另加一条：数组元素必须是 `DesignReviewDims` 契约枚举的子集——同类错名
#   再犯时，即使换成别的臆造词也会被这条挡住。
#
# 退出码：0 = 全绿；1 = 存在失败；2 = 运行错误

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ---------- 定位仓库根（不依赖 cwd） ----------
$RepoRoot = $PSScriptRoot
while ($RepoRoot -and -not (Test-Path -LiteralPath (Join-Path $RepoRoot 'rdd-engine/scripts/delivery-bridge.ps1'))) {
    $parent = Split-Path -Path $RepoRoot -Parent
    if (-not $parent -or $parent -eq $RepoRoot) { throw "无法定位仓库根：从 $PSScriptRoot 向上未找到 rdd-engine/scripts/delivery-bridge.ps1" }
    $RepoRoot = $parent
}
$BridgePath = Join-Path $RepoRoot 'rdd-engine/scripts/delivery-bridge.ps1'
$ResultFile = Join-Path $PSScriptRoot 'wake-narrowing-qa-results.json'

$script:Results = @()
function Assert-True { param([bool]$Cond, [string]$Id, [string]$Name, [string]$Detail = '')
    $script:Results += @{ id = $Id; name = $Name; ok = [bool]$Cond; detail = $Detail }
    if ($Cond) {
        Write-Output ("PASS  {0}  {1}" -f $Id, $Name)
    } else {
        Write-Output ("FAIL  {0}  {1}" -f $Id, $Name)
        if ($Detail) { Write-Output ("        细节: {0}" -f $Detail) }
    }
}

# ---------- AST 抽取 ----------
function Get-ParsedAst { param([string]$Path)
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors -and @($parseErrors).Count -gt 0) { throw ("语法解析失败：{0}（{1}）" -f $Path, $parseErrors[0].Message) }
    return $ast
}

function Get-FunctionSource { param($Ast, [string]$Name)
    $found = @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true))
    if ($found.Count -ne 1) { throw ("函数定义数量异常：{0} -> {1}（期望 1）" -f $Name, $found.Count) }
    return $found[0].Extent.Text
}

# 取 "$script:Xxx = @('a','b')" 的数组字面量元素（AST 而非正则，避免注释/字符串干扰）
function Get-ArrayLiteralValues { param($Ast, [string]$AssigneePattern)
    $assigns = @($Ast.FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -match $AssigneePattern
    }, $true))
    if ($assigns.Count -ne 1) { throw ("赋值语句数量异常：{0} -> {1}（期望 1）" -f $AssigneePattern, $assigns.Count) }
    $rhs = $assigns[0].Right
    $arr = $null
    if ($rhs -is [System.Management.Automation.Language.ArrayLiteralAst]) { $arr = $rhs }
    else { $arr = @($rhs.FindAll({ param($n) $n -is [System.Management.Automation.Language.ArrayLiteralAst] }, $true))[0] }
    if ($null -eq $arr) { throw ("右侧不是数组字面量：{0}" -f $rhs.Extent.Text) }
    $vals = @()
    foreach ($el in $arr.Elements) {
        if ($el -isnot [System.Management.Automation.Language.StringConstantExpressionAst]) { throw ("数组元素不是字符串字面量：{0}" -f $el.Extent.Text) }
        $vals += [string]$el.Value
    }
    return , $vals
}

function Get-CallSiteTexts { param($Ast, [string]$CommandName)
    $texts = @()
    foreach ($n in @($Ast.FindAll({
        param($x)
        $x -is [System.Management.Automation.Language.CommandAst] -and @($x.CommandElements).Count -gt 0 -and $x.CommandElements[0].Extent.Text -eq $CommandName
    }, $true))) { $texts += $n.Extent.Text }
    return , $texts
}

function New-TempScriptFile { param([string]$Text)
    $path = Join-Path $env:TEMP ('wake-narrowing-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.ps1')
    [System.IO.File]::WriteAllText($path, $Text, (New-Object System.Text.UTF8Encoding($false)))
    return $path
}
function Get-Duplicates { param([string[]]$Values)
    $dups = @()
    foreach ($v in @($Values)) { if (@($Values | Where-Object { $_ -eq $v }).Count -gt 1 -and $dups -notcontains $v) { $dups += $v } }
    return , $dups
}

# ---------- 独立 runspace 内的被测实现 ----------
# 输入形状必须是生产读面给的东西：Read-DesignReviewFile / Read-Bridge 都经
# Convert-PSObjectToHashtable 归一为深 hashtable（PS 5.1 的 PSCustomObject 不支持
# $obj['key'] 索引，喂错形状会让夹具全部静默取空——本探针因此复用生产同款转换器，
# 不复用就等于测了个生产不存在的输入形状）。
$RunnerText = @'

function Invoke-VerdictOnce { param([string]$ReviewJson, [bool]$Wake)
    $reviewData = Convert-PSObjectToHashtable (ConvertFrom-Json -InputObject $ReviewJson)
    $r = Get-DesignReviewVerdict -ReviewData $reviewData -WakeShape:$Wake
    $r | ConvertTo-Json -Depth 10 -Compress
}

function Invoke-WakeShapeOnce { param([string]$BridgeJson)
    $bridge = $null
    if (-not [string]::IsNullOrWhiteSpace($BridgeJson)) { $bridge = Convert-PSObjectToHashtable (ConvertFrom-Json -InputObject $BridgeJson) }
    [string](Test-WakeShapeBridge $bridge)
}
'@

# 每次调用都把函数定义与取样脚本拼在同一个 AddScript 里执行——不依赖“函数定义在
# runspace 里跨 Invoke 存活”这一未定义行为。
function New-Probe { param([string]$DefinitionsText)
    $probe = @{ ps = [powershell]::Create(); definitions = $DefinitionsText }
    # 装载一次，语法/运行期错误在取样前暴露
    $text = Invoke-Probe $probe 'return "loaded"' @()
    if ($text -ne 'loaded') { throw ("被测实现装载异常：{0}" -f $text) }
    return $probe
}

function Invoke-Probe { param($Probe, [string]$Script, [object[]]$Arguments)
    $ps = $Probe.ps
    $ps.Commands.Clear()
    $ps.Streams.Error.Clear()
    [void]$ps.AddScript($Probe.definitions + "`n`n" + $Script)
    foreach ($a in @($Arguments)) { [void]$ps.AddArgument($a) }
    $out = @($ps.Invoke())
    if ($ps.Streams.Error.Count -gt 0) {
        $msg = ($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join ' | '
        throw ("被测实现运行报错：{0}" -f $msg)
    }
    $text = @($out | ForEach-Object { [string]$_ } | Where-Object { $_.Trim().StartsWith('{') -or $_ -eq 'True' -or $_ -eq 'False' -or $_ -eq 'loaded' }) | Select-Object -Last 1
    if ($null -eq $text) { throw ("被测实现无输出（args={0}）" -f (($Arguments | ForEach-Object { [string]$_ }) -join ',')) }
    return $text
}

# ---------- 夹具（行为输入，不预设实现） ----------
function New-Finding { param([string]$Severity, [string]$Dimension, [string]$Item = '样例发现', [string]$Suggestion = '修正后重新提交')
    return [ordered]@{ severity = $Severity; dimension = $Dimension; item = $Item; suggestion = $Suggestion }
}
function New-DocEntry { param([string]$Rel, [string]$Verdict, $Findings = @())
    return [ordered]@{ doc = $Rel; verdict = $Verdict; findings = @($Findings) }
}
function New-Review { param($Docs, $Cross = @())
    return ([ordered]@{
            reviewed_at = '2026-12-08T00:00:00Z'
            reviewer    = 'auditor-delegated'
            stage       = 'S1'
            docs        = @($Docs)
            summary     = [ordered]@{ cross_design = @($Cross) }
        } | ConvertTo-Json -Depth 10 -Compress)
}

$DocA = 'design/d1.md'
$DocB = 'design/d2.md'

$fxAlignment = New-Review @( (New-DocEntry $DocA 'fail' @( (New-Finding 'blocking' 'alignment') )) )
$fxChangeMap = New-Review @( (New-DocEntry $DocA 'fail' @( (New-Finding 'blocking' 'change_map') )) )
$fxCompleteness = New-Review @( (New-DocEntry $DocA 'fail' @( (New-Finding 'blocking' 'completeness') )) )
$fxInternal = New-Review @( (New-DocEntry $DocA 'fail' @( (New-Finding 'blocking' 'internal_consistency') )) )
$fxCross = New-Review @( (New-DocEntry $DocA 'pass') ) @( [ordered]@{
        severity = 'blocking'; dimension = 'cross_design'; item = '跨文档组合洞'; suggestion = '两文档对齐后重产'
        involved_docs = @($DocA, $DocB)
    } )
$fxDeclaredFailOnly = New-Review @( (New-DocEntry $DocA 'fail' @( (New-Finding 'advisory' 'completeness') )) )
$fxMixed = New-Review @(
    (New-DocEntry $DocA 'fail' @( (New-Finding 'blocking' 'alignment') )),
    (New-DocEntry $DocB 'fail' @( (New-Finding 'blocking' 'change_map'), (New-Finding 'blocking' 'completeness') ))
)
$fxAdvisoryOnly = New-Review @( (New-DocEntry $DocA 'pass' @( (New-Finding 'advisory' 'completeness') )) )

$Fixtures = [ordered]@{
    'F1-alignment'      = $fxAlignment
    'F2-change_map'     = $fxChangeMap
    'F3-completeness'   = $fxCompleteness
    'F4-internal'       = $fxInternal
    'F5-cross_design'   = $fxCross
    'F6-declared_fail'  = $fxDeclaredFailOnly
    'F7-mixed'          = $fxMixed
    'F8-advisory_only'  = $fxAdvisoryOnly
}

Write-Output "== wake 收窄 QA 独立验证 =="
Write-Output ("被测文件: {0}" -f $BridgePath)
Write-Output ("夹具: {0} 个 | 形态: wake / legacy 双跑" -f $Fixtures.Count)
Write-Output ''

$ast = Get-ParsedAst $BridgePath

# 被测函数 + 其依赖（原样抽取，不做任何改写）
$verdictSource = Get-FunctionSource $ast 'Get-DesignReviewVerdict'
$safeArraySource = Get-FunctionSource $ast 'Convert-ToSafeArray'
$propPresentSource = Get-FunctionSource $ast 'Test-PropPresent'
$wakeShapeSource = Get-FunctionSource $ast 'Test-WakeShapeBridge'
$hashtableSource = Get-FunctionSource $ast 'Convert-PSObjectToHashtable'

$helperSources = @($safeArraySource, $propPresentSource, $wakeShapeSource, $hashtableSource) -join "`n`n"
$fixedDefinitions = $helperSources + "`n`n" + $verdictSource + "`n`n" + $RunnerText

# 缺陷参照：把修复版的 'alignment' 换回错名，并补回两个枚举外的死条目（= 修复前数组）
$defectMarker = "'alignment')"
$markerHits = ([regex]::Matches($verdictSource, [regex]::Escape($defectMarker))).Count
if ($markerHits -ne 1) {
    throw ("缺陷参照构造失败：函数文本内 {0} 出现 {1} 次（期望 1）。数组字面量形态已变，请同步更新本探针的还原标记。" -f $defectMarker, $markerHits)
}
$defectiveSource = $verdictSource.Replace($defectMarker, "'requirement_alignment', 'user_ruling', 'feasibility')")
$defectiveDefinitions = $helperSources + "`n`n" + $defectiveSource + "`n`n" + $RunnerText

$currentProbe = New-Probe $fixedDefinitions
$defectiveProbe = New-Probe $defectiveDefinitions

try {
    # =====================================================================
    # §A 契约面静态不变量（AC1）
    # =====================================================================
    Write-Output '--- §A 契约面（AC1：数组措辞必须是契约枚举名）---'
    $debtDims = Get-ArrayLiteralValues $ast 'DebtBlockingDimensions'
    $contractDims = Get-ArrayLiteralValues $ast 'DesignReviewDims'

    Assert-True ($debtDims -contains 'alignment') 'A1' ("DebtBlockingDimensions 含 'alignment'（实得: {0}）" -f ($debtDims -join ',')) ($debtDims -join ',')
    Assert-True ($debtDims -notcontains 'requirement_alignment') 'A2' ("DebtBlockingDimensions 不含 'requirement_alignment'（实得: {0}）" -f ($debtDims -join ',')) ($debtDims -join ',')

    $outside = @($debtDims | Where-Object { $contractDims -notcontains $_ })
    Assert-True ($outside.Count -eq 0) 'A3' '数组元素全部是 DesignReviewDims 契约枚举的子集（同类错名再犯仍可拦住）' ("枚举外元素: {0}；枚举: {1}" -f ($outside -join ','), ($contractDims -join ','))

    $dups = Get-Duplicates $debtDims
    Assert-True ($dups.Count -eq 0) 'A4' '数组无重复元素' ($dups -join ',')

    $expectedContract = @('alignment', 'change_map', 'completeness', 'cross_design', 'internal_consistency')
    $actualContract = @($contractDims | Sort-Object)
    $expectedSorted = @($expectedContract | Sort-Object)
    Assert-True ((($actualContract -join ',') -eq ($expectedSorted -join ','))) 'A5' 'DesignReviewDims 契约枚举未被改动（需求边界：不改枚举）' ("实得: {0}；期望: {1}" -f ($actualContract -join ','), ($expectedSorted -join ','))

    # 负向对照：缺陷参照的数组必须被 A1/A2 判红——证明这两条断言有检出能力
    $defectTempPath = New-TempScriptFile $defectiveSource
    try {
        $defectAst = Get-ParsedAst $defectTempPath
        $defectDims = Get-ArrayLiteralValues $defectAst 'DebtBlockingDimensions'
    } finally {
        Remove-Item -LiteralPath $defectTempPath -Force -ErrorAction SilentlyContinue
    }
    Assert-True (($defectDims -notcontains 'alignment') -and ($defectDims -contains 'requirement_alignment')) 'A6' '负向对照：缺陷参照数组同时触发 A1 与 A2（探针检出力自证）' ("缺陷参照数组: {0}" -f ($defectDims -join ','))

    Write-Output ''

    # =====================================================================
    # §B wake 形态功能契约（AC2 / AC3 / AC4）
    # =====================================================================
    Write-Output '--- §B wake 形态四判据收窄（AC2/AC3/AC4）---'

    $wake = [ordered]@{}
    foreach ($name in $Fixtures.Keys) {
        $wake[$name] = ConvertFrom-Json -InputObject (Invoke-Probe $currentProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $true' @($Fixtures[$name]))
    }

    $b1 = $wake['F1-alignment']
    Assert-True ([string]$b1.verdict -eq 'fail') 'B1' 'AC2: wake 下 alignment blocking → 引擎推导 verdict=fail' ("实得 verdict={0}" -f $b1.verdict)
    $b1Blocking = @($b1.blocking | Where-Object { [string]$_.dimension -eq 'alignment' })
    Assert-True ($b1Blocking.Count -eq 1 -and [string]$b1Blocking[0].doc -eq $DocA) 'B2' 'AC2: alignment 条目在 blocking 清单（返工注入面）且带归属文档' ("blocking={0}" -f ($b1.blocking | ConvertTo-Json -Depth 6 -Compress))
    Assert-True (@($b1.deferred).Count -eq 0) 'B3' 'AC2: alignment 不落 deferred 清单' ("deferred={0}" -f (@($b1.deferred) | ConvertTo-Json -Depth 6 -Compress))

    # 负向对照：缺陷参照在同一夹具上给出缺陷签名（pass + deferred）——证明 B1~B3 能检出缺陷
    $defectB1 = ConvertFrom-Json -InputObject (Invoke-Probe $defectiveProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $true' @($fxAlignment))
    $defectB1Deferred = @($defectB1.deferred | Where-Object { [string]$_.dimension -eq 'alignment' })
    Assert-True ([string]$defectB1.verdict -eq 'pass' -and $defectB1Deferred.Count -eq 1) 'B4' '负向对照：缺陷参照对 F1 给出 pass + alignment 落 deferred（缺陷签名，探针检出力自证）' ("缺陷参照 verdict={0} deferred={1}" -f $defectB1.verdict, (@($defectB1.deferred) | ConvertTo-Json -Depth 6 -Compress))

    $b2 = $wake['F2-change_map']
    $b2Deferred = @($b2.deferred | Where-Object { [string]$_.dimension -eq 'change_map' })
    Assert-True ([string]$b2.verdict -eq 'pass' -and $b2Deferred.Count -eq 1 -and @($b2.blocking).Count -eq 0) 'B5' 'AC3: wake 下 change_map blocking → 降级 deferred、不翻 fail、不入 blocking' ("verdict={0} blocking={1} deferred={2}" -f $b2.verdict, @($b2.blocking).Count, (@($b2.deferred) | ConvertTo-Json -Depth 6 -Compress))

    $b3 = $wake['F3-completeness']
    $b3Deferred = @($b3.deferred | Where-Object { [string]$_.dimension -eq 'completeness' })
    Assert-True ([string]$b3.verdict -eq 'pass' -and $b3Deferred.Count -eq 1 -and @($b3.blocking).Count -eq 0) 'B6' 'AC3: wake 下 completeness blocking → 降级 deferred、不翻 fail（规范行为保持）' ("verdict={0} blocking={1} deferred={2}" -f $b3.verdict, @($b3.blocking).Count, (@($b3.deferred) | ConvertTo-Json -Depth 6 -Compress))

    $b4 = $wake['F4-internal']
    $b4Blocking = @($b4.blocking | Where-Object { [string]$_.dimension -eq 'internal_consistency' })
    Assert-True ([string]$b4.verdict -eq 'fail' -and $b4Blocking.Count -eq 1 -and @($b4.deferred).Count -eq 0) 'B7' 'AC4: wake 下 internal_consistency blocking → 仍翻 fail + 入 blocking（既有行为保持）' ("verdict={0} blocking={1}" -f $b4.verdict, (@($b4.blocking) | ConvertTo-Json -Depth 6 -Compress))

    # 逐维收窄（不是逐文档收窄）：同一 stage 里 alignment 硬打回、change_map/completeness 只记账
    $b5 = $wake['F7-mixed']
    $b5Blocking = @($b5.blocking)
    $b5Deferred = @($b5.deferred)
    Assert-True ([string]$b5.verdict -eq 'fail' -and $b5Blocking.Count -eq 1 -and [string]$b5Blocking[0].dimension -eq 'alignment' -and $b5Deferred.Count -eq 2) 'B8' '收窄是逐维度而非逐文档：混装夹具下 alignment 入 blocking(1)、change_map/completeness 入 deferred(2)' ("verdict={0} blocking={1} deferred={2}" -f $b5.verdict, ($b5.blocking | ConvertTo-Json -Depth 6 -Compress), ($b5.deferred | ConvertTo-Json -Depth 6 -Compress))

    $b6 = $wake['F5-cross_design']
    Assert-True ([string]$b6.verdict -eq 'fail' -and @($b6.blocking).Count -eq 2) 'B9' 'wake 下 summary.cross_design blocking 仍翻 fail 且按 involved_docs 展开为 2 条' ("verdict={0} blocking={1}" -f $b6.verdict, ($b6.blocking | ConvertTo-Json -Depth 6 -Compress))

    $b7 = $wake['F6-declared_fail']
    Assert-True ([string]$b7.verdict -eq 'pass' -and @($b7.blocking).Count -eq 0 -and @($b7.deferred).Count -eq 0) 'B10' 'wake 下 doc verdict=fail 但零 blocking → 不采信声明值、推导 pass（声明通道被收编）' ("verdict={0}" -f $b7.verdict)

    $b8 = $wake['F8-advisory_only']
    Assert-True ([string]$b8.verdict -eq 'pass') 'B11' 'advisory 发现永不翻 fail（wake）' ("verdict={0}" -f $b8.verdict)

    Write-Output ''

    # =====================================================================
    # §C legacy 形态逐字节不变（AC5）
    # =====================================================================
    Write-Output '--- §C legacy 形态回归（AC5：数组改动对 legacy 零影响）---'
    $legacyDiff = @()
    foreach ($name in $Fixtures.Keys) {
        $curLegacy = Invoke-Probe $currentProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $false' @($Fixtures[$name])
        $defLegacy = Invoke-Probe $defectiveProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $false' @($Fixtures[$name])
        if ($curLegacy -ne $defLegacy) { $legacyDiff += $name }
        # 顺带留存 wake 边界：数组名与 legacy 无关，仅 legacy 需逐字节一致
    }
    Assert-True ($legacyDiff.Count -eq 0) 'C1' '八组夹具 legacy 输出与修复前实现逐字节一致（数组改名不触及 legacy 路径）' ("差异夹具: {0}" -f ($legacyDiff -join ','))

    $legacyChangeMap = ConvertFrom-Json -InputObject (Invoke-Probe $currentProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $false' @($fxChangeMap))
    $legacyCmBlocking = @($legacyChangeMap.blocking | Where-Object { [string]$_.dimension -eq 'change_map' })
    Assert-True ([string]$legacyChangeMap.verdict -eq 'fail' -and $legacyCmBlocking.Count -eq 1 -and @($legacyChangeMap.deferred).Count -eq 0) 'C2' 'legacy 不收窄：change_map blocking 仍翻 fail 并入 blocking（与修复前一致）' ("verdict={0} blocking={1}" -f $legacyChangeMap.verdict, ($legacyChangeMap.blocking | ConvertTo-Json -Depth 6 -Compress))

    $legacyDeclared = ConvertFrom-Json -InputObject (Invoke-Probe $currentProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $false' @($fxDeclaredFailOnly))
    Assert-True ([string]$legacyDeclared.verdict -eq 'fail') 'C3' 'legacy 采信文档 verdict 声明：doc verdict=fail 且零 blocking → fail' ("verdict={0}" -f $legacyDeclared.verdict)

    $legacyAlignment = ConvertFrom-Json -InputObject (Invoke-Probe $currentProbe 'Invoke-VerdictOnce -ReviewJson $args[0] -Wake $false' @($fxAlignment))
    Assert-True ([string]$legacyAlignment.verdict -eq 'fail' -and @($legacyAlignment.blocking | Where-Object { [string]$_.dimension -eq 'alignment' }).Count -eq 1) 'C4' 'legacy 下 alignment blocking 同样翻 fail（不受本次收窄影响）' ("verdict={0}" -f $legacyAlignment.verdict)

    Write-Output ''

    # =====================================================================
    # §D 接线：wake 判定确实被生产路径使用（不是只在单元里成立）
    # =====================================================================
    Write-Output '--- §D 接线（生产调用点是否真的传 -WakeShape）---'
    $callSites = Get-CallSiteTexts $ast 'Get-DesignReviewVerdict'
    $missingWake = @($callSites | Where-Object { $_ -notmatch '-WakeShape' })
    $hardcodedFalse = @($callSites | Where-Object { $_ -match '-WakeShape:\s*\$false' })
    Assert-True ($callSites.Count -ge 1 -and $missingWake.Count -eq 0) 'D1' ("Get-DesignReviewVerdict 全部调用点显式传 -WakeShape（共 {0} 处）" -f $callSites.Count) ("缺 -WakeShape 的调用点: {0}" -f (@($missingWake) -join ' ;; '))
    Assert-True ($hardcodedFalse.Count -eq 0) 'D2' '无调用点把 -WakeShape 写死为 $false（否则收窄在生产路径永不生效）' (@($hardcodedFalse) -join ' ;; ')

    $shapeCases = @(
        @{ json = '{"shape":"wake"}'; expect = 'True'; label = 'shape=wake' },
        @{ json = '{"shape":"legacy"}'; expect = 'False'; label = 'shape=legacy' },
        @{ json = '{"format_version":2}'; expect = 'False'; label = '缺 shape 键（legacy 缺省）' },
        @{ json = ''; expect = 'False'; label = 'null bridge' }
    )
    $shapeBad = @()
    foreach ($sc in $shapeCases) {
        $actual = Invoke-Probe $currentProbe 'Invoke-WakeShapeOnce -BridgeJson $args[0]' @([string]$sc.json)
        if ($actual -ne $sc.expect) { $shapeBad += ("{0} -> {1}（期望 {2}）" -f $sc.label, $actual, $sc.expect) }
    }
    Assert-True ($shapeBad.Count -eq 0) 'D3' 'Test-WakeShapeBridge 判定：wake→true / legacy→false / 缺键→false / null→false' ($shapeBad -join ' ;; ')
}
finally {
    foreach ($p in @($currentProbe, $defectiveProbe)) {
        if ($p) { try { $p.Dispose() } catch { } }
    }
}

# ---------- 汇总 ----------
$total = $script:Results.Count
$passed = @($script:Results | Where-Object { $_.ok }).Count
$failed = $total - $passed

$summary = [ordered]@{
    verifier  = 'wake-narrowing-qa-verify.ps1'
    archive   = '2026-12-08-design-review-wake-alignment-fix'
    ranAt     = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    target    = 'rdd-engine/scripts/delivery-bridge.ps1::Get-DesignReviewVerdict'
    total     = $total
    passed    = $passed
    failed    = $failed
    results   = @($script:Results)
}
[System.IO.File]::WriteAllText($ResultFile, ($summary | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

Write-Output ''
Write-Output ("== 汇总: {0}/{1} 通过，{2} 失败 ==" -f $passed, $total, $failed)
if ($failed -gt 0) {
    Write-Output '失败项：'
    foreach ($r in @($script:Results | Where-Object { -not $_.ok })) { Write-Output ("  {0}  {1}  {2}" -f $r.id, $r.name, $r.detail) }
    exit 1
}
exit 0