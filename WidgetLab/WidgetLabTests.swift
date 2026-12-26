import XCTest

final class WidgetLabTests: XCTestCase {
    func testTimelineSwitchesAndDropsIdentityAtExpiry() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try temporaryStore()
        try WidgetLab.apply(.start, to: store, at: start)
        let plan = store.read(at: start, viewer: .current, fallback: .english).timeline
        func title(_ second: Double) -> String? {
            guard let view = plan.entry(at: start.addingTimeInterval(second)),
                  case .ready(let agenda) = view.state else { return nil }
            return agenda.current?.title
        }
        XCTAssertEqual(title(0), "Studio")
        XCTAssertEqual(title(59), "Studio")
        XCTAssertEqual(title(60), "Gallery")
        XCTAssertEqual(title(179), "Gallery")
        XCTAssertNil(title(180))
        let end = try XCTUnwrap(plan.entries.last)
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
            for frame in first.frames {
                XCTAssertNil(frame.resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry.header)
            }
            if action == .hide || action == .unpair {
                XCTAssertNil(plan().publication)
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
        let frames = WidgetLab.frames(for: plan)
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
            XCTAssertEqual(entry.timer?.upperBound, start.addingTimeInterval(first ? 60 : 180))
        }
        try WidgetLab.apply(.busy, to: store, at: start)
        for frame in frames {
            let entry = frame.resolve(in: store, renderedAt: start, viewer: .current, fallback: .english).entry
            XCTAssertNil(entry.header)
            XCTAssertNil(entry.timer)
        }
        let busy = store.read(at: start, viewer: .current, fallback: .english)
        for frame in WidgetLab.frames(for: busy) where frame.publication != nil {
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
            WidgetLab.frames(for: store.read(at: start.addingTimeInterval(offset), viewer: .current, fallback: .english))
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
        let frames = WidgetLab.frames(for: plan)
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
                    let end = start.addingTimeInterval(offset < 60 ? 60 : 180)
                    XCTAssertEqual(entry.timer?.upperBound, end)
                    XCTAssertGreaterThan(end, instant)
                }
            }
        }
    }

    func testExpiryLeadHidesLateAndPrerenderedFramesWithoutShorteningTheLease() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_005.25)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        func read(_ seconds: Double) -> WidgetAgendaStore.Plan {
            store.read(at: at(seconds), viewer: .current, fallback: .english)
        }
        try WidgetLab.apply(.start, to: store, at: start)
        let baseline = read(0)
        for lead in [0, 1, WidgetLab.expiryLead, 15, 180] {
            let cutoff = 180 - lead
            let frames = WidgetLab.frames(for: baseline, lead: lead)
            XCTAssertEqual(frames.map(\.date), Array(Set(frames.map(\.date))).sorted())
            XCTAssertEqual(frames.last?.date, at(180))
            let neutral = try XCTUnwrap(frames.first { $0.publication == nil })
            XCTAssertEqual(neutral.date, at(cutoff))
            for frame in frames {
                for instant in [start, at(cutoff), at(179.999), at(181)] {
                    let entry = frame.resolve(in: store, renderedAt: instant, viewer: .current, fallback: .english).entry
                    if max(instant, frame.date) >= at(cutoff) {
                        XCTAssertNil(entry.header)
                        XCTAssertNil(entry.timer)
                        guard case .unavailable = entry.state else { return XCTFail("Sensitive entry") }
                    } else {
                        XCTAssertNotNil(entry.header)
                    }
                }
            }
            if lead > 0 {
                let late = WidgetLab.frames(for: read(179.9), lead: lead)
                XCTAssertEqual(late.first?.date, at(179.9))
                XCTAssertTrue(late.allSatisfy { $0.publication == nil })
            }
        }
        XCTAssertEqual(read(179.99).publication, baseline.publication)
        XCTAssertNil(read(180).publication)
    }

    func testGuardedFramesCannotReviveAfterPermissionOrIdentityChanges() throws {
        let store = try temporaryStore()
        let start = Date(timeIntervalSince1970: 1_800_000_005)
        for action in [WidgetLab.Scenario.busy, .hide, .unpair, .replace] {
            try WidgetLab.apply(.start, to: store, at: start)
            let plan = store.read(at: start, viewer: .current, fallback: .english)
            let old = WidgetLab.frames(for: plan, lead: WidgetLab.expiryLead)
            let change = start.addingTimeInterval(20)
            var closed = false
            try WidgetLab.apply(action, to: store, at: change) {
                closed = true
                XCTAssertNil(store.read(at: change, viewer: .current, fallback: .english).publication)
            }
            XCTAssertTrue(closed)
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
