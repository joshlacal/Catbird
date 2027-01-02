import CatbirdMLSCore
import Foundation
import Petrel

// MARK: - Unified Inbox Message Search

/// Captures scene and session ownership when selecting an inbox message search result.
struct ChatMessageSelectionContext: Sendable {
  let sceneID: UUID
  let accountDID: String
  let isSceneInvalidated: Bool
  let expectedGeneration: Int?

  init(
    sceneID: UUID,
    accountDID: String,
    isSceneInvalidated: Bool = false,
    expectedGeneration: Int? = nil
  ) {
    self.sceneID = sceneID
    self.accountDID = accountDID
    self.isSceneInvalidated = isSceneInvalidated
    self.expectedGeneration = expectedGeneration
  }
}

extension ChatTabSessionController {
  func clearInboxMessageSearch() {
    messageSearchResults = []
    isSearchingMessages = false
  }

  func clearPendingMessageJumps() {
    jumpTargetStore.discard(sceneID: jumpSceneID)
  }

  /// Stages a scene-, account-, and transport-scoped jump target for a selected search result,
  /// discarding stale callbacks from invalidated scenes or previous account sessions.
  @discardableResult
  func selectMessageSearchResult(
    _ result: ChatInboxMessageSearchResult,
    context: ChatMessageSelectionContext,
    onSelect: ((ChatInboxMessageSearchResult) -> Void)? = nil
  ) -> Bool {
    guard !context.isSceneInvalidated, !context.accountDID.isEmpty else {
      return false
    }
    if let expectedGeneration = context.expectedGeneration,
      expectedGeneration != accountSessionGeneration
    {
      return false
    }
    if let activeAccountDID = mlsController.accountDID,
      !activeAccountDID.isEmpty,
      activeAccountDID != context.accountDID
    {
      return false
    }
    if !result.accountDID.isEmpty, result.accountDID != context.accountDID {
      return false
    }
    if jumpSceneID != context.sceneID {
      bindScene(id: context.sceneID)
    }
    let scope = ChatMessageJumpScope(
      sceneID: context.sceneID,
      accountDID: context.accountDID,
      transport: result.transport,
      conversationID: result.conversationID
    )
    jumpTargetStore.setPendingJump(
      for: scope,
      messageID: result.messageID,
      seq: result.seq
    )
    if let onSelect {
      onSelect(result)
    } else {
      selectedConvoId = result.conversationID
    }
    return true
  }

  /// Searches local MLS FTS5 messages and cached Bluesky DM messages for the unified inbox
  /// `Messages` section without triggering any network crawl.
  func runInboxMessageSearch(query: String, appState: AppState) async {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      clearInboxMessageSearch()
      return
    }

    let expectedUserDID = appState.userDID
    let expectedGeneration = accountSessionGeneration
    isSearchingMessages = true

    try? await Task.sleep(for: .milliseconds(150))
    guard
      !Task.isCancelled,
      appState.userDID == expectedUserDID,
      accountSessionGeneration == expectedGeneration
    else {
      return
    }

    let mlsHits = await searchMLSMessages(query: trimmed, appState: appState)
    guard
      !Task.isCancelled,
      appState.userDID == expectedUserDID,
      accountSessionGeneration == expectedGeneration
    else {
      return
    }

    let blueskyHits = searchCachedBlueskyMessages(query: trimmed, appState: appState)

    var combined = mlsHits + blueskyHits
    combined.sort { lhs, rhs in
      if lhs.sentAt != rhs.sentAt {
        return lhs.sentAt > rhs.sentAt
      }
      return lhs.id < rhs.id
    }
    if combined.count > 50 {
      combined = Array(combined.prefix(50))
    }

    messageSearchResults = combined
    isSearchingMessages = false
  }

  private func searchMLSMessages(
    query: String,
    appState: AppState
  ) async -> [ChatInboxMessageSearchResult] {
    guard appState.isMLSRuntimeAllowed, let mlsCoordinator = appState.mlsCoordinator else {
      return []
    }
    let ftsResults: [MLSMessageSearchResult]
    do {
      ftsResults = try await mlsCoordinator.searchMessages(
        query: query,
        conversationId: nil,
        limit: 40
      )
    } catch {
      return []
    }
    guard !ftsResults.isEmpty else { return [] }

    let mlsLookup = makeMLSConversationLookup(currentUserDID: appState.userDID)
    return ftsResults.map { hit in
      let meta = mlsLookup[hit.conversationId]
      let title =
        meta?.title
        ?? channelSearchTitle(conversationID: hit.conversationId, appState: appState)
        ?? String(
          localized: "Encrypted Chat",
          comment: "Fallback conversation title in unified inbox message search"
        )
      let senderName: String
      if MLSCredentialBinding.isSameAccount(hit.senderDid, as: appState.userDID) {
        senderName = String(localized: "You", comment: "Sender label for current user's own message")
      } else {
        senderName =
          meta?.senderNames[hit.senderDid]
          ?? String(
            localized: "Member",
            comment: "Fallback sender label in unified inbox message search"
          )
      }
      return ChatInboxMessageSearchResult(
        accountDID: appState.userDID,
        messageID: hit.messageId,
        conversationID: hit.conversationId,
        isMLS: true,
        conversationTitle: title,
        senderName: senderName,
        sentAt: Date(timeIntervalSince1970: TimeInterval(hit.createdAtMs) / 1000.0),
        snippet: hit.snippet,
        query: query,
        seq: hit.seq
      )
    }
  }

  /// Workspace channels are left out of the conversation list, so their names come from the
  /// workspace that owns them.
  private func channelSearchTitle(conversationID: String, appState: AppState) -> String? {
    guard
      let context = appState.workspaceStore.channelContext(for: conversationID)
        ?? appState.effectiveMLSAppState.workspaceStore.channelContext(for: conversationID)
    else { return nil }
    return "#\(context.channel.name) · \(context.workspace.displayName)"
  }

  private func searchCachedBlueskyMessages(
    query: String,
    appState: AppState
  ) -> [ChatInboxMessageSearchResult] {
    let originalMessagesMap = appState.chatManager.originalMessagesMap
    guard !originalMessagesMap.isEmpty else { return [] }

    let convoLookup = makeBlueskyConversationLookup()
    var results: [ChatInboxMessageSearchResult] = []
    results.reserveCapacity(16)

    for (convoID, messagesByID) in originalMessagesMap {
      let convo = convoLookup[convoID]
      let title =
        convo?.displayTitle(currentUserDID: appState.userDID)
        ?? String(
          localized: "Direct Message",
          comment: "Fallback conversation title for a Bluesky DM in inbox message search"
        )
      for message in messagesByID.values {
        guard
          message.text.range(
            of: query,
            options: [.caseInsensitive, .diacriticInsensitive]
          ) != nil
        else {
          continue
        }
        let senderDID = message.sender.did.didString()
        let senderName = resolveBlueskySenderName(
          senderDID: senderDID,
          conversation: convo,
          currentUserDID: appState.userDID
        )
        results.append(
          ChatInboxMessageSearchResult(
            accountDID: appState.userDID,
            messageID: message.id,
            conversationID: convoID,
            isMLS: false,
            conversationTitle: title,
            senderName: senderName,
            sentAt: message.sentAt.date,
            snippet: ChatInboxMessageSearchResult.makeSnippet(from: message.text, query: query),
            query: query
          )
        )
      }
    }
    return results
  }

  private struct MLSConversationLookupEntry {
    let title: String
    let senderNames: [String: String]
  }

  private func makeMLSConversationLookup(
    currentUserDID: String
  ) -> [String: MLSConversationLookupEntry] {
    var lookup: [String: MLSConversationLookupEntry] = [:]
    for item in coordinator.conversations {
      guard case .mls(let convo, let participants, _, _, _, _) = item else { continue }
      var senderNames: [String: String] = [:]
      for participant in participants {
        if let display = participant.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
          !display.isEmpty
        {
          senderNames[participant.id] = display
        } else if !participant.handle.isEmpty && !participant.handle.hasPrefix("did:") {
          senderNames[participant.id] = "@\(participant.handle)"
        }
      }
      let title = resolvedMLSConversationTitle(
        convo: convo,
        participants: participants,
        currentUserDID: currentUserDID
      )
      lookup[convo.conversationID] = MLSConversationLookupEntry(
        title: title,
        senderNames: senderNames
      )
    }
    return lookup
  }

  private func resolvedMLSConversationTitle(
    convo: MLSConversationModel,
    participants: [MLSParticipantViewModel],
    currentUserDID: String
  ) -> String {
    if let explicit = convo.title?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
      return explicit
    }
    let others = participants.filter {
      !MLSCredentialBinding.isSameAccount($0.id, as: currentUserDID)
    }
    let names = others.compactMap { participant -> String? in
      if let display = participant.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
        !display.isEmpty
      {
        return display
      }
      if !participant.handle.isEmpty && !participant.handle.hasPrefix("did:") {
        return "@\(participant.handle)"
      }
      return nil
    }
    if !names.isEmpty {
      return names.joined(separator: ", ")
    }
    return String(
      localized: "Encrypted Chat",
      comment: "Fallback conversation title in unified inbox message search"
    )
  }

  private func makeBlueskyConversationLookup() -> [String: ChatBskyConvoDefs.ConvoView] {
    var lookup: [String: ChatBskyConvoDefs.ConvoView] = [:]
    for item in coordinator.conversations {
      if case .bluesky(let convo) = item {
        lookup[convo.id] = convo
      }
    }
    return lookup
  }

  private func resolveBlueskySenderName(
    senderDID: String,
    conversation: ChatBskyConvoDefs.ConvoView?,
    currentUserDID: String
  ) -> String {
    if senderDID == currentUserDID {
      return String(localized: "You", comment: "Sender label for current user's own message")
    }
    if let member = conversation?.members.first(where: { $0.did.didString() == senderDID }) {
      if let display = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
        !display.isEmpty
      {
        return display
      }
      return "@\(member.handle.description)"
    }
    return String(localized: "Member", comment: "Fallback sender label in unified inbox message search")
  }
}
