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
      defer {
        if self.mediaPreviewLoads.finish(attempt, for: id) {
          self.finishMediaLoad(withId: id, context: context)
        }
      }
      guard !Task.isCancelled,
            self.mediaPreviewLoads.owns(attempt, for: id),
            self.ownsMediaLoadDraft(context),
            let preview else {
        self.releaseUnusedDraftImageFile(draftFile)
        return
      }

      var applied = false
      if let index = self.mediaItems.firstIndex(where: { $0.id == id }),
         self.mediaItems[index].rawData == data {
        self.mediaItems[index].applyPreview(preview)
        self.mediaItems[index].isLoading = false
        applied = true
      }
      for entryIndex in self.threadEntries.indices {
        guard let index = self.threadEntries[entryIndex].mediaItems.firstIndex(where: { $0.id == id }),
              self.threadEntries[entryIndex].mediaItems[index].rawData == data else { continue }
        self.threadEntries[entryIndex].mediaItems[index].applyPreview(preview)
        self.threadEntries[entryIndex].mediaItems[index].isLoading = false
        applied = true
      }

      guard applied else {
        self.releaseUnusedDraftImageFile(draftFile)
        return
      }
      if let draftFile {
        self.rememberDraftImageFile(draftFile, for: id, data: data, claim: context.claim)
      }
      if self.ownsMediaLoad(context) {
        self.syncMediaStateToCurrentThread()
      }
      self.saveDraftIfNeeded(claim: context.claim)
    }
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
