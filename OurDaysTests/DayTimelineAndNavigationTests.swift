import XCTest

final class AgendaWidgetPresentationTests: XCTestCase {
    private func unexpectedRead() -> WidgetAgendaStore? {
        XCTFail("Gallery and placeholder snapshots must not access the App Group")
        return nil
    }

    func testAvatarUsesTheAppInitialForDisplayNamesAndNotes() {
        for (language, name, initial) in [
            (AppLanguage.english, "  sam (Sunny)", "S"),
            (.chinese, " 小雨（晴晴）", "小"),
            (.english, "   ", "Partner"),
            (.chinese, "\n", "对方")
        ] {
            let fallback = ShareCalStrings(language: language).partnerTitle
            XCTAssertEqual(MemberAvatarPolicy.initials(from: name, fallback: fallback), initial)
        }
    }

    func testGalleryIsLocalizedAndNeverOpensTheSharedStore() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))
        for language in AppLanguage.allCases {
            let sample = AgendaWidgetEntry.snapshot(isPreview: true, at: now)
            let value = sample.resolve(in: unexpectedRead(), renderedAt: now.addingTimeInterval(86400),
                                       viewer: zone, fallback: language)
            let referenceDate = try XCTUnwrap(value.referenceDate)
            XCTAssertTrue(value.entry.isCurrent(at: referenceDate))
            XCTAssertEqual(value.language, language)
            XCTAssertEqual(value.entry.header?.name, language == .chinese ? "示例" : "Sample")
            XCTAssertNil(value.entry.header?.publication)
            guard case .ready(let agenda) = value.entry.state,
                  case .event(let next) = agenda.upcoming else {
                return XCTFail("Gallery should show both current and upcoming events")
            }
            XCTAssertEqual(agenda.current?.title, language == .chinese ? "绘画课" : "Art class")
            XCTAssertEqual(agenda.remainingMinutes(at: referenceDate), 30)
            XCTAssertEqual(next.title, language == .chinese ? "午餐" : "Lunch")
        }
    }

    func testNonGallerySnapshotStaysNeutralIncludingVoiceOver() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = AgendaWidgetEntry.snapshot(isPreview: false, at: now)
        for language in AppLanguage.allCases {
            let value = snapshot.resolve(in: unexpectedRead(), renderedAt: now, viewer: .current, fallback: language)
            XCTAssertNil(value.referenceDate)
            XCTAssertNil(value.entry.header)
            XCTAssertEqual(value.entry.state, .unavailable(.waiting))
            for previous in [true, false] {
                let summary = value.entry.spokenSummary(at: now, language: language, includePrevious: previous)
                XCTAssertEqual(summary, ShareCalStrings(language: language).agendaWaiting)
            }
        }
    }
}

final class DayTimelineLayoutPolicyTests: XCTestCase {
    func testProvidesTwentyFourAlignedHourMarks() {
        let marks = DayTimelineLayoutPolicy.hourMarks(hourHeight: 60)

        XCTAssertEqual(marks.count, 24)
        XCTAssertEqual(marks.first?.hour, 0)
        XCTAssertEqual(marks.first?.y, 0)
        XCTAssertEqual(marks.last?.hour, 23)
        XCTAssertEqual(marks.last?.y, 23 * 60)
        XCTAssertEqual(DayTimelineLayoutPolicy.dayHeight(hourHeight: 60), 24 * 60)
    }

    func testPositionsEventByMinutesSinceStartOfDay() throws {
        let calendar = Calendar(identifier: .gregorian)
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 7)))
        let start = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 30, second: 0, of: dayStart))
        let end = try XCTUnwrap(calendar.date(bySettingHour: 10, minute: 45, second: 0, of: dayStart))

        let frame = DayTimelineLayoutPolicy.eventFrame(
            startDate: start,
            endDate: end,
            dayStart: dayStart,
            hourHeight: 48
        )

        XCTAssertEqual(frame.y, 9.5 * 48, accuracy: 0.001)
        XCTAssertEqual(frame.height, 1.25 * 48, accuracy: 0.001)
    }

    func testClampsEventFrameToVisibleDay() throws {
        let calendar = Calendar(identifier: .gregorian)
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 7)))
        let start = dayStart.addingTimeInterval(-30 * 60)
        let end = dayStart.addingTimeInterval(90 * 60)

        let frame = DayTimelineLayoutPolicy.eventFrame(
            startDate: start,
            endDate: end,
            dayStart: dayStart,
            hourHeight: 60
        )

        XCTAssertEqual(frame.y, 0, accuracy: 0.001)
        XCTAssertEqual(frame.height, 90, accuracy: 0.001)
    }
}

final class DayTimelineBlockHeightTests: XCTestCase {
    func testShortEventBlockEndsWhereTheEventEnds() throws {
        // 14:55–15:26 at 60 pt/hour: the block must end before a 15:27 now line.
        let calendar = Calendar(identifier: .gregorian)
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 29)))
        let start = try XCTUnwrap(calendar.date(bySettingHour: 14, minute: 55, second: 0, of: dayStart))
        let end = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 26, second: 0, of: dayStart))
        let now = try XCTUnwrap(calendar.date(bySettingHour: 15, minute: 27, second: 0, of: dayStart))

        let frame = DayTimelineLayoutPolicy.eventFrame(startDate: start, endDate: end, dayStart: dayStart, hourHeight: 60, calendar: calendar)
        let height = DayTimelineLayoutPolicy.blockHeight(frameHeight: frame.height, availableHeight: 24 * 60)
        let nowY = try XCTUnwrap(DayTimelineNowIndicatorPolicy.indicator(now: now, dayStart: dayStart, hourHeight: 60, calendar: calendar)).y

        XCTAssertEqual(height, 31, accuracy: 0.001)
        XCTAssertLessThan(frame.y + height, nowY)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: height), .compact)
    }

    func testVeryShortEventKeepsOneLineOfHeight() {
        XCTAssertEqual(DayTimelineLayoutPolicy.blockHeight(frameHeight: 15, availableHeight: 1440), DayTimelineLayoutPolicy.minimumBlockHeight)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockHeight(frameHeight: 15, availableHeight: 10), 10)
    }

    func testBlockStyleFollowsHeight() {
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: 90), .regular)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: 44), .regular)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: 43), .compact)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: 30), .compact)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: 29), .singleLine)
        XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: 15), .singleLine)
    }
}

final class DayTimelineNowIndicatorPolicyTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    func testPositionsLineByMinutesSinceStartOfDayWhenViewingToday() throws {
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 20)))
        let now = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 30, second: 0, of: dayStart))

        let indicator = try XCTUnwrap(
            DayTimelineNowIndicatorPolicy.indicator(now: now, dayStart: dayStart, hourHeight: 48, calendar: calendar)
        )

        XCTAssertEqual(indicator.y, 9.5 * 48, accuracy: 0.001)
        XCTAssertEqual(indicator.date, now)
    }

    func testHidesWhenViewingADifferentDay() throws {
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 20)))
        let nowYesterday = dayStart.addingTimeInterval(-60)
        let nowTomorrow = dayStart.addingTimeInterval(24 * 60 * 60 + 60)

        XCTAssertNil(DayTimelineNowIndicatorPolicy.indicator(now: nowYesterday, dayStart: dayStart, hourHeight: 58, calendar: calendar))
        XCTAssertNil(DayTimelineNowIndicatorPolicy.indicator(now: nowTomorrow, dayStart: dayStart, hourHeight: 58, calendar: calendar))
    }

    func testKeepsLineWithinTheDayAtBoundaries() throws {
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 20)))
        let dayHeight = DayTimelineLayoutPolicy.dayHeight(hourHeight: 58)

        let atMidnight = try XCTUnwrap(
            DayTimelineNowIndicatorPolicy.indicator(now: dayStart, dayStart: dayStart, hourHeight: 58, calendar: calendar)
        )
        XCTAssertEqual(atMidnight.y, 0, accuracy: 0.001)

        let lastMinute = dayStart.addingTimeInterval(24 * 60 * 60 - 60)
        let nearEnd = try XCTUnwrap(
            DayTimelineNowIndicatorPolicy.indicator(now: lastMinute, dayStart: dayStart, hourHeight: 58, calendar: calendar)
        )
        XCTAssertLessThanOrEqual(nearEnd.y, dayHeight)
        XCTAssertGreaterThan(nearEnd.y, 0)
    }
}

final class DayTimelineJointLayoutPolicyTests: XCTestCase {
    func testAssignsOverlappingJointEventsToSeparateColumns() {
        let first = jointEvent(
            id: "first",
            startDate: Date(timeIntervalSince1970: 10_000),
            endDate: Date(timeIntervalSince1970: 12_000)
        )
        let second = jointEvent(
            id: "second",
            startDate: Date(timeIntervalSince1970: 11_000),
            endDate: Date(timeIntervalSince1970: 13_000)
        )
        let third = jointEvent(
            id: "third",
            startDate: Date(timeIntervalSince1970: 13_000),
            endDate: Date(timeIntervalSince1970: 14_000)
        )

        let placements = DayTimelineJointLayoutPolicy.placements(for: [first, second, third])

        XCTAssertEqual(placements["first"], DayTimelineJointPlacement(columnIndex: 0, columnCount: 2))
        XCTAssertEqual(placements["second"], DayTimelineJointPlacement(columnIndex: 1, columnCount: 2))
        XCTAssertEqual(placements["third"], DayTimelineJointPlacement(columnIndex: 0, columnCount: 1))
    }

    private func jointEvent(id: String, startDate: Date, endDate: Date) -> JointScheduleEvent {
        JointScheduleEvent(
            id: id,
            title: id,
            startDate: startDate,
            endDate: endDate,
            isAllDay: false,
            location: nil,
            notes: nil
        )
    }
}

final class DayTimelineAllDayPolicyTests: XCTestCase {
    func testOrdersByStartThenLongestThenID() {
        func event(_ id: String, _ start: TimeInterval, _ end: TimeInterval) -> JointScheduleEvent {
            JointScheduleEvent(
                id: id,
                title: id,
                startDate: Date(timeIntervalSince1970: start),
                endDate: Date(timeIntervalSince1970: end),
                isAllDay: true,
                location: nil,
                notes: nil
            )
        }

        let ordered = DayTimelineAllDayPolicy.ordered(
            [event("b", 100, 200), event("late", 200, 900), event("a", 100, 200), event("trip", 100, 300), event("early", 0, 200)],
            start: \.startDate,
            end: \.endDate
        )

        XCTAssertEqual(ordered.map(\.id), ["early", "trip", "a", "b", "late"])
    }

    func testJointEventsStackAboveTheTallerLane() {
        XCTAssertEqual(DayTimelineAllDayPolicy.rowCount(joint: 0, mine: 0, partner: 0), 0)
        XCTAssertEqual(DayTimelineAllDayPolicy.rowCount(joint: 1, mine: 0, partner: 0), 1)
        XCTAssertEqual(DayTimelineAllDayPolicy.rowCount(joint: 1, mine: 1, partner: 2), 3)
    }

    func testHeightFitsUpToTheLimitThenStopsGrowing() {
        func height(_ rows: Int) -> CGFloat {
            DayTimelineAllDayPolicy.visibleHeight(rowCount: rows, rowHeight: 26, spacing: 4)
        }

        XCTAssertEqual(height(0), 0)
        XCTAssertEqual(height(1), 26)
        XCTAssertEqual(height(3), 86)
        XCTAssertEqual(height(4), 103)
        XCTAssertEqual(height(9), height(4))
    }
}

final class DayTimelineScrollTargetPolicyTests: XCTestCase {
    func testTargetsEventStartTimeInsteadOfOffsetLayoutOrigin() throws {
        let calendar = Calendar(identifier: .gregorian)
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 7)))
        let startDate = dayStart.addingTimeInterval(15 * 60 * 60)
        let event = JointScheduleEvent(
            id: "invite-1",
            title: "Dinner",
            startDate: startDate,
            endDate: startDate.addingTimeInterval(60 * 60),
            isAllDay: false,
            location: nil,
            notes: nil
        )

        let targetY = DayTimelineScrollTargetPolicy.targetY(
            for: event,
            dayStart: dayStart,
            hourHeight: 58,
            calendar: calendar
        )

        XCTAssertEqual(targetY, 870, accuracy: 0.001)
    }

    func testOpensAtNowThenAtTheFirstEventThenAtTheDefaultMorningHour() throws {
        let calendar = Calendar(identifier: .gregorian)
        let dayStart = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 7)))
        let otherDay = dayStart.addingTimeInterval(3 * 24 * 60 * 60)
        func hour(_ value: Double) -> Date { dayStart.addingTimeInterval(value * 60 * 60) }
        // 58 pt an hour on purpose: at 60 pt, points and minutes are the same number.
        let rows: [(label: String, now: Date, starts: [Date], expected: CGFloat)] = [
            ("today: 20:15 minus the 30-minute lead = 19:45", hour(20.25), [hour(9)], 1145.5),
            ("another day: the first event, 13:00, minus the lead = 12:30", otherDay, [hour(15), hour(13)], 725),
            ("an event in the first half hour is clamped to the top", otherDay, [hour(1.0 / 6)], 0),
            ("another day without events: 08:00", otherDay, [], 464),
        ]

        for row in rows {
            XCTAssertEqual(
                DayTimelineScrollTargetPolicy.initialTargetY(
                    now: row.now,
                    dayStart: dayStart,
                    eventStartDates: row.starts,
                    hourHeight: 58,
                    calendar: calendar
                ),
                row.expected,
                accuracy: 0.001,
                row.label
            )
        }
    }
}

final class DayTimelineOverlapPolicyTests: XCTestCase {
    private func span(_ id: String, _ start: TimeInterval, _ end: TimeInterval) -> DayTimelineTimedSpan {
        DayTimelineTimedSpan(
            id: id,
            startDate: Date(timeIntervalSince1970: start),
            endDate: Date(timeIntervalSince1970: end)
        )
    }

    func testJointBlockYieldsOnlyTheLaneWithAnOverlappingEvent() {
        let dinner = span("dinner", 19_000, 21_000)
        let partnerCall = span("call", 19_500, 20_000)
        let myMorning = span("gym", 8_000, 9_000)

        let spans = DayTimelineOverlapPolicy.jointSpans(
            jointEvents: [dinner],
            myEvents: [myMorning],
            partnerEvents: [partnerCall]
        )

        XCTAssertEqual(spans["dinner"], DayTimelineJointSpan(yieldsMyLane: false, yieldsPartnerLane: true))
    }

    func testJointBlockKeepsFullWidthWhenLaneEventsOnlyTouchItsEdges() {
        let dinner = span("dinner", 19_000, 21_000)

        let spans = DayTimelineOverlapPolicy.jointSpans(
            jointEvents: [dinner],
            myEvents: [span("before", 18_000, 19_000)],
            partnerEvents: [span("after", 21_000, 22_000)]
        )

        XCTAssertEqual(spans["dinner"], .full)
    }

    func testOnlyLaneEventsOverlappingAJointBlockAreNarrowed() {
        let narrowed = DayTimelineOverlapPolicy.narrowedLaneEventIDs(
            laneEvents: [span("call", 19_500, 20_000), span("gym", 8_000, 9_000)],
            jointEvents: [span("dinner", 19_000, 21_000)]
        )

        XCTAssertEqual(narrowed, ["call"])
    }
}

final class CalendarDateNavigationPolicyTests: XCTestCase {
    func testMovesByDayOrWeekAndBuildsStripAroundSelectedDate() throws {
        let calendar = Calendar(identifier: .gregorian)
        let selected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 7)))

        XCTAssertEqual(
            CalendarDateNavigationPolicy.date(afterMoving: selected, mode: .day, direction: .previous, calendar: calendar),
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 6)))
        )
        XCTAssertEqual(
            CalendarDateNavigationPolicy.date(afterMoving: selected, mode: .week, direction: .next, calendar: calendar),
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 14)))
        )
    }

    func testSelectingDateFromHierarchySwitchesToDayMode() throws {
        let calendar = Calendar(identifier: .gregorian)
        let selected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 8, day: 15)))

        let result = CalendarDateNavigationPolicy.selectionResult(for: selected)

        XCTAssertEqual(result.selectedDate, selected)
        XCTAssertEqual(result.mode, .day)
    }

    func testBuildsCompactDayAndWeekTitles() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let locale = Locale(identifier: "en_US_POSIX")
        let selected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 9, day: 25)))

        let dayTitle = CalendarDateNavigationPolicy.compactTitle(
            for: selected,
            mode: .day,
            calendar: calendar,
            locale: locale
        )
        let weekTitle = CalendarDateNavigationPolicy.compactTitle(
            for: selected,
            mode: .week,
            calendar: calendar,
            locale: locale
        )

        XCTAssertEqual(dayTitle, "Sep 25")
        XCTAssertEqual(weekTitle, "Sep 21-27")
    }

    func testDayTextIsTheBareNumberInTheCalendarsZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "zh_CN")
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        // 1:30 on the 30th in Shanghai is still the 29th in New York.
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 1, minute: 30)))
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))

        XCTAssertEqual(CalendarDateNavigationPolicy.dayText(for: date, calendar: calendar), "30")
        XCTAssertEqual(CalendarDateNavigationPolicy.dayText(for: date, calendar: calendar.inZone(newYork)), "29")
    }
}

final class CalendarSwipeNavigationPolicyTests: XCTestCase {
    func testLeftSwipeMovesToNextAndRightSwipeMovesToPrevious() {
        XCTAssertEqual(
            CalendarSwipeNavigationPolicy.direction(horizontalTranslation: -80, verticalTranslation: 10),
            .next
        )
        XCTAssertEqual(
            CalendarSwipeNavigationPolicy.direction(horizontalTranslation: 80, verticalTranslation: -10),
            .previous
        )
    }

    func testMostlyVerticalDragDoesNotNavigate() {
        XCTAssertNil(
            CalendarSwipeNavigationPolicy.direction(horizontalTranslation: -60, verticalTranslation: 50)
        )
    }

    func testDragShorterThanMinimumDistanceDoesNotNavigate() {
        XCTAssertNil(
            CalendarSwipeNavigationPolicy.direction(horizontalTranslation: -30, verticalTranslation: 0)
        )
    }
}

final class HierarchicalDatePickerPolicyTests: XCTestCase {
    func testMonthGridIncludesLeadingAndTrailingDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 1
        let month = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)))

        let days = HierarchicalDatePickerPolicy.monthGrid(containing: month, calendar: calendar)

        XCTAssertEqual(days.count, 42)
        XCTAssertEqual(days.first?.date, try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 31))))
        XCTAssertEqual(days.first { $0.isInDisplayedMonth }?.date, try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))))
    }

    func testMonthAndYearSelectionNavigateWithoutProducingDate() throws {
        let calendar = Calendar(identifier: .gregorian)
        let visibleMonth = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15)))
        let selectedYear = try XCTUnwrap(calendar.date(from: DateComponents(year: 2030, month: 1, day: 1)))
        let selectedMonth = try XCTUnwrap(calendar.date(from: DateComponents(year: 2030, month: 11, day: 1)))

        let yearNavigation = HierarchicalDatePickerPolicy.selectYear(selectedYear, calendar: calendar)
        let monthNavigation = HierarchicalDatePickerPolicy.selectMonth(selectedMonth, calendar: calendar)
        let days = HierarchicalDatePickerPolicy.months(inYearContaining: visibleMonth, calendar: calendar)

        XCTAssertEqual(yearNavigation.level, .months)
        XCTAssertEqual(calendar.component(.year, from: yearNavigation.visibleMonth), 2030)
        XCTAssertNil(yearNavigation.selectedDate)
        XCTAssertEqual(monthNavigation.level, .month)
        XCTAssertEqual(calendar.component(.month, from: monthNavigation.visibleMonth), 11)
        XCTAssertNil(monthNavigation.selectedDate)
        XCTAssertEqual(days.count, 12)
    }
}

final class CalendarPagePolicyTests: XCTestCase {
    private let day = DateInterval(start: Date(timeIntervalSince1970: 100_000), duration: 86_400)

    private func includes(_ start: TimeInterval, _ end: TimeInterval,
                          allDay: Bool = false, mode: CalendarMode = .day) -> Bool {
        CalendarPagePolicy.includesSharedEvent(
            start: day.start.addingTimeInterval(start), end: day.start.addingTimeInterval(end),
            isAllDay: allDay, in: day, mode: mode
        )
    }

    func testTimedContinuationAndSpanningEventStayVisible() {
        XCTAssertTrue(includes(-3600, 1800))
        XCTAssertTrue(includes(-3600, 90_000))
        XCTAssertTrue(includes(0, 900))
    }

    func testTouchingThePageDoesNotCreateAPhantomBlock() {
        XCTAssertFalse(includes(-3600, 0))
        XCTAssertFalse(includes(86_400, 87_300))
        XCTAssertTrue(includes(0, 0))
        XCTAssertFalse(includes(86_400, 86_400))
    }

    func testWeekKeepsTimedEventsOnTheirStartPage() {
        XCTAssertFalse(includes(-3600, 1800, mode: .week))
        XCTAssertTrue(includes(0, 1800, mode: .week))
        XCTAssertFalse(includes(86_400, 87_300, mode: .week))
    }

    func testAllDayEventIsOnEveryDayItCoversAndNoOther() {
        // EventKit ends an all-day event at 23:59:59; a midnight end must behave the same.
        for lastSecond in [TimeInterval(-1), 0] {
            for mode in [CalendarMode.day, .week] {
                XCTAssertTrue(includes(0, 86_400 + lastSecond, allDay: true, mode: mode))
                XCTAssertTrue(includes(-86_400, 86_400 + lastSecond, allDay: true, mode: mode))
                XCTAssertTrue(includes(-86_400, 172_800 + lastSecond, allDay: true, mode: mode))
                XCTAssertFalse(includes(86_400, 172_800 + lastSecond, allDay: true, mode: mode))
                XCTAssertFalse(includes(-86_400, lastSecond, allDay: true, mode: mode))
            }
        }
    }

    func testPageUsesActualSpringAndAutumnBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        for (month, date, hours) in [(3, 29, 23), (10, 25, 25)] {
            let selected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: date)))
            let page = try XCTUnwrap(calendar.dateInterval(of: .day, for: selected))
            XCTAssertEqual(page.duration, TimeInterval(hours * 3600))
            XCTAssertTrue(CalendarPagePolicy.includesSharedEvent(
                start: page.end.addingTimeInterval(-60), end: page.end.addingTimeInterval(60),
                isAllDay: false, in: page, mode: .day
            ))
            XCTAssertFalse(CalendarPagePolicy.includesSharedEvent(
                start: page.end, end: page.end.addingTimeInterval(60),
                isAllDay: false, in: page, mode: .day
            ))
        }
    }
}

final class WeekAgendaPolicyTests: XCTestCase {
    func testBuildsSevenDayAgendaAndSortsMixedItemsByTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let selected = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 10)))
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 8)))
        let myEvent = eventMirror(
            id: "me-late",
            ownerMemberID: "me",
            title: "Late",
            startDate: monday.addingTimeInterval(15 * 60 * 60),
            endDate: monday.addingTimeInterval(16 * 60 * 60)
        )
        let partnerEvent = eventMirror(
            id: "partner-early",
            ownerMemberID: "partner",
            title: "Early",
            startDate: monday.addingTimeInterval(9 * 60 * 60),
            endDate: monday.addingTimeInterval(10 * 60 * 60)
        )
        let jointEvent = JointScheduleEvent(
            id: "joint-mid",
            title: "Together",
            startDate: monday.addingTimeInterval(12 * 60 * 60),
            endDate: monday.addingTimeInterval(13 * 60 * 60),
            isAllDay: false,
            location: nil,
            notes: nil
        )

        let days = WeekAgendaPolicy.days(
            containing: selected,
            mirrors: [myEvent, partnerEvent],
            jointEvents: [jointEvent],
            currentMemberID: "me",
            calendar: calendar
        )

        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days[0].date, monday)
        XCTAssertEqual(days[0].items.map(\.title), ["Early", "Together", "Late"])
        XCTAssertEqual(days[0].items.map(\.kind), [.partner, .joint, .currentMember])
    }

    func testWeekListsAllDayEventsOnTheDaysTheyCover() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let monday = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 8)))
        func date(_ dayOffset: Int, _ seconds: TimeInterval = 0) throws -> Date {
            try XCTUnwrap(calendar.date(byAdding: .day, value: dayOffset, to: monday)).addingTimeInterval(seconds)
        }
        func allDay(_ title: String, from first: Int, through last: Int) throws -> EventMirror {
            eventMirror(
                id: title, ownerMemberID: "partner", title: title,
                startDate: try date(first), endDate: try date(last + 1, -1), isAllDay: true
            )
        }
        let midnight = eventMirror(
            id: "midnight", ownerMemberID: "partner", title: "Midnight",
            startDate: try date(5), endDate: try date(5, 1800)
        )
        let joint = JointScheduleEvent(
            id: "joint", title: "Anniversary", startDate: try date(6), endDate: try date(7, -1),
            isAllDay: true, location: nil, notes: nil
        )

        let days = WeekAgendaPolicy.days(
            containing: monday,
            mirrors: [
                try allDay("Trip", from: -1, through: 1),
                try allDay("Leave", from: 3, through: 3),
                midnight
            ],
            jointEvents: [joint],
            currentMemberID: "me",
            calendar: calendar
        )

        XCTAssertEqual(
            days.map { $0.items.map(\.title) },
            [["Trip"], ["Trip"], [], ["Leave"], [], ["Midnight"], ["Anniversary"]]
        )
    }

    private func eventMirror(
        id: String,
        ownerMemberID: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false
    ) -> EventMirror {
        EventMirror(
            id: id,
            ownerMemberID: ownerMemberID,
            mirrorKey: id,
            sourceCalendarID: "sharecal",
            sourceCalendarTitle: "ShareCal",
            occurrenceStartDate: startDate,
            startDate: startDate,
            endDate: endDate,
            isAllDay: isAllDay,
            timeZoneIdentifier: "Asia/Singapore",
            title: title,
            location: nil,
            notes: nil,
            urlString: nil,
            calendarColorHex: "#FF2D55",
            visibilityRawValue: EventVisibility.fullDetails.rawValue,
            deletedAt: nil,
            cloudKitRecordName: id
        )
    }
}

final class EventTimeRangeTextPolicyTests: XCTestCase {
    func testAllDayUsesLocalizedLabelAndTimedEventsShowStartEnd() {
        let strings = ShareCalStrings(language: .english)
        let start = Date(timeIntervalSince1970: 1_000)
        let end = Date(timeIntervalSince1970: 4_600)

        XCTAssertEqual(
            EventTimeRangeTextPolicy.text(startDate: start, endDate: end, isAllDay: true, strings: strings),
            strings.allDay
        )
        XCTAssertEqual(
            EventTimeRangeTextPolicy.text(startDate: start, endDate: end, isAllDay: false, strings: strings),
            "\(start.formatted(date: .omitted, time: .shortened)) - \(end.formatted(date: .omitted, time: .shortened))"
        )
    }

    func testTimesFollowTheZoneTheyAreShownIn() {
        let strings = ShareCalStrings(language: .english)
        let event = JointScheduleEvent(
            id: "joint", title: "Dinner",
            startDate: Date(timeIntervalSince1970: 1_798_565_400), endDate: Date(timeIntervalSince1970: 1_798_569_000),
            isAllDay: false, location: nil, notes: nil
        )
        func shown(_ zone: String) -> String {
            EventTimeRangeTextPolicy.text(for: event, strings: strings, timeZone: TimeZone(identifier: zone)!)
        }
        func expected(_ zone: String) -> String {
            var style = Date.FormatStyle(date: .omitted, time: .shortened)
            style.timeZone = TimeZone(identifier: zone)!
            return "\(event.startDate.formatted(style)) - \(event.endDate.formatted(style))"
        }
        XCTAssertEqual(shown("Asia/Shanghai"), expected("Asia/Shanghai"))
        XCTAssertEqual(shown("America/New_York"), expected("America/New_York"))
        XCTAssertNotEqual(shown("Asia/Shanghai"), shown("America/New_York"))
        XCTAssertNotEqual(
            strings.shortTimeText(event.startDate, timeZone: TimeZone(identifier: "Asia/Shanghai")!),
            strings.shortTimeText(event.startDate, timeZone: TimeZone(identifier: "America/New_York")!)
        )
    }
}

final class DateFormatterCacheTests: XCTestCase {
    func testReusesFormatterForSameConfigurationAndSeparatesDifferentOnes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let english = Locale(identifier: "en_US")
        let chinese = Locale(identifier: "zh_Hans")

        let first = DateFormatterCache.formatter(template: "MMM d", locale: english, calendar: calendar)
        let second = DateFormatterCache.formatter(template: "MMM d", locale: english, calendar: calendar)
        let other = DateFormatterCache.formatter(template: "MMM d", locale: chinese, calendar: calendar)
        let fixed = DateFormatterCache.formatter(dateFormat: "yyyy年M月d日", locale: chinese, calendar: calendar)

        XCTAssertTrue(first === second)
        XCTAssertFalse(first === other)
        XCTAssertEqual(first.timeZone.identifier, "Asia/Shanghai")
        XCTAssertEqual(fixed.string(from: Date(timeIntervalSince1970: 0)), "1970年1月1日")
    }
}

final class ReadableContentWidthPolicyTests: XCTestCase {
    func testPhoneWidthsGetNoExtraInset() {
        // iPhone 17, Pro Max, the iPhone Duo's cover and its inner screen in portrait.
        for width in [402.0, 440.0, 466.0, 640.0] {
            XCTAssertEqual(ReadableContentWidthPolicy.extraHorizontalInset(containerWidth: width), 0, "width \(width)")
        }
    }

    func testWideContainerCentersContentAtMaxWidth() {
        // The unfolded iPhone Duo in landscape: 951pt wide.
        let inset = ReadableContentWidthPolicy.extraHorizontalInset(containerWidth: 951)
        XCTAssertEqual(inset, 155.5)
        XCTAssertEqual(951 - 2 * inset, ReadableContentWidthPolicy.maxContentWidth)
    }

    func testUnmeasuredContainerGetsNoInset() {
        XCTAssertEqual(ReadableContentWidthPolicy.extraHorizontalInset(containerWidth: 0), 0)
    }
}

final class ZonedDayTimelineTests: XCTestCase {
    private func date(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    private func zone(_ id: String) throws -> TimeZone {
        try XCTUnwrap(TimeZone(identifier: id))
    }

    private func day(
        _ instant: String, viewer: String = "Europe/London", partner: String = "Asia/Shanghai"
    ) throws -> ZonedDayTimeline {
        try XCTUnwrap(ZonedDayTimeline(
            containing: date(instant), viewer: zone(viewer), partner: zone(partner)
        ))
    }

    func testSameAppointmentInWinterAndSummer() throws {
        for (instant, hour) in [("2026-01-12T01:45:00Z", 1), ("2026-07-13T01:45:00Z", 2)] {
            let page = try day(instant)
            let time = try page.reading(at: date(instant))
            XCTAssertEqual(time.viewer.hour, hour)
            XCTAssertEqual(time.viewer.minute, 45)
            XCTAssertEqual(time.partner.hour, 9)
            XCTAssertEqual(time.partner.minute, 45)
            XCTAssertEqual(time.elapsed, Double(hour * 3600 + 2700))
        }
    }

    func testSpringDayHasNoPhantomHour() throws {
        let page = try day("2026-03-29T12:00:00Z")
        XCTAssertEqual(page.duration, 23 * 3600)
        XCTAssertEqual(page.marks.count, 23)
        XCTAssertEqual(page.marks.map(\.viewer.hour), [0] + Array(2...23))
        let jump = try XCTUnwrap(page.marks.first { $0.viewer.change == .forward })
        XCTAssertEqual(jump.viewer.hour, 2)
        XCTAssertEqual(jump.partner.hour, 9)
        XCTAssertNil(jump.partner.change)
        XCTAssertEqual(jump.elapsed, 3600)
        let from = try date("2026-03-29T00:30:00Z")
        let to = try date("2026-03-29T01:30:00Z")
        let span = try XCTUnwrap(page.visibleInterval(from: from, to: to))
        XCTAssertEqual(span.upperBound.timeIntervalSince(span.lowerBound), 3600)
        XCTAssertFalse(span.contains(to))
    }

    func testRepeatedHourHasTwoDistinctPositionsAndOnlyOneRollbackLabel() throws {
        let page = try day("2026-10-25T12:00:00Z")
        XCTAssertEqual(page.duration, 25 * 3600)
        XCTAssertEqual(page.marks.count, 25)
        let repeated = page.marks.filter { $0.viewer.hour == 1 }
        XCTAssertEqual(repeated.map(\.viewer.change), [nil, .backward])
        XCTAssertEqual(repeated.map(\.partner.hour), [8, 9])
        XCTAssertEqual(Set(page.marks.map(\.instant)).count, 25)
        let first = try page.reading(at: date("2026-10-25T00:30:00Z"))
        let second = try page.reading(at: date("2026-10-25T01:30:00Z"))
        XCTAssertEqual(first.viewer.hour, second.viewer.hour)
        XCTAssertEqual(second.elapsed - first.elapsed, 3600)
        XCTAssertEqual(try page.position(of: date("2026-10-25T23:45:00Z")), 24.75 * 3600)
    }

    func testPartnerChangeDoesNotStretchViewerDay() throws {
        for (instant, change) in [("2026-03-29T12:00:00Z", ZonedDayTimeline.Change.forward),
                                  ("2026-10-25T12:00:00Z", .backward)] {
            let page = try day(instant, viewer: "Asia/Shanghai", partner: "Europe/London")
            XCTAssertEqual(page.duration, 24 * 3600)
            XCTAssertEqual(page.marks.compactMap(\.partner.change), [change])
            XCTAssertEqual(page.marks.filter { $0.partner.change != nil }.map(\.viewer.hour), [9])
            XCTAssertTrue(page.marks.compactMap(\.viewer.change).isEmpty)
        }
    }

    func testWholeDayDeterminesWhetherToMergeScales() throws {
        for (monthDay, merge) in [("01-12", true), ("03-29", false), ("07-13", false),
                                  ("10-25", false), ("12-16", true)] {
            let page = try day("2026-\(monthDay)T12:00:00Z", partner: "Atlantic/Reykjavik")
            XCTAssertEqual(page.sharesScale, merge)
        }
        XCTAssertTrue(try day("2026-10-25T12:00:00Z", partner: "Europe/London").sharesScale)
    }

    func testHalfHourAndQuarterHourOffsetsKeepExactMidnightPosition() throws {
        let instant = "2026-01-13T12:00:00Z"
        let east = try day(instant, partner: "Asia/Kolkata")
        let mark = try XCTUnwrap(east.marks.first { $0.viewer.hour == 14 })
        XCTAssertEqual(mark.partner.hour, 19)
        XCTAssertEqual(mark.partner.minute, 30)
        XCTAssertEqual(east.partnerDayChanges, [try date("2026-01-13T18:30:00Z")])
        let west = try day(instant, viewer: "Asia/Kolkata", partner: "Europe/London")
        let reverse = try XCTUnwrap(west.marks.first { $0.viewer.hour == 20 })
        XCTAssertEqual(reverse.partner.hour, 14)
        XCTAssertEqual(reverse.partner.minute, 30)
        XCTAssertEqual(west.partnerDayChanges, [west.start.addingTimeInterval(5.5 * 3600)])
        let nepal = try day(instant, partner: "Asia/Kathmandu")
        XCTAssertEqual(nepal.marks.first?.partner.minute, 45)
        XCTAssertEqual(nepal.partnerDayChanges, [try date("2026-01-13T18:15:00Z")])
    }

    func testOvernightClipsOnlyForViewerAndExcludesTouchingEdges() throws {
        let from = try date("2026-12-16T15:30:00Z")
        let to = try date("2026-12-16T16:30:00Z")
        let london = try day("2026-12-16T12:00:00Z")
        XCTAssertEqual(london.visibleInterval(from: from, to: to), from..<to)
        let first = try day("2026-12-16T15:30:00Z", viewer: "Asia/Shanghai", partner: "Europe/London")
        let next = try day("2026-12-16T16:30:00Z", viewer: "Asia/Shanghai", partner: "Europe/London")
        XCTAssertEqual(first.visibleInterval(from: from, to: to), from..<first.end)
        XCTAssertEqual(next.visibleInterval(from: from, to: to), next.start..<to)
        XCTAssertNil(next.visibleInterval(from: from, to: first.end))
        XCTAssertNil(first.visibleInterval(from: next.start, to: to))
        XCTAssertNil(first.visibleInterval(from: to, to: from))
        XCTAssertNil(first.position(of: first.end))
        XCTAssertEqual(next.position(of: first.end), 0)
    }

    func testChangingViewerZonePreservesTheSameInstant() throws {
        let iso = "2026-01-13T12:00:00Z"
        for (zoneID, hour) in [("Europe/London", 12), ("Europe/Paris", 13), ("Europe/London", 12)] {
            let value = try day(iso, viewer: zoneID).reading(at: date(iso))
            XCTAssertEqual(value.viewer.hour, hour)
            XCTAssertEqual(value.partner.hour, 20)
        }
    }

    func testSevenLocalDaysAreNotAlways168Hours() throws {
        for (instant, hours) in [("2026-03-23T19:45:00Z", 167), ("2026-10-19T19:45:00Z", 169)] {
            let week = try XCTUnwrap(ZonedDayTimeline.days(
                startingWith: date(instant), count: 7, in: zone("Europe/London")
            ))
            XCTAssertEqual(week.upperBound.timeIntervalSince(week.lowerBound), Double(hours * 3600))
            XCTAssertTrue(week.contains(week.upperBound.addingTimeInterval(-1)))
            XCTAssertFalse(week.contains(week.upperBound))
        }
    }

    func testHalfHourTransitionKeepsTicksOnLocalWholeHours() throws {
        let page = try day("2026-10-04T00:00:00Z", viewer: "Australia/Lord_Howe", partner: "UTC")
        XCTAssertEqual(page.duration, 23.5 * 3600)
        XCTAssertTrue(page.marks.allSatisfy { $0.viewer.minute == 0 })
        let after = try XCTUnwrap(page.marks.first { $0.viewer.change == .forward })
        XCTAssertEqual(after.viewer.hour, 3)
        XCTAssertEqual(after.elapsed, 2.5 * 3600)
    }

    func testPartnerJumpAfterLastMarkAppearsOnNextPageOnly() throws {
        // Shanghai 23:30 is a half-hour jump on Lord Howe. The next grid line
        // belongs to the next viewer day.
        let today = try day("2026-10-03T08:00:00Z", viewer: "Asia/Shanghai", partner: "Australia/Lord_Howe")
        let tomorrow = try day("2026-10-04T08:00:00Z", viewer: "Asia/Shanghai", partner: "Australia/Lord_Howe")
        XCTAssertTrue(today.marks.compactMap(\.partner.change).isEmpty)
        XCTAssertEqual(tomorrow.marks.first?.partner.change, .forward)
        XCTAssertEqual(tomorrow.marks.compactMap(\.partner.change), [.forward])
    }

    func testFractionalRollbackKeepsTheFinalHalfHour() throws {
        let page = try day("2026-04-05T00:00:00Z", viewer: "Australia/Lord_Howe", partner: "UTC")
        XCTAssertEqual(page.duration, 24.5 * 3600)
        let after = try XCTUnwrap(page.marks.first { $0.viewer.change == .backward })
        XCTAssertEqual(after.viewer.hour, 2)
        XCTAssertEqual(after.elapsed, 2.5 * 3600)
        XCTAssertEqual(page.marks.last?.elapsed, 23.5 * 3600)
    }

    func testNextDayResetsToMidnightAfterMissingMidnight() throws {
        let page = try day("2018-11-04T12:00:00Z", viewer: "America/Sao_Paulo", partner: "UTC")
        XCTAssertEqual(page.start, try date("2018-11-04T03:00:00Z"))
        XCTAssertEqual(page.end, try date("2018-11-05T02:00:00Z"))
        XCTAssertEqual(page.marks.first?.viewer.hour, 1)
        XCTAssertEqual(page.marks.first?.viewer.change, .forward)
        XCTAssertNil(ZonedDayTimeline.days(startingWith: page.start, count: 0, in: try zone("UTC")))
    }
}

final class ZonedDayScaleTests: XCTestCase {
    private func instant(_ value: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: value))
    }

    private func scale(
        _ date: String = "2026-01-13T12:00:00Z",
        viewer: String = "Europe/London",
        partner: String = "Asia/Shanghai"
    ) throws -> DayTimelineScale {
        let zones = CalendarDisplayZones(
            viewer: try XCTUnwrap(TimeZone(identifier: viewer)),
            partner: try XCTUnwrap(TimeZone(identifier: partner)),
            viewerCity: viewer, partnerCity: partner
        )
        return try XCTUnwrap(DayTimelineScale(dayStart: instant(date), zones: zones, hourHeight: 60))
    }

    func testChangingOnlyTheCityKeepsTheNightBandAndEmptyPage() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let day = try instant("2026-01-13T00:00:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        for city in ["London", "Edinburgh"] {
            let zones = CalendarDisplayZones(viewer: zone, partner: zone, viewerCity: "London", partnerCity: city)
            XCTAssertEqual(zones.showsCities, city != "London")
            XCTAssertTrue(zones.usesOriginalDay(on: day, device: zone))
            for starts in [[], [day.addingTimeInterval(10 * 3600)]] {
                let startHour = DayTimelineCollapsePolicy.visibleStartHour(
                    eventStartDates: starts, dayStart: day, now: day.addingTimeInterval(-1),
                    isExpanded: false, calendar: calendar
                )
                XCTAssertEqual(startHour, 8)
            }
            for transition in ["2026-03-29T12:00:00Z", "2026-10-25T12:00:00Z"] {
                XCTAssertFalse(zones.usesOriginalDay(on: try instant(transition), device: zone))
            }
        }
        let winter = try scale(partner: "Atlantic/Reykjavik")
        XCTAssertFalse(winter.hasRightRail)
        XCTAssertTrue(winter.zones.usesOriginalDay(on: day, device: zone))
        // An hour apart in summer, and for part of the day the clocks change.
        for apart in ["2026-07-13T12:00:00Z", "2026-03-29T12:00:00Z", "2026-10-25T12:00:00Z"] {
            XCTAssertFalse(winter.zones.usesOriginalDay(on: try instant(apart), device: zone))
        }
        // The grid is drawn in device hours, so another viewer zone never uses it.
        XCTAssertFalse(winter.zones.usesOriginalDay(on: day, device: winter.zones.partner))
    }

    func testDifferentlyNamedZonesWithoutADifferenceKeepTheOriginalDayAllYear() throws {
        let device = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let zones = try scale(viewer: "Asia/Shanghai", partner: "Asia/Hong_Kong").zones
        for date in ["2026-01-13T12:00:00Z", "2026-07-13T12:00:00Z"] {
            XCTAssertTrue(zones.usesOriginalDay(on: try instant(date), device: device))
        }
        XCTAssertTrue(zones.showsCities)
    }

    func testMergedScaleAndCitiesAreIndependent() throws {
        let same = try scale(partner: "Europe/London")
        XCTAssertFalse(same.hasRightRail)
        XCTAssertFalse(same.zones.showsCities)
        let twoCities = CalendarDisplayZones(viewer: same.zones.viewer, partner: same.zones.viewer,
                                         viewerCity: "London", partnerCity: "Edinburgh")
        XCTAssertTrue(twoCities.showsCities)
        let winter = try scale(partner: "Atlantic/Reykjavik")
        XCTAssertTrue(winter.zones.showsCities)
        XCTAssertFalse(winter.hasRightRail)
        XCTAssertTrue(try scale("2026-10-25T12:00:00Z", partner: "Atlantic/Reykjavik").hasRightRail)
    }

    func testNowAndInitialScrollUseElapsedMinutesOnBothClockChanges() throws {
        for (stamp, hours, morning) in [("2026-03-29T12:00:00Z", 23, 7), ("2026-10-25T12:00:00Z", 25, 9)] {
            let page = try scale(stamp)
            let late = page.day.end.addingTimeInterval(-15 * 60)
            XCTAssertEqual(page.height, CGFloat(hours * 60))
            XCTAssertEqual(page.indicator(at: late)?.y, page.height - 15)
            XCTAssertNil(page.indicator(at: page.day.end))
            XCTAssertNil(page.indicator(at: page.day.start.addingTimeInterval(-1)))
            XCTAssertEqual(page.initialTarget(now: late, starts: []), page.height - 45)
            XCTAssertEqual(page.initialTarget(now: page.day.end, starts: [late]), page.height - 45)
            XCTAssertEqual(page.initialTarget(now: page.day.end, starts: []), CGFloat(morning * 60))
        }
    }

    func testPartnerMidnightBetweenTicksAndHintAfterScrolling() throws {
        let page = try scale(partner: "Asia/Kolkata")
        let midnight = try XCTUnwrap(page.midnights.first)
        XCTAssertEqual(page.y(midnight), 18.5 * 60)
        XCTAssertEqual(page.partnerDayDifference(midnight), 1)
        XCTAssertEqual(page.partnerDayDifference(midnight.addingTimeInterval(-1)), 0)
        let visible = CGRect(x: 0, y: 18 * 60, width: 390, height: 300)
        XCTAssertNil(page.dateHint(in: visible, now: page.day.end))
        let scrolled = visible.offsetBy(dx: 0, dy: 40)
        let hint = try XCTUnwrap(page.dateHint(in: scrolled, now: page.day.end))
        XCTAssertEqual(page.y(hint), 20 * 60)
        XCTAssertNotEqual(page.dateHint(in: scrolled, now: hint), hint)
        let reverse = try scale(viewer: "Asia/Kolkata", partner: "Europe/London")
        let early = try XCTUnwrap(reverse.dateHint(in: CGRect(x: 0, y: 1, width: 390, height: 160), now: reverse.day.end))
        XCTAssertEqual(reverse.partnerDayDifference(early), -1)
    }

    func testScrolledMidnightCaptionsDoNotRepeatTheDate() throws {
        let page = try scale()
        let midnight = try XCTUnwrap(page.midnights.first)
        let now = midnight.addingTimeInterval(20 * 60)
        let viewport = CGRect(x: 0, y: 961, width: 366, height: 479)
        XCTAssertEqual(page.y(midnight), 960)
        XCTAssertNil(page.dateHint(in: viewport, now: now))
        let later = viewport.offsetBy(dx: 0, dy: 100)
        let cue = try XCTUnwrap(page.dateHint(in: later, now: now))
        XCTAssertEqual(page.partnerDayDifference(cue), 1)
        XCTAssertNil(page.dateHint(in: viewport, now: now))
    }

    func testAzoresDateChangeAndJumpShareTheRailWithoutOverlapping() throws {
        let page = try scale("2026-03-29T01:20:00Z", viewer: "Asia/Shanghai", partner: "Atlantic/Azores")
        let edge = try XCTUnwrap(page.midnights.first)
        let mark = try XCTUnwrap(page.marks.first { $0.instant == edge })
        XCTAssertEqual(mark.partner.change, .forward)
        XCTAssertEqual(page.y(edge), 540)
        for minute in -60...60 {
            let chip = page.y(edge) + CGFloat(minute)
            let label = page.midnightLabel(at: edge, nowY: chip)
            let jump = page.changeLabelTop(at: edge, nowY: chip)
            if minute == 20 {
                // Opening scroll puts the top ten minutes before this boundary.
                XCTAssertGreaterThanOrEqual(label.dateY, jump + 13)
                XCTAssertEqual(label.weekdayY, label.dateY + 13)
                XCTAssertLessThanOrEqual(label.weekdayY + 13, page.y(edge) + 120)
            }
            let slots = [label.clockY..<(label.clockY + 14), label.dateY..<(label.dateY + 13),
                         label.weekdayY..<(label.weekdayY + 13), jump..<(jump + 13)]
            for (index, slot) in slots.enumerated() {
                XCTAssertFalse(slot.overlaps((chip - 9)..<(chip + 9)))
                XCTAssertFalse(slots.prefix(index).contains { $0.overlaps(slot) })
                XCTAssertGreaterThanOrEqual(slot.lowerBound, 0)
                XCTAssertLessThanOrEqual(slot.upperBound, page.height)
            }
        }
    }

    func testContinuousCardAndPagedCardKeepTheirRealEndpoints() throws {
        let london = try scale()
        let start = try instant("2026-01-13T15:00:00Z")
        let end = try instant("2026-01-13T16:30:00Z")
        let strings = ShareCalStrings(language: .chinese)
        let clock = { (instant: Date) in DayTimelineScale.clock(instant, in: london.zones.partner) }
        XCTAssertEqual(london.frame(start: start, end: end), DayTimelineEventFrame(y: 900, height: 90))
        XCTAssertEqual(london.range(start: start, end: end, partner: true, strings: strings),
                       "\(clock(start)) - 次日 \(clock(end))")
        for (date, expected, style) in [
            (start, DayTimelineEventFrame(y: 1380, height: 60), DayTimelineBlockStyle.regular),
            (end, DayTimelineEventFrame(y: 0, height: 30), .compact)
        ] {
            let zones = CalendarDisplayZones(viewer: london.zones.partner, partner: london.zones.viewer,
                                         viewerCity: "上海", partnerCity: "伦敦")
            let page = try XCTUnwrap(DayTimelineScale(dayStart: date, zones: zones, hourHeight: 60))
            let frame = try XCTUnwrap(page.frame(start: start, end: end))
            XCTAssertEqual(frame, expected)
            XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: frame.height), style)
            XCTAssertEqual(page.range(start: start, end: end, partner: false, strings: strings),
                           "\(clock(start)) - \(clock(end))")
            XCTAssertNil(page.frame(start: start, end: page.day.start))
            XCTAssertNil(page.frame(start: page.day.end, end: end))
        }
    }

    func testNarrowCardsKeepMinutesAndOnlyShareMatchingDayPeriods() {
        let range = DayTimelineScale.compactRange
        XCTAssertEqual(range("3:30\u{202F}PM", "3:45\u{202F}PM", 0), "3:30–3:45\u{202F}PM")
        XCTAssertEqual(range("上午9:15", "上午10:15", 0), "上午9:15–10:15")
        XCTAssertEqual(range("11:55 AM", "12:10 PM", 0), "11:55 AM–12:10 PM")
        XCTAssertEqual(range("20:45", "21:15", 0), "20:45–21:15")
        XCTAssertEqual(range("11:45 PM", "1:15 AM", 1), "11:45 PM–1:15 AM +1")
        XCTAssertEqual(range("01:15", "02:30", 2), "01:15–02:30 +2")
    }

    func testBlockStylesUseVisibleMinutesAtEachBoundary() throws {
        let page = try scale()
        for (minutes, style) in [(15, DayTimelineBlockStyle.singleLine), (29, .singleLine),
                                 (30, .compact), (43, .compact), (44, .regular), (50, .regular)] {
            let start = page.day.end.addingTimeInterval(-TimeInterval(minutes * 60))
            let frame = try XCTUnwrap(page.frame(start: start, end: page.day.end.addingTimeInterval(600)))
            let height = DayTimelineLayoutPolicy.blockHeight(frameHeight: frame.height, availableHeight: page.height)
            XCTAssertEqual(height, CGFloat(max(18, minutes)))
            XCTAssertEqual(DayTimelineLayoutPolicy.blockStyle(height: height), style)
        }
    }
    func testDateLineAndYearBoundaryCanBeTwoDaysApart() throws {
        let ahead = try scale("2026-12-31T10:30:00Z", viewer: "Etc/GMT+12", partner: "Pacific/Kiritimati")
        let behind = try scale("2026-12-31T10:30:00Z", viewer: "Pacific/Kiritimati", partner: "Etc/GMT+12")
        let now = try instant("2026-12-31T10:30:00Z")
        XCTAssertEqual(ahead.partnerDayDifference(now), 2)
        XCTAssertEqual(behind.partnerDayDifference(now), -2)
        let strings = ShareCalStrings(language: .chinese)
        XCTAssertEqual(strings.timelineDayLabel(ahead.partnerDayDifference(now)), "后天")
        XCTAssertEqual(strings.timelineDayLabel(behind.partnerDayDifference(now)), "前两天")
    }

    func testMidnightDateAvoidsChipInBothQuarterHourDirections() throws {
        for (viewer, partner) in [("Europe/London", "Asia/Kathmandu"),
                                  ("Asia/Kathmandu", "Europe/London"),
                                  ("Europe/London", "Asia/Kolkata"),
                                  ("Asia/Kolkata", "Europe/London")] {
            let page = try scale(viewer: viewer, partner: partner)
            let midnight = try XCTUnwrap(page.midnights.first)
            let midY = page.y(midnight)
            for delta in -45...45 {
                let chip = midY + CGFloat(delta)
                let label = page.midnightLabel(at: midnight, nowY: chip)
                let slots = [label.clockY..<(label.clockY + 14), label.dateY..<(label.dateY + 13),
                             label.weekdayY..<(label.weekdayY + 13)]
                for (index, slot) in slots.enumerated() {
                    XCTAssertFalse(slot.overlaps((chip - 9)..<(chip + 9)))
                    XCTAssertFalse(slots.prefix(index).contains { $0.overlaps(slot) })
                    for mark in page.marks where mark.instant != midnight {
                        let y = page.y(mark.instant)
                        XCTAssertFalse(slot.overlaps((y - 7)..<(y + 7)))
                    }
                }
            }
        }
    }

    func testPartnerRangeStaysIdenticalAcrossBothMidnights() throws {
        let start = try instant("2026-01-13T15:45:00Z")
        let end = try instant("2026-01-14T00:15:00Z")
        let strings = ShareCalStrings(language: .chinese)
        let first = try scale()
        let second = try scale("2026-01-14T00:15:00Z")
        let label = first.range(start: start, end: end, partner: true, strings: strings)
        XCTAssertTrue(label.contains("次日"))
        XCTAssertEqual(label, second.range(start: start, end: end, partner: true, strings: strings))
    }
}

final class CalendarTodayNavigationTests: XCTestCase {
    private var london: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func tap() throws -> CalendarTodayRequest {
        try XCTUnwrap(CalendarTodayRequest(action: "calendar.today"))
    }

    func testOrdinaryLaunchAndUnexpectedActionsDoNotNavigate() {
        var route = CalendarTodayNavigation()
        XCTAssertFalse(route.receive(nil))
        for candidate in ["", "calendar", "calendar.today?name=Test", "calendar.today#item",
                          "calendar.today/2026-01-13", "https://example.org", "calendar.today "] {
            XCTAssertNil(CalendarTodayRequest(action: candidate))
        }
        XCTAssertNil(route.deliverableID(isActive: true, presenting: false))
    }

    func testDateIsResolvedAfterTheModalClosesOnTheViewersCalendar() throws {
        var route = CalendarTodayNavigation()
        let request = try tap()
        XCTAssertTrue(route.receive(request))
        XCTAssertNil(route.deliverableID(isActive: false, presenting: false))
        XCTAssertNil(route.deliverableID(isActive: true, presenting: true))
        let id = try XCTUnwrap(route.deliverableID(isActive: true, presenting: false))
        // London is on Jan 13 while the partner in Shanghai is already on Jan 14.
        let now = date("2026-01-13T17:30:00Z")
        let target = try XCTUnwrap(route.consume(id, now: now, calendar: london))
        XCTAssertEqual(target.dayStart, date("2026-01-13T00:00:00Z"))
        XCTAssertTrue(target.applies(to: target.dayStart, mode: .day))
        XCTAssertFalse(target.applies(to: target.dayStart, mode: .week))
        XCTAssertFalse(target.applies(to: date("2026-01-12T00:00:00Z"), mode: .day))
        XCTAssertNil(route.consume(id, now: now, calendar: london))
        XCTAssertFalse(route.receive(request))
    }

    func testLatestTapSupersedesPendingWorkAndAnInvitationCanCancelIt() throws {
        var route = CalendarTodayNavigation()
        let first = try tap()
        let second = try tap()
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(route.receive(first))
        XCTAssertTrue(route.receive(second))
        let now = date("2026-01-13T17:30:00Z")
        XCTAssertNil(route.consume(first.id, now: now))
        XCTAssertEqual(route.pending, second.id)
        route.cancel()
        XCTAssertNil(route.consume(second.id, now: now))
        XCTAssertFalse(route.receive(second))
        let invitation = CalendarFocusRequest(invitationID: "invitation", startDate: now)
        XCTAssertEqual(invitation.invitationID, "invitation")
        XCTAssertEqual(invitation.startDate, now)
    }

    func testTodayChipStaysInsideTheRailWithoutMovingTheLine() throws {
        let day = date("2026-01-13T00:00:00Z")
        for (minute, folded, expected) in [(0, 0, 0), (62, 60, 0), (75, 60, 6), (1439, 480, 942)] {
            let now = day.addingTimeInterval(Double(minute * 60))
            let position = try XCTUnwrap(DayTimelineNowIndicatorPolicy.indicator(
                now: now, dayStart: day, hourHeight: 60, calendar: london
            ))
            XCTAssertEqual(position.y, CGFloat(minute))
            XCTAssertEqual(position.boundedChipTop(
                offsetY: CGFloat(folded), visibleHeight: CGFloat(1440 - folded), chipHeight: 18
            ), CGFloat(expected))
        }
    }

    func testFreshTapOnSameDayCanRepositionEvenWhenTheDayIsEmpty() throws {
        var route = CalendarTodayNavigation()
        let now = date("2026-01-13T01:15:00Z")
        let day = london.startOfDay(for: now)
        let first = try tap()
        let second = try tap()
        for request in [first, second] {
            XCTAssertTrue(route.receive(request))
            let target = try XCTUnwrap(route.consume(request.id, now: now, calendar: london))
            XCTAssertEqual(target.id, request.id)
            XCTAssertEqual(target.dayStart, day)
            let folded = DayTimelineCollapsePolicy.visibleStartHour(
                eventStartDates: [], dayStart: day, now: now, isExpanded: false, calendar: london
            )
            let y = DayTimelineScrollTargetPolicy.initialTargetY(
                now: now, dayStart: day, eventStartDates: [], hourHeight: 60, calendar: london
            )
            let indicator = try XCTUnwrap(DayTimelineNowIndicatorPolicy.indicator(
                now: now, dayStart: day, hourHeight: 60, calendar: london
            ))
            XCTAssertEqual(indicator.y - max(y, CGFloat(folded * 60)), 15)
        }
    }

    func testCurrentLineRemainsReachableOnClockChangeDaysWithOneRail() throws {
        for iso in ["2026-03-29T01:10:00Z", "2026-10-25T23:55:00Z"] {
            var route = CalendarTodayNavigation()
            let request = try tap()
            XCTAssertTrue(route.receive(request))
            let now = date(iso)
            let target = try XCTUnwrap(route.consume(request.id, now: now, calendar: london))
            let zones = CalendarDisplayZones(viewer: london.timeZone, partner: london.timeZone,
                                             viewerCity: "", partnerCity: "")
            let scale = try XCTUnwrap(DayTimelineScale(dayStart: target.dayStart, zones: zones, hourHeight: 60))
            XCTAssertFalse(scale.hasRightRail)
            let marker = scale.initialTarget(now: now, starts: [])
            let line = try XCTUnwrap(scale.indicator(at: now))
            XCTAssertEqual(line.y - marker, 30)
            XCTAssertLessThan(line.y, scale.height)
        }
    }
}
