#if os(iOS)
  import OSLog
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  @MainActor
  @Observable
  private final class StarterPackScreenUIState {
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

    private let state = StarterPackScreenUIState()
    private(set) var activeFeedCollectionController: FeedCollectionViewControllerIntegrated?
    private var hostedContentController: CatbirdHostingController<AnyView>?
    private var segmentedControl: UISegmentedControl?

    private var stateObserver: UIKitStateObserver<StarterPackScreenUIState>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didStartInitialLoad = false
    private var didTearDown = false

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

    private func tearDown() {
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
        tracking: { s in
          _ = (s.resolvedURI?.uriString(), s.starterPack?.cid, s.selectedTab, s.isLoading, s.errorMessage)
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

    private func startLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if self.state.resolvedURI == nil, let code = self.shortCode {
          await self.resolveShortCode(code)
        }
        guard !Task.isCancelled, let uri = self.state.resolvedURI else { return }
        await self.loadStarterPack(uri: uri)
      }
    }

    private func resolveShortCode(_ code: String) async {
      self.state.isLoading = true
      self.state.errorMessage = nil

      guard let url = URL(string: "https://go.bsky.app/\(code)") else {
        self.state.errorMessage = String(
          localized: "This starter pack link isn’t valid.",
          comment: "Error message when a short starter pack URL is malformed"
        )
        self.state.isLoading = false
        return
      }
      let notFoundMessage = String(
        localized: "This starter pack couldn’t be found. The link may have expired.",
        comment: "Error message when a short starter pack link cannot be resolved"
      )

      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      request.setValue("application/json", forHTTPHeaderField: "Accept")

      do {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard !Task.isCancelled else { return }
        guard let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) else {
          self.state.errorMessage = notFoundMessage
          self.state.isLoading = false
          return
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let candidate = json["url"] as? String ?? json["uri"] as? String ?? json["redirect"] as? String
        {
          if candidate.starts(with: "at://"), let uri = try? ATProtocolURI(uriString: candidate) {
            self.state.resolvedURI = uri
            return
          }
          if case .starterPack(let uri)? = await self.sceneContext.urlHandler.parseDestination(from: candidate) {
            self.state.resolvedURI = uri
            return
          }
        } else if let location = http.value(forHTTPHeaderField: "Location") {
          if location.starts(with: "at://"), let uri = try? ATProtocolURI(uriString: location) {
            self.state.resolvedURI = uri
            return
          }
          if case .starterPack(let uri)? = await self.sceneContext.urlHandler.parseDestination(from: location) {
            self.state.resolvedURI = uri
            return
          }
        }
        self.state.errorMessage = notFoundMessage
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "open this starter pack")
      }
      self.state.isLoading = false
    }

    private func loadStarterPack(uri: ATProtocolURI) async {
      guard let client = self.appState.atProtoClient else {
        self.state.errorMessage = String(
          localized: "Sign in to view this starter pack.",
          comment: "Error message when unauthenticated viewing starter pack"
        )
        self.state.isLoading = false
        return
      }
      self.state.isLoading = true
      self.state.errorMessage = nil
      defer { self.state.isLoading = false }

      do {
        let (code, output) = try await client.app.bsky.graph.getStarterPack(
          input: .init(starterPack: uri)
        )
        guard !Task.isCancelled else { return }
        guard (200...299).contains(code), let pack = output?.starterPack else {
          self.state.errorMessage = String(
            localized: "Couldn’t load starter pack.",
            comment: "Error message when starter pack request fails"
          )
          return
        }
        self.state.starterPack = pack
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "load starter pack")
      }
    }

    func reconcileContent() {
      if self.state.selectedTab == .posts, let listURI = self.state.starterPack?.list?.uri {
        self.mountDirectFeedIfNeeded(listURI: listURI)
      } else {
        self.mountHostedView()
      }
    }

    private func mountDirectFeedIfNeeded(listURI: ATProtocolURI) {
      self.removeHostedController()
      if self.activeFeedCollectionController == nil {
        let feedType = FetchType.list(listURI)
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
          feedVC.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
        ])
        feedVC.didMove(toParent: self)
        feedVC.view.accessibilityIdentifier = "starterPack.postsFeed"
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

    private func mountHostedView() {
      self.removeDirectFeedController()
      let rootView: AnyView
      if let resolvedURI = self.state.resolvedURI {
        rootView = AnyView(StarterPackView(uri: resolvedURI, path: self.pathBinding))
      } else {
        rootView = AnyView(
          StarterPackShortStatusView(
            isLoading: self.state.isLoading,
            errorMessage: self.state.errorMessage,
            onRetry: { [weak self] in self?.startLoad() }
          )
        )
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
        hosted.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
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

  private struct StarterPackShortStatusView: View {
    let isLoading: Bool
    let errorMessage: String?
    let onRetry: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      if let errorMessage {
        ContentUnavailableView {
          Label {
            Text("Couldn’t Open Starter Pack", comment: "Error title when a short starter pack link cannot be resolved.")
          } icon: {
            Image(systemName: "exclamationmark.triangle")
              .foregroundStyle(theme.text(.secondary))
          }
        } description: {
          Text(errorMessage)
        } actions: {
          Button {
            onRetry()
          } label: {
            Text("Try Again", comment: "Button retrying opening a starter pack link.")
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ProgressView {
          Text("Opening starter pack…", comment: "Progress message while resolving a starter pack link.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
#endif
