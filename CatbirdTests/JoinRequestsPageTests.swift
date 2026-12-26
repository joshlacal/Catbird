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

  @Test("only the answer that was given shows progress", arguments: ["Reject", "Approve"])
  func answerBeingSent(answer: String) async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    let person = #"{"did":"did:plc:wren","handle":"wren.test","displayName":"Carolina Wren"}"#
    let request = #"{"convoId":"convo","requestedBy":\#(person),"requestedAt":"2026-10-15T00:00:00.000Z"}"#
    server.answer(Self.list, with: #"{"requests":[\#(request)]}"#)
    server.holdRequests(for: "/xrpc/chat.bsky.group.\(answer.lowercased())JoinRequest")
    defer { server.releaseHeldPages() }
    try await withSpokenScreen(showing: page, server: server) { screen in
      try await screen.press(answer)
      try await screen.wait(until: { _ in !screen.busyButtons.isEmpty })
      // SwiftUI adds "In progress" to the button's name a moment later.
      #expect(screen.busyButtons.allSatisfy { $0.hasPrefix(answer) })
    }
  }
}
