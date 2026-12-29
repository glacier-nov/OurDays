<p align="center"><img src="docs/site/assets/appicon.jpg" width="96" alt="OurDays app icon"></p>

<h1 align="center">OurDays</h1>

<p align="center"><b>简体中文</b> | <a href="README.en.md">English</a></p>

<p align="center">
  <b>严格两人配对</b>的情侣共享日历，支持 <b>iPhone（iOS 18+）与 Mac（macOS 15+）</b>。<b>没有服务器、没有账号体系、没有第三方依赖</b>——各自挑选要共享的系统日历，所有数据只存于两个人自己的 iCloud（<code>CKShare</code>），<b>完全开源、永久免费</b>。
</p>

<p align="center">
  <a href="https://apps.apple.com/cn/app/id6772868166"><img alt="App Store" src="https://img.shields.io/badge/App%20Store-OurDays-0D96F6?logo=apple&logoColor=white"></a>
  <a href="https://ourdays.cn"><img alt="官网" src="https://img.shields.io/badge/官网-ourdays.cn-ff7a59"></a>
  <a href="https://ourdays.cn/mac/OurDays.dmg"><img alt="Mac DMG" src="https://img.shields.io/badge/Mac-下载%20DMG-555?logo=apple&logoColor=white"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-green.svg"></a>
  <a href="https://github.com/siliconhiker/OurDays/actions/workflows/ios-ci.yml"><img alt="iOS CI" src="https://github.com/siliconhiker/OurDays/actions/workflows/ios-ci.yml/badge.svg"></a>
  <a href="https://linux.do"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX-DO-FFB003.svg?logo=data:image/svg%2bxml;base64,DQo8c3ZnIHhtbG5zPSJodHRwOi8vd3d3LnczLm9yZy8yMDAwL3N2ZyIgd2lkdGg9IjEwMCIgaGVpZ2h0PSIxMDAiPjxwYXRoIGQ9Ik00Ni44Mi0uMDU1aDYuMjVxMjMuOTY5IDIuMDYyIDM4IDIxLjQyNmM1LjI1OCA3LjY3NiA4LjIxNSAxNi4xNTYgOC44NzUgMjUuNDV2Ni4yNXEtMi4wNjQgMjMuOTY4LTIxLjQzIDM4LTExLjUxMiA3Ljg4NS0yNS40NDUgOC44NzRoLTYuMjVxLTIzLjk3LTIuMDY0LTM4LjAwNC0yMS40M1EuOTcxIDY3LjA1Ni0uMDU0IDUzLjE4di02LjQ3M0MxLjM2MiAzMC43ODEgOC41MDMgMTguMTQ4IDIxLjM3IDguODE3IDI5LjA0NyAzLjU2MiAzNy41MjcuNjA0IDQ2LjgyMS0uMDU2IiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZWNlY2VjO2ZpbGwtb3BhY2l0eToxIi8+PHBhdGggZD0iTTQ3LjI2NiAyLjk1N3EyMi41My0uNjUgMzcuNzc3IDE1LjczOGE0OS43IDQ5LjcgMCAwIDEgNi44NjcgMTAuMTU3cS00MS45NjQuMjIyLTgzLjkzIDAgOS43NS0xOC42MTYgMzAuMDI0LTI0LjM4N2E2MSA2MSAwIDAgMSA5LjI2Mi0xLjUwOCIgc3R5bGU9InN0cm9rZTpub25lO2ZpbGwtcnVsZTpldmVub2RkO2ZpbGw6IzE5MTkxOTtmaWxsLW9wYWNpdHk6MSIvPjxwYXRoIGQ9Ik03Ljk4IDcwLjkyNmMyNy45NzctLjAzNSA1NS45NTQgMCA4My45My4xMTNRODMuNDI2IDg3LjQ3MyA2Ni4xMyA5NC4wODZxLTE4LjgxIDYuNTQ0LTM2LjgzMi0xLjg5OC0xNC4yMDMtNy4wOS0yMS4zMTctMjEuMjYyIiBzdHlsZT0ic3Ryb2tlOm5vbmU7ZmlsbC1ydWxlOmV2ZW5vZGQ7ZmlsbDojZjlhZjAwO2ZpbGwtb3BhY2l0eToxIi8+PC9zdmc+"></a>
</p>

https://github.com/user-attachments/assets/42fc867b-9cdc-41ec-a2e4-041bf91b71c9

<p align="center"><sub>不到两分钟的宣传片（中文配音 + 字幕），也可在 <a href="https://ourdays.cn/#video">ourdays.cn</a> 观看。<br>
⬇ <a href="https://github.com/siliconhiker/OurDays/raw/main/docs/site/assets/promo.mp4">下载 mp4</a></sub></p>

---

## 核心亮点

- **天生严格两人设计**：日视图「我 / 对方」双列时间轴并排呈现，接受的邀请以共同日程横跨两列；**两人有时差时同屏对照两地时间**；内置「配对第 N 天」、第三方闯入冲突提醒，以及双边同步生效的干净解除配对（自动清理前任数据）。
- **零服务器、零账号、100% 自有 iCloud**：不运营任何自建后台、无广告、无订阅、无第三方统计 SDK，只靠 Apple CloudKit 私有区与 `CKShare` 在两人设备间直连同步，代码完全开源、永久免费。
- **直接复用手机上已有的所有日历**：通过系统 EventKit 镜像 iCloud、Google、Outlook 及本机日历，不上传任何账号密码；提供**全局四档共享可见性**（完整详情 / 标题+地点 / 仅忙碌 / 隐藏），并默认只共享配对日之后的日程（配对前历史需申请批准）。
- **内置日程邀请、评论动态与免服务器即时推送**：日历页「+」一步新建并邀请对方，接受后自动写入对方系统日历；支持带头像的日程评论与「动态」聚合流（自己的日程未同步即可先留言）；通过 `CKQuerySubscription` + `PartnerNudge` 由 iCloud 直接发可见推送，几秒内到达。
- **原生 iPhone 与 Mac 体验**：App Store 与 Apple 公证 Mac DMG 共享同一份 iCloud 数据；同一 Apple ID 下经私有 `OwnDevices` 接力备注名、所选日历、可见性、语言与配对日，并通过 `stableKey` 跨设备去重；支持宽屏与折叠屏，中国大陆 iCloud 账号在 iOS 26 / macOS 26 上自动走「请求加入」一键同意（iOS 18–25 回退手机号 / 邮箱邀请）。

## 界面

| 双栏日视图 | 日程详情与评论 | 我们：配对第 N 天 | 昵称与头像 |
| --- | --- | --- | --- |
| ![双栏日视图](docs/site/assets/dayview.webp) | ![日程详情与带头像的评论](docs/site/assets/comments.webp) | ![我们页：配对第 1 天](docs/site/assets/pairing.webp) | ![我的头像编辑](docs/site/assets/profile.webp) |

App 采用四个标准 Tab：

- **日历**：日 / 周视图双列时间轴，重叠日程并列，已接受的邀请横跨两列，全天日程单独一栏；知道对方时区且有时差时显示双时区刻度，右上角「+」新建或发起邀请。
- **动态**：跨日程评论聚合流，最新在前，未读数显示在 Tab 角标。
- **邀请**：收到的日程邀请与配对前历史申请待办列表，已处理与已过期的自动沉底。
- **我们**：四步配对引导 / 配对第 N 天、双方昵称与头像、中英切换、共享日历与可见性设置、双时区与时区同步（默认不发送）、数据恢复与全清入口。

## 工作原理一览

双方各自在自己的 iCloud 私有库中维护一个 `CoupleSpace` zone，所有共享记录挂在 `couple-space-root` 下，通过一条 `CKShare` 只读共享给对方。**zone 的 `ownerName`（CloudKit `userRecordID`）就是权威身份**，自己写自己的私有区，给对方的评论和回应写进对方的共享区；完整记录类型、同步管线与代码结构见 [系统架构](docs/architecture.md)。

![OurDays 数据同步架构：两个私有 zone，各自一条 CKShare，互相只读](docs/diagrams/sync-architecture.png)

### 数据安全四问速览

完整说明见 [数据安全与隐私 FAQ](docs/data-safety.md)：

- **数据在哪里？** 仅存在你自己的 iCloud（共享区 `CoupleSpace` + 仅限自己设备可见的 `OwnDevices`）和本机缓存中，无服务器经手，且从不篡改原有系统日历。
- **升级会丢数据吗？** 不会；iCloud 数据不受影响，本地缓存走轻量迁移，即便缓存清空也可从 EventKit 与云端重建。
- **解除配对会怎样？** 依次删除我的 `CKShare`、清除我私有区中前任的评论 / 全部邀请与历史申请 / 全部 `PartnerNudge`、**退出对方的共享**，并清空本地对方数据，双方一并回到未配对状态。
- **重装或换新设备（如加 Mac）会怎样？** 只要同一 Apple ID 的 `OwnDevices` 中已有 `OwnSettings`，重装或新设备会自动续用现有 iCloud 数据而不弹窗，避免误删另一台活跃设备的数据；需要彻底清空时可在「我们 → 更多 → 数据与恢复」中「删除我的 iCloud 数据」。

## 安装与本地构建

- **iPhone / Mac App Store**：前往 [App Store](https://apps.apple.com/cn/app/id6772868166) 下载（iOS 18.0+ / macOS 15.0+）。
- **Mac 公证 DMG**：从 [ourdays.cn](https://ourdays.cn/mac/OurDays.dmg) 或 [GitHub Release](https://github.com/siliconhiker/OurDays/releases/latest) 下载并拖入「应用程序」。它与 Mac App Store 版是同一个 App、同一份 iCloud 数据，一台 Mac 仅需保留一份；打包与更新机制见 [Mac DMG 说明](docs/mac-dmg.md)。

本地 Xcode 构建与测试（Debug 默认开启 `LOCAL_SIGNING`，关闭 CloudKit，无需付费 Apple 开发者账号即可编译运行 UI 与全部单测）：

```bash
# 构建 iOS Simulator 版
xcodebuild -project OurDays.xcodeproj -scheme OurDays \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# 运行单元测试（iOS Simulator）
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# 或直接以 Mac Catalyst 运行 587 个单元测试（无需启动模拟器，与 PR CI 一致）
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' test
```

想装到自己的 iPhone 上，见 [用自己的 Apple 账号跑到真机](docs/run-on-device.md)。CloudKit Schema 部署、双模拟器配对冒烟脚本与 CI 说明见 [开发与测试运维指南](docs/development.md)。

## 文档索引

- [系统架构与代码结构](docs/architecture.md)（[English](docs/architecture.en.md)）——双区 CloudKit 模型、8+1 种记录类型、同步管线、推送机制与完整目录树
- [数据安全与隐私 FAQ](docs/data-safety.md)（[English](docs/data-safety.en.md)）——四问详解、30 天墓碑清理、历史申请与中国大陆 iCloud 配对机制
- [开发与测试运维指南](docs/development.md)（[English](docs/development.en.md)）——构建配置、Policy 约定、Schema 部署、双模拟器冒烟测试与 CI
- [Mac 版 DMG 打包与分发](docs/mac-dmg.md)（[English](docs/mac-dmg.en.md)）——Developer ID 签名、公证、发布与自动更新检查
- [隐私政策](docs/privacy-policy.md)（[English](docs/privacy-policy.en.md)）与 [使用支持](docs/support.md)（[English](docs/support.en.md)）
- [同步逐步交互讲解](docs/sync-explainer/index.html)（仅中文，下载后离线浏览器打开，覆盖至 v2.0 核心同步流程）
- [设计决策记录（plantree）](docs/plantree/) 与 [代码架构约定（AGENTS.md）](AGENTS.md)

## 开源协议与致谢

本项目采用 [MIT 协议](LICENSE) 开源，可自由使用、修改与分发，仅需保留版权与许可声明。

致谢 [SeemSeam/plan-tree](https://github.com/SeemSeam/plan-tree)——本项目开发过程中使用的规划工作流 skill（本地工具，不随仓库分发），感谢其作者。
