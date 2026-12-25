import CatbirdMLSCore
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

  @Test("a group invite stays on the screen with very large text")
  func largeText() async throws {
    try await expectFit(of: invite, showing: "Approval Required")
  }

  @Test("an encrypted group invite stays on the screen with very large text")
  func largeTextInEncryptedInvite() async throws {
    let group = InviteLinkPreviewInfo(
      inviteLinkId: "invite", sequencerDid: "did:web:chat.catbird.blue", active: true, inactiveReason: nil,
      mode: .approvalRequired, conversationId: "conversation", title: "Dawn chorus",
      description: "Who sings first?", inviterHandle: "owner.test", memberCount: 4, expiresAt: nil,
      restrictedByAllowlist: false)
    let encryptedInvite = MLSEncryptedGroupInviteSheet(
      debugFixture: .preview(
        group, mlsEnabled: true, isPendingApproval: false, existingRequest: nil, alreadyMember: false))
    try await expectFit(of: encryptedInvite, showing: "Requires admin approval")
  }

  private func expectFit(of content: some View, showing words: String) async throws {
    let fonts = FontManager()
    try await withSpokenScreen(showing: content.fontManager(fonts), server: Self.server(invitingWith: "")) { screen in
      try await screen.wait(for: words)
      @MainActor func elements() -> [AppAccessibility.Element] {
        screen.page.layoutIfNeeded()
        return AppAccessibility.elements(in: screen.page)
      }
      @MainActor func height() -> CGFloat {
        elements().first { $0.label?.contains(words) == true }?.frame.height ?? 0
      }
      let usualHeight = height()

      // The largest text applies to the whole app. Nothing waits from here on, so no other test sees it.
      let previousCategory = FontManager.overrideContentSizeCategory
      FontManager.overrideContentSizeCategory = .accessibilityExtraExtraExtraLarge
      defer { FontManager.overrideContentSizeCategory = previousCategory }
      fonts.maxDynamicTypeSize = AppTextSizeLimit.fullSystemRange
      fonts.refreshContentSizeCategory()

      #expect(height() > usualHeight * 1.5, "The text didn’t grow: \(usualHeight), \(height())")
      let page = screen.page.bounds.insetBy(dx: -1, dy: 0)
      let cutOff = elements()
        .filter { $0.frame.minX < page.minX || $0.frame.maxX > page.maxX }
        .map { "\($0.label ?? "") \($0.frame)" }
      #expect(cutOff.isEmpty, "Outside of \(page): \(cutOff)")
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
