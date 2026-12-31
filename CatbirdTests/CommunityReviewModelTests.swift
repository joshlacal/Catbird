import Foundation
import Testing

@testable import Catbird

@Suite(.serialized)
@MainActor
struct CommunityReviewModelTests {
  let first = "did:plc:first"
  let second = "did:plc:second"
  let feed = "at://did:plc:maker/app.bsky.feed.generator/demo"

  func person(_ did: String, blocked: Bool = false) -> HydratedRecommendedProfile {
    .init(did: did, handle: "example.test", displayName: "Fixture", bio: "", isBlockedOrMuted: blocked)
  }

  func option(_ uri: String) -> HydratedFeedOption {
    .init(uri: uri, displayName: "Fixture", creatorHandle: "example.test", description: "", communityTitle: "")
  }

  @Test func chooserCannotSubmitTheEntireOfferSet() async {
    let account = ReviewAccount()
    let chooser = CommunityReviewModel(
      accountDID: account.did, catalogVersion: account.version,
      people: [person(first), person(second)], feeds: [option(feed)],
      dependencies: account.dependencies, isPreviewOnly: true)
    await chooser.prepare()
    #expect(!chooser.canApply)
    await chooser.apply()
    await chooser.retryFollow(first)
    await chooser.retryPin(feed)
    #expect(account.calls.isEmpty)
  }

  @Test func reviewIsReadOnlyAndRespectsRemovedSelections() async throws {
    let account = ReviewAccount()
    let initial = account.model(
      [person(first), person(account.did), person(first), person("hidden", blocked: true), person(second)],
      [option(feed), option(feed)])
    #expect(initial.people.map(\.did) == [first, second])
    #expect(initial.feeds.map(\.uri) == [feed])
    await initial.apply()
    await initial.prepare()
    await initial.reconcile()
    let session = CommunityReviewSession(
      accountDID: account.did, catalogVersion: account.version, people: initial.people, feeds: initial.feeds,
      dependencies: account.dependencies)
    await session.load()
    session.toggle(.follow(first))
    session.toggle(.follow(second))
    session.toggle(.pin(feed))
    #expect(session.selection == [.follow(first), .follow(second), .pin(feed)])
    session.toggle(.follow(first))
    session.toggle(.pin(feed))
    await session.preview()
    let review = try #require(session.review)
    #expect(account.calls.isEmpty)
    #expect(review.people.map(\.did) == [second])
    #expect(review.feeds.isEmpty)
    #expect(review.canApply)
    await review.apply()
    await review.apply()
    await review.retryFollow(first)
    await review.retryPin(feed)
    #expect(account.calls == [.follow(second)])
    #expect(review.followStatus(second) == .confirmed)
  }

  @Test func respectsExistingChangesAndLateOptOut() async {
    let account = ReviewAccount()
    account.checks[.pin(feed)] = .alreadySatisfied
    let review = account.model([person(first), person(second)], [option(feed)])
    await review.prepare()
    account.checks[.follow(first)] = .alreadySatisfied
    account.checks[.follow(second)] = .unavailable
    await review.apply()
    #expect(review.followStatus(first) == .alreadySatisfied)
    #expect(review.followStatus(second) == .unavailable)
    #expect(review.pinStatus(feed) == .alreadySatisfied)
    #expect(account.calls.isEmpty)
    #expect(!review.canRetry)
  }

  @Test func secondTapAndConcurrentReviewCannotRaceAnInFlightFollow() async {
    let account = ReviewAccount()
    let review = account.model([person(first)])
    let concurrent = account.model([person(first)])
    await review.prepare()
    await concurrent.prepare()
    account.duringWrite = { [weak review, weak concurrent, weak account] in
      account?.duringWrite = nil
      await review?.apply()
      await concurrent?.apply()
    }
    await review.apply()
    await concurrent.apply()
    #expect(review.followStatus(first) == .confirmed)
    #expect(concurrent.followStatus(first) == .alreadySatisfied)
    #expect(account.calls == [.follow(first)])
  }

  @Test func partialFailureCanOnlyRetryFailedItems() async {
    let account = ReviewAccount()
    let review = account.model([person(first), person(second)], [option(feed)])
    account.fail = [.follow(second), .pin(feed)]
    await review.prepare()
    await review.apply()
    #expect(account.calls == [.follow(first), .follow(second), .pin(feed)])
    #expect(review.canRetry)
    await review.retryFollow(first)
    account.fail = []
    await review.retryPin(feed)
    await review.retryPin(feed)
    #expect(review.pinStatus(feed) == .confirmed)
    #expect(review.followStatus(second) == .failed)
    await review.retryFollow(second)
    #expect(!review.hasUnresolved)
    #expect(!review.canRetry)
    #expect(account.calls == [.follow(first), .follow(second), .pin(feed), .pin(feed), .follow(second)])
    account.checks[.follow(first)] = .ready
    await review.reconcile()
    #expect(review.followStatus(first) == .unavailable)
    #expect(!review.canRetry)
  }

  @Test func timeoutReadsBackBeforeAllowingRetry() async {
    let account = ReviewAccount()
    let review = account.model([person(first)], [option(feed)])
    account.timeouts = [.follow(first), .pin(feed)]
    account.afterWrite = { [weak account] target in
      account?.checks[target] = target == .follow(first) ? .alreadySatisfied : .unknown
    }
    await review.prepare()
    await review.apply()
    #expect(review.followStatus(first) == .confirmed)
    #expect(review.pinStatus(feed) == .checking)
    #expect(review.hasUnresolved)
    await review.retryPin(feed)
    account.checks[.pin(feed)] = .alreadySatisfied
    await review.reconcile()
    #expect(review.pinStatus(feed) == .confirmed)
    #expect(!review.hasUnresolved)
    #expect(account.calls == [.follow(first), .pin(feed)])
  }

  @Test func missingEvidenceRequiresExplicitRecheck() async {
    let account = ReviewAccount()
    account.checks[.follow(first)] = .unknown
    let review = account.model([person(first)])
    await review.prepare()
    await review.apply()
    #expect(!review.canApply)
    account.checks[.follow(first)] = .ready
    await review.reconcile()
    #expect(review.canApply)
    account.checks[.follow(first)] = .unknown
    await review.apply()
    account.checks[.follow(first)] = .alreadySatisfied
    await review.reconcile()
    #expect(review.followStatus(first) == .alreadySatisfied)
    #expect(account.calls.isEmpty)
  }

  @Test func accountAndCatalogAreCheckedAcrossSuspensions() async {
    let account = ReviewAccount()
    let old = account.model([person(first)])
    await old.prepare()
    account.afterInspect = { [weak account] in account?.active = false }
    await old.apply()
    #expect(old.accountChanged)
    account.active = true
    account.afterInspect = nil
    await old.retryFollow(first)
    let stale = account.model([person(second)])
    await stale.prepare()
    account.catalog = "catalog-2"
    await stale.apply()
    #expect(stale.catalogChanged)
    #expect(account.calls.isEmpty)
  }

  @Test func cancellationLeavesRecoverableReceiptAndDoesNotStartNextItem() async {
    let account = ReviewAccount()
    let people = [person(first), person(second)]
    let review = account.model(people)
    await review.prepare()
    account.afterWrite = { _ in withUnsafeCurrentTask { $0?.cancel() } }
    await Task { @MainActor in await review.apply() }.value
    #expect(review.hasUnresolved)
    #expect(account.calls == [.follow(first)])
    account.afterWrite = nil
    let restored = await account.resume(people.reversed())
    #expect(restored?.people.map(\.did) == [first, second])
    #expect(restored?.followStatus(first) == .confirmed)
    #expect(restored?.followStatus(second) == .failed)
    #expect(account.calls == [.follow(first)])
    await restored?.retryFollow(second)
    #expect(account.calls == [.follow(first), .follow(second)])
    let finished = await account.resume(people)
    #expect(finished == nil)
  }

  @Test func processRecoveryRequiresSameViewerSourceVersionAndEveryUnresolvedTarget() async throws {
    let suite = "CommunityReviewTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let account = ReviewAccount()
    account.store = CommunityReviewReceiptStore(defaults: defaults)
    let people = [person(first), person(second)]
    let review = account.model(people)
    account.fail = [.follow(second)]
    await review.prepare()
    await review.apply()
    account.store = CommunityReviewReceiptStore(defaults: defaults)
    let missing = await account.resume([person(first)])
    #expect(missing == nil)
    account.source += 1
    let wrongSource = await account.resume(people)
    #expect(wrongSource == nil)
    account.source -= 1
    account.catalog = "catalog-2"
    let stale = await account.resume(people)
    #expect(stale == nil)
    account.catalog = account.version
    let other = await CommunityReviewModel.resume(
      accountDID: "other", catalogVersion: account.version, people: people, feeds: [],
      dependencies: account.dependencies)
    #expect(other == nil)
    let restored = await account.resume(people + [person("extra")])
    #expect(restored?.people.map(\.did) == [first, second])
    #expect(account.calls == [.follow(first), .follow(second)])
    CommunityReviewReceiptStore.clear(accountDID: account.did, in: defaults)
    let cleared = await account.resume(people)
    #expect(cleared == nil)
  }

  @Test func offlineFixtureCanRecoverFromOneFailure() async {
    let account = ReviewAccount()
    let review = CommunityReviewModel(
      accountDID: account.did, catalogVersion: account.version,
      people: [person(first)], feeds: [option(feed)],
      dependencies: .fixture(accountDID: account.did, catalogVersion: account.version, failFirst: true))
    await review.prepare()
    await review.apply()
    #expect(review.followStatus(first) == .failed)
    #expect(review.pinStatus(feed) == .confirmed)
    await review.retryFollow(first)
    #expect(review.followStatus(first) == .confirmed)
    #expect(!review.hasUnresolved)
  }

  @Test func expiredReceiptIsNotOfferedAgain() async {
    let account = ReviewAccount()
    var date = Date().addingTimeInterval(1)
    account.store = CommunityReviewReceiptStore(defaults: nil, now: { date })
    account.fail = [.follow(first)]
    let review = account.model([person(first)])
    await review.prepare()
    await review.apply()
    let valid = await account.resume([person(first)])
    #expect(valid?.canRetry == true)
    date.addTimeInterval(24 * 60 * 60)
    let expired = await account.resume([person(first)])
    #expect(expired == nil)
  }
}

extension CommunityReviewModelTests {
  @Test(arguments: [CommunityReviewStatus.pending, .checking, .failed, .unavailable])
  func recoveryNeverDropsUnconfirmedRows(_ status: CommunityReviewStatus) {
    let account = ReviewAccount()
    let receipt = CommunityReviewReceipt(
      id: UUID(), createdAt: Date(), catalogVersion: account.version,
      entries: [
        .init(target: .follow(first), sourceID: account.source, submitted: status != .pending, status: status),
        .init(target: .pin(feed), sourceID: nil, submitted: true, status: .failed)
      ])
    account.store.update(receipt, accountDID: account.did)
    let unsafe = account.store.latest(
      accountDID: account.did, catalogVersion: account.version, offered: [.pin(feed)], sourceID: { _ in nil })
    #expect(unsafe == nil)
  }

  @Test func setupCanRecoverFailedPinAfterConfirmedFollowLeavesSuggestions() async throws {
    let account = ReviewAccount()
    account.setup = true
    account.fail = [.pin(feed)]
    let review = account.model([person(first)], [option(feed)])
    await review.prepare()
    await review.apply()
    #expect(review.followStatus(first) == .confirmed)
    #expect(review.pinStatus(feed) == .failed)
    account.inspected = []
    account.setup = false
    let differentSource = await account.resume([], [option(feed)])
    #expect(differentSource == nil)
    account.setup = true
    let result = await account.resume([person(second)], [option("extra"), option(feed)])
    let restored = try #require(result)
    #expect(account.inspected == [[.pin(feed)]])
    #expect(restored.people.isEmpty)
    #expect(restored.feeds.map(\.uri) == [feed])
    #expect(account.calls == [.follow(first), .pin(feed)])
    account.fail = []
    await restored.retryFollow(first)
    await restored.retryPin(feed)
    #expect(account.calls == [.follow(first), .pin(feed), .pin(feed)])
    let finished = await account.resume([], [option(feed)])
    #expect(finished == nil)
  }

  @Test func recoveryRequiresAllUnresolvedTargetsEvenIfCompletedRowsAreMissing() async throws {
    let account = ReviewAccount()
    account.fail = [.follow(second), .pin(feed)]
    let review = account.model([person(first), person(second)], [option(feed)])
    await review.prepare()
    account.checks[.follow(first)] = .alreadySatisfied
    await review.apply()
    #expect(review.followStatus(first) == .alreadySatisfied)
    account.inspected = []
    let incomplete = await account.resume([], [option(feed)])
    #expect(incomplete == nil)
    #expect(account.inspected.isEmpty)
    let result = await account.resume([person(second)], [option(feed)])
    let restored = try #require(result)
    #expect(account.inspected == [[.follow(second), .pin(feed)]])
    #expect(restored.people.map(\.did) == [second])
    #expect(restored.feeds.map(\.uri) == [feed])
    #expect(account.calls == [.follow(second), .pin(feed)])
  }
}
