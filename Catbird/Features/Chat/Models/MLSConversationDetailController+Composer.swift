import CatbirdMLSCore
import Foundation
import Petrel

// MARK: - Composer, Media & Message Actions

extension MLSConversationDetailController {
  enum ImageFileLoadError: LocalizedError, Equatable, Sendable {
    case unreadableFile
    case fileTooLarge(maxBytes: Int)

    var errorDescription: String? {
      switch self {
      case .unreadableFile:
        return String(
          localized: "The selected file could not be read.",
          comment: "Error shown when an imported image file is not a readable regular file"
        )
      case .fileTooLarge(let maxBytes):
        let maxMB = max(1, maxBytes / (1024 * 1024))
        return String(
          localized: "This image is too large to attach (maximum \(maxMB) MB).",
          comment: "Error shown when an imported image file exceeds the size limit"
        )
      }
    }
  }

  /// Pre-read cap for raw image files imported from disk before re-encoding.
  static let maxImportImageFileBytes = 25 * 1024 * 1024

  var showsComposer: Bool {
    guard let dataSource,
      dataSource.hasResolvedConsent,
      !dataSource.isPendingRequest,
      !dataSource.isRemovedFromGroup
    else {
      return false
    }
    return !SendBlockedNotice.hidesComposer(
      for: dataSource.conversationRecoveryState,
      leave: dataSource.leavePresentation
    )
  }

  func resolvedImageSender(for appState: AppState) -> MLSImageSender {
    let currentDID = appState.userDID
    let currentCoordinator = appState.mlsCoordinator
    if let existing = imageSender,
      imageSenderAccountDID == currentDID,
      imageSenderCoordinator === currentCoordinator
    {
      return existing
    }
    let sender = MLSImageSender(client: appState.client, coordinator: currentCoordinator)
    imageSender = sender
    imageSenderAccountDID = currentDID
    imageSenderCoordinator = currentCoordinator
    return sender
  }

  func resetImageSender() {
    imageSender = nil
    imageSenderAccountDID = nil
    imageSenderCoordinator = nil
  }

  func beginEditing(_ message: MLSMessageAdapter) {
    guard showsComposer, message.canEdit else { return }
    editSession.begin(message)
    dataSource?.draftText = message.text
  }

  func cancelEditing() {
    editSession.cancel()
    dataSource?.draftText = ""
  }

  func submitMessageOrEdit(text: String) async {
    guard let dataSource else { return }
    if let messageToEdit = editSession.prepareSubmission(draftText: text) {
      let succeeded = await dataSource.editMessage(
        messageID: messageToEdit.id,
        newText: text
      )
      editSession.finish(succeeded: succeeded)
      if succeeded {
        dataSource.draftText = ""
      }
    } else {
      await dataSource.sendMessage(text: text)
    }
  }

  func requestDeleteForMe(_ message: MLSMessageAdapter) {
    guard message.canDeleteForMe else { return }
    deleteForMeMessageID = message.id
  }

  func cancelDeleteForMe() {
    deleteForMeMessageID = nil
  }

  func confirmDeleteForMe() async {
    guard let messageID = deleteForMeMessageID else { return }
    deleteForMeMessageID = nil
    await dataSource?.deleteMessageForMe(messageID: messageID)
  }

  func requestReportMessage(_ message: MLSMessageAdapter, currentUserDID: String) {
    let rootDID = MLSCredentialBinding.credentialRootDID(message.senderID)
    let resolvedDID = rootDID.isEmpty ? message.senderID : rootDID
    guard !MLSCredentialBinding.isSameAccount(resolvedDID, as: currentUserDID) else { return }
    let profile = dataSource?.enrichedProfilesSnapshot[MLSProfileEnricher.canonicalDID(resolvedDID)]
    reportTarget = MLSConversationModerationTarget(
      did: resolvedDID,
      handle: profile?.handle,
      displayName: message.senderDisplayName ?? profile?.displayName ?? resolvedDID,
      messageId: message.id
    )
  }

  func requestReportMember(_ member: MLSParticipantViewModel, displayName: String) {
    reportTarget = MLSConversationModerationTarget(
      did: member.id,
      handle: member.handle,
      displayName: displayName,
      messageId: nil
    )
  }

  func attachPost(_ post: AppBskyFeedDefs.PostView) {
    dataSource?.attachedEmbed = .post(PendingChatShare.makeMLSPostEmbed(from: post))
  }

  func attachGIF(_ gif: TenorGif) {
    let mp4URL =
      gif.media_formats.mp4?.url
      ?? gif.media_formats.loopedmp4?.url
      ?? gif.media_formats.tinymp4?.url
      ?? gif.media_formats.nanomp4?.url
    guard let mp4URL else { return }
    let thumbnailURL = gif.media_formats.tinygif?.url ?? gif.media_formats.gif?.url
    let dims = gif.media_formats.mp4?.dims
    let width = dims?.first
    let height = (dims?.count ?? 0) > 1 ? dims?[1] : nil
    dataSource?.attachedEmbed = .gif(
      MLSGIFEmbed(
        tenorURL: "https://tenor.com/view/\(gif.id)",
        mp4URL: mp4URL,
        title: gif.content_description,
        thumbnailURL: thumbnailURL,
        width: width,
        height: height
      )
    )
  }

  func removeAttachedEmbed() {
    dataSource?.attachedEmbed = nil
  }

  // MARK: - Pending Share Handoff

  /// Peeks for a pending shared post scoped to `sceneContext` and `currentUserDID`.
  /// Applies it immediately if no attachment is staged; otherwise stages
  /// `shareAwaitingReplacement` and returns `true` so the view can present confirmation.
  @discardableResult
  func consumePendingShareIfNeeded(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore = .shared,
    onApplied: (() -> Void)? = nil
  ) -> Bool {
    guard !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      let dataSource,
      let pending = store.peek(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: conversationId
      )
    else {
      return false
    }
    if dataSource.attachedEmbed != nil {
      shareAwaitingReplacement = pending
      showingShareReplacementAlert = true
      return true
    }
    applyPendingShare(
      pending,
      sceneContext: sceneContext,
      currentUserDID: currentUserDID,
      store: store,
      onApplied: onApplied
    )
    return false
  }

  func applyPendingShare(
    _ pending: PendingChatShare,
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore = .shared,
    onApplied: (() -> Void)? = nil
  ) {
    guard !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      let dataSource,
      let owned = store.consume(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: conversationId,
        expectedID: pending.id
      )
    else {
      return
    }
    dataSource.attachedEmbed = .post(owned.resolvedMLSPostEmbed())
    onApplied?()
  }

  func keepCurrentSharedPost(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore = .shared
  ) {
    if !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      let pending = shareAwaitingReplacement
    {
      store.consume(
        sceneID: sceneContext.sceneID,
        accountDID: sceneContext.accountDID,
        convoId: conversationId,
        expectedID: pending.id
      )
    }
    clearShareReplacementPrompt()
  }

  func confirmReplaceSharedPost(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: PendingChatShareStore = .shared,
    onApplied: (() -> Void)? = nil
  ) {
    if let pending = shareAwaitingReplacement {
      applyPendingShare(
        pending,
        sceneContext: sceneContext,
        currentUserDID: currentUserDID,
        store: store,
        onApplied: onApplied
      )
    }
    clearShareReplacementPrompt()
  }

  func clearShareReplacementPrompt() {
    shareAwaitingReplacement = nil
    showingShareReplacementAlert = false
  }

  /// Validates file size and reads raw image bytes off `@MainActor` with balanced
  /// security-scoped resource access.
  nonisolated static func readImageFileData(
    from url: URL,
    maxBytes: Int = maxImportImageFileBytes
  ) async throws -> Data {
    try await Task.detached(priority: .userInitiated) {
      let accessed = url.startAccessingSecurityScopedResource()
      defer {
        if accessed {
          url.stopAccessingSecurityScopedResource()
        }
      }
      let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      if values.isRegularFile == false {
        throw ImageFileLoadError.unreadableFile
      }
      if let fileSize = values.fileSize, fileSize > maxBytes {
        throw ImageFileLoadError.fileTooLarge(maxBytes: maxBytes)
      }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      if data.count > maxBytes {
        throw ImageFileLoadError.fileTooLarge(maxBytes: maxBytes)
      }
      return data
    }.value
  }
}
