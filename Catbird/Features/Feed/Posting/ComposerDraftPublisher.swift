import Foundation
import os
import Petrel

/// Full-fidelity publishing pipeline for queued `PostComposerDraft` snapshots.
/// Reconstructs facets, mentions, manual links, replies, quotes, photos, videos,
/// GIFs, link cards, labels, and gate rules before publishing through `PostManager`.
@MainActor
enum ComposerDraftPublisher {
  private static let logger = Logger(subsystem: "blue.catbird", category: "ComposerDraftPublisher")
  private static let legacyImagesEmbedMax = 4

  static func publish(
    item: ComposerOutboxItem,
    appState: AppState
  ) async throws {
    try Task.checkCancellation()

    guard appState.userDID == item.accountDID,
          !appState.isAccountSwitchSuspended,
          let client = appState.atProtoClient else {
      throw CancellationError()
    }

    guard item.draft.circleDestination == nil else {
      throw CircleError.invalidParameter(
        String(localized: "Circle posts cannot be published from the offline outbox.", comment: "Error when a Circle draft is encountered in the public offline outbox")
      )
    }

    try appState.ageAccess.require(.generalContent)

    let draft = item.draft
    let parentPost = try await resolveParentPost(
      uriString: draft.parentPostURI,
      client: client,
      appState: appState,
      expectedDID: item.accountDID
    )

    let (threadgateRules, postgateRules) = await resolveGateRules(
      from: draft,
      isReply: parentPost != nil || draft.parentPostURI != nil,
      appState: appState
    )

    let selfLabels = ComAtprotoLabelDefs.SelfLabels(
      values: draft.selectedLabels.map { ComAtprotoLabelDefs.SelfLabel(val: $0.rawValue) }
    )

    if item.isThread {
      try await publishThread(
        item: item,
        parentPost: parentPost,
        selfLabels: selfLabels,
        threadgateRules: threadgateRules,
        postgateRules: postgateRules,
        client: client,
        appState: appState
      )
    } else {
      try await publishSinglePost(
        item: item,
        parentPost: parentPost,
        selfLabels: selfLabels,
        threadgateRules: threadgateRules,
        postgateRules: postgateRules,
        client: client,
        appState: appState
      )
    }
  }

  /// Counts how many post records will be written for a draft so record keys can be pre-assigned.
  static func requiredRecordKeyCount(for draft: PostComposerDraft) -> Int {
    guard draft.isThreadMode else { return 1 }
    let validCount = validThreadEntries(in: draft).count
    return max(1, validCount)
  }

  static func validThreadEntries(in draft: PostComposerDraft) -> [CodableThreadEntry] {
    draft.threadEntries.filter { entry in
      !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !entry.mediaItems.isEmpty
        || entry.videoItem != nil
        || entry.selectedGif != nil
        || entry.quotedPostURI != nil
    }
  }

  // MARK: - Single Post

  private static func publishSinglePost(
    item: ComposerOutboxItem,
    parentPost: AppBskyFeedDefs.PostView?,
    selfLabels: ComAtprotoLabelDefs.SelfLabels,
    threadgateRules: [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion]?,
    postgateRules: [AppBskyFeedPostgate.AppBskyFeedPostgateEmbeddingRulesUnion]?,
    client: ATProtoClient,
    appState: AppState
  ) async throws {
    let draft = item.draft
    let firstEntry = draft.threadEntries.first

    let linkFacets = firstEntry?.linkFacets ?? []
    let facets = await buildFacets(
      for: draft.postText,
      manualLinks: linkFacets,
      client: client
    )

    let quoteURI = draft.quotedPostURI ?? firstEntry?.quotedPostURI
    let quoteCID = draft.quotedPostCID ?? firstEntry?.quotedPostCID
    let quoteRef = try await resolveQuoteRef(
      uriString: quoteURI,
      cidString: quoteCID,
      client: client
    )

    let selectedEmbedURL = firstEntry?.selectedEmbedURL
    let urlCard = selectedEmbedURL.flatMap { firstEntry?.urlCards[$0] }
    let entryNamespace = (firstEntry?.draftEntryID ?? item.id).uuidString

    let embed = try await buildEmbed(
      quoteRef: quoteRef,
      gif: draft.selectedGif,
      mediaItems: draft.mediaItems,
      videoItem: draft.videoItem,
      urlCard: urlCard,
      accountDID: item.accountDID,
      entryNamespace: entryNamespace,
      client: client,
      appState: appState
    )

    try appState.ageAccess.require(.generalContent)
    _ = try await appState.postManager.createPost(
      draft.postText,
      languages: draft.selectedLanguages,
      metadata: [:],
      hashtags: draft.outlineTags,
      facets: facets,
      parentPost: parentPost,
      selfLabels: selfLabels,
      embed: embed,
      threadgateAllowRules: threadgateRules,
      postgateEmbeddingRules: postgateRules,
      recordKey: item.recordKeys.first,
      expectedDID: item.accountDID,
      emitFeedback: false
    )
  }

  // MARK: - Thread

  private static func publishThread(
    item: ComposerOutboxItem,
    parentPost: AppBskyFeedDefs.PostView?,
    selfLabels: ComAtprotoLabelDefs.SelfLabels,
    threadgateRules: [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion]?,
    postgateRules: [AppBskyFeedPostgate.AppBskyFeedPostgateEmbeddingRulesUnion]?,
    client: ATProtoClient,
    appState: AppState
  ) async throws {
    let draft = item.draft
    let entries = validThreadEntries(in: draft)
    guard !entries.isEmpty else {
      throw NSError(domain: "PostError", code: 0, userInfo: [
        NSLocalizedDescriptionKey: String(localized: "Thread has no valid posts", comment: "Error when attempting to publish an empty thread")
      ])
    }

    var postTexts: [String] = []
    var allFacets: [[AppBskyRichtextFacet]] = []
    var allEmbeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?] = []
    var perPostLanguages: [[LanguageCodeContainer]] = []
    var perPostHashtags: [[String]] = []

    for (index, entry) in entries.enumerated() {
      try Task.checkCancellation()
      try appState.ageAccess.require(.generalContent)

      postTexts.append(entry.text)

      let facets = await buildFacets(
        for: entry.text,
        manualLinks: entry.linkFacets ?? [],
        client: client
      )
      allFacets.append(facets)

      let quoteURI = entry.quotedPostURI ?? (index == 0 ? draft.quotedPostURI : nil)
      let quoteCID = entry.quotedPostCID ?? (index == 0 ? draft.quotedPostCID : nil)
      let quoteRef = try await resolveQuoteRef(
        uriString: quoteURI,
        cidString: quoteCID,
        client: client
      )

      let urlCard = entry.selectedEmbedURL.flatMap { entry.urlCards[$0] }
      let entryNamespace = (entry.draftEntryID ?? item.id).uuidString

      let embed = try await buildEmbed(
        quoteRef: quoteRef,
        gif: entry.selectedGif,
        mediaItems: entry.mediaItems,
        videoItem: entry.videoItem,
        urlCard: urlCard,
        accountDID: item.accountDID,
        entryNamespace: entryNamespace,
        client: client,
        appState: appState
      )
      allEmbeds.append(embed)

      let languages = entry.selectedLanguages ?? draft.selectedLanguages
      perPostLanguages.append(languages)

      let tags: [String]
      if let outline = entry.outlineTags, !outline.isEmpty {
        tags = outline
      } else if !entry.hashtags.isEmpty {
        tags = entry.hashtags
      } else if index == 0 {
        tags = draft.outlineTags
      } else {
        tags = []
      }
      perPostHashtags.append(tags)
    }

    try appState.ageAccess.require(.generalContent)
    try await appState.postManager.createThread(
      posts: postTexts,
      languages: perPostLanguages.first ?? draft.selectedLanguages,
      selfLabels: selfLabels,
      hashtags: perPostHashtags.first ?? draft.outlineTags,
      facets: allFacets,
      embeds: allEmbeds,
      parentPost: parentPost,
      threadgateAllowRules: threadgateRules,
      postgateEmbeddingRules: postgateRules,
      perPostLanguages: perPostLanguages,
      perPostHashtags: perPostHashtags,
      recordKeys: item.recordKeys.count == entries.count ? item.recordKeys : nil,
      expectedDID: item.accountDID,
      emitFeedback: false
    )
  }

  // MARK: - Reference Resolution

  private static func resolveParentPost(
    uriString: String?,
    client: ATProtoClient,
    appState: AppState,
    expectedDID: String
  ) async throws -> AppBskyFeedDefs.PostView? {
    guard let uriString, !uriString.isEmpty else { return nil }
    let uri = try ATProtocolURI(uriString: uriString)
    let params = AppBskyFeedGetPosts.Parameters(uris: [uri])
    let (responseCode, response) = try await client.app.bsky.feed.getPosts(input: params)

    guard appState.userDID == expectedDID,
          appState.atProtoClient === client,
          !appState.isAccountSwitchSuspended else {
      throw CancellationError()
    }

    guard (200..<300).contains(responseCode) else {
      throw PostManager.AuthError.badResponse(responseCode)
    }

    guard let post = response?.posts.first(where: { $0.uri.uriString() == uriString }) else {
      throw NSError(domain: "PostError", code: 404, userInfo: [
        NSLocalizedDescriptionKey: String(localized: "The post you’re replying to is unavailable.", comment: "Error when parent post for a queued reply is unavailable")
      ])
    }
    return post
  }

  private static func resolveQuoteRef(
    uriString: String?,
    cidString: String?,
    client: ATProtoClient
  ) async throws -> ComAtprotoRepoStrongRef? {
    guard let uriString, !uriString.isEmpty else { return nil }
    let uri = try ATProtocolURI(uriString: uriString)
    if let cidString, let cid = try? CIDString(cidString: cidString) {
      return ComAtprotoRepoStrongRef(uri: uri, cid: cid)
    }
    let params = AppBskyFeedGetPosts.Parameters(uris: [uri])
    let (responseCode, response) = try await client.app.bsky.feed.getPosts(input: params)
    guard (200..<300).contains(responseCode) else {
      throw PostManager.AuthError.badResponse(responseCode)
    }
    guard let post = response?.posts.first(where: { $0.uri.uriString() == uriString }) else {
      throw NSError(domain: "PostError", code: 404, userInfo: [
        NSLocalizedDescriptionKey: String(localized: "The quoted post is unavailable.", comment: "Error when quoted post for a queued post is unavailable")
      ])
    }
    return ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid)
  }

  // MARK: - Gate Rules

  private static func resolveGateRules(
    from draft: PostComposerDraft,
    isReply: Bool,
    appState: AppState
  ) async -> (
    threadgate: [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion]?,
    postgate: [AppBskyFeedPostgate.AppBskyFeedPostgateEmbeddingRulesUnion]?
  ) {
    if draft.hasDraftInteractionSettings == true
      || draft.draftThreadgateAllow != nil
      || draft.draftPostgateEmbeddingRules != nil {
      let threadgate: [AppBskyFeedThreadgate.AppBskyFeedThreadgateAllowUnion]?
      if isReply {
        threadgate = nil
      } else {
        threadgate = draft.draftThreadgateAllow?.map { rule in
          switch rule {
          case .appBskyFeedThreadgateMentionRule(let value): return .appBskyFeedThreadgateMentionRule(value)
          case .appBskyFeedThreadgateFollowerRule(let value): return .appBskyFeedThreadgateFollowerRule(value)
          case .appBskyFeedThreadgateFollowingRule(let value): return .appBskyFeedThreadgateFollowingRule(value)
          case .appBskyFeedThreadgateListRule(let value): return .appBskyFeedThreadgateListRule(value)
          case .unexpected(let value): return .unexpected(value)
          }
        }
      }
      let postgate = draft.draftPostgateEmbeddingRules?.map { rule -> AppBskyFeedPostgate.AppBskyFeedPostgateEmbeddingRulesUnion in
        switch rule {
        case .appBskyFeedPostgateDisableRule(let value): return .appBskyFeedPostgateDisableRule(value)
        case .unexpected(let value): return .unexpected(value)
        }
      }
      return (threadgate, postgate)
    }

    if let defaultPref = appState.preferencesManager.cachedPostInteractionSettingsPref() {
      let settings = PostComposerViewModel.interactionSettings(from: defaultPref)
      return (isReply ? nil : settings.toThreadgateAllowRules(), settings.toPostgateEmbeddingRules())
    }
    if let pref = try? await appState.preferencesManager.getPostInteractionSettingsPref() {
      let settings = PostComposerViewModel.interactionSettings(from: pref)
      return (isReply ? nil : settings.toThreadgateAllowRules(), settings.toPostgateEmbeddingRules())
    }
    return (nil, nil)
  }

  // MARK: - Facets

  private static func buildFacets(
    for text: String,
    manualLinks: [RichTextFacetUtils.LinkFacet],
    client: ATProtoClient
  ) async -> [AppBskyRichtextFacet] {
    let (_, _, parsedFacets, _, _) = PostParser.parsePostContent(
      text,
      resolvedProfiles: [:],
      detectLanguage: false
    )
    var enhancedFacets = parsedFacets

    let unresolvedMentions = extractMentionHandles(from: text)
    if !unresolvedMentions.isEmpty {
      let resolvedMentions = await resolveMentionFacets(for: unresolvedMentions, in: text, client: client)
      enhancedFacets.append(contentsOf: resolvedMentions)
    }

    if !manualLinks.isEmpty {
      let manualFacets = RichTextFacetUtils.createFacets(from: manualLinks, in: text)
      enhancedFacets.append(contentsOf: manualFacets)
    }

    return enhancedFacets.filter { facet in
      let length = facet.index.byteEnd - facet.index.byteStart
      if length <= 1, case .appBskyRichtextFacetMention = facet.features.first {
        return false
      }
      return true
    }
  }

  private static func extractMentionHandles(from text: String) -> [(handle: String, range: NSRange)] {
    let mentionPattern = #"(?<![\w.])@([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+)"#
    guard let regex = try? NSRegularExpression(pattern: mentionPattern, options: []) else {
      return []
    }
    let matches = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))
    var results: [(String, NSRange)] = []
    for match in matches {
      if let range = Range(match.range, in: text) {
        let handle = String(text[range].dropFirst())
        results.append((handle, match.range))
      }
    }
    return results
  }

  private static func resolveMentionFacets(
    for mentions: [(handle: String, range: NSRange)],
    in text: String,
    client: ATProtoClient
  ) async -> [AppBskyRichtextFacet] {
    await withTaskGroup(of: AppBskyRichtextFacet?.self) { group in
      for (handle, range) in mentions {
        group.addTask {
          do {
            let params = AppBskyActorSearchActorsTypeahead.Parameters(q: handle, limit: 1)
            let (responseCode, searchResponse) = try await client.app.bsky.actor.searchActorsTypeahead(input: params)
            if (200..<300).contains(responseCode),
               let profile = searchResponse?.actors.first,
               profile.handle.description.lowercased() == handle.lowercased() {
              let byteRange = utf8ByteRange(for: range, in: text)
              let mention = AppBskyRichtextFacet.Mention(did: profile.did)
              let feature = AppBskyRichtextFacet.AppBskyRichtextFacetFeaturesUnion.appBskyRichtextFacetMention(mention)
              return AppBskyRichtextFacet(
                index: AppBskyRichtextFacet.ByteSlice(
                  byteStart: byteRange.location,
                  byteEnd: byteRange.location + byteRange.length
                ),
                features: [feature]
              )
            }
          } catch {
            // Keep posting even if a handle lookup fails.
          }
          return nil
        }
      }

      var facets: [AppBskyRichtextFacet] = []
      for await facet in group {
        if let facet {
          facets.append(facet)
        }
      }
      return facets
    }
  }

  private nonisolated static func utf8ByteRange(for range: NSRange, in text: String) -> NSRange {
    let nsString = text as NSString
    let substring = nsString.substring(with: range)
    let bytesBefore = nsString.substring(to: range.location).data(using: .utf8)?.count ?? 0
    let bytesInRange = substring.data(using: .utf8)?.count ?? 0
    return NSRange(location: bytesBefore, length: bytesInRange)
  }

  // MARK: - Embeds

  private static func buildEmbed(
    quoteRef: ComAtprotoRepoStrongRef?,
    gif: TenorGif?,
    mediaItems: [CodableMediaItem],
    videoItem: CodableMediaItem?,
    urlCard: URLCardResponse?,
    accountDID: String,
    entryNamespace: String,
    client: ATProtoClient,
    appState: AppState
  ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    if let quoteRef {
      let record = AppBskyEmbedRecord(record: quoteRef)
      if let gif,
         let gifEmbed = try await buildGifEmbed(gif, client: client, appState: appState),
         case .appBskyEmbedExternal(let external) = gifEmbed {
        return .appBskyEmbedRecordWithMedia(
          AppBskyEmbedRecordWithMedia(record: record, media: .appBskyEmbedExternal(external))
        )
      } else if !mediaItems.isEmpty,
                let imagesEmbed = try await buildImagesEmbed(items: mediaItems, client: client, appState: appState),
                let media = PostComposerViewModel.recordWithMediaUnion(from: imagesEmbed) {
        return .appBskyEmbedRecordWithMedia(
          AppBskyEmbedRecordWithMedia(record: record, media: media)
        )
      } else if let videoItem,
                let videoEmbed = try await buildVideoEmbed(
                  item: videoItem,
                  accountDID: accountDID,
                  entryNamespace: entryNamespace,
                  client: client,
                  appState: appState
                ),
                case .appBskyEmbedVideo(let video) = videoEmbed {
        return .appBskyEmbedRecordWithMedia(
          AppBskyEmbedRecordWithMedia(record: record, media: .appBskyEmbedVideo(video))
        )
      } else {
        return .appBskyEmbedRecord(record)
      }
    }

    if let gif {
      return try await buildGifEmbed(gif, client: client, appState: appState)
    }
    if !mediaItems.isEmpty {
      return try await buildImagesEmbed(items: mediaItems, client: client, appState: appState)
    }
    if let videoItem {
      return try await buildVideoEmbed(
        item: videoItem,
        accountDID: accountDID,
        entryNamespace: entryNamespace,
        client: client,
        appState: appState
      )
    }
    if let urlCard {
      return await buildExternalEmbed(urlCard, client: client, appState: appState)
    }
    return nil
  }

  private static func buildImagesEmbed(
    items: [CodableMediaItem],
    client: ATProtoClient,
    appState: AppState
  ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    guard !items.isEmpty else { return nil }
    var imageEmbeds: [AppBskyEmbedImages.Image] = []

    for item in items {
      try Task.checkCancellation()
      guard !item.isGifConversion,
            let urlString = item.rawImageURLString,
            let fileURL = URL(string: urlString),
            let rawData = try? Data(contentsOf: fileURL) else {
        throw NSError(domain: "ComposerMedia", code: 1, userInfo: [
          NSLocalizedDescriptionKey: String(localized: "An attachment couldn’t be loaded. Retry it or remove it before posting.", comment: "Error when a queued photo attachment file is missing")
        ])
      }

      let prepared = try await ComposerImagePreparation.prepareForUpload(rawData)
      try appState.ageAccess.require(.generalContent)
      guard appState.atProtoClient === client, !appState.isAccountSwitchSuspended else {
        throw CancellationError()
      }

      let (responseCode, blobOutput) = try await client.com.atproto.repo.uploadBlob(
        data: prepared.data,
        mimeType: "image/jpeg",
        stripMetadata: true
      )
      guard responseCode == 200, let blob = blobOutput?.blob else {
        logger.error("Outbox image upload failed with HTTP \(responseCode)")
        throw PostComposerUploadError.badResponse(responseCode)
      }

      let aspectRatio: AppBskyEmbedDefs.AspectRatio?
      if prepared.pixelSize.width > 0, prepared.pixelSize.height > 0 {
        aspectRatio = AppBskyEmbedDefs.AspectRatio(
          width: Int(prepared.pixelSize.width),
          height: Int(prepared.pixelSize.height)
        )
      } else if let ratio = item.aspectRatio, ratio.width > 0, ratio.height > 0 {
        aspectRatio = AppBskyEmbedDefs.AspectRatio(
          width: Int(ratio.width),
          height: Int(ratio.height)
        )
      } else {
        aspectRatio = nil
      }

      imageEmbeds.append(
        AppBskyEmbedImages.Image(
          image: blob,
          alt: item.altText,
          aspectRatio: aspectRatio
        )
      )
    }

    if imageEmbeds.count > legacyImagesEmbedMax {
      let galleryItems = imageEmbeds.map { image in
        AppBskyEmbedGallery.AppBskyEmbedGalleryItemsUnion.appBskyEmbedGalleryImage(
          AppBskyEmbedGallery.Image(
            image: image.image,
            alt: image.alt,
            aspectRatio: image.aspectRatio ?? AppBskyEmbedDefs.AspectRatio(width: 1, height: 1)
          )
        )
      }
      return .appBskyEmbedGallery(AppBskyEmbedGallery(items: galleryItems))
    }

    return .appBskyEmbedImages(AppBskyEmbedImages(images: imageEmbeds))
  }

  private static func buildVideoEmbed(
    item: CodableMediaItem,
    accountDID: String,
    entryNamespace: String,
    client: ATProtoClient,
    appState: AppState
  ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    guard let urlString = item.rawVideoURLString,
          let videoURL = URL(string: urlString),
          FileManager.default.fileExists(atPath: videoURL.path) else {
      throw VideoUploadFileError.invalidSource
    }

    let uploadManager = MediaUploadManager(client: client)
    let mediaID = (item.attachmentID ?? UUID()).uuidString
    let owner = VideoUploadOwner(
      accountDID: accountDID,
      draftID: entryNamespace,
      entryID: entryNamespace,
      mediaID: mediaID
    )

    let isAccountCurrent: @MainActor @Sendable () -> Bool = { [weak appState] in
      guard let appState else { return false }
      return appState.userDID == accountDID
        && appState.atProtoClient === client
        && !appState.isAccountSwitchSuspended
    }

    var uploadedCaptions: [AppBskyEmbedVideo.Caption]? = nil
    if let caption = item.caption {
      let uploadedCaption = try await uploadManager.uploadCaptionBlob(caption)
      guard isAccountCurrent(), !Task.isCancelled else { throw CancellationError() }
      uploadedCaptions = [uploadedCaption]
    }

    _ = try await uploadManager.uploadVideo(
      url: videoURL,
      alt: item.altText,
      owner: owner,
      isOwnerCurrent: isAccountCurrent,
      isAccountCurrent: isAccountCurrent
    )
    guard isAccountCurrent(), !Task.isCancelled else { throw CancellationError() }

    return uploadManager.createVideoEmbed(
      aspectRatio: item.aspectRatio,
      alt: item.altText,
      presentation: item.isGifConversion ? "gif" : nil,
      captions: uploadedCaptions
    )
  }

  private static func buildGifEmbed(
    _ gif: TenorGif,
    client: ATProtoClient,
    appState: AppState
  ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    try appState.ageAccess.require(.generalContent)

    let baseFormat = gif.media_formats.gif ?? gif.media_formats.mediumgif ?? gif.media_formats.tinygif
    let gifURL: String
    if let baseFormat {
      var queryItems: [String] = []
      if baseFormat.dims.count >= 2 {
        queryItems.append("hh=\(baseFormat.dims[1])")
        queryItems.append("ww=\(baseFormat.dims[0])")
      }
      if let mp4Format = gif.media_formats.loopedmp4 ?? gif.media_formats.mp4,
         let mp4Slug = klipySlug(from: mp4Format.url) {
        queryItems.append("mp4=\(mp4Slug)")
      }
      if let webmFormat = gif.media_formats.webm,
         let webmSlug = klipySlug(from: webmFormat.url) {
        queryItems.append("webm=\(webmSlug)")
      }
      if baseFormat.url.contains("?") || queryItems.isEmpty {
        gifURL = baseFormat.url
      } else {
        gifURL = "\(baseFormat.url)?\(queryItems.joined(separator: "&"))"
      }
    } else {
      gifURL = gif.url
    }

    var thumbBlob: Blob?
    if let previewURL = gif.media_formats.gifpreview?.url ?? gif.media_formats.tinygifpreview?.url,
       let previewRequestURL = URL(string: previewURL) {
      do {
        let (data, _) = try await URLSession.shared.data(from: previewRequestURL)
        let thumbMimeType = ImageMetadataStripper.detectMIMEType(from: data)
        try appState.ageAccess.require(.generalContent)
        guard !Task.isCancelled, appState.atProtoClient === client,
              !appState.isAccountSwitchSuspended else { throw CancellationError() }
        let (_, uploadResult) = try await client.com.atproto.repo.uploadBlob(
          data: data,
          mimeType: thumbMimeType
        )
        thumbBlob = uploadResult?.blob
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        logger.debug("Outbox: failed to upload GIF thumbnail: \(error.localizedDescription)")
      }
    }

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

  private static func buildExternalEmbed(
    _ urlCard: URLCardResponse,
    client: ATProtoClient,
    appState: AppState
  ) async -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
    let cacheKey = urlCard.resolvedURL
    var thumbBlob = urlCard.thumbnailBlob

    if thumbBlob == nil, !urlCard.image.isEmpty, let imageURL = URL(string: urlCard.image) {
      do {
        try appState.ageAccess.require(.generalContent)
        let (data, response) = try await PostComposerViewModel.downloadThumbnail(from: imageURL)
        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
          let processedData = try await PostComposerViewModel.preparedThumbnailUpload(data)
          let mimeType = PostComposerViewModel.thumbnailUploadMIMEType(
            declared: httpResponse.mimeType,
            data: processedData,
            reencoded: true
          )
          guard !Task.isCancelled, appState.atProtoClient === client,
                !appState.isAccountSwitchSuspended else { return nil }
          let (uploadCode, uploadResult) = try await client.com.atproto.repo.uploadBlob(
            data: processedData,
            mimeType: mimeType
          )
          if (200..<300).contains(uploadCode) {
            thumbBlob = uploadResult?.blob
          }
        }
      } catch {
        logger.debug("Outbox: failed to upload link card thumbnail: \(error.localizedDescription)")
      }
    }

    let external = AppBskyEmbedExternal.External(
      uri: URI(uriString: cacheKey),
      title: urlCard.title,
      description: urlCard.description,
      thumb: thumbBlob,
      associatedRefs: urlCard.associatedRefs
    )
    return .appBskyEmbedExternal(AppBskyEmbedExternal(external: external))
  }

  private static func klipySlug(from urlString: String) -> String? {
    guard let url = URL(string: urlString) else { return nil }
    let name = url.deletingPathExtension().lastPathComponent
    return name.isEmpty ? nil : name
  }
}
