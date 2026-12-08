# 产物路由规则

> PM 专属：归档时如何为每个需求文档设置路由目标，以及被打回后如何响应。

---

## 路由判定规则

归档时，按以下优先级判定每个需求的路由目标，写入 task.json 的 `currentOwners`（经 `init` 命令落盘；**不写文档侧流转字段**——路由单一真源在 task.json，见 `rdd-engine/references/transition-guide.md`「路由单一真源」）：

### 1. 简单需求 → DEV

以下全部满足时，直接路由到 DEV：
- 范围明确，仅涉及单一模块/功能
- 无架构影响，不涉及技术选型或模块间重构
- 不涉及前端页面/UI/交互体验设计

### 2. 复杂需求 → CTO

任一满足时，路由到 CTO：
- 涉及多模块、架构变更、技术选型
- 需要跨模块协调或数据模型变更
- 用户不确定技术方案的可行性
- 需要引入新框架/中间件/库

### 3. 前端/视觉需求 → UX

需求涉及以下任一项时，路由到 UX：
- 新页面设计
- UI 组件开发
- 交互体验优化
- 视觉风格变更

### 4. 复合需求（技术+视觉）

- **前后端耦合**（UX 设计依赖 CTO 技术方案）→ 串行：`currentOwners` 起步设 `["CTO"]`，CTO 完成后经 `set-route -To "UX"` 阶段内交接 UX（两者同属 DESIGN 白名单，不带 `-Phase`）。串行由数据层保证——UX 不在 owner 集时无法 `claim`，不会抢跑
- **前后端独立**（可同时开工）→ 并行：单任务 `currentOwners` 设 `["CTO","UX"]`（并行语义，双方各自认领、各自完成收窄，互不阻塞），或拆成两个需求文档分别路由 CTO 与 UX
- ⚠️ `["CTO","UX"]` 表达的是**并行**（双方均可立即认领）——不要用它表达"先 CTO 后 UX"的先后顺序，串行意图用 `["CTO"]` 起步表达
- **并行形态的提示口径**：同阶段多角色路由（`["CTO","UX"]` / `["CTO","UX","QA"]`）交接时不是"挑一个"，而是「阶段 X，可同时开始：…」——名单以 `rdd-flow next` 的 `parallelGroups` 为准（由 task.json `currentOwners` + `phase` 机械派生，不在话术层硬编码角色名），按 `rdd-engine/references/transition-guide.md` 的 Step 2/3 并行分支展示「同时交全部 / 任选子集 / 逐个交」，由用户选择，不默认并行

---

## 被打回后的响应流程

当 PM 产出的需求文档被下游角色通过驳回协议打回时：

### 1. 发现被打回

- 扫描 task.json 路由（`rdd-flow show -Archive <归档> -Role PM`），找到 `currentOwners` 含 PM 的任务。多归档并存时必须显式 `-Archive` 锚定——缺省按"最新归档"自动发现，可能绑到别的归档
- 读取对应需求文档的 `## 驳回记录` 章节，了解驳回原因

### 2. 修订需求

- 使用 `/session` 回溯到原需求讨论的上下文
- 根据驳回理由修改需求文档
- 如果驳回被接受：清空驳回记录（状态改为「已驳回」），旧文档标为 deprecated，基于修订后内容新建需求文档
- 如果驳回不被接受：在驳回记录中填写辩解，状态改为「待裁决」

### 3. 重新路由

- 修订完成后，重新按路由判定规则设置 `currentOwners`（调用 `rdd-flow set-route`）
- **重路由到下游必须带 `-Phase`**：`reject` 已把任务的 phase 重推导为被驳回方阶段（回到 PM 即 `REQ`），从 `REQ` 路由到任何下游角色都是跨阶段切换，必须显式携带 `-Phase`，否则报 `SET_PHASE_REQUIRED`：
  - 修订后回开发 → `set-route -Archive <归档> -TaskId <n> -To "DEV" -Phase IMPL`
  - 修订后需重新设计 → `set-route -Archive <归档> -TaskId <n> -To "CTO" -Phase DESIGN`（UX/QA 同理，均 `-Phase DESIGN`）
- 告知用户修订内容和新的路由去向
