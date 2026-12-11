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

/// Incremental per-conversation hydration cache for `ChatTabView` and `MacOSChatTabView`.
///
/// Avoids N+1 FFI SQLite `read_tx` storms (`2 * N` calls on every message/event notification):
/// - Unchanged conversations (`updatedAtMs`, `epoch`, `generation`, `deletedAtSeconds` match)
///   reuse their decoded preview and timestamps in O(1) with zero FFI or JSON work.
/// - Group RatchetTree membership (`listMembers`) is cached by `(epoch, generation)` because
///   MLS application messages never mutate group membership without advancing `epoch` or `generation`.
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

  struct MemberVersion: Equatable {
    let groupID: Data
    let epoch: Int64
    let generation: Int64
  }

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
  private var groupMembersByConvoID: [String: (version: MemberVersion, dids: [String])] = [:]

  func resetIfNeeded(for userDID: String) {
    guard accountDID != userDID else { return }
    accountDID = userDID
    summariesByConvoID.removeAll()
    groupMembersByConvoID.removeAll()
  }

  func invalidate(conversationID: String) {
    summariesByConvoID.removeValue(forKey: conversationID)
    groupMembersByConvoID.removeValue(forKey: conversationID)
  }

  func hydrate(
    acceptedConversations: [MLSConversationModel],
    rawUpdatedAtMsByConvoID: [String: Int64],
    rawLastSeqByConvoID: [String: Int64] = [:],
    userDID: String,
    deletedForMe: MLSDeletedForMe?,
    listMessages: (String, Int64?, UInt32) async throws -> [MLSMessageRow],
    listMembers: (String) async throws -> [String]
  ) async -> HydratedConversationList {
    resetIfNeeded(for: userDID)
    let deletionMarks = deletedForMe?.currentMarks() ?? [:]
    let activeIDs = Set(acceptedConversations.map(\.conversationID))

    if summariesByConvoID.count > activeIDs.count + 16 {
      summariesByConvoID = summariesByConvoID.filter { activeIDs.contains($0.key) }
      groupMembersByConvoID = groupMembersByConvoID.filter { activeIDs.contains($0.key) }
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
      let updatedAtMs = rawUpdatedAtMsByConvoID[convoID]
        ?? Int64((conversation.updatedAt.timeIntervalSince1970 * 1_000.0).rounded())
      let lastSeq = rawLastSeqByConvoID[convoID] ?? 0
      let summaryVersion = SummaryVersion(
        groupID: conversation.groupID,
        updatedAtMs: updatedAtMs,
        lastSeq: lastSeq,
        epoch: conversation.epoch,
        generation: conversation.generation,
        deletedAtSeconds: deletionMarks[convoID]
      )

      let memberVersion = MemberVersion(
        groupID: conversation.groupID,
        epoch: conversation.epoch,
        generation: conversation.generation
      )
      let summary: CachedSummary
      if let cached = summariesByConvoID[convoID],
         cached.summaryVersion == summaryVersion,
         cached.memberVersion == memberVersion
      {
        summary = cached
      } else {
        let messageRows = (try? await listMessages(convoID, nil, 20)) ?? []
        let recentMessages = messageRows.map { MLSMessageModel(row: $0, currentUserDID: userDID) }

        let isHidden: Bool
        if let deletedForMe, deletionMarks[convoID] != nil {
          isHidden = await deletedForMe.isHidden(convoID, newestFirst: recentMessages) { beforeSeq in
            try await listMessages(convoID, beforeSeq, 100)
              .map { MLSMessageModel(row: $0, currentUserDID: userDID) }
          }
        } else {
          isHidden = false
        }

        // Re-read post-check mark in case a restoring message cleared the deletion timestamp.
        let effectiveDeletedAt = isHidden ? deletionMarks[convoID] : nil
        let effectiveVersion = SummaryVersion(
          groupID: conversation.groupID,
          updatedAtMs: updatedAtMs,
          lastSeq: lastSeq,
          epoch: conversation.epoch,
          generation: conversation.generation,
          deletedAtSeconds: effectiveDeletedAt
        )

        let recentSenders = isHidden ? [] : recentMessages.map(\.senderID)
        let resolvedMembers: [MLSMemberModel]
        if isHidden {
          resolvedMembers = []
        } else {
          let groupMembers: [String]
          if let cachedMembers = groupMembersByConvoID[convoID], cachedMembers.version == memberVersion {
            groupMembers = cachedMembers.dids
          } else {
            let fetched = (try? await listMembers(convoID)) ?? []
            if !fetched.isEmpty {
              groupMembersByConvoID[convoID] = (memberVersion, fetched)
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
          memberVersion: memberVersion,
          isHidden: isHidden,
          latestActivity: recentMessages.first?.timestamp,
          lastMessage: isHidden ? nil : Self.extractLastMessagePreview(from: recentMessages),
          recentSenders: recentSenders,
          resolvedMembers: resolvedMembers
        )
        summariesByConvoID[convoID] = built
        summary = built
      }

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
