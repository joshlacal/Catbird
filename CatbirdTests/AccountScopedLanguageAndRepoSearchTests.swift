import CatbirdShared
import Foundation
import Petrel
import SwiftData
import Testing
@testable import Catbird

@Suite("Account-scoped composer language and repository search", .serialized)
struct AccountScopedLanguageAndRepoSearchTests {
  private let accountA = "did:plc:lang-repo-account-a"
  private let accountB = "did:plc:lang-repo-account-b"

  private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
    let suiteName = "AccountScopedLanguageAndRepoSearchTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    return (defaults, suiteName)
  }

  @Test("ComposerLanguagePreference isolates accounts and refuses empty account DIDs")
  func composerLanguagePreferenceIsolationAndEmptyDIDGuardrail() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // Legacy unscoped global key must not leak into any account.
    defaults.set("fr", forKey: ComposerLanguagePreference.defaultLanguageKey)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == nil)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: defaults) == nil)
    #expect(ComposerLanguagePreference.defaultLanguage(for: "", in: defaults) == nil)

    // Empty DID refuses writes and does not overwrite the global key.
    ComposerLanguagePreference.setDefaultLanguage("de", for: "", in: defaults)
    #expect(defaults.string(forKey: ComposerLanguagePreference.defaultLanguageKey) == "fr")
    #expect(ComposerLanguagePreference.defaultLanguage(for: "", in: defaults) == nil)

    // Saving for Account A leaves Account B unset.
    ComposerLanguagePreference.setDefaultLanguage("ja", for: accountA, in: defaults)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == "ja")
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: defaults) == nil)

    // Clearing Account A preserves Account B.
    ComposerLanguagePreference.setDefaultLanguage("es", for: accountB, in: defaults)
    ComposerLanguagePreference.clear(for: accountA, in: defaults)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == nil)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: defaults) == "es")
  }

  @MainActor
  @Test("Composer language preference and inline reply auto-detection are isolated per account")
  func postComposerLanguagePreferenceAndInlineReplyAutoDetectionIsolation() async throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let clientA = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let clientB = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let stateA = AppState(userDID: accountA, client: clientA)
    let stateB = AppState(userDID: accountB, client: clientB)
    // Settings ignore edits until the account's saved row has loaded.
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    container.mainContext.insert(AppSettingsModel(accountDID: accountB))
    try container.mainContext.save()
    defer { withExtendedLifetime(container) {} }
    stateB.initializePreferencesManager(with: container.mainContext)
    for _ in 0..<150 where !stateB.appSettings.canEditPersistedSettings {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(stateB.appSettings.canEditPersistedSettings)
    stateB.appSettings.primaryLanguage = "es"
    #expect(stateB.appSettings.primaryLanguage == "es")

    let composerA = PostComposerViewModel(appState: stateA)
    composerA.selectedLanguages = [LanguageCodeContainer(languageCode: "ja")]
    composerA.saveDefaultLanguagePreference(defaults: defaults)

    let reloadedA = PostComposerViewModel(appState: stateA)
    await reloadedA.loadUserLanguagePreference(defaults: defaults)
    #expect(reloadedA.selectedLanguages.first?.lang.languageCode?.identifier == "ja")

    let composerB = PostComposerViewModel(appState: stateB)
    await composerB.loadUserLanguagePreference(defaults: defaults)
    #expect(composerB.selectedLanguages.first?.lang.languageCode?.identifier == "es")

    let sampleReply = "This is a sufficiently long inline reply for language detection."
    #expect(!reloadedA.shouldAutoDetectInlineReplyLanguage(for: sampleReply, defaults: defaults))
    #expect(composerB.shouldAutoDetectInlineReplyLanguage(for: sampleReply, defaults: defaults))
  }

  @MainActor
  @Test("LanguageManager isolates recentLanguages per account DID and refuses empty DID writes")
  func languageManagerRecentLanguagesIsolation() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let emptyManager = LanguageManager(preferencesManager: nil, accountDID: "", defaults: defaults)
    emptyManager.addToRecentLanguages("ja")
    #expect(defaults.data(forKey: RecentLanguagesStore.recentLanguagesKey) == nil)
    #expect(RecentLanguagesStore.load(for: "", in: defaults).isEmpty)

    let managerA = LanguageManager(preferencesManager: nil, accountDID: accountA, defaults: defaults)
    managerA.addToRecentLanguages("ja")
    managerA.addToRecentLanguages("ko")
    #expect(managerA.recentlyUsedLanguages == ["ko", "ja"])

    let managerB = LanguageManager(preferencesManager: nil, accountDID: accountB, defaults: defaults)
    #expect(managerB.recentlyUsedLanguages.isEmpty)
    managerB.addToRecentLanguages("fr")
    #expect(managerB.recentlyUsedLanguages == ["fr"])

    // Recreating LanguageManager after switching back to Account A loads Account A's list.
    let reloadedA = LanguageManager(preferencesManager: nil, accountDID: accountA, defaults: defaults)
    #expect(reloadedA.recentlyUsedLanguages == ["ko", "ja"])
  }

  @MainActor
  @Test("RepositorySearchHistoryStore and UniversalSearchViewModel isolate history per account DID")
  func repositorySearchHistoryIsolation() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // Empty DID refuses writes and returns empty history.
    RepositorySearchHistoryStore.save(["secret"], for: "", in: defaults)
    #expect(defaults.stringArray(forKey: RepositorySearchHistoryStore.searchHistoryKey) == nil)
    #expect(RepositorySearchHistoryStore.load(for: "", in: defaults).isEmpty)

    RepositorySearchHistoryStore.save(["art", "sakura"], for: accountA, in: defaults)
    RepositorySearchHistoryStore.save(["swift", "atproto"], for: accountB, in: defaults)

    let viewModelA = UniversalSearchViewModel(
      repositoryID: UUID(),
      accountDID: accountA,
      defaults: defaults
    )
    let viewModelB = UniversalSearchViewModel(
      repositoryID: UUID(),
      accountDID: accountB,
      defaults: defaults
    )
    #expect(viewModelA.searchHistory == ["art", "sakura"])
    #expect(viewModelB.searchHistory == ["swift", "atproto"])

    viewModelA.clearSearchHistory()
    #expect(viewModelA.searchHistory.isEmpty)
    #expect(RepositorySearchHistoryStore.load(for: accountA, in: defaults).isEmpty)
    #expect(RepositorySearchHistoryStore.load(for: accountB, in: defaults) == ["swift", "atproto"])
  }

  @Test("Legacy migration removes unscoped keys without cross-account copy on multi-account devices")
  func legacyMigrationClearsWithoutCopyOnMultiAccountDevice() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set("ja", forKey: ComposerLanguagePreference.defaultLanguageKey)
    let encodedRecent = try JSONEncoder().encode(["ja", "en"])
    defaults.set(encodedRecent, forKey: RecentLanguagesStore.recentLanguagesKey)
    defaults.set(["query1"], forKey: RepositorySearchHistoryStore.searchHistoryKey)

    LegacyLanguageRepoSearchMigration.runIfNeeded(
      signedInAccountDIDs: [accountA, accountB],
      defaults: defaults
    )

    #expect(defaults.object(forKey: ComposerLanguagePreference.defaultLanguageKey) == nil)
    #expect(defaults.object(forKey: RecentLanguagesStore.recentLanguagesKey) == nil)
    #expect(defaults.object(forKey: RepositorySearchHistoryStore.searchHistoryKey) == nil)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == nil)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: defaults) == nil)
    #expect(
      defaults.bool(forKey: LegacyLanguageRepoSearchMigration.completedDefaultsKey)
    )
  }

  @Test("Legacy migration migrates defaultComposerLanguage once when only one account is signed in")
  func legacyMigrationMigratesSingleAccountAndRunsOnce() throws {
    let (defaults, suiteName) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set("ja", forKey: ComposerLanguagePreference.defaultLanguageKey)
    let encodedRecent = try JSONEncoder().encode(["ja"])
    defaults.set(encodedRecent, forKey: RecentLanguagesStore.recentLanguagesKey)
    defaults.set(["query1"], forKey: RepositorySearchHistoryStore.searchHistoryKey)

    LegacyLanguageRepoSearchMigration.runIfNeeded(
      signedInAccountDIDs: [accountA],
      defaults: defaults
    )

    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == "ja")
    #expect(defaults.object(forKey: ComposerLanguagePreference.defaultLanguageKey) == nil)
    #expect(defaults.object(forKey: RecentLanguagesStore.recentLanguagesKey) == nil)
    #expect(defaults.object(forKey: RepositorySearchHistoryStore.searchHistoryKey) == nil)
    #expect(
      defaults.bool(forKey: LegacyLanguageRepoSearchMigration.completedDefaultsKey)
    )

    // Subsequent runs are no-ops because the completion marker is recorded.
    defaults.set("fr", forKey: ComposerLanguagePreference.defaultLanguageKey)
    LegacyLanguageRepoSearchMigration.runIfNeeded(
      signedInAccountDIDs: [accountB],
      defaults: defaults
    )
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: defaults) == nil)
    #expect(defaults.string(forKey: ComposerLanguagePreference.defaultLanguageKey) == "fr")
  }

  @Test("Launch migration skips unreadable App Group lists and keeps default for one known account")
  func launchMigrationUnreadableListThenSingleAccount() throws {
    let (defaults, defaultsSuite) = try makeIsolatedDefaults()
    let (appGroupDefaults, appGroupSuite) = try makeIsolatedDefaults()
    defer {
      defaults.removePersistentDomain(forName: defaultsSuite)
      appGroupDefaults.removePersistentDomain(forName: appGroupSuite)
    }

    defaults.set("ja", forKey: ComposerLanguagePreference.defaultLanguageKey)
    let encodedRecent = try JSONEncoder().encode(["ja"])
    defaults.set(encodedRecent, forKey: RecentLanguagesStore.recentLanguagesKey)
    defaults.set(["query1"], forKey: RepositorySearchHistoryStore.searchHistoryKey)

    // Unreadable App Group defaults (nil or missing knownAccountDIDs key) changes nothing.
    LegacyLanguageRepoSearchMigration.runIfNeeded(appGroupDefaults: nil, defaults: defaults)
    LegacyLanguageRepoSearchMigration.runIfNeeded(
      appGroupDefaults: appGroupDefaults,
      defaults: defaults
    )
    #expect(defaults.string(forKey: ComposerLanguagePreference.defaultLanguageKey) == "ja")
    #expect(defaults.data(forKey: RecentLanguagesStore.recentLanguagesKey) == encodedRecent)
    #expect(defaults.stringArray(forKey: RepositorySearchHistoryStore.searchHistoryKey) == ["query1"])
    #expect(!defaults.bool(forKey: LegacyLanguageRepoSearchMigration.completedDefaultsKey))

    // Once one known account is present in App Group defaults, its default language is kept.
    appGroupDefaults.set([accountA], forKey: AppGroupConstants.UserDefaultsKeys.knownAccountDIDs)
    LegacyLanguageRepoSearchMigration.runIfNeeded(
      appGroupDefaults: appGroupDefaults,
      defaults: defaults
    )
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == "ja")
    #expect(defaults.object(forKey: ComposerLanguagePreference.defaultLanguageKey) == nil)
    #expect(defaults.object(forKey: RecentLanguagesStore.recentLanguagesKey) == nil)
    #expect(defaults.object(forKey: RepositorySearchHistoryStore.searchHistoryKey) == nil)
    #expect(defaults.bool(forKey: LegacyLanguageRepoSearchMigration.completedDefaultsKey))
  }

  @Test("Launch migration clears legacy keys without copying when App Group lists two known accounts")
  func launchMigrationTwoKnownAccountsClearsWithoutCopy() throws {
    let (defaults, defaultsSuite) = try makeIsolatedDefaults()
    let (appGroupDefaults, appGroupSuite) = try makeIsolatedDefaults()
    defer {
      defaults.removePersistentDomain(forName: defaultsSuite)
      appGroupDefaults.removePersistentDomain(forName: appGroupSuite)
    }

    defaults.set("ja", forKey: ComposerLanguagePreference.defaultLanguageKey)
    let encodedRecent = try JSONEncoder().encode(["ja"])
    defaults.set(encodedRecent, forKey: RecentLanguagesStore.recentLanguagesKey)
    defaults.set(["query1"], forKey: RepositorySearchHistoryStore.searchHistoryKey)
    appGroupDefaults.set(
      [accountA, accountB],
      forKey: AppGroupConstants.UserDefaultsKeys.knownAccountDIDs
    )

    LegacyLanguageRepoSearchMigration.runIfNeeded(
      appGroupDefaults: appGroupDefaults,
      defaults: defaults
    )
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: defaults) == nil)
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: defaults) == nil)
    #expect(defaults.object(forKey: ComposerLanguagePreference.defaultLanguageKey) == nil)
    #expect(defaults.object(forKey: RecentLanguagesStore.recentLanguagesKey) == nil)
    #expect(defaults.object(forKey: RepositorySearchHistoryStore.searchHistoryKey) == nil)
    #expect(defaults.bool(forKey: LegacyLanguageRepoSearchMigration.completedDefaultsKey))
  }
}
