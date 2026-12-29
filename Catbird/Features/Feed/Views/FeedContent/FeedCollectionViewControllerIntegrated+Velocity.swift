//
//  FeedCollectionViewControllerIntegrated+Velocity.swift
//  Catbird
//

#if os(iOS)
  import Petrel
  import UIKit

  typealias FeedCollectionSection = FeedCollectionViewControllerIntegrated.Section
  typealias FeedCollectionItem = FeedCollectionViewControllerIntegrated.Item

  // MARK: - Velocity State Holder

  @MainActor
  final class FeedCollectionVelocityState {
    var pendingSwapAnchor: FeedSwapScrollAnchor?
    var touchPrefetchController: FeedTouchPrefetchController?
    var touchPrefetchRecognizer: FeedTouchPrefetchGestureRecognizer?
  }

  // MARK: - Touch Prefetch & Frame-1 Feed Swap Restoration

  extension FeedCollectionViewControllerIntegrated {
    func installTouchPrefetchObserver() {
      let controller = FeedTouchPrefetchController(
        isScrollActive: { [weak self] in
          guard let self, let collectionView = self.collectionView else { return true }
          return self.isUserScrolling || collectionView.isDragging || collectionView.isDecelerating
        },
        isContextMenuActive: { [weak self] in
          guard let collectionView = self?.collectionView else { return false }
          return FeedTouchPrefetchHitFilter.hasActiveContextMenuOrLongPress(on: collectionView)
        },
        onTriggerPrefetch: { [weak self] uri in
          guard let self else { return }
          ThreadManager.prefetchThread(uri: uri, appState: self.stateManager.appState)
        }
      )
      let recognizer = FeedTouchPrefetchGestureRecognizer(controller: controller) { [weak self] location, _, event in
        self?.resolveTouchPrefetchURI(at: location, event: event)
      }
      velocity.touchPrefetchController = controller
      velocity.touchPrefetchRecognizer = recognizer
      collectionView.addGestureRecognizer(recognizer)
    }

    private func resolveTouchPrefetchURI(at location: CGPoint, event: UIEvent) -> ATProtocolURI? {
      guard let collectionView,
        !collectionView.isDragging,
        !collectionView.isDecelerating,
        let indexPath = collectionView.indexPathForItem(at: location),
        let cell = collectionView.cellForItem(at: indexPath)
      else {
        return nil
      }

      if let nativeCell = cell as? NativeFeedPostCell {
        let localPoint = collectionView.convert(location, to: nativeCell.contentView)
        return nativeCell.tapTargetPost(at: localPoint)?.uri
      }

      if let hostedCell = cell as? FeedPostCollectionViewCell,
        let postID = hostedCell.postID,
        let cachedPost = postsByID[postID]
      {
        let localPoint = collectionView.convert(location, to: hostedCell.contentView)
        let hitView = hostedCell.contentView.hitTest(localPoint, with: event)
        let isExcluded = FeedTouchPrefetchHitFilter.isExcludedInteractiveSubcontrol(
          hitView: hitView,
          within: hostedCell.contentView
        )
        return isExcluded ? nil : cachedPost.uri
      }

      return nil
    }

    /// Captures the topmost visible post URI and exact safe-area pixel offset prior to an A↔B
    /// feed swap and persists it in `FeedStateStore` alongside the scene's viewport anchor.
    @discardableResult
    func captureSwapAnchorForCurrentFeed() -> FeedSwapScrollAnchor? {
      guard !scrollRestoration.isPending, let collectionView else { return nil }
      captureCurrentScrollPosition()
      let anchor = FeedSwapScrollAnchor.capture(in: collectionView) { [weak self] indexPath in
        guard let self, let id = self.postIDAt(indexPath) else { return nil }
        return (postID: id, itemURI: self.postsByID[id]?.postURIString ?? id)
      }
      if let anchor {
        FeedStateStore.shared.storeSwapAnchor(
          anchor,
          for: stateManager.currentFeedType,
          accountDID: stateManager.appState.userDID
        )
      }
      return anchor
    }

    func prepareIncomingSwapAnchor(
      for newStateManager: FeedStateManager,
      viewportState: FeedViewportState,
      feedTypeChanged: Bool
    ) {
      let incoming: FeedSwapScrollAnchor? =
        feedTypeChanged
        ? FeedStateStore.shared.consumeSwapAnchor(
          for: newStateManager.currentFeedType,
          accountDID: newStateManager.appState.userDID
        )
        : nil
      velocity.pendingSwapAnchor = incoming
      scrollRestoration.reset(to: incoming?.viewportAnchor ?? viewportState.restorationAnchor)
    }

    /// Restores a pending A↔B swap anchor synchronously inside `UIView.performWithoutAnimation`,
    /// returning `true` when handled (or deferred while loading) and `false` to fall through.
    func restorePendingSwapAnchorIfReady(
      in collectionView: UICollectionView,
      postItems: [(String, FeedCollectionItem)],
      appliedGeneration: Int
    ) -> Bool {
      guard let swapAnchor = velocity.pendingSwapAnchor,
        appliedGeneration == scrollRestoration.generation
      else {
        return false
      }
      if collectionView.isTracking || collectionView.isDragging || collectionView.isDecelerating {
        velocity.pendingSwapAnchor = nil
        scrollRestoration.cancel()
        return true
      }
      guard collectionView.window != nil, collectionView.bounds.height > 0, !postItems.isEmpty else {
        return true
      }
      if swapAnchor.isAtTop {
        velocity.pendingSwapAnchor = nil
        scrollRestoration.cancel()
        UIView.performWithoutAnimation {
          collectionView.contentOffset.y = -collectionView.adjustedContentInset.top
        }
        return true
      }
      let matched =
        postItems.first(where: { postsByID[$0.0]?.postURIString == swapAnchor.topVisibleItemURI })
        ?? postItems.first(where: { $0.0 == swapAnchor.postID })
      if let matched, let indexPath = dataSource.indexPath(for: matched.1) {
        velocity.pendingSwapAnchor = nil
        scrollRestoration.cancel()
        swapAnchor.restore(in: collectionView, indexPath: indexPath)
        return true
      }
      if stateManager.isLoading {
        return true
      }
      velocity.pendingSwapAnchor = nil
      return false
    }

    /// Applies a full reload snapshot and restores any pending scroll anchor synchronously inside
    /// a single `UIView.performWithoutAnimation` transaction so the first displayed frame never jumps.
    func applyReloadSnapshotWithFrame1Restore(
      _ snapshot: NSDiffableDataSourceSnapshot<FeedCollectionSection, FeedCollectionItem>,
      signatures: [String: FeedPostContentSignature],
      trending: TrendingFeedContent,
      footer: FeedPaginationFooterState,
      generation: Int
    ) async {
      guard let dataSource, let collectionView else { return }
      await withCheckedContinuation { continuation in
        UIView.performWithoutAnimation {
          dataSource.applySnapshotUsingReloadData(snapshot) {
            continuation.resume()
          }
          appliedPostSignatures = signatures
          appliedTrendingContent = trending
          appliedFooterState = footer
          appliedSnapshotGeneration = generation
          collectionView.layoutIfNeeded()
          restoreScrollPositionIfReady()
        }
      }
    }

    /// Synchronously reloads a warm retained feed and restores its anchor inside a single
    /// `UIView.performWithoutAnimation` transaction before the next CoreAnimation commit.
    func applyWarmFeedSwitchSynchronously() -> Bool {
      guard !isAppInBackground,
        !updateScheduler.isRunning,
        let dataSource,
        let collectionView,
        !stateManager.posts.isEmpty
      else {
        return false
      }

      let manager = stateManager
      let captured = FeedSnapshotPosts(
        manager.posts,
        previous: [:],
        invalidated: manager.consumeSmartFilterChangedPostIDs(),
        preservingOrderOf: nil
      )
      guard captured.deferredPosts != .replacement, !captured.posts.isEmpty else {
        return false
      }

      let items = buildWarmSwitchItems(for: captured, manager: manager, in: collectionView)
      var snapshot = NSDiffableDataSourceSnapshot<FeedCollectionSection, FeedCollectionItem>()
      snapshot.appendSections([.main])
      snapshot.appendItems(items, toSection: .main)

      shouldReloadDataOnce = false
      shouldReconfigureAllOnce = false
      updateDiagnostics?.snapshotConstructions += 1
      updateDiagnostics?.snapshotApplications += 1

      let generation = feedGeneration
      let capturedTrending = trendingContent
      let capturedFooter = currentFooterState
      UIView.performWithoutAnimation {
        dataSource.applySnapshotUsingReloadData(snapshot, completion: nil)
        appliedPostSignatures = captured.signatures
        appliedTrendingContent = capturedTrending
        appliedFooterState = capturedFooter
        appliedSnapshotGeneration = generation
        collectionView.layoutIfNeeded()
        restoreScrollPositionIfReady()
      }

      finishWarmSwitchPostCommit(firstPostID: captured.posts.first?.id)
      return true
    }

    private func buildWarmSwitchItems(
      for captured: FeedSnapshotPosts,
      manager: FeedStateManager,
      in collectionView: UICollectionView
    ) -> [FeedCollectionItem] {
      nativeRows.update(
        appState: manager.appState,
        sceneContext: sceneContext,
        feedInteractionTarget: manager.feedInteractionTarget
      )
      nativeRows.beginSnapshot(
        posts: captured.byID,
        signatures: captured.signatures,
        traits: collectionView.traitCollection
      )
      postsByID = captured.byID
      postIndicesByID = Dictionary(
        captured.posts.enumerated().map { ($1.id, $0) },
        uniquingKeysWith: { first, _ in first }
      )
      postIDsInOrder = captured.posts.map(\.id)
      nativeRows.didApplySnapshot()
      prepareNativeRows(near: captured.posts)

      let accountID = manager.appState.userDID
      let feedID = manager.currentFeedType.identifier
      var items: [FeedCollectionItem] = []
      items.reserveCapacity(captured.posts.count + 4)
      if FeedDiscoveryHeaderVisibility.shouldShowHeader(
        headerIsPresent: headerView != nil,
        postCount: captured.posts.count
      ) {
        items.append(.header)
      }
      appendWarmSwitchLiveEventIfNeeded(feedID: feedID, manager: manager, into: &items)
      for (index, post) in captured.posts.enumerated() {
        if !trendingContent.isEmpty && captured.posts.count >= 7 && index == 6 {
          items.append(.trendingInterstitial)
        }
        items.append(.post(account: accountID, feed: feedID, id: post.id))
      }
      items.append(.footer)
      return items
    }

    private func appendWarmSwitchLiveEventIfNeeded(
      feedID: String,
      manager: FeedStateManager,
      into items: inout [FeedCollectionItem]
    ) {
      guard feedID.contains("whats-hot") || feedID.contains("discover") else { return }
      if let undo = manager.appState.liveEventService.pendingUndo {
        items.append(.liveEvent(id: "undo:\(undo.id.uuidString)"))
      } else if let liveEvent = manager.appState.liveEventService.activeEvents.first {
        items.append(.liveEvent(id: liveEvent.id))
      }
    }

    private func finishWarmSwitchPostCommit(firstPostID: String?) {
      if let state = firstFeedContentSignpostState {
        PerformanceSignposts.endInterval("FirstFeedContent", state)
        firstFeedContentSignpostState = nil
      }
      settledHeadID = firstPostID
      updateBackgroundState()
      scheduleFirstUsePreparation()
    }

    @objc(collectionView:willDisplayContextMenuWithConfiguration:animator:)
    func collectionView(
      _ collectionView: UICollectionView,
      willDisplayContextMenu configuration: UIContextMenuConfiguration,
      animator: (any UIContextMenuInteractionAnimating)?
    ) {
      velocity.touchPrefetchController?.contextMenuDidActivate()
    }
  }
#endif
