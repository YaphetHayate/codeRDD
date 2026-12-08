# 视觉基底库管理（UX 自有资产 · 跨需求）

> 本文件定义 UX 视觉基底库的**维护规范**：库结构、页面入口声明、采集流程、新鲜度红线。基底协议（稿基于什么、获取链顺序）单源在 `mockup-generation.md`；本文件回答"库怎么管"。

## 1. 库结构与职责边界

```
.rdd/visual-base/            ← 与 .rdd/design-system/ 同级，跨需求存活
  entries.json               ← 页面入口声明（唯一真相源，UX 维护）
  main-screen.png            ← capture 引擎产物（UX 刷新）
  shop.png
  shop-locked.png            ← 同页多状态
```

| 资产 | 归属 |
|------|------|
| entries.json（声明内容） | **UX 写、UX 改**——入口参数是设计知识（页面键、点位、等待节奏） |
| 截图产物 | **UX 采**——跑 capture 引擎自动生成并登记 |
| capture 引擎本体 | 框架资产（`rdd-engine/scripts/visual-base-capture.mjs`），不随项目改 |
| 构建产物（引擎项目） | DEV 域——UX 只申报"请构建"，不自己构建 |
| 状态种子钩子 | DEV/QA 一次性提供（见 §7），UX 消费 |

与 `design/mockups/base/` 的关系：**库是真相源，归档拷贝是需求内不可变引用**——每条需求所需基底在 Stage 0 从库拷贝到本次归档的 `mockups/base/`，此后库内更新不影响已归档需求。

## 2. entries.json 声明规范

```json
{
  "format_version": 1,
  "capture": { "viewport": [720, 1280] },
  "pages": {
    "shop": {
      "title": "商城",
      "kind": "engine-deep-page",
      "viewport": [720, 1280],
      "states": {
        "default": { "boot": true, "steps": [ { "tap": [360, 1100], "wait_ms": 800 } ] }
      },
      "artifacts": { "default": { "file": "shop.png", "captured_at": "...", "build_commit": "abc123", "capture_tool": "visual-base-capture v1" } },
      "notes": "720×1280 设计分辨率坐标系"
    }
  }
}
```

- `kind` 四分类：`web-route`（URL 深链直达）/ `engine-first-screen`（boot 后即达）/ `engine-deep-page`（boot 后需点击序列）/ `needs-seed`（需状态种子，采集时自动跳过并报告）
- 状态声明三选一入口：`url`（web 路由）| `boot` + 可选 `wait_ms`/`steps`（引擎页）| `needs_seed: true`
- `steps` 元素：`{ "wait_ms": n }`、`{ "tap": [x, y] }`、可选 `wait_ms_after`；坐标为视口坐标（默认即设计分辨率——标点位是 UX 本职）
- `artifacts` 由引擎回写，**不手编**（手写会被下次采集覆盖）

## 3. capture 引擎用法

```
# 引擎项目：伺服构建产物采集
node <rdd-engine>/scripts/visual-base-capture.mjs --project <项目根> --serve build/web-desktop

# Web 项目：直连 dev server
node <rdd-engine>/scripts/visual-base-capture.mjs --project <项目根> --url http://127.0.0.1:5173

# 只核查不采集（Stage 0 常用）
node <rdd-engine>/scripts/visual-base-capture.mjs --project <项目根> --dry-run
```

- 运行要求：Node ≥ 22（内置 WebSocket）、系统 Edge/Chrome（`--browser` 可指定路径）
- 行为语义：伺服/直连 → 无头浏览器 → 按声明逐状态采集 → 截图落库 → 回写 `artifacts` 元数据
- 韧性：浏览器启动重试 3 次；单状态失败自动重启浏览器重试一次；CDP 指令断线即报（30s 超时）；5min 看门狗强制带报告退出——**永不静默死锁**
- 输出：stdout JSON（`ok/report/problems`）；`report.status` ∈ captured/missing/stale/skipped/error；错误级 problems > 0 → 退出码 1（missing/stale/skipped 属报告项不失败）
- `--page <key>` 只采指定页；`--out <dir>` 重定向输出（排障用）

## 4. 采集与登记流程（Stage 0 核查闭环）

1. **dry-run**：`--dry-run` 输出全库状态（missing/stale/skipped）
2. **补缺/刷新**：对 missing/stale 的页面键补声明（首次）或直接采集
3. **采集**：跑引擎（全量或 `--page` 定向）；检查 report 全 captured
4. **拷贝入档**：本需求要用的基底拷贝到 `design/mockups/base/`，命名带场景后缀（如 `shop-16x9.png`）
5. **失败处置**：浏览器/环境级失败按 §7 申报；声明级失败（点位不对、等待不足）修声明重采——这是 UX 自留地，不需要任何人介入

## 5. 新鲜度红线

- 登记元数据记 `build_commit`（采集时的 HEAD）；**判定过期 = 登记 commit ≠ 当前 HEAD**（不看文件 mtime——增量构建只改内部文件，表面时间戳会骗人）
- 页面有**实质变更**（布局/组件/视觉参数落地）后，对应页面键必重采——UX 在收尾自检时核对：本需求若改了某页，该页基底下轮作废
- dry-run 的 `stale` 报告即红线清单；Stage 0 见 stale 必处理后才可作为基底使用

## 6. 项目类型适配

| 项目形态 | 声明写法 | 前置 |
|----------|---------|------|
| Web（SPA/MPA） | `kind: web-route`，`url: "/shop"`；`capture.base_url` 填 dev server | dev server 可起（项目自身工具链） |
| 引擎 · 首屏 | `kind: engine-first-screen`，`{ boot: true, wait_ms: 4000 }` | 构建产物在盘（`--serve` 指向） |
| 引擎 · 深页 | `kind: engine-deep-page`，boot + `steps` 点击序列 | 同上 + 点位（看着跑起来的应用记） |
| 状态种子页 | 状态声明 `needs_seed: true` | 一次性申报（§7）；默认态基底通常够用 |

## 7. 一次性申报路径（低频例外，日常刷新零沟通）

| 缺口 | 申报对象 | 申报内容 | 之后 |
|------|---------|---------|------|
| 构建产物缺失/过期 | DEV | "请构建 web-desktop 产物"（不是请截图） | 产物在盘，UX 自采 |
| 状态种子 | DEV/QA | "需要 XX 状态的进入钩子（seed API/存档注入）" | UX 在声明里消费 |
| 无浏览器环境 | 用户 | "本机无 Edge/Chrome，无法自动采集" | 降级为用户截图（获取链第 3 级） |

## 8. 框架不能消掉的边界（诚实清单）

1. **引擎项目构建前置**：`build/` 产物是 DEV 域（gitignored 本地构建）——UX 申报构建，产物 commit 随基底登记
2. **needs-seed 页面**：特定状态（锁定/成就/空仓）需要项目侧种子钩子，框架无法凭空构造
3. **无前端产物项目**：不适用本库（无基底可截）——基底协议正确路由"从零 + 失真声明"
4. **运行环境**：Node ≥ 22 + 无头浏览器；缺失时报错而非静默降级（不做假基底）
