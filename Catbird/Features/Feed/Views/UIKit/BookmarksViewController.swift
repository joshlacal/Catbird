#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - BookmarksViewController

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
        dependencies: PostListHostDependencies(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ),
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
        tracking: { viewModel in
          _ = (
            viewModel.bookmarks.count,
            viewModel.filteredBookmarks.count,
            viewModel.selectedFilter,
            viewModel.searchText,
            viewModel.isLoading,
            viewModel.isLoadingMore,
            viewModel.hasLoaded,
            viewModel.hasMoreContent,
            viewModel.loadError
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
      let filterHeader: AnyView? =
        self.viewModel.bookmarks.isEmpty
        ? nil
        : AnyView(BookmarksFilterHeaderView(viewModel: self.viewModel))

      self.postListController.apply(
        entries: entries,
        pinnedHeaderView: filterHeader,
        emptyView: entries.isEmpty ? self.makeEmptyStateView() : nil,
        hasMore: self.viewModel.hasMoreContent && !self.viewModel.isFiltering,
        isLoadingMore: self.viewModel.isLoadingMore,
        footerState: self.viewModel.isLoadingMore ? .loading : .hidden
      )
    }

    private func makeEmptyStateView() -> AnyView {
      if self.viewModel.isLoading || !self.viewModel.hasLoaded {
        return AnyView(
          PostListLoadingPlaceholderView(
            message: LocalizedStringResource(
              "Loading bookmarks…",
              comment: "Loading indicator while fetching bookmarks"
            )
          )
        )
      }
      if let error = self.viewModel.loadError {
        return AnyView(
          PostListErrorPlaceholderView(
            title: LocalizedStringResource(
              "Couldn’t Load Bookmarks",
              comment: "Error title when bookmarks fail to load"
            ),
            message: error,
            onRetry: { [weak self] in
              self?.startInitialLoad()
            }
          )
        )
      }
      if self.viewModel.hasNoSearchResults {
        return self.makeNoSearchResultsEmptyView()
      }
      return AnyView(
        PostListEmptyPlaceholderView(
          systemImage: "bookmark",
          title: LocalizedStringResource(
            "No Bookmarks Yet", comment: "Empty state title when user has no saved bookmarks"),
          message: LocalizedStringResource(
            "Posts you bookmark will appear here.", comment: "Empty state description when user has no saved bookmarks")
        )
      )
    }

    private func makeNoSearchResultsEmptyView() -> AnyView {
      AnyView(
        PostListEmptyPlaceholderView(
          systemImage: "magnifyingglass",
          title: LocalizedStringResource(
            "No Matching Bookmarks",
            comment: "Empty state title when bookmark filter/search yields no matches"
          ),
          message: LocalizedStringResource(
            "Try a different search or filter.",
            comment: "Empty state description when bookmark filter/search yields no matches"
          ),
          actionTitle: LocalizedStringResource(
            "Clear Filters",
            comment: "Button clearing active bookmark filters"
          ),
          onAction: { [weak self] in
            self?.viewModel.searchText = ""
            self?.viewModel.selectedFilter = .all
            self?.searchController.searchBar.text = ""
          }
        )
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
#endif
