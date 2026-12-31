import Foundation
import Testing

@testable import Catbird

@MainActor
struct CommunityReviewSourceTests {
  private typealias Target = CommunityReviewTarget
  private let current = Target.follow("current")
  private let removed = Target.follow("removed")
  private let feed = Target.pin("feed")
  private let discover = Target.pin("discover")

  @Test func onlyExplicitlyMissingSourceIsRemovedFromMixedSetup() async throws {
    var catalogs = 0
    var reads: [Int] = []
    let result = try await CommunityReviewSources.resolve(
      [current, removed, feed, discover],
      sourceID: { target in
        if target == self.discover { return nil }
        return target == self.current ? 0 : 2
      },
      checkCatalog: { catalogs += 1 },
      fetch: { id in
        reads.append(id)
        guard id != 2 else { throw CommunityResolutionError.notFound }
        // A different community cannot authorize a vanished group's options.
        return [self.current, self.feed, self.removed, .follow("unreviewed")]
      })
    #expect(catalogs == 1)
    #expect(reads.sorted() == [0, 2])
    #expect(result.permitted == [current, discover])
    #expect(result.unavailable == [removed, feed])
  }

  @Test(arguments: [CatbirdIntelligenceError.invalidResponse(404), .serviceUnavailable, .invalidResponse(401)])
  func unknownResponseCannotAuthorizePartialSelections(_ error: CatbirdIntelligenceError) async throws {
    do {
      _ = try await CommunityReviewSources.resolve(
        [current, removed, discover],
        sourceID: { $0 == self.discover ? nil : 2 },
        checkCatalog: {},
        fetch: { _ in throw error })
      Issue.record("A transport failure returned a usable review")
    } catch let caught as CatbirdIntelligenceError {
      #expect(caught == error)
    }
  }

  @Test func confirmationCanCheckAnOmittedPersonOnlyWhileTheSourceStillExists() async throws {
    let result = try await CommunityReviewSources.resolve(
      [current, removed], sourceID: { $0 == self.current ? 0 : 2 }, purpose: .confirmation,
      checkCatalog: { Issue.record("A recorded source must use its own lookup") },
      fetch: { id in
        guard id == 0 else { throw CommunityResolutionError.notFound }
        return [.follow("another")]
      })
    // The current community's former suggestion may be checked for an
    // existing relationship. Neither person may be offered as a new follow.
    #expect(result.unavailable == [removed])
    #expect(result.permitted.isEmpty)
  }

  @Test func independentFeedsRequireCurrentCatalog() async throws {
    do {
      _ = try await CommunityReviewSources.resolve(
        [discover], sourceID: { _ in nil },
        checkCatalog: { throw CommunityReviewContextError.catalogChanged },
        fetch: { _ in
          Issue.record("Independent feeds do not use a community lookup")
          return []
        })
      Issue.record("An expired catalog returned a usable review")
    } catch CommunityReviewContextError.catalogChanged {
      return
    }
  }

  @Test func unscopedPeopleAndInvalidSourcesAreUnavailableWithoutReadingThem() async throws {
    let result = try await CommunityReviewSources.resolve(
      [current, removed, feed],
      sourceID: { $0 == self.current ? nil : -1 },
      checkCatalog: {},
      fetch: { _ in
        Issue.record("An invalid source reached the service")
        return []
      })
    #expect(result.permitted.isEmpty)
    #expect(result.unavailable == [current, removed, feed])
  }
}
