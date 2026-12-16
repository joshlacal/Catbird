import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Discovery recommendations")
struct DiscoverySuggestionsTests {
  private let viewer = "did:plc:viewer"

  @Test func mapsInterestTabsAndExpandedSheetToDistinctQueries() {
    #expect(DiscoverySuggestions.Surface(category: nil) == .discover)
    #expect(DiscoverySuggestions.Surface(category: " \n ") == .discover)
    #expect(DiscoverySuggestions.Surface(category: " Art ") == .explore("art"))
    #expect(DiscoverySuggestions.Surface(category: nil, expanded: true) == .seeMore(nil))
    #expect(DiscoverySuggestions.Surface(category: "Music", expanded: true) == .seeMore("music"))
  }

  @Test func fallbackIsLimitedToMissingMethods() {
    #expect(DiscoverySuggestions.unsupported(Petrel.NetworkError.responseError(statusCode: 404)))
    #expect(DiscoverySuggestions.unsupported(Petrel.NetworkError.serverError(code: 501, message: "")))
    for code in [400, 401, 403, 429, 500, 503] {
      #expect(!DiscoverySuggestions.unsupported(code))
    }
    #expect(!DiscoverySuggestions.unsupported(CancellationError()))
  }

  @Test func omitsSelfMutedBlockedAndRepeatedAccounts() throws {
    let handle = try Handle(handleString: "profile.test")
    let visible = AppBskyActorDefs.ProfileView(did: try DID(didString: "did:plc:visible"), handle: handle)
    let hidden: [AppBskyActorDefs.ProfileView] = [
      .init(did: try DID(didString: viewer), handle: handle),
      .init(did: try DID(didString: "did:plc:muted"), handle: handle, viewer: .init(muted: true)),
      .init(did: try DID(didString: "did:plc:blocked"), handle: handle, viewer: .init(blockedBy: true))
    ]
    let filtered = DiscoverySuggestions.visiblePeople(hidden + [visible, visible], account: viewer, policy: .failClosed)
    #expect(filtered.map { $0.did } == [visible.did])
    #expect(DiscoverySuggestions.visiblePeople([visible], account: "", policy: .failClosed).isEmpty)
  }

  @Test func packSuggestionsHonorListOptOutAndPreserveMemberCount() throws {
    let creator = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:creator"), handle: try Handle(handleString: "creator.test")
    )
    let cid = CIDString(try CID.parse("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"))
    let listURI = #atURI("at://did:plc:creator/app.bsky.graph.list/3l7revaaaaaaa")
    let optOut = #atURI("at://did:plc:viewer/app.bsky.graph.referencelistoptout/3l7revaaaaaac")
    let now = ATProtocolDate(date: Date())
    func pack(_ optedOut: Bool) -> AppBskyGraphDefs.StarterPackView {
      .init(
        uri: #atURI("at://did:plc:creator/app.bsky.graph.starterpack/3l7revaaaaaab"),
        cid: cid, record: .record(AppBskyGraphStarterpack(name: "Art", list: listURI, createdAt: now)),
        creator: creator,
        list: .init(
          uri: listURI, cid: cid, name: "Art", purpose: .appbskygraphdefsreferencelist,
          listItemCount: 11, viewer: .init(referenceListOptOut: optedOut ? optOut : nil)),
        indexedAt: now
      )
    }
    #expect(DiscoverySuggestions.visiblePacks([pack(true)], account: viewer, policy: .failClosed).isEmpty)
    let visible = DiscoverySuggestions.visiblePacks([pack(false), pack(false)], account: viewer, policy: .failClosed)
    #expect(visible.count == 1)
    #expect(visible.first?.listItemCount == 11)
  }
}
