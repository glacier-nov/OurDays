import CloudKit
import XCTest

final class LiveAgendaTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event() -> EventMirror {
        EventMirror(ownerMemberID: "_other", mirrorKey: "key", sourceCalendarID: "work", sourceCalendarTitle: "Work",
            occurrenceStartDate: now, startDate: now, endDate: now.addingTimeInterval(600), isAllDay: false,
            timeZoneIdentifier: "Europe/London", title: "Planning", location: nil, notes: nil, urlString: nil,
            calendarColorHex: "#3A86FF", visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil, cloudKitRecordName: "mirror")
    }

    private func grant(_ rows: [EventMirror], busy: Bool = false) throws -> AgendaCoverage {
        .init(owner: "_other", recipient: "_me", share: "share", issued: now, busyOnly: busy,
              digest: try AgendaCoverage.fingerprint(rows, owner: "_other", since: now, busyOnly: busy))
    }

    private func snapshot(_ grant: AgendaCoverage, _ rows: [EventMirror], viewer: String = "_me",
                          share: String = "share", at date: Date? = nil) throws -> WidgetAgendaPolicy.Snapshot {
        try grant.snapshot(owner: "_other", recipient: viewer, share: share, at: date ?? now,
                           name: "Lake", personal: [], shared: rows, invitations: [])
    }

    func testOnlyTheFixedCalendarRouteIsAccepted() throws {
        XCTAssertTrue(AgendaShared.opensToday(AgendaShared.destination))
        for suffix in ["?event=1", "#person", "/tomorrow"] {
            let url = try XCTUnwrap(URL(string: AgendaShared.destination.absoluteString + suffix))
            XCTAssertFalse(AgendaShared.opensToday(url))
        }
    }

    func testConflictingTombstoneCannotCertifyAnEmptyCalendar() throws {
        let deleted = event()
        deleted.deletedAt = now
        XCTAssertThrowsError(try grant([event(), deleted]))
    }

    func testOnlyConfirmedEmptyMaySayEmpty() throws {
        XCTAssertTrue(try snapshot(grant([]), []).items.isEmpty)
        XCTAssertThrowsError(try snapshot(grant([event()]), []))
        let stopped = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: now,
                                     busyOnly: false, digest: nil)
        XCTAssertThrowsError(try snapshot(stopped, []))
    }

    func testUnavailableIsDistinctFromWithdrawalAndExpiry() throws {
        var marker = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: now,
                                    busyOnly: false, digest: nil)
        func reason(_ at: Date) -> WidgetAgendaPolicy.Unavailable? {
            marker.unavailable(owner: "_other", recipient: "_me", share: "share", at: at)
        }
        XCTAssertEqual(reason(now), .waiting)
        marker.withdrawn = true
        XCTAssertEqual(reason(now), .restricted)
        XCTAssertEqual(reason(marker.expires), .expired)
        XCTAssertEqual(marker.unavailable(owner: "_other", recipient: "_me", share: "new", at: now), .waiting)
    }

    func testChangedTimeAndCancellationNeedNewEvidence() throws {
        let row = event()
        let original = try grant([row])
        XCTAssertEqual(try snapshot(original, [row]).items.first?.title, "Planning")
        row.startDate = now.addingTimeInterval(120)
        XCTAssertThrowsError(try snapshot(original, [row]))
        let moved = try grant([row])
        XCTAssertEqual(try snapshot(moved, [row]).items.first?.start, row.startDate)
        row.deletedAt = now
        XCTAssertThrowsError(try snapshot(moved, [row]))
        XCTAssertTrue(try snapshot(grant([]), [row]).items.isEmpty)
    }

    func testWrongViewerRepairedShareAndExpiry() throws {
        let marker = try grant([])
        XCTAssertThrowsError(try snapshot(marker, [], viewer: "_ex"))
        XCTAssertThrowsError(try snapshot(marker, [], share: "new"))
        XCTAssertThrowsError(try snapshot(marker, [], at: now.addingTimeInterval(-1)))
        XCTAssertThrowsError(try snapshot(marker, [], at: marker.expires))
    }

    func testBusyMarkerNeverCarriesTitle() throws {
        let row = event()
        XCTAssertThrowsError(try grant([row], busy: true))
        row.visibilityRawValue = EventVisibility.busyOnly.rawValue
        let marker = try grant([row], busy: true)
        XCTAssertNil(try snapshot(marker, [row]).items.first?.title)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(marker), as: UTF8.self).contains("Planning"))
    }

    func testCloudRecordsToCardAndWithdrawal() throws {
        let me = CKRecordZone.ID(zoneName: "CoupleSpace")
        let other = CKRecordZone.ID(zoneName: "CoupleSpace", ownerName: "_other")
        let row = event()
        let marker = try grant([row])
        let record = EventMirrorRecordMapper.record(from: row, zoneID: other)
        let scope = WidgetAgendaHost.Scope(viewer: "_me", partner: "_other", epoch: UUID(),
            outgoingParticipants: ["_other"], incomingOwners: ["_other"], hasConflict: false,
            calendars: ["work"], occurrenceWindows: [marker.range], busyOnly: false)
        let batch = try WidgetZoneBatch(scope: scope,
            personal: .init(zoneID: me, records: [], quality: .init(accountID: "_me", source: .personal,
                failedRecordCount: 0, reachedEnd: true)),
            shared: .init(zoneID: other, records: [record], quality: .init(accountID: "_me",
                source: .shared(owner: "_other"), failedRecordCount: 0, reachedEnd: true)))
        let mirrors = try batch.checkedMirrors(batch.shared, owner: "_other")
        let source = try marker.snapshot(owner: "_other", recipient: "_me", share: "share", at: now,
            name: "Lake", personal: batch.checkedMirrors(batch.personal, owner: "_me"), shared: mirrors,
            invitations: batch.checkedInvitations(local: []))
        let timeline = WidgetAgendaTimeline.plan(for: .authorized(source), at: now, viewerZone: .current,
                                                 activePartnerZone: nil, partnerCity: nil)
        let first = try XCTUnwrap(timeline.entries.first)
        XCTAssertTrue(first.spokenSummary(at: now, language: .english, includePrevious: false).contains("Planning"))
        record[EventMirrorRecordMapper.Key.deletedAt] = now as CKRecordValue
        XCTAssertThrowsError(try snapshot(marker, batch.checkedMirrors(batch.shared, owner: "_other")))
        record[EventMirrorRecordMapper.Key.isAllDay] = nil
        XCTAssertThrowsError(try batch.checkedMirrors(batch.shared, owner: "_other"))
    }

    func testTicksPreserveBoundariesAndConcealLateRefresh() throws {
        let input = try snapshot(grant([event()]), [event()])
        let timeline = WidgetAgendaTimeline.plan(for: .authorized(input), at: now, viewerZone: .current,
                                                 activePartnerZone: nil, partnerCity: nil)
        let plan = WidgetAgendaStore.Plan(publication: UUID(), language: .english, timeline: timeline)
        let schedule = AgendaShared.schedule(plan)
        let dates = schedule.frames.map(\.date)
        XCTAssertEqual(dates, Set(dates).sorted())
        XCTAssertTrue(dates.contains(now.addingTimeInterval(600)))
        XCTAssertEqual(dates.last, now.addingTimeInterval(3600))
        XCTAssertNil(schedule.frames.last?.publication)
        XCTAssertLessThan(try XCTUnwrap(schedule.reload), try XCTUnwrap(dates.last))
    }

    @MainActor
    func testHostToExtensionWithdrawalAndStaleSync() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = WidgetAgendaStore(directory: dir)
        let host = try LiveAgenda(store: store) {}
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.currentMemberID = "_me"
        settings.partnerShareOwnerID = "_other"
        settings.outgoingShareParticipantIDs = ["_other"]
        settings.iCloudSharingEnabled = true
        settings.selectedCalendarIDs = ["work"]
        let context = LiveAgenda.Context(settings)
        let old = try XCTUnwrap(host.begin(context))
        let id = try XCTUnwrap(host.begin(context))
        let value = try snapshot(grant([event()]), [event()])
        XCTAssertThrowsError(try host.publish(value, busyOnly: false, context: context, id: old, now: now))
        try host.publish(value, busyOnly: false, context: context, id: id, now: now)
        let plan = store.read(at: now, viewer: .current, fallback: .english)
        let frame = try XCTUnwrap(plan.frames.first)
        XCTAssertEqual(frame.resolve(in: store, renderedAt: now, viewer: .current, fallback: .english).entry.header?.name, "Lake")
        let offline = try XCTUnwrap(host.begin(context))
        host.disconnected(offline, context: context, error: URLError(.notConnectedToInternet))
        host.abort(offline)
        XCTAssertEqual(store.read(at: now, viewer: .current, fallback: .english).publication, plan.publication)
        XCTAssertNil(store.read(at: value.validUntil, viewer: .current, fallback: .english).publication)
        let next = try XCTUnwrap(host.begin(context))
        settings.partnerShareOwnerID = nil
        host.observe(.init(settings))
        XCTAssertThrowsError(try host.publish(value, busyOnly: false, context: context, id: next, now: now))
        XCTAssertNil(frame.resolve(in: store, renderedAt: now, viewer: .current, fallback: .english).entry.header)
        XCTAssertNil(store.read(at: now, viewer: .current, fallback: .english).publication)
    }
}
