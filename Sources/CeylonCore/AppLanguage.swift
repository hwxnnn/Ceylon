import Foundation

/// The app's display language. This is the per-app setting macOS keeps, so it matches Language & Region in System Settings.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case korean = "ko"

    static let defaultsKey = "AppleLanguages"

    var id: String { rawValue }

    /// Languages are listed by their own names, so they can be found from either one.
    var title: String {
        switch self {
        case .system: String(localized: "System Default")
        case .english: "English"
        case .korean: "한국어"
        }
    }

    /// Reads the app's own preference, such as "ko-KR". Without one, the app follows the system.
    init(preferences: [String]?) {
        let code = preferences?.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        self = code.flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    var preferences: [String]? { self == .system ? nil : [rawValue] }

    /// The localization the app opens in, given the system's preferred languages.
    func localization(systemPreferences: [String]) -> String {
        let available = Self.allCases.compactMap(\.preferences).flatMap { $0 }
        return Bundle.preferredLocalizations(from: available, forPreferences: preferences ?? systemPreferences).first ?? "en"
    }
}
