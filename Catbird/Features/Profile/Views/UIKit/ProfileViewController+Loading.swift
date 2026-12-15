#if os(iOS)
  import Foundation
  import UIKit

  // MARK: - Lifecycle Loading & Tab Transitions

  extension ProfileViewController {
    func startLifecycleLoad() {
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

    func refreshAllContent() async {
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

    func handleTabChange(_ tab: ProfileTab) {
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

    func handleProfileTabReselection() {
      guard self.isProfileTabRoot else { return }
      self.scrollToTop()
      self.lastAppearanceLoad = Date()
      Task { @MainActor [weak self] in
        guard let self else { return }
        await self.viewModel.loadProfile()
        self.sceneContext.tabTappedAgain = 3
      }
    }
  }
#endif
