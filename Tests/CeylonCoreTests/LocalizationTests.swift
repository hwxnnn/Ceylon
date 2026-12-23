import XCTest
@testable import CeylonCore

final class LocalizationTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Each source string with its Korean translation, leaving out names that stay the same.
    private func translations() throws -> [String: String?] {
        let data = try Data(contentsOf: root.appendingPathComponent("Ceylon/Localizable.xcstrings"))
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
        return strings.filter { $0.value["shouldTranslate"] as? Bool != false }.mapValues { entry in
            let korean = (entry["localizations"] as? [String: Any])?["ko"] as? [String: Any]
            return (korean?["stringUnit"] as? [String: Any])?["value"] as? String
        }
    }

    func testEveryStringHasAKoreanTranslationWithTheSamePlaceholders() throws {
        let translations = try translations()
        XCTAssertGreaterThan(translations.count, 150)
        for (source, korean) in translations {
            let korean = korean ?? ""
            XCTAssertFalse(korean.isEmpty, "No Korean translation: \(source)")
            XCTAssertEqual(placeholders(korean), placeholders(source), source)
            XCTAssertFalse(korean.contains("잠자기"), "Say 깨우기 instead: \(korean)")
        }
    }

    /// The helper has no access to the catalog, so the app looks up its messages. A number becomes %@.
    func testHelperMessagesAreInTheCatalog() throws {
        let known = Set(try translations().keys)
        var count = 0
        for file in ["Helper/main.swift", "Helper/PowerSettings.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for match in source.matches(of: #/(?:failure|reply)\("(.+)"\)/#) {
                count += 1
                let message = String(match.output.1).replacing(#/\\\(.+?\)+(?=\))/#, with: "%@")
                XCTAssertTrue(known.contains(message), "Not in the catalog: \(message)")
            }
        }
        XCTAssertGreaterThanOrEqual(count, 7)
    }

    /// Logs stay in English, so every translated message must lead back to its source.
    func testTranslatedMessagesTurnBackIntoEnglish() throws {
        let translations = try translations().compactMapValues { $0 }
        let english = EnglishText(translations: translations)
        func filled(_ text: String) -> String { text.replacing("%@", with: "x7").replacing("%d", with: "42").replacing("%lld", with: "42") }
        for (source, korean) in translations where source.contains(". ") || source.hasSuffix(".") || source.hasPrefix("The script") {
            XCTAssertEqual(english(filled(korean)), filled(source))
        }
        let lines = ["Cursor’s hooks file has an unsupported format. Existing hooks were left unchanged.", "macOS couldn’t start the keep-awake session. Try again."]
        XCTAssertEqual(english(lines.compactMap { translations[$0] }.joined(separator: "\n")), lines.joined(separator: "\n"))
        XCTAssertEqual(english("The file doesn’t exist."), "The file doesn’t exist.")
    }

    private func placeholders(_ text: String) -> [String] { text.matches(of: #/%(?:@|d|lld)/#).map { String($0.output) } }
}
