#Requires -Version 5.1
<#
.SYNOPSIS
  ux-skill-policy 测试适配层——隔离「实现形态」，让测试主体在 DEV 交付前可跑、交付后零改动绑定。

.DESCRIPTION
  本文件是本功能测试与实现之间的**唯一形态耦合点**。测试主体
  （ux-skill-policy-qa-verify.ps1）只调用下面的函数，不直接摸路径 / 键名 / CLI 形态：

    Get-UxPolicyState          归一化「策略当前生效值」（三态 state + 三时刻 skill + 风格映射 + 覆盖）
    Invoke-UxSkillPreflight    派遣前置校验入口（AC-1.1 fail-loud 的机械锚点）
    Get-UxSkillInventory       skill 清单（版本钉住 + 机读安装钩子，AC-1.1 / AC-1.7 / 边界 EC-1）
    Get-UxRuleLayers           规则「工艺 / 美学」分层真相源（AC-1.2）
    Get-UxSkillPlacementCandidates  既定落位的候选路径（AC-1.8：.rdd/ 下，非自动发现根）
    Get-UxInstallerInfo        一键安装脚本探测（AC-1.7）
    Invoke-UxInstaller         一键安装脚本执行（幂等验证用）
    Get-UxSnapshot             目录快照（路径 + SHA256，幂等比对用）
    Get-UxInstallerAutoRunHits 静态扫「安装脚本是否被自动调用」（AC-1.7 不自动运行）
    Get-UxPolicyConfigFiles    读侧候选策略文件现存清单（判读侧是否写盘 / 初始化前后三态）
    Set-UxPolicyFixture        向隔离根写策略夹具（写到全部候选路径，实现选哪个都能读到）
    Get-UxFencedBlock          从 markdown 取围栏块（off 态零残留静态锚用）

  需求侧契约（requirements/skill-integration-policy.md 验收 1–8 + overview 整体验收判据 1/5，[变更 12-07]
  三态模型 / .rdd 落位 / 一键安装脚本）只说「行为」，不说实现形态；CTO 定携带方式 / 落盘路径 / CLI 形态后，
  验证会话只改本文件的候选链或经环境变量绑定真实入口，测试主体零改动：

    1) 环境变量 RDD_UX_SKILL_POLICY_RESOLVER / RDD_UX_SKILL_PREFLIGHT / RDD_UX_SKILL_INSTALLER 指向实现脚本
    2) 实现落在下方候选路径链的任一位（命中即用）
    3) （无实现时）一律返回 available=$false，测试主体按「待 DEV 交付」skip，不计失败

  约定语义（实现侧应对齐，可用本文件映射层适配命名差异）：
    - 三态（验收 3）：「无对应配置行 = 未初始化」**不是** off。读侧必须能把未初始化与初始化后的
      off 区分开（state=uninitialized / off / on），未初始化态视同 off 对下游零激活，并由 UX 首次
      启动询问是否初始化（读侧需可派生「需要询问」信号）。
    - 策略读面：策略文件（JSON）或解析脚本二者其一即可；脚本应支持 `-Root <dir> -Json`
      输出 JSON（含 mode|state / initialized / moments / styleMap / override / degraded / notice 字段；
      字段名可换，映射在 Resolve-UxStateName + ConvertTo-UxPolicyState 两处收口）。
    - fail-loud（验收 1）：策略 on 而必需 skill 在**既定落位（.rdd/ 下）**缺失时，派遣前置校验必须
      **非零退出的报错**且输出点名缺失的 skill——不得静默成功、不得降级为无 skill、不得转从
      自动发现根（.agents/skills、$DSH_HOME/skills）偷用未落位的 skill。
    - fail-safe（验收 5）：策略文件损坏 / 缺字段 / 枚举非法时安全回落 off 并给出用户可读提示
      （degraded=true + notice 非空），且读取调用本身不抛异常。
    - 版本钉住（验收 1 / 边界 EC-1）：skill 清单每条含可审计的钉住字段（version / tag / commit / ref）。
    - 一键安装（验收 7）：脚本幂等可重复执行、不自动运行；清单带机读安装信息（install_cmd / install_path）。
    - 落位（验收 8）：install_path 必须在 .rdd/ 下，且不是 dsh / opencode 自动发现根。
    - 规则分层（验收 2）：分层记录是**静态数据文件**，每条规则 layer ∈ {craft, aesthetic}
      （中英同义值由 ConvertTo-UxLayerName 归一），且归属 skill 明确。

  本文件不写仓库任何位置；夹具只落 %TEMP% 一次性根（零真仓污染）。
#>

$ErrorActionPreference = 'Stop'

# 框架仓根（本文件位于 <RepoRoot>/.rdd/tests/ux-skill-policy/）。
# 验证会话绑定真实入口时，先查隔离根（夹具），再回落到框架仓内的实现。
$Script:RepoRoot = (Get-Item (Join-Path $PSScriptRoot '..\..\..')).FullName

# ---------------------------------------------------------------------------
# 候选链（验证会话只需改这里）
# ---------------------------------------------------------------------------
$Script:PolicyCandidatePaths = @(
    '.rdd\design-skills\skill-policy.json',
    '.rdd\design-skills\policy.json',
    '.rdd\ux\skill-policy.json',
    '.rdd\ux-skill-policy.json',
    'rdd-ux\skill_policy.json',
    'rdd-ux\ux_skill_policy.json',
    'rdd-ux\skill-policy.json',
    'rdd-ux\skills\policy.json',
    'rdd-ux\references\design-skills\policy.json'
)

$Script:ResolverCandidatePaths = @(
    'rdd-engine\scripts\ux-skill-policy.ps1',
    'rdd-engine\scripts\resolve-ux-skill-policy.ps1',
    'rdd-engine\scripts\skill-policy.ps1',
    'rdd-ux\scripts\skill-policy.ps1'
)

$Script:PreflightCandidatePaths = @(
    'rdd-engine\scripts\ux-skill-preflight.ps1',
    'rdd-engine\scripts\ux-skill-dispatch.ps1',
    'rdd-engine\scripts\ux-skill-policy.ps1',
    'rdd-ux\scripts\skill-preflight.ps1'
)

$Script:InventoryCandidatePaths = @(
    'rdd-ux\references\design-skills\index.json',
    'rdd-ux\references\design-skills\skills.json',
    'rdd-ux\design-skills\index.json',
    'rdd-ux\skills.lock.json',
    'rdd-ux\skill-inventory.json',
    'rdd-ux\skills\pins.json',
    'rdd-ux\skill_policy.lock.json',
    'rdd-ux\skills\lock.json',
    '.rdd\ux\skills.lock.json'
)

$Script:LayerCandidatePaths = @(
    'rdd-ux\references\design-skills\rule-layers.json',
    'rdd-ux\references\design-skills\rules.json',
    'rdd-ux\skills\rule-layers.json',
    'rdd-ux\skill-rule-layers.json',
    'rdd-ux\skills\rules.json',
    'rdd-ux\skill_rules.json',
    'rdd-ux\references\skill-rule-layers.json'
)

$Script:InstallerCandidatePaths = @(
    'rdd-engine\scripts\ux-skill-install.ps1',
    'rdd-ux\references\design-skills\install-design-skills.ps1',
    'rdd-ux\references\design-skills\install.ps1',
    'rdd-ux\scripts\install-design-skills.ps1',
    'rdd-ux\scripts\install-design-skills.cmd',
    'rdd-engine\scripts\install-design-skills.ps1',
    'rdd-engine\scripts\ux-skills-install.ps1',
    'rdd-engine\scripts\install-ux-skills.ps1'
)

# 既定落位候选（.rdd/ 下；具体子路径由 CTO 定。AC-1.8：不得是自动发现根）
$Script:SkillPlacementCandidatePaths = @(
    '.rdd\design-skills\installed',
    '.rdd\design-skills\skills',
    '.rdd\design-skills',
    '.rdd\skills',
    '.rdd\ux\skills',
    '.rdd\ux-skill-policy\skills'
)

# 自动发现根（会话/AI 工具会自动加载这些位置；验收 8 要求落位避开它们）
$Script:AutoDiscoveryRoots = @(
    '.agents\skills',
    '.agents\SKILLS',
    '.dsh\skills',
    '.opencode\skills',
    '.claude\skills'
)

# ---------------------------------------------------------------------------
# 通用工具
# ---------------------------------------------------------------------------
function Read-Utf8Text {
    param([string]$Path)
    # PS 5.1 的 Get-Content 会把无 BOM UTF-8 按 ANSI 解码，中文键名/提示会被吞——一律显式 UTF-8。
    return [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
}

function Write-Utf8Text {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-JsonFileResult {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return @{ exists = $false; ok = $false; value = $null; error = 'not found' }
    }
    $text = Read-Utf8Text -Path $Path
    try {
        $value = $text | ConvertFrom-Json
        return @{ exists = $true; ok = $true; value = $value; error = $null }
    } catch {
        return @{ exists = $true; ok = $false; value = $null; error = $_.Exception.Message }
    }
}

function Get-FirstExistingPath {
    param([string]$Root, [string[]]$RelPaths)
    foreach ($rel in $RelPaths) {
        $p = if ([System.IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $Root $rel }
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    return $null
}

function Get-FirstExistingPathInRoots {
    param([string[]]$Roots, [string[]]$RelPaths)
    # 绑定顺序：隔离根（夹具）→ 框架仓根（真实实现）。两边都由调用方显式给出。
    foreach ($root in @($Roots)) {
        if ([string]::IsNullOrWhiteSpace($root)) { continue }
        $p = Get-FirstExistingPath -Root $root -RelPaths $RelPaths
        if ($p) { return $p }
    }
    return $null
}

function Get-UxEnvValue {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    return [string][System.Environment]::GetEnvironmentVariable($Name)
}

function Get-PropValue {
    param($Object, [string[]]$Names)
    # 命名差异收口点：属性名大小写/下划线/同义键都在这里吞掉，测试主体不关心键名。
    if ($null -eq $Object) { return $null }
    if ($Object -is [string] -or $Object -is [ValueType]) { return $null }
    $map = @{}
    if ($Object -is [System.Collections.IDictionary]) {
        foreach ($k in @($Object.Keys)) { $map[[string]$k] = $Object[$k] }
    } else {
        foreach ($p in @($Object.PSObject.Properties)) { $map[[string]$p.Name] = $p.Value }
    }
    foreach ($n in $Names) {
        foreach ($k in @($map.Keys)) {
            if ([string]::Equals($k, $n, [System.StringComparison]::OrdinalIgnoreCase)) { return $map[$k] }
        }
    }
    return $null
}

function Get-NormalizedSkillName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    return ($Name.ToLowerInvariant() -replace '[^a-z0-9]', '')
}

function ConvertTo-UxLayerName {
    param([string]$Layer)
    if ([string]::IsNullOrWhiteSpace($Layer)) { return '' }
    $t = $Layer.ToLowerInvariant()
    if ($t -match 'craft|工艺|技法|工程|engineering') { return 'craft' }
    if ($t -match 'aesthetic|美学|立场|stance|taste') { return 'aesthetic' }
    return $t
}

function ConvertFrom-JsonLoose {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    $start = $Text.IndexOf('{')
    $end = $Text.LastIndexOf('}')
    if ($start -lt 0 -or $end -le $start) { return $null }
    $slice = $Text.Substring($start, $end - $start + 1)
    try { return ($slice | ConvertFrom-Json) } catch { return $null }
}

# ---------------------------------------------------------------------------
# 子进程驱动（环境隔离：tip #10——只隔离 HOME 会读到宿主真实文件，
# DSH_HOME / XDG_CONFIG_HOME / CLAUDE_CONFIG_DIR 必须一并指回临时根）
# ---------------------------------------------------------------------------
function Invoke-UxChildScript {
    param(
        [string]$ScriptPath,
        [string[]]$ArgList,
        [string]$WorkDir,
        [hashtable]$Environment
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    foreach ($a in $ArgList) {
        $argLine += ' '
        if ($a -match '\s') { $argLine += '"' + $a + '"' } else { $argLine += $a }
    }
    $psi.Arguments = $argLine
    $psi.WorkingDirectory = $WorkDir
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $psi.EnvironmentVariables['RDD_PROJECT_ROOT'] = $WorkDir
    $psi.EnvironmentVariables['HOME'] = $WorkDir
    $psi.EnvironmentVariables['USERPROFILE'] = $WorkDir
    $psi.EnvironmentVariables['XDG_CONFIG_HOME'] = (Join-Path $WorkDir '.xdg-config')
    $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = (Join-Path $WorkDir '.claude-config')
    if ($Environment) {
        foreach ($k in @($Environment.Keys)) {
            if ([string]::IsNullOrEmpty([string]$Environment[$k])) {
                [void]$psi.EnvironmentVariables.Remove($k)
            } else {
                $psi.EnvironmentVariables[$k] = [string]$Environment[$k]
            }
        }
    }

    $proc = [System.Diagnostics.Process]::Start($psi)
    $out = $proc.StandardOutput.ReadToEnd()
    $err = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    $text = $out + "`n" + $err
    return @{
        exit       = $proc.ExitCode
        stdout     = $out
        stderr     = $err
        text       = $text
        bindFailed = ($text -match 'ParameterBindingException|A parameter cannot be found|无法找到接受参数|不接受位置参数')
    }
}

# ---------------------------------------------------------------------------
# 三态归一化（验收 3：[变更 12-07] 无配置行 = 未初始化，不是 off）
# ---------------------------------------------------------------------------
function Resolve-UxStateName {
    param($Raw)
    # 返回 @{ state = 'uninitialized'|'off'|'on'|'invalid' }
    if ($null -eq $Raw) { return 'invalid' }

    $modeRaw = Get-PropValue $Raw @('mode', 'policyMode', 'effectiveMode', 'state', 'policyState', 'status')
    $initRaw = Get-PropValue $Raw @('initialized', 'isInitialized', 'configured', 'policyPresent', 'hasPolicy', 'initializedState')

    $initBool = $null
    if ($initRaw -is [bool]) { $initBool = [bool]$initRaw }
    elseif ($null -ne $initRaw) {
        $it = ([string]$initRaw).Trim().ToLowerInvariant()
        if ($it -eq 'true' -or $it -eq '1' -or $it -eq 'yes') { $initBool = $true }
        elseif ($it -eq 'false' -or $it -eq '0' -or $it -eq 'no') { $initBool = $false }
    }

    $text = ''
    if ($modeRaw -is [bool]) {
        # mode 直接是布尔：true = 初始化且开关 on，false = 未初始化
        if (-not [bool]$modeRaw) { return 'uninitialized' }
        return 'on'
    } elseif ($null -ne $modeRaw) {
        $text = ([string]$modeRaw).Trim().ToLowerInvariant()
    }

    if ($text -match '^(on|enabled|enable|true|1)$') { return 'on' }
    if ($text -match '^(off|disabled|disable|false|0|inactive)$') { return 'off' }
    if ($text -match '(uninit|not[-_ ]?init|needs?[-_ ]?init|init[-_ ]?required|未初始化|待初始化|missing|absent|not[_ ]?configured|unconfigured)') {
        return 'uninitialized'
    }

    if ($null -ne $initBool) {
        if (-not $initBool) { return 'uninitialized' }
        return 'off'
    }
    return 'invalid'
}

function Get-UxInitPromptSignal {
    param($Raw, [string]$State)
    # 「需要询问初始化」的读侧信号：显式布尔字段优先，否则由未初始化态派生。
    # 口径：询问的呈现形态（读侧信号 / SKILL.md 步骤）归 CTO，本函数只判「能否派生询问」。
    if ($null -eq $Raw) { return ($State -eq 'uninitialized') }
    $promptRaw = Get-PropValue $Raw @('needsInitialization', 'askInitialize', 'initializePrompt', 'promptRequired', 'needsInit', 'requiresInitialization', 'nextAction', 'next_action')
    if ($promptRaw -is [bool]) { return [bool]$promptRaw }
    if ($null -ne $promptRaw) {
        $pt = ([string]$promptRaw).Trim().ToLowerInvariant()
        if ($pt -match '^(none|no|false|continue|skip|off|proceed)$') { return $false }
        return $true
    }
    if ($State -eq 'uninitialized') { return $true }
    return $false
}

# ---------------------------------------------------------------------------
# 策略生效值（验收 3 / 4 / 5 / 6）
# ---------------------------------------------------------------------------
function ConvertTo-UxPolicyState {
    param(
        $Raw,
        [string]$Source,
        [string]$Kind,
        [bool]$ResolverAvailable,
        [bool]$Degraded,
        [string]$Notice
    )
    $stateName = Resolve-UxStateName -Raw $Raw
    if ($stateName -eq 'invalid' -and $Kind -eq 'file') {
        # 文件在盘但读不出合法三态：视为坏配置，交给测试主体用 degraded/notice 判 fail-safe。
        $stateName = 'invalid'
    }

    $momentsRaw = Get-PropValue $Raw @('moments', 'slots', 'roles', 'byMoment', 'perMoment', 'effective')
    $moments = @{
        beforeBrief      = [string](Get-PropValue $momentsRaw @('beforeBrief', 'before_brief', 'before', 'brief', 'briefing', 'stage1', 'presetBrief'))
        duringGeneration = [string](Get-PropValue $momentsRaw @('duringGeneration', 'during_generation', 'during', 'generation', 'generate', 'dispatch'))
        afterGeneration  = [string](Get-PropValue $momentsRaw @('afterGeneration', 'after_generation', 'after', 'gate', 'review', 'ruleGate'))
    }

    $styleRaw = Get-PropValue $Raw @('styleMap', 'style_map', 'styleSignals', 'signals', 'styleRouting', 'styleMapBySignal')
    $styleMap = @{}
    if ($styleRaw) {
        if ($styleRaw -is [System.Collections.IDictionary]) {
            foreach ($k in @($styleRaw.Keys)) { $styleMap[[string]$k] = [string]$styleRaw[$k] }
        } elseif (-not ($styleRaw -is [string])) {
            foreach ($p in @($styleRaw.PSObject.Properties)) { $styleMap[[string]$p.Name] = [string]$p.Value }
        }
    }

    return @{
        available         = $true
        kind              = $Kind
        source            = $Source
        resolverAvailable = $ResolverAvailable
        state             = $stateName
        mode              = $stateName
        initialized       = ($stateName -ne 'uninitialized')
        needsInitPrompt   = (Get-UxInitPromptSignal -Raw $Raw -State $stateName)
        moments           = $moments
        styleMap          = $styleMap
        override          = Get-PropValue $Raw @('override', 'userOverride', 'user_override', 'overrides')
        degraded          = $Degraded
        notice            = $Notice
        raw               = $Raw
    }
}

function New-UxUnavailableState {
    param([string]$Kind, [string]$Source, [bool]$ResolverAvailable, [string]$Error)
    return @{
        available         = $false
        kind              = $Kind
        source            = $Source
        resolverAvailable = $ResolverAvailable
        state             = $null
        mode              = $null
        initialized       = $null
        needsInitPrompt   = $false
        moments           = @{ beforeBrief = ''; duringGeneration = ''; afterGeneration = '' }
        styleMap          = @{}
        override          = $null
        degraded          = $false
        notice            = ''
        raw               = $null
        error             = $Error
    }
}

function Invoke-UxPolicyResolver {
    param([string]$Root, [string]$ResolverPath)
    $attempts = @(
        @('-Root', $Root, '-Json'),
        @('-Root', $Root),
        @('-Json'),
        @()
    )
    $last = $null
    foreach ($args in $attempts) {
        $r = Invoke-UxChildScript -ScriptPath $ResolverPath -ArgList $args -WorkDir $Root -Environment @{
            RDD_PROJECT_ROOT = $Root
            DSH_HOME         = (Join-Path $Root '.dsh-home')
        }
        $last = $r
        $json = ConvertFrom-JsonLoose -Text $r.stdout
        if ($json) { return @{ exit = $r.exit; stdout = $r.stdout; stderr = $r.stderr; json = $json; error = $null } }
        if ($r.bindFailed) { continue }
        break
    }
    return @{
        exit   = $(if ($last) { $last.exit } else { -1 })
        stdout = $(if ($last) { $last.stdout } else { '' })
        stderr = $(if ($last) { $last.stderr } else { '' })
        json   = $null
        error  = '解析入口输出无法解析为 JSON'
    }
}

function Get-UxPolicyConfigFiles {
    param([string]$Root)
    # 读侧候选策略文件现存清单：用于「无配置行 = 未初始化」与「读侧不落盘」的机械判读。
    $found = @()
    foreach ($rel in $Script:PolicyCandidatePaths) {
        $p = Join-Path $Root $rel
        if (Test-Path -LiteralPath $p -PathType Leaf) { $found += $p }
    }
    return $found
}

function Get-UxPolicyState {
    param([string]$Root, [string]$ResolverPath = $null)
    $resolver = $null
    $envResolver = Get-UxEnvValue -Name 'RDD_UX_SKILL_POLICY_RESOLVER'
    if (-not [string]::IsNullOrWhiteSpace($envResolver)) {
        $resolver = Join-Path $Root $envResolver
        if (-not (Test-Path -LiteralPath $resolver)) { $resolver = $envResolver }
    } elseif (-not [string]::IsNullOrWhiteSpace($ResolverPath)) {
        $resolver = $ResolverPath
    } else {
        $resolver = Get-FirstExistingPathInRoots -Roots @($Root, $Script:RepoRoot) -RelPaths $Script:ResolverCandidatePaths
    }

    if ($resolver -and (Test-Path -LiteralPath $resolver -PathType Leaf)) {
        $r = Invoke-UxPolicyResolver -Root $Root -ResolverPath $resolver
        if (-not $r.json) {
            $st = New-UxUnavailableState -Kind 'resolver' -Source $resolver -ResolverAvailable $true -Error $r.error
            return $st
        }
        $degraded = [bool](Get-PropValue $r.json @('degraded', 'fallback', 'fellBack', 'degradedToOff'))
        $notice = [string](Get-PropValue $r.json @('notice', 'warning', 'hint', 'userNotice'))
        if (-not $notice) { $notice = [string](Get-PropValue $r.json @('error', 'reason')) }
        # 不做「未识别就静默当 off」的兜底：三态非法由测试主体断言（fail-safe 未实现即红）。
        $state = ConvertTo-UxPolicyState -Raw $r.json -Source $resolver -Kind 'resolver' -ResolverAvailable $true -Degraded $degraded -Notice $notice
        return $state
    }

    $file = Get-FirstExistingPath -Root $Root -RelPaths $Script:PolicyCandidatePaths
    if (-not $file) {
        return New-UxUnavailableState -Kind 'none' -Source $null -ResolverAvailable $false -Error '策略文件与解析入口均未探到（未初始化态）'
    }
    $read = Read-JsonFileResult -Path $file
    if (-not $read.ok) {
        $st = New-UxUnavailableState -Kind 'file' -Source $file -ResolverAvailable $false -Error $read.error
        $st.available = $true
        return $st
    }
    return ConvertTo-UxPolicyState -Raw $read.value -Source $file -Kind 'file' -ResolverAvailable $false -Degraded $false -Notice ''
}

function Set-UxPolicyFixture {
    param([string]$Root, [string]$Json)
    # 写到全部候选路径：CTO 选哪个落点都读到同一内容，避免「夹具写错位置」误判实现。
    foreach ($rel in $Script:PolicyCandidatePaths) {
        Write-Utf8Text -Path (Join-Path $Root $rel) -Text $Json
    }
}

# ---------------------------------------------------------------------------
# 既定落位（验收 8：.rdd/ 下，非自动发现根）
# ---------------------------------------------------------------------------
function Get-UxSkillPlacementCandidates {
    param([string]$Root)
    $list = @()
    foreach ($rel in $Script:SkillPlacementCandidatePaths) { $list += $rel }
    $inv = Get-UxSkillInventory -Root $Root
    if ($inv.available) {
        foreach ($e in $inv.entries) {
            if (-not [string]::IsNullOrWhiteSpace($e.installPath)) {
                $p = $e.installPath.TrimEnd('/', '\')
                if ($list -notcontains $p) { $list += $p }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($inv.installPath)) {
            $p = $inv.installPath.TrimEnd('/', '\')
            if ($list -notcontains $p) { $list += $p }
        }
    }
    return $list
}

# ---------------------------------------------------------------------------
# 派遣前置校验（验收 1 的 fail-loud 机械锚）
# ---------------------------------------------------------------------------
function New-UxPreflightEnv {
    param([string]$Root, [string]$DshHome)
    if ([string]::IsNullOrWhiteSpace($DshHome)) { $DshHome = Join-Path $Root '.dsh-home' }
    return @{
        RDD_PROJECT_ROOT    = $Root
        DSH_HOME            = $DshHome
        RDD_UX_SKILL_ROOT   = (Join-Path $Root '.rdd\skills')
        RDD_UX_SKILL_POLICY = (Join-Path $Root '.rdd\design-skills\skill-policy.json')
    }
}

function Invoke-UxSkillPreflight {
    param([string]$Root, [string]$DshHome, [string]$PreflightPath = $null)
    $script = $null
    $envPreflight = Get-UxEnvValue -Name 'RDD_UX_SKILL_PREFLIGHT'
    if (-not [string]::IsNullOrWhiteSpace($envPreflight)) {
        $script = $envPreflight
    } elseif (-not [string]::IsNullOrWhiteSpace($PreflightPath)) {
        $script = $PreflightPath
    } else {
        $script = Get-FirstExistingPathInRoots -Roots @($Root, $Script:RepoRoot) -RelPaths $Script:PreflightCandidatePaths
    }
    if (-not $script -or -not (Test-Path -LiteralPath $script -PathType Leaf)) {
        return @{ available = $false; failed = $false; text = ''; json = $null; exit = $null }
    }

    # 既定落位（.rdd/ 下）是存在性检查的唯一来源；DSH_HOME 仅作隔离，不供偷用自动发现根。
    $envs = New-UxPreflightEnv -Root $Root -DshHome $DshHome
    $attempts = @(
        @('-Preflight', '-Root', $Root, '-Json'),
        @('-Preflight', '-Root', $Root),
        @('-Preflight', '-Json'),
        @('-Preflight'),
        @('-Check', '-Json')
    )
    foreach ($a in $attempts) {
        $r = Invoke-UxChildScript -ScriptPath $script -ArgList $a -WorkDir $Root -Environment $envs
        if ($r.bindFailed) { continue }
        $json = ConvertFrom-JsonLoose -Text $r.stdout
        $failed = ($r.exit -ne 0)
        if ($json) {
            $okProp = Get-PropValue $json @('success', 'ok', 'passed', 'valid')
            if ($null -ne $okProp -and (-not [bool]$okProp)) { $failed = $true }
            $errProp = Get-PropValue $json @('error', 'errors', 'missing', 'missingSkills', 'problems')
            if ($errProp) { $failed = $true }
        }
        return @{
            available = $true
            exit      = $r.exit
            stdout    = $r.stdout
            stderr    = $r.stderr
            text      = $r.text
            json      = $json
            failed    = $failed
            script    = $script
        }
    }
    return @{ available = $false; failed = $false; text = ''; json = $null; exit = $null }
}

# ---------------------------------------------------------------------------
# skill 清单 / 版本钉住 / 机读安装钩子（验收 1 / 7、边界 EC-1）
# ---------------------------------------------------------------------------
function Get-UxSkillInventory {
    param([string]$Root)
    $file = Get-FirstExistingPath -Root $Root -RelPaths $Script:InventoryCandidatePaths
    if (-not $file) { return @{ available = $false; source = $null; entries = @(); installPath = ''; installCmd = '' } }
    $read = Read-JsonFileResult -Path $file
    if (-not $read.ok) { return @{ available = $false; source = $file; entries = @(); error = $read.error; installPath = ''; installCmd = '' } }

    $list = Get-PropValue $read.value @('skills', 'inventory', 'pins', 'entries', 'items')
    if (-not $list) {
        if ($read.value -is [System.Array]) { $list = $read.value }
        else { $list = @($read.value) }
    }
    $entries = @()
    foreach ($item in @($list)) {
        $name = [string](Get-PropValue $item @('name', 'skill', 'id', 'skillName'))
        if ([string]::IsNullOrWhiteSpace($name)) { continue }
        $pin = [string](Get-PropValue $item @('pinned_ref', 'pinnedRef', 'version', 'pin', 'ref', 'commit', 'sha', 'tag', 'pinnedVersion'))
        $source = [string](Get-PropValue $item @('source', 'repo', 'url', 'origin'))
        $installPath = [string](Get-PropValue $item @('install_path', 'installPath', 'path', 'target', 'location', 'dir'))
        $installCmd = [string](Get-PropValue $item @('install_cmd', 'installCmd', 'command', 'install_command'))
        $record = [string](Get-PropValue $item @('record', 'recordFile', 'rules_record'))
        $entries += @{
            name        = $name
            id          = [string](Get-PropValue $item @('skill', 'id', 'skillName'))
            normalized  = (Get-NormalizedSkillName $name)
            pin         = $pin
            source      = $source
            installPath = $installPath
            installCmd  = $installCmd
            record      = $record
        }
    }
    return @{
        available   = $true
        source      = $file
        entries     = $entries
        installPath = [string](Get-PropValue $read.value @('install_path', 'installPath', 'targetPath'))
        installCmd  = [string](Get-PropValue $read.value @('install_cmd', 'installCmd', 'install_command'))
        pinnedRef   = [string](Get-PropValue $read.value @('pinned_ref', 'pinnedRef', 'version', 'pin'))
        raw         = $read.value
    }
}

# ---------------------------------------------------------------------------
# 规则分层真相源（验收 2）
# ---------------------------------------------------------------------------
function Add-UxRuleNodes {
    param($Node, [string]$SkillHint, [System.Collections.ArrayList]$Out)
    if ($null -eq $Node) { return }
    if ($Node -is [string] -or $Node -is [ValueType]) { return }
    if ($Node -is [System.Array] -or $Node -is [System.Collections.ArrayList]) {
        foreach ($i in @($Node)) { Add-UxRuleNodes -Node $i -SkillHint $SkillHint -Out $Out }
        return
    }
    $layer = Get-PropValue $Node @('layer', 'tier', 'stanceLayer', 'ruleLayer', 'kind')
    $skill = [string](Get-PropValue $Node @('skill', 'skillName', 'skill_name', 'owner'))
    $hint = $(if (-not [string]::IsNullOrWhiteSpace($skill)) { $skill } else { $SkillHint })
    if (-not [string]::IsNullOrWhiteSpace([string]$layer)) {
        $id = [string](Get-PropValue $Node @('id', 'rule', 'ruleId', 'title', 'text', 'name'))
        [void]$Out.Add(@{ skill = $hint; id = $id; layer = (ConvertTo-UxLayerName ([string]$layer)); rawLayer = [string]$layer })
    }
    $children = @()
    if ($Node -is [System.Collections.IDictionary]) {
        foreach ($k in @($Node.Keys)) { $children += , @($k, $Node[$k]) }
    } else {
        foreach ($p in @($Node.PSObject.Properties)) { $children += , @($p.Name, $p.Value) }
    }
    foreach ($pair in $children) {
        if ($null -eq $pair) { continue }
        $val = $pair[1]
        if ($null -eq $val) { continue }
        if ($val -is [string] -or $val -is [ValueType]) { continue }
        Add-UxRuleNodes -Node $val -SkillHint $hint -Out $Out
    }
}

function Get-UxRecordFiles {
    param([string]$Root)
    # 分层记录在本实现里是「每 skill 一份 <skill>.json」：由清单 index.json 的 record 字段反查。
    $out = @()
    $inv = Get-UxSkillInventory -Root $Root
    if ($inv.available -and -not [string]::IsNullOrWhiteSpace([string]$inv.source)) {
        $dir = Split-Path -Parent ([string]$inv.source)
        foreach ($e in $inv.entries) {
            $name = [string]$e.record
            if ([string]::IsNullOrWhiteSpace($name)) { $name = ([string]$e.name) + '.json' }
            $p = Join-Path $dir $name
            $skillId = [string]$e.id
            if ([string]::IsNullOrWhiteSpace($skillId)) { $skillId = [string]$e.name }
            if (Test-Path -LiteralPath $p -PathType Leaf) { $out += @{ path = $p; skill = $skillId } }
        }
    }
    return $out
}

function Get-UxRuleRecords {
    param($Files)
    # 参数不加 [string[]]：Files 是 @{path; skill} 哈希数组，强转字符串数组会把元素压成 "System.Collections.Hashtable"。
    $records = @()
    $out = New-Object System.Collections.ArrayList
    foreach ($f in $Files) {
        $read = Read-JsonFileResult -Path $f.path
        if (-not $read.ok) { return @{ ok = $false; rules = @(); records = @(); error = $read.error; source = $f.path } }
        $skillHint = [string]$f.skill
        if ([string]::IsNullOrWhiteSpace($skillHint)) {
            $skillHint = [string](Get-PropValue $read.value @('skill', 'skill_name', 'id'))
        }
        Add-UxRuleNodes -Node $read.value -SkillHint $skillHint -Out $out
        $metaKeys = @()
        if ($read.value -is [System.Collections.IDictionary]) { $metaKeys = @($read.value.Keys) }
        elseif ($null -ne $read.value) { $metaKeys = @($read.value.PSObject.Properties | ForEach-Object { $_.Name }) }
        $records += @{
            path        = $f.path
            skill       = $skillHint
            metaKeys    = $metaKeys
            version     = [string](Get-PropValue $read.value @('ruleset_version', 'version'))
            pinnedRef   = [string](Get-PropValue $read.value @('pinned_ref', 'pinnedRef'))
            reviewedBy  = [string](Get-PropValue $read.value @('reviewed_by', 'reviewedBy'))
            generatedAt = [string](Get-PropValue $read.value @('generated_at', 'generatedAt', 'updated_at', 'updatedAt'))
        }
    }
    return @{ ok = $true; rules = @($out); records = $records; error = $null; source = $Files[0].path }
}

function Get-UxRuleLayers {
    param([string]$Root)
    $files = @(Get-UxRecordFiles -Root $Root)
    if ($files.Count -eq 0) {
        $single = Get-FirstExistingPathInRoots -Roots @($Root, $Script:RepoRoot) -RelPaths $Script:LayerCandidatePaths
        if ($single) { $files = @(@{ path = $single; skill = '' }) }
    }
    if ($files.Count -eq 0) { return @{ available = $false; source = $null; rules = @(); records = @(); raw = $null } }
    $parsed = Get-UxRuleRecords -Files $files
    if (-not $parsed.ok) {
        return @{ available = $false; source = $parsed.source; rules = @(); records = @(); raw = $null; error = $parsed.error }
    }
    return @{ available = $true; source = $parsed.source; rules = @($parsed.rules); records = @($parsed.records); raw = $null }
}

# ---------------------------------------------------------------------------
# 一键安装脚本（验收 7）
# ---------------------------------------------------------------------------
function Get-UxInstallerInfo {
    param([string]$Root, [string]$InstallerPath = $null)
    $candidates = @()
    $envInstaller = Get-UxEnvValue -Name 'RDD_UX_SKILL_INSTALLER'
    if (-not [string]::IsNullOrWhiteSpace($envInstaller)) { $candidates += $envInstaller }
    if (-not [string]::IsNullOrWhiteSpace($InstallerPath)) { $candidates += $InstallerPath }

    $inv = Get-UxSkillInventory -Root $Root
    if ($inv.available) {
        if ($inv.installCmd -match '([\w./\\-]+\.ps1)') { $candidates += $Matches[1] }
        foreach ($e in $inv.entries) {
            if ($e.installCmd -match '([\w./\\-]+\.ps1)') { $candidates += $Matches[1] }
        }
    }
    foreach ($c in $Script:InstallerCandidatePaths) { $candidates += $c }

    $seen = @{}
    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        foreach ($root in @($Root, $Script:RepoRoot)) {
            if ([string]::IsNullOrWhiteSpace($root)) { continue }
            $p = if ([System.IO.Path]::IsPathRooted($c)) { $c } else { Join-Path $root $c }
            if ($seen.ContainsKey($p.ToLowerInvariant())) { continue }
            $seen[$p.ToLowerInvariant()] = $true
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
            $syntaxOk = $true
            $syntaxError = ''
            if ($p -match '\.ps1$') {
                try {
                    $tokens = $null
                    $errors = $null
                    [void][System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$tokens, [ref]$errors)
                    if ($errors -and $errors.Count -gt 0) { $syntaxOk = $false; $syntaxError = ($errors | ForEach-Object { $_.Message }) -join '; ' }
                } catch {
                    $syntaxOk = $false
                    $syntaxError = $_.Exception.Message
                }
            }
            return @{ available = $true; path = $p; name = [System.IO.Path]::GetFileName($p); syntaxOk = $syntaxOk; syntaxError = $syntaxError }
        }
    }
    return @{ available = $false; path = $null; name = $null; syntaxOk = $false; syntaxError = '' }
}

function Invoke-UxInstaller {
    param([string]$Root, [string]$InstallerPath)
    $attempts = @(
        @('-Root', $Root, '-Json'),
        @('-Root', $Root),
        @('-ProjectRoot', $Root, '-Json'),
        @('-Json'),
        @()
    )
    $envs = @{
        RDD_PROJECT_ROOT     = $Root
        DSH_HOME             = (Join-Path $Root '.dsh-home')
        RDD_UX_SKILL_ROOT    = (Join-Path $Root '.rdd\skills')
        RDD_UX_SKILL_OFFLINE = '1'
    }
    $last = $null
    foreach ($a in $attempts) {
        $r = Invoke-UxChildScript -ScriptPath $InstallerPath -ArgList $a -WorkDir $Root -Environment $envs
        $last = $r
        if ($r.bindFailed) { continue }
        $json = ConvertFrom-JsonLoose -Text $r.stdout
        $network = ($r.text -match '(?i)network|无法连接|连接失败|dns|econn|etimedout|timed\s?out|超时|未联网|offline|离线|proxy|代理|unreachable|NET_|ENOTFOUND|EAI_AGAIN')
        return @{ available = $true; exit = $r.exit; stdout = $r.stdout; stderr = $r.stderr; text = $r.text; json = $json; network = $network; script = $InstallerPath }
    }
    return @{ available = $false; exit = $null; text = ''; json = $null; network = $false; script = $InstallerPath }
}

function Get-UxSnapshot {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return '' }
    $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)
    $parts = @()
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($Path.Length).TrimStart('\', '/')
        $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash
        $parts += ($rel + ':' + $hash)
    }
    return ($parts -join '|')
}

function Get-UxInstallerAutoRunHits {
    param([string]$Root, [string]$InstallerName)
    # 「不自动运行」的静态锚：安装脚本不得被派遣通道 / preset / 插件 / 看板自动调用。
    if ([string]::IsNullOrWhiteSpace($InstallerName)) { return @() }
    $targets = @()
    $single = @(
        'rdd-engine\scripts\sync-ux-subagents.ps1',
        'rdd-engine\scripts\ux-skill-policy.ps1',
        'rdd-engine\scripts\ux-skill-preflight.ps1'
    )
    foreach ($rel in $single) {
        $p = Join-Path $Root $rel
        if (Test-Path -LiteralPath $p -PathType Leaf) { $targets += $p }
    }
    $dirs = @('dsh\presets', 'dsh\plugins', 'dsh\rdd-goal-tree\src', 'dsh\dsh-rdd-explore\src', 'rdd-engine\dashboard')
    foreach ($dir in $dirs) {
        $p = Join-Path $Root $dir
        if (-not (Test-Path -LiteralPath $p -PathType Container)) { continue }
        $targets += @(Get-ChildItem -LiteralPath $p -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in @('.yml', '.yaml', '.ts', '.mjs', '.js', '.json') } |
            ForEach-Object { $_.FullName })
    }
    $hits = @()
    foreach ($t in $targets) {
        try { $txt = Read-Utf8Text -Path $t } catch { continue }
        if ($txt.IndexOf($InstallerName, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits += $t }
    }
    return $hits
}

# ---------------------------------------------------------------------------
# markdown 围栏块（off 态零残留静态锚）
# ---------------------------------------------------------------------------
function Get-UxFencedBlock {
    param([string]$Path, [string]$Marker, [string]$LangFilter = '')
    $lines = [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)
    $startIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Contains($Marker)) { $startIdx = $i; break }
    }
    if ($startIdx -lt 0) { return @() }
    $open = -1
    for ($i = $startIdx; $i -lt $lines.Count; $i++) {
        if ($lines[$i].TrimStart().StartsWith('```')) {
            if ($LangFilter -and -not $lines[$i].TrimStart().StartsWith('```' + $LangFilter)) { continue }
            $open = $i
            break
        }
    }
    if ($open -lt 0) { return @() }
    $body = New-Object System.Collections.ArrayList
    for ($i = $open + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim() -eq '```') { break }
        [void]$body.Add($lines[$i])
    }
    return @($body)
}