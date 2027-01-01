#if os(iOS)
import CoreText
import UIKit

// MARK: - Layout Types

/// Precomputed layout inputs for native embeds (image grids, external link cards, quote cards,
/// and `recordWithMedia` stacks).
enum FeedRowEmbedLayoutInput: @unchecked Sendable {
  case images(aspectRatio: CGFloat, count: Int)
  case external(ExternalInput)
  case quote(QuoteInput)
  case recordWithMedia(mediaAspectRatio: CGFloat, mediaCount: Int, quote: QuoteInput)
    /// `maximumHeight` is given for a GIF from a link, which keeps its own shape under that height.
    case video(aspectRatio: CGFloat, maximumHeight: CGFloat? = nil)
    case recordWithVideo(videoAspectRatio: CGFloat, maximumHeight: CGFloat? = nil, quote: QuoteInput)
  case recordWithExternal(external: ExternalInput, quote: QuoteInput)
  case galleryCarousel(height: CGFloat)
  case recordWithGallery(galleryHeight: CGFloat, quote: QuoteInput)
    /// An embed drawn by a SwiftUI view of a known height, above the post's quote if it has one the row
    /// draws itself.
    case leaf(height: CGFloat, quote: QuoteInput? = nil)

  struct ExternalInput: @unchecked Sendable {
    let hasThumbnail: Bool
    let authorityText: NSAttributedString
    let titleText: NSAttributedString?
    let descriptionText: NSAttributedString?
      /// "Play on YouTube", when the card has a player to open.
      var playText: NSAttributedString?
  }

  struct QuoteInput: @unchecked Sendable {
    let displayName: String
    let handle: String
    let timeText: String
    let verificationSymbol: String?
    let isAutomated: Bool
    let text: NSAttributedString?
    let mediaAspectRatio: CGFloat?
    let mediaCount: Int
    var external: ExternalInput?
    var videoAspectRatio: CGFloat?
      /// Height of a quoted gallery of five or more photos, drawn as a carousel.
      var galleryHeight: CGFloat?
      var hasStaleQuote: Bool
      var showsStaleQuoteCIDDiff: Bool

      /// The quote shows only text, which the SwiftUI card insets further than one with media.
      var isTextOnly: Bool {
        mediaCount == 0 && external == nil && videoAspectRatio == nil && galleryHeight == nil
      }

      init(
        displayName: String = "",
        handle: String = "",
        timeText: String = "",
        verificationSymbol: String? = nil,
        isAutomated: Bool = false,
        text: NSAttributedString?,
        mediaAspectRatio: CGFloat?,
        mediaCount: Int,
        external: ExternalInput? = nil,
        videoAspectRatio: CGFloat? = nil,
        galleryHeight: CGFloat? = nil,
        hasStaleQuote: Bool = false,
        showsStaleQuoteCIDDiff: Bool = false
      ) {
      self.displayName = displayName
      self.handle = handle
      self.timeText = timeText
      self.verificationSymbol = verificationSymbol
      self.isAutomated = isAutomated
      self.text = text
      self.mediaAspectRatio = mediaAspectRatio
      self.mediaCount = mediaCount
      self.external = external
      self.videoAspectRatio = videoAspectRatio
        self.galleryHeight = galleryHeight
        self.hasStaleQuote = hasStaleQuote
        self.showsStaleQuoteCIDDiff = showsStaleQuoteCIDDiff
    }
  }

    var quoteTimeText: String? {
      switch self {
      case .quote(let quote), .recordWithMedia(_, _, let quote),
        .recordWithVideo(_, _, let quote), .recordWithExternal(_, let quote),
        .recordWithGallery(_, let quote):
        return quote.timeText
      case .leaf(_, let quote):
        return quote?.timeText
      case .images, .external, .video, .galleryCarousel:
        return nil
      }
    }

    var leafHeight: CGFloat? {
      if case .leaf(let height, _) = self { return height }
      return nil
    }

    var quoteIsAutomated: Bool {
      switch self {
      case .quote(let quote), .recordWithMedia(_, _, let quote),
        .recordWithVideo(_, _, let quote), .recordWithExternal(_, let quote),
        .recordWithGallery(_, let quote):
        return quote.isAutomated
      case .leaf(_, let quote):
        return quote?.isAutomated ?? false
      case .images, .external, .video, .galleryCarousel:
        return false
      }
    }
}

  /// What a post shows beyond its text, embed and header line, as far as it changes the row's layout.
  struct FeedRowSectionExtras: Hashable, Sendable {
    /// The size of "2 min read" in the header.
    var readingTimeSize: CGSize?
    /// The heights of the section's SwiftUI views, apart from its embed.
    var leafHeights: [FeedRowLeafSlot: CGFloat] = [:]
    /// The body gate is closed: its bar stands in place of the post's labels, words and embed.
    var concealsBody = false
    /// The words are drawn with custom emoji, which take other widths than the names they replace.
    var hasInlineEmoji = false
  }

/// Everything the layout engine needs to place one row.
/// `@unchecked Sendable`: `NSAttributedString` and `UIFont` are immutable once built, and the
/// attributed text is never mutated after it reaches the engine, so the value can cross to the
/// background layout queue.
struct FeedRowLayoutInput: @unchecked Sendable {
  let postID: String
  let width: CGFloat
  let typography: FeedRowTypography
  /// The name the header shows; empty when the author's display name is blank, in which case
  /// the handle starts the line with no gap before it (`PostHeaderView`).
  let displayName: String
  let handle: String            // "@handle"
  let timeText: String          // shortTimeAgoString(from:)
  let verificationSymbol: String?   // VerificationBadgeKind.symbolName
  let isAutomated: Bool
  let text: NSAttributedString
  let contentSignature: FeedPostContentSignature
  /// The widest the row's content may be, centered in `width`
  /// (`FeedRowMetrics.regularWidthContent(for:lineSpacingMultiplier:)` in a regular horizontal size
  /// class); `nil` for no limit.
  let maxContentWidth: CGFloat?
  /// Pixels per point of the screen the row is drawn on. The text's height is rounded up to a
  /// whole pixel, as SwiftUI and `UILabel` size text; `1` rounds to whole points.
  let displayScale: CGFloat
    /// The line under a post written in a language the reader may not read: the language's name, or
    /// "Translate from" that language behind a globe.
    struct LanguageLineInput: @unchecked Sendable {
      let text: NSAttributedString
      let showsTranslateIcon: Bool
      /// The translation that takes the place of the post's text, which decides that text's height.
      var translatedText: NSAttributedString?
      /// The post's own words, above the line while the translation shows.
      var originalText: NSAttributedString?
      /// Why the translation failed, in a box below the line with two buttons.
      var error: TranslationErrorInput?

      /// Everything that sizes the line and the text above it, for `FeedRowLayoutStore.Key`.
      var layoutKey: [String?] {
        [text.string, translatedText?.string, originalText?.string, error?.message.string]
      }
    }

    /// The words in the box of a failed translation.
    struct TranslationErrorInput: @unchecked Sendable {
      let message: NSAttributedString
      let retryTitle: NSAttributedString
      let languageTitle: NSAttributedString
    }

  /// Optional parent post layout input for native 2-post reply context rows (`item.reply != nil`).
  struct ParentPostInput: @unchecked Sendable {
    let displayName: String
    let handle: String
    let timeText: String
    let verificationSymbol: String?
    let isAutomated: Bool
    let pronounSize: CGSize?
    let hasReplyIndicator: Bool
      let languageLine: LanguageLineInput?
    let text: NSAttributedString
    let embed: FeedRowEmbedLayoutInput?
      var extras = FeedRowSectionExtras()

      init(
        displayName: String,
        handle: String,
        timeText: String,
        verificationSymbol: String?,
        isAutomated: Bool = false,
        pronounSize: CGSize? = nil,
        hasReplyIndicator: Bool = false,
        languageLine: LanguageLineInput? = nil,
        text: NSAttributedString,
        embed: FeedRowEmbedLayoutInput?
      ) {
      self.displayName = displayName
      self.handle = handle
      self.timeText = timeText
      self.verificationSymbol = verificationSymbol
      self.isAutomated = isAutomated
      self.pronounSize = pronounSize
      self.hasReplyIndicator = hasReplyIndicator
        self.languageLine = languageLine
      self.text = text
      self.embed = embed
    }
  }

  /// Optional author pronouns shown as plain text beside the display name in the header.
  let pronounSize: CGSize?
  /// Whether the main post shows an "In reply to @handle" indicator below its header.
  let hasReplyIndicator: Bool
    /// The language name or "Translate from" line below the main post's text, if it shows one.
    let languageLine: LanguageLineInput?
  /// Whether the row shows a "Reposted by …" banner above the post.
  let hasRepostBanner: Bool
    let hasKnownLikers: Bool
  /// Optional native embed layout input (`images`, `external`, `quote`, `recordWithMedia`).
  let embed: FeedRowEmbedLayoutInput?
  /// Optional parent post shown above the main post with a vertical thread connector line.
  let parentPost: ParentPostInput?
    var extras = FeedRowSectionExtras()
    /// Whether the row shows a "Pinned" line above the post.
    var hasPinnedBanner = false
    /// What stands above the parent post, from the top of the row.
    var earlier: [EarlierInput] = []

    /// A post further up the thread, or a SwiftUI view: the way to a thread's hidden posts, or what says
    /// that a parent post is missing.
    enum EarlierInput {
      case post(ParentPostInput, spacingBelow: CGFloat = FeedRowMetrics.parentPostBottom)
      case notice(height: CGFloat, spacingBelow: CGFloat = FeedRowMetrics.parentPostBottom)
    }

    init(
      postID: String, width: CGFloat, typography: FeedRowTypography, displayName: String, handle: String,
      timeText: String, verificationSymbol: String?, isAutomated: Bool = false, text: NSAttributedString,
      contentSignature: FeedPostContentSignature, maxContentWidth: CGFloat? = nil, displayScale: CGFloat = 1,
      pronounSize: CGSize? = nil, hasReplyIndicator: Bool = false,
      languageLine: LanguageLineInput? = nil,
      hasRepostBanner: Bool = false, embed: FeedRowEmbedLayoutInput? = nil,
      parentPost: ParentPostInput? = nil, hasKnownLikers: Bool = false
    ) {
    self.postID = postID
    self.width = width
    self.typography = typography
    self.displayName = displayName
    self.handle = handle
    self.timeText = timeText
    self.verificationSymbol = verificationSymbol
    self.isAutomated = isAutomated
    self.text = text
    self.contentSignature = contentSignature
    self.maxContentWidth = maxContentWidth
    self.displayScale = max(displayScale, 1)
    self.pronounSize = pronounSize
    self.hasReplyIndicator = hasReplyIndicator
      self.languageLine = languageLine
    self.hasRepostBanner = hasRepostBanner
      self.hasKnownLikers = hasKnownLikers
    self.embed = embed
    self.parentPost = parentPost
  }
}

/// Precomputed sub-frames for native embeds.
enum FeedRowEmbedLayout: Equatable, Sendable {
  case images(ImagesLayout)
  case external(ExternalLayout)
  case quote(QuoteLayout)
  case recordWithMedia(media: ImagesLayout, quote: QuoteLayout)
  case video(CGRect)
  case recordWithVideo(videoFrame: CGRect, quote: QuoteLayout)
  case recordWithExternal(external: ExternalLayout, quote: QuoteLayout)
  case galleryCarousel(CGRect)
  case recordWithGallery(galleryFrame: CGRect, quote: QuoteLayout)
    case leaf(CGRect, quote: QuoteLayout?)

    var frame: CGRect {
      switch self {
      case .images(let images): return images.frame
      case .external(let external): return external.frame
      case .quote(let quote): return quote.frame
      case .recordWithMedia(let media, let quote): return media.frame.union(quote.frame)
      case .video(let videoFrame): return videoFrame
      case .recordWithVideo(let videoFrame, let quote): return videoFrame.union(quote.frame)
      case .recordWithExternal(let external, let quote): return external.frame.union(quote.frame)
      case .galleryCarousel(let galleryFrame): return galleryFrame
      case .recordWithGallery(let galleryFrame, let quote): return galleryFrame.union(quote.frame)
      case .leaf(let leafFrame, let quote): return quote.map { leafFrame.union($0.frame) } ?? leafFrame
      }
    }

    /// The quoted post's card, if the embed has one.
    var quote: QuoteLayout? {
      switch self {
      case .quote(let quote), .recordWithMedia(_, let quote), .recordWithVideo(_, let quote),
        .recordWithExternal(_, let quote), .recordWithGallery(_, let quote):
        return quote
      case .leaf(_, let quote):
        return quote
      case .images, .external, .video, .galleryCarousel:
        return nil
      }
    }

  struct ImagesLayout: Equatable, Sendable {
    let frame: CGRect
    /// Individual image slot rects in local coordinates of `frame` (1–4 slots).
    let slotFrames: [CGRect]
  }

  struct ExternalLayout: Equatable, Sendable {
    let frame: CGRect
    /// Local to `frame` when the card has a thumbnail.
    let thumbnailFrame: CGRect?
    /// Local to `frame` when the card has no thumbnail.
    let noThumbIconFrame: CGRect?
    let noThumbAuthorityFrame: CGRect?
    /// Local to `frame`.
    let titleFrame: CGRect?
    let descriptionFrame: CGRect?
      /// The "Play on" line, its icon included.
      let playLineFrame: CGRect?
  }

  struct QuoteLayout: Equatable, Sendable {
    let frame: CGRect
    /// All sub-frames below are in local coordinates of `frame`.
    let avatarFrame: CGRect
      // periphery:ignore - read only through the synthesized Equatable conformance.
    let headerFrame: CGRect
    let nameFrame: CGRect
    let badgeFrame: CGRect?
    let automationBadgeFrame: CGRect?
    let handleFrame: CGRect?
    let timeFrame: CGRect
    let textFrame: CGRect?
    /// Nested 1–4 image grid frame in local coordinates of `frame`, if present.
    let imagesLayout: ImagesLayout?
    /// Nested web link card frame in local coordinates of `frame`, if present.
    let externalLayout: ExternalLayout?
    /// Nested inline video/GIF frame in local coordinates of `frame`, if present.
    let videoFrame: CGRect?
      /// Nested carousel frame, for a quoted gallery of five or more photos, in local coordinates of `frame`.
      var galleryFrame: CGRect?
      /// Frame of the semantic "Edited since quoted" chip (>=44pt hit target) in local coordinates of `frame`.
      var staleChipFrame: CGRect?
  }
}

/// Precomputed sub-frames for one post section inside a native feed row (used for the parent post
/// in a 2-post reply context row, and internally for the main post).
struct FeedRowPostSectionLayout: Equatable, Sendable {
  let postContainerFrame: CGRect
  let avatarFrame: CGRect
  let nameFrame: CGRect
  let badgeFrame: CGRect?
  let automationBadgeFrame: CGRect?
  let pronounsFrame: CGRect?
  let handleFrame: CGRect?
  let timeFrame: CGRect
  let optionsButtonFrame: CGRect
  let replyIndicatorFrame: CGRect?
  let textFrame: CGRect
    let languageLineFrame: CGRect?
  let embedLayout: FeedRowEmbedLayout?
  let actionBarFrame: CGRect
    var extraFrames = FeedRowSectionExtraFrames()
}

  /// Where a section's reading time and SwiftUI views stand, apart from its embed.
  struct FeedRowSectionExtraFrames: Equatable, Sendable {
    var readingTime: CGRect?
    var leaves: [FeedRowLeafSlot: CGRect] = [:]

    /// The whole post gives way to a notice.
    var replacesPost: Bool { leaves[.post] != nil }
    /// Everything beside the avatar gives way to a card.
    var replacesContent: Bool { replacesPost || leaves[.card] != nil }
  }

  /// A post further up the thread with the line that leads down from it, or a SwiftUI view.
  struct FeedRowEarlierLayout: Equatable, Sendable {
    var section: FeedRowPostSectionLayout?
    var threadLineFrame: CGRect?
    var noticeFrame: CGRect?
  }

struct FeedRowLayout: Equatable, Sendable {
  let width: CGFloat
  let height: CGFloat
  let repostBannerFrame: CGRect?
  let parentPostLayout: FeedRowPostSectionLayout?
  let threadLineFrame: CGRect?
  let postContainerFrame: CGRect
  let avatarFrame: CGRect
  let nameFrame: CGRect
  let badgeFrame: CGRect?
  let automationBadgeFrame: CGRect?
  let pronounsFrame: CGRect?
  let handleFrame: CGRect?      // nil when the handle does not fit (HandleFitLayout rule)
  let timeFrame: CGRect         // includes the leading "· "
  let optionsButtonFrame: CGRect
  let replyIndicatorFrame: CGRect?
  let textFrame: CGRect         // .zero height when the post has no text
    let languageLineFrame: CGRect?
  let embedLayout: FeedRowEmbedLayout?
  let actionBarFrame: CGRect
  let dividerFrame: CGRect
    var extraFrames = FeedRowSectionExtraFrames()
    var pinnedBannerFrame: CGRect?
    var earlierLayouts: [FeedRowEarlierLayout] = []

    var postSectionLayout: FeedRowPostSectionLayout {
      FeedRowPostSectionLayout(
        postContainerFrame: postContainerFrame,
        avatarFrame: avatarFrame,
        nameFrame: nameFrame,
        badgeFrame: badgeFrame,
        automationBadgeFrame: automationBadgeFrame,
        pronounsFrame: pronounsFrame,
        handleFrame: handleFrame,
        timeFrame: timeFrame,
        optionsButtonFrame: optionsButtonFrame,
        replyIndicatorFrame: replyIndicatorFrame,
        textFrame: textFrame,
        languageLineFrame: languageLineFrame,
        embedLayout: embedLayout,
        actionBarFrame: actionBarFrame,
        extraFrames: extraFrames)
    }
}

// MARK: - Feed Row Layout Engine

enum FeedRowLayoutEngine {
  /// The text's exact typographic height. Uses NSString drawing measurement, which is thread-safe
  /// and matches how `UILabel` lays out the same attributed string. When `maxLines` is set, CoreText
  /// clamps measurement to at most `maxLines` lines off the main actor.
  static func textHeight(_ text: NSAttributedString, width: CGFloat, maxLines: Int? = nil) -> CGFloat {
    guard text.length > 0, width > 0 else { return 0 }
    if let maxLines, maxLines > 0 {
      // Fast path for short clamped titles/descriptions: when a uniform font + paragraph style
      // covers the string and its character count plausibly fits within `maxLines`, measure once
      // with `boundingRect` and skip `CTFramesetter` whenever the height is strictly below the
      // minimum possible height of `maxLines + 1` lines. Long strings that are likely to overflow
      // go straight to `CTFramesetter` so they still perform at most two passes.
      var effectiveRange = NSRange()
      let attrs = text.attributes(at: 0, effectiveRange: &effectiveRange)
      var premeasuredFullHeight: CGFloat?
      if effectiveRange.length == text.length, let font = attrs[.font] as? UIFont,
         width >= font.pointSize * 2 {
        let maxPlausibleChars = Int(ceil(width / max(font.pointSize * 0.45, 1))) * maxLines
        if text.length <= maxPlausibleChars {
          let fullHeight = text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
          let para = attrs[.paragraphStyle] as? NSParagraphStyle
          var baseLine = font.lineHeight
          if let multiple = para?.lineHeightMultiple, multiple > 0, multiple < 1 {
            baseLine *= multiple
          }
          if let minH = para?.minimumLineHeight, minH > 0 {
            baseLine = max(baseLine, minH)
          }
          if let maxH = para?.maximumLineHeight, maxH > 0 {
            baseLine = min(baseLine, maxH)
          }
          let spacing = max(0, para?.lineSpacing ?? 0)
          let leadingMargin = max(0.5, max(0, font.leading) + 0.5)
          let minOverflowHeight = CGFloat(maxLines + 1) * baseLine + CGFloat(maxLines) * spacing - leadingMargin
          if fullHeight < minOverflowHeight {
            return fullHeight
          }
          premeasuredFullHeight = fullHeight
        }
      }

      let framesetter = CTFramesetterCreateWithAttributedString(text)
      let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 100_000), transform: nil)
      let frame = CTFramesetterCreateFrame(framesetter, CFRange(), path, nil)
      let rawLines = CTFrameGetLines(frame)
      let lineCount = CFArrayGetCount(rawLines)
      guard lineCount > 0 else { return 0 }
      if lineCount > maxLines {
        let lastLine = unsafeBitCast(CFArrayGetValueAtIndex(rawLines, maxLines - 1), to: CTLine.self)
        let range = CTLineGetStringRange(lastLine)
        var prefixLength = min(text.length, range.location + range.length)
        let nsString = text.string as NSString
        while prefixLength > 0 {
          let ch = nsString.character(at: prefixLength - 1)
          if ch == 0x0A || ch == 0x0D || ch == 0x20 || ch == 0x09 {
            prefixLength -= 1
          } else {
            break
          }
        }
        guard prefixLength > 0 else { return 0 }
        let prefix = text.attributedSubstring(from: NSRange(location: 0, length: prefixLength))
        return prefix.boundingRect(
          with: CGSize(width: width, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
      }
      if let premeasuredFullHeight {
        return premeasuredFullHeight
      }
    }
    let rect = text.boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    return rect.height
  }

  /// `value` rounded to the nearest whole pixel; a value halfway between two pixels rounds up when
  /// `tiesUp`, down otherwise.
  private static func nearestPixel(_ value: CGFloat, scale: CGFloat, tiesUp: Bool) -> CGFloat {
    let pixels = value * scale
    let rounded = tiesUp ? (pixels + 0.5 + 0.0001).rounded(.down) : (pixels - 0.5 - 0.0001).rounded(.up)
    return rounded / scale
  }

  /// `value` rounded up to a whole pixel; the tolerance keeps a value already on a pixel boundary.
  private static func pixelCeil(_ value: CGFloat, scale: CGFloat) -> CGFloat {
    ceil(value * scale - 0.0001) / scale
  }

  static func layout(_ input: FeedRowLayoutInput) -> FeedRowLayout {
    let m = FeedRowMetrics.self
    let t = input.typography
    let scale = input.displayScale
    let rowWidth = input.width
    // The lane the row's content occupies: the full width, or at most `maxContentWidth` centered
    // in it. Only the divider spans the whole row.
    let laneWidth = min(rowWidth, input.maxContentWidth ?? rowWidth)
    let laneX = (rowWidth - laneWidth) / 2

      var nextY = m.rowTop
      func nextBanner() -> CGRect {
        let frame = CGRect(
          x: laneX + m.rowHorizontal + m.repostBannerHorizontal, y: nextY,
          width: max(0, laneWidth - m.rowHorizontal * 2 - m.repostBannerHorizontal * 2),
          height: m.repostBannerHeight)
        nextY = frame.maxY + m.repostBannerBottom
        return frame
      }
      let repostBannerFrame = input.hasRepostBanner ? nextBanner() : nil
      let pinnedBannerFrame = input.hasPinnedBanner ? nextBanner() : nil

      func parentSection(_ post: FeedRowLayoutInput.ParentPostInput) -> FeedRowPostSectionLayout {
        layoutPostSection(
          originY: nextY, laneX: laneX, laneWidth: laneWidth, displayName: post.displayName, handle: post.handle,
          timeText: post.timeText, verificationSymbol: post.verificationSymbol, isAutomated: post.isAutomated,
          pronounSize: post.pronounSize, hasReplyIndicator: post.hasReplyIndicator, languageLine: post.languageLine,
          text: post.text, embed: post.embed, typography: t, scale: scale, extras: post.extras
        ).0
      }
      var earlierLayouts: [FeedRowEarlierLayout] = []
      for item in input.earlier {
        switch item {
        case .post(let post, let spacing):
          let section = parentSection(post)
          earlierLayouts.append(FeedRowEarlierLayout(section: section, threadLineFrame: threadLine(below: section)))
          nextY = section.postContainerFrame.maxY + spacing
        case .notice(let height, let spacing):
          let frame = CGRect(
            x: laneX + m.rowHorizontal, y: nextY, width: max(0, laneWidth - m.rowHorizontal * 2), height: height)
          earlierLayouts.append(FeedRowEarlierLayout(noticeFrame: frame))
          nextY = frame.maxY + spacing
        }
      }

      // Optional parent post (reply context) above the main post.
      let parentPostLayout = input.parentPost.map(parentSection)
      let threadLineFrame = parentPostLayout.flatMap(threadLine(below:))
      if let parentPostLayout { nextY = parentPostLayout.postContainerFrame.maxY + m.parentPostBottom }
      let postOriginY = nextY

    let (mainSection, rowBottom) = layoutPostSection(
      originY: postOriginY, laneX: laneX, laneWidth: laneWidth,
      displayName: input.displayName, handle: input.handle,
      timeText: input.timeText, verificationSymbol: input.verificationSymbol,
      isAutomated: input.isAutomated,
      pronounSize: input.pronounSize, hasReplyIndicator: input.hasReplyIndicator,
        languageLine: input.languageLine,
        text: input.text, embed: input.embed, typography: t, scale: scale,
        extras: input.extras, hasKnownLikers: input.hasKnownLikers)

    let height = pixelCeil(rowBottom + m.dividerHeight, scale: scale)
    let dividerTop = nearestPixel(rowBottom, scale: scale, tiesUp: false)
    let dividerBottom = min(
      height,
      max(dividerTop + 1 / scale, nearestPixel(rowBottom + m.dividerHeight, scale: scale, tiesUp: true)))
    let dividerFrame = CGRect(x: 0, y: dividerTop, width: rowWidth, height: dividerBottom - dividerTop)
    return FeedRowLayout(
      width: rowWidth, height: height,
      repostBannerFrame: repostBannerFrame,
      parentPostLayout: parentPostLayout,
      threadLineFrame: threadLineFrame,
      postContainerFrame: mainSection.postContainerFrame,
      avatarFrame: mainSection.avatarFrame,
      nameFrame: mainSection.nameFrame,
      badgeFrame: mainSection.badgeFrame,
      automationBadgeFrame: mainSection.automationBadgeFrame,
      pronounsFrame: mainSection.pronounsFrame,
      handleFrame: mainSection.handleFrame,
      timeFrame: mainSection.timeFrame,
      optionsButtonFrame: mainSection.optionsButtonFrame,
      replyIndicatorFrame: mainSection.replyIndicatorFrame,
      textFrame: mainSection.textFrame,
        languageLineFrame: mainSection.languageLineFrame,
      embedLayout: mainSection.embedLayout,
      actionBarFrame: mainSection.actionBarFrame,
        dividerFrame: dividerFrame,
        extraFrames: mainSection.extraFrames,
        pinnedBannerFrame: pinnedBannerFrame,
        earlierLayouts: earlierLayouts)
  }

    /// The line from under a post's avatar to the next post. Mirrors
    /// `AuthorAvatarColumn.parentPostIndicator`: it starts 6 pt below the avatar and reaches 3 pt into
    /// the gap below the post.
    private static func threadLine(below section: FeedRowPostSectionLayout) -> CGRect? {
      let metrics = FeedRowMetrics.self
      guard !section.extraFrames.replacesPost else { return nil }
      let top = section.avatarFrame.minY - metrics.avatarColumnInset
      let height = section.postContainerFrame.maxY - top - metrics.threadLineBottomTrim
      return CGRect(
        x: section.avatarFrame.midX - metrics.threadLineWidth / 2, y: top + metrics.threadLineTopOffset,
        width: metrics.threadLineWidth, height: max(0, height))
    }

    /// How wide a row's SwiftUI views are, by the place they stand in.
    static func leafWidth(_ slot: FeedRowLeafSlot, rowWidth: CGFloat, maxContentWidth: CGFloat?) -> CGFloat {
      let metrics = FeedRowMetrics.self
      let container = max(0, min(rowWidth, maxContentWidth ?? rowWidth) - metrics.rowHorizontal * 2)
      let content = max(
        0, container - metrics.avatarColumnInset * 2 - metrics.avatarColumnWidth - metrics.columnSpacing)
      return switch slot {
      case .post: container
      case .banner: max(0, container - metrics.headerHorizontal * 2)
      case .card, .gate, .labels: content
      case .topic: max(0, content - metrics.headerHorizontal * 2)
      case .embed: max(0, content - metrics.embedTrailing)
      }
    }

    static func knownLikersHeight(typography: FeedRowTypography) -> CGFloat {
      max(ControlHeight.minHitTarget, ceil(typography.caption.lineHeight) + Space.sm)
    }

    /// The width the pronouns get on the header line: their own, up to a share of the free room.
    private static func fittedPronounsWidth(_ size: CGSize?, room: CGFloat) -> CGFloat {
      size.map { min(ceil($0.width), max(0, room * 0.45)) } ?? 0
    }

    /// Stacks the views between the header and the text: the body gate, then the label chips.
    private static func bodyLeafFrames(
      _ extras: FeedRowSectionExtras, x leading: CGFloat, top: CGFloat, width: CGFloat
    ) -> (frames: [FeedRowLeafSlot: CGRect], bottom: CGFloat) {
      var frames: [FeedRowLeafSlot: CGRect] = [:]
      var bottom = top
      for slot in [FeedRowLeafSlot.gate, .labels] {
        guard let height = extras.leafHeights[slot], slot == .gate || !extras.concealsBody else { continue }
        let frame = CGRect(x: leading, y: bottom + Space.xs, width: width, height: height)
        frames[slot] = frame
        bottom = frame.maxY
      }
      return (frames, bottom)
    }

    private static func languageLineFrame(
      _ line: FeedRowLayoutInput.LanguageLineInput, below textFrame: CGRect, typography: FeedRowTypography,
      scale: CGFloat
    ) -> CGRect {
      let extraTop =
        line.showsTranslateIcon && line.originalText == nil ? FeedRowMetrics.translateLineExtraTop : 0
      return CGRect(
        x: textFrame.minX, y: textFrame.maxY + FeedRowMetrics.languageLineTop + extraTop, width: textFrame.width,
        height: languageLineLayout(line, width: textFrame.width, typography: typography, scale: scale).height)
    }

    /// Lays out one `PostView`-equivalent section starting at `originY` within the row's content lane.
    private static func layoutPostSection(
      originY: CGFloat,
      laneX: CGFloat,
      laneWidth: CGFloat,
      displayName: String,
      handle: String,
      timeText: String,
      verificationSymbol: String?,
      isAutomated: Bool,
      pronounSize: CGSize?,
      hasReplyIndicator: Bool,
      languageLine: FeedRowLayoutInput.LanguageLineInput?,
      text: NSAttributedString,
      embed: FeedRowEmbedLayoutInput?,
      typography t: FeedRowTypography,
      scale: CGFloat,
      extras: FeedRowSectionExtras = FeedRowSectionExtras(),
      hasKnownLikers: Bool = false
    ) -> (FeedRowPostSectionLayout, CGFloat) {
    let m = FeedRowMetrics.self
      let containerX = laneX + m.rowHorizontal
      let containerWidth = max(0, laneWidth - m.rowHorizontal * 2)
      var extraFrames = FeedRowSectionExtraFrames()
      let leafHeights = extras.leafHeights

      if let height = leafHeights[.post] {
        let frame = CGRect(x: containerX, y: originY + m.contentTop, width: containerWidth, height: height)
        extraFrames.leaves[.post] = frame
        return (
          noticeSection(
            frame: CGRect(x: containerX, y: originY, width: containerWidth, height: frame.maxY - originY),
            avatarFrame: .zero, extraFrames: extraFrames),
          frame.maxY
        )
      }
      let sectionOriginY = originY
      var originY = originY
      if let height = leafHeights[.banner] {
        let frame = CGRect(
          x: containerX + m.headerHorizontal, y: originY + m.contentTop,
          width: max(0, containerWidth - m.headerHorizontal * 2), height: height)
        extraFrames.leaves[.banner] = frame
        originY = frame.maxY
      }

    // The avatar is centered in its column, which sits inside the column's padding.
    let avatarX = laneX + m.rowHorizontal + m.avatarColumnInset + (m.avatarColumnWidth - m.avatarSize) / 2
    let avatarFrame = CGRect(
      x: avatarX, y: originY + m.avatarColumnInset, width: m.avatarSize, height: m.avatarSize)
    let contentX = laneX + m.rowHorizontal + m.avatarColumnInset * 2 + m.avatarColumnWidth + m.columnSpacing
    let contentWidth = max(0, laneX + laneWidth - m.rowHorizontal - contentX)
    let contentTop = originY + m.contentTop

      if let height = leafHeights[.card] {
        let frame = CGRect(x: contentX, y: contentTop, width: contentWidth, height: height)
        extraFrames.leaves[.card] = frame
        let bottom = max(frame.maxY + m.actionBarBottom, avatarFrame.maxY + m.avatarColumnInset)
        return (
          noticeSection(
            frame: CGRect(
              x: containerX, y: sectionOriginY, width: containerWidth, height: bottom - sectionOriginY),
            avatarFrame: avatarFrame, extraFrames: extraFrames),
          bottom
        )
      }

    // Header line: name [badge] [pronouns] [handle] · time ............ [options]
    // The line and the options button (the ellipsis glyph and its padding) are top-aligned inside
    // the header's horizontal padding; the header is as tall as the taller of the two.
    let headerX = contentX + m.headerHorizontal
    let optionsWidth = t.optionsGlyphSize.width + m.optionsGlyphPadding * 2
    let optionsHeight = t.optionsGlyphSize.height + m.optionsGlyphPadding * 2
    let optionsFrame = CGRect(
      x: contentX + contentWidth - m.headerHorizontal - optionsWidth, y: contentTop,
      width: optionsWidth, height: optionsHeight)
    let lineHeight = max(
      t.nameLine?.height(lines: 1) ?? t.name.lineHeight, t.metadataLine?.height(lines: 1) ?? t.metadata.lineHeight)
    let pronounsHeight = pronounSize.map { ceil($0.height) } ?? 0
    let headerLineHeight = pixelCeil(max(lineHeight, t.separatorLineHeight, pronounsHeight), scale: scale)
    let headerHeight = max(headerLineHeight, optionsHeight)
    let timeWidth = t.singleLineMetadataZeroKernWidth("·  " + timeText)
    let timeGap = m.headerSpacing
      var headerRight = optionsFrame.minX
      if let size = extras.readingTimeSize {
        let width = ceil(size.width)
        let frame = CGRect(x: headerRight - width, y: contentTop, width: width, height: ceil(size.height))
        extraFrames.readingTime = frame
        headerRight = frame.minX
      }
      let available = max(0, headerRight - m.headerSpacing - headerX - timeWidth - timeGap)
    let badgeSide = verificationSymbol == nil ? 0 : ceil(t.metadata.pointSize * 0.85)
    let badgeSpace = badgeSide > 0 ? badgeSide + 4 : 0
    let automationSide = isAutomated ? ceil(t.automationBadgeSide) : 0
    // Mirrors PostHeaderView: when displayName is non-empty the robot badge sits inside the name
    // HStack(spacing: 4) right after verificationBadge; when displayName is empty it sits after
    // the handle with `headerSpacing` (8pt).
    let leadingAutomationSpace = (!displayName.isEmpty && automationSide > 0) ? (automationSide + 4) : 0
    let trailingAutomationSpace = (displayName.isEmpty && automationSide > 0) ? (automationSide + m.headerSpacing) : 0

    // Mirrors PostHeaderView: the pronouns text renders inside the name HStack only when
    // displayName is non-empty.
      let pronounsWidth =
        displayName.isEmpty
        ? 0 : fittedPronounsWidth(pronounSize, room: available - badgeSpace - leadingAutomationSpace)
      let pronounsSpace = pronounsWidth > 0 ? pronounsWidth + m.pronounsSpacing : 0

    let nameWidth = min(
      t.singleLineNameWidth(displayName),
      max(0, available - badgeSpace - leadingAutomationSpace - pronounsSpace))
    let nameFrame = CGRect(x: headerX, y: contentTop, width: nameWidth, height: lineHeight)
    var cursor = nameFrame.maxX
    var badgeFrame: CGRect?
    if badgeSide > 0 {
      let badge = CGRect(x: cursor + 4, y: contentTop + (lineHeight - badgeSide) / 2, width: badgeSide, height: badgeSide)
      badgeFrame = badge
      cursor = badge.maxX
    }
    var automationBadgeFrame: CGRect?
    if !displayName.isEmpty, automationSide > 0 {
      let badge = CGRect(
        x: cursor + 4, y: contentTop + (lineHeight - automationSide) / 2,
        width: automationSide, height: automationSide)
      automationBadgeFrame = badge
      cursor = badge.maxX
    }
      // The header line view moves the pronouns label vertically onto the display name's baseline;
      // this frame gives its place along the line and reserves its height in the header.
    var pronounsFrame: CGRect?
    if let pronounSize, pronounsWidth > 0 {
      let pronounsH = ceil(pronounSize.height)
      let frame = CGRect(
        x: cursor + m.pronounsSpacing,
        y: contentTop + (max(lineHeight, pronounsH) - pronounsH) / 2,
        width: pronounsWidth,
        height: pronounsH)
      pronounsFrame = frame
      cursor = frame.maxX
    }
    // HandleFitLayout rule: full width if it fits, truncated if >= minimum, else hidden.
    let handleIdeal = t.singleLineHandleWidth(handle)
    let handleGap = displayName.isEmpty ? 0 : m.headerSpacing
    let handleRoom = available - trailingAutomationSpace - (cursor - headerX) - handleGap
    var handleFrame: CGRect?
    if handleRoom >= min(handleIdeal, m.minimumTruncatedHandleWidth) {
      let handleRect = CGRect(x: cursor + handleGap, y: contentTop, width: min(handleIdeal, handleRoom), height: lineHeight)
      handleFrame = handleRect
      cursor = handleRect.maxX
    }
    if displayName.isEmpty, automationSide > 0 {
      let gap = handleFrame != nil ? m.headerSpacing : 0
      let badge = CGRect(
        x: cursor + gap, y: contentTop + (lineHeight - automationSide) / 2,
        width: automationSide, height: automationSide)
      automationBadgeFrame = badge
      cursor = badge.maxX
    }
    let timeFrame = CGRect(x: cursor + timeGap, y: contentTop, width: timeWidth, height: lineHeight)

      var headerBottom = contentTop + headerHeight
      if let height = leafHeights[.topic] {
        let frame = CGRect(
          x: headerX, y: headerBottom + Space.hairline, width: max(0, contentWidth - m.headerHorizontal * 2),
          height: height)
        extraFrames.leaves[.topic] = frame
        headerBottom = frame.maxY
      }
      let replyIndicatorFrame: CGRect? =
        hasReplyIndicator
        ? CGRect(
          x: contentX + m.replyIndicatorLeading, y: headerBottom + m.replyIndicatorTop,
          width: max(0, contentWidth - m.replyIndicatorLeading - m.headerHorizontal),
          height: pixelCeil(t.replyLineHeight, scale: scale))
        : nil

      let bodyLeaves = bodyLeafFrames(
        extras, x: contentX, top: replyIndicatorFrame?.maxY ?? headerBottom, width: contentWidth)
      extraFrames.leaves.merge(bodyLeaves.frames) { _, new in new }
      let bodyTop = bodyLeaves.bottom

    let textWidth = max(0, contentWidth - m.textHorizontal * 2)
      let measuredTextHeight =
        extras.concealsBody ? 0 : pixelCeil(textHeight(text, width: textWidth), scale: scale)
    // A post without text has no text view: its padding is absent above and below the empty frame,
    // while the record text's own padding and the column spacing remain, as in the SwiftUI row.
    let missingTextInset = text.length > 0 ? 0 : m.textHorizontal
    let textFrame = CGRect(
        x: contentX + m.textHorizontal,
        y: extras.concealsBody ? bodyTop : bodyTop + m.textTop - missingTextInset,
      width: textWidth, height: measuredTextHeight)

      let hidesLanguageLine = extras.concealsBody || text.length == 0
      let languageLineFrame: CGRect? =
        hidesLanguageLine
        ? nil : languageLine.map { Self.languageLineFrame($0, below: textFrame, typography: t, scale: scale) }
      let textBottom = languageLineFrame.map { $0.maxY + m.languageLineBottom }
      let belowTextY =
        extras.concealsBody
        ? bodyTop + Space.xs : textBottom ?? textFrame.maxY + m.textBottom - missingTextInset
      let embedLayout: FeedRowEmbedLayout? =
        extras.concealsBody
        ? nil
        : embed.map {
          layoutEmbed(
            $0, origin: CGPoint(x: contentX, y: belowTextY), width: max(0, contentWidth - m.embedTrailing),
            typography: t, displayScale: scale)
        }
      let actionTop = embedLayout.map { $0.frame.maxY + m.embedToActionBar } ?? belowTextY

    let actionBarFrame = CGRect(x: contentX, y: actionTop, width: contentWidth, height: m.actionBarHeight)
      let likerHeight = hasKnownLikers ? FeedRowLayoutEngine.knownLikersHeight(typography: t) : 0
      let contentBottom = actionBarFrame.maxY + likerHeight + m.actionBarBottom
    let sectionBottom = max(contentBottom, avatarFrame.maxY + m.avatarColumnInset)
      let snappedSectionHeight = nearestPixel(
        max(0, sectionBottom - sectionOriginY), scale: scale, tiesUp: true)
    let postContainerFrame = CGRect(
        x: containerX,
        y: sectionOriginY,
        width: containerWidth,
      height: snappedSectionHeight)

      let section = FeedRowPostSectionLayout(
        postContainerFrame: postContainerFrame,
        avatarFrame: avatarFrame,
        nameFrame: nameFrame,
        badgeFrame: badgeFrame,
        automationBadgeFrame: automationBadgeFrame,
        pronounsFrame: pronounsFrame,
        handleFrame: handleFrame,
        timeFrame: timeFrame,
        optionsButtonFrame: optionsFrame,
        replyIndicatorFrame: replyIndicatorFrame,
        textFrame: textFrame,
        languageLineFrame: languageLineFrame,
        embedLayout: embedLayout,
        actionBarFrame: actionBarFrame,
        extraFrames: extraFrames)
      return (section, sectionBottom)
    }

    /// A section whose post, or everything beside its avatar, gave way to a SwiftUI view.
    private static func noticeSection(
      frame: CGRect, avatarFrame: CGRect, extraFrames: FeedRowSectionExtraFrames
    ) -> FeedRowPostSectionLayout {
      FeedRowPostSectionLayout(
        postContainerFrame: frame, avatarFrame: avatarFrame, nameFrame: .zero, badgeFrame: nil,
        automationBadgeFrame: nil, pronounsFrame: nil, handleFrame: nil, timeFrame: .zero,
        optionsButtonFrame: .zero, replyIndicatorFrame: nil, textFrame: .zero, languageLineFrame: nil,
        embedLayout: nil, actionBarFrame: .zero, extraFrames: extraFrames)
    }

    /// The frames of a language line's parts, in the line's own coordinates.
    struct LanguageLineLayout {
      let originalFrame: CGRect?
      let lineFrame: CGRect
      let error: TranslationErrorLayout?
      let height: CGFloat
    }

    /// The box of a failed translation, in the line's coordinates, and its parts, in the box's own. A
    /// button's frame is its touch area.
    struct TranslationErrorLayout {
      let frame: CGRect
      let iconFrame: CGRect
      let messageFrame: CGRect
      let retryFrame: CGRect
      let languageFrame: CGRect
    }

    /// The line wraps, as `Text` does in the SwiftUI row, so a large text size grows the row instead
    /// of cutting the language's name.
    static func languageLineLayout(
      _ line: FeedRowLayoutInput.LanguageLineInput, width: CGFloat, typography: FeedRowTypography, scale: CGFloat
    ) -> LanguageLineLayout {
      let metrics = FeedRowMetrics.self
      var bottom: CGFloat = 0
      var originalFrame: CGRect?
      if let original = line.originalText {
        let frame = CGRect(
          x: 0, y: 0, width: width, height: pixelCeil(textHeight(original, width: width), scale: scale))
        originalFrame = frame
        bottom = frame.maxY + metrics.translationSpacing + (line.showsTranslateIcon ? metrics.translateLineExtraTop : 0)
      }

      let lineHeight: CGFloat
      if line.showsTranslateIcon {
        let icon = typography.translateIconSize
        let labelWidth = max(0, width - icon.width - metrics.translateIconSpacing)
        lineHeight = max(icon.height, textHeight(line.text, width: labelWidth))
      } else {
        lineHeight = textHeight(line.text, width: width)
      }
      let lineFrame = CGRect(x: 0, y: bottom, width: width, height: pixelCeil(lineHeight, scale: scale))
      bottom = lineFrame.maxY

      let error = line.error.map {
        translationErrorLayout(
          $0, top: bottom + metrics.translationSpacing, width: width, typography: typography, scale: scale)
      }
      return LanguageLineLayout(
        originalFrame: originalFrame, lineFrame: lineFrame, error: error, height: error?.frame.maxY ?? bottom)
    }

    /// The box fills the width, as the SwiftUI banner does. Its buttons stand side by side, or one above
    /// the other at text sizes where they don't fit.
    private static func translationErrorLayout(
      _ error: FeedRowLayoutInput.TranslationErrorInput, top: CGFloat, width: CGFloat,
      typography: FeedRowTypography, scale: CGFloat
    ) -> TranslationErrorLayout {
      let padding = FeedRowMetrics.translationErrorPadding
      let spacing = FeedRowMetrics.translationErrorSpacing
      let contentWidth = max(0, width - padding * 2)

      let icon = typography.translationErrorIconSize
      let iconFrame = CGRect(
        x: padding, y: padding + max(0, (typography.caption.lineHeight - icon.height) / 2),
        width: icon.width, height: icon.height)
      let messageX = iconFrame.maxX + spacing
      let messageWidth = max(0, width - padding - messageX)
      let messageFrame = CGRect(
        x: messageX, y: padding, width: messageWidth,
        height: pixelCeil(textHeight(error.message, width: messageWidth), scale: scale))

      let retry = capsuleTouchSize(for: error.retryTitle, maxWidth: contentWidth)
      let language = capsuleTouchSize(for: error.languageTitle, maxWidth: contentWidth)
      let retryFrame = CGRect(
        origin: CGPoint(x: padding, y: max(iconFrame.maxY, messageFrame.maxY) + spacing), size: retry)
      let fitsInRow = retry.width + spacing + language.width <= contentWidth
      let languageOrigin =
        fitsInRow
        ? CGPoint(x: retryFrame.maxX + spacing, y: retryFrame.minY) : CGPoint(x: padding, y: retryFrame.maxY)
      let languageFrame = CGRect(origin: languageOrigin, size: language)

      let height = max(retryFrame.maxY, languageFrame.maxY) + padding
      return TranslationErrorLayout(
        frame: CGRect(x: 0, y: top, width: width, height: pixelCeil(height, scale: scale)),
        iconFrame: iconFrame, messageFrame: messageFrame, retryFrame: retryFrame, languageFrame: languageFrame)
    }

    /// Height of the visible capsule around a small button's words.
    static func capsuleHeight(for title: NSAttributedString) -> CGFloat {
      max(ControlHeight.sm, ceil(title.size().height) + Space.sm)
    }

    private static func capsuleTouchSize(for title: NSAttributedString, maxWidth: CGFloat) -> CGSize {
      let side = ControlHeight.minHitTarget
      return CGSize(
        width: min(maxWidth, max(side, ceil(title.size().width) + Space.md * 2)),
        height: max(side, capsuleHeight(for: title)))
    }

  // MARK: - Embed Layouts

    private static func layoutEmbed(
      _ input: FeedRowEmbedLayoutInput,
      origin: CGPoint,
      width: CGFloat,
      typography: FeedRowTypography,
      displayScale: CGFloat
    ) -> FeedRowEmbedLayout {
      /// A quoted post's card, under the media frame if the post has any.
      func card(
        _ quote: FeedRowEmbedLayoutInput.QuoteInput, below media: CGRect? = nil
      ) -> FeedRowEmbedLayout.QuoteLayout {
        let top = media.map { $0.maxY + FeedRowMetrics.recordWithMediaSpacing } ?? origin.y
        return layoutQuote(
          quote, origin: CGPoint(x: origin.x, y: top), width: width, typography: typography,
          displayScale: displayScale)
      }
      func link(_ external: FeedRowEmbedLayoutInput.ExternalInput) -> FeedRowEmbedLayout.ExternalLayout {
        layoutExternal(external, origin: origin, width: width, typography: typography, displayScale: displayScale)
      }
      func frame(height: CGFloat) -> CGRect {
        CGRect(x: origin.x, y: origin.y, width: max(0, width), height: max(0, height))
      }

      switch input {
      case .images(let aspectRatio, let count):
        return .images(layoutImages(origin: origin, width: width, aspectRatio: aspectRatio, count: count))
      case .external(let external):
        return .external(link(external))
      case .quote(let quote):
        return .quote(card(quote))
      case .recordWithMedia(let mediaAspectRatio, let mediaCount, let quote):
        let media = layoutImages(origin: origin, width: width, aspectRatio: mediaAspectRatio, count: mediaCount)
        return .recordWithMedia(media: media, quote: card(quote, below: media.frame))
      case .video(let aspectRatio, let maximumHeight):
        return .video(
          layoutVideo(origin: origin, width: width, aspectRatio: aspectRatio, maximumHeight: maximumHeight))
      case .recordWithVideo(let videoAspectRatio, let maximumHeight, let quote):
        let video = layoutVideo(
          origin: origin, width: width, aspectRatio: videoAspectRatio, maximumHeight: maximumHeight)
        return .recordWithVideo(videoFrame: video, quote: card(quote, below: video))
      case .recordWithExternal(let external, let quote):
        let external = link(external)
        return .recordWithExternal(external: external, quote: card(quote, below: external.frame))
      case .galleryCarousel(let height):
        return .galleryCarousel(frame(height: height))
      case .recordWithGallery(let galleryHeight, let quote):
        let gallery = frame(height: galleryHeight)
        return .recordWithGallery(galleryFrame: gallery, quote: card(quote, below: gallery))
      case .leaf(let height, let quote):
        let leaf = frame(height: height)
        return .leaf(leaf, quote: quote.map { card($0, below: leaf) })
      }
    }

    /// Mirrors `PostVideoEmbedContent` / `ModernVideoPlayerView`: aspect ratio clamped to `3:4...2:1`.
    /// With a `maximumHeight`, mirrors `ExternalEmbedView`'s GIF instead: its own aspect ratio, in the
    /// middle of the row when the height leaves it narrower.
    static func layoutVideo(
      origin: CGPoint, width: CGFloat, aspectRatio: CGFloat, maximumHeight: CGFloat? = nil
    ) -> CGRect {
    let safeWidth = max(0, width)
      if let maximumHeight {
        let ratio = max(aspectRatio, 0.1)
        let height = min(safeWidth / ratio, max(0, maximumHeight))
        let fittedWidth = min(safeWidth, height * ratio)
        return CGRect(x: origin.x + (safeWidth - fittedWidth) / 2, y: origin.y, width: fittedWidth, height: height)
      }
    let safeRatio = min(max(aspectRatio, 0.75), 2.0)
    let height = safeWidth > 0 ? safeWidth / safeRatio : 0
    return CGRect(x: origin.x, y: origin.y, width: safeWidth, height: height)
  }

  /// Mirrors `ViewImageGridView`: `aspectRatio` fit height and `Space.hairline` (2pt) grid gaps.
  static func layoutImages(
    origin: CGPoint, width: CGFloat, aspectRatio: CGFloat, count: Int
  ) -> FeedRowEmbedLayout.ImagesLayout {
    let safeWidth = max(0, width)
    let safeRatio = max(aspectRatio, 0.1)
    let height = safeWidth > 0 ? safeWidth / safeRatio : 0
    let frame = CGRect(x: origin.x, y: origin.y, width: safeWidth, height: height)
    let gap = Space.hairline
    let clampedCount = min(max(count, 0), 4)
    var slots: [CGRect] = []
    slots.reserveCapacity(clampedCount)

    switch clampedCount {
    case 1:
      slots.append(CGRect(x: 0, y: 0, width: safeWidth, height: height))
    case 2:
      let halfW = max(0, (safeWidth - gap) / 2)
      slots.append(CGRect(x: 0, y: 0, width: halfW, height: height))
      slots.append(CGRect(x: halfW + gap, y: 0, width: max(0, safeWidth - halfW - gap), height: height))
    case 3:
      let halfW = max(0, (safeWidth - gap) / 2)
      let halfH = max(0, (height - gap) / 2)
      slots.append(CGRect(x: 0, y: 0, width: halfW, height: height))
      slots.append(CGRect(x: halfW + gap, y: 0, width: max(0, safeWidth - halfW - gap), height: halfH))
      slots.append(CGRect(
        x: halfW + gap, y: halfH + gap,
        width: max(0, safeWidth - halfW - gap), height: max(0, height - halfH - gap)))
    case 4:
      let halfW = max(0, (safeWidth - gap) / 2)
      let halfH = max(0, (height - gap) / 2)
      let rightW = max(0, safeWidth - halfW - gap)
      let bottomH = max(0, height - halfH - gap)
      slots.append(CGRect(x: 0, y: 0, width: halfW, height: halfH))
      slots.append(CGRect(x: halfW + gap, y: 0, width: rightW, height: halfH))
      slots.append(CGRect(x: 0, y: halfH + gap, width: halfW, height: bottomH))
      slots.append(CGRect(x: halfW + gap, y: halfH + gap, width: rightW, height: bottomH))
    default:
      break
    }

    return FeedRowEmbedLayout.ImagesLayout(frame: frame, slotFrames: slots)
  }

  /// Mirrors `ExternalEmbedView.linkCardContent()` (`VStack(spacing: 4)` inside `.padding(4)`).
    private static func layoutExternal(
      _ input: FeedRowEmbedLayoutInput.ExternalInput,
      origin: CGPoint,
      width: CGFloat,
      typography: FeedRowTypography,
      displayScale: CGFloat
    ) -> FeedRowEmbedLayout.ExternalLayout {
    let m = FeedRowMetrics.self
    let pad = m.externalCardPadding
    let innerWidth = max(0, width - pad * 2)
    var cursorY = pad

    let thumbnailFrame: CGRect?
    let noThumbIconFrame: CGRect?
    let noThumbAuthorityFrame: CGRect?

    if input.hasThumbnail {
      let thumbH = innerWidth > 0 ? innerWidth / m.externalThumbAspectRatio : 0
      thumbnailFrame = CGRect(x: pad, y: cursorY, width: innerWidth, height: thumbH)
      noThumbIconFrame = nil
      noThumbAuthorityFrame = nil
      cursorY += thumbH
    } else {
      thumbnailFrame = nil
      let headerPad = m.externalDetailsPadding
      let iconSize = m.externalNoThumbIconSize
      let textX = pad + headerPad + iconSize + m.externalNoThumbSpacing
      let textW = max(0, innerWidth - headerPad * 2 - iconSize - m.externalNoThumbSpacing)
      let authH = pixelCeil(textHeight(input.authorityText, width: textW), scale: displayScale)
      let rowH = max(iconSize, authH)
      noThumbIconFrame = CGRect(
        x: pad + headerPad, y: cursorY + headerPad + (rowH - iconSize) / 2,
        width: iconSize, height: iconSize)
      noThumbAuthorityFrame = CGRect(
        x: textX, y: cursorY + headerPad + (rowH - authH) / 2,
        width: textW, height: authH)
      cursorY += headerPad + rowH + headerPad
    }

    // VStack spacing between thumbnailImageContent and linkDetails.
    cursorY += m.externalCardInnerSpacing

    // linkDetails: VStack(alignment: .leading, spacing: 4) inside .padding(8) (4 + 8 = 12pt total inset).
    let detailsPad = m.externalDetailsPadding
    let detailsTextX = pad + detailsPad
    let detailsTextW = max(0, innerWidth - detailsPad * 2)
    cursorY += detailsPad

    var titleFrame: CGRect?
    var descriptionFrame: CGRect?

    if let titleText = input.titleText, titleText.length > 0 {
      let titleH = pixelCeil(textHeight(titleText, width: detailsTextW, maxLines: 3), scale: displayScale)
      titleFrame = CGRect(x: detailsTextX, y: cursorY, width: detailsTextW, height: titleH)
      cursorY += titleH
    }
    if let descText = input.descriptionText, descText.length > 0 {
      if titleFrame != nil { cursorY += m.externalCardInnerSpacing }
      let descH = pixelCeil(textHeight(descText, width: detailsTextW, maxLines: 2), scale: displayScale)
      descriptionFrame = CGRect(x: detailsTextX, y: cursorY, width: detailsTextW, height: descH)
      cursorY += descH
    }
      var playLineFrame: CGRect?
      if let playText = input.playText {
        if titleFrame != nil || descriptionFrame != nil { cursorY += m.externalCardInnerSpacing }
        cursorY += m.externalPlayLineTop
        let icon = typography.playIconSize
        let labelW = max(0, detailsTextW - icon.width - m.externalPlayIconSpacing)
        let lineH = pixelCeil(max(icon.height, textHeight(playText, width: labelW)), scale: displayScale)
        playLineFrame = CGRect(x: detailsTextX, y: cursorY, width: detailsTextW, height: lineH)
        cursorY += lineH
      }

    cursorY += detailsPad + pad
    let frame = CGRect(x: origin.x, y: origin.y, width: width, height: cursorY)
    return FeedRowEmbedLayout.ExternalLayout(
      frame: frame,
      thumbnailFrame: thumbnailFrame,
      noThumbIconFrame: noThumbIconFrame,
      noThumbAuthorityFrame: noThumbAuthorityFrame,
      titleFrame: titleFrame,
        descriptionFrame: descriptionFrame,
        playLineFrame: playLineFrame)
  }

    /// Mirrors `RecordEmbedView.quotedPostView` (feed compact card with `Radius.lg`, inside
    /// `quotedPostPadding(for:)`: 8pt with media, 12pt for text alone).
  private static func layoutQuote(
    _ input: FeedRowEmbedLayoutInput.QuoteInput,
    origin: CGPoint,
    width: CGFloat,
    typography: FeedRowTypography,
    displayScale: CGFloat
  ) -> FeedRowEmbedLayout.QuoteLayout {
    let m = FeedRowMetrics.self
      let pad = input.isTextOnly ? m.textOnlyQuoteCardPadding : m.quoteCardPadding
    let innerWidth = max(0, width - pad * 2)

    // Author header row: HStack(spacing: 8) { 20pt avatar; PostHeaderView.textScale(.secondary); Spacer() }
    let qLineHeight = max(
      typography.quoteNameLine?.height(lines: 1) ?? typography.quoteName.lineHeight,
      typography.quoteMetadataLine?.height(lines: 1) ?? typography.quoteMetadata.lineHeight)
    let qHeaderTextHeight = pixelCeil(max(qLineHeight, typography.quoteSeparatorLineHeight), scale: displayScale)
    let headerRowHeight = max(m.quoteAvatarSize, qHeaderTextHeight)

    let avatarY = pad + (headerRowHeight - m.quoteAvatarSize) / 2
    let avatarFrame = CGRect(x: pad, y: avatarY, width: m.quoteAvatarSize, height: m.quoteAvatarSize)

    let headerTextX = avatarFrame.maxX + m.quoteHeaderSpacing
    let headerTextY = pad + (headerRowHeight - qHeaderTextHeight) / 2
    let headerWidth = max(0, pad + innerWidth - headerTextX)
    let headerFrame = CGRect(x: headerTextX, y: headerTextY, width: headerWidth, height: qHeaderTextHeight)

    let timeWidth = typography.singleLineQuoteMetadataZeroKernWidth("·  " + input.timeText)
    let timeGap = m.headerSpacing
    let available = max(0, pad + innerWidth - headerTextX - timeWidth - timeGap)
    let badgeSide = input.verificationSymbol == nil ? 0 : ceil(typography.quoteMetadata.pointSize * 0.85)
    let badgeSpace = badgeSide > 0 ? badgeSide + 4 : 0
    let automationSide = input.isAutomated ? ceil(typography.automationBadgeSide) : 0
    let leadingAutoSpace = (!input.displayName.isEmpty && automationSide > 0) ? (automationSide + 4) : 0
    let trailingAutoSpace = (input.displayName.isEmpty && automationSide > 0) ? (automationSide + m.headerSpacing) : 0
    let nameWidth = min(
      typography.singleLineQuoteNameWidth(input.displayName),
      max(0, available - badgeSpace - leadingAutoSpace))
    let nameFrame = CGRect(x: headerTextX, y: headerTextY, width: nameWidth, height: qLineHeight)
    var cursorX = nameFrame.maxX
    var badgeFrame: CGRect?
    if badgeSide > 0 {
      let badge = CGRect(
        x: cursorX + 4, y: headerTextY + (qLineHeight - badgeSide) / 2, width: badgeSide, height: badgeSide)
      badgeFrame = badge
      cursorX = badge.maxX
    }
    var automationBadgeFrame: CGRect?
    if !input.displayName.isEmpty, automationSide > 0 {
      let badge = CGRect(
        x: cursorX + 4, y: headerTextY + (qLineHeight - automationSide) / 2,
        width: automationSide, height: automationSide)
      automationBadgeFrame = badge
      cursorX = badge.maxX
    }
    let handleIdeal = typography.singleLineQuoteHandleWidth(input.handle)
    let handleGap = input.displayName.isEmpty ? 0 : m.headerSpacing
    let handleRoom = available - trailingAutoSpace - (cursorX - headerTextX) - handleGap
    var handleFrame: CGRect?
    if handleRoom >= min(handleIdeal, m.minimumTruncatedHandleWidth) {
      let handle = CGRect(
        x: cursorX + handleGap, y: headerTextY, width: min(handleIdeal, handleRoom), height: qLineHeight)
      handleFrame = handle
      cursorX = handle.maxX
    }
    if input.displayName.isEmpty, automationSide > 0 {
      let gap = handleFrame != nil ? m.headerSpacing : 0
      let badge = CGRect(
        x: cursorX + gap, y: headerTextY + (qLineHeight - automationSide) / 2,
        width: automationSide, height: automationSide)
      automationBadgeFrame = badge
      cursorX = badge.maxX
    }
    let timeFrame = CGRect(x: cursorX + timeGap, y: headerTextY, width: timeWidth, height: qLineHeight)

    var cursorY = pad + headerRowHeight

    let textFrame: CGRect?
    if let quoteText = input.text, quoteText.length > 0 {
      cursorY += m.quoteCardSpacing
      let textH = pixelCeil(textHeight(quoteText, width: innerWidth), scale: displayScale)
      textFrame = CGRect(x: pad, y: cursorY, width: innerWidth, height: textH)
      cursorY += textH
    } else {
      textFrame = nil
    }

    let imagesLayout: FeedRowEmbedLayout.ImagesLayout?
    let externalLayout: FeedRowEmbedLayout.ExternalLayout?
    let videoFrame: CGRect?
      var galleryFrame: CGRect?
    if let aspectRatio = input.mediaAspectRatio, input.mediaCount > 0 {
      cursorY += m.quoteCardSpacing + m.quoteNestedMediaTopPadding
      let nested = layoutImages(
        origin: CGPoint(x: pad, y: cursorY), width: innerWidth, aspectRatio: aspectRatio, count: input.mediaCount)
      imagesLayout = nested
      externalLayout = nil
      videoFrame = nil
      cursorY = nested.frame.maxY
    } else if let extInput = input.external {
      cursorY += m.quoteCardSpacing + m.quoteNestedMediaTopPadding
      let nested = layoutExternal(
          extInput, origin: CGPoint(x: pad, y: cursorY), width: innerWidth, typography: typography,
          displayScale: displayScale)
      imagesLayout = nil
      externalLayout = nested
      videoFrame = nil
      cursorY = nested.frame.maxY
    } else if let videoRatio = input.videoAspectRatio {
      cursorY += m.quoteCardSpacing + m.quoteNestedMediaTopPadding
      let nested = layoutVideo(origin: CGPoint(x: pad, y: cursorY), width: innerWidth, aspectRatio: videoRatio)
      imagesLayout = nil
      externalLayout = nil
      videoFrame = nested
      cursorY = nested.maxY
      } else if let galleryHeight = input.galleryHeight {
        cursorY += m.quoteCardSpacing + m.quoteNestedMediaTopPadding
        let nested = CGRect(x: pad, y: cursorY, width: innerWidth, height: max(0, galleryHeight))
        imagesLayout = nil
        externalLayout = nil
        videoFrame = nil
        galleryFrame = nested
        cursorY = nested.maxY
    } else {
      imagesLayout = nil
      externalLayout = nil
      videoFrame = nil
    }

      var staleChipFrame: CGRect?
      if input.hasStaleQuote {
        cursorY += m.quoteCardSpacing
        let cidDiffHeight = max(
          ControlHeight.minHitTarget,
          pixelCeil(typography.quoteMetadata.lineHeight * 2 + Space.md, scale: displayScale)
        )
        let chipHeight: CGFloat =
          input.showsStaleQuoteCIDDiff
          ? cidDiffHeight
          : ControlHeight.minHitTarget
        staleChipFrame = CGRect(x: pad, y: cursorY, width: innerWidth, height: chipHeight)
        cursorY += chipHeight
      }

    let totalHeight = cursorY + pad
    let frame = CGRect(x: origin.x, y: origin.y, width: width, height: totalHeight)
    return FeedRowEmbedLayout.QuoteLayout(
      frame: frame,
      avatarFrame: avatarFrame,
      headerFrame: headerFrame,
      nameFrame: nameFrame,
      badgeFrame: badgeFrame,
      automationBadgeFrame: automationBadgeFrame,
      handleFrame: handleFrame,
      timeFrame: timeFrame,
      textFrame: textFrame,
      imagesLayout: imagesLayout,
      externalLayout: externalLayout,
        videoFrame: videoFrame,
        galleryFrame: galleryFrame,
        staleChipFrame: staleChipFrame)
  }
}
#endif
