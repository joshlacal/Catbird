import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// Transient presentation state for one account/feed in one scene. The scene's
/// store retains it across controller recreation without sharing another window's
/// reading position or scroll commands.
@MainActor
final class FeedViewportState {
  struct ScrollAnchor: Codable {
    let postID: String
    let offsetFromTop: CGFloat
    let timestamp: Date
    let capturedTopInset: CGFloat
    let isAtTop: Bool

    init(postID: String, offsetFromTop: CGFloat, timestamp: Date,
      capturedTopInset: CGFloat = 0, isAtTop: Bool = false) {
      self.postID = postID
      self.offsetFromTop = offsetFromTop
      self.timestamp = timestamp
      self.capturedTopInset = capturedTopInset
      self.isAtTop = isAtTop
    }

    #if os(iOS)
    @MainActor var viewportAnchor: FeedViewportAnchor {
      FeedViewportAnchor(postID: postID,
        viewportY: -offsetFromTop - capturedTopInset, isAtTop: isAtTop)
    }
    #endif

    var isStale: Bool {
      Date().timeIntervalSince(timestamp) > FeedConstants.maxScrollAnchorAge
    }
  }

  private let readingPosition: FeedReadingPosition?
  var keepsPlace: Bool { readingPosition?.isEnabled == true }

  init(readingPosition: FeedReadingPosition? = nil) {
    self.readingPosition = readingPosition
  }

  private var scrollAnchor: ScrollAnchor?
  private var scrollToTopHandler: (ownerID: UUID, action: @MainActor () -> Void)?

  #if os(iOS)
    var restorationAnchor: FeedViewportAnchor? {
      guard let anchor = getScrollAnchor()?.viewportAnchor else { return nil }
      // The former first post may now have newer rows above it.
      return keepsPlace && anchor.isAtTop ? anchor.pinnedToPost : anchor
    }

  func captureScrollAnchor(from collectionView: UICollectionView,
    postIDAt: (IndexPath) -> String?) {
    guard let anchor = FeedViewportAnchor.capture(in: collectionView, postIDAt: postIDAt) else {
      if collectionView.contentOffset.y + collectionView.adjustedContentInset.top <= 1 {
        scrollAnchor = nil
      }
      return
    }
    let topInset = collectionView.adjustedContentInset.top
      setScrollAnchor(
        ScrollAnchor(
          postID: anchor.postID,
          offsetFromTop: -anchor.viewportY - topInset,
          timestamp: Date(),
          capturedTopInset: topInset,
          isAtTop: anchor.isAtTop
        )
      )
  }
  #endif

  func setScrollAnchor(_ anchor: ScrollAnchor) {
    scrollAnchor = anchor
    readingPosition?.save(anchor)
  }

  func getScrollAnchor() -> ScrollAnchor? {
    if let saved = readingPosition?.load() { return saved }
    guard let anchor = scrollAnchor, !anchor.isStale else {
      scrollAnchor = nil
      return nil
    }
    return anchor
  }

  func clearScrollAnchor() {
    readingPosition?.save(nil)
    scrollAnchor = nil
  }

  func registerScrollToTopHandler(ownerID: UUID, handler: @escaping @MainActor () -> Void) {
    scrollToTopHandler = (ownerID, handler)
  }

  /// Controller replacement may attach its handler before the old controller is
  /// dismantled. Only the current registration's owner can remove that handler.
  func unregisterScrollToTopHandler(ownerID: UUID) {
    guard scrollToTopHandler?.ownerID == ownerID else { return }
    scrollToTopHandler = nil
  }

  func scrollToTop() {
    scrollToTopHandler?.action()
  }
}

#if os(iOS)
  /// Observation only. The shell must never create a feed or change the active feed to read a badge.
  @MainActor @Observable
  final class FollowingHomeBadge {
    weak var manager: FeedStateManager?

    func isVisible(for account: AppState) -> Bool {
      guard let manager, manager.appState === account, !manager.isCleanedUp,
        manager.currentFeedType == .timeline, manager.insertedPostsAreVisible,
        manager.hasNewPosts, manager.newPostsCount > 0
      else { return false }
      return manager.usesFollowingV2
    }
  }
#endif

/// Owned by a scene context; intentionally has no process-wide shared instance.
/// Separate key components avoid collisions between account and feed identifiers.
@MainActor
final class FeedViewportStore {
  #if os(iOS)
    let followingBadge = FollowingHomeBadge()
  #endif

  private struct Key: Hashable {
    let accountDID: String
    let feedIdentifier: String
  }

  private var states: [Key: FeedViewportState] = [:]
  private let sceneID: UUID?

  init(sceneID: UUID? = nil) {
    self.sceneID = sceneID
  }

  func state(accountDID: String, feedType: FetchType) -> FeedViewportState {
    state(
      accountDID: accountDID, feedIdentifier: feedType.identifier,
      supportsReadingPosition: feedType.supportsReadingPosition)
  }

  func state(accountDID: String, feedIdentifier: String, supportsReadingPosition: Bool = false) -> FeedViewportState {
    let key = Key(accountDID: accountDID, feedIdentifier: feedIdentifier)
    if let existing = states[key] { return existing }
    var position: FeedReadingPosition?
    #if os(iOS)
      if let sceneID, supportsReadingPosition {
        // A single-window phone can resume even after the OS discards its scene.
        position = FeedReadingPosition(
          account: accountDID,
          window: UIDevice.current.userInterfaceIdiom == .phone ? nil : sceneID, feed: feedIdentifier)
      }
    #endif
    let state = FeedViewportState(readingPosition: position)
    states[key] = state
    return state
  }
}
