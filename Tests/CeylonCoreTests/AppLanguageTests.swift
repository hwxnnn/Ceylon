import XCTest
@testable import CeylonCore

final class AppLanguageTests: XCTestCase {
    func testReadsAppPreferencesIncludingRegions() {
        XCTAssertEqual(AppLanguage(preferences: nil), .system)
        XCTAssertEqual(AppLanguage(preferences: []), .system)
        XCTAssertEqual(AppLanguage(preferences: ["ko-KR", "en-KR"]), .korean)
        XCTAssertEqual(AppLanguage(preferences: ["en-KR", "ko-KR"]), .english)
        XCTAssertEqual(AppLanguage(preferences: ["fr-FR"]), .system)
        for language in AppLanguage.allCases { XCTAssertEqual(AppLanguage(preferences: language.preferences), language) }
    }

    func testChoosesTheLocalizationForTheNextLaunch() {
        XCTAssertEqual(AppLanguage.system.localization(systemPreferences: ["en-KR", "ko-KR"]), "en")
        XCTAssertEqual(AppLanguage.system.localization(systemPreferences: ["ko-KR", "en-KR"]), "ko")
        XCTAssertEqual(AppLanguage.korean.localization(systemPreferences: ["en-KR"]), "ko")
        XCTAssertEqual(AppLanguage.english.localization(systemPreferences: ["ko-KR"]), "en")
    }
}
