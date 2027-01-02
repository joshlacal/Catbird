import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("macOS Feed Detail Routing Isolation")
struct MacOSFeedDetailRoutingTests {
  @Test("Custom sidebar surfaces receive untargeted and URL-driven pushes without polluting Timeline")
  func customSurfaceRoutingIsolatesFromTimelineTab() async throws {
    let localURL = try #require(URL(string: "http://127.0.0.1:1"))
    let tagURL = try #require(URL(string: "tag://swiftui"))
    let mentionURL = try #require(URL(string: "mention://did%3Aplc%3Abob"))
    let client = await ATProtoClient(baseURL: localURL)
    let appState = AppState(userDID: "did:plc:macoscustomfeed", client: client)
    defer { appState.cleanup() }

    let manager = AppNavigationManager()
    let urlHandler = URLHandler()
    urlHandler.configure(with: appState, navigationManager: manager)

    var customPaths: [String: [NavigationDestination]] = [:]
    manager.customSurfaceNavigate = { surfaceID, destination in
      guard let name = surfaceID as? String else { return false }
      customPaths[name, default: []].append(destination)
      return true
    }

    manager.updateCurrentTab(0)
    manager.setActiveCustomSurface("feed:whats-hot")

    manager.navigate(to: .profile("did:plc:alice"))
    _ = urlHandler.handle(tagURL)

    #expect(customPaths["feed:whats-hot"]?.count == 2)
    #expect(!manager.hasItems(in: 0))

    // Explicit tab pushes still land on Timeline, and returning to Tab 0 clears the custom surface.
    manager.navigate(to: .hashtag("timeline-explicit"), in: 0)
    #expect(manager.routes(in: 0).count == 1)

    manager.updateCurrentTab(0)
    #expect(manager.activeCustomSurfaceID == nil)
    _ = urlHandler.handle(mentionURL)
    #expect(manager.routes(in: 0).count == 2)
    #expect(customPaths["feed:whats-hot"]?.count == 2)
  }

  #if os(macOS)
    @Test("Custom feeds and lists omit tabIndex 0 and use distinct NavigationStack identities")
    func customFeedsOmitTimelineTabIndexAndIsolateStackIdentity() throws {
      let customFeedURI = try ATProtocolURI(
        uriString: "at://did:plc:example123/app.bsky.feed.generator/whats-hot"
      )
      let secondFeedURI = try ATProtocolURI(
        uriString: "at://did:plc:example123/app.bsky.feed.generator/editorial"
      )
      let listURI = try ATProtocolURI(
        uriString: "at://did:plc:example123/app.bsky.graph.list/design-team"
      )

      #expect(SidebarItem.feed(.timeline).tabIndex == 0)
      #expect(SidebarItem.feed(.feed(customFeedURI)).tabIndex == nil)
      #expect(SidebarItem.feed(.list(listURI)).tabIndex == nil)

      let timelineID = MacOSDetailRouter.feedStackIdentity(
        accountDID: "did:plc:a",
        fetchType: .timeline
      )
      let feedAID = MacOSDetailRouter.feedStackIdentity(
        accountDID: "did:plc:a",
        fetchType: .feed(customFeedURI)
      )
      let feedBID = MacOSDetailRouter.feedStackIdentity(
        accountDID: "did:plc:a",
        fetchType: .feed(secondFeedURI)
      )
      let listID = MacOSDetailRouter.feedStackIdentity(
        accountDID: "did:plc:a",
        fetchType: .list(listURI)
      )
      let otherAccountFeedAID = MacOSDetailRouter.feedStackIdentity(
        accountDID: "did:plc:b",
        fetchType: .feed(customFeedURI)
      )

      #expect(Set([timelineID, feedAID, feedBID, listID, otherAccountFeedAID]).count == 5)
    }
  #endif
}
