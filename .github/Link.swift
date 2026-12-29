final class AgendaLinkTests: XCTestCase {
    @MainActor
    func testTodayLinkFromActiveBackgroundAndColdLaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--sharecal-reset-user-defaults"]
        app.launch()
        for skip in ["Skip", "跳过"] {
            if app.buttons[skip].waitForExistence(timeout: 2) { app.buttons[skip].tap(); break }
        }
        let week = app.buttons["compact-mode-week-button"]
        let day = app.buttons["compact-mode-day-button"]
        let today = app.buttons["compact-today-button"]
        let guide = app.buttons["calendar-setup-guidance-button"]
        let link = try XCTUnwrap(URL(string: "ourdays-agenda://calendar/today"))
        for phase in ["active", "background", "cold"] {
            XCTAssertTrue(guide.waitForExistence(timeout: 30))
            app.swipeLeft()
            XCTAssertTrue(today.waitForExistence(timeout: 15))
            week.tap()
            XCTAssertTrue(week.wait(for: \.isSelected, toEqual: true, timeout: 15))
            if phase == "background" {
                XCUIDevice.shared.press(.home)
                let start = ProcessInfo.processInfo.systemUptime
                let original = app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended
                print("LINK_STATE original", original, app.state.rawValue)
                var state = app.state
                while !original && state == .runningForeground && ProcessInfo.processInfo.systemUptime - start < 30 {
                    Thread.sleep(forTimeInterval: 0.2)
                    state = app.state
                }
                print("LINK_STATE beforeURL", state.rawValue, ProcessInfo.processInfo.systemUptime - start)
                XCTAssertTrue(state == .runningBackground || state == .runningBackgroundSuspended)
            } else if phase == "cold" {
                app.terminate()
                XCTAssertEqual(app.state, .notRunning)
            }
            print("LINK_STATE opening", phase, app.state.rawValue)
            XCUIDevice.shared.system.open(link)
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 45))
            XCTAssertTrue(day.waitForExistence(timeout: 30))
            XCTAssertTrue(day.wait(for: \.isSelected, toEqual: true, timeout: 30))
            XCTAssertTrue(today.waitForNonExistence(timeout: 15))
            XCTAssertTrue(guide.waitForExistence(timeout: 30))
            let shot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            shot.name = "agenda-link-" + phase
            shot.lifetime = .keepAlways
            add(shot)
        }
    }
}
