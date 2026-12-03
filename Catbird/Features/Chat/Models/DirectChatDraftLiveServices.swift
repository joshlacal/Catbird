import CatbirdMLSCore
import Foundation
import Petrel

extension DirectChatDraftServices {
  /// The services the new one-to-one chat screen uses in the app, bound to the account that
  /// was signed in when the screen opened. A result that arrives after an account switch is
  /// dropped by the screen, which is rebuilt per account.
  @MainActor
  static func live(appState: AppState, recipientDID: String) -> DirectChatDraftServices {
    let accountDID = appState.userDID
    return DirectChatDraftServices(
      checkCapability: { force in
        await MLSChatCapabilityResolver.shared.capability(for: recipientDID, forceRefresh: force)
      },
      readiness: {
        EncryptedChatSelfReadiness.evaluate(
          runtimeAllowed: appState.isMLSRuntimeAllowed,
          userTurnedOff: ExperimentalSettings.shared.isMLSUserDisabled(for: appState.userDID),
          eligibilityProblem: appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
        )
      },
      findExisting: { kind in
        guard appState.userDID == accountDID else { return nil }
        switch kind {
        case .encrypted:
          let found = await ExistingConversationFinder.encryptedDirect(with: recipientDID, appState: appState)
          guard let found, appState.userDID == accountDID else { return nil }
          return found.id
        case .bluesky:
          if let local = localBlueskyConversation(appState: appState, accountDID: accountDID, peerDID: recipientDID) {
            return local
          }
          let convo = await appState.chatManager.existingProfileConversation(
            with: recipientDID, expectedViewerDID: accountDID)
          return appState.userDID == accountDID ? convo?.id : nil
        }
      },
      send: { kind, text in
        guard appState.userDID == accountDID else { return .failed(message: genericFailure) }
        switch kind {
        case .encrypted:
          return await sendEncrypted(appState: appState, accountDID: accountDID, recipientDID: recipientDID, text: text)
        case .bluesky:
          return await sendBluesky(appState: appState, accountDID: accountDID, recipientDID: recipientDID, text: text)
        }
      },
      carryDraft: { text, conversationID in
        let key = ChatComposerDraftKey(accountDID: accountDID, conversationID: conversationID)
        let store = ChatComposerDraftStore.shared
        store.save(DirectChatCarriedDraft.merged(existing: store.text(for: key), carried: text), for: key)
      },
      isDeviceAwaitingApproval: {
        guard appState.userDID == accountDID,
              let coordinator = await appState.getOrOpenMLSCoordinator(),
              appState.userDID == accountDID else { return false }
        return await MLSDirectChatStart.isAwaitingApproval(coordinator)
      },
      willOpenExisting: { kind, conversationID in
        guard kind == .encrypted, appState.userDID == accountDID else { return }
        ExistingConversationFinder.revealIfHidden(conversationID, accountDID: accountDID)
      }
    )
  }

  private static var genericFailure: String {
    String(
      localized: "Couldn’t start this conversation. Please try again.",
      comment: "Fallback error when starting a Bluesky conversation fails"
    )
  }

  /// The Bluesky DM with exactly this person among the conversations already loaded.
  @MainActor
  private static func localBlueskyConversation(
    appState: AppState, accountDID: String, peerDID: String
  ) -> String? {
    let wanted: Set<String> = [accountDID.lowercased(), peerDID.lowercased()]
    return appState.chatManager.conversations.first { convo in
      !convo.isGroupConversation
        && Set(convo.members.map { $0.did.didString().lowercased() }) == wanted
    }?.id
  }

  @MainActor
  private static func sendEncrypted(
    appState: AppState, accountDID: String, recipientDID: String, text: String
  ) async -> DirectChatSendResult {
    do {
      try MLSDirectComposeDraftStore.validateText(text)
      let capability = await MLSChatCapabilityResolver.shared.capability(for: recipientDID, forceRefresh: true)
      guard appState.userDID == accountDID else { return .failed(message: genericFailure) }
      if let reason = ChatFailureMessage.text(for: capability) { return .failed(message: reason) }
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        return .failed(message: String(
          localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.",
          comment: "Error when the MLS coordinator is not yet ready"))
      }
      let outcome = try await MLSDirectChatStart.start(
        coordinator: coordinator,
        sequencerDID: appState.defaultMLSSequencerDID,
        recipientDID: recipientDID,
        text: text.trimmingCharacters(in: .whitespacesAndNewlines)
      )
      guard appState.userDID == accountDID else { return .failed(message: genericFailure) }
      MLSRequestClassificationStore.shared.recordNotIncomingRequest(
        outcome.conversationID, accountDID: accountDID)
      if let notice = outcome.delivery.notice {
        return .waiting(conversationID: outcome.conversationID, notice: notice)
      }
      CatbirdFeedback.play(.messageSent)
      var draft = MLSDirectComposeDraftStore.open(accountDID: accountDID, recipientDID: recipientDID)
      draft.text = ""
      MLSDirectComposeDraftStore.archive(draft)
      return .opened(conversationID: outcome.conversationID)
    } catch {
      return .failed(message: ChatFailureMessage.text(for: error, context: .startEncryptedChat))
    }
  }

  @MainActor
  private static func sendBluesky(
    appState: AppState, accountDID: String, recipientDID: String, text: String
  ) async -> DirectChatSendResult {
    let chatManager = appState.chatManager
    let canMessage = await chatManager.canMessage(members: [accountDID, recipientDID])
    guard appState.userDID == accountDID else { return .failed(message: genericFailure) }
    guard canMessage == true else {
      return .failed(message: canMessage == false
        ? String(
            localized: "This person isn’t accepting new Bluesky DMs.",
            comment: "Error message when recipient's privacy settings disallow Bluesky DMs")
        : String(
            localized: "Couldn’t check whether this person accepts Bluesky DMs. Try again.",
            comment: "Error message when checking Bluesky DM availability fails"))
    }
    guard let convoID = await chatManager.startConversationWith(userDID: recipientDID),
          appState.userDID == accountDID else {
      let message = chatManager.errorState?.localizedDescription ?? genericFailure
      chatManager.errorState = nil
      return .failed(message: message)
    }
    guard await chatManager.sendMessage(convoId: convoID, text: text) else {
      // The conversation exists; open it with the text kept so it can be sent again there.
      ChatComposerDraftStore.shared.save(
        text, for: ChatComposerDraftKey(accountDID: accountDID, conversationID: convoID))
      chatManager.errorState = nil
      return .opened(conversationID: convoID)
    }
    CatbirdFeedback.play(.messageSent)
    var draft = MLSDirectComposeDraftStore.open(accountDID: accountDID, recipientDID: recipientDID)
    draft.text = ""
    MLSDirectComposeDraftStore.save(draft)
    return .opened(conversationID: convoID)
  }
}

/// Text carried into a conversation that may already hold an unsent draft.
enum DirectChatCarriedDraft {
  /// Nothing is dropped: carried text follows what is already waiting there,
  /// unless the waiting draft already ends with it (the same text carried twice).
  static func merged(existing: String?, carried: String) -> String {
    guard let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return carried }
    return existing.hasSuffix(carried) ? existing : existing + "\n" + carried
  }
}
