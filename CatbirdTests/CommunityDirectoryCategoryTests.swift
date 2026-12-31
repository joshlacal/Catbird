import Foundation
import PetrelCatbird
import Testing

@testable import Catbird

@MainActor
struct CommunityDirectoryCategoryTests {
  // Category sizes only, from the approved plan's coverage.json (s17_rev7_everyday_20261203).
  @Test(
    "Every large category preserves a filtered search past 48 results",
    arguments: [
      ("arts_illustration", 204), ("books_writing_comics", 139), ("film_tv_anime", 135),
      ("games_interactive", 185), ("music_audio", 101), ("news_civics_history", 59),
      ("science_nature", 134), ("software_ai_tech", 74), ("sports_motorsport", 135),
      ("world_languages", 190)
    ])
  func filteredPages(category: String, count: Int) async throws {
    let name = "CommunityDirectoryCategoryTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let pages = Pages(category: category, count: count)
    let model = CommunityDirectoryModel(viewerDID: "did:plc:synthetic", store: .init(defaults: defaults)) {
      try await pages.next($0, $1, $2, $3)
    }

    await model.load(query: "  Café 日本語  ", category: category)
    for offset in stride(from: 0, to: pages.ids.count, by: 24) {
      if offset > 0 { await model.loadMore() }
      let end = min(offset + 24, pages.ids.count)
      #expect(pages.requests == offset / 24 + 1)
      #expect(model.phase == .loaded)
      #expect(!model.pageFailed && !model.repeatedCursor)
      #expect(model.hasMore == (end < pages.ids.count))
      #expect(model.rows.map(\.id.communityID) == Array(1...pages.ids[end - 1]))
      #expect(model.rows.allSatisfy { $0.macroCategory == category })
    }
    #expect(model.rows.count == count)
    let requests = pages.requests
    await model.loadMore()
    #expect(pages.requests == requests)
  }

  @MainActor
  private final class Pages {
    let category: String
    let ids: [Int]
    private(set) var requests = 0

    init(category: String, count: Int) {
      self.category = category
      // Page three repeats group 48. Group 49 has the same title but must remain distinct.
      ids = Array(1...48) + Array(48...count)
    }

    func next(
      _ query: String?, _ category: String?, _ limit: Int, _ cursor: String?
    ) throws -> BlueCatbirdIntelListCommunities.Output {
      let offset = requests * 24
      requests += 1
      try #require(offset < ids.count)
      #expect(query == "Café 日本語")
      #expect(category == self.category)
      #expect(limit == 24)
      #expect(cursor == (offset == 0 ? nil : "next-\(offset)"))
      let end = min(offset + 24, ids.count)
      let rows = try ids[offset..<end].map { id in
        let title = (48...49).contains(id) ? "Café 日本語" : "Café 日本語 \(id)"
        return try OnboardingIntelligenceTests.makeCommunity(id: id, title: title, category: self.category)
      }
      return .init(
        catalogVersion: "synthetic", totalCount: ids.count - 1,
        cursor: end < ids.count ? "next-\(end)" : nil, scenes: [], communities: rows)
    }
  }
}
