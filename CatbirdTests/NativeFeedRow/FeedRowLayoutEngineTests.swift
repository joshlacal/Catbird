#if os(iOS)
import Foundation
import Petrel
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Feed row layout engine")
struct FeedRowLayoutEngineTests {
  private func input(
    text: String, width: CGFloat = 390, displayName: String = "Alice Rivera", maxContentWidth: CGFloat? = nil,
    displayScale: CGFloat = 1, fontManager: FontManager = FontManager()
  ) throws -> FeedRowLayoutInput {
    let typography = FeedRowTypography.resolved(
      fontManager: fontManager, boldText: false, contentSize: UIApplication.shared.preferredContentSizeCategory)
    let post = AppBskyFeedPost(
      text: text, entities: nil, facets: nil, reply: nil, embed: nil, langs: nil, labels: nil,
      tags: nil, createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 0)))
    return FeedRowLayoutInput(
      postID: "p", width: width, typography: typography, displayName: displayName,
      handle: "@alice.test", timeText: "3m", verificationSymbol: nil,
      text: FeedPostTextBuilder.build(post: post, typography: typography, linkStyle: .color,
        textColor: .label, linkColor: .systemBlue),
      contentSignature: try FeedRowTestPosts.signature(), maxContentWidth: maxContentWidth,
      displayScale: displayScale)
  }

  @Test("Measured text height is what a UILabel needs to draw it", arguments: [
    "short", String(repeating: "wrapping words across several lines ", count: 12), "emoji 🦋🏳️‍🌈👩🏽‍💻 mixed",
  ])
  func textHeightMatchesLabel(text: String) throws {
    let input = try input(text: text)
    let layout = FeedRowLayoutEngine.layout(input)
    let label = UILabel()
    label.numberOfLines = 0
    label.attributedText = input.text
    let fitted = label.sizeThatFits(CGSize(width: layout.textFrame.width, height: .greatestFiniteMagnitude))
    // Never shorter than the label needs, and less than a point taller (the text is rounded up
    // to a whole pixel of the input's display scale).
    #expect(layout.textFrame.height >= fitted.height - 0.001)
    #expect(layout.textFrame.height - fitted.height < 1)
  }

  @Test("Height is the sum of the stacked frames")
  func heightAddsUp() throws {
    let layout = FeedRowLayoutEngine.layout(try input(text: "hello"))
    #expect(layout.height >= layout.dividerFrame.maxY)
    #expect(layout.height - layout.dividerFrame.maxY < 1)
    #expect(layout.actionBarFrame.minY >= layout.textFrame.maxY)
    #expect(layout.textFrame.minY >= max(layout.nameFrame.maxY, layout.timeFrame.maxY))
  }

  @Test("A long display name hides the handle instead of overlapping the time")
  func handleHidesWhenNoRoom() throws {
    var long = try input(text: "x", width: 320)
    long = FeedRowLayoutInput(
      postID: long.postID, width: long.width, typography: long.typography,
      displayName: String(repeating: "Very Long Name ", count: 6), handle: long.handle,
      timeText: long.timeText, verificationSymbol: nil, text: long.text, contentSignature: long.contentSignature)
    let layout = FeedRowLayoutEngine.layout(long)
    #expect(layout.handleFrame == nil)
    #expect(layout.nameFrame.maxX <= layout.timeFrame.minX)
    #expect(layout.timeFrame.maxX <= layout.optionsButtonFrame.minX)
  }

  @Test("Layout is deterministic and thread-safe")
  func deterministicOffMain() async throws {
    let value = try input(text: "same text every time")
    let main = FeedRowLayoutEngine.layout(value)
    let background = await Task.detached { FeedRowLayoutEngine.layout(value) }.value
    #expect(main == background)
  }

  // MARK: - Parity with the SwiftUI row

  /// Top of the content column: the row's top padding plus the column's own top padding.
  private static let contentTop = FeedRowMetrics.rowTop + FeedRowMetrics.contentTop

  @Test("The header is as tall as the options button and the text starts below it")
  func headerFitsOptionsButton() throws {
    let input = try input(text: "hello")
    let layout = FeedRowLayoutEngine.layout(input)
    let glyph = input.typography.optionsGlyphSize
    let options = layout.optionsButtonFrame
    #expect(options.minY == Self.contentTop)
    #expect(options.height == glyph.height + FeedRowMetrics.optionsGlyphPadding * 2)
    #expect(options.width == glyph.width + FeedRowMetrics.optionsGlyphPadding * 2)
    let headerHeight = max(options.height, input.typography.name.lineHeight, input.typography.metadata.lineHeight)
    #expect(abs(layout.textFrame.minY - (Self.contentTop + headerHeight + FeedRowMetrics.textTop)) < 0.001)
    #expect(options.maxY <= layout.textFrame.minY)
  }

  @Test("The options glyph sits inside the header's trailing padding")
  func optionsInsideHeaderPadding() throws {
    let layout = FeedRowLayoutEngine.layout(try input(text: "hello"))
    #expect(layout.optionsButtonFrame.maxX == layout.actionBarFrame.maxX - FeedRowMetrics.headerHorizontal)
  }

  @Test("The avatar is centered in its column")
  func avatarCenteredInColumn() throws {
    let layout = FeedRowLayoutEngine.layout(try input(text: "hello"))
    let m = FeedRowMetrics.self
    #expect(layout.avatarFrame.minX == m.rowHorizontal + m.avatarColumnInset + (m.avatarColumnWidth - m.avatarSize) / 2)
    #expect(layout.avatarFrame.minY == m.rowTop + m.avatarColumnInset)
  }

  @Test("A post without text keeps the record padding and column spacing on both sides")
  func emptyTextIsSymmetric() throws {
    let empty = FeedRowLayoutEngine.layout(try input(text: ""))
    let filled = FeedRowLayoutEngine.layout(try input(text: "hello"))
    #expect(empty.textFrame.height == 0)
    let inset = FeedRowMetrics.textHorizontal
    #expect(empty.textFrame.minY == filled.textFrame.minY - inset)
    #expect(empty.actionBarFrame.minY - empty.textFrame.maxY == FeedRowMetrics.textBottom - inset)
    #expect(empty.textFrame.minY - filled.optionsButtonFrame.maxY == empty.actionBarFrame.minY - empty.textFrame.maxY)
  }

  @Test("Without a display name the handle starts the line")
  func blankNameHandleHasNoGap() throws {
    let layout = FeedRowLayoutEngine.layout(try input(text: "hello", displayName: ""))
    let handle = try #require(layout.handleFrame)
    #expect(layout.nameFrame.width == 0)
    #expect(handle.minX == layout.nameFrame.minX)
  }

  @Test("The text is as tall as its lines, rounded up to a whole pixel", arguments: [CGFloat(1), 2, 3])
  func textHeightRoundsToPixels(scale: CGFloat) throws {
    let input = try input(text: String(repeating: "pixel rounding ", count: 9), displayScale: scale)
    let layout = FeedRowLayoutEngine.layout(input)
    let exact = FeedRowLayoutEngine.textHeight(input.text, width: layout.textFrame.width)
    let pixels = layout.textFrame.height * scale
    #expect(abs(pixels - pixels.rounded()) < 0.001)
    #expect(layout.textFrame.height >= exact)
    #expect(layout.textFrame.height - exact < 1 / scale)
    #expect(layout.actionBarFrame.minY == layout.textFrame.maxY + FeedRowMetrics.textBottom)
    let rowPixels = layout.height * scale
    #expect(abs(rowPixels - rowPixels.rounded()) < 0.001)
    #expect(layout.height >= layout.dividerFrame.maxY)
  }

  @Test("The divider is drawn as SwiftUI draws a half-point line, rounded out to whole pixels",
    arguments: [(CGFloat(3), CGFloat(2)), (2, 1)])
  func dividerCoversWholePixels(scale: CGFloat, pixels: CGFloat) throws {
    let layout = FeedRowLayoutEngine.layout(try input(text: "hello", displayScale: scale))
    let divider = layout.dividerFrame
    #expect(abs(divider.height * scale - pixels) < 0.001)
    let top = divider.minY * scale
    #expect(abs(top - top.rounded()) < 0.001)
    // The row is laid out with the nominal half point, as the hosted row is; the drawn line fits in it.
    #expect(divider.maxY <= layout.height + 0.001)
    #expect(divider.width == layout.width)
  }

  /// Header heights whose row bottoms fall a third, three quarters, a fifth and four fifths of a
  /// pixel off the grid at the given scale (the header grows with the options glyph's height).
  @Test("The divider's edges round to the nearest pixel like SwiftUI's when the row bottom is off the grid",
    arguments: [(CGFloat(3), CGFloat(6.1)), (3, 6.25), (2, 6.1), (2, 6.4)])
  func dividerEdgesRoundLikeSwiftUI(scale: CGFloat, glyphHeight: CGFloat) throws {
    let base = try input(text: "hello", displayScale: scale)
    let t = base.typography
    let typography = FeedRowTypography(
      body: t.body, name: t.name, metadata: t.metadata, bodyLineSpacing: t.bodyLineSpacing, bodyLine: t.bodyLine,
      nameLine: t.nameLine, metadataLine: t.metadataLine, kerning: t.kerning,
      optionsGlyphSize: CGSize(width: t.optionsGlyphSize.width, height: glyphHeight),
      separatorLineHeight: t.separatorLineHeight, generationKey: t.generationKey &+ 1)
    let input = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: typography, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: scale)
    let layout = FeedRowLayoutEngine.layout(input)
    let rowBottom = layout.actionBarFrame.maxY + FeedRowMetrics.actionBarBottom
    let pixels = rowBottom * scale
    #expect(abs(pixels - pixels.rounded()) > 0.1, "the case must be off the pixel grid")

    // SwiftUI rounds each edge of the half-point rectangle to the nearest pixel.
    func nearestPixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
    #expect(abs(layout.dividerFrame.minY - nearestPixel(rowBottom)) < 0.001)
    #expect(abs(layout.dividerFrame.maxY - nearestPixel(rowBottom + FeedRowMetrics.dividerHeight)) < 0.001)
    // Row height (and so every row top) is unchanged: the nominal half point, rounded up.
    #expect(abs(layout.height - ((rowBottom + FeedRowMetrics.dividerHeight) * scale - 0.0001).rounded(.up) / scale) < 0.001)
    #expect(layout.dividerFrame.maxY <= layout.height + 0.001)
  }

  /// The SwiftUI header's texts are top-aligned, each as tall as its line rounded up to a whole
  /// pixel. From Extra Extra Extra Large up the tallest is the "·" separator, which is drawn in the
  /// system body style and outgrows both the app's fonts and the options button.
  @Test("At large text sizes the header is as tall as the separator's line, rounded up to a whole pixel",
    arguments: [UIContentSizeCategory.extraExtraExtraLarge, .accessibilityLarge])
  func headerFitsSeparatorLine(contentSize: UIContentSizeCategory) throws {
    let scale: CGFloat = 3
    let base = try NativeFeedRowTestFactory.layoutInput(text: "hello", contentSize: contentSize)
    let t = base.typography
    let input = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: t, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: scale)
    let layout = FeedRowLayoutEngine.layout(input)
    let separator = t.separatorLineHeight
    #expect(separator > layout.optionsButtonFrame.height)
    #expect(separator > max(t.name.lineHeight, t.metadata.lineHeight))
    let header = (separator * scale).rounded(.up) / scale
    #expect(abs(layout.textFrame.minY - (Self.contentTop + header + FeedRowMetrics.textTop)) < 0.001)
  }

  @Test("A header line taller than the options button is rounded up to a whole pixel", arguments: [CGFloat(3), 2])
  func headerLineRoundsUpToPixel(scale: CGFloat) throws {
    let base = try input(text: "hello", displayScale: scale)
    let t = base.typography
    let name = UIFont.systemFont(ofSize: 30, weight: UIFont.Weight.semibold)
    let typography = FeedRowTypography(
      body: t.body, name: name, metadata: t.metadata, bodyLineSpacing: t.bodyLineSpacing, bodyLine: t.bodyLine,
      nameLine: t.nameLine, metadataLine: t.metadataLine, kerning: t.kerning,
      optionsGlyphSize: t.optionsGlyphSize, separatorLineHeight: t.separatorLineHeight,
      generationKey: t.generationKey &+ 2)
    let input = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: typography, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: scale)
    let layout = FeedRowLayoutEngine.layout(input)
    let line = name.lineHeight
    #expect(line > layout.optionsButtonFrame.height)
    #expect(abs(line * scale - (line * scale).rounded()) > 0.1, "the line must be off the pixel grid")
    let header = (line * scale).rounded(.up) / scale
    #expect(abs(layout.textFrame.minY - (Self.contentTop + header + FeedRowMetrics.textTop)) < 0.001)
    // The name keeps its own line height; only the header's extent is rounded.
    #expect(abs(layout.nameFrame.height - line) < 0.001)
  }

  @Test("Tight line spacing shortens a post's text and row", .enabled(if: FontManager.supportsLineHeight))
  func tightShortensTextAndRow() throws {
    let text = "First line of the post\nSecond line of the post\nThird line\nFourth line"
    let tightManager = FontManager()
    tightManager.lineSpacing = "tight"
    let tight = FeedRowLayoutEngine.layout(try input(text: text, displayScale: 3, fontManager: tightManager))
    let normal = FeedRowLayoutEngine.layout(try input(text: text, displayScale: 3))
    // Each of the three line gaps closes by at least a point and a half.
    #expect(tight.textFrame.height < normal.textFrame.height - 3 * 1.5,
      "tight \(tight.textFrame.height) normal \(normal.textFrame.height)")
    #expect(normal.height - tight.height == normal.textFrame.height - tight.textFrame.height)
  }

  @Test("At Tight the text and header lines take the constant line height", .enabled(if: FontManager.supportsLineHeight))
  func tightTextFrameUsesConstantLineHeights() throws {
    let scale: CGFloat = 3
    let text = "First line of the post\nSecond line of the post\nThird line\nFourth line"
    let tightManager = FontManager()
    tightManager.lineSpacing = "tight"
    let tightInput = try input(text: text, displayScale: scale, fontManager: tightManager)
    let layout = FeedRowLayoutEngine.layout(tightInput)
    let t = tightInput.typography
    let body = try #require(t.bodyLine)
    let name = try #require(t.nameLine)
    let metadata = try #require(t.metadataLine)
    #expect(body == .resolve(font: t.body, factor: FontManager.tightLineHeightFactor))
    #expect(abs(layout.textFrame.height - ceil(body.height(lines: 4) * scale - 0.0001) / scale) < 0.001)
    let line = max(name.height(lines: 1), metadata.height(lines: 1))
    #expect(abs(layout.nameFrame.height - line) < 0.001)
    #expect(abs(layout.timeFrame.height - line) < 0.001)

    let normal = FeedRowLayoutEngine.layout(try input(text: text, displayScale: scale))
    let saved = 4 * (t.body.lineHeight - body.lineHeight)
    #expect(layout.height <= normal.height - saved + 1 / scale, "tight \(layout.height) normal \(normal.height)")
  }

  @Test("A maximum content width centers the row's content and keeps a full-width divider")
  func maximumContentWidthCenters() throws {
    let maxWidth = FeedRowMetrics.maxRegularWidthContent
    let full = FeedRowLayoutEngine.layout(try input(text: "hello", width: maxWidth))
    let wide = FeedRowLayoutEngine.layout(try input(text: "hello", width: 1000, maxContentWidth: maxWidth))
    let offset = (1000 - maxWidth) / 2
    #expect(wide.width == 1000)
    #expect(wide.height == full.height)
    #expect(wide.avatarFrame == full.avatarFrame.offsetBy(dx: offset, dy: 0))
    #expect(wide.textFrame == full.textFrame.offsetBy(dx: offset, dy: 0))
    #expect(wide.actionBarFrame == full.actionBarFrame.offsetBy(dx: offset, dy: 0))
    #expect(wide.optionsButtonFrame == full.optionsButtonFrame.offsetBy(dx: offset, dy: 0))
    #expect(wide.dividerFrame.minX == 0)
    #expect(wide.dividerFrame.width == 1000)
  }

  // MARK: - Phase 2: Reposts, Image Grids, External Link Cards, Quote Cards, RecordWithMedia

  @Test("A repost banner shifts avatar, header, text, action bar, and total height down by exactly 30pt")
  func repostBannerShiftsPostDownByExactMetric() throws {
    let base = try input(text: "hello world", displayScale: 3)
    let reposted = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: base.typography, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: 3, hasRepostBanner: true)
    let plainLayout = FeedRowLayoutEngine.layout(base)
    let repostLayout = FeedRowLayoutEngine.layout(reposted)
    let shift = FeedRowMetrics.repostBannerHeight + FeedRowMetrics.repostBannerBottom
    #expect(shift == 30)
    let banner = try #require(repostLayout.repostBannerFrame)
    #expect(banner.minY == FeedRowMetrics.rowTop)
    #expect(banner.height == FeedRowMetrics.repostBannerHeight)
    #expect(abs(repostLayout.avatarFrame.minY - (plainLayout.avatarFrame.minY + shift)) < 0.001)
    #expect(abs(repostLayout.textFrame.minY - (plainLayout.textFrame.minY + shift)) < 0.001)
    #expect(abs(repostLayout.actionBarFrame.minY - (plainLayout.actionBarFrame.minY + shift)) < 0.001)
    #expect(abs(repostLayout.height - (plainLayout.height + shift)) < 0.001)
  }

  @Test("Image grid layout produces 1–4 non-overlapping slots with exact aspect-ratio height", arguments: [1, 2, 3, 4])
  func imageGridSlotsAndHeight(count: Int) throws {
    let base = try input(text: "photo post", displayScale: 3)
    let ratio: CGFloat = count == 1 ? (4.0 / 3.0) : 1.667
    let withImages = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: base.typography, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: 3, embed: .images(aspectRatio: ratio, count: count))
    let layout = FeedRowLayoutEngine.layout(withImages)
    guard case .images(let images)? = layout.embedLayout else {
      Issue.record("Expected images embed layout")
      return
    }
    #expect(images.slotFrames.count == count)
    #expect(abs(images.frame.height - images.frame.width / ratio) < 0.001)
    #expect(images.frame.width == layout.actionBarFrame.width - FeedRowMetrics.embedTrailing)
    #expect(abs(layout.actionBarFrame.minY - (images.frame.maxY + FeedRowMetrics.embedToActionBar)) < 0.001)
    for slot in images.slotFrames {
      #expect(slot.width > 0 && slot.height > 0)
      #expect(slot.maxX <= images.frame.width + 0.01)
      #expect(slot.maxY <= images.frame.height + 0.01)
    }
  }

  @Test("External link card clamps title to 3 lines and description to 2 lines")
  func externalLinkCardClampsLines() throws {
    let base = try input(text: "link post", displayScale: 3)
    let t = base.typography
    let authAttr = NSAttributedString(
      string: "example.com",
      attributes: [.font: t.caption, .kern: t.kerning, .paragraphStyle: t.captionParagraphStyle])
    let longTitle = NSAttributedString(
      string: String(repeating: "Very long headline words ", count: 16),
      attributes: [.font: t.name, .kern: t.kerning, .paragraphStyle: t.linkTitleParagraphStyle])
    let longDesc = NSAttributedString(
      string: String(repeating: "Very long summary description text ", count: 16),
      attributes: [.font: t.subheadline, .kern: t.kerning, .paragraphStyle: t.linkDescriptionParagraphStyle])

    let extInput = FeedRowEmbedLayoutInput.ExternalInput(
      hasThumbnail: true, authorityText: authAttr, titleText: longTitle, descriptionText: longDesc)
    let withLink = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: t, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: 3, embed: .external(extInput))
    let layout = FeedRowLayoutEngine.layout(withLink)
    guard case .external(let ext)? = layout.embedLayout else {
      Issue.record("Expected external embed layout")
      return
    }
    let thumb = try #require(ext.thumbnailFrame)
    let title = try #require(ext.titleFrame)
    let desc = try #require(ext.descriptionFrame)
    #expect(abs(thumb.height - thumb.width / FeedRowMetrics.externalThumbAspectRatio) < 0.001)
    let unlimitedTitle = FeedRowLayoutEngine.textHeight(longTitle, width: title.width)
    let unlimitedDesc = FeedRowLayoutEngine.textHeight(longDesc, width: desc.width)
    #expect(title.height < unlimitedTitle)
    #expect(desc.height < unlimitedDesc)
    #expect(abs(layout.actionBarFrame.minY - (ext.frame.maxY + FeedRowMetrics.embedToActionBar)) < 0.001)
  }

  @Test("Quote card and recordWithMedia stack media above quote with exact spacing")
  func quoteAndRecordWithMediaLayout() throws {
    let base = try input(text: "commentary", displayScale: 3)
    let t = base.typography
    let quoteText = NSAttributedString(
      string: "Original post being quoted here.",
      attributes: [.font: t.body, .kern: t.kerning, .paragraphStyle: t.bodyParagraphStyle])
    let quoteInput = FeedRowEmbedLayoutInput.QuoteInput(
      text: quoteText, mediaAspectRatio: 4.0 / 3.0, mediaCount: 1)

    let rwmInput = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: t, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: 3,
      embed: .recordWithMedia(mediaAspectRatio: 1.667, mediaCount: 2, quote: quoteInput))
    let layout = FeedRowLayoutEngine.layout(rwmInput)
    guard case .recordWithMedia(let media, let quote)? = layout.embedLayout else {
      Issue.record("Expected recordWithMedia embed layout")
      return
    }
    #expect(media.slotFrames.count == 2)
    #expect(abs(quote.frame.minY - (media.frame.maxY + FeedRowMetrics.recordWithMediaSpacing)) < 0.001)
    #expect(quote.avatarFrame.size == CGSize(width: FeedRowMetrics.quoteAvatarSize, height: FeedRowMetrics.quoteAvatarSize))
    #expect(quote.textFrame != nil)
    #expect(quote.imagesLayout?.slotFrames.count == 1)
    #expect(abs(layout.actionBarFrame.minY - (quote.frame.maxY + FeedRowMetrics.embedToActionBar)) < 0.001)
  }

    @Test("A text-only quote card is inset like the SwiftUI one, further than a quote with media")
    func quoteCardPadding() throws {
      let base = try input(text: "commentary", displayScale: 3)
      let typography = base.typography
      let quoteText = NSAttributedString(
        string: "Short quote.", attributes: [.font: typography.body, .paragraphStyle: typography.bodyParagraphStyle])
      for (mediaCount, padding) in [
        (0, ConcentricCornerRadius.textOnlyQuoteCardPadding), (1, ConcentricCornerRadius.quoteCardPadding)
      ] {
        let layout = FeedRowLayoutEngine.layout(
          FeedRowLayoutInput(
            postID: base.postID, width: base.width, typography: typography, displayName: base.displayName,
            handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
            contentSignature: base.contentSignature, displayScale: 3,
            embed: .quote(
              .init(text: quoteText, mediaAspectRatio: mediaCount == 0 ? nil : 1.5, mediaCount: mediaCount))))
        guard case .quote(let quote)? = layout.embedLayout else {
          Issue.record("Expected a quote layout")
          return
        }
        let text = try #require(quote.textFrame)
        let contentBottom = quote.imagesLayout?.frame.maxY ?? text.maxY
        #expect(quote.avatarFrame.minX == padding)
        #expect(text.minX == padding)
        #expect(abs(quote.frame.width - text.maxX - padding) < 0.001)
        #expect(abs(quote.frame.height - contentBottom - padding) < 0.001)
      }
    }

  @Test("Native 2-post reply context stacks parent above main post with 6pt gap and centered thread line")
  func twoPostReplyContextLayout() throws {
    let base = try input(text: "Reply body text", displayScale: 3)
    let parentBase = try input(text: "Parent body text", displayScale: 3)
    let parentOnly = FeedRowLayoutEngine.layout(parentBase)
    let replyOnly = FeedRowLayoutEngine.layout(base)
    let combinedInput = FeedRowLayoutInput(
      postID: base.postID, width: base.width, typography: base.typography, displayName: base.displayName,
      handle: base.handle, timeText: base.timeText, verificationSymbol: nil, text: base.text,
      contentSignature: base.contentSignature, displayScale: 3,
      parentPost: .init(
        displayName: parentBase.displayName, handle: parentBase.handle, timeText: parentBase.timeText,
        verificationSymbol: nil, text: parentBase.text, embed: nil))
    let combined = FeedRowLayoutEngine.layout(combinedInput)
    let parent = try #require(combined.parentPostLayout)
    let line = try #require(combined.threadLineFrame)

    #expect(parent.postContainerFrame.minY == FeedRowMetrics.rowTop)
    #expect(abs(parent.postContainerFrame.height - parentOnly.postContainerFrame.height) < 0.001)
    #expect(abs(combined.postContainerFrame.minY - (parent.postContainerFrame.maxY + FeedRowMetrics.parentPostBottom)) < 0.001)
    #expect(abs(combined.postContainerFrame.height - replyOnly.postContainerFrame.height) < 0.001)
    #expect(abs(line.midX - parent.avatarFrame.midX) < 0.001)
    #expect(line.width == FeedRowMetrics.threadLineWidth)
    #expect(abs(line.minY - (FeedRowMetrics.rowTop + FeedRowMetrics.threadLineTopOffset)) < 0.001)
    #expect(abs(line.height - max(0, parent.postContainerFrame.height - FeedRowMetrics.threadLineBottomTrim)) < 0.001)
  }
}
#endif
