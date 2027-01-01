import Foundation

/// Broadcast when a CloudKit silent push reports remote changes, so the live UI can
/// pull the latest data (which in turn posts any resulting local notifications).
enum ShareCalRemoteChangeSignal {
    static let notificationName = Notification.Name("ShareCalRemoteChange")

    static func notifyChanged(notificationCenter: NotificationCenter = .default) {
        notificationCenter.post(name: notificationName, object: nil)
    }
}

/// Pure policy for the `BGAppRefreshTask` fallback that keeps partner data fresh when
/// silent CloudKit pushes get throttled or dropped (notifications decision 0002).
/// The OS glue (`BGTaskScheduler` register/submit, running the sync) lives in the app
/// delegate; this enum holds only the decisions worth unit-testing: whether scheduling
/// is even worthwhile, and the earliest the next refresh may run.
enum BackgroundRefreshSchedulePolicy {
    /// Must match the entry in Info.plist `BGTaskSchedulerPermittedIdentifiers`.
    static let taskIdentifier = "com.leeberty.CoupleCalendar.refresh"

    /// iOS treats BGAppRefresh as opportunistic and won't dispatch it more than roughly
    /// once every 15 minutes; requesting a shorter interval is silently ignored, so we
    /// clamp up to this floor instead of pretending we can sync more often.
    static let minimumInterval: TimeInterval = 15 * 60

    /// Only schedule when a CloudKit sync would actually pull partner data. An unpaired
    /// (or CloudKit-disabled) install has nothing to fetch, so arming a background task
    /// would just burn the system's background budget for no benefit.
    static func shouldSchedule(
        isCloudKitEnabled: Bool,
        hasStartedPairing: Bool,
        partnerShareOwnerID: String?,
        outgoingShareParticipantIDs: [String]
    ) -> Bool {
        guard isCloudKitEnabled else { return false }
        return hasStartedPairing
            || partnerShareOwnerID != nil
            || !outgoingShareParticipantIDs.isEmpty
    }

    /// Earliest the next refresh may run. `requestedInterval` is clamped up to
    /// `minimumInterval` so we never ask iOS for a cadence it will discard.
    static func earliestBeginDate(
        from referenceDate: Date,
        requestedInterval: TimeInterval = minimumInterval
    ) -> Date {
        referenceDate.addingTimeInterval(max(requestedInterval, minimumInterval))
    }
}

enum ShareCalAcceptedShareSignal {
    static let notificationName = Notification.Name("ShareCalAcceptedCloudKitShare")
    private static let pendingSyncKey = "ShareCalPendingAcceptedCloudKitShareSync"
    private static let pendingPartnerOwnerIDKey = "ShareCalPendingAcceptedPartnerOwnerID"

    static func markAccepted(
        partnerOwnerID: String?,
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default
    ) {
        defaults.set(true, forKey: pendingSyncKey)
        if let partnerOwnerID, !partnerOwnerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.set(partnerOwnerID, forKey: pendingPartnerOwnerIDKey)
        }
        notificationCenter.post(name: notificationName, object: nil)
    }

    static func hasPending(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: pendingSyncKey)
    }

    static func consumePending(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.bool(forKey: pendingSyncKey) else { return false }
        defaults.set(false, forKey: pendingSyncKey)
        return true
    }

    /// The accepted partner, without consuming it: lets the UI show the new pairing
    /// while the follow-up sync is still waiting for a running one to finish.
    static func pendingPartnerOwnerID(defaults: UserDefaults = .standard) -> String? {
        guard hasPending(defaults: defaults) else { return nil }
        return MemberIDPolicy.normalized(defaults.string(forKey: pendingPartnerOwnerIDKey))
    }

    static func consumePendingPartnerOwnerID(defaults: UserDefaults = .standard) -> String? {
        let ownerID = defaults.string(forKey: pendingPartnerOwnerIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.removeObject(forKey: pendingPartnerOwnerIDKey)
        guard let ownerID, !ownerID.isEmpty else { return nil }
        return ownerID
    }
}

/// Accepting a share is one Apple round trip of several seconds. These tell the UI it has
/// started (show the next step now, marked as still confirming) and, rarely, that it
/// failed (step back). Success is `ShareCalAcceptedShareSignal`.
enum ShareCalShareAcceptanceProgressSignal {
    static let startedNotificationName = Notification.Name("ShareCalShareAcceptanceStarted")
    static let failedNotificationName = Notification.Name("ShareCalShareAcceptanceFailed")
    static let ownerIDKey = "ownerID"
    static let messageKey = "message"

    static func postStarted(ownerID: String, notificationCenter: NotificationCenter = .default) {
        notificationCenter.post(name: startedNotificationName, object: nil, userInfo: [ownerIDKey: ownerID])
    }

    static func postFailed(ownerID: String, message: String, notificationCenter: NotificationCenter = .default) {
        notificationCenter.post(
            name: failedNotificationName,
            object: nil,
            userInfo: [ownerIDKey: ownerID, messageKey: message]
        )
    }

    static func ownerID(in notification: Notification) -> String? {
        MemberIDPolicy.normalized(notification.userInfo?[ownerIDKey] as? String)
    }

    static func message(in notification: Notification) -> String? {
        notification.userInfo?[messageKey] as? String
    }
}

enum SyncPhase: String {
    case idle
    case syncing
    case failed
}

enum ForegroundSyncPolicy {
    // Re-foregrounding or switching tabs should reflect a partner's change
    // quickly. A short throttle keeps automatic syncs from stampeding while
    // still feeling live; manual pull-to-refresh bypasses this entirely.
    static let automaticThrottleInterval: TimeInterval = 60

    static func shouldRunAutomaticSync(
        lastSyncAt: Date?,
        now: Date,
        syncPhase: SyncPhase,
        hasPendingAcceptedShare: Bool
    ) -> Bool {
        guard syncPhase != .syncing else { return false }
        if hasPendingAcceptedShare { return true }
        guard let lastSyncAt else { return true }
        return now.timeIntervalSince(lastSyncAt) >= automaticThrottleInterval
    }
}

enum CloudKitForegroundSyncPolicy {
    static func shouldRunCloudKit(
        iCloudSharingEnabled: Bool,
        hasStartedPairing: Bool,
        partnerShareOwnerID: String?,
        outgoingShareParticipantIDs: [String],
        hasPendingShareAccessRequest: Bool = false,
        forceCloudKit: Bool
    ) -> Bool {
        guard iCloudSharingEnabled else { return false }
        if forceCloudKit { return true }
        if hasStartedPairing { return true }
        // I asked to join someone's invite-only share: only sync notices that they
        // let me in (pairing-sync-integrity decision 0023).
        if hasPendingShareAccessRequest { return true }
        if MemberIDPolicy.normalized(partnerShareOwnerID) != nil { return true }
        return outgoingShareParticipantIDs.contains { MemberIDPolicy.normalized($0) != nil }
    }
}

enum CloudKitMirrorSyncPolicy {
    static func mirrorsNeedingUpload(
        _ mirrors: [EventMirror],
        activeShadows: [LocalEventShadow],
        existingShadows: [LocalEventShadow],
        existingLocalMirrors: [EventMirror],
        cloudOwnMirrors: [EventMirror]? = nil
    ) -> [EventMirror] {
        let activeShadowByID = Dictionary(activeShadows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existingShadowByID = Dictionary(existingShadows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let existingMirrorByKey = Dictionary(existingLocalMirrors.map { ($0.mirrorKey, $0) }, uniquingKeysWith: { first, _ in first })
        let cloudByKey = cloudOwnMirrors.map { copies in
            Dictionary(copies.map { ($0.mirrorKey, $0) }, uniquingKeysWith: { first, _ in first })
        }

        return mirrors.filter { mirror in
            if mirror.deletedAt != nil { return true }
            // Self-heal if another device mistakenly tombstoned this live record as a
            // yielded duplicate (empty stableKey) while this device still holds the event.
            if let cloudMirror = cloudByKey?[mirror.mirrorKey],
               cloudMirror.deletedAt != nil,
               (cloudMirror.stableKey ?? "").isEmpty {
                return true
            }
            guard let existingMirror = existingMirrorByKey[mirror.mirrorKey] else { return true }
            guard hasSameCloudKitPayload(mirror, as: existingMirror) else { return true }
            guard existingMirror.cloudKitRecordName != nil else { return true }
            guard let activeShadow = activeShadowByID[mirror.mirrorKey],
                  let existingShadow = existingShadowByID[mirror.mirrorKey] else {
                return true
            }
            // A shadow without an upload confirmation was recorded by a sync
            // that never reached CloudKit (e.g. before pairing).
            guard existingShadow.lastUploadedAt != nil else { return true }
            return activeShadow.fingerprint != existingShadow.fingerprint
                || activeShadow.cloudKitRecordName != existingShadow.cloudKitRecordName
                || activeShadow.isTombstone != existingShadow.isTombstone
        }
    }

    private static func hasSameCloudKitPayload(_ lhs: EventMirror, as rhs: EventMirror) -> Bool {
        lhs.ownerMemberID == rhs.ownerMemberID
            && lhs.mirrorKey == rhs.mirrorKey
            && lhs.sourceCalendarID == rhs.sourceCalendarID
            && lhs.sourceCalendarTitle == rhs.sourceCalendarTitle
            && lhs.occurrenceStartDate == rhs.occurrenceStartDate
            && lhs.startDate == rhs.startDate
            && lhs.endDate == rhs.endDate
            && lhs.isAllDay == rhs.isAllDay
            && lhs.timeZoneIdentifier == rhs.timeZoneIdentifier
            && lhs.title == rhs.title
            && lhs.location == rhs.location
            && lhs.notes == rhs.notes
            && lhs.urlString == rhs.urlString
            && lhs.calendarColorHex == rhs.calendarColorHex
            && lhs.visibilityRawValue == rhs.visibilityRawValue
            && lhs.deletedAt == rhs.deletedAt
            && lhs.cloudKitRecordName == rhs.cloudKitRecordName
            && lhs.stableKey == rhs.stableKey
    }
}

/// Decides when a sync must look at the EventMirror records already in the user's own
/// private zone before uploading. Normally the local `LocalEventShadow` rows remember
/// which events were uploaded, so a deleted event is tombstoned by diffing shadows
/// against the calendar. After a delete-and-reinstall (or any wipe of the local cache)
/// there is no such memory, so nothing would ever tombstone the records of events that
/// disappeared while the app was gone — the partner would keep seeing them forever.
/// Until one cloud write has been confirmed on this install (a shadow with
/// `lastUploadedAt`), the sync reads its own cloud mirrors and treats them as the
/// "previous state" for the ordinary tombstone diff. Shadows are written before the
/// cloud step, so "no shadows at all" would stop after the first attempt even if that
/// attempt failed; the upload stamp is the signal that the memory is trustworthy.
/// Every device of one Apple ID uploads its own events symmetrically after reading the
/// own zone incrementally via `ZoneChangeFeed` (pairing-sync-integrity decision 0025,
/// extending 0017 and 0018).
enum OwnEventUploadPolicy {
    /// Kept for backward compatibility with older v2.1–v2.2 iPhone builds that only query
    /// `stableKey` while a Mac recently stamped `macUploadsOwnEventsAt` in `OwnSettings`.
    static let macActivityLifetime: TimeInterval = 45 * 24 * 3_600
    /// The Mac restamps its relayed upload time at most this often (every write pushes
    /// my other devices).
    static let macActivityRestampInterval: TimeInterval = 24 * 3_600

    /// The Mac's relayed upload time after this sync: unchanged while still fresh.
    static func macActivityStamp(previous: Date?, now: Date) -> Date {
        if let previous, now.timeIntervalSince(previous) < macActivityRestampInterval, previous <= now {
            return previous
        }
        return OwnSettingsRelayClock.stamp(now)
    }
}

/// Which CloudKit record name each of my events uses across all devices of one Apple ID
/// (pairing-sync-integrity decision 0025).
///
/// Every device reads its own zone incrementally (`ZoneChangeFeed`) before resolving keys:
/// - New events with an external identifier deterministically derive `e1:<hash>`, so every
///   upgraded device agrees on the same record name immediately without races or platform
///   prefixes (`mac:`).
/// - Existing legacy records (`cal:ev:epoch` or `mac:...`) are adopted by `stableKey`
///   (with a read-time fallback for pre-0025 title-disambiguated keys) so existing
///   comment threads never break.
/// - A record withdrawn because its calendar was unchecked (`EventMirror.isWithdrawn`,
///   pairing-sync-integrity decision 0026) is not a deletion: it never triggers the 72-hour
///   hold, and re-sharing the calendar reclaims it (with its comments) before falling back
///   to live records from other calendar titles.
/// - When an event has only a recent tombstone from another device (`deletedAt` within
///   `tombstoneHoldDuration`), it is held so calendar sync lag doesn't undo the deletion;
///   older tombstones no longer lock out a restored or re-added event for 30 days.
/// - Several events sharing one `stableKey` (the same invitation in multiple calendars)
///   are paired by calendar title first, then withdrawn records, then times, calendar
///   color, and event title (extending pairing-sync-integrity decision 0024). Excess
///   duplicates originated on this device yield deterministically.
enum OwnRecordAdoptionPolicy {
    /// Legacy prefix written by Mac builds before pairing-sync-integrity decision 0025.
    /// Never minted for new records; still recognized when demoting old duplicates.
    static let macRecordPrefix = "mac:"

    /// How long another device's tombstone holds back an unconfirmed copy here before
    /// assuming the event was restored or re-added rather than lagging behind a delete.
    static let tombstoneHoldDuration: TimeInterval = 72 * 3_600

    struct Result: Equatable {
        /// `[local occurrence key: record name]` for every event whose record name differs
        /// from its default opaque record name.
        var keptKeys: [String: String]
        /// Record names of events that are neither uploaded nor kept this sync, nor counted
        /// as gone.
        var heldKeys: Set<String>
        /// Record names taken from another device's live record on first sight: the cloud
        /// copy stands until this device actually changes the event.
        var adoptedKeys: Set<String>
        /// Record names this device's events moved away from that are safe to tombstone as
        /// duplicates (not deleted events), so their tombstones must not carry the stable
        /// key: it would hold the event back elsewhere as "deleted on another device".
        var yieldedKeys: Set<String> = []
        /// Record names this device's events moved away from that appear to belong to
        /// another device or another calendar copy (e.g. a shared `e1:` overwritten by a
        /// different calendar). Their local shadows are dropped WITHOUT uploading a
        /// CloudKit tombstone so the other copy stays alive.
        var relinquishedKeys: Set<String> = []
    }

    static func resolve(
        events: [CalendarSourceEvent],
        ownerMemberID: String = "",
        defaultRecordNames: [String: String]? = nil,
        stableKeys: [String: String],
        keptKeys: [String: String],
        confirmedKeys: Set<String>,
        confirmedTombstoneKeys: Set<String> = [],
        shadowCalendarIDs: [String: String] = [:],
        cloudOwnMirrors: [EventMirror],
        cloudCoversWholeZone: Bool,
        ownCalendarIDs: Set<String> = [],
        now: Date = .now
    ) -> Result {
        let localKeys = events.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let defaults = defaultRecordNames ?? EventMirrorKeyPolicy.defaultRecordNames(
            for: events,
            ownerMemberID: ownerMemberID
        )
        let defaultNames = localKeys.map { defaults[$0] ?? $0 }
        // Build unique current keys: if an event has no keptKey of its own and its default
        // name is already held by another event's keptKey, assign a fresh local opaque key
        // so two events never share one record name.
        var usedCurrentKeys = Set(localKeys.compactMap { keptKeys[$0] })
        let currentKeys: [String] = localKeys.indices.map { index in
            if let kept = keptKeys[localKeys[index]] { return kept }
            var candidate = defaultNames[index]
            var disambiguator = 0
            while !usedCurrentKeys.insert(candidate).inserted {
                candidate = EventMirrorKeyPolicy.localOpaqueRecordName(
                    for: events[index],
                    ownerMemberID: ownerMemberID,
                    disambiguator: disambiguator
                )
                disambiguator += 1
            }
            return candidate
        }
        let eventStableKeys = localKeys.map { stableKeys[$0] ?? "" }
        let legacyStableKeys = events.map { EventStableKeyPolicy.legacyDisambiguatedStableKey(for: $0) }
        let indexesByStableKey = Dictionary(
            grouping: events.indices.filter { !eventStableKeys[$0].isEmpty },
            by: { eventStableKeys[$0] }
        )
        let cloudByStableKey = Dictionary(
            grouping: cloudOwnMirrors.filter { !($0.stableKey ?? "").isEmpty },
            by: { $0.stableKey ?? "" }
        )
        let cloudByKey = Dictionary(
            cloudOwnMirrors.map { ($0.mirrorKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let cloudKeys = Set(cloudByKey.keys)
        let withdrawnKeys = Set(cloudOwnMirrors.filter(\.isWithdrawn).map(\.mirrorKey))

        // Calendars belonging to this device (including those seen in `events`).
        let localCalendarIDs = ownCalendarIDs.union(events.map(\.calendarIdentifier))
        // Records originated on this device's own legacy calendar prefix (never trusting
        // the mutable `sourceCalendarID` field, which another device may overwrite).
        let legacyOwnOriginKeys = Set(
            cloudOwnMirrors.map(\.mirrorKey).filter { key in
                localCalendarIDs.contains { key.hasPrefix("\($0):") }
            }
        )
        let macOwnOriginKeys = Set(
            cloudOwnMirrors.filter { mirror in
                let key = mirror.mirrorKey
                guard key.hasPrefix(macRecordPrefix) else { return false }
                return localCalendarIDs.contains { key.hasPrefix("\(macRecordPrefix)\($0):") }
                    || localCalendarIDs.contains(mirror.sourceCalendarID)
            }.map(\.mirrorKey)
        )
        // Records originated by this device itself (its legacy calendar prefixes, its own
        // legacy `mac:` keys, or its own default opaque names): these compete freely by
        // global `precedes` so duplicates yield deterministically without protecting them
        // as adopted foreign records.
        let ownOriginKeys = legacyOwnOriginKeys
            .union(macOwnOriginKeys)
            .union(defaultNames)
        let isConfirmed = currentKeys.map { key in
            confirmedKeys.contains(key) && (!cloudCoversWholeZone || cloudKeys.contains(key))
        }
        let allConfirmedNames = Set(events.indices.filter { isConfirmed[$0] }.map { currentKeys[$0] })

        // One-shot fallback for live pre-0016 cloud records whose `stableKey` is `nil`:
        // adopt strictly 1-to-1 unique matches by calendar title, times and visibility-
        // redacted title so we preserve existing comments and backfill `stableKey` in
        // place without ever blocking new events globally.
        let unkeyedLiveCloud = cloudOwnMirrors.filter {
            $0.deletedAt == nil && $0.stableKey == nil && !allConfirmedNames.contains($0.mirrorKey)
        }
        func matchesUnkeyedLegacy(_ record: EventMirror, _ event: CalendarSourceEvent) -> Bool {
            guard record.sourceCalendarTitle == event.calendarTitle,
                  hasSameTimes(record, event) else { return false }
            let redactedTitle = EventVisibilityRedactionPolicy.visibleFields(
                title: event.title,
                location: event.location,
                notes: event.notes,
                urlString: event.url?.absoluteString,
                visibility: record.visibility
            ).title
            return record.title == redactedTitle
        }
        var uniqueUnkeyedMatchByIndex: [Int: EventMirror] = [:]
        if !unkeyedLiveCloud.isEmpty {
            var candidatesByIndex: [Int: [EventMirror]] = [:]
            var matchingIndexesByRecordKey: [String: [Int]] = [:]
            for index in events.indices {
                let matches = unkeyedLiveCloud.filter { matchesUnkeyedLegacy($0, events[index]) }
                guard matches.count == 1, let only = matches.first else { continue }
                candidatesByIndex[index] = matches
                matchingIndexesByRecordKey[only.mirrorKey, default: []].append(index)
            }
            for (index, matches) in candidatesByIndex {
                guard let only = matches.first,
                      matchingIndexesByRecordKey[only.mirrorKey]?.count == 1 else { continue }
                uniqueUnkeyedMatchByIndex[index] = only
            }
        }

        func cloudRecords(forStableKey stableKey: String, indexes: [Int]) -> [EventMirror] {
            var seen = Set<String>()
            var records: [EventMirror] = []
            func append(_ list: [EventMirror]?) {
                for record in list ?? [] where seen.insert(record.mirrorKey).inserted {
                    records.append(record)
                }
            }
            append(cloudByStableKey[stableKey])
            for index in indexes {
                if let legacy = legacyStableKeys[index], legacy != stableKey {
                    append(cloudByStableKey[legacy])
                }
            }
            return records
        }

        // A withdrawn record (calendar unchecked, pairing-sync-integrity decision 0026) is
        // never a deletion and must not trigger the 72-hour hold when checked again.
        func isRecentForeignTombstone(_ record: EventMirror, ignoreOwnConfirmed: Bool) -> Bool {
            guard let deletedAt = record.deletedAt, !record.isWithdrawn else { return false }
            if ignoreOwnConfirmed && confirmedTombstoneKeys.contains(record.mirrorKey) { return false }
            return now.timeIntervalSince(deletedAt) < tombstoneHoldDuration
        }

        func wasDeletedElsewhere(_ stableKey: String, records: [EventMirror]) -> Bool {
            let isShared = (indexesByStableKey[stableKey]?.count ?? 0) > 1
            return records.contains { isRecentForeignTombstone($0, ignoreOwnConfirmed: isShared) }
        }

        // An event with a record of its own (live and confirmed here, or its own confirmed
        // non-withdrawn tombstone it is about to revive) never takes another calendar's
        // withdrawn record.
        let revivesOwnRecord = events.indices.map { index -> Bool in
            guard !isConfirmed[index] else { return false }
            let current = currentKeys[index]
            if confirmedTombstoneKeys.contains(current),
               let record = cloudByKey[current],
               record.deletedAt != nil,
               !record.isWithdrawn,
               keptKeys[localKeys[index]] != nil || record.sourceCalendarTitle == events[index].calendarTitle {
                return true
            }
            // Its own record is the withdrawn one, so it isn't after the tombstone of another
            // calendar with the same title. Only the shadow tells: the cloud copy may carry
            // another device's calendar ID.
            if withdrawnKeys.contains(current), shadowCalendarIDs[current] == events[index].calendarIdentifier {
                return false
            }
            let stableKey = eventStableKeys[index]
            guard !stableKey.isEmpty else { return false }
            let matching = cloudRecords(forStableKey: stableKey, indexes: [index])
            return matching.contains { record in
                record.deletedAt != nil
                    && !record.isWithdrawn
                    && confirmedTombstoneKeys.contains(record.mirrorKey)
                    && record.sourceCalendarTitle == events[index].calendarTitle
            }
        }

        // Assign cloud records for any stable key that has multiple local events, multiple
        // live cloud records, or withdrawn records alongside live/multiple records (so an
        // unchecked calendar returning reclaims its withdrawn record instead of stealing
        // a live record from another calendar title).
        var sharedOutRecords: [Int: EventMirror] = [:]
        var writtenGroups: Set<String> = []
        var recordsByStableKey: [String: [EventMirror]] = [:]
        for (stableKey, indexes) in indexesByStableKey {
            let matching = cloudRecords(forStableKey: stableKey, indexes: indexes)
            recordsByStableKey[stableKey] = matching
            let confirmed = Set(indexes.filter { isConfirmed[$0] })
            let confirmedNames = Set(confirmed.map { currentKeys[$0] })
            let open = cloudCoversWholeZone ? indexes : indexes.filter { !confirmed.contains($0) }
            let takenNames = cloudCoversWholeZone ? allConfirmedNames.subtracting(confirmedNames) : allConfirmedNames
            let liveByKey = Dictionary(
                (matching + confirmedNames.compactMap { cloudByKey[$0] })
                    .filter { $0.deletedAt == nil && !takenNames.contains($0.mirrorKey) }
                    .map { ($0.mirrorKey, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let live = Array(liveByKey.values)
            let withdrawn = matching.filter { $0.isWithdrawn && !takenNames.contains($0.mirrorKey) }
            guard indexes.count > 1 || live.count > 1 || (!live.isEmpty && !withdrawn.isEmpty) || withdrawn.count > 1 else {
                continue
            }

            let shares = shareOut(
                live,
                withdrawn: withdrawn,
                among: open.map { (event: events[$0], currentKey: currentKeys[$0]) },
                hasOwnRecord: open.map { isConfirmed[$0] || revivesOwnRecord[$0] },
                ownOriginKeys: ownOriginKeys
            )
            for (index, share) in zip(open, shares) {
                sharedOutRecords[index] = share
            }
            let isHeldWithoutARecord = wasDeletedElsewhere(stableKey, records: matching)
            if indexes.count > 1, indexes.contains(where: { index in
                guard !isConfirmed[index] else { return true }
                guard let share = sharedOutRecords[index] else { return !isHeldWithoutARecord }
                return share.isWithdrawn || !hasSameTimes(share, events[index])
            }) {
                writtenGroups.insert(stableKey)
            }
        }

        enum Proposal { case keep(fromCloud: Bool), adopt(String, fromCloud: Bool), hold }
        var proposals: [Proposal] = []
        let currentKeySet = Set(currentKeys)
        var claimedOwnTombstones: Set<String> = []
        for index in events.indices {
            let current = currentKeys[index]
            let stableKey = eventStableKeys[index]
            let records = recordsByStableKey[stableKey] ?? []
            let live = records.filter { $0.deletedAt == nil }
            let withdrawn = records.filter(\.isWithdrawn)
            let isShared = (indexesByStableKey[stableKey]?.count ?? 0) > 1
            let usesShareOut = isShared
                || live.count > 1
                || (!live.isEmpty && !withdrawn.isEmpty)
                || withdrawn.count > 1
            let winner = usesShareOut
                ? sharedOutRecords[index]?.mirrorKey
                : preferred(live.map(\.mirrorKey))
            if isConfirmed[index] {
                if cloudCoversWholeZone, let winner, winner != current {
                    proposals.append(.adopt(winner, fromCloud: false))
                } else if cloudCoversWholeZone,
                          let legacyMatch = uniqueUnkeyedMatchByIndex[index],
                          precedes(legacyMatch.mirrorKey, current) {
                    proposals.append(.adopt(legacyMatch.mirrorKey, fromCloud: false))
                } else {
                    proposals.append(.keep(fromCloud: false))
                }
                continue
            }
            if let winner {
                let cloudRecord = cloudByKey[winner]
                // A revived withdrawn copy must always upload live content right away.
                let isWithdrawnRecord = cloudRecord?.isWithdrawn == true
                let isOtherDevicesRecord = cloudRecord.map { !localCalendarIDs.contains($0.sourceCalendarID) } ?? true
                let isItsCopy = !isWithdrawnRecord && isOtherDevicesRecord && !writtenGroups.contains(stableKey)
                if winner == current {
                    proposals.append(.keep(fromCloud: isItsCopy))
                } else {
                    proposals.append(.adopt(winner, fromCloud: isItsCopy))
                }
            } else if let legacyMatch = uniqueUnkeyedMatchByIndex[index] {
                // Adopt legacy pre-0016 record in place and upload once to backfill stableKey.
                proposals.append(.adopt(legacyMatch.mirrorKey, fromCloud: false))
            } else if revivesOwnRecord[index],
                      let ownTombstone = { () -> String? in
                          let ownTombstones = records.filter {
                              $0.deletedAt != nil && !$0.isWithdrawn && confirmedTombstoneKeys.contains($0.mirrorKey)
                          }
                          let pinnedByShadow = Set(localKeys.compactMap { keptKeys[$0] })
                          let currentPinned = keptKeys[localKeys[index]] != nil
                          if let exact = ownTombstones.first(where: { $0.mirrorKey == current }),
                             !claimedOwnTombstones.contains(current),
                             currentPinned || exact.sourceCalendarTitle == events[index].calendarTitle {
                              return current
                          }
                          let sameTitle = ownTombstones.filter {
                              !pinnedByShadow.contains($0.mirrorKey)
                                  && !claimedOwnTombstones.contains($0.mirrorKey)
                                  && $0.sourceCalendarTitle == events[index].calendarTitle
                          }
                          return preferred(sameTitle.map(\.mirrorKey))
                      }() {
                claimedOwnTombstones.insert(ownTombstone)
                if ownTombstone == current {
                    proposals.append(.keep(fromCloud: false))
                } else {
                    proposals.append(.adopt(ownTombstone, fromCloud: false))
                }
            } else if withdrawnKeys.contains(current) {
                proposals.append(.keep(fromCloud: false))
            } else if !isShared, let withdrawnKey = preferred(withdrawn.map(\.mirrorKey)) {
                // Its calendar is shared again: back to the record with the comments.
                proposals.append(.adopt(withdrawnKey, fromCloud: false))
            } else if let ownTombstone = { () -> String? in
                let ownTombstones = records.filter {
                    $0.deletedAt != nil && !$0.isWithdrawn && confirmedTombstoneKeys.contains($0.mirrorKey)
                }
                guard !ownTombstones.isEmpty else { return nil }
                let pinnedByShadow = Set(localKeys.compactMap { keptKeys[$0] })
                let currentPinned = keptKeys[localKeys[index]] != nil
                if let exact = ownTombstones.first(where: { $0.mirrorKey == current }),
                   !claimedOwnTombstones.contains(current),
                   currentPinned
                       || exact.sourceCalendarTitle.isEmpty
                       || exact.sourceCalendarTitle == events[index].calendarTitle {
                    return current
                }
                let available = ownTombstones.filter {
                    !pinnedByShadow.contains($0.mirrorKey) && !claimedOwnTombstones.contains($0.mirrorKey)
                }
                let sameTitle = available.filter { $0.sourceCalendarTitle == events[index].calendarTitle }
                let pool = sameTitle.isEmpty
                    ? available.filter { !currentKeySet.contains($0.mirrorKey) }
                    : sameTitle
                return preferred(pool.map(\.mirrorKey))
            }() {
                claimedOwnTombstones.insert(ownTombstone)
                // This device deleted it itself (possibly under a legacy name before 0025)
                // and the event is back: revive its exact record so comments stay attached.
                if ownTombstone == current {
                    proposals.append(.keep(fromCloud: false))
                } else {
                    proposals.append(.adopt(ownTombstone, fromCloud: false))
                }
            } else if wasDeletedElsewhere(stableKey, records: records) {
                proposals.append(.hold)
            } else {
                proposals.append(.keep(fromCloud: false))
            }
        }

        // If an unconfirmed event received no cloud record (`.keep`) and its default name
        // (e.g. `e1:X`) is being adopted by a sibling event in another calendar, give this
        // unconfirmed event a fresh local opaque name so it doesn't collide with or hijack
        // the sibling's adoption.
        var resolvedCurrentKeys = currentKeys
        let adoptedTargets = Set(proposals.compactMap { proposal -> String? in
            if case .adopt(let key, _) = proposal { return key }
            return nil
        })
        var reservedNames = Set(resolvedCurrentKeys).union(adoptedTargets)
        for index in proposals.indices {
            guard case .keep(fromCloud: false) = proposals[index],
                  !isConfirmed[index],
                  !confirmedTombstoneKeys.contains(resolvedCurrentKeys[index]),
                  !withdrawnKeys.contains(resolvedCurrentKeys[index]),
                  adoptedTargets.contains(resolvedCurrentKeys[index]) else { continue }
            var disambiguator = 0
            var fresh = EventMirrorKeyPolicy.localOpaqueRecordName(
                for: events[index],
                ownerMemberID: ownerMemberID,
                disambiguator: disambiguator
            )
            while !reservedNames.insert(fresh).inserted {
                disambiguator += 1
                fresh = EventMirrorKeyPolicy.localOpaqueRecordName(
                    for: events[index],
                    ownerMemberID: ownerMemberID,
                    disambiguator: disambiguator
                )
            }
            resolvedCurrentKeys[index] = fresh
        }

        // A record name stands for one event: an adoption that would share one is dropped.
        var claims: [String: Int] = [:]
        for (index, proposal) in proposals.enumerated() {
            switch proposal {
            case .keep: claims[resolvedCurrentKeys[index], default: 0] += 1
            case .adopt(let key, _): claims[key, default: 0] += 1
            case .hold: break
            }
        }
        var result = Result(keptKeys: keptKeys, heldKeys: [], adoptedKeys: [])
        for (index, proposal) in proposals.enumerated() {
            let local = localKeys[index]
            let defaultName = defaultNames[index]
            let current = resolvedCurrentKeys[index]
            switch proposal {
            case .keep(let fromCloud):
                if current != defaultName {
                    result.keptKeys[local] = current
                }
                if fromCloud { result.adoptedKeys.insert(current) }
            case .hold:
                result.heldKeys.insert(current)
            case .adopt(let key, let fromCloud):
                guard claims[key] == 1 else { continue }
                if key == defaultName {
                    result.keptKeys.removeValue(forKey: local)
                } else {
                    result.keptKeys[local] = key
                }
                if fromCloud { result.adoptedKeys.insert(key) }
            }
        }
        let namesInUse = Set(localKeys.indices.map { result.keptKeys[localKeys[$0]] ?? defaultNames[$0] })
        let movedAwayKeys = allConfirmedNames.subtracting(namesInUse)
        let confirmedEventIndexByKey: [String: Int] = Dictionary(
            events.indices.filter { isConfirmed[$0] }.map { (currentKeys[$0], $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for oldKey in movedAwayKeys {
            let previousIndex = confirmedEventIndexByKey[oldKey]
            let cloudRecord = cloudByKey[oldKey]
            let titleMatches: Bool = {
                guard let cloudRecord, let previousIndex else { return true }
                return cloudRecord.sourceCalendarTitle == events[previousIndex].calendarTitle
            }()
            let ownLocalOpaqueKey = previousIndex.map {
                EventMirrorKeyPolicy.localOpaqueRecordName(for: events[$0], ownerMemberID: ownerMemberID)
            }
            let isOwnSpecificDuplicate = legacyOwnOriginKeys.contains(oldKey)
                || macOwnOriginKeys.contains(oldKey)
                || oldKey == ownLocalOpaqueKey
            let writtenByThisDevice = cloudRecord.map { localCalendarIDs.contains($0.sourceCalendarID) } ?? true
            let isWithdrawn = cloudRecord?.isWithdrawn == true
            if !isWithdrawn && titleMatches && (isOwnSpecificDuplicate || writtenByThisDevice) {
                result.yieldedKeys.insert(oldKey)
            } else {
                result.relinquishedKeys.insert(oldKey)
            }
        }
        return result
    }

    /// Global, device-independent priority among live records for one event:
    /// 0. Legacy unprefixed records (old v2.0–v2.2 iPhone builds cannot yield).
    /// 1. Deterministic external opaque records (`e1:`).
    /// 2. Local or sanitized opaque records (`l1:`/`h1:`).
    /// 3. Legacy `mac:` records.
    /// Within a tier, the lexicographically smaller record name wins on every device
    /// identically, preventing split-brain double deletion during symmetric sync.
    static func preferred(_ keys: [String]) -> String? {
        keys.min { precedes($0, $1) }
    }

    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        func tier(_ key: String) -> Int {
            if key.hasPrefix(macRecordPrefix) { return 3 }
            if EventMirrorKeyPolicy.isOpaqueRecordName(key) {
                return key.hasPrefix(EventMirrorKeyPolicy.externalOpaquePrefix) ? 1 : 2
            }
            return 0
        }
        return (tier(lhs), lhs) < (tier(rhs), rhs)
    }

    /// Assigns up to one record per event in three passes:
    /// 1. Live records from a calendar with the same title (so a device that only shares
    ///    "Work" adopts the "Work" copy and leaves "Home" alone).
    /// 2. Withdrawn records (whose `sourceCalendarTitle` was cleared to `""` by
    ///    pairing-sync-integrity decision 0026): re-sharing an unchecked calendar reclaims
    ///    its withdrawn record before stealing a live record from another calendar title.
    /// 3. Any remaining live records (e.g. renamed calendar).
    private static func shareOut(
        _ live: [EventMirror],
        withdrawn: [EventMirror] = [],
        among events: [(event: CalendarSourceEvent, currentKey: String)],
        hasOwnRecord: [Bool],
        ownOriginKeys: Set<String>
    ) -> [EventMirror?] {
        guard !events.isEmpty, !live.isEmpty || !withdrawn.isEmpty else {
            return [EventMirror?](repeating: nil, count: events.count)
        }
        var shares = [EventMirror?](repeating: nil, count: events.count)
        var usedRecordKeys = Set<String>()

        let eventIndexesByTitle = Dictionary(grouping: events.indices, by: { events[$0].event.calendarTitle })
        let liveByTitle = Dictionary(grouping: live, by: \.sourceCalendarTitle)

        // Pass 1: pair within matching calendar titles among live records.
        for title in eventIndexesByTitle.keys.sorted() {
            guard let indexes = eventIndexesByTitle[title],
                  let bucket = liveByTitle[title],
                  !bucket.isEmpty else { continue }
            let assigned = assignBucket(
                bucket,
                among: indexes.map { events[$0] },
                ownOriginKeys: ownOriginKeys
            )
            for (index, record) in zip(indexes, assigned) {
                guard let record else { continue }
                shares[index] = record
                usedRecordKeys.insert(record.mirrorKey)
            }
        }

        // Pass 2: unmatched events without a record of their own reclaim withdrawn records
        // (their calendar titles were cleared on withdrawal; shadow keys, times, and
        // calendar colors tell them apart).
        let unmatchedAfterLiveTitles = events.indices.filter { shares[$0] == nil && !hasOwnRecord[$0] }
        if !unmatchedAfterLiveTitles.isEmpty, !withdrawn.isEmpty {
            let assigned = assignBucket(
                withdrawn,
                among: unmatchedAfterLiveTitles.map { events[$0] },
                ownOriginKeys: ownOriginKeys,
                protectAllInUse: true
            )
            for (index, record) in zip(unmatchedAfterLiveTitles, assigned) {
                guard let record else { continue }
                shares[index] = record
                usedRecordKeys.insert(record.mirrorKey)
            }
        }

        // Pass 3: events still unmatched (e.g. renamed calendar) pair against whatever
        // live records remain unassigned.
        let unmatchedIndexes = events.indices.filter { shares[$0] == nil }
        let remainingLive = live.filter { !usedRecordKeys.contains($0.mirrorKey) }
        if !unmatchedIndexes.isEmpty, !remainingLive.isEmpty {
            let assigned = assignBucket(
                remainingLive,
                among: unmatchedIndexes.map { events[$0] },
                ownOriginKeys: ownOriginKeys
            )
            for (index, record) in zip(unmatchedIndexes, assigned) {
                shares[index] = record
            }
        }
        return shares
    }

    private static func assignBucket(
        _ live: [EventMirror],
        among events: [(event: CalendarSourceEvent, currentKey: String)],
        ownOriginKeys: Set<String>,
        protectAllInUse: Bool = false
    ) -> [EventMirror?] {
        // Adopted foreign records currently held by our events stay protected so a device
        // with fewer copies never tombstones another device's extra copies; for withdrawn
        // pools (`protectAllInUse`), any event whose shadow remembers a withdrawn record
        // keeps that exact record rather than taking another calendar's withdrawn copy.
        let protectedInUse = Set(events.map(\.currentKey).filter { protectAllInUse || !ownOriginKeys.contains($0) })
        var free = live
            .sorted { lhs, rhs in
                // A legacy `mac:` record never uses foreign protection to outrank a
                // non-`mac:` record; within `mac:` (or among non-`mac:` records), adopted
                // foreign records stay protected so fewer-copy devices don't rotate them.
                let lhsIsMac = lhs.mirrorKey.hasPrefix(macRecordPrefix)
                let rhsIsMac = rhs.mirrorKey.hasPrefix(macRecordPrefix)
                if lhsIsMac != rhsIsMac { return !lhsIsMac }
                let lhsProtected = protectedInUse.contains(lhs.mirrorKey)
                guard lhsProtected == protectedInUse.contains(rhs.mirrorKey) else { return lhsProtected }
                return precedes(lhs.mirrorKey, rhs.mirrorKey)
            }
            .prefix(events.count)
            .map { $0 }
        var shares = [EventMirror?](repeating: nil, count: events.count)
        for index in events.indices {
            guard let own = free.firstIndex(where: { $0.mirrorKey == events[index].currentKey }) else { continue }
            shares[index] = free.remove(at: own)
        }
        let hadOwn = Set(events.indices.filter { shares[$0] != nil })
        // By name, not in EventKit's order, so occurrences of one series pair up alike.
        let order = events.indices.sorted { events[$0].currentKey < events[$1].currentKey }
        for index in order where shares[index] == nil && !free.isEmpty {
            shares[index] = free.removeFirst()
        }
        // Swap pairs while that fits better. Each swap raises the total, so this ends.
        func fit(_ record: EventMirror?, _ index: Int) -> Int {
            guard let record else { return 0 }
            let keepsOwn = record.mirrorKey == events[index].currentKey
            return likeness(record, events[index].event) * 4 + (keepsOwn ? 1 : 0)
        }
        var swapped = true
        while swapped {
            swapped = false
            for (position, lhs) in order.enumerated() {
                for rhs in order.dropFirst(position + 1) {
                    // With too few records, one that came with its own isn't left without.
                    if shares[lhs] == nil && hadOwn.contains(rhs) || shares[rhs] == nil && hadOwn.contains(lhs) { continue }
                    if fit(shares[rhs], lhs) + fit(shares[lhs], rhs) > fit(shares[lhs], lhs) + fit(shares[rhs], rhs) {
                        shares.swapAt(lhs, rhs)
                        swapped = true
                    }
                }
            }
        }
        return shares
    }

    /// How much a record looks like an event: its calendar title, its times, its
    /// calendar's color (which tells two calendars of one name apart), then its title.
    private static func likeness(_ record: EventMirror, _ event: CalendarSourceEvent) -> Int {
        (record.sourceCalendarTitle == event.calendarTitle ? 8 : 0)
            + (hasSameTimes(record, event) ? 4 : 0)
            + (record.calendarColorHex == event.calendarColorHex ? 2 : 0)
            + (record.title == event.title ? 1 : 0)
    }

    private static func hasSameTimes(_ record: EventMirror, _ event: CalendarSourceEvent) -> Bool {
        record.startDate == event.startDate
            && record.endDate == event.endDate
            && record.isAllDay == event.isAllDay
    }
}

/// Of the mirrors a sync would upload, the ones the cloud already holds as they are.
/// Without a look at the cloud everything goes, as before.
enum OwnRecordUploadFilterPolicy {
    /// `candidates`, and for events that share a stable key the rest of their group. My
    /// devices may have paired such events with the records differently, so one edit or
    /// deletion can land on two records; writing the whole group puts every record right
    /// again (pairing-sync-integrity decision 0024). Also when only one is left: its record
    /// may be the one my other device just deleted.
    static func includingSharedKeyGroups(_ candidates: [EventMirror], among mirrors: [EventMirror]) -> [EventMirror] {
        let touchedKeys = Set(candidates.compactMap(\.stableKey).filter { !$0.isEmpty })
        guard !touchedKeys.isEmpty else { return candidates }
        let groups = Dictionary(
            grouping: mirrors.filter { $0.deletedAt == nil && touchedKeys.contains($0.stableKey ?? "") },
            by: { $0.stableKey ?? "" }
        )
        let candidateKeys = Set(candidates.map(\.mirrorKey))
        let others = groups.keys.sorted()
            .compactMap { groups[$0] }
            .flatMap { $0 }
            .filter { !candidateKeys.contains($0.mirrorKey) }
        return candidates + others
    }

    static func uploads(
        _ candidates: [EventMirror],
        cloudByKey: [String: EventMirror]?,
        adoptedKeys: Set<String>
    ) -> [EventMirror] {
        guard let cloudByKey else { return candidates }
        return candidates.filter { mirror in
            let cloud = cloudByKey[mirror.mirrorKey]
            if mirror.deletedAt != nil {
                return cloud?.deletedAt == nil
            }
            if let cloud, hasSameContent(mirror, as: cloud) { return false }
            // First seen here this sync: my other device's copy stands until the event
            // changes here (this calendar may simply not have caught up yet).
            return !adoptedKeys.contains(mirror.mirrorKey)
        }
    }

    /// Everything the partner sees; the calendar ID is this device's own.
    static func hasSameContent(_ lhs: EventMirror, as rhs: EventMirror) -> Bool {
        lhs.mirrorKey == rhs.mirrorKey
            && lhs.sourceCalendarTitle == rhs.sourceCalendarTitle
            && lhs.occurrenceStartDate == rhs.occurrenceStartDate
            && lhs.startDate == rhs.startDate
            && lhs.endDate == rhs.endDate
            && lhs.isAllDay == rhs.isAllDay
            && lhs.timeZoneIdentifier == rhs.timeZoneIdentifier
            && lhs.title == rhs.title
            && lhs.location == rhs.location
            && lhs.notes == rhs.notes
            && lhs.urlString == rhs.urlString
            && lhs.calendarColorHex == rhs.calendarColorHex
            && lhs.visibilityRawValue == rhs.visibilityRawValue
            && (lhs.deletedAt == nil) == (rhs.deletedAt == nil)
            && lhs.stableKey == rhs.stableKey
    }
}

enum OwnMirrorReconciliationPolicy {
    static func shouldReconcileWithCloud(existingShadows: [LocalEventShadow]) -> Bool {
        !existingShadows.contains { $0.lastUploadedAt != nil }
    }

    /// Cloud copies carry whatever `ownerMemberID` they were uploaded with; the
    /// current member ID is authoritative for the user's own zone.
    static func ownedMirrors(_ mirrors: [EventMirror], currentMemberID: String) -> [EventMirror] {
        CloudKitSharedDatabaseImportPolicy.identifiedMirrors(mirrors, sharedOwnerID: currentMemberID)
    }

    /// What a Mac keeps as its own mirrors: the ones it made this sync, and for every other
    /// record in my zone (calendars only my iPhone has, events held back) the cloud copy.
    static func persistedOwnMirrors(generated: [EventMirror], cloud: [EventMirror]) -> [EventMirror] {
        let generatedKeys = Set(generated.map(\.mirrorKey))
        return generated + cloud.filter { !generatedKeys.contains($0.mirrorKey) }
    }
}

extension EventMirror {
    /// Taken back because its calendar is no longer shared, not because the event was
    /// deleted (pairing-sync-integrity decision 0026). A hidden event is never uploaded
    /// otherwise, so the two fields together say it without a new CloudKit field, and
    /// versions that don't know it see an ordinary deleted record.
    var isWithdrawn: Bool {
        deletedAt != nil && visibility == .hidden
    }

    /// This record with nothing left of what the event said. The name, the stable key and
    /// the date stay, so the event finds its record and comments when it is shared again.
    func withdrawn(at date: Date) -> EventMirror {
        EventMirror(
            id: id,
            ownerMemberID: ownerMemberID,
            mirrorKey: mirrorKey,
            sourceCalendarID: sourceCalendarID,
            sourceCalendarTitle: "",
            occurrenceStartDate: occurrenceStartDate,
            startDate: startDate,
            endDate: endDate,
            isAllDay: isAllDay,
            timeZoneIdentifier: timeZoneIdentifier,
            // Versions that don't know withdrawn records list the comments under this title.
            title: "Busy",
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: calendarColorHex,
            visibilityRawValue: EventVisibility.hidden.rawValue,
            deletedAt: date,
            cloudKitRecordName: cloudKitRecordName,
            stableKey: stableKey
        )
    }
}

/// Unchecking a calendar takes its uploaded events back from the partner
/// (pairing-sync-integrity decision 0026). The ordinary deletion check only looks at
/// checked calendars, so these records used to stay live for good. Judged against what my
/// zone really holds, after this sync's own writes: a withdrawal that didn't get through
/// is simply found again next time, and so are records left behind by earlier versions.
///
/// My other devices share too, each by its own selection. The selection follows me between
/// them (`CalendarSelectionRelayPolicy`), so for a calendar it can name, unchecking here
/// speaks for all of them. For any other calendar this device only takes back what it wrote
/// last itself, and a device that still shares the event puts it back (`restorations`).
enum CalendarWithdrawalPolicy {
    struct Plan {
        /// Records to overwrite with a withdrawn copy.
        var withdrawals: [EventMirror] = []
        /// Events shared from here whose record another device of mine withdrew.
        var restorations: [EventMirror] = []
        /// Shadows of unshared events that no longer have a live record: this device must
        /// forget it uploaded them, or it wouldn't upload them again when they are shared.
        var settledShadowKeys: Set<String> = []
        /// The cloud's withdrawn copies of those, for the local cache.
        var settledMirrors: [EventMirror] = []
    }

    /// - `cloudOwnMirrors`: my whole zone, read after this sync's writes.
    /// - `generated`: the mirrors this sync made; `currentKeys`: their names and the held ones.
    /// - `sharedCalendarIDs`: the checked calendars; `calendars`: every calendar here.
    /// - `unchecked`: the calendars remembered as unchecked, which may be gone by now.
    /// - `selectionIsDeliberate`: a person made the selection. After a reinstall it may be
    ///   only the automatic ShareCal calendar, which says nothing about records this
    ///   install has no memory of.
    static func plan(
        cloudOwnMirrors: [EventMirror],
        generated: [EventMirror],
        currentKeys: Set<String>,
        shadows: [LocalEventShadow],
        sharedCalendarIDs: Set<String>,
        calendars: [CalendarDescriptor],
        unchecked: Set<UncheckedCalendar>,
        selectionIsDeliberate: Bool,
        syncStartedAt: Date
    ) -> Plan {
        // A calendar gone from this device wasn't unchecked (its account may have been
        // removed), unless it is remembered as such (pairing-sync-integrity decision 0027).
        let presentCalendarIDs = Set(calendars.map(\.id))
        let goneUnchecked = unchecked.filter { !presentCalendarIDs.contains($0.id) }
        let uncheckedCalendarIDs = presentCalendarIDs.union(goneUnchecked.map(\.id)).subtracting(sharedCalendarIDs)
        let relayedCalendarIDs = Set(CalendarSelectionRelayPolicy.uniqueCalendars(calendars).values.map(\.id))
            .union(goneUnchecked.filter { $0.reference != nil }.map(\.id))
        let shadowByKey = Dictionary(shadows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var plan = Plan()

        for mirror in cloudOwnMirrors where mirror.deletedAt == nil && !currentKeys.contains(mirror.mirrorKey) {
            guard !sharedCalendarIDs.contains(mirror.sourceCalendarID) else { continue }
            let shadow = shadowByKey[mirror.mirrorKey]
            if uncheckedCalendarIDs.contains(mirror.sourceCalendarID) {
                guard shadow != nil || selectionIsDeliberate else { continue }
            } else {
                // Last written by another device of mine. A tombstone here means this
                // device took it back before and that device still shares it.
                guard let shadow, !shadow.isTombstone,
                      uncheckedCalendarIDs.contains(shadow.calendarIdentifier),
                      relayedCalendarIDs.contains(shadow.calendarIdentifier) else { continue }
            }
            plan.withdrawals.append(mirror.withdrawn(at: syncStartedAt))
        }

        // Withdrawn while this sync was running: the unchecking may not have reached this
        // device yet, so the next sync decides.
        let withdrawnBefore = Set(cloudOwnMirrors.filter { mirror in
            mirror.isWithdrawn && (mirror.deletedAt ?? .distantFuture) < syncStartedAt
        }.map(\.mirrorKey))
        plan.restorations = generated.filter { $0.deletedAt == nil && withdrawnBefore.contains($0.mirrorKey) }

        let liveKeys = Set(cloudOwnMirrors.filter { $0.deletedAt == nil }.map(\.mirrorKey))
        plan.settledShadowKeys = Set(shadows.filter { shadow in
            !shadow.isTombstone
                && uncheckedCalendarIDs.contains(shadow.calendarIdentifier)
                && !currentKeys.contains(shadow.id)
                && !liveKeys.contains(shadow.id)
        }.map(\.id))
        plan.settledMirrors = cloudOwnMirrors.filter { $0.isWithdrawn && plan.settledShadowKeys.contains($0.mirrorKey) }
        return plan
    }
}

/// When the record of a deleted event finally leaves the cloud. Deleting an event only
/// marks its `EventMirror` record (`deletedAt`, a tombstone) and nothing ever removed it,
/// so the title, notes and place of every deleted event stayed in the shared zone and
/// every full read of the zone carried them along.
///
/// Nobody learns of a deletion from the tombstone: the partner's device and my other
/// devices drop whatever a read no longer returns (`purgeStalePartnerMirrors`,
/// `replaceOwnMirrors`), in every released version. It is kept for a while only so that
/// an event undeleted in Calendar finds its record and comments again, and so another
/// device of mine whose calendar hasn't caught up can see that the event was deleted
/// rather than new. After `retention` the uploading device deletes the record, the
/// comments on it and its own local rows.
enum EventTombstonePurgePolicy {
    static let retention: TimeInterval = 30 * 24 * 3_600

    /// My tombstones old enough to delete, one per record. When `cloudOwnMirrors` is
    /// present (every normal symmetric sync under pairing-sync-integrity decision 0025),
    /// any tombstone past `retention` that is not live anywhere may be purged by any of my
    /// devices — decoupling cleanup from the mutable `sourceCalendarID` field. Without a
    /// cloud view, only records confirmed here or from this device's calendars are eligible.
    static func expiredTombstones(
        localOwnMirrors: [EventMirror],
        cloudOwnMirrors: [EventMirror]?,
        liveKeys: Set<String>,
        confirmedKeys: Set<String>,
        ownCalendarIDs: Set<String>,
        now: Date
    ) -> [EventMirror] {
        let hasFullCloudView = cloudOwnMirrors != nil
        var expiredByKey: [String: EventMirror] = [:]
        var keptKeys = liveKeys
        for mirror in localOwnMirrors + (cloudOwnMirrors ?? []) {
            if !hasFullCloudView {
                guard confirmedKeys.contains(mirror.mirrorKey) || ownCalendarIDs.contains(mirror.sourceCalendarID) else {
                    continue
                }
            }
            guard let deletedAt = mirror.deletedAt,
                  now.timeIntervalSince(deletedAt) >= retention else {
                // Live, or deleted too recently, in either copy: the record stays.
                keptKeys.insert(mirror.mirrorKey)
                continue
            }
            if expiredByKey[mirror.mirrorKey] == nil {
                expiredByKey[mirror.mirrorKey] = mirror
            }
        }
        return expiredByKey.keys.sorted()
            .filter { !keptKeys.contains($0) }
            .compactMap { expiredByKey[$0] }
    }

    /// The comment threads that hang on the purged records (`EventCommentAnchorPolicy`:
    /// a thread is keyed by the mirror's id, which is its record name).
    static func commentsToPurge(_ comments: [EventComment], purged: [EventMirror]) -> [EventComment] {
        var anchors = Set(purged.map(\.id))
        anchors.formUnion(purged.map(\.mirrorKey))
        anchors.formUnion(purged.compactMap(\.cloudKitRecordName))
        return comments.filter { anchors.contains($0.eventMirrorID) }
    }
}

/// Cleans up pre-pairing placeholder `"local-user"` mirrors and their un-uploaded shadows
/// once a real CloudKit `currentMemberID` is known (pairing-sync-integrity decision 0025).
/// Without this, both partners could carry over identical `e1:<hash("local-user", UID)>`
/// record names generated before pairing and collide on shared holiday/invitation events.
enum UnsyncedLocalMigrationPolicy {
    struct Plan: Equatable {
        /// Pre-pairing `"local-user"` mirror keys to delete from local SwiftData.
        let mirrorKeysToDelete: Set<String>
        /// Un-uploaded shadow IDs tied to those `"local-user"` mirrors to delete.
        let shadowIDsToDelete: Set<String>
        /// `[oldUnsyncedKey: newOwnerSaltedKey]` for re-keying any comments created locally
        /// before pairing.
        let commentKeyRemapping: [String: String]
    }

    static func plan(
        currentMemberID: String,
        existingMirrors: [EventMirror],
        existingShadows: [LocalEventShadow],
        sourceEvents: [CalendarSourceEvent],
        defaultRecordNames: [String: String]
    ) -> Plan {
        guard let normalized = MemberIDPolicy.normalized(currentMemberID),
              normalized != MemberIDPolicy.unsyncedMemberID else {
            return Plan(mirrorKeysToDelete: [], shadowIDsToDelete: [], commentKeyRemapping: [:])
        }
        let unsyncedMirrors = existingMirrors.filter {
            $0.ownerMemberID == MemberIDPolicy.unsyncedMemberID
        }
        guard !unsyncedMirrors.isEmpty else {
            return Plan(mirrorKeysToDelete: [], shadowIDsToDelete: [], commentKeyRemapping: [:])
        }
        let unsyncedKeys = Set(unsyncedMirrors.map(\.mirrorKey))
        let shadowsToDelete = existingShadows.filter {
            $0.lastUploadedAt == nil && unsyncedKeys.contains($0.id)
        }
        let shadowIDs = Set(shadowsToDelete.map(\.id))

        let defaultByOccurrence: [String: String] = Dictionary(
            sourceEvents.compactMap { event in
                let localKey = EventMirrorKeyPolicy.makeMirrorKey(for: event)
                guard let newName = defaultRecordNames[localKey] else { return nil }
                let occurrenceKey = "\(event.calendarIdentifier)|\(event.eventIdentifier)|\(event.occurrenceEpoch)"
                return (occurrenceKey, newName)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var remapping: [String: String] = [:]
        for shadow in shadowsToDelete {
            let epoch = Int(shadow.occurrenceStartDate.timeIntervalSince1970.rounded())
            let occurrenceKey = "\(shadow.calendarIdentifier)|\(shadow.localEventIdentifier)|\(epoch)"
            if let newName = defaultByOccurrence[occurrenceKey], newName != shadow.id {
                remapping[shadow.id] = newName
            }
        }
        return Plan(
            mirrorKeysToDelete: unsyncedKeys,
            shadowIDsToDelete: shadowIDs,
            commentKeyRemapping: remapping
        )
    }
}
