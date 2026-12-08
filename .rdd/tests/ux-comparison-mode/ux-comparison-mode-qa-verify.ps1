#Requires -Version 5.1
# ux-comparison-mode QA 探针 — 对照模式：带 / 不带 skill 并排验证
# （archive 2026-12-07-ux-design-skill-injection，任务 #3 / 节点 n10）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/skill-comparison-mode.md 验收 1–6 + 边界与异常 + overview 整体验收判据 2
# + plan.json S3 验收切片（#3 部分）。依赖 #1 三态策略 / #2 留痕契约作为已交付基座。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面：fork-join 流程里的对照路声明、方案简报差异（仅两段）、
#     manifest 成对标注、留痕「对照 · 无 skill」、独立开关与 off 互斥、执行器方案；
#     实现形态（键名 / 落盘路径 / CLI 形态）全部收口在 comparison-adapter.ps1。
#   - 对照模式未交付时，行为类用例按「待 DEV 交付」skip 并记录，不制造假红；
#     同命令复跑即可在实现落地后自动激活（-Mode full）。
#   - 静态锚现在即可真实运行，是先行基线的回归护网（不随实现缺席而 skip）：
#     off/默认态零残留（2-3 路 + 三名纯执行体）、留痕契约已预留 control、
#     共享参数逐字一致原则、对照不计入 #2 成本口径、对照简报仅剥去两段。
#
# 运行模式：
#   -Mode full      全量（默认）：16 条 TC + 哨兵自检
#   -Mode baseline  回归子集：仅静态护网（6 条）+ 哨兵自检（应全绿）
#
# TC 编号与 .rdd/tests/ux-comparison-mode/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'comparison-adapter.ps1')

$Script:Mode        = $Mode
$Script:SuitePath   = $PSCommandPath
$Script:AdapterPath = Join-Path $PSScriptRoot 'comparison-adapter.ps1'
$Script:CasesPath   = Join-Path $PSScriptRoot 'cases.json'

$Script:Results  = New-Object System.Collections.ArrayList
$Script:Skipped  = New-Object System.Collections.ArrayList
$Script:Sentinel = New-Object System.Collections.ArrayList

function Assert-True {
    param([bool]$Cond, [string]$Name, [string]$Detail = '')
    [void]$Script:Results.Add(@{ name = $Name; ok = $Cond })
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Skip-Tc {
    param([string]$Id, [string]$Name, [string]$Reason)
    [void]$Script:Skipped.Add(@{ id = $Id; name = $Name; reason = $Reason })
    Write-Output ("SKIP  {0}  {1}   [{2}]" -f $Id, $Name, $Reason)
}

function Add-Sentinel {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    [void]$Script:Sentinel.Add(@{ name = $Name; ok = $Ok })
    if ($Ok) { Write-Output ("SENTINEL OK    {0}" -f $Name) }
    else { Write-Output ("SENTINEL FAIL  {0}   {1}" -f $Name, $Detail) }
}

function Test-PlaceholderText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $true }
    return ($Text -match '(?i)lorem|todo|待定|占位|placeholder|xxx|\.\.\.')
}

# ---------------------------------------------------------------------------
# 哨兵：先证明探针本身可信（编码 / BOM / 字面量 / 夹具 / cases 结构）
# ---------------------------------------------------------------------------
function Test-SentinelBom {
    foreach ($p in @($Script:AdapterPath, $Script:SuitePath)) {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $ok = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-Sentinel ("S1 UTF-8 BOM 完好：" + [System.IO.Path]::GetFileName($p)) $ok 'write/edit 工具会抹 BOM，落盘后须重补（PS5.1 无 BOM 按 ANSI 解码）'
    }
}

function Test-SentinelLiterals {
    $suiteText = Read-Utf8Text $Script:SuitePath
    $adapterText = Read-Utf8Text $Script:AdapterPath
    $ok = ($suiteText -match '对照') -and ($suiteText -match '设计决策') -and ($suiteText -match '工艺规则') -and
        ($adapterText -match '对照') -and ($adapterText -match 'pair') -and ($adapterText -match '方案简报')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（对照 / 设计决策 / 工艺规则 / pair）' $ok '字面量缺失或乱码会导致断言静默失效'
    $docText = Get-UxMockupDocText
    Add-Sentinel 'S3 mockup-generation 文档以 UTF-8 可读且含「方案简报」' ((-not [string]::IsNullOrEmpty($docText)) -and ($docText -match '方案简报')) '文档不可读或方案简报缺失'
}

function Test-SentinelFixtures {
    $fdir = Get-AdapterFixtureDir
    $fixture = Get-ForkOffBaseline
    Add-Sentinel 'S4 冻结基线夹具可解析且非空' ($null -ne $fixture -and @($fixture.executors).Count -eq 3 -and @($fixture.mainVariables).Count -eq 3) 'fork-off-baseline.json 缺失或结构不符'

    $trio = Get-UxExecutorTrio
    $managed = Get-ManagedExecutors
    $files = Get-ExecutorFileNames
    $managedOk = @($trio | Where-Object { $managed -contains $_ }).Count -eq 3
    $filesOk = @($trio | Where-Object { $files -contains ($_ + '.md') }).Count -eq 3
    Add-Sentinel 'S4b 执行器约定集三名在盘且登记于 managed（对照路不得破坏基线）' ($managedOk -and $filesOk) ("managed=" + ($managed -join ',') + " files=" + ($files -join ','))

    $mvs = Get-DirectionMainVariables
    Add-Sentinel 'S4c 默认方向定义库三方案主变量可解析且互不相同' ((@($mvs).Count -ge 3) -and (@($mvs | Sort-Object -Unique).Count -eq @($mvs).Count)) ("主变量=" + ($mvs -join ' / '))
}

function Test-SentinelCasesJson {
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $Script:CasesPath)
    if ($null -eq $obj) { Add-Sentinel 'S5 cases.json 可解析' $false 'JSON 解析失败'; return }
    $cases = @($obj.cases)
    $ids = @($cases | ForEach-Object { $_.id })
    $unique = (@($ids | Sort-Object -Unique)).Count -eq $ids.Count
    $suiteText = Read-Utf8Text $Script:SuitePath
    $dangling = @()
    foreach ($id in $ids) {
        if ($suiteText -notmatch [regex]::Escape($id)) { $dangling += $id }
    }
    $accs = @($cases | ForEach-Object { $_.acceptance } | Where-Object { $_ })
    $uncovered = @()
    foreach ($n in 1..7) { $ac = "AC-3.$n"; if ($accs -notcontains $ac) { $uncovered += $ac } }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and ($cases.Count -ge 16)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-3.1–3.7 全覆盖 / 无孤立用例）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " count=" + $cases.Count)
}

function Test-SentinelPolicyCli {
    $cmd = Join-Path (Get-AdapterRepoRoot) 'rdd-engine\scripts\ux-skill-policy.cmd'
    Add-Sentinel 'S6 读侧 CLI ux-skill-policy 可定位（off+对照互斥用例的机械观测入口）' (Test-Path -LiteralPath $cmd) 'CLI 缺失：TC-017 机读面将降级为文档契约锚'
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelFixtures
    Test-SentinelCasesJson
    Test-SentinelPolicyCli
}

# ---------------------------------------------------------------------------
# 静态护网（现在即可真实运行）
# ---------------------------------------------------------------------------
function Test-Tc001 {
    $doc = Get-UxMockupDocText
    $forkDecl = ($doc -match '2-3\s*个') -and ($doc -match '子代理')
    $trio = Get-UxExecutorTrio
    $managed = Get-ManagedExecutors
    $files = Get-ExecutorFileNames
    $managedOk = @($trio | Where-Object { $managed -contains $_ }).Count -eq 3
    $filesOk = @($trio | Where-Object { $files -contains ($_ + '.md') }).Count -eq 3
    Assert-True ($forkDecl -and $managedOk -and $filesOk) 'TC-001 off/默认态零残留：fork-join 仍声明 2-3 个子代理、执行器约定集仍为三名纯执行体（对照未开启不多路）' ("forkDecl=" + $forkDecl + " managed=" + ($managed -join ',') + " files=" + ($files -join ','))

    $anchors = Get-ComparisonAnchors
    if ($anchors.flowCountDeclared) {
        Assert-True $anchors.conditionalExtraPath 'TC-001b 对照额外路仅在开启时派出（off 态不多派 fork、无额外成本）' '对照路声明未与开启条件绑定'
    }
}

function Test-Tc002 {
    $anchors = Get-ComparisonAnchors
    $sourceDomain = $anchors.manifestHasControl -or ($anchors.finalIndexSectionText -match '(?i)control')
    Assert-True $sourceDomain 'TC-002 留痕契约已为对照稿预留 source=control（manifest / final-index 的 skill 留痕值域）' '留痕契约未声明 control 值'
    $labelDecl = ($anchors.docText -match '对照[^\r\n]{0,10}无\s*skill')
    Assert-True $labelDecl 'TC-002b 对照稿文案「对照 · 无 skill」已在契约中声明（与带 skill 稿可区分）' '未找到「对照 · 无 skill」文案声明'

    $gallery = Read-Utf8Text (Get-UxGalleryTemplatePath)
    if (-not [string]::IsNullOrEmpty($gallery) -and ($gallery -match 'v\.skill')) {
        $truthy = ($gallery -match 'v\.skill\s*&&\s*v\.skill\.during_generation')
        Assert-True $truthy 'TC-002c gallery 徽标用真值守卫渲染 skill（不得写成 v.skill || …），对照稿不误显 skill 约束' 'gallery 使用了非真值守卫的 skill 判定'
    }
}

function Test-Tc003 {
    $doc = Get-UxMockupDocText
    $shared = ($doc -match '共享参数[^\r\n]{0,40}(文案|数据)') -and ($doc -match '逐字一致') -and ($doc -match '基底') -and ($doc -match 'Token')
    $mvs = Get-DirectionMainVariables
    $distinct = (@($mvs).Count -ge 3) -and (@($mvs | Sort-Object -Unique).Count -eq @($mvs).Count)
    Assert-True ($shared -and $distinct) 'TC-003 共享参数逐字一致原则在基线上成立：文案/数据/基底/既有 Token 逐字一致，三方案主变量互异（对照稿不得例外）' ("shared=" + $shared + " 主变量=" + ($mvs -join ' / '))
}

function Test-Tc004 {
    $anchors = Get-ComparisonAnchors
    Assert-True $anchors.costExcluded 'TC-004 成本口径：对照路多出的 +1 fork 不计入 #2 验收 6 的「非对照」token 口径（成本另计不混淆）' '未找到「对照模式不计入」成本声明'
}

function Test-Tc005 {
    $trio = Get-UxExecutorTrio
    $bad = @()
    foreach ($n in $trio) {
        $p = Join-Path (Get-ExecutorDir) ($n + '.md')
        $t = Read-Utf8Text $p
        if ([string]::IsNullOrEmpty($t) -or -not (Test-ExecutorPurity $t)) { $bad += $n }
    }
    Assert-True (@($bad).Count -eq 0) 'TC-005 执行器保持纯执行体：三名约定集在盘且正文显式声明不持有方向定义（方向知识永不进入执行器）' ("异常：" + ($bad -join ','))
}

function Test-Tc011 {
    $anchors = Get-ComparisonAnchors
    Assert-True $anchors.briefOnlyTwoSegments 'TC-011 对照稿简报 = 配对稿简报仅剥去「设计决策」「工艺规则」两段（两段即全部 skill 注入点，别无其他差异）' '未找到「对照稿仅剥去两段」契约'
    $cmp = Invoke-ComparisonCompose -Mode 'on' -Direction 'a' -Skill 'frontend-design'
    if ($cmp.ok) {
        $sec = $cmp.data.sections
        $dd = $null; $craft = @()
        if ($null -ne $sec) {
            $names = @($sec.PSObject.Properties.Name)
            if ($names -contains 'designDecisions') { $dd = $sec.designDecisions }
            if ($names -contains 'craftRules') { $craft = @($sec.craftRules) }
        }
        $emptyDd = ($null -eq $dd) -or (@($dd.PSObject.Properties).Count -eq 0)
        Assert-True ($emptyDd -and @($craft).Count -eq 0) 'TC-011b 对照稿简报两段为空（composer 实测：designDecisions 空 / craftRules 空）' ("designDecisions=" + ($dd | ConvertTo-Json -Compress) + " craft=" + @($craft).Count)
    }
}

# ---------------------------------------------------------------------------
# 对照模式交付面（实现缺席 → skip；同命令复跑自动激活）
# ---------------------------------------------------------------------------
function Test-Tc010 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-010' '对照开启时额外派 1 路对照稿' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    $t = $anchors.comparisonText
    $extraLine = $null
    foreach ($l in $anchors.docLines) {
        if ($l -match '对照' -and $l -match '(额外|多派|多出|\+\s*1|第四|第\s*4|4\s*路|一路)' -and ($l -notmatch '不计入|成本|token')) { $extraLine = $l; break }
    }
    Assert-True ($null -ne $extraLine) 'TC-010 对照开启时 fork-join 在 2-3 路方向稿之外额外派 1 路对照稿' ('对照段=' + $t.Substring(0, [Math]::Min(160, $t.Length)))
    $pairCfg = ($t -match '默认[^\r\n]{0,6}A') -and ($t -match '可配|配置')
    Assert-True $pairCfg 'TC-010b 对照稿与策略指定方向共享简报（默认 A、可配置；非写死）' '未声明默认配对方向 A / 可配置'
}

function Test-Tc012 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-012' '对照稿与配对稿模型分配相同' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.modelAligned 'TC-012 对照稿与配对稿模型分配完全相同（同 provider/model，差异只来自 skill 注入）' '对照段未声明模型分配与配对稿一致/复用'
}

function Test-Tc013 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-013' 'manifest 成对标注 + 对比页成对呈现' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.pairAnnotation 'TC-013 manifest 成对标注：对照记录与配对记录互相指向（pair / 等价字段，指向真实 variant id）' ("variantKeys=" + ($anchors.variantKeys -join ','))
    $gallery = Read-Utf8Text (Get-UxGalleryTemplatePath)
    $galleryPair = ($gallery -match '(?i)pair') -or ($gallery -match '配对')
    $sameCard = ($anchors.docText -match '同卡片[^\r\n]{0,10}切换')
    $render = ($galleryPair -or $sameCard) -and ($anchors.docText -match '并排|同卡片')
    Assert-True $render 'TC-013b 对比页成对呈现：并排（gallery 配对渲染）或同卡片内切换显示（按配对分组）' ("galleryPair=" + $galleryPair + " sameCard=" + $sameCard)
}

function Test-Tc014 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-014' '共享参数逐字一致' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.sharedParamsVerbatim 'TC-014 对照稿与配对稿共享参数（逐字文案 / 数据 / 基底 / 既有 Token）逐字一致，差异只来自 skill 注入' '未声明对照稿与配对稿共享参数逐字一致'
}

function Test-Tc015 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-015' '对照稿不进入定稿候选' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.noFinalCandidate 'TC-015 对照稿不进入定稿候选（不参与「选 A/B/C」，只作参照）' '未声明对照稿不进入定稿候选'
}

function Test-Tc016 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-016' '对照模式独立开关 + off 不多派' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    $sw = $anchors.switch
    Assert-True $sw.found 'TC-016 对照模式可单独开关：存在机读开关（policy / ux_subagent / 文档声明），与 skill 策略开关相互独立' ("switch=" + $sw.where + ":" + $sw.key)
    $offDecl = ($anchors.docText -match '(关闭|off)[^\r\n]{0,50}(不多派|无额外|不额外|不增加|回到\s*2-3|不产生)')
    Assert-True $offDecl 'TC-016b 关闭对照：不多派 fork、不产生额外成本（回到 2-3 路）' '未声明关闭对照时零额外派遣'
    if ($sw.found -and $null -ne $sw.value) {
        Assert-True (-not (Test-ComparisonToggleValue $sw.value)) 'TC-016c 开关默认关闭（示例 / 初始化态不默认开启对照，R12 默认零改动）' ('默认值=' + ($sw.value | ConvertTo-Json -Compress))
    }
}

function Test-Tc017 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-017' '策略 off 态开对照：互斥且不报错' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.mutualExclusion 'TC-017 策略 off 态开启对照被策略层互斥：自动隐含 on 或拒绝并提示，不报错' '未声明 off 与对照的互斥处置（自动开启 / 拒绝提示 / 不报错）'
    if ($anchors.switch.found -and $anchors.switch.where -eq 'policy.example.json') {
        $root = New-PolicyIsolationRoot -ComparisonKey $anchors.switch.key
        if ($null -ne $root) {
            try {
                $r = Invoke-PolicyResolve -Root $root
                Assert-True ($r.exit -eq 0) 'TC-017b 机读面不报错：off + 对照开启的隔离策略 Resolve 退出 0（拒绝/提示而非异常）' ("exit=" + $r.exit + " " + $r.error)
                $extNames = @()
                if ($null -ne $r.data -and $null -ne $r.data.extensions) { $extNames = @($r.data.extensions.PSObject.Properties.Name) }
                Assert-True ($extNames -contains $anchors.switch.key) 'TC-017c 开关对读侧可见：Resolve.extensions 透出对照开关（UX 可据此提示 / 自动开启）' ("extensions=" + ($extNames -join ','))
            }
            finally { Remove-PolicyIsolationRoot $root }
        }
    }
}

function Test-Tc018 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-018' '对照稿留痕「对照 · 无 skill」' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.traceControl 'TC-018 对照稿留痕标明「对照 · 无 skill」（source=control 或等价标注），与带 skill 稿可区分' '对照段未声明 control 留痕 / 「对照 · 无 skill」'
    $gallery = Read-Utf8Text (Get-UxGalleryTemplatePath)
    if (-not [string]::IsNullOrEmpty($gallery) -and ($gallery -match 'during_generation')) {
        $label = ($gallery -match '对照[^\r\n]{0,6}无\s*skill')
        Assert-True $label 'TC-018b gallery 徽标对对照稿显示「对照 · 无 skill」（带 skill 稿显示受约束 skill，可区分）' 'gallery 未渲染对照稿专用文案'
    }
}

function Test-Tc019 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-019' '对照稿省略两段注入' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True ($anchors.briefOnlyTwoSegments -and $anchors.omitAllInjection) 'TC-019 对照稿简报整段省略「设计决策」「工艺规则」（不保留标题），其余与配对稿一致（两段即全部注入点）' '未声明两段整段省略 / 两段即全部注入点'
}

function Test-Tc020 {
    $anchors = Get-ComparisonAnchors
    if (-not $anchors.flowCountDeclared) {
        Skip-Tc 'TC-020' '执行器方案（第四名或复用）' 'fork-join 流程未声明对照路——待 DEV 交付'
        return
    }
    Assert-True $anchors.executorDecision 'TC-020 对照路的执行器方案明确（第四执行器或复用配对执行器），不留下悬空决策' '对照段未声明执行器方案'
    $trio = Get-UxExecutorTrio
    $managed = Get-ManagedExecutors
    Assert-True (@($trio | Where-Object { $managed -contains $_ }).Count -eq 3) 'TC-020b 既有三名执行器约定集未因对照路被破坏（a/b/c 仍在 managed）' ("managed=" + ($managed -join ','))
}

# ---------------------------------------------------------------------------
# VERIFY 补强（只增不弱）：对照稿规则门的机械旁证契约
#   —— 文档修正后契约：对照稿须同时列入 -Files 与 -BaselineFiles；sidecar 照写、
#      baseline 不写 manifest gate 块。用真实 CLI 在隔离根复现（D-1 回归）。
# ---------------------------------------------------------------------------
function Test-Tc021 {
    $anchors = Get-ComparisonAnchors
    if ($anchors.docText -notmatch 'BaselineFiles') {
        Skip-Tc 'TC-021' '对照稿规则门机械旁证' '文档未声明对照稿门调用形态——待 DEV 交付'
        return
    }
    $doc = $anchors.docText
    $decl = ($doc -match '对照稿[^\r\n]{0,60}(同时列入|一并列入)[^\r\n]{0,80}-Files') -and
        ($doc -match '不追加文件集') -and
        ($doc -match 'sidecar 照写') -and
        (($doc -match 'baseline 模式[^\r\n]{0,40}不写[^\r\n]{0,20}gate') -or ($doc -match 'gate[^\r\n]{0,10}不写'))
    Assert-True $decl 'TC-021 文档声明修正后的门契约：对照稿同时列入 -Files 与 -BaselineFiles；sidecar 照写、baseline 不写 manifest gate 块' '文档未声明「同时列入 -Files」或 sidecar/gate 块口径'

    $root = New-GateIsolationRoot
    if ($null -eq $root) { Skip-Tc 'TC-021' '对照稿规则门机械旁证' '隔离根创建失败（policy.example 不可用）'; return }
    try {
        $mk = New-GateFixtureMockups -Root $root
        $r = Invoke-GateCli -Root $root -MockupsDir $mk -Files 'direction-a.html,control-a.html' -BaselineFiles 'control-a.html' -ManifestPath (Join-Path $mk 'manifest.json')
        if ($r.unavailable) { Skip-Tc 'TC-021' '对照稿规则门机械旁证' $r.error; return }
        Assert-True ($r.exit -eq 0) 'TC-021b 修正形态真实 CLI exit 0（对照稿只警示、不拒收）' ("exit=" + $r.exit + " " + $r.raw.Substring(0, [Math]::Min(200, $r.raw.Length)))
        $reports = @($r.data.files)
        $ctrl = @($reports | Where-Object { $_.file -match 'control-a' })
        $ctrlOk = ($ctrl.Count -eq 1) -and ($ctrl[0].mode -eq 'baseline') -and ($ctrl[0].verdict -eq 'warn')
        Assert-True $ctrlOk 'TC-021c 对照稿被扫描且为 baseline/warn（不拒收、不触发重做）' ("controls=" + $ctrl.Count + " mode=" + (@($ctrl)[0].mode) + " verdict=" + (@($ctrl)[0].verdict))
        $sidecar = Test-Path -LiteralPath (Join-Path $mk 'control-a.html.gate.json')
        Assert-True $sidecar 'TC-021d 对照稿 sidecar 照写（机械旁证以 sidecar 为准）' 'control-a.html.gate.json 缺失'
        $mf = ConvertFrom-JsonSafe (Read-Utf8Text (Join-Path $mk 'manifest.json'))
        $hasGate = { param($id) $v = @($mf.variants | Where-Object { $_.id -eq $id }); ($v.Count -eq 1) -and (@($v[0].PSObject.Properties.Name) -contains 'gate') }
        $ctrlGate = & $hasGate 'a-control'
        $dirGate = & $hasGate 'a'
        Assert-True ((-not $ctrlGate) -and $dirGate) 'TC-021e manifest 模式隔离：对照稿不写 gate 块、受约束稿 gate 块照写' ("controlGate=" + $ctrlGate + " directionGate=" + $dirGate)
    }
    finally { Remove-PolicyIsolationRoot $root }
}

# ---------------------------------------------------------------------------
# 执行
# ---------------------------------------------------------------------------
$staticTc = @('TC-001', 'TC-002', 'TC-003', 'TC-004', 'TC-005', 'TC-011')

if ($Mode -eq 'full') {
    $tcFuncs = @(
        'Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005',
        'Test-Tc010', 'Test-Tc011', 'Test-Tc012', 'Test-Tc013', 'Test-Tc014',
        'Test-Tc015', 'Test-Tc016', 'Test-Tc017', 'Test-Tc018', 'Test-Tc019', 'Test-Tc020',
        'Test-Tc021'
    )
}
else {
    Write-Output ("MODE baseline —— 仅静态护网：{0}" -f ($staticTc -join ', '))
    $tcFuncs = @('Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005', 'Test-Tc011')
}

Invoke-Sentinels
Write-Output ''
foreach ($fn in $tcFuncs) { & $fn }
Write-Output ''
$passed = @($Script:Results | Where-Object { $_.ok }).Count
$failed = @($Script:Results | Where-Object { -not $_.ok }).Count
$sentFailed = @($Script:Sentinel | Where-Object { -not $_.ok }).Count
Write-Output ("RESULT: assert pass={0} fail={1} skip={2} tc={3} sentinel_fail={4}" -f $passed, $failed, $Script:Skipped.Count, $tcFuncs.Count, $sentFailed)
if ($Script:Skipped.Count -gt 0) {
    foreach ($s in $Script:Skipped) { Write-Output ("  SKIP {0}  {1}" -f $s.id, $s.reason) }
}
if ($failed -gt 0 -or $sentFailed -gt 0) { exit 1 }
exit 0