import CatbirdMLSCore
import Foundation

/// What the "Encrypted" side of the kind switch shows on the new one-to-one chat screen.
enum DirectChatEncryptedOption: Equatable, Sendable {
  /// The person's encrypted chat records are still being read; shown with a small progress mark.
  case checking
  /// The person can receive encrypted chats and this account is ready to start one.
  case available
  /// The person cannot be reached this way; the option is disabled and `reason` says why.
  case unavailable(reason: String)
  /// This account is not ready (introduction not accepted, turned off, not eligible).
  /// Tapping the option explains or sets it up; it never selects encrypted chat.
  case needsSetup(EncryptedChatSelfReadiness)
}

/// The pure rules of the kind switch. The kind is always visible and the person can change it
/// before the first message; nothing here ever picks a kind on its own after that.
enum DirectChatKindRule {
  /// The kind selected before the person touches the switch: encrypted when the person is
  /// known to support it and this account is ready, otherwise Bluesky DM.
  static func defaultKind(
    readiness: EncryptedChatSelfReadiness, capability: MLSChatCapability?
  ) -> ChatConversationKind {
    readiness == .ready && capability?.isCapable == true ? .encrypted : .bluesky
  }

  /// Whether the default above can still change: only while this account is ready and the
  /// person's capability is not yet known.
  static func isDefaultSettled(
    readiness: EncryptedChatSelfReadiness, capability: MLSChatCapability?
  ) -> Bool {
    readiness != .ready || capability != nil
  }

  static func encryptedOption(
    readiness: EncryptedChatSelfReadiness, capability: MLSChatCapability?
  ) -> DirectChatEncryptedOption {
    if readiness != .ready { return .needsSetup(readiness) }
    guard let capability else { return .checking }
    if let reason = ChatFailureMessage.text(for: capability) {
      return .unavailable(reason: reason)
    }
    return .available
  }

  /// Whether `kind` can carry a first message at all, apart from the text.
  static func isKindSendable(
    _ kind: ChatConversationKind,
    capability: MLSChatCapability?,
    readiness: EncryptedChatSelfReadiness
  ) -> Bool {
    kind == .bluesky || (readiness == .ready && capability?.isCapable == true)
  }

  /// Whether the first message can be sent as `kind`.
  static func canSend(
    kind: ChatConversationKind,
    text: String,
    capability: MLSChatCapability?,
    readiness: EncryptedChatSelfReadiness,
    isSending: Bool
  ) -> Bool {
    switch kind {
    case .encrypted:
      return readiness == .ready
        && MLSDirectComposeSendGate.canSend(text: text, capability: capability, isSubmitting: isSending)
    case .bluesky:
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      return !isSending && !trimmed.isEmpty && trimmed.count <= ChatManager.maxMessageGraphemes
    }
  }
}
