#if os(iOS)
import Foundation
import Petrel

// MARK: - Native Feed Row Support

  /// Reads a feed entry for its row: which embeds the row draws in UIKit and which it hands to the SwiftUI
  /// view the other screens use, and which language line a post shows.
  enum NativeFeedRowSupport {
    /// What the reader's settings make of a post. The device language is passed in, never read from
    /// `Locale.current`.
  struct Settings: Equatable, Sendable {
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
        deviceLanguageCode: String,
        preferredContentLanguages: Set<String>,
        showLanguageIndicators: Bool,
        showReadingTimeEstimates: Bool,
        externalMedia: ExternalMediaSettings = ExternalMediaSettings()
      ) {
      self.deviceLanguageCode = deviceLanguageCode
      self.preferredContentLanguages = preferredContentLanguages
      self.showLanguageIndicators = showLanguageIndicators
      self.showReadingTimeEstimates = showReadingTimeEstimates
        self.externalMedia = externalMedia
        self.readableLanguages = Set((preferredContentLanguages + [deviceLanguageCode]).map { $0.lowercased() })
    }

    static func == (lhs: Settings, rhs: Settings) -> Bool {
        lhs.deviceLanguageCode == rhs.deviceLanguageCode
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
      /// Something only the link's SwiftUI card draws: a GIF link with no video behind it, or the
      /// reader's choice to hide the site.
      case card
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
          return .card
        case .undecided:
          return .consent
        case .allow:
          if ExternalMediaSite.isGifHost(url) { return ExternalGif(url: url) == nil ? .card : .gif }
          guard playsInPosts, let mediaType = ExternalMediaType.detect(from: url) else { return .link }
          return .player(siteName: mediaType.siteName)
        }
      }
  }
}

  /// One post of a thread the feed shows as one row.
  struct FeedRowSlicePost: Sendable {
    let postBox: NativeFeedRowPostBox
    /// The author of the post this one replies to.
    let parentAuthor: EquatableBox<AppBskyActorDefs.ProfileViewBasic>?
  }

// MARK: - Classification Input

extension NativeFeedRowSupport {
    /// What a feed entry shows, as values: the decoded entry and its thread and filter state. Captured on
    /// the main actor, where the SwiftData model is read, so the row can be built off it.
  struct Entry: Sendable {
    /// The decoded feed entry, boxed by reference so capturing on the main actor and moving into
    /// off-main preparation batches avoids copying the ~7.5 KB `FeedViewPost` struct.
    let itemBox: EquatableBox<AppBskyFeedDefs.FeedViewPost>?
    var item: AppBskyFeedDefs.FeedViewPost? { itemBox?.value }
      /// The posts of a thread the feed shows as one row, top to bottom. Empty for any other entry.
      let slice: [FeedRowSlicePost]
      /// How many posts the thread leaves out after its first one; `nil` when it shows all of `slice`.
      let hiddenPostCount: Int?
      /// The Smart Filter that collapses the entry, if one does.
      let collapsingRuleID: String?

    @MainActor
    init(_ cached: CachedFeedViewPost) {
      itemBox = try? cached.feedViewPostBox
        collapsingRuleID = cached.smartFilterCollapseRuleID
        let items = cached.displayedSliceItems
        hiddenPostCount = cached.threadDisplayMode == "collapsed" ? cached.threadHiddenCount ?? 0 : nil
        slice = items.map {
          FeedRowSlicePost(
            postBox: NativeFeedRowPostBox($0.post), parentAuthor: $0.parentAuthor.map { EquatableBox($0) })
      }
    }
  }
}

  extension CachedFeedViewPost {
    /// The posts of the thread this entry shows as one row, top to bottom: every post of an expanded
    /// thread, or the first and the last two of a collapsed one. Empty when it shows a single post.
    var displayedSliceItems: [FeedSliceItem] {
      switch threadDisplayMode {
      case "expanded":
        return sliceItems ?? []
      case "collapsed":
        guard let items = sliceItems, items.count >= 3 else { return [] }
        return [items[0]] + items.suffix(2)
      default:
        return []
      }
    }
  }

  // MARK: - Embeds and Languages

  extension NativeFeedRowSupport {
  // MARK: - Embed Support

    /// Whether the row draws `embed` itself. Any other embed (one behind a moderation gate, a card of its
    /// own kind, a quote that is missing or moderated) is drawn by `PostEmbed`, as on the other screens.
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

    private static func supportsGallery(_ galleryView: AppBskyEmbedGallery.View) -> Bool {
    guard !galleryView.items.isEmpty else { return false }
    return galleryView.items.allSatisfy {
      if case .appBskyEmbedGalleryViewImage = $0 { return true }
      return false
    }
  }

  private static func supportsVideo(_ videoView: AppBskyEmbedVideo.View) -> Bool {
    videoView.playlist.url != nil
  }

    /// Whether the row draws a link's card itself: a plain web link, and a link to a media site (YouTube,
    /// Spotify, Tenor and the rest) when `media` is given, where `ExternalMediaSettings.treatment(for:)`
    /// says how. It is not given for a link inside a quoted post.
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
      return media.treatment(for: url) != .card
  }

    /// Whether the row draws a quote's card itself: a quoted post with no moderation gate, no muted or
    /// blocked author and at most one embed.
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
          guard supportsGallery(galleryView) else { return false }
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
            guard supportsGallery(galleryView) else { return false }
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

    /// Whether the post has custom emoji (`blue.moji.richtext.facet`), a facet Petrel does not model.
    static func hasCustomFacet(_ post: AppBskyFeedPost) -> Bool {
    post.facets?.contains { facet in
      facet.features.contains { feature in
        if case .unexpected = feature { return true }
        return false
      }
    } ?? false
  }

    /// What `Post` shows under its text for a post in another language.
    enum LanguageLine: Equatable, Sendable {
      /// The name of the declared language at this index of the post's `langs`.
      case label(declaredIndex: Int)
      /// "Translate from" this base language code.
      case translate(from: String)
  }

    /// The line `Post` shows under this post's text (`Post.shouldShowTranslationButton`, then
    /// `Post.indicatorLanguage`), or `nil` for none. Both ask the same cache, so a feed row
    /// and the other screens cannot disagree. The language to translate from comes from the text itself, so an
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
