import CoreGraphics
import Foundation

/// Geometry for swipe-to-reply on a transcript row.
///
/// Rows move inward from their own side: an incoming row slides toward the
/// trailing edge and an outgoing row toward the leading edge. A drag starting
/// near the leading screen edge belongs to the navigation back swipe, and a
/// drag that is not clearly horizontal belongs to scrolling.
struct ChatSwipeReplyRule: Equatable, Sendable {
  /// Touches that start this close to the leading screen edge are left to the back swipe.
  static let leadingEdgeExclusion: CGFloat = 28
  /// Horizontal speed must exceed vertical speed by this factor before a swipe begins.
  static let directionRatio: CGFloat = 1.5
  /// The furthest a row can travel; the finger keeps going, the row resists.
  static let maximumOffset: CGFloat = 88
  /// Releasing at or beyond this row offset replies.
  static let replyThreshold: CGFloat = 44

  let isOutgoing: Bool
  let isRightToLeft: Bool

  /// +1 when the reply swipe moves the row rightward on screen, -1 when leftward.
  var direction: CGFloat {
    let towardTrailing: CGFloat = isRightToLeft ? -1 : 1
    return isOutgoing ? -towardTrailing : towardTrailing
  }

  /// True when `x` (window coordinates) lies in the strip the back swipe owns.
  static func isInLeadingEdge(x: CGFloat, containerWidth: CGFloat, isRightToLeft: Bool) -> Bool {
    isRightToLeft ? x > containerWidth - leadingEdgeExclusion : x < leadingEdgeExclusion
  }

  /// A reply swipe must start on the bubble (with a small horizontal slop), not
  /// on the empty width of the row, so the rest of the row stays free for the
  /// content back swipe and scrolling. Both values are in the same space.
  static func startsOnBubble(point: CGPoint, bubbleFrame: CGRect) -> Bool {
    bubbleFrame.insetBy(dx: -bubbleSlop, dy: 0).contains(point)
  }

  /// Horizontal slop around the bubble for the start of a reply swipe.
  static let bubbleSlop: CGFloat = 12

  /// Whether a pan with this velocity, starting at `startX` in a container of
  /// `containerWidth` (both in window coordinates), may start a reply swipe.
  func shouldBegin(velocity: CGPoint, startX: CGFloat, containerWidth: CGFloat) -> Bool {
    guard abs(velocity.x) > abs(velocity.y) * Self.directionRatio else { return false }
    guard !Self.isInLeadingEdge(x: startX, containerWidth: containerWidth, isRightToLeft: isRightToLeft) else {
      return false
    }
    return velocity.x * direction > 0
  }

  /// The row's on-screen offset for a finger translation. Movement against the
  /// reply direction is ignored; movement along it is rubber-banded toward
  /// `maximumOffset`.
  func offset(forTranslation translation: CGFloat) -> CGFloat {
    let along = max(0, translation * direction)
    let damped = Self.maximumOffset * (1 - exp(-along / Self.maximumOffset))
    return damped * direction
  }

  /// Releasing at this offset sends the reply.
  func isArmed(offset: CGFloat) -> Bool {
    offset * direction >= Self.replyThreshold
  }

  /// 0 at rest, 1 once armed: drives the reply glyph's scale and opacity.
  func glyphProgress(offset: CGFloat) -> CGFloat {
    min(1, max(0, offset * direction / Self.replyThreshold))
  }
}
