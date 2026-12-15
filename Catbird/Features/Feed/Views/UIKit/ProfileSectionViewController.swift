#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - ProfileSectionViewController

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
      self.viewModel =
        profileViewModel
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

      let dependencies = PostListHostDependencies(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment
      )
      if self.profileTab == .likes {
        let controller = PostListCollectionController()
        self.postListController = controller
        PostListScreenHostSupport.mountPostList(
          controller,
          in: self,
          dependencies: dependencies,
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
          dependencies: dependencies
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
        tracking: { viewModel in
          _ = (viewModel.likes.count, viewModel.isLoadingLikes, viewModel.hasMoreLikes, viewModel.profile?.did)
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
              message: LocalizedStringResource(
                "Loading likes…",
                comment: "Loading indicator for profile likes section"
              )
            )
          )
        } else {
          emptyView = AnyView(
            PostListEmptyPlaceholderView(
              systemImage: self.profileTab.systemImage,
              title: LocalizedStringResource("No Likes Yet", comment: "Empty state title for profile likes section"),
              message: self.viewModel.isCurrentUser
                ? LocalizedStringResource(
                  "Posts you like will appear here.",
                  comment: "Empty state description for own profile likes"
                )
                : LocalizedStringResource(
                  "No liked posts to show.",
                  comment: "Empty state description for another user's profile likes"
                )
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
