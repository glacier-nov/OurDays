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
        _ items: [Item], through limit: Date? = nil
    ) -> Policy.Input {
        .authorized(.init(
            partnerName: "River", coverage: date("00:00", "01-01")..<(limit ?? date("00:00", "12-31")),
            items: items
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

    func testActualQueryBoundsLimitAbsenceClaimsWithoutShorteningVisibleEvents() throws {
        let end = date("18:00")
        let now = date("17:30")
        let event = item("Late", "18:00", "19:00")
        for reason in [Policy.Unavailable.unpaired, .restricted, .waiting] {
            XCTAssertEqual(state(.unavailable(reason), now), .unavailable(reason))
        }
        let partial = input([], through: end)
        let value = try agenda(partial, now)
        XCTAssertEqual(value.upcoming, .incomplete)
        XCTAssertEqual(value.nextChange, end)
        XCTAssertNil(value.countdownTarget)
        XCTAssertEqual(state(partial, end), .unavailable(.waiting))
        // The old independent expiry hid this item at 17:40. A known item
        // remains usable to its real end, also across the source boundary.
        let source = input([event], through: date("18:10"))
        XCTAssertEqual(try agenda(source, now).upcoming, .event(event))
        XCTAssertEqual(try agenda(source, now).nextChange, event.start)
        XCTAssertEqual(try agenda(source, date("17:40")).upcoming, .event(event))
        XCTAssertEqual(try agenda(source, end).current, event)
        XCTAssertEqual(try agenda(source, date("18:15")).nextChange, event.end)
        XCTAssertEqual(state(source, event.end), .unavailable(.waiting))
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
            creatorMemberID: "me", inviteeMemberID: "other", title: "Call",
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

    func testJointAndBusyCountsMatchTheCalendarForBothInvitationRoles() throws {
        let accepted = invitation()
        let call = item("Call", "20:00", "20:30")
        let redacted = Item(title: nil, start: call.start, end: call.end)
        for (viewer, partner) in [("me", "other"), ("other", "me")] {
            // Both devices can use "local" for unrelated events. The viewer's
            // copy may not be present in the selected calendars.
            let remote = mirror("Call", owner: partner)
            func source() throws -> [Item] {
                try XCTUnwrap(WidgetAgendaSourcePolicy.items(
                    currentMemberID: viewer, partnerMemberID: partner,
                    visibleMirrors: [remote], visibleInvitations: [accepted]
                ))
            }
            XCTAssertEqual(try source(), [call])
            remote.title = "Private"
            remote.visibility = .busyOnly
            let pair = try source()
            XCTAssertEqual(pair, [redacted, redacted])
            for zone in [nil, shanghai] {
                let active = try agenda(input(pair), call.start, zone: zone)
                XCTAssertEqual(active.current, redacted)
                XCTAssertEqual(active.additionalCount, 1)
            }
        }
    }

    func testBusyEntriesSurviveAmbiguousOrMissingLocalIDsWithoutTitles() throws {
        let busy = mirror("Redacted", .busyOnly)
        let accepted = invitation()
        let call = item("Call", "20:00", "20:30")
        let redacted = Item(title: nil, start: call.start, end: call.end)
        let ambiguous = try items([busy, mirror("Call", owner: "me", calendar: "other")], [accepted])
        XCTAssertEqual(ambiguous, [redacted, redacted])
        let second = mirror("Other", .busyOnly, calendar: "second")
        XCTAssertEqual(try items([busy, second], [accepted]), [redacted, redacted, redacted])
        accepted.createdLocalEventID = nil
        XCTAssertEqual(try items([busy], [accepted]), [redacted, redacted])
    }

    // The calendar has already reconciled each invitation. Cross-device
    // timestamp precision and device-only IDs no longer veto the entire feed.
    func testImportedDecisionSurvivesTimestampPrecisionAndDeviceOnlyIDs() throws {
        let event = invitation()
        let first = mirror("First")
        let copy = mirror("Call")
        event.updatedAt.addTimeInterval(0.0001)
        event.createdAt.addTimeInterval(0.0002)
        event.needsCloudKitUpload = true
        for localID in ["other-device", nil] {
            event.createdLocalEventID = localID
            let projected = try items([first, copy], [event])
            XCTAssertEqual(projected.count, 2)
            XCTAssertEqual(projected.compactMap(\.title).sorted(), ["Call", "First"])
        }
        event.status = .canceled
        XCTAssertEqual(try items([first], [event]), [item("First", "20:00", "20:30")])
    }

    func testUnrelatedCanceledPlaceholderAndInvalidRowsDoNotSuppressVisibleItems() throws {
        let invalid = mirror("Invalid")
        invalid.endDate = invalid.startDate
        let placeholder = invitation()
        placeholder.inviteeMemberID = MemberIDPolicy.unknownPartnerID
        let previous = invitation()
        previous.creatorMemberID = "_previous"
        let canceled = invitation(.canceled)
        canceled.creatorMemberID = MemberIDPolicy.unsyncedMemberID
        let valid = mirror("First", calendar: "other-device")
        let projected = try items([invalid, valid], [placeholder, previous, canceled])
        XCTAssertEqual(projected, [item("First", "20:00", "20:30")])
    }

    func testLocalDayAtHalfAndQuarterHourOffsets() throws {
        let now = date("18:20")
        let ended = item("Earlier", "17:30", "18:00")
        let current = item("Now", "18:15", "19:00")
        for (id, expectedPrevious) in [("Asia/Kolkata", true), ("Asia/Kathmandu", false)] {
            let zone = try XCTUnwrap(TimeZone(identifier: id))
            XCTAssertEqual(try agenda(input([ended]), now, zone: zone).previous, expectedPrevious ? ended : nil)
            XCTAssertEqual(try agenda(input([current]), now, zone: zone).remainingMinutes(at: now), 40)
        }
    }
}
