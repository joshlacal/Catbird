#if os(iOS)
import Foundation
import Petrel
import UIKit

// MARK: - Native Feed Row Actions

/// What a native feed row does when the viewer interacts with it, and how it asks for a new
/// layout. The feed controller builds one value per row it configures; the cell keeps it only
/// until it is reused.
@MainActor
struct NativeFeedRowActions {
  /// A tap on the row outside its controls and links, or VoiceOver's "Open post" action.
  let openPost: (AppBskyFeedDefs.PostView) -> Void
  /// A tap on a quoted post card, with the quoted post's AT URI.
  let openPostURI: (ATProtocolURI) -> Void
  /// A tap on the avatar or repost banner, with the actor's DID.
  let openProfile: (String) -> Void
  /// A tap on a mention, hashtag, link run, or external link card.
  let openLink: (URL) -> Void
  /// A tap on an image inside a native image grid (post or quote), opening `EnhancedImageViewer`.
  let openImages: ([AppBskyEmbedImages.ViewImage], Int) -> Void
  /// A tap on an `ALT` badge on an image, presenting the alt text sheet/popover.
  let showAltText: (String) -> Void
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
  /// Where long-pressed links in the text and link cards get their live preview; `nil` shows
  /// no link menu.
  let linkPreviewBrowser: LinkPreviewBrowsing?

  init(
    openPost: @escaping (AppBskyFeedDefs.PostView) -> Void,
    openPostURI: @escaping (ATProtocolURI) -> Void = { _ in },
    openProfile: @escaping (String) -> Void,
    openLink: @escaping (URL) -> Void,
    openImages: @escaping ([AppBskyEmbedImages.ViewImage], Int) -> Void = { _, _ in },
    showAltText: @escaping (String) -> Void = { _ in },
    actionBar: @escaping (AppBskyFeedDefs.PostView) -> FeedActionBarActions,
    optionsMenu: @escaping (AppBskyFeedDefs.PostView) -> [UIMenuElement],
    layoutWidthChanged: @escaping (AppBskyFeedDefs.PostView, CGFloat) -> Void,
    linkPreviewBrowser: LinkPreviewBrowsing? = nil
  ) {
    self.openPost = openPost
    self.openPostURI = openPostURI
    self.openProfile = openProfile
    self.openLink = openLink
    self.openImages = openImages
    self.showAltText = showAltText
    self.actionBar = actionBar
    self.optionsMenu = optionsMenu
    self.layoutWidthChanged = layoutWidthChanged
    self.linkPreviewBrowser = linkPreviewBrowser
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
  let accentChrome: UIColor

  static let fallback = NativeFeedRowCardColors(
    text: .label,
    metadata: .secondaryLabel,
    cardSurface: .secondarySystemBackground,
    cardBorder: .separator,
    cardBorderWidth: 1,
    mediaPlaceholder: .tertiarySystemFill,
    mediaBadgeBackground: UIColor.label.withAlphaComponent(0.7),
    mediaBadgeForeground: .systemBackground,
    accentChrome: .tintColor
  )
}

/// Resolved repost banner content for a native row.
struct NativeFeedRowRepostContent: @unchecked Sendable {
  let reposterDID: String
  let reposterName: String
  let verification: VerificationBadgeKind?
  let text: String
  let attributedText: NSAttributedString?
  let accessibilityLabel: String

  init(
    reposterDID: String,
    reposterName: String,
    verification: VerificationBadgeKind?,
    accessibilityLabel: String,
    text: String? = nil,
    attributedText: NSAttributedString? = nil
  ) {
    self.reposterDID = reposterDID
    self.reposterName = reposterName
    self.verification = verification
    self.text = text ?? String(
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

/// Resolved native embed content rendered by `NativeFeedPostCell`.
enum NativeFeedRowEmbedContent: @unchecked Sendable {
  case images(ImagesContent)
  case external(ExternalContent)
  case quote(QuoteContent)
  case recordWithMedia(media: ImagesContent, quote: QuoteContent)

  struct ImagesContent: Sendable {
    let images: [AppBskyEmbedImages.ViewImage]
    let aspectRatio: CGFloat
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
  }

  struct QuoteContent: @unchecked Sendable {
    let uri: ATProtocolURI
    let authorDID: String
    let displayName: String
    let handle: String
    let timeText: String
    let timeAccessibilityLabel: String
    let verification: VerificationBadgeKind?
    let avatarURL: URL?
    let nameAttributedText: NSAttributedString?
    let handleAttributedText: NSAttributedString?
    let timeAttributedText: NSAttributedString?
    let bodyAttributedText: NSAttributedString?
    let images: ImagesContent?
    let external: ExternalContent?

    init(
      uri: ATProtocolURI,
      authorDID: String,
      displayName: String,
      handle: String,
      timeText: String,
      timeAccessibilityLabel: String,
      verification: VerificationBadgeKind?,
      avatarURL: URL?,
      nameAttributedText: NSAttributedString? = nil,
      handleAttributedText: NSAttributedString? = nil,
      timeAttributedText: NSAttributedString? = nil,
      bodyAttributedText: NSAttributedString?,
      images: ImagesContent?,
      external: ExternalContent? = nil
    ) {
      self.uri = uri
      self.authorDID = authorDID
      self.displayName = displayName
      self.handle = handle
      self.timeText = timeText
      self.timeAccessibilityLabel = timeAccessibilityLabel
      self.verification = verification
      self.avatarURL = avatarURL
      self.nameAttributedText = nameAttributedText
      self.handleAttributedText = handleAttributedText
      self.timeAttributedText = timeAttributedText
      self.bodyAttributedText = bodyAttributedText
      self.images = images
      self.external = external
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
  let post: AppBskyFeedDefs.PostView
  let layout: FeedRowLayout
  let text: NSAttributedString
  /// The name the header shows. The avatar's VoiceOver name comes from `post.author`, as on
  /// the hosted row.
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
  let actionBarState: FeedActionBarState
  /// The handle, time and options glyph colour: the theme's secondary text colour, as the hosted
  /// row's header uses (`Color.adaptiveText(style: .secondary)`).
  let metadataColor: UIColor
  /// The post's counts measured ahead of display, which the action bar uses while they are still
  /// `actionBarState`'s counts; `nil` measures them when the bar shows them.
  let actionBarCounts: FeedActionBarCounts?
  /// The author's avatar, `post.author.finalAvatarURL()`.
  let avatarURL: URL?
  /// Optional repost attribution banner above the post.
  var repost: NativeFeedRowRepostContent? = nil
  /// Optional author pronouns pill shown beside display name in the header.
  var pronouns: String? = nil
  /// Optional "In reply to @handle" indicator below the header (e.g. reposted reply).
  var replyIndicator: NativeFeedRowReplyIndicatorContent? = nil
  /// Optional native embed drawn below the post text.
  var embed: NativeFeedRowEmbedContent? = nil
  /// Theme-aware card, border, placeholder, and badge colors.
  var cardColors: NativeFeedRowCardColors = .fallback
  /// Follows the "Larger alt text badges" accessibility preference.
  var largerAltTextBadges: Bool = false

  /// Resolved content for the parent post shown above the main post in a 2-post reply context row.
  struct ParentPostContent {
    let post: AppBskyFeedDefs.PostView
    let text: NSAttributedString
    let displayName: String
    let handle: String
    let timeText: String
    let timeAccessibilityLabel: String
    let verification: VerificationBadgeKind?
    var pronouns: String? = nil
    var replyIndicator: NativeFeedRowReplyIndicatorContent? = nil
    let actionBarState: FeedActionBarState
    let actionBarCounts: FeedActionBarCounts?
    let avatarURL: URL?
    let embed: NativeFeedRowEmbedContent?
    let presentation: Presentation?
  }
  /// Optional parent post rendered above the main post with a vertical thread line.
  var parentPost: ParentPostContent? = nil

  /// Header and accessibility values built with the row before its cell is dequeued.
  struct Presentation {
    let authorDID: String
    let contentAccessibilityIdentifier: String
    let avatarAccessibilityLabel: String
    let nameAttributedText: NSAttributedString
    let handleAttributedText: NSAttributedString
    let timeAttributedText: NSAttributedString
  }
  var presentation: Presentation? = nil
}
#endif
