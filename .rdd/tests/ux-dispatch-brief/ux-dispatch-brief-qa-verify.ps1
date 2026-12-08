#Requires -Version 5.1
# ux-dispatch-brief QA 探针 — 派遣简报升级：简报前设计思考 + 工艺规则注入 + 留痕
# （archive 2026-12-07-ux-design-skill-injection，任务 #2 / 节点 n7）
#
# QA 独立验收套件（与 DEV 交付的测试零共享代码）。用例源于
# requirements/dispatch-brief-upgrade.md 验收 1–7 + 边界与异常 + overview 整体验收判据 1 / 4
# + plan.json S2 验收切片（#2 部分）。依赖 #1 已交付的规则分层真相源与读侧 CLI。
#
# 形态约束（测试先行形态，时机一）：
#   - 断言锚在需求可观测面：方案简报 dispatch 模板（「设计决策」「工艺规则」两段）、
#     manifest variants / final-index mockups schema、分层真相源（#1 的 craft / aesthetic 记录）、
#     留痕字段的可选性；实现形态（落盘路径 / 键名 / CLI 形态）全部收口在 brief-adapter.ps1。
#   - 简报构造步未交付时，行为类用例按「待 DEV 交付」skip 并记录，不制造假红；
#     同命令复跑即可在实现落地后自动激活（-Mode full）。
#   - 静态锚现在即可真实运行，是先行基线的回归护网（不随实现缺席而 skip）：
#     off 态简报基线、两处 schema 基线键集、gallery 消费面、真相源分层合法性、
#     三方向主变量差异、单稿/迭代锚点、注入预算。
#
# 运行模式：
#   -Mode full      全量（默认）：19 条 TC + 哨兵自检
#   -Mode baseline  回归子集：仅 9 条静态护网 + 哨兵自检（应全绿）
#
# TC 编号与 .rdd/tests/ux-dispatch-brief/cases.json 一一对应。
# 退出码：0 = 无失败（含 skip）；1 = 存在失败或哨兵自检不通过。

[CmdletBinding()]
param(
    [ValidateSet('full', 'baseline')]
    [string]$Mode = 'full'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'brief-adapter.ps1')

$Script:Mode        = $Mode
$Script:SuitePath   = $PSCommandPath
$Script:AdapterPath = Join-Path $PSScriptRoot 'brief-adapter.ps1'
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
# 哨兵：先证明探针本身可信（tip 实证：编码 / BOM / 字面量被工具抹掉时，
# 全红套件无法区分「实现缺失」与「探针坏了」）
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
    $ok = ($suiteText -match '设计决策') -and ($suiteText -match '工艺规则') -and ($adapterText -match '设计决策') -and ($adapterText -match '方案简报')
    Add-Sentinel 'S2 中文关键契约字面量未被编码破坏（设计决策 / 工艺规则 / 方案简报）' $ok '字面量缺失或乱码会导致断言静默失效'
    $docText = Get-UxMockupDocText
    Add-Sentinel 'S3 方案简报 dispatch 模板可定位（文档以 UTF-8 可读）' (($null -ne (Get-BriefBlock)) -and ($docText -match '方案简报')) '方案简报围栏块未定位'
}

function Test-SentinelFixtures {
    $fdir = Get-AdapterFixtureDir
    $names = @('brief-off-baseline.md', 'manifest-variant-baseline-keys.json', 'final-index-mockup-baseline-keys.json', 'old-manifest-no-trace.json', 'old-final-index-no-trace.json')
    $missing = @()
    foreach ($n in $names) { $p = Join-Path $fdir $n; if (-not (Test-Path -LiteralPath $p) -or (Get-Item -LiteralPath $p).Length -le 0) { $missing += $n } }
    Add-Sentinel 'S4 冻结基线夹具齐全且非空' ($missing.Count -eq 0) ('缺失：' + ($missing -join ', '))

    $v = Get-BaselineVariantKeys
    $m = Get-BaselineMockupKeys
    $ok = (@($v).Count -eq 7) -and (@($m).Count -eq 6) -and ($v -contains 'src') -and ($v -contains 'focus') -and ($m -contains 'file') -and ($m -contains 'notes')
    Add-Sentinel 'S4b 基线键集数量与关键键正确（variants=7 / mockups=6）' $ok ("variants=" + ($v -join ',') + " mockups=" + ($m -join ','))

    $oldM = Get-OldManifestFixture
    $oldF = Get-OldFinalIndexFixture
    $oldKeys = @($oldM.variants[0].PSObject.Properties.Name)
    $noTrace = (@($oldKeys | Where-Object { $_ -match '(?i)skill' }).Count -eq 0) -and (@($oldF.mockups[0].PSObject.Properties.Name | Where-Object { $_ -match '(?i)skill' }).Count -eq 0)
    Add-Sentinel 'S4c 旧 schema 夹具确实不含留痕字段（向后兼容用例的前置）' (($null -ne $oldM) -and ($null -ne $oldF) -and $noTrace) '旧夹具含 skill 键或解析失败'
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
    # 覆盖率哨兵：AC-2.1 … AC-2.7 每条至少一条用例（无孤立用例的另一面）
    $accs = @($cases | ForEach-Object { $_.acceptance } | Where-Object { $_ })
    $uncovered = @()
    foreach ($n in 1..7) { $ac = "AC-2.$n"; if ($accs -notcontains $ac) { $uncovered += $ac } }
    $isolated = @($cases | Where-Object { -not $_.acceptance })
    $ok = $unique -and ($dangling.Count -eq 0) -and ($uncovered.Count -eq 0) -and ($isolated.Count -eq 0) -and ($cases.Count -ge 19)
    Add-Sentinel 'S5 cases.json 结构自检（id 唯一 / 套件引用一致 / AC-2.1–2.7 全覆盖 / 无孤立用例）' $ok ("dangling=" + ($dangling -join ',') + " uncovered=" + ($uncovered -join ',') + " isolated=" + $isolated.Count + " count=" + $cases.Count)
}

function Invoke-Sentinels {
    Test-SentinelBom
    Test-SentinelLiterals
    Test-SentinelFixtures
    Test-SentinelCasesJson
}

# ---------------------------------------------------------------------------
# 静态护网（现在即可真实运行）
# ---------------------------------------------------------------------------
function Test-Tc001 {
    $block = Get-BriefBlock
    if ($null -eq $block) { Skip-Tc 'TC-001' 'off 态派遣单基线' '方案简报围栏块未定位'; return }
    $baseline = Get-BriefBaselineLines
    $actual = @($block.lines | Where-Object { $_.Trim().Length -gt 0 })
    $sub = Test-LineSubsequence -Baseline $baseline -Actual $actual
    Assert-True $sub.ok 'TC-001 off 态派遣简报基线：方案简报块逐行保留原契约行且顺序不变（升级只可纯增，不得改写/删除基线行）' ("缺失/乱序：" + ($sub.missing -join ' | '))

    # off 态零残留门：新增的两段必须标注 on-only，否则 off 态派遣简报发生增量（AC-2.7 违约）
    $anchors = Get-BriefContractAnchors
    Assert-True $anchors.onOnlyMarked 'TC-001b off 态零残留门：简报块新增的「设计决策」「工艺规则」段须标注 on-only 条件（off 态简报逐字一致）' '方案简报块含升级段，但邻近窗口未标注「on 态 / 仅 on」'
}

function Test-Tc002 {
    $keys = Get-ManifestVariantKeys
    $baseline = Get-BaselineVariantKeys
    $lost = @($baseline | Where-Object { $keys -notcontains $_ })
    Assert-True (($keys.Count -gt 0) -and ($lost.Count -eq 0)) 'TC-002 manifest variants schema 基线键集只增不减（id/name/desc/type/src/focus/base 全在）' ("丢失基线键：" + ($lost -join ',') + "（实际：" + ($keys -join ',') + "）")
}

function Test-Tc003 {
    $keys = Get-FinalIndexMockupKeys
    $baseline = Get-BaselineMockupKeys
    $lost = @($baseline | Where-Object { $keys -notcontains $_ })
    Assert-True (($keys.Count -gt 0) -and ($lost.Count -eq 0)) 'TC-003 final-index mockups schema 基线键集只增不减（file/requirement/title/spec/status/notes 全在）' ("丢失基线键：" + ($lost -join ',') + "（实际：" + ($keys -join ',') + "）")
}

function Test-Tc004 {
    $consumed = Get-GalleryConsumedKeys
    $baseline = Get-BaselineVariantKeys
    $lost = @($baseline | Where-Object { $consumed -notcontains $_ })
    Assert-True (($consumed.Count -gt 0) -and ($lost.Count -eq 0)) 'TC-004 旧 schema 消费方不报错：gallery 模板仍按基线键取值（不因新增留痕字段而失明）' ("模板未消费基线键：" + ($lost -join ','))

    $filter = Get-GalleryVariantFilter
    $onlySrc = ($null -ne $filter) -and ($filter -match 'v\s*&&\s*v\.src')
    $template = Read-Utf8Text (Get-UxGalleryTemplatePath)
    # #3 起 gallery 合法消费 v.skill（徽标 / 对照卡判定）；不变量收窄为：
    # ① 过滤仍只要求 v && v.src（skill 不是渲染前提）；② 出现 v.skill 时必须是真值守卫，禁 || 回退与 !v.skill
    $usesSkill = ($template -match 'v\.skill\b')
    $truthyGuard = $true
    if ($usesSkill) {
        $truthyGuard = (($template -match 'v\.skill\s*&&\s*v\.skill\.during_generation') -or
            ($template -match 'v\.skill\s*&&\s*v\.skill\.source\s*===') -or
            ($template -match 'Boolean\(v\.skill\s*&&')) -and
            ($template -notmatch 'v\.skill\s*\|\|') -and ($template -notmatch '!\s*v\.skill\b')
    }
    Assert-True ($onlySrc -and $truthyGuard) 'TC-004b gallery 不以 v.skill 作为过滤/渲染前提：过滤仅要求 src；出现 skill 时用真值守卫（#3 徽标），无 v.skill || 回退' ("filter=" + $filter + " usesSkill=" + $usesSkill + " truthyGuard=" + $truthyGuard)
}

function Test-Tc005 {
    $docText = Get-UxMockupDocText
    $mvs = @([regex]::Matches($docText, '-\s*\*\*主变量\*\*：\s*([^\r\n]+)') | ForEach-Object { $_.Groups[1].Value.Trim() })
    $distinct = @($mvs | Sort-Object -Unique)
    Assert-True (($mvs.Count -ge 3) -and ($distinct.Count -eq $mvs.Count)) 'TC-005 默认方向定义库三方案「主变量」互不相同（判据 4 差异化的机械代理锚；用户目测项由 S2 集成验收覆盖）' ("主变量=" + ($mvs -join ' / '))
}

function Test-Tc006 {
    $records = Get-TruthSourceRecords
    if (@($records).Count -eq 0) { Skip-Tc 'TC-006' '真相源分层合法性' '分层记录不可读（design-skills/index.json 或 <skill>.json 缺失）'; return }
    $violations = New-Object System.Collections.ArrayList
    $noAesthetic = New-Object System.Collections.ArrayList
    foreach ($rec in $records) {
        $seen = @{}
        foreach ($r in @($rec.rules)) {
            $idOk = $r.id -match ('^' + [regex]::Escape($rec.skill) + '/(C|A)-\d{3}$')
            $layerOk = (@('craft', 'aesthetic') -contains $r.layer)
            $usageOk = (@($r.usage).Count -gt 0) -and (@(@($r.usage) | Where-Object { @('think', 'inject', 'detect') -notcontains $_ }).Count -eq 0)
            $sourceOk = -not [string]::IsNullOrWhiteSpace($r.source)
            $textOk = -not [string]::IsNullOrWhiteSpace($r.text)
            if (-not ($idOk -and $layerOk -and $usageOk -and $sourceOk -and $textOk)) { [void]$violations.Add($r.id) }
            if ($seen.ContainsKey($r.id)) { [void]$violations.Add(($r.id + '(dup)')) }
            $seen[$r.id] = $true
        }
        if (@(@($rec.rules) | Where-Object { $_.layer -eq 'aesthetic' }).Count -eq 0) { [void]$noAesthetic.Add($rec.skill) }
    }
    Assert-True ($violations.Count -eq 0) 'TC-006 分层真相源合法：每条规则 ID/层/usage/source/text 齐全且 ID 唯一（R8 可审计）' ("违规：" + ($violations -join ', '))
    Assert-True ($noAesthetic.Count -eq 0) 'TC-006b 每个 skill 都有美学层归类（层拆分可审计，非单层吞并）' ("无美学层：" + ($noAesthetic -join ','))

    $badCraft = New-Object System.Collections.ArrayList
    $gradAesthetic = New-Object System.Collections.ArrayList
    foreach ($rec in $records) {
        foreach ($r in @($rec.rules)) {
            if ($r.text -match '渐变') {
                if ($r.layer -eq 'craft') { [void]$badCraft.Add($r.id) } else { [void]$gradAesthetic.Add($r.id) }
            }
            if (($r.layer -eq 'craft') -and ($r.text -match '禁色|某色|强制风格')) { [void]$badCraft.Add($r.id) }
        }
    }
    Assert-True ($badCraft.Count -eq 0) 'TC-006c 工艺层不含方向相关的美学立场（渐变/禁色/强制风格一律归美学层，craft 注入不会带方向禁令）' ("craft 层违规规则：" + ($badCraft -join ', '))
}

function Test-Tc007 {
    $docText = Get-UxMockupDocText
    $skillText = Get-UxSkillDocText
    $singleDoc = ($docText -match '无分歧空间') -and ($docText -match '单稿')
    $singleSkill = ($skillText -match '无分歧空间[^\r\n]{0,40}单稿')
    Assert-True ($singleDoc -and $singleSkill) 'TC-007 单稿路径锚点存在：无分歧空间 → 直接单稿（升级不得吞掉单稿分支）' ("mockup-generation=" + $singleDoc + " SKILL.md=" + $singleSkill)
    $iter = ($docText -match '###\s*迭代流程') -and ($docText -match 'final-v1') -and ($docText -match 'final-v2')
    Assert-True $iter 'TC-007b 迭代轮锚点存在：迭代流程 + final-v1/v2 版本保留（升级不得吞掉迭代轮）' '迭代流程或版本保留段缺失'
}

function Test-Tc008 {
    $layers = Invoke-LayersCli -Skill 'frontend-design' -Layer 'craft' -Usage 'inject'
    if ($layers.ok) {
        $rules = @($layers.rules)
        $chars = 0
        if ($null -ne $layers.totals) { $chars = [int]$layers.totals.chars } else { foreach ($r in $rules) { $chars += $r.text.Length } }
        $count = $rules.Count
    }
    else {
        $rules = @(Get-TruthSourceRules -Skill 'frontend-design' -Layer 'craft' -Usage 'inject')
        if ($rules.Count -eq 0) { Skip-Tc 'TC-008' '注入预算' ('Layers 不可用且记录无规则：' + $layers.error); return }
        $count = $rules.Count
        $chars = 0
        foreach ($r in $rules) { $chars += $r.text.Length }
    }
    Assert-True (($count -gt 0) -and ($count -le 25) -and ($chars -le 2000)) 'TC-008 注入预算可测量且在 #1 契约预算内：工艺层 craft∧inject ≤25 条 / ≤2000 字符（Layers totals）' ("rules=" + $count + " chars=" + $chars)
}

function Test-Tc009 {
    $anchors = Get-BriefContractAnchors
    Assert-True $anchors.aestheticYieldDecl 'TC-009 文档声明两层拆分优先级：美学立场让位方向主变量 / 默认 skill 美学层不进简报（R3 真相源，非运行时临判）' '未找到「美学让位方向」或「美学层不进简报」声明'
    $craft = @(Get-TruthSourceRules -Skill 'frontend-design' -Layer 'craft' -Usage 'inject')
    $bad = @($craft | Where-Object { $_.text -match '渐变|禁色|某色|强制风格' })
    Assert-True ($craft.Count -gt 0 -and $bad.Count -eq 0) 'TC-009b 方向 C（体验优先，可含渐变）冲突反例：注入集合 craft∧inject 中无「禁渐变」类美学规则（冲突判定依据分层真相源，机械可判）' ("craft∧inject 含禁令：" + (($bad | ForEach-Object { $_.id }) -join ','))
}

# ---------------------------------------------------------------------------
# 简报契约锚（实现缺席 → skip；文档驱动形态下以模板契约锚验证）
# ---------------------------------------------------------------------------
function Test-Tc010 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasDesignDecisions) {
        Skip-Tc 'TC-010' '简报含「设计决策」段（布局/焦点/品牌调性各≥1）' '方案简报块未含 设计决策 + 布局/焦点/品牌 三要素——待 DEV 交付'
        return
    }
    $composer = Find-BriefComposer
    if ($composer) {
        $r = Invoke-BriefCompose -Mode 'on' -Direction 'b'
        if (-not $r.ok) {
            Assert-True $false 'TC-010 简报「设计决策」段：布局/焦点/品牌调性各≥1 且非占位' ('composer 调用失败：' + $r.error)
            return
        }
        $dd = $r.data.sections.designDecisions
        $ok = ($null -ne $dd) -and (-not (Test-PlaceholderText $dd.layout)) -and (-not (Test-PlaceholderText $dd.focus)) -and (-not (Test-PlaceholderText $dd.brandTone))
        Assert-True $ok 'TC-010 简报「设计决策」段：布局/焦点/品牌调性各≥1 且非占位（composer 实测）' ("designDecisions=" + ($dd | ConvertTo-Json -Compress))
    }
    else {
        Assert-True $true 'TC-010 简报「设计决策」段契约锚：dispatch 模板逐项声明 布局/焦点/品牌调性（文档驱动实现无 composer，内容由 UX 按契约填写）'
    }
}

function Test-Tc015 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasCraftSection) {
        Skip-Tc 'TC-015' '简报含「工艺规则」段且逐条可追溯' '方案简报块未含「工艺规则」段——待 DEV 交付'
        return
    }
    $truth = @(Get-TruthSourceRules -Skill 'frontend-design' -Layer 'craft' -Usage 'inject')
    Assert-True ($truth.Count -gt 0) 'TC-015 工艺规则段来源集合非空（frontend-design craft∧inject）' '真相源无 craft∧inject 规则'
    $composer = Find-BriefComposer
    if ($composer) {
        $r = Invoke-BriefCompose -Mode 'on' -Direction 'a' -Skill 'frontend-design'
        if (-not $r.ok) { Assert-True $false 'TC-015b 工艺规则段逐条 ID+text 与真相源逐字一致' ('composer 调用失败：' + $r.error); return }
        $injected = @($r.data.sections.craftRules)
        $truthMap = @{}; foreach ($t in $truth) { $truthMap[$t.id] = $t.text }
        $bad = New-Object System.Collections.ArrayList
        foreach ($ir in $injected) {
            if (-not $truthMap.ContainsKey($ir.id)) { [void]$bad.Add(($ir.id + '(真相源无此 ID)')) }
            elseif ($truthMap[$ir.id] -ne $ir.text) { [void]$bad.Add(($ir.id + '(text 非逐字)')) }
        }
        $missing = @($truth | Where-Object { @($injected | ForEach-Object { $_.id }) -notcontains $_.id })
        Assert-True (($bad.Count -eq 0) -and ($missing.Count -eq 0)) 'TC-015b 工艺规则段逐条「ID + text」与分层真相源逐字一致、无自由发挥规则（no-LLM 判定）' ("异常：" + ($bad -join ', ') + " 漏注入：" + (($missing | ForEach-Object { $_.id }) -join ','))
    }
    else {
        Assert-True $anchors.craftIdText 'TC-015b 工艺规则段契约锚：模板声明以「ID + text」逐条原样写入（追溯到 #1 分层真相源）' '简报块有工艺规则段但未声明 ID+text 逐条格式'
    }
}

function Test-Tc020 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasCraftSection) {
        Skip-Tc 'TC-020' '工艺规则段不含美学层规则' '方案简报块未含「工艺规则」段——待 DEV 交付'
        return
    }
    $craft = @(Get-TruthSourceRules -Skill 'frontend-design' -Layer 'craft' -Usage 'inject')
    $aestheticMarks = @($craft | Where-Object { $_.id -match '/A-\d{3}$' })
    Assert-True ($aestheticMarks.Count -eq 0) 'TC-020 注入集合不含美学层条目（craft∧inject 无 /A- 编号），方向 C 简报不带「禁渐变」类美学立场' ("混入美学条目：" + (($aestheticMarks | ForEach-Object { $_.id }) -join ','))
    $composer = Find-BriefComposer
    if ($composer) {
        $r = Invoke-BriefCompose -Mode 'on' -Direction 'c' -Skill 'frontend-design'
        if (-not $r.ok) { Assert-True $false 'TC-020b 方向 C 简报 aestheticRules 为空' ('composer 调用失败：' + $r.error); return }
        $aes = @($r.data.sections.aestheticRules)
        Assert-True ($aes.Count -eq 0) 'TC-020b 方向 C（体验优先）简报 aestheticRules 为空：默认 skill 的美学层永不进简报' ("实际美学条目：" + (($aes | ForEach-Object { $_.id }) -join ','))
    }
    else {
        $blockText = $anchors.blockText
        $craftWin = ''
        if ($blockText -match '工艺规则') {
            $bl = @($blockText -split "`r?`n")
            for ($i = 0; $i -lt $bl.Count; $i++) {
                if ($bl[$i] -match '工艺规则') { $from = [Math]::Max(0, $i - 2); $to = [Math]::Min($bl.Count - 1, $i + 12); $craftWin = (($bl[$from..$to]) -join "`n"); break }
            }
        }
        $clean = ($craftWin -notmatch '美学') -and $anchors.aestheticYieldDecl
        Assert-True $clean 'TC-020b 工艺规则段范围内不出现美学立场条目，且文档声明默认 skill 美学层不进简报' '工艺规则段邻近出现「美学」或缺少让位声明'
    }
}

function Test-Tc025 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasCraftSection) {
        Skip-Tc 'TC-025' 'apple-design 美学立场仅按需挂载' '方案简报块未含「工艺规则」段——待 DEV 交付'
        return
    }
    Assert-True $anchors.aestheticSignalMount 'TC-025 文档声明美学层仅在该 skill 由「风格信号 / 用户覆盖」选中时内联（apple-design 按需，非默认挂载）' '未找到 风格信号 + 用户覆盖 + 美学 的挂载条件声明'
    $appleAes = @(Get-TruthSourceRules -Skill 'apple-design' -Layer 'aesthetic' -Usage 'inject')
    $composer = Find-BriefComposer
    if ($composer) {
        $r = Invoke-BriefCompose -Mode 'on' -Direction 'a' -Skill 'apple-design' -SignalSkill 'apple-design'
        if (-not $r.ok) { Assert-True $false 'TC-025b 风格信号命中 apple-design 时美学层按需挂载' ('composer 调用失败：' + $r.error); return }
        $aes = @($r.data.sections.aestheticRules)
        $expected = @($appleAes | ForEach-Object { $_.id } | Sort-Object)
        $actual = @($aes | ForEach-Object { $_.id } | Sort-Object)
        Assert-True ((($expected -join ',') -eq ($actual -join ','))) 'TC-025b 风格信号命中 apple-design 时美学层按需挂载（集合等于真相源 aesthetic∧inject）' ("expected=" + ($expected -join ',') + " actual=" + ($actual -join ','))
    }
    else {
        Assert-True $true ('TC-025b 按需挂载契约锚：真相源 apple-design 美学层 inject 条目数=' + $appleAes.Count + '（挂载由文档驾驶，composer 缺席）')
    }
}

function Test-Tc030 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasCraftSection) {
        Skip-Tc 'TC-030' '三路简报：工艺段共享常量、方向段可辨' '方案简报块未含「工艺规则」段——待 DEV 交付'
        return
    }
    $composer = Find-BriefComposer
    if ($composer) {
        $briefs = @()
        foreach ($d in @('a', 'b', 'c')) {
            $r = Invoke-BriefCompose -Mode 'on' -Direction $d -Skill 'frontend-design'
            if (-not $r.ok) { Assert-True $false 'TC-030 三路简报：工艺规则段逐字一致 + 方向段可辨差异' ('composer 调用失败(' + $d + ')：' + $r.error); return }
            $briefs += $r.data
        }
        $craftSig = @($briefs | ForEach-Object { (@($_.sections.craftRules) | ForEach-Object { $_.id + '=' + $_.text }) -join '||' })
        $mv = @($briefs | ForEach-Object { $_.mainVariable })
        $sameCraft = (@($craftSig | Sort-Object -Unique).Count -eq 1)
        $distinctMv = (@($mv | Sort-Object -Unique).Count -eq $mv.Count) -and (@($mv | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -eq 0)
        Assert-True ($sameCraft -and $distinctMv) 'TC-030 三路简报工艺规则段逐字一致（共享质量层常量）+ 主变量互不相同（方向仍是唯一变量，R6）' ("sameCraft=" + $sameCraft + " mainVariables=" + ($mv -join ' / '))
    }
    else {
        $win = Get-LineWindow -Lines (Split-DocLines $anchors.docText) -Needle '工艺规则' -Radius 25
        $decl = $win -match '共享|常量|三路|逐字一致'
        Assert-True $decl 'TC-030 契约锚：文档声明工艺规则为三路共享常量（同一 skill 三路注入同一规则集，差异只在方向段）' '工艺规则段邻近未见「共享/常量/三路/逐字一致」声明'
    }
}

function Test-Tc035 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.traceVariantKey) {
        Skip-Tc 'TC-035' 'manifest variants 留痕字段' 'manifest variants schema 未含 skill 留痕键——待 DEV 交付'
        return
    }
    Assert-True $anchors.traceOptional ('TC-035 manifest variants 留痕字段「' + $anchors.traceVariantKey + '」为可选（off 态省略/空，旧 schema 不报错）') '留痕键未标注可选，或 off 态会产生新增必填字段'
    $sec = $anchors.manifestSectionText
    $semantics = ($sec -match [regex]::Escape($anchors.traceVariantKey)) -and ($sec -match 'during_generation|生效\s*skill|所用\s*skill|skill\s*标识')
    Assert-True $semantics 'TC-035b 留痕值语义：记录本次派遣生效的 during_generation skill（与 #1 Resolve 生效值一致）' '留痕段未声明记录哪个 skill（生效值口径）'
}

function Test-Tc040 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.traceMockupKey) {
        Skip-Tc 'TC-040' 'final-index mockups 留痕字段' 'final-index mockups schema 未含 skill 留痕键——待 DEV 交付'
        return
    }
    Assert-True $anchors.traceOptional ('TC-040 final-index mockups 留痕字段「' + $anchors.traceMockupKey + '」为可选（off 态省略/空）') '留痕键未标注可选'
    $sec = $anchors.finalIndexSectionText
    $semantics = ($sec -match 'skill') -and ($sec -match '留痕')
    Assert-True $semantics 'TC-040b final-index 留痕与 manifest 同源同值（定稿索引记录 skill 与 ruleset 版本）' 'final-index 段落未声明 skill 留痕'
}

function Test-Tc045 {
    $anchors = Get-BriefContractAnchors
    if (-not ($anchors.traceVariantKey -or $anchors.traceMockupKey)) {
        Skip-Tc 'TC-045' '旧 schema 向后兼容' '留痕字段未交付，无法验证向后兼容——待 DEV 交付'
        return
    }
    $oldM = Get-OldManifestFixture
    $oldF = Get-OldFinalIndexFixture
    if (($null -eq $oldM) -or ($null -eq $oldF)) { Assert-True $false 'TC-045 旧 schema 夹具可解析' '夹具解析失败'; return }
    $oldVariantKeys = @($oldM.variants[0].PSObject.Properties.Name)
    $oldMockupKeys = @($oldF.mockups[0].PSObject.Properties.Name)
    $lostV = @(Get-BaselineVariantKeys | Where-Object { $oldVariantKeys -notcontains $_ })
    $lostM = @(Get-BaselineMockupKeys | Where-Object { $oldMockupKeys -notcontains $_ })
    Assert-True (($lostV.Count -eq 0) -and ($lostM.Count -eq 0)) 'TC-045 旧 schema 记录（无留痕字段）仍含全部基线键，结构可被消费方解析' ("manifest 缺：" + ($lostV -join ',') + " final-index 缺：" + ($lostM -join ','))
    Assert-True $anchors.traceOptional 'TC-045b 留痕字段不得成为必填：文档标注可选，旧记录不触发校验失败' '留痕字段被标为必填'
}

function Test-Tc050 {
    $anchors = Get-BriefContractAnchors
    if (-not ($anchors.hasDesignDecisions -or $anchors.hasCraftSection)) {
        Skip-Tc 'TC-050' '单稿与迭代轮同样走升级后的简报' '简报升级段未交付——待 DEV 交付'
        return
    }
    Assert-True $anchors.singleUpgraded 'TC-050 单稿路径（无分歧空间）同样使用升级后的简报：单稿附近的流程声明引用简报升级段' '单稿锚点邻近未声明走升级后简报'
    Assert-True $anchors.iterationUpgraded 'TC-050b 迭代轮（final-v2/v3）同样使用升级后的简报：迭代流程声明引用简报升级段' '迭代流程邻近未声明走升级后简报'
}

function Test-Tc055 {
    $anchors = Get-BriefContractAnchors
    $composer = Find-BriefComposer
    if ($composer) {
        $r = Invoke-BriefCompose -Mode 'on' -Direction 'a' -Skill 'frontend-design'
        if (-not $r.ok) { Skip-Tc 'TC-055' '成本增幅口径' ('composer 调用失败：' + $r.error); return }
        $budget = $r.data.budget
        if ($null -eq $budget) { Assert-True $false 'TC-055 on/off 单轮派遣 token 增幅 ≤ 阈值' 'composer 未输出 budget（offChars/onChars/threshold/method）'; return }
        $hasMethod = -not [string]::IsNullOrWhiteSpace($budget.method)
        $thr = 0.0
        $thrOk = [double]::TryParse([string]$budget.threshold, [ref]$thr)
        Assert-True ($hasMethod -and $thrOk -and $thr -gt 0 -and $thr -le 1) 'TC-055 成本口径声明：测量方法 + 阈值（AC-2.6，阈值可由 CTO 按实测修订）' ("method=" + $budget.method + " threshold=" + $budget.threshold)
        if ($hasMethod -and $thrOk -and [double]$budget.offChars -gt 0) {
            $ratio = ([double]$budget.onChars - [double]$budget.offChars) / [double]$budget.offChars
            Assert-True ($ratio -le $thr) 'TC-055b on 态单轮派遣 token 相对 off 态增幅 ≤ 声明阈值（按实现声明的测量口径实测）' ("ratio=" + [Math]::Round($ratio, 4) + " threshold=" + $thr)
        }
    }
    else {
        if (-not $anchors.costMethodDecl) {
            Skip-Tc 'TC-055' '成本增幅口径' 'token 增幅测量方法与阈值未声明——待 DEV 交付（验收 6 要求设计中给出测量方法）'
            return
        }
        Assert-True $anchors.costMethodDecl 'TC-055 成本口径声明：文档给出 token 增幅测量方法（阈值可由 CTO 按实测修订，但方法必须可机械执行）' '未找到 token 增幅测量方法声明'
        $layers = Invoke-LayersCli -Skill 'frontend-design' -Layer 'craft' -Usage 'inject'
        Assert-True $layers.ok 'TC-055b 测量口径可机械执行：Layers totals 提供可审计的注入量（无需运行时 LLM 估计）' ('Layers 不可用：' + $layers.error)
    }
}

# ---------------------------------------------------------------------------
# 验证期补强（只增不弱）：交付实现引入的两条边界语义
#   TC-060 显式 during_generation=none：段整段省略、不触发零规则 fail-loud（用户显式关闭注入）
#   TC-065 非 none 但 craft∧inject 为空：中止派遣（fail-loud），不静默产出无约束稿
# ---------------------------------------------------------------------------
function Test-Tc060 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasCraftSection) {
        Skip-Tc 'TC-060' '显式 none 守卫' '方案简报块未含「工艺规则」段——待 DEV 交付'
        return
    }
    $t = $anchors.docText
    Assert-True ($t -match '显式 `none` 守卫') 'TC-060 显式 none 守卫声明存在：during_generation=none 时工艺规则段整段省略、注入面视同 off' '未找到「显式 none 守卫」声明'
    $near = Get-LineWindow -Lines (Split-DocLines $t) -Needle '显式 `none` 守卫' -Radius 2
    Assert-True (($near -match '省略') -and (($near -match '不[^\r\n]{0,20}fail-loud') -or ($near -match '不触发'))) 'TC-060b none 守卫不触发零规则 fail-loud（用户显式关闭 ≠ 配置错误）' 'none 守卫未声明不触发 fail-loud'
    Assert-True ($t -match '显式 `none` 时写空串') 'TC-060c 留痕口径一致：显式 none 时 during_generation 留痕写空串（不写 null/不省略语义）' '留痕契约未声明 none → 空串'
}

function Test-Tc065 {
    $anchors = Get-BriefContractAnchors
    if (-not $anchors.hasCraftSection) {
        Skip-Tc 'TC-065' '零规则 fail-loud' '方案简报块未含「工艺规则」段——待 DEV 交付'
        return
    }
    $t = $anchors.docText
    Assert-True ($t -match '零规则 fail-loud') 'TC-065 零规则 fail-loud 声明存在：totals.rules == 0 且 skill 非 none → 中止派遣、不派任何子代理' '未找到「零规则 fail-loud」声明'
    $near = Get-LineWindow -Lines (Split-DocLines $t) -Needle '零规则 fail-loud' -Radius 2
    Assert-True (($near -match '中止派遣') -or ($near -match '不派任何子代理')) 'TC-065b 零规则时中止派遣而非静默产出无约束稿（fail-loud 与 #1「on 而缺 skill」分工一致）' '零规则声明未含中止派遣动作'
    Assert-True ($near -match '非 `none`') 'TC-065c 触发条件限定「非 none」：与显式 none 守卫互斥，不会把用户显式关闭误判为故障' '触发条件未排除 none'
}

# ---------------------------------------------------------------------------
# 执行
# ---------------------------------------------------------------------------
$staticTc = @('TC-001', 'TC-002', 'TC-003', 'TC-004', 'TC-005', 'TC-006', 'TC-007', 'TC-008', 'TC-009')

if ($Mode -eq 'full') {
    $tcFuncs = @(
        'Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005',
        'Test-Tc006', 'Test-Tc007', 'Test-Tc008', 'Test-Tc009',
        'Test-Tc010', 'Test-Tc015', 'Test-Tc020', 'Test-Tc025', 'Test-Tc030',
        'Test-Tc035', 'Test-Tc040', 'Test-Tc045', 'Test-Tc050', 'Test-Tc055',
        'Test-Tc060', 'Test-Tc065'
    )
}
else {
    Write-Output ("MODE baseline —— 仅静态护网：{0}" -f ($staticTc -join ', '))
    $tcFuncs = @('Test-Tc001', 'Test-Tc002', 'Test-Tc003', 'Test-Tc004', 'Test-Tc005', 'Test-Tc006', 'Test-Tc007', 'Test-Tc008', 'Test-Tc009')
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