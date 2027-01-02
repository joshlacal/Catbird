import Foundation
import Observation
import SwiftUI

/// Transport namespace for a pending cross-inbox message jump.
enum ChatMessageJumpTransport: Hashable, Sendable {
  case mls
  case bluesky

  init(isMLS: Bool) {
    self = isMLS ? .mls : .bluesky
  }
}

/// Scope identifying which scene/session, account, transport, and conversation owns a pending jump.
struct ChatMessageJumpScope: Hashable, Sendable {
  let sceneID: UUID
  let accountDID: String
  let transport: ChatMessageJumpTransport
  let conversationID: String

  // Written out rather than synthesized: the transport keeps an MLS jump apart from a DM jump
  // with the same conversation ID, and its only reader is this key comparison.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.sceneID == rhs.sceneID && lhs.accountDID == rhs.accountDID
      && lhs.transport == rhs.transport && lhs.conversationID == rhs.conversationID
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(sceneID)
    hasher.combine(accountDID)
    hasher.combine(transport)
    hasher.combine(conversationID)
  }
}

/// A single message match shown in the unified chat inbox search `Messages` section.
struct ChatInboxMessageSearchResult: Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let accountDID: String
  let messageID: String
  let conversationID: String
  let isMLS: Bool
  let conversationTitle: String
  let senderName: String
  let sentAt: Date
  let snippet: String
  let query: String
  let seq: Int64?

  var transport: ChatMessageJumpTransport {
    ChatMessageJumpTransport(isMLS: isMLS)
  }

  init(
    accountDID: String = "",
    messageID: String,
    conversationID: String,
    isMLS: Bool,
    conversationTitle: String,
    senderName: String,
    sentAt: Date,
    snippet: String,
    query: String,
    seq: Int64? = nil
  ) {
    self.id = "\(isMLS ? "mls" : "bsky"):\(conversationID):\(messageID)"
    self.accountDID = accountDID
    self.messageID = messageID
    self.conversationID = conversationID
    self.isMLS = isMLS
    self.conversationTitle = conversationTitle
    self.senderName = senderName
    self.sentAt = sentAt
    self.snippet = snippet
    self.query = query
    self.seq = seq
  }

  /// Builds an `AttributedString` with matched query occurrences emphasized in the accent color.
  func highlightedSnippet(accentColor: Color) -> AttributedString {
    var attributed = AttributedString(snippet)
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedQuery.isEmpty else { return attributed }

    let tokens =
      trimmedQuery
      .components(separatedBy: CharacterSet.whitespacesAndNewlines)
      .filter { !$0.isEmpty }
    for token in tokens {
      var searchStart = attributed.startIndex
      while searchStart < attributed.endIndex,
        let range = attributed[searchStart..<attributed.endIndex].range(
          of: token,
          options: [.caseInsensitive, .diacriticInsensitive]
        )
      {
        attributed[range].foregroundColor = accentColor
        attributed[range].inlinePresentationIntent = .stronglyEmphasized
        searchStart = range.upperBound
      }
    }
    return attributed
  }

  static func makeSnippet(from text: String, query: String, maxLength: Int = 120) -> String {
    let collapsed =
      text
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard collapsed.count > maxLength else { return collapsed }

    if let range = collapsed.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
      let half = maxLength / 2
      let start =
        collapsed.index(
          range.lowerBound,
          offsetBy: -half,
          limitedBy: collapsed.startIndex
        ) ?? collapsed.startIndex
      let end =
        collapsed.index(
          start,
          offsetBy: maxLength,
          limitedBy: collapsed.endIndex
        ) ?? collapsed.endIndex
      let prefix = start > collapsed.startIndex ? "…" : ""
      let suffix = end < collapsed.endIndex ? "…" : ""
      return "\(prefix)\(collapsed[start..<end])\(suffix)"
    }
    let end = collapsed.index(collapsed.startIndex, offsetBy: maxLength)
    return "\(collapsed[..<end])…"
  }
}

/// Pending cross-inbox jump target consumed by an opened MLS or Bluesky conversation controller.
struct ChatPendingMessageJump: Equatable, Sendable {
  let scope: ChatMessageJumpScope
  let messageID: String
  let seq: Int64?
}

/// Lightweight `@MainActor @Observable` handoff store scoped by scene, account, transport,
/// and conversation so selecting a message from inbox search opens the target conversation
/// scrolled directly to and highlighting that message without leaking across accounts or windows.
@MainActor
@Observable
final class ChatMessageJumpTargetStore {
  static let shared = ChatMessageJumpTargetStore()

  private var entries: [ChatMessageJumpScope: ChatPendingMessageJump] = [:]
  private(set) var revision: Int = 0

  func setPendingJump(
    for scope: ChatMessageJumpScope,
    messageID: String,
    seq: Int64? = nil
  ) {
    guard !scope.accountDID.isEmpty, !scope.conversationID.isEmpty, !messageID.isEmpty else {
      return
    }
    entries[scope] = ChatPendingMessageJump(
      scope: scope,
      messageID: messageID,
      seq: seq
    )
    revision &+= 1
  }

  func consumePendingJump(for scope: ChatMessageJumpScope) -> ChatPendingMessageJump? {
    guard let pending = entries.removeValue(forKey: scope) else {
      return nil
    }
    revision &+= 1
    return pending
  }

  func discard(sceneID: UUID, accountDID: String? = nil) {
    let remaining = entries.filter { entry in
      guard entry.key.sceneID == sceneID else { return true }
      if let accountDID {
        return entry.key.accountDID != accountDID
      }
      return false
    }
    guard remaining.count != entries.count else { return }
    entries = remaining
    revision &+= 1
  }

  func discard(accountDID: String) {
    let remaining = entries.filter { $0.key.accountDID != accountDID }
    guard remaining.count != entries.count else { return }
    entries = remaining
    revision &+= 1
  }
}
