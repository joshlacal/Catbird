import SwiftUI
import Testing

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
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) { server.heldRequestCount == 1 }
      cover.isShown = true
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) { cover.hidesPage }
      server.releaseHeldPages()
      cover.isShown = false
      try await screen.wait(for: "Couldn’t Load Members")
    }
  }
}
