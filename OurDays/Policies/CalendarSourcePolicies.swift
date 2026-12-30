import CryptoKit
import Foundation

struct CalendarDescriptor: Identifiable, Hashable {
    let id: String
    let title: String
    let colorHex: String
    let allowsContentModifications: Bool
    /// The account the calendar lives in (`EKSource.title`); with `title` it names the
    /// calendar on every device of the user (`CalendarSelectionRelayPolicy`).
    var sourceTitle: String = ""
}

enum ShareCalSmokeTestEventPolicy {
    static let title = "ShareCal E2E Smoke Test"
    static let notes = "Created by ShareCal simulator validation."

    static func draft(now: Date = .now, title: String = title) -> LocalCalendarEventDraft {
        LocalCalendarEventDraft(
            title: title,
            startDate: now.addingTimeInterval(15 * 60),
            endDate: now.addingTimeInterval(45 * 60),
            isAllDay: false,
            location: nil,
            notes: notes
        )
    }
}

enum ShareCalCalendarBootstrapPolicy {
    static let calendarTitle = "ShareCal"
    static let calendarColorHex = "#FF2D55"

    static func shouldOfferCreation(calendars: [CalendarDescriptor]) -> Bool {
        !calendars.contains { calendar in
            isShareCalCalendar(calendar) && calendar.allowsContentModifications
        }
    }

    static func selectedCalendarIDs(
        afterEnsuring calendar: CalendarDescriptor,
        currentSelection: Set<String>
    ) -> Set<String> {
        var selection = currentSelection
        selection.insert(calendar.id)
        return selection
    }

    static func isShareCalCalendar(_ calendar: CalendarDescriptor) -> Bool {
        calendar.title.compare(calendarTitle, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }
}

/// Which calendar the "+" sheet adds an event of one's own to. An invitation's event
/// always goes to the app's own calendar, where the partner's accepted copy lands too.
///
/// Only calendars the user already shares are offered: creating the event in an
/// unshared calendar would have to switch that whole calendar on for the partner.
enum InviteCalendarChoicePolicy {
    static func candidates(
        calendars: [CalendarDescriptor],
        selectedCalendarIDs: Set<String>
    ) -> [CalendarDescriptor] {
        calendars.filter { $0.allowsContentModifications && selectedCalendarIDs.contains($0.id) }
    }

    /// Last calendar the user picked, else the system's default calendar, else the
    /// app's own calendar, else the first shared one. Nil when nothing writable is
    /// shared; the caller then creates the app's own calendar as before.
    static func defaultCalendarID(
        candidates: [CalendarDescriptor],
        lastUsedCalendarID: String?,
        systemDefaultCalendarID: String?
    ) -> String? {
        let ids = Set(candidates.map(\.id))
        if let lastUsedCalendarID, ids.contains(lastUsedCalendarID) { return lastUsedCalendarID }
        if let systemDefaultCalendarID, ids.contains(systemDefaultCalendarID) { return systemDefaultCalendarID }
        if let own = candidates.first(where: ShareCalCalendarBootstrapPolicy.isShareCalCalendar) { return own.id }
        return candidates.first?.id
    }
}

struct CalendarSourceEvent: Hashable {
    let eventIdentifier: String
    let calendarIdentifier: String
    let calendarTitle: String
    let calendarColorHex: String
    let startDate: Date
    let endDate: Date
    let occurrenceStartDate: Date
    let isAllDay: Bool
    let timeZoneIdentifier: String
    let title: String
    let location: String?
    let notes: String?
    let url: URL?
    /// Part of a repeating series: its occurrences share `eventIdentifier`, so only
    /// the occurrence date tells them apart.
    var isRecurring: Bool = false
    /// `EKCalendarItem.calendarItemExternalIdentifier`: the server's identifier for the
    /// event (the iCalendar UID on iCloud and CalDAV), the same on every device of the
    /// user, unlike `eventIdentifier` and `calendarIdentifier`. Nil or empty when the
    /// calendar has none.
    var externalIdentifier: String? = nil
    /// One occurrence of a series that was changed on its own (`EKEvent.isDetached`).
    /// It shares the series' external identifier; its original date tells it apart.
    var isDetached: Bool = false

    var occurrenceEpoch: Int {
        Int(occurrenceStartDate.timeIntervalSince1970.rounded())
    }
}

struct LocalCalendarEventDraft: Equatable {
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let location: String?
    let notes: String?
}

struct CreatedCalendarEvent: Equatable {
    let eventIdentifier: String
    let calendarIdentifier: String
    let calendarTitle: String
    let calendarColorHex: String
    var externalIdentifier: String? = nil
    var occurrenceStartDate: Date? = nil
}

enum EventVisibilityRedactionPolicy {
    static func visibleFields(
        title: String,
        location: String?,
        notes: String?,
        urlString: String?,
        visibility: EventVisibility
    ) -> (title: String, location: String?, notes: String?, urlString: String?) {
        switch visibility {
        case .busyOnly:
            return ("Busy", nil, nil, nil)
        case .titleAndLocation:
            return (title, location, nil, nil)
        case .fullDetails:
            return (title, location, notes, urlString)
        case .hidden:
            return ("", nil, nil, nil)
        }
    }
}

enum CalendarAuthorizationState: Equatable {
    case notDetermined
    case denied
    case restricted
    case writeOnly
    case fullAccess
    case legacyAuthorized
    case unknown

    var canReadEvents: Bool {
        switch self {
        case .fullAccess, .legacyAuthorized:
            true
        default:
            false
        }
    }
}

/// The cross-device identity hint of an occurrence (`EventMirror.stableKey`).
///
/// Pure function of a single event (pairing-sync-integrity decision 0025): made from the
/// external identifier, plus the original occurrence date for occurrences of a series
/// (they share the identifier); a one-off event keeps its key when moved. All-day
/// occurrences use the calendar day, so a device in another time zone agrees. Hashed: the
/// partner can read the record and has no use for the raw identifier. "" when the event
/// has no external identifier.
///
/// Two calendars on one account holding the same invitation produce the same `stableKey`;
/// `OwnRecordAdoptionPolicy` pairs them by calendar title, times, color and title instead
/// of mutating the key based on which calendars happen to be visible on one device.
enum EventStableKeyPolicy {
    static let version = "s1"

    /// Stable cross-device key for a single event; empty when it has no external identifier.
    static func stableKey(
        for event: CalendarSourceEvent,
        calendar: Calendar = .current
    ) -> String {
        guard let base = base(for: event, calendar: calendar) else { return "" }
        return "\(version):\(digest(base))"
    }

    /// Legacy key written by builds before pairing-sync-integrity decision 0025 when two
    /// calendars shared an external identifier (`base + "\n" + calendarTitle`). Used only
    /// as a read-time lookup fallback so a new device still adopts those older records.
    static func legacyDisambiguatedStableKey(
        for event: CalendarSourceEvent,
        calendar: Calendar = .current
    ) -> String? {
        guard let base = base(for: event, calendar: calendar) else { return nil }
        return "\(version):\(digest("\(base)\n\(event.calendarTitle)"))"
    }

    /// `[local occurrence key: stable key]` for `events`.
    static func stableKeys(
        for events: [CalendarSourceEvent],
        calendar: Calendar = .current
    ) -> [String: String] {
        var keys: [String: String] = [:]
        for event in events {
            let localKey = EventMirrorKeyPolicy.makeMirrorKey(for: event)
            keys[localKey] = stableKey(for: event, calendar: calendar)
        }
        return keys
    }

    static func base(for event: CalendarSourceEvent, calendar: Calendar = .current) -> String? {
        guard let external = event.externalIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !external.isEmpty else {
            return nil
        }
        guard event.isRecurring || event.isDetached else { return external }
        if event.isAllDay {
            let day = calendar.dateComponents([.year, .month, .day], from: event.occurrenceStartDate)
            return "\(external)\nday:\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)"
        }
        return "\(external)\nat:\(event.occurrenceEpoch)"
    }

    fileprivate static func digest(_ material: String) -> String {
        SHA256.hash(data: Data(material.utf8))
            .prefix(16)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

enum EventMirrorKeyPolicy {
    static let maxCloudKitRecordNameBytes = 255
    static let externalOpaquePrefix = "e1:"
    static let localOpaquePrefix = "l1:"
    static let fallbackOpaquePrefix = "h1:"

    /// Whether `name` satisfies CloudKit's `CKRecord.ID.recordName` rules: non-empty
    /// printable ASCII, at most 255 UTF-8 bytes, and not starting with `_`.
    static func isValidCloudKitRecordName(_ name: String) -> Bool {
        guard !name.isEmpty,
              !name.hasPrefix("_"),
              name.utf8.count <= maxCloudKitRecordNameBytes else { return false }
        return name.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value <= 0x7E }
    }

    static func isOpaqueRecordName(_ key: String) -> Bool {
        key.hasPrefix(externalOpaquePrefix)
            || key.hasPrefix(localOpaquePrefix)
            || key.hasPrefix(fallbackOpaquePrefix)
    }

    /// Ensures any record name sent to CloudKit is safe (valid ASCII, ≤ 255 bytes, no
    /// leading underscore). Valid legacy names pass through unchanged so existing records
    /// and comments stay intact; malformed names fall back to a fixed-length `h1:` hash.
    static func sanitizedRecordName(_ candidate: String, ownerMemberID: String) -> String {
        if isValidCloudKitRecordName(candidate) { return candidate }
        let owner = MemberIDPolicy.normalized(ownerMemberID) ?? ""
        return "\(fallbackOpaquePrefix)\(EventStableKeyPolicy.digest("h1\n\(owner)\n\(candidate)"))"
    }

    /// Local occurrence key (`calendarIdentifier:eventIdentifier:occurrenceEpoch`).
    /// Used in-memory to index per-occurrence maps (`keptKeys`, `stableKeys`,
    /// `defaultRecordNames`) and for matching legacy CloudKit records; new CloudKit
    /// records use short opaque `e1:` / `l1:` record names instead
    /// (pairing-sync-integrity decision 0025).
    static func makeMirrorKey(
        calendarIdentifier: String,
        eventIdentifier: String,
        occurrenceStartDate: Date,
        fingerprint: String
    ) -> String {
        let stableEventID = eventIdentifier.isEmpty ? fingerprint : eventIdentifier
        return "\(eventPrefix(calendarIdentifier: calendarIdentifier, eventIdentifier: stableEventID))\(epoch(occurrenceStartDate))"
    }

    static func makeMirrorKey(for event: CalendarSourceEvent) -> String {
        makeMirrorKey(
            calendarIdentifier: event.calendarIdentifier,
            eventIdentifier: event.eventIdentifier,
            occurrenceStartDate: event.occurrenceStartDate,
            fingerprint: fingerprint(for: event)
        )
    }

    /// New opaque record name for a single event (pairing-sync-integrity decision 0025):
    /// - `e1:<sha256前16字节>` salted with `ownerMemberID` when the event has an external
    ///   identifier: identical on every device of this user, distinct from the partner's
    ///   copy of the same invitation, immune to one-off reschedules and calendar moves.
    /// - `l1:<sha256前16字节>` for local-only calendars without an external identifier:
    ///   fixed 35 ASCII bytes, never leaks titles/notes/identifiers.
    static func defaultRecordName(
        for event: CalendarSourceEvent,
        ownerMemberID: String,
        calendar: Calendar = .current
    ) -> String {
        let owner = MemberIDPolicy.normalized(ownerMemberID) ?? ""
        if let base = EventStableKeyPolicy.base(for: event, calendar: calendar) {
            return "\(externalOpaquePrefix)\(EventStableKeyPolicy.digest("e1\n\(owner)\n\(base)"))"
        }
        return localOpaqueRecordName(for: event, ownerMemberID: owner)
    }

    static func localOpaqueRecordName(
        for event: CalendarSourceEvent,
        ownerMemberID: String,
        disambiguator: Int = 0
    ) -> String {
        let owner = MemberIDPolicy.normalized(ownerMemberID) ?? ""
        let localEvent = event.eventIdentifier.isEmpty ? fingerprint(for: event) : event.eventIdentifier
        let suffix = disambiguator == 0 ? "" : "\n#\(disambiguator)"
        return "\(localOpaquePrefix)\(EventStableKeyPolicy.digest("l1\n\(owner)\n\(event.calendarIdentifier)\n\(localEvent)\n\(event.occurrenceEpoch)\(suffix)"))"
    }

    /// `[local occurrence key: opaque record name]` for a batch of events, guaranteed
    /// unique per local key even when two calendars share an external identifier. When
    /// `existingShadows` is provided, an occurrence that already owns the primary `e1:`
    /// record name keeps it even if a sibling calendar sorting earlier is enabled later.
    static func defaultRecordNames(
        for events: [CalendarSourceEvent],
        ownerMemberID: String,
        existingShadows: [LocalEventShadow] = [],
        calendar: Calendar = .current
    ) -> [String: String] {
        let owner = MemberIDPolicy.normalized(ownerMemberID) ?? ""
        let localKeys = events.map { makeMirrorKey(for: $0) }
        let primaries = events.map { defaultRecordName(for: $0, ownerMemberID: owner, calendar: calendar) }
        let grouped = Dictionary(grouping: events.indices, by: { primaries[$0] })
        let existingOwnerByRecordName: [String: OccurrenceID] = Dictionary(
            existingShadows.compactMap { shadow in
                guard !shadow.isTombstone, !shadow.localEventIdentifier.isEmpty else { return nil }
                return (
                    shadow.id,
                    OccurrenceID(
                        series: SeriesID(
                            calendarIdentifier: shadow.calendarIdentifier,
                            eventIdentifier: shadow.localEventIdentifier
                        ),
                        epoch: epoch(shadow.occurrenceStartDate)
                    )
                )
            },
            uniquingKeysWith: { first, _ in first }
        )

        var assigned: [String: String] = [:]
        var usedNames: Set<String> = []
        for primary in grouped.keys.sorted() {
            let existingOwner = existingOwnerByRecordName[primary]
            let indexes = (grouped[primary] ?? []).sorted { lhs, rhs in
                let a = events[lhs]
                let b = events[rhs]
                let aOwnsPrimary = existingOwner == OccurrenceID(event: a)
                let bOwnsPrimary = existingOwner == OccurrenceID(event: b)
                if aOwnsPrimary != bOwnsPrimary { return aOwnsPrimary }
                return (a.calendarTitle, a.calendarIdentifier, a.eventIdentifier, a.occurrenceEpoch, localKeys[lhs])
                    < (b.calendarTitle, b.calendarIdentifier, b.eventIdentifier, b.occurrenceEpoch, localKeys[rhs])
            }
            for (position, index) in indexes.enumerated() {
                let localKey = localKeys[index]
                guard assigned[localKey] == nil else { continue }
                var candidate = position == 0
                    ? primary
                    : localOpaqueRecordName(for: events[index], ownerMemberID: owner)
                var disambiguator = 1
                while !usedNames.insert(candidate).inserted {
                    candidate = localOpaqueRecordName(
                        for: events[index],
                        ownerMemberID: owner,
                        disambiguator: disambiguator
                    )
                    disambiguator += 1
                }
                assigned[localKey] = candidate
            }
        }
        return assigned
    }

    /// The key every event gets: its kept key (existing shadow or adopted cloud record),
    /// or its new opaque record name (`defaultRecordNames` / `defaultRecordName`).
    static func mirrorKey(
        for event: CalendarSourceEvent,
        ownerMemberID: String,
        keptKeys: [String: String],
        defaultRecordNames: [String: String]? = nil,
        calendar: Calendar = .current
    ) -> String {
        let local = makeMirrorKey(for: event)
        let candidate = keptKeys[local]
            ?? defaultRecordNames?[local]
            ?? defaultRecordName(for: event, ownerMemberID: ownerMemberID, calendar: calendar)
        return sanitizedRecordName(candidate, ownerMemberID: ownerMemberID)
    }

    /// Legacy key lookup when no owner-salted opaque defaults are in play (unit tests for
    /// rescheduled-event name books).
    static func mirrorKey(for event: CalendarSourceEvent, keptKeys: [String: String]) -> String {
        let key = makeMirrorKey(for: event)
        return keptKeys[key] ?? key
    }

    /// The record name is an occurrence's identity: comments hang on it. It is derived
    /// from EventKit only the first time. Afterwards the local shadows (and own mirrors)
    /// are the name book: each remembers its record name and which occurrence it stands
    /// for now. Whatever moves the occurrence date would otherwise mint a new name (a new
    /// record for the partner, the comments left behind on the old one):
    ///
    /// - a one-off event moved to another time (its occurrence date is its start date);
    /// - a whole repeating series moved (every occurrence date shifts);
    /// - "all future events" moved, which EventKit turns into a new series with a new
    ///   event identifier for the later half.
    ///
    /// Returns `[local occurrence key: key it keeps]`, only for events whose name differs
    /// from its default (`defaultRecordNames[localKey] ?? localKey`). Three steps, each
    /// only for events whose default key is not live already:
    ///
    /// 1. Name book: a live entry recorded for exactly this calendar, event and
    ///    occurrence date keeps its name.
    /// 2. Moved: within one event identifier, occurrences that appeared pair with the
    ///    entries that disappeared. A one-off pairs with its single entry at any distance;
    ///    a series pairs nearest to nearest, closer than the series' own spacing, so a
    ///    deleted occurrence is never mistaken for a moved one.
    /// 3. Split (`matchesMovedSeries` only): a series seen for the first time pairs the
    ///    same way with the disappeared entries of one other series in its calendar that
    ///    has the same title, location, notes and URL.
    ///
    /// A kept key is never one a current event derives for itself, and never shared, so
    /// keys stay unique. Anything ambiguous gets its own key, as before.
    ///
    /// `matchesMovedSeries` is off where only a slice of the calendar is known (the
    /// calendar tab's visible week): entries outside the slice would look disappeared.
    static func keptKeysForRescheduledEvents(
        _ events: [CalendarSourceEvent],
        existingShadows: [LocalEventShadow],
        existingMirrors: [EventMirror],
        defaultRecordNames: [String: String]? = nil,
        matchesMovedSeries: Bool = true
    ) -> [String: String] {
        let localKeys = events.map { makeMirrorKey(for: $0) }
        let derivedKeys = localKeys.map { defaultRecordNames?[$0] ?? $0 }
        let derivedKeySet = Set(derivedKeys)
        let entries = nameBook(existingShadows: existingShadows, existingMirrors: existingMirrors)
        var liveKeys = Set(existingShadows.filter { !$0.isTombstone }.map(\.id))
        liveKeys.formUnion(existingMirrors.filter { $0.deletedAt == nil || $0.isWithdrawn }.map(\.mirrorKey))
        let currentOccurrences = Set(events.map { OccurrenceID(event: $0) })
        let eventIndexesBySeries = Dictionary(grouping: events.indices, by: { SeriesID(event: events[$0]) })

        // Entries a moved event may take: not the default key of any current event.
        var freeEntries = entries.filter { !derivedKeySet.contains($0.key) }
        let allEntriesByOccurrence = Dictionary(grouping: entries, by: \.occurrence)
        let ownedLiveKeysBySeries = Dictionary(grouping: entries, by: \.occurrence.series)
            .mapValues { Set($0.map(\.key)) }
        // Confirmed tombstone shadows for an exact (calendar, event, occurrenceEpoch): used
        // only in Step 1 so unhiding or undoing a deletion revives the original record name
        // (including legacy `cal:ev:epoch` / `mac:` names) without breaking comments.
        let confirmedTombstonesByOccurrence = Dictionary(
            grouping: existingShadows.filter {
                $0.isTombstone
                    && $0.lastUploadedAt != nil
                    && !$0.localEventIdentifier.isEmpty
                    && isValidCloudKitRecordName($0.id)
                    && !liveKeys.contains($0.id)
                    && !derivedKeySet.contains($0.id)
            },
            by: {
                OccurrenceID(
                    series: SeriesID(
                        calendarIdentifier: $0.calendarIdentifier,
                        eventIdentifier: $0.localEventIdentifier
                    ),
                    epoch: epoch($0.occurrenceStartDate)
                )
            }
        )
        var kept: [String: String] = [:]
        var pending: [Int] = []

        // 1. Name book: check exact occurrence bindings BEFORE skipping on `liveKeys`,
        // because an `e1:` default name may be live for a different calendar's copy while
        // this occurrence's shadow already holds an adopted `l1:` or legacy record name.
        var claimedKeys = Set<String>()
        for index in events.indices {
            let event = events[index]
            guard !event.eventIdentifier.isEmpty else { continue }
            let occurrence = OccurrenceID(event: event)
            if let matches = allEntriesByOccurrence[occurrence] {
                if matches.contains(where: { $0.key == derivedKeys[index] }) {
                    continue
                }
                let freeMatches = matches.filter { !derivedKeySet.contains($0.key) && !claimedKeys.contains($0.key) }
                if freeMatches.count == 1 {
                    kept[localKeys[index]] = freeMatches[0].key
                    claimedKeys.insert(freeMatches[0].key)
                }
                continue
            }
            if let tombstones = confirmedTombstonesByOccurrence[occurrence] {
                let uniqueIDs = Set(tombstones.map(\.id)).subtracting(claimedKeys)
                if uniqueIDs.count == 1, let revived = uniqueIDs.first {
                    kept[localKeys[index]] = revived
                    claimedKeys.insert(revived)
                    continue
                }
            }
            let derived = derivedKeys[index]
            let derivedIsLiveForThisEvent: Bool
            if isOpaqueRecordName(derived) {
                derivedIsLiveForThisEvent = ownedLiveKeysBySeries[occurrence.series]?.contains(derived) == true
            } else {
                derivedIsLiveForThisEvent = liveKeys.contains(derived)
            }
            guard !derivedIsLiveForThisEvent else { continue }
            pending.append(index)
        }
        // What is left disappeared: no current event stands where the entry was recorded.
        freeEntries.removeAll { claimedKeys.contains($0.key) || currentOccurrences.contains($0.occurrence) }

        // 2. Moved within the same event identifier.
        let pendingBySeries = Dictionary(grouping: pending, by: { SeriesID(event: events[$0]) })
        var unmatched: [Int] = []
        for series in pendingBySeries.keys.sorted() {
            let indexes = pendingBySeries[series] ?? []
            let seriesIndexes = eventIndexesBySeries[series] ?? []
            let candidates = freeEntries.filter { $0.occurrence.series == series }
            let isSeries = seriesIndexes.count > 1 || seriesIndexes.contains { events[$0].isRecurring }
            guard isSeries else {
                if candidates.count == 1, let index = indexes.first {
                    kept[localKeys[index]] = candidates[0].key
                    claimedKeys.insert(candidates[0].key)
                }
                continue
            }
            guard matchesMovedSeries else { continue }
            let pairs = nearestPairs(
                indexes.map { events[$0] },
                candidates,
                closerThan: spacing(of: seriesIndexes.map { events[$0].occurrenceEpoch }, or: candidates.map(\.occurrence.epoch))
            )
            var matchedEpochs = Set<Int>()
            for (event, entry) in pairs {
                kept[makeMirrorKey(for: event)] = entry.key
                claimedKeys.insert(entry.key)
                matchedEpochs.insert(event.occurrenceEpoch)
            }
            unmatched.append(contentsOf: indexes.filter { !matchedEpochs.contains(events[$0].occurrenceEpoch) })
        }
        guard matchesMovedSeries, !unmatched.isEmpty else { return kept }
        freeEntries.removeAll { claimedKeys.contains($0.key) }

        // 3. Split: a series nothing in the name book knows yet.
        let knownSeries = Set(entries.map(\.occurrence.series))
        let unmatchedBySeries = Dictionary(grouping: unmatched, by: { SeriesID(event: events[$0]) })
        for series in unmatchedBySeries.keys.sorted() where !knownSeries.contains(series) {
            let seriesIndexes = eventIndexesBySeries[series] ?? []
            let indexesByContent = Dictionary(grouping: unmatchedBySeries[series] ?? [], by: { content(for: events[$0]) })
            for sharedContent in indexesByContent.keys.sorted() {
                let candidates = freeEntries.filter { entry in
                    entry.content == sharedContent
                        && entry.occurrence.series.calendarIdentifier == series.calendarIdentifier
                        && entry.occurrence.series != series
                }
                // Two old series with this content: no way to tell which one this continues.
                guard Set(candidates.map(\.occurrence.series)).count == 1 else { continue }
                let pairs = nearestPairs(
                    (indexesByContent[sharedContent] ?? []).map { events[$0] },
                    candidates,
                    closerThan: spacing(of: seriesIndexes.map { events[$0].occurrenceEpoch }, or: candidates.map(\.occurrence.epoch))
                )
                for (event, entry) in pairs {
                    kept[makeMirrorKey(for: event)] = entry.key
                    claimedKeys.insert(entry.key)
                }
                freeEntries.removeAll { claimedKeys.contains($0.key) }
            }
        }
        return kept
    }

    // MARK: Name book

    private struct SeriesID: Hashable, Comparable {
        let calendarIdentifier: String
        let eventIdentifier: String

        init(calendarIdentifier: String, eventIdentifier: String) {
            self.calendarIdentifier = calendarIdentifier
            self.eventIdentifier = eventIdentifier
        }

        init(event: CalendarSourceEvent) {
            self.init(calendarIdentifier: event.calendarIdentifier, eventIdentifier: event.eventIdentifier)
        }

        static func < (lhs: SeriesID, rhs: SeriesID) -> Bool {
            (lhs.calendarIdentifier, lhs.eventIdentifier) < (rhs.calendarIdentifier, rhs.eventIdentifier)
        }
    }

    private struct OccurrenceID: Hashable {
        let series: SeriesID
        let epoch: Int

        init(series: SeriesID, epoch: Int) {
            self.series = series
            self.epoch = epoch
        }

        init(event: CalendarSourceEvent) {
            self.init(series: SeriesID(event: event), epoch: event.occurrenceEpoch)
        }
    }

    /// One live record this device knows: its name, the occurrence it stands for now, and
    /// the content it was last uploaded with, when that is known.
    private struct NameBookEntry {
        let key: String
        let occurrence: OccurrenceID
        let content: String?
    }

    /// Live shadows first: they record the event identifier the occurrence has now. An own
    /// mirror without a shadow (the cloud copies on a reinstall's first sync) only has the
    /// identifier its key was first derived from. A record withdrawn with its calendar still
    /// counts: events are only looked up here once that calendar is shared again.
    private static func nameBook(existingShadows: [LocalEventShadow], existingMirrors: [EventMirror]) -> [NameBookEntry] {
        var entryByKey: [String: NameBookEntry] = [:]
        let withdrawnKeys = Set(existingMirrors.filter(\.isWithdrawn).map(\.mirrorKey))
        for shadow in existingShadows
        where (!shadow.isTombstone || withdrawnKeys.contains(shadow.id))
            && !shadow.localEventIdentifier.isEmpty
            && isValidCloudKitRecordName(shadow.id) {
            entryByKey[shadow.id] = NameBookEntry(
                key: shadow.id,
                occurrence: OccurrenceID(
                    series: SeriesID(
                        calendarIdentifier: shadow.calendarIdentifier,
                        eventIdentifier: shadow.localEventIdentifier
                    ),
                    epoch: epoch(shadow.occurrenceStartDate)
                ),
                content: content(
                    ofFingerprint: shadow.fingerprint,
                    eventIdentifier: shadow.localEventIdentifier,
                    calendarIdentifier: shadow.calendarIdentifier
                )
            )
        }
        for mirror in existingMirrors
        where (mirror.deletedAt == nil || mirror.isWithdrawn)
            && entryByKey[mirror.mirrorKey] == nil
            && isValidCloudKitRecordName(mirror.mirrorKey) {
            let key = mirror.mirrorKey
            // Legacy records started on a Mac before pairing-sync-integrity decision 0025
            // carry a "mac:" prefix ahead of "<sourceCalendarID>:<eventID>:<epoch>".
            let unprefixed = key.hasPrefix(OwnRecordAdoptionPolicy.macRecordPrefix)
                ? String(key.dropFirst(OwnRecordAdoptionPolicy.macRecordPrefix.count))
                : key
            let head = "\(mirror.sourceCalendarID):"
            guard unprefixed.hasPrefix(head),
                  let separator = unprefixed.lastIndex(of: ":"),
                  Int(unprefixed[unprefixed.index(after: separator)...]) != nil else { continue }
            let eventIdentifier = String(
                unprefixed.dropFirst(head.count).dropLast(unprefixed.distance(from: separator, to: unprefixed.endIndex))
            )
            guard !eventIdentifier.isEmpty else { continue }
            entryByKey[key] = NameBookEntry(
                key: key,
                occurrence: OccurrenceID(
                    series: SeriesID(calendarIdentifier: mirror.sourceCalendarID, eventIdentifier: eventIdentifier),
                    epoch: epoch(mirror.occurrenceStartDate)
                ),
                // Only a full-details copy still says what the event said.
                content: mirror.visibility == .fullDetails
                    ? [mirror.title, mirror.location ?? "", mirror.notes ?? "", mirror.urlString ?? ""].joined(separator: "|")
                    : nil
            )
        }
        return entryByKey.keys.sorted().compactMap { entryByKey[$0] }
    }

    /// The smallest gap between a series' occurrences: a move is recognised below it.
    /// With a single current occurrence, the gap of the disappeared ones; else a day.
    private static func spacing(of epochs: [Int], or fallbackEpochs: [Int]) -> Int {
        smallestGap(epochs) ?? smallestGap(fallbackEpochs) ?? 24 * 60 * 60
    }

    private static func smallestGap(_ epochs: [Int]) -> Int? {
        let sorted = Set(epochs).sorted()
        return zip(sorted.dropFirst(), sorted).map { $0 - $1 }.min()
    }

    /// Pairs each appeared occurrence with the disappeared entry nearest in time, when the
    /// entry's nearest occurrence is that one too and they are less than `limit` apart.
    private static func nearestPairs(
        _ events: [CalendarSourceEvent],
        _ entries: [NameBookEntry],
        closerThan limit: Int
    ) -> [(CalendarSourceEvent, NameBookEntry)] {
        let eventByEpoch = Dictionary(events.map { ($0.occurrenceEpoch, $0) }, uniquingKeysWith: { first, _ in first })
        // Two entries recorded at one date: no way to tell which is the occurrence's.
        let entryByEpoch = Dictionary(grouping: entries, by: \.occurrence.epoch)
            .compactMapValues { $0.count == 1 ? $0[0] : nil }
        let eventEpochs = eventByEpoch.keys.sorted()
        let entryEpochs = entryByEpoch.keys.sorted()
        var pairs: [(CalendarSourceEvent, NameBookEntry)] = []
        for eventEpoch in eventEpochs {
            guard let entryEpoch = nearest(to: eventEpoch, in: entryEpochs),
                  nearest(to: entryEpoch, in: eventEpochs) == eventEpoch,
                  abs(entryEpoch - eventEpoch) < limit,
                  let event = eventByEpoch[eventEpoch],
                  let entry = entryByEpoch[entryEpoch] else { continue }
            pairs.append((event, entry))
        }
        return pairs
    }

    /// The value of the sorted `values` closest to `target`; the earlier one on a tie.
    private static func nearest(to target: Int, in values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        var low = 0
        var high = values.count
        while low < high {
            let middle = (low + high) / 2
            if values[middle] < target { low = middle + 1 } else { high = middle }
        }
        if low == 0 { return values[0] }
        if low == values.count { return values[values.count - 1] }
        return target - values[low - 1] <= values[low] - target ? values[low - 1] : values[low]
    }

    private static func epoch(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970.rounded())
    }

    private static func eventPrefix(calendarIdentifier: String, eventIdentifier: String) -> String {
        "\(calendarIdentifier):\(eventIdentifier):"
    }

    static func fingerprint(for event: CalendarSourceEvent) -> String {
        [
            event.eventIdentifier,
            event.calendarIdentifier,
            "\(Int(event.startDate.timeIntervalSince1970.rounded()))",
            "\(Int(event.endDate.timeIntervalSince1970.rounded()))",
            content(for: event)
        ].joined(separator: "|")
    }

    /// What the event says, apart from when and which event it is: the tail of its
    /// fingerprint.
    static func content(for event: CalendarSourceEvent) -> String {
        [
            event.title,
            event.location ?? "",
            event.notes ?? "",
            event.url?.absoluteString ?? ""
        ].joined(separator: "|")
    }

    /// The content part of a stored fingerprint (`content(for:)` of the event it was made
    /// from); nil when the fingerprint is not in that form.
    static func content(ofFingerprint fingerprint: String, eventIdentifier: String, calendarIdentifier: String) -> String? {
        let head = "\(eventIdentifier)|\(calendarIdentifier)|"
        guard fingerprint.hasPrefix(head) else { return nil }
        let parts = fingerprint.dropFirst(head.count).split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, Int(parts[0]) != nil, Int(parts[1]) != nil else { return nil }
        return String(parts[2])
    }
}
