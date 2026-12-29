//
//  UIKitThreadView+Docking.swift
//  Catbird
//
//  Ephemeral thread docking, cached ThreadManager + scroll-anchor restoration,
//  pull-down-to-dock gesture disambiguation, and pinned-pane helpers for `ThreadViewController`.
//

#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  extension ThreadViewController: UIGestureRecognizerDelegate {
    func configureAccessibilityAndDocking() {
      collectionView.accessibilityTraits = .none
      collectionView.shouldGroupAccessibilityChildren = true
      view.addGestureRecognizer(dockPanGesture)
    }

    /// Rebinds the navigation path when this controller transitions into or out of a pinned detail column.
    func updateNavigationPath(_ newPath: Binding<CatbirdNavigationPath>) {
      self.path = newPath
      guard isViewLoaded else { return }
      var snapshot = dataSource.snapshot()
      let items = snapshot.itemIdentifiers
      if !items.isEmpty {
        snapshot.reconfigureItems(items)
        applySnapshot(snapshot)
      }
    }

    /// Author handle for the current thread anchor, used for docked pill and collapsed pinned pane labels.
    var currentAnchorAuthorHandle: String {
      mainPost?.author.handle.description
        ?? threadManager?.dockedAnchorAuthorHandle
        ?? ""
    }

    /// Captures the live `ThreadManager` and scroll anchor into `sceneContext.dockedThreadState`
    /// when a pinned detail pane collapses below 800pt so the user can return in 1 tap.
    func dockAsCollapsedPinnedFallback(sourceTabIndex: Int) {
      guard !sceneContext.dockedThreadState.isDocked else { return }
      let scrollState = captureCurrentDockedScrollState()
      sceneContext.dockedThreadState.dock(
        postURI: postURI,
        visibilityContext: visibilityContext,
        authorHandle: currentAnchorAuthorHandle,
        sourceTabIndex: sourceTabIndex,
        threadManager: threadManager,
        scrollState: scrollState,
        isFromCollapsedPinnedPane: true
      )
    }

    func buildDockThreadMenu() -> UIMenu {
      let dockAction = UIAction(
        title: String(
          localized: "Dock Thread",
          comment: "Thread options menu item to minimize the thread into the floating docked pill."
        ),
        image: UIImage(systemName: "arrow.down.right.and.arrow.up.left")
      ) { [weak self] _ in
        self?.dockCurrentThread()
      }
      return UIMenu(options: .displayInline, children: [dockAction])
    }

    @discardableResult
    func tryRestoreDockedThreadIfAvailable() -> Bool {
      guard
        let restored = sceneContext.dockedThreadState.consumeRestorePayload(
          for: postURI,
          visibilityContext: visibilityContext
        ),
        let cachedManager = restored.threadManager,
        cachedManager.hasReusableThreadData
      else {
        return false
      }
      restoreFromDockedEntry(restored, manager: cachedManager)
      return true
    }

    func dockCurrentThread() {
      let scrollState = captureCurrentDockedScrollState()
      sceneContext.dockedThreadState.dock(
        postURI: postURI,
        visibilityContext: visibilityContext,
        authorHandle: currentAnchorAuthorHandle,
        sourceTabIndex: sceneContext.navigationManager.currentTabIndex,
        threadManager: threadManager,
        scrollState: scrollState,
        isFromCollapsedPinnedPane: false
      )
      PlatformHaptics.light()
      if let nav = navigationController, nav.viewControllers.count > 1 {
        nav.popViewController(animated: true)
      } else if !path.wrappedValue.isEmpty {
        var updated = path.wrappedValue
        updated.removeLast()
        path.wrappedValue = updated
      }
    }

    private func captureCurrentDockedScrollState() -> DockedThreadScrollState {
      let preciseAnchor = isViewLoaded ? captureThreadPreciseAnchor(from: collectionView) : nil
      let offsetY = isViewLoaded ? collectionView.contentOffset.y : 0
      return DockedThreadScrollState(
        preciseAnchor: preciseAnchor,
        fallbackContentOffsetY: offsetY,
        collapsedBranchIDs: collapsedBranchIDs,
        hasLoadedHiddenReplies: hasLoadedHiddenReplies,
        isAutomatedFunnelRepliesExpanded: isAutomatedFunnelRepliesExpanded,
        hasReachedTopOfThread: hasReachedTopOfThread
      )
    }

    private func restoreFromDockedEntry(_ entry: DockedThreadEntry, manager: ThreadManager) {
      threadManager = manager
      collapsedBranchIDs = entry.scrollState.collapsedBranchIDs
      hasLoadedHiddenReplies = entry.scrollState.hasLoadedHiddenReplies
      isAutomatedFunnelRepliesExpanded = entry.scrollState.isAutomatedFunnelRepliesExpanded
      hasReachedTopOfThread =
        entry.scrollState.hasReachedTopOfThread
        || (manager.threadData.map { Self.isTopOfThreadLoaded(in: $0.thread) } ?? false)
      hasOtherReplies = manager.threadData?.hasOtherReplies ?? false

      processThreadData()
      updateDataSnapshot()
      updateUnavailableState()
      isLoading = false
      hasScrolledToMainPost = true

      applyDockedScrollPosition(entry.scrollState)
      revealContent()

      DispatchQueue.main.async { [weak self] in
        guard let self, !self.isTornDown else { return }
        self.applyDockedScrollPosition(entry.scrollState)
      }
    }

    private func applyDockedScrollPosition(_ scrollState: DockedThreadScrollState) {
      guard isViewLoaded else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }

      collectionView.layoutIfNeeded()
      if let anchor = scrollState.preciseAnchor,
        let target = calculateThreadTargetOffset(for: anchor, in: collectionView)
      {
        collectionView.setContentOffset(target, animated: false)
        return
      }
      let safeTop = collectionView.adjustedContentInset.top
      let minOffset = -safeTop
      let maxOffset = max(
        minOffset,
        collectionView.contentSize.height - collectionView.bounds.height + collectionView.adjustedContentInset.bottom
      )
      let clampedY = max(minOffset, min(scrollState.fallbackContentOffsetY, maxOffset))
      collectionView.setContentOffset(CGPoint(x: 0, y: clampedY), animated: false)
    }

    // MARK: - Pull-Down-to-Dock Gesture Disambiguation

    @objc func handleDockPanGesture(_ recognizer: UIPanGestureRecognizer) {
      guard recognizer.state == .ended else { return }
      let translation = recognizer.translation(in: view)
      let velocity = recognizer.velocity(in: view)
      let topRestY = -collectionView.adjustedContentInset.top
      let isNearTop = collectionView.contentOffset.y <= topRestY + Space.sm
      guard isNearTop,
        ThreadDockGesturePolicy.shouldCommitDock(pullDistance: translation.y, velocityY: velocity.y)
      else {
        return
      }
      if refreshControl.isRefreshing {
        refreshControl.endRefreshing()
      }
      dockCurrentThread()
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard gestureRecognizer === dockPanGesture else { return true }
      let location = dockPanGesture.location(in: view)
      let velocity = dockPanGesture.velocity(in: view)
      let topRestY = -collectionView.adjustedContentInset.top
      let isAtTop = collectionView.contentOffset.y <= topRestY + Space.sm
      let interactivePopState = navigationController?.interactivePopGestureRecognizer?.state
      let isInteractivePopActive =
        interactivePopState == .began || interactivePopState == .changed
      return ThreadDockGesturePolicy.shouldBeginVerticalDockPan(
        ThreadDockPanSample(
          locationX: location.x,
          containerWidth: view.bounds.width,
          isRTL: view.effectiveUserInterfaceLayoutDirection == .rightToLeft,
          velocity: velocity,
          isAtTopOfScrollView: isAtTop,
          isInteractivePopActive: isInteractivePopActive
        )
      )
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      guard gestureRecognizer === dockPanGesture else { return false }
      return otherGestureRecognizer === navigationController?.interactivePopGestureRecognizer
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      guard gestureRecognizer === dockPanGesture else { return false }
      return otherGestureRecognizer === collectionView.panGestureRecognizer
    }
  }
#endif
