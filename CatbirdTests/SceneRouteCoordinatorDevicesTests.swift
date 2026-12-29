import Foundation
import Petrel
import XCTest
@testable import Catbird

final class SceneRouteCoordinatorDevicesTests: XCTestCase {
  @MainActor
  private func makeAccount(_ suffix: String) async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: "did:plc:scene-\(suffix)", client: client)
  }

  @MainActor
  func testOpenEncryptedChatDevicesColdLaunchQueuesUntilRegisteredAndActive() async {
    let account = await makeAccount("devices-cold-launch")
    let coordinator = SceneRouteCoordinator()
    let request = SceneRouteRequest(accountDID: account.userDID, command: .openEncryptedChatDevices)

    XCTAssertEqual(coordinator.submit(request), .queued)
    XCTAssertEqual(coordinator.pendingRequestCount, 1)

    let scene = SceneNavigationContext(appState: account, sceneID: UUID())
    var selectedTabs: [Int] = []
    scene.navigationManager.registerTabSelectionCallback { selectedTabs.append($0) }
    scene.navigationManager.navigate(to: .hashtag("existing-chat"), in: AppNavigationManager.chatTabIndex)

    coordinator.register(scene)
    XCTAssertEqual(coordinator.pendingRequestCount, 1)
    XCTAssertNil(scene.pendingEncryptedChatDevicesRoute)

    coordinator.setActive(sceneID: scene.sceneID, isActive: true)
    XCTAssertEqual(coordinator.pendingRequestCount, 0)
    XCTAssertEqual(scene.navigationManager.currentTabIndex, AppNavigationManager.chatTabIndex)
    XCTAssertEqual(selectedTabs, [AppNavigationManager.chatTabIndex])
    XCTAssertEqual(scene.navigationManager.tabPaths[AppNavigationManager.chatTabIndex]?.count, 0)
    XCTAssertEqual(scene.pendingEncryptedChatDevicesRoute, request.id)
    #if os(iOS)
      XCTAssertNotNil(scene.navigationManager.chatRootRequestID)
    #endif
  }

  @MainActor
  func testOpenEncryptedChatDevicesPausesForAppLockAndDeliversOnResume() async {
    let account = await makeAccount("devices-app-lock")
    let scene = SceneNavigationContext(appState: account, sceneID: UUID())
    let coordinator = SceneRouteCoordinator()
    coordinator.register(scene)
    coordinator.setActive(sceneID: scene.sceneID, isActive: true)

    coordinator.setDeliveryPaused(true)
    let request = SceneRouteRequest(accountDID: account.userDID, command: .openEncryptedChatDevices)
    XCTAssertEqual(coordinator.submit(request), .queued)
    XCTAssertEqual(coordinator.pendingRequestCount, 1)
    XCTAssertNil(scene.pendingEncryptedChatDevicesRoute)

    coordinator.setDeliveryPaused(false)
    XCTAssertEqual(coordinator.pendingRequestCount, 0)
    XCTAssertEqual(scene.navigationManager.currentTabIndex, AppNavigationManager.chatTabIndex)
    XCTAssertEqual(scene.pendingEncryptedChatDevicesRoute, request.id)
  }

  @MainActor
  func testOpenEncryptedChatDevicesIsolatesMultiWindowScenes() async {
    let account = await makeAccount("devices-multi-window")
    let first = SceneNavigationContext(appState: account, sceneID: UUID())
    let second = SceneNavigationContext(appState: account, sceneID: UUID())
    let coordinator = SceneRouteCoordinator()
    for scene in [first, second] {
      scene.navigationManager.navigate(to: .hashtag("existing-chat"), in: AppNavigationManager.chatTabIndex)
      coordinator.register(scene)
      coordinator.setActive(sceneID: scene.sceneID, isActive: true)
    }

    let request = SceneRouteRequest(
      accountDID: account.userDID,
      command: .openEncryptedChatDevices,
      preferredSceneID: first.sceneID
    )
    XCTAssertEqual(coordinator.submit(request), .delivered(sceneID: first.sceneID))
    XCTAssertEqual(first.pendingEncryptedChatDevicesRoute, request.id)
    XCTAssertEqual(first.navigationManager.tabPaths[AppNavigationManager.chatTabIndex]?.count, 0)
    XCTAssertNil(second.pendingEncryptedChatDevicesRoute)
    XCTAssertEqual(second.navigationManager.tabPaths[AppNavigationManager.chatTabIndex]?.count, 1)
  }

  @MainActor
  func testOpenEncryptedChatDevicesDropsOnDisconnectAndAccountDiscard() async {
    let firstAccount = await makeAccount("devices-disconnect")
    let secondAccount = await makeAccount("devices-discard")
    let firstScene = SceneNavigationContext(appState: firstAccount, sceneID: UUID())
    let secondScene = SceneNavigationContext(appState: secondAccount, sceneID: UUID())
    var reasons: [SceneRouteCoordinator.DropReason] = []
    let coordinator = SceneRouteCoordinator(onDrop: { _, reason in reasons.append(reason) })

    coordinator.register(firstScene)
    let targetedRequest = SceneRouteRequest(
      accountDID: firstAccount.userDID,
      command: .openEncryptedChatDevices,
      preferredSceneID: firstScene.sceneID
    )
    XCTAssertEqual(coordinator.submit(targetedRequest), .queued)
    coordinator.disconnect(sceneID: firstScene.sceneID)
    XCTAssertTrue(firstScene.isInvalidated)
    XCTAssertNil(firstScene.pendingEncryptedChatDevicesRoute)
    XCTAssertEqual(coordinator.pendingRequestCount, 0)

    let discardedRequest = SceneRouteRequest(accountDID: secondAccount.userDID, command: .openEncryptedChatDevices)
    XCTAssertEqual(coordinator.submit(discardedRequest), .queued)
    coordinator.discardPending(forAccountDID: secondAccount.userDID)
    coordinator.register(secondScene)
    coordinator.setActive(sceneID: secondScene.sceneID, isActive: true)
    XCTAssertNil(secondScene.pendingEncryptedChatDevicesRoute)
    XCTAssertEqual(reasons, [.sceneDisconnected, .accountDiscarded])
  }

  @MainActor
  func testOpenEncryptedChatDevicesHandlesAccountMismatchAndInvalidatesOldScene() async {
    let firstAccount = await makeAccount("devices-old")
    let secondAccount = await makeAccount("devices-new")
    let sceneID = UUID()
    let oldScene = SceneNavigationContext(appState: firstAccount, sceneID: sceneID)
    let replacement = SceneNavigationContext(appState: secondAccount, sceneID: sceneID)
    let coordinator = SceneRouteCoordinator()

    coordinator.register(oldScene)
    coordinator.setActive(sceneID: sceneID, isActive: true)
    oldScene.enqueueEncryptedChatDevicesRoute(id: UUID())
    XCTAssertNotNil(oldScene.pendingEncryptedChatDevicesRoute)

    let request = SceneRouteRequest(
      accountDID: secondAccount.userDID,
      command: .openEncryptedChatDevices,
      preferredSceneID: sceneID
    )
    XCTAssertEqual(coordinator.submit(request), .queued)

    coordinator.register(replacement)
    XCTAssertTrue(oldScene.isInvalidated)
    XCTAssertNil(oldScene.pendingEncryptedChatDevicesRoute)
    XCTAssertNil(replacement.pendingEncryptedChatDevicesRoute)

    coordinator.setActive(sceneID: sceneID, isActive: true)
    XCTAssertEqual(replacement.pendingEncryptedChatDevicesRoute, request.id)
    XCTAssertEqual(replacement.navigationManager.currentTabIndex, AppNavigationManager.chatTabIndex)
  }
}
