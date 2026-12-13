//
//  PerformanceSignposts.swift
//  Catbird
//
//  Performance instrumentation using os_signpost for Instruments visibility.
//  These signposts appear in Time Profiler and custom instruments templates.
//

import Foundation
import OSLog

/// Performance signposts for Instruments tracing.
/// Use these for development profiling - they appear in Time Profiler traces.
///
/// Usage:
/// ```swift
/// // Interval tracking
/// let id = PerformanceSignposts.beginCellConfiguration(postId: "abc123")
/// // ... configure cell ...
/// PerformanceSignposts.endCellConfiguration(id: id)
///
/// // Shared interval tracking
/// let interval = PerformanceSignposts.beginInterval("ComposerSubmit")
/// defer { PerformanceSignposts.endInterval("ComposerSubmit", interval) }
/// ```
enum PerformanceSignposts {
  // MARK: - Subsystem & Signposters

  private static let subsystem = "blue.catbird.performance"

  private static let intervalsSignposter = OSSignposter(subsystem: subsystem, category: "Intervals")
  private static let feedSignposter = OSSignposter(subsystem: subsystem, category: "Feed")
  private static let cellSignposter = OSSignposter(subsystem: subsystem, category: "Cell")
  private static let batchSignposter = OSSignposter(subsystem: subsystem, category: "Batch")

  // MARK: - Feed Operations

  static func beginFeedLoad(feedName: String) -> OSSignpostID {
    guard feedSignposter.isEnabled else { return .null }
    let id = feedSignposter.makeSignpostID()
    _ = feedSignposter.beginInterval("FeedLoad", id: id, "\(feedName, privacy: .public)")
    return id
  }

  static func endFeedLoad(id: OSSignpostID, postCount: Int, success: Bool) {
    guard feedSignposter.isEnabled, id != .null else { return }
    feedSignposter.endInterval(
      "FeedLoad",
      OSSignpostIntervalState.beginState(id: id),
      "posts: \(postCount, privacy: .public), success: \(success ? 1 : 0)"
    )
  }

  /// Aggregate feed work only: never include account IDs, post IDs, or content.
  static func beginFeedPreparation(itemCount: Int) -> OSSignpostID {
    guard feedSignposter.isEnabled else { return .null }
    let id = feedSignposter.makeSignpostID()
    _ = feedSignposter.beginInterval(
      "FeedPreparation",
      id: id,
      "items: \(itemCount, privacy: .public), main_thread: \(Thread.isMainThread ? 1 : 0)"
    )
    return id
  }

  static func endFeedPreparation(id: OSSignpostID, itemCount: Int) {
    guard feedSignposter.isEnabled, id != .null else { return }
    feedSignposter.endInterval(
      "FeedPreparation",
      OSSignpostIntervalState.beginState(id: id),
      "items: \(itemCount, privacy: .public), main_thread: \(Thread.isMainThread ? 1 : 0)"
    )
  }

  static func beginFeedSnapshot(itemCount: Int, reconfiguredCount: Int) -> OSSignpostID {
    guard feedSignposter.isEnabled else { return .null }
    let id = feedSignposter.makeSignpostID()
    _ = feedSignposter.beginInterval(
      "FeedSnapshot",
      id: id,
      "items: \(itemCount, privacy: .public), reconfigured: \(reconfiguredCount, privacy: .public)"
    )
    return id
  }

  /// Offset and size deltas explain layout movement separately from CPU duration.
  /// A missing anchor is represented explicitly instead of reporting a false zero.
  static func endFeedSnapshot(
    id: OSSignpostID,
    offsetDelta: Double,
    heightDelta: Double,
    anchorDeltaBeforeRestore: Double?,
    anchorDeltaAfterRestore: Double?
  ) {
    guard feedSignposter.isEnabled, id != .null else { return }
    feedSignposter.endInterval(
      "FeedSnapshot",
      OSSignpostIntervalState.beginState(id: id),
      "offset_delta: \(offsetDelta), height_delta: \(heightDelta), anchor_before_restore: \(anchorDeltaBeforeRestore ?? 0), anchor_after_restore: \(anchorDeltaAfterRestore ?? 0), has_before: \(anchorDeltaBeforeRestore == nil ? 0 : 1), has_after: \(anchorDeltaAfterRestore == nil ? 0 : 1)"
    )
  }

  // MARK: - Cell Configuration

  static func beginCellConfiguration(postId: String) -> OSSignpostID {
    guard cellSignposter.isEnabled else { return .null }
    let id = cellSignposter.makeSignpostID()
    _ = cellSignposter.beginInterval("CellConfig", id: id)
    return id
  }

  static func endCellConfiguration(id: OSSignpostID) {
    guard cellSignposter.isEnabled, id != .null else { return }
    cellSignposter.endInterval("CellConfig", OSSignpostIntervalState.beginState(id: id))
  }

  // MARK: - Batch Operations (for N+1 detection)

  /// Begin tracking a batch operation (parallel API calls)
  static func beginBatchOperation(_ operation: String, count: Int) -> OSSignpostID {
    guard batchSignposter.isEnabled else { return .null }
    let id = batchSignposter.makeSignpostID()
    _ = batchSignposter.beginInterval("BatchOperation", id: id, "\(operation, privacy: .public) count: \(count)")
    return id
  }

  /// End tracking a batch operation
  static func endBatchOperation(id: OSSignpostID, successCount: Int, failureCount: Int) {
    guard batchSignposter.isEnabled, id != .null else { return }
    batchSignposter.endInterval(
      "BatchOperation",
      OSSignpostIntervalState.beginState(id: id),
      "success: \(successCount), failed: \(failureCount)"
    )
  }
}

// MARK: - Shared Intervals Contract

extension PerformanceSignposts {
  /// Shared contract for performance intervals across features.
  /// Backed by OSSignposter(subsystem: "blue.catbird.performance", category: "Intervals").
  ///
  /// Every interval gets its own signpost ID, carried in the returned state, so intervals of
  /// the same name that overlap pair correctly: the two App Group entity buffers flush on their
  /// own queues at the same moment (EntityExport), a link-card thumbnail is prepared while a
  /// photo is (ComposerImageProcess), feed saves overlap (FeedPersist). With the signposter's
  /// default `.exclusive` ID Instruments would join one's begin to the other's end.
  nonisolated static func beginInterval(_ name: StaticString) -> OSSignpostIntervalState {
    guard intervalsSignposter.isEnabled else {
      return OSSignpostIntervalState.beginState(id: .null)
    }
    return intervalsSignposter.beginInterval(name, id: intervalsSignposter.makeSignpostID())
  }
  
  nonisolated static func endInterval(_ name: StaticString, _ state: OSSignpostIntervalState) {
    guard intervalsSignposter.isEnabled else { return }
    intervalsSignposter.endInterval(name, state)
  }
}

// MARK: - Thread Open

// ThreadOpen is a screen-open metric of the performance teardown's measurement protocol
// (L4, "How to measure"). It sits on the Intervals signposter with the other screen-open
// intervals. Each open makes its own signpost ID, so overlapping opens (stacked pushes,
// several windows) pair correctly and its events attach to the right interval.
// Payloads carry counts and flags only, never account or post IDs.

extension PerformanceSignposts {
  /// Begins when the thread screen loads its view.
  nonisolated static func beginThreadOpen() -> OSSignpostID {
    guard intervalsSignposter.isEnabled else { return .null }
    let id = intervalsSignposter.makeSignpostID()
    _ = intervalsSignposter.beginInterval("ThreadOpen", id: id)
    return id
  }

  /// Marks the tapped post being shown as the anchor before the thread response arrives.
  nonisolated static func threadOpenAnchorPrefilled(id: OSSignpostID) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.emitEvent("ThreadOpenAnchorPrefilled", id: id)
  }

  /// Marks the thread response arriving, separating network time from presentation time.
  /// `loaded` is false when the load failed.
  nonisolated static func threadOpenDataReady(id: OSSignpostID, loaded: Bool) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.emitEvent("ThreadOpenDataReady", id: id, "loaded: \(loaded ? 1 : 0)")
  }

  /// Marks one forced layout pass while the anchor is being positioned.
  nonisolated static func threadOpenLayoutPass(id: OSSignpostID) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.emitEvent("ThreadOpenLayoutPass", id: id)
  }

  /// Ends when the positioned thread, or the message saying it can't be shown, is on screen.
  nonisolated static func endThreadOpen(id: OSSignpostID, parentCount: Int, replyCount: Int, loaded: Bool) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.endInterval(
      "ThreadOpen",
      OSSignpostIntervalState.beginState(id: id),
      "outcome: visible, loaded: \(loaded ? 1 : 0), parents: \(parentCount), replies: \(replyCount)"
    )
  }

  /// Ends an open that was left before the thread was shown.
  nonisolated static func cancelThreadOpen(id: OSSignpostID) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.endInterval("ThreadOpen", OSSignpostIntervalState.beginState(id: id), "outcome: cancelled")
  }
}

// MARK: - Profile Open

// ProfileOpen and ProfilePage are screen-open metrics of the performance teardown's
// measurement protocol (L5, "How to measure"). Like ThreadOpen they sit on the Intervals
// signposter and each open or page makes its own signpost ID, so stacked profile pushes pair
// correctly. Payloads carry counts, flags, outcomes and fixed tab names only, never DIDs,
// handles or URIs.

/// How a ProfileOpen interval ended. Only `firstRow` measures the protocol's "until the first
/// post row is visible"; the others close opens that never get a row, and are reported apart.
enum ProfileOpenOutcome: String, Sendable {
  /// The first post row (or the pinned post) appeared.
  case firstRow
  /// The open post tab finished loading with nothing to show.
  case noRows
  /// The screen opened on a tab without post rows, such as Labeler Info.
  case nonPostTab
  /// The profile itself did not load, so the error screen shows.
  case failed
  /// The user left the screen before any row appeared.
  case left
}

extension PerformanceSignposts {
  /// Begins when a profile screen starts its first load.
  nonisolated static func beginProfileOpen() -> OSSignpostID {
    guard intervalsSignposter.isEnabled else { return .null }
    let id = intervalsSignposter.makeSignpostID()
    _ = intervalsSignposter.beginInterval("ProfileOpen", id: id)
    return id
  }

  /// Marks the profile header's data arriving, separating it from the first row.
  nonisolated static func profileOpenHeaderReady(id: OSSignpostID) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.emitEvent("ProfileOpenHeaderReady", id: id)
  }

  nonisolated static func endProfileOpen(id: OSSignpostID, outcome: ProfileOpenOutcome) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.endInterval(
      "ProfileOpen",
      OSSignpostIntervalState.beginState(id: id),
      "outcome: \(outcome.rawValue, privacy: .public)"
    )
  }

  /// Begins when a profile tab requests its next page. First pages belong to ProfileOpen.
  nonisolated static func beginProfilePage() -> OSSignpostID {
    guard intervalsSignposter.isEnabled else { return .null }
    let id = intervalsSignposter.makeSignpostID()
    _ = intervalsSignposter.beginInterval("ProfilePage", id: id)
    return id
  }

  /// Ends when the page's rows are applied to the view model (not when they are drawn).
  /// `tab` is a fixed tab name; `added` counts rows the page added after de-duplication.
  nonisolated static func endProfilePage(id: OSSignpostID, tab: String, added: Int, success: Bool) {
    guard intervalsSignposter.isEnabled, id != .null else { return }
    intervalsSignposter.endInterval(
      "ProfilePage",
      OSSignpostIntervalState.beginState(id: id),
      "tab: \(tab, privacy: .public), added: \(added), success: \(success ? 1 : 0)"
    )
  }
}
