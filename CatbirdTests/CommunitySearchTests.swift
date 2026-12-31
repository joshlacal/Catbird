import SwiftUI
import Testing

@testable import Catbird

@MainActor
@Suite("Community search and navigation")
struct CommunitySearchTests {
  private let viewer = "did:plc:reader"

  private func request(
    _ query: String, scope: ContentType = .top, committed: Bool = true, allowed: Bool = true,
    viewerDID: String? = nil, client: ObjectIdentifier? = nil
  ) -> CommunitySearchRequest? {
    CommunitySearchRequest(
      query: query, scope: scope, committed: committed, viewerDID: viewerDID ?? viewer,
      clientID: client, allowed: allowed
    )
  }

  @Test func onlyCommittedPlainTopSearchCanReachTheCatalog() throws {
    let query = "Café  猫"
    let submitted = try #require(request(query))
    #expect(submitted.query == query)
    #expect(CommunitySearchSession.limit == 3)
    #expect(request(query, allowed: false) == nil)
    #expect(request(query, committed: false) == nil)
    #expect(request(query, viewerDID: "") == nil)
    for scope in ContentType.allCases where scope != .top {
      #expect(request(query, scope: scope) == nil)
    }
    for excluded in [
      "", "  \n", "@example.test", "example.test", "from:alice", "chickens lang:en",
      "https://example.test", String(repeating: "é", count: 81)
    ] {
      #expect(request(excluded) == nil)
    }
  }

  @Test func findAgainUsesValidatedSceneOrOpensTheBrowser() {
    for title in [
      "Birds: Field notes", "Meet @example.test", "from:someone", "https://example.test",
      "example.test", String(repeating: "é", count: 81)
    ] {
      #expect(!CommunityDirectoryModel.isCatalogQuery(title))
      #expect(CommunityDirectoryModel.recoveryQuery(title, sceneTitle: "  Nature  ") == "Nature")
      #expect(CommunityDirectoryModel.recoveryQuery(title, sceneTitle: "lang:en").isEmpty)
      #expect(CommunityDirectoryModel.recoveryQuery(title).isEmpty)
    }
  }

  @Test func categoryAndFindAgainKeepSubmittedUnicodeAndShortQueries() {
    for query in ["X", "猫", "日本語", "Café  京都", String(repeating: "é", count: 80)] {
      #expect(CommunityDirectoryModel.recoveryQuery("  \(query)  ") == query)
      #expect(CommunityDirectoryModel.recoveryQuery(query, sceneTitle: "Nature") == query)
    }
    #expect(CommunityDirectoryModel.recoveryQuery("  \n").isEmpty)
  }

  @Test func changingPostPresentationReusesOneLookupAndRejectsOldResults() throws {
    let session = CommunitySearchSession()
    defer { session.discardUnlessCurrent(nil) }
    let active = try #require(request("birds"))
    let other = try #require(request("mushrooms"))
    var serviceCount = 0
    func service() -> any CatbirdIntelligenceServicing {
      serviceCount += 1
      return UnavailableCatbirdIntelligenceService()
    }

    session.load(active, service: service(), isActive: { true })
    let hosted = try #require(session.results(for: active))
    session.load(active, service: service(), isActive: { true })
    #expect(serviceCount == 1)
    #expect(session.results(for: active) === hosted)
    #expect(session.results(for: other) == nil)

    session.load(other, service: service(), isActive: { true })
    #expect(session.results(for: active) == nil)
    #expect(hosted.rows.isEmpty && hosted.phase == .idle)
    let replacement = try #require(session.results(for: other))
    session.load(other, service: service(), isActive: { true }, retry: true)
    #expect(session.results(for: other) !== replacement)
    #expect(serviceCount == 3)

    session.load(other, service: service(), isActive: { false })
    #expect(serviceCount == 3)
    #expect(session.results(for: other) == nil)
  }

  @Test func searchSeparatesViewerAndClientAndDropsTheOldScope() throws {
    let first = NSObject()
    let second = NSObject()
    let original = try #require(request("birds", client: ObjectIdentifier(first)))
    let changed = try #require(request("birds", client: ObjectIdentifier(second)))
    let switched = try #require(request("birds", viewerDID: "did:plc:other", client: ObjectIdentifier(first)))
    #expect(original != switched)
    #expect(original != changed)
    let session = CommunitySearchSession()
    session.load(original, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
    session.discardUnlessCurrent(changed)
    #expect(session.results(for: original) == nil)
    session.load(changed, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
    session.discardUnlessCurrent(request("birds", scope: .latest))
    #expect(session.results(for: changed) == nil)
  }

  @Test func aMatchSurvivesHostReplacementUnderAPushedDetailWithoutAnotherLookup() throws {
    let session = CommunitySearchSession()
    defer { session.discardUnlessCurrent(nil) }
    let query = try #require(request("birds"))
    let id = CommunityIdentity(viewerDID: viewer, catalogVersion: "A", communityID: 7)
    let match = NavigationDestination.community(id: id)
    let origin = CatbirdNavigationPath()
    session.load(query, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
    let hosted = try #require(session.results(for: query))
    session.recordFocus(match, for: query, path: origin)
    session.preserveFocus()
    var pushed = origin
    pushed.append(match)
    // A delayed focus update at the new depth cannot replace the origin.
    session.recordFocus(match, for: query, path: pushed)
    session.preserveFocus()
    session.load(query, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
    #expect(session.results(for: query) === hosted)
    #expect(session.takeFocus(for: query, path: pushed, visible: [id]) == nil)
    pushed.append(NavigationDestination.profile("did:plc:fixture"))
    #expect(session.takeFocus(for: query, path: pushed, visible: [id]) == nil)
    pushed.removeLast(2)
    #expect(session.takeFocus(for: query, path: pushed, visible: [id]) == match)
    #expect(session.takeFocus(for: query, path: pushed, visible: [id]) == nil)
  }

  @Test func suggestionsDeferFocusAndIgnoreAnUnrelatedRoute() throws {
    let session = CommunitySearchSession()
    defer { session.discardUnlessCurrent(nil) }
    let query = try #require(request("birds"))
    let all = NavigationDestination.communities(query: query.query)
    let path = CatbirdNavigationPath()
    session.load(query, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
    session.recordFocus(all, for: query, path: path)
    session.recordFocus(nil, for: query, path: path)
    session.preserveFocus()
    #expect(session.takeFocus(for: query, path: path, visible: []) == nil)
    session.recordFocus(all, for: query, path: path)
    session.setSuggestionsCoverResults(true)
    session.recordFocus(nil, for: query, path: path)
    session.preserveFocus()
    #expect(session.takeFocus(for: query, path: path, visible: []) == nil)
    session.setSuggestionsCoverResults(false)
    #expect(session.takeFocus(for: query, path: path, visible: []) == all)
    session.recordFocus(all, for: query, path: path)
    session.preserveFocus()
    let other = CatbirdNavigationPath([.destination(.bookmarks)])
    #expect(session.takeFocus(for: query, path: other, visible: []) == nil)
    #expect(session.takeFocus(for: query, path: path, visible: []) == nil)
  }

  @Test func onlyTheExactVisibleCommunityAndRequestMayRegainFocus() throws {
    let session = CommunitySearchSession()
    defer { session.discardUnlessCurrent(nil) }
    let query = try #require(request("birds"))
    let id = CommunityIdentity(viewerDID: viewer, catalogVersion: "A", communityID: 7)
    let changed = CommunityIdentity(viewerDID: viewer, catalogVersion: "B", communityID: 7)
    let other = CommunityIdentity(viewerDID: "did:plc:other", catalogVersion: "A", communityID: 7)
    let path = CatbirdNavigationPath()
    session.load(query, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
    session.recordFocus(.community(id: id), for: query, path: path)
    session.preserveFocus()
    #expect(session.takeFocus(for: query, path: path, visible: [changed]) == nil)
    #expect(session.takeFocus(for: query, path: path, visible: [id]) == nil)
    session.recordFocus(.community(id: other), for: query, path: path)
    session.preserveFocus()
    #expect(session.takeFocus(for: query, path: path, visible: [other]) == nil)
    let replacement = NSObject()
    let changes = [
      request("mushrooms"), request("birds", viewerDID: other.viewerDID),
      request("birds", client: ObjectIdentifier(replacement)), request("birds", allowed: false)
    ]
    for newRequest in changes {
      session.recordFocus(.community(id: id), for: query, path: path)
      session.preserveFocus()
      session.discardUnlessCurrent(newRequest)
      session.load(query, service: UnavailableCatbirdIntelligenceService(), isActive: { true })
      #expect(session.takeFocus(for: query, path: path, visible: [id]) == nil)
    }
    withExtendedLifetime(replacement) {}
  }

  @Test func setupRebindsTheServiceOnlyForTheSameAccount() {
    let first = NSObject()
    let second = NSObject()
    let waiting = CommunityPageScope(account: viewer, client: nil)
    let original = CommunityPageScope(account: viewer, client: ObjectIdentifier(first))
    let refreshed = CommunityPageScope(account: viewer, client: ObjectIdentifier(second))
    let switched = CommunityPageScope(account: "did:plc:other", client: ObjectIdentifier(first))

    #expect(waiting.canBindSetup(replacing: nil))
    #expect(original != waiting && original.canBindSetup(replacing: waiting))
    #expect(refreshed != original && refreshed.canBindSetup(replacing: original))
    #expect(!switched.canBindSetup(replacing: original))
    #expect(!CommunityPageScope(account: "", client: nil).canBindSetup(replacing: nil))
    withExtendedLifetime((first, second)) {}
  }

  @Test func navigationKeepsGenerationAndLocalSheetPath() throws {
    let first = CommunityIdentity(viewerDID: viewer, catalogVersion: "v1", communityID: 7)
    let next = CommunityIdentity(viewerDID: viewer, catalogVersion: "v2", communityID: 7)
    let other = CommunityIdentity(viewerDID: "did:plc:other", catalogVersion: "v1", communityID: 7)
    let browse = NavigationDestination.communities()
    let results = NavigationDestination.communities(query: "UK birders")
    let detail = NavigationDestination.community(id: first)
    #expect(browse != results)
    #expect(detail != .community(id: next))
    #expect(detail != .community(id: other))
    var path = CatbirdNavigationPath()
    path.append(results)
    path.append(detail)
    path.removeLast()
    #expect(path.routes == [.destination(results)])

    var sheet = NavigationPath()
    let bridge = CatbirdNavigationPath.bridging(to: Binding(get: { sheet }, set: { sheet = $0 }))
    bridge.wrappedValue.append(browse)
    bridge.wrappedValue.append(detail)
    bridge.wrappedValue.removeLast()
    #expect(sheet.count == 1)

    #if os(iOS)
      for route in [browse, results, detail] {
        let gate = try #require(
          CatbirdDestinationViewControllerFactory.ageRestriction(for: .destination(route)))
        #expect(gate.operation == .generalContent)
        #expect(gate.safetyTarget == nil)
      }
    #endif
  }
}
