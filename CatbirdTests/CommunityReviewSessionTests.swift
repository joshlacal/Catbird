import Foundation
import Testing

@testable import Catbird

@MainActor
@Suite("Community selection, review and recovery", .serialized)
struct CommunityReviewSessionTests {
  private let source = ReviewSessionFixture()

  @Test
  func offersAreReadOnlyAndNeverPreselected() async {
    let session = source.session()
    session.toggle(.follow(source.first))
    #expect(session.selection.isEmpty)
    #expect(!session.canReview)
    await session.load()
    #expect(session.prepared)
    #expect(session.selection.isEmpty)
    #expect(session.current === session.offers)
    #expect(!session.current.canApply)
    #expect(!session.current.canRetry)
    #expect(session.offers.people.map(\.did) == [source.first, source.second])
    #expect(session.offers.feeds.map(\.uri) == [source.feed, source.extra])
    session.toggle(.follow(source.viewer))
    session.toggle(.follow(source.hidden))
    session.toggle(.follow("did:plc:unoffered"))
    session.toggle(.pin("at://did:plc:maker/app.bsky.feed.generator/unoffered"))
    session.toggle(.pin(source.first))
    #expect(session.selection.isEmpty)
    await session.preview()
    await session.current.apply()
    await session.current.retryFollow(source.first)
    await session.current.retryPin(source.feed)
    #expect(session.review == nil)
    #expect(source.writes.isEmpty)
  }

  @Test
  func explicitReviewFreezesOnlyCheckedRowsAndEditingPreservesRemainingChoices() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.pin(source.extra))
    session.toggle(.pin(source.extra))
    session.toggle(.follow(source.second))
    session.toggle(.pin(source.feed))
    session.toggle(.follow(source.first))
    #expect(session.canReview)
    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.people.map(\.did) == [source.first, source.second])
    #expect(draft.feeds.map(\.uri) == [source.feed])
    #expect(source.inspections.last == [.follow(source.first), .follow(source.second), .pin(source.feed)])
    #expect(draft.canApply)
    #expect(!session.canReview)
    session.toggle(.pin(source.extra))
    #expect(!session.selection.contains(.pin(source.extra)))
    await session.edit()
    #expect(session.review == nil)
    #expect(session.selection == [.follow(source.first), .follow(source.second), .pin(source.feed)])
    session.toggle(.follow(source.first))
    #expect(session.selection == [.follow(source.second), .pin(source.feed)])
    session.toggle(.pin(source.feed))
    await session.preview()
    let revised = try #require(session.review)
    #expect(revised.people.map(\.did) == [source.second])
    #expect(revised.feeds.isEmpty)
    await session.load()
    #expect(source.writes.isEmpty)
    await session.apply(draft)
    #expect(source.writes.isEmpty)
    await session.apply(revised)
    #expect(source.writes == [.follow(source.second)])
  }

  @Test
  func lostAccessImmediatelyStopsSelectionAndReview() async {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    #expect(session.canReview)
    source.active = false
    session.toggle(.pin(source.feed))
    #expect(session.selection == [.follow(source.first)])
    #expect(!session.canReview)
    await session.preview()
    #expect(session.review == nil)
    await session.load()
    #expect(session.current.accountChanged)
    #expect(source.writes.isEmpty)
  }

  @Test
  func revocationAfterPreviewPermanentlyInvalidatesThatDraft() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    session.toggle(.pin(source.feed))
    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.canApply)
    source.active = false
    await draft.apply()
    #expect(draft.accountChanged)
    #expect(!draft.hasApplied)
    source.active = true
    await session.load()
    await draft.apply()
    #expect(!draft.canApply)
    #expect(source.writes.isEmpty)
  }

  @Test
  func catalogChangeInvalidatesTheFrozenReview() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    source.catalog = "generation-2"
    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.catalogChanged)
    #expect(!draft.canApply)
    await draft.apply()
    #expect(source.writes.isEmpty)
  }

  @Test
  func recheckingPrunesUnavailableAndAlreadySatisfiedChoices() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    session.toggle(.pin(source.feed))
    source.states[.follow(source.first)] = .unavailable
    source.states[.pin(source.feed)] = .alreadySatisfied
    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.status(of: .follow(source.first)) == .unavailable)
    #expect(draft.status(of: .pin(source.feed)) == .alreadySatisfied)
    #expect(!draft.canApply)
    await session.edit()
    session.toggle(.follow(source.first))
    session.toggle(.pin(source.feed))
    #expect(session.selection.isEmpty)
    #expect(!session.canReview)
    #expect(source.writes.isEmpty)
  }

  @Test
  func failedPreflightDoesNotGrantPermissionOrAutomaticallySubmitOnRecovery() async throws {
    let session = source.session()
    source.offline = true
    await session.load()
    session.toggle(.follow(source.first))
    #expect(session.current.followStatus(source.first) == .checking)
    #expect(session.selection.isEmpty)
    source.offline = false
    await session.load()
    session.toggle(.follow(source.first))
    source.offline = true
    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.followStatus(source.first) == .checking)
    #expect(!draft.canApply)
    await draft.apply()
    source.offline = false
    await session.load()
    #expect(draft.canApply)
    #expect(source.writes.isEmpty)
    source.offline = true
    await draft.apply()
    #expect(!draft.canRetry)
    #expect(draft.hasUnresolved)
    #expect(source.writes.isEmpty)
    source.offline = false
    await session.load()
    #expect(draft.canRetry)
    #expect(source.writes.isEmpty)
    await session.retry(.follow(source.first), in: draft)
    #expect(source.writes == [.follow(source.first)])
  }

  @Test
  func mixedFailureRequiresManualRecoveryAndRetriesOnlyFailedSelections() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    session.toggle(.pin(source.feed))
    await session.preview()
    let draft = try #require(session.review)
    source.failures = [.pin(source.feed)]
    await draft.apply()
    #expect(draft.followStatus(source.first) == .confirmed)
    #expect(draft.pinStatus(source.feed) == .failed)
    #expect(draft.canRetry)
    await session.edit()
    #expect(session.review === draft)
    source.failures = []
    let reopened = source.session()
    await reopened.load()
    #expect(reopened.selection.isEmpty)
    #expect(reopened.review == nil)
    #expect(reopened.unfinished != nil)
    await reopened.resume()
    let restored = try #require(reopened.review)
    #expect(restored.people.map(\.did) == [source.first])
    #expect(restored.feeds.map(\.uri) == [source.feed])
    #expect(reopened.unfinished == nil)
    #expect(source.writes == [.follow(source.first), .pin(source.feed)])
    await reopened.retry(.pin(source.feed), in: restored)
    await reopened.retry(.pin(source.feed), in: restored)
    #expect(source.writes == [.follow(source.first), .pin(source.feed), .pin(source.feed)])
    #expect(!restored.hasUnresolved)
    let complete = source.session()
    await complete.load()
    #expect(complete.unfinished == nil)
    #expect(complete.selection.isEmpty)
  }
}

extension CommunityReviewSessionTests {
  @Test(arguments: [false, true])
  func foregroundWaitsForCancelledReadAndRechecks(_ alreadyPrepared: Bool) async {
    let session = source.session()
    if alreadyPrepared {
      await session.load()
      session.toggle(.follow(source.first))
      await session.preview()
    }
    let pause = ReviewSessionFixture.Pause()
    source.nextRead = pause
    let old = Task { await session.load() }
    await pause.wait()
    #expect(session.loading)
    old.cancel()
    source.states[.follow(source.first)] = .unavailable
    Task { pause.release() }
    await session.load()
    await old.value
    #expect(pause.cancelled)
    #expect(session.prepared && !session.isBusy && !session.needsCheck)
    #expect(source.inspections.count == (alreadyPrepared ? 4 : 2))
    #expect(session.current.followStatus(source.first) == .unavailable)
    #expect(!session.current.canApply)
    #expect(source.writes.isEmpty)
  }

  @Test
  func foregroundWaitsForApplyWithoutSubmittingTwice() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    await session.preview()
    let draft = try #require(session.review)
    #expect(!session.hasResults)
    let pause = ReviewSessionFixture.Pause()
    source.nextWrite = pause
    let apply = Task { await session.apply(draft) }
    await pause.wait()
    #expect(session.writing && !session.hasResults)
    await session.apply(draft)
    let other = source.session()
    await other.load()
    #expect(other.needsCheck && !other.prepared)
    other.toggle(.follow(source.first))
    #expect(other.selection.isEmpty)
    Task { pause.release() }
    await session.load()
    await apply.value
    #expect(source.inspections.count == 4)
    #expect(session.hasResults && !session.isBusy)
    #expect(session.current.followStatus(source.first) == .confirmed)
    await other.load()
    #expect(!other.needsCheck && other.prepared)
    #expect(other.current.followStatus(source.first) == .alreadySatisfied)
    #expect(source.writes == [.follow(source.first)])
  }

  @Test
  func closingCancelsTheReadAndPreventsLateWork() async {
    let session = source.session()
    let pause = ReviewSessionFixture.Pause()
    source.nextRead = pause
    let load = Task { await session.load() }
    await pause.wait()
    session.end()
    pause.release()
    await load.value
    await session.load()
    session.toggle(.follow(source.first))
    await session.preview()
    #expect(pause.cancelled)
    #expect(session.ended && !session.isBusy && !session.hasResults)
    #expect(!session.prepared && session.selection.isEmpty)
    #expect(source.inspections.count == 1)
    #expect(source.writes.isEmpty)
  }

  @Test
  func forcedTeardownDuringApplyDoesNotStartAnotherWrite() async throws {
    let session = source.session()
    await session.load()
    session.toggle(.follow(source.first))
    session.toggle(.pin(source.feed))
    await session.preview()
    let draft = try #require(session.review)
    let pause = ReviewSessionFixture.Pause()
    source.nextWrite = pause
    let apply = Task { await session.apply(draft) }
    await pause.wait()
    session.end()
    pause.release()
    await apply.value
    #expect(pause.cancelled)
    #expect(!session.hasResults && !session.writing)
    #expect(source.writes == [.follow(source.first)])
  }
}
