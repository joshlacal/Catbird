#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Data Loading & Observation

  extension FeedScreenViewController {
    func attemptInitialLoadIfNeeded(with manager: FeedStateManager) {
      guard !self.hasAttemptedInitialLoad else { return }
      if manager.posts.isEmpty {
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
      } else {
        self.hasAttemptedInitialLoad = true
      }
    }

    func scheduleMetadataLoad() {
      self.loadTask?.cancel()
      self.loadTask = Task { @MainActor [weak self] in
        guard let self else { return }
        if self.showsSettingsAvatar {
          await self.listContext.loadMetadata(for: self.fetchType, appState: self.appState)
        }
        if case .feed(let uri) = self.fetchType {
          await self.loadGenerator(uri: uri)
          await self.appState.feedLibraryActions.refresh()
          if let prefs = try? await self.appState.preferencesManager.getPreferences() {
            self.syncedFeedViewPref = prefs.feedViewPref
            self.configureShellNavigationItem(self.shellNavigationItem)
          }
        }
      }
    }

    private func loadGenerator(uri: ATProtocolURI) async {
      await FeedScreenCoordinator.loadGenerator(
        uri: uri,
        metadata: self.metadata,
        appState: self.appState,
        logger: Self.logger
      )
    }

    func scheduleTrendingLoadIfNeeded() {
      guard let manager = self.stateManager else { return }
      let requestID =
        "\(self.appState.userDID)|\(manager.currentFeedType.identifier)|\(self.appState.appSettings.showTrendingTopics)|\(self.appState.appSettings.showTrendingVideos)"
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

    func scheduleReconnectRetryIfNeeded() {
      guard let manager = self.stateManager else { return }
      self.reconnectTask?.cancel()
      self.reconnectTask = Task { @MainActor [weak manager] in
        guard let manager else { return }
        await manager.retryAfterConnectionRestored()
      }
    }

    func startObserving() {
      self.startObservingMetadataAndLibrary()
      self.startObservingEnvironmentAndAppState()
      self.startObservingFilterNotifications()
    }

    private func startObservingMetadataAndLibrary() {
      self.metadataObserver = UIKitStateObserver(
        observing: self.metadata,
        tracking: { meta in
          _ = (meta.generator, meta.clusterTrendTitle, meta.isLiked, meta.isLiking)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.listContextObserver = UIKitStateObserver(
        observing: self.listContext,
        tracking: { model in
          _ = (model.generator, model.listDetails)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )

      self.feedLibraryObserver = UIKitStateObserver(
        observing: self.appState.feedLibraryActions,
        tracking: { actions in
          _ = (actions.pinnedFeeds, actions.savedFeeds)
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.configureShellNavigationItem(self.shellNavigationItem)
        }
      )
    }

    private func startObservingEnvironmentAndAppState() {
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

      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { state in
          _ = (
            state.feedFilterSettings.activeFilterSignature,
            state.appSettings.hideNonPreferredLanguages,
            state.appSettings.showTrendingTopics,
            state.appSettings.showTrendingVideos
          )
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: self.appState)
          self.configureShellNavigationItem(self.shellNavigationItem)
          self.scheduleTrendingLoadIfNeeded()
        }
      )
    }

    private func startObservingFilterNotifications() {
      for name in [NSNotification.Name("FeedFiltersChanged"), NSNotification.Name("FeedPreferencesChanged")] {
        let token = NotificationCenter.default.addObserver(
          forName: name,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            self.syncedFeedViewPref = QuickFilterSheet.syncedFeedViewPreference(for: self.appState)
            self.configureShellNavigationItem(self.shellNavigationItem)
          }
        }
        self.filterObservers.append(token)
      }

      let trendingToken = NotificationCenter.default.addObserver(
        forName: FeedStateManager.trendingContentDidChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] notification in
        Task { @MainActor [weak self] in
          guard let self, !self.isTornDown,
            let manager = self.stateManager,
            notification.object as? FeedStateManager === manager
          else { return }
          let requestID =
            "\(self.appState.userDID)|\(manager.currentFeedType.identifier)|\(self.appState.appSettings.showTrendingTopics)|\(self.appState.appSettings.showTrendingVideos)"
          self.feedController?.setTrendingContent(manager.trendingContent(for: requestID))
        }
      }
      self.filterObservers.append(trendingToken)
    }
  }
#endif
