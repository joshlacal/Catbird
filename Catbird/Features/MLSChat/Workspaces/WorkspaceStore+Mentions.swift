import CatbirdMLSCore
import Foundation
import OSLog

/// Counts how many of a channel's unread messages mention the signed-in account.
enum WorkspaceMentionCounter {
  /// The most messages read from one channel when counting.
  nonisolated static let scanLimit = 50

  /// Counts the mentions among the newest `unread` text messages that other people sent.
  static func mentionCount(
    in rows: [MLSMessageRow],
    unread: Int,
    handle: String,
    did: String
  ) -> Int {
    guard unread > 0, let handle = ChatMentionCandidate.normalizedHandle(handle) else { return 0 }
    let roster: ChatMentionLinking.Roster = [handle.lowercased(): did]
    let unreadTexts =
      rows
      .filter { !$0.isOwn }
      .sorted { $0.seq > $1.seq }
      .lazy
      .compactMap { Self.text(of: $0, currentUserDID: did) }
      .prefix(min(unread, scanLimit))
    return unreadTexts.count { !ChatMentionLinking.mentions(in: $0, roster: roster).isEmpty }
  }

  /// The words of a text message, or `nil` for reactions, edits and other control rows.
  private static func text(of row: MLSMessageRow, currentUserDID: String) -> String? {
    let message = MLSMessageModel(row: row, currentUserDID: currentUserDID)
    guard let payload = message.parsedPayload(), payload.messageType == .text else { return nil }
    return payload.text
  }
}

/// Keeps `channelMentionCounts` in step with the channel unread counts. It reads messages only
/// for channels whose unread count or newest message changed since they were last counted.
@MainActor
final class WorkspaceMentionTracker {
  typealias RowLoader = @MainActor (String) async throws -> [MLSMessageRow]

  private struct Signature: Equatable {
    let unread: Int
    // periphery:ignore - read only through the synthesized Equatable conformance.
    let lastSeq: Int64
    let handle: String
  }

  private var counted: [String: Signature] = [:]
  private var accountDID: String?
  private(set) var task: Task<Void, Never>?
  private let logger = Logger(subsystem: "blue.catbird", category: "WorkspaceMentions")

  /// `reader` is the account whose messages `coordinator` reads, which is who gets mentioned.
  func update(
    store: WorkspaceStore,
    reader: AppState,
    coordinator: MLSClientCoordinator,
    lastSeqByConversationID: [String: Int64]
  ) {
    update(
      store: store,
      handle: reader.currentUserProfile?.handle.description,
      did: reader.userDID,
      lastSeqByConversationID: lastSeqByConversationID
    ) { conversationID in
      try await coordinator.listMessages(
        conversationId: conversationID,
        beforeSeq: nil,
        limit: UInt32(WorkspaceMentionCounter.scanLimit)
      )
    }
  }

  func update(
    store: WorkspaceStore,
    handle: String?,
    did: String,
    lastSeqByConversationID: [String: Int64],
    loadRows: @escaping RowLoader
  ) {
    task?.cancel()
    task = nil
    let storeAccountDID = store.boundAccountDID
    if accountDID != storeAccountDID {
      accountDID = storeAccountDID
      counted = [:]
    }

    let unreadCounts = store.channelUnreadCounts
    for conversationID in Set(store.channelMentionCounts.keys).union(counted.keys)
    where unreadCounts[conversationID] == nil {
      counted[conversationID] = nil
      store.channelMentionCounts[conversationID] = nil
    }

    // Without a handle nothing can be matched yet; the next list load tries again.
    guard let handle else { return }
    let pending: [(String, Signature)] = unreadCounts.compactMap { conversationID, unread in
      let signature = Signature(
        unread: unread, lastSeq: lastSeqByConversationID[conversationID] ?? 0, handle: handle)
      return counted[conversationID] == signature ? nil : (conversationID, signature)
    }
    guard !pending.isEmpty else { return }

    task = Task { [weak self, weak store] in
      for (conversationID, signature) in pending {
        let rows: [MLSMessageRow]
        do {
          rows = try await loadRows(conversationID)
        } catch {
          self?.logger.warning(
            "Could not read a channel to count mentions: \(error.localizedDescription, privacy: .public)")
          continue
        }
        // The channel may have been read, or the account switched, while its messages loaded.
        guard !Task.isCancelled, let self, let store, store.boundAccountDID == storeAccountDID else { return }
        guard store.channelUnreadCounts[conversationID] == signature.unread else { continue }
        let count = WorkspaceMentionCounter.mentionCount(
          in: rows, unread: signature.unread, handle: signature.handle, did: did)
        store.channelMentionCounts[conversationID] = count > 0 ? count : nil
        self.counted[conversationID] = signature
      }
    }
  }
}
