# QA test-first suite — handoff overview distilled context
# Archive: 2026-11-26-downstream-context-enhancement (requirements/handoff-overview-context.md)
# Cases: .rdd/tests/role-handoff/cases.json TC-185..TC-260 (feature role-handoff)
#
# Test-first shape (QA 时机一 — implementation NOT yet delivered):
#   - Guard group (TC-185/190/195/200/205/210/215-ov/225/245/250/255): probes
#     data.overview presence on the snapshot fixture. Absent -> every guarded case
#     records SKIP with 「待 DEV 交付」; the same command re-run after delivery
#     activates the assertions automatically. The assertion machinery itself is
#     pre-verified against mock data in Phase 1 (tip QA-a30f: a dry-run all-green
#     must prove the code inside the guard, not just the guard).
#   - Baseline anchors (TC-220/230/235/240): captured from the CURRENT
#     implementation on first run and embedded below as $B_* constants. They are
#     green NOW and must stay green after DEV delivers (AC-5/AC-7/AC-8/AC-9).
#     Regenerating a baseline requires an explicit requirement justification.
#   - Normalization (anti false-red): generatedAt timestamp and the throwaway
#     $Work absolute path are normalized before byte-level baseline compare.
#
# Fixture fidelity: hox-snap embeds a full snapshot of the real archive
# 2026-11-26-openspec-one-way-sync requirements/overview.md (LF line endings,
# captured 2026-11-26) so assertion values (13 confirmedPoints, dependents id 2/3,
# <=60 lines) never rot while the in-flight real archive evolves.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File test-handoff-overview-qa.ps1
#        (exit 0 = no failures; skipped guard cases do not block)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$EngineDir = Split-Path -Parent $PSScriptRoot | Join-Path -ChildPath 'scripts'
$FlowPs1   = Join-Path $EngineDir 'rdd-flow.ps1'
$RepoRoot  = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Work      = Join-Path $env:TEMP ('hox-qa-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

# ============================================================================
# result bookkeeping
# ============================================================================
$Results = @()
$Skips = @()
function Assert-True { param([bool]$Cond, [string]$Name, [string]$Detail = '')
    $script:Results += @{ name = $Name; ok = $Cond }
    if ($Cond) { Write-Output ("PASS  {0}" -f $Name) }
    else { Write-Output ("FAIL  {0}   {1}" -f $Name, $Detail) }
}
function Record-Skip { param([string]$Name, [string]$Detail)
    $script:Skips += @{ name = $Name; detail = $Detail }
    Write-Output ("SKIP  {0}   {1}" -f $Name, $Detail)
}

# Child stdout/stderr are raw UTF-8 bytes (rdd-flow sets Console.OutputEncoding =
# UTF8); redirect to files and read back as UTF-8 so JSON envelope parsing never
# sees stderr warnings (tip QA-c3de) and survives any console codepage.
function Invoke-Flow { param([string[]]$ArgList)
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 6)
    $outFile = Join-Path $Work "flow-out-$tag.txt"
    $errFile = Join-Path $Work "flow-err-$tag.txt"
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $FlowPs1) + $ArgList
        & powershell @all 1> $outFile 2> $errFile
        $code = $LASTEXITCODE
    }
    finally { $ErrorActionPreference = $prevEap }
    $out = [System.IO.File]::ReadAllText($outFile, [System.Text.Encoding]::UTF8)
    $err = [System.IO.File]::ReadAllText($errFile, [System.Text.Encoding]::UTF8)
    Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    $json = $null
    try { $json = ($out | ConvertFrom-Json) } catch { }
    return @{ json = $json; exit = $code; raw = $out; err = $err }
}

function Write-Utf8NoBom { param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

# ============================================================================
# assertion machinery (pure functions, mock-verified in Phase 1)
# ============================================================================
function Test-OverviewBlock {
    param($Data)
    if ($null -eq $Data) { return @{ ok = $false; detail = 'data 为空' } }
    if ($Data.PSObject.Properties.Name -notcontains 'overview') {
        return @{ ok = $false; detail = 'data.overview 键缺失' }
    }
    $ov = $Data.overview
    if ($null -eq $ov) { return @{ ok = $false; detail = 'overview 块为 null' } }
    $required = @('path', 'background', 'index', 'constraints', 'outOfScope', 'acceptance')
    $missing = @($required | Where-Object { $ov.PSObject.Properties.Name -notcontains $_ })
    if ($missing.Count -gt 0) {
        return @{ ok = $false; detail = ('overview 缺字段: ' + ($missing -join ',')) }
    }
    return @{ ok = $true; detail = '' }
}

function Test-FieldAnchor { param($Value, [string[]]$Anchors)
    if ($null -eq $Value) { return $false }
    $s = [string]$Value
    foreach ($a in $Anchors) { if ($s.IndexOf($a) -lt 0) { return $false } }
    return $true
}

# Each confirmedPoints item must carry its R# anchor (first R# occurrence in the
# serialized item text); the collected set must equal the expected set exactly —
# covers both "13 items" and "非全量 (no R2/R6)" semantics of AC-2.
function Test-ConfirmedPoints { param($Points, [string[]]$ExpectedRs)
    if ($null -eq $Points) { return @{ ok = $false; detail = 'confirmedPoints 为 null' } }
    $arr = @($Points)
    if ($arr.Count -ne $ExpectedRs.Count) {
        return @{ ok = $false; detail = ('数量 {0} ≠ 期望 {1}' -f $arr.Count, $ExpectedRs.Count) }
    }
    $found = @{}
    foreach ($p in $arr) {
        $t = if ($null -eq $p) { '' } elseif ($p -is [string]) { $p }
             else { ($p | ConvertTo-Json -Compress -Depth 6) }
        $m = [regex]::Match($t, 'R(\d+)')
        if (-not $m.Success) { return @{ ok = $false; detail = ('条目缺 R# 锚: ' + $t) } }
        $key = 'R' + $m.Groups[1].Value
        if ($found.ContainsKey($key)) { return @{ ok = $false; detail = ('R# 重复: ' + $key) } }
        $found[$key] = $t
    }
    foreach ($e in $ExpectedRs) {
        if (-not $found.ContainsKey($e)) { return @{ ok = $false; detail = ('缺 ' + $e) } }
    }
    foreach ($k in @($found.Keys)) {
        if ($ExpectedRs -notcontains $k) { return @{ ok = $false; detail = ('多出 ' + $k) } }
    }
    return @{ ok = $true; detail = '' }
}

# Expected entries: @{ id = 2; titleAnchor = '角色流程'; noteAnchors = @('指针读取') }
function Test-Dependents { param($Deps, [object[]]$Expected)
    if ($null -eq $Deps) { return @{ ok = $false; detail = 'dependents 为 null（非数组）' } }
    $arr = @($Deps)
    if ($arr.Count -ne $Expected.Count) {
        return @{ ok = $false; detail = ('数量 {0} ≠ 期望 {1}' -f $arr.Count, $Expected.Count) }
    }
    foreach ($e in $Expected) {
        $hit = $null
        foreach ($d in $arr) {
            if ($null -ne $d -and $d.PSObject.Properties.Name -contains 'id' -and [int]$d.id -eq [int]$e.id) { $hit = $d; break }
        }
        if ($null -eq $hit) { return @{ ok = $false; detail = ('缺 dependent id=' + $e.id) } }
        if ($e.titleAnchor -and -not (Test-FieldAnchor $hit.title @([string]$e.titleAnchor))) {
            return @{ ok = $false; detail = ('id ' + $e.id + ' title 缺锚 ' + $e.titleAnchor) }
        }
        if ($e.noteAnchors) {
            $note = [string]$hit.note
            foreach ($a in @($e.noteAnchors)) {
                if ($note.IndexOf([string]$a) -lt 0) {
                    return @{ ok = $false; detail = ('id ' + $e.id + ' note 缺锚 ' + $a) }
                }
            }
        }
    }
    return @{ ok = $true; detail = '' }
}

# "overview 块 ≤ 60 行" line-count metric: sum of line counts of the six content
# fields, each split on \r?\n (JSON output itself is single-line -Compress, so the
# only meaningful "lines" are the distilled content lines — applies equally to
# verbatim section copy and to compressed distillation).
function Get-OverviewContentLineCount { param($Overview)
    $total = 0
    foreach ($f in @('background', 'index', 'constraints', 'outOfScope', 'acceptance')) {
        $v = $Overview.$f
        if ($null -ne $v -and ([string]$v).Length -gt 0) {
            $total += @(([string]$v) -split "\r?\n").Count
        }
    }
    return $total
}

# Baseline normalization (anti false-red): generatedAt is a per-run timestamp;
# the throwaway $Work root leaks into absolute archive/taskTracker/requirement
# path fields (engine emits absolute paths from a temp repo root).
function Normalize-HandoffRaw { param([string]$Raw, [string]$WorkDir)
    $s = $Raw.Trim()
    $s = $s -replace '"generatedAt":"[^"]*"', '"generatedAt":"<TS>"'
    $fwd = $WorkDir.Replace('\', '/')
    $bck = $WorkDir
    $s = $s -replace [regex]::Escape($fwd), '<WORK>'
    $s = $s -replace [regex]::Escape($bck), '<WORK>'
    return $s
}

function Get-FixtureTreeHash { param([string]$Dir)
    $parts = @()
    Get-ChildItem -LiteralPath $Dir -Recurse -File | Sort-Object FullName | ForEach-Object {
        $rel = $_.FullName.Substring($Dir.Length).Replace('\', '/')
        $hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
        $parts += ($rel + '=' + $hash)
    }
    return ($parts -join ';')
}

function Get-FileSha256 { param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Compare-StringFirstDiff { param([string]$A, [string]$B)
    $n = [Math]::Min($A.Length, $B.Length)
    for ($i = 0; $i -lt $n; $i++) { if ($A[$i] -ne $B[$i]) { return ("offset {0} (a='{1}' b='{2}')" -f $i, $A[$i], $B[$i]) } }
    if ($A.Length -ne $B.Length) { return ("offset {0} (长度差 a={1} b={2})" -f $n, $A.Length, $B.Length) }
    return 'identical'
}

# ============================================================================
# Phase 1 — assertion machinery mock rehearsal (tip QA-a30f: guard-skip must not
# leave the inner assertion code unexercised; the machinery must also BITE on
# broken mocks, not just pass good ones)
# ============================================================================
Write-Output '--- Phase 1: assertion machinery mock rehearsal ---'

$mockOk = '{"overview":{"path":"x/overview.md","background":"背景","index":"索引","constraints":"约束","outOfScope":"范围","acceptance":"验收"}}' | ConvertFrom-Json
$m = Test-OverviewBlock $mockOk
Assert-True $m.ok 'machinery: overview 断言过合法 mock' $m.detail

$mockMissField = '{"overview":{"path":"x/overview.md","background":"背景"}}' | ConvertFrom-Json
$m = Test-OverviewBlock $mockMissField
Assert-True (-not $m.ok) 'machinery: overview 断言咬缺字段 mock' ('应为失败, detail=' + $m.detail)

$mockNoKey = '{"tasks":[]}' | ConvertFrom-Json
$m = Test-OverviewBlock $mockNoKey
Assert-True (-not $m.ok) 'machinery: overview 断言咬键缺失 mock' $m.detail

# PS 5.1 ConvertFrom-Json null-value mapping rehearsal (TC-190 depends on it)
$mockNull = '{"constraints":null}' | ConvertFrom-Json
Assert-True ($null -eq $mockNull.constraints) 'machinery: PS5.1 JSON null 映射为 $null'

$mockPtsOk = @('R1 | 诉求一行 | 诉求 | 锚', 'R3 | 诉求三行 | 诉求 | 锚', 'R5 | 诉求五行 | 诉求 | 锚')
$m = Test-ConfirmedPoints $mockPtsOk @('R1', 'R3', 'R5')
Assert-True $m.ok 'machinery: confirmedPoints 断言过合法 mock' $m.detail

$mockPtsObj = @(
    ([pscustomobject]@{ id = 'R1'; content = '完整产出诉求' } | ConvertTo-Json -Compress | ConvertFrom-Json),
    ([pscustomobject]@{ id = 'R3'; content = '单向导出诉求' } | ConvertTo-Json -Compress | ConvertFrom-Json)
)
$m = Test-ConfirmedPoints $mockPtsObj @('R1', 'R3')
Assert-True $m.ok 'machinery: confirmedPoints 断言兼容对象形态' $m.detail

$m = Test-ConfirmedPoints $mockPtsOk @('R1', 'R3')
Assert-True (-not $m.ok) 'machinery: confirmedPoints 断言咬数量错 mock' $m.detail

$m = Test-ConfirmedPoints @('R1', 'R2', 'R3') @('R1', 'R3', 'R5')
Assert-True (-not $m.ok) 'machinery: confirmedPoints 断言咬集合错 mock' $m.detail

$mockDepsOk = @(
    ([pscustomobject]@{ id = 2; title = 'OpenSpec 同步的角色流程接入'; note = '指针读取 #1 定义的配置文件路径' } | ConvertTo-Json -Compress | ConvertFrom-Json),
    ([pscustomobject]@{ id = 3; title = 'OpenSpec 同步的安装期选项'; note = '选项落到 #1 定义的配置文件' } | ConvertTo-Json -Compress | ConvertFrom-Json)
)
$m = Test-Dependents $mockDepsOk @(
    @{ id = 2; titleAnchor = '角色流程'; noteAnchors = @('指针读取') },
    @{ id = 3; titleAnchor = '安装期'; noteAnchors = @('选项落到') }
)
Assert-True $m.ok 'machinery: dependents 断言过合法 mock' $m.detail

$m = Test-Dependents $mockDepsOk @(@{ id = 2; titleAnchor = '角色流程'; noteAnchors = @('不存在的锚') })
Assert-True (-not $m.ok) 'machinery: dependents 断言咬 note 缺锚 mock' $m.detail

$m = Test-Dependents @() @(@{ id = 9 })
Assert-True (-not $m.ok) 'machinery: dependents 断言咬数量错 mock' $m.detail

$mockLines = ('{"background":"a' + [char]10 + 'b' + [char]10 + 'c","index":"x","constraints":null,"outOfScope":"","acceptance":"y' + [char]10 + 'z"}') | ConvertFrom-Json
$cnt = Get-OverviewContentLineCount $mockLines
Assert-True ($cnt -eq 6) 'machinery: overview 行数计数（3+1+0+0+2=6）' ("实际 $cnt")

$normCheck = Normalize-HandoffRaw ('{"generatedAt":"2026-11-26T19:00:00","archive":"' + ($Work.Replace('\', '/')) + '/.rdd/x"}') $Work
Assert-True ($normCheck -eq '{"generatedAt":"<TS>","archive":"<WORK>/.rdd/x"}') 'machinery: 基线归一化（时间戳+工作区）' $normCheck

# ============================================================================
# Phase 2 — fixtures (all throwaway, inside a git-inited temp repo)
# ============================================================================
Write-Output '--- Phase 2: fixtures ---'
New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location $Work
try {
    git init -q 2>$null | Out-Null

    # ---- hox-snap: full snapshot of the real openspec archive overview (LF, verbatim) ----
    # NOTE: fixture paths are ABSOLUTE ($Work-based) — Push-Location changes the PS
    # location but NOT the .NET process cwd, so [System.IO.File]::WriteAllText with
    # relative paths would land in the repo instead of the throwaway work dir.
    $SnapDir = Join-Path $Work '.rdd/changes/archive/hox-snap'
    New-Item -ItemType Directory -Path (Join-Path $SnapDir 'requirements') -Force | Out-Null

    $OvSnap = @'
# OpenSpec 单向同步适配层（CodeRDD → OpenSpec）

## 背景

团队交付门禁要求 OpenSpec 格式的完整产物（change 目录 + 规格书 + 归档后合并的 `specs/`），团队希望用 CodeRDD 的角色工作流开发。两套产物体系不互通：CodeRDD 归档是 per-change 的自然语言需求件（开工前归档），OpenSpec 是形式化 `Requirement(SHALL) + Scenario(WHEN/THEN)` 的累积真相（完工后归档）。需要一层**可选、单向、安装期决策**的适配层，把 CodeRDD 归档投影成 OpenSpec 完整产出；未开启的项目零变化、角色卡零 OpenSpec 文字、LLM 零运行时负担。

## 需求全貌（确认版）

> 拆解前经用户确认的需求真源：标准流程第四步拆解、下游审视均以本段为锚。
> 不失真三原则：无遗漏（每个确认点有落点）/ 无曲解（语义差异处引原话）/ 无私自增删（PM 推断须标注「PM 推断，待确认」）。

### 目标与问题

团队门禁要求 OpenSpec 完整产物，团队想用 CodeRDD 工作流开发。需要一层**可选、单向、安装期决策**的适配层，把 CodeRDD 归档投影成 OpenSpec 完整产出（`validate --strict` 通过 + 完工后 `archive` 合并进 `specs/`）；未开启的项目流程、产物、角色卡文字零变化，运行时角色不做任何"导不导"的判断。

### 诉求清单

> 一行 = 一个确认点；同主题可合并为一条，禁止跨主题合并导致语义丢失。

| # | 内容（用户确认的原意） | 类型 | 来源锚点 |
|---|----------------------|------|---------|
| R1 | 满足 OpenSpec 正常开发的**完整产出**：proposal / specs delta / design / tasks；完工归档后 `specs/` 合并；`validate --strict` 通过 | 诉求 | "我期望满足openspec正常开发的完整产出" |
| R2 | **不将 CodeRDD 与 OpenSpec 强绑定**：只做适配和转换；未开启的项目流程、产物、角色卡文字零变化 | 约束 | "不要将coderdd和openspec强绑定，只做适配和转换" + "不想让这个功能在不开启的时候也作为LLM需要考虑的东西" |
| R3 | 真相源 **CodeRDD → OpenSpec 单向**，不回写 `.rdd/` | 偏好 | 选项选择"CodeRDD → OpenSpec 单向导出" |
| R4 | 工程量轻量则放 **codeRDD 仓内**。评估：导出脚本 ≈ tips 量级 + `coderdd init/update` 各一处小改 + `rdd-flow` 两处可选打印，不碰安装器——仍属轻量，核心引擎零逻辑改动 | 约束 | "如果比较轻量的话我认为可以放在codeRDD仓内做适配转换规则" |
| R5 | **PM / CTO 不得直接写入 `openspec/`**；写面归引擎（与 task.json / decisions.jsonl 同模式），角色改写落在归档内暂存区 `.rdd/changes/archive/<x>/openspec/` | 约束 | "pm和cto理论上没有权限直接写入openspec目录下的东西" |
| R6 | 将 CodeRDD 的**需求或设计文档转换为 OpenSpec 规格书** | 诉求 | "将coderdd的需求或设计文档转换为openspec的规格书" |
| R7 | `openspec` CLI 为**可选依赖**：缺失时仍产出全部文件，跳过 validate/archive 并明确提示 | 约束（PM 提议） | C2 |
| R8 | 两阶段触发：PM 归档后 proposal+specs；CTO 设计完成后补 design+tasks | 偏好（PM 提议） | O1 默认 |
| R9 | 完工信号 = **用户手动触发 archive**，前置校验 task.json 全 completed + validate 通过；二次确认**不可关** | 偏好（PM 提议） | O2 默认 / 细节 B |
| R10 | capability 命名 = **需求件名**（`artifact-deletion.md` → `specs/artifact-deletion/spec.md`） | 偏好（PM 提议） | O3 默认 |
| R11 | 覆盖策略：**默认跳过已存在文件并列出，`-Force` 才覆盖；tasks.md 每次同步** | 偏好（PM 提议） | O4 默认 |
| R12 | delta 头**默认全部 ADDED**，依赖 OpenSpec 合并时"已存在→隐式 MODIFIED"兜底 | 偏好（PM 提议） | ADDED 默认 |
| R13 | Scenario 改写由 **PM 执行**（含边界与异常→负向场景）；改写结果呈用户过目（PM 既有确认纪律，非额外门） | 偏好（PM 推断） | 映射分析 |
| R14 | 开关 = **安装期决策**：`coderdd init` 检测到项目 `openspec/` 才出现选项；未检测到零提示；`--yes`/非 TTY 默认关闭 | 约束 | "做在coderdd init/update阶段，如果检测到项目目录下有openspec相关目录，再放出选项是否开启单向同步" |
| R15 | **运行时零判断**：角色不在归档时问"导不导"；项目开启 = 全量归档导出；用户可显式排除某归档 | 约束 | "靠LLM实时感知同询问用户开不开很不好" + 第 2 点"接受" |
| R16 | 关闭时角色卡 OpenSpec 文字**严格为零**——感知靠 `rdd-flow init` / `add-design` 在项目已开启时打印一行指针，流程在随技能分发的 reference 文件 | 约束 | 用户选 (b) → 因 DSH 用户级 SKILL.md 共享升级为"引擎必经节点指针 + 外置 reference" |
| R17 | publish 是否每次列清单确认，**开启时一次定下**写入配置；运行时按配置执行不再问 | 偏好（PM 提议） | 细节 B + 用户"决策前移"原则 |
| R18 | **拒绝被记住**：拒绝过的项目 update 沉默；检测到但从未问过 → 一行非阻塞提示 | 约束（PM 提议） | update 非交互契约 |
| R19 | 开启/关闭有**显式项目级命令**，不必重装；update 只更新代码、保留配置 | 约束（PM 提议） | — |
| R20 | `install-rdd.ps1` 本期**不动**（用户级安装器无项目上下文；能力随 engine/skills tarball 自然分发，DSH 一体化用户经项目内 enable 命令开启） | 排除项 | "那就先不动install-rdd.ps1了" |
| R21 | 两条安装路径（npm init / DSH 一体化）开启后**行为一致**；升级后已开启项目**无陈旧副本** | 约束（PM 提议） | 本轮发现 |
| R22 | DEV / QA / UX / EVAL / AUDITOR / PSE / PLANNER **零感知**；tasks.md 勾选由引擎从 task.json 推导 | 约束（PM 提议） | 影响面 |

### 范围外（明确排除）

- 双向同步 / OpenSpec → CodeRDD 导入（R3）
- MODIFIED 自动判定（R12；specs/ 组织混乱时另立需求）
- 执行 `openspec init` / 团队 `openspec/` 根初始化（团队自备）
- 导出 `tests/` `eval/` `review/` `decisions.jsonl`（OpenSpec 无对应物）
- 新建角色卡（轻量判据下排除，后续演进项）
- 修改需求件 / overview / design 现有模板（R2）
- 归档级 LLM 判断——PM 不问"导不导"（R15）
- 修改 DEV / QA / UX / EVAL / AUDITOR / PSE / PLANNER 角色卡（R22）
- SKILL.md 注入（被 R16 的指针机制替代）
- **`install-rdd.ps1` 零改动**（R20）

### 开放问题

无——全部经用户确认或作为 PM 提议随全貌一并确认（2026-11-26）。

## 需求索引

> 由第四步拆解回填。「覆盖诉求」列 = 回链诉求清单的 R# 编号。

| # | 文件 | 标题 | 优先级 | 覆盖诉求 |
|---|------|------|--------|---------|
| 1 | openspec-sync-engine.md | OpenSpec 单向同步导出引擎 | 高 | R1、R3、R4、R5、R7、R8、R9、R10、R11、R12、R17、R19、R21 |
| 2 | openspec-sync-role-flow.md | OpenSpec 同步的角色流程接入 | 高 | R1、R2、R6、R8、R13、R15、R16、R21、R22 |
| 3 | openspec-sync-install-option.md | OpenSpec 同步的安装期选项 | 高 | R2、R14、R15、R18、R19、R21 |

## 整体验收判据

> 面向原始需求整体的验收锚点；全部子任务完成后据此执行集成/联调与整体验收。

| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |
|---|------------------|-----------|-----------|
| 1 | **开启到归档的完整闭环**：团队在含 `openspec/` 的项目里 `coderdd init .`，选中"开启 + 每次确认"；PM 归档一个 3 子需求的需求，`rdd-flow init` 后看到指针，按 reference stage → 改写 scenario → 呈用户 → `publish -DryRun` → 确认 → publish；CTO 完成设计后 `add-design` → 指针 → stage → publish；DEV / QA 照常完成；用户 `sync-tasks` → `archive`；`openspec/specs/<cap>/spec.md` 出现合并后的 Requirement，`openspec/changes/archive/<日期-<name>>/` 存在 | 输入：夹具归档 `2026-10-20-exploration-cache-ux` + 开启配置 + 已 `openspec init` 的临时 `openspec/`；预期：PM 阶段 publish 后 `openspec validate <name> --strict` 通过，archive 成功，`specs/` 合并，`openspec list --all` 可见；角色卡 git diff 仅新增两个 reference 文件 | #1、#2、#3 |
| 2 | **未开启项目零变化**：同一台机器另一个无 `openspec/` 的项目，`coderdd init` / `update` 的输出与交互与现状逐字一致；PM 跑完整归档流程，`rdd-flow init` 输出零新增行，归档目录结构与今天完全一致（无 `openspec/` 子目录） | 输入：无 `openspec/` 的项目 + 现有 PM 流程；预期：init / update / 归档产物相对当前版本 diff 为空 | #2、#3 |
| 3 | **拒绝被记住，改主意能开**：在含 `openspec/` 的项目 init 时选"不开启"，之后两次 `coderdd update` 零提示；某天改主意执行显式开启命令，下一次 PM 归档 `rdd-flow init` 即出现指针 | 输入：init 选不开启 → update ×2 → enable → PM 归档；预期：update 输出零新增行；enable 后 `rdd-flow init` 出现指针且 `stage` 可执行 | #1、#2、#3 |

## 关键约束

- 适配层 = 独立脚本 + `rdd-flow` 两处可选打印，不触碰路由 / 桥接逻辑（R2、R4）
- 只读 `.rdd/`、只写 `openspec/`；`openspec` CLI 可选（R3、R7）
- 关闭时角色卡 OpenSpec 文字严格为零；PM/CTO 不得直接写 `openspec/`（R5、R16）
- 开关是安装期决策，运行时角色零判断；两条安装路径行为一致（R14、R15、R21）
- `install-rdd.ps1` 零改动（R20）

## 讨论记录

- **映射分析**：设计文档 → design.md 是搬运，需求文档 → spec.md 是重写（需 LLM + validate 闭环）；两者分开对待。
- **归档时序相反**（CodeRDD 开工前 / OpenSpec 完工后）→ 完工信号 = 用户手动 archive，tasks.md 勾选需与 task.json 同步。
- **候选方案** A 导出器 / B 生命周期钩子 / C OpenSpec-first / D 模板源头兼容——选 A 起步，D 作演进。
- **写面归引擎**：因 PM/CTO 无权写 `openspec/`，引入归档内暂存区；`stage` 重跑保护已改写 spec（细节 A）；publish 确认可关、archive 确认不可关（细节 B）。
- **开关演进**：PM 归档时询问（L2 opt-in）→ 用户否决"LLM 运行时感知询问"→ 安装期检测选项 → SKILL.md 注入 (b) → 因 DSH 用户级 SKILL.md 共享，升级为引擎必经节点指针 + 外置 reference。
- **`install-rdd.ps1`**：确认为用户级、无项目上下文 → 本期不动。
- [变更 11-26] R20 由"纳入"改为"不动"；R16 机制由 SKILL.md 注入改为 rdd-flow 指针。
'@
    Write-Utf8NoBom (Join-Path $SnapDir 'requirements/overview.md') $OvSnap

    # requirement files: minimal but structure-faithful (dependency-relation field
    # verbatim from the real archive; other doc fields shortened to keep the
    # TC-235 baseline snapshot compact — confirmedPoints/dependents inputs all
    # live in overview.md + 依赖关系 fields, which are verbatim)
    Write-Utf8NoBom (Join-Path $SnapDir 'requirements/openspec-sync-engine.md') @'
# OpenSpec 单向同步导出引擎

- **描述**：快照夹具 #1 需求件（依赖关系与依赖字段保真，其余字段精简）。
- **优先级**：高
- **用户场景**：CTO 经 handoff 进入 #1 直接开工。
'@
    Write-Utf8NoBom (Join-Path $SnapDir 'requirements/openspec-sync-role-flow.md') @'
# OpenSpec 同步的角色流程接入

- **描述**：快照夹具 #2 需求件（依赖关系字段保真）。
- **优先级**：高
- **依赖关系**：依赖：#1（指针读取 #1 定义的配置文件路径；reference 文档描述 #1 的命令接口）
- **用户场景**：CTO 设计 #2 时读 #1 接口。
'@
    Write-Utf8NoBom (Join-Path $SnapDir 'requirements/openspec-sync-install-option.md') @'
# OpenSpec 同步的安装期选项

- **描述**：快照夹具 #3 需求件（依赖关系字段保真）。
- **优先级**：高
- **依赖关系**：依赖：#1（选项落到 #1 定义的配置文件与 enable/disable 命令）
- **用户场景**：DEV 实现 #3 时对齐 #1 配置。
'@
    Write-Utf8NoBom (Join-Path $SnapDir 'tasks-init.json') @'
[
  { "title": "OpenSpec 单向同步导出引擎", "requirement": "requirements/openspec-sync-engine.md", "currentOwners": ["CTO"], "designDocs": [ { "path": "design/openspec-sync-engine-cto.md", "status": "pending" } ], "remark": "快照夹具 #1" },
  { "title": "OpenSpec 同步的角色流程接入", "requirement": "requirements/openspec-sync-role-flow.md", "currentOwners": ["CTO"], "designDocs": [ { "path": "design/openspec-sync-role-flow-cto.md", "status": "pending" } ], "remark": "快照夹具 #2" },
  { "title": "OpenSpec 同步的安装期选项", "requirement": "requirements/openspec-sync-install-option.md", "currentOwners": ["CTO"], "designDocs": [ { "path": "design/openspec-sync-install-option-cto.md", "status": "pending" } ], "remark": "快照夹具 #3" },
  { "title": "QA 独立验证探针任务", "requirement": "requirements/openspec-sync-role-flow.md", "currentOwners": ["QA"], "designDocs": [ { "path": "design/openspec-sync-role-flow-cto.md", "status": "pending" } ], "remark": "判据 2 QA 包形状探针" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $SnapDir, '-TasksFile', (Join-Path $SnapDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 4) 'setup hox-snap: init 4 tasks (3 CTO + 1 QA probe)' $r.raw

    # ---- hox-plain: archive WITHOUT overview.md (AC-5 byte-identical baseline) ----
    $PlainDir = Join-Path $Work '.rdd/changes/archive/hox-plain'
    New-Item -ItemType Directory -Path (Join-Path $PlainDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $PlainDir 'requirements/req.md') @'
# 普通基线需求（无 overview.md 归档）

- **描述**：fx-plain 基线锚需求件——本归档没有 overview.md。
- **优先级**：高
- **用户场景**：DEV 照常开发。
'@
    Write-Utf8NoBom (Join-Path $PlainDir 'tasks-init.json') @'
[
  { "title": "普通基线任务", "requirement": "requirements/req.md", "currentOwners": ["DEV"], "designDocs": [], "remark": "基线锚任务" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $PlainDir, '-TasksFile', (Join-Path $PlainDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 1) 'setup hox-plain: init 1 task' $r.raw

    # ---- hox-miss: snapshot minus the ## 关键约束 section (missing-section -> null) ----
    $MissDir = Join-Path $Work '.rdd/changes/archive/hox-miss'
    New-Item -ItemType Directory -Path (Join-Path $MissDir 'requirements') -Force | Out-Null
    $OvMiss = $OvSnap -replace '(?s)\n## 关键约束.*?(?=\n## )', ''
    Write-Utf8NoBom (Join-Path $MissDir 'requirements/overview.md') $OvMiss
    Assert-True ($OvMiss -notmatch '## 关键约束') 'setup hox-miss: 关键约束段已移除'
    Write-Utf8NoBom (Join-Path $MissDir 'requirements/req.md') @'
# 段缺失夹具需求

- **描述**：fx-miss——overview.md 缺失「## 关键约束」段。
- **优先级**：高
'@
    Write-Utf8NoBom (Join-Path $MissDir 'tasks-init.json') @'
[
  { "title": "段缺失任务", "requirement": "requirements/req.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "段缺失探针" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $MissDir, '-TasksFile', (Join-Path $MissDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 1) 'setup hox-miss: init 1 task' $r.raw

    # ---- hox-claims: 需求索引覆盖诉求列 empty / malformed ----
    $ClaimsDir = Join-Path $Work '.rdd/changes/archive/hox-claims'
    New-Item -ItemType Directory -Path (Join-Path $ClaimsDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $ClaimsDir 'requirements/overview.md') @'
# 覆盖诉求异常夹具

## 背景

覆盖诉求列异常场景夹具背景。

### 诉求清单

> 一行 = 一个确认点；同主题可合并为一条，禁止跨主题合并导致语义丢失。

| # | 内容（用户确认的原意） | 类型 | 来源锚点 |
|---|----------------------|------|---------|
| R1 | 诉求一行内容 | 诉求 | 锚一 |
| R2 | 诉求二行内容 | 诉求 | 锚二 |

## 需求索引

> 由第四步拆解回填。「覆盖诉求」列 = 回链诉求清单的 R# 编号。

| # | 文件 | 标题 | 优先级 | 覆盖诉求 |
|---|------|------|--------|---------|
| 1 | req-a.md | 诉求空行任务 | 高 | - |
| 2 | req-b.md | 格式异常任务 | 高 | RXX |

### 范围外（明确排除）

- 无

## 整体验收判据

| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |
|---|------------------|-----------|-----------|
| 1 | 覆盖诉求异常兜底 | confirmedPoints 空数组 + warnings | #1、#2 |

## 关键约束

- 覆盖诉求列异常时 confirmedPoints 空数组加 warnings
'@
    Write-Utf8NoBom (Join-Path $ClaimsDir 'requirements/req-a.md') @'
# 诉求空行需求

- **描述**：fx-claims——索引行覆盖诉求列为「-」。
- **优先级**：高
'@
    Write-Utf8NoBom (Join-Path $ClaimsDir 'requirements/req-b.md') @'
# 格式异常需求

- **描述**：fx-claims——索引行覆盖诉求列为「RXX」格式异常。
- **优先级**：高
'@
    Write-Utf8NoBom (Join-Path $ClaimsDir 'tasks-init.json') @'
[
  { "title": "诉求空行任务", "requirement": "requirements/req-a.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "覆盖诉求空" },
  { "title": "格式异常任务", "requirement": "requirements/req-b.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "覆盖诉求格式异常" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $ClaimsDir, '-TasksFile', (Join-Path $ClaimsDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 2) 'setup hox-claims: init 2 tasks' $r.raw

    # ---- hox-dep: dependency relation pointing at a NON-EXISTENT task (#99) ----
    $DepDir = Join-Path $Work '.rdd/changes/archive/hox-dep'
    New-Item -ItemType Directory -Path (Join-Path $DepDir 'requirements') -Force | Out-Null
    Write-Utf8NoBom (Join-Path $DepDir 'requirements/overview.md') @'
# 幽灵依赖夹具

## 背景

依赖关系指向不存在 task 的忽略语义夹具。

### 诉求清单

| # | 内容（用户确认的原意） | 类型 | 来源锚点 |
|---|----------------------|------|---------|
| R1 | 诉求甲内容 | 诉求 | 锚甲 |
| R2 | 诉求乙内容 | 诉求 | 锚乙 |

## 需求索引

| # | 文件 | 标题 | 优先级 | 覆盖诉求 |
|---|------|------|--------|---------|
| 1 | req-ghost-a.md | 幽灵依赖任务一 | 高 | R1 |
| 2 | req-ghost-b.md | 幽灵依赖任务二 | 高 | R2 |

### 范围外（明确排除）

- 无

## 整体验收判据

| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |
|---|------------------|-----------|-----------|
| 1 | 幽灵依赖忽略 | 不崩、不产生幽灵 dependent | #1、#2 |

## 关键约束

- 依赖关系指向不存在的 task 忽略
'@
    Write-Utf8NoBom (Join-Path $DepDir 'requirements/req-ghost-a.md') @'
# 幽灵依赖需求一

- **描述**：fx-dep——无依赖方。
- **优先级**：高
'@
    Write-Utf8NoBom (Join-Path $DepDir 'requirements/req-ghost-b.md') @'
# 幽灵依赖需求二

- **描述**：fx-dep——依赖关系指向 #99（不存在）。
- **优先级**：高
- **依赖关系**：依赖：#99（幽灵任务备注锚）
'@
    Write-Utf8NoBom (Join-Path $DepDir 'tasks-init.json') @'
[
  { "title": "幽灵依赖任务一", "requirement": "requirements/req-ghost-a.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "幽灵依赖 #1" },
  { "title": "幽灵依赖任务二", "requirement": "requirements/req-ghost-b.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "幽灵依赖 #2" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $DepDir, '-TasksFile', (Join-Path $DepDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 2) 'setup hox-dep: init 2 tasks' $r.raw

    # ---- hox-long: overview with a 100-line background section (no truncation) ----
    $LongDir = Join-Path $Work '.rdd/changes/archive/hox-long'
    New-Item -ItemType Directory -Path (Join-Path $LongDir 'requirements') -Force | Out-Null
    $longBg = (1..100 | ForEach-Object { "背景行 $_" }) -join "`n"
    $OvLong = @"
# 超长段夹具

## 背景

$longBg

## 需求索引

| # | 文件 | 标题 | 优先级 | 覆盖诉求 |
|---|------|------|--------|---------|
| 1 | req-long.md | 超长段任务 | 高 | R1 |

### 诉求清单

| # | 内容（用户确认的原意） | 类型 | 来源锚点 |
|---|----------------------|------|---------|
| R1 | 超长诉求内容 | 诉求 | 锚长 |

### 范围外（明确排除）

- 无

## 整体验收判据

| # | 用户可感知完整场景 | 可检验形态 | 覆盖子需求 |
|---|------------------|-----------|-----------|
| 1 | 超长不截断 | 保真优先 | #1 |

## 关键约束

- 段落超长不截断
"@
    Write-Utf8NoBom (Join-Path $LongDir 'requirements/overview.md') $OvLong
    Write-Utf8NoBom (Join-Path $LongDir 'requirements/req-long.md') @'
# 超长段需求

- **描述**：fx-long——背景段 100 行不截断探针。
- **优先级**：高
'@
    Write-Utf8NoBom (Join-Path $LongDir 'tasks-init.json') @'
[
  { "title": "超长段任务", "requirement": "requirements/req-long.md", "currentOwners": ["CTO"], "designDocs": [], "remark": "超长段探针" }
]
'@
    $r = Invoke-Flow @('-Command', 'init', '-Archive', $LongDir, '-TasksFile', (Join-Path $LongDir 'tasks-init.json'))
    Assert-True ($r.json.success -eq $true -and $r.json.data.taskCount -eq 1) 'setup hox-long: init 1 task' $r.raw

    # =========================================================================
    # Phase 3 — baseline anchors (green NOW, must stay green after delivery)
    # =========================================================================
    Write-Output '--- Phase 3: baseline anchors (current-implementation contracts) ---'

    # --- TC-220 (AC-5): archive without overview.md -> byte-identical output ---
    $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'DEV', '-Archive', $PlainDir)
    Assert-True ($r.exit -eq 0) 'TC-220: 无 overview.md 归档 handoff exit 0' ("exit=" + $r.exit)
    $norm220 = Normalize-HandoffRaw $r.raw $Work
    $B_T220 = @'
{"success":true,"data":{"archive":"<WORK>/.rdd/changes/archive/hox-plain","type":"rdd-handoff","warnings":[],"ignored":[],"instructions":["Use this handoff packet as the entry context.","Read only the listed requirement/design documents first.","Do not scan unrelated archive documents unless a listed dependency is missing or unclear.","Treat ignored items as out of scope for this role."],"role":"DEV","generatedAt":"<TS>","tasks":[{"routeOwner":"DEV","id":1,"running":false,"requirement":{"acceptance":null,"path":"<WORK>/.rdd/changes/archive/hox-plain/requirements/req.md","dependencies":null,"impact":null,"description":"fx-plain 基线锚需求件——本归档没有 overview.md。","userScenario":"DEV 照常开发。","edgeCases":null,"title":"普通基线需求（无 overview.md 归档）","priority":"高"},"currentWorker":[],"involvedFiles":[],"phase":"IMPL","workMode":"requirement-guided","remark":"基线锚任务","design":null,"title":"普通基线任务"}],"taskTracker":"<WORK>/.rdd/changes/archive/hox-plain/task.json"}}
'@
    if ([string]::IsNullOrWhiteSpace($B_T220)) {
        Write-Output ("CAPTURE TC-220 BASELINE: " + $norm220)
    }
    else {
        Assert-True ($norm220 -eq $B_T220) 'TC-220: 无 overview.md 输出与现状基线逐字节一致（归一化 generatedAt/工作区后）' ('首差位置: ' + (Compare-StringFirstDiff $norm220 $B_T220))
    }

    # --- TC-230 (AC-7): show output zero-change + handoff writes nothing to archive ---
    $r = Invoke-Flow @('-Command', 'show', '-Archive', $SnapDir)
    Assert-True ($r.exit -eq 0) 'TC-230: show exit 0' ("exit=" + $r.exit)
    $norm230 = Normalize-HandoffRaw $r.raw $Work
    $B_T230 = @'
{"success":true,"data":{"taskCount":4,"tasks":[{"remark":"快照夹具 #1","id":1,"designDocs":[{"path":"design/openspec-sync-engine-cto.md","status":"pending"}],"requirement":"requirements/openspec-sync-engine.md","currentWorker":[],"lifecycle":"active","title":"OpenSpec 单向同步导出引擎","currentOwners":["CTO"],"running":false,"phase":"DESIGN"},{"remark":"快照夹具 #2","id":2,"designDocs":[{"path":"design/openspec-sync-role-flow-cto.md","status":"pending"}],"requirement":"requirements/openspec-sync-role-flow.md","currentWorker":[],"lifecycle":"active","title":"OpenSpec 同步的角色流程接入","currentOwners":["CTO"],"running":false,"phase":"DESIGN"},{"remark":"快照夹具 #3","id":3,"designDocs":[{"path":"design/openspec-sync-install-option-cto.md","status":"pending"}],"requirement":"requirements/openspec-sync-install-option.md","currentWorker":[],"lifecycle":"active","title":"OpenSpec 同步的安装期选项","currentOwners":["CTO"],"running":false,"phase":"DESIGN"},{"remark":"判据 2 QA 包形状探针","id":4,"designDocs":[{"path":"design/openspec-sync-role-flow-cto.md","status":"pending"}],"requirement":"requirements/openspec-sync-role-flow.md","currentWorker":[],"lifecycle":"active","title":"QA 独立验证探针任务","currentOwners":["QA"],"running":false,"phase":"VERIFY"}],"archive":"hox-snap","type":"rdd-task-show"}}
'@
    if ([string]::IsNullOrWhiteSpace($B_T230)) {
        Write-Output ("CAPTURE TC-230 BASELINE: " + $norm230)
    }
    else {
        Assert-True ($norm230 -eq $B_T230) 'TC-230: show 输出与现状基线一致（审视者/编排者路径零变化）' ('首差位置: ' + (Compare-StringFirstDiff $norm230 $B_T230))
    }

    $snapAbs = $SnapDir
    $before = Get-FixtureTreeHash $snapAbs
    $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    $after = Get-FixtureTreeHash $snapAbs
    Assert-True ($r.exit -eq 0 -and $before -eq $after) 'TC-230: handoff 不向归档目录写入任何文件（前后文件树 hash 一致）' ('exit=' + $r.exit)

    # --- TC-235 (AC-8): existing handoff task fields keep byte-identical values ---
    $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    $t = @($r.json.data.tasks)[0]
    Assert-True ($null -ne $t) 'TC-235: handoff -Role CTO -TaskId 1 解析出 tasks[0]' $r.raw
    if ($null -ne $t) {
        # project ONLY the pre-existing field set — new fields (confirmedPoints /
        # dependents) added by the future implementation must not perturb this anchor
        $proj = $t | Select-Object -Property id, title, workMode, routeOwner, phase, remark, requirement, design, involvedFiles, currentWorker, running
        $projJson = Normalize-HandoffRaw (ConvertTo-Json $proj -Compress -Depth 6) $Work
        $B_T235 = @'
{"id":1,"title":"OpenSpec 单向同步导出引擎","workMode":"requirement-guided","routeOwner":"CTO","phase":"DESIGN","remark":"快照夹具 #1","requirement":{"acceptance":null,"path":"<WORK>/.rdd/changes/archive/hox-snap/requirements/openspec-sync-engine.md","dependencies":null,"impact":null,"description":"快照夹具 #1 需求件（依赖关系与依赖字段保真，其余字段精简）。","userScenario":"CTO 经 handoff 进入 #1 直接开工。","edgeCases":null,"title":"OpenSpec 单向同步导出引擎","priority":"高"},"design":null,"involvedFiles":[],"currentWorker":[],"running":false}
'@
        if ([string]::IsNullOrWhiteSpace($B_T235)) {
            Write-Output ("CAPTURE TC-235 BASELINE: " + $projJson)
        }
        else {
            Assert-True ($projJson -eq $B_T235) 'TC-235: tasks[0] 既有 11 字段值与现状基线一致（投影排除新字段）' ('首差位置: ' + (Compare-StringFirstDiff $projJson $B_T235))
        }
    }

    # --- TC-240 (AC-9): role SKILL.md files + overview-template.md zero change ---
    $zeroChangeFiles = @(
        (Join-Path $RepoRoot 'rdd-cto/SKILL.md'),
        (Join-Path $RepoRoot 'rdd-ux/SKILL.md'),
        (Join-Path $RepoRoot 'rdd-dev/SKILL.md'),
        (Join-Path $RepoRoot 'rdd-qa/SKILL.md'),
        (Join-Path $RepoRoot 'rdd-pm/references/overview-template.md')
    )
    $hashesNow = @($zeroChangeFiles | ForEach-Object { Get-FileSha256 $_ })
    $B_T240 = @'
92EB555088195E7EDBFAC496E31F83A29DF977D589BD6E99859B390495547EFF 80BA7F8C34E32C71349A6EB2067354AF1E477414E3142AC3F02B3E04A377A227 EA20BCF20A8405E37BFD64D0AFFAA92382D79CBFF9091D8A9E0AF9847FBE1220 EE3FABF669EBA82C61CF5905F046D21C9C7AB9E939DBC1373ACBA5A65EDDF50B 7143869F126F149883ADD209172B265ECCD6118DE96A3EEA9F9DDFB2A65C5181
'@
    if ([string]::IsNullOrWhiteSpace($B_T240)) {
        Write-Output ("CAPTURE TC-240 BASELINE: " + ($hashesNow -join ' '))
    }
    else {
        $hashesBase = @($B_T240.Trim() -split '\s+')
        $allEq = $true
        for ($i = 0; $i -lt $zeroChangeFiles.Count; $i++) {
            if ($hashesNow[$i] -ne $hashesBase[$i]) { $allEq = $false }
        }
        Assert-True $allEq 'TC-240: 四角色 SKILL.md 与 overview-template.md 内容 hash 与现状锚一致（零改动）' ((($zeroChangeFiles | ForEach-Object { Split-Path -Leaf $_ }) -join ','))
    }

    # --- TC-215 (partial, current-green): start -Role QA prompt keeps design ban ---
    $r = Invoke-Flow @('-Command', 'start', '-Role', 'QA', '-TaskId', '4', '-Archive', $SnapDir)
    Assert-True ($r.exit -eq 0) 'TC-215a: start -Role QA exit 0' ("exit=" + $r.exit)
    if ($null -ne $r.json.data) {
        $prompt = [string]$r.json.data.prompt
        Assert-True ($prompt.IndexOf('禁止读取 design/') -ge 0) 'TC-215a: start -Role QA prompt 保留「禁止读取 design/」scope 行（现状锚）' ($prompt.Substring(0, [Math]::Min(200, $prompt.Length)))
    }

    # =========================================================================
    # Phase 4 — guard group: probed on data.overview presence; absent -> SKIP
    # (待 DEV 交付), present (post-delivery re-run) -> assertions activate
    # =========================================================================
    Write-Output '--- Phase 4: guard group (overview-dependent cases) ---'

    $probe = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $SnapDir)
    $guardOpen = $false
    if ($null -ne $probe.json -and $null -ne $probe.json.data) {
        $guardOpen = ($probe.json.data.PSObject.Properties.Name -contains 'overview')
    }
    Write-Output ("guard(overview-present) = " + $guardOpen)

    $RSnap1 = @('R1', 'R3', 'R4', 'R5', 'R7', 'R8', 'R9', 'R10', 'R11', 'R12', 'R17', 'R19', 'R21')
    $RSnap2 = @('R1', 'R2', 'R6', 'R8', 'R13', 'R15', 'R16', 'R21', 'R22')
    $RSnap3 = @('R2', 'R14', 'R15', 'R18', 'R19', 'R21')

    if (-not $guardOpen) {
        Record-Skip 'TC-185: overview 块结构与六字段段提取' '待 DEV 交付（handoff 未输出 overview 块）'
        Record-Skip 'TC-190: 段缺失字段 null 不报错' '待 DEV 交付'
        Record-Skip 'TC-195: confirmedPoints 13 项按覆盖诉求过滤' '待 DEV 交付'
        Record-Skip 'TC-200: 覆盖诉求异常空数组+warnings' '待 DEV 交付'
        Record-Skip 'TC-205: dependents 反向依赖恰含 id 2/3' '待 DEV 交付'
        Record-Skip 'TC-210: 幽灵依赖忽略不崩' '待 DEV 交付'
        Record-Skip 'TC-215b: instructions 新增 overview 指引条目与 QA 需求侧说明' '待 DEV 交付'
        Record-Skip 'TC-225: 夹具 overview 块 ≤ 60 行' '待 DEV 交付'
        Record-Skip 'TC-245: 多 task 包 overview 单块各 task 各自字段' '待 DEV 交付'
        Record-Skip 'TC-250: 超长段不截断' '待 DEV 交付'
        Record-Skip 'TC-255: QA 包形状（design=null + overview 块 + 禁读 design instructions）' '待 DEV 交付'
    }
    else {
        # --- TC-185 (AC-1): overview block structure + per-section extraction ---
        $r = $probe
        $d = $r.json.data
        $to = Test-OverviewBlock $d
        Assert-True $to.ok 'TC-185: overview 块结构与六字段齐备' $to.detail
        $ov = $d.overview
        $p = [string]$ov.path
        Assert-True ($p.IndexOf('overview.md') -ge 0 -and $p.IndexOf('hox-snap') -ge 0) 'TC-185: path 指向本归档 overview.md' $p
        Assert-True (Test-FieldAnchor $ov.background @('团队交付门禁要求 OpenSpec 格式')) 'TC-185: background 取自 ## 背景' ([string]$ov.background)
        Assert-True (Test-FieldAnchor $ov.index @('openspec-sync-engine.md', 'openspec-sync-role-flow.md', 'openspec-sync-install-option.md')) 'TC-185: index 取自 ## 需求索引（三条）' ([string]$ov.index)
        Assert-True (Test-FieldAnchor $ov.constraints @('适配层')) 'TC-185: constraints 取自 ## 关键约束' ([string]$ov.constraints)
        Assert-True (Test-FieldAnchor $ov.outOfScope @('双向同步')) 'TC-185: outOfScope 取自 ### 范围外（明确排除）' ([string]$ov.outOfScope)
        Assert-True (Test-FieldAnchor $ov.acceptance @('开启到归档的完整闭环')) 'TC-185: acceptance 取自 ## 整体验收判据' ([string]$ov.acceptance)

        # --- TC-190 (AC-1 boundary): missing section -> null, no error ---
        $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $MissDir)
        Assert-True ($r.exit -eq 0) 'TC-190: 段缺失夹具 handoff exit 0（不报错）' ("exit=" + $r.exit)
        $to = Test-OverviewBlock $r.json.data
        Assert-True $to.ok 'TC-190: 段缺失时 overview 块仍齐备六字段' $to.detail
        if ($to.ok) {
            $ovm = $r.json.data.overview
            Assert-True ($null -eq $ovm.constraints) 'TC-190: 缺失段对应字段 constraints 为 null' ([string]$ovm.constraints)
            Assert-True (Test-FieldAnchor $ovm.background @('团队交付门禁要求 OpenSpec 格式')) 'TC-190: 其余字段正常提取（background 锚）' ([string]$ovm.background)
        }

        # --- TC-195 (AC-2): confirmedPoints filtered by 覆盖诉求, 13 items, not全量 ---
        # (set-equality above already proves "非全量": any extra R# — e.g. R2/R6 — fails the set check)
        $pts = @(@($probe.json.data.tasks)[0]).confirmedPoints
        $cp = Test-ConfirmedPoints $pts $RSnap1
        Assert-True $cp.ok 'TC-195: tasks[0].confirmedPoints 恰 13 项（R1,R3,R4,R5,R7,R8,R9,R10,R11,R12,R17,R19,R21）' $cp.detail
        $ptsJoined = (@($pts) | ForEach-Object { if ($_ -is [string]) { $_ } else { [string]($_ | ConvertTo-Json -Compress -Depth 6) } }) -join ' '
        Assert-True ($ptsJoined.IndexOf('完整产出') -ge 0 -and $ptsJoined.IndexOf('ADDED') -ge 0) 'TC-195: 条目含诉求清单行内容（R1 锚「完整产出」/ R12 锚「ADDED」）' ($ptsJoined.Substring(0, [Math]::Min(200, $ptsJoined.Length)))

        # --- TC-200 (AC-2 boundary): empty / malformed 覆盖诉求 -> [] + warnings ---
        $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-Archive', $ClaimsDir)
        Assert-True ($r.exit -eq 0) 'TC-200: 覆盖诉求异常夹具 handoff exit 0' ("exit=" + $r.exit)
        $ct = @($r.json.data.tasks)
        $cp1 = Test-ConfirmedPoints $ct[0].confirmedPoints @()
        Assert-True $cp1.ok 'TC-200: 覆盖诉求列空 -> confirmedPoints 空数组' $cp1.detail
        $cp2 = Test-ConfirmedPoints $ct[1].confirmedPoints @()
        Assert-True $cp2.ok 'TC-200: 覆盖诉求格式异常（RXX）-> confirmedPoints 空数组' $cp2.detail
        $w = @($r.json.data.warnings)
        Assert-True ($w.Count -ge 1) 'TC-200: warnings 至少一条（每异常 task 一条的口径下宽松断言 ≥1）' ("warnings=" + $w.Count)

        # --- TC-205 (AC-3): dependents derived from 依赖关系 fields ---
        $deps = @($probe.json.data.tasks)[0].dependents
        $td = Test-Dependents $deps @(
            @{ id = 2; titleAnchor = '角色流程'; noteAnchors = @('指针读取') },
            @{ id = 3; titleAnchor = '安装期'; noteAnchors = @('选项落到') }
        )
        Assert-True $td.ok 'TC-205: tasks[0].dependents 恰含 id 2/3（title + 括号备注 note）' $td.detail
        $r2 = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '2', '-Archive', $SnapDir)
        $td2 = Test-Dependents @($r2.json.data.tasks)[0].dependents @()
        Assert-True ($r2.exit -eq 0 -and $td2.ok) 'TC-205: task 2 无依赖方 -> dependents 空数组' ($td2.detail)
        $r3 = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '3', '-Archive', $SnapDir)
        $td3 = Test-Dependents @($r3.json.data.tasks)[0].dependents @()
        Assert-True ($r3.exit -eq 0 -and $td3.ok) 'TC-205: task 3 无依赖方 -> dependents 空数组' ($td3.detail)

        # --- TC-210 (AC-3 boundary): dependency pointing at non-existent task ignored ---
        $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $DepDir)
        Assert-True ($r.exit -eq 0) 'TC-210: 幽灵依赖夹具 handoff exit 0（忽略不崩）' ("exit=" + $r.exit)
        $tdg = Test-Dependents @($r.json.data.tasks)[0].dependents @()
        Assert-True $tdg.ok 'TC-210: 依赖 #99 被忽略——task 1 dependents 为空（不产生幽灵 dependent）' $tdg.detail

        # --- TC-215b (AC-4): new instructions entry + QA-side overview wording ---
        $ins = @($probe.json.data.instructions)
        $insJoined = ($ins -join ' | ')
        $ovPath = [string]$probe.json.data.overview.path
        $guideLine = @($ins | Where-Object { $_ -is [string] -and $_.IndexOf('摘录已内联') -ge 0 -and $_.IndexOf('完整文件在') -ge 0 })
        Assert-True ($guideLine.Count -ge 1) 'TC-215b: instructions 含「overview 摘录已内联；完整文件在 <path>」条目' $insJoined
        if ($guideLine.Count -ge 1) {
            Assert-True ($guideLine[0].IndexOf('overview.md') -ge 0) 'TC-215b: 指引条目携带完整文件路径（overview.md）' $guideLine[0]
        }
        $rq = Invoke-Flow @('-Command', 'handoff', '-Role', 'QA', '-TaskId', '4', '-Archive', $SnapDir)
        $qaIns = (@(@($rq.json.data.instructions)) -join ' ')
        $qaHasBan = $qaIns.IndexOf('禁止读取 design/') -ge 0
        $qaHasOverview = $qaIns.IndexOf('overview') -ge 0
        $qaHasReqSide = ($qaIns.IndexOf('需求侧') -ge 0 -or $qaIns.IndexOf('需求文档') -ge 0)
        Assert-True ($rq.exit -eq 0 -and $qaHasBan) 'TC-215b: QA 包 instructions 含「禁止读取 design/」' ($qaIns.Substring(0, [Math]::Min(200, $qaIns.Length)))
        Assert-True ($qaHasOverview -and $qaHasReqSide) 'TC-215b: QA 包 instructions 注明 overview 属需求侧（含 overview + 需求侧/需求文档 锚）' $qaIns

        # --- TC-225 (AC-6): snapshot fixture overview block <= 60 lines ---
        $lines = Get-OverviewContentLineCount $probe.json.data.overview
        Assert-True ($lines -le 60) 'TC-225: 夹具 overview 块内容行数 ≤ 60（行数口径=六字段内容按行拆分求和）' ("实际 {0} 行" -f $lines)

        # --- TC-245 (boundary): multi-task packet (no TaskId) ---
        $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-Archive', $SnapDir)
        Assert-True ($r.exit -eq 0) 'TC-245: 多 task 包（不带 TaskId）exit 0' ("exit=" + $r.exit)
        $mt = @($r.json.data.tasks)
        Assert-True ($mt.Count -eq 3) 'TC-245: CTO 面 3 条 task' ("count=" + $mt.Count)
        $to = Test-OverviewBlock $r.json.data
        Assert-True $to.ok 'TC-245: overview 块仍为顶层单块（只出一次）' $to.detail
        $cp2v = Test-ConfirmedPoints $mt[1].confirmedPoints $RSnap2
        Assert-True $cp2v.ok 'TC-245: task 2 confirmedPoints 各自过滤（9 项）' $cp2v.detail
        $cp3v = Test-ConfirmedPoints $mt[2].confirmedPoints $RSnap3
        Assert-True $cp3v.ok 'TC-245: task 3 confirmedPoints 各自过滤（6 项）' $cp3v.detail
        $tdM = Test-Dependents $mt[0].dependents @(
            @{ id = 2; titleAnchor = '角色流程'; noteAnchors = @('指针读取') },
            @{ id = 3; titleAnchor = '安装期'; noteAnchors = @('选项落到') }
        )
        Assert-True $tdM.ok 'TC-245: 多 task 包内 task 1 dependents 不变（id 2/3）' $tdM.detail

        # --- TC-250 (boundary): over-long section not truncated ---
        $r = Invoke-Flow @('-Command', 'handoff', '-Role', 'CTO', '-TaskId', '1', '-Archive', $LongDir)
        Assert-True ($r.exit -eq 0) 'TC-250: 超长段夹具 exit 0' ("exit=" + $r.exit)
        $bg = [string]$r.json.data.overview.background
        Assert-True ($bg.IndexOf('背景行 1') -ge 0 -and $bg.IndexOf('背景行 100') -ge 0) 'TC-250: 背景段 100 行保真不截断（含首行与末行）' ($bg.Substring(0, [Math]::Min(120, $bg.Length)))

        # --- TC-255 (判据 2): QA packet shape ---
        $rq = Invoke-Flow @('-Command', 'handoff', '-Role', 'QA', '-TaskId', '4', '-Archive', $SnapDir)
        Assert-True ($rq.exit -eq 0) 'TC-255: handoff -Role QA exit 0' ("exit=" + $rq.exit)
        $qt = @($rq.json.data.tasks)[0]
        Assert-True ($null -eq $qt.design) 'TC-255: QA 包 tasks[0].design 为 null（QA 独立性，现状行为保持）' ([string]$qt.design)
        $to = Test-OverviewBlock $rq.json.data
        Assert-True $to.ok 'TC-255: QA 包含 overview 块' $to.detail
    }

    Write-Output 'INFO  TC-260: 现有 handoff 相关测试回归面（验证模式执行：批跑 rdd-engine/tests 现有套件全绿）'
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

# ============================================================================
# summary + exit
# ============================================================================
$failCount = @($Results | Where-Object { -not $_.ok }).Count
$passCount = @($Results | Where-Object { $_.ok }).Count
Write-Output '=== SUMMARY ==='
Write-Output ("total={0} passed={1} failed={2} skipped={3}" -f ($passCount + $failCount), $passCount, $failCount, @($Skips).Count)
if ($failCount -gt 0) { exit 1 }
exit 0
