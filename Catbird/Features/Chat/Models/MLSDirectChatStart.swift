import CatbirdMLSCore
import Foundation

/// Starts a one-to-one encrypted chat and delivers the text typed for it.
///
/// A new one-to-one chat begins as a request, and the request itself carries the first
/// message; nothing else can be sent until the other person accepts. Sending the text as a
/// separate message straight after creating the request is refused by the delivery service.
/// That used to surface as "Couldn't start the encrypted chat" although the request had
/// gone out, and the request carried a placeholder instead of what was typed.
enum MLSDirectChatStart {
  /// What became of the typed text.
  enum Delivery: Equatable, Sendable {
    /// It went out inside the request.
    case sentWithRequest
    /// It was sent as an ordinary message into a chat that is already open.
    case sentAsMessage
    /// A request you sent this person earlier is still waiting, and it carries other text.
    case earlierRequestWaiting
    /// This person's request to you is waiting for your answer.
    case theirRequestWaiting

    /// Whether the other person will receive the text.
    var delivered: Bool { self == .sentWithRequest || self == .sentAsMessage }

    /// What to tell the user when the text was not delivered.
    var notice: String? {
      switch self {
      case .sentWithRequest, .sentAsMessage:
        return nil
      case .earlierRequestWaiting:
        return String(
          localized: "You’ve already sent this person a request. You can send more messages once they accept it.",
          comment: "Notice when an outgoing encrypted chat request is already pending for this recipient"
        )
      case .theirRequestWaiting:
        return String(
          localized: "This person has sent you a request. Accept it in Requests to reply.",
          comment: "Notice when an incoming encrypted chat request from this recipient is awaiting acceptance"
        )
      }
    }
  }

  struct Outcome: Sendable {
    let conversationID: String
    let delivery: Delivery
    /// The message that carries the text, when it was delivered.
    let messageID: String?
    let sentAtMs: Int64?
  }

  /// The part of a request the decision needs.
  struct RequestState: Equatable, Sendable {
    let consent: String
    let openingText: String?
  }

  enum Plan: Equatable, Sendable {
    /// The request that now exists carries the text; send nothing more.
    case carriedByRequest
    /// The chat is open; send the text as a message.
    case sendMessage
    case earlierRequestWaiting
    case theirRequestWaiting
  }

  /// Decides what to do with `typedText` once the conversation exists.
  ///
  /// `request` is the request for that conversation, or nil when it has none (a chat that
  /// was accepted long ago, or was never a request).
  static func plan(typedText: String, request: RequestState?) -> Plan {
    guard let request else { return .sendMessage }
    switch request.consent {
    case "outgoingPending", "outgoing_pending":
      let typed = typedText.trimmingCharacters(in: .whitespacesAndNewlines)
      let carried = request.openingText?.trimmingCharacters(in: .whitespacesAndNewlines)
      return carried == typed ? .carriedByRequest : .earlierRequestWaiting
    case "incomingPending", "incoming_pending":
      return .theirRequestWaiting
    default:
      return .sendMessage
    }
  }

  /// Lightweight snapshot used to locate an existing 1:1 direct conversation with a peer.
  struct DirectConversationCandidate: Equatable, Sendable {
    let conversationID: String
    let title: String?
    let updatedAtMs: Int64
    let memberDIDs: [String]
  }

  /// Returns `true` when the delivery service refused creation because a direct conversation
  /// with this recipient already exists.
  static func isExistingDirectError(_ error: Error) -> Bool {
    if case let MlsError.InvalidState(message) = error {
      if ChatFailureMessage.serviceRefusalCode(in: message) == "ExistingDirect" {
        return true
      }
      return message.contains("ExistingDirect")
    }
    return String(describing: error).contains("ExistingDirect")
  }

  /// Picks the existing direct conversation ID for `recipientDID` from local requests and
  /// conversations, preferring active requests and untitled 1:1 conversations where this account
  /// is still a member.
  static func findExistingDirectConversationID(
    recipientDID: String,
    currentUserDID: String,
    requests: [CatbirdMLSCore.RequestRow],
    conversations: [DirectConversationCandidate]
  ) -> String? {
    let activeRequests = requests.filter { request in
      let consent = request.consent.lowercased()
      guard consent != "declined", consent != "closed" else { return false }
      return MLSCredentialBinding.isSameAccount(request.senderDid, as: recipientDID)
        || MLSCredentialBinding.isSameAccount(request.recipientDid, as: recipientDID)
    }
    if let matchedRequest = activeRequests.max(by: { $0.updatedAtMs < $1.updatedAtMs }) {
      return matchedRequest.conversationId
    }

    let matchingOneToOne = conversations.filter { convo in
      var hasSelf = false
      var others = Set<String>()
      for memberDID in convo.memberDIDs {
        if MLSCredentialBinding.isSameAccount(memberDID, as: currentUserDID) {
          hasSelf = true
          continue
        }
        let root = MLSCredentialBinding.credentialRootDID(memberDID)
        let normalized = (root.isEmpty ? memberDID : root).lowercased()
        if !normalized.isEmpty {
          others.insert(normalized)
        }
      }
      guard hasSelf, others.count == 1, let solePeer = others.first else { return false }
      return MLSCredentialBinding.isSameAccount(solePeer, as: recipientDID)
    }

    let untitled = matchingOneToOne.filter {
      ($0.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    if let newestUntitled = untitled.max(by: { $0.updatedAtMs < $1.updatedAtMs }) {
      return newestUntitled.conversationID
    }
    return matchingOneToOne.max(by: { $0.updatedAtMs < $1.updatedAtMs })?.conversationID
  }

  /// Creates the request (or finds the existing chat) with `recipientDID` and delivers `text`.
  static func start(
    coordinator: MLSClientCoordinator,
    sequencerDID: String,
    recipientDID: String,
    text: String
  ) async throws -> Outcome {
    // A device still waiting for another of the account's devices to approve it is refused
    // by the delivery service before any request exists. That refusal comes back as a
    // generic conflict, so ask the engine first and say what is actually wrong.
    if await isAwaitingApproval(coordinator) {
      throw MlsError.PendingDeviceAccess(message: "DevicePendingApproval")
    }
    let conversationID: String
    do {
      let created = try await coordinator.createGroup(
        conversationId: UUID().uuidString.lowercased(),
        sequencerDid: sequencerDID,
        memberDids: [recipientDID],
        // A title would make this a two-person group, not a request.
        title: nil,
        // The engine sends this as the request's encrypted first message.
        description: text
      )
      conversationID = created.conversationId
    } catch {
      guard isExistingDirectError(error),
            let existingID = await resolveExistingDirectConversationID(
              coordinator: coordinator,
              recipientDID: recipientDID
            )
      else {
        throw error
      }
      conversationID = existingID
    }
    let request = ((try? await coordinator.listRequests()) ?? []).first {
      $0.conversationId == conversationID
    }
    let state = request.map { RequestState(consent: $0.consent, openingText: $0.previewText) }

    switch plan(typedText: text, request: state) {
    case .carriedByRequest:
      return Outcome(
        conversationID: conversationID,
        delivery: .sentWithRequest,
        messageID: request?.firstMessageId,
        sentAtMs: request?.updatedAtMs
      )
    case .sendMessage:
      let row = try await coordinator.sendMessage(conversationId: conversationID, text: text)
      return Outcome(
        conversationID: conversationID,
        delivery: .sentAsMessage,
        messageID: row.messageId,
        sentAtMs: row.createdAtMs
      )
    case .earlierRequestWaiting:
      return Outcome(
        conversationID: conversationID, delivery: .earlierRequestWaiting, messageID: nil, sentAtMs: nil)
    case .theirRequestWaiting:
      return Outcome(
        conversationID: conversationID, delivery: .theirRequestWaiting, messageID: nil, sentAtMs: nil)
    }
  }

  /// Resolves an existing direct conversation with `recipientDID` from local SQLite first,
  /// syncing once only if the existing conversation is not yet present locally.
  private static func resolveExistingDirectConversationID(
    coordinator: MLSClientCoordinator,
    recipientDID: String
  ) async -> String? {
    if let local = await lookupLocalExistingDirectConversationID(
      coordinator: coordinator,
      recipientDID: recipientDID
    ) {
      return local
    }
    _ = try? await coordinator.sync()
    return await lookupLocalExistingDirectConversationID(
      coordinator: coordinator,
      recipientDID: recipientDID
    )
  }

  @MainActor
  private static func lookupLocalExistingDirectConversationID(
    coordinator: MLSClientCoordinator,
    recipientDID: String
  ) async -> String? {
    let currentUserDID = coordinator.accountDid
    let requests = (try? await coordinator.listRequests()) ?? []
    if let requestMatch = findExistingDirectConversationID(
      recipientDID: recipientDID,
      currentUserDID: currentUserDID,
      requests: requests,
      conversations: []
    ) {
      return requestMatch
    }

    let rows = (try? await coordinator.listConversations(limit: 200)) ?? []
    return await lookupExistingDirectConversationID(
      recipientDID: recipientDID,
      currentUserDID: currentUserDID,
      requests: requests,
      rows: rows,
      memberCache: coordinator.memberCache,
      fetchMembersBatch: { uncachedIDs in
        await coordinator.listMembersBatch(conversationIds: uncachedIDs)
      }
    )
  }

  /// Resolves an existing direct conversation ID for `recipientDID` using `memberCache`
  /// first and batch-fetching any uncached rows concurrently.
  @MainActor
  static func lookupExistingDirectConversationID(
    recipientDID: String,
    currentUserDID: String,
    requests: [CatbirdMLSCore.RequestRow],
    rows: [MLSConversationRow],
    memberCache: MLSConversationMemberCache,
    fetchMembersBatch: ([String]) async -> [String: [String]]
  ) async -> String? {
    if let requestMatch = findExistingDirectConversationID(
      recipientDID: recipientDID,
      currentUserDID: currentUserDID,
      requests: requests,
      conversations: []
    ) {
      return requestMatch
    }

    memberCache.resetIfNeeded(for: currentUserDID)
    guard !rows.isEmpty, !Task.isCancelled else { return nil }

    var uncachedRows: [MLSConversationRow] = []
    for row in rows {
      let version = MLSConversationMemberCache.MemberVersion(row: row)
      if memberCache.members(for: row.conversationId, version: version) == nil {
        uncachedRows.append(row)
      }
    }

    if !uncachedRows.isEmpty {
      guard !Task.isCancelled else { return nil }
      let fetched = await fetchMembersBatch(uncachedRows.map(\.conversationId))
      guard !Task.isCancelled else { return nil }
      for row in uncachedRows {
        if let members = fetched[row.conversationId], !members.isEmpty {
          memberCache.setMembers(
            members,
            for: row.conversationId,
            version: MLSConversationMemberCache.MemberVersion(row: row)
          )
        }
      }
    }

    let indexedConvoIDs = memberCache.conversationIDs(forPeerDID: recipientDID)
    guard !indexedConvoIDs.isEmpty else { return nil }

    var candidates: [DirectConversationCandidate] = []
    candidates.reserveCapacity(indexedConvoIDs.count)
    for row in rows where indexedConvoIDs.contains(row.conversationId) {
      let version = MLSConversationMemberCache.MemberVersion(row: row)
      guard let members = memberCache.members(for: row.conversationId, version: version) else {
        continue
      }
      candidates.append(
        DirectConversationCandidate(
          conversationID: row.conversationId,
          title: row.title,
          updatedAtMs: row.updatedAtMs,
          memberDIDs: members
        )
      )
    }

    return findExistingDirectConversationID(
      recipientDID: recipientDID,
      currentUserDID: currentUserDID,
      requests: requests,
      conversations: candidates
    )
  }

  /// Whether this device is enrolled but not yet approved by another of the account's
  /// devices. An engine that cannot answer is treated as approved, so the attempt goes ahead
  /// and the service decides.
  static func isAwaitingApproval(_ coordinator: MLSClientCoordinator) async -> Bool {
    (try? await coordinator.isDevicePendingApproval()) ?? false
  }
}
