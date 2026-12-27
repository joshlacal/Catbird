import CatbirdShared
import CryptoKit
import Foundation
import Petrel
import Testing
import UserNotifications
@testable import Catbird

@Suite("Folded spam push recipient preservation")
struct FoldedSpamPushPreservationTests {
  private static let viewerDID = "did:plc:viewerfolded1"
  private static let spammerDID = "did:plc:spammerfolded1"

  private static func sha256Hex(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static func makeTempAttachment() throws -> (directory: URL, attachment: UNNotificationAttachment) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let imageURL = directory.appendingPathComponent("spam.png")
    let base64Pixel =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aZ1sAAAAASUVORK5CYII="
    let pixelData = try #require(Data(base64Encoded: base64Pixel))
    try pixelData.write(to: imageURL)
    let attachment = try UNNotificationAttachment(identifier: "spam-img", url: imageURL, options: nil)
    return (directory, attachment)
  }

  @Test("suppressedForSpamCloak preserves recipient routing keys while stripping actor copy and attachments")
  func suppressedForSpamCloakPreservesRecipientKeys() throws {
    let temp = try Self.makeTempAttachment()
    defer { try? FileManager.default.removeItem(at: temp.directory) }

    let original = UNMutableNotificationContent()
    original.title = "Scammer mentioned you"
    original.body = "Claim your prize now"
    original.sound = .default
    original.badge = 4
    original.attachments = [temp.attachment]
    let accountHash = Self.sha256Hex(Self.viewerDID)
    original.userInfo = [
      "reason": "mention",
      "type": "mention",
      "actorDid": Self.spammerDID,
      "actorLabel": "Scammer",
      "uri": "at://\(Self.spammerDID)/app.bsky.feed.post/3spam",
      "subjectUri": "at://\(Self.spammerDID)/app.bsky.feed.post/3spam",
      "eventPath": "app.bsky.feed.post/3spam",
      "did": Self.spammerDID,
      "recipient_did": Self.viewerDID,
      "recipient_account": accountHash
    ]

    let output = NotificationService.suppressedForSpamCloak(
      original,
      verdict: NotificationSpamVerdict(signal: .selfURIReplyCloak),
      recipientDID: Self.viewerDID,
      hasFilteringEntitlement: false
    )

    #expect(output.title == "Catbird")
    #expect(output.body == "Filtered activity")
    #expect(output.sound == nil)
    #expect(output.badge == nil)
    #expect(output.interruptionLevel == .passive)
    #expect(output.attachments.isEmpty)
    #expect(output.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] as? Bool == true)
    #expect(output.userInfo["recipientDid"] as? String == Self.viewerDID)
    #expect(output.userInfo["recipient_did"] as? String == Self.viewerDID)
    #expect(output.userInfo["recipient_account"] as? String == accountHash)
    #expect(output.userInfo["actorDid"] == nil)
    #expect(output.userInfo["actorLabel"] == nil)
    #expect(output.userInfo["uri"] == nil)
    #expect(output.userInfo["subjectUri"] == nil)
    #expect(output.userInfo["eventPath"] == nil)
    #expect(output.userInfo["did"] == nil)
  }

  @Test("NSE didReceive resolves recipient_account hash into recipientDid on folded spam pushes")
  func nseDidReceivePreservesResolvedRecipientFromHash() async throws {
    let suite = "FoldedSpamPushPreservationTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(Self.viewerDID, forKey: "pushActiveAccountDID")
    defaults.set([Self.viewerDID], forKey: "knownAccountDIDs")

    let accountHash = Self.sha256Hex(Self.viewerDID)
    let selfURI = "at://\(Self.spammerDID)/app.bsky.feed.post/3cloak"
    let content = UNMutableNotificationContent()
    content.title = "Scammer"
    content.body = "Spam body"
    content.userInfo = [
      "reason": "mention",
      "actorDid": Self.spammerDID,
      "eventPath": "app.bsky.feed.post/3cloak",
      "subjectUri": selfURI,
      "threadRootUri": selfURI,
      "recipient_account": accountHash
    ]

    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let service = NotificationService(appGroupDefaults: defaults)
    let output: UNNotificationContent = await withCheckedContinuation { continuation in
      service.didReceive(request) { continuation.resume(returning: $0) }
    }
    withExtendedLifetime(service) {}

    #expect(output.userInfo[NotificationSpamShield.suppressedForSpamCloakKey] as? Bool == true)
    #expect(output.userInfo["recipientDid"] as? String == Self.viewerDID)
    #expect(output.userInfo["recipient_account"] as? String == accountHash)
    #expect(output.userInfo["actorDid"] == nil)
  }
}

@Suite("Folded spam tap routing", .serialized)
@MainActor
struct FoldedSpamTapRoutingTests {
  private static let viewerDID = "did:plc:foldedtapviewer1"
  private static let otherDID = "did:plc:foldedtapother2"

  @Test(
    "Tapping a folded spam push opens Notifications tab 2 without resetting its navigation path",
    .isolatesSharedAccountState
  )
  func foldedSpamTapOpensNotificationsTab() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))
    // The test host's own window follows the lifecycle change and becomes active for this account.
    // Let it settle first, so the scene registered below is the most recently active one.
    try? await Task.sleep(for: .seconds(1))

    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: scene.sceneID) }
    var selectedTab: Int?
    scene.navigationManager.tabSelection = { selectedTab = $0 }
    scene.navigationManager.navigate(to: .hashtag("preserved"), in: 2)
    SceneRouteCoordinator.shared.register(scene)
    SceneRouteCoordinator.shared.setActive(sceneID: scene.sceneID, isActive: true)

    let manager = NotificationManager()
    let userInfo: [AnyHashable: Any] = [
      NotificationSpamShield.suppressedForSpamCloakKey: true,
      NotificationSpamShield.spamCloakReasonKey: "self_uri_reply_cloak",
      "recipientDid": Self.viewerDID
    ]

    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: userInfo) {
        continuation.resume()
      }
    }

    #expect(selectedTab == 2)
    #expect(scene.navigationManager.tabPaths[2]?.count == 1)
  }

  @Test("Tapping a folded spam push while unauthenticated fails closed", .isolatesSharedAccountState)
  func foldedSpamTapFailsClosedWhenUnauthenticated() async {
    AppStateManager.shared.setLifecycleForTesting(.unauthenticated)

    let manager = NotificationManager()
    let userInfo: [AnyHashable: Any] = [
      NotificationSpamShield.suppressedForSpamCloakKey: true,
      "recipientDid": Self.viewerDID
    ]

    var didComplete = false
    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: userInfo) {
        didComplete = true
        continuation.resume()
      }
    }

    #expect(didComplete)
  }

  @Test(
    "Tapping a folded spam push for an unauthenticated recipient or unresolved hash fails closed",
    .isolatesSharedAccountState
  )
  func foldedSpamTapFailsClosedForMismatchedOrUnresolvedRecipient() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))

    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: scene.sceneID) }
    var selectedTab: Int?
    scene.navigationManager.tabSelection = { selectedTab = $0 }
    SceneRouteCoordinator.shared.register(scene)
    SceneRouteCoordinator.shared.setActive(sceneID: scene.sceneID, isActive: true)

    let manager = NotificationManager()
    let unresolvedHashPayload: [AnyHashable: Any] = [
      NotificationSpamShield.suppressedForSpamCloakKey: true,
      "recipient_account": String(repeating: "a", count: 64)
    ]

    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: unresolvedHashPayload) {
        continuation.resume()
      }
    }
    #expect(selectedTab == nil)

    let mismatchedRecipientPayload: [AnyHashable: Any] = [
      NotificationSpamShield.suppressedForSpamCloakKey: true,
      "recipientDid": Self.otherDID
    ]

    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: mismatchedRecipientPayload) {
        continuation.resume()
      }
    }
    #expect(selectedTab == nil)
  }
}

@Suite("Folded-only notifications displayable state")
@MainActor
struct FoldedSpamDisplayableStateTests {
  @Test("hasDisplayableNotifications is true when only foldedSpamNotifications is non-empty")
  func hasDisplayableNotificationsForFoldedOnlyInbox() async throws {
    let spamBotDID = "did:plc:foldedonlybot1"
    let spamLabel = ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: AutomatedFunnelLabelPolicy.primaryLabelerDID),
      uri: URI(uriString: spamBotDID),
      val: "solicitation-funnel",
      neg: nil,
      cts: ATProtocolDate(date: Date()),
      exp: ATProtocolDate(date: Date().addingTimeInterval(3_600))
    )
    let author = AppBskyActorDefs.ProfileView(
      did: try DID(didString: spamBotDID),
      handle: try Handle(handleString: "foldedonly.bsky.social"),
      displayName: "Folded Bot",
      viewer: nil,
      labels: [spamLabel]
    )
    let spamNotification = AppBskyNotificationListNotifications.Notification(
      uri: try ATProtocolURI(uriString: "at://\(spamBotDID)/app.bsky.feed.post/3only"),
      cid: CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")),
      author: author,
      reason: "mention",
      reasonSubject: nil,
      record: .data(.object([:])),
      isRead: false,
      indexedAt: ATProtocolDate(date: Date())
    )

    let viewModel = NotificationsViewModel(
      client: nil,
      notificationManager: nil,
      moderationPolicy: AutomatedFunnelTestFixtures.policy(),
      pageLoader: { _, _ in
        (200, AppBskyNotificationListNotifications.Output(cursor: nil, notifications: [spamNotification]))
      },
      spamLabelFetcher: { _ in [spamBotDID: [spamLabel]] }
    )

    #expect(!viewModel.hasDisplayableNotifications)
    await viewModel.loadNotifications()

    #expect(viewModel.groupedNotifications.isEmpty)
    #expect(!viewModel.foldedSpamNotifications.isEmpty)
    #expect(viewModel.hasDisplayableNotifications)
  }
}
