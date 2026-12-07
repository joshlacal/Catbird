import Foundation
import Petrel
import Testing
@testable import Catbird

struct AskCatbirdEntityRegistryTests {
  private let viewerDID = "did:plc:viewer123"

  @Test func assignsPrefixNamespacedRefsAndHoldsMoreThanThreeEntitiesForProvenance() throws {
    let postRefs = AskCatbirdPostRefs()
    let registry = AskCatbirdEntityRegistry(postRefs: postRefs)

    let post = try makePostView(rkey: "p1", text: "Hello world")
    let postEntity = registry.register(post: post)
    #expect(postEntity.ref == "p1")
    #expect(postEntity.kind == .post)
    #expect(postRefs.uri(for: "p1") == post.uri.uriString())
    // Author was also registered as u1
    #expect(registry.entity(forID: post.author.did.didString())?.ref == "u1")

    // Register 5 feeds -> all 5 stay stored in registry (unbounded by 3-card UI display cap).
    for i in 1...5 {
      let feed = try makeFeedView(rkey: "feed\(i)", name: "Feed \(i)")
      let entity = registry.register(feed: feed)
      #expect(entity.ref == "f\(i)")
      #expect(entity.kind == .feed)
    }
    #expect(registry.entity(forRef: "f4")?.title == "Feed 4")
    #expect(registry.entity(forRef: "f5")?.title == "Feed 5")
    #expect(registry.allEntities().filter { $0.kind == .feed }.count == 5)

    // Register curated list -> l1; starter pack -> sp1.
    let curated = try makeListView(rkey: "curated", name: "Swift Devs", purpose: .appbskygraphdefscuratelist)
    let listEntity = try #require(registry.register(list: curated))
    #expect(listEntity.ref == "l1")
    #expect(listEntity.kind == .list)
    #expect(listEntity.viewerState?.isCuratedList == true)

    let pack = try makeStarterPackView(rkey: "pack1", name: "iOS Pack")
    let packEntity = registry.register(starterPack: pack)
    #expect(packEntity.ref == "sp1")
    #expect(packEntity.kind == .starterPack)
  }

  @Test func refusesModerationAndReferenceLists() throws {
    let registry = AskCatbirdEntityRegistry()
    let modlist = try makeListView(rkey: "mod1", name: "Blocklist", purpose: .appbskygraphdefsmodlist)
    let reflist = try makeListView(rkey: "ref1", name: "Ref List", purpose: .appbskygraphdefsreferencelist)

    #expect(registry.register(list: modlist) == nil)
    #expect(registry.register(list: reflist) == nil)
    #expect(registry.entity(forID: modlist.uri.uriString()) == nil)
    #expect(registry.entity(forID: reflist.uri.uriString()) == nil)
    #expect(registry.allEntities().isEmpty)
  }

  @Test func failsClosedOnModeratedPostThumbnailsAndPreservesSrcValLabelTuples() throws {
    let registry = AskCatbirdEntityRegistry()
    let labelerDID = "did:plc:ar7c4by46qjdydhdevvrndac"
    let thumbEmbed = AppBskyFeedDefs.PostViewEmbedUnion.appBskyEmbedImagesView(
      .init(images: [
        .init(
          thumb: URI(uriString: "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:x/bafk@jpeg"),
          fullsize: URI(uriString: "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:x/bafk@jpeg"),
          alt: "Photo"
        )
      ])
    )

    // Clean post keeps thumbnailURL.
    let cleanPost = try makePostView(rkey: "clean", text: "Clean photo", embed: thumbEmbed, labels: nil)
    let cleanEntity = registry.register(post: cleanPost)
    #expect(cleanEntity.thumbnailURL != nil)
    #expect(cleanEntity.moderationLabels == nil)

    // Non-negated moderation label omits thumbnailURL fail-closed and preserves (src, val).
    let warnLabel = ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: labelerDID),
      uri: URI(uriString: "at://did:plc:author/app.bsky.feed.post/moderated"),
      cid: nil,
      val: "graphic-media",
      neg: false,
      cts: timestamp,
      exp: nil,
      sig: nil
    )
    let negatedLabel = ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: labelerDID),
      uri: URI(uriString: "at://did:plc:author/app.bsky.feed.post/moderated"),
      cid: nil,
      val: "porn",
      neg: true,
      cts: timestamp,
      exp: nil,
      sig: nil
    )
    let moderatedPost = try makePostView(
      rkey: "moderated",
      text: "Moderated photo",
      embed: thumbEmbed,
      labels: [warnLabel, negatedLabel]
    )
    let moderatedEntity = registry.register(post: moderatedPost)
    #expect(moderatedEntity.thumbnailURL == nil)
    #expect(moderatedEntity.moderationLabels == [CopilotModerationLabel(src: labelerDID, val: "graphic-media")])

    // Re-registering an existing clean post with new labels merges labels AND clears thumbnailURL fail-closed.
    let cleanPostNowLabeled = try makePostView(
      rkey: "clean",
      text: "Clean photo",
      embed: thumbEmbed,
      labels: [warnLabel]
    )
    let relabeled = registry.register(post: cleanPostNowLabeled)
    #expect(relabeled.thumbnailURL == nil)
    #expect(relabeled.moderationLabels == [CopilotModerationLabel(src: labelerDID, val: "graphic-media")])

    // Re-registering with an additional label unions labels without dropping prior ones.
    let secondLabel = ComAtprotoLabelDefs.Label(
      ver: 1,
      src: try DID(didString: labelerDID),
      uri: URI(uriString: "at://did:plc:author/app.bsky.feed.post/clean"),
      cid: nil,
      val: "nudity",
      neg: false,
      cts: timestamp,
      exp: nil,
      sig: nil
    )
    let merged = registry.register(post: try makePostView(rkey: "clean", text: "Clean photo", embed: thumbEmbed, labels: [secondLabel]))
    #expect(merged.thumbnailURL == nil)
    #expect(Set(merged.moderationLabels ?? []) == Set([
      CopilotModerationLabel(src: labelerDID, val: "graphic-media"),
      CopilotModerationLabel(src: labelerDID, val: "nudity")
    ]))

    // seed(fromHistory:) clears any stale thumbnailURL when moderationLabels is non-empty.
    let historyRegistry = AskCatbirdEntityRegistry()
    let stalePersisted = CopilotEntity(
      id: "at://did:plc:alice/app.bsky.feed.post/hist1",
      kind: .post,
      title: "Alice",
      thumbnailURL: URL(string: "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:x/bafk@jpeg"),
      moderationLabels: [CopilotModerationLabel(src: labelerDID, val: "graphic-media")]
    )
    historyRegistry.seed(fromHistory: [CopilotStoredTurn(role: .assistant, text: "hi", entities: [stalePersisted])])
    let seeded = try #require(historyRegistry.entity(forID: stalePersisted.id))
    #expect(seeded.thumbnailURL == nil)
    #expect(seeded.moderationLabels == [CopilotModerationLabel(src: labelerDID, val: "graphic-media")])
  }

  // MARK: - Fixtures

  private var timestamp: ATProtocolDate { ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)) }

  private func cid() throws -> CID {
    try CID.parse("bafyreie5cvw4ly5exbmswkevvohgmc4uh5u5axhmxj3apcgu5wmlmj7x7i")
  }

  private func makeAuthor(did: String = "did:plc:alice", handle: String = "alice.bsky.social") throws -> AppBskyActorDefs.ProfileViewBasic {
    try AppBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: "Alice",
      avatar: URI(uriString: "https://cdn.bsky.app/img/avatar/plain/\(did)/bafk@jpeg")
    )
  }

  private func makeProfileView(did: String = "did:plc:alice", handle: String = "alice.bsky.social") throws -> AppBskyActorDefs.ProfileView {
    try AppBskyActorDefs.ProfileView(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: "Alice"
    )
  }

  private func makePostView(
    rkey: String,
    text: String,
    embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil,
    labels: [ComAtprotoLabelDefs.Label]? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    try AppBskyFeedDefs.PostView(
      uri: ATProtocolURI(uriString: "at://did:plc:alice/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(cid()),
      author: makeAuthor(),
      record: .knownType(AppBskyFeedPost(text: text, createdAt: timestamp)),
      embed: embed,
      indexedAt: timestamp,
      labels: labels
    )
  }

  private func makeFeedView(rkey: String, name: String) throws -> AppBskyFeedDefs.GeneratorView {
    try AppBskyFeedDefs.GeneratorView(
      uri: ATProtocolURI(uriString: "at://did:plc:alice/app.bsky.feed.generator/\(rkey)"),
      cid: CIDString(cid()),
      did: DID(didString: "did:plc:alice"),
      creator: makeProfileView(),
      displayName: name,
      description: "Great feed",
      likeCount: 42,
      indexedAt: timestamp
    )
  }

  private func makeListView(rkey: String, name: String, purpose: AppBskyGraphDefs.ListPurpose) throws -> AppBskyGraphDefs.ListView {
    try AppBskyGraphDefs.ListView(
      uri: ATProtocolURI(uriString: "at://\(viewerDID)/app.bsky.graph.list/\(rkey)"),
      cid: CIDString(cid()),
      creator: makeProfileView(did: viewerDID, handle: "viewer.bsky.social"),
      name: name,
      purpose: purpose,
      description: "List desc",
      listItemCount: 12,
      indexedAt: timestamp
    )
  }

  private func makeStarterPackView(rkey: String, name: String) throws -> AppBskyGraphDefs.StarterPackView {
    let record = AppBskyGraphStarterpack(
      name: name,
      description: "Great pack",
      list: try ATProtocolURI(uriString: "at://did:plc:alice/app.bsky.graph.list/packlist"),
      createdAt: timestamp
    )
    return try AppBskyGraphDefs.StarterPackView(
      uri: ATProtocolURI(uriString: "at://did:plc:alice/app.bsky.graph.starterpack/\(rkey)"),
      cid: CIDString(cid()),
      record: .knownType(record),
      creator: makeAuthor(),
      joinedWeekCount: 4,
      joinedAllTimeCount: 99,
      indexedAt: timestamp
    )
  }
}
