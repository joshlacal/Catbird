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

    // MARK: - Concurrency Constants and Snapshots

    nonisolated static let maxConcurrentImageUploads = 4
    nonisolated private static let uploadLogger = Logger(subsystem: "blue.catbird", category: "PostComposerUploading")

    struct PreparedImageUploadInput: Sendable {
        let index: Int
        let rawData: Data
        let altText: String
        let fallbackAspectRatio: CGSize?
    }

    private enum VideoUploadResult: Sendable {
        case caption(AppBskyEmbedVideo.Caption)
        case video(Blob)
    }

    func snapshotImageUploadInputs(from items: [MediaItem]) throws -> [PreparedImageUploadInput] {
        var inputs: [PreparedImageUploadInput] = []
        inputs.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            guard let rawData = item.rawData, item.image != nil, !item.isGifConversion else {
                throw NSError(domain: "ComposerMedia", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: String(localized: "An attachment couldn’t be loaded. Retry it or remove it before posting.", comment: "Error when a photo attachment could not be loaded before uploading")
                ])
            }
            inputs.append(PreparedImageUploadInput(
                index: index,
                rawData: rawData,
                altText: item.altText,
                fallbackAspectRatio: item.aspectRatio
            ))
        }
        return inputs
    }

    // MARK: - Image Processing and Uploading

  /// Uploads `items`, or the active post's photos when nil. Thread entries pass their own
  /// items so the visible attachments are never swapped out during submit.
  func createImagesEmbed(items: [MediaItem]? = nil) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    let items = items ?? mediaItems
    guard !items.isEmpty, let client = try await resolveImageUploadClient() else {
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
    return try await uploadPublicImagesEmbed(from: inputs, skipCircleCheck: true, client: client)
  }

  private func resolveImageUploadClient() async throws -> ATProtoClient? {
    if isPostingAsAlternateAccount {
      return try await resolveActivePostingClient()
    }
    return appState.atProtoClient
  }

  /// Uploads pre-validated `Sendable` image snapshots with bounded concurrency and preserves
  /// exact attachment ordering.
  func uploadPublicImagesEmbed(
    from inputs: [PreparedImageUploadInput],
    skipCircleCheck: Bool = false,
    client resolvedClient: ATProtoClient? = nil
  ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    guard !inputs.isEmpty else {
      logger.trace("PostComposerUploading: uploadPublicImagesEmbed - no media items")
      return nil
    }
    let client: ATProtoClient
    if let resolvedClient {
      client = resolvedClient
    } else if let activeClient = try await resolveImageUploadClient() {
      client = activeClient
    } else {
      logger.trace("PostComposerUploading: uploadPublicImagesEmbed - no client")
      return nil
    }

    if !skipCircleCheck, case .circle(let circle) = destination {
      guard !circle.isEncrypted else {
        throw CircleError.invalidParameter("Images for encrypted Circles must be encrypted first.")
      }
      try await appState.circleService.requireImages()
    }

    logger.info("PostComposerUploading: Creating images embed with \(inputs.count) items")

    #if DEBUG
      let testUpload: (@Sendable (Data, String) async throws -> Blob)?
      if let clientUpload = clientBlobUploadForTesting {
        testUpload = { data, mimeType in
          try await clientUpload(client, data, mimeType)
        }
      } else {
        testUpload = imageBlobUploadForTesting
      }
      let e2eTransport = appState.e2eCircleTransport
    #endif

        let totalCount = inputs.count
        let maxConcurrency = min(Self.maxConcurrentImageUploads, totalCount)

        let orderedEmbeds: [AppBskyEmbedImages.Image] = try await withThrowingTaskGroup(
            of: (Int, AppBskyEmbedImages.Image).self
        ) { group in
            var results = Array<AppBskyEmbedImages.Image?>(repeating: nil, count: totalCount)
            var nextIndex = 0

            func enqueue(
                _ input: PreparedImageUploadInput,
                into group: inout ThrowingTaskGroup<(Int, AppBskyEmbedImages.Image), Error>
            ) {
                group.addTask(priority: .userInitiated) {
                    #if DEBUG
                    return try await Self.prepareAndUploadPublicImage(
                        input: input,
                        totalCount: totalCount,
                        client: client,
                        testUpload: testUpload,
                        e2eTransport: e2eTransport
                    )
                    #else
                    return try await Self.prepareAndUploadPublicImage(
                        input: input,
                        totalCount: totalCount,
                        client: client
                    )
                    #endif
                }
            }

            while nextIndex < maxConcurrency {
                try Task.checkCancellation()
                enqueue(inputs[nextIndex], into: &group)
                nextIndex += 1
            }

            do {
                while let (index, imageEmbed) = try await group.next() {
                    results[index] = imageEmbed
                    if nextIndex < totalCount {
                        try Task.checkCancellation()
                        enqueue(inputs[nextIndex], into: &group)
                        nextIndex += 1
                    }
                }
            } catch {
                group.cancelAll()
                throw error
            }

            let collected = results.compactMap { $0 }
            guard collected.count == totalCount else {
                throw CancellationError()
            }
            return collected
        }

        // More than legacyImagesEmbedMax images promotes to app.bsky.embed.gallery
        // (matching the official client); otherwise keep the legacy images embed
        // so older clients can still render the post.
        if orderedEmbeds.count > legacyImagesEmbedMax {
            logger.info("PostComposerUploading: \(orderedEmbeds.count) images — promoting to gallery embed")
            let galleryItems = orderedEmbeds.map { image in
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

        return .appBskyEmbedImages(AppBskyEmbedImages(images: orderedEmbeds))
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
        let totalCount = inputs.count
        let maxConcurrency = min(Self.maxConcurrentImageUploads, totalCount)

        let testUpload: (@Sendable (Data, String) async throws -> Blob)?
        if encryptedBlobUploadForTesting != nil {
            testUpload = { [self] ciphertext, mimeType in
                try await self.invokeEncryptedBlobUploadForTesting(ciphertext, mimeType: mimeType)
            }
        } else {
            testUpload = nil
        }

        #if DEBUG
        let e2eTransport = appState.e2eCircleTransport
        #endif

        return try await withThrowingTaskGroup(of: (Int, CircleEncryptedMedia).self) { group in
            var results = Array<CircleEncryptedMedia?>(repeating: nil, count: totalCount)
            var nextIndex = 0

            func enqueue(
                _ input: PreparedImageUploadInput,
                into group: inout ThrowingTaskGroup<(Int, CircleEncryptedMedia), Error>
            ) {
                group.addTask(priority: .userInitiated) {
                    #if DEBUG
                    return try await Self.prepareAndUploadEncryptedImage(
                        input: input,
                        totalCount: totalCount,
                        client: client,
                        testUpload: testUpload,
                        e2eTransport: e2eTransport
                    )
                    #else
                    return try await Self.prepareAndUploadEncryptedImage(
                        input: input,
                        totalCount: totalCount,
                        client: client,
                        testUpload: testUpload
                    )
                    #endif
                }
            }

            while nextIndex < maxConcurrency {
                try Task.checkCancellation()
                enqueue(inputs[nextIndex], into: &group)
                nextIndex += 1
            }

            do {
                while let (index, encrypted) = try await group.next() {
                    results[index] = encrypted
                    if nextIndex < totalCount {
                        try Task.checkCancellation()
                        enqueue(inputs[nextIndex], into: &group)
                        nextIndex += 1
                    }
                }
            } catch {
                group.cancelAll()
                throw error
            }

            let ordered = results.compactMap { $0 }
            guard ordered.count == totalCount else {
                throw CancellationError()
            }
            return ordered
        }
    }

    private func invokeEncryptedBlobUploadForTesting(
        _ ciphertext: Data,
        mimeType: String
    ) async throws -> Blob {
        guard let upload = encryptedBlobUploadForTesting else {
            throw CancellationError()
        }
        return try await upload(ciphertext, mimeType)
    }

    func createVideoEmbed(
        for suppliedItem: MediaItem? = nil, entryID: UUID? = nil
    ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        guard destination == .public else {
            throw CircleError.invalidParameter("Video and audio are unavailable in Circles.")
        }
        guard let videoItem = suppliedItem ?? videoItem else { return nil }
    let client: ATProtoClient
    let mediaUploadManager: MediaUploadManager
    let targetAccountDID: String
    if isPostingAsAlternateAccount {
      client = try await resolveActivePostingClient()
      mediaUploadManager = MediaUploadManager(client: client)
      targetAccountDID = activePostingAccount.did
    } else {
      guard let existingManager = self.mediaUploadManager, let activeClient = appState.atProtoClient else {
        throw VideoUploadError.noClientAvailable
      }
      client = activeClient
      mediaUploadManager = existingManager
      targetAccountDID = appState.userDID
        }

        let context = mediaLoadContext()
    let accountDID = targetAccountDID
    guard !accountDID.isEmpty else { throw VideoUploadError.noClientAvailable }
        let videoID = videoItem.id
        let originalURL = videoItem.rawVideoURL
        let originalData = videoItem.videoData
        let caption = videoItem.caption
        let altText = videoItem.altText
        let aspectRatio = videoItem.aspectRatio
        let presentation = videoItem.isGifConversion ? "gif" : nil

        guard let owner = videoUploadOwner(for: videoID, entryID: entryID) else {
            throw VideoUploadError.noClientAvailable
        }
    let isAlternateAccount = isPostingAsAlternateAccount
        let initiatingAppState = appState
        let isAccountCurrent: @MainActor @Sendable () -> Bool = { [weak initiatingAppState] in
            guard let initiatingAppState else { return false }
      if isAlternateAccount {
        return !initiatingAppState.isAccountSwitchSuspended
      }
            return initiatingAppState.userDID == accountDID && initiatingAppState.atProtoClient === client
        }
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self, weak mediaUploadManager] in
            guard let self, let mediaUploadManager,
        self.ownsMediaLoad(context)
      else { return false }
      if isAlternateAccount {
        guard self.activePostingAccount.did == accountDID else { return false }
      } else {
        guard self.appState.atProtoClient === client,
          self.mediaUploadManager === mediaUploadManager
        else { return false }
      }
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

        isVideoUploading = true
        defer { if isCurrent() { isVideoUploading = false } }
        logger.debug("DEBUG: Creating video embed, starting upload process")

        do {
            let videoURL: URL
            var tempFileURL: URL?

            if let rawURL = originalURL {
                logger.debug("DEBUG: Using URL for video upload: \(rawURL)")
                videoURL = rawURL
            } else if let videoData = originalData {
                logger.debug("DEBUG: Using Data for video upload, size: \(videoData.count) bytes")
                let tempDir = FileManager.default.temporaryDirectory
                let tempFileName = "data_video_\(UUID().uuidString).mp4"
                let url = tempDir.appendingPathComponent(tempFileName)
                logger.debug("DEBUG: Writing video data to temporary file: \(url.path)")
                try videoData.write(to: url)
                tempFileURL = url
                videoURL = url
            } else {
                logger.error("ERROR: No video source available for upload")
                throw VideoUploadError.uploadFailed
            }

            // All concurrent child tasks finish before this scope exits, so the temp file
            // is removed only after uploadVideo has stopped reading it.
            defer {
                if let tempFileURL {
                    try? FileManager.default.removeItem(at: tempFileURL)
                }
            }

            let (uploadedCaptions, blob): ([AppBskyEmbedVideo.Caption]?, Blob) = try await withThrowingTaskGroup(
                of: VideoUploadResult.self
            ) { group in
                if let caption {
                    group.addTask {
                        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
                        Self.uploadLogger.info("PostComposerUploading: Uploading video caption (.vtt) for language \(caption.lang.lang.minimalIdentifier)")
                        let uploadedCaption = try await mediaUploadManager.uploadCaptionBlob(caption)
                        guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
                        Self.uploadLogger.info("PostComposerUploading: Video caption uploaded successfully")
                        return .caption(uploadedCaption)
                    }
                }

                group.addTask {
                    guard await isCurrent(), !Task.isCancelled else { throw CancellationError() }
                    let uploadedBlob = try await mediaUploadManager.uploadVideo(
                        url: videoURL, alt: altText, owner: owner,
                        isOwnerCurrent: isCurrent, isAccountCurrent: isAccountCurrent
                    )
                    return .video(uploadedBlob)
                }

                var resolvedCaptions: [AppBskyEmbedVideo.Caption]?
                var resolvedBlob: Blob?

                do {
                    while let result = try await group.next() {
                        guard isCurrent(), !Task.isCancelled else {
                            group.cancelAll()
                            throw CancellationError()
                        }
                        switch result {
                        case .caption(let uploadedCaption):
                            resolvedCaptions = [uploadedCaption]
                        case .video(let uploadedBlob):
                            resolvedBlob = uploadedBlob
                        }
                    }
                } catch {
                    group.cancelAll()
                    throw error
                }

                guard let resolvedBlob else {
                    throw CancellationError()
                }
                return (resolvedCaptions, resolvedBlob)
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

    #if DEBUG
    private nonisolated static func prepareAndUploadPublicImage(
        input: PreparedImageUploadInput,
        totalCount: Int,
        client: ATProtoClient,
        testUpload: (@Sendable (Data, String) async throws -> Blob)?,
        e2eTransport: E2ECircleTransport?
    ) async throws -> (Int, AppBskyEmbedImages.Image) {
        try Task.checkCancellation()
        let prepared = try ComposerImagePreparation.prepareForUploadSynchronously(input.rawData)
        try Task.checkCancellation()
        uploadLogger.debug("PostComposerUploading: Image \(input.index + 1)/\(totalCount) prepared - \(input.rawData.count) -> \(prepared.data.count) bytes")

        let blob: Blob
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
                uploadLogger.error("PostComposerUploading: Blob upload failed - response code: \(responseCode)")
                throw PostComposerUploadError.badResponse(responseCode)
            }
            blob = uploadedBlob
        }
        try Task.checkCancellation()
        uploadLogger.info("PostComposerUploading: Image \(input.index + 1) uploaded successfully")

        let imageEmbed = Self.makeImageEmbed(
            blob: blob,
            preparedPixelSize: prepared.pixelSize,
            fallbackAspectRatio: input.fallbackAspectRatio,
            altText: input.altText
        )
        return (input.index, imageEmbed)
    }
    #else
    private nonisolated static func prepareAndUploadPublicImage(
        input: PreparedImageUploadInput,
        totalCount: Int,
        client: ATProtoClient
    ) async throws -> (Int, AppBskyEmbedImages.Image) {
        try Task.checkCancellation()
        let prepared = try ComposerImagePreparation.prepareForUploadSynchronously(input.rawData)
        try Task.checkCancellation()
        uploadLogger.debug("PostComposerUploading: Image \(input.index + 1)/\(totalCount) prepared - \(input.rawData.count) -> \(prepared.data.count) bytes")

        let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
            data: prepared.data,
            mimeType: "image/jpeg",
            stripMetadata: true
        )
        guard responseCode == 200, let blob = blobOutput?.blob else {
            uploadLogger.error("PostComposerUploading: Blob upload failed - response code: \(responseCode)")
            throw PostComposerUploadError.badResponse(responseCode)
        }
        try Task.checkCancellation()
        uploadLogger.info("PostComposerUploading: Image \(input.index + 1) uploaded successfully")

        let imageEmbed = Self.makeImageEmbed(
            blob: blob,
            preparedPixelSize: prepared.pixelSize,
            fallbackAspectRatio: input.fallbackAspectRatio,
            altText: input.altText
        )
        return (input.index, imageEmbed)
    }
    #endif

    private nonisolated static func makeImageEmbed(
        blob: Blob,
        preparedPixelSize: CGSize,
        fallbackAspectRatio: CGSize?,
        altText: String
    ) -> AppBskyEmbedImages.Image {
        // The uploaded pixel size is exact; the attachment's size is a fallback.
        let aspectRatio: AppBskyEmbedDefs.AspectRatio?
        if preparedPixelSize.width > 0, preparedPixelSize.height > 0 {
            aspectRatio = AppBskyEmbedDefs.AspectRatio(
                width: Int(preparedPixelSize.width),
                height: Int(preparedPixelSize.height)
            )
        } else if let ratio = fallbackAspectRatio, ratio.width > 0, ratio.height > 0 {
            aspectRatio = AppBskyEmbedDefs.AspectRatio(
                width: Int(ratio.width),
                height: Int(ratio.height)
            )
        } else {
            aspectRatio = nil
        }

        return AppBskyEmbedImages.Image(
            image: blob,
            alt: altText,
            aspectRatio: aspectRatio
        )
    }

    #if DEBUG
    private nonisolated static func prepareAndUploadEncryptedImage(
        input: PreparedImageUploadInput,
        totalCount: Int,
        client: ATProtoClient,
        testUpload: (@Sendable (Data, String) async throws -> Blob)?,
        e2eTransport: E2ECircleTransport?
    ) async throws -> (Int, CircleEncryptedMedia) {
        try Task.checkCancellation()
        let prepared = try ComposerImagePreparation.prepareForUploadSynchronously(input.rawData)
        try Task.checkCancellation()

        var width = Int(prepared.pixelSize.width)
        var height = Int(prepared.pixelSize.height)
        if width <= 0 || height <= 0, let ratio = input.fallbackAspectRatio, ratio.width > 0, ratio.height > 0 {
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
            if let testUpload {
                return try await testUpload(ciphertext, mimeType)
            }
            if let e2eTransport {
                return try await e2eTransport.uploadImage(ciphertext)
            }
            let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
                data: ciphertext,
                mimeType: mimeType,
                stripMetadata: false
            )
            guard responseCode == 200, let uploadedBlob = blobOutput?.blob else {
                uploadLogger.error("PostComposerUploading: Encrypted blob upload failed - response code: \(responseCode)")
                throw PostComposerUploadError.badResponse(responseCode)
            }
            return uploadedBlob
        }
        uploadLogger.info("PostComposerUploading: Encrypted image \(input.index + 1)/\(totalCount) uploaded")
        return (input.index, encrypted)
    }
    #else
    private nonisolated static func prepareAndUploadEncryptedImage(
        input: PreparedImageUploadInput,
        totalCount: Int,
        client: ATProtoClient,
        testUpload: (@Sendable (Data, String) async throws -> Blob)?
    ) async throws -> (Int, CircleEncryptedMedia) {
        try Task.checkCancellation()
        let prepared = try ComposerImagePreparation.prepareForUploadSynchronously(input.rawData)
        try Task.checkCancellation()

        var width = Int(prepared.pixelSize.width)
        var height = Int(prepared.pixelSize.height)
        if width <= 0 || height <= 0, let ratio = input.fallbackAspectRatio, ratio.width > 0, ratio.height > 0 {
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
            if let testUpload {
                return try await testUpload(ciphertext, mimeType)
            }
            let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
                data: ciphertext,
                mimeType: mimeType,
                stripMetadata: false
            )
            guard responseCode == 200, let uploadedBlob = blobOutput?.blob else {
                uploadLogger.error("PostComposerUploading: Encrypted blob upload failed - response code: \(responseCode)")
                throw PostComposerUploadError.badResponse(responseCode)
            }
            return uploadedBlob
        }
        uploadLogger.info("PostComposerUploading: Encrypted image \(input.index + 1)/\(totalCount) uploaded")
        return (input.index, encrypted)
    }
    #endif
}
