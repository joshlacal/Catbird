import SwiftUI

#if os(iOS)
import UIKit
#endif

extension PostComposerViewModel.MediaItem {
  static func capturedVideo(url: URL) -> Self {
    var item = Self(url: url)
    item.isLoading = true
    item.videoData = nil
    return item
  }
}

extension PostComposerViewModel {
  @MainActor
  func ingestCapturedPhoto(_ data: Data) {
    videoItem = nil
    selectedGif = nil
    guard mediaItems.count < maxImagesAllowed else {
      logger.debug("ingestCapturedPhoto: at image limit, ignoring capture")
      return
    }

    var item = MediaItem()
    item.rawData = data
    item.isLoading = true
    let id = item.id
    mediaItems.append(item)
    syncMediaStateToCurrentThread()

    let context = mediaLoadContext()
    let writesDraftFile = ownsEditingDraft
    let attempt = mediaPreviewLoads.begin(for: id)

    Task { @MainActor [weak self, weak session = editingSession] in
      let (preview, draftFile) = await Self.prepareImageAttachment(
        data, writesDraftFile: writesDraftFile
      )
      guard let self else {
        Self.releaseUnusedDraftImageFile(draftFile, session: session)
        return
      }
      self.applyCapturedPhotoPreparation(
        id: id,
        data: data,
        prepared: (preview, draftFile),
        attempt: attempt,
        context: context
      )
    }
  }

  @MainActor
  private func applyCapturedPhotoPreparation(
    id: UUID,
    data: Data,
    prepared: (preview: ComposerImagePreparation.Preview?, draftFile: DraftImageWrite?),
    attempt: MediaPreviewLoadAttempt,
    context: MediaLoadContext
  ) {
    let (preview, draftFile) = prepared
    defer {
      if mediaPreviewLoads.finish(attempt, for: id) {
        finishMediaLoad(withId: id, context: context)
      }
    }
    guard
      !Task.isCancelled,
      mediaPreviewLoads.owns(attempt, for: id),
      ownsMediaLoadDraft(context),
      let preview
    else {
      releaseUnusedDraftImageFile(draftFile)
      return
    }

    var applied = false
    if let index = mediaItems.firstIndex(where: { $0.id == id }),
      mediaItems[index].rawData == data
    {
      mediaItems[index].applyPreview(preview)
      mediaItems[index].isLoading = false
      applied = true
    }
    for entryIndex in threadEntries.indices {
      guard
        let index = threadEntries[entryIndex].mediaItems.firstIndex(where: { $0.id == id }),
        threadEntries[entryIndex].mediaItems[index].rawData == data
      else { continue }
      threadEntries[entryIndex].mediaItems[index].applyPreview(preview)
      threadEntries[entryIndex].mediaItems[index].isLoading = false
      applied = true
    }

    guard applied else {
      releaseUnusedDraftImageFile(draftFile)
      return
    }
    if let draftFile {
      rememberDraftImageFile(draftFile, for: id, data: data, claim: context.claim)
    }
    if ownsMediaLoad(context) {
      syncMediaStateToCurrentThread()
    }
    saveDraftIfNeeded(claim: context.claim)
  }

  @MainActor
  func ingestCapturedVideo(_ url: URL) async {
    mediaItems.removeAll()
    selectedGif = nil
    let item = MediaItem.capturedVideo(url: url)
    videoItem = item
    syncMediaStateToCurrentThread()
    saveDraftIfNeeded()
    await loadVideoThumbnail(for: item)
    await checkVideoUploadEligibility(force: true)
    syncMediaStateToCurrentThread()
    saveDraftIfNeeded()
  }
}
