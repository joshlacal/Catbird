import Foundation
import PetrelCatbird
import Testing

@testable import Catbird

@MainActor
extension OnboardingIntelligenceTests {
  @Test("Regenerating setup after an interrupted follow recovers only the unfinished pin")
  func interruptedSetupRetainsPendingPin() async throws {
    let suite = "CommunitySetupReceiptTests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let account = ReviewAccount()
    let service = MockIntelligenceService()
    service.catalogVersion = account.version
    service.solveVersion = account.version
    let viewer = "did:plc:setupreceiptviewer"
    let (did, feed) = try await Self.interruptSetup(viewer, service, account, defaults)

    // A fresh solve still includes this candidate. The actual viewer-aware
    // lineup drops them during hydration, including their old source mapping.
    service.followedDIDs = [did]
    account.inspected = []
    let (session, options) = try await Self.setupChooser(viewer, service, account, defaults)
    #expect(!options.people.contains { $0.did == did })
    #expect(options.followSources[did] == nil)
    #expect(options.feedSources[feed] == 497)
    await session.load()
    #expect(account.inspected.contains([.follow(did)]))
    #expect(session.selection.isEmpty)
    #expect(session.review == nil)
    let unfinished = try #require(session.unfinished)
    await session.resume()
    let review = try #require(session.review)
    #expect(review === unfinished)
    #expect(review.people.isEmpty)
    #expect(review.feeds.map(\.uri) == [feed])
    #expect(review.pinStatus(feed) == .failed)
    await session.retry(.follow(did), in: review)
    #expect(account.calls == [.follow(did)])
    await session.retry(.pin(feed), in: review)
    #expect(review.pinStatus(feed) == .confirmed)
    #expect(!review.hasUnresolved)
    #expect(account.calls == [.follow(did), .pin(feed)])
    #expect(service.writes == 0)
  }

  private static func interruptSetup(
    _ viewer: String, _ service: MockIntelligenceService, _ account: ReviewAccount, _ defaults: UserDefaults
  ) async throws -> (String, String) {
    let (session, options) = try await setupChooser(viewer, service, account, defaults)
    let did = try #require(options.people.first?.did)
    let feed = try #require(options.feeds.first?.uri)
    #expect(options.followSources[did] == 497)
    #expect(options.feedSources[feed] == 497)
    await session.load()
    session.toggle(.follow(did))
    session.toggle(.pin(feed))
    await session.preview()
    let draft = try #require(session.review)
    // The synthetic account accepts the follow but its reply never reaches
    // the review. Cancel just the writer, before it can begin the pin.
    account.afterWrite = { target in
      if target == .follow(did) { withUnsafeCurrentTask { $0?.cancel() } }
    }
    await Task { @MainActor in await session.apply(draft) }.value
    account.afterWrite = nil
    session.end()
    #expect(account.calls == [.follow(did)])
    #expect(account.checks[.follow(did)] == .alreadySatisfied)
    let store = CommunityReviewReceiptStore(defaults: defaults)
    let receipt = try #require(
      store.latest(
        accountDID: viewer, catalogVersion: account.version, offered: [.follow(did), .pin(feed)], sourceID: { _ in 497 }
      ))
    #expect(
      receipt.entries == [
        .init(target: .follow(did), sourceID: 497, submitted: true, status: .checking),
        .init(target: .pin(feed), sourceID: 497, submitted: false, status: .pending)
      ])
    return (did, feed)
  }

  private static func setupChooser(
    _ viewer: String, _ service: MockIntelligenceService, _ account: ReviewAccount, _ defaults: UserDefaults
  ) async throws -> (CommunityReviewSession, SceneOnboardingViewModel.SetupOptions) {
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.advanceFromExplorerToSetup()
    let options = try #require(model.setupOptions(for: viewer))
    let origin = CommunityReviewSources.Origin(
      communityID: nil, followSources: options.followSources, feedSources: options.feedSources)
    let fixture = account.dependencies
    var dependencies = CommunityReviewDependencies(
      accountDID: viewer, isCurrent: fixture.isCurrent, inspect: fixture.inspect, submit: fixture.submit,
      receipts: CommunityReviewReceiptStore(defaults: defaults), sourceID: origin.sourceID)
    dependencies.recoverySources = Set(model.orderedSelectedCommunityIds)
    dependencies.confirmOmittedFollows = { omitted, catalog in
      #expect(Set(omitted.keys) == service.followedDIDs)
      #expect(Set(omitted.values) == [497])
      let checks = try await fixture.inspect(omitted.keys.map(CommunityReviewTarget.follow), catalog)
      return Set(omitted.keys.filter { checks[.follow($0)] == .alreadySatisfied })
    }
    let session = CommunityReviewSession(
      accountDID: viewer, catalogVersion: model.catalogVersion,
      people: options.people, feeds: options.feeds, dependencies: dependencies)
    return (session, options)
  }
}
