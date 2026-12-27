#if os(iOS)
  import CatbirdShared
  import Observation
  import OSLog
  import Petrel
  import SwiftData
  import SwiftUI
  import UIKit

  // MARK: - Shell State Helpers

  @MainActor
  @Observable
  final class HomeFeedShellState {
    var selectedFeed: FetchType = .timeline
    var currentFeedName: String = HomeFeedShellState.timelineFeedTitle
    var isDrawerOpen: Bool = false
    var isRootView: Bool = true

    static var timelineFeedTitle: String {
      String(localized: "Timeline", comment: "Display name for the primary Following timeline feed.")
    }

    static var fallbackFeedTitle: String {
      String(localized: "Feed", comment: "Fallback display name for an unnamed custom feed.")
    }

    static var fallbackListTitle: String {
      String(localized: "List", comment: "Fallback display name for an unnamed list feed.")
    }
  }

  @MainActor
  @Observable
  final class SidebarRouteSlot {
    var path = CatbirdNavigationPath()

    var pathBinding: Binding<CatbirdNavigationPath> {
      Binding(
        get: { self.path },
        set: { newValue in
          if self.path != newValue {
            self.path = newValue
          }
        }
      )
    }
  }

  struct SidebarTabsSnapshot: Equatable {
    let circlesEnabled: Bool
    let pinnedEntries: [IPadSidebarFeedEntry]
    let savedEntries: [IPadSidebarFeedEntry]
  }

  // MARK: - CatbirdMainTabBarController

  /// Native UIKit tab bar & adaptable iPadOS sidebar shell replacing SwiftUI `MainTabView` on iOS.
  @MainActor
  final class CatbirdMainTabBarController: UITabBarController, UITabBarControllerDelegate {
    static let homeTabIdentifier = "catbird.tab.home"
    static let notificationsTabIdentifier = "catbird.tab.notifications"
    static let profileTabIdentifier = "catbird.tab.profile"
    static let messagesTabIdentifier = "catbird.tab.messages"
    static let libraryGroupIdentifier = "catbird.group.library"
    static let pinnedGroupIdentifier = "catbird.group.pinned"
    static let savedGroupIdentifier = "catbird.group.saved"
    static let bookmarksTabIdentifier = "catbird.tab.bookmarks"
    static let listsTabIdentifier = "catbird.tab.lists"
    static let circlesTabIdentifier = "catbird.tab.circles"

    static func pinnedFeedTabIdentifier(for id: String) -> String {
      "catbird.tab.pinned.\(id)"
    }

    static func savedFeedTabIdentifier(for id: String) -> String {
      "catbird.tab.saved.\(id)"
    }

    let tabShellLogger = Logger(subsystem: "blue.catbird", category: "CatbirdMainTabBarController")

    var appState: AppState
    let appStateManager: AppStateManager
    var sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let sidebarFeedStore: IPadSidebarFeedStore
    let feedSelectionState = HomeFeedShellState()

    var homeTab: UITab!
    var notificationsTab: UITab!
    var profileTab: UITab!
    var messagesTab: UITab!
    var searchTab: UISearchTab!

    var libraryGroup: UITabGroup!
    var pinnedGroup: UITabGroup?
    var savedGroup: UITabGroup?
    var bookmarksTab: UITab!
    var listsTab: UITab!
    var circlesTab: UITab!

    var homeSplitController: CatbirdAdaptiveSplitController!
    var notificationsSplitController: CatbirdAdaptiveSplitController!
    var profileSplitController: CatbirdAdaptiveSplitController!
    var searchNavigationController: CatbirdNavigationController!
    var messagesRootController: UIViewController!

    let bookmarksRouteSlot = SidebarRouteSlot()
    let listsRouteSlot = SidebarRouteSlot()
    let circlesRouteSlot = SidebarRouteSlot()
    var bookmarksSplitController: CatbirdAdaptiveSplitController!
    var listsSplitController: CatbirdAdaptiveSplitController!
    var circlesSplitController: CatbirdAdaptiveSplitController!

    var feedRouteSlots: [String: SidebarRouteSlot] = [:]
    var feedSplitControllers: [String: CatbirdAdaptiveSplitController] = [:]
    var sidebarFeedEntriesByTabID: [String: IPadSidebarFeedEntry] = [:]
    var lastSidebarTabsSnapshot: SidebarTabsSnapshot?

    private(set) lazy var destinationFactory = CatbirdDestinationViewControllerFactory(
      appState: self.appState,
      appStateManager: self.appStateManager,
      sceneContext: self.sceneContext,
      shellEnvironment: self.shellEnvironment,
      onSettingsRoute: { [weak self] route in self?.sceneContext.presentSettings(route) }
    )
    var trackedUserDID: String
    var sidebarObservationTask: Task<Void, Never>?
    var defaultFeedTask: Task<Void, Never>?
    var feedNameResolutionTask: Task<Void, Never>?
    var lastHorizontalSizeClass: UIUserInterfaceSizeClass = .unspecified
    var traitRegistration: (any UITraitChangeRegistration)?

    var notificationUnreadObserver: UIKitStateObserver<NotificationManager>?
    var messageUnreadObserver: UIKitStateObserver<AppState>?
    var appStateObserver: UIKitStateObserver<AppState>?
    var sidebarFeedObserver: UIKitStateObserver<IPadSidebarFeedStore>?
    var navigationObserver: UIKitStateObserver<AppNavigationManager>?
    var feedSelectionObserver: UIKitStateObserver<HomeFeedShellState>?
    var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var sidebarSlotObservers: [ObjectIdentifier: UIKitStateObserver<SidebarRouteSlot>] = [:]

    weak var sideDrawerController: CatbirdSideDrawerController?

    var onPrimaryTabSelected: (@MainActor (Int) -> Void)?
    var onSidebarTabSelected: (@MainActor () -> Void)?
    var onHomeIsRootChanged: (@MainActor (Bool) -> Void)?
    var onFeedSelectionChanged: (@MainActor (FetchType, String) -> Void)?
    var onDrawerOpenRequested: (@MainActor (Bool) -> Void)?

    var currentPrimaryTabIndex: Int? {
      guard let selectedTab else { return nil }
      return self.primaryTabIndex(for: selectedTab)
    }

    var isComposeZoomEligibleTab: Bool {
      guard let id = self.selectedTab?.identifier else { return true }
      if id == Self.homeTabIdentifier || id == Self.profileTabIdentifier {
        return true
      }
      return self.sidebarFeedEntriesByTabID[id] != nil
    }

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      sidebarFeedStore: IPadSidebarFeedStore? = nil,
      initialTabIndex: Int = 0
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.sidebarFeedStore = sidebarFeedStore ?? IPadSidebarFeedStore()
      self.trackedUserDID = appState.userDID

      super.init(nibName: nil, bundle: nil)

      self.mode = .tabSidebar
      self.delegate = self

      self.buildTabControllers()
      self.buildTabs()
      self.compactTabIdentifiers = [
        Self.homeTabIdentifier,
        Self.notificationsTabIdentifier,
        Self.messagesTabIdentifier,
        self.searchTab.identifier
      ]

      #if targetEnvironment(macCatalyst)
        self.setTabBarHidden(true, animated: false)
      #endif

      self.restoreInitialFeedState()
      self.syncBadgesSynchronously()
      self.selectPrimaryTab(index: initialTabIndex)
      self.syncInitialNavigationRoutes()
      self.updateTabBarVisibility(animated: false)
      self.startObservingState()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.stopObservingState()
      self.sidebarObservationTask?.cancel()
      self.defaultFeedTask?.cancel()
      self.feedNameResolutionTask?.cancel()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.lastHorizontalSizeClass = self.traitCollection.horizontalSizeClass
      self.applyBadgeColor()

      self.traitRegistration = self.registerForTraitChanges(
        [UITraitHorizontalSizeClass.self]
      ) { (controller: Self, _) in
        controller.handleHorizontalSizeClassChange()
      }

      if self.traitCollection.horizontalSizeClass == .regular {
        self.startSidebarFeedObservationIfNeeded()
      }
    }

    /// Counts mean "new for you", so they are cinnamon instead of the system's red.
    private func applyBadgeColor() {
      let appearance = self.tabBar.standardAppearance
      for layout in [
        appearance.stackedLayoutAppearance, appearance.inlineLayoutAppearance,
        appearance.compactInlineLayoutAppearance
      ] {
        layout.normal.badgeBackgroundColor = CatbirdHue.uiNewCount
        layout.selected.badgeBackgroundColor = CatbirdHue.uiNewCount
      }
      self.tabBar.standardAppearance = appearance
    }

    // MARK: - Public API

    func selectPrimaryTab(index: Int) {
      let resolvedIndex: Int
      if index == 3 && self.traitCollection.horizontalSizeClass == .compact {
        resolvedIndex = 0
        self.pushCompactHomeDestination(.profile(self.appState.userDID))
        self.onPrimaryTabSelected?(0)
      } else {
        resolvedIndex = index
      }

      guard let targetTab = self.tab(forPrimaryIndex: resolvedIndex) else { return }
      if self.selectedTab !== targetTab {
        self.selectedTab = targetTab
      }
      self.sceneContext.navigationManager.updateCurrentTab(resolvedIndex)
      self.updateTabBarVisibility(animated: false)
    }

    func selectFeedFromDrawer(_ feed: FetchType, name: String) {
      self.defaultFeedTask?.cancel()
      let resolvedName = name.isEmpty ? Self.displayName(for: feed) : name
      if self.feedSelectionState.selectedFeed != feed {
        self.feedSelectionState.selectedFeed = feed
      }
      if self.feedSelectionState.currentFeedName != resolvedName {
        self.feedSelectionState.currentFeedName = resolvedName
      }
    }

    func setDrawerOpenState(_ isOpen: Bool) {
      if self.feedSelectionState.isDrawerOpen != isOpen {
        self.feedSelectionState.isDrawerOpen = isOpen
      }
    }

    func applyAccountSwitch(appState newAppState: AppState, sceneContext newSceneContext: SceneNavigationContext) {
      let previousContext = self.sceneContext
      self.stopObservingState()
      self.sidebarObservationTask?.cancel()
      self.defaultFeedTask?.cancel()
      self.feedNameResolutionTask?.cancel()

      self.sidebarFeedStore.resetForAccountSwitch()
      self.resetAllNavigationStacks(oldContext: previousContext, newContext: newSceneContext)
      self.closeAndResetSideDrawer(appState: newAppState, sceneContext: newSceneContext)

      self.appState = newAppState
      self.sceneContext = newSceneContext
      self.trackedUserDID = newAppState.userDID
      self.destinationFactory.updateAccount(appState: newAppState, sceneContext: newSceneContext)

      self.restoreFeedAfterAccountSwitch(for: newAppState)

      self.replaceTabRootViewControllersForCurrentAccount()
      self.lastSidebarTabsSnapshot = nil
      self.rebuildLibraryAndSidebarTabs()
      self.syncBadgesSynchronously()
      self.startObservingState()
      if self.traitCollection.horizontalSizeClass == .regular {
        self.startSidebarFeedObservationIfNeeded()
      }
    }

    func handleRegularToCompactHandoff() {
      guard let identifier = self.selectedTab?.identifier else { return }

      switch identifier {
      case Self.profileTabIdentifier:
        self.handoffToCompactHome(pushing: .profile(self.appState.userDID))
      case Self.bookmarksTabIdentifier:
        self.handoffToCompactHome(pushing: .bookmarks)
      case Self.listsTabIdentifier:
        self.handoffToCompactHome(pushing: .listManager)
      case Self.circlesTabIdentifier:
        self.handoffToCompactHome(pushing: .circlesFeed)
      default:
        guard let entry = self.sidebarFeedEntriesByTabID[identifier] else { return }
        self.selectFeedFromDrawer(entry.fetchType, name: entry.title)
        self.handoffToCompactHome(pushing: nil)
      }
    }

    // MARK: - UITabBarControllerDelegate

    func tabBarController(
      _ tabBarController: UITabBarController,
      didSelectTab selectedTab: UITab,
      previousTab: UITab?
    ) {
      if selectedTab === previousTab {
        if let tabIndex = self.primaryTabIndex(for: selectedTab) {
          self.sceneContext.navigationManager.triggerTabReselection(for: tabIndex)
        } else {
          self.popSidebarTabToRootIfNeeded(identifier: selectedTab.identifier)
        }
        return
      }

      self.sideDrawerController?.setOpen(false, animated: true)

      if let tabIndex = self.primaryTabIndex(for: selectedTab) {
        self.sceneContext.navigationManager.updateCurrentTab(tabIndex)
        self.onPrimaryTabSelected?(tabIndex)
      } else {
        self.sceneContext.navigationManager.updateCurrentTab(0)
        self.onSidebarTabSelected?()
      }
      self.updateTabBarVisibility(animated: true)
    }
  }
#endif
