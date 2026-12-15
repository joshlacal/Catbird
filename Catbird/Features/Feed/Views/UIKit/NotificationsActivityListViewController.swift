#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - NotificationsActivityListViewController

  @MainActor
  @Observable
  private final class ActivityPostsUIState {
    var posts: [AppBskyFeedDefs.PostView] = []
    var isLoading = false
    var hasLoaded = false
    var errorMessage: String?
  }

  @MainActor
  final class NotificationsActivityListViewController: UIViewController, CatbirdShellChildController {
    let postURIs: [ATProtocolURI]
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    private let state = ActivityPostsUIState()

    private var stateObserver: UIKitStateObserver<ActivityPostsUIState>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didTearDown = false

    init(
      postURIs: [ATProtocolURI],
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.postURIs = postURIs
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
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.configurePostList()
      self.bindObservers()
      self.syncPostList()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      if !self.state.hasLoaded && !self.state.isLoading {
        self.startLoad()
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = String(
        localized: "Activity",
        comment: "Navigation title for activity subscription posts"
      )
      navigationItem.largeTitleDisplayMode = .inline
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
      self.postListController.cancelTasks()
    }

    private func configurePostList() {
      PostListScreenHostSupport.mountPostList(
        self.postListController,
        in: self,
        dependencies: PostListHostDependencies(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ),
        accessibilityIdentifier: "notificationsActivity.postList"
      )
      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.fetchActivityPosts()
      }
      let appState = self.appState
      let pathBinding = self.pathBinding
      self.postListController.rowViewBuilder = { entry in
        guard case .post(let box) = entry else { return AnyView(EmptyView()) }
        return PostListScreenHostSupport.postRow(post: box.value, appState: appState, path: pathBinding)
      }
    }

    private func bindObservers() {
      self.stateObserver = UIKitStateObserver(
        observing: self.state,
        tracking: { state in _ = (state.posts.count, state.isLoading, state.hasLoaded, state.errorMessage) },
        onChange: { [weak self] _ in
          self?.syncPostList()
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

    private func startLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.fetchActivityPosts()
      }
    }

    private func fetchActivityPosts() async {
      guard !self.postURIs.isEmpty else {
        self.state.posts = []
        self.state.hasLoaded = true
        return
      }
      guard let client = self.appState.atProtoClient else {
        self.state.errorMessage = String(
          localized: "Couldn’t load these posts. Sign in again and try again.",
          comment: "Error message when activity posts cannot load due to missing session"
        )
        self.state.hasLoaded = true
        return
      }
      self.state.isLoading = true
      self.state.errorMessage = nil
      defer { self.state.isLoading = false }

      do {
        let (code, output) = try await client.app.bsky.feed.getPosts(input: .init(uris: self.postURIs))
        guard !Task.isCancelled else { return }
        guard (200...299).contains(code), let fetched = output?.posts else {
          self.state.errorMessage = String(
            localized: "Couldn’t load these posts. Try again.",
            comment: "Error message when activity posts fetch fails"
          )
          self.state.hasLoaded = true
          return
        }
        var postMap: [ATProtocolURI: AppBskyFeedDefs.PostView] = [:]
        for post in fetched {
          postMap[post.uri] = post
        }
        self.state.posts = self.postURIs.compactMap { postMap[$0] }
        self.state.hasLoaded = true
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "load these posts")
        self.state.hasLoaded = true
      }
    }

    private func syncPostList() {
      let entries = self.state.posts.map { PostListEntry.post(EquatableBox($0)) }
      let emptyView: AnyView?
      if entries.isEmpty {
        if self.state.isLoading || !self.state.hasLoaded {
          emptyView = AnyView(
            PostListLoadingPlaceholderView(
              message: LocalizedStringResource("Loading posts…", comment: "Loading indicator for activity posts")
            )
          )
        } else if let errorMessage = self.state.errorMessage {
          emptyView = AnyView(
            PostListErrorPlaceholderView(
              title: LocalizedStringResource(
                "Couldn’t Load Posts",
                comment: "Error title when activity posts fail to load"
              ),
              message: errorMessage,
              onRetry: { [weak self] in self?.startLoad() }
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "bell",
              title: LocalizedStringResource("No Posts Available", comment: "Empty state title for activity posts"),
              message: LocalizedStringResource(
                "These posts are no longer available.",
                comment: "Empty state description for activity posts"
              )
            )
          )
        }
      } else {
        emptyView = nil
      }

      self.postListController.apply(
        entries: entries,
        emptyView: emptyView,
        hasMore: false,
        isLoadingMore: false,
        footerState: .hidden
      )
    }
  }
#endif
