//
//  ChatSmartReplyCoordinatorTests.swift
//  CatbirdTests
//

#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("Chat Smart Reply coordinator lifecycle")
  @MainActor
  struct ChatSmartReplyCoordinatorTests {
    private typealias Controller = ChatCollectionViewController<BlueskyConversationDataSource>

    private struct StubMessage: UnifiedChatMessage {
      var id: String
      var text: String
      var senderID: String
      var senderDisplayName: String?
      var senderAvatarURL: URL?
      var sentAt: Date
      var isFromCurrentUser: Bool
      var reactions: [UnifiedReaction] = []
      var embed: UnifiedEmbed?
      var sendState: MessageSendState = .sent
      var replyContext: UnifiedMessageReplyContext?
      var isTombstone: Bool = false
      var isSystemMessage: Bool = false
      var systemEvent: UnifiedSystemEvent?
      var systemGroupEvents: [UnifiedSystemEvent]?
      var isSystemGroup: Bool = false
      var isExpanded: Bool = false
      var hasReadableContent: Bool = true
    }

    @Test("detach clears conversationContext and notifies inputDelegate when first responder")
    func detachClearsContextAndNotifiesInputDelegate() throws {
      guard #available(iOS 18.4, *) else { return }

      let textView = FirstResponderSpyTextView()
      let delegateSpy = SpyInputDelegate()
      textView.inputDelegate = delegateSpy

      let coordinator = ChatSmartReplyCoordinator()
      let conversation = ChatSmartReplyConversation(threadID: "convo-detach", selfIDs: ["did:plc:me"])
      let messages = [
        StubMessage(
          id: "m1",
          text: "Secret message",
          senderID: "did:plc:alice",
          senderDisplayName: "Alice",
          sentAt: Date(timeIntervalSince1970: 1_800_000_000),
          isFromCurrentUser: false
        )
      ]

      _ = coordinator.update(conversation: conversation, textView: textView)
      coordinator.refresh(messages: messages, textView: textView)

      #expect(textView.conversationContext != nil)
      #expect(delegateSpy.receivedContexts.count == 1)
      #expect(delegateSpy.receivedContexts.last != nil)

      coordinator.detach()

      #expect(textView.conversationContext == nil)
      #expect(delegateSpy.receivedContexts.count == 2)
      #expect(delegateSpy.receivedContexts.last ?? nil == nil)
    }

    @Test("ChatCollectionViewController detaches Smart Reply on viewDidDisappear, dismantle, and account change")
    func controllerDetachesOnDisappearDismantleAndAccountSwitch() async throws {
      guard #available(iOS 18.4, *) else { return }

      let clientA = await ATProtoClient(baseURL: URL(string: "https://smartreply-a.invalid")!)
      let appStateA = AppState(userDID: "did:plc:account-a", client: clientA)
      let clientB = await ATProtoClient(baseURL: URL(string: "https://smartreply-b.invalid")!)
      let appStateB = AppState(userDID: "did:plc:account-b", client: clientB)

      let controller = makeController(appState: appStateA, client: clientA)
      controller.loadViewIfNeeded()

      let config = InlineComposerConfig(
        onSend: { _ in },
        onAttachTapped: {},
        smartReply: ChatSmartReplyConversation(threadID: "convo-1", selfIDs: ["did:plc:account-a"])
      )
      controller.updateComposer(config: config)
      try await waitForConversationContext(on: controller, expectedNonNil: true)

      let textView = try #require(controller.composerView?.textView)
      #expect(textView.conversationContext != nil)

      // 1. viewDidDisappear synchronously clears the context.
      controller.viewDidDisappear(false)
      #expect(textView.conversationContext == nil)

      // Re-attach via viewDidAppear, then verify dismantle clears it.
      controller.viewDidAppear(false)
      #expect(textView.conversationContext != nil)
      controller.dismantle()
      #expect(textView.conversationContext == nil)

      // Re-attach, then verify account switch via updateAppState clears it synchronously.
      controller.viewDidAppear(false)
      #expect(textView.conversationContext != nil)
      controller.updateAppState(appStateB)
      #expect(textView.conversationContext == nil)
    }

    // MARK: - Helpers

    private func makeController(appState: AppState, client: ATProtoClient) -> Controller {
      let manager = ChatManager(
        client: client,
        messagePageLoader: { _, _ in
          throw URLError(.cancelled)
        })
      let source = BlueskyConversationDataSource(
        chatManager: manager,
        convoID: "smartreply-convo",
        currentUserDID: appState.userDID
      )
      return Controller(
        dataSource: source,
        navigationPath: .constant(CatbirdNavigationPath()),
        appState: appState,
        sceneContext: SceneNavigationContext(appState: appState, sceneID: UUID())
      )
    }

    @available(iOS 18.4, *)
    private func waitForConversationContext(on controller: Controller, expectedNonNil: Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(1))
      while ContinuousClock.now < deadline {
        let hasContext = controller.composerView?.textView.conversationContext != nil
        if hasContext == expectedNonNil { return }
        try await Task.sleep(for: .milliseconds(10))
      }
    }
  }

  @MainActor
  private final class FirstResponderSpyTextView: UITextView {
    var simulatedFirstResponder = true
    override var isFirstResponder: Bool { simulatedFirstResponder }
  }

  @available(iOS 18.4, *)
  @MainActor
  private final class SpyInputDelegate: NSObject, UITextInputDelegate {
    var receivedContexts: [UIConversationContext?] = []

    func selectionWillChange(_ textInput: (any UITextInput)?) {}
    func selectionDidChange(_ textInput: (any UITextInput)?) {}
    func textWillChange(_ textInput: (any UITextInput)?) {}
    func textDidChange(_ textInput: (any UITextInput)?) {}

    func conversationContext(_ context: UIConversationContext?, didChange textInput: (any UITextInput)?) {
      receivedContexts.append(context)
    }
  }
#endif
