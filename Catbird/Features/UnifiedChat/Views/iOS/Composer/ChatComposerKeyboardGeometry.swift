#if os(iOS)
import UIKit

/// Where the software keyboard sits against the chat, read from the keyboard's
/// own frame notifications rather than from `UIKeyboardLayoutGuide`.
///
/// `ChatComposerHost` keeps the composer on the keyboard layout guide, which
/// follows the keyboard frame by frame, including the interactive swipe down.
/// The guide can be left behind, though: the composer then stays at its resting
/// height while the keyboard covers it. These rules decide when the composer
/// needs the notification's frame instead.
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

  /// The extra bottom clearance the composer needs once a keyboard animation has
  /// finished.
  ///
  /// - Parameters:
  ///   - barMaxY: the bottom edge of the composer (or state bar), laid out.
  ///   - containerMaxY: the bottom edge of the container.
  ///   - keyboardOverlap: the keyboard's overlap from `overlap(...)`.
  /// - Returns: the keyboard's overlap when the bar's bottom edge is still below
  ///   the keyboard's top edge (the layout guide was left behind); otherwise zero.
  static func fallbackClearance(barMaxY: CGFloat, containerMaxY: CGFloat, keyboardOverlap: CGFloat) -> CGFloat {
    guard keyboardOverlap > 0 else { return 0 }
    let keyboardTop = containerMaxY - keyboardOverlap
    return barMaxY > keyboardTop + 1 ? keyboardOverlap : 0
  }

  /// Whether the keyboard layout guide has caught up with the keyboard, so the
  /// fallback can let go and the guide can track the interactive swipe down.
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
