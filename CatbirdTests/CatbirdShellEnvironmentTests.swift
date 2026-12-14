#if os(iOS)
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
#endif
