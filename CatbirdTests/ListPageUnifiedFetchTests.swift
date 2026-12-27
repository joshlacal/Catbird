import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Unified list page fetch and metadata cache write-through", .serialized)
struct ListPageUnifiedFetchTests {
  private static let curatedListURI = "at://\(ProfileSectionStubServer.ownerDID)/app.bsky.graph.list/l1"
  private static let moderationListURI =
    "at://\(ProfileSectionStubServer.ownerDID)/app.bsky.graph.list/moderation-list"

  private func withStubServer(
    _ check: (ProfileSectionStubServer, AppState) async throws -> Void
  ) async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    defer { ProfileSectionStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    let state = AppState(userDID: ProfileSectionStubServer.ownerDID, client: client)
    defer { state.cleanup() }
    try await check(server, state)
  }

  @Test("getListPage returns metadata and members in one request and populates the metadata cache")
  func getListPageWritesThroughToCache() async throws {
    try await withStubServer { server, state in
      let page = try await state.listManager.getListPage(Self.curatedListURI)

      #expect(server.listLoads == 1)
      #expect(page.list.name == "List 1")
      #expect(page.members.map(\.displayName) == ["List Reader"])
      #expect(page.items.count == 1)
      #expect(state.listManager.listDetails[Self.curatedListURI]?.name == "List 1")

      // Subsequent metadata-only read should hit the warm cache with no additional network call.
      let cached = try await state.listManager.getListDetails(Self.curatedListURI)
      #expect(cached.name == "List 1")
      #expect(server.listLoads == 1)
    }
  }

  @Test("ListDetailViewModel loads a moderation list and refreshes in one getList request each")
  func listDetailModerationSingleRequestLoadAndRefresh() async throws {
    try await withStubServer { server, state in
      let model = try #require(ListDetailViewModel(listURIString: Self.moderationListURI, appState: state))

      await model.loadInitialData()

      #expect(server.listLoads == 1)
      #expect(model.listDetails?.purpose == .appbskygraphdefsmodlist)
      #expect(model.members.map(\.displayName) == ["List Reader"])
      #expect(state.listManager.listDetails[Self.moderationListURI]?.purpose == .appbskygraphdefsmodlist)

      await model.refreshData()

      #expect(server.listLoads == 2)
      #expect(model.members.map(\.displayName) == ["List Reader"])
    }
  }

  @Test("ListDetailViewModel loads a curated list and first member page in one request")
  func listDetailCuratedSingleRequestLoad() async throws {
    try await withStubServer { server, state in
      let model = try #require(ListDetailViewModel(listURIString: Self.curatedListURI, appState: state))

      await model.loadInitialData()

      #expect(server.listLoads == 1)
      #expect(model.hasPostsFeed)
      #expect(model.members.map(\.displayName) == ["List Reader"])
      #expect(!model.hasMoreMembers)
    }
  }

  @Test("ListMemberManagementViewModel loads and refreshes in one getList request each")
  func memberManagementSingleRequestLoadAndRefresh() async throws {
    try await withStubServer { server, state in
      let model = ListMemberManagementViewModel(listURI: Self.curatedListURI, appState: state)

      await model.loadData()

      #expect(server.listLoads == 1)
      #expect(model.listDetails?.name == "List 1")
      #expect(model.members.map(\.displayName) == ["List Reader"])
      #expect(state.listManager.listDetails[Self.curatedListURI]?.name == "List 1")

      await model.refreshData()

      #expect(server.listLoads == 2)
      #expect(model.members.map(\.displayName) == ["List Reader"])
    }
  }
}
