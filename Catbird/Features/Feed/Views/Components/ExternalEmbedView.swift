import SwiftUI
import NukeUI
import Petrel
import WebKit
import os.log

/// Bounded success-only cache for validated derived MP4 URLs.
private final class DerivedMP4ValidationCache: @unchecked Sendable {
    static let shared = DerivedMP4ValidationCache()
    private let cache = NSCache<NSURL, NSNumber>()

    private init() {
        cache.countLimit = 256
    }

    func isValidated(_ url: URL) -> Bool {
        cache.object(forKey: url as NSURL) != nil
    }

    func setValidated(_ url: URL) {
        cache.setObject(NSNumber(value: true), forKey: url as NSURL)
    }
}

struct ExternalEmbedView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
    let external: AppBskyEmbedExternal.ViewExternal
    let shouldBlur: Bool
    let postID: String
    let enclosingAuthorDID: String?
    let presentationMode: TilePresentationMode
    @State private var isBlurred: Bool
    @State private var userTappedToShowEmbed = false
    @State private var showingConsentDialog = false
    @State private var pendingConsentProvider: ExternalMediaProvider?
    @State private var consentSaveFailed = false
    @Environment(\.appSettings) private var appSettings
    @Environment(AppState.self) private var appState
    @Environment(\.containerViewportSize) private var containerViewportSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.invalidateFeedRowHeight) private var invalidateFeedRowHeight
    @Environment(\.embedCornerRadius) private var embedCornerRadius
  @Environment(\.requestedExternalMedia) private var requestedExternalMedia
  @Environment(\.catbirdTheme) private var theme
    @State private var hostingWindowSize = CGSize.zero

    private var thumbnailRadius: Radius {
        ConcentricCornerRadius.inner(
            outer: embedCornerRadius,
            inset: ConcentricCornerRadius.externalCardPadding
        )
    }

    private var authorityPillRadius: Radius {
        ConcentricCornerRadius.inner(
            outer: thumbnailRadius,
            inset: ConcentricCornerRadius.mediaOverlayInset
        )
    }
    @State private var videoModel: VideoModel?
    @State private var gifError: String?
    @State private var isLoadingGif: Bool = false
    @State private var gifAspectRatio: CGFloat = 1.0
    /// URL for a Klipy GIF that has no derivable MP4 (e.g. legacy posts whose
    /// embed URI is a .gif). Rendered inline as a static image so it doesn't
    /// fall back to the link card.
    @State private var inlineImageURL: URL?
    @State private var retryAttempt: Int = 0

  // periphery:ignore - compared as a whole through Hashable
    private struct ValidationIdentity: Hashable {
        let url: URL?
        let isAllowed: Bool
        let isStandardSite: Bool
        let isTile: Bool
        let attempt: Int
    }

  // periphery:ignore - compared as a whole through Hashable
    private struct ExternalModerationIdentity: Hashable {
        let uri: URI
        let labels: [ComAtprotoLabelDefs.Label]
        let account: String?
    }
    
    private static let logger = Logger(subsystem: "blue.catbird", category: "ExternalEmbedView")

    /// Whether external media consent is explicitly allowed for this GIF provider
    private var isGifProviderAllowed: Bool {
        guard isGifURL, let provider = detectedProvider else { return false }
        return appSettings.externalMediaConsent(for: provider) == .allow
    }


    private func provider(for url: URL) -> ExternalMediaProvider? {
        if let detectedProvider { return detectedProvider }
    return ExternalMediaSite.provider(for: url)
    }

    private let destinationURL: URL?
    private let detectedProvider: ExternalMediaProvider?
    private let isGifURL: Bool
    private let standardSiteCard: StandardSiteCard?
    private let tileReference: TileReference?

    init(
        external: AppBskyEmbedExternal.ViewExternal,
        shouldBlur: Bool,
        postID: String,
        enclosingAuthorDID: String? = nil,
        presentationMode: TilePresentationMode = .inlineWithSheetExpand
    ) {
        self.external = external
        self.shouldBlur = shouldBlur
        self.postID = postID
        self.enclosingAuthorDID = enclosingAuthorDID
        self.presentationMode = presentationMode
        self._isBlurred = State(initialValue: shouldBlur)

        let url = external.uri.url ?? URL(string: external.uri.uriString())
        self.destinationURL = url
        if let url {
      let isGif = ExternalMediaSite.isGifHost(url)
            self.isGifURL = isGif
      self.detectedProvider = ExternalMediaSite.provider(for: url)
            if isGif {
                self._gifAspectRatio = State(initialValue: ExternalGif.aspectRatioHint(in: url) ?? 1.0)
            } else {
                self._gifAspectRatio = State(initialValue: 1.0)
            }
        } else {
            self.isGifURL = false
            self.detectedProvider = nil
            self._gifAspectRatio = State(initialValue: 1.0)
        }
        self.standardSiteCard = StandardSiteCard(external)
        self.tileReference = TileReference.detect(external: external)
    }
    private var mediaMaximumHeight: CGFloat {
        #if os(iOS)
      let viewportHeight = containerViewportSize?.height ?? hostingWindowSize.height
        return ContainerLayoutMetrics.externalMediaHeight(viewportHeight: viewportHeight)
        #else
        return min(PlatformScreenInfo.height * 0.6, 500)
        #endif
    }

    @ViewBuilder
    private var viewportReader: some View {
        #if os(iOS)
        if containerViewportSize == nil {
            WindowViewportReader { hostingWindowSize = $0 }
        }
        #endif
    }

    var body: some View {
        ExternalEmbedLabelGate(labels: external.labels) {
            if shouldShowExternalEmbed(for: external.uri) {
                VStack(alignment: .leading, spacing: 0) {
                    content.frame(maxWidth: .infinity)
                }
                .environment(
                    \.openURL,
                     OpenURLAction { url in
                         let result = sceneContext.urlHandler.handle(url)
                         return result
                     })
                .task(id: ValidationIdentity(url: destinationURL, isAllowed: isGifProviderAllowed,
                                            isStandardSite: standardSiteCard != nil,
                                            isTile: tileReference != nil, attempt: retryAttempt)) {
                    if standardSiteCard == nil && tileReference == nil { await setupVideo() }
                }
                // Fixed sizing to prevent layout jumps
                .fixedSize(horizontal: false, vertical: true)
            } else {
                blockedExternalMediaView
            }
        }
    .onAppear {
      guard let url = destinationURL, let requestedExternalMedia,
        requestedExternalMedia.consume(url: url, authorDID: enclosingAuthorDID)
      else { return }
      handleCardTap(embedType: ExternalMediaType.detect(from: url))
    }
        .onChange(of: ExternalModerationIdentity(uri: external.uri, labels: external.labels ?? [], account: appState.userDID)) { _, _ in
            isBlurred = shouldBlur
            userTappedToShowEmbed = false
            showingConsentDialog = false
            pendingConsentProvider = nil
            consentSaveFailed = false
            videoModel = nil
            gifError = nil
            isLoadingGif = false
            inlineImageURL = nil
            retryAttempt = 0
            if isGifURL, let url = destinationURL {
                gifAspectRatio = ExternalGif.aspectRatioHint(in: url) ?? 1.0
            } else {
                gifAspectRatio = 1.0
            }
        }
        .background(viewportReader)
        .deferredPresentations(when: showingConsentDialog || consentSaveFailed) { anchor in
            anchor
                .confirmationDialog(
                    "Enable \(pendingConsentProvider?.displayName ?? String(localized: "External Media", comment: "Fallback provider name in external media permission dialog"))?",
                    isPresented: $showingConsentDialog,
                    titleVisibility: .visible,
                    presenting: pendingConsentProvider
                ) { provider in
                    Button("Allow \(provider.displayName)") {
                        guard appState.appSettings.applyExternalMediaConsent(.allow, providers: [provider]) else {
                            consentSaveFailed = true
                            return
                        }
            withoutRevealAnimation {
                            userTappedToShowEmbed = true
                            retryAttempt += 1
                        }
                        invalidateFeedRowHeight?()
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { provider in
                    Text("Playing embeds connects directly to third-party servers and may share your IP address or tracking data with \(provider.displayName).")
                }
                .alert("Permission Wasn’t Saved", isPresented: $consentSaveFailed) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("The player remains blocked. Open External Media Permissions in Settings to retry saving this choice.")
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let card = standardSiteCard {
            StandardSiteEmbedView(card: card)
        } else if let tileReference {
            TileEmbedView(
                reference: tileReference,
                postID: postID,
                enclosingAuthorDID: enclosingAuthorDID,
                presentationMode: presentationMode
            )
        } else if let videoModel = videoModel {
            videoPlayerContent(videoModel: videoModel)
        } else if let gifError = gifError {
            gifErrorContent(error: gifError)
        } else if let inlineImageURL = inlineImageURL {
            inlineImageContent(url: inlineImageURL)
        } else if isGifProviderAllowed && (isLoadingGif || isGifURL) {
            // `isGifURL` (unlike `isLoadingGif`) is available on the very first
            // render, before `onAppear`/`setupVideoIfNeeded` ever runs — this is
            // what actually prevents the small link-card from ever appearing for a
            // GIF embed, instead of it flashing in and then snapping to this taller
            // placeholder one frame later.
            gifLoadingPlaceholder
        } else if let url = destinationURL,
                  appSettings.useWebViewEmbeds,
                  userTappedToShowEmbed,
                  let embedType = ExternalMediaType.detect(from: url),
                  shouldShowWebViewEmbed(for: embedType) {
            webViewEmbedContent(url: url, embedType: embedType)
        } else {
            linkCardContent()
        }
    }

    @ViewBuilder
    private func inlineImageContent(url: URL) -> some View {
        LazyImage(url: url) { state in
            if let image = state.image {
                image
                    .resizable()
                    .scaledToFit()
            } else {
                Rectangle()
          .fill(theme.surface(.card))
            }
        }
        .aspectRatio(gifAspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: mediaMaximumHeight)
        .overlay(alignment: .bottomTrailing) {
            MediaBadgeLabel(
                text: String(localized: "GIF", comment: "Short badge indicating animated GIF media"),
                isLarge: appState.appSettings.largerAltTextBadges
            )
                .padding(Space.sm)
                .allowsHitTesting(false)
                .accessibilityLabel("Animated GIF")
        }
        .catbirdClip(embedCornerRadius)
    }

    /// Placeholder shown while a GIF is being validated, using the thumbnail to prevent a flash to the link card
    @ViewBuilder
    private var gifLoadingPlaceholder: some View {
        ZStack {
            if let thumbURL = external.thumb?.url {
                LazyImage(url: thumbURL) { state in
                    if let image = state.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
              .fill(theme.surface(.card))
                    }
                }
            } else {
                Rectangle()
          .fill(theme.surface(.card))
            }

            ProgressView()
        }
        .aspectRatio(gifAspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: mediaMaximumHeight)
        .catbirdClip(embedCornerRadius)
    }
    
    @ViewBuilder
    private func videoPlayerContent(videoModel: VideoModel) -> some View {
        // The enclosing media gate conceals this player; nothing blurs here.
        ModernVideoPlayerView(
            model: videoModel,
            postID: postID
        )
        .aspectRatio(videoModel.aspectRatio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: mediaMaximumHeight)
        .catbirdClip(embedCornerRadius)
    }
    
  @ViewBuilder
  private func webViewEmbedContent(url: URL, embedType: ExternalMediaType) -> some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        HStack(spacing: Space.xs) {
          Image(systemName: "play.circle.fill")
            .foregroundStyle(theme.accentChrome)
            .appFont(AppTextRole.subheadline)
          Text(external.title.isEmpty ? embedType.siteName : external.title)
            .appFont(AppTextRole.footnote.weight(.medium))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        HStack(spacing: Space.xs) {
          Button("Open") {
            _ = sceneContext.urlHandler.handle(url)
          }
          .buttonStyle(.catbird(.muted, size: .sm))
          .frame(minHeight: ControlHeight.minHitTarget)
          .accessibilityLabel("Open \(embedType.siteName) in browser")

          Button("Collapse") {
            withoutRevealAnimation {
              userTappedToShowEmbed = false
            }
            invalidateFeedRowHeight?()
          }
          .buttonStyle(.catbird(.outline, size: .sm))
          .frame(minHeight: ControlHeight.minHitTarget)
          .accessibilityIdentifier("externalEmbed.hide")
          .accessibilityLabel("Collapse \(embedType.siteName) player")
        }
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .catbirdGlass(.regular, in: embedCornerRadius.shape)

      EmbeddedMediaWebView(url: url, embedType: embedType, shouldBlur: shouldBlur)
        .catbirdClip(embedCornerRadius)
    }
    .catbirdTransition(.opacity.combined(with: .move(edge: .top)))
  }

    @ViewBuilder
    private func linkCardContent() -> some View {
        let detectedEmbedType: ExternalMediaType? = {
            if let url = destinationURL {
                return ExternalMediaType.detect(from: url)
            }
            return nil
        }()
    let isPlayableCard =
      appSettings.useWebViewEmbeds
      && detectedEmbedType.map { shouldShowWebViewEmbed(for: $0) } == true

        // The enclosing media gate conceals this card; no shouldBlur checks here.
        VStack(alignment: .leading, spacing: Space.xs) {
      thumbnailImageContent(isPlayable: isPlayableCard)
            linkDetails
        }
        .padding(ConcentricCornerRadius.externalCardPadding)
        .feedEmbedCardStyle(contentInset: ConcentricCornerRadius.externalCardPadding)
        .contentShape(Rectangle())
        .linkCardInteractions(
            url: destinationURL,
            browser: linkCardBrowser,
            onTap: { handleCardTap(embedType: detectedEmbedType) },
            open: { url in openLinkFromMenu(url) }
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("externalEmbed.linkCard")
        .accessibilityAction {
            handleCardTap(embedType: detectedEmbedType)
        }
    }

    /// Where the link card's long-press preview comes from, following "Open Links in Catbird".
    private var linkCardBrowser: LinkCardBrowser {
        #if os(iOS)
        LinkCardBrowser(opensInAppBrowser: appSettings.useInAppBrowser, previews: sceneContext.urlHandler)
        #else
        LinkCardBrowser(opensInAppBrowser: appSettings.useInAppBrowser)
        #endif
    }

    /// Opens the card's link from its menu: in Catbird, on its native screen, or in the
    /// default browser when the in-app browser is off.
    private func openLinkFromMenu(_ url: URL) {
        switch sceneContext.urlHandler.outcome(for: url) {
        case .openInSystem: PlatformApplication.open(url)
        case .handled, .discarded: break
        }
    }
    
  @ViewBuilder
  private func thumbnailImageContent(isPlayable: Bool) -> some View {
    if let thumbURL = external.thumb?.url {
      thumbnailMediaFrame(thumbURL: thumbURL, isPlayable: isPlayable)
    } else {
      nonImageLinkHeader(isPlayable: isPlayable)
    }
  }

  private func thumbnailMediaFrame(thumbURL: URL, isPlayable: Bool) -> some View {
    let request = ImageRequestFactory.image(
      thumbURL,
      pointSize: CGSize(width: 400, height: 210),
      scale: displayScale,
      contentMode: .aspectFill
    )
    return ZStack(alignment: .bottomLeading) {
      thumbnailRadius.shape
        .fill(theme.surface(.card))
        .aspectRatio(1.91 / 1, contentMode: .fit)
        .overlay {
          if let request, let cached = ImageLoadingManager.cachedImage(for: request) {
            Image(platformImage: cached)
              .resizable()
              .scaledToFill()
              .frame(maxWidth: .infinity)
              .clipped()
          } else {
            LazyImage(request: request) { state in
              if let image = state.image {
                image
                  .resizable()
                  .scaledToFill()
                  .frame(maxWidth: .infinity)
                  .clipped()
              }
            }
            .pipeline(ImageLoadingManager.shared.pipeline)
          }
        }
        .overlay {
          if isPlayable {
            thumbnailPlayBadge
          }
        }
        .clipped()
        .catbirdClip(thumbnailRadius)

      Text(external.uri.authority)
        .appFont(AppTextRole.caption)
        .lineLimit(1)
        .foregroundStyle(theme.text(.primary))
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .catbirdGlass(.regular, in: authorityPillRadius.shape)
        .padding(ConcentricCornerRadius.mediaOverlayInset)
    }
    .frame(maxWidth: .infinity)
  }

  private var thumbnailPlayBadge: some View {
    Image(systemName: "play.fill")
      .appFont(AppTextRole.title3)
      .foregroundStyle(theme.text(.primary))
      .frame(width: ControlHeight.lg, height: ControlHeight.lg)
      .catbirdGlass(.regular, in: Circle(), interactive: true)
      .accessibilityHidden(true)
  }

  private func nonImageLinkHeader(isPlayable: Bool) -> some View {
    HStack(alignment: .center, spacing: Space.sm) {
      Image(systemName: isPlayable ? "play.circle.fill" : "arrow.up.right.square")
        .resizable()
        .scaledToFit()
        .foregroundStyle(isPlayable ? theme.accentChrome : theme.text(.secondary))
        .frame(width: Space.xl, height: Space.xl)
      Text(external.uri.authority)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(Space.sm)
  }

    private func setupVideo() async {
        // Reset derived media state so destination changes do not keep or republish stale media
        videoModel = nil
        inlineImageURL = nil
        gifError = nil
        isLoadingGif = false

        guard !Task.isCancelled else { return }

        guard let url = destinationURL else {
            Self.logger.debug("❌ Failed to create URL from external URI: \(external.uri.uriString())")
            return
        }
        
        // Gate all GIF setup, validation, and player branches on `.allow`
        if let provider = provider(for: url) {
            let consent = appSettings.externalMediaConsent(for: provider)
            guard consent == .allow else {
                Self.logger.debug("⏸️ Skipping video setup for \(provider.displayName) - consent is \(consent.rawValue)")
                return
            }
        }
        
        guard !Task.isCancelled else { return }

        guard isGifURL else {
            Self.logger.debug("ℹ️ URL is not a recognized GIF host, treating as regular external link")
            return
        }

        guard let gif = ExternalGif(url: url) else {
            showUnplayableGif(at: url)
            return
        }

        gifAspectRatio = gif.aspectRatio
        guard gif.videoURLIsGuessed else {
            videoModel = makeVideoModel(for: gif)
            return
        }
        isLoadingGif = true
        await validateAndPlay(gif)
    }

    /// Klipy links without a video name still point at an image; the others name nothing to draw.
    private func showUnplayableGif(at url: URL) {
        let host = url.host?.lowercased() ?? ""
        if host.contains("tenor.com") {
            gifError = String(localized: "Failed to parse Tenor GIF URL", comment: "Error when parsing a Tenor GIF link fails")
        } else if host.contains("giphy.com") {
            gifError = String(localized: "Failed to parse Giphy GIF URL", comment: "Error when parsing a Giphy GIF link fails")
        } else {
            gifAspectRatio = ExternalGif.aspectRatioHint(in: url) ?? 1.0
            inlineImageURL = url
        }
    }

    private func makeVideoModel(for gif: ExternalGif) -> VideoModel {
        VideoModel(
            id: gif.videoID(postID: postID),
            url: gif.videoURL,
            type: gif.videoType(uri: external.uri),
            aspectRatio: gif.aspectRatio,
            thumbnailURL: external.thumb?.url
        )
    }

    /// Checks that the guessed video exists, then plays it.
    private func validateAndPlay(_ gif: ExternalGif) async {
        if DerivedMP4ValidationCache.shared.isValidated(gif.videoURL) {
            videoModel = makeVideoModel(for: gif)
            isLoadingGif = false
            return
        }

        do {
            var request = URLRequest(url: gif.videoURL)
            request.httpMethod = "HEAD"
            request.timeoutInterval = 5.0

            let (_, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, let httpResponse = response as? HTTPURLResponse else { return }

            isLoadingGif = false
            if httpResponse.statusCode == 200 {
                DerivedMP4ValidationCache.shared.setValidated(gif.videoURL)
                videoModel = makeVideoModel(for: gif)
            } else {
                Self.logger.debug("❌ GIF video returned status \(httpResponse.statusCode)")
                gifError = String(
                    localized: "MP4 conversion failed (status \(httpResponse.statusCode))",
                    comment: "Error when fetching MP4 stream for GIF returns an HTTP error — variable is HTTP status code"
                )
            }
        } catch {
            guard !Task.isCancelled,
                  !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled
            else { return }
            Self.logger.debug("❌ Failed to check GIF video: \(error)")
            isLoadingGif = false
            gifError = String(localized: "Unable to load MP4 version", comment: "Error when loading the MP4 video version of a GIF fails")
        }
    }
    
    
    @ViewBuilder
    private var linkDetails: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            if !external.title.isEmpty {
                Text(external.title)
                    .appFont(AppTextRole.headline)
                    .lineLimit(3)
                    .truncationMode(.tail)
            }

            if !external.description.isEmpty {
                Text(external.description)
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }

      // Show clear play indicator if inline embed is available
            if appSettings.useWebViewEmbeds,
               let url = destinationURL,
               let embedType = ExternalMediaType.detect(from: url),
               shouldShowWebViewEmbed(for: embedType) {
                HStack(spacing: Space.xs) {
          Image(systemName: "play.circle.fill")
                        .imageScale(.small)
          Text("Play on \(embedType.siteName)")
            .appFont(AppTextRole.caption.weight(.medium))
                }
        .foregroundStyle(theme.accentText)
                .padding(.top, Space.hairline)
            }
        }
        .padding(Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    private func handleCardTap(embedType: ExternalMediaType?) {
        guard let url = destinationURL else {
            Self.logger.error("❌ External embed missing valid URL for card tap")
            return
        }
        
        let targetProvider = embedType?.provider ?? provider(for: url)
        
        if let provider = targetProvider {
            let consent = appSettings.externalMediaConsent(for: provider)
            switch consent {
            case .allow:
                if isGifURL {
                    retryAttempt += 1

        } else if appSettings.useWebViewEmbeds, (embedType ?? ExternalMediaType.detect(from: url)) != nil {
          withoutRevealAnimation {
                        userTappedToShowEmbed = true
                    }
                    invalidateFeedRowHeight?()
                } else {
                    _ = sceneContext.urlHandler.handle(url)
                }
            case .undecided:
                pendingConsentProvider = provider
                showingConsentDialog = true
            case .hide:
                _ = sceneContext.urlHandler.handle(url)
            }
        } else {
            _ = sceneContext.urlHandler.handle(url)
        }
    }
    
    // MARK: - External Media Filtering
    
    /// Check if external media should be shown based on user settings
    private func shouldShowExternalEmbed(for uri: URI) -> Bool {
        guard let url = destinationURL ?? uri.url ?? URL(string: uri.uriString()),
              let provider = provider(for: url) else {
            return true
        }
        let consent = appSettings.externalMediaConsent(for: provider)
        return consent != .hide
    }
    
    /// Check if WebView embeds should be shown for specific media types
    private func shouldShowWebViewEmbed(for embedType: ExternalMediaType) -> Bool {
        let consent = appSettings.externalMediaConsent(for: embedType.provider)
        return consent == .allow
    }
  /// View shown when GIF loading fails
  @ViewBuilder
  private func gifErrorContent(error: String) -> some View {
    VStack(spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(theme.semantic(.warning))
          .imageScale(.medium)

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("GIF Loading Failed")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.primary))

          Text(error)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }

        Spacer()
      }

      HStack(spacing: Space.md) {
        Button("Try Again") {
          gifError = nil
          retryAttempt += 1
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.accentText)

        Spacer()

        Button("Open Link") {
          if let url = destinationURL {
            _ = sceneContext.urlHandler.handle(url)
          }
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.accentText)
      }
    }
    .padding(Space.md)
    .catbirdCard(.notice(.warning), radius: embedCornerRadius)
  }

  /// View shown when external media is blocked
  @ViewBuilder
  private var blockedExternalMediaView: some View {
    VStack(spacing: Space.sm) {
      blockedMediaHeader
      blockedMediaButtons
    }
    .padding(Space.md)
    .catbirdCard(.embed, radius: embedCornerRadius)
  }

  @ViewBuilder
  private var blockedMediaHeader: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: "link.badge.plus")
        .foregroundStyle(theme.text(.secondary))
        .imageScale(.medium)

      blockedMediaText

      Spacer()
    }
  }

  @ViewBuilder
  private var blockedMediaText: some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text("External media blocked")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))

      blockedMediaHostText
    }
  }

  @ViewBuilder
  private var blockedMediaHostText: some View {
    if let host = external.uri.url?.host {
      Text("Content from \(host)")
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.tertiary))
    }
  }

  @ViewBuilder
  private var blockedMediaButtons: some View {
    HStack(spacing: Space.md) {
      Button("Settings") {
        let mediaProvider = (destinationURL ?? external.uri.url).flatMap { provider(for: $0) }
        let control =
          mediaProvider.map {
            SettingsControlID(rawValue: "media.provider.\($0.rawValue)")
          } ?? SettingsControlID(rawValue: "media.providerPermissions")
        sceneContext.navigationManager.navigate(
          to: .settings(
            SettingsRoute(target: .init(screen: .externalMedia, control: control))))
      }
      .appFont(AppTextRole.caption)
      .foregroundStyle(theme.accentText)

      Spacer()

      Button("Open Link") {
        if let url = destinationURL {
          _ = sceneContext.urlHandler.handle(url)
        }
      }
      .appFont(AppTextRole.caption)
      .foregroundStyle(theme.text(.secondary))
    }
  }
}

// Helper URL extension
extension URL {
    var queryParameters: [String: String]? {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems else { return nil }
        return queryItems.reduce(into: [String: String]()) { result, item in
            result[item.name] = item.value
        }
    }
}

#if DEBUG
#Preview("External Embed") {
  AsyncPreviewContent { appState in
    ExternalEmbedPreviewLoader(appState: appState)
  }
}

private struct ExternalEmbedPreviewLoader: View {
  let appState: AppState
  @State private var data: (post: AppBskyFeedDefs.PostView, external: AppBskyEmbedExternal.ViewExternal)?

  var body: some View {
    Group {
      if let data {
        ExternalEmbedView(
          external: data.external,
          shouldBlur: false,
          postID: data.post.cid.string
        )
        .padding()
      } else {
        ProgressView("Loading embed…")
      }
    }
    .task {
      data = await PreviewData.firstPostWithExternalEmbed(from: appState)
    }
  }
}
#endif
