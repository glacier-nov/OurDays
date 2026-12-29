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


// Reuse the sync suite's virtual calendar fixtures, never a live account.
import CloudKit

final class AdoptedAgendaSourceTests: XCTestCase {
    private let issued = Date(timeIntervalSince1970: 9_000)

    private struct Fixture {
        let events: [CalendarSourceEvent]
        let rows: [EventMirror]
        let cloud: [EventMirror]
        let marker: AgendaCoverage
        let selected: Set<String>
        let kept: [String: String]
        let keys: Set<String>
        let source: AdoptedAgendaSource

        func check(_ records: [EventMirror], selected selection: Set<String>? = nil,
                   calendars: Set<String>? = nil, at date: Date? = nil) throws -> AgendaCoverage {
            try source.reconcile(marker, actual: records, selected: selection ?? selected,
                                 calendars: calendars ?? selected, now: date ?? marker.issued)
        }
    }

    private func fixture(_ n: Int, previous: Bool = false, busy: Bool = false) throws -> Fixture {
        func events(_ device: String) -> [CalendarSourceEvent] {
            (0..<n).map { i in
                ownEvent(id: "\(device)-\(i)", calendar: "\(device)-cal-\(i)",
                         start: (i == 0 && previous) ? 1_800 : 10_800)
            }
        }
        func mirrors(_ events: [CalendarSourceEvent], _ keys: [String: String]) -> [EventMirror] {
            EventMirrorService().makeMirrors(from: events, selectedCalendarIDs: Set(events.map(\.calendarIdentifier)),
                ownerMemberID: "_me", visibility: busy ? .busyOnly : .fullDetails, keptKeys: keys)
        }
        let mac = events("desktop")
        let phone = events("phone")
        let names = mac.map { EventMirrorKeyPolicy.makeMirrorKey(for: $0) }
        let remote = mirrors(mac, Dictionary(uniqueKeysWithValues: names.map { ($0, "mac:" + $0) }))
        let adoption = OwnRecordAdoptionPolicy.resolve(
            events: phone, stableKeys: EventStableKeyPolicy.stableKeys(for: phone), keptKeys: [:],
            confirmedKeys: [], cloudOwnMirrors: remote, cloudCoversWholeZone: false,
            mayStartNewRecords: true, isRunningOnMac: false)
        let local = mirrors(phone, adoption.keptKeys)
        let selected = Set(phone.map(\.calendarIdentifier))
        let source = try XCTUnwrap(AdoptedAgendaSource(rows: local, selected: selected, owner: "_me", at: issued,
                                                       kept: adoption.keptKeys, adopted: adoption.adoptedKeys, confirmed: [],
                                                       firstRead: remote, localCalendars: selected))
        let marker = AgendaCoverage(owner: "_me", recipient: "_peer", share: "pair", issued: issued, busyOnly: busy,
            digest: try AgendaCoverage.fingerprint(local, owner: "_me", since: issued, busyOnly: busy),
            previousDigest: try AgendaCoverage.fingerprint(local, owner: "_me", since: issued, busyOnly: busy, previous: true))
        return Fixture(events: phone, rows: local, cloud: remote, marker: marker, selected: selected, kept: adoption.keptKeys,
                       keys: adoption.adoptedKeys, source: source)
    }

    func testNextSyncUsesConfirmedLiveShadowsWithoutASecondAdoption() throws {
        for n in 1...3 {
            let f = try fixture(n)
            let service = EventMirrorService()
            let shadows = service.makeShadows(from: f.events, selectedCalendarIDs: f.selected,
                                              uploadedAt: issued, keptKeys: f.kept)
            let kept = EventMirrorKeyPolicy.keptKeysForRescheduledEvents(
                f.events, existingShadows: shadows, existingMirrors: f.rows)
            let confirmed = Set(shadows.filter { $0.lastUploadedAt != nil && !$0.isTombstone }.map(\.id))
            XCTAssertEqual(confirmed, f.keys)
            XCTAssertEqual(confirmed.count, n)
            let next = OwnRecordAdoptionPolicy.resolve(
                events: f.events, stableKeys: EventStableKeyPolicy.stableKeys(for: f.events), keptKeys: kept,
                confirmedKeys: confirmed, cloudOwnMirrors: [], cloudCoversWholeZone: false,
                mayStartNewRecords: true, isRunningOnMac: false, ownCalendarIDs: f.selected)
            XCTAssertEqual(next.keptKeys, f.kept)
            XCTAssertTrue(next.adoptedKeys.isEmpty)
            XCTAssertTrue(next.heldKeys.isEmpty)
            let local = service.makeMirrors(from: f.events, selectedCalendarIDs: f.selected,
                ownerMemberID: "_me", visibility: .fullDetails, keptKeys: next.keptKeys)
            let now = issued.addingTimeInterval(60)
            var source = try XCTUnwrap(AdoptedAgendaSource(rows: local, selected: f.selected, owner: "_me",
                at: now, kept: next.keptKeys, adopted: next.adoptedKeys, confirmed: confirmed,
                firstRead: [], localCalendars: f.selected))
            XCTAssertNil(AdoptedAgendaSource(rows: local, selected: f.selected, owner: "_me",
                at: now, kept: next.keptKeys, adopted: next.adoptedKeys, confirmed: [],
                firstRead: [], localCalendars: f.selected))
            let marker = AgendaCoverage(owner: "_me", recipient: "_peer", share: "pair", issued: now, busyOnly: false,
                digest: try AgendaCoverage.fingerprint(local, owner: "_me", since: now, busyOnly: false),
                previousDigest: try AgendaCoverage.fingerprint(local, owner: "_me", since: now, busyOnly: false, previous: true))
            // No cloud lookup during adoption, but the sender still needs a complete read before signing.
            let actual = try f.cloud.map { mirror -> EventMirror in
                let record = EventMirrorRecordMapper.record(from: mirror, zoneID: CKRecordZone.ID(zoneName: "Sample"))
                let decoded = try EventMirrorRecordMapper.eventMirror(from: record)
                XCTAssertEqual(decoded.cloudKitRecordName, mirror.mirrorKey)
                XCTAssertEqual(decoded.sourceCalendarID, mirror.sourceCalendarID)
                XCTAssertEqual(decoded.stableKey, mirror.stableKey)
                return decoded
            }
            XCTAssertFalse(marker.matches(actual))
            XCTAssertThrowsError(try source.reconcile(marker, actual: actual, selected: f.selected,
                                                      calendars: f.selected, now: now))
            let missing = try source.missingStableKeys(marker, actual: actual, selected: f.selected,
                                                       calendars: f.selected, now: now)
            XCTAssertEqual(missing, Set(actual.compactMap(\.stableKey)))
            XCTAssertFalse(missing.isEmpty)
            var failed = source
            failed.bindConfirmed([])
            XCTAssertThrowsError(try failed.reconcile(marker, actual: actual, selected: f.selected,
                                                      calendars: f.selected, now: now))
            var conflict = source
            let originalID = f.cloud[0].sourceCalendarID
            f.cloud[0].sourceCalendarID = "foreign-changed"
            conflict.bindConfirmed(f.cloud)
            f.cloud[0].sourceCalendarID = originalID
            XCTAssertThrowsError(try conflict.reconcile(marker, actual: actual, selected: f.selected,
                                                        calendars: f.selected, now: now))
            source.bindConfirmed(f.cloud)
            let result = try source.reconcile(marker, actual: actual, selected: f.selected, calendars: f.selected, now: now)
            XCTAssertTrue(result.matches(actual))
            XCTAssertEqual(result.expires, marker.expires)
            actual[0].notes = "Changed since confirmation"
            XCTAssertThrowsError(try source.reconcile(marker, actual: actual, selected: f.selected,
                                                      calendars: f.selected, now: now))
        }
    }

    func testCloudCalendarNamesRequireTheSameBoundRecordsAndUnchangedDeadline() throws {
        for n in 1...3 {
            let f = try fixture(n)
            XCTAssertFalse(f.marker.matches(f.cloud))
            let after = try f.check(f.cloud.reversed(), at: issued.addingTimeInterval(300))
            let decoded = try JSONDecoder().decode(AgendaCoverage.self, from: JSONEncoder().encode(after))
            XCTAssertEqual(decoded.issued, issued)
            XCTAssertEqual(decoded.expires, f.marker.expires)
            XCTAssertTrue(decoded.matches(f.cloud))
            XCTAssertFalse(decoded.matches(f.rows))
            XCTAssertEqual(try decoded.snapshot(owner: "_me", recipient: "_peer", share: "pair",
                at: issued, name: "Lake", personal: [], shared: f.cloud, invitations: []).items.count, n)
            XCTAssertThrowsError(try decoded.snapshot(owner: "_me", recipient: "_other", share: "pair",
                at: issued, name: "Lake", personal: [], shared: f.cloud, invitations: []))
            XCTAssertThrowsError(try f.check(f.cloud, at: f.marker.expires))
            XCTAssertThrowsError(try f.check(f.cloud, at: issued.addingTimeInterval(-1)))
        }
    }

    func testHistoricalAndBusyOnlyCoverageKeepBothChecks() throws {
        let f = try fixture(2, previous: true, busy: true)
        let marker = try f.check(f.cloud)
        XCTAssertTrue(marker.busyOnly)
        XCTAssertNotNil(marker.previousDigest)
        XCTAssertFalse(marker.matches(f.cloud.filter { $0.endDate > issued }))
        let value = try marker.snapshot(owner: "_me", recipient: "_peer", share: "pair",
            at: issued, name: "Lake", personal: [], shared: f.cloud, invitations: [])
        XCTAssertEqual(value.items.count, 2)
        XCTAssertTrue(value.items.allSatisfy { $0.title == nil })
        let prior = try XCTUnwrap(f.cloud.first { $0.endDate <= issued })
        prior.visibilityRawValue = EventVisibility.fullDetails.rawValue
        XCTAssertThrowsError(try f.check(f.cloud))
        XCTAssertFalse(marker.matches(f.cloud))
    }

    func testNoReconciliationWithoutCompleteBindingsAndCalendarPermission() throws {
        let f = try fixture(2)
        XCTAssertNil(AdoptedAgendaSource(rows: f.rows, selected: f.selected, owner: "_me", at: issued,
                                         kept: f.kept, adopted: [], confirmed: [], firstRead: f.cloud, localCalendars: f.selected))
        XCTAssertNil(AdoptedAgendaSource(rows: f.rows, selected: f.selected, owner: "_me", at: issued,
                                         kept: [:], adopted: f.keys, confirmed: [], firstRead: f.cloud, localCalendars: f.selected))
        XCTAssertNil(AdoptedAgendaSource(rows: f.rows, selected: f.selected, owner: "_other", at: issued,
                                         kept: f.kept, adopted: f.keys, confirmed: [], firstRead: f.cloud, localCalendars: f.selected))
        XCTAssertThrowsError(try f.check(f.cloud, selected: []))
        XCTAssertThrowsError(try f.check(f.cloud, calendars: []))
        XCTAssertThrowsError(try f.check(f.cloud, calendars: f.selected.union([f.cloud[0].sourceCalendarID])))
        XCTAssertThrowsError(try f.check(Array(f.cloud.dropFirst())))
        XCTAssertThrowsError(try f.check(f.cloud + [f.cloud[0]]))
        let partial = try XCTUnwrap(AdoptedAgendaSource(rows: f.rows, selected: f.selected, owner: "_me",
            at: issued, kept: f.kept, adopted: [f.cloud[0].mirrorKey], confirmed: [],
            firstRead: f.cloud, localCalendars: f.selected))
        XCTAssertThrowsError(try partial.reconcile(f.marker, actual: f.cloud, selected: f.selected,
                                                    calendars: f.selected, now: issued))
        var withdrawn = f.marker
        withdrawn.withdrawn = true
        XCTAssertThrowsError(try f.source.reconcile(withdrawn, actual: f.cloud, selected: f.selected,
                                                     calendars: f.selected, now: issued))
    }

    func testNoReconciliationOfChangesOtherThanCalendarIDs() throws {
        let changes: [(EventMirror) -> Void] = [
            { $0.ownerMemberID = "_other" }, { $0.mirrorKey += "-unrelated" }, { $0.stableKey = nil },
            { $0.stableKey = "" }, { $0.stableKey = "changed" }, { $0.cloudKitRecordName = "unknown" },
            { $0.sourceCalendarID = "" }, { $0.sourceCalendarTitle = "Different" }, { $0.title = "Different" },
            { $0.notes = "Different" }, { $0.location = "Different" }, { $0.urlString = "https://example.org" },
            { $0.calendarColorHex = "#010203" }, { $0.timeZoneIdentifier = "Asia/Tokyo" },
            { $0.startDate.addTimeInterval(0.125) }, { $0.endDate.addTimeInterval(1) },
            { $0.occurrenceStartDate.addTimeInterval(1) }, { $0.isAllDay = true },
            { $0.deletedAt = $0.startDate }, { $0.visibilityRawValue = EventVisibility.busyOnly.rawValue }
        ]
        for (i, change) in changes.enumerated() {
            let f = try fixture(2)
            change(f.cloud[1])
            XCTAssertThrowsError(try f.check(f.cloud), "change \(i)")
        }
        let f = try fixture(1)
        f.rows[0].notes = "Later"
        f.cloud[0].notes = "Later"
        XCTAssertThrowsError(try f.check(f.cloud), "local snapshot must predate the asynchronous read")
    }

    func testForeignCalendarMustMatchTheAdoptionReadAndBeNonblank() throws {
        let f = try fixture(2)
        XCTAssertTrue(try f.source.missingStableKeys(f.marker, actual: f.cloud,
            selected: f.selected, calendars: f.selected, now: issued).isEmpty)
        for bad in ["foreign-replaced", " ", "\n\t", " trailing", "trailing "] {
            let before = f.cloud[1].sourceCalendarID
            f.cloud[1].sourceCalendarID = bad
            XCTAssertThrowsError(try f.check(f.cloud))
            if bad != "foreign-replaced" {
                let malformed = try XCTUnwrap(AdoptedAgendaSource(rows: f.rows, selected: f.selected,
                    owner: "_me", at: issued, kept: f.kept, adopted: f.keys, confirmed: [],
                    firstRead: f.cloud, localCalendars: f.selected))
                XCTAssertThrowsError(try malformed.reconcile(f.marker, actual: f.cloud,
                    selected: f.selected, calendars: f.selected, now: issued))
            }
            f.cloud[1].sourceCalendarID = before
        }
        let onceLocal = try XCTUnwrap(AdoptedAgendaSource(rows: f.rows, selected: f.selected,
            owner: "_me", at: issued, kept: f.kept, adopted: f.keys, confirmed: [],
            firstRead: f.cloud, localCalendars: f.selected.union([f.cloud[0].sourceCalendarID])))
        XCTAssertThrowsError(try onceLocal.reconcile(f.marker, actual: f.cloud, selected: f.selected,
                                                     calendars: f.selected, now: issued))
        XCTAssertThrowsError(try f.check(f.cloud, selected: [f.rows[0].sourceCalendarID]))
    }

    func testMissingOrAmbiguousAdoptionCannotBeReplacedByAnExtraRead() throws {
        let f = try fixture(2)
        for invalid in [Array(f.cloud.dropFirst()), f.cloud + [f.cloud[0]]] {
            var source = try XCTUnwrap(AdoptedAgendaSource(rows: f.rows, selected: f.selected,
                owner: "_me", at: issued, kept: f.kept, adopted: f.keys, confirmed: f.keys,
                firstRead: invalid, localCalendars: f.selected))
            XCTAssertThrowsError(try source.missingStableKeys(f.marker, actual: f.cloud,
                selected: f.selected, calendars: f.selected, now: issued))
            source.bindConfirmed(f.cloud)
            XCTAssertThrowsError(try source.reconcile(f.marker, actual: f.cloud, selected: f.selected,
                                                      calendars: f.selected, now: issued))
        }
        // A selected calendar that was later unselected is still local.
        let otherCal = f.cloud[0].sourceCalendarID
        XCTAssertThrowsError(try f.check(f.cloud, calendars: f.selected.union([otherCal])))
    }
    func testSignedWindowUsesStrictOverlapAndRejectsAtDeadline() throws {
        for past in [true, false] {
            for delta in [-1.0, 0.0, 1.0] {
                let f = try fixture(1)
                let edge = issued.addingTimeInterval(past ? -26 * 3600 : 9 * 86400)
                let begin = edge.addingTimeInterval(delta - (past ? 60 : 0))
                for row in f.rows + f.cloud {
                    row.startDate = begin
                    row.endDate = begin.addingTimeInterval(60)
                }
                let source = AdoptedAgendaSource(rows: f.rows, selected: f.selected, owner: "_me", at: issued,
                    kept: f.kept, adopted: f.keys, confirmed: [], firstRead: f.cloud, localCalendars: f.selected)
                let overlaps = past ? delta > 0 : delta < 0
                XCTAssertEqual(source != nil, overlaps)
                let marker = AgendaCoverage(owner: "_me", recipient: "_peer", share: "pair", issued: issued,
                    busyOnly: false, digest: try AgendaCoverage.fingerprint(f.rows, owner: "_me", since: issued, busyOnly: false),
                    previousDigest: try AgendaCoverage.fingerprint(f.rows, owner: "_me", since: issued, busyOnly: false, previous: true))
                XCTAssertEqual(marker.matches(f.cloud), !overlaps)
                guard let source else { continue }
                let result = try source.reconcile(marker, actual: f.cloud, selected: f.selected,
                    calendars: f.selected, now: marker.expires.addingTimeInterval(-1))
                XCTAssertTrue(result.matches(f.cloud))
                XCTAssertEqual(result.expires, marker.expires)
                XCTAssertThrowsError(try source.reconcile(marker, actual: f.cloud, selected: f.selected,
                    calendars: f.selected, now: marker.expires))
            }
        }
    }

    func testSecondReadDeletionDuplicationOrDeselectionFailsClosed() throws {
        let f = try fixture(2)
        let pending = try XCTUnwrap(AdoptedAgendaSource(rows: f.rows, selected: f.selected,
            owner: "_me", at: issued, kept: f.kept, adopted: [], confirmed: f.keys,
            firstRead: [], localCalendars: f.selected))
        let keys = try pending.missingStableKeys(f.marker, actual: f.cloud, selected: f.selected,
            calendars: f.selected, now: issued)
        XCTAssertFalse(keys.isEmpty)
        for copies in [Array(f.cloud.dropFirst()), f.cloud + [f.cloud[0]]] {
            var check = pending
            check.bindConfirmed(copies)
            XCTAssertThrowsError(try check.reconcile(f.marker, actual: f.cloud, selected: f.selected,
                calendars: f.selected, now: issued))
        }
        var changed = pending
        changed.bindConfirmed(f.cloud)
        XCTAssertThrowsError(try changed.reconcile(f.marker, actual: f.cloud,
            selected: [], calendars: f.selected, now: issued))
        XCTAssertThrowsError(try changed.reconcile(f.marker, actual: f.cloud,
            selected: f.selected, calendars: [], now: issued))
    }
}
