import Foundation

/// Enum representing different tabs/sections in a user profile
enum ProfileTab: String, CaseIterable, Hashable {
  case labelerInfo  // First tab for labeler profiles
  case posts
  case replies
  case media
  case likes
  case lists
  case starterPacks
  case feeds
  case videos
  case more

  var localizedTitle: LocalizedStringResource {
    switch self {
    case .labelerInfo: return LocalizedStringResource("Labels", comment: "Profile tab title for moderation labeler definitions.")
    case .posts: return LocalizedStringResource("Posts", comment: "Profile tab title for authored posts.")
    case .replies: return LocalizedStringResource("Replies", comment: "Profile tab title for replies.")
    case .media: return LocalizedStringResource("Media", comment: "Profile tab title for photos and videos.")
    case .likes: return LocalizedStringResource("Likes", comment: "Profile tab title for liked posts.")
    case .lists: return LocalizedStringResource("Lists", comment: "Profile tab title for user lists.")
    case .starterPacks: return LocalizedStringResource("Starter Packs", comment: "Profile tab title for starter packs.")
    case .feeds: return LocalizedStringResource("Feeds", comment: "Profile tab title for custom feeds.")
    case .videos: return LocalizedStringResource("Streamplace Videos", comment: "Profile tab title for Streamplace videos.")
    case .more: return LocalizedStringResource("More", comment: "Profile tab title for additional sections.")
    }
  }

  var title: String {
    String(localized: localizedTitle)
  }
  
  var systemImage: String {
    switch self {
    case .labelerInfo: return "checkmark.shield"
    case .posts: return "doc.text"
    case .replies: return "arrowshape.turn.up.left"
    case .media: return "photo"
    case .likes: return "heart"
    case .lists: return "list.bullet"
    case .starterPacks: return "star.circle"
    case .feeds: return "lines.measurement.horizontal"
    case .videos: return "play.rectangle.fill"
    case .more: return "ellipsis"
    }
  }
  
  /// The color of this section's mark in the More list. Sections without a mark there are slate.
  var hue: CatbirdHue {
    switch self {
    case .labelerInfo: .laurel
    case .likes: .rosehip
    case .lists: .pond
    case .starterPacks: .thistle
    case .feeds: .goldenrod
    case .media, .videos: .mulberry
    case .posts, .replies, .more: .slate
    }
  }
  
  /// Returns the tabs visible for a labeler profile
  static var labelerTabs: [ProfileTab] {
    [.labelerInfo, .posts, .replies]
  }
  
  /// Returns the tabs visible for a regular user profile  
  static var userTabs: [ProfileTab] {
    [.posts, .replies, .media, .more]
  }
}
