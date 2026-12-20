import CatbirdShared
import Foundation
import os
import PhotosUI
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Media Management Extension

extension PostComposerViewModel {
    
    // MARK: - Adding Media Items
    
    @MainActor
    func addMediaItems(_ items: [PhotosPickerItem]) async {
      let context = mediaLoadContext()
      guard ownsMediaLoad(context) else { return }
      guard videoItem == nil, selectedGif == nil else {
        alertItem = AlertItem(
          title: String(localized: "One Kind of Media per Post", comment: "Alert title when mixing incompatible media types on a post"),
          message: String(localized: "Remove the existing video or GIF before adding images.", comment: "Alert message instructing user to remove existing video or GIF before adding images")
        )
        return
      }
      let availableSlots = max(0, maxImagesAllowed - mediaItems.count)
      guard availableSlots > 0 else { return }
      let newMediaItems = items.prefix(availableSlots).map { MediaItem(pickerItem: $0) }
      mediaItems.append(contentsOf: newMediaItems)
      syncMediaStateToCurrentThread()
      saveDraftIfNeeded()

      // Show all placeholders before starting their single transfer. Each loader has its own
      // deadline, so this group never waits for an uncooperative Photos operation itself.
      await withTaskGroup(of: Void.self) { group in
        for id in newMediaItems.map(\.id) {
          let attempt = mediaPreviewLoads.begin(for: id)
          group.addTask { @MainActor [weak self] in
            await self?.loadImageForItem(withId: id, context: context, attempt: attempt)
          }
        }
      }
      guard !Task.isCancelled, ownsMediaLoad(context) else { return }
      syncMediaStateToCurrentThread()
      saveDraftIfNeeded()
    }

    @MainActor
    func retryMediaLoading(withId id: UUID) async {
        let context = mediaLoadContext()
        if let item = videoItem, item.id == id {
            guard !item.isLoading else { return }
            await loadVideoThumbnail(for: item)
        } else {
            guard let item = mediaItems.first(where: { $0.id == id }), !item.isLoading else { return }
            await loadImageForItem(withId: id)
        }
        guard !Task.isCancelled, ownsMediaLoad(context) else { return }
        syncMediaStateToCurrentThread()
        saveDraftIfNeeded()
    }

    // MARK: - Media State Synchronization
    
    func syncMediaStateToCurrentThread() {
        if isThreadMode && threadEntries.indices.contains(currentThreadIndex) {
            threadEntries[currentThreadIndex].mediaItems = mediaItems
            threadEntries[currentThreadIndex].videoItem = videoItem
            threadEntries[currentThreadIndex].selectedGif = selectedGif
        }
    }

    func ownsMediaPreviewLoad(
      _ attempt: MediaPreviewLoadAttempt, for id: UUID, context: MediaLoadContext
    ) -> Bool {
      !Task.isCancelled && mediaPreviewLoads.owns(attempt, for: id) && ownsMediaLoad(context)
    }

    @MainActor
    func loadImageForItem(
      withId id: UUID, context suppliedContext: MediaLoadContext? = nil,
      attempt suppliedAttempt: MediaPreviewLoadAttempt? = nil
    ) async {
      let context = suppliedContext ?? mediaLoadContext()
      let attempt = suppliedAttempt ?? mediaPreviewLoads.begin(for: id)
      defer {
        if mediaPreviewLoads.finish(attempt, for: id) {
          finishMediaLoad(withId: id, context: context)
        }
      }
      guard ownsMediaPreviewLoad(attempt, for: id, context: context),
            let index = mediaItems.firstIndex(where: { $0.id == id }) else { return }
      let item = mediaItems[index]
      mediaItems[index].isLoading = true

      do {
        let data: Data
        if let rawData = item.rawData {
          data = rawData
        } else if let url = item.rawImageURL {
          data = try await attempt.value {
            try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
          }
        } else if let pickerItem = item.pickerItem {
          guard let loaded = try await attempt.value({
            try await pickerItem.loadTransferable(type: Data.self)
          }) else { throw MediaPreviewImageError.unavailable }
          data = loaded
        } else {
          throw MediaPreviewImageError.unavailable
        }

        guard ownsMediaPreviewLoad(attempt, for: id, context: context),
              let currentIndex = mediaItems.firstIndex(where: { $0.id == id }) else { return }
        // Keep the bytes even if decoding or conversion fails, so retry never loses the source.
        mediaItems[currentIndex].rawData = data
        if isDataAnimatedGIF(data) {
          mediaItems[currentIndex].isGifConversion = true
          guard mediaItems.count == 1, videoItem == nil, selectedGif == nil else {
            alertItem = AlertItem(
              title: String(localized: "GIF Needs Its Own Post", comment: "Alert title when attaching an animated GIF while other media is present"),
              message: String(localized: "An animated GIF becomes a video. Remove the other attachments before retrying this GIF.", comment: "Alert message explaining animated GIF conversion requires removing other attachments")
            )
            return
          }
          let url = try await attempt.value { try await Self.convertGIFToVideo(data) }
          guard ownsMediaPreviewLoad(attempt, for: id, context: context),
                mediaItems.count == 1, videoItem == nil, selectedGif == nil,
                let current = mediaItems.first(where: { $0.id == id }) else { return }
          var converted = current
          converted.rawVideoURL = url
          converted.isGifConversion = true
          mediaItems.removeAll(where: { $0.id == id })
          videoItem = converted
          // A new thumbnail attempt supersedes this conversion's token.
          await loadVideoThumbnail(for: converted)
          return
        }
        let (preview, draftFile) = await Self.prepareImageAttachment(
          data, writesDraftFile: ownsEditingDraft
        )
        guard let preview else { throw MediaPreviewImageError.unavailable }
        guard ownsMediaPreviewLoad(attempt, for: id, context: context),
              let previewIndex = mediaItems.firstIndex(where: { $0.id == id }),
              mediaItems[previewIndex].rawData == data else {
          // Removed, replaced or discarded while the file was written.
          releaseUnusedDraftImageFile(draftFile)
          return
        }
        mediaItems[previewIndex].applyPreview(preview)
        if let draftFile {
          rememberDraftImageFile(draftFile, for: id, data: data, claim: context.claim)
        }
      } catch is CancellationError {
        // The matching finalizer exposes Retry without removing the attachment.
      } catch {
        guard ownsMediaPreviewLoad(attempt, for: id, context: context),
              mediaItems.contains(where: { $0.id == id }) else { return }
        let message = error is MediaPreviewLoadError
          ? String(localized: "Preview preparation timed out. The attachment is still here. Retry when it is available on this device.", comment: "Alert message when loading media preview from Photos or iCloud times out")
          : String(localized: "Retry this attachment or remove it before posting.", comment: "Alert message when loading an image attachment fails")
        alertItem = AlertItem(
          title: String(localized: "Couldn’t Load Image", comment: "Alert title when an attached image fails to load"),
          message: message
        )
      }
    }

    /// Decodes the thumbnail and, when this composer saves drafts, writes the attachment's
    /// draft file, both away from the main actor. The picker, paste and Genmoji paths use it.
    static func prepareImageAttachment(
      _ data: Data, writesDraftFile: Bool
    ) async -> (ComposerImagePreparation.Preview?, DraftImageWrite?) {
      await Task.detached(priority: .userInitiated) {
        let preview = ComposerImagePreparation.makePreviewSynchronously(from: data)
        let draftFile = writesDraftFile && preview != nil ? CodableMediaItem.writeImageData(data) : nil
        return (preview, draftFile)
      }.value
    }

    // MARK: - Removing Media Items

    func removeMediaItem(at index: Int) {
        guard mediaItems.indices.contains(index) else { return }
        let id = mediaItems[index].id
        removeMediaItem(withId: id)
    }

    /// Removing an attachment never deletes its file: a saved draft row, a recovery envelope,
    /// another scene or the source account of a handoff may still reference it. A photo file
    /// this composition created stays one of its files, so when the composition ends (discarded,
    /// posted, saved as a draft, closed as an empty reply or replaced) the file is removed if
    /// nothing else names it (SceneComposerEditingSession). Any other draft photo that nothing
    /// names or uses for a week is left to DraftImageOrphanSweep.
    func removeMediaItem(withId id: UUID) {
        mediaPreviewLoads.cancel(for: id)
        if videoItem?.id == id {
            videoItem = nil
            videoUploadBlockedReason = nil
            videoUploadBlockedCode = nil
        } else {
            mediaItems.removeAll(where: { $0.id == id })
        }
        // Sync media state to current thread
        syncMediaStateToCurrentThread()
        
        // Save draft after removing media
        saveDraftIfNeeded()
    }

    // MARK: - Reorder Media Items
    @MainActor
    func moveMediaItemLeft(id: UUID) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        mediaItems.swapAt(idx, idx - 1)
        syncMediaStateToCurrentThread()
        saveDraftIfNeeded()
    }

    @MainActor
    func moveMediaItemRight(id: UUID) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == id }), idx < mediaItems.count - 1 else { return }
        mediaItems.swapAt(idx, idx + 1)
        syncMediaStateToCurrentThread()
        saveDraftIfNeeded()
    }

    // MARK: - Crop Image to Square

    /// Crops to the centred square of the upright photo off the main actor. The attachment
    /// reads as preparing until then, so submit can't upload the uncropped bytes.
    @MainActor
    func cropMediaItemToSquare(id: UUID) {
        guard let index = mediaItems.firstIndex(where: { $0.id == id }),
              let original = mediaItems[index].rawData, !mediaItems[index].isLoading else { return }
        mediaItems[index].isLoading = true
        let context = mediaLoadContext()
        let writesDraftFile = ownsEditingDraft
        Task { [weak self, weak session = editingSession] in
            let cropped = await ComposerImagePreparation.squareCropped(original)
            let draftFile = await Self.writeDraftImageFile(for: cropped, if: writesDraftFile)
            guard let self else {
                Self.releaseUnusedDraftImageFile(draftFile, session: session)
                return
            }
            self.finishImageEdit(
                id: id, original: original, result: cropped, draftFile: draftFile,
                context: context, failureTitle: String(localized: "Couldn’t Crop Photo", comment: "Alert title when cropping a photo to square fails")
            )
        }
    }

    // MARK: - Reorder by index
    @MainActor
    func moveMediaItem(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              mediaItems.indices.contains(sourceIndex),
              mediaItems.indices.contains(destinationIndex) else { return }
        let item = mediaItems.remove(at: sourceIndex)
        mediaItems.insert(item, at: destinationIndex)
        syncMediaStateToCurrentThread()
    }
    
    // MARK: - Alt Text Management

    func updateAltText(_ text: String, for id: UUID) {
        if let videoItem = videoItem, videoItem.id == id {
            let truncatedText = String(text.prefix(maxAltTextLength))
            self.videoItem?.altText = truncatedText
        } else if let index = mediaItems.firstIndex(where: { $0.id == id }) {
            let truncatedText = String(text.prefix(maxAltTextLength))
            mediaItems[index].altText = truncatedText
        }
        saveDraftIfNeeded()
    }

    func beginEditingAltText(for id: UUID) {
        currentEditingMediaId = id
        isAltTextEditorPresented = true
    }


    // MARK: - Video Caption Management

    func updateVideoCaption(_ caption: VideoCaption?) {
        self.videoItem?.caption = caption
        syncMediaStateToCurrentThread()
        saveDraftIfNeeded()
    }

    func removeVideoCaption() {
        self.videoItem?.caption = nil
        syncMediaStateToCurrentThread()
        saveDraftIfNeeded()
    }
    // MARK: - Photo Editing

    func beginEditingImage(for id: UUID, at index: Int) {
        guard mediaItems.indices.contains(index), mediaItems[index].rawData != nil else { return }
        currentEditingImageIndex = index
        isPhotoEditorPresented = true
    }

    /// Encodes the editor's result off the main actor; the attachment reads as preparing
    /// until the new bytes replace the old ones.
    func updateEditedImage(_ newImage: PlatformImage, at index: Int) {
        guard mediaItems.indices.contains(index) else {
            logger.warning("PostComposerMedia: Cannot update edited image - index \(index) out of bounds")
            return
        }

        logger.info("PostComposerMedia: Updating edited image at index \(index)")
        let id = mediaItems[index].id
        let original = mediaItems[index].rawData
        mediaItems[index].isLoading = true
        let context = mediaLoadContext()
        let writesDraftFile = ownsEditingDraft
        Task { [weak self, weak session = editingSession] in
            let edited = await ComposerImagePreparation.prepareEditedImage(newImage)
            let draftFile = await Self.writeDraftImageFile(for: edited, if: writesDraftFile)
            guard let self else {
                Self.releaseUnusedDraftImageFile(draftFile, session: session)
                return
            }
            self.finishImageEdit(
                id: id, original: original, result: edited, draftFile: draftFile,
                context: context, failureTitle: String(localized: "Couldn’t Save Edit", comment: "Alert title when saving photo edits fails")
            )
        }
    }

    /// Writes the draft file for a crop or edit off the main actor, so the save that follows
    /// reuses it instead of hashing and writing the full-size JPEG on the main actor.
    private static func writeDraftImageFile(
        for result: ComposerImagePreparation.EditedImage?, if writesDraftFile: Bool
    ) async -> DraftImageWrite? {
        guard writesDraftFile, let data = result?.data else { return nil }
        return await Task.detached(priority: .userInitiated) {
            CodableMediaItem.writeImageData(data)
        }.value
    }

    /// Applies a crop or edit to every copy of the attachment (the active post and its thread
    /// entry) that still holds the bytes the work started from; newer bytes win.
    ///
    /// Work started for a draft that has since been cleared, replaced, re-claimed or moved to
    /// another account changes nothing and saves nothing. It only stops copies that still hold
    /// its starting bytes from reading as preparing. Switching thread entries mid-crop is fine.
    @MainActor
    private func finishImageEdit(
        id: UUID, original: Data?, result: ComposerImagePreparation.EditedImage?,
        draftFile: DraftImageWrite?, context: MediaLoadContext, failureTitle: String
    ) {
        guard ownsMediaLoadDraft(context) else {
            releaseUnusedDraftImageFile(draftFile)
            func release(_ item: inout MediaItem) {
                if item.rawData == original { item.isLoading = false }
            }
            if let index = mediaItems.firstIndex(where: { $0.id == id }) {
                release(&mediaItems[index])
            }
            for entryIndex in threadEntries.indices {
                guard let index = threadEntries[entryIndex].mediaItems.firstIndex(where: { $0.id == id }) else { continue }
                release(&threadEntries[entryIndex].mediaItems[index])
            }
            return
        }

        func finish(_ item: inout MediaItem) -> Bool {
            item.isLoading = false
            guard let result, item.rawData == original else { return false }
            item.rawData = result.data
            item.applyPreview(result.preview)
            return true
        }

        var applied = false
        var found = false
        if let index = mediaItems.firstIndex(where: { $0.id == id }) {
            found = true
            applied = finish(&mediaItems[index]) || applied
        }
        for entryIndex in threadEntries.indices {
            guard let index = threadEntries[entryIndex].mediaItems.firstIndex(where: { $0.id == id }) else { continue }
            found = true
            applied = finish(&threadEntries[entryIndex].mediaItems[index]) || applied
        }

        if applied {
            logger.info("PostComposerMedia: Photo updated - \(result?.data.count ?? 0) bytes")
            if let result, let draftFile {
                rememberDraftImageFile(draftFile, for: id, data: result.data, claim: context.claim)
            }
            saveDraftIfNeeded()
        } else {
            // Removed, or newer bytes won, while the edit ran.
            releaseUnusedDraftImageFile(draftFile)
            if result == nil, found {
                alertItem = AlertItem(
                    title: failureTitle,
                    message: String(localized: "The photo is unchanged. Try again.", comment: "Alert message when photo crop or edit fails without altering the original photo")
                )
            }
        }
    }

    // MARK: - Video Thumbnail Loading
    
    @MainActor
    func loadVideoThumbnail(for videoItem: MediaItem) async {
        logger.debug("DEBUG: Loading video thumbnail")
        
        let context = mediaLoadContext()
        guard self.videoItem?.id == videoItem.id, ownsMediaLoad(context) else { return }
        let attempt = mediaPreviewLoads.begin(for: videoItem.id)
        self.videoItem?.isLoading = true
        defer {
          if mediaPreviewLoads.finish(attempt, for: videoItem.id) {
            finishMediaLoad(withId: videoItem.id, context: context)
          }
        }

        do {
            var asset: AVAsset?
            var videoURL: URL?
            
            if let rawVideoURL = videoItem.rawVideoURL {
                videoURL = rawVideoURL
                asset = AVURLAsset(url: rawVideoURL)
            } else if let pickerItem = videoItem.pickerItem {
                // Copy the movie file straight to disk instead of loading it into memory.
                if let movie = try await attempt.value({ try await pickerItem.loadTransferable(type: PickedMovie.self) }) {
                    guard self.videoItem?.id == videoItem.id, ownsMediaPreviewLoad(attempt, for: videoItem.id, context: context) else { return }
                    videoURL = movie.url
                    asset = AVURLAsset(url: movie.url)
                    self.videoItem?.rawVideoURL = movie.url
                }
            }
            
            guard let asset = asset else {
                logger.error("ERROR: Could not create AVAsset")
                rejectVideo(
                    videoItem,
                    title: String(localized: "Couldn’t Load Video", comment: "Alert title when an attached video fails to load"),
                    message: String(localized: "This video couldn’t be loaded. Try again.", comment: "Alert message when an attached video fails to load")
                )
                return
            }

            // Use the same policy as the multipart uploader before preparing a preview.
            if let videoURL,
               let fileSize = (try? FileManager.default.attributesOfItem(atPath: videoURL.path))?[.size] as? NSNumber,
               fileSize.int64Value > Self.maxVideoFileSize {
                rejectVideo(
                    videoItem,
                    title: String(localized: "Video Too Large", comment: "Alert title when selected video exceeds maximum file size"),
                    message: VideoUploadPolicy.sizeMessage,
                    removeAttachment: true
                )
                return
            }
            let duration = try await attempt.value { try await asset.load(.duration) }
            guard self.videoItem?.id == videoItem.id, ownsMediaPreviewLoad(attempt, for: videoItem.id, context: context) else { return }
            if CMTimeGetSeconds(duration) > Self.maxVideoDurationSeconds {
                rejectVideo(
                    videoItem,
                    title: String(localized: "Video Too Long", comment: "Alert title when selected video exceeds maximum duration"),
                    message: VideoUploadPolicy.durationMessage,
                    removeAttachment: true
                )
                return
            }
            
            // Store the asset
            self.videoItem?.rawVideoAsset = asset
            
            // Generate thumbnail
            let imageGenerator = AVAssetImageGenerator(asset: asset)
            imageGenerator.appliesPreferredTrackTransform = true
            
            let time = CMTime(seconds: 0, preferredTimescale: 1)
            let cgImage = try await attempt.value { try await imageGenerator.image(at: time).image }
            
            guard let platformImage = PlatformImage.image(from: cgImage) else {
                throw NSError(
                    domain: "ImageLoadingError", code: 0,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to create platform image from CGImage"])
            }
            
            #if os(iOS)
            let image = Image(uiImage: platformImage)
            let imageSize = platformImage.size
            #elseif os(macOS)
            let image = Image(nsImage: platformImage)
            let imageSize = platformImage.size
            #endif
            
            guard self.videoItem?.id == videoItem.id, ownsMediaPreviewLoad(attempt, for: videoItem.id, context: context) else { return }
            // Update only the attachment that requested this thumbnail.
            self.videoItem?.image = image
            self.videoItem?.isLoading = false
            self.videoItem?.aspectRatio = CGSize(width: imageSize.width, height: imageSize.height)
            
            logger.debug("DEBUG: Video thumbnail loaded successfully")
            // After thumbnail, preflight eligibility (single-shot)
            await checkVideoUploadEligibility()
            
        } catch is CancellationError {
            // Leave the source and metadata available for retry.
        } catch {
            guard self.videoItem?.id == videoItem.id, ownsMediaPreviewLoad(attempt, for: videoItem.id, context: context) else { return }
            logger.error("ERROR: Failed to load video thumbnail: \(error)")
            let message = error is MediaPreviewLoadError
              ? String(localized: "Preview preparation timed out. The attachment is still here. Retry when it is available on this device.", comment: "Alert message when loading media preview from Photos or iCloud times out")
              : String(localized: "This video couldn’t be loaded. Try again.", comment: "Alert message when an attached video fails to load")
            rejectVideo(
                videoItem,
                title: String(localized: "Couldn’t Load Video", comment: "Alert title when an attached video fails to load"),
                message: message
            )
        }
    }

    static let maxVideoFileSize = VideoUploadPolicy.maximumBytes
    static let maxVideoDurationSeconds = VideoUploadPolicy.maximumDuration

    /// Keep transient load failures available for retry, while auto-removing videos that
    /// permanently violate size or duration limits so the user isn't stuck with an unpostable tile.
    @MainActor
    private func rejectVideo(
        _ rejected: MediaItem,
        title: String,
        message: String,
        removeAttachment: Bool = false
    ) {
        guard self.videoItem?.id == rejected.id else { return }
        if removeAttachment {
            mediaPreviewLoads.cancel(for: rejected.id)
            self.videoItem = nil
            videoUploadBlockedReason = nil
            videoUploadBlockedCode = nil
            syncMediaStateToCurrentThread()
            saveDraftIfNeeded()
        } else {
            self.videoItem?.isLoading = false
            syncMediaStateToCurrentThread()
        }
        alertItem = AlertItem(title: title, message: message)
    }
    
    // MARK: - Media Source Tracking
    
    func generateSourceID(for source: MediaSource) -> String {
        switch source {
        case .photoPicker(let identifier):
            return "picker:\(identifier)"
        case .pastedImage(let data):
            return "paste:\(data.hashValue)"
        case .gifConversion(let identifier):
            return "gif:\(identifier)"
        case .genmojiConversion(let data):
            return "genmoji:\(data.hashValue)"
        }
    }
    
    func trackMediaSource(_ source: MediaSource) {
        let sourceID = generateSourceID(for: source)
        mediaSourceTracker.insert(sourceID)
    }
    
    func isMediaSourceAlreadyAdded(_ source: MediaSource) -> Bool {
        let sourceID = generateSourceID(for: source)
        return mediaSourceTracker.contains(sourceID)
    }
}

// MARK: - Picked Movie

/// A movie from the photo picker, copied to the app group so drafts can reopen it.
struct PickedMovie: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let directory = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: AppGroupConstants.suiteName)?
                .appendingPathComponent("SharedDrafts", isDirectory: true)
                ?? FileManager.default.temporaryDirectory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let pathExtension = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let destination = directory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(pathExtension)
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedMovie(url: destination)
        }
    }
}

private enum MediaPreviewImageError: Error {
  case unavailable
}
