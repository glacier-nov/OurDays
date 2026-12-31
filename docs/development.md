# 开发与测试运维指南

**简体中文** | [English](development.en.md)

本文档涵盖本地构建配置、Policy 枚举架构约定、单元测试与 UI 测试运行方式、CI 行为、CloudKit Schema 部署以及双模拟器配对冒烟测试。完整系统架构与目录树见 [系统架构](architecture.md)，Mac 公证 DMG 打包流程见 [Mac DMG 指南](mac-dmg.md)。

## 构建配置与 Entitlements

- **Debug（`LOCAL_SIGNING`）**：默认定义 `LOCAL_SIGNING` 编译条件，整体关闭 CloudKit（`AppServices.isCloudKitEnabled == false`），并使用本地 entitlements（`OurDaysLocal.entitlements` / `OurDaysMacLocal.entitlements`）。无需付费 Apple 开发者账号即可在本地构建运行 UI 并执行全部单元测试；装到真机见 [用自己的 Apple 账号跑到真机](run-on-device.md)。
- **CloudKit Development**：由 `Scripts/dev-pairing-smoke.sh` 在构建时通过覆盖 entitlements 启用，连接容器 `iCloud.com.leeberty.CoupleCalendar` 的 Development 环境（`OurDays.entitlements` / `OurDaysMac.entitlements`）。
- **Release（Production）**：连接 Production CloudKit 环境（`OurDaysProduction.entitlements` / `OurDaysMacProduction.entitlements`）。Mac 公证 DMG 归档会额外启用 `DIRECT_DISTRIBUTION`（见 [Mac DMG 指南](mac-dmg.md)）。
- **全部 6 套 entitlements 文件** 均位于 `OurDays/App/` 下。其中 4 个启用 CloudKit 的文件包含 `com.apple.developer.icloud-extended-share-access = [InProcessShareAccessRequests]`（用于 iOS 26 / macOS 26 仅受邀者分享的「请求加入」能力）；3 个 Mac 文件额外声明了应用沙盒、网络客户端与日历访问权限。

## 架构与 Policy 枚举约定

`OurDays/` 严格按单向依赖分层：**App → Views → Services → Policies → Models**。

- 所有决策逻辑收敛在无状态的 `enum XxxPolicy` 纯 `static` 函数中（零 I/O，不碰 SwiftData / CloudKit）；Views 与 Services 先向 Policy 询问决策，再动手执行副作用。
- 单元测试 target（`OurDaysTests`）直接编译非 UI 源文件，不使用 `@testable import`。新增非 UI 的 `.swift` 文件时，必须同时加入 `OurDays.xcodeproj/project.pbxproj` 中的 `OurDays` 与 `OurDaysTests` 两个 target；SwiftUI 视图文件仅加入 `OurDays`。
- 身份模型不变量与共享 helper 见 [`AGENTS.md`](../AGENTS.md)；修改配对、同步、邀请、评论、通知规则或日历的显示方式前，请先查阅 [`docs/plantree/`](plantree/) 中对应主题的设计决策记录。

## 运行单元测试与 UI 测试

```bash
# 构建 iOS Simulator 版（Debug / LOCAL_SIGNING）
xcodebuild -project OurDays.xcodeproj -scheme OurDays \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# 在 iOS Simulator 上运行全部 624 个单元测试
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test

# 直接以 Mac Catalyst 运行全部 624 个单元测试（无需启动模拟器，与 PR CI 一致）
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' test

# 只运行单个测试类或测试方法
xcodebuild -project OurDays.xcodeproj -scheme OurDaysTests \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:OurDaysTests/TwoPersonPairingPolicyTests test
```

- **单元测试（`OurDaysTests/`，11 个文件，共 624 个用例）**：直接验证 Policies、mapper、模型与文案，无需 mock CloudKit。由于 PR CI 在 Mac Catalyst 上运行 `OurDaysTests`，所有非 UI 源码与测试源码必须能在 Catalyst 下顺利编译。
- **UI 测试（`OurDaysUITests/`，共 10 个用例）**：
  - `OurDaysUITests.swift`（9 个用例）：3 个独立用例（`testLaunches`、`testSwipingContentAreaChangesSelectedDate`、`testFirstLaunchGuidanceNavigatesToCalendarSettings`）在 CI 上运行；另 3 个双模拟器配对用例（`testPairedPartnerCalendarShowsOwnerEvent`、`testPairedPartnerCanOpenJointEventCommentThread`、`testOwnOrdinaryEventShowsPartnerCommentAndReply`）仅在 `Scripts/dev-pairing-smoke.sh` 中运行，还有 3 个（`testAnswersTheNotificationPrompt`、`testDayViewNamesTheOtherCity`、`testJointEventsSayTheTimeOfTheNewZone`）仅在 `Scripts/zone-change-smoke.sh` 中运行，常规环境下自动 `XCTSkip`。
  - `SimulatorICloudSignInTests.swift`（1 个用例）：由 `Scripts/sim-icloud-relogin.sh` 驱动、自动操作模拟器「设置」完成 iCloud 重登录，常规测试与 CI 自动跳过。

## CI 行为（`.github/workflows/ios-ci.yml`）

- **纯文档变更跳过**：仅修改 `**.md`、`docs/**` 或 `LICENSE` 时通过 `paths-ignore` 跳过，不启动 macOS runner。
- **面向 `main` 的 Pull Request**：在一台 `macos-15` 上先后执行——以 Mac Catalyst 运行 `OurDaysTests` 全部 624 个单元测试，再无签名构建通用架构（`arm64 x86_64`）Release 版 Mac Catalyst App。
- **推送到 `main` 与手动 `workflow_dispatch`**：创建并启动一台 iOS Simulator，运行 `OurDays` scheme 的全部 624 个单元测试与 3 个 CI 可运行 UI 测试（启用 `-retry-tests-on-failure -test-iterations 3`），随后在同一台机器上构建通用架构 Release 版 Mac Catalyst App。双模拟器 CloudKit 冒烟测试需要已登录 iCloud 的账号，仅在本地运行。
- **没等到 Mac 时自动重跑（`.github/workflows/rerun-unstarted-ci.yml`）**：GitHub 会取消 15 分钟内没分到 macOS 机器的任务；这个 Linux 任务随后自动重跑，最多两次。测试或构建真的失败、已有更新的提交、手动取消时都不重跑。

## 固定模拟器测试设备

双设备 CloudKit Share 冒烟测试复用以下两台固定模拟器实例：

| 角色 | 模拟器型号 | UDID |
| --- | --- | --- |
| Owner（发起方） | iPhone 17 | `AF9A93BC-6151-4C6D-B5F7-E4F5053351E2` |
| Partner（伴侣方） | iPhone 17 Pro | `244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6` |

另一台 Mac 上的旧配对模拟器为 Owner `5509EBC5-44A3-4C7D-862D-2811FA330AF1`、Partner `E75449FE-AD7B-429B-84A5-12ED862B2349`；在该 Mac 上运行时通过 `OWNER_UDID=... PARTNER_UDID=...` 覆盖环境变量即可。

只要持续复用相同的 UDID，模拟器就会保留 iCloud 登录状态。除非打算重新登录 iCloud，否则不要擦除、删除或重建这两台模拟器。

模拟器的 iCloud 登录状态仍会在一段时间后自行过期（Apple 服务端 token 策略，本地无法续期）。典型症状是 `cloudd` 对每次 CloudKit 调用都输出 `AuthTokenError (2011)`，而 App 始终拿不到共享链接。`Scripts/dev-pairing-smoke.sh` 会在运行前主动检测并快速失败（若本机登录钥匙串已保存账号，则会自动调用 `Scripts/sim-icloud-relogin.sh` 重登录）；手动检查命令如下：

```bash
xcrun simctl spawn <udid> log show --last 15m --style compact \
  --predicate 'process == "cloudd"' | grep -c AuthTokenError
```

若计数非零且之后没有新的 `Finished` 行，说明需要在该模拟器的「设置」中重新登录 iCloud，或先用 `Scripts/sim-icloud-relogin.sh store owner|partner` 将测试账号存入本机登录钥匙串后，运行 `Scripts/sim-icloud-relogin.sh owner` / `partner` 自动重登录。平时保持模拟器开机并偶尔打开 App 可让 `accountsd` 在后台刷新 token；长时间关机或其他设备上的账号变动（改密、双重认证）会加速过期。

常用模拟器命令：

```bash
xcrun simctl boot AF9A93BC-6151-4C6D-B5F7-E4F5053351E2
xcrun simctl boot 244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6
open -a Simulator
```

## CloudKit Schema 部署

Release 构建连接 Production CloudKit 环境。在 Release 模拟器或 TestFlight 版本能够创建共享之前，必须先将容器 `iCloud.com.leeberty.CoupleCalendar` 的 Schema 导入 Development，再从 CloudKit Console 部署到 Production。

先通过 `cktool` 保存管理令牌（或设置环境变量 `CLOUDKIT_MANAGEMENT_TOKEN`），再导入 Development：

```bash
xcrun cktool save-token --type management --method keychain
Scripts/import-cloudkit-schema.sh development
```

管理令牌必须隶属 Apple Developer 团队 `3SF92B92JF`，并具备容器 `iCloud.com.leeberty.CoupleCalendar` 的访问权限。

`cktool import-schema` 不支持直接导入 Production。Development 导入成功后，打开 CloudKit Console 的 Development 环境，执行 `Deploy Schema Changes...`，将相同的记录类型与索引部署到 Production。

导入脚本会先校验本地 Schema 是否覆盖了 App 当前写入的全部记录类型和字段，以及 CloudKit 共享系统类型 `cloudkit.share`，随后再调用 `cktool`。不带参数运行时默认同样针对 Development：

```bash
Scripts/import-cloudkit-schema.sh
```

常见报错排查：

- 若「创建或打开共享」报 `Cannot create new type CoupleSpace in production schema`，说明 App 已连上正确的 Production 容器，但 Schema 尚未部署到 Production，或上次部署后又新增了字段。
- 若报 `Cannot create new type cloudkit.share in production schema`，说明业务记录类型已部署，但缺少 CloudKit 共享系统 Schema。请先在 Development 环境创建一次共享、按需重跑 Development 导入，然后重新向 Production 部署 Schema 变更。

Schema 部署完成后，重新运行 Owner 模拟器流程，再重试 Partner 接受邀请流程。

## Release 环境 CloudKit 共享冒烟验证

在两台固定模拟器上验证 Production 环境共享时，使用 `Release` 配置（加载 `OurDaysProduction.entitlements`）。

Owner 端准备：

```bash
xcodebuild \
  -project OurDays.xcodeproj \
  -scheme OurDays \
  -configuration Release \
  -destination 'platform=iOS Simulator,id=AF9A93BC-6151-4C6D-B5F7-E4F5053351E2' \
  build
```

带 `-ShareCalSeedCalendarEvent` 启动 Owner App，在可写的 `ShareCal` 日历中创建或复用一条真实的 EventKit 日程 `ShareCal E2E Smoke Test`。点击「同步」后，Owner 界面「我」一列应展示该日程。

打开「设置 → 创建或打开共享」。已有共享会升级为允许生成 iCloud 邀请链接，随后可通过系统共享界面把邀请发到 Partner 模拟器打开。

Partner 端验证：

1. 将同一份 Release 构建安装并运行到 `244DFAAC-93A7-4BE7-AEA0-4F0A52ABA7D6`。
2. 在 Partner 模拟器上打开 Owner 的共享链接，确认系统提示。
3. 在 Partner 端点击「同步」。

预期结果：Partner 日志输出 `acceptShare succeeded` 与 `fetchSharedEventMirrors fetched records=1`，且界面「对方」一列展示 `ShareCal E2E Smoke Test`。若 Partner 模拟器原本没有可写日历，App 会在同步前自动创建并选中本地 `ShareCal` 日历。

## 停止共享隐私探针

Release 构建内置了启动诊断参数，用于验证解除共享后 Partner 模拟器确实不再拥有读取权限：

1. 停止共享前，以 `-ShareCalSharedReadProbe` 启动 Partner App，运行时日志会打印 `Shared Zones` 以及 `EventMirror`、`EventComment`、`EventInvitation`、`CalendarAccessRequest` 的共享记录数。
2. 以 `-ShareCalStopICloudSharing` 启动 Owner App，日志必须输出 `ShareCal stop sharing probe succeeded`。若报 iCloud 账号错误，请刷新 Owner 模拟器的 Apple 账户登录状态后重试。
3. 再次以 `-ShareCalSharedReadProbe` 启动 Partner App。

预期结果：`Shared Zones: 0`，全部共享记录数为 `0`，且日志打印 `ShareCal shared read probe proves no access: true`。

## 自动化双模拟器配对冒烟脚本

`Scripts/dev-pairing-smoke.sh` 针对 Development 环境无人值守跑完双模拟器完整配对与同步链路：

```bash
Scripts/dev-pairing-smoke.sh            # 构建并运行
Scripts/dev-pairing-smoke.sh --skip-build
```

前置条件：两台固定模拟器已分别登录隶属于 Apple Developer 团队的 iCloud 测试账号（Development 环境要求）。

脚本执行流程：使用覆盖后的 CloudKit entitlements 构建 Debug 版（因工程默认 Debug 为 `LOCAL_SIGNING`）、重置本地状态、在 Owner 端播种测试日程、通过 `-ShareCalPreparePairingShare` 创建共享、在 Partner 端通过 `-ShareCalAcceptShareURL` 静默接受（无系统弹窗）、反向重复一次，最后断言双端存储的 `partnerShareOwnerID` 精确等于对方的 `currentMemberID`。

实战踩坑记录：

- 断言读取的是 App 捕获的标准输出（`simctl launch --console-pty`），因为模拟器不持久化 info 级 OSLog，`log show` 看不到。在 pty 捕获为空的宿主机上，改用 `CONSOLE_CAPTURE=logstream`（底层使用 `simctl spawn <udid> log stream` 流式捕获）。
- `simctl spawn <udid> defaults write/read` 读写的是设备级偏好域，App 的 `UserDefaults` 会把它当成兜底合并进来。虽然可以用来播种，但遗留的身份键会遮蔽真实状态（曾被残留的 `currentMemberID = me` 坑过），因此脚本直接从 App 容器的 plist 读取校验值。
- 两个测试账号在每次运行中复用，其 iCloud 数据卸载不丢，因此脚本先以 `-ShareCalPurgeSmokeTestData`（仅 DEBUG）启动两端：删除各自私有区中的全部评论与邀请记录，并清理上次失败残留在 `ShareCal` 日历里的临时日程（`Own Comment Event <n>`、`Series Comment Event <n>`）。
- 步骤 9e 在 Owner 上临时建一个 `OurDays Smoke Calendar` 日历（仅 DEBUG，用完即删，`-ShareCalPurgeSmokeTestData` 也会清掉残留的），走一遍「勾选、取消勾选、重新勾选」：断言云端和 Partner 本地的标题、地点、备注都已清空，另一个仍勾选的日历不受影响，重新勾选后同一条记录和两边的评论都回来。最后取消勾选并立刻删掉这个日历，再同步，断言日程同样从 Partner 那里撤回。
- 删除日程或评论时先写入 `deletedAt` 墓碑，对方收到的是变更记录。步骤 11b 会以 `-ShareCalHardDeleteOwnTombstones`（仅 DEBUG）启动 Owner，把墓碑日程从云端真正硬删除，再断言 Partner 的增量拉取能感知这些删除且保留 Owner 其余全部日程。
- 每次启动的控制台日志保存在 `build/dev-smoke/console/*.log` 方便排查。
- 每条 `[smoke +MmSSs]` 日志都带累计耗时。构建完成后跑通全程约 10 分钟，主要花在 ~20 次 App 启动（每次等待 13–20 秒完成一次 Development CloudKit 前台同步）。
- 任意诊断打印 `ShareCalDiag … failed` 会立即中止脚本，不再傻等 15 分钟超时。
- 构建产物位于当前工作区的 `build/dev-smoke`，新建 git worktree 会触发约 9 分钟的全新编译。验证 PR 冒烟时，建议在已有构建缓存的 worktree 中切出对应分支，而非新建空 worktree。

## 同一个 Apple ID 的两台设备

`Scripts/same-account-smoke.sh` 测的是配对冒烟脚本测不到的部分：你自己的 iPhone 和 Mac 之间是否一致。Owner 模拟器和 Mac 版 App 使用同一个测试 Apple ID，Partner 模拟器在旁边核对。脚本先在 Mac 上新建并勾选一个临时日历，让 iPhone 在日历到达之前同步一次、到达之后先拨动另一个开关，断言两台设备上它都是勾选的。然后分别从两台设备取消勾选、重新勾选它（包括取消最后一个勾选的日历，以及在 iPhone 上取消勾选后立刻删掉日历），并断言：另一台的开关跟着变；对方那份内容被清空，重新勾选后恢复成同一条记录；任何日程都不会多出第二条记录。之后在 iPhone 上设置对方看到的时区，再从 Mac 上关闭，并断言两台设备一致，且不会反复改写云端。最后分享两个同名日历，里面放同一条日程，断言对方看到两条而不是四条；在 Mac 上改其中一条的时间、在 iPhone 上删掉另一条之后也一样。

Mac 版 App 要在单独的 macOS 用户里运行，绝不能用你自己的用户，否则它会同步你自己的 iCloud 和日历。这个用户只需准备一次：

1. 在「系统设置 → 用户与群组」添加一个标准用户并登录。
2. 用 Owner 模拟器的 Apple ID 登录 iCloud，并打开 iCloud 日历。模拟器保持登录。

之后每次运行：

1. 如果 Owner 与 Partner 还没配对，先运行 `Scripts/dev-pairing-smoke.sh`。本脚本跑完后仍保持配对。
2. 在你自己的用户里启动 `Scripts/same-account-smoke.sh`。它会把 Mac 版编译到 `build/mac-dev`，然后等待另一个用户。
3. 在测试用户的「终端」里，用完整路径运行本仓库的 `Scripts/same-account-mac-agent.sh`，保持运行。第一次运行时，请允许访问日历。

这个代理脚本按主脚本的要求打开 App。在仓库所有者的用户里，或者登录的不是 Owner 的 Apple ID 时，它会拒绝运行。它还会先等 iCloud 日历同步过来，因为 App 如果在那之前启动，会再建一个 `ShareCal` 日历。想在那边手动使用 App，请用完整路径打开 `build/mac-dev/Build/Products/Debug-maccatalyst/OurDays.app`；「应用程序」里的 OurDays 是正式版，连的是 Production。

测不到的部分：

- 真正的邀请出现在两个日历里：EventKit 不让 App 指定日程的 UID，所以 DEBUG 版从测试日程的备注里读 UID。
- 设置页面：脚本用代码拨动开关。
- iPhone 和 Mac 处在不同时区：两边读到的都是这台电脑的时区。
- 推送：每一步都是启动 App 后同步。
- 同一个 Apple ID 的两台 iPhone、真机 iPhone，以及 Production 环境。

## 从上一个版本更新，以及换时区

两个脚本都用配对冒烟脚本的 Owner 与 Partner 模拟器，连真实的 iCloud Development，发版前各跑一次。

`Scripts/upgrade-smoke.sh` 先编译上一个版本（`FROM_TAG`，默认 `v2.1`），清空两个测试账号里 OurDays 的 iCloud 数据，在旧版上配对，建好日程、重复日程、共同日程、评论和一个未答复的邀请，再依次给 Owner 和 Partner 覆盖安装当前代码。它断言：配对、配对日期、昵称和勾选的日历不变；每条日程仍是原来那条记录，评论都在；只有一方更新时，两边照常往来；旧版取消勾选日历后留在对方那里的日程会撤回；双时区默认打开，但没有人的时区被分享出去。

`Scripts/zone-change-smoke.sh` 在「跟随系统时区」打开后换时区，分 App 开着、在后台、完全关闭三种情况，断言 App 自己发现并只上报一次，对方随之更新；屏幕上的共同日程要改写成新时区的时间（读的是截图，因为辅助功能标签对的时候，画面仍可能是旧的）；固定的时区和已关闭的开关不受影响。它不改 Mac 的时区，而是用 `TZ` 环境变量只移动这一个 App 进程：Foundation 读系统时区时最先看它。因此，从 App 重新读取系统时区起，都是真实流程；iOS 自己切换时区的过程测不到。

两个脚本都测不到推送、真机和 Production 环境。
