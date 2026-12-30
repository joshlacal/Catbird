import Foundation
import Observation

/// A single in-conversation search match used to step through and highlight transcript messages.
struct ChatSearchMatch: Identifiable, Equatable, Hashable, Sendable {
  let id: String
  let messageID: String
  let seq: Int64?
  let sentAt: Date
  let senderName: String
  let snippet: String

  init(
    messageID: String,
    seq: Int64? = nil,
    sentAt: Date,
    senderName: String,
    snippet: String
  ) {
    self.id = messageID
    self.messageID = messageID
    self.seq = seq
    self.sentAt = sentAt
    self.senderName = senderName
    self.snippet = snippet
  }
}

/// Request emitted to jump to and highlight a specific message in either iOS or macOS transcripts.
struct ChatScrollToMessageRequest: Equatable, Sendable {
  let id: UUID
  let messageID: String
  let highlightQuery: String?

  init(id: UUID = UUID(), messageID: String, highlightQuery: String? = nil) {
    self.id = id
    self.messageID = messageID
    self.highlightQuery = highlightQuery
  }
}

/// Shared `@MainActor @Observable` state for the inline `Search in Chat` bar across iOS and macOS,
/// supporting both encrypted MLS conversations and Bluesky DMs.
@MainActor
@Observable
final class ChatInConversationSearchState {
  var isPresented: Bool = false
  var query: String = ""
  private(set) var matches: [ChatSearchMatch] = []
  private(set) var currentIndex: Int = 0
  var isSearching: Bool = false
  var isLoadingOlderHistory: Bool = false
  var canLoadOlderHistory: Bool = false
  var searchRevision: Int = 0

  var hasActiveQuery: Bool {
    !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var currentMatch: ChatSearchMatch? {
    guard matches.indices.contains(currentIndex) else { return nil }
    return matches[currentIndex]
  }

  /// Tabular match counter label matching the design spec (e.g. "2 of 7", "0 of 0").
  var matchCounterLabel: String {
    guard hasActiveQuery else { return "" }
    if isSearching && matches.isEmpty {
      return String(localized: "…", comment: "In-chat search loading indicator")
    }
    guard !matches.isEmpty else {
      return String(localized: "0 of 0", comment: "In-chat search zero matches counter")
    }
    return String(
      localized: "\(currentIndex + 1) of \(matches.count)",
      comment: "In-chat search match counter, e.g. 2 of 7"
    )
  }

  var canStep: Bool {
    !matches.isEmpty
  }

  func present(initialQuery: String = "") {
    isPresented = true
    if !initialQuery.isEmpty {
      query = initialQuery
    }
  }

  func dismiss() {
    isPresented = false
    query = ""
    matches = []
    currentIndex = 0
    isSearching = false
    isLoadingOlderHistory = false
  }

  func clearQuery() {
    query = ""
    matches = []
    currentIndex = 0
    isSearching = false
  }

  func updateMatches(_ newMatches: [ChatSearchMatch], preservingMessageID: String? = nil) {
    matches = newMatches
    if let preservingMessageID,
      let preservedIndex = newMatches.firstIndex(where: { $0.messageID == preservingMessageID })
    {
      currentIndex = preservedIndex
    } else {
      currentIndex = 0
    }
    searchRevision &+= 1
  }

  /// Steps to the next older match (up chevron in the transcript).
  @discardableResult
  func stepPrevious() -> ChatSearchMatch? {
    guard !matches.isEmpty else { return nil }
    currentIndex = (currentIndex + 1) % matches.count
    return matches[currentIndex]
  }

  /// Steps to the next newer match (down chevron in the transcript).
  @discardableResult
  func stepNext() -> ChatSearchMatch? {
    guard !matches.isEmpty else { return nil }
    currentIndex = (currentIndex - 1 + matches.count) % matches.count
    return matches[currentIndex]
  }
}
