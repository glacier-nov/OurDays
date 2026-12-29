// Append to SyncTests.swift to use the same source-event fixtures as the sync suite.
final class GroupCoverageIntegrationTests: XCTestCase {
    private let issued = Date(timeIntervalSince1970: 900)

    private func proof(_ mirrors: [EventMirror], busy: Bool = false) throws -> AgendaCoverage {
        let current = try AgendaCoverage.fingerprint(mirrors, owner: "_me", since: issued, busyOnly: busy)
        let previous = try AgendaCoverage.fingerprint(mirrors, owner: "_me", since: issued,
                                                      busyOnly: busy, previous: true)
        return AgendaCoverage(owner: "_me", recipient: "_peer", share: "pair", issued: issued,
                              busyOnly: busy, digest: current, previousDigest: previous)
    }

    private func read(_ proof: AgendaCoverage, _ mirrors: [EventMirror]) throws -> WidgetAgendaPolicy.Snapshot {
        try proof.snapshot(owner: "_me", recipient: "_peer", share: "pair", at: issued,
                           name: "Lake", personal: [], shared: mirrors, invitations: [])
    }

    private func events(_ n: Int, device: String) -> [CalendarSourceEvent] {
        (0..<n).map { ownEvent(id: "\(device)-event-\($0)", calendar: "\(device)-cal-\($0)") }
    }

    private func reconcile(_ candidates: [EventMirror], all: [EventMirror],
                           prior: [EventMirror]) -> [EventMirror] {
        let expanded = OwnRecordUploadFilterPolicy.includingSharedKeyGroups(candidates, among: all)
        var state = Dictionary(uniqueKeysWithValues: prior.map { ($0.mirrorKey, $0) })
        let writes = OwnRecordUploadFilterPolicy.uploads(expanded, cloudByKey: state, adoptedKeys: [])
        for row in writes { state[row.mirrorKey] = row }
        return Array(state.values)
    }

    func testOneEditRepairsOtherRecordAndRejectsStaleCoverage() throws {
        for n in 1...3 {
            let source = events(n, device: "p")
            let desired = ownMirrors(of: source)
            let old = ownMirrors(of: source)
            let stale = try proof(old)
            let changed = desired[0]
            changed.endDate = changed.endDate.addingTimeInterval(300)
            // A second device previously wrote the edit under the wrong name.
            if n > 1 { old[1].endDate = changed.endDate }
            let marker = try proof(desired)
            XCTAssertThrowsError(try read(marker, old))
            let repaired = reconcile([changed], all: desired, prior: old)
            XCTAssertFalse(stale.matches(repaired))
            let value = try read(marker, repaired.reversed())
            XCTAssertEqual(value.items.count, n)
            XCTAssertEqual(value.items.filter { $0.end == changed.endDate }.count, 1)
            XCTAssertEqual(value.validUntil, issued.addingTimeInterval(6 * 3600))
            XCTAssertThrowsError(try read(marker, repaired + [changed]))
        }
    }

    func testDeletionAndYieldHaveDifferentEffectsOnCoverage() throws {
        for n in 2...3 {
            let source = events(n, device: "p")
            let original = ownMirrors(of: source)
            let stale = try proof(original)
            let desired = ownMirrors(of: source)
            desired[0].deletedAt = issued
            let wrong = ownMirrors(of: source)
            wrong[1].deletedAt = issued
            let marker = try proof(Array(desired.dropFirst()))
            XCTAssertFalse(marker.matches(wrong))
            let repaired = reconcile([desired[0]], all: desired, prior: wrong)
            XCTAssertEqual(try read(marker, repaired).items.count, n - 1)
            XCTAssertFalse(stale.matches(repaired))

            let mac = events(n, device: "mac")
            let copies = ownMirrors(of: mac)
            let result = OwnRecordAdoptionPolicy.resolve(
                events: mac, stableKeys: EventStableKeyPolicy.stableKeys(for: mac), keptKeys: [:],
                confirmedKeys: Set(copies.map(\.mirrorKey)), cloudOwnMirrors: copies + original,
                cloudCoversWholeZone: true, mayStartNewRecords: true, isRunningOnMac: true,
                ownCalendarIDs: Set(mac.map(\.calendarIdentifier)))
            XCTAssertEqual(result.yieldedKeys, Set(copies.map(\.mirrorKey)))
            XCTAssertThrowsError(try read(stale, original + copies))
            // Mirror the coordinator's tombstone representation for displaced Mac names.
            for copy in copies where result.yieldedKeys.contains(copy.mirrorKey) {
                copy.deletedAt = issued
                copy.stableKey = ""
            }
            XCTAssertEqual(try read(stale, original + copies).items.count, n)
        }
    }

    func testBusyOnlyGroupRejectsMixedPermissionsAndMissingRows() throws {
        let source = events(3, device: "p")
        let full = ownMirrors(of: source)
        let busy = EventMirrorService().makeMirrors(from: source,
            selectedCalendarIDs: Set(source.map(\.calendarIdentifier)), ownerMemberID: "_me", visibility: .busyOnly)
        let marker = try proof(busy, busy: true)
        XCTAssertThrowsError(try read(marker, Array(busy.dropLast())))
        XCTAssertThrowsError(try read(marker, Array(busy.dropLast()) + [full[2]]))
        let applied = reconcile([busy[0]], all: busy, prior: full)
        let value = try read(marker, applied)
        XCTAssertEqual(value.items.count, 3)
        XCTAssertTrue(value.items.allSatisfy { $0.title == nil })
        XCTAssertFalse(try proof(full).matches(applied))
    }

    // Characterization: a Mac upload and a newly adopted iPhone mirror can agree
    // for sync while the widget sender cannot certify the set it read back.
    func testAdoptedCalendarIdentityDisagreesWithCoverage() throws {
        for n in 1...3 {
            let mac = events(n, device: "mac")
            let keys = mac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
            let cloud = ownMirrors(of: mac, keptKeys: Dictionary(uniqueKeysWithValues: keys.map { ($0, "mac:" + $0) }))
            let phone = events(n, device: "p")
            let result = OwnRecordAdoptionPolicy.resolve(
                events: phone, stableKeys: EventStableKeyPolicy.stableKeys(for: phone), keptKeys: [:],
                confirmedKeys: [], cloudOwnMirrors: cloud, cloudCoversWholeZone: false,
                mayStartNewRecords: true, isRunningOnMac: false)
            let local = ownMirrors(of: phone, keptKeys: result.keptKeys)
            let byKey = Dictionary(uniqueKeysWithValues: cloud.map { ($0.mirrorKey, $0) })
            XCTAssertEqual(result.adoptedKeys, Set(byKey.keys))
            XCTAssertTrue(result.heldKeys.isEmpty)
            XCTAssertTrue(OwnRecordUploadFilterPolicy.uploads(local, cloudByKey: byKey,
                                                               adoptedKeys: result.adoptedKeys).isEmpty)
            for row in local {
                let prior = try XCTUnwrap(byKey[row.mirrorKey])
                XCTAssertTrue(OwnRecordUploadFilterPolicy.hasSameContent(row, as: prior))
                XCTAssertNotEqual(row.sourceCalendarID, prior.sourceCalendarID)
            }
            let marker = try proof(local)
            XCTAssertTrue(marker.matches(local))
            XCTAssertFalse(marker.matches(cloud))
            XCTAssertThrowsError(try read(marker, cloud))
        }
    }

    func testDroppingOneSourceRecomputesKeysShadowsTombstonesAndCoverage() throws {
        let service = EventMirrorService()
        let window = DateInterval(start: issued, duration: 86400)
        for n in 2...3 {
            let all = events(n, device: "phone")
            let selected = Set(all.map(\.calendarIdentifier))
            let prior = ownMirrors(of: all)
            let existing = service.makeShadows(from: all, selectedCalendarIDs: selected,
                                               uploadedAt: issued.addingTimeInterval(-60))
            let survivors = Array(all.dropFirst())
            let kept = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                survivors, existingShadows: existing, existingMirrors: prior)
            let adoption = OwnRecordAdoptionPolicy.resolve(
                events: survivors, stableKeys: EventStableKeyPolicy.stableKeys(for: survivors),
                keptKeys: kept, confirmedKeys: Set(existing.map(\.id)), cloudOwnMirrors: [],
                cloudCoversWholeZone: false, mayStartNewRecords: true, isRunningOnMac: false,
                ownCalendarIDs: selected)
            XCTAssertTrue(adoption.heldKeys.isEmpty)
            XCTAssertTrue(adoption.adoptedKeys.isEmpty)
            let live = service.makeMirrors(from: survivors, selectedCalendarIDs: selected,
                ownerMemberID: "_me", visibility: .fullDetails, keptKeys: adoption.keptKeys)
            let active = service.makeShadows(from: survivors, selectedCalendarIDs: selected,
                                            uploadedAt: nil, keptKeys: adoption.keptKeys)
            let keys = Set(live.map(\.mirrorKey))
            XCTAssertEqual(keys, Set(prior.dropFirst().map(\.mirrorKey)))
            let gone = service.deletedShadows(existingEventKeys: keys, shadows: existing,
                                              selectedCalendarIDs: selected, syncWindow: window)
            XCTAssertEqual(gone.map(\.id), [prior[0].mirrorKey])
            let fromShadows = service.deletedMirrorTombstones(for: gone, existingMirrors: prior,
                                                              deletedAt: issued)
            let fromMirrors = service.deletedMirrorTombstones(existingEventKeys: keys, existingMirrors: prior,
                selectedCalendarIDs: selected, syncWindow: window, deletedAt: issued)
            XCTAssertEqual(fromShadows.map(\.mirrorKey), [prior[0].mirrorKey])
            XCTAssertEqual(fromMirrors.map(\.mirrorKey), [prior[0].mirrorKey])
            let deleted = Dictionary((fromShadows + fromMirrors).map { ($0.mirrorKey, $0) },
                                     uniquingKeysWith: { _, last in last })
            let group = live + Array(deleted.values)
            let changed = CloudKitMirrorSyncPolicy.mirrorsNeedingUpload(group,
                activeShadows: active, existingShadows: existing, existingLocalMirrors: prior)
            // The sole survivor drops the calendar-title discriminator. With two
            // survivors the key is unchanged and expansion must add both of them.
            XCTAssertEqual(live[0].stableKey == prior[1].stableKey, n == 3)
            XCTAssertEqual(changed.count, n == 2 ? 2 : 1)
            let expanded = OwnRecordUploadFilterPolicy.includingSharedKeyGroups(changed, among: group)
            XCTAssertEqual(Set(expanded.map(\.mirrorKey)), Set(prior.map(\.mirrorKey)))
            XCTAssertEqual(expanded.count, n)

            // Model the other device having tombstoned a different record name.
            let wrongKeys = Set(prior.map(\.mirrorKey)).subtracting([prior[1].mirrorKey])
            let wrong = service.deletedMirrorTombstones(existingEventKeys: wrongKeys, existingMirrors: prior,
                selectedCalendarIDs: selected, syncWindow: window, deletedAt: issued)
            var cloud = Dictionary(uniqueKeysWithValues: prior.map { ($0.mirrorKey, $0) })
            for mirror in wrong { cloud[mirror.mirrorKey] = mirror }
            let marker = try proof(live)
            XCTAssertFalse(marker.matches(Array(cloud.values)))
            let writes = OwnRecordUploadFilterPolicy.uploads(expanded, cloudByKey: cloud,
                                                              adoptedKeys: adoption.adoptedKeys)
            for mirror in writes { cloud[mirror.mirrorKey] = mirror }
            let actual = Array(cloud.values)
            XCTAssertEqual(Set(actual.filter { $0.deletedAt == nil }.map(\.mirrorKey)), keys)
            XCTAssertFalse(try proof(prior).matches(actual))
            XCTAssertEqual(try read(marker, actual).items.count, n - 1)
        }
    }
}
