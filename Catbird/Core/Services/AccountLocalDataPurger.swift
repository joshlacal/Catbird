import CatbirdShared
import Foundation
import Intents
import OSLog

/// How much of an account's on-device data a purge erases.
enum AccountLocalDataPurgeScope: Sendable {
  /// Caches the app can fetch again: the MLS image cache, chat contact profiles
  /// cached for notification names, cached chat notification avatars, and Siri
  /// interaction donations. Used when a session ended on its own (a failed or
  /// revoked token refresh) and another account signs in: the ended account stays
  /// listed and can sign back in, so data only this device holds must survive.
  case rebuildableCachesOnly
  /// Everything in `rebuildableCachesOnly` plus Ask Catbird conversation
  /// history and queued composer outbox drafts, which exist only on this
  /// device. Used when the user signs out, removes the account, or deletes it.
  case allLocalData
}

/// The one place that erases an account's private on-device caches when the
/// account leaves the device. Callers name the scope; see
/// `AccountLocalDataPurgeScope`. Every step is scoped to `accountDID`, so other
/// signed-in accounts keep their data. Add new per-account stores here, under
/// the scope that matches whether the network can rebuild them.
enum AccountLocalDataPurger {
  private static let logger = Logger(subsystem: "blue.catbird", category: "AccountLocalDataPurger")

  static func purge(
    accountDID: String,
    scope: AccountLocalDataPurgeScope,
    copilotHistory: CopilotHistoryStore = .shared,
    profileCache: ProfileCacheDatabase = .shared,
    imageCache: MLSImageCache = .shared,
    chatAvatars: ChatAvatarStore = .shared,
    circleKeyStoreRegistry: CircleKeyStoreRegistry = .shared,
    multiAccountSessionClients: MultiAccountSessionClientProvider = .shared,
    crossAccountEngagementStore: IsolatedCrossAccountEngagementStore = .shared,
    defaults: UserDefaults = .standard,
    askCatbirdSettings: AskCatbirdSettings? = nil,
    composerOutbox: ComposerOutbox? = nil,
    cleanupOutboxMedia: (@MainActor @Sendable (Set<String>) -> Void)? = nil,
    refreshBackgroundTasks: (@MainActor @Sendable () -> Void)? = nil,
    deleteSiriInteractions: @Sendable (String) async -> Void = Self.defaultDeleteSiriInteractions
  ) async {
    guard !accountDID.isEmpty else { return }
    await imageCache.purge(for: accountDID)
    await profileCache.clear(accountDID: accountDID)
    await chatAvatars.clear(accountDID: accountDID)
    await circleKeyStoreRegistry.invalidate(accountDID: accountDID)
    await multiAccountSessionClients.invalidate(accountDID: accountDID)
    await crossAccountEngagementStore.clear(accountDID: accountDID)
    if let accountDidHash = ChatAvatarFiles.accountDidHash(for: accountDID) {
      await deleteSiriInteractions(accountDidHash)
    }
    if scope == .allLocalData {
      await copilotHistory.clear(accountDID: accountDID)
      ChatSmartReplyPreference.clear(for: accountDID, in: defaults)
      CommunityExampleHideStore.erase(viewerDID: accountDID, in: defaults)
      CommunityShortcutStore.erase(viewerDID: accountDID, in: defaults)
      CommunityReviewReceiptStore.clear(accountDID: accountDID, in: defaults)
      OnboardingManager.eraseWelcomeProgress(accountDID: accountDID, in: defaults)
      PreviousSetupNotice.erase(accountDID: accountDID, in: defaults)
      ComposerLanguagePreference.clear(for: accountDID, in: defaults)
      RecentLanguagesStore.clear(for: accountDID, in: defaults)
      RepositorySearchHistoryStore.clear(for: accountDID, in: defaults)
      CircleStoryLocalStore(accountDID: accountDID, defaults: defaults).erase()
      CopilotRoutePreference(defaults: defaults).clearOverride(for: accountDID)
      if let askCatbirdSettings {
        await askCatbirdSettings.clear(for: accountDID)
      } else {
        AskCatbirdSettings.clear(for: accountDID, in: defaults)
        if defaults === UserDefaults.standard {
          await MainActor.run {
            AskCatbirdSettings.shared.notifyPreferencesChanged()
          }
        }
      }
      let outbox = await MainActor.run { composerOutbox ?? ComposerOutbox.shared }
      await outbox.ensureLoaded()
      await MainActor.run {
        let cleanup = cleanupOutboxMedia ?? Self.defaultCleanupOutboxMedia
        outbox.removeAll(accountDID: accountDID, cleanupMedia: cleanup)
      }
      await outbox.flushPersistence()
    } else {
      let outbox = await MainActor.run { composerOutbox ?? ComposerOutbox.shared }
      await outbox.ensureLoaded()
    }
    await MainActor.run {
      (refreshBackgroundTasks ?? Self.defaultRefreshBackgroundTasks)()
    }
  }

  @MainActor
  static func defaultCleanupOutboxMedia(_ mediaURLs: Set<String>) {
    guard !mediaURLs.isEmpty else { return }
    let persistence = AppStateManager.shared.modelContainerState.container.map {
      DraftPersistence(modelContext: $0.mainContext)
    }
    let janitor = DraftImageFileJanitor.standard(
      persistence: persistence,
      recoveryDefaults: .standard
    )
    Task.detached(priority: .utility) {
      _ = await janitor.removeUnreferenced(mediaURLs)
    }
  }

  @MainActor
  static func defaultRefreshBackgroundTasks() {
    #if os(iOS)
      BGTaskSchedulerManager.schedule()
    #endif
  }

  static func defaultDeleteSiriInteractions(accountDidHash: String) async {
    do {
      try await INInteraction.delete(with: accountDidHash)
    } catch {
      logger.debug(
        "Could not delete Siri interactions for departed account: \(error.localizedDescription, privacy: .public)")
    }
  }
}

/// One-time upgrade cleanup for builds predating account-scoped avatar caching and grouped Siri
/// donations: removes legacy unscoped files in `<AppGroup>/chat-avatars/` and clears pre-migration
/// ungrouped `INInteraction` records once.
enum ChatAvatarPrivacyMigration {
  static let completedDefaultsKey = "chatAvatarScopedCacheAndSiriMigrationV1"
  private static let logger = Logger(subsystem: "blue.catbird", category: "ChatAvatarPrivacyMigration")

  static func runInBackground() {
    Task.detached(priority: .utility) {
      await runIfNeeded()
    }
  }

  static func runIfNeeded(
    container: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName),
    defaults: UserDefaults = UserDefaults(suiteName: MLSAccountPreferenceKeys.appGroupSuiteName) ?? .standard,
    deleteAllInteractions: @Sendable () async throws -> Void = { try await INInteraction.deleteAll() }
  ) async {
    guard !defaults.bool(forKey: completedDefaultsKey) else { return }

    var legacyRemoved = true
    if let container {
      let legacyDir = ChatAvatarFiles.legacyDirectory(in: container)
      if FileManager.default.fileExists(atPath: legacyDir.path) {
        do {
          try FileManager.default.removeItem(at: legacyDir)
        } catch {
          legacyRemoved = false
          logger.error(
            "Failed to remove legacy chat-avatars directory: \(error.localizedDescription, privacy: .public)")
        }
      }
    }

    var interactionsCleared = true
    do {
      try await deleteAllInteractions()
    } catch {
      interactionsCleared = false
      logger.error("Failed to clear pre-migration Siri interactions: \(error.localizedDescription, privacy: .public)")
    }

    if legacyRemoved && interactionsCleared {
      defaults.set(true, forKey: completedDefaultsKey)
    }
  }
}

/// One-time upgrade cleanup removing the legacy unscoped `chat.smartReply.encryptedChats`
/// global key without migrating it to any account, so no account gains silent consent.
enum LegacySmartReplyPreferenceMigration {
  static let completedDefaultsKey = "chatSmartReplyLegacyGlobalKeyRemovedV1"

  static func runIfNeeded(defaults: UserDefaults = .standard) {
    guard !defaults.bool(forKey: completedDefaultsKey) else { return }
    ChatSmartReplyPreference.removeLegacyGlobalPreference(in: defaults)
    defaults.set(true, forKey: completedDefaultsKey)
  }
}

/// One-time upgrade cleanup removing the legacy unscoped `defaultComposerLanguage`,
/// `recentLanguages`, and `RepositorySearchHistory` global keys. When exactly one
/// account DID is supplied, `defaultComposerLanguage` is migrated to that sole account;
/// multi-account devices clear all legacy global keys without copying across accounts.
/// When the known account list cannot be read (`nil`), legacy keys and the completion
/// marker are left untouched so migration can run once the list is available.
enum LegacyLanguageRepoSearchMigration {
  static let completedDefaultsKey = "legacyLanguageAndRepoSearchGlobalKeysRemovedV1"

  static func runIfNeeded(
    appGroupDefaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    defaults: UserDefaults = .standard
  ) {
    let knownAccountDIDs = appGroupDefaults?.stringArray(
      forKey: AppGroupConstants.UserDefaultsKeys.knownAccountDIDs
    )
    runIfNeeded(signedInAccountDIDs: knownAccountDIDs, defaults: defaults)
  }

  static func runIfNeeded(
    signedInAccountDIDs: [String]?,
    defaults: UserDefaults = .standard
  ) {
    guard !defaults.bool(forKey: completedDefaultsKey) else { return }
    guard let signedInAccountDIDs else { return }

    let uniqueDIDs = Array(Set(signedInAccountDIDs.filter { !$0.isEmpty }))
    if uniqueDIDs.count == 1,
      let soleAccountDID = uniqueDIDs.first,
      let legacyDefaultLanguage = defaults.string(
        forKey: ComposerLanguagePreference.defaultLanguageKey
      ),
      !legacyDefaultLanguage.isEmpty,
      ComposerLanguagePreference.defaultLanguage(for: soleAccountDID, in: defaults) == nil
    {
      ComposerLanguagePreference.setDefaultLanguage(
        legacyDefaultLanguage,
        for: soleAccountDID,
        in: defaults
      )
    }

    ComposerLanguagePreference.removeLegacyGlobalPreference(in: defaults)
    RecentLanguagesStore.removeLegacyGlobalStore(in: defaults)
    RepositorySearchHistoryStore.removeLegacyGlobalStore(in: defaults)
    defaults.set(true, forKey: completedDefaultsKey)
  }
}
