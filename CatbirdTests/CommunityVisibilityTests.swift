import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Community recommendation visibility")
struct CommunityVisibilityTests {
  private let account = "did:web:viewer.test"
  private let actor = "did:web:author.test"

  private func settings(
    confirmed: Bool = true, muted: Set<String> = [], blocked: Set<String> = [],
    hidden: Set<String> = [], words: [MutedWord] = []
  ) -> FeedTunerSettings {
    let policy = ModerationPolicy(
      accountDID: account, serverAdultContentEnabled: false, contentLabelPrefs: [],
      labelerDIDs: [], labelerDefinitions: [:], isConfirmed: confirmed)
    return FeedTunerSettings(
      mutedWords: words, hideReplies: false, hideRepliesByUnfollowed: false,
      hideRepliesByLikeCount: nil, hideReposts: false, hideQuotePosts: false,
      hideNonPreferredLanguages: false, preferredLanguages: [], mutedUsers: muted, blockedUsers: blocked,
      hideLinks: false, onlyTextPosts: false, onlyMediaPosts: false,
      hiddenPosts: hidden, currentUserDid: account, moderationPolicy: policy)
  }

  private func profile(
    _ did: String = "did:web:author.test", viewer: AppBskyActorDefs.ViewerState? = .init(),
    labels: [ComAtprotoLabelDefs.Label] = []
  ) throws -> AppBskyActorDefs.ProfileViewDetailed {
    try .init(
      did: DID(didString: did), handle: Handle(handleString: "author.test"), viewer: viewer, labels: labels)
  }

  private func author(_ did: String = "did:web:author.test") throws -> AppBskyActorDefs.ProfileViewBasic {
    try .init(did: DID(didString: did), handle: Handle(handleString: "author.test"), viewer: .init())
  }

  private func list(viewer: AppBskyGraphDefs.ListViewerState = .init()) throws -> AppBskyGraphDefs.ListViewBasic {
    try .init(
      uri: ATProtocolURI(uriString: "at://\(actor)/app.bsky.graph.list/example"),
      cid: CIDString(CID.fromDAGCBOR(Data("list".utf8))), name: "List",
      purpose: .appbskygraphdefsreferencelist, viewer: viewer)
  }

  @Test func requiresConfirmedCurrentViewerAndKnownRelationships() throws {
    #expect(CommunityVisibility.Viewer(account: account, settings: settings(confirmed: false)) == nil)
    #expect(CommunityVisibility.Viewer(account: actor, settings: settings()) == nil)
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    let list = try list()
    let block = try ATProtocolURI(uriString: "at://\(account)/app.bsky.graph.block/block")
    for state: AppBskyActorDefs.ViewerState? in [
      nil, .init(muted: true), .init(mutedByList: list), .init(blockedBy: true),
      .init(blocking: block), .init(blockingByList: list)
    ] {
      let person = try profile(viewer: state)
      #expect(viewer.profile(person) == nil)
    }
    let ownProfile = try profile(account)
    #expect(viewer.profile(ownProfile) == nil)
    let person = try profile()
    #expect(viewer.profile(person)?.did == actor)
    let follow = try ATProtocolURI(uriString: "at://\(account)/app.bsky.graph.follow/example")
    let followed = try profile(viewer: .init(following: follow))
    #expect(viewer.profile(followed)?.alreadyFollowing == true)
    for local in [settings(muted: [actor]), settings(blocked: [actor])] {
      let gate = try #require(CommunityVisibility.Viewer(account: account, settings: local))
      #expect(gate.profile(person) == nil)
    }
  }

  @Test func currentLabelsControlEligibilityWithoutAStickyDenial() throws {
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    for value in ["!hide", "!warn", "porn", "sexual", "graphic-media"] {
      let hidden = try profile(labels: [ModerationFixtures.accountLabel(value, name: "author")])
      #expect(viewer.profile(hidden) == nil)
    }
    let restored = try profile(labels: [
      ModerationFixtures.accountLabel("!hide", name: "author", neg: true),
      ModerationFixtures.accountLabel("!warn", name: "author", exp: .distantPast),
      ModerationFixtures.accountLabel("informational", name: "author")
    ])
    #expect(viewer.profile(restored) != nil)
  }

  @Test func checksEachPostAgainstItsActualRecordAndViewer() throws {
    let post = try ModerationFixtures.post(author: author())
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    #expect(viewer.post(post)?.authorDID == actor)
    let restricted = try ModerationFixtures.post(
      author: author(), labels: [ModerationFixtures.postLabel("!hide", name: "author")])
    #expect(viewer.post(restricted) == nil)
    let mismatched = AppBskyFeedDefs.PostView(
      uri: post.uri, cid: post.cid, author: try author("did:web:other.test"), record: post.record,
      indexedAt: post.indexedAt)
    #expect(viewer.post(mismatched) == nil)
    let words = [MutedWord(id: "1", value: "text", targets: ["content"], actorTarget: nil, expiresAt: nil)]
    for policies in [settings(words: words), settings(hidden: [post.uri.uriString()]), settings(muted: [actor])] {
      let gate = try #require(CommunityVisibility.Viewer(account: account, settings: policies))
      #expect(gate.post(post) == nil)
    }
  }

  @Test func aQuoteRequiresTheCurrentVisibleRevision() throws {
    let quoted = try ModerationFixtures.quotedRecord(author: author("did:web:quoted.test"))
    let parent = try ModerationFixtures.post(author: author(), quote: quoted, style: .withMedia)
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    let current = AppBskyFeedDefs.PostView(
      uri: quoted.uri, cid: quoted.cid, author: quoted.author, record: quoted.value, indexedAt: quoted.indexedAt)
    let stale = AppBskyFeedDefs.PostView(
      uri: quoted.uri, cid: parent.cid, author: quoted.author, record: quoted.value, indexedAt: quoted.indexedAt)
    #expect(viewer.post(parent) == nil)
    #expect(viewer.post(parent, quotes: [quoted.uri: stale]) == nil)
    let sample = try #require(viewer.post(parent, quotes: [quoted.uri: current]))
    #expect(sample.uri == parent.uri.uriString())
    let resolved = CommunityVisibility.Resolved(posts: [sample], postViews: [parent])
    #expect(resolved.examples(rendersNativePosts: true, isHidden: { _ in false }).count == 1)
    #expect(resolved.examples(rendersNativePosts: true, isHidden: { $0 == quoted.uri.uriString() }).isEmpty)
    #expect(resolved.examples(rendersNativePosts: false, isHidden: { $0 == quoted.uri.uriString() }).isEmpty)
    let blocked = try ModerationFixtures.post(author: author(), quote: quoted, style: .blocked)
    #expect(viewer.post(blocked, quotes: [quoted.uri: current]) == nil)
    let hidden = try #require(
      CommunityVisibility.Viewer(
        account: account, settings: settings(hidden: [quoted.uri.uriString()])))
    #expect(hidden.post(parent, quotes: [quoted.uri: current]) == nil)
  }

  @Test func feedMustBelongToItsVisibleCreator() throws {
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    func feed(_ owner: String, state: AppBskyActorDefs.ViewerState) throws -> AppBskyFeedDefs.GeneratorView {
      try .init(
        uri: ATProtocolURI(uriString: "at://\(actor)/app.bsky.feed.generator/example"),
        cid: CIDString(CID.fromDAGCBOR(Data("feed".utf8))), did: DID(didString: "did:web:feeds.test"),
        creator: .init(did: DID(didString: owner), handle: Handle(handleString: "author.test"), viewer: state),
        displayName: "Birds", indexedAt: ATProtocolDate(date: Date()))
    }
    let visible = try feed(actor, state: .init())
    let blocked = try feed(actor, state: .init(blockedBy: true))
    let mismatched = try feed("did:web:other.test", state: .init())
    #expect(viewer.feed(visible, title: "Group")?.uri == visible.uri.uriString())
    #expect(viewer.feed(blocked, title: "Group") == nil)
    #expect(viewer.feed(mismatched, title: "Group") == nil)
  }

  @Test func packRequiresTheCurrentBackingListAndHonorsOptOut() throws {
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    let optOut = try ATProtocolURI(uriString: "at://\(account)/app.bsky.graph.referencelistoptout/example")
    let source = try list()
    let now = ATProtocolDate(date: Date())
    let record = AppBskyGraphStarterpack(name: "Pack", list: source.uri, createdAt: now)
    func pack(_ list: AppBskyGraphDefs.ListViewBasic?) throws -> AppBskyGraphDefs.StarterPackView {
      try .init(
        uri: ATProtocolURI(uriString: "at://\(actor)/app.bsky.graph.starterpack/example"),
        cid: source.cid, record: .record(record), creator: author(), list: list, indexedAt: now)
    }
    let visible = try pack(source)
    #expect(viewer.starterPack(visible, title: "Birds")?.name == "Pack")
    let muted = try list(viewer: .init(muted: true))
    let declined = try list(viewer: .init(referenceListOptOut: optOut))
    for unavailable in [nil, muted, declined] {
      let candidate = try pack(unavailable)
      #expect(viewer.starterPack(candidate, title: "Birds") == nil)
    }
  }

  @Test func filtersUnrequestedAndAmbiguousIdentitiesBeforePublishing() throws {
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    let person = try profile()
    let extra = try profile("did:web:other.test")
    let request = CommunityVisibility.Request(people: [person.did, person.did])
    var lookup = CommunityVisibility.Lookup(people: .init(records: [extra, person]))
    #expect(lookup.resolve(request, viewer: viewer).people.map(\.did) == [actor])
    lookup.people.records.append(person)
    let unavailable = lookup.resolve(request, viewer: viewer)
    #expect(unavailable.people.isEmpty)
    #expect(!unavailable.peopleFailed)
    lookup.people.failed = true
    #expect(lookup.resolve(request, viewer: viewer).peopleFailed)
  }

  @Test func profileDenialAlsoWithholdsAnOlderSampleOfTheSameAuthor() throws {
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    let record = try ModerationFixtures.post(author: author())
    let request = CommunityVisibility.Request(posts: [record.uri], people: [record.author.did])
    let person = try profile(viewer: .init(blockedBy: true))
    let lookup = CommunityVisibility.Lookup(posts: .init(records: [record]), people: .init(records: [person]))
    let resolved = lookup.resolve(request, viewer: viewer)
    #expect(resolved.people.isEmpty)
    #expect(resolved.posts.isEmpty)
    #expect(resolved.postViews.isEmpty)
  }

  @Test @MainActor func cacheNeverAcceptsBlockedOrUnrequestedProfiles() async throws {
    let candidate = try DID(didString: actor)
    let denied = HydratedRecommendedProfile(
      did: actor, handle: "author.test", displayName: "Author", bio: "", isBlockedOrMuted: true)
    let other = HydratedRecommendedProfile(
      did: "did:web:other.test", handle: "other.test", displayName: "Other", bio: "")
    let store = SceneProfileStore { _ in [denied.did: denied, other.did: other] }
    await store.load([candidate])
    #expect(store.profilesByDID.isEmpty)
    #expect(store.profilesToFollow(for: [candidate]).isEmpty)
    #expect(CommunityVisibility.visibleProfile(other, for: actor) == nil)
  }

  @Test(arguments: [429, 503])
  func rateLimitsStopTheRemainingLookupsAndReachTheReview(_ status: Int) async throws {
    actor Recorder {
      var keys: [Int] = []
      func record(_ key: Int) { keys.append(key) }
    }
    let recorder = Recorder()
    let batch = await CommunityVisibility.batches(
      [1, 2, 3], size: 1, isCurrent: { true },
      fetch: { keys in
        await recorder.record(keys[0])
        if keys == [2] { throw ATProtoXRPCError(error: "ServiceError", statusCode: status) }
        return keys
      })
    #expect(batch.failed)
    #expect(batch.rateLimited == (status == 429))
    #expect(await recorder.keys == (status == 429 ? [1, 2] : [1, 2, 3]))
    #expect(batch.records == (status == 429 ? [1] : [1, 3]))
    let viewer = try #require(CommunityVisibility.Viewer(account: account, settings: settings()))
    let lookup = CommunityVisibility.Lookup(people: .init(failed: batch.failed, rateLimited: batch.rateLimited))
    let result = lookup.resolve(.init(people: []), viewer: viewer)
    #expect(result.peopleFailed)
    #expect(!result.feedsFailed)
    #expect(result.rateLimited == (status == 429))
  }

  @Test func staleContextDropsEarlierBatches() async {
    actor Context {
      var checks = 0
      func current() -> Bool {
        checks += 1
        return checks == 1
      }
    }
    let context = Context()
    let result = await CommunityVisibility.batches(
      [1, 2], size: 1, isCurrent: { await context.current() }, fetch: { $0 })
    #expect(result.failed)
    #expect(result.records.isEmpty)
  }

  @Test func distinctAuthorsComeFirstWithoutDuplicatingPosts() {
    func example(_ author: String, _ id: String) -> HydratedSamplePost {
      .init(uri: id, authorDID: author, authorHandle: "author.test", authorDisplayName: "Author", text: "Post")
    }
    let samples = [example("a", "1"), example("a", "2"), example("b", "3"), example("b", "3"), example("c", "4")]
    #expect(CommunityVisibility.diverseExamples(samples).map(\.uri) == ["1", "3", "4", "2"])
  }

  @Test func typedCommunityNotFoundIsDistinctFromAMissingGateway() {
    let missing = ATProtoError<BlueCatbirdIntelGetCommunity.Error>(
      error: .communityNotFound, message: nil, statusCode: 404)
    #expect(LiveCatbirdIntelligenceService.isMissingCommunity(missing))
    #expect(
      LiveCatbirdIntelligenceService.isMissingCommunity(
        ATProtoXRPCError(error: "CommunityNotFound", statusCode: 404)))
    #expect(
      !LiveCatbirdIntelligenceService.isMissingCommunity(
        ATProtoXRPCError(error: "UpstreamUnavailable", statusCode: 404)))
  }
}
