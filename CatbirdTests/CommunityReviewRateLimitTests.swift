import Foundation
import Petrel
import Testing

@testable import Catbird

extension CommunityReviewModelTests {
  @Test(arguments: [400, 401, 403, 422])
  func serviceRejectionCanBeRetriedAfterInspection(_ status: Int) async throws {
    let graph = GraphManager(atProtoClient: nil)
    graph.createFollowRecordOverride = { _ in
      throw ATProtoXRPCError(error: "Rejected", statusCode: status)
    }
    let outcome = try await CommunityReviewDependencies.follow(first, using: graph)
    #expect(outcome == .failed)
    #expect(graph.followingCache[first] == nil)
  }

  @Test(arguments: [false, true])
  func rateLimitedFollowStopsTheBatchUntilTheAccountIsChecked(throwing: Bool) async throws {
    let account = ReviewAccount()
    let graph = GraphManager(atProtoClient: nil)
    graph.createFollowRecordOverride = { _ in
      if throwing { throw ATProtoXRPCError(error: "RateLimitExceeded", statusCode: 429) }
      return (429, nil)
    }
    let read = account.dependencies
    let blocked = CommunityReviewTarget.follow(second)
    let dependencies = CommunityReviewDependencies(
      accountDID: account.did, isCurrent: read.isCurrent, inspect: read.inspect,
      submit: { target, current in
        if target == blocked, !account.calls.contains(blocked) {
          account.calls.append(target)
          return try await CommunityReviewDependencies.follow(self.second, using: graph)
        }
        return try await read.submit(target, current)
      },
      receipts: account.store, sourceID: read.sourceID)
    let review = CommunityReviewModel(
      accountDID: account.did, catalogVersion: account.version, people: [person(first), person(second)],
      feeds: [option(feed)], dependencies: dependencies)
    await review.prepare()
    await review.apply()

    #expect(review.rateLimited)
    #expect(review.followStatus(first) == .confirmed)
    #expect(review.followStatus(second) == .checking)
    #expect(review.pinStatus(feed) == .checking)
    #expect(graph.followingCache[second] == nil)
    #expect(!review.canRetry)
    await review.retryFollow(second)
    await review.retryPin(feed)
    #expect(account.calls == [.follow(first), blocked])
    let receipt = try #require(
      account.store.latest(
        accountDID: account.did, catalogVersion: account.version,
        offered: [.follow(first), blocked, .pin(feed)], sourceID: read.sourceID))
    #expect(receipt.entries.filter(\.submitted).map(\.target) == [.follow(first)])

    await review.reconcile()
    #expect(!review.rateLimited)
    #expect(review.canRetry)
    #expect(review.followStatus(second) == .failed)
    #expect(review.pinStatus(feed) == .failed)
    #expect(account.calls == [.follow(first), blocked])
    await review.retryFollow(first)
    await review.retryFollow(second)
    await review.retryPin(feed)
    #expect(account.calls == [.follow(first), blocked, blocked, .pin(feed)])
    #expect(!review.hasUnresolved)
  }

  @Test func catalogRateLimitDuringApplyStopsBeforeTheNextSelection() async {
    let account = ReviewAccount()
    let read = account.dependencies
    let dependencies = CommunityReviewDependencies(
      accountDID: account.did, isCurrent: read.isCurrent,
      inspect: { targets, version in
        if targets == [.follow(self.first)] { throw CatbirdIntelligenceError.invalidResponse(429) }
        return try await read.inspect(targets, version)
      },
      submit: read.submit, receipts: account.store, sourceID: read.sourceID)
    let review = CommunityReviewModel(
      accountDID: account.did, catalogVersion: account.version, people: [person(first), person(second)],
      feeds: [option(feed)], dependencies: dependencies)
    await review.prepare()
    #expect(review.canApply)
    await review.apply()
    #expect(review.rateLimited)
    #expect(!review.canApply)
    #expect(!review.canRetry)
    #expect(account.calls.isEmpty)
    #expect(review.followStatus(first) == .checking)
    #expect(review.followStatus(second) == .checking)
    await review.reconcile()
    #expect(!review.rateLimited)
    #expect(account.calls.isEmpty)
    await review.retryFollow(second)
    #expect(account.calls == [.follow(second)])
  }
}
