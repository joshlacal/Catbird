import Foundation
import Observation

/// Identifies one conversation's draft inside one signed-in account.
struct ChatComposerDraftKey: Hashable, Sendable {
  let accountDID: String
  let conversationID: String
}

/// Unsent composer text per conversation, kept in memory only.
///
/// Encrypted chats' plaintext must never reach disk, so this store follows
/// `MLSDirectComposeDraftStore`: nothing is persisted, and the drafts of an
/// account are dropped when it signs out, is removed or is retired.
/// Observable so the conversation list can show a row's draft as its preview.
@MainActor
@Observable
final class ChatComposerDraftStore {
  static let shared = ChatComposerDraftStore()

  private var drafts: [ChatComposerDraftKey: String] = [:]

  init() {}

  func text(for key: ChatComposerDraftKey) -> String? {
    drafts[key]
  }

  /// Stores `text`; whitespace-only text removes the draft.
  func save(_ text: String, for key: ChatComposerDraftKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      drafts.removeValue(forKey: key)
    } else {
      drafts[key] = text
    }
  }

  func clear(_ key: ChatComposerDraftKey) {
    drafts.removeValue(forKey: key)
  }

  /// Drops every draft of `accountDID` (sign-out, removal, retirement).
  func removeAll(accountDID: String) {
    drafts = drafts.filter { $0.key.accountDID != accountDID }
  }

  var isEmpty: Bool { drafts.isEmpty }
}
