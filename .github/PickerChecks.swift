final class PickerChecks: XCTestCase {
    @MainActor lazy var app = XCUIApplication()

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor private func shot(_ label: String) {
        Thread.sleep(forTimeInterval: 0.45)
        let file = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        file.name = "probe-" + label + "-screen"
        file.lifetime = .keepAlways
        add(file)
    }

    @MainActor private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func openSettings(chinese: Bool = true, reset: Bool = true) {
        app.launchArguments = ["-ShareCalSeedProfileName", "Sam",
                               "-appLanguage", chinese ? "chinese" : "english",
                               "-AppleLanguages", chinese ? "(zh-Hans)" : "(en)",
                               "-AppleLocale", chinese ? "zh_CN" : "en_US"]
        if reset { app.launchArguments.append("--sharecal-reset-user-defaults") }
        if name.contains("AutoReport") { app.launchArguments.append("--profile-sample") }
        app.launch()
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if home.alerts.firstMatch.exists {
            for label in ["Don’t Allow", "不允许"] where home.alerts.buttons[label].exists {
                home.alerts.buttons[label].firstMatch.tap()
                break
            }
        }
        for label in ["Skip", "跳过"] where app.buttons[label].exists {
            app.buttons[label].firstMatch.tap()
            break
        }
        let tab = app.tabBars.buttons.element(boundBy: 3)
        XCTAssertTrue(tab.waitForExistence(timeout: 35))
        if name.contains("Chinese") || name.contains("Narrow") { shot("diag-start") }
        tab.tap()
        if name.contains("Chinese") || name.contains("Narrow") { shot("diag-settings") }
        let link = element("settings-dual-zones")
        for _ in 0..<4 {
            if link.waitForExistence(timeout: 2) && link.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        let toggle = app.switches["dual-zones-enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 15))
        if name.contains("Chinese") || name.contains("Narrow") { shot("diag-toggle") }
        if reset {
            XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 15))
            if !name.contains("AutoReport") { shot("setup") }
            let control = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
            let picker = element("dual-zones-picker")
            if !picker.exists {
                control.tap()
                if !picker.waitForExistence(timeout: 15) {
                    shot("first-tap")
                    print("SETUP_TRACE", toggle.value ?? "unknown")
                    // Only retry setup if still off. Never toggle off an existing selection.
                    if toggle.value as? String == "0" && toggle.isHittable { control.tap() }
                }
            }
            if !name.contains("AutoReport") { shot("enabled") }
        }
        XCTAssertTrue(element("dual-zones-picker").waitForExistence(timeout: 15))
    }

    @MainActor private func pick() {
        let start = ProcessInfo.processInfo.systemUptime
        element("dual-zones-picker").tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dual-zone-")).firstMatch.waitForExistence(timeout: 30))
        print("PICKER_WAIT_WITH_XCUI", ProcessInfo.processInfo.systemUptime - start)
    }

    @MainActor private func query(_ term: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText(term)
        Thread.sleep(forTimeInterval: 0.6)
        shot("diag-query-" + term.filter { $0.isLetter })
        XCTAssertTrue(element("dual-zone-index").waitForNonExistence(timeout: 10))
    }

    @MainActor private func clear(_ term: String) {
        let field = app.searchFields.firstMatch
        let erase = field.buttons.firstMatch
        if erase.exists && erase.isHittable {
            erase.tap()
        } else {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: term.count))
        }
        Thread.sleep(forTimeInterval: 0.45)
    }

    @MainActor private func requireZone(_ id: String) -> XCUIElement {
        let result = element("dual-zone-" + id)
        XCTAssertTrue(result.waitForExistence(timeout: 50))
        return result
    }

    @MainActor private func indexPosition(_ index: XCUIElement, _ y: CGFloat) -> XCUICoordinate {
        index.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: y))
    }

    @MainActor private func findS(_ index: XCUIElement) -> CGFloat {
        var low: CGFloat = 0
        var high: CGFloat = 1
        var y: CGFloat = 0.72
        for _ in 0..<7 {
            indexPosition(index, y).tap()
            let value = index.value as? String ?? ""
            print("PICKER_INDEX", y, value)
            if value == "S" { return y }
            if value < "S" { low = y } else { high = y }
            y = (low + high) / 2
        }
        XCTFail("Index did not reach S")
        return y
    }

    @MainActor func testAutoReport() {
        openSettings()
        let status = element("dual-zones-sync-status")
        let restore = element("dual-zones-restore")
        XCTAssertTrue(status.waitForExistence(timeout: 12))
        XCTAssertFalse(restore.exists)
        shot("synced")
        let pin = element("dual-zones-own-pin")
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        pin.tap()
        XCTAssertTrue(element("dual-zone-index").waitForExistence(timeout: 40))
        shot("own-list")
        query("Tokyo")
        let id = "dual-zone-Asia/Tokyo"
        func choose() {
            let rows = app.buttons.matching(identifier: id)
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 70))
            let visible = rows.allElementsBoundByIndex.filter { $0.isHittable }
            XCTAssertEqual(visible.count, 1)
            visible.first?.tap()
        }
        choose()
        XCTAssertTrue(pin.waitForExistence(timeout: 20))
        shot("fixed")
        let row = element("dual-zones-picker")
        if !row.isHittable { app.swipeUp() }
        pick()
        query("Tokyo")
        choose()
        XCTAssertTrue(restore.waitForExistence(timeout: 20))
        if !restore.isHittable { app.swipeUp() }
        shot("override")
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 15))
        XCTAssertTrue(status.exists)
        shot("restored")
        app.tabBars.buttons.element(boundBy: 0).tap()
        shot("calendar")
    }

    @MainActor func testNarrow() {
        openSettings(chinese: false)
        pick()
        shot("narrow")
        query("Edinburgh")
        let london = requireZone("Europe/London")
        shot("edinburgh")
        XCTAssertTrue(london.label.localizedCaseInsensitiveContains("Edinburgh"), london.label)
    }

    @MainActor func testFirstQueryAndReturn() {
        openSettings()
        var missed: [String] = []
        for (i, term) in ["Beijing", "Shanghai", "Hangzhou"].enumerated() {
            pick()
            let field = app.searchFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 15))
            field.tap()
            let start = ProcessInfo.processInfo.systemUptime
            field.typeText(term)
            let typed = ProcessInfo.processInfo.systemUptime
            let candidates = app.buttons.matching(identifier: "dual-zone-Asia/Shanghai")
            XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 75))
            let found = ProcessInfo.processInfo.systemUptime
            shot("observed-" + term)
            // The preserved browse viewport can expose a second, non-hittable button to XCTest.
            let rows = candidates.allElementsBoundByIndex
            let visible = rows.filter { $0.isHittable }
            print("ROW_TRACE", term, rows.count, visible.count)
            XCTAssertEqual(visible.count, 1)
            guard let match = visible.first else { return }
            let hit = match.wait(for: \.isHittable, toEqual: true, timeout: 15)
            print("WAIT_TRACE", term, start, typed, found, ProcessInfo.processInfo.systemUptime, hit)
            if !hit { missed.append(term) }
            print("ROW_DETAIL", term, match.label, match.frame, match.isEnabled, match.isSelected, match.isHittable)
            XCTAssertTrue(match.isHittable)
            XCTAssertTrue(match.isEnabled)
            XCTAssertEqual(match.isSelected, i > 0)
            XCTAssertTrue(match.label.contains("上海") || match.label.contains("Shanghai"))
            print("PICKER_QUERY", term, start, typed, ProcessInfo.processInfo.systemUptime)
            if i == 0 {
                XCTAssertTrue(match.label.contains("北京") || match.label.lowercased().contains("beijing"), match.label)
                shot("beijing")
            }
            if i == 2 {
                XCTAssertTrue(match.label.contains("杭州") || match.label.lowercased().contains("hangzhou"))
            }
            match.tap()
            XCTAssertTrue(element("dual-zones-picker").waitForExistence(timeout: 18))
        }
        pick()
        let saved = requireZone("Asia/Shanghai")
        XCTAssertTrue(saved.isSelected && saved.isHittable)
        shot("saved")
        XCTAssertTrue(missed.isEmpty, "15 s hittability check missed: \(missed)")
    }

}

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
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
            } else if phase == "cold" {
                app.terminate()
                XCTAssertEqual(app.state, .notRunning)
            }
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
