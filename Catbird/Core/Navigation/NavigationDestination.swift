import Foundation
import Petrel

/// Wraps `AppBskyFeedDefs.PostView` so `NavigationDestination`'s synthesized
/// `Equatable` and `Hashable` compare and hash solely by `post.uri`.
///
/// A refreshed post payload for the same URI remains equal and hashes identically,
/// avoiding duplicate routes or unnecessary SwiftUI `NavigationStack` resets.
public struct NavigationPostIdentity: Hashable, Sendable {
    public let post: AppBskyFeedDefs.PostView

    public init(_ post: AppBskyFeedDefs.PostView) {
        self.post = post
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.post.uri == rhs.post.uri
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(post.uri)
    }
}

public enum NavigationDestination: Hashable, Sendable {
    case profile(String)  // DID or handle
    case post(ATProtocolURI)
    case hashtag(String)
    case topic(String)
  case communities(query: String = "")
  case community(id: CommunityIdentity)
    case timeline
    case feed(ATProtocolURI)
    case list(ATProtocolURI)
    case createList
    case editList(ATProtocolURI)
    case listManager
    case listDiscovery
    case listFeed(ATProtocolURI)
    case listMembers(ATProtocolURI)
    case starterPack(ATProtocolURI)
    case starterPackShort(String)
    case postLikes(String) // postUri
    case postReposts(String) // postUri
    case postQuotes(String) // postUri
    case bookmarks
    case activitySubscriptions
    case circlePost(ATProtocolURI, CircleSummary)
    case circlesFeed
    case circleDetail(CircleSummary)
    case notificationActivity([ATProtocolURI])
    case videoFeed
    case videoFeedStartingAt(NavigationPostIdentity)
    case videoFeedZoom(NavigationPostIdentity?, source: VideoFeedZoomSource)
    case settings(SettingsRoute)
    case conversation(String) // convoId
    case mlsConversation(String) // MLS secure conversation ID
  #if os(iOS)
    case chatTab
    #endif

    public static func videoFeedStartingAt(_ post: AppBskyFeedDefs.PostView) -> NavigationDestination {
        .videoFeedStartingAt(NavigationPostIdentity(post))
    }

    public static func videoFeedZoom(
        initialPost: AppBskyFeedDefs.PostView?,
        source: VideoFeedZoomSource
    ) -> NavigationDestination {
        .videoFeedZoom(initialPost.map(NavigationPostIdentity.init), source: source)
    }
}
