import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The post text renderer under the existing `appFont` modifiers. iOS 26's linked `Text` ignores
/// lineHeight, so only that combination uses the same drawing and link handling as native rows.
struct PostAttributedText: View {
  let attributedString: AttributedString
  var textColor: Color = .primary
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.font) private var font
  @Environment(\.fontResolutionContext) private var fontResolutionContext
  @Environment(\.fontManager) private var fontManager
  @Environment(\.openURL) private var openURL
  @State private var pendingWarning: PostLinkWarning?
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?

  init(_ attributedString: AttributedString, textColor: Color = .primary) {
    self.attributedString = attributedString
    self.textColor = textColor
  }

  var body: some View {
    #if os(iOS)
    if #available(iOS 27.0, *) {
        linkedText
    } else if #available(iOS 26.0, *), let factor = fontManager.lineHeightFactor,
      Self.containsLinks(attributedString) {
      let _ = (colorScheme, theme)
      let resolvedFont = (font ?? .body).resolve(in: fontResolutionContext).ctFont as UIFont
      TightLinkedPostText(
        text: TightLinkedPostText.makeText(
          attributedString, font: resolvedFont, color: UIColor(textColor),
          kerning: fontManager.letterSpacingValue, factor: factor, fontContext: fontResolutionContext),
        placement: .resolve(font: resolvedFont, factor: factor),
        onOpenLink: { url in openURL(url) },
        linkPreviewBrowser: sceneContext?.urlHandler)
    } else {
        linkedText
    }
    #else
      linkedText
    #endif
  }

  /// The iOS 26 tight-line-height branch uses FeedPostTextView's own confirmation.
  /// Intercept SwiftUI's Text links here before forwarding to the enclosing scene.
  @ViewBuilder private var linkedText: some View {
    if Self.containsLinks(attributedString) {
      guardedLinkText
    } else {
      Text(attributedString)
    }
  }

  private var guardedLinkText: some View {
    Text(attributedString)
      .environment(
        \.openURL,
        OpenURLAction { url in
          if URLSchemePolicy.isWeb(url), !URLSchemePolicy.isValidatedWebURL(url) { return .discarded }
          if let warning = PostLinkWarning.warning(for: url, in: self.attributedString) {
            self.pendingWarning = warning
          } else {
            self.openURL(url)
          }
          return .handled
        }
      )
      .alert(
        pendingWarning?.title ?? "",
        isPresented: Binding(
          get: { self.pendingWarning != nil },
          set: { if !$0 { self.pendingWarning = nil } }
        ),
        presenting: pendingWarning
      ) { warning in
        Button("Cancel", role: .cancel) {}
        Button("Open Link") { self.openURL(warning.url) }
      } message: { warning in
        Text(verbatim: warning.message)
      }
  }

  @inline(__always)
  private static func containsLinks(_ attributedString: AttributedString) -> Bool {
    for run in attributedString.runs where run.link != nil {
      return true
    }
    return false
  }
}

#if os(iOS)
/// A self-sizing adapter around the native row's text view with bounded caching of exact text measurements.
struct TightLinkedPostText: UIViewRepresentable {
  let text: NSAttributedString
  let placement: AppLineHeightPlacement
  var onOpenLink: (URL) -> Void
  weak var linkPreviewBrowser: LinkPreviewBrowsing?

  private struct HeightCacheKey: Hashable {
    let text: NSAttributedString
    let width: CGFloat

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.text === rhs.text && lhs.width == rhs.width
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(ObjectIdentifier(text))
      hasher.combine(width)
    }
  }

  private final class LayoutCache: @unchecked Sendable {
    static let shared = LayoutCache()
    private let lock = NSLock()
    private var heightEntries: [HeightCacheKey: CGFloat] = Dictionary(minimumCapacity: 512)
    private let maxHeightEntries = 1024

    private init() {
      NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification,
        object: nil,
        queue: nil
      ) { [weak self] _ in
        self?.clear()
      }
    }

    func getHeight(_ key: HeightCacheKey) -> CGFloat? {
      lock.withLock { heightEntries[key] }
    }

    func setHeight(_ height: CGFloat, for key: HeightCacheKey) {
      lock.withLock {
        if heightEntries.count >= maxHeightEntries {
          heightEntries.removeAll(keepingCapacity: true)
        }
        heightEntries[key] = height
      }
    }

    func clear() {
      lock.withLock {
        heightEntries.removeAll(keepingCapacity: true)
      }
    }
  }

  static func makeText(
    _ attributedString: AttributedString, font: UIFont, color: UIColor, kerning: CGFloat, factor: CGFloat,
    fontContext: Font.Context? = nil
  ) -> NSAttributedString {
    let output = NSMutableAttributedString(attributedString)
    let all = NSRange(location: 0, length: output.length)
    let resolvedPlacement = AppLineHeightPlacement.resolve(font: font, factor: factor)
    let defaultParagraph: NSParagraphStyle = {
      let p = NSMutableParagraphStyle()
      p.lineSpacing = 0
      p.lineBreakMode = .byWordWrapping
      resolvedPlacement.apply(to: p)
      return p.copy() as? NSParagraphStyle ?? p
    }()

    output.enumerateAttributes(in: all) { attributes, range, _ in
      if let existing = attributes[.paragraphStyle] as? NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.setParagraphStyle(existing)
        paragraph.lineSpacing = 0
        paragraph.lineBreakMode = .byWordWrapping
        resolvedPlacement.apply(to: paragraph)
        output.addAttribute(.paragraphStyle, value: paragraph, range: range)
      } else {
        output.addAttribute(.paragraphStyle, value: defaultParagraph, range: range)
      }
      if attributes[.font] == nil { output.addAttribute(.font, value: font, range: range) }
      if attributes[.foregroundColor] == nil { output.addAttribute(.foregroundColor, value: color, range: range) }
      output.addAttribute(.kern, value: kerning, range: range)
      if let url = attributes[.link] as? URL {
        output.removeAttribute(.link, range: range)
        output.addAttribute(.feedLink, value: url, range: range)
      }
    }

    for run in attributedString.runs {
      let hasColor = run.foregroundColor != nil
      let hasUnderline = run.underlineStyle == .single
      let hasFont = run.font != nil && fontContext != nil
      guard hasColor || hasUnderline || hasFont else { continue }

      let range = NSRange(run.range, in: attributedString)
      if let runColor = run.foregroundColor {
        output.addAttribute(.foregroundColor, value: UIColor(runColor), range: range)
      }
      if hasUnderline {
        output.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
      }
      if #available(iOS 26.0, *), let runFont = run.font, let fontContext {
        output.addAttribute(.font, value: runFont.resolve(in: fontContext).ctFont as UIFont, range: range)
      }
    }

    return NSAttributedString(attributedString: output)
  }

  static func measuredHeight(for text: NSAttributedString, width: CGFloat) -> CGFloat {
    let key = HeightCacheKey(text: text, width: width)
    if let cached = LayoutCache.shared.getHeight(key) {
      return cached
    }
    let measured = FeedRowLayoutEngine.textHeight(text, width: width)
    LayoutCache.shared.setHeight(measured, for: key)
    return measured
  }

  func makeUIView(context: Context) -> FeedPostTextView {
    FeedPostTextView()
  }

  func updateUIView(_ view: FeedPostTextView, context: Context) {
    if view.attributedText !== text && view.attributedText != text {
      view.attributedText = text
    }
    view.linePlacement = placement
    view.onOpenLink = onOpenLink
    view.linkPreviewBrowser = linkPreviewBrowser
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: FeedPostTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
    let height = Self.measuredHeight(for: text, width: width)
    let scale = max(context.environment.displayScale, 1)
    return CGSize(width: width, height: ceil(height * scale - 0.0001) / scale)
  }
}
#endif
