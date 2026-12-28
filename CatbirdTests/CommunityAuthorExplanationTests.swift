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
