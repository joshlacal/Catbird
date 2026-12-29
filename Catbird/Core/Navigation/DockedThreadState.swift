//
//  DockedThreadState.swift
//  Catbird
//
//  Single-slot ephemeral docked thread state for the floating compose pill container,
//  plus pull-down-to-dock gesture disambiguation against interactive edge-back pops.
//

import CoreGraphics
import Foundation
import Observation
import Petrel

// MARK: - Descriptor & Scroll State

/// Lightweight value description of a docked thread rendered inside the FAB pill container.
struct DockedThreadDescriptor: Equatable, Sendable {
  let postURI: ATProtocolURI
  let visibilityContext: PostVisibilityContext
  let authorHandle: String
  let sourceTabIndex: Int
  let isFromCollapsedPinnedPane: Bool

  init(
    postURI: ATProtocolURI,
    visibilityContext: PostVisibilityContext = .public,
    authorHandle: String,
    sourceTabIndex: Int = 0,
    isFromCollapsedPinnedPane: Bool = false
  ) {
    self.postURI = postURI
    self.visibilityContext = visibilityContext
    self.authorHandle = Self.normalizedHandle(authorHandle)
    self.sourceTabIndex = sourceTabIndex
    self.isFromCollapsedPinnedPane = isFromCollapsedPinnedPane
  }

  /// Compact user-facing label shown in the floating docked thread pill.
  var pillTitle: String {
    Self.pillTitle(forAuthorHandle: authorHandle)
  }

  static func pillTitle(forAuthorHandle rawHandle: String) -> String {
    let clean = Self.normalizedHandle(rawHandle)
    guard !clean.isEmpty else {
      return String(
        localized: "Return to thread",
        comment: "Floating pill title to return to a docked thread when author handle is unavailable."
      )
    }
    return String(
      localized: "Return to \(clean)'s thread",
      comment: "Floating pill title to return to a docked thread; variable is the thread author's handle."
    )
  }

  static func normalizedHandle(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("@") {
      return String(trimmed.dropFirst())
    }
    return trimmed
  }
}

/// Captured scroll anchor and local thread expansion state restored in 1 tap.
struct DockedThreadScrollState: Sendable {
  #if os(iOS)
    let preciseAnchor: PreciseScrollAnchor?
  #endif
  let fallbackContentOffsetY: CGFloat
  let collapsedBranchIDs: Set<String>
  let hasLoadedHiddenReplies: Bool
  let isAutomatedFunnelRepliesExpanded: Bool
  let hasReachedTopOfThread: Bool

  static var empty: DockedThreadScrollState {
    #if os(iOS)
      DockedThreadScrollState(
        preciseAnchor: nil,
        fallbackContentOffsetY: 0,
        collapsedBranchIDs: [],
        hasLoadedHiddenReplies: false,
        isAutomatedFunnelRepliesExpanded: false,
        hasReachedTopOfThread: false
      )
    #else
      DockedThreadScrollState(
        fallbackContentOffsetY: 0,
        collapsedBranchIDs: [],
        hasLoadedHiddenReplies: false,
        isAutomatedFunnelRepliesExpanded: false,
        hasReachedTopOfThread: false
      )
    #endif
  }
}

/// Live cached entry held in memory while a thread is docked to the floating pill.
@MainActor
final class DockedThreadEntry {
  let descriptor: DockedThreadDescriptor
  let threadManager: ThreadManager?
  let scrollState: DockedThreadScrollState
  let dockedAt: Date

  init(
    descriptor: DockedThreadDescriptor,
    threadManager: ThreadManager?,
    scrollState: DockedThreadScrollState,
    dockedAt: Date = Date()
  ) {
    self.descriptor = descriptor
    self.threadManager = threadManager
    self.scrollState = scrollState
    self.dockedAt = dockedAt
  }
}

// MARK: - Scene-Scoped Ephemeral Docked Thread State

/// Owns the single ephemeral docked thread slot for a scene.
///
/// Docking a second thread replaces the previous slot (no multi-tab tray or history stack).
/// Restoring moves the entry into a one-shot pending restore payload consumed by the restored
/// `ThreadViewController` / `SwiftUIThreadView` to preserve its `ThreadManager` instance and
/// exact scroll anchor.
@MainActor
@Observable
final class DockedThreadState {
  private(set) var current: DockedThreadEntry?
  @ObservationIgnored private var pendingRestore: DockedThreadEntry?

  var descriptor: DockedThreadDescriptor? {
    self.current?.descriptor
  }

  var isDocked: Bool {
    self.current != nil
  }

  /// Docks a thread into the single ephemeral slot, replacing any previously docked thread.
  func dock(
    postURI: ATProtocolURI,
    visibilityContext: PostVisibilityContext = .public,
    authorHandle: String,
    sourceTabIndex: Int = 0,
    threadManager: ThreadManager? = nil,
    scrollState: DockedThreadScrollState = .empty,
    isFromCollapsedPinnedPane: Bool = false
  ) {
    let descriptor = DockedThreadDescriptor(
      postURI: postURI,
      visibilityContext: visibilityContext,
      authorHandle: authorHandle,
      sourceTabIndex: sourceTabIndex,
      isFromCollapsedPinnedPane: isFromCollapsedPinnedPane
    )
    self.pendingRestore = nil
    self.current = DockedThreadEntry(
      descriptor: descriptor,
      threadManager: threadManager,
      scrollState: scrollState
    )
  }

  /// Stages the docked entry for instant restoration and clears the visible pill.
  @discardableResult
  func beginRestore() -> DockedThreadDescriptor? {
    guard let entry = self.current else { return nil }
    self.pendingRestore = entry
    self.current = nil
    return entry.descriptor
  }

  /// Consumes the staged restore entry when the matching thread controller opens.
  func consumeRestorePayload(
    for postURI: ATProtocolURI,
    visibilityContext: PostVisibilityContext
  ) -> DockedThreadEntry? {
    guard let entry = self.pendingRestore,
      entry.descriptor.postURI == postURI,
      entry.descriptor.visibilityContext == visibilityContext
    else {
      return nil
    }
    self.pendingRestore = nil
    return entry
  }

  /// Dismisses the docked pill and releases its cached `ThreadManager` and anchor state.
  func dismiss() {
    self.current = nil
    self.pendingRestore = nil
  }

  /// Clears the docked pill only when it was automatically surfaced as a `< 800pt` fallback
  /// for a pinned pane that has now re-expanded side-by-side.
  func clearCollapsedPinnedFallbackIfNeeded() {
    guard self.current?.descriptor.isFromCollapsedPinnedPane == true else { return }
    self.current = nil
  }
}

// MARK: - Pull-Down-to-Dock Gesture Disambiguation

/// Snapshot of a pan gesture candidate evaluated by `ThreadDockGesturePolicy`.
struct ThreadDockPanSample: Sendable {
  let locationX: CGFloat
  let containerWidth: CGFloat
  let isRTL: Bool
  let velocity: CGPoint
  let isAtTopOfScrollView: Bool
  let isInteractivePopActive: Bool
}

/// Pure geometry and velocity rules separating pull-down-to-dock from interactive edge-back pops
/// and ordinary pull-to-refresh gestures.
enum ThreadDockGesturePolicy {
  /// Vertical pull distance past the top resting position that commits docking.
  static let pullDownDistanceThreshold: CGFloat = 132
  /// Downward release velocity (pt/s) that commits docking after a deliberate short pull.
  static let pullDownVelocityThreshold: CGFloat = 950
  /// Minimum pull distance required alongside high downward velocity.
  static let quickFlickMinimumDistance: CGFloat = 72
  /// Leading-edge band reserved strictly for `interactivePopGestureRecognizer`.
  static let interactivePopEdgeExclusionWidth: CGFloat = 44
  /// Vertical speed must exceed horizontal speed by at least this factor.
  static let minimumVerticalDominanceRatio: CGFloat = 1.6

  static func shouldBeginVerticalDockPan(_ sample: ThreadDockPanSample) -> Bool {
    guard sample.isAtTopOfScrollView, !sample.isInteractivePopActive else { return false }
    guard sample.velocity.y > 0 else { return false }
    guard sample.containerWidth.isFinite, sample.containerWidth > 0, sample.locationX.isFinite else { return false }

    let distanceFromLeadingEdge = sample.isRTL ? (sample.containerWidth - sample.locationX) : sample.locationX
    guard distanceFromLeadingEdge >= Self.interactivePopEdgeExclusionWidth else { return false }
    return abs(sample.velocity.y) >= abs(sample.velocity.x) * Self.minimumVerticalDominanceRatio
  }

  static func shouldCommitDock(pullDistance: CGFloat, velocityY: CGFloat) -> Bool {
    guard pullDistance.isFinite, velocityY.isFinite else { return false }
    return pullDistance >= Self.pullDownDistanceThreshold
      || (pullDistance >= Self.quickFlickMinimumDistance && velocityY >= Self.pullDownVelocityThreshold)
  }
}
