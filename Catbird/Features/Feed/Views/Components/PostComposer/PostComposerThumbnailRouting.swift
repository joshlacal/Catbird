import Foundation
import OSLog
import Petrel
import os

// MARK: - Thumbnail Management & Embed Routing

extension PostComposerViewModel {
  /// Pre-upload the thumbnail for whichever link card is currently selected.
  @MainActor
  func preUploadThumbnails() {
    guard destination == .public,
      let selectedURL = selectedEmbedURL,
      let urlCard = urlCards[selectedURL]
    else {
      return
    }
    _ = thumbnailUploadTask(for: urlCard)
  }

  /// Returns the in-flight upload for a card's thumbnail, starting one if the card has an
  /// image that isn't uploaded yet.
  @MainActor
  private func thumbnailUploadTask(for urlCard: URLCardResponse) -> Task<Blob?, Never>? {
    let targetDID = activePostingAccount.did
    guard !targetDID.isEmpty else { return nil }
    let cacheKey = ThumbnailCacheKey(accountDID: targetDID, resolvedURL: urlCard.resolvedURL)
    guard destination == .public, !urlCard.image.isEmpty, thumbnailCache[cacheKey] == nil else {
      return nil
    }
    if let inFlight = thumbnailUploadTasks[cacheKey] { return inFlight }
    let task = Task { [weak self] () -> Blob? in
      guard let self else { return nil }
      let blob = await self.uploadAndCacheThumbnail(
        imageURL: urlCard.image,
        urlCard: urlCard,
        targetDID: targetDID
      )
      // A failed upload is retried by the next request for this card. A cancelled task
      // was already removed, and a newer one may hold its key.
      if !Task.isCancelled {
        self.thumbnailUploadTasks[cacheKey] = nil
      }
      return blob
    }
    thumbnailUploadTasks[cacheKey] = task
    return task
  }

  // periphery:ignore - CircleDestinationTests checks that private thumbnails are never uploaded.
  /// Get thumbnail blob for a URL
  func getThumbnail(for url: String) -> Blob? {
    guard destination == .public else { return nil }
    let resolvedURL = urlCards[url]?.resolvedURL ?? url
    return thumbnailCache[thumbnailCacheKey(for: resolvedURL)]
  }

  // periphery:ignore - CircleDestinationTests also exercises the retry path.
  /// Retry thumbnail upload for a specific URL
  @MainActor
  func retryThumbnailUpload(for url: String) async {
    guard let urlCard = urlCards[url],
      !urlCard.image.isEmpty,
      thumbnailCache[thumbnailCacheKey(for: urlCard.resolvedURL)] == nil
    else {
      return
    }
    logger.info("Retrying thumbnail upload for: \(url)")
    _ = await thumbnailUploadTask(for: urlCard)?.value
  }

  // MARK: - GIF & External Embed Creation

  func createGifEmbed(_ gif: TenorGif) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    guard destination == .public else {
      throw CircleError.invalidParameter("GIFs are unavailable in Circles.")
    }
    try appState.ageAccess.require(.generalContent)
    let targetDID = activePostingAccount.did
    let isAlternateAccount = isPostingAsAlternateAccount
    let client = try await resolveActivePostingClient()
    guard isPostingClientCurrent(client, targetDID: targetDID, isAlternateAccount: isAlternateAccount) else {
      throw CancellationError()
    }

    let gifURL = resolveGifEmbedURL(for: gif)
    let thumbBlob = try await uploadGifPreviewBlob(
      for: gif,
      using: client,
      targetDID: targetDID,
      isAlternateAccount: isAlternateAccount
    )

    let title = gif.content_description.isEmpty ? gif.title : gif.content_description
    let description = gif.content_description.isEmpty ? "via KLIPY" : "ALT: \(gif.content_description)"
    let external = AppBskyEmbedExternal.External(
      uri: URI(uriString: gifURL),
      title: title.isEmpty ? "GIF" : title,
      description: description,
      thumb: thumbBlob,
      associatedRefs: nil
    )
    return .appBskyEmbedExternal(AppBskyEmbedExternal(external: external))
  }

  private func resolveGifEmbedURL(for gif: TenorGif) -> String {
    logger.debug("Available media formats:")
    logger.debug("gif: \(gif.media_formats.gif?.url ?? "nil")")
    logger.debug("mediumgif: \(gif.media_formats.mediumgif?.url ?? "nil")")
    logger.debug("tinygif: \(gif.media_formats.tinygif?.url ?? "nil")")
    logger.debug("nanogif: \(gif.media_formats.nanogif?.url ?? "nil")")
    logger.debug("mp4: \(gif.media_formats.mp4?.url ?? "nil")")
    logger.debug("loopedmp4: \(gif.media_formats.loopedmp4?.url ?? "nil")")

    // `external.uri` must always point at the canonical static image asset (`.gif`),
    // encoding video variants as `mp4=`/`webm=` query-param slugs alongside `hh=`/`ww=` dims.
    guard let baseFormat = gif.media_formats.gif ?? gif.media_formats.mediumgif ?? gif.media_formats.tinygif else {
      return gif.url
    }
    var queryItems: [String] = []
    if baseFormat.dims.count >= 2 {
      queryItems.append("hh=\(baseFormat.dims[1])")
      queryItems.append("ww=\(baseFormat.dims[0])")
    }
    if let mp4Format = gif.media_formats.loopedmp4 ?? gif.media_formats.mp4,
      let mp4Slug = klipySlug(from: mp4Format.url)
    {
      queryItems.append("mp4=\(mp4Slug)")
    }
    if let webmFormat = gif.media_formats.webm,
      let webmSlug = klipySlug(from: webmFormat.url)
    {
      queryItems.append("webm=\(webmSlug)")
    }
    let gifURL =
      (baseFormat.url.contains("?") || queryItems.isEmpty)
      ? baseFormat.url
      : "\(baseFormat.url)?\(queryItems.joined(separator: "&"))"
    logger.debug("Selected GIF URL for embed: \(gifURL)")
    return gifURL
  }

  private func uploadGifPreviewBlob(
    for gif: TenorGif,
    using client: ATProtoClient,
    targetDID: String,
    isAlternateAccount: Bool
  ) async throws -> Blob? {
    guard let previewURL = gif.media_formats.gifpreview?.url ?? gif.media_formats.tinygifpreview?.url else {
      return nil
    }
    do {
      guard let previewRequestURL = URL(string: previewURL) else { throw URLError(.badURL) }
      let data = try await fetchGifPreviewBytes(from: previewRequestURL)
      let thumbMimeType = ImageMetadataStripper.detectMIMEType(from: data)
      guard destination == .public else {
        throw CircleError.invalidParameter("GIFs are unavailable in Circles.")
      }
      try appState.ageAccess.require(.generalContent)
      guard isPostingClientCurrent(client, targetDID: targetDID, isAlternateAccount: isAlternateAccount) else {
        throw CancellationError()
      }
      let uploadedBlob = try await uploadThumbnailBlob(
        using: client,
        data: data,
        mimeType: thumbMimeType,
        requireSuccessStatus: false
      )
      guard isPostingClientCurrent(client, targetDID: targetDID, isAlternateAccount: isAlternateAccount) else {
        throw CancellationError()
      }
      return uploadedBlob
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      logger.debug("Failed to upload GIF thumbnail: \(error)")
      return nil
    }
  }

  /// Klipy media-format URLs share a directory prefix but have unrelated per-format filenames.
  private func klipySlug(from urlString: String) -> String? {
    guard let url = URL(string: urlString) else { return nil }
    let name = url.deletingPathExtension().lastPathComponent
    return name.isEmpty ? nil : name
  }

  /// Create external embed with synchronous thumbnail if available
  @MainActor
  func createExternalEmbedWithThumbnail(
    _ urlCard: URLCardResponse
  ) async -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    // Resolve exclusively from the account-scoped cache for the active posting account.
    let resolvedURL = urlCard.resolvedURL
    let cacheKey = thumbnailCacheKey(for: resolvedURL)
    var thumbBlob = destination == .public ? thumbnailCache[cacheKey] : nil

    // Wait for the upload started when the card was selected, or start it now.
    if destination == .public, thumbBlob == nil, let upload = thumbnailUploadTask(for: urlCard) {
      let uploaded = await upload.value
      thumbBlob = destination == .public ? uploaded : nil
    }

    let external = AppBskyEmbedExternal.External(
      uri: URI(uriString: resolvedURL),
      title: urlCard.title,
      description: urlCard.description,
      thumb: thumbBlob,
      associatedRefs: urlCard.associatedRefs
    )
    return .appBskyEmbedExternal(AppBskyEmbedExternal(external: external))
  }

  /// Uploads thumbnail for external embed and caches the blob reference
  @MainActor
  private func uploadAndCacheThumbnail(
    imageURL: String,
    urlCard: URLCardResponse,
    targetDID: String
  ) async -> Blob? {
    guard destination == .public else { return nil }
    guard let url = URL(string: imageURL) else {
      logger.warning("Cannot upload thumbnail: invalid URL")
      return nil
    }

    do {
      let isAlternateAccount = isPostingAsAlternateAccount
      guard activePostingAccount.did == targetDID, !appState.isAccountSwitchSuspended else {
        return nil
      }
      let client = try await resolveActivePostingClient()
      guard isPostingClientCurrent(client, targetDID: targetDID, isAlternateAccount: isAlternateAccount) else {
        return nil
      }

      try appState.ageAccess.require(.generalContent)
      logger.debug("Downloading thumbnail from: \(imageURL)")
      guard let (processedData, mimeType) = try await downloadAndPrepareThumbnail(from: url) else {
        return nil
      }
      logger.debug("Uploading thumbnail (\(processedData.count) bytes) with MIME type: \(mimeType)")

      guard destination == .public else { return nil }
      try appState.ageAccess.require(.generalContent)
      guard isPostingClientCurrent(client, targetDID: targetDID, isAlternateAccount: isAlternateAccount) else {
        throw CancellationError()
      }
      guard
        let blob = try await uploadThumbnailBlob(
          using: client,
          data: processedData,
          mimeType: mimeType,
          requireSuccessStatus: true
        )
      else {
        return nil
      }
      guard destination == .public,
        isPostingClientCurrent(client, targetDID: targetDID, isAlternateAccount: isAlternateAccount)
      else {
        throw CancellationError()
      }
      storeUploadedThumbnail(blob, for: urlCard, targetDID: targetDID)
      return blob
    } catch {
      logger.error("Failed to upload thumbnail: \(error.localizedDescription)")
      return nil
    }
  }

  private func downloadAndPrepareThumbnail(from url: URL) async throws -> (Data, String)? {
    let data: Data
    let response: URLResponse
    #if DEBUG
      if let thumbnailDownloadForTesting {
        (data, response) = try await thumbnailDownloadForTesting(url)
      } else {
        (data, response) = try await Self.downloadThumbnail(from: url)
      }
    #else
      (data, response) = try await Self.downloadThumbnail(from: url)
    #endif

    guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
      logger.warning("Failed to download thumbnail: invalid HTTP response")
      return nil
    }
    let processedData = try await Self.preparedThumbnailUpload(data)
    let mimeType = Self.thumbnailUploadMIMEType(
      declared: httpResponse.mimeType,
      data: processedData,
      reencoded: true
    )
    return (processedData, mimeType)
  }

  private func fetchGifPreviewBytes(from url: URL) async throws -> Data {
    #if DEBUG
      if let thumbnailDownloadForTesting {
        return try await thumbnailDownloadForTesting(url).0
      }
    #endif
    return try await URLSession.shared.data(from: url).0
  }

  private func uploadThumbnailBlob(
    using client: ATProtoClient,
    data: Data,
    mimeType: String,
    requireSuccessStatus: Bool
  ) async throws -> Blob? {
    #if DEBUG
      if let clientUpload = clientBlobUploadForTesting {
        return try await clientUpload(client, data, mimeType)
      }
      if let testUpload = imageBlobUploadForTesting {
        return try await testUpload(data, mimeType)
      }
    #endif
    let (uploadCode, uploadResult) = try await client.com.atproto.repo.uploadBlob(
      data: data,
      mimeType: mimeType
    )
    if requireSuccessStatus {
      guard uploadCode >= 200 && uploadCode < 300, let uploaded = uploadResult?.blob else {
        logger.error("Failed to upload thumbnail: HTTP \(uploadCode)")
        return nil
      }
      return uploaded
    }
    return uploadResult?.blob
  }

  private func storeUploadedThumbnail(_ blob: Blob, for urlCard: URLCardResponse, targetDID: String) {
    logger.info("Successfully uploaded thumbnail for external embed: \(String(describing: blob.ref?.cid.string))")
    let resolvedURL = urlCard.resolvedURL
    let cacheKey = ThumbnailCacheKey(accountDID: targetDID, resolvedURL: resolvedURL)
    thumbnailCache[cacheKey] = blob
    if var existingCard = urlCards[resolvedURL] {
      existingCard.thumbnailBlob = blob
      if existingCard.sourceURL == nil {
        existingCard.sourceURL = resolvedURL
      }
      urlCards[resolvedURL] = existingCard
    }
  }

  // MARK: - Hardened Thumbnail Fetching

  /// Link-card thumbnails: http(s) to public hosts, at most three redirects, an image (or
  /// untyped binary that must still decode as one), and never more than 10 MB read.
  nonisolated static let thumbnailFetchPolicy = HardenedFetchPolicy(
    allowedSchemes: ["http", "https"],
    maximumRedirects: 3,
    maximumBytes: 10 * 1_048_576,
    oversizeBehavior: .fail,
    acceptedMIMETypes: ["application/octet-stream", "binary/octet-stream"],
    acceptedMIMEPrefixes: ["image/"],
    totalTimeout: 20,
    headers: ["Accept": "image/*"]
  )

  nonisolated static func downloadThumbnail(
    from url: URL,
    using fetcher: HardenedURLFetcher = .shared
  ) async throws -> (Data, URLResponse) {
    let result = try await fetcher.fetch(url, policy: thumbnailFetchPolicy)
    return (result.data, result.response)
  }

  /// Decodes the downloaded bytes as an image and re-encodes them as a metadata-free JPEG
  /// within the blob limit. Anything that is not a decodable image throws.
  nonisolated static func preparedThumbnailUpload(_ data: Data) async throws -> Data {
    guard !data.isEmpty else { throw ComposerImagePreparation.PreparationError.unreadableImage }
    return try await ComposerImagePreparation.prepareForUpload(data).data
  }

  /// The Content-Type for a link-card thumbnail upload. Re-encoded bytes are JPEG.
  nonisolated static func thumbnailUploadMIMEType(
    declared: String?,
    data: Data,
    reencoded: Bool
  ) -> String {
    if reencoded { return "image/jpeg" }
    if let declared = declared?.lowercased(), declared.hasPrefix("image/") { return declared }
    return ImageMetadataStripper.detectMIMEType(from: data)
  }
}
