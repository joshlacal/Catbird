import CatbirdMLSCore
import Petrel
import SwiftUI
import Testing
import UIKit

@testable import Catbird

/// Pages shown in the app's own sheet container. Where a page leaves its background open, the system's gray shows
/// there. In one of SwiftUI's sheets the color of the sheet's style would show.
@MainActor
@Suite("Page color in the app's own sheets", .serialized, .timeLimit(.minutes(2)))
struct SheetPageColorTests {
  enum Page: String, CaseIterable, CustomTestStringConvertible {
    case newMessage, groupInvite, encryptedGroupInvite, verifyEmail, chatCheckup, safetyKey, upgradeChat, sendInvite
    case messageRequest
    var testDescription: String { rawValue }
  }

  @Test("A page has the theme’s color along its whole edge", arguments: Page.allCases)
  func edgeColor(of page: Page) async throws {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "http://127.0.0.1:1")))
    let appState = await writableTestAppState(client: client)
    defer { appState.cleanup() }
    let content = try view(of: page)
      .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))
      .applyAppStateEnvironment(appState)
    let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: windowScene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    window.overrideUserInterfaceStyle = .dark
    window.traitOverrides.userInterfaceLevel = .elevated
    window.rootViewController = CatbirdModalContainerController(child: UIHostingController(rootView: content))
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    try await PostListTestSupport.waitUntil(window: window) { Self.hasNavigationBar(window) }
    try await Task.sleep(for: .milliseconds(200))

    let pixels = try Self.picture(of: window)
    let edge = stride(from: 10, to: 870, by: 20).map { height -> String in
      let color = pixels.color(at: CGPoint(x: 3, y: height))
      return CatbirdSRGBColor(
        red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255
      ).hexString
    }
    let theme = appState.themeManager.resolvedTheme(for: .dark)
    #expect(Set(edge) == [theme.surfaceSRGB(.canvas).hexString])
  }

  @ViewBuilder
  private func view(of page: Page) throws -> some View {
    switch page {
    case .newMessage:
      NewConversationView()
    case .groupInvite:
      GroupChatJoinIntentView(code: "code")
    case .encryptedGroupInvite:
      MLSEncryptedGroupInviteSheet(rawFragment: "no-invite")
    case .verifyEmail:
      VerifyEmailIntentView(code: "code")
    case .chatCheckup:
      NavigationStack { ChatCheckupView() }.catbirdSheetChrome(usesGroupedBackground: true)
    case .safetyKey:
      MLSPeerRepinSheet(
        target: MLSPeerRepinTarget(peerDID: "did:plc:wren", displayName: "Wren"), coordinator: nil,
        isReviewCurrent: { false }, onConfirmed: { _ in })
    case .upgradeChat:
      UpgradeBlueskyChatSheet(
        conversation: ChatBskyConvoDefs.ConvoView(
          id: "convo", rev: "1", members: [], lastMessage: nil, lastReaction: nil, muted: false, status: .accepted,
          unreadCount: 0, kind: nil),
        currentUserDID: "did:plc:testuser")
    case .sendInvite:
      MLSInviteRoutingSheet(
        groupTitle: "Dawn chorus", inviteLink: try inviteLink(), directMembers: [], recipients: [], onOpenGroup: {})
    case .messageRequest:
      MessageRequestsScreen(
        store: FixtureMessageRequestsStore(empty: false), initialRoutes: [.detail("bsky:maya")],
        onAccepted: { _ in }, onClose: {})
    }
  }

  private func inviteLink() throws -> MLSInviteRoutingLink {
    try #require(
      MLSInviteRoutingLink(
        InviteLinkInfo(
          inviteLinkId: "invite", conversationId: "conversation", sequencerDid: "did:web:chat.catbird.blue",
          generation: 0, createdSeq: 1, createdByDid: "did:plc:member", createdByDeviceId: "device",
          inviteKeyId: "key", mode: .open, allowedDids: nil, maxUses: nil, useCount: 0, expiresAt: nil,
          status: "active", createdAt: "2026-12-02T00:00:00Z", revokedAt: nil, revokedByDid: nil,
          replacedByInviteLinkId: nil, inviteUrl: "https://catbird.blue/join#fixture")))
  }

  private static func hasNavigationBar(_ view: UIView) -> Bool {
    view is UINavigationBar || view.subviews.contains(where: hasNavigationBar)
  }

  private static func picture(of window: UIWindow) throws -> RenderedPixels {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
      window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    return try RenderedPixels(image: try #require(image.cgImage), scale: 1)
  }
}
