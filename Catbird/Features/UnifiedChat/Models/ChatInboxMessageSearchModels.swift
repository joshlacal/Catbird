import Foundation
import Observation
import SwiftUI

/// A single message match shown in the unified chat inbox search `Messages` section.
struct ChatInboxMessageSearchResult: Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let messageID: String
  let conversationID: String
  let isMLS: Bool
  let conversationTitle: String
  let senderName: String
  let sentAt: Date
  let snippet: String
  let query: String
  let seq: Int64?

  init(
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
  let conversationID: String
  let messageID: String
  let seq: Int64?
  let highlightQuery: String?
}

/// Lightweight `@MainActor @Observable` handoff store so selecting a message from inbox search
/// opens the target conversation scrolled directly to and highlighting that message.
@MainActor
@Observable
final class ChatMessageJumpTargetStore {
  static let shared = ChatMessageJumpTargetStore()

  private(set) var pendingJump: ChatPendingMessageJump?
  private(set) var revision: Int = 0

  func setPendingJump(
    conversationID: String,
    messageID: String,
    seq: Int64? = nil,
    highlightQuery: String? = nil
  ) {
    pendingJump = ChatPendingMessageJump(
      conversationID: conversationID,
      messageID: messageID,
      seq: seq,
      highlightQuery: highlightQuery
    )
    revision &+= 1
  }

  func consumePendingJump(for conversationID: String) -> ChatPendingMessageJump? {
    guard let pending = pendingJump, pending.conversationID == conversationID else {
      return nil
    }
    pendingJump = nil
    return pending
  }

  func clear() {
    pendingJump = nil
  }
}
