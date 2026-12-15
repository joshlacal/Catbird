#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("CatbirdShellEnvironment", .serialized)
  @MainActor
  struct CatbirdShellEnvironmentTests {
    @Test func hostingControllerPreservesDefaultSafeAreaRegions() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:shellenv-\(UUID().uuidString.lowercased())",
        client: client
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let shellEnvironment = CatbirdShellEnvironment()
      let hosting = CatbirdHostingController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        rootView: Text("Leaf")
      )

      _ = hosting.view
      #expect(hosting.safeAreaRegions == .all)
      #expect(hosting.safeAreaRegions.contains(.container))
      #expect(hosting.safeAreaRegions.contains(.keyboard))
    }

    @Test func ageProtectedContainerMountsDirectContentWhenAllowedAndSwapsGateWhenWithheld() async {
      let checker = AgeAccessControlledChecker()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:agecontainer-\(UUID().uuidString.lowercased())",
        client: client,
        regulatoryChecker: checker
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      // Wait for initial preflight to block while checking.
      let initialRefresh = await ageAccessJoinedRefresh(appState.ageAccess)
      await checker.waitForCalls(1)
      #expect(!appState.ageAccess.allows(.generalContent))

      let contentVC = ScrollProbeViewController()
      let container = AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        contentController: contentVC
      )

      _ = container.view
      #expect(container.activeContentController == nil)
      #expect(container.children.count == 1)
      #expect(container.children.first is CatbirdHostingController<PlatformAgeProtectedContent<EmptyView>>)
      #expect(container.contentScrollView(for: .bottom) == nil)

      // Resolve preflight with adult age band so access flips to allowed.
      await checker.resolve(
        1,
        with: PlatformAgeSignal(
          requirement: .ageCheckRequired,
          ageBand: .adult,
          significantChangeConsentRequired: false
        )
      )
      await initialRefresh.value

      for _ in 0..<20 where container.activeContentController !== contentVC {
        await Task.yield()
      }

      #expect(appState.ageAccess.allows(.generalContent))
      #expect(container.activeContentController === contentVC)
      #expect(container.children.count == 1)
      #expect(container.children.first === contentVC)
      #expect(container.contentScrollView(for: .bottom) === contentVC.scrollView)
    }

    @Test func shellEnvironmentUpdateAppliesValuesAndSkipsRedundantWrites() {
      let env = CatbirdShellEnvironment()
      var values = EnvironmentValues()
      values.colorScheme = .dark
      values.displayScale = 3.0
      values.dynamicTypeSize = .accessibility2
      values.legibilityWeight = .bold
      let customTheme = CatbirdThemeColors.resolve(
        colorScheme: .dark,
        darkThemeMode: .black,
        accent: .sunrise
      )
      values.catbirdTheme = customTheme

      let actions = MainComposeOverlayActions()
      env.update(from: values, modelContext: nil, composeOverlayActions: actions)

      #expect(env.colorScheme == .dark)
      #expect(env.displayScale == 3.0)
      #expect(env.dynamicTypeSize == .accessibility2)
      #expect(env.legibilityWeight == .bold)
      #expect(env.catbirdTheme == customTheme)
      #expect(env.composeOverlayActions === actions)
    }

    @Test func fabHostViewAnchorsToSafeAreaLayoutGuideAndExposesZoomSource() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:fabhost-\(UUID().uuidString.lowercased())",
        client: client
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let parent = UIViewController()
      parent.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      parent.additionalSafeAreaInsets = UIEdgeInsets(top: 59, left: 0, bottom: 83, right: 0)

      let fabHost = CatbirdFABHostView(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      ) {
        Color.clear.frame(width: FAB.circleSize, height: FAB.circleSize)
      }

      fabHost.install(in: parent)
      parent.view.layoutIfNeeded()

      #expect(fabHost.zoomSourceView.isDescendant(of: fabHost))
      #expect(fabHost.frame.width > 0)
      #expect(fabHost.frame.height > 0)
      #expect(abs(fabHost.frame.maxX - (parent.view.safeAreaLayoutGuide.layoutFrame.maxX - Space.xl)) <= 1)
      #expect(abs(fabHost.frame.maxY - (parent.view.safeAreaLayoutGuide.layoutFrame.maxY - Space.xl)) <= 1)
    }

    @Test func hostingControllerDeliversActiveScenePhaseToHostedViews() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:scenephase-\(UUID().uuidString.lowercased())",
        client: client
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let probe = ScenePhaseProbeBox()
      let shellEnvironment = CatbirdShellEnvironment()
      let hosting = CatbirdHostingController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        rootView: ScenePhaseProbeView(box: probe)
      )

      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = hosting
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      try await Self.waitForScenePhase(.active, in: probe, window: window)
      #expect(probe.lastPhase == .active)

      // Live updates from the outer SwiftUI WindowGroup propagate reactively into hosted leaves.
      var backgroundValues = EnvironmentValues()
      backgroundValues.scenePhase = .background
      shellEnvironment.update(
        from: backgroundValues, modelContext: nil, composeOverlayActions: shellEnvironment.composeOverlayActions
      )
      try await Self.waitForScenePhase(.background, in: probe, window: window)
      #expect(probe.lastPhase == .background)

      var activeValues = EnvironmentValues()
      activeValues.scenePhase = .active
      shellEnvironment.update(
        from: activeValues, modelContext: nil, composeOverlayActions: shellEnvironment.composeOverlayActions
      )
      try await Self.waitForScenePhase(.active, in: probe, window: window)
      #expect(probe.lastPhase == .active)
    }

    private static func waitForScenePhase(
      _ expected: ScenePhase, in probe: ScenePhaseProbeBox, window: UIWindow
    ) async throws {
      let deadline = ContinuousClock.now + .seconds(2)
      while probe.lastPhase != expected, ContinuousClock.now < deadline {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
      }
    }

    @Test func shellEnvironmentUpdateDoesNotSelfSubscribeUnderObservationTracking() {
      let env = CatbirdShellEnvironment()
      var values = EnvironmentValues()
      values.colorScheme = .dark
      values.displayScale = 3.0
      values.dynamicTypeSize = .accessibility2
      values.legibilityWeight = .bold
      values.scenePhase = .background

      let actions = MainComposeOverlayActions()
      var subscribed = false
      withObservationTracking {
        env.update(from: values, modelContext: nil, composeOverlayActions: actions)
      } onChange: {
        subscribed = true
      }

      // A subsequent update must not invalidate the updateUIViewController scope that ran pass 1.
      var nextValues = values
      nextValues.colorScheme = .light
      nextValues.displayScale = 2.0
      env.update(from: nextValues, modelContext: nil, composeOverlayActions: actions)

      #expect(!subscribed, "CatbirdShellEnvironment.update must not read tracked properties before writing them")
    }

    @Test func rootShellRepeatedLayoutDoesNotSynchronouslyFireModalBlockedChange() async {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:rootshell-layout-\(UUID().uuidString.lowercased())",
        client: client
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let shell = CatbirdRootShellViewController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = shell
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      window.layoutIfNeeded()

      var synchronousCallbacks = 0
      shell.onModalBlockedChange = { _ in
        synchronousCallbacks += 1
      }

      shell.view.setNeedsLayout()
      shell.view.layoutIfNeeded()
      shell.view.setNeedsLayout()
      shell.view.layoutIfNeeded()

      #expect(synchronousCallbacks == 0)
    }

    @Test func ageProtectedContainerForwardsNavigationItemScrollViewAndUnwrappedController() async {
      let checker = AgeAccessControlledChecker()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:seam-forward-\(UUID().uuidString.lowercased())",
        client: client,
        regulatoryChecker: checker
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let initialRefresh = await ageAccessJoinedRefresh(appState.ageAccess)
      await checker.waitForCalls(1)

      let child = ShellChildProbeViewController()
      #expect(child.shellNavigationItem === child.navigationItem)

      let container = AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        contentController: child
      )
      container.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .add)
      container.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel)
      container.navigationItem.titleView = UIView()
      container.navigationItem.searchController = UISearchController()
      container.navigationItem.titleMenuProvider = { _ in nil }

      // While withheld, gate clears chrome and scroll view.
      #expect(container.unwrappedContentController == nil)
      #expect(container.navigationItem.rightBarButtonItems == nil)
      #expect(container.navigationItem.leftBarButtonItems == nil)
      #expect(container.navigationItem.titleView == nil)
      #expect(container.navigationItem.searchController == nil)
      #expect(container.navigationItem.titleMenuProvider == nil)
      #expect(container.contentScrollView(for: .bottom) == nil)

      await checker.resolve(
        1,
        with: PlatformAgeSignal(
          requirement: .ageCheckRequired,
          ageBand: .adult,
          significantChangeConsentRequired: false
        )
      )
      await initialRefresh.value

      for _ in 0..<20 where container.activeContentController !== child {
        await Task.yield()
      }

      #expect(container.unwrappedContentController === child)
      #expect(child.shellNavigationItem === container.navigationItem)
      #expect(container.navigationItem.title == "Shell Child Title")
      #expect(container.navigationItem.largeTitleDisplayMode == .never)
      #expect(container.navigationItem.rightBarButtonItems?.count == 1)
      #expect(container.navigationItem.leftBarButtonItems?.count == 1)
      #expect(container.navigationItem.titleView === child.probeTitleView)
      #expect(container.navigationItem.searchController === child.probeSearchController)
      #expect(container.navigationItem.hidesSearchBarWhenScrolling == false)
      #expect(container.navigationItem.preferredSearchBarPlacement == .stacked)
      #expect(container.navigationItem.style == .browser)
      #expect(container.navigationItem.titleMenuProvider != nil)
      #expect(container.navigationItem.backAction?.title == "Back Probe")
      #expect(child.didConfigureShellNavItem)
      #expect(container.contentScrollView(for: .top) === child.scrollView)
      #expect(container.contentScrollView(for: .bottom) === child.scrollView)

      let replacementScroll = UIScrollView()
      child.setShellContentScrollView(replacementScroll, for: .all)
      #expect(child.contentScrollView(for: .bottom) === replacementScroll)
      #expect(container.contentScrollView(for: .bottom) === replacementScroll)
    }
  }

  @MainActor
  private final class ScenePhaseProbeBox {
    var lastPhase: ScenePhase?
  }

  private struct ScenePhaseProbeView: View {
    @Environment(\.scenePhase) private var scenePhase
    let box: ScenePhaseProbeBox

    var body: some View {
      Color.clear
        .frame(width: 44, height: 44)
        .onAppear { self.box.lastPhase = self.scenePhase }
        .onChange(of: self.scenePhase) { _, phase in self.box.lastPhase = phase }
    }
  }

  @MainActor
  private final class ScrollProbeViewController: UIViewController {
    let scrollView = UIScrollView()

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.addSubview(self.scrollView)
      self.setContentScrollView(self.scrollView, for: .all)
    }
  }

  @MainActor
  private final class ShellChildProbeViewController: UIViewController, CatbirdShellChildController {
    let scrollView = UIScrollView()
    let probeTitleView = UIView()
    let probeSearchController = UISearchController()
    var didConfigureShellNavItem = false

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.addSubview(self.scrollView)
      self.navigationItem.title = "Child Initial Title"
      self.navigationItem.largeTitleDisplayMode = .never
      self.navigationItem.titleView = self.probeTitleView
      self.navigationItem.titleMenuProvider = { _ in UIMenu(children: []) }
      self.navigationItem.leftBarButtonItems = [UIBarButtonItem(systemItem: .close)]
      self.navigationItem.rightBarButtonItems = [UIBarButtonItem(systemItem: .done)]
      self.navigationItem.searchController = self.probeSearchController
      self.navigationItem.hidesSearchBarWhenScrolling = false
      self.navigationItem.preferredSearchBarPlacement = .stacked
      self.navigationItem.backAction = UIAction(title: "Back Probe") { _ in }
      self.navigationItem.style = .browser
      self.setShellContentScrollView(self.scrollView, for: .all)
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      self.didConfigureShellNavItem = true
      navigationItem.title = "Shell Child Title"
    }
  }
#endif
