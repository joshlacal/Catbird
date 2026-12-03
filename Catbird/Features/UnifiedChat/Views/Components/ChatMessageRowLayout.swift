import SwiftUI

/// How wide a message bubble may grow: 75% of the transcript width, capped at
/// 420 points, and never wider than the room left beside the avatar column.
enum ChatBubbleWidth {
  static let fraction: CGFloat = 0.75
  static let maximum: CGFloat = 420

  static func cap(transcriptWidth: CGFloat) -> CGFloat {
    guard transcriptWidth.isFinite, transcriptWidth > 0 else { return maximum }
    return min(transcriptWidth * fraction, maximum)
  }
}

/// One transcript row: an optional avatar column and the message column,
/// placed on the sender's side. The message column is offered the bubble
/// width cap computed from the row's full width, so `BubbleWidthLimiter`
/// inside it hugs short text and wraps long text at the cap. SwiftUI mirrors
/// the placement in a right-to-left layout.
struct ChatMessageRowLayout: Layout {
  let isOutgoing: Bool
  /// Width of the avatar column for incoming rows in group chats, else 0.
  let avatarColumnWidth: CGFloat
  var avatarSpacing: CGFloat = Space.sm
  var horizontalInset: CGFloat = Space.md

  private var leadingAvatarWidth: CGFloat {
    isOutgoing || avatarColumnWidth <= 0 ? 0 : avatarColumnWidth + avatarSpacing
  }

  func contentWidth(forRowWidth rowWidth: CGFloat) -> CGFloat {
    let available = rowWidth - horizontalInset * 2 - leadingAvatarWidth
    return max(0, min(ChatBubbleWidth.cap(transcriptWidth: rowWidth), available))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.last else { return .zero }
    let avatar = subviews.count > 1 ? subviews.first : nil
    guard let rowWidth = proposal.width, rowWidth.isFinite else {
      let ideal = content.sizeThatFits(.unspecified)
      let avatarHeight = avatar?.sizeThatFits(.unspecified).height ?? 0
      return CGSize(
        width: ideal.width + horizontalInset * 2 + leadingAvatarWidth,
        height: max(ideal.height, avatarHeight)
      )
    }
    let contentSize = content.sizeThatFits(ProposedViewSize(width: contentWidth(forRowWidth: rowWidth), height: nil))
    let avatarHeight = avatar?.sizeThatFits(.unspecified).height ?? 0
    return CGSize(width: rowWidth, height: max(contentSize.height, avatarHeight))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let content = subviews.last else { return }
    let contentProposal = ProposedViewSize(width: contentWidth(forRowWidth: bounds.width), height: nil)
    let contentSize = content.sizeThatFits(contentProposal)
    if isOutgoing {
      content.place(
        at: CGPoint(x: bounds.maxX - horizontalInset - contentSize.width, y: bounds.minY),
        anchor: .topLeading,
        proposal: ProposedViewSize(width: contentSize.width, height: nil)
      )
      return
    }
    if subviews.count > 1, let avatar = subviews.first {
      // The avatar sits at the bottom of the row, beside the run's last bubble.
      let avatarSize = avatar.sizeThatFits(.unspecified)
      avatar.place(
        at: CGPoint(x: bounds.minX + horizontalInset, y: bounds.maxY - avatarSize.height),
        anchor: .topLeading,
        proposal: ProposedViewSize(avatarSize)
      )
    }
    content.place(
      at: CGPoint(x: bounds.minX + horizontalInset + leadingAvatarWidth, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: contentSize.width, height: nil)
    )
  }
}
