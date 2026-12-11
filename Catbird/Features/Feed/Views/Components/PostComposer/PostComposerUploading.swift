import Foundation
import os
import Petrel
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Upload and Image Processing Extension

extension PostComposerViewModel {
    static let maxConcurrentImageUploads = 4

    struct ImageUploadInput: Sendable {
        let index: Int
        let rawData: Data
        let altText: String
        let aspectRatio: CGSize?
    }

    private enum VideoUploadPiece: Sendable {
        case video(Blob)
        case caption(AppBskyEmbedVideo.Caption)
    }

    // MARK: - Image Processing and Uploading

    /// Validates and snapshots image attachment inputs on `@MainActor` before spawning upload tasks.
    func snapshotImageUploadInputs(from items: [MediaItem]) throws -> [ImageUploadInput] {
        var inputs: [ImageUploadInput] = []
        inputs.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            guard let rawData = item.rawData, item.image != nil, !item.isGifConversion else {
                throw NSError(domain: "ComposerMedia", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "An attachment couldn’t be loaded. Retry it or remove it before posting.", comment: "Error when a photo attachment could not be loaded before uploading")
                ])
            }
            inputs.append(ImageUploadInput(
                index: index,
                rawData: rawData,
                altText: item.altText,
                aspectRatio: item.aspectRatio
            ))
        }
        return inputs
    }

    /// Uploads `items`, or the active post's photos when nil. Thread entries pass their own
    /// items so the visible attachments are never swapped out during submit.
    func createImagesEmbed(items: [MediaItem]? = nil) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        let items = items ?? mediaItems
        guard !items.isEmpty, let client = appState.atProtoClient else {
            logger.trace("PostComposerUploading: createImagesEmbed - no media items or client")
            return nil
        }

        if case .circle(let circle) = destination {
            // Plaintext images must never be uploaded for an encrypted Circle.
            guard !circle.isEncrypted else {
                throw CircleError.invalidParameter("Images for encrypted Circles must be encrypted first.")
            }
            try await appState.circleService.requireImages()
        }

        let inputs = try snapshotImageUploadInputs(from: items)
        return try await uploadImagesEmbed(inputs: inputs, client: client)
    }

    /// Uploads pre-validated `Sendable` image snapshots (used by `createThread()` so `MediaItem`
    /// never crosses concurrency boundaries).
    func createImagesEmbed(inputs: [ImageUploadInput]) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        guard !inputs.isEmpty, let client = appState.atProtoClient else {
            logger.trace("PostComposerUploading: createImagesEmbed(inputs:) - no media items or client")
            return nil
        }

        if case .circle(let circle) = destination {
            guard !circle.isEncrypted else {
                throw CircleError.invalidParameter("Images for encrypted Circles must be encrypted first.")
            }
            try await appState.circleService.requireImages()
        }

        return try await uploadImagesEmbed(inputs: inputs, client: client)
    }

    private func uploadImagesEmbed(
        inputs: [ImageUploadInput],
        client: ATProtoClient
    ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        logger.info("PostComposerUploading: Creating images embed with \(inputs.count) items")

        #if DEBUG
        let e2eTransport = appState.e2eCircleTransport
        let testUpload = imageBlobUploadForTesting
        #endif
        let totalCount = inputs.count
        let log = logger

        var indexedResults: [AppBskyEmbedImages.Image?] = Array(repeating: nil, count: totalCount)
        try await withThrowingTaskGroup(of: (Int, AppBskyEmbedImages.Image).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < inputs.count else { return }
                let input = inputs[nextIndex]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let prepared = try ComposerImagePreparation.prepareForUploadSynchronously(input.rawData)
                    try Task.checkCancellation()
                    log.debug("PostComposerUploading: Image \(input.index + 1)/\(totalCount) prepared - \(input.rawData.count) -> \(prepared.data.count) bytes")

                    let blob: Blob
                    #if DEBUG
                    if let testUpload {
                        blob = try await testUpload(prepared.data, "image/jpeg")
                    } else if let e2eTransport {
                        blob = try await e2eTransport.uploadImage(prepared.data)
                    } else {
                        let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
                            data: prepared.data,
                            mimeType: "image/jpeg",
                            stripMetadata: true
                        )
                        guard responseCode == 200, let uploadedBlob = blobOutput?.blob else {
                            log.error("PostComposerUploading: Blob upload failed - response code: \(responseCode)")
                            throw PostComposerUploadError.badResponse(responseCode)
                        }
                        blob = uploadedBlob
                    }
                    #else
                    let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
                        data: prepared.data,
                        mimeType: "image/jpeg",
                        stripMetadata: true
                    )
                    guard responseCode == 200, let uploadedBlob = blobOutput?.blob else {
                        log.error("PostComposerUploading: Blob upload failed - response code: \(responseCode)")
                        throw PostComposerUploadError.badResponse(responseCode)
                    }
                    blob = uploadedBlob
                    #endif

                    try Task.checkCancellation()
                    log.info("PostComposerUploading: Image \(input.index + 1) uploaded successfully")

                    // The uploaded pixel size is exact; the attachment's size is a fallback.
                    let aspectRatio: AppBskyEmbedDefs.AspectRatio?
                    if prepared.pixelSize.width > 0, prepared.pixelSize.height > 0 {
                        aspectRatio = AppBskyEmbedDefs.AspectRatio(
                            width: Int(prepared.pixelSize.width),
                            height: Int(prepared.pixelSize.height)
                        )
                    } else if let ratio = input.aspectRatio, ratio.width > 0, ratio.height > 0 {
                        aspectRatio = AppBskyEmbedDefs.AspectRatio(
                            width: Int(ratio.width),
                            height: Int(ratio.height)
                        )
                    } else {
                        aspectRatio = nil
                    }

                    let imageEmbed = AppBskyEmbedImages.Image(
                        image: blob,
                        alt: input.altText,
                        aspectRatio: aspectRatio
                    )
                    return (input.index, imageEmbed)
                }
            }

            let initialBatch = min(Self.maxConcurrentImageUploads, inputs.count)
            for _ in 0..<initialBatch {
                enqueueNext()
            }

            do {
                while let (index, imageEmbed) = try await group.next() {
                    indexedResults[index] = imageEmbed
                    try Task.checkCancellation()
                    enqueueNext()
                }
            } catch {
                group.cancelAll()
                throw error
            }
        }

        let imageEmbeds = indexedResults.compactMap { $0 }

        // More than legacyImagesEmbedMax images promotes to app.bsky.embed.gallery
        // (matching the official client); otherwise keep the legacy images embed
        // so older clients can still render the post.
        if imageEmbeds.count > legacyImagesEmbedMax {
            logger.info("PostComposerUploading: \(imageEmbeds.count) images — promoting to gallery embed")
            let galleryItems = imageEmbeds.map { image in
                AppBskyEmbedGallery.AppBskyEmbedGalleryItemsUnion.appBskyEmbedGalleryImage(
                    AppBskyEmbedGallery.Image(
                        image: image.image,
                        alt: image.alt,
                        // Gallery items require an aspect ratio; default to square
                        // when dimensions were unavailable (matches official client)
                        aspectRatio: image.aspectRatio
                            ?? AppBskyEmbedDefs.AspectRatio(width: 1, height: 1)
                    )
                )
            }
            return .appBskyEmbedGallery(AppBskyEmbedGallery(items: galleryItems))
        }

        return .appBskyEmbedImages(AppBskyEmbedImages(images: imageEmbeds))
    }

    /// Encrypted Circles (spec §4.3): each photo is prepared as for a public
    /// post, its metadata stripped, encrypted with `BlobCrypto`, and only the
    /// ciphertext is uploaded (`application/octet-stream`). The keys go into the
    /// sealed payload via `CirclePostDraft.encryptedMedia`; no thumbnail is
    /// uploaded for photos, so there is no second blob.
    func createEncryptedCircleImages(items: [MediaItem]? = nil) async throws -> [CircleEncryptedMedia] {
        let items = items ?? mediaItems
        guard !items.isEmpty else { return [] }
        guard let client = appState.atProtoClient else { throw CircleError.clientNotInitialized }
        guard items.count <= CirclePostSealer.maxAttachments else {
            throw CircleError.invalidParameter(
                String(localized: "Encrypted Circles allow up to \(CirclePostSealer.maxAttachments) images per post.", comment: "Error when encrypted Circle post exceeds maximum image count")
            )
        }
        try await (circleService ?? appState.circleService).requireImages()

        let inputs = try snapshotImageUploadInputs(from: items)
        let hasTestUpload = encryptedBlobUploadForTesting != nil
        #if DEBUG
        let e2eTransport = appState.e2eCircleTransport
        #endif
        let totalCount = inputs.count
        let log = logger

        var indexedMedia: [CircleEncryptedMedia?] = Array(repeating: nil, count: totalCount)
        try await withThrowingTaskGroup(of: (Int, CircleEncryptedMedia).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < inputs.count else { return }
                let input = inputs[nextIndex]
                nextIndex += 1
                group.addTask(priority: .userInitiated) { [self] in
                    try Task.checkCancellation()
                    let prepared = try ComposerImagePreparation.prepareForUploadSynchronously(input.rawData)
                    try Task.checkCancellation()

                    var width = Int(prepared.pixelSize.width)
                    var height = Int(prepared.pixelSize.height)
                    if width <= 0 || height <= 0, let ratio = input.aspectRatio, ratio.width > 0, ratio.height > 0 {
                        width = Int(ratio.width)
                        height = Int(ratio.height)
                    }
                    let alt = input.altText.isEmpty ? nil : input.altText
                    let encrypted = try await CircleMediaSealer.encryptAndUpload(
                        jpeg: prepared.data,
                        alt: alt,
                        width: width > 0 ? width : nil,
                        height: height > 0 ? height : nil
                    ) { ciphertext, mimeType in
                        try Task.checkCancellation()
                        if hasTestUpload, let blob = try await self.runEncryptedBlobUploadForTesting(ciphertext: ciphertext, mimeType: mimeType) {
                            return blob
                        }
                        #if DEBUG
                        if let e2eTransport {
                            return try await e2eTransport.uploadImage(ciphertext)
                        }
                        #endif
                        let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
                            data: ciphertext,
                            mimeType: mimeType,
                            stripMetadata: false
                        )
                        guard responseCode == 200, let uploadedBlob = blobOutput?.blob else {
                            log.error("PostComposerUploading: Encrypted blob upload failed - response code: \(responseCode)")
                            throw PostComposerUploadError.badResponse(responseCode)
                        }
                        return uploadedBlob
                    }
                    try Task.checkCancellation()
                    log.info("PostComposerUploading: Encrypted image \(input.index + 1)/\(totalCount) uploaded")
                    return (input.index, encrypted)
                }
            }

            let initialBatch = min(Self.maxConcurrentImageUploads, inputs.count)
            for _ in 0..<initialBatch {
                enqueueNext()
            }

            do {
                while let (index, encrypted) = try await group.next() {
                    indexedMedia[index] = encrypted
                    try Task.checkCancellation()
                    enqueueNext()
                }
            } catch {
                group.cancelAll()
                throw error
            }
        }
        return indexedMedia.compactMap { $0 }
    }

    private func runEncryptedBlobUploadForTesting(ciphertext: Data, mimeType: String) async throws -> Blob? {
        guard let upload = encryptedBlobUploadForTesting else { return nil }
        return try await upload(ciphertext, mimeType)
    }

    func createVideoEmbed(
        for suppliedItem: MediaItem? = nil, entryID: UUID? = nil
    ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        guard destination == .public else {
            throw CircleError.invalidParameter("Video and audio are unavailable in Circles.")
        }
        guard let videoItem = suppliedItem ?? videoItem else { return nil }
        guard let mediaUploadManager = mediaUploadManager, let client = appState.atProtoClient else {
            throw VideoUploadError.noClientAvailable
        }

        let context = mediaLoadContext()
        guard let accountDID = context.accountDID else { throw VideoUploadError.noClientAvailable }
        let videoID = videoItem.id
        let originalURL = videoItem.rawVideoURL
        let originalData = videoItem.videoData
        guard let owner = videoUploadOwner(for: videoID, entryID: entryID) else {
            throw VideoUploadError.noClientAvailable
        }
        let initiatingAppState = appState
        let isAccountCurrent: @MainActor @Sendable () -> Bool = { [weak initiatingAppState] in
            guard let initiatingAppState else { return false }
            return initiatingAppState.userDID == accountDID && initiatingAppState.atProtoClient === client
        }
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self, weak mediaUploadManager] in
            guard let self, let mediaUploadManager,
                  self.ownsMediaLoad(context), self.appState.atProtoClient === client,
                  self.mediaUploadManager === mediaUploadManager else { return false }
            let currentItem: MediaItem?
            if let entryID {
                currentItem = self.threadEntries.first(where: { $0.id == entryID })?.videoItem
            } else {
                currentItem = self.videoItem
            }
            return currentItem?.id == videoID && currentItem?.rawVideoURL == originalURL
                && currentItem?.videoData == originalData
        }
        guard isCurrent() else { throw CancellationError() }

        let altText = videoItem.altText
        let aspectRatio = videoItem.aspectRatio
        let presentation = videoItem.isGifConversion ? "gif" : nil
        let caption = videoItem.caption
        let log = logger

        isVideoUploading = true
        defer { if isCurrent() { isVideoUploading = false } }
        logger.debug("DEBUG: Creating video embed, starting upload process")

        do {
            let uploadURL: URL
            let tempFileURL: URL?
            if let videoURL = videoItem.rawVideoURL {
                logger.debug("DEBUG: Using URL for video upload: \(videoURL)")
                uploadURL = videoURL
                tempFileURL = nil
            } else if let videoData = videoItem.videoData {
                logger.debug("DEBUG: Using Data for video upload, size: \(videoData.count) bytes")
                let tempDir = FileManager.default.temporaryDirectory
                let tempFileName = "data_video_\(UUID().uuidString).mp4"
                let fileURL = tempDir.appendingPathComponent(tempFileName)

                logger.debug("DEBUG: Writing video data to temporary file: \(fileURL.path)")
                try videoData.write(to: fileURL)
                uploadURL = fileURL
                tempFileURL = fileURL
            } else {
                logger.error("ERROR: No video source available for upload")
                throw VideoUploadError.uploadFailed
            }
            // The task group awaits all child tasks before exiting, so removal runs only after uploadVideo stops reading.
            defer {
                if let tempFileURL {
                    try? FileManager.default.removeItem(at: tempFileURL)
                }
            }

            let (blob, uploadedCaptions): (Blob, [AppBskyEmbedVideo.Caption]?) = try await withThrowingTaskGroup(of: VideoUploadPiece.self) { group in
                group.addTask {
                    try Task.checkCancellation()
                    guard await isCurrent() else { throw CancellationError() }
                    let uploadedBlob = try await mediaUploadManager.uploadVideo(
                        url: uploadURL, alt: altText, owner: owner,
                        isOwnerCurrent: isCurrent, isAccountCurrent: isAccountCurrent
                    )
                    guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
                    return .video(uploadedBlob)
                }

                if let caption {
                    group.addTask {
                        try Task.checkCancellation()
                        guard await isCurrent() else { throw CancellationError() }
                        log.info("PostComposerUploading: Uploading video caption (.vtt) for language \(caption.lang.lang.minimalIdentifier)")
                        let uploadedCaption = try await mediaUploadManager.uploadCaptionBlob(caption)
                        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
                        log.info("PostComposerUploading: Video caption uploaded successfully")
                        return .caption(uploadedCaption)
                    }
                }

                var videoBlob: Blob?
                var captionResult: AppBskyEmbedVideo.Caption?
                do {
                    for try await piece in group {
                        guard isCurrent(), !Task.isCancelled else {
                            group.cancelAll()
                            throw CancellationError()
                        }
                        switch piece {
                        case .video(let uploaded):
                            videoBlob = uploaded
                        case .caption(let uploaded):
                            captionResult = uploaded
                        }
                    }
                } catch {
                    group.cancelAll()
                    throw error
                }

                guard let videoBlob else {
                    throw VideoUploadError.uploadFailed
                }
                return (videoBlob, captionResult.map { [$0] })
            }

            guard isCurrent(), !Task.isCancelled else { throw CancellationError() }
            logger.debug("DEBUG: Video upload successful, creating embed")
            let embed = mediaUploadManager.createVideoEmbed(
                blob: blob,
                aspectRatio: aspectRatio,
                alt: altText,
                presentation: presentation,
                captions: uploadedCaptions
            )

            return embed
        } catch {
            logger.error("ERROR: Video upload failed: \(error)")
            // Rethrow unchanged so the composer can explain the failure to the user.
            throw error
        }
    }

    func videoUploadOwner(for videoID: UUID, entryID: UUID? = nil) -> VideoUploadOwner? {
        let context = mediaLoadContext()
        guard let accountDID = context.accountDID else { return nil }
        // The containing entry survives saving, reordering and account restoration. A saved-row
        // identifier or the first thread entry would change the key for the same attachment.
        let entryNamespace = (entryID ?? context.entryID)?.uuidString ?? videoID.uuidString
        return VideoUploadOwner(
            accountDID: accountDID,
            draftID: entryNamespace,
            entryID: entryNamespace,
            mediaID: videoID.uuidString
        )
    }
}
