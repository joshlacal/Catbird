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
  /// Derived status for the unified inbox across Bluesky DMs and (when enabled) MLS chats.
  enum InboxLoadStatus: Equatable, Sendable {
    /// No conversations are visible yet and at least one enabled source is still loading
    /// or has not completed its initial load attempt.
    case loading
    /// No conversations exist and every enabled source has loaded without error.
    case empty
    /// No conversations exist and at least one enabled source failed to load.
    case failed(message: String)
    /// Conversations are visible, but MLS is enabled and failed to load or initialize.
    case partialMLSFailure(message: String)
    /// Conversations are visible and no enabled source has a load failure.
    case ready
  }

  /// Snapshot of Bluesky DM load state used to sync `ChatManager` flags with minimal view churn.
  struct BlueskyLoadSnapshot: Equatable, Sendable {
    let isLoading: Bool
    let hasAttemptedLoad: Bool
    let lastLoadFailed: Bool
  }

  static let defaultBlueskyLoadErrorMessage = String(
    localized: "Check your connection and try again.",
    comment: "Error message when loading messages fails due to connectivity or server error"
  )

  static let defaultMLSLoadErrorMessage = String(
    localized: "Couldn’t load encrypted chats. Try again.",
    comment: "Fallback error message when encrypted chats fail to load"
  )

  private(set) var conversations: [UnifiedConversation] = []

  /// Set by ChatTabView from `appState.chatManager.acceptedConversations`
  var blueskyConversations: [ChatBskyConvoDefs.ConvoView] = [] {
    didSet {
      guard blueskyConversations != oldValue else { return }
      recompute()
    }
  }

  /// Bluesky DM load flags mirrored from `ChatManager`.
  var blueskyIsLoading: Bool = false
  var blueskyHasAttemptedLoad: Bool = false
  var blueskyLastLoadFailed: Bool = false

  /// Set by ChatTabView after MLS polling builds a complete state struct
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

  /// Unified loading/error/empty state for inbox overlays and inline banners.
  var inboxLoadStatus: InboxLoadStatus {
    if !conversations.isEmpty {
      if mlsEnabled, mlsState.lastLoadFailed {
        return .partialMLSFailure(
          message: mlsState.loadErrorMessage ?? Self.defaultMLSLoadErrorMessage
        )
      }
      return .ready
    }

    let blueskyPending = blueskyIsLoading || !blueskyHasAttemptedLoad
    let mlsPending = mlsEnabled && (mlsState.isLoading || !mlsState.hasAttemptedLoad)
    if blueskyPending || mlsPending {
      return .loading
    }

    let blueskyFailed = blueskyHasAttemptedLoad && blueskyLastLoadFailed
    let mlsFailed = mlsEnabled && mlsState.hasAttemptedLoad && mlsState.lastLoadFailed
    if blueskyFailed || mlsFailed {
      if mlsFailed && !blueskyFailed {
        return .failed(message: mlsState.loadErrorMessage ?? Self.defaultMLSLoadErrorMessage)
      }
      return .failed(message: Self.defaultBlueskyLoadErrorMessage)
    }

    return .empty
  }

  func updateBlueskyLoadState(
    isLoading: Bool,
    hasAttemptedLoad: Bool,
    lastLoadFailed: Bool
  ) {
    if blueskyIsLoading != isLoading {
      blueskyIsLoading = isLoading
    }
    if blueskyHasAttemptedLoad != hasAttemptedLoad {
      blueskyHasAttemptedLoad = hasAttemptedLoad
    }
    if blueskyLastLoadFailed != lastLoadFailed {
      blueskyLastLoadFailed = lastLoadFailed
    }
  }

  func updateBlueskyLoadState(_ snapshot: BlueskyLoadSnapshot) {
    updateBlueskyLoadState(
      isLoading: snapshot.isLoading,
      hasAttemptedLoad: snapshot.hasAttemptedLoad,
      lastLoadFailed: snapshot.lastLoadFailed
    )
  }

  func reset() {
    blueskyConversations = []
    blueskyIsLoading = false
    blueskyHasAttemptedLoad = false
    blueskyLastLoadFailed = false
    mlsState = .init()
    mlsEnabled = false
    conversations = []
  }

  private func recompute() {
    // Bluesky conversations are not re-sorted client-side: last-message dates miss
    // system events and deleted messages, which would sink active groups below
    // stale chats. MLS conversations are merged in around that order by activity.
    let bsky = blueskyConversations.map { UnifiedConversation.bluesky($0) }

    guard mlsEnabled, !mlsState.conversations.isEmpty else {
      conversations = bsky
      return
    }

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

    var merged: [UnifiedConversation] = []
    merged.reserveCapacity(bsky.count + mls.count)
    var mlsIndex = mls.startIndex
    for convo in bsky {
      while mlsIndex < mls.endIndex, mls[mlsIndex].lastActivityDate > convo.lastActivityDate {
        merged.append(mls[mlsIndex])
        mlsIndex += 1
      }
      merged.append(convo)
    }
    merged.append(contentsOf: mls[mlsIndex...])
    conversations = merged
  }
}
