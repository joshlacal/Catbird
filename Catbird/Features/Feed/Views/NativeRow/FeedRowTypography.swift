#if os(iOS)
import Synchronization
import UIKit

// MARK: - SF Symbol Cache

/// Caches configured SF Symbol `UIImage`s for native feed row glyphs (verification badges,
/// repost/reply icons) so vector glyph lookup and rasterization occur once per process instead
/// of per dequeued cell.
@MainActor
enum NativeRowSymbolCache {
    private struct PointSizeKey: Hashable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let name: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let pointSize: CGFloat
      // periphery:ignore - used by synthesized Hashable conformance.
      let weight: UIImage.SymbolWeight
    }

    private struct FontKey: Hashable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let name: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let font: UIFont
      // periphery:ignore - used by synthesized Hashable conformance.
      let scale: UIImage.SymbolScale
    }

  private static var byPointSize: [PointSizeKey: UIImage] = [:]
  private static var byFont: [FontKey: UIImage] = [:]
  private static var automationBadges: [Int: UIImage] = [:]

  /// Renders the monochrome `RobotHeadShape` (`VerificationBadgeView.swift`) as a template `UIImage`
  /// cached once per half-point side length so automated-account rows stay pure UIKit.
  static func automationBadgeImage(side: CGFloat) -> UIImage {
    let resolvedSide = max(1, side)
    let key = Int((resolvedSide * 2).rounded())
    if let hit = automationBadges[key] { return hit }
    let size = CGSize(width: resolvedSide, height: resolvedSide)
    let renderer = UIGraphicsImageRenderer(size: size)
    let rendered = renderer.image { context in
      let cg = context.cgContext
      func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x * resolvedSide, y: y * resolvedSide, width: w * resolvedSide, height: h * resolvedSide)
      }
      let path = CGMutablePath()
      path.addRoundedRect(
        in: box(0.17, 0.30, 0.66, 0.58),
        cornerWidth: resolvedSide * 0.12,
        cornerHeight: resolvedSide * 0.12)
      path.addRect(box(0.46, 0.17, 0.08, 0.13))
      path.addEllipse(in: box(0.43, 0.03, 0.14, 0.14))
      path.addRoundedRect(
        in: box(0.04, 0.46, 0.13, 0.24),
        cornerWidth: resolvedSide * 0.04,
        cornerHeight: resolvedSide * 0.04)
      path.addRoundedRect(
        in: box(0.83, 0.46, 0.13, 0.24),
        cornerWidth: resolvedSide * 0.04,
        cornerHeight: resolvedSide * 0.04)
      path.addEllipse(in: box(0.31, 0.47, 0.11, 0.11))
      path.addEllipse(in: box(0.58, 0.47, 0.11, 0.11))
      path.addRoundedRect(
        in: box(0.35, 0.71, 0.30, 0.06),
        cornerWidth: resolvedSide * 0.02,
        cornerHeight: resolvedSide * 0.02)
      cg.setFillColor(gray: 0, alpha: 1)
      cg.addPath(path)
      cg.fillPath(using: .evenOdd)
    }.withRenderingMode(.alwaysTemplate)
    if automationBadges.count >= 32 { automationBadges.removeAll(keepingCapacity: true) }
    automationBadges[key] = rendered
    return rendered
  }

    static func image(
      systemName: String,
      pointSize: CGFloat,
      weight: UIImage.SymbolWeight = .unspecified
    ) -> UIImage? {
      let key = PointSizeKey(name: systemName, pointSize: pointSize, weight: weight)
      if let hit = byPointSize[key] { return hit }
      let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
    guard let image = UIImage(systemName: systemName, withConfiguration: config) else { return nil }
    if byPointSize.count >= 64 { byPointSize.removeAll(keepingCapacity: true) }
    byPointSize[key] = image
    return image
  }

    static func image(
      systemName: String,
      font: UIFont,
      scale: UIImage.SymbolScale = .default
    ) -> UIImage? {
      let key = FontKey(name: systemName, font: font, scale: scale)
    if let hit = byFont[key] { return hit }
      let config = UIImage.SymbolConfiguration(font: font, scale: scale)
    guard let image = UIImage(systemName: systemName, withConfiguration: config) else { return nil }
    if byFont.count >= 64 { byFont.removeAll(keepingCapacity: true) }
    byFont[key] = image
    return image
  }
}

// MARK: - Single-Line Width Cache

private final class SingleLineWidthCache: Sendable {
  private struct Tables {
    var name: [String: CGFloat] = [:]
    var metadataZeroKern: [String: CGFloat] = [:]
    var metadataKern: [String: CGFloat] = [:]
    var quoteName: [String: CGFloat] = [:]
    var quoteMetadataZeroKern: [String: CGFloat] = [:]
    var quoteMetadataKern: [String: CGFloat] = [:]
    var captionZeroKern: [String: CGFloat] = [:]
    var secondaryBody: [String: CGFloat] = [:]
  }

  private static let capacity = 1024
  private let state = Mutex(Tables())

  func nameWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.name[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.name.count >= Self.capacity { $0.name.removeAll(keepingCapacity: true) }
      $0.name[text] = measured
    }
    return measured
  }

  func metadataZeroKernWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.metadataZeroKern[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.metadataZeroKern.count >= Self.capacity { $0.metadataZeroKern.removeAll(keepingCapacity: true) }
      $0.metadataZeroKern[text] = measured
    }
    return measured
  }

  func metadataKernWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.metadataKern[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.metadataKern.count >= Self.capacity { $0.metadataKern.removeAll(keepingCapacity: true) }
      $0.metadataKern[text] = measured
    }
    return measured
  }

  func captionZeroKernWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.captionZeroKern[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.captionZeroKern.count >= Self.capacity { $0.captionZeroKern.removeAll(keepingCapacity: true) }
      $0.captionZeroKern[text] = measured
    }
    return measured
  }

  func quoteNameWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.quoteName[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.quoteName.count >= Self.capacity { $0.quoteName.removeAll(keepingCapacity: true) }
      $0.quoteName[text] = measured
    }
    return measured
  }

  func quoteMetadataZeroKernWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.quoteMetadataZeroKern[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.quoteMetadataZeroKern.count >= Self.capacity {
        $0.quoteMetadataZeroKern.removeAll(keepingCapacity: true)
      }
      $0.quoteMetadataZeroKern[text] = measured
    }
    return measured
  }

  func quoteMetadataKernWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.quoteMetadataKern[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.quoteMetadataKern.count >= Self.capacity {
        $0.quoteMetadataKern.removeAll(keepingCapacity: true)
      }
      $0.quoteMetadataKern[text] = measured
    }
    return measured
  }

  func secondaryBodyWidth(_ text: String, attributes: [NSAttributedString.Key: Any]) -> CGFloat {
    if text.isEmpty { return 0 }
    if let hit = state.withLock({ $0.secondaryBody[text] }) { return hit }
    let measured = ceil((text as NSString).size(withAttributes: attributes).width)
    state.withLock {
      if $0.secondaryBody.count >= Self.capacity {
        $0.secondaryBody.removeAll(keepingCapacity: true)
      }
      $0.secondaryBody[text] = measured
    }
    return measured
  }

}

// MARK: - Feed Row Typography

/// Fonts and text metrics for a native feed row, resolved once per font-settings change.
/// `@unchecked Sendable`: `UIFont` is immutable and thread-safe; layouts are computed off the main actor.
struct FeedRowTypography: Equatable, @unchecked Sendable {
  let secondary: FeedMetadataTypography
  let secondaryBody: UIFont
  let secondaryBodyExtraTracking: CGFloat
  let secondaryBodyKerning: CGFloat
  let replyLineHeight: CGFloat
  let quoteHeaderHeight: CGFloat

  let body: UIFont
  let name: UIFont
  let metadata: UIFont
  let subheadline: UIFont
  let caption: UIFont
    /// The font of the language name under a post (`AppTextRole.caption2` in `Post`).
    let languageLabel: UIFont
    /// The font of the "Translate from" line under a post (`AppTextRole.footnote` in `Post`).
    let translateLabel: UIFont
    /// The size of the globe in front of "Translate from".
    let translateIconSize: CGSize
    /// The font of the buttons under a failed translation (`AppTextRole.footnote`, semibold).
    let translationButton: UIFont
    /// The size of the warning sign in front of the reason a translation failed.
    let translationErrorIconSize: CGSize
    /// The font of the play glyph over a playable link's thumbnail (`AppTextRole.title3`).
    let playBadge: UIFont
    /// The font that sizes the icon in front of "Play on", which has none of its own in the SwiftUI card.
    let playIcon: UIFont
    let playIconSize: CGSize
  let altBadgeRegular: UIFont
  let altBadgeLarge: UIFont
  let quoteName: UIFont
  let quoteNameExtraTracking: CGFloat
  let quoteMetadata: UIFont
  let quoteMetadataExtraTracking: CGFloat
  let bodyLineSpacing: CGFloat
  let subheadlineLineSpacing: CGFloat
  let captionLineSpacing: CGFloat
    /// Where the body, name and metadata (handle and time) lines draw at "Tight", which the SwiftUI
  /// row's `appFont` draws at a constant line height; nil at Normal and Relaxed.
  let bodyLine: AppLineHeightPlacement?
  let nameLine: AppLineHeightPlacement?
  let metadataLine: AppLineHeightPlacement?
  let subheadlineLine: AppLineHeightPlacement?
  let captionLine: AppLineHeightPlacement?
  let quoteNameLine: AppLineHeightPlacement?
  let quoteMetadataLine: AppLineHeightPlacement?
  let kerning: CGFloat
  /// The size of the options ellipsis glyph. The SwiftUI row draws it as an `Image` in the
  /// environment's font, the system body style, so its size follows Dynamic Type but not the
  /// app's own font settings.
  let optionsGlyphSize: CGSize
  /// The line height of the header's "·" separator. The SwiftUI header draws it as a `Text` in the
  /// environment's font, the system body style, so it follows Dynamic Type but not the app's font
  /// settings, and from Extra Extra Extra Large up it is the header's tallest line. At "Tight" it
  /// takes the constant line height like the time beside it (`appLineSpacing()`).
  let separatorLineHeight: CGFloat
  /// The line height of a quote card header's "·" separator under `.textScale(.secondary)`.
  let quoteSeparatorLineHeight: CGFloat
  /// Scaled square side length of `AutomationBadgeView` (`@ScaledMetric(13, relativeTo: .body)`).
  let automationBadgeSide: CGFloat
  /// Changes whenever any input above changes; part of every layout cache key.
  let generationKey: Int

  /// Prebuilt immutable paragraph styles and measurement/header attributes for zero-alloc reuse.
  let bodyParagraphStyle: NSParagraphStyle
  let linkTitleParagraphStyle: NSParagraphStyle
  let linkDescriptionParagraphStyle: NSParagraphStyle
  let captionParagraphStyle: NSParagraphStyle
    let languageLabelParagraphStyle: NSParagraphStyle
    let translateLabelParagraphStyle: NSParagraphStyle
  let handleParagraphStyle: NSParagraphStyle?
  let timeParagraphStyle: NSParagraphStyle?
  let quoteNameParagraphStyle: NSParagraphStyle?
  let quoteHandleParagraphStyle: NSParagraphStyle?
  let quoteTimeParagraphStyle: NSParagraphStyle?
  let nameHeaderAttributes: [NSAttributedString.Key: Any]
  private let nameMeasureAttributes: [NSAttributedString.Key: Any]
  private let metadataZeroKernMeasureAttributes: [NSAttributedString.Key: Any]
  private let metadataKernMeasureAttributes: [NSAttributedString.Key: Any]
  private let quoteNameMeasureAttributes: [NSAttributedString.Key: Any]
  private let quoteMetadataZeroKernMeasureAttributes: [NSAttributedString.Key: Any]
  private let quoteMetadataKernMeasureAttributes: [NSAttributedString.Key: Any]
  private let captionMeasureAttributes: [NSAttributedString.Key: Any]
  private let secondaryBodyMeasureAttributes: [NSAttributedString.Key: Any]
  private let widthCache = SingleLineWidthCache()

  @MainActor
    init(
      body: UIFont,
      name: UIFont,
      metadata: UIFont,
      subheadline: UIFont? = nil,
      caption: UIFont? = nil,
      languageLabel: UIFont? = nil,
      translateLabel: UIFont? = nil,
      translationButton: UIFont? = nil,
      playBadge: UIFont? = nil,
      playIcon: UIFont? = nil,
      altBadgeRegular: UIFont? = nil,
      altBadgeLarge: UIFont? = nil,
      bodyLineSpacing: CGFloat,
      subheadlineLineSpacing: CGFloat? = nil,
      captionLineSpacing: CGFloat? = nil,
      languageLabelLineSpacing: CGFloat? = nil,
      translateLabelLineSpacing: CGFloat? = nil,
      bodyLine: AppLineHeightPlacement?,
      nameLine: AppLineHeightPlacement?,
      metadataLine: AppLineHeightPlacement?,
      subheadlineLine: AppLineHeightPlacement? = nil,
      captionLine: AppLineHeightPlacement? = nil,
      lineHeightFactor: CGFloat? = nil,
      kerning: CGFloat,
      optionsGlyphSize: CGSize,
      separatorLineHeight: CGFloat,
      quoteSeparatorLineHeight: CGFloat? = nil,
      automationBadgeSide: CGFloat = 13,
      generationKey: Int,
      secondaryBodyResolved: SecondaryTextScaleFont.Resolved? = nil,
      quoteNameResolved: SecondaryTextScaleFont.Resolved? = nil,
      quoteMetadataResolved: SecondaryTextScaleFont.Resolved? = nil,
      fontManager: FontManager? = nil
    ) {
    self.body = body
    self.name = name
    self.metadata = metadata
    let resolvedSubheadline = subheadline ?? body.withSize(max(11, body.pointSize * (Typography.Size.subheadline / Typography.Size.body)))
    let resolvedCaption = caption ?? body.withSize(max(10, body.pointSize * (Typography.Size.caption / Typography.Size.body)))
      let resolvedLanguageLabel =
        languageLabel ?? body.withSize(max(10, body.pointSize * (Typography.Size.micro / Typography.Size.body)))
      let resolvedTranslateLabel =
        translateLabel ?? body.withSize(max(10, body.pointSize * (Typography.Size.footnote / Typography.Size.body)))
    let resolvedAltRegular = altBadgeRegular ?? name.withSize(max(10, body.pointSize * (Typography.Size.micro / Typography.Size.body)))
    let resolvedAltLarge = altBadgeLarge ?? resolvedSubheadline

    let resolvedSecBody = secondaryBodyResolved ?? SecondaryTextScaleFont.resolve(
      from: body, fontManager: fontManager, baseRoleSize: Typography.Size.body, textStyle: .body)
    let resolvedQuoteName = quoteNameResolved ?? SecondaryTextScaleFont.resolve(
      from: name, fontManager: fontManager, baseRoleSize: Typography.Size.headline, textStyle: .headline)
    let resolvedQuoteMetadata: SecondaryTextScaleFont.Resolved
    if let quoteMetadataResolved {
      resolvedQuoteMetadata = quoteMetadataResolved
    } else if metadata == body {
      resolvedQuoteMetadata = resolvedSecBody
    } else {
      resolvedQuoteMetadata = SecondaryTextScaleFont.resolve(
        from: metadata, fontManager: fontManager, baseRoleSize: Typography.Size.body, textStyle: .body)
    }

    self.secondaryBody = resolvedSecBody.font
    self.secondaryBodyExtraTracking = resolvedSecBody.extraTracking
    let secBodyKern = kerning + resolvedSecBody.extraTracking
    self.secondaryBodyKerning = secBodyKern
    self.secondary = FeedMetadataTypography(font: resolvedSecBody.font, kerning: secBodyKern)
    self.quoteName = resolvedQuoteName.font
    self.quoteNameExtraTracking = resolvedQuoteName.extraTracking
    self.quoteMetadata = resolvedQuoteMetadata.font
    self.quoteMetadataExtraTracking = resolvedQuoteMetadata.extraTracking

    let replyIconHeight = NativeRowSymbolCache.image(
      systemName: "arrow.up.forward.circle", font: resolvedSecBody.font)?.size.height ?? 0
    self.replyLineHeight = max(resolvedSecBody.font.lineHeight, replyIconHeight)

    self.subheadline = resolvedSubheadline
    self.caption = resolvedCaption
      self.languageLabel = resolvedLanguageLabel
      self.translateLabel = resolvedTranslateLabel
      let globe = NativeRowSymbolCache.image(systemName: "globe", font: resolvedTranslateLabel, scale: .small)
      self.translateIconSize = globe?.size ?? .zero
      self.translationButton =
        translationButton ?? name.withSize(max(10, body.pointSize * (Typography.Size.footnote / Typography.Size.body)))
      let warning = NativeRowSymbolCache.image(
        systemName: FeedRowMetrics.translationErrorSymbol, font: resolvedCaption)
      self.translationErrorIconSize = warning?.size ?? .zero
      let resolvedPlayIcon = playIcon ?? body
      self.playBadge = playBadge ?? name.withSize(name.pointSize * (Typography.Size.title3 / Typography.Size.headline))
      self.playIcon = resolvedPlayIcon
      let play = NativeRowSymbolCache.image(systemName: "play.circle.fill", font: resolvedPlayIcon, scale: .small)
      self.playIconSize = play?.size ?? .zero
    self.altBadgeRegular = resolvedAltRegular
    self.altBadgeLarge = resolvedAltLarge
    self.bodyLineSpacing = bodyLineSpacing
    let resolvedSubSpacing = subheadlineLineSpacing ?? (bodyLineSpacing * (Typography.Size.subheadline / Typography.Size.body))
    let resolvedCapSpacing = captionLineSpacing ?? (bodyLineSpacing * (Typography.Size.caption / Typography.Size.body))
    self.subheadlineLineSpacing = resolvedSubSpacing
    self.captionLineSpacing = resolvedCapSpacing
    self.bodyLine = bodyLine
    self.nameLine = nameLine
    self.metadataLine = metadataLine
    let inferredFactor: CGFloat? = lineHeightFactor ?? bodyLine.map { $0.lineHeight / max(1, body.pointSize) }
    let resolvedSubLine = subheadlineLine ?? inferredFactor.map { .resolve(font: resolvedSubheadline, factor: $0) }
    let resolvedCapLine = captionLine ?? inferredFactor.map { .resolve(font: resolvedCaption, factor: $0) }
    let resolvedQuoteNameLine = inferredFactor.map { AppLineHeightPlacement.resolve(font: resolvedQuoteName.font, factor: $0) }
    let resolvedQuoteMetaLine = inferredFactor.map { AppLineHeightPlacement.resolve(font: resolvedQuoteMetadata.font, factor: $0) }
    self.subheadlineLine = resolvedSubLine
    self.captionLine = resolvedCapLine
    self.quoteNameLine = resolvedQuoteNameLine
    self.quoteMetadataLine = resolvedQuoteMetaLine
    self.kerning = kerning
    self.optionsGlyphSize = optionsGlyphSize
    self.separatorLineHeight = separatorLineHeight
    let resolvedQuoteSepHeight = quoteSeparatorLineHeight
      ?? resolvedQuoteMetaLine?.height(lines: 1)
      ?? resolvedQuoteMetadata.font.lineHeight
    self.quoteSeparatorLineHeight = resolvedQuoteSepHeight
    let quoteLineHeight = max(
      resolvedQuoteNameLine?.height(lines: 1) ?? resolvedQuoteName.font.lineHeight,
      resolvedQuoteMetaLine?.height(lines: 1) ?? resolvedQuoteMetadata.font.lineHeight)
    self.quoteHeaderHeight = max(quoteLineHeight, resolvedQuoteSepHeight)
    self.automationBadgeSide = automationBadgeSide
    self.generationKey = generationKey

    let bodyPara = NSMutableParagraphStyle()
    bodyPara.lineSpacing = bodyLineSpacing
    bodyLine?.apply(to: bodyPara)
    bodyPara.lineBreakMode = .byWordWrapping
    self.bodyParagraphStyle = bodyPara.copy() as? NSParagraphStyle ?? bodyPara

    let titlePara = NSMutableParagraphStyle()
    titlePara.lineSpacing = bodyLineSpacing
    nameLine?.apply(to: titlePara)
    titlePara.lineBreakMode = .byWordWrapping
    self.linkTitleParagraphStyle = titlePara.copy() as? NSParagraphStyle ?? titlePara

    let descPara = NSMutableParagraphStyle()
    descPara.lineSpacing = resolvedSubSpacing
    resolvedSubLine?.apply(to: descPara)
    descPara.lineBreakMode = .byWordWrapping
    self.linkDescriptionParagraphStyle = descPara.copy() as? NSParagraphStyle ?? descPara

    let capPara = NSMutableParagraphStyle()
    capPara.lineSpacing = resolvedCapSpacing
    resolvedCapLine?.apply(to: capPara)
    capPara.lineBreakMode = .byWordWrapping
    self.captionParagraphStyle = capPara.copy() as? NSParagraphStyle ?? capPara

      self.languageLabelParagraphStyle = Self.wrappingParagraphStyle(
        font: resolvedLanguageLabel,
        lineSpacing: languageLabelLineSpacing ?? (bodyLineSpacing * (Typography.Size.micro / Typography.Size.body)),
        lineHeightFactor: inferredFactor)
      self.translateLabelParagraphStyle = Self.wrappingParagraphStyle(
        font: resolvedTranslateLabel,
        lineSpacing: translateLabelLineSpacing ?? (bodyLineSpacing * (Typography.Size.footnote / Typography.Size.body)),
        lineHeightFactor: inferredFactor)

    if let nameLine {
      let p = NSMutableParagraphStyle()
      nameLine.apply(to: p)
      p.lineBreakMode = .byTruncatingTail
      let copied = p.copy() as? NSParagraphStyle ?? p
      self.nameHeaderAttributes = [.font: name, .kern: CGFloat(0), .foregroundColor: UIColor.label, .paragraphStyle: copied]
    } else {
      self.nameHeaderAttributes = [.font: name, .kern: CGFloat(0), .foregroundColor: UIColor.label]
    }

    if let metadataLine {
      let hp = NSMutableParagraphStyle()
      metadataLine.apply(to: hp)
      hp.lineBreakMode = .byTruncatingTail
      self.handleParagraphStyle = hp.copy() as? NSParagraphStyle ?? hp

      let tp = NSMutableParagraphStyle()
      metadataLine.apply(to: tp)
      tp.lineBreakMode = .byClipping
      self.timeParagraphStyle = tp.copy() as? NSParagraphStyle ?? tp
    } else {
      self.handleParagraphStyle = nil
      self.timeParagraphStyle = nil
    }

    if let resolvedQuoteNameLine {
      let qp = NSMutableParagraphStyle()
      resolvedQuoteNameLine.apply(to: qp)
      qp.lineBreakMode = .byTruncatingTail
        self.quoteNameParagraphStyle = qp.copy() as? NSParagraphStyle ?? qp
    } else {
      self.quoteNameParagraphStyle = nil
    }

    if let resolvedQuoteMetaLine {
      let qhp = NSMutableParagraphStyle()
      resolvedQuoteMetaLine.apply(to: qhp)
      qhp.lineBreakMode = .byTruncatingTail
      self.quoteHandleParagraphStyle = qhp.copy() as? NSParagraphStyle ?? qhp

      let qtp = NSMutableParagraphStyle()
      resolvedQuoteMetaLine.apply(to: qtp)
      qtp.lineBreakMode = .byClipping
      self.quoteTimeParagraphStyle = qtp.copy() as? NSParagraphStyle ?? qtp
    } else {
      self.quoteHandleParagraphStyle = nil
      self.quoteTimeParagraphStyle = nil
    }

    self.nameMeasureAttributes = [.font: name, .kern: CGFloat(0)]
    self.metadataZeroKernMeasureAttributes = [.font: metadata, .kern: CGFloat(0)]
    self.metadataKernMeasureAttributes = [.font: metadata, .kern: kerning]
    self.quoteNameMeasureAttributes = [.font: resolvedQuoteName.font, .kern: resolvedQuoteName.extraTracking]
      let (quoteFont, quoteTracking) = (resolvedQuoteMetadata.font, resolvedQuoteMetadata.extraTracking)
      self.quoteMetadataZeroKernMeasureAttributes = [.font: quoteFont, .kern: quoteTracking]
      self.quoteMetadataKernMeasureAttributes = [.font: quoteFont, .kern: kerning + quoteTracking]
    self.captionMeasureAttributes = [.font: resolvedCaption, .kern: CGFloat(0)]
    self.secondaryBodyMeasureAttributes = [.font: resolvedSecBody.font, .kern: secBodyKern]
    }

    private static func wrappingParagraphStyle(
      font: UIFont, lineSpacing: CGFloat, lineHeightFactor: CGFloat?
    ) -> NSParagraphStyle {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = lineSpacing
      lineHeightFactor.map { AppLineHeightPlacement.resolve(font: font, factor: $0) }?.apply(to: paragraph)
      paragraph.lineBreakMode = .byWordWrapping
      return paragraph.copy() as? NSParagraphStyle ?? paragraph
  }

  func singleLineNameWidth(_ text: String) -> CGFloat {
    widthCache.nameWidth(text, attributes: nameMeasureAttributes)
  }

  func singleLineMetadataZeroKernWidth(_ text: String) -> CGFloat {
    widthCache.metadataZeroKernWidth(text, attributes: metadataZeroKernMeasureAttributes)
  }

  func singleLineHandleWidth(_ text: String) -> CGFloat {
    kerning == 0
      ? widthCache.metadataZeroKernWidth(text, attributes: metadataZeroKernMeasureAttributes)
      : widthCache.metadataKernWidth(text, attributes: metadataKernMeasureAttributes)
  }

  func singleLineQuoteNameWidth(_ text: String) -> CGFloat {
    widthCache.quoteNameWidth(text, attributes: quoteNameMeasureAttributes)
  }

  func singleLineQuoteMetadataZeroKernWidth(_ text: String) -> CGFloat {
    widthCache.quoteMetadataZeroKernWidth(text, attributes: quoteMetadataZeroKernMeasureAttributes)
  }

  func singleLineQuoteHandleWidth(_ text: String) -> CGFloat {
    kerning == 0
      ? widthCache.quoteMetadataZeroKernWidth(text, attributes: quoteMetadataZeroKernMeasureAttributes)
      : widthCache.quoteMetadataKernWidth(text, attributes: quoteMetadataKernMeasureAttributes)
  }

  func singleLineCaptionWidth(_ text: String) -> CGFloat {
    widthCache.captionZeroKernWidth(text, attributes: captionMeasureAttributes)
  }

  func singleLineSecondaryBodyWidth(_ text: String) -> CGFloat {
    widthCache.secondaryBodyWidth(text, attributes: secondaryBodyMeasureAttributes)
  }

  static func == (lhs: FeedRowTypography, rhs: FeedRowTypography) -> Bool {
    lhs.generationKey == rhs.generationKey
      && lhs.body == rhs.body
      && lhs.name == rhs.name
      && lhs.metadata == rhs.metadata
      && lhs.secondaryBody == rhs.secondaryBody
      && lhs.secondaryBodyExtraTracking == rhs.secondaryBodyExtraTracking
      && lhs.quoteName == rhs.quoteName
      && lhs.quoteNameExtraTracking == rhs.quoteNameExtraTracking
      && lhs.quoteMetadata == rhs.quoteMetadata
      && lhs.quoteMetadataExtraTracking == rhs.quoteMetadataExtraTracking
      && lhs.subheadline == rhs.subheadline
      && lhs.caption == rhs.caption
        && lhs.languageLabel == rhs.languageLabel
        && lhs.translateLabel == rhs.translateLabel
        && lhs.translationButton == rhs.translationButton
        && lhs.languageLabelParagraphStyle == rhs.languageLabelParagraphStyle
        && lhs.translateLabelParagraphStyle == rhs.translateLabelParagraphStyle
      && lhs.bodyLineSpacing == rhs.bodyLineSpacing
      && lhs.subheadlineLineSpacing == rhs.subheadlineLineSpacing
      && lhs.captionLineSpacing == rhs.captionLineSpacing
      && lhs.bodyLine == rhs.bodyLine
      && lhs.nameLine == rhs.nameLine
      && lhs.metadataLine == rhs.metadataLine
      && lhs.subheadlineLine == rhs.subheadlineLine
      && lhs.captionLine == rhs.captionLine
      && lhs.quoteNameLine == rhs.quoteNameLine
      && lhs.quoteMetadataLine == rhs.quoteMetadataLine
      && lhs.kerning == rhs.kerning
      && lhs.optionsGlyphSize == rhs.optionsGlyphSize
      && lhs.separatorLineHeight == rhs.separatorLineHeight
      && lhs.quoteSeparatorLineHeight == rhs.quoteSeparatorLineHeight
      && lhs.replyLineHeight == rhs.replyLineHeight
      && lhs.quoteHeaderHeight == rhs.quoteHeaderHeight
      && lhs.automationBadgeSide == rhs.automationBadgeSide
  }

  /// `contentSize` is the feed's trait collection's, which `FontManager` caps at the app's Dynamic
    /// Type limit: the SwiftUI row's environment font, and with it the options glyph and the "·"
  /// separator, follows it rather than the system setting.
  @MainActor
  static func resolved(fontManager: FontManager, boldText: Bool, contentSize: UIContentSizeCategory) -> FeedRowTypography {
    var hasher = Hasher()
    hasher.combine(ObjectIdentifier(fontManager))
    hasher.combine(fontManager.generation)
    hasher.combine(fontManager.sizeScale)
    hasher.combine(AppUIFont.systemDesign(fontManager.fontDesign).rawValue)
    hasher.combine(fontManager.dynamicTypeEnabled)
    hasher.combine(fontManager.dynamicTypeLimit?.uiContentSizeCategory.rawValue)
    hasher.combine(fontManager.lineSpacingMultiplier)
    hasher.combine(fontManager.lineHeightFactor)
    hasher.combine(fontManager.letterSpacingValue)
    hasher.combine(boldText)
    hasher.combine(contentSize.rawValue)
    let key = hasher.finalize()
    if let cached = cache, cached.generationKey == key { return cached }

    let body = AppUIFont.font(
        fontManager, size: Typography.Size.body, weight: .regular, textStyle: .body, boldText: boldText)
      let name = AppUIFont.font(
        fontManager, size: Typography.Size.headline, weight: .semibold, textStyle: .headline, boldText: boldText)
      let metadata = AppUIFont.font(
        fontManager, size: Typography.Size.body, weight: .regular, textStyle: .body, boldText: boldText)
      let subheadline = AppUIFont.font(
        fontManager, size: Typography.Size.subheadline, weight: .medium, textStyle: .subheadline, boldText: boldText)
      let caption = AppUIFont.font(
        fontManager, size: Typography.Size.caption, weight: .medium, textStyle: .caption1, boldText: boldText)
      let languageLabel = AppUIFont.font(
        fontManager, size: Typography.Size.micro, weight: .medium, textStyle: .caption2, boldText: boldText)
      let translateLabel = AppUIFont.font(
        fontManager, size: Typography.Size.footnote, weight: .regular, textStyle: .footnote, boldText: boldText)
      let translationButton = AppUIFont.font(
        fontManager, size: Typography.Size.footnote, weight: .semibold, textStyle: .footnote, boldText: boldText)
      let playBadge = AppUIFont.font(
        fontManager, size: Typography.Size.title3, weight: .semibold, textStyle: .title3, boldText: boldText)
      let altBadgeRegular = AppUIFont.font(
        fontManager, size: Typography.Size.micro, weight: .semibold, textStyle: .caption2, boldText: boldText)
      let altBadgeLarge = AppUIFont.font(
        fontManager, size: Typography.Size.subheadline, weight: .semibold, textStyle: .subheadline, boldText: boldText)
    let lineMult = fontManager.lineSpacingMultiplier
    let lineHeightFactor = fontManager.lineHeightFactor
    let resolved = FeedRowTypography(
      body: body, name: name, metadata: metadata,
      subheadline: subheadline, caption: caption,
        languageLabel: languageLabel, translateLabel: translateLabel, translationButton: translationButton,
        playBadge: playBadge, playIcon: Self.environmentFont(contentSize: contentSize),
      altBadgeRegular: altBadgeRegular, altBadgeLarge: altBadgeLarge,
      bodyLineSpacing: Self.bodyLineSpacing(fontManager: fontManager),
      subheadlineLineSpacing: max(0, Typography.Size.subheadline * (lineMult - 1.0)) * lineMult,
      captionLineSpacing: max(0, Typography.Size.caption * (lineMult - 1.0)) * lineMult,
        languageLabelLineSpacing: max(0, Typography.Size.micro * (lineMult - 1.0)) * lineMult,
        translateLabelLineSpacing: max(0, Typography.Size.footnote * (lineMult - 1.0)) * lineMult,
      bodyLine: lineHeightFactor.map { .resolve(font: body, factor: $0) },
      nameLine: lineHeightFactor.map { .resolve(font: name, factor: $0) },
      metadataLine: lineHeightFactor.map { .resolve(font: metadata, factor: $0) },
      subheadlineLine: lineHeightFactor.map { .resolve(font: subheadline, factor: $0) },
      captionLine: lineHeightFactor.map { .resolve(font: caption, factor: $0) },
      lineHeightFactor: lineHeightFactor,
      kerning: fontManager.letterSpacingValue,
      optionsGlyphSize: Self.optionsGlyphSize(contentSize: contentSize),
      separatorLineHeight: Self.separatorLineHeight(contentSize: contentSize, lineHeightFactor: lineHeightFactor),
      quoteSeparatorLineHeight: Self.quoteSeparatorLineHeight(
        contentSize: contentSize, lineHeightFactor: lineHeightFactor),
      automationBadgeSide: Self.automationBadgeSide(contentSize: contentSize),
      generationKey: key,
      fontManager: fontManager)
    cache = resolved
    return resolved
  }

    /// The line spacing the SwiftUI row's `Text` gets from `AppFontModifier`: the spacing of the app's
  /// body size scaled by the line-spacing multiplier, the same at every Dynamic Type size. "Tight"
  /// adds none; it tightens the lines with `bodyLine`.
  @MainActor
  static func bodyLineSpacing(fontManager: FontManager) -> CGFloat {
    fontManager.roleLineSpacing
  }

  /// The environment's font in the SwiftUI row: the system body style at `contentSize`.
  static func environmentFont(contentSize: UIContentSizeCategory) -> UIFont {
      AppUIFont.systemEnvironmentFont(forTextStyle: .body, contentSize: contentSize)
  }

  /// The options glyph's symbol configuration: the system body style at `contentSize`.
  static func optionsGlyphConfiguration(contentSize: UIContentSizeCategory) -> UIImage.SymbolConfiguration {
    UIImage.SymbolConfiguration(font: environmentFont(contentSize: contentSize))
  }

  /// The line height of the header's "·" separator, drawn in the system body style at `contentSize`:
  /// the font's own, or at "Tight" (`lineHeightFactor`) the constant line height.
  static func separatorLineHeight(contentSize: UIContentSizeCategory, lineHeightFactor: CGFloat? = nil) -> CGFloat {
    let font = environmentFont(contentSize: contentSize)
    return lineHeightFactor.map { AppLineHeightPlacement.resolve(font: font, factor: $0).height(lines: 1) }
      ?? font.lineHeight
  }

  /// The line height of a quote header's "·" separator, drawn in the environment body font under
  /// `.textScale(.secondary)`.
  @MainActor
  static func quoteSeparatorLineHeight(contentSize: UIContentSizeCategory, lineHeightFactor: CGFloat? = nil) -> CGFloat {
    let envFont = environmentFont(contentSize: contentSize)
    let secondary = SecondaryTextScaleFont.resolve(from: envFont).font
    return lineHeightFactor.map { AppLineHeightPlacement.resolve(font: secondary, factor: $0).height(lines: 1) }
      ?? secondary.lineHeight
  }

  /// Scaled side length of `AutomationBadgeView` (`@ScaledMetric(wrappedValue: 13, relativeTo: .body)`).
  static func automationBadgeSide(contentSize: UIContentSizeCategory) -> CGFloat {
    let traits = UITraitCollection(preferredContentSizeCategory: contentSize)
    return UIFontMetrics(forTextStyle: .body).scaledValue(for: 13, compatibleWith: traits)
  }

  /// The size of the ellipsis glyph drawn with `optionsGlyphConfiguration(contentSize:)`.
  static func optionsGlyphSize(contentSize: UIContentSizeCategory) -> CGSize {
    UIImage(systemName: "ellipsis", withConfiguration: optionsGlyphConfiguration(contentSize: contentSize))?.size
      ?? .zero
  }

  @MainActor private static var cache: FeedRowTypography?
}
#endif
