#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @Suite("Chat list error alert", .serialized)
  @MainActor
  struct ChatErrorAlertPresentationTests {
    @Test("An unauthorized custom chat server offers recovery from the chat list")
    func customServerAlertOffersRecovery() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let appState = AppState(userDID: "did:plc:chatalertfixture000000000", client: client)
      let session = ChatTabSessionController()
      let list = ChatConversationListView(
        session: session,
        deviceApproval: DeviceApprovalModel(),
        inboxPrompt: .constant(nil),
        isSplitActive: false,
        onSelectConversation: { _ in },
        onNewMessage: {}
      )
      .environment(appState)
      .environment(AppStateManager.shared)
      .environment(SceneNavigationContext(appState: appState, sceneID: UUID()))

      let host = UIHostingController(rootView: list)
      let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      window.rootViewController = host
      window.isHidden = false
      defer { window.isHidden = true }
      host.view.layoutIfNeeded()

      session.presentError("Your custom chat server isn’t authorized.", isCustomServerUnauthorized: true)

      var alert: UIAlertController?
      let deadline = Date().addingTimeInterval(10)
      while alert == nil && Date() < deadline {
        try await Task.sleep(for: .milliseconds(50))
        alert = host.presentedViewController as? UIAlertController
      }
      let titles = try #require(alert).actions.compactMap(\.title)
      #expect(titles.contains("Reset to Bluesky"), "\(titles)")
      #expect(titles.contains("Open Servers Settings"), "\(titles)")
    }
  }
#endif
