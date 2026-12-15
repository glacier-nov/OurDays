# OurDays 使用支持

**简体中文** | [English](support.en.md)

最后更新：2026 年 12 月 15 日（v2.1）

OurDays 是一款严格两人配对的情侣共享日历应用，支持 **iPhone（iOS 18.0+）** 与 **Mac（macOS 15.0+）**。双方挑选要共享的系统日历，通过各自的 Apple iCloud 私有共享（`CKShare`）并排查看日程、互发日程邀请并对共享日程留言。

## 获取帮助

遇到问题或有功能建议，可以通过以下方式联系我们：

- **GitHub Issues**（推荐）：在 [github.com/siliconhiker/OurDays/issues](https://github.com/siliconhiker/OurDays/issues) 提交 Issue。
- **支持邮箱**：通过 App Store 页面中标注的支持邮箱联系我们（官网支持页：https://ourdays.cn/support.html）。

反馈问题时，建议一并提供：

- 你正在尝试的操作，以及实际发生的现象。
- 设备型号与系统版本（iOS / macOS 版本号），以及当前使用的版本（App Store 版还是 Mac 公证 DMG 版）。
- 系统「日历」权限与「设置 → Apple 账户 → iCloud → OurDays」开关是否均已打开。
- 若在发起配对时报错，可点击错误提示里的「复制诊断信息」附在反馈中（不含个人日历内容）。
- 有助于定位问题的截图。

## 运行要求

- **系统版本**：iPhone 需要 **iOS 18.0 或更高版本**；Mac 需要 **macOS 15.0 或更高版本**（支持从 Mac App Store 或 [Apple 公证 DMG](mac-dmg.md) 安装；两者共享同一份 iCloud 数据，同一台 Mac 只需保留一份）。
- **iCloud 账户**：设备上已登录 Apple 账户，且已启用 iCloud 云盘及 OurDays 的 iCloud 开关。
- **日历权限**：授予系统日历完整访问权限，用于读取你勾选的日历并在接受邀请时写入日程。

## 常见问题与排查

- **中国大陆地区 iCloud 账号无法创建链接分享**：无需手动切换，App 会自动使用仅受邀者分享。在 iOS 26 / macOS 26 上发链接后由伴侣发起加入请求、你在配对卡片点「同意」即可；iOS 18–25 / macOS 15 会自动调起系统共享面板，通过伴侣 Apple 账户绑定的手机号或邮箱添加。详见 [数据安全 FAQ：中国大陆地区 iCloud 配对机制](data-safety.md#中国大陆地区-icloud-配对机制)。
- **微信里点不开 iCloud 邀请链接**：复制整条邀请链接，回到 OurDays 的「我们」页粘贴进「收到邀请链接」即可完成接收或发起加入请求。
- **换手机、重装或新装 Mac 版**：只要使用同一 Apple ID，重装或添加第二台设备会自动续用现有 iCloud 数据与个人设置，无需重新配对；如需彻底清空全部云端数据，前往「我们 → 更多 → 数据与恢复 → 删除我的 iCloud 数据」。详见 [数据安全 FAQ](data-safety.md)。
- **Mac DMG 版更新与打开提示**：DMG 版内置更新检查（「我们 → 更多 → 检查更新」），下载新 DMG 后拖入「应用程序」覆盖即可；打包与公证说明见 [Mac 版 DMG 指南](mac-dmg.md)。

## 隐私政策

关于日历镜像、iCloud 共享与数据删除的完整说明，请阅读 [OurDays 隐私政策](privacy-policy.md)。
