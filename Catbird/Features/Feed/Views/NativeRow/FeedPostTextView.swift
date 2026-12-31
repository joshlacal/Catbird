#if os(iOS)
import Foundation
import UIKit

// MARK: - Feed Post Text View

/// Draws a post's attributed text with `UILabel` (which also renders `NSAdaptiveImageGlyph`
/// runs on iOS 18+) and resolves taps on `.feedLink` runs with a TextKit 2 layout of the same
/// text at the same width. The layout is built only when a tap needs it, never while scrolling.
///
/// The view claims a tap only when it lands on a link; every other tap reaches the row, which
/// opens the post.
///
/// For VoiceOver the view is one static-text element. It offers the row's own actions
/// (`rowAccessibilityActions`, such as "Open post"), then each link as a custom action; links are
/// also reachable through the Links rotor. Double-tapping the element taps a point that is not on
/// a link, so it opens the post like a tap on plain text. The link accessibility objects are built
/// on first use and discarded when the text changes, so configuring a cell does no accessibility
/// work.
final class FeedPostTextView: UIView, UIGestureRecognizerDelegate {
  private let label = UILabel()
  private lazy var linkTap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
  var onOpenLink: ((URL) -> Void)? {
    didSet { linkMenu.openLink = onOpenLink }
  }
  /// Where a long-pressed link's live preview comes from; `nil` shows no link menu.
  weak var linkPreviewBrowser: LinkPreviewBrowsing? {
    get { linkMenu.browser }
    set { linkMenu.browser = newValue }
  }
  /// The long-press menu of the link under the press, with a live preview of the page.
  private let linkMenu = LinkPreviewContextMenu()
  /// Actions VoiceOver offers before the link actions, such as the row's "Open post". They are
  /// kept when the text changes.
  var rowAccessibilityActions: [UIAccessibilityCustomAction] = []

  var attributedText: NSAttributedString? {
    didSet {
      guard attributedText !== oldValue else { return }
        // Synchronize the inner UILabel's pixel-rounded frame with `bounds` before assigning new
        // attributed text so CoreAnimation never invalidates and reallocates a backing store sized
        // for the previous post's text height.
        if bounds.width > 0 {
          updateLabelFrame()
        }
      label.attributedText = attributedText
      cachedHitTestLayout = nil
      cachedLinkRuns = nil
      cachedLinkActions = nil
      cachedLinkElements = nil
    }
  }

  /// Where the text's lines draw when they have a constant line height ("Tight"): the label
    /// moves down by its `glyphOffset` to draw them where the SwiftUI row's `Text` does. Link hit
  /// testing and link frames move with it.
  var linePlacement: AppLineHeightPlacement? {
    didSet {
      guard linePlacement != oldValue else { return }
        if bounds.width > 0 {
          updateLabelFrame()
        } else {
          setNeedsLayout()
        }
    }
  }

  /// How far below the hit-test layout's lines the label draws them.
  private var glyphOffset: CGFloat { linePlacement?.glyphOffset ?? 0 }

  private struct LinkRun {
    let range: NSRange
    let url: URL
    let name: String
  }

  private var cachedHitTestLayout: HitTestLayout?
  private var cachedLinkRuns: [LinkRun]?
  private var cachedLinkActions: [UIAccessibilityCustomAction]?
  private var cachedLinkElements: [LinkAccessibilityElement]?
  private lazy var linkRotor = UIAccessibilityCustomRotor(systemType: .link) { [weak self] predicate in
    self?.linkRotorItem(for: predicate)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    addSubview(label)
    linkTap.delegate = self
    addGestureRecognizer(linkTap)
    linkMenu.target = { [weak self] point in self?.linkMenuTarget(at: point) }
    addInteraction(linkMenu.interaction)
    isAccessibilityElement = true
    accessibilityTraits = .staticText
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  override func layoutSubviews() {
    super.layoutSubviews()
      updateLabelFrame()
    }

    private func updateLabelFrame() {
    // `UILabel` measures in whole pixels of this screen; a frame computed at a coarser or finer
    // rounding is rounded up to the next pixel so the label never drops its last line.
    let scale = max(traitCollection.displayScale, 1)
    let textFrame = CGRect(x: 0, y: 0, width: bounds.width, height: ceil(bounds.height * scale) / scale)
    let target = linePlacement?.labelFrame(textFrame: textFrame) ?? textFrame
    if label.frame != target {
      label.frame = target
    }
  }

  // MARK: - Link Hit Testing

  /// The text stack used for one hit test. It owns all three objects because
  /// `NSTextLayoutManager` only holds its content manager weakly.
  private struct HitTestLayout {
    let width: CGFloat
    let direction: UIUserInterfaceLayoutDirection
    let text: NSAttributedString
    let content: NSTextContentStorage
    let manager: NSTextLayoutManager
    let container: NSTextContainer
  }

  /// `text` with every `.natural` paragraph alignment replaced by the side `UILabel` draws it on.
  /// `UILabel` resolves `.natural` from the interface direction, so a right-to-left paragraph in
  /// a left-to-right app is drawn left-aligned; TextKit 2 resolves it from the paragraph's own
  /// direction and would right-align it.
  private func resolvingNaturalAlignment(of text: NSAttributedString) -> NSAttributedString {
    let resolved: NSTextAlignment
    if label.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirection.rightToLeft {
      resolved = NSTextAlignment.right
    } else {
      resolved = NSTextAlignment.left
    }
    let output = NSMutableAttributedString(attributedString: text)
    let key = NSAttributedString.Key.paragraphStyle
    var location = 0
    while location < output.length {
      var run = NSRange(location: 0, length: 0)
      let existing = output.attribute(key, at: location, effectiveRange: &run) as? NSParagraphStyle
      let style = NSMutableParagraphStyle()
      if let existing {
        style.setParagraphStyle(existing)
      }
      if style.alignment == NSTextAlignment.natural {
        style.alignment = resolved
        output.addAttribute(key, value: style, range: run)
      }
      location = NSMaxRange(run)
    }
    return output
  }

  /// The layout for the current text, width and interface direction. It is built on first use
  /// (a tap, or VoiceOver asking for a link's position) and kept until one of them changes.
  private var hitTestLayout: HitTestLayout? {
    guard let text = attributedText, text.length > 0, bounds.width > 0 else { return nil }
    let direction = label.effectiveUserInterfaceLayoutDirection
    if let cachedHitTestLayout, cachedHitTestLayout.width == bounds.width, cachedHitTestLayout.direction == direction {
      return cachedHitTestLayout
    }
    let content = NSTextContentStorage()
    content.attributedString = resolvingNaturalAlignment(of: text)
    let manager = NSTextLayoutManager()
    content.addTextLayoutManager(manager)
    let container = NSTextContainer(size: CGSize(width: bounds.width, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    manager.textContainer = container
    manager.ensureLayout(for: manager.documentRange)
    let layout = HitTestLayout(
      width: bounds.width, direction: direction, text: text, content: content, manager: manager, container: container)
    cachedHitTestLayout = layout
    return layout
  }

  /// The line of `fragment` at `point` (fragment coordinates). A line owns the spacing below
  /// it, so a tap between two lines still resolves to the line above.
  private func line(at point: CGPoint, in fragment: NSTextLayoutFragment) -> NSTextLineFragment? {
    let lines = fragment.textLineFragments
    for (index, line) in lines.enumerated() {
      let frame = line.typographicBounds
      guard point.x >= frame.minX, point.x <= frame.maxX, point.y >= frame.minY else { continue }
      if index + 1 < lines.count {
        if point.y < lines[index + 1].typographicBounds.minY { return line }
      } else if point.y <= frame.maxY {
        return line
      }
    }
    return nil
  }

  private func link(at viewPoint: CGPoint, in layout: HitTestLayout) -> URL? {
    linkRun(at: viewPoint, in: layout)?.url
  }

  /// The link under `viewPoint` and the full range of its run.
  private func linkRun(at viewPoint: CGPoint, in layout: HitTestLayout) -> (url: URL, range: NSRange)? {
    // The layout places the lines where TextKit does; the label draws them `glyphOffset` lower,
    // and the band that opens above the first line belongs to it.
    let point = CGPoint(x: viewPoint.x, y: viewPoint.y < 0 ? viewPoint.y : max(0, viewPoint.y - glyphOffset))
    // The view is as tall as the text rounded up to a whole point, and glyphs such as Arabic
    // descenders reach a fraction of a point below the last line's typographic bounds.
    let usedBottom = layout.manager.usageBoundsForTextContainer.maxY
    guard point.y >= 0, point.y < ceil(usedBottom) else { return nil }
    let probe = CGPoint(x: point.x, y: min(point.y, usedBottom - 0.01))
    guard let fragment = layout.manager.textLayoutFragment(for: probe) else { return nil }
    let origin = fragment.layoutFragmentFrame.origin
    let local = CGPoint(x: probe.x - origin.x, y: probe.y - origin.y)
    guard let line = line(at: local, in: fragment) else { return nil }
    // `characterIndex(for:)` takes a point relative to the line (right-aligned and indented
    // lines do not start at x = 0), answers relative to the paragraph the fragment lays out,
    // and returns the first character of the next line for points past the end of this one.
    let lineOrigin = line.typographicBounds.origin
    let index = line.characterIndex(for: CGPoint(x: local.x - lineOrigin.x, y: local.y - lineOrigin.y))
    guard NSLocationInRange(index, line.characterRange) else { return nil }
    let fragmentStart = layout.content.offset(
      from: layout.content.documentRange.location, to: fragment.rangeInElement.location)
    let character = fragmentStart + index
    guard character >= 0, character < layout.text.length else { return nil }
    var range = NSRange(location: NSNotFound, length: 0)
    guard
      let url = layout.text.attribute(
        .feedLink, at: character, longestEffectiveRange: &range,
        in: NSRange(location: 0, length: layout.text.length)) as? URL
    else { return nil }
    return (url, range)
  }

  /// The link menu's target at `point`: the link there and the lines it covers, which lift
  /// while the menu is shown. Only web links have a menu.
  private func linkMenuTarget(at point: CGPoint) -> LinkPreviewContextMenu.Target? {
    guard linkPreviewBrowser != nil, let layout = hitTestLayout,
        let run = linkRun(at: point, in: layout), URLSchemePolicy.isValidatedWebURL(run.url),
        PostLinkWarning(url: run.url, label: layout.text.attributedSubstring(from: run.range).string) == nil
    else { return nil }
    return LinkPreviewContextMenu.Target(url: run.url, rects: rects(of: run.range))
  }

  /// The link under `point`, laid out the way the label draws the text.
  func link(at point: CGPoint) -> URL? {
    guard let layout = hitTestLayout else { return nil }
    return link(at: point, in: layout)
  }

  /// Opens the link under `point`, if any.
  func activateLink(at point: CGPoint) {
      guard let layout = hitTestLayout, let run = linkRun(at: point, in: layout) else { return }
      _ = openLink(run.url, range: run.range)
  }

  /// The rectangles, in this view's coordinates, that the text of `range` occupies; one per line.
  private func rects(of range: NSRange) -> [CGRect] {
    guard let layout = hitTestLayout else { return [] }
    let documentStart = layout.content.documentRange.location
    guard let start = layout.content.location(documentStart, offsetBy: range.location),
      let end = layout.content.location(start, offsetBy: range.length),
      let textRange = NSTextRange(location: start, end: end)
    else { return [] }
    var rects: [CGRect] = []
    let offset = glyphOffset
    layout.manager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
      rects.append(frame.offsetBy(dx: 0, dy: offset))
      return true
    }
    return rects
  }

  // MARK: - Gestures

  /// Only claim taps on a link; any other tap falls through to the row, which opens the post.
  override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
    guard recognizer === linkTap else { return super.gestureRecognizerShouldBegin(recognizer) }
    return link(at: recognizer.location(in: self)) != nil
  }

  @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
    activateLink(at: recognizer.location(in: self))
  }

  // MARK: - Accessibility

  override var accessibilityLabel: String? {
    get { attributedText?.string }
    set {}
  }

  private var linkRuns: [LinkRun] {
    if let cachedLinkRuns { return cachedLinkRuns }
    var runs: [LinkRun] = []
    if let text = attributedText {
      text.enumerateAttribute(.feedLink, in: NSRange(location: 0, length: text.length)) { value, range, _ in
        guard let url = value as? URL else { return }
        let name = text.attributedSubstring(from: range).string.trimmingCharacters(in: .whitespacesAndNewlines)
        runs.append(LinkRun(range: range, url: url, name: name.isEmpty ? url.absoluteString : name))
      }
    }
    cachedLinkRuns = runs
    return runs
  }

  /// The row's actions, then one action per link, named after the link's text.
  override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
    get {
      let actions = rowAccessibilityActions + linkActions
      return actions.isEmpty ? nil : actions
    }
    set {}
  }

  private var linkActions: [UIAccessibilityCustomAction] {
    if let cachedLinkActions { return cachedLinkActions }
    let actions = linkRuns.map { run in
      UIAccessibilityCustomAction(name: run.name) { [weak self] _ in
          self?.openLink(run.url, range: run.range) ?? false
      }
    }
    cachedLinkActions = actions
    return actions
  }

  /// The Links rotor steps through the post's links.
  override var accessibilityCustomRotors: [UIAccessibilityCustomRotor]? {
    get { linkRuns.isEmpty ? nil : [linkRotor] }
    set {}
  }

  private var linkElements: [LinkAccessibilityElement] {
    if let cachedLinkElements { return cachedLinkElements }
    let elements = linkRuns.map { LinkAccessibilityElement(textView: self, url: $0.url, range: $0.range, name: $0.name) }
    cachedLinkElements = elements
    return elements
  }

  private func linkRotorItem(for predicate: UIAccessibilityCustomRotorSearchPredicate) -> UIAccessibilityCustomRotorItemResult? {
    let elements = linkElements
    let current = elements.firstIndex { $0 === predicate.currentItem.targetElement }
    let target: Int
    switch predicate.searchDirection {
    case .next: target = current.map { $0 + 1 } ?? 0
    case .previous: target = current.map { $0 - 1 } ?? elements.count - 1
    @unknown default: return nil
    }
    guard elements.indices.contains(target) else { return nil }
    return UIAccessibilityCustomRotorItemResult(targetElement: elements[target], targetRange: nil)
  }

  fileprivate func screenFrame(ofLinkAt range: NSRange) -> CGRect {
    let rects = rects(of: range)
    guard let first = rects.first else { return .zero }
    return UIAccessibility.convertToScreenCoordinates(rects.dropFirst().reduce(first) { $0.union($1) }, in: self)
  }

  fileprivate func screenPath(ofLinkAt range: NSRange) -> UIBezierPath? {
    let path = UIBezierPath()
    for rect in rects(of: range) { path.append(UIBezierPath(rect: rect)) }
    return path.isEmpty ? nil : UIAccessibility.convertToScreenCoordinates(path, in: self)
  }

    /// Taps, VoiceOver actions and the Links rotor take the same path. A reused row must
    /// never open a URL from an accessibility element belonging to the previous post.
    fileprivate func openLink(_ url: URL, range: NSRange) -> Bool {
      guard let onOpenLink, let text = attributedText, range.location < text.length else { return false }
      var currentRange = NSRange()
      let target =
        text.attribute(
          .feedLink, at: range.location, longestEffectiveRange: &currentRange,
          in: NSRange(location: 0, length: text.length)
        ) as? URL
      guard target == url, currentRange == range else { return false }
      if URLSchemePolicy.isWeb(url) {
        guard URLSchemePolicy.isValidatedWebURL(url) else { return false }
        if let warning = PostLinkWarning(url: url, label: text.attributedSubstring(from: range).string) {
          guard var presenter = window?.rootViewController else { return false }
          while let presented = presenter.presentedViewController { presenter = presented }
          guard isDescendant(of: presenter.view), !presenter.isBeingDismissed else { return false }
          let alert = UIAlertController(title: warning.title, message: warning.message, preferredStyle: .alert)
          alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
          alert.addAction(
            UIAlertAction(title: String(localized: "Open Link"), style: .default) { _ in
              onOpenLink(url)
            })
          presenter.present(alert, animated: true)
          return true
        }
      }
    onOpenLink(url)
    return true
  }

  /// The point VoiceOver taps when the element is double-tapped: the point nearest the center
  /// that is not on a link, so the tap goes to the row and opens the post instead of whichever
  /// link happens to sit at the center. Text that is nothing but links has no such point and
  /// uses the center.
  var plainTextActivationPoint: CGPoint {
    let center = CGPoint(x: bounds.midX, y: bounds.midY)
    guard !linkRuns.isEmpty, let layout = hitTestLayout, link(at: center, in: layout) != nil else { return center }
    let step: CGFloat = 6
    var best: (point: CGPoint, distance: CGFloat)?
    for row in stride(from: step / 2, to: bounds.height, by: step) {
      for column in stride(from: step / 2, to: bounds.width, by: step) {
        let point = CGPoint(x: column, y: row)
        let distance = hypot(point.x - center.x, point.y - center.y)
        if distance < (best?.distance ?? .greatestFiniteMagnitude), link(at: point, in: layout) == nil {
          best = (point, distance)
        }
      }
    }
    return best?.point ?? center
  }

  override var accessibilityActivationPoint: CGPoint {
    get {
      // UIKit converts rectangles; a zero-size rectangle carries the point.
      UIAccessibility.convertToScreenCoordinates(CGRect(origin: plainTextActivationPoint, size: .zero), in: self).origin
    }
    set {}
  }
}

// MARK: - Link Accessibility Element

/// One link of a post's text as a VoiceOver rotor target. Its frame is computed from the text
/// layout when VoiceOver asks, so it is current after a width change.
private final class LinkAccessibilityElement: UIAccessibilityElement {
  private weak var textView: FeedPostTextView?
  private let url: URL
  private let range: NSRange

  init(textView: FeedPostTextView, url: URL, range: NSRange, name: String) {
    self.textView = textView
    self.url = url
    self.range = range
    super.init(accessibilityContainer: textView)
    accessibilityLabel = name
    accessibilityTraits = .link
  }

  override var accessibilityFrame: CGRect {
    get { textView?.screenFrame(ofLinkAt: range) ?? .zero }
    set {}
  }

  override var accessibilityPath: UIBezierPath? {
    get { textView?.screenPath(ofLinkAt: range) }
    set {}
  }

  override func accessibilityActivate() -> Bool {
      textView?.openLink(url, range: range) ?? false
  }
}
#endif
