#if os(iOS) && DEBUG
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  import XCTest
  @testable import Catbird

  /// A focused hosting fixture for Home's embedding contract. This is not a
  /// reproduction of the user screenshot or an assertion about live feed data.
  @MainActor
  final class FeedHostingInsetTests: XCTestCase {
    final class Controller: UIViewController {
      let collection: UICollectionView
      var source: UICollectionViewDiffableDataSource<Int, Int>!
      let restoration = FeedViewportRestoration(anchor: nil)

      init() {
        var config = UICollectionLayoutListConfiguration(appearance: .plain)
        config.headerMode = .none
        config.footerMode = .none
        collection = UICollectionView(
          frame: .zero,
          collectionViewLayout: UICollectionViewCompositionalLayout.list(using: config))
        super.init(nibName: nil, bundle: nil)
      }
      required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
      override func viewDidLoad() {
        super.viewDidLoad()
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collection.contentInset = .zero
        collection.contentInsetAdjustmentBehavior = .automatic
        view.addSubview(collection)
        let registration = UICollectionView.CellRegistration<UICollectionViewListCell, Int> { cell, _, _ in
          cell.contentConfiguration = UIHostingConfiguration {
            Text("A single-line feed row").appFont(AppTextRole.body).padding(.top, Space.sm)
              .frame(maxWidth: .infinity, alignment: .leading)
              .fixedSize(horizontal: false, vertical: true)
          }.margins(.all, 0)
        }
        source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, id in
          collection.dequeueConfiguredReusableCell(using: registration, for: index, item: id)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
        snapshot.appendSections([0])
        snapshot.appendItems(Array(0..<50))
        source.apply(snapshot, animatingDifferences: false)
      }
      override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        collection.layoutIfNeeded()
        if source != nil {
          restoration.restoreIfReady(
            in: collection, postCount: source.snapshot().numberOfItems,
            isLoading: false, indexPathFor: { _ in nil })
        }
      }
    }
    struct Bridge: UIViewControllerRepresentable {
      let controller: Controller
      func makeUIViewController(context: Context) -> Controller { controller }
      func updateUIViewController(_ controller: Controller, context: Context) {}
    }

    func testNarrowLargeTextEmbeddingKeepsFirstPostAtEffectiveTop() async throws {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      defer { window.isHidden = true }
      window.frame = CGRect(x: 0, y: 0, width: 320, height: 700)
      let controller = Controller()
      let host = UIHostingController(
        rootView: NavigationStack {
          Bridge(controller: controller)
            .ignoresSafeArea()
            .navigationTitle("Timeline")
            .toolbarTitleDisplayMode(.large)
        }.dynamicTypeSize(.accessibility3))
      window.rootViewController = host
      window.isHidden = false
      for _ in 0..<8 {
        try await Task.sleep(for: .milliseconds(20))
        host.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
      }
      let collection = controller.collection
      let first = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
      XCTAssertEqual(
        first.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top, 0, accuracy: 1)
      XCTAssertGreaterThan(first.frame.height, 0)
    }

    func testLargeTitleFirstLayoutAndReuseHaveNoExtraCollectionOverscroll() async throws {
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      defer { window.isHidden = true }
      let controller = Controller()
      let host = UIHostingController(
        rootView: NavigationStack {
          Bridge(controller: controller)
            .ignoresSafeArea()
            .navigationTitle("Timeline")
            .toolbarTitleDisplayMode(.large)
        })
      window.rootViewController = host
      window.isHidden = false
      for _ in 0..<8 {
        try await Task.sleep(for: .milliseconds(20))
        host.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
      }
      let collection = controller.collection
      let first = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
      XCTAssertEqual(collection.contentOffset.y + collection.adjustedContentInset.top, 0, accuracy: 1)
      XCTAssertEqual(
        first.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top, 0, accuracy: 1)
      let initialHeight = first.frame.height
      collection.contentOffset.y = 500
      collection.layoutIfNeeded()
      collection.contentOffset.y = -collection.adjustedContentInset.top
      collection.layoutIfNeeded()
      let returned = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
      XCTAssertEqual(returned.frame.height, initialHeight, accuracy: 2)
      let geometry = FeedLayoutGeometry.capture(in: collection) {
        controller.source.itemIdentifier(for: $0).map { String($0) }
      }
      XCTAssertEqual(geometry.contentInset, .zero)
      XCTAssertFalse(geometry.isRefreshing)
    }
  }

  @Suite("DirectUIKitFeedShellHosting", .serialized)
  @MainActor
  struct DirectUIKitFeedShellHostingTests {
    private func makeAllowedAppState(didPrefix: String) async -> (AppState, SceneNavigationContext) {
      let checker = AgeAccessControlledChecker()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(
        userDID: "did:plc:\(didPrefix)-\(UUID().uuidString.lowercased())",
        client: client,
        regulatoryChecker: checker
      )
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      let initialRefresh = await ageAccessJoinedRefresh(appState.ageAccess)
      await checker.waitForCalls(1)
      await checker.resolve(
        1,
        with: PlatformAgeSignal(
          requirement: .ageCheckRequired,
          ageBand: .adult,
          significantChangeConsentRequired: false
        )
      )
      await initialRefresh.value
      return (appState, sceneContext)
    }

    @Test func homeFeedControllerMountsFullBleedRegistersScrollViewAndAnchorsFAB() async throws {
      let (appState, sceneContext) = await self.makeAllowedAppState(didPrefix: "homefeed-host")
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
      window.makeKeyAndVisible()
      defer {
        window.isHidden = true
      }

      shell.view.frame = window.bounds
      shell.view.layoutIfNeeded()

      let rootContainer = try #require(
        shell.mainTabBarController.homeSplitController.primaryNavigationController.viewControllers.first
          as? AgeProtectedContainerViewController
      )
      let homeVC = try #require(rootContainer.unwrappedContentController as? HomeFeedViewController)
      let feedVC = try #require(homeVC.feedController)
      let fabHost = try #require(homeVC.fabHostView)

      homeVC.view.layoutIfNeeded()
      feedVC.view.layoutIfNeeded()

      #expect(rootContainer.contentScrollView(for: .bottom) === feedVC.collectionView)
      #expect(homeVC.contentScrollView(for: .bottom) === feedVC.collectionView)
      #expect(feedVC.view.frame == homeVC.view.bounds)
      #expect(homeVC.view.frame == rootContainer.view.bounds)
      #expect(abs(fabHost.frame.maxX - (homeVC.view.safeAreaLayoutGuide.layoutFrame.maxX - Space.xl)) <= 1)
      #expect(abs(fabHost.frame.maxY - (homeVC.view.safeAreaLayoutGuide.layoutFrame.maxY - Space.xl)) <= 1)
      #expect(homeVC.fabZoomSourceView === fabHost.zoomSourceView)
      #expect(shell.activeFABZoomSourceView === fabHost.zoomSourceView)
      #expect(!feedVC.hasScheduledScrollReturnSettleCheckForTesting)
    }

    @Test func destinationFactoryCreatesDirectFeedScreenControllersWithScrollRegistration() async throws {
      let (appState, sceneContext) = await self.makeAllowedAppState(didPrefix: "feedscreen-factory")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let factory = CatbirdDestinationViewControllerFactory(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      var path = CatbirdNavigationPath()
      let pathBinding = Binding(get: { path }, set: { path = $0 })
      let feedURI = try ATProtocolURI(uriString: "at://did:plc:creator/app.bsky.feed.generator/whats-hot")

      for route in [CatbirdRoute.destination(.feed(feedURI)), CatbirdRoute.destination(.timeline)] {
        let container = try #require(
          factory.makeViewController(for: route, pathBinding: pathBinding) as? AgeProtectedContainerViewController
        )
        let screenVC = try #require(container.unwrappedContentController as? FeedScreenViewController)
        let feedVC = try #require(screenVC.feedController)
        #expect(container.contentScrollView(for: .bottom) === feedVC.collectionView)
        #expect(container.navigationItem.largeTitleDisplayMode == .always)
        #expect(!(container.unwrappedContentController is UIHostingController<AnyView>))
      }
    }
  }
#endif
