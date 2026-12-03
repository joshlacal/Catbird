import Foundation

/// The Chat tab's selection for a one-to-one chat that does not exist yet.
///
/// A new one-to-one chat is created by its first message, so until that is sent there is no
/// conversation ID to select. The tab selects this stand-in instead and shows the new chat
/// screen for the person, where the kind (encrypted or Bluesky DM) is chosen; sending
/// replaces the selection with the real conversation. The name predates the Bluesky option
/// and is kept so existing selections and links keep working.
enum MLSDirectDraftRoute {
  static let prefix = "mls-direct-draft:"

  static func selectionID(recipientDID: String) -> String {
    prefix + recipientDID
  }

  /// The recipient of a draft selection, or nil when `selectionID` names a real conversation.
  static func recipientDID(fromSelectionID selectionID: String) -> String? {
    guard selectionID.hasPrefix(prefix) else { return nil }
    let did = String(selectionID.dropFirst(prefix.count))
    return did.hasPrefix("did:") ? did : nil
  }

  /// Keeps the picked person's name and avatar for the new chat screen, so it opens with
  /// them instead of waiting on a profile fetch.
  @MainActor
  static func rememberRecipient(_ recipient: NewConversationRecipient, accountDID: String) {
    var draft = MLSDirectComposeDraftStore.open(accountDID: accountDID, recipientDID: recipient.did)
    guard !draft.submitted else { return }
    draft.recipientHandle = recipient.handle
    draft.recipientDisplayName = recipient.displayName
    draft.recipientAvatarURL = recipient.avatarURL
    MLSDirectComposeDraftStore.save(draft)
  }
}
