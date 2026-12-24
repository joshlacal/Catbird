import Foundation

/// The language of Catbird's own text on this device, separate from each account's reading languages.
///
/// iOS and macOS offer this choice for every app in their settings and keep it in the app's own defaults.
/// Catbird reads and writes the same entry and keeps no copy, so the latest choice wins wherever it was made.
struct InterfaceLanguagePreferences {
  private static let key = "AppleLanguages"

  var defaults = UserDefaults.standard
  var domain = Bundle.main.bundleIdentifier ?? ""

  /// `"system"`, one of `availableLanguages()`, or a stored language this version has no translation for.
  var selectedLanguage: String {
    // Asking `defaults` for the key would also find the languages of the device.
    let stored = defaults.persistentDomain(forName: domain)?[Self.key] as? [String]
    guard let language = stored?.first else { return "system" }
    return Self.translation(for: language) ?? language
  }

  /// Whether Catbird has to start again before it shows the chosen language.
  var needsRestart: Bool {
    let languages = defaults.stringArray(forKey: Self.key)
    let next = Bundle.preferredLocalizations(from: Self.availableLanguages(), forPreferences: languages).first
    return next != Bundle.main.preferredLocalizations.first
  }

  func select(_ language: String) {
    if language == "system" {
      defaults.removeObject(forKey: Self.key)
    } else {
      defaults.set([language], forKey: Self.key)
    }
  }

  /// The languages Catbird is translated into, in the order of their names in `locale`.
  static func availableLanguages(orderedFor locale: Locale = .current) -> [String] {
    let codes = Bundle.main.localizations + [Bundle.main.developmentLocalization].compactMap { $0 }
    return Set(codes.filter { $0 != "Base" && !$0.isEmpty })
      .map { (code: $0, name: locale.localizedString(forIdentifier: $0) ?? $0) }
      .sorted { $0.name.compare($1.name, options: .caseInsensitive, locale: locale) == .orderedAscending }
      .map(\.code)
  }

  /// The system stores a region too, such as "fr-US", where Catbird's translation is called "fr".
  private static func translation(for language: String) -> String? {
    let code = Locale.Language(identifier: language).languageCode
    // A language without a translation is matched to the app's default language, so compare the two.
    return Bundle.preferredLocalizations(from: availableLanguages(), forPreferences: [language])
      .first { Locale.Language(identifier: $0).languageCode == code }
  }
}
