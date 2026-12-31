#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Setup & Observers

  extension ProfileViewController {
    func setupPostListController() {
      self.postListController.extendingUnderTopBar = true
      self.postListController.pinnedHeaderBackground = .scrollEdge
      self.postListController.refreshingFromHeaderPull = true
      self.postListController.appState = self.appState
      self.postListController.sceneContext = self.sceneContext
      self.postListController.appStateManager = self.appStateManager
      self.postListController.shellEnvironment = self.shellEnvironment
      self.postListController.hostingEnvironment.moderationListFilterExemptDID = self.targetDID
      self.postListController.isScrollsToTop = true

      self.configurePostListCallbacks()
      self.installPostListView()
    }

    private func configurePostListCallbacks() {
      self.postListController.onRefresh = { [weak self] in
        guard let self else { return }
        await self.headerGeometry.refresh {
          await self.refreshAllContent()
        }
      }

      self.postListController.onLoadMore = { [weak self] in
        guard let self else { return }
        await self.loadMoreForCurrentTab()
      }

      self.postListController.onScrollOffsetChanged = { [weak self] normalizedOffset in
        self?.handlePostListScrollOffset(normalizedOffset)
      }

      let resolvedBinding = self.effectiveNavigationBinding()
      let vmSlot = self.viewModelSlot
      let appState = self.appState
      self.postListController.rowViewBuilder = { entry in
        guard case .feedPost(let boxedPost) = entry,
          let builtViewModel = vmSlot.builtViewModel
        else {
          return AnyView(EmptyView())
        }
        return AnyView(
          ProfilePostRowHostView(
            boxedPost: boxedPost,
            viewModel: builtViewModel,
            appState: appState,
            path: resolvedBinding
          )
        )
      }
    }

    private func loadMoreForCurrentTab() async {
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

    private func handlePostListScrollOffset(_ normalizedOffset: CGFloat) {
      let clamped = min(normalizedOffset, 0)
      if abs(self.headerGeometry.offset - clamped) > 0.01 {
        self.headerGeometry.offset = clamped
      }
      let scrolledPast = normalizedOffset > Self.bannerHeight
      guard self.lastReportedScrolledPast != scrolledPast else { return }
      self.lastReportedScrolledPast = scrolledPast
      if self.isHeaderScrolledPast != scrolledPast {
        self.isHeaderScrolledPast = scrolledPast
        self.updateInlineTitleView(animated: true)
      }
    }

    private func installPostListView() {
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

    func setupFABIfNeeded() {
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

    func setupSignOutPreflightHostIfNeeded() {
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

    // MARK: - Observation

    func startShellObservers() {
      let fontManager = self.appState.fontManager
      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { env in
          _ = (
            env.catbirdTheme,
            env.fontManager,
            env.fontManager.activeTypographySnapshot,
            env.fontManager.currentContentSizeCategory,
            fontManager.activeTypographySnapshot,
            fontManager.currentContentSizeCategory,
            env.dynamicTypeSize,
            env.composeOverlayActions
          )
        },
        onChange: { [weak self] _ in
          guard let self else { return }
          self.applyThemeBackground()
          self.updateContentMaxWidth()
          self.updateInlineTitleTypography()
        }
      )

      if self.isProfileTabRoot {
        self.startProfileTabRootObservers()
      }
      self.startProfileStatusAndFilterObservers()
    }

    private func startProfileTabRootObservers() {
      self.navigationObserver = UIKitStateObserver(
        observing: self.sceneContext.navigationManager,
        tracking: { manager in
          _ = manager.reselectionCount(for: 3)
          _ = manager.routes(in: 3)
        },
        onChange: { [weak self] _ in
          self?.updateFABVisibility()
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

    private func startProfileStatusAndFilterObservers() {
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

    func startViewModelObserverIfNeeded() {
      guard !self.hasStartedSlotObservers, let builtViewModel = self.viewModelSlot.builtViewModel else { return }
      self.hasStartedSlotObservers = true
      self.lastObservedProfileTab = builtViewModel.selectedProfileTab

      self.viewModelObserver = UIKitStateObserver(
        observing: builtViewModel,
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

    func stopObservers() {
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
  }
#endif
