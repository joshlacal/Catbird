//
//  PostComposerViewUIKit+Actions.swift
//  Catbird
//

import Petrel
import PhotosUI
import SwiftUI
import os

private let pcActionsLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerActions")

extension PostComposerViewUIKit {
  func attachPastedImages(_ providers: [NSItemProvider], to vm: PostComposerViewModel) {
    guard revision == nil, !vm.isEditingPollPost, !providers.isEmpty, !isSubmitting else { return }
    pendingPasteCount += 1
    Task { @MainActor in
      defer { pendingPasteCount -= 1 }
      await vm.handleMediaPaste(providers)
    }
  }

  func handleDroppedImageProviders(_ providers: [NSItemProvider], to vm: PostComposerViewModel) -> Bool {
    guard revision == nil, !isSubmitting, vm.canAddMoreMedia else { return false }
    let accepted = providers.filter(ComposerImageInput.canAcceptDrop)
    guard !accepted.isEmpty else { return false }
    attachPastedImages(accepted, to: vm)
    return true
  }

  
  enum PendingMediaReplacement: Equatable {
    case video
    case gif
    case audio
    case recordVideo

    var replacementTitle: LocalizedStringResource {
      switch self {
      case .video, .recordVideo:
        return LocalizedStringResource("Replace Existing Media with Video?", comment: "Confirmation title when attaching video would replace existing media")
      case .gif:
        return LocalizedStringResource("Replace Existing Media with GIF?", comment: "Confirmation title when attaching a GIF would replace existing media")
      case .audio:
        return LocalizedStringResource("Replace Existing Media with Audio?", comment: "Confirmation title when recording audio would replace existing media")
      }
    }
  }

  func cancelAction(vm: PostComposerViewModel) {
    if let revision {
      if revision.hasChanges(in: vm) { showingDismissAlert = true } else { dismiss() }
      return
    }
    pcActionsLogger.info("PostComposerActions: Cancel tapped")
    if hasContent(vm: vm) || editingSession.savedDraftID != nil {
      pcActionsLogger.info("PostComposerActions: Showing dismiss alert due to content or saved draft")
      showingDismissAlert = true
    } else {
      pcActionsLogger.info("PostComposerActions: Discarding empty composer")
      let ended = vm.isReply ? vm.minimizeEditingDraft() : vm.discardEditingDraft()
      guard ended else { return }
      dismissReason = .discard
      dismiss()
    }
  }

  /// The UIKit delegate deliberately leaves marked text out of the draft until
  /// the keyboard confirms it. Never send or stash the previous value instead.
  private func inputIsCommitted(_ vm: PostComposerViewModel) -> Bool {
    #if os(iOS)
    if vm.activeRichTextView?.markedTextRange != nil {
      appState.toastManager.show(ToastItem(
        message: String(localized: "Confirm the text on your keyboard first."),
        icon: "keyboard"
      ))
      return false
    }
    #endif
    return true
  }

  func saveDraftAndDismiss(vm: PostComposerViewModel) {
    guard !isSubmitting, inputIsCommitted(vm), let snapshot = vm.captureEditingSnapshot() else { return }
    do {
      _ = try editingSession.stash(snapshot)
      suppressAutoSaveOnDismiss = true
      vm.clearAll()
      dismissReason = .discard
      dismiss()
    } catch {
      Logger(subsystem: "blue.catbird", category: "PostComposerActions")
        .error("Failed to save draft before dismiss: \(error.localizedDescription, privacy: .public)")
      if let message = UserFacingError.message(
        for: error,
        action: String(localized: "save this draft", comment: "Action phrase when saving a draft before dismissing the composer fails")
      ) {
        appState.toastManager.show(
          ToastItem(message: message, icon: "exclamationmark.triangle.fill")
        )
      }
    }
  }

  func revertSavedDraftAndDismiss(vm: PostComposerViewModel) {
    guard vm.revertEditingDraft() else { return }
    suppressAutoSaveOnDismiss = true
    dismissReason = .discard
    dismiss()
  }

  func discardDraftAndDismiss(vm: PostComposerViewModel) {
    guard vm.discardEditingDraft() else { return }
    suppressAutoSaveOnDismiss = true
    dismissReason = .discard
    dismiss()
  }

  func presentCameraCapture(_ mode: CameraCaptureMode, vm: PostComposerViewModel) {
    switch mode {
    case .photo:
      guard vm.canAddMoreMedia else { return }
      activeCameraCaptureMode = .photo
    case .video:
      requestSingleMediaAction(.recordVideo, vm: vm)
    case .photoOrVideo:
      guard vm.canAddMoreMedia else { return }
      // A video replaces whatever is attached, and that question is asked before the
      // camera opens. With something attached, the camera therefore takes photos only.
      let videoFits = vm.destination == .public && !vm.hasAttachedMediaForReplacementPrompt
      activeCameraCaptureMode = videoFits ? .photoOrVideo : .photo
    }
  }

  func requestSingleMediaAction(_ target: PendingMediaReplacement, vm: PostComposerViewModel) {
    guard vm.destination == .public, !vm.isEditingPollPost else { return }
    if target == .audio, vm.pendingAudioURL != nil {
      showingAudioVisualizerPreview = true
      return
    }
    if vm.hasAttachedMediaForReplacementPrompt {
      pendingMediaReplacement = target
      return
    }
    openSingleMediaTarget(target)
  }

  func executePendingMediaReplacement(_ target: PendingMediaReplacement, vm: PostComposerViewModel) {
    let mediaIDs = vm.mediaItems.map(\.id)
    for id in mediaIDs {
      vm.removeMediaItem(withId: id)
    }
    if let videoID = vm.videoItem?.id {
      vm.removeMediaItem(withId: videoID)
    }
    if vm.selectedGif != nil {
      vm.removeSelectedGif()
    }
    if vm.pendingAudioURL != nil {
      vm.removePendingAudio()
    }
    pendingMediaReplacement = nil
    openSingleMediaTarget(target)
  }

  private func openSingleMediaTarget(_ target: PendingMediaReplacement) {
    switch target {
    case .video:
      videoPickerVisible = true
    case .gif:
      showingGifPicker = true
    case .audio:
      showingAudioRecorder = true
    case .recordVideo:
      activeCameraCaptureMode = .video
    }
  }

  func handleCapturedMedia(_ media: CapturedMedia, vm: PostComposerViewModel) {
    activeCameraCaptureMode = nil
    switch media {
    case .photo(let data):
      vm.ingestCapturedPhoto(data)
    case .video(let url):
      Task { @MainActor in
        await vm.ingestCapturedVideo(url)
      }
    }
  }

  func isThreadEntryNonEmpty(_ entry: ThreadEntry, at index: Int, vm: PostComposerViewModel) -> Bool {
    if entry.topic != nil || vm.pendingAudioThreadEntryID == entry.id { return true }
    if index == vm.currentThreadIndex {
      return !vm.postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !vm.mediaItems.isEmpty
        || vm.videoItem != nil
        || vm.selectedGif != nil
        || vm.quotedPost != nil
        || !vm.outlineTags.isEmpty
        || vm.selectedEmbedURL != nil
    }
    return !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !entry.mediaItems.isEmpty
      || entry.videoItem != nil
      || entry.selectedGif != nil
      || entry.quotedPost != nil
      || entry.draftQuotedPostURI != nil
      || !entry.outlineTags.isEmpty
      || !entry.hashtags.isEmpty
      || entry.selectedEmbedURL != nil
  }
  
  func submitAction(vm: PostComposerViewModel) {
    guard !isSubmitting, inputIsCommitted(vm) else { return }
    if let revision {
      saveRevision(revision, vm: vm)
      return
    }
    let validation = vm.submitValidationState
    guard canSubmit(vm: vm) else {
      pcActionsLogger.warning("PostComposerActions: Submit blocked - \(validation.message ?? "unknown validation failure")")
      return 
    }
    guard !appState.isAccountSwitchSuspended, let snapshot = vm.captureEditingSnapshot() else { return }
    let content = vm.editingContent()
    let isPublicDestination = vm.destination == .public
    isSubmitting = true

    Task { @MainActor in
      let preassignedRKeys: [String] = isPublicDestination ? await vm.preassignRecordKeys() : []
      guard stillOwnsSubmission(vm, snapshot: snapshot, content: content) else {
        isSubmitting = false
        return
      }

      if isPublicDestination, !appState.networkMonitor.isConnected, !appState.userDID.isEmpty {
        do {
          try appState.ageAccess.require(.generalContent)
          try vm.ensureDraftReferencesReadyForPosting()
        } catch {
          isSubmitting = false
          pcActionsLogger.error("PostComposerActions: Offline enqueue blocked by preflight - error: \(String(describing: error), privacy: .public)")
          vm.saveDraftIfNeeded()
          if let message = PostComposerErrorCopy.message(for: error, isThread: vm.isThreadMode) {
            appState.toastManager.show(ToastItem(
              message: message, icon: "exclamationmark.triangle.fill", duration: 4
            ))
          }
          return
        }
        enqueueToOutboxAndDismiss(vm: vm, snapshot: snapshot, content: content, recordKeys: preassignedRKeys)
        return
      }

      do {
        let completed: Bool
        if vm.isThreadMode {
          completed = try await vm.createThread(recordKeys: preassignedRKeys.isEmpty ? nil : preassignedRKeys)
        } else {
          completed = try await vm.createPost(recordKey: preassignedRKeys.first)
        }
        guard completed else {
          isSubmitting = false
          vm.saveDraftIfNeeded()
          appState.toastManager.show(ToastItem(
            message: String(localized: "Your newer draft changes have been kept.", comment: "Toast shown when newer edits made during submission are preserved"),
            icon: "doc.text"
          ))
          return
        }
        vm.clearAll()
        dismissReason = .submit
        dismiss()
      } catch {
        let disposition = PostComposerErrorClassifier.classify(
          error,
          isOffline: !appState.networkMonitor.isConnected
        )
        switch disposition {
        case .cancelled:
          isSubmitting = false
          return
        case .transient where isPublicDestination && !appState.userDID.isEmpty:
          pcActionsLogger.info("PostComposerActions: Transient submit failure; queueing in ComposerOutbox - error: \(String(describing: error), privacy: .public)")
          enqueueToOutboxAndDismiss(vm: vm, snapshot: snapshot, content: content, recordKeys: preassignedRKeys)
        case .transient, .terminal:
          isSubmitting = false
          pcActionsLogger.error("PostComposerActions: Submit failed - error: \(String(describing: error), privacy: .public)")
          vm.saveDraftIfNeeded()
          if let message = PostComposerErrorCopy.message(for: error, isThread: vm.isThreadMode) {
            appState.toastManager.show(ToastItem(
              message: message, icon: "exclamationmark.triangle.fill", duration: 4
            ))
          }
        }
      }
    }
  }

  private func stillOwnsSubmission(
    _ vm: PostComposerViewModel, snapshot: ComposerEditingSnapshot, content: PostComposerViewModel.EditingContent
  ) -> Bool {
    !Task.isCancelled && !appState.isAccountSwitchSuspended && vm.ownsEditingDraft
      && snapshot.claim == vm.editingClaim && snapshot.claim.accountDID == appState.userDID
      && editingSession.snapshot()?.revision == snapshot.revision && vm.editingContent() == content
  }

  private func enqueueToOutboxAndDismiss(
    vm: PostComposerViewModel, snapshot: ComposerEditingSnapshot,
    content: PostComposerViewModel.EditingContent, recordKeys: [String]
  ) {
    guard stillOwnsSubmission(vm, snapshot: snapshot, content: content) else {
      isSubmitting = false
      return
    }
    let isThread = snapshot.draft.isThreadMode
    guard let item = ComposerOutbox.shared.enqueuePrepared(
      draft: snapshot.draft, accountDID: snapshot.claim.accountDID, recordKeys: recordKeys
    ) else {
      isSubmitting = false
      vm.saveDraftIfNeeded()
      appState.toastManager.show(ToastItem(
        message: String(localized: "Couldn’t queue this post. Your draft is still open."),
        icon: "exclamationmark.triangle"
      ))
      return
    }

    guard vm.completeEditingSubmission(snapshot, content: content) else {
      isSubmitting = false
      appState.toastManager.show(ToastItem(
        message: String(localized: "Post queued. The draft is still open. Check the outbox before posting again."),
        icon: "icloud.and.arrow.up"
      ))
      return
    }
    suppressAutoSaveOnDismiss = true
    isSubmitting = false
    vm.clearAll()

    #if os(iOS)
    BGTaskSchedulerManager.schedule()
    #endif

    let toastMessage = isThread
      ? String(localized: "Thread queued — will send when online.", comment: "Toast shown when a thread is queued in the outbox for offline retry.")
      : String(localized: "Post queued — will send when online.", comment: "Toast shown when a post is queued in the outbox for offline retry.")
    let capturedAppState = appState
    appState.toastManager.show(ToastItem(
      message: toastMessage,
      icon: "icloud.and.arrow.up",
      duration: 4.0,
      actionTitle: String(localized: "Retry", comment: "Toast action button to retry a queued outbox post immediately."),
      action: {
        Task { @MainActor in
          await ComposerOutbox.shared.retryNow(id: item.id, appState: capturedAppState)
        }
      }
    ))

    dismissReason = .submit
    dismiss()
  }
  
  func canSubmit(vm: PostComposerViewModel) -> Bool {
    guard vm.canPostToDestination else { return false }
    return vm.submitValidationState.canSubmit && !isSubmitting && !hasPendingMediaIntent
  }
  
  func insertEmoji(_ emoji: String, vm: PostComposerViewModel) {
    pcActionsLogger.info("PostComposerActions: Inserting emoji '\(emoji)' at cursor position \(vm.cursorPosition)")
    var attributed = vm.richAttributedText
    let plainText = attributed.string as NSString
    let insertionPoint = min(max(0, vm.cursorPosition), plainText.length)
    
    let mutable = NSMutableAttributedString(attributedString: attributed)
    mutable.replaceCharacters(in: NSRange(location: insertionPoint, length: 0), with: emoji)
    vm.richAttributedText = mutable
    vm.cursorPosition = insertionPoint + (emoji as NSString).length
    pendingSelectionRange = NSRange(location: vm.cursorPosition, length: 0)
    pcActionsLogger.debug("PostComposerActions: Emoji inserted, new cursor position: \(vm.cursorPosition)")
  }
  
  func presentPhotoPicker(vm: PostComposerViewModel) {
    guard vm.canAddMoreMedia else { return }
    #if DEBUG
    if let transport = appState.e2eCircleTransport {
      vm.ingestCapturedPhoto(transport.fixtureImageData)
      return
    }
    #endif
    photoPickerVisible = true
  }
  
  func handleMediaSelection(from items: [PhotosPickerItem], isVideo: Bool = false, vm: PostComposerViewModel) {
    guard !items.isEmpty else { return }
    pcActionsLogger.info("PostComposerActions: Handling media selection - items: \(items.count), isVideo: \(isVideo)")
    Task {
      if isVideo {
        if let item = items.first {
          pcActionsLogger.debug("PostComposerActions: Processing video selection")
          await vm.processVideoSelection(item)
        }
      } else {
        pcActionsLogger.debug("PostComposerActions: Processing photo selection")
        await vm.processPhotoSelection(items)
      }
      await MainActor.run {
        photoPickerItems = []
        videoPickerItems = []
        pcActionsLogger.debug("PostComposerActions: Media picker items cleared")
      }
    }
  }
}
