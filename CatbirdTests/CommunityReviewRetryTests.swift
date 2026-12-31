import Foundation
import Testing

@testable import Catbird

extension CommunityReviewModelTests {
  @Test func independentConfirmationDuringInitialReadCannotReopenTheSameFollow() async {
    let account = ReviewAccount()
    let writer = account.model([person(first)])
    await writer.prepare()
    let pending = account.model([person(first), person(second)])
    account.duringInspect = { [weak account] in
      account?.duringInspect = nil
      await writer.apply()
      account?.checks[.follow(self.first)] = .ready
    }
    await pending.prepare()
    #expect(pending.followStatus(first) == .unavailable)
    #expect(pending.followStatus(second) == .pending)
    await pending.apply()
    #expect(account.calls == [.follow(first), .follow(second)])
  }

  @Test func independentConfirmationRetiresOnlyTheMatchingRetryAcrossSources() async throws {
    let account = ReviewAccount()
    let earlier = account.model([person(first), person(second)])
    account.fail = [.follow(first), .follow(second)]
    await earlier.prepare()
    await earlier.apply()
    #expect(earlier.canRetry)
    account.source += 1
    account.fail = []
    let another = account.model([person(first)])
    await another.prepare()
    await another.apply()
    #expect(another.followStatus(first) == .confirmed)

    account.checks[.follow(first)] = .ready
    await earlier.retryFollow(first)
    #expect(earlier.reviewSuperseded)
    #expect(account.calls == [.follow(first), .follow(second), .follow(first)])
    #expect(await account.resume([person(second)]) == nil)
    account.source -= 1
    let remaining = await account.resume([person(first), person(second)])
    let restored = try #require(remaining)
    #expect(restored.people.map(\.did) == [second])
    await restored.retryFollow(second)
    #expect(account.calls == [.follow(first), .follow(second), .follow(first), .follow(second)])
  }

  @Test func independentConfirmationSurvivesRelaunchAndLeavesOtherAccountsAlone() async throws {
    let suite = "CommunityReviewRetryTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let account = ReviewAccount()
    account.store = CommunityReviewReceiptStore(defaults: defaults)
    let people = [person(first)]
    let earlier = account.model(people)
    account.fail = [.follow(first)]
    await earlier.prepare()
    await earlier.apply()
    let otherViewer = "did:plc:other"
    let control = CommunityReviewReceipt(
      id: UUID(), createdAt: Date(), catalogVersion: account.version,
      entries: [.init(target: .follow(first), sourceID: account.source, submitted: false, status: .failed)])
    account.store.update(control, accountDID: otherViewer)

    account.fail = []
    let another = account.model(people)
    await another.prepare()
    await another.apply()
    account.store = CommunityReviewReceiptStore(defaults: defaults)
    account.checks[.follow(first)] = .ready
    #expect(await account.resume(people) == nil)
    #expect(account.store.isCurrent(control, accountDID: otherViewer))
    #expect(account.calls == [.follow(first), .follow(first)])
  }
}

extension CommunityReviewModelTests {
  @Test func anotherDraftCannotDuplicateAConfirmedFollowDuringAppViewLag() async {
    let account = ReviewAccount()
    let firstDraft = account.model([person(first)])
    let otherDraft = account.model([person(first), person(second)])
    await firstDraft.prepare()
    await otherDraft.prepare()
    await firstDraft.apply()
    account.checks[.follow(first)] = .ready
    #expect(otherDraft.followStatus(first) == .alreadySatisfied)
    await otherDraft.apply()
    #expect(account.calls == [.follow(first), .follow(second)])
    await otherDraft.reconcile()
    #expect(otherDraft.followStatus(first) == .unavailable)
    #expect(!otherDraft.canRetry)
  }

  @Test func activePickerRetiresOnlyTheConfirmedSelectionAndReleasesClosedDrafts() async {
    let account = ReviewAccount()
    let session = CommunityReviewSession(
      accountDID: account.did, catalogVersion: account.version,
      people: [person(first), person(second)], feeds: [], dependencies: account.dependencies)
    await session.load()
    session.toggle(.follow(first))
    session.toggle(.follow(second))
    weak var closed: CommunityReviewModel?
    do {
      let draft = account.model([person(first)])
      closed = draft
      await draft.prepare()
      await draft.apply()
    }
    #expect(closed == nil)
    account.checks[.follow(first)] = .ready
    #expect(session.selection == [.follow(second)])
    await session.preview()
    #expect(session.review?.people.map(\.did) == [second])
  }

  @Test func acceptedFollowWithStaleNegativeReadCannotBeSentAgain() async throws {
    let suite = "CommunityReviewRetryTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let account = ReviewAccount()
    account.store = CommunityReviewReceiptStore(defaults: defaults)
    let people = [person(first)]
    let original = account.model(people)
    let otherWindow = account.model(people)
    await original.prepare()
    await otherWindow.prepare()
    account.timeouts = [.follow(first)]
    await original.apply()
    await original.reconcile()
    #expect(original.followStatus(first) == .checking)
    #expect(!original.canRetry)
    account.timeouts = []
    await original.retryFollow(first)
    await otherWindow.apply()
    #expect(otherWindow.reviewSuperseded)
    account.store = CommunityReviewReceiptStore(defaults: defaults)
    let reopened = account.model(people)
    await reopened.prepare()
    #expect(reopened.followStatus(first) == .checking)
    #expect(!reopened.canApply)
    let result = await account.resume(people)
    let resumed = try #require(result)
    await resumed.retryFollow(first)
    #expect(!resumed.canRetry)
    #expect(resumed.followStatus(first) == .checking)
    account.checks[.follow(first)] = .alreadySatisfied
    await resumed.reconcile()
    #expect(resumed.followStatus(first) == .confirmed)
    #expect(!resumed.hasUnresolved)
    #expect(account.calls == [.follow(first)])
  }

  @Test func uncertainFollowDoesNotBlockADefinitelyFailedSibling() async throws {
    let account = ReviewAccount()
    let people = [person(first), person(second)]
    let review = account.model(people)
    account.timeouts = [.follow(first)]
    account.fail = [.follow(second)]
    await review.prepare()
    await review.apply()
    let result = await account.resume(people)
    let resumed = try #require(result)
    account.fail = []
    await resumed.retryFollow(first)
    await resumed.retryFollow(second)
    #expect(resumed.followStatus(first) == .checking)
    #expect(resumed.followStatus(second) == .confirmed)
    #expect(account.calls == [.follow(first), .follow(second), .follow(second)])
  }

  @Test func staleResumedWindowCannotResurrectCompletedFollow() async throws {
    let account = ReviewAccount()
    let people = [person(first)]
    let original = account.model(people)
    account.fail = [.follow(first)]
    await original.prepare()
    await original.apply()
    let result = await account.resume(people)
    let resumed = try #require(result)
    account.fail = []
    await original.retryFollow(first)
    #expect(original.followStatus(first) == .confirmed)
    account.checks[.follow(first)] = .ready
    #expect(await resumed.reconcile() == false)
    #expect(resumed.reviewSuperseded)
    await resumed.retryFollow(first)
    #expect(await account.resume(people) == nil)
    #expect(account.calls == [.follow(first), .follow(first)])
  }

  @Test func concurrentPinSuccessDuringReadCannotBeOverwritten() async throws {
    let account = ReviewAccount()
    let feeds = [option(feed)]
    let original = account.model([], feeds)
    account.fail = [.pin(feed)]
    await original.prepare()
    await original.apply()
    let result = await account.resume([], feeds)
    let stale = try #require(result)
    account.fail = []
    account.duringInspect = { [weak account] in
      account?.duringInspect = nil
      await original.retryPin(self.feed)
      account?.checks[.pin(self.feed)] = .ready
    }
    #expect(await stale.reconcile() == false)
    #expect(stale.reviewSuperseded)
    await stale.retryPin(feed)
    #expect(await account.resume([], feeds) == nil)
    #expect(account.calls == [.pin(feed), .pin(feed)])
  }

  @Test func oldRevisionCannotRetryAfterAnIdenticalFailure() async throws {
    let account = ReviewAccount()
    let people = [person(first)]
    let original = account.model(people)
    account.fail = [.follow(first)]
    await original.prepare()
    await original.apply()
    let result = await account.resume(people)
    let stale = try #require(result)
    await original.retryFollow(first)
    #expect(original.canRetry)
    await stale.retryFollow(first)
    #expect(stale.reviewSuperseded)
    #expect(!stale.canRetry)
    #expect(account.calls.count == 2)
  }

  @Test(arguments: [false, true])
  func receiptExpiryRejectsRetryEvenDuringFinalCheck(_ duringDispatch: Bool) async throws {
    var date = Date()
    let account = ReviewAccount()
    account.store = CommunityReviewReceiptStore(defaults: nil, now: { date })
    let people = [person(first)]
    let review = account.model(people)
    account.fail = [.follow(first)]
    await review.prepare()
    await review.apply()
    let result = await account.resume(people)
    let resumed = try #require(result)
    let expire = { date.addTimeInterval(24 * 60 * 60) }
    if duringDispatch { account.beforeDispatch = expire } else { expire() }
    await resumed.retryFollow(first)
    #expect(resumed.reviewSuperseded)
    #expect(!resumed.canRetry)
    #expect(account.calls == [.follow(first)])
    #expect(await account.resume(people) == nil)
  }

  @Test func pendingPinIsNotAFailedWriteAndConfirmsOnlyFromServer() async throws {
    let account = ReviewAccount()
    let feeds = [option(feed)]
    let review = account.model([], feeds)
    account.pendingSync = [.pin(feed)]
    await review.prepare()
    await review.apply()
    #expect(review.pinStatus(feed) == .pendingSync)
    #expect(review.hasUnresolved && !review.canRetry)
    account.checks[.pin(feed)] = .pin(intent: .pinned, serverPinned: nil)
    let result = await account.resume([], feeds)
    let restored = try #require(result)
    #expect(restored.pinStatus(feed) == .pendingSync)
    await restored.retryPin(feed)
    account.checks[.pin(feed)] = .pin(intent: .pinned, serverPinned: false)
    await restored.reconcile()
    #expect(restored.pinStatus(feed) == .pendingSync)
    account.checks[.pin(feed)] = .pin(intent: nil, serverPinned: true)
    await restored.reconcile()
    await restored.reconcile()
    #expect(restored.pinStatus(feed) == .confirmed)
    #expect(!restored.reviewSuperseded)
    #expect(await account.resume([], feeds) == nil)
    #expect(account.calls == [.pin(feed)])
  }

  @Test func newerUnpinOverridesPendingAndServerState() async {
    let account = ReviewAccount()
    let review = account.model([], [option(feed)])
    await review.prepare()
    account.pendingSync = [.pin(feed)]
    await review.apply()
    account.checks[.pin(feed)] = .pin(intent: .unpinned, serverPinned: true)
    await review.reconcile()
    #expect(review.pinStatus(feed) == .unavailable)
    #expect(CommunityReviewEligibility.pin(intent: .removed, serverPinned: nil) == .unavailable)
    #expect(CommunityReviewEligibility.pin(intent: nil, serverPinned: nil) == .unknown)
    account.checks[.pin(feed)] = .ready
    await review.reconcile()
    await review.retryPin(feed)
    #expect(account.calls == [.pin(feed)])
  }

  @Test func selectedFeedRequiresSameSourceAndCurrentGenerator() async throws {
    let account = ReviewAccount()
    let origin = CommunityReviewSources.Origin(communityID: nil, followSources: [:], feedSources: [feed: 0])
    #expect(origin.sourceID(.pin(feed)) == 0)
    #expect(origin.sourceID(.pin("discover")) == nil)
    let resolved = try await CommunityReviewSources.resolve(
      [.pin(feed), .pin("discover")], sourceID: origin.sourceID, checkCatalog: {},
      fetch: { id in
        #expect(id == 0)
        return []
      })
    #expect(resolved.unavailable == [.pin(feed)])
    #expect(resolved.permitted == [.pin("discover")])
    let feeds = [option(feed)]
    let original = account.model([], feeds)
    account.fail = [.pin(feed)]
    await original.prepare()
    await original.apply()
    account.source += 1
    #expect(await account.resume([], feeds) == nil)
    account.setup = true
    #expect(await account.resume([], feeds) == nil)
  }

  @Test func finalFollowCheckRequiresExactCurrentlyVisibleProfile() {
    typealias Check = CommunityReviewEligibility
    #expect(Check.person(first, profiles: [], failed: false, permitted: true) == .unavailable)
    #expect(Check.person(first, profiles: [person(second)], failed: false, permitted: true) == .unavailable)
    #expect(
      Check.person(first, profiles: [person(first, blocked: true)], failed: false, permitted: true) == .unavailable)
    #expect(Check.person(first, profiles: [person(first)], failed: true, permitted: true) == .unknown)
    #expect(Check.person(first, profiles: [person(first)], failed: false, permitted: false) == .unavailable)
    #expect(Check.person(first, profiles: [person(first)], failed: false, permitted: true) == .ready)
  }
}
