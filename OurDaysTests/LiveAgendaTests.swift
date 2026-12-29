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
        let scope = WidgetZoneBatch.Scope(viewer: "_me", partner: "_other",
            outgoingParticipants: ["_other"], incomingOwners: ["_other"], hasConflict: false,
            calendars: ["work"], occurrenceWindows: [marker.range])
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

    private func row(_ name: String, _ start: Date, _ end: Date) -> EventMirror {
        let value = event()
        value.mirrorKey = name
        value.title = name
        value.startDate = start
        value.occurrenceStartDate = start
        value.endDate = end
        return value
    }

    private func date(_ time: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-\(time):00Z"))
    }

    private func marker(_ rows: [EventMirror], at issued: Date, busy: Bool = false) throws -> AgendaCoverage {
        .init(owner: "_other", recipient: "_me", share: "share", issued: issued, busyOnly: busy,
              digest: try AgendaCoverage.fingerprint(rows, owner: "_other", since: issued, busyOnly: busy),
              previousDigest: try AgendaCoverage.fingerprint(rows, owner: "_other", since: issued,
                                                           busyOnly: busy, previous: true))
    }

    private func agenda(_ plan: WidgetAgendaStore.Plan) throws -> WidgetAgendaPolicy.Agenda {
        let item = try XCTUnwrap(plan.timeline.entries.first)
        guard case .ready(let value) = item.state else { throw AgendaCoverage.Failure.incomplete }
        return value
    }

    @MainActor
    private func withHost(_ body: @MainActor (LiveAgenda, WidgetAgendaStore, SettingsStore) throws -> Void) throws {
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
        try body(host, store, settings)
    }

    @MainActor
    func testFirstGrantAndLateReceiptIncludeOnlyTodaysLatestVisibleEnd() throws {
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let received = try date("13T10:05")
        let night = try row("Overnight", date("12T23:00"), date("13T10:00"))
        let early = try row("Earlier", date("13T08:00"), date("13T09:00"))
        let rows = [night, early]
        for issued in [try date("13T09:55"), received] {
            try withHost { host, store, settings in
                let proof = try marker(rows, at: issued)
                let value = try snapshot(proof, rows, at: received)
                let context = LiveAgenda.Context(settings)
                try host.publish(value, marker: proof, share: "share", context: context, id: XCTUnwrap(host.begin(context)),
                                 now: received, viewer: london)
                let plan = store.read(at: received, viewer: london, fallback: .english)
                XCTAssertEqual(try agenda(plan).previous?.title, "Overnight")
                let entry = try XCTUnwrap(plan.timeline.entries.first)
                for medium in [true, false] {
                    let spoken = entry.spokenSummary(at: received, language: .english, includePrevious: medium)
                    XCTAssertEqual(spoken.contains("Overnight"), medium)
                    XCTAssertFalse(spoken.contains("Earlier"))
                }
                let file = store.directory.appendingPathComponent("agenda.json")
                XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Earlier"))
            }
        }
        let original = try marker(rows, at: received)
        night.deletedAt = received
        XCTAssertThrowsError(try snapshot(original, rows, at: received))
        XCTAssertEqual(try snapshot(marker(rows, at: received), rows, at: received).items.map(\.title), ["Earlier"])
        early.visibility = .hidden
        XCTAssertThrowsError(try marker(rows, at: received))
    }

    func testLegacyGrantDoesNotAuthorizePreIssueHistory() throws {
        let ended = row("Past", now.addingTimeInterval(-600), now.addingTimeInterval(-300))
        let digest = try AgendaCoverage.fingerprint([ended], owner: "_other", since: now,
                                                   busyOnly: false, previous: false)
        var old = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: now,
                                 busyOnly: false, digest: digest)
        let decoded = try JSONDecoder().decode(AgendaCoverage.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(decoded.range.lowerBound, now)
        XCTAssertTrue(try snapshot(decoded, [ended]).items.isEmpty)
        old.previousDigest = digest
        XCTAssertThrowsError(try snapshot(old, [ended]))
        struct Legacy: Decodable { let issued: Date; let digest: Data? }
        let fresh = try marker([ended, event()], at: now)
        let legacy = try JSONDecoder().decode(Legacy.self, from: JSONEncoder().encode(fresh))
        XCTAssertEqual(legacy.issued, now)
        XCTAssertEqual(legacy.digest, try grant([event()]).digest)
        XCTAssertEqual(try snapshot(fresh, [ended, event()]).items.count, 2)
    }

    @MainActor
    func testJointChangeClosesPublicationBeforeImportAndRedisplay() throws {
        for cancel in [true, false] {
            try withHost { host, store, settings in
                let invite = EventInvitation(creatorMemberID: "_other", inviteeMemberID: "_me", title: "Call",
                    startDate: now, endDate: now.addingTimeInterval(300), location: nil, notes: nil,
                    statusRawValue: InvitationStatus.accepted.rawValue, createdLocalEventID: "local")
                let proof = try marker([], at: now)
                let value = try proof.snapshot(owner: "_other", recipient: "_me", share: "share", at: now,
                    name: "Lake", personal: [], shared: [], invitations: [invite])
                let context = LiveAgenda.Context(settings)
                let stale = try XCTUnwrap(host.begin(context))
                try host.publish(value, marker: proof, share: "share", context: context, id: stale, now: now, invitations: [invite])
                let old = store.read(at: now, viewer: .current, fallback: .english)
                XCTAssertEqual(try agenda(old).current?.title, "Call")
                let request = try XCTUnwrap(host.begin(context))
                host.receivedInvitations([], id: stale)
                host.receivedInvitations([invite], id: request)
                XCTAssertEqual(store.read(at: now, viewer: .current, fallback: .english).publication, old.publication)
                if cancel { invite.statusRawValue = InvitationStatus.canceled.rawValue }
                else { invite.startDate = now.addingTimeInterval(60) }
                host.receivedInvitations([invite], id: request)
                XCTAssertNil(store.read(at: now, viewer: .current, fallback: .english).publication)
                settings.calendarDisplay.selectPartnerZone(try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")))
                host.observe(.init(settings), at: now)
                XCTAssertNil(old.frames.first?.resolve(in: store, renderedAt: now, viewer: .current,
                                                       fallback: .english).entry.header)
                XCTAssertNil(store.read(at: now, viewer: .current, fallback: .english).publication)
            }
        }
    }

    @MainActor
    func testOfflineDisplayChangeRecomputesLocalDayAndWeekWithoutRenewal() throws {
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let haikou = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let instant = try date("13T17:30")
        let current = try row("Now", date("13T17:00"), date("13T18:00"))
        let past = try row("Past", date("13T15:00"), date("13T15:50"))
        let later = try row("Next", date("20T00:00"), date("20T01:00"))
        let edge = try row("Edge", date("20T16:00"), date("20T17:00"))
        for rows in [[current, later], [past, edge]] {
            try withHost { host, store, settings in
                let proof = try marker(rows, at: instant)
                let value = try snapshot(proof, rows, at: instant)
                let context = LiveAgenda.Context(settings)
                try host.publish(value, marker: proof, share: "share", context: context, id: XCTUnwrap(host.begin(context)),
                                 now: instant, viewer: london)
                let offline = try XCTUnwrap(host.begin(context))
                host.observe(context, at: instant, viewer: haikou, systemZoneChanged: true)
                XCTAssertNil(try agenda(store.read(at: instant, viewer: haikou, fallback: .english)).previous)
                host.observe(context, at: instant, viewer: london, systemZoneChanged: true)
                if rows.first === past {
                    XCTAssertEqual(try agenda(store.read(at: instant, viewer: london, fallback: .english)).previous?.title,
                                   "Past")
                }
                settings.calendarDisplay.selectPartnerZone(haikou)
                for enabled in [true, false, true] {
                    settings.calendarDisplay.isEnabled = enabled
                    host.observe(.init(settings), at: instant, viewer: london)
                    let plan = store.read(at: instant, viewer: london, fallback: .english)
                    let card = try agenda(plan)
                    XCTAssertEqual(card.displayZone, enabled ? haikou : london)
                    XCTAssertEqual(card.today, try date(enabled ? "13T16:00" : "13T00:00"))
                    XCTAssertEqual(plan.timeline.entries.last?.date, proof.expires)
                    if rows.first === current {
                        XCTAssertEqual(card.current?.title, "Now")
                        XCTAssertEqual(card.remainingMinutes(at: instant), 30)
                        let item = WidgetAgendaPolicy.Item(title: "Next", start: later.startDate, end: later.endDate)
                        XCTAssertEqual(card.upcoming, enabled ? .event(item) : .noneInSevenDays)
                    } else {
                        XCTAssertEqual(card.upcoming, .noneInSevenDays)
                        XCTAssertEqual(card.previous?.title, enabled ? nil : "Past")
                        let file = store.directory.appendingPathComponent("agenda.json")
                        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8).contains("Past"), !enabled)
                    }
                }
                host.disconnected(offline, context: .init(settings), error: URLError(.notConnectedToInternet))
                host.abort(offline)
                XCTAssertNotNil(store.read(at: instant, viewer: london, fallback: .english).publication)
                settings.calendarDisplay.isEnabled = false
                host.observe(.init(settings), at: proof.expires, viewer: london)
                XCTAssertNil(store.read(at: proof.expires, viewer: london, fallback: .english).publication)
                XCTAssertNil(store.read(at: instant, viewer: london, fallback: .english).publication)
            }
        }
    }

    @MainActor
    func testLanguageChangeRelocalizesOfflineAndPendingDataWithoutRenewal() throws {
        try withHost { host, store, settings in
            settings.appLanguage = .english
            settings.partnerNoteName = "Lake"
            settings.partnerSyncedDisplayName = nil
            let context = LiveAgenda.Context(settings)
            let proof = try grant([event()])
            let value = try snapshot(proof, [event()])
            let first = try XCTUnwrap(host.begin(context))
            try host.publish(value, marker: proof, share: "share", context: context, id: first, now: now)
            let old = store.read(at: now, viewer: .current, fallback: .english)
            XCTAssertEqual(old.timeline.entries.first?.header?.name, "Partner (Lake)")
            let pending = try XCTUnwrap(host.begin(context))
            let later = now.addingTimeInterval(60)
            settings.appLanguage = .chinese
            host.observe(.init(settings), at: later)
            let changed = store.read(at: later, viewer: .current, fallback: .english)
            XCTAssertNotEqual(changed.publication, old.publication)
            XCTAssertNil(old.frames.first?.resolve(in: store, renderedAt: later, viewer: .current,
                                                   fallback: .english).entry.header)
            XCTAssertEqual(changed.language, .chinese)
            XCTAssertEqual(changed.timeline.entries.first?.header?.name, "对方（Lake）")
            XCTAssertEqual(changed.timeline.entries.last?.date, proof.expires)
            try host.publish(value, marker: proof, share: "share", context: context, id: pending, now: later)
            let refreshed = store.read(at: later, viewer: .current, fallback: .english)
            XCTAssertEqual(refreshed.language, .chinese)
            let entry = try XCTUnwrap(refreshed.timeline.entries.first)
            XCTAssertTrue(entry.spokenSummary(at: later, language: refreshed.language,
                                               includePrevious: true).contains("对方（Lake）"))
            XCTAssertEqual(refreshed.timeline.entries.last?.date, proof.expires)
            settings.appLanguage = .english
            host.observe(.init(settings), at: later)
            let restored = store.read(at: later, viewer: .current, fallback: .chinese)
            XCTAssertEqual(restored.timeline.entries.first?.header?.name, "Partner (Lake)")
            settings.partnerNoteName = "New"
            host.observe(.init(settings), at: later)
            XCTAssertNil(store.read(at: later, viewer: .current, fallback: .english).publication)
        }
    }

    @MainActor
    func testMemberIDsCannotHideInsideLocalizedNames() throws {
        try withHost { host, store, settings in
            let proof = try grant([event()])
            let value = try snapshot(proof, [event()])
            for language in [AppLanguage.english, .chinese] {
                settings.appLanguage = language
                for member in ["  _me\n", "\t_other "] {
                    for inNote in [false, true] {
                        settings.partnerSyncedDisplayName = inNote ? "River" : member
                        settings.partnerNoteName = inNote ? member : "Lake"
                        let context = LiveAgenda.Context(settings)
                        XCTAssertNil(context.displayName)
                        let id = try XCTUnwrap(host.begin(context))
                        XCTAssertThrowsError(try host.publish(value, marker: proof, share: "share",
                                                              context: context, id: id, now: now))
                        let hidden = store.read(at: now, viewer: .current, fallback: language)
                        XCTAssertNil(hidden.publication)
                        XCTAssertFalse(FileManager.default.fileExists(atPath:
                            store.directory.appendingPathComponent("agenda.json").path))
                        let entry = try XCTUnwrap(hidden.timeline.entries.first)
                        for medium in [true, false] {
                            let label = entry.spokenSummary(at: now, language: language, includePrevious: medium)
                            XCTAssertFalse(label.contains("_me") || label.contains("_other"))
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testIncomingDowngradeClosesOldFramesBeforeNextAwait() throws {
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let instant = try date("13T10:10")
        let gap = try date("13T11:05")
        let rows = [
            try row("Probe1", date("13T09:00"), date("13T10:45")),
            try row("Probe2", date("13T10:00"), date("13T11:00")),
            try row("Probe3", date("13T11:30"), date("13T12:00"))
        ]
        let full = try marker(rows, at: instant.addingTimeInterval(-60))
        let original = try snapshot(full, rows, at: instant)
        for row in rows { row.visibility = .busyOnly }
        let busy = try marker(rows, at: instant, busy: true)
        let redacted = try snapshot(busy, rows, at: instant)
        for mirrorsFirst in [true, false] {
            try withHost { host, store, settings in
                let context = LiveAgenda.Context(settings)
                let first = try XCTUnwrap(host.begin(context))
                try host.publish(original, marker: full, share: "share", context: context, id: first, now: instant, viewer: london)
                let old = store.read(at: instant, viewer: london, fallback: .english)
                XCTAssertEqual(try agenda(old).additionalCount, 1)
                let frame = try XCTUnwrap(old.frames.first)
                let file = store.directory.appendingPathComponent("agenda.json")
                let late = try XCTUnwrap(host.begin(context))
                let active = try XCTUnwrap(host.begin(context))
                host.receivedMirrors([], id: late)
                host.receivedCoverage(nil, id: late)
                XCTAssertEqual(store.read(at: instant, viewer: london, fallback: .english).publication, old.publication)
                if mirrorsFirst {
                    host.receivedMirrors(rows, id: active)
                } else {
                    host.receivedCoverage(busy, id: active, at: instant)
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                let hidden = frame.resolve(in: store, renderedAt: instant, viewer: london, fallback: .english).entry
                XCTAssertNil(hidden.header)
                XCTAssertNil(hidden.timer)
                for medium in [true, false] {
                    XCTAssertFalse(hidden.spokenSummary(at: instant, language: .english,
                                                        includePrevious: medium).contains("Probe"))
                }
                settings.calendarDisplay.selectPartnerZone(try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")))
                host.observe(.init(settings), at: instant, viewer: london)
                XCTAssertNil(store.read(at: instant, viewer: london, fallback: .english).publication)
                try host.publish(redacted, marker: busy, share: "share", context: context, id: active, now: instant, viewer: london)
                XCTAssertThrowsError(try host.publish(original, marker: full, share: "share", context: context, id: late, now: instant))
                XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Probe"))
                let current = try agenda(store.read(at: instant, viewer: london, fallback: .english))
                XCTAssertTrue(current.usesPartnerTime)
                XCTAssertEqual(current.additionalCount, 1)
                XCTAssertNil(try XCTUnwrap(current.current).title)
                let plan = store.read(at: gap, viewer: london, fallback: .english)
                let card = try agenda(plan)
                XCTAssertNil(try XCTUnwrap(card.previous).title)
                guard case .event(let next) = card.upcoming else { return XCTFail("Missing next busy event") }
                XCTAssertNil(next.title)
                let entry = try XCTUnwrap(plan.timeline.entries.first)
                XCTAssertFalse(entry.spokenSummary(at: gap, language: .english, includePrevious: true).contains("Probe"))
                var withdrawal = busy
                withdrawal.withdrawn = true
                let request = try XCTUnwrap(host.begin(.init(settings)))
                host.receivedCoverage(withdrawal, id: request, at: gap)
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                settings.calendarDisplay.isEnabled = false
                host.observe(.init(settings), at: gap, viewer: london)
                XCTAssertNil(store.read(at: gap, viewer: london, fallback: .english).publication)
                XCTAssertNil(plan.frames.first?.resolve(in: store, renderedAt: gap, viewer: london,
                                                        fallback: .english).entry.header)
                settings.partnerShareOwnerID = "_new"
                settings.outgoingShareParticipantIDs = ["_new"]
                host.observe(.init(settings), at: gap, viewer: london)
                XCTAssertThrowsError(try host.publish(redacted, marker: busy, share: "share", context: context, id: request, now: gap))
                XCTAssertNil(store.read(at: gap, viewer: london, fallback: .english).publication)
            }
        }
    }

    @MainActor
    func testFreshRequestCannotReplayPreDowngradeGrantOrWithdrawal() throws {
        let start = try date("13T10:00")
        let change = try date("13T10:05")
        let replay = try date("13T10:06")
        let restore = try date("13T10:07")
        let end = try date("13T11:00")
        let rows = [row("Probe", start, end)]
        let hidden = [row("Probe", start, end)]
        hidden[0].visibility = .busyOnly
        let full = try marker(rows, at: start)
        let busy = try marker(hidden, at: change, busy: true)
        let stopped = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: change,
                                     busyOnly: false, digest: nil, withdrawn: true)
        for updated in [busy, stopped] {
            try withHost { host, store, settings in
                let context = LiveAgenda.Context(settings)
                let first = try XCTUnwrap(host.begin(context))
                try host.publish(snapshot(full, rows, at: start), marker: full, share: "share",
                                 context: context, id: first, now: start)
                let frame = try XCTUnwrap(store.read(at: start, viewer: .current, fallback: .english).frames.first)
                let next = try XCTUnwrap(host.begin(context))
                host.receivedCoverage(updated, id: next, at: change)
                if updated.withdrawn {
                    XCTAssertFalse(host.confirmCoverage(updated, share: "share", id: next, at: change))
                } else {
                    try host.publish(snapshot(updated, hidden, at: change), marker: updated, share: "share",
                                     context: context, id: next, now: change)
                    XCTAssertNil(try agenda(store.read(at: change, viewer: .current, fallback: .english)).current?.title)
                }
                let fresh = try XCTUnwrap(host.begin(context))
                host.receivedCoverage(full, id: fresh, at: replay)
                host.receivedMirrors(rows, id: fresh)
                host.receivedCoverage(full, id: fresh, at: replay)
                let old = try snapshot(full, rows, at: replay)
                XCTAssertThrowsError(try host.publish(old, marker: full, share: "share",
                                                      context: context, id: fresh, now: replay))
                XCTAssertNil(store.read(at: replay, viewer: .current, fallback: .english).publication)
                XCTAssertNil(frame.resolve(in: store, renderedAt: replay, viewer: .current, fallback: .english).entry.header)
                let restored = try marker(rows, at: restore)
                let newest = try XCTUnwrap(host.begin(context))
                try host.publish(snapshot(restored, rows, at: restore), marker: restored, share: "share",
                                 context: context, id: newest, now: restore)
                XCTAssertEqual(try agenda(store.read(at: restore, viewer: .current, fallback: .english)).current?.title,
                               "Probe")
            }
        }
    }

    @MainActor
    func testDowngradePrecedesWriteFenceCheckButSupersededRequestsAreIgnored() throws {
        try withHost { host, store, settings in
            let full = try grant([event()])
            let value = try snapshot(full, [event()])
            let context = LiveAgenda.Context(settings)
            let first = try XCTUnwrap(host.begin(context))
            try host.publish(value, marker: full, share: "share", context: context, id: first, now: now)
            let stale = try XCTUnwrap(host.begin(context))
            let active = try XCTUnwrap(host.begin(context))
            let later = now.addingTimeInterval(60)
            let stopped = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: later,
                                         busyOnly: false, digest: nil, withdrawn: true)
            XCTAssertFalse(host.receivedCoverage(stopped, id: stale, at: later, stillCurrent: { true }))
            XCTAssertNotNil(store.read(at: later, viewer: .current, fallback: .english).publication)
            XCTAssertTrue(host.confirmCoverage(full, share: "share", id: active, at: later))

            let writes = WidgetWriteFence()
            let start = try XCTUnwrap(writes.idleGeneration)
            writes.begin()
            writes.end()
            var checked = false
            let proceed = host.receivedCoverage(stopped, id: active, at: later) {
                checked = true
                XCTAssertNil(store.read(at: later, viewer: .current, fallback: .english).publication)
                return writes.idleGeneration == start
            }
            XCTAssertTrue(checked)
            XCTAssertFalse(proceed)
            host.abort(active)
            let retry = try XCTUnwrap(host.begin(context))
            XCTAssertFalse(host.confirmCoverage(full, share: "share", id: retry, at: later))
        }
    }

    @MainActor
    func testInterruptedFirstDowngradeStillVetoesAnOlderGrant() throws {
        let full = try grant([event()])
        let change = now.addingTimeInterval(60)
        let later = change.addingTimeInterval(60)
        let hidden = event()
        hidden.visibility = .busyOnly
        let busy = try marker([hidden], at: change, busy: true)
        let stopped = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: change,
                                     busyOnly: false, digest: nil, withdrawn: true)
        for downgrade in [busy, stopped] {
            try withHost { host, store, settings in
                let context = LiveAgenda.Context(settings)
                let interrupted = try XCTUnwrap(host.begin(context))
                XCTAssertFalse(host.receivedCoverage(downgrade, id: interrupted, at: change,
                                                      stillCurrent: { false }))
                host.abort(interrupted)
                let retry = try XCTUnwrap(host.begin(context))
                XCTAssertThrowsError(try host.publish(snapshot(full, [event()], at: later), marker: full,
                                                      share: "share", context: context, id: retry, now: later))
                XCTAssertNil(store.read(at: later, viewer: .current, fallback: .english).publication)
                let restored = try marker([event()], at: later)
                let current = try XCTUnwrap(host.begin(context))
                try host.publish(snapshot(restored, [event()], at: later), marker: restored, share: "share",
                                 context: context, id: current, now: later)
                XCTAssertNotNil(store.read(at: later, viewer: .current, fallback: .english).publication)
            }
        }
    }

    @MainActor
    func testConflictingGrantsRequireLaterEvidenceWithinOneShare() throws {
        try withHost { host, store, settings in
            let context = LiveAgenda.Context(settings)
            let full = try grant([event()])
            let later = now.addingTimeInterval(120)
            let conflict = AgendaCoverage(owner: "_other", recipient: "_me", share: "share", issued: now,
                                          busyOnly: false, digest: nil, withdrawn: true)
            let first = try XCTUnwrap(host.begin(context))
            XCTAssertTrue(host.confirmCoverage(full, share: "share", id: first, at: now))
            XCTAssertTrue(host.confirmCoverage(full, share: "share", id: first, at: now))
            XCTAssertFalse(host.confirmCoverage(conflict, share: "share", id: first, at: now))
            let retry = try XCTUnwrap(host.begin(context))
            XCTAssertFalse(host.confirmCoverage(full, share: "share", id: retry, at: later))
            let wrong = AgendaCoverage(owner: "_other", recipient: "_me", share: "wrong", issued: later,
                                       busyOnly: false, digest: nil, withdrawn: true)
            let check = try XCTUnwrap(host.begin(context))
            XCTAssertFalse(host.confirmCoverage(wrong, share: "share", id: check, at: later))
            let other = AgendaCoverage(owner: "_other", recipient: "_me", share: "wrong", issued: now,
                                       busyOnly: false, digest: full.digest)
            let switched = try XCTUnwrap(host.begin(context))
            XCTAssertTrue(host.confirmCoverage(other, share: "wrong", id: switched, at: later))
            let valid = try marker([event()], at: now.addingTimeInterval(60))
            let resumed = try XCTUnwrap(host.begin(context))
            host.receivedCoverage(wrong, id: check, at: later)
            try host.publish(snapshot(valid, [event()], at: later), marker: valid, share: "share",
                             context: context, id: resumed, now: later)
            XCTAssertNotNil(store.read(at: later, viewer: .current, fallback: .english).publication)
        }
    }

    @MainActor
    func testBackgroundPairChangeClosesOnlyTheCurrentRequest() throws {
        for clear in [true, false] {
            try withHost { host, store, settings in
                let context = LiveAgenda.Context(settings)
                let full = try grant([event()])
                let first = try XCTUnwrap(host.begin(context))
                let value = try snapshot(full, [event()])
                try host.publish(value, marker: full, share: "share", context: context, id: first, now: now)
                let current = try XCTUnwrap(host.begin(context))
                if clear { settings.clearPairingState() }
                else { settings.partnerShareOwnerID = "_new" }
                host.revalidatePair(.init(settings), id: first)
                XCTAssertNotNil(store.read(at: now, viewer: .current, fallback: .english).publication)
                host.revalidatePair(.init(settings), id: current)
                XCTAssertNil(store.read(at: now, viewer: .current, fallback: .english).publication)
                XCTAssertThrowsError(try host.publish(value, marker: full, share: "share",
                                                      context: context, id: current, now: now))
            }
        }
    }

    @MainActor
    func testHostToExtensionWithdrawalAndStaleSync() throws {
        try withHost { host, store, settings in
            settings.partnerSyncedDisplayName = "Lake"
            let context = LiveAgenda.Context(settings)
            let old = try XCTUnwrap(host.begin(context))
            let id = try XCTUnwrap(host.begin(context))
            let marker = try grant([event()])
            let value = try snapshot(marker, [event()])
            XCTAssertThrowsError(try host.publish(value, marker: marker, share: "share", context: context, id: old, now: now))
            try host.publish(value, marker: marker, share: "share", context: context, id: id, now: now)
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
            XCTAssertThrowsError(try host.publish(value, marker: marker, share: "share", context: context, id: next, now: now))
            XCTAssertNil(frame.resolve(in: store, renderedAt: now, viewer: .current, fallback: .english).entry.header)
            XCTAssertNil(store.read(at: now, viewer: .current, fallback: .english).publication)
        }
    }
}
