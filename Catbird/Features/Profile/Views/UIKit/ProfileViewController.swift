#if os(iOS)
  import CatbirdMLSCore
  import Foundation
  import Observation
  import OSLog
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - ProfileUIKitBridgeState

  @MainActor
  @Observable
  final class ProfileUIKitBridgeState {
    var contentMaxWidth: CGFloat = 0
    var hasAttemptedLoadPosts = false
    var hasAttemptedLoadReplies = false
    var hasAttemptedLoadMedia = false
    var inlineSuggestedFollows: [AppBskyActorDefs.ProfileView] = []
    var isEditingProfile = false
  }

  // MARK: - ProfileViewController

  /// Direct UIKit profile screen owning `PostListCollectionController` with zero intermediate
  /// `UIHostingController` / `UIViewControllerRepresentable` scroll bridge.
  @MainActor
  final class ProfileViewController: UIViewController, CatbirdShellChildController {
    private static let bannerHeight: CGFloat = 200
    private static let headerRefreshAge: TimeInterval = 60

    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let isProfileTabRoot: Bool
    private let requestedDID: String?
    private let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    private let viewModelSlot: ProfileViewModelSlot
    private let bridgeState = ProfileUIKitBridgeState()
    private let headerGeometry = FlexibleHeaderGeometry()
    private let signOutPreflight = SignOutPreflightCoordinator()
    private let profileLogger = Logger(subsystem: "blue.catbird", category: "ProfileViewController")

    private var fabHostView: CatbirdFABHostView?
    private var stateOverlayController: CatbirdHostingController<AnyView>?
    private var signOutHostController: CatbirdHostingController<AnyView>?
    private var inlineTitleLabel: UILabel?

    private var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var viewModelObserver: UIKitStateObserver<ProfileViewModel>?
    private var navigationObserver: UIKitStateObserver<AppNavigationManager>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var liveStatusObserver: UIKitStateObserver<LiveStatusManager>?
    private var feedFilterObserver: UIKitStateObserver<FeedFilterSettings>?
    private var traitRegistration: (any UITraitChangeRegistration)?

    private var hasAttemptedLoad = false
    private var lastAppearanceLoad: Date?
    private var isHeaderScrolledPast = false
    private var lastReportedScrolledPast: Bool?
    private var scrollToTopRequestID = 0
    private var isBlocking = false
    private var isMuting = false
    private var isShowingCopilot = false
    private var pendingDedicatedProposal: CopilotProposal?
    private var pendingGermAction: (action: GermProfileAction, revision: UInt64)?
    private var germLaunchAttemptID: UUID?
    private var hasStartedSlotObservers = false
    private var lastObservedProfileTab: ProfileTab?
    private var appearanceTask: Task<Void, Never>?
    private var copilotBridgeTask: Task<Void, Never>?

    private var targetDID: String {
      self.requestedDID ?? self.appState.userDID
    }

    private var viewModel: ProfileViewModel {
      self.viewModelSlot.viewModel
    }

    private var loadedProfile: AppBskyActorDefs.ProfileViewDetailed? {
      self.viewModelSlot.builtViewModel?.profile
    }

    var fabZoomSourceView: UIView? {
      guard self.isProfileTabRoot, let fabHost = self.fabHostView, !fabHost.isHidden else {
        return nil
      }
      return fabHost.zoomSourceView
    }

    init(
      did: String? = nil,
      isProfileTabRoot: Bool = false,
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.requestedDID = did
      self.isProfileTabRoot = isProfileTabRoot
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.pathBinding = pathBinding

      let resolvedDID = did ?? appState.userDID
      let initialTab: ProfileTab? =
        did.map {
          ProfileViewModelSlot.initialTab(
            for: $0,
            subscribedLabelerDIDs: appState.moderationPolicy.prefs.labelers.lazy.map(\.did)
          )
        } ?? nil

      self.viewModelSlot = ProfileViewModelSlot(
        client: appState.atProtoClient,
        userDID: resolvedDID,
        currentUserDID: appState.userDID,
        stateInvalidationBus: appState.stateInvalidationBus,
        initialProfileTab: initialTab
      )

      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.appearanceTask?.cancel()
      self.copilotBridgeTask?.cancel()
      self.stopObservers()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground()
      self.setupPostListController()
      self.setupFABIfNeeded()
      self.setupSignOutPreflightHostIfNeeded()
      self.updateContentMaxWidth()
      self.reconcileOverlayState()
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.startShellObservers()

      self.traitRegistration = self.registerForTraitChanges(
        [
          UITraitHorizontalSizeClass.self,
          UITraitPreferredContentSizeCategory.self,
          UITraitLegibilityWeight.self
        ]
      ) { (controller: Self, _) in
        controller.updateContentMaxWidth()
        controller.updateInlineTitleTypography()
        controller.configureShellNavigationItem(controller.shellNavigationItem)
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      self.updateContentMaxWidth()
      self.updateFABVisibility()
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.setShellContentScrollView(self.postListController.collectionView, for: .all)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      self.startLifecycleLoad()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      self.clearGermAction()
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      self.viewModelSlot.builtViewModel?.abandonOpenSignpost()
    }

    // MARK: - CatbirdShellChildController

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = ""
      navigationItem.largeTitleDisplayMode = .never

      let titleLabel = self.inlineTitleLabel ?? self.makeInlineTitleLabel()
      self.inlineTitleLabel = titleLabel
      navigationItem.titleView = titleLabel
      self.updateInlineTitleView(animated: false)

      var rightItems: [UIBarButtonItem] = []

      if let profile = self.loadedProfile {
        let menu = self.viewModel.isCurrentUser ? self.makeCurrentUserMenu() : self.makeOtherUserMenu(for: profile)
        let moreItem = UIBarButtonItem(
          image: UIImage(systemName: "ellipsis"),
          menu: menu
        )
        moreItem.accessibilityLabel = String(
          localized: "More Options",
          comment: "Accessibility label for profile overflow menu."
        )
        rightItems.append(moreItem)
      }

      #if !targetEnvironment(macCatalyst)
        let isCompact = self.traitCollection.horizontalSizeClass == .compact
        let isOwnProfile = self.targetDID == self.appState.userDID && !self.appState.userDID.isEmpty
        if !self.isProfileTabRoot, isCompact, isOwnProfile, self.appState.ageAccess.allows(.generalContent) {
          let composeItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.pencil"),
            primaryAction: UIAction { [weak self] _ in
              self?.shellEnvironment.composeOverlayActions.compose()
            }
          )
          composeItem.accessibilityLabel = String(
            localized: "New Post",
            comment: "Accessibility label for compact profile compose button."
          )
          rightItems.append(composeItem)
        }
      #endif

      navigationItem.rightBarButtonItems = rightItems
    }

    func scrollToTop() {
      self.scrollToTopRequestID += 1
      self.postListController.scrollToTop(animated: true)
    }

    // MARK: - Setup

    private func setupPostListController() {
      self.postListController.extendingUnderTopBar = true
      self.postListController.refreshingFromHeaderPull = true
      self.postListController.appState = self.appState
      self.postListController.sceneContext = self.sceneContext
      self.postListController.appStateManager = self.appStateManager
      self.postListController.shellEnvironment = self.shellEnvironment
      self.postListController.hostingEnvironment.moderationListFilterExemptDID = self.targetDID
      self.postListController.isScrollsToTop = true

      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.headerGeometry.refresh {
          await self.refreshAllContent()
        }
      }

      self.postListController.onLoadMore = { [weak self] in
        guard let self else { return }
        switch self.viewModel.selectedProfileTab {
        case .posts:
          await self.viewModel.loadMorePosts()
        case .replies:
          await self.viewModel.loadMoreReplies()
        case .media:
          await self.viewModel.loadMoreMediaPosts()
        default:
          break
        }
      }

      self.postListController.onScrollOffsetChanged = { [weak self] normalizedOffset in
        guard let self else { return }
        let clamped = min(normalizedOffset, 0)
        if abs(self.headerGeometry.offset - clamped) > 0.01 {
          self.headerGeometry.offset = clamped
        }
        let scrolledPast = normalizedOffset > Self.bannerHeight
        if self.lastReportedScrolledPast != scrolledPast {
          self.lastReportedScrolledPast = scrolledPast
          if self.isHeaderScrolledPast != scrolledPast {
            self.isHeaderScrolledPast = scrolledPast
            self.updateInlineTitleView(animated: true)
          }
        }
      }

      let resolvedBinding = self.effectiveNavigationBinding()
      let vmSlot = self.viewModelSlot
      let appState = self.appState
      self.postListController.rowViewBuilder = { entry in
        guard case .feedPost(let boxedPost) = entry,
          let vm = vmSlot.builtViewModel
        else {
          return AnyView(EmptyView())
        }
        return AnyView(
          ProfilePostRowHostView(
            boxedPost: boxedPost,
            viewModel: vm,
            appState: appState,
            path: resolvedBinding
          )
        )
      }

      self.addChild(self.postListController)
      self.postListController.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(self.postListController.view)
      NSLayoutConstraint.activate([
        self.postListController.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        self.postListController.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        self.postListController.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        self.postListController.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      self.postListController.didMove(toParent: self)
      self.postListController.view.accessibilityIdentifier = "profile.posts"
      self.setShellContentScrollView(self.postListController.collectionView, for: .all)
    }

    private func setupFABIfNeeded() {
      #if !targetEnvironment(macCatalyst)
        guard self.isProfileTabRoot,
          !self.appState.userDID.isEmpty,
          self.appState.ageAccess.allows(.generalContent)
        else { return }

        let host = CatbirdFABHostView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ) {
          ProfileComposeFABButton(
            appState: self.appState,
            sceneContext: self.sceneContext,
            actions: self.shellEnvironment.composeOverlayActions
          )
        }
        host.install(in: self)
        self.fabHostView = host
        self.updateFABVisibility()
      #endif
    }

    private func setupSignOutPreflightHostIfNeeded() {
      guard self.targetDID == self.appState.userDID, !self.appState.userDID.isEmpty else { return }
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        usesTransparentBackground: true,
        rootView: AnyView(
          Color.clear
            .frame(width: 1, height: 1)
            .signOutPreflight(coordinator: self.signOutPreflight, appState: self.appState)
        )
      )
      host.view.isUserInteractionEnabled = false
      host.view.alpha = 0.001
      host.view.translatesAutoresizingMaskIntoConstraints = false
      self.addChild(host)
      self.view.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.widthAnchor.constraint(equalToConstant: 1),
        host.view.heightAnchor.constraint(equalToConstant: 1),
        host.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        host.view.topAnchor.constraint(equalTo: self.view.topAnchor)
      ])
      host.didMove(toParent: self)
      self.signOutHostController = host
    }

    // MARK: - Observation & Lifecycle

    private func startShellObservers() {
      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { env in
          _ = (env.catbirdTheme, env.fontManager, env.dynamicTypeSize, env.composeOverlayActions)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.applyThemeBackground()
          self.updateContentMaxWidth()
          self.updateInlineTitleTypography()
        }
      )

      if self.isProfileTabRoot {
        self.navigationObserver = UIKitStateObserver(
          observing: self.sceneContext.navigationManager,
          tracking: { manager in
            _ = manager.reselectionCount(for: 3)
            _ = manager.routes(in: 3)
          },
          onChange: { [weak self] _ in
            guard let self else { return }
            self.updateFABVisibility()
          }
        )

        var lastReselection = self.sceneContext.navigationManager.reselectionCount(for: 3)
        self.sceneObserver = UIKitStateObserver(
          observing: self.sceneContext,
          tracking: { ctx in
            _ = ctx.tabTappedAgain
            _ = ctx.navigationManager.reselectionCount(for: 3)
          },
          onChange: { [weak self] ctx in
            guard let self else { return }
            let nextReselection = ctx.navigationManager.reselectionCount(for: 3)
            if nextReselection != lastReselection {
              lastReselection = nextReselection
              self.handleProfileTabReselection()
            } else if ctx.tabTappedAgain == 3 {
              self.scrollToTop()
            }
          }
        )
      }

      self.liveStatusObserver = UIKitStateObserver(
        observing: self.appState.liveStatusManager,
        tracking: { _ = $0.hasActiveLiveStatus },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.feedFilterObserver = UIKitStateObserver(
        observing: self.appState.feedFilterSettings,
        tracking: { [targetDID = self.targetDID] settings in
          _ = settings.isRepostMuted(for: targetDID)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )
    }

    private func startViewModelObserverIfNeeded() {
      guard !self.hasStartedSlotObservers, let vm = self.viewModelSlot.builtViewModel else { return }
      self.hasStartedSlotObservers = true
      self.lastObservedProfileTab = vm.selectedProfileTab

      self.viewModelObserver = UIKitStateObserver(
        observing: vm,
        tracking: { model in
          _ = model.profile?.did
          _ = model.profile?.handle
          _ = model.profile?.displayName
          _ = model.profile?.viewer?.blocking
          _ = model.profile?.viewer?.muted
          _ = model.isLoading
          _ = model.error != nil
          _ = model.selectedProfileTab
          _ = model.displayPosts
          _ = model.boxedReplies
          _ = model.boxedPostsWithMedia
          _ = model.hasMorePosts
          _ = model.hasMoreReplies
          _ = model.hasMoreMedia
          _ = model.isLoadingMore(for: .posts)
          _ = model.isLoadingMore(for: .replies)
          _ = model.isLoadingMore(for: .media)
          _ = model.isSubscribedToLabeler
          _ = model.isLabeler
        },
        onChange: { [weak self] model in
          guard let self else { return }
          if self.lastObservedProfileTab != model.selectedProfileTab {
            self.lastObservedProfileTab = model.selectedProfileTab
            if model.selectedProfileTab != .more {
              self.handleTabChange(model.selectedProfileTab)
            }
          }
          self.syncPostListFromViewModel()
          self.reconcileOverlayState()
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )
    }

    private func stopObservers() {
      self.shellEnvObserver?.stopObserving()
      self.viewModelObserver?.stopObserving()
      self.navigationObserver?.stopObserving()
      self.sceneObserver?.stopObserving()
      self.liveStatusObserver?.stopObserving()
      self.feedFilterObserver?.stopObserving()
      self.shellEnvObserver = nil
      self.viewModelObserver = nil
      self.navigationObserver = nil
      self.sceneObserver = nil
      self.liveStatusObserver = nil
      self.feedFilterObserver = nil
    }

    private func startLifecycleLoad() {
      self.appearanceTask?.cancel()
      self.appearanceTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if self.hasAttemptedLoad, self.loadedProfile != nil {
          if let lastAppearanceLoad = self.lastAppearanceLoad,
            Date().timeIntervalSince(lastAppearanceLoad) > Self.headerRefreshAge
          {
            self.lastAppearanceLoad = Date()
            Task { @MainActor [weak self] in
              await self?.refreshHeaderAfterReturn()
            }
          }
          await self.retryUnloadedContent()
        } else {
          self.lastAppearanceLoad = Date()
          await self.initialLoad()
        }
      }
    }

    private func initialLoad() async {
      self.viewModel.beginOpenSignpost()
      self.startViewModelObserverIfNeeded()
      self.hasAttemptedLoad = true
      self.reconcileOverlayState()

      async let profileTask: Void = self.viewModel.loadProfile()
      async let followersTask: Void = self.loadKnownFollowersIfOtherProfile()
      async let feedTask: Void = self.refreshCurrentTabContent()
      _ = await (profileTask, followersTask, feedTask)

      if let profile = self.viewModel.profile, !self.viewModel.isCurrentUser {
        await self.applyRelationshipState(from: profile)
      }

      self.viewModel.endOpenSignpostIfNothingToShow()
      self.syncPostListFromViewModel()
      self.reconcileOverlayState()
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func refreshAllContent() async {
      self.lastAppearanceLoad = Date()
      switch self.viewModel.selectedProfileTab {
      case .posts: self.bridgeState.hasAttemptedLoadPosts = true
      case .replies: self.bridgeState.hasAttemptedLoadReplies = true
      case .media: self.bridgeState.hasAttemptedLoadMedia = true
      default: break
      }

      async let profileTask: Void = self.viewModel.loadProfile()
      async let followersTask: Void = self.loadKnownFollowersIfOtherProfile(reset: true)
      async let feedTask: Void = self.reloadSelectedTab()
      _ = await (profileTask, followersTask, feedTask)

      if let profile = self.viewModel.profile, !self.viewModel.isCurrentUser {
        await self.applyRelationshipState(from: profile)
      }
      self.syncPostListFromViewModel()
      self.reconcileOverlayState()
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func reloadSelectedTab() async {
      switch self.viewModel.selectedProfileTab {
      case .posts: await self.viewModel.loadPosts()
      case .replies: await self.viewModel.loadReplies()
      case .media: await self.viewModel.loadMediaPosts()
      default: break
      }
    }

    private func handleTabChange(_ tab: ProfileTab) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        switch tab {
        case .labelerInfo:
          if self.viewModel.isLabeler && self.viewModel.labelerDetails == nil {
            await self.viewModel.loadLabelerDetails()
          }
        case .posts:
          self.bridgeState.hasAttemptedLoadPosts = true
          if self.viewModel.boxedPosts.isEmpty { await self.viewModel.loadPosts() }
        case .replies:
          self.bridgeState.hasAttemptedLoadReplies = true
          if self.viewModel.boxedReplies.isEmpty { await self.viewModel.loadReplies() }
        case .media:
          self.bridgeState.hasAttemptedLoadMedia = true
          if self.viewModel.boxedPostsWithMedia.isEmpty { await self.viewModel.loadMediaPosts() }
        default:
          break
        }
        self.syncPostListFromViewModel()
      }
    }

    private func refreshHeaderAfterReturn() async {
      await self.viewModel.loadProfile()
      if let profile = self.viewModel.profile, !self.viewModel.isCurrentUser, profile.viewer != nil {
        await self.applyRelationshipState(from: profile)
      }
      self.syncPostListFromViewModel()
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func retryUnloadedContent() async {
      async let tabTask: Void = self.retryUnloadedTabContent()
      async let followersTask: Void = self.retryKnownFollowersIfCutShort()
      _ = await (tabTask, followersTask)
      self.syncPostListFromViewModel()
    }

    private func retryUnloadedTabContent() async {
      switch self.viewModel.selectedProfileTab {
      case .posts:
        self.bridgeState.hasAttemptedLoadPosts = true
        if self.viewModel.needsFirstPageRetry(for: .posts) {
          await self.viewModel.loadPosts()
        }
      case .replies:
        self.bridgeState.hasAttemptedLoadReplies = true
        if self.viewModel.needsFirstPageRetry(for: .replies) {
          await self.viewModel.loadReplies()
        }
      case .media:
        self.bridgeState.hasAttemptedLoadMedia = true
        if self.viewModel.needsFirstPageRetry(for: .media) {
          await self.viewModel.loadMediaPosts()
        }
      case .labelerInfo:
        if self.viewModel.isLabeler, self.viewModel.labelerDetails == nil {
          await self.viewModel.loadLabelerDetails()
        }
      default:
        break
      }
    }

    private func refreshCurrentTabContent() async {
      switch self.viewModel.selectedProfileTab {
      case .posts:
        self.bridgeState.hasAttemptedLoadPosts = true
        if self.viewModel.boxedPosts.isEmpty { await self.viewModel.loadPosts() }
      case .replies:
        self.bridgeState.hasAttemptedLoadReplies = true
        if self.viewModel.boxedReplies.isEmpty { await self.viewModel.loadReplies() }
      case .media:
        self.bridgeState.hasAttemptedLoadMedia = true
        if self.viewModel.boxedPostsWithMedia.isEmpty { await self.viewModel.loadMediaPosts() }
      case .likes:
        if self.viewModel.likes.isEmpty { try? await self.viewModel.refreshLikes() }
      default:
        break
      }
    }

    private func loadKnownFollowersIfOtherProfile(reset: Bool = false) async {
      guard !self.viewModel.isCurrentUser else { return }
      await self.viewModel.loadKnownFollowers(reset: reset)
    }

    private func retryKnownFollowersIfCutShort() async {
      guard self.viewModel.knownFollowers.isEmpty,
        !self.viewModel.hasLoadedKnownFollowers,
        (self.viewModel.profile?.viewer?.knownFollowers?.count ?? 0) > 0
      else { return }
      await self.loadKnownFollowersIfOtherProfile()
    }

    private func handleProfileTabReselection() {
      guard self.isProfileTabRoot else { return }
      self.scrollToTop()
      self.lastAppearanceLoad = Date()
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.viewModel.loadProfile()
        self.sceneContext.tabTappedAgain = 3
      }
    }

    // MARK: - PostList Synchronization

    private func syncPostListFromViewModel() {
      guard let vm = self.viewModelSlot.builtViewModel, let profile = vm.profile else {
        self.postListController.apply(entries: [], hasMore: false, isLoadingMore: false, footerState: .hidden)
        return
      }

      let scope = "\(self.appState.userDID):\(profile.did.didString())"
      let key = "\(scope):\(vm.selectedProfileTab.rawValue)"
      self.postListController.updateScrollPosition(key: key, scope: scope, requestID: self.scrollToTopRequestID)

      let resolvedBinding = self.effectiveNavigationBinding()
      let header = AnyView(
        ProfileHeaderSlotView(
          profile: profile,
          viewModel: vm,
          appState: self.appState,
          bridgeState: self.bridgeState,
          headerGeometry: self.headerGeometry,
          navigationPath: resolvedBinding,
          onEditProfile: { [weak self] in self?.presentEditProfile() },
          onRequestUnblock: { [weak self] in self?.presentUnblockConfirmation() },
          onShowAllSuggestedFollows: { [weak self] in self?.presentAllSuggestedFollows() }
        )
      )

      let pinned = AnyView(
        ProfileTabPickerSlotView(
          viewModel: vm,
          bridgeState: self.bridgeState,
          navigationPath: resolvedBinding
        )
      )

      let empty = AnyView(
        ProfileEmptySlotView(
          viewModel: vm,
          bridgeState: self.bridgeState,
          navigationPath: resolvedBinding
        )
      )

      let entries: [PostListEntry]
      let hasMore: Bool
      let listIsEmpty: Bool
      switch vm.selectedProfileTab {
      case .posts:
        let shouldShowPosts =
          self.bridgeState.hasAttemptedLoadPosts && !(vm.isLoading && vm.boxedPosts.isEmpty)
        entries = shouldShowPosts ? vm.displayPosts.map { .feedPost($0) } : []
        hasMore = vm.hasMorePosts
        listIsEmpty = vm.boxedPosts.isEmpty && vm.pinnedPost == nil
      case .replies:
        let shouldShowReplies =
          self.bridgeState.hasAttemptedLoadReplies && !(vm.isLoading && vm.boxedReplies.isEmpty)
        entries = shouldShowReplies ? vm.boxedReplies.map { .feedPost($0) } : []
        hasMore = vm.hasMoreReplies
        listIsEmpty = vm.boxedReplies.isEmpty
      case .media:
        let shouldShowMedia =
          self.bridgeState.hasAttemptedLoadMedia && !(vm.isLoading && vm.boxedPostsWithMedia.isEmpty)
        entries = shouldShowMedia ? vm.boxedPostsWithMedia.map { .feedPost($0) } : []
        hasMore = vm.hasMoreMedia
        listIsEmpty = vm.boxedPostsWithMedia.isEmpty
      default:
        entries = []
        hasMore = false
        listIsEmpty = true
      }

      let isLoadingMore = vm.isLoadingMore(for: vm.selectedProfileTab)
      let footerState = ProfilePostsTabLoading.footerState(
        hasMore: hasMore,
        isLoadingMore: isLoadingMore,
        listIsEmpty: listIsEmpty
      )

      self.postListController.apply(
        entries: entries,
        headerView: header,
        pinnedHeaderView: pinned,
        emptyView: empty,
        hasMore: hasMore,
        isLoadingMore: isLoadingMore,
        footerState: footerState
      )
    }

    private func reconcileOverlayState() {
      let vm = self.viewModelSlot.builtViewModel
      if let _ = vm?.profile {
        self.removeStateOverlay()
        return
      }

      let overlayView: AnyView
      if !self.hasAttemptedLoad || (vm?.isLoading == true && vm?.profile == nil) {
        overlayView = AnyView(ProfileLoadingStateView())
      } else {
        let error = vm?.error
        overlayView = AnyView(
          ProfileErrorStateView(error: error) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
              await self.viewModel.loadProfile()
              self.reconcileOverlayState()
            }
          }
        )
      }
      self.installOrUpdateStateOverlay(overlayView)
    }

    private func installOrUpdateStateOverlay(_ rootView: AnyView) {
      if let existing = self.stateOverlayController {
        existing.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: rootView
        )
        return
      }
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      self.addChild(hosting)
      hosting.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(hosting.view)
      NSLayoutConstraint.activate([
        hosting.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        hosting.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        hosting.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        hosting.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      hosting.didMove(toParent: self)
      if let fabHostView = self.fabHostView {
        self.view.bringSubviewToFront(fabHostView)
      }
      self.stateOverlayController = hosting
    }

    private func removeStateOverlay() {
      guard let overlay = self.stateOverlayController else { return }
      overlay.willMove(toParent: nil)
      overlay.view.removeFromSuperview()
      overlay.removeFromParent()
      self.stateOverlayController = nil
    }

    // MARK: - Appearance, Layout & Navigation Binding

    private func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }

    private func updateContentMaxWidth() {
      let availableWidth = max(self.view.bounds.width, 0)
      let fontCategory = CrossPlatformContentSizeCategory(from: self.shellEnvironment.dynamicTypeSize)
      let measureWidth = Measure.width(
        for: .feed,
        fontManager: self.appState.fontManager,
        contentSizeCategory: fontCategory
      )
      let nextWidth =
        self.traitCollection.horizontalSizeClass == .regular
        ? min(availableWidth, measureWidth)
        : availableWidth
      if abs(self.bridgeState.contentMaxWidth - nextWidth) > 0.5 {
        self.bridgeState.contentMaxWidth = nextWidth
      }
    }

    private func updateFABVisibility() {
      guard let fabHost = self.fabHostView else { return }
      let split = self.catbirdAdaptiveSplitController
      let hasCompactPushedItems =
        !(split?.isSplitActive ?? false) && !(split?.currentRoutes.isEmpty ?? true)
      let shouldHide = hasCompactPushedItems || !self.appState.ageAccess.allows(.generalContent)
      if fabHost.isHidden != shouldHide {
        fabHost.isHidden = shouldHide
      }
    }

    private func effectiveNavigationBinding() -> Binding<CatbirdNavigationPath> {
      Binding(
        get: { self.pathBinding.wrappedValue },
        set: { [weak self] newValue in
          guard let self else { return }
          let current = self.pathBinding.wrappedValue
          if let split = self.catbirdAdaptiveSplitController,
            split.isSplitActive,
            split.primaryNavigationController.viewControllers.contains(where: { $0 === self || $0 === self.parent }),
            newValue.routes.count > current.routes.count,
            let pushedRoute = newValue.routes.last
          {
            split.navigateFromPrimary(pushedRoute, animated: true)
            return
          }
          self.pathBinding.wrappedValue = newValue
        }
      )
    }

    private func makeInlineTitleLabel() -> UILabel {
      let label = UILabel()
      label.lineBreakMode = .byTruncatingTail
      label.alpha = 0
      label.isAccessibilityElement = false
      self.updateInlineTitleTypography(on: label)
      return label
    }

    private func updateInlineTitleTypography(on label: UILabel? = nil) {
      guard let target = label ?? self.inlineTitleLabel else { return }
      target.font = AppUIFont.font(
        self.appState.fontManager,
        size: Typography.Size.headline,
        weight: .semibold,
        textStyle: .headline
      )
      target.textColor = UIColor(self.shellEnvironment.catbirdTheme.text(.primary))
    }

    private func updateInlineTitleView(animated: Bool) {
      guard let label = self.inlineTitleLabel else { return }
      if let profile = self.loadedProfile {
        let display = profile.displayName.flatMap {
          $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
        } ?? profile.handle.description
        label.text = display
        label.sizeToFit()
      } else {
        label.text = nil
      }

      let targetAlpha: CGFloat = self.isHeaderScrolledPast && self.loadedProfile != nil ? 1 : 0
      label.isAccessibilityElement = targetAlpha > 0.5
      guard abs(label.alpha - targetAlpha) > 0.01 else { return }
      CatbirdUIMotion.animate(.instant, animated: animated) {
        label.alpha = targetAlpha
      }
    }

    // MARK: - Toolbar Menus

    private func makeCurrentUserMenu() -> UIMenu {
      var sections: [UIMenuElement] = []

      if let shareAction = self.makeShareProfileAction() {
        sections.append(UIMenu(options: .displayInline, children: [shareAction]))
      }

      var accountItems: [UIMenuElement] = []
      if CatbirdFeatures.live {
        let liveTitle =
          self.appState.liveStatusManager.hasActiveLiveStatus
          ? String(localized: "Edit Live", comment: "Profile menu action to edit active live status.")
          : String(localized: "Go Live", comment: "Profile menu action to start live status.")
        accountItems.append(
          UIAction(
            title: liveTitle,
            image: UIImage(systemName: "antenna.radiowaves.left.and.right")
          ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
              await self.appState.liveStatusManager.fetchCurrentStatus()
              self.presentLiveStatusEditor()
            }
          }
        )
      }

      accountItems.append(
        UIAction(
          title: String(localized: "Labels on Your Account", comment: "Profile menu action to view labels."),
          image: UIImage(systemName: "tag")
        ) { [weak self] _ in
          self?.presentLabelsOnMe()
        }
      )

      accountItems.append(
        UIAction(
          title: String(localized: "Switch Account", comment: "Profile menu action to switch accounts."),
          image: UIImage(systemName: "person.crop.circle.badge.plus")
        ) { [weak self] _ in
          self?.sceneContext.presentAccountSwitcher()
        }
      )

      let signOutAction = UIAction(
        title: String(localized: "Sign Out", comment: "Profile menu action to sign out."),
        image: UIImage(systemName: "rectangle.portrait.and.arrow.right"),
        attributes: self.signOutPreflight.isBusy ? [.destructive, .disabled] : [.destructive]
      ) { [weak self] _ in
        guard let self else { return }
        self.signOutPreflight.beginSignOut(using: self.appState)
      }
      accountItems.append(signOutAction)

      sections.append(UIMenu(options: .displayInline, children: accountItems))
      return UIMenu(children: sections)
    }

    private func makeOtherUserMenu(for profile: AppBskyActorDefs.ProfileViewDetailed) -> UIMenu {
      var sections: [UIMenuElement] = []

      var topItems: [UIMenuElement] = []
      if let shareAction = self.makeShareProfileAction() {
        topItems.append(shareAction)
      }
      if let germ = self.germAction(for: profile) {
        let germAction = UIAction(
          title: String(localized: "Germ DM", comment: "Profile menu action to open Germ DM."),
          image: UIImage(named: "GermLogo")
        ) { [weak self] _ in
          self?.presentGermConfirmation(action: germ, handle: profile.handle.description)
        }
        topItems.append(germAction)
      }
      if !topItems.isEmpty {
        sections.append(UIMenu(options: .displayInline, children: topItems))
      }

      if self.viewModel.isLabeler {
        let isSubscribed = self.viewModel.isSubscribedToLabeler
        let labelerAction = UIAction(
          title: isSubscribed
            ? String(localized: "Unsubscribe from Labeler", comment: "Profile menu action to unsubscribe from labeler.")
            : String(localized: "Subscribe to Labeler", comment: "Profile menu action to subscribe to labeler."),
          image: UIImage(systemName: isSubscribed ? "checkmark.circle.fill" : "checkmark.circle")
        ) { [weak self] _ in
          self?.toggleLabelerSubscription(wasSubscribed: isSubscribed)
        }
        sections.append(UIMenu(options: .displayInline, children: [labelerAction]))
      } else {
        if CopilotAvailability.isAvailable {
          let askAction = UIAction(
            title: String(localized: "Ask Catbird", comment: "Profile menu action to open Ask Catbird."),
            image: UIImage(systemName: "sparkles")
          ) { [weak self] _ in
            self?.presentProfileCopilot(for: profile)
          }
          sections.append(UIMenu(options: .displayInline, children: [askAction]))
        }

        let addToListAction = UIAction(
          title: String(localized: "Add to List", comment: "Profile menu action to add account to a list."),
          image: UIImage(systemName: "list.bullet.rectangle")
        ) { [weak self] _ in
          self?.presentAddToList(for: profile)
        }
        sections.append(UIMenu(options: .displayInline, children: [addToListAction]))
      }

      let did = profile.did.didString()
      let handle = profile.handle.description
      let repostsMuted = self.appState.feedFilterSettings.isRepostMuted(for: did)
      var feedItems: [UIMenuElement] = [
        UIAction(
          title: String(localized: "Search This Profile", comment: "Profile menu action to search profile posts."),
          image: UIImage(systemName: "magnifyingglass")
        ) { [weak self] _ in
          self?.searchPostsForProfile(profile)
        },
        UIAction(
          title: repostsMuted
            ? String(localized: "Show Reposts", comment: "Profile menu action to show reposts from user.")
            : String(localized: "Hide Reposts", comment: "Profile menu action to hide reposts from user."),
          image: UIImage(systemName: "arrow.2.squarepath")
        ) { [weak self] _ in
          self?.toggleMutedReposts(for: did, handle: handle, currentlyMuted: repostsMuted)
        }
      ]
      feedItems.append(contentsOf: TimelineAuthorChoices.menuElements(did: did, handle: handle, appState: self.appState))
      sections.append(UIMenu(options: .displayInline, children: feedItems))

      var moderationItems: [UIMenuElement] = [
        UIAction(
          title: self.viewModel.isLabeler
            ? String(localized: "Report Labeler", comment: "Profile menu action to report labeler.")
            : String(localized: "Report User", comment: "Profile menu action to report user."),
          image: UIImage(systemName: "flag")
        ) { [weak self] _ in
          self?.presentReportProfile(profile)
        }
      ]

      if self.isMuting {
        let unmute = UIAction(
          title: String(localized: "Unmute User", comment: "Profile menu action to unmute user."),
          subtitle: self.muteRemainingDescription,
          image: UIImage(systemName: "speaker.wave.2")
        ) { [weak self] _ in
          self?.toggleMute()
        }
        moderationItems.append(unmute)
      } else {
        let muteActions = TimedMuteDuration.allCases.map { duration in
          UIAction(
            title: duration.menuTitle,
            image: UIImage(systemName: duration.systemImage)
          ) { [weak self] _ in
            self?.requestMute(duration)
          }
        }
        let muteMenu = UIMenu(
          title: String(localized: "Mute User", comment: "Profile menu submenu to mute user."),
          image: UIImage(systemName: "speaker.slash"),
          children: muteActions
        )
        moderationItems.append(muteMenu)
      }

      let blockAction = UIAction(
        title: self.isBlocking
          ? String(localized: "Unblock User", comment: "Profile menu action to unblock user.")
          : String(localized: "Block User", comment: "Profile menu action to block user."),
        image: UIImage(
          systemName: self.isBlocking ? "person.crop.circle.badge.checkmark" : "person.crop.circle.badge.xmark"),
        attributes: .destructive
      ) { [weak self] _ in
        guard let self else { return }
        Task { @MainActor in
          await self.prepareBlockConfirmation()
        }
      }
      moderationItems.append(blockAction)

      sections.append(UIMenu(options: .displayInline, children: moderationItems))
      return UIMenu(children: sections)
    }

    private func makeShareProfileAction() -> UIAction? {
      guard let profile = self.loadedProfile,
        let url = URL(string: "https://bsky.app/profile/\(profile.handle.description)")
      else { return nil }
      return UIAction(
        title: String(localized: "Share Profile", comment: "Profile menu action to share profile URL."),
        image: UIImage(systemName: "square.and.arrow.up")
      ) { [weak self] _ in
        guard let self else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = self.shellNavigationItem.rightBarButtonItems?.first
        self.present(activity, animated: !CatbirdUIMotion.isReduceMotionEnabled)
      }
    }

    // MARK: - Actions & Sheets

    private func searchPostsForProfile(_ profile: AppBskyActorDefs.ProfileViewDetailed) {
      let queryHandle = "from:\(profile.handle.description) "
      self.sceneContext.navigationManager.clearPath(for: 1)
      if let selectTab = self.sceneContext.navigationManager.tabSelection {
        selectTab(1)
      } else {
        self.sceneContext.navigationManager.updateCurrentTab(1)
      }
      self.sceneContext.pendingSearchRequest = AppState.SearchRequest(
        query: queryHandle,
        focus: .posts,
        originProfileDID: profile.did.didString()
      )
    }

    private func toggleLabelerSubscription(wasSubscribed: Bool) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          if wasSubscribed {
            try await self.viewModel.unsubscribeFromLabeler()
          } else {
            try await self.viewModel.subscribeToLabeler()
          }
          self.configureShellNavigationItem(self.shellNavigationItem)
        } catch {
          self.profileLogger.error("Error toggling labeler subscription: \(error.localizedDescription)")
          self.appState.toastManager.showError(
            error,
            action: wasSubscribed
              ? String(localized: "unsubscribe", comment: "Action phrase when unsubscribing fails.")
              : String(localized: "subscribe", comment: "Action phrase when subscribing fails.")
          )
        }
      }
    }

    private func toggleMutedReposts(for did: String, handle: String, currentlyMuted: Bool) {
      let nextMuted = !currentlyMuted
      self.appState.feedFilterSettings.setRepostMuted(nextMuted, for: did)
      self.appState.toastManager.show(
        ToastItem(
          message: nextMuted
            ? String(
              localized: "Hiding reposts from @\(handle)",
              comment: "Toast shown when hiding reposts from an account."
            )
            : String(
              localized: "Showing reposts from @\(handle)",
              comment: "Toast shown when showing reposts from an account."
            ),
          icon: "arrow.2.squarepath"
        )
      )
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func presentEditProfile() {
      let isPresented = Binding<Bool>(
        get: { self.bridgeState.isEditingProfile },
        set: { [weak self] newValue in
          self?.bridgeState.isEditingProfile = newValue
          if !newValue, let presented = self?.presentedViewController {
            presented.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled)
          }
        }
      )
      self.bridgeState.isEditingProfile = true
      self.presentHostedSheet(EditProfileView(isPresented: isPresented, viewModel: self.viewModel))
    }

    private func presentReportProfile(_ profile: AppBskyActorDefs.ProfileViewDetailed) {
      guard let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      let reportView = ReportProfileView(
        profile: profile,
        reportingService: reportingService,
        onComplete: { [weak self] _ in
          self?.presentedViewController?.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled)
        }
      )
      self.presentHostedSheet(reportView)
    }

    private func presentAddToList(for profile: AppBskyActorDefs.ProfileViewDetailed) {
      self.presentHostedSheet(
        AddToListSheet(
          userDID: profile.did.didString(),
          userHandle: profile.handle.description,
          userDisplayName: profile.displayName
        )
      )
    }

    private func presentLiveStatusEditor() {
      self.presentHostedSheet(LiveStatusEditorSheet()) { [weak self] in
        guard let self else { return }
        Task { @MainActor in
          await self.viewModel.loadProfile()
        }
      }
    }

    private func presentLabelsOnMe() {
      guard let profile = self.loadedProfile, let client = self.appState.atProtoClient else { return }
      let reportingService = ReportingService(client: client)
      let subscribed =
        Set((try? self.appState.preferencesManager.getLocalPreferences())?.labelers.map { $0.did.didString() } ?? [])
        .union([ReportingService.officialBlueskyDID])
      let labels = AccountLabelPresentation.accountLabels(
        profile.labels ?? [],
        subjectDID: profile.did.didString(),
        subscribedIssuers: subscribed
      )
      self.presentHostedSheet(
        LabelsOnMeView(
          labels: labels,
          targetDescription: String(
            localized: "Account @\(profile.handle.description)",
            comment: "Target description in account moderation labels sheet."
          ),
          viewerDID: self.appState.userDID,
          reportingService: reportingService
        )
      )
    }

    private func presentAllSuggestedFollows() {
      guard let profile = self.loadedProfile else { return }
      self.presentHostedSheet(
        ContextualSuggestedFollowsSheet(
          actorDID: profile.did.didString(),
          actorHandle: profile.handle.description,
          path: self.effectiveNavigationBinding(),
          initialSuggestions: self.bridgeState.inlineSuggestedFollows
        )
      )
    }

    private func presentProfileCopilot(for profile: AppBskyActorDefs.ProfileViewDetailed) {
      let context = CopilotContext.profile(
        did: profile.did.didString(),
        handle: profile.handle.description,
        displayName: profile.displayName
      )
      self.sceneContext.presentCopilot(
        context: context,
        onDedicatedAction: { [weak self] proposal in
          self?.handleDedicatedProposal(proposal)
        }
      )
    }

    private func handleDedicatedProposal(_ proposal: CopilotProposal) {
      guard let profile = self.loadedProfile else { return }
      let targetDID = profile.did.didString()
      switch proposal {
      case .reportActor(let did):
        guard did == targetDID else { return }
        self.presentReportProfile(profile)
      case .addActorToList(let did):
        guard did == targetDID else { return }
        self.presentAddToList(for: profile)
      case .blockActor(let did):
        guard did == targetDID else { return }
        self.confirmBlockAction(did: did, confirmWhenBlocking: false)
      case .unblockActor(let did):
        guard did == targetDID else { return }
        self.confirmBlockAction(did: did, confirmWhenBlocking: true)
      case .preparePostDraft(let text):
        self.sceneContext.presentPostComposer(initialText: text)
      default:
        break
      }
    }

    private func presentHostedSheet<Content: View>(
      _ rootView: Content,
      onDismiss: (@MainActor () -> Void)? = nil
    ) {
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      if let sheet = hosting.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      if let onDismiss {
        let delegateProxy = SheetDismissObserver(onDismiss: onDismiss)
        hosting.presentationController?.delegate = delegateProxy
        objc_setAssociatedObject(
          hosting,
          &SheetDismissObserver.associatedKey,
          delegateProxy,
          .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
      }
      self.present(hosting, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    // MARK: - Block / Mute / Germ Helpers

    private var muteRemainingDescription: String? {
      guard let did = self.loadedProfile?.did.didString() else { return nil }
      return self.appState.timedMuteManager.remainingDescription(for: .account, subject: did)
    }

    private func applyRelationshipState(from profile: AppBskyActorDefs.ProfileViewDetailed) async {
      let did = profile.did.didString()
      if let viewer = profile.viewer {
        self.isBlocking = viewer.blocking != nil
        self.isMuting = await UnifiedProfileView.directMuteState(
          muted: viewer.muted,
          isListMuted: viewer.mutedByList != nil
        ) {
          await self.appState.isMuting(did: did)
        }
      } else {
        self.isBlocking = await self.appState.isBlocking(did: did)
        self.isMuting = await self.appState.isMuting(did: did)
      }
    }

    private func requestMute(_ duration: TimedMuteDuration) {
      if DestructiveActionConfirmation.shouldConfirm(isEnabled: self.appState.appSettings.confirmBeforeActions) {
        let handle = self.loadedProfile?.handle.description ?? ""
        let alert = UIAlertController(
          title: String(localized: "Mute User", comment: "Alert title confirming account mute."),
          message: duration.accountMuteConfirmation(handle: handle),
          preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(
          UIAlertAction(
            title: String(localized: "Mute", comment: "Destructive confirmation button verb to mute a user."),
            style: .destructive
          ) { [weak self] _ in
            self?.toggleMute(duration: duration)
          }
        )
        self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
      } else {
        self.toggleMute(duration: duration)
      }
    }

    private func toggleMute(duration: TimedMuteDuration = .indefinite) {
      guard let profile = self.loadedProfile, !self.viewModel.isCurrentUser else { return }
      let did = profile.did.didString()
      Task { @MainActor [weak self] in
        guard let self else { return }
        let previous = self.isMuting
        self.isMuting.toggle()
        do {
          let success =
            previous
            ? try await self.appState.unmute(did: did)
            : try await self.appState.mute(did: did, for: duration)
          if success {
            await self.reloadRelationshipState()
          } else {
            self.isMuting = previous
          }
        } catch {
          self.isMuting = previous
          self.profileLogger.error("Failed to toggle mute: \(error.localizedDescription)")
          self.appState.toastManager.show(
            ToastItem(
              message: String(
                localized: "Couldn’t update mute settings. Try again.",
                comment: "Toast shown when muting or unmuting an account fails."
              ),
              icon: "exclamationmark.triangle.fill"
            )
          )
        }
      }
    }

    private func prepareBlockConfirmation() async {
      if self.isBlocking {
        self.presentUnblockConfirmation()
      } else if let profile = self.loadedProfile {
        let affectedCount: Int
        if let coord = self.appState.mlsBlockCoordinator {
          affectedCount = await coord.affectedConversations(for: profile.did.didString()).count
        } else {
          affectedCount = 0
        }
        let basic = AppBskyActorDefs.ProfileViewBasic(
          did: profile.did,
          handle: profile.handle,
          displayName: profile.displayName,
          pronouns: profile.pronouns,
          avatar: profile.avatar,
          associated: profile.associated,
          viewer: profile.viewer,
          labels: profile.labels,
          createdAt: profile.createdAt,
          verification: profile.verification,
          status: profile.status,
          debug: nil
        )
        self.presentHostedSheet(
          BlockAccountView(
            profile: basic,
            mlsAffectedConvoCount: affectedCount,
            onConfirmBlock: { [weak self] in
              guard let self else { return false }
              return await self.performBlockMutation(blocking: true)
            }
          )
        )
      }
    }

    private func presentUnblockConfirmation() {
      guard let profile = self.loadedProfile else { return }
      let alert = UIAlertController(
        title: String(localized: "Unblock User", comment: "Alert title confirming unblock."),
        message: BlockConfirmation.unblockMessage(handle: profile.handle.description),
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: String(localized: "Unblock"), style: .destructive) { [weak self] _ in
          guard let self else { return }
          Task { @MainActor in
            await self.performUnblock()
          }
        }
      )
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func confirmBlockAction(did: String, confirmWhenBlocking: Bool) {
      Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          let state = try await self.appState.graphManager.freshRelationshipState(did: did)
          self.isBlocking = state.blocking
          if state.blocking == confirmWhenBlocking {
            await self.prepareBlockConfirmation()
          }
        } catch {
          self.appState.toastManager.show(
            ToastItem(
              message: String(
                localized: "Couldn’t check whether this account is blocked. Try again.",
                comment: "Toast shown when checking an account's block state fails."
              ),
              icon: "exclamationmark.triangle.fill"
            )
          )
        }
      }
    }

    private func performUnblock() async {
      guard await self.performBlockMutation(blocking: false) else {
        self.appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Couldn’t unblock this account. Try again.",
              comment: "Toast shown when unblocking an account fails."
            ),
            icon: "exclamationmark.triangle.fill"
          )
        )
        return
      }
    }

    private func performBlockMutation(blocking: Bool) async -> Bool {
      guard let profile = self.loadedProfile, !self.viewModel.isCurrentUser else { return false }
      let did = profile.did.didString()
      let previous = self.isBlocking
      self.isBlocking = blocking
      do {
        let success: Bool
        if let coord = self.appState.mlsBlockCoordinator {
          if blocking {
            try await coord.block(did: did)
          } else {
            try await coord.unblock(did: did)
          }
          success = true
        } else {
          success = blocking ? try await self.appState.block(did: did) : try await self.appState.unblock(did: did)
        }
        if success {
          await self.reloadRelationshipState()
        } else {
          self.isBlocking = previous
        }
        return success
      } catch {
        self.isBlocking = previous
        self.profileLogger.error("Failed to \(blocking ? "block" : "unblock") user: \(error.localizedDescription)")
        return false
      }
    }

    private func reloadRelationshipState() async {
      await self.viewModel.loadProfile()
      if let profile = self.loadedProfile, profile.viewer != nil {
        await self.applyRelationshipState(from: profile)
      }
      switch self.viewModel.selectedProfileTab {
      case .replies:
        async let postsLoad: Void = self.viewModel.loadPosts()
        async let repliesLoad: Void = self.viewModel.loadReplies()
        _ = await (postsLoad, repliesLoad)
      case .media:
        async let postsLoad: Void = self.viewModel.loadPosts()
        async let mediaLoad: Void = self.viewModel.loadMediaPosts()
        _ = await (postsLoad, mediaLoad)
      default:
        await self.viewModel.loadPosts()
      }
      self.syncPostListFromViewModel()
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func germAction(for profile: AppBskyActorDefs.ProfileViewDetailed) -> GermProfileAction? {
      guard !self.sceneContext.isInvalidated,
        self.sceneContext.accountDID == self.appState.userDID,
        AppStateManager.shared.lifecycle.appState === self.appState,
        !AppStateManager.shared.authentication.isSwitchingAccount,
        self.viewModel.currentUserDID == self.appState.userDID
      else { return nil }
      return GermProfileAction.make(
        metadata: profile.associated?.germ,
        profileDID: profile.did.didString(),
        viewerDID: self.appState.userDID,
        loadedForViewerDID: self.viewModel.currentUserDID,
        profileFollowsViewer: profile.viewer?.followedBy != nil,
        isBlocked: profile.viewer?.blocking != nil
          || profile.viewer?.blockedBy == true
          || profile.viewer?.blockingByList != nil,
        platform: "iOS"
      )
    }

    private func clearGermAction() {
      self.pendingGermAction = nil
      self.germLaunchAttemptID = nil
    }

    private func presentGermConfirmation(action: GermProfileAction, handle: String) {
      let revision = AppStateManager.shared.settingsAccountContextRevision
      self.pendingGermAction = (action, revision)
      let destination = action.url.host() ?? "Germ"
      let message: String
      if !handle.isEmpty {
        message = String(
          localized: "Continue to \(destination) to message @\(handle). No message is sent by Catbird.",
          comment: "Alert message confirming external Germ DM handoff."
        )
      } else {
        message = String(
          localized: "Continue to \(destination) to compose a message. No message is sent by Catbird.",
          comment: "Alert message confirming external Germ DM handoff when handle is unavailable."
        )
      }
      let alert = UIAlertController(
        title: String(localized: "Open Germ DM?", comment: "Alert title confirming external Germ DM handoff."),
        message: message,
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { [weak self] _ in
        self?.clearGermAction()
      })
      alert.addAction(UIAlertAction(title: String(localized: "Open Germ DM"), style: .default) { [weak self] _ in
        self?.openGerm(action: action, revision: revision)
      })
      self.present(alert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func openGerm(action: GermProfileAction, revision: UInt64) {
      self.clearGermAction()
      guard let profile = self.loadedProfile,
        SettingsAccountBoundary.isCurrent(action.viewerDID, revision: revision),
        action == self.germAction(for: profile),
        self.appState.userDID == action.viewerDID
      else { return }

      let attemptID = UUID()
      self.germLaunchAttemptID = attemptID
      UIApplication.shared.open(action.url, options: [:]) { [weak self] success in
        Task { @MainActor [weak self] in
          guard let self,
            self.germLaunchAttemptID == attemptID,
            let currentProfile = self.loadedProfile,
            SettingsAccountBoundary.isCurrent(action.viewerDID, revision: revision),
            action == self.germAction(for: currentProfile)
          else { return }
          self.germLaunchAttemptID = nil
          if !success {
            let errAlert = UIAlertController(
              title: String(localized: "Could Not Open Germ"),
              message: String(
                localized:
                  "Please try again. The Germ link opens the app when installed, or its website otherwise."
              ),
              preferredStyle: .alert
            )
            errAlert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
            self.present(errAlert, animated: !CatbirdUIMotion.isReduceMotionEnabled)
          }
        }
      }
    }
  }

  // MARK: - SheetDismissObserver

  private final class SheetDismissObserver: NSObject, UIAdaptivePresentationControllerDelegate {
    static var associatedKey: UInt8 = 0
    private let onDismiss: @MainActor () -> Void

    init(onDismiss: @escaping @MainActor () -> Void) {
      self.onDismiss = onDismiss
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      Task { @MainActor in
        self.onDismiss()
      }
    }
  }

  // MARK: - SwiftUI Slot Views

  private struct ProfileHeaderSlotView: View {
    let profile: AppBskyActorDefs.ProfileViewDetailed
    let viewModel: ProfileViewModel
    let appState: AppState
    let bridgeState: ProfileUIKitBridgeState
    let headerGeometry: FlexibleHeaderGeometry
    @Binding var navigationPath: CatbirdNavigationPath
    let onEditProfile: @MainActor () -> Void
    let onRequestUnblock: @MainActor () -> Void
    let onShowAllSuggestedFollows: @MainActor () -> Void

    var body: some View {
      let maxWidth = bridgeState.contentMaxWidth > 0 ? bridgeState.contentMaxWidth : .infinity
      let isEditingBinding = Binding<Bool>(
        get: { bridgeState.isEditingProfile },
        set: { newValue in
          if newValue { onEditProfile() }
        }
      )

      VStack(spacing: 0) {
        ProfileBannerHeader(
          bannerURL: profile.banner.flatMap { URL(string: $0.uriString()) },
          did: profile.did.didString(),
          labels: profile.labels
        )
        .frame(maxWidth: maxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)

        ProfileHeader(
          profile: profile,
          viewModel: viewModel,
          appState: appState,
          isEditingProfile: isEditingBinding,
          path: $navigationPath,
          screenWidth: bridgeState.contentMaxWidth,
          hideAvatar: false,
          requestUnblock: onRequestUnblock,
          onSuggestedFollowsLoaded: { loaded in
            bridgeState.inlineSuggestedFollows = loaded
          }
        )
        .padding(.horizontal, Space.screenMargin)
        .frame(maxWidth: maxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)

        ProfileBlockRelationshipView(
          viewer: profile.viewer,
          navigationPath: $navigationPath,
          requestUnblock: onRequestUnblock
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .frame(maxWidth: maxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)

        if !viewModel.isCurrentUser && !viewModel.knownFollowers.isEmpty {
          FollowedByView(
            knownFollowers: viewModel.knownFollowers,
            knownFollowersTotal: max(profile.viewer?.knownFollowers?.count ?? 0, viewModel.knownFollowers.count),
            totalFollowersCount: profile.followersCount ?? 0,
            profileDID: profile.did.didString(),
            path: $navigationPath
          )
          .padding(.horizontal, Space.screenMargin)
          .frame(maxWidth: maxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
        }

        if !viewModel.isCurrentUser && !bridgeState.inlineSuggestedFollows.isEmpty {
          InlineSuggestedFollowsCard(
            actorHandle: profile.handle.description,
            suggestions: bridgeState.inlineSuggestedFollows,
            path: $navigationPath,
            onSeeAll: onShowAllSuggestedFollows,
            onDismiss: { bridgeState.inlineSuggestedFollows = [] }
          )
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.sm)
          .frame(maxWidth: maxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
        }
      }
      .padding(.bottom, Space.xs)
      .frame(maxWidth: .infinity, alignment: .center)
      .environment(headerGeometry)
    }
  }

  private struct ProfileTabPickerSlotView: View {
    @Bindable var viewModel: ProfileViewModel
    let bridgeState: ProfileUIKitBridgeState
    @Binding var navigationPath: CatbirdNavigationPath

    var body: some View {
      let maxWidth = bridgeState.contentMaxWidth > 0 ? bridgeState.contentMaxWidth : .infinity
      ProfileTabSelector(
        path: $navigationPath,
        selectedTab: $viewModel.selectedProfileTab,
        isLabeler: viewModel.isLabeler
      )
      .padding(.top, Space.sm)
      .padding(.bottom, Space.sm)
      .padding(.horizontal, Space.screenMargin)
      .frame(maxWidth: maxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)
    }
  }

  private struct ProfileEmptySlotView: View {
    let viewModel: ProfileViewModel
    let bridgeState: ProfileUIKitBridgeState
    @Binding var navigationPath: CatbirdNavigationPath

    var body: some View {
      let maxWidth = bridgeState.contentMaxWidth > 0 ? bridgeState.contentMaxWidth : .infinity
      Group {
        switch viewModel.selectedProfileTab {
        case .labelerInfo:
          if let labelerDetails = viewModel.labelerDetails {
            LabelerInfoTab(labelerDetails: labelerDetails)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          } else {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
          }
        case .more:
          MoreView(viewModel: viewModel, path: $navigationPath)
            .frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
        case .posts:
          if ProfilePostsTabLoading.showsSpinner(
            hasAttempted: bridgeState.hasAttemptedLoadPosts,
            isLoading: viewModel.isLoading,
            isLoadingMore: viewModel.isLoadingMore(for: .posts),
            postsEmpty: viewModel.boxedPosts.isEmpty,
            hasPinned: viewModel.pinnedPost != nil
          ) {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedPosts.isEmpty && viewModel.pinnedPost == nil {
            ProfileEmptyStateView(kind: .posts, isCurrentUser: viewModel.isCurrentUser)
              .padding(.top, Space.x4l)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          }
        case .replies:
          if !bridgeState.hasAttemptedLoadReplies || (viewModel.isLoading && viewModel.boxedReplies.isEmpty) {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedReplies.isEmpty && viewModel.hasMoreReplies {
            VStack(spacing: Space.md) {
              if viewModel.isLoadingMore(for: .replies) {
                ProgressView()
              } else {
                Text("No recent posts here yet.")
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(.secondary)
                Button("Load More") {
                  Task { await viewModel.loadMoreReplies() }
                }
                .buttonStyle(.catbird(.tonal, size: .sm))
              }
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .padding(.top, Space.xxl)
            .frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedReplies.isEmpty {
            ProfileEmptyStateView(kind: .replies, isCurrentUser: viewModel.isCurrentUser)
              .padding(.top, Space.x4l)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          }
        case .media:
          if !bridgeState.hasAttemptedLoadMedia || (viewModel.isLoading && viewModel.boxedPostsWithMedia.isEmpty) {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedPostsWithMedia.isEmpty && viewModel.hasMoreMedia {
            VStack(spacing: Space.md) {
              if viewModel.isLoadingMore(for: .media) {
                ProgressView()
              } else {
                Text("No recent posts here yet.")
                  .appFont(AppTextRole.subheadline)
                  .foregroundStyle(.secondary)
                Button("Load More") {
                  Task { await viewModel.loadMoreMediaPosts() }
                }
                .buttonStyle(.catbird(.tonal, size: .sm))
              }
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .padding(.top, Space.xxl)
            .frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedPostsWithMedia.isEmpty {
            ProfileEmptyStateView(kind: .media, isCurrentUser: viewModel.isCurrentUser)
              .padding(.top, Space.x4l)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          }
        default:
          EmptyView()
        }
      }
    }
  }

  private struct ProfilePostRowHostView: View {
    let boxedPost: EquatableBox<AppBskyFeedDefs.FeedViewPost>
    let viewModel: ProfileViewModel
    let appState: AppState
    @Binding var path: CatbirdNavigationPath
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: 0) {
        EnhancedFeedPost(
          boxedPost: boxedPost,
          id: boxedPost.value.id,
          path: $path
        )
        .catbirdMeasure(.feed)

        CatbirdHairline(extent: .fullWidth)
          .padding(.top, Space.sm)
      }
      .onAppear {
        viewModel.markFirstPostVisible()
      }
    }
  }

  private struct ProfileLoadingStateView: View {
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: Space.md) {
        ProgressView()
        Text("Loading profile…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.surface(.canvas))
    }
  }

  private struct ProfileErrorStateView: View {
    let error: Error?
    let onRetry: @MainActor () -> Void
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      Group {
        if case ProfileError.unavailable? = error as? ProfileError {
          ContentUnavailableView(
            "Account Unavailable",
            systemImage: "person.crop.circle.badge.exclamationmark",
            description: Text("This account may have been deactivated, suspended or deleted.")
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.canvas))
        } else if let error {
          ErrorStateView(
            error: error,
            context: String(
              localized: "Failed to load profile",
              comment: "Error context shown when loading a user profile fails."
            ),
            retryAction: onRetry
          )
        } else {
          VStack(spacing: Space.lg) {
            Image(systemName: "exclamationmark.triangle")
              .appFont(size: AvatarSize.lg)
              .foregroundStyle(theme.text(.primary))

            Text("Profile Not Found")
              .appFont(AppTextRole.title2.weight(.semibold))
              .foregroundStyle(theme.text(.primary))

            Text("This profile may not exist, or you may not be able to view it.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .multilineTextAlignment(.center)
              .padding(.horizontal, Space.lg)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.surface(.canvas))
        }
      }
    }
  }

  /// Compact 62×62 FAB button hosted inside `CatbirdFABHostView` on the iPad Profile tab root.
  private struct ProfileComposeFABButton: View {
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let actions: MainComposeOverlayActions

    @Environment(\.catbirdTheme) private var theme
    @State private var showingClearDraftConfirmation = false

    private var session: SceneComposerEditingSession {
      sceneContext.composerEditingSession
    }

    private var canShowAskCatbird: Bool {
      FAB.allowsAskCatbird(
        isAvailable: CopilotAvailability.isAvailable,
        userDID: appState.userDID,
        allowsGeneralContent: appState.ageAccess.allows(.generalContent)
      )
    }

    var body: some View {
      Menu {
        ForEach(FAB.quickActions(hasCamera: false, availableCameraMediaTypes: [])) { action in
          Button {
            switch action {
            case .newPost: actions.newPost()
            case .browseDrafts: actions.showDrafts()
            case .takePhoto: actions.takePhoto()
            case .recordVideo: actions.recordVideo()
            }
          } label: {
            Label(action.localizedTitle, systemImage: action.systemImage)
          }
        }

        if canShowAskCatbird {
          Divider()
          Button {
            sceneContext.presentCopilot(context: .general)
          } label: {
            Label("Ask Catbird", systemImage: "sparkles")
          }
        }

        if session.hasMinimizedDraft {
          Divider()
          Button(role: .destructive) {
            showingClearDraftConfirmation = true
          } label: {
            Label("Clear Draft", systemImage: "trash")
          }
        }
      } label: {
        ZStack {
          Image(systemName: session.hasMinimizedDraft ? "doc.text" : "pencil")
            .appFont(AppTextRole.title2.weight(.medium))
            .foregroundStyle(theme.onAccent)
        }
        .frame(width: FAB.circleSize, height: FAB.circleSize)
        .contentShape(Circle())
      } primaryAction: {
        PlatformHaptics.light()
        actions.compose()
      }
      .clipShape(Circle())
      .catbirdGlass(.clear, in: Circle(), interactive: true, tinted: true)
      .catbirdElevation(.floating)
      .accessibilityLabel(
        session.hasMinimizedDraft
          ? String(localized: "Resume draft", comment: "Accessibility label on compose FAB with draft.")
          : String(localized: "Compose post", comment: "Accessibility label on compose FAB.")
      )
      .accessibilityIdentifier("compose.fab")
      .confirmationDialog(
        session.savedDraftID != nil
          ? String(localized: "Discard Draft Changes?", comment: "Confirm discarding draft changes.")
          : String(localized: "Clear Draft?", comment: "Confirm clearing draft."),
        isPresented: $showingClearDraftConfirmation,
        titleVisibility: .visible
      ) {
        if session.savedDraftID != nil {
          Button("Revert Changes (Keep Saved Draft)") {
            actions.revertDraft()
          }
        }
        Button(
          session.savedDraftID != nil ? "Delete Saved Draft" : "Clear Draft",
          role: .destructive
        ) {
          actions.clearDraft()
        }
        Button("Cancel", role: .cancel) {}
      }
    }
  }
#endif
