import SwiftUI
import Testing

@testable import Catbird

@MainActor
@Suite("Sheets opened by links", .serialized, .timeLimit(.minutes(1)))
struct LinkSheetTests {
  @Test("asking to join a group that needs approval shows the request as sent")
  func requestToJoin() async throws {
    let server = Self.serverWithOneGroup()
    server.answer("/xrpc/chat.bsky.group.requestJoin", with: #"{"status":"pending"}"#)
    try await withSpokenScreen(showing: GroupChatJoinIntentView(code: "code"), server: server) { screen in
      try await screen.press("Request to Join")
      try await screen.wait(for: "Join Request Sent")
    }
  }

  /// A server that knows one group. Joining it takes an approval.
  private static func serverWithOneGroup() -> ProfileSectionStubServer {
    let server = ProfileSectionStubProtocol.makeServer()
    server.answer(
      "/xrpc/chat.bsky.group.getJoinLinkPreviews",
      with: """
        {"joinLinkPreviews":[{
          "$type":"chat.bsky.group.defs#joinLinkPreviewView","convoId":"convo","code":"code","name":"Dawn chorus",
          "owner":{"did":"did:plc:owner","handle":"owner.test"},"memberCount":4,"memberLimit":50,
          "requireApproval":true,"joinRule":"anyone"
        }]}
        """)
    return server
  }
}
