#if os(iOS)
import Foundation
import Petrel
import Testing
@testable import Catbird

// MARK: - Feed Row Test Posts

/// Fixture posts for native feed row tests, built like `FeedSnapshotUpdateTests.makePost`.
/// Extend `cachedPost` with more defaulted parameters rather than adding new builders.
@MainActor
enum FeedRowTestPosts {
  /// A timeline entry for one text post. The optional parameters switch on the
  /// features the native-row classifier looks at; every default is a plain post.
  /// `postKey` is the record key of the post's URI, so tests can tell two fixture posts apart.
  static func cachedPost(
      text: String = "Feed fixture", likeCount: Int = 0, displayName: String = "Fixture",
      langs: [String]? = nil, withImageEmbed: Bool = false, embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil,
      asReply: Bool = false, replyWithGrandparent: Bool = false, replyParentNotFound: Bool = false,
      replyParentBlocked: Bool = false, replyParentEmbed: AppBskyFeedDefs.PostViewEmbedUnion? = nil,
      replyParentSelfDeclaredBot: Bool = false,
      replyParentText: String = "Parent post body", replyParentLangs: [String] = ["en"],
      asRepost: Bool = false, asPin: Bool = false, tags: [String]? = nil, topic: String? = nil, pronouns: String? = nil,
      selfDeclaredBot: Bool = false, pinned: Bool = false, authorBlockedViewer: Bool = false,
      authorIsLive: Bool = false, facets: [AppBskyRichtextFacet]? = nil, postKey: String = "one",
      authorDID: String = "did:plc:fixture", liked: Bool = false, reposted: Bool = false,
      handle: String = "author.test", replyCount: Int = 0, repostCount: Int = 0,
      createdAt: Date = Date(timeIntervalSince1970: 0), avatar: String? = nil, bookmarked: Bool? = nil
  ) throws -> CachedFeedViewPost {
    let did = try DID(didString: authorDID)
    let viewer = authorBlockedViewer ? AppBskyActorDefs.ViewerState(blockedBy: true) : nil
    let labels = selfDeclaredBot
      ? [ComAtprotoLabelDefs.Label(
        src: did, uri: URI(uriString: did.didString()), val: "bot", cts: ATProtocolDate(date: Date(timeIntervalSince1970: 0)))]
      : nil
    let status = authorIsLive
      ? AppBskyActorDefs.StatusView(
        status: "app.bsky.actor.status#live", record: .data(.null), isActive: true)
      : nil
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: did, handle: try Handle(handleString: handle), displayName: displayName,
      pronouns: pronouns, avatar: avatar.map { URI(uriString: $0) }, associated: nil, viewer: viewer, labels: labels,
      createdAt: nil, verification: nil, status: status, debug: nil)
    let resolvedEmbed = embed ?? (withImageEmbed ? imageEmbed : nil)
    let post = try postView(
      uri: "at://did:plc:fixture/app.bsky.feed.post/\(postKey)", text: text, likeCount: likeCount,
        author: author, langs: langs, tags: tags, topic: topic, facets: facets,
      embed: resolvedEmbed,
      viewerState: viewerState(liked: liked, reposted: reposted, pinned: pinned, postKey: postKey, bookmarked: bookmarked),
      replyCount: replyCount, repostCount: repostCount, createdAt: createdAt)

    var reply: AppBskyFeedDefs.ReplyRef?
    if asReply {
      let parentURI = "at://did:plc:parent/app.bsky.feed.post/\(postKey)-parent"
      let parentDID = try DID(didString: "did:plc:parent")
      let parentLabels = replyParentSelfDeclaredBot
        ? [ComAtprotoLabelDefs.Label(
          src: parentDID, uri: URI(uriString: parentDID.didString()), val: "bot",
          cts: ATProtocolDate(date: Date(timeIntervalSince1970: 0)))]
        : nil
      let parentAuthor = AppBskyActorDefs.ProfileViewBasic(
        did: parentDID, handle: try Handle(handleString: "parent.test"), displayName: "Parent Author",
        pronouns: nil, avatar: nil, associated: nil, viewer: nil, labels: parentLabels,
        createdAt: nil, verification: nil, status: nil, debug: nil)
      let grandparent: AppBskyActorDefs.ProfileViewBasic?
      if replyWithGrandparent {
        let grandparentDID = try DID(didString: "did:plc:grandparent")
        grandparent = AppBskyActorDefs.ProfileViewBasic(
          did: grandparentDID, handle: try Handle(handleString: "grandparent.test"), displayName: "Grandparent Author",
          pronouns: nil, avatar: nil, associated: nil, viewer: nil, labels: nil,
          createdAt: nil, verification: nil, status: nil, debug: nil)
      } else {
        grandparent = nil
      }
      let parentUnion: AppBskyFeedDefs.ReplyRefParentUnion
      let rootUnion: AppBskyFeedDefs.ReplyRefRootUnion
      if replyParentNotFound {
        let notFound = AppBskyFeedDefs.NotFoundPost(uri: try ATProtocolURI(uriString: parentURI), notFound: true)
        parentUnion = .appBskyFeedDefsNotFoundPost(notFound)
        rootUnion = .appBskyFeedDefsNotFoundPost(notFound)
      } else if replyParentBlocked {
        let blocked = AppBskyFeedDefs.BlockedPost(
          uri: try ATProtocolURI(uriString: parentURI), blocked: true,
          author: AppBskyFeedDefs.BlockedAuthor(did: parentDID, viewer: nil))
        parentUnion = .appBskyFeedDefsBlockedPost(blocked)
        rootUnion = .appBskyFeedDefsBlockedPost(blocked)
      } else {
        let parent = try postView(
            uri: parentURI, text: replyParentText, likeCount: 3,
            author: parentAuthor, langs: replyParentLangs, tags: nil, facets: nil, embed: replyParentEmbed,
            viewerState: nil,
          replyCount: 2, repostCount: 1, createdAt: Date(timeIntervalSince1970: 0))
        parentUnion = .appBskyFeedDefsPostView(parent)
        rootUnion = .appBskyFeedDefsPostView(parent)
      }
      reply = AppBskyFeedDefs.ReplyRef(root: rootUnion, parent: parentUnion, grandparentAuthor: grandparent)
    }
    var reason: AppBskyFeedDefs.FeedViewPostReasonUnion?
    if asRepost {
      reason = .appBskyFeedDefsReasonRepost(
        AppBskyFeedDefs.ReasonRepost(by: author, indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0))))
    } else if asPin {
      reason = .appBskyFeedDefsReasonPin(AppBskyFeedDefs.ReasonPin())
    }
    let decoded = AppBskyFeedDefs.FeedViewPost(
      post: post, reply: reply, reason: reason, feedContext: nil, reqId: nil)
    return try #require(CachedFeedViewPost(from: decoded, feedType: "timeline"))
  }

  /// A timeline entry whose post record is not an `app.bsky.feed.post`.
  static func cachedPostWithForeignRecord() throws -> CachedFeedViewPost {
    let source = try cachedPost()
    let item = try source.feedViewPost
    let post = item.post
    let foreign = AppBskyFeedDefs.PostView(
      uri: post.uri, cid: post.cid, author: post.author, record: .data(.string("not a post record")),
      embed: nil, bookmarkCount: nil, replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: nil,
      indexedAt: post.indexedAt, viewer: nil, labels: nil, threadgate: nil, debug: nil)
    let decoded = AppBskyFeedDefs.FeedViewPost(
      post: foreign, reply: nil, reason: nil, feedContext: nil, reqId: nil)
    return try #require(CachedFeedViewPost(from: decoded, feedType: "timeline"))
  }

  // MARK: - Builders

  /// The viewer's state on the fixture post: liked and reposted with record URIs, pinned.
  private static func viewerState(
    liked: Bool, reposted: Bool, pinned: Bool, postKey: String, bookmarked: Bool? = nil
  ) throws -> AppBskyFeedDefs.ViewerState? {
    guard liked || reposted || pinned || bookmarked != nil else { return nil }
    return AppBskyFeedDefs.ViewerState(
      repost: reposted ? try ATProtocolURI(uriString: "at://did:plc:viewer/app.bsky.feed.repost/\(postKey)") : nil,
      like: liked ? try ATProtocolURI(uriString: "at://did:plc:viewer/app.bsky.feed.like/\(postKey)") : nil,
      bookmarked: bookmarked, pinned: pinned ? true : nil)
  }

  static let imageEmbed: AppBskyFeedDefs.PostViewEmbedUnion = imagesEmbed(count: 1)

  static func imagesEmbed(count: Int, alt: String = "An image") -> AppBskyFeedDefs.PostViewEmbedUnion {
    let images = (0..<count).map { index in
      AppBskyEmbedImages.ViewImage(
        thumb: URI(uriString: "https://cdn.example.test/thumb-\(index).jpg"),
        fullsize: URI(uriString: "https://cdn.example.test/full-\(index).jpg"),
        alt: alt,
        aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 4, height: 3)
      )
    }
    return .appBskyEmbedImagesView(AppBskyEmbedImages.View(images: images))
  }

  static func galleryEmbed(count: Int = 6) -> AppBskyFeedDefs.PostViewEmbedUnion {
    let items = (0..<count).map { index in
      AppBskyEmbedGallery.ViewItemsUnion.appBskyEmbedGalleryViewImage(
        AppBskyEmbedGallery.ViewImage(
          thumbnail: URI(uriString: "https://cdn.example.test/gallery-thumb-\(index).jpg"),
          fullsize: URI(uriString: "https://cdn.example.test/gallery-full-\(index).jpg"),
          alt: index == 0 ? "Gallery photo 1" : "",
          aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 1080, height: 1350)
        )
      )
    }
    return .appBskyEmbedGalleryView(AppBskyEmbedGallery.View(items: items))
  }

  static func videoEmbed() -> AppBskyFeedDefs.PostViewEmbedUnion {
    .appBskyEmbedVideoView(
      AppBskyEmbedVideo.View(
        cid: CIDString(CID.fromDAGCBOR(Data("video-fixture".utf8))),
        playlist: URI(uriString: "https://video.example.test/playlist.m3u8"),
        thumbnail: URI(uriString: "https://video.example.test/thumb.jpg"),
        alt: nil,
        aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 16, height: 9),
        presentation: nil
      )
    )
  }

  static func externalEmbed(
    uri: String = "https://example.com/article/1",
    title: String = "Example Article Title",
    description: String = "A concise summary of the linked article.",
    thumb: String? = "https://cdn.example.test/link-thumb.jpg",
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) -> AppBskyFeedDefs.PostViewEmbedUnion {
    .appBskyEmbedExternalView(
      AppBskyEmbedExternal.View(
        external: AppBskyEmbedExternal.ViewExternal(
          uri: URI(uriString: uri),
          title: title,
          description: description,
          thumb: thumb.map { URI(uriString: $0) },
          labels: labels
        )
      )
    )
  }

    static func quoteEmbed(
      text: String = "Quoted post body text",
      authorDisplayName: String = "Quoted Author",
      authorHandle: String = "quoted.test",
      mutedAuthor: Bool = false,
      withImage: Bool = false,
      withExternal: Bool = false,
      externalURI: String = "https://example.org/quoted-article",
      withVideo: Bool = false,
      galleryCount: Int? = nil,
      galleryBesideRecord: Bool = false,
      labels: [ComAtprotoLabelDefs.Label]? = nil
    ) throws -> AppBskyFeedDefs.PostViewEmbedUnion {
    let did = try DID(didString: "did:plc:quotedauthor")
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: did,
      handle: try Handle(handleString: authorHandle),
      displayName: authorDisplayName,
      pronouns: nil, avatar: nil, associated: nil,
      viewer: mutedAuthor ? AppBskyActorDefs.ViewerState(muted: true) : nil,
      labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil
    )
    let record = AppBskyFeedPost(
      text: text, entities: nil, facets: nil, reply: nil, embed: nil, langs: nil, labels: nil,
      tags: nil, createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0)))
    var nestedEmbeds: [AppBskyEmbedRecord.ViewRecordEmbedsUnion]?
      if let galleryCount {
        nestedEmbeds = [try quotedGallery(count: galleryCount, besideRecord: galleryBesideRecord)]
      } else if withVideo {
      nestedEmbeds = [.appBskyEmbedVideoView(
        AppBskyEmbedVideo.View(
          cid: CIDString(CID.fromDAGCBOR(Data("quoted-video".utf8))),
          playlist: URI(uriString: "https://video.example.test/q.m3u8"),
          thumbnail: nil, alt: nil, aspectRatio: nil, presentation: nil))]
    } else if withImage {
      nestedEmbeds = [.appBskyEmbedImagesView(
        AppBskyEmbedImages.View(images: [
          AppBskyEmbedImages.ViewImage(
            thumb: URI(uriString: "https://cdn.example.test/quoted-thumb.jpg"),
            fullsize: URI(uriString: "https://cdn.example.test/quoted-full.jpg"),
            alt: "Quoted photo", aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 4, height: 3))
        ]))]
    } else if withExternal {
      nestedEmbeds = [.appBskyEmbedExternalView(
        AppBskyEmbedExternal.View(
          external: AppBskyEmbedExternal.ViewExternal(
                uri: URI(uriString: externalURI),
            title: "Quoted External Article",
            description: "Summary inside a quoted link card.",
            thumb: URI(uriString: "https://cdn.example.test/quoted-link-thumb.jpg")
          )))]
    }
    let viewRecord = AppBskyEmbedRecord.ViewRecord(
      uri: try ATProtocolURI(uriString: "at://did:plc:quotedauthor/app.bsky.feed.post/q1"),
      cid: CIDString(CID.fromDAGCBOR(Data("quoted-cid".utf8))),
      author: author,
      value: .record(record),
      labels: labels,
      replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: 0,
      embeds: nestedEmbeds,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0))
    )
    return .appBskyEmbedRecordView(
      AppBskyEmbedRecord.View(record: .appBskyEmbedRecordViewRecord(viewRecord))
    )
  }

    private static func quotedGallery(
      count: Int, besideRecord: Bool
    ) throws -> AppBskyEmbedRecord.ViewRecordEmbedsUnion {
      guard case .appBskyEmbedGalleryView(let gallery) = galleryEmbed(count: count) else {
        fatalError("Failed to construct quoted gallery fixture")
      }
      guard besideRecord, case .appBskyEmbedRecordView(let inner) = try quoteEmbed(text: "Inner quote") else {
        return .appBskyEmbedGalleryView(gallery)
      }
      return .appBskyEmbedRecordWithMediaView(
        AppBskyEmbedRecordWithMedia.View(record: inner, media: .appBskyEmbedGalleryView(gallery)))
    }

  static func recordWithMediaEmbed(
    imageCount: Int = 1,
    quoteText: String = "Quoted alongside media"
  ) throws -> AppBskyFeedDefs.PostViewEmbedUnion {
    guard case .appBskyEmbedImagesView(let imagesView) = imagesEmbed(count: imageCount),
          case .appBskyEmbedRecordView(let recordView) = try quoteEmbed(text: quoteText) else {
      fatalError("Failed to construct recordWithMedia fixture")
    }
    return .appBskyEmbedRecordWithMediaView(
      AppBskyEmbedRecordWithMedia.View(
        record: recordView,
        media: .appBskyEmbedImagesView(imagesView)
      )
    )
  }

    static func recordWithExternalEmbed(uri: String) throws -> AppBskyFeedDefs.PostViewEmbedUnion {
      guard case .appBskyEmbedExternalView(let externalView) = externalEmbed(uri: uri),
        case .appBskyEmbedRecordView(let recordView) = try quoteEmbed()
      else {
        fatalError("Failed to construct recordWithMedia fixture")
      }
      return .appBskyEmbedRecordWithMediaView(
        AppBskyEmbedRecordWithMedia.View(record: recordView, media: .appBskyEmbedExternalView(externalView)))
    }

  private static func postView(
      uri: String, text: String, likeCount: Int, author: AppBskyActorDefs.ProfileViewBasic,
      langs: [String]?, tags: [String]?, topic: String? = nil, facets: [AppBskyRichtextFacet]?,
      embed: AppBskyFeedDefs.PostViewEmbedUnion?,
      viewerState: AppBskyFeedDefs.ViewerState?, replyCount: Int, repostCount: Int, createdAt: Date
  ) throws -> AppBskyFeedDefs.PostView {
    let record = AppBskyFeedPost(
      text: text, entities: nil, facets: facets, reply: nil, embed: nil,
      langs: langs?.map { LanguageCodeContainer(languageCode: $0) }, labels: nil, tags: tags,
        topic: topic.map { AppBskyFeedPost.Topic(value: $0) },
      createdAt: ATProtocolDate(date: createdAt))
    return AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: uri),
      cid: CIDString(CID.fromDAGCBOR(Data(uri.utf8))), author: author,
      record: .record(record), embed: embed, bookmarkCount: nil,
      replyCount: replyCount, repostCount: repostCount, likeCount: likeCount, quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0)),
      viewer: viewerState, labels: nil, threadgate: nil, debug: nil)
  }

  /// Content signature of the fixed fixture post.
  static func signature() throws -> FeedPostContentSignature {
    FeedPostContentSignature(try cachedPost())
  }
}
#endif
