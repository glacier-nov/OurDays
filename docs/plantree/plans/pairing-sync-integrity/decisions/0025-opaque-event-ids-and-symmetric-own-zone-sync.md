# Decision 0025 — 新日程切换不透明短代理 ID，全设备借助增量拉取对称同步

- **日期**：2026-12-29　**状态**：Accepted　**PR**：#112
- **范围**：`EventMirrorKeyPolicy`、`EventStableKeyPolicy`、`OwnEventUploadPolicy`、`OwnRecordAdoptionPolicy`、`UnsyncedLocalMigrationPolicy`、`EventTombstonePurgePolicy`、`CloudKitSharedDatabaseImportPolicy`、`EventMirrorStore`、`EventMirrorRecordMapper`、`InvitationRecordMapper`、`CreateInvitePolicy`、`AcceptedInvitationMirrorPolicy`、`EventCommentThreadResolver`、`SyncCoordinator`、`CalendarTabView`、`CreateInviteView`、`InvitesTabView`

## 背景（原本的工作方式）

原本的日程记录名（`EventMirror.id` / `mirrorKey` / `CKRecord.ID.recordName`）直接拼接 `calendarIdentifier:eventIdentifier:occurrenceEpoch`（`eventIdentifier` 为空时拼完整明文 `fingerprint`），Mac 起的新记录额外加 `mac:` 前缀（[0017](0017-every-device-uploads-own-events.md)），跨设备靠 `stableKey` 认领（[0016](0016-stable-key-finds-the-same-record.md)、[0024](0024-events-sharing-a-stable-key-share-out-the-records.md)）。这套设计在长期演进中暴露出几类根因问题：

1. **CloudKit `recordName` 硬约束与隐私泄露**：`CKRecord.ID.recordName` 要求非空、Printable ASCII、≤ 255 UTF-8 字节且不能以 `_` 开头。Google/Exchange 长外部 ID、含非 ASCII 字符的 ID，或 `eventIdentifier` 为空时回退到含中文标题/备注的明文 `fingerprint`，都会导致单条记录超出限制拖垮整批同步，且在 `busyOnly` 模式下通过 `recordName` 泄露敏感标题和备注。
2. **Mac 与 iPhone 不对称同步的脆弱性**：0017 当时因全量读 zone 太慢，仅让 Mac 读全量并引入 `mac:` 前缀，iPhone 则依赖 `macUploadsOwnEventsAt` 触发额外 `CKQuery`。这带来多处不一致：Mac 未同步日程发评论时用无前缀 key、上传后变成 `mac:` key 导致评论脱钩；两台 iPhone/iPad 无 Mac 时重复记录永远无法收敛；iPhone 看不到 Mac 独有日历；`stableKey` 在批次内 `counts[base] > 1` 才混入日历名，导致两台设备勾选日历子集不同时算出不同 `stableKey`。
3. **跨设备与边界漏洞**：`EventTombstonePurgePolicy` 依赖易被其他设备改写的 `sourceCalendarID` 判定归属；他机墓碑按住长达 30 天导致恢复/重加日程死锁；`EventInvitation.createdLocalEventID` 被写入云端且拉回时覆盖本机事件 ID；`CreateInviteView` / `InvitesTabView` 绕过 `defaultVisibility` 且漏写 `stableKey` 与 `LocalEventShadow`；`LocalNotificationPolicy` 与 `ActivityFeedPolicy` 对共同日程评论线程的解析不一致。

## 决策

在**零 CloudKit Schema 变更、存量记录与旧版本完全兼容**的前提下，切换新记录为不透明短代理 ID，并借助已落地的增量拉取（[0018](0018-zone-reads-are-incremental.md)）把所有设备统一为对称模型：

1. **新记录使用固定长度不透明代理 ID（`e1:` / `l1:` / `h1:`）**：
   - 有 `externalIdentifier` 的新日程生成 `e1:<sha256前16字节>`（35 字节纯 ASCII），哈希输入混入 `ownerMemberID` 与 `EventStableKeyPolicy.base`：同一用户的所有设备算出完全一致的记录名（无需 `mac:` 前缀、离线并发也不产生重复），而伴侣对同一节日/邀请算出不同记录名（避免跨 owner 碰撞）。
   - 无 `externalIdentifier` 或同批次共享 `e1:` 的次级副本生成 `l1:<sha256前16字节>`（混入 `ownerMemberID`、`calendarIdentifier`、`localEventID`、`occurrenceEpoch`），绝不泄露明文标题/备注，也永不触碰 255 字节/ASCII 限制；若已有 live shadow 持有主 `e1:`，后续启用排在前面的日历时仍由原 shadow 保留 `e1:`。
   - 任何写入 CloudKit 的 `recordName` 统一过 `EventMirrorKeyPolicy.sanitizedRecordName`：合法存量记录名（`cal:ev:epoch`、`mac:...`）原样放行以保住全部历史评论串，非法名（超 255 字节、非 ASCII、`_` 开头）确定性兜底为 `h1:<sha256前16字节>`。
2. **纯单事件 `stableKey` + 读时兼容旧键**：
   - `EventStableKeyPolicy.stableKey(for:)` 变为只依赖单条日程的纯函数（不再随批次内勾选了几个日历而变化）。
   - `OwnRecordAdoptionPolicy.resolve` 查找云端记录时同时匹配当前纯 `stableKey` 与旧版混入日历名的 `legacyDisambiguatedStableKey`，保证与 0016–0024 存量记录平滑对接。
   - 多副本配对（`shareOut`）先按 `sourceCalendarTitle` 分桶，再按时间、颜色、标题微调，消除不同日历子集间的跨日历误认领。
3. **全设备对称增量同步，废弃 `mac:` 新建与 `CKQuery`**：
   - 所有设备（iPhone / iPad / Mac）在 key 决议前统一通过 `ZoneChangeFeed` 增量读取自己的 `CoupleSpace` zone（无全量下载开销），移除 `isRunningOnMac` 上传分叉与 `fetchOwnEventMirrors(stableKeys:)` 单独查询；不再新造 `mac:` 前缀，所有设备均可显示他机独有日历（按全量本机日历标题过滤，避免取消勾选的日历从云端漏出）。
   - 仍保留 `OwnEventUploadPolicy.macActivityStamp`，确保尚未升级的 v2.1–v2.2 iPhone 仍能触发按 `stableKey` 查询并认领新 Mac 写出的 `e1:` 记录。
   - 冲突优先级改为全局设备无关的四档全序：`0: 旧无前缀记录` → `1: e1:` → `2: l1:/h1:` → `3: 旧 mac:`，同档按字典序取小。既保证未升级旧 iPhone 的无前缀记录永不被顶掉，也防止两台已升级对称设备同时让开彼此的旧记录造成双删。
   - **名册与复活适配跨日历 `e1:`**：`keptKeysForRescheduledEvents` 优先检查当前 occurrence 的名册绑定（避免云端其他日历的存活 `e1:` 盖掉本机已认领的 `l1:` 影子导致修改被拦或评论串错位），并对同 `(calID, eventID, epoch)` 已确认墓碑与同 `stableKey` 本机已确认墓碑支持原地复活，保证隐藏切回或撤销删除不断开历史评论。
   - **取消全局 `mayStartNewRecords` 闸门，改为 `stableKey == nil` 单次原地认领**：不再因为云端残留废弃旧设备的 `stableKey == nil` 记录而永久卡死主力机；对云端存活的 `stableKey == nil` 记录，在 1 对 1 唯一匹配 `(sourceCalendarTitle, startDate, endDate, isAllDay, 脱敏标题)` 时原地认领并补写 `stableKey`，补写完成后即转入常规 `stableKey` / 影子链路。
   - **区分 `yieldedKeys` 与 `relinquishedKeys`**：已确认事件改投另一记录时，仅当原记录确系本机冗余副本且日历标题仍匹配时才上传清空 `stableKey` 的墓碑（`yieldedKeys`）；若原记录（如共用 `e1:`）已由他机/他日历写入，则只删除本机 shadow（`relinquishedKeys`）绝不墓碑化他机副本。本机落盘仍保留本机生成的镜像，确保未上传的已接管记录在后续多次同步中持续受保护，不被尚滞后的本机日历回写覆盖；同时若本机存活日程发现云端记录被误打为空 `stableKey` 墓碑，则自动重传自愈。
   - 未配对前（`local-user`）产生的本地镜像和未上传 shadow，在首次取得真实 CloudKit `currentMemberID` 后由 `UnsyncedLocalMigrationPolicy` 清理并迁移本地评论挂点，防止两位新配对伴侣把相同的 `local-user` 盐值哈希带入云端。
4. **有界墓碑按住与对称 30 天清理**：
   - 他机墓碑的「按住」窗口限定为 72 小时（`OwnRecordAdoptionPolicy.tombstoneHoldDuration`），既挡住常规日历同步延迟，又不再让恢复/重加的日程被锁死 30 天。
   - 有全量云端视图（`cloudOwnMirrors != nil`）时，任意设备都可清理已满 30 天且处处不存活的墓碑，不再受易变的 `sourceCalendarID` 限制。
5. **顺带修复审计发现的同步与通知漏洞**：
   - `CreateInvitePolicy` / `AcceptedInvitationMirrorPolicy` 统一生成不透明记录名、填充 `stableKey`、按 `defaultVisibility` 脱敏（`.hidden` 时跳过镜像与 shadow 写入），`CreateInviteView` 同步写入 `LocalEventShadow` 并在上传成功后盖戳。
   - `EventInvitation.createdLocalEventID` 改为严格本地字段，不再写入 CloudKit，拉回时忽略并保留本机值。
   - `EventMirrorStore.upsert` 与 `CloudKitSharedDatabaseImportPolicy.importableMirrors` 增加跨 owner 防护；`CalendarTabView` 与 `EventMirrorService` 去除 `Dictionary(uniqueKeysWithValues:)` 崩溃点；`LocalEventShadow.lastUploadedAt` 仅对实际有云端记录支撑的镜像盖戳。
   - 抽出 `EventCommentThreadResolver` 供 `ActivityFeedPolicy` 与 `LocalNotificationPolicy` 共用，补齐共同日程上的伴侣评论本地兜底通知。

## 备选与理由

- **仅做局部打补丁（继续沿用 `cal:ev:epoch` + `mac:`，只对超长名截断）**：无法根治 `busyOnly` 下的明文 `fingerprint` 隐私泄露、Mac 未同步评论断链，也留着双端不对称代码和 `CKQuery` 维护负担。
- **一步到位迁移所有存量云端记录为新 UUID / 重写评论外键**：需要两阶段迁移、新增 CloudKit 索引或破坏旧版本客户端对评论和记录名的识别，风险远大于收益；存量记录保持原名、新记录使用不透明短代理 ID 已可实现零破坏平滑过渡。
- **按设备各自降权本机旧无前缀记录（沿用 0017 的 per-device `demoted`）**：在全设备对称读全量后会导致两台持有不同旧无前缀记录的设备互相认为对方优先、同一轮同步里双双删除各自记录，改为全局四档全序可严格收敛且零双删。
- **保留 0017 的全局 `mayStartNewRecords` 闸门（或仅加 `modificationDate` 活跃窗口）**：在全设备对称模型下，云端只要残留 1 条废弃旧设备的 `stableKey == nil` 记录就会永久静默卡死主力机；即便加 14 天窗口，刚换新机的用户仍会被静默卡死数天。而删掉旧记录重传则会断开所有历史评论且可能误删他机独有日历。改为取消全局 hold + 1 对 1 唯一内容兜底原地认领并补写 `stableKey`，既不卡死新日程又保住存量评论。

## 影响

- **零 Schema 变更、零破坏升级**：不改动 `CloudKit/ShareCalSchema.ckdb`；存量 `cal:ev:epoch` 与 `mac:...` 记录通过 name book 原地保留，全部历史评论串不断裂；与未升级的 v2.0–v2.2 设备及伴侣端双向兼容。
- **彻底消除 255 字节 / 非 ASCII 同步阻断与 `busyOnly` 隐私泄露**：所有新记录名恒为 35 字节 ASCII 哈希，不暴露标题、备注、日历 ID 或原始外部 ID。
- **全设备行为一致**：Mac 未同步日程发评论后与上传记录 key 一致；iPhone + iPad 无 Mac 也能自动收敛重复记录；任意设备均可看到另一台设备独有日历的日程并清理 30 天过期墓碑。
- **不透明 `l1:` 本地无外部 ID 日程在重装后首次同步的权衡**：因为 `l1:` 是单向哈希，重装清空本地 shadow 后无法从记录名反推 `eventIdentifier`（仅存量 `cal:ev:epoch` 与 `mac:...` 仍支持无 shadow 反推）；绝大多数跨设备日历（iCloud / CalDAV / Google）均带 `externalIdentifier`，直接通过 `e1:` 与 `stableKey` 精确接回。
