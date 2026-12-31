import XCTest

final class WidgetAgendaTimelineTests: XCTestCase {
    private let london = TimeZone(identifier: "Europe/London")!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: "2026-\(value):00Z")!
    }

    private func plan(
        _ items: [WidgetAgendaPolicy.Item], at now: Date, zone: TimeZone? = nil,
        until: Date? = nil, limit: Int = 64
    ) -> WidgetAgendaTimeline {
        let end = until ?? now.addingTimeInterval(8 * 86400)
        let snapshot = WidgetAgendaPolicy.Snapshot(
            partnerName: "River", coverage: now.addingTimeInterval(-86400)..<end,
            items: items
        )
        return .plan(for: .authorized(snapshot), at: now, viewerZone: london,
                     activePartnerZone: zone, partnerCity: "上海", limit: limit)
    }

    private func agenda(_ timeline: WidgetAgendaTimeline, at instant: Date) throws -> WidgetAgendaPolicy.Agenda {
        let state = try XCTUnwrap(timeline.entry(at: instant)?.state)
        guard case .ready(let value) = state else { throw Failure.unavailable }
        return value
    }

    private enum Failure: Error { case unavailable }

    func testSpokenSummaryHonorsBusyOnlyAndHidesUnavailableIdentity() {
        let now = date("01-13T15:59")
        let midnight = date("01-13T16:00")
        let busy = WidgetAgendaPolicy.Item(title: nil, start: now, end: midnight.addingTimeInterval(60))
        let later = WidgetAgendaPolicy.Item(title: nil, start: midnight, end: midnight.addingTimeInterval(180))
        let entry = plan([busy, later], at: now, zone: shanghai).entries[0]
        let label = entry.spokenSummary(at: now, language: .chinese, includePrevious: false)
        XCTAssertTrue(label.hasPrefix("River，上海"))
        XCTAssertTrue(label.contains("当前，忙碌"))
        XCTAssertTrue(label.contains("还剩 2 分钟"))
        XCTAssertTrue(label.contains("下项，忙碌"))
        XCTAssertTrue(label.contains("明天"))
        XCTAssertEqual(label, entry.spokenSummary(at: now.addingTimeInterval(1), language: .chinese, includePrevious: false))
        XCTAssertEqual(entry.spokenSummary(at: midnight, language: .english, includePrevious: true), "Waiting for sync")
        for reason in [WidgetAgendaPolicy.Unavailable.unpaired, .restricted, .waiting] {
            let hidden = WidgetAgendaTimeline.Entry(date: now, state: .unavailable(reason), header: entry.header)
            XCTAssertEqual(hidden.spokenSummary(at: now, language: .english, includePrevious: true), reason.message(.english))
        }
    }

    func testSpokenSummaryTracksOverlapAndMediumOnlyPreviousItem() {
        let now = date("01-13T09:00")
        let first = WidgetAgendaPolicy.Item(title: "Studio", start: now, end: date("01-13T09:30"))
        let last = WidgetAgendaPolicy.Item(title: "Trail", start: now, end: date("01-13T10:00"))
        let timeline = plan([first, last], at: now)
        let active = timeline.entries[0].spokenSummary(at: now, language: .english, includePrevious: true)
        XCTAssertTrue(active.contains("Now, Studio"))
        XCTAssertTrue(active.contains("1 more event"))
        XCTAssertFalse(active.contains("Trail"))
        let gap = timeline.entry(at: last.end)
        XCTAssertEqual(gap?.spokenSummary(at: last.end, language: .english, includePrevious: false).contains("Trail"), false)
        XCTAssertEqual(gap?.spokenSummary(at: last.end, language: .english, includePrevious: true).contains("Previous, Trail"), true)
    }

    func testDeadlinesSurviveIndependentRendersAcrossTicksAndMidnight() throws {
        let midnight = date("01-13T16:00")
        let item = WidgetAgendaPolicy.Item(title: "Studio", start: midnight.addingTimeInterval(-80.25),
                                           end: midnight.addingTimeInterval(33.75))
        for delta in [-60.5, -0.02, 0, 32.9] {
            let entry = plan([item], at: midnight.addingTimeInterval(delta), zone: shanghai).entries[0]
            XCTAssertEqual(entry.timer?.upperBound, item.end)
        }
        XCTAssertNil(plan([item], at: item.end, zone: shanghai).entries[0].timer)
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))
        let next = WidgetAgendaPolicy.Item(title: nil, start: date("01-14T03:00"), end: date("01-14T04:00"))
        let localDay = date("01-13T18:15")
        for delta in [-1, 0.01, 123.5, 750.0] {
            let entry = plan([next], at: localDay.addingTimeInterval(delta), zone: zone).entries[0]
            XCTAssertEqual(entry.timer?.upperBound, next.start)
        }
    }

    func testCountdownUsesExactDurationBeforeChoosingUnitsAndDropsZeroes() {
        let now = date("01-13T09:00")
        let examples: [(TimeInterval, String, String)] = [
            (172800, "2 天", "2 days"), (94500, "1 天 2 小时", "1 day 2 hr"),
            (88200, "1 天", "1 day"), (86400, "1 天", "1 day"),
            (86370, "24 小时", "24 hr"), (3900, "1 小时 5 分钟", "1 hr 5 min"),
            (3600, "1 小时", "1 hr"), (60.25, "2 分钟", "2 min"), (5, "1 分钟", "1 min")
        ]
        for (duration, zh, en) in examples {
            let target = now.addingTimeInterval(duration)
            let current = WidgetAgendaPolicy.Item(title: nil, start: now, end: target)
            let next = WidgetAgendaPolicy.Item(title: nil, start: target, end: target.addingTimeInterval(60))
            let active = plan([current, next], at: now).entries[0]
            XCTAssertEqual(active.countdown(at: now, language: .chinese), "还剩 " + zh)
            XCTAssertEqual(active.countdown(at: now, language: .english), "Left " + en)
            XCTAssertNil(active.countdown(at: target, language: .chinese))
            let gap = plan([next], at: now).entries[0]
            XCTAssertEqual(gap.countdown(at: now, language: .chinese), duration < 86400 ? "还有 " + zh : nil)
            XCTAssertEqual(gap.countdown(at: now, language: .english), duration < 86400 ? "Starts in " + en : nil)
            XCTAssertNil(gap.countdown(at: target, language: .english))
        }
    }

    func testOvernightGapAndDaylightSavingMidnightsUseElapsedTime() throws {
        for (start, end, expected) in [
            ("01-13T23:50", "01-14T00:10", "还有 20 分钟"),
            ("03-29T00:00", "03-29T23:00", "还有 23 小时"),
            ("10-24T23:00", "10-26T00:00", nil)
        ] as [(String, String, String?)] {
            let now = date(start)
            let next = WidgetAgendaPolicy.Item(title: "Studio", start: date(end), end: date(end).addingTimeInterval(600))
            let timeline = plan([next], at: now)
            let first = try XCTUnwrap(timeline.entry(at: now))
            XCTAssertEqual(first.countdown(at: now, language: .chinese), expected)
            let summary = first.spokenSummary(at: now, language: .chinese, includePrevious: true)
            XCTAssertTrue(summary.contains("明天"))
            XCTAssertTrue(summary.contains("Studio"))
            XCTAssertEqual(try agenda(timeline, at: next.start).current, next)
            if start == "01-13T23:50" {
                let midnight = date("01-14T00:00")
                let entry = try XCTUnwrap(timeline.entry(at: midnight))
                XCTAssertEqual(entry.countdown(at: midnight, language: .chinese), "还有 10 分钟")
                XCTAssertFalse(entry.spokenSummary(at: midnight, language: .chinese, includePrevious: true).contains("明天"))
            }
        }
    }

    func testLiveScheduleCrossesHourAndDayThresholdsWithoutHostRefresh() throws {
        let now = date("01-13T09:00")
        let edge = now.addingTimeInterval(12.25)
        for (hours, gap, before, after) in [
            (25, false, "还剩 1 天 1 小时", "还剩 1 天"),
            (24, false, "还剩 1 天", "还剩 24 小时"),
            (24, true, nil, "还有 24 小时")
        ] as [(Int, Bool, String?, String)] {
            let target = edge.addingTimeInterval(Double(hours * 3600))
            let item = WidgetAgendaPolicy.Item(title: "Test", start: gap ? target : now,
                                               end: gap ? target.addingTimeInterval(600) : target)
            let timeline = plan([item], at: now)
            let schedule = AgendaShared.schedule(.init(publication: UUID(), language: .chinese, timeline: timeline))
            let dates = schedule.frames.map(\.date)
            XCTAssertEqual(dates, Set(dates).sorted())
            XCTAssertLessThanOrEqual(dates.count, timeline.entries.count + 120)
            XCTAssertNil(schedule.frames.last?.publication)
            XCTAssertEqual(timeline.entry(at: edge)?.countdown(at: edge, language: .chinese), before)
            let tick = try XCTUnwrap(dates.first { $0 > edge })
            XCTAssertEqual(tick.timeIntervalSince(edge), 1)
            let justAfter = edge.addingTimeInterval(0.25)
            XCTAssertEqual(timeline.entry(at: justAfter)?.countdown(at: justAfter, language: .chinese), after)
            XCTAssertEqual(timeline.entry(at: tick)?.countdown(at: tick, language: .chinese), after)
            if hours == 24 { XCTAssertTrue(dates.contains(edge.addingTimeInterval(60))) }
        }
    }

    func testTomorrowCountdownSurvivesAMissedReloadAndExhaustedMinuteTicks() throws {
        let start = date("01-13T09:00")
        let event = date("01-14T15:00")
        let edge = date("01-13T15:00")
        let after = edge.addingTimeInterval(1)
        let timeline = plan([.init(title: "Lab", start: event, end: event.addingTimeInterval(600))], at: start)
        let schedule = AgendaShared.schedule(.init(publication: UUID(), language: .english, timeline: timeline))
        XCTAssertNil(timeline.entry(at: edge)?.countdown(at: edge, language: .english))
        XCTAssertTrue(schedule.frames.contains { $0.date == after && $0.publication != nil })
        XCTAssertNotNil(timeline.entry(at: after)?.countdown(at: after, language: .english))
        let long = plan([.init(title: "Travel", start: start, end: event)], at: start)
        let active = AgendaShared.schedule(.init(publication: UUID(), language: .english, timeline: long))
        XCTAssertTrue(active.frames.contains { $0.date == after && $0.publication != nil })
        XCTAssertEqual(long.entry(at: edge)?.countdown(at: edge, language: .chinese), "还剩 1 天")
        XCTAssertEqual(long.entry(at: after)?.countdown(at: after, language: .chinese), "还剩 24 小时")
    }

    func testLiveCountdownTicksCoalesceWithClockAndReachActualEnd() throws {
        let now = date("01-13T09:00")
        for delta in [0.0, 17.25] {
            let end = now.addingTimeInterval(120 + delta)
            let bound = end.addingTimeInterval(5)
            let next = WidgetAgendaPolicy.Item(title: "Next", start: end, end: end.addingTimeInterval(180))
            let current = WidgetAgendaPolicy.Item(title: "First", start: now, end: end)
            let timeline = plan([current, next], at: now, until: bound)
            let schedule = AgendaShared.schedule(.init(publication: UUID(), language: .english, timeline: timeline))
            let offsets = schedule.frames.map { $0.date.timeIntervalSince(now) }
            XCTAssertEqual(offsets, delta == 0 ? [0, 60, 120, 180, 240, 300] :
                           [0, 17.25, 60, 77.25, 120, 137.25, 180, 197.25, 240, 257.25, 300, 317.25])
            let tick = end.addingTimeInterval(-60)
            XCTAssertEqual(timeline.entry(at: tick)?.countdown(at: tick, language: .english), "Left 1 min")
            XCTAssertEqual(try agenda(timeline, at: end).current, next)
            XCTAssertEqual(timeline.entry(at: bound)?.countdown(at: bound, language: .english), "Left 3 min")
            XCTAssertNil(timeline.entry(at: next.end)?.countdown(at: next.end, language: .english))
            XCTAssertEqual(schedule.frames.last?.reason, .waiting)
        }
    }

    func testExistingEntriesRetireOldMeetingWithoutNewInput() throws {
        let now = date("01-13T09:44")
        let meeting = WidgetAgendaPolicy.Item(title: "Meeting", start: date("01-13T09:00"), end: date("01-13T09:45"))
        let course = WidgetAgendaPolicy.Item(title: "Photo", start: date("01-13T08:35"), end: date("01-13T10:15"))
        let film = WidgetAgendaPolicy.Item(title: "Film", start: date("01-13T11:20"), end: date("01-13T13:00"))
        let timeline = plan([course, film, meeting], at: now, zone: shanghai)
        let first = try XCTUnwrap(timeline.entries.first)
        XCTAssertEqual(first.timer, now...meeting.end)
        XCTAssertEqual(try agenda(timeline, at: now).additionalCount, 1)
        XCTAssertFalse(first.isCurrent(at: meeting.end))
        XCTAssertEqual(try agenda(timeline, at: meeting.end).current, course)
        XCTAssertEqual(timeline.entry(at: meeting.end)?.timer, meeting.end...course.end)
        let minuteLater = meeting.end.addingTimeInterval(60)
        XCTAssertEqual(try agenda(timeline, at: minuteLater).remainingMinutes(at: minuteLater), 29)
        let gap = try agenda(timeline, at: course.end)
        XCTAssertNil(gap.current)
        XCTAssertEqual(gap.previous, course)
        XCTAssertEqual(timeline.entry(at: course.end)?.timer, course.end...film.start)
        XCTAssertEqual(try agenda(timeline, at: film.start).current, film)
    }

    func testTimedBoundariesCanBeSecondsApartAndUseActualEndsBeyondQueryBounds() throws {
        let now = date("01-13T09:44")
        let end = now.addingTimeInterval(30)
        let bound = end.addingTimeInterval(3)
        let items: [WidgetAgendaPolicy.Item] = [
            .init(title: "A", start: now, end: end),
            .init(title: "B", start: end, end: end.addingTimeInterval(11))
        ]
        let timeline = plan(items, at: now, until: bound)
        XCTAssertEqual(timeline.entries.map(\.date), [now, end, items[1].end])
        let scheduled = timeline.entries[1]
        XCTAssertFalse(scheduled.isCurrent(at: now))
        XCTAssertEqual(scheduled.presentationDate(renderedAt: now), end)
        XCTAssertFalse(scheduled.isCurrent(at: scheduled.presentationDate(renderedAt: items[1].end)))
        XCTAssertEqual(try agenda(timeline, at: end).current?.title, "B")
        XCTAssertEqual(try agenda(timeline, at: bound).current, items[1])
        XCTAssertEqual(timeline.entry(at: items[1].end)?.state, .unavailable(.waiting))
        XCTAssertNil(timeline.entry(at: items[1].end)?.timer)
        XCTAssertNil(timeline.entry(at: items[1].end)?.header)
        let limited = plan(items, at: now, limit: 1)
        XCTAssertEqual(limited.reloadAfter, now.addingTimeInterval(15))
        XCTAssertEqual(limited.entry(at: end)?.state, .unavailable(.waiting))
    }

    func testWindowAdvancesAtPartnerMidnightAndCountdownWaitsForLast24Hours() throws {
        let now = date("01-13T15:59")
        let midnight = date("01-13T16:00")
        let future = WidgetAgendaPolicy.Item(title: nil, start: date("01-19T16:30"), end: date("01-19T17:00"))
        let timeline = plan([future], at: now, zone: shanghai)
        XCTAssertEqual(try agenda(timeline, at: now).upcoming, .noneInSevenDays)
        XCTAssertEqual(try agenda(timeline, at: midnight).upcoming, .event(future))
        XCTAssertNil(timeline.entry(at: midnight)?.timer)
        XCTAssertEqual(timeline.entry(at: date("01-19T16:00"))?.timer?.upperBound, future.start)
    }

    func testSwitchingOffUsesLocalDayAndHidesOldCity() {
        let now = date("01-13T17:30")
        let partner = plan([], at: now, zone: shanghai)
        let local = plan([], at: now, zone: nil)
        XCTAssertEqual(partner.entries.first?.header?.zone, shanghai)
        XCTAssertEqual(partner.entries.first?.header?.city, "上海")
        XCTAssertEqual(local.entries.first?.header?.zone, london)
        XCTAssertNil(local.entries.first?.header?.city)
        for reason in [WidgetAgendaPolicy.Unavailable.unpaired, .restricted] {
            let stopped = WidgetAgendaTimeline.plan(for: .unavailable(reason), at: now, viewerZone: london,
                                                    activePartnerZone: shanghai, partnerCity: "上海")
            XCTAssertNil(stopped.entries.first?.header)
            XCTAssertNil(stopped.entries.first?.timer)
        }
    }

    func testBothAutumnClocksAndSpringTransitionUseElapsedTime() throws {
        for (dateString, duration) in [("03-29", 45), ("10-25", 95)] {
            let now = date(dateString + (duration == 45 ? "T00:45" : "T00:15"))
            let item = WidgetAgendaPolicy.Item(title: "A", start: now, end: now.addingTimeInterval(Double(duration * 60)))
            let timeline = plan([item], at: now)
            let transition = date(dateString + "T01:00")
            XCTAssertTrue(timeline.entries.contains { $0.date == transition })
            XCTAssertEqual(try agenda(timeline, at: now).remainingMinutes(at: now), duration)
            XCTAssertEqual(timeline.entry(at: transition)?.timer?.upperBound, item.end)
        }
        let first = date("10-25T00:15")
        let second = date("10-25T01:15")
        let clock = WidgetAgendaClock(zone: london, today: first, language: .english, clockLocale: Locale(identifier: "en_GB"))
        XCTAssertTrue(clock.time(first).contains("BST"))
        XCTAssertTrue(clock.time(second).contains("GMT"))
    }

    func testDateLabelsAndClockPreferencesAreIndependent() {
        let start = date("01-13T15:30")
        let end = date("01-13T16:30")
        let item = WidgetAgendaPolicy.Item(title: nil, start: start, end: end)
        let before = WidgetAgendaClock(zone: shanghai, today: start, language: .chinese)
        let after = WidgetAgendaClock(zone: shanghai, today: end, language: .chinese)
        XCTAssertTrue(before.range(item).contains("次日"))
        XCTAssertTrue(after.range(item).contains("昨天"))
        let noon = WidgetAgendaPolicy.Item(title: nil, start: date("01-13T11:45"), end: date("01-13T12:15"))
        var clock = WidgetAgendaClock(zone: london, today: start, language: .english, clockLocale: Locale(identifier: "en_US"))
        XCTAssertTrue(clock.range(noon).contains("AM"))
        XCTAssertTrue(clock.range(noon).contains("PM"))
        let afternoon = WidgetAgendaPolicy.Item(title: nil, start: date("01-13T15:00"), end: date("01-13T16:00"))
        XCTAssertEqual(clock.range(afternoon).components(separatedBy: "PM").count, 2)
        clock.clockLocale = Locale(identifier: "en_GB")
        XCTAssertFalse(clock.range(noon).contains("AM"))
        XCTAssertTrue(clock.range(noon).contains("12:15"))
    }

    func testBucketedPlanAgreesWithLivePolicyAcrossEveryBoundary() {
        let now = date("10-25T00:45")
        let end = date("10-25T02:00")
        let snapshot = WidgetAgendaPolicy.Snapshot(
            partnerName: "River", coverage: now..<end,
            items: (0..<12).map { index in
                let start = now.addingTimeInterval(Double(index * 135))
                return .init(title: index % 2 == 0 ? nil : "Test", start: start, end: start.addingTimeInterval(420))
            }
        )
        let plan = WidgetAgendaTimeline.plan(for: .authorized(snapshot), at: now, viewerZone: shanghai,
                                             activePartnerZone: london, partnerCity: nil)
        XCTAssertEqual(plan.entries.first?.header?.city, "London")
        XCTAssertEqual(plan.entries.map(\.date), Set(plan.entries.map(\.date)).sorted())
        for entry in plan.entries {
            for delta in [-1, 0, 1] {
                let at = entry.date.addingTimeInterval(Double(delta))
                if at < now { continue }
                let live = WidgetAgendaPolicy.state(for: .authorized(snapshot), at: at,
                                                    viewerZone: shanghai, activePartnerZone: london)
                XCTAssertEqual(plan.entry(at: at)?.state, live)
            }
        }
    }
}
