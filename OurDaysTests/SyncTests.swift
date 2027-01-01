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
    private let defaultNow = Date(timeIntervalSince1970: 100)

    private func resolve(
        _ events: [CalendarSourceEvent],
        cloud: [EventMirror],
        confirmed: Set<String> = [],
        confirmedTombstones: Set<String> = [],
        keptKeys: [String: String] = [:],
        wholeZone: Bool = true,
        ownCalendars: Set<String> = [],
        now: Date? = nil
    ) -> OwnRecordAdoptionPolicy.Result {
        OwnRecordAdoptionPolicy.resolve(
            events: events,
            ownerMemberID: "_me",
            stableKeys: EventStableKeyPolicy.stableKeys(for: events),
            keptKeys: keptKeys,
            confirmedKeys: confirmed,
            confirmedTombstoneKeys: confirmedTombstones,
            cloudOwnMirrors: cloud,
            cloudCoversWholeZone: wholeZone,
            ownCalendarIDs: ownCalendars,
            now: now ?? defaultNow
        )
    }

    private let phone = ownEvent(id: "phone-event", calendar: "phone-cal")
    private let mac = ownEvent(id: "mac-event", calendar: "mac-cal")

    func testMacTakesTheIPhonesRecordForTheSameEvent() {
        // Upgraded devices derive the same `e1:` default record name directly; first sight
        // still marks it adopted so Mac doesn't overwrite iPhone's newer cloud copy.
        let uploaded = ownMirrors(of: [phone])
        let result = resolve([mac], cloud: uploaded, ownCalendars: ["mac-cal"])

        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let macDefault = EventMirrorKeyPolicy.defaultRecordName(for: mac, ownerMemberID: "_me")
        XCTAssertEqual(macDefault, uploaded[0].mirrorKey)
        XCTAssertNil(result.keptKeys[macKey])
        XCTAssertEqual(result.adoptedKeys, [uploaded[0].mirrorKey])
        XCTAssertTrue(result.heldKeys.isEmpty)

        // Legacy unprefixed iPhone records (`cal:ev:epoch`) are still adopted via keptKeys.
        let phoneKey = EventMirrorKeyPolicy.makeMirrorKey(for: phone)
        let legacyUploaded = ownMirrors(of: [phone], keptKeys: [phoneKey: phoneKey])
        let legacyResult = resolve([mac], cloud: legacyUploaded, ownCalendars: ["mac-cal"])
        XCTAssertEqual(legacyResult.keptKeys[macKey], phoneKey)
        XCTAssertEqual(legacyResult.adoptedKeys, [phoneKey])
    }

    func testMacStartsAnOpaqueRecordForAnEventOnlyItHasWithoutMacPrefix() {
        let result = resolve([mac], cloud: [])
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let macDefault = EventMirrorKeyPolicy.defaultRecordName(for: mac, ownerMemberID: "_me")
        XCTAssertTrue(macDefault.hasPrefix(EventMirrorKeyPolicy.externalOpaquePrefix))
        XCTAssertNil(result.keptKeys[macKey], "no mac: prefix is minted for new records")
        XCTAssertTrue(result.adoptedKeys.isEmpty)

        // Existing legacy `mac:` records kept in the name book remain intact when alone.
        let again = resolve([mac], cloud: [], keptKeys: [macKey: "mac:\(macKey)"])
        XCTAssertEqual(again.keptKeys[macKey], "mac:\(macKey)")
    }

    func testEventDeletedOnTheOtherDeviceIsHeldNotRevived() {
        let deleted = ownMirrors(of: [phone])
        deleted[0].deletedAt = Date(timeIntervalSince1970: 5)
        let result = resolve([mac], cloud: deleted)
        let macDefault = EventMirrorKeyPolicy.defaultRecordName(for: mac, ownerMemberID: "_me")
        XCTAssertEqual(result.heldKeys, [macDefault])
    }

    func testMacMovesToTheIPhonesRecordWhenBothStartedOne() {
        let macLocal = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let macKey = "mac:\(macLocal)"
        let macRecord = ownMirrors(of: [mac], keptKeys: [macLocal: macKey])
        let phoneRecord = ownMirrors(of: [phone])

        let result = resolve(
            [mac],
            cloud: macRecord + phoneRecord,
            confirmed: [macKey],
            keptKeys: [macLocal: macKey]
        )

        // Moving onto its own `e1:` default removes the legacy `mac:` override from keptKeys.
        XCTAssertNil(result.keptKeys[macLocal])
        XCTAssertEqual(result.yieldedKeys, [macKey])
        XCTAssertTrue(result.adoptedKeys.isEmpty, "a move between known records uploads as usual")
    }

    func testIPhoneKeepsItsRecordAndTakesTheMacsForANewEvent() {
        let phoneKey = EventMirrorKeyPolicy.makeMirrorKey(for: phone)
        let macRecord = ownMirrors(of: [mac], keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: mac): "mac:x"])

        // Without a whole-zone read a confirmed legacy record stays put, neither moving to
        // the Mac's nor holding the upload back.
        let confirmedPhone = resolve(
            [phone],
            cloud: macRecord,
            confirmed: [phoneKey],
            keptKeys: [phoneKey: phoneKey],
            wholeZone: false
        )
        XCTAssertEqual(confirmedPhone.keptKeys[phoneKey], phoneKey)
        XCTAssertTrue(confirmedPhone.heldKeys.isEmpty)

        let newOnPhone = resolve([phone], cloud: macRecord, wholeZone: false)
        XCTAssertEqual(newOnPhone.keptKeys[phoneKey], "mac:x")
        XCTAssertEqual(newOnPhone.adoptedKeys, ["mac:x"])
    }

    func testIPhoneWithoutCloudViewStartsRecordsAsBefore() {
        let result = resolve([phone], cloud: [], wholeZone: false)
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
        let macDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: sharedMac, ownerMemberID: "_me")
        XCTAssertEqual(Set(uploaded.map(\.stableKey)).count, 1)
        XCTAssertEqual(Set(ownMirrors(of: sharedMac).map(\.stableKey)), Set(uploaded.map(\.stableKey)))

        let result = resolve(sharedMac, cloud: uploaded, ownCalendars: ["mac-cal-1", "mac-cal-2"])

        // First copy already matches `uploaded[0]` (`e1:`) by default; second adopts `uploaded[1]` (`l1:`).
        XCTAssertEqual(macDefaults[macKeys[0]], uploaded[0].mirrorKey)
        let expected = OwnRecordAdoptionPolicy.Result(
            keptKeys: [macKeys[1]: uploaded[1].mirrorKey],
            heldKeys: [],
            adoptedKeys: Set(uploaded.map(\.mirrorKey))
        )
        XCTAssertEqual(result, expected)
        XCTAssertEqual(
            resolve(sharedMac.reversed(), cloud: uploaded.reversed(), ownCalendars: ["mac-cal-1", "mac-cal-2"]),
            expected,
            "the order read doesn't matter"
        )

        // Next sync: both are confirmed and stay where they are.
        let again = resolve(
            sharedMac,
            cloud: uploaded,
            confirmed: Set(uploaded.map(\.mirrorKey)),
            keptKeys: result.keptKeys,
            ownCalendars: ["mac-cal-1", "mac-cal-2"]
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

        // Both events move (`sharedMac[0]` takes its `e1:` default, `sharedMac[1]` keeps `phoneRecords[1]`),
        // so the usual diff deletes the two `mac:` records as duplicates given up.
        XCTAssertEqual(result, OwnRecordAdoptionPolicy.Result(
            keptKeys: [macKeys[1]: phoneRecords[1].mirrorKey],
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
            let defaults = EventMirrorKeyPolicy.defaultRecordNames(for: events, ownerMemberID: "_me")
            let result = resolve(events, cloud: uploaded)
            let resolved0 = EventMirrorKeyPolicy.mirrorKey(for: events[0], ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: defaults)
            let resolved1 = EventMirrorKeyPolicy.mirrorKey(for: events[1], ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: defaults)
            XCTAssertEqual(resolved0, uploaded[1].mirrorKey, name)
            XCTAssertEqual(resolved1, uploaded[0].mirrorKey, name)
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
        let macDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: macEvents, ownerMemberID: "_me")
        XCTAssertEqual(
            macEvents.map { EventMirrorKeyPolicy.mirrorKey(for: $0, ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: macDefaults) },
            phoneNames
        )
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
        let defaults = EventMirrorKeyPolicy.defaultRecordNames(for: events, ownerMemberID: "_me")
        let names = events.map {
            EventMirrorKeyPolicy.mirrorKey(for: $0, ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: defaults)
        }
        XCTAssertEqual(Set(names).count, 3)
        XCTAssertTrue(Set(uploaded.map(\.mirrorKey)).isSubset(of: names))
        XCTAssertEqual(names.filter { !Set(uploaded.map(\.mirrorKey)).contains($0) && EventMirrorKeyPolicy.isOpaqueRecordName($0) }.count, 1, "the one left over starts a new opaque record")
    }

    func testDeviceGivesUpItsDuplicateLegacyRecordsByGlobalOrderButKeepsAdoptedForeignRecords() {
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let phoneKeys = sharedPhone.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let calendars: Set<String> = ["mac-cal-1", "mac-cal-2"]
        // Legacy records where `a-phone-cal-*` sorts before `mac-cal-*` globally on every device.
        let legacyPhone = [ownEvent(id: "p1", calendar: "a-phone-cal-1"), ownEvent(id: "p2", calendar: "a-phone-cal-2")]
        let legacyPhoneKeys = legacyPhone.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let phoneRecords = ownMirrors(
            of: legacyPhone,
            keptKeys: Dictionary(uniqueKeysWithValues: legacyPhoneKeys.map { ($0, $0) })
        )
        let macLegacyKept = Dictionary(uniqueKeysWithValues: macKeys.map { ($0, $0) })
        let macRecords = ownMirrors(of: sharedMac, keptKeys: macLegacyKept)

        let moved = resolve(
            sharedMac,
            cloud: macRecords + phoneRecords,
            confirmed: Set(macKeys),
            keptKeys: macLegacyKept,
            ownCalendars: calendars
        )
        XCTAssertEqual(moved.keptKeys, [macKeys[0]: phoneRecords[0].mirrorKey, macKeys[1]: phoneRecords[1].mirrorKey])
        XCTAssertEqual(moved.yieldedKeys, Set(macKeys))

        // Written from this device's calendars, but under adopted foreign names: kept intact
        // even when another device has more copies.
        let kept = [macKeys[0]: "phone-cal-8:p8:1800", macKeys[1]: "phone-cal-9:p9:1800"]
        let edited = ownMirrors(of: sharedMac, keptKeys: kept)
        let stays = resolve(
            sharedMac,
            cloud: edited + [ownMirrors(of: [sharedPhone[0]], keptKeys: [phoneKeys[0]: phoneKeys[0]])[0]],
            confirmed: Set(kept.values),
            keptKeys: kept,
            ownCalendars: calendars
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
        let macDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: sharedMac, ownerMemberID: "_me")
        let resolved = sharedMac.map {
            EventMirrorKeyPolicy.mirrorKey(for: $0, ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: macDefaults)
        }
        XCTAssertEqual(resolved[0], alone[0].mirrorKey)
        XCTAssertTrue(resolved[1].hasPrefix(EventMirrorKeyPolicy.localOpaquePrefix))
    }

    func testAnEventLeftWithoutASharedRecordStartsOneUnlessItWasDeletedElsewhere() {
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let macDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: sharedMac, ownerMemberID: "_me")
        let uploaded = ownMirrors(of: sharedPhone)

        let started = resolve(sharedMac, cloud: [uploaded[0]])
        XCTAssertTrue(started.keptKeys.isEmpty, "first event matches e1: default, second starts its l1: default")
        XCTAssertTrue(started.heldKeys.isEmpty)

        uploaded[1].deletedAt = Date(timeIntervalSince1970: 5)
        let held = resolve(sharedMac, cloud: uploaded)
        XCTAssertTrue(held.keptKeys.isEmpty)
        XCTAssertEqual(held.heldKeys, [macDefaults[macKeys[1]]!])

        // A copy this device deleted itself revives that exact tombstone instead of being held.
        let ownDeletion = resolve(sharedMac, cloud: uploaded, confirmedTombstones: [uploaded[1].mirrorKey])
        XCTAssertTrue(ownDeletion.heldKeys.isEmpty)
        XCTAssertEqual(ownDeletion.keptKeys[macKeys[1]], uploaded[1].mirrorKey)
    }

    func testIPhoneKeepsItsRecordAndTakesTheMacsForTheOtherCopy() {
        // The Mac saw the second copy first; it already uses the phone's legacy record for the first.
        let phoneKeys = sharedPhone.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let macKeys = sharedMac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let cloud = ownMirrors(of: sharedMac, keptKeys: [macKeys[0]: phoneKeys[0], macKeys[1]: "mac:x"])

        let result = resolve(
            sharedPhone,
            cloud: cloud,
            confirmed: [phoneKeys[0]],
            keptKeys: [phoneKeys[0]: phoneKeys[0]],
            wholeZone: false
        )

        XCTAssertEqual(result, OwnRecordAdoptionPolicy.Result(
            keptKeys: [phoneKeys[0]: phoneKeys[0], phoneKeys[1]: "mac:x"],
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
        // A sync that saw no events stamped a legacy key as uploaded; the record
        // never reached the cloud, so this device must still take the cloud record.
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let uploaded = ownMirrors(of: [phone])
        let result = resolve([mac], cloud: uploaded, confirmed: [macKey], keptKeys: [macKey: macKey], ownCalendars: ["mac-cal"])

        XCTAssertNil(result.keptKeys[macKey], "reverts to the matching e1: default")
        XCTAssertEqual(result.adoptedKeys, [uploaded[0].mirrorKey])
    }

    func testNewOpaqueRecordYieldsToExistingLegacyRecord() {
        // An upgraded device created an `e1:` record offline while an un-upgraded iPhone
        // already uploaded a legacy unprefixed record; legacy wins globally.
        let macKey = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let phoneKey = EventMirrorKeyPolicy.makeMirrorKey(for: phone)
        let macRecord = ownMirrors(of: [mac])
        let phoneRecord = ownMirrors(of: [phone], keptKeys: [phoneKey: phoneKey])
        let result = resolve(
            [mac],
            cloud: macRecord + phoneRecord,
            confirmed: [macRecord[0].mirrorKey],
            ownCalendars: ["mac-cal"]
        )
        XCTAssertEqual(result.keptKeys[macKey], phoneKey)
        XCTAssertEqual(result.yieldedKeys, [macRecord[0].mirrorKey])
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

    func testPreferredUsesGlobalFourTierOrder() {
        // Tier 0: legacy unprefixed; Tier 1: e1:; Tier 2: l1:/h1:; Tier 3: mac:
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["mac:a", "z"]), "z")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["e1:aaa", "z:1:2"]), "z:1:2")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["l1:aaa", "e1:zzz"]), "e1:zzz")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["mac:aaa", "l1:zzz"]), "l1:zzz")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["h1:aaa", "l1:zzz"]), "h1:aaa")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["b", "a"]), "a")
        XCTAssertEqual(OwnRecordAdoptionPolicy.preferred(["mac:b", "mac:a"]), "mac:a")
        XCTAssertNil(OwnRecordAdoptionPolicy.preferred([]))
    }

    func testAsymmetricCalendarSubsetsAdoptByCalendarTitleWithoutCrossTalk() {
        // iPhone shares both "Home" and "Work" holding the same invitation UID;
        // Mac only shares "Work". Mac must adopt "Work" and leave "Home" untouched.
        let phoneHome = CalendarSourceEvent(
            eventIdentifier: "p-home",
            calendarIdentifier: "phone-home",
            calendarTitle: "Home",
            calendarColorHex: "#3A86FF",
            startDate: Date(timeIntervalSince1970: 1_800),
            endDate: Date(timeIntervalSince1970: 3_600),
            occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai",
            title: "Dinner",
            location: nil,
            notes: nil,
            url: nil,
            externalIdentifier: "UID-SHARED"
        )
        let phoneWork = CalendarSourceEvent(
            eventIdentifier: "p-work",
            calendarIdentifier: "phone-work",
            calendarTitle: "Work",
            calendarColorHex: "#FF2D55",
            startDate: Date(timeIntervalSince1970: 1_800),
            endDate: Date(timeIntervalSince1970: 3_600),
            occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai",
            title: "Dinner",
            location: nil,
            notes: nil,
            url: nil,
            externalIdentifier: "UID-SHARED"
        )
        let macWork = CalendarSourceEvent(
            eventIdentifier: "m-work",
            calendarIdentifier: "mac-work",
            calendarTitle: "Work",
            calendarColorHex: "#FF2D55",
            startDate: Date(timeIntervalSince1970: 1_800),
            endDate: Date(timeIntervalSince1970: 3_600),
            occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai",
            title: "Dinner",
            location: nil,
            notes: nil,
            url: nil,
            externalIdentifier: "UID-SHARED"
        )

        let cloud = ownMirrors(of: [phoneHome, phoneWork])
        let result = resolve([macWork], cloud: cloud, ownCalendars: ["mac-work"])
        let macWorkLocal = EventMirrorKeyPolicy.makeMirrorKey(for: macWork)

        XCTAssertEqual(result.keptKeys[macWorkLocal], cloud[1].mirrorKey)
        XCTAssertEqual(result.adoptedKeys, [cloud[1].mirrorKey])
        XCTAssertTrue(result.yieldedKeys.isEmpty)
    }

    func testAdoptsLegacyPre0025TitleDisambiguatedStableKey() {
        let macLocal = EventMirrorKeyPolicy.makeMirrorKey(for: mac)
        let phoneLocal = EventMirrorKeyPolicy.makeMirrorKey(for: phone)
        let legacyCloud = ownMirrors(of: [phone], keptKeys: [phoneLocal: phoneLocal])
        legacyCloud[0].stableKey = EventStableKeyPolicy.legacyDisambiguatedStableKey(for: phone)

        let result = resolve([mac], cloud: legacyCloud, ownCalendars: ["mac-cal"])
        XCTAssertEqual(result.keptKeys[macLocal], phoneLocal)
        XCTAssertEqual(result.adoptedKeys, [phoneLocal])
    }

    func testForeignTombstoneHoldExpiresAfter72HoursSoRestoredEventUploads() {
        let deleted = ownMirrors(of: [phone])
        let deletedAt = Date(timeIntervalSince1970: 10_000)
        deleted[0].deletedAt = deletedAt
        let macDefault = EventMirrorKeyPolicy.defaultRecordName(for: mac, ownerMemberID: "_me")

        // Within 72 hours: still held so calendar sync lag doesn't undo the delete.
        let recentResult = resolve(
            [mac],
            cloud: deleted,
            now: deletedAt.addingTimeInterval(OwnRecordAdoptionPolicy.tombstoneHoldDuration - 1)
        )
        XCTAssertEqual(recentResult.heldKeys, [macDefault])

        // At or after 72 hours: released so a restored/re-added event is not locked out for 30 days.
        let expiredResult = resolve(
            [mac],
            cloud: deleted,
            now: deletedAt.addingTimeInterval(OwnRecordAdoptionPolicy.tombstoneHoldDuration)
        )
        XCTAssertTrue(expiredResult.heldKeys.isEmpty)
    }

    func testSymmetricDevicesWithDualLegacyRecordsConvergeWithoutDoubleDeletion() {
        // Two upgraded devices each still hold a legacy unprefixed record for the same event.
        // Global ordering guarantees only the larger-sorting one yields; no mutual deletion.
        let deviceA = ownEvent(id: "ev-a", calendar: "a-cal")
        let deviceB = ownEvent(id: "ev-b", calendar: "z-cal")
        let keyA = EventMirrorKeyPolicy.makeMirrorKey(for: deviceA)
        let keyB = EventMirrorKeyPolicy.makeMirrorKey(for: deviceB)
        let cloud = ownMirrors(of: [deviceA], keptKeys: [keyA: keyA]) + ownMirrors(of: [deviceB], keptKeys: [keyB: keyB])

        let resultA = resolve([deviceA], cloud: cloud, confirmed: [keyA], keptKeys: [keyA: keyA], ownCalendars: ["a-cal"])
        let resultB = resolve([deviceB], cloud: cloud, confirmed: [keyB], keptKeys: [keyB: keyB], ownCalendars: ["z-cal"])

        XCTAssertEqual(resultA.keptKeys[keyA], keyA)
        XCTAssertTrue(resultA.yieldedKeys.isEmpty)
        XCTAssertEqual(resultB.keptKeys[keyB], keyA)
        XCTAssertEqual(resultB.yieldedKeys, [keyB])
    }

    func testSymmetricDevicesWithDualLocalOpaqueRecordsConvergeDeterministically() {
        // Two upgraded devices each started a second copy offline: copy 1 shares `e1:`,
        // copy 2 has distinct `l1:` names. Both devices must converge to the exact same pair.
        let cloudPhone = ownMirrors(of: sharedPhone)
        let cloudMac = ownMirrors(of: sharedMac)
        XCTAssertEqual(cloudPhone[0].mirrorKey, cloudMac[0].mirrorKey, "copy 1 shares deterministic e1:")
        XCTAssertNotEqual(cloudPhone[1].mirrorKey, cloudMac[1].mirrorKey)

        let combined = [cloudPhone[0], cloudPhone[1], cloudMac[1]]
        let resultPhone = resolve(
            sharedPhone,
            cloud: combined,
            confirmed: Set(cloudPhone.map(\.mirrorKey)),
            ownCalendars: ["phone-cal-1", "phone-cal-2"]
        )
        let resultMac = resolve(
            sharedMac,
            cloud: combined,
            confirmed: Set(cloudMac.map(\.mirrorKey)),
            ownCalendars: ["mac-cal-1", "mac-cal-2"]
        )

        let phoneDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: sharedPhone, ownerMemberID: "_me")
        let macDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: sharedMac, ownerMemberID: "_me")
        let resolvedPhone = Set(sharedPhone.map {
            EventMirrorKeyPolicy.mirrorKey(for: $0, ownerMemberID: "_me", keptKeys: resultPhone.keptKeys, defaultRecordNames: phoneDefaults)
        })
        let resolvedMac = Set(sharedMac.map {
            EventMirrorKeyPolicy.mirrorKey(for: $0, ownerMemberID: "_me", keptKeys: resultMac.keptKeys, defaultRecordNames: macDefaults)
        })

        XCTAssertEqual(resolvedPhone, resolvedMac)
        XCTAssertEqual(resolvedPhone.count, 2)
        // Exactly one device yields its losing `l1:` record; the other yields nothing.
        XCTAssertEqual(resultPhone.yieldedKeys.count + resultMac.yieldedKeys.count, 1)
    }

    // MARK: - Production-path regressions for PR #112 review findings

    func testReview1_LegacyRecordTombstonedLocallyRevivesOriginalNameWithoutManualKeptKeys() {
        let service = EventMirrorService()
        let event = ownEvent(id: "ev-1", calendar: "work", external: "UID-LEGACY-1", start: 1_800)
        let legacyKey = EventMirrorKeyPolicy.makeMirrorKey(for: event)
        let deletedAt = Date(timeIntervalSince1970: 50)

        // User had an upgraded legacy mirror & confirmed shadow, then hid or deleted it.
        let cloudTombstone = service.makeMirrors(
            from: [event],
            selectedCalendarIDs: ["work"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: [legacyKey: legacyKey]
        )[0]
        cloudTombstone.deletedAt = deletedAt
        let tombstoneShadow = LocalEventShadow(
            id: legacyKey,
            localEventIdentifier: event.eventIdentifier,
            calendarIdentifier: event.calendarIdentifier,
            occurrenceStartDate: event.occurrenceStartDate,
            fingerprint: EventMirrorKeyPolicy.fingerprint(for: event),
            cloudKitRecordName: legacyKey,
            lastUploadedAt: Date(timeIntervalSince1970: 10),
            isTombstone: true
        )

        // Production path A (unhide / undo delete at same occurrence):
        let defaults = EventMirrorKeyPolicy.defaultRecordNames(
            for: [event],
            ownerMemberID: "_me",
            existingShadows: [tombstoneShadow]
        )
        let localKept = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
            [event],
            existingShadows: [tombstoneShadow],
            existingMirrors: [cloudTombstone],
            defaultRecordNames: defaults
        )
        XCTAssertEqual(localKept[legacyKey], legacyKey, "name book revives exact-occurrence confirmed tombstone")

        let revived = OwnRecordAdoptionPolicy.resolve(
            events: [event],
            ownerMemberID: "_me",
            defaultRecordNames: defaults,
            stableKeys: EventStableKeyPolicy.stableKeys(for: [event]),
            keptKeys: localKept,
            confirmedKeys: [],
            confirmedTombstoneKeys: [legacyKey],
            cloudOwnMirrors: [cloudTombstone],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["work"],
            now: defaultNow
        )
        XCTAssertTrue(revived.heldKeys.isEmpty)
        XCTAssertEqual(revived.keptKeys[legacyKey], legacyKey)

        // Production path B (re-created with a brand-new local eventIdentifier so name book
        // returns empty): OwnRecordAdoptionPolicy still revives our confirmed tombstone by stableKey.
        let recreated = ownEvent(id: "ev-recreated", calendar: "work", external: "UID-LEGACY-1", start: 1_800)
        let recreatedLocal = EventMirrorKeyPolicy.makeMirrorKey(for: recreated)
        let revivedByStableKey = OwnRecordAdoptionPolicy.resolve(
            events: [recreated],
            ownerMemberID: "_me",
            stableKeys: EventStableKeyPolicy.stableKeys(for: [recreated]),
            keptKeys: [:],
            confirmedKeys: [],
            confirmedTombstoneKeys: [legacyKey],
            cloudOwnMirrors: [cloudTombstone],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["work"],
            now: defaultNow
        )
        XCTAssertTrue(revivedByStableKey.heldKeys.isEmpty)
        XCTAssertEqual(revivedByStableKey.keptKeys[recreatedLocal], legacyKey)
    }

    func testReview2_OrphanUnkeyedLegacyRecordNeverBlocksNewEventsAndUniqueMatchAdoptsInPlace() {
        let orphan = ownMirrors(of: [ownEvent(id: "old-orphan", calendar: "dead-cal", external: "UID-ORPHAN", start: 9_000, title: "Old Trip")])[0]
        orphan.stableKey = nil

        let legacyEvent = ownEvent(id: "legacy-ev", calendar: "old-phone-cal", external: "UID-DENTIST", start: 1_800, title: "Dentist")
        let legacyKey = EventMirrorKeyPolicy.makeMirrorKey(for: legacyEvent)
        let unkeyedLive = ownMirrors(of: [legacyEvent], keptKeys: [legacyKey: legacyKey])[0]
        unkeyedLive.stableKey = nil

        let busyEvent = ownEvent(id: "busy-ev", calendar: "old-phone-cal", external: "UID-SECRET", start: 3_600, title: "Secret")
        let busyKey = EventMirrorKeyPolicy.makeMirrorKey(for: busyEvent)
        let unkeyedBusy = EventMirrorService().makeMirrors(
            from: [busyEvent],
            selectedCalendarIDs: ["old-phone-cal"],
            ownerMemberID: "_me",
            visibility: .busyOnly,
            keptKeys: [busyKey: busyKey]
        )[0]
        unkeyedBusy.stableKey = nil

        let localDentist = ownEvent(id: "new-dentist", calendar: "new-phone-cal", external: "UID-DENTIST", start: 1_800, title: "Dentist")
        let localSecret = ownEvent(id: "new-secret", calendar: "new-phone-cal", external: "UID-SECRET", start: 3_600, title: "Secret")
        let brandNew = ownEvent(id: "brand-new", calendar: "new-phone-cal", external: "UID-NEW", start: 20_000, title: "Dinner")

        let result = resolve(
            [localDentist, localSecret, brandNew],
            cloud: [orphan, unkeyedLive, unkeyedBusy],
            ownCalendars: ["new-phone-cal"]
        )

        // Never deadlocked: brand-new event uploads immediately.
        XCTAssertTrue(result.heldKeys.isEmpty)
        // Unique stableKey == nil records (both fullDetails and busyOnly) adopt in place
        // and stay out of `adoptedKeys` so the first sync backfills `stableKey`.
        XCTAssertEqual(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: localDentist)], legacyKey)
        XCTAssertEqual(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: localSecret)], busyKey)
        XCTAssertTrue(result.adoptedKeys.isEmpty)
        XCTAssertNil(result.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: brandNew)])
    }

    func testReview3_AdoptedRecordRemainsProtectedAcrossConsecutiveSyncsWhileLocalCalendarLags() {
        let service = EventMirrorService()
        let phoneV2Event = ownEvent(id: "p1", calendar: "phone-cal", external: "UID-LAG", title: "Dinner V2")
        let cloudV2 = service.makeMirrors(
            from: [phoneV2Event],
            selectedCalendarIDs: ["phone-cal"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )[0]
        let cloudByKey = [cloudV2.mirrorKey: cloudV2]

        // Mac calendar still lags behind at V1 across Sync N and Sync N+1.
        let macV1Event = ownEvent(id: "m1", calendar: "mac-cal", external: "UID-LAG", title: "Dinner V1")
        let defaults = EventMirrorKeyPolicy.defaultRecordNames(for: [macV1Event], ownerMemberID: "_me")
        let sync1Adoption = OwnRecordAdoptionPolicy.resolve(
            events: [macV1Event],
            ownerMemberID: "_me",
            defaultRecordNames: defaults,
            stableKeys: EventStableKeyPolicy.stableKeys(for: [macV1Event]),
            keptKeys: [:],
            confirmedKeys: [],
            cloudOwnMirrors: [cloudV2],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["mac-cal"],
            now: defaultNow
        )
        XCTAssertEqual(sync1Adoption.adoptedKeys, [cloudV2.mirrorKey])

        let macMirrorsSync1 = service.makeMirrors(
            from: [macV1Event],
            selectedCalendarIDs: ["mac-cal"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: sync1Adoption.keptKeys,
            defaultRecordNames: defaults
        )
        let macShadowsSync1 = service.makeShadows(
            from: [macV1Event],
            selectedCalendarIDs: ["mac-cal"],
            ownerMemberID: "_me",
            uploadedAt: defaultNow,
            keptKeys: sync1Adoption.keptKeys,
            defaultRecordNames: defaults
        )
        let sync1Uploads = OwnRecordUploadFilterPolicy.uploads(
            macMirrorsSync1,
            cloudByKey: cloudByKey,
            adoptedKeys: sync1Adoption.adoptedKeys
        )
        XCTAssertTrue(sync1Uploads.isEmpty, "Sync N does not overwrite newer cloud V2")

        // SyncCoordinator persists Mac's generated mirrors (V1) alongside cloud-only records.
        let persistedAfterSync1 = OwnMirrorReconciliationPolicy.persistedOwnMirrors(
            generated: macMirrorsSync1,
            cloud: [cloudV2]
        )

        // Sync N+1: Mac's calendar STILL shows V1; now confirmed, must STILL not upload V1!
        let sync2Candidates = CloudKitMirrorSyncPolicy.mirrorsNeedingUpload(
            macMirrorsSync1,
            activeShadows: macShadowsSync1,
            existingShadows: macShadowsSync1,
            existingLocalMirrors: persistedAfterSync1,
            cloudOwnMirrors: [cloudV2]
        )
        XCTAssertTrue(sync2Candidates.isEmpty, "Sync N+1 must not overwrite cloud V2 with stale V1")

        // Sync N+2: Mac calendar catches up to V2 -> candidate filtered out by hasSameContent (0 writes).
        let macV2Event = ownEvent(id: "m1", calendar: "mac-cal", external: "UID-LAG", title: "Dinner V2")
        let macMirrorsSync2 = service.makeMirrors(
            from: [macV2Event],
            selectedCalendarIDs: ["mac-cal"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            defaultRecordNames: defaults
        )
        let macShadowsSync2 = service.makeShadows(
            from: [macV2Event],
            selectedCalendarIDs: ["mac-cal"],
            ownerMemberID: "_me",
            uploadedAt: nil,
            defaultRecordNames: defaults
        )
        let sync2CatchupCandidates = CloudKitMirrorSyncPolicy.mirrorsNeedingUpload(
            macMirrorsSync2,
            activeShadows: macShadowsSync2,
            existingShadows: macShadowsSync1,
            existingLocalMirrors: persistedAfterSync1,
            cloudOwnMirrors: [cloudV2]
        )
        XCTAssertEqual(sync2CatchupCandidates.count, 1)
        XCTAssertTrue(
            OwnRecordUploadFilterPolicy.uploads(sync2CatchupCandidates, cloudByKey: cloudByKey, adoptedKeys: []).isEmpty
        )
    }

    func testReview4_MacFirstSyncDoesNotHijackOrTombstoneHomeCopyAndOfflineRaceRelinquishes() {
        let service = EventMirrorService()
        func calEvent(id: String, cal: String, title: String) -> CalendarSourceEvent {
            CalendarSourceEvent(
                eventIdentifier: id,
                calendarIdentifier: cal,
                calendarTitle: title,
                calendarColorHex: title == "Home" ? "#3A86FF" : "#FF2D55",
                startDate: Date(timeIntervalSince1970: 1_800),
                endDate: Date(timeIntervalSince1970: 3_600),
                occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
                isAllDay: false,
                timeZoneIdentifier: "Asia/Shanghai",
                title: "Dinner",
                location: nil,
                notes: nil,
                url: nil,
                externalIdentifier: "UID-INV"
            )
        }

        let macWork = calEvent(id: "m-work", cal: "mac-work", title: "Work")
        let phoneHome = calEvent(id: "p-home", cal: "phone-home", title: "Home")
        let phoneWork = calEvent(id: "p-work", cal: "phone-work", title: "Work")

        // 1. Mac syncs first -> uploads Work as `e1:X`.
        let macRecord = service.makeMirrors(
            from: [macWork],
            selectedCalendarIDs: ["mac-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )[0]
        XCTAssertTrue(macRecord.mirrorKey.hasPrefix(EventMirrorKeyPolicy.externalOpaquePrefix))

        // 2. iPhone syncs next with both Home and Work -> Work adopts `e1:X`, Home starts `l1:H`.
        let phoneEvents = [phoneHome, phoneWork]
        let phoneDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: phoneEvents, ownerMemberID: "_me")
        let phoneAdoption = OwnRecordAdoptionPolicy.resolve(
            events: phoneEvents,
            ownerMemberID: "_me",
            defaultRecordNames: phoneDefaults,
            stableKeys: EventStableKeyPolicy.stableKeys(for: phoneEvents),
            keptKeys: [:],
            confirmedKeys: [],
            cloudOwnMirrors: [macRecord],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["phone-home", "phone-work"],
            now: defaultNow
        )
        let phoneMirrors = service.makeMirrors(
            from: phoneEvents,
            selectedCalendarIDs: ["phone-home", "phone-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: phoneAdoption.keptKeys,
            defaultRecordNames: phoneDefaults
        )
        XCTAssertEqual(phoneMirrors[1].mirrorKey, macRecord.mirrorKey, "iPhone Work adopts Mac's e1:X")
        XCTAssertNotEqual(phoneMirrors[0].mirrorKey, macRecord.mirrorKey, "iPhone Home does not hijack e1:X")
        XCTAssertTrue(phoneMirrors[0].mirrorKey.hasPrefix(EventMirrorKeyPolicy.localOpaquePrefix))

        // 3. Offline race defense: suppose iPhone had already overwritten `e1:X` with Home
        // and uploaded Work as `l1:W`; Mac moves Work to `l1:W` and RELINQUISHES `e1:X`
        // without adding it to `yieldedKeys` (so iPhone's Home copy is never tombstoned).
        let racedCloud = service.makeMirrors(
            from: [phoneHome, phoneWork],
            selectedCalendarIDs: ["phone-home", "phone-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )
        XCTAssertEqual(racedCloud[0].mirrorKey, macRecord.mirrorKey)
        XCTAssertEqual(racedCloud[0].sourceCalendarTitle, "Home")
        let macAfterRace = OwnRecordAdoptionPolicy.resolve(
            events: [macWork],
            ownerMemberID: "_me",
            stableKeys: EventStableKeyPolicy.stableKeys(for: [macWork]),
            keptKeys: [:],
            confirmedKeys: [macRecord.mirrorKey],
            cloudOwnMirrors: racedCloud,
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["mac-work"],
            now: defaultNow
        )
        XCTAssertEqual(macAfterRace.keptKeys[EventMirrorKeyPolicy.makeMirrorKey(for: macWork)], racedCloud[1].mirrorKey)
        XCTAssertTrue(macAfterRace.yieldedKeys.isEmpty, "must not tombstone iPhone's Home copy")
        XCTAssertEqual(macAfterRace.relinquishedKeys, [macRecord.mirrorKey])

        // 4. Self-healing: if a confirmed live local event finds an empty-stableKey tombstone
        // in CloudKit, mirrorsNeedingUpload schedules it for re-upload.
        let tombstonedHome = service.makeMirrors(
            from: [phoneHome],
            selectedCalendarIDs: ["phone-home"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )[0]
        tombstonedHome.deletedAt = Date(timeIntervalSince1970: 50)
        tombstonedHome.stableKey = ""
        let liveHome = service.makeMirrors(
            from: [phoneHome],
            selectedCalendarIDs: ["phone-home"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )
        let liveHomeShadows = service.makeShadows(
            from: [phoneHome],
            selectedCalendarIDs: ["phone-home"],
            ownerMemberID: "_me",
            uploadedAt: defaultNow
        )
        let healed = CloudKitMirrorSyncPolicy.mirrorsNeedingUpload(
            liveHome,
            activeShadows: liveHomeShadows,
            existingShadows: liveHomeShadows,
            existingLocalMirrors: liveHome,
            cloudOwnMirrors: [tombstonedHome]
        )
        XCTAssertEqual(healed.map(\.mirrorKey), liveHome.map(\.mirrorKey))
    }

    func testReview5_AsymmetricWorkCopyKeepsAdoptedKeyAcrossLaterSyncsEditsMovesAndDisplay() {
        let service = EventMirrorService()
        func calEvent(id: String, cal: String, title: String, eventTitle: String = "Dinner", start: TimeInterval = 1_800) -> CalendarSourceEvent {
            CalendarSourceEvent(
                eventIdentifier: id,
                calendarIdentifier: cal,
                calendarTitle: title,
                calendarColorHex: title == "Home" ? "#3A86FF" : "#FF2D55",
                startDate: Date(timeIntervalSince1970: start),
                endDate: Date(timeIntervalSince1970: start + 3_600),
                occurrenceStartDate: Date(timeIntervalSince1970: start),
                isAllDay: false,
                timeZoneIdentifier: "Asia/Shanghai",
                title: eventTitle,
                location: nil,
                notes: nil,
                url: nil,
                externalIdentifier: "UID-ASYM"
            )
        }

        let phoneHome = calEvent(id: "p-home", cal: "phone-home", title: "Home")
        let phoneWork = calEvent(id: "p-work", cal: "phone-work", title: "Work")
        let cloud = service.makeMirrors(
            from: [phoneHome, phoneWork],
            selectedCalendarIDs: ["phone-home", "phone-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )
        let homeKey = cloud[0].mirrorKey // e1:X
        let workKey = cloud[1].mirrorKey // l1:W
        XCTAssertTrue(homeKey.hasPrefix(EventMirrorKeyPolicy.externalOpaquePrefix))
        XCTAssertTrue(workKey.hasPrefix(EventMirrorKeyPolicy.localOpaquePrefix))

        // Sync 1 on Mac (only shares Work): adopts l1:W and saves confirmed shadow.
        let macWork = calEvent(id: "m-work", cal: "mac-work", title: "Work")
        let macWorkLocal = EventMirrorKeyPolicy.makeMirrorKey(for: macWork)
        let defaults1 = EventMirrorKeyPolicy.defaultRecordNames(for: [macWork], ownerMemberID: "_me")
        let sync1 = OwnRecordAdoptionPolicy.resolve(
            events: [macWork],
            ownerMemberID: "_me",
            defaultRecordNames: defaults1,
            stableKeys: EventStableKeyPolicy.stableKeys(for: [macWork]),
            keptKeys: [:],
            confirmedKeys: [],
            cloudOwnMirrors: cloud,
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["mac-work"],
            now: defaultNow
        )
        XCTAssertEqual(sync1.keptKeys[macWorkLocal], workKey)
        let macShadows = service.makeShadows(
            from: [macWork],
            selectedCalendarIDs: ["mac-work"],
            ownerMemberID: "_me",
            uploadedAt: defaultNow,
            keptKeys: sync1.keptKeys,
            defaultRecordNames: defaults1
        )
        let macMirrors = service.makeMirrors(
            from: [macWork],
            selectedCalendarIDs: ["mac-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: sync1.keptKeys,
            defaultRecordNames: defaults1
        )
        let persistedOwn = OwnMirrorReconciliationPolicy.persistedOwnMirrors(generated: macMirrors, cloud: cloud)

        // Sync 2 on Mac after editing Work title (while Home's e1:X is live in cloud):
        let macWorkEdited = calEvent(id: "m-work", cal: "mac-work", title: "Work", eventTitle: "Work Dinner Edited")
        let defaults2 = EventMirrorKeyPolicy.defaultRecordNames(
            for: [macWorkEdited],
            ownerMemberID: "_me",
            existingShadows: macShadows
        )
        let kept2 = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
            [macWorkEdited],
            existingShadows: macShadows,
            existingMirrors: persistedOwn + cloud,
            defaultRecordNames: defaults2
        )
        XCTAssertEqual(kept2[macWorkLocal], workKey, "must keep shadow's l1:W even though Home's e1:X is live")

        let sync2 = OwnRecordAdoptionPolicy.resolve(
            events: [macWorkEdited],
            ownerMemberID: "_me",
            defaultRecordNames: defaults2,
            stableKeys: EventStableKeyPolicy.stableKeys(for: [macWorkEdited]),
            keptKeys: kept2,
            confirmedKeys: Set(macShadows.map(\.id)),
            cloudOwnMirrors: cloud,
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["mac-work"],
            now: defaultNow
        )
        XCTAssertTrue(sync2.adoptedKeys.isEmpty, "confirmed Work copy is no longer blocked from uploading")
        let editedMirrors = service.makeMirrors(
            from: [macWorkEdited],
            selectedCalendarIDs: ["mac-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: sync2.keptKeys,
            defaultRecordNames: defaults2
        )
        let cloudByKey = Dictionary(cloud.map { ($0.mirrorKey, $0) }, uniquingKeysWith: { first, _ in first })
        let uploads = OwnRecordUploadFilterPolicy.uploads(editedMirrors, cloudByKey: cloudByKey, adoptedKeys: sync2.adoptedKeys)
        XCTAssertEqual(uploads.map(\.mirrorKey), [workKey])
        XCTAssertEqual(uploads.first?.title, "Work Dinner Edited")

        // Display mirror on Mac (CalendarTabView path) must route comments to Work's `l1:W`, not Home's `e1:X`!
        let displayKept = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
            [macWorkEdited],
            existingShadows: macShadows,
            existingMirrors: persistedOwn,
            defaultRecordNames: defaults2,
            matchesMovedSeries: false
        )
        let display = OwnEventTwinPolicy.adoptingPersistedKeys(
            CalendarDisplayMirrorPolicy.displayMirrors(
                from: [macWorkEdited],
                ownerMemberID: "_me",
                keptKeys: displayKept,
                defaultRecordNames: defaults2
            ),
            persistedOwn: persistedOwn
        )
        XCTAssertEqual(display.map(\.mirrorKey), [workKey])

        // Moving Mac's Work copy to a new time while Home's `e1:X` is live also keeps `l1:W`.
        let macWorkMoved = calEvent(id: "m-work", cal: "mac-work", title: "Work", start: 5_400)
        let defaultsMoved = EventMirrorKeyPolicy.defaultRecordNames(
            for: [macWorkMoved],
            ownerMemberID: "_me",
            existingShadows: macShadows
        )
        let keptMoved = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
            [macWorkMoved],
            existingShadows: macShadows,
            existingMirrors: persistedOwn + cloud,
            defaultRecordNames: defaultsMoved
        )
        XCTAssertEqual(keptMoved[EventMirrorKeyPolicy.makeMirrorKey(for: macWorkMoved)], workKey)
    }

    func testReview4Sub_ForeignMacRecordsStayProtectedAndAmbiguousUnkeyedLegacyIsNotGuessed() {
        // Mac 1 created 3 legacy `mac:mac1-cal-*` copies; Mac 2 only has 2 copies and
        // already adopted copies 2 and 3. Because `mac1-cal-*` is not in Mac 2's calendars,
        // those adopted `mac:` records stay protected instead of being rotated/yielded.
        let mac1Events = [
            ownEvent(id: "a1", calendar: "mac1-cal-1"),
            ownEvent(id: "a2", calendar: "mac1-cal-2"),
            ownEvent(id: "a3", calendar: "mac1-cal-3")
        ]
        let mac1Keys = mac1Events.map { "mac:\(EventMirrorKeyPolicy.makeMirrorKey(for: $0))" }
        let cloud = ownMirrors(
            of: mac1Events,
            keptKeys: Dictionary(uniqueKeysWithValues: zip(mac1Events.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }, mac1Keys))
        )
        let mac2Events = [ownEvent(id: "b1", calendar: "mac2-cal-1"), ownEvent(id: "b2", calendar: "mac2-cal-2")]
        let mac2Local = mac2Events.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let kept = [mac2Local[0]: mac1Keys[1], mac2Local[1]: mac1Keys[2]]

        let stays = resolve(
            mac2Events,
            cloud: cloud,
            confirmed: Set(kept.values),
            keptKeys: kept,
            ownCalendars: ["mac2-cal-1", "mac2-cal-2"]
        )
        XCTAssertEqual(stays.keptKeys, kept)
        XCTAssertTrue(stays.yieldedKeys.isEmpty)
        XCTAssertTrue(stays.relinquishedKeys.isEmpty)

        // Two identical `stableKey == nil` records at the same time in the same calendar title:
        // ambiguous, so neither is guessed.
        let dupA = ownEvent(id: "d1", calendar: "old-1", external: "UID-DUP", start: 4_000, title: "Sync")
        let dupB = ownEvent(id: "d2", calendar: "old-2", external: "UID-DUP", start: 4_000, title: "Sync")
        let dupCloud = ownMirrors(
            of: [dupA, dupB],
            keptKeys: [
                EventMirrorKeyPolicy.makeMirrorKey(for: dupA): EventMirrorKeyPolicy.makeMirrorKey(for: dupA),
                EventMirrorKeyPolicy.makeMirrorKey(for: dupB): EventMirrorKeyPolicy.makeMirrorKey(for: dupB)
            ]
        )
        for mirror in dupCloud { mirror.stableKey = nil }
        let singleLocal = ownEvent(id: "new-1", calendar: "new-cal", external: "UID-DUP", start: 4_000, title: "Sync")
        let ambiguous = resolve([singleLocal], cloud: dupCloud, ownCalendars: ["new-cal"])
        XCTAssertTrue(ambiguous.keptKeys.isEmpty)
        XCTAssertTrue(ambiguous.heldKeys.isEmpty)
    }

    func testReview6_SharedInvitationInTwoCalendarsRevivesEachOwnTombstoneWithoutSwapping() {
        let service = EventMirrorService()
        func calEvent(id: String, cal: String, title: String) -> CalendarSourceEvent {
            CalendarSourceEvent(
                eventIdentifier: id,
                calendarIdentifier: cal,
                calendarTitle: title,
                calendarColorHex: title == "Home" ? "#3A86FF" : "#FF2D55",
                startDate: Date(timeIntervalSince1970: 1_800),
                endDate: Date(timeIntervalSince1970: 3_600),
                occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
                isAllDay: false,
                timeZoneIdentifier: "Asia/Shanghai",
                title: "Dinner",
                location: nil,
                notes: nil,
                url: nil,
                externalIdentifier: "UID-BOTH-HIDDEN"
            )
        }

        let home = calEvent(id: "ev-home", cal: "cal-home", title: "Home")
        let work = calEvent(id: "ev-work", cal: "cal-work", title: "Work")
        let both = [home, work]
        let deletedAt = Date(timeIntervalSince1970: 50)

        // Case 1: New opaque record names (`e1:X` for Home, `l1:W` for Work).
        // Case 2: Legacy record names (`cal-home:ev-home:1800`, `cal-work:ev-work:1800`).
        let legacyKept = Dictionary(uniqueKeysWithValues: both.map {
            let k = EventMirrorKeyPolicy.makeMirrorKey(for: $0)
            return (k, k)
        })
        let scenarios: [(String, [String: String])] = [
            ("opaque", [:]),
            ("legacy", legacyKept)
        ]

        for (label, initialKept) in scenarios {
            let initialMirrors = service.makeMirrors(
                from: both,
                selectedCalendarIDs: ["cal-home", "cal-work"],
                ownerMemberID: "_me",
                visibility: .fullDetails,
                keptKeys: initialKept
            )
            let expectedHomeKey = initialMirrors[0].mirrorKey
            let expectedWorkKey = initialMirrors[1].mirrorKey
            XCTAssertNotEqual(expectedHomeKey, expectedWorkKey, label)

            // User hides visibility and syncs: both records become confirmed tombstones.
            let cloudTombstones = service.makeMirrors(
                from: both,
                selectedCalendarIDs: ["cal-home", "cal-work"],
                ownerMemberID: "_me",
                visibility: .fullDetails,
                keptKeys: initialKept
            )
            for tombstone in cloudTombstones { tombstone.deletedAt = deletedAt }
            let tombstoneShadows = service.makeShadows(
                from: both,
                selectedCalendarIDs: ["cal-home", "cal-work"],
                ownerMemberID: "_me",
                uploadedAt: Date(timeIntervalSince1970: 10),
                keptKeys: initialKept
            )
            for shadow in tombstoneShadows { shadow.isTombstone = true }

            // User restores visibility and syncs (check both orderings).
            for ordered in [both, both.reversed()] {
                let defaults = EventMirrorKeyPolicy.defaultRecordNames(
                    for: ordered,
                    ownerMemberID: "_me",
                    existingShadows: tombstoneShadows
                )
                let localKept = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                    ordered,
                    existingShadows: tombstoneShadows,
                    existingMirrors: cloudTombstones,
                    defaultRecordNames: defaults
                )
                let adoption = OwnRecordAdoptionPolicy.resolve(
                    events: ordered,
                    ownerMemberID: "_me",
                    defaultRecordNames: defaults,
                    stableKeys: EventStableKeyPolicy.stableKeys(for: ordered),
                    keptKeys: localKept,
                    confirmedKeys: [],
                    confirmedTombstoneKeys: Set(tombstoneShadows.map(\.id)),
                    cloudOwnMirrors: cloudTombstones,
                    cloudCoversWholeZone: true,
                    ownCalendarIDs: ["cal-home", "cal-work"],
                    now: defaultNow
                )
                XCTAssertTrue(adoption.heldKeys.isEmpty, label)
                let revivedMirrors = service.makeMirrors(
                    from: ordered,
                    selectedCalendarIDs: ["cal-home", "cal-work"],
                    ownerMemberID: "_me",
                    visibility: .fullDetails,
                    keptKeys: adoption.keptKeys,
                    defaultRecordNames: defaults
                )
                let keyByTitle = Dictionary(uniqueKeysWithValues: revivedMirrors.map { ($0.sourceCalendarTitle, $0.mirrorKey) })
                XCTAssertEqual(keyByTitle["Home"], expectedHomeKey, "\(label): Home must keep its own record")
                XCTAssertEqual(keyByTitle["Work"], expectedWorkKey, "\(label): Work must keep its own record")
            }

            // Even if both were deleted and recreated with fresh local eventIdentifiers
            // (so name book returns empty), each revives its own calendar-title tombstone.
            let recreated = [
                calEvent(id: "ev-home-new", cal: "cal-home", title: "Home"),
                calEvent(id: "ev-work-new", cal: "cal-work", title: "Work")
            ]
            let recDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: recreated, ownerMemberID: "_me")
            let recAdoption = OwnRecordAdoptionPolicy.resolve(
                events: recreated,
                ownerMemberID: "_me",
                defaultRecordNames: recDefaults,
                stableKeys: EventStableKeyPolicy.stableKeys(for: recreated),
                keptKeys: [:],
                confirmedKeys: [],
                confirmedTombstoneKeys: Set(tombstoneShadows.map(\.id)),
                cloudOwnMirrors: cloudTombstones,
                cloudCoversWholeZone: true,
                ownCalendarIDs: ["cal-home", "cal-work"],
                now: defaultNow
            )
            let recMirrors = service.makeMirrors(
                from: recreated,
                selectedCalendarIDs: ["cal-home", "cal-work"],
                ownerMemberID: "_me",
                visibility: .fullDetails,
                keptKeys: recAdoption.keptKeys,
                defaultRecordNames: recDefaults
            )
            let recKeyByTitle = Dictionary(uniqueKeysWithValues: recMirrors.map { ($0.sourceCalendarTitle, $0.mirrorKey) })
            XCTAssertEqual(recKeyByTitle["Home"], expectedHomeKey, "\(label) recreated: Home revives Home tombstone")
            XCTAssertEqual(recKeyByTitle["Work"], expectedWorkKey, "\(label) recreated: Work revives Work tombstone")
        }

        // Rare case: Mac uploaded Work first as `e1:X`, iPhone uploaded Home as `l1:H`,
        // then both were deleted and recreated with brand-new local eventIdentifiers.
        // Title matching on tombstones still revives Work -> `e1:X` and Home -> `l1:H`.
        let workFirstKey = EventMirrorKeyPolicy.defaultRecordName(for: work, ownerMemberID: "_me")
        let homeSecondKey = EventMirrorKeyPolicy.localOpaqueRecordName(for: home, ownerMemberID: "_me")
        let swappedTombstones = service.makeMirrors(
            from: [home, work],
            selectedCalendarIDs: ["cal-home", "cal-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: [
                EventMirrorKeyPolicy.makeMirrorKey(for: home): homeSecondKey,
                EventMirrorKeyPolicy.makeMirrorKey(for: work): workFirstKey
            ]
        )
        for tombstone in swappedTombstones { tombstone.deletedAt = deletedAt }
        let freshEvents = [
            calEvent(id: "ev-home-fresh", cal: "cal-home", title: "Home"),
            calEvent(id: "ev-work-fresh", cal: "cal-work", title: "Work")
        ]
        let freshDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: freshEvents, ownerMemberID: "_me")
        let freshAdoption = OwnRecordAdoptionPolicy.resolve(
            events: freshEvents,
            ownerMemberID: "_me",
            defaultRecordNames: freshDefaults,
            stableKeys: EventStableKeyPolicy.stableKeys(for: freshEvents),
            keptKeys: [:],
            confirmedKeys: [],
            confirmedTombstoneKeys: [workFirstKey, homeSecondKey],
            cloudOwnMirrors: swappedTombstones,
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["cal-home", "cal-work"],
            now: defaultNow
        )
        let freshMirrors = service.makeMirrors(
            from: freshEvents,
            selectedCalendarIDs: ["cal-home", "cal-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails,
            keptKeys: freshAdoption.keptKeys,
            defaultRecordNames: freshDefaults
        )
        let freshByTitle = Dictionary(uniqueKeysWithValues: freshMirrors.map { ($0.sourceCalendarTitle, $0.mirrorKey) })
        XCTAssertEqual(freshByTitle["Work"], workFirstKey)
        XCTAssertEqual(freshByTitle["Home"], homeSecondKey)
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

    private func makeDefaults() -> UserDefaults {
        let name = "SettingsStoreRelayTests-\(UUID().uuidString)"
        suiteNames.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func makeStore() -> SettingsStore {
        SettingsStore(defaults: makeDefaults())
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
        phone.toggleCalendarSelection("phone-work", isSelected: true, calendars: iPhoneCalendars)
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

        mac.toggleCalendarSelection("mac-work", isSelected: false, calendars: macCalendars)
        XCTAssertNotNil(mac.calendarSelectionUpdatedAt)
    }

    /// One sync's relay, as `SyncCoordinator.relayOwnSettings` does it. Returns the cloud copy.
    private func relay(
        _ store: SettingsStore,
        _ calendars: [CalendarDescriptor],
        cloud: OwnRelayedSettings?,
        isSaved: Bool = true
    ) -> OwnRelayedSettings {
        store.checkArrivedCalendars(cloudCalendars: cloud?.calendars, calendars: calendars)
        let merged = OwnSettingsRelayMergePolicy.merge(
            local: store.relayedSettingsSnapshot(calendars: calendars, cloudCalendars: cloud?.calendars),
            cloud: cloud
        )
        store.adoptRelayedSettings(merged, calendars: calendars)
        if isSaved { store.rememberRelayedCalendars(merged, calendars: calendars) }
        return merged
    }

    /// Edit times are whole seconds; later edits in a test need a later one.
    private func toggle(_ store: SettingsStore, _ calendarID: String, _ isSelected: Bool, at seconds: TimeInterval) {
        let calendars = calendarID.hasPrefix("mac") ? macCalendars + [macTrip] : iPhoneCalendars + [phoneHome, phoneTrip]
        store.toggleCalendarSelection(calendarID, isSelected: isSelected, calendars: calendars)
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

    func testUncheckedCalendarIsRememberedUntilItsEventsAreTakenBack() {
        let name = "SettingsStoreRelayTests-\(UUID().uuidString)"
        suiteNames.append(name)
        let defaults = UserDefaults(suiteName: name)!
        let phone = SettingsStore(defaults: defaults)
        toggle(phone, "phone-work", false, at: 100)
        XCTAssertTrue(phone.uncheckedCalendars.isEmpty, "it wasn't checked")

        phone.selectedCalendarIDs = ["phone-work", "phone-sharecal"]
        toggle(phone, "phone-work", false, at: 200)
        let work = UncheckedCalendar(id: "phone-work", calendars: iPhoneCalendars)
        XCTAssertEqual(work.reference, CalendarReference(sourceTitle: "iCloud", title: "Work"))
        XCTAssertEqual(SettingsStore(defaults: defaults).uncheckedCalendars, [work], "the app may be closed before the next sync")

        toggle(phone, "phone-work", true, at: 300)
        XCTAssertTrue(phone.uncheckedCalendars.isEmpty)

        // The last calendar: the app checks ShareCal again by itself.
        phone.selectedCalendarIDs = ["phone-sharecal"]
        toggle(phone, "phone-sharecal", false, at: 400)
        phone.selectedCalendarIDs = ["phone-sharecal"]
        XCTAssertTrue(phone.uncheckedCalendars.isEmpty)

        phone.selectedCalendarIDs = ["phone-work", "phone-sharecal"]
        toggle(phone, "phone-work", false, at: 500)
        phone.forgetUncheckedCalendars([work])
        XCTAssertTrue(SettingsStore(defaults: defaults).uncheckedCalendars.isEmpty)
    }

    func testUncheckingReachesMyOtherDeviceThoughTheCalendarIsAlreadyDeletedHere() {
        let phone = makeStore()
        let mac = makeStore()
        phone.selectedCalendarIDs = ["phone-sharecal"]
        toggle(mac, "mac-work", true, at: 100)
        var cloud = relay(mac, macCalendars, cloud: nil)
        cloud = relay(phone, iPhoneCalendars, cloud: cloud)
        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work"])

        toggle(phone, "phone-work", false, at: 200)
        let iPhoneCalendarsLeft = iPhoneCalendars.filter { $0.id != "phone-work" }
        cloud = relay(phone, iPhoneCalendarsLeft, cloud: cloud)
        XCTAssertEqual(cloud.calendars?.references, [])
        XCTAssertTrue(
            CalendarSelectionRelayPolicy.unavailable(phone.relayedCalendarReferences, calendars: iPhoneCalendarsLeft).isEmpty,
            "Settings must not say it is still on on my other device"
        )

        cloud = relay(mac, macCalendars, cloud: cloud)
        XCTAssertEqual(mac.selectedCalendarIDs, [])
        // iCloud deletes it on the Mac too, perhaps before a sync there gets through.
        XCTAssertEqual(mac.uncheckedCalendars.map(\.id), ["mac-work"])
    }

    func testOnlyANewerSelectionThatHasTheCalendarOverrulesItsUnchecking() {
        for (macEditedAt, isOverruled) in [(150.0, false), (300.0, true)] {
            let phone = makeStore()
            toggle(phone, "phone-work", true, at: 100)
            var cloud = relay(phone, iPhoneCalendars, cloud: nil)
            toggle(phone, "phone-work", false, at: 200)
            cloud.calendars = .init(references: cloud.calendars!.references, updatedAt: Date(timeIntervalSince1970: macEditedAt))

            cloud = relay(phone, iPhoneCalendars.filter { $0.id != "phone-work" }, cloud: cloud)
            XCTAssertEqual(phone.uncheckedCalendars.isEmpty, isOverruled, "macEditedAt=\(macEditedAt)")
            XCTAssertEqual(cloud.calendars?.references.isEmpty, !isOverruled, "macEditedAt=\(macEditedAt)")
        }
    }

    // MARK: A calendar that arrives after its selection (pairing-sync-integrity decision 0028)

    private func iCloudCalendar(_ id: String, _ title: String) -> CalendarDescriptor {
        CalendarDescriptor(id: id, title: title, colorHex: "#000000", allowsContentModifications: true, sourceTitle: "iCloud")
    }
    private var phoneHome: CalendarDescriptor { iCloudCalendar("phone-home", "Home") }
    private var phoneTrip: CalendarDescriptor { iCloudCalendar("phone-trip", "Trip") }
    private var macTrip: CalendarDescriptor { iCloudCalendar("mac-trip", "Trip") }
    private let trip = CalendarReference(sourceTitle: "iCloud", title: "Trip")

    /// Both devices share Work; then the Mac makes Trip, checks it and syncs.
    private func tripCheckedOnMac(
        phoneDefaults: UserDefaults? = nil
    ) -> (phone: SettingsStore, mac: SettingsStore, cloud: OwnRelayedSettings) {
        let phone = SettingsStore(defaults: phoneDefaults ?? makeDefaults())
        let mac = makeStore()
        toggle(phone, "phone-work", true, at: 100)
        var cloud = relay(phone, iPhoneCalendars, cloud: nil)
        cloud = relay(mac, macCalendars, cloud: cloud)
        toggle(mac, "mac-trip", true, at: 200)
        cloud = relay(mac, macCalendars + [macTrip], cloud: cloud)
        return (phone, mac, cloud)
    }

    func testCalendarArrivingAfterItsSelectionIsCheckedAtTheNextSync() {
        let defaults = makeDefaults()
        let (phone, _, before) = tripCheckedOnMac(phoneDefaults: defaults)
        var cloud = relay(phone, iPhoneCalendars, cloud: before)
        cloud = relay(phone, iPhoneCalendars, cloud: cloud)
        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work"])

        let relaunched = SettingsStore(defaults: defaults)
        cloud = relay(relaunched, iPhoneCalendars + [phoneTrip], cloud: cloud)

        XCTAssertEqual(relaunched.selectedCalendarIDs, ["phone-work", "phone-trip"])
        XCTAssertEqual(cloud, before, "checking it is not an edit, so nothing is written")
    }

    func testANewDeviceWaitsForItEvenWhenItsFirstSaveFails() {
        let (_, _, before) = tripCheckedOnMac()
        let phone = makeStore()
        _ = relay(phone, iPhoneCalendars, cloud: before, isSaved: false)
        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work"])

        _ = relay(phone, iPhoneCalendars + [phoneTrip], cloud: before)

        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work", "phone-trip"])
    }

    func testFlippingAnotherSwitchFirstDoesNotUncheckIt() {
        for selectionCameFirst in [true, false] {
            let (phone, mac, before) = tripCheckedOnMac()
            var cloud = before
            if selectionCameFirst { cloud = relay(phone, iPhoneCalendars + [phoneHome], cloud: cloud) }

            toggle(phone, "phone-home", true, at: 300)
            cloud = relay(phone, iPhoneCalendars + [phoneHome, phoneTrip], cloud: cloud)
            _ = relay(mac, macCalendars + [macTrip], cloud: cloud)

            XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work", "phone-home", "phone-trip"], "selectionCameFirst=\(selectionCameFirst)")
            XCTAssertEqual(mac.selectedCalendarIDs, ["mac-work", "mac-trip"], "selectionCameFirst=\(selectionCameFirst)")
        }
    }

    func testUncheckingItHereStillReachesMyOtherDevice() {
        for checkedBySync in [true, false] {
            let (phone, mac, before) = tripCheckedOnMac()
            var cloud = relay(phone, iPhoneCalendars, cloud: before)
            if checkedBySync {
                cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: cloud)
            } else {
                // It has arrived and no sync has run yet: its switch shows off.
                toggle(phone, "phone-trip", true, at: 300)
            }

            toggle(phone, "phone-trip", false, at: 400)
            // The first try doesn't reach the cloud.
            _ = relay(phone, iPhoneCalendars + [phoneTrip], cloud: cloud, isSaved: false)
            cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: cloud)
            _ = relay(mac, macCalendars + [macTrip], cloud: cloud)

            XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work"], "checkedBySync=\(checkedBySync)")
            XCTAssertEqual(mac.selectedCalendarIDs, ["mac-work"], "checkedBySync=\(checkedBySync)")

            // My other device wrote an older copy over it.
            cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: before)
            XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work"], "checkedBySync=\(checkedBySync)")
            XCTAssertEqual(cloud.calendars?.references.contains(trip), false, "checkedBySync=\(checkedBySync)")
        }
    }

    func testUncheckedOnMyOtherDeviceBeforeItArrivesItStaysUnchecked() {
        let (phone, mac, before) = tripCheckedOnMac()
        var cloud = relay(phone, iPhoneCalendars + [phoneHome], cloud: before)
        toggle(mac, "mac-trip", false, at: 300)
        cloud = relay(mac, macCalendars + [macTrip], cloud: cloud)

        toggle(phone, "phone-home", true, at: 400)
        cloud = relay(phone, iPhoneCalendars + [phoneHome, phoneTrip], cloud: cloud)

        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work", "phone-home"])
        XCTAssertEqual(cloud.calendars?.references.contains(trip), false)
    }

    /// Deleting a calendar leaves its name in the relayed selection. A new calendar of that
    /// name is shared only once a person checks it.
    func testACalendarMadeAgainUnderADeletedOnesNameIsNotChecked() {
        let (phone, mac, before) = tripCheckedOnMac()
        var cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: before)
        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work", "phone-trip"])
        cloud = relay(phone, iPhoneCalendars, cloud: cloud)
        toggle(mac, "mac-work", false, at: 300)
        cloud = relay(mac, macCalendars, cloud: cloud)
        cloud = relay(phone, iPhoneCalendars, cloud: cloud)
        XCTAssertEqual(cloud.calendars?.references, [trip])

        cloud = relay(phone, iPhoneCalendars + [iCloudCalendar("phone-new-trip", "Trip")], cloud: cloud)

        XCTAssertFalse(phone.selectedCalendarIDs.contains("phone-new-trip"))
    }

    func testUncheckedAndCheckedAgainOnMyOtherDeviceItIsWaitedForAgain() {
        let (phone, mac, before) = tripCheckedOnMac()
        var cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: before)
        toggle(mac, "mac-trip", false, at: 300)
        cloud = relay(mac, macCalendars + [macTrip], cloud: cloud)
        cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: cloud)
        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work"])

        // Deleted, made again and checked on the Mac.
        toggle(mac, "mac-trip", true, at: 400)
        cloud = relay(mac, macCalendars + [macTrip], cloud: cloud)
        cloud = relay(phone, iPhoneCalendars, cloud: cloud)
        cloud = relay(phone, iPhoneCalendars + [phoneTrip], cloud: cloud)

        XCTAssertEqual(phone.selectedCalendarIDs, ["phone-work", "phone-trip"])
    }

    /// Versions before this rule didn't note which calendars they had acted on. What this
    /// device checked itself was here once, so it isn't on its way.
    func testAfterAnUpdateOnlyMissingCalendarsOfMyOtherDeviceAreWaitedFor() {
        let defaults = makeDefaults()
        let (phone, _, before) = tripCheckedOnMac(phoneDefaults: defaults)
        var cloud = relay(phone, iPhoneCalendars, cloud: before)
        toggle(phone, "phone-home", true, at: 250)
        cloud = relay(phone, iPhoneCalendars + [phoneHome], cloud: cloud)
        defaults.removeObject(forKey: "appliedCalendarSelection")
        let updated = SettingsStore(defaults: defaults)
        // Unchecked in the old version, not synced yet.
        updated.selectedCalendarIDs = []
        updated.calendarSelectionUpdatedAt = Date(timeIntervalSince1970: 300)

        cloud = relay(updated, iPhoneCalendars, cloud: cloud)
        XCTAssertEqual(updated.selectedCalendarIDs, [])
        XCTAssertEqual(cloud.calendars?.references.contains(trip), true)

        // Home, deleted here, has been made again.
        cloud = relay(updated, iPhoneCalendars + [phoneTrip, phoneHome], cloud: cloud)
        XCTAssertEqual(updated.selectedCalendarIDs, ["phone-trip"])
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

    func testDevicePurgesAnyExpiredTombstoneWithFullCloudViewAndFiltersWithoutOne() {
        // Without a cloud view, only confirmed or local-calendar tombstones are eligible.
        let offlineUnowned = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [mirror(key: "old", deletedAt: old)],
            cloudOwnMirrors: nil,
            liveKeys: [],
            confirmedKeys: [],
            ownCalendarIDs: ["mac-calendar"],
            now: now
        )
        XCTAssertTrue(offlineUnowned.isEmpty)

        let offlineConfirmed = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [mirror(key: "old", deletedAt: old)],
            cloudOwnMirrors: nil,
            liveKeys: [],
            confirmedKeys: ["old"],
            ownCalendarIDs: ["mac-calendar"],
            now: now
        )
        XCTAssertEqual(offlineConfirmed.map(\.mirrorKey), ["old"])

        // With a full cloud view (`ZoneChangeFeed`), any device sweeps 30-day expired
        // tombstones regardless of which calendar ID last wrote them.
        let fullCloudView = EventTombstonePurgePolicy.expiredTombstones(
            localOwnMirrors: [mirror(key: "old", deletedAt: old)],
            cloudOwnMirrors: [mirror(key: "cloud-old", deletedAt: old)],
            liveKeys: [],
            confirmedKeys: [],
            ownCalendarIDs: ["mac-calendar"],
            now: now
        )
        XCTAssertEqual(fullCloudView.map(\.mirrorKey), ["cloud-old", "old"])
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

final class UnsyncedLocalMigrationPolicyTests: XCTestCase {
    func testPlansDeletionOfPrePairingMirrorsUnuploadedShadowsAndCommentRemapping() {
        let event = ownEvent(id: "ev-1", calendar: "cal-1")
        let prePairKey = EventMirrorKeyPolicy.defaultRecordName(
            for: event,
            ownerMemberID: MemberIDPolicy.unsyncedMemberID
        )
        let realDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: [event], ownerMemberID: "_userA")
        let realKey = realDefaults[EventMirrorKeyPolicy.makeMirrorKey(for: event)]!
        XCTAssertNotEqual(prePairKey, realKey)

        let unsyncedMirror = EventMirrorService().makeMirrors(
            from: [event],
            selectedCalendarIDs: ["cal-1"],
            ownerMemberID: MemberIDPolicy.unsyncedMemberID,
            visibility: .fullDetails
        )[0]
        let unsyncedShadow = EventMirrorService().makeShadows(
            from: [event],
            selectedCalendarIDs: ["cal-1"],
            ownerMemberID: MemberIDPolicy.unsyncedMemberID,
            uploadedAt: nil
        )[0]
        let uploadedShadow = LocalEventShadow(
            id: "legacy-uploaded",
            localEventIdentifier: "ev-2",
            calendarIdentifier: "cal-1",
            occurrenceStartDate: Date(timeIntervalSince1970: 5_000),
            fingerprint: "fp",
            cloudKitRecordName: "legacy-uploaded",
            lastUploadedAt: Date(timeIntervalSince1970: 6_000),
            isTombstone: false
        )

        let plan = UnsyncedLocalMigrationPolicy.plan(
            currentMemberID: "_userA",
            existingMirrors: [unsyncedMirror],
            existingShadows: [unsyncedShadow, uploadedShadow],
            sourceEvents: [event],
            defaultRecordNames: realDefaults
        )

        XCTAssertEqual(plan.mirrorKeysToDelete, [prePairKey])
        XCTAssertEqual(plan.shadowIDsToDelete, [prePairKey])
        XCTAssertEqual(plan.commentKeyRemapping, [prePairKey: realKey])
    }

    func testNoOpsWhileMemberIDIsStillUnsynced() {
        let event = ownEvent(id: "ev-1", calendar: "cal-1")
        let unsyncedMirror = EventMirrorService().makeMirrors(
            from: [event],
            selectedCalendarIDs: ["cal-1"],
            ownerMemberID: MemberIDPolicy.unsyncedMemberID,
            visibility: .fullDetails
        )[0]
        let unsyncedShadow = EventMirrorService().makeShadows(
            from: [event],
            selectedCalendarIDs: ["cal-1"],
            ownerMemberID: MemberIDPolicy.unsyncedMemberID,
            uploadedAt: nil
        )[0]

        let plan = UnsyncedLocalMigrationPolicy.plan(
            currentMemberID: MemberIDPolicy.unsyncedMemberID,
            existingMirrors: [unsyncedMirror],
            existingShadows: [unsyncedShadow],
            sourceEvents: [event],
            defaultRecordNames: EventMirrorKeyPolicy.defaultRecordNames(
                for: [event],
                ownerMemberID: MemberIDPolicy.unsyncedMemberID
            )
        )

        XCTAssertTrue(plan.mirrorKeysToDelete.isEmpty)
        XCTAssertTrue(plan.shadowIDsToDelete.isEmpty)
        XCTAssertTrue(plan.commentKeyRemapping.isEmpty)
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
            ownerMemberID: "_me",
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
        unchecked: Set<UncheckedCalendar> = [],
        isDeliberate: Bool = true
    ) -> CalendarWithdrawalPolicy.Plan {
        CalendarWithdrawalPolicy.plan(
            cloudOwnMirrors: cloud,
            generated: generated,
            currentKeys: Set(generated.map(\.mirrorKey)),
            shadows: shadows,
            sharedCalendarIDs: shared,
            calendars: calendars ?? [home, work],
            unchecked: unchecked,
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

    /// Unchecked, then deleted before the next sync (pairing-sync-integrity decision 0027).
    func testCalendarUncheckedHereIsTakenBackThoughItIsGone() {
        let unchecked: Set = [UncheckedCalendar(id: "phone-home", calendars: [home, work])]
        let cloud = ownMirrors(of: [dinner])
        func result(
            _ cloud: [EventMirror], unchecked: Set<UncheckedCalendar>, shared: Set<String> = ["phone-work"]
        ) -> CalendarWithdrawalPolicy.Plan {
            plan(cloud: cloud, shadows: shadows(of: [dinner]), shared: shared, calendars: [work], unchecked: unchecked)
        }
        XCTAssertEqual(result(cloud, unchecked: unchecked).withdrawals.map(\.mirrorKey), [cloud[0].mirrorKey])
        XCTAssertEqual(
            result([cloud[0].withdrawn(at: now)], unchecked: unchecked).settledShadowKeys, [cloud[0].mirrorKey]
        )
        // Checked again while this sync ran.
        XCTAssertTrue(result(cloud, unchecked: unchecked, shared: ["phone-home", "phone-work"]).withdrawals.isEmpty)

        // My Mac wrote the record last: only a calendar the selection carries speaks for it too.
        cloud[0].sourceCalendarID = "mac-home"
        XCTAssertEqual(result(cloud, unchecked: unchecked).withdrawals.count, 1)
        let unnamed: Set = [UncheckedCalendar(id: "phone-home", calendars: [home, otherHome, work])]
        XCTAssertTrue(result(cloud, unchecked: unnamed).withdrawals.isEmpty)
    }

    func testUncheckingIsOverOnceRelayedAndNotSharedByTheSync() {
        let unchecked: Set = [UncheckedCalendar(id: "phone-home", calendars: [home, work])]
        let homeReference = CalendarReference(sourceTitle: "iCloud", title: "Home")
        func isSettled(
            shared: Set<String> = ["phone-work"], relayed: Set<CalendarReference> = [], calendars: [CalendarDescriptor]
        ) -> Bool {
            UncheckedCalendarPolicy.settled(
                unchecked, sharedCalendarIDs: shared, relayedReferences: relayed, calendars: calendars
            ) == unchecked
        }
        XCTAssertTrue(isSettled(calendars: [work]))
        XCTAssertTrue(isSettled(calendars: [home, work]))
        // Unchecked while the sync ran: it still shared the calendar, or had already relayed it.
        XCTAssertFalse(isSettled(shared: ["phone-home", "phone-work"], calendars: [work]))
        XCTAssertFalse(isSettled(relayed: [homeReference], calendars: [home, work]))
        XCTAssertFalse(isSettled(relayed: [homeReference], calendars: [work]))
        // A new calendar of the same name is checked here.
        XCTAssertTrue(isSettled(shared: ["phone-home-2"], relayed: [homeReference], calendars: [otherHome, work]))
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
                [moved],
                existingShadows: gone,
                existingMirrors: [live[0].withdrawn(at: now)],
                defaultRecordNames: EventMirrorKeyPolicy.defaultRecordNames(for: [moved], ownerMemberID: "_me")
            ),
            kept
        )
        // A regular deleted event moved to a different time is not revived.
        let movedLater = ownEvent(id: "dinner", calendar: "phone-home", start: 18_000)
        live[0].deletedAt = now
        XCTAssertTrue(EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
            [movedLater],
            existingShadows: gone,
            existingMirrors: live,
            defaultRecordNames: EventMirrorKeyPolicy.defaultRecordNames(for: [movedLater], ownerMemberID: "_me")
        ).isEmpty, "a deleted event moved to a new time is still not reused")
    }

    func testMyOtherDeviceTakesAWithdrawnRecordBackInsteadOfHoldingTheEvent() {
        let macEvent = ownEvent(id: "mac-dinner", calendar: "mac-home")
        let macLocal = EventMirrorKeyPolicy.makeMirrorKey(for: macEvent)
        let withdrawnOpaque = ownMirrors(of: [dinner])[0].withdrawn(at: now)
        let withdrawnLegacy = ownMirrors(
            of: [dinner],
            keptKeys: [EventMirrorKeyPolicy.makeMirrorKey(for: dinner): EventMirrorKeyPolicy.makeMirrorKey(for: dinner)]
        )[0].withdrawn(at: now)

        // Opaque `e1:` withdrawn record: Mac derives the exact same `e1:` default, is
        // never held for 72h, and uploads immediately (`adoptedKeys` empty).
        for wholeZone in [true, false] {
            let opaqueResult = OwnRecordAdoptionPolicy.resolve(
                events: [macEvent],
                ownerMemberID: "_me",
                stableKeys: EventStableKeyPolicy.stableKeys(for: [macEvent]),
                keptKeys: [:],
                confirmedKeys: [],
                cloudOwnMirrors: [withdrawnOpaque],
                cloudCoversWholeZone: wholeZone,
                ownCalendarIDs: ["mac-home"],
                now: now.addingTimeInterval(60)
            )
            XCTAssertTrue(opaqueResult.heldKeys.isEmpty)
            XCTAssertTrue(opaqueResult.adoptedKeys.isEmpty, "the withdrawn copy must be written over")
            XCTAssertEqual(
                EventMirrorKeyPolicy.mirrorKey(for: macEvent, ownerMemberID: "_me", keptKeys: opaqueResult.keptKeys),
                withdrawnOpaque.mirrorKey
            )

            // Legacy `cal:ev:epoch` withdrawn record: adopted via `keptKeys`, never held.
            let legacyResult = OwnRecordAdoptionPolicy.resolve(
                events: [macEvent],
                ownerMemberID: "_me",
                stableKeys: EventStableKeyPolicy.stableKeys(for: [macEvent]),
                keptKeys: [:],
                confirmedKeys: [],
                cloudOwnMirrors: [withdrawnLegacy],
                cloudCoversWholeZone: wholeZone,
                ownCalendarIDs: ["mac-home"],
                now: now.addingTimeInterval(60)
            )
            XCTAssertEqual(legacyResult.keptKeys, [macLocal: withdrawnLegacy.mirrorKey])
            XCTAssertTrue(legacyResult.heldKeys.isEmpty)
            XCTAssertTrue(legacyResult.adoptedKeys.isEmpty)
        }
    }

    func testRecheckingWorkCalendarReclaimsWithdrawnRecordWithoutStealingLiveHomeRecord() {
        let service = EventMirrorService()
        func calEvent(id: String, cal: String, title: String) -> CalendarSourceEvent {
            CalendarSourceEvent(
                eventIdentifier: id,
                calendarIdentifier: cal,
                calendarTitle: title,
                calendarColorHex: title == "Home" ? "#3A86FF" : "#FF2D55",
                startDate: Date(timeIntervalSince1970: 1_800),
                endDate: Date(timeIntervalSince1970: 3_600),
                occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
                isAllDay: false,
                timeZoneIdentifier: "Asia/Shanghai",
                title: "Dinner",
                location: nil,
                notes: nil,
                url: nil,
                externalIdentifier: "UID-WITHDRAWN-WORK"
            )
        }

        let phoneHome = calEvent(id: "p-home", cal: "phone-home", title: "Home")
        let phoneWork = calEvent(id: "p-work", cal: "phone-work", title: "Work")
        let initial = service.makeMirrors(
            from: [phoneHome, phoneWork],
            selectedCalendarIDs: ["phone-home", "phone-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )
        let homeLive = initial[0]
        let workWithdrawn = initial[1].withdrawn(at: now) // sourceCalendarTitle == ""
        XCTAssertEqual(workWithdrawn.sourceCalendarTitle, "")

        // 1. Mac ONLY shares Work and re-checks it (even with NO shadow) 1 hour later:
        //    must reclaim `workWithdrawn`, NOT steal `homeLive` and NOT hold for 72h.
        let macWork = calEvent(id: "m-work", cal: "mac-work", title: "Work")
        let macOnly = OwnRecordAdoptionPolicy.resolve(
            events: [macWork],
            ownerMemberID: "_me",
            stableKeys: EventStableKeyPolicy.stableKeys(for: [macWork]),
            keptKeys: [:],
            confirmedKeys: [],
            cloudOwnMirrors: [homeLive, workWithdrawn],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["mac-work"],
            now: now.addingTimeInterval(3_600)
        )
        XCTAssertTrue(macOnly.heldKeys.isEmpty)
        XCTAssertTrue(macOnly.adoptedKeys.isEmpty, "revived withdrawn record must upload immediately")
        XCTAssertEqual(
            EventMirrorKeyPolicy.mirrorKey(for: macWork, ownerMemberID: "_me", keptKeys: macOnly.keptKeys),
            workWithdrawn.mirrorKey
        )

        // 2. iPhone re-checks Work while Home stays live: Home keeps `homeLive`, Work
        //    reclaims `workWithdrawn`.
        let phoneBoth = OwnRecordAdoptionPolicy.resolve(
            events: [phoneHome, phoneWork],
            ownerMemberID: "_me",
            stableKeys: EventStableKeyPolicy.stableKeys(for: [phoneHome, phoneWork]),
            keptKeys: [:],
            confirmedKeys: [homeLive.mirrorKey],
            cloudOwnMirrors: [homeLive, workWithdrawn],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["phone-home", "phone-work"],
            now: now.addingTimeInterval(3_600)
        )
        let defaults = EventMirrorKeyPolicy.defaultRecordNames(for: [phoneHome, phoneWork], ownerMemberID: "_me")
        XCTAssertEqual(
            EventMirrorKeyPolicy.mirrorKey(for: phoneHome, ownerMemberID: "_me", keptKeys: phoneBoth.keptKeys, defaultRecordNames: defaults),
            homeLive.mirrorKey
        )
        XCTAssertEqual(
            EventMirrorKeyPolicy.mirrorKey(for: phoneWork, ownerMemberID: "_me", keptKeys: phoneBoth.keptKeys, defaultRecordNames: defaults),
            workWithdrawn.mirrorKey
        )
        XCTAssertTrue(phoneBoth.heldKeys.isEmpty)

        // 3. Both Home and Work were withdrawn, then both re-checked on a second device
        //    with no shadows: calendarColorHex pairs each back to its own withdrawn record.
        let bothWithdrawn = [homeLive.withdrawn(at: now), workWithdrawn]
        let macHome = calEvent(id: "m-home", cal: "mac-home", title: "Home")
        let bothRechecked = OwnRecordAdoptionPolicy.resolve(
            events: [macHome, macWork],
            ownerMemberID: "_me",
            stableKeys: EventStableKeyPolicy.stableKeys(for: [macHome, macWork]),
            keptKeys: [:],
            confirmedKeys: [],
            cloudOwnMirrors: bothWithdrawn,
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["mac-home", "mac-work"],
            now: now.addingTimeInterval(3_600)
        )
        let macDefaults = EventMirrorKeyPolicy.defaultRecordNames(for: [macHome, macWork], ownerMemberID: "_me")
        XCTAssertEqual(
            EventMirrorKeyPolicy.mirrorKey(for: macHome, ownerMemberID: "_me", keptKeys: bothRechecked.keptKeys, defaultRecordNames: macDefaults),
            homeLive.mirrorKey
        )
        XCTAssertEqual(
            EventMirrorKeyPolicy.mirrorKey(for: macWork, ownerMemberID: "_me", keptKeys: bothRechecked.keptKeys, defaultRecordNames: macDefaults),
            workWithdrawn.mirrorKey
        )
        XCTAssertTrue(bothRechecked.heldKeys.isEmpty)
        XCTAssertTrue(bothRechecked.adoptedKeys.isEmpty)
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

/// Next to another calendar's withdrawn record (pairing-sync-integrity decision 0026), an
/// event that already has a record of its own keeps it, and with it the comments.
final class WithdrawnRecordOwnershipTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func event(id: String, calendar: String, title: String) -> CalendarSourceEvent {
        CalendarSourceEvent(
            eventIdentifier: id,
            calendarIdentifier: calendar,
            calendarTitle: title,
            calendarColorHex: calendar == "cal-home" ? "#3A86FF" : "#FF2D55",
            startDate: Date(timeIntervalSince1970: 1_800),
            endDate: Date(timeIntervalSince1970: 3_600),
            occurrenceStartDate: Date(timeIntervalSince1970: 1_800),
            isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai",
            title: "Dinner",
            location: nil,
            notes: nil,
            url: nil,
            externalIdentifier: "UID-SHARED"
        )
    }

    /// One invitation in Home and Work, Home unchecked. Returns Work's record name before
    /// and after a sync in which its calendar is called `workTitle`.
    private func workRecordName(
        workTitle: String,
        workWasDeletedHere: Bool,
        workEventID: String = "work",
        includeKeptKey: Bool = true
    ) -> (before: String, after: String, homeKey: String) {
        let uploaded = EventMirrorService().makeMirrors(
            from: [event(id: "home", calendar: "cal-home", title: "Home"), event(id: "work", calendar: "cal-work", title: "Work")],
            selectedCalendarIDs: ["cal-home", "cal-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )
        let home = uploaded.first { $0.sourceCalendarTitle == "Home" }!
        let work = uploaded.first { $0.sourceCalendarTitle == "Work" }!
        if workWasDeletedHere { work.deletedAt = now }

        let today = event(id: workEventID, calendar: "cal-work", title: workTitle)
        let defaults = EventMirrorKeyPolicy.defaultRecordNames(for: [today], ownerMemberID: "_me")
        let result = OwnRecordAdoptionPolicy.resolve(
            events: [today],
            ownerMemberID: "_me",
            defaultRecordNames: defaults,
            stableKeys: EventStableKeyPolicy.stableKeys(for: [today]),
            keptKeys: includeKeptKey ? [EventMirrorKeyPolicy.makeMirrorKey(for: today): work.mirrorKey] : [:],
            confirmedKeys: workWasDeletedHere ? [] : [work.mirrorKey],
            confirmedTombstoneKeys: workWasDeletedHere ? [home.mirrorKey, work.mirrorKey] : [home.mirrorKey],
            cloudOwnMirrors: [home.withdrawn(at: now), work],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["cal-home", "cal-work"],
            now: now.addingTimeInterval(60)
        )
        return (
            work.mirrorKey,
            EventMirrorKeyPolicy.mirrorKey(
                for: today, ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: defaults
            ),
            home.mirrorKey
        )
    }

    func testRenamingACalendarKeepsItsLiveRecord() {
        let work = workRecordName(workTitle: "Office", workWasDeletedHere: false)
        XCTAssertEqual(work.after, work.before)
        XCTAssertNotEqual(work.after, work.homeKey)
    }

    func testAnEventThatComesBackRevivesItsOwnRecord() {
        let work = workRecordName(workTitle: "Work", workWasDeletedHere: true)
        XCTAssertEqual(work.after, work.before)
        XCTAssertNotEqual(work.after, work.homeKey)
    }

    func testRecreatedWorkEventStillRevivesWorkTombstoneInsteadOfHomeWithdrawnRecord() {
        let work = workRecordName(
            workTitle: "Work",
            workWasDeletedHere: true,
            workEventID: "work-recreated",
            includeKeptKey: false
        )
        XCTAssertEqual(work.after, work.before)
        XCTAssertNotEqual(work.after, work.homeKey)
    }

    /// One invitation in two calendars with the same title. One of them is unchecked, the
    /// other's copy is deleted, and the first is checked again: titles can't tell the two
    /// records apart, yet it takes back its own, not the deleted one, whichever of my
    /// devices wrote it last.
    func testRecheckedEventLeavesTheDeletedRecordOfASameTitledCalendarAlone() {
        let copies = [
            event(id: "home", calendar: "cal-home", title: "Home"),
            event(id: "other", calendar: "cal-other", title: "Home")
        ]
        let calendarIDs: Set<String> = ["cal-home", "cal-other"]
        for (rechecked, lastWrittenHere) in copies.flatMap({ [($0, true), ($0, false)] }) {
            let label = "\(rechecked.calendarIdentifier), last written here: \(lastWrittenHere)"
            let uploaded = EventMirrorService().makeMirrors(
                from: copies, selectedCalendarIDs: calendarIDs, ownerMemberID: "_me", visibility: .fullDetails
            )
            let own = uploaded.first { $0.sourceCalendarID == rechecked.calendarIdentifier }!
            let deleted = uploaded.first { $0.sourceCalendarID != rechecked.calendarIdentifier }!
            deleted.deletedAt = now
            if !lastWrittenHere { uploaded.forEach { $0.sourceCalendarID = "mac-\($0.sourceCalendarID)" } }
            let shadows = EventMirrorService().makeShadows(
                from: copies, selectedCalendarIDs: calendarIDs, ownerMemberID: "_me", uploadedAt: now
            )
            shadows.forEach { $0.isTombstone = true }
            let cloud = [own.withdrawn(at: now), deleted]

            let defaults = EventMirrorKeyPolicy.defaultRecordNames(
                for: [rechecked], ownerMemberID: "_me", existingShadows: shadows
            )
            let result = OwnRecordAdoptionPolicy.resolve(
                events: [rechecked],
                ownerMemberID: "_me",
                defaultRecordNames: defaults,
                stableKeys: EventStableKeyPolicy.stableKeys(for: [rechecked]),
                keptKeys: EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                    [rechecked], existingShadows: shadows, existingMirrors: cloud, defaultRecordNames: defaults
                ),
                confirmedKeys: [],
                confirmedTombstoneKeys: Set(uploaded.map(\.mirrorKey)),
                shadowCalendarIDs: Dictionary(uniqueKeysWithValues: shadows.map { ($0.id, $0.calendarIdentifier) }),
                cloudOwnMirrors: cloud,
                cloudCoversWholeZone: true,
                ownCalendarIDs: calendarIDs,
                now: now.addingTimeInterval(60)
            )
            XCTAssertEqual(
                EventMirrorKeyPolicy.mirrorKey(
                    for: rechecked, ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: defaults
                ),
                own.mirrorKey,
                label
            )
            XCTAssertTrue(result.heldKeys.isEmpty, label)
        }
    }

    func testRecheckingHomeWhileWorkIsDeletedStillReclaimsHomeWithdrawnRecord() {
        let uploaded = EventMirrorService().makeMirrors(
            from: [event(id: "home", calendar: "cal-home", title: "Home"), event(id: "work", calendar: "cal-work", title: "Work")],
            selectedCalendarIDs: ["cal-home", "cal-work"],
            ownerMemberID: "_me",
            visibility: .fullDetails
        )
        let home = uploaded.first { $0.sourceCalendarTitle == "Home" }!
        let work = uploaded.first { $0.sourceCalendarTitle == "Work" }!
        work.deletedAt = now

        let recheckedHome = event(id: "home", calendar: "cal-home", title: "Home")
        let defaults = EventMirrorKeyPolicy.defaultRecordNames(for: [recheckedHome], ownerMemberID: "_me")
        let result = OwnRecordAdoptionPolicy.resolve(
            events: [recheckedHome],
            ownerMemberID: "_me",
            defaultRecordNames: defaults,
            stableKeys: EventStableKeyPolicy.stableKeys(for: [recheckedHome]),
            keptKeys: [:],
            confirmedKeys: [],
            confirmedTombstoneKeys: [home.mirrorKey, work.mirrorKey],
            cloudOwnMirrors: [home.withdrawn(at: now), work],
            cloudCoversWholeZone: true,
            ownCalendarIDs: ["cal-home", "cal-work"],
            now: now.addingTimeInterval(60)
        )
        XCTAssertTrue(result.heldKeys.isEmpty)
        XCTAssertEqual(
            EventMirrorKeyPolicy.mirrorKey(
                for: recheckedHome, ownerMemberID: "_me", keptKeys: result.keptKeys, defaultRecordNames: defaults
            ),
            home.mirrorKey
        )
    }
}


// Append to SyncTests.swift in the widget + shadowCalendarIDs validation tree.
final class AgendaAdoption122Tests: XCTestCase {
    func testRecheckedSameNameRebuildsTheRightCommentThreadAndOneAgendaItem() throws {
        let sync = Date(timeIntervalSince1970: 1_800_000_000)
        let start = sync.timeIntervalSince1970 + 3600
        let originals = ["left", "right"].map {
            ownEvent(id: "event-\($0)", calendar: $0, external: "shared-uid", start: start, title: "Workshop")
        }
        let ids: Set<String> = ["left", "right"]
        let service = EventMirrorService()
        for source in originals {
            for foreignWriter in [true, false] {
                let prior = ownMirrors(of: originals)
                let mine = try XCTUnwrap(prior.first { $0.sourceCalendarID == source.calendarIdentifier })
                let other = try XCTUnwrap(prior.first { $0.sourceCalendarID != source.calendarIdentifier })
                let comments = prior.map {
                    EventComment(eventMirrorID: EventCommentAnchorPolicy.anchor(forMirror: $0).key,
                                 authorMemberID: "_reader", body: "thread-\($0.sourceCalendarID)")
                }
                let shadows = service.makeShadows(from: originals, selectedCalendarIDs: ids,
                    ownerMemberID: "_me", uploadedAt: sync.addingTimeInterval(-120))
                shadows.forEach { $0.isTombstone = true }
                if foreignWriter { prior.forEach { $0.sourceCalendarID = "remote-\($0.sourceCalendarID)" } }
                other.deletedAt = sync
                let cloud = [other, mine.withdrawn(at: sync.addingTimeInterval(-60))]
                let defaults = EventMirrorKeyPolicy.defaultRecordNames(
                    for: [source], ownerMemberID: "_me", existingShadows: shadows)
                let kept = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                    [source], existingShadows: shadows, existingMirrors: cloud, defaultRecordNames: defaults)
                let result = OwnRecordAdoptionPolicy.resolve(
                    events: [source], ownerMemberID: "_me", defaultRecordNames: defaults,
                    stableKeys: EventStableKeyPolicy.stableKeys(for: [source]), keptKeys: kept,
                    confirmedKeys: [], confirmedTombstoneKeys: Set(prior.map(\.mirrorKey)),
                    shadowCalendarIDs: Dictionary(uniqueKeysWithValues: shadows.map { ($0.id, $0.calendarIdentifier) }),
                    cloudOwnMirrors: cloud, cloudCoversWholeZone: true, ownCalendarIDs: ids,
                    now: sync.addingTimeInterval(60))
                XCTAssertTrue(result.heldKeys.isEmpty)
                let rebuilt = service.makeMirrors(from: [source], selectedCalendarIDs: [source.calendarIdentifier],
                    ownerMemberID: "_me", visibility: .fullDetails, keptKeys: result.keptKeys,
                    defaultRecordNames: defaults)
                let incoming = CloudKitSharedDatabaseImportPolicy.identifiedMirrors(rebuilt + [other], sharedOwnerID: "_owner")
                let live = try XCTUnwrap(incoming.first { $0.deletedAt == nil })
                XCTAssertEqual(live.mirrorKey, mine.mirrorKey)
                XCTAssertNotEqual(live.mirrorKey, other.mirrorKey)
                let anchor = EventCommentAnchorPolicy.anchor(forMirror: live)
                XCTAssertEqual(comments.filter { $0.eventMirrorID == anchor.key }.map(\.body),
                               ["thread-\(source.calendarIdentifier)"])
                let visible = try XCTUnwrap(WidgetAgendaSourcePolicy.items(
                    currentMemberID: "_reader", partnerMemberID: "_owner",
                    visibleMirrors: incoming, visibleInvitations: []))
                XCTAssertEqual(visible, [.init(title: "Workshop", start: source.startDate, end: source.endDate)])
            }
        }
    }
}


// Append to SyncTests.swift in the widget + uncheckedCalendars validation tree.
final class AgendaWithdrawal124Tests: XCTestCase {
    @MainActor
    func testRetryAfterRemovingCalendarWithdrawsOnlyItsPublishedEvent() throws {
        let id = UUID().uuidString
        let ownerDefaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let viewerDefaults = try XCTUnwrap(UserDefaults(suiteName: id + ".reader"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            ownerDefaults.removePersistentDomain(forName: id)
            viewerDefaults.removePersistentDomain(forName: id + ".reader")
            try? FileManager.default.removeItem(at: dir)
        }
        let calendar = CalendarDescriptor(id: "home", title: "Home", colorHex: "#123456",
                                          allowsContentModifications: true, sourceTitle: "iCloud")
        let owner = SettingsStore(defaults: ownerDefaults)
        owner.selectedCalendarIDs = ["home", "continued"]
        let sync = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        let t = sync.addingTimeInterval(3600)
        let removed = ownEvent(id: "first", calendar: "home", start: t.timeIntervalSince1970, title: "First")
        let next = ownEvent(id: "next", calendar: "continued", external: "UID-next",
                            start: t.timeIntervalSince1970 + 7200, title: "Next")
        let originals = ownMirrors(of: [removed, next])
        let first = try XCTUnwrap(originals.first { $0.sourceCalendarID == "home" })
        first.sourceCalendarID = "another-device"
        let shadows = EventMirrorService().makeShadows(from: [removed, next],
            selectedCalendarIDs: owner.selectedCalendarIDs, ownerMemberID: "_me", uploadedAt: sync)
        let viewer = SettingsStore(defaults: viewerDefaults)
        viewer.currentMemberID = "_reader"
        viewer.partnerShareOwnerID = "_owner"
        viewer.iCloudSharingEnabled = true
        let store = WidgetAgendaStore(directory: dir)
        let host = try LiveAgenda(store: store) {}
        let container = try ShareCalModelContainer.make(isStoredInMemoryOnly: true)
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        func receive(_ records: [EventMirror]) throws {
            let model = ModelContext(container)
            let incoming = CloudKitSharedDatabaseImportPolicy.identifiedMirrors(records, sharedOwnerID: "_owner")
            for item in incoming { try EventMirrorStore.upsert(item, modelContext: model) }
            try model.save()
            host.imported(host.begin(viewer), settings: viewer, in: ModelContext(container), awaitingInvitations: true)
        }
        try receive(originals)
        let before = store.read(at: t, viewer: utc, fallback: .english)
        let oldFrame = try XCTUnwrap(before.frames.first)
        guard case .ready(let active) = before.timeline.entries.first?.state else { return XCTFail("Initial read") }
        XCTAssertEqual(active.current?.title, "First")

        owner.toggleCalendarSelection("home", isSelected: false, calendars: [calendar])
        let restarted = SettingsStore(defaults: ownerDefaults)
        XCTAssertEqual(restarted.uncheckedCalendars.map(\.id), ["home"])
        func plan(_ selected: Set<String>) -> CalendarWithdrawalPolicy.Plan {
            CalendarWithdrawalPolicy.plan(
                cloudOwnMirrors: originals, generated: [], currentKeys: [], shadows: shadows,
                sharedCalendarIDs: selected, calendars: [], unchecked: restarted.uncheckedCalendars,
                selectionIsDeliberate: true, syncStartedAt: sync.addingTimeInterval(60))
        }
        XCTAssertTrue(plan(["home", "continued"]).withdrawals.isEmpty)
        let pending = plan(restarted.selectedCalendarIDs)
        XCTAssertEqual(pending.withdrawals.map(\.mirrorKey), [first.mirrorKey])
        // Simulate an unsuccessful upload by not delivering it or settling the pending selection.
        XCTAssertEqual(store.read(at: t, viewer: utc, fallback: .english).publication, before.publication)
        let retry = plan(restarted.selectedCalendarIDs)
        try receive(retry.withdrawals)
        let after = store.read(at: t, viewer: utc, fallback: .english)
        guard case .ready(let gap) = after.timeline.entries.first?.state,
              case .event(let following) = gap.upcoming else { return XCTFail("Expected the other calendar") }
        XCTAssertNil(gap.current)
        XCTAssertEqual(following.title, "Next")
        XCTAssertEqual(gap.remainingMinutes(at: t), 120)
        XCTAssertNil(oldFrame.resolve(in: store, renderedAt: t, viewer: utc, fallback: .english).entry.header)
        let payload = try Data(contentsOf: dir.appendingPathComponent("agenda.json"))
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("First"))
    }
}


// Append to SyncTests.swift in the widget + checkArrivedCalendars validation tree.
final class AgendaArrival125Tests: XCTestCase {
    func testArrivalAndCancellationSurviveRestartAndAnOlderSelection() throws {
        let home = CalendarDescriptor(id: "late", title: "Home", colorHex: "#123456",
                                      allowsContentModifications: true, sourceTitle: "iCloud")
        let reference = CalendarReference(sourceTitle: "iCloud", title: "Home")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let event = ownEvent(id: "e", calendar: home.id, start: t.timeIntervalSince1970, title: "Private")
        var original = OwnRelayedSettings()
        original.calendars = .init(references: [reference], updatedAt: t.addingTimeInterval(-300))
        var cancelled = OwnRelayedSettings()
        cancelled.calendars = .init(references: [], updatedAt: t.addingTimeInterval(-180))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        for cancel in [false, true] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let phone = SettingsStore(defaults: defaults)
            phone.adoptRelayedSettings(original, calendars: [])
            phone.rememberRelayedCalendars(original, calendars: [])
            XCTAssertFalse(phone.selectedCalendarIDs.contains(home.id))
            if cancel {
                phone.adoptRelayedSettings(cancelled, calendars: [])
                phone.rememberRelayedCalendars(cancelled, calendars: [])
            }
            let restarted = SettingsStore(defaults: defaults)
            restarted.checkArrivedCalendars(cloudCalendars: original.calendars, calendars: [home])
            let local = restarted.relayedSettingsSnapshot(calendars: [home], cloudCalendars: original.calendars)
            let merged = OwnSettingsRelayMergePolicy.merge(local: local, cloud: original)
            restarted.adoptRelayedSettings(merged, calendars: [home])
            XCTAssertEqual(restarted.selectedCalendarIDs.contains(home.id), !cancel)
            XCTAssertEqual(merged.calendars?.references.contains(reference), !cancel)
            let sent = EventMirrorService().makeMirrors(from: [event], selectedCalendarIDs: restarted.selectedCalendarIDs,
                                                        ownerMemberID: "_me", visibility: .busyOnly)
            let incoming = CloudKitSharedDatabaseImportPolicy.identifiedMirrors(sent, sharedOwnerID: "_owner")
            let items = try XCTUnwrap(WidgetAgendaSourcePolicy.items(
                currentMemberID: "_reader", partnerMemberID: "_owner",
                visibleMirrors: incoming, visibleInvitations: []))
            XCTAssertEqual(items.count, cancel ? 0 : 1)
            let input = WidgetAgendaPolicy.Input.authorized(.init(
                partnerName: "A", coverage: t..<t.addingTimeInterval(7200), items: items))
            guard case .ready(let view) = WidgetAgendaPolicy.state(
                for: input, at: t, viewerZone: utc, activePartnerZone: nil
            ) else { return XCTFail("Missing projection") }
            XCTAssertEqual(view.current != nil, !cancel)
            XCTAssertNil(view.current?.title)
            XCTAssertEqual(view.remainingMinutes(at: t), cancel ? nil : 60)
            XCTAssertEqual(view.upcoming, .incomplete)
        }
    }
}


// Append to SyncTests.swift only when both selection changes are present.
final class AgendaSelection124And125Tests: XCTestCase {
    func testLateCalendarDoesNotUndoAnotherWithdrawalDuringTheSameRelay() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func calendar(_ id: String, title: String) -> CalendarDescriptor {
            CalendarDescriptor(id: id, title: title, colorHex: "#123456", allowsContentModifications: true,
                               sourceTitle: "iCloud")
        }
        let removed = calendar("gone", title: "Home")
        let arrived = calendar("new", title: "Trip")
        let oldReference = CalendarReference(sourceTitle: "iCloud", title: "Home")
        let newReference = CalendarReference(sourceTitle: "iCloud", title: "Trip")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var first = OwnRelayedSettings()
        first.calendars = .init(references: [oldReference, newReference], updatedAt: t.addingTimeInterval(-300))
        let phone = SettingsStore(defaults: defaults)
        phone.adoptRelayedSettings(first, calendars: [removed])
        phone.rememberRelayedCalendars(first, calendars: [removed])
        XCTAssertEqual(phone.selectedCalendarIDs, [removed.id])
        let original = ownEvent(id: "a", calendar: removed.id, start: t.timeIntervalSince1970, title: "Old")
        let previous = ownMirrors(of: [original])
        let service = EventMirrorService()
        let shadows = service.makeShadows(from: [original], selectedCalendarIDs: phone.selectedCalendarIDs,
                                          ownerMemberID: "_me", uploadedAt: t.addingTimeInterval(-280))
        phone.toggleCalendarSelection(removed.id, isSelected: false, calendars: [removed])
        phone.calendarSelectionUpdatedAt = t.addingTimeInterval(-180)
        let resumed = SettingsStore(defaults: defaults)
        resumed.checkArrivedCalendars(cloudCalendars: first.calendars, calendars: [arrived])
        let snapshot = resumed.relayedSettingsSnapshot(calendars: [arrived], cloudCalendars: first.calendars)
        let merged = OwnSettingsRelayMergePolicy.merge(local: snapshot, cloud: first)
        resumed.adoptRelayedSettings(merged, calendars: [arrived])
        resumed.rememberRelayedCalendars(merged, calendars: [arrived])
        XCTAssertEqual(merged.calendars?.references, [newReference])
        XCTAssertEqual(resumed.selectedCalendarIDs, [arrived.id])
        XCTAssertEqual(resumed.uncheckedCalendars.map(\.id), [removed.id])
        let trip = CalendarSourceEvent(eventIdentifier: "b", calendarIdentifier: arrived.id, calendarTitle: "Trip",
            calendarColorHex: "#123456", startDate: t, endDate: t.addingTimeInterval(1200), occurrenceStartDate: t,
            isAllDay: false, timeZoneIdentifier: "UTC", title: "New", location: nil, notes: nil,
            url: nil, externalIdentifier: "trip-uid")
        let sent = service.makeMirrors(from: [trip], selectedCalendarIDs: resumed.selectedCalendarIDs,
                                       ownerMemberID: "_me", visibility: .fullDetails)
        let plan = CalendarWithdrawalPolicy.plan(
            cloudOwnMirrors: previous + sent, generated: sent, currentKeys: Set(sent.map(\.mirrorKey)), shadows: shadows,
            sharedCalendarIDs: resumed.selectedCalendarIDs, calendars: [arrived], unchecked: resumed.uncheckedCalendars,
            selectionIsDeliberate: true, syncStartedAt: t.addingTimeInterval(-60))
        XCTAssertEqual(plan.withdrawals.map(\.mirrorKey), previous.map(\.mirrorKey))
        let incoming = CloudKitSharedDatabaseImportPolicy.identifiedMirrors(plan.withdrawals + sent, sharedOwnerID: "_owner")
        let items = try XCTUnwrap(WidgetAgendaSourcePolicy.items(currentMemberID: "_reader", partnerMemberID: "_owner",
            visibleMirrors: incoming, visibleInvitations: []))
        XCTAssertEqual(items, [.init(title: "New", start: t, end: t.addingTimeInterval(1200))])
        // An older relayed selection cannot check the deleted calendar again.
        resumed.checkArrivedCalendars(cloudCalendars: first.calendars, calendars: [removed, arrived])
        XCTAssertEqual(resumed.selectedCalendarIDs, [arrived.id])
    }
}


// Append to SyncTests.swift after AgendaWithdrawal124Tests in withdrawal experiments only.
final class AgendaLate124Tests: XCTestCase {
    func testInspectSameKeyAfterWithdrawalSettlesAndCalendarDisappears() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let phone = SettingsStore(defaults: defaults)
        let home = CalendarDescriptor(id: "home", title: "Home", colorHex: "#123456",
                                      allowsContentModifications: true, sourceTitle: "iCloud")
        let work = CalendarDescriptor(id: "work", title: "Work", colorHex: "#123456",
                                      allowsContentModifications: true, sourceTitle: "iCloud")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        phone.selectedCalendarIDs = [home.id, work.id]
        phone.calendarSelectionUpdatedAt = t.addingTimeInterval(-120)
        let original = phone.relayedSettingsSnapshot(calendars: [home, work])
        phone.rememberRelayedCalendars(original, calendars: [home, work])
        let event = ownEvent(id: "one", calendar: home.id, start: t.timeIntervalSince1970 + 3600)
        let live = try XCTUnwrap(ownMirrors(of: [event]).first)
        let shadows = EventMirrorService().makeShadows(from: [event], selectedCalendarIDs: phone.selectedCalendarIDs,
                                                       ownerMemberID: "_me", uploadedAt: t.addingTimeInterval(-90))
        let shadow = try XCTUnwrap(shadows.first)
        XCTAssertEqual(shadow.id, live.mirrorKey)
        phone.toggleCalendarSelection(home.id, isSelected: false, calendars: [home, work])
        phone.calendarSelectionUpdatedAt = t.addingTimeInterval(-60)
        let local = phone.relayedSettingsSnapshot(calendars: [work], cloudCalendars: original.calendars)
        let merged = OwnSettingsRelayMergePolicy.merge(local: local, cloud: original)
        phone.adoptRelayedSettings(merged, calendars: [work])
        phone.rememberRelayedCalendars(merged, calendars: [work])
        let refs = try XCTUnwrap(merged.calendars).references
        XCTAssertEqual(refs, [CalendarReference(sourceTitle: "iCloud", title: "Work")])
        func plan(_ settings: SettingsStore, at date: Date) -> CalendarWithdrawalPolicy.Plan {
            CalendarWithdrawalPolicy.plan(cloudOwnMirrors: [live], generated: [], currentKeys: [], shadows: shadows,
                sharedCalendarIDs: settings.selectedCalendarIDs, calendars: [work], unchecked: settings.uncheckedCalendars,
                selectionIsDeliberate: (settings.calendarSelectionUpdatedAt ?? .distantPast) > .distantPast,
                syncStartedAt: date)
        }
        XCTAssertEqual(plan(phone, at: t).withdrawals.map(\.mirrorKey), [live.mirrorKey])
        live.sourceCalendarID = "other-device"
        let first = plan(phone, at: t)
        XCTAssertEqual(first.withdrawals.map(\.mirrorKey), [live.mirrorKey])
        let withdrawn = try XCTUnwrap(first.withdrawals.first)
        XCTAssertTrue(withdrawn.isWithdrawn)
        // Assume the write succeeded. Apply the coordinator's post-write shadow rule.
        let gone = first.settledShadowKeys.union(first.withdrawals.map(\.mirrorKey))
        for row in shadows where gone.contains(row.id) { row.isTombstone = true }
        let settled = UncheckedCalendarPolicy.settled(phone.uncheckedCalendars,
            sharedCalendarIDs: phone.selectedCalendarIDs, relayedReferences: Set(refs), calendars: [work])
        phone.forgetUncheckedCalendars(settled)
        let restarted = SettingsStore(defaults: defaults)
        XCTAssertEqual(restarted.selectedCalendarIDs, [work.id])
        XCTAssertTrue(restarted.uncheckedCalendars.isEmpty)
        XCTAssertTrue(shadow.isTombstone)
        // Synthetic input only: suppose another device later replaced that key with a live record.
        XCTAssertEqual(live.mirrorKey, withdrawn.mirrorKey)
        XCTAssertNil(live.deletedAt)
        let later = plan(restarted, at: t.addingTimeInterval(60))
        print("LATE124_PLAN first=\(first.withdrawals.count) settled=\(settled.count) pending=\(restarted.uncheckedCalendars.count) tombstone=\(shadow.isTombstone) second=\(later.withdrawals.count) restored=\(later.restorations.count)")
    }
}
