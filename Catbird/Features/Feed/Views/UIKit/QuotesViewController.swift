#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - QuotesViewController

  @MainActor
  @Observable
  private final class QuotesFeedUIState {
    var quotes: [AppBskyFeedDefs.PostView] = []
    var cursor: String?
    var hasMore = true
    var isLoading = false
    var isLoadingMore = false
    var hasLoaded = false
    var errorMessage: String?
  }

  @MainActor
  final class QuotesViewController: UIViewController, CatbirdShellChildController {
    let postURI: String
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    private let state = QuotesFeedUIState()
    private static let contentFilterService = ContentFilterService()

    private var stateObserver: UIKitStateObserver<QuotesFeedUIState>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didTearDown = false

    init(
      postURI: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.postURI = postURI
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
      navigationItem.title = String(localized: "Quotes", comment: "Navigation title for post quotes screen")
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
        accessibilityIdentifier: "quotes.postList"
      )
      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.loadQuotes(reset: true)
      }
      self.postListController.onLoadMore = { [weak self] in
        guard let self else { return }
        await self.loadMoreQuotes()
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
        tracking: { state in
          _ = (
            state.quotes.count,
            state.isLoading,
            state.isLoadingMore,
            state.hasLoaded,
            state.hasMore,
            state.errorMessage
          )
        },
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
        await self.loadQuotes(reset: true)
      }
    }

    private func loadQuotes(reset: Bool) async {
      guard !self.state.isLoading else { return }
      guard let client = self.appState.atProtoClient else {
        self.state.errorMessage = String(
          localized: "Couldn’t load quotes. Sign in again and try again.",
          comment: "Error message when quotes cannot load due to missing session"
        )
        self.state.hasLoaded = true
        return
      }
      if reset {
        self.state.cursor = nil
        self.state.hasMore = true
      }
      self.state.isLoading = true
      self.state.errorMessage = nil
      defer { self.state.isLoading = false }

      do {
        let uri = try ATProtocolURI(uriString: self.postURI)
        let (code, output) = try await client.app.bsky.feed.getQuotes(
          input: .init(uri: uri, limit: 25, cursor: nil)
        )
        guard !Task.isCancelled else { return }
        guard (200...299).contains(code), let output else {
          self.state.errorMessage = String(
            localized: "Couldn’t load quotes. Try again.",
            comment: "Error message when quotes fetch fails"
          )
          self.state.hasLoaded = true
          return
        }
        let settings = await self.appState.buildFilterSettings()
        let visible = await Self.contentFilterService.filterPostViews(output.posts, settings: settings)
        guard !Task.isCancelled else { return }
        self.state.quotes = visible
        self.state.cursor = output.cursor
        self.state.hasMore = output.cursor != nil && !output.posts.isEmpty
        self.state.hasLoaded = true
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "load quotes")
        self.state.hasLoaded = true
      }
    }

    private func loadMoreQuotes() async {
      guard self.state.hasMore, !self.state.isLoading, !self.state.isLoadingMore, let cursor = self.state.cursor else {
        return
      }
      guard let client = self.appState.atProtoClient else { return }
      self.state.isLoadingMore = true
      defer { self.state.isLoadingMore = false }

      do {
        let uri = try ATProtocolURI(uriString: self.postURI)
        let (code, output) = try await client.app.bsky.feed.getQuotes(
          input: .init(uri: uri, limit: 25, cursor: cursor)
        )
        guard !Task.isCancelled, (200...299).contains(code), let output else { return }
        let settings = await self.appState.buildFilterSettings()
        let visible = await Self.contentFilterService.filterPostViews(output.posts, settings: settings)
        let existing = Set(self.state.quotes.map { $0.uri.uriString() })
        let appended = visible.filter { !existing.contains($0.uri.uriString()) }
        self.state.quotes.append(contentsOf: appended)
        self.state.cursor = output.cursor
        self.state.hasMore = output.cursor != nil && !output.posts.isEmpty
      } catch {
        self.state.hasMore = false
      }
    }

    private func syncPostList() {
      let entries = self.state.quotes.map { PostListEntry.post(EquatableBox($0)) }
      let emptyView: AnyView?
      if entries.isEmpty {
        if self.state.isLoading || !self.state.hasLoaded {
          emptyView = AnyView(
            PostListLoadingPlaceholderView(
              message: LocalizedStringResource(
                "Loading quotes…",
                comment: "Loading indicator while fetching quote posts"
              )
            )
          )
        } else if let errorMessage = self.state.errorMessage {
          emptyView = AnyView(
            PostListErrorPlaceholderView(
              title: LocalizedStringResource("Couldn’t Load Quotes", comment: "Error title when quotes fail to load"),
              message: errorMessage,
              onRetry: { [weak self] in self?.startLoad() }
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "quote.bubble",
              title: LocalizedStringResource("No Quotes Yet", comment: "Empty state title when post has no quotes"),
              message: LocalizedStringResource(
                "No one has quoted this post yet.",
                comment: "Empty state description when post has no quotes"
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
        hasMore: self.state.hasMore,
        isLoadingMore: self.state.isLoadingMore,
        footerState: self.state.isLoadingMore ? .loading : .hidden
      )
    }
  }
#endif
