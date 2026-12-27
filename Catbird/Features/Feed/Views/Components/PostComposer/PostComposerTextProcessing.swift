import Foundation
import NaturalLanguage
import Petrel
import SwiftUI
import os

// MARK: - Text Processing Extension

extension PostComposerViewModel {
    
    // MARK: - Real-time Text Parsing and Highlighting
    
    /// Re-parses the text 300 ms after the last edit. The task holds the view model weakly, so
    /// a pending pass never keeps a closed composer and its photos alive.
    func updatePostContent() {
        textProcessingDebounceTask?.cancel()
        textProcessingDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.performUpdatePostContent()
        }
    }
    
    private func performUpdatePostContent() {
        logger.trace("PostComposerTextProcessing: updatePostContent start - length: \(self.postText.count), cursor: \(self.cursorPosition)")
        updateSuggestedLanguage()
        logger.trace("PostComposerTextProcessing: Detected language: \(self.suggestedLanguage?.lang.minimalIdentifier ?? "none")")

    // The text may have changed without the editor: a mention, a second link, a rewrite.
    if !activeLinkFacets.isEmpty {
      updateManualLinkFacets(from: activeLinkFacets)
        }

    // Parse the text content to get URLs and update mentions
    let addedLinks = manualLinkFacets
    let automaticText = bluemoji.textForAutomaticFacets(postText, excluding: addedLinks)
    let (parsedFacets, urls) = PostParser.parsePostContent(
      automaticText, addedLinks: addedLinks, resolvedProfiles: resolvedProfiles)
    logger.trace(
      "PostComposerTextProcessing: Parser results - facets: \(parsedFacets.count), URLs: \(urls.count), added links: \(addedLinks.count)"
    )

        // Update attributed text with highlighting using existing RichText implementation
    updateAttributedText(facets: parsedFacets + addedLinks)
        
        // Handle URLs with debouncing
        handleDetectedURLsOptimized(urls)

        Task {
            await updateMentionSuggestions()
        }
    }
    
    func updateFromAttributedText(_ nsAttributedText: NSAttributedString, cursorPosition: Int = 0) {
        // Extract plain text from attributed text
        let newText = nsAttributedText.string
        
        // Store cursor position for mention detection
        self.cursorPosition = cursorPosition
        
        // Only update if text actually changed to avoid infinite loops
    if !isUpdatingText && !newText.utf8.elementsEqual(postText.utf8) {
            logger.trace("PostComposerTextProcessing: Text changed, updating - old length: \(self.postText.count), new length: \(newText.count)")
            isUpdatingText = true
            
            postText = newText
            richAttributedText = nsAttributedText
            
            // AttributedString is updated on-demand during facet export rather than every keystroke
            
            // Trigger standard post content update
            updatePostContent()
            
            isUpdatingText = false
        } else {
            logger.trace("PostComposerTextProcessing: Text unchanged or already updating - skipping")
        }
    }
    
    // MARK: - iOS 26+ AttributedString Support
    
    @available(iOS 26.0, macOS 15.0, *)
    func updateFromAttributedString(_ attributedString: AttributedString) {
        logger.trace("RT: updateFromAttributedString len=\(String(attributedString.characters).count)")
        // Extract plain text from attributed string
        let newText = String(attributedString.characters)
        
        // Only update if text actually changed to avoid infinite loops
    if !isUpdatingText && !newText.utf8.elementsEqual(postText.utf8) {
            isUpdatingText = true
            
            postText = newText
            attributedPostText = attributedString
            
            // Convert to NSAttributedString for legacy compatibility
            richAttributedText = NSAttributedString(attributedString)
            
            // Extract any existing facets from the AttributedString using Petrel's infrastructure
            do {
                if let facets = try attributedString.toFacets() {
                    logger.trace("RT: toFacets -> count=\(facets.count)")
                    // Update content using existing facets
                    updateWithExistingFacets(facets)
                } else {
                    // Trigger standard post content update if no facets
                    updatePostContent()
                }
            } catch {
                logger.error("Failed to extract facets from AttributedString: \(error)")
                // Fallback to standard update
                updatePostContent()
            }
            
            isUpdatingText = false
        }
    }
    
    private func updateWithExistingFacets(_ facets: [AppBskyRichtextFacet]) {
        logger.trace("RT: updateWithExistingFacets count=\(facets.count)")
        // Update attributed text with existing facets using Petrel's infrastructure
        let mockPost = AppBskyFeedPost(text: postText, entities: nil, facets: facets, reply: nil, embed: nil, langs: nil, labels: nil, tags: nil, createdAt: ATProtocolDate(date: Date()))
        
        // Use Petrel's built-in facetsAsAttributedString method
        if #available(iOS 26.0, macOS 15.0, *) {
            attributedPostText = mockPost.facetsAsAttributedString
            richAttributedText = NSAttributedString(attributedPostText)
        } else {
            richAttributedText = NSAttributedString(mockPost.facetsAsAttributedString)
        }
        
        // Update language and mention suggestions. Do NOT generate URL cards from link facets
        // to avoid auto-creating external embeds when users add inline links.
        updateSuggestedLanguage()
        
        Task {
            await updateMentionSuggestions()
        }
    }
    
    private func extractURLsFromFacets(_ facets: [AppBskyRichtextFacet]) -> [String] {
        var urls: [String] = []
        for facet in facets {
            for feature in facet.features {
                if case .appBskyRichtextFacetLink(let link) = feature {
                    urls.append(link.uri.uriString())
                }
            }
        }
        return urls
    }
    
    func syncAttributedTextFromPlainText() {
        // Update NSAttributedString when plain text changes
        if postText != richAttributedText.string && !isUpdatingText {
            richAttributedText = NSAttributedString(string: postText)
            
            // Update AttributedString for iOS 26+ compatibility
            if #available(iOS 26.0, macOS 15.0, *) {
                attributedPostText = AttributedString(richAttributedText)
            }
        }
    }
    
    /// Update the attributed text with real-time highlighting using Petrel's infrastructure
    private func updateAttributedText(facets: [AppBskyRichtextFacet]) {
        logger.trace("RT: updateAttributedText facets=\(facets.count)")
        // Use Petrel's built-in facetsAsAttributedString method for consistent formatting
        let mockPost = AppBskyFeedPost(text: postText, entities: nil, facets: facets, reply: nil, embed: nil, langs: nil, labels: nil, tags: nil, createdAt: ATProtocolDate(date: Date()))
        let styledAttributedText = mockPost.facetsAsAttributedString
        
        // Convert to mutable attributed string to add overflow highlighting
        let mutableAttrString = NSMutableAttributedString(attributedString: NSAttributedString(styledAttributedText))
    markFoundLinks(in: mutableAttrString)
        
        // Apply red background to characters beyond 300-char limit
        if postText.count > 300 {
            // Characters are graphemes; the attributed string is indexed in UTF-16.
            let overflowStart = postText.index(postText.startIndex, offsetBy: 300)
            let overflowRange = NSRange(overflowStart..<postText.endIndex, in: postText)
            #if os(iOS)
            mutableAttrString.addAttribute(.backgroundColor, value: UIColor.systemRed.withAlphaComponent(0.3), range: overflowRange)
            #else
            mutableAttrString.addAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.3), range: overflowRange)
            #endif
            logger.trace("PostComposerTextProcessing: Applied red background to overflow text - range: \(overflowRange)")
        }
        
        // Update both AttributedString (iOS 26+) and NSAttributedString (legacy)
        if #available(iOS 26.0, macOS 15.0, *) {
            attributedPostText = AttributedString(mutableAttrString)
            richAttributedText = mutableAttrString
        } else {
            richAttributedText = mutableAttrString
        }
    }
    
  /// Marks what the composer found by itself, so the editor doesn't read it back as a link someone
  /// added: see `RichTextFacetUtils.linkFacets(in:)`.
  private func markFoundLinks(in text: NSMutableAttributedString) {
    let added = activeLinkFacets.map(\.range)
    text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
      guard let url = value as? URL, url.scheme != "mention",
        !added.contains(where: { NSIntersectionRange($0, range).length > 0 })
      else { return }
      text.addAttribute(.link, value: url.absoluteString, range: range)
    }
  }

    /// Shorten URLs for better display while preserving full URL in facets
    private func shortenURLForDisplay(_ url: URL) -> String {
        let host = url.host ?? ""
        let path = url.path
        
        // For common domains, show just the domain
        if path.isEmpty || path == "/" {
            return host
        }
        
        // For paths, show domain + truncated path
        let maxPathLength = 15
        if path.count > maxPathLength {
            let truncatedPath = String(path.prefix(maxPathLength)) + "…"
            return "\(host)\(truncatedPath)"
        }
        
        return "\(host)\(path)"
    }
    
    // MARK: - Language Detection

    /// NLLanguageRecognizer is unreliable on very short text. Bluesky's native composer waits
    /// for 10 characters and drops its suggestion below that (social-app SuggestedLanguage.tsx,
    /// MIN_TEXT_LENGTH).
    static let minimumLanguageDetectionLength = 10

    /// Suggests a language once the text is long enough, clears the suggestion when the text
    /// gets shorter again, and writes only a changed value.
    private func updateSuggestedLanguage() {
        let trimmed = postText.trimmingCharacters(in: .whitespacesAndNewlines)
        let detected = trimmed.count >= Self.minimumLanguageDetectionLength ? detectLanguage() : nil
        if detected != suggestedLanguage {
            suggestedLanguage = detected
        }
    }
    
    func detectLanguage() -> LanguageCodeContainer? {
        guard !postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(postText)
        
        if let dominantLanguage = recognizer.dominantLanguage {
            let localeLanguage = localeLanguage(from: dominantLanguage)
            return LanguageCodeContainer(languageCode: localeLanguage.languageCode?.identifier ?? "en")
        }
        
        return nil
    }
    
    @MainActor
    func loadUserLanguagePreference() async {
        logger.debug("PostComposerTextProcessing: Loading user language preference")
        
        // Try to load user's saved default language preference
        if let savedLanguageCode = UserDefaults.standard.string(forKey: "defaultComposerLanguage") {
            logger.info("PostComposerTextProcessing: Using saved default language: \(savedLanguageCode)")
            selectedLanguages = [LanguageCodeContainer(languageCode: savedLanguageCode)]
        } else if let settingsLanguage = Self.explicitPrimaryLanguage(appState.appSettings.primaryLanguage) {
            // No composer pick yet - use the primary language chosen in Settings > Language
            logger.info("PostComposerTextProcessing: No saved composer pick, using primary language from settings: \(settingsLanguage)")
            selectedLanguages = [LanguageCodeContainer(languageCode: settingsLanguage)]
        } else {
            // Neither a composer pick nor a Settings choice - post in the device language
            let deviceLanguage = Locale.current.language.languageCode?.identifier ?? "en"
            logger.info("PostComposerTextProcessing: No saved preference, using device language: \(deviceLanguage)")
            selectedLanguages = [LanguageCodeContainer(languageCode: deviceLanguage)]
        }
    }
    
    /// The Settings primary language as a language code, or nil when it is empty, "system",
    /// or the stored default ("en"). The default cannot be told apart from a real choice, so it
    /// defers to the device language instead of tagging every unset account's posts as English.
    private static func explicitPrimaryLanguage(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        guard !trimmed.isEmpty, lowered != "system", lowered != "en" else { return nil }
        return trimmed
    }

    /// Call this when user manually changes language to persist their preference
    func saveDefaultLanguagePreference() {
        guard let firstLanguage = selectedLanguages.first else { return }
        let languageCode = firstLanguage.lang.languageCode?.identifier ?? firstLanguage.lang.minimalIdentifier
        logger.info("PostComposerTextProcessing: Saving new default language preference: \(languageCode)")
        UserDefaults.standard.set(languageCode, forKey: "defaultComposerLanguage")
    }
    
    // MARK: - URL Handling

    /// Returns `true` when `urlString` is eligible for link-card preview fetching.
    ///
    /// Encrypted MLS invite links and non-HTTP(S) URLs are never eligible.
    nonisolated static func isEligibleForURLCard(_ urlString: String) -> Bool {
        URLCardService.makeExtractRequestURL(for: urlString) != nil
    }

    /// Returns the first detected URL that is eligible for link-card embedding.
    nonisolated static func firstEligibleEmbedURL(from urls: [String]) -> String? {
        urls.first { isEligibleForURLCard($0) }
    }

    /// Strips any `#fragment` from a URL string so secret payloads are never written to logs.
    nonisolated static func redactedURLForLogging(_ urlString: String) -> String {
        if var components = URLComponents(string: urlString) {
            guard components.fragment != nil else { return urlString }
            components.fragment = nil
            if let stripped = components.string {
                return stripped
            }
        }
        if let hashIndex = urlString.firstIndex(of: "#") {
            return String(urlString[..<hashIndex])
        }
        return urlString
    }

  var previewLinks: [String] {
    let links = manualLinkFacets
    let text = bluemoji.textForAutomaticFacets(postText, excluding: links)
    return PostParser.parsePostContent(text, addedLinks: links, resolvedProfiles: [:]).urls
  }

  func dismissPreviews(for addresses: [String]) {
    let urls = previewLinks
    currentThreadEntry.dismissedPreviewURLs.formUnion(addresses)
    if let selectedEmbedURL, addresses.contains(selectedEmbedURL) {
      self.selectedEmbedURL = nil
    }
    // Cancel pending selection and consider the next link using the same rules as typing.
    handleDetectedURLsOptimized(urls)
    updateCurrentThreadEntry()
    saveDraftIfNeeded()
  }
    
    private func handleDetectedURLsOptimized(_ urls: [String]) {
        logger.trace("RT: handleDetectedURLsOptimized count=\(urls.count)")

        // Track which URLs were removed (for manual deletion detection)
        let previousURLs = Set(detectedURLs)
        let currentURLs = Set(urls)
        let removedURLs = previousURLs.subtracting(currentURLs).subtracting(urlsKeptForEmbed)
    if !currentThreadEntry.dismissedPreviewURLs.isSubset(of: currentURLs) {
      currentThreadEntry.dismissedPreviewURLs.formIntersection(currentURLs)
    }

        // Update detected URLs immediately
        detectedURLs = urls

        if !removedURLs.isEmpty {
            // Reset typing attributes to prevent blue text inheritance
            resetTypingAttributes()
        }

        // Debounced URL embed selection to prevent premature link card generation
        // Cancel any pending URL selection task
        urlEmbedSelectionTask?.cancel()
    urlCardDebounceTask?.cancel()
    // A sticker owns this post's one embed. Leave pasted URLs as rich text.
    guard !isEditingPollPost, bluemoji.sticker == nil else { return }
    let entryID = currentThreadEntry.id
        
    let dismissed = currentThreadEntry.dismissedPreviewURLs
    let firstEligibleURL = Self.firstEligibleEmbedURL(from: urls.filter { !dismissed.contains($0) })

        // Set the first eligible URL as the selected embed URL if none is set
        // Use debouncing to allow user to finish typing (e.g., "google.com" not "google.co")
        if selectedEmbedURL == nil, let firstURL = firstEligibleURL {
            urlEmbedSelectionTask = Task { @MainActor in
                // Wait 750ms to allow user to finish typing
                try? await Task.sleep(for: .milliseconds(750))
                
                // Check if task was cancelled or URL is no longer valid
                guard !Task.isCancelled, 
          !isEditingPollPost, bluemoji.sticker == nil, currentThreadEntry.id == entryID,
          detectedURLs.contains(firstURL), !currentThreadEntry.dismissedPreviewURLs.contains(firstURL),
                      Self.isEligibleForURLCard(firstURL),
                      selectedEmbedURL == nil else {
                    return
                }
                
                selectedEmbedURL = firstURL
                logger.debug("RT: Set first URL as selected embed after debounce: \(Self.redactedURLForLogging(firstURL))")
            }
        }

        // If the selected embed URL is no longer in the detected URLs,
        // only clear it if it's not in the kept-for-embed set
        if let selectedURL = selectedEmbedURL, !urls.contains(selectedURL) {
            if !urlsKeptForEmbed.contains(selectedURL) {
                // URL was manually deleted - keep it for embed automatically
                // This makes cards "sticky" - they persist unless explicitly removed via X button
                urlsKeptForEmbed.insert(selectedURL)
                logger.debug("RT: Automatically kept selected embed URL after manual text deletion: \(Self.redactedURLForLogging(selectedURL))")
            } else {
                logger.debug("RT: Kept selected embed URL even though it's not in text (user removed text but kept card)")
            }
        }

        // STICKY CARDS FIX: Keep ALL existing cards regardless of text state
        // Cards are only removed when user explicitly clicks the X button (via removeURLCard)
        // This prevents cards from disappearing when users edit text around the URL
        // The filter is now a no-op since we keep all cards, but we'll keep it for clarity
        let urlsSet = Set(urls)
        // Note: We keep ALL cards now - urlCards.filter would remove them, so we skip filtering
        // Cards are only removed explicitly via removeURLCard() method
        logger.debug("RT: Maintaining \(self.urlCards.count) existing URL cards (sticky behavior)")

    scheduleURLPreview(for: firstEligibleURL, entryID: entryID)
  }

  private func scheduleURLPreview(for firstEligibleURL: String?, entryID: UUID) {
    guard let firstURL = firstEligibleURL, urlCards[firstURL] == nil else { return }
    if let postInfo = Self.blueskyPostAddress(firstURL), canAutoQuote(firstURL, entryID: entryID) {
      Task {
        await convertBskyPostURLToQuote(
          urlString: firstURL, handle: postInfo.handle, rkey: postInfo.rkey, entryID: entryID
        )
      }
      return
    }

    // A hidden card still belongs to the post. A second link in the text need not
    // trigger another preview request unless the user removes the current one.
    guard selectedEmbedURL == nil || selectedEmbedURL == firstURL else { return }
    urlCardDebounceTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(500))
      guard let self, !Task.isCancelled, self.currentThreadEntry.id == entryID,
        !self.currentThreadEntry.dismissedPreviewURLs.contains(firstURL),
        self.bluemoji.sticker == nil, self.selectedEmbedURL == nil || self.selectedEmbedURL == firstURL
      else { return }
      self.startURLCardLoad(for: firstURL)
    }
  }

  // MARK: - Bluesky Post URL → Quote Post

  /// Sharing parameters and fragments belong to the link in the text, never to the record key.
  nonisolated static func blueskyPostAddress(_ address: String) -> (handle: String, rkey: String)? {
    guard let components = URLComponents(string: address),
      components.scheme?.lowercased() == "https", components.host?.lowercased() == "bsky.app",
      components.user == nil, components.password == nil, components.port == nil
    else { return nil }
    let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
    guard path.count >= 5, path[1] == "profile", path[3] == "post",
      let handle = path[2].removingPercentEncoding, let rkey = path[4].removingPercentEncoding,
      !handle.isEmpty, !rkey.isEmpty, !handle.contains("/"), !rkey.contains("/")
    else { return nil }
    return (handle, rkey)
  }
    
  /// A saved reference owns the quote even while its preview is loading or unavailable.
  func canAutoQuote(_ urlString: String, entryID: UUID) -> Bool {
    !isEditingPollPost && bluemoji.sticker == nil && quotedPost == nil
      && currentThreadEntry.id == entryID && currentThreadEntry.draftQuotedPostURI == nil
      && detectedURLs.contains(urlString) && !currentThreadEntry.dismissedPreviewURLs.contains(urlString)
      && ComposerLinkEdit.addressRange(
        urlString, in: postText, bluemoji: bluemoji, links: manualLinkFacets
      ) != nil
  }

  /// Fetch a bsky.app post URL and set it as a quote post.
  private func convertBskyPostURLToQuote(
    urlString: String, handle: String, rkey: String, entryID: UUID
  ) async {
    func canUpdate() -> Bool {
      !Task.isCancelled && canAutoQuote(urlString, entryID: entryID)
    }
    guard let client = appState.atProtoClient, canUpdate() else { return }

    do {
      let did: String
      if handle.hasPrefix("did:") {
        did = handle
      } else {
        did = try await client.resolveHandleToDID(handle: handle)
      }
      guard canUpdate() else { return }
      let atURI = try ATProtocolURI(uriString: "at://\(did)/app.bsky.feed.post/\(rkey)")
      let params = AppBskyFeedGetPosts.Parameters(uris: [atURI])
      let (responseCode, response) = try await client.app.bsky.feed.getPosts(input: params)
      guard canUpdate() else { return }
      guard (200..<300).contains(responseCode),
        let post = response?.posts.first(where: { $0.uri.uriString() == atURI.uriString() })
      else {
        await loadURLCard(for: urlString)
        return
      }

      quotedPost = post
      urlEmbedSelectionTask?.cancel()
      if selectedEmbedURL == urlString { selectedEmbedURL = nil }
      urlsKeptForEmbed.remove(urlString)
    } catch {
      // Only fall back to a preview on the entry that requested this link.
      guard canUpdate() else { return }
      await loadURLCard(for: urlString)
    }
  }
    
  /// A scan may reuse a request for the same address in the same post.
  /// Another entry must fetch its own card if the author switches mid-request.
  private func startURLCardLoad(for urlString: String) {
    let request = PreviewRequest(entryID: currentThreadEntry.id, url: urlString)
    guard Self.isEligibleForURLCard(urlString), urlCards[urlString] == nil,
      urlCardLoadsInFlight.insert(request).inserted
    else { return }
    Task { [weak self] in
      defer { self?.urlCardLoadsInFlight.remove(request) }
      guard self?.currentThreadEntry.id == request.entryID else { return }
      await self?.loadURLCard(for: urlString)
    }
  }
    
    @MainActor
    func loadURLCard(for urlString: String) async {
    guard !isEditingPollPost, bluemoji.sticker == nil,
      !currentThreadEntry.dismissedPreviewURLs.contains(urlString)
    else { return }
    let entryID = currentThreadEntry.id
        guard Self.isEligibleForURLCard(urlString),
              URL(string: urlString) != nil,
              appState.atProtoClient != nil else { return }
        
        isLoadingURLCard = true
    defer { isLoadingURLCard = false }

    do {
            var cardResponse = try await URLCardService.fetchURLCard(for: urlString)
            cardResponse.sourceURL = urlString
      guard !isEditingPollPost, bluemoji.sticker == nil, currentThreadEntry.id == entryID,
        !currentThreadEntry.dismissedPreviewURLs.contains(urlString)
      else { return }
            urlCards[urlString] = cardResponse
            // Start the thumbnail upload now if this card is already the embed (P176).
            preUploadThumbnails()
        } catch {
            logger.error("Failed to load URL card for \(Self.redactedURLForLogging(urlString)): \(error)")
        }
    }
    
    // MARK: - Mention Suggestions
    
    @MainActor
    private func updateMentionSuggestions() async {
        // Cancel any in-flight search to avoid stale results after selection
        mentionSearchTask?.cancel()
        logger.trace("PostComposerTextProcessing: Cancelled previous mention search task")

        // Extract current mention being typed
        guard let currentMention = getCurrentTypingMention() else {
            logger.trace("PostComposerTextProcessing: No current mention being typed")
            mentionSuggestions = []
            mentionSearchTask = nil
            return
        }

        logger.trace("PostComposerTextProcessing: Detected mention query: '\(currentMention)'")
        // Kick off a fresh search task
        mentionSearchTask = Task { [weak self] in
            await self?.searchProfiles(query: currentMention)
        }
    }
    
    private func getCurrentTypingMention() -> String? {
        // Use cursor position to detect mention at current typing location.
        // The cursor position is a UTF-16 offset from the text view.
        let nsText = postText as NSString
        guard cursorPosition >= 0, cursorPosition <= nsText.length else { return nil }
        
        let textUpToCursor = nsText.substring(to: cursorPosition)
        
        // Find the last @ symbol before the cursor
        guard let lastAtIndex = textUpToCursor.lastIndex(of: "@") else { return nil }
        
        let atPosition = textUpToCursor.distance(from: textUpToCursor.startIndex, to: lastAtIndex)
        
        // Check if @ is at the beginning or preceded by whitespace
        let isValidMentionStart: Bool
        if atPosition == 0 {
            isValidMentionStart = true
        } else {
            let characterBeforeAt = textUpToCursor[textUpToCursor.index(textUpToCursor.startIndex, offsetBy: atPosition - 1)]
            isValidMentionStart = characterBeforeAt.isWhitespace
        }
        
        guard isValidMentionStart else { return nil }
        
        // Extract text after @ up to cursor
        let mentionStart = textUpToCursor.index(after: lastAtIndex)
        let mentionText = String(textUpToCursor[mentionStart...])
        
        // Check if mention text contains whitespace (which would invalidate the mention)
        guard !mentionText.contains(where: { $0.isWhitespace }) else { return nil }
        
        return mentionText
    }
    
    @MainActor
    private func searchProfiles(query: String) async {
        guard !query.isEmpty,
              let client = appState.atProtoClient else {
            logger.trace("PostComposerTextProcessing: searchProfiles - empty query or no client")
            mentionSuggestions = []
            return
        }
        
        logger.info("PostComposerTextProcessing: Searching profiles for query: '\(query)'")
        do {
            let params = AppBskyActorSearchActorsTypeahead.Parameters(q: query, limit: 5)
            let (responseCode, searchResponse) = try await client.app.bsky.actor.searchActorsTypeahead(input: params)
            
            if responseCode >= 200 && responseCode < 300, let response = searchResponse {
                logger.info("PostComposerTextProcessing: Profile search successful - found \(response.actors.count) actors")
                // Convert ProfileView to ProfileViewBasic
                mentionSuggestions = response.actors.compactMap { profileView in
                    AppBskyActorDefs.ProfileViewBasic(
                        did: profileView.did,
                        handle: profileView.handle,
                        displayName: profileView.displayName,
                        pronouns: profileView.pronouns, avatar: profileView.avatar,
                        associated: profileView.associated,
                        viewer: profileView.viewer,
                        labels: profileView.labels,
                        createdAt: profileView.createdAt,
                        verification: profileView.verification,
                        status: profileView.status,
                        debug: nil

                    )
                }
                logger.debug("PostComposerTextProcessing: Converted to \(self.mentionSuggestions.count) ProfileViewBasic")
            } else {
                logger.warning("PostComposerTextProcessing: Profile search failed - response code: \(responseCode)")
                mentionSuggestions = []
            }
        } catch {
            logger.error("PostComposerTextProcessing: Failed to search profiles - error: \(error.localizedDescription)")
            mentionSuggestions = []
        }
    }
    
    func selectMentionSuggestion(_ profile: AppBskyActorDefs.ProfileViewBasic) -> Int {
        #if os(iOS)
        // If we have direct access to the UITextView, update it in-place to avoid keyboard disruption
        if let textView = activeRichTextView {
            return insertMentionDirectly(profile, in: textView)
        }
        #endif
        
        // Fallback to standard text update
        return insertMentionViaTextUpdate(profile)
    }
    
    #if os(iOS)
    private func insertMentionDirectly(_ profile: AppBskyActorDefs.ProfileViewBasic, in textView: UITextView) -> Int {
        // Get current selection
        let currentRange = textView.selectedRange
        let nsText = (textView.text ?? "") as NSString
        guard currentRange.location <= nsText.length else { return currentRange.location }
        
        // Find the @ symbol before cursor (all offsets are UTF-16, matching NSRange)
        let atRange = nsText.range(of: "@", options: .backwards, range: NSRange(location: 0, length: currentRange.location))
        guard atRange.location != NSNotFound else {
            return currentRange.location
        }
        
        let atPosition = atRange.location
        let mentionText = "@\(profile.handle.description) "
        let mentionLength = (mentionText as NSString).length
        
        // Calculate ranges
        let replaceRange = NSRange(location: atPosition, length: currentRange.location - atPosition)
        let cursorPosition = atPosition + mentionLength
        
        // Store resolved profile for facet generation
        resolvedProfiles[profile.handle.description] = profile
        
        // Clear suggestions immediately
        mentionSuggestions = []
        
        // Update the text view directly
        isUpdatingText = true
        
        // Create attributed string for the mention
        let mentionAttributedText = NSMutableAttributedString(string: mentionText)
        let font = textView.font ?? UIFont.preferredFont(forTextStyle: UIFont.TextStyle.body)
        mentionAttributedText.addAttributes([
            .font: font,
            .foregroundColor: UIColor.label
        ], range: NSRange(location: 0, length: mentionLength))
        
        // Replace the range in the text view
        textView.textStorage.replaceCharacters(in: replaceRange, with: mentionAttributedText)
        
        // Update cursor position
        textView.selectedRange = NSRange(location: cursorPosition, length: 0)
        
        // Reset typing attributes to prevent inheriting any unwanted attributes
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: UIColor.label
        ]
        
        // Sync back to view model
        let newText = textView.text ?? ""
        postText = newText
        richAttributedText = textView.attributedText
      updateManualLinkFacets(from: RichTextFacetUtils.linkFacets(in: textView.attributedText))

        // Update content to regenerate facets (with isUpdatingText flag preventing loops)
        updatePostContent()
        
        isUpdatingText = false
        
        return cursorPosition
    }
    #endif
    
    private func insertMentionViaTextUpdate(_ profile: AppBskyActorDefs.ProfileViewBasic) -> Int {
        // Replace the partial mention that ends at the cursor, keeping any text after it.
        let nsText = postText as NSString
        let cursor = min(max(self.cursorPosition, 0), nsText.length)
        let atRange = nsText.range(of: "@", options: .backwards, range: NSRange(location: 0, length: cursor))
        guard atRange.location != NSNotFound else { return cursor }

        let beforeMention = nsText.substring(to: atRange.location)
        let afterMention = nsText.substring(from: cursor)
        
        let mentionText = "@\(profile.handle.description) "
        let newText = beforeMention + mentionText + afterMention
        
        // Calculate cursor position: right after the inserted mention (including the space)
        let cursorPosition = (beforeMention as NSString).length + (mentionText as NSString).length
        
        // Store resolved profile for facet generation
        resolvedProfiles[profile.handle.description] = profile
        
        // Clear suggestions immediately
        mentionSuggestions = []
        
        // Update text with loop prevention flag set
        isUpdatingText = true
        postText = newText
        
        // Update content to regenerate facets
        updatePostContent()
        
        isUpdatingText = false
        
        // Return the cursor position so the caller can set it
        return cursorPosition
    }
    
    // MARK: - iOS 26+ Enhanced Mention and Link Support using Petrel infrastructure
    
    @available(iOS 26.0, macOS 15.0, *)
    func insertMentionWithAttributedString(_ profile: AppBskyActorDefs.ProfileViewBasic, at range: Range<AttributedString.Index>) {
        // Create mention text with Petrel's rich text attributes
        let mentionText = "@\(profile.handle.description)"
        var mentionAttributedString = AttributedString(mentionText)
        
        // Apply styling and link using Petrel's RichText system
        mentionAttributedString.foregroundColor = .accentColor
        let encodedDID = profile.did.didString().addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? profile.did.didString()
        let mentionURL = URL(string: "mention://\(encodedDID)")!
        mentionAttributedString.link = mentionURL
        mentionAttributedString.richText.mentionLink = profile.did.didString()
        
        // Replace the range with the mention
        attributedPostText.replaceSubrange(range, with: mentionAttributedString)
        
        // Update plain text and legacy NSAttributedString
        postText = String(attributedPostText.characters)
        richAttributedText = NSAttributedString(attributedPostText)
        
        // Store resolved profile
        resolvedProfiles[profile.handle.description] = profile
        
        // Clear mention suggestions
        mentionSuggestions = []
        
        // Trigger content update to generate proper facets
        updatePostContent()
    }
    
    @available(iOS 26.0, macOS 15.0, *)
    func insertLinkWithAttributedString(url: URL, displayText: String? = nil, at range: Range<AttributedString.Index>) {
        logger.debug("RT: insertLinkWithAttributedString url=\(Self.redactedURLForLogging(url.absoluteString)) displayText='\(displayText ?? "nil")' range=\(range)")
        
        // Use provided display text when present. If inserting at the caret with no
        // selection, avoid appending the full URL into the user's text which feels
        // noisy. Prefer a compact display derived from the URL (domain + path)
        // while keeping the facet/target URL intact.
        let linkText: String
        if let display = displayText, !display.isEmpty {
            linkText = display
        } else if range.isEmpty {
            // Compact display for caret insertion – keep facets via .link attribute
            linkText = shortenURLForDisplay(url)
        } else {
            // When replacing an existing selection, use the selected text as display
            let selectedText = String(attributedPostText[range].characters)
            linkText = selectedText.isEmpty ? shortenURLForDisplay(url) : selectedText
        }
        
        // Create link AttributedString and insert
        var linkAttributedString = AttributedString(linkText)
        linkAttributedString.link = url
        linkAttributedString.foregroundColor = .accentColor
        linkAttributedString.underlineStyle = .single
        
        // Replace the range with the link
        attributedPostText.replaceSubrange(range, with: linkAttributedString)
        
        // Update plain text and legacy NSAttributedString
        postText = String(attributedPostText.characters)
        richAttributedText = NSAttributedString(attributedPostText)
        
        let counts = summarizeNS(richAttributedText)
        logger.debug("RT: insertLink success url=\(Self.redactedURLForLogging(url.absoluteString)) text='\(linkText)' runs=\(counts.runs) linkRuns=\(counts.linkRuns)")
        
        // Generate facets from the AttributedString so links survive even when the
        // displayed text is a shortened form that NSDataDetector might not match.
        do {
            if let facets = try attributedPostText.toFacets() {
                updateWithExistingFacets(facets)
            } else {
                updatePostContent()
            }
        } catch {
            logger.error("RT: Failed to extract facets after link insertion: \(error)")
            updatePostContent()
        }
    }
}

// Debug helper for attributed string summary (NSAttributedString)
private func summarizeNS(_ ns: NSAttributedString) -> (runs: Int, linkRuns: Int) {
    var runs = 0
    var linkRuns = 0
    ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attrs, _, _ in
        runs += 1
        if attrs[.link] != nil { linkRuns += 1 }
    }
    return (runs, linkRuns)
}
