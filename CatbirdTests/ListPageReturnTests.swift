import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// Covering a page ends its tasks. What the page was loading has to go on all the same, or the page never says what
/// became of it.
@MainActor
@Suite("Coming back to a list’s pages", .serialized, .timeLimit(.minutes(1)))
struct ListPageReturnTests {
  enum Page: String, CaseIterable {
    case list = "the list’s page"
    case members = "Manage Members"
  }

  @Observable
  final class Cover {
    var isShown = false
    var hasAppeared = false
    var hidesPage = false
  }

  /// A page that another screen can cover, as Edit List does.
  private struct CoverablePage: View {
    let page: Page
    @Bindable var cover: Cover

    private static let listURI = "at://\(ProfileSectionStubServer.ownerDID)/app.bsky.graph.list/moderation-list"

    var body: some View {
      Group {
        switch page {
        case .list: ListDetailView(listURIString: Self.listURI, path: .constant(CatbirdNavigationPath()))
        case .members: ListMemberManagementView(listURI: Self.listURI)
        }
      }
      .onAppear { cover.hasAppeared = true }
      .onDisappear { cover.hidesPage = true }
      .navigationDestination(isPresented: $cover.isShown) { Text(verbatim: "Another screen") }
    }
  }

  @Test("A load that fails while another screen covers the page is reported on the way back", arguments: Page.allCases)
  func failureUnderACoverIsReported(on page: Page) async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    server.holdNextListMembers(answering: 400)
    let cover = Cover()
    try await withSpokenScreen(showing: CoverablePage(page: page, cover: cover), server: server) { screen in
      let window = try #require(screen.page.window)
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
        server.heldRequestCount == 1 && cover.hasAppeared && Self.isNavigationReady(in: window)
      }
      cover.isShown = true
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) { cover.hidesPage }
      server.releaseHeldPages()
      cover.isShown = false
      try await screen.wait(for: "Couldn’t Load Members")
    }
  }

  private static func isNavigationReady(in window: UIWindow) -> Bool {
    guard let root = window.rootViewController,
      root.transitionCoordinator == nil,
      !root.isBeingPresented
    else {
      return false
    }
    guard let nav = firstNavigationController(in: root) else {
      return true
    }
    return nav.transitionCoordinator == nil
      && !nav.isBeingPresented
      && nav.topViewController?.viewIfLoaded?.window === window
  }

  private static func firstNavigationController(in controller: UIViewController) -> UINavigationController? {
    if let nav = controller as? UINavigationController {
      return nav
    }
    for child in controller.children {
      if let nav = firstNavigationController(in: child) {
        return nav
      }
    }
    return nil
  }
}
