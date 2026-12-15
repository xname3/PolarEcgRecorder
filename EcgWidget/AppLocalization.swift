import Foundation

/// Explicit bundle selection supports in-app language changes without changing
/// Apple's global language preferences or recreating the navigation hierarchy.
nonisolated struct AppLocalization: Equatable {
    static let preferenceKey = "appLanguage"
    let languageCode: String
    private static let bundles: [String: Bundle] = ["en", "sk"].reduce(into: [:]) { result, language in
        if let path = Bundle.main.path(forResource: language, ofType: "lproj") {
            result[language] = Bundle(path: path)
        }
    }

    init(language: String? = nil) {
        let choice = language ?? "system"
        languageCode = ["en", "sk"].contains(choice) ? choice
            : (Bundle.main.preferredLocalizations.first == "sk" ? "sk" : "en")
    }

    static var current: Self {
        Self(language: UserDefaults.standard.string(forKey: preferenceKey))
    }

    var locale: Locale {
        var components = Locale.Components(locale: .current)
        components.languageComponents.languageCode = Locale.LanguageCode(languageCode)
        return Locale(components: components)
    }

    func text(_ value: String.LocalizationValue) -> String {
        String(localized: value, bundle: Self.bundles[languageCode] ?? .main, locale: locale)
    }
}

/// Keep message arguments until presentation so pending connection errors and
/// timeouts also follow a language change. This does not restart sensor work.
nonisolated struct LocalizedMessage: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    private var parts: [String.LocalizationValue]
    init(_ value: String.LocalizationValue) { parts = [value] }
    init(stringLiteral value: String) { parts = [String.LocalizationValue(stringLiteral: value)] }
    init(stringInterpolation: String.LocalizationValue.StringInterpolation) {
        parts = [String.LocalizationValue(stringInterpolation: stringInterpolation)]
    }
    func text(using localization: AppLocalization) -> String { parts.map(localization.text).joined() }
    var localized: String { text(using: .current) }
    var isEmpty: Bool { localized.isEmpty }
    static func + (lhs: Self, rhs: Self) -> Self {
        var result = lhs; result.parts += rhs.parts; return result
    }
}
