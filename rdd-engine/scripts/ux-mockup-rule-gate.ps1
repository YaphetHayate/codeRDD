#Requires -Version 5.1
<#
.SYNOPSIS
  ux-mockup-rule-gate — 视觉稿规则门（静态源码分析，零 LLM、零浏览器、零联网）。

.DESCRIPTION
  拿一份人工审阅过的显式规则清单（rdd-ux/references/design-skills/mockup-rule-gate.json），
  在稿生成后机械扫描其 HTML 文本（<style> 块 + 标记），按分级处置：
    硬规则违规 -> 拒收（退出码 3）-> 调用方派子代理重做 <= 1 次（本脚本机械执行上限）
    软规则违规 -> 仅警示（永不拒收）
    策略 off  -> baseline 模式：一切违规只记 warn，不拒收、不重做（用于采集旧路径基线）
    未初始化  -> 不运行、不写任何文件（stdout { status: skipped }，退出 0）

  三值语义：每条规则 x 每份稿 result ∈ pass | violation | undetermined | not_applicable，
  verdict ∈ pass | warn | reject | undetermined | skip。undetermined 既不算通过也不算违规。

  CLI：-Command Check|SetResolution、-Root、-Html（兼 -Input / -Path）、
  -MockupsDir + -Files / -BaselineFiles、-Manifest、-State（预期态提示，不覆盖策略）、
  -Trigger initial|auto_redo|manual_fix|final、-Resolution accepted|abandoned、-Note、-Json。
  退出码：0 判定完成无拒收 / 3 判定完成存在拒收 / 2 门不可运行（fail-loud）/ 1 用法或内部错误。

  本脚本运行时只读清单、永不改写清单；sidecar（<稿名>.gate.json）与 manifest gate 块由本脚本原子写入。
  契约文档：rdd-ux/references/mockup-rule-gate.md。
#>
[CmdletBinding()]
param(
    [ValidateSet('Check', 'SetResolution')]
    [string]$Command = 'Check',
    [string]$Root,
    [Alias('Input', 'Path')]
    [string]$Html,
    [string]$MockupsDir,
    [string[]]$Files,
    [string[]]$BaselineFiles,
    [string]$Manifest,
    [string]$State,
    [ValidateSet('initial', 'auto_redo', 'manual_fix', 'final')]
    [string]$Trigger = 'initial',
    [string]$File,
    [ValidateSet('accepted', 'abandoned')]
    [string]$Resolution,
    [string]$Note,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$script:GateVersion = '1.0.0'
$script:ImageExtensions = @('.png', '.jpg', '.jpeg', '.webp', '.gif', '.svg')
$script:ReportSchema = 'ux-mockup-rule-gate-report'
$script:RulesetSchema = 'ux-mockup-rule-gate-ruleset'
$script:MaxAutoRedo = 1

function Resolve-RepoRoot {
    $envRoot = [string]$env:RDD_PROJECT_ROOT
    if (-not [string]::IsNullOrWhiteSpace($envRoot)) {
        if (Test-Path -LiteralPath $envRoot -PathType Container) { return $envRoot }
        throw "RDD_PROJECT_ROOT does not exist: $envRoot"
    }
    $t = $null
    # 2>$null must stay inside try/catch: under PS5.1, redirected native stderr
    # plus $ErrorActionPreference=Stop raises NativeCommandError.
    try { $t = git rev-parse --show-toplevel 2>$null } catch { }
    if ($t) { return $t.Trim() }
    $start = (Get-Location).ProviderPath
    $dir = $start
    for (;;) {
        if (Test-Path -LiteralPath (Join-Path $dir ".git")) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    $dir = $start
    for (;;) {
        if (Test-Path -LiteralPath (Join-Path $dir ".rdd/install.json")) { return $dir }
        $parent = Split-Path -Parent $dir
        if (-not $parent -or $parent -eq $dir) { break }
        $dir = $parent
    }
    return $start
}

# ---------------------------------------------------------------------------
# 通用工具（读 / 写 / JSON / 时间）
# ---------------------------------------------------------------------------
function Get-FullPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    return [System.IO.Path]::GetFullPath($Path)
}

function Get-PropValue {
    param($Obj, [string[]]$Names)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [string] -or $Obj -is [ValueType]) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        foreach ($n in $Names) { if ($Obj.Contains($n)) { return $Obj[$n] } }
        return $null
    }
    foreach ($n in $Names) {
        $p = $Obj.PSObject.Properties[$n]
        if ($p) { return $p.Value }
    }
    return $null
}

function Read-Utf8Text {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Read-JsonFileResult {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @{ ok = $false; value = $null; error = ('missing: ' + $Path) } }
    $text = Read-Utf8Text -Path $Path
    if ($text.Length -gt 0 -and [int]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    try { return @{ ok = $true; value = ($text | ConvertFrom-Json); error = '' } }
    catch { return @{ ok = $false; value = $null; error = $_.Exception.Message } }
}

function Write-JsonAtomic {
    param([string]$Path, $Value)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $json = ($Value | ConvertTo-Json -Depth 12)
    $tmp = $Path + '.tmp-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $json, $enc)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Get-IsoNow {
    return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Get-DisplayPath {
    param([string]$Path, [string]$ProjectRoot)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    $full = [System.IO.Path]::GetFullPath($Path)
    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { return $full }
    $rootFull = [System.IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\', '/')
    if ($full.StartsWith($rootFull + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return ($full.Substring($rootFull.Length + 1) -replace '\\', '/')
    }
    return $full
}

function Trim-Snippet {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $t = $Text.Trim() -replace '\s+', ' '
    if ($t.Length -gt 120) { return ($t.Substring(0, 117) + '...') }
    return $t
}

# ---------------------------------------------------------------------------
# 文本 / CSS / 标记解析
# ---------------------------------------------------------------------------
function Get-LineStarts {
    param([string]$Text)
    $list = New-Object System.Collections.ArrayList
    [void]$list.Add(0)
    for ($i = 0; $i -lt $Text.Length; $i++) {
        if ($Text[$i] -eq "`n") { [void]$list.Add($i + 1) }
    }
    return , $list.ToArray()
}

function Get-LineNumber {
    param([int[]]$Starts, [int]$Index)
    $line = 1
    for ($i = 1; $i -lt $Starts.Length; $i++) {
        if ($Starts[$i] -le $Index) { $line = $i + 1 } else { break }
    }
    return $line
}

function Remove-BlockKeepLines {
    param([string]$Text, [string]$Pattern)
    $sb = New-Object System.Text.StringBuilder
    $last = 0
    foreach ($m in [regex]::Matches($Text, $Pattern)) {
        if ($m.Index -lt $last) { continue }
        [void]$sb.Append($Text.Substring($last, $m.Index - $last))
        $n = [regex]::Matches($m.Value, "`n").Count
        if ($n -gt 0) { [void]$sb.Append("`n" * $n) }
        $last = $m.Index + $m.Length
    }
    [void]$sb.Append($Text.Substring($last))
    return $sb.ToString()
}

function Get-TextLines {
    param([string]$Text)
    $clean = Remove-BlockKeepLines -Text $Text -Pattern '(?is)<style[^>]*>.*?</style>'
    $clean = Remove-BlockKeepLines -Text $clean -Pattern '(?is)<script[^>]*>.*?</script>'
    $clean = [regex]::Replace($clean, '(?s)<!--.*?-->', '')
    $out = @()
    foreach ($ln in ($clean -split "`r?`n")) {
        $plain = [regex]::Replace($ln, '<[^>]*>', ' ')
        $out += ($plain.Trim())
    }
    return @($out)
}

function Get-StyleBlocks {
    param([string]$Text, [int[]]$Starts)
    $blocks = @()
    foreach ($m in [regex]::Matches($Text, '(?is)<style[^>]*>(.*?)</style>')) {
        $blocks += @{
            content    = $m.Groups[1].Value
            startIndex = $m.Groups[1].Index
            line       = (Get-LineNumber -Starts $Starts -Index $m.Index)
        }
    }
    return @($blocks)
}

function Get-Declarations {
    param([string]$Body)
    $decls = @{}
    foreach ($part in ($Body -split ';')) {
        $idx = $part.IndexOf(':')
        if ($idx -le 0) { continue }
        $name = $part.Substring(0, $idx).Trim().ToLowerInvariant()
        $value = $part.Substring($idx + 1).Trim()
        if (-not [string]::IsNullOrWhiteSpace($name) -and -not $decls.ContainsKey($name)) { $decls[$name] = $value }
    }
    return $decls
}

function Get-CssRules {
    param([string]$Content, [int]$StartIndex, [int[]]$Starts)
    $rules = @()
    foreach ($m in [regex]::Matches($Content, '([^{}]+)\{([^{}]*)\}')) {
        $selector = $m.Groups[1].Value.Trim()
        $body = $m.Groups[2].Value.Trim()
        if ([string]::IsNullOrWhiteSpace($selector) -or [string]::IsNullOrWhiteSpace($body)) { continue }
        $rules += @{
            selector = $selector
            body     = $body
            decls    = (Get-Declarations -Body $body)
            line     = (Get-LineNumber -Starts $Starts -Index ($StartIndex + $m.Index))
            index    = ($StartIndex + $m.Index)
        }
    }
    return @($rules)
}

function Get-Attributes {
    param([string]$Text)
    $attrs = @{}
    foreach ($m in [regex]::Matches($Text, '([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|''([^'']*)''|([^\s"'']+))')) {
        $name = $m.Groups[1].Value.ToLowerInvariant()
        $value = ''
        if ($m.Groups[2].Success) { $value = $m.Groups[2].Value }
        elseif ($m.Groups[3].Success) { $value = $m.Groups[3].Value }
        else { $value = $m.Groups[4].Value }
        if (-not $attrs.ContainsKey($name)) { $attrs[$name] = $value }
    }
    return $attrs
}

function Get-MarkupTags {
    param([string]$Text, [int[]]$Starts)
    $tags = @()
    foreach ($m in [regex]::Matches($Text, '<([a-zA-Z][a-zA-Z0-9-]*)((?:[^<>"'']|"[^"]*"|''[^'']*'')*)>')) {
        $tags += @{
            name     = $m.Groups[1].Value.ToLowerInvariant()
            attrs    = (Get-Attributes -Text $m.Groups[2].Value)
            raw      = $m.Value
            line     = (Get-LineNumber -Starts $Starts -Index $m.Index)
            index    = $m.Index
            endIndex = ($m.Index + $m.Length)
        }
    }
    return @($tags)
}

# ---------------------------------------------------------------------------
# CSS 值解析 / 颜色 / 对比度
# ---------------------------------------------------------------------------
function Resolve-CssValue {
    param([string]$Value, $Vars)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $v = $Value.Trim()
    for ($i = 0; $i -lt 6; $i++) {
        $m = [regex]::Match($v, 'var\(\s*(--[A-Za-z0-9_-]+)\s*(?:,\s*([^)]*))?\)')
        if (-not $m.Success) { break }
        $name = $m.Groups[1].Value
        $fallback = $m.Groups[2].Value.Trim()
        $replacement = $null
        if ($Vars -and $Vars.ContainsKey($name)) { $replacement = [string]$Vars[$name] }
        elseif (-not [string]::IsNullOrWhiteSpace($fallback)) { $replacement = $fallback }
        if ($null -eq $replacement) { return '' }
        $v = $v.Replace($m.Value, $replacement)
    }
    return $v.Trim()
}

function ConvertTo-ColorInfo {
    param([string]$Value)
    $unknown = @{ kind = 'unknown' }
    if ([string]::IsNullOrWhiteSpace($Value)) { return $unknown }
    $v = $Value.Trim().ToLowerInvariant()
    if ($v -match 'gradient|color-mix|oklch|oklab|\blab\(|\blch\(|hsl|hwb|currentcolor|\binherit\b|url\(') { return $unknown }
    if ($v -eq 'transparent') { return @{ kind = 'transparent' } }
    $named = @{ white = '#ffffff'; black = '#000000'; gray = '#808080'; grey = '#808080'; silver = '#c0c0c0'; red = '#ff0000'; green = '#008000'; blue = '#0000ff' }
    if ($named.ContainsKey($v)) { $v = $named[$v] }
    if ($v -match '^#([0-9a-f]{3}|[0-9a-f]{4}|[0-9a-f]{6}|[0-9a-f]{8})$') {
        return (ConvertFrom-HexColor $v)
    }
    $m = [regex]::Match($v, '^rgba?\(([^)]+)\)$')
    if ($m.Success) { return (ConvertFrom-RgbColor $m.Groups[1].Value) }
    return $unknown
}

function ConvertFrom-HexColor {
    param([string]$Value)
    $hex = $Value.Substring(1)
    $alpha = 1.0
    if ($hex.Length -eq 3 -or $hex.Length -eq 4) {
        $expanded = ''
        foreach ($c in $hex.ToCharArray()) { $expanded += ([string]$c + [string]$c) }
        $hex = $expanded
    }
    if ($hex.Length -eq 8) {
        $alpha = [Convert]::ToInt32($hex.Substring(6, 2), 16) / 255.0
        $hex = $hex.Substring(0, 6)
    }
    if ($hex.Length -ne 6) { return @{ kind = 'unknown' } }
    return @{
        kind = 'solid'
        r = [Convert]::ToInt32($hex.Substring(0, 2), 16)
        g = [Convert]::ToInt32($hex.Substring(2, 2), 16)
        b = [Convert]::ToInt32($hex.Substring(4, 2), 16)
        a = $alpha
    }
}

function ConvertFrom-RgbColor {
    param([string]$Body)
    $parts = @($Body -split '[,/]' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($parts.Count -lt 3) { return @{ kind = 'unknown' } }
    $nums = @()
    foreach ($p in $parts[0..2]) {
        if ($p -match '^([\d.]+)%$') { $nums += [double]$Matches[1] * 2.55 }
        elseif ($p -match '^[\d.]+$') { $nums += [double]$p }
        else { return @{ kind = 'unknown' } }
    }
    $alpha = 1.0
    if ($parts.Count -ge 4) {
        if ($parts[3] -match '^[\d.]+%$') { $alpha = [double]($parts[3].TrimEnd('%')) / 100.0 }
        elseif ($parts[3] -match '^[\d.]+$') { $alpha = [double]$parts[3] }
        else { return @{ kind = 'unknown' } }
    }
    return @{ kind = 'solid'; r = [int]$nums[0]; g = [int]$nums[1]; b = [int]$nums[2]; a = $alpha }
}

function Get-RelativeLuminance {
    param([int]$R, [int]$G, [int]$B)
    $channels = @(($R / 255.0), ($G / 255.0), ($B / 255.0))
    $linear = @()
    foreach ($c in $channels) {
        if ($c -le 0.03928) { $linear += ($c / 12.92) } else { $linear += [Math]::Pow((($c + 0.055) / 1.055), 2.4) }
    }
    return (0.2126 * $linear[0] + 0.7152 * $linear[1] + 0.0722 * $linear[2])
}

function Get-ContrastRatio {
    param($Foreground, $Background)
    $l1 = Get-RelativeLuminance -R $Foreground.r -G $Foreground.g -B $Foreground.b
    $l2 = Get-RelativeLuminance -R $Background.r -G $Background.g -B $Background.b
    $hi = [Math]::Max($l1, $l2)
    $lo = [Math]::Min($l1, $l2)
    return (($hi + 0.05) / ($lo + 0.05))
}

function ConvertTo-Px {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return 16.0 }
    if ($Value -match '([\d.]+)\s*px') { return [double]$Matches[1] }
    if ($Value -match '([\d.]+)\s*rem') { return ([double]$Matches[1]) * 16.0 }
    if ($Value -match '([\d.]+)\s*em') { return ([double]$Matches[1]) * 16.0 }
    return 16.0
}

function Get-ContrastThreshold {
    param($Rule, $Vars, $Params)
    $bodyThreshold = 4.5
    $largeThreshold = 3.0
    $p = Get-RuleParams -Params $Params
    if ($p.ContainsKey('body_threshold')) { $bodyThreshold = [double]$p['body_threshold'] }
    if ($p.ContainsKey('large_threshold')) { $largeThreshold = [double]$p['large_threshold'] }
    $size = ConvertTo-Px -Value (Resolve-CssValue -Value (Get-DeclValue -Rule $Rule -Name 'font-size') -Vars $Vars)
    $weightRaw = Resolve-CssValue -Value (Get-DeclValue -Rule $Rule -Name 'font-weight') -Vars $Vars
    $weight = 400
    if ($weightRaw -match '^\d+$') { $weight = [int]$weightRaw }
    elseif ($weightRaw -match 'bold') { $weight = 700 }
    if ($size -ge 24) { return $largeThreshold }
    if ($size -ge 18.66 -and $weight -ge 700) { return $largeThreshold }
    return $bodyThreshold
}

function Get-DeclValue {
    param($Rule, [string]$Name)
    if ($null -eq $Rule) { return '' }
    if (-not $Rule.decls.ContainsKey($Name)) { return '' }
    return [string]$Rule.decls[$Name]
}

function Get-CustomProperties {
    param($Rules)
    $vars = @{}
    foreach ($r in @($Rules)) {
        if ($r.selector -notmatch '^(:root|html|\*)$') { continue }
        foreach ($k in @($r.decls.Keys)) {
            if ($k -like '--*') { $vars[$k] = $r.decls[$k] }
        }
    }
    return $vars
}

function Get-PageBackground {
    param($Doc)
    foreach ($selector in @('body', 'html')) {
        foreach ($r in @($Doc.rules)) {
            if ($r.selector -ne $selector) { continue }
            $bg = Get-DeclValue -Rule $r -Name 'background-color'
            if ([string]::IsNullOrWhiteSpace($bg)) { $bg = Get-DeclValue -Rule $r -Name 'background' }
            if ([string]::IsNullOrWhiteSpace($bg)) { continue }
            $info = ConvertTo-ColorInfo (Resolve-CssValue -Value $bg -Vars $Doc.vars)
            if ($info.kind -eq 'solid') { return $info }
        }
    }
    return $null
}

# ---------------------------------------------------------------------------
# 定位与检查结果容器
# ---------------------------------------------------------------------------
function New-Locator {
    param([int]$Line = 0, [string]$Selector = '', [string]$Snippet = '', [string]$Message = '', [string]$Detail = '')
    return [ordered]@{
        line     = $(if ($Line -gt 0) { $Line } else { $null })
        selector = $(if ([string]::IsNullOrWhiteSpace($Selector)) { $null } else { $Selector })
        snippet  = $(if ([string]::IsNullOrWhiteSpace($Snippet)) { $null } else { (Trim-Snippet $Snippet) })
        message  = $Message
        detail   = $(if ([string]::IsNullOrWhiteSpace($Detail)) { $null } else { $Detail })
    }
}

function New-CheckResult {
    param([object[]]$Locators = @(), [string]$Detail = '')
    $list = @($Locators)
    if ($list.Count -eq 0) { return @{ result = 'pass'; locators = @(); detail = $Detail } }
    return @{ result = 'violation'; locators = $list; detail = $Detail }
}

function New-ThreeValueResult {
    param([object[]]$Violations = @(), [object[]]$Undetermined = @(), [int]$Evaluated = 0, [string]$Detail = '')
    if (@($Violations).Count -gt 0) { return @{ result = 'violation'; locators = @($Violations); detail = $Detail } }
    if (@($Undetermined).Count -gt 0) { return @{ result = 'undetermined'; locators = @($Undetermined); detail = $Detail } }
    if ($Evaluated -eq 0) { return @{ result = 'not_applicable'; locators = @(); detail = $Detail } }
    return @{ result = 'pass'; locators = @(); detail = $Detail }
}

function Get-RuleParams {
    param($Params, [string]$Name = '', $Default = $null)
    if ($null -eq $Params) {
        if ($Name -eq '') { return @{} }
        return $Default
    }
    if ($Name -eq '') {
        if ($Params -is [System.Collections.IDictionary]) { return $Params }
        return @{}
    }
    $v = Get-PropValue -Obj $Params -Names @($Name)
    if ($null -eq $v) { return $Default }
    return $v
}

function Get-ParamList {
    param($Params, [string]$Name, [string[]]$Default)
    $v = Get-RuleParams -Params $Params -Name $Name
    if ($null -eq $v) { return @($Default) }
    return @($v)
}

function Test-AnyPattern {
    param([string]$Text, [string[]]$Patterns)
    foreach ($p in @($Patterns)) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        if ([regex]::IsMatch($Text, $p, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)) { return $true }
    }
    return $false
}

# ---------------------------------------------------------------------------
# 检查器：硬规则
# ---------------------------------------------------------------------------
function Test-PlaceholderText {
    param($Doc, $Params, $Rule)
    $patterns = Get-ParamList -Params $Params -Name 'patterns' -Default @('\blorem\b', '\bipsum\b', '占位文案')
    $locators = @()
    $lines = @(Get-TextLines -Text $Doc.text)
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ([string]::IsNullOrWhiteSpace($lines[$i])) { continue }
        if (Test-AnyPattern -Text $lines[$i] -Patterns $patterns) {
            $locators += (New-Locator -Line ($i + 1) -Snippet $lines[$i] -Message '正文出现占位文案')
        }
    }
    foreach ($t in @($Doc.tags)) {
        $ph = [string]$t.attrs['placeholder']
        if ($ph -and (Test-AnyPattern -Text $ph -Patterns $patterns)) {
            $locators += (New-Locator -Line $t.line -Selector ('<' + $t.name + ' placeholder>') -Snippet $ph -Message 'placeholder 属性出现占位文案')
        }
    }
    return (New-CheckResult -Locators $locators)
}

function Test-InteractiveTag {
    param($Tag)
    $name = $Tag.name
    if ($name -eq 'a') { return [bool]$Tag.attrs['href'] }
    if ($name -eq 'button' -or $name -eq 'select' -or $name -eq 'textarea') { return $true }
    if ($name -eq 'input') {
        $type = [string]$Tag.attrs['type']
        return (-not [string]::Equals($type, 'hidden', [System.StringComparison]::OrdinalIgnoreCase))
    }
    $role = [string]$Tag.attrs['role']
    if ($role -match '^(button|link|tab)$') { return $true }
    if ($Tag.raw -match '\sonclick\s*=') { return $true }
    $tab = [string]$Tag.attrs['tabindex']
    if ($tab -ne '' -and $tab -ne '-1') { return $true }
    return $false
}

function Test-HoverDeclared {
    param($Doc)
    foreach ($r in @($Doc.rules)) { if ($r.selector -match ':hover') { return $true } }
    foreach ($t in @($Doc.tags)) {
        $class = [string]$t.attrs['class']
        if ($class -match '(^|\s)(is-hover|hover)(\s|$)') { return $true }
        if ([string]$t.attrs['data-state'] -eq 'hover') { return $true }
        if ($t.raw -match '\sdata-hover\b') { return $true }
    }
    return $false
}

function Test-HoverState {
    param($Doc, $Params, $Rule)
    $interactive = @()
    foreach ($t in @($Doc.tags)) { if (Test-InteractiveTag -Tag $t) { $interactive += $t } }
    if ($interactive.Count -eq 0) { return (New-CheckResult) }
    if (Test-HoverDeclared -Doc $Doc) { return (New-CheckResult) }
    $max = [int](Get-RuleParams -Params $Params -Name 'max_locators' -Default 8)
    $locators = @()
    foreach ($t in @($interactive | Select-Object -First $max)) {
        $locators += (New-Locator -Line $t.line -Selector ('<' + $t.name + '>') -Snippet $t.raw -Message '可交互元素缺 hover 态演示或 :hover 规则')
    }
    return (New-CheckResult -Locators $locators)
}

function Test-ContrastDeclared {
    param($Doc, $Params, $Rule)
    $vars = $Doc.vars
    $violations = @()
    $undetermined = @()
    $evaluated = 0
    foreach ($r in @($Doc.rules)) {
        $colorDecl = Get-DeclValue -Rule $r -Name 'color'
        if ([string]::IsNullOrWhiteSpace($colorDecl)) { continue }
        $bgDecl = Get-DeclValue -Rule $r -Name 'background-color'
        if ([string]::IsNullOrWhiteSpace($bgDecl)) { $bgDecl = Get-DeclValue -Rule $r -Name 'background' }
        if ([string]::IsNullOrWhiteSpace($bgDecl)) { continue }
        $fg = ConvertTo-ColorInfo (Resolve-CssValue -Value $colorDecl -Vars $vars)
        $bg = ConvertTo-ColorInfo (Resolve-CssValue -Value $bgDecl -Vars $vars)
        $solid = ($fg.kind -eq 'solid' -and $fg.a -ge 1.0 -and $bg.kind -eq 'solid' -and $bg.a -ge 1.0)
        if (-not $solid) {
            $undetermined += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message '颜色对含透明度 / 渐变 / 不可解析色彩空间，未判定')
            continue
        }
        $evaluated++
        $ratio = Get-ContrastRatio -Foreground $fg -Background $bg
        $threshold = Get-ContrastThreshold -Rule $r -Vars $vars -Params $Params
        if ($ratio -lt $threshold) {
            $violations += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message ('对比度 ' + [Math]::Round($ratio, 2) + ':1 低于阈值 ' + $threshold + ':1'))
        }
    }
    return (New-ThreeValueResult -Violations $violations -Undetermined $undetermined -Evaluated $evaluated)
}

function Test-ExternalUrl {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    return ($Value.Trim() -match '^(https?:)?//')
}

function Test-ExternalCdn {
    param($Doc, $Params, $Rule)
    $locators = @()
    $attrs = Get-ParamList -Params $Params -Name 'attributes' -Default @('src', 'href')
    foreach ($t in @($Doc.tags)) {
        if ($t.name -eq 'a' -or $t.name -eq 'area') { continue }
        foreach ($k in $attrs) {
            $v = [string]$t.attrs[$k]
            if ($v -and (Test-ExternalUrl -Value $v)) {
                $locators += (New-Locator -Line $t.line -Selector ('<' + $t.name + ' ' + $k + '>') -Snippet $t.raw -Message ('外部资源依赖：' + $v))
            }
        }
    }
    foreach ($r in @($Doc.rules)) {
        if ($r.body -match 'url\(\s*["'']?\s*(https?:)?//') {
            $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message '样式表引用外部资源')
        }
    }
    foreach ($s in @($Doc.styles)) {
        foreach ($m in [regex]::Matches($s.content, '@import[^;]*?(https?:)?//')) {
            $locators += (New-Locator -Line (Get-LineNumber -Starts $Doc.starts -Index ($s.startIndex + $m.Index)) -Snippet $m.Value -Message '@import 引用外部资源')
        }
    }
    return (New-CheckResult -Locators $locators)
}

# ---------------------------------------------------------------------------
# 检查器：软规则
# ---------------------------------------------------------------------------
function Test-ContrastInherited {
    param($Doc, $Params, $Rule)
    $pageBg = Get-PageBackground -Doc $Doc
    if ($null -eq $pageBg) { return (New-CheckResult) }
    $locators = @()
    foreach ($r in @($Doc.rules)) {
        if ($r.selector -match ':hover') { continue }
        $colorDecl = Get-DeclValue -Rule $r -Name 'color'
        if ([string]::IsNullOrWhiteSpace($colorDecl)) { continue }
        if (-not [string]::IsNullOrWhiteSpace((Get-DeclValue -Rule $r -Name 'background'))) { continue }
        if (-not [string]::IsNullOrWhiteSpace((Get-DeclValue -Rule $r -Name 'background-color'))) { continue }
        $fg = ConvertTo-ColorInfo (Resolve-CssValue -Value $colorDecl -Vars $Doc.vars)
        if ($fg.kind -ne 'solid' -or $fg.a -lt 1.0) { continue }
        $ratio = Get-ContrastRatio -Foreground $fg -Background $pageBg
        $threshold = Get-ContrastThreshold -Rule $r -Vars $Doc.vars -Params $Params
        if ($ratio -lt $threshold) {
            $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message ('跨块继承文字对比度 ' + [Math]::Round($ratio, 2) + ':1 低于 ' + $threshold + ':1（软警示）'))
        }
    }
    return (New-CheckResult -Locators $locators)
}

function Get-TagInnerText {
    param([string]$Text, $Tag)
    $close = '</' + $Tag.name + '>'
    $idx = $Text.IndexOf($close, $Tag.endIndex, [System.StringComparison]::OrdinalIgnoreCase)
    if ($idx -lt 0) { return '' }
    $inner = $Text.Substring($Tag.endIndex, $idx - $Tag.endIndex)
    return ([regex]::Replace($inner, '<[^>]*>', ' ')).Trim()
}

function Get-LabelTargets {
    param($Doc)
    $targets = @()
    foreach ($t in @($Doc.tags)) {
        if ($t.name -ne 'label') { continue }
        $for = [string]$t.attrs['for']
        if (-not [string]::IsNullOrWhiteSpace($for)) { $targets += $for }
    }
    return @($targets)
}

function Test-AccessibleName {
    param($Tag, [string[]]$LabelTargets)
    if (-not [string]::IsNullOrWhiteSpace([string]$Tag.attrs['aria-label'])) { return $true }
    if (-not [string]::IsNullOrWhiteSpace([string]$Tag.attrs['title'])) { return $true }
    $id = [string]$Tag.attrs['id']
    if (-not [string]::IsNullOrWhiteSpace($id) -and ($LabelTargets -contains $id)) { return $true }
    return $false
}

function Test-A11yNames {
    param($Doc, $Params, $Rule)
    $locators = @()
    $labels = Get-LabelTargets -Doc $Doc
    foreach ($t in @($Doc.tags)) {
        if ($t.name -eq 'img') {
            if (-not $t.attrs.ContainsKey('alt')) { $locators += (New-Locator -Line $t.line -Snippet $t.raw -Message 'img 缺 alt') }
            continue
        }
        if ($t.name -eq 'input') {
            $type = [string]$t.attrs['type']
            if ($type -in @('hidden', 'submit', 'button', 'reset', 'image')) { continue }
            if (-not (Test-AccessibleName -Tag $t -LabelTargets $labels)) { $locators += (New-Locator -Line $t.line -Snippet $t.raw -Message '表单输入缺 label / 可访问名') }
            continue
        }
        if ($t.name -eq 'button') {
            if (Test-AccessibleName -Tag $t -LabelTargets $labels) { continue }
            $inner = Get-TagInnerText -Text $Doc.text -Tag $t
            if (-not [string]::IsNullOrWhiteSpace($inner)) { continue }
            $locators += (New-Locator -Line $t.line -Snippet $t.raw -Message '图标按钮缺可访问名')
        }
    }
    return (New-CheckResult -Locators $locators)
}

function Test-HeadingOrder {
    param($Doc, $Params, $Rule)
    $locators = @()
    $prev = 0
    foreach ($t in @($Doc.tags)) {
        if ($t.name -notmatch '^h([1-6])$') { continue }
        $level = [int]$Matches[1]
        if ($prev -gt 0 -and $level -gt ($prev + 1)) {
            $locators += (New-Locator -Line $t.line -Snippet $t.raw -Message ('标题层级由 h' + $prev + ' 跳到 h' + $level))
        }
        $prev = $level
    }
    return (New-CheckResult -Locators $locators)
}

function Get-MotionRules {
    param($Doc)
    $motion = @()
    foreach ($r in @($Doc.rules)) {
        foreach ($name in @('transition', 'animation', 'transition-duration', 'animation-duration')) {
            $v = Get-DeclValue -Rule $r -Name $name
            if ([string]::IsNullOrWhiteSpace($v)) { continue }
            if ($v -match '^\s*(none|0s|0ms|0)\s*$') { continue }
            $motion += $r
            break
        }
    }
    return @($motion)
}

function Test-ReducedMotion {
    param($Doc, $Params, $Rule)
    $motion = Get-MotionRules -Doc $Doc
    if ($motion.Count -eq 0) { return (New-CheckResult) }
    foreach ($s in @($Doc.styles)) { if ($s.content -match 'prefers-reduced-motion') { return (New-CheckResult) } }
    $locators = @()
    foreach ($r in @($motion | Select-Object -First 5)) {
        $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message '有动效声明但缺 prefers-reduced-motion 降级')
    }
    return (New-CheckResult -Locators $locators)
}

function Test-FocusIndicator {
    param($Doc, $Params, $Rule)
    $outlineRules = @()
    foreach ($r in @($Doc.rules)) {
        $v = Get-DeclValue -Rule $r -Name 'outline'
        if ($v -and $v -match '^\s*(none|0)\b') { $outlineRules += $r }
    }
    if ($outlineRules.Count -eq 0) { return (New-CheckResult) }
    foreach ($r in @($Doc.rules)) { if ($r.selector -match ':focus') { return (New-CheckResult) } }
    $locators = @()
    foreach ($r in $outlineRules) {
        $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message '移除焦点轮廓且无 :focus / :focus-visible 替代')
    }
    return (New-CheckResult -Locators $locators)
}

function Test-TypographyLimits {
    param($Doc, $Params, $Rule)
    $locators = @()
    foreach ($r in @($Doc.rules)) {
        $sizeRaw = Resolve-CssValue -Value (Get-DeclValue -Rule $r -Name 'font-size') -Vars $Doc.vars
        if ($sizeRaw -match '([\d.]+)\s*rem' -and [double]$Matches[1] -gt 6) {
            $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message ('字号 ' + $Matches[1] + 'rem 超过 6rem 上限'))
        }
        $ls = Resolve-CssValue -Value (Get-DeclValue -Rule $r -Name 'letter-spacing') -Vars $Doc.vars
        if ($ls -match '^(-?[\d.]+)\s*em$' -and [double]$Matches[1] -lt -0.04) {
            $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message ('字距 ' + $Matches[1] + 'em 紧于 -0.04em'))
        }
    }
    return (New-CheckResult -Locators $locators)
}

function Test-TokenUsage {
    param($Doc, $Params, $Rule)
    $locators = @()
    foreach ($r in @($Doc.rules)) {
        if ($r.selector -match ':root|^html$|^\*$') { continue }
        foreach ($k in @($r.decls.Keys)) {
            if ($k -like '--*') { continue }
            $v = [string]$r.decls[$k]
            if ($v -match '#[0-9a-fA-F]{3,8}\b' -or $v -match '\brgba?\s*\(') {
                $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message ('字面色值绕开 token：' + $k + ': ' + $v))
                break
            }
        }
    }
    return (New-CheckResult -Locators $locators)
}

function Test-GradientText {
    param($Doc, $Params, $Rule)
    $locators = @()
    foreach ($r in @($Doc.rules)) {
        $clip = Get-DeclValue -Rule $r -Name 'background-clip'
        if ([string]::IsNullOrWhiteSpace($clip)) { $clip = Get-DeclValue -Rule $r -Name '-webkit-background-clip' }
        if ($clip -notmatch 'text') { continue }
        $bg = Get-DeclValue -Rule $r -Name 'background'
        if ([string]::IsNullOrWhiteSpace($bg)) { $bg = Get-DeclValue -Rule $r -Name 'background-image' }
        if ($bg -notmatch 'gradient') { continue }
        $locators += (New-Locator -Line $r.line -Selector $r.selector -Snippet $r.body -Message '渐变文字（background-clip: text + 渐变）— 美学提示 · 让位方向主变量')
    }
    return (New-CheckResult -Locators $locators)
}

# ---------------------------------------------------------------------------
# 规则清单（静态真相源，只读）
# ---------------------------------------------------------------------------
function Get-RulesetCandidates {
    param([string]$ProjectRoot, $PolicyCtx)
    $list = @()
    $recordRoot = [string]$PolicyCtx.record_root
    if (-not [string]::IsNullOrWhiteSpace($recordRoot)) { $list += (Join-Path $recordRoot 'mockup-rule-gate.json') }
    $scriptRepo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    foreach ($rel in @('rdd-ux\references\design-skills\mockup-rule-gate.json')) {
        $list += (Join-Path $ProjectRoot $rel)
        $list += (Join-Path $ProjectRoot ('.rdd\skills\' + $rel))
        $list += (Join-Path $ProjectRoot ('.agents\skills\' + $rel))
        $list += (Join-Path $scriptRepo $rel)
    }
    return @($list)
}

function Read-Ruleset {
    param([string]$ProjectRoot, $PolicyCtx, [string]$RulesPath)
    $path = $RulesPath
    if ([string]::IsNullOrWhiteSpace($path)) {
        foreach ($c in (Get-RulesetCandidates -ProjectRoot $ProjectRoot -PolicyCtx $PolicyCtx)) {
            if (Test-Path -LiteralPath $c -PathType Leaf) { $path = $c; break }
        }
    }
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw ('RULESET_MISSING: 规则清单未找到（mockup-rule-gate.json）；清单是维护期人工审阅产物，随 rdd-ux 分发')
    }
    $read = Read-JsonFileResult -Path $path
    if (-not $read.ok) { throw ('RULESET_INVALID: 规则清单不可解析 ' + $path + ' (' + $read.error + ')') }
    $raw = $read.value
    $schema = [string](Get-PropValue -Obj $raw -Names @('$schema', 'schema'))
    if ($schema -ne $script:RulesetSchema) { throw ('RULESET_INVALID: $schema 不符（期望 ' + $script:RulesetSchema + '，实际 ' + $schema + '）') }
    $rulesRaw = Get-PropValue -Obj $raw -Names @('rules')
    if ($null -eq $rulesRaw) { throw 'RULESET_INVALID: rules[] 为空' }
    $rules = @($rulesRaw)
    if ($rules.Count -eq 0) { throw 'RULESET_INVALID: rules[] 为空' }
    $normalized = @()
    $seen = @{}
    foreach ($r in $rules) {
        $id = [string](Get-PropValue -Obj $r -Names @('id'))
        $severity = [string](Get-PropValue -Obj $r -Names @('severity'))
        $check = [string](Get-PropValue -Obj $r -Names @('check'))
        if ([string]::IsNullOrWhiteSpace($id) -or [string]::IsNullOrWhiteSpace($check)) { throw 'RULESET_INVALID: 规则条目缺 id / check' }
        if ($severity -ne 'hard' -and $severity -ne 'soft') { throw ('RULESET_INVALID: ' + $id + ' severity 非法（期望 hard|soft）') }
        if ($seen.ContainsKey($id)) { throw ('RULESET_INVALID: 规则 id 重复 ' + $id) }
        $seen[$id] = $true
        $normalized += [ordered]@{
            id              = $id
            severity        = $severity
            impeccable_layer = [string](Get-PropValue -Obj $r -Names @('impeccable_layer'))
            check           = $check
            title           = [string](Get-PropValue -Obj $r -Names @('title'))
            text            = [string](Get-PropValue -Obj $r -Names @('text'))
            params          = (Get-PropValue -Obj $r -Names @('params'))
            source          = @(Get-PropValue -Obj $r -Names @('source'))
        }
    }
    return @{
        path    = $path
        id      = 'mockup-rule-gate'
        version = [string](Get-PropValue -Obj $raw -Names @('ruleset_version', 'version'))
        skill   = [string](Get-PropValue -Obj $raw -Names @('skill'))
        rules   = @($normalized)
    }
}

function Assert-RulesetSources {
    param($Ruleset, [string]$PolicyScript, [string]$ProjectRoot)
    $impeccableSources = @()
    foreach ($r in @($Ruleset.rules)) {
        foreach ($s in @($r.source)) {
            if ([string]$s -match '^impeccable/') { $impeccableSources += [string]$s }
        }
    }
    if ($impeccableSources.Count -eq 0) { return }
    $res = Invoke-PolicyCli -PolicyScript $PolicyScript -Root $ProjectRoot -Arguments @('Layers', '-Skill', 'impeccable', '-Usage', 'detect', '-Json')
    $known = @()
    if ($res.exit -eq 0 -and $null -ne $res.json) {
        foreach ($r in @($res.json.rules)) { $known += [string]$r.id }
    }
    $missing = @()
    foreach ($s in $impeccableSources) { if ($known -notcontains $s) { $missing += $s } }
    if ($missing.Count -gt 0) {
        throw ('RULESET_SOURCE_MISMATCH: 清单引用的 impeccable 规则在当前分层记录中不存在：' + (($missing | Select-Object -Unique) -join ', ') + '；Impeccable 升级后须人工重做分层并审阅清单（R11）')
    }
}

# ---------------------------------------------------------------------------
# 策略读侧（同伴 CLI，唯一读面）
# ---------------------------------------------------------------------------
function Invoke-PolicyCli {
    param([string]$PolicyScript, [string]$Root, [string[]]$Arguments)
    if (-not (Test-Path -LiteralPath $PolicyScript -PathType Leaf)) { return @{ exit = -1; json = $null; stdout = ''; stderr = ('missing: ' + $PolicyScript) } }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $PolicyScript + '"'
    foreach ($a in @($Arguments)) {
        if ([string]$a -match '\s') { $argLine += ' "' + [string]$a + '"' } else { $argLine += ' ' + [string]$a }
    }
    if (-not [string]::IsNullOrWhiteSpace($Root)) { $argLine += ' -Root "' + $Root + '"' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    $finished = $proc.WaitForExit(30000)
    if (-not $finished) { try { $proc.Kill() } catch { } }
    $json = $null
    if (-not [string]::IsNullOrWhiteSpace($out)) { try { $json = ($out | ConvertFrom-Json) } catch { } }
    return @{ exit = $(if ($finished) { $proc.ExitCode } else { -1 }); json = $json; stdout = $out; stderr = $err }
}

function Get-PolicyContext {
    param([string]$ProjectRoot, [string]$ExpectedState, [string]$PolicyScript)
    if (-not (Test-Path -LiteralPath $PolicyScript -PathType Leaf)) { throw ('POLICY_CLI_MISSING: 同伴策略 CLI 不可达 ' + $PolicyScript) }
    $res = Invoke-PolicyCli -PolicyScript $PolicyScript -Root $ProjectRoot -Arguments @('Resolve', '-Json')
    if ($res.exit -ne 0 -or $null -eq $res.json) {
        $missing = @(Get-PropValue -Obj $res.json -Names @('missing'))
        $detail = ($res.stderr + $res.stdout).Trim()
        if ($missing.Count -gt 0) { $detail = 'on 态必需 skill 缺失（Resolve 退出 2）' }
        throw ('POLICY_RESOLVE_FAILED: 策略解析失败（exit=' + $res.exit + '）：' + $detail)
    }
    $effective = Get-PropValue -Obj $res.json -Names @('effective')
    return @{
        state           = [string](Get-PropValue -Obj $res.json -Names @('state'))
        post_generation = [string](Get-PropValue -Obj $effective -Names @('post_generation'))
        source          = [string](Get-PropValue -Obj $effective -Names @('source'))
        rulesets        = (Get-PropValue -Obj $res.json -Names @('rulesets'))
        record_root     = [string](Get-PropValue -Obj $res.json -Names @('record_root'))
        extensions      = (Get-PropValue -Obj $res.json -Names @('extensions'))
        degraded        = [bool](Get-PropValue -Obj $res.json -Names @('degraded'))
        notice          = [string](Get-PropValue -Obj $res.json -Names @('notice'))
        expected        = $ExpectedState
    }
}

function Get-GateMode {
    param($PolicyCtx)
    if ($PolicyCtx.state -eq 'on') { return 'gate' }
    if ($PolicyCtx.state -ne 'off') { return 'skip' }
    $rg = Get-PropValue -Obj $PolicyCtx.extensions -Names @('rule_gate')
    $warn = Get-PropValue -Obj $rg -Names @('warn_when_off')
    if ($null -ne $warn -and -not [bool]$warn) { return 'skip' }
    return 'baseline'
}

function Get-PolicyBlock {
    param($PolicyCtx, [string]$Mode)
    $expected = [string]$PolicyCtx.expected
    $mismatch = $null
    if (-not [string]::IsNullOrWhiteSpace($expected) -and $expected -ne $PolicyCtx.state) {
        $mismatch = [ordered]@{ expected = $expected; actual = $PolicyCtx.state }
    }
    return [ordered]@{
        state           = $PolicyCtx.state
        mode            = $Mode
        post_generation = $PolicyCtx.post_generation
        source          = $PolicyCtx.source
        expected        = $(if ([string]::IsNullOrWhiteSpace($expected)) { $null } else { $expected })
        mismatch        = $mismatch
    }
}

function Get-SkillRuleset {
    param($PolicyCtx)
    $v = [string](Get-PropValue -Obj $PolicyCtx.rulesets -Names @('impeccable'))
    return $v
}

# ---------------------------------------------------------------------------
# 报告组装
# ---------------------------------------------------------------------------
function Get-Document {
    param([string]$Path)
    $text = Read-Utf8Text -Path $Path
    $starts = Get-LineStarts -Text $text
    $styles = @(Get-StyleBlocks -Text $text -Starts $starts)
    $rules = @()
    foreach ($s in $styles) { $rules += @(Get-CssRules -Content $s.content -StartIndex $s.startIndex -Starts $starts) }
    $tags = @(Get-MarkupTags -Text $text -Starts $starts)
    return @{
        text   = $text
        starts = $starts
        styles = $styles
        rules  = $rules
        tags   = $tags
        vars   = (Get-CustomProperties -Rules $rules)
    }
}

function New-RuleEntry {
    param($Rule, $Check, [string]$Mode)
    $result = [string]$Check.result
    $verdict = 'pass'
    if ($result -eq 'violation') {
        if ($Rule.severity -eq 'hard' -and $Mode -eq 'gate') { $verdict = 'reject' } else { $verdict = 'warn' }
    } elseif ($result -eq 'undetermined') { $verdict = 'undetermined' }
    elseif ($result -eq 'not_applicable') { $verdict = 'skip' }
    $locators = @($Check.locators)
    if ($verdict -ne 'pass' -and $locators.Count -eq 0) {
        $locators = @(New-Locator -Message ('规则 ' + $Rule.id + ' 无具体元素可定位'))
    }
    return [ordered]@{
        id              = $Rule.id
        severity        = $Rule.severity
        impeccable_layer = $Rule.impeccable_layer
        check           = $Rule.check
        verdict         = $verdict
        result          = $result
        title           = $Rule.title
        text            = $Rule.text
        locators        = @($locators)
    }
}

function Get-RulesForSkipped {
    param($Ruleset)
    $out = @()
    foreach ($Rule in @($Ruleset.rules)) {
        $out += [ordered]@{
            id              = $Rule.id
            severity        = $Rule.severity
            impeccable_layer = $Rule.impeccable_layer
            check           = $Rule.check
            verdict         = 'skip'
            result          = 'not_applicable'
            title           = $Rule.title
            text            = $Rule.text
            locators        = @(New-Locator -Message '规则子集对 image 素材不适用')
        }
    }
    return @($out)
}

function Invoke-RulesetChecks {
    param($Doc, $Ruleset, [string]$Mode)
    $out = @()
    foreach ($Rule in @($Ruleset.rules)) {
        $checker = $script:Checkers[$Rule.check]
        if ($null -eq $checker) { throw ('RULESET_INVALID: 未知检查器 ' + $Rule.check + '（规则 ' + $Rule.id + '）') }
        $res = & $checker -Doc $Doc -Params $Rule.params -Rule $Rule
        $out += (New-RuleEntry -Rule $Rule -Check $res -Mode $Mode)
    }
    return @($out)
}

function Get-ReportSummary {
    param($Rules)
    $s = [ordered]@{ pass = 0; warn = 0; reject = 0; skip = 0; total = @($Rules).Count; hard_violations = 0; soft_warnings = 0 }
    foreach ($r in @($Rules)) {
        if ($r.verdict -in @('pass', 'warn', 'reject', 'skip')) { $s[$r.verdict] = $s[$r.verdict] + 1 }
        if ($r.result -eq 'violation') {
            if ($r.severity -eq 'hard') { $s.hard_violations++ } else { $s.soft_warnings++ }
        }
    }
    return $s
}

function Get-OverallVerdict {
    param($Rules, $Summary)
    if ($Summary.reject -gt 0) { return 'reject' }
    foreach ($r in @($Rules)) { if ($r.verdict -eq 'warn' -or $r.verdict -eq 'undetermined') { return 'warn' } }
    return 'pass'
}

function Get-ViolationList {
    param($Rules)
    $hard = @()
    $soft = @()
    foreach ($r in @($Rules)) {
        if ($r.result -ne 'violation') { continue }
        $item = [ordered]@{
            id       = $r.id
            severity = $r.severity
            verdict  = $r.verdict
            message  = $r.title
            locators = @($r.locators)
        }
        if ($r.severity -eq 'hard') { $hard += $item } else { $soft += $item }
    }
    return @($hard + $soft)
}

function Get-RedoBrief {
    param($Violations)
    if (@($Violations).Count -eq 0) { return '' }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## 规则门违规清单（只修复以下条目，其余保持不变，覆盖同一文件）')
    foreach ($v in @($Violations)) {
        [void]$sb.AppendLine(('- [' + $v.id + '] ' + $v.message))
        foreach ($l in @($v.locators)) {
            $bit = @()
            if ($l.line) { $bit += ('行 ' + $l.line) }
            if ($l.selector) { $bit += ([string]$l.selector) }
            if ($l.message) { $bit += ([string]$l.message) }
            [void]$sb.AppendLine('    - ' + ($bit -join ' | '))
        }
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('修复后由 UX 重跑规则门（-Trigger auto_redo）；每稿自动重做上限 1 次。')
    return $sb.ToString()
}

function Get-HistoryState {
    param($Prev)
    $out = @{ auto_redo_count = 0; rounds = @(); resolution = $null; resolved_at = $null; note = '' }
    if (-not $Prev.exists) { return $out }
    $data = $Prev.data
    $count = Get-PropValue -Obj $data -Names @('auto_redo_count')
    if ($null -ne $count) { $out.auto_redo_count = [int]$count }
    $rounds = @(Get-PropValue -Obj $data -Names @('rounds'))
    if ($rounds.Count -gt 0) { $out.rounds = $rounds }
    $final = Get-PropValue -Obj $data -Names @('final')
    $out.resolution = Get-PropValue -Obj $final -Names @('resolution')
    $out.resolved_at = Get-PropValue -Obj $final -Names @('resolved_at')
    $out.note = [string](Get-PropValue -Obj $final -Names @('note'))
    return $out
}

function Test-FinalRoundSeen {
    param($Rounds)
    foreach ($r in @($Rounds)) {
        if ([string](Get-PropValue -Obj $r -Names @('trigger')) -eq 'final') { return $true }
    }
    return $false
}

# ---------------------------------------------------------------------------
# sidecar 持久化（原子覆写，rounds 只增不改）
# ---------------------------------------------------------------------------
function Get-SidecarPath {
    param([string]$DraftPath)
    $dir = Split-Path -Parent $DraftPath
    $leaf = Split-Path -Leaf $DraftPath
    return (Join-Path $dir ($leaf + '.gate.json'))
}

function Read-Sidecar {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @{ exists = $false; data = $null } }
    $read = Read-JsonFileResult -Path $Path
    if (-not $read.ok) { return @{ exists = $false; data = $null; error = $read.error } }
    return @{ exists = $true; data = $read.value }
}

function New-ReportSkeleton {
    param([string]$DraftPath, [string]$ProjectRoot, [string]$Mode, $PolicyCtx, $Ruleset, [string]$Medium)
    $file = Get-DisplayPath -Path $DraftPath -ProjectRoot $ProjectRoot
    return [ordered]@{
        '$schema'         = $script:ReportSchema
        gate_version      = $script:GateVersion
        file              = $file
        medium            = $Medium
        mode              = $Mode
        applicable        = $true
        not_applicable    = $null
        verdict           = 'pass'
        status            = 'pass'
        ruleset_version   = $Ruleset.version
        ruleset           = [ordered]@{ id = $Ruleset.id; version = $Ruleset.version }
        skill_ruleset     = (Get-SkillRuleset -PolicyCtx $PolicyCtx)
        policy            = (Get-PolicyBlock -PolicyCtx $PolicyCtx -Mode $Mode)
        rules             = @()
        violations        = @()
        summary           = (Get-ReportSummary -Rules @())
        redo              = [ordered]@{ max = $script:MaxAutoRedo; attempt = 0; payload = @() }
        escalate          = $false
        rounds            = @()
        auto_redo_count   = 0
        final             = [ordered]@{ verdict = 'pass'; resolution = $null; resolved_at = $null; note = '' }
        redo_brief        = ''
        generated_at      = (Get-IsoNow)
    }
}

# ---------------------------------------------------------------------------
# manifest gate 块写入（读 -> 改 -> 原子写回；其他键语义不动）
# ---------------------------------------------------------------------------
function Test-SameDraft {
    param([string]$ManifestDir, [string]$Src, [string]$DraftPath)
    if ([string]::IsNullOrWhiteSpace($Src)) { return $false }
    $candidates = @($Src, ($Src -replace '/', '\'))
    foreach ($c in $candidates) {
        $p = $c
        if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $ManifestDir $c }
        $full = [System.IO.Path]::GetFullPath($p)
        if ($full -eq [System.IO.Path]::GetFullPath($DraftPath)) { return $true }
    }
    return ((Split-Path -Leaf $Src) -eq (Split-Path -Leaf $DraftPath))
}

function Get-GateBlock {
    param($Report)
    $reportName = ((Split-Path -Leaf ([string]$Report.file)) + '.gate.json')
    return [ordered]@{
        verdict         = $Report.verdict
        resolution      = $Report.final.resolution
        ruleset_version = $Report.ruleset_version
        skill_ruleset   = $Report.skill_ruleset
        hard            = $Report.summary.hard_violations
        soft            = $Report.summary.soft_warnings
        report          = $reportName
    }
}

function Update-ManifestGate {
    param([string]$ManifestPath, [string]$DraftPath, $Report)
    $info = @{ ok = $false; matched = 0; notice = '' }
    if ([string]::IsNullOrWhiteSpace($ManifestPath)) { return $info }
    if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) { $info.notice = 'manifest 不存在：' + $ManifestPath; return $info }
    $read = Read-JsonFileResult -Path $ManifestPath
    if (-not $read.ok) { $info.notice = 'manifest 不可解析：' + $read.error; return $info }
    $data = $read.value
    $variants = @(Get-PropValue -Obj $data -Names @('variants'))
    if ($variants.Count -eq 0) { $info.notice = 'manifest 缺 variants[]'; return $info }
    $manifestDir = Split-Path -Parent ([System.IO.Path]::GetFullPath($ManifestPath))
    $block = Get-GateBlock -Report $Report
    $matched = 0
    foreach ($v in $variants) {
        $src = [string](Get-PropValue -Obj $v -Names @('src'))
        if (-not (Test-SameDraft -ManifestDir $manifestDir -Src $src -DraftPath $DraftPath)) { continue }
        if ($v -is [System.Collections.IDictionary]) { $v['gate'] = $block } else { $v | Add-Member -NotePropertyName 'gate' -NotePropertyValue $block -Force }
        $matched++
    }
    if ($matched -eq 0) { $info.notice = 'manifest 无匹配 variants[].src（未写入 gate 块）'; return $info }
    Write-JsonAtomic -Path $ManifestPath -Value $data
    return @{ ok = $true; matched = $matched; notice = '' }
}

# ---------------------------------------------------------------------------
# 单稿 / 批量判定
# ---------------------------------------------------------------------------
function Get-Medium {
    param([string]$DraftPath)
    $ext = [System.IO.Path]::GetExtension($DraftPath).ToLowerInvariant()
    if ($script:ImageExtensions -contains $ext) { return 'image' }
    return 'html'
}

function Complete-Report {
    param($Report, $Rules, $History, [string]$Mode, [string]$Trigger)
    $summary = Get-ReportSummary -Rules $Rules
    $verdict = Get-OverallVerdict -Rules $Rules -Summary $summary
    $violations = Get-ViolationList -Rules $Rules
    $Report.rules = @($Rules)
    $Report.summary = $summary
    $Report.verdict = $verdict
    $Report.violations = @($violations)
    $Report.auto_redo_count = $History.auto_redo_count
    $Report.redo = [ordered]@{ max = $script:MaxAutoRedo; attempt = $History.auto_redo_count; payload = @($violations) }
    $Report.redo_brief = $(if ($verdict -eq 'reject') { (Get-RedoBrief -Violations $violations) } else { '' })
    $Report.final = [ordered]@{
        verdict    = $verdict
        resolution = $History.resolution
        resolved_at = $History.resolved_at
        note       = $History.note
    }
    $resolved = -not [string]::IsNullOrWhiteSpace([string]$History.resolution)
    $Report.escalate = ($Mode -eq 'gate' -and $verdict -eq 'reject' -and $History.auto_redo_count -ge $script:MaxAutoRedo -and -not $resolved)
    $round = [ordered]@{
        round   = (@($History.rounds).Count + 1)
        trigger = $Trigger
        at      = (Get-IsoNow)
        verdict = $verdict
        rules   = @($Rules)
    }
    $Report.rounds = @(@($History.rounds) + @($round))
    if ($Report.applicable -eq $false) { $Report.status = 'not_applicable' }
    elseif ($verdict -eq 'reject') { $Report.status = 'reject' }
    elseif ($verdict -eq 'warn') { $Report.status = 'warn' }
    else { $Report.status = 'pass' }
    return $Report
}

function Invoke-CheckOne {
    param([string]$DraftPath, [string]$Mode, $Ruleset, $PolicyCtx, [string]$Trigger, [string]$ManifestPath, [string]$ProjectRoot)
    $full = [System.IO.Path]::GetFullPath($DraftPath)
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { throw ('USAGE_INPUT_MISSING: 稿不存在 ' + $DraftPath) }
    $medium = Get-Medium -DraftPath $full
    $sidecar = Get-SidecarPath -DraftPath $full
    $history = Get-HistoryState -Prev (Read-Sidecar -Path $sidecar)
    if ($Trigger -eq 'auto_redo') {
        if ($history.auto_redo_count -ge $script:MaxAutoRedo -or (Test-FinalRoundSeen -Rounds $history.rounds)) {
            throw 'AUTO_REDO_LIMIT: 自动重做已达上限（每稿 <= 1 次）；不得静默重试，须升级用户裁决（接受 / 手动修 / 放弃）'
        }
        $history.auto_redo_count = $history.auto_redo_count + 1
    }
    $report = New-ReportSkeleton -DraftPath $full -ProjectRoot $ProjectRoot -Mode $Mode -PolicyCtx $PolicyCtx -Ruleset $Ruleset -Medium $medium
    if ($medium -eq 'image') {
        $report.applicable = $false
        $report.not_applicable = '规则子集对 image 素材不适用'
        $report.verdict = 'pass'
        $rules = @(Get-RulesForSkipped -Ruleset $Ruleset)
    } else {
        $doc = Get-Document -Path $full
        $rules = @(Invoke-RulesetChecks -Doc $doc -Ruleset $Ruleset -Mode $Mode)
    }
    $report = Complete-Report -Report $report -Rules $rules -History $history -Mode $Mode -Trigger $Trigger
    if ($Mode -eq 'gate' -and -not [string]::IsNullOrWhiteSpace($ManifestPath)) {
        $report.manifest = Update-ManifestGate -ManifestPath $ManifestPath -DraftPath $full -Report $report
    }
    Write-JsonAtomic -Path $sidecar -Value $report
    return @{ report = $report; exit = $(if ($report.verdict -eq 'reject' -and $Mode -eq 'gate') { 3 } else { 0 }) }
}

function New-SkipPayload {
    param([string]$DraftPath, [string]$Reason, [string]$ProjectRoot)
    return [ordered]@{
        '$schema'      = $script:ReportSchema
        gate_version   = $script:GateVersion
        file           = (Get-DisplayPath -Path $DraftPath -ProjectRoot $ProjectRoot)
        status         = 'skipped'
        reason         = $Reason
        verdict        = 'skip'
        applicable     = $true
        generated_at   = (Get-IsoNow)
    }
}

# ---------------------------------------------------------------------------
# 输出
# ---------------------------------------------------------------------------
function Write-GateOutput {
    param($Value, [switch]$AsJson)
    if ($AsJson) { Write-Output ($Value | ConvertTo-Json -Depth 12); return }
    if ($null -eq $Value) { Write-Output ''; return }
    $status = Get-PropValue -Obj $Value -Names @('status', 'verdict')
    $file = [string](Get-PropValue -Obj $Value -Names @('file'))
    $summary = Get-PropValue -Obj $Value -Names @('summary')
    $line = '规则门 {0}: {1}' -f $file, $status
    if ($summary) { $line += (' (pass={0} warn={1} reject={2} skip={3})' -f $summary.pass, $summary.warn, $summary.reject, $summary.skip) }
    Write-Output $line
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
$script:Checkers = @{
    'placeholder-text'         = ${function:Test-PlaceholderText}
    'hover-state'              = ${function:Test-HoverState}
    'contrast-declared'        = ${function:Test-ContrastDeclared}
    'external-cdn'             = ${function:Test-ExternalCdn}
    'contrast-inherited'       = ${function:Test-ContrastInherited}
    'a11y-names'               = ${function:Test-A11yNames}
    'heading-order'            = ${function:Test-HeadingOrder}
    'reduced-motion'           = ${function:Test-ReducedMotion}
    'focus-indicator'          = ${function:Test-FocusIndicator}
    'typography-limits'        = ${function:Test-TypographyLimits}
    'token-usage'              = ${function:Test-TokenUsage}
    'aesthetic-gradient-text'  = ${function:Test-GradientText}
}

function Expand-FileList {
    param([string[]]$Values)
    $out = @()
    foreach ($v in @($Values)) {
        if ([string]::IsNullOrWhiteSpace($v)) { continue }
        foreach ($p in ($v -split '[;,]')) {
            if (-not [string]::IsNullOrWhiteSpace($p)) { $out += $p.Trim() }
        }
    }
    return @($out)
}

function Resolve-DraftPath {
    param([string]$BaseDir, [string]$Item)
    if ([System.IO.Path]::IsPathRooted($Item)) { return [System.IO.Path]::GetFullPath($Item) }
    return [System.IO.Path]::GetFullPath((Join-Path $BaseDir $Item))
}

try {
    $projectRoot = $(if (-not [string]::IsNullOrWhiteSpace($Root)) { Get-FullPath -Path $Root } else { Resolve-RepoRoot })
    $policyScript = Join-Path $PSScriptRoot 'ux-skill-policy.ps1'
    $policyCtx = Get-PolicyContext -ProjectRoot $projectRoot -ExpectedState $State -PolicyScript $policyScript
    $mode = Get-GateMode -PolicyCtx $policyCtx

    if ($Command -eq 'SetResolution') {
        if ([string]::IsNullOrWhiteSpace($Resolution)) { throw 'USAGE_RESOLUTION_MISSING: SetResolution 需要 -Resolution accepted|abandoned' }
        $draft = $Html
        if ([string]::IsNullOrWhiteSpace($draft) -and -not [string]::IsNullOrWhiteSpace($MockupsDir) -and -not [string]::IsNullOrWhiteSpace($File)) {
            $draft = Resolve-DraftPath -BaseDir $MockupsDir -Item $File
        }
        if ([string]::IsNullOrWhiteSpace($draft)) { throw 'USAGE_INPUT_MISSING: SetResolution 需要 -Html（或 -MockupsDir + -File）' }
        $draft = [System.IO.Path]::GetFullPath($draft)
        $sidecar = Get-SidecarPath -DraftPath $draft
        $prev = Read-Sidecar -Path $sidecar
        if (-not $prev.exists) { throw ('SIDECAR_MISSING: 稿旁无规则门 sidecar，无法写回裁决：' + $sidecar) }
        $report = $prev.data
        $final = [ordered]@{
            verdict     = [string](Get-PropValue -Obj (Get-PropValue -Obj $report -Names @('final')) -Names @('verdict'))
            resolution  = $Resolution
            resolved_at = (Get-IsoNow)
            note        = [string]$Note
        }
        $report | Add-Member -NotePropertyName 'final' -NotePropertyValue $final -Force
        if (-not [string]::IsNullOrWhiteSpace($Manifest)) {
            $report | Add-Member -NotePropertyName 'manifest' -NotePropertyValue (Update-ManifestGate -ManifestPath $Manifest -DraftPath $draft -Report $report) -Force
        }
        Write-JsonAtomic -Path $sidecar -Value $report
        Write-GateOutput -Value $report -AsJson:$Json
        exit 0
    }

    if ($mode -eq 'skip') {
        $reason = $(if ($policyCtx.state -eq 'uninitialized') { 'uninitialized' } else { 'warn_when_off' })
        $payload = New-SkipPayload -DraftPath $Html -Reason $reason -ProjectRoot $projectRoot
        Write-GateOutput -Value $payload -AsJson:$Json
        exit 0
    }

    $ruleset = Read-Ruleset -ProjectRoot $projectRoot -PolicyCtx $policyCtx -RulesPath ''
    Assert-RulesetSources -Ruleset $ruleset -PolicyScript $policyScript -ProjectRoot $projectRoot

    $batchFiles = Expand-FileList -Values $Files
    if (-not [string]::IsNullOrWhiteSpace($Html) -and ($batchFiles.Count -gt 0 -or -not [string]::IsNullOrWhiteSpace($MockupsDir))) {
        throw 'USAGE_MODE_CONFLICT: 单文件形态（-Html）与批量形态（-MockupsDir + -Files）不可同时使用'
    }
    if (-not [string]::IsNullOrWhiteSpace($Html)) {
        $result = Invoke-CheckOne -DraftPath (Get-FullPath -Path $Html) -Mode $mode -Ruleset $ruleset -PolicyCtx $policyCtx -Trigger $Trigger -ManifestPath $Manifest -ProjectRoot $projectRoot
        Write-GateOutput -Value $result.report -AsJson:$Json
        exit $result.exit
    }
    if ($batchFiles.Count -eq 0) { throw 'USAGE_INPUT_MISSING: 需要 -Html（单文件）或 -MockupsDir + -Files（批量）' }
    if ([string]::IsNullOrWhiteSpace($MockupsDir) -or -not (Test-Path -LiteralPath $MockupsDir -PathType Container)) {
        throw 'USAGE_INPUT_MISSING: 批量形态需要存在的 -MockupsDir'
    }
    $baselineExpanded = @(Expand-FileList -Values $BaselineFiles | ForEach-Object { (Resolve-DraftPath -BaseDir $MockupsDir -Item $_) })
    $reports = @()
    $exitCode = 0
    foreach ($item in $batchFiles) {
        $draft = Resolve-DraftPath -BaseDir $MockupsDir -Item $item
        $fileMode = $mode
        if ($baselineExpanded -contains $draft) { $fileMode = 'baseline' }
        $result = Invoke-CheckOne -DraftPath $draft -Mode $fileMode -Ruleset $ruleset -PolicyCtx $policyCtx -Trigger $Trigger -ManifestPath $Manifest -ProjectRoot $projectRoot
        $reports += $result.report
        if ($result.exit -gt $exitCode) { $exitCode = $result.exit }
    }
    $batchSummary = [ordered]@{ files = $reports.Count; reject = 0; warn = 0; pass = 0; skipped = 0 }
    foreach ($r in $reports) {
        if ($r.verdict -eq 'reject') { $batchSummary.reject++ }
        elseif ($r.verdict -eq 'warn') { $batchSummary.warn++ }
        else { $batchSummary.pass++ }
    }
    $payload = [ordered]@{ files = @($reports); summary = $batchSummary }
    Write-GateOutput -Value $payload -AsJson:$Json
    exit $exitCode
} catch {
    $message = $_.Exception.Message
    $payload = [ordered]@{ success = $false; error = $message; generated_at = (Get-IsoNow) }
    Write-GateOutput -Value $payload -AsJson:$true
    if ($message -match '^(RULESET_|POLICY_)') { exit 2 }
    exit 1
}