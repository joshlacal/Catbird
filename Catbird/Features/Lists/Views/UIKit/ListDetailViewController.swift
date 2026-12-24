#if os(iOS)
  import OSLog
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  /// Direct UIKit list detail controller mounting `FeedCollectionViewControllerIntegrated`
  /// directly for curated list feeds, and hosting People / Moderation views cleanly.
  @MainActor
  final class ListDetailViewController: UIViewController, CatbirdShellChildController {
    let listURIString: String
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let viewModel: ListDetailViewModel?
    private var selectedTab: ListDetailTab { self.viewModel?.selectedTab ?? .feed }
    private(set) var activeFeedCollectionController: FeedCollectionViewControllerIntegrated?
    private var hostedContentController: CatbirdHostingController<AnyView>?
    private var segmentedControl: UISegmentedControl?

    private var viewModelObserver: UIKitStateObserver<ListDetailViewModel>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didStartInitialLoad = false
    private var didTearDown = false

    private var isPeopleOnlyList: Bool {
      guard let viewModel, viewModel.listDetails != nil else { return false }
      return !viewModel.hasPostsFeed
    }

    init(
      listURIString: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.listURIString = listURIString
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.pathBinding = pathBinding
      self.viewModel = ListDetailViewModel(listURIString: listURIString, appState: appState)
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.tearDown()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.view.backgroundColor = .clear
      self.configureSegmentedControl()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.bindObservers()
      self.reconcileContent()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      if !self.didStartInitialLoad, let viewModel = self.viewModel {
        self.didStartInitialLoad = true
        self.loadTask = Task { @MainActor [weak self] in
          guard self != nil else { return }
          await viewModel.loadInitialData()
        }
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title =
        self.viewModel?.listDetails?.name
        ?? String(localized: "List", comment: "Fallback navigation title for list detail screen")
      navigationItem.largeTitleDisplayMode = .inline
      if self.isPeopleOnlyList || self.viewModel == nil {
        navigationItem.titleView = nil
      } else {
        navigationItem.titleView = self.segmentedControl
        let index = ListDetailTab.allCases.firstIndex(of: self.selectedTab) ?? 0
        if self.segmentedControl?.selectedSegmentIndex != index {
          self.segmentedControl?.selectedSegmentIndex = index
        }
      }
    }

    private func tearDown() {
      guard !self.didTearDown else { return }
      self.didTearDown = true
      self.loadTask?.cancel()
      self.loadTask = nil
      self.viewModelObserver?.stopObserving()
      self.viewModelObserver = nil
      self.sceneObserver?.stopObserving()
      self.sceneObserver = nil
    }

    private func configureSegmentedControl() {
      let control = UISegmentedControl(
        items: ListDetailTab.allCases.map { String(localized: $0.title) }
      )
      control.selectedSegmentIndex = ListDetailTab.allCases.firstIndex(of: self.selectedTab) ?? 0
      control.addTarget(self, action: #selector(self.handleSegmentChanged(_:)), for: .valueChanged)
      self.segmentedControl = control
    }

    @objc private func handleSegmentChanged(_ sender: UISegmentedControl) {
      let tabs = ListDetailTab.allCases
      guard tabs.indices.contains(sender.selectedSegmentIndex) else { return }
      self.viewModel?.selectedTab = tabs[sender.selectedSegmentIndex]
      self.reconcileContent()
    }

    private func bindObservers() {
      if let viewModel = self.viewModel {
        self.viewModelObserver = UIKitStateObserver(
          observing: viewModel,
          tracking: { viewModel in
            _ = (
              viewModel.listDetails?.cid,
              viewModel.listDetails?.purpose,
              viewModel.isLoading,
              viewModel.errorMessage
            )
          },
          onChange: { [weak self] _ in
            guard let self else { return }
            self.configureShellNavigationItem(self.shellNavigationItem)
            self.reconcileContent()
          }
        )
      }
      self.sceneObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { _ = $0.isInvalidated },
        onChange: { [weak self] context in
          if context.isInvalidated {
            self?.tearDown()
          }
        }
      )
    }

    func reconcileContent() {
      let shouldUseDirectFeed = self.viewModel != nil && !self.isPeopleOnlyList && self.selectedTab == .feed
      if shouldUseDirectFeed {
        self.mountDirectFeedIfNeeded()
      } else {
        self.mountHostedDetailView()
      }
    }

    private func mountDirectFeedIfNeeded() {
      guard let viewModel = self.viewModel else { return }
      self.removeHostedController()
      if self.activeFeedCollectionController == nil {
        let feedType = FetchType.list(viewModel.listURI)
        let stateManager = FeedStateStore.shared.stateManager(for: feedType, appState: self.appState)
        let viewportState = self.sceneContext.feedViewportStore.state(
          accountDID: self.sceneContext.accountDID,
          feedType: feedType
        )
        let feedVC = FeedCollectionViewControllerIntegrated(
          stateManager: stateManager,
          viewportState: viewportState,
          sceneContext: self.sceneContext,
          navigationPath: self.pathBinding
        )
        self.addChild(feedVC)
        feedVC.view.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(feedVC.view)
        NSLayoutConstraint.activate([
          feedVC.view.topAnchor.constraint(equalTo: self.view.topAnchor),
          feedVC.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          feedVC.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
          feedVC.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
        ])
        feedVC.didMove(toParent: self)
        feedVC.view.accessibilityIdentifier = "listDetail.feedCollection"
        self.activeFeedCollectionController = feedVC

        Task { @MainActor [weak stateManager] in
          guard let stateManager else { return }
          if stateManager.posts.isEmpty {
            await stateManager.loadInitialData()
          }
        }
      }
      if let collectionView = self.activeFeedCollectionController?.collectionView {
        self.setShellContentScrollView(collectionView, for: .all)
      }
    }

    private func mountHostedDetailView() {
      self.removeDirectFeedController()
      let rootView: AnyView
      if let viewModel {
        rootView = AnyView(ListDetailView(membersOf: viewModel, path: self.pathBinding))
      } else {
        rootView = AnyView(ListDetailView(listURIString: self.listURIString, path: self.pathBinding))
      }
      if let hosted = self.hostedContentController {
        hosted.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: rootView
        )
        return
      }
      let hosted = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      self.addChild(hosted)
      hosted.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(hosted.view)
      NSLayoutConstraint.activate([
        hosted.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        hosted.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        hosted.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        hosted.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      hosted.didMove(toParent: self)
      self.hostedContentController = hosted
    }

    private func removeDirectFeedController() {
      guard let feedVC = self.activeFeedCollectionController else { return }
      feedVC.willMove(toParent: nil)
      feedVC.view.removeFromSuperview()
      feedVC.removeFromParent()
      self.activeFeedCollectionController = nil
      self.setShellContentScrollView(nil, for: .all)
    }

    private func removeHostedController() {
      guard let hosted = self.hostedContentController else { return }
      hosted.willMove(toParent: nil)
      hosted.view.removeFromSuperview()
      hosted.removeFromParent()
      self.hostedContentController = nil
    }
  }
#endif
