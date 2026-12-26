import Foundation
import Petrel
import Testing

@testable import Catbird

/// A list screen that could not load says so. "No lists yet" is only for people who have none.
@MainActor
@Suite("List screens after a failed load", .serialized)
struct ListsLoadFailureTests {
  /// A new account state. Its list manager does not know the account yet, so asking for the
  /// account's own lists fails before anything is sent.
  private func makeState() async throws -> AppState {
    let url = try #require(URL(string: "https://127.0.0.1"))
    let client = await ATProtoClient(baseURL: url)
    return AppState(userDID: "did:plc:listsloadfailurefixture", client: client)
  }

  private func makeList(purpose: String) throws -> AppBskyGraphDefs.ListView {
    let json = """
      {
        "uri": "at://did:plc:listsloadfailurefixture/app.bsky.graph.list/one",
        "cid": "bafyreiclp443lavogvhj3d2ob2cxbfuscni2k5jk7bebjzg7khl3esabwq",
        "creator": {
          "did": "did:plc:listsloadfailurefixture", "handle": "viewer.test",
          "indexedAt": "2026-01-01T00:00:00.000Z"
        },
        "name": "Quieter mornings", "purpose": "app.bsky.graph.defs#\(purpose)",
        "indexedAt": "2026-01-01T00:00:00.000Z"
      }
      """
    return try JSONDecoder().decode(AppBskyGraphDefs.ListView.self, from: Data(json.utf8))
  }

  private func makePerson() throws -> AppBskyActorDefs.ProfileView {
    let json = #"{"did": "did:plc:listsloadfailuremember", "handle": "ada.test", "displayName": "Ada Finch"}"#
    return try JSONDecoder().decode(AppBskyActorDefs.ProfileView.self, from: Data(json.utf8))
  }

  /// The page of a list that cannot ask for anything, because its list manager has no client.
  private func makeListPage(appState: AppState) throws -> ListDetailViewModel {
    appState.listManager.updateClient(nil)
    let uri = "at://did:plc:listsloadfailurefixture/app.bsky.graph.list/one"
    return try #require(ListDetailViewModel(listURIString: uri, appState: appState))
  }

  @Test("the first load of the lists screen reports its failure in place of the empty screen")
  func firstListsLoad() async throws {
    let state = try await makeState()
    let model = ListsManagerViewModel(appState: state, purposeFilter: .appbskygraphdefsmodlist)

    await model.loadData()

    #expect(model.isEmpty)
    #expect(model.loadFailure != nil)
    #expect(!model.showingError, "An alert over an empty screen still leaves the empty screen's claim behind it")
    #expect(!model.hasLoaded, "Coming back to the screen has to try again")
  }

  @Test("a failed refresh keeps the lists that already show and raises an alert")
  func failedListsRefresh() async throws {
    let state = try await makeState()
    let model = ListsManagerViewModel(appState: state, purposeFilter: .appbskygraphdefsmodlist)
    model.userLists = [try makeList(purpose: "modlist")]

    await model.refreshData()

    #expect(model.hasLists)
    #expect(model.showingError)
    #expect(model.loadFailure == nil)
  }

  @Test("starter packs that load in the end clear their failure")
  func starterPacksAfterAFailure() async throws {
    try await withStarterPackServer { server, model in
      server.failNextFirstPages(of: .starterPacks, count: 1)
      await model.loadStarterPacks()
      #expect(model.loadFailure?.title == "Couldn’t Load Starter Packs")

      await model.loadStarterPacks()

      #expect(!model.starterPacks.isEmpty)
      #expect(model.loadFailure == nil, "It would come back once the last list and starter pack are deleted")
    }
  }

  @Test("lists that could not load say so until they do, whatever the starter packs do")
  func starterPacksDoNotClearTheListsFailure() async throws {
    try await withStarterPackServer { server, model in
      server.failNextFirstPages(of: .lists, count: 1)
      await model.loadData()
      #expect(model.loadFailure?.title == "Couldn’t Load Lists")

      await model.loadStarterPacks()

      #expect(!model.starterPacks.isEmpty)
      #expect(model.loadFailure?.title == "Couldn’t Load Lists")
    }
  }

  /// The screen of an account whose server knows its lists and starter packs.
  private func withStarterPackServer(
    _ check: (ProfileSectionStubServer, ListsManagerViewModel) async throws -> Void
  ) async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    defer { ProfileSectionStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    let state = AppState(userDID: ProfileSectionStubServer.ownerDID, client: client)
    defer { state.cleanup() }
    try await check(server, ListsManagerViewModel(appState: state))
  }

  @Test("the first load of a list's members reports its failure in place of the empty screen")
  func firstMembersLoad() async throws {
    let state = try await makeState()
    let model = ListMemberManagementViewModel(listURI: "not a list address", appState: state)

    await model.loadData()

    #expect(model.members.isEmpty)
    #expect(model.loadErrorMessage != nil)
    #expect(!model.showingError)
  }

  @Test("a list's page waits for its first members, then says what went wrong itself")
  func listPageWaitsForMembers() async throws {
    let model = try makeListPage(appState: try await makeState())
    #expect(model.isWaitingForMembers, "Before the first answer nobody knows that the list is empty")

    await model.loadInitialMembers()

    #expect(!model.isWaitingForMembers)
    #expect(model.errorMessage == ListError.clientNotInitialized.errorDescription)
    #expect(!model.showingError)

    model.errorMessage = nil
    model.hasMoreMembers = false
    #expect(!model.isWaitingForMembers, "An answer without anyone in it is an empty list")
  }

  @Test("a failed refresh keeps the members that already show and raises an alert")
  func failedMembersRefresh() async throws {
    let model = try makeListPage(appState: try await makeState())
    model.members = [try makePerson()]

    await model.loadInitialMembers()

    #expect(model.members.count == 1)
    #expect(model.showingError)
    #expect(!model.isWaitingForMembers)
  }

  @Test("the text under the title gives the reason, not the title again")
  func reasonOnly() {
    let offline = URLError(.notConnectedToInternet)
    #expect(ListError.loadFailureReason(offline) == ListError.networkError(offline).errorDescription)
    #expect(ListError.loadFailureReason(ListError.invalidResponse) == ListError.invalidResponse.errorDescription)
  }

  @Test("leaving the screen is not a failure, even once the list manager has wrapped it")
  func cancelledLoad() {
    #expect(ListError.loadFailureReason(CancellationError()) == nil)
    #expect(ListError.loadFailureReason(URLError(.cancelled)) == nil)
    #expect(ListError.loadFailureReason(ListError.wrapping(CancellationError())) == nil)
  }
}
