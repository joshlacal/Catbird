//
//  ComposerAttachmentScrollPolicy.swift
//  Catbird
//

import CoreGraphics
import Foundation

/// Pure sizing and scroll-trigger policy for keeping attached composer media previews
/// visible above the software keyboard without hijacking scroll on text edits, removals,
/// or draft/thread switches.
enum ComposerAttachmentScrollPolicy {
  /// Stable scroll anchors for the composer's media attachment containers.
  enum Anchor {
    static let singlePost = "composer-media-attachments"

    static func threadEntry(_ entryID: UUID) -> String {
      "composer-thread-media-\(entryID.uuidString)"
    }
  }

  /// Snapshot of the active composition slot and its current media attachments.
  struct Snapshot: Equatable, Sendable {
    let claimToken: UUID?
    let isThreadMode: Bool
    let activeThreadEntryID: UUID?
    let imageCount: Int
    let latestImageID: UUID?
    let videoItemID: UUID?
    let selectedGifID: String?
    let pendingAudioURL: URL?

    var hasAttachments: Bool {
      imageCount > 0 || videoItemID != nil || selectedGifID != nil || pendingAudioURL != nil
    }
  }

  /// Scroll request emitted only when a new attachment is added in the same slot.
  struct ScrollRequest: Equatable, Sendable {
    let revision: Int
    let verticalAnchor: String
    let horizontalImageID: UUID?
  }

  /// Anchor choice when revealing an attachment container within the scroll viewport's
  /// unobscured vertical range (`[visibleMinY, visibleMaxY]`).
  enum RevealAnchor: Equatable, Sendable {
    case top
    case bottom
  }

  /// Next step for an in-flight attachment reveal loop as layout and scroll geometry settle.
  enum RevealStep: Equatable, Sendable {
    /// Wait for the attachment container and viewport geometry to finish committing.
    case waitForLayout
    /// Scroll the attachment container into view using the given anchor.
    case scroll(RevealAnchor)
    /// The laid-out attachment container is positioned within the unobscured viewport.
    case settled
  }

  /// Minimum laid-out container height that indicates a real attachment preview (not an empty
  /// or padding-only placeholder container) has been measured.
  static let minimumLaidOutAttachmentHeight: CGFloat = ControlHeight.minHitTarget

  /// Decides whether the scroll view needs to scroll to reveal an attachment container whose
  /// vertical bounds in the scroll view's coordinate space are `[targetMinY, targetMaxY]`.
  ///
  /// Returns `nil` when the container is already wholly inside `[visibleMinY, visibleMaxY]`
  /// (avoiding a jarring jump on short replies), `.bottom` when any part extends below the
  /// accessory bar/keyboard (or geometry is unavailable), and `.top` when scrolled above the
  /// top navigation bar.
  static func revealAnchor(
    targetMinY: CGFloat,
    targetMaxY: CGFloat,
    visibleMinY: CGFloat,
    visibleMaxY: CGFloat,
    tolerance: CGFloat = 1
  ) -> RevealAnchor? {
    guard targetMinY.isFinite, targetMaxY.isFinite,
      visibleMinY.isFinite, visibleMaxY.isFinite,
      targetMaxY > targetMinY,
      visibleMaxY > visibleMinY
    else {
      return .bottom
    }
    if targetMaxY > visibleMaxY + tolerance {
      return .bottom
    }
    if targetMinY < visibleMinY - tolerance {
      return .top
    }
    return nil
  }

  /// Evaluates the current attachment container frame and scroll viewport metrics during a
  /// pending attachment reveal.
  ///
  /// - Waits while viewport geometry is unavailable or while the attachment container has not
  ///   yet laid out to at least `minimumLaidOutAttachmentHeight`, avoiding premature no-op
  ///   exits or scrolling before `ScrollView` content expands.
  /// - When the attachment container is taller than the unobscured viewport, aligns its bottom
  ///   edge above the accessory bar and keyboard without oscillating back to `.top`.
  static func revealStep(
    targetMinY: CGFloat,
    targetMaxY: CGFloat,
    visibleMinY: CGFloat,
    visibleMaxY: CGFloat,
    tolerance: CGFloat = 1
  ) -> RevealStep {
    guard targetMinY.isFinite, targetMaxY.isFinite,
      visibleMinY.isFinite, visibleMaxY.isFinite,
      visibleMaxY > visibleMinY
    else {
      return .waitForLayout
    }
    let targetHeight = targetMaxY - targetMinY
    guard targetHeight >= minimumLaidOutAttachmentHeight else {
      return .waitForLayout
    }
    let visibleHeight = visibleMaxY - visibleMinY
    if targetHeight > visibleHeight {
      return targetMaxY > visibleMaxY + tolerance ? .scroll(.bottom) : .settled
    }
    if let anchor = revealAnchor(
      targetMinY: targetMinY,
      targetMaxY: targetMaxY,
      visibleMinY: visibleMinY,
      visibleMaxY: visibleMaxY,
      tolerance: tolerance
    ) {
      return .scroll(anchor)
    }
    return .settled
  }

  /// Minimum height for the composer text editor.
  ///
  /// When media is attached, shrink the empty minimum height down to avatar height so short
  /// replies keep both the text being typed and the attached preview cleanly above the keyboard.
  static func editorMinHeight(hasAttachments: Bool, isCompactReply: Bool) -> CGFloat {
    if isCompactReply {
      return hasAttachments ? ControlHeight.minHitTarget : 80
    }
    return hasAttachments ? 60 : 120
  }

  /// Returns a scroll request when `current` adds an attachment in the same draft and thread
  /// slot as `previous`; returns `nil` on initial load, draft/account switch, thread switch,
  /// text edits, reorders, or removals.
  static func scrollRequest(
    from previous: Snapshot?,
    to current: Snapshot,
    nextRevision: Int
  ) -> ScrollRequest? {
    guard let previous else { return nil }
    guard previous.claimToken == current.claimToken,
          previous.isThreadMode == current.isThreadMode,
          previous.activeThreadEntryID == current.activeThreadEntryID else {
      return nil
    }

    let addedImage = current.imageCount > previous.imageCount
    let addedVideo = current.videoItemID != nil && current.videoItemID != previous.videoItemID
    let addedGif = current.selectedGifID != nil && current.selectedGifID != previous.selectedGifID
    let addedAudio = current.pendingAudioURL != nil && current.pendingAudioURL != previous.pendingAudioURL

    guard addedImage || addedVideo || addedGif || addedAudio else {
      return nil
    }

    let anchor: String
    if current.isThreadMode, let entryID = current.activeThreadEntryID {
      anchor = Anchor.threadEntry(entryID)
    } else {
      anchor = Anchor.singlePost
    }

    return ScrollRequest(
      revision: nextRevision,
      verticalAnchor: anchor,
      horizontalImageID: addedImage ? current.latestImageID : nil
    )
  }
}
