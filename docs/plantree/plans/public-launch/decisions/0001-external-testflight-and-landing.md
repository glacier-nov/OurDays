# Decision 0001 — 外部 TestFlight 与介绍页的关键决策

日期：2026-06-17　状态：已归档（用户确认过；站点部分已作废，见后续）

后续：介绍页现在统一在 [ourdays.cn](https://ourdays.cn)，源码在本仓库 `docs/site/`，部署见 `docs/site/deploy/README.md`。本篇原有的「站点域名」「介绍页落点」两节讲的是早期的站点方案，已经不用，2026-12-27 删去。

## 1. 介绍页语言 → 中英双语
- 与 App 的中英双语定位一致，覆盖更多外部 TestFlight 用户。页面内可切换或并排。

## 2. TestFlight 执行方式 → 我用 ASC API 代为操作
- 用已配置的 ASC API key 核查构建、创建/确认外部测试组、提交 Beta App Review、审核通过后开启 public link。
- **安全闸**：任何对 Apple 的提交动作（提交 Beta App Review、开启公开链接）执行前先向用户确认。
