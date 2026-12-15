import XCTest
import SwiftUI
@testable import PolarEcgRecorder

@MainActor
final class AppearancePreferencesTests: XCTestCase {
    func testDeferredConnectionMessageChangesLanguageWithoutLosingArguments() {
        let message = LocalizedMessage("Connecting to H10 \("AABBCCDD")")
        XCTAssertEqual(message.text(using: AppLocalization(language: "en")), "Connecting to H10 AABBCCDD")
        XCTAssertEqual(message.text(using: AppLocalization(language: "sk")), "Pripájanie k H10 AABBCCDD")
        let joined = LocalizedMessage("Event clip: ") + LocalizedMessage("The available recording has been closed.")
        XCTAssertTrue(joined.text(using: AppLocalization(language: "sk")).hasPrefix("Záznam udalosti: "))
    }

    func testThemesAndLanguageFallback() {
        XCTAssertNil(AppTheme.system.colorScheme)
        XCTAssertEqual(AppTheme.light.colorScheme, .light)
        XCTAssertEqual(AppTheme.dark.colorScheme, .dark)
        XCTAssertEqual(AppLocalization(language: "invalid").languageCode, AppLocalization(language: "system").languageCode)
        XCTAssertNil(AppTheme(rawValue: "invalid"))
    }

    func testLiveActivityCarriesStatusAndExplicitLanguage() throws {
        let state = EcgActivityAttributes.ContentState(isEventRecording: false, currentHR: 72,
                                                        recordingStatus: "Pripojené", canMarkEvent: true, languageCode: "sk")
        let restored = try JSONDecoder().decode(EcgActivityAttributes.ContentState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(restored, state)
        XCTAssertEqual(restored.languageCode, "sk")
        XCTAssertEqual(AppLocalization(language: restored.languageCode).text("Mark Event"), "Označiť udalosť")
    }
}
