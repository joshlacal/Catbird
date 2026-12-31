import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite(.serialized)
@MainActor
struct CommunitySelectionBoundaryTests {
  private typealias Target = CommunityReviewTarget

  @Test(arguments: [false, true], [false, true])
  func twoPeopleStayExplicitAcrossReviewAndRecovery(onlyTwoVisible: Bool, alsoPin: Bool) async throws {
    let fixture = SelectionBoundaryFixture()
    let people = fixture.people
    #expect(people.count == 80)
    let chosen = [people[0], people[79]]
    let first = Target.follow(chosen[0].did)
    let second = Target.follow(chosen[1].did)
    let another = Target.follow(people[40].did)
    let pin = Target.pin(fixture.suggested)
    let authorized = [first, second] + (alsoPin ? [pin] : [])

    let session = fixture.session(offering: onlyTwoVisible ? chosen : people)
    await session.load()
    #expect(session.offers.people.count == (onlyTwoVisible ? 2 : 80))
    #expect(session.selection.isEmpty)
    session.toggle(.pin(fixture.existing))
    if onlyTwoVisible { session.toggle(another) }
    session.toggle(second)
    session.toggle(first)
    if alsoPin { session.toggle(pin) }
    #expect(session.selection == Set(authorized))

    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.people.map(\.did) == chosen.map(\.did))
    #expect(draft.feeds.map(\.uri) == (alsoPin ? [fixture.suggested] : []))
    #expect(fixture.account.inspected.last == authorized)
    #expect(fixture.account.calls.isEmpty)
    fixture.checkPins(added: false)

    // A definite rejection permits an explicit retry. A confirmed follow must never be replayed.
    fixture.account.fail = [second]
    await session.apply(draft)
    #expect(draft.status(of: first) == .confirmed)
    #expect(draft.status(of: second) == .failed)
    #expect(fixture.account.calls == authorized)
    fixture.checkPins(added: alsoPin)
    session.end()

    try await verifyRecovery(fixture, authorized: authorized)
  }

  private func verifyRecovery(_ fixture: SelectionBoundaryFixture, authorized: [Target]) async throws {
    let first = authorized[0]
    let second = authorized[1]
    let another = Target.follow(fixture.people[40].did)
    let pin = Target.pin(fixture.suggested)
    let alsoPin = authorized.contains(pin)
    fixture.account.fail = []
    // A new lineup drops the confirmed follow and can show many previously unseen options.
    let reopened = fixture.session(offering: Array(fixture.people.dropFirst().reversed()))
    await reopened.load()
    #expect(reopened.selection.isEmpty)
    await reopened.resume()
    let restored = try #require(reopened.review)
    #expect(restored.people.map { Target.follow($0.did) } == [second])
    #expect(restored.feeds.map(\.uri) == (alsoPin ? [fixture.suggested] : []))
    #expect(restored.canRetry)
    await reopened.retry(first, in: restored)
    await reopened.retry(another, in: restored)
    await reopened.retry(pin, in: restored)
    #expect(fixture.account.calls == authorized)
    await reopened.retry(second, in: restored)
    await reopened.retry(second, in: restored)
    await reopened.load()
    #expect(!restored.hasUnresolved)
    #expect(restored.status(of: second) == .confirmed)
    let remaining = fixture.people.filter { !authorized.contains(.follow($0.did)) }
    let final = fixture.session(offering: remaining)
    await final.load()
    #expect(final.unfinished == nil)
    #expect(final.selection.isEmpty)
    #expect(fixture.account.calls == authorized + [second])
    fixture.checkPins(added: alsoPin)
  }
}

@MainActor
private final class SelectionBoundaryFixture {
  typealias Target = CommunityReviewTarget

  // Setup can combine several sources. A single detail does not hydrate 80 people.
  let people: [HydratedRecommendedProfile] = (0..<80).map { index in
    .init(
      did: "did:web:person\(index).example", handle: "person\(index).example", displayName: "Person \(index)",
      bio: "", isBlockedOrMuted: false)
  }
  let account = ReviewAccount()
  let existing = "at://did:plc:maker/app.bsky.feed.generator/existing"
  let suggested = "at://did:plc:maker/app.bsky.feed.generator/suggested"
  private let saved = "at://did:plc:maker/app.bsky.feed.generator/saved"
  private let viewer = "did:web:selection-boundary.example"
  private let preferences: Preferences
  private var pinWrites: [[String]] = []

  private var original: [String] { [existing, "following", "at://did:plc:other/app.bsky.feed.generator/last"] }

  init() {
    preferences = Preferences(accountDID: viewer)
    preferences.pinnedFeeds = original
    preferences.savedFeeds = [saved]
  }

  func checkPins(added: Bool) {
    let expected = original + (added ? [suggested] : [])
    #expect(preferences.pinnedFeeds == expected)
    #expect(preferences.savedFeeds == [saved])
    #expect(pinWrites == (added ? [expected] : []))
  }

  func session(offering offered: [HydratedRecommendedProfile]) -> CommunityReviewSession {
    let recorder = account.dependencies
    let library = FeedLibraryActions(
      accountDID: viewer, read: { self.preferences },
      persist: { updated in
        self.pinWrites.append(updated.pinnedFeeds)
        return .synced
      })
    let origins = CommunityReviewSources.Origin(
      communityID: nil,
      followSources: Dictionary(uniqueKeysWithValues: people.enumerated().map { ($0.element.did, $0.offset / 5) }),
      feedSources: [:])
    let allPeople = Set(people.map { Target.follow($0.did) })
    let dependencies = CommunityReviewDependencies(
      accountDID: viewer, isCurrent: recorder.isCurrent,
      inspect: { targets, version in
        let sources = try await CommunityReviewSources.resolve(
          targets, sourceID: origins.sourceID, checkCatalog: {},
          fetch: { source in allPeople.filter { origins.sourceID($0) == source } })
        var results = try await recorder.inspect(targets, version)
        for target in targets {
          if !sources.permitted.contains(target) {
            results[target] = .unavailable
          } else if case .pin(let uri) = target {
            results[target] = .pin(intent: nil, serverPinned: self.preferences.pinnedFeeds.contains(uri))
          }
        }
        return results
      },
      submit: { target, stillCurrent in
        let status = try await recorder.submit(target, stillCurrent)
        guard case .pin(let raw) = target, status == .confirmed else { return status }
        _ = try await library.add(ATProtocolURI(uriString: raw), to: .pinned)
        return .checking
      },
      receipts: recorder.receipts, sourceID: origins.sourceID)
    let feeds = [existing, suggested, saved].map { uri in
      HydratedFeedOption(
        uri: uri, displayName: "Example", creatorHandle: "creator.example", description: "", communityTitle: "")
    }
    return CommunityReviewSession(
      accountDID: viewer, catalogVersion: account.version, people: offered, feeds: feeds, dependencies: dependencies)
  }
}
