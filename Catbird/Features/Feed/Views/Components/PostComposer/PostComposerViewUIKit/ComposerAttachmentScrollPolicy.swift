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

  /// This is the identity of the pending scroll task. A changing keyboard inset or
  /// media height needs a new measurement. The animation's intermediate y offsets do not.
  struct MeasuredReveal: Equatable, Sendable {
    let request: ScrollRequest
    let anchor: RevealAnchor
    let previewHeight: CGFloat
    let visibleMinY: CGFloat
    let visibleMaxY: CGFloat

    init?(request: ScrollRequest?, preview: CGRect, visibleMinY: CGFloat, visibleMaxY: CGFloat) {
      guard let request, preview.minY.isFinite, preview.maxY.isFinite, preview.height > 0,
        visibleMinY.isFinite, visibleMaxY.isFinite, visibleMaxY > visibleMinY,
        let anchor = revealAnchor(
          targetMinY: preview.minY, targetMaxY: preview.maxY,
          visibleMinY: visibleMinY, visibleMaxY: visibleMaxY
        )
      else { return nil }
      self.request = request
      self.anchor = anchor
      self.previewHeight = preview.height
      self.visibleMinY = visibleMinY
      self.visibleMaxY = visibleMaxY
    }
  }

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
          visibleMaxY > visibleMinY else {
      return .bottom
    }
    // A preview taller than the available space cannot expose both edges at once.
    // Stop as soon as it spans the viewport, instead of chasing the opposite edge.
    if targetMaxY - targetMinY > visibleMaxY - visibleMinY + tolerance,
      targetMinY <= visibleMinY + tolerance, targetMaxY >= visibleMaxY - tolerance
    {
      return nil
    }
    if targetMaxY > visibleMaxY + tolerance {
      return .bottom
    }
    if targetMinY < visibleMinY - tolerance {
      return .top
    }
    return nil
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
