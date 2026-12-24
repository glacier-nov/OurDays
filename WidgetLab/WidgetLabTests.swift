import XCTest

final class WidgetLabTests: XCTestCase {
    func testTimelineSwitchesAndDropsIdentityAtExpiry() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = WidgetLab.plan(at: start)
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

    func testRouteAllowsOnlyFixedTodayAction() throws {
        XCTAssertTrue(WidgetLab.accepts(WidgetLab.destination))
        for other in ["?id=42", "#other", "/", "/../today", "?"] {
            XCTAssertFalse(WidgetLab.accepts(try XCTUnwrap(URL(string: WidgetLab.destination.absoluteString + other))))
        }
        XCTAssertFalse(WidgetLab.accepts(try XCTUnwrap(URL(string: "https://calendar/today"))))
    }
}
