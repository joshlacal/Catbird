import Foundation

/// Per-account default posting language preference for the post composer and inline replies.
enum ComposerLanguagePreference {
  static let defaultLanguageKey = "defaultComposerLanguage"

  static func scopedDefaultLanguageKey(for accountDID: String) -> String? {
    guard !accountDID.isEmpty else { return nil }
    return AppSettingsModel.scopedKey(defaultLanguageKey, accountDID: accountDID)
  }

  static func defaultLanguage(
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) -> String? {
    guard let key = scopedDefaultLanguageKey(for: accountDID) else { return nil }
    guard let value = defaults.string(forKey: key), !value.isEmpty else { return nil }
    return value
  }

  static func setDefaultLanguage(
    _ languageCode: String?,
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) {
    guard let key = scopedDefaultLanguageKey(for: accountDID) else { return }
    let trimmed = languageCode?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmed, !trimmed.isEmpty {
      defaults.set(trimmed, forKey: key)
    } else {
      defaults.removeObject(forKey: key)
    }
  }

  static func clear(for accountDID: String, in defaults: UserDefaults = .standard) {
    guard let key = scopedDefaultLanguageKey(for: accountDID) else { return }
    defaults.removeObject(forKey: key)
  }

  /// Removes the legacy unscoped global key from `defaults`.
  static func removeLegacyGlobalPreference(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: defaultLanguageKey)
  }
}

/// Per-account recently used reading languages list shown in Language Settings.
enum RecentLanguagesStore {
  static let recentLanguagesKey = "recentLanguages"

  static func scopedKey(for accountDID: String) -> String? {
    guard !accountDID.isEmpty else { return nil }
    return AppSettingsModel.scopedKey(recentLanguagesKey, accountDID: accountDID)
  }

  static func load(
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) -> [String] {
    guard let key = scopedKey(for: accountDID),
      let data = defaults.data(forKey: key),
      let languages = try? JSONDecoder().decode([String].self, from: data)
    else {
      return []
    }
    return languages
  }

  static func save(
    _ languages: [String],
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) {
    guard let key = scopedKey(for: accountDID) else { return }
    if let data = try? JSONEncoder().encode(languages) {
      defaults.set(data, forKey: key)
    }
  }

  static func clear(for accountDID: String, in defaults: UserDefaults = .standard) {
    guard let key = scopedKey(for: accountDID) else { return }
    defaults.removeObject(forKey: key)
  }

  /// Removes the legacy unscoped global key from `defaults`.
  static func removeLegacyGlobalStore(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: recentLanguagesKey)
  }
}

/// Per-account search history for CAR repository universal search.
enum RepositorySearchHistoryStore {
  static let searchHistoryKey = "RepositorySearchHistory"

  static func scopedKey(for accountDID: String) -> String? {
    guard !accountDID.isEmpty else { return nil }
    return AppSettingsModel.scopedKey(searchHistoryKey, accountDID: accountDID)
  }

  static func load(
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) -> [String] {
    guard let key = scopedKey(for: accountDID) else { return [] }
    return defaults.stringArray(forKey: key) ?? []
  }

  static func save(
    _ history: [String],
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) {
    guard let key = scopedKey(for: accountDID) else { return }
    defaults.set(history, forKey: key)
  }

  static func clear(for accountDID: String, in defaults: UserDefaults = .standard) {
    guard let key = scopedKey(for: accountDID) else { return }
    defaults.removeObject(forKey: key)
  }

  /// Removes the legacy unscoped global key from `defaults`.
  static func removeLegacyGlobalStore(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: searchHistoryKey)
  }
}
