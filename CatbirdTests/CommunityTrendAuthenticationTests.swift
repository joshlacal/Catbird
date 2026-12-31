import Foundation
import Testing

@testable import Catbird

@Suite("Community trend authentication")
struct CommunityTrendAuthenticationTests {
  private func decode(_ unauthenticated: Bool?, empty: Bool = false) throws -> ClusterTrendsOutput {
    let item = ClusterTrendItem(
      trendId: "c7_nature", dedupKey: "nature", communityId: 7, communityLabel: "Nature",
      label: "Birds", metrics: .init(authors6h: 12, posts6h: 20),
      samplePosts: [.init(post: "at://did:web:bird.test/app.bsky.feed.post/example")])
    let payload = ClusterTrendsOutput(
      sourceVersion: "catalog", refreshedAt: "2026-12-27T10:00:00Z",
      unauthenticated: unauthenticated, trends: empty ? [] : [item], cursor: "next")
    return try JSONDecoder().decode(ClusterTrendsOutput.self, from: JSONEncoder().encode(payload))
  }

  @Test(
    "Explicitly signed-out results never seed an account’s list, including an empty success", arguments: [true, false])
  func rejectPublicList(empty: Bool) throws {
    let response = try decode(true, empty: empty)
    #expect(response.unauthenticated == true)
    #expect(throws: CatbirdIntelligenceError.clientUnavailable) {
      try response.validatedForActiveViewer()
    }
  }

  @Test("Signed-in and older responses keep the service’s rows, references and cursor")
  func preserveSupportedLists() throws {
    for flag: Bool? in [false, nil] {
      let response = try decode(flag)
      let accepted = try response.validatedForActiveViewer()
      #expect(accepted == response)
      #expect(accepted.unauthenticated == flag)
      #expect(accepted.trends.first?.samplePosts.count == 1)
      #expect(accepted.cursor == "next")
    }
  }
}
