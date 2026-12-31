# 用自己的 Apple 账号跑到真机

**简体中文** | [English](run-on-device.en.md)

工程里的签名属于维护者的团队，别人的 Xcode 用不了。做法是换成你自己的 Team 和 Bundle ID，装出来的是一个独立的 OurDays：能和 App Store 版并存，不共用 App 数据和 iCloud 容器。但它读写的是手机上**真实的系统日历**，测试时请新建一个日历来用。

## 先选一条路

| 你要验证什么 | 需要什么 | 看哪里 |
| --- | --- | --- |
| 已合并的改动在真机上的表现（含配对） | 只要 iPhone，测配对需要两部 | [TestFlight 测试版](#testflight-测试版不用编译) |
| Policy 逻辑、文案、大部分界面 | 只要 Xcode，不用真机 | [开发指南](development.md#运行单元测试与-ui-测试) |
| 真机上的界面、手势、系统日历读写 | 免费 Apple 账号 | [方式 A](#方式-a免费账号不含配对) |
| 配对、同步、评论、推送 | 付费 Apple Developer Program | [方式 B](#方式-b付费账号含配对与同步) |

改动涉及配对或同步、但你没有付费账号时，跑完单元测试即可提 PR，并在 PR 里写明「未做真机配对验证」。

## TestFlight 测试版（不用编译）

在 iPhone 上先装 TestFlight，再打开[公开链接](https://testflight.apple.com/join/HurDYCT9)。不需要开发者账号，名额有限，满了会无法加入。

- 里面只有已合并并发到测试版的改动，不含你还没合并的代码；要跑自己的改动，用下面的方式 A 或 B。
- 它会**替换 App Store 版**，读写你和对方**真实的 iCloud 数据**。请直接覆盖安装，不要先删除 App；想换回正式版，在 App Store 重新安装即可。
- 有问题在 TestFlight 里截图反馈，或提 issue。公开的截图请先遮住真实日程。

## 自己编译前的准备

方式 A 和 B 都要先准备手机：连上 Mac，在「设置 → 隐私与安全性 → 开发者模式」中打开开关并重启。这个选项在手机与 Mac 配对过之后才会出现（[苹果说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)）。

## 方式 A：免费账号（不含配对）

免费账号（Personal Team）不支持 iCloud 和推送。Debug 配置本来就关掉了 CloudKit（`LOCAL_SIGNING`），用的 entitlements 也是空的，所以**不需要删任何能力**：

1. Xcode → Settings → Accounts，登录你的 Apple 账号。
2. 打开 `OurDays.xcodeproj`，在 **PROJECT → OurDays → Build Settings → All** 中展开 `OURDAYS_BUNDLE_ID`，只改 **Debug** 一行，例如填 `com.yourname.OurDays`。主应用使用这个值，`OurDaysAgendaWidget` 自动使用 `com.yourname.OurDays.agenda`。
3. 在 **OurDays** 和 **OurDaysAgendaWidget** 两个 target 的 **Signing & Capabilities → Debug** 中选择同一个 Personal Team。不要修改 Release，也不要单独覆盖任一 target 的 Bundle Identifier。
4. 选中你的 iPhone，运行。若手机提示开发者不受信任，到「设置 → 通用 → VPN 与设备管理」中信任自己。

「我们」页会显示「当前本地构建不可用配对功能」，这是正常的。免费账号的描述文件 7 天后过期，到时重新运行一次即可（[苹果的限制说明](https://developer.apple.com/support/compare-memberships/)）。

组件库中的「示例」（英文为 Demo）只用虚构日程。`LOCAL_SIGNING` 下主屏组件不会读取共享日程。要验证主屏数据，请用方式 B 配置 App Group。

## 方式 B：付费账号（含配对与同步）

用命令行覆盖签名设置，不改动任何受 git 管理的文件。下文用 `com.yourname.OurDays` 举例。

**1. 在[开发者后台](https://developer.apple.com/account/resources/identifiers/list)登记（只做一次）**

- 新建 iCloud Container：`iCloud.com.yourname.OurDays`。
- 新建 App ID：`com.yourname.OurDays`，勾选 **iCloud**（含 CloudKit，并关联上面的容器）、**Push Notifications**、**iCloud Extended Share Access**。
- 在同一团队下为扩展另建 App ID `com.yourname.OurDays.agenda`。扩展无需 iCloud 和推送。
- 如需在主屏显示日程，请注册独立的 [App Group](https://developer.apple.com/documentation/xcode/configuring-app-groups)，例如 `group.com.yourname.OurDays`，将两个 App ID 都加入该组，确保两份描述文件都包含该组。

**2. 准备自己的 entitlements**（`build/` 已被 git 忽略）

```bash
mkdir -p build
sed 's/iCloud\.com\.leeberty\.CoupleCalendar/iCloud.com.yourname.OurDays/' \
  OurDays/App/OurDays.entitlements > build/my.entitlements
```

App 用的是 `CKContainer.default()`，会跟着 entitlements 走。`CloudKitCoupleSpaceService.containerIdentifier` 只用于诊断信息，不用改。`icloud-extended-share-access` 也不要删，缺了它，在 iOS 26 上创建「请求加入」的共享会崩溃。

如已登记 App Group，请在上面生成的本地文件中加入该组，并为扩展单独生成只含该组的授权文件。把示例组名换成实际注册的标识。

```bash
group=group.com.yourname.OurDays
plutil -create xml1 build/widget.entitlements
for file in build/my.entitlements build/widget.entitlements; do
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' \
    -c "Add :com.apple.security.application-groups:0 string $group" "$file"
done
```

**3. 把 Schema 导入你的容器**（只做一次，之后 Schema 有变化再导）

```bash
xcrun cktool save-token --type management --method keychain
TEAM_ID=你的TeamID CONTAINER_ID=iCloud.com.yourname.OurDays \
  Scripts/import-cloudkit-schema.sh development
```

不要跳过：CloudKit 在 Development 环境会自动创建字段，但不会自动建查询索引。

**4. 构建并安装**

没有配置 App Group 时，省略下面的 `OURDAYS_WIDGET_ENTITLEMENTS` 和 `OURDAYS_WIDGET_GROUP` 两行。应用仍可配对，主屏组件只显示等待状态。不要全局覆盖 `PRODUCT_BUNDLE_IDENTIFIER` 或 `CODE_SIGN_ENTITLEMENTS`，否则会把主应用的标识或授权也用于扩展。

```bash
xcodebuild -project OurDays.xcodeproj -scheme OurDays -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/device \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=你的TeamID \
  OURDAYS_BUNDLE_ID=com.yourname.OurDays \
  OURDAYS_APP_ENTITLEMENTS=build/my.entitlements \
  OURDAYS_WIDGET_ENTITLEMENTS=build/widget.entitlements \
  OURDAYS_WIDGET_GROUP="$group" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
  build

xcrun devicectl list devices
xcrun devicectl device install app --device <设备标识> \
  build/device/Build/Products/Debug-iphoneos/OurDays.app
```

最后那个 `SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG` 去掉了 `LOCAL_SIGNING`，CloudKit 才会打开。

安装成功只说明系统接受了构建。验证共享时，在本机检查 `OurDays.app` 和其中的 `PlugIns/OurDaysAgendaWidget.appex`。用 `plutil -p` 查看两份 `Info.plist`，确认标识分别为基础值和追加 `.agenda` 后的值，版本号、构建号、`OurDaysWidgetGroup` 一致。用 [`codesign --display --entitlements -`](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) 分别核对两个签名中的团队标识和 `com.apple.security.application-groups`，后者必须包含登记的同一组。只设置构建变量无法授予访问权限。配对后用测试日程核对主屏显示和撤回。

**5. 配对**

- 需要两台设备，各登录一个**不同的** Apple 账号，两边装**同一个**构建。它和 App Store 版、TestFlight 版的容器不同，不能互相配对。
- 两台设备都要登记在你的团队里。本项目的 Development 测试用的是团队成员的 iCloud 账号；如果第二个账号读写 CloudKit 被拒，先把它加进团队再试。
- 推送要用真机验证，本项目的模拟器收不到 CloudKit 推送。

## 提交前

签名改动只留在本地。方式 A 会改到 `project.pbxproj`，提交时用 `git add -p` 跳过个人团队和标识改动。方式 B 的授权文件只留在 `build/` 中。
