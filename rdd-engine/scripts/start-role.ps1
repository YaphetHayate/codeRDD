[CmdletBinding()]
param(
    # 非 Mandatory（start-role-usage）：无 -Role 时打印用法面并以退出码 1 结束
    # （比 PS 绑定错误对 agent 友好）；-Usage / -Help 同样打印用法面但退出码 0。
    # ValidateSet 照旧拦截非法角色名。
    [ValidateSet("PM", "CTO", "UX", "DEV", "QA", "EVAL", "PSE", "PLANNER", "AUDITOR")]
    [string]$Role = "",

    [int]$TaskId = -1,
    [string]$TaskJson = "",
    [string]$Handoff = "",
    [string]$RunId = "",
    [string]$Project = "",
    [string]$EmployeeId = "",
    [string]$PlusUrl = "http://127.0.0.1:8000",
    [string]$DshUrl = "",

    # goal-tree bridge-run marker (planner-callback-handoff): optional; the
    # delivery bridge's dispatch/auto-push injects the run/node ids so the
    # worker session can recognize the callback-to-Planner mode from its very
    # first turn. Absent (empty) → every backend's message stays byte-for-byte
    # identical to the pre-marker output (regression anchor).
    [string]$DirectId = "",
    [string]$GoalTreeRun = "",
    [string]$GoalTreeNode = "",

    # pointer-message task brief (dispatch-task-goal-anchoring): optional
    # goal-first statement of THE one task the target session must execute
    # (需求标题 + 阶段 + 开工认领命令), passed only by the delivery bridge's
    # dispatch/auto-push. Empty → zero injection; every backend's message stays
    # byte-for-byte identical to the pre-brief output (regression anchor).
    [string]$TaskBrief = "",

    # file-channel variant of -TaskBrief (dispatch-brief-file): goal-tree
    # dispatch passes an ASCII PATH to a UTF-8 brief file (the node's FULL
    # title+task) instead of the text itself — the goal-tree → start-role hop
    # crosses cmd.exe %* re-parsing, where unbounded rich text (%, &, |,
    # quotes, CJK) risks silent mangling; a short ASCII path is gauntlet-proof
    # (same content discipline as graft -TasksFile / report -CallbackFile /
    # start -GoalFile). Resolved once before any message builder; the content
    # REPLACES $TaskBrief verbatim. Absent (empty) → zero resolution,
    # byte-for-byte identical output (regression anchor, same contract as
    # -TaskBrief).
    [string]$TaskBriefFile = "",

    # goal-tree generic-run worker mode (planner-tree-dispatch): passed ONLY by
    # goal-tree.cmd -Command dispatch. The target session is a worker of a
    # NON-bridge tree run (module/ops subjects — no task.json archive exists),
    # so every backend's message becomes the self-sufficient worker pointer
    # (leaf claim → node task → leaf report) instead of the archive B2 form.
    # In this mode -TaskBrief carries the NODE TASK statement (goal-tree
    # dispatch composes it from the node's own title/task — single source).
    # Absent (unset) → every backend's message stays byte-for-byte identical
    # (regression anchor, same contract as -TaskBrief).
    [switch]$GoalTreeWorker,

    # Session title label override (planner-session-roster): optional label for
    # the off-tree direct-handoff shape (-Handoff / planner direct dispatch).
    # Empty → the label derives from the handoff file's basename. Affects ONLY
    # the structured title pinned onto the freshly created dsh session
    # (session.rename, user source); the pointer message is never touched.
    [string]$SessionLabel = "",

    # Task summary title (session-list-badges): optional one-line requirement
    # summary ("「<需求标题>」<阶段>") the delivery bridge derives from the
    # persisted node.task. Rides the TITLE channel (session.rename) so the
    # workspace row shows "role pill + chips + summary" instead of the legacy
    # text marker. Display-only, never a mission parameter; empty → the title
    # keeps the legacy marker shape (regression anchor).
    [string]$TaskSummary = "",

    # in-place session reuse (inplace-redo-session-reuse): optional target of a
    # RE-DELIVERY into an already-existing dsh session. With it set, the dsh
    # branch skips preset/workspace/session.create/badges/rename entirely and
    # session.prompt(queue)s the pointer straight into the existing session
    # (the original worker keeps its full context — the whole point of in-place
    # redo); non-dsh backends reject SESSION_REUSE_UNSUPPORTED up front (no
    # terminal window or Plus conversation can be re-entered by id). Absent
    # (empty) → every backend's behavior is byte-for-byte identical to the
    # pre-feature output (regression anchor).
    [string]$ExistingSessionId = "",

    # optional appendix segment appended to the pointer message tail (B2 尾段):
    # the redo pointer's failure list + re-report instructions ride here. The
    # goal-tree marker stays in place — A0/B2 prefix-semantic recognition
    # tolerates the trailing appendix. Absent (empty) → zero injection,
    # byte-for-byte identical output (regression anchor, same contract as
    # -TaskBrief/-TaskSummary).
    [string]$Appendix = "",

    # auto session-reuse opt-out (single-point-session-reuse): skip the dsh
    # auto-reuse gate below and force the CURRENT fresh-session behavior — the
    # designated escape hatch for the reentry-cap adjudication exit ② (换新会
    # 承接) and for any shape where the caller has already adjudicated the
    # fallback itself (rdd-flow reject's dead-anchor branch passes it). The
    # ANCHOR WRITE on the fresh session still happens (the new session becomes
    # the task×role anchor with a reset reentry count). Absent → the gate
    # applies only under its full condition set; every non-gated call keeps
    # byte-for-byte identical behavior (regression anchor).
    [switch]$NoReuse,

    # 用法面（start-role-usage）：打印参数签名与常用形态后退出 0。两个拼写等价
    # （-Usage / -Help——实录验证 agent 的第一本能是 -Help）。
    [switch]$Usage,
    [switch]$Help,

    # 新需求形态（planner-pm-raw-intent 显式形）：目标任务**尚无归档**（PM 立项通道）。
    # brief（-TaskBrief / -TaskBriefFile）成为唯一锚——彻底跳过归档解析，「最新归档」
    # 兜底永远不会把会话指向前一条不相关需求。要求 brief 非空；与 -TaskJson /
    # -TaskId / -GoalTreeWorker / -Role PLANNER 互斥。
    [switch]$NoArchive,

    # dsh sidebar lineage opt-out (session-group-root): create the target
    # session with NO parentSessionId — a top-level sidebar row outside every
    # requirement bundle (the explicit escape hatch for shapes that must NOT
    # nest, e.g. the sibling-PLANNER 代开). The DEFAULT is planner-centric
    # bundling: sessions launched BY a planner (bridge workers / tree-external
    # direct / the planner-first intake PM) hang under that PLANNER session
    # (the sidebar collapse centre), so the PM group shows only the PLANNER row
    # and folding the planner hides its workers. Without planner evidence the
    # legacy requirement-root bundling applies: every requirement has exactly
    # ONE group head = the PM session that CREATED the archive (recorded by
    # `rdd-flow init`; the first anchored handoff never becomes the root).
    # Non-dsh backends ignore this switch (they carry no session lineage).
    [switch]$NoLineage,

    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Step { param([string]$Message); Write-Host "[*] $Message" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Message); Write-Host "[+] $Message" -ForegroundColor Green }

# --- 机器可读结果行（direct-handoff-registration-closure #2）--------------------
# start-role 每次退出**恰好输出一行**前缀标记的结果（`[result] ` + 紧凑 JSON），且
# 恒为本次调用的最后一行（唯一豁免 -Usage / -Help：用法面不是交接）。规划者与桥接
# 回写按前缀取行，不再正则 / 肉眼抄人类可读输出；人类可读叙事一行不删（验收 6）。
# 消费规则：取**最后**一条匹配 `^\[result\]\s*(\{.*\})\s*$`、可 ConvertFrom-Json 且
# 含 status 的行（真行恒在末）——防 brief / tips 文本里的同前缀行伪造。字段表见
# rdd-engine/references/planner-guide.md「机器可读结果行」；机读面字段名冻结。
$script:StartRoleResultEmitted = $false

function Get-StartRoleResultLineage {
    # 血统透传（#1 的 Resolve-LineageOutcome state/archive/reason/notice → 机读面
    # outcome/archive/reason[/notice]）。DryRun 传意图态（Resolve-SessionLineageParent
    # 的 outcome 键）——两形态都认，notice 有则带、无则省略。
    param($Lineage, [string]$Archive)
    $obj = [ordered]@{ outcome = ""; archive = [string]$Archive; reason = "" }
    if ($null -eq $Lineage) { return $obj }
    $state = [string]$Lineage.state
    if ([string]::IsNullOrWhiteSpace($state)) { $state = [string]$Lineage.outcome }
    $obj['outcome'] = $state
    if (-not [string]::IsNullOrWhiteSpace([string]$Lineage.archive)) { $obj['archive'] = [string]$Lineage.archive }
    $obj['reason'] = [string]$Lineage.reason
    if (-not [string]::IsNullOrWhiteSpace([string]$Lineage.notice)) { $obj['notice'] = [string]$Lineage.notice }
    return $obj
}

function Get-StartRoleResultTitle {
    # 机读面 title 恒非空：钉住/欲钉标题（Get-PinnedTitle）→ 运行短名 → 角色名。
    # 无标记形态不钉标题时，短名就是侧栏可辨识标签（归档名去 deliver-/日期前缀）。
    param([string]$PinnedTitle, [string]$Archive)
    if (-not [string]::IsNullOrWhiteSpace($PinnedTitle)) { return $PinnedTitle }
    $name = [string]$Archive
    if ($name -match '^deliver-') { $name = $name.Substring(8) }
    if ($name -match '^\d{4}-\d{2}-\d{2}-') { $name = $name.Substring(11) }
    if (-not [string]::IsNullOrWhiteSpace($name)) { return $name }
    if (-not [string]::IsNullOrWhiteSpace($Role)) { return $Role }
    return ""
}

function Get-StartRoleResultError {
    # 失败态 error { code; message }（+ 可选域字段）；成功态 null。
    param([string]$Status, [string]$Code, [string]$Message, $Extra)
    if (@("done", "reused", "no-session", "dry-run") -contains $Status) { return $null }
    $err = [ordered]@{ code = [string]$Code; message = [string]$Message }
    if ($null -ne $Extra) { foreach ($k in @($Extra.Keys)) { $err[$k] = $Extra[$k] } }
    return $err
}

function Write-StartRoleResult {
    # 结果行本体。幂等：一次进程只发一行（首个退出点胜出，后续调用被忽略）。
    param(
        [string]$Status,
        [string]$SessionId = "",
        [string]$ParentSessionId = "",
        $Lineage = $null,
        [string]$Archive = "",
        [string]$Title = "",
        [string]$PointerMessage = "",
        [bool]$Reused = $false,
        [string]$ErrorCode = "",
        [string]$ErrorMessage = "",
        $Roster = $null,
        $ErrorExtra = $null
    )
    if ($script:StartRoleResultEmitted) { return }
    $script:StartRoleResultEmitted = $true
    # archive 延迟到「确有投递尝试」的形态才解析（rejected / no-session 无锚 →
    # ""）：避免「最新归档」兜底把无关归档写进拒绝态结果行（同 tips 5 的坑）。
    if ([string]::IsNullOrWhiteSpace($Archive) -and @("done", "reused", "prompt-failed", "dry-run", "preset-missing", "business", "unreachable") -contains $Status) {
        if (Get-Command Get-LineageAnchor -ErrorAction SilentlyContinue) {
            try { $Archive = [string](Get-LineageAnchor) } catch { $Archive = "" }
        }
    }
    $rosterObj = $(if ($null -ne $Roster) { $Roster } else { [ordered]@{ registered = $false; run_id = ""; reason = "not-applicable" } })
    $obj = [ordered]@{
        status          = $Status
        sessionId       = [string]$SessionId
        parentSessionId = [string]$ParentSessionId
        lineage         = (Get-StartRoleResultLineage -Lineage $Lineage -Archive $Archive)
        archive         = [string]$Archive
        title           = (Get-StartRoleResultTitle -PinnedTitle $Title -Archive $Archive)
        pointer_message = [string]$PointerMessage
        decision_refs   = @($script:sentDecisionRefs | Where-Object { $_ })
        reused          = $Reused
        backend         = $(if ([string]::IsNullOrWhiteSpace([string]$mode)) { "" } else { [string]$mode })
        role            = [string]$Role
        preset          = $(if ([string]::IsNullOrWhiteSpace($Role)) { "" } else { "rdd-" + $Role.ToLower() })
        run_id          = [string]$GoalTreeRun
        node_id         = [string]$GoalTreeNode
        roster          = $rosterObj
        error           = (Get-StartRoleResultError -Status $Status -Code $ErrorCode -Message $ErrorMessage -Extra $ErrorExtra)
    }
    $json = ""
    try { $json = ($obj | ConvertTo-Json -Depth 6 -Compress) } catch { $json = "" }
    if (-not [string]::IsNullOrWhiteSpace($json)) { Write-Host ("[result] " + $json) }
}

function Write-Err {
    # 派发前校验拒绝（exit 1）：人类可读 [x] 行 + 机读结果行 status=rejected。
    # -Code 只带**既有**错误码（PLANNER_RUN_ACTIVE / SESSION_REUSE_UNSUPPORTED …）；
    # 裸参数校验拒绝无既有码 → "" + 文本（不为无码拒绝新造码名）。
    param([string]$Message, [string]$Code = "")
    Write-Host "[x] $Message" -ForegroundColor Red
    Write-StartRoleResult -Status "rejected" -ErrorCode $Code -ErrorMessage $Message
    exit 1
}

# --- 用法面（start-role-usage）--------------------------------------------------
# 免读千行源码即可拿到参数签名；完整语义以各参数上方注释为准。
function Show-Usage {
    Write-Host @"
用法: start-role.cmd -Role <PM|CTO|UX|DEV|QA|EVAL|PSE|PLANNER|AUDITOR> [选项]
      -Usage / -Help 打印本说明（退出码 0）；无 -Role 同样打印本说明但退出码 1。

常用形态:
  PM 立项（新需求，尚无归档）:
    start-role.cmd -Role PM -NoArchive -TaskBriefFile <brief文件> -DryRun     # 先验指针再实发
  交付链节点交接（由 delivery-bridge 自动调用，一般不手敲）:
    start-role.cmd -Role DEV -TaskId 3 -TaskJson <task.json> -GoalTreeRun <id> -GoalTreeNode n4
  通用树 worker（由 goal-tree dispatch 自动调用）:
    start-role.cmd -Role DEV -GoalTreeWorker -GoalTreeRun <id> -GoalTreeNode n4 -TaskBriefFile <file>
  树外直交:  start-role.cmd -Role EVAL -Handoff <brief文件> [-SessionLabel <标签>]
  PLANNER:   start-role.cmd -Role PLANNER -TaskJson <task.json>   或   -Role PLANNER -RunId <id>

参数速览:
  -Role            目标角色（必填）
  -TaskId          归档任务号（>=1，配合归档锚定）
  -TaskJson        显式归档路径（单任务必须显式指定；新需求请改用 -NoArchive 显式绕开；直交时显式给出才算「有锚」）
  -NoArchive       新需求形态：brief 为唯一锚，跳过归档解析（需 -TaskBrief/-TaskBriefFile）
  -TaskBrief       任务简报（仅 ASCII 短语；CJK 富文本必走 -TaskBriefFile 文件通道）
  -TaskBriefFile   简报文件（UTF-8，内容逐字替换 -TaskBrief——防 cmd 重解析静默损坏）
  -Handoff         树外直交 brief 文件（规划者发起→挂规划者会话下（规划者子组）；非规划者须同时给 -TaskJson/-TaskId 才归该归档需求组，否则挂发起会话并提示修法）
  -GoalTreeRun / -GoalTreeNode / -GoalTreeWorker   goal-tree 派发三件套（引擎代传）
  -SessionLabel / -TaskSummary    dsh 会话标题 / 任务摘要（仅显示层）
  -ExistingSessionId / -Appendix  既有会话复用 / 重做附录（引擎代传）
  -NoReuse         跳过自动会话复用门强制新建会话（重入触顶裁决出口② / 调用方已裁定回退时用）
  -NoLineage      dsh 会话建为侧栏顶层行（默认：规划者发起的会话归规划者子组；否则组头 = 创建该归档的 PM 会话，init 登记；见 transition-guide dsh 后端）
  -EmployeeId      Plus 后端员工 UUID（必填）
  -DshUrl / -PlusUrl   后端地址覆盖（缺省自动判后端：RDD_RUNTIME=app→Plus；DSH_WEB_URL→dsh；否则 CLI）
  -Project         项目根覆盖（缺省=项目根定位链）
  -RunId           PLANNER 续跑 run
  -DryRun          只打印指针不实发（三种后端均支持）
"@ 
}

if ($Usage -or $Help) { Show-Usage; exit 0 }
if ([string]::IsNullOrWhiteSpace($Role)) { Show-Usage; Write-Err "缺少 -Role（必填）。" }

# Resolve-RepoRoot - project-root location chain (git-optional; protocol source:
# rdd-engine/references/engine-location.md, "Project-root location chain"). Fixed order:
#   1. $env:RDD_PROJECT_ROOT          explicit override; invalid path -> fail-loud
#   2. git rev-parse --show-toplevel  most accurate: worktree / submodule / GIT_DIR
#   3. nearest .git ancestor          filesystem twin of (2) when git is missing or
#                                     refuses the repo (dubious ownership)
#   4. nearest .rdd/install.json ancestor  anchors non-git projects back onto their
#                                     coderdd-init root when run from a subdirectory
#   5. cwd                            final fallback - same rule as the dsh plugin's
#                                     findRepoRoot (one mental model across the ecosystem)
# (2)+(3) keep every existing git project byte-identical (regression anchor);
# (4)+(5) only rescue trees where git says "not a repository".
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

function Resolve-ProjectRoot {
    if ($Project) {
        if (-not (Test-Path -LiteralPath $Project -PathType Container)) { Write-Err "项目根不存在: $Project" }
        return (Resolve-Path -LiteralPath $Project).Path
    }
    return (Resolve-RepoRoot)
}

function Find-OpencodeExecutable {
    # 优先返回可直接执行的封装：.cmd / .exe / .bat
    # 跳过 .ps1 —— Windows 无法将 .ps1 作为 exe 直接启动（错误 0x800700c1）
    foreach ($name in @("opencode.cmd", "opencode.exe", "opencode.bat")) {
        $found = Get-Command $name -ErrorAction SilentlyContinue
        if ($found) { return $found.Name }
    }
    $oc = Get-Command opencode -ErrorAction SilentlyContinue | Where-Object { $_.Extension -ne ".ps1" } | Select-Object -First 1
    if ($oc) { return $oc.Name }
    return $null
}

function Resolve-AbsolutePath {
    param([string]$Path, [string]$Root)
    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    if (-not ([System.IO.Path]::IsPathRooted($Path))) {
        $Path = Join-Path $Root $Path
    }
    return (Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue).Path
}

function Test-ActiveDeliveryRun {
    # PLANNER uniqueness guard (planner-uniqueness-callback): probe whether the
    # archive named by $TaskJsonAbs already has an ACTIVE delivery run. Probe
    # path = the public goal-tree status CLI as a child process (black-box
    # style, no internal state-file coupling); RunId is the bridge's frozen
    # convention deliver-<archive-name>. Returns:
    #   $null                     probe itself failed      → caller fails OPEN
    #   @{ active = $false; ... } run answered "not found" → proceed normally
    #   @{ active = $true;  ... } active run facts         → caller rejects
    # (fail-open rationale: this gate is an auxiliary front line; the
    # command-level RUN_EXISTS / LEASE_HELD guards remain the hard backstop,
    # and failing closed would block legitimate PM-driven takeovers.)
    param([string]$TaskJsonAbs)

    $archiveName = Split-Path -Leaf (Split-Path -Parent $TaskJsonAbs)
    $runId = "deliver-$archiveName"
    $goalTreeCmd = Join-Path $PSScriptRoot "goal-tree.cmd"
    if (-not (Test-Path -LiteralPath $goalTreeCmd -PathType Leaf)) { return $null }

    $output = ""
    try {
        # stdout only: the CLI emits its JSON (success AND error objects) on
        # stdout and signals via exit code; stderr stays on the console.
        $output = (& $goalTreeCmd -Command status -RunId $runId) -join "`n"
    } catch {
        return $null
    }
    if ([string]::IsNullOrWhiteSpace($output)) { return $null }

    try {
        $parsed = $output | ConvertFrom-Json
    } catch {
        return $null
    }
    if (-not $parsed) { return $null }

    if (-not [bool]$parsed.success) {
        # RUN_NOT_FOUND is a definite "no active run" answer; any other error
        # code is a probe self-failure → fail open at the caller.
        if ([string]$parsed.error.code -eq "RUN_NOT_FOUND") {
            return @{ active = $false; runId = $runId }
        }
        return $null
    }

    $data = $parsed.data
    $nodes = $data.nodes
    return @{
        active   = ([string]$data.state -ne "concluded")
        runId    = $runId
        state    = [string]$data.state
        goal     = [string]$data.goal
        total    = [int]$nodes.total
        pending  = @($nodes.pending).Count
        claimed  = @($nodes.claimed).Count
        reported = @($nodes.reported).Count
        done     = @($nodes.done).Count
        pruned   = @($nodes.pruned).Count
    }
}

function Get-PlannerLeaseHolder {
    # Advisory-only read of the bridge-written lease sidecar for the resume
    # hint (planner-lease.json is a delivery-bridge artifact, not goal-tree
    # internal state — reading it here keeps the status-CLI probe as the only
    # goal-tree coupling). Returns "" whenever anything is off; the hint
    # degrades silently and never blocks the resume path.
    param([string]$Root, [string]$RunId)

    try {
        $leasePath = Join-Path $Root ".rdd\goal-trees\$RunId\planner-lease.json"
        if (-not (Test-Path -LiteralPath $leasePath -PathType Leaf)) { return "" }
        $lease = Get-Content -LiteralPath $leasePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $holder = [string]$lease.holder
        if ([string]::IsNullOrWhiteSpace($holder)) { return "" }
        return $holder
    } catch {
        return ""
    }
}

function Get-GoalTreeMarker {
    # goal-tree bridge-run marker segment (planner-callback-handoff): appended to
    # the message tail in ALL three backends (CLI prefill / Plus request body /
    # dsh prompt) whenever the caller passed -GoalTreeRun. The worker role's A0
    # pointer recognition tolerates the extra suffix; the skills' dual-channel
    # mode check (marker OR bridge-claim context) then routes completion to the
    # report-back-to-Planner branch instead of the 4-step direct handoff. Empty
    # input returns "" so unmarked invocations stay byte-for-byte unchanged.
    if ([string]::IsNullOrWhiteSpace($GoalTreeRun)) { return "" }
    $nodePart = ""
    if (-not [string]::IsNullOrWhiteSpace($GoalTreeNode)) { $nodePart = " node=$GoalTreeNode" }
    return " goal-tree-run=$GoalTreeRun$nodePart"
}

function Get-TaskBriefSegment {
    # Pointer-message task-brief segment (dispatch-task-goal-anchoring): the
    # goal-first statement ("本次唯一任务：…。需求文档：…。开工先领取节点：…。")
    # injected between the message base and the goal-tree marker — the marker
    # stays LAST (A0/B2 prefix-semantic recognition depends on the tail order,
    # and the marker must remain the message's trailing anchor). Same shape
    # contract as Get-GoalTreeMarker above: empty input returns "" so unbriefed
    # invocations stay byte-for-byte unchanged.
    if ([string]::IsNullOrWhiteSpace($TaskBrief)) { return "" }
    return " $TaskBrief"
}

function Get-AppendixSegment {
    # Pointer-message appendix segment (inplace-redo-session-reuse): the redo
    # instruction block appended AFTER the goal-tree marker — the reuse carrier's
    # re-anchoring payload (failure list + re-report command). It rides only
    # re-deliveries into existing sessions; empty input returns "" so every
    # unappended invocation stays byte-for-byte unchanged (regression anchor,
    # same contract as Get-TaskBriefSegment).
    if ([string]::IsNullOrWhiteSpace($Appendix)) { return "" }
    return " $Appendix"
}

function Get-IntakeCallbackSegment {
    # Intake-callback segment (planner-pm-raw-intent 回投半): rides ONLY the
    # dsh NoArchive pointer when the harness injected DSH_SESSION_ID — the
    # PM 立项 intake was pulled by THAT planner session, so completion must be
    # delivered back into it (start-role -Role PLANNER -ExistingSessionId …
    # session.prompts the takeover pointer in-place) for the planner to run its
    # routing disposition (planner-guide.md §一 路由拒绝 / PM 锚定前提).
    # Triage context is preserved by returning to the same session across all
    # dispositions (self-takeover / 结构化档 / 路由拒绝 / 显式代开). Absent
    # (non-dsh / no env) → "" keeps every other message byte-for-byte unchanged
    # (regression anchor, same contract as the segments above). Stays AHEAD of
    # the marker (marker remains the trailing anchor).
    if ($mode -ne "dsh") { return "" }
    if ([string]::IsNullOrWhiteSpace($env:DSH_SESSION_ID)) { return "" }
    $sid = $env:DSH_SESSION_ID
    return " 【立项回调协议】本次立项由规划者会话 $sid 发起：归档完成后**把接管指针投回本会话由其做路由裁定**——裁定为自接管则执行 start-role.cmd -Role PLANNER -ExistingSessionId $sid -TaskJson <新归档task.json>（可先 -DryRun 验指针）接续 promulgate；裁定为结构化档（模块/运维）则按 planner-guide.md §一 PM 锚定前提以归档为锚 goal-tree start -GoalRoot -GoalFile <归档>/requirements/overview.md（桥接链不启动）；裁定为异关注点则按 §一 路由拒绝块处置；裁定为平级规划者代开则在显式许可下执行 -Role PLANNER -TaskJson <新归档> -NoLineage（**-NoLineage 已落地**：代开规划者会话为侧栏顶层行，不并入本会话打包组）。"
}

function Build-GoalTreeWorkerMessage {
    # goal-tree generic-run worker pointer (planner-tree-dispatch): the whole
    # message is self-sufficient — run/node identity, THE one task (-TaskBrief
    # carries the node task statement composed by goal-tree dispatch from the
    # node's own title/task), and the hard-ordered tree protocol (leaf claim →
    # task → leaf report). No archive resolution happens in this mode: the
    # subjects behind generic runs (module work, ops tasks) have no task.json.
    # The goal-tree marker still rides the tail (same trailing-anchor contract
    # as the archive forms — role-side A0 recognition tolerates the mode).
    if ($Role -eq "PLANNER") {
        Write-Err "-GoalTreeWorker 不适用于 PLANNER（规划者是树维护者，不是 worker）。"
    }
    if ([string]::IsNullOrWhiteSpace($GoalTreeRun) -or [string]::IsNullOrWhiteSpace($GoalTreeNode)) {
        Write-Err "-GoalTreeWorker 需要 -GoalTreeRun 与 -GoalTreeNode 同时非空（由 goal-tree dispatch 传入）。"
    }
    $roleLower = $Role.ToLower()
    $taskPart = ""
    if (-not [string]::IsNullOrWhiteSpace($TaskBrief)) {
        # the brief may already end in a full stop (file-channel task text);
        # trim sentence enders so the 「本次唯一任务：…。」 wrapper never doubles them
        $taskPart = "本次唯一任务：$($TaskBrief.TrimEnd('。', '．', '.', '！', '!', '？', '?'))。"
    }
    # Layered layout (identity / work order / protocol): same content contract
    # as the legacy single-line pointer — every load-bearing substring (identity
    # sentence, 本次唯一任务 lead, hard-ordered steps with the exact CLI
    # commands, guide pointer, tail marker) is preserved verbatim; only the
    # carriage returns change. The work-order layer carries a precedence note
    # because the full-text brief (file channel) coexists with the claim
    # response's node view: claim stays the canonical read (deps/dep_note
    # freshness), and a rejected claim voids the pre-injected copy (race →
    # re-pick via next, whose response carries each candidate's full task).
    return ("你是 goal-tree「$GoalTreeRun」的 worker（角色 $Role），负责节点 $GoalTreeNode（worker label: $roleLower）。`n" +
        "`n" +
        "## 工单（预注入副本）`n" +
        "> 认领成功后以 claim 响应的 node 视图为准（含最新 deps 与 dep_note）；本副本仅供开工前建立上下文，claim 被拒时即作废。`n" +
        "`n" +
        "$taskPart`n" +
        "`n" +
        "## 执行协议（硬顺序）`n" +
        "1) 领取节点（会话第一动作）：goal-tree-leaf.cmd -Command claim -RunId $GoalTreeRun -NodeId $GoalTreeNode -Worker $roleLower -DispatchId <唤醒消息中的派发编号>" +
        "（被拒即停止，不改领其他节点）；`n" +
        "2) 按任务与你的角色方法执行，证据引用范围以该 run 的 ref_roots 为准（越界引用会被引擎拒采）；`n" +
        "3) 回写回调（先写文件后提交）：`n" +
        "   a. 完整过程写 .rdd/goal-trees/$GoalTreeRun/report/workers/$GoalTreeNode.md（回调的 full_report 指向它）；`n" +
        "   b. 回调 JSON 按 rdd-engine/references/goal-tree-guide.md 回调契约构造（verdict/confidence/summary≤600字符/citations/next_suggestion）；`n" +
        "   c. goal-tree-leaf.cmd -Command report -RunId $GoalTreeRun -Worker $roleLower -ClaimId <claim_id> -CallbackFile <cb.json>；`n" +
        "4) 回读 report 输出的 validation 字段（invalid→按 reasons 修正后重新 report；downgraded→正常入账）；claim/report 之外的树变更都由规划者负责。`n" +
        (Get-GoalTreeMarker).TrimStart())
}

# === targeted tips (tips-startup-injection, v2 collision-driven) ================
# Zero config (same policy as the tips CLI): the seat caps and the segment
# copy are embedded constants — no switch, no env var, no new start-role param.
# Injection is EARNED, never granted at record time (tips v2): the eligible
# pool is collision-proven / pinned entries (status active|pinned) capped at
# $TipsEvergreenCap, plus $TipsTrialCap newest latent entries on trial — the
# trial seats give fresh lessons a chance to be recognized as duplicates
# (a collide earns them a permanent seat).
$TipsEvergreenCap = 8
$TipsTrialCap = 2

function Write-TipsDegradedWarning {
    # tips are a prompt-layer gain, never a mission parameter: ANY fetch
    # failure degrades to this console warning + zero injection and never
    # blocks the handoff (same display-layer-degradation family as the
    # title/badge pins; task params stay fail-loud on purpose).
    param([string]$Reason)
    Write-Host "[!] 定向 tips 注入降级：$Reason——本次指针消息不携带 tips 段，交接不受影响" -ForegroundColor Yellow
}

function Get-RoleTips {
    # Black-box fetch of the entries targeted at $TargetRole through the
    # public CLI — same child-process probe style as Test-ActiveDeliveryRun
    # (goal-tree probe). Both sides pin UTF-8 (tips.cmd chcp 65001 + tips.ps1
    # console encoding; this script's own UTF-8 console decodes the child
    # stdout), so CJK titles survive the capture intact. Returns the entries
    # array; ANY failure (missing CLI, empty output, non-JSON, success=false —
    # incl. CORRUPT_ENTRY exit 3, whose message names the broken file)
    # degrades to a warning + empty array.
    param([string]$TargetRole)
    $tipsCmd = Join-Path $PSScriptRoot "tips.cmd"
    if (-not (Test-Path -LiteralPath $tipsCmd -PathType Leaf)) {
        Write-TipsDegradedWarning ("tips CLI 缺失（{0}，引擎安装不完整）" -f $tipsCmd)
        return @()
    }
    $output = ""
    # Pin the child's store root to THIS handoff's $root. The CLI's own
    # cwd/env chain would otherwise resolve whichever repo the caller sits
    # in: with -Project <A> launched from a checkout of B, B's tips and
    # B-relative pointers leaked into A's pointer message (cross-module
    # root seam, found by the n9 integration pass). RDD_PROJECT_ROOT is
    # the CLI's documented override link (engine-location.md chain link 1);
    # the previous value is restored so the caller's env stays untouched.
    $prevRoot = $env:RDD_PROJECT_ROOT
    $env:RDD_PROJECT_ROOT = $root
    try {
        # stdout only: the CLI emits its JSON envelope (success AND error
        # shapes alike) on stdout and signals via exit code.
        $output = (& $tipsCmd -Command list -Role $TargetRole) -join "`n"
    }
    catch {
        Write-TipsDegradedWarning ("tips 查询子进程失败（{0}）" -f $_.Exception.Message)
        return @()
    }
    finally {
        if ([string]::IsNullOrEmpty($prevRoot)) { Remove-Item Env:\RDD_PROJECT_ROOT -ErrorAction SilentlyContinue }
        else { $env:RDD_PROJECT_ROOT = $prevRoot }
    }
    if ([string]::IsNullOrWhiteSpace($output)) {
        Write-TipsDegradedWarning "tips 查询无 stdout 输出"
        return @()
    }
    $parsed = $null
    try { $parsed = $output | ConvertFrom-Json } catch { }
    if (-not $parsed) {
        Write-TipsDegradedWarning "tips 查询输出不是 JSON 信封"
        return @()
    }
    if (-not [bool]$parsed.success) {
        Write-TipsDegradedWarning ("tips 查询失败（{0}: {1}）" -f [string]$parsed.error.code, [string]$parsed.error.message)
        return @()
    }
    if ($null -eq $parsed.data -or $null -eq $parsed.data.entries) { return @() }
    return @($parsed.data.entries)
}

function Get-TipsSegment {
    # Pointer-message targeted-tips segment (tips-startup-injection v2):
    # injected after the base sentence + handoff pointer and BEFORE the task
    # brief; the goal-tree marker keeps its trailing-anchor position. Shape
    # (seat contract, tips v2): a lead line naming the two pools — collision-
    # proven / pinned evergreen lessons (status active|pinned, capped at
    # $TipsEvergreenCap) + newest latent lessons on trial (capped at
    # $TipsTrialCap, each trial line prefixed "[新] ") — ONE numbered title
    # line per entry ("N. <title>"); the ordinal is the LLM-facing reference
    # key, the long entry id never enters the reading flow — + a single
    # quarantined pointer line freezing the number->file mapping inside the
    # message itself (a mid-session tip add cannot silently renumber what
    # this session already saw; it also freezes WHICH tips this session saw,
    # so a later collide can stamp sawTip truthfully), + an overflow hint
    # only when more exist. The entries arrive in list order (count DESC ->
    # recordedAt DESC -> id DESC): evergreen seats fill by collision
    # evidence, trial seats by recency. Entries lacking a status field (an
    # older tips CLI) count as evergreen — an upgrade seam never zeroes the
    # injection. Empty input returns "" so tip-less projects keep the
    # message byte-for-byte identical (regression anchor, same contract as
    # Get-TaskBriefSegment).
    param([array]$Entries, [string]$TargetRole)
    if (-not $Entries -or @($Entries).Count -eq 0) { return "" }
    $evergreenPool = @($Entries | Where-Object { $null -eq $_.status -or $_.status -eq "active" -or $_.status -eq "pinned" })
    $latentPool = @($Entries | Where-Object { $_.status -eq "latent" })
    $ev = @($evergreenPool | Select-Object -First $TipsEvergreenCap)
    $tr = @($latentPool | Select-Object -First $TipsTrialCap)
    $shown = @($ev) + @($tr)
    if ($shown.Count -eq 0) { return "" }
    $lines = @(("【定向 tips（{0}）——开工前先通读：以下 {1} 条为踩坑教训（{2} 条碰撞验证/置顶的常青教训 + {3} 条待碰撞验证的最新教训），详情按序号查末行指针】" -f $TargetRole, $shown.Count, $ev.Count, $tr.Count))
    for ($i = 0; $i -lt $shown.Count; $i++) {
        $marker = ""
        if ($i -ge $ev.Count) { $marker = "[新] " }
        $lines += ("{0}. {1}{2}" -f ($i + 1), $marker, ([string]$shown[$i].title))
    }
    $pointers = for ($j = 0; $j -lt $shown.Count; $j++) { "{0}={1}" -f ($j + 1), [string]$shown[$j].path }
    $lines += "详情指针：" + ($pointers -join "；")
    $hidden = ($evergreenPool.Count - $ev.Count) + ($latentPool.Count - $tr.Count)
    if ($hidden -gt 0) {
        $lines += ("（另有 {0} 条未列出，可经 tips.cmd -Command list -Role {1} 查看全量）" -f $hidden, $TargetRole)
    }
    return "`n" + ($lines -join "`n") + "`n"
}

function ConvertTo-RunShortName {
    # planner-session-roster: sidebar-friendly short name of a delivery run —
    # "deliver-2026-09-20-planner-session-roster" -> "planner-session-roster"
    # (run id minus the deliver- prefix, archive name minus its date prefix).
    param([string]$Raw)
    if ([string]::IsNullOrWhiteSpace($Raw)) { return "" }
    $archiveName = $Raw -replace '^deliver-', ''
    return ($archiveName -replace '^\d{4}-\d{2}-\d{2}-', '')
}

function Get-RunShortName {
    # planner-session-roster: resolve the run short name from the invocation's
    # own params. Priority: -RunId (PLANNER resume shape) -> -TaskJson / latest
    # archive name (PLANNER takeover shape). Degrades to "" (the caller then
    # skips the rename entirely) — the title is display-only, never a mission
    # parameter.
    if (-not [string]::IsNullOrWhiteSpace($RunId)) {
        return (ConvertTo-RunShortName $RunId)
    }
    $taskJsonAbs = $null
    if (-not [string]::IsNullOrWhiteSpace($TaskJson)) {
        $taskJsonAbs = Resolve-AbsolutePath -Path $TaskJson -Root $root
    }
    else {
        $taskJsonAbs = ""
    }
    if (-not $taskJsonAbs) { return "" }
    return (ConvertTo-RunShortName (Split-Path -Leaf (Split-Path -Parent $taskJsonAbs)))
}

function Get-DirectHandoffLabel {
    # 「直交」标签单一派生点：-SessionLabel 优先，否则取 brief 文件名（去扩展名）。
    # Get-SessionTitle 的 [直交] 标题、Get-SessionBadges 的 rdd:direct 判定、#2 的
    # 花名册自动登记三处共用（同源 = 标题里的标签与花名册 label 恒一致）。
    if (-not [string]::IsNullOrWhiteSpace($SessionLabel)) { return $SessionLabel.Trim() }
    if ([string]::IsNullOrWhiteSpace($Handoff)) { return "" }
    $leaf = Split-Path -Leaf ($Handoff.Trim())
    return [System.IO.Path]::GetFileNameWithoutExtension($leaf)
}

function Get-SessionTitle {
    # planner-session-roster: the structured, distinguishing title pinned onto
    # the freshly created dsh session (session.rename appends a user-source
    # title event, which pins the title against first-message auto-regeneration
    # — the pointer message is the SAME for every dispatch, so auto titles
    # would collapse the whole run into identical sidebar entries). Shapes, in
    # priority order:
    #   PLANNER body     "<run短名>"（PLANNER 身份由 preset 角色胶囊承载——见 Get-SessionBadges v2）
    #   bridge dispatch  "[<run短名>] T<#>·<角色>·<节点>"   (-GoalTreeRun shape)
    #   off-tree direct  "[直交] <标签>·<角色>"            (-Handoff / -SessionLabel)
    # Returns "" for the unmarked plain handoff (no goal-tree marker, no
    # handoff, no label) — those invocations stay byte-for-byte identical to
    # the pre-feature behavior (regression anchor: no rename call at all, no
    # roster side effects). Title info comes ONLY from existing params; length
    # normalization is the host's business (rename rejects only empty titles).
    if ($Role -eq "PLANNER") {
        $short = Get-RunShortName
        if (-not $short) { return "" }
        return $short
    }
    if (-not [string]::IsNullOrWhiteSpace($GoalTreeRun)) {
        $short = ConvertTo-RunShortName $GoalTreeRun
        if (-not $short) { return "" }
        $parts = @()
        if ($TaskId -ge 1) { $parts += "T$TaskId" }
        $parts += $Role
        if (-not [string]::IsNullOrWhiteSpace($GoalTreeNode)) { $parts += $GoalTreeNode }
        return "[{0}] {1}" -f $short, ($parts -join '·')
    }
    $handoffPresent = -not [string]::IsNullOrWhiteSpace($Handoff)
    $labelPresent = -not [string]::IsNullOrWhiteSpace($SessionLabel)
    if ($handoffPresent -or $labelPresent) {
        $label = Get-DirectHandoffLabel
        if ([string]::IsNullOrWhiteSpace($label)) { return "" }
        return "[直交] $label·$Role"
    }
    return ""
}

function Get-SessionBadges {
    # session-list-badges v2 (user ruling 2026-09-24): the DSH row renderer
    # derives the role identity pill from the session's live agent preset
    # (rdd-<role>, enum-only text, one distinct glyph per role) — dispatched
    # AND user-created role sessions show it with no badge write at all.
    # setBadges therefore no longer carries role text; it writes only the
    # structural facts the preset cannot know:
    #   PLANNER body     (none — the preset pill covers the identity)
    #   bridge dispatch  rdd:task(T#) [+ rdd:node(<节点>)]（值链文字）
    #   off-tree direct  rdd:direct（无 label：渲染为纯 ▶ 标记；自定义标签只留在钉住标题里）
    # Returns @() whenever nothing structural rides along — zero badges, zero
    # setBadges calls, behavior byte-for-byte identical to the pre-feature
    # output (regression anchor, same contract as Get-SessionTitle's "" return).
    $badges = @()
    if ($Role -eq "PLANNER") {
        return $badges
    }
    if (-not [string]::IsNullOrWhiteSpace($GoalTreeRun)) {
        if ($TaskId -ge 1) { $badges += @{ kind = "rdd:task"; label = "T$TaskId" } }
        if (-not [string]::IsNullOrWhiteSpace($GoalTreeNode)) { $badges += @{ kind = "rdd:node"; label = $GoalTreeNode } }
        return $badges
    }
    $handoffPresent = -not [string]::IsNullOrWhiteSpace($Handoff)
    $labelPresent = -not [string]::IsNullOrWhiteSpace($SessionLabel)
    if ($handoffPresent -or $labelPresent) {
        # Same label validity gate as Get-SessionTitle's 直交 shape (one derivation
        # point: Get-DirectHandoffLabel). An empty label means no marker at all
        # (no title, no badge — the regression anchor stays byte-identical).
        if (-not [string]::IsNullOrWhiteSpace((Get-DirectHandoffLabel))) {
            $badges += @{ kind = "rdd:direct" }
        }
    }
    return $badges
}

function Get-PinnedTitle {
    # session-list-badges: the title text the rename RPC actually pins, given
    # the legacy marker title, the badge pin verdict, and the optional task
    # summary. Badges pinned → the summary alone replaces the marker text (the
    # chips carry the structure now, freeing the whole 80-byte budget for the
    # requirement line); badges failed → one-shot degraded concatenation keeps
    # the structural facts alive in text form (single rename, no second
    # overwrite); no badges → the legacy shape stands unchanged.
    param([string]$LegacyTitle, [bool]$BadgesPinned, [string]$Summary)
    if ([string]::IsNullOrWhiteSpace($Summary)) { return $LegacyTitle }
    if ($BadgesPinned) { return $Summary.Trim() }
    if ($LegacyTitle) { return "$LegacyTitle $($Summary.Trim())" }
    return $Summary.Trim()
}

function Build-PromptMessage {
    # 优先级：Handoff 模式 > TaskId 模式 > 纯角色激活
    # 路径不套内层引号（避免 wt 参数解析中断）；LLM 按文本读取路径
    $roleLower = $Role.ToLower()
    $base = "/rdd-$roleLower"

    # PLANNER 自举式指针：规划者（PLANNER）是引擎编排形态而非角色卡（无 /rdd-planner
    # 斜杠命令可加载），CLI 预填消息本身携带身份引导——指向 planner-guide.md。
    if ($Role -eq "PLANNER") {
        if (-not [string]::IsNullOrWhiteSpace($RunId)) {
            return "你是 RDD PLANNER（规划者）。先读 rdd-engine/references/planner-guide.md，需接管时先 lease -Acquire -Takeover，然后执行 delivery-bridge resume -RunId $RunId 续跑交付。"
        }
        $taskJsonAbs = if (-not [string]::IsNullOrWhiteSpace($TaskJson)) {
            Resolve-AbsolutePath -Path $TaskJson -Root $root
        } else {
            ""
        }
        if (-not $taskJsonAbs) {
            Write-Err "未找到 task.json。请用 -TaskJson 显式指定，或确保 .rdd/changes/archive/ 下有归档。"
        }
        return "你是 RDD PLANNER（规划者）。先读 rdd-engine/references/planner-guide.md；接管后先按 rdd-engine/references/review-input-template.md 机械模板派需求审视子代理（独立上下文，禁转述），结论呈用户后用 delivery-bridge promulgate -TaskJson $taskJsonAbs -ReviewMode subagent 接管该归档的整批交付。-ReviewMode 不可省：省略即 legacy 链，设计审查为会话节点、需真实 AUDITOR 会话结算，dsh 默认 preset 面不可派发。"
    }

    # goal-tree generic-run worker mode (planner-tree-dispatch): self-sufficient
    # worker pointer instead of the archive form — CLI prefill IS the message.
    if ($GoalTreeWorker) {
        return Build-GoalTreeWorkerMessage
    }

    if (-not [string]::IsNullOrWhiteSpace($Handoff)) {
        $abs = Resolve-AbsolutePath -Path $Handoff -Root $root
        if (-not $abs) { Write-Err "Handoff 文件不存在: $Handoff" }
        return "$base handoff=$abs$(Get-GoalTreeMarker)"
    }

    if ($TaskId -ge 1) {
        $taskJsonAbs = if (-not [string]::IsNullOrWhiteSpace($TaskJson)) {
            Resolve-AbsolutePath -Path $TaskJson -Root $root
        } else {
            ""
        }
        if (-not $taskJsonAbs) {
            Write-Err "未找到 task.json。请用 -TaskJson 显式指定，或确保 .rdd/changes/archive/ 下有归档。"
        }
        # order = base + brief segment + marker segment; marker stays last
        # (Handoff / PLANNER branches above stay unbriefed — bridge dispatches
        # use TaskId mode only)
        return "$base TaskId=$TaskId task=$taskJsonAbs$(Get-TaskBriefSegment)$(Get-GoalTreeMarker)"
    }

    # new-requirement intake (planner-pm-raw-intent 显式形): brief-only prefill —
    # archive resolution is skipped entirely (an older, unrelated archive can
    # never leak into the prefill); the framing prefix tells the role the
    # archive does not exist yet and is ITS to create.
    if ($NoArchive) {
        return "$base 新需求（尚无归档——归档由你创建，勿处理既有归档）$(Get-TaskBriefSegment)$(Get-GoalTreeMarker)"
    }

    # pure-role activation (planner-pm-raw-intent): a raw-intent brief rides the
    # prefill — the PM 立项 channel, where the planner passes the user's
    # requirement verbatim and no archive exists yet. Empty brief keeps this
    # return byte-for-byte with the legacy unbriefed shape.
    return "$base$(Get-TaskBriefSegment)$(Get-GoalTreeMarker)"
}

function Test-WindowsTerminal { return [bool](Get-Command wt.exe -ErrorAction SilentlyContinue) }

function Resolve-RuntimeMode {
    # Plus injects RDD_RUNTIME=app into the opencode server subprocess; that env
    # propagates to every agent/tool spawned inside the app (including this
    # script). A dsh (Web GUI) session instead injects DSH_WEB_URL — the local
    # URL of the Web GUI serving this session — into every shell subprocess.
    # Returns "app", "dsh", or "cli". The chain order is fixed and is the
    # single source of truth for backend selection — agents never judge the
    # mode themselves. RDD_RUNTIME wins so a leaked Plus marker can never
    # reroute a dsh/CLI handoff.
    if ($env:RDD_RUNTIME -eq "app") { return "app" }
    if (-not [string]::IsNullOrWhiteSpace($env:DSH_WEB_URL)) { return "dsh" }
    return "cli"
}

function Resolve-TaskJsonAbsolute {
    # Resolve only the explicitly selected archive.
    if (-not [string]::IsNullOrWhiteSpace($TaskJson)) {
        return Resolve-AbsolutePath -Path $TaskJson -Root $root
    }
    return ""
}

function Get-RelativePathFromRoot {
    # PS 5.1 (.NET Framework) lacks [System.IO.Path]::GetRelativePath, so compute
    # manually. Both inputs are absolute paths under the same root (drive). Returns
    # a forward-slashed relative path (empty if $AbsPath equals the root).
    param([string]$AbsPath, [string]$RootPath)
    if (-not $AbsPath) { return "" }
    $abs = (Resolve-Path -LiteralPath $AbsPath -ErrorAction SilentlyContinue).Path
    $base = (Resolve-Path -LiteralPath $RootPath -ErrorAction SilentlyContinue).Path
    if (-not $abs -or -not $base) { return ($AbsPath -replace '\\', '/') }
    $baseTrim = $base.TrimEnd('\', '/')
    if ($abs -ieq $baseTrim) { return "" }
    $baseWithSep = $baseTrim + '\'
    if ($abs.StartsWith($baseWithSep, [System.StringComparison]::OrdinalIgnoreCase)) {
        $rel = $abs.Substring($baseWithSep.Length)
    } else {
        $rel = $abs
    }
    return ($rel -replace '\\', '/')
}

function Resolve-ArchiveRelativePath {
    param([string]$TaskJsonAbs, [string]$RootPath)
    # Derive ".rdd/changes/archive/<name>" from the task.json location.
    # Forward slashes so the pointer message matches transition-guide B2 format.
    if (-not $TaskJsonAbs) { return "" }
    $parent = Split-Path -Parent $TaskJsonAbs
    $rel = Get-RelativePathFromRoot -AbsPath $parent -RootPath $RootPath
    if ($rel) { return "$rel/" }
    return ""
}

function Build-PointerMessage {
    # App-driven backends (Plus, dsh) bind the role SKILL via the employee's
    # agent_mode / the rdd-<role> agent preset, so the slash command form does
    # NOT work there. Instead emit the app-layer pointer message
    # (transition-guide entry B2/C), which the role's SKILL recognizes and
    # pulls handoff from.
    #
    # PLANNER variant: bootstrap pointer (no role card exists to bind) — the
    # message itself names the Planner identity and the first-read document
    # (planner-guide.md), plus the concrete bridge command for takeover/resume.
    if ($Role -eq "PLANNER") {
        if (-not [string]::IsNullOrWhiteSpace($RunId)) {
            return "请以规划者（PLANNER）身份续跑 goal-tree 交付 run ${RunId}：先读 rdd-engine/references/planner-guide.md，随后执行 delivery-bridge -Command resume -RunId $RunId 按断点续跑。"
        }
        $taskJsonAbs = Resolve-TaskJsonAbsolute
        if (-not $taskJsonAbs) {
            Write-Err "应用层交接（Plus/dsh 后端）需要 task.json 来定位归档。请用 -TaskJson 指定，或确保 .rdd/changes/archive/ 下有归档。"
        }
        $archiveRel = Resolve-ArchiveRelativePath -TaskJsonAbs $taskJsonAbs -RootPath $root
        if (-not $archiveRel) { Write-Err "无法从 task.json 路径推导归档相对路径: $taskJsonAbs" }
        return "请以规划者（PLANNER）身份接管 ${archiveRel}的整批交付：先读 rdd-engine/references/planner-guide.md，按 rdd-engine/references/review-input-template.md 机械模板派需求审视子代理（独立上下文，禁转述）并把结论呈用户，随后执行 delivery-bridge -Command promulgate -TaskJson $taskJsonAbs -ReviewMode subagent 颁布交付节点并按需调动角色会话。-ReviewMode 不可省：省略即 legacy 链，设计审查为会话节点、需真实 AUDITOR 会话结算，dsh 默认 preset 面不可派发。"
    }

    # goal-tree generic-run worker mode (planner-tree-dispatch): same
    # self-sufficient worker pointer as the CLI prefill — no archive
    # resolution (generic runs have no task.json to point at).
    if ($GoalTreeWorker) {
        return Build-GoalTreeWorkerMessage
    }

    # new-requirement intake (planner-pm-raw-intent 显式形): the brief is the
    # SOLE anchor — archive resolution is skipped EVEN WHEN an (older,
    # unrelated) archive exists, so the pointer can never send the session off
    # to process a PREVIOUS requirement. Same display-layer segments as the
    # archive-less raw-intent form below (tips degrade soft; marker/appendix
    # are empty in this mode, keeping the shape minimal).
    if ($NoArchive) { return Build-IntakePointer }

    # 无锚直交（R7）：brief 是唯一锚——绝不落「最新归档」兜底把会话指进无关
    # 归档；指针只指向交接包本身。有锚形（显式 -TaskJson / -TaskId）继续走
    # 归档指针（mirror rule：指针指向哪个归档，血统才认哪个归档）。
    if (-not (Test-DirectHandoffAnchored)) { return Build-DirectHandoffPointer }
    return Build-ArchivePointer
}

function Add-PointerDisplaySegments {
    # 显示层统一尾段：定向 tips →（可选）任务简报 → goal-tree 标记 → redo 附录。
    # 空段零注入；tips / marker / appendix 都是 fail-soft 的，不改变自足性。
    param([string]$Message, [switch]$WithTaskBrief)
    $Message += Get-TipsSegment -Entries (Get-RoleTips -TargetRole $Role) -TargetRole $Role
    # task brief (dispatch-task-goal-anchoring): goal-first statement ahead of the marker
    if ($WithTaskBrief) { $Message += Get-TaskBriefSegment }
    # goal-tree marker (the planner is the callback target, never a bridge leaf)
    $Message += Get-GoalTreeMarker
    # appendix (inplace-redo-session-reuse): redo payload rides only re-deliveries
    $Message += Get-AppendixSegment
    return $Message
}

function Build-IntakePointer {
    # 新需求立项（-NoArchive，planner-pm-raw-intent 显式形）：brief 是唯一锚——
    # 归档解析整体跳过；另带【立项回调协议】把接管指针投回规划者会话。
    $Message = "请处理以下新需求（尚无归档——归档由你创建，勿处理既有归档）：$($TaskBrief.Trim())"
    $Message += Get-TipsSegment -Entries (Get-RoleTips -TargetRole $Role) -TargetRole $Role
    $Message += Get-IntakeCallbackSegment
    $Message += Get-GoalTreeMarker
    $Message += Get-AppendixSegment
    return $Message
}

function Build-DirectHandoffPointer {
    # 无锚直交（R7）：交接包是唯一锚；「交接包:」token 与有锚形一致，角色卡不变。
    $handoffAbs = Resolve-AbsolutePath -Path $Handoff -Root $root
    if (-not $handoffAbs) { Write-Err "-Handoff brief 文件不存在: $Handoff" }
    $handoffRel = Get-RelativePathFromRoot -AbsPath $handoffAbs -RootPath $root
    return (Add-PointerDisplaySegments -Message "请处理以下直交任务（交接包: $handoffRel）")
}

function Build-BriefPointer {
    # planner-pm-raw-intent: the PM 立项 entry has NO archive to anchor — the
    # archive is created BY PM. A self-sufficient -TaskBrief (the user's raw
    # requirement, passed verbatim by the planner) is a legal pointer on its own
    # (B2: role identity comes from the preset binding, the message carries the
    # one task). Only a bare role call with neither anchor nor brief stays
    # fail-loud.
    if ([string]::IsNullOrWhiteSpace($TaskBrief)) {
        Write-Err "应用层交接（Plus/dsh 后端）需要 task.json 来定位归档（或以 -TaskBrief 传递自足任务文本）。请用 -TaskJson 指定，或确保 .rdd/changes/archive/ 下有归档。"
    }
    return (Add-PointerDisplaySegments -Message "请处理以下任务：$($TaskBrief.Trim())")
}

function Build-ArchivePointer {
    # 归档锚定指针（TaskId 模式 / PLANNER 接管 / 有锚直交）：task.json → 归档
    # 相对路径；-Handoff 时附「（交接包: <rel>）」。
    $taskJsonAbs = Resolve-TaskJsonAbsolute
    if (-not $taskJsonAbs) { return Build-BriefPointer }
    $archiveRel = Resolve-ArchiveRelativePath -TaskJsonAbs $taskJsonAbs -RootPath $root
    if (-not $archiveRel) { Write-Err "无法从 task.json 路径推导归档相对路径: $taskJsonAbs" }
    $Message = "请处理 $archiveRel 下的需求。"
    if (-not [string]::IsNullOrWhiteSpace($Handoff)) {
        $handoffAbs = Resolve-AbsolutePath -Path $Handoff -Root $root
        if ($handoffAbs) {
            $handoffRel = Get-RelativePathFromRoot -AbsPath $handoffAbs -RootPath $root
            $Message += "（交接包: $handoffRel）"
        }
    }
    # targeted tips ride between the handoff pointer and the task brief
    # (tips-startup-injection); PLANNER branches above return early un-injected.
    return (Add-PointerDisplaySegments -Message $Message -WithTaskBrief)
}

function Invoke-PlusHandoff {
    param([string]$Message)
    # POST to Plus; returns $null on connection failure (caller falls back to CLI).
    if (-not $EmployeeId) {
        Write-Err "Plus 模式必须提供 -EmployeeId（目标角色对应的员工 UUID）。"
    }
    $uri = "$PlusUrl/api/rdd/handoff"
    $bodyObj = @{
        project_path = $root
        employee_id  = $EmployeeId
        message      = $Message
    }
    $bodyJson = $bodyObj | ConvertTo-Json -Compress

    if ($DryRun) {
        Write-Host "[DRYRUN] Plus POST $uri" -ForegroundColor Yellow
        Write-Host "[DRYRUN] body: $bodyJson" -ForegroundColor Yellow
        return @{ conversation_id = "<dryrun>"; queued = $false; position = 1 }
    }

    try {
        $resp = Invoke-RestMethod -Method Post -Uri $uri -ContentType "application/json; charset=utf-8" -Body $bodyJson -TimeoutSec 10
        return $resp
    } catch {
        $ex = $_.Exception
        # Distinguish "Plus reachable but rejected" (HTTP 4xx/5xx, has a Response)
        # from "Plus unreachable" (connection refused / timeout, no Response).
        $httpResponse = $null
        if ($ex -is [System.Net.WebException]) { $httpResponse = $ex.Response }
        elseif ($ex.PSObject.Properties['Response']) { $httpResponse = $ex.Response }
        if ($httpResponse) {
            $code = "?"
            try { $code = [int]$httpResponse.StatusCode } catch { }
            Write-Err "Plus handoff 失败 (HTTP $code): $($ex.Message)"
        }
        # No HTTP response → connection-level failure. Caller falls back to CLI.
        return $null
    }
}

function ConvertTo-DshRequestJson {
    # Serialize one client-request envelope for the dsh /api carrier.
    param([string]$Method, [hashtable]$Payload)
    $envelope = @{
        type    = "client-request"
        rpcId   = [guid]::NewGuid().ToString()
        method  = $Method
        payload = $Payload
    }
    return $envelope | ConvertTo-Json -Depth 8 -Compress
}

function Send-DshHttpPost {
    # Transport for one /api RPC: POST the envelope and return the response
    # body text. Both directions carry UTF-8 bytes explicitly — PS 5.1 sends
    # string bodies as Latin-1 (garbling the Chinese pointer message), and its
    # Invoke-RestMethod decodes a charset-less application/json response as
    # Latin-1 too (the server sends no charset), so raw HttpWebRequest handles
    # both here. Connection/carrier failures throw to the caller.
    param([string]$Uri, [string]$Json)
    $req = [System.Net.HttpWebRequest]::Create($Uri)
    $req.Method = "POST"
    $req.ContentType = "application/json; charset=utf-8"
    $req.Timeout = 10000
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($Json)
    $req.ContentLength = $bodyBytes.Length
    $stream = $req.GetRequestStream()
    $stream.Write($bodyBytes, 0, $bodyBytes.Length)
    $stream.Close()
    $resp = $req.GetResponse()
    try {
        $rs = $resp.GetResponseStream()
        $ms = New-Object System.IO.MemoryStream
        $rs.CopyTo($ms)
        $rs.Close()
    } finally { $resp.Close() }
    return [System.Text.Encoding]::UTF8.GetString($ms.ToArray())
}

function Get-DshFailureStatus {
    # Classify a transport exception into the unreachable result: keep the HTTP
    # status when the server answered (e.g. trust-fence 403), otherwise name the
    # transport status alongside the message. PS 5.1 reports a failed .NET call
    # as a MethodInvocationException wrapping the WebException, so .Status and
    # .Response are read from the inner chain — the caught exception itself
    # carries neither.
    param([System.Exception]$Exception)
    $webError = $Exception
    while ($webError -and -not ($webError -is [System.Net.WebException])) {
        $webError = $webError.InnerException
    }
    if (-not $webError) {
        return @{ status = "unreachable"; message = $Exception.Message; httpStatus = 0 }
    }
    $transportStatus = [string]$webError.Status
    $httpStatus = 0
    if ($webError.Response) {
        try { $httpStatus = [int]$webError.Response.StatusCode } catch { }
    }
    if ($httpStatus) {
        return @{ status = "unreachable"; message = $webError.Message; httpStatus = $httpStatus }
    }
    return @{ status = "unreachable"; message = "$($webError.Message) ($transportStatus)"; httpStatus = 0 }
}

function Invoke-DshApi {
    # One RPC over a dsh fetch carrier: a client-request envelope POSTed to
    # <base>/<method>. Two bases are tried once each, and the winner is cached
    # for the rest of the run: the gateway's own `/api` surface requires the
    # launch credential a shell does not hold (401/403), while the
    # rdd-goal-tree bundle republishes the same methods anonymously under
    # `/rdd-api` for exactly this caller. A stub or an authenticated deployment
    # answers `/api` on the first try, so the fallback costs one refused
    # request only where the RPC would otherwise fail outright.
    # Returns one of:
    #   @{ status = "ok";         value = <business value> }
    #   @{ status = "business";   code; message; details }   server ok:false
    #   @{ status = "unreachable"; message; httpStatus }     not reachable / carrier refused
    param([string]$Method, [hashtable]$Payload)
    $json = ConvertTo-DshRequestJson -Method $Method -Payload $Payload
    $bases = if ([string]::IsNullOrWhiteSpace($script:DshApiBase)) { @("$DshUrl/api", "$DshUrl/rdd-api") } else { @($script:DshApiBase) }
    $lastFailure = $null
    foreach ($base in $bases) {
        try {
            $text = Send-DshHttpPost -Uri "$base/$Method" -Json $json
            $parsed = $text | ConvertFrom-Json
        } catch {
            $lastFailure = Get-DshFailureStatus -Exception $_.Exception
            # 401/403: the gateway wants the launch credential this shell lacks.
            # 404/405: the gateway does not publish this carrier shape. Both mean
            # "this base cannot serve the RPC", so try the plugin's republication.
            if ($lastFailure.httpStatus -eq 401 -or $lastFailure.httpStatus -eq 403 -or $lastFailure.httpStatus -eq 404 -or $lastFailure.httpStatus -eq 405) { continue }
            return $lastFailure
        }
        $script:DshApiBase = $base
        $result = $parsed.result
        if ($result.ok) { return @{ status = "ok"; value = $result.value } }
        return @{ status = "business"; code = [string]$result.error.code; message = [string]$result.error.message; details = $result.error.details }
    }
    return $lastFailure
}

# --- session-group-root（dsh 侧栏需求组归属）---------------------------------
# 折叠中心 = **规划者会话**：规划者发起的会话（桥接派发 / 树外直交 / 规划者
# 先行立项的 PM）一律挂在规划者下（规划者子组），PM 组下只剩规划者一行；无规划者
# 的 4 步流程仍以**创建该归档的 PM 会话**为需求组头（rdd-flow init 在 PM 会话内
# 执行时把它登记为需求根，lib/lineage.ps1，写时归属；本脚本交接时**只读**该根、
# 永不再写——首个锚定交接者不改根，R3）。规划者上下文由 lib/planner-identity.ps1
# 单点识别（树外直交 #2 同源）。父判定四态：
#   已归入需求组   锚定 + 已登记根 → 父 = 根（无规划者证据）
#   已归入规划者子组 规划者发起（桥接派发 / 直交 / 先行立项）→ 父 = 发起会话（=规划者）
#   挂在发起会话下 未锚定（无锚直交 / 通用树 worker / PLANNER 续跑）→ 父 = 当前会话
#                  （非规划者的无锚直交叠加 [!] 修法提示 notice=unanchored-direct）
#   本次会话未分组 无 DSH_SESSION_ID / 归档未登记根 / 载体丢弃父 → 无父 + 原因
# 直交只有显式 -TaskJson / -TaskId 才算锚定（无锚绝不落「最新归档」兜底，R7）；
# -NoArchive 立项 PM 在非规划者上下文建为顶层组头（自身即未来需求根）；-NoLineage
# 显式顶层。注册表是显示层状态（machine-local、gitignored）：任何读写失败只警告 +
# 降级为「未分组」如实叙述，绝不阻断交接（与标题/徽章同策略——显示层永远 fail-soft）。
# 实际分组结果**以 session.create 回显为准**（回执确认），不用载波基地址猜。

function Test-DirectHandoffAnchored {
    # 「直交有锚」单一谓词：Build-PointerMessage 与 Get-LineageAnchor 共用
    # （mirror rule——指针指向哪个归档，血统才认哪个归档）。只有 -Handoff
    # 形态受此约束：显式 -TaskJson 或 -TaskId>=1 才算锚定；其余形态（TaskId
    # 模式 / PLANNER 接管）沿用归档解析（仅显式目标）。
    if ([string]::IsNullOrWhiteSpace($Handoff)) { return $true }
    if (-not [string]::IsNullOrWhiteSpace($TaskJson)) { return $true }
    return ($TaskId -ge 1)
}

function Get-LineageAnchor {
    # 需求锚（= 归档目录名），仅对指针消息自身锚定 task.json 的形态返回；
    # 与 Build-PointerMessage 的归档解析保持同一顺序（mirror rule）：
    #   unanchored  -NoArchive 立项 / -GoalTreeWorker / PLANNER 续跑(-RunId) /
    #               无锚直交（R7：绝不落「最新归档」兜底）/ 无归档可解析的 brief 形
    #   anchored    TaskId 模式 / PLANNER 接管 / 有锚直交
    if ($NoArchive) { return "" }
    if ($GoalTreeWorker) { return "" }
    if ($Role -eq "PLANNER" -and -not [string]::IsNullOrWhiteSpace($RunId)) { return "" }
    if (-not (Test-DirectHandoffAnchored)) { return "" }
    $taskJsonAbs = Resolve-TaskJsonAbsolute
    if (-not $taskJsonAbs) { return "" }
    return (Split-Path -Leaf (Split-Path -Parent $taskJsonAbs))
}

function Test-CurrentSessionPlanner {
    # 规划者上下文（#1 侧栏折叠中心）：判据单点在 lib/planner-identity.ps1
    # （Get-PlannerContext——桥接 worker 与树外直交共用同一定义）。父判定只
    # 消费 isPlanner（父恒为当前会话），命中哪个 run 都不改变归组结果。
    # 库缺失 / 读取异常 → 非规划者（fail-soft：4 步流程与旧形态逐字节不变）。
    if (-not $script:PlannerIdentityLibLoaded) { return $false }
    try {
        $ctx = Get-PlannerContext -RepoRoot $root
        return [bool]$ctx.isPlanner
    }
    catch { return $false }
}

function Resolve-SessionLineageParent {
    # dsh session.create 血统父的**唯一解析点**：只读、零写入（根只由 init 登记）。
    # 返回 @{ parent; source; outcome; reason; archive; notice }，outcome ∈
    #   grouped   锚定 + 已登记根 → parent = 需求根（无规划者证据）
    #   planner   规划者发起（桥接派发 / 直交 / 先行立项）→ parent = 当前会话
    #   caller    未锚定 + 有 DSH_SESSION_ID → parent = 发起会话
    #             （非规划者无锚直交附 notice=unanchored-direct）
    #   intake    -NoArchive 立项 PM（非规划者）→ 无父（顶层组头）
    #   optout    -NoLineage → 无父（显式顶层逃生阀）
    #   ungrouped 无父 + reason（无 env / 归档未登记根 / 注册表读取失败）
    if ($NoLineage) { return @{ parent = ""; source = "-NoLineage 显式顶层"; outcome = "optout"; reason = ""; archive = ""; notice = "" } }
    $current = [string]$env:DSH_SESSION_ID
    $isPlanner = Test-CurrentSessionPlanner
    if ($NoArchive) {
        if ($isPlanner -and -not [string]::IsNullOrWhiteSpace($current)) {
            return @{ parent = $current; source = "规划者先行立项"; outcome = "planner"; reason = ""; archive = ""; notice = "" }
        }
        return @{ parent = ""; source = "立项 PM 顶层组头"; outcome = "intake"; reason = ""; archive = ""; notice = "" }
    }
    $anchor = Get-LineageAnchor
    if (-not $anchor) {
        if ([string]::IsNullOrWhiteSpace($current)) { return @{ parent = ""; source = ""; outcome = "ungrouped"; reason = "无 DSH_SESSION_ID（在 dsh 会话外发起）"; archive = ""; notice = "" } }
        if ($isPlanner) { return @{ parent = $current; source = "规划者会话（规划者发起）"; outcome = "planner"; reason = ""; archive = ""; notice = "" } }
        $notice = ""
        if (-not [string]::IsNullOrWhiteSpace($Handoff) -and -not (Test-DirectHandoffAnchored)) { $notice = "unanchored-direct" }
        return @{ parent = $current; source = "发起会话"; outcome = "caller"; reason = ""; archive = ""; notice = $notice }
    }
    if ($isPlanner) {
        return @{ parent = $current; source = "规划者会话（规划者发起）"; outcome = "planner"; reason = ""; archive = $anchor; notice = "" }
    }
    $read = @{ root = ""; error = "" }
    if ($script:LineageLibLoaded) { $read = Read-LineageRoot -ArchiveName $anchor -RepoRoot $root }
    else { $read = @{ root = ""; error = "lib/lineage.ps1 缺失" } }
    if (-not [string]::IsNullOrWhiteSpace([string]$read.root)) {
        return @{ parent = [string]$read.root; source = "需求根会话（归档 $anchor 已登记）"; outcome = "grouped"; reason = ""; archive = $anchor; notice = "" }
    }
    if ($read.error) { $why = "血统注册表读取失败（$($read.error)）" }
    else { $why = "归档 $anchor 未登记需求根（非 dsh 会话归档 / -NoLineage 立项 / 登记失败；存量不回修）" }
    return @{ parent = ""; source = ""; outcome = "ungrouped"; reason = $why; archive = $anchor; notice = "" }
}

function New-DshHandoffSession {
    # Workspace resolve-or-create + workspace-scoped session.create for the
    # dsh handoff: the workspace step is realpath-normalized and idempotent
    # (same step the GUI's New Session flow relies on), so the handoff
    # session lands in the project's workspace folder rather than Ungrouped.
    # session-group-root: the lineage parent is either the PLANNER session that
    # launched this one (planner subgroup — the collapse centre) or, without
    # planner evidence, the archive's recorded REQUIREMENT ROOT session — the
    # PM session that created the archive (recorded by `rdd-flow init`, never by
    # the first dispatcher), resolved by the caller via
    # Resolve-SessionLineageParent. A 4-step PM→CTO→UX→DEV handoff chain
    # therefore bundles into ONE flat sidebar group under that PM; a planner's
    # workers/direct handoffs bundle into the planner subgroup instead.
    # Unanchored shapes hang under the launching session; -NoLineage creates a
    # top-level row; the host renders an unknown parent fail-soft as an
    # ordinary top-level row.
    # Returns the LAST api status object (ok only when the session exists);
    # callers early-return on non-ok, success path exposes .value.sessionId.
    # preset-default-model: the payload carries the machine-readable marker
    # modelPolicy=preset-config — ONLY this engine sends it, so the plugin pins
    # the preset's configured model on exactly the auto-launched sessions and
    # the GUI's manual New Session (which never reaches /rdd-api) keeps the
    # deployment default. The create echo (.value.modelResolution) is what
    # Write-PresetModelNote prints; a business error here (preset-model-*)
    # means the configured model was unusable and NO session was created.
    param([string]$Preset, [string]$LineageParent = "")
    $workspace = if ($DirectId) { "$root/.rdd/goal-trees/$GoalTreeRun/direct/$DirectId" } else { $root }
    $ws = Invoke-DshApi -Method "workspace.create" -Payload @{ path = $workspace }
    if ($ws.status -ne "ok") { return $ws }
    $createPayload = @{ workspaceId = [string]$ws.value.workspace.workspaceId; agentPreset = $Preset; modelPolicy = "preset-config" }
    if (-not [string]::IsNullOrWhiteSpace($LineageParent)) {
        $createPayload.parentSessionId = $LineageParent
    }
    return Invoke-DshApi -Method "session.create" -Payload $createPayload
}

function Write-PresetModelNote {
    # preset-default-model: narrate the effective model right after create
    # succeeds (R15 — acceptance/troubleshooting anchor). Reads the plugin's
    # modelResolution echo: pinned → provider/model + via (primary/fallback) +
    # source file; default/unconfigured → deployment default + why. The echo
    # missing while the marker was sent is NEVER silent (R6 carrier fact as
    # the second gate): the carrier is not the plugin's /rdd-api surface, so
    # the pinned model did not apply — say so and point at the fix. Config
    # warnings (unknown preset ids / keys) ride along. Display-layer only:
    # never blocks the handoff, which already succeeded at this point.
    param($Create)
    $mr = $null
    if ($null -ne $Create.value -and $null -ne $Create.value.PSObject.Properties['modelResolution']) { $mr = $Create.value.modelResolution }
    if ($null -eq $mr) {
        Write-Host "[!] 预设模型：已发送 modelPolicy=preset-config 但 session.create 回显缺失——本会话运行在部署默认模型上（钉模型仅 /rdd-api 载体生效：需安装 rdd-goal-tree 插件，或检查 DshApiBase 是否指向网关 /api）" -ForegroundColor Yellow
        return
    }
    $presetText = [string]$mr.preset
    if ([string]$mr.outcome -eq "pinned") {
        $route = "$($mr.provider)/$($mr.model)"
        if (-not [string]::IsNullOrWhiteSpace([string]$mr.reasoningEffort)) { $route += " (effort $($mr.reasoningEffort))" }
        $viaText = if ([string]$mr.via -eq "fallback") { "降级模型——主模型 $($mr.primaryProvider)/$($mr.primaryModel) 不可用" } else { "主模型" }
        Write-Host "[i] 预设模型: $presetText -> $route（$viaText；来源: $(Write-PresetModelSource $mr)）" -ForegroundColor Cyan
    }
    else {
        $why = if ([string]$mr.outcome -eq "default") { "显式回落（`"default`"），来源: $(Write-PresetModelSource $mr)" } else { "未配置，跟随部署默认" }
        Write-Host "[i] 预设模型: $presetText -> 部署默认（$why）" -ForegroundColor Cyan
    }
    if ($null -ne $Create.value.PSObject.Properties['warnings'] -and @($Create.value.warnings).Count -gt 0) {
        foreach ($w in @($Create.value.warnings)) { Write-Host "[!] 预设模型配置告警: $w" -ForegroundColor Yellow }
    }
}

function Write-PresetModelSource {
    # One spelling of the source layer for the narration above.
    param($Resolution)
    $layer = if ([string]$Resolution.source -eq "project") { "项目级" } else { "用户级" }
    return "$layer $($Resolution.sourcePath)"
}

function Get-LineageDroppedReason {
    # Why a requested parent did NOT take effect — read from the create echo
    # first (the carrier's own evidence), then the carrier base (a host `/api`
    # answer cannot carry the field at all), then "no echo" (plugin missing/stale).
    param($Create)
    if ($null -ne $Create.value -and $null -ne $Create.value.PSObject.Properties['parentSessionDropped']) {
        $dropped = [string]$Create.value.parentSessionDropped
        if (-not [string]::IsNullOrWhiteSpace($dropped)) { return "载体未接受血统父（$dropped）" }
    }
    if ([string]$script:DshApiBase -match '/api$') { return "插件 /rdd-api 不可用（请求落宿主 /api，parentSessionId 被丢弃）" }
    return "插件回显缺失（rdd-goal-tree 未安装或版本旧于引擎）"
}

function Resolve-LineageOutcome {
    # 分组结果判定：**以 session.create 回显为准**（回执确认——"请求被接受"
    # ≠ "效果已生效"）。带父且回显同值 → 按 intent 原样 narrate（grouped /
    # planner / caller）；否则「未分组 + 原因」。基地址不参与判定：同一宿主
    # /api 既可能丢父，也可能被测试载体正确回显。notice 一并透传（#2 结果行
    # 以同名字段回传）；无父意图按 intent 原样（intake/optout/ungrouped）。
    param($Intended, $Create)
    $notice = [string]$Intended.notice
    if (-not [string]::IsNullOrWhiteSpace($Intended.parent)) {
        $echoed = ""
        if ($null -ne $Create.value -and $null -ne $Create.value.PSObject.Properties['parentSessionId']) { $echoed = [string]$Create.value.parentSessionId }
        if ($echoed -eq $Intended.parent) {
            $state = [string]$Intended.outcome
            if ($state -ne "caller" -and $state -ne "planner") { $state = "grouped" }
            return @{ state = $state; parent = $echoed; archive = $Intended.archive; reason = ""; notice = $notice }
        }
        if (-not [string]::IsNullOrWhiteSpace($echoed)) {
            return @{ state = "ungrouped"; parent = ""; archive = $Intended.archive; reason = "插件回显的父会话与请求不一致（请求 $($Intended.parent)，回显 $echoed）"; notice = "" }
        }
        return @{ state = "ungrouped"; parent = ""; archive = $Intended.archive; reason = (Get-LineageDroppedReason -Create $Create); notice = "" }
    }
    switch ([string]$Intended.outcome) {
        "intake" { return @{ state = "intake"; parent = ""; archive = ""; reason = ""; notice = "" } }
        "optout" { return @{ state = "optout"; parent = ""; archive = ""; reason = ""; notice = "" } }
        default { return @{ state = "ungrouped"; parent = ""; archive = ""; reason = [string]$Intended.reason; notice = "" } }
    }
}

function Write-DshLineageOutcome {
    # create 之后的分组叙述 + sidecar 落盘（-NoArchive -NoLineage 的 opt-out /
    # 规划者先行立项的 intake-origin）。拆出 Invoke-DshHandoff 以守住 50 行
    # 质量上限；两者都是显示层，永不阻断交接。
    param($Intended, $Create)
    $outcome = Resolve-LineageOutcome -Intended $Intended -Create $Create
    Write-SessionLineageNote -Outcome $outcome
    if (-not $script:LineageLibLoaded) { return $outcome }
    $newSessionId = [string]$Create.value.sessionId
    # An explicit top-level intake marks its NEW session so a later rdd-flow init
    # in it never registers it as a requirement root (separate sidecar —
    # lineage.json stays byte-identical).
    if ($NoArchive -and $NoLineage) {
        $null = Add-LineageOptOut -SessionId $newSessionId -RepoRoot $root
    }
    # planner-first intake: record WHO launched this PM session, keyed by the
    # create echo — the initiating fact stands even when the carrier drops the
    # parent link (display-layer grouping may fail; the origin does not).
    if ($NoArchive -and -not $NoLineage -and [string]$Intended.outcome -eq "planner") {
        $plannerSid = [string]$env:DSH_SESSION_ID
        if (-not [string]::IsNullOrWhiteSpace($newSessionId) -and -not [string]::IsNullOrWhiteSpace($plannerSid)) {
            $null = Add-LineageIntakeOrigin -SessionId $newSessionId -PlannerSessionId $plannerSid -RepoRoot $root
        }
    }
    return $outcome
}

function Write-SessionLineageNote {
    # R8 四态叙述（与侧栏实际结果一致）：已归入需求组 / 已归入规划者子组 /
    # 挂在发起会话下（非规划者无锚直交为 [!] 级并附 -TaskJson 修法）/ 本次会话
    # 未分组：<原因>；外加两种顶层形态（立项组头 / -NoLineage）。显示层叙述，
    # 永不阻断交接；拆出 Invoke-DshHandoff 以守住 50 行质量上限。
    param($Outcome)
    switch ([string]$Outcome.state) {
        "grouped" { Write-Host "[i] 会话血统: 已归入需求组 $($Outcome.archive)（parentSessionId=$($Outcome.parent)）——点击组头箭头折叠/展开" -ForegroundColor Cyan }
        "planner" { Write-Host "[i] 会话血统: 已归入规划者子组（parentSessionId=$($Outcome.parent)）——折叠 PM 组不隐藏规划者，规划者发起的会话整体收在它下面" -ForegroundColor Cyan }
        "caller" {
            if ([string]$Outcome.notice -eq "unanchored-direct") {
                Write-Host "[!] 会话血统: 挂在发起会话下（parentSessionId=$($Outcome.parent)）——未锚定直交不归任何需求组，折叠时会连发起会话一起收起；加 -TaskJson <归档>/task.json（或 -TaskId）可归需求组" -ForegroundColor Yellow
            }
            else {
                Write-Host "[i] 会话血统: 挂在发起会话下（parentSessionId=$($Outcome.parent)）" -ForegroundColor Cyan
            }
        }
        "intake" { Write-Host "[i] 会话血统: 新会话为侧栏顶层行（立项 PM：归档创建时登记为该需求的需求根/组头）" -ForegroundColor Cyan }
        "optout" { Write-Host "[i] 会话血统: -NoLineage 生效，新会话为侧栏顶层行（不并入任何打包组）" -ForegroundColor Cyan }
        default { Write-Host "[i] 会话血统: 本次会话未分组：$($Outcome.reason)" -ForegroundColor Yellow }
    }
}

function Write-RosterAdvisory {
    # 花名册自动登记的人类可读叙述（级别钉死：需人介入才闭环 → [!]；预期内 → [i]）。
    param([string]$Level, [string]$Text)
    if ($Level -eq "!") { Write-Host "[!] $Text" -ForegroundColor Yellow }
    else { Write-Host "[i] $Text" -ForegroundColor Cyan }
}

function Write-RosterAmbiguousAdvisory {
    # 多活跃桥接 run 歧义：不猜目标 run，逐候选列出 run_id + state 与可直接粘贴的
    # 补登记命令（显式指定后条目仍落在树内——用户裁决「跟树有关的派发一律落在树内」）。
    param($Candidates, [string]$SessionId, [string]$Label, [string]$RoleText)
    Write-Host "[!] 花名册：未自动登记——本会话同时是 $(@($Candidates).Count) 个活跃桥接 run 的规划者（不猜目标 run）；请显式指定其一后手动登记：" -ForegroundColor Yellow
    foreach ($c in @($Candidates)) {
        Write-Host ("    run {0}（state={1}）: delivery-bridge.cmd -Command register-session -RunId {0} -SessionId {2} -Role {3} -Label {4}" -f [string]$c.run_id, [string]$c.state, $SessionId, $RoleText, $Label) -ForegroundColor Cyan
    }
}

function Test-DirectHandoffRosterShape {
    # 自动登记谓词（与 Get-SessionTitle 的 [直交] 形态同源）：dsh 直交形态 ∧ 无
    # -GoalTreeRun（桥接派发自己回写，两套登记互斥）∧ 无 -NoArchive / -GoalTreeWorker
    # ∧ Role≠PLANNER ∧ 标签非空。会话是否已存在由调用点决定（DryRun 尚无会话）。
    if ($GoalTreeWorker) { return $false }
    if ($NoArchive) { return $false }
    if (-not [string]::IsNullOrWhiteSpace($GoalTreeRun)) { return $false }
    if ($Role -eq "PLANNER") { return $false }
    if ([string]::IsNullOrWhiteSpace($Handoff) -and [string]::IsNullOrWhiteSpace($SessionLabel)) { return $false }
    return (-not [string]::IsNullOrWhiteSpace((Get-DirectHandoffLabel)))
}

function Get-DirectHandoffRunCandidates {
    # 活跃**桥接**候选 run 集合——唯一输入 = #1 的 Get-PlannerContext -All 的 runs[]
    # （concluded run 已在 lib 内过滤，本函数不再自行过滤）。0 个活跃 run →
    # no-active-run；有活跃但皆非桥接 → not-applicable；恰 1 → ok；≥2 → ambiguous
    # （不猜）。lib 缺失 / 读取异常 → lib-missing（fail-soft，永不阻断交接）。
    $empty = @{ reason = "lib-missing"; run_id = ""; run_dir = ""; runs = @(); candidates = @() }
    if (-not $script:PlannerIdentityLibLoaded) { return $empty }
    $ctx = $null
    try { $ctx = Get-PlannerContext -RepoRoot $root -SessionId ([string]$env:DSH_SESSION_ID) -All } catch { $ctx = $null }
    if ($null -eq $ctx) { return $empty }
    $runs = @($ctx.runs)
    if ($runs.Count -eq 0) { return @{ reason = "no-active-run"; run_id = ""; run_dir = ""; runs = @(); candidates = @() } }
    $bridgeRuns = @($runs | Where-Object { Test-Path -LiteralPath (Join-Path ([string]$_.runDir) "bridge.json") -PathType Leaf })
    if ($bridgeRuns.Count -eq 0) { return @{ reason = "not-applicable"; run_id = ""; run_dir = ""; runs = $runs; candidates = @() } }
    if ($bridgeRuns.Count -eq 1) {
        return @{ reason = "ok"; run_id = [string]$bridgeRuns[0].runId; run_dir = [string]$bridgeRuns[0].runDir; runs = $runs; candidates = @() }
    }
    $cands = @()
    foreach ($r in $bridgeRuns) { $cands += [ordered]@{ run_id = [string]$r.runId; state = [string]$r.state } }
    return @{ reason = "ambiguous"; run_id = ""; run_dir = ""; runs = $runs; candidates = $cands }
}

function Test-RosterContainsSession {
    # 只读窥视目标 run 的花名册（insert-only 自检）：已在册的会话绝不再投
    # register-session——那会把桥接行改写成 source=direct 并覆盖 node/segment。
    param([string]$RunDir, [string]$SessionId)
    if ([string]::IsNullOrWhiteSpace($RunDir) -or [string]::IsNullOrWhiteSpace($SessionId)) { return $false }
    try {
        $p = Join-Path $RunDir "sessions.json"
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { return $false }
        $obj = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        foreach ($s in @($obj.sessions)) {
            if ($null -ne $s -and [string]$s.session_id -eq $SessionId) { return $true }
        }
    }
    catch { return $false }
    return $false
}

function Invoke-RosterRegisterSession {
    # 子进程公共 CLI（桥接只经公共 CLI 编排、不 dot-source 引擎内部——与
    # Test-ActiveDeliveryRun / Get-RoleTips 同形态）：stdout JSON 信封 + try/catch
    # + 任何失败降级为 advisory（绝不阻断交接）。
    param([string]$RunId, [string]$SessionId, [string]$RoleText, [string]$Label)
    $bridgeCmd = Join-Path $PSScriptRoot "delivery-bridge.cmd"
    if (-not (Test-Path -LiteralPath $bridgeCmd -PathType Leaf)) {
        return @{ ok = $false; code = "lib-missing"; message = "delivery-bridge.cmd 缺失（引擎安装不完整）" }
    }
    $output = ""
    try { $output = (& $bridgeCmd -Command "register-session" -RunId $RunId -SessionId $SessionId -Role $RoleText -Label $Label) -join "`n" }
    catch { return @{ ok = $false; code = "subprocess-failed"; message = [string]$_.Exception.Message } }
    $parsed = $null
    try { $parsed = $output | ConvertFrom-Json } catch { $parsed = $null }
    if ($null -eq $parsed) { return @{ ok = $false; code = "subprocess-failed"; message = "register-session 输出不是 JSON 信封" } }
    if ([bool]$parsed.success) { return @{ ok = $true; code = ""; message = "" } }
    return @{ ok = $false; code = [string]$parsed.error.code; message = [string]$parsed.error.message }
}

function Register-DirectHandoffSession {
    # 派发即登记（验收 2）：规划者持**恰一个**活跃桥接 run 的直交 → 子进程
    # register-session 落花名册（只新增、永不改写既有行）。其余分支一律 advisory
    # 降级并明示手动命令。返回机读面 roster 对象（结果行原样透出）。
    param([string]$SessionId, [string]$Label)
    $roster = [ordered]@{ registered = $false; run_id = ""; reason = "not-applicable" }
    if (-not (Test-DirectHandoffRosterShape)) { return $roster }
    if ([string]::IsNullOrWhiteSpace($SessionId)) { return $roster }
    $cand = Get-DirectHandoffRunCandidates
    $manual = "delivery-bridge.cmd -Command register-session -RunId <runId> -SessionId $SessionId -Role $Role -Label $Label"
    switch ([string]$cand.reason) {
        "lib-missing" {
            $roster.reason = "lib-missing"
            Write-RosterAdvisory -Level "!" -Text "花名册：未自动登记——lib/planner-identity.ps1 缺失（规划者上下文不可判定）。手动补登记: $manual"
            return $roster
        }
        "no-active-run" {
            $roster.reason = "no-active-run"
            Write-RosterAdvisory -Level "i" -Text "花名册：未自动登记——当前不是任何活跃 run 的规划者（无 run 可挂）。如需登记请手动执行: $manual"
            return $roster
        }
        "not-applicable" {
            $roster.reason = "not-applicable"
            $ids = (@($cand.runs) | ForEach-Object { [string]$_.runId }) -join ', '
            Write-RosterAdvisory -Level "i" -Text "花名册：未自动登记——活跃 run $ids 非桥接 run（无 bridge.json），花名册登记不适用"
            return $roster
        }
        "ambiguous" {
            $roster.reason = "ambiguous"
            $roster["candidates"] = @($cand.candidates)
            Write-RosterAmbiguousAdvisory -Candidates $cand.candidates -SessionId $SessionId -Label $Label -RoleText $Role
            return $roster
        }
    }
    $runId = [string]$cand.run_id
    $roster.run_id = $runId
    if (Test-RosterContainsSession -RunDir ([string]$cand.run_dir) -SessionId $SessionId) {
        $roster.reason = "already-registered"
        Write-RosterAdvisory -Level "i" -Text "花名册：该会话已在 run $runId 的花名册中（只新增、永不改写既有行），跳过自动登记"
        return $roster
    }
    $child = Invoke-RosterRegisterSession -RunId $runId -SessionId $SessionId -RoleText $Role -Label $Label
    if ($child.ok) {
        $roster.registered = $true
        $roster.reason = "ok"
        Write-RosterAdvisory -Level "i" -Text "花名册：已自动登记到 run $runId（role=$Role label=$Label source=direct）"
        return $roster
    }
    $roster.reason = $(if ([string]::IsNullOrWhiteSpace([string]$child.code)) { "subprocess-failed" } else { [string]$child.code })
    Write-RosterAdvisory -Level "!" -Text "花名册：未自动登记——$($roster.reason): $($child.message)；交接不受影响（advisory）。手动补登记: delivery-bridge.cmd -Command register-session -RunId $runId -SessionId $SessionId -Role $Role -Label $Label"
    return $roster
}

function Get-DirectHandoffRosterPreview {
    # DryRun 预告（零写入）：单一目标 → reason=dry-run + target（实发将登记的 run
    # 与条目字段）；歧义 → candidates 同列；无活跃 run / 非桥接 / 形态不命中 →
    # 同名 reason。`already-registered` 在 DryRun 不可判（会话尚未创建）。
    param([string]$Label)
    $roster = [ordered]@{ registered = $false; run_id = ""; reason = "not-applicable" }
    if (-not (Test-DirectHandoffRosterShape)) { return $roster }
    $cand = Get-DirectHandoffRunCandidates
    $reason = [string]$cand.reason
    if ($reason -eq "ok") {
        $roster.reason = "dry-run"
        $roster["target"] = [ordered]@{ run_id = [string]$cand.run_id; role = $Role; label = $Label }
        return $roster
    }
    $roster.reason = $reason
    if ($reason -eq "ambiguous") { $roster["candidates"] = @($cand.candidates) }
    return $roster
}

function Invoke-DshHandoff {
    # Four-shot dsh handoff over the /api carrier: preset pre-check,
    # workspace resolve-or-create, workspace-scoped session.create, then
    # queue-mode session.prompt with the B2 pointer message. The server still
    # mints a random sessionId (never hits the live-reuse or resume branches).
    # The workspace attach puts the new session inside its project folder in
    # the Web GUI sidebar — a cwd-only create joins no workspace account, so
    # it trails in the sidebar's Ungrouped section instead. An accepted prompt
    # wakes the driver so the target role runs its full turn without further
    # user action.
    param([string]$Message, [string]$Preset)

    $list = Invoke-DshApi -Method "agentPreset.list" -Payload @{}
    if ($list.status -ne "ok") { return $list }
    $availablePresets = @($list.value.presets | ForEach-Object { $_.id })
    if ($availablePresets -notcontains $Preset) {
        return @{ status = "preset-missing"; preset = $Preset; availablePresets = $availablePresets }
    }

    # session-group-root: resolve the lineage parent ONCE here (before create)
    # so payload and narration share one resolution. The resolver is READ-ONLY
    # (the archive's root was recorded by rdd-flow init); the actual grouping
    # outcome is decided AFTER create from the carrier's echo.
    $lineage = Resolve-SessionLineageParent

    $create = New-DshHandoffSession -Preset $Preset -LineageParent $lineage.parent
    if ($create.status -ne "ok") { return $create }
    $sessionId = [string]$create.value.sessionId
    if ($DirectId) {
        $file = "$root/.rdd/goal-trees/$GoalTreeRun/state/direct.json"
        $book = Read-RddState $file
        $job = @($book.jobs | Where-Object id -eq $DirectId)[0]
        if (!$sessionId -or (Read-RddState (Get-RddFlowSessionPath $root $sessionId)) -or $job.status -ne 'dispatching' -or $job.role -ne $Role -or $sessionId -eq $env:DSH_SESSION_ID -or @(Get-RddBindings $root $sessionId).Count) {
            Write-Err 'DIRECT_BUSY: cannot prove session isolation'
        }
        $probe = [Net.WebClient]::new()
        try {
            $probe.Proxy=$null
            $guard = $probe.DownloadString("$DshUrl/rdd-goal-tree/liveness?session_id=$([uri]::EscapeDataString($sessionId))&direct=$DirectId&direct_probe=2") | ConvertFrom-Json
        } catch { Write-Err 'DIRECT_GUARD: cannot verify the DSH workspace' }
        finally { $probe.Dispose() }
        if ($guard.direct_guard -isnot [bool] -or !$guard.direct_guard -or
            $guard.workspace_verified -isnot [bool] -or $guard.callback_ready -isnot [bool]) {
            Write-Err 'DIRECT_GUARD: update the DSH plugin to verify direct isolation and callbacks'
        }
        if (!$guard.workspace_verified) { Write-Err 'DIRECT_WORKSPACE: session workspace does not match this direct job' }
        if (!$guard.callback_ready) { Write-Err 'DIRECT_CALLBACK: enable notifyPlanner and set scanIntervalMs above zero, then restart the plugin' }
        $job.session=$sessionId
        # The host may attempt claim immediately upon accepting the prompt.
        $job.status='sent'
        Save-RddState $file $book
    }
    if ($TaskId -ge 1 -and $TaskJson -and !$GoalTreeRun -and $Role -ne 'PLANNER') {
        Set-RddFlowSession $root (Split-Path (Resolve-TaskJsonAbsolute) -Parent) $TaskId $Role $sessionId
    }
    # session-group-root: four-state narration from the echo + the explicit
    # no-grouping intake marker (display-layer; never blocks the handoff).
    $lineageOutcome = Write-DshLineageOutcome -Intended $lineage -Create $create
    # preset-default-model: surface the effective model and its source (R15).
    Write-PresetModelNote -Create $create

    # session-list-badges v2: pin the structural chips BEFORE the title
    # rename (design RPC matrix: create → setBadges → rename → prompt — badges
    # first so a badge failure can fold its structural facts into the one
    # rename that follows, never a second overwrite). Same display-only policy
    # as the title: any failure degrades with a warning and NEVER blocks the
    # handoff. Zero badges (plain handoff / preset-covered shapes) → zero
    # calls, byte-identical legacy behavior.
    $badges = @(Get-SessionBadges)
    $badgesResult = $null
    if ($badges.Count -gt 0) {
        $setBadges = Invoke-DshApi -Method "session.setBadges" -Payload @{ sessionId = $sessionId; badges = $badges }
        if ($setBadges.status -eq "ok") {
            $badgesResult = @{ pinned = $true; count = $badges.Count }
        }
        else {
            $reason = $setBadges.message
            if ($setBadges.status -eq "business") { $reason = "业务错误 $($setBadges.code): $($setBadges.message)" }
            $badgesResult = @{ pinned = $false; count = $badges.Count; error = $reason }
        }
    }

    # planner-session-roster: pin the structured title right after create and
    # BEFORE the pointer prompt — the user-source rename pins the title against
    # first-message auto-regeneration, so order matters (rename after the prompt
    # would race the driver's title generation). Display-only: any failure
    # degrades with a warning and NEVER blocks the handoff (the deliberate
    # opposite of the mission-param fail-loud policy — the title carries no
    # mission, see incident-2026-09-20-stray-dispatch). Plus backend has no dsh
    # session concept at all and never reaches this function.
    # session-list-badges v2: the summary-replaces-marker verdict no longer
    # depends on the badge pin — the role identity pill is guaranteed by the
    # agent preset bound at session.create (enum-only text, renderer-derived),
    # so the title budget stays free for the requirement line even when
    # setBadges fails or writes nothing.
    $title = Get-PinnedTitle -LegacyTitle (Get-SessionTitle) -BadgesPinned $true -Summary $TaskSummary
    $titleResult = $null
    if (-not [string]::IsNullOrWhiteSpace($title)) {
        $rename = Invoke-DshApi -Method "session.rename" -Payload @{ sessionId = $sessionId; title = $title }
        if ($rename.status -eq "ok") {
            $titleResult = @{ pinned = $true; title = [string]$rename.value.title }
        }
        else {
            $reason = $rename.message
            if ($rename.status -eq "business") { $reason = "业务错误 $($rename.code): $($rename.message)" }
            $titleResult = @{ pinned = $false; title = $title; error = $reason }
        }
    }

    $prompt = Invoke-DshApi -Method "session.prompt" -Payload @{
        sessionId = $sessionId
        mode      = "queue"
        content   = @(@{ type = "text"; text = $Message })
    }
    if ($prompt.status -ne "ok") {
        return @{ status = "prompt-failed"; sessionId = $sessionId; title = $titleResult; badges = $badgesResult; failure = $prompt; lineage = $lineageOutcome }
    }
    return @{ status = "done"; sessionId = $sessionId; title = $titleResult; badges = $badgesResult; lineage = $lineageOutcome }
}

function Start-WithWindowsTerminal {
    param([string]$Root, [string]$Message, [string]$Opencode)
    $wtArgs = "-d `"$Root`" $Opencode --prompt `"$Message`""
    Start-Process wt -ArgumentList $wtArgs
}

function Start-WithPowerShell {
    param([string]$Root, [string]$Message, [string]$Opencode)
    Start-Process -FilePath $Opencode -ArgumentList @("--prompt", $Message) -WorkingDirectory $Root
}

function Test-PlannerTakeoverBlocked {
    # PLANNER uniqueness guard, takeover shape (-Role PLANNER, no -RunId):
    # probe the target archive for an active delivery run and print the
    # verdict. Returns $true ONLY after the PLANNER_RUN_ACTIVE reject banner
    # was printed. Resume with -RunId and respect the existing lease.
    $taskJsonProbe = Resolve-TaskJsonAbsolute
    if ([string]::IsNullOrWhiteSpace($taskJsonProbe)) { return $false }
    $probe = Test-ActiveDeliveryRun -TaskJsonAbs $taskJsonProbe
    if ($null -eq $probe) {
        Write-Host "[!] 活跃交付 run 探测失败，fail-open 放行（命令级 RUN_EXISTS / LEASE_HELD 防线仍然生效）" -ForegroundColor Yellow
        return $false
    }
    if (-not $probe.active) { return $false }
    Write-Host "[x] PLANNER_RUN_ACTIVE: 该归档已有活跃的规划者交付 run，拒绝重复启动 PLANNER（唯一有效规划者约束）。" -ForegroundColor Red
    Write-Host "    run:   $($probe.runId)（state=$($probe.state)；节点 done $($probe.done)/$($probe.total)，claimed $($probe.claimed)，reported $($probe.reported)，pending $($probe.pending)）" -ForegroundColor Cyan
    Write-Host "    goal:  $($probe.goal)" -ForegroundColor Cyan
    Write-Host "[i] 续跑合法入口: start-role.cmd -Role PLANNER -RunId $($probe.runId)" -ForegroundColor Cyan
    Write-Host "[i] 查看进度: delivery-bridge.cmd -Command status -RunId $($probe.runId)；确认原规划者会话已死后经 delivery-bridge.cmd -Command lease -RunId $($probe.runId) -Acquire -Takeover 留痕接管（他人持新鲜租约时报 LEASE_HELD）" -ForegroundColor Cyan
    return $true
}

. "$PSScriptRoot/lib/execution.ps1"
function Add-ExecutionContext([string]$Text) {
    if ($Appendix -like '【上游交付通知】*') { return $Text }
    if ($DirectId) {
        $job = @((Read-RddState "$root/.rdd/goal-trees/$GoalTreeRun/state/direct.json").jobs | Where-Object id -eq $DirectId)[0]
        $cmd = $job.command
        $receiptTool = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { 'pwsh' } else { 'bash' }
        return "【TREE 直交】$Role run=$GoalTreeRun direct=$DirectId 仅限本会话私有目录。先用 $receiptTool 原样执行 $cmd 取得执行权。仅用 read 读 input.txt，用 write 写 output.txt。禁止操作主项目、共享资源、转派或启动 Planner。需要讨论、设计或协作时停下。结束、阻塞、失败或取消必须回调来源 Planner，执行 $cmd -DirectOutcome done|blocked|failed|cancelled -Reason '结果或原因'。用 $receiptTool 执行，四选一，原因只用中英文、数字、空格、逗号或句号，最多180字。"
    }
    if ($GoalTreeRun) {
        $dir = "$root/.rdd/goal-trees/$GoalTreeRun/state"
        $dispatch = Read-RddState "$dir/dispatch-$GoalTreeNode.json"
        $claim = Read-RddState "$dir/claims/$GoalTreeNode.json"
        $step = if ($ExistingSessionId -and $claim.dsh_session_id -ceq $ExistingSessionId -and $dispatch.state -ne 'reserved') {
            "核对执行权，仅按本次指令续办，勿重复认领。claim_id=$($claim.claim_id)"
        } else {
            $entry = if ($GoalTreeWorker) { 'goal-tree-leaf.cmd' } else { 'delivery-bridge.cmd' }
            "先用 $entry 认领，附 -DispatchId $($dispatch.id)，成功后开工。"
        }
        $prefix = "【TREE】$Role run=$GoalTreeRun node=$GoalTreeNode $step 用 goal-tree-leaf report 携带 -ClaimId 回报本树，禁止自行交接。"
        if ($TaskId -gt 0) {
            $bridge = Read-RddState "$dir/../bridge.json"
            if ($bridge.archive -and $bridge.tasks) {
                . "$PSScriptRoot/lib/requirement-decisions.ps1"
                $requirement = $bridge.tasks.PSObject.Properties["$TaskId"].Value.requirement
                $brief = Get-RddDecisionBrief $bridge.archive $requirement
                if ($brief) { $prefix += "`n$brief" }
            }
        }
    } elseif ($Role -eq 'PLANNER') { $prefix = "【TREE】PLANNER run=$RunId archive=$TaskJson 按 planner-guide 编排。" }
    elseif ($NoArchive) { $prefix = "【FLOW 立项】$Role 尚无归档，立项后向发起方回报。" }
    elseif ($TaskJson) { $prefix = "【FLOW】$Role archive=$TaskJson task=$TaskId 按归档认领和流转，向发起方回报。" }
    else { $prefix = "【FLOW】$Role 仅按明确委托执行，未绑定归档不得猜测任务，向发起方回报。" }
    if ($Text -match '(?s)^(/rdd-\S+)(.*)$') { return "$($Matches[1]) $prefix $($Matches[2])" }
    return "$prefix $Text"
}
$root = Resolve-ProjectRoot
$mode = Resolve-RuntimeMode
if ($Handoff -and !(Resolve-AbsolutePath $Handoff $root)) { Write-Err 'HANDOFF_NOT_FOUND' }
if ($TaskJson -and $RunId) { Write-Err 'TARGET_CONFLICT: use either RunId or TaskJson' }
if ($TaskJson -and (!(Resolve-TaskJsonAbsolute) -or (Split-Path $TaskJson -Leaf) -ne 'task.json')) { Write-Err 'TASK_JSON_NOT_FOUND: specify a valid task.json' }
if (($TaskId -ge 1 -or ($Role -eq 'PLANNER' -and !$RunId)) -and !$TaskJson) { Write-Err 'TASK_JSON_REQUIRED: specify -TaskJson' }
if ($TaskJson -and $TaskId -ge 1) {
    $tasks = @((Read-RddState (Resolve-TaskJsonAbsolute)).tasks | Where-Object id -eq $TaskId)
    if ($tasks.Count -ne 1) { Write-Err 'TASK_NOT_FOUND: ambiguous or missing task' }
}
if ($DirectId -and ($mode -ne 'dsh' -or $ExistingSessionId -or $DirectId -notmatch '^d[a-f0-9]{32}$' -or !(Test-RddChild))) { Write-Err 'DIRECT_MODE: use goal-tree direct' }
if (!(Test-RddChild)) {
    $bindings = @(Get-RddBindings $root $env:DSH_SESSION_ID)
    if ($env:DSH_SESSION_ID) {
        $origin = Read-RddState (Get-RddFlowSessionPath $root $env:DSH_SESSION_ID)
        if ($origin -and (!$TaskJson -or $TaskId -lt 1 -or $Role -eq 'PLANNER' -or $origin.archive -ne (Split-Path (Resolve-TaskJsonAbsolute) -Parent) -or $origin.task -ne $TaskId)) {
            Write-Err 'FLOW_TARGET_MISMATCH'
        }
    }
    if ($bindings.Count -or ($GoalTreeRun -and !$DryRun)) { Write-Err 'TREE_BINDING: use tree dispatch or goal-tree direct' }
    if ($ExistingSessionId -and @(Get-RddBindings $root $ExistingSessionId).Count) { Write-Err 'SESSION_BOUND: cannot insert work into a tree session' }
    if ($TaskJson -and $Role -ne 'PLANNER') {
        $arch = Split-Path (Resolve-TaskJsonAbsolute) -Parent
        foreach ($dir in Get-ChildItem "$root/.rdd/goal-trees" -Directory -ErrorAction SilentlyContinue) {
            if ((Read-RddState "$($dir.FullName)/bridge.json").archive -eq $arch -and (Read-RddState "$($dir.FullName)/manifest.json").state -ne 'concluded') {
                Write-Err 'TREE_OWNS_ARCHIVE: use delivery-bridge dispatch'
            }
        }
    }
}

# --- single-point session-reuse shared library (single-point-session-reuse) ---
# Anchor sidecar CRUD / liveness probe mirror / reentry quota gate / cap
# refusal text. Fail-soft load: a missing library disables ONLY the auto-reuse
# gate and the anchor/tick writes (warned inline); every other behavior,
# byte for byte, is untouched.
$script:SessionReuseLibLoaded = $false
$sessionReuseLibPath = Join-Path $PSScriptRoot "lib\session-reuse.ps1"
if (Test-Path -LiteralPath $sessionReuseLibPath -PathType Leaf) {
    . $sessionReuseLibPath
    $script:SessionReuseLibLoaded = $true
}

# --- session-group-root shared library (dsh 侧栏需求根) -----------------------
# lib/lineage.ps1: requirement-root registry read side (the write side lives in
# rdd-flow init — write-time ownership, R3) + the intake-origin sidecar write
# (planner-first PM: which planner launched this PM session).
# Fail-soft load: a missing library degrades the grouping narration to
# "未分组" (warned inline); every other behavior is untouched.
$script:LineageLibLoaded = $false
$lineageLibPath = Join-Path $PSScriptRoot "lib\lineage.ps1"
if (Test-Path -LiteralPath $lineageLibPath -PathType Leaf) {
    . $lineageLibPath
    $script:LineageLibLoaded = $true
}

# --- planner-identity shared library (规划者上下文单点识别) --------------------
# lib/planner-identity.ps1: the one planner-context resolver (run roster role=
# PLANNER / planner-lease holder / state/planner.json binding, concluded runs
# excluded). #1 uses it for the sidebar collapse centre; #2's direct-handoff
# registration reuses the same definition. Fail-soft load: a missing library
# degrades to "non-planner" (the legacy requirement-root path, byte-identical).
$script:PlannerIdentityLibLoaded = $false
$plannerIdentityLibPath = Join-Path $PSScriptRoot "lib\planner-identity.ps1"
if (Test-Path -LiteralPath $plannerIdentityLibPath -PathType Leaf) {
    . $plannerIdentityLibPath
    $script:PlannerIdentityLibLoaded = $true
}

# --- session-reuse backend gate (inplace-redo-session-reuse) -------------------
# -ExistingSessionId names a dsh session to re-enter: only the dsh backend can
# deliver by id (a CLI terminal window cannot be re-entered; Plus conversations
# are addressed by employee, not session). Deterministic reject instead of a
# silent new session — the caller (bridge in-place path) must decide the
# fallback itself, a fresh session here would silently defeat the reuse intent.
if (-not [string]::IsNullOrWhiteSpace($ExistingSessionId) -and $mode -ne "dsh") {
    Write-Err -Code "SESSION_REUSE_UNSUPPORTED" "SESSION_REUSE_UNSUPPORTED: -ExistingSessionId 只在 dsh 后端可用（当前后端 $mode 无法按 id 重入既有会话）。调用方应回落新建会话路径（reclaim 回落 / -NoReuse）。"
}

# --- TaskBriefFile resolution (dispatch-brief-file) ---------------------------
# One resolution point before any backend dispatch (message builders stay pure
# functions of $TaskBrief): the file content becomes $TaskBrief verbatim, so
# every downstream consumer (GoalTreeWorker pointer, archive brief segment)
# keeps a single source. Loud failure on missing/empty files — never proceed
# with a half-delivered task statement.
if (-not [string]::IsNullOrWhiteSpace($TaskBriefFile)) {
    if (-not (Test-Path -LiteralPath $TaskBriefFile -PathType Leaf)) {
        Write-Err "-TaskBriefFile not found: $TaskBriefFile"
    }
    $TaskBrief = [System.IO.File]::ReadAllText($TaskBriefFile, [System.Text.Encoding]::UTF8).TrimEnd()
    if ([string]::IsNullOrWhiteSpace($TaskBrief)) {
        Write-Err "-TaskBriefFile resolved to an empty brief: $TaskBriefFile"
    }
}

# --- NoArchive 守卫（planner-pm-raw-intent 显式形）-----------------------------
# 在任何后端派发前校验互斥与自足性（消息构建器保持纯函数）。brief 已在此前完成
# 文件解析，故此处的 $TaskBrief 就是最终文本。
if ($NoArchive) {
    if ($Role -eq "PLANNER") { Write-Err "-NoArchive 不适用于 PLANNER（规划者接管/续跑用 -TaskJson / -RunId）。" }
    if ($TaskId -ge 1) { Write-Err "-NoArchive 与 -TaskId 互斥（任务号属于既有归档）。" }
    if (-not [string]::IsNullOrWhiteSpace($TaskJson)) { Write-Err "-NoArchive 与 -TaskJson 互斥（新需求尚无归档可锚）。" }
    if ($GoalTreeWorker) { Write-Err "-NoArchive 与 -GoalTreeWorker 互斥（通用树 worker 自带节点锚）。" }
    if ([string]::IsNullOrWhiteSpace($TaskBrief)) { Write-Err "-NoArchive 需要 -TaskBrief / -TaskBriefFile 提供自足任务文本（brief 是唯一锚）。" }
}

# --- PLANNER uniqueness guard (planner-uniqueness-callback) ------------------
# start-role is the single handoff entry shared by all three backends, so the
# gate sits BEFORE any backend dispatch (message builders stay pure functions).
# Two shapes:
#   * takeover shape (-Role PLANNER, no -RunId): probe the target archive for
#     an active delivery run via the public goal-tree status CLI. Active →
#     reject with PLANNER_RUN_ACTIVE + run facts + the -RunId resume guidance
#     (which chains into LEASE_HELD / lease -Takeover). A probe self-failure
#     fails OPEN (proceed + warn) — the command-level RUN_EXISTS/LEASE_HELD
#     guards remain the hard backstop. No active run → output and behavior are
#     identical to before (regression anchor; only one extra read-only child
#     process).
#   * resume shape (-Role PLANNER -RunId <id>): the legal re-entry, never
#     blocked; prints an advisory line naming the current lease holder.
if ($Role -eq "PLANNER") {
    if ([string]::IsNullOrWhiteSpace($RunId)) {
        if (Test-PlannerTakeoverBlocked) {
            Write-StartRoleResult -Status "rejected" -ErrorCode "PLANNER_RUN_ACTIVE" -ErrorMessage "该归档已有活跃的规划者交付 run，拒绝重复启动 PLANNER（唯一有效规划者约束）。"
            exit 1
        }
    }
    else {
        $leaseHolder = Get-PlannerLeaseHolder -Root $root -RunId $RunId
        $holderText = if ($leaseHolder) { "当前租约持有者: $leaseHolder" } else { "当前无租约持有者记录（可能已过期或从未获取）" }
        Write-Host "[i] PLANNER 续跑模式（run $RunId）为合法入口，不拦截；$holderText。若原规划者会话仍存活请勿并发操作——接管经 delivery-bridge.cmd -Command lease -RunId $RunId -Acquire -Takeover 留痕。" -ForegroundColor Cyan
    }
}

# --- Plus backend -----------------------------------------------------------
# When running inside the app (RDD_RUNTIME=app), drive the target role's
# conversation via Plus's handoff endpoint instead of spawning an external
# terminal window. On connection failure, fall back to the CLI backend so the
# user is never blocked (the env marker can leak into a standalone shell).
if ($mode -eq "app") {
    $plusMessage = Add-ExecutionContext (Build-PointerMessage)
    Write-Step "检测到 Plus 运行时，向应用层交接角色 $Role ..."
    $result = Invoke-PlusHandoff -Message $plusMessage
    if ($result) {
        $conv = $result.conversation_id
        $queued = [bool]$result.queued
        if ($queued) {
            Write-Ok "已加入队列（位置 $($result.position)），将在当前会话结束后启动 $Role"
        } else {
            Write-Ok "已在 Plus 内为 $Role 开启对话 ($conv)"
        }
        Write-Host "[i] 指针消息: $plusMessage" -ForegroundColor Cyan
        Write-Host "[i] 请在应用层切换到该员工查看对话" -ForegroundColor Cyan
        # 无 dsh 会话 id 的边界形态（验收 1 边界）：结构化「无会话 id」状态，不报错。
        Write-StartRoleResult -Status "no-session" -PointerMessage $plusMessage
        exit 0
    }
    Write-Host "[!] Plus 后端不可达（$PlusUrl），降级为 CLI 开窗" -ForegroundColor Yellow
}

# --- dsh backend ------------------------------------------------------------
# Inside a dsh Web GUI session (DSH_WEB_URL injected by the harness into shell
# subprocesses), drive the target role through the GUI's own /api carrier:
# resolve-or-create the project workspace, create a session bound to the
# rdd-<role> preset inside it (the GUI's own New Session path), then send the
# B2 pointer message. No external window opens; the new session appears inside
# the project's workspace folder in the Web GUI sidebar. Failures never fall
# back to the CLI backend — a local terminal window is useless to a Web GUI
# user: unreachable → error + manual guidance, business error → error code,
# prompt-failed → pointer message for manual paste into the already-created
# session.
if ($mode -eq "dsh") {
    if ([string]::IsNullOrWhiteSpace($DshUrl)) { $DshUrl = $env:DSH_WEB_URL }
    if ([string]::IsNullOrWhiteSpace($DshUrl)) {
        Write-Err "dsh 模式需要 Web GUI 服务地址：设置 DSH_WEB_URL 环境变量或传 -DshUrl。"
    }
    $DshUrl = $DshUrl.TrimEnd('/')
    if (-not [string]::IsNullOrWhiteSpace($EmployeeId)) {
        Write-Host "[i] -EmployeeId 属 Plus 语义，dsh 后端不适用，已忽略。" -ForegroundColor Yellow
    }

    $pointerMessage = if ($DirectId) { Add-ExecutionContext '' } else { Add-ExecutionContext (Build-PointerMessage) }
    $preset = "rdd-" + $Role.ToLower()

    # --- auto session-reuse resolution gate (single-point-session-reuse) ------
    # Full condition set (design decision #3): dsh backend (this branch) ∧ task
    # scope (-TaskId >= 1 with a resolvable task.json; NoArchive intake /
    # GoalTreeWorker excluded) ∧ no explicit -ExistingSessionId (the caller's
    # own carrier — the gate never intervenes on it) ∧ no -GoalTreeRun bridge
    # marker (bridge dispatches carry it ALWAYS, so the single-point and
    # bridge anchor systems stay mutually invisible — R7 zero-impact) ∧ no
    # -NoReuse (escape hatch) ∧ anchor alive ∧ under the reentry cap. A
    # positive resolution falls into the EXPLICIT reuse branch below by
    # setting $ExistingSessionId — ONE delivery branch, ONE failure semantics
    # (自动门仅新增解析层). A dead/unknown anchor degrades to the normal create
    # path (unknown is never a reuse verdict — conservative, decision #5).
    if ($script:SessionReuseLibLoaded -and [string]::IsNullOrWhiteSpace($ExistingSessionId) -and -not $NoReuse -and
        (Test-AnchorPlaneTaskScope -TaskIdNum $TaskId -GoalTreeRunMarker $GoalTreeRun -NoArchiveIntake:$NoArchive -GoalTreeWorkerMode:$GoalTreeWorker)) {
        $autoTaskJson = Resolve-TaskJsonAbsolute
        if (-not [string]::IsNullOrWhiteSpace($autoTaskJson)) {
            $autoArchive = Split-Path -Parent $autoTaskJson
            $anchorRead = Read-SessionAnchors -ArchivePath $autoArchive
            $entry = Get-SessionAnchorEntry -Anchors $anchorRead.data -TaskIdNum $TaskId -RoleName $Role
            if ($null -ne $entry) {
                $reentryMax = Get-EffectiveReentryMax -Anchors $anchorRead.data -TaskIdNum $TaskId
                # liveness FIRST (decision #5: dead/unknown is a pre-delivery
                # verdict -> safe fallback to the create path; a dead anchor
                # also BYPASSES the cap -- the budget guards a LIVE session's
                # context, and the replacement session resets the count).
                $live = Get-SessionLivenessProbe -SessionId $entry.sessionId -RepoRoot $root
                if ($live.liveness -ne "alive") {
                    Write-Host "[i] 会话复用跳过：task $TaskId × $Role 的锚点会话 $($entry.sessionId) 不可达（liveness=$($live.liveness)：$($live.reason)）——按现状新建会话，新会话将重新锚定并清零计数。" -ForegroundColor Cyan
                }
                elseif (([int]$entry.reentries + 1) -gt $reentryMax) {
                    # cap adjudication point (four exits, copyable commands) —
                    # no delivery, no silent new session (R8: 触顶=裁决点非硬停)
                    $taskRow = $null
                    try {
                        $taskData = Get-Content -LiteralPath $autoTaskJson -Raw -Encoding UTF8 | ConvertFrom-Json
                        if ($null -ne $taskData) { foreach ($t in @($taskData.tasks)) { if ([int]$t.id -eq $TaskId) { $taskRow = $t; break } } }
                    } catch { $taskRow = $null }
                    Write-Host ""
                    Write-Host (Get-ReentryCapRefusal -Context @{
                        task_id         = $TaskId
                        role            = $Role
                        reentries       = [int]$entry.reentries
                        reentry_max     = $reentryMax
                        archive_rel     = (Get-RelativePathFromRoot -AbsPath $autoArchive -RootPath $root)
                        task_json       = $autoTaskJson
                        requirement_rel = $(if ($null -ne $taskRow) { [string]$taskRow.requirement } else { "" })
                        reject_trail    = $(if ($null -ne $taskRow -and $taskRow.remark) { [string]$taskRow.remark } else { "（task.json 无打回轨迹记录）" })
                    }) -ForegroundColor Red
                    Write-StartRoleResult -Status "rejected" -ErrorCode "REENTRY_CAP_EXCEEDED" -ErrorMessage "会话复用重入计数已达上限（task $TaskId × $Role 重入 $($entry.reentries)/$reentryMax）——按上方四种出口裁决后重跑。"
                    exit 1
                }
                else {
                    Write-Host "[i] 会话复用：task $TaskId × $Role 的锚点会话 $($entry.sessionId) 存活（重入 $($entry.reentries)/$reentryMax）——指针投回原会话，保留其完整上下文（-NoReuse 可强制新建）。" -ForegroundColor Cyan
                    if (@(Get-RddBindings $root $entry.sessionId).Count) { Write-Err 'SESSION_BOUND: cannot insert work into a tree session' }
                    $ExistingSessionId = $entry.sessionId
                }
            }
        }
    }

    # --- reuse carrier (inplace-redo-session-reuse) ---------------------------
    # Re-delivery into an EXISTING session: no preset pre-check, no workspace,
    # no session.create, no badges/rename (the session already carries its
    # identity/title) — one queue-mode session.prompt with the pointer message
    # (+ the redo appendix when present). Failures never fall back to creating
    # a fresh session: the bridge classifies (pointer class) and decides; the
    # pointer message stays visible for a manual paste into the same session.
    if ($ExistingSessionId -and !(Test-RddChild)) {
        $previous = Read-RddState (Get-RddFlowSessionPath $root $ExistingSessionId)
        if ($previous -and (!$TaskJson -or $previous.task -ne $TaskId -or $previous.role -ne $Role -or $previous.archive -ne (Split-Path (Resolve-TaskJsonAbsolute) -Parent))) {
            Write-Err 'FLOW_TARGET_MISMATCH: session already assigned to another task or role'
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ExistingSessionId)) {
        if ($DryRun) {
            Write-Host "[DRYRUN] 模式:    dsh backend reuse ($DshUrl)" -ForegroundColor Yellow
            Write-Host "[DRYRUN] 项目根:  $root" -ForegroundColor Yellow
            Write-Host "[DRYRUN] 复用会话: $ExistingSessionId（跳过 preset/workspace/session.create/setBadges/rename 四步）" -ForegroundColor Yellow
            Write-Host "[DRYRUN] RPC 1:   POST $DshUrl/api/session.prompt" -ForegroundColor Yellow
            Write-Host "[DRYRUN] payload: sessionId=$ExistingSessionId mode=queue text=$pointerMessage" -ForegroundColor Yellow
            Write-StartRoleResult -Status "dry-run" -SessionId $ExistingSessionId -Reused $true -PointerMessage $pointerMessage -Roster (Get-DirectHandoffRosterPreview -Label (Get-DirectHandoffLabel))
            exit 0
        }
        Write-Step "检测到 dsh 运行时（$DshUrl），向角色 $Role 的既有会话投递指针（复用会话 $ExistingSessionId）..."
        $prompt = Invoke-DshApi -Method "session.prompt" -Payload @{
            sessionId = $ExistingSessionId
            mode      = "queue"
            content   = @(@{ type = "text"; text = $pointerMessage })
        }
        if ($prompt.status -ne "ok") {
            $reuseCode = ""
            if ($prompt.status -eq "business") {
                $detailsText = ""
                try { $detailsText = " details: $($prompt.details | ConvertTo-Json -Depth 6 -Compress)" } catch { }
                $reuseCode = [string]$prompt.code
                Write-Host "[x] 既有会话指针投递失败（业务错误 $($prompt.code)）: $($prompt.message)$detailsText" -ForegroundColor Red
            }
            else {
                $reuseCode = "UNREACHABLE"
                Write-Host "[x] dsh 服务不可达（$DshUrl）: $($prompt.message)" -ForegroundColor Red
            }
            Write-Host "[!] 会话 $ExistingSessionId 未收到指针；可在该会话内手动粘贴发送下面的指针消息（或由规划者 dispatch -NoReuse 重建新会话）：" -ForegroundColor Yellow
            Write-Host "[i] 指针消息: $pointerMessage" -ForegroundColor Cyan
            Write-StartRoleResult -Status "prompt-failed" -SessionId $ExistingSessionId -Reused $true -ErrorCode $reuseCode -ErrorMessage ([string]$prompt.message) -PointerMessage $pointerMessage
            exit 1
        }
        Write-Ok "已向角色 $Role 的既有会话投递指针（复用会话 sessionId: $ExistingSessionId）"
        Write-Host "[i] 指针消息: $pointerMessage" -ForegroundColor Cyan
        Write-Host "[i] 目标会话保留原上下文，目标角色已在原会话内继续工作，可点开查看进度" -ForegroundColor Cyan
        # reentry accounting (single-point-session-reuse): one tick per
        # SUCCESSFUL reuse delivery (投递失败不计数 — the failure paths above
        # exit before reaching here). Scope mirrors the anchor-write scope:
        # task-scoped single-point deliveries only (bridge dispatches carry
        # -GoalTreeRun and never tick; the PM intake callback carries no
        # -TaskId). Advisory: a persist failure warns, never blocks.
        if ($script:SessionReuseLibLoaded -and (Test-AnchorPlaneTaskScope -TaskIdNum $TaskId -GoalTreeRunMarker $GoalTreeRun -NoArchiveIntake:$NoArchive -GoalTreeWorkerMode:$GoalTreeWorker)) {
            $tickJson = Resolve-TaskJsonAbsolute
            if (-not [string]::IsNullOrWhiteSpace($tickJson)) {
                $tickArchive = Split-Path -Parent $tickJson
                $tickRead = Read-SessionAnchors -ArchivePath $tickArchive
                if ($null -ne (Get-SessionAnchorEntry -Anchors $tickRead.data -TaskIdNum $TaskId -RoleName $Role)) {
                    $null = Add-ReentryTick -Anchors $tickRead.data -TaskIdNum $TaskId -RoleName $Role
                    $tickWrite = Write-SessionAnchors -ArchivePath $tickArchive -Data $tickRead.data
                    if (-not $tickWrite.ok) {
                        Write-Host "[!] 重入计数落盘失败（advisory）：$($tickWrite.error)——投递已成功，上限软预算偏差 ±1 可接受" -ForegroundColor Yellow
                    }
                }
            }
        }
        $reuseRoster = Register-DirectHandoffSession -SessionId $ExistingSessionId -Label (Get-DirectHandoffLabel)
        Write-StartRoleResult -Status "reused" -SessionId $ExistingSessionId -Reused $true -PointerMessage $pointerMessage -Roster $reuseRoster
        exit 0
    }

    if ($DryRun) {
        Write-Host "[DRYRUN] 模式:    dsh backend ($DshUrl)" -ForegroundColor Yellow
        Write-Host "[DRYRUN] 项目根:  $root" -ForegroundColor Yellow
        Write-Host "[DRYRUN] preset:  $preset（经 agentPreset.list 预检存在性）" -ForegroundColor Yellow
        Write-Host "[DRYRUN] RPC 1:   POST $DshUrl/api/workspace.create" -ForegroundColor Yellow
        Write-Host "[DRYRUN] payload: path=$root（resolve-or-create，realpath 规范化）" -ForegroundColor Yellow
        Write-Host "[DRYRUN] RPC 2:   POST $DshUrl/api/session.create" -ForegroundColor Yellow
        # session-group-root: preview the SAME four-state outcome the real run
        # will narrate. The resolver is read-only by construction (DryRun never
        # writes the registry or the intake-origin sidecar).
        $dryLineage = Resolve-SessionLineageParent
        $dryParent = switch ([string]$dryLineage.outcome) {
            "grouped" { " parentSessionId=$($dryLineage.parent)（需求根会话：归档 $($dryLineage.archive) 已登记，侧栏按需求打包）" }
            "planner" { " parentSessionId=$($dryLineage.parent)（挂在规划者会话下：规划者发起——桥接派发/树外直交/先行立项）" }
            "caller" { " parentSessionId=$($dryLineage.parent)（挂在发起会话下：未锚定直交 / 树 worker / 续跑）" }
            "intake" { "（无血统父：立项 PM 建为侧栏顶层行，归档创建时登记为该需求的需求根/组头）" }
            "optout" { "（无血统父：-NoLineage 生效，侧栏顶层行）" }
            default { "（无血统父：本次会话未分组：$($dryLineage.reason)）" }
        }
        Write-Host "[DRYRUN] payload: workspaceId=<RPC 1 返回> agentPreset=$preset（入账 workspace，侧栏进项目文件夹）$dryParent modelPolicy=preset-config（钉预设模型，仅本引擎标记生效）" -ForegroundColor Yellow
        if ([string]$dryLineage.outcome -eq "caller" -and [string]$dryLineage.notice -eq "unanchored-direct") {
            Write-Host "[DRYRUN] 提示:    实跑输出 [!] 未锚定直交提示（修法：加 -TaskJson 归需求组）" -ForegroundColor Yellow
        }
        # planner-session-roster + session-list-badges: the setBadges/rename
        # RPCs print ONLY when they apply — an unmarked plain handoff keeps the
        # exact legacy DryRun lines (byte-for-byte regression anchor).
        $dryBadges = @(Get-SessionBadges)
        $rpcNo = 3
        if ($dryBadges.Count -gt 0) {
            $dryBadgesJson = $dryBadges | ConvertTo-Json -Compress
            if ($dryBadges.Count -eq 1) { $dryBadgesJson = "[{0}]" -f ($dryBadges | ConvertTo-Json -Compress) }
            Write-Host "[DRYRUN] RPC 3:   POST $DshUrl/api/session.setBadges" -ForegroundColor Yellow
            Write-Host "[DRYRUN] payload: sessionId=<RPC 2 返回> badges=$dryBadgesJson（rdd:* 结构芯片：值链/▶ 直交标记；角色胶囊由 preset 派生，不经此 RPC）" -ForegroundColor Yellow
            $rpcNo = 4
        }
        $dryTitle = Get-PinnedTitle -LegacyTitle (Get-SessionTitle) -BadgesPinned $true -Summary $TaskSummary
        if ($dryTitle) {
            Write-Host "[DRYRUN] RPC $rpcNo`:   POST $DshUrl/api/session.rename" -ForegroundColor Yellow
            Write-Host "[DRYRUN] payload: sessionId=<RPC 2 返回> title=$dryTitle（user 源钉住标题；失败降级警告不阻断）" -ForegroundColor Yellow
            $rpcNo++
        }
        Write-Host "[DRYRUN] RPC $rpcNo`:   POST $DshUrl/api/session.prompt" -ForegroundColor Yellow
        Write-Host "[DRYRUN] payload: sessionId=<RPC 2 返回> mode=queue text=$pointerMessage" -ForegroundColor Yellow
        # 预演结果行（意图态）：roster 预告将登记到哪个 run（歧义时列候选），派发前
        # 即可发现「无 run / 歧义」，registered 恒 false（未写入）。
        Write-StartRoleResult -Status "dry-run" -ParentSessionId ([string]$dryLineage.parent) -Lineage $dryLineage -Title $dryTitle -PointerMessage $pointerMessage -Roster (Get-DirectHandoffRosterPreview -Label (Get-DirectHandoffLabel))
        exit 0
    }

    Write-Step "检测到 dsh 运行时（$DshUrl），为角色 $Role 自动创建会话 ..."
    $result = Invoke-DshHandoff -Message $pointerMessage -Preset $preset

    # anchor write (single-point-session-reuse): the freshly created session
    # becomes the task×role anchor with a RESET reentry count (锚点在会话创建
    # 成功时写入；prompt-failed carries a created session too — the pointer may
    # be pasted manually into it later). Scope mirrors the auto-gate's task
    # scope: bridge dispatches (-GoalTreeRun) / NoArchive intake /
    # GoalTreeWorker never write single-point anchors — the two anchor systems
    # stay mutually invisible (R7). -NoReuse still anchors (the new session IS
    # the new anchor by contract). Advisory: a write failure warns and never
    # blocks the handoff (anchor plane is non-routing display state).
    if ($script:SessionReuseLibLoaded -and ($result.status -eq "done" -or $result.status -eq "prompt-failed") -and
        (Test-AnchorPlaneTaskScope -TaskIdNum $TaskId -GoalTreeRunMarker $GoalTreeRun -NoArchiveIntake:$NoArchive -GoalTreeWorkerMode:$GoalTreeWorker)) {
        $anchorJson = Resolve-TaskJsonAbsolute
        if (-not [string]::IsNullOrWhiteSpace($anchorJson)) {
            $anchorArchive = Split-Path -Parent $anchorJson
            $anchorData = Read-SessionAnchors -ArchivePath $anchorArchive
            $null = Set-SessionAnchorEntry -Anchors $anchorData.data -TaskIdNum $TaskId -RoleName $Role -SessionId ([string]$result.sessionId)
            $anchorWrite = Write-SessionAnchors -ArchivePath $anchorArchive -Data $anchorData.data
            if (-not $anchorWrite.ok) {
                Write-Host "[!] 会话锚点写入失败（advisory）：$($anchorWrite.error)——交接不受影响，后续打回将回退手动交接" -ForegroundColor Yellow
            }
        }
    }

    # --- roster auto-registration (direct-handoff-registration-closure #2) -----
    # 规划者持**恰一个**活跃桥接 run 的树外直交：成功后经子进程 register-session
    # 落花名册（只新增、永不改写既有行；无 run / 歧义 / 子进程失败一律降级警告并
    # 明示手动命令）。全部 advisory，永不阻断交接（边界 2）。
    $rosterResult = [ordered]@{ registered = $false; run_id = ""; reason = "not-applicable" }
    if ($result.status -eq "done" -or $result.status -eq "prompt-failed") {
        $rosterResult = Register-DirectHandoffSession -SessionId ([string]$result.sessionId) -Label (Get-DirectHandoffLabel)
    }

    switch ($result.status) {
        "done" {
            Write-Ok "已在 dsh 内为 $Role 创建会话（preset: $preset, sessionId: $($result.sessionId)）"
            if ($result.badges) {
                if ($result.badges.pinned) {
                    Write-Host "[i] 会话结构芯片已钉住（值链/▶ 直交标记；角色胶囊由 preset 派生）: $($result.badges.count) 枚" -ForegroundColor Cyan
                }
                else {
                    Write-Host "[!] 会话结构芯片钉住失败（$($result.badges.error)），角色胶囊与标题不受影响，会话照常创建与派发" -ForegroundColor Yellow
                }
            }
            if ($result.title) {
                if ($result.title.pinned) {
                    Write-Host "[i] 会话标题已钉住（user 源，不再随首消息重生成）: $($result.title.title)" -ForegroundColor Cyan
                }
                else {
                    Write-Host "[!] 会话标题钉住失败（$($result.title.error)），已降级跳过——会话照常创建与派发" -ForegroundColor Yellow
                }
            }
            Write-Host "[i] 指针消息: $pointerMessage" -ForegroundColor Cyan
            Write-Host "[i] 新会话已出现在 Web GUI 侧栏，目标角色已自动开工，可点开查看进度" -ForegroundColor Cyan
            $pinnedTitle = ""
            if ($null -ne $result.title -and $result.title.pinned) { $pinnedTitle = [string]$result.title.title }
            Write-StartRoleResult -Status "done" -SessionId ([string]$result.sessionId) -ParentSessionId ([string]$result.lineage.parent) -Lineage $result.lineage -Title $pinnedTitle -PointerMessage $pointerMessage -Roster $rosterResult
            exit 0
        }
        "preset-missing" {
            $availableText = ($result.availablePresets) -join ", "
            $presetMessage = "目标角色 preset 不存在: $($result.preset)。可用 preset: $availableText"
            Write-Host "[x] $presetMessage" -ForegroundColor Red
            Write-StartRoleResult -Status "preset-missing" -ErrorCode "PRESET_MISSING" -ErrorMessage $presetMessage -PointerMessage $pointerMessage
            exit 1
        }
        "business" {
            $detailsText = ""
            try { $detailsText = " details: $($result.details | ConvertTo-Json -Depth 6 -Compress)" } catch { }
            if ([string]$result.code -like "preset-model-*") {
                # preset-default-model (R5): the configured model was unusable, so
                # the plugin created NO session and delivered nothing. The server
                # message already names the preset, the source file and the three
                # fixes; add where the files live and how to list live models.
                Write-Host "[x] dsh 交接失败（业务错误 $($result.code)）: $($result.message)$detailsText" -ForegroundColor Red
                Write-Host "[i] 预设模型：本次未创建会话、未投递指针。按上方三条修法之一修改 preset-models.json（用户级 ~/.rdd/preset-models.json，项目级 <仓库根>/.rdd/preset-models.json）后重跑；当前可派遣模型可在任一角色会话用 rdd_models 工具查看。" -ForegroundColor Cyan
                Write-StartRoleResult -Status "business" -ErrorCode ([string]$result.code) -ErrorMessage ([string]$result.message) -PointerMessage $pointerMessage
                exit 1
            }
            $businessMessage = "dsh 交接失败（业务错误 $($result.code)）: $($result.message)$detailsText"
            Write-Host "[x] $businessMessage" -ForegroundColor Red
            Write-StartRoleResult -Status "business" -ErrorCode ([string]$result.code) -ErrorMessage ([string]$result.message) -PointerMessage $pointerMessage
            exit 1
        }
        "prompt-failed" {
            $failure = $result.failure
            $failureCode = ""
            if ($failure.status -eq "business") {
                $reason = "业务错误 $($failure.code): $($failure.message)"
                $failureCode = [string]$failure.code
            } else {
                $reason = $failure.message
                $failureCode = "UNREACHABLE"
            }
            Write-Host "[x] 会话已创建（$($result.sessionId)）但指针消息发送失败: $reason" -ForegroundColor Red
            if ($result.title -and -not $result.title.pinned) {
                Write-Host "[!] 会话标题钉住亦失败（$($result.title.error)），已降级跳过" -ForegroundColor Yellow
            }
            Write-Host "[!] 可在 Web GUI 侧栏点开该会话，手动粘贴发送下面的指针消息：" -ForegroundColor Yellow
            # stale-blank-lineage: the created session is still a BLANK workspace member, and the host's
            # New Session adopts the first blank member as its next draft (nesting it under this
            # requirement's fold group). That is the quickest way to reopen it for the manual paste —
            # and the reason an abandoned one must be archived rather than left behind (the
            # rdd-goal-tree plugin archives never-opened blank lineage sessions once they are stale).
            Write-Host "[!] 注意：该会话目前仍是空白会话——在同一工作区点「新会话」会直接复用它（带需求分组时仍归本需求折叠组）；若不打算手动投递，请在侧栏归档它（或 POST /rdd-api session.archive），rdd-goal-tree 插件默认也会在 30 分钟后自动归档从未被打开的空白带需求分组的血统会话" -ForegroundColor Yellow
            Write-Host "[i] 指针消息: $pointerMessage" -ForegroundColor Cyan
            Write-StartRoleResult -Status "prompt-failed" -SessionId ([string]$result.sessionId) -ParentSessionId ([string]$result.lineage.parent) -Lineage $result.lineage -ErrorCode $failureCode -ErrorMessage $reason -PointerMessage $pointerMessage -Roster $rosterResult
            exit 1
        }
        "unreachable" {
            Write-Host "[x] dsh 服务不可达（$DshUrl）: $($result.message)" -ForegroundColor Red
            if ($result.httpStatus -eq 403) {
                Write-Host "[i] HTTP 403：Host 不在信任栅栏内。DSH_WEB_URL 指向非 loopback 地址时，需在 dsh 启动时以 --trusted-host 声明该地址。" -ForegroundColor Cyan
            }
            Write-Host "[!] 人工回退：在 Web GUI 侧栏新建会话并选择 preset $preset，粘贴发送下面的指针消息：" -ForegroundColor Yellow
            Write-Host "[i] 指针消息: $pointerMessage" -ForegroundColor Cyan
            $unreachableExtra = $null
            if ([int]$result.httpStatus -gt 0) { $unreachableExtra = @{ http_status = [int]$result.httpStatus } }
            Write-StartRoleResult -Status "unreachable" -ErrorCode "UNREACHABLE" -ErrorMessage ([string]$result.message) -PointerMessage $pointerMessage -ErrorExtra $unreachableExtra
            exit 1
        }
        default {
            Write-Err "dsh 交接返回未知结果: $($result.status)"
        }
    }
}

# --- CLI backend (default / Plus fallback) ----------------------------------
$opencode = Find-OpencodeExecutable
if (-not $opencode) { Write-Err "未找到 opencode（.cmd/.exe/.bat），请先安装 (npm install -g opencode-ai)" }

$message = Add-ExecutionContext (Build-PromptMessage)
$useWt = Test-WindowsTerminal

if ($DryRun) {
    Write-Host "[DRYRUN] 模式:      $mode (cli backend)" -ForegroundColor Yellow
    Write-Host "[DRYRUN] 项目根:    $root" -ForegroundColor Yellow
    Write-Host "[DRYRUN] opencode:  $opencode" -ForegroundColor Yellow
    Write-Host "[DRYRUN] 预填消息:  $message" -ForegroundColor Yellow
    if ($useWt) {
        Write-Host "[DRYRUN] 终端:     Windows Terminal (wt.exe)" -ForegroundColor Yellow
    } else {
        Write-Host "[DRYRUN] 终端:     PowerShell 窗口 (wt.exe 不可用，降级)" -ForegroundColor Yellow
    }
    Write-StartRoleResult -Status "dry-run" -PointerMessage $message
    exit 0
}

Write-Step "为角色 $Role 开新窗口 ..."
if ($useWt) {
    Start-WithWindowsTerminal -Root $root -Message $message -Opencode $opencode
    Write-Ok "已开启 Windows Terminal 窗口"
} else {
    Start-WithPowerShell -Root $root -Message $message -Opencode $opencode
    Write-Ok "已开启 PowerShell 窗口"
}

Write-Host "[i] 预填消息: $message" -ForegroundColor Cyan
Write-Host "[i] 在新窗口按回车发送即可进入 $Role 角色" -ForegroundColor Cyan
# CLI 开窗形态无 dsh 会话 id（边界）：结构化「无会话 id」结果行，不报错。
Write-StartRoleResult -Status "no-session" -PointerMessage $message
