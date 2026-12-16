import Foundation

/// The interface language. Without a choice of its own the app follows the system.
///
/// The choice is kept where System Settings > Language & Region > Applications keeps it too, so
/// both always agree. macOS reads it when the app starts, for menus, dates and system panels
/// alike, which is why a change needs a restart.
enum Language: String, CaseIterable {
    case system = "", english = "en", simplifiedChinese = "zh-Hans"

    private static let key = "AppleLanguages"

    /// Languages go by their own names, so that they can be found from any language.
    var title: String {
        switch self {
        case .system: L("Same as System")
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    /// The choice stored in the app's own preferences.
    static func chosen(in domain: String? = Bundle.main.bundleIdentifier) -> Language {
        guard let domain,
              let languages = UserDefaults.standard.persistentDomain(forName: domain)?[key] as? [String],
              !languages.isEmpty else { return .system }
        return Language(rawValue: translation(for: languages)) ?? .system
    }

    static func choose(_ language: Language, in domain: String? = Bundle.main.bundleIdentifier) {
        guard let domain else { return }
        let defaults = UserDefaults.standard
        var values = defaults.persistentDomain(forName: domain) ?? [:]
        values[key] = language == .system ? nil : [language.rawValue]
        defaults.setPersistentDomain(values, forName: domain)
    }

    /// The translation the app uses after a restart with this choice.
    func translation(systemLanguages: [String] = Self.systemLanguages) -> String {
        self == .system ? Self.translation(for: systemLanguages) : rawValue
    }

    /// The translation in use since the app was started.
    static var current: String { Bundle.main.preferredLocalizations.first ?? english.rawValue }

    private static func translation(for languages: [String]) -> String {
        Bundle.preferredLocalizations(from: [english.rawValue, simplifiedChinese.rawValue],
                                      forPreferences: languages).first ?? english.rawValue
    }

    /// The system's languages, leaving out the app's own choice.
    private static var systemLanguages: [String] {
        CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser,
                               kCFPreferencesAnyHost) as? [String] ?? []
    }
}
