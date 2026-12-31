#if DEBUG
  import Foundation
  import Petrel
  import SwiftUI

  /// Only the private showcase service can opt in to a native example with its intercepted client.
  protocol CommunityNativeExampleSource: Sendable {
    var nativeExample: (account: String, client: ATProtoClient)? { get }
  }

  struct CommunityNativeExampleFixture: View {
    static let screen = "community-native"
    @Environment(AppState.self) private var appState
    // periphery:ignore - bound via projected value in SwiftUI view body.
    @State private var path = CatbirdNavigationPath()
    let catalogVersion: String

    var body: some View {
      NavigationStack(path: $path) {
        CommunityDetailView(
          id: CommunityIdentity(viewerDID: appState.userDID, catalogVersion: catalogVersion, communityID: 4155),
          path: $path
        )
        .modifier(CatbirdRouteDestinationModifier(appState: appState, path: $path))
      }
    }

    /// Run the live post and profile resolver over intercepted responses. Returning
    /// pre-approved samples here would miss author exclusions in the release path.
    nonisolated static func resolve(
      _ request: CommunityVisibility.Request, account: String, client: ATProtoClient
    ) async -> CommunityVisibility.Resolved {
      let lookup = await CommunityVisibility.fetch(request, client: client) { !Task.isCancelled }
      let policy = ModerationPolicy(
        accountDID: account, serverAdultContentEnabled: false, contentLabelPrefs: [],
        labelerDIDs: [], labelerDefinitions: [:], isConfirmed: true)
      let settings = FeedTunerSettings(
        hideReplies: false, hideRepliesByUnfollowed: false, hideRepliesByLikeCount: nil,
        hideReposts: false, hideQuotePosts: false, hideNonPreferredLanguages: false, preferredLanguages: [],
        mutedUsers: [], blockedUsers: [], hideLinks: false, onlyTextPosts: false, onlyMediaPosts: false,
        hiddenPosts: [], currentUserDid: account, moderationPolicy: policy)
      guard !Task.isCancelled, let viewer = CommunityVisibility.Viewer(account: account, settings: settings)
      else { return .interrupted }
      return lookup.resolve(request, viewer: viewer)
    }

    static func responses(for sample: HydratedSamplePost?) throws -> [String: Data] {
      // The grid and fullscreen viewer have their own Nuke pipeline. Use a file in the app bundle
      // for both, independent of URLProtocol and image cache state.
      guard let sample, let photo = Bundle.main.url(forResource: "PerchedLaunch", withExtension: "png")
      else { throw URLError(.fileDoesNotExist) }
      let timestamp = Date.now.ISO8601Format()
      let image: [String: Any] = [
        "thumb": photo.absoluteString, "fullsize": photo.absoluteString,
        "alt": "A blue bird perched on a leafy branch", "aspectRatio": ["width": 250, "height": 250]
      ]
      let author: [String: Any] = [
        "did": sample.authorDID, "handle": sample.authorHandle, "displayName": sample.authorDisplayName,
        "viewer": [String: Bool]()
      ]
      let post: [String: Any] = [
        "uri": sample.uri, "cid": CID.fromDAGCBOR(Data(sample.uri.utf8)).string,
        "author": author,
        "record": ["$type": "app.bsky.feed.post", "text": sample.text, "createdAt": timestamp],
        "embed": ["$type": "app.bsky.embed.images#view", "images": [image]] as [String: Any],
        "indexedAt": timestamp, "replyCount": 0, "repostCount": sample.repostCount, "likeCount": sample.likeCount
      ]
      let item: [String: Any] = [
        "$type": "app.bsky.unspecced.defs#threadItemPost", "post": post, "moreParents": false,
        "moreReplies": 0, "opThread": true, "hiddenByThreadgate": false, "mutedByViewer": false
      ]
      let anchor: [String: Any] = ["uri": sample.uri, "depth": 0, "value": item]
      return [
        "app.bsky.actor.getProfiles": try JSONSerialization.data(withJSONObject: ["profiles": [author]]),
        "app.bsky.feed.getPosts": try JSONSerialization.data(withJSONObject: ["posts": [post]]),
        "app.bsky.unspecced.getPostThreadV2": try JSONSerialization.data(
          withJSONObject: ["thread": [anchor], "hasOtherReplies": false] as [String: Any]),
        "blue.catbird.intel.getSpamLabels": Data(#"{"labels":[]}"#.utf8)
      ]
    }
  }
#endif
