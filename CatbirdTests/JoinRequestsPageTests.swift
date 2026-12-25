import SwiftUI
import Testing

@testable import Catbird

@MainActor
@Suite("Join requests page", .serialized, .timeLimit(.minutes(1)))
struct JoinRequestsPageTests {
  private static let list = "/xrpc/chat.bsky.group.listJoinRequests"
  private static let markRead = "/xrpc/chat.bsky.group.updateJoinRequestsRead"
  private let page = GroupJoinRequestsView(convoId: "convo")

  @Test("a failed load offers another try and never says that nobody asked to join")
  func failedLoad() async throws {
    try await withSpokenScreenAndNoAnswers(showing: page) { screen in
      try await screen.wait(for: "Try Again")
      #expect(!screen.said.contains { $0.contains("No Join Requests") })
    }
  }

  @Test("requests that didn’t load don’t count as read")
  func failedLoadStaysUnread() async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    try await withSpokenScreen(showing: page, server: server) { screen in
      try await screen.look(for: .seconds(1))
    }
    #expect(server.otherRequests.contains(Self.list))
    #expect(!server.otherRequests.contains(Self.markRead))
  }

  @Test("requests that loaded count as read")
  func loadedRequestsAreRead() async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    server.answer(Self.list, with: #"{"requests":[]}"#)
    try await withSpokenScreen(showing: page, server: server) { screen in
      try await screen.wait(for: "No Join Requests")
      try await screen.look(for: .seconds(1))
    }
    #expect(server.otherRequests.contains(Self.markRead))
  }
}
