import Foundation

/// Simplified post model shared between the main app and feed widget extension.
public struct WidgetPost: Codable, Equatable, Sendable {
  public let id: String
  public let authorName: String
  public let authorHandle: String
  public let authorAvatarURL: String?
  public let text: String
  public let timestamp: Date
  public let likeCount: Int
  public let repostCount: Int
  public let replyCount: Int
  public let imageURLs: [String]
  public let isRepost: Bool
  public let repostAuthorName: String?

  public init(
    id: String,
    authorName: String,
    authorHandle: String,
    authorAvatarURL: String?,
    text: String,
    timestamp: Date,
    likeCount: Int,
    repostCount: Int,
    replyCount: Int,
    imageURLs: [String],
    isRepost: Bool,
    repostAuthorName: String?
  ) {
    self.id = id
    self.authorName = authorName
    self.authorHandle = authorHandle
    self.authorAvatarURL = authorAvatarURL
    self.text = text
    self.timestamp = timestamp
    self.likeCount = likeCount
    self.repostCount = repostCount
    self.replyCount = replyCount
    self.imageURLs = imageURLs
    self.isRepost = isRepost
    self.repostAuthorName = repostAuthorName
  }
}

/// Basic widget feed data structure shared between the main app and widget extension.
public struct FeedWidgetData: Codable, Equatable, Sendable {
  public let posts: [WidgetPost]
  public let feedType: String
  public let lastUpdated: Date

  public init(posts: [WidgetPost], feedType: String, lastUpdated: Date) {
    self.posts = posts
    self.feedType = feedType
    self.lastUpdated = lastUpdated
  }
}

/// Enhanced widget feed data with additional metadata.
public struct FeedWidgetDataEnhanced: Codable, Equatable, Sendable {
  public let posts: [WidgetPost]
  public let feedType: String
  public let lastUpdated: Date
  public let profileHandle: String?
  public let totalPostCount: Int

  public init(
    posts: [WidgetPost],
    feedType: String,
    lastUpdated: Date,
    profileHandle: String? = nil,
    totalPostCount: Int = 0
  ) {
    self.posts = posts
    self.feedType = feedType
    self.lastUpdated = lastUpdated
    self.profileHandle = profileHandle
    self.totalPostCount = totalPostCount
  }
}

/// Signed-in account metadata shared via App Group `UserDefaults`.
public struct WidgetAccount: Codable, Equatable, Sendable {
  public let did: String
  public let handle: String
  public let displayName: String
  public let avatarURL: String?

  public init(did: String, handle: String, displayName: String, avatarURL: String?) {
    self.did = did
    self.handle = handle
    self.displayName = displayName
    self.avatarURL = avatarURL
  }
}

/// Shared constants and key builders for feed widget storage.
public enum FeedWidgetConstants: Sendable {
  public static let sharedSuiteName = AppGroupConstants.suiteName
  public static let feedDataKey = AppGroupConstants.UserDefaultsKeys.feedWidgetData
  public static let updateInterval: TimeInterval = 15 * 60

  /// Storage key for the Following timeline's posts.
  public static let timelineConfigKey = AppGroupConstants.UserDefaultsKeys.feedWidgetTimelineConfig

  /// Storage key for one feed generator's posts.
  public static func configKey(forFeedURI uri: String) -> String {
    let sanitized = uri
      .replacingOccurrences(of: "at://", with: "")
      .replacingOccurrences(of: "/", with: "_")
    return "widgetData_feed_\(sanitized)"
  }
}
