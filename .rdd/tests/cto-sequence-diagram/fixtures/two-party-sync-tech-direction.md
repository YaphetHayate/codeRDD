---
requirement_id: req-tips-collide-dedupe
priority: 中
role: cto
status: active
acceptance_ref: requirements/tips-collide-dedupe.md（对齐验收标准 1/2）
---

# tips 碰撞去重判定 — 技术方向文档

## 需求概述

tips add 命中近重复候选时，由引擎机械判定记碰撞还是建新条目，一次同步 CLI 调用完成。

## 变更地图

project-root/
└── rdd-engine/
    └── scripts/
        └── `rdd-engine/scripts/tips.ps1`   [修改] candidates 召回后新增同根因机械判定分支（碰撞计数 + target 挂载）

[新增] 0 | [修改] 1 | [删除] 0 | 无新增依赖

## 技术方案
每项一句话，不做展开：

- **方案依据**：单模块内部判定（业界成熟做法：近重复判定的机械阈值；项目契合点：复用 candidates 召回链路，两方同步调用无跨模块交互）
- **存储**：条目 JSON 已有 count 字段原地自增，无新存储
- **落盘时机**：add 命令判定分支内同步写回，无独立落盘点
- **向后兼容**：判定异常时回退现有行为（仅记录警告，不阻断 add）
- **字段命名**：沿用既有 count/by/sawTip 字段，无新增字段

> 对方案有疑问或需了解决策理由，请查阅附带产物 `*-decisions.md`。

## 驳回记录

| 轮次 | 日期 | 发起方 | 理由 | 被驳回方回应 | 最终裁决 | 状态 |
|------|------|--------|------|-------------|----------|------|
| - | - | - | - | - | - | - |
