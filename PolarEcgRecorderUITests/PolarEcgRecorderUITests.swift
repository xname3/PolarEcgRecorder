import XCTest

final class PolarEcgRecorderUITests: XCTestCase {
    @MainActor
    func testRecorderNavigationWithoutSensor() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-preventSleep", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["recorder.connect"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["recorder.markEvent"].isEnabled)
        XCTAssertTrue(app.buttons["recorder.markEvent"].isHittable)
        attach(app, name: "Dashboard - disconnected")
        app.buttons["How to read these measurements"].tap()
        XCTAssertTrue(app.navigationBars["Reading the data"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Heart rate"].exists)
        app.buttons["Done"].tap()
        app.buttons["Recording history"].tap()
        XCTAssertTrue(app.navigationBars["Recordings"].waitForExistence(timeout: 5))
        attach(app, name: "Recordings - empty")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Live preview when not recording"].exists)
        let awake = app.switches["settings.landscapeAwake"].firstMatch
        XCTAssertTrue(awake.waitForExistence(timeout: 5))
        let original = awake.value as? String
        awake.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertNotEqual(awake.value as? String, original)
        awake.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(awake.value as? String, original)
        attach(app, name: "Recorder settings")
    }

    @MainActor
    func testOptionalBirthDatePicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        let profile = app.buttons["Personal profile"].firstMatch
        for _ in 0..<5 where !profile.isHittable { app.swipeUp() }
        XCTAssertTrue(profile.isHittable)
        profile.tap()
        let toggle = app.switches["profile.includeBirthDate"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        let control = toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
        let picker = app.datePickers["profile.birthDate"].firstMatch
        if toggle.value as? String == "1" { control.tap() }
        control.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        control.tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        // Leave the stored profile unchanged.
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    @MainActor
    func testLargeTextKeepsEventActionVisible() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(sk)", "-AppleLocale", "sk_SK"]
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["recorder.markEvent"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["recorder.markEvent"].isHittable)
        XCTAssertFalse(app.buttons["recorder.markEvent"].isEnabled)
        attach(app, name: "Slovak - large text")
        app.swipeUp()
        XCTAssertTrue(app.buttons["recorder.markEvent"].isHittable)
    }

    @MainActor
    func testSlovakNavigationAndHelp() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(sk)", "-AppleLocale", "sk_SK"]
        app.launch()
        XCTAssertTrue(app.buttons["recorder.connect"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["recorder.connect"].label, "Pripojiť Polar H10")
        XCTAssertEqual(app.buttons["recorder.markEvent"].label, "Označiť udalosť")
        XCTAssertTrue(app.buttons["recorder.markEvent"].isHittable)
        attach(app, name: "Slovak - dashboard")
        app.buttons["Ako čítať zobrazené údaje"].tap()
        XCTAssertTrue(app.navigationBars["Vysvetlenie údajov"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Tep"].exists)
        attach(app, name: "Slovak - measurement help")
        app.buttons["Hotovo"].tap()
        app.buttons["História záznamov"].tap()
        XCTAssertTrue(app.navigationBars["Záznamy"].waitForExistence(timeout: 5))
        attach(app, name: "Slovak - recordings")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Nastavenia"].tap()
        XCTAssertTrue(app.switches["Živý náhľad mimo nahrávania"].waitForExistence(timeout: 5))
        attach(app, name: "Slovak - settings")
    }

    @MainActor
    func testInAppLanguageAndThemePersistWithoutLeavingSettings() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        app.buttons["settings.language"].tap()
        app.buttons["Slovenčina"].tap()
        XCTAssertTrue(app.navigationBars["Nastavenia"].waitForExistence(timeout: 5))
        app.buttons["settings.theme"].tap()
        app.buttons["Tmavá"].tap()
        XCTAssertTrue(app.buttons["settings.theme"].label.contains("Tmavá"))
        attach(app, name: "In-app Slovak and dark appearance")
        app.terminate()
        app.launch()
        app.buttons["Nastavenia"].tap()
        XCTAssertTrue(app.navigationBars["Nastavenia"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.theme"].label.contains("Tmavá"))
        app.buttons["settings.theme"].tap()
        app.buttons["Svetlá"].tap()
        XCTAssertTrue(app.buttons["settings.theme"].label.contains("Svetlá"))
        attach(app, name: "In-app Slovak and light appearance")
        app.buttons["settings.language"].tap()
        app.buttons["English"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        app.buttons["settings.theme"].tap()
        app.buttons["Automatic"].tap()
        app.buttons["settings.language"].tap()
        app.buttons["Follow system"].tap()
    }

    @MainActor
    func testRecoveryAndGraphPreferences() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-appLanguage", "en"]
        app.launch()
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        let duration = app.buttons["ecg.duration"]
        XCTAssertTrue(duration.waitForExistence(timeout: 5))
        duration.tap()
        app.buttons["15 s"].tap()
        let interval = app.buttons["settings.retryInterval"]
        app.swipeUp()
        XCTAssertTrue(interval.waitForExistence(timeout: 5))
        interval.tap()
        app.buttons["15 s"].tap()
        let recovery = app.buttons["settings.recoveryWindow"]
        recovery.tap()
        app.buttons["8 h"].tap()
        XCTAssertTrue(interval.label.contains("15 s"))
        XCTAssertTrue(recovery.label.contains("8 h"))
        attach(app, name: "Recovery preferences")
        recovery.tap()
        app.buttons["15 min"].tap()
        interval.tap()
        app.buttons["30 s"].tap()
        app.swipeDown()
        duration.tap()
        app.buttons["5 s"].tap()
    }

    @MainActor
    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
