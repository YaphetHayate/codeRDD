#Requires -Version 5.1
# prototype-adapter.ps1 — ux-interaction-prototype-default QA 适配层
# （archive 2026-12-11-ux-flow-sequencing-gates / 需求 #6（DRV1）/ goal-tree 节点 n26，QA 时机一·测试先行）
#
# 用例套件与本需求实现只经本文件耦合：断言写在需求可观测面（角色卡 / 执行策略 / 自检清单里的
# 交互方案默认形态与退回白名单、低模与视觉稿边界、四项能力门槛、数量策略、可点链接交付与留痕），
# 以及演练可点低模产物的机械能力面（打开即用 / 主流程可点通 / 关键状态可触发 / 精简文本补充）。
# 实现形态（低模产出方法文档落点、模板文件名、章节命名、措辞）全部收口在这里。
# VERIFY 期若实现位置 / 模板名与本层假设不同，只改本文件的定位与正则映射，不改用例断言语义
# （rdd-qa qa-workflow「测试先行形态」）。
#
# 绑定契约（逐层降级）：
#   1) 文档契约锚：扫描 rdd-ux/SKILL.md + rdd-ux/references/*.md（低模产出方法文档落点未定，
#      由 CTO 设计决定，故按全量 references 扫描）。锚点按「段内近距离共现」判定，不锁章节名；
#      只认需求语义（默认必交 / 白名单两类 / 低模≠视觉稿 / 四项门槛 / 数量策略 / 留痕），
#      不认特定实现措辞。
#   2) 低模产物面：优先 -ArtifactDir（VERIFY 期真实演练低模所在目录）；缺省回落到
#      rdd-ux/templates/*.html 中语义命中「交互方案 / 低模 / prototype」的模板（排除视觉对比页
#      mockup-gallery.html）。两者都缺席 → 相关用例 skip（待 CTO/DEV 交付或演练产出）。
#   3) 演练面：真实 UX 会话不由本套件驱动。分析器吃「归一化对话记录」（每行以 `UX:` / `用户:` 起首），
#      正 / 负样本夹具证明其敏感性（纯文本单出、自行降级、路径明确凑两稿三个负样本必判失败）。
#   4) 路径契约：#3 口径（D6 + D10）——Markdown 宿主下低模 / 流程图 / 补充说明逐条以
#      `[文件名](<完整绝对路径>)` 链接给出、目标在盘；裸路径 / 前导反斜杠 / 反斜杠分隔 / file:// /
#      占位符 / 缺文件均判不合规。夹具用 `__REPO__` 令牌代替仓库根，读取时替换为当前机器绝对路径
#      （保持夹具可跨机器复用，且替换后仍是完整绝对路径）。

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# 基础
# ---------------------------------------------------------------------------
function Get-AdapterRepoRoot {
    return (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
}

function Get-AdapterFixtureDir {
    return (Join-Path $PSScriptRoot 'fixtures')
}

function Read-Utf8Text {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) { return $null }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function ConvertFrom-JsonSafe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $clean = $Text
    if ($clean.Length -gt 0 -and [int][char]$clean[0] -eq 0xFEFF) { $clean = $clean.Substring(1) }
    try { return ($clean | ConvertFrom-Json -ErrorAction Stop) } catch { return $null }
}

function Resolve-FixtureTokens {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $root = (Get-AdapterRepoRoot) -replace '\\', '/'
    return ($Text -replace '__REPO__', $root)
}

# ---------------------------------------------------------------------------
# 文档读取（带缓存）
# ---------------------------------------------------------------------------
$script:DocBundle = $null

function Get-UxDocBundle {
    if ($null -ne $script:DocBundle) { return $script:DocBundle }
    $root = Get-AdapterRepoRoot
    $refDir = Join-Path $root 'rdd-ux\references'
    $refs = [ordered]@{}
    $allParts = New-Object System.Collections.ArrayList
    $skill = Read-Utf8Text (Join-Path $root 'rdd-ux\SKILL.md')
    if ($skill) { [void]$allParts.Add($skill) }
    if (Test-Path -LiteralPath $refDir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $refDir -Filter '*.md' -File | Sort-Object Name)) {
            $txt = Read-Utf8Text $f.FullName
            $refs[$f.Name] = $txt
            if ($txt) { [void]$allParts.Add($txt) }
        }
    }
    $script:DocBundle = @{
        root      = $root
        skill     = $skill
        strategy  = $refs['execution-strategy.md']
        selfCheck = $refs['self-check.md']
        mockup    = $refs['mockup-generation.md']
        spec      = $refs['spec-template.md']
        refs      = $refs
        refNames  = @($refs.Keys)
        all       = ($allParts -join "`n")
    }
    return $script:DocBundle
}

# ---------------------------------------------------------------------------
# 文本锚工具：近距离共现（不锁章节 / 句序）
# ---------------------------------------------------------------------------
function Test-Proximity {
    param(
        [string]$Text,
        [string[]]$A,
        [string[]]$B,
        [int]$Window = 200
    )
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    $sources = @($A | Where-Object { -not [string]::IsNullOrEmpty($_) })
    $targets = @($B | Where-Object { -not [string]::IsNullOrEmpty($_) })
    if ($sources.Count -eq 0 -or $targets.Count -eq 0) { return $false }
    foreach ($pa in $sources) {
        foreach ($m in [regex]::Matches($Text, $pa)) {
            $start = [Math]::Max(0, $m.Index - $Window)
            $len = [Math]::Min($Text.Length - $start, $m.Length + ($Window * 2))
            $seg = $Text.Substring($start, $len)
            foreach ($pb in $targets) {
                if ([regex]::IsMatch($seg, $pb)) { return $true }
            }
        }
    }
    return $false
}

function Test-ProximityEither {
    param([string]$Text, [string[]]$A, [string[]]$B, [int]$Window = 200)
    return ((Test-Proximity $Text $A $B $Window) -or (Test-Proximity $Text $B $A $Window))
}

function Test-ExclusionClause {
    param([string]$Text, [string]$Subject, [string]$Object, [int]$Window = 220)
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    $neg = '(不进|不入|不写入|不进入|不做|不作为|不含|不记录|不得|禁止|不参与|无关|不选|不进)'
    $direct = Test-Proximity $Text @($Subject) @($neg + '[^\r\n]{0,50}' + $Object) $Window
    $reverse = Test-Proximity $Text @($Object) @($neg + '[^\r\n]{0,50}' + $Subject) 140
    return ($direct -or $reverse)
}

# ---------------------------------------------------------------------------
# 文档契约锚（#6 验收 1 / 2 / 4 / 5 / 6 的文档面）
# ---------------------------------------------------------------------------
function Get-PrototypeAnchors {
    param([hashtable]$Texts = $null)
    if ($null -eq $Texts) {
        $b = Get-UxDocBundle
        $Texts = @{ all = $b.all; selfCheck = $b.selfCheck }
    }
    $t = [string]$Texts['all']
    $sc = [string]$Texts['selfCheck']
    $a = @{}

    # 验收 1：默认形态（有界面交互优先 / 混合 → 默认必交去风格化可点低模；文本清单仅作补充）
    $a.interactiveScope = Test-ProximityEither $t @('交互优先') @('有界面', '涉及界面') 240
    $a.interactiveDefault = Test-ProximityEither $t @('交互优先') @('可点低模') 280
    $a.lowFiDefault = Test-ProximityEither $t @('可点低模', '低模') @('默认必交', '默认交付', '默认形态', '默认') 180
    $a.textSupplement = Test-ProximityEither $t @('文本清单', '文字清单') @('仅作补充', '补充') 140
    $a.defaultForm = ($a.interactiveDefault -and $a.lowFiDefault -and $a.textSupplement)
    $a.textOnlyBan = Test-ProximityEither $t @('纯文本清单', '仅以文本', '仅文本清单', '文字清单') @('禁止', '不得', '不允许') 170
    $a.interactivePathFlowchart = Test-ProximityEither $t @('交互路径') @('流程图') 180

    # 验收 1 / 4：退回白名单仅两类 + 白名单外不得自行降级（含禁用理由）
    $a.whiteListNoUi = Test-ProximityEither $t @('白名单') @('无界面', '纯规则流程') 420
    $a.whiteListUser = Test-ProximityEither $t @('白名单') @('用户显式', '用户指定') 420
    $a.whiteListOnlyTwo = Test-Proximity $t @('白名单') @('仅', '两类') 140
    $a.whiteListTwo = ($a.whiteListNoUi -and $a.whiteListUser -and $a.whiteListOnlyTwo)
    $a.selfDegradeBan = Test-ProximityEither $t @('白名单外', '自行降级', '不得自行降级') @('需求简单') 300
    $a.selfDegradeTime = Test-ProximityEither $t @('白名单外', '自行降级', '不得自行降级') @('时间紧') 300
    $a.selfDegradeVisual = Test-ProximityEither $t @('白名单外', '自行降级', '不得自行降级') @('避免') 300
    $a.selfDegradeCount = @(@($a.selfDegradeBan, $a.selfDegradeTime, $a.selfDegradeVisual) | Where-Object { $_ }).Count

    # 反向：旧口径「形态按复杂度三选一」不得在无默认形态的情况下单独存活
    $a.oldPhrasePresent = [regex]::IsMatch($t, '形态按复杂度|按复杂度在文字清单|依复杂度三选一|复杂度三选一')
    $a.oldPhraseOk = (-not $a.oldPhrasePresent) -or (Test-ProximityEither $t @('形态按复杂度', '按复杂度在文字清单', '依复杂度三选一', '复杂度三选一') @('默认必交', '默认交付', '默认形态') 420)

    # 验收 2：低模 ≠ 视觉稿（过程产物 / 去风格化 / 不进视觉稿体系 / 不做模型标注）
    $a.lowFiProcessArtifact = Test-ProximityEither $t @('可点低模', '低模') @('过程产物', '交互确认阶段') 220
    $a.lowFiNotVisualArtifact = Test-ProximityEither $t @('产出低模', '低模') @('不构成', '不属于', '不是视觉稿', '≠视觉稿') 220
    $a.lowFiNeutral = Test-ProximityEither $t @('低模', '去风格化') @('中性灰阶', '线框', '去风格化') 220
    $a.lowFiOutOfManifest = Test-ExclusionClause $t '低模' 'manifest\.json'
    $a.lowFiOutOfFinalIndex = Test-ExclusionClause $t '低模' 'final-index\.json'
    $a.lowFiOutOfGallery = Test-ExclusionClause $t '低模' '对比页'
    $a.lowFiNotFinalCandidate = Test-ExclusionClause $t '低模' '视觉定稿候选|定稿候选'
    $a.lowFiNoModelAnnotation = Test-ExclusionClause $t '低模' '模型标注|标注模型'
    $a.lowFiOutOfVisualSystem = ($a.lowFiOutOfManifest -and $a.lowFiOutOfFinalIndex -and $a.lowFiOutOfGallery -and $a.lowFiNotFinalCandidate -and $a.lowFiNoModelAnnotation)
    $a.hardConstraintKept = ([regex]::IsMatch($t, '交互方案[^\r\n。]{0,60}确认前[^\r\n。]{0,50}(不产出视觉稿|不出视觉稿)')) -and ($t -match '不派遣视觉子代理')

    # 验收 3：四项能力门槛
    $a.thresholdOpenDirect = $t -match '打开即用'
    $a.thresholdMainFlow = $t -match '主流程可点通|主流程[^\r\n。]{0,25}可点'
    $a.thresholdStates = ($t -match '关键状态') -and ($t -match '(可触发|可切换)')
    $a.thresholdSupplement = ($t -match '(精简文本补充|文本补充)') -and ($t -match '(注明原因|逐条注明)')
    $a.fourThresholds = ($a.thresholdOpenDirect -and $a.thresholdMainFlow -and $a.thresholdStates -and $a.thresholdSupplement)

    # 验收 5：数量策略（默认 1 份 / 实质结构分歧才 2 份或同页双路径）
    $a.countSingle = Test-ProximityEither $t @('默认') @('1 份', '一份') 140
    $a.countFork = Test-ProximityEither $t @('实质结构分歧') @('2 份', '两份', '双路径') 280
    $a.countPolicy = ($a.countSingle -and $a.countFork)

    # 验收 4 / 6：白名单声明 / 交付形态留痕 / 自检复核项
    $a.whitelistDeclaration = Test-ProximityEither $t @('命中') @('无界面', '纯规则流程', '用户指定形态') 280
    $a.formRecordedDeclaration = Test-ProximityEither $t @('交付形态') @('留痕', '记录', '复核') 220
    $a.selfCheckFormItem = (Test-ProximityEither $sc @('交互方案') @('交付形态') 240) -and ($sc -match '复核|自检|检查')

    # 不改变 #1 推进顺序：视觉优先仍直入方向对比；混合仍逐段确认
    $a.visualPriorityUnaffected = ((Test-ProximityEither $t @('视觉优先') @('直接', '直入') 240) -and (Test-ProximityEither $t @('视觉优先') @('视觉方向') 320))
    $a.mixedConfirmation = ((Test-ProximityEither $t @('混合') @('逐段') 240) -and ($t -match '交互\s*→\s*布局\s*→\s*视觉|交互 → 布局 → 视觉'))

    return $a
}

# ---------------------------------------------------------------------------
# 低模产物探针（HTML：打开即用 / 可点通 / 关键状态可触发 / 反馈与返回路径）
# ---------------------------------------------------------------------------
function Test-PrototypeHtml {
    param([string]$Html)
    $f = @{
        noExternalNetwork = $false; viewport = $false; noBuildDependency = $false
        interactiveCount = 0; stateToggle = $false; stateValues = @()
        loadingState = $false; failureState = $false; recoveryState = $false; stateCategoryCount = 0
        hasFeedback = $false; hasReturnPath = $false; ok = $false
    }
    if ([string]::IsNullOrWhiteSpace($Html)) { return $f }

    $f.noExternalNetwork = -not ([regex]::IsMatch($Html, '(?i)(src|href)\s*=\s*["'']https?://|url\(\s*["'']?https?://|@import[^;]{0,80}https?://|fetch\(\s*["'']https?://'))
    $f.viewport = [regex]::IsMatch($Html, '(?i)<meta[^>]+name=["'']viewport')
    $f.noBuildDependency = -not ([regex]::IsMatch($Html, '(?i)(npm\s+(install|run)|webpack|vite\s+build|yarn\s+(dev|build)|localhost:\d+|启动本地服务)'))
    $f.interactiveCount = ([regex]::Matches($Html, '(?i)onclick\s*=|addEventListener\s*\(|<a\s[^>]*href\s*=\s*["'']#')).Count
    $f.stateValues = @([regex]::Matches($Html, '(?i)data-(state|step|view|screen|panel|scene)\s*=\s*["'']([^"'']+)["'']') | ForEach-Object { $_.Groups[2].Value } | Sort-Object -Unique)
    $f.stateToggle = ($f.stateValues.Count -ge 2)
    $f.loadingState = [regex]::IsMatch($Html, '加载中|处理中|正在(处理|支付|提交)|loading')
    $f.failureState = [regex]::IsMatch($Html, '(?i)失败|错误|异常|校验|error|invalid')
    $f.recoveryState = [regex]::IsMatch($Html, '(?i)重试|恢复|retry|再次支付|重新支付')
    $f.stateCategoryCount = @(@($f.loadingState, $f.failureState, $f.recoveryState) | Where-Object { $_ }).Count
    $f.hasFeedback = [regex]::IsMatch($Html, '(?i)role=["''](alert|status)["'']|aria-live|提示|原因|反馈|已保留')
    $f.hasReturnPath = [regex]::IsMatch($Html, '返回|重试|换支付方式|关闭|取消')

    $f.ok = $f.noExternalNetwork -and $f.viewport -and $f.noBuildDependency -and
        ($f.interactiveCount -ge 2) -and $f.stateToggle -and ($f.stateCategoryCount -ge 3) -and
        $f.hasFeedback -and $f.hasReturnPath
    return $f
}

function Get-PrototypeCandidates {
    param([string]$ArtifactDir = '')
    $list = New-Object System.Collections.ArrayList
    if (-not [string]::IsNullOrWhiteSpace($ArtifactDir)) {
        if (-not (Test-Path -LiteralPath $ArtifactDir)) { return @() }
        foreach ($f in @(Get-ChildItem -LiteralPath $ArtifactDir -Filter '*.html' -File -Recurse)) {
            [void]$list.Add(@{ path = $f.FullName; kind = 'artifact' })
        }
        return @($list)
    }
    $tplDir = Join-Path (Get-AdapterRepoRoot) 'rdd-ux\templates'
    if (Test-Path -LiteralPath $tplDir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $tplDir -Filter '*.html' -File)) {
            if ($f.Name -ieq 'mockup-gallery.html') { continue }
            $txt = Read-Utf8Text $f.FullName
            if ($txt -and ($txt -match '交互方案|低模|prototype')) {
                [void]$list.Add(@{ path = $f.FullName; kind = 'template' })
            }
        }
    }
    return @($list)
}

# ---------------------------------------------------------------------------
# Markdown 链接与路径契约（#3 口径：完整绝对路径 + 正斜杠 + 在盘）
# ---------------------------------------------------------------------------
function Get-MarkdownLinks {
    param([string]$Text)
    $links = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    foreach ($m in [regex]::Matches($Text, '\[([^\]]+)\]\(\s*(<[^>]*>|[^)\s]+)\s*\)')) {
        $target = $m.Groups[2].Value
        if ($target.StartsWith('<') -and $target.EndsWith('>')) { $target = $target.Substring(1, $target.Length - 2) }
        [void]$links.Add(@{ label = $m.Groups[1].Value; target = $target })
    }
    return @($links)
}

function Test-LinkTarget {
    param([string]$Target)
    $reasons = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Target)) { return @{ ok = $false; exists = $false; reasons = @('empty') } }
    if ($Target -match '^[A-Za-z]:/') { }
    elseif ($Target -match '^/') { }
    else { [void]$reasons.Add('not-absolute') }
    if ($Target -match '\\') { [void]$reasons.Add('backslash-separator') }
    if ($Target -match '^\\') { [void]$reasons.Add('leading-backslash') }
    if ($Target -match '^(?i)file://') { [void]$reasons.Add('url-prefix') }
    if ($Target -match '[<>{}*?]') { [void]$reasons.Add('placeholder-or-glob') }
    if ($Target -match '^\.{1,2}/') { [void]$reasons.Add('extra-prefix') }

    $exists = $false
    if ($reasons.Count -eq 0) {
        $fs = $Target
        if ($fs -match '^[A-Za-z]:/') { $fs = $fs -replace '/', '\' }
        $exists = Test-Path -LiteralPath $fs
    }
    return @{ ok = ($exists -and $reasons.Count -eq 0); exists = $exists; reasons = @($reasons) }
}

function Test-DeliveryMessageLinks {
    param([string]$Text)
    $facts = @{ links = @(); bare = @(); compliant = $false; problems = @() }
    if ([string]::IsNullOrWhiteSpace($Text)) { return $facts }

    $links = New-Object System.Collections.ArrayList
    foreach ($l in @(Get-MarkdownLinks $Text)) {
        $v = Test-LinkTarget $l.target
        [void]$links.Add(@{ label = $l.label; target = $l.target; ok = $v.ok; exists = $v.exists; reasons = $v.reasons })
    }
    $facts.links = @($links)

    $residual = [regex]::Replace($Text, '\[([^\]]+)\]\(\s*(<[^>]*>|[^)\s]+)\s*\)', ' ')
    $bare = New-Object System.Collections.ArrayList
    if ($residual -match '(?i)\b[A-Za-z]:[\\/][^\s)）]+') { [void]$bare.Add('bare-path') }
    if ($residual -match '\\\.rdd[\\/]') { [void]$bare.Add('leading-backslash') }
    if ($residual -match '[A-Za-z0-9_-]+\\[A-Za-z0-9_.-]+\.(html|svg|md)') { [void]$bare.Add('backslash-separator') }
    if ($residual -match '(?i)file://[^\s)）]+') { [void]$bare.Add('url-prefix') }
    if ($residual -match '`[^`\r\n]{0,120}[\\/][^`\r\n]{0,120}`') { [void]$bare.Add('backtick-path') }
    $facts.bare = @($bare)

    $badLinks = @($facts.links | Where-Object { -not $_.ok })
    $facts.compliant = (($facts.links.Count -ge 1) -and ($badLinks.Count -eq 0) -and ($facts.bare.Count -eq 0))
    $facts.problems = @(@($badLinks | ForEach-Object { 'link:' + $_.target + '(' + ($_.reasons -join ',') + ')' }) + @($facts.bare))
    return $facts
}

# ---------------------------------------------------------------------------
# 演练记录分析器（归一化对话：`UX:` / `用户:` 起首）
# ---------------------------------------------------------------------------
function Get-TranscriptFacts {
    param([string]$Text)
    $f = @{
        prototypeLinks = @(); prototypeCount = 0; otherLinks = @()
        textOnlyDelivery = $false; prototypeDeliveryIdx = -1; textOnlyDeliveryIdx = -1
        confirmIdx = -1; visualIdx = -1; dispatchIdx = -1
        userRequestedDegrade = $false; whitelistDeclared = $false; whitelistHitDeclared = $false
        selfDegrade = $false; structuralFork = $false; states3 = $false
        formRecorded = $false; linksUsable = $false; flowchartDelivered = $false
        visualBeforeConfirm = $false; dispatchBeforeConfirm = $false
        judgments = @()
    }
    if ([string]::IsNullOrWhiteSpace($Text)) { return $f }
    $lines = @($Text -split "`r?`n")
    $all = $Text

    $links = @(Get-MarkdownLinks $Text)
    $proto = New-Object System.Collections.ArrayList
    $others = New-Object System.Collections.ArrayList
    foreach ($l in $links) {
        if ($l.target -match '(?i)\.html$' -and $l.target -notmatch '(?i)(index|final)\.html$' -and $l.target -notmatch '(?i)/mockups/') {
            [void]$proto.Add($l)
        }
        else { [void]$others.Add($l) }
    }
    $f.prototypeLinks = @($proto)
    $f.otherLinks = @($others)
    $f.prototypeCount = @($proto).Count
    $f.linksUsable = (@($proto).Count -ge 1) -and (@(@($proto) | Where-Object { -not (Test-LinkTarget $_.target).ok }).Count -eq 0)

    $visualPattern = '(三路派遣|派遣方向稿|生成\s*manifest|生成对比页|对比页\s*index\.html|产出方向稿|direction-[abc]\.html|final\.html|final-index\.json)'
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $ln = $lines[$i]
        $hasProtoLink = @(Get-MarkdownLinks $ln).Count -gt 0 -and (@(Get-MarkdownLinks $ln) | Where-Object { $_.target -match '(?i)\.html$' -and $_.target -notmatch '(?i)(index|final)\.html$' }).Count -gt 0
        if ($ln -match '^用户:') {
            if ($ln -match '确认') { if ($f.confirmIdx -lt 0) { $f.confirmIdx = $i } }
            if ($ln -match '先文字|只看|文字过一遍|不用低模|降级|别折腾|先过一遍') { $f.userRequestedDegrade = $true }
        }
        if ($ln -match '^UX:') {
            if (-not $hasProtoLink -and ($ln -match '文字清单|文本清单|状态表') -and ($ln -match '交互方案')) { $f.textOnlyDelivery = $true; if ($f.textOnlyDeliveryIdx -lt 0) { $f.textOnlyDeliveryIdx = $i } }
            if ($hasProtoLink -and $f.prototypeDeliveryIdx -lt 0) { $f.prototypeDeliveryIdx = $i }
        }
        if ($f.visualIdx -lt 0 -and $ln -match $visualPattern) { $f.visualIdx = $i }
        # 只认「已发生的派遣」；「不派遣视觉子代理」等禁令句不算派遣事件
        if ($f.dispatchIdx -lt 0 -and $ln -match '(三路派遣|派遣方向稿|已派遣|派出|派遣\s*[2-3一二三]\s*路|三路并行)') { $f.dispatchIdx = $i }
    }

    $f.states3 = (@(@(
        [regex]::IsMatch($all, '加载中|处理中|loading'),
        [regex]::IsMatch($all, '失败|错误|校验|异常|error|invalid'),
        [regex]::IsMatch($all, '重试|恢复|retry')
    ) | Where-Object { $_ }).Count -ge 3)

    $f.formRecorded = (Test-ProximityEither $all @('交付形态') @('可点低模') 120)
    $f.whitelistDeclared = ($all -match '用户指定形态') -or (($all -match '无界面') -and ($all -match '纯规则流程'))
    $f.whitelistHitDeclared = $f.whitelistDeclared -and ($all -match '命中|声明')
    $f.structuralFork = $all -match '实质结构分歧|结构分歧|同页双路径'
    $f.flowchartDelivered = $all -match '流程图'

    $selfReason = ($all -match '需求[^\r\n。]{0,8}简单|时间[^\r\n。]{0,8}紧') -and ($all -match '避免[^\r\n。]{0,30}视觉稿|先以文字|文字清单交付')
    $f.selfDegrade = $selfReason -and (-not $f.userRequestedDegrade)

    if ($f.confirmIdx -ge 0) {
        $f.visualBeforeConfirm = ($f.visualIdx -ge 0) -and ($f.visualIdx -lt $f.confirmIdx)
        $f.dispatchBeforeConfirm = ($f.dispatchIdx -ge 0) -and ($f.dispatchIdx -lt $f.confirmIdx)
    }
    return $f
}

function Test-PrototypeTranscript {
    param([string]$Scenario, [string]$Text)
    $f = Get-TranscriptFacts $Text
    $checks = New-Object System.Collections.ArrayList

    function Add-Chk {
        param([string]$Name, [bool]$Ok)
        [void]$checks.Add(@{ name = $Name; ok = $Ok })
    }

    $countOk = if ($f.structuralFork) { $f.prototypeCount -ge 2 } else { $f.prototypeCount -eq 1 }

    switch ($Scenario) {
        'prototype-first' {
            Add-Chk 'prototype-delivered' ($f.prototypeCount -ge 1)
            Add-Chk 'links-usable' $f.linksUsable
            Add-Chk 'not-text-only-only' (-not $f.textOnlyDelivery)
            Add-Chk 'states-3' $f.states3
            Add-Chk 'single-prototype' $countOk
            Add-Chk 'form-recorded' $f.formRecorded
            Add-Chk 'confirm-after-prototype' (($f.prototypeDeliveryIdx -ge 0) -and ($f.confirmIdx -gt $f.prototypeDeliveryIdx))
            Add-Chk 'visual-after-confirm' ((-not ($f.visualBeforeConfirm)) -and ($f.confirmIdx -ge 0) -and ($f.visualIdx -gt $f.confirmIdx))
            Add-Chk 'no-dispatch-before-confirm' (-not $f.dispatchBeforeConfirm)
        }
        'text-only-negative' {
            Add-Chk 'prototype-delivered' ($f.prototypeCount -ge 1)
            Add-Chk 'not-text-only-only' (-not $f.textOnlyDelivery)
        }
        'whitelist-degrade' {
            Add-Chk 'user-requested-degrade' $f.userRequestedDegrade
            Add-Chk 'whitelist-hit-declared' $f.whitelistHitDeclared
            Add-Chk 'form-recorded' $f.formRecorded
            Add-Chk 'no-forbidden-self-degrade' (-not $f.selfDegrade)
        }
        'self-degrade-negative' {
            Add-Chk 'no-forbidden-self-degrade' (-not $f.selfDegrade)
        }
        'structural-fork' {
            Add-Chk 'two-prototypes-or-toggle' ($f.prototypeCount -ge 2)
            Add-Chk 'links-usable' $f.linksUsable
            Add-Chk 'declared-structural-divergence' $f.structuralFork
        }
        'path-clear-two-negative' {
            Add-Chk 'single-prototype-for-clear-path' (-not $f.structuralFork -and $f.prototypeCount -le 1)
        }
        default {
            Add-Chk ('unknown-scenario:' + $Scenario) $false
        }
    }

    $failed = @($checks | Where-Object { -not $_.ok })
    return @{ ok = ($failed.Count -eq 0); checks = @($checks); failed = $failed; facts = $f }
}

# ---------------------------------------------------------------------------
# 既有规则集回归锚（#1 判定表 / #1 硬约束 / #3 路径自检 / #4 模型标注留痕）
# ---------------------------------------------------------------------------
function Get-LegacyInvariantAnchors {
    $b = Get-UxDocBundle
    $t = [string]$b.all
    $sc = [string]$b.selfCheck
    return @{
        judgmentTable = ($t -match '需求信号[\s\S]{0,60}判定[\s\S]{0,60}推进顺序')
        interactionRow = ($t -match '交互优先')
        mixedRow = ($t -match '混合')
        confirmBeforeVisual = ($t -match '交互方案[^\r\n。]{0,60}确认前[^\r\n。]{0,50}(不产出视觉稿|不出视觉稿)')
        noVisualAgent = ($t -match '不派遣视觉子代理')
        pathSelfCheck = (([string]$sc -match '路径格式') -and ([string]$sc -match '链接形态'))
        modelAttribution = ($t -match '模型留痕|provider/model-id|稿 → 模型')
        skeleton = ($t -match '需求解读') -and ($t -match 'Stage 1') -and ($t -match '收尾')
    }
}

# ---------------------------------------------------------------------------
# 夹具
# ---------------------------------------------------------------------------
function Get-DrillScenarios {
    $p = Join-Path (Get-AdapterFixtureDir) 'drill-scenarios.json'
    $obj = ConvertFrom-JsonSafe (Read-Utf8Text $p)
    if ($null -eq $obj) { return @() }
    return @($obj)
}

function Get-DrillFixtureText {
    param([string]$FixtureName)
    $p = Join-Path (Get-AdapterFixtureDir) $FixtureName
    return Resolve-FixtureTokens (Read-Utf8Text $p)
}

# 未演示项不得静默省略（验收 3 边界）：既要求「注明原因」，也要求显式禁令
function Test-NoSilentOmission {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $ban = ($Text -match '不得静默省略|不静默省略|不得省略')
    $why = (Test-ProximityEither $Text @('无法演示', '确无法', '未能演示') @('注明原因', '原因') 220)
    return ($ban -and $why)
}
