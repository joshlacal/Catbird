import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Community example deletion")
@MainActor
struct CommunityReadingDeletionTests {
  private typealias Reading = CommunityReadingState
  private typealias Post = AppBskyFeedDefs.PostView

  private func key(
    account: String = "did:web:reader.test", policy: UInt64 = 1, age: UInt64 = 1, epoch: UInt64 = 1
  ) -> Reading.Key {
    .init(
      revision: .init(
        account: account, suspended: false, ageRevision: age, policy: policy, loadingDefinitions: false,
        labelers: [], muted: [], blocked: [], hidden: [], words: [], languages: [],
        filterLanguage: false, hideGated: false),
      epoch: epoch)
  }

  private func sample(_ view: Post) -> HydratedSamplePost {
    HydratedSamplePost(
      uri: view.uri.uriString(), authorDID: view.author.did.didString(),
      authorHandle: view.author.handle.value, authorDisplayName: "Author", text: "A sample")
  }

  private func examples() throws -> [Post] {
    let quoted = try ModerationFixtures.quotedRecord(author: ModerationFixtures.profile("otter"))
    return try [
      Post(uri: quoted.uri, cid: quoted.cid, author: quoted.author, record: quoted.value, indexedAt: quoted.indexedAt),
      ModerationFixtures.post(author: ModerationFixtures.profile("forest"), quote: quoted),
      ModerationFixtures.post(author: ModerationFixtures.profile("pond"), quote: quoted, style: .withMedia),
      ModerationFixtures.post(author: ModerationFixtures.profile("river"))
    ]
  }

  @Test func removesDeletedOriginalAndBothQuoteStylesWithoutChangingReviewedChoices() async throws {
    let views = try examples()
    let reader = Reading()
    let key = key()
    let person = HydratedRecommendedProfile(
      did: "did:web:river.test", handle: "river.test", displayName: "River", bio: "")
    await reader.load(
      reader.attempt(.examples, for: key), references: .init(posts: views.map(\.uri)),
      isCurrent: { true }, resolve: { _ in .init(posts: views.map(sample), postViews: views, people: [person]) })
    let review = try #require(reader.checked(for: key))
    reader.removeDeletedPost(views[0].uri.uriString(), for: key)
    let visible = try #require(reader.checked(for: key))
    #expect(visible.content.posts == [sample(views[3])])
    #expect(visible.content.postViews.map(\.uri) == [views[3].uri])
    #expect(visible.content.people == review.content.people)
    #expect(visible.checkedAt == review.checkedAt)
    #expect(review.content.posts.count == 4)
    #expect(visible.content.examples(rendersNativePosts: true, isHidden: { _ in true }).isEmpty)
  }

  @Test func deletionDuringLookupFiltersQuoteEvenWhenItsURIWasAbsentFromCatalog() async throws {
    let views = try examples()
    let references = Array(views.dropFirst())
    let reader = Reading()
    let key = key()
    await reader.load(
      reader.attempt(.examples, for: key), references: .init(posts: references.map(\.uri)), isCurrent: { true },
      resolve: { request in
        #expect(!request.posts.contains(views[0].uri))
        reader.removeDeletedPost(views[0].uri.uriString(), for: key)
        reader.removeDeletedPost(views[3].uri.uriString(), for: key)
        return .init(posts: references.map(sample), postViews: references)
      })
    let checked = try #require(reader.checked(for: key))
    #expect(checked.content.posts.isEmpty)
    #expect(checked.content.postViews.isEmpty)
    #expect(!checked.content.postsFailed)
  }

  @Test func lateNoticesAndDelayedResultsCannotReplaceANewerCheck() async throws {
    let views = try examples()
    for newer in [key(account: "did:web:next.test"), key(policy: 2), key(age: 2), key(epoch: 2)] {
      let old = key()
      let reader = Reading()
      let references = CommunityVisibility.Request(posts: views.map(\.uri))
      await reader.load(
        reader.attempt(.examples, for: old), references: references, isCurrent: { true },
        resolve: { _ in
          reader.removeDeletedPost(views[3].uri.uriString(), for: old)
          await reader.load(
            reader.attempt(.examples, for: newer), references: references, isCurrent: { true },
            resolve: { _ in .init(posts: [sample(views[3])]) })
          reader.removeDeletedPost(views[3].uri.uriString(), for: old)
          return .init(posts: views.map(sample), postViews: views)
        })
      #expect(reader.checked(for: old) == nil)
      #expect(reader.checked(for: newer)?.content.posts == [sample(views[3])])
      reader.removeDeletedPost(views[3].uri.uriString(), for: newer)
      #expect(reader.checked(for: newer)?.content.posts.isEmpty == true)
    }
  }

  @Test func deletionBurstInvalidatesOnlyTheInFlightExamples() async throws {
    let views = try examples()
    let reader = Reading()
    let key = key()
    let attempt = reader.attempt(.examples, for: key)
    let feed = reader.attempt(.feeds, for: key)
    await reader.load(
      attempt, references: .init(posts: views.map(\.uri)), isCurrent: { true },
      resolve: { _ in
        for index in 0...(2 * CommunityVisibility.Request.maximumExamples) {
          reader.removeDeletedPost("at://did:web:other.test/app.bsky.feed.post/p\(index)", for: key)
        }
        return .init(posts: views.map(sample), postViews: views)
      })
    #expect(reader.checked(for: key) == nil)
    #expect(reader.attempt(.examples, for: key) != attempt)
    #expect(reader.attempt(.feeds, for: key) == feed)
  }
}
