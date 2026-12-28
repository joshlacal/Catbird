#if os(iOS)
  import UIKit

  @testable import Catbird

  extension FeedRowTypography {
    /// The typography of rows drawn in these fonts under `fontManager`'s spacing settings: the hosted
    /// row's line spacing and tracking, and at "Tight" the constant line height of every line.
    /// `generationKey` must change whenever the fonts or settings do.
    @MainActor
    init(
      body: UIFont, name: UIFont, metadata: UIFont, fontManager: FontManager, contentSize: UIContentSizeCategory,
      generationKey: Int
    ) {
      let lineHeightFactor = fontManager.lineHeightFactor
      let lineMult = fontManager.lineSpacingMultiplier
      self.init(
        body: body, name: name, metadata: metadata, playIcon: Self.environmentFont(contentSize: contentSize),
        bodyLineSpacing: Self.bodyLineSpacing(fontManager: fontManager),
        subheadlineLineSpacing: max(0, Typography.Size.subheadline * (lineMult - 1.0)) * lineMult,
        captionLineSpacing: max(0, Typography.Size.caption * (lineMult - 1.0)) * lineMult,
        bodyLine: lineHeightFactor.map { .resolve(font: body, factor: $0) },
        nameLine: lineHeightFactor.map { .resolve(font: name, factor: $0) },
        metadataLine: lineHeightFactor.map { .resolve(font: metadata, factor: $0) },
        lineHeightFactor: lineHeightFactor,
        kerning: fontManager.letterSpacingValue,
        optionsGlyphSize: Self.optionsGlyphSize(contentSize: contentSize),
        separatorLineHeight: Self.separatorLineHeight(contentSize: contentSize, lineHeightFactor: lineHeightFactor),
        quoteSeparatorLineHeight: Self.quoteSeparatorLineHeight(
          contentSize: contentSize, lineHeightFactor: lineHeightFactor),
        automationBadgeSide: Self.automationBadgeSide(contentSize: contentSize),
        generationKey: generationKey,
        fontManager: fontManager)
    }
  }
#endif
