#if os(iOS)
  import UIKit

  /// Opt-in aggregate counters used by controlled feed update measurements.
  struct FeedCollectionUpdateDiagnostics {
    var updateRequests = 0
    var snapshotConstructions = 0
    var snapshotApplications = 0
    var skippedSnapshots = 0
    var postConfigurations = 0
    var trendingConfigurations = 0
    var reconfiguredItems = 0
  }

  /// UIKit snapshot application is asynchronous and does not stop when its
  /// caller is cancelled. Drain publications behind one apply, using the newest
  /// state for the next pass instead of overlapping collection mutations.
  @MainActor
  final class FeedSnapshotUpdateScheduler {
    private var task: Task<Void, Never>?
    private var needsUpdate = false
    private(set) var requestCount = 0
    var isRunning: Bool { task != nil }

    func perform(_ apply: @escaping @MainActor () async -> Void) async {
      requestCount += 1
      needsUpdate = true
      if let task {
        await task.value
        return
      }
      let task = Task { @MainActor in
        defer { self.task = nil }
        while self.needsUpdate && !Task.isCancelled {
          self.needsUpdate = false
          await apply()
        }
      }
      self.task = task
      await task.value
    }

    /// Discard queued publications. UIKit still owns the in-flight apply; a
    /// request arriving afterward must be allowed to drain behind its completion.
    func cancel() {
      needsUpdate = false
    }
  }

  /// When an automatic prepend moves the list off the top, a large navigation
  /// title can shrink one layout later. UIKit changes the inset, while a hosted
  /// feed can move the whole collection. Measure both in window coordinates.
  @MainActor
  struct FeedTitleCollapseAnchor {
    private let post: FeedViewportAnchor
    private let initialTop: CGFloat
    private let width: CGFloat
    private let windowID: ObjectIdentifier

    init?(_ post: FeedViewportAnchor, in collection: UICollectionView) {
      guard let window = collection.window else { return nil }
      self.post = post
      initialTop = Self.visibleTop(in: collection, window: window)
      width = collection.bounds.width
      windowID = ObjectIdentifier(window)
    }

    private static func visibleTop(in collection: UICollectionView, window: UIWindow) -> CGFloat {
      collection.convert(collection.bounds, to: window).minY + collection.adjustedContentInset.top
    }

    func afterCollapse(in collection: UICollectionView) -> FeedViewportAnchor? {
      guard let window = collection.window, windowID == ObjectIdentifier(window),
        abs(width - collection.bounds.width) <= 0.5
      else { return nil }
      let shift = initialTop - Self.visibleTop(in: collection, window: window)
      guard shift > 0.5 else { return nil }
      return FeedViewportAnchor(postID: post.postID, viewportY: post.viewportY + shift, isAtTop: false)
    }

    func restoreIfStillAtTop(
      _ adjusted: FeedViewportAnchor, in collection: UICollectionView, postIDAt: (IndexPath) -> String?
    ) {
      guard let path = collection.indexPathsForVisibleItems.first(where: { postIDAt($0) == post.postID }),
        let row = collection.layoutAttributesForItem(at: path)
      else { return }
      let viewportY = row.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top
      guard abs(viewportY - post.viewportY) <= 1 else { return }
      adjusted.restore(in: collection, indexPath: path)
    }
  }

  /// Finger contact can hold a refresh before the user moves far enough to start
  /// dragging. Observe release or cancellation without recognizing a gesture, delaying
  /// touches, or competing with a row's tap, long press or pan.
  final class FeedTouchEndObserver: UIGestureRecognizer {
    private let released: @MainActor () -> Void

    init(released: @escaping @MainActor () -> Void) {
      self.released = released
      super.init(target: nil, action: nil)
      cancelsTouchesInView = false
      delaysTouchesEnded = false
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      finishTouches(ending: touches.count, tracked: numberOfTouches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
      finishTouches(ending: touches.count, tracked: numberOfTouches)
    }

    func finishTouches(ending: Int, tracked: Int) {
      guard tracked <= ending else { return }
      state = .failed
      released()
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  }

  /// Presentation state for one collection update. The model remains the only source
  /// of pending posts, so changes to existing rows and removals still take effect.
  @MainActor
  struct FeedSnapshotPosts {
    private(set) var posts: [CachedFeedViewPost]
    private(set) var byID: [String: CachedFeedViewPost] = [:]
    private(set) var signatures: [String: FeedPostContentSignature] = [:]
    private(set) var changedIDs: Set<String> = []
    enum DeferredPosts { case none, changes, replacement }

    private(set) var deferredPosts: DeferredPosts = .none

    init(
      _ source: [CachedFeedViewPost],
      previous: [String: FeedPostContentSignature],
      invalidated: Set<String>,
      preservingOrderOf displayed: [String]?
    ) {
      posts = source
      byID.reserveCapacity(source.count)
      signatures.reserveCapacity(source.count)
      // Anything after the last surviving row is ordinary pagination.
      let lastRetained = displayed.flatMap { _ in
        source.lastIndex { previous.keys.contains($0.id) }
      }
      // A completely new page has no common row to align. Leave the collection alone
      // until release. Empty results and visibility changes must still remove posts.
      if let displayed, !displayed.isEmpty, !source.isEmpty, lastRetained == nil, invalidated.isEmpty {
        deferredPosts = .replacement
        return
      }
      var orderChanged = false
      for (index, post) in source.enumerated() {
        let id = post.id
        let existing = previous[id]
        if let displayed, let lastRetained, index <= lastRetained {
          if index >= displayed.count || displayed[index] != id { orderChanged = true }
          guard existing != nil else { continue }
        }
        guard byID[id] == nil else { continue }
        byID[id] = post
        if !invalidated.contains(id), let existing, existing.matches(post) {
          signatures[id] = existing
        } else {
          signatures[id] = FeedPostContentSignature(post)
          changedIDs.insert(id)
        }
      }

      // A refreshed page can also move a post that was already on screen. Keep
      // survivors in display order until the gesture ends, even for an overlap.
      if orderChanged, let displayed, let lastRetained {
        let retained = displayed.compactMap { byID[$0] }
        if !source[...lastRetained].elementsEqual(retained, by: { $0 === $1 }) {
          posts = retained + source[(lastRetained + 1)...]
          deferredPosts = .changes
        }
      }
    }
  }
#endif
