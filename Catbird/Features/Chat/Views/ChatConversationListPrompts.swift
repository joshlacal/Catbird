#if os(iOS)
  import CatbirdMLSCore
  import Petrel
  import SwiftUI

  // MARK: - Inbox Prompt Alert

  struct ChatInboxPromptAlertModifier: ViewModifier {
    @Environment(AppState.self) private var appState

    let session: ChatTabSessionController
    @Binding var inboxPrompt: ChatInboxPrompt?

    func body(content: Content) -> some View {
      content
        .alert(
          self.inboxPrompt?.title ?? "",
          isPresented: Binding(
            get: { self.inboxPrompt != nil },
            set: { if !$0 { self.inboxPrompt = nil } }
          ),
          presenting: self.inboxPrompt
        ) { prompt in
          self.alertActions(for: prompt)
        } message: { prompt in
          Text(verbatim: prompt.message)
        }
    }

    @ViewBuilder
    private func alertActions(for prompt: ChatInboxPrompt) -> some View {
      switch prompt.kind {
      case .confirmLeaveBluesky(let convo, let isOwnedGroup):
        Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
        Button(prompt.confirmButtonTitle, role: .destructive) {
          self.inboxPrompt = nil
          Task {
            await self.session.leaveBlueskyConversation(
              convo,
              isOwnedGroup: isOwnedGroup,
              appState: self.appState
            )
          }
        }
      case .confirmDeleteMLSForMe(let convo, let targetDID):
        Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
        Button(prompt.confirmButtonTitle, role: .destructive) {
          self.inboxPrompt = nil
          self.session.deleteMLSConversationForMe(
            convo,
            targetDID: targetDID,
            appState: self.appState
          )
        }
      case .confirmLeaveMLS(let convo):
        Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
        Button(prompt.confirmButtonTitle, role: .destructive) {
          self.inboxPrompt = nil
          self.leaveMLSConversation(convo)
        }
      case .status:
        Button(prompt.cancelButtonTitle, role: .cancel) { self.inboxPrompt = nil }
      }
    }

    private func leaveMLSConversation(_ conversation: MLSConversationModel) {
      Task {
        let outcome = await self.session.leaveMLSConversation(conversation, appState: self.appState)
        if case .failed(let errorMessage) = outcome {
          self.inboxPrompt = .status(
            title: String(
              localized: "Couldn’t Leave Conversation",
              comment: "Alert title when leaving an encrypted conversation fails"
            ),
            message: errorMessage
          )
        }
      }
    }
  }

  // MARK: - Conversation List Actions

  extension ChatConversationListView {
    func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
      let viewerDID = self.appState.userDID
      Task { @MainActor in
        let outcome = await self.session.resolveContactRoute(for: profile, appState: self.appState)
        switch outcome {
        case .openConversation(let convoID):
          self.onSelectConversation(convoID)
        case .startNewConversation(let newRecipient):
          MLSDirectDraftRoute.rememberRecipient(newRecipient, accountDID: viewerDID)
          self.onSelectConversation(MLSDirectDraftRoute.selectionID(recipientDID: newRecipient.did))
        case .blockedDisabled, .ignoredAccountSwitch:
          break
        }
      }
    }

    func openMLSConversationInfo(_ convoID: String) {
      self.onSelectConversation(convoID)
      NotificationCenter.default.post(
        name: Notification.Name("MLSOpenConversationInfo"),
        object: convoID
      )
    }

    func togglePin(conversationID: String) {
      let result = self.session.togglePin(conversationID: conversationID, appState: self.appState)
      if case .limitReached(let max) = result {
        self.inboxPrompt = .pinLimitReached(max: max)
      }
    }

    func toggleBlueskyReadState(_ conversation: ChatBskyConvoDefs.ConvoView) {
      Task {
        await self.session.toggleBlueskyReadState(conversation, appState: self.appState)
      }
    }

    func toggleMLSReadState(_ conversation: MLSConversationModel, unreadCount: Int) {
      Task {
        if let errorMessage = await self.session.toggleMLSReadState(
          conversation,
          unreadCount: unreadCount,
          appState: self.appState
        ) {
          self.inboxPrompt = .status(
            title: String(
              localized: "Couldn’t Mark as Read",
              comment: "Alert title when marking an encrypted conversation as read fails"
            ),
            message: errorMessage
          )
        }
      }
    }

    func toggleMLSMute(_ conversation: MLSConversationModel) {
      self.session.toggleMLSMute(conversation, appState: self.appState)
    }
  }
#endif
