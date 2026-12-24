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

    func testRouteAllowsOnlyFixedTodayAction() throws {
        XCTAssertTrue(WidgetLab.accepts(WidgetLab.destination))
        for other in ["?id=42", "#other", "/", "/../today", "?"] {
            XCTAssertFalse(WidgetLab.accepts(try XCTUnwrap(URL(string: WidgetLab.destination.absoluteString + other))))
        }
        XCTAssertFalse(WidgetLab.accepts(try XCTUnwrap(URL(string: "https://calendar/today"))))
    }
}
