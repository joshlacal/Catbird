import Foundation
import Testing
@testable import Catbird

/// Per-account Smart Reply, Ask Catbird, and Copilot route preferences must
/// survive rebuildable-cache purges and clear only for the departed account on
/// a full purge.
@Suite("Account local data preference purge", .serialized)
struct AccountLocalDataPurgerPreferenceTests {
  private let accountA = "did:plc:purge-pref-account-a"
  private let accountB = "did:plc:purge-pref-account-b"

  private final class Fixture {
    let directory: URL
    let suiteName: String
    let defaults: UserDefaults
    let copilot: CopilotHistoryStore
    let profiles: Catbird.ProfileCacheDatabase
    let images: MLSImageCache
    let avatars: ChatAvatarStore
    let outboxQueueURL: URL

    init() throws {
      directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("AccountLocalDataPurgerPreferenceTests-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      suiteName = "AccountLocalDataPurgerPreferenceTests.\(UUID().uuidString)"
      defaults = try #require(UserDefaults(suiteName: suiteName))
      copilot = CopilotHistoryStore(
        baseDirectory: directory.appendingPathComponent("CopilotHistory", isDirectory: true),
        defaults: defaults
      )
      profiles = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profile_cache.db"))
      images = MLSImageCache(baseCacheDir: directory.appendingPathComponent("mls-images", isDirectory: true))
      avatars = ChatAvatarStore(container: directory) { _ in Data() }
      outboxQueueURL = directory.appendingPathComponent("composer_outbox.json")
    }

    func purge(_ accountDID: String, scope: AccountLocalDataPurgeScope) async {
      let outbox = await MainActor.run { ComposerOutbox(queueURL: outboxQueueURL) }
      await AccountLocalDataPurger.purge(
        accountDID: accountDID,
        scope: scope,
        copilotHistory: copilot,
        profileCache: profiles,
        imageCache: images,
        chatAvatars: avatars,
        defaults: defaults,
        composerOutbox: outbox,
        cleanupOutboxMedia: { _ in },
        refreshBackgroundTasks: {},
        deleteSiriInteractions: { _ in }
      )
    }

    deinit {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: directory)
    }
  }

  @MainActor
  private func seedPreferences(in defaults: UserDefaults, visitDate: Date) -> AskCatbirdSettings {
    let settings = AskCatbirdSettings(defaults: defaults)
    let routePreference = CopilotRoutePreference(defaults: defaults)
    for account in [accountA, accountB] {
      ChatSmartReplyPreference.setAllowsEncryptedChats(true, for: account, in: defaults)
      ComposerLanguagePreference.setDefaultLanguage("ja", for: account, in: defaults)
      RecentLanguagesStore.save(["ja", "en"], for: account, in: defaults)
      RepositorySearchHistoryStore.save(["catbird", "atproto"], for: account, in: defaults)
      routePreference.setRoute(.onDevice, for: account)
      settings.setShowThreadSummarizePill(true, for: account)
      settings.setShowComposerWritingTools(false, for: account)
      settings.setOfferCatchUpAfterTimeAway(true, for: account)
      settings.recordFeedVisit(for: account, at: visitDate)
    }
    return settings
  }

  @Test("Only full local data erasure removes an old setup record, and only for that account")
  @MainActor
  func previousSetupErasureIsScoped() async throws {
    let fixture = try Fixture()
    let firstKey = "onboarding.\(accountA).onboarding.pendingCommitRetry"
    let secondKey = "onboarding.\(accountB).onboarding.pendingCommitRetry"
    let bytes = Data(#"{"failedFollowDIDs":["did:plc:prior"],"failedPinnedFeedURIs":[]}"#.utf8)
    fixture.defaults.set(bytes, forKey: firstKey)
    fixture.defaults.set(bytes, forKey: secondKey)

    await fixture.purge(accountA, scope: .rebuildableCachesOnly)
    #expect(fixture.defaults.data(forKey: firstKey) == bytes)
    await fixture.purge(accountA, scope: .allLocalData)
    #expect(fixture.defaults.data(forKey: firstKey) == nil)
    #expect(fixture.defaults.data(forKey: secondKey) == bytes)
  }

  @Test("Full erasure removes interrupted and legacy Welcome drafts only for that account", arguments: [false, true])
  @MainActor
  func eraseWelcomeDraft(versioned: Bool) async throws {
    let fixture = try Fixture()
    let defaults = fixture.defaults
    let first = OnboardingManager(accountDID: accountA, userDefaults: defaults)
    let second = OnboardingManager(accountDID: accountB, userDefaults: defaults)
    let progress = WelcomeSetupProgress(manager: first, viewer: accountA, isReplay: false)
    var draft = OnboardingManager.ExplorerSelectionSnapshot(
      communities: [.init(communityId: 0, weight: 1)], customTopics: ["Birds"], pinnedDIDs: ["did:plc:author"])
    if versioned {
      draft.catalogVersion = "current"
      #expect(first.beginOrResumeWelcome(for: accountA, isSignup: true))
    }
    progress.save(step: 2, snapshot: draft)
    #expect(second.beginOrResumeWelcome(for: accountB, isSignup: true))
    WelcomeSetupProgress(manager: second, viewer: accountB, isReplay: false).save(step: 2, snapshot: draft)

    await fixture.purge(accountA, scope: .rebuildableCachesOnly)
    #expect(progress.savedStep(requested: nil) == 2)
    #expect(progress.snapshot == draft)
    #expect(first.beginOrResumeWelcome(for: accountA, isSignup: false) == versioned)

    await fixture.purge(accountA, scope: .allLocalData)
    #expect(progress.savedStep(requested: nil) == 0)
    #expect(progress.snapshot == nil)
    first.configure(accountDID: accountA)
    #expect(!first.beginOrResumeWelcome(for: accountA, isSignup: false))
    let reopened = OnboardingManager(accountDID: accountA, userDefaults: defaults)
    #expect(!reopened.beginOrResumeWelcome(for: accountA, isSignup: false))
    #expect(reopened.savedExplorerSnapshot(for: accountA) == nil)
    #expect(second.beginOrResumeWelcome(for: accountB, isSignup: false))
    #expect(second.savedStep(for: accountB) == 2)
    #expect(second.savedExplorerSnapshot(for: accountB) == draft)
  }

  @Test("Full erasure cancels pending replay but keeps completion, global tips and other accounts")
  @MainActor
  func eraseWelcomeReplay() async throws {
    let fixture = try Fixture()
    let defaults = fixture.defaults
    let manager = OnboardingManager(accountDID: accountA, userDefaults: defaults)
    manager.setCompletedWelcome(true, for: accountA)
    for account in [accountA, accountB] {
      defaults.set(true, forKey: manager.scopedKey("onboarding.pendingWelcomeReplay", for: account))
    }
    defaults.set(true, forKey: "onboarding.hasSeenSettingsTip")
    await fixture.purge(accountA, scope: .rebuildableCachesOnly)
    #expect(manager.hasPendingWelcomeReplay(for: accountA))
    await fixture.purge(accountA, scope: .allLocalData)
    #expect(!manager.hasPendingWelcomeReplay(for: accountA))
    #expect(manager.hasPendingWelcomeReplay(for: accountB))
    #expect(manager.hasCompletedWelcome(for: accountA))
    #expect(defaults.bool(forKey: "onboarding.hasSeenSettingsTip"))
  }

  @Test("A rebuildable-caches purge keeps scoped Smart Reply, Ask Catbird, and route preferences intact")
  @MainActor
  func rebuildableCachesPurgePreservesScopedPreferences() async throws {
    let fixture = try Fixture()
    let visitDate = Date(timeIntervalSince1970: 1_750_000_000)
    let settings = seedPreferences(in: fixture.defaults, visitDate: visitDate)
    let routePreference = CopilotRoutePreference(defaults: fixture.defaults)

    await fixture.purge(accountA, scope: .rebuildableCachesOnly)

    #expect(ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: fixture.defaults))
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: fixture.defaults) == "ja")
    #expect(RecentLanguagesStore.load(for: accountA, in: fixture.defaults) == ["ja", "en"])
    #expect(
      RepositorySearchHistoryStore.load(for: accountA, in: fixture.defaults)
        == ["catbird", "atproto"]
    )
    #expect(routePreference.storedRoute(for: accountA) == .onDevice)
    #expect(settings.showThreadSummarizePill(for: accountA))
    #expect(!settings.showComposerWritingTools(for: accountA))
    #expect(settings.offerCatchUpAfterTimeAway(for: accountA))
    #expect(settings.lastFeedVisitDate(for: accountA) == visitDate)
  }

  @Test("A full purge deletes only the departed account's scoped preferences")
  @MainActor
  func fullPurgeClearsScopedPreferencesForDepartedAccountOnly() async throws {
    let fixture = try Fixture()
    let visitDate = Date(timeIntervalSince1970: 1_750_000_000)
    let settings = seedPreferences(in: fixture.defaults, visitDate: visitDate)
    let routePreference = CopilotRoutePreference(defaults: fixture.defaults)

    await fixture.purge(accountA, scope: .allLocalData)

    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: fixture.defaults))
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountA, in: fixture.defaults) == nil)
    #expect(RecentLanguagesStore.load(for: accountA, in: fixture.defaults).isEmpty)
    #expect(RepositorySearchHistoryStore.load(for: accountA, in: fixture.defaults).isEmpty)
    #expect(routePreference.storedRoute(for: accountA) == nil)
    #expect(!settings.showThreadSummarizePill(for: accountA))
    #expect(settings.showComposerWritingTools(for: accountA))
    #expect(!settings.offerCatchUpAfterTimeAway(for: accountA))
    #expect(settings.lastFeedVisitDate(for: accountA) == nil)

    #expect(ChatSmartReplyPreference.allowsEncryptedChats(for: accountB, in: fixture.defaults))
    #expect(ComposerLanguagePreference.defaultLanguage(for: accountB, in: fixture.defaults) == "ja")
    #expect(RecentLanguagesStore.load(for: accountB, in: fixture.defaults) == ["ja", "en"])
    #expect(
      RepositorySearchHistoryStore.load(for: accountB, in: fixture.defaults)
        == ["catbird", "atproto"]
    )
    #expect(routePreference.storedRoute(for: accountB) == .onDevice)
    #expect(settings.showThreadSummarizePill(for: accountB))
    #expect(!settings.showComposerWritingTools(for: accountB))
    #expect(settings.offerCatchUpAfterTimeAway(for: accountB))
    #expect(settings.lastFeedVisitDate(for: accountB) == visitDate)
  }

  @Test("Hidden examples survive cache cleanup and leave with the right account")
  @MainActor
  func purgeHiddenExamples() async throws {
    let fixture = try Fixture()
    let uri = "at://did:web:publisher.test/app.bsky.feed.post/one"
    let first = CommunityExampleHideStore(
      viewerDID: accountA, serviceDID: "did:web:intel.test", defaults: fixture.defaults)
    let second = CommunityExampleHideStore(
      viewerDID: accountB, serviceDID: "did:web:intel.test", defaults: fixture.defaults)
    #expect(first.apply(.hide(uri)))
    #expect(second.apply(.hide(uri)))
    await fixture.purge(accountA, scope: .rebuildableCachesOnly)
    #expect(first.read().contains(uri))
    await fixture.purge(accountA, scope: .allLocalData)
    #expect(first.read().isEmpty)
    #expect(second.read().contains(uri))
  }
}
