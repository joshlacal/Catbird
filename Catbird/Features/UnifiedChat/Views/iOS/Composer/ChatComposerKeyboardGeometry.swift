#if os(iOS)
  import UIKit

  /// Where the software keyboard sits against the chat, read from the keyboard's
  /// own frame notifications rather than from `UIKeyboardLayoutGuide`.
  ///
  /// `ChatComposerHost` keeps the composer on the keyboard layout guide, which
  /// follows the keyboard frame by frame, including the interactive swipe down.
  /// The guide can be left behind, though: it stays at the safe area while the
  /// keyboard covers the composer. The host therefore also holds the composer
  /// above the notification's frame, and these rules say how far and when the
  /// guide has caught up.
  enum ChatComposerKeyboardGeometry {
    /// How far a docked keyboard covers the bottom of the container.
    ///
    /// - Parameters:
    ///   - keyboardFrame: the keyboard's end frame, in the container's coordinates.
    ///   - containerBounds: the container's bounds.
    ///   - screenMaxY: the bottom edge of the screen, in the container's coordinates.
    /// - Returns: zero for a hidden, floating or split keyboard, or one that misses
    ///   the container; otherwise the covered height, never more than the container.
    static func overlap(keyboardFrame: CGRect, containerBounds: CGRect, screenMaxY: CGFloat) -> CGFloat {
      guard !keyboardFrame.isNull, !keyboardFrame.isEmpty, !containerBounds.isEmpty else { return 0 }
      // A docked keyboard reaches the bottom of the screen. A floating or split
      // keyboard does not, and the composer stays where it is, as the layout
      // guide does with `followsUndockedKeyboard` off.
      guard keyboardFrame.maxY >= screenMaxY - 1 else { return 0 }
      guard keyboardFrame.maxX > containerBounds.minX, keyboardFrame.minX < containerBounds.maxX else { return 0 }
      let covered = containerBounds.maxY - keyboardFrame.minY
      return min(max(0, covered), containerBounds.height)
    }

    /// How much of the container the keyboard covers while a finger drags the
    /// transcript: all of `dockedOverlap` until the finger passes the keyboard's top
    /// edge, then only what is below the finger.
    static func overlapDuringDrag(fingerY: CGFloat, containerMaxY: CGFloat, dockedOverlap: CGFloat) -> CGFloat {
      min(dockedOverlap, max(0, containerMaxY - fingerY))
    }

    /// Whether the keyboard layout guide is at the keyboard's top.
    ///
    /// - Parameters:
    ///   - guideTop: the keyboard layout guide's top edge, in the container.
    ///   - containerMaxY: the bottom edge of the container.
    ///   - keyboardOverlap: the keyboard's overlap from `overlap(...)`.
    static func guideTracksKeyboard(guideTop: CGFloat, containerMaxY: CGFloat, keyboardOverlap: CGFloat) -> Bool {
      abs(guideTop - (containerMaxY - keyboardOverlap)) <= 1
    }
  }
#endif
