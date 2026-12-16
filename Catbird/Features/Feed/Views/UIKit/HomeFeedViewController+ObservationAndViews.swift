#if os(iOS)
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Async Tasks & Observation

  extension HomeFeedViewController {
    func scheduleMetadataLoad() {
      self.metadataTask?.cancel()
      let targetFeed = self.feedState.selectedFeed
      let targetAppState = self.appState
      self.metadataTask = Task { @MainActor [weak self] in
        guard let self else { return }
        await self.feedContext.loadMetadata(for: targetFeed, appState: targetAppState)
      }
    }

    func scheduleTrendingLoadIfNeeded() {
      guard let manager = self.stateManager else { return }
      let requestID = self.trendingRequestID(for: manager)
      self.feedController?.setTrendingContent(manager.trendingContent(for: requestID))
      guard self.lastLoadedTrendingRequestID != requestID else { return }
      self.lastLoadedTrendingRequestID = requestID
      self.trendingTask?.cancel()
      let displayScale = self.traitCollection.displayScale
      self.trendingTask = Task { @MainActor [weak self, weak manager] in
        guard let self, let manager else { return }
        await manager.loadTrendingIfNeeded(requestID: requestID, displayScale: displayScale)
        guard !Task.isCancelled, self.stateManager === manager else { return }
        self.feedController?.setTrendingContent(manager.trendingContent(for: requestID))
      }
    }

    private func trendingRequestID(for manager: FeedStateManager) -> String {
      "\(self.appState.userDID)|\(manager.currentFeedType.identifier)|\(self.appState.appSettings.showTrendingTopics)|\(self.appState.appSettings.showTrendingVideos)"
    }

    func scheduleReconnectRetryIfNeeded() {
      guard let manager = self.stateManager else { return }
      self.reconnectTask?.cancel()
      self.reconnectTask = Task { @MainActor [weak manager] in
        guard let manager else { return }
        await manager.retryAfterConnectionRestored()
      }
    }

    func startObserving() {
      self.startObservingFeedAndAppState()
      self.startObservingBannersAndNavigation()
      self.startObservingEnvironmentAndSettings()
      self.startObservingLifecycleNotifications()
    }

    private func startObservingFeedAndAppState() {
      self.feedSelectionObserver = UIKitStateObserver(
        observing: self.feedState,
        tracking: { state in
          _ = (state.selectedFeed, state.currentFeedName, state.isRootView)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.switchToCurrentSelectedFeed()
          self.updateFABVisibility()
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      var previousTransitioning = self.appState.isTransitioningAccounts
      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = (
            state.isTransitioningAccounts,
            state.userDID,
            state.appSettings.showTrendingTopics,
            state.appSettings.showTrendingVideos,
            state.isAccountSwitchSuspended
          )
        },
        onChange: { [weak self] state in
          guard let self else { return }
          if previousTransitioning && !state.isTransitioningAccounts, let manager = self.stateManager {
            self.attemptInitialLoadIfNeeded(with: manager)
          }
          previousTransitioning = state.isTransitioningAccounts
          self.scheduleTrendingLoadIfNeeded()
          self.refreshTopBannerState()
          self.syncCatchUpWithCurrentPosts()
        }
      )

      if let manager = self.stateManager {
        self.observePosts(of: manager)
      }
    }

    private func startObservingBannersAndNavigation() {
      self.onboardingObserver = UIKitStateObserver(
        observing: self.appState.onboardingManager,
        tracking: { manager in
          _ = (
            manager.pendingCommitRetry,
            manager.isRetryingPendingCommit,
            manager.showResumableLensPill
          )
        },
        onChange: { [weak self] _ in
          self?.refreshTopBannerState()
        }
      )

      self.outboxObserver = UIKitStateObserver(
        observing: ComposerOutbox.shared,
        tracking: { outbox in
          _ = outbox.items
        },
        onChange: { [weak self] _ in
          self?.refreshTopBannerState()
        }
      )

      var lastReselectionCount = self.sceneContext.navigationManager.reselectionCount(for: 0)
      self.reselectionObserver = UIKitStateObserver(
        observing: self.sceneContext.navigationManager,
        tracking: { manager in
          _ = manager.reselectionCount(for: 0)
        },
        onChange: { [weak self] manager in
          guard let self else { return }
          let current = manager.reselectionCount(for: 0)
          if current != lastReselectionCount {
            lastReselectionCount = current
            self.handleTabReselection()
          }
        }
      )
    }

    private func startObservingEnvironmentAndSettings() {
      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { env in
          _ = (env.catbirdTheme, env.scenePhase, env.modelContext)
        },
        onChange: { [weak self] env in
          guard let self, !self.isTornDown else { return }
          self.applyThemeBackground()
          self.feedController?.updateScenePhase(env.scenePhase)
          if let modelContext = env.modelContext {
            FeedStateStore.shared.setModelContext(modelContext)
          }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.sceneContextObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { context in
          _ = context.isInvalidated
        },
        onChange: { [weak self] context in
          if context.isInvalidated {
            self?.tearDown()
          }
        }
      )

      self.askSettingsObserver = UIKitStateObserver(
        observing: AskCatbirdSettings.shared,
        tracking: { [weak self] settings in
          guard let self else { return }
          _ = settings.offerCatchUpAfterTimeAway(for: self.appState.userDID)
        },
        onChange: { [weak self] _ in
          self?.refreshCatchUpStateFromCache()
        }
      )
    }

    private func startObservingLifecycleNotifications() {
      self.editorialCalmObserver = NotificationCenter.default.addObserver(
        forName: .onboardingRouteToEditorialCalmFeed,
        object: nil,
        queue: .main
      ) { [weak self] note in
        Task { @MainActor [weak self] in
          guard let self,
            let targetDID = note.object as? String,
            targetDID == self.appState.userDID
          else { return }
          self.selectFeed(
            .feed(EditorialCalmFeedGenerator.defaultURI),
            name: EditorialCalmFeedGenerator.displayName
          )
        }
      }

      self.didBecomeActiveObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didBecomeActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.refreshCatchUpStateFromCache()
          if let manager = self.stateManager {
            self.attemptInitialLoadIfNeeded(with: manager)
          }
        }
      }

      self.willResignActiveObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.willResignActiveNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self else { return }
          AskCatbirdSettings.shared.recordFeedVisit(for: self.appState.userDID)
        }
      }
    }

    func observePosts(of manager: FeedStateManager) {
      self.feedPostsObserver?.stopObserving()
      self.lastKnownPostsCount = manager.posts.count
      self.lastKnownFirstPostID = manager.posts.first?.id
      self.feedPostsObserver = UIKitStateObserver(
        observing: manager,
        tracking: { [weak self] stateManager in
          _ = (stateManager.posts.count, stateManager.posts.first?.id, stateManager.reconnectRetryKey)
          if let self {
            _ = stateManager.trendingContent(for: self.trendingRequestID(for: stateManager))
          }
        },
        onChange: { [weak self] stateManager in
          guard let self else { return }
          let count = stateManager.posts.count
          let firstID = stateManager.posts.first?.id
          if count != self.lastKnownPostsCount || firstID != self.lastKnownFirstPostID {
            self.lastKnownPostsCount = count
            self.lastKnownFirstPostID = firstID
            self.handlePostsUpdated(stateManager.posts)
          }
          self.feedController?.setTrendingContent(
            stateManager.trendingContent(for: self.trendingRequestID(for: stateManager))
          )
          self.scheduleReconnectRetryIfNeeded()
        }
      )
    }

    func stopAllObservers() {
      self.feedSelectionObserver?.stopObserving()
      self.appStateObserver?.stopObserving()
      self.feedPostsObserver?.stopObserving()
      self.onboardingObserver?.stopObserving()
      self.outboxObserver?.stopObserving()
      self.reselectionObserver?.stopObserving()
      self.shellEnvObserver?.stopObserving()
      self.askSettingsObserver?.stopObserving()
      self.copilotAvailabilityObserver?.stopObserving()
      self.sceneContextObserver?.stopObserving()
      self.feedSelectionObserver = nil
      self.appStateObserver = nil
      self.feedPostsObserver = nil
      self.onboardingObserver = nil
      self.outboxObserver = nil
      self.reselectionObserver = nil
      self.shellEnvObserver = nil
      self.askSettingsObserver = nil
      self.copilotAvailabilityObserver = nil
      self.sceneContextObserver = nil
    }
  }

  // MARK: - Supporting Observable Models & SwiftUI Leaves

  @MainActor
  @Observable
  final class HomeTopBannerState {
    var pendingRetry: PendingCommitRetryState?
    var isRetryingCommit = false
    var showResumableLensPill = false
    var hasOutboxItems = false

    var hasAnyBanner: Bool {
      self.pendingRetry != nil || self.showResumableLensPill || self.hasOutboxItems
    }
  }

  struct HomeTopBannerView: View {
    let bannerState: HomeTopBannerState
    let onReviewQueue: () -> Void
    let onRetryCommit: () -> Void
    let onDismissCommit: () -> Void
    let onOpenResumableLens: () -> Void
    let onDismissResumableLens: () -> Void

    var body: some View {
      VStack(spacing: 0) {
        if let pendingRetry = self.bannerState.pendingRetry, !pendingRetry.isEmpty {
          OnboardingCommitRetryBanner(
            pendingState: pendingRetry,
            isRetrying: self.bannerState.isRetryingCommit,
            onRetry: self.onRetryCommit,
            onDismiss: self.onDismissCommit
          )
        }
        if self.bannerState.showResumableLensPill {
          ResumableLensPill(
            onOpen: self.onOpenResumableLens,
            onDismiss: self.onDismissResumableLens
          )
        }
        if self.bannerState.hasOutboxItems {
          ComposerOutboxBanner(onReviewQueue: self.onReviewQueue)
            .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.sm)
        }
      }
    }
  }

  struct HomeCatchUpInfo: Equatable {
    let accountDID: String
    let feed: FetchType
    let feedName: String
    let unreadCount: Int
  }

  @MainActor
  @Observable
  final class HomeCatchUpBannerState {
    var info: HomeCatchUpInfo?
  }

  struct HomeCatchUpHeaderView: View {
    let state: HomeCatchUpBannerState
    let onCatchUp: (HomeCatchUpInfo) -> Void
    let onDismiss: (HomeCatchUpInfo) -> Void

    var body: some View {
      if let info = self.state.info {
        AskCatbirdCatchUpPill(
          title: AskCatbirdCatchUpPolicy.homeTitle(unreadCount: info.unreadCount),
          onCatchUp: { self.onCatchUp(info) },
          onDismiss: { self.onDismiss(info) }
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.sm)
        .catbirdMeasure(.feed)
      }
    }
  }

  @MainActor
  @Observable
  final class CopilotAvailabilityToken {}
#endif
