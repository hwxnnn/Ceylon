import Foundation
import os

/// Unified logging for diagnosing user reports: `log show --predicate 'subsystem == "com.hwxnnn.ceylon"'`.
enum Log {
    static let app = Logger(subsystem: HelperIdentity.app, category: "app")
    static let power = Logger(subsystem: HelperIdentity.app, category: "power")
    static let helper = Logger(subsystem: HelperIdentity.app, category: "helper")
    static let automation = Logger(subsystem: HelperIdentity.app, category: "automation")

    /// Messages are written for the user, in their language. Logs stay in English so they can be searched.
    static let english: EnglishText = {
        guard let language = Bundle.main.preferredLocalizations.first, language != "en",
              let file = Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language),
              let translations = NSDictionary(contentsOf: file) as? [String: String] else { return EnglishText(translations: [:]) }
        return EnglishText(translations: translations)
    }()
}
