import Foundation
import Testing

@testable import Catbird

@MainActor
private final class ProfileInspectionFixture {
  let viewer = "did:plc:inspectviewer"
  let person = HydratedRecommendedProfile(
    did: "did:plc:person", handle: "person.example", displayName: "Example", bio: "")
  let other = HydratedRecommendedProfile(
    did: "did:plc:other", handle: "other.example", displayName: "Another", bio: "")
  let gate = CommunityProfileInspection()
  var active = true
  var visible = true
  var eligibility: CommunityReviewEligibility? = .ready
  var calls: [[CommunityReviewTarget]] = []
  var source: Int? = 0
  var onInspect: () throws -> Void = {}

  var dependencies: CommunityReviewDependencies {
    CommunityReviewDependencies(
      accountDID: viewer, isCurrent: { self.active },
      inspect: { targets, version in
        #expect(version == "catalog")
        self.calls.append(targets)
        try self.onInspect()
        return targets.reduce(into: [:]) { $0[$1] = self.eligibility }
      },
      submit: { _, _ in
        Issue.record("Opening a profile submitted a change")
        return .failed
      },
      receipts: CommunityReviewReceiptStore(defaults: nil), sourceID: { _ in self.source })
  }

  func session() -> CommunityReviewSession {
    CommunityReviewSession(
      accountDID: viewer, catalogVersion: "catalog", people: [person, other], feeds: [],
      dependencies: dependencies)
  }

  func check(_ target: HydratedRecommendedProfile? = nil, viewerDID: String? = nil) async
    -> CommunityProfileInspection.Result
  {
    await gate.verify(
      target ?? person, viewerDID: viewerDID ?? viewer, catalogVersion: "catalog",
      dependencies: dependencies, isCurrent: { self.visible })
  }
}

@MainActor
struct CommunityProfileInspectionTests {
  private let fixture = ProfileInspectionFixture()

  @Test func aPreviouslyFollowedPersonStillRequiresACurrentSuggestionForNavigation() async throws {
    let actor = CommunityReviewTarget.follow(fixture.person.did)
    let another = CommunityReviewTarget.follow(fixture.other.did)
    let source = try await CommunityReviewSources.resolve(
      [actor, another], sourceID: { _ in 0 }, purpose: .profile, checkCatalog: {}, fetch: { _ in [another] })
    #expect(source.permitted == [another])
    #expect(source.unavailable == [actor])
    let receipt = try await CommunityReviewSources.resolve(
      [actor], sourceID: { _ in 0 }, checkCatalog: {}, fetch: { _ in [another] })
    #expect(receipt.permitted.isEmpty)
    #expect(receipt.unavailable.isEmpty)
  }

  @Test func opensOnlyTheTappedPersonWithoutChangingTheDraft() async {
    let session = fixture.session()
    let person = fixture.person
    #expect(!CommunityProfileInspection.canInspect(person, in: session))
    await session.load()
    session.toggle(.follow(fixture.other.did))
    #expect(CommunityProfileInspection.canInspect(person, in: session))
    #expect(await fixture.check() == .open(person.did))
    #expect(fixture.calls.last == [.follow(person.did)])
    #expect(session.selection == [.follow(fixture.other.did)])
    #expect(session.review == nil)
    await session.preview()
    #expect(!CommunityProfileInspection.canInspect(person, in: session))
    #expect(CommunityProfileInspection.canInspect(fixture.other, in: session))
    session.end()
    #expect(!CommunityProfileInspection.canInspect(fixture.other, in: session))
  }

  @Test func returningAfterFollowingOnTheProfileDoesNotOfferAnotherFollow() async {
    let session = fixture.session()
    let person = fixture.person
    await session.load()
    session.toggle(.follow(person.did))
    #expect(await fixture.check() == .open(person.did))
    fixture.eligibility = .alreadySatisfied
    await session.load()
    #expect(session.selection.isEmpty)
    #expect(session.current.followStatus(person.did) == .alreadySatisfied)
    #expect(await fixture.check() == .open(person.did))
    #expect(!session.canReview)
  }

  @Test func noProfileFromUnverifiedOrMissingRows() async {
    let session = fixture.session()
    for value in [CommunityReviewEligibility.unknown, .pendingSync, .unavailable, nil] {
      fixture.eligibility = value
      await session.load()
      #expect(!CommunityProfileInspection.canInspect(fixture.person, in: session))
      #expect(await fixture.check() == .refresh)
    }
    fixture.onInspect = { throw CommunityReviewContextError.catalogChanged }
    #expect(await fixture.check() == .refresh)
    fixture.onInspect = { throw URLError(.timedOut) }
    #expect(await fixture.check() == .refresh)
  }

  @Test func rejectsInvalidContextBeforeReadingAnyIdentity() async {
    let blocked = HydratedRecommendedProfile(
      did: "did:plc:blocked", handle: "blocked.example", displayName: "Blocked", bio: "", isBlockedOrMuted: true)
    #expect(await fixture.check(blocked) == .interrupted)
    #expect(await fixture.check(viewerDID: "did:plc:different") == .interrupted)
    fixture.source = nil
    #expect(await fixture.check() == .interrupted)
    fixture.source = -1
    #expect(await fixture.check() == .interrupted)
    fixture.source = 0
    fixture.active = false
    #expect(await fixture.check() == .interrupted)
    #expect(fixture.calls.isEmpty)
  }

  @Test func discardsLateRepliesWhenTheViewerOrScreenChanges() async {
    fixture.onInspect = { [weak fixture] in fixture?.active = false }
    #expect(await fixture.check() == .interrupted)
    fixture.active = true
    fixture.onInspect = { [weak fixture] in fixture?.visible = false }
    #expect(await fixture.check() == .interrupted)
    fixture.visible = true
    fixture.onInspect = { [weak fixture] in fixture?.gate.cancel() }
    #expect(await fixture.check() == .interrupted)
    #expect(fixture.gate.checking == nil)
    #expect(fixture.calls.count == 3)
  }
}
