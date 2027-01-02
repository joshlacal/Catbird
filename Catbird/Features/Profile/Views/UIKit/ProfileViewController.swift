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
    static let bannerHeight: CGFloat = 200
    static let headerRefreshAge: TimeInterval = 60

    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let isProfileTabRoot: Bool
    let requestedDID: String?
    let pathBinding: Binding<CatbirdNavigationPath>

    let postListController = PostListCollectionController()
    let viewModelSlot: ProfileViewModelSlot
    let bridgeState = ProfileUIKitBridgeState()
    let headerGeometry = FlexibleHeaderGeometry()
    let signOutPreflight = SignOutPreflightCoordinator()
    let profileLogger = Logger(subsystem: "blue.catbird", category: "ProfileViewController")

    var fabHostView: CatbirdFABHostView?
    var stateOverlayController: CatbirdHostingController<AnyView>?
    var signOutHostController: CatbirdHostingController<AnyView>?
    var inlineTitleLabel: UILabel?

    var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var viewModelObserver: UIKitStateObserver<ProfileViewModel>?
    var navigationObserver: UIKitStateObserver<AppNavigationManager>?
    var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    var liveStatusObserver: UIKitStateObserver<LiveStatusManager>?
    var feedFilterObserver: UIKitStateObserver<FeedFilterSettings>?
    private var traitRegistration: (any UITraitChangeRegistration)?

    var hasAttemptedLoad = false
    var lastAppearanceLoad: Date?
    var isHeaderScrolledPast = false
    var lastReportedScrolledPast: Bool?
    var scrollToTopRequestID = 0
    var scrollToPinnedHeaderRequestID = 0
    var isBlocking = false
    var isMuting = false
    var isShowingCopilot = false
    var pendingDedicatedProposal: CopilotProposal?
    var pendingGermAction: (action: GermProfileAction, revision: UInt64)?
    var germLaunchAttemptID: UUID?
    var hasStartedSlotObservers = false
    var lastObservedProfileTab: ProfileTab?
    var appearanceTask: Task<Void, Never>?
    var copilotBridgeTask: Task<Void, Never>?
    var onNavigationChromeChange: (@MainActor (ProfileViewController) -> Void)?

    var targetDID: String {
      self.requestedDID ?? self.appState.userDID
    }

    var viewModel: ProfileViewModel {
      self.viewModelSlot.viewModel
    }

    var loadedProfile: AppBskyActorDefs.ProfileViewDetailed? {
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
            subscribedLabelerDIDs: appState.moderationPolicy.prefs.labelers.lazy.map { $0.did.didString() }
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
      // The bar sets its title view's opacity to 1 at every layout, so the label that fades sits inside one.
      navigationItem.titleView = titleLabel.superview ?? UIStackView(arrangedSubviews: [titleLabel])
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
      self.onNavigationChromeChange?(self)
    }

    func scrollToTop() {
      self.scrollToTopRequestID += 1
      self.postListController.scrollToTop(animated: true)
    }

    func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }
#endif
