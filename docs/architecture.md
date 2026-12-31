# 系统架构与代码结构

**简体中文** | [English](architecture.en.md)

本文档介绍 OurDays 的双区 CloudKit 同步架构、全部记录类型、同步管线、免服务器推送机制，以及当前代码库的完整目录与测试/CI 结构。数据安全与隐私行为细节见 [数据安全 FAQ](data-safety.md)，运维与开发流程见 [开发与测试运维指南](development.md)。

## 双区 CloudKit 同步架构

两人各自在自己的 iCloud 私有数据库（`privateCloudDatabase`）中拥有一个 `CoupleSpace` zone。所有共享记录都以根记录 `couple-space-root` 为 `parent`，由一条 `CKShare` 整体共享给对方；对方通过共享数据库（`sharedCloudDatabase`）读取。**zone 的 `ownerName`（即 CloudKit `userRecordID`）是数据归属的唯一权威身份**，没有自建账号体系，也没有 `pairingID`。

![OurDays 数据同步架构：两个私有 zone，各自一条 CKShare，互相只读](diagrams/sync-architecture.png)

- **EventKit 是唯一的日程入口**：Google（CalDAV）、Outlook（Exchange）、iCloud 与本机日历均由系统同步进同一个日历库。OurDays 不对接任何日历服务，也不上传账号密码，只通过 EventKit 读取所选日历，生成自己 zone 中的 `EventMirror`。系统「日历」里能看到的日历都可以共享。
- **写入路径规则**：自己的日程镜像与个人资料写进自己的私有 `CoupleSpace` zone；针对对方数据的互动（评论对方的日程、回应对方发来的邀请/历史申请、写入提醒信箱 `PartnerNudge`）写进对方的共享 zone。
- **镜像是派生数据**：自己的 `EventMirror` 每次同步都从 EventKit 重新计算，SwiftData 仅作为本地缓存（`cloudKitDatabase: .none`）。
- **`mirrorKey` 锚定单条记录与评论线程**：格式为 `calendarID:eventID:occurrenceDate`，同时用作 SwiftData 主键、CloudKit `recordName` 与评论的 `eventMirrorID`。改期或整体移动重复系列时，`EventMirrorKeyPolicy` 通过本机 shadow 名簿保留原 `mirrorKey`，确保记录与评论不丢失；两端生成规则一致，因此自己的日程未同步前也能先发起评论。
- **`stableKey` 实现同一用户多设备去重**：同一 Apple ID 的 iPhone 与 Mac 各自读取 EventKit 时，`calendarIdentifier` 与 `eventIdentifier` 不同。`EventStableKeyPolicy` 基于系统跨设备一致的 `EKCalendarItem.calendarItemExternalIdentifier`（重复/分离实例拼接发生日期，全天日程按自然日）生成 `s1:<sha256前16字节>` 写入 `EventMirror.stableKey`，让 Mac 与 iPhone 认出同一条云端记录并原地复用，避免重复上传。

## 记录类型（8 个自定义类型 + `cloudkit.share`）

CloudKit Schema 定义在 [`CloudKit/ShareCalSchema.ckdb`](../CloudKit/ShareCalSchema.ckdb)，共包含 **8 个自定义记录类型** 与 **1 个系统共享类型 `cloudkit.share`**。

### 共享区 `CoupleSpace`（7 个自定义类型 + `cloudkit.share`）

以下记录全部挂在 `couple-space-root` 下，由一条 `CKShare` 覆盖整个 zone：

| 记录类型 | 作用 | 写入方与落点 |
| --- | --- | --- |
| `CoupleSpace` | 根记录 `couple-space-root`，存 `ownerMemberID`、`schemaVersion`、`createdAt`，`CKShare` 挂在其上 | 自己写自己的私有 zone |
| `EventMirror` | 系统日历镜像，`recordName = mirrorKey`，含全局可见性、`deletedAt` 墓碑与跨设备去重键 `stableKey` | 自己各设备写自己的私有 zone；对方只读 |
| `MemberProfile` | 昵称与头像（图片 `BYTES` / 文字 / 底色），按最新修改时间收敛；打开「跟随系统时区」或手动固定后，另存想让对方看到的时区与确认时间（`timeZoneIdentifier`、`timeZoneReportedAt`，默认不写），时区变化时写入，不变时最多每 24 小时确认一次；关闭后保留时区，把确认时间写成 1970-01-01 表示已关闭，之后不再写；只写给当时的配对对象，换人后不会自动发给新的人，已写入的时区会被清掉 | 自己写自己的私有 zone |
| `EventInvitation` | 日程邀请与状态（待处理 / 已接受 / 已拒绝 / 已取消）；**配对前历史日历申请**也复用此类型传输，以 `history-access-request:` `recordName` 前缀区分 | 发起方写自己的私有 zone；回应方把状态写回发起方的共享 zone |
| `EventComment` | 日程评论，`eventMirrorID` 指向 `mirrorKey`（共同日程指向邀请 ID），支持编辑、删除与已读状态 | 评自己的日程写自己的 zone；评对方的日程写对方的共享 zone |
| `PartnerNudge` | 临时提醒信箱记录（`nudge:<kind>:<邀请记录名>`，提醒同步时区用 `nudge:time-zone-sync:<UTC 日期>`；仅存 `kind` 与 `text`），用于触发对方私有库的即时可见推送；接收方在启动时自动清理超过 7 天的记录，解除配对时一并清光 | 发送方在保存邀请或回应后，或点「提醒同步」时，写入**对方的共享 zone** |
| `CalendarAccessRequest` | Schema 已声明并用作本地 SwiftData 模型；云端实际由带前缀的 `EventInvitation` 记录传输（避免额外部署独立同步链路） | 同 `EventInvitation` |
| `cloudkit.share` | CloudKit 系统共享记录，挂载于 `couple-space-root`；常规账户用链接共享，中国大陆地区账户自动切换仅受邀者共享（iOS 26 / macOS 26 开启 `allowsAccessRequests`） | 自己创建与删除 |

### 仅自己设备可见的私有区 `OwnDevices`（1 个自定义类型）

- **`OwnSettings`**：放在不共享的独立私有 zone `OwnDevices` 中，存放 JSON `payload`（`OwnRelayedSettings`）与 `updatedAt`。用于在同一 Apple ID 的 iPhone、Mac 等自有设备间按字段最新时间戳接力：对方备注名与头像覆盖、所选日历（按 `EKSource.title` + 日历标题匹配）、全局默认可见性、App 语言、动态 Tab 最后查看时间、配对日与确认时间戳、解除配对时间戳、Mac 自主上传标记以及给对方看的时区是跟随、固定还是不同步，以及是给谁设置的。对方完全无法读取。

### 仅本地 SwiftData（不上云）

- **`LocalEventShadow`**：仅存于本机 SwiftData，记录每条本地日程上次成功上传时的内容指纹、发生时刻与 `lastUploadedAt`，用于判定增量上传、检测本地删除，并在改期/移动系列时保持 `mirrorKey` 不变。

## 同步管线

整个 App 只有一条串行同步管线 `SyncCoordinator.foregroundSync`，前台与后台触发跑同一段代码，全程在 `@MainActor` 上执行。顺序原则是：**本机能算的先算完，先裁决配对再碰云**；存在第三方配对冲突时，不上传也不导入任何数据。

![OurDays 一次同步做了什么：先在本机算清楚，裁决配对，再碰云](diagrams/sync-pipeline.png)

关键细节：

- **第 03 步（本机删除与墓碑清理）**：结合 `LocalEventShadow` 检测从系统日历消失的日程，生成带 `deletedAt` 的墓碑（移出共享时间窗的直接硬删除）。墓碑在云端保留 30 天后由 `EventTombstonePurgePolicy` 彻底硬删除，并连带清理私有区中挂在该日程上的孤儿评论。
- **第 05 步（只写有变化的记录）**：只上传 shadow 判定发生变更的 `EventMirror`；根记录与 `MemberProfile` 仅在字段真实变化时保存，避免无意义写入触发对方静默推送、耗尽系统推送预算。
- **第 06 步（`ZoneChangeFeed` 按 zone 增量拉取）**：每个 zone 只发一次 `CKFetchRecordZoneChangesOperation`，携带上次保存的 change token 仅取变更与删除。本机在 Caches 中维护每个 zone 的完整快照，合入增量后再把完整集合交给各路导入（因此「对方已删除某条」依然与全量对比；记录只在服务端报告删除时离开快照）。token 失效、快照满 7 天、读取字段签名变更或切换账号时会触发一次全量重拉。导入时 `ownerMemberID` 一律覆盖为 zone 的 `ownerName`。
- **第 07 步（乐观决策重传与通知）**：界面上的「接受 / 拒绝 / 批准」采用乐观写入与一次性上传，失败的决定在此步重传；随后由 `LocalNotificationPolicy` 仅为四类事件（对方评论我的日程、收到邀请、邀请被回应、历史申请及回复）补发本地通知。

> **离线交互式逐步讲解**：[`sync-explainer/index.html`](sync-explainer/index.html)（仅中文，下载后用浏览器离线打开）以三栏视图逐步展示上传、修改、删除、评论、对方读取、增量同步与 Mac 接力时的 CloudKit 字段变化（覆盖至 v2.0 核心同步流程）。

## 同步触发与免服务器即时推送

- **前台操作**：打开 App、切换 Tab 或编辑完成后调用 `SyncCoordinator.syncIfIdle`；自动同步距上次间隔至少 60 秒，手动下拉或点击「同步」不受限。
- **静默推送（后台补同步）**：私有库与共享库各建一条 `CKDatabaseSubscription` 发送 `content-available` 静默推送，唤醒 `ShareCalBackgroundSyncRunner.runSync` 立即跑完整管线，不受 60 秒节流。
- **后台刷新兜底**：当系统丢弃静默推送时，`BGAppRefreshTask`（`com.leeberty.CoupleCalendar.refresh`）兜底补同步，每次运行先排下一次，最短间隔受系统限制约 15 分钟。
- **免服务器即时可见推送**：
  - **对方评论我的日程**：评论写入我的私有 zone，因此私有库上的一条 `CKQuerySubscription` 监听 `EventComment` 新建事件，由 iCloud 直接发送带评论正文的可见推送，几秒内到达；本设备确认推送到达后不再重复发本地通知。
  - **收到邀请或邀请被回应**：邀请存于发起方 zone，受邀方私有库无法直接订阅；因此保存邀请/回应后，同步往**对方共享 zone** 投递一条轻量 `PartnerNudge`（`kind` 为 `invitation`、`invitation-accepted` 或 `invitation-declined`），触发对方私有库按类型建立的 `CKQuerySubscription` 即时可见推送。对方为旧版本或 schema 尚无此类型时静默忽略，回退到静默推送 + 本地通知。

## 技术栈与代码结构

### 技术栈概览

- **UI 与平台**：SwiftUI（`@Observable`），零第三方依赖，支持 **iOS 18.0+**（iPhone，含折叠屏与宽屏适配）与 **macOS 15.0+**（Mac Catalyst，提供 Mac App Store 与 Apple 公证 DMG 两种渠道）。
- **本地存储**：SwiftData（纯本地缓存，`cloudKitDatabase: .none`）+ `UserDefaults`（`SettingsStore`）。
- **云同步与日历**：原生 CloudKit API（`CKModifyRecordsOperation`、`CKFetchRecordZoneChangesOperation`、`CKShare`、数据库与查询订阅，**不使用 `CKSyncEngine` 或 SwiftData CloudKit 自动同步**）+ EventKit。
- **测试规模**：**624 个 XCTest 单元测试**（直接编译非 UI 源码，无需 mock CloudKit）+ **10 个 XCUITest**（3 个 CI 可运行基础 UI 测试 + 6 个双模拟器冒烟 UI 测试 + 1 个仅由脚本驱动的模拟器 iCloud 重登录测试）。

### 目录结构

`OurDays/` 按职责严格分层，依赖方向单向向下：**App → Views → Services → Policies → Models**，Policies 永不反向依赖 Services 或持久化层：

```text
OurDays/
├── OurDays/
│   ├── App/                               入口、进程级对象与 6 套 entitlements
│   │   ├── OurDaysApp.swift               @main、AppDelegate（BGTask、静默推送、通知授权）
│   │   ├── ShareCalSceneDelegate.swift    场景代理、CKShare 接受与更换配对拦截
│   │   ├── AppServices.swift              服务容器与 CloudKit 开关
│   │   ├── Info.plist                     应用配置与 BGTask 声明
│   │   ├── OurDays.entitlements           iOS Development（CloudKit Dev + InProcessShareAccessRequests）
│   │   ├── OurDaysLocal.entitlements      iOS 本地无账号 Debug（LOCAL_SIGNING）
│   │   ├── OurDaysProduction.entitlements iOS Production（App Store / Release）
│   │   ├── OurDaysMac.entitlements        Mac Catalyst Development（含沙盒与日历权限）
│   │   ├── OurDaysMacLocal.entitlements   Mac Catalyst 本地无账号 Debug
│   │   └── OurDaysMacProduction.entitlements Mac Catalyst Production（MAS / Developer ID DMG）
│   ├── Models/
│   │   └── Models.swift                   SwiftData 模型、枚举、ModelContainer 与本地清理服务
│   ├── Policies/                          无状态纯决策层（enum XxxPolicy + static 函数，零 I/O）
│   │   ├── PairingPolicies.swift          两人配对裁决、更换配对拦截、重装恢复与前任过滤
│   │   ├── SyncPolicies.swift             前台节流、增量上传、重装墓碑对账、30 天清理与后台刷新
│   │   ├── CloudKitPolicies.swift         写入去向、共享层级、地区回退、加入请求、PartnerNudge 与解绑清理
│   │   ├── OwnSettingsRelayPolicies.swift OwnDevices 跨设备设置合并、日历匹配、配对日与第二设备续用策略
│   │   ├── OwnZoneReportPolicy.swift      何时上报自己的时区、多台设备谁来写、保存后如何结算
│   │   ├── DirectDistributionPolicies.swift Mac DMG 更新源校验、版本比较与弹窗频控策略
│   │   ├── InvitationAndAccessRequestPolicies.swift 邀请时效/撤销/重传、历史申请、配对日与共享窗口
│   │   ├── CommentPolicies.swift          评论线程锚点、详情页评论资格与红点逻辑
│   │   ├── ActivityAndNotificationPolicies.swift 动态流聚合与四类本地通知策略
│   │   ├── CalendarSourcePolicies.swift   EventKit 权限、mirrorKey 稳定保留与 stableKey 生成
│   │   ├── CalendarDisplayPolicies.swift  时间格式化缓存与自有日程即时展示策略
│   │   ├── CalendarNavigationPolicies.swift 日/周日期导航策略
│   │   ├── DayTimelinePolicies.swift      双列时间轴碰撞与横跨布局计算
│   │   ├── AgendaPolicies.swift           共同日程、周议程与焦点跳转策略
│   │   └── MemberIdentityPolicies.swift   成员 ID 归一化、昵称优先级与头像策略
│   ├── Services/                          执行层（I/O、持久化与同步管线）
│   │   ├── SyncCoordinator.swift          唯一同步管线 foregroundSync、后台同步入口与通知调度
│   │   ├── CloudKitCoupleSpaceService.swift 全部 CloudKit I/O（zone/share/订阅/请求加入/清理）
│   │   ├── ZoneChangeFeed.swift           按 zone 增量拉取与本地全量快照维护
│   │   ├── CloudKitRecordMappers.swift    CKRecord ↔ 模型纯映射（只写变化字段）与查询字段清单
│   │   ├── CalendarAccessService.swift    EventKit 读写封装
│   │   ├── EventServices.swift            EventMirror / Invitation / Comment 变更执行器
│   │   ├── SettingsStore.swift            UserDefaults 设置与配对状态存储（@Observable）
│   │   └── DirectDistributionUpdater.swift Mac DMG 版检查更新服务（App Store 版编译禁用）
│   ├── Views/                             SwiftUI 界面（仅编入 App target）
│   │   ├── RootView.swift                 四 Tab 容器、弹窗路由、冲突与重装恢复流程
│   │   ├── CalendarTabView.swift          日历 Tab（日/周切换、双列容器）
│   │   ├── DayTimeline/                   DayAlignedTimelineView.swift、DayTimelineChrome.swift、DayTimelineLane.swift
│   │   ├── WeekAgendaView.swift           周议程视图
│   │   ├── EventDetail/                   EventDetailView.swift、EventCommentsSection.swift
│   │   ├── ActivityTabView.swift          动态 Tab
│   │   ├── InvitesTabView.swift           邀请 Tab（日程邀请与历史申请）
│   │   ├── CreateInviteView.swift         新建日程 / 一步发起邀请表单
│   │   ├── Settings/                      SettingsTabView.swift、PairingStatusCard.swift、PairingGuideViews.swift、
│   │   │                                  AvatarEditorSheet.swift、HistoryRequestSheet.swift、DataRecoveryView.swift
│   │   ├── OnboardingSheets.swift         首次引导与配对安全说明
│   │   ├── HierarchicalDatePickerSheet.swift 年/月/日层级日期选择器
│   │   ├── DirectDistributionUpdateViews.swift Mac DMG 更新弹窗与设置行
│   │   ├── DesignSystem.swift             OurDaysTheme、色彩身份、组件样式与头像视图
│   │   └── CloudSharingController.swift   UICloudSharingController 封装
│   ├── Diagnostics/                       仅由启动参数驱动的诊断与冒烟探针
│   │   ├── LaunchDiagnosticPolicies.swift 启动参数解析
│   │   ├── LaunchDiagnostics.swift        探针执行器（仅 App target）
│   │   └── CloudKitDiagnostics.swift      账号与共享可读性诊断
│   └── Resources/
│       ├── Assets.xcassets                应用图标与主题色
│       ├── ShareCalStrings.swift          手写中英双语文案与备案/版本信息
│       └── InfoPlist.xcstrings            系统日历权限中英本地化说明
├── OurDaysTests/                          624 个 XCTest 单测（11 个领域文件，无 @testable import）
│   ├── PairingTests.swift                 CloudKitTests.swift / SyncTests.swift
│   ├── CalendarMirrorTests.swift          InvitationAndAccessRequestTests.swift / CommentTests.swift
│   └── DayTimelineAndNavigationTests.swift ActivityAndNotificationTests.swift / SettingsAndStringsTests.swift
├── OurDaysUITests/                        10 个 XCUITest
│   ├── OurDaysUITests.swift               3 个 CI 可运行基础 UI 测试 + 3 个双模拟器配对冒烟 UI 测试
│   └── SimulatorICloudSignInTests.swift   1 个模拟器 iCloud 重登录 UI 测试（由脚本触发，CI 自动跳过）
├── CloudKit/ShareCalSchema.ckdb           CloudKit Schema 源文件
├── Scripts/
│   ├── import-cloudkit-schema.sh          Schema 完整性检查与 Development 环境导入
│   ├── dev-pairing-smoke.sh               双模拟器全自动 CloudKit 配对与同步冒烟脚本
│   ├── same-account-smoke.sh              同一个 Apple ID 的 iPhone 模拟器与 Mac 版同步冒烟脚本
│   ├── same-account-mac-agent.sh          上一脚本在 Mac 测试用户里的一半
│   ├── smoke-common.sh                    各冒烟脚本共用的函数
│   ├── upgrade-smoke.sh                   从上一个版本更新的冒烟脚本
│   ├── zone-change-smoke.sh               手机换时区的冒烟脚本
│   ├── sim-icloud-relogin.sh              基于登录钥匙串的模拟器 iCloud 自动重登录脚本
│   ├── release-mac-dmg.sh                 Mac Catalyst 归档、Developer ID 签名、公证、打 DMG 与生成 latest.json
│   ├── ExportOptions.AppStoreUpload.plist / ExportOptions.TestFlight.plist / ExportOptions.DeveloperID.plist
│   └── dmg/                               DMG 窗口背景图源码与 dmgbuild 配置（background.html、background.png、background@2x.png、dmgbuild-settings.py）
├── .github/workflows/ios-ci.yml           GitHub Actions CI 配置
├── .github/workflows/rerun-unstarted-ci.yml  没等到 Mac 的 CI 自动重跑
└── docs/                                  双语文档、架构图（diagrams/）、交互讲解（sync-explainer/）、官网（site/）、设计决策（plantree/）
```

### CI 工作流（`.github/workflows/ios-ci.yml`）

- **纯文档变更跳过**：仅修改 `**.md`、`docs/**` 或 `LICENSE` 时通过 `paths-ignore` 跳过 macOS runner。
- **Pull Request（面向 `main`）**：在一台 `macos-15` 上先后执行——以 **Mac Catalyst** 运行 `OurDaysTests` 全部 624 个单元测试（免去创建/启动 iOS 模拟器的数分钟耗时），再无签名构建通用架构（`arm64 x86_64`）Release 版 Mac Catalyst App，防止 iOS 专属 API 破坏 Mac 构建。
- **推送到 `main` 与手动触发**：创建并启动 iOS Simulator，运行 `OurDays` scheme 的全部单元测试与 3 个 CI 可运行 UI 测试（失败时自动重试，最多 3 次），随后在同一台机器上构建通用架构 Release 版 Mac Catalyst App。需要登录 iCloud 账号的双模拟器冒烟测试仅在本地运行。
- **没等到 Mac 时自动重跑（`rerun-unstarted-ci.yml`）**：GitHub 会取消 15 分钟内没分到 macOS 机器的任务，这个 Linux 任务随后自动重跑，最多两次。
