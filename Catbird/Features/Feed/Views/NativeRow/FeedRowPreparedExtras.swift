#if os(iOS)
  import Foundation
  import Petrel

  /// What a post shows beyond its text, embed and header line, as far as it doesn't change with time or
  /// with what the reader does.
  struct FeedRowPreparedExtras: @unchecked Sendable {
    /// What moderation makes of the post; `.empty` when it hides nothing and names nothing.
    var moderation = PostModerationPresentation.empty
    var topic: String?
    var readingTime: NSAttributedString?
    var card: Card?
    /// Custom emoji stand in the post's words.
    var hasCustomEmoji = false

    /// What stands beside the avatar in place of a post that cannot be shown.
    enum Card {
      case blocked(AppBskyFeedDefs.BlockedPost)
      case unreadable
    }

    var hasLeaves: Bool {
      card != nil || topic != nil || moderation.hidesRow || moderation.concealsBody || !moderation.chips.isEmpty
    }
  }

  /// What stands above the parent post of a row.
  enum FeedRowPreparedEarlier: @unchecked Sendable {
    case post(NativeFeedRowCoordinator.Row.PreparedParentPost)
    /// The way to the posts a long thread leaves out.
    case hiddenPosts(count: Int, root: NativeFeedRowPostBox?)
    /// The parent of a reply that is missing or blocked.
    case unavailable(Unavailable)

    enum Unavailable {
      case notFound(ATProtocolURI)
      case blocked(AppBskyFeedDefs.BlockedPost)
      case unknown
    }
  }
#endif
