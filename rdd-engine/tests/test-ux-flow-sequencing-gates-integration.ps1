# test-ux-flow-sequencing-gates-integration.ps1 — UX 流程优化六项交付的端到端集成/联调探针
# （archive 2026-12-11-ux-flow-sequencing-gates，goal-tree 节点 n38「[集成/联调]」DEV 段）
#
# 为什么需要它：子验收各自跑通 ≠ 串起来能跑。本探针不做「逐套件复跑」，而是把 #1–#7 的交付
# 拼成**一条真实链路**，让同一套产物被各模块的真实实现依次消费，并交叉核对产物之间的一致性：
#
#   混合场景（交互 + 整页改版）：UX 解读判定 → 可点低模（#6）→ 用户确认 → 布局方案 →
#   用户排版决策入账（#2）→ 定稿产物 + 定稿索引（#2 L4 时序）→ 方向对比同模型视觉批次
#   （#5 + #4 逐稿模型标注）→ 对比页渲染 → 交付消息路径（#3）→ 引擎脚本 BOM 守卫（#7）
#
# 真实消费面（全部调真实实现 / 门 / 模板 / 守卫，不重写判定语义）：
#   1) ux-deliverable-gate G6（rdd-engine/scripts/delivery-bridge.ps1）——AST 传递闭包调真实
#      门函数。闭包提取复用 QA 适配层 .rdd/tests/ux-layout-decision-gate/layout-gate-adapter.ps1
#      的 Get-GateClosure / New-GateClosureScript：测试与实现之间仍只有一个形态耦合点。
#   2) 交付消息路径（D6 完整绝对路径 + 正斜杠 / D10 Markdown 链接形态）——复用
#      .rdd/tests/ux-path-output/path-adapter.ps1 的 Test-DeliveryMessage。
#   3) 可点低模四项能力门槛 + 归一化会话记录顺序——复用
#      .rdd/tests/ux-interaction-prototype-default/prototype-adapter.ps1 的 Test-PrototypeHtml /
#      Test-PrototypeTranscript（'prototype-first' 场景）。
#   4) 对比页模板 rdd-ux/templates/mockup-gallery.html——用已建立的渲染探针
#      .rdd/tests/ux-dispatch-comparison-policy/gallery-comparison-probe.mjs 真实执行模板渲染脚本。
#   5) 引擎脚本 BOM 守卫 rdd-engine/tests/test-engine-script-bom-guard.ps1——默认扫描根绿 +
#      「抹掉含非 ASCII 的 .ps1 的 BOM 的字节等价副本」必红（负样本只在 %TEMP% 副本上做）。
#
# 诚实边界：本探针输出的是**机械集成证据**（合成场景夹具 + 真实门/模板/守卫）。真实 UX 会话的
# 行为面（用户实际点低模、UX 实际产出）属演练面，不在本探针内冒充。
#
# 用法（单条命令，零网络、零外部依赖；退出码 0 = 全绿，1 = 有失败）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File rdd-engine\tests\test-ux-flow-sequencing-gates-integration.ps1
#   -EvidenceDir <目录>  把场景夹具与运行摘要落到指定目录（作为归档集成证据；缺省只写 %TEMP%）
#   -KeepTemp            保留 %TEMP% 夹具（排查用；缺省运行结束清理）
#
# 退出码：0 全绿 / 1 有失败 / 2 环境缺失（适配层、模板、探针或门脚本不可用）。

[CmdletBinding()]
param(
    [string]$EvidenceDir = '',
    [switch]$KeepTemp
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$script:RepoRoot = (Get-Item (Join-Path $PSScriptRoot '..\..')).FullName
$script:GalleryTemplatePath = Join-Path $script:RepoRoot 'rdd-ux\templates\mockup-gallery.html'
$script:PrototypeTemplatePath = Join-Path $script:RepoRoot 'rdd-ux\templates\interaction-prototype.html'
$script:GateScriptPath = Join-Path $script:RepoRoot 'rdd-engine\scripts\delivery-bridge.ps1'
$script:BomGuardPath = Join-Path $script:RepoRoot 'rdd-engine\tests\test-engine-script-bom-guard.ps1'
$script:GalleryProbePath = Join-Path $script:RepoRoot '.rdd\tests\ux-dispatch-comparison-policy\gallery-comparison-probe.mjs'
$script:ModelBaseline = 'deepseek-official/deepseek-v4-pro'
$script:PassCount = 0
$script:FailCount = 0
$script:Results = New-Object System.Collections.ArrayList

# ---------------------------------------------------------------------------
# 0. 适配层加载（唯一形态耦合点；顺序 = 门 → 路径 → 低模，后者的同名工具函数覆盖前者）
# ---------------------------------------------------------------------------
$script:AdapterSpecs = [ordered]@{
    gate      = Join-Path $script:RepoRoot '.rdd\tests\ux-layout-decision-gate\layout-gate-adapter.ps1'
    path      = Join-Path $script:RepoRoot '.rdd\tests\ux-path-output\path-adapter.ps1'
    prototype = Join-Path $script:RepoRoot '.rdd\tests\ux-interaction-prototype-default\prototype-adapter.ps1'
}
foreach ($adapterName in $script:AdapterSpecs.Keys) {
    $adapterPath = $script:AdapterSpecs[$adapterName]
    if (-not (Test-Path -LiteralPath $adapterPath -PathType Leaf)) {
        Write-Output ('ENV-MISSING  集成探针依赖的模块适配层缺失（' + $adapterName + '）：' + $adapterPath)
        exit 2
    }
    . $adapterPath
}

# ---------------------------------------------------------------------------
# 通用工具
# ---------------------------------------------------------------------------
function Write-E2eText {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-E2eText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-E2eJson {
    param([string]$Path, $Object)
    Write-E2eText $Path (ConvertTo-Json -InputObject $Object -Depth 12)
}

function ConvertTo-E2ePosixPath {
    param([string]$Path)
    return ($Path -replace '\\', '/')
}

function Get-E2ePath {
    param($Fixture, [string]$Rel)
    return (Join-Path $Fixture.archive ($Rel -replace '/', '\'))
}

function Get-E2ePosix {
    param($Fixture, [string]$Rel)
    return (ConvertTo-E2ePosixPath (Get-E2ePath $Fixture $Rel))
}

function Add-E2eResult {
    param([string]$Id, [string]$Title, [bool]$IsOk, [string]$Detail = '')
    $status = $(if ($IsOk) { 'PASS' } else { 'FAIL' })
    if ($IsOk) { $script:PassCount++ } else { $script:FailCount++ }
    [void]$script:Results.Add([ordered]@{ id = $Id; title = $Title; ok = $IsOk; detail = $Detail })
    if ($IsOk) {
        Write-Output ('PASS  ' + $Id + ' ' + $Title)
    }
    else {
        Write-Output ('FAIL  ' + $Id + ' ' + $Title + $(if ($Detail) { '   [' + $Detail + ']' } else { '' }))
    }
}

function Test-E2eMatch {
    param([string]$Text, [string]$Pattern)
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    return [bool]([regex]::IsMatch($Text, $Pattern))
}

# ---------------------------------------------------------------------------
# 1. 场景夹具（合成场景：设置页整页改版 = 混合需求）
# ---------------------------------------------------------------------------
function New-E2eFixture {
    param([string]$Root)
    $archive = Join-Path $Root 'archive'
    foreach ($rel in @('design', 'design/mockups', 'design/prototypes', 'report')) {
        $dir = Join-Path $archive $rel
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    }
    $now = (Get-Date).ToUniversalTime()
    $fixture = @{
        root           = $Root
        archive        = $archive
        triggerAt      = $now.AddMinutes(-30).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        decisionAt     = $now.AddMinutes(-10).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        attachmentRel  = 'design/settings-revamp-ux.md'
        prototypeRel   = 'design/prototypes/settings-flow.html'
        manifestRel    = 'design/mockups/manifest.json'
        galleryRel     = 'design/mockups/index.html'
        finalIndexRel  = 'design/mockups/final-index.json'
        finalRel       = 'design/mockups/final.html'
        transcriptRel  = 'report/transcript.md'
        deliveryRel    = 'report/delivery-message.md'
        modelBaseline  = $script:ModelBaseline
    }
    $fixture.model = [ordered]@{
        provider = 'deepseek-official'
        model    = 'deepseek-v4-pro'
        name     = 'DeepSeek V4 Pro'
        source   = 'dispatch'
    }
    Write-E2eAttachment $fixture
    Write-E2eLedger $fixture
    Write-E2eMockups $fixture
    Write-E2ePrototype $fixture
    Write-E2eTranscript $fixture
    Write-E2eDeliveryMessage $fixture
    return $fixture
}

function Write-E2eAttachment {
    param($Fixture)
    $lines = @(
        '# 设计附件 — 设置页整页改版（结构级 · 混合场景）'
        ''
        '## 触发判定（排版决策门）'
        ''
        '- 触发判定：结构级（整页改版 / 页面骨架或区块划分变化）'
        '- 依据：交互流程（设置项改两步保存）与页面骨架、区块划分同时变化，判定为混合需求；随需求解读经用户同意并当轮入账（D1）'
        ''
        '## 需求覆盖映射'
        ''
        '| 需求 | 对应产物 |'
        '|------|----------|'
        '| R1 交互优先：两步保存 + 失败恢复 | design/prototypes/settings-flow.html（可点低模） |'
        '| R2 排版决策门 | decisions.jsonl D1 / D2 + design/mockups/final-index.json |'
        '| R3 方向对比同模型 | design/mockups/manifest.json 的 comparison + 对比页顶部横幅 |'
        ''
        '## 1. 定稿产物索引与基底声明'
        ''
        '- 定稿 mockup：design/mockups/final.html'
        '- 对比页：design/mockups/index.html'
        '- 基底声明：全新结构级改版无旧页面基底，对比页仅以中性占位框示意，不做真实截图'
        ''
        '## 7. 设计决策记录'
        ''
        '| 决策 | 选项 | 选择 | 理由 |'
        '|------|------|------|------|'
        '| 排版方案（结构级） | A 双列卡片 / B 单列分步 | B | 用户选定 B（D2 留痕） |'
        ''
        '## 自检报告'
        ''
        '| 维度 | 状态 | 备注 |'
        '|------|------|------|'
        '| 交付物路径格式与链接形态 | ✅ | 交付消息内逐条为完整绝对路径 + 正斜杠、均在盘 |'
        '| 交互方案交付形态 | ✅ | 可点低模（路径明确，默认单份） |'
    )
    Write-E2eText (Get-E2ePath $Fixture $Fixture.attachmentRel) (($lines -join "`r`n") + "`r`n")
}

function Write-E2eLedger {
    param($Fixture)
    $trigger = [ordered]@{
        at          = $Fixture.triggerAt
        run_id      = $null
        kind        = 'layout_trigger'
        role        = 'UX'
        ref_entry   = ''
        entry_id    = 'D1'
        decider     = 'user'
        requirement = 'settings-revamp'
        scope       = 'structural'
        decision    = '结构级：整页改版 / 页面骨架或区块划分变化'
        checkpoint  = '排版决策门触发判定'
        options     = @('结构级', '组件级')
        reason      = '混合场景：交互流程与页面骨架同时变化'
        background  = '集成/联调场景夹具（合成场景，非真实用户会话）'
    }
    $decision = [ordered]@{
        at          = $Fixture.decisionAt
        run_id      = $null
        kind        = 'layout_decision'
        role        = 'UX'
        ref_entry   = ''
        entry_id    = 'D2'
        decider     = 'user'
        requirement = 'settings-revamp'
        scope       = 'structural'
        decision    = 'B（单列分步）'
        checkpoint  = '排版决策（设置页整页改版）'
        options     = @('A 双列卡片', 'B 单列分步')
        reason      = '用户在布局方案对比后选择 B'
        background  = '集成/联调场景夹具（合成场景，非真实用户会话）'
    }
    $text = ((ConvertTo-Json -InputObject $trigger -Depth 8 -Compress) + "`r`n" +
        (ConvertTo-Json -InputObject $decision -Depth 8 -Compress) + "`r`n")
    Write-E2eText (Join-Path $Fixture.archive 'decisions.jsonl') $text
}

function Write-E2eVariants {
    param($Fixture)
    $names = [ordered]@{ a = 'A · 信息优先'; b = 'B · 单列分步'; c = 'C · 体验优先' }
    $variants = @()
    foreach ($id in @('a', 'b', 'c')) {
        $rel = 'design/mockups/direction-' + $id + '-settings.html'
        $html = '<!doctype html><html><head><meta charset="utf-8"><title>' + $names[$id] + '</title></head>' +
            '<body><h1>' + $names[$id] + '</h1><p>设置页整页改版方向稿（合成场景夹具）。</p></body></html>'
        Write-E2eText (Get-E2ePath $Fixture $rel) $html
        $variants += [ordered]@{
            id    = $id
            name  = $names[$id]
            desc  = '设置页整页改版方向 ' + $id + '（合成场景夹具，用于集成/联调核对同模型批次与逐稿模型标注）'
            type  = 'html'
            src   = 'direction-' + $id + '-settings.html'
            focus = 'settings-' + $id
            model = $Fixture.model
        }
    }
    return $variants
}

function Write-E2eMockups {
    param($Fixture)
    $variants = @(Write-E2eVariants $Fixture)
    $manifest = [ordered]@{
        title      = '设置页整页改版 · 方向对比'
        hint       = '选择最满意的方案后在会话中告知 UX（如「选 B」）。本批为方向对比（同模型多方向），只变设计方向。'
        variants   = $variants
        comparison = [ordered]@{
            type     = 'direction'
            baseline = $Fixture.modelBaseline
            note     = '同批 3 份方向稿由同一模型产出；单路派遣失败按同模型重试，不静默混用'
        }
    }
    Write-E2eJson (Get-E2ePath $Fixture $Fixture.manifestRel) $manifest
    Write-E2eText (Get-E2ePath $Fixture $Fixture.finalRel) ('<!doctype html><html><head><meta charset="utf-8"><title>设置页整页改版 定稿</title></head>' +
        '<body><h1>设置页整页改版 · B 单列分步（定稿）</h1><p>定稿产物在用户排版决策 D2 之后落盘。</p></body></html>')
    $finalIndex = [ordered]@{
        archive = 'e2e-settings-revamp'
        note    = '定稿稿索引（集成/联调合成场景夹具）'
        mockups = @([ordered]@{
                file        = $Fixture.finalRel
                requirement = '#1 设置页整页改版'
                title       = '设置页整页改版 定稿（= B · 单列分步）'
                spec        = $Fixture.attachmentRel
                status      = '定稿（D2 决策留痕）'
                notes       = @('方向对比同模型批次', '可点低模不进入定稿索引、不进对比页')
                model       = $Fixture.model
            })
    }
    Write-E2eJson (Get-E2ePath $Fixture $Fixture.finalIndexRel) $finalIndex
    $template = Read-E2eText $script:GalleryTemplatePath
    $marker = '<script id="rdd-manifest" type="application/json"></script>'
    if (-not $template.Contains($marker)) {
        throw '对比页模板缺少内嵌 manifest 占位（rdd-manifest script）——模板契约漂移'
    }
    $manifestJson = ConvertTo-Json -InputObject $manifest -Depth 12
    $gallery = $template.Replace($marker, ('<script id="rdd-manifest" type="application/json">' + $manifestJson + '</script>'))
    Write-E2eText (Get-E2ePath $Fixture $Fixture.galleryRel) $gallery
}

function Write-E2ePrototype {
    param($Fixture)
    $template = Read-E2eText $script:PrototypeTemplatePath
    if ([string]::IsNullOrWhiteSpace($template)) { throw '低模模板缺失或为空：rdd-ux/templates/interaction-prototype.html' }
    $html = $template.Replace('<title>交互方案低模 · 去风格化模板</title>', '<title>设置页整页改版 · 交互方案低模（去风格化）</title>')
    $html = [regex]::Replace($html, '(?m)^\s*<p class="hint">[^\r\n]*</p>\s*$',
        '<p class="hint">本低模演示设置页改版（两步保存）的交互路径；加载中 / 校验失败 / 操作失败 / 失败恢复 / 成功五类关键状态可一键到达，每态有反馈与返回路径。</p>')
    $html = $html.Replace('<h2>默认态 · 核心任务入口</h2>', '<h2>默认态 · 修改设置（步骤 1/2）</h2>')
    $html = $html.Replace('<strong>步骤名（替换为本次需求第一步）</strong>', '<strong>步骤 1/2：修改设置项</strong>')
    $html = $html.Replace('提交失败（示例）', '提交失败（服务超时）')
    Write-E2eText (Get-E2ePath $Fixture $Fixture.prototypeRel) $html
}

function Write-E2eTranscript {
    param($Fixture)
    $proto = Get-E2ePosix $Fixture $Fixture.prototypeRel
    $gallery = Get-E2ePosix $Fixture $Fixture.galleryRel
    $final = Get-E2ePosix $Fixture $Fixture.finalRel
    $finalIndex = Get-E2ePosix $Fixture $Fixture.finalIndexRel
    $a = Get-E2ePosix $Fixture 'design/mockups/direction-a-settings.html'
    $b = Get-E2ePosix $Fixture 'design/mockups/direction-b-settings.html'
    $c = Get-E2ePosix $Fixture 'design/mockups/direction-c-settings.html'
    $lines = @(
        'UX: 主导面判定：**混合** —— 依据：既改用户完成任务的方式（设置项改两步保存 + 失败恢复），又改页面骨架与区块划分（设置页整页改版）；推进顺序：交互 → 布局 → 视觉，逐段确认；用户可随时推翻。',
        '用户: 同意按「交互 → 布局 → 视觉」推进。',
        ('UX: 交互方案已交付：交付形态 = 可点低模（路径明确，默认单份）；可点链接：[设置页改版低模](' + $proto + ')。状态集合：默认 / 加载中 / 校验失败 / 操作失败 / 失败恢复中 / 成功，每态有反馈与返回路径。交互方案经用户确认前，不产出视觉稿、不派遣视觉子代理。'),
        '用户: 已在浏览器点通主流程并触发加载、校验失败与失败恢复，确认交互方案。',
        'UX: 排版决策门触发判定：结构级（整页改版 / 页面骨架或区块划分变化），已当轮入账 D1；布局方案 A（双列卡片）/ B（单列分步）已交付。',
        '用户: 选 B（单列分步）。',
        'UX: 用户排版决策已入账 D2；随后才生成 final.html、final-index.json 与设计附件（定稿产物晚于决策落盘）。',
        ('UX: 本批方向对比（同模型多方向，受控基准 ' + $Fixture.modelBaseline + '）三稿已派遣；对比页：' + $gallery +
            '；单稿：[A](' + $a + ') [B](' + $b + ') [C](' + $c + ')；稿 → 模型对照：A / B / C → ' + $Fixture.modelBaseline + '。'),
        ('UX: 定稿：[设置页 B 单列分步](' + $final + ')；定稿索引：[final-index.json](' + $finalIndex + ')。')
    )
    Write-E2eText (Get-E2ePath $Fixture $Fixture.transcriptRel) (($lines -join "`r`n") + "`r`n")
}

function Write-E2eDeliveryMessage {
    param($Fixture)
    $lines = @(
        '# 交付消息 — 设置页整页改版（混合场景）'
        ''
        '本任务按「交互方案（可点低模）→ 布局方案 → 用户排版决策 → 视觉」逐段确认后交付。'
        '本批 **方向对比（同模型多方向）**，受控基准 ' + $Fixture.modelBaseline + '；三稿模型一致，单路失败按同模型重试、未静默混用。'
        ''
        '## 可点产物'
        ''
        '- 交互方案（可点低模）：[设置页改版低模](' + (Get-E2ePosix $Fixture $Fixture.prototypeRel) + ')'
        '- 对比页：[方向对比页](' + (Get-E2ePosix $Fixture $Fixture.galleryRel) + ')'
        '- 单稿 A：[A · 信息优先](' + (Get-E2ePosix $Fixture 'design/mockups/direction-a-settings.html') + ')'
        '- 单稿 B：[B · 单列分步](' + (Get-E2ePosix $Fixture 'design/mockups/direction-b-settings.html') + ')'
        '- 单稿 C：[C · 体验优先](' + (Get-E2ePosix $Fixture 'design/mockups/direction-c-settings.html') + ')'
        '- 定稿：[B · 单列分步 定稿](' + (Get-E2ePosix $Fixture $Fixture.finalRel) + ')'
        '- 定稿索引：[final-index.json](' + (Get-E2ePosix $Fixture $Fixture.finalIndexRel) + ')'
        '- 设计附件：[settings-revamp-ux.md](' + (Get-E2ePosix $Fixture $Fixture.attachmentRel) + ')'
        ''
        '## 稿 → 模型对照'
        ''
        '| 稿 | 模型 |'
        '|----|------|'
        '| A · 信息优先 | ' + $Fixture.modelBaseline + ' |'
        '| B · 单列分步 | ' + $Fixture.modelBaseline + ' |'
        '| C · 体验优先 | ' + $Fixture.modelBaseline + ' |'
        ''
        '## 自检'
        ''
        '| 检查项 | 结果 |'
        '|--------|------|'
        '| 交付物路径格式与链接形态 | ✅ 检查通过 8/8：完整绝对路径 + 正斜杠、无前导反斜杠或转义前缀、均在盘、可直接点开 |'
        '| 对比口径 | ✅ 三处一致（manifest 的 comparison / 对比页顶部横幅 / 本消息声明） |'
    )
    Write-E2eText (Get-E2ePath $Fixture $Fixture.deliveryRel) (($lines -join "`r`n") + "`r`n")
}

# ---------------------------------------------------------------------------
# 2. 真实门调用（G6 排版决策门；AST 传递闭包）
# ---------------------------------------------------------------------------
function Invoke-E2eGate {
    param([string]$Archive, [string]$AttachmentRel)
    $tail = @'
function Get-UxGateBridgeContext { param($GatePayload) return $script:E2eGateContext }
return (Test-RoleUxDeliverableGate -GatePayload @{ scenario = 'bridge'; run_id = 'e2e-integration'; node_id = 'n38' })
'@
    $code = New-GateClosureScript -Tail $tail
    if ($null -eq $code) { throw '门闭包提取失败：delivery-bridge.ps1 语法错误或 Test-RoleUxDeliverableGate 缺失' }
    $script:E2eGateContext = @{
        bridge = @{ archive = $Archive; archive_rel = 'e2e/archive' }
        task   = @{ designDocs = @(@{ path = $AttachmentRel }) }
    }
    $problems = & ([scriptblock]::Create($code))
    return @($problems | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [string]$_ })
}

function New-E2eNoDecisionArchive {
    param($Fixture)
    $copy = Join-Path $Fixture.root 'archive-no-decision'
    Copy-Item -LiteralPath $Fixture.archive -Destination $copy -Recurse -Force
    $ledger = Join-Path $copy 'decisions.jsonl'
    $entries = @([System.IO.File]::ReadAllLines($ledger, [System.Text.Encoding]::UTF8) | Where-Object { $_.Trim() -ne '' })
    $keep = @($entries | Where-Object { $_ -notmatch '"layout_decision"' })
    Write-E2eText $ledger (($keep -join "`r`n") + "`r`n")
    return $copy
}

# ---------------------------------------------------------------------------
# 3. 对比页真实渲染 / 低模门槛 / 路径口径 / BOM 守卫
# ---------------------------------------------------------------------------
function Invoke-E2eGalleryRender {
    param([string]$TemplatePath, [string]$ManifestPath)
    if (-not (Test-Path -LiteralPath $script:GalleryProbePath -PathType Leaf)) {
        throw ('对比页渲染探针缺失：' + $script:GalleryProbePath)
    }
    $raw = (& node $script:GalleryProbePath $TemplatePath $ManifestPath 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { throw ('对比页渲染探针退出码 ' + $LASTEXITCODE + '：' + $raw.Trim()) }
    return ($raw | ConvertFrom-Json)
}

function Invoke-E2eBomGuard {
    param([string]$ScriptsRoot = '')
    $guardArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script:BomGuardPath)
    if ($ScriptsRoot) { $guardArgs += @('-ScriptsRoot', $ScriptsRoot) }
    $output = (& powershell @guardArgs 2>&1 | Out-String)
    return @{ exit = $LASTEXITCODE; output = $output }
}

function Get-E2eFileHash {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Get-E2eBomStripCopy {
    param([string]$ScriptsRoot, [string]$Destination)
    Copy-Item -LiteralPath $ScriptsRoot -Destination $Destination -Recurse -Force
    $target = Join-Path $Destination 'delivery-bridge.ps1'
    $bytes = [System.IO.File]::ReadAllBytes($target)
    if ($bytes.Length -lt 4 -or $bytes[0] -ne 0xEF -or $bytes[1] -ne 0xBB -or $bytes[2] -ne 0xBF) {
        throw ('负样本前置不成立：delivery-bridge.ps1 副本无 UTF-8 BOM（' + $target + '）')
    }
    [System.IO.File]::WriteAllBytes($target, $bytes[3..($bytes.Length - 1)])
    return $target
}
# ---------------------------------------------------------------------------
# 4. 主流程（场景装配 → 真实消费 → 交叉一致性 → 守卫）
# ---------------------------------------------------------------------------
function Get-E2eBrief {
    param($Items, [int]$Max = 240)
    $text = (@($Items) -join ' | ').Trim()
    if ($text.Length -gt $Max) { return ($text.Substring(0, $Max) + ' …') }
    return $text
}

function Initialize-E2eWorkRoot {
    param([string]$EvidenceRoot)
    if ([string]::IsNullOrWhiteSpace($EvidenceRoot)) {
        $root = Join-Path $env:TEMP ('ux-e2e-integration-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        return $root
    }
    $root = Join-Path $EvidenceRoot 'fixture'
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    return $root
}

function Test-E2eFixtureShape {
    param($Fixture)
    $relList = @($Fixture.attachmentRel, $Fixture.prototypeRel, $Fixture.manifestRel, $Fixture.galleryRel,
        $Fixture.finalIndexRel, $Fixture.finalRel, $Fixture.transcriptRel, $Fixture.deliveryRel)
    $missing = @($relList | Where-Object { -not (Test-Path -LiteralPath (Get-E2ePath $Fixture $_) -PathType Leaf) })
    Add-E2eResult 'I01' '场景夹具 8 件全部落盘（附件 / 低模 / manifest / 对比页 / 定稿索引 / 定稿 / 会话记录 / 交付消息）' ($missing.Count -eq 0) ($missing -join ',')
    if ($missing.Count -gt 0) { return }

    $attachText = Read-E2eText (Get-E2ePath $Fixture $Fixture.attachmentRel)
    $ledger = @([System.IO.File]::ReadAllLines((Join-Path $Fixture.archive 'decisions.jsonl'), [System.Text.Encoding]::UTF8) |
        Where-Object { $_.Trim() -ne '' })
    $hasTrigger = (Test-E2eMatch $attachText '- 触发判定：结构级（整页改版 / 页面骨架或区块划分变化）')
    $ledgerUser = ($ledger.Count -eq 2) -and (Test-E2eMatch $ledger[0] '"decider":"user"') -and (Test-E2eMatch $ledger[1] '"decider":"user"') -and
        (Test-E2eMatch $ledger[0] '"kind":"layout_trigger"') -and (Test-E2eMatch $ledger[1] '"kind":"layout_decision"')
    Add-E2eResult 'I02' '触发判定声明为结构级 + 账本双面齐备（D1 layout_trigger / D2 layout_decision，均 decider=user）' ($hasTrigger -and $ledgerUser) ''
}

function Test-E2eGateChain {
    param($Fixture)
    $acceptProblems = @(Invoke-E2eGate -Archive $Fixture.archive -AttachmentRel $Fixture.attachmentRel)
    Add-E2eResult 'I03' '真实 ux-deliverable-gate 放行整条链路产物（G1 附件段 + G2 定稿索引 + G6 排版决策门同一清单 0 问题）' ($acceptProblems.Count -eq 0) (Get-E2eBrief $acceptProblems)

    $rejectArchive = New-E2eNoDecisionArchive $Fixture
    $rejectProblems = @(Invoke-E2eGate -Archive $rejectArchive -AttachmentRel $Fixture.attachmentRel)
    $rejectText = ($rejectProblems -join "`n")
    $l2Hit = Test-E2eMatch $rejectText '缺该需求（settings-revamp）的可识别 layout_decision'
    Add-E2eResult 'I04' '同一链路删去用户排版决策 → 门必拒（L2：layout_decision 缺失），门序不可跳过' (($rejectProblems.Count -ge 1) -and $l2Hit) (Get-E2eBrief $rejectProblems)
}

function Test-E2eGallerySurface {
    param($Fixture)
    $render = Invoke-E2eGalleryRender -TemplatePath $script:GalleryTemplatePath -ManifestPath (Get-E2ePath $Fixture $Fixture.manifestRel)
    $baseline = $Fixture.modelBaseline
    $banner = @($render.elements | Where-Object { [string]$_.id -eq 'comparison-banner' } | Select-Object -First 1)
    $bannerText = $(if (@($banner).Count -gt 0) { [string]$banner[0].text } else { '' })
    $expectedBanner = '方向对比 · 同模型 ' + $baseline
    $badgedCards = @($render.cards | Where-Object { @($_.badges) -contains $baseline })
    $leaks = @($render.cards | Where-Object { $_.hasRuntimeLeak })
    $ok = ([bool]$render.ok) -and ([int]$render.cardCount -eq 3) -and ($badgedCards.Count -eq 3) -and
        ($bannerText -eq $expectedBanner) -and ($leaks.Count -eq 0)
    Add-E2eResult 'I05' '对比页真实渲染：3 卡各带同一模型徽标 + 顶部横幅「方向对比 · 同模型 <baseline>」 + 零运行时泄漏' $ok
    if (-not $ok) {
        Add-E2eResult 'I05-detail' '渲染细节（cardCount / banner / 各卡徽标）' $false ('cardCount=' + $render.cardCount + ' banner=' + $bannerText + ' badges=' + (Get-E2eBrief ($render.cards | ForEach-Object { ($_.id + ':' + (@($_.badges) -join ',')) })))
    }

    $rendered = (@($render.elements | ForEach-Object { [string]$_.text }) -join ' ')
    $manifestText = Read-E2eText (Get-E2ePath $Fixture $Fixture.manifestRel)
    $finalIndexText = Read-E2eText (Get-E2ePath $Fixture $Fixture.finalIndexRel)
    $notInGallery = -not (Test-E2eMatch $rendered 'settings-flow\.html')
    $notInManifest = -not (Test-E2eMatch $manifestText 'settings-flow\.html|prototypes/')
    $notInIndex = -not (Test-E2eMatch $finalIndexText 'settings-flow\.html|prototypes/')
    Add-E2eResult 'I06' '可点低模不进对比页 / manifest / final-index（#6 五项排除：过程产物不混入视觉批次）' ($notInGallery -and $notInManifest -and $notInIndex) ''
}

function Test-E2eModelConsistency {
    param($Fixture)
    $manifest = ConvertFrom-Json (Read-E2eText (Get-E2ePath $Fixture $Fixture.manifestRel))
    $finalIndex = ConvertFrom-Json (Read-E2eText (Get-E2ePath $Fixture $Fixture.finalIndexRel))
    $deliveryText = Read-E2eText (Get-E2ePath $Fixture $Fixture.deliveryRel)
    $baseline = $Fixture.modelBaseline
    $models = @($manifest.variants | ForEach-Object { [string]$_.model.provider + '/' + [string]$_.model.model })
    $unique = @($models | Sort-Object -Unique)
    $sameModel = ($models.Count -eq 3) -and ($unique.Count -eq 1) -and ($unique[0] -eq $baseline)
    $cmpOk = ([string]$manifest.comparison.type -eq 'direction') -and ([string]$manifest.comparison.baseline -eq $baseline)
    $finalModel = [string]$finalIndex.mockups[0].model.provider + '/' + [string]$finalIndex.mockups[0].model.model
    $finalSame = ($finalModel -eq $baseline)
    $noComparisonKey = ($null -eq $finalIndex.PSObject.Properties['comparison'])
    Add-E2eResult 'I07' '方向对比同模型批次：manifest 逐稿 model 完全一致且 = comparison.baseline；final-index 同源同值且不承载 comparison（向后兼容）' ($sameModel -and $cmpOk -and $finalSame -and $noComparisonKey) ('models=' + (Get-E2eBrief $models))

    $rowsOk = @('A · 信息优先', 'B · 单列分步', 'C · 体验优先' | Where-Object { Test-E2eMatch $deliveryText ('\| ' + [regex]::Escape($_) + ' \| ' + [regex]::Escape($baseline) + ' \|') }).Count -eq 3
    $declares = (Test-E2eMatch $deliveryText '方向对比') -and (Test-E2eMatch $deliveryText ([regex]::Escape($baseline)))
    Add-E2eResult 'I08' '交付消息「稿 → 模型」对照三行与 manifest/final-index 留痕同源同值，并声明本批对比类型与受控基准' ($rowsOk -and $declares) ''
}

function Test-E2ePrototypeSurface {
    param($Fixture)
    $protoHtml = Read-E2eText (Get-E2ePath $Fixture $Fixture.prototypeRel)
    $facts = Test-PrototypeHtml $protoHtml
    Add-E2eResult 'I09' '可点低模过四项门槛（零外部网络 / viewport / 无构建依赖 / 状态可切换与三类语义 / 反馈与返回路径）' ([bool]$facts.ok) ('states=' + (@($facts.stateValues) -join ',') + ' interactive=' + $facts.interactiveCount)

    $transcript = Read-E2eText (Get-E2ePath $Fixture $Fixture.transcriptRel)
    $tr = Test-PrototypeTranscript -Scenario 'prototype-first' -Text $transcript
    Add-E2eResult 'I10' '会话链路顺序：低模交付 → 用户确认交互方案 → 之后才出视觉稿/派遣（确认前零视觉产物、零派遣）' ([bool]$tr.ok) ('failed=' + (Get-E2eBrief (@($tr.failed | ForEach-Object { $_.name }))))

    $judged = (Test-E2eMatch $transcript '主导面判定：\*\*混合\*\*') -and (Test-E2eMatch $transcript '依据：')
    Add-E2eResult 'I11' '解读段明示「混合」判定与依据、推进顺序与可推翻声明（#1 判定透明）' $judged ''

    $decisionAt = [datetimeoffset]::Parse($Fixture.decisionAt, [System.Globalization.CultureInfo]::InvariantCulture)
    $finalItem = Get-Item -LiteralPath (Get-E2ePath $Fixture $Fixture.finalRel)
    $indexItem = Get-Item -LiteralPath (Get-E2ePath $Fixture $Fixture.finalIndexRel)
    $ordered = ($finalItem.LastWriteTimeUtc -gt $decisionAt.UtcDateTime) -and ($indexItem.LastWriteTimeUtc -gt $decisionAt.UtcDateTime)
    Add-E2eResult 'I12' '门序时序：定稿产物（final.html / final-index.json）落盘晚于用户排版决策 D2（不可先定稿后补决策）' $ordered ''
}

function Test-E2eDeliveryPaths {
    param($Fixture)
    $deliveryText = Read-E2eText (Get-E2ePath $Fixture $Fixture.deliveryRel)
    $pathFacts = Test-DeliveryMessage -Text $deliveryText -Root $script:RepoRoot -HostMode 'markdown'
    $bad = @($pathFacts.bad | ForEach-Object { [string]$_.target + '(' + (@($_.reasons) -join ',') + ')' })
    $ok = ([bool]$pathFacts.allCompliant) -and ([bool]$pathFacts.allUsable) -and ([int]$pathFacts.count -eq 8) -and ([bool]$pathFacts.hasComparisonPage)
    Add-E2eResult 'I13' '交付消息 8 条产物路径逐条合规（完整绝对路径 + 正斜杠、Markdown 链接形态、均在盘、可直接点开）' $ok (Get-E2eBrief $bad)
    $selfCheck = Test-SelfCheckRecord $deliveryText
    Add-E2eResult 'I14' '交付自带「路径格式与链接形态」自检记录（可复核，N/N 结论）' $selfCheck ''
}

function Test-E2eSignalSeam {
    $signals = @('新增页面', '整页改版', '页面骨架', '区块划分', '跨区块重排')
    $gateText = Read-E2eText $script:GateScriptPath
    $uxText = (Read-E2eText (Join-Path $script:RepoRoot 'rdd-ux\SKILL.md')) +
        (Read-E2eText (Join-Path $script:RepoRoot 'rdd-ux\references\execution-strategy.md')) +
        (Read-E2eText (Join-Path $script:RepoRoot 'rdd-ux\references\spec-template.md'))
    $gateSignals = @($signals | Where-Object { $gateText -match [regex]::Escape($_) })
    $uxSignals = @($signals | Where-Object { $uxText -match [regex]::Escape($_) })
    Add-E2eResult 'I15' '排版决策门触发范围与 #1「布局优先」信号集单一口径（门侧 5/5、UX 侧 5/5，无收窄或另立分类）' (($gateSignals.Count -eq 5) -and ($uxSignals.Count -eq 5)) ('gate=' + $gateSignals.Count + ' ux=' + $uxSignals.Count)
}

function Test-E2eBomGuard {
    param($Fixture)
    $guard = Invoke-E2eBomGuard
    Add-E2eResult 'I16' 'BOM 守卫在最终工作树绿（默认递归扫描 rdd-engine/scripts，含本次改动的 delivery-bridge.ps1，0 违规）' (($guard.exit -eq 0) -and (Test-E2eMatch $guard.output '0 违规')) (Get-E2eBrief @($guard.output))

    $gateBefore = Get-E2eFileHash $script:GateScriptPath
    $copyRoot = Join-Path $Fixture.root 'scripts-copy'
    if (Test-Path -LiteralPath $copyRoot) { Remove-Item -LiteralPath $copyRoot -Recurse -Force }
    $null = Get-E2eBomStripCopy -ScriptsRoot (Join-Path $script:RepoRoot 'rdd-engine\scripts') -Destination $copyRoot
    $neg = Invoke-E2eBomGuard -ScriptsRoot $copyRoot
    $gateAfter = Get-E2eFileHash $script:GateScriptPath
    $gateBytes = [System.IO.File]::ReadAllBytes($script:GateScriptPath)
    $bomIntact = ($gateBytes[0] -eq 0xEF) -and ($gateBytes[1] -eq 0xBB) -and ($gateBytes[2] -eq 0xBF)
    $named = Test-E2eMatch $neg.output 'VIOLATION.*delivery-bridge\.ps1'
    $single = Test-E2eMatch $neg.output '1 违规'
    Add-E2eResult 'I17' '抹掉 delivery-bridge.ps1 的 BOM 的字节等价副本 → 守卫必红、只点名该文件；原文件字节零改动' (($neg.exit -ne 0) -and $named -and $single -and $bomIntact -and ($gateBefore -eq $gateAfter)) (Get-E2eBrief @($neg.output))
}

function Test-E2ePresetSync {
    $builder = Join-Path $script:RepoRoot 'scripts\build-dsh-presets.mjs'
    $out = (& node $builder --check 2>&1 | Out-String)
    $code = $LASTEXITCODE
    Add-E2eResult 'I18' '部署一致性：preset 与技能源同步（build-dsh-presets --check = CHECK OK，exit 0）' (($code -eq 0) -and (Test-E2eMatch $out 'CHECK OK')) (Get-E2eBrief @($out))
}

$workRoot = $null
try {
    $workRoot = Initialize-E2eWorkRoot -EvidenceRoot $EvidenceDir
    $fixture = New-E2eFixture -Root $workRoot

    Test-E2eFixtureShape $fixture
    Test-E2eGateChain $fixture
    Test-E2eGallerySurface $fixture
    Test-E2eModelConsistency $fixture
    Test-E2ePrototypeSurface $fixture
    Test-E2eDeliveryPaths $fixture
    Test-E2eSignalSeam
    Test-E2eBomGuard $fixture
    Test-E2ePresetSync
}
catch {
    Add-E2eResult 'X00' ('探针执行异常：' + $_.Exception.Message) $false $_.ScriptStackTrace
}

Write-Output ''
Write-Output ('SUMMARY pass=' + $script:PassCount + ' fail=' + $script:FailCount + ' total=' + ($script:PassCount + $script:FailCount))
if ($script:FailCount -gt 0) {
    Write-Output 'FAILED:'
    foreach ($r in @($script:Results | Where-Object { -not $_.ok })) { Write-Output ('  - ' + $r.id + ' ' + $r.title) }
}

if ($workRoot) {
    if (-not [string]::IsNullOrWhiteSpace($EvidenceDir)) {
        $summary = [ordered]@{
            generated_at = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
            fixture_root = $workRoot
            pass         = $script:PassCount
            fail         = $script:FailCount
            results      = @($script:Results)
        }
        Write-E2eJson (Join-Path $EvidenceDir 'integration-run.json') $summary
    }
    elseif (-not $KeepTemp) {
        Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:FailCount -gt 0) { exit 1 }
exit 0
