#if os(iOS)
import Foundation
import Petrel

// MARK: - Native Feed Rows Switch

/// The kill switch for native feed rows, for A/B comparison and support. Native rows are on
/// unless the app was launched with `--native-feed-rows=off` or the `nativeFeedRowsDisabled`
/// user default is set; every post then keeps the hosted SwiftUI row.
enum NativeFeedRows {
  static var isEnabled: Bool {
    !ProcessInfo.processInfo.arguments.contains("--native-feed-rows=off")
      && !UserDefaults.standard.bool(forKey: "nativeFeedRowsDisabled")
  }
}

// MARK: - Native Feed Row Support

/// Whether a feed post renders in a native UIKit cell or keeps the SwiftUI
/// `FeedPostRow`. A post renders natively only when every feature the SwiftUI
/// row would show for it is supported natively; anything else is hosted, so a
/// native row never silently drops a feature.
enum NativeFeedRowSupport: Equatable {
  case native
  case hosted(Reason)

  /// The first unsupported feature found, in the order `classify` checks them.
  enum Reason: String, Equatable, CaseIterable, Sendable {
    case disabled, decodeFailed, recordNotPost, embed, replyContext, reason, threadSlice, rowFilter,
        pendingClassification, moderation, avatarConcealment, translationRequested, externalMediaRequested, readingTime,
        topic, pronouns, automated, pinned, customFacet, liveStatus, blockedAuthor
  }

  /// The inputs the classifier cannot read from the post. The device language is
  /// passed in, never read from `Locale.current`. A classification is still not a
  /// pure function of its arguments: the live-status check compares the status
  /// expiry with the current date, so the same post can classify differently
  /// once its live status lapses.
  struct Settings: Equatable, Sendable {
    let isEnabled: Bool
    /// Base language code of the device, computed as
    /// `Locale.current.language.baseLanguageCode?.lowercased() ?? "en"`, which is how
    /// `Post.swift` derives its translation target.
    let deviceLanguageCode: String
    /// The account's content languages (`appSettings.contentLanguages`).
    let preferredContentLanguages: Set<String>
    let showLanguageIndicators: Bool
    let showReadingTimeEstimates: Bool
      let externalMedia: ExternalMediaSettings
      fileprivate let readableLanguages: Set<String>

    init(
      isEnabled: Bool,
      deviceLanguageCode: String,
      preferredContentLanguages: Set<String>,
      showLanguageIndicators: Bool,
        showReadingTimeEstimates: Bool,
        externalMedia: ExternalMediaSettings = ExternalMediaSettings()
    ) {
      self.isEnabled = isEnabled
      self.deviceLanguageCode = deviceLanguageCode
      self.preferredContentLanguages = preferredContentLanguages
      self.showLanguageIndicators = showLanguageIndicators
      self.showReadingTimeEstimates = showReadingTimeEstimates
        self.externalMedia = externalMedia
        self.readableLanguages = Set((preferredContentLanguages + [deviceLanguageCode]).map { $0.lowercased() })
    }

    static func == (lhs: Settings, rhs: Settings) -> Bool {
      lhs.isEnabled == rhs.isEnabled
        && lhs.deviceLanguageCode == rhs.deviceLanguageCode
        && lhs.preferredContentLanguages == rhs.preferredContentLanguages
        && lhs.showLanguageIndicators == rhs.showLanguageIndicators
        && lhs.showReadingTimeEstimates == rhs.showReadingTimeEstimates
          && lhs.externalMedia == rhs.externalMedia
      }
    }

    /// What a link to a media site becomes in a native row.
    enum ExternalMediaTreatment: Equatable {
      /// A plain card. A tap opens the link.
      case link
      /// A card with a play badge. A tap opens the site's player in the post.
      case player(siteName: String)
      /// A plain card. A tap asks whether to load media from the site.
      case consent
      /// A GIF that loops in the post.
      case gif
      /// Something only the SwiftUI card draws: a GIF link with no video behind it, or the reader's
      /// choice to hide the site.
      case hosted
    }

    /// What the reader allows for links to media sites, and what that makes of a link in a native row.
    struct ExternalMediaSettings: Equatable, Sendable {
      /// Whether players open inside the post (`appSettings.useWebViewEmbeds`).
      let playsInPosts: Bool
      /// The reader's choice for each site. A site that isn't here hasn't been asked about.
      let consents: [ExternalMediaProvider: ExternalMediaConsent]

      init(
        playsInPosts: Bool = true,
        consents: [ExternalMediaProvider: ExternalMediaConsent] = [:]
      ) {
        self.playsInPosts = playsInPosts
        self.consents = consents
      }

      @MainActor
      init(_ appSettings: AppSettings) {
        self.init(
          playsInPosts: appSettings.useWebViewEmbeds,
          consents: Dictionary(
            uniqueKeysWithValues: ExternalMediaProvider.allCases.map {
              ($0, appSettings.externalMediaConsent(for: $0))
            }))
      }

      /// Mirrors what `ExternalEmbedView` shows for `url` before it is tapped, and what a tap does.
      func treatment(for url: URL) -> ExternalMediaTreatment {
        guard let provider = ExternalMediaSite.provider(for: url) else { return .link }
        switch consents[provider] ?? .undecided {
        case .hide:
          return .hosted
        case .undecided:
          return .consent
        case .allow:
          if ExternalMediaSite.isGifHost(url) { return ExternalGif(url: url) == nil ? .hosted : .gif }
          guard playsInPosts, let mediaType = ExternalMediaType.detect(from: url) else { return .link }
          return .player(siteName: mediaType.siteName)
        }
      }
  }
}

// MARK: - Classification Input

extension NativeFeedRowSupport {
  /// What `classify` reads from a feed entry, as values: the decoded entry and its thread and
  /// filter state. Captured on the main actor, where the SwiftData model is read, so the entry
  /// can be classified off it.
  struct Entry: Sendable {
    /// The decoded feed entry, boxed by reference so capturing on the main actor and moving into
    /// off-main preparation batches avoids copying the ~7.5 KB `FeedViewPost` struct.
    let itemBox: EquatableBox<AppBskyFeedDefs.FeedViewPost>?
    var item: AppBskyFeedDefs.FeedViewPost? { itemBox?.value }
    let threadDisplayMode: String?
    /// For 2-post `expanded` slices produced by `FeedTuner`, holds the 2 slice posts `[parent, child]`
    /// so they render natively in `NativeFeedPostCell` with identical geometry to `FeedExpandedThread`.
    let twoPostSliceParentBox: NativeFeedRowPostBox?
    let twoPostSliceChildURI: ATProtocolURI?
    let smartFilterCollapseRuleID: String?
    let isSmartFilterPending: Bool

    @MainActor
    init(_ cached: CachedFeedViewPost) {
      itemBox = try? cached.feedViewPostBox
      threadDisplayMode = cached.threadDisplayMode
      if cached.threadDisplayMode == "expanded",
         let items = cached.sliceItems, items.count == 2 {
        twoPostSliceParentBox = NativeFeedRowPostBox(items[0].post)
        twoPostSliceChildURI = items[1].post.uri
      } else {
        twoPostSliceParentBox = nil
        twoPostSliceChildURI = nil
      }
      smartFilterCollapseRuleID = cached.smartFilterCollapseRuleID
      isSmartFilterPending = cached.isSmartFilterPending
    }
  }
}

// MARK: - Classification

extension NativeFeedRowSupport {
  /// Renders standard text posts, repost banners, 2-post reply context rows (parent post + reply),
  /// 2-post expanded thread slices, 1–4 image grids, photo galleries (1–4 grid / 5+ horizontal
  /// carousel), inline HLS videos & Bluesky GIFs, standard web link cards, quote post cards
  /// (including up to 4 quoted images/gallery photos, web link cards, videos, and nested
  /// `recordWithMedia`), and image/gallery/video/web-link+quote `recordWithMedia` embeds natively.
  /// Each check mirrors the condition under which the SwiftUI row shows a feature that stays hosted:
  /// - unsupported embeds (Tenor/Giphy/Klipy/rich webview providers, StandardSite,
  ///   moderated/blurred/labeled embeds, non-post/blocked/muted/moderated/5+-gallery quotes)
  /// - pin reasons, ordinary replies with missing or unsupported parents, and 3+/collapsed threads
  /// - Smart Filter states: `FeedPostRow`
  /// - moderation gates, chips, the hidden row and avatar placeholder: `PostContentLayout`
    /// - tags and custom facets (Bluemoji): `Post`
  /// - blocked-content card: `PostView.detectPostError`; live ring: `AuthorAvatarColumn`
  /// - reading time: `PostContentLayout.postHeader`
    ///
    /// The language name and the "Translate from" button are native. A translation is not: a tap on
    /// the button hosts that one post (`NativeFeedRowCoordinator.requestTranslation`).
  @MainActor
  static func classify(
    _ cached: CachedFeedViewPost, moderation: PostModerationPresentation, settings: Settings,
    policy: ModerationPolicy? = nil
  ) -> NativeFeedRowSupport {
    guard settings.isEnabled else { return .hosted(.disabled) }
    return classify(Entry(cached), moderation: moderation, settings: settings, policy: policy)
  }

  /// `classify` for an entry captured as values, which can run off the main actor. It gives the
  /// same result as classifying the cached post the entry was captured from.
  static func classify(
    _ entry: Entry, moderation: PostModerationPresentation, settings: Settings,
    policy: ModerationPolicy? = nil
  ) -> NativeFeedRowSupport {
    guard settings.isEnabled else { return .hosted(.disabled) }
    guard let item = entry.item else { return .hosted(.decodeFailed) }
    guard let post = item.post.record.decoded(AppBskyFeedPost.self) else {
      return .hosted(.recordNotPost)
    }
      if let embed = item.post.embed,
        !supportsEmbed(embed, moderation: moderation, policy: policy, media: settings.externalMedia)
      {
      return .hosted(.embed)
    }
    if let reason = item.reason {
      switch reason {
      case .appBskyFeedDefsReasonRepost:
        break
      case .appBskyFeedDefsReasonPin, .unexpected:
        return .hosted(.reason)
      }
    }
    if let mode = entry.threadDisplayMode {
      if mode == "collapsed" {
        return .hosted(.threadSlice)
      }
      if mode == "expanded" {
        // 2-post expanded slices (`FeedTuner` parent + reply pair) render identically to a
        // standard 2-post native reply row (`parentPost` with `replyIndicator == nil` + main post).
        guard item.reason == nil,
              let parentBox = entry.twoPostSliceParentBox,
              entry.twoPostSliceChildURI == item.post.uri,
              supportsParentPost(parentBox.post, settings: settings, policy: policy) else {
          return .hosted(.threadSlice)
        }
      }
    }
    if entry.threadDisplayMode != "expanded", let reply = item.reply {
      if item.reason == nil {
        // Standard 2-post reply row (including optional grandparent "In reply to @handle" banner
        // on the parent post). Non-post or unsupported parents remain hosted.
        guard case .appBskyFeedDefsPostView(let parentPost) = reply.parent,
              supportsParentPost(parentPost, settings: settings, policy: policy) else {
          return .hosted(.replyContext)
        }
      } else if case .appBskyFeedDefsReasonRepost = item.reason {
        // Reposted replies show no parent post row (`EnhancedFeedPost.FeedStandardThread`);
        // they render the repost banner plus an optional "In reply to @parentHandle" line when
        // `reply.parent` is a `postView`.
      } else {
        return .hosted(.replyContext)
      }
    }
    if entry.smartFilterCollapseRuleID != nil {
      return .hosted(.rowFilter)
    }
    if entry.isSmartFilterPending { return .hosted(.pendingClassification) }
    if let postReason = unsupportedPostReason(
      postView: item.post, feedPost: post, moderation: moderation, settings: settings,
      policy: policy, checkPinned: true
    ) {
      return .hosted(postReason)
    }
    return .native
  }

  /// Whether a reply's parent `PostView` passes every native post & moderation check.
  private static func supportsParentPost(
    _ parentPost: AppBskyFeedDefs.PostView,
    settings: Settings,
    policy: ModerationPolicy?
  ) -> Bool {
    guard let feedPost = parentPost.record.decoded(AppBskyFeedPost.self) else {
      return false
    }
    let parentModeration: PostModerationPresentation
    if let policy {
      parentModeration = PostModerationPresentation.make(
        post: parentPost, policy: policy, surface: .contentList, listFilterExemptDID: nil)
    } else {
      // Without a policy, conservatively keep any moderation-labeled parent post hosted
      // (excluding self-declared "bot" labels, which render natively as an automation badge).
      if !(parentPost.labels ?? []).isEmpty
          || hasNonAutomationAuthorLabels(parentPost.author.labels, authorDID: parentPost.author.did)
          || !PostModerationPresentation.recordSelfLabelValues(parentPost.record).isEmpty {
        return false
      }
      parentModeration = .empty
    }
      if let embed = parentPost.embed,
        !supportsEmbed(embed, moderation: parentModeration, policy: policy, media: settings.externalMedia)
      {
      return false
    }
    return unsupportedPostReason(
      postView: parentPost, feedPost: feedPost, moderation: parentModeration, settings: settings,
      policy: policy, checkPinned: false
    ) == nil
  }

    // periphery:ignore:parameters policy
  private static func unsupportedPostReason(
    postView: AppBskyFeedDefs.PostView,
    feedPost: AppBskyFeedPost,
    moderation: PostModerationPresentation,
    settings: Settings,
    policy: ModerationPolicy?,
    checkPinned: Bool
  ) -> Reason? {
    if showsBlockedCard(for: postView.author) { return .blockedAuthor }
    if moderation.hidesRow || moderation.concealsBody || !moderation.chips.isEmpty {
      return .moderation
    }
    if moderation.concealsAvatar { return .avatarConcealment }
    if postView.author.status?.isLiveNow == true { return .liveStatus }
    if checkPinned, postView.viewer?.pinned == true { return .pinned }
    if hasCustomFacet(feedPost) { return .customFacet }
    if settings.showReadingTimeEstimates, PostReadingTime.minutes(for: feedPost.text) != nil {
      return .readingTime
    }
      if feedPost.displayTopicValue != nil { return .topic }
    return nil
  }

  // MARK: - Embed Support

  /// Whether `embed` can be drawn natively without losing moderation gates, rich players,
  /// consent prompts, or specialized cards.
  static func supportsEmbed(
    _ embed: AppBskyFeedDefs.PostViewEmbedUnion,
    moderation: PostModerationPresentation,
      policy: ModerationPolicy?,
      media: ExternalMediaSettings = ExternalMediaSettings()
  ) -> Bool {
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      return !moderation.concealsMedia && !moderation.media.filter && supportsImages(imagesView)

    case .appBskyEmbedExternalView(let externalView):
      return !moderation.concealsMedia && !moderation.media.filter
          && externalView.data == nil && supportsExternal(externalView.external, policy: policy, media: media)

    case .appBskyEmbedRecordView(let recordView):
      return supportsQuoteRecord(recordView.record, policy: policy)

    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      guard !moderation.concealsMedia && !moderation.media.filter else { return false }
      switch recordWithMedia.media {
      case .appBskyEmbedImagesView(let imagesView):
        guard supportsImages(imagesView) else { return false }
      case .appBskyEmbedGalleryView(let galleryView):
        guard supportsGallery(galleryView) else { return false }
      case .appBskyEmbedVideoView(let videoView):
        guard supportsVideo(videoView) else { return false }
      case .appBskyEmbedExternalView(let externalView):
          guard externalView.data == nil, supportsExternal(externalView.external, policy: policy, media: media) else {
            return false
          }
      default:
        return false
      }
      return supportsQuoteRecord(recordWithMedia.record.record, policy: policy)

    case .appBskyEmbedVideoView(let videoView):
      return !moderation.concealsMedia && !moderation.media.filter && supportsVideo(videoView)

    case .appBskyEmbedGalleryView(let galleryView):
      return !moderation.concealsMedia && !moderation.media.filter && supportsGallery(galleryView)

    case .unexpected:
      return false
    }
  }

  private static func supportsImages(_ imagesView: AppBskyEmbedImages.View) -> Bool {
    !imagesView.images.isEmpty && imagesView.images.count <= 4
  }

  private static func supportsGallery(
    _ galleryView: AppBskyEmbedGallery.View,
    maxItems: Int? = nil
  ) -> Bool {
    guard !galleryView.items.isEmpty else { return false }
    if let maxItems, galleryView.items.count > maxItems { return false }
    return galleryView.items.allSatisfy {
      if case .appBskyEmbedGalleryViewImage = $0 { return true }
      return false
    }
  }

  private static func supportsVideo(_ videoView: AppBskyEmbedVideo.View) -> Bool {
    videoView.playlist.url != nil
  }

    /// Standard web link cards render natively, and so do links to media sites (YouTube, Spotify, Tenor
    /// and the rest) when `media` is given: `ExternalMediaSettings.treatment(for:)` says how. Without it,
    /// as for a link inside a quoted post, media links stay hosted. So do `StandardSiteCard`
    /// publications, and moderated or labeled links.
  static func supportsExternal(
    _ external: AppBskyEmbedExternal.ViewExternal,
      policy: ModerationPolicy?,
      media: ExternalMediaSettings? = nil
  ) -> Bool {
    if ExternalEmbedSystemLabelVisibility.resolve(external.labels) != .show {
      return false
    }
    if let labels = external.labels, !labels.isEmpty {
      guard let policy else { return false }
      let mediaUI = ExternalLinkModeration.mediaUI(labels: labels, policy: policy)
      if mediaUI.blur || mediaUI.filter { return false }
    }
    if StandardSiteCard(external) != nil {
      return false
    }
    if TileReference.detect(external: external) != nil {
      return false
    }
    guard let url = external.uri.url ?? URL(string: external.uri.uriString()) else {
      return false
    }
      guard let media else { return ExternalMediaSite.provider(for: url) == nil }
      return media.treatment(for: url) != .hosted
  }

  /// Standard post quote cards (`viewRecord`) with no moderation gates, no mute/block state,
  /// non-automated author, and at most one nested 1–4 image grid render natively.
  static func supportsQuoteRecord(
    _ record: AppBskyEmbedRecord.ViewRecordUnion,
    policy: ModerationPolicy?
  ) -> Bool {
    guard case .appBskyEmbedRecordViewRecord(let quoted) = record else {
      return false
    }
    if quoted.author.viewer?.muted == true { return false }
    if quoted.author.viewer?.blockedBy == true { return false }
    if BlockRelationship(viewer: quoted.author.viewer).direction != .unknown { return false }
    guard quoted.value.decoded(AppBskyFeedPost.self) != nil else {
      return false
    }
    if let policy {
      let quotedModeration = PostModerationPresentation.make(quoted: quoted, policy: policy)
      if quotedModeration.concealsBody || quotedModeration.concealsMedia
          || quotedModeration.concealsAvatar || !quotedModeration.chips.isEmpty {
        return false
      }
    } else {
      if !(quoted.labels ?? []).isEmpty
          || hasNonAutomationAuthorLabels(quoted.author.labels, authorDID: quoted.author.did)
          || !PostModerationPresentation.recordSelfLabelValues(quoted.value).isEmpty {
        return false
      }
    }
    if let embeds = quoted.embeds, !embeds.isEmpty {
      guard embeds.count == 1 else { return false }
      switch embeds[0] {
      case .appBskyEmbedImagesView(let imagesView):
        guard supportsImages(imagesView) else { return false }
      case .appBskyEmbedGalleryView(let galleryView):
        guard supportsGallery(galleryView, maxItems: 4) else { return false }
      case .appBskyEmbedExternalView(let externalView):
          guard externalView.data == nil, supportsExternal(externalView.external, policy: policy) else { return false }
      case .appBskyEmbedVideoView(let videoView):
        guard supportsVideo(videoView) else { return false }
      case .appBskyEmbedRecordWithMediaView(let nestedRWM):
        // Mirrors `RecordEmbedView.swift:569-613`: quoted `recordWithMedia` renders only its media.
        switch nestedRWM.media {
        case .appBskyEmbedImagesView(let imagesView):
          guard supportsImages(imagesView) else { return false }
        case .appBskyEmbedGalleryView(let galleryView):
          guard supportsGallery(galleryView, maxItems: 4) else { return false }
        case .appBskyEmbedExternalView(let externalView):
            guard externalView.data == nil, supportsExternal(externalView.external, policy: policy) else {
              return false
            }
        case .appBskyEmbedVideoView(let videoView):
          guard supportsVideo(videoView) else { return false }
        default:
          return false
        }
      default:
        return false
      }
    }
    return true
  }

  // MARK: - Conditions

  /// Whether `labels` contain any author label other than a self-declared automation `"bot"`
  /// label (which renders natively as an automation badge rather than a moderation label).
  private static func hasNonAutomationAuthorLabels(
    _ labels: [ComAtprotoLabelDefs.Label]?,
    authorDID: DID
  ) -> Bool {
    labels?.contains { !($0.val == "bot" && $0.src == authorDID) } ?? false
  }

  /// `Post` enriches facet features Petrel does not model (`blue.moji.richtext.facet`)
  /// into inline emoji images. `FeedPostTextBuilder` copies only link runs, so a
  /// post carrying any such feature would show its `:alias:` text instead.
  private static func hasCustomFacet(_ post: AppBskyFeedPost) -> Bool {
    post.facets?.contains { facet in
      facet.features.contains { feature in
        if case .unexpected = feature { return true }
        return false
      }
    } ?? false
  }

  /// `PostView.detectPostError` replaces the post with the blocked-content card
  /// when the author blocked the viewer. The viewer's own blocks are never
  /// shown there (`shouldShowBlockedContent` is false).
  private static func showsBlockedCard(for author: AppBskyActorDefs.ProfileViewBasic) -> Bool {
    author.viewer?.blockedBy == true
  }

    /// What `Post` shows under its text for a post in another language.
    enum LanguageLine: Equatable, Sendable {
      /// The name of the declared language at this index of the post's `langs`.
      case label(declaredIndex: Int)
      /// "Translate from" this base language code.
      case translate(from: String)
  }

    /// The line `Post` shows under this post's text (`Post.shouldShowTranslationButton`, then
    /// `Post.indicatorLanguage`), or `nil` for none. Both ask the same cache, so the native and the
    /// hosted row cannot disagree. The language to translate from comes from the text itself, so an
    /// untagged or mistagged post is judged by what it says.
    static func languageLine(for feedPost: AppBskyFeedPost, settings: Settings) -> LanguageLine? {
      guard !feedPost.text.isEmpty else { return nil }
      let languages = (feedPost.langs ?? []).map { $0.lang.baseLanguageCode?.lowercased() }
      let decision = PostTranslationCache.shared.decision(
        text: feedPost.text,
        declaredLangs: languages.compactMap { $0 },
        userReadableLangs: settings.readableLanguages)
      if let source = decision.sourceLanguage { return .translate(from: source) }
      return PostLanguageIndicators.labelIndex(
        declaredLangs: languages,
        userReadableLangs: settings.readableLanguages,
        isEnabled: settings.showLanguageIndicators,
        decision: decision
      ).map { .label(declaredIndex: $0) }
  }
}
#endif
