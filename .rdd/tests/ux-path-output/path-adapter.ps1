#Requires -Version 5.1
<#
.SYNOPSIS
  ux-path-output 测试适配层——隔离「实现形态」，让测试主体在 DEV 交付前可跑、交付后零改动绑定。

.DESCRIPTION
  本文件是本功能测试与实现之间的**唯一形态耦合点**。测试主体
  （ux-path-output-qa-verify.ps1）只调用下面的函数，不直接摸文档段落 / 标记词：

    Get-RepoRoot               仓库根
    Read-Utf8Text              显式 UTF-8 读取（PS5.1 无 BOM 的 ANSI 解码坑规避）
    Get-UxDocText              按仓库根相对路径取 UX 文档文本
    Get-DeliveryGuidanceFacts  交付呈现规范事实（宿主区分 / 链接形态 / 完整绝对路径 / 正斜杠 / 禁前导反斜杠 / 链接正例）
    Get-SelfCheckFacts         自检清单事实（交付物检查项 / 自检报告模板行）
    Get-ArtifactPathCandidates 从纯文本抽取裸路径候选（含错误形态）
    Get-DeliveryPathEntries    从交付消息抽取「链接 / 行内代码 / 裸路径」三种形态的条目
    Test-ArtifactPath          单条路径（链接目标或直出文本）的可用性 / 格式合规性判定（D6 口径）
    New-PathEntryResult        形态 + 目标的双层判定（D10：Markdown 宿主必须链接形态）
    Test-DeliveryMessage       一条交付消息的全量判定（按宿主判定形态 + 路径格式 + 对比页在列）
    Test-SelfCheckRecord       自检记录是否含可复核的路径格式 / 链接形态检查结果
    New-ArtifactFixtureRoot    产物夹具根（真实文件落临时目录，零真仓污染）
    Get-DeliverySamples        正向真实交付消息样本（链接形态，README / negative-* 不计）
    Get-NegativeDeliverySamples 负向真实交付消息样本（negative-* 前缀：返工前裸路径版本）

  需求侧契约（requirements/ux-path-output.md 验收 1–4）：
    - 交付消息中的对比页 / 单稿 / 附件 / 定稿索引路径逐条可直接打开；
    - 路径统一为「完整绝对路径 + 正斜杠」（用户裁决 D6）；
    - **Markdown / DSH 宿主必须给出可点链接 `[文件名](<完整绝对路径>)`**（用户裁决 D10 返工：
      裸路径与反引号包裹在 DSH 渲染为纯文本、不可点）；非 Markdown 宿主直出完整绝对路径 + 正斜杠；
    - 交付前自检清单含路径格式与链接形态检查项，检查结果可复核；
    - 问题不再复现（真实交付消息抽查全部路径可点、可用）。

  判定口径（D6 + D10 双层）：
    - 路径层（Test-ArtifactPath）：usable = 无前导反斜杠、无反斜杠分隔、非 URL / 占位、文件在盘；
      compliant = usable 且为完整绝对路径（盘符 `^[A-Za-z]:/` 或主目录根 `^/`）+ 全正斜杠 + 无多余前缀。
    - 形态层（New-PathEntryResult，按宿主）：
        markdown 宿主：链接形态 `[名](<目标>)` 才合规；裸路径 → reason `bare-path`、反引号包裹 →
          reason `code-wrapped`，两者 usability / compliance 均判 false（DSH 中不可点）。
        plain 宿主（终端 / 纯文本）：直出路径文本才合规；链接形态 → reason `link-form`、反引号 →
          reason `code-wrapped`。
    - 链接外壳不洗白目标：链接形态只是必要条件，目标仍须过路径层判定——`[x](design/...)`、
      `[x](D:\...)`、`[x](D:/不存在.html)` 全部判不合规。
#>

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 仓库根（本文件位于 <RepoRoot>/.rdd/tests/ux-path-output/）
$Script:RepoRoot = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName
$Script:UxRoot = Join-Path $Script:RepoRoot 'rdd-ux'
$Script:FixtureDir = Join-Path $PSScriptRoot 'fixtures'
$Script:DeliverySampleDir = Join-Path $Script:FixtureDir 'delivery-messages'
$Script:GuidanceDocRel = 'rdd-ux/SKILL.md'
$Script:SelfCheckDocRel = 'rdd-ux/references/self-check.md'
$Script:ArtifactExtensions = @('.html', '.json', '.md', '.png', '.css', '.js', '.txt', '.svg', '.webp', '.zip')

function Get-RepoRoot { return $Script:RepoRoot }

function Read-Utf8Text {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Get-UxDocText {
    param([string]$RelativePath)
    return (Read-Utf8Text -Path (Join-Path $Script:RepoRoot ($RelativePath -replace '/', '\')))
}

# ---------------------------------------------------------------------------
# 1. 交付呈现规范事实（CTO 落点变化时只改上方 $Script:GuidanceDocRel）
# ---------------------------------------------------------------------------
function Get-DeliveryGuidanceFacts {
    param([string]$SkillText)
    $text = if ($null -eq $SkillText) { '' } else { $SkillText }

    # D6：合规范式 = 完整绝对路径（非「项目根起相对路径」）
    $hasAbsoluteRule = [bool]($text -match '完整绝对路径|绝对路径')
    $hasForwardSlashRule = [bool]($text -match '正斜杠')
    $prohibitsLeadingBackslash = [bool]($text -match '前导[^\r\n]{0,40}\\')
    # 规范示例：盘符 + 正斜杠，并落到 design/mockups/index.html
    # 允许示例带 <归档名> 等占位段（D6 账本原文示例即含占位），故只排除空白 / 引号 / 反引号 / 右括号
    $hasCanonicalExample = [bool]($text -match '[A-Za-z]:/[^\s`''"\)]*design/mockups/index\.html')
    # D10：宿主区分 + Markdown 链接形态硬规则 + 裸路径 / 反引号禁止
    $hasHostSplit = [bool](($text -match 'Markdown\s*/\s*DSH\s*宿主') -and ($text -match '非\s*Markdown\s*宿主'))
    $hasLinkFormRule = [bool]($text -match '\[文件名\]\(\s*<?完整绝对路径')
    $prohibitsBarePath = [bool]($text -match '裸路径')
    $prohibitsCodeWrap = [bool]($text -match '反引号')
    $hasDirectUseStatement = [bool]($text -match '(点击|复制)[^\r\n]{0,16}(打开|浏览器|终端|可用)|浏览器打开[^\r\n]{0,8}(即可|即可看|即可查看)')

    # 交付探针 = 任一新增标记出现；全无 → 视为实现未交付（测试主体 skip，不制造假红）
    $delivered = ($hasAbsoluteRule -or $hasCanonicalExample -or $hasLinkFormRule)

    return [ordered]@{
        delivered                 = $delivered
        hasAbsoluteRule           = $hasAbsoluteRule
        hasForwardSlashRule       = $hasForwardSlashRule
        prohibitsLeadingBackslash = $prohibitsLeadingBackslash
        hasCanonicalExample       = $hasCanonicalExample
        hasHostSplit              = $hasHostSplit
        hasLinkFormRule           = $hasLinkFormRule
        prohibitsBarePath         = $prohibitsBarePath
        prohibitsCodeWrap         = $prohibitsCodeWrap
        hasDirectUseStatement     = $hasDirectUseStatement
    }
}

# ---------------------------------------------------------------------------
# 2. 自检清单事实（交付物检查项 + 自检报告模板行）
# ---------------------------------------------------------------------------
function Get-SectionLines {
    param([string]$Text, [string]$HeadingPattern)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $lines = $Text -split "`r?`n"
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match ('^##\s*' + $HeadingPattern)) { $start = $i; break }
    }
    if ($start -lt 0) { return @() }
    $out = New-Object System.Collections.ArrayList
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+') { break }
        [void]$out.Add($lines[$i])
    }
    return $out.ToArray()
}

function Get-TableRows {
    param([string[]]$Lines)
    $rows = New-Object System.Collections.ArrayList
    foreach ($line in $Lines) {
        $t = ([string]$line).Trim()
        if (-not $t.StartsWith('|')) { continue }
        if ($t -match '^\|[\s:\-\|]+\|$') { continue }
        [void]$rows.Add($t)
    }
    return $rows.ToArray()
}

function Get-TableCells {
    param([string]$Row)
    $trimmed = $Row.Trim()
    if ($trimmed.StartsWith('|')) { $trimmed = $trimmed.Substring(1) }
    if ($trimmed.EndsWith('|')) { $trimmed = $trimmed.Substring(0, $trimmed.Length - 1) }
    $cells = @($trimmed -split '\|' | ForEach-Object { $_.Trim() })
    return $cells
}

function Get-SelfCheckFacts {
    param([string]$SelfCheckText)
    $text = if ($null -eq $SelfCheckText) { '' } else { $SelfCheckText }

    $deliveryLines = Get-SectionLines -Text $text -HeadingPattern '交付物检查'
    $reportLines = Get-SectionLines -Text $text -HeadingPattern '自检报告输出'

    $hasPathItem = $false
    $hasLinkFormItem = $false
    foreach ($row in (Get-TableRows -Lines $deliveryLines)) {
        $cells = Get-TableCells -Row $row
        if ($cells.Count -ge 2 -and $cells[0] -match '路径') { $hasPathItem = $true }
        if ($cells.Count -ge 2 -and $cells[0] -match '链接形态') { $hasLinkFormItem = $true }
    }

    $hasPathReportRow = $false
    foreach ($row in (Get-TableRows -Lines $reportLines)) {
        $cells = Get-TableCells -Row $row
        if ($cells.Count -ge 2 -and $cells[0] -match '交付物' -and $row -match '路径') {
            $hasPathReportRow = $true
            break
        }
    }

    $delivered = ($hasPathItem -or $hasPathReportRow)
    return [ordered]@{
        delivered       = $delivered
        hasPathItem     = $hasPathItem
        hasLinkFormItem = $hasLinkFormItem
        hasPathReportRow = $hasPathReportRow
    }
}

# ---------------------------------------------------------------------------
# 3. 交付消息路径抽取（三形态：link / code / bare）
# ---------------------------------------------------------------------------
function Test-HasArtifactExtension {
    param([string]$Token)
    $lower = $Token.ToLowerInvariant()
    foreach ($ext in $Script:ArtifactExtensions) {
        if ($lower.EndsWith($ext)) { return $true }
    }
    return $false
}

function Test-IsArtifactPathToken {
    param([string]$Token)
    if ([string]::IsNullOrWhiteSpace($Token)) { return $false }
    $t = $Token.Trim()
    if (-not (Test-HasArtifactExtension -Token $t)) { return $false }
    if ($t -match '^(?:[A-Za-z]:[\\/]|/)') { return $true }
    if ($t -match '\.rdd[\\/]|(?:^|[\\/])design[\\/]') { return $true }
    if ($t -match '^\.{1,2}[\\/]') { return $true }
    return $false
}

function Get-ArtifactPathCandidates {
    param([string]$Text)
    $out = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }

    $trimStart = [char[]]@('(', ')', '[', ']', '{', '}', '<', '>', ',', ';', ':', '!', '?', '`', '"', "'", '、')
    $trimEndCjk = [char[]]'.，。；：！？、（）【】「」《》'
    foreach ($m in [regex]::Matches($Text, '[^\s<>"'']+')) {
        $token = $m.Value.Trim()
        $token = $token.Trim($trimStart)
        $token = $token.TrimEnd($trimEndCjk).Trim()

        if (-not (Test-HasArtifactExtension -Token $token)) { continue }

        # 定位路径起点标记（.rdd 或 design 目录）；标记前的文本（Markdown 链接文字等）剥掉
        $markers = @('.rdd/', '.rdd\', 'design/', 'design\')
        $idx = -1
        foreach ($mk in $markers) {
            $j = $token.IndexOf($mk, [System.StringComparison]::OrdinalIgnoreCase)
            if ($j -ge 0 -and ($idx -lt 0 -or $j -lt $idx)) { $idx = $j }
        }

        $candidate = $null
        if ($idx -lt 0) {
            # 无 .rdd / design 段时，绝对路径整段保留（D6 合规范式本就不要求目录标记）
            if ($token -match '^[A-Za-z]:[\\/]' -or $token -match '^/[A-Za-z0-9_.\-]') { $candidate = $token }
            else { continue }
        } elseif ($idx -eq 0) {
            $candidate = $token
        } else {
            $prefix = $token.Substring(0, $idx)
            if ($token.StartsWith('\')) {
                # 前导反斜杠（含 \D:/ 这类被反斜杠包裹的绝对路径）：整 token 保留，交给判定层拒收
                $candidate = $token
            } elseif ($prefix -match '^[A-Za-z][A-Za-z0-9+.\-]*://') {
                # URL：整 token 保留，交给判定层按 url 拒收（不误当相对路径）
                $candidate = $token
            } else {
                $driveMatch = [regex]::Match($prefix, '[A-Za-z]:[\\/]')
                $suffixMatch = [regex]::Match($prefix, '(?:[\\/]|\.{1,2}[\\/])+$')
                if ($driveMatch.Success) {
                    # 盘符绝对路径：从盘符起整段保留（判定层负责判 absolute / 反斜杠分隔）
                    $candidate = $prefix.Substring($driveMatch.Index) + $token.Substring($idx)
                } elseif ($suffixMatch.Success) {
                    $candidate = $suffixMatch.Value + $token.Substring($idx)
                } else {
                    $candidate = $token.Substring($idx)
                }
            }
        }
        $candidate = $candidate.Trim($trimStart).TrimEnd($trimEndCjk).Trim()
        if ($candidate.Length -gt 0) { [void]$out.Add($candidate) }
    }
    return $out.ToArray()
}

function Test-SpanOverlap {
    param($Spans, [int]$Start, [int]$Len)
    $end = $Start + $Len
    foreach ($s in $Spans) {
        $sEnd = $s.start + $s.len
        if ($Start -lt $sEnd -and $s.start -lt $end) { return $true }
    }
    return $false
}

function Remove-OccupiedSpans {
    param([string]$Text, $Spans)
    if (@($Spans).Count -eq 0) { return $Text }
    $chars = $Text.ToCharArray()
    foreach ($s in $Spans) {
        for ($i = $s.start; $i -lt ($s.start + $s.len) -and $i -lt $chars.Length; $i++) { $chars[$i] = ' ' }
    }
    return (-join $chars)
}

function Get-DeliveryPathEntries {
    param([string]$Text)
    $out = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    $spans = New-Object System.Collections.ArrayList

    # 1) Markdown 链接：[名](<目标>) / [名](目标)
    foreach ($m in [regex]::Matches($Text, '\[(?<name>[^\]\r\n]+)\]\((?<dest><[^>]+>|[^)\s]+)\)')) {
        [void]$spans.Add(@{ start = $m.Index; len = $m.Length })
        $destRaw = $m.Groups['dest'].Value
        $dest = $destRaw
        if ($dest.Length -ge 2 -and $dest.StartsWith('<') -and $dest.EndsWith('>')) {
            $dest = $dest.Substring(1, $dest.Length - 2)
        }
        $dest = $dest.Trim()
        if (-not (Test-IsArtifactPathToken -Token $dest)) { continue }
        [void]$out.Add([ordered]@{
            raw       = $m.Value
            form      = 'link'
            name      = $m.Groups['name'].Value
            target    = $dest
            bracketed = [bool]($destRaw.StartsWith('<'))
        })
    }

    # 2) 行内代码：`路径`（DSH 中仅本会话自产文件可点，子代理产物不可点 → 判不合规）
    foreach ($m in [regex]::Matches($Text, '`(?<body>[^`\r\n]+)`')) {
        if (Test-SpanOverlap -Spans $spans -Start $m.Index -Len $m.Length) { continue }
        [void]$spans.Add(@{ start = $m.Index; len = $m.Length })
        $body = $m.Groups['body'].Value.Trim()
        if (-not (Test-IsArtifactPathToken -Token $body)) { continue }
        [void]$out.Add([ordered]@{ raw = $m.Value; form = 'code'; name = ''; target = $body; bracketed = $false })
    }

    # 3) 裸路径（已剔除链接与行内代码区间）
    $rest = Remove-OccupiedSpans -Text $Text -Spans $spans
    foreach ($token in (Get-ArtifactPathCandidates -Text $rest)) {
        [void]$out.Add([ordered]@{ raw = $token; form = 'bare'; name = ''; target = $token; bracketed = $false })
    }
    return $out.ToArray()
}

# ---------------------------------------------------------------------------
# 4. 路径层判定（D6：完整绝对路径 + 正斜杠 + 无前导 \ + 在盘）
# ---------------------------------------------------------------------------
function Test-ArtifactPath {
    param([string]$Path, [string]$Root)

    $p = [string]$Path
    $reasons = New-Object System.Collections.ArrayList

    if ([string]::IsNullOrWhiteSpace($p)) {
        return @{ path = $p; exists = $false; absolute = $false; usable = $false; compliant = $false; reasons = @('empty') }
    }

    if ($p -match '^[A-Za-z][A-Za-z0-9+.\-]*://') { [void]$reasons.Add('url') }
    if ($p -match '^\\') { [void]$reasons.Add('leading-backslash') }
    if ($p.Contains('\')) { [void]$reasons.Add('backslash-separator') }

    # D6 唯一合规范式：完整绝对路径（盘符或主目录根）+ 全正斜杠
    $isAbsolute = $false
    if ($p -match '^[A-Za-z]:/') { $isAbsolute = $true }
    elseif ($p -match '^/[^/]') { $isAbsolute = $true }
    if (-not $isAbsolute) { [void]$reasons.Add('relative-path') }

    if ($p -match '^\.{1,2}/') { [void]$reasons.Add('extra-prefix') }
    if ($p -match '[<>*?{}]') { [void]$reasons.Add('placeholder-or-glob') }

    $exists = $false
    if (-not ($reasons -contains 'url') -and -not ($reasons -contains 'placeholder-or-glob')) {
        $fsPath = $p
        if ($fsPath -match '^[A-Za-z]:/') {
            $fsPath = $fsPath -replace '/', '\'
        } elseif ($fsPath.StartsWith('/')) {
            $fsPath = $fsPath
        } else {
            $fsPath = Join-Path $Root ($p -replace '/', '\')
        }
        $exists = [bool](Test-Path -LiteralPath $fsPath -PathType Leaf)
        if (-not $exists) { [void]$reasons.Add('not-found') }
    }

    $hardFormat = @($reasons | Where-Object {
        $_ -eq 'leading-backslash' -or $_ -eq 'backslash-separator' -or $_ -eq 'url' -or $_ -eq 'placeholder-or-glob'
    })
    $usable = ($exists -and $hardFormat.Count -eq 0)
    $compliant = ($usable -and $isAbsolute -and $reasons.Count -eq 0)

    return @{
        path      = $p
        exists    = $exists
        absolute  = [bool]$isAbsolute
        usable    = [bool]$usable
        compliant = [bool]$compliant
        reasons   = $reasons.ToArray()
    }
}

# ---------------------------------------------------------------------------
# 5. 形态层判定（D10：Markdown 宿主必须链接形态；plain 宿主必须直出）
# ---------------------------------------------------------------------------
function New-PathEntryResult {
    param($Entry, [string]$Root, [string]$HostMode)

    $path = Test-ArtifactPath -Path $Entry.target -Root $Root
    $reasons = New-Object System.Collections.ArrayList
    foreach ($r in $path.reasons) { [void]$reasons.Add($r) }

    $isFormValid = $true
    if ($HostMode -eq 'plain') {
        if ($Entry.form -eq 'link') { [void]$reasons.Add('link-form'); $isFormValid = $false }
        elseif ($Entry.form -eq 'code') { [void]$reasons.Add('code-wrapped'); $isFormValid = $false }
    } else {
        if ($Entry.form -eq 'bare') { [void]$reasons.Add('bare-path'); $isFormValid = $false }
        elseif ($Entry.form -eq 'code') { [void]$reasons.Add('code-wrapped'); $isFormValid = $false }
    }

    return [ordered]@{
        raw       = $Entry.raw
        form      = $Entry.form
        name      = $Entry.name
        target    = $Entry.target
        exists    = $path.exists
        absolute  = $path.absolute
        usable    = [bool]($path.usable -and $isFormValid)
        compliant = [bool]($path.compliant -and $isFormValid)
        reasons   = $reasons.ToArray()
    }
}

function Test-DeliveryMessage {
    param(
        [string]$Text,
        [string]$Root,
        [ValidateSet('markdown', 'plain')]
        [string]$HostMode = 'markdown'
    )

    $entries = @(Get-DeliveryPathEntries -Text $Text)
    $results = @()
    foreach ($e in $entries) { $results += (New-PathEntryResult -Entry $e -Root $Root -HostMode $HostMode) }

    $bad = @($results | Where-Object { -not $_.compliant })
    $unusable = @($results | Where-Object { -not $_.usable })
    $comparison = @($results | Where-Object { $_.compliant -and ($_.target -match 'design[\\/]mockups[\\/].*index\.html$') })

    return [ordered]@{
        host              = $HostMode
        count             = $results.Count
        paths             = $results
        bad               = $bad
        unusable          = $unusable
        hasComparisonPage = ($comparison.Count -gt 0)
        allCompliant      = ($results.Count -gt 0 -and $bad.Count -eq 0)
        allUsable         = ($results.Count -gt 0 -and $unusable.Count -eq 0)
    }
}

# ---------------------------------------------------------------------------
# 6. 自检记录可复核性（验收 3：检查结果可复核，如附自检记录）
# ---------------------------------------------------------------------------
function Test-SelfCheckRecord {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }

    foreach ($line in ($Text -split "`r?`n")) {
        $t = $line.Trim()
        if (-not $t.StartsWith('|')) { continue }
        $cells = Get-TableCells -Row $t
        if ($cells.Count -lt 2) { continue }
        if ($cells[0] -notmatch '交付物|路径格式') { continue }
        $hasStatus = [bool]($t -match '✅|⚠️|❌')
        $hasPathWording = [bool]($t -match '路径')
        $hasVerdict = [bool]($t -match '通过|可用|可点|已核|检查')
        if ($hasStatus -and $hasPathWording -and $hasVerdict) { return $true }
    }
    return $false
}

# ---------------------------------------------------------------------------
# 7. 夹具（真实文件落 %TEMP%，零真仓污染）
#    D6/D10 口径：正例一律「正斜杠根目录拼接的完整绝对路径」+ Markdown 链接形态；
#    裸相对 / 含空格目录各自保留专供反例与 <...> 包裹正例。
# ---------------------------------------------------------------------------
function New-ArtifactFixtureRoot {
    param([string]$Name)

    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('ux-path-output-qa-' + $Name + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $mockups = Join-Path $root '.rdd\changes\archive\2026-12-11-demo\design\mockups'
    $design = Join-Path $root '.rdd\changes\archive\2026-12-11-demo\design'
    $spacedDesign = Join-Path $root '.rdd\changes\archive\2026-12-11 demo\design'
    New-Item -ItemType Directory -Path $mockups -Force | Out-Null
    New-Item -ItemType Directory -Path $spacedDesign -Force | Out-Null

    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText((Join-Path $mockups 'index.html'), '<!DOCTYPE html><html><body>对比页</body></html>', $utf8)
    [System.IO.File]::WriteAllText((Join-Path $mockups 'direction-a.html'), '<!DOCTYPE html><html><body>方向 A</body></html>', $utf8)
    [System.IO.File]::WriteAllText((Join-Path $mockups 'final-index.json'), '{"mockups":[]}', $utf8)
    [System.IO.File]::WriteAllText((Join-Path $design 'spec.md'), "# 设计附件`n", $utf8)
    [System.IO.File]::WriteAllText((Join-Path $spacedDesign 'spec.md'), "# 含空格目录的设计附件`n", $utf8)

    $relBase = '.rdd/changes/archive/2026-12-11-demo/design'
    $rootForward = ($root -replace '\\', '/').TrimEnd('/')
    $absBase = $rootForward + '/' + $relBase
    return @{
        root     = $root
        relBase  = $relBase
        absBase  = $absBase
        # 正例：完整绝对路径（正斜杠）
        paths    = [ordered]@{
            index      = "$absBase/mockups/index.html"
            direction  = "$absBase/mockups/direction-a.html"
            finalIndex = "$absBase/mockups/final-index.json"
            spec       = "$absBase/spec.md"
            missing    = "$absBase/mockups/ghost.html"
            spaced     = "$rootForward/.rdd/changes/archive/2026-12-11 demo/design/spec.md"
        }
        # 反例 / 旧口径：项目根起裸相对路径
        relative = [ordered]@{
            index      = "$relBase/mockups/index.html"
            direction  = "$relBase/mockups/direction-a.html"
            finalIndex = "$relBase/mockups/final-index.json"
            spec       = "$relBase/spec.md"
            missing    = "$relBase/mockups/ghost.html"
        }
    }
}

function Get-DeliverySamples {
    if (-not (Test-Path -LiteralPath $Script:DeliverySampleDir)) { return @() }
    $files = @(Get-ChildItem -LiteralPath $Script:DeliverySampleDir -File | Where-Object {
        ($_.Extension -eq '.md' -or $_.Extension -eq '.txt') -and
        $_.Name -ne 'README.md' -and $_.Name -notlike 'negative-*'
    })
    return $files
}

function Get-NegativeDeliverySamples {
    if (-not (Test-Path -LiteralPath $Script:DeliverySampleDir)) { return @() }
    $files = @(Get-ChildItem -LiteralPath $Script:DeliverySampleDir -File | Where-Object {
        ($_.Extension -eq '.md' -or $_.Extension -eq '.txt') -and $_.Name -like 'negative-*'
    })
    return $files
}