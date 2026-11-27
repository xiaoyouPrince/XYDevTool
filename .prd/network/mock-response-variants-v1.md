# Mock 响应变体（多场景）— PRD v1

> **状态**：P0～P2 已实现  
> **模块**：Network / Mock Response Variants  
> **最后更新**：2026-11-27  
> **范围**：任意 Method+Path（及可选 Query）路由，与具体业务接口无关

---

## 1. 目标

同一条 Mock 路由可配置 **多套命名响应**，用于 UI 多状态联调。支持：

| 模式 | 行为 |
|------|------|
| **固定当前** | 始终返回选中的那一条变体 |
| **随机** | 每次请求在「已启用」变体中随机一条 |
| **按请求匹配** | 用请求 Body（JSON）的字段条件匹配变体；不中则回退固定当前 |

录入以 **另存 / 复制 / 贴 JSON** 为主，不绑死某一业务字段。

## 2. 已定决策

| 项 | 结论 |
|----|------|
| 作用域 | 按 `routeKey`（Method+Path[+Query]），通用 |
| 与资产/自定义返回 | 该路由 **已配置变体且至少一条启用** 时，变体优先于单条资产/override/历史来源 |
| 匹配条件 | 点分 JSON 路径 + 期望值（字符串化比较）；同变体内条件为 **AND**；变体按列表顺序 **先中先得** |
| 无匹配 | `matchBody` 下无命中 → 回退 `activeVariantId`，再回退第一条启用 |
| 持久化 | 写入 `MockPreferences.routeVariantConfigs`；随 Mock 资产包可选导出/导入 |
| 非 JSON Body | 按请求匹配时无法解析 → 直接回退固定当前 |

## 3. 分期

| 阶段 | 内容 |
|------|------|
| **P0** | 变体 CRUD、固定当前、从当前响应另存/复制、命中日志带变体名 |
| **P1** | 随机（仅启用项） |
| **P2** | 按 Body 字段条件匹配 |

本 PRD 一次交付 P0～P2。

## 4. 数据模型（摘要）

```text
MockRouteVariantConfig
  routeKey, mode(fixed|random|matchBody), activeVariantId?
  variants[]: MockResponseVariant
    id, name, enabled, statusCode, contentType, bodyText
    matchConditions[]: { jsonPath, expectedValue }
```

## 5. 场景包 JSON（人手可写，推荐）

与内部 `routeVariantConfigs`（含 UUID）分离：日常用场景包。

| 字段 | 说明 |
|------|------|
| `version` | 1 |
| `method` / `path` / `query?` | 可省略；省略时从某路由窗导入 → 当前路由 |
| `mode` | `fixed` / `random` / `matchBody` |
| `active` | 当前变体 **名称** |
| `variants[].name` | 必填 |
| `variants[].body` | **真 JSON**（对象/数组） |
| `variants[].match` | `{ "json.path": "期望值" }` 简写 |
| `routes` | 多路由时用数组；与单路由扁平二选一 |

变体窗：**导入 JSON…** / **导出 JSON…** / **复制模板**。

## 6. 验收

1. 任意路由可打开「响应变体」，添加多套 JSON，固定某一套后手机反复请求结果一致  
2. 切随机后连续请求可落到不同启用变体  
3. 按请求匹配：改请求 Body 中某字段可命中对应变体；不匹配时回退固定  
4. 未配置变体的路由行为与改前一致（资产 > override > 历史）  
5. 导出/导入 Mock 资产包可带上变体配置（有则还原）  
6. 场景包 JSON 可一键导入/导出；无 UUID；`body` 为真 JSON

## 7. 修订记录

| 日期 | 变更 |
|------|------|
| 2026-11-27 | 初版：通用路由变体库；固定 / 随机 / 按 Body 匹配 |
| 2026-11-27 | P0～P2 落地：模型/命中/UI/导出/Help |
| 2026-11-27 | 场景包 MockVariantPack：人手可写 JSON + 变体窗导入导出 |
