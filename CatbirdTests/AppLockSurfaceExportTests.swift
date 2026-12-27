import CatbirdShared
import Foundation
import Testing

@testable import Catbird

@MainActor
@Suite("App Lock surface export gating and purge")
struct AppLockSurfaceExportTests {
  @Test("FeedWidgetDataProvider purges exported feed snapshots and blocks export when App Lock is enabled")
  func feedWidgetPurgeAndGate() throws {
    let suite = "AppLockSurfaceExportTests.feed.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      FeedWidgetDataProvider.isAppLockEnabledOverride = nil
    }

    defaults.set(Data([1, 2, 3]), forKey: "widgetData_timeline.did:plc:user1")
    defaults.set(Data([4, 5, 6]), forKey: "\(FeedWidgetConstants.feedDataKey).did:plc:user1")
    defaults.set("did:plc:user1", forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)

    FeedWidgetDataProvider.isAppLockEnabledOverride = { true }
    #expect(FeedWidgetDataProvider.isAppLockBlockingExport())

    FeedWidgetDataProvider.removeExportedSnapshots(in: defaults)
    #expect(defaults.data(forKey: "widgetData_timeline.did:plc:user1") == nil)
    #expect(defaults.data(forKey: "\(FeedWidgetConstants.feedDataKey).did:plc:user1") == nil)
    #expect(defaults.string(forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID) == "did:plc:user1")

    FeedWidgetDataProvider.isAppLockEnabledOverride = { false }
    #expect(!FeedWidgetDataProvider.isAppLockBlockingExport())
  }

  @Test("NotificationManager purges notificationWidgetData and blocks export when App Lock is enabled")
  func notificationWidgetPurgeAndGate() throws {
    let suite = "AppLockSurfaceExportTests.notif.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      defaults.removePersistentDomain(forName: suite)
      NotificationManager.isAppLockEnabledOverride = nil
    }

    let payload = try #require(
      SharedIPCSerialization.encode(
        NotificationWidgetData(count: 12, lastUpdated: Date()),
        context: "test"
      )
    )
    defaults.set(payload, forKey: AppGroupConstants.UserDefaultsKeys.notificationWidgetData)

    NotificationManager.isAppLockEnabledOverride = { true }
    #expect(NotificationManager.isAppLockBlockingWidgetExport())

    NotificationManager.purgeNotificationWidgetData(sharedDefaults: defaults, reloadTimelines: false)
    #expect(defaults.data(forKey: AppGroupConstants.UserDefaultsKeys.notificationWidgetData) == nil)
  }

  @Test("The notification widget export check follows App Lock as soon as it is switched")
  func notificationWidgetGateFollowsTheSetting() async throws {
    let suite = "AppLockSurfaceExportTests.follow.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = AppLockPreferenceStore(
      keychain: FakeAppLockKeychain(),
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    store.setEnabled(false)
    let lock = AppLockCoordinator(
      preferenceStore: store,
      authenticator: FakeAppLockAuthenticator(outcomes: [.success, .success])
    )
    #expect(!NotificationManager.isAppLockBlockingWidgetExport(preferenceStore: store))

    #expect(await lock.setEnabled(true))
    #expect(NotificationManager.isAppLockBlockingWidgetExport(preferenceStore: store))

    #expect(await lock.setEnabled(false))
    #expect(!NotificationManager.isAppLockBlockingWidgetExport(preferenceStore: store))
  }

  @Test("SpotlightEntityDonator blocks exports when App Lock is enabled and purges entity stores on removeAll")
  func spotlightDonatorBlocksAndPurgesWhenLocked() async {
    await SpotlightEntityDonator.$isAppLockEnabledOverride.withValue(
      { true },
      operation: {
        #expect(SpotlightEntityDonator.isAppLockBlockingExport())
        await SpotlightEntityDonator.shared.removeAll()
        let remainingPosts = await PostEntityStore.shared.entities(for: ["at://did:plc:test/app.bsky.feed.post/1"])
        #expect(remainingPosts.isEmpty)
      }
    )

    await SpotlightEntityDonator.$isAppLockEnabledOverride.withValue(
      { false },
      operation: {
        #expect(!SpotlightEntityDonator.isAppLockBlockingExport())
      }
    )
  }

  @Test("AppLockCoordinator notifies enabled-state observers when App Lock turns on and off")
  func coordinatorNotifiesEnabledStateObservers() async throws {
    let suite = "AppLockSurfaceExportTests.coord.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = AppLockPreferenceStore(
      keychain: FakeAppLockKeychain(),
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    let auth = FakeAppLockAuthenticator(outcomes: [.success, .success])
    let coordinator = AppLockCoordinator(preferenceStore: store, authenticator: auth)

    var observed: [Bool] = []
    let token = coordinator.addEnabledStateObserver { enabled in
      observed.append(enabled)
    }
    defer { coordinator.removeEnabledStateObserver(token) }

    #expect(await coordinator.setEnabled(true))
    #expect(observed == [true])

    #expect(await coordinator.setEnabled(false))
    #expect(observed == [true, false])
  }

  @Test("Locked feed widget header and URL never leak a custom feed name or route")
  func feedWidgetLockedHeaderNeverLeaksCustomFeedNameOrURL() throws {
    struct StubWidgetAppLockKeychain: SharedAppLockKeychainReading {
      let enabled: Bool
      func read(service: String, account: String, accessGroup: String?) throws -> Data? {
        Data([enabled ? 1 : 0])
      }
    }

    let lockedReader = SharedAppLockReader(
      keychain: StubWidgetAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let unlockedReader = SharedAppLockReader(
      keychain: StubWidgetAppLockKeychain(enabled: false),
      accessGroup: nil,
      legacyDefaults: nil
    )

    let secretFeed = "Private Medical Notes"
    let unlockedURL = try #require(URL(string: "blue.catbird://feed/pinnedFeed"))

    let lockedByEntry = AppLockFeedWidgetPrivacy.resolvedFeedDisplayName(
      customName: secretFeed,
      fallbackTitle: "Pinned Feed",
      isLocked: true,
      appLockReader: unlockedReader
    )
    #expect(lockedByEntry == "Catbird")
    #expect(!lockedByEntry.contains(secretFeed))

    let lockedByKeychain = AppLockFeedWidgetPrivacy.resolvedFeedDisplayName(
      customName: secretFeed,
      fallbackTitle: "Pinned Feed",
      isLocked: false,
      appLockReader: lockedReader
    )
    #expect(lockedByKeychain == "Catbird")
    #expect(!lockedByKeychain.contains(secretFeed))

    let unlocked = AppLockFeedWidgetPrivacy.resolvedFeedDisplayName(
      customName: secretFeed,
      fallbackTitle: "Pinned Feed",
      isLocked: false,
      appLockReader: unlockedReader
    )
    #expect(unlocked == secretFeed)

    #expect(
      AppLockFeedWidgetPrivacy.resolvedWidgetURL(unlockedURL: unlockedURL, isLocked: true)
        == URL(string: "blue.catbird://")
    )
    #expect(
      AppLockFeedWidgetPrivacy.resolvedWidgetURL(unlockedURL: unlockedURL, isLocked: false)
        == unlockedURL
    )
  }
}
