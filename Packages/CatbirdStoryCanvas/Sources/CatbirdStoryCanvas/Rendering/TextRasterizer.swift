import CoreGraphics
import CoreText
import Foundation
import simd

#if os(macOS)
  import AppKit
  private typealias PlatformFont = NSFont
#else
  import UIKit
  private typealias PlatformFont = UIFont
#endif

enum TextRasterizer {
  /// Lines placed in a box with its origin at the top left.
  struct Layout {
    fileprivate struct Line {
      let line: CTLine
      let baseline: SIMD2<Double>
      let box: CanvasRect
    }

    let size: SIMD2<Double>
    fileprivate let lines: [Line]
    var lineCount: Int { lines.count }
  }

  static func layout(_ text: StoryText) -> Layout {
    let lines = placedLines(text)
    let padding = SIMD2(text.fontSize * 0.3, text.fontSize * 0.12)
    var bounds: CanvasRect?
    for line in lines {
      // Script faces and stacked accents draw outside their own line box.
      let ink = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
      var area = CanvasRect(center: line.box.center, size: line.box.size + 2 * padding)
      if !ink.isNull, !ink.isEmpty {
        let origin = SIMD2(line.baseline.x + ink.minX, line.baseline.y - ink.maxY)
        area = area.union(CanvasRect(origin: origin - 2, size: [ink.width + 4, ink.height + 4]))
      }
      bounds = bounds?.union(area) ?? area
    }
    guard let bounds else { return Layout(size: [text.fontSize, text.fontSize], lines: []) }
    let moved = lines.map { line in
      Layout.Line(
        line: line.line, baseline: line.baseline - bounds.origin,
        box: CanvasRect(origin: line.box.origin - bounds.origin, size: line.box.size))
    }
    return Layout(size: bounds.size, lines: moved)
  }

  static func bitmap(_ text: StoryText, scale: Double) -> Bitmap? {
    let layout = layout(text)
    let pixels = (layout.size * scale).rounded(.up)
    return Bitmap(width: Int(pixels.x), height: Int(pixels.y)) { context in
      // Core Text draws upward from the bottom left.
      context.scaleBy(x: pixels.x / layout.size.x, y: pixels.y / layout.size.y)
      if let highlight = text.highlight {
        context.setFillColor(highlight.cgColor)
        context.addPath(highlightPath(layout, fontSize: text.fontSize))
        context.fillPath()
      }
      for line in layout.lines {
        context.textPosition = CGPoint(x: line.baseline.x, y: layout.size.y - line.baseline.y)
        CTLineDraw(line.line, context)
      }
    }
  }

  private static func placedLines(_ text: StoryText) -> [Layout.Line] {
    let setter = CTFramesetterCreateWithAttributedString(attributed(text))
    // Tall enough for the longest text at the largest size, one word a line.
    let box = CGRect(x: 0, y: 0, width: StoryText.maximumWidth, height: 1_000_000)
    let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil)
    let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
    var origins = [CGPoint](repeating: .zero, count: lines.count)
    CTFrameGetLineOrigins(frame, CFRange(), &origins)
    return zip(lines, origins).map { line, origin in
      var ascent = CGFloat.zero
      var descent = CGFloat.zero
      let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
      let width = max(0, advance - CTLineGetTrailingWhitespaceWidth(line))
      let baseline = SIMD2(origin.x, box.height - origin.y)
      return Layout.Line(
        line: line, baseline: baseline,
        box: CanvasRect(origin: [baseline.x, baseline.y - ascent], size: [width, ascent + descent]))
    }
  }

  private static func highlightPath(_ layout: Layout, fontSize: Double) -> CGPath {
    let path = CGMutablePath()
    let padding = SIMD2(fontSize * 0.3, fontSize * 0.12)
    for line in layout.lines where line.box.size.x > 0 {
      let box = CanvasRect(center: line.box.center, size: line.box.size + 2 * padding)
      let rect = CGRect(x: box.minX, y: layout.size.y - box.maxY, width: box.size.x, height: box.size.y)
      let radius = min(fontSize * 0.24, min(rect.width, rect.height) / 2)
      path.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
    }
    return path
  }

  private static func attributed(_ text: StoryText) -> CFAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    paragraph.alignment =
      switch text.alignment {
      case .left: .left
      case .center: .center
      case .right: .right
      }
    // Leave room between highlighted lines for their padding.
    if text.highlight != nil { paragraph.lineSpacing = text.fontSize * 0.08 }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font(text),
      .paragraphStyle: paragraph,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): text.color.cgColor
    ]
    return NSAttributedString(string: text.string.isEmpty ? " " : text.string, attributes: attributes)
  }

  private static func font(_ text: StoryText) -> PlatformFont {
    let base = PlatformFont.systemFont(ofSize: text.fontSize, weight: text.isBold ? .bold : .medium)
    let descriptor =
      switch text.typeface {
      case .standard: base.fontDescriptor
      case .rounded: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
      case .serif: base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
      case .monospaced: base.fontDescriptor.withDesign(.monospaced) ?? base.fontDescriptor
      }
    #if os(macOS)
      return NSFont(descriptor: descriptor, size: text.fontSize) ?? base
    #else
      return UIFont(descriptor: descriptor, size: text.fontSize)
    #endif
  }
}
