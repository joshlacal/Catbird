import CatbirdShared
import Foundation
import Testing

@Suite("CatbirdShared IPC Contracts")
struct CatbirdSharedTests {
  // MARK: - Key Stability

  @Test("App Group identifier and shared keys remain stable")
  func appGroupKeyStability() {
    #expect(AppGroupConstants.suiteName == "group.blue.catbird.shared")
    #expect(FeedWidgetConstants.sharedSuiteName == "group.blue.catbird.shared")
    #expect(AppGroupConstants.UserDefaultsKeys.activeAccountDID == "activeAccountDID")
    #expect(AppGroupConstants.UserDefaultsKeys.widgetAccounts == "widgetAccounts")
    #expect(AppGroupConstants.UserDefaultsKeys.knownAccountDIDs == "knownAccountDIDs")
    #expect(AppGroupConstants.UserDefaultsKeys.notificationWidgetData == "notificationWidgetData")
    #expect(AppGroupConstants.UserDefaultsKeys.incomingSharedDraft == "incoming_shared_draft")
    #expect(AppGroupConstants.UserDefaultsKeys.incomingSharedDraftQueue == "incoming_shared_draft_queue")
    #expect(AppGroupConstants.UserDefaultsKeys.widgetHandoffTokens == "widgetHandoffTokens")
    #expect(AppGroupConstants.UserDefaultsKeys.pendingChannelSendHandoff == "pending_channel_send_handoff")
    #expect(FeedWidgetConstants.feedDataKey == "feedWidgetData")
    #expect(FeedWidgetConstants.timelineConfigKey == "widgetData_timeline")
    #expect(FeedWidgetConstants.updateInterval == 15 * 60)
    #expect(
      FeedWidgetConstants.configKey(forFeedURI: "at://did:plc:abc/app.bsky.feed.generator/whats-hot")
        == "widgetData_feed_did:plc:abc_app.bsky.feed.generator_whats-hot"
    )
  }

  @Test("Profile cache SQLite schema constants remain stable")
  func profileCacheSchemaConstants() {
    #expect(AppGroupConstants.ProfileCache.databaseFilename == "profile_cache.db")
    #expect(AppGroupConstants.ProfileCache.tableName == "cached_profiles")
    #expect(AppGroupConstants.ProfileCache.Columns.accountDID == "accountDID")
    #expect(AppGroupConstants.ProfileCache.Columns.did == "did")
    #expect(AppGroupConstants.ProfileCache.Columns.handle == "handle")
    #expect(AppGroupConstants.ProfileCache.Columns.displayName == "displayName")
    #expect(AppGroupConstants.ProfileCache.Columns.avatarURL == "avatarURL")
    #expect(AppGroupConstants.ProfileCache.Columns.updatedAt == "updatedAt")
  }

  @Test("Signed-out push suppression keys remain stable")
  func signedOutPushSuppressionKeys() {
    #expect(SignedOutPushSuppressionKeys.signedOut == "signedOutForPush")
    #expect(SignedOutPushSuppressionKeys.pushActiveAccountDID == "pushActiveAccountDID")
    #expect(SignedOutPushSuppressionKeys.sessionEndedAccountDIDs == "sessionEndedPushAccountDIDs")
    #expect(SignedOutPushSuppressionKeys.sessionEndedAccountLimit == 16)
  }

  // MARK: - Codable Round-Trips

  @Test("WidgetPost and FeedWidgetDataEnhanced round-trip with ISO-8601 dates")
  func feedWidgetEnhancedRoundTrip() throws {
    let timestamp = Date(timeIntervalSince1970: 1_750_000_000)
    let updated = Date(timeIntervalSince1970: 1_750_000_600)
    let post = WidgetPost(
      id: "at://did:plc:alice/app.bsky.feed.post/123",
      authorName: "Alice",
      authorHandle: "alice.bsky.social",
      authorAvatarURL: "https://cdn.bsky.app/avatar.jpg",
      text: "Hello from Catbird!",
      timestamp: timestamp,
      likeCount: 12,
      repostCount: 3,
      replyCount: 1,
      imageURLs: ["https://cdn.bsky.app/img1.jpg"],
      isRepost: true,
      repostAuthorName: "Bob"
    )
    let payload = FeedWidgetDataEnhanced(
      posts: [post],
      feedType: "timeline",
      lastUpdated: updated,
      profileHandle: "alice.bsky.social",
      totalPostCount: 42
    )

    let data = try #require(SharedIPCSerialization.encode(payload, context: "test"))
    let decoded = try #require(
      SharedIPCSerialization.decode(FeedWidgetDataEnhanced.self, from: data, context: "test")
    )
    #expect(decoded == payload)
  }

  @Test("FeedWidgetData round-trip")
  func feedWidgetBasicRoundTrip() throws {
    let updated = Date(timeIntervalSince1970: 1_750_000_000)
    let payload = FeedWidgetData(posts: [], feedType: "feed", lastUpdated: updated)
    let data = try #require(SharedIPCSerialization.encode(payload, context: "test"))
    let decoded = try #require(
      SharedIPCSerialization.decode(FeedWidgetData.self, from: data, context: "test")
    )
    #expect(decoded == payload)
  }

  @Test("WidgetAccount array round-trip")
  func widgetAccountRoundTrip() throws {
    let accounts = [
      WidgetAccount(
        did: "did:plc:alice123",
        handle: "alice.bsky.social",
        displayName: "Alice",
        avatarURL: "https://cdn.bsky.app/alice.jpg"
      ),
      WidgetAccount(
        did: "did:plc:bob456",
        handle: "bob.bsky.social",
        displayName: "Bob",
        avatarURL: nil
      )
    ]
    let data = try #require(SharedIPCSerialization.encode(accounts, context: "test"))
    let decoded = try #require(
      SharedIPCSerialization.decode([WidgetAccount].self, from: data, context: "test")
    )
    #expect(decoded == accounts)
  }

  @Test("NotificationWidgetData round-trip")
  func notificationWidgetDataRoundTrip() throws {
    let updated = Date(timeIntervalSince1970: 1_750_000_000)
    let payload = NotificationWidgetData(count: 7, lastUpdated: updated)
    let data = try #require(SharedIPCSerialization.encode(payload, context: "test"))
    let decoded = try #require(
      SharedIPCSerialization.decode(NotificationWidgetData.self, from: data, context: "test")
    )
    #expect(decoded == payload)
  }

  @Test("SharedIncomingPayload round-trip")
  func sharedIncomingPayloadRoundTrip() throws {
    let payload = SharedIncomingPayload(
      text: "Check this out",
      urls: ["https://bsky.app"],
      imageURLs: ["file:///tmp/photo.jpg"],
      images: [Data([0x01, 0x02, 0x03])],
      videoURLs: ["file:///tmp/clip.mov"]
    )
    let data = try #require(SharedIPCSerialization.encode(payload, context: "test"))
    let decoded = try #require(
      SharedIPCSerialization.decode(SharedIncomingPayload.self, from: data, context: "test")
    )
    #expect(decoded == payload)
  }

  @Test("CachedProfileRow round-trip")
  func cachedProfileRowRoundTrip() throws {
    let updated = Date(timeIntervalSince1970: 1_750_000_000)
    let row = CachedProfileRow(
      did: "did:plc:alice123",
      handle: "alice.bsky.social",
      displayName: "Alice",
      avatarURL: "https://cdn.bsky.app/alice.jpg",
      updatedAt: updated
    )
    let data = try #require(SharedIPCSerialization.encode(row, context: "test"))
    let decoded = try #require(
      SharedIPCSerialization.decode(CachedProfileRow.self, from: data, context: "test")
    )
    #expect(decoded == row)
  }

  // MARK: - Backward-Compatible Decoding

  @Test("SharedIncomingPayload defaults missing imageURLs, urls, and videoURLs to empty arrays")
  func sharedIncomingPayloadLegacyMissingKeys() throws {
    let legacyJSON = Data(#"{"text":"Legacy share"}"#.utf8)
    let decoded = try #require(
      SharedIPCSerialization.decode(SharedIncomingPayload.self, from: legacyJSON, context: "test")
    )
    #expect(decoded.text == "Legacy share")
    #expect(decoded.urls.isEmpty)
    #expect(decoded.imageURLs.isEmpty)
    #expect(decoded.images == nil)
    #expect(decoded.videoURLs.isEmpty)
  }

  @Test("SharedIncomingPayload defaults explicit null imageURLs to empty array")
  func sharedIncomingPayloadLegacyNullImageURLs() throws {
    let legacyJSON = Data(
      #"{"text":"Share","urls":["https://example.com"],"imageURLs":null,"videoURLs":[]}"#.utf8
    )
    let decoded = try #require(
      SharedIPCSerialization.decode(SharedIncomingPayload.self, from: legacyJSON, context: "test")
    )
    #expect(decoded.imageURLs.isEmpty)
    #expect(decoded.urls == ["https://example.com"])
  }

  @Test("NotificationWidgetData decodes legacy deferredToDate numeric timestamp")
  func notificationWidgetLegacyDateStrategy() throws {
    let referenceDate = Date(timeIntervalSinceReferenceDate: 770_000_000)
    let legacyEncoder = JSONEncoder()  // default .deferredToDate
    let legacyData = try legacyEncoder.encode(
      NotificationWidgetData(count: 5, lastUpdated: referenceDate)
    )

    let decoded = try #require(
      SharedIPCSerialization.decode(NotificationWidgetData.self, from: legacyData, context: "test")
    )
    #expect(decoded.count == 5)
    #expect(abs(decoded.lastUpdated.timeIntervalSince(referenceDate)) < 0.001)
  }

  @Test("SharedIPCSerialization decodes ISO-8601 dates with fractional seconds")
  func iso8601WithFractionalSeconds() throws {
    let json = Data(#"{"count":3,"lastUpdated":"2026-06-07T12:34:56.789Z"}"#.utf8)
    let decoded = try #require(
      SharedIPCSerialization.decode(NotificationWidgetData.self, from: json, context: "test")
    )
    #expect(decoded.count == 3)
  }

  @Test("SharedIPCSerialization returns nil on malformed JSON")
  func malformedJSONReturnsNil() {
    let badData = Data("not valid json".utf8)
    let decoded = SharedIPCSerialization.decode(
      NotificationWidgetData.self,
      from: badData,
      context: "malformedTest"
    )
    #expect(decoded == nil)
  }

  @Test("SharedImageAttachmentExtractor rejects non-image and bplist bytes and validates PNG headers")
  func sharedImageValidationAndExtension() {
    #expect(!SharedImageAttachmentExtractor.isValidImageData(Data()))
    #expect(!SharedImageAttachmentExtractor.isValidImageData(Data("bplist00fake".utf8)))
    #expect(SharedImageAttachmentExtractor.normalizedImageData(from: Data("not an image".utf8)) == nil)

    // Minimal valid 1x1 PNG
    let pngBase64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    let pngData = Data(base64Encoded: pngBase64)!
    #expect(SharedImageAttachmentExtractor.isValidImageData(pngData))
    #expect(SharedImageAttachmentExtractor.preferredFileExtension(for: pngData) == "png")
    let extracted = SharedImageAttachmentExtractor.normalizedImageData(from: pngData)
    #expect(extracted?.fileExtension == "png")
    #expect(extracted?.data == pngData)
  }

  @Test("SharedChannelSendHandoffStore stages, enforces account isolation, and expires stale handoffs")
  func sharedChannelSendHandoffRoundTripAndIsolation() throws {
    let suite = "blue.catbird.tests.channelHandoff.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let nowMs: Int64 = 1_767_000_000_000
    let handoff = SharedChannelSendHandoff(
      id: "handoff-1",
      accountDID: "did:plc:alice00000000000000000",
      groupDID: "did:plc:group00000000000000000",
      channelSpaceUri: "at:space/did:plc:group00000000000000000/blue.catbird.chat.channels/default",
      conversationID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      text: "Check out this link",
      urls: ["https://catbird.blue"],
      reason: .coldCacheDelegationRefresh,
      holderID: "ios-share-ext",
      stagedAtEpochMs: nowMs
    )
    #expect(SharedChannelSendHandoffStore.stage(handoff, in: defaults))
    #expect(
      SharedChannelSendHandoffStore.load(
        forAccountDID: "did:plc:other00000000000000000",
        in: defaults,
        nowEpochMs: nowMs + 1_000
      ) == nil
    )
    #expect(
      SharedChannelSendHandoffStore.load(
        forAccountDID: handoff.accountDID,
        in: defaults,
        nowEpochMs: nowMs + 1_000
      ) == handoff
    )
    #expect(
      SharedChannelSendHandoffStore.load(
        forAccountDID: handoff.accountDID,
        in: defaults,
        nowEpochMs: nowMs + SharedChannelSendHandoff.defaultMaxAgeMs + 1
      ) == nil
    )
  }
}
