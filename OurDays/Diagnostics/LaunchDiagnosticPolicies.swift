import Foundation

enum ShareCalLaunchDiagnosticPolicy {
    static let cloudKitWriteProbeArgument = "-ShareCalCloudKitWriteProbe"
    static let seedCalendarEventArgument = "-ShareCalSeedCalendarEvent"
    static let seedCalendarEventTitleArgument = "-ShareCalSeedCalendarEventTitle"
    static let seedCalendarEventStartDateArgument = "-ShareCalSeedCalendarEventStart"
    static let seedCalendarEventEndDateArgument = "-ShareCalSeedCalendarEventEnd"
    static let stopSharingProbeArgument = "-ShareCalStopICloudSharing"
    static let sharedReadProbeArgument = "-ShareCalSharedReadProbe"
    static let preparePairingShareArgument = "-ShareCalPreparePairingShare"
    static let acceptShareURLArgument = "-ShareCalAcceptShareURL"
    static let forceSyncArgument = "-ShareCalForceSync"
    /// Share access requests (iOS 26+): the partner asks to join an invite-only share by
    /// its URL (`<arg> <url>`); the owner lists who asked and approves them.
    static let requestShareAccessURLArgument = "-ShareCalRequestShareAccessURL"
    static let listShareRequestersArgument = "-ShareCalListShareRequesters"
    static let approveShareRequestersArgument = "-ShareCalApproveShareRequesters"
    /// Runs the share-creation probe behind 复制诊断信息 (a throwaway zone, never the
    /// CoupleSpace zone or its share) and logs each attempt as a `ShareCalDiag` line.
    static let shareProbeArgument = "-ShareCalShareProbe"
    /// Test-harness only: seed a display name + mark onboarding/recovery prompts resolved
    /// in the app's own UserDefaults at launch, so automation isn't blocked by the
    /// first-run profile sheet. Inert without the argument (normal launches ignore it).
    static let seedProfileNameArgument = "-ShareCalSeedProfileName"
    static let cloudKitWriteProbeRecordType = "CoupleSpace"
    /// Marker for scripts that grep the unified log for the share invitation URL.
    static let pairingShareURLLogPrefix = "ShareCalPairingShareURL:"

    // Joint-event / comment smoke diagnostics (drive an invitation → accept → joint
    // event → cross-device comment thread). All log a `ShareCalDiag ...` marker the
    // smoke script greps. Inert without their argument.
    static let seedInvitationArgument = "-ShareCalSeedInvitation"
    static let seedInvitationTitleArgument = "-ShareCalSeedInvitationTitle"
    static let acceptInvitationArgument = "-ShareCalAcceptInvitation"
    /// Creator side: withdraw the pending invitation with the given id (`<arg> <id>`).
    static let withdrawInvitationArgument = "-ShareCalWithdrawInvitation"
    /// Either side: sync, then log every invitation as `<id>:<status>` for the smoke
    /// script to assert on (e.g. that a withdrawn invitation reads `canceled`).
    static let probeInvitationsArgument = "-ShareCalProbeInvitations"
    static let addJointCommentArgument = "-ShareCalAddJointComment"
    static let probeJointCommentsArgument = "-ShareCalProbeJointComments"
    /// V1b visual check: seed a partner-authored comment on a fresh ORDINARY (non-joint) event
    /// of my own, so a single simulator can show the red dot on my event + the comment thread in
    /// its `EventDetailView` (the path that joint events bypass). Inert without the argument.
    static let seedOrdinaryCommentArgument = "-ShareCalSeedOrdinaryComment"
    /// Either side: add a comment (`<arg> <body>`) on the event titled by
    /// `-ShareCalEventCommentTitle` (default: the smoke event). On the event's owner the
    /// event is resolved the way the calendar opens it — as a transient display mirror
    /// via `EventDetailCommentPolicy`, synced or not — so this exercises "I start the
    /// thread on my own event"; on the partner it resolves the imported mirror and writes
    /// into the owner's shared zone (the reply).
    static let addEventCommentArgument = "-ShareCalAddEventComment"
    static let eventCommentTitleArgument = "-ShareCalEventCommentTitle"
    /// Either side: sync, then log the comment thread of the event titled by
    /// `-ShareCalEventCommentTitle` as `eventComments title=… count=N bodies=[…]`.
    static let probeEventCommentsArgument = "-ShareCalProbeEventComments"
    /// Either side: delete my comment with this body on the event titled by
    /// `-ShareCalEventCommentTitle`, the way the swipe does (author check, soft delete,
    /// upload to the comment's zone), then sync.
    static let deleteEventCommentArgument = "-ShareCalDeleteEventComment"
    /// Either side: edit my comment with this body on the event titled by
    /// `-ShareCalEventCommentTitle` to the body after `-ShareCalEditEventCommentBody`, the
    /// way the composer does (author check, `editedAt`, upload to the comment's zone),
    /// then sync.
    static let editEventCommentArgument = "-ShareCalEditEventComment"
    static let editEventCommentBodyArgument = "-ShareCalEditEventCommentBody"
    /// Reinstall smoke: delete the ShareCal events with this title from the system calendar
    /// WITHOUT syncing (the automatic launch sync is throttled right after a sync), so the
    /// next install has to discover the deletion from its own cloud mirrors.
    static let deleteCalendarEventTitledArgument = "-ShareCalDeleteCalendarEventTitled"
    /// Reschedule smoke: move the ShareCal events with this title one hour later WITHOUT
    /// syncing, so the next sync has to update the already-uploaded record in place.
    static let moveCalendarEventTitledArgument = "-ShareCalMoveCalendarEventTitled"
    /// Series smoke: create a five-day daily series with this title in the ShareCal
    /// calendar (replacing one from an earlier run), WITHOUT syncing.
    static let seedDailySeriesTitledArgument = "-ShareCalSeedDailySeriesTitled"
    /// Series smoke: move the series with this title one hour later from its
    /// `-ShareCalMoveSeriesFromOccurrence`-th occurrence on (0 = the whole series; default
    /// 2, which EventKit splits into a new series), WITHOUT syncing. Logs the event
    /// identifiers before and after.
    static let moveSeriesTitledArgument = "-ShareCalMoveSeriesTitled"
    static let moveSeriesFromOccurrenceArgument = "-ShareCalMoveSeriesFromOccurrence"
    /// Logs the identifiers of every event whose title starts with the value, in every
    /// calendar this device can read: for comparing them across devices (stableKey).
    static let dumpEventIdentifiersArgument = "-ShareCalDumpEventIdentifiers"
    /// Series smoke: remove the series with this title, WITHOUT syncing.
    static let deleteSeriesTitledArgument = "-ShareCalDeleteSeriesTitled"
    /// With `-ShareCalAddEventComment` / `-ShareCalProbeEventComments`: which of the
    /// events with the title is meant, counted from 0 in start order. Without it, the
    /// first one found.
    static let eventCommentOccurrenceArgument = "-ShareCalEventCommentOccurrence"
    /// Reinstall smoke: on a fresh install, run the 「继续使用现有 iCloud 数据」 path
    /// (restore identity from the private zone + forced sync) and log what came back.
    static let recoverExistingICloudDataArgument = "-ShareCalRecoverExistingICloudData"
    /// Smoke setup: the two test accounts are reused by every run, so comments,
    /// invitations and half-finished test events pile up. This deletes every comment and
    /// invitation record from MY private zone and the leftover smoke events from the
    /// ShareCal calendar. DEBUG builds only; run it on both simulators before pairing.
    static let purgeSmokeTestDataArgument = "-ShareCalPurgeSmokeTestData"
    /// Smoke only: deletes every already-deleted event (tombstone) record from MY private
    /// zone right now, without waiting out the 30 days. It is the one way the script can
    /// make the server report real record deletions, which the partner's incremental
    /// read must apply without losing anything else. DEBUG builds only.
    static let hardDeleteOwnTombstonesArgument = "-ShareCalHardDeleteOwnTombstones"
    /// Syncs, then logs the zone fields of MY MemberProfile next to who is on my share and
    /// who my partner is, to check that the zone is there only for that one person. DEBUG
    /// builds only.
    static let probeOwnZoneArgument = "-ShareCalProbeOwnZone"
    /// Set the zone my partner sees the way the settings page does, sync, then log the same
    /// line as the probe: `following`, `off`, or the identifier of a zone to fix. DEBUG
    /// builds only.
    static let setOwnZoneArgument = "-ShareCalSetOwnZone"
    /// Unchecked-calendar smoke (pairing-sync-integrity decision 0026): create the throwaway
    /// `smokeCalendarTitle` calendar holding one event with this title, a location and
    /// notes, and check it the way Settings does, WITHOUT syncing. DEBUG builds only.
    static let seedSmokeCalendarEventArgument = "-ShareCalSeedSmokeCalendarEvent"
    /// Flip the throwaway calendar's switch the way Settings does, then sync.
    static let checkSmokeCalendarArgument = "-ShareCalCheckSmokeCalendar"
    static let uncheckSmokeCalendarArgument = "-ShareCalUncheckSmokeCalendar"
    /// Uncheck the throwaway calendar and delete it before anything syncs, then sync
    /// (pairing-sync-integrity decision 0027).
    static let uncheckAndDeleteSmokeCalendarArgument = "-ShareCalUncheckAndDeleteSmokeCalendar"
    /// Remove the throwaway calendar and its events from this simulator, WITHOUT syncing.
    static let removeSmokeCalendarArgument = "-ShareCalRemoveSmokeCalendar"
    /// Either side: sync, then log what the cloud and this device hold for the record with
    /// this mirror key: whether it is deleted, and every field that says what the event is.
    static let probeEventRecordArgument = "-ShareCalProbeEventRecord"
    /// Two-devices-of-one-Apple-ID smoke (`Scripts/same-account-smoke.sh`). Check the
    /// throwaway calendar and uncheck every other one, then sync, so that the next
    /// unchecking is of the last calendar. DEBUG builds only, like the ones below.
    static let checkOnlySmokeCalendarArgument = "-ShareCalCheckOnlySmokeCalendar"
    /// Wait until iCloud Calendar has brought the throwaway calendar with the event of this
    /// title to this device, sync, then log whether the calendar is checked here.
    static let probeSmokeCalendarArgument = "-ShareCalProbeSmokeCalendar"
    /// The same, on a device that got the selection before the calendar: it syncs at once,
    /// fails if the calendar is here already, and flips another calendar's switch there and
    /// back before the last sync (pairing-sync-integrity decision 0028).
    static let probeLateSmokeCalendarArgument = "-ShareCalProbeLateSmokeCalendar"
    /// `-ShareCalTwins <action> <event title>`: one invitation in two calendars of one name
    /// (pairing-sync-integrity decision 0024). Every action but `seed` and `probe-partner`
    /// first waits until this device's calendars are as the step before left them; all of
    /// them end with a sync and a line saying how many records and events there are.
    static let twinsArgument = "-ShareCalTwins"
    enum TwinsAction: String {
        /// Make the two calendars, each with the event, and check both.
        case seed
        /// Check the two calendars my other device made.
        case check
        /// Move the event one hour later in one of the calendars.
        case move
        /// Delete the event that wasn't moved.
        case delete
        case probePair = "probe-pair"
        case probeMoved = "probe-moved"
        case probeSingle = "probe-single"
        /// The partner has no such calendars, only what I share.
        case probePartner = "probe-partner"
    }
    /// EventKit gives every event an app saves its own UID, so no script can put one
    /// invitation in two calendars. DEBUG builds read the UID from a line of the notes
    /// instead where a smoke event has one; everything after that is the real thing.
    static let smokeUIDPrefix = "Smoke UID: "
    /// Log a hash of the signed-in Apple ID's member ID and quit before the app does anything
    /// else, so a script can refuse to run on the wrong account.
    static let reportMemberIDAndExitArgument = "-ShareCalReportMemberIDAndExit"
    /// Ask for calendar access, wait until iCloud Calendar has brought the ShareCal calendar,
    /// log how many there are and quit. An app started before that makes a second one.
    static let awaitShareCalCalendarAndExitArgument = "-ShareCalAwaitShareCalCalendarAndExit"
    /// How long to wait for iCloud Calendar to bring a calendar to this device.
    static let calendarArrivalTimeout: TimeInterval = 600
    /// Delete everything this Apple ID has in OurDays' iCloud, the way the button in Settings
    /// does. For the smoke scripts: a pairing made after it holds nothing from newer versions.
    static let deleteICloudDataArgument = "-ShareCalDeleteICloudData"
    /// Log the time zone my partner reads in the cloud whenever it changes, without syncing,
    /// so what is logged was written by the app's own syncs (`Scripts/zone-change-smoke.sh`).
    static let watchOwnZoneArgument = "-ShareCalWatchOwnZone"
    /// `-ShareCalMoveDevice <foreground|background> <zone>`: this phone lands in another time
    /// zone, for this process only: `TZ` is where Foundation looks first, also when the app
    /// has it read the system zone anew. The simulators have no clock of their own, and
    /// theirs is the whole Mac's.
    static let moveDeviceArgument = "-ShareCalMoveDevice"
    enum MoveMoment: String {
        /// While the app is on screen.
        case foreground
        /// Right after the app left the screen, before iOS suspends it.
        case background
    }
    static let smokeCalendarTitle = "OurDays Smoke Calendar"
    static let smokeCalendarEventLocation = "Smoke Location"
    static let smokeCalendarEventNotes = "Smoke Notes"
    /// Titles the smoke script gives its throwaway events (`<prefix><random number>`). A
    /// run that fails halfway never reaches its own cleanup, so the purge removes them.
    static let leftoverSmokeEventTitlePrefixes = ["Own Comment Event ", "Series Comment Event "]
    /// Common prefix for the new diagnostics' log markers.
    static let diagnosticLogPrefix = "ShareCalDiag"

    static func shouldRunCloudKitWriteProbe(arguments: [String]) -> Bool {
        arguments.contains(cloudKitWriteProbeArgument)
    }

    static func shouldSeedCalendarEvent(arguments: [String]) -> Bool {
        arguments.contains(seedCalendarEventArgument)
    }

    static func shouldRunStopSharingProbe(arguments: [String]) -> Bool {
        arguments.contains(stopSharingProbeArgument)
    }

    static func shouldProbeOwnZone(arguments: [String]) -> Bool {
        arguments.contains(probeOwnZoneArgument)
    }

    static func shouldDeleteICloudData(arguments: [String]) -> Bool {
        arguments.contains(deleteICloudDataArgument)
    }

    static func shouldWatchOwnZone(arguments: [String]) -> Bool {
        arguments.contains(watchOwnZoneArgument)
    }

    static func deviceMove(arguments: [String]) -> (moment: MoveMoment, zone: String)? {
        guard let index = arguments.firstIndex(of: moveDeviceArgument), index + 2 < arguments.count,
              let moment = MoveMoment(rawValue: arguments[index + 1]),
              TimeZone(identifier: arguments[index + 2]) != nil else { return nil }
        return (moment, arguments[index + 2])
    }

    static func ownZoneMode(arguments: [String]) -> OwnZoneReportPolicy.Mode? {
        guard let value = value(after: setOwnZoneArgument, arguments: arguments) else { return nil }
        switch value {
        case "following": return .following
        case "off": return .off
        default: return TimeZone(identifier: value) == nil ? nil : .pinned(value)
        }
    }

    static func ownZoneModeDescription(_ mode: OwnZoneReportPolicy.Mode?) -> String {
        switch mode {
        case nil: "none"
        case .off: "off"
        case .following: "following"
        case .pinned(let identifier): "pinned:\(identifier)"
        }
    }

    /// What this device shows of the partner's zone, in one word for a script.
    static func partnerZoneDescription(_ display: CalendarDisplayPreferences, now: Date) -> String {
        switch display.partnerZoneStatus(now: now) {
        case .synced: "synced:\(display.partnerZone?.identifier ?? "none")"
        case .overridden: "overridden"
        case .notSynced(.neverReported): "neverReported"
        case .notSynced(.expired(let zone)): "expired:\(zone.identifier)"
        case .notSynced(.stopped(let zone)): "stopped:\(zone.identifier)"
        }
    }

    static func shouldRunSharedReadProbe(arguments: [String]) -> Bool {
        arguments.contains(sharedReadProbeArgument)
    }

    static func shouldPreparePairingShare(arguments: [String]) -> Bool {
        arguments.contains(preparePairingShareArgument)
    }

    static func shouldForceSync(arguments: [String]) -> Bool {
        arguments.contains(forceSyncArgument)
    }

    static func shouldSeedInvitation(arguments: [String]) -> Bool {
        arguments.contains(seedInvitationArgument)
    }

    static func seedInvitationTitle(arguments: [String]) -> String? {
        value(after: seedInvitationTitleArgument, arguments: arguments)
    }

    static func shouldAcceptInvitation(arguments: [String]) -> Bool {
        arguments.contains(acceptInvitationArgument)
    }

    static func withdrawInvitationID(arguments: [String]) -> String? {
        value(after: withdrawInvitationArgument, arguments: arguments)
    }

    static func shouldProbeInvitations(arguments: [String]) -> Bool {
        arguments.contains(probeInvitationsArgument)
    }

    static func jointCommentBody(arguments: [String]) -> String? {
        value(after: addJointCommentArgument, arguments: arguments)
    }

    static func ordinaryCommentBody(arguments: [String]) -> String? {
        value(after: seedOrdinaryCommentArgument, arguments: arguments)
    }

    static func eventCommentBody(arguments: [String]) -> String? {
        value(after: addEventCommentArgument, arguments: arguments)
    }

    static func deleteEventCommentBody(arguments: [String]) -> String? {
        value(after: deleteEventCommentArgument, arguments: arguments)
    }

    /// The (old, new) bodies of an edit; nil unless both are given.
    static func editEventComment(arguments: [String]) -> (from: String, to: String)? {
        guard let from = value(after: editEventCommentArgument, arguments: arguments),
              let to = value(after: editEventCommentBodyArgument, arguments: arguments)
        else { return nil }
        return (from, to)
    }

    static func eventCommentTitle(arguments: [String]) -> String {
        value(after: eventCommentTitleArgument, arguments: arguments) ?? ShareCalSmokeTestEventPolicy.title
    }

    static func shouldProbeEventComments(arguments: [String]) -> Bool {
        arguments.contains(probeEventCommentsArgument)
    }

    static func shouldProbeJointComments(arguments: [String]) -> Bool {
        arguments.contains(probeJointCommentsArgument)
    }

    static func deleteCalendarEventTitle(arguments: [String]) -> String? {
        value(after: deleteCalendarEventTitledArgument, arguments: arguments)
    }

    static func moveCalendarEventTitle(arguments: [String]) -> String? {
        value(after: moveCalendarEventTitledArgument, arguments: arguments)
    }

    static func seedDailySeriesTitle(arguments: [String]) -> String? {
        value(after: seedDailySeriesTitledArgument, arguments: arguments)
    }

    static func moveSeriesTitle(arguments: [String]) -> String? {
        value(after: moveSeriesTitledArgument, arguments: arguments)
    }

    static func dumpEventIdentifiersTitlePrefix(arguments: [String]) -> String? {
        value(after: dumpEventIdentifiersArgument, arguments: arguments)
    }

    /// One log line per event, in a fixed order so two devices' dumps diff cleanly.
    static func eventIdentifierLines(_ events: [CalendarSourceEvent], titlePrefix: String) -> [String] {
        let matching = events.filter { $0.title.hasPrefix(titlePrefix) }
        let stableKeys = EventStableKeyPolicy.stableKeys(for: matching)
        return matching
            .map { event in
                [
                    "calendar=\(event.calendarTitle)",
                    "title=\(event.title)",
                    "occurrence=\(event.occurrenceEpoch)",
                    "start=\(Int(event.startDate.timeIntervalSince1970.rounded()))",
                    "allDay=\(event.isAllDay)",
                    "recurring=\(event.isRecurring)",
                    "detached=\(event.isDetached)",
                    "external=\(event.externalIdentifier ?? "nil")",
                    "eventID=\(event.eventIdentifier)",
                    "stableKey=\(stableKeys[EventMirrorKeyPolicy.makeMirrorKey(for: event)] ?? "")"
                ].joined(separator: " | ")
            }
            .sorted()
    }

    static func moveSeriesFromOccurrence(arguments: [String]) -> Int {
        max(value(after: moveSeriesFromOccurrenceArgument, arguments: arguments).flatMap { Int($0) } ?? 2, 0)
    }

    static func deleteSeriesTitle(arguments: [String]) -> String? {
        value(after: deleteSeriesTitledArgument, arguments: arguments)
    }

    static func eventCommentOccurrence(arguments: [String]) -> Int? {
        value(after: eventCommentOccurrenceArgument, arguments: arguments).flatMap { Int($0) }.map { max($0, 0) }
    }

    static func shouldPurgeSmokeTestData(arguments: [String]) -> Bool {
        arguments.contains(purgeSmokeTestDataArgument)
    }

    static func shouldHardDeleteOwnTombstones(arguments: [String]) -> Bool {
        arguments.contains(hardDeleteOwnTombstonesArgument)
    }

    static func seedSmokeCalendarEventTitle(arguments: [String]) -> String? {
        value(after: seedSmokeCalendarEventArgument, arguments: arguments)
    }

    /// The switch position asked for, or nil when neither argument is given.
    static func smokeCalendarSelection(arguments: [String]) -> Bool? {
        if arguments.contains(uncheckSmokeCalendarArgument) { return false }
        return arguments.contains(checkSmokeCalendarArgument) ? true : nil
    }

    static func shouldUncheckAndDeleteSmokeCalendar(arguments: [String]) -> Bool {
        arguments.contains(uncheckAndDeleteSmokeCalendarArgument)
    }

    static func shouldCheckOnlySmokeCalendar(arguments: [String]) -> Bool {
        arguments.contains(checkOnlySmokeCalendarArgument)
    }

    static func probeSmokeCalendarEventTitle(arguments: [String]) -> String? {
        value(after: probeSmokeCalendarArgument, arguments: arguments)
    }

    static func probeLateSmokeCalendarEventTitle(arguments: [String]) -> String? {
        value(after: probeLateSmokeCalendarArgument, arguments: arguments)
    }

    static func twins(arguments: [String]) -> (action: TwinsAction, title: String)? {
        guard let index = arguments.firstIndex(of: twinsArgument), arguments.indices.contains(index + 2),
              let action = TwinsAction(rawValue: arguments[index + 1]) else { return nil }
        return (action, arguments[index + 2])
    }

    static func smokeUID(inNotes notes: String?) -> String? {
        notes?.split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix(smokeUIDPrefix) }
            .map { String($0.dropFirst(smokeUIDPrefix.count)) }
    }

    static func shouldReportMemberIDAndExit(arguments: [String]) -> Bool {
        arguments.contains(reportMemberIDAndExitArgument)
    }

    static func shouldAwaitShareCalCalendarAndExit(arguments: [String]) -> Bool {
        arguments.contains(awaitShareCalCalendarAndExitArgument)
    }

    /// Live records of the same event under another name: what the partner would see twice.
    static func liveTwinCount(of key: String, in records: [EventMirror]) -> Int {
        guard let stableKey = records.first(where: { $0.mirrorKey == key })?.stableKey, !stableKey.isEmpty else {
            return 0
        }
        return records.filter { $0.mirrorKey != key && $0.stableKey == stableKey && $0.deletedAt == nil }.count
    }

    static func shouldRemoveSmokeCalendar(arguments: [String]) -> Bool {
        arguments.contains(removeSmokeCalendarArgument)
    }

    static func probeEventRecordKey(arguments: [String]) -> String? {
        value(after: probeEventRecordArgument, arguments: arguments)
    }

    /// One side's copy of a record, for the smoke script to match on.
    static func eventRecordDescription(_ mirror: EventMirror?) -> String {
        guard let mirror else { return "missing" }
        return [
            mirror.deletedAt == nil ? "live" : "deleted",
            "visibility=\(mirror.visibilityRawValue)",
            "title=\(mirror.title)",
            "calendar=\(mirror.sourceCalendarTitle)",
            "location=\(mirror.location ?? "")",
            "notes=\(mirror.notes ?? "")",
            "url=\(mirror.urlString ?? "")"
        ].joined(separator: ";")
    }

    /// Only the script's numbered throwaway titles: the shared smoke event and anything a
    /// person typed into the ShareCal calendar stay.
    static func isLeftoverSmokeEvent(title: String?) -> Bool {
        guard let title else { return false }
        return leftoverSmokeEventTitlePrefixes.contains { prefix in
            guard title.hasPrefix(prefix) else { return false }
            let suffix = title.dropFirst(prefix.count)
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
    }

    static func shouldRecoverExistingICloudData(arguments: [String]) -> Bool {
        arguments.contains(recoverExistingICloudDataArgument)
    }

    static func seedProfileName(arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
        value(after: seedProfileNameArgument, arguments: arguments)
    }

    static func requestShareAccessURL(arguments: [String]) -> URL? {
        value(after: requestShareAccessURLArgument, arguments: arguments).flatMap(URL.init(string:))
    }

    static func shouldRunShareProbe(arguments: [String]) -> Bool {
        arguments.contains(shareProbeArgument)
    }

    static func shouldListShareRequesters(arguments: [String]) -> Bool {
        arguments.contains(listShareRequestersArgument)
    }

    static func shouldApproveShareRequesters(arguments: [String]) -> Bool {
        arguments.contains(approveShareRequestersArgument)
    }

    static func acceptShareURL(arguments: [String]) -> URL? {
        guard let urlString = value(after: acceptShareURLArgument, arguments: arguments) else {
            return nil
        }
        return URL(string: urlString)
    }

    static func seedCalendarEventTitle(arguments: [String]) -> String? {
        value(after: seedCalendarEventTitleArgument, arguments: arguments)
    }

    static func seedCalendarEventDraft(arguments: [String], now: Date = .now) -> LocalCalendarEventDraft {
        let title = seedCalendarEventTitle(arguments: arguments) ?? ShareCalSmokeTestEventPolicy.title
        guard let startDate = dateValue(after: seedCalendarEventStartDateArgument, arguments: arguments),
              let endDate = dateValue(after: seedCalendarEventEndDateArgument, arguments: arguments),
              endDate > startDate else {
            return ShareCalSmokeTestEventPolicy.draft(now: now, title: title)
        }

        return LocalCalendarEventDraft(
            title: title,
            startDate: startDate,
            endDate: endDate,
            isAllDay: false,
            location: nil,
            notes: ShareCalSmokeTestEventPolicy.notes
        )
    }

    private static func dateValue(after argument: String, arguments: [String]) -> Date? {
        guard let rawValue = value(after: argument, arguments: arguments) else { return nil }
        return ISO8601DateFormatter().date(from: rawValue)
    }

    private static func value(after argument: String, arguments: [String]) -> String? {
        guard let argumentIndex = arguments.firstIndex(of: argument) else {
            return nil
        }

        let valueIndex = arguments.index(after: argumentIndex)
        guard arguments.indices.contains(valueIndex) else {
            return nil
        }

        let rawValue = arguments[valueIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        return rawValue.isEmpty ? nil : rawValue
    }
}
