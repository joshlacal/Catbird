#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - HashtagViewController

  @MainActor
  @Observable
  private final class HashtagFeedUIState {
    var posts: [AppBskyFeedDefs.PostView] = []
    var cursor: String?
    var hasMore = true
    var isLoading = false
    var isLoadingMore = false
    var hasLoaded = false
    var errorMessage: String?
    var sortByRecent = true
    var languageFilter: String?
  }

  @MainActor
  final class HashtagViewController: UIViewController, CatbirdShellChildController {
    let tag: String
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    fileprivate let state = HashtagFeedUIState()
    fileprivate static let contentFilterService = ContentFilterService()

    private var stateObserver: UIKitStateObserver<HashtagFeedUIState>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    fileprivate var loadTask: Task<Void, Never>?
    private var didTearDown = false

    init(
      tag: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.tag = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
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
        self.reloadPosts(isInitial: true)
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = "#\(self.tag)"
      navigationItem.largeTitleDisplayMode = .always
      navigationItem.rightBarButtonItems = self.makeToolbarItems()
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

    private func updateToolbarItems() {
      self.shellNavigationItem.rightBarButtonItems = self.makeToolbarItems()
    }

    private func makeToolbarItems() -> [UIBarButtonItem] {
      let filterIcon =
        self.state.languageFilter == nil
        ? "line.3.horizontal.decrease.circle"
        : "line.3.horizontal.decrease.circle.fill"
      let filterButton = UIBarButtonItem(
        image: UIImage(systemName: filterIcon),
        style: .plain,
        target: self,
        action: #selector(self.openLanguageFilter)
      )
      filterButton.accessibilityIdentifier = "hashtag.languageFilter"
      filterButton.accessibilityLabel = String(
        localized: "Filter by language",
        comment: "Accessibility label for hashtag language filter button"
      )

      let openInSearchAction = UIAction(
        title: String(localized: "Open in Search & Filters", comment: "Menu action opening hashtag query in Search"),
        image: UIImage(systemName: "magnifyingglass")
      ) { [weak self] _ in
        guard let self else { return }
        self.sceneContext.pendingSearchRequest = AppState.SearchRequest(
          query: "#\(self.tag)",
          focus: .posts
        )
        if let selectTab = self.sceneContext.navigationManager.tabSelection {
          selectTab(1)
        } else {
          self.sceneContext.navigationManager.updateCurrentTab(1)
        }
      }
      let menuButton = UIBarButtonItem(
        image: UIImage(systemName: "ellipsis.circle"),
        menu: UIMenu(children: [openInSearchAction])
      )
      return [menuButton, filterButton]
    }

    @objc fileprivate func openLanguageFilter() {
      let filterBinding = Binding<String?>(
        get: { [weak self] in self?.state.languageFilter },
        set: { [weak self] newValue in
          self?.state.languageFilter = newValue
          self?.updateToolbarItems()
        }
      )
      let filterView = HashtagFilterView(languageFilter: filterBinding) { [weak self] in
        self?.reloadPosts(isInitial: false)
      }
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: filterView
      )
      hosting.modalPresentationStyle = .pageSheet
      self.present(hosting, animated: true)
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
        accessibilityIdentifier: "hashtag.postList"
      )
      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.fetchPosts(reset: true)
      }
      self.postListController.onLoadMore = { [weak self] in
        guard let self else { return }
        await self.fetchMorePosts()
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
            state.posts.count,
            state.isLoading,
            state.isLoadingMore,
            state.hasLoaded,
            state.hasMore,
            state.errorMessage,
            state.sortByRecent,
            state.languageFilter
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
  }

  extension HashtagViewController {
    fileprivate func reloadPosts(isInitial: Bool) {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.fetchPosts(reset: true, isInitial: isInitial)
      }
    }

    fileprivate func fetchPosts(reset: Bool, isInitial: Bool = false) async {
      guard !self.state.isLoading else { return }
      guard let client = self.appState.atProtoClient else {
        self.state.errorMessage = String(
          localized: "Couldn’t load posts. Sign in again and try again.",
          comment: "Error message when hashtag posts cannot load due to missing session"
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

      let signpost = isInitial ? PerformanceSignposts.beginInterval("HashtagOpen") : nil
      defer {
        if let signpost { PerformanceSignposts.endInterval("HashtagOpen", signpost) }
        self.state.isLoading = false
      }
      await self.performInitialSearchFetch(using: client)
    }

    private func performInitialSearchFetch(using client: ATProtoClient) async {
      do {
        let lang = self.state.languageFilter.map { LanguageCodeContainer(languageCode: $0) }
        let (code, output) = try await client.app.bsky.feed.searchPosts(
          input: .init(
            q: "#\(self.tag)",
            sort: self.state.sortByRecent ? "latest" : "top",
            lang: lang,
            limit: 30
          )
        )
        guard !Task.isCancelled else { return }
        guard (200...299).contains(code), let output else {
          self.state.errorMessage = String(
            localized: "Couldn’t load posts. Pull to try again.",
            comment: "Error message when hashtag search fails"
          )
          self.state.hasLoaded = true
          return
        }
        let settings = await self.appState.buildFilterSettings()
        let visible = await Self.contentFilterService.filterSearchPostViews(output.posts, settings: settings)
        guard !Task.isCancelled else { return }
        self.state.posts = visible
        self.state.cursor = output.cursor
        self.state.hasMore = output.cursor != nil && !output.posts.isEmpty
        self.state.hasLoaded = true
      } catch {
        guard !Task.isCancelled else { return }
        self.state.errorMessage = UserFacingError.message(for: error, action: "load posts")
        self.state.hasLoaded = true
      }
    }

    fileprivate func fetchMorePosts() async {
      guard self.state.hasMore, !self.state.isLoading, !self.state.isLoadingMore, let cursor = self.state.cursor else {
        return
      }
      guard let client = self.appState.atProtoClient else { return }
      self.state.isLoadingMore = true
      defer { self.state.isLoadingMore = false }

      do {
        let lang = self.state.languageFilter.map { LanguageCodeContainer(languageCode: $0) }
        let (code, output) = try await client.app.bsky.feed.searchPosts(
          input: .init(
            q: "#\(self.tag)",
            sort: self.state.sortByRecent ? "latest" : "top",
            lang: lang,
            limit: 30,
            cursor: cursor
          )
        )
        guard !Task.isCancelled, (200...299).contains(code), let output else { return }
        let settings = await self.appState.buildFilterSettings()
        let visible = await Self.contentFilterService.filterSearchPostViews(output.posts, settings: settings)
        let existing = Set(self.state.posts.map { $0.uri.uriString() })
        let appended = visible.filter { !existing.contains($0.uri.uriString()) }
        self.state.posts.append(contentsOf: appended)
        self.state.cursor = output.cursor
        self.state.hasMore = output.cursor != nil && !output.posts.isEmpty
      } catch {
        self.state.hasMore = false
      }
    }

    fileprivate func syncPostList() {
      let entries = self.state.posts.map { PostListEntry.post(EquatableBox($0)) }
      let headerView = AnyView(
        HashtagHeaderBarView(
          sortByRecent: Binding(
            get: { [weak self] in self?.state.sortByRecent ?? true },
            set: { [weak self] value in
              guard let self, self.state.sortByRecent != value else { return }
              self.state.sortByRecent = value
              self.reloadPosts(isInitial: false)
            }
          ),
          languageFilter: self.state.languageFilter,
          onOpenFilter: { [weak self] in self?.openLanguageFilter() }
        )
      )

      self.postListController.apply(
        entries: entries,
        headerView: headerView,
        emptyView: entries.isEmpty ? self.makeEmptyStateView() : nil,
        hasMore: self.state.hasMore,
        isLoadingMore: self.state.isLoadingMore,
        footerState: self.state.isLoadingMore ? .loading : .hidden
      )
    }

    private func makeEmptyStateView() -> AnyView {
      if self.state.isLoading || !self.state.hasLoaded {
        return AnyView(
          PostListLoadingPlaceholderView(
            message: LocalizedStringResource("Loading posts…", comment: "Loading indicator for hashtag feed")
          )
        )
      }
      if let errorMessage = self.state.errorMessage {
        return AnyView(
          PostListErrorPlaceholderView(
            title: LocalizedStringResource("Couldn’t Load #\(self.tag)", comment: "Error title for hashtag feed"),
            message: errorMessage,
            onRetry: { [weak self] in self?.reloadPosts(isInitial: false) }
          )
        )
      }
      return AnyView(
        PostListEmptyPlaceholderView(
          systemImage: "number",
          title: LocalizedStringResource("No Posts Found", comment: "Empty state title for hashtag feed"),
          message: LocalizedStringResource(
            "No visible posts matching #\(self.tag) are available.",
            comment: "Empty state description for hashtag feed"
          )
        )
      )
    }
  }
#endif
