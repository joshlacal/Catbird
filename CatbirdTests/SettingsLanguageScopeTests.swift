import Foundation
import SwiftData
import Testing
@testable import Catbird

@Suite("Settings language scope", .serialized)
@MainActor
struct SettingsLanguageScopeTests {
  @Test("An unsupported interface selection remains intact until an explicit device choice")
  func interfaceSelectionIsDeviceScoped() {
    let suiteName = "blue.catbird.fixture.language.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(["future-locale"], forKey: "AppleLanguages")
    let preferences = InterfaceLanguagePreferences(defaults: defaults, domain: suiteName)
    let oldAccount = AppSettingsModel(accountDID: "did:plc:fixture-language-a")
    oldAccount.appLanguage = "legacy-account-locale"
    oldAccount.primaryLanguage = "es"
    oldAccount.contentLanguages = ["es", "pt-BR"]
    #expect(preferences.selectedLanguage == "future-locale")
    #expect(oldAccount.appLanguage == "legacy-account-locale")
    preferences.select("system")
    #expect(preferences.selectedLanguage == "system")
    #expect(defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] == nil)
    #expect(oldAccount.appLanguage == "legacy-account-locale")
    #expect(oldAccount.primaryLanguage == "es")
    #expect(oldAccount.contentLanguages == ["es", "pt-BR"])
  }

  @Test("Without a choice, the app language is System Default")
  func noChoiceIsSystemDefault() {
    withPreferences { preferences, _ in
      #expect(preferences.selectedLanguage == "system")
      #expect(!preferences.needsRestart)
    }
  }

  @Test(
    "A choice made in the iPhone's settings shows as Catbird's own translation",
    arguments: [("fr-US", "fr"), ("zh-Hant-HK", "zh-HK"), ("nb-US", "nb"), ("es-US", "es-419"), ("pt-BR", "pt-BR")])
  func systemChoiceIsRecognized(stored: String, translation: String) {
    withPreferences { preferences, defaults in
      defaults.set([stored, "en-US"], forKey: "AppleLanguages")
      #expect(preferences.selectedLanguage == translation)
    }
  }

  @Test("The latest choice wins, whether it was made in Catbird or in the iPhone's settings")
  func latestChoiceWins() {
    withPreferences { preferences, defaults in
      preferences.select("de")
      #expect(preferences.selectedLanguage == "de")
      defaults.set(["fr-US", "en-US"], forKey: "AppleLanguages")
      #expect(preferences.selectedLanguage == "fr")
      preferences.select("ja")
      #expect(preferences.selectedLanguage == "ja")
      defaults.removeObject(forKey: "AppleLanguages")  // "Default" in the iPhone's settings.
      #expect(preferences.selectedLanguage == "system")
    }
  }

  @Test("A new choice asks for a restart, and choosing the current language again doesn't")
  func restartIsNeededOnlyForAnotherLanguage() throws {
    let current = try #require(Bundle.main.preferredLocalizations.first)
    let other = try #require(InterfaceLanguagePreferences.availableLanguages().first { $0 != current })
    withPreferences { preferences, _ in
      preferences.select(other)
      #expect(preferences.needsRestart)
      preferences.select(current)
      #expect(!preferences.needsRestart)
    }
  }

  @Test("Languages are listed by name, in the language of the list", arguments: ["en", "de", "fr"])
  func languagesAreListedByName(language: String) {
    let locale = Locale(identifier: language)
    let names = InterfaceLanguagePreferences.availableLanguages(orderedFor: locale)
      .compactMap { locale.localizedString(forIdentifier: $0) }
    #expect(names.count > 1)
    #expect(names == names.sorted { $0.compare($1, options: .caseInsensitive, locale: locale) == .orderedAscending })
  }

  /// Runs `body` with preferences of its own, stored the way the system stores the app's language.
  private func withPreferences(_ body: (InterfaceLanguagePreferences, UserDefaults) -> Void) {
    let domain = "blue.catbird.fixture.language.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    body(InterfaceLanguagePreferences(defaults: defaults, domain: domain), defaults)
  }

  @Test("Failed local reading publication preserves other fields, backups and device language")
  func failedReadingPublicationPreservesState() async throws {
    let suiteName = "blue.catbird.fixture.reading.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let did = "did:plc:fixture-reading-a"
    defaults.set(["future-locale"], forKey: "AppleLanguages")
    let contentKey = AppSettingsModel.scopedKey("contentLanguages", accountDID: did)
    defaults.set(["en"], forKey: contentKey)
    let container = try ModelContainer(for: Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    let row = Preferences(accountDID: did)
    row.interests = ["art"]
    container.mainContext.insert(row)
    try container.mainContext.save()
    let manager = PreferencesManager(modelContext: container.mainContext)
    manager.configure(accountDID: did)
    manager.readingLanguageDefaults = defaults
    manager.readingLanguagePersistence.save = { _ in throw CocoaError(.persistentStoreOperation) }
    await #expect(throws: CocoaError.self) {
      try await manager.updateReadingLanguagePreferences(primaryLanguage: "es", contentLanguages: ["es"], expectedAccountDID: did)
    }
    let failed = try ModelContext(container).fetch(FetchDescriptor<Preferences>()).first!
    #expect(failed.primaryLanguage == "en")
    #expect(failed.interests == ["art"])
    #expect(defaults.stringArray(forKey: contentKey) == ["en"])
    #expect(defaults.stringArray(forKey: "AppleLanguages") == ["future-locale"])
    manager.readingLanguagePersistence = .live
    try await manager.updateReadingLanguagePreferences(primaryLanguage: "es", contentLanguages: ["es", "pt-BR"], expectedAccountDID: did)
    let confirmed = try ModelContext(container).fetch(FetchDescriptor<Preferences>()).first!
    #expect(confirmed.primaryLanguage == "es")
    #expect(confirmed.contentLanguages == ["es", "pt-BR"])
    #expect(confirmed.interests == ["art"])
    #expect(defaults.stringArray(forKey: contentKey) == ["es", "pt-BR"])
    #expect(defaults.stringArray(forKey: "AppleLanguages") == ["future-locale"])
    manager.configure(accountDID: "did:plc:fixture-reading-b")
    await #expect(throws: PreferencesManagerError.self) {
      try await manager.updateReadingLanguagePreferences(primaryLanguage: "fr", contentLanguages: ["fr"], expectedAccountDID: did)
    }
    #expect(defaults.stringArray(forKey: contentKey) == ["es", "pt-BR"])
  }

  @Test("Interface choices come from shipped localizations rather than reading-language options")
  func interfaceTranslationCoverage() {
    let offered = InterfaceLanguagePreferences.availableLanguages()
    let declared = Set(Bundle.main.localizations + [Bundle.main.developmentLocalization].compactMap { $0 })
    #expect(offered.allSatisfy { declared.contains($0) && $0 != "Base" })
    #expect(offered.count == Set(offered).count)
  }
}
