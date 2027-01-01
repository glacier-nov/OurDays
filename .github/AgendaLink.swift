final class AgendaLinkTests: XCTestCase {
    @MainActor
    func testActiveEntry() throws { try checkEntry("active") }
    @MainActor
    func testColdEntry() throws { try checkEntry("cold") }
    @MainActor
    func testBackgroundEntry() throws { try checkEntry("background") }
    @MainActor
    private func checkEntry(_ phase: String) throws {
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
        do {
            XCTAssertTrue(guide.waitForExistence(timeout: 30))
            app.swipeLeft()
            XCTAssertTrue(today.waitForExistence(timeout: 15))
            week.tap()
            XCTAssertTrue(week.wait(for: \.isSelected, toEqual: true, timeout: 15))
            if phase == "background" {
                print("LINK_STATE beforeHome", app.state.rawValue)
                XCTAssertEqual(app.state, .runningForeground)
                XCUIDevice.shared.press(.home)
                let start = ProcessInfo.processInfo.systemUptime
                // Let XCTest receive the application lifecycle callback.
                // Sleeping the test's main thread can hide the transition.
                _ = app.wait(for: .runningBackground, timeout: 10)
                if app.state == .runningForeground {
                    let other = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
                    other.launch()
                    XCTAssertTrue(other.wait(for: .runningForeground, timeout: 30))
                    _ = app.wait(for: .runningBackground, timeout: 20)
                }
                let state = app.state
                print("LINK_STATE beforeURL", state.rawValue, ProcessInfo.processInfo.systemUptime - start)
                XCTAssertTrue(state == .runningBackground || state == .runningBackgroundSuspended)
            } else if phase == "cold" {
                app.terminate()
                XCTAssertEqual(app.state, .notRunning)
            }
            if phase == "active" { XCTAssertEqual(app.state, .runningForeground) }
            let opening = app.state
            print("LINK_STATE opening", phase, opening.rawValue)
            if phase == "background" {
                XCTAssertTrue(opening == .runningBackground || opening == .runningBackgroundSuspended)
            }
            XCUIDevice.shared.system.open(link)
            let foreground = app.wait(for: .runningForeground, timeout: 45)
            print("LINK_STATE afterURL", phase, app.state.rawValue)
            XCTAssertTrue(foreground)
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
