---
requirement_id: req-openspec-sync-engine
priority: 高
role: cto
status: active
acceptance_ref: requirements/openspec-sync-engine.md（对齐验收标准 1/2/5/6/8）
---

# OpenSpec 单向同步导出引擎 — 技术方向文档

## 需求概述

在 rdd-engine 内新增一组独立的 OpenSpec 单向同步命令，把 CodeRDD 归档单向投影为 OpenSpec 完整产出。

## 变更地图

project-root/
├── rdd-engine/
│   ├── scripts/
│   │   ├── `rdd-engine/scripts/openspec-sync.ps1`             [新增] 同步命令集（enable/disable/stage/publish/sync-tasks/archive）
│   │   └── `rdd-engine/scripts/openspec-sync.cmd`             [新增] Windows 命令入口
│   └── references/
│       └── `rdd-engine/references/openspec-adapter-guide.md`   [新增] 映射表/capability 命名/delta 默认/覆盖策略/命令手册
└── .rdd/
    └── `.rdd/openspec/config.json`                            [新增] 项目级开关与策略（enable 时生成）

[新增] 3 | [修改] 0 | [删除] 0 | 无新增依赖

## 技术方案
每项一句话，不做展开：

- **方案依据**：单向导出器 + 两段式暂存/发布（业界成熟做法：构建产物 staging→publish 模式；项目契合点：与 task.json / decisions.jsonl「引擎写、角色只经 CLI」同模式）
- **存储**：归档内暂存区 `.rdd/changes/archive/<x>/openspec/` 镜像 OpenSpec change 结构，publish 纯复制到 `openspec/changes/`
- **落盘时机**：stage 重跑覆盖刷新 proposal/design/tasks；specs 骨架已存在则跳过并列出
- **向后兼容**：未开启项目零变化（配置不存在或 enabled=false 时全命令拒绝且不落盘）；核心引擎零逻辑改动
- **字段命名**：capability = 需求件名（artifact-deletion.md → specs/artifact-deletion/spec.md）
- **关键交互时序**：两阶段暂存/发布 + validate 闭环（PM/Engine/CTO/openspec CLI 四方交互，命中触发条件）
  ```mermaid
  sequenceDiagram
      participant PM as PM
      participant Engine as Engine
      participant CTO as CTO
      participant CLI as openspec CLI
      PM->>Engine: stage（归档投影 → 暂存区）
      Engine->>CLI: openspec validate <归档短名> --strict
      alt 校验通过
          CLI-->>Engine: 退出码 0
          PM->>Engine: publish（用户确认后）
          Engine-->>PM: 写入 openspec/changes/ 清单
      else 校验失败
          CLI-->>Engine: 错误清单（非零退出）
          Engine-->>PM: spec 修正提示（回到改写）
      end
      CTO->>Engine: stage（补 design + tasks）
      Engine->>CLI: validate --strict（复跑）
      CLI-->>Engine: 结果回执
      Note over Engine,CLI: 完工信号 = 用户显式 archive（二次确认不可关）
  ```

> 对方案有疑问或需了解决策理由，请查阅附带产物 `*-decisions.md`。

## 驳回记录

| 轮次 | 日期 | 发起方 | 理由 | 被驳回方回应 | 最终裁决 | 状态 |
|------|------|--------|------|-------------|----------|------|
| - | - | - | - | - | - | - |
