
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
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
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
        XCTAssertTrue(result.waitForExistence(timeout: 20))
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

    @MainActor func testLetterBubble() throws {
        openSettings()
        pick()
        let index = element("dual-zone-index")
        XCTAssertTrue(index.waitForExistence(timeout: 20))
        let y = findS(index)
        let first = indexPosition(index, 0.015)
        let end = indexPosition(index, y)
        let marker = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PickerHoldSignal")
        try Data("hold".utf8).write(to: marker)
        first.press(forDuration: 0.45, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 25)
        try Data("done".utf8).write(to: marker)
        shot("release")
        XCTAssertEqual(index.value as? String, "S")
        XCTAssertFalse(element("dual-zone-bubble").exists)
        indexPosition(index, 0.985).tap()
        shot("bottom")
        indexPosition(index, 0.015).tap()
        shot("top")
        XCTAssertEqual(index.value as? String, "A")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element("dual-zones-picker").waitForExistence(timeout: 15))
        pick()
        shot("unselected")
    }
}
