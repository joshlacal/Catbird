#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - TopicFeedViewController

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
    private let latestState = TopicTabState(sort: SearchSort.latest.searchPostsV2Value)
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
        dependencies: PostListHostDependencies(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ),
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
        _ = (
          state.posts.count,
          state.isLoading,
          state.isLoadingMore,
          state.hasLoadedInitial,
          state.cursor,
          state.errorMessage
        )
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

      self.postListController.apply(
        entries: entries,
        headerView: headerView,
        emptyView: entries.isEmpty ? self.makeEmptyStateView(for: current) : nil,
        hasMore: current.cursor != nil,
        isLoadingMore: current.isLoadingMore,
        footerState: current.isLoadingMore ? .loading : .hidden
      )
    }

    private func makeEmptyStateView(for current: TopicTabState) -> AnyView {
      if current.isLoading || !current.hasLoadedInitial {
        return AnyView(
          PostListLoadingPlaceholderView(
            message: LocalizedStringResource("Loading posts…", comment: "Loading indicator for topic feed")
          )
        )
      }
      if let errorMessage = current.errorMessage {
        return AnyView(
          PostListErrorPlaceholderView(
            title: LocalizedStringResource("Couldn’t Load Topic", comment: "Error title for topic feed"),
            message: errorMessage,
            onRetry: { [weak self] in
              guard let self else { return }
              self.startLoad(for: self.activeTabState)
            }
          )
        )
      }
      return AnyView(
        PostListEmptyPlaceholderView(
          systemImage: "sparkles",
          title: LocalizedStringResource("No Posts Found", comment: "Empty state title for topic feed"),
          message: LocalizedStringResource(
            "No posts found for this topic yet.",
            comment: "Empty state description for topic feed"
          )
        )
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
#endif
