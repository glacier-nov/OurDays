import XCTest

final class WidgetAgendaFeedTests: XCTestCase {
    private typealias Feed = WidgetAgendaFeed
    private typealias Agenda = WidgetAgendaPolicy
    private let feed = Feed()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let zone = TimeZone(identifier: "Europe/London")!

    private func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(seconds) }

    private func snapshot(
        _ title: String? = "PROBE", until: TimeInterval = 700_000, start: TimeInterval = -60
    ) -> Agenda.Snapshot {
        .init(
            partnerName: "River", coverage: at(-86_400)..<at(until), validUntil: at(900),
            items: title.map { [.init(title: $0, start: at(start), end: at(600))] } ?? []
        )
    }

    @discardableResult
    private func publish(_ value: Agenda.Snapshot) throws -> Bool {
        feed.finish(try XCTUnwrap(feed.begin()), with: .verified(value, verifiedAt: at(-10)), at: now)
    }

    private func state(_ seconds: TimeInterval = 0, partner: TimeZone? = nil) -> Agenda.State {
        Agenda.state(for: feed.input(at: at(seconds)), at: at(seconds), viewerZone: zone, activePartnerZone: partner)
    }

    private func ready(_ seconds: TimeInterval = 0, partner: TimeZone? = nil) throws -> Agenda.Agenda {
        let value = state(seconds, partner: partner)
        guard case .ready(let agenda) = value else { throw Failure.unexpected(value) }
        return agenda
    }

    private enum Failure: Error { case unexpected(Agenda.State) }

    func testOnlyVerifiedCoverageCanConfirmAnEmptyWindow() throws {
        XCTAssertNil(feed.begin())
        XCTAssertEqual(state(), .unavailable(.unpaired))
        feed.reset(to: .titles)
        XCTAssertEqual(state(), .unavailable(.waiting))
        XCTAssertTrue(try publish(snapshot(nil)))
        XCTAssertEqual(try ready().upcoming, .noneInSevenDays)
        XCTAssertFalse(feed.finish(try XCTUnwrap(feed.begin()), with: .noSource, at: now))
        XCTAssertEqual(state(), .unavailable(.waiting))
        XCTAssertTrue(try publish(snapshot(nil, until: 300)))
        XCTAssertEqual(try ready().upcoming, .incomplete)
        XCTAssertEqual(state(300), .unavailable(.missingCoverage))
        XCTAssertTrue(try publish(snapshot()))
        XCTAssertFalse(feed.finish(try XCTUnwrap(feed.begin()), with: .incomplete, at: now))
        XCTAssertEqual(state(), .unavailable(.missingCoverage))
    }

    func testOfflineAndZoneSwitchDoNotRefreshTheImport() throws {
        feed.reset(to: .titles)
        XCTAssertTrue(try publish(snapshot()))
        XCTAssertFalse(feed.finish(try XCTUnwrap(feed.begin()), with: .offline, at: now))
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let remote = try ready(60, partner: shanghai)
        XCTAssertEqual(remote.displayZone, shanghai)
        XCTAssertEqual(remote.current, try ready(60).current)
        XCTAssertEqual(remote.remainingMinutes(at: at(60)), 9)
        XCTAssertNil(try ready(600).current)
        XCTAssertEqual(try ready(600).previous?.title, "PROBE")
        XCTAssertEqual(state(900), .unavailable(.expired))
        XCTAssertEqual(state(0), .unavailable(.expired))
    }

    func testPairReplacementSelectionChangeAndRevocationInvalidateTickets() throws {
        feed.reset(to: .titles)
        for access in [Feed.Access.titles, .busyOnly, .restricted, .unpaired] {
            XCTAssertTrue(try publish(snapshot()))
            let late = try XCTUnwrap(feed.begin())
            feed.reset(to: access)
            XCTAssertFalse(feed.finish(late, with: .verified(snapshot(), verifiedAt: now), at: now))
            XCTAssertEqual(state(), .unavailable(access.blocked ?? .waiting))
            if access.blocked != nil { XCTAssertNil(feed.begin()) }
            feed.reset(to: .titles)
            XCTAssertFalse(feed.finish(late, with: .verified(snapshot(), verifiedAt: now), at: now))
            XCTAssertEqual(state(), .unavailable(.waiting))
        }
    }

    func testDuplicateAndSlowResultsCannotUndoReschedulingOrCancellation() throws {
        feed.reset(to: .titles)
        let slow = try XCTUnwrap(feed.begin())
        let newest = try XCTUnwrap(feed.begin())
        XCTAssertTrue(feed.finish(newest, with: .verified(snapshot("Moved", start: 180), verifiedAt: now), at: now))
        for stale in [newest, slow] {
            XCTAssertFalse(feed.finish(stale, with: .verified(snapshot(), verifiedAt: now), at: now))
        }
        XCTAssertNil(try ready().current)
        XCTAssertEqual(try ready().nextChange, at(180))
        XCTAssertTrue(feed.finish(try XCTUnwrap(feed.begin()), with: .verified(snapshot(nil), verifiedAt: now), at: now))
        XCTAssertEqual(try ready().upcoming, .noneInSevenDays)
        XCTAssertFalse(try publish(snapshot())) // earlier verification in a later request
        XCTAssertEqual(try ready().upcoming, .noneInSevenDays)
    }

    func testBusyScopeRedactsBeforeStorageAndClipsToCoverage() throws {
        feed.reset(to: .busyOnly)
        let ticket = try XCTUnwrap(feed.begin())
        let value = Agenda.Snapshot(
            partnerName: "River", coverage: at(-100)..<at(100), validUntil: at(900), items: [
                .init(title: "EARLY", start: at(-300), end: at(-100)),
                .init(title: "PROBE", start: at(-200), end: at(300)),
                .init(title: "LATER", start: at(100), end: at(200))
            ]
        )
        let bytes = try XCTUnwrap(Feed.Record.encode(value, verifiedAt: now, ticket: ticket, access: .busyOnly))
        let raw = String(decoding: bytes, as: UTF8.self)
        for name in ["EARLY", "PROBE", "LATER", "title"] { XCTAssertFalse(raw.contains(name)) }
        let stored = try JSONDecoder().decode(Feed.Record.self, from: bytes)
        XCTAssertEqual(stored.items, [.init(title: nil, start: at(-200), end: at(300))])
        XCTAssertTrue(feed.finish(ticket, with: .verified(value, verifiedAt: now), at: now))
        let agenda = try ready()
        XCTAssertEqual(agenda.current, stored.items.first)
        XCTAssertEqual(agenda.nextChange, at(100))
        XCTAssertFalse(String(describing: agenda).contains("PROBE"))
        XCTAssertNil(Feed.Record.encode(value, verifiedAt: now, ticket: ticket, access: .restricted))
    }

    func testAuthorizedProjectionDoesNotCarryAccountIDsOrPrivateFields() throws {
        feed.reset(to: .titles)
        let mirror = EventMirror(
            ownerMemberID: "OWNER_PRIVATE", mirrorKey: "KEY_PRIVATE", sourceCalendarID: "ID_PRIVATE",
            sourceCalendarTitle: "CAL_PRIVATE", occurrenceStartDate: at(-60), startDate: at(-60),
            endDate: at(600), isAllDay: false, timeZoneIdentifier: "Asia/Shanghai", title: "Visible",
            location: "PLACE_PRIVATE", notes: "NOTES_PRIVATE", urlString: "URL_PRIVATE",
            calendarColorHex: "#FFFFFF", visibilityRawValue: EventVisibility.titleAndLocation.rawValue,
            deletedAt: nil, cloudKitRecordName: "RECORD_PRIVATE"
        )
        let invite = EventInvitation(
            creatorMemberID: "CREATOR_PRIVATE", inviteeMemberID: "INVITEE_PRIVATE",
            title: "Visible", startDate: at(-60), endDate: at(600), location: nil, notes: "BODY_PRIVATE",
            statusRawValue: InvitationStatus.accepted.rawValue
        )
        let projected = try XCTUnwrap(WidgetAgendaSourcePolicy.items(
            currentMemberID: "me", partnerMemberID: "OWNER_PRIVATE",
            visibleMirrors: [mirror], visibleInvitations: [invite]
        ))
        let value = Agenda.Snapshot(
            partnerName: "River", coverage: at(-100)..<at(1000), validUntil: at(900), items: projected
        )
        let ticket = try XCTUnwrap(feed.begin())
        let bytes = try XCTUnwrap(Feed.Record.encode(value, verifiedAt: now, ticket: ticket, access: .titles))
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("_PRIVATE"))
        XCTAssertTrue(feed.finish(ticket, with: .verified(value, verifiedAt: now), at: now))
        let visible = try ready()
        XCTAssertEqual(visible.current?.title, "Visible")
        XCTAssertEqual(visible.additionalCount, 0)
        feed.reset(to: .busyOnly)
        XCTAssertTrue(try publish(value))
        XCTAssertNil(try ready().current?.title)
        XCTAssertFalse(String(describing: state()).contains("Visible"))
        feed.reset(to: .restricted)
        XCTAssertEqual(state(), .unavailable(.restricted))
    }

    func testRecordRejectsMalformedIncompatibleAndReplayedData() throws {
        feed.reset(to: .titles)
        let ticket = try XCTUnwrap(feed.begin())
        let bytes = try XCTUnwrap(Feed.Record.encode(snapshot(), verifiedAt: now, ticket: ticket, access: .titles))
        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(valid.keys), ["version", "ticket", "verifiedAt", "validUntil", "from", "until", "partnerName", "items"])
        let rows = try XCTUnwrap(valid["items"] as? [[String: Any]])
        XCTAssertEqual(Set(try XCTUnwrap(rows.first).keys), ["title", "start", "end"])
        func rejected(_ data: Data, _ expected: Feed.Ticket, _ scope: Feed.Access = .titles) {
            if case .authorized = Feed.Record.read(data, ticket: expected, access: scope, at: now) {
                XCTFail("Untrusted data was shown")
            }
        }
        let malformed: [String: Any] = [
            "version": 2, "verifiedAt": try XCTUnwrap(valid["until"]),
            "until": try XCTUnwrap(valid["from"]), "validUntil": try XCTUnwrap(valid["from"]),
            "items": [["title": "PROBE", "start": 3, "end": 2]]
        ]
        for (key, value) in malformed {
            var bad = valid
            bad[key] = value
            rejected(try JSONSerialization.data(withJSONObject: bad), ticket)
        }
        rejected(Data(), ticket)
        rejected(Data("broken".utf8), ticket)
        rejected(bytes, ticket, .restricted)
        rejected(bytes, ticket, .busyOnly)
        rejected(bytes, try XCTUnwrap(feed.begin()))
        feed.reset(to: .titles)
        rejected(bytes, try XCTUnwrap(feed.begin()))
    }
}
