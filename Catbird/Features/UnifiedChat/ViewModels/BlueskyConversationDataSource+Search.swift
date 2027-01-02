import Foundation

extension BlueskyConversationDataSource {
  /// Searches currently loaded Bluesky DM messages locally (newest first).
  /// `chat.bsky.convo.*` lexicons define no server-side search endpoint.
  func searchLoadedMessages(query: String) -> [ChatSearchMatch] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }

    let ordered = messages.sorted { $0.sentAt > $1.sentAt }
    var matches: [ChatSearchMatch] = []
    for message in ordered {
      guard message.text.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil else {
        continue
      }
      let sender =
        message.isFromCurrentUser
        ? String(localized: "You", comment: "Sender name for current user in DM search")
        : (message.senderDisplayName ?? String(localized: "Member", comment: "Fallback DM sender name"))
      let snippet = ChatInboxMessageSearchResult.makeSnippet(from: message.text, query: trimmed)
      matches.append(
        ChatSearchMatch(
          messageID: message.id,
          seq: nil,
          sentAt: message.sentAt,
          senderName: sender,
          snippet: snippet
        )
      )
    }
    return matches
  }

  /// Extracts shared media, links, and Bluesky posts from currently loaded messages.
  func sharedGalleryItems() -> [ChatSharedGalleryItem] {
    ChatSharedGalleryExtractor.items(from: messages)
  }

  /// Explicitly loads a single older page of Bluesky DM history on user request
  /// so search and gallery windows grow on demand without background crawling.
  /// Returns `true` when the page actually added at least one new message.
  @discardableResult
  func loadOlderMessagesPageForSearch() async -> Bool {
    guard hasMoreMessages, !isLoading else { return false }
    let previousIDs = Set(messages.map(\.id))
    await loadMoreMessages()
    return messages.contains { !previousIDs.contains($0.id) }
  }

  /// Ensures `targetMessageID` is present in loaded messages by paging older history
  /// up to `maxPages` times, re-checking `shouldContinue()` after each async wait.
  @discardableResult
  func ensureMessageLoadedForJump(
    id targetMessageID: String,
    maxPages: Int = 6,
    shouldContinue: () -> Bool = { true }
  ) async -> Bool {
    guard shouldContinue() else { return false }
    if message(for: targetMessageID) != nil {
      return true
    }
    guard hasMoreMessages else { return false }
    for _ in 0..<maxPages {
      let loaded = await loadOlderMessagesPageForSearch()
      guard shouldContinue() else { return false }
      if message(for: targetMessageID) != nil {
        return true
      }
      if !loaded {
        break
      }
    }
    return shouldContinue() && message(for: targetMessageID) != nil
  }
}
