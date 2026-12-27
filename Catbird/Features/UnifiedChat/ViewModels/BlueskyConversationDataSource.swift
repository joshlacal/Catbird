import Foundation
import SwiftUI
import Observation
import Petrel

/// Data source that wraps ChatManager for Bluesky conversations
@MainActor
@Observable
final class BlueskyConversationDataSource: UnifiedChatDataSource {
  typealias Message = BlueskyMessageAdapter

  // MARK: - Properties

  private let chatManager: ChatManager
  private let convoID: String
  private let currentUserDID: String
  private weak var appState: AppState?
  private let pendingSendStore: ChatPendingSendStore?

  private var pendingSendKey: ChatPendingSendKey {
    ChatPendingSendKey(accountDID: currentUserDID, conversationID: convoID)
  }

  struct PendingBlueskySend: Equatable {
    let id: String
    let text: String
    let sentAt: Date
    let embedInput: ChatBskyConvoDefs.MessageInputEmbedUnion?
    let unifiedEmbed: UnifiedEmbed?
    let replyTo: ChatBskyConvoDefs.ReplyRef?
    let replyContext: UnifiedMessageReplyContext?
    var sendState: MessageSendState
  }

  /// Sends one message and reports the server's MessageView before ChatManager
  /// updates its maps. The default is `ChatManager.sendMessage`; tests supply
  /// their own to control when each send finishes.
  typealias MessageSender = @MainActor (
    _ convoID: String,
    _ text: String,
    _ embed: ChatBskyConvoDefs.MessageInputEmbedUnion?,
    _ replyTo: ChatBskyConvoDefs.ReplyRef?,
    _ onConfirmed: @escaping (ChatBskyConvoDefs.MessageView) -> Void
  ) async -> Bool

  /// Prefix of the local ID an optimistic send carries until the server confirms it.
  static let pendingIDPrefix = "pending-"

  private struct CachedUserAdapter {
    let messageView: ChatBskyConvoDefs.MessageView
    let senderProfile: ChatBskyActorDefs.ProfileViewBasic?
    let reactions: [ChatBskyConvoDefs.ReactionView]
    let diffableID: String?
    let adapter: BlueskyMessageAdapter
  }

  private struct CachedSystemAdapter {
    let systemMessageView: ChatBskyConvoDefs.SystemMessageView
    let referencedDIDs: [String]
    let referencedProfiles: [String: ChatBskyActorDefs.ProfileViewBasic]
    let adapter: BlueskyMessageAdapter
  }

  private(set) var messages: [BlueskyMessageAdapter] = []
  /// O(1) lookup index mapping both `diffableID` and `id` to the row's index in `messages`.
  @ObservationIgnored private var messagesIndexByID: [String: Int] = [:]
  private(set) var pendingSends: [PendingBlueskySend] = []
  private var confirmedDiffableIDByMessageID: [String: String] = [:]
  @ObservationIgnored private var userAdapterCache: [String: CachedUserAdapter] = [:]
  @ObservationIgnored private var systemAdapterCache: [String: CachedSystemAdapter] = [:]
  @ObservationIgnored private var lastSeededOriginalMessages: [String: ChatBskyConvoDefs.MessageView]?
  @ObservationIgnored private var lastSeededHydrations: [String: ChatManager.SharedPostHydration]?
  @ObservationIgnored private var cachedConversationMembers: [ChatBskyActorDefs.ProfileViewBasic]?
  @ObservationIgnored private var cachedMemberProfiles: [String: ChatBskyActorDefs.ProfileViewBasic] = [:]
  @ObservationIgnored private var cachedRelatedProfiles: [String: ChatBskyActorDefs.ProfileViewBasic]?
  @ObservationIgnored private var cachedAllProfiles: [String: ChatBskyActorDefs.ProfileViewBasic] = [:]
  @ObservationIgnored private var hasCompletedInitialSync = false
  @ObservationIgnored private var lastOriginalMessages: [String: ChatBskyConvoDefs.MessageView] = [:]
  @ObservationIgnored private var lastSystemMessages: [String: ChatBskyConvoDefs.SystemMessageView] = [:]
  @ObservationIgnored private var lastPendingSends: [PendingBlueskySend] = []
  @ObservationIgnored private var lastConfirmedDiffableIDByMessageID: [String: String] = [:]
  @ObservationIgnored private var lastExpandedSystemGroupIDs: Set<String> = []
  @ObservationIgnored private var lastAllProfiles: [String: ChatBskyActorDefs.ProfileViewBasic] = [:]
  private let messageSender: MessageSender
  /// The send queued last. Each send waits for the one queued before it, so
  /// messages reach the server in the order they were sent even when an earlier
  /// one takes longer before its POST (an @mention's handle lookup, say).
  @ObservationIgnored private var sendQueueTail: Task<Bool, Never>?
  private(set) var scrollToBottomTrigger: Int = 0
  var messageLoadState: ChatManager.MessageLoadState {
    chatManager.messageLoadStates[convoID] ?? .idle
  }
  var transcriptLoadState: ChatTranscriptLoadState {
    switch messageLoadState {
    case .idle:
      return .idle
    case .loading:
      return .loading
    case .loaded:
      return .loaded
    case .interrupted:
      return .interrupted
    case .failed(let error):
      return .failed(message: ChatFailureMessage.text(for: error, context: .loadMessages))
    }
  }
  var isLoading: Bool { messageLoadState == .loading }
  private(set) var hasMoreMessages: Bool = true
  private(set) var error: Error?
  private(set) var actionStatus: ChatActionStatus?
  private(set) var expandedSystemGroupIDs: Set<String> = []
  private var hasReceivedInitialMessages: Bool = false
  /// Gives new-message feedback only for live arrivals, never for load or backfill.
  private var arrivalFeedback = ChatArrivalFeedbackGate()
  @ObservationIgnored private var readAckRule = ChatReadAckRule()
  @ObservationIgnored private var isReadRetryPending = false
  private static let readRetryDelay: Duration = .seconds(3)

  /// Whether this is a group chat, which shows sender names above messages.
  var isGroupConversation: Bool {
    chatManager.conversations.first { $0.id == convoID }?.isGroupConversation ?? false
  }

  /// Other members of this Bluesky conversation formatted as local mention candidates.
  var localMentionCandidates: [ChatMentionCandidate] {
    let members = chatManager.conversations.first { $0.id == convoID }?.members ?? []
    let selfRoot = ChatMentionDetector.canonicalRootDID(currentUserDID)
    return members.compactMap { member in
      let didString = member.did.didString()
      guard ChatMentionDetector.canonicalRootDID(didString) != selfRoot else { return nil }
      return ChatMentionCandidate.validated(
        did: didString,
        handle: member.handle.description,
        displayName: member.displayName,
        avatarURL: member.avatar.flatMap { URL(string: $0.uriString()) },
        isLocalMember: true
      )
    }
  }

  /// Builds the Bluesky DM mention source: local members first, plus debounced remote
  /// `searchActorsTypeahead` and handle -> DID caching on selection for reliable facets.
  func makeMentionSource() -> ChatMentionSource {
    let manager = chatManager
    let selfDID = currentUserDID
    return .bluesky(
      currentUserDID: selfDID,
      localMembers: { [weak self] in
        self?.localMentionCandidates ?? []
      },
      remoteSearch: { [weak manager] query in
        guard let manager else { return [] }
        return await manager.searchMentionCandidates(query: query, currentUserDID: selfDID)
      },
      onDidSelectCandidate: { [weak manager] candidate in
        manager?.cacheMentionResolution(handle: candidate.handle, didString: candidate.did)
      }
    )
  }

  let draft = MessageDraft(BlueskyConversationDraft())
  var draftText: String {
    get { draft.value.text }
    set { draft.value.text = newValue }
  }
  // MARK: - Init

  init(
    chatManager: ChatManager,
    convoID: String,
    currentUserDID: String,
    appState: AppState? = nil,
    messageSender: MessageSender? = nil,
    pendingSendStore: ChatPendingSendStore? = nil
  ) {
    self.chatManager = chatManager
    self.convoID = convoID
    self.currentUserDID = currentUserDID
    self.appState = appState
    let resolvedStore = pendingSendStore ?? (appState != nil ? .shared : nil)
    self.pendingSendStore = resolvedStore
    self.messageSender = messageSender ?? { [chatManager] convoID, text, embed, replyTo, onConfirmed in
      await chatManager.sendMessage(
        convoId: convoID,
        text: text,
        embed: embed,
        replyTo: replyTo,
        onConfirmedMessage: onConfirmed
      )
    }
    if let resolvedStore {
      let key = ChatPendingSendKey(accountDID: currentUserDID, conversationID: convoID)
      self.pendingSends = resolvedStore.blueskyPendingSends(for: key).map { $0.toPendingBlueskySend() }
    }
    updateMessagesFromManager()
    hasReceivedInitialMessages = false
    startObservingChatManager()
  }
  
  // MARK: - UnifiedChatDataSource

  func message(for id: String) -> BlueskyMessageAdapter? {
    let currentMessages = messages
    guard let idx = messagesIndexByID[id], idx < currentMessages.count else { return nil }
    return currentMessages[idx]
  }

  func loadMessages() async {
    guard !isLoading else { return }
    error = nil

    await hydratePendingSendsIfNeeded()

    // The transcript owns load-error presentation; polling and Retry share this state.
    await chatManager.loadMessages(convoId: convoID, refresh: true)
    updateMessagesFromManager()
    // The first load has painted the history; polls after this deliver live messages.
    arrivalFeedback.markInitialLoadComplete()
  }

  private func hydratePendingSendsIfNeeded() async {
    guard let pendingSendStore else { return }
    await pendingSendStore.ensureHydrated(accountDID: currentUserDID)
    let restored = pendingSendStore.blueskyPendingSends(for: pendingSendKey).map { $0.toPendingBlueskySend() }
    guard !restored.isEmpty else { return }
    let existingIDs = Set(pendingSends.map(\.id))
    let newItems = restored.filter { !existingIDs.contains($0.id) }
    guard !newItems.isEmpty else { return }
    pendingSends.insert(contentsOf: newItems, at: 0)
    updateMessagesFromManager()
  }

  // MARK: - Read State

  func setTranscriptReadEligible(_ eligible: Bool) {
    chatManager.setTranscriptReadEligible(eligible, convoId: convoID)
  }

  /// Sends `updateRead` when something is unread locally, or when a message from
  /// someone else arrived since the last call (arrivals while eligible never
  /// raise the local count).
  func markTranscriptRead() async {
    let localUnread = chatManager.conversations.first { $0.id == convoID }?.unreadCount ?? 0
    let newestIncomingID = messages.last { !$0.isFromCurrentUser && !$0.id.hasPrefix(Self.pendingIDPrefix) }?.id
    guard readAckRule.shouldSend(localUnreadCount: localUnread, newestIncomingID: newestIncomingID) else {
      return
    }
    if await chatManager.markConversationAsRead(convoId: convoID, evenIfReadLocally: true) { return }
    // The person was looking at these messages when the call failed, so one
    // later attempt is still truthful. Without it the tab badge would show a
    // message they have read until the next read trigger.
    readAckRule.sendFailed()
    guard !isReadRetryPending else { return }
    isReadRetryPending = true
    try? await Task.sleep(for: Self.readRetryDelay)
    isReadRetryPending = false
    // They may have left or scrolled away during the wait, and newer messages
    // may have arrived. Unseen messages are left for the next read check.
    guard chatManager.transcriptReadEligibleConvoIDs.contains(convoID) else { return }
    if await chatManager.markConversationAsRead(convoId: convoID, evenIfReadLocally: true) {
      readAckRule.retrySucceeded(newestIncomingID: newestIncomingID)
    }
  }

  func loadMoreMessages() async {
    guard !isLoading, hasMoreMessages else { return }

    await chatManager.loadMessages(convoId: convoID, refresh: false)
    updateMessagesFromManager()
  }

  func sendMessage(text: String) async {
    _ = await sendMessage(text: text, embed: nil, replyTo: nil)
  }

  func sendMessage(
    text: String,
    embed: ChatBskyConvoDefs.MessageInputEmbedUnion? = nil,
    replyTo: ChatBskyConvoDefs.ReplyRef? = nil
  ) async -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || embed != nil else { return false }
    guard !ChatComposerCharacterBudget(text: trimmed, limit: ChatManager.maxMessageGraphemes).isOverLimit else {
      return false
    }
    CatbirdFeedback.play(.messageSent)
    // Explicit payloads do not own the editor draft, even when their text matches.
    let pendingID = beginPendingSend(
      text: trimmed,
      embedInput: embed,
      unifiedEmbed: Self.optimisticUnifiedEmbed(from: embed),
      replyTo: replyTo,
      replyContext: replyTo.flatMap { ref in
        message(for: ref.messageId).map { target in
          UnifiedMessageReplyContext(
            kind: .message(
              id: target.id,
              senderDID: target.senderID,
              senderDisplayName: target.senderDisplayName,
              text: target.text
            ),
            referencedMessageID: target.id,
            senderDisplayName: target.senderDisplayName,
            previewText: target.text,
            isTappable: true
          )
        }
      }
    )
    return await enqueueSend(id: pendingID).value
  }

  func submitDraft() {
    guard
      !ChatComposerCharacterBudget(
        text: draft.value.text,
        limit: ChatManager.maxMessageGraphemes
      ).isOverLimit
    else { return }
    guard let submission = draft.beginSend() else { return }
    CatbirdFeedback.play(.messageSent)
    draft.finishSend(submission, succeeded: true)
    let pendingID = enqueuePendingDraft(submission.value)
    enqueueSend(id: pendingID)
  }

  func sendDraft(_ submission: MessageDraft<BlueskyConversationDraft>.Submission) async {
    draft.finishSend(submission, succeeded: true)
    let pendingID = enqueuePendingDraft(submission.value)
    _ = await enqueueSend(id: pendingID).value
  }

  /// Sends a failed message again. It goes to the back of the queue, after any
  /// message sent since it failed, and its row moves to the bottom with it.
  func retryFailedSend(pendingID: String) async {
    guard let index = pendingSends.firstIndex(where: { $0.id == pendingID }),
          case .failed = pendingSends[index].sendState else { return }
    var pending = pendingSends.remove(at: index)
    pending.sendState = .sending
    pendingSends.append(pending)
    syncPendingSendsToStore()
    updateMessagesFromManager()
    scrollToBottomTrigger &+= 1
    _ = await enqueueSend(id: pendingID).value
  }

  /// Queues `pendingID` behind every send already queued in this conversation.
  /// A send that fails does not hold back the ones queued after it: they still
  /// go out, and the failed row stays in the transcript with Retry, which
  /// queues it again at the back.
  ///
  /// Each queued send holds the data source strongly: only the conversation
  /// view's state owns it, so a send waiting behind another when the user
  /// leaves the conversation must keep it alive to go out at all. A finished
  /// task releases its captures, so the source is freed once the queue drains.
  @discardableResult
  private func enqueueSend(id pendingID: String) -> Task<Bool, Never> {
    let previous = sendQueueTail
    let send = Task { @MainActor [self] () -> Bool in
      _ = await previous?.value
      return await self.performPendingSend(id: pendingID)
    }
    sendQueueTail = send
    return send
  }

  @discardableResult
  private func enqueuePendingDraft(_ value: BlueskyConversationDraft) -> String {
    let embed: ChatBskyConvoDefs.MessageInputEmbedUnion?
    let unifiedEmbed: UnifiedEmbed?
    if value.attachedEmbed != nil, let postRef = value.postRef {
      embed = .appBskyEmbedRecord(AppBskyEmbedRecord(record: postRef))
      unifiedEmbed = .blueskyRecord(
        recordData: BlueskyRecordEmbedData(
          uri: postRef.uri.uriString(),
          cid: postRef.cid.string
        )
      )
    } else {
      embed = nil
      unifiedEmbed = nil
    }
    let reply = value.replyTarget.map { ChatBskyConvoDefs.ReplyRef(messageId: $0.id) }
    let replyContext = value.replyTarget.map { target in
      UnifiedMessageReplyContext(
        kind: .message(
          id: target.id,
          senderDID: target.senderID,
          senderDisplayName: target.senderDisplayName,
          text: target.text
        ),
        referencedMessageID: target.id,
        senderDisplayName: target.senderDisplayName,
        previewText: target.text,
        isTappable: true
      )
    }
    return beginPendingSend(
      text: value.text.trimmingCharacters(in: .whitespacesAndNewlines),
      embedInput: embed,
      unifiedEmbed: unifiedEmbed,
      replyTo: reply,
      replyContext: replyContext
    )
  }

  @discardableResult
  func beginPendingSend(
    text: String,
    embedInput: ChatBskyConvoDefs.MessageInputEmbedUnion? = nil,
    unifiedEmbed: UnifiedEmbed? = nil,
    replyTo: ChatBskyConvoDefs.ReplyRef? = nil,
    replyContext: UnifiedMessageReplyContext? = nil,
    sentAt: Date = Date()
  ) -> String {
    let pendingID = "\(Self.pendingIDPrefix)\(UUID().uuidString)"
    let pending = PendingBlueskySend(
      id: pendingID,
      text: text,
      sentAt: sentAt,
      embedInput: embedInput,
      unifiedEmbed: unifiedEmbed,
      replyTo: replyTo,
      replyContext: replyContext,
      sendState: .sending
    )
    pendingSends.append(pending)
    syncPendingSendsToStore()
    let allProfiles = resolveAllProfiles(
      relatedProfiles: chatManager.relatedProfilesMap[convoID] ?? [:]
    )
    let adapter = BlueskyMessageAdapter(
      pendingID: pending.id,
      text: pending.text,
      currentUserDID: currentUserDID,
      senderProfile: allProfiles[currentUserDID],
      sentAt: pending.sentAt,
      sendState: pending.sendState,
      embed: pending.unifiedEmbed,
      replyContext: pending.replyContext
    )
    let newIndex = messages.count
    messagesIndexByID[adapter.diffableID] = newIndex
    messages.append(adapter)
    lastPendingSends = pendingSends
    scrollToBottomTrigger &+= 1
    return pendingID
  }

  func completePendingSend(id pendingID: String, realMessageID: String) {
    confirmedDiffableIDByMessageID[realMessageID] = pendingID
    pendingSends.removeAll { $0.id == pendingID }
    syncPendingSendsToStore()
  }

  func failPendingSend(
    id pendingID: String,
    reason: String = String(localized: "Failed to send", comment: "Short error status on a chat message that failed to send")
  ) {
    guard let index = pendingSends.firstIndex(where: { $0.id == pendingID }) else { return }
    pendingSends[index].sendState = .failed(reason)
    syncPendingSendsToStore()
    updateMessagesFromManager()
  }

  private func syncPendingSendsToStore() {
    guard let pendingSendStore else { return }
    let persisted = pendingSends.compactMap(PersistedBlueskyPendingSend.init(from:))
    pendingSendStore.replaceBlueskyPendingSends(persisted, for: pendingSendKey)
  }

  private func performPendingSend(id pendingID: String) async -> Bool {
    guard !Task.isCancelled,
          let pending = pendingSends.first(where: { $0.id == pendingID }) else { return false }
    error = nil
    let success = await messageSender(
      convoID,
      pending.text,
      pending.embedInput,
      serverReplyRef(for: pending.replyTo)
    ) { [weak self] messageView in
      self?.completePendingSend(id: pendingID, realMessageID: messageView.id)
    }
    if success {
      // Ensure any pending row is cleaned up if originalMessagesMap was already updated
      pendingSends.removeAll { $0.id == pendingID }
      syncPendingSendsToStore()
      updateMessagesFromManager()
    } else if !Task.isCancelled, pendingSends.contains(where: { $0.id == pendingID }) {
      let failureDetail = chatManager.errorState?.localizedDescription
      if let failureDetail, !failureDetail.isEmpty {
        failPendingSend(id: pendingID, reason: failureDetail)
      } else {
        failPendingSend(id: pendingID)
      }
      self.error = NSError(
        domain: "ChatError",
        code: -1,
        userInfo: [
          NSLocalizedDescriptionKey: failureDetail ?? String(
            localized: "Failed to send message",
            comment: "Error message when sending a chat message fails"
          )
        ]
      )
    }
    return success
  }

  /// The reply reference to send. A reply naming a local `pending-` ID names the
  /// server ID that send was confirmed under; one whose target was never
  /// confirmed has no server ID to name, so the message goes out without the
  /// reply rather than failing on every Retry.
  func serverReplyRef(for replyTo: ChatBskyConvoDefs.ReplyRef?) -> ChatBskyConvoDefs.ReplyRef? {
    guard let replyTo, replyTo.messageId.hasPrefix(Self.pendingIDPrefix) else { return replyTo }
    guard let serverID = confirmedDiffableIDByMessageID.first(where: { $0.value == replyTo.messageId })?.key
    else { return nil }
    return ChatBskyConvoDefs.ReplyRef(messageId: serverID)
  }

  private static func optimisticUnifiedEmbed(
    from embedInput: ChatBskyConvoDefs.MessageInputEmbedUnion?
  ) -> UnifiedEmbed? {
    guard case .appBskyEmbedRecord(let record)? = embedInput else { return nil }
    return .blueskyRecord(
      recordData: BlueskyRecordEmbedData(
        uri: record.record.uri.uriString(),
        cid: record.record.cid.string
      )
    )
  }

  func toggleSystemGroup(groupID: String) {
    if expandedSystemGroupIDs.contains(groupID) {
      expandedSystemGroupIDs.remove(groupID)
    } else {
      expandedSystemGroupIDs.insert(groupID)
    }
    updateMessagesFromManager()
  }
  func toggleReaction(messageID: String, emoji: String) {
    let target = message(for: messageID)
    // A send the server has not confirmed has no server ID to react to.
    if let target, !target.canReact { return }
    let realID = target?.id ?? messageID
    Task {
      do {
        try await chatManager.toggleReaction(convoId: convoID, messageId: realID, emoji: emoji)
        updateMessagesFromManager()
      } catch {
        self.error = error
        if chatManager.errorState == nil {
          self.actionStatus = ChatActionStatus(
            message: ChatFailureMessage.text(for: error, context: .reactToMessage),
            tone: .failure
          )
        }
      }
    }
  }

  func addReaction(messageID: String, emoji: String) {
    // For Bluesky, addReaction is the same as toggle (API handles add/remove based on state)
    toggleReaction(messageID: messageID, emoji: emoji)
  }

  func deleteMessage(messageID: String) async {
    if let pending = pendingSends.first(where: { $0.id == messageID }) {
      // A send still queued or in flight may already have reached the server,
      // so removing its row would not stop the message; only a failed send,
      // which is neither, is discarded.
      guard case .failed = pending.sendState else { return }
      pendingSends.removeAll { $0.id == messageID }
      syncPendingSendsToStore()
      updateMessagesFromManager()
      return
    }
    let realID = message(for: messageID)?.id ?? messageID
    let success = await chatManager.deleteMessageForSelf(convoId: convoID, messageId: realID)
    if success {
      updateMessagesFromManager()
    } else {
      let failureMessage = ChatFailureMessage.genericText(for: .deleteMessageForMe)
      self.error = NSError(
        domain: "ChatError",
        code: -2,
        userInfo: [
          NSLocalizedDescriptionKey: failureMessage
        ]
      )
      if chatManager.errorState == nil {
        self.actionStatus = ChatActionStatus(
          message: failureMessage,
          tone: .failure
        )
      }
    }
  }

  func dismissActionStatus() {
    actionStatus = nil
  }

  // MARK: - Private

  /// The shared posts getMessages returned fully hydrated
  /// (`app.bsky.embed.record#view` holding a `#viewRecord`), newest message
  /// first, to seed ChatRecordEmbedStore. A seed carries the accept-labelers
  /// DIDs its page was hydrated under when ChatManager recorded that page and
  /// the message still holds the record the page returned; the store renders
  /// those on the first layout without a getPosts call. The rest name the posts
  /// the store confirms with getPosts under the current header before a card
  /// shows them. Posts the server could not hydrate (not found, blocked,
  /// detached) are left out.
  nonisolated static func hydratedSharedPosts<Messages: Sequence>(
    in messages: Messages,
    hydrations: [String: ChatManager.SharedPostHydration] = [:]
  ) -> [ChatRecordEmbedStore.Seed]
  where Messages.Element == ChatBskyConvoDefs.MessageView {
    messages
      .compactMap { messageView -> (message: ChatBskyConvoDefs.MessageView, seed: ChatRecordEmbedStore.Seed)? in
        guard case .appBskyEmbedRecordView(let recordView)? = messageView.embed,
          case .appBskyEmbedRecordViewRecord(let record) = recordView.record
        else { return nil }
        let uri = record.uri.uriString()
        let hydration = hydrations[uri].flatMap { $0.record == recordView.record ? $0 : nil }
        let seed = ChatRecordEmbedStore.Seed(uri: uri, record: recordView.record, hydratedUnder: hydration?.labelerDIDs)
        return (messageView, seed)
      }
      .sorted { lhs, rhs in
        let lhsSent = lhs.message.sentAt.date
        let rhsSent = rhs.message.sentAt.date
        return lhsSent == rhsSent ? lhs.message.id > rhs.message.id : lhsSent > rhsSent
      }
      .map(\.seed)
  }

  private func applyMessages(_ newMessages: [BlueskyMessageAdapter]) {
    var index: [String: Int] = [:]
    index.reserveCapacity(newMessages.count + confirmedDiffableIDByMessageID.count)
    for (idx, adapter) in newMessages.enumerated() {
      index[adapter.diffableID] = idx
      if adapter.id != adapter.diffableID {
        index[adapter.id] = idx
      }
    }
    messagesIndexByID = index
    messages = newMessages
  }

  private func resolveAllProfiles(
    relatedProfiles: [String: ChatBskyActorDefs.ProfileViewBasic]
  ) -> [String: ChatBskyActorDefs.ProfileViewBasic] {
    let conversation = chatManager.conversations.first { $0.id == convoID }
    let members = conversation?.members ?? []
    let membersChanged = cachedConversationMembers != members
    if membersChanged {
      cachedConversationMembers = members
      var profiles: [String: ChatBskyActorDefs.ProfileViewBasic] = [:]
      profiles.reserveCapacity(members.count)
      for member in members {
        profiles[member.did.didString()] = ChatBskyActorDefs.ProfileViewBasic(
          did: member.did,
          handle: member.handle,
          displayName: member.displayName,
          avatar: member.avatar,
          associated: member.associated,
          viewer: nil,
          labels: nil,
          createdAt: member.createdAt,
          chatDisabled: nil,
          verification: nil,
          kind: nil
        )
      }
      cachedMemberProfiles = profiles
    }

    if membersChanged || cachedRelatedProfiles != relatedProfiles {
      cachedRelatedProfiles = relatedProfiles
      cachedAllProfiles = cachedMemberProfiles.merging(relatedProfiles) { current, _ in current }
    }

    return cachedAllProfiles
  }

  private func makeOrReuseUserAdapter(
    for messageView: ChatBskyConvoDefs.MessageView,
    allProfiles: [String: ChatBskyActorDefs.ProfileViewBasic]
  ) -> CachedUserAdapter {
    let senderDID = messageView.sender.did.didString()
    let profile = allProfiles[senderDID]
    let reactions = messageView.reactions ?? []
    let stableDiffableID = confirmedDiffableIDByMessageID[messageView.id]

    if let cached = userAdapterCache[messageView.id],
       cached.messageView == messageView,
       cached.senderProfile == profile,
       cached.reactions == reactions,
       cached.diffableID == stableDiffableID
    {
      return cached
    }

    let adapter = BlueskyMessageAdapter(
      messageView: messageView,
      currentUserDID: currentUserDID,
      senderProfile: profile,
      reactions: reactions,
      diffableID: stableDiffableID,
      sendState: .sent
    )
    return CachedUserAdapter(
      messageView: messageView,
      senderProfile: profile,
      reactions: reactions,
      diffableID: stableDiffableID,
      adapter: adapter
    )
  }

  private func makeOrReuseSystemAdapter(
    for systemMessageView: ChatBskyConvoDefs.SystemMessageView,
    allProfiles: [String: ChatBskyActorDefs.ProfileViewBasic]
  ) -> CachedSystemAdapter {
    if let cached = systemAdapterCache[systemMessageView.id],
       cached.systemMessageView == systemMessageView,
       cached.referencedDIDs.allSatisfy({ allProfiles[$0] == cached.referencedProfiles[$0] })
    {
      return cached
    }

    let adapter = BlueskyMessageAdapter(
      systemMessageView: systemMessageView,
      relatedProfiles: allProfiles
    )
    let referencedDIDs = adapter.systemEvent?.referencedDIDs ?? []
    var referencedProfiles: [String: ChatBskyActorDefs.ProfileViewBasic] = [:]
    referencedProfiles.reserveCapacity(referencedDIDs.count)
    for did in referencedDIDs {
      if let profile = allProfiles[did] {
        referencedProfiles[did] = profile
      }
    }
    return CachedSystemAdapter(
      systemMessageView: systemMessageView,
      referencedDIDs: referencedDIDs,
      referencedProfiles: referencedProfiles,
      adapter: adapter
    )
  }

  private func updateMessagesFromManager() {
    // Get original messages and system messages from ChatManager
    let originalMessages = chatManager.originalMessagesMap[convoID] ?? [:]
    let systemMessages = chatManager.systemMessagesMap[convoID] ?? [:]
    let relatedProfiles = chatManager.relatedProfilesMap[convoID] ?? [:]

    // Seed ChatRecordEmbedStore from hydrated record embeds in getMessages (P135)
    let hydrations = chatManager.sharedPostHydrations(for: convoID)
    if let state = appState ?? AppStateManager.shared.lifecycle.appState,
       lastSeededOriginalMessages != originalMessages || lastSeededHydrations != hydrations
    {
      ChatRecordEmbedStore.shared.seed(
        Self.hydratedSharedPosts(in: originalMessages.values, hydrations: hydrations),
        conversation: convoID,
        appState: state
      )
      lastSeededOriginalMessages = originalMessages
      lastSeededHydrations = hydrations
    }

    // Resolve member + related profiles (cached when inputs are unchanged)
    let allProfiles = resolveAllProfiles(relatedProfiles: relatedProfiles)
    let profilesChanged = lastAllProfiles != allProfiles
    let systemMessagesChanged = systemMessages != lastSystemMessages
    let pendingSendsChanged = pendingSends != lastPendingSends
    let confirmedIDsChanged = confirmedDiffableIDByMessageID != lastConfirmedDiffableIDByMessageID
    let expandedGroupsChanged = expandedSystemGroupIDs != lastExpandedSystemGroupIDs

    // Fast path 1: nothing changed since the previous sync
    if hasCompletedInitialSync,
       !profilesChanged,
       !systemMessagesChanged,
       !pendingSendsChanged,
       !confirmedIDsChanged,
       !expandedGroupsChanged,
       originalMessages == lastOriginalMessages
    {
      hasMoreMessages = chatManager.hasMoreMessages(for: convoID)
      hasReceivedInitialMessages = true
      return
    }

    let maxExistingTimestamp = messages.map(\.sentAt).max() ?? .distantPast

    // Fast path 2: tail-only live arrival of new confirmed user message(s)
    if hasCompletedInitialSync,
       pendingSends.isEmpty,
       !profilesChanged,
       !systemMessagesChanged,
       !pendingSendsChanged,
       !confirmedIDsChanged,
       !expandedGroupsChanged,
       originalMessages.count > lastOriginalMessages.count
    {
      var addedMessages: [ChatBskyConvoDefs.MessageView] = []
      var existingModified = false
      for (id, messageView) in originalMessages {
        if let previous = lastOriginalMessages[id] {
          if previous != messageView {
            existingModified = true
            break
          }
        } else {
          addedMessages.append(messageView)
        }
      }

      if !existingModified,
         !addedMessages.isEmpty,
         originalMessages.count - addedMessages.count == lastOriginalMessages.count
      {
        var addedEntries = addedMessages.map {
          makeOrReuseUserAdapter(for: $0, allProfiles: allProfiles)
        }
        if addedEntries.count > 1 {
          addedEntries.sort { $0.adapter.sentAt < $1.adapter.sentAt }
        }
        let tailThreshold = max(maxExistingTimestamp, messages.last?.sentAt ?? .distantPast)
        if let firstAdded = addedEntries.first, firstAdded.adapter.sentAt >= tailThreshold {
          var nextIndex = messages.count
          var appendedAdapters: [BlueskyMessageAdapter] = []
          appendedAdapters.reserveCapacity(addedEntries.count)
          for entry in addedEntries {
            userAdapterCache[entry.messageView.id] = entry
            let adapter = entry.adapter
            messagesIndexByID[adapter.diffableID] = nextIndex
            if adapter.id != adapter.diffableID {
              messagesIndexByID[adapter.id] = nextIndex
            }
            nextIndex += 1
            appendedAdapters.append(adapter)
          }
          messages.append(contentsOf: appendedAdapters)
          lastOriginalMessages = originalMessages
          hasMoreMessages = chatManager.hasMoreMessages(for: convoID)

          if hasReceivedInitialMessages {
            let incomingSentAt = appendedAdapters.lazy
              .filter { !$0.isFromCurrentUser && $0.sentAt > maxExistingTimestamp }
              .map(\.sentAt)
            if arrivalFeedback.shouldSignal(incomingSentAt: incomingSentAt) {
              CatbirdFeedback.play(.messageReceived)
            }
          }
          hasReceivedInitialMessages = true
          return
        }
      }
    }

    let existingIDs = Set(messages.map(\.id))

    // 1. Convert user messages to BlueskyMessageAdapter (reusing unchanged adapters to preserve cached renderSignature)
    var nextUserCache: [String: CachedUserAdapter] = [:]
    nextUserCache.reserveCapacity(originalMessages.count)
    var userAdapters: [BlueskyMessageAdapter] = []
    userAdapters.reserveCapacity(originalMessages.count)
    for messageView in originalMessages.values {
      let entry = makeOrReuseUserAdapter(for: messageView, allProfiles: allProfiles)
      nextUserCache[messageView.id] = entry
      userAdapters.append(entry.adapter)
    }
    userAdapterCache = nextUserCache

    // 1b. Convert optimistic pending/failed sends not yet confirmed in originalMessages
    let currentUserProfile = allProfiles[currentUserDID]
    let confirmedDiffableIDs = Set(originalMessages.keys.compactMap { confirmedDiffableIDByMessageID[$0] })
    let pendingAdapters = pendingSends
      .filter { !confirmedDiffableIDs.contains($0.id) }
      .map { pending in
        BlueskyMessageAdapter(
          pendingID: pending.id,
          text: pending.text,
          currentUserDID: currentUserDID,
          senderProfile: currentUserProfile,
          sentAt: pending.sentAt,
          sendState: pending.sendState,
          embed: pending.unifiedEmbed,
          replyContext: pending.replyContext
        )
      }

    // 2. Convert system messages to BlueskyMessageAdapter (reusing unchanged adapters)
    var nextSystemCache: [String: CachedSystemAdapter] = [:]
    nextSystemCache.reserveCapacity(systemMessages.count)
    var systemAdapters: [BlueskyMessageAdapter] = []
    systemAdapters.reserveCapacity(systemMessages.count)
    for systemMessageView in systemMessages.values {
      let entry = makeOrReuseSystemAdapter(for: systemMessageView, allProfiles: allProfiles)
      nextSystemCache[systemMessageView.id] = entry
      systemAdapters.append(entry.adapter)
    }
    systemAdapterCache = nextSystemCache

    // 3. Confirmed, system and failed rows sort chronologically by sentAt. Sends
    // still queued or in flight stay at the bottom in queue order, which is the
    // order the server will give them, whatever the device clock says.
    let inFlightAdapters = pendingAdapters.filter { $0.sendState == .sending }
    let settledPendingAdapters = pendingAdapters.filter { $0.sendState != .sending }
    // A send confirmed this session never moves above a row that was already
    // shown above it, whatever the server clock says.
    let combined = ChatSendOrderClamp.apply(
      (userAdapters + settledPendingAdapters + systemAdapters).sorted { $0.sentAt < $1.sentAt },
      previousOrder: messages.map(\.diffableID),
      clampedIDs: Set(confirmedDiffableIDByMessageID.values),
      id: \.diffableID
    ) + inFlightAdapters

    // 4. Group consecutive same-day system messages (1-3 separate, 4+ collapsed)
    let grouped = BlueskySystemMessageGrouper.group(
      messages: combined,
      expandedGroupIDs: expandedSystemGroupIDs
    )
    applyMessages(grouped)

    hasCompletedInitialSync = true
    lastOriginalMessages = originalMessages
    lastSystemMessages = systemMessages
    lastPendingSends = pendingSends
    lastConfirmedDiffableIDByMessageID = confirmedDiffableIDByMessageID
    lastExpandedSystemGroupIDs = expandedSystemGroupIDs
    lastAllProfiles = allProfiles

    // Update hasMoreMessages based on ChatManager's cursor system
    // Check if there's a cursor for this conversation - if there is, more messages may be available
    hasMoreMessages = chatManager.hasMoreMessages(for: convoID)

    // Feedback for new incoming messages, only once the chat is live: never while the
    // history loads, and never for older pages (sentAt > maxExistingTimestamp).
    if hasReceivedInitialMessages {
      let incomingSentAt = self.messages.lazy
        .filter { !existingIDs.contains($0.id) && !$0.isFromCurrentUser && $0.sentAt > maxExistingTimestamp }
        .map(\.sentAt)
      if arrivalFeedback.shouldSignal(incomingSentAt: incomingSentAt) {
        CatbirdFeedback.play(.messageReceived)
      }
    }
    hasReceivedInitialMessages = true
  }
  
  private func startObservingChatManager() {
    withObservationTracking {
      _ = chatManager.conversationRevision(for: convoID)
      _ = chatManager.originalMessagesMap[convoID]
      _ = chatManager.systemMessagesMap[convoID]
      _ = chatManager.relatedProfilesMap[convoID]
      _ = chatManager.hasMoreMessages(for: convoID)
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.updateMessagesFromManager()
        self.startObservingChatManager()
      }
    }
  }
}
