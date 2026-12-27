#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - PostList Synchronization, Overlay & Layout

  extension ProfileViewController {
    private struct ProfileTabListSlice {
      let entries: [PostListEntry]
      let hasMore: Bool
      let listIsEmpty: Bool
    }

    func syncPostListFromViewModel() {
      guard let builtViewModel = self.viewModelSlot.builtViewModel, let profile = builtViewModel.profile else {
        self.postListController.apply(entries: [], hasMore: false, isLoadingMore: false, footerState: .hidden)
        return
      }

      let scope = "\(self.appState.userDID):\(profile.did.didString())"
      let key = "\(scope):\(builtViewModel.selectedProfileTab.rawValue)"
      self.postListController.updateScrollPosition(
        key: key, scope: scope, requestID: self.scrollToTopRequestID,
        pinnedHeaderRequestID: self.scrollToPinnedHeaderRequestID
      )

      let resolvedBinding = self.effectiveNavigationBinding()
      let header = self.makeHeaderSlotView(profile: profile, viewModel: builtViewModel, navigationPath: resolvedBinding)
      let pinned = AnyView(
        ProfileTabPickerSlotView(
          viewModel: builtViewModel,
          bridgeState: self.bridgeState,
          navigationPath: resolvedBinding
        )
      )
      let empty = AnyView(
        ProfileEmptySlotView(
          viewModel: builtViewModel,
          bridgeState: self.bridgeState,
          navigationPath: resolvedBinding
        )
      )

      let slice = self.makeTabListSlice(for: builtViewModel)
      let isLoadingMore = builtViewModel.isLoadingMore(for: builtViewModel.selectedProfileTab)
      let footerState = ProfilePostsTabLoading.footerState(
        hasMore: slice.hasMore,
        isLoadingMore: isLoadingMore,
        listIsEmpty: slice.listIsEmpty
      )

      self.postListController.apply(
        entries: slice.entries,
        headerView: header,
        pinnedHeaderView: pinned,
        emptyView: empty,
        hasMore: slice.hasMore,
        isLoadingMore: isLoadingMore,
        footerState: footerState
      )
    }

    private func makeHeaderSlotView(
      profile: AppBskyActorDefs.ProfileViewDetailed,
      viewModel: ProfileViewModel,
      navigationPath: Binding<CatbirdNavigationPath>
    ) -> AnyView {
      AnyView(
        ProfileHeaderSlotView(
          profile: profile,
          viewModel: viewModel,
          appState: self.appState,
          bridgeState: self.bridgeState,
          headerGeometry: self.headerGeometry,
          navigationPath: navigationPath,
          onEditProfile: { [weak self] in self?.presentEditProfile() },
          onRequestUnblock: { [weak self] in self?.presentUnblockConfirmation() },
          onShowAllSuggestedFollows: { [weak self] in self?.presentAllSuggestedFollows() },
          onSelectPostsTab: { [weak self] in self?.selectPostsTabAndScrollToFeedHeader() }
        )
      )
    }

    func selectPostsTabAndScrollToFeedHeader() {
      guard self.viewModel.selectedProfileTab != .posts else {
        self.postListController.scrollToPinnedHeader(animated: !UIAccessibility.isReduceMotionEnabled)
        return
      }
      // Apply the explicit pin with the Posts snapshot so tab restoration cannot undo it.
      self.scrollToPinnedHeaderRequestID += 1
      self.viewModel.selectedProfileTab = .posts
      self.syncPostListFromViewModel()
    }

    private func makeTabListSlice(for builtViewModel: ProfileViewModel) -> ProfileTabListSlice {
      switch builtViewModel.selectedProfileTab {
      case .posts:
        let shouldShow =
          self.bridgeState.hasAttemptedLoadPosts
          && !(builtViewModel.isLoading && builtViewModel.boxedPosts.isEmpty)
        return ProfileTabListSlice(
          entries: shouldShow ? builtViewModel.displayPosts.map { .feedPost($0) } : [],
          hasMore: builtViewModel.hasMorePosts,
          listIsEmpty: builtViewModel.boxedPosts.isEmpty && builtViewModel.pinnedPost == nil
        )
      case .replies:
        let shouldShow =
          self.bridgeState.hasAttemptedLoadReplies
          && !(builtViewModel.isLoading && builtViewModel.boxedReplies.isEmpty)
        return ProfileTabListSlice(
          entries: shouldShow ? builtViewModel.boxedReplies.map { .feedPost($0) } : [],
          hasMore: builtViewModel.hasMoreReplies,
          listIsEmpty: builtViewModel.boxedReplies.isEmpty
        )
      case .media:
        let shouldShow =
          self.bridgeState.hasAttemptedLoadMedia
          && !(builtViewModel.isLoading && builtViewModel.boxedPostsWithMedia.isEmpty)
        return ProfileTabListSlice(
          entries: shouldShow ? builtViewModel.boxedPostsWithMedia.map { .feedPost($0) } : [],
          hasMore: builtViewModel.hasMoreMedia,
          listIsEmpty: builtViewModel.boxedPostsWithMedia.isEmpty
        )
      default:
        return ProfileTabListSlice(entries: [], hasMore: false, listIsEmpty: true)
      }
    }

    func reconcileOverlayState() {
      let builtViewModel = self.viewModelSlot.builtViewModel
      if builtViewModel?.profile != nil {
        self.removeStateOverlay()
        return
      }

      let overlayView: AnyView
      if !self.hasAttemptedLoad || (builtViewModel?.isLoading == true && builtViewModel?.profile == nil) {
        overlayView = AnyView(ProfileLoadingStateView())
      } else {
        let error = builtViewModel?.error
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

    // MARK: - Layout & Navigation Binding

    func updateContentMaxWidth() {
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

    func updateFABVisibility() {
      guard let fabHost = self.fabHostView else { return }
      let split = self.catbirdAdaptiveSplitController
      let hasCompactPushedItems =
        !(split?.isSplitActive ?? false) && !(split?.currentRoutes.isEmpty ?? true)
      let shouldHide = hasCompactPushedItems || !self.appState.ageAccess.allows(.generalContent)
      if fabHost.isHidden != shouldHide {
        fabHost.isHidden = shouldHide
      }
    }

    func effectiveNavigationBinding() -> Binding<CatbirdNavigationPath> {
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

    func makeInlineTitleLabel() -> UILabel {
      let label = UILabel()
      label.lineBreakMode = .byTruncatingTail
      label.alpha = 0
      label.isAccessibilityElement = false
      self.updateInlineTitleTypography(on: label)
      return label
    }

    func updateInlineTitleTypography(on label: UILabel? = nil) {
      guard let target = label ?? self.inlineTitleLabel else { return }
      target.font = NavigationFontConfig.createTitleFont(fontManager: self.appState.fontManager)
      target.textColor = UIColor(self.shellEnvironment.catbirdTheme.text(.primary))
      target.adjustsFontForContentSizeCategory = self.appState.fontManager.dynamicTypeEnabled
      target.sizeToFit()
    }

    var resolvedInlineTitle: String? {
      guard let profile = self.loadedProfile else { return nil }
      return profile.displayName.flatMap {
        $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
      } ?? profile.handle.description
    }

    func updateInlineTitleView(animated: Bool) {
      if let label = self.inlineTitleLabel {
        label.text = self.resolvedInlineTitle
        let targetAlpha: CGFloat = self.isHeaderScrolledPast && self.loadedProfile != nil ? 1 : 0
        label.isAccessibilityElement = targetAlpha > 0.5
        if abs(label.alpha - targetAlpha) > 0.01 {
          CatbirdUIMotion.animate(.instant, animated: animated) {
            label.alpha = targetAlpha
          }
        }
      }
      self.onNavigationChromeChange?(self)
    }
  }
#endif
