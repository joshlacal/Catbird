import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Cold-launch deferred notification tap queueing", .serialized)
@MainActor
struct ColdLaunchNotificationTapQueueTests {
  private static let viewerDID = "did:plc:coldlaunchviewer1"

  @Test("Launching state enqueues non-MLS and key package payloads when unlocked")
  func launchingEnqueuesAllPayloadTypes() {
    let queue = DeferredNotificationTapQueue()
    let payloads: [[AnyHashable: Any]] = [
      ["reason": "reply", "actorDid": "did:plc:alice", "subjectUri": "at://did:plc:alice/app.bsky.feed.post/1"],
      ["type": "chat_message", "convoId": "3kconvo123", "recipientDid": Self.viewerDID],
      ["type": NotificationManager.deviceAddedNotificationType, "recipient_did": Self.viewerDID],
      [NotificationSpamShield.suppressedForSpamCloakKey: true, "recipientDid": Self.viewerDID],
      ["kind": "circle_activity"],
      ["type": "keyPackageLowInventory"],
      ["type": "keyPackageReplenishRequested"]
    ]

    for payload in payloads {
      let handled = queue.handlePreReadyNotificationTap(
        userInfo: payload,
        lifecycle: .launching,
        shouldWithholdContent: false
      )
      #expect(handled)
    }

    let drained = queue.drain()
    #expect(drained.count == payloads.count)
    #expect(drained[0]["reason"] as? String == "reply")
    #expect(drained[1]["convoId"] as? String == "3kconvo123")
    #expect(drained[4]["kind"] as? String == "circle_activity")
    #expect(drained[5]["type"] as? String == "keyPackageLowInventory")
    #expect(drained[6]["type"] as? String == "keyPackageReplenishRequested")
  }

  @Test("Locked launching enqueues once and unauthenticated drops without enqueueing")
  func lockedAndUnauthenticatedBehavior() {
    let queue = DeferredNotificationTapQueue()

    let lockedHandled = queue.handlePreReadyNotificationTap(
      userInfo: ["kind": "circle_activity"],
      lifecycle: .launching,
      shouldWithholdContent: true
    )
    #expect(lockedHandled)
    #expect(queue.pendingCount == 1)

    let signedOutHandled = queue.handlePreReadyNotificationTap(
      userInfo: ["reason": "like", "actorDid": "did:plc:bob"],
      lifecycle: .unauthenticated,
      shouldWithholdContent: false
    )
    #expect(signedOutHandled)
    #expect(queue.pendingCount == 1)
  }

  @Test("Authenticated unlocked state returns false for immediate handling")
  func authenticatedUnlockedPassesThrough() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    let queue = DeferredNotificationTapQueue()

    let handled = queue.handlePreReadyNotificationTap(
      userInfo: ["kind": "circle_activity"],
      lifecycle: .authenticated(appState),
      shouldWithholdContent: false
    )

    #expect(!handled)
    #expect(queue.pendingCount == 0)
  }

  @Test(
    "Deferred cold-launch chat tap replays and routes when lifecycle becomes authenticated",
    .isolatesSharedAccountState
  )
  func coldLaunchTapReplaysOnAuth() async {
    defer { DeferredNotificationTapQueue.shared.clear() }
    DeferredNotificationTapQueue.shared.clear()
    AppStateManager.shared.setLifecycleForTesting(.launching)

    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: scene.sceneID) }

    var selectedTab: Int?
    scene.navigationManager.tabSelection = { selectedTab = $0 }
    SceneRouteCoordinator.shared.register(scene)
    SceneRouteCoordinator.shared.setActive(sceneID: scene.sceneID, isActive: true)

    let chatPayload: [AnyHashable: Any] = [
      "type": "chat_message",
      "convoId": "3kcoldlaunchconvo",
      "recipientDid": Self.viewerDID
    ]
    let handled = DeferredNotificationTapQueue.shared.handlePreReadyNotificationTap(
      userInfo: chatPayload,
      lifecycle: AppStateManager.shared.lifecycle,
      shouldWithholdContent: false
    )
    #expect(handled)
    #expect(DeferredNotificationTapQueue.shared.pendingCount == 1)

    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))
    let deadline = ContinuousClock.now + .seconds(5)
    while scene.navigationManager.targetConversationId == nil, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(20))
    }

    #expect(DeferredNotificationTapQueue.shared.pendingCount == 0)
    #expect(selectedTab == AppNavigationManager.chatTabIndex)
    #expect(scene.navigationManager.targetConversationId == "3kcoldlaunchconvo")
  }
}

@Suite("Cross-platform chat, MLS, and Circle tap routing", .serialized)
@MainActor
struct CrossPlatformNotificationTapRoutingTests {
  private static let viewerDID = "did:plc:taproutingviewer1"
  private static let otherDID = "did:plc:taproutingother2"
  private static let canonicalMLSID = "11111111-1111-4111-8111-111111111111"

  @Test(
    "Bluesky chat notification tap routes active scene to Chat tab and conversation",
    .isolatesSharedAccountState
  )
  func chatTapRoutesActiveScene() async {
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
    manager.configure(with: appState)
    let userInfo: [AnyHashable: Any] = [
      "type": "chat_message",
      "convoId": "3kconvo123",
      "recipientDid": Self.viewerDID
    ]

    let otherWindow = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: otherWindow.sceneID) }
    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: userInfo) {
        continuation.resume()
      }
      // A second window gains focus before the asynchronous work resumes.
      SceneRouteCoordinator.shared.register(otherWindow)
      SceneRouteCoordinator.shared.setActive(sceneID: otherWindow.sceneID, isActive: true)
    }

    #expect(selectedTab == AppNavigationManager.chatTabIndex)
    #expect(scene.navigationManager.targetConversationId == "3kconvo123")
    #expect(otherWindow.navigationManager.targetConversationId == nil)
  }

  @Test(
    "MLS notification tap routes active scene to Chat tab and MLS conversation",
    .isolatesSharedAccountState
  )
  func mlsTapRoutesActiveScene() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    appState.mlsServiceState.status = .ready
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))

    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: scene.sceneID) }

    var selectedTab: Int?
    scene.navigationManager.tabSelection = { selectedTab = $0 }
    SceneRouteCoordinator.shared.register(scene)
    SceneRouteCoordinator.shared.setActive(sceneID: scene.sceneID, isActive: true)

    let manager = NotificationManager()
    manager.configure(with: appState)
    let userInfo: [AnyHashable: Any] = [
      "type": "mls_message",
      "convo_id": Self.canonicalMLSID,
      "recipient_did": Self.viewerDID
    ]

    let otherWindow = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: otherWindow.sceneID) }
    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: userInfo) {
        continuation.resume()
      }
      // A second window gains focus before the asynchronous work resumes.
      SceneRouteCoordinator.shared.register(otherWindow)
      SceneRouteCoordinator.shared.setActive(sceneID: otherWindow.sceneID, isActive: true)
    }

    #expect(selectedTab == AppNavigationManager.chatTabIndex)
    #expect(scene.navigationManager.targetMLSConversationId == Self.canonicalMLSID)
    #expect(otherWindow.navigationManager.targetMLSConversationId == nil)
  }

  @Test(
    "MLS notification tap fails closed when recipient does not match active account",
    .isolatesSharedAccountState
  )
  func mlsTapFailsClosedForMismatchedRecipient() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    appState.mlsServiceState.status = .ready
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))

    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: scene.sceneID) }

    var selectedTab: Int?
    scene.navigationManager.tabSelection = { selectedTab = $0 }
    SceneRouteCoordinator.shared.register(scene)
    SceneRouteCoordinator.shared.setActive(sceneID: scene.sceneID, isActive: true)

    let manager = NotificationManager()
    manager.configure(with: appState)
    let userInfo: [AnyHashable: Any] = [
      "type": "mls_message",
      "convo_id": Self.canonicalMLSID,
      "recipient_did": Self.otherDID
    ]

    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: userInfo) {
        continuation.resume()
      }
    }

    #expect(selectedTab == nil)
    #expect(scene.navigationManager.targetMLSConversationId == nil)
  }

  @Test("Circle activity route request validates active account and targets Notifications tab")
  func circleActivityRouteRequestValidation() {
    let valid = NotificationManager.circleActivityNotificationRouteRequest(
      accountDID: Self.viewerDID,
      activeAccountDID: Self.viewerDID
    )
    #expect(valid?.accountDID == Self.viewerDID)
    #expect(valid?.command == .showTab(2, resetPath: false))

    let mismatched = NotificationManager.circleActivityNotificationRouteRequest(
      accountDID: Self.viewerDID,
      activeAccountDID: Self.otherDID
    )
    #expect(mismatched == nil)

    let empty = NotificationManager.circleActivityNotificationRouteRequest(
      accountDID: "",
      activeAccountDID: ""
    )
    #expect(empty == nil)
  }

  @Test(
    "Circle activity tap refreshes Circle notifications and opens Notifications tab",
    .isolatesSharedAccountState
  )
  func circleActivityTapRefreshesAndRoutes() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: Self.viewerDID, client: client)
    let service = RecordingCircleNotificationService()
    let model = CircleNotificationsModel(service: service, accountDID: Self.viewerDID)
    appState.circleNotificationsModel = model
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appState))

    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: scene.sceneID) }

    var selectedTab: Int?
    scene.navigationManager.tabSelection = { selectedTab = $0 }
    scene.navigationManager.navigate(to: .hashtag("preserved"), in: 2)
    SceneRouteCoordinator.shared.register(scene)
    SceneRouteCoordinator.shared.setActive(sceneID: scene.sceneID, isActive: true)

    let manager = NotificationManager()
    manager.configure(with: appState)
    let userInfo: [AnyHashable: Any] = [
      "kind": "circle_activity",
      "uri": "at://did:plc:secret/blue.catbird.circle.post/private",
      "messageText": "private content that must be ignored"
    ]

    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: userInfo) {
        continuation.resume()
      }
    }

    let refreshCount = await service.refreshCount
    #expect(refreshCount == 1)
    #expect(selectedTab == 2)
    #expect(scene.navigationManager.tabPaths[2]?.count == 1)
  }

  @Test(
    "Circle activity tap fails closed when manager account differs from active account",
    .isolatesSharedAccountState
  )
  func circleActivityTapFailsOnAccountMismatch() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appStateA = AppState(userDID: Self.viewerDID, client: client)
    let serviceA = RecordingCircleNotificationService()
    appStateA.circleNotificationsModel = CircleNotificationsModel(service: serviceA, accountDID: Self.viewerDID)

    let appStateB = AppState(userDID: Self.otherDID, client: client)
    let serviceB = RecordingCircleNotificationService()
    appStateB.circleNotificationsModel = CircleNotificationsModel(service: serviceB, accountDID: Self.otherDID)
    AppStateManager.shared.setLifecycleForTesting(.authenticated(appStateB))

    let sceneB = SceneNavigationContext(appState: appStateB, sceneID: UUID())
    defer { SceneRouteCoordinator.shared.disconnect(sceneID: sceneB.sceneID) }
    var selectedTab: Int?
    sceneB.navigationManager.tabSelection = { selectedTab = $0 }
    SceneRouteCoordinator.shared.register(sceneB)
    SceneRouteCoordinator.shared.setActive(sceneID: sceneB.sceneID, isActive: true)

    let managerA = NotificationManager()
    managerA.configure(with: appStateA)
    var completionCount = 0
    await withCheckedContinuation { continuation in
      managerA.handleNotificationTap(userInfo: ["kind": "circle_activity"]) {
        completionCount += 1
        continuation.resume()
      }
    }

    let refreshCountA = await serviceA.refreshCount
    let refreshCountB = await serviceB.refreshCount
    #expect(selectedTab == nil)
    #expect(refreshCountA == 0)
    #expect(refreshCountB == 0)
    #expect(completionCount == 1)
  }

  @Test("Circle activity tap while unauthenticated fails closed", .isolatesSharedAccountState)
  func circleActivityTapFailsWhenSignedOut() async {
    AppStateManager.shared.setLifecycleForTesting(.unauthenticated)

    let manager = NotificationManager()
    var didComplete = false
    await withCheckedContinuation { continuation in
      manager.handleNotificationTap(userInfo: ["kind": "circle_activity"]) {
        didComplete = true
        continuation.resume()
      }
    }

    #expect(didComplete)
  }
}
