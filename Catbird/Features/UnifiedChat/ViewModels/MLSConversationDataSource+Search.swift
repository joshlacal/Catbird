import CatbirdMLSCore
import Foundation

extension MLSConversationDataSource {
  private static let maxBackfillPagesForJump = 40

  /// True once the first transcript page has finished loading and `hasMoreMessages` is known.
  var hasCompletedInitialLoad: Bool {
    hasReceivedInitialMessages
  }

  /// Searches decrypted MLS message history for this conversation via the local FTS5 index.
  func searchMessages(
    query: String,
    coordinator: MLSClientCoordinator?,
    limit: Int = 100
  ) async -> [ChatSearchMatch] {
    guard let coordinator else { return [] }
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }

    do {
      let results = try await coordinator.searchMessages(
        query: trimmed,
        conversationId: conversationId,
        limit: limit
      )
      return results.map { result in
        ChatSearchMatch(
          messageID: result.messageId,
          seq: result.seq,
          sentAt: Date(timeIntervalSince1970: TimeInterval(result.createdAtMs) / 1000.0),
          senderName: resolvedSenderName(for: result.senderDid),
          snippet: result.snippet
        )
      }
    } catch {
      return []
    }
  }

  /// Loads shared media, link, and Bluesky post items for this conversation from the local embed index.
  func loadSharedGalleryItems(
    coordinator: MLSClientCoordinator?,
    limit: Int = 200
  ) async -> [ChatSharedGalleryItem] {
    guard let coordinator else { return [] }
    do {
      let mediaRows = try await coordinator.listMediaMessages(
        conversationId: conversationId,
        kinds: MLSEmbedFilterKind.allCases,
        limit: limit
      )
      return ChatSharedGalleryExtractor.items(from: mediaRows) { senderDID in
        self.resolvedSenderName(for: senderDID)
      }
    } catch {
      return []
    }
  }

  /// Ensures `targetMessageID` is present in `messages`, automatically backfilling intervening
  /// transcript pages when the target sequence lies above the currently loaded window.
  @discardableResult
  func ensureMessageLoaded(id targetMessageID: String, seq: Int64? = nil) async -> Bool {
    if message(for: targetMessageID) != nil {
      return true
    }
    _ = seq

    for _ in 0..<Self.maxBackfillPagesForJump {
      guard hasMoreMessages else { break }
      let countBefore = messages.count
      await loadMoreMessages()
      if message(for: targetMessageID) != nil {
        return true
      }
      if messages.count == countBefore {
        break
      }
    }
    return message(for: targetMessageID) != nil
  }

  func resolvedSenderName(for senderDID: String) -> String {
    if MLSCredentialBinding.isSameAccount(senderDID, as: currentUserDID) {
      return String(localized: "You", comment: "Sender name for current user in chat search")
    }
    let root = MLSCredentialBinding.credentialRootDID(senderDID)
    let canonical = MLSProfileEnricher.canonicalDID(root.isEmpty ? senderDID : root)
    if let profile = enrichedProfilesSnapshot[canonical] {
      if let displayName = profile.displayName, !displayName.isEmpty {
        return displayName
      }
      if !profile.handle.isEmpty {
        return "@\(profile.handle)"
      }
    }
    return String(localized: "Member", comment: "Fallback sender name in encrypted chat search")
  }
}
