import Foundation
import Testing
@testable import Catbird

@Suite("Community review results", .serialized)
@MainActor
struct CommunityReviewFeedbackTests {
  private final class Library {
    var active = true
    var writes: [CommunityReviewTarget] = []
    var state = CommunityReviewEligibility.ready
    var locallyPinned = false
    var refreshes = 0
  }

  private let uri = "at://did:plc:creator/app.bsky.feed.generator/rooms"

  private func reviewed(_ library: Library) async throws -> CommunityReviewSession {
    let target = CommunityReviewTarget.pin(uri)
    let feed = HydratedFeedOption(
      uri: uri, displayName: "Rooms", creatorHandle: "studio.example", description: "", communityTitle: "Interiors")
    let dependencies = CommunityReviewDependencies(
      accountDID: "viewer", isCurrent: { library.active },
      inspect: { targets, _ in
        targets.reduce(into: [:]) { $0[$1] = library.state }
      },
      submit: { target, stillCurrent in
        #expect(stillCurrent())
        library.writes.append(target)
        library.state = .pendingSync
        return .pendingSync
      },
      receipts: CommunityReviewReceiptStore(defaults: nil))
    let session = CommunityReviewSession(
      accountDID: "viewer", catalogVersion: "sample", people: [], feeds: [feed], dependencies: dependencies)
    await session.load()
    session.toggle(target)
    await session.preview()
    _ = try #require(session.review)
    return session
  }

  @Test
  func managePinRequiresAConfirmedReviewAndTheSameAccount() async throws {
    let library = Library()
    let target = CommunityReviewTarget.pin(uri)
    let session = try await reviewed(library)
    let review = try #require(session.review)
    #expect(!CommunityReviewView.canManagePin(uri, in: session))

    await session.apply(review)
    #expect(review.pinStatus(uri) == .pendingSync)
    #expect(!review.canRetry)
    #expect(!CommunityReviewView.canManagePin(uri, in: session))
    library.state = .alreadySatisfied
    await session.load()
    #expect(review.pinStatus(uri) == .confirmed)
    #expect(CommunityReviewView.canManagePin(uri, in: session))
    #expect(!CommunityReviewView.canManagePin(uri + "2", in: session))

    library.active = false
    #expect(!CommunityReviewView.canManagePin(uri, in: session))
    library.active = true
    library.state = .ready
    await session.load()
    #expect(!CommunityReviewView.canManagePin(uri, in: session))
    #expect(!review.canRetry)
    #expect(library.writes == [target])
  }

  @Test
  func managementStopsIfAnotherWindowFinishesTheReceipt() async throws {
    let source = ReviewSessionFixture(viewer: "did:plc:feedmanagement")
    let original = source.session()
    await original.load()
    original.toggle(.pin(source.feed))
    original.toggle(.pin(source.extra))
    await original.preview()
    let draft = try #require(original.review)
    source.failures = [.pin(source.extra)]
    await original.apply(draft)
    #expect(CommunityReviewView.canManagePin(source.feed, in: original))
    source.failures = []
    let other = source.session()
    await other.load()
    await other.resume()
    let recovered = try #require(other.review)
    let library = Library()
    let result = await CommunityProfileInspection().verifyPin(
      source.feed, in: original, isCurrent: { true }, locallyPinned: { library.locallyPinned },
      refresh: {
        await other.retry(.pin(source.extra), in: recovered)
        library.locallyPinned = true
      })
    #expect(result == .interrupted)
    #expect(draft.reviewSuperseded)
    #expect(source.writes == [.pin(source.feed), .pin(source.extra), .pin(source.extra)])
  }

  @Test
  func managementStopsIfAnotherWindowUnpinsDuringRefresh() async throws {
    let library = Library()
    let session = try await reviewed(library)
    let review = try #require(session.review)
    await session.apply(review)
    library.state = .alreadySatisfied
    await session.load()
    #expect(CommunityReviewView.canManagePin(uri, in: session))

    let result = await CommunityProfileInspection().verifyPin(
      uri, in: session, isCurrent: { library.active }, locallyPinned: { library.locallyPinned },
      refresh: {
        // The cached pin still exists, but the account now says it is absent.
        library.locallyPinned = true
        library.state = .ready
      })
    #expect(result == .interrupted)
    #expect(!CommunityReviewView.canManagePin(uri, in: session))
    #expect(review.pinStatus(uri) == .unavailable)
    #expect(library.writes == [.pin(uri)])
  }

  @Test
  func managePinReconcilesAStaleLibraryWithoutSubmittingAnotherChange() async throws {
    let library = Library()
    let session = try await reviewed(library)
    let review = try #require(session.review)
    await session.apply(review)
    library.state = .alreadySatisfied
    await session.load()

    let inspection = CommunityProfileInspection()
    func inspect(_ onRefresh: () throws -> Void) async -> CommunityProfileInspection.Result {
      await inspection.verifyPin(
        uri, in: session, isCurrent: { library.active }, locallyPinned: { library.locallyPinned },
        refresh: {
          library.refreshes += 1
          try onRefresh()
        })
    }
    let unavailable = await inspect { throw FeedLibraryActionError.wrongAccount }
    #expect(unavailable == .refresh)
    let unpinned = await inspect {}
    #expect(unpinned == .refresh)
    let interrupted = await inspect { inspection.cancel() }
    #expect(interrupted == .interrupted)
    let recovered = await inspect { library.locallyPinned = true }
    #expect(recovered == .open(uri))
    let current = await inspect { Issue.record("A current library should not need another refresh") }
    #expect(current == .open(uri))
    library.locallyPinned = false
    let switched = await inspect {
      library.locallyPinned = true
      library.active = false
    }
    #expect(switched == .interrupted)
    #expect(library.refreshes == 5)
    #expect(library.writes == [.pin(uri)])
  }
}
