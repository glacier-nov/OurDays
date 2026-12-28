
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
        let tab = app.tabBars.buttons.element(boundBy: 3)
        XCTAssertTrue(tab.waitForExistence(timeout: 35))
        tab.tap()
        let link = element("settings-dual-zones")
        for _ in 0..<4 {
            if link.waitForExistence(timeout: 2) && link.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(link.waitForExistence(timeout: 15))
        link.tap()
        let toggle = app.switches["dual-zones-enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 15))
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

    @MainActor func testChinese() {
        openSettings()
        pick()
        shot("browse")
    }
}
