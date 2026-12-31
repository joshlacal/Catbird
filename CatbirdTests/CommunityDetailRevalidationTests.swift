import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Community reading revalidation", .timeLimit(.minutes(1)))
@MainActor
struct CommunityDetailRevalidationTests {
  private let identity = CommunityIdentity(viewerDID: "did:web:reader.test", catalogVersion: "A", communityID: 3)
  private let suiteName = "CommunityDetailRevalidationTests.\(UUID().uuidString)"
  private let uri: ATProtocolURI

  init() throws {
    uri = try ATProtocolURI(uriString: "at://did:web:publisher.test/app.bsky.feed.post/example")
  }

  private func detail(version: String = "A", withdrawn: Bool = false) throws -> BlueCatbirdIntelGetCommunity.Output {
    let publisher = try DID(didString: uri.authority)
    let member = BlueCatbirdIntelDefs.CommunityMemberRef(
      did: publisher, role: "anchor_creator", recommendedMode: "follow_all", whyPicked: "Posts about forests",
      rankScoreBps: 8000, repostShareBps: 0, mediaShareBps: 0, estimatedPostsPerWeek: 3, samplePostUri: uri)
    let community = BlueCatbirdIntelDefs.CommunitySummary(
      communityId: identity.communityID, title: "Forests", description: "Tree identification",
      sceneId: 1, sceneSlug: "trees", sceneTitle: "Trees", macroCategory: "science_nature",
      symbolName: "leaf", eligibleCount: 12, postCoherenceBps: 7000, socialCoherenceBps: 7000,
      curatedListTags: [], neighborCommunityIds: [], samplePostUris: withdrawn ? [] : [uri],
      sampleAccountDids: withdrawn ? [] : [publisher], feedGeneratorUris: [], starterPackUris: [])
    return .init(
      catalogVersion: version, community: community, members: withdrawn ? [] : [member],
      samplePosts: [], neighborCommunities: [])
  }

  private actor Catalog {
    private var responses: [BlueCatbirdIntelGetCommunity.Output]
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private let pauseFirst: Bool
    private(set) var cancelled = false

    init(_ responses: [BlueCatbirdIntelGetCommunity.Output], pauseFirst: Bool = false) {
      self.responses = responses
      self.pauseFirst = pauseFirst
    }

    func fetch(_ number: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
      guard !responses.isEmpty else { throw URLError(.timedOut) }
      let result = responses.removeFirst()
      if pauseFirst && !responses.isEmpty {
        await withCheckedContinuation { continuation in
          waiting = continuation
          observer?.resume()
        }
        cancelled = Task.isCancelled
      }
      return result
    }

    func waitForStart() async {
      if waiting == nil { await withCheckedContinuation { observer = $0 } }
    }

    func release() {
      waiting?.resume()
      waiting = nil
    }
  }

  private func model(
    _ catalog: Catalog, isActive: @escaping @MainActor () -> Bool = { true }
  ) throws -> CommunityDetailModel {
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    return CommunityDetailModel(
      id: identity, store: .init(defaults: defaults), hideDefaults: defaults, isActive: isActive,
      fetch: { try await catalog.fetch($0) })
  }

  @Test func backNavigationRequiresNewCatalogEvidenceEvenForAPublicPost() async throws {
    defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
    let page = try model(Catalog([detail(), detail(withdrawn: true)]))
    await page.load()
    let original = try #require(page.detail)
    let originalEpoch = page.epoch
    #expect(page.acceptsExamples(from: originalEpoch))
    #expect(CommunityVisibility.Request.detail(original).posts == [uri])
    #expect(page.updateExamples(.hide(uri.uriString()), from: originalEpoch))
    page.extraExamples = 3
    page.suspend()
    #expect(page.detail == nil)
    #expect(!page.acceptsExamples(from: originalEpoch))
    await page.load()
    let returned = try #require(page.detail)
    #expect(CommunityVisibility.Request.detail(returned).posts.isEmpty)
    #expect(CommunityVisibility.Request.detail(returned).people.isEmpty)
    #expect(!page.acceptsExamples(from: originalEpoch))
    #expect(page.acceptsExamples(from: page.epoch))
    #expect(page.hiddenExamples.contains(uri.uriString()))
    #expect(page.extraExamples == 3)
  }

  @Test func returningToADifferentCatalogNeverReusesTheOldReference() async throws {
    let page = try model(Catalog([detail(), detail(version: "B")]))
    await page.load()
    let originalEpoch = page.epoch
    page.suspend()
    await page.load()
    #expect(page.phase == .stale)
    #expect(page.detail == nil)
    #expect(!page.acceptsExamples(from: originalEpoch))
    #expect(!page.acceptsExamples(from: page.epoch))
  }

  @Test func directReloadAndOfflineReturnInvalidateEarlierHydration() async throws {
    let page = try model(Catalog([detail(), detail()]))
    await page.load()
    let originalEpoch = page.epoch
    await page.load()
    #expect(!page.acceptsExamples(from: originalEpoch))
    let beforeBackground = page.epoch
    page.suspend()
    await page.load()
    #expect(page.phase == .failed)
    #expect(page.detail == nil)
    #expect(!page.acceptsExamples(from: beforeBackground))
  }

  @Test func delayedOldCatalogResponseCannotRestoreWithdrawnPosts() async throws {
    let catalog = try Catalog([detail(), detail(withdrawn: true)], pauseFirst: true)
    let page = try model(catalog)
    let old = Task { await page.load() }
    await catalog.waitForStart()
    page.suspend()
    await page.load()
    let newEpoch = page.epoch
    await catalog.release()
    await old.value
    #expect(await catalog.cancelled)
    #expect(page.acceptsExamples(from: newEpoch))
    let returned = try #require(page.detail)
    #expect(CommunityVisibility.Request.detail(returned).posts.isEmpty)
  }

  @Test func revokedAccessCannotRenderCheckedDataOrCarryVisitStateToANewViewer() async throws {
    defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
    final class Access { var allowed = true }
    let access = Access()
    let page = try model(Catalog([detail()]), isActive: { access.allowed })
    await page.load()
    let originalEpoch = page.epoch
    #expect(page.updateExamples(.hide(uri.uriString()), from: originalEpoch))
    page.extraExamples = 3
    access.allowed = false
    #expect(!page.acceptsExamples(from: originalEpoch))
    await page.load()
    #expect(page.detail == nil)
    #expect(page.hiddenExamples.isEmpty)
    #expect(page.extraExamples == 0)
  }

  @Test func mediaOnlyExamplesNeedBothNativeRenderingAndCurrentApproval() throws {
    let settings = FeedTunerSettings(
      hideReplies: false, hideRepliesByUnfollowed: false, hideRepliesByLikeCount: nil,
      hideReposts: false, hideQuotePosts: false, hideNonPreferredLanguages: false, preferredLanguages: [],
      mutedUsers: [], blockedUsers: [], hideLinks: false, onlyTextPosts: false, onlyMediaPosts: false,
      hiddenPosts: [], currentUserDid: identity.viewerDID,
      moderationPolicy: ModerationPolicy(
        accountDID: identity.viewerDID, serverAdultContentEnabled: false,
        contentLabelPrefs: [], labelerDIDs: [], labelerDefinitions: [:], isConfirmed: true))
    let viewer = try #require(CommunityVisibility.Viewer(account: identity.viewerDID, settings: settings))
    let cid = CIDString(CID.fromDAGCBOR(Data("post".utf8)))
    let created = ATProtocolDate(date: Date())
    let mediaURL = URI(uriString: "https://media.test/example.jpg")
    let image = AppBskyEmbedGallery.ViewImage(
      thumbnail: mediaURL, fullsize: mediaURL, alt: "An oak", aspectRatio: .init(width: 5, height: 4))
    let video = AppBskyEmbedVideo.View(cid: cid, playlist: URI(uriString: "https://media.test/playlist.m3u8"))
    func sample(
      _ embed: AppBskyFeedDefs.PostViewEmbedUnion?, muted: Bool = false
    ) throws -> AppBskyFeedDefs.PostView {
      try .init(
        uri: uri, cid: cid,
        author: .init(
          did: DID(didString: uri.authority), handle: Handle(handleString: "publisher.test"),
          viewer: .init(muted: muted)),
        record: .record(AppBskyFeedPost(text: "", createdAt: created)), embed: embed, indexedAt: created)
    }
    var request = CommunityVisibility.Request(posts: [uri])
    for embed: AppBskyFeedDefs.PostViewEmbedUnion in [
      .appBskyEmbedVideoView(video), .appBskyEmbedGalleryView(.init(items: [.appBskyEmbedGalleryViewImage(image)]))
    ] {
      let lookup = try CommunityVisibility.Lookup(posts: .init(records: [sample(embed)]))
      request.rendersNativePosts = false
      #expect(lookup.resolve(request, viewer: viewer).posts.isEmpty)
      request.rendersNativePosts = true
      let native = lookup.resolve(request, viewer: viewer)
      #expect(native.posts.map(\.uri) == [uri.uriString()])
      #expect(native.postViews.map(\.uri) == [uri])
      #expect(native.examples(rendersNativePosts: true, isHidden: { _ in false }).count == 1)
      #expect(native.examples(rendersNativePosts: true, isHidden: { $0 == uri.uriString() }).isEmpty)
      #expect(native.examples(rendersNativePosts: false, isHidden: { _ in false }).isEmpty)
      let compact = CommunityVisibility.Resolved(posts: native.posts)
      #expect(compact.examples(rendersNativePosts: true, isHidden: { _ in false }).isEmpty)
      let muted = try sample(embed, muted: true)
      #expect(viewer.post(muted, rendersNativePosts: true) == nil)
    }
    let emptyGallery = try sample(.appBskyEmbedGalleryView(.init(items: [])))
    let noContent = try sample(nil)
    #expect(viewer.post(emptyGallery, rendersNativePosts: true) == nil)
    #expect(viewer.post(noContent, rendersNativePosts: true) == nil)
  }
}
