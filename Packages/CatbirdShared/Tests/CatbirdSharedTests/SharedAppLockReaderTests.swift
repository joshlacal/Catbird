import Foundation
import Testing

@testable import CatbirdShared

private final class StubSharedAppLockKeychain: SharedAppLockKeychainReading, @unchecked Sendable {
  var data: Data?
  var error: Error?
  private(set) var lastService: String?
  private(set) var lastAccount: String?
  private(set) var lastAccessGroup: String?

  func read(service: String, account: String, accessGroup: String?) throws -> Data? {
    lastService = service
    lastAccount = account
    lastAccessGroup = accessGroup
    if let error {
      throw error
    }
    return data
  }
}

@Suite("SharedAppLockReader")
struct SharedAppLockReaderTests {
  @Test("Reads enabled and disabled 1-byte flags from blue.catbird.appLock / biometric_auth_enabled")
  func readsEnabledAndDisabledFlags() {
    let keychain = StubSharedAppLockKeychain()
    let reader = SharedAppLockReader(
      keychain: keychain,
      accessGroup: "TEAM123.blue.catbird.shared",
      legacyDefaults: nil
    )

    keychain.data = nil
    #expect(!reader.isEnabled())
    #expect(keychain.lastService == "blue.catbird.appLock")
    #expect(keychain.lastAccount == "biometric_auth_enabled")
    #expect(keychain.lastAccessGroup == "TEAM123.blue.catbird.shared")

    keychain.data = Data([1])
    #expect(reader.isEnabled())

    keychain.data = Data([0])
    #expect(!reader.isEnabled())
  }

  @Test("Empty Keychain payload fails closed")
  func emptyPayloadFailsClosed() {
    let keychain = StubSharedAppLockKeychain()
    keychain.data = Data()
    let reader = SharedAppLockReader(
      keychain: keychain,
      accessGroup: "TEAM123.blue.catbird.shared",
      legacyDefaults: nil
    )
    #expect(reader.isEnabled())
  }

  @Test(
    "Keychain read errors fail closed",
    arguments: [Int32(-25308), Int32(-25293), Int32(-25291), Int32(-26275), Int32(-50)]
  )
  func keychainErrorsFailClosed(status: Int32) {
    let keychain = StubSharedAppLockKeychain()
    keychain.error = SharedAppLockKeychainError.unexpectedStatus(status)
    let reader = SharedAppLockReader(
      keychain: keychain,
      accessGroup: "TEAM123.blue.catbird.shared",
      legacyDefaults: nil
    )
    #expect(reader.isEnabled())
  }

  @Test("Unexpected non-Keychain read error fails closed")
  func unexpectedErrorFailsClosed() {
    enum SyntheticError: Error { case unavailable }
    let keychain = StubSharedAppLockKeychain()
    keychain.error = SyntheticError.unavailable
    let reader = SharedAppLockReader(
      keychain: keychain,
      accessGroup: "TEAM123.blue.catbird.shared",
      legacyDefaults: nil
    )
    #expect(reader.isEnabled())
  }

  private func seedWidgetDefaults(_ defaults: UserDefaults, accountDID: String) throws {
    defaults.set(accountDID, forKey: AppGroupConstants.UserDefaultsKeys.activeAccountDID)
    let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

    let notifData = try #require(
      SharedIPCSerialization.encode(
        NotificationWidgetData(count: 7, lastUpdated: timestamp),
        context: "test"
      )
    )
    defaults.set(notifData, forKey: AppGroupConstants.UserDefaultsKeys.notificationWidgetData)

    let post = WidgetPost(
      id: "cid-1",
      authorName: "Alice",
      authorHandle: "@alice.bsky.social",
      authorAvatarURL: nil,
      text: "Private timeline post",
      timestamp: timestamp,
      likeCount: 1,
      repostCount: 0,
      replyCount: 0,
      imageURLs: [],
      isRepost: false,
      repostAuthorName: nil
    )
    let feedPayload = try SharedIPCSerialization.makeEncoder().encode(
      FeedWidgetDataEnhanced(posts: [post], feedType: "timeline", lastUpdated: timestamp, totalPostCount: 1)
    )
    defaults.set(feedPayload, forKey: "\(FeedWidgetConstants.timelineConfigKey).\(accountDID)")
  }

  @Test("SharedWidgetAppLockGate hides feed posts and unread count when App Lock is enabled")
  func widgetGateHidesDataWhenLocked() throws {
    let suite = "SharedAppLockReaderTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let accountDID = "did:plc:widgetlocktest"
    try seedWidgetDefaults(defaults, accountDID: accountDID)

    let keychain = StubSharedAppLockKeychain()
    let reader = SharedAppLockReader(keychain: keychain, accessGroup: nil, legacyDefaults: nil)

    // Unlocked: both notification count and feed posts are returned.
    keychain.data = Data([0])
    let unlockedNotif = SharedWidgetAppLockGate.loadNotificationSnapshot(defaults: defaults, appLockReader: reader)
    #expect(!unlockedNotif.isLocked)
    #expect(unlockedNotif.isSignedIn)
    #expect(unlockedNotif.count == 7)

    let unlockedFeed = SharedWidgetAppLockGate.loadFeedData(
      accountDID: accountDID,
      configKey: FeedWidgetConstants.timelineConfigKey,
      defaults: defaults,
      appLockReader: reader
    )
    #expect(unlockedFeed?.posts.count == 1)

    // Locked: zero unread count, locked flag true, and nil feed data.
    keychain.data = Data([1])
    let lockedNotif = SharedWidgetAppLockGate.loadNotificationSnapshot(defaults: defaults, appLockReader: reader)
    #expect(lockedNotif.isLocked)
    #expect(lockedNotif.count == 0)
    #expect(lockedNotif.lastUpdated == nil)

    let lockedFeed = SharedWidgetAppLockGate.loadFeedData(
      accountDID: accountDID,
      configKey: FeedWidgetConstants.timelineConfigKey,
      defaults: defaults,
      appLockReader: reader
    )
    #expect(lockedFeed == nil)
  }
}
