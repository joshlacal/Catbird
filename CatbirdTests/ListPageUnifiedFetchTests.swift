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

  @Test("Staging a member removal and undoing within the window restores the member without deleting on the server")
  func stageMemberRemovalUndoRestoresWithoutNetworkDelete() async throws {
    try await withStubServer { server, state in
      server.answer("/xrpc/com.atproto.repo.deleteRecord", with: "{}")
      let model = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .seconds(5)
        )
      )

      await model.loadInitialData()
      let member = try #require(model.members.first)
      #expect(model.listDetails?.listItemCount == 1)

      model.stageMemberRemoval(member)
      #expect(model.members.isEmpty)
      #expect(model.listDetails?.listItemCount == 0)
      #expect(model.pendingRemoval?.member.did == member.did)
      #expect(!server.otherRequests.contains("/xrpc/com.atproto.repo.deleteRecord"))

      model.undoPendingRemoval()
      #expect(model.pendingRemoval == nil)
      #expect(model.members.map(\.did) == [member.did])
      #expect(model.listDetails?.listItemCount == 1)
      #expect(!server.otherRequests.contains("/xrpc/com.atproto.repo.deleteRecord"))
    }
  }

  @Test("Staged member removal commits to the server once the undo window elapses")
  func stageMemberRemovalCommitsAfterUndoWindow() async throws {
    try await withStubServer { server, state in
      server.answer("/xrpc/com.atproto.repo.deleteRecord", with: "{}")
      let model = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .milliseconds(50)
        )
      )

      await model.loadInitialData()
      let member = try #require(model.members.first)

      model.stageMemberRemoval(member)
      #expect(model.pendingRemoval?.member.did == member.did)

      for _ in 0..<40 {
        if server.otherRequests.contains("/xrpc/com.atproto.repo.deleteRecord") {
          break
        }
        try await Task.sleep(for: .milliseconds(25))
      }

      #expect(model.pendingRemoval == nil)
      #expect(model.members.isEmpty)
      #expect(server.otherRequests.contains("/xrpc/com.atproto.repo.deleteRecord"))
    }
  }

  @Test("Flushing a pending removal commits immediately and restores on server failure")
  func flushPendingRemovalRollsBackOnFailure() async throws {
    try await withStubServer { server, state in
      let model = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .seconds(5)
        )
      )

      await model.loadInitialData()
      let member = try #require(model.members.first)

      model.stageMemberRemoval(member)
      #expect(model.members.isEmpty)

      model.flushPendingRemoval()
      #expect(model.pendingRemoval == nil)

      for _ in 0..<40 {
        if model.showingError {
          break
        }
        try await Task.sleep(for: .milliseconds(25))
      }

      #expect(server.otherRequests.contains("/xrpc/com.atproto.repo.deleteRecord"))
      #expect(model.showingError)
      #expect(model.members.map(\.did) == [member.did])
      #expect(model.listDetails?.listItemCount == 1)
    }
  }
}

extension ListPageUnifiedFetchTests {
  private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<80 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  @Test("Refresh waits for an in-flight delete to succeed before fetching the updated list")
  func refreshWaitsForDelayedDeleteSuccess() async throws {
    try await withStubServer { server, state in
      let deletePath = "/xrpc/com.atproto.repo.deleteRecord"
      server.answer(deletePath, with: "{}")
      server.holdRequests(for: deletePath)
      let model = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .seconds(5)
        )
      )

      await model.loadInitialData()
      let member = try #require(model.members.first)
      #expect(server.listLoads == 1)
      #expect(model.listDetails?.listItemCount == 1)

      model.stageMemberRemoval(member)
      let refreshTask = Task { await model.refreshData() }

      try await waitUntil { server.heldRequestCount == 1 }
      // Refresh must wait for the in-flight delete rather than fetching the old page early.
      #expect(server.listLoads == 1)

      server.setListHasMember(false)
      server.releaseHeldPages()
      await refreshTask.value

      #expect(server.listLoads == 2)
      #expect(!model.showingError)
      #expect(model.members.isEmpty)
      #expect(model.listDetails?.listItemCount == 0)
    }
  }

  @Test("Refresh racing a delayed delete failure restores the member and adjusts the count once")
  func refreshWaitsForDelayedDeleteFailureAndAdjustsCountOnce() async throws {
    try await withStubServer { server, state in
      let deletePath = "/xrpc/com.atproto.repo.deleteRecord"
      server.holdRequests(for: deletePath)
      let model = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .seconds(5)
        )
      )

      await model.loadInitialData()
      let member = try #require(model.members.first)
      #expect(model.listDetails?.listItemCount == 1)

      model.stageMemberRemoval(member)
      #expect(model.members.isEmpty)
      #expect(model.listDetails?.listItemCount == 0)

      let refreshTask = Task { await model.refreshData() }
      try await waitUntil { server.heldRequestCount == 1 }
      #expect(server.listLoads == 1)

      server.releaseHeldPages()
      await refreshTask.value

      #expect(server.listLoads == 2)
      #expect(model.showingError)
      #expect(model.errorMessage != nil)
      #expect(model.members.map(\.did) == [member.did])
      #expect(model.listDetails?.listItemCount == 1)
    }
  }

  @Test("Stale page arriving during an in-flight delete reconciles removed members and restores count once on failure")
  func stalePageReconcilesInFlightDeleteAndRestoresCountOnce() async throws {
    try await withStubServer { server, state in
      let deletePath = "/xrpc/com.atproto.repo.deleteRecord"
      server.holdRequests(for: deletePath)
      let model = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .seconds(5)
        )
      )

      await model.loadInitialData()
      let member = try #require(model.members.first)

      // Hold the refresh's getList so it starts before the removal and returns a stale page afterward.
      server.holdNextListMembers(answering: 200)
      let refreshTask = Task { await model.refreshData() }
      try await waitUntil { server.heldRequestCount == 1 }

      model.stageMemberRemoval(member)
      model.flushPendingRemoval()
      try await waitUntil { server.heldRequestCount == 2 }

      // Release both the stale getList (200 with member) and the failing deleteRecord (404).
      server.releaseHeldPages()
      await refreshTask.value
      try await waitUntil { model.showingError }

      #expect(model.members.map(\.did) == [member.did])
      #expect(model.listDetails?.listItemCount == 1)
    }
  }

  @Test("Immediate dismissal after removal keeps the flushed delete commit alive")
  func immediateDismissalAfterRemovalCommitsDelete() async throws {
    try await withStubServer { server, state in
      let deletePath = "/xrpc/com.atproto.repo.deleteRecord"
      server.answer(deletePath, with: "{}")
      var model: ListDetailViewModel? = try #require(
        ListDetailViewModel(
          listURIString: Self.moderationListURI,
          appState: state,
          undoDuration: .seconds(5)
        )
      )

      await model?.loadInitialData()
      let member = try #require(model?.members.first)

      model?.stageMemberRemoval(member)
      model?.flushPendingRemoval()
      // Drop the caller's reference immediately, matching view dismissal before the Task runs.
      model = nil

      try await waitUntil { server.otherRequests.contains(deletePath) }
      #expect(server.otherRequests.contains(deletePath))
    }
  }
}
