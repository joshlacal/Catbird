#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Feed Switching, Banners, FAB & Catch-Up

  extension HomeFeedViewController {
    func switchToCurrentSelectedFeed() {
      let targetFeed = self.feedState.selectedFeed
      let accountDID = self.appState.userDID

      if self.stateManager?.currentFeedType == targetFeed {
        FeedStateStore.shared.recordActiveFeed(
          targetFeed, displayName: self.feedState.currentFeedName, accountDID: accountDID)
        self.configureShellNavigationItem(self.shellNavigationItem)
        self.updateFABContent()
        return
      }

      self.feedController?.captureSwapAnchorForCurrentFeed()
      FeedStateStore.shared.recordActiveFeed(
        targetFeed, displayName: self.feedState.currentFeedName, accountDID: accountDID)
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.updateFABContent()

      self.catchUpDates.removeAll(keepingCapacity: false)
      self.setCatchUpState(nil)
      self.lastLoadedTrendingRequestID = nil

      let capturedAppState = self.appState
      self.flushInteractionsTask?.cancel()
      self.flushInteractionsTask = Task { @MainActor in
        await capturedAppState.feedFeedbackManager.flushInteractions()
      }

      if let oldManager = self.stateManager {
        FeedStateStore.shared.detach(oldManager)
      }

      let newManager = FeedStateStore.shared.stateManager(for: targetFeed, appState: self.appState)
      FeedStateStore.shared.attach(newManager)
      self.stateManager = newManager
      self.hasAttemptedInitialLoad = !newManager.posts.isEmpty

      if let feedVC = self.feedController {
        let viewport = self.sceneContext.feedViewportStore.state(
          accountDID: self.sceneContext.accountDID,
          feedType: targetFeed
        )
        feedVC.updateStateManager(newManager, viewportState: viewport)
      }

      self.observePosts(of: newManager)
      self.syncCatchUpWithCurrentPosts()
      self.scheduleMetadataLoad()
      self.scheduleTrendingLoadIfNeeded()
      self.scheduleReconnectRetryIfNeeded()
      self.attemptInitialLoadIfNeeded(with: newManager)
    }

    func attemptInitialLoadIfNeeded(with manager: FeedStateManager) {
      guard !self.appState.isTransitioningAccounts else { return }
      guard self.needsInitialLoad(manager) else {
        if !manager.posts.isEmpty {
          self.hasAttemptedInitialLoad = true
        }
        return
      }
      self.hasAttemptedInitialLoad = true
      self.initialLoadTask?.cancel()
      self.initialLoadTask = Task { @MainActor [weak self, weak manager] in
        guard let self, let manager else { return }
        await manager.loadInitialData()
        guard !Task.isCancelled, self.stateManager === manager else { return }
        if manager.posts.isEmpty, case .idle = manager.loadingState {
          self.hasAttemptedInitialLoad = false
        }
      }
    }

    private func needsInitialLoad(_ manager: FeedStateManager) -> Bool {
      guard manager.posts.isEmpty else { return false }
      switch manager.loadingState {
      case .idle:
        return !self.hasAttemptedInitialLoad
      case .error:
        return true
      case .loading, .refreshing, .loadingMore:
        return false
      }
    }

    // MARK: - Top Banner Host (Outbox + Onboarding)

    func installTopBannerContainer() {
      self.topBannerContainer.translatesAutoresizingMaskIntoConstraints = false
      self.topBannerContainer.backgroundColor = .clear
      self.topBannerContainer.isHidden = true
      self.view.addSubview(self.topBannerContainer)

      NSLayoutConstraint.activate([
        self.topBannerContainer.topAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.topAnchor),
        self.topBannerContainer.leadingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.leadingAnchor),
        self.topBannerContainer.trailingAnchor.constraint(equalTo: self.view.safeAreaLayoutGuide.trailingAnchor)
      ])

      let leaf = CatbirdLeafRootView(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        content: self.makeTopBannerView()
      )
      let host = UIHostingController(rootView: leaf)
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      host.view.translatesAutoresizingMaskIntoConstraints = false

      self.addChild(host)
      self.topBannerContainer.addSubview(host.view)
      NSLayoutConstraint.activate([
        host.view.topAnchor.constraint(equalTo: self.topBannerContainer.topAnchor),
        host.view.leadingAnchor.constraint(equalTo: self.topBannerContainer.leadingAnchor),
        host.view.trailingAnchor.constraint(equalTo: self.topBannerContainer.trailingAnchor),
        host.view.bottomAnchor.constraint(equalTo: self.topBannerContainer.bottomAnchor)
      ])
      host.didMove(toParent: self)
      self.topBannerHostingController = host
    }

    private func makeTopBannerView() -> HomeTopBannerView {
      HomeTopBannerView(
        bannerState: self.bannerState,
        onRetryCommit: { [weak self] in
          guard let self else { return }
          self.appState.onboardingManager.retryPendingCommit(
            for: self.appState.userDID,
            atProtoClient: self.appState.atProtoClient,
            graphManager: self.appState.graphManager,
            feedLibraryActions: self.appState.feedLibraryActions
          )
        },
        onDismissCommit: { [weak self] in
          guard let self else { return }
          self.appState.onboardingManager.clearPendingCommitRetry(for: self.appState.userDID)
        },
        onOpenResumableLens: { [weak self] in
          self?.presentResumableLensTuner()
        },
        onDismissResumableLens: { [weak self] in
          guard let self else { return }
          self.appState.onboardingManager.dismissResumableLensPill(for: self.appState.userDID)
        }
      )
    }

    func refreshTopBannerState() {
      let pendingRetry = self.appState.onboardingManager.pendingCommitRetry
      self.bannerState.pendingRetry = pendingRetry?.isEmpty == false ? pendingRetry : nil
      self.bannerState.isRetryingCommit = self.appState.onboardingManager.isRetryingPendingCommit
      self.bannerState.showResumableLensPill = self.appState.onboardingManager.showResumableLensPill

      let hasVisibleBanner = self.bannerState.hasAnyBanner
      self.topBannerContainer.isHidden = !hasVisibleBanner
      self.updateTopBannerEdgeInteraction(isVisible: hasVisibleBanner)
      self.view.setNeedsLayout()
      self.syncTopBannerInset()
    }

    func syncTopBannerInset() {
      guard let feedVC = self.feedController else { return }
      let desiredTopInset: CGFloat
      if self.topBannerContainer.isHidden {
        desiredTopInset = 0
      } else {
        self.topBannerContainer.layoutIfNeeded()
        desiredTopInset = max(0, self.topBannerContainer.bounds.height)
      }
      if abs(feedVC.additionalSafeAreaInsets.top - desiredTopInset) > 0.5 {
        feedVC.additionalSafeAreaInsets.top = desiredTopInset
      }
    }

    private func updateTopBannerEdgeInteraction(isVisible: Bool) {
      if #available(iOS 26.0, *) {
        if isVisible, !self.didInstallTopEdgeInteraction, let scrollView = self.feedController?.collectionView {
          let interaction = UIScrollEdgeElementContainerInteraction()
          interaction.scrollView = scrollView
          interaction.edge = .top
          self.topBannerContainer.addInteraction(interaction)
          self.didInstallTopEdgeInteraction = true
        } else if !isVisible, self.didInstallTopEdgeInteraction {
          for interaction in self.topBannerContainer.interactions
          where interaction is UIScrollEdgeElementContainerInteraction {
            self.topBannerContainer.removeInteraction(interaction)
          }
          self.didInstallTopEdgeInteraction = false
        }
      }
    }

    // MARK: - FAB Host

    func installFABHost() {
      #if !targetEnvironment(macCatalyst)
        let host = CatbirdFABHostView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment
        ) {
          MainComposeOverlayView(
            selectedFeed: self.feedState.selectedFeed,
            currentFeedName: self.feedState.currentFeedName,
            matchedSourceID: "compose",
            embedsInUIKitHost: true
          )
        }
        host.install(in: self, trailingInset: Space.xl, bottomInset: Space.xl)
        self.fabHostView = host
        self.updateFABVisibility()
      #endif
    }

    func updateFABContent() {
      self.fabHostView?.update {
        MainComposeOverlayView(
          selectedFeed: self.feedState.selectedFeed,
          currentFeedName: self.feedState.currentFeedName,
          matchedSourceID: "compose",
          embedsInUIKitHost: true
        )
      }
    }

    func updateFABVisibility() {
      self.fabHostView?.isHidden = !self.feedState.isRootView
    }

    // MARK: - Catch-Up Header

    private var isPublicCatchUpFeed: Bool {
      switch self.feedState.selectedFeed {
      case .timeline, .feed:
        return true
      case .list, .author, .likes:
        return false
      }
    }

    func syncCatchUpWithCurrentPosts() {
      guard let posts = self.stateManager?.posts else { return }
      self.handlePostsUpdated(posts)
    }

    func handlePostsUpdated(_ posts: [CachedFeedViewPost]) {
      let settings = AskCatbirdSettings.shared
      guard settings.offerCatchUpAfterTimeAway(for: self.appState.userDID), self.isPublicCatchUpFeed else {
        if !self.catchUpDates.isEmpty { self.catchUpDates.removeAll(keepingCapacity: false) }
        self.setCatchUpState(nil)
        return
      }
      let now = Date()
      guard let lastVisit = settings.lastFeedVisitDate(for: self.appState.userDID),
        now.timeIntervalSince(lastVisit) >= AskCatbirdSettings.minimumCatchUpAbsenceInterval
      else {
        if !self.catchUpDates.isEmpty { self.catchUpDates.removeAll(keepingCapacity: false) }
        self.setCatchUpState(nil)
        return
      }
      var dates: [Date] = []
      dates.reserveCapacity(posts.count)
      var unreadCount = 0
      for post in posts {
        let createdAt = post.createdAt
        dates.append(createdAt)
        if createdAt >= lastVisit {
          unreadCount += 1
        }
      }
      self.catchUpDates = dates
      self.evaluateCatchUpState(unreadCount: unreadCount, now: now)
    }

    func refreshCatchUpStateFromCache() {
      let settings = AskCatbirdSettings.shared
      guard settings.offerCatchUpAfterTimeAway(for: self.appState.userDID), self.isPublicCatchUpFeed else {
        if !self.catchUpDates.isEmpty { self.catchUpDates.removeAll(keepingCapacity: false) }
        self.setCatchUpState(nil)
        return
      }
      let now = Date()
      guard let lastVisit = settings.lastFeedVisitDate(for: self.appState.userDID),
        now.timeIntervalSince(lastVisit) >= AskCatbirdSettings.minimumCatchUpAbsenceInterval
      else {
        self.setCatchUpState(nil)
        return
      }
      let unreadCount = AskCatbirdCatchUpPolicy.recentPostCount(
        in: self.catchUpDates,
        since: lastVisit,
        now: now
      )
      self.evaluateCatchUpState(unreadCount: unreadCount, now: now)
    }

    private func evaluateCatchUpState(unreadCount: Int, now: Date) {
      let isEligible =
        self.isPublicCatchUpFeed
        && AskCatbirdCatchUpPolicy.isEligible(
          isCopilotAvailable: CopilotAvailability.isAvailable,
          accountDID: self.appState.userDID,
          isAccountSwitchSuspended: self.appState.isAccountSwitchSuspended,
          allowsGeneralContent: self.appState.ageAccess.allows(.generalContent),
          unreadCount: unreadCount,
          now: now
        )
      if isEligible {
        self.setCatchUpState(
          HomeCatchUpInfo(
            accountDID: self.appState.userDID,
            feed: self.feedState.selectedFeed,
            feedName: self.feedState.currentFeedName,
            unreadCount: unreadCount
          )
        )
      } else {
        self.setCatchUpState(nil)
      }
    }

    private func setCatchUpState(_ nextState: HomeCatchUpInfo?) {
      let wasPresent = self.catchUpBannerState.info != nil
      if self.catchUpBannerState.info != nextState {
        self.catchUpBannerState.info = nextState
      }
      let isPresent = nextState != nil
      guard wasPresent != isPresent || (isPresent && self.feedController != nil) else { return }
      if isPresent {
        let headerView = HomeCatchUpHeaderView(
          state: self.catchUpBannerState,
          onCatchUp: { [weak self] info in
            self?.activateCatchUp(info)
          },
          onDismiss: { [weak self] info in
            guard let self, self.appState.userDID == info.accountDID, !self.appState.isAccountSwitchSuspended
            else { return }
            AskCatbirdSettings.shared.dismissCatchUp(for: info.accountDID)
            self.setCatchUpState(nil)
          }
        )
        .applyAppStateEnvironment(self.appState)
        .environment(self.sceneContext)
        .environment(\.catbirdTheme, self.shellEnvironment.catbirdTheme)
        .environment(\.fontManager, self.shellEnvironment.fontManager)
        self.feedController?.setHeaderView(AnyView(headerView))
      } else {
        self.feedController?.setHeaderView(nil)
      }
    }

    private func activateCatchUp(_ info: HomeCatchUpInfo) {
      guard self.appState.userDID == info.accountDID,
        !self.appState.isAccountSwitchSuspended,
        self.appState.ageAccess.allows(.generalContent)
      else { return }
      AskCatbirdSettings.shared.dismissCatchUp(for: info.accountDID)
      self.setCatchUpState(nil)
      let copilotContext: CopilotContext
      switch info.feed {
      case .feed(let uri):
        copilotContext = .feed(uri: uri.uriString(), name: info.feedName)
      default:
        copilotContext = .general
      }
      self.sceneContext.presentCopilot(
        context: copilotContext,
        initialPrompt: String(
          localized: "Catch me up on what I missed",
          comment: "Auto-sent prompt when tapping the opt-in Home Catch-Up pill."
        ),
        autoSend: true
      )
    }
  }
#endif
