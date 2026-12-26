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
        switch self.fetchType {
        case .feed(let uri):
          async let prefsLoad: Void = self.loadFeedViewPreferences()
          async let generatorLoad: Void = self.loadGenerator(uri: uri)
          if self.showsSettingsAvatar {
            async let listContextLoad: Void = self.listContext.loadMetadata(
              for: self.fetchType,
              appState: self.appState
            )
            _ = await (prefsLoad, generatorLoad, listContextLoad)
          } else {
            async let libraryRefresh: Void = self.appState.feedLibraryActions.refresh()
            _ = await (prefsLoad, generatorLoad, libraryRefresh)
          }
        default:
          if self.showsSettingsAvatar {
            await self.listContext.loadMetadata(for: self.fetchType, appState: self.appState)
          }
        }
      }
    }

    private func loadFeedViewPreferences() async {
      guard let prefs = try? await self.appState.preferencesManager.getPreferences(),
        !Task.isCancelled
      else { return }
      self.syncedFeedViewPref = prefs.feedViewPref
      self.configureShellNavigationItem(self.shellNavigationItem)
    }

    private func loadGenerator(uri: ATProtocolURI) async {
      guard !self.metadata.isLoading else { return }
      if let trendId = ClusterTrendItem.parseTrendFeedURI(uri.uriString()) {
        await self.loadClusterTrendPlaceholder(trendId: trendId)
        return
      }

      self.metadata.isLoading = true
      self.metadata.error = nil
      let likeGenerationBeforeFetch = self.metadata.likeMutationGeneration
      defer { self.metadata.isLoading = false }

      guard let client = self.appState.atProtoClient else {
        self.setGeneratorLoadErrorIfUnpopulated(
          String(
            localized: "Couldn’t load this feed’s details. Sign in again and try again.",
            comment: "Error message when feed details fail to load due to missing session"
          )
        )
        return
      }

      do {
        let view = try await self.appState.feedGeneratorInfoCache.generator(for: uri, client: client)
        try Task.checkCancellation()
        self.applyLoadedGenerator(view, uri: uri, likeGenerationBeforeFetch: likeGenerationBeforeFetch)
      } catch FeedGeneratorFetchError.invalidResponse {
        guard !Task.isCancelled else { return }
        self.setGeneratorLoadErrorIfUnpopulated(
          String(
            localized: "Couldn’t load this feed’s details. Try again.",
            comment: "Error message when loading feed details fails"
          )
        )
      } catch {
        guard !Task.isCancelled, !(error is CancellationError) else { return }
        self.setGeneratorLoadErrorIfUnpopulated(
          UserFacingError.message(for: error, action: "load this feed’s details")
        )
        Self.logger.error("Failed to load generator for uri=\(uri.uriString()): \(error.localizedDescription)")
      }
    }

    private func loadClusterTrendPlaceholder(trendId: String) async {
      self.metadata.error = nil
      guard self.metadata.initialTitle == nil, let client = self.appState.atProtoClient else { return }
      self.metadata.isLoading = true
      defer { self.metadata.isLoading = false }
      let service = LiveCatbirdIntelligenceService(appState: self.appState, client: client)
      if let output = try? await service.getClusterTrendFeed(trendId: trendId, limit: 1, cursor: nil),
        let trend = output.trend
      {
        let desc = TrendingTopicPresentation.description(for: trend)
        self.metadata.applyClusterTrendPlaceholder(title: trend.resolvedDisplayName, description: desc)
        _ = self.appState.seedClusterTrendFeedPlaceholder(for: trend)
      }
    }

    private func setGeneratorLoadErrorIfUnpopulated(_ message: String?) {
      if self.metadata.generator == nil {
        self.metadata.error = message
      }
    }

    private func applyLoadedGenerator(
      _ generatorView: AppBskyFeedDefs.GeneratorView,
      uri: ATProtocolURI,
      likeGenerationBeforeFetch: Int
    ) {
      self.metadata.applyGenerator(generatorView, expectedLikeGeneration: likeGenerationBeforeFetch)
      if self.metadata.likeMutationGeneration != likeGenerationBeforeFetch {
        self.appState.feedGeneratorInfoCache.updateLikeState(
          forFeedURI: uri.uriString(),
          likeURI: self.metadata.likeRecordURI,
          likeCount: self.metadata.displayedLikeCount
        )
      }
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
