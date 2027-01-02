import CatbirdMLSCore
import CryptoKit
import Foundation

/// Joining that waits on an admin, and leaving.
extension WorkspaceStore {
  /// How often a refresh asks the hosts again about requests that are still waiting.
  static let pendingJoinRetryInterval: TimeInterval = 60

  nonisolated static func pendingJoinsKey(accountDID: String) -> String {
    let digest = SHA256.hash(data: Data(accountDID.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    return "blue.catbird.workspaces.pendingJoins.\(digest)"
  }

  func loadPendingJoins(accountDID: String, defaults: UserDefaults = .standard) {
    pendingJoinIdentifiers = defaults.stringArray(forKey: Self.pendingJoinsKey(accountDID: accountDID)) ?? []
  }

  func rememberPendingJoin(_ typed: String, accountDID: String, defaults: UserDefaults = .standard) {
    let identifier = WorkspaceOperations.joinIdentifier(typed)
    guard !identifier.isEmpty, !pendingJoinIdentifiers.contains(identifier) else { return }
    pendingJoinIdentifiers.append(identifier)
    defaults.set(pendingJoinIdentifiers, forKey: Self.pendingJoinsKey(accountDID: accountDID))
  }

  func forgetPendingJoin(_ typed: String, accountDID: String, defaults: UserDefaults = .standard) {
    let identifier = WorkspaceOperations.joinIdentifier(typed)
    guard pendingJoinIdentifiers.contains(identifier) else { return }
    pendingJoinIdentifiers.removeAll { $0 == identifier }
    defaults.set(pendingJoinIdentifiers, forKey: Self.pendingJoinsKey(accountDID: accountDID))
  }

  /// Asks again for each workspace still waiting on approval. Once an admin has approved, the
  /// same request completes the join, so the workspace appears without typing its handle again.
  func retryPendingJoins(appState: AppState, now: Date = Date()) async {
    let accountDID = appState.userDID
    if pendingJoinIdentifiers.isEmpty { loadPendingJoins(accountDID: accountDID) }
    guard !pendingJoinIdentifiers.isEmpty else { return }
    if let last = lastPendingJoinCheck, now.timeIntervalSince(last) < Self.pendingJoinRetryInterval { return }
    lastPendingJoinCheck = now

    for identifier in pendingJoinIdentifiers {
      do {
        let outcome = try await operations.joinWorkspace(appState, identifier, nil)
        guard appState.userDID == accountDID else { return }
        forgetPendingJoin(identifier, accountDID: accountDID)
        applyDiscoveryResult(outcome.discovery)
        if let joined = outcome.joinedWorkspace {
          upsertWorkspace(joined)
          CatbirdFeedback.play(.follow)
        }
      } catch WorkspaceMembershipError.awaitingApproval {
        continue
      } catch {
        logger.info("Pending workspace join not finished: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Leaves `workspace` and goes back to direct messages. False, with a banner, if it failed.
  @discardableResult
  func leaveWorkspace(appState: AppState, workspace: WorkspaceSummary) async -> Bool {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }
    do {
      try await operations.leaveWorkspace(appState, workspace)
      workspaces.removeAll { $0.groupDid == workspace.groupDid }
      if selection == .workspace(workspace.groupDid) { selection = .directMessages }
      await refreshIfPermitted(appState: appState)
      return true
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "leave this workspace", comment: "Error action when leaving a workspace fails.")
      )
      return false
    }
  }

  func workspace(owningConversation conversationID: String) -> WorkspaceSummary? {
    workspaces.first { workspace in
      workspace.channels.contains { $0.conversationId == conversationID }
    }
  }

  /// Selects the workspace whose channel `conversationID` is. False when it is no known channel.
  @discardableResult
  func selectWorkspace(owningConversation conversationID: String) -> Bool {
    guard let workspace = workspace(owningConversation: conversationID) else { return false }
    if selection != .workspace(workspace.groupDid) { selection = .workspace(workspace.groupDid) }
    return true
  }

  // MARK: - Unread

  /// Marks a channel read through its newest stored message. False, with a banner, if that failed.
  @discardableResult
  func markChannelRead(appState: AppState, conversationID: String) async -> Bool {
    let accountDID = appState.userDID
    statusBannerError = nil
    do {
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        throw MlsError.ContextNotInitialized(message: "")
      }
      var newestSeq =
        try await coordinator.listConversations(limit: 200)
        .first { $0.conversationId == conversationID }?.lastSeq ?? 0
      if newestSeq <= 0 {
        newestSeq =
          try await coordinator.listMessages(conversationId: conversationID, beforeSeq: nil, limit: 1)
          .first?.seq ?? 0
      }
      // A channel with nothing stored has nothing to mark.
      if newestSeq > 0 {
        _ = try await coordinator.markConversationRead(
          conversationId: conversationID, readThroughSeq: newestSeq)
        try await coordinator.acknowledgeEntriesUpTo(
          conversationId: conversationID, upToSeq: newestSeq)
        // Other devices learn of this on their next sync if publishing it fails now.
        _ = try? await coordinator.advanceReadState(
          conversationId: conversationID, candidateSeq: UInt64(newestSeq))
      }
      guard appState.userDID == accountDID else { return false }
      clearChannelUnread(conversationID: conversationID)
      channelMentionCounts[conversationID] = nil
      appState.updateMLSUnreadCount()
      appState.stateInvalidationBus.notify(.mlsConversationListChanged)
      return true
    } catch {
      guard appState.userDID == accountDID else { return false }
      logger.error("Failed to mark channel read: \(error.localizedDescription, privacy: .public)")
      statusBannerError = ChatFailureMessage.text(for: error, context: .markAsRead)
      return false
    }
  }

  /// Takes each channel's unread count from the conversation list, which already tracks them.
  func applyChannelUnreadCounts(from counts: some Sequence<(String, Int)>) {
    var next: [String: Int] = [:]
    for (conversationID, count) in counts where count > 0 {
      next[conversationID] = max(next[conversationID] ?? 0, count)
    }
    if next != channelUnreadCounts { channelUnreadCounts = next }
  }

  /// The channel conversation IDs, after taking each channel's unread count from `conversations`.
  /// The conversation list leaves channels out of its own rows, so this is where their counts go.
  func channelIDs(feedingUnreadFrom conversations: [MLSConversationModel]) -> Set<String> {
    let channelIDs = allChannelConversationIDs
    applyChannelUnreadCounts(
      from: conversations.lazy
        .filter { channelIDs.contains($0.conversationID) }
        .map { ($0.conversationID, $0.unreadCount) }
    )
    // Until workspaces have loaded once, fall back to the saved list so channels don't show up as direct
    // messages. After that only the live list counts, so a workspace can't keep a chat hidden once it stops
    // listing it.
    guard lastDiscoveredAt == nil, let boundAccountDID else { return channelIDs }
    return channelIDs.union(settings.knownWorkspaceChannels(for: boundAccountDID))
  }

  /// The unread count for direct messages alone. The app-wide total also counts channels, which
  /// have their own badges on the workspace icons.
  func directMessagesUnread(ofTotal total: Int) -> Int {
    max(0, total - channelUnreadCounts.values.reduce(0, +))
  }

  func clearChannelUnread(conversationID: String) {
    if channelUnreadCounts[conversationID] != nil { channelUnreadCounts[conversationID] = nil }
  }
}
