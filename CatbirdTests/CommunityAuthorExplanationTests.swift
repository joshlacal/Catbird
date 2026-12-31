import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Community author explanations")
struct CommunityAuthorExplanationTests {
  private let account = "did:web:otter.test"
  private let checkedAt = Date(timeIntervalSince1970: 1_800_000_000)

  #if DEBUG
    @Test func authorFixtureRequiresTheIsolatedNativeScreen() throws {
      let native = CommunityNativeExampleFixture.screen
      let flags = [OnboardingIntelligenceUIFixture.launchArgument, "--intel-offline", "--intel-own-example"]
      func viewer(_ arguments: [String], screen: String, injected: Bool = false) throws -> String {
        try CommunityRelaunchFixture.viewer(arguments: arguments, screen: screen, injected: injected)
      }
      let author = try viewer(flags, screen: native)
      #expect(author == "did:plc:showcasehome1")
      #expect(throws: URLError.self) { try viewer(flags, screen: "directory") }
      #expect(throws: URLError.self) { try viewer(flags, screen: native, injected: true) }
      for extra in [
        "--intel-origin=https://example.invalid", "--intel-debug-viewer-did=did:web:reader.test",
        "--intel-review-relaunch=clear", "--intel-offline-relaunch=\(UUID().uuidString)"
      ] {
        #expect(throws: URLError.self) { try viewer(flags + [extra], screen: native) }
      }
      for removed in [flags[0], flags[1]] {
        #expect(throws: URLError.self) { try viewer(flags.filter { $0 != removed }, screen: native) }
      }
    }
  #endif

  private func check(
    viewer: String = "did:web:otter.test", suspended: Bool = false, policy: UInt64 = 1, epoch: UInt64 = 1
  ) -> CommunityReadingState.Key {
    .init(
      revision: .init(
        account: viewer, suspended: suspended, ageRevision: 1, policy: policy, loadingDefinitions: false,
        labelers: [], muted: [], blocked: [], hidden: [], words: [], languages: [],
        filterLanguage: false, hideGated: false),
      epoch: epoch)
  }

  private func verifiedPost() throws -> (HydratedSamplePost, CommunityVisibility.Resolved) {
    let post = try ModerationFixtures.post(author: ModerationFixtures.profile("otter"))
    let sample = HydratedSamplePost(
      uri: post.uri.uriString(), authorDID: account, authorHandle: "otter.test", authorDisplayName: "Otter",
      text: "A sample")
    return (sample, .init(posts: [sample], postViews: [post]))
  }

  @Test func explanationRequiresTheCurrentAuthorsVerifiedRecord() throws {
    let (sample, content) = try verifiedPost()
    let page = CommunityIdentity(viewerDID: account, catalogVersion: "v1", communityID: 0)
    let other = CommunityIdentity(viewerDID: "did:web:reader.test", catalogVersion: "v1", communityID: 0)
    func explain(
      _ resolved: CommunityVisibility.Resolved, _ target: CommunityIdentity, _ key: CommunityReadingState.Key
    )
      -> CommunityAuthorExplanation?
    {
      CommunityAuthorExplanation(post: sample, content: resolved, page: target, key: key, checkedAt: checkedAt)
    }
    let explanation = try #require(explain(content, page, check()))
    #expect(explanation.checkedAt == checkedAt)
    #expect(explanation.id == sample.uri)
    #expect(explain(content, page, check(suspended: true)) == nil)
    #expect(explain(content, page, check(viewer: other.viewerDID)) == nil)
    #expect(explain(content, other, check(viewer: other.viewerDID)) == nil)
    #expect(explain(.init(posts: [sample]), page, check()) == nil)
    #expect(explain(.init(postViews: content.postViews), page, check()) == nil)
    var removed = content
    removed.removeDeletedExamples([sample.uri])
    #expect(explain(removed, page, check()) == nil)
  }

  @Test func aMatchingAuthorDoesNotProveOwnershipOfAnotherAccountsRecord() throws {
    let post = try ModerationFixtures.post(author: ModerationFixtures.profile("otter"))
    let uri = try ATProtocolURI(uriString: "at://did:web:reader.test/app.bsky.feed.post/fake")
    let mismatched = AppBskyFeedDefs.PostView(
      uri: uri, cid: post.cid, author: post.author, record: post.record, indexedAt: post.indexedAt)
    let sample = HydratedSamplePost(
      uri: uri.uriString(), authorDID: account, authorHandle: "otter.test", authorDisplayName: "Otter",
      text: "A sample")
    let explanation = CommunityAuthorExplanation(
      post: sample, content: .init(posts: [sample], postViews: [mismatched]),
      page: .init(viewerDID: account, catalogVersion: "v1", communityID: 0), key: check(), checkedAt: checkedAt)
    #expect(explanation == nil)
  }

  @Test func anOlderExplanationCannotSurviveAVisibilityOrCatalogChange() throws {
    let (sample, content) = try verifiedPost()
    func explain(_ key: CommunityReadingState.Key, version: String = "v1") throws -> CommunityAuthorExplanation {
      let page = CommunityIdentity(viewerDID: account, catalogVersion: version, communityID: 1)
      return try #require(
        CommunityAuthorExplanation(post: sample, content: content, page: page, key: key, checkedAt: checkedAt))
    }
    let original = try explain(check())
    let current = try explain(check())
    let policy = try explain(check(policy: 2))
    let refreshed = try explain(check(epoch: 2))
    let catalog = try explain(check(), version: "v2")
    #expect(original == current)
    #expect(original != policy)
    #expect(original != refreshed)
    #expect(original != catalog)
  }

  @Test func recommendationLinkTargetsTheExistingAccountControl() {
    let destination = CommunityAuthorExplanation.recommendations
    #expect(destination.screen == .visibility)
    #expect(destination.control?.rawValue == "privacy.algorithmicVisibility")
    #expect(SettingsCatalog.entries.contains { $0.target == destination })
  }
}

extension CommunityAuthorExplanationTests {
  private typealias Post = AppBskyFeedDefs.PostView
  private typealias Profile = AppBskyActorDefs.ProfileViewDetailed
  private typealias Viewer = CommunityVisibility.Viewer

  private func viewer(
    account: String = "did:web:otter.test", muted: Set<String> = [], hidden: Set<String> = [],
    words: [MutedWord] = [], shadows: PostShadowManager? = nil, hideReplyGatedPosts: Bool = false
  ) throws -> Viewer {
    let policy = ModerationPolicy(
      accountDID: account, serverAdultContentEnabled: false, contentLabelPrefs: [],
      labelerDIDs: [], labelerDefinitions: [:], isConfirmed: true)
    let settings = FeedTunerSettings(
      mutedWords: words, hideReplies: false, hideRepliesByUnfollowed: false,
      hideRepliesByLikeCount: nil, hideReposts: false, hideQuotePosts: false,
      hideNonPreferredLanguages: false, preferredLanguages: [], mutedUsers: muted, blockedUsers: [],
      hideLinks: false, onlyTextPosts: false, onlyMediaPosts: false,
      hideReplyGatedPosts: hideReplyGatedPosts, hiddenPosts: hidden, currentUserDid: account, moderationPolicy: policy)
    return try #require(Viewer(account: account, settings: settings, shadows: shadows))
  }

  private func basic(
    _ name: String = "otter", state: AppBskyActorDefs.ViewerState? = .init()
  ) throws -> AppBskyActorDefs.ProfileViewBasic {
    try .init(did: DID(didString: "did:web:\(name).test"), handle: Handle(handleString: "\(name).test"), viewer: state)
  }

  private func detailed(
    _ state: AppBskyActorDefs.ViewerState? = .init(), labels: [ComAtprotoLabelDefs.Label] = []
  ) throws -> Profile {
    try .init(did: DID(didString: account), handle: Handle(handleString: "otter.test"), viewer: state, labels: labels)
  }

  /// nil means the author was never requested as a suggested person. An
  /// empty array means the signed-in lookup omitted a requested profile.
  private func resolve(
    _ post: Post, by viewer: Viewer, profiles: [Profile]? = nil, native: Bool = true, quotes: [Post] = []
  ) -> CommunityVisibility.Resolved {
    let suggested: [DID] = profiles == nil ? [] : [post.author.did, post.author.did]
    let request = CommunityVisibility.Request(posts: [post.uri], people: suggested, rendersNativePosts: native)
    let lookup = CommunityVisibility.Lookup(
      posts: .init(records: [post]), quotes: .init(records: quotes), people: .init(records: profiles ?? []))
    return lookup.resolve(request, viewer: viewer)
  }

  private func expectWithheld(
    _ resolved: CommunityVisibility.Resolved, sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(resolved.posts.isEmpty, sourceLocation: sourceLocation)
    #expect(resolved.postViews.isEmpty, sourceLocation: sourceLocation)
    #expect(resolved.people.isEmpty, sourceLocation: sourceLocation)
  }

  @Test func verifiedNativeOwnRecordCanExplainItsPlacementWithoutSuggestingSelf() throws {
    let gate = try viewer()
    let post = try ModerationFixtures.post(author: basic())
    let profile = try detailed()
    #expect(gate.profile(profile) == nil)
    #expect(gate.post(post, rendersNativePosts: true)?.uri == post.uri.uriString())
    for result in [resolve(post, by: gate), resolve(post, by: gate, profiles: [profile])] {
      #expect(result.people.isEmpty)
      #expect(result.postViews.map(\.uri) == [post.uri])
      let samples = result.examples(rendersNativePosts: true, isHidden: { _ in false })
      let sample = try #require(samples.first)
      let explanation = CommunityAuthorExplanation(
        post: sample, content: result, page: .init(viewerDID: account, catalogVersion: "v1", communityID: 0),
        key: check(), checkedAt: checkedAt)
      #expect(explanation?.id == post.uri.uriString())
    }
  }

  @Test func ownRecordStillRequiresAnUnambiguousEligibleProfileWhenRequested() throws {
    let gate = try viewer()
    let post = try ModerationFixtures.post(author: basic())
    let allowed = try detailed()
    let blocked = try detailed(.init(blockedBy: true))
    let denied: [[Profile]] = try [
      [], [detailed(nil)], [blocked], [detailed(.init(muted: true))],
      [detailed(labels: [ModerationFixtures.accountLabel("!warn", name: "otter")])],
      [allowed, blocked], [blocked, allowed], [allowed, blocked, allowed]
    ]
    for profiles in denied {
      expectWithheld(resolve(post, by: gate, profiles: profiles))
    }
  }

  @Test func ownRecordRemainsExcludedFromCompactSamplesAndOtherAuthorsQuotes() throws {
    let gate = try viewer()
    let post = try ModerationFixtures.post(author: basic())
    #expect(gate.post(post) == nil)
    #expect(OnboardingHydrationMapper.mapPostView(post, currentUserDID: account) == nil)
    expectWithheld(resolve(post, by: gate, native: false))
    let quoted = try ModerationFixtures.quotedRecord(author: basic())
    let record = Post(
      uri: quoted.uri, cid: quoted.cid, author: quoted.author, record: quoted.value, indexedAt: quoted.indexedAt)
    let reader = try viewer(account: "did:web:reader.test")
    for style in [ModerationFixtures.QuoteStyle.plain, .withMedia] {
      let parent = try ModerationFixtures.post(author: basic("river"), quote: quoted, style: style)
      expectWithheld(resolve(parent, by: gate, quotes: [record]))
      #expect(resolve(parent, by: reader, quotes: [record]).postViews.map(\.uri) == [parent.uri])
    }
  }

  @Test func ownRecordCannotBypassRelationshipRecordOrBlurChecks() throws {
    let gate = try viewer()
    let post = try ModerationFixtures.post(author: basic())
    let wrongURI = try ATProtocolURI(uriString: "at://did:web:other.test/app.bsky.feed.post/fake")
    let mismatched = Post(
      uri: wrongURI, cid: post.cid, author: post.author, record: post.record, indexedAt: post.indexedAt)
    expectWithheld(resolve(mismatched, by: gate))
    for state: AppBskyActorDefs.ViewerState? in [nil, .init(muted: true), .init(blockedBy: true)] {
      let unavailable = try ModerationFixtures.post(author: basic(state: state))
      expectWithheld(resolve(unavailable, by: gate))
    }
    for value in ["!hide", "!warn", "graphic-media"] {
      let restricted = try ModerationFixtures.post(
        author: basic(), labels: [ModerationFixtures.postLabel(value, name: "otter")])
      expectWithheld(resolve(restricted, by: gate))
    }
  }

  @Test func hidingReplyGatedExamplesAppliesToTheAuthorToo() throws {
    let post = try ModerationFixtures.post(author: basic())
    let gated = Post(
      uri: post.uri, cid: post.cid, author: post.author, record: post.record, indexedAt: post.indexedAt,
      viewer: .init(replyDisabled: true))
    let unrestricted = try viewer()
    let filtered = try viewer(hideReplyGatedPosts: true)
    #expect(resolve(gated, by: unrestricted).postViews.map(\.uri) == [post.uri])
    #expect(resolve(post, by: filtered).postViews.map(\.uri) == [post.uri])
    expectWithheld(resolve(gated, by: filtered))
  }

  @Test func ownRecordStillHonorsLocalFiltersAndDeletedShadow() async throws {
    let post = try ModerationFixtures.post(author: basic())
    let uri = post.uri.uriString()
    let muted = MutedWord(id: "1", value: "text", targets: ["content"], actorTarget: nil, expiresAt: nil)
    for gate in try [viewer(muted: [account]), viewer(hidden: [uri]), viewer(words: [muted])] {
      expectWithheld(resolve(post, by: gate))
    }
    let shadows = PostShadowManager()
    let gate = try viewer(shadows: shadows)
    #expect(resolve(post, by: gate).postViews.map(\.uri) == [post.uri])
    await shadows.updateShadow(forUri: uri) { @Sendable shadow in shadow.isDeleted = true }
    expectWithheld(resolve(post, by: gate))
  }

  @Test func aDifferentViewerCanStillSeeAnEligibleAuthorAndTheirExample() throws {
    let gate = try viewer(account: "did:web:reader.test")
    let post = try ModerationFixtures.post(author: basic())
    let profile = try detailed()
    for native in [true, false] {
      let result = resolve(post, by: gate, profiles: [profile], native: native)
      #expect(result.posts.map(\.authorDID) == [account])
      #expect(result.people.map(\.did) == [account])
      #expect(result.postViews.map(\.uri) == [post.uri])
    }
  }
}
