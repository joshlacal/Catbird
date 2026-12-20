import CatbirdMLSCore
import SwiftUI

/// Equatable wrapper for MLS last message preview, replacing the tuple
/// `(senderDID: String, text: String)` so the parent struct can conform to Equatable.
struct MLSLastMessagePreview: Equatable, Sendable {
  let senderDID: String
  let text: String
  let isSystemMessage: Bool

  init(senderDID: String, text: String, isSystemMessage: Bool = false) {
    self.senderDID = senderDID
    self.text = text
    self.isSystemMessage = isSystemMessage
  }
}

extension MemberChangeInfo: Equatable {
  static func == (lhs: MemberChangeInfo, rhs: MemberChangeInfo) -> Bool {
    lhs.text == rhs.text && lhs.icon == rhs.icon
  }
}

/// Bundles all MLS conversation list state into a single struct.
/// Assigning this as one value prevents SwiftUI flicker from multiple @State updates.
struct MLSConversationListState: Equatable {
  var conversations: [MLSConversationModel] = []
  var participants: [String: [MLSParticipantViewModel]] = [:]
  var unreadCounts: [String: Int] = [:]
  var lastMessages: [String: MLSLastMessagePreview] = [:]
  var latestActivity: [String: Date] = [:]
  var memberChanges: [String: MemberChangeInfo] = [:]
  var pendingChatRequestCount: Int = 0
  var isLoading: Bool = false
  var hasAttemptedLoad: Bool = false
  var lastLoadFailed: Bool = false
  var loadErrorMessage: String?

  static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.conversations.count == rhs.conversations.count,
          lhs.unreadCounts == rhs.unreadCounts,
          lhs.lastMessages == rhs.lastMessages,
          lhs.latestActivity == rhs.latestActivity,
          lhs.participants == rhs.participants,
          lhs.memberChanges == rhs.memberChanges,
          lhs.pendingChatRequestCount == rhs.pendingChatRequestCount,
          lhs.isLoading == rhs.isLoading,
          lhs.hasAttemptedLoad == rhs.hasAttemptedLoad,
          lhs.lastLoadFailed == rhs.lastLoadFailed,
          lhs.loadErrorMessage == rhs.loadErrorMessage
    else {
      return false
    }
    for (lConvo, rConvo) in zip(lhs.conversations, rhs.conversations) {
      if lConvo.conversationID != rConvo.conversationID
        || lConvo.title != rConvo.title
        || lConvo.mutedUntil != rConvo.mutedUntil
        || lConvo.unacknowledgedMemberChanges != rConvo.unacknowledgedMemberChanges
      {
        return false
      }
    }
    return true
  }
}

/// Incremental per-conversation hydration cache shared per account across `AppState`,
/// `ChatTabView`, `MacOSChatContentView`, direct-chat lookups, and block scanning.
///
/// Avoids N+1 FFI SQLite `read_tx` storms (`2 * N` calls on every message/event notification):
/// - Unchanged conversations (`updatedAtMs`, `lastSeq`, `epoch`, `generation`, `deletedAtSeconds` match)
///   reuse their decoded preview and timestamps in O(1) with zero FFI or JSON work.
/// - Group RatchetTree membership (`listMembers`) is cached in the shared `MLSConversationMemberCache`
///   keyed by `(groupID, epoch, generation)` alongside a peer-DID lookup index.
/// - Uncached conversations are hydrated in bounded concurrent batches off `@MainActor`.
@MainActor
final class MLSConversationSummaryCache {
  struct SummaryVersion: Equatable {
    let groupID: Data
    let updatedAtMs: Int64
    let lastSeq: Int64
    let epoch: Int64
    let generation: Int64
    let deletedAtSeconds: Double?
  }

  typealias MemberVersion = MLSConversationMemberCache.MemberVersion

  struct CachedSummary {
    let summaryVersion: SummaryVersion
    let memberVersion: MemberVersion
    let isHidden: Bool
    let latestActivity: Date?
    let lastMessage: MLSLastMessagePreview?
    let recentSenders: [String]
    let resolvedMembers: [MLSMemberModel]
  }

  struct HydratedConversationList {
    let conversations: [MLSConversationModel]
    let membersByConvoID: [String: [MLSMemberModel]]
    let unreadCounts: [String: Int]
    let lastMessages: [String: MLSLastMessagePreview]
    let latestActivity: [String: Date]
  }

  private var accountDID: String?
  private var summariesByConvoID: [String: CachedSummary] = [:]
  private(set) var memberCache: MLSConversationMemberCache

  init(accountDID: String? = nil, memberCache: MLSConversationMemberCache? = nil) {
    self.accountDID = accountDID
    self.memberCache = memberCache ?? MLSConversationMemberCache(accountDID: accountDID)
  }

  /// Attaches this summary cache to a coordinator's shared `MLSConversationMemberCache`.
  func attach(memberCache: MLSConversationMemberCache, accountDID: String) {
    if let existing = self.accountDID,
       MLSConversationMemberCache.normalizedRootDID(existing)
         != MLSConversationMemberCache.normalizedRootDID(accountDID)
    {
      summariesByConvoID.removeAll()
    }
    self.accountDID = accountDID
    if self.memberCache !== memberCache {
      self.memberCache = memberCache
    }
    self.memberCache.resetIfNeeded(for: accountDID)
  }

  func resetIfNeeded(for userDID: String) {
    memberCache.resetIfNeeded(for: userDID)
    if let existing = accountDID,
       MLSConversationMemberCache.normalizedRootDID(existing)
         == MLSConversationMemberCache.normalizedRootDID(userDID)
    {
      return
    }
    accountDID = userDID
    summariesByConvoID.removeAll()
  }

  func clear() {
    summariesByConvoID.removeAll()
    memberCache.clear()
  }

  func invalidate(conversationID: String) {
    summariesByConvoID.removeValue(forKey: conversationID)
    memberCache.invalidate(conversationID: conversationID)
  }

  func handlePlatformChange(_ event: PlatformChangeEvent) {
    switch event {
    case .messagesUpdated(let conversationId):
      summariesByConvoID.removeValue(forKey: conversationId)
      memberCache.invalidateMessages(conversationID: conversationId)
    case .groupMetadataUpdated(let conversationId):
      invalidate(conversationID: conversationId)
    case .conversationsUpdated:
      clear()
    default:
      break
    }
  }

  /// Hydrates `acceptedConversations` using bounded-concurrency FFI batch reads on `coordinator`.
  func hydrate(
    acceptedConversations: [MLSConversationModel],
    rawUpdatedAtMsByConvoID: [String: Int64],
    rawLastSeqByConvoID: [String: Int64] = [:],
    userDID: String,
    deletedForMe: MLSDeletedForMe?,
    coordinator: MLSClientCoordinator,
    maxConcurrentReads: Int = MLSClientCoordinator.defaultBatchReadConcurrency
  ) async -> HydratedConversationList {
    attach(memberCache: coordinator.memberCache, accountDID: userDID)
    return await hydrate(
      acceptedConversations: acceptedConversations,
      rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
      rawLastSeqByConvoID: rawLastSeqByConvoID,
      userDID: userDID,
      deletedForMe: deletedForMe,
      maxConcurrentReads: maxConcurrentReads,
      listMessagesBatch: { ids, beforeSeq, limit, cap in
        await coordinator.listMessagesBatch(
          conversationIds: ids,
          beforeSeq: beforeSeq,
          limit: limit,
          maxConcurrentReads: cap
        )
      },
      listMessagesPage: { convoID, beforeSeq, limit in
        try await coordinator.listMessages(
          conversationId: convoID,
          beforeSeq: beforeSeq,
          limit: limit
        )
      },
      listMembersBatch: { ids, cap in
        await coordinator.listMembersBatch(
          conversationIds: ids,
          maxConcurrentReads: cap
        )
      }
    )
  }

  /// Legacy single-conversation closure overload preserved for unit tests and callers
  /// supplying custom per-conversation closures.
  func hydrate(
    acceptedConversations: [MLSConversationModel],
    rawUpdatedAtMsByConvoID: [String: Int64],
    rawLastSeqByConvoID: [String: Int64] = [:],
    userDID: String,
    deletedForMe: MLSDeletedForMe?,
    listMessages: (String, Int64?, UInt32) async throws -> [MLSMessageRow],
    listMembers: (String) async throws -> [String]
  ) async -> HydratedConversationList {
    await hydrate(
      acceptedConversations: acceptedConversations,
      rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
      rawLastSeqByConvoID: rawLastSeqByConvoID,
      userDID: userDID,
      deletedForMe: deletedForMe,
      maxConcurrentReads: MLSClientCoordinator.defaultBatchReadConcurrency,
      listMessagesBatch: { ids, beforeSeq, limit, _ in
        var fetched: [String: [MLSMessageRow]] = [:]
        fetched.reserveCapacity(ids.count)
        for id in ids {
          guard !Task.isCancelled else { break }
          fetched[id] = (try? await listMessages(id, beforeSeq, limit)) ?? []
        }
        return fetched
      },
      listMessagesPage: listMessages,
      listMembersBatch: { ids, _ in
        var fetched: [String: [String]] = [:]
        fetched.reserveCapacity(ids.count)
        for id in ids {
          guard !Task.isCancelled else { break }
          fetched[id] = (try? await listMembers(id)) ?? []
        }
        return fetched
      }
    )
  }

  /// Hydrates `acceptedConversations`, reusing cached summaries/members and fetching all
  /// uncached messages and members through the bounded-concurrency batch closures.
  func hydrate(
    acceptedConversations: [MLSConversationModel],
    rawUpdatedAtMsByConvoID: [String: Int64],
    rawLastSeqByConvoID: [String: Int64] = [:],
    userDID: String,
    deletedForMe: MLSDeletedForMe?,
    maxConcurrentReads: Int = MLSClientCoordinator.defaultBatchReadConcurrency,
    listMessagesBatch: ([String], Int64?, UInt32, Int) async -> [String: [MLSMessageRow]],
    listMessagesPage: (String, Int64?, UInt32) async throws -> [MLSMessageRow],
    listMembersBatch: ([String], Int) async -> [String: [String]]
  ) async -> HydratedConversationList {
    resetIfNeeded(for: userDID)
    let deletionMarks = deletedForMe?.currentMarks() ?? [:]
    let activeIDs = Set(acceptedConversations.map(\.conversationID))

    if summariesByConvoID.count > activeIDs.count + 16 {
      summariesByConvoID = summariesByConvoID.filter { activeIDs.contains($0.key) }
    }
    memberCache.prune(keeping: activeIDs)

    struct PendingHydration {
      let conversation: MLSConversationModel
      let updatedAtMs: Int64
      let lastSeq: Int64
      let memberVersion: MemberVersion
      let deletedAtSeconds: Double?
    }

    var resolvedSummaries: [String: CachedSummary] = [:]
    resolvedSummaries.reserveCapacity(acceptedConversations.count)
    var pending: [PendingHydration] = []
    var seenPendingIDs = Set<String>()

    for conversation in acceptedConversations {
      let convoID = conversation.conversationID
      let updatedAtMs = rawUpdatedAtMsByConvoID[convoID]
        ?? Int64((conversation.updatedAt.timeIntervalSince1970 * 1_000.0).rounded())
      let lastSeq = rawLastSeqByConvoID[convoID] ?? 0
      let deletedAtSeconds = deletionMarks[convoID]
      let summaryVersion = SummaryVersion(
        groupID: conversation.groupID,
        updatedAtMs: updatedAtMs,
        lastSeq: lastSeq,
        epoch: conversation.epoch,
        generation: conversation.generation,
        deletedAtSeconds: deletedAtSeconds
      )
      let memberVersion = MemberVersion(
        groupID: conversation.groupID,
        epoch: conversation.epoch,
        generation: conversation.generation
      )

      if let cached = summariesByConvoID[convoID],
         cached.summaryVersion == summaryVersion,
         cached.memberVersion == memberVersion
      {
        resolvedSummaries[convoID] = cached
      } else if seenPendingIDs.insert(convoID).inserted {
        pending.append(
          PendingHydration(
            conversation: conversation,
            updatedAtMs: updatedAtMs,
            lastSeq: lastSeq,
            memberVersion: memberVersion,
            deletedAtSeconds: deletedAtSeconds
          )
        )
      }
    }

    if !pending.isEmpty && !Task.isCancelled {
      let messageLimit: UInt32 = 20
      let fetchedMessagesByID = await listMessagesBatch(
        pending.map(\.conversation.conversationID),
        nil,
        messageLimit,
        maxConcurrentReads
      )

      if !Task.isCancelled {
        struct DecodedPending {
          let item: PendingHydration
          let rawCount: Int
          let recentMessages: [MLSMessageModel]
          let isHidden: Bool
        }

        var decodedItems: [DecodedPending] = []
        decodedItems.reserveCapacity(pending.count)
        var uncachedMemberIDs: [String] = []

        for item in pending {
          guard !Task.isCancelled else { break }
          let convoID = item.conversation.conversationID
          let messageRows = fetchedMessagesByID[convoID] ?? []
          let recentMessages = messageRows.map { MLSMessageModel(row: $0, currentUserDID: userDID) }

          let isHidden: Bool
          if let deletedForMe, item.deletedAtSeconds != nil {
            isHidden = await deletedForMe.isHidden(convoID, newestFirst: recentMessages) { beforeSeq in
              try await listMessagesPage(convoID, beforeSeq, 100)
                .map { MLSMessageModel(row: $0, currentUserDID: userDID) }
            }
          } else {
            isHidden = false
          }

          if !isHidden,
             memberCache.members(for: convoID, version: item.memberVersion) == nil
          {
            uncachedMemberIDs.append(convoID)
          }

          decodedItems.append(
            DecodedPending(
              item: item,
              rawCount: messageRows.count,
              recentMessages: recentMessages,
              isHidden: isHidden
            )
          )
        }

        let fetchedMembersByID: [String: [String]]
        if !uncachedMemberIDs.isEmpty && !Task.isCancelled {
          fetchedMembersByID = await listMembersBatch(uncachedMemberIDs, maxConcurrentReads)
        } else {
          fetchedMembersByID = [:]
        }

        if !Task.isCancelled {
          for decoded in decodedItems {
            let item = decoded.item
            let conversation = item.conversation
            let convoID = conversation.conversationID
            let isHidden = decoded.isHidden

            // Re-read post-check mark in case a restoring message cleared the deletion timestamp.
            let effectiveDeletedAt = isHidden ? item.deletedAtSeconds : nil
            let effectiveVersion = SummaryVersion(
              groupID: conversation.groupID,
              updatedAtMs: item.updatedAtMs,
              lastSeq: item.lastSeq,
              epoch: conversation.epoch,
              generation: conversation.generation,
              deletedAtSeconds: effectiveDeletedAt
            )

            let recentSenders = isHidden ? [] : decoded.recentMessages.map(\.senderID)
            let resolvedMembers: [MLSMemberModel]
            if isHidden {
              resolvedMembers = []
            } else {
              let sendersVersion = MLSConversationMemberCache.RecentSendersVersion(
                groupID: conversation.groupID,
                updatedAtMs: item.updatedAtMs,
                lastSeq: item.lastSeq,
                epoch: conversation.epoch,
                generation: conversation.generation
              )
              memberCache.setRecentSenders(
                recentSenders,
                for: convoID,
                version: sendersVersion,
                coveredLimit: messageLimit,
                isComplete: decoded.rawCount < Int(messageLimit)
              )

              let groupMembers: [String]
              if let cachedMembers = memberCache.members(for: convoID, version: item.memberVersion) {
                groupMembers = cachedMembers
              } else {
                let fetched = fetchedMembersByID[convoID] ?? []
                if !fetched.isEmpty {
                  memberCache.setMembers(fetched, for: convoID, version: item.memberVersion)
                }
                groupMembers = fetched
              }

              let memberDIDs = MLSConversationListMembers.memberDIDs(
                groupMembers: groupMembers,
                recentSenders: recentSenders
              )
              let fixedTime = conversation.updatedAt
              resolvedMembers = memberDIDs.map { memberDID in
                MLSMemberModel(
                  memberID: "\(convoID):\(memberDID)",
                  conversationID: convoID,
                  currentUserDID: userDID,
                  did: memberDID,
                  addedAt: fixedTime,
                  updatedAt: fixedTime
                )
              }
            }

            let built = CachedSummary(
              summaryVersion: effectiveVersion,
              memberVersion: item.memberVersion,
              isHidden: isHidden,
              latestActivity: decoded.recentMessages.first?.timestamp,
              lastMessage: isHidden ? nil : Self.extractLastMessagePreview(from: decoded.recentMessages),
              recentSenders: recentSenders,
              resolvedMembers: resolvedMembers
            )
            summariesByConvoID[convoID] = built
            resolvedSummaries[convoID] = built
          }
        }
      }
    }

    var canonicalMembersByConvoID: [String: [MLSMemberModel]] = [:]
    canonicalMembersByConvoID.reserveCapacity(acceptedConversations.count)
    var unreadCounts: [String: Int] = [:]
    unreadCounts.reserveCapacity(acceptedConversations.count)
    var canonicalLastMessages: [String: MLSLastMessagePreview] = [:]
    canonicalLastMessages.reserveCapacity(acceptedConversations.count)
    var canonicalLatestActivity: [String: Date] = [:]
    canonicalLatestActivity.reserveCapacity(acceptedConversations.count)
    var deletedForMeIDs = Set<String>()

    for conversation in acceptedConversations {
      let convoID = conversation.conversationID
      guard let summary = resolvedSummaries[convoID] else { continue }

      if summary.isHidden {
        deletedForMeIDs.insert(convoID)
        continue
      }

      unreadCounts[convoID] = conversation.unreadCount
      if let activity = summary.latestActivity {
        canonicalLatestActivity[convoID] = activity
      }
      if let preview = summary.lastMessage {
        canonicalLastMessages[convoID] = preview
      }
      canonicalMembersByConvoID[convoID] = summary.resolvedMembers
    }

    var indexedOrder: [(index: Int, date: Date, convo: MLSConversationModel)] = []
    indexedOrder.reserveCapacity(acceptedConversations.count)
    var seenConvoIDs = Set<String>(minimumCapacity: acceptedConversations.count)
    for (idx, convo) in acceptedConversations.enumerated() {
      let id = convo.conversationID
      guard !deletedForMeIDs.contains(id), seenConvoIDs.insert(id).inserted else { continue }
      indexedOrder.append((idx, canonicalLatestActivity[id] ?? convo.createdAt, convo))
    }
    indexedOrder.sort { lhs, rhs in
      if lhs.date != rhs.date { return lhs.date > rhs.date }
      return lhs.index < rhs.index
    }
    let sortedConversations = indexedOrder.map(\.convo)

    return HydratedConversationList(
      conversations: sortedConversations,
      membersByConvoID: canonicalMembersByConvoID,
      unreadCounts: unreadCounts,
      lastMessages: canonicalLastMessages,
      latestActivity: canonicalLatestActivity
    )
  }

  static func extractLastMessagePreview(from recentMessages: [MLSMessageModel]) -> MLSLastMessagePreview? {
    for message in recentMessages {
      guard let payload = message.parsedPayload() else { continue }
      switch payload.messageType {
      case .text, .system:
        if let plaintext = payload.text, !plaintext.isEmpty {
          return MLSLastMessagePreview(
            senderDID: message.senderID,
            text: plaintext,
            isSystemMessage: payload.messageType == .system
          )
        } else if case .some(.image(_)) = payload.embed {
          return MLSLastMessagePreview(
            senderDID: message.senderID,
            text: String(localized: "Sent a photo", comment: "Conversation list preview when the last message is a photo")
          )
        } else {
          continue
        }
      case .reaction:
        return MLSLastMessagePreview(
          senderDID: message.senderID,
          text: String(localized: "Reacted to a message", comment: "Conversation list preview when the last activity is an emoji reaction")
        )
      case .readReceipt, .typing, .adminRoster, .adminAction, .deliveryAck, .recoveryRequest,
           .edit, .unknown:
        continue
      }
    }
    return nil
  }
}
