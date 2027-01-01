#if os(iOS)
import AVFoundation
import Foundation
import Nuke
import Petrel
import UIKit

// MARK: - Native Feed Cell Archetype

/// Structural reuse pool for `NativeFeedPostCell` so plain text cells never retain hidden image
/// grids, external link cards, quote cards, video layers, or parent sections across reuse.
/// Eliminates UIKit's recursive `-[UIView(Animation) _removeAllAnimations:]` walk over dozens
/// of dormant subviews inside `UICollectionViewCell.prepareForReuse()`.
enum NativeFeedCellArchetype: String, CaseIterable, Equatable, Sendable {
  case plain
  case images
  case external
  case quote
  case video
  case gallery
  case reply
    /// An embed drawn by a SwiftUI view.
    case leaf

    var reuseIdentifier: String {
      switch self {
      case .plain: return NativeFeedPostCell.reuseIdentifier
      case .images, .external, .quote, .video, .gallery, .reply, .leaf:
        return "\(NativeFeedPostCell.reuseIdentifier).\(rawValue)"
      }
    }
}

// MARK: - Native Feed Row Actions

/// Immutable reference box for `AppBskyFeedDefs.PostView` so copying `NativeFeedRowContent`
/// into `NativeFeedPostCell` and releasing it in `prepareForReuse()` moves a single 8-byte
/// pointer instead of retaining and releasing dozens of nested value fields per cell reuse.
final class NativeFeedRowPostBox: @unchecked Sendable {
  let post: AppBskyFeedDefs.PostView

    let knownLikers: PostKnownLikers?

    init(_ post: AppBskyFeedDefs.PostView, knownLikers: PostKnownLikers? = nil) {
    self.post = post
      self.knownLikers = knownLikers
  }
}

/// What a native feed row does when the viewer interacts with it, and how it asks for a new
/// layout. The feed controller can share one value across all rows using the `*ForRow` handlers
/// (avoiding per-dequeue closure allocations), while tests may pass simple post-scoped closures.
@MainActor
struct NativeFeedRowActions {
  /// A tap on the row outside its controls and links, or VoiceOver's "Open post" action.
  let openPost: (AppBskyFeedDefs.PostView) -> Void
  /// A tap on a quoted post card, with the quoted post's AT URI.
  let openPostURI: (ATProtocolURI) -> Void
    /// A tap on a stale-quote CID mismatch chip on a quoted post card.
    let openStaleQuote: (StaleQuoteState) -> Void
  /// A tap on the avatar or repost banner, with the actor's DID.
  let openProfile: (String) -> Void
    /// A tap on the hydrated preview of people the viewer follows who liked this post.
    let openLikes: (String) -> Void
  /// A tap on a mention, hashtag, link run, or external link card.
  let openLink: (URL) -> Void
  /// A tap on an image inside a native image grid (post or quote), opening `EnhancedImageViewer`.
  let openImages: ([AppBskyEmbedImages.ViewImage], Int) -> Void
  /// Optional zoom-aware image viewer handler carrying the live UIKit zoom source and decoded
  /// thumbnails captured at tap time. When `nil`, callers fall back to `openImages`.
  let openImagesWithZoom: (([AppBskyEmbedImages.ViewImage], Int, NativeRowMediaZoomSource?, [String: UIImage]) -> Void)?
  /// A tap on an `ALT` badge on an image, presenting the alt text sheet/popover.
  let showAltText: (String) -> Void
  /// A tap on a native video embed, presenting `FullscreenVideoPlayerView`.
  let openFullscreenVideo: (AVPlayer, VideoModel) -> Void
  /// Optional zoom-aware fullscreen video handler carrying the live UIKit zoom source captured at
  /// tap time. When `nil`, callers fall back to `openFullscreenVideo`.
  let openFullscreenVideoWithZoom: ((AVPlayer, VideoModel, NativeRowMediaZoomSource?) -> Void)?
  /// The reply, repost, quote, like and share handlers of the post's action bar.
  let actionBar: (AppBskyFeedDefs.PostView) -> FeedActionBarActions
  /// The options menu's items, built each time the menu opens (`PostOptionsMenuBuilder`).
  let optionsMenu: (AppBskyFeedDefs.PostView) -> [UIMenuElement]
  /// The cell is sized to a width (the second argument) its `FeedRowLayout` was not computed for,
  /// for example after a rotation or a window resize. The controller computes a layout for that
  /// width and reconfigures the item. Called at most once per width per configuration, from
  /// layout or self-sizing, so the handler must schedule the reconfigure rather than lay out
  /// synchronously.
  let layoutWidthChanged: (AppBskyFeedDefs.PostView, CGFloat) -> Void
  /// Optional shared row-ID-parameterized handlers so the coordinator allocates zero closures
  /// per cell dequeue.
  let actionBarForRow: ((AppBskyFeedDefs.PostView, String) -> FeedActionBarActions)?
  let optionsMenuForRow: ((AppBskyFeedDefs.PostView, String, Bool) -> [UIMenuElement])?
  let layoutWidthChangedForRow: ((String, CGFloat) -> Void)?
    /// A tap on "Translate from" under a post: the row's ID, and which of its posts.
    let translateForRow: ((String, FeedRowSection) -> Void)?
    /// The languages a failed translation offers instead, built each time its menu opens.
    let translationLanguagesForRow: ((String, FeedRowSection) -> [UIMenuElement])?
    /// A tap on a link card that plays, or asks to, under a post: the row's ID, and which of its posts.
    let playExternalForRow: ((String, FeedRowSection) -> Void)?
    /// A GIF from a link could not be played: the row's ID, and which of its posts.
    let linkedGifFailedForRow: ((String, FeedRowSection) -> Void)?
  /// Where long-pressed links in the text and link cards get their live preview; `nil` shows
  /// no link menu.
  let linkPreviewBrowser: LinkPreviewBrowsing?

    init(
      openPost: @escaping (AppBskyFeedDefs.PostView) -> Void,
      openPostURI: @escaping (ATProtocolURI) -> Void = { _ in },
      openStaleQuote: @escaping (StaleQuoteState) -> Void = { _ in },
      openProfile: @escaping (String) -> Void,
      openLikes: @escaping (String) -> Void = { _ in },
      openLink: @escaping (URL) -> Void,
      openImages: @escaping ([AppBskyEmbedImages.ViewImage], Int) -> Void = { _, _ in },
      openImagesWithZoom: (
        ([AppBskyEmbedImages.ViewImage], Int, NativeRowMediaZoomSource?, [String: UIImage]) -> Void
      )? = nil,
      showAltText: @escaping (String) -> Void = { _ in },
      openFullscreenVideo: @escaping (AVPlayer, VideoModel) -> Void = { _, _ in },
      openFullscreenVideoWithZoom: ((AVPlayer, VideoModel, NativeRowMediaZoomSource?) -> Void)? = nil,
      actionBar: @escaping (AppBskyFeedDefs.PostView) -> FeedActionBarActions,
      optionsMenu: @escaping (AppBskyFeedDefs.PostView) -> [UIMenuElement],
      layoutWidthChanged: @escaping (AppBskyFeedDefs.PostView, CGFloat) -> Void,
      actionBarForRow: ((AppBskyFeedDefs.PostView, String) -> FeedActionBarActions)? = nil,
      optionsMenuForRow: ((AppBskyFeedDefs.PostView, String, Bool) -> [UIMenuElement])? = nil,
      layoutWidthChangedForRow: ((String, CGFloat) -> Void)? = nil,
      translateForRow: ((String, FeedRowSection) -> Void)? = nil,
      translationLanguagesForRow: ((String, FeedRowSection) -> [UIMenuElement])? = nil,
      playExternalForRow: ((String, FeedRowSection) -> Void)? = nil,
      linkedGifFailedForRow: ((String, FeedRowSection) -> Void)? = nil,
      linkPreviewBrowser: LinkPreviewBrowsing? = nil
    ) {
      self.openPost = openPost
      self.openPostURI = openPostURI
      self.openStaleQuote = openStaleQuote
      self.openProfile = openProfile
      self.openLikes = openLikes
      self.openLink = openLink
      self.openImages = openImages
    self.openImagesWithZoom = openImagesWithZoom
    self.showAltText = showAltText
    self.openFullscreenVideo = openFullscreenVideo
    self.openFullscreenVideoWithZoom = openFullscreenVideoWithZoom
    self.actionBar = actionBar
    self.optionsMenu = optionsMenu
    self.layoutWidthChanged = layoutWidthChanged
    self.actionBarForRow = actionBarForRow
    self.optionsMenuForRow = optionsMenuForRow
    self.layoutWidthChangedForRow = layoutWidthChangedForRow
      self.translateForRow = translateForRow
      self.translationLanguagesForRow = translationLanguagesForRow
      self.playExternalForRow = playExternalForRow
      self.linkedGifFailedForRow = linkedGifFailedForRow
    self.linkPreviewBrowser = linkPreviewBrowser
  }

  func presentImages(
    _ images: [AppBskyEmbedImages.ViewImage],
    index: Int,
    zoomSource: NativeRowMediaZoomSource?,
    placeholderImages: [String: UIImage] = [:]
  ) {
    if let openImagesWithZoom {
      openImagesWithZoom(images, index, zoomSource, placeholderImages)
    } else {
      openImages(images, index)
    }
  }

  func presentFullscreenVideo(
    player: AVPlayer,
    model: VideoModel,
    zoomSource: NativeRowMediaZoomSource?
  ) {
    if let openFullscreenVideoWithZoom {
      openFullscreenVideoWithZoom(player, model, zoomSource)
    } else {
      openFullscreenVideo(player, model)
    }
  }
}

// MARK: - Native Feed Row Embed Content

/// Resolved surface & chrome colors for native cards, media placeholders, and badges.
struct NativeFeedRowCardColors: Equatable, @unchecked Sendable {
  let text: UIColor
  let metadata: UIColor
  let cardSurface: UIColor
  let cardBorder: UIColor
  let cardBorderWidth: CGFloat
  let mediaPlaceholder: UIColor
  let mediaBadgeBackground: UIColor
  let mediaBadgeForeground: UIColor
    /// Fill and edge of a control over media when it can't be glass.
    let mediaControlSurface: UIColor
    let mediaControlBorder: UIColor
    /// True Black draws opaque controls instead of glass, as `catbirdGlass` does.
    let usesOpaqueMediaControls: Bool
  let videoCanvasBackground: UIColor
  let accentChrome: UIColor
    /// Fill and edge of a control that follows the app's appearance when it can't be glass.
    let elevatedSurface: UIColor
    let prominentBorder: UIColor
    /// Semantic warning tint, fill, and border for stale-quote integrity chips.
    let warningTint: UIColor
    let warningFill: UIColor
    let warningBorder: UIColor

    init(
      text: UIColor,
      metadata: UIColor,
      cardSurface: UIColor,
      cardBorder: UIColor,
      cardBorderWidth: CGFloat,
      mediaPlaceholder: UIColor,
      mediaBadgeBackground: UIColor,
      mediaBadgeForeground: UIColor,
      mediaControlSurface: UIColor,
      mediaControlBorder: UIColor,
      usesOpaqueMediaControls: Bool,
      videoCanvasBackground: UIColor,
      accentChrome: UIColor,
      elevatedSurface: UIColor,
      prominentBorder: UIColor,
      warningTint: UIColor? = nil,
      warningFill: UIColor? = nil,
      warningBorder: UIColor? = nil
    ) {
      let defaultWarning = UIColor(CatbirdThemeColors.resolve(colorScheme: .light).semantic(.warning))
      self.text = text
      self.metadata = metadata
      self.cardSurface = cardSurface
      self.cardBorder = cardBorder
      self.cardBorderWidth = cardBorderWidth
      self.mediaPlaceholder = mediaPlaceholder
      self.mediaBadgeBackground = mediaBadgeBackground
      self.mediaBadgeForeground = mediaBadgeForeground
      self.mediaControlSurface = mediaControlSurface
      self.mediaControlBorder = mediaControlBorder
      self.usesOpaqueMediaControls = usesOpaqueMediaControls
      self.videoCanvasBackground = videoCanvasBackground
      self.accentChrome = accentChrome
      self.elevatedSurface = elevatedSurface
      self.prominentBorder = prominentBorder
      self.warningTint = warningTint ?? defaultWarning
      self.warningFill = warningFill ?? defaultWarning.withAlphaComponent(0.14)
      self.warningBorder = warningBorder ?? defaultWarning.withAlphaComponent(0.35)
    }

  static let fallback = NativeFeedRowCardColors(
    text: .label,
    metadata: .secondaryLabel,
    cardSurface: .secondarySystemBackground,
    cardBorder: .separator,
    cardBorderWidth: 1,
    mediaPlaceholder: .tertiarySystemFill,
    mediaBadgeBackground: UIColor.label.withAlphaComponent(0.7),
    mediaBadgeForeground: .systemBackground,
      mediaControlSurface: .secondarySystemBackground,
      mediaControlBorder: .separator,
      usesOpaqueMediaControls: false,
    videoCanvasBackground: .secondarySystemBackground,
      accentChrome: .tintColor,
      elevatedSurface: .secondarySystemBackground,
      prominentBorder: .separator
  )
}

  /// What a post shows beyond its text, embed and header line.
  struct NativeFeedRowSectionExtras: @unchecked Sendable {
    /// "2 min read", at the end of the header line.
    var readingTime: NSAttributedString?
    /// The section's SwiftUI views, apart from its embed.
    var leaves: [FeedRowLeafSlot: FeedRowLeafContent] = [:]
    /// Moderation hides the author's picture.
    var concealsAvatar = false
    /// The author is live, which puts a ring around the avatar.
    var isLive = false
  }

/// Resolved repost banner content for a native row.
struct NativeFeedRowRepostContent: @unchecked Sendable {
    /// Whose profile a tap opens; `nil` for a line that is no button, such as "Pinned".
    let reposterDID: String?
    var symbolName = "arrow.2.squarepath"
  let reposterName: String
  let verification: VerificationBadgeKind?
  let text: String
  let attributedText: NSAttributedString?
  let accessibilityLabel: String

    /// The "Pinned" line above a post its author pinned.
    static func pinned(attributes: [NSAttributedString.Key: Any]) -> Self {
      let text = String(
        localized: "Pinned", comment: "Badge above a post indicating it is pinned to the author's profile")
      return Self(
        reposterDID: nil, reposterName: "", verification: nil, accessibilityLabel: text, text: text,
        attributedText: NSAttributedString(string: text, attributes: attributes), symbolName: "pin")
    }

    init(
      reposterDID: String?,
      reposterName: String,
      verification: VerificationBadgeKind?,
      accessibilityLabel: String,
      text: String? = nil,
      attributedText: NSAttributedString? = nil,
      symbolName: String = "arrow.2.squarepath"
    ) {
      self.symbolName = symbolName
      self.reposterDID = reposterDID
      self.reposterName = reposterName
      self.verification = verification
      self.text =
        text
        ?? String(
          localized: "Reposted by \(reposterName)",
          comment: "Repost attribution header — variable is the reposter's display name or handle")
      self.attributedText = attributedText
      self.accessibilityLabel = accessibilityLabel
    }
}

/// Resolved "In reply to @handle" indicator content for a parent post or reposted reply.
struct NativeFeedRowReplyIndicatorContent: @unchecked Sendable {
  let targetDID: String
  let targetHandle: String
  let attributedText: NSAttributedString
  }

  /// What stands under a post written in a language the reader may not read: the language's name, or
  /// a "Translate from" button and, once it was tapped, the translation's progress.
  struct NativeFeedRowLanguageLineContent: @unchecked Sendable {
    let attributedText: NSAttributedString
    /// Whether the line is the "Translate from" button rather than the plain language name.
    let offersTranslation: Bool
    /// The base code of the language to translate from.
    let sourceLanguageCode: String?
    let globeColor: UIColor
    /// The translation the post shows in place of its own text.
    private(set) var translatedText: NSAttributedString?
    /// The post's own words, above the line while the translation shows.
    private(set) var originalText: NSAttributedString?
    /// Why the translation failed, in a box below the line with the buttons to try again.
    private(set) var failure: NativeFeedRowTranslationFailure?
    private(set) var isTranslating = false

    init(
      text: String, offersTranslation: Bool, typography: FeedRowTypography, color: UIColor,
      sourceLanguageCode: String? = nil
    ) {
      let font = offersTranslation ? typography.translateLabel : typography.languageLabel
      let style =
        offersTranslation ? typography.translateLabelParagraphStyle : typography.languageLabelParagraphStyle
      let attributed = NSMutableAttributedString(
        string: text, attributes: [.font: font, .kern: typography.kerning, .foregroundColor: color])
      attributed.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: attributed.length))
      self.attributedText = attributed
      self.offersTranslation = offersTranslation
      self.sourceLanguageCode = sourceLanguageCode
      self.globeColor = color
    }

    private init(translating source: Self, status: NSAttributedString, globeColor: UIColor) {
      attributedText = status
      offersTranslation = false
      sourceLanguageCode = source.sourceLanguageCode
      self.globeColor = globeColor
    }

    var showsGlobe: Bool { offersTranslation || isTranslating || translatedText != nil }
    var isButton: Bool { offersTranslation || translatedText != nil }

    var accessibilityLabel: String {
      translatedText == nil ? attributedText.string : String(localized: "Show original")
    }

    var accessibilityValue: String? { originalText?.string }

    var layoutInput: FeedRowLayoutInput.LanguageLineInput {
      FeedRowLayoutInput.LanguageLineInput(
        text: attributedText, showsTranslateIcon: showsGlobe, translatedText: translatedText,
        originalText: originalText, error: failure?.layoutInput)
    }

    /// The button for another language the reader chose.
    private func naming(_ code: String, typography: FeedRowTypography) -> Self {
      guard code != sourceLanguageCode else { return self }
      let name = Post.languageName(for: Locale.Language(identifier: code), locale: .current)
      return Self(
        text: String(localized: "Translate from \(name)"), offersTranslation: true, typography: typography,
        color: globeColor, sourceLanguageCode: code)
    }

    /// This line for a translation of `original` from the language `code` that has come as far as `phase`.
    func showing(
      _ phase: FeedPostTranslator.Phase, original: String, from code: String, typography: FeedRowTypography,
      colors: NativeFeedRowCoordinator.RowColors
    ) -> Self {
      func text(_ string: String, _ font: UIFont, _ color: UIColor, _ style: NSParagraphStyle) -> NSAttributedString {
        NSAttributedString(
          string: string,
          attributes: [
            .font: font, .kern: typography.kerning, .foregroundColor: color, .paragraphStyle: style
          ])
      }
      let lineStyle = typography.translateLabelParagraphStyle
      switch phase {
      case .waiting:
        return naming(code, typography: typography)
      case .translating:
        var line = Self(
          translating: self,
          status: text(String(localized: "Translating…"), typography.translateLabel, colors.metadata, lineStyle),
          globeColor: colors.accentLink)
        line.isTranslating = true
        return line
      case .translated(let translation):
        let name = Post.languageName(for: Locale.Language(identifier: code), locale: .current)
        let status = NSMutableAttributedString(
          attributedString: text(
            String(localized: "Translated from \(name)") + " · ", typography.translateLabel, colors.metadata, lineStyle
          ))
        status.append(
          text(String(localized: "Show original"), typography.translateLabel, colors.accentLink, lineStyle))
        var line = Self(translating: self, status: status, globeColor: colors.metadata)
        line.translatedText = text(translation, typography.body, colors.text, typography.bodyParagraphStyle)
        line.originalText = text(
          original, typography.languageLabel, colors.metadata, typography.languageLabelParagraphStyle)
        return line
      case .failed(let message):
        var line = naming(code, typography: typography)
        line.failure = NativeFeedRowTranslationFailure(message: message, typography: typography, colors: colors)
        return line
      }
    }
}

/// Resolved native embed content rendered by `NativeFeedPostCell`.
enum NativeFeedRowEmbedContent: @unchecked Sendable {
  case images(ImagesContent)
  case external(ExternalContent)
  case quote(QuoteContent)
  case recordWithMedia(media: ImagesContent, quote: QuoteContent)
  case video(VideoContent)
  case recordWithVideo(video: VideoContent, quote: QuoteContent)
  case recordWithExternal(external: ExternalContent, quote: QuoteContent)
  case galleryCarousel(ImagesContent)
  case recordWithGallery(gallery: ImagesContent, quote: QuoteContent)
    /// An embed drawn by a SwiftUI view, above the post's quote if the row draws one itself.
    case leaf(FeedRowLeafContent, quote: QuoteContent?)

  struct VideoContent: Sendable {
    let postID: String
    let modelID: String
      /// `nil` for a GIF from a link, which is no blob of the post's.
      let cid: CIDString?
    let playlistURL: URL
    let thumbnailURL: URL?
    let aspectRatio: CGFloat
    let rawAspectRatio: VideoModel.AspectRatio?
    let alt: String?
    let isGif: Bool
    let postDate: Date
      /// What the player is told a Tenor, Giphy or Klipy link is; `nil` for the post's own video or GIF.
      var linkedGif: VideoModel.VideoType?
      /// The page a GIF from a link belongs to.
      var linkURL: URL?

      var playerType: VideoModel.VideoType? {
        if let linkedGif { return linkedGif }
        guard let cid else { return nil }
        return isGif
          ? .bskyGif(playlistURL: playlistURL, cid: cid, aspectRatio: rawAspectRatio)
          : .hlsStream(playlistURL: playlistURL, cid: cid, aspectRatio: rawAspectRatio)
      }
  }

  struct ImagesContent: Sendable {
    let images: [AppBskyEmbedImages.ViewImage]
      let thumbURLs: [URL?]
    let aspectRatio: CGFloat

      init(
        images: [AppBskyEmbedImages.ViewImage],
        aspectRatio: CGFloat,
        thumbURLs: [URL?]? = nil
      ) {
        self.images = images
        self.aspectRatio = aspectRatio
        self.thumbURLs = thumbURLs ?? images.map { URL(string: $0.thumb.uriString()) }
      }
  }

  struct ExternalContent: @unchecked Sendable {
    let url: URL
    let authority: String
    let thumbURL: URL?
    let title: String
    let description: String
    let authorityAttributedText: NSAttributedString
    let titleAttributedText: NSAttributedString?
    let descriptionAttributedText: NSAttributedString?
      /// "Play on YouTube", when the link has a player the reader allows. The card then shows a play badge.
      var playAttributedText: NSAttributedString?
      /// Whether a tap opens a player in the row, or asks whether to load the site, rather than opening
      /// the link.
      var asksToPlay = false
  }

  struct QuoteContent: @unchecked Sendable {
    let uri: ATProtocolURI
    let authorDID: String
    let displayName: String
    let handle: String
    let timeText: String
    let timeAccessibilityLabel: String
    let verification: VerificationBadgeKind?
    let isAutomated: Bool
    let avatarURL: URL?
    let avatarRequest: ImageRequest?
    let avatarRequestScale: CGFloat
    let nameAttributedText: NSAttributedString?
    let handleAttributedText: NSAttributedString?
    let timeAttributedText: NSAttributedString?
    let bodyAttributedText: NSAttributedString?
    let images: ImagesContent?
    let external: ExternalContent?
    let video: VideoContent?
      /// A quoted gallery of five or more photos, drawn as a carousel.
      let gallery: ImagesContent?
      /// Present when the quoting post's pinned strongRef CID differs from the hydrated record CID.
      let staleQuote: StaleQuoteState?
      /// Expands compact pinned -> live CID diff details when ATProto Developer Mode is active.
      let showsStaleQuoteCIDDiff: Bool

      init(
        uri: ATProtocolURI,
        authorDID: String,
        displayName: String,
        handle: String,
        timeText: String,
        timeAccessibilityLabel: String,
        verification: VerificationBadgeKind?,
        isAutomated: Bool = false,
        avatarURL: URL?,
        avatarRequest: ImageRequest? = nil,
        avatarRequestScale: CGFloat = 0,
        nameAttributedText: NSAttributedString? = nil,
        handleAttributedText: NSAttributedString? = nil,
        timeAttributedText: NSAttributedString? = nil,
        bodyAttributedText: NSAttributedString?,
        images: ImagesContent?,
        external: ExternalContent? = nil,
        video: VideoContent? = nil,
        gallery: ImagesContent? = nil,
        staleQuote: StaleQuoteState? = nil,
        showsStaleQuoteCIDDiff: Bool = false
      ) {
      self.uri = uri
      self.authorDID = authorDID
      self.displayName = displayName
      self.handle = handle
      self.timeText = timeText
      self.timeAccessibilityLabel = timeAccessibilityLabel
      self.verification = verification
      self.isAutomated = isAutomated
      self.avatarURL = avatarURL
      self.avatarRequest = avatarRequest
      self.avatarRequestScale = avatarRequestScale
      self.nameAttributedText = nameAttributedText
      self.handleAttributedText = handleAttributedText
      self.timeAttributedText = timeAttributedText
      self.bodyAttributedText = bodyAttributedText
      self.images = images
      self.external = external
      self.video = video
        self.gallery = gallery
        self.staleQuote = staleQuote
        self.showsStaleQuoteCIDDiff = showsStaleQuoteCIDDiff
    }
  }
}

// MARK: - Native Feed Row Content

/// Everything a `NativeFeedPostCell` draws for one post, resolved by the feed controller.
///
/// `layout` must have been computed from a `FeedRowLayoutInput` built from these same values:
/// `text`, `displayName`, `handle`, `timeText`, and `verificationSymbol` equal to
/// `verification?.symbolName`. The cell draws them at the layout's frames without measuring.
struct NativeFeedRowContent {
  let postBox: NativeFeedRowPostBox
  var post: AppBskyFeedDefs.PostView { postBox.post }
  let postID: String?
  let hasAppliedShadow: Bool
  let layout: FeedRowLayout
  let text: NSAttributedString
  /// The name the header shows. The avatar's VoiceOver name comes from `post.author`, as on
    /// the SwiftUI row.
  let displayName: String
  /// "@handle".
  let handle: String
  let timeText: String
  let timeAccessibilityLabel: String
  /// The author's badge, already resolved with the user's "hide verification badges"
  /// preference: `VerificationBadge.kind(for:did:hideBadges:)` with
  /// `hideBadges: appState.preferencesManager.hideVerificationBadges`. It is therefore `nil`
  /// whenever badges are hidden, and the layout reserves no space for a hidden badge. The cell
  /// passes `hideVerificationBadges: false` to the header because the preference is already
  /// applied here.
  let verification: VerificationBadgeKind?
  let isAutomated: Bool
  let actionBarState: FeedActionBarState
    /// The handle, time and options glyph colour: the theme's secondary text colour, as the SwiftUI
  /// row's header uses (`Color.adaptiveText(style: .secondary)`).
  let metadataColor: UIColor
  /// The post's counts measured ahead of display, which the action bar uses while they are still
  /// `actionBarState`'s counts; `nil` measures them when the bar shows them.
  let actionBarCounts: FeedActionBarCounts?
  /// The author's avatar, `post.author.finalAvatarURL()`.
  let avatarURL: URL?
  /// Optional repost attribution banner above the post.
  var repost: NativeFeedRowRepostContent?
  /// Optional author pronouns pill shown beside display name in the header.
  var pronouns: String?
  /// Optional "In reply to @handle" indicator below the header (e.g. reposted reply).
  var replyIndicator: NativeFeedRowReplyIndicatorContent?
    /// Optional language name or "Translate from" button below the post text.
    var languageLine: NativeFeedRowLanguageLineContent?
    /// What the post shows beyond its text, embed and header line.
    var extras = NativeFeedRowSectionExtras()
    /// The "Pinned" line above the post.
    var pinned: NativeFeedRowRepostContent?
    /// What stands above the parent post, from the top of the row, as in `FeedRowLayout.earlierLayouts`.
    var earlier: [EarlierContent] = []

    enum EarlierContent {
      case post(ParentPostContent)
      case notice(FeedRowLeafContent)
    }

  /// Optional native embed drawn below the post text.
  var embed: NativeFeedRowEmbedContent?
  /// Theme-aware card, border, placeholder, and badge colors.
  var cardColors: NativeFeedRowCardColors
  /// Follows the "Larger alt text badges" accessibility preference.
  var largerAltTextBadges: Bool
  /// Follows the "Autoplay Videos" preference for native video embeds.
  var autoplayVideos: Bool
    /// Whether the reader's Smart Filters are still looking at the post.
    var isSmartFilterPending: Bool

  /// Resolved content for the parent post shown above the main post in a 2-post reply context row.
  struct ParentPostContent {
    let postBox: NativeFeedRowPostBox
    var post: AppBskyFeedDefs.PostView { postBox.post }
    let hasAppliedShadow: Bool
    let text: NSAttributedString
    let displayName: String
    let handle: String
    let timeText: String
    let timeAccessibilityLabel: String
    let verification: VerificationBadgeKind?
    let isAutomated: Bool
    var pronouns: String?
    var replyIndicator: NativeFeedRowReplyIndicatorContent?
      var languageLine: NativeFeedRowLanguageLineContent?
    let actionBarState: FeedActionBarState
    let actionBarCounts: FeedActionBarCounts?
    let avatarURL: URL?
    let embed: NativeFeedRowEmbedContent?
    let presentation: Presentation?
      var extras = NativeFeedRowSectionExtras()

      init(
        postBox: NativeFeedRowPostBox,
        hasAppliedShadow: Bool = false,
        text: NSAttributedString,
        displayName: String,
        handle: String,
        timeText: String,
        timeAccessibilityLabel: String,
        verification: VerificationBadgeKind?,
        isAutomated: Bool = false,
        pronouns: String? = nil,
        replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
        languageLine: NativeFeedRowLanguageLineContent? = nil,
        actionBarState: FeedActionBarState,
        actionBarCounts: FeedActionBarCounts?,
        avatarURL: URL?,
        embed: NativeFeedRowEmbedContent?,
        presentation: Presentation?
      ) {
      self.postBox = postBox
      self.hasAppliedShadow = hasAppliedShadow
      self.text = text
      self.displayName = displayName
      self.handle = handle
      self.timeText = timeText
      self.timeAccessibilityLabel = timeAccessibilityLabel
      self.verification = verification
      self.isAutomated = isAutomated
      self.pronouns = pronouns
      self.replyIndicator = replyIndicator
        self.languageLine = languageLine
      self.actionBarState = actionBarState
      self.actionBarCounts = actionBarCounts
      self.avatarURL = avatarURL
      self.embed = embed
      self.presentation = presentation
    }

      // periphery:ignore - convenience initializer used by the native row tests.
      init(
        post: AppBskyFeedDefs.PostView,
        hasAppliedShadow: Bool = false,
        text: NSAttributedString,
        displayName: String,
        handle: String,
        timeText: String,
        timeAccessibilityLabel: String,
        verification: VerificationBadgeKind?,
        isAutomated: Bool = false,
        pronouns: String? = nil,
        replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
        languageLine: NativeFeedRowLanguageLineContent? = nil,
        actionBarState: FeedActionBarState,
        actionBarCounts: FeedActionBarCounts?,
        avatarURL: URL?,
        embed: NativeFeedRowEmbedContent?,
        presentation: Presentation?
      ) {
      self.init(
        postBox: NativeFeedRowPostBox(post),
        hasAppliedShadow: hasAppliedShadow,
        text: text,
        displayName: displayName,
        handle: handle,
        timeText: timeText,
        timeAccessibilityLabel: timeAccessibilityLabel,
        verification: verification,
        isAutomated: isAutomated,
        pronouns: pronouns,
        replyIndicator: replyIndicator,
          languageLine: languageLine,
        actionBarState: actionBarState,
        actionBarCounts: actionBarCounts,
        avatarURL: avatarURL,
        embed: embed,
        presentation: presentation)
    }
  }
  /// Optional parent post rendered above the main post with a vertical thread line.
  var parentPost: ParentPostContent?

  /// Header and accessibility values built with the row before its cell is dequeued.
  struct Presentation {
    let authorDID: String
    let contentAccessibilityIdentifier: String
    let avatarAccessibilityLabel: String
    let nameAttributedText: NSAttributedString
    let handleAttributedText: NSAttributedString
    let timeAttributedText: NSAttributedString
    let avatarRequest: ImageRequest?
    let avatarRequestScale: CGFloat

    init(
      authorDID: String,
      contentAccessibilityIdentifier: String,
      avatarAccessibilityLabel: String,
      nameAttributedText: NSAttributedString,
      handleAttributedText: NSAttributedString,
      timeAttributedText: NSAttributedString,
      avatarRequest: ImageRequest? = nil,
      avatarRequestScale: CGFloat = 0
    ) {
      self.authorDID = authorDID
      self.contentAccessibilityIdentifier = contentAccessibilityIdentifier
      self.avatarAccessibilityLabel = avatarAccessibilityLabel
      self.nameAttributedText = nameAttributedText
      self.handleAttributedText = handleAttributedText
      self.timeAttributedText = timeAttributedText
      self.avatarRequest = avatarRequest
      self.avatarRequestScale = avatarRequestScale
    }
  }
  var presentation: Presentation?

    init(
      postBox: NativeFeedRowPostBox,
      postID: String? = nil,
      hasAppliedShadow: Bool = false,
      layout: FeedRowLayout,
      text: NSAttributedString,
      displayName: String,
      handle: String,
      timeText: String,
      timeAccessibilityLabel: String,
      verification: VerificationBadgeKind?,
      isAutomated: Bool = false,
      actionBarState: FeedActionBarState,
      metadataColor: UIColor,
      actionBarCounts: FeedActionBarCounts?,
      avatarURL: URL?,
      repost: NativeFeedRowRepostContent? = nil,
      pronouns: String? = nil,
      replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
      languageLine: NativeFeedRowLanguageLineContent? = nil,
      embed: NativeFeedRowEmbedContent? = nil,
      cardColors: NativeFeedRowCardColors = .fallback,
      largerAltTextBadges: Bool = false,
      autoplayVideos: Bool = true,
      isSmartFilterPending: Bool = false,
      parentPost: ParentPostContent? = nil,
      presentation: Presentation? = nil
    ) {
    self.postBox = postBox
    self.postID = postID
    self.hasAppliedShadow = hasAppliedShadow
    self.layout = layout
    self.text = text
    self.displayName = displayName
    self.handle = handle
    self.timeText = timeText
    self.timeAccessibilityLabel = timeAccessibilityLabel
    self.verification = verification
    self.isAutomated = isAutomated
    self.actionBarState = actionBarState
    self.metadataColor = metadataColor
    self.actionBarCounts = actionBarCounts
    self.avatarURL = avatarURL
    self.repost = repost
    self.pronouns = pronouns
    self.replyIndicator = replyIndicator
      self.languageLine = languageLine
    self.embed = embed
    self.cardColors = cardColors
    self.largerAltTextBadges = largerAltTextBadges
    self.autoplayVideos = autoplayVideos
      self.isSmartFilterPending = isSmartFilterPending
    self.parentPost = parentPost
    self.presentation = presentation
  }
  }

  extension NativeFeedRowContent {
    // periphery:ignore - convenience initializer used by the native row tests.
    init(
      post: AppBskyFeedDefs.PostView,
      layout: FeedRowLayout,
      text: NSAttributedString,
      displayName: String,
      handle: String,
      timeText: String,
      timeAccessibilityLabel: String,
      verification: VerificationBadgeKind?,
      isAutomated: Bool = false,
      actionBarState: FeedActionBarState,
      metadataColor: UIColor,
      actionBarCounts: FeedActionBarCounts?,
      avatarURL: URL?,
      repost: NativeFeedRowRepostContent? = nil,
      pronouns: String? = nil,
      replyIndicator: NativeFeedRowReplyIndicatorContent? = nil,
      languageLine: NativeFeedRowLanguageLineContent? = nil,
      embed: NativeFeedRowEmbedContent? = nil,
      cardColors: NativeFeedRowCardColors = .fallback,
      largerAltTextBadges: Bool = false,
      autoplayVideos: Bool = true,
      isSmartFilterPending: Bool = false,
      parentPost: ParentPostContent? = nil,
      presentation: Presentation? = nil
    ) {
    self.init(
      postBox: NativeFeedRowPostBox(post),
      layout: layout,
      text: text,
      displayName: displayName,
      handle: handle,
      timeText: timeText,
      timeAccessibilityLabel: timeAccessibilityLabel,
      verification: verification,
      isAutomated: isAutomated,
      actionBarState: actionBarState,
      metadataColor: metadataColor,
      actionBarCounts: actionBarCounts,
      avatarURL: avatarURL,
      repost: repost,
      pronouns: pronouns,
      replyIndicator: replyIndicator,
        languageLine: languageLine,
      embed: embed,
      cardColors: cardColors,
      largerAltTextBadges: largerAltTextBadges,
      autoplayVideos: autoplayVideos,
        isSmartFilterPending: isSmartFilterPending,
      parentPost: parentPost,
      presentation: presentation)
  }
}
#endif
