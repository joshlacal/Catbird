import SwiftUI
import Testing

@testable import Catbird

@MainActor
@Suite("Sheets opened by links", .serialized, .timeLimit(.minutes(1)))
struct LinkSheetTests {
  private let invite = GroupChatJoinIntentView(code: "code")

  @Test("asking to join a group that needs approval shows the request as sent")
  func requestToJoin() async throws {
    let server = Self.server(invitingWith: "")
    server.answer("/xrpc/chat.bsky.group.requestJoin", with: #"{"status":"pending"}"#)
    try await withSpokenScreen(showing: invite, server: server) { screen in
      try await screen.press("Request to Join")
      try await screen.wait(for: "Join Request Sent")
    }
  }

  @Test("joining a group whose chat isn’t known yet is no failure")
  func joinedWithoutChat() async throws {
    let server = Self.server(invitingWith: "")
    server.answer("/xrpc/chat.bsky.group.requestJoin", with: #"{"status":"joined"}"#)
    try await withSpokenScreen(showing: invite, server: server) { screen in
      try await screen.press("Request to Join")
      try await screen.wait(for: "You joined the group")
      #expect(!screen.labels.contains("Request to Join"))
    }
  }

  @Test("a request sent earlier isn’t asked for again")
  func earlierRequest() async throws {
    let server = Self.server(invitingWith: #","viewer":{"requestedAt":"2026-12-01T00:00:00.000Z"}"#)
    try await withSpokenScreen(showing: invite, server: server) { screen in
      try await screen.wait(for: "Join Request Sent")
      #expect(!screen.said.contains("Request to Join"))
    }
  }

  @Test("a member gets the way to the chat")
  func member() async throws {
    let server = Self.server(
      invitingWith: #","convo":{"id":"convo","rev":"1","members":[],"muted":false,"unreadCount":0}"#)
    try await withSpokenScreen(showing: invite, server: server) { screen in
      try await screen.wait(for: "Open Chat")
      #expect(!screen.said.contains("Request to Join"))
    }
  }

  @Test("the email sheet offers another try when the account didn’t load")
  func emailRetry() async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    try await withSpokenScreen(showing: VerifyEmailIntentView(code: "code"), server: server) { screen in
      try await screen.wait(for: "Couldn’t load your account details")
      server.answer(
        "/xrpc/com.atproto.server.getSession",
        with: #"{"did":"did:plc:testuser","handle":"wren.test","email":"wren@example.com"}"#)
      try await screen.press("Try Again")
      try await screen.wait(for: "wren@example.com")
    }
  }

  /// A server that knows one group. Joining it takes an approval.
  private static func server(invitingWith more: String) -> ProfileSectionStubServer {
    let server = ProfileSectionStubProtocol.makeServer()
    server.answer(
      "/xrpc/chat.bsky.group.getJoinLinkPreviews",
      with: #"""
        {"joinLinkPreviews":[{
          "$type":"chat.bsky.group.defs#joinLinkPreviewView","convoId":"convo","code":"code","name":"Dawn chorus",
          "owner":{"did":"did:plc:owner","handle":"owner.test"},"memberCount":4,"memberLimit":50,
          "requireApproval":true,"joinRule":"anyone"\#(more)
        }]}
        """#)
    return server
  }
}
