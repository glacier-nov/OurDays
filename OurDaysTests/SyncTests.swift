import SwiftData
import XCTest

final class ForegroundSyncPolicyTests: XCTestCase {
    func testAutomaticSyncRunsWhenIdleAndEitherDueOrAShareWasJustAccepted() {
        let interval = ForegroundSyncPolicy.automaticThrottleInterval
        let rows: [(label: String, sinceLastSync: TimeInterval?, phase: SyncPhase, pendingShare: Bool, expected: Bool)] = [
            ("never synced", nil, .idle, false, true),
            ("one second inside the throttle window", interval - 1, .idle, false, false),
            ("exactly at the end of the throttle window", interval, .idle, false, true),
            ("already syncing", nil, .syncing, false, false),
            ("an accepted share bypasses the throttle", 1, .idle, true, true),
            ("an accepted share does not start a second sync", nil, .syncing, true, false),
        ]
        let now = Date(timeIntervalSince1970: 1_000)

        for row in rows {
            XCTAssertEqual(
                ForegroundSyncPolicy.shouldRunAutomaticSync(
                    lastSyncAt: row.sinceLastSync.map { now.addingTimeInterval(-$0) },
                    now: now,
                    syncPhase: row.phase,
                    hasPendingAcceptedShare: row.pendingShare
                ),
                row.expected,
                row.label
            )
        }
    }

    func testAutomaticThrottleIsShortEnoughToFeelLive() {
        // Tester feedback flagged the previous 5-minute throttle as "too slow";
        // keep automatic refreshes within a minute so a partner's change shows up
        // shortly after re-foregrounding or switching tabs.
        XCTAssertLessThanOrEqual(ForegroundSyncPolicy.automaticThrottleInterval, 60)
    }
}

final class CloudKitForegroundSyncPolicyTests: XCTestCase {
    func testAPendingShareAccessRequestRunsCloudKitSync() {
        XCTAssertTrue(
            CloudKitForegroundSyncPolicy.shouldRunCloudKit(
                iCloudSharingEnabled: true,
                hasStartedPairing: false,
                partnerShareOwnerID: nil,
                outgoingShareParticipantIDs: [],
                hasPendingShareAccessRequest: true,
                forceCloudKit: false
            )
        )
    }

    func testCloudKitRunsOnlyWithSharingOnAndAPairingSignalOrAForcedSync() {
        let rows: [(
            label: String, sharingOn: Bool, started: Bool, partnerOwner: String?,
            outgoing: [String], forced: Bool, expected: Bool
        )] = [
            ("sharing off wins even when forced", false, true, "partner-owner", ["participant"], true, false),
            ("nothing set before pairing", true, false, nil, [], false, false),
            ("pairing was started", true, true, nil, [], false, true),
            ("a partner share is stored", true, false, "partner-owner", [], false, true),
            ("someone joined my share", true, false, nil, ["participant"], false, true),
            ("forced after accepting a share", true, false, nil, [], true, true),
        ]

        for row in rows {
            XCTAssertEqual(
                CloudKitForegroundSyncPolicy.shouldRunCloudKit(
                    iCloudSharingEnabled: row.sharingOn,
                    hasStartedPairing: row.started,
                    partnerShareOwnerID: row.partnerOwner,
                    outgoingShareParticipantIDs: row.outgoing,
                    forceCloudKit: row.forced
                ),
                row.expected,
                row.label
            )
        }
    }
}

final class BackgroundRefreshSchedulePolicyTests: XCTestCase {
    func testSchedulesOnlyWhenCloudKitEnabledAndPairingActive() {
        // Unpaired install has nothing to fetch — don't spend background budget.
        XCTAssertFalse(BackgroundRefreshSchedulePolicy.shouldSchedule(
            isCloudKitEnabled: true, hasStartedPairing: false,
            partnerShareOwnerID: nil, outgoingShareParticipantIDs: []
        ))
        // Pairing started (outgoing share created) — schedule.
        XCTAssertTrue(BackgroundRefreshSchedulePolicy.shouldSchedule(
            isCloudKitEnabled: true, hasStartedPairing: true,
            partnerShareOwnerID: nil, outgoingShareParticipantIDs: []
        ))
        // Has a confirmed partner — schedule.
        XCTAssertTrue(BackgroundRefreshSchedulePolicy.shouldSchedule(
            isCloudKitEnabled: true, hasStartedPairing: false,
            partnerShareOwnerID: "_partner", outgoingShareParticipantIDs: []
        ))
        // Outgoing participants present — schedule.
        XCTAssertTrue(BackgroundRefreshSchedulePolicy.shouldSchedule(
            isCloudKitEnabled: true, hasStartedPairing: false,
            partnerShareOwnerID: nil, outgoingShareParticipantIDs: ["_p"]
        ))
    }

    func testNeverSchedulesWhenCloudKitDisabled() {
        // LOCAL_SIGNING / CloudKit-off builds must never arm a background sync.
        XCTAssertFalse(BackgroundRefreshSchedulePolicy.shouldSchedule(
            isCloudKitEnabled: false, hasStartedPairing: true,
            partnerShareOwnerID: "_partner", outgoingShareParticipantIDs: ["_p"]
        ))
    }

    func testEarliestBeginDateClampsToFifteenMinuteFloor() {
        let now = Date(timeIntervalSince1970: 10_000)
        // iOS won't run BGAppRefresh more than ~once/15min; a smaller ask is clamped up.
        let clamped = BackgroundRefreshSchedulePolicy.earliestBeginDate(from: now, requestedInterval: 60)
        XCTAssertEqual(clamped, now.addingTimeInterval(BackgroundRefreshSchedulePolicy.minimumInterval))
        // A larger interval is respected verbatim.
        let large = BackgroundRefreshSchedulePolicy.earliestBeginDate(from: now, requestedInterval: 3_600)
        XCTAssertEqual(large, now.addingTimeInterval(3_600))
        XCTAssertEqual(BackgroundRefreshSchedulePolicy.minimumInterval, 15 * 60)
    }

    func testTaskIdentifierIsTheOneInfoPlistPermits() throws {
        // AGENTS.md, "Renaming": this identifier keeps CoupleCalendar. BGTaskScheduler
        // refuses to register one that Info.plist does not list, and background refresh
        // then stops for everyone.
        XCTAssertEqual(BackgroundRefreshSchedulePolicy.taskIdentifier, "com.leeberty.CoupleCalendar.refresh")

        let infoPlist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("OurDays/App/Info.plist")
        guard let data = try? Data(contentsOf: infoPlist) else {
            throw XCTSkip("The checkout is not readable from where the tests run.")
        }
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let permitted = try XCTUnwrap(plist["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        XCTAssertTrue(permitted.contains(BackgroundRefreshSchedulePolicy.taskIdentifier))
    }
}

final class OwnMirrorReconciliationPolicyTests: XCTestCase {
    func testReconcilesUntilOneUploadHasBeenConfirmedOnThisInstall() {
        XCTAssertTrue(OwnMirrorReconciliationPolicy.shouldReconcileWithCloud(existingShadows: []))
        // Shadows are written before the cloud step, so an unconfirmed shadow (a failed
        // or pre-pairing sync) must not end the reconciliation window.
        XCTAssertTrue(
            OwnMirrorReconciliationPolicy.shouldReconcileWithCloud(existingShadows: [shadow(uploadedAt: nil)])
        )
        XCTAssertFalse(
            OwnMirrorReconciliationPolicy.shouldReconcileWithCloud(
                existingShadows: [shadow(uploadedAt: nil), shadow(uploadedAt: Date(timeIntervalSince1970: 1))]
            )
        )
    }

    func testOwnedMirrorsTakeTheCurrentMemberIDRegardlessOfTheUploadedOne() {
        let owned = OwnMirrorReconciliationPolicy.ownedMirrors(
            [mirror(key: "k", owner: "local-user")],
            currentMemberID: "_me"
        )
        XCTAssertEqual(owned.map(\.ownerMemberID), ["_me"])
        XCTAssertEqual(owned.map(\.mirrorKey), ["k"])
    }

    /// The reinstall path feeds the cloud copies into the ordinary tombstone diff: a
    /// cloud mirror that is not regenerated from the calendar becomes a tombstone, one
    /// that is regenerated (same key) stays, and an already-deleted one is left alone.
    func testCloudMirrorsMissingFromTheCalendarBecomeTombstones() {
        let now = Date(timeIntervalSince1970: 1_000)
        let window = DateInterval(start: Date(timeIntervalSince1970: 0), duration: 10_000)
        let cloudMirrors = [
            mirror(key: "kept"),
            mirror(key: "vanished"),
            mirror(key: "already-dead", deletedAt: Date(timeIntervalSince1970: 500))
        ]

        let tombstones = EventMirrorService().deletedMirrorTombstones(
            existingEventKeys: ["kept"],
            existingMirrors: cloudMirrors,
            selectedCalendarIDs: ["sharecal"],
            syncWindow: window,
            deletedAt: now
        )

        XCTAssertEqual(tombstones.map(\.mirrorKey), ["vanished"])
        XCTAssertEqual(tombstones.first?.deletedAt, now)
        XCTAssertEqual(tombstones.first?.cloudKitRecordName, "vanished")
    }

    private func shadow(uploadedAt: Date?) -> LocalEventShadow {
        LocalEventShadow(
            id: "k",
            localEventIdentifier: "e",
            calendarIdentifier: "sharecal",
            occurrenceStartDate: Date(timeIntervalSince1970: 0),
            fingerprint: "f",
            cloudKitRecordName: "k",
            lastUploadedAt: uploadedAt,
            isTombstone: false
        )
    }

    private func mirror(key: String, owner: String = "_me", deletedAt: Date? = nil) -> EventMirror {
        EventMirror(
            id: key,
            ownerMemberID: owner,
            mirrorKey: key,
            sourceCalendarID: "sharecal",
            sourceCalendarTitle: "ShareCal",
            occurrenceStartDate: Date(timeIntervalSince1970: 100),
            startDate: Date(timeIntervalSince1970: 100),
            endDate: Date(timeIntervalSince1970: 160),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai",
            title: "Event",
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: deletedAt,
            cloudKitRecordName: key
        )
    }
}

// MARK: - Every device uploads its own events (pairing-sync-integrity 0017)

private func ownEvent(
    id: String,
    calendar: String,
    external: String? = "UID-1",
    start: TimeInterval = 1_800,
    title: String = "Dinner",
    color: String = "#3A86FF"
) -> CalendarSourceEvent {
    CalendarSourceEvent(
        eventIdentifier: id,
        calendarIdentifier: calendar,
        calendarTitle: "Home",
        calendarColorHex: color,
        startDate: Date(timeIntervalSince1970: start),
        endDate: Date(timeIntervalSince1970: start + 3_600),
        occurrenceStartDate: Date(timeIntervalSince1970: start),
        isAllDay: false,
        timeZoneIdentifier: "Asia/Shanghai",
        title: title,
        location: nil,
        notes: nil,
        url: nil,
        externalIdentifier: external
    )
}

private func ownMirrors(of events: [CalendarSourceEvent], keptKeys: [String: String] = [:]) -> [EventMirror] {
    EventMirrorService().makeMirrors(
        from: events,
        selectedCalendarIDs: Set(events.map(\.calendarIdentifier)),
        ownerMemberID: "_me",
        visibility: .fullDetails,
        keptKeys: keptKeys
    )
}

final class OwnEventUploadPolicyTests: XCTestCase {
    func testMacStartsRecordsOnlyOnceEveryLiveRecordHasAStableKey() {
        let withKey = ownMirrors(of: [ownEvent(id: "e", calendar: "phone")])
        let legacy = ownMirrors(of: [ownEvent(id: "old", calendar: "phone", external: "UID-2")])
        legacy[0].stableKey = nil
        let legacyTombstone = ownMirrors(of: [ownEvent(id: "gone", calendar: "phone", external: "UID-3")])
        legacyTombstone[0].stableKey = nil
        legacyTombstone[0].deletedAt = Date(timeIntervalSince1970: 5)

        XCTAssertTrue(OwnEventUploadPolicy.mayStartNewRecords(isRunningOnMac: false, cloudOwnMirrors: nil))
        XCTAssertFalse(OwnEventUploadPolicy.mayStartNewRecords(isRunningOnMac: true, cloudOwnMirrors: nil))
        XCTAssertTrue(OwnEventUploadPolicy.mayStartNewRecords(isRunningOnMac: true, cloudOwnMirrors: []))
        XCTAssertTrue(OwnEventUploadPolicy.mayStartNewRecords(isRunningOnMac: true, cloudOwnMirrors: withKey + legacyTombstone))
        XCTAssertFalse(OwnEventUploadPolicy.mayStartNewRecords(isRunningOnMac: true, cloudOwnMirrors: withKey + legacy))
    }

    func testIPhoneLooksUpOnlyWhileAMacUploads() {
        let now = Date(timeIntervalSince1970: 100 * 86_400)
        XCTAssertFalse(OwnEventUploadPolicy.looksUpNewEventsInCloud(isRunningOnMac: false, macUploadsOwnEventsAt: nil, now: now))
        XCTAssertTrue(OwnEventUploadPolicy.looksUpNewEventsInCloud(
            isRunningOnMac: false, macUploadsOwnEventsAt: now.addingTimeInterval(-3 * 86_400), now: now
        ))
        XCTAssertFalse(OwnEventUploadPolicy.looksUpNewEventsInCloud(
            isRunningOnMac: false, macUploadsOwnEventsAt: now.addingTimeInterval(-60 * 86_400), now: now
        ))
        XCTAssertFalse(OwnEventUploadPolicy.looksUpNewEventsInCloud(isRunningOnMac: true, macUploadsOwnEventsAt: now, now: now))
    }

    func testMacRestampsItsUploadTimeAtMostDaily() {
        let now = Date(timeIntervalSince1970: 10 * 86_400 + 0.7)
        let recent = Date(timeIntervalSince1970: 10 * 86_400 - 3_600)
        XCTAssertEqual(OwnEventUploadPolicy.macActivityStamp(previous: recent, now: now), recent)
        XCTAssertEqual(
            OwnEventUploadPolicy.macActivityStamp(previous: recent.addingTimeInterval(-86_400), now: now),
            Date(timeIntervalSince1970: 10 * 86_400)
        )
        XCTAssertEqual(OwnEventUploadPolicy.macActivityStamp(previous: nil, now: now), Date(timeIntervalSince1970: 10 * 86_400))
    }

    func testMacUploadTimeRelaysLaterWins() {
        var local = OwnRelayedSettings()
        local.macUploadsOwnEventsAt = Date(timeIntervalSince1970: 2_000)
        var cloud = OwnRelayedSettings()
        cloud.macUploadsOwnEventsAt = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(
            OwnSettingsRelayMergePolicy.merge(local: local, cloud: cloud).macUploadsOwnEventsAt,
            Date(timeIntervalSince1970: 2_000)
        )
        XCTAssertEqual(
            OwnSettingsRelayMergePolicy.merge(local: cloud, cloud: local).macUploadsOwnEventsAt,
            Date(timeIntervalSince1970: 2_000)
        )
    }
}

final class OwnRecordAdoptionPolicyTests: XCTestCase {
    private func resolve(
        _ events: [CalendarSourceEvent],
        cloud: [EventMirror],
        confirmed: Set<String> = [],
        confirmedTombstones: Set<String> = [],
        keptKeys: [String: String] = [:],
        wholeZone: Bool = true,
        mayStart: Bool = true,
        onMac: Bool = true,
        ownCalendars: Set<String> = []
    ) -> OwnRecordAdoptionPolicy.Result {
        OwnRecordAdoptionPolicy.resolve(
            events: events,
            stableKeys: EventStableKeyPolicy.stableKeys(for: events),
            keptKeys: keptKeys,
            confirmedKeys: confirmed,
            confirmedTombstoneKeys: confirmedTombstones,
            cloudOwnMirrors: cloud,
            cloudCoversWholeZone: wholeZone,
            mayStartNewRecords: mayStart,
            isRunningOnMac: onMac,
            ownCalendarIDs: ownCalendars
        )
    }

    private let phone = ownEvent(id: "phone-event", calendar: "phone-cal")
    private let mac = ownEvent(id: "mac-event", calendar: "mac-cal")

    func testMacTakesTheIPhonesRecordForTheSameEvent() {
        let uploaded = ownMirrors(of: [phone])
        let result = resolve([mac], cloud: uploaded)

        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        XCTAssertEqual(result.keptKeys[macKey], uploaded[0].mirrorKey)
        XCTAssertEqual(result.adoptedKeys, [uploaded[0].mirrorKey])
        XCTAssertTrue(result.heldKeys.isEmpty)
    }

    func testMacStartsAPrefixedRecordForAnEventOnlyItHas() {
        let result = resolve([mac], cloud: [])
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        XCTAssertEqual(result.keptKeys[macKey], "mac:\(macKey)")
        XCTAssertTrue(result.adoptedKeys.isEmpty)

        // Next sync: the name book already gives the prefixed name.
        let again = resolve([mac], cloud: [], keptKeys: [macKey: "mac:\(macKey)"])
        XCTAssertEqual(again.keptKeys[macKey], "mac:\(macKey)")
    }

    func testMacHoldsNewEventsWhileItMayNotStartRecords() {
        let result = resolve([mac], cloud: [], mayStart: false)
        XCTAssertEqual(result.heldKeys, [EventMirrorKeyPolicy.makeMirrorKey(for: mac)])
        XCTAssertNil(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: mac)])
    }

    func testEventDeletedOnTheOtherDeviceIsHeldNotRevived() {
        let deleted = ownMirrors(of: [phone])
        deleted[0].deletedAt = Date(timeIntervalSince1970: 5)
        let result = resolve([mac], cloud: deleted)
        XCTAssertEqual(result.heldKeys, [EventMirrorKeyPolicy.makeMirrorKey(for: mac)])
    }

    func testMacMovesToTheIPhonesRecordWhenBothStartedOne() {
        let macKey = "mac:\(EventMirrorKeyPolicy.makeMirrorKey(for: mac))"
        let macRecord = ownMirrors(of: [mac], keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: mac): macKey])
        let phoneRecord = ownMirrors(of: [phone])

        let result = resolve(
            [mac],
            cloud: macRecord + phoneRecord,
            confirmed: [macKey],
            keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: mac): macKey]
        )

        XCTAssertEqual(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: mac)], phoneRecord[0].mirrorKey)
        XCTAssertTrue(result.adoptedKeys.isEmpty, "a move between known records uploads as usual")
    }

    func testIPhoneKeepsItsRecordAndTakesTheMacsForANewEvent() {
        let phoneKey = EventMirrorKeyPolicy.makeMirrorKey(for: phone)
        let macRecord = ownMirrors(of: [mac], keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: mac): "mac:x"])

        // Without a whole-zone read a confirmed stamp still counts: the phone keeps its
        // own record, neither moving to the Mac's nor holding the upload back.
        let confirmedPhone = resolve([phone], cloud: macRecord, confirmed: [phoneKey], wholeZone: false, onMac: false)
        XCTAssertNil(confirmedPhone.keptKeys[phoneKey])
        XCTAssertTrue(confirmedPhone.heldKeys.isEmpty)

        let newOnPhone = resolve([phone], cloud: macRecord, wholeZone: false, onMac: false)
        XCTAssertEqual(newOnPhone.keptKeys[phoneKey], "mac:x")
        XCTAssertEqual(newOnPhone.adoptedKeys, ["mac:x"])
    }

    func testIPhoneWithoutCloudViewStartsRecordsAsBefore() {
        let result = resolve([phone], cloud: [], wholeZone: false, onMac: false)
        XCTAssertTrue(result.keptKeys.isEmpty)
        XCTAssertTrue(result.heldKeys.isEmpty)
    }

    // One invitation in two calendars with the same title: same UID, so the stable keys
    // collide on the Mac and on the phone.
    private let sharedMac = [ownEvent(id: "a", calendar: "mac-cal-1"), ownEvent(id: "b", calendar: "mac-cal-2")]
    private let sharedPhone = [ownEvent(id: "p1", calendar: "phone-cal-1"), ownEvent(id: "p2", calendar: "phone-cal-2")]

    func testEventsSharingOneStableKeyTakeOneRecordEach() {
        let uploaded = ownMirrors(of: sharedPhone)
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        XCTAssertEqual(Set(uploaded.map(\.stableKey)).count, 1)
        XCTAssertEqual(Set(ownMirrors(of: sharedMac).map(\.stableKey)), Set(uploaded.map(\.stableKey)))

        let result = resolve(sharedMac, cloud: uploaded)

        // The partner keeps seeing two, not the phone's two and two of the Mac's.
        let expected = OwnRecordAdoptionPolicy.Result(
            keptKeys: [macKeys[0]: uploaded[0].mirrorKey, macKeys[1]: uploaded[1].mirrorKey],
            heldKeys: [],
            adoptedKeys: Set(uploaded.map(\.mirrorKey))
        )
        XCTAssertEqual(result, expected)
        XCTAssertEqual(resolve(sharedMac.reversed(), cloud: uploaded.reversed()), expected, "the order read doesn't matter")

        // Next sync: both are confirmed and stay where they are.
        let again = resolve(
            sharedMac, cloud: uploaded, confirmed: Set(uploaded.map(\.mirrorKey)), keptKeys: result.keptKeys
        )
        XCTAssertEqual(again.keptKeys, result.keptKeys)
        XCTAssertTrue(again.adoptedKeys.isEmpty)
    }

    func testMacsExtraRecordsForASharedStableKeyGiveWay() {
        // What versions before pairing-sync-integrity decision 0024 left behind: two records of
        // the phone's and two of the Mac's.
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let prefixed = Dictionary(uniqueKeysWithValues: macKeys.map { ($0, "mac:\($0)") })
        let phoneRecords = ownMirrors(of: sharedPhone)

        let result = resolve(
            sharedMac,
            cloud: ownMirrors(of: sharedMac, keptKeys: prefixed) + phoneRecords,
            confirmed: Set(prefixed.values),
            keptKeys: prefixed
        )

        // Both events move, so the usual diff deletes the two `mac:` records: as
        // duplicates given up, not as deleted events.
        XCTAssertEqual(result, OwnRecordAdoptionPolicy.Result(
            keptKeys: [macKeys[0]: phoneRecords[0].mirrorKey, macKeys[1]: phoneRecords[1].mirrorKey],
            heldKeys: [],
            adoptedKeys: [],
            yieldedKeys: Set(prefixed.values)
        ))
    }

    func testEventsSharingOneStableKeyTakeTheRecordMostLikeThem() {
        // The names sort the other way round: the time decides, then the calendar's color.
        let cases: [(String, [CalendarSourceEvent], [CalendarSourceEvent])] = [
            (
                "time",
                [ownEvent(id: "a", calendar: "mac-cal-1", start: 9_000), ownEvent(id: "b", calendar: "mac-cal-2")],
                [ownEvent(id: "p1", calendar: "phone-cal-1"), ownEvent(id: "p2", calendar: "phone-cal-2", start: 9_000)]
            ),
            (
                "color",
                [ownEvent(id: "a", calendar: "mac-cal-1", color: "#FF0000"), ownEvent(id: "b", calendar: "mac-cal-2")],
                [ownEvent(id: "p1", calendar: "phone-cal-1"), ownEvent(id: "p2", calendar: "phone-cal-2", color: "#FF0000")]
            )
        ]
        for (name, events, onPhone) in cases {
            let uploaded = ownMirrors(of: onPhone)
            let result = resolve(events, cloud: uploaded)
            XCTAssertEqual(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: events[0])], uploaded[1].mirrorKey, name)
            XCTAssertEqual(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: events[1])], uploaded[0].mirrorKey, name)
        }
    }

    func testMacPairsAgainWhenAnEditShowsThePairingWasCrossed() {
        // Identical copies were paired crosswise; then the phone moved its first one.
        let phoneNames = ownMirrors(of: sharedPhone).map(\.mirrorKey)
        let macEvents = [ownEvent(id: "a", calendar: "mac-cal-1", start: 9_000), sharedMac[1]]
        let macKeys = macEvents.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let phoneEvents = [ownEvent(id: "p1", calendar: "phone-cal-1", start: 9_000), sharedPhone[1]]
        let cloud = ownMirrors(of: phoneEvents, keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: phoneEvents[0]): phoneNames[0]])
        let crossed = [macKeys[0]: phoneNames[1], macKeys[1]: phoneNames[0]]

        let result = resolve(macEvents, cloud: cloud, confirmed: Set(phoneNames), keptKeys: crossed)
        XCTAssertEqual(result.keptKeys, [macKeys[0]: phoneNames[0], macKeys[1]: phoneNames[1]])
        XCTAssertTrue(result.yieldedKeys.isEmpty, "both names are still in use")

        // Before the Mac's calendar has caught up, nothing says the pairing is wrong.
        let staleKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let stale = [staleKeys[0]: phoneNames[0], staleKeys[1]: phoneNames[1]]
        XCTAssertEqual(resolve(sharedMac, cloud: cloud, confirmed: Set(phoneNames), keptKeys: stale).keptKeys, stale)
    }

    func testOnceOneOfAGroupIsWrittenTheOthersAreWrittenTooSoNoCopyIsLost() {
        // The Mac had uploaded its first copy alone when the phone uploaded both. The copies
        // differ only in their notes, which the pairing doesn't look at.
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let alone = ownMirrors(of: [sharedMac[0]], keptKeys: [macKeys[0]: "mac:a"])
        for phoneNotes in [["first", "second"], ["second", "first"]] {
            let uploaded = ownMirrors(of: sharedPhone)
            for (record, notes) in zip(uploaded, phoneNotes) { record.notes = notes }
            let result = resolve(
                sharedMac, cloud: alone + uploaded, confirmed: ["mac:a"], keptKeys: [macKeys[0]: "mac:a"]
            )
            let mine = ownMirrors(of: sharedMac, keptKeys: result.keptKeys)
            for (record, notes) in zip(mine, ["first", "second"]) { record.notes = notes }

            var cloud = Dictionary(uniqueKeysWithValues: uploaded.map { ($0.mirrorKey, $0) })
            for record in OwnRecordUploadFilterPolicy.uploads(mine, cloudByKey: cloud, adoptedKeys: result.adoptedKeys) {
                cloud[record.mirrorKey] = record
            }
            XCTAssertEqual(cloud.values.compactMap(\.notes).sorted(), ["first", "second"])
        }
    }

    func testMacWithFewerCopiesLeavesTheIPhonesOtherRecordsAlone() {
        // Three on the phone, two on the Mac, which uses the records that sort last.
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let uploaded = ownMirrors(of: sharedPhone + [ownEvent(id: "p3", calendar: "phone-cal-3")])
        let kept = [macKeys[0]: uploaded[1].mirrorKey, macKeys[1]: uploaded[2].mirrorKey]

        let result = resolve(sharedMac, cloud: uploaded, confirmed: Set(kept.values), keptKeys: kept)
        XCTAssertEqual(result.keptKeys, kept)
        XCTAssertTrue(result.yieldedKeys.isEmpty)
    }

    func testAGroupOnlyPartlyLikeTheCloudIsWrittenAsAWhole() {
        // Nothing uploaded from here yet. The first event looks like the first record but is
        // the other copy; the second event gets a record with other times, or none at all.
        let events = sharedMac
        let late = ownMirrors(of: [sharedPhone[0], ownEvent(id: "p2", calendar: "phone-cal-2", start: 9_000)])
        for uploaded in [late, [late[0]]] {
            for (record, notes) in zip(uploaded, ["second", "first"]) { record.notes = notes }
            let result = resolve(events, cloud: uploaded)
            XCTAssertTrue(result.adoptedKeys.isEmpty)

            let mine = ownMirrors(of: events, keptKeys: result.keptKeys)
            for (record, notes) in zip(mine, ["first", "second"]) { record.notes = notes }
            var cloud = Dictionary(uniqueKeysWithValues: uploaded.map { ($0.mirrorKey, $0) })
            for record in OwnRecordUploadFilterPolicy.uploads(mine, cloudByKey: cloud, adoptedKeys: result.adoptedKeys) {
                cloud[record.mirrorKey] = record
            }
            XCTAssertEqual(cloud.values.compactMap(\.notes).sorted(), ["first", "second"])
        }
    }

    func testAnEventWithItsOwnRecordIsNotLeftWithoutAfterSeveralSwaps() {
        // Three events, two records. The second event has the first record; that one looks
        // more like the first event, and the other record more like the third.
        let events = [
            ownEvent(id: "a", calendar: "1-cal", color: "#111111"),
            ownEvent(id: "b", calendar: "5-cal", color: "#222222"),
            ownEvent(id: "c", calendar: "9-cal", color: "#333333")
        ]
        let uploaded = ownMirrors(of: [
            ownEvent(id: "p1", calendar: "5-phone", color: "#111111"),
            ownEvent(id: "p2", calendar: "6-phone", color: "#333333")
        ])
        let keys = events.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let kept = [keys[1]: uploaded[0].mirrorKey]

        let result = resolve(events, cloud: uploaded, confirmed: [uploaded[0].mirrorKey], keptKeys: kept)
        let names = keys.map { result.keptKeys[$0] ?? $0 }
        XCTAssertEqual(Set(names).count, 3)
        XCTAssertTrue(Set(uploaded.map(\.mirrorKey)).isSubset(of: names))
        XCTAssertEqual(names.filter { $0.hasPrefix("mac:") }.count, 1, "the one left over starts a Mac record")
    }

    func testMacGivesUpItsOldUnprefixedRecordsButNotThePhonesItEdited() {
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let calendars: Set<String> = ["mac-cal-1", "mac-cal-2"]
        let phoneRecords = ownMirrors(of: sharedPhone)
        let moved = resolve(
            sharedMac, cloud: ownMirrors(of: sharedMac) + phoneRecords, confirmed: Set(macKeys), ownCalendars: calendars
        )
        XCTAssertEqual(moved.keptKeys, [macKeys[0]: phoneRecords[0].mirrorKey, macKeys[1]: phoneRecords[1].mirrorKey])
        XCTAssertEqual(moved.yieldedKeys, Set(macKeys))

        // Written from the Mac's calendars, but under the phone's names, which it may use.
        let kept = [macKeys[0]: "phone-cal-8:p8:1800", macKeys[1]: "phone-cal-9:p9:1800"]
        let edited = ownMirrors(of: sharedMac, keptKeys: kept)
        let stays = resolve(
            sharedMac, cloud: edited + [phoneRecords[0]], confirmed: Set(kept.values), keptKeys: kept, ownCalendars: calendars
        )
        XCTAssertEqual(stays.keptKeys, kept)
        XCTAssertTrue(stays.yieldedKeys.isEmpty)
    }

    func testAConfirmedRecordStillUnderItsOldStableKeyStaysInTheGroup() {
        // The Mac confirmed one copy when it was the only one; the second appears now.
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let alone = ownMirrors(of: [sharedPhone[0]])
        let result = resolve(
            sharedMac, cloud: alone, confirmed: [alone[0].mirrorKey], keptKeys: [macKeys[0]: alone[0].mirrorKey]
        )
        XCTAssertEqual(result.keptKeys, [macKeys[0]: alone[0].mirrorKey, macKeys[1]: "mac:\(macKeys[1])"])
    }

    func testAnEventLeftWithoutASharedRecordStartsOneUnlessItWasDeletedElsewhere() {
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let uploaded = ownMirrors(of: sharedPhone)

        let started = resolve(sharedMac, cloud: [uploaded[0]])
        XCTAssertEqual(started.keptKeys, [macKeys[0]: uploaded[0].mirrorKey, macKeys[1]: "mac:\(macKeys[1])"])
        XCTAssertTrue(started.heldKeys.isEmpty)

        uploaded[1].deletedAt = Date(timeIntervalSince1970: 5)
        let held = resolve(sharedMac, cloud: uploaded)
        XCTAssertEqual(held.keptKeys, [macKeys[0]: uploaded[0].mirrorKey])
        XCTAssertEqual(held.heldKeys, [macKeys[1]])

        // A copy this device deleted itself doesn't hold back one added since.
        let ownDeletion = resolve(sharedMac, cloud: uploaded, confirmedTombstones: [uploaded[1].mirrorKey])
        XCTAssertEqual(ownDeletion, started)

        let notAllowed = resolve(sharedMac, cloud: [uploaded[0]], mayStart: false)
        XCTAssertEqual(notAllowed.heldKeys, [macKeys[1]])
    }

    func testIPhoneKeepsItsRecordAndTakesTheMacsForTheOtherCopy() {
        // The Mac saw the second copy first; it already uses the phone's record for the first.
        let phoneKeys = sharedPhone.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let cloud = ownMirrors(of: sharedMac, keptKeys: [macKeys[0]: phoneKeys[0], macKeys[1]: "mac:x"])

        let result = resolve(sharedPhone, cloud: cloud, confirmed: [phoneKeys[0]], wholeZone: false, onMac: false)

        XCTAssertEqual(result, OwnRecordAdoptionPolicy.Result(
            keptKeys: [phoneKeys[1]: "mac:x"],
            heldKeys: [],
            adoptedKeys: []
        ))
    }

    func testAnEmptyStableKeyIsNeverMatched() {
        let uploaded = ownMirrors(of: [ownEvent(id: "p", calendar: "phone-cal", external: nil)])
        let result = resolve([ownEvent(id: "m", calendar: "mac-cal", external: nil)], cloud: uploaded)
        XCTAssertFalse(result.keptKeys.values.contains(uploaded[0].mirrorKey))
    }

    func testAStampTheCloudDoesNotBackIsNotTrusted() {
        // A sync that saw no events stamped the Mac's own key as uploaded; the record
        // never reached the cloud, so the Mac must still take the iPhone's record.
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let uploaded = ownMirrors(of: [phone])
        let result = resolve([mac], cloud: uploaded, confirmed: [macKey])

        XCTAssertEqual(result.keptKeys[macKey], uploaded[0].mirrorKey)
        XCTAssertEqual(result.adoptedKeys, [uploaded[0].mirrorKey])
    }

    func testMacYieldsToARecordWrittenFromAnotherDevicesCalendar() {
        // Both devices wrote an unprefixed record for one event; the Mac's own one
        // loses even when its name sorts first.
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let macRecord = ownMirrors(of: [mac])
        let phoneRecord = ownMirrors(of: [phone])
        let result = resolve(
            [mac],
            cloud: macRecord + phoneRecord,
            confirmed: [macKey],
            ownCalendars: ["mac-cal"]
        )
        XCTAssertEqual(result.keptKeys[macKey], phoneRecord[0].mirrorKey)
        XCTAssertEqual(
            OwnRecordAdoptionPolicy.preferred(["a", "b"], demoted: ["a"]),
            "b"
        )
    }

    func testMacRevivesATombstoneItWroteItselfWhenTheEventReturns() {
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let prefixed = "mac:\(macKey)"
        let deleted = ownMirrors(of: [mac], keptKeys: [macKey: prefixed])
        deleted[0].deletedAt = Date(timeIntervalSince1970: 5)

        let own = resolve([mac], cloud: deleted, confirmedTombstones: [prefixed], keptKeys: [macKey: prefixed])
        XCTAssertTrue(own.heldKeys.isEmpty)
        XCTAssertEqual(own.keptKeys[macKey], prefixed)

        let foreign = resolve([mac], cloud: deleted, keptKeys: [macKey: prefixed])
        XCTAssertEqual(foreign.heldKeys, [prefixed], "someone else's deletion still holds")
    }

    func testIPhoneRecordIsPreferredOverAMacsThenTheSmallerName() {
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["mac:a", "z"]), "z")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["b", "a"]), "a")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["mac:b", "mac:a"]), "mac:a")
        // The iPhone may still use a record the Mac wrote to last; a `mac:` one is only the Mac's.
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["mac:a", "z"], demoted: ["z"]), "z")
        XCTAssertNil(OwnRecordAdoptionPolicy.preferred([]))
    }
}

final class OwnRecordUploadFilterPolicyTests: XCTestCase {
    func testWithoutACloudViewEverythingUploads() {
        let mirrors = ownMirrors(of: [ownEvent(id: "e", calendar: "c")])
        XCTAssertEqual(OwnRecordUploadFilterPolicy.uploads(mirrors, cloudByKey: nil, adoptedKeys: []).count, 1)
    }

    func testWhatTheCloudHoldsAlreadyIsNotWrittenAgain() {
        let phoneCopy = ownMirrors(of: [ownEvent(id: "p", calendar: "phone-cal")])[0]
        let macCopy = ownMirrors(
            of: [ownEvent(id: "m", calendar: "mac-cal")],
            keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: ownEvent(id: "m", calendar: "mac-cal")): phoneCopy.mirrorKey]
        )[0]
        let cloud = [phoneCopy.mirrorKey: phoneCopy]

        XCTAssertTrue(OwnRecordUploadFilterPolicy.uploads([macCopy], cloudByKey: cloud, adoptedKeys: []).isEmpty)
    }

    func testFirstSightKeepsTheCloudCopyButALaterEditUploads() {
        let phoneCopy = ownMirrors(of: [ownEvent(id: "p", calendar: "phone-cal")])[0]
        let macEvent = ownEvent(id: "m", calendar: "mac-cal", title: "Dinner with Mum")
        let macCopy = ownMirrors(
            of: [macEvent],
            keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: macEvent): phoneCopy.mirrorKey]
        )[0]
        let cloud = [phoneCopy.mirrorKey: phoneCopy]

        XCTAssertTrue(OwnRecordUploadFilterPolicy.uploads([macCopy], cloudByKey: cloud, adoptedKeys: [phoneCopy.mirrorKey]).isEmpty)
        XCTAssertEqual(OwnRecordUploadFilterPolicy.uploads([macCopy], cloudByKey: cloud, adoptedKeys: []).count, 1)
    }

    func testAChangeToOneOfAGroupWritesTheWholeGroup() {
        let shared = ownMirrors(of: [ownEvent(id: "a", calendar: "c1"), ownEvent(id: "b", calendar: "c2")])
        let other = ownMirrors(of: [ownEvent(id: "c", calendar: "c1", external: "UID-2")])
        let all = shared + other

        func names(_ candidates: [EventMirror]) -> Set<String> {
            Set(OwnRecordUploadFilterPolicy.includingSharedKeyGroups(candidates, among: all).map(\.mirrorKey))
        }
        XCTAssertEqual(names([shared[0]]), Set(shared.map(\.mirrorKey)))
        XCTAssertEqual(names(other), Set(other.map(\.mirrorKey)))
        XCTAssertTrue(names([]).isEmpty)

        // One deleted here while the key stays the same (another calendar still has the
        // invitation, so the title stays part of it): the record of the one left may be the
        // one my other device deleted, so it's written as well.
        shared[1].deletedAt = Date(timeIntervalSince1970: 9)
        XCTAssertEqual(names([shared[1]]), Set(shared.map(\.mirrorKey)))
    }

    func testDeletingWhatIsAlreadyDeletedIsSkipped() {
        let tombstone = ownMirrors(of: [ownEvent(id: "e", calendar: "c")])[0]
        tombstone.deletedAt = Date(timeIntervalSince1970: 9)
        let cloudTombstone = ownMirrors(of: [ownEvent(id: "e", calendar: "c")])[0]
        cloudTombstone.deletedAt = Date(timeIntervalSince1970: 3)
        let cloudLive = ownMirrors(of: [ownEvent(id: "e", calendar: "c")])[0]

        XCTAssertTrue(OwnRecordUploadFilterPolicy.uploads(
            [tombstone], cloudByKey: [tombstone.mirrorKey: cloudTombstone], adoptedKeys: []
        ).isEmpty)
        XCTAssertEqual(OwnRecordUploadFilterPolicy.uploads(
            [tombstone], cloudByKey: [tombstone.mirrorKey: cloudLive], adoptedKeys: []
        ).count, 1)
        XCTAssertEqual(OwnRecordUploadFilterPolicy.uploads([tombstone], cloudByKey: [:], adoptedKeys: []).count, 1)
    }

    func testMacKeepsItsOwnMirrorsAndTheCloudCopiesOfTheRest() {
        let mine = ownMirrors(of: [ownEvent(id: "m", calendar: "mac-cal")])
        let stale = ownMirrors(of: [ownEvent(id: "m", calendar: "mac-cal", title: "Old")])
        let phoneOnly = ownMirrors(of: [ownEvent(id: "p", calendar: "on-my-iphone", external: "UID-9")])

        let persisted = OwnMirrorReconciliationPolicy.persistedOwnMirrors(generated: mine, cloud: stale + phoneOnly)

        XCTAssertEqual(persisted.map(\.title).sorted(), ["Dinner", "Dinner"])
        XCTAssertEqual(Set(persisted.map(\.mirrorKey)), Set((mine + phoneOnly).map(\.mirrorKey)))
    }
}

// MARK: - Settings that follow me to my other devices (pairing-sync-integrity 0013)

final class OwnSettingsRelayMergePolicyTests: XCTestCase {
    private let t1 = Date(timeIntervalSince1970: 1_000)
    private let t2 = Date(timeIntervalSince1970: 2_000)

    func testNewerPartWinsPartByPart() {
        var local = OwnRelayedSettings()
        local.defaultVisibility = .init(rawValue: EventVisibility.busyOnly.rawValue, updatedAt: t2)
        local.language = .init(rawValue: AppLanguage.english.rawValue, updatedAt: t1)
        var cloud = OwnRelayedSettings()
        cloud.defaultVisibility = .init(rawValue: EventVisibility.fullDetails.rawValue, updatedAt: t1)
        cloud.language = .init(rawValue: AppLanguage.chinese.rawValue, updatedAt: t2)

        let merged = OwnSettingsRelayMergePolicy.merge(local: local, cloud: cloud)

        XCTAssertEqual(merged.defaultVisibility?.rawValue, EventVisibility.busyOnly.rawValue)
        XCTAssertEqual(merged.language?.rawValue, AppLanguage.chinese.rawValue)
        XCTAssertTrue(OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: cloud))
    }

    func testNewerOwnZoneWinsAndFollowingAgainIsAnEdit() {
        let pinned = OwnRelayedSettings.OwnZone(mode: .pinned("Europe/London"), partnerID: "_a", updatedAt: t1)
        let following = OwnRelayedSettings.OwnZone(mode: .following, partnerID: "_a", updatedAt: t2)
        var local = OwnRelayedSettings()
        local.ownZone = following
        var cloud = OwnRelayedSettings()
        cloud.ownZone = pinned

        let merged = OwnSettingsRelayMergePolicy.merge(local: local, cloud: cloud)
        XCTAssertEqual(merged.ownZone, following)
        XCTAssertTrue(OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: cloud))
        XCTAssertEqual(OwnSettingsRelayMergePolicy.merge(local: cloud, cloud: local).ownZone, following)
        XCTAssertFalse(OwnSettingsRelayMergePolicy.needsUpload(merged: local, cloud: local))

        // An older version of the app rewrote the record without the part it doesn't know.
        let restored = OwnSettingsRelayMergePolicy.merge(local: local, cloud: .empty)
        XCTAssertEqual(restored.ownZone, following)
        XCTAssertTrue(OwnSettingsRelayMergePolicy.needsUpload(merged: restored, cloud: .empty))
    }

    func testARelayedOwnZoneIsTakenWhenNewerOrDifferentInTheSameSecond() {
        func zone(_ mode: OwnZoneReportPolicy.Mode, for partner: String = "_a", at date: Date) -> OwnRelayedSettings.OwnZone {
            .init(mode: mode, partnerID: partner, updatedAt: date)
        }
        let local = zone(.following, at: t1)
        let rows: [(String, OwnRelayedSettings.OwnZone, OwnRelayedSettings.OwnZone?, Bool)] = [
            ("nothing here", local, nil, true),
            ("newer", zone(.off, at: t2), local, true),
            ("older", local, zone(.off, at: t2), false),
            ("the same", local, local, false),
            ("same second, another mode", zone(.off, at: t1), local, true),
            ("same second, another person", zone(.following, for: "_b", at: t1), local, true)
        ]
        for (name, relayed, local, adopts) in rows {
            XCTAssertEqual(OwnSettingsRelayAdoptionPolicy.adoptsOwnZone(relayed: relayed, local: local), adopts, name)
        }
    }

    func testTieKeepsCloudAndNeedsNoWrite() {
        var local = OwnRelayedSettings()
        local.language = .init(rawValue: AppLanguage.english.rawValue, updatedAt: t1)
        var cloud = OwnRelayedSettings()
        cloud.language = .init(rawValue: AppLanguage.chinese.rawValue, updatedAt: t1)

        let merged = OwnSettingsRelayMergePolicy.merge(local: local, cloud: cloud)

        XCTAssertEqual(merged, cloud)
        XCTAssertFalse(OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: cloud))
    }

    func testMissingPartsAndReadPosition() {
        var local = OwnRelayedSettings()
        local.lastSeenActivityAt = t1
        var cloud = OwnRelayedSettings()
        cloud.lastSeenActivityAt = t2
        cloud.language = .init(rawValue: AppLanguage.chinese.rawValue, updatedAt: t1)

        let merged = OwnSettingsRelayMergePolicy.merge(local: local, cloud: cloud)

        XCTAssertEqual(merged.lastSeenActivityAt, t2)
        XCTAssertEqual(merged.language, cloud.language)
        XCTAssertEqual(OwnSettingsRelayMergePolicy.merge(local: local, cloud: nil), local)
        XCTAssertFalse(OwnSettingsRelayMergePolicy.needsUpload(merged: .empty, cloud: nil))
    }

    func testStampDropsFractionsOfASecond() {
        XCTAssertEqual(
            OwnSettingsRelayClock.stamp(Date(timeIntervalSince1970: 1_234.987)),
            Date(timeIntervalSince1970: 1_234)
        )
    }
}

final class CalendarSelectionRelayPolicyTests: XCTestCase {
    private func calendar(_ id: String, _ title: String, source: String) -> CalendarDescriptor {
        CalendarDescriptor(id: id, title: title, colorHex: "#000000", allowsContentModifications: true, sourceTitle: source)
    }

    private func ref(_ source: String, _ title: String) -> CalendarReference {
        CalendarReference(sourceTitle: source, title: title)
    }

    func testKeepsOtherDeviceCalendarsAndTakesThisDevicesChoiceForItsOwn() {
        let macCalendars = [
            calendar("mac-work", "Work", source: "iCloud"),
            calendar("mac-home", "Home", source: "iCloud")
        ]
        let relayed: Set = [ref("iCloud", "Work"), ref("On My iPhone", "ShareCal")]

        let result = CalendarSelectionRelayPolicy.references(
            relayed: relayed,
            localSelection: ["mac-home"],
            calendars: macCalendars
        )

        XCTAssertEqual(result, [ref("On My iPhone", "ShareCal"), ref("iCloud", "Home")])
    }

    func testMatchesByAccountAndTitleAndSkipsDuplicates() {
        let calendars = [
            calendar("a", "Family", source: "iCloud"),
            calendar("b", "Family", source: "someone@gmail.com"),
            calendar("c", "Work", source: "iCloud"),
            calendar("d", "Work", source: "iCloud")
        ]
        let relayed: Set = [ref("iCloud", "Family"), ref("iCloud", "Work"), ref("Exchange", "Team")]

        XCTAssertEqual(CalendarSelectionRelayPolicy.localIDs(for: relayed, calendars: calendars), ["a"])
        XCTAssertEqual(
            CalendarSelectionRelayPolicy.unavailable(relayed, calendars: calendars),
            [ref("Exchange", "Team"), ref("iCloud", "Work")]
        )
    }

    func testNothingMatchingKeepsTheLocalSelection() {
        let relayed = OwnRelayedSettings.Calendars(references: [ref("On My iPhone", "ShareCal")], updatedAt: .distantPast)
        XCTAssertNil(
            OwnSettingsRelayAdoptionPolicy.calendarSelection(
                relayed: relayed,
                calendars: [calendar("mac-sharecal", "ShareCal", source: "On My Mac")]
            )
        )
    }
}

final class SettingsStoreRelayTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDown() {
        for name in suiteNames { UserDefaults().removePersistentDomain(forName: name) }
        super.tearDown()
    }

    private func makeStore() -> SettingsStore {
        let name = "SettingsStoreRelayTests-\(UUID().uuidString)"
        suiteNames.append(name)
        return SettingsStore(defaults: UserDefaults(suiteName: name)!)
    }

    private let iPhoneCalendars = [
        CalendarDescriptor(id: "phone-work", title: "Work", colorHex: "#000000", allowsContentModifications: true, sourceTitle: "iCloud"),
        CalendarDescriptor(id: "phone-sharecal", title: "ShareCal", colorHex: "#000000", allowsContentModifications: true, sourceTitle: "On My iPhone")
    ]
    private let macCalendars = [
        CalendarDescriptor(id: "mac-work", title: "Work", colorHex: "#000000", allowsContentModifications: true, sourceTitle: "iCloud")
    ]

    func testSettingsMadeBeforeUpgradeReachANewDevice() {
        let phone = makeStore()
        phone.partnerShareOwnerID = "_partner"
        phone.partnerNoteName = "宝"
        phone.hasPromptedPartnerNoteForCurrentPairing = true
        phone.selectedCalendarIDs = ["phone-work", "phone-sharecal"]
        // Before this version nothing was stamped.
        phone.partnerNoteUpdatedAt = nil

        let uploaded = phone.relayedSettingsSnapshot(calendars: iPhoneCalendars)
        XCTAssertEqual(uploaded.partnerNote?.noteName, "宝")
        XCTAssertEqual(uploaded.partnerNote?.updatedAt, .distantPast)
        XCTAssertEqual(uploaded.calendars?.references.count, 2)

        let mac = makeStore()
        mac.adoptRelayedSettings(uploaded, calendars: macCalendars)
        XCTAssertEqual(mac.selectedCalendarIDs, ["mac-work"])
        XCTAssertEqual(mac.partnerNoteName, "", "the Mac doesn't know the partner yet")

        mac.partnerShareOwnerID = "_partner"
        mac.adoptRelayedSettings(uploaded, calendars: macCalendars)
        XCTAssertEqual(mac.partnerNoteName, "宝")
        XCTAssertTrue(mac.hasPromptedPartnerNoteForCurrentPairing)
        XCTAssertTrue(mac.hasShownPairingSafetyNoticeForCurrentPairing)
    }

    func testAdoptedCopyIsNotWrittenBack() {
        let phone = makeStore()
        phone.partnerShareOwnerID = "_partner"
        phone.partnerNoteName = "宝"
        phone.hasPromptedPartnerNoteForCurrentPairing = true
        phone.toggleCalendarSelection("phone-work", isSelected: true)
        phone.defaultVisibility = .busyOnly
        let cloud = phone.relayedSettingsSnapshot(calendars: iPhoneCalendars)

        let mac = makeStore()
        mac.partnerShareOwnerID = "_partner"
        mac.adoptRelayedSettings(cloud, calendars: macCalendars)
        let merged = OwnSettingsRelayMergePolicy.merge(local: mac.relayedSettingsSnapshot(calendars: macCalendars), cloud: cloud)

        XCTAssertEqual(mac.defaultVisibility, .busyOnly)
        XCTAssertFalse(OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: cloud))
    }

    func testOwnNewerEditIsKeptAndOlderCopyIgnored() {
        let mac = makeStore()
        mac.defaultVisibility = .titleAndLocation
        var older = OwnRelayedSettings()
        older.defaultVisibility = .init(rawValue: EventVisibility.busyOnly.rawValue, updatedAt: Date(timeIntervalSince1970: 1))

        mac.adoptRelayedSettings(older, calendars: nil)

        XCTAssertEqual(mac.defaultVisibility, .titleAndLocation)
        XCTAssertNotNil(mac.defaultVisibilityUpdatedAt)
    }

    func testAutomaticShareCalSelectionIsNotAnEdit() {
        let mac = makeStore()
        mac.selectedCalendarIDs = ["mac-work"]
        XCTAssertNil(mac.calendarSelectionUpdatedAt)

        mac.toggleCalendarSelection("mac-work", isSelected: false)
        XCTAssertNotNil(mac.calendarSelectionUpdatedAt)
    }

    /// One sync's relay, as `SyncCoordinator.relayOwnSettings` does it. Returns the cloud copy.
    private func relay(_ store: SettingsStore, _ calendars: [CalendarDescriptor], cloud: OwnRelayedSettings?) -> OwnRelayedSettings {
        let merged = OwnSettingsRelayMergePolicy.merge(
            local: store.relayedSettingsSnapshot(calendars: calendars, cloudCalendars: cloud?.calendars),
            cloud: cloud
        )
        store.adoptRelayedSettings(merged, calendars: calendars)
        store.rememberRelayedCalendars(merged, calendars: calendars)
        return merged
    }

    /// Edit times are whole seconds; later edits in a test need a later one.
    private func toggle(_ store: SettingsStore, _ calendarID: String, _ isSelected: Bool, at seconds: TimeInterval) {
        store.toggleCalendarSelection(calendarID, isSelected: isSelected)
        store.calendarSelectionUpdatedAt = Date(timeIntervalSince1970: seconds)
    }

    func testUncheckingTheLastCalendarReachesMyOtherDevice() {
        for phoneUnchecks in [true, false] {
            let phone = makeStore()
            let mac = makeStore()
            toggle(phone, "phone-work", true, at: 100)
            var cloud = relay(phone, iPhoneCalendars, cloud: nil)
            cloud = relay(mac, macCalendars, cloud: cloud)
            XCTAssertEqual(mac.selectedCalendarIDs, ["mac-work"])

            if phoneUnchecks {
                toggle(phone, "phone-work", false, at: 200)
                cloud = relay(phone, iPhoneCalendars, cloud: cloud)
                cloud = relay(mac, macCalendars, cloud: cloud)
            } else {
                // The iPhone made the selection, so it never adopted one.
                toggle(mac, "mac-work", false, at: 200)
                cloud = relay(mac, macCalendars, cloud: cloud)
                cloud = relay(phone, iPhoneCalendars, cloud: cloud)
            }

            XCTAssertEqual(cloud.calendars?.references, [], "phoneUnchecks=\(phoneUnchecks)")
            XCTAssertEqual(phone.selectedCalendarIDs, [], "phoneUnchecks=\(phoneUnchecks)")
            XCTAssertEqual(mac.selectedCalendarIDs, [], "phoneUnchecks=\(phoneUnchecks)")
            // Nothing left to say: neither device writes the record again.
            XCTAssertEqual(relay(phone, iPhoneCalendars, cloud: cloud), cloud)
            XCTAssertEqual(relay(mac, macCalendars, cloud: cloud), cloud)
        }
    }

    func testUncheckingHereKeepsWhatOnlyMyOtherDeviceHas() {
        let phone = makeStore()
        toggle(phone, "phone-sharecal", true, at: 100)
        var cloud = relay(phone, iPhoneCalendars, cloud: nil)
        // Edited before its first relay, and the iPhone's own calendar isn't on the Mac.
        let mac = makeStore()
        toggle(mac, "mac-work", false, at: 200)
        cloud = relay(mac, macCalendars, cloud: cloud)

        XCTAssertEqual(cloud.calendars?.references, [CalendarReference(sourceTitle: "On My iPhone", title: "ShareCal")])
        _ = relay(phone, iPhoneCalendars, cloud: cloud)
        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-sharecal"])
    }

    func testNoteForAnotherPartnerIsIgnored() {
        let mac = makeStore()
        mac.partnerShareOwnerID = "_new"
        var relayed = OwnRelayedSettings()
        relayed.partnerNote = .init(partnerID: "_old", noteName: "前任", avatarOverride: nil, updatedAt: Date(timeIntervalSince1970: 5))

        mac.adoptRelayedSettings(relayed, calendars: nil)

        XCTAssertEqual(mac.partnerNoteName, "")
        XCTAssertFalse(mac.hasPromptedPartnerNoteForCurrentPairing)
    }
}

final class OwnEventCloudOnlyMirrorTests: XCTestCase {
    private func mirror(key: String, calendarTitle: String, start: TimeInterval, deleted: Bool = false) -> EventMirror {
        EventMirror(
            id: key,
            ownerMemberID: "me",
            mirrorKey: key,
            sourceCalendarID: "phone-\(calendarTitle)",
            sourceCalendarTitle: calendarTitle,
            occurrenceStartDate: Date(timeIntervalSince1970: start),
            startDate: Date(timeIntervalSince1970: start),
            endDate: Date(timeIntervalSince1970: start + 60),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Singapore",
            title: key,
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: deleted ? Date(timeIntervalSince1970: 0) : nil,
            cloudKitRecordName: key
        )
    }

    func testShowsOnlyLiveCopiesFromCalendarsThisDeviceDoesntShow() {
        let week = DateInterval(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 10_000))
        let shown = mirror(key: "shown", calendarTitle: "Work", start: 100)
        let persisted = [
            shown,
            mirror(key: "phone-only", calendarTitle: "ShareCal", start: 200),
            mirror(key: "edited-here", calendarTitle: "Work", start: 300),
            mirror(key: "gone", calendarTitle: "ShareCal", start: 400, deleted: true),
            mirror(key: "next-week", calendarTitle: "ShareCal", start: 20_000)
        ]

        let result = OwnEventTwinPolicy.cloudOnlyMirrors(
            display: [shown],
            persistedOwn: persisted,
            localCalendarTitles: ["Work"],
            in: week
        )

        XCTAssertEqual(result.map(\.mirrorKey), ["phone-only"])
    }
}

final class PairingDateRelayTests: XCTestCase {
    private var suiteNames: [String] = []
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    override func tearDown() {
        for name in suiteNames { UserDefaults().removePersistentDomain(forName: name) }
        super.tearDown()
    }

    private func makeStore() -> SettingsStore {
        let name = "PairingDateRelayTests-\(UUID().uuidString)"
        suiteNames.append(name)
        return SettingsStore(defaults: UserDefaults(suiteName: name)!)
    }

    private func day(_ value: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: value))!
    }

    func testSamePartnerKeepsTheEarliestDay() {
        let phone = OwnRelayedSettings.Pairing(partnerID: "_partner", date: day(1))
        let mac = OwnRelayedSettings.Pairing(partnerID: "_partner", date: day(24))
        XCTAssertEqual(PairingDateRelayPolicy.merge(mac, phone, clearedAt: nil, calendar: calendar), phone)
        XCTAssertEqual(PairingDateRelayPolicy.merge(phone, mac, clearedAt: nil, calendar: calendar), phone)
    }

    func testNewPartnerReplacesTheOldPairing() {
        let old = OwnRelayedSettings.Pairing(partnerID: "_old", date: day(1))
        let new = OwnRelayedSettings.Pairing(partnerID: "_new", date: day(20))
        XCTAssertEqual(PairingDateRelayPolicy.merge(new, old, clearedAt: nil, calendar: calendar), new)
    }

    func testPairingFromBeforeUnpairIsDropped() {
        let old = OwnRelayedSettings.Pairing(partnerID: "_partner", date: day(1))
        let again = OwnRelayedSettings.Pairing(partnerID: "_partner", date: day(20))
        let clearedAt = day(20).addingTimeInterval(3_600)
        XCTAssertEqual(PairingDateRelayPolicy.merge(again, old, clearedAt: clearedAt, calendar: calendar), again)
        XCTAssertNil(PairingDateRelayPolicy.merge(nil, old, clearedAt: clearedAt, calendar: calendar))
    }

    func testNewDeviceTakesTheIPhoneDayOverItsOwnFirstSync() {
        let phone = makeStore()
        phone.partnerShareOwnerID = "_partner"
        phone.pairingDate = day(1)
        let uploaded = phone.relayedSettingsSnapshot(calendars: nil)
        XCTAssertEqual(uploaded.pairing, .init(partnerID: "_partner", date: day(1)))

        let mac = makeStore()
        mac.adoptRelayedSettings(uploaded, calendars: nil)
        XCTAssertNil(mac.pairingDate, "the partner isn't known yet")

        mac.partnerShareOwnerID = "_partner"
        mac.markPairingDateIfNeeded(at: day(24), calendar: calendar)
        mac.adoptRelayedSettings(uploaded, calendars: nil)
        XCTAssertEqual(mac.pairingDate, day(1))

        let merged = OwnSettingsRelayMergePolicy.merge(
            local: mac.relayedSettingsSnapshot(calendars: nil),
            cloud: uploaded,
            calendar: calendar
        )
        XCTAssertFalse(OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: uploaded))
    }

    func testRecoveredDayIsReplacedAndNeverRelayed() {
        let mac = makeStore()
        mac.partnerShareOwnerID = "_partner"
        // The share root was made when the invitation went out, before the partner accepted.
        mac.setRecoveredPairingDate(day(1))
        XCTAssertNil(mac.relayedSettingsSnapshot(calendars: nil).pairing)

        var relayed = OwnRelayedSettings()
        relayed.pairing = .init(partnerID: "_partner", date: day(3))
        mac.adoptRelayedSettings(relayed, calendars: nil)
        XCTAssertEqual(mac.pairingDate, day(3))
        XCTAssertFalse(mac.pairingDateIsRecovered)
    }

    func testOtherPartnersDayIsNotAdopted() {
        let mac = makeStore()
        mac.partnerShareOwnerID = "_new"
        mac.pairingDate = day(20)
        var relayed = OwnRelayedSettings()
        relayed.pairing = .init(partnerID: "_old", date: day(1))
        mac.adoptRelayedSettings(relayed, calendars: nil)
        XCTAssertEqual(mac.pairingDate, day(20))
    }

    func testClearStampedElsewhereDoesNotEndAConfirmedPairing() {
        let pairing = OwnRelayedSettings.Pairing(partnerID: "_partner", date: day(1))
        let clearedAt = day(25).addingTimeInterval(8 * 3_600)
        XCTAssertNil(PairingDateRelayPolicy.merge(pairing, nil, clearedAt: clearedAt, calendar: calendar))

        var confirmed = pairing
        confirmed.confirmedAt = clearedAt.addingTimeInterval(60)
        XCTAssertEqual(PairingDateRelayPolicy.merge(confirmed, nil, clearedAt: clearedAt, calendar: calendar), confirmed)
        // Same partner: the earliest day, with the latest confirmation of the two.
        let mac = OwnRelayedSettings.Pairing(partnerID: "_partner", date: day(24), confirmedAt: clearedAt.addingTimeInterval(120))
        XCTAssertEqual(
            PairingDateRelayPolicy.merge(mac, confirmed, clearedAt: clearedAt, calendar: calendar),
            .init(partnerID: "_partner", date: day(1), confirmedAt: clearedAt.addingTimeInterval(120))
        )
    }

    func testConfirmsOnlyWhenTheSamePartnerIsStillThere() {
        let clearedAt = day(25).addingTimeInterval(8 * 3_600)
        let now = day(25).addingTimeInterval(16 * 3_600)
        func confirm(
            previous: String? = "_partner",
            resolved: String? = "_partner",
            conflict: Bool = false,
            date: Date? = nil,
            recovered: Bool = false,
            cleared: Date?? = nil,
            confirmedAt: Date? = nil
        ) -> Date? {
            PairingDateRelayPolicy.confirmation(
                previousPartnerID: previous,
                resolvedPartnerID: resolved,
                hasConflict: conflict,
                pairingDate: date ?? day(1),
                pairingDateIsRecovered: recovered,
                clearedAt: cleared ?? clearedAt,
                confirmedAt: confirmedAt,
                now: now,
                calendar: calendar
            )
        }
        XCTAssertEqual(confirm(), now)
        XCTAssertNil(confirm(confirmedAt: now), "confirmed once is enough")
        XCTAssertNil(confirm(cleared: .some(nil)), "nothing on record")
        XCTAssertNil(confirm(date: day(26)), "paired after the clear: already live")
        XCTAssertNil(confirm(previous: nil), "a new device doesn't vouch for a pairing it didn't hold")
        XCTAssertNil(confirm(resolved: nil), "the partner left")
        XCTAssertNil(confirm(resolved: "_other"), "a different person")
        XCTAssertNil(confirm(conflict: true))
        XCTAssertNil(confirm(recovered: true), "a share-root date isn't a seen day")
    }

    func testMacTakesTheIPhoneDayAfterAStrayClear() {
        // One of my devices stamped an unpair the iPhone never went through.
        var cloud = OwnRelayedSettings()
        cloud.pairingClearedAt = day(25).addingTimeInterval(8 * 3_600)

        let phone = makeStore()
        phone.partnerShareOwnerID = "_partner"
        phone.pairingDate = day(1)
        phone.adoptRelayedSettings(cloud, calendars: nil)
        var merged = OwnSettingsRelayMergePolicy.merge(local: phone.relayedSettingsSnapshot(calendars: nil), cloud: cloud, calendar: calendar)
        XCTAssertNil(merged.pairing, "before the fix the iPhone's day stopped travelling here")

        phone.pairingConfirmedAt = PairingDateRelayPolicy.confirmation(
            previousPartnerID: "_partner",
            resolvedPartnerID: "_partner",
            hasConflict: false,
            pairingDate: phone.pairingDate,
            pairingDateIsRecovered: phone.pairingDateIsRecovered,
            clearedAt: phone.pairingClearedAt,
            confirmedAt: phone.pairingConfirmedAt,
            now: day(25).addingTimeInterval(16 * 3_600),
            calendar: calendar
        )
        merged = OwnSettingsRelayMergePolicy.merge(local: phone.relayedSettingsSnapshot(calendars: nil), cloud: merged, calendar: calendar)
        XCTAssertEqual(merged.pairing?.date, day(1))
        XCTAssertTrue(OwnSettingsRelayMergePolicy.needsUpload(merged: merged, cloud: cloud))

        let mac = makeStore()
        mac.partnerShareOwnerID = "_partner"
        mac.setRecoveredPairingDate(day(24))
        mac.adoptRelayedSettings(merged, calendars: nil)
        XCTAssertEqual(mac.pairingDate, day(1))
        XCTAssertFalse(mac.pairingDateIsRecovered)
        let macMerged = OwnSettingsRelayMergePolicy.merge(local: mac.relayedSettingsSnapshot(calendars: nil), cloud: merged, calendar: calendar)
        XCTAssertFalse(OwnSettingsRelayMergePolicy.needsUpload(merged: macMerged, cloud: merged), "the Mac doesn't write it back")
    }

    func testUnpairStampsTheClearTime() {
        let phone = makeStore()
        phone.partnerShareOwnerID = "_partner"
        phone.pairingDate = day(1)
        phone.clearPairingState()
        XCTAssertNil(phone.pairingDate)
        XCTAssertNotNil(phone.pairingClearedAt)
        XCTAssertNil(phone.relayedSettingsSnapshot(calendars: nil).pairing)
    }
}

final class EventTombstonePurgePolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 10_000_000)
    private var old: Date { now.addingTimeInterval(-EventTombstonePurgePolicy.retention) }
    private var recent: Date { now.addingTimeInterval(-EventTombstonePurgePolicy.retention + 1) }

    func testPurgesOnlyTombstonesPastRetention() {
        let expired = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [
                mirror(key: "live"),
                mirror(key: "old", deletedAt: old),
                mirror(key: "recent", deletedAt: recent),
                mirror(key: "future", deletedAt: now.addingTimeInterval(3_600))
            ],
            cloudOwnMirrors: nil,
            liveKeys: ["live"],
            confirmedKeys: [],
            ownCalendarIDs: ["sharecal"],
            now: now
        )

        XCTAssertEqual(expired.map(\.mirrorKey), ["old"])
    }

    func testDevicePurgesOnlyTheTombstonesItLooksAfter() {
        // My other device's tombstones (written from its calendars, never confirmed here).
        let expired = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [mirror(key: "old", deletedAt: old)],
            cloudOwnMirrors: [mirror(key: "cloud-old", deletedAt: old)],
            liveKeys: [],
            confirmedKeys: [],
            ownCalendarIDs: ["mac-calendar"],
            now: now
        )
        XCTAssertTrue(expired.isEmpty)

        // One it uploaded itself, though last written from the other device's calendar.
        let confirmed = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [mirror(key: "old", deletedAt: old)],
            cloudOwnMirrors: [mirror(key: "cloud-old", deletedAt: old)],
            liveKeys: [],
            confirmedKeys: ["old"],
            ownCalendarIDs: ["mac-calendar"],
            now: now
        )
        XCTAssertEqual(confirmed.map(\.mirrorKey), ["old"])
    }

    func testReinstallSweepsTombstonesFoundInTheCloudOnce() {
        let expired = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [mirror(key: "both", deletedAt: old)],
            cloudOwnMirrors: [
                mirror(key: "both", deletedAt: old),
                mirror(key: "cloud-only", deletedAt: old),
                mirror(key: "cloud-recent", deletedAt: recent)
            ],
            liveKeys: [],
            confirmedKeys: [],
            ownCalendarIDs: ["sharecal"],
            now: now
        )

        XCTAssertEqual(expired.map(\.mirrorKey), ["both", "cloud-only"])
    }

    func testRecordOfAnEventThatExistsAgainStays() {
        // The event is back in the calendar (this sync re-uploads it live), or one of
        // the two copies still shows it live or freshly deleted.
        let expired = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [
                mirror(key: "back", deletedAt: old),
                mirror(key: "cloud-live", deletedAt: old),
                mirror(key: "cloud-redeleted", deletedAt: old)
            ],
            cloudOwnMirrors: [
                mirror(key: "cloud-live"),
                mirror(key: "cloud-redeleted", deletedAt: recent)
            ],
            liveKeys: ["back"],
            confirmedKeys: [],
            ownCalendarIDs: ["sharecal"],
            now: now
        )

        XCTAssertTrue(expired.isEmpty)
    }

    func testCommentsOfPurgedEventsGoWithThem() {
        let comments = [
            EventComment(eventMirrorID: "old", authorMemberID: "_me", body: "mine", createdAt: now),
            EventComment(eventMirrorID: "old", authorMemberID: "_partner", body: "theirs", createdAt: now),
            EventComment(eventMirrorID: "live", authorMemberID: "_partner", body: "stays", createdAt: now)
        ]

        let purged = EventTombstonePurgePolicy.commentsToPurge(comments, purged: [mirror(key: "old", deletedAt: old)])

        XCTAssertEqual(purged.map(\.body), ["mine", "theirs"])
    }

    private func mirror(key: String, deletedAt: Date? = nil) -> EventMirror {
        EventMirror(
            id: key,
            ownerMemberID: "_me",
            mirrorKey: key,
            sourceCalendarID: "sharecal",
            sourceCalendarTitle: "ShareCal",
            occurrenceStartDate: Date(timeIntervalSince1970: 100),
            startDate: Date(timeIntervalSince1970: 100),
            endDate: Date(timeIntervalSince1970: 160),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai",
            title: "Event",
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: deletedAt,
            cloudKitRecordName: key
        )
    }
}

/// Unchecking a calendar (pairing-sync-integrity decision 0026).
final class CalendarWithdrawalPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 50_000)
    private let home = CalendarDescriptor(
        id: "phone-home", title: "Home", colorHex: "#000000", allowsContentModifications: true, sourceTitle: "iCloud"
    )
    private let work = CalendarDescriptor(
        id: "phone-work", title: "Work", colorHex: "#000000", allowsContentModifications: true, sourceTitle: "iCloud"
    )
    /// A second "Home" in the same account: no reference can name either of them.
    private let otherHome = CalendarDescriptor(
        id: "phone-home-2", title: "Home", colorHex: "#000000", allowsContentModifications: true, sourceTitle: "iCloud"
    )
    private let dinner = ownEvent(id: "dinner", calendar: "phone-home")
    private let meeting = ownEvent(id: "meeting", calendar: "phone-work", external: "UID-2", title: "Meeting")

    private func shadows(
        of events: [CalendarSourceEvent],
        keptKeys: [String: String] = [:],
        isTombstone: Bool = false
    ) -> [LocalEventShadow] {
        let shadows = EventMirrorService().makeShadows(
            from: events,
            selectedCalendarIDs: Set(events.map(\.calendarIdentifier)),
            uploadedAt: Date(timeIntervalSince1970: 10),
            keptKeys: keptKeys
        )
        shadows.forEach { $0.isTombstone = isTombstone }
        return shadows
    }

    private func plan(
        cloud: [EventMirror],
        generated: [EventMirror] = [],
        shadows: [LocalEventShadow],
        shared: Set<String>,
        calendars: [CalendarDescriptor]? = nil,
        isDeliberate: Bool = true
    ) -> CalendarWithdrawalPolicy.Plan {
        CalendarWithdrawalPolicy.plan(
            cloudOwnMirrors: cloud,
            generated: generated,
            currentKeys: Set(generated.map(\.mirrorKey)),
            shadows: shadows,
            sharedCalendarIDs: shared,
            calendars: calendars ?? [home, work],
            selectionIsDeliberate: isDeliberate,
            syncStartedAt: now
        )
    }

    func testUncheckedCalendarIsMissedByTheDeletionCheckAndWithdrawn() {
        let cloud = ownMirrors(of: [dinner, meeting])
        let uploaded = shadows(of: [dinner, meeting])
        let generated = ownMirrors(of: [meeting])

        // Why the partner kept seeing them: nothing here counts as deleted.
        XCTAssertTrue(EventMirrorService().deletedShadows(
            existingEventKeys: Set(generated.map(\.mirrorKey)),
            shadows: uploaded,
            selectedCalendarIDs: ["phone-work"]
        ).isEmpty)

        let result = plan(cloud: cloud, generated: generated, shadows: uploaded, shared: ["phone-work"])
        XCTAssertEqual(result.withdrawals.map(\.mirrorKey), [cloud[0].mirrorKey])
        XCTAssertTrue(result.restorations.isEmpty)
    }

    func testWithdrawnCopySaysNothingAboutTheEvent() {
        let mirror = ownMirrors(of: [dinner])[0]
        mirror.location = "Cafe"
        mirror.notes = "Bring notes"
        mirror.urlString = "https://example.com"

        let withdrawn = mirror.withdrawn(at: now)
        XCTAssertTrue(withdrawn.isWithdrawn)
        XCTAssertFalse(mirror.isWithdrawn)
        XCTAssertEqual(withdrawn.title, "Busy")
        XCTAssertEqual(withdrawn.sourceCalendarTitle, "")
        XCTAssertNil(withdrawn.location)
        XCTAssertNil(withdrawn.notes)
        XCTAssertNil(withdrawn.urlString)
        XCTAssertEqual(withdrawn.mirrorKey, mirror.mirrorKey)
        XCTAssertEqual(withdrawn.cloudKitRecordName, mirror.cloudKitRecordName)
        XCTAssertEqual(withdrawn.stableKey, mirror.stableKey)
    }

    func testRecordLastWrittenByMyMacIsWithdrawnOnceForACalendarTheSelectionCarries() {
        let cloud = ownMirrors(of: [dinner])
        cloud[0].sourceCalendarID = "mac-home"

        XCTAssertEqual(plan(cloud: cloud, shadows: shadows(of: [dinner]), shared: ["phone-work"]).withdrawals.count, 1)
        // The Mac put it back: it still shares it, so the two don't take turns.
        XCTAssertTrue(plan(
            cloud: cloud, shadows: shadows(of: [dinner], isTombstone: true), shared: ["phone-work"]
        ).withdrawals.isEmpty)
        // Never seen here: a calendar only the Mac has.
        XCTAssertTrue(plan(cloud: cloud, shadows: [], shared: ["phone-work"]).withdrawals.isEmpty)
    }

    func testCalendarTheSelectionCannotNameOnlyTakesBackWhatThisDeviceWroteLast() {
        let calendars = [home, otherHome, work]
        let cloud = ownMirrors(of: [dinner])
        XCTAssertEqual(
            plan(cloud: cloud, shadows: shadows(of: [dinner]), shared: ["phone-work"], calendars: calendars).withdrawals.count,
            1
        )
        cloud[0].sourceCalendarID = "mac-home"
        XCTAssertTrue(
            plan(cloud: cloud, shadows: shadows(of: [dinner]), shared: ["phone-work"], calendars: calendars).withdrawals.isEmpty
        )
    }

    func testCalendarGoneFromThisDeviceIsNotUnchecked() {
        let result = plan(
            cloud: ownMirrors(of: [dinner]), shadows: shadows(of: [dinner]), shared: ["phone-work"], calendars: [work]
        )
        XCTAssertTrue(result.withdrawals.isEmpty)
        XCTAssertTrue(result.settledShadowKeys.isEmpty)
    }

    func testReinstallOnlyWithdrawsByASelectionAPersonMade() {
        let cloud = ownMirrors(of: [dinner])
        XCTAssertTrue(plan(cloud: cloud, shadows: [], shared: ["sharecal"], isDeliberate: false).withdrawals.isEmpty)
        XCTAssertEqual(plan(cloud: cloud, shadows: [], shared: ["phone-work"]).withdrawals.count, 1)
    }

    func testDeviceStillSharingTheEventPutsItBack() {
        let mine = ownMirrors(of: [dinner])
        let earlier = [mine[0].withdrawn(at: now.addingTimeInterval(-60))]
        let result = plan(cloud: earlier, generated: mine, shadows: shadows(of: [dinner]), shared: ["phone-home"])
        XCTAssertEqual(result.restorations.map(\.title), ["Dinner"])
        XCTAssertTrue(result.settledShadowKeys.isEmpty)

        // Withdrawn while this sync ran: the unchecking may be on its way here.
        let justNow = [mine[0].withdrawn(at: now.addingTimeInterval(5))]
        XCTAssertTrue(plan(
            cloud: justNow, generated: mine, shadows: shadows(of: [dinner]), shared: ["phone-home"]
        ).restorations.isEmpty)

        // Deleted on the other device, not withdrawn: stays deleted.
        let deleted = ownMirrors(of: [dinner])
        deleted[0].deletedAt = now.addingTimeInterval(-60)
        XCTAssertTrue(plan(
            cloud: deleted, generated: mine, shadows: shadows(of: [dinner]), shared: ["phone-home"]
        ).restorations.isEmpty)
    }

    func testDeviceThatDidNotWithdrawForgetsItsUploadSoCheckingAgainUploads() {
        let local = ownMirrors(of: [dinner])
        let uploaded = shadows(of: [dinner])
        let withdrawn = [local[0].withdrawn(at: now.addingTimeInterval(-60))]

        let result = plan(cloud: withdrawn, shadows: uploaded, shared: ["phone-work"])
        XCTAssertEqual(result.settledShadowKeys, [local[0].mirrorKey])
        XCTAssertEqual(result.settledMirrors.map(\.mirrorKey), [local[0].mirrorKey])
        // Also once the 30 days are over and the record itself is gone.
        XCTAssertEqual(plan(cloud: [], shadows: uploaded, shared: ["phone-work"]).settledShadowKeys, [local[0].mirrorKey])

        XCTAssertEqual(CloudKitMirrorSyncPolicy.mirrorsNeedingUpload(
            local,
            activeShadows: shadows(of: [dinner]),
            existingShadows: shadows(of: [dinner], isTombstone: true),
            existingLocalMirrors: withdrawn
        ).count, 1)
    }

    func testMovedEventFindsItsRecordWhenItsCalendarIsCheckedAgain() {
        let oldKey = EventMirrorKeyPolicy.makeMirrorKey(for: dinner)
        let moved = ownEvent(id: "dinner", calendar: "phone-home", start: 9_000)
        let movedKey = EventMirrorKeyPolicy.makeMirrorKey(for: moved)
        let kept = [movedKey: oldKey]
        let gone = shadows(of: [moved], keptKeys: kept, isTombstone: true)
        let live = ownMirrors(of: [moved], keptKeys: kept)

        XCTAssertEqual(
            EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                [moved], existingShadows: gone, existingMirrors: [live[0].withdrawn(at: now)]
            ),
            kept
        )
        live[0].deletedAt = now
        XCTAssertTrue(EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
            [moved], existingShadows: gone, existingMirrors: live
        ).isEmpty, "a deleted event's name is still not reused")
    }

    func testMyOtherDeviceTakesAWithdrawnRecordBackInsteadOfHoldingTheEvent() {
        let macEvent = ownEvent(id: "mac-dinner", calendar: "mac-home")
        let withdrawn = ownMirrors(of: [dinner])[0].withdrawn(at: now)
        for onMac in [true, false] {
            let result = OwnRecordAdoptionPolicy.resolve(
                events: [macEvent],
                stableKeys: EventStableKeyPolicy.stableKeys(for: [macEvent]),
                keptKeys: [:],
                confirmedKeys: [],
                cloudOwnMirrors: [withdrawn],
                cloudCoversWholeZone: onMac,
                mayStartNewRecords: true,
                isRunningOnMac: onMac
            )
            XCTAssertEqual(result.keptKeys, [EventMirrorKeyPolicy.makeMirrorKey(for: macEvent): withdrawn.mirrorKey])
            XCTAssertTrue(result.heldKeys.isEmpty)
            XCTAssertTrue(result.adoptedKeys.isEmpty, "the withdrawn copy must be written over")
        }
    }

    func testRelayedSelectionLeavesUnnamedCalendarsCheckedAndFollowsAnUnchecking() {
        func adopted(_ references: [CalendarReference], local: Set<String>, previous: Set<CalendarReference>) -> Set<String>? {
            OwnSettingsRelayAdoptionPolicy.calendarSelection(
                relayed: .init(references: references, updatedAt: now),
                calendars: [home, otherHome, work],
                localSelection: local,
                previousReferences: previous
            )
        }
        let workReference = CalendarReference(sourceTitle: "iCloud", title: "Work")
        let elsewhere = CalendarReference(sourceTitle: "On My iPhone", title: "ShareCal")

        XCTAssertEqual(adopted([workReference], local: ["phone-home"], previous: []), ["phone-work", "phone-home"])
        XCTAssertEqual(
            adopted([elsewhere], local: ["phone-home", "phone-work"], previous: [elsewhere, workReference]),
            ["phone-home"]
        )
        XCTAssertNil(adopted([elsewhere], local: ["phone-work"], previous: [elsewhere]), "never relayed, so never unchecked")
    }
}
