import Foundation

/// A calendar named the way every device of one Apple ID can recognize it. EventKit's
/// `calendarIdentifier` is only valid on the device that read it; the account it lives in
/// (the `EKSource` title: "iCloud", a Google address, an Exchange account) plus its own
/// title is the same on the iPhone and the Mac.
struct CalendarReference: Codable, Hashable, Comparable {
    let sourceTitle: String
    let title: String

    static func < (lhs: CalendarReference, rhs: CalendarReference) -> Bool {
        (lhs.sourceTitle, lhs.title) < (rhs.sourceTitle, rhs.title)
    }
}

/// The settings that follow the user from one of their devices to another, kept in a
/// private zone the partner can't read (pairing-sync-integrity decision 0013). Each part
/// carries the time it was last changed by a person, so the newer edit wins part by part.
struct OwnRelayedSettings: Codable, Equatable {
    struct PartnerNote: Codable, Equatable {
        /// The partner this note and avatar belong to; ignored once paired with someone else.
        let partnerID: String
        let noteName: String
        let avatarOverride: MemberAvatar?
        let updatedAt: Date
    }

    struct Calendars: Codable, Equatable {
        /// Sorted, so equal selections encode to equal bytes.
        let references: [CalendarReference]
        let updatedAt: Date
    }

    struct Value: Codable, Equatable {
        let rawValue: String
        let updatedAt: Date
    }

    /// The day the pairing with `partnerID` began, as the device that saw it begin
    /// recorded it (a date recovered from the share root is never relayed).
    struct Pairing: Codable, Equatable {
        let partnerID: String
        let date: Date
        /// The last time a device of mine saw this pairing still in place after an
        /// unpair was recorded (pairing-sync-integrity decision 0021). A clear stamped by one device while
        /// another stays paired to the same person doesn't end the pairing.
        var confirmedAt: Date? = nil
    }

    /// What my partner sees of my zone (calendar-ux-fixes decision 0008). Turning it off is
    /// an edit too. Following never carries a fixed zone, whatever was read.
    struct OwnZone: Codable, Equatable {
        let followsDevice: Bool
        let pinnedIdentifier: String?
        /// The partner this was set for; it applies to nobody else.
        let partnerID: String?
        let updatedAt: Date

        var mode: OwnZoneReportPolicy.Mode {
            .init(followsDevice: followsDevice, pinnedIdentifier: pinnedIdentifier)
        }

        init(mode: OwnZoneReportPolicy.Mode, partnerID: String?, updatedAt: Date) {
            followsDevice = mode.followsDevice
            pinnedIdentifier = mode.pinnedIdentifier
            self.partnerID = MemberIDPolicy.normalized(partnerID)
            self.updatedAt = updatedAt
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Only development builds wrote it without `followsDevice`: rather report too little.
            self.init(
                mode: .init(
                    followsDevice: try values.decodeIfPresent(Bool.self, forKey: .followsDevice) ?? false,
                    pinnedIdentifier: try values.decodeIfPresent(String.self, forKey: .pinnedIdentifier)
                ),
                partnerID: try values.decodeIfPresent(String.self, forKey: .partnerID),
                updatedAt: try values.decode(Date.self, forKey: .updatedAt)
            )
        }
    }

    var partnerNote: PartnerNote?
    var calendars: Calendars?
    var defaultVisibility: Value?
    var language: Value?
    /// When the 动态 tab was last opened on any device; the later one wins.
    var lastSeenActivityAt: Date?
    var pairing: Pairing?
    /// When one of my devices last unpaired or switched partner; a pairing that began
    /// before that day is over and no longer relayed. The later one wins.
    var pairingClearedAt: Date?
    /// When a Mac of mine last uploaded its own events; the later one wins. Tells the
    /// iPhone to look for a record the Mac already made before starting one of its own
    /// (`OwnEventUploadPolicy`).
    var macUploadsOwnEventsAt: Date?
    var ownZone: OwnZone?

    static let empty = OwnRelayedSettings()
}

/// What this device has acted on of the calendar selection my devices share.
struct AppliedCalendarSelection: Codable, Equatable {
    /// Their calendar was here at a sync, or a person moved its switch here.
    var references: Set<CalendarReference>
    /// The edit time of the selection this device last left in the cloud.
    let updatedAt: Date
}

enum OwnSettingsRelayClock {
    /// Edit times are kept to whole seconds so a stored copy compares equal to the
    /// device's own after a round trip, and an unchanged record is never written again
    /// (every write pushes the user's other devices).
    static func stamp(_ date: Date = .now) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

enum OwnSettingsRelayMergePolicy {
    /// Part by part, the newer edit wins; on a tie the cloud copy is kept, so two devices
    /// holding the same settings never write each other back.
    static func merge(
        local: OwnRelayedSettings,
        cloud: OwnRelayedSettings?,
        calendar: Calendar = .current
    ) -> OwnRelayedSettings {
        guard let cloud else { return local }
        let clearedAt = [local.pairingClearedAt, cloud.pairingClearedAt].compactMap { $0 }.max()
        return OwnRelayedSettings(
            partnerNote: newer(local.partnerNote, cloud.partnerNote, \.updatedAt),
            calendars: newer(local.calendars, cloud.calendars, \.updatedAt),
            defaultVisibility: newer(local.defaultVisibility, cloud.defaultVisibility, \.updatedAt),
            language: newer(local.language, cloud.language, \.updatedAt),
            lastSeenActivityAt: [local.lastSeenActivityAt, cloud.lastSeenActivityAt].compactMap { $0 }.max(),
            pairing: PairingDateRelayPolicy.merge(
                local.pairing,
                cloud.pairing,
                clearedAt: clearedAt,
                calendar: calendar
            ),
            pairingClearedAt: clearedAt,
            macUploadsOwnEventsAt: [local.macUploadsOwnEventsAt, cloud.macUploadsOwnEventsAt].compactMap { $0 }.max(),
            ownZone: newer(local.ownZone, cloud.ownZone, \.updatedAt)
        )
    }

    /// Only a merge that differs from what the cloud holds is written.
    static func needsUpload(merged: OwnRelayedSettings, cloud: OwnRelayedSettings?) -> Bool {
        merged != (cloud ?? .empty)
    }

    private static func newer<T>(_ local: T?, _ cloud: T?, _ time: KeyPath<T, Date>) -> T? {
        guard let local else { return cloud }
        guard let cloud else { return local }
        return local[keyPath: time] > cloud[keyPath: time] ? local : cloud
    }
}

/// Moves the calendar selection between devices. A device keeps choosing by its own
/// calendar IDs; what travels is the set of references. A reference is only matched when
/// exactly one calendar here has that account and title: two calendars of the same name
/// in one account are skipped instead of guessed.
enum CalendarSelectionRelayPolicy {
    static func reference(for calendar: CalendarDescriptor) -> CalendarReference? {
        let source = calendar.sourceTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = calendar.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !title.isEmpty else { return nil }
        return CalendarReference(sourceTitle: source, title: title)
    }

    /// Calendars on this device that a reference names unambiguously.
    static func uniqueCalendars(_ calendars: [CalendarDescriptor]) -> [CalendarReference: CalendarDescriptor] {
        var groups: [CalendarReference: [CalendarDescriptor]] = [:]
        for calendar in calendars {
            guard let reference = reference(for: calendar) else { continue }
            groups[reference, default: []].append(calendar)
        }
        return groups.compactMapValues { $0.count == 1 ? $0[0] : nil }
    }

    /// The selection to share with my other devices: what they chose among calendars this
    /// device can't see is kept; for the ones it can see, and the ones unchecked here before
    /// they were deleted, this device's choice counts.
    static func references(
        relayed: Set<CalendarReference>,
        localSelection: Set<String>,
        calendars: [CalendarDescriptor],
        unchecked: Set<UncheckedCalendar> = []
    ) -> Set<CalendarReference> {
        let unique = uniqueCalendars(calendars)
        let decidedHere = Set(unique.keys).union(unchecked.compactMap(\.reference))
        let selectedHere = unique.filter { localSelection.contains($0.value.id) }.keys
        return relayed.subtracting(decidedHere).union(selectedHere)
    }

    /// This device's calendar IDs for a relayed selection.
    static func localIDs(for references: Set<CalendarReference>, calendars: [CalendarDescriptor]) -> Set<String> {
        let unique = uniqueCalendars(calendars)
        return Set(references.compactMap { unique[$0]?.id })
    }

    /// The calendars here that another device of mine checked and this device hasn't acted on.
    /// The selection reaches it within seconds, a new calendar only when iCloud Calendar
    /// brings it, minutes later (pairing-sync-integrity decision 0028).
    static func arrivedIDs(
        relayed: OwnRelayedSettings.Calendars,
        applied: AppliedCalendarSelection,
        calendars: [CalendarDescriptor]
    ) -> Set<String> {
        // Two devices saving at once can put an older copy back over this device's edit.
        guard relayed.updatedAt >= applied.updatedAt else { return [] }
        return localIDs(for: Set(relayed.references).subtracting(applied.references), calendars: calendars)
    }

    /// What this device has acted on once the cloud holds `relayed`. A calendar that was here
    /// and is gone stays in: a new one of the same name isn't shared until a person checks it.
    /// A reference leaves with the shared selection, so that checking it again elsewhere is
    /// news, but not before the cloud holds this device's own last edit (`editedAt`).
    ///
    /// `previous` is nil after an update from a version that didn't keep this. Only what came
    /// from another device (`adoptedReferences`) can still be on its way then.
    static func applied(
        relayed: OwnRelayedSettings.Calendars,
        previous: AppliedCalendarSelection?,
        adoptedReferences: Set<CalendarReference>,
        editedAt: Date?,
        calendars: [CalendarDescriptor]
    ) -> AppliedCalendarSelection {
        let references = Set(relayed.references)
        var applied = previous?.references ?? references.subtracting(adoptedReferences)
        applied.formUnion(references.intersection(uniqueCalendars(calendars).keys))
        if relayed.updatedAt >= editedAt ?? .distantPast { applied.formIntersection(references) }
        return AppliedCalendarSelection(
            references: applied,
            updatedAt: max(relayed.updatedAt, previous?.updatedAt ?? .distantPast)
        )
    }

    /// Chosen on another device but not available here, for the hint under the list.
    static func unavailable(_ references: Set<CalendarReference>, calendars: [CalendarDescriptor]) -> [CalendarReference] {
        let unique = uniqueCalendars(calendars)
        return references.filter { unique[$0] == nil }.sorted()
    }
}

/// A calendar unchecked on this device whose events the cloud may still hold. The calendar
/// itself can be deleted before the next sync, and one that is gone looks the same whether it
/// was unchecked or only its account was removed (pairing-sync-integrity decision 0027).
struct UncheckedCalendar: Codable, Hashable {
    let id: String
    /// What my other devices call it; nil when no reference can name it.
    let reference: CalendarReference?

    init(id: String, calendars: [CalendarDescriptor]) {
        self.id = id
        reference = CalendarSelectionRelayPolicy.uniqueCalendars(calendars).first { $0.value.id == id }?.key
    }
}

enum UncheckedCalendarPolicy {
    /// What is left to remember once a newer selection from another device was taken: one
    /// that still has the calendar overrules the unchecking, as it does for a calendar that
    /// is still here.
    static func remaining(
        _ unchecked: Set<UncheckedCalendar>,
        afterAdopting references: Set<CalendarReference>
    ) -> Set<UncheckedCalendar> {
        unchecked.filter { $0.reference.map { !references.contains($0) } ?? true }
    }

    /// The ones a sync has dealt with once its withdrawal went through: it didn't share them,
    /// and the selection it relayed no longer names them (one unchecked while the sync ran
    /// may still be in there). A name another calendar here has taken over says nothing.
    static func settled(
        _ unchecked: Set<UncheckedCalendar>,
        sharedCalendarIDs: Set<String>,
        relayedReferences: Set<CalendarReference>,
        calendars: [CalendarDescriptor]
    ) -> Set<UncheckedCalendar> {
        let unique = CalendarSelectionRelayPolicy.uniqueCalendars(calendars)
        return unchecked.filter { calendar in
            guard !sharedCalendarIDs.contains(calendar.id) else { return false }
            guard let reference = calendar.reference, relayedReferences.contains(reference) else { return true }
            return unique[reference].map { $0.id != calendar.id } ?? false
        }
    }
}

/// What a relayed copy changes on this device. A part is taken only when it is newer than
/// this device's own edit (or this device never edited it).
enum OwnSettingsRelayAdoptionPolicy {
    static func shouldAdopt(relayedAt: Date, localAt: Date?) -> Bool {
        guard let localAt else { return true }
        return relayedAt > localAt
    }

    /// The merge keeps the cloud copy on a tie, so a different setting from the same second
    /// is taken here as well; two devices that each kept their own would rewrite the zone
    /// my partner sees in turns.
    static func adoptsOwnZone(relayed: OwnRelayedSettings.OwnZone, local: OwnRelayedSettings.OwnZone?) -> Bool {
        guard let local else { return true }
        return relayed.updatedAt > local.updatedAt || (relayed.updatedAt == local.updatedAt && relayed != local)
    }

    /// A note for the current partner means the user already went through the note and
    /// pairing-safety prompts on another device.
    static func adoptsPartnerNote(_ note: OwnRelayedSettings.PartnerNote, currentPartnerID: String?) -> Bool {
        guard let currentPartnerID = MemberIDPolicy.normalized(currentPartnerID) else { return false }
        return MemberIDPolicy.normalized(note.partnerID) == currentPartnerID
    }

    /// A relayed selection that matches nothing here leaves this device's own selection
    /// alone, so the app still has a calendar to show (e.g. the iPhone only shares its
    /// "On My iPhone" ShareCal calendar), except for calendars the previous relayed copy had
    /// and this one doesn't: those were unchecked, and unchecking takes events back from the
    /// partner (pairing-sync-integrity decision 0026).
    ///
    /// Checked calendars here that no reference can name (two of one title in one account)
    /// stay checked: the relayed copy says nothing about them.
    static func calendarSelection(
        relayed: OwnRelayedSettings.Calendars,
        calendars: [CalendarDescriptor],
        localSelection: Set<String> = [],
        previousReferences: Set<CalendarReference> = []
    ) -> Set<String>? {
        let references = Set(relayed.references)
        let ids = CalendarSelectionRelayPolicy.localIDs(for: references, calendars: calendars)
        guard !ids.isEmpty else {
            let unchecked = CalendarSelectionRelayPolicy.localIDs(
                for: previousReferences.subtracting(references),
                calendars: calendars
            ).intersection(localSelection)
            return unchecked.isEmpty ? nil : localSelection.subtracting(unchecked)
        }
        let named = Set(CalendarSelectionRelayPolicy.uniqueCalendars(calendars).values.map(\.id))
        let unnamed = Set(calendars.map(\.id)).subtracting(named)
        return ids.union(localSelection.intersection(unnamed))
    }
}

/// The pairing day follows the user to their other devices (pairing-sync-integrity decision 0014). A device
/// that joins later can't know it: the first sync there would count from today, and the
/// share root's creation date (used after a reinstall) is the day the invitation was
/// made, which can be days before the partner accepted.
enum PairingDateRelayPolicy {
    /// Same partner: the earliest day any device saw wins, because a device that joined
    /// later records the day it first synced. Different partners: the newer pairing.
    /// A pairing that began before the last unpair is dropped.
    static func merge(
        _ local: OwnRelayedSettings.Pairing?,
        _ cloud: OwnRelayedSettings.Pairing?,
        clearedAt: Date?,
        calendar: Calendar = .current
    ) -> OwnRelayedSettings.Pairing? {
        let live = [local, cloud].compactMap { $0 }.filter { isLive($0, clearedAt: clearedAt, calendar: calendar) }
        guard let first = live.first else { return nil }
        guard live.count == 2 else { return first }
        let (a, b) = (live[0], live[1])
        if MemberIDPolicy.normalized(a.partnerID) == MemberIDPolicy.normalized(b.partnerID) {
            let earliest = a.date <= b.date ? a : b
            let confirmedAt = [a.confirmedAt, b.confirmedAt].compactMap { $0 }.max()
            return OwnRelayedSettings.Pairing(partnerID: earliest.partnerID, date: earliest.date, confirmedAt: confirmedAt)
        }
        return a.date >= b.date ? a : b
    }

    /// A pairing is over once an unpair was recorded after it began, unless a device
    /// confirmed it still in place since then (pairing-sync-integrity decision 0021).
    static func isLive(_ pairing: OwnRelayedSettings.Pairing, clearedAt: Date?, calendar: Calendar = .current) -> Bool {
        guard let clearedAt else { return true }
        if let confirmedAt = pairing.confirmedAt, confirmedAt >= clearedAt { return true }
        return pairing.date >= calendar.startOfDay(for: clearedAt)
    }

    /// When a sync finds the partner unchanged (the same person before and after it
    /// resolved the shares) while an unpair is on record that would end this device's
    /// own pairing, that unpair didn't happen to this pairing: confirm it, once.
    static func confirmation(
        previousPartnerID: String?,
        resolvedPartnerID: String?,
        hasConflict: Bool,
        pairingDate: Date?,
        pairingDateIsRecovered: Bool,
        clearedAt: Date?,
        confirmedAt: Date?,
        now: Date,
        calendar: Calendar = .current
    ) -> Date? {
        guard !hasConflict,
              let previous = MemberIDPolicy.normalized(previousPartnerID),
              MemberIDPolicy.normalized(resolvedPartnerID) == previous,
              let pairingDate, !pairingDateIsRecovered,
              let clearedAt else { return nil }
        let pairing = OwnRelayedSettings.Pairing(partnerID: previous, date: pairingDate, confirmedAt: confirmedAt)
        guard !isLive(pairing, clearedAt: clearedAt, calendar: calendar) else { return nil }
        return OwnSettingsRelayClock.stamp(max(now, clearedAt))
    }

    /// Whether this device takes the relayed day: only for the current partner, and
    /// only over a day this device didn't see itself (none, recovered from the share
    /// root, or from before the last unpair) or a later one.
    static func adoptsPairingDate(
        _ relayed: OwnRelayedSettings.Pairing,
        currentPartnerID: String?,
        localDate: Date?,
        localDateIsRecovered: Bool,
        clearedAt: Date?,
        calendar: Calendar = .current
    ) -> Bool {
        guard let currentPartnerID = MemberIDPolicy.normalized(currentPartnerID),
              MemberIDPolicy.normalized(relayed.partnerID) == currentPartnerID,
              isLive(relayed, clearedAt: clearedAt, calendar: calendar) else { return false }
        guard let localDate, !localDateIsRecovered else { return true }
        if let clearedAt, localDate < calendar.startOfDay(for: clearedAt) { return true }
        return relayed.date < localDate
    }
}

/// A second device of the same Apple ID (or a reinstall) finds this record already written
/// by the device in use. There is nothing to choose then: the data is the user's own and
/// in use, and "delete" would wipe what the other device runs on, so the prompt is skipped
/// and the existing data is used.
enum ExistingICloudDataSecondDevicePolicy {
    static func continuesWithoutAsking(ownSettingsExist: Bool) -> Bool {
        ownSettingsExist
    }
}
