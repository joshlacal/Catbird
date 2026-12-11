//
//  PostComposerViewUIKit+Actions.swift
//  Catbird
//

import SwiftUI
import Petrel
import os
import PhotosUI

private let pcActionsLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Catbird", category: "PostComposerActions")

extension PostComposerViewUIKit {
  func attachPastedImages(_ providers: [NSItemProvider], to vm: PostComposerViewModel) {
    guard !providers.isEmpty, !isSubmitting else { return }
    pendingPasteCount += 1
    Task { @MainActor in
      defer { pendingPasteCount -= 1 }
      await vm.handleMediaPaste(providers)
    }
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

  func saveDraftAndDismiss(vm: PostComposerViewModel) {
    guard let snapshot = vm.captureEditingSnapshot() else { return }
    do {
      _ = try editingSession.stash(snapshot)
      suppressAutoSaveOnDismiss = true
      vm.clearAll()
      dismissReason = .discard
      dismiss()
    } catch {
      appState.toastManager.show(
        ToastItem(message: error.localizedDescription, icon: "exclamationmark.triangle.fill")
      )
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
    guard vm.destination == .public else { return }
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
    if vm.pendingAudioThreadEntryID == entry.id { return true }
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
    let validation = vm.submitValidationState
    guard canSubmit(vm: vm) else {
      pcActionsLogger.warning("PostComposerActions: Submit blocked - \(validation.message ?? "unknown validation failure")")
      return 
    }
    pcActionsLogger.info("PostComposerActions: Submit initiated - isThreadMode: \(vm.isThreadMode), text length: \(vm.postText.count), media: \(vm.mediaItems.count), video: \(vm.videoItem != nil), gif: \(vm.selectedGif != nil)")
    isSubmitting = true
    
    Task { @MainActor in
      // If offline for a public post/thread, validate local gates and queue immediately
      // instead of waiting on a network timeout.
      if !appState.networkMonitor.isConnected && vm.destination == .public {
        do {
          try appState.ageAccess.require(.generalContent)
          try vm.ensureDraftReferencesReadyForPosting()
          await enqueueInOutboxAndDismiss(vm: vm)
          return
        } catch {
          isSubmitting = false
          pcActionsLogger.error("PostComposerActions: Offline submit blocked by validation - error: \(String(describing: error), privacy: .public)")
          vm.saveDraftIfNeeded()
          if let message = PostComposerErrorCopy.message(for: error, isThread: vm.isThreadMode) {
            appState.toastManager.show(ToastItem(
              message: message, icon: "exclamationmark.triangle.fill", duration: 4
            ))
          }
          return
        }
      }

      do {
        let completed: Bool
        if vm.isThreadMode {
          completed = try await vm.createThread()
        } else {
          completed = try await vm.createPost()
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
        pcActionsLogger.error("PostComposerActions: Submit failed - error: \(String(describing: error), privacy: .public)")
        if PostComposerRetryClassifier.shouldEnqueueForRetry(
          error,
          destination: vm.destination,
          isNetworkConnected: appState.networkMonitor.isConnected
        ) {
          await enqueueInOutboxAndDismiss(vm: vm)
          return
        }

        isSubmitting = false
        vm.saveDraftIfNeeded()
        if let message = PostComposerErrorCopy.message(for: error, isThread: vm.isThreadMode) {
          appState.toastManager.show(ToastItem(
            message: message, icon: "exclamationmark.triangle.fill", duration: 4
          ))
        }
      }
    }
  }

  @MainActor
  private func enqueueInOutboxAndDismiss(vm: PostComposerViewModel) async {
    let isThread = vm.isThreadMode && vm.threadEntries.count > 1
    let editingSnapshot = vm.captureEditingSnapshot()
    let draft = vm.saveDraftState()
    let queuedItem = await ComposerOutbox.shared.enqueue(
      draft: draft,
      accountDID: appState.userDID
    )
    #if os(iOS)
    if #available(iOS 13.0, *) {
      BGTaskSchedulerManager.schedule()
    }
    #endif
    if let editingSnapshot {
      _ = editingSession.completeSubmission(editingSnapshot)
    }
    suppressAutoSaveOnDismiss = true
    vm.clearAll()
    isSubmitting = false
    dismissReason = .submit
    dismiss()

    let toastMessage: String
    if !appState.networkMonitor.isConnected {
      toastMessage = isThread
        ? String(localized: "Thread queued — will send when back online", comment: "Toast shown when a thread is queued while offline")
        : String(localized: "Post queued — will send when back online", comment: "Toast shown when a post is queued while offline")
      appState.toastManager.show(ToastItem(
        message: toastMessage,
        icon: "clock.arrow.circlepath",
        duration: 4
      ))
    } else {
      toastMessage = isThread
        ? String(localized: "Thread queued for automatic retry", comment: "Toast shown when a thread is queued after a transient network error")
        : String(localized: "Post queued for automatic retry", comment: "Toast shown when a post is queued after a transient network error")
      let capturedAppState = appState
      appState.toastManager.show(ToastItem(
        message: toastMessage,
        icon: "clock.arrow.circlepath",
        duration: 4,
        actionTitle: String(localized: "Retry", comment: "Toast action button to immediately retry a queued post"),
        action: {
          Task { @MainActor in
            await ComposerOutbox.shared.retryNow(id: queuedItem.id, appState: capturedAppState)
          }
        }
      ))
    }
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
