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

  // MARK: - Unread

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
    return channelIDs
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
