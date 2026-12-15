# OurDays 隐私政策

**简体中文** | [English](privacy-policy.en.md)

官网发布地址：https://ourdays.cn/privacy.html（中文）与 https://ourdays.cn/privacy-en.html（English）。

最后更新：2026 年 12 月 15 日（对应 v2.1，适用 iPhone 与 Mac 版）

OurDays 是一款私密的双人日历应用（支持 iPhone 与 Mac）。它帮助两位受邀配对的用户并排查看各自选择的系统日历、互发日程邀请，并对共享日程进行评论。

## 应用使用的数据

OurDays 仅在你授予日历权限后访问你明确勾选的系统日历。根据你在应用内选择的全局可见性设置（完整详情 / 标题+地点 / 仅忙碌 / 隐藏），共享的日历镜像可能包含日程标题、时间、地点、备注、网址、来源日历名称和日历颜色。

OurDays 还会在你自己的 iCloud 中存储以下数据：

- **双方共享空间（`CoupleSpace` zone）**：应用内创建的日程邀请与历史日历申请、日程评论与已读状态、基础成员资料（昵称、头像图片或文字与底色），以及 CloudKit 共享所需的 iCloud 账户标识符（`userRecordID`；应用从不展示你的邮箱或手机号）。
- **免服务器推送提醒信箱（`PartnerNudge`）**：当你向伴侣发送或回应日程邀请时，应用会向伴侣的共享 zone 写入一条极简提醒记录（仅含事件类型与邀请标题），用于由 Apple iCloud 直接发送即时可见推送；该记录会在 **7 天后由接收方自动清除**，并在解除配对时立即删除。
- **同一 Apple ID 个人设置接力（`OwnDevices` zone）**：用于在你自己的 iPhone 与 Mac 之间同步对方备注名、所选日历、全局默认可见性、语言和配对日等个人偏好；该 zone **不参与共享**，你的伴侣无法读取。

## 数据如何存储

OurDays 将数据存储在你的设备本地缓存（SwiftData 与 `UserDefaults`）以及你自己的 Apple iCloud 账户（通过 CloudKit）中，以便所选信息在你与受邀伴侣及你自己的多台设备之间同步。`CoupleSpace` 中的共享数据仅对包含在该 CloudKit 共享中的配对伴侣可见。

OurDays **不运营任何独立的服务器，也不出售、出租或向任何第三方提供个人数据**。

## 跟踪与广告

OurDays 不包含广告 SDK、第三方分析 SDK，也不进行跨应用跟踪。

## 数据共享

共享的日历镜像、日程邀请、评论与提醒信箱记录仅与你通过 iCloud 共享配对的那一位伴侣共享。作为设备系统与云服务的一部分，数据可能由 Apple 按其 iCloud、App Store 及操作系统服务条款进行处理。

## 删除数据

- **解除配对**：在「我们」页点击「解除配对」会立即删除你的 `CKShare`、清理你私有区中前任的评论、全部邀请/历史申请与全部 `PartnerNudge` 记录，并主动退出对方的共享。
- **彻底删除全部 iCloud 数据**：在「我们 → 更多 → 数据与恢复」中点击「删除我的 iCloud 数据」，将一并删除你的 `CKShare`、清空 `CoupleSpace` 与 `OwnDevices` 两个私有 zone、退出所有已接受的对方共享 zone，并清除本地缓存与设置。
- **卸载应用**：你可以随时从设备删除 OurDays。你在本地系统「日历」中创建的日程始终保存在 Apple 日历中，完全由你掌控。

更多关于升级、重装、多设备与墓碑清理的技术说明，见 [数据安全与隐私 FAQ](data-safety.md)。

## 联系方式

如需支持或隐私咨询，请访问 [OurDays 使用支持](support.md)（或官网 https://ourdays.cn/support.html）。
