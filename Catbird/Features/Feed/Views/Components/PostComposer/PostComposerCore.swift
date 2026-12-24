import Foundation
import os
import OSLog
import Petrel
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Self-labels

extension PostComposerViewModel {
    /// The self-labels record published with a post: every label the author chose, in a stable
    /// order. Self-labels tell other people's apps to warn about this post's media, so the
    /// author's own adult-content setting never removes one.
    nonisolated static func selfLabels(
        from selected: Set<ComAtprotoLabelDefs.LabelValue>
    ) -> ComAtprotoLabelDefs.SelfLabels {
        ComAtprotoLabelDefs.SelfLabels(
            values: selected.map(\.rawValue).sorted().map { ComAtprotoLabelDefs.SelfLabel(val: $0) })
    }
}

// MARK: - Core Functionality Extension

extension PostComposerViewModel {

    // MARK: - Post Management

    func resetPost() {
    poll = nil
        isUpdatingText = true
        defer { isUpdatingText = false }

        postText = ""
        richAttributedText = NSAttributedString()
        attributedPostText = AttributedString()
        selectedLanguages = []
        suggestedLanguage = nil
        selectedLabels = []
        mediaItems.removeAll()
        videoItem = nil
        selectedGif = nil
        detectedURLs.removeAll()
        urlCards.removeAll()
        selectedEmbedURL = nil
        urlsKeptForEmbed.removeAll()
        thumbnailCache.removeAll()
        mentionSuggestions.removeAll()
        resolvedProfiles.removeAll()
        alertItem = nil
        mediaSourceTracker.removeAll()
        outlineTags.removeAll()
        activeLinkFacets.removeAll()
        manualLinkFacets.removeAll()

        // Reset thread mode state
        threadEntries = [ThreadEntry()]
        currentThreadIndex = 0
        isThread = false
        isThreadMode = false
    }

    // MARK: - Thread Management

    func addThreadPost() {
        guard isThreadMode, allowsThreads else { return }
        let inheritedLanguages = selectedLanguages
        var newEntry = ThreadEntry()
        newEntry.selectedLanguages = inheritedLanguages
        threadEntries.append(newEntry)
        currentThreadIndex = threadEntries.count - 1
        isThread = threadEntries.count > 1

        // Clear composer state for new post while keeping language choice inherited as a default
        clearComposerState()
        selectedLanguages = inheritedLanguages
    }

    private func clearComposerState() {
    // loadEntryState still has a quote and text to restore after this reset.
    let wasUpdatingText = isUpdatingText
        isUpdatingText = true
    defer { isUpdatingText = wasUpdatingText }

        postText = ""
        mediaItems = []
        videoItem = nil
        selectedGif = nil
        detectedURLs = []
        urlCards = [:]
        selectedEmbedURL = nil
        urlsKeptForEmbed = []
        outlineTags = []
        activeLinkFacets = []
        manualLinkFacets = []
        richAttributedText = NSAttributedString()
        quotedPost = nil

        // Clear mention suggestions
        mentionSuggestions = []
    }

    func removeThreadPost(at index: Int) {
    guard index != 0 || poll == nil else { return }
        guard threadEntries.count > 1 && threadEntries.indices.contains(index) else { return }

        threadEntries.remove(at: index)

        if currentThreadIndex >= threadEntries.count {
            currentThreadIndex = threadEntries.count - 1
        }

        isThread = threadEntries.count > 1
    }

    func switchToThreadPost(at index: Int) {
    guard isThreadMode, threadEntries.indices.contains(index), index != currentThreadIndex else { return }
    updateCurrentThreadEntry()
        currentThreadIndex = index
    loadEntryState()
    }

    // MARK: - Character Count

    var characterCount: Int {
        return postText.count
    }

    var isAtCharacterLimit: Bool {
        return characterCount >= maxCharacterCount
    }

    // MARK: - Validation

    var hasContent: Bool {
        return !postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
               !mediaItems.isEmpty ||
               videoItem != nil ||
               selectedGif != nil ||
               postingQuoteReference() != nil
    }

    var submitValidationState: PostComposerSubmitValidationState {
    if let issue = topicIssue {
      return PostComposerSubmitValidationState(canSubmit: false, reason: .topic(issue))
    }
    if poll != nil {
      return PostComposerSubmitValidationState(canSubmit: false, reason: .pollDraftOnly)
    }
        if isPosting {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .posting)
        }

        if case .circle = destination, selectedGif != nil || videoItem != nil || pendingAudioURL != nil {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .circleUnsupportedMedia)
        }
        if case .circle = destination, !mediaItems.isEmpty, !appState.circleSupportsImages {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .circleImagesUnavailable)
        }
        if !canPostToDestination(destination) {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .circleEncryptionKeysUnavailable)
        }

        if let reason = draftReferenceLoadingReason {
            return PostComposerSubmitValidationState(canSubmit: false, reason: reason)
        }

        if let videoUploadBlockedReason {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .videoBlocked(videoUploadBlockedReason))
        }

        if videoItem?.isLoading == true {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .videoPreparing)
        }

        // In thread mode the entries that aren't being edited keep their content in threadEntries.
        let otherEntries: [(number: Int, entry: ThreadEntry)] = isThreadMode
            ? threadEntries.enumerated()
                .filter { $0.offset != currentThreadIndex }
                .map { (number: $0.offset + 1, entry: $0.element) }
            : []

        let allImages = mediaItems + otherEntries.flatMap { $0.entry.mediaItems }
        let allVideos = [videoItem].compactMap { $0 } + otherEntries.compactMap { $0.entry.videoItem }
        if allImages.contains(where: { $0.isLoading }) || allVideos.contains(where: { $0.isLoading }) {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .mediaPreparing)
        }
        if allImages.contains(where: { $0.rawData == nil || $0.image == nil || $0.isGifConversion }) || allVideos.contains(where: {
            $0.rawVideoURL == nil && $0.rawVideoAsset == nil && $0.videoData == nil
        }) {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .mediaUnavailable)
        }

        let otherEntriesHaveContent = otherEntries.contains { item in
            !item.entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !item.entry.mediaItems.isEmpty ||
            item.entry.videoItem != nil ||
            item.entry.selectedGif != nil ||
            postingQuoteReference(for: item.entry) != nil
        }
        if !hasContent && !otherEntriesHaveContent {
            return PostComposerSubmitValidationState(canSubmit: false, reason: .emptyContent)
        }

        if appState.appSettings.requireAltText {
            if isThreadMode {
                for index in threadEntries.indices {
                    let images = index == currentThreadIndex ? mediaItems : threadEntries[index].mediaItems
                    let video = index == currentThreadIndex ? videoItem : threadEntries[index].videoItem
                    if PostComposerAltTextRequirement.hasMissingAltText(
                        imageAltTexts: images.map(\.altText),
                        videoAltText: video?.altText
                    ) {
                        return PostComposerSubmitValidationState(
                            canSubmit: false,
                            reason: .threadPostMissingAltText(postNumber: index + 1)
                        )
                    }
                }
            } else {
                let currentMissing = PostComposerAltTextRequirement.hasMissingAltText(
                    imageAltTexts: mediaItems.map(\.altText),
                    videoAltText: videoItem?.altText
                )
                if currentMissing {
                    return PostComposerSubmitValidationState(canSubmit: false, reason: .missingAltText)
                }
            }
        }

        if isOverCharacterLimit {
            return PostComposerSubmitValidationState(
                canSubmit: false,
                reason: .overCharacterLimit(current: postText.count, max: maxCharacterCount)
            )
        }

        if let overLimit = otherEntries.first(where: { $0.entry.text.count > maxCharacterCount }) {
            return PostComposerSubmitValidationState(
                canSubmit: false,
                reason: .threadPostOverCharacterLimit(
                    postNumber: overLimit.number,
                    over: overLimit.entry.text.count - maxCharacterCount
                )
            )
        }

        return PostComposerSubmitValidationState(canSubmit: true, reason: nil)
    }

    var canSubmitPost: Bool {
        return submitValidationState.canSubmit
    }

    // MARK: - URL Management

    func removeURLCard(for url: String) {
        urlCards.removeValue(forKey: url)
        detectedURLs.removeAll { $0 == url }
        urlsKeptForEmbed.remove(url)

        // If this was the selected embed URL, try to select the next available URL
        if selectedEmbedURL == url {
            selectedEmbedURL = nil
            logger.debug("Cleared selected embed URL after card removal")

            // Try to create an embed for the next eligible URL in the array
            if let nextURL = Self.firstEligibleEmbedURL(from: detectedURLs) {
                selectedEmbedURL = nextURL
                logger.debug("Set next URL as selected embed: \(Self.redactedURLForLogging(nextURL))")

                // Load card for the next URL if not already loaded
                if urlCards[nextURL] == nil {
                    Task {
                        await loadURLCard(for: nextURL)
                    }
                }
            }
        }
    }

    func willBeUsedAsEmbed(for url: String) -> Bool {
        // A link card is only published when the post has no media attached.
        guard mediaItems.isEmpty, videoItem == nil, selectedGif == nil else { return false }
        return selectedEmbedURL == url && urlCards[url] != nil
    }

    func removeURLFromText(for url: String) {
        // Remove the URL from the text but keep the card for embedding
        // This allows users to post just the embed card without the URL text

        // First check if URL is currently in detected URLs
        guard let urlToRemove = detectedURLs.first(where: { $0 == url }) else {
            logger.debug("Cannot remove URL from text - not found in detectedURLs: \(url)")
            return
        }

        // Mark this URL as one to keep for embedding even when not in text
        urlsKeptForEmbed.insert(url)
        logger.debug("Marked URL as kept for embed: \(url)")

        // Find and remove the URL from the text
        if let range = postText.range(of: urlToRemove) {
            isUpdatingText = true
            postText.removeSubrange(range)
            // Clean up any extra whitespace
            postText = postText.replacingOccurrences(of: "  ", with: " ")
            postText = postText.trimmingCharacters(in: .whitespacesAndNewlines)
            isUpdatingText = false

            // CRITICAL FIX: Clear manual link facets that reference the removed URL
            // This prevents stale facets with invalid byte ranges from persisting
            activeLinkFacets.removeAll { $0.url.absoluteString == url }
            manualLinkFacets.removeAll { facet in
                facet.features.contains { feature in
                    if case .appBskyRichtextFacetLink(let link) = feature {
                        return link.uri.uriString() == url
                    }
                    return false
                }
            }
            if threadEntries.indices.contains(currentThreadIndex) {
                threadEntries[currentThreadIndex].linkFacets = activeLinkFacets
            }
            syncAttributedTextFromPlainText()
            logger.debug("Cleared manual link facets for removed URL: \(url)")

            // Update content to regenerate facets without this URL
            updatePostContent()

            // Reset typing attributes to prevent blue text inheritance
            resetTypingAttributes()

            logger.debug("Removed URL from text but kept card for embedding: \(url)")
        }
    }

    /// Reset UITextView typing attributes to default to prevent link styling inheritance
    func resetTypingAttributes() {
        #if os(iOS)
        // Access the active RichTextView and reset its typing attributes
        // This prevents newly typed text from inheriting link color/styling
        guard let activeView = activeRichTextView else {
            logger.debug("No active RichTextView to reset typing attributes")
            return
        }

        // Reset to default text attributes
        activeView.typingAttributes = [
            .font: UIFont.preferredFont(forTextStyle: UIFont.TextStyle.body),
            .foregroundColor: UIColor.label
        ]
        logger.debug("Reset typing attributes to default")
        #endif
    }

    // MARK: - Thread Management

    func addNewThreadEntry() {
        guard isThreadMode, allowsThreads else { return }
        // Save current state to current thread entry before switching
        updateCurrentThreadEntry()
        addThreadPost()
    }

    // MARK: - Thread Mode Management

    func enterThreadMode() {
        guard !isThreadMode else { return }
        // ponytail: block thread mode for circles, add circle threading when needed
        guard allowsThreads else { return }
        // Save current post content to first thread entry
        threadEntries[0].text = postText
        threadEntries[0].mediaItems = mediaItems
        threadEntries[0].videoItem = videoItem
        threadEntries[0].selectedGif = selectedGif
        threadEntries[0].detectedURLs = detectedURLs
        threadEntries[0].urlCards = urlCards
        threadEntries[0].selectedEmbedURL = selectedEmbedURL
        threadEntries[0].urlsKeptForEmbed = urlsKeptForEmbed
        threadEntries[0].hashtags = outlineTags
        threadEntries[0].outlineTags = outlineTags
        threadEntries[0].selectedLanguages = selectedLanguages
        threadEntries[0].linkFacets = activeLinkFacets
        threadEntries[0].quotedPost = quotedPost

        isThreadMode = true
        isThread = true
        currentThreadIndex = 0
    }

    func exitThreadMode() {
        guard isThreadMode else { return }

        // Load first thread entry back to main composer state
        if !threadEntries.isEmpty {
            let firstEntry = threadEntries[0]

            isUpdatingText = true
            defer { isUpdatingText = false }

            postText = firstEntry.text
            mediaItems = firstEntry.mediaItems
            videoItem = firstEntry.videoItem
            selectedGif = firstEntry.selectedGif
            detectedURLs = firstEntry.detectedURLs
            urlCards = firstEntry.urlCards
            selectedEmbedURL = firstEntry.selectedEmbedURL
            urlsKeptForEmbed = firstEntry.urlsKeptForEmbed
            outlineTags = firstEntry.outlineTags.isEmpty ? firstEntry.hashtags : firstEntry.outlineTags
            selectedLanguages = firstEntry.selectedLanguages
            activeLinkFacets = firstEntry.linkFacets
            manualLinkFacets = RichTextFacetUtils.createFacets(from: activeLinkFacets, in: postText)
            quotedPost = firstEntry.quotedPost

            // Preserve font and inline link attributes when exiting thread mode
            #if os(iOS)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.preferredFont(forTextStyle: UIFont.TextStyle.body)
            ]
            richAttributedText = RichTextFacetUtils.createAttributedString(
                from: postText,
                linkFacets: activeLinkFacets,
                baseAttributes: attributes
            )
            #else
            richAttributedText = RichTextFacetUtils.createAttributedString(
                from: postText,
                linkFacets: activeLinkFacets,
                baseAttributes: [:]
            )
            #endif
        }

        // Reset to single post mode
        // Keep the retained entry's identity so saving/collapsing a thread can resume its upload.
        threadEntries = [threadEntries.first ?? ThreadEntry()]
        isThreadMode = false
        isThread = false
        currentThreadIndex = 0

        // Update content
        updatePostContent()
    }

    // MARK: - Media Paste Handling

    @MainActor
    func handleMediaPaste(_ items: [NSItemProvider]) async {
    guard !isEditingPollPost else { return }
        // A post carries images or one video, never both.
        if let videoProvider = items.first(where: { Self.pastedMovieType(in: $0) != nil }) {
            if items.count > 1 {
                alertItem = oneKindOfMediaAlert()
            }
            await pasteVideo(from: videoProvider)
            return
        }
        guard videoItem == nil, selectedGif == nil else {
            alertItem = AlertItem(
                title: String(localized: "Can’t Add Image", comment: "Alert title when pasting an image while a video or GIF is already attached"),
                message: String(localized: "Remove the video or GIF to add images.", comment: "Alert message instructing user to remove video or GIF before pasting images")
            )
            return
        }
        let context = mediaLoadContext()
        for item in items {
            guard ownsMediaLoad(context), !Task.isCancelled else { return }
            guard mediaItems.count < maxImagesAllowed else {
                alertItem = AlertItem(
                    title: String(localized: "Image Limit Reached", comment: "Alert title when post image limit is reached"),
                    message: String(localized: "A post can have up to \(maxImagesAllowed) images.", comment: "Alert message stating maximum number of images per post")
                )
                return
            }
            do {
                let data = try await ComposerImageInput.loadImage(from: item)
                guard ownsMediaLoad(context), !Task.isCancelled else { return }
                // An animated GIF becomes a video; never decode or save it as a still.
                if isDataAnimatedGIF(data) {
                    await processGIFAsVideoFromData(data)
                    continue
                }

                let (preview, draftFile) = await Self.prepareImageAttachment(
                    data, writesDraftFile: ownsEditingDraft
                )
                guard ownsMediaLoad(context), !Task.isCancelled else {
                    releaseUnusedDraftImageFile(draftFile)
                    return
                }
                guard let preview else { throw CocoaError(.fileReadCorruptFile) }

                // Another paste or a photo/video picker can change the available slots while decoding.
                guard mediaItems.count < maxImagesAllowed else {
                    releaseUnusedDraftImageFile(draftFile)
                    alertItem = AlertItem(
                        title: String(localized: "Image Limit Reached", comment: "Alert title when post image limit is reached"),
                        message: String(localized: "A post can have up to \(maxImagesAllowed) images.", comment: "Alert message stating maximum number of images per post")
                    )
                    return
                }
                guard videoItem == nil, selectedGif == nil,
                      !mediaItems.contains(where: { $0.isGifConversion }) else {
                    releaseUnusedDraftImageFile(draftFile)
                    alertItem = AlertItem(
                        title: String(localized: "Can’t Add Image", comment: "Alert title when pasting an image while a video or GIF is already attached"),
                        message: String(localized: "Remove the video or GIF to add images.", comment: "Alert message instructing user to remove video or GIF before pasting images")
                    )
                    return
                }

                var mediaItem = MediaItem()
                mediaItem.rawData = data
                mediaItem.applyPreview(preview)
                mediaItem.isLoading = false
                mediaItems.append(mediaItem)
                if let draftFile {
                    rememberDraftImageFile(draftFile, for: mediaItem.id, data: data, claim: context.claim)
                }
                syncMediaStateToCurrentThread()
                saveDraftIfNeeded()
            } catch {
                guard ownsMediaLoad(context), !Task.isCancelled else { return }
                logger.error("Failed to process pasted media: \(error)")
                alertItem = AlertItem(
                    title: String(localized: "Couldn’t Load Image", comment: "Alert title when a pasted or dropped image fails to load"),
                    message: String(localized: "Try pasting or dropping the image again.", comment: "Alert message when an image from the composer input cannot be read")
                )
            }
        }
    }

    private func oneKindOfMediaAlert() -> AlertItem {
        AlertItem(
            title: String(localized: "One Kind of Media per Post", comment: "Alert title when mixing incompatible media types on a post"),
            message: String(localized: "Remove the existing attachments before adding a video.", comment: "Alert message instructing user to remove existing attachments before adding a video")
        )
    }

    /// The registered movie type of a pasted item, if it is a video.
    nonisolated static func pastedMovieType(in provider: NSItemProvider) -> String? {
        provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .movie) == true }
    }

    /// Copies a pasted video out of the provider's short-lived file into a
    /// temporary file the composer owns.
    @MainActor
    static func copyPastedVideo(from provider: NSItemProvider, typeIdentifier: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                do {
                    let directory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("ComposerPaste", isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let fileExtension = url.pathExtension.isEmpty
                        ? (UTType(typeIdentifier)?.preferredFilenameExtension ?? "mov")
                        : url.pathExtension
                    let destination = directory
                        .appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension(fileExtension)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    @MainActor
    private func pasteVideo(from provider: NSItemProvider) async {
        guard mediaItems.isEmpty, videoItem == nil, selectedGif == nil else {
            alertItem = oneKindOfMediaAlert()
            return
        }
        guard let typeIdentifier = Self.pastedMovieType(in: provider) else { return }
        do {
            let url = try await Self.copyPastedVideo(from: provider, typeIdentifier: typeIdentifier)
            // Something may have been attached while the file copied.
            guard mediaItems.isEmpty, videoItem == nil, selectedGif == nil else {
                try? FileManager.default.removeItem(at: url)
                alertItem = oneKindOfMediaAlert()
                return
            }
            await ingestCapturedVideo(url)
        } catch {
            logger.error("Failed to paste video: \(error.localizedDescription)")
            alertItem = AlertItem(
                title: String(localized: "Couldn’t Paste Video", comment: "Alert title when a pasted video cannot be read"),
                message: String(localized: "Try adding the video from your photo library instead.", comment: "Alert message suggesting the photo picker after a failed video paste")
            )
        }
    }

    @MainActor
    func processDetectedGenmoji(_ genmojiData: Data) async {
        var mediaItem = MediaItem()
        mediaItem.rawData = genmojiData
        let (preview, draftFile) = await Self.prepareImageAttachment(
            genmojiData, writesDraftFile: ownsEditingDraft
        )
        if let preview {
            mediaItem.applyPreview(preview)
        }
        mediaItem.isLoading = false

        let source = MediaSource.genmojiConversion(genmojiData)
        guard !isMediaSourceAlreadyAdded(source) else {
            releaseUnusedDraftImageFile(draftFile)
            return
        }
        trackMediaSource(source)
        guard mediaItems.count < maxImagesAllowed else {
            releaseUnusedDraftImageFile(draftFile)
            return
        }
        mediaItems.append(mediaItem)
        if let draftFile {
            rememberDraftImageFile(draftFile, for: mediaItem.id, data: genmojiData, claim: editingClaim)
        }
    }

    // MARK: - Mention Management

    func insertMention(_ profile: AppBskyActorDefs.ProfileViewBasic) -> Int {
        return selectMentionSuggestion(profile)
    }

    // MARK: - GIF Management

    func removeSelectedGif() {
        selectedGif = nil
        if isThreadMode && threadEntries.indices.contains(currentThreadIndex) {
            threadEntries[currentThreadIndex].selectedGif = nil
        }
        saveDraftIfNeeded()
    }

    // MARK: - Language Management

    func toggleLanguage(_ language: LanguageCodeContainer) {
        // A per-post choice; the default only changes from the language sheet's explicit action.
        if selectedLanguages.contains(language) {
            // Allow removing all languages - it's optional
            selectedLanguages.removeAll { $0 == language }
        } else {
            guard selectedLanguages.count < LanguagePickerSheet.maxLanguages else { return }
            selectedLanguages.append(language)
        }
        saveDraftIfNeeded()
    }

    /// Applies suggested language from detection
    func applySuggestedLanguage() {
        guard let suggested = suggestedLanguage else { return }
        logger.info("PostComposerCore: Applying suggested language: \(suggested.lang.minimalIdentifier)")
        selectedLanguages = [suggested]
        saveDraftIfNeeded()
    }

    // MARK: - Thread Creation

    /// Pre-generates TID record keys for the current post or thread so the initial
    /// submission and any queued outbox retry share identical record keys.
    func preassignRecordKeys() async -> [String] {
        let count: Int
        if isThreadMode {
            updateCurrentThreadEntry()
            let validCount = threadEntries.filter { entry in
                !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !entry.mediaItems.isEmpty ||
                entry.videoItem != nil ||
                entry.selectedGif != nil ||
                postingQuoteReference(for: entry) != nil
            }.count
            count = max(1, validCount)
        } else {
            count = 1
        }
        var keys: [String] = []
        keys.reserveCapacity(count)
        for _ in 0..<count {
            let tid = await TIDGenerator.nextTID()
            keys.append(tid.description)
        }
        return keys
    }

    /// Publishes a queued `PostComposerDraft` snapshot through the full-fidelity
    /// composer pipeline (facets, replies, quotes, link cards, GIFs, photos, videos,
    /// languages, labels, and gate rules) using pre-assigned record keys.
    static func publishOutboxDraft(
        _ draft: PostComposerDraft,
        accountDID: String,
        recordKeys: [String],
        appState: AppState
    ) async throws {
        guard appState.userDID == accountDID, !appState.isAccountSwitchSuspended else {
            throw CancellationError()
        }
    guard draft.poll == nil else { throw CatbirdPollDraft.PublicationError.draftOnly }
        guard draft.circleDestination == nil else {
            throw CircleError.invalidParameter("Offline outbox retries are only supported for public posts.")
        }
        guard let client = appState.atProtoClient else {
            throw AuthError.clientNotInitialized
        }

        // Resolve parent post for replies before publishing.
        var resolvedParent: AppBskyFeedDefs.PostView?
        if let parentURIString = draft.parentPostURI, !parentURIString.isEmpty {
            let parentURI = try ATProtocolURI(uriString: parentURIString)
            let params = AppBskyFeedGetPosts.Parameters(uris: [parentURI])
            let (responseCode, response) = try await client.app.bsky.feed.getPosts(input: params)
            guard (200..<300).contains(responseCode) else {
                throw AuthError.badResponse(responseCode)
            }
            guard let parent = response?.posts.first(where: { $0.uri.uriString() == parentURIString }) else {
                throw NSError(domain: "PostError", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: String(
                        localized: "The post you’re replying to is no longer available.",
                        comment: "Error when a queued reply's parent post was deleted before retry."
                    )
                ])
            }
            resolvedParent = parent
        }

        // Hydrate any quoted post URI that is missing its CID.
        var quoteURIsNeedingCID: [ATProtocolURI] = []
        if let rootQuoteURI = draft.quotedPostURI, draft.quotedPostCID == nil,
           let uri = try? ATProtocolURI(uriString: rootQuoteURI) {
            quoteURIsNeedingCID.append(uri)
        }
        for entry in draft.threadEntries {
            if let qURI = entry.quotedPostURI, entry.quotedPostCID == nil,
               let uri = try? ATProtocolURI(uriString: qURI),
               !quoteURIsNeedingCID.contains(uri) {
                quoteURIsNeedingCID.append(uri)
            }
        }
        var hydratedQuotesByURI: [String: AppBskyFeedDefs.PostView] = [:]
        if !quoteURIsNeedingCID.isEmpty {
            let params = AppBskyFeedGetPosts.Parameters(uris: quoteURIsNeedingCID)
            let (responseCode, response) = try await client.app.bsky.feed.getPosts(input: params)
            guard (200..<300).contains(responseCode) else {
                throw AuthError.badResponse(responseCode)
            }
            for post in response?.posts ?? [] {
                hydratedQuotesByURI[post.uri.uriString()] = post
            }
        }

        let vm = PostComposerViewModel(parentPost: resolvedParent, appState: appState)
        vm.restoreDraftState(draft, hydrateRemoteReferences: false)
        if let resolvedParent {
            vm.parentPost = resolvedParent
            vm.replyTo = resolvedParent
            vm.pendingParentPostURI = resolvedParent.uri.uriString()
        }
        for index in vm.threadEntries.indices {
            if let uri = vm.threadEntries[index].draftQuotedPostURI,
               let hydrated = hydratedQuotesByURI[uri] {
                vm.threadEntries[index].quotedPost = hydrated
                if vm.threadEntries[index].draftQuotedPostCID == nil {
                    vm.threadEntries[index].draftQuotedPostCID = hydrated.cid.string
                }
                if index == vm.currentThreadIndex {
                    vm.quotedPost = hydrated
                }
            }
        }

        if draft.isThreadMode {
            _ = try await vm.createThread(recordKeys: recordKeys.isEmpty ? nil : recordKeys, playFeedback: false)
        } else {
            _ = try await vm.createPost(recordKey: recordKeys.first, playFeedback: false)
        }
    }

    @discardableResult
    func createThread(recordKeys: [String]? = nil, playFeedback: Bool = true) async throws -> Bool {
    guard poll == nil else { throw CatbirdPollDraft.PublicationError.draftOnly }
    if let issue = topicIssue { throw issue }
        let submitSignpost = PerformanceSignposts.beginInterval("ComposerSubmit")
        defer { PerformanceSignposts.endInterval("ComposerSubmit", submitSignpost) }

        // ponytail: block thread mode for circles, add circle threading when needed
        guard destination == .public else {
            throw NSError(domain: "PostError", code: 0, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Thread mode is only supported for public posts", comment: "Error when attempting to publish a multi-post thread to a Circle")
            ])
        }

        try appState.ageAccess.require(.generalContent)
        guard !isSubmissionActive else { throw editingOwnershipError() }
        try ensureDraftReferencesReadyForPosting()
        // Update current thread entry before capturing submission ownership.
        updateCurrentThreadEntry()
        let submissionSnapshot = captureEditingSnapshot()
        let submittedContent = editingContent()
        if editingSession != nil && submissionSnapshot == nil { throw editingOwnershipError() }
        beginSubmission()
        defer { endSubmission() }

        isPosting = true
        defer { isPosting = false }

        let postManager = appState.postManager

        // Filter out empty thread entries
        let validEntries = threadEntries.filter { entry in
            !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !entry.mediaItems.isEmpty ||
            entry.videoItem != nil ||
            entry.selectedGif != nil ||
            postingQuoteReference(for: entry) != nil
        }

        guard !validEntries.isEmpty else {
            throw NSError(domain: "PostError", code: 0, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "Thread has no valid posts", comment: "Error when attempting to publish an empty thread")
            ])
        }

        // Extract just the text from each entry for the batch thread creation
        let postTexts = validEntries.map { $0.text }

        // Snapshot Sendable per-entry inputs on @MainActor before concurrent preparation.
        let currentEntryID = threadEntries.indices.contains(currentThreadIndex) ? threadEntries[currentThreadIndex].id : nil
        let entryCount = validEntries.count
        var entryInputs: [ThreadEntryPreparationInput] = []
        entryInputs.reserveCapacity(entryCount)

        for (idx, entry) in validEntries.enumerated() {
            try appState.ageAccess.require(.generalContent)
            let entryManualFacets: [AppBskyRichtextFacet]
            if !entry.linkFacets.isEmpty {
                entryManualFacets = RichTextFacetUtils.createFacets(from: entry.linkFacets, in: entry.text)
            } else if entry.id == currentEntryID {
                entryManualFacets = manualLinkFacets
            } else {
                entryManualFacets = []
            }

            let quoteRef = postingQuoteReference(for: entry)
            let embedKind: ThreadEntryPreparationInput.EmbedKind
            if let gif = entry.selectedGif {
                embedKind = .gif(gif, quoteRef: quoteRef)
            } else if !entry.mediaItems.isEmpty {
                let imageInputs = try snapshotImageUploadInputs(from: entry.mediaItems)
                embedKind = .images(imageInputs, quoteRef: quoteRef)
            } else if entry.videoItem != nil {
                // Video uploads share MediaUploadManager's single active slot and run serially below.
                embedKind = .videoDeferred
            } else if let quoteRef {
                embedKind = .quoteOnly(quoteRef)
            } else if let embedURL = entry.selectedEmbedURL, let urlCard = entry.urlCards[embedURL] {
                embedKind = .external(urlCard)
            } else {
                embedKind = .none
            }

            entryInputs.append(ThreadEntryPreparationInput(
                index: idx,
                text: entry.text,
                manualFacets: entryManualFacets,
                embedKind: embedKind
            ))
        }

        // Prepare facets and non-video embeds concurrently (up to 3 entries at a time),
        // preserving exact entry ordering and cancelling siblings immediately on failure.
        let maxConcurrency = min(Self.maxConcurrentThreadEntries, entryCount)
        let preparedThread: (
            facets: [[AppBskyRichtextFacet]],
            embeds: [AppBskyFeedPost.AppBskyFeedPostEmbedUnion?]
        ) = try await withThrowingTaskGroup(
            of: (Int, [AppBskyRichtextFacet], AppBskyFeedPost.AppBskyFeedPostEmbedUnion?).self
        ) { group in
            var facetsByIndex = Array<[AppBskyRichtextFacet]?>(repeating: nil, count: entryCount)
            var embedsByIndex = Array<AppBskyFeedPost.AppBskyFeedPostEmbedUnion?>(repeating: nil, count: entryCount)
            var nextIndex = 0

            func enqueue(
                _ input: ThreadEntryPreparationInput,
                into group: inout ThrowingTaskGroup<
                    (Int, [AppBskyRichtextFacet], AppBskyFeedPost.AppBskyFeedPostEmbedUnion?),
                    Error
                >
            ) {
                group.addTask { [self] in
                    try Task.checkCancellation()
                    try await self.requireGeneralContentAccess()
                    async let facetsTask = self.processFacets(
                        for: input.text,
                        manualLinkFacets: input.manualFacets
                    )
                    // Await the throwing embed step first so an upload failure cancels facet work immediately.
                    let embed = try await self.prepareNonVideoThreadEmbed(for: input.embedKind)
                    try Task.checkCancellation()
                    let facets = await facetsTask
                    try Task.checkCancellation()
                    return (input.index, facets, embed)
                }
            }

            while nextIndex < maxConcurrency {
                try Task.checkCancellation()
                enqueue(entryInputs[nextIndex], into: &group)
                nextIndex += 1
            }

            do {
                while let (idx, facets, embed) = try await group.next() {
                    facetsByIndex[idx] = facets
                    embedsByIndex[idx] = embed
                    if nextIndex < entryCount {
                        try Task.checkCancellation()
                        enqueue(entryInputs[nextIndex], into: &group)
                        nextIndex += 1
                    }
                }
            } catch {
                group.cancelAll()
                throw error
            }

            let orderedFacets = facetsByIndex.map { $0 ?? [] }
            return (facets: orderedFacets, embeds: embedsByIndex)
        }

        let allFacets = preparedThread.facets
        var allEmbeds = preparedThread.embeds

        // Serialize video entries so MediaUploadManager's single active upload slot is never contended.
        for (idx, entry) in validEntries.enumerated() {
            guard entry.selectedGif == nil, entry.mediaItems.isEmpty, entry.videoItem != nil else {
                continue
            }
            try Task.checkCancellation()
            try appState.ageAccess.require(.generalContent)
            if let strongRef = postingQuoteReference(for: entry) {
                let record = AppBskyEmbedRecord(record: strongRef)
                if let videoEmbed = try await createVideoEmbedForEntry(entry),
                   case .appBskyEmbedVideo(let video) = videoEmbed {
                    let media = AppBskyEmbedRecordWithMedia.AppBskyEmbedRecordWithMediaMediaUnion.appBskyEmbedVideo(video)
                    allEmbeds[idx] = .appBskyEmbedRecordWithMedia(AppBskyEmbedRecordWithMedia(record: record, media: media))
                }
            } else {
                allEmbeds[idx] = try await createVideoEmbedForEntry(entry)
            }
        }

        let selfLabels = Self.selfLabels(from: selectedLabels)

        // Set up threadgate and postgate for the first post
        let threadgateRules = postingThreadgateRules()
        let postgateRules = postingPostgateRules()

        let perPostLanguages: [[LanguageCodeContainer]] = validEntries.map { entry in
            entry.selectedLanguages
        }
        let perPostHashtags: [[String]] = validEntries.map { entry in
            entry.outlineTags.isEmpty ? entry.hashtags : entry.outlineTags
        }

        // Create the entire thread in one batch operation. Failures propagate so the
        // composer stays open with the draft intact and the user is told what happened.
        try appState.ageAccess.require(.generalContent)
        #if DEBUG
        if let threadSubmitForTesting {
            try await threadSubmitForTesting(postTexts, allFacets, allEmbeds)
            return completeEditingSubmission(submissionSnapshot, content: submittedContent)
        }
        #endif
        try await postManager.createThread(
            posts: postTexts,
            languages: perPostLanguages.first ?? selectedLanguages,
            selfLabels: selfLabels,
            hashtags: perPostHashtags.first ?? outlineTags,
            facets: allFacets,
            embeds: allEmbeds,
            parentPost: parentPost,
            threadgateAllowRules: threadgateRules,
            postgateEmbeddingRules: postgateRules,
            perPostLanguages: perPostLanguages,
            perPostHashtags: perPostHashtags,
      perPostTopics: validEntries.map(\.topic),
            preassignedRKeys: recordKeys,
            expectedAccountDID: appState.userDID,
            playFeedback: playFeedback
        )

        return completeEditingSubmission(submissionSnapshot, content: submittedContent)
    }

    private static let maxConcurrentThreadEntries = 3

    private struct ThreadEntryPreparationInput: Sendable {
        enum EmbedKind: Sendable {
            case none
            case quoteOnly(ComAtprotoRepoStrongRef)
            case gif(TenorGif, quoteRef: ComAtprotoRepoStrongRef?)
            case images([PreparedImageUploadInput], quoteRef: ComAtprotoRepoStrongRef?)
            case external(URLCardResponse)
            case videoDeferred
        }

        let index: Int
        let text: String
        let manualFacets: [AppBskyRichtextFacet]
        let embedKind: EmbedKind
    }

    private func requireGeneralContentAccess() throws {
        try appState.ageAccess.require(.generalContent)
    }

    private func prepareNonVideoThreadEmbed(
        for kind: ThreadEntryPreparationInput.EmbedKind
    ) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        try appState.ageAccess.require(.generalContent)
        switch kind {
        case .none, .videoDeferred:
            return nil
        case .quoteOnly(let strongRef):
            return .appBskyEmbedRecord(AppBskyEmbedRecord(record: strongRef))
        case .gif(let gif, let quoteRef):
            guard let gifEmbed = try await createGifEmbed(gif) else { return nil }
            if let quoteRef, case .appBskyEmbedExternal(let external) = gifEmbed {
                let record = AppBskyEmbedRecord(record: quoteRef)
                let media = AppBskyEmbedRecordWithMedia.AppBskyEmbedRecordWithMediaMediaUnion.appBskyEmbedExternal(external)
                return .appBskyEmbedRecordWithMedia(AppBskyEmbedRecordWithMedia(record: record, media: media))
            }
            return quoteRef == nil ? gifEmbed : nil
        case .images(let inputs, let quoteRef):
            guard let imagesEmbed = try await uploadPublicImagesEmbed(from: inputs) else { return nil }
            if let quoteRef {
                guard let media = Self.recordWithMediaUnion(from: imagesEmbed) else { return nil }
                let record = AppBskyEmbedRecord(record: quoteRef)
                return .appBskyEmbedRecordWithMedia(AppBskyEmbedRecordWithMedia(record: record, media: media))
            }
            return imagesEmbed
        case .external(let urlCard):
            return await createExternalEmbedWithThumbnail(urlCard)
        }
    }

    func createVideoEmbedForEntry(_ entry: ThreadEntry) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        guard let item = entry.videoItem else { return nil }
        return try await createVideoEmbed(for: item, entryID: entry.id)
    }

    /// Maps the embed produced by createImagesEmbed (images for <=4 photos,
    /// gallery for 5+) onto the recordWithMedia media union for quote posts.
    static func recordWithMediaUnion(
        from embed: AppBskyFeedPost.AppBskyFeedPostEmbedUnion
    ) -> AppBskyEmbedRecordWithMedia.AppBskyEmbedRecordWithMediaMediaUnion? {
        switch embed {
        case .appBskyEmbedImages(let images):
            return .appBskyEmbedImages(images)
        case .appBskyEmbedGallery(let gallery):
            return .appBskyEmbedGallery(gallery)
        default:
            return nil
        }
    }

    // MARK: - Post Creation

    @discardableResult
    func createPost(recordKey: String? = nil, playFeedback: Bool = true) async throws -> Bool {
    guard poll == nil else { throw CatbirdPollDraft.PublicationError.draftOnly }
    if let issue = topicIssue { throw issue }
        try appState.ageAccess.require(.generalContent)
        guard !isSubmissionActive else { throw editingOwnershipError() }
        let submissionSnapshot = captureEditingSnapshot()
        let submittedContent = editingContent()
        if editingSession != nil && submissionSnapshot == nil { throw editingOwnershipError() }
        try ensureDraftReferencesReadyForPosting()
        // Create single post
        isPosting = true
        var published = false
        defer {
            isPosting = false
            endSubmission(published: published)
        }

        let submitSignpost = PerformanceSignposts.beginInterval("ComposerSubmit")
        defer { PerformanceSignposts.endInterval("ComposerSubmit", submitSignpost) }

        let submission = beginSubmission()
        if case .circle = submission.destination {
            guard selectedGif == nil, videoItem == nil else {
                throw CircleError.invalidParameter("GIFs, video, and audio are unavailable in Circles.")
            }
            if !mediaItems.isEmpty {
                try await (circleService ?? appState.circleService).requireImages()
            }
        }

        logger.info("Creating post with the selected destination")
        // Process facets and embeds concurrently
        logger.debug("Processing facets...")
        async let facetsTask = processFacets()

        // Create embed if needed
        var embed: AppBskyFeedPost.AppBskyFeedPostEmbedUnion?
        // Encrypted Circles: photos are sealed (keys inside the ciphertext); no
        // plaintext embed of any kind is built or uploaded.
        var encryptedMedia: [CircleEncryptedMedia] = []
        let isEncryptedCircle: Bool = {
            if case let .circle(circle) = submission.destination { return circle.isEncrypted }
            return false
        }()

        if isEncryptedCircle, case let .circle(circle) = submission.destination {
            guard postingQuoteReference() == nil else {
                throw CircleError.invalidParameter("Quote posts are unavailable in encrypted Circles.")
            }
            // The sealed payload carries no embed: the user sees that the
            // selected link card is left out before anything is posted.
            if let notice = droppedLinkCardNotice, !hasShownDroppedLinkCardNotice {
                hasShownDroppedLinkCardNotice = true
                throw CircleError.invalidParameter(notice)
            }
            // D13 before any upload: no current key, nothing is uploaded. This
            // check is authoritative on every submit; its result only ever
            // marks the destination ready. A failure (possibly transient, e.g.
            // offline) never disables Post: the next submit checks again.
            try await (circleService ?? appState.circleService).requireEncryptedPostingKey(circle: circle)
            encryptedPostingReadiness[circle.uri] = true
            if !mediaItems.isEmpty {
                logger.debug("Encrypting \(self.mediaItems.count) images for an encrypted Circle")
                encryptedMedia = try await createEncryptedCircleImages()
            }
        } else if let strongRef = postingQuoteReference() {
            // Check if we have both a quoted post AND media - this requires recordWithMedia
            let record = AppBskyEmbedRecord(record: strongRef)

            if let gif = selectedGif {
                logger.debug("Creating recordWithMedia embed (quote + GIF)")
                if let gifEmbed = try await createGifEmbed(gif),
                   case .appBskyEmbedExternal(let external) = gifEmbed {
                    let media = AppBskyEmbedRecordWithMedia.AppBskyEmbedRecordWithMediaMediaUnion.appBskyEmbedExternal(external)
                    embed = .appBskyEmbedRecordWithMedia(AppBskyEmbedRecordWithMedia(record: record, media: media))
                }
            } else if !mediaItems.isEmpty {
                logger.debug("Creating recordWithMedia embed (quote + \(self.mediaItems.count) images)")
                if let imagesEmbed = try await createImagesEmbed(),
                   let media = Self.recordWithMediaUnion(from: imagesEmbed) {
                    embed = .appBskyEmbedRecordWithMedia(AppBskyEmbedRecordWithMedia(record: record, media: media))
                }
            } else if videoItem != nil {
                logger.debug("Creating recordWithMedia embed (quote + video)")
                if let videoEmbed = try await createVideoEmbed(),
                   case .appBskyEmbedVideo(let video) = videoEmbed {
                    let media = AppBskyEmbedRecordWithMedia.AppBskyEmbedRecordWithMediaMediaUnion.appBskyEmbedVideo(video)
                    embed = .appBskyEmbedRecordWithMedia(AppBskyEmbedRecordWithMedia(record: record, media: media))
                }
            } else {
                logger.debug("Creating quote post embed")
                embed = .appBskyEmbedRecord(record)
            }
        } else if let gif = selectedGif {
            logger.debug("Creating GIF embed")
            embed = try await createGifEmbed(gif)
        } else if !mediaItems.isEmpty {
            logger.debug("Creating images embed for \(self.mediaItems.count) images")
            embed = try await createImagesEmbed()
        } else if videoItem != nil {
            logger.debug("Creating video embed")
            embed = try await createVideoEmbed()
        } else if let embedURL = selectedEmbedURL, let urlCard = urlCards[embedURL] {
            logger.debug("Creating external link embed for selected URL: \(embedURL)")
            embed = await createExternalEmbedWithThumbnail(urlCard)
        } else {
            logger.debug("No embed needed")
        }
        let facets = await facetsTask
        try appState.ageAccess.require(.generalContent)
        logger.debug("Processed \(facets.count) facets")
        let selfLabels = Self.selfLabels(from: selectedLabels)

        let threadgateRules = postingThreadgateRules()
        let postgateRules = postingPostgateRules()

        switch submission.destination {
        case .public:
            let postManager = appState.postManager

            logger.info("Calling postManager.createPost with text: '\(self.postText)', languages: \(self.selectedLanguages.count), facets: \(facets.count), hasEmbed: \(embed != nil), isReply: \(self.parentPost != nil)")

            // Failures propagate so the composer stays open with the draft intact.
            try appState.ageAccess.require(.generalContent)
            try await postManager.createPost(
                postText,
                languages: selectedLanguages,
                metadata: [:],
                hashtags: outlineTags,
        topic: selectedTopic,
                facets: facets,
                parentPost: parentPost,
                selfLabels: selfLabels,
                embed: embed,
                threadgateAllowRules: threadgateRules,
                postgateEmbeddingRules: postgateRules,
                preassignedRKey: recordKey,
                expectedAccountDID: appState.userDID,
                playFeedback: playFeedback
            )

        case let .circle(circle):
            logger.info("Calling CircleService.publishPost to space: '\(circle.uri.uriString())'")
            let service = circleService ?? appState.circleService
            let replyRef = circleReplyRef()
            let circleDraft = CirclePostDraft(
                text: postText,
                facets: facets.isEmpty ? nil : facets,
                reply: replyRef,
                langs: selectedLanguages,
                labels: selfLabels.values.isEmpty
                    ? nil
                    : AppBskyFeedPost.AppBskyFeedPostLabelsUnion
                        .comAtprotoLabelDefsSelfLabels(selfLabels),
                embed: embed,
                createdAt: ATProtocolDate(date: submission.createdAt),
                encryptedMedia: encryptedMedia
            )
            do {
                try appState.ageAccess.require(.generalContent)
                let published = try await service.publish(destination: circle, draft: circleDraft)
                if published.repostedAfterKeyRefresh {
                    appState.toastManager.show(
                        ToastItem(message: CirclePostCopy.repostedAfterKeyRefresh, icon: "key.fill")
                    )
                } else if published.keyCheckFailed {
                    appState.toastManager.show(
                        ToastItem(message: CirclePostCopy.keyCheckFailed, icon: "exclamationmark.triangle")
                    )
                }
                NotificationCenter.default.post(
                    name: .circlePostPublished,
                    object: nil,
                    userInfo: [
                        "accountDID": appState.userDID ?? "",
                        "spaceURI": circle.uri.uriString()
                    ]
                )
            } catch {
                logger.error("Circle post creation failed: \(error.localizedDescription)")
                throw error
            }
        }
        published = true

        logger.info("Post created successfully")
        return completeEditingSubmission(submissionSnapshot, content: submittedContent)
    }

    // MARK: - Thumbnail Management

    /// Starts uploading the selected link card's thumbnail as soon as the card and the
    /// selection both exist, so submit only waits for an upload already in flight. Cards that
    /// are not the embed are never uploaded.
    @MainActor
    func preUploadThumbnails() {
        guard let embedURL = selectedEmbedURL, let urlCard = urlCards[embedURL] else { return }
        _ = thumbnailUploadTask(for: urlCard)
    }

    /// Returns the in-flight upload for a card's thumbnail, starting one if the card has an
    /// image that isn't uploaded yet.
    @MainActor
    private func thumbnailUploadTask(for urlCard: URLCardResponse) -> Task<Blob?, Never>? {
        let cacheKey = urlCard.resolvedURL
        guard destination == .public, !urlCard.image.isEmpty, urlCard.thumbnailBlob == nil,
              thumbnailCache[cacheKey] == nil else {
            return nil
        }
        if let inFlight = thumbnailUploadTasks[cacheKey] { return inFlight }
        let task = Task { [weak self] () -> Blob? in
            guard let self else { return nil }
            let blob = await self.uploadAndCacheThumbnail(imageURL: urlCard.image, urlCard: urlCard)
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

    /// Check if thumbnail is available for a URL
    func hasThumbnail(for url: String) -> Bool {
        return thumbnailCache[url] != nil || urlCards[url]?.thumbnailBlob != nil
    }

    /// Get thumbnail blob for a URL
    func getThumbnail(for url: String) -> Blob? {
        return urlCards[url]?.thumbnailBlob ?? thumbnailCache[url]
    }

    /// Retry thumbnail upload for a specific URL
    @MainActor
    func retryThumbnailUpload(for url: String) async {
        guard let urlCard = urlCards[url],
              !urlCard.image.isEmpty,
              thumbnailCache[url] == nil,
              urlCard.thumbnailBlob == nil else {
            return
        }

        logger.info("Retrying thumbnail upload for: \(url)")
        _ = await thumbnailUploadTask(for: urlCard)?.value
    }

    // MARK: - Additional Helper Methods

    func insertEmoji(_ emoji: String) {
        postText += emoji
        updatePostContent()
    }

    func selectGif(_ gif: TenorGif) {
    guard !isEditingPollPost else { return }
        selectedGif = gif
        showingGifPicker = false
        // Clear other media when GIF is selected
        mediaItems.removeAll()
        videoItem = nil

        // Sync media state to current thread
        if isThreadMode && threadEntries.indices.contains(currentThreadIndex) {
            threadEntries[currentThreadIndex].selectedGif = selectedGif
            threadEntries[currentThreadIndex].mediaItems = []
            threadEntries[currentThreadIndex].videoItem = nil
        }

        // Save draft after GIF selection
        saveDraftIfNeeded()
    }

    var isPostButtonDisabled: Bool {
        return !submitValidationState.canSubmit
    }

    func hasClipboardMedia() -> Bool {
        // Check if clipboard has media content
        // For now, return false - would need to check UIPasteboard
        return false
    }

    var currentThreadEntryIndex: Int {
        get { currentThreadIndex }
        set { currentThreadIndex = newValue }
    }

    func updateCurrentThreadEntry() {
        // Save current post content to the current thread entry
        guard threadEntries.indices.contains(currentThreadIndex) else { return }

        threadEntries[currentThreadIndex].text = postText
        threadEntries[currentThreadIndex].mediaItems = mediaItems
        threadEntries[currentThreadIndex].videoItem = videoItem
        threadEntries[currentThreadIndex].selectedGif = selectedGif
        threadEntries[currentThreadIndex].detectedURLs = detectedURLs
        threadEntries[currentThreadIndex].urlCards = urlCards
        threadEntries[currentThreadIndex].selectedEmbedURL = selectedEmbedURL
        threadEntries[currentThreadIndex].urlsKeptForEmbed = urlsKeptForEmbed
        threadEntries[currentThreadIndex].hashtags = outlineTags
        threadEntries[currentThreadIndex].selectedLanguages = selectedLanguages
        threadEntries[currentThreadIndex].outlineTags = outlineTags
        threadEntries[currentThreadIndex].linkFacets = activeLinkFacets
        threadEntries[currentThreadIndex].quotedPost = quotedPost
    }

    func loadEntryState() {
        // Load the current thread entry state into the composer
        guard threadEntries.indices.contains(currentThreadIndex) else { return }

        isUpdatingText = true
        defer { isUpdatingText = false }

        let entry = threadEntries[currentThreadIndex]

        // First clear all state to prevent contamination
        clearComposerState()

        // Then load the entry state
        postText = entry.text
        mediaItems = entry.mediaItems
        videoItem = entry.videoItem
        selectedGif = entry.selectedGif
        detectedURLs = entry.detectedURLs
        urlCards = entry.urlCards
        selectedEmbedURL = entry.selectedEmbedURL
        urlsKeptForEmbed = entry.urlsKeptForEmbed
        outlineTags = entry.outlineTags.isEmpty ? entry.hashtags : entry.outlineTags
        selectedLanguages = entry.selectedLanguages
        activeLinkFacets = entry.linkFacets
        manualLinkFacets = RichTextFacetUtils.createFacets(from: activeLinkFacets, in: postText)
        quotedPost = entry.quotedPost

        // Sync attributed text with proper font and inline link attributes
        #if os(iOS)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: UIFont.TextStyle.body)
        ]
        richAttributedText = RichTextFacetUtils.createAttributedString(
            from: postText,
            linkFacets: activeLinkFacets,
            baseAttributes: attributes
        )
        #else
        richAttributedText = RichTextFacetUtils.createAttributedString(
            from: postText,
            linkFacets: activeLinkFacets,
            baseAttributes: [:]
        )
        #endif

        // Restoring a value does not resume its former task.
        for index in mediaItems.indices where mediaItems[index].image == nil {
            mediaItems[index].isLoading = false
        }
        if videoItem?.image == nil {
            videoItem?.isLoading = false
        }

        // Update content after loading
        updatePostContent()
    }

    func removeThreadEntry(at index: Int) {
    guard index != 0 || poll == nil else { return }
        guard threadEntries.count > 1, threadEntries.indices.contains(index) else { return }
        // The live editor holds the active entry's text; save it before indices shift.
        updateCurrentThreadEntry()
        threadEntries.remove(at: index)
        if index < currentThreadIndex {
            currentThreadIndex -= 1
        }
        currentThreadIndex = min(currentThreadIndex, threadEntries.count - 1)
        isThread = threadEntries.count > 1

        if isThreadMode && threadEntries.count <= 1 {
            // Only one entry remains, so revert to single-post mode.
            currentThreadIndex = 0
            exitThreadMode()
        } else {
            loadEntryState()
        }
        saveDraftIfNeeded()
    }

    func moveThreadEntry(from index: Int, direction: Int) {
        // direction: -1 for up, +1 for down
        let newIndex = index + direction
        moveThreadEntry(from: index, to: newIndex)
    }

    func moveThreadEntry(from sourceIndex: Int, to destinationIndex: Int) {
    // The question belongs to the first post. Moving it would attach options to unrelated text.
    guard poll == nil || (sourceIndex != 0 && destinationIndex != 0) else { return }
        guard sourceIndex != destinationIndex,
              threadEntries.indices.contains(sourceIndex),
              threadEntries.indices.contains(destinationIndex) else { return }
        updateCurrentThreadEntry()
        let activeEntryID = threadEntries.indices.contains(currentThreadIndex)
            ? threadEntries[currentThreadIndex].id
            : nil
        let entry = threadEntries.remove(at: sourceIndex)
        threadEntries.insert(entry, at: destinationIndex)
        currentThreadIndex = destinationIndex
        if threadEntries[currentThreadIndex].id != activeEntryID {
            loadEntryState()
        }
        saveDraftIfNeeded()
    }

    // MARK: - Embed Creation Helpers

    private func createGifEmbed(_ gif: TenorGif) async throws -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        guard destination == .public else {
            throw CircleError.invalidParameter("GIFs are unavailable in Circles.")
        }
        try appState.ageAccess.require(.generalContent)
        guard let client = appState.atProtoClient else { return nil }

        // Get the proper GIF media URL (not the Tenor page URL)
        // Debug: Log all available formats to find the right one
        logger.debug("Available media formats:")
        logger.debug("gif: \(gif.media_formats.gif?.url ?? "nil")")
        logger.debug("mediumgif: \(gif.media_formats.mediumgif?.url ?? "nil")")
        logger.debug("tinygif: \(gif.media_formats.tinygif?.url ?? "nil")")
        logger.debug("nanogif: \(gif.media_formats.nanogif?.url ?? "nil")")
        logger.debug("mp4: \(gif.media_formats.mp4?.url ?? "nil")")
        logger.debug("loopedmp4: \(gif.media_formats.loopedmp4?.url ?? "nil")")

        // `external.uri` must always point at the canonical static image asset
        // (`.gif`), never at an `.mp4`/`.loopedmp4` URL. app.bsky.embed.external has
        // no video/animated type, and other clients' GIF renderers (e.g. the
        // official Bluesky app's SDWebImage-based decoder) expect image bytes at
        // this URI — handing them an MP4 makes decoding silently fail and the
        // embed spins forever. Klipy's `.gif` and `.mp4` filenames aren't
        // derivable from one another, so instead of swapping the URI we encode
        // the video variants as `mp4=`/`webm=` query-param slugs alongside the
        // existing `hh=`/`ww=` dims — mirroring the official Bluesky composer's
        // Klipy convention (`parseKlipyGif` in bluesky-social/social-app) so
        // clients that DO support inline video can still play it, while every
        // client's image path keeps working. Catbird's own reader
        // (ExternalEmbedView.setupKlipyMedia) derives the playable MP4 URL from
        // these slugs.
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
            logger.debug("🔬 Selected GIF URL for embed: \(gifURL)")
        } else {
            // Fallback to the page URL if no static image format is available
            gifURL = gif.url
        }

        // Upload thumbnail if available
        var thumbBlob: Blob?
        if let previewURL = gif.media_formats.gifpreview?.url ?? gif.media_formats.tinygifpreview?.url {
            do {
                guard let previewRequestURL = URL(string: previewURL) else { throw URLError(.badURL) }
                let (data, _) = try await URLSession.shared.data(from: previewRequestURL)
                let thumbMimeType = ImageMetadataStripper.detectMIMEType(from: data)
                try appState.ageAccess.require(.generalContent)
                guard !Task.isCancelled, appState.atProtoClient === client,
                      !appState.isAccountSwitchSuspended else { throw CancellationError() }
                let (_, uploadResult) = try await client.com.atproto.repo.uploadBlob(data: data, mimeType: thumbMimeType)
                thumbBlob = uploadResult?.blob
            } catch {
                logger.debug("Failed to upload GIF thumbnail: \(error)")
            }
        }

        // Use proper title and description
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

    /// Klipy media-format URLs share a directory prefix but have unrelated
    /// per-format filenames (e.g. `.../VBhPiYbU.gif` vs `.../vmABfQaq.mp4`).
    /// Returns just the filename slug (no extension) so it can be carried as a
    /// `mp4=`/`webm=` query param on the canonical `.gif` URI and substituted
    /// back into the path by the reader to reconstruct the playable URL.
    private func klipySlug(from urlString: String) -> String? {
        guard let url = URL(string: urlString) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? nil : name
    }

    private func createQuoteEmbed(_ quotedPost: AppBskyFeedDefs.PostView) -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        let strongRef = ComAtprotoRepoStrongRef(
            uri: quotedPost.uri,
            cid: quotedPost.cid
        )

        return .appBskyEmbedRecord(AppBskyEmbedRecord(record: strongRef))
    }

    private func createExternalEmbed(_ urlCard: URLCardResponse) -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        // Priority order for thumbnail:
        // 1. URLCard's cached thumbnailBlob
        // 2. Thumbnail cache by URL
        // 3. Async upload if needed
        let cacheKey = urlCard.resolvedURL
        let thumbBlob = destination == .public ? (urlCard.thumbnailBlob ?? thumbnailCache[cacheKey]) : nil

        let external = AppBskyEmbedExternal.External(
            uri: URI(uriString: cacheKey),
            title: urlCard.title,
            description: urlCard.description,
            thumb: thumbBlob,
            associatedRefs: urlCard.associatedRefs
        )

        // Start async thumbnail upload if image is available and not cached
        if destination == .public && thumbBlob == nil {
            _ = thumbnailUploadTask(for: urlCard)
        }

        return .appBskyEmbedExternal(AppBskyEmbedExternal(external: external))
    }

    /// Create external embed with synchronous thumbnail if available
    @MainActor
    private func createExternalEmbedWithThumbnail(_ urlCard: URLCardResponse) async -> AppBskyFeedPost.AppBskyFeedPostEmbedUnion? {
        // Check for existing thumbnail
        let cacheKey = urlCard.resolvedURL
        var thumbBlob = destination == .public ? (urlCard.thumbnailBlob ?? thumbnailCache[cacheKey]) : nil

        // Wait for the upload started when the card was selected, or start it now. A failed
        // earlier attempt is not cached, so this tries again.
        if destination == .public, thumbBlob == nil, let upload = thumbnailUploadTask(for: urlCard) {
            let uploaded = await upload.value
            thumbBlob = destination == .public ? uploaded : nil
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

    /// Uploads thumbnail for external embed and caches the blob reference
    @MainActor
    private func uploadAndCacheThumbnail(imageURL: String, urlCard: URLCardResponse) async -> Blob? {
        guard destination == .public else { return nil }
        guard let client = appState.atProtoClient,
              let url = URL(string: imageURL) else {
            logger.warning("Cannot upload thumbnail: invalid URL or missing client")
            return nil
        }

        do {
            try appState.ageAccess.require(.generalContent)
            logger.debug("Downloading thumbnail from: \(imageURL)")

            // The og:image URL comes from the linked page, so it is untrusted: download it
            // through the hardened fetcher (public hosts only, capped stream), then decode and
            // re-encode it so only real image pixels ever reach the PDS.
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

            guard let httpResponse = response as? HTTPURLResponse,
                  httpResponse.statusCode == 200 else {
                logger.warning("Failed to download thumbnail: invalid HTTP response")
                return nil
            }

            let processedData = try await Self.preparedThumbnailUpload(data)
            let mimeType = Self.thumbnailUploadMIMEType(
                declared: httpResponse.mimeType, data: processedData, reencoded: true
            )

            logger.debug("Uploading thumbnail (\(processedData.count) bytes) with MIME type: \(mimeType)")

            // The audience can change while the thumbnail downloads.
            guard destination == .public else { return nil }
            try appState.ageAccess.require(.generalContent)
            guard !Task.isCancelled, appState.atProtoClient === client,
                  !appState.isAccountSwitchSuspended else { throw CancellationError() }
            let blob: Blob
            #if DEBUG
            if let testUpload = imageBlobUploadForTesting {
                blob = try await testUpload(processedData, mimeType)
            } else {
                let (uploadCode, uploadResult) = try await client.com.atproto.repo.uploadBlob(
                    data: processedData,
                    mimeType: mimeType
                )
                guard uploadCode >= 200 && uploadCode < 300,
                      let uploaded = uploadResult?.blob else {
                    logger.error("Failed to upload thumbnail: HTTP \(uploadCode)")
                    return nil
                }
                blob = uploaded
            }
            #else
            let (uploadCode, uploadResult) = try await client.com.atproto.repo.uploadBlob(
                data: processedData,
                mimeType: mimeType
            )

            guard uploadCode >= 200 && uploadCode < 300,
                  let uploaded = uploadResult?.blob else {
                logger.error("Failed to upload thumbnail: HTTP \(uploadCode)")
                return nil
            }
            blob = uploaded
            #endif

            logger.info("Successfully uploaded thumbnail for external embed: \(String(describing:blob.ref?.cid.string))")

            // Cache the blob reference for future use
            let cacheKey = urlCard.resolvedURL
            thumbnailCache[cacheKey] = blob

            // Update the URL card if it still exists in current cards
            if var existingCard = urlCards[cacheKey] {
                existingCard.thumbnailBlob = blob
                if existingCard.sourceURL == nil {
                    existingCard.sourceURL = cacheKey
                }
                urlCards[cacheKey] = existingCard
            }
            return blob
        } catch {
            logger.error("Failed to upload thumbnail: \(error.localizedDescription)")
            return nil
        }
    }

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
    /// within the blob limit. Anything that is not a decodable image (HTML, JSON, text, a
    /// truncated file) throws, so it is never uploaded.
    nonisolated static func preparedThumbnailUpload(_ data: Data) async throws -> Data {
        guard !data.isEmpty else { throw ComposerImagePreparation.PreparationError.unreadableImage }
        return try await ComposerImagePreparation.prepareForUpload(data).data
    }

    /// The Content-Type for a link-card thumbnail upload. Re-encoded bytes are JPEG. Otherwise
    /// the server's type is used when it names an image; when it doesn't (for example a WebP
    /// served as application/octet-stream), the type comes from the bytes. Petrel converts and
    /// strips only `image/` uploads, so a mislabelled WebP would otherwise fail its metadata
    /// strip and the card would lose its thumbnail.
    nonisolated static func thumbnailUploadMIMEType(declared: String?, data: Data, reencoded: Bool) -> String {
        if reencoded { return "image/jpeg" }
        if let declared = declared?.lowercased(), declared.hasPrefix("image/") { return declared }
        return ImageMetadataStripper.detectMIMEType(from: data)
    }

    // MARK: - Facet Processing

    private func processFacets() async -> [AppBskyRichtextFacet] {
        await processFacets(for: postText, manualLinkFacets: manualLinkFacets)
    }

    /// Builds the facets for `text` without touching the live editor state.
    private func processFacets(
        for text: String,
        manualLinkFacets linkFacets: [AppBskyRichtextFacet]
    ) async -> [AppBskyRichtextFacet] {
        // Use the same PostParser logic that's used for real-time parsing to ensure consistency
        logger.debug("PostComposer: processFacets called with text length=\(text.count)")
        let (_, _, facets, _, _) = PostParser.parsePostContent(text, resolvedProfiles: resolvedProfiles, detectLanguage: false)

        // Try to resolve any unresolved mentions for posting
        var enhancedFacets = facets
        let unresolvedMentions = extractUnresolvedMentions(from: text)

        if !unresolvedMentions.isEmpty {
            logger.debug("PostComposer: Found \(unresolvedMentions.count) unresolved mentions, attempting to resolve")
            let resolvedMentionFacets = await resolveAndCreateMentionFacets(for: unresolvedMentions, in: text)
            enhancedFacets.append(contentsOf: resolvedMentionFacets)
        }

        // Merge in manual inline link facets (from UIKit editor)
        logger.debug("PostComposer: Checking manualLinkFacets: count=\(linkFacets.count)")
        if !linkFacets.isEmpty {
            logger.debug("PostComposer: Adding \(linkFacets.count) manual link facets")
            enhancedFacets.append(contentsOf: linkFacets)
        } else {
            logger.debug("PostComposer: No manual link facets to add")
        }

        // Filter out phantom mentions (length <= 1) which can cause issues
        enhancedFacets = enhancedFacets.filter { facet in
            let length = facet.index.byteEnd - facet.index.byteStart
            if length <= 1 {
                // Check if it's a mention
                if case .appBskyRichtextFacetMention = facet.features.first {
                    logger.warning("PostComposer: Filtering out phantom mention facet of length \(length) at \(facet.index.byteStart)")
                    return false
                }
            }
            return true
        }

        logger.debug("PostComposer: Final facets count: \(enhancedFacets.count)")
        return enhancedFacets
    }

    /// Extract mention handles from text that aren't in resolvedProfiles
    private func extractUnresolvedMentions(from text: String) -> [(handle: String, range: NSRange)] {
        var unresolved: [(String, NSRange)] = []

        // Handles need at least one dot; a trailing "." or "-" ends the sentence, not the handle.
        let mentionPattern = #"(?<![\w.])@([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+)"#
        if let regex = try? NSRegularExpression(pattern: mentionPattern, options: []) {
            let matches = regex.matches(in: text, options: [], range: NSRange(text.startIndex..., in: text))

            for match in matches {
                if let range = Range(match.range, in: text) {
                    let handle = String(text[range].dropFirst()) // Remove @

                    // Only include if not already resolved
                    if resolvedProfiles[handle] == nil {
                        unresolved.append((handle, match.range))
                    }
                }
            }
        }

        return unresolved
    }

    /// Attempt to resolve mentions and create facets for them
    private func resolveAndCreateMentionFacets(
        for mentions: [(handle: String, range: NSRange)],
        in text: String
    ) async -> [AppBskyRichtextFacet] {
        guard let client = appState.atProtoClient, !mentions.isEmpty else { return [] }
        #if DEBUG
        let testSearch = mentionSearchForTesting
        #endif

        return await withTaskGroup(of: (AppBskyRichtextFacet?, String, AppBskyActorDefs.ProfileViewBasic?).self) { group in
            for (handle, range) in mentions {
                group.addTask { [client] in
                    guard !Task.isCancelled else { return (nil, handle, nil) }
                    do {
                        #if DEBUG
                        if let testSearch {
                            if let profileBasic = try await testSearch(handle) {
                                let byteRange = Self.calculateByteRange(for: range, in: text)
                                let mention = AppBskyRichtextFacet.Mention(did: profileBasic.did)
                                let feature = AppBskyRichtextFacet.AppBskyRichtextFacetFeaturesUnion.appBskyRichtextFacetMention(mention)
                                let facet = AppBskyRichtextFacet(
                                    index: AppBskyRichtextFacet.ByteSlice(
                                        byteStart: byteRange.location,
                                        byteEnd: byteRange.location + byteRange.length
                                    ),
                                    features: [feature]
                                )
                                return (facet, handle, profileBasic)
                            }
                            return (nil, handle, nil)
                        }
                        #endif

                        let params = AppBskyActorSearchActorsTypeahead.Parameters(q: handle, limit: 1)
                        let (responseCode, searchResponse) = try await client.app.bsky.actor.searchActorsTypeahead(input: params)

                        if responseCode >= 200 && responseCode < 300,
                           let response = searchResponse,
                           let profile = response.actors.first,
                           profile.handle.description.lowercased() == handle.lowercased() {

                            let profileBasic = AppBskyActorDefs.ProfileViewBasic(
                                did: profile.did,
                                handle: profile.handle,
                                displayName: profile.displayName,
                                pronouns: profile.pronouns, avatar: profile.avatar,
                                associated: profile.associated,
                                viewer: profile.viewer,
                                labels: profile.labels,
                                createdAt: profile.createdAt,
                                verification: profile.verification,
                                status: profile.status,
                                debug: nil
                            )

                            let byteRange = Self.calculateByteRange(for: range, in: text)
                            let mention = AppBskyRichtextFacet.Mention(did: profile.did)
                            let feature = AppBskyRichtextFacet.AppBskyRichtextFacetFeaturesUnion.appBskyRichtextFacetMention(mention)

                            let facet = AppBskyRichtextFacet(
                                index: AppBskyRichtextFacet.ByteSlice(
                                    byteStart: byteRange.location,
                                    byteEnd: byteRange.location + byteRange.length
                                ),
                                features: [feature]
                            )
                            return (facet, handle, profileBasic)
                        }
                    } catch {
                        // ignore resolution failure
                    }
                    return (nil, handle, nil)
                }
            }

            var newFacets: [AppBskyRichtextFacet] = []
            for await (facet, handle, profileBasic) in group {
                if let profileBasic {
                    self.resolvedProfiles[handle] = profileBasic
                }
                if let facet {
                    newFacets.append(facet)
                }
            }
            return newFacets
        }
    }

    private nonisolated static func calculateByteRange(for range: NSRange, in text: String) -> NSRange {
        // Convert NSRange to byte range for UTF-8 encoding
        let nsString = text as NSString
        let substring = nsString.substring(with: range)
        let bytesBefore = nsString.substring(to: range.location).data(using: .utf8)?.count ?? 0
        let bytesInRange = substring.data(using: .utf8)?.count ?? 0
        return NSRange(location: bytesBefore, length: bytesInRange)
    }
}
