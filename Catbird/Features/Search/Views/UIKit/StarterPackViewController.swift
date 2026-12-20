#if os(iOS)
  import OSLog
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  @MainActor
  @Observable
  final class StarterPackScreenUIState {
    var resolvedURI: ATProtocolURI?
    var starterPack: AppBskyGraphDefs.StarterPackView?
    var selectedTab: StarterPackTab = .people
    var isLoading = false
    var errorMessage: String?

    enum StarterPackTab: Int, CaseIterable {
      case people
      case feeds
      case posts

      var title: String {
        switch self {
        case .people:
          return String(localized: "People", comment: "People tab in starter pack")
        case .feeds:
          return String(localized: "Feeds", comment: "Feeds tab in starter pack")
        case .posts:
          return String(localized: "Posts", comment: "Posts tab in starter pack")
        }
      }
    }
  }

  /// Direct UIKit starter pack controller handling both full AT URIs and `go.bsky.app` short codes,
  /// mounting `FeedCollectionViewControllerIntegrated` directly when viewing the Posts tab.
  @MainActor
  final class StarterPackViewController: UIViewController, CatbirdShellChildController {
    let initialURI: ATProtocolURI?
    let shortCode: String?
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let state = StarterPackScreenUIState()
    var activeFeedCollectionController: FeedCollectionViewControllerIntegrated?
    var hostedContentController: CatbirdHostingController<AnyView>?
    var segmentedControl: UISegmentedControl?

    var stateObserver: UIKitStateObserver<StarterPackScreenUIState>?
    var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    var loadTask: Task<Void, Never>?
    var didStartInitialLoad = false
    var didTearDown = false

    init(
      uri: ATProtocolURI,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.initialURI = uri
      self.shortCode = nil
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.pathBinding = pathBinding
      self.state.resolvedURI = uri
      super.init(nibName: nil, bundle: nil)
    }

    init(
      shortCode: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.initialURI = nil
      self.shortCode = shortCode
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.pathBinding = pathBinding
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
      if !self.didStartInitialLoad {
        self.didStartInitialLoad = true
        self.startLoad()
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = String(
        localized: "Starter Pack",
        comment: "Navigation title for starter pack screen"
      )
      navigationItem.largeTitleDisplayMode = .inline
      if self.state.starterPack != nil {
        navigationItem.titleView = self.segmentedControl
        if self.segmentedControl?.selectedSegmentIndex != self.state.selectedTab.rawValue {
          self.segmentedControl?.selectedSegmentIndex = self.state.selectedTab.rawValue
        }
      } else {
        navigationItem.titleView = nil
      }
    }

    func tearDown() {
      guard !self.didTearDown else { return }
      self.didTearDown = true
      self.loadTask?.cancel()
      self.loadTask = nil
      self.stateObserver?.stopObserving()
      self.stateObserver = nil
      self.sceneObserver?.stopObserving()
      self.sceneObserver = nil
    }

    private func configureSegmentedControl() {
      let control = UISegmentedControl(
        items: StarterPackScreenUIState.StarterPackTab.allCases.map(\.title)
      )
      control.selectedSegmentIndex = self.state.selectedTab.rawValue
      control.addTarget(self, action: #selector(self.handleSegmentChanged(_:)), for: .valueChanged)
      self.segmentedControl = control
    }

    @objc private func handleSegmentChanged(_ sender: UISegmentedControl) {
      guard let tab = StarterPackScreenUIState.StarterPackTab(rawValue: sender.selectedSegmentIndex) else {
        return
      }
      self.state.selectedTab = tab
      self.reconcileContent()
    }

    private func updateNavigationChrome() {
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func bindObservers() {
      self.stateObserver = UIKitStateObserver(
        observing: self.state,
        tracking: { state in
          _ = (
            state.resolvedURI?.uriString(),
            state.starterPack?.cid,
            state.selectedTab,
            state.isLoading,
            state.errorMessage
          )
        },
        onChange: { [weak self] _ in
          self?.updateNavigationChrome()
          self?.reconcileContent()
        }
      )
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

    func selectTabForTesting(_ index: Int) {
      guard let tab = StarterPackScreenUIState.StarterPackTab(rawValue: index) else { return }
      self.state.selectedTab = tab
      self.reconcileContent()
    }

    func setStarterPackForTesting(_ pack: AppBskyGraphDefs.StarterPackView) {
      self.state.resolvedURI = pack.uri
      self.state.starterPack = pack
      self.updateNavigationChrome()
      self.reconcileContent()
    }
  }
#endif
