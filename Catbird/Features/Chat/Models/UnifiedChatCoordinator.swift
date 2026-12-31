import CatbirdMLSCore
import Observation
import Petrel

/// Lightweight merge coordinator that combines Bluesky DM and MLS conversation lists
/// into a single array. Bluesky conversations keep the server's most-recent-activity
/// order (ChatManager keeps that order and moves a conversation to the top after a
/// send); MLS conversations are interleaved by their latest activity. Does not own
/// either data source — ChatTabView feeds it from `appState.chatManager` and MLS polling.
@MainActor
@Observable
final class UnifiedChatCoordinator {
  /// Snapshot of Bluesky DM list loading flags so views can sync all three with one observer.
  struct BlueskyLoadSnapshot: Equatable, Sendable {
    var isLoading: Bool = false
    var hasAttemptedLoad: Bool = false
    var lastLoadFailed: Bool = false
  }

  /// Derived unified load status across Bluesky DMs and (when enabled) MLS conversations.
  enum InboxLoadStatus: Equatable, Sendable {
    case loading
    case empty
    case fullFailure(message: String)
    case partialFailure(mlsErrorMessage: String)
    case ready
  }

  private(set) var conversations: [UnifiedConversation] = []
  private(set) var pinnedConversations: [UnifiedConversation] = []
  private(set) var unpinnedConversations: [UnifiedConversation] = []

  /// Ordered pinned conversation IDs for the active account, synced from `ChatInboxTriageStore`.
  var pinnedConversationIDs: [String] = [] {
    didSet {
      guard pinnedConversationIDs != oldValue else { return }
      recompute()
    }
  }

  /// Manually marked-unread conversation IDs for the active account, synced from `ChatInboxTriageStore`.
  var manuallyUnreadConversationIDs: Set<String> = [] {
    didSet {
      guard manuallyUnreadConversationIDs != oldValue else { return }
      recompute()
    }
  }

  /// Set by ChatTabView / MacOSChatContentView from `appState.chatManager.acceptedConversations`
  var blueskyConversations: [ChatBskyConvoDefs.ConvoView] = [] {
    didSet {
      guard blueskyConversations != oldValue else { return }
      recompute()
    }
  }

  /// Bluesky DM loading flags synced from `appState.chatManager`.
  var blueskyLoading: Bool = false
  var blueskyHasAttemptedLoad: Bool = false
  var blueskyLastLoadFailed: Bool = false

  /// Set by the shared MLS list controller after building a complete state struct.
  var mlsState: MLSConversationListState = .init() {
    didSet {
      guard mlsState != oldValue else { return }
      recompute()
    }
  }

  /// Whether MLS is enabled for the current account. When false, only Bluesky convos appear.
  var mlsEnabled: Bool = false {
    didSet {
      guard mlsEnabled != oldValue else { return }
      recompute()
    }
  }

  /// Combined load and failure state across Bluesky DMs and MLS conversations.
  var inboxLoadStatus: InboxLoadStatus {
    let bskyPending = blueskyLoading || !blueskyHasAttemptedLoad
    let mlsPending = mlsEnabled && (mlsState.isLoading || !mlsState.hasAttemptedLoad)
    let mlsFailed = mlsEnabled && mlsState.lastLoadFailed
    let bskyFailed = blueskyLastLoadFailed

    let mlsFailureMessage = mlsState.loadErrorMessage ?? String(
      localized: "Couldn’t load encrypted chats. Try again.",
      comment: "Fallback error message when encrypted conversations fail to load"
    )
    let blueskyFailureMessage = String(
      localized: "Check your connection and try again.",
      comment: "Error message when inbox conversations fail to load"
    )

    if !conversations.isEmpty {
      if mlsFailed {
        return .partialFailure(mlsErrorMessage: mlsFailureMessage)
      }
      return .ready
    }

    if bskyPending || mlsPending {
      return .loading
    }

    if bskyFailed && mlsFailed {
      return .fullFailure(message: blueskyFailureMessage)
    }

    if mlsFailed {
      return .fullFailure(message: mlsFailureMessage)
    }

    if bskyFailed {
      return .fullFailure(message: blueskyFailureMessage)
    }

    return .empty
  }

  func syncBlueskyLoadState(
    isLoading: Bool,
    hasAttemptedLoad: Bool,
    lastLoadFailed: Bool
  ) {
    if blueskyLoading != isLoading {
      blueskyLoading = isLoading
    }
    if blueskyHasAttemptedLoad != hasAttemptedLoad {
      blueskyHasAttemptedLoad = hasAttemptedLoad
    }
    if blueskyLastLoadFailed != lastLoadFailed {
      blueskyLastLoadFailed = lastLoadFailed
    }
  }

  func syncBlueskyLoadState(_ snapshot: BlueskyLoadSnapshot) {
    syncBlueskyLoadState(
      isLoading: snapshot.isLoading,
      hasAttemptedLoad: snapshot.hasAttemptedLoad,
      lastLoadFailed: snapshot.lastLoadFailed
    )
  }

  /// Count of decrypted/sent local encrypted messages across MLS rooms for the active account.
  var localEncryptedMessageCount: Int = 0

  /// Whether Labyrinth zero-knowledge recovery backup is configured or dismissed for the active account.
  var isLabyrinthBackupConfiguredOrDismissed: Bool = false

  var shouldShowLabyrinthBackupBanner: Bool {
    mlsEnabled
      && localEncryptedMessageCount >= LabyrinthBackupJITCoordinator.minimumEncryptedMessagesForJIT
      && !isLabyrinthBackupConfiguredOrDismissed
  }

  func isPinned(_ conversationID: String) -> Bool {
    pinnedConversationIDs.contains(conversationID)
  }

  func isManuallyUnread(_ conversationID: String) -> Bool {
    manuallyUnreadConversationIDs.contains(conversationID)
  }

  func isEffectivelyUnread(_ item: UnifiedConversation) -> Bool {
    item.isUnread || manuallyUnreadConversationIDs.contains(item.id)
  }

  /// Returns pinned and unpinned conversations matching the given inbox filter
  /// while preserving server and activity order within each partition.
  func filteredPartitions(
    for filter: ChatInboxFilter
  ) -> (pinned: [UnifiedConversation], unpinned: [UnifiedConversation]) {
    let effectiveFilter: ChatInboxFilter =
      ChatInboxFilter.availableFilters(mlsEnabled: mlsEnabled).contains(filter) ? filter : .all
    switch effectiveFilter {
    case .all:
      return (pinnedConversations, unpinnedConversations)
    case .unread:
      return (
        pinnedConversations.filter { isEffectivelyUnread($0) },
        unpinnedConversations.filter { isEffectivelyUnread($0) }
      )
    case .encrypted:
      return (
        pinnedConversations.filter(\.isMLS),
        unpinnedConversations.filter(\.isMLS)
      )
    case .bluesky:
      return (
        pinnedConversations.filter(\.isBluesky),
        unpinnedConversations.filter(\.isBluesky)
      )
    }
  }

  func reset() {
    blueskyConversations = []
    blueskyLoading = false
    blueskyHasAttemptedLoad = false
    blueskyLastLoadFailed = false
    mlsState = .init()
    mlsEnabled = false
    localEncryptedMessageCount = 0
    isLabyrinthBackupConfiguredOrDismissed = false
    pinnedConversationIDs = []
    manuallyUnreadConversationIDs = []
    pinnedConversations = []
    unpinnedConversations = []
    conversations = []
  }

  private func recompute() {
    // Bluesky conversations are not re-sorted client-side: last-message dates miss
    // system events and deleted messages, which would sink active groups below
    // stale chats. MLS conversations are merged in around that order by activity.
    let bsky = blueskyConversations.map { UnifiedConversation.bluesky($0) }
    let merged: [UnifiedConversation]

    if !mlsEnabled || mlsState.conversations.isEmpty {
      merged = bsky
    } else {
      let mls = mlsState.conversations.map { convo in
        UnifiedConversation.mls(
          conversation: convo,
          participants: mlsState.participants[convo.conversationID] ?? [],
          unreadCount: mlsState.unreadCounts[convo.conversationID] ?? 0,
          lastMessage: mlsState.lastMessages[convo.conversationID],
          memberChange: mlsState.memberChanges[convo.conversationID],
          lastActivityDate: mlsState.latestActivity[convo.conversationID] ?? convo.createdAt
        )
      }
      .sorted { $0.lastActivityDate > $1.lastActivityDate }

      var combined: [UnifiedConversation] = []
      combined.reserveCapacity(bsky.count + mls.count)
      var mlsIndex = mls.startIndex
      for convo in bsky {
        while mlsIndex < mls.endIndex, mls[mlsIndex].lastActivityDate > convo.lastActivityDate {
          combined.append(mls[mlsIndex])
          mlsIndex += 1
        }
        combined.append(convo)
      }
      combined.append(contentsOf: mls[mlsIndex...])
      merged = combined
    }

    if pinnedConversationIDs.isEmpty {
      pinnedConversations = []
      unpinnedConversations = merged
      conversations = merged
    } else {
      let pinnedSet = Set(pinnedConversationIDs)
      let pinned = merged.filter { pinnedSet.contains($0.id) }
      let unpinned = merged.filter { !pinnedSet.contains($0.id) }
      pinnedConversations = pinned
      unpinnedConversations = unpinned
      conversations = pinned + unpinned
    }
  }
}
