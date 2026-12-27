import Foundation
import Petrel

// MARK: - Composer, Reply & Report Actions

extension BlueskyConversationDetailController {
  var replyBannerTitle: String? {
    dataSource?.draft.value.replyTarget.map {
      String(
        localized: "Replying to \($0.senderDisplayName)",
        comment: "Reply banner title showing who is being replied to"
      )
    }
  }

  var replyBannerText: String? {
    dataSource?.draft.value.replyTarget?.text
  }

  var stagedPostEmbed: UnifiedEmbed? {
    guard let draft = dataSource?.draft.value,
      let preview = draft.attachedEmbed
    else {
      return nil
    }
    let authorLabel = preview.authorDisplayName ?? preview.authorHandle.map { "@\($0)" }
    return .post(
      PostEmbedData(
        uri: draft.postRef?.uri.uriString() ?? "",
        cid: draft.postRef?.cid.string ?? "",
        authorDID: "",
        authorHandle: authorLabel,
        text: preview.text
      )
    )
  }

  func beginReply(
    to message: BlueskyMessageAdapter,
    in chatManager: ChatManager,
    currentUserDID: String
  ) {
    guard showsComposer(in: chatManager, currentUserDID: currentUserDID),
      !message.isSystemMessage,
      message.canReply
    else {
      return
    }
    dataSource?.draft.value.replyTarget = message
  }

  func cancelReply() {
    dataSource?.draft.value.replyTarget = nil
  }

  func attachPost(_ post: AppBskyFeedDefs.PostView) {
    guard let draft = dataSource?.draft else { return }
    draft.value.attachedEmbed = PendingChatShare.makePreviewEmbed(from: post)
    draft.value.postRef = ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
  }

  func removeAttachedEmbed() {
    dataSource?.draft.value.attachedEmbed = nil
    dataSource?.draft.value.postRef = nil
  }

  func requestReportMessage(id: String) {
    messageToReport = id
    showingReportSheet = true
  }

  func dismissReportMessage() {
    messageToReport = nil
    showingReportSheet = false
  }

  func originalMessageToReport(in chatManager: ChatManager) -> ChatBskyConvoDefs.MessageView? {
    guard let messageId = messageToReport, !convoId.isEmpty else { return nil }
    return chatManager.originalMessagesMap[convoId]?[messageId]
  }

  // MARK: - Pending Share Handoff

  /// Peeks for a pending shared post scoped to `sceneContext` and `currentUserDID`.
  /// Applies it immediately if no different post is attached; otherwise stages
  /// `shareAwaitingReplacement` and returns `true` so the view can present confirmation.
  @discardableResult
  func consumePendingShareIfNeeded(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore? = nil
  ) -> Bool {
    guard !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      boundAccountDID == currentUserDID,
      let pending = (store ?? .shared).peek(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: convoId
      ),
      let draft = dataSource?.draft
    else {
      return false
    }
    if let existing = draft.value.postRef, existing != pending.postRef {
      shareAwaitingReplacement = pending
      showingShareReplacementAlert = true
      return true
    }
    applyPendingShare(
      pending,
      sceneContext: sceneContext,
      currentUserDID: currentUserDID,
      store: store
    )
    return false
  }

  func applyPendingShare(
    _ pending: PendingChatShare,
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore? = nil
  ) {
    guard !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      boundAccountDID == currentUserDID,
      let draft = dataSource?.draft,
      let owned = (store ?? .shared).consume(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: convoId,
        expectedID: pending.id
      )
    else {
      return
    }
    owned.apply(to: &draft.value)
  }

  func keepCurrentSharedPost(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore? = nil
  ) {
    if !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      let pending = shareAwaitingReplacement
    {
      (store ?? .shared).consume(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: convoId,
        expectedID: pending.id
      )
    }
    clearShareReplacementPrompt()
  }

  func confirmReplaceSharedPost(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore? = nil
  ) {
    if let pending = shareAwaitingReplacement {
      applyPendingShare(
        pending,
        sceneContext: sceneContext,
        currentUserDID: currentUserDID,
        store: store
      )
    }
    clearShareReplacementPrompt()
  }

  func clearShareReplacementPrompt() {
    shareAwaitingReplacement = nil
    showingShareReplacementAlert = false
  }
}
