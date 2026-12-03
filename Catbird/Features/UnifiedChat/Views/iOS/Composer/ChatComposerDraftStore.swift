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
/// Each conversation's draft is observed on its own, so the conversation list
/// can show a row's draft as its preview without every row being redrawn on
/// each keystroke in some other chat.
@MainActor
final class ChatComposerDraftStore {
  static let shared = ChatComposerDraftStore()

  /// One conversation's draft. A reader of `text` observes only this entry.
  @MainActor
  @Observable
  final class Entry {
    fileprivate(set) var text: String?
  }

  /// An entry is created on first read or write and then kept, so a row that
  /// read "no draft" is still told when one appears.
  private var entries: [ChatComposerDraftKey: Entry] = [:]

  init() {}

  func text(for key: ChatComposerDraftKey) -> String? {
    entry(for: key).text
  }

  /// Stores `text`; whitespace-only text removes the draft.
  func save(_ text: String, for key: ChatComposerDraftKey) {
    guard !key.accountDID.isEmpty, !key.conversationID.isEmpty else { return }
    let isBlank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    set(isBlank ? nil : text, for: key)
  }

  func clear(_ key: ChatComposerDraftKey) {
    set(nil, for: key)
  }

  /// Drops every draft of `accountDID` (sign-out, removal, retirement).
  func removeAll(accountDID: String) {
    for (key, entry) in entries where key.accountDID == accountDID && entry.text != nil {
      entry.text = nil
    }
  }

  var isEmpty: Bool { entries.values.allSatisfy { $0.text == nil } }

  private func entry(for key: ChatComposerDraftKey) -> Entry {
    if let entry = entries[key] { return entry }
    let entry = Entry()
    entries[key] = entry
    return entry
  }

  /// Writes only on a real change, so observers are not woken for nothing.
  private func set(_ text: String?, for key: ChatComposerDraftKey) {
    let entry = entry(for: key)
    guard entry.text != text else { return }
    entry.text = text
  }
}

/// What the composer does with a stored draft the first time a conversation
/// is shown.
enum ChatComposerDraftRestore: Equatable {
  /// Put the stored draft in the empty field.
  case restore(String)
  /// The field was already filled by something newer (a Siri/Shortcuts
  /// handoff): store that text, replacing the older draft.
  case adopt(String)
  case leave

  static func action(composerText: String, storedDraft: String?, hasPendingPrefill: Bool) -> Self {
    let isFieldEmpty = composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    guard isFieldEmpty else {
      return storedDraft == composerText ? .leave : .adopt(composerText)
    }
    // A handoff about to be applied fills the field and stores itself.
    guard !hasPendingPrefill, let storedDraft else { return .leave }
    return .restore(storedDraft)
  }
}
