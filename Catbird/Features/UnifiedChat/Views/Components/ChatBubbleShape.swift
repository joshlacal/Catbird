import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Corner radii of one message bubble, named for a left-to-right layout. In a
/// right-to-left layout SwiftUI mirrors `ChatBubbleShape`, and the UIKit path
/// takes the direction explicitly.
///
/// A run keeps the full radius on its outside and a small radius on the inner
/// corners of the sender's side, so consecutive bubbles read as one group.
struct ChatBubbleCorners: Hashable, Sendable {
  var topLeft: Radius
  var bottomLeft: Radius
  var bottomRight: Radius
  var topRight: Radius

  static let outer: Radius = .xl
  static let inner: Radius = .xs

  static func uniform(_ radius: Radius) -> ChatBubbleCorners {
    ChatBubbleCorners(topLeft: radius, bottomLeft: radius, bottomRight: radius, topRight: radius)
  }

  /// Grouped corners for a bubble at `position` in its run. The sender's side
  /// is the right for outgoing messages and the left for incoming ones.
  static func grouped(position: UnifiedMessageGroupPosition, isOutgoing: Bool) -> ChatBubbleCorners {
    let senderTop: Radius = position.isFirstInGroup ? outer : inner
    let senderBottom: Radius = position.isLastInGroup ? outer : inner
    if isOutgoing {
      return ChatBubbleCorners(topLeft: outer, bottomLeft: outer, bottomRight: senderBottom, topRight: senderTop)
    }
    return ChatBubbleCorners(topLeft: senderTop, bottomLeft: senderBottom, bottomRight: outer, topRight: outer)
  }

  /// Swaps left and right, for drawing in a right-to-left layout.
  var mirrored: ChatBubbleCorners {
    ChatBubbleCorners(topLeft: topRight, bottomLeft: bottomRight, bottomRight: bottomLeft, topRight: topLeft)
  }
}

extension Radius {
  /// Continuous corner radii for a chat bubble of `size`, each clamped to half
  /// the shorter side so a one-line bubble becomes a pill instead of overlapping.
  static func chatBubbleRadii(_ corners: ChatBubbleCorners, in size: CGSize) -> RectangleCornerRadii {
    let cap = max(0, min(size.width, size.height) / 2)
    return RectangleCornerRadii(
      topLeading: min(corners.topLeft.value, cap),
      bottomLeading: min(corners.bottomLeft.value, cap),
      bottomTrailing: min(corners.bottomRight.value, cap),
      topTrailing: min(corners.topRight.value, cap)
    )
  }
}

/// Clips a bubble to its shape. Emoji-only messages draw no bubble, so they are
/// left unclipped: the pill corners of the shape would shave a flag or keycap glyph.
struct BubbleClip: ViewModifier {
  let corners: ChatBubbleCorners
  let isClipped: Bool

  func body(content: Content) -> some View {
    if isClipped {
      content.clipShape(ChatBubbleShape(corners: corners))
    } else {
      content
    }
  }
}

/// The touch area of a bubble: the bubble itself, widened to
/// `ControlHeight.minHitTarget` when a short message makes it smaller.
struct ChatBubbleHitShape: Shape {
  func path(in rect: CGRect) -> Path {
    let dx = max(0, (ControlHeight.minHitTarget - rect.width) / 2)
    let dy = max(0, (ControlHeight.minHitTarget - rect.height) / 2)
    return Path(rect.insetBy(dx: -dx, dy: -dy))
  }
}

/// The grouped message bubble outline.
struct ChatBubbleShape: Shape {
  var corners: ChatBubbleCorners

  /// Corners are named for left-to-right; a right-to-left layout mirrors them
  /// so the sender's side stays the side the bubble sits on.
  @available(iOS 17.0, macOS 14.0, *)
  var layoutDirectionBehavior: LayoutDirectionBehavior { .mirrors }

  func path(in rect: CGRect) -> Path {
    Self.path(in: rect, corners: corners)
  }

  /// The bubble outline in left-to-right coordinates. Lane 4's menu preview and
  /// any other caller that draws a bubble outside SwiftUI use this.
  static func path(in rect: CGRect, corners: ChatBubbleCorners) -> Path {
    UnevenRoundedRectangle(cornerRadii: Radius.chatBubbleRadii(corners, in: rect.size), style: .continuous)
      .path(in: rect)
  }

  /// The outline for a bubble at `position`, on the sender's side.
  static func path(
    in rect: CGRect,
    position: UnifiedMessageGroupPosition,
    isOutgoing: Bool,
    isRightToLeft: Bool = false
  ) -> Path {
    let corners = ChatBubbleCorners.grouped(position: position, isOutgoing: isOutgoing)
    return path(in: rect, corners: isRightToLeft ? corners.mirrored : corners)
  }
}

#if os(iOS)
extension ChatBubbleShape {
  /// A UIKit path with the same outline, for preview and hit-testing masks.
  static func bezierPath(in rect: CGRect, corners: ChatBubbleCorners, isRightToLeft: Bool) -> UIBezierPath {
    UIBezierPath(cgPath: path(in: rect, corners: isRightToLeft ? corners.mirrored : corners).cgPath)
  }
}
#endif
