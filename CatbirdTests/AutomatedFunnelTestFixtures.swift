import CatbirdShared
import Foundation
import Petrel

@testable import Catbird

enum AutomatedFunnelTestFixtures {
  static let viewerDID = "did:plc:viewer1234567890"
  static let intelLabelerDID = "did:web:intel.catbird.blue"
  static let customLabelerDID = "did:plc:subscribedlabeler1"
  static let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)

  static func uri(_ rkey: String, did: String = "did:plc:threadauthor") throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(rkey)")
  }

  static func label(
    val: String = AutomatedFunnelLabelPolicy.labelValue,
    uri: String,
    src: String = intelLabelerDID,
    neg: Bool? = nil,
    exp: Date? = nil
  ) throws -> ComAtprotoLabelDefs.Label {
    ComAtprotoLabelDefs.Label(
      src: try DID(didString: src),
      uri: URI(uriString: uri),
      val: val,
      neg: neg,
      cts: ATProtocolDate(date: referenceNow.addingTimeInterval(-60)),
      exp: exp.map(ATProtocolDate.init(date:))
    )
  }

  static func policy(
    viewerDID: String? = viewerDID,
    labelerDIDs: [String] = [],
    labelPrefs: [ContentLabelPreference] = []
  ) -> ModerationPolicy {
    ModerationPolicy(
      accountDID: viewerDID,
      serverAdultContentEnabled: true,
      contentLabelPrefs: labelPrefs,
      labelerDIDs: labelerDIDs,
      labelerDefinitions: [:],
      isConfirmed: true
    )
  }

  struct PostSpec {
    var rkey: String
    var authorDID: String
    var handle: String = "author.bsky.social"
    var displayName: String = "Author"
    var text: String = "Hello"
    var parent: ATProtocolURI?
    var root: ATProtocolURI?
    var authorLabels: [ComAtprotoLabelDefs.Label]?
    var postLabels: [ComAtprotoLabelDefs.Label]?
    var isFollowedByViewer: Bool = false
  }

  static func makePost(_ spec: PostSpec) throws -> AppBskyFeedDefs.PostView {
    let postURI = try uri(spec.rkey, did: spec.authorDID)
    let replyRef = makeReplyRef(parent: spec.parent, root: spec.root)
    let record = AppBskyFeedPost(
      text: spec.text,
      entities: nil,
      facets: nil,
      reply: replyRef,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: referenceNow)
    )
    let followURI = try ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.follow/1")
    let viewer = spec.isFollowedByViewer ? AppBskyActorDefs.ViewerState(following: followURI) : nil
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: spec.authorDID),
      handle: try Handle(handleString: spec.handle),
      displayName: spec.displayName,
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: viewer,
      labels: spec.authorLabels,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    return AppBskyFeedDefs.PostView(
      uri: postURI,
      cid: CIDString(CID.fromDAGCBOR(Data("\(postURI.uriString())-post".utf8))),
      author: author,
      record: .record(record),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: nil,
      indexedAt: ATProtocolDate(date: referenceNow),
      viewer: nil,
      labels: spec.postLabels,
      threadgate: nil,
      debug: nil
    )
  }

  private static func makeReplyRef(
    parent: ATProtocolURI?,
    root: ATProtocolURI?
  ) -> AppBskyFeedPost.ReplyRef? {
    parent.map { parentURI in
      let parentRef = ComAtprotoRepoStrongRef(
        uri: parentURI,
        cid: CIDString(CID.fromDAGCBOR(Data("\(parentURI.uriString())-cid".utf8)))
      )
      let rootURI = root ?? parentURI
      let rootRef = ComAtprotoRepoStrongRef(
        uri: rootURI,
        cid: CIDString(CID.fromDAGCBOR(Data("\(rootURI.uriString())-cid".utf8)))
      )
      return AppBskyFeedPost.ReplyRef(root: rootRef, parent: parentRef)
    }
  }

  static func threadItem(
    _ post: AppBskyFeedDefs.PostView,
    depth: Int,
    opThread: Bool = false,
    moreParents: Bool = false
  ) -> AppBskyUnspeccedGetPostThreadV2.ThreadItem {
    AppBskyUnspeccedGetPostThreadV2.ThreadItem(
      uri: post.uri,
      depth: depth,
      value: .appBskyUnspeccedDefsThreadItemPost(
        AppBskyUnspeccedDefs.ThreadItemPost(
          post: post,
          moreParents: moreParents,
          moreReplies: 0,
          opThread: opThread,
          opThreadPostIndex: nil,
          opThreadPostCount: nil,
          hiddenByThreadgate: false,
          mutedByViewer: false
        )
      )
    )
  }

  static func makeProfile(
    did: String,
    handle: String = "bot.bsky.social",
    displayName: String = "Food Tips Daily",
    description: String? = "Quick meal notes. Free tracker: t.me/example_bot?start=bsky_en24",
    website: String? = "https://t.me/example_bot?start=bsky_en24",
    labels: [ComAtprotoLabelDefs.Label]? = nil,
    isFollowedByViewer: Bool = false
  ) throws -> AppBskyActorDefs.ProfileViewDetailed {
    let followURI = try ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.follow/1")
    return AppBskyActorDefs.ProfileViewDetailed(
      did: try DID(didString: did),
      handle: try Handle(handleString: handle),
      displayName: displayName,
      description: description,
      pronouns: nil,
      website: website.map(URI.init(uriString:)),
      avatar: nil,
      banner: nil,
      followersCount: 32,
      followsCount: 1,
      postsCount: 3314,
      associated: nil,
      joinedViaStarterPack: nil,
      indexedAt: nil,
      createdAt: nil,
      viewer: isFollowedByViewer ? AppBskyActorDefs.ViewerState(following: followURI) : nil,
      labels: labels,
      pinnedPost: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
  }
}
