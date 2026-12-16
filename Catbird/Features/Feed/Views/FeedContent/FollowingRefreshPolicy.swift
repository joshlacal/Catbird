import Foundation
import Petrel

/// Following v2 checks a single row, then fetches only the range above the loaded page.
@MainActor
enum FollowingRefreshPolicy {
  static let prependLimit = 100
  static let settledDistance: CGFloat = 5

  enum Trigger {
    case focus, returned, interval
  }

  static func due(
    _ trigger: Trigger, now: Date, fetchedAt: Date, lastCheck: Date?, interval: TimeInterval
  ) -> Bool {
    let minimumAge: TimeInterval =
      switch trigger {
      case .focus: 60
      case .returned: 120
      case .interval: max(0.05, interval)
      }
    return now.timeIntervalSince(max(fetchedAt, lastCheck ?? .distantPast)) >= minimumAge
  }

  /// Never use the unfiltered peek for the count or the avatars.
  static func offer(
    above previousHead: String, posts: [CachedFeedViewPost], policy: ModerationPolicy, accountDID: String
  ) -> FeedHeadPeekDiffResult {
    guard let end = posts.firstIndex(where: { $0.id == previousHead }), end > 0 else { return .empty }
    var count = 0
    var newest: String?
    var avatars: [String] = []
    var authors: Set<String> = []
    for cached in posts[..<end] {
      guard let row = (try? cached.feedViewPostBox)?.value,
        ContentFilterService.listFilterSubject(of: row, policy: policy) == nil
      else { continue }
      let post = row.post
      count += 1
      if newest == nil { newest = post.uri.uriString() }
      guard avatars.count < 3, policy.isConfirmed, policy.accountDID == accountDID,
        let avatar = post.author.avatar?.uriString(), !avatar.isEmpty,
        authors.insert(post.author.did.didString()).inserted
      else { continue }
      let presentation = PostModerationPresentation.make(post: post, policy: policy)
      guard !presentation.hidesRow, !presentation.avatar.blur, !presentation.avatar.filter else { continue }
      avatars.append(avatar)
    }
    return FeedHeadPeekDiffResult(newPostsCount: count, authorAvatars: avatars, newestPostURI: newest)
  }
}
