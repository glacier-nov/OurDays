import XCTest

final class WidgetLabTests: XCTestCase {
    func testTimelineSwitchesAndDropsIdentityAtExpiry() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try temporaryStore()
        try WidgetLab.apply(.start, to: store, at: start)
        let plan = store.read(at: start, viewer: .current, fallback: .english)
        let frames = AgendaShared.schedule(plan).frames
        let cases: [(Double, String, Int)] = [
            (0, "Studio", 1), (59, "Studio", 1), (60, "Gallery", 3), (120, "Gallery", 2), (179, "Gallery", 2)
        ]
        for (seconds, title, minutes) in cases {
            let date = start.addingTimeInterval(seconds)
            let frame = try XCTUnwrap(frames.last { $0.date <= date })
            let view = frame.resolve(in: store, renderedAt: date, viewer: .current, fallback: .english).entry
            guard case .ready(let agenda) = view.state else { return XCTFail("Missing current event") }
            XCTAssertEqual(agenda.current?.title, title)
            XCTAssertEqual(agenda.remainingMinutes(at: date), minutes)
        }
        let end = try XCTUnwrap(frames.last).resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry
        XCTAssertEqual(end.date, start.addingTimeInterval(180))
        XCTAssertEqual(end.state, .unavailable(.expired))
        XCTAssertNil(end.header)
        XCTAssertNil(end.timer)
    }

    private func temporaryStore() throws -> WidgetAgendaStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return WidgetAgendaStore(directory: url)
    }

    func testControlActionsInvalidatePreviouslyScheduledFrames() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func plan() -> WidgetAgendaStore.Plan { store.read(at: start, viewer: .current, fallback: .english) }
        try WidgetLab.apply(.start, to: store, at: start)
        let first = plan()
        for action in [WidgetLab.Scenario.busy, .hide, .unpair, .replace, .cancel] {
            try WidgetLab.apply(action, to: store, at: start)
            for frame in AgendaShared.schedule(first).frames {
                XCTAssertNil(frame.resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry.header)
            }
            if action == .hide || action == .unpair {
                let blocked: WidgetAgendaPolicy.Unavailable = action == .hide ? .restricted : .unpaired
                for edit in [WidgetLab.Scenario.local, .custom, .busy, .cancel] {
                    var stages: [WidgetLab.Stage] = []
                    try WidgetLab.apply(edit, to: store, at: start) { stages.append($0) }
                    XCTAssertEqual(stages, [.skipped])
                    XCTAssertNil(plan().publication)
                    XCTAssertEqual(AgendaShared.schedule(plan()).frames.first?.reason, blocked)
                }
                continue
            }
            guard case .ready(let info) = plan().timeline.entries.first?.state else { return XCTFail("No agenda") }
            XCTAssertEqual(info.partnerName, action == .busy ? "River" : "Lake")
            XCTAssertEqual(info.current?.title, action == .replace ? "Trail" : nil)
            XCTAssertEqual(info.current == nil, action == .cancel)
        }
    }

    func testWallClockFramesKeepFractionalBoundariesAndRecheckAccess() throws {
        let store = try temporaryStore()
        let minute = Date(timeIntervalSince1970: 1_800_000_000)
        let start = minute.addingTimeInterval(17.25)
        try WidgetLab.apply(.start, to: store, at: start)
        let plan = store.read(at: start, viewer: .current, fallback: .english)
        let frames = AgendaShared.schedule(plan).frames
        XCTAssertEqual(frames.map { $0.date.timeIntervalSince(minute) },
                       [17.25, 60, 77.25, 120, 137.25, 180, 197.25])
        XCTAssertNil(frames.last?.publication)
        XCTAssertEqual(frames.last?.reason, .expired)
        for frame in frames.dropLast() {
            XCTAssertEqual(frame.publication, plan.publication)
            let entry = frame.resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry
            guard case .ready(let agenda) = entry.state else { return XCTFail("Missing event") }
            let first = frame.date < start.addingTimeInterval(60)
            XCTAssertEqual(entry.date, frame.date)
            XCTAssertEqual(agenda.current?.title, first ? "Studio" : "Gallery")
            XCTAssertEqual(entry.timer?.upperBound, start.addingTimeInterval(first ? 60 : 240))
        }
        try WidgetLab.apply(.busy, to: store, at: start)
        for frame in frames {
            let entry = frame.resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry
            XCTAssertNil(entry.header)
            XCTAssertNil(entry.timer)
        }
        let busy = store.read(at: start, viewer: .current, fallback: .english)
        for frame in AgendaShared.schedule(busy).frames where frame.publication != nil {
            let entry = frame.resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry
            guard case .ready(let agenda) = entry.state else { return XCTFail("Missing busy event") }
            XCTAssertNotNil(agenda.current)
            XCTAssertNil(agenda.current?.title)
            if case .event(let next) = agenda.upcoming { XCTAssertNil(next.title) }
        }
    }

    func testClockCoalescesMidnightAndStopsAtExpiryOrWithdrawal() throws {
        let store = try temporaryStore()
        let start = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-24T18:14:00Z"))
        func frames(_ offset: Double) -> [WidgetAgendaStore.Frame] {
            AgendaShared.schedule(store.read(at: start.addingTimeInterval(offset), viewer: .current, fallback: .english)).frames
        }
        try WidgetLab.apply(.replace, to: store, at: start)
        XCTAssertEqual(frames(0).map { $0.date.timeIntervalSince(start) }, [0, 60, 120, 180])
        XCTAssertEqual(frames(61).map { $0.date.timeIntervalSince(start) }, [61, 120, 180])
        XCTAssertEqual(frames(180).count, 1)
        XCTAssertEqual(frames(180).first?.reason, .expired)
        try WidgetLab.apply(.hide, to: store, at: start)
        XCTAssertEqual(frames(0).count, 1)
        XCTAssertEqual(frames(0).first?.reason, .restricted)
    }

    func testFramesKeepOneDeadlineAcrossMinuteTicksAndLateRenders() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_015.459132)
        try WidgetLab.apply(.start, to: store, at: start)
        let plan = store.read(at: start, viewer: .current, fallback: .english)
        let frames = AgendaShared.schedule(plan).frames
        let first = try XCTUnwrap(frames.first)
        let tick = try XCTUnwrap(frames.dropFirst().first)
        XCTAssertLessThan(tick.date, start.addingTimeInterval(60))
        for offset in [0.0, 0.6, 1.1, 45, 59.999, 60, 60.9, 120, 179.999, 180, 181] {
            let instant = start.addingTimeInterval(offset)
            let current = try XCTUnwrap(frames.last { $0.date <= instant })
            // Compare a delayed render of the original frame with the latest scheduled one.
            for frame in [first, current] {
                let entry = frame.resolve(in: store, renderedAt: instant, viewer: .current, fallback: .english).entry
                if offset >= 180 {
                    XCTAssertNil(entry.header)
                    XCTAssertNil(entry.timer)
                } else {
                    let end = start.addingTimeInterval(offset < 60 ? 60 : 240)
                    XCTAssertEqual(entry.timer?.upperBound, end)
                    XCTAssertGreaterThan(end, instant)
                }
            }
        }
    }

    func testScheduleKeepsLastAuthorizedSecondAndExpiresBeforeEventEnds() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_005.25)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        func read(_ seconds: Double) -> WidgetAgendaStore.Plan {
            store.read(at: at(seconds), viewer: .current, fallback: .english)
        }
        try WidgetLab.apply(.start, to: store, at: start)
        let initial = read(0)
        XCTAssertNotNil(initial.publication)
        for offset in [0.0, 60, 120, 175, 179.999] {
            let plan = read(offset)
            XCTAssertEqual(plan.publication, initial.publication)
            let schedule = AgendaShared.schedule(plan)
            XCTAssertNil(schedule.reload)
            let frames = schedule.frames
            XCTAssertEqual(frames.map(\.date), Array(Set(frames.map(\.date))).sorted())
            XCTAssertEqual(frames.first?.date, at(offset))
            XCTAssertEqual(frames.first { $0.publication == nil }?.date, at(180))
            XCTAssertEqual(frames.last?.reason, .expired)
            for frame in frames.dropLast() {
                XCTAssertEqual(frame.concealAt, at(180))
                let late = frame.resolve(in: store, renderedAt: at(179.999), viewer: .current, fallback: .english).entry
                XCTAssertEqual(late.header?.name, "River")
                XCTAssertEqual(late.timer?.upperBound, at(240))
                XCTAssertEqual(late.countdown(at: late.date, language: .english), "Left 2 min")
                let expired = frame.resolve(in: store, renderedAt: at(180), viewer: .current, fallback: .english).entry
                XCTAssertNil(expired.header)
                XCTAssertNil(expired.timer)
            }
        }
        XCTAssertNil(read(180).publication)
    }

    func testZoneEditsKeepDeadlineRedactionAndCancellation() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_005.25)
        let viewer = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let custom = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))
        func apply(_ scenario: WidgetLab.Scenario, _ offset: Double) throws -> WidgetAgendaTimeline.Entry {
            let date = start.addingTimeInterval(offset)
            let previous = store.read(at: date, viewer: viewer, fallback: .english)
            try WidgetLab.apply(scenario, to: store, at: date)
            let plan = store.read(at: date, viewer: viewer, fallback: .english)
            let frames = AgendaShared.schedule(plan).frames
            XCTAssertNotNil(plan.publication)
            XCTAssertNotEqual(previous.publication, plan.publication)
            XCTAssertEqual(frames.last?.date, start.addingTimeInterval(180))
            XCTAssertEqual(frames.last?.reason, .expired)
            for old in AgendaShared.schedule(previous).frames {
                XCTAssertNil(old.resolve(in: store, renderedAt: date, viewer: viewer, fallback: .english).entry.header)
            }
            let frame = try XCTUnwrap(frames.first)
            return frame.resolve(in: store, renderedAt: date, viewer: viewer, fallback: .english).entry
        }
        let initial = try apply(.start, 0)
        let local = try apply(.local, 10)
        XCTAssertEqual(local.header?.zone, viewer)
        XCTAssertNil(local.header?.city)
        let dual = try apply(.custom, 20)
        XCTAssertEqual(dual.header?.zone, custom)
        XCTAssertEqual(dual.header?.city, "Valley")
        for entry in [initial, local, dual] {
            guard case .ready(let agenda) = entry.state else { return XCTFail("Missing active agenda") }
            XCTAssertEqual(agenda.current?.title, "Studio")
            XCTAssertEqual(agenda.current?.end, start.addingTimeInterval(60))
            guard case .event(let next) = agenda.upcoming else { return XCTFail("Missing next event") }
            XCTAssertEqual(next.title, "Gallery")
            XCTAssertEqual(next.end, start.addingTimeInterval(240))
        }
        XCTAssertEqual(try apply(.busy, 30).header?.city, "Valley")
        let busy = try apply(.local, 65)
        XCTAssertEqual(busy.header?.zone, viewer)
        XCTAssertNil(busy.header?.city)
        guard case .ready(let agenda) = busy.state else { return XCTFail("Missing busy agenda") }
        XCTAssertNil(agenda.current?.title)
        XCTAssertEqual(agenda.current?.end, start.addingTimeInterval(240))
        XCTAssertNil(try apply(.cancel, 90).timer)
        let empty = try apply(.custom, 150)
        XCTAssertNil(empty.timer)
        XCTAssertEqual(empty.header?.city, "Valley")
        for action in [WidgetLab.Scenario.local, .custom] {
            let expiry = start.addingTimeInterval(180)
            var stages: [WidgetLab.Stage] = []
            try WidgetLab.apply(action, to: store, at: expiry) { stages.append($0) }
            XCTAssertEqual(stages, [.skipped])
            XCTAssertNil(store.read(at: expiry, viewer: viewer, fallback: .english).publication)
        }
    }

    func testScheduledFramesCannotReviveAfterPermissionOrIdentityChanges() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_005)
        for action in [WidgetLab.Scenario.busy, .hide, .unpair, .replace] {
            try WidgetLab.apply(.start, to: store, at: start)
            let plan = store.read(at: start, viewer: .current, fallback: .english)
            let old = AgendaShared.schedule(plan).frames
            let change = start.addingTimeInterval(20)
            var stages: [WidgetLab.Stage] = []
            try WidgetLab.apply(action, to: store, at: change) { stage in
                stages.append(stage)
                let current = store.read(at: change, viewer: .current, fallback: .english)
                switch stage {
                case .initBegin: XCTAssertEqual(current.publication, plan.publication)
                case .initEnd, .resetBegin:
                    XCTAssertEqual(current.timeline.entries.first?.state, .unavailable(.restricted))
                case .gateClosed, .publishBegin: XCTAssertNil(current.publication)
                case .published:
                    XCTAssertNotNil(current.publication)
                    XCTAssertNotEqual(current.publication, plan.publication)
                case .skipped: XCTFail("Action unexpectedly skipped")
                }
            }
            var expected: [WidgetLab.Stage] = [.initBegin, .initEnd, .resetBegin, .gateClosed]
            if action != .hide && action != .unpair { expected += [.publishBegin, .published] }
            XCTAssertEqual(stages, expected)
            if action == .replace {
                let newPlan = store.read(at: change, viewer: .current, fallback: .english)
                let frames = AgendaShared.schedule(newPlan).frames
                XCTAssertEqual(frames.last?.date, change.addingTimeInterval(180))
                let park = try XCTUnwrap(frames.first { $0.date == change.addingTimeInterval(60) })
                let entry = park.resolve(in: store, renderedAt: change, viewer: .current, fallback: .english).entry
                XCTAssertEqual(entry.header?.name, "Lake")
                XCTAssertEqual(entry.timer?.upperBound, change.addingTimeInterval(240))
                guard case .ready(let agenda) = entry.state else { return XCTFail("Missing replacement") }
                XCTAssertEqual(agenda.current?.title, "Park")
            }
            for frame in old {
                for delay in [0.0, 50, 154, 180] {
                    let entry = frame.resolve(in: store, renderedAt: change.addingTimeInterval(delay),
                                              viewer: .current, fallback: .english).entry
                    XCTAssertNil(entry.header)
                    XCTAssertNil(entry.timer)
                }
            }
        }
    }

    func testRouteAllowsOnlyFixedTodayAction() throws {
        XCTAssertTrue(WidgetLab.accepts(WidgetLab.destination))
        for other in ["?id=42", "#other", "/", "/../today", "?"] {
            XCTAssertFalse(WidgetLab.accepts(try XCTUnwrap(URL(string: WidgetLab.destination.absoluteString + other))))
        }
        XCTAssertFalse(WidgetLab.accepts(try XCTUnwrap(URL(string: "https://calendar/today"))))
    }
}
