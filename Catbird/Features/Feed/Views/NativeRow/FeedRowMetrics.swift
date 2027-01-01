#if os(iOS)
import CoreGraphics

// MARK: - Feed Row Metrics

/// Geometry of the SwiftUI feed row, mirrored for native rows. Sources:
/// EnhancedFeedPost.swift:181-182, PostView.swift AuthorAvatarColumn / PostContentLayout,
/// PostHeaderView.swift:39-41, FeedActionBar.height, FeedPostRow divider.
enum FeedRowMetrics {
  static let rowTop: CGFloat = 9            // EnhancedFeedPost .padding(.top, baseUnit * 3)
  static let rowHorizontal: CGFloat = 4.5   // EnhancedFeedPost .padding(.horizontal, baseUnit * 1.5)
  static let avatarSize: CGFloat = 48       // ThreadReplyGeometry.linearAvatarSize
  /// The avatar column's frame; the avatar is centered in it (`AuthorAvatarColumn` `.frame(width:)`).
  static let avatarColumnWidth: CGFloat = avatarSize + 6
  static let avatarColumnInset: CGFloat = 3 // AuthorAvatarColumn horizontal and top padding
  static let columnSpacing: CGFloat = 3     // tight feed column gutter
  static let contentTop: CGFloat = 3        // postContentColumn .padding(.top, baseUnit)
  static let headerHorizontal: CGFloat = 3  // postHeader .padding(.horizontal, baseUnit)
  static let headerSpacing: CGFloat = 8     // PostHeaderView.spacing
  static let minimumTruncatedHandleWidth: CGFloat = 56
  /// Gap before the plain pronouns text inside `PostHeaderView`'s name HStack (`spacing: 4`).
  static let pronounsSpacing: CGFloat = 4
  /// "In reply to @handle" indicator below `postHeader` (`PostView.baseUnit = 3`).
  static let replyIndicatorTop: CGFloat = 3
  static let replyIndicatorLeading: CGFloat = 3
  static let replyIndicatorSpacing: CGFloat = 3
  /// Padding around the options ellipsis glyph (`postOptionsGlyph` `.padding(baseUnit * 3)`). The
  /// padded glyph is the options button, so the header is at least the glyph plus twice this.
  static let optionsGlyphPadding: CGFloat = 9
  /// Header to text: postContentColumn VStack spacing (3) + PostRecordText top padding (3) +
  /// TappableTextView padding (3).
  static let textTop: CGFloat = 3 + 3 + 3
  /// Text to action bar: TappableTextView padding (3) + PostRecordText bottom padding (3) +
  /// postContentColumn VStack spacing (3).
  static let textBottom: CGFloat = 3 + 3 + 3
  /// TappableTextView padding(3) on every side. A post without text has no text view, so this
  /// inset is absent above and below its (empty) text frame.
  static let textHorizontal: CGFloat = 3
    /// Text to language line: TappableTextView padding (3) + `Post`'s VStack spacing (`Space.sm`).
    static let languageLineTop: CGFloat = 3 + Space.sm
    /// The extra space above "Translate from" (`Post.inlineTranslationRow` `.padding(.top, Space.xs)`).
    static let translateLineExtraTop: CGFloat = Space.xs
    /// Language line to action bar: PostRecordText bottom padding (3) + postContentColumn VStack
    /// spacing (3). The line itself has no padding below it.
    static let languageLineBottom: CGFloat = 3 + 3
    /// Between the globe and "Translate from" (`HStack(spacing: Space.xs)`).
    static let translateIconSpacing: CGFloat = Space.xs
    /// Between a translated post's original words, the line and the reason a translation failed
    /// (`Post`'s VStack spacing).
    static let translationSpacing: CGFloat = 6
    /// Around what the box of a failed translation holds, and between its parts
    /// (`PostTranslationErrorBanner`).
    static let translationErrorPadding: CGFloat = Space.sm
    static let translationErrorSpacing: CGFloat = Space.sm
    static let translationErrorSymbol = "exclamationmark.triangle.fill"
  static let actionBarHeight: CGFloat = 45   // FeedActionBar.height
  static let actionBarBottom: CGFloat = 3
  static let dividerHeight: CGFloat = 0.5
  /// Default reference content width in a regular horizontal size class at 17pt normal body (`596pt`).
  /// Live rows compute font-relative widths via `regularWidthContent(for:lineSpacingMultiplier:)`.
  static let maxRegularWidthContent: CGFloat = Measure.width(
    for: .feed,
    bodyPointSize: Typography.Size.body
  )

  /// Font-relative content width for a regular horizontal size class, matching SwiftUI's
  /// `.catbirdMeasure(.feed)` pixel-for-pixel.
  static func regularWidthContent(
    for bodyPointSize: CGFloat,
    lineSpacingMultiplier: CGFloat = 1.0
  ) -> CGFloat {
    Measure.width(
      for: .feed,
      bodyPointSize: bodyPointSize,
      lineSpacingMultiplier: lineSpacingMultiplier
    )
  }

  // MARK: - Repost Banner (EnhancedFeedPost.FeedRepostHeader)

  static let repostBannerHeight: CGFloat = 24       // baseUnit * 8
  static let repostBannerHorizontal: CGFloat = 6    // baseUnit * 2
  static let repostBannerBottom: CGFloat = 6        // baseUnit * 2
    static let repostBannerLeadInset: CGFloat = Space.xs  // RepostHeaderView .padding(.leading, Space.xs)

  // MARK: - Embeds (PostModeratedBody / PostEmbed)

  static let embedTrailing: CGFloat = 6             // PostView.baseUnit * 2
  static let embedBottom: CGFloat = 3               // PostView.baseUnit
  /// Bottom of embed to top of action bar: embedBottom (3) + postContentColumn VStack spacing (3).
  static let embedToActionBar: CGFloat = 3 + 3

  // MARK: - External Link Card (ExternalEmbedView.linkCardContent)

  static let externalCardPadding: CGFloat = Space.xs        // 4pt (12 - 4 = 8pt thumb; nested 8 - 4 = 4pt thumb)
  static let externalCardInnerSpacing: CGFloat = Space.xs   // 4pt
    /// The "Play on" line's own padding above, and the gap after its icon.
    static let externalPlayLineTop: CGFloat = Space.hairline
    static let externalPlayIconSpacing: CGFloat = Space.xs
    /// The glass circle over a playable link's thumbnail, the same at every text size.
    static let externalPlayBadgeSide: CGFloat = ControlHeight.lg
  static let externalThumbAspectRatio: CGFloat = 1.91
  static let externalNoThumbIconSize: CGFloat = 20
  static let externalNoThumbSpacing: CGFloat = Space.sm     // 8pt
  static let externalDetailsPadding: CGFloat = Space.sm     // 8pt (4 + 8 = 12pt total text inset)

  // MARK: - Quote Post Card (RecordEmbedView.quotedPostView)

  static let quoteCardPadding: CGFloat = Space.sm           // 8pt (Radius.lg 16pt - 8pt = Radius.sm 8pt nested embed)
    static let textOnlyQuoteCardPadding: CGFloat = Space.md  // 12pt
  static let quoteCardSpacing: CGFloat = Space.sm           // 8pt
  static let quoteAvatarSize: CGFloat = 20
  static let quoteHeaderSpacing: CGFloat = Space.sm         // 8pt
  static let quoteNestedMediaTopPadding: CGFloat = Space.xs // 4pt

  // MARK: - Record With Media (PostEmbed.recordWithMediaEmbed)

  static let recordWithMediaSpacing: CGFloat = 8

  // MARK: - Reply Context Parent Post (EnhancedFeedPost.FeedStandardThread + AuthorAvatarColumn)

  static let parentPostBottom: CGFloat = 6                         // EnhancedFeedPost.baseUnit * 2
  static let threadLineWidth: CGFloat = 2                          // AuthorAvatarColumn.parentPostIndicator
  static let threadLineTopOffset: CGFloat = avatarSize + avatarColumnInset * 3    // 48 + 9 = 57
  static let threadLineBottomTrim: CGFloat = avatarSize + avatarColumnInset * 2   // 48 + 6 = 54
}
#endif
