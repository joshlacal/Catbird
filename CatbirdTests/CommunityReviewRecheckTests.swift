import Foundation
import Testing

@testable import Catbird

extension CommunityReviewModelTests {
  @Test func interruptedLoadReturnsFalseWhileEmptyAndUnverifiedReadsFinish() async {
    let account = ReviewAccount()
    let empty = account.model([])
    let emptyRead = await empty.prepare()
    #expect(emptyRead)
    #expect(account.inspected.isEmpty)
    let previouslyFollowed = HydratedRecommendedProfile(
      did: first, handle: "example.test", displayName: "Fixture", bio: "", alreadyFollowing: true)
    let review = account.model([previouslyFollowed])
    account.afterInspect = { withUnsafeCurrentTask { $0?.cancel() } }
    let interrupted = await Task { @MainActor in await review.prepare() }.value
    #expect(!interrupted)
    account.afterInspect = nil
    account.checks[.follow(first)] = .unknown
    let checked = await review.prepare()
    #expect(checked)
    #expect(review.followStatus(first) == .checking)
    #expect(!review.canApply)
    account.active = false
    let invalid = await review.reconcile()
    #expect(!invalid)
    #expect(review.accountChanged)
    #expect(account.calls.isEmpty)
  }

  @Test func unknownCheckHidesSatisfiedRowsWithoutAllowingANewWrite() async {
    let account = ReviewAccount()
    account.checks = [.follow(first): .alreadySatisfied, .pin(feed): .alreadySatisfied]
    let review = account.model([person(first), person(second)], [option(feed)])
    await review.prepare()
    #expect(review.followStatus(first) == .alreadySatisfied)
    #expect(review.pinStatus(feed) == .alreadySatisfied)
    account.checks = [.follow(first): .unknown, .pin(feed): .unknown]
    await review.reconcile()
    #expect(review.followStatus(first) == .checking)
    #expect(review.pinStatus(feed) == .checking)
    #expect(review.hasUnresolved)
    #expect(!review.canApply)
    account.checks = [.follow(first): .alreadySatisfied, .pin(feed): .ready]
    await review.reconcile()
    #expect(review.followStatus(first) == .alreadySatisfied)
    #expect(review.pinStatus(feed) == .unavailable)
    #expect(!review.hasUnresolved)
    await review.apply()
    #expect(account.calls == [.follow(second)])
    account.checks[.follow(first)] = .unknown
    await review.reconcile()
    #expect(review.followStatus(first) == .checking)
    #expect(!review.canRetry)
  }

  @Test func unverifiedConfirmationIsHiddenButNeverDowngradedToRetryable() async {
    let account = ReviewAccount()
    let review = account.model([person(first)], [option(feed)])
    await review.prepare()
    await review.apply()
    #expect(review.followStatus(first) == .confirmed)
    #expect(review.pinStatus(feed) == .confirmed)
    account.checks = [.follow(first): .unknown, .pin(feed): .unknown]
    await review.reconcile()
    #expect(review.followStatus(first) == .checking)
    #expect(review.pinStatus(feed) == .checking)
    #expect(review.hasUnresolved)
    #expect(!review.canRetry)
    #expect(
      account.store.latest(
        accountDID: account.did, catalogVersion: account.version, offered: [.follow(first), .pin(feed)],
        sourceID: { _ in account.source }) == nil)
    account.checks = [.follow(first): .ready, .pin(feed): .alreadySatisfied]
    await review.reconcile()
    #expect(review.followStatus(first) == .unavailable)
    #expect(review.pinStatus(feed) == .confirmed)
    await review.retryFollow(first)
    await review.retryPin(feed)
    #expect(account.calls == [.follow(first), .pin(feed)])
  }

  @Test func unknownPriorSuccessCannotReopenItInAPartialReceipt() async throws {
    let account = ReviewAccount()
    let people = [person(first)]
    let feeds = [option(feed)]
    let review = account.model(people, feeds)
    account.fail = [.pin(feed)]
    await review.prepare()
    await review.apply()
    account.checks[.follow(first)] = .unknown
    let unverified = await account.resume(people, feeds)
    #expect(unverified == nil)
    account.checks[.follow(first)] = .alreadySatisfied
    let result = await account.resume(people, feeds)
    let restored = try #require(result)
    #expect(restored.followStatus(first) == .confirmed)
    account.fail = []
    await restored.retryFollow(first)
    await restored.retryPin(feed)
    #expect(account.calls == [.follow(first), .pin(feed), .pin(feed)])
  }
}
