import XCTest

final class WidgetAgendaPolicyTests: XCTestCase {
    private typealias Policy = WidgetAgendaPolicy
    private typealias Item = Policy.Item
    private let london = TimeZone(identifier: "Europe/London")!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    private func date(_ time: String, _ day: String = "01-13") -> Date {
        ISO8601DateFormatter().date(from: "2026-\(day)T\(time):00Z")!
    }

    private func item(_ name: String, _ start: String, _ end: String) -> Item {
        Item(title: name, start: date(start), end: date(end))
    }

    private func input(
        _ items: [Item], through limit: Date? = nil, validUntil: Date? = nil
    ) -> Policy.Input {
        .authorized(.init(
            partnerName: "River", coverage: date("00:00", "01-01")..<(limit ?? date("00:00", "12-31")),
            validUntil: validUntil ?? date("00:00", "12-31"), items: items
        ))
    }

    private func state(_ source: Policy.Input, _ now: Date, zone: TimeZone? = nil) -> Policy.State {
        Policy.state(for: source, at: now, viewerZone: london, activePartnerZone: zone)
    }

    private func agenda(_ source: Policy.Input, _ now: Date, zone: TimeZone? = nil) throws -> Policy.Agenda {
        let result = state(source, now, zone: zone)
        guard case .ready(let value) = result else { throw Failure.unexpected(result) }
        return value
    }

    private enum Failure: Error { case unexpected(Policy.State) }

    func testOverlapEndsExactlyAndRecomputesTheCountdown() throws {
        let course = item("Course", "16:35", "18:15")
        let meeting = item("Meeting", "17:00", "17:45")
        let next = item("Film", "19:20", "21:00")
        let source = input([course, meeting, next])
        let early = try agenda(source, course.start)
        XCTAssertEqual(early.current, course)
        XCTAssertEqual(early.nextChange, meeting.start)
        XCTAssertEqual(try agenda(source, meeting.start).additionalCount, 1)
        let before = try agenda(source, date("17:44"))
        XCTAssertEqual(before.current, meeting)
        XCTAssertEqual(before.additionalCount, 1)
        XCTAssertEqual(before.upcoming, .event(next))
        XCTAssertEqual(before.nextChange, meeting.end)
        XCTAssertEqual(before.remainingMinutes(at: meeting.end.addingTimeInterval(-1)), 1)
        XCTAssertNil(before.remainingMinutes(at: meeting.end))

        let after = try agenda(source, meeting.end)
        XCTAssertEqual(after.current, course)
        XCTAssertEqual(after.additionalCount, 0)
        XCTAssertEqual(after.remainingMinutes(at: meeting.end), 30)
        XCTAssertEqual(after.remainingMinutes(at: date("17:46")), 29)
        XCTAssertNil(after.previous)
        let gap = try agenda(source, course.end)
        XCTAssertNil(gap.current)
        XCTAssertEqual(gap.previous, course)
        XCTAssertEqual(gap.upcoming, .event(next))
        XCTAssertEqual(gap.nextChange, next.start)
        XCTAssertEqual(gap.remainingMinutes(at: course.end), 65)
    }

    func testTiesAreStableAndAdjacentItemsLeaveNoGap() throws {
        let first = item("A", "10:00", "11:00")
        let second = item("B", "10:00", "11:00")
        let third = item("C", "11:00", "12:00")
        for order in [[first, second, third], [third, second, first]] {
            let source = input(order)
            XCTAssertEqual(try agenda(source, date("09:00")).upcoming, .event(first))
            XCTAssertEqual(try agenda(source, first.start).current, first)
            XCTAssertEqual(try agenda(source, first.end).current, third)
        }
    }

    func testMidnightRetainsRealDatesAndSelectsOnlyTodaysPreviousItem() throws {
        let event = Item(title: "Night", start: date("23:30"), end: date("00:30", "01-14"))
        let source = input([event])
        XCTAssertEqual(try agenda(source, date("23:29")).upcoming, .event(event))
        XCTAssertEqual(try agenda(source, event.start).nextChange, date("00:00", "01-14"))
        let now = date("00:05", "01-14")
        let dayTwo = try agenda(source, now)
        XCTAssertEqual(dayTwo.current, event)
        XCTAssertEqual(dayTwo.remainingMinutes(at: now), 25)
        XCTAssertEqual(try agenda(source, event.end).previous, event)
        XCTAssertNil(try agenda(source, date("00:00", "01-15")).previous)
    }

    func testDisplayZoneChangesTheWindowAndPreviousButNotElapsedTime() throws {
        let current = item("Course", "17:00", "18:00")
        let later = Item(title: "Day 8", start: date("00:00", "01-20"), end: date("00:15", "01-20"))
        let source = input([current, later])
        let now = date("17:30")
        let local = try agenda(source, now)
        let remote = try agenda(source, now, zone: shanghai)
        XCTAssertEqual(remote.partnerName, "River")
        XCTAssertFalse(local.usesPartnerTime)
        XCTAssertTrue(remote.usesPartnerTime)
        XCTAssertEqual(remote.displayZone, shanghai)
        XCTAssertEqual(local.today, date("00:00"))
        XCTAssertEqual(remote.today, date("16:00"))
        XCTAssertEqual(local.upcoming, .noneInSevenDays)
        XCTAssertEqual(remote.upcoming, .event(later))
        for value in [remote, local] {
            XCTAssertEqual(value.current, current)
            XCTAssertEqual(value.remainingMinutes(at: now), 30)
        }
        let gap = input([item("Ended", "14:00", "15:00")])
        XCTAssertNotNil(try agenda(gap, now).previous)
        XCTAssertNil(try agenda(gap, now, zone: shanghai).previous)
        XCTAssertEqual(try agenda(source, date("00:00", "01-14")).upcoming, .event(later))
    }

    func testSevenNaturalDaysAcrossBritishClockChanges() throws {
        for (start, limit, hours) in [
            (date("00:00", "03-23"), date("23:00", "03-29"), 167),
            (date("23:00", "10-18"), date("00:00", "10-26"), 169)
        ] {
            XCTAssertEqual(limit.timeIntervalSince(start), Double(hours * 3600))
            let outside = Item(title: "Later", start: limit, end: limit.addingTimeInterval(600))
            let inside = Item(title: "Last", start: limit.addingTimeInterval(-60), end: outside.end)
            XCTAssertEqual(try agenda(input([outside]), start).upcoming, .noneInSevenDays)
            XCTAssertEqual(try agenda(input([inside, outside]), start).upcoming, .event(inside))
        }
        for day in ["03-29", "10-25"] {
            let event = Item(title: "Trip", start: date("00:30", day), end: date("01:30", day))
            let value = try agenda(input([event]), event.start)
            XCTAssertEqual(value.nextChange, date("01:00", day))
            XCTAssertEqual(value.remainingMinutes(at: event.start), 60)
        }
    }

    func testExpiryAndCoverageNeverClaimAnEmptyWeekWithoutEvidence() throws {
        let end = date("18:00")
        let now = date("17:30")
        let event = item("Late", "18:00", "19:00")
        for reason in [Policy.Unavailable.unpaired, .restricted, .waiting] {
            XCTAssertEqual(state(.unavailable(reason), now), .unavailable(reason))
        }
        let partial = input([event], through: end)
        let value = try agenda(partial, now)
        XCTAssertEqual(value.upcoming, .incomplete)
        XCTAssertEqual(value.nextChange, end)
        XCTAssertNil(value.countdownTarget)
        XCTAssertEqual(state(partial, end), .unavailable(.missingCoverage))
        let expiring = input([event], through: event.end, validUntil: date("17:40"))
        XCTAssertEqual(try agenda(expiring, now).upcoming, .event(event))
        XCTAssertEqual(try agenda(expiring, now).nextChange, date("17:40"))
        XCTAssertEqual(state(expiring, date("17:40")), .unavailable(.expired))
        XCTAssertEqual(try agenda(input([event]), end).current, event)
        XCTAssertEqual(try agenda(input([]), now).upcoming, .noneInSevenDays)
    }

    private func mirror(_ name: String, _ visibility: EventVisibility = .fullDetails,
                        owner: String = "other", calendar: String = "work") -> EventMirror {
        let start = date("20:00")
        let key = EventMirrorKeyPolicy.makeMirrorKey(
            calendarIdentifier: calendar, eventIdentifier: "local", occurrenceStartDate: start, fingerprint: ""
        )
        return EventMirror(
            ownerMemberID: owner, mirrorKey: key, sourceCalendarID: calendar, sourceCalendarTitle: "Private",
            occurrenceStartDate: start, startDate: start, endDate: date("20:30"), isAllDay: false,
            timeZoneIdentifier: "Asia/Shanghai", title: name, location: nil, notes: nil, urlString: nil,
            calendarColorHex: "#FFFFFF", visibilityRawValue: visibility.rawValue,
            deletedAt: nil, cloudKitRecordName: nil
        )
    }

    private func invitation(_ status: InvitationStatus = .accepted) -> EventInvitation {
        EventInvitation(
            creatorMemberID: "creator", inviteeMemberID: "recipient", title: "Call",
            startDate: date("20:00"), endDate: date("20:30"), location: nil, notes: nil,
            statusRawValue: status.rawValue, createdLocalEventID: "local"
        )
    }

    private func items(_ mirrors: [EventMirror], _ invitations: [EventInvitation] = []) throws -> [Item] {
        try XCTUnwrap(WidgetAgendaSourcePolicy.items(
            currentMemberID: "me", partnerMemberID: "other",
            visibleMirrors: mirrors, visibleInvitations: invitations
        ))
    }

    func testOnlyPermittedTimedPartnerContentContributes() throws {
        let deleted = mirror("Deleted")
        deleted.deletedAt = date("10:00")
        let allDay = mirror("Day")
        allDay.isAllDay = true
        let unknown = mirror("Unknown")
        unknown.visibilityRawValue = "unknown"
        let dayInvite = invitation()
        dayInvite.isAllDay = true
        let excluded = try items([
            mirror("Hidden", .hidden), mirror("Mine", owner: "me"), mirror("Old", owner: "old"),
            allDay, unknown, deleted
        ], [invitation(.declined), invitation(.canceled), invitation(.pending), dayInvite])
        XCTAssertTrue(excluded.isEmpty)
        for owner in [nil, " ", "me", MemberIDPolicy.unknownPartnerID, MemberIDPolicy.unsyncedMemberID] {
            XCTAssertNil(WidgetAgendaSourcePolicy.items(
                currentMemberID: "me", partnerMemberID: owner, visibleMirrors: [], visibleInvitations: [invitation()]
            ))
            XCTAssertNil(WidgetAgendaSourcePolicy.items(
                currentMemberID: owner ?? "", partnerMemberID: "me",
                visibleMirrors: [], visibleInvitations: [invitation()]
            ))
        }
        let record = mirror("Busy")
        for visibility in [EventVisibility.fullDetails, .titleAndLocation, .busyOnly, .hidden] {
            record.visibility = visibility
            let visible = try items([record])
            XCTAssertEqual(visible.count, visibility == .hidden ? 0 : 1)
            XCTAssertEqual(visible.first?.title, [.busyOnly, .hidden].contains(visibility) ? nil : "Busy")
        }
    }

    func testOnlyBusyNeverExposesItsTitleAsPreviousCurrentOrNext() throws {
        let busy = mirror("Private", .busyOnly)
        let other = mirror("Other", .hidden)
        let source = input(try items([busy, other]))
        let redacted = Item(title: nil, start: busy.startDate, end: busy.endDate)
        XCTAssertEqual(try agenda(source, date("19:00")).upcoming, .event(redacted))
        let during = try agenda(source, busy.startDate)
        XCTAssertEqual(during.current, redacted)
        XCTAssertEqual(during.additionalCount, 0)
        XCTAssertEqual(try agenda(source, busy.endDate).previous, redacted)
        busy.visibility = .hidden
        let updated = input(try items([busy, other]))
        XCTAssertNil(try agenda(updated, busy.startDate).current)
    }

    func testJointCopiesCountOnceAtEveryBoundary() throws {
        let accepted = invitation()
        accepted.archivedAt = date("19:00")
        let call = item("Call", "20:00", "20:30")
        let later = item("Meeting", "21:00", "21:30")
        let copies = [mirror("Call"), mirror("Call", calendar: "second")]
        let source = input(try items(copies, [accepted]) + [later])
        XCTAssertEqual(try agenda(source, date("19:50")).upcoming, .event(call))
        let now = date("20:05")
        let value = try agenda(source, now)
        XCTAssertEqual(value.current, call)
        XCTAssertEqual(value.additionalCount, 0)
        XCTAssertEqual(value.remainingMinutes(at: now), 25)
        XCTAssertEqual(value.upcoming, .event(later))
        XCTAssertEqual(try agenda(source, call.end).previous, call)
        let other = mirror("Independent")
        XCTAssertEqual(try agenda(input(items(copies + [other], [accepted])), now).additionalCount, 1)
        other.title = "Call"
        other.endDate = date("20:45")
        XCTAssertEqual(try agenda(input(items(copies + [other], [accepted])), now).additionalCount, 1)
    }

    func testBusyCopyUsesTheDayViewsUniquenessCheckBeforeCounting() throws {
        let busy = mirror("Redacted", .busyOnly)
        let accepted = invitation()
        XCTAssertEqual(try items([busy], [accepted]).count, 1)
        let ambiguous = try items([busy, mirror("Call", owner: "me", calendar: "other")], [accepted])
        XCTAssertEqual(ambiguous.count, 2)
        XCTAssertNil(ambiguous.last?.title)
        accepted.createdLocalEventID = nil
        XCTAssertEqual(try items([busy], [accepted]).count, 2)
    }

    private typealias Host = WidgetAgendaHost
    private typealias Scope = Host.Scope
    private typealias Receipt = WidgetUploadReceipt

    private func receipt(_ pair: Scope, mirrors: [EventMirror] = [],
                         invites: [EventInvitation] = []) -> Receipt {
        let version = Receipt.Version(scope: pair, revision: 7, upload: UUID())
        return Receipt(version: version,
                       completed: Dictionary(uniqueKeysWithValues: Receipt.Step.allCases.map { ($0, version) }),
                       verifiedAt: date("20:00"), validUntil: date("21:00"),
                       mirrorCoverage: date("19:00")..<date("22:00"),
                       invitationCoverage: date("19:00")..<date("22:00"),
                       expected: .init(mirrors: mirrors, invitations: invites))
    }

    func testWriterInvalidatesBeforeRetryAndIgnoresLateAcknowledgements() throws {
        var writer = Receipt.Writer()
        let feed = WidgetAgendaFeed()
        feed.reset(to: .titles)
        let first = try XCTUnwrap(feed.begin())
        let second = try XCTUnwrap(feed.begin())
        let pair = scope()
        let old = try XCTUnwrap(writer.begin(pair))
        for step in Receipt.Step.allCases { writer.acknowledge(step, for: old) }
        XCTAssertEqual(writer.confirm(first)?.version, old)
        let retry = try XCTUnwrap(writer.begin(pair))
        XCTAssertNil(writer.confirm(first))
        XCTAssertGreaterThan(retry.revision, old.revision)
        for step in Receipt.Step.allCases {
            writer.acknowledge(step, for: step == .deletions ? old : retry)
        }
        XCTAssertNil(writer.confirm(second))
        writer.acknowledge(.deletions, for: retry)
        XCTAssertEqual(writer.confirm(second)?.version, retry)
        XCTAssertNotEqual(writer.confirm(second)?.ticket, first)
        writer.invalidate()
        for step in Receipt.Step.allCases { writer.acknowledge(step, for: retry) }
        XCTAssertNil(writer.confirm(second))
        var restarted = Receipt.Writer()
        XCTAssertNil(restarted.confirm(second))
        let fresh = try XCTUnwrap(restarted.begin(pair))
        XCTAssertEqual(fresh.revision, old.revision)
        XCTAssertNotEqual(fresh, old)
    }

    func testEmptyRequiresEveryUploadStepIncludingDeletesAndInvitationRetries() {
        let pair = scope()
        let complete = receipt(pair)
        let version = complete.version
        func allowed(_ value: Receipt) -> Bool {
            value.matches(scope: pair, before: version, after: version, at: date("20:05"),
                          mirrors: [], invitations: [])
        }
        XCTAssertTrue(allowed(complete))
        for step in Receipt.Step.allCases {
            var partial = complete
            partial.completed[step] = nil
            XCTAssertFalse(allowed(partial))
            partial.completed[step] = receipt(pair).version
            XCTAssertFalse(allowed(partial))
        }
        var expired = complete
        expired.validUntil = date("20:05")
        XCTAssertFalse(allowed(expired))
        var future = complete
        future.verifiedAt = date("20:06")
        XCTAssertFalse(allowed(future))
        var gap = complete
        gap.invitationCoverage = date("18:00")..<date("20:05")
        XCTAssertFalse(allowed(gap))
    }

    func testUploadCannotCrossAnUnfinishedWriteOrPairingChange() {
        let pair = scope()
        let value = receipt(pair)
        let next = Receipt.Version(scope: pair, revision: 8, upload: UUID())
        for (before, after) in [(value.version, next), (next, value.version), (next, next)] {
            XCTAssertFalse(value.matches(scope: pair, before: before, after: after, at: date("20:05"),
                                         mirrors: [], invitations: []))
        }
        for changed in [scope(), scope(partner: "_new"), scope(busy: true)] {
            XCTAssertFalse(value.matches(scope: changed, before: value.version, after: value.version,
                                         at: date("20:05"), mirrors: [], invitations: []))
        }
    }

    func testUploadBindsOvernightRowsDeletionsAndInvitationDecisions() {
        let pair = scope()
        let event = mirror("Original", owner: "_other")
        event.startDate = date("23:30", "01-12")
        event.occurrenceStartDate = event.startDate
        let invite = invitation()
        let value = receipt(pair, mirrors: [event], invites: [invite])
        func allowed(_ rows: [EventMirror], _ decisions: [EventInvitation]) -> Bool {
            value.matches(scope: pair, before: value.version, after: value.version,
                          at: date("20:05"), mirrors: rows, invitations: decisions)
        }
        XCTAssertTrue(allowed([event], [invite]))
        XCTAssertFalse(allowed([], [invite]))
        XCTAssertFalse(allowed([event, event], [invite]))
        XCTAssertFalse(allowed([event], []))
        event.deletedAt = date("20:02")
        XCTAssertFalse(allowed([event], [invite]))
        event.deletedAt = nil
        event.title = "Replacement"
        XCTAssertFalse(allowed([event], [invite]))
        event.title = "Original"
        invite.statusRawValue = InvitationStatus.canceled.rawValue
        XCTAssertFalse(allowed([event], [invite]))
    }
    private var hostDisplay: WidgetAgendaStore.Display { .init(language: .english, zones: nil) }

    private func scope(
        partner: String = "_other", busy: Bool = false, conflict: Bool = false,
        outgoing: Set<String>? = nil, windows: [Range<Date>]? = nil
    ) -> Scope {
        Scope(viewer: "_me", partner: partner, epoch: UUID(),
              outgoingParticipants: outgoing ?? [partner], incomingOwners: [partner], hasConflict: conflict,
              calendars: ["work"], occurrenceWindows: windows ?? [date("00:00")..<date("00:00", "01-20")],
              busyOnly: busy)
    }

    private func replacement(
        _ scope: Scope, _ mirrors: [EventMirror], _ invitations: [EventInvitation] = [],
        revision: UInt64 = 1, invitationRange: Range<Date>? = nil,
        personal: ZoneReadQuality? = nil, shared: ZoneReadQuality? = nil
    ) -> Host.Read {
        let full = date("00:00")..<date("00:00", "01-20")
        return .complete(.init(
            scope: scope, revision: revision, verifiedAt: date("20:00"), validUntil: date("21:00"),
            partnerName: "Lake",
            personalRead: personal ?? .init(accountID: scope.viewer, source: .personal,
                                             failedRecordCount: 0, reachedEnd: true),
            sharedRead: shared ?? .init(accountID: scope.viewer, source: .shared(owner: scope.partner),
                                        failedRecordCount: 0, reachedEnd: true),
            mirrorCoverage: full, invitationCoverage: invitationRange ?? full,
            mirrors: mirrors, invitations: invitations
        ))
    }

    @MainActor
    private func withHost(_ body: (Host, WidgetAgendaStore) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = WidgetAgendaStore(directory: url)
        try body(Host(store: store, reload: {}), store)
    }

    @MainActor
    private func send(_ host: Host, _ scope: Scope, _ result: Host.Read) throws -> Bool {
        let ticket = try XCTUnwrap(host.begin())
        return try host.finish(ticket, with: result, current: .paired(scope), at: date("20:05"))
    }

    private func read(_ store: WidgetAgendaStore, _ time: String = "20:05") -> Policy.State {
        store.read(at: date(time), viewer: london, fallback: .english).timeline.entries[0].state
    }

    @MainActor
    func testStableSceneCheckPreservesPendingReadAndOriginalExpiry() async throws {
        try withHost { host, store in
            let pair = scope()
            let version = receipt(pair).version
            XCTAssertTrue(try host.observe(.paired(pair), upload: version, pairingChanges: 0, display: hostDisplay))
            let ticket = try XCTUnwrap(host.begin())
            XCTAssertTrue(try host.observe(.paired(pair), upload: version, pairingChanges: 0, display: hostDisplay))
            XCTAssertTrue(try host.finish(ticket, with: replacement(pair, [], revision: version.revision),
                                          current: .paired(pair), at: date("20:05")))
            let before = store.read(at: date("20:05"), viewer: london, fallback: .english)
            XCTAssertNotNil(before.publication)
            for _ in 0..<3 {
                XCTAssertTrue(try host.observe(.paired(pair), upload: version, pairingChanges: 0, display: hostDisplay))
            }
            XCTAssertEqual(store.read(at: date("20:59"), viewer: london, fallback: .english).publication, before.publication)
            XCTAssertEqual(read(store, "21:00"), .unavailable(.expired))
        }
    }

    @MainActor
    func testObservedChangeWithdrawsBeforeReadAndBlocksReplayAfterGap() async throws {
        try withHost { host, store in
            let pair = scope()
            let original = receipt(pair).version
            let next = Receipt.Version(scope: pair, revision: original.revision + 1, upload: UUID())
            XCTAssertTrue(try host.observe(.paired(pair), upload: original, pairingChanges: 0, display: hostDisplay))
            XCTAssertTrue(try send(host, pair, replacement(pair, [], revision: original.revision)))
            let old = try XCTUnwrap(host.begin())
            XCTAssertTrue(try host.observe(.paired(pair), upload: next, pairingChanges: 0, display: hostDisplay))
            XCTAssertEqual(read(store), .unavailable(.waiting))
            XCTAssertFalse(host.isPending(old))
            XCTAssertFalse(try send(host, pair, replacement(pair, [], revision: original.revision)))
            XCTAssertTrue(try send(host, pair, replacement(pair, [], revision: next.revision)))
            XCTAssertFalse(try host.observe(.paired(pair), upload: nil, pairingChanges: 0, display: hostDisplay))
            let conflict = Receipt.Version(scope: pair, revision: next.revision, upload: UUID())
            for invalid in [original, conflict] {
                XCTAssertFalse(try host.observe(.paired(pair), upload: invalid, pairingChanges: 0, display: hostDisplay))
                XCTAssertNil(host.begin())
                XCTAssertEqual(read(store), .unavailable(.waiting))
            }
        }
    }

    @MainActor
    func testRepairRequiresFreshEpochEvenForSameMembers() async throws {
        try withHost { host, store in
            let old = scope()
            let version = receipt(old).version
            XCTAssertTrue(try host.observe(.paired(old), upload: version, pairingChanges: 0, display: hostDisplay))
            XCTAssertTrue(try send(host, old, replacement(old, [], revision: version.revision)))
            XCTAssertFalse(try host.observe(.paired(old), upload: version, pairingChanges: 1, display: hostDisplay))
            XCTAssertNil(host.begin())
            let fresh = scope()
            let current = receipt(fresh).version
            XCTAssertTrue(try host.observe(.paired(fresh), upload: current, pairingChanges: 1, display: hostDisplay))
            XCTAssertTrue(try send(host, fresh, replacement(fresh, [], revision: current.revision)))
            XCTAssertFalse(try host.observe(.paired(old), upload: version, pairingChanges: 1, display: hostDisplay))
            XCTAssertEqual(read(store), .unavailable(.waiting))
            XCTAssertFalse(try host.observe(.unpaired, upload: nil, pairingChanges: 1, display: hostDisplay))
            XCTAssertFalse(try host.observe(.paired(fresh), upload: current, pairingChanges: 1, display: hostDisplay))
        }
    }

    @MainActor
    func testSameAuthorityRecoversAfterPublicationWriteFailure() async throws {
        try withHost { host, store in
            let pair = scope()
            let version = receipt(pair).version
            let file = store.directory.appendingPathComponent("agenda.json")
            XCTAssertTrue(try host.observe(.paired(pair), upload: version, pairingChanges: 0, display: hostDisplay))
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
            XCTAssertThrowsError(try send(host, pair, replacement(pair, [], revision: version.revision)))
            XCTAssertNil(host.begin())
            try FileManager.default.removeItem(at: file)
            XCTAssertTrue(try host.observe(.paired(pair), upload: version, pairingChanges: 0, display: hostDisplay))
            XCTAssertEqual(read(store), .unavailable(.waiting))
            XCTAssertTrue(try send(host, pair, replacement(pair, [], revision: version.revision)))
        }
    }

    @MainActor
    func testHostRequiresMutualPairAndRevokesBeforeLateDelivery() async throws {
        try withHost { host, store in
            let pair = scope()
            let record = mirror("Private", owner: "_other")
            try host.reconcile(.paired(pair), display: hostDisplay)
            XCTAssertTrue(try send(host, pair, replacement(pair, [record])))
            let frame = store.read(at: date("20:05"), viewer: london, fallback: .english).frames[0]
            let delayed = try XCTUnwrap(host.begin())
            let repaired = scope()
            try host.reconcile(.paired(repaired), display: hostDisplay)
            XCTAssertFalse(try host.finish(delayed, with: replacement(pair, [record]),
                                           current: .paired(repaired), at: date("20:05")))
            XCTAssertEqual(read(store), .unavailable(.waiting))
            XCTAssertFalse(try send(host, repaired, replacement(pair, [record])))
            XCTAssertTrue(try send(host, repaired, replacement(repaired, [])))
            XCTAssertNil(frame.resolve(in: store, renderedAt: date("20:05"), viewer: london,
                                       fallback: .english).entry.header)
            let changed = try XCTUnwrap(host.begin())
            XCTAssertFalse(try host.finish(changed, with: replacement(repaired, [record]),
                                           current: .paired(scope(partner: "_new")), at: date("20:05")))
            XCTAssertNil(host.begin())
            XCTAssertEqual(read(store), .unavailable(.restricted))
            for invalid in [scope(partner: "partner"), scope(partner: "_me"), scope(conflict: true),
                            scope(outgoing: []), scope(outgoing: ["_other", "_old"]), scope(windows: [])] {
                try host.reconcile(.paired(invalid), display: hostDisplay)
                XCTAssertNil(host.begin())
                XCTAssertEqual(read(store), .unavailable(.waiting))
            }
            try host.reconcile(.unpaired, display: hostDisplay)
            XCTAssertEqual(read(store), .unavailable(.unpaired))
        }
    }

    @MainActor
    func testHostDistinguishesEmptyPartialAbsentAndExpired() async throws {
        try withHost { host, store in
            let pair = scope()
            try host.reconcile(.paired(pair), display: hostDisplay)
            XCTAssertTrue(try send(host, pair, replacement(pair, [])))
            guard case .ready(let empty) = read(store) else { return XCTFail("expected covered week") }
            XCTAssertEqual(empty.upcoming, .noneInSevenDays)
            XCTAssertFalse(try send(host, pair, .offline))
            try host.redisplay(hostDisplay, at: date("20:59"), viewer: london)
            XCTAssertEqual(read(store, "21:00"), .unavailable(.expired))
            XCTAssertFalse(try send(host, pair, .noSource))
            XCTAssertEqual(read(store), .unavailable(.waiting))
            XCTAssertFalse(try send(host, pair, .incomplete))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
            let gap = date("20:06")..<date("20:45")
            XCTAssertFalse(try send(host, pair, replacement(pair, [], revision: 2, invitationRange: gap)))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
            let short = date("20:00")..<date("20:45")
            XCTAssertTrue(try send(host, pair, replacement(pair, [], revision: 3, invitationRange: short)))
            guard case .ready(let part) = read(store) else { return XCTFail("expected current coverage") }
            XCTAssertEqual(part.upcoming, .incomplete)
            XCTAssertEqual(read(store, "20:45"), .unavailable(.expired))
        }
    }

    @MainActor
    func testHostKeepsAuthorizedOvernightEventAndChecksOccurrenceWindows() async throws {
        try withHost { host, store in
            let overnight = mirror("Night", owner: "_other")
            overnight.startDate = date("23:30", "01-12")
            overnight.occurrenceStartDate = overnight.startDate
            let opening = overnight.startDate..<date("00:00")
            let later = date("19:00")..<date("21:00")
            let pair = scope(windows: [opening, later])
            try host.reconcile(.paired(pair), display: hostDisplay)
            XCTAssertTrue(try send(host, pair, replacement(pair, [overnight])))
            guard case .ready(let value) = read(store) else { return XCTFail("expected continuation") }
            XCTAssertEqual(value.current?.start, overnight.startDate)
            overnight.occurrenceStartDate = opening.upperBound
            XCTAssertFalse(try send(host, pair, replacement(pair, [overnight], revision: 2)))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
            overnight.occurrenceStartDate = later.lowerBound
            overnight.sourceCalendarID = "not-selected"
            XCTAssertFalse(try send(host, pair, replacement(pair, [overnight], revision: 3)))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
        }
    }

    @MainActor
    func testHostDoesNotBridgeAuthorizationGaps() async throws {
        try withHost { host, store in
            let first = date("20:00")..<date("20:10")
            let adjacent = date("20:10")..<date("20:20")
            let last = date("20:30")..<date("21:00")
            let pair = scope(windows: [last, adjacent, first])
            try host.reconcile(.paired(pair), display: hostDisplay)
            XCTAssertTrue(try send(host, pair, replacement(pair, [])))
            guard case .ready(let part) = read(store, "20:19") else { return XCTFail("expected continuity") }
            XCTAssertEqual(part.upcoming, .incomplete)
            XCTAssertEqual(read(store, "20:20"), .unavailable(.expired))
            XCTAssertEqual(read(store, "20:30"), .unavailable(.expired))
            let gap = scope(windows: [last])
            try host.reconcile(.paired(gap), display: hostDisplay)
            XCTAssertFalse(try send(host, gap, replacement(gap, [])))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
        }
    }

    @MainActor
    func testHostRequiresCompleteZoneReadsForSameAccountAndPartner() async throws {
        try withHost { host, store in
            let pair = scope()
            try host.reconcile(.paired(pair), display: hostDisplay)
            XCTAssertTrue(try send(host, pair, replacement(pair, [mirror("Private", owner: "_other")])))
            let failed = ZoneReadQuality(accountID: "_me", source: .personal, failedRecordCount: 1, reachedEnd: true)
            XCTAssertFalse(try send(host, pair, replacement(pair, [], revision: 2, personal: failed)))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
            let shared = ZoneReadQuality.Source.shared(owner: "_other")
            let invalid: [ZoneReadQuality] = [
                .init(accountID: "_me", source: shared, failedRecordCount: 1, reachedEnd: true),
                .init(accountID: "_me", source: shared, failedRecordCount: 0, reachedEnd: false),
                .init(accountID: "_old", source: shared, failedRecordCount: 0, reachedEnd: true),
                .init(accountID: "_me", source: .shared(owner: "_old"), failedRecordCount: 0, reachedEnd: true),
                .init(accountID: "_me", source: .personal, failedRecordCount: 0, reachedEnd: true)
            ]
            for (index, quality) in invalid.enumerated() {
                XCTAssertFalse(try send(host, pair, replacement(pair, [], revision: UInt64(index + 3), shared: quality)))
                XCTAssertEqual(read(store), .unavailable(.missingCoverage))
            }
        }
    }

    @MainActor
    func testHostRejectsUnresolvedOrContradictoryRecords() async throws {
        try withHost { host, store in
            let pair = scope()
            try host.reconcile(.paired(pair), display: hostDisplay)
            let unknown = mirror("Private", owner: "_other")
            unknown.visibilityRawValue = "future"
            let foreign = invitation()
            foreign.creatorMemberID = "_former"
            foreign.inviteeMemberID = "_me"
            let duplicate = mirror("Private", owner: "_other")
            let deleted = mirror("Old", owner: "_other")
            deleted.deletedAt = date("20:04")
            let pendingUpload = invitation()
            pendingUpload.creatorMemberID = "_me"
            pendingUpload.inviteeMemberID = "_other"
            pendingUpload.needsCloudKitUpload = true
            let canceled = invitation(.canceled)
            canceled.id = foreign.id
            for input in [replacement(pair, [unknown]), replacement(pair, [], [foreign], revision: 2),
                          replacement(pair, [duplicate, deleted], revision: 3),
                          replacement(pair, [], [pendingUpload], revision: 4),
                          replacement(pair, [], [canceled, foreign], revision: 5),
                          replacement(pair, [mirror("Former", owner: "_former")], revision: 6)] {
                XCTAssertFalse(try send(host, pair, input))
                XCTAssertEqual(read(store), .unavailable(.missingCoverage))
            }
            XCTAssertFalse(try send(host, pair, replacement(pair, [duplicate], revision: 5)))
            XCTAssertEqual(read(store), .unavailable(.missingCoverage))
        }
    }

    @MainActor
    func testHostDeduplicatesJointAndRemovesSensitiveFieldsBeforeWriting() async throws {
        try withHost { host, store in
            let accepted = invitation()
            accepted.creatorMemberID = "_other"
            accepted.inviteeMemberID = "_me"
            let copy = mirror("Call", owner: "_other")
            copy.location = "Secret Place"
            copy.notes = "Private Note"
            let pair = scope()
            try host.reconcile(.paired(pair), display: hostDisplay)
            XCTAssertTrue(try send(host, pair, replacement(pair, [copy], [accepted])))
            guard case .ready(let full) = read(store) else { return XCTFail("expected joint") }
            XCTAssertEqual(full.current?.title, "Call")
            XCTAssertEqual(full.additionalCount, 0)
            let limited = scope(busy: true)
            try host.reconcile(.paired(limited), display: hostDisplay)
            XCTAssertEqual(read(store), .unavailable(.waiting))
            XCTAssertTrue(try send(host, limited, replacement(limited, [copy], [accepted])))
            guard case .ready(let busy) = read(store) else { return XCTFail("expected busy") }
            XCTAssertNotNil(busy.current)
            XCTAssertNil(busy.current?.title)
            XCTAssertEqual(busy.additionalCount, 0)
            for file in ["agenda-gate.json", "agenda.json"] {
                let text = try String(contentsOf: store.directory.appendingPathComponent(file), encoding: .utf8)
                for token in ["Call", "Secret Place", "Private Note", "_other", "_me", "work",
                              copy.mirrorKey, accepted.id, limited.epoch.uuidString] {
                    XCTAssertFalse(text.contains(token))
                }
            }
        }
    }

    @MainActor
    func testHostRejectsEarlierRequestsAndSameTimeReplayAfterCancellation() async throws {
        try withHost { host, store in
            let pair = scope()
            try host.reconcile(.paired(pair), display: hostDisplay)
            let older = try XCTUnwrap(host.begin())
            let record = mirror("Private", owner: "_other")
            let source = replacement(pair, [record])
            XCTAssertTrue(try send(host, pair, source))
            XCTAssertTrue(try send(host, pair, replacement(pair, [], revision: 2)))
            XCTAssertFalse(try host.finish(older, with: source, current: .paired(pair), at: date("20:05")))
            XCTAssertFalse(try send(host, pair, source))
            guard case .ready(let empty) = read(store) else { return XCTFail("expected cancellation") }
            XCTAssertNil(empty.current)
        }
    }

    func testInvitationMergeRequiresTheSameDecisionAndDisplayFields() {
        let remote = invitation()
        let saved = invitation()
        saved.id = remote.id
        saved.createdAt = remote.createdAt
        saved.updatedAt = remote.updatedAt
        func agrees() -> Bool {
            WidgetInvitationReconciliation.agrees(cloud: [remote], local: [saved])
        }
        XCTAssertTrue(agrees())
        saved.title = "Different"
        XCTAssertFalse(agrees())
        saved.title = remote.title
        saved.needsCloudKitUpload = true
        XCTAssertFalse(agrees())
        saved.needsCloudKitUpload = false
        saved.statusRawValue = InvitationStatus.canceled.rawValue
        XCTAssertFalse(agrees())
        remote.statusRawValue = saved.statusRawValue
        XCTAssertTrue(agrees())
        saved.updatedAt.addTimeInterval(1)
        XCTAssertFalse(agrees())
    }

    func testInvitationMergeRejectsDuplicatesAndUnconfirmedAbsence() {
        let item = invitation()
        typealias Merge = WidgetInvitationReconciliation
        XCTAssertFalse(Merge.agrees(cloud: [item, item], local: [item]))
        XCTAssertFalse(Merge.agrees(cloud: [item], local: [item, item]))
        XCTAssertFalse(Merge.agrees(cloud: [item], local: []))
        XCTAssertFalse(Merge.agrees(cloud: [], local: [item]))
        item.status = .declined
        XCTAssertTrue(Merge.agrees(cloud: [], local: [item]))
        item.needsCloudKitUpload = true
        XCTAssertFalse(Merge.agrees(cloud: [], local: [item]))
    }
}
