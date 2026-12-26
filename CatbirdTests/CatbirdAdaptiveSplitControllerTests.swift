#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("CatbirdAdaptiveSplitController", .serialized)
  @MainActor
  struct CatbirdAdaptiveSplitControllerTests {
    @Test func wideAdaptiveSplitsAt800AndTransfersControllersWithoutRecreation() {
      let primaryRoot = UIViewController()
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: primaryRoot,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )

      // Start compact at 799pt: stays single-pane and pushes onto primaryNavigationController.
      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 799, height: 900)
      split.view.layoutIfNeeded()
      #expect(!split.isSplitActive)
      #expect(!split.showsDetailPane)

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      split.apply(routes: [route1, route2], animated: false)
      #expect(split.primaryNavigationController.viewControllers.count == 3)
      let vc1 = split.primaryNavigationController.viewControllers[1]
      let vc2 = split.primaryNavigationController.viewControllers[2]

      // Expand to 800pt regular: transfers VCs into detailNavigationController with identical identity.
      split.view.frame = CGRect(x: 0, y: 0, width: 800, height: 900)
      split.view.layoutIfNeeded()
      #expect(split.isSplitActive)
      #expect(split.showsDetailPane)
      #expect(split.primaryNavigationController.viewControllers == [primaryRoot])
      #expect(split.detailNavigationController?.viewControllers.count == 3)
      #expect(split.detailNavigationController?.viewControllers[1] === vc1)
      #expect(split.detailNavigationController?.viewControllers[2] === vc2)

      // Shrink back to 390pt compact: moves detail VCs back onto primaryNavigationController with identical identity.
      split.traitOverrides.horizontalSizeClass = .compact
      split.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      split.view.layoutIfNeeded()
      #expect(!split.isSplitActive)
      #expect(!split.showsDetailPane)
      #expect(split.primaryNavigationController.viewControllers == [primaryRoot, vc1, vc2])
    }

    @Test func wideAdaptiveFoldDivisionReserves24ptSeparatorAndSets400ptPrimaryWidth() {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: UIViewController(),
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )
      split.testDivisionsOverride = [
        AdaptiveDetailDivision(frame: CGRect(x: 400, y: 0, width: 24, height: 900), isActive: true)
      ]

      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 867, height: 900)
      split.apply(routes: [.destination(.bookmarks)], animated: false)
      split.view.layoutIfNeeded()

      #expect(split.showsDetailPane)
      #expect(split.currentPrimaryWidth == 400)
      #expect(split.currentSeparatorWidth == 24)
      #expect(split.primaryNavigationController.view.frame.width == 400)
      #expect(split.separatorView.frame.width == 24)
      #expect(split.detailNavigationController?.view.frame.minX == 424)
    }

    @Test func regularSplitActivatesAt768ClampsPrimaryWidthAndKeepsEmptyPlaceholderVisible() {
      let placeholder = UIViewController()
      let split = CatbirdAdaptiveSplitController(
        policy: .regularSplit(minPrimaryWidth: 320, idealPrimaryWidth: 360, maxPrimaryWidth: 400),
        primaryRootViewController: UIViewController(),
        detailPlaceholderViewController: placeholder,
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )

      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
      split.view.layoutIfNeeded()

      #expect(split.isSplitActive)
      #expect(split.showsDetailPane)
      #expect(split.currentPrimaryWidth == 320)
      #expect(split.detailNavigationController?.viewControllers == [placeholder])

      // Wide screen clamps primary column at 400pt.
      split.view.frame = CGRect(x: 0, y: 0, width: 1366, height: 1024)
      split.view.layoutIfNeeded()
      #expect(split.currentPrimaryWidth == 400)
    }

    @Test func primaryNavigationReplacesDetailStackWhileDetailNavigationAppends() {
      var reportedRoutes: [[CatbirdRoute]] = []
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: UIViewController(),
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { reportedRoutes.append($0) }
      )

      split.traitOverrides.horizontalSizeClass = .regular
      split.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
      split.view.layoutIfNeeded()

      let route1 = CatbirdRoute.destination(.profile("did:plc:alice"))
      let route2 = CatbirdRoute.destination(.bookmarks)
      let route3 = CatbirdRoute.destination(.hashtag("swift"))

      // Primary navigation starts detail stack at [route1].
      split.navigateFromPrimary(route1, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [route1])

      // Detail navigation appends route2 -> [route1, route2].
      split.navigateInDetail(route2, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [route1, route2])

      // Tapping a new item in primary replaces the entire detail stack -> [route3].
      split.navigateFromPrimary(route3, animated: false)
      #expect(split.detailNavigationController?.renderedRoutes == [route3])
      #expect(reportedRoutes.last == [route3])
    }

    // MARK: - Room for the tab bar

    /// On iPad the tab bar shares a row with a single column’s bar and has a row of its own above two columns. UIKit
    /// gets that right for a tab that appears, so a column that comes or goes later must lead to the same place, for the
    /// bars and for the page below them.
    @Test(
      "The tab bar covers neither column’s bar, and no gap stays when a column closes",
      .enabled { await UIDevice.current.userInterfaceIdiom == .pad },
      arguments: [false, true])
    func columnsClearTabBar(animated: Bool) async throws {
      let one = try await SplitTab(routes: [])
      let two = try await SplitTab(routes: SplitTab.detail)
      defer {
        one.close()
        two.close()
      }
      let sharedRow = one.split.view.safeAreaInsets.top
      let ownRow = two.split.view.safeAreaInsets.top
      try #require(sharedRow < ownRow)

      one.split.apply(routes: SplitTab.detail, animated: animated)
      one.window.layoutIfNeeded()
      #expect(one.split.view.safeAreaInsets.top == ownRow)
      #expect(one.gapBelowBar == 0)

      one.split.apply(routes: [], animated: animated)
      one.window.layoutIfNeeded()
      #expect(one.split.view.safeAreaInsets.top == sharedRow)
      #expect(one.gapBelowBar == 0)
    }

    /// Only an iPad shows what this is for. Elsewhere the change is gone before the columns could notice it.
    @Test("A column that comes or goes changes the safe area, so that UIKit works out the room for the tab bar again")
    func columnChangeTouchesSafeArea() async throws {
      let tab = try await SplitTab(routes: [])
      defer { tab.close() }
      let changes = InsetChanges(of: tab.split)

      tab.split.apply(routes: SplitTab.detail, animated: false)
      let opened = changes.count
      #expect(opened > 0)

      tab.split.apply(routes: [], animated: false)
      #expect(changes.count > opened)
      #expect(tab.split.additionalSafeAreaInsets == .zero)
    }

    @Test("A column that closes slides away, also when a layout pass follows at once")
    func closingColumnSlidesAway() async throws {
      let tab = try await SplitTab(routes: SplitTab.detail)
      defer { tab.close() }
      let detail = try #require(tab.split.detailNavigationController)
      try #require(detail.view.superview === tab.split.view)

      tab.split.apply(routes: [], animated: true)
      tab.split.view.setNeedsLayout()
      tab.split.view.layoutIfNeeded()
      #expect(detail.view.superview === tab.split.view)
      #expect(detail.view.frame.minX.rounded() == tab.split.view.bounds.maxX)

      try await PostListTestSupport.waitUntil(window: tab.window) { detail.view.superview == nil }
      #expect(tab.split.children == [tab.split.primaryNavigationController])
    }

    @Test("A column that opens again while it is closing stays")
    func reopenedColumnStays() async throws {
      let tab = try await SplitTab(routes: SplitTab.detail)
      defer { tab.close() }
      let detail = try #require(tab.split.detailNavigationController)

      tab.split.apply(routes: [], animated: true)
      tab.split.apply(routes: SplitTab.detail, animated: true)
      // Longer than a column takes to close and a page to slide away.
      try await Task.sleep(for: .milliseconds(400))
      try await PostListTestSupport.waitUntil(window: tab.window) { detail.transitionCoordinator == nil }

      #expect(detail.parent === tab.split)
      #expect(detail.view.superview === tab.split.view)
      #expect(detail.view.frame.maxX.rounded() == tab.split.view.bounds.maxX)
      #expect(tab.split.currentRoutes == SplitTab.detail)
      #expect(detail.renderedRoutes == SplitTab.detail)
      #expect(detail.viewControllers.count == 2)
      #expect(detail.topViewController?.viewIfLoaded?.window === tab.window, "The column shows no page")
    }
  }

  /// Two columns as the only tab of a tab bar controller, on screen.
  @MainActor
  private struct SplitTab {
    static let detail = [CatbirdRoute.destination(.bookmarks)]

    let window: UIWindow
    let split: CatbirdAdaptiveSplitController

    init(routes: [CatbirdRoute]) async throws {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: UIViewController(),
        makeViewController: { _ in UIViewController() },
        onRoutesChanged: { _ in }
      )
      split.traitOverrides.horizontalSizeClass = .regular
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 834, height: 1210)
      window.rootViewController = UITabBarController(
        tabs: [UITab(title: "Home", image: nil, identifier: "home") { _ in split }])
      split.apply(routes: routes, animated: false)
      window.isHidden = false
      self.window = window
      self.split = split
      try await PostListTestSupport.waitUntil(window: window) {
        split.view.safeAreaInsets.top > 0 && split.isSplitActive && split.showsDetailPane == !routes.isEmpty
          && self.gapBelowBar == 0
      }
    }

    /// What the first column’s page keeps free below its bar.
    var gapBelowBar: CGFloat {
      let column = self.split.primaryNavigationController
      return (column.topViewController?.view.safeAreaInsets.top ?? 0) - column.navigationBar.frame.maxY
    }

    func close() {
      self.window.isHidden = true
      self.window.rootViewController = nil
    }
  }

  @MainActor
  private final class InsetChanges {
    private(set) var count = 0
    private var observation: NSKeyValueObservation?

    init(of controller: UIViewController) {
      self.observation = controller.observe(\.additionalSafeAreaInsets) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.count += 1 }
      }
    }
  }
#endif
