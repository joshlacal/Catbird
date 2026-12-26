import Foundation
import Petrel

// Models for Bluesky preferences, following the AT Protocol specifications

/// Represents content label preference for controlling visibility of labeled content
struct ContentLabelPreference: Codable, Hashable {
  let labelerDid: DID?
  let label: String
  let visibility: String  // "hide", "warn", or "ignore"
}

/// Represents thread view preference for controlling thread display
struct ThreadViewPreference: Codable, Hashable {
  let sort: String?  // "oldest", "newest", "most-likes", "random"
  let prioritizeFollowedUsers: Bool?
}

/// Represents feed view preference for controlling feed content display
struct FeedViewPreference: Codable, Hashable {
  /// Lexicon default for `app.bsky.actor.defs#feedViewPref.hideRepliesByUnfollowed`.
  static let defaultHideRepliesByUnfollowed = true

  let hideReplies: Bool?
  let hideRepliesByUnfollowed: Bool?
  let hideRepliesByLikeCount: Int?
  let hideReposts: Bool?
  let hideQuotePosts: Bool?

  /// Effective value matching `app.bsky.actor.defs#feedViewPref` (`default: true` when omitted).
  var effectiveHideRepliesByUnfollowed: Bool {
    hideRepliesByUnfollowed ?? Self.defaultHideRepliesByUnfollowed
  }
}

/// Represents a muted word with configuration
struct MutedWord: Codable, Hashable, Identifiable {
  var id: String
  let value: String
  let targets: [String]  // "content", "tag"
  let actorTarget: String?
  let expiresAt: Date?

  private static let hashCharacterSet = CharacterSet(charactersIn: "#")

  /// Converts this local preference into a Petrel `AppBskyActorDefs.MutedWord`
  /// for evaluation by `Petrel.Moderation`, dropping empty values or targetless rules.
  func toPetrelMutedWord() -> AppBskyActorDefs.MutedWord? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let mappedTargets = targets.compactMap { target -> AppBskyActorDefs.MutedWordTarget? in
      switch target {
      case "content": .content
      case "tag": .tag
      default: nil
      }
    }
    guard !mappedTargets.isEmpty else { return nil }

    let targetsContent = mappedTargets.contains { $0.rawValue == "content" }
    let normalizedValue = targetsContent ? trimmed : trimmed.trimmingCharacters(in: Self.hashCharacterSet)
    guard !normalizedValue.isEmpty else { return nil }

    return AppBskyActorDefs.MutedWord(
      id: id,
      value: normalizedValue,
      targets: mappedTargets,
      actorTarget: actorTarget,
      expiresAt: expiresAt.map { ATProtocolDate(date: $0) }
    )
  }
}

extension Collection where Element == MutedWord {
  func toPetrelMutedWords() -> [AppBskyActorDefs.MutedWord] {
    compactMap { $0.toPetrelMutedWord() }
  }
}

/// Represents a labeler preference
struct LabelerPreference: Codable, Hashable {
  let did: DID
}

/// Represents a new user experience state
struct NuxState: Codable, Hashable, Identifiable {
  let id: String
  var completed: Bool
  var data: String?
  var expiresAt: Date?
}
