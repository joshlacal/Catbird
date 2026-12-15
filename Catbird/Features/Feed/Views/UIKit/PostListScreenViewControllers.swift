#if os(iOS)
  import OSLog
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Shared Helpers

  @MainActor
  private enum PostListScreenHostSupport {
    static func mountPostList(
      _ postList: PostListCollectionController,
      in parent: UIViewController & CatbirdShellChildController,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      accessibilityIdentifier: String
    ) {
      postList.appState = appState
      postList.sceneContext = sceneContext
      postList.appStateManager = appStateManager
      postList.shellEnvironment = shellEnvironment
      postList.isScrollsToTop = true

      parent.addChild(postList)
      postList.view.translatesAutoresizingMaskIntoConstraints = false
      parent.view.addSubview(postList.view)
      NSLayoutConstraint.activate([
        postList.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
        postList.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
        postList.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
        postList.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
      ])
      postList.didMove(toParent: parent)
      postList.view.accessibilityIdentifier = accessibilityIdentifier
      parent.setShellContentScrollView(postList.collectionView, for: .all)
    }

    static func mountHostedView(
      _ rootView: AnyView,
      in parent: UIViewController & CatbirdShellChildController,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment
    ) -> CatbirdHostingController<AnyView> {
      let hosting = CatbirdHostingController(
        appState: appState,
        appStateManager: appStateManager,
        sceneContext: sceneContext,
        shellEnvironment: shellEnvironment,
        rootView: rootView
      )
      parent.addChild(hosting)
      hosting.view.translatesAutoresizingMaskIntoConstraints = false
      parent.view.addSubview(hosting.view)
      NSLayoutConstraint.activate([
        hosting.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
        hosting.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
        hosting.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
        hosting.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor),
      ])
      hosting.didMove(toParent: parent)
      return hosting
    }

    static func postRow(
      post: AppBskyFeedDefs.PostView,
      appState: AppState,
      path: Binding<CatbirdNavigationPath>
    ) -> AnyView {
      AnyView(
        PostListPostRowView(post: post, appState: appState, path: path)
      )
    }
  }

  private struct PostListPostRowView: View {
    let post: AppBskyFeedDefs.PostView
    let appState: AppState
    @Binding var path: CatbirdNavigationPath

    var body: some View {
      Button {
        path.append(.destination(.post(post.uri)))
      } label: {
        VStack(spacing: 0) {
          PostView(
            post: post,
            grandparentAuthor: nil,
            isParentPost: false,
            isSelectable: false,
            path: $path,
            appState: appState
          )
          .mainContentFrame()
          .padding(.horizontal, Space.xs)
          .padding(.top, Space.md)

          CatbirdHairline(extent: .fullWidth)
            .platformIgnoresSafeArea(.container, edges: .horizontal)
        }
      }
      .buttonStyle(.plain)
    }
  }

  private struct PostListFeedPostRowView: View {
    let feedPost: AppBskyFeedDefs.FeedViewPost
    let appState: AppState
    @Binding var path: CatbirdNavigationPath

    var body: some View {
      Button {
        path.append(.destination(.post(feedPost.post.uri)))
      } label: {
        VStack(spacing: 0) {
          PostView(
            post: feedPost.post,
            grandparentAuthor: nil,
            isParentPost: false,
            isSelectable: false,
            path: $path,
            appState: appState
          )
          .mainContentFrame()
          .padding(.horizontal, Space.xs)
          .padding(.top, Space.md)

          CatbirdHairline(extent: .fullWidth)
            .platformIgnoresSafeArea(.container, edges: .horizontal)
        }
      }
      .buttonStyle(.plain)
    }
  }

  private struct PostListLoadingPlaceholderView: View {
    let message: LocalizedStringResource
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: Space.md) {
        ProgressView()
          .controlSize(.large)
        Text(message)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity, minHeight: 280)
      .padding(Space.xl)
    }
  }

  private struct PostListErrorPlaceholderView: View {
    let title: LocalizedStringResource
    let message: String
    let onRetry: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      ContentUnavailableView {
        Label {
          Text(title)
        } icon: {
          Image(systemName: "exclamationmark.triangle")
            .foregroundStyle(theme.text(.secondary))
        }
      } description: {
        Text(message)
      } actions: {
        Button {
          onRetry()
        } label: {
          Text("Try Again", comment: "Button retrying a failed post list fetch")
        }
        .buttonStyle(.catbird(.primary, size: .md))
      }
      .frame(maxWidth: .infinity, minHeight: 280)
      .padding(Space.xl)
    }
  }

  private struct PostListEmptyPlaceholderView: View {
    let systemImage: String
    let title: LocalizedStringResource
    let message: LocalizedStringResource
    var actionTitle: LocalizedStringResource?
    var onAction: (@MainActor () -> Void)?
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      ContentUnavailableView {
        Label {
          Text(title)
        } icon: {
          Image(systemName: systemImage)
            .foregroundStyle(theme.text(.secondary))
        }
      } description: {
        Text(message)
      } actions: {
        if let actionTitle, let onAction {
          Button {
            onAction()
          } label: {
            Text(actionTitle)
          }
          .buttonStyle(.catbird(.tonal, size: .md))
        }
      }
      .frame(maxWidth: .infinity, minHeight: 280)
      .padding(Space.xl)
    }
  }

  // MARK: - 1. BookmarksViewController

  @MainActor
  final class BookmarksViewController: UIViewController,
    CatbirdShellChildController,
    UISearchResultsUpdating,
    UISearchBarDelegate
  {
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    let viewModel = BookmarksViewModel()
    let searchController = UISearchController(searchResultsController: nil)

    private var stateObserver: UIKitStateObserver<BookmarksViewModel>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didTearDown = false

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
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
      self.configureSearchController()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.configurePostList()
      self.bindObservers()
      self.syncPostList()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      if !self.viewModel.hasLoaded && !self.viewModel.isLoading {
        self.startInitialLoad()
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = String(
        localized: "Bookmarks",
        comment: "Navigation title for the bookmarks screen"
      )
      navigationItem.largeTitleDisplayMode = .always
      navigationItem.searchController = self.searchController
      navigationItem.hidesSearchBarWhenScrolling = false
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

    private func configureSearchController() {
      self.searchController.obscuresBackgroundDuringPresentation = false
      self.searchController.hidesNavigationBarDuringPresentation = false
      self.searchController.automaticallyShowsCancelButton = true
      self.searchController.searchResultsUpdater = self
      self.searchController.searchBar.delegate = self
      self.searchController.searchBar.placeholder = String(
        localized: "Search bookmarks",
        comment: "Placeholder text in bookmarks search bar"
      )
      self.definesPresentationContext = true
    }

    private func configurePostList() {
      PostListScreenHostSupport.mountPostList(
        self.postListController,
        in: self,
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        accessibilityIdentifier: "bookmarks.postList"
      )
      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.viewModel.refreshBookmarks(appState: self.appState)
      }
      self.postListController.onLoadMore = { [weak self] in
        guard let self else { return }
        await self.viewModel.loadMoreBookmarks(appState: self.appState)
      }
      let appState = self.appState
      let pathBinding = self.pathBinding
      let viewModel = self.viewModel
      self.postListController.rowViewBuilder = { entry in
        guard case .bookmark(let box) = entry else { return AnyView(EmptyView()) }
        return AnyView(
          BookmarkCollectionRowView(
            bookmarkView: box.value,
            appState: appState,
            path: pathBinding,
            onRemove: {
              Task { @MainActor in
                _ = await viewModel.removeBookmark(box.value, appState: appState)
              }
            }
          )
        )
      }
    }

    private func bindObservers() {
      self.stateObserver = UIKitStateObserver(
        observing: self.viewModel,
        tracking: { vm in
          _ = (
            vm.bookmarks.count,
            vm.filteredBookmarks.count,
            vm.selectedFilter,
            vm.searchText,
            vm.isLoading,
            vm.isLoadingMore,
            vm.hasLoaded,
            vm.hasMoreContent,
            vm.loadError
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

    private func startInitialLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.viewModel.loadInitialBookmarks(appState: self.appState)
      }
    }

    private func syncPostList() {
      let entries = self.viewModel.filteredBookmarks.map { PostListEntry.bookmark(EquatableBox($0)) }
      let headerView: AnyView? = self.viewModel.bookmarks.isEmpty
        ? nil
        : AnyView(BookmarksFilterHeaderView(viewModel: self.viewModel))

      let emptyView: AnyView?
      if entries.isEmpty {
        if self.viewModel.isLoading || !self.viewModel.hasLoaded {
          emptyView = AnyView(
            PostListLoadingPlaceholderView(
              message: LocalizedStringResource("Loading bookmarks…", comment: "Loading indicator while fetching bookmarks")
            )
          )
        } else if let error = self.viewModel.loadError {
          emptyView = AnyView(
            PostListErrorPlaceholderView(
              title: LocalizedStringResource("Couldn’t Load Bookmarks", comment: "Error title when bookmarks fail to load"),
              message: error,
              onRetry: { [weak self] in
                self?.startInitialLoad()
              }
            )
          )
        } else if self.viewModel.hasNoSearchResults {
          let clearFilters = { [weak self] in
            self?.viewModel.searchText = ""
            self?.viewModel.selectedFilter = .all
            self?.searchController.searchBar.text = ""
          }
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "magnifyingglass",
              title: LocalizedStringResource("No Matching Bookmarks", comment: "Empty state title when bookmark filter/search yields no matches"),
              message: LocalizedStringResource("Try a different search or filter.", comment: "Empty state description when bookmark filter/search yields no matches"),
              actionTitle: LocalizedStringResource("Clear Filters", comment: "Button clearing active bookmark filters"),
              onAction: clearFilters
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "bookmark",
              title: LocalizedStringResource("No Bookmarks Yet", comment: "Empty state title when user has no saved bookmarks"),
              message: LocalizedStringResource("Posts you bookmark will appear here.", comment: "Empty state description when user has no saved bookmarks")
            )
          )
        }
      } else {
        emptyView = nil
      }

      self.postListController.apply(
        entries: entries,
        headerView: headerView,
        emptyView: emptyView,
        hasMore: self.viewModel.hasMoreContent && !self.viewModel.isFiltering,
        isLoadingMore: self.viewModel.isLoadingMore,
        footerState: self.viewModel.isLoadingMore ? .loading : .hidden
      )
    }

    func updateSearchResults(for searchController: UISearchController) {
      let query = searchController.searchBar.text ?? ""
      if self.viewModel.searchText != query {
        self.viewModel.searchText = query
      }
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
      self.viewModel.searchText = ""
    }
  }

  private struct BookmarksFilterHeaderView: View {
    @Bindable var viewModel: BookmarksViewModel

    var body: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: Space.sm) {
          ForEach(BookmarksFilter.allCases) { filter in
            CatbirdChip(
              title: Text(filter.title),
              systemImage: filter.systemImage,
              isSelected: viewModel.selectedFilter == filter
            ) {
              viewModel.selectedFilter = filter
            }
            .accessibilityIdentifier(filter.accessibilityIdentifier)
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.sm)
      }
    }
  }

  private struct BookmarkCollectionRowView: View {
    let bookmarkView: AppBskyBookmarkDefs.BookmarkView
    let appState: AppState
    @Binding var path: CatbirdNavigationPath
    let onRemove: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: 0) {
        switch bookmarkView.item {
        case .appBskyFeedDefsPostView(let postView):
          Button {
            path.append(.destination(.post(postView.uri)))
          } label: {
            PostView(
              post: postView,
              grandparentAuthor: nil,
              isParentPost: false,
              isSelectable: false,
              path: $path,
              appState: appState
            )
            .mainContentFrame()
            .padding(.horizontal, Space.xs)
            .padding(.top, Space.md)
          }
          .buttonStyle(.plain)
          .contextMenu {
            Button(role: .destructive) {
              onRemove()
            } label: {
              Label(
                String(localized: "Remove Bookmark", comment: "Context menu action removing a post bookmark"),
                systemImage: "bookmark.slash"
              )
            }
          }

        case .appBskyFeedDefsBlockedPost:
          unavailableRow(
            icon: "hand.raised",
            title: String(localized: "Blocked Post", comment: "Placeholder row for a blocked bookmarked post")
          )

        case .appBskyFeedDefsNotFoundPost:
          unavailableRow(
            icon: "trash",
            title: String(localized: "Deleted Post", comment: "Placeholder row for a deleted bookmarked post")
          )

        case .unexpected:
          unavailableRow(
            icon: "questionmark.circle",
            title: String(localized: "Unavailable Post", comment: "Placeholder row for an unknown bookmarked post")
          )
        }

        CatbirdHairline(extent: .fullWidth)
          .platformIgnoresSafeArea(.container, edges: .horizontal)
      }
    }

    @ViewBuilder
    private func unavailableRow(icon: String, title: String) -> some View {
      HStack(spacing: Space.md) {
        Image(systemName: icon)
          .foregroundStyle(theme.text(.secondary))
        Text(title)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
        Spacer()
        Button(role: .destructive) {
          onRemove()
        } label: {
          Text("Remove", comment: "Button removing an unavailable bookmark")
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
    }
  }

  // MARK: - 2. HashtagViewController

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
    private let state = HashtagFeedUIState()
    private static let contentFilterService = ContentFilterService()

    private var stateObserver: UIKitStateObserver<HashtagFeedUIState>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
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
      let filterIcon = self.state.languageFilter == nil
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

    @objc private func openLanguageFilter() {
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
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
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
        tracking: { s in
          _ = (s.posts.count, s.isLoading, s.isLoadingMore, s.hasLoaded, s.hasMore, s.errorMessage, s.sortByRecent, s.languageFilter)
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

    private func reloadPosts(isInitial: Bool) {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.fetchPosts(reset: true, isInitial: isInitial)
      }
    }

    private func fetchPosts(reset: Bool, isInitial: Bool = false) async {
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

    private func fetchMorePosts() async {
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

    private func syncPostList() {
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

      let emptyView: AnyView?
      if entries.isEmpty {
        if self.state.isLoading || !self.state.hasLoaded {
          emptyView = AnyView(
            PostListLoadingPlaceholderView(
              message: LocalizedStringResource("Loading posts…", comment: "Loading indicator for hashtag feed")
            )
          )
        } else if let errorMessage = self.state.errorMessage {
          emptyView = AnyView(
            PostListErrorPlaceholderView(
              title: LocalizedStringResource("Couldn’t Load #\(self.tag)", comment: "Error title for hashtag feed"),
              message: errorMessage,
              onRetry: { [weak self] in self?.reloadPosts(isInitial: false) }
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "number",
              title: LocalizedStringResource("No Posts Found", comment: "Empty state title for hashtag feed"),
              message: LocalizedStringResource("No visible posts matching #\(self.tag) are available.", comment: "Empty state description for hashtag feed")
            )
          )
        }
      } else {
        emptyView = nil
      }

      self.postListController.apply(
        entries: entries,
        headerView: headerView,
        emptyView: emptyView,
        hasMore: self.state.hasMore,
        isLoadingMore: self.state.isLoadingMore,
        footerState: self.state.isLoadingMore ? .loading : .hidden
      )
    }
  }

  private struct HashtagHeaderBarView: View {
    @Binding var sortByRecent: Bool
    let languageFilter: String?
    let onOpenFilter: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(alignment: .leading, spacing: Space.sm) {
        Picker(
          String(localized: "Sort posts", comment: "Segmented control sorting hashtag posts"),
          selection: $sortByRecent
        ) {
          Text("Latest", comment: "Sort option for most recent posts in a hashtag feed").tag(true)
          Text("Top", comment: "Sort option for top posts in a hashtag feed").tag(false)
        }
        .pickerStyle(.segmented)

        if let languageFilter {
          let name = locale.localizedString(forLanguageCode: languageFilter) ?? languageFilter
          CatbirdChip(
            title: Text(String(localized: "Language: \(name)", comment: "Active hashtag language filter chip")),
            systemImage: "line.3.horizontal.decrease",
            isSelected: true
          ) {
            onOpenFilter()
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
  }

  // MARK: - 3. TopicFeedViewController

  @MainActor
  final class TopicFeedViewController: UIViewController, CatbirdShellChildController {
    let topic: String
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    private let topState = TopicTabState(sort: "top")
    private let latestState = TopicTabState(sort: "latest")
    private var activeTabSort: String = "top"

    private var topObserver: UIKitStateObserver<TopicTabState>?
    private var latestObserver: UIKitStateObserver<TopicTabState>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didTearDown = false

    private var activeTabState: TopicTabState {
      self.activeTabSort == "top" ? self.topState : self.latestState
    }

    init(
      topic: String,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.topic = topic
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
      let current = self.activeTabState
      if !current.hasLoadedInitial && !current.isLoading {
        self.startLoad(for: current)
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.topic
      navigationItem.largeTitleDisplayMode = .always
    }

    private func tearDown() {
      guard !self.didTearDown else { return }
      self.didTearDown = true
      self.loadTask?.cancel()
      self.loadTask = nil
      self.topObserver?.stopObserving()
      self.topObserver = nil
      self.latestObserver?.stopObserving()
      self.latestObserver = nil
      self.sceneObserver?.stopObserving()
      self.sceneObserver = nil
      self.postListController.cancelTasks()
    }

    private func configurePostList() {
      PostListScreenHostSupport.mountPostList(
        self.postListController,
        in: self,
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        accessibilityIdentifier: "topic.postList"
      )
      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.activeTabState.refresh(topic: self.topic, appState: self.appState)
      }
      self.postListController.onLoadMore = { [weak self] in
        guard let self else { return }
        await self.activeTabState.loadMore(topic: self.topic, appState: self.appState)
      }
      let appState = self.appState
      let pathBinding = self.pathBinding
      self.postListController.rowViewBuilder = { entry in
        guard case .post(let box) = entry else { return AnyView(EmptyView()) }
        return PostListScreenHostSupport.postRow(post: box.value, appState: appState, path: pathBinding)
      }
    }

    private func bindObservers() {
      let track: (TopicTabState) -> Void = { state in
        _ = (state.posts.count, state.isLoading, state.isLoadingMore, state.hasLoadedInitial, state.cursor, state.errorMessage)
      }
      self.topObserver = UIKitStateObserver(observing: self.topState, tracking: track) { [weak self] _ in
        self?.syncPostList()
      }
      self.latestObserver = UIKitStateObserver(observing: self.latestState, tracking: track) { [weak self] _ in
        self?.syncPostList()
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

    private func startLoad(for tabState: TopicTabState) {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await tabState.loadInitial(topic: self.topic, appState: self.appState)
      }
    }

    private func syncPostList() {
      let current = self.activeTabState
      let entries = current.posts.map { PostListEntry.post(EquatableBox($0)) }
      let headerView = AnyView(
        TopicSortHeaderView(
          selectedSort: Binding(
            get: { [weak self] in self?.activeTabSort ?? "top" },
            set: { [weak self] sort in
              guard let self, self.activeTabSort != sort else { return }
              self.activeTabSort = sort
              self.syncPostList()
              let next = self.activeTabState
              if !next.hasLoadedInitial && !next.isLoading {
                self.startLoad(for: next)
              }
            }
          )
        )
      )

      let emptyView: AnyView?
      if entries.isEmpty {
        if current.isLoading || !current.hasLoadedInitial {
          emptyView = AnyView(
            PostListLoadingPlaceholderView(
              message: LocalizedStringResource("Loading posts…", comment: "Loading indicator for topic feed")
            )
          )
        } else if let errorMessage = current.errorMessage {
          emptyView = AnyView(
            PostListErrorPlaceholderView(
              title: LocalizedStringResource("Couldn’t Load Topic", comment: "Error title for topic feed"),
              message: errorMessage,
              onRetry: { [weak self] in
                guard let self else { return }
                self.startLoad(for: self.activeTabState)
              }
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "sparkles",
              title: LocalizedStringResource("No Posts Found", comment: "Empty state title for topic feed"),
              message: LocalizedStringResource("No posts found for this topic yet.", comment: "Empty state description for topic feed")
            )
          )
        }
      } else {
        emptyView = nil
      }

      self.postListController.apply(
        entries: entries,
        headerView: headerView,
        emptyView: emptyView,
        hasMore: current.cursor != nil,
        isLoadingMore: current.isLoadingMore,
        footerState: current.isLoadingMore ? .loading : .hidden
      )
    }
  }

  private struct TopicSortHeaderView: View {
    @Binding var selectedSort: String

    var body: some View {
      Picker(
        String(localized: "Sort topic", comment: "Segmented control sorting topic feed posts"),
        selection: $selectedSort
      ) {
        Text("Top", comment: "Top posts tab in topic feed").tag("top")
        Text("Latest", comment: "Latest posts tab in topic feed").tag("latest")
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
  }

  // MARK: - 4. QuotesViewController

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
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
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
        tracking: { s in
          _ = (s.quotes.count, s.isLoading, s.isLoadingMore, s.hasLoaded, s.hasMore, s.errorMessage)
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
              message: LocalizedStringResource("Loading quotes…", comment: "Loading indicator while fetching quote posts")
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
              message: LocalizedStringResource("No one has quoted this post yet.", comment: "Empty state description when post has no quotes")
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

  // MARK: - 5. NotificationsActivityListViewController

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
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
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
        tracking: { s in _ = (s.posts.count, s.isLoading, s.hasLoaded, s.errorMessage) },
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
              title: LocalizedStringResource("Couldn’t Load Posts", comment: "Error title when activity posts fail to load"),
              message: errorMessage,
              onRetry: { [weak self] in self?.startLoad() }
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: "bell",
              title: LocalizedStringResource("No Posts Available", comment: "Empty state title for activity posts"),
              message: LocalizedStringResource("These posts are no longer available.", comment: "Empty state description for activity posts")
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

  // MARK: - 6. ProfileSectionViewController

  @MainActor
  final class ProfileSectionViewController: UIViewController, CatbirdShellChildController {
    let profileTab: ProfileTab
    let did: String
    let viewModel: ProfileViewModel
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    private(set) var postListController: PostListCollectionController?
    private var hostedSectionController: CatbirdHostingController<AnyView>?
    private var viewModelObserver: UIKitStateObserver<ProfileViewModel>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var loadTask: Task<Void, Never>?
    private var didAttemptInitialLoad = false
    private var didTearDown = false

    init(
      tab: ProfileTab,
      did: String,
      profileViewModel: ProfileViewModel?,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.profileTab = tab
      self.did = did
      self.viewModel = profileViewModel
        ?? ProfileViewModel(
          client: appState.atProtoClient,
          userDID: did,
          currentUserDID: appState.userDID,
          stateInvalidationBus: appState.stateInvalidationBus
        )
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

      if self.profileTab == .likes {
        let controller = PostListCollectionController()
        self.postListController = controller
        PostListScreenHostSupport.mountPostList(
          controller,
          in: self,
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          accessibilityIdentifier: "profileSection.likes"
        )
        controller.onRefresh = { [weak self] in
          guard let self else { return }
          if self.viewModel.profile == nil {
            await self.viewModel.loadProfile()
          }
          try? await self.viewModel.refreshLikes()
        }
        controller.onLoadMore = { [weak self] in
          guard let self else { return }
          await self.viewModel.loadMoreLikes()
        }
        let appState = self.appState
        let pathBinding = self.pathBinding
        controller.rowViewBuilder = { entry in
          guard case .feedPost(let box) = entry else { return AnyView(EmptyView()) }
          return AnyView(PostListFeedPostRowView(feedPost: box.value, appState: appState, path: pathBinding))
        }
        self.bindLikesObservers()
        self.syncLikesPostList()
      } else {
        let hosted = PostListScreenHostSupport.mountHostedView(
          AnyView(ProfileSectionView(viewModel: self.viewModel, tab: self.profileTab, path: self.pathBinding)),
          in: self,
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        )
        self.hostedSectionController = hosted
        self.bindSceneObserverOnly()
      }
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      if self.profileTab == .likes && !self.didAttemptInitialLoad && self.viewModel.likes.isEmpty {
        self.didAttemptInitialLoad = true
        self.startLikesLoad()
      }
    }

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = self.profileTab.title
      navigationItem.largeTitleDisplayMode = .inline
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
      self.postListController?.cancelTasks()
    }

    private func bindLikesObservers() {
      self.viewModelObserver = UIKitStateObserver(
        observing: self.viewModel,
        tracking: { vm in
          _ = (vm.likes.count, vm.isLoadingLikes, vm.hasMoreLikes, vm.profile?.did)
        },
        onChange: { [weak self] _ in
          self?.syncLikesPostList()
        }
      )
      self.bindSceneObserverOnly()
    }

    private func bindSceneObserverOnly() {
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

    private func startLikesLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if self.viewModel.profile == nil {
          await self.viewModel.loadProfile()
        }
        guard !Task.isCancelled else { return }
        try? await self.viewModel.refreshLikes()
        self.syncLikesPostList()
      }
    }

    private func syncLikesPostList() {
      guard let controller = self.postListController else { return }
      let entries = self.viewModel.likes.map { PostListEntry.feedPost(EquatableBox($0)) }
      let emptyView: AnyView?
      if entries.isEmpty {
        if self.viewModel.isLoadingLikes || !self.didAttemptInitialLoad {
          emptyView = AnyView(
            PostListLoadingPlaceholderView(
              message: LocalizedStringResource("Loading likes…", comment: "Loading indicator for profile likes section")
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: self.profileTab.systemImage,
              title: LocalizedStringResource("No Likes Yet", comment: "Empty state title for profile likes section"),
              message: self.viewModel.isCurrentUser
                ? LocalizedStringResource("Posts you like will appear here.", comment: "Empty state description for own profile likes")
                : LocalizedStringResource("No liked posts to show.", comment: "Empty state description for another user's profile likes")
            )
          )
        }
      } else {
        emptyView = nil
      }

      controller.apply(
        entries: entries,
        emptyView: emptyView,
        hasMore: self.viewModel.hasMoreLikes,
        isLoadingMore: self.viewModel.isLoadingLikes && !entries.isEmpty,
        footerState: (self.viewModel.isLoadingLikes && !entries.isEmpty) ? .loading : .hidden
      )
    }
  }
#endif
