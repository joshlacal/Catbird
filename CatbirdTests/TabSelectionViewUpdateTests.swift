#if DEBUG && os(iOS)
  import Petrel
  import SwiftUI
  import UIKit
  import XCTest
  @testable import Catbird

  @MainActor
  final class TabSelectionViewUpdateTests: XCTestCase {
    func testReselectingAStackTabPopsOnlyThatStackBeforeItsRootAction() {
      let manager = AppNavigationManager()
      manager.navigate(to: .profile("example.test"), in: 0)
      manager.navigate(to: .profile("example.test"), in: 0)
      manager.navigate(to: .profile("example.test"), in: 2)
      manager.navigate(to: .profile("example.test"), in: 3)

      XCTAssertTrue(manager.popToRootForTabReselection(0))
      XCTAssertFalse(manager.hasItems(in: 0))
      XCTAssertFalse(manager.popToRootForTabReselection(0), "At root, let the Home handler scroll")

      XCTAssertTrue(manager.popToRootForTabReselection(2))
      XCTAssertTrue(manager.hasItems(in: 3), "Retapping Notifications must not clear Profile")
      XCTAssertTrue(manager.popToRootForTabReselection(3))
      XCTAssertFalse(manager.hasItems(in: 3))
    }

    func testSearchAndMessagesKeepTheirOwnReselectionHandlers() {
      let manager = AppNavigationManager()
      for tab in [1, AppNavigationManager.chatTabIndex] {
        manager.navigate(to: .profile("example.test"), in: tab)
        XCTAssertFalse(manager.popToRootForTabReselection(tab))
        XCTAssertTrue(manager.hasItems(in: tab))
      }
    }

    func testTriggerTabReselectionIsIsolatedPerTabAndPopsBeforeIncrementing() {
      let manager = AppNavigationManager()
      manager.navigate(to: .profile("example.test"), in: 0)
      manager.navigate(to: .profile("example.test"), in: 1)
      manager.navigate(to: .profile("example.test"), in: AppNavigationManager.chatTabIndex)

      // Stack tab (Home) pops to root first without incrementing its reselection counter.
      manager.triggerTabReselection(for: 0)
      XCTAssertFalse(manager.hasItems(in: 0))
      XCTAssertEqual(manager.reselectionCount(for: 0), 0)

      // Re-tapping Home at root increments ONLY Home's counter.
      manager.triggerTabReselection(for: 0)
      XCTAssertEqual(manager.reselectionCount(for: 0), 1)
      XCTAssertEqual(manager.reselectionCount(for: 1), 0)
      XCTAssertEqual(manager.reselectionCount(for: 2), 0)
      XCTAssertEqual(manager.reselectionCount(for: 3), 0)
      XCTAssertEqual(manager.reselectionCount(for: AppNavigationManager.chatTabIndex), 0)

      // Search and Messages always increment only their own counters and keep their paths
      // for their own reselection handlers.
      manager.triggerTabReselection(for: 1)
      XCTAssertEqual(manager.reselectionCount(for: 1), 1)
      XCTAssertTrue(manager.hasItems(in: 1))
      XCTAssertEqual(manager.reselectionCount(for: 0), 1)
      XCTAssertEqual(manager.reselectionCount(for: AppNavigationManager.chatTabIndex), 0)

      manager.triggerTabReselection(for: AppNavigationManager.chatTabIndex)
      XCTAssertEqual(manager.reselectionCount(for: AppNavigationManager.chatTabIndex), 1)
      XCTAssertTrue(manager.hasItems(in: AppNavigationManager.chatTabIndex))
      XCTAssertEqual(manager.reselectionCount(for: 1), 1)
    }

    func testWindowAnchorMountAndUpdateDeferRouteDeliveryOffViewUpdatePass() async throws {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      )
      let account = await SceneRuntimeFixture.makeAccount(
        did: "did:plc:tab-update-\(UUID().uuidString.lowercased())"
      )
      let coordinator = SceneRouteCoordinator()
      let owner = SceneWindowState(
        coordinator: coordinator,
        feedActivity: SceneFeedActivityRegistration(register: { _, _ in }, update: { _, _ in }, unregister: { _ in })
      )
      owner.updateAccount(account)
      owner.updatePhase(.active)
      let context = try XCTUnwrap(owner.context)

      var isInSwiftUIUpdatePass = false
      var firedDuringUpdatePass = false
      var deliveredTabs: [Int] = []
      context.navigationManager.registerTabSelectionCallback { newTab in
        if isInSwiftUIUpdatePass {
          firedDuringUpdatePass = true
        }
        deliveredTabs.append(newTab)
      }

      // Queue a route while the window anchor has not attached yet.
      let mountRequest = SceneRouteRequest(
        accountDID: account.userDID,
        command: .showTab(AppNavigationManager.chatTabIndex, resetPath: false),
        preferredSceneID: owner.sceneID
      )
      XCTAssertEqual(coordinator.submit(mountRequest), .queued)

      let controller = UIHostingController(rootView: AnyView(SceneWindowAnchor(owner: owner)))
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)

      defer {
        owner.disconnect()
        account.cleanup()
        window.isHidden = true
        window.rootViewController = nil
      }

      // Initial mount (didMoveToWindow + first updateUIView) must not invoke tabSelection synchronously.
      isInSwiftUIUpdatePass = true
      window.rootViewController = controller
      window.isHidden = false
      controller.view.layoutIfNeeded()
      isInSwiftUIUpdatePass = false

      XCTAssertFalse(
        firedDuringUpdatePass,
        "SceneWindowAnchor mount must not synchronously drain routes during a SwiftUI view update pass"
      )

      for _ in 0..<50 where deliveredTabs.count < 1 {
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTAssertEqual(deliveredTabs, [AppNavigationManager.chatTabIndex])
      XCTAssertEqual(context.navigationManager.currentTabIndex, AppNavigationManager.chatTabIndex)

      // Detach the hosted view from the window; deferred didMoveToWindow(nil) must
      // mark presentation detached so subsequent routes queue rather than deliver.
      window.rootViewController = nil
      try await Task.sleep(for: .milliseconds(50))

      let updateRequest = SceneRouteRequest(
        accountDID: account.userDID,
        command: .showTab(2, resetPath: false),
        preferredSceneID: owner.sceneID
      )
      XCTAssertEqual(coordinator.submit(updateRequest), .queued)

      // Reattaching to the window during a layout pass must also defer route delivery.
      isInSwiftUIUpdatePass = true
      window.rootViewController = controller
      controller.view.setNeedsLayout()
      controller.view.layoutIfNeeded()
      isInSwiftUIUpdatePass = false

      XCTAssertFalse(
        firedDuringUpdatePass,
        "SceneWindowAnchor reattachment must not synchronously drain routes during a SwiftUI view update pass"
      )

      for _ in 0..<50 where deliveredTabs.count < 2 {
        try await Task.sleep(for: .milliseconds(20))
      }
      XCTAssertEqual(deliveredTabs, [AppNavigationManager.chatTabIndex, 2])
      XCTAssertEqual(context.navigationManager.currentTabIndex, 2)
    }

    func testBindTabSelectionDefersBindingMutationAndConvergesToLatestTab() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let account = AppState(userDID: "did:plc:tab-bind-\(UUID().uuidString.lowercased())", client: client)
      let context = SceneNavigationContext(appState: account, sceneID: UUID())
      defer {
        context.invalidate()
        account.cleanup()
      }

      var selectedTab = 0
      var writeHistory: [Int] = []
      let binding = Binding<Int>(
        get: { selectedTab },
        set: { newValue in
          selectedTab = newValue
          writeHistory.append(newValue)
        }
      )

      MainContentView.bindTabSelection(context: context, selectedTab: binding)

      // Selecting the already-selected tab must not schedule or perform a state write.
      context.navigationManager.tabSelection?(0)
      await Task.yield()
      await Task.yield()
      XCTAssertEqual(writeHistory, [])

      // Rapid consecutive selections must not write synchronously, and must converge
      // to the latest currentTabIndex once the deferred MainActor turn runs.
      context.navigationManager.tabSelection?(AppNavigationManager.chatTabIndex)
      XCTAssertEqual(selectedTab, 0, "Binding write must be deferred off the synchronous callback stack")
      XCTAssertEqual(context.navigationManager.currentTabIndex, AppNavigationManager.chatTabIndex)

      context.navigationManager.tabSelection?(2)
      XCTAssertEqual(selectedTab, 0, "Second selection must also stay deferred off the synchronous stack")
      XCTAssertEqual(context.navigationManager.currentTabIndex, 2)

      for _ in 0..<50 where selectedTab != 2 {
        try? await Task.sleep(for: .milliseconds(10))
      }

      XCTAssertEqual(selectedTab, 2)
      XCTAssertEqual(writeHistory, [2])
    }

    func testBindTabSelectionInvokesRequestCallbackWhenBoundPrimaryTabUnchanged() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let account = AppState(userDID: "did:plc:tab-req-\(UUID().uuidString.lowercased())", client: client)
      let context = SceneNavigationContext(appState: account, sceneID: UUID())
      defer {
        context.invalidate()
        account.cleanup()
      }

      var selectedTab = 0
      var requested: [Int] = []
      let binding = Binding<Int>(get: { selectedTab }, set: { selectedTab = $0 })

      MainContentView.bindTabSelection(
        context: context,
        selectedTab: binding,
        onTabSelectionRequested: { requested.append($0) }
      )

      context.navigationManager.tabSelection?(0)
      for _ in 0..<50 where requested.isEmpty {
        try? await Task.sleep(for: .milliseconds(10))
      }

      XCTAssertEqual(selectedTab, 0)
      XCTAssertEqual(requested, [0])
    }

    func testBindTabSelectionIgnoresDeferredMutationAfterContextInvalidation() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let account = AppState(userDID: "did:plc:tab-invalid-\(UUID().uuidString.lowercased())", client: client)
      let context = SceneNavigationContext(appState: account, sceneID: UUID())
      defer { account.cleanup() }

      var selectedTab = 0
      let binding = Binding<Int>(
        get: { selectedTab },
        set: { selectedTab = $0 }
      )

      MainContentView.bindTabSelection(context: context, selectedTab: binding)

      context.navigationManager.tabSelection?(AppNavigationManager.chatTabIndex)
      context.invalidate()

      try? await Task.sleep(for: .milliseconds(50))
      XCTAssertEqual(selectedTab, 0)
    }

    func testSideDrawerPanGestureStrictlyGatesToHomeTab() {
      // Compile-time guard: `DrawerPanGesture` must implement SwiftUI's exact
      // `updateUIGestureRecognizer(_:context:)` protocol hook (not misspelled `updateGestureRecognizer`).
      let _: (DrawerPanGesture) -> (DrawerPanGestureRecognizer, DrawerPanGesture.Context) -> Void =
        DrawerPanGesture.updateUIGestureRecognizer

      XCTAssertTrue(
        SideDrawer<Color, Color>.allowsSwipeGesture(isEnabled: true, isHomeSelected: true, isRootView: true))
      XCTAssertFalse(
        SideDrawer<Color, Color>.allowsSwipeGesture(isEnabled: true, isHomeSelected: false, isRootView: true))
      XCTAssertFalse(
        SideDrawer<Color, Color>.allowsSwipeGesture(isEnabled: true, isHomeSelected: true, isRootView: false))
      XCTAssertFalse(
        SideDrawer<Color, Color>.allowsSwipeGesture(isEnabled: false, isHomeSelected: true, isRootView: true))

      let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      let otherPan = UIPanGestureRecognizer()

      let homeAllowed = SideDrawer<Color, Color>.allowsSwipeGesture(
        isEnabled: true,
        isHomeSelected: true,
        isRootView: true
      )
      let homeGesture = DrawerPanGesture(
        canRecognize: homeAllowed,
        isOpenState: false,
        onChanged: { _ in },
        onEnded: { _, _ in },
        canOpen: { homeAllowed },
        isDrawerOpen: { false }
      )
      let coordinator = DrawerPanGesture.Coordinator(
        onChanged: homeGesture.onChanged,
        onEnded: homeGesture.onEnded,
        canOpen: homeGesture.canOpen,
        isDrawerOpen: homeGesture.isDrawerOpen
      )
      let recognizer = DrawerPanGestureRecognizer(
        target: coordinator,
        action: #selector(DrawerPanGesture.Coordinator.handlePan(_:))
      )
      hostView.addGestureRecognizer(recognizer)

      // Home root: gesture is enabled and recognizes pans.
      homeGesture.applyState(to: recognizer, coordinator: coordinator)
      XCTAssertTrue(recognizer.isEnabled, "Drawer pan gesture should be enabled on Home root")
      XCTAssertTrue(coordinator.canRecognizeGesture(in: hostView))
      XCTAssertFalse(recognizer.shouldRequireFailure(of: otherPan))

      // Switch to a non-Home tab (e.g. Messages): gesture disables and yields to tab pans.
      let messagesAllowed = SideDrawer<Color, Color>.allowsSwipeGesture(
        isEnabled: true,
        isHomeSelected: false,
        isRootView: true
      )
      let messagesGesture = DrawerPanGesture(
        canRecognize: messagesAllowed,
        isOpenState: false,
        onChanged: { _ in },
        onEnded: { _, _ in },
        canOpen: { messagesAllowed },
        isDrawerOpen: { false }
      )
      messagesGesture.applyState(to: recognizer, coordinator: coordinator)
      XCTAssertFalse(recognizer.isEnabled, "Drawer pan gesture must be disabled off the Home tab")
      XCTAssertFalse(coordinator.canRecognizeGesture(in: hostView))
      XCTAssertTrue(recognizer.shouldRequireFailure(of: otherPan))

      // Return to Home root: gesture re-enables cleanly.
      homeGesture.applyState(to: recognizer, coordinator: coordinator)
      XCTAssertTrue(recognizer.isEnabled, "Drawer pan gesture must re-enable when returning to Home root")
      XCTAssertTrue(coordinator.canRecognizeGesture(in: hostView))
      XCTAssertFalse(recognizer.shouldRequireFailure(of: otherPan))
    }
  }

  extension TabSelectionViewUpdateTests {
    func testCatbirdSideDrawerControllerPassThroughWhenClosed() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let account = AppState(userDID: "did:plc:drawer-pass-\(UUID().uuidString.lowercased())", client: client)
      let context = SceneNavigationContext(appState: account, sceneID: UUID())
      defer {
        context.invalidate()
        account.cleanup()
      }

      let drawer = CatbirdSideDrawerController(
        appState: account,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: context,
        shellEnvironment: CatbirdShellEnvironment()
      )
      drawer.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      drawer.view.layoutIfNeeded()

      XCTAssertFalse(drawer.isOpen)
      XCTAssertFalse(drawer.view.point(inside: CGPoint(x: 200, y: 400), with: nil))

      drawer.setOpen(true, animated: false)
      XCTAssertTrue(drawer.isOpen)
      XCTAssertTrue(drawer.view.point(inside: CGPoint(x: 200, y: 400), with: nil))
    }

    func testCatbirdSideDrawerControllerGestureGateFollowsHomeRoot() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let account = AppState(userDID: "did:plc:drawer-gate-\(UUID().uuidString.lowercased())", client: client)
      let context = SceneNavigationContext(appState: account, sceneID: UUID())
      defer {
        context.invalidate()
        account.cleanup()
      }

      let drawer = CatbirdSideDrawerController(
        appState: account,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: context,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let hostView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      drawer.attachPanGesture(to: hostView)

      XCTAssertEqual(drawer.attachedPanRecognizer?.isEnabled, true)

      drawer.updateGestureGate(isEnabled: true, isHomeSelected: false, isHomeAtRoot: true)
      XCTAssertEqual(drawer.attachedPanRecognizer?.isEnabled, false)

      drawer.updateGestureGate(isEnabled: true, isHomeSelected: true, isHomeAtRoot: false)
      XCTAssertEqual(drawer.attachedPanRecognizer?.isEnabled, false)

      drawer.updateGestureGate(isEnabled: false, isHomeSelected: true, isHomeAtRoot: true)
      XCTAssertEqual(drawer.attachedPanRecognizer?.isEnabled, false)

      drawer.updateGestureGate(isEnabled: true, isHomeSelected: true, isHomeAtRoot: true)
      XCTAssertEqual(drawer.attachedPanRecognizer?.isEnabled, true)
    }

    func testCatbirdSideDrawerControllerCloseResetsInternalNavigationToRoot() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let account = AppState(userDID: "did:plc:drawer-reset-\(UUID().uuidString.lowercased())", client: client)
      let context = SceneNavigationContext(appState: account, sceneID: UUID())
      defer {
        context.invalidate()
        account.cleanup()
      }

      let drawer = CatbirdSideDrawerController(
        appState: account,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: context,
        shellEnvironment: CatbirdShellEnvironment(),
        makeRouteViewController: { _ in UIViewController() }
      )
      drawer.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      drawer.setOpen(true, animated: false)
      drawer.drawerNavigationController.apply(routes: [.destination(.bookmarks)], animated: false)

      XCTAssertEqual(drawer.drawerNavigationController.renderedRoutes, [.destination(.bookmarks)])
      XCTAssertEqual(drawer.drawerNavigationController.viewControllers.count, 2)

      drawer.setOpen(false, animated: false)

      XCTAssertFalse(drawer.isOpen)
      XCTAssertTrue(drawer.drawerNavigationController.renderedRoutes.isEmpty)
      XCTAssertEqual(drawer.drawerNavigationController.viewControllers.count, 1)
    }
  }
#endif
