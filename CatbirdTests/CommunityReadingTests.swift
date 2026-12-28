import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Community reading sections", .timeLimit(.minutes(1)))
@MainActor
struct CommunityReadingTests {
  private typealias Reading = CommunityReadingState
  private typealias Resolved = CommunityVisibility.Resolved

  /// Simulate a request that does not cooperate with cancellation.
  @MainActor
  private final class Gate {
    private var blocked: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func pause() async {
      await withCheckedContinuation { continuation in
        blocked = continuation
        started?.resume()
        started = nil
      }
    }

    func waitUntilBlocked() async {
      if blocked == nil { await withCheckedContinuation { started = $0 } }
    }

    func release() {
      blocked?.resume()
      blocked = nil
    }
  }

  private static func key(
    account: String = "did:web:reader.test", policy: UInt64 = 1, age: UInt64 = 1, epoch: UInt64 = 1
  ) -> Reading.Key {
    .init(
      revision: .init(
        account: account, suspended: false, ageRevision: age, policy: policy, loadingDefinitions: false,
        labelers: [], muted: [], blocked: [], hidden: [], words: [], languages: [],
        filterLanguage: false, hideGated: false),
      epoch: epoch)
  }

  @MainActor
  private final class Page {
    let reading = Reading()
    var key = CommunityReadingTests.key()
    var isReviewing = false
    var requests: [Reading.Section: [CommunityVisibility.Request]] = [:]
    var references: CommunityVisibility.Request
    let post = HydratedSamplePost(
      uri: "at://did:web:author.test/app.bsky.feed.post/bird", authorDID: "did:web:author.test",
      authorHandle: "author.test", authorDisplayName: "Ada", text: "A kingfisher")
    let person = HydratedRecommendedProfile(
      did: "did:web:author.test", handle: "author.test", displayName: "Ada", bio: "")
    let feed = HydratedFeedOption(
      uri: "at://did:web:author.test/app.bsky.feed.generator/birds", displayName: "Birds",
      creatorHandle: "author.test", description: "Recent sightings", communityTitle: "Birding")
    let pack = HydratedStarterPackOption(
      uri: "at://did:web:author.test/app.bsky.graph.starterpack/birds", name: "Birders",
      creatorHandle: "author.test", communityTitle: "Birding")

    init() throws {
      references = try .init(
        posts: [ATProtocolURI(uriString: post.uri)], people: [DID(didString: post.authorDID)],
        feeds: [.init(uri: ATProtocolURI(uriString: feed.uri), communityId: 3, communityTitle: "Birding")],
        starterPacks: [.init(uri: ATProtocolURI(uriString: pack.uri), communityId: 3, communityTitle: "Birding")],
        rendersNativePosts: true)
    }

    func load(_ section: Reading.Section, waitingOn gate: Gate? = nil, returning result: Resolved? = nil) async {
      let job = reading.attempt(section, for: key)
      await reading.load(
        job, references: references,
        isCurrent: { job.key == self.key && !self.isReviewing },
        resolve: { request in
          self.requests[section, default: []].append(request)
          await gate?.pause()
          if let result { return result }
          switch section {
          case .examples: return Resolved(posts: [self.post], people: [self.person])
          case .feeds: return Resolved(feeds: [self.feed])
          case .starterPacks: return Resolved(starterPacks: [self.pack])
          }
        })
    }
  }

  @Test func postsAndEligibleAuthorsAppearWhileBothOptionalLookupsAreStalled() async throws {
    let page = try Page()
    let feed = Gate()
    let pack = Gate()
    let feeds = Task { await page.load(.feeds, waitingOn: feed) }
    let packs = Task { await page.load(.starterPacks, waitingOn: pack) }
    await feed.waitUntilBlocked()
    await pack.waitUntilBlocked()
    await page.load(.examples)
    let first = page.reading.checked(for: page.key)
    #expect(first?.content.posts == [page.post])
    #expect(first?.content.people == [page.person])
    #expect(first?.feedsPending == true)
    #expect(first?.canReview == false)
    #expect(first?.content.feeds.isEmpty == true)
    #expect(first?.content.starterPacks.isEmpty == true)
    #expect(first?.content.feedsFailed == false)
    pack.release()
    await packs.value
    #expect(page.reading.checked(for: page.key)?.content.starterPacks == [page.pack])
    feed.release()
    await feeds.value
    let finished = try #require(page.reading.checked(for: page.key))
    #expect(!finished.feedsPending && finished.canReview)
    #expect(finished.content.feeds == [page.feed])
    #expect(finished.content.posts == [page.post])
    #expect(finished.checkedAt == first?.checkedAt)
    #expect(first?.content.feeds.isEmpty == true)
    #expect(first?.canReview == false)
    let examples = try #require(page.requests[.examples]?.first)
    #expect(examples.posts == page.references.posts)
    #expect(examples.people == page.references.people)
    #expect(examples.rendersNativePosts && examples.feeds.isEmpty && examples.starterPacks.isEmpty)
    let requests = page.requests.values.flatMap { $0 }
    #expect(requests.flatMap(\.people) == examples.people)
    #expect(requests.flatMap(\.posts) == examples.posts)
    #expect(requests.flatMap(\.feeds).count == 1)
    #expect(requests.flatMap(\.starterPacks).count == 1)
  }

  @Test func noFeedReferencesAllowPeopleBeforeStarterPacksLoad() async throws {
    let page = try Page()
    page.references.feeds = []
    await page.load(.examples)
    let ready = try #require(page.reading.checked(for: page.key))
    #expect(!ready.feedsPending && ready.canReview)
    #expect(ready.content.people == [page.person])
    await page.load(.feeds)
    #expect(page.requests[.feeds] == nil)
  }

  @Test func emptyFeedLookupKeepsPeopleAndNeverOffersAnEmptyChooser() async throws {
    for hasPeople in [true, false] {
      let page = try Page()
      await page.load(.examples, returning: Resolved(people: hasPeople ? [page.person] : []))
      #expect(page.reading.checked(for: page.key)?.feedsPending == true)
      #expect(page.reading.checked(for: page.key)?.canReview == false)
      await page.load(.feeds, returning: Resolved())
      let ready = try #require(page.reading.checked(for: page.key))
      #expect(!ready.feedsPending && !ready.content.feedsFailed)
      #expect(ready.canReview == hasPeople)
    }
  }

  @Test func partialFeedResultBeforeExamplesOffersAvailableFeedsAndKeepsRetry() async throws {
    let page = try Page()
    await page.load(.feeds, returning: Resolved(feeds: [page.feed], feedsFailed: true))
    #expect(page.reading.checked(for: page.key) == nil)
    await page.load(.examples, returning: Resolved())
    let ready = try #require(page.reading.checked(for: page.key))
    #expect(!ready.feedsPending && ready.canReview)
    #expect(ready.content.feeds == [page.feed])
    #expect(ready.content.feedsFailed)
  }

  @Test func retriesOnlyFailedResourcesAndDoesNotRecheckOrReplaceVisiblePosts() async throws {
    let page = try Page()
    let reading = page.reading
    let key = page.key
    await page.load(.examples)
    await page.load(.starterPacks)
    let first = reading.checked(for: key)
    let original = reading.attempt(.feeds, for: key)
    await page.load(.feeds, returning: Resolved(feedsFailed: true))
    #expect(reading.checked(for: key)?.content.feedsFailed == true)
    #expect(reading.checked(for: key)?.canReview == true)
    reading.retrySuggestions(for: key)
    #expect(reading.checked(for: key)?.feedsPending == true)
    #expect(reading.checked(for: key)?.canReview == false)
    #expect(original != reading.attempt(.feeds, for: key))
    #expect(reading.checked(for: key)?.content.posts == [page.post])
    #expect(reading.checked(for: key)?.content.starterPacks == [page.pack])
    await page.load(.examples)
    await page.load(.starterPacks)
    await page.load(.feeds)
    #expect(page.requests[.examples]?.count == 1)
    #expect(page.requests[.starterPacks]?.count == 1)
    #expect(page.requests[.feeds]?.count == 2)
    #expect(reading.checked(for: key)?.checkedAt == first?.checkedAt)
    #expect(reading.checked(for: key)?.content.feeds == [page.feed])
    #expect(reading.checked(for: key)?.content.feedsFailed == false)
    #expect(reading.checked(for: key)?.canReview == true)
  }

  @Test func staleAccountPolicyAndEpochCannotPublishLateSections() async throws {
    let other = Self.key(account: "did:web:other.test")
    for replacement in [other, Self.key(policy: 2), Self.key(age: 2), Self.key(epoch: 2)] {
      let page = try Page()
      let original = page.key
      let gate = Gate()
      await page.load(.examples)
      let late = Task { await page.load(.feeds, waitingOn: gate) }
      await gate.waitUntilBlocked()
      page.key = replacement
      #expect(page.reading.checked(for: replacement) == nil)
      gate.release()
      await late.value
      #expect(page.reading.checked(for: original)?.content.feeds.isEmpty == true)
      await page.load(.examples)
      #expect(page.reading.checked(for: original) == nil)
      #expect(page.reading.checked(for: replacement)?.content.feeds.isEmpty == true)
      #expect(page.reading.checked(for: replacement)?.canReview == false)
      await page.load(.feeds)
      #expect(page.reading.checked(for: replacement)?.canReview == true)
      #expect(page.reading.checked(for: original) == nil)
    }
  }

  @Test func cancelledLoadCannotPublishAndDiscardCannotResurrectEarlierPosts() async throws {
    let page = try Page()
    let gate = Gate()
    let late = Task { await page.load(.examples, waitingOn: gate) }
    await gate.waitUntilBlocked()
    late.cancel()
    gate.release()
    await late.value
    #expect(page.reading.checked(for: page.key) == nil)
    await page.load(.examples)
    #expect(page.reading.checked(for: page.key)?.content.posts == [page.post])
    let hidden = Gate()
    let pack = Task { await page.load(.starterPacks, waitingOn: hidden) }
    await hidden.waitUntilBlocked()
    page.reading.discard()
    hidden.release()
    await pack.value
    #expect(page.reading.checked(for: page.key) == nil)
  }

  @Test func reviewNeverAcquiresALateFeedAndAbsentPacksNeverLoad() async throws {
    let page = try Page()
    page.references.starterPacks = []
    await page.load(.starterPacks)
    #expect(page.requests[.starterPacks] == nil)
    await page.load(.examples)
    let gate = Gate()
    let late = Task { await page.load(.feeds, waitingOn: gate) }
    await gate.waitUntilBlocked()
    let reviewed = page.reading.checked(for: page.key)
    page.isReviewing = true
    gate.release()
    await late.value
    #expect(reviewed?.content.feeds.isEmpty == true)
    #expect(page.reading.checked(for: page.key)?.content.feeds.isEmpty == true)
  }
}
