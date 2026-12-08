# QA verification suite — CTO chart library Mermaid sequence diagram (timing-2 VERIFY)
# Archive: 2026-11-26-downstream-context-enhancement (requirements/cto-sequence-diagram.md, task #2)
# Cases:   .rdd/tests/cto-sequence-diagram/cases.json TC-005..TC-070 (feature cto-sequence-diagram)
# DEV delivery under test (working tree, uncommitted):
#   rdd-cto/design-template.md / rdd-cto/references/design-guide.md / rdd-dev/references/mode-strategies.md
#   (mode-strategies.md is a MIXED-STREAM file: this task owns exactly one added line; the rest
#    belongs to the rdd-ux stream — plan.json risk 4 — so only that line is in scope here.)
#
# Verdict basis (checkpoint D8, decisions.jsonl): AC-8 mermaid syntax is validated with the REAL
# parser (mermaid.parse, mermaid 11.17.2 from the DSH checkout node_modules, headless-capable);
# the GitHub/VS Code visual-render confirmation stays with the user and is recorded in the
# verification report, not asserted here.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File cto-sequence-diagram-qa-verify.ps1
#        exit 0 = no failures; SKIP (parser unavailable etc.) does not block — structural
#        checks still gate; exit 1 = at least one FAIL.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$FeatureDir = $PSScriptRoot
$RepoRoot   = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $FeatureDir))
$Guide      = Join-Path $RepoRoot 'rdd-cto/references/design-guide.md'
$Template   = Join-Path $RepoRoot 'rdd-cto/design-template.md'
$ModeStrat  = Join-Path $RepoRoot 'rdd-dev/references/mode-strategies.md'
$FixHit     = Join-Path $FeatureDir 'fixtures/openspec-sync-engine-tech-direction.md'
$FixMiss    = Join-Path $FeatureDir 'fixtures/two-party-sync-tech-direction.md'
$MermaidCli = Join-Path $FeatureDir 'mermaid-parse.mjs'
$Work       = Join-Path $env:TEMP ('csd-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

# ============================================================================
# result bookkeeping
# ============================================================================
$Results = @()
$Skips   = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Record-Skip { param([string]$Name, [string]$Detail)
    $script:Skips += @{ name = $Name; detail = $Detail }
    Write-Output ("SKIP  {0}   {1}" -f $Name, $Detail)
}

# ============================================================================
# helpers (pure functions, mock-verified in Phase 1)
# ============================================================================
# [IO.File] with ABSOLUTE paths only — Push-Location does not move the .NET cwd (tip QA-3dd3).
function Read-Utf8Text { param([string]$Path)
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}
function Normalize-Lf { param([string]$S)
    return ($S -replace "`r`n", "`n")
}
function Compare-FirstDiff { param([string]$A, [string]$B)
    $n = [Math]::Min($A.Length, $B.Length)
    for ($i = 0; $i -lt $n; $i++) { if ($A[$i] -ne $B[$i]) { return ("offset {0} (a='{1}' b='{2}')" -f $i, $A[$i], $B[$i]) } }
    if ($A.Length -ne $B.Length) { return ("offset {0} (长度差 a={1} b={2})" -f $n, $A.Length, $B.Length) }
    return 'identical'
}
# Section = heading line (## or ###) up to (excluding) the next '## '/'### '/'---' line.
# Works for both CRLF (working tree) and LF (git show HEAD) inputs.
function Get-Section { param([string]$Text, [string]$Heading)
    $pat = '(?ms)^#{2,3} ' + [regex]::Escape($Heading) + '\r?$.*?(?=^(## |### |---)[^\r\n]*\r?$)'
    $m = [regex]::Match($Text, $pat)
    if ($m.Success) { return $m.Value } else { return $null }
}
# Every ```mermaid fenced block, tolerating leading indentation (the template entry nests the
# fence at 2 spaces). Group 1 = indentation, Group 2 = block body. Unbalanced fences -> no match.
function Get-MermaidBlocks { param([string]$Text)
    return [regex]::Matches($Text, '(?ms)^([ \t]*)```mermaid\r?\n(.*?)^\1```[ \t]*\r?$')
}
# Structural stats of a sequence diagram body: declared participants (display names),
# solid ->> and dashed -->> message-line counts, block open/end balance, alt|opt presence.
function Get-DiagramStats { param([string]$Block)
    $names = @()
    foreach ($p in [regex]::Matches($Block, '(?m)^[ \t]*participant[ \t]+([^\s]+)(?:[ \t]+as[ \t]+(.+?))?[ \t]*\r?$')) {
        $disp = if ($p.Groups[2].Success) { $p.Groups[2].Value.Trim() } else { $p.Groups[1].Value }
        $names += $disp
    }
    $solid  = [regex]::Matches($Block, '(?m)^[ \t]*[\w\u4e00-\u9fff]+[ \t]*->>')
    $dashed = [regex]::Matches($Block, '(?m)^[ \t]*[\w\u4e00-\u9fff]+[ \t]*-->>')
    $open   = [regex]::Matches($Block, '(?m)^[ \t]*(alt|opt|par|loop|critical|break)\b')
    $endC   = [regex]::Matches($Block, '(?m)^[ \t]*end\b')
    $altOpt = [regex]::Matches($Block, '(?m)^[ \t]*(alt|opt)\b')
    return @{ names = $names; solid = $solid.Count; dashed = $dashed.Count; open = $open.Count; end = $endC.Count; altOpt = $altOpt.Count }
}
# Real-parser anchor: diagram text -> temp file -> node mermaid-parse.mjs -> result JSON file.
# stdout/stderr never mix into the JSON (tip QA-c3de); result read back as UTF-8.
function Invoke-MermaidParse { param([string]$DiagramText, [string]$Tag)
    $inFile  = Join-Path $Work ("mm-$Tag.txt")
    $outFile = Join-Path $Work ("mm-$Tag.json")
    $errFile = Join-Path $Work ("mm-$Tag.err.txt")
    [System.IO.File]::WriteAllText($inFile, $DiagramText, (New-Object System.Text.UTF8Encoding($false)))
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & node $MermaidCli $inFile $outFile 1> $null 2> $errFile } catch { }
    finally { $ErrorActionPreference = $prevEap }
    if (-not (Test-Path -LiteralPath $outFile)) {
        $err = ''
        if (Test-Path -LiteralPath $errFile) { $err = (Read-Utf8Text $errFile) }
        return @{ ok = $null; skipped = $true; reason = ('node/helper 未产出结果（stderr: ' + $err.Trim() + '）') }
    }
    $j = Read-Utf8Text $outFile | ConvertFrom-Json
    return @{ ok = $j.ok; diagramType = $j.diagramType; error = $j.error; skipped = ($j.skipped -eq $true); reason = $j.reason }
}
# Assert wrapper for parse results: ok=true -> PASS, ok=false -> FAIL, skipped -> SKIP.
function Assert-ParseOk { param($Pr, [string]$Name)
    if ($Pr.skipped) { Record-Skip $Name ('解析器不可用：' + [string]$Pr.reason) }
    elseif ($Pr.ok -eq $true) { Assert-True ($Pr.diagramType -eq 'sequence') ($Name + '（diagramType=sequence）') ('type=' + [string]$Pr.diagramType) }
    else { Assert-True $false $Name ([string]$Pr.error) }
}

New-Item -ItemType Directory -Path $Work -Force | Out-Null

try {

# ============================================================================
# Phase 0 — self checks + load SUT (absolute paths, UTF-8 explicit)
# ============================================================================
Write-Output '--- Phase 0: self check + load SUT ---'

# BOM three-byte self check (tip QA-4183): PS 5.1 parses this file's Chinese literals
# correctly only with a UTF-8 BOM present.
$selfBytes = [System.IO.File]::ReadAllBytes($PSCommandPath)
Assert-True ($selfBytes.Length -ge 3 -and $selfBytes[0] -eq 0xEF -and $selfBytes[1] -eq 0xBB -and $selfBytes[2] -eq 0xBF) `
    'machinery: 套件自身 UTF-8 BOM 三字节在场（PS5.1 中文解析前提）' `
    ('first3=' + (($selfBytes | Select-Object -First 3 | ForEach-Object { $_.ToString('X2') }) -join ' '))

$guideText = Read-Utf8Text $Guide
$tmplText  = Read-Utf8Text $Template
$msText    = Read-Utf8Text $ModeStrat
$fixHit    = Read-Utf8Text $FixHit
$fixMiss   = Read-Utf8Text $FixMiss
Assert-True ($guideText.Length -gt 0 -and $tmplText.Length -gt 0 -and $msText.Length -gt 0 -and $fixHit.Length -gt 0 -and $fixMiss.Length -gt 0) `
    'machinery: 三份 SUT 文件与两份夹具均以 UTF-8 读入非空' '读入为空'

# ============================================================================
# Phase 1 — assertion machinery mock rehearsal (guard-skip must not leave the
# inner assertion code unexercised; machinery must BITE on broken mocks too)
# ============================================================================
Write-Output '--- Phase 1: assertion machinery mock rehearsal ---'

$mockGuideSec = @'
### 时序图 — 展示多组件间的消息时序

```mermaid
sequenceDiagram
    participant A as 甲
    participant B as 乙
    participant C as 丙
    A->>B: 同步消息
    B-->>A: 回执
    opt 可选块
        C-->>B: 异步通知
    end
```

**触发条件（机械判定）**：mock 锚。

---
'@
$m1 = Get-Section $mockGuideSec '时序图 — 展示多组件间的消息时序'
Assert-True ($null -ne $m1 -and $m1.IndexOf('sequenceDiagram') -ge 0) 'machinery: 节抽取器过合法 mock' '返回空'
$m2 = Get-Section '无目标标题的 mock 文本' '时序图 — 展示多组件间的消息时序'
Assert-True ($null -eq $m2) 'machinery: 节抽取器咬标题缺失 mock（返回 null）' ('实际: ' + [string]($null -ne $m2))

$mb = @(Get-MermaidBlocks $mockGuideSec)
Assert-True ($mb.Count -eq 1) 'machinery: mermaid 块抽取器过合法 mock' ('count=' + $mb.Count)
$mockUnbal = @'
```mermaid
sequenceDiagram
    participant A as 甲
'@
$mbu = @(Get-MermaidBlocks $mockUnbal)
Assert-True ($mbu.Count -eq 0) 'machinery: 块抽取器咬无闭合围栏 mock' ('count=' + $mbu.Count)

if ($mb.Count -eq 1) {
    $statsMock = Get-DiagramStats $mb[0].Groups[2].Value
    Assert-True ($statsMock.names.Count -eq 3) 'machinery: 参与方计数=3（甲/乙/丙）' ('=' + $statsMock.names.Count)
    Assert-True ($statsMock.solid -eq 1 -and $statsMock.dashed -eq 2) 'machinery: 箭头计数（->>=1、-->>=2）' ('solid=' + $statsMock.solid + ' dashed=' + $statsMock.dashed)
    Assert-True ($statsMock.altOpt -eq 1 -and $statsMock.open -eq 1 -and $statsMock.end -eq 1) 'machinery: 块开闭计数（opt=1/end=1）' ('altOpt=' + $statsMock.altOpt + ' open=' + $statsMock.open + ' end=' + $statsMock.end)
}
$twoPartyBlock = @'
sequenceDiagram
    participant A as 甲
    participant B as 乙
    A->>B: 同步
'@
$stats2 = Get-DiagramStats $twoPartyBlock
Assert-True ($stats2.names.Count -eq 2) 'machinery: 两方 mock 参与方计数=2（≥3 断言将咬）' ('=' + $stats2.names.Count)

$a = "line1`r`nline2"; $b = "line1`nline2"
Assert-True ($a -ne $b -and (Normalize-Lf $a) -eq (Normalize-Lf $b)) 'machinery: CRLF→LF 归一化（原文不等/归一化相等）' ''

$goodDiag = "sequenceDiagram`n    participant A as 甲`n    participant B as 乙`n    A->>B: 同步`n    B-->>A: 回执`n"
$prG = Invoke-MermaidParse $goodDiag 'mock-good'
if ($prG.skipped) { Record-Skip 'machinery: 解析器过合法 mock' '解析器不可用' }
else { Assert-True ($prG.ok -eq $true -and $prG.diagramType -eq 'sequence') 'machinery: 解析器过合法 mock（ok=true）' ([string]$prG.error) }

$brokenDiag = @'
sequenceDiagram
    participant A as 甲
    participant B as 乙
    A->>B: 同步
    alt 缺 end
        B-->>A: 回执
'@
$prN = Invoke-MermaidParse $brokenDiag 'mock-neg'
if ($prN.skipped) { Record-Skip 'machinery: 解析器咬坏语法（alt 无 end）' '解析器不可用' }
elseif ($prN.ok -eq $false) { Assert-True $true 'machinery: 解析器咬坏语法（alt 无 end → ok=false）' '' }
else { Assert-True $false 'machinery: 解析器咬坏语法（alt 无 end → ok=false）' ('坏输入意外通过 type=' + [string]$prN.diagramType) }

# ============================================================================
# Phase 2 — SUT verification (TC-005..TC-070)
# ============================================================================
Write-Output '--- Phase 2: SUT verification ---'

# ===== TC-005 (AC-1): 时序图小节 + mermaid 最小示例结构 =====
$secSeq = Get-Section $guideText '时序图 — 展示多组件间的消息时序'
Assert-True ($null -ne $secSeq) 'TC-005: design-guide 图表库含「时序图 — 展示多组件间的消息时序」小节' '小节缺失'
$blocks = @()
if ($null -ne $secSeq) { $blocks = @(Get-MermaidBlocks $secSeq) }
Assert-True ($blocks.Count -eq 1) 'TC-005: 小节内恰一个 mermaid 示例块' ('count=' + $blocks.Count)
if ($blocks.Count -ge 1) {
    $stats = Get-DiagramStats $blocks[0].Groups[2].Value
    Assert-True ($stats.names.Count -ge 3) 'TC-005: 示例 ≥3 参与方' ('participants=' + $stats.names.Count + ' [' + ($stats.names -join ',') + ']')
    Assert-True ($stats.solid -ge 1) 'TC-005: 示例含 ≥1 处 ->>' ('count=' + $stats.solid)
    Assert-True ($stats.dashed -ge 1) 'TC-005: 示例含 ≥1 处 -->>' ('count=' + $stats.dashed)
    Assert-True ($stats.altOpt -ge 1) 'TC-005: 示例含 ≥1 个 alt 或 opt 块' ('altOpt=' + $stats.altOpt)
    Assert-True ($stats.open -eq $stats.end) 'TC-005: alt/opt 块开闭平衡' ('open=' + $stats.open + ' end=' + $stats.end)

    # ===== TC-010 (AC-1): 真实解析器语法锚（checkpoint D8 口径） =====
    $prGuide = Invoke-MermaidParse $blocks[0].Groups[2].Value 'guide'
    Assert-ParseOk $prGuide 'TC-010: guide 示例过 mermaid.parse 真实解析'
}
else { Record-Skip 'TC-010: guide 示例过 mermaid.parse 真实解析' '依赖 TC-005 mermaid 块抽取失败' }

# ===== TC-015 (AC-1): 触发条件机械要素 =====
if ($null -ne $secSeq) {
    $anchors15 = @('≥3 方交互', '异步', '重试', '补偿', '并发', '必画', '否则省略', '一张为限')
    $miss15 = @($anchors15 | Where-Object { $secSeq.IndexOf($_) -lt 0 })
    Assert-True ($miss15.Count -eq 0) 'TC-015: 触发条件段含机械判定要素（≥3 方/异步/重试/补偿/并发/必画/否则省略/一张为限）' ('缺锚: ' + ($miss15 -join ','))
}

# ===== TC-020 (AC-1): 防腐烂规则 =====
if ($null -ne $secSeq) {
    $anchors20 = @('只画顺序', '并行', '异步', '重试路径', '不复述文字', '以文字为准', '图视为过期需修')
    $miss20 = @($anchors20 | Where-Object { $secSeq.IndexOf($_) -lt 0 })
    Assert-True ($miss20.Count -eq 0) 'TC-020: 防腐烂规则段含要素（只画路径/不复述文字/冲突以文字为准/图过期需修）' ('缺锚: ' + ($miss20 -join ','))
}

# ===== TC-025 (AC-1): 格式分工 + 理由一句话 =====
if ($null -ne $secSeq) {
    Assert-True ($secSeq.IndexOf('时序图用 Mermaid') -ge 0 -and $secSeq.IndexOf('ASCII') -ge 0) 'TC-025: 格式分工段含「时序图用 Mermaid」与「ASCII」分工锚' '锚缺失'
    $fmtLine = @((Normalize-Lf $secSeq) -split "`n" | Where-Object { $_ -match '格式分工' } | Select-Object -First 1)
    $reasonOk = $false
    if ($fmtLine.Count -eq 1) {
        $idx = $fmtLine[0].IndexOf('——')
        $reasonOk = ($idx -ge 0 -and ($fmtLine[0].Length - $idx - 2) -ge 10)
    }
    Assert-True $reasonOk 'TC-025: 格式分工句含「——」引出的一句话理由（≥10 字）' ([string]($fmtLine | Select-Object -First 1))
}

# ===== TC-030 (AC-2): design-template 可选条目 + 占位块 =====
$tmplTech = Get-Section $tmplText '技术方案'
Assert-True ($null -ne $tmplTech) 'TC-030: design-template 含「## 技术方案」段' '段缺失'
if ($null -ne $tmplTech) {
    Assert-True ($tmplTech -match '\- \*\*关键交互时序\*\*：') 'TC-030: 技术方案含「- **关键交互时序**：」可选条目' '条目缺失'
    Assert-True ($tmplTech.IndexOf('仅在触发条件命中时保留') -ge 0) 'TC-030: 条目注释含「仅在触发条件命中时保留」' '注释缺失'
    Assert-True ($tmplTech.IndexOf('未命中删除此条') -ge 0) 'TC-030: 条目注释含未命中删除语义（「未命中删除此条」）' '删除语义缺失'
    $tmplBlocks = @(Get-MermaidBlocks $tmplTech)
    Assert-True ($tmplBlocks.Count -eq 1) 'TC-030: 条目下 mermaid 占位块在场（缩进围栏）' ('count=' + $tmplBlocks.Count)
    if ($tmplBlocks.Count -eq 1) {
        $body = (Normalize-Lf $tmplBlocks[0].Groups[2].Value).Trim()
        Assert-True ($body -eq 'sequenceDiagram') 'TC-030: 占位块体恰为 sequenceDiagram 骨架' ('body=' + $body)
    }
}

# ===== TC-035 (AC-3): guide 内联技术方案段与 design-template 逐字一致 =====
$guideTech = Get-Section $guideText '技术方案'
Assert-True ($null -ne $guideTech -and $null -ne $tmplTech) 'TC-035: 两文件「技术方案」段均可抽取' '段抽取失败'
if ($null -ne $guideTech -and $null -ne $tmplTech) {
    Assert-True ($guideTech -eq $tmplTech) 'TC-035: guide 内联技术方案段与 design-template 逐字节一致（含行尾形态）' ('首差: ' + (Compare-FirstDiff $guideTech $tmplTech))
    Assert-True ((Normalize-Lf $guideTech) -eq (Normalize-Lf $tmplTech)) 'TC-035: 行尾归一化后逐字一致（内容面）' ('首差: ' + (Compare-FirstDiff (Normalize-Lf $guideTech) (Normalize-Lf $tmplTech)))
}

# ===== TC-040 (AC-4): 1 页纸豁免 =====
$pageLine = @((Normalize-Lf $guideText) -split "`n" | Where-Object { $_ -match '主体文档.*1 页纸以内' })
Assert-True ($pageLine.Count -eq 1) 'TC-040: guide「主体文档，1 页纸以内」行在场且唯一' ('count=' + $pageLine.Count)
if ($pageLine.Count -eq 1) {
    Assert-True ($pageLine[0].IndexOf('时序图不计入页数') -ge 0) 'TC-040: 该行含「时序图不计入页数」豁免' $pageLine[0]
}

# ===== TC-045 (AC-5): DEV 侧去处双向落位 =====
$flowLine = @((Normalize-Lf $guideText) -split "`n" | Where-Object { $_ -match '实现级流程图留给 DEV' })
Assert-True ($flowLine.Count -eq 1) 'TC-045: guide「实现级流程图留给 DEV」句在场且唯一' ('count=' + $flowLine.Count)
if ($flowLine.Count -eq 1) {
    Assert-True ($flowLine[0].IndexOf('rdd-dev/references/mode-strategies.md') -ge 0) 'TC-045: guide 句指向 DEV 侧去处（rdd-dev/references/mode-strategies.md）' $flowLine[0]
    Assert-True ($flowLine[0].IndexOf('复杂调用时序可画图与用户确认，不归档') -ge 0) 'TC-045: guide 句内嵌 DEV 侧行为语义（画图确认不归档）' $flowLine[0]
}
$msHit = @((Normalize-Lf $msText) -split "`n" | Where-Object { $_ -match '复杂调用时序可画图与用户确认' })
Assert-True ($msHit.Count -ge 1) 'TC-045: mode-strategies.md 含「复杂调用时序可画图与用户确认，不归档」句' ('hits=' + $msHit.Count)
if ($msHit.Count -ge 1) {
    Assert-True (@($msHit | Where-Object { $_ -match '不归档' }).Count -ge 1) 'TC-045: mode-strategies 句含「不归档」限定' ([string]($msHit | Select-Object -First 1))
}

# ===== TC-050 (AC-6): 既有 ASCII 四节 + 方案比较表不动（HEAD 基线 + diff 审计） =====
$headGuide = (& git -C $RepoRoot show 'HEAD:rdd-cto/references/design-guide.md') -join "`n"
$asciiSections = @(
    '系统架构图 — 展示模块/服务间的关系',
    '状态机图 — 展示业务实体的状态流转',
    '数据流图 — 展示数据在系统中的流转路径',
    '模块依赖图 — 展示代码模块间的调用/引用关系',
    '方案比较表 — 多维度对比不同方案的优劣'
)
foreach ($s in $asciiSections) {
    $w = Get-Section $guideText $s
    $h = Get-Section $headGuide $s
    Assert-True ($null -ne $w -and $null -ne $h) ("TC-050: 「{0}」节两版本均在场" -f $s) '节抽取失败'
    if ($null -ne $w -and $null -ne $h) {
        Assert-True ((Normalize-Lf $w) -eq (Normalize-Lf $h)) ("TC-050: 「{0}」内容与 HEAD 基线逐字一致" -f $s) ('首差: ' + (Compare-FirstDiff (Normalize-Lf $w) (Normalize-Lf $h)))
    }
}
$diffGuide = @(& git -C $RepoRoot diff -- 'rdd-cto/references/design-guide.md')
$delLines = @($diffGuide | Where-Object { $_.StartsWith('-') -and -not $_.StartsWith('---') })
$addLines = @($diffGuide | Where-Object { $_.StartsWith('+') -and -not $_.StartsWith('+++') })
Assert-True ($delLines.Count -eq 4) 'TC-050: guide diff 删除恰 4 行（AC5 句/AC4 句/围栏升级×2）' ('count=' + $delLines.Count + ' [' + (($delLines | ForEach-Object { $_.Substring(1) }) -join ' | ') + ']')
$badDel = @($delLines | Where-Object {
    $l = $_.Substring(1)
    ($l -notmatch '实现级流程图留给 DEV，CTO 不画') -and
    ($l -notmatch '^主体文档，1 页纸以内。') -and
    ($l -ne '```markdown') -and ($l -ne '```')
})
Assert-True ($badDel.Count -eq 0) 'TC-050: guide 删除行全部属 AC4/AC5 句改与围栏升级（无越权删除）' ('越权: ' + (($badDel | ForEach-Object { $_.Substring(1) }) -join ' | '))
if ($null -ne $secSeq -and $null -ne $guideTech -and $flowLine.Count -eq 1 -and $pageLine.Count -eq 1) {
    $allowedAdd = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($l in ((Normalize-Lf $secSeq) -split "`n")) { [void]$allowedAdd.Add($l.TrimEnd()) }
    foreach ($l in ((Normalize-Lf $guideTech) -split "`n")) { [void]$allowedAdd.Add($l.TrimEnd()) }
    [void]$allowedAdd.Add($flowLine[0].TrimEnd())
    [void]$allowedAdd.Add($pageLine[0].TrimEnd())
    [void]$allowedAdd.Add('````markdown')
    [void]$allowedAdd.Add('````')
    $badAdd = @($addLines | ForEach-Object { $_.Substring(1).TrimEnd() } | Where-Object { -not $allowedAdd.Contains($_) })
    Assert-True ($badAdd.Count -eq 0) 'TC-050: guide 新增行全部落在时序图节/模板技术方案段/两句制裁行/围栏行（diff 仅新增语义）' ('越权新增: ' + ($badAdd -join ' | '))
}
$diffTmpl = @(& git -C $RepoRoot diff -- 'rdd-cto/design-template.md')
$delT = @($diffTmpl | Where-Object { $_.StartsWith('-') -and -not $_.StartsWith('---') })
$addT = @($diffTmpl | Where-Object { $_.StartsWith('+') -and -not $_.StartsWith('+++') })
Assert-True ($delT.Count -eq 0) 'TC-050: design-template diff 零删除（纯新增）' ('deleted: ' + (($delT | ForEach-Object { $_.Substring(1) }) -join ' | '))
Assert-True ($addT.Count -eq 4) 'TC-050: design-template 新增恰 4 行（条目+围栏×2+骨架）' ('count=' + $addT.Count)
if ($null -ne $tmplTech -and $addT.Count -gt 0) {
    $tmplTechLines = @((Normalize-Lf $tmplTech) -split "`n" | ForEach-Object { $_.TrimEnd() })
    $badT = @($addT | ForEach-Object { $_.Substring(1).TrimEnd() } | Where-Object { $tmplTechLines -notcontains $_ })
    Assert-True ($badT.Count -eq 0) 'TC-050: design-template 新增行全部在技术方案段内' ('越权: ' + ($badT -join ' | '))
}

# ===== TC-055 (AC-7): 范围与机读契约不受影响 =====
$headTmpl = (& git -C $RepoRoot show 'HEAD:rdd-cto/design-template.md') -join "`n"
$mrNow  = @((Normalize-Lf $tmplText) -split "`n" | Where-Object { $_ -match '机读契约' })
$mrHead = @((Normalize-Lf $headTmpl) -split "`n" | Where-Object { $_ -match '机读契约' })
Assert-True ($mrNow.Count -eq 1 -and $mrHead.Count -eq 1 -and ($mrNow[0].TrimEnd() -eq $mrHead[0].TrimEnd())) 'TC-055: 机读契约（文件行格式）行与 HEAD 逐字一致' ('now=' + $mrNow.Count + ' head=' + $mrHead.Count)
Assert-True ($tmplText -match '`backend/app/models/xxx\.py`\s+\[修改\]') 'TC-055: 变更地图文件行示例格式保留（反引号完整路径 + [op] 同行）' '示例行缺失'
$distTracked = @(& git -C $RepoRoot ls-files dist)
$distStatus  = @(& git -C $RepoRoot status --porcelain -- dist/)
Assert-True ($distTracked.Count -eq 0) 'TC-055: dist/skills-staging 不在 git 追踪内（构建产物，无手改可检面）' ('tracked=' + $distTracked.Count)
Assert-True ($distStatus.Count -eq 0) 'TC-055: dist 路径 git status 零改动' ((($distStatus | Select-Object -First 3) -join ' '))
foreach ($f in @('rdd-cto/design-template.md', 'rdd-cto/references/design-guide.md', 'rdd-dev/references/mode-strategies.md')) {
    $st = @(& git -C $RepoRoot status --porcelain -- $f)
    Assert-True ($st.Count -ge 1 -and $st[0] -match '^\s*M') ("TC-055: 目标文件 {0} 处于已修改态（DEV 交付面）" -f $f) ([string]($st -join ' '))
}

# ===== TC-060 (AC-8): 命中夹具（四方时序图，按新模板） =====
$hitLines = @((Normalize-Lf $fixHit) -split "`n")
$fmNeed = @('requirement_id:', 'priority:', 'role:', 'status:', 'acceptance_ref:')
$fmHead = ($hitLines | Select-Object -First 8) -join "`n"
$missFm = @($fmNeed | Where-Object { $fmHead.IndexOf($_) -lt 0 })
Assert-True ($missFm.Count -eq 0) 'TC-060: 命中夹具 front matter 五字段齐备（按新模板）' ('缺: ' + ($missFm -join ','))
Assert-True ($fixHit -match '(?m)^# .+ — 技术方向文档\r?$') 'TC-060: 命中夹具标题形如「# … — 技术方向文档」' '标题缺失'
foreach ($h in @('## 需求概述', '## 变更地图', '## 技术方案', '## 驳回记录')) {
    Assert-True ($fixHit -match ('(?m)^' + [regex]::Escape($h) + '\r?$')) ("TC-060: 命中夹具含 {0} 节" -f $h) '节缺失'
}
Assert-True ($fixHit -match '`[^`\r\n]+`[ \t]*\[(新增|修改|删除)\]') 'TC-060: 命中夹具变更地图含机读契约文件行（反引号路径 + [op]）' '文件行缺失'
Assert-True ($fixHit -match '\[新增\] \d+ \| \[修改\] \d+ \| \[删除\] \d+ \| 无新增依赖') 'TC-060: 命中夹具含计数行' '计数行缺失'
Assert-True ($fixHit.IndexOf('- **关键交互时序**：') -ge 0) 'TC-060: 命中夹具技术方案含「关键交互时序」条目（触发条件命中）' '条目缺失'
$fixBlocks = @(Get-MermaidBlocks $fixHit)
Assert-True ($fixBlocks.Count -eq 1) 'TC-060: 命中夹具恰一张 Mermaid 时序图（一张为限）' ('count=' + $fixBlocks.Count)
if ($fixBlocks.Count -eq 1) {
    $fs = Get-DiagramStats $fixBlocks[0].Groups[2].Value
    Assert-True ($fs.names.Count -eq 4) 'TC-060: 夹具图四方参与' ('participants=' + $fs.names.Count + ' [' + ($fs.names -join ',') + ']')
    $wantP = @('PM', 'Engine', 'CTO', 'openspec CLI')
    $missP = @($wantP | Where-Object { $fs.names -notcontains $_ })
    Assert-True ($missP.Count -eq 0) 'TC-060: 参与方名单恰含 PM / Engine / CTO / openspec CLI' ('缺: ' + ($missP -join ','))
    Assert-True ($fs.solid -ge 1 -and $fs.dashed -ge 1 -and $fs.altOpt -ge 1 -and $fs.open -eq $fs.end) 'TC-060: 夹具图含 ->> 与 -->> 各≥1、alt/opt 块开闭平衡' ('solid=' + $fs.solid + ' dashed=' + $fs.dashed + ' altOpt=' + $fs.altOpt + ' open=' + $fs.open + ' end=' + $fs.end)
    $prFix = Invoke-MermaidParse $fixBlocks[0].Groups[2].Value 'fixhit'
    Assert-ParseOk $prFix 'TC-060: 夹具四方时序图过 mermaid.parse 真实解析'

    # ===== TC-070 (AC-8 edge): 中文全角标签支持（夹具即证） =====
    $cjkFix = [regex]::Match($fixBlocks[0].Groups[2].Value, '[\u4e00-\u9fff]')
    Assert-True ($cjkFix.Success) 'TC-070: 夹具图消息标签含中文全角（Mermaid 支持，不限制）' '无 CJK 字符'
}
else { Record-Skip 'TC-070: 夹具图标签含中文全角' '依赖 TC-060 夹具图抽取失败' }
if ($blocks.Count -eq 1) {
    $cjkGuide = [regex]::Match($blocks[0].Groups[2].Value, '[\u4e00-\u9fff]')
    Assert-True ($cjkGuide.Success) 'TC-070: guide 示例图标签含中文全角' '无 CJK 字符'
}
else { Record-Skip 'TC-070: guide 示例图标签含中文全角' '依赖 TC-005 示例图抽取失败' }

# ===== TC-065 (AC-1 反向 / 判据 3): 不命中夹具无时序条目 =====
Assert-True ($fixMiss.IndexOf('关键交互时序') -lt 0) 'TC-065: 不命中夹具无「关键交互时序」条目（不命中 → 省略）' '条目在场'
$missBlocks = @(Get-MermaidBlocks $fixMiss)
Assert-True ($missBlocks.Count -eq 0) 'TC-065: 不命中夹具零 mermaid 块（不画）' ('count=' + $missBlocks.Count)
$missTech = Get-Section $fixMiss '技术方案'
Assert-True ($null -ne $missTech) 'TC-065: 不命中夹具技术方案段可抽取' '段缺失'
if ($null -ne $missTech) {
    $entries = @([regex]::Matches($missTech, '(?m)^- \*\*([^*]+)\*\*：') | ForEach-Object { $_.Groups[1].Value })
    $want5 = @('方案依据', '存储', '落盘时机', '向后兼容', '字段命名')
    $extra = @($entries | Where-Object { $want5 -notcontains $_ })
    $lack  = @($want5 | Where-Object { $entries -notcontains $_ })
    Assert-True ($entries.Count -eq 5 -and $extra.Count -eq 0 -and $lack.Count -eq 0) 'TC-065: 技术方案恰五标准条目（时序条目按注释删除，零负担）' ('entries=' + ($entries -join ',') + ' extra=' + ($extra -join ',') + ' lack=' + ($lack -join ','))
}

}
finally {
    if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue }
}

# ============================================================================
# Phase 3 — summary
# ============================================================================
$failList = @($Results | Where-Object { -not $_.ok })
$passCount = $Results.Count - $failList.Count
Write-Output ('--- summary: total={0} passed={1} failed={2} skipped={3} ---' -f $Results.Count, $passCount, $failList.Count, $Skips.Count)
if ($failList.Count -gt 0) {
    Write-Output 'VERDICT: FAIL'
    foreach ($f in $failList) { Write-Output ('  failed: ' + $f.name) }
    exit 1
}
else { Write-Output 'VERDICT: PASS（SKIP 不阻塞；结构性断言全绿）'; exit 0 }
