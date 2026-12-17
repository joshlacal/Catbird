//
//  SelectableTextView.swift
//  Catbird
//
//  Created by Claude Code on 8/13/25.
//

import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
fileprivate struct SelectableTextRenderKey: Equatable {
  let attributedString: AttributedString
  let textSize: CGFloat?
  let textStyle: Font.TextStyle
  let textDesign: Font.Design
  let textWeight: Font.Weight
  let fontWidth: CGFloat?
  let lineSpacing: CGFloat
  let letterSpacing: CGFloat
  let dynamicTypeSize: DynamicTypeSize
  let fontGeneration: Int
}

// Custom UITextView that properly sizes itself and allows text selection
class SelectableSelfSizingTextView: UITextView {
  private var cachedMeasurementWidth: CGFloat = -1
  private var cachedMeasurementHeight: CGFloat = -1
  private var cachedMeasurementLength: Int = -1
  fileprivate weak var renderedFontManager: FontManager?
  fileprivate var currentRenderKey: SelectableTextRenderKey?

  func invalidateMeasurement() {
    cachedMeasurementWidth = -1
    cachedMeasurementHeight = -1
    cachedMeasurementLength = -1
    invalidateIntrinsicContentSize()
  }

  override var attributedText: NSAttributedString! {
    didSet {
      invalidateMeasurement()
    }
  }

  override var text: String! {
    didSet {
      invalidateMeasurement()
    }
  }

  override var font: UIFont? {
    didSet {
      invalidateMeasurement()
    }
  }

  private func measuredHeight(for width: CGFloat) -> CGFloat? {
    guard width.isFinite, width > 0 else { return nil }

    let currentLength = attributedText?.length ?? 0
    if abs(width - cachedMeasurementWidth) < 0.5,
       currentLength == cachedMeasurementLength,
       cachedMeasurementHeight > 0 {
      return cachedMeasurementHeight
    }

    // Measure via TextKit 2 only. Touching `layoutManager` (even once) drops
    // the view into TextKit 1 compatibility mode, which cannot render
    // NSAdaptiveImageGlyph runs (inline Bluemoji/Genmoji draw as nothing).
    guard let textLayoutManager = textContainer.textLayoutManager else { return nil }

    // Measuring lays the live text container out at the probe width. SwiftUI
    // also probes with widths other than the final one (an unbounded width
    // while it checks flexibility), and if the view's frame then comes back
    // unchanged, UIKit never resets the container. The text would stay laid
    // out on one long line past the view's edge, so put the container back to
    // the view's own width once the measurement is done.
    defer { syncTextContainerWidthToBounds() }

    textContainer.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
    textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)

    // Get the used rect which accounts for all text content
    let usedRect = textLayoutManager.usageBoundsForTextContainer

    // Account for font descent and line spacing below the last line
    var additionalBottomSpace: CGFloat = 0
    if let attributedText = attributedText, attributedText.length > 0 {
      let lastCharacterRange = NSRange(location: attributedText.length - 1, length: 1)

      // Get font descent to ensure descenders are visible
      if let font = attributedText.attribute(.font, at: lastCharacterRange.location, effectiveRange: nil) as? UIFont {
        additionalBottomSpace += abs(font.descender)
      }

      // Add line spacing from paragraph style
      if let paragraphStyle = attributedText.attribute(.paragraphStyle, at: lastCharacterRange.location, effectiveRange: nil) as? NSParagraphStyle {
        additionalBottomSpace += paragraphStyle.lineSpacing
        // Also account for line height multiple if set
        if paragraphStyle.lineHeightMultiple > 0 {
          additionalBottomSpace += paragraphStyle.lineSpacing * (paragraphStyle.lineHeightMultiple - 1)
        }
      }
    }

    // Add generous bottom padding to prevent clipping (8pt safety margin)
    let height = ceil(usedRect.height + textContainerInset.top + textContainerInset.bottom + additionalBottomSpace + 8)
    cachedMeasurementWidth = width
    cachedMeasurementHeight = height
    cachedMeasurementLength = currentLength
    return height
  }

  override var intrinsicContentSize: CGSize {
    // Ensure we have a valid width to work with
    let currentWidth = bounds.width > 0 ? bounds.width : frame.width

    if let height = measuredHeight(for: currentWidth) {
      return CGSize(width: UIView.noIntrinsicMetric, height: max(height, 1))
    } else {
      // Fallback for when width isn't available yet
      return CGSize(width: UIView.noIntrinsicMetric, height: 1)
    }
  }

  override func sizeThatFits(_ size: CGSize) -> CGSize {
    if let height = measuredHeight(for: size.width) {
      return CGSize(width: size.width, height: max(height, 1))
    }

    return super.sizeThatFits(size)
  }
  
  private var lastKnownWidth: CGFloat = 0

  /// The container width UIKit's `widthTracksTextView` keeps for the current bounds.
  private var boundsContainerWidth: CGFloat {
    bounds.width - textContainerInset.left - textContainerInset.right
  }

  /// Returns the text container to the view's width after an off-width
  /// measurement. Before the first layout pass there is no width to track,
  /// and UIKit sets the container when the frame is first assigned.
  private func syncTextContainerWidthToBounds() {
    guard textContainer.widthTracksTextView else { return }
    let targetWidth = boundsContainerWidth
    guard targetWidth > 0, abs(textContainer.size.width - targetWidth) > 0.5 else { return }
    textContainer.size = CGSize(width: targetWidth, height: textContainer.size.height)
  }

  override func layoutSubviews() {
    syncTextContainerWidthToBounds()
    super.layoutSubviews()

    // Invalidate synchronously when width changes to prevent truncation on first render.
    let currentWidth = bounds.width
    if abs(currentWidth - lastKnownWidth) > 1 {
      lastKnownWidth = currentWidth
      invalidateMeasurement()
    }
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    // When the view is added to a window (e.g. during navigation push),
    // bounds.width is now correct. Invalidate only if width has actually changed.
    if window != nil {
      let currentWidth = bounds.width
      if abs(currentWidth - lastKnownWidth) > 1 {
        lastKnownWidth = currentWidth
        invalidateMeasurement()
        setNeedsLayout()
      }
    }
  }
}

struct SelectableTextView: UIViewRepresentable {
  let attributedString: AttributedString
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.fontManager) private var fontManager
    
  private var textDesign: Font.Design
  private var textWeight: Font.Weight
  private var lineSpacing: CGFloat
  private var letterSpacing: CGFloat
  private var textStyle: Font.TextStyle
  private var textSize: CGFloat?
  private var fontWidth: CGFloat?

  // Public initializer
  public init(attributedString: AttributedString) {
    self.attributedString = attributedString
    self.textSize = nil
    self.textStyle = .body
    self.textDesign = .default
    self.textWeight = .regular
    self.fontWidth = nil
    self.lineSpacing = 1.6
    self.letterSpacing = 0.2
  }
    
  public init(
      attributedString: AttributedString,
      textSize: CGFloat? = nil,
      textStyle: Font.TextStyle = .body,
      textDesign: Font.Design = .default,
      textWeight: Font.Weight = .regular,
      fontWidth: CGFloat? = nil,
      lineSpacing: CGFloat = 1.6,
      letterSpacing: CGFloat = 0.2
  ) {
      self.attributedString = attributedString
      self.textSize = textSize
      self.textStyle = textStyle
      self.textDesign = textDesign
      self.textWeight = textWeight
      self.fontWidth = fontWidth
      self.lineSpacing = lineSpacing
      self.letterSpacing = letterSpacing
  }

  func makeUIView(context: Context) -> SelectableSelfSizingTextView {
    let textView = SelectableSelfSizingTextView()
    
    // Configure basic properties
    textView.isEditable = false
    textView.supportsAdaptiveImageGlyph = true
    textView.isSelectable = true  // Enable text selection
    textView.isScrollEnabled = false
    textView.backgroundColor = .clear
    textView.textContainer.lineFragmentPadding = 0
    textView.textContainerInset = .zero
    textView.delegate = context.coordinator
    
    // Enable data detectors for URLs
    textView.dataDetectorTypes = [.link]
    
    // Configure for proper text wrapping and sizing
    textView.textContainer.lineBreakMode = .byWordWrapping
    textView.textContainer.maximumNumberOfLines = 0
    textView.textContainer.widthTracksTextView = true
    textView.textContainer.heightTracksTextView = false
    
    // Set content compression and hugging priorities
    textView.setContentCompressionResistancePriority(.required, for: .vertical)
    textView.setContentHuggingPriority(.required, for: .vertical)
    textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    
    // Accessibility configuration
    textView.isAccessibilityElement = true
    textView.accessibilityTraits = [.staticText]
    textView.adjustsFontForContentSizeCategory = true
    
    // Text selection configuration - enabled for thread main posts
    textView.textDragInteraction?.isEnabled = true
    
    // Disable implicit Core Animation on common layer actions to prevent any fly-in
    let noAnim: [String: CAAction] = [
      "bounds": NSNull(),
      "position": NSNull(),
      "frame": NSNull(),
      "contents": NSNull(),
      "onOrderIn": NSNull(),
      "onOrderOut": NSNull(),
      "opacity": NSNull(),
      "transform": NSNull(),
      "sublayers": NSNull(),
      "hidden": NSNull()
    ]
    textView.layer.actions = noAnim

    return textView
  }
  
  func updateUIView(_ uiView: SelectableSelfSizingTextView, context: Context) {
    let renderKey = SelectableTextRenderKey(
      attributedString: attributedString,
      textSize: textSize,
      textStyle: textStyle,
      textDesign: textDesign,
      textWeight: textWeight,
      fontWidth: fontWidth,
      lineSpacing: lineSpacing,
      letterSpacing: letterSpacing,
      dynamicTypeSize: dynamicTypeSize,
      fontGeneration: fontManager.generation
    )

    if uiView.renderedFontManager !== fontManager || uiView.currentRenderKey != renderKey {
      let rendered = createNSAttributedString(
        from: attributedString, isEmojiOnly: extractPlainText(from: attributedString).containsOnlyEmojis
      )

      UIView.performWithoutAnimation {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        Self.show(rendered.text, linePlacement: rendered.linePlacement, in: uiView)
      }
      uiView.renderedFontManager = fontManager
      uiView.currentRenderKey = renderKey
    }
    
    // Apply theme colors only when changed
    let _ = catbirdTheme
    let effectiveColorScheme = appState.themeManager.effectiveColorScheme(for: colorScheme)
    let increaseContrast = colorSchemeContrast == .increased || appState.appSettings.effectiveIncreaseContrast
    let newTextColor = UIColor(
      Color.dynamicText(
        appState.themeManager,
        style: .primary,
        currentScheme: effectiveColorScheme,
        increaseContrast: increaseContrast
      )
    )
    if uiView.textColor != newTextColor {
      uiView.textColor = newTextColor
    }
    let newTintColor = UIColor(
      appState.themeManager.activeAccentChrome(
        for: effectiveColorScheme,
        contrast: increaseContrast ? .increased : .standard
      )
    )
    if uiView.tintColor != newTintColor {
      uiView.tintColor = newTintColor
    }
    let newLinkColor = UIColor(appState.themeManager.activeAccentText(for: effectiveColorScheme))
    if (uiView.linkTextAttributes[.foregroundColor] as? UIColor) != newLinkColor {
      uiView.linkTextAttributes = [.foregroundColor: newLinkColor]
    }
    // Update coordinator with current environment values
    context.coordinator.sceneContext = sceneContext
  }
  
  /// Shows `text` in `textView`. Text with a constant line height ("Tight", `linePlacement`) is
  /// inset by its glyph offset, so its lines sit where SwiftUI's `Text` draws them and the first
  /// line's ascenders, accents and emoji stay inside the view's bounds.
  static func show(
    _ text: NSAttributedString, linePlacement: AppLineHeightPlacement?, in textView: SelectableSelfSizingTextView
  ) {
    let inset = UIEdgeInsets(top: linePlacement?.glyphOffset ?? 0, left: 0, bottom: 0, right: 0)
    let textChanged = textView.attributedText != text
    let insetChanged = textView.textContainerInset != inset
    guard textChanged || insetChanged else { return }
    textView.currentRenderKey = nil
    if textChanged {
      textView.attributedText = text
    }
    if insetChanged {
      textView.textContainerInset = inset
    }
    textView.invalidateMeasurement()
    textView.setNeedsLayout()
  }

  func makeCoordinator() -> Coordinator {
    let coordinator = Coordinator()
    coordinator.sceneContext = sceneContext
    return coordinator
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    uiView: SelectableSelfSizingTextView,
    context: Context
  ) -> CGSize? {
    // An unbounded or missing width (SwiftUI's flexibility probe) falls back
    // to the width the view already has. Returning nil there would hand the
    // view to UIKit's unconstrained sizing, which measures it as one line.
    let proposedWidth = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let width = proposedWidth ?? uiView.bounds.width
    guard width.isFinite, width > 0 else { return nil }

    let fittingSize = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    return CGSize(width: width, height: max(ceil(fittingSize.height), 1))
  }
  
  class Coordinator: NSObject, UITextViewDelegate {
    weak var sceneContext: SceneNavigationContext?
    
    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange) -> Bool {
      guard let sceneContext, !sceneContext.isInvalidated else { return false }
      
      // Handle URL through the app's URL handler on the main thread
      DispatchQueue.main.async {
        guard !sceneContext.isInvalidated else { return }
        _ = sceneContext.urlHandler.handle(URL)
      }
      
      // Return false to prevent default system handling since we're handling it ourselves
      return false
    }
  }
  
  // MARK: - Helper Functions
  
  private func extractPlainText(from attributedString: AttributedString) -> String {
    String(attributedString.characters)
  }
  
  /// The text to show, and where its lines draw when they have a constant line height ("Tight").
  private func createNSAttributedString(
    from attributedString: AttributedString, isEmojiOnly: Bool
  ) -> (text: NSAttributedString, linePlacement: AppLineHeightPlacement?) {
    let nsAttributedString = NSMutableAttributedString(attributedString)
    
    // Calculate effective font size
    let baseSize = textSize ?? Typography.Size.body
    let effectiveSize = isEmojiOnly ? baseSize * 3 : baseSize
    let scaledSize = dynamicTypeScaledSize(fontManager.scaledSize(effectiveSize))
    
    // Create default font with FontManager integration
    let defaultFont = createUIFont(size: scaledSize, weight: textWeight, design: textDesign)
    
    // Enumerate existing attributes and preserve formatting while updating font sizes
    nsAttributedString.enumerateAttributes(in: NSRange(location: 0, length: nsAttributedString.length), options: []) { attributes, range, _ in
      var newAttributes = attributes
      
      // Update font while preserving weight/traits if they exist
      if let existingFont = attributes[.font] as? UIFont {
        // Preserve existing font traits (bold, italic, etc.) but update size
        let newFont = existingFont.withSize(scaledSize)
        newAttributes[.font] = newFont
      } else {
        // No existing font, use default
        newAttributes[.font] = defaultFont
      }
      
      nsAttributedString.setAttributes(newAttributes, range: range)
    }
    
    // Apply line spacing and paragraph style
    let linePlacement = fontManager.lineHeightFactor.map { AppLineHeightPlacement.resolve(font: defaultFont, factor: $0) }
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.lineSpacing = fontManager.getLineSpacing(for: scaledSize) * lineSpacing
    linePlacement?.apply(to: paragraphStyle)
    paragraphStyle.lineBreakMode = .byWordWrapping
    paragraphStyle.alignment = .natural
    
    // Apply letter spacing and paragraph style to entire string
    let letterSpacingValue = fontManager.letterSpacingValue * letterSpacing
    nsAttributedString.addAttribute(.kern, value: letterSpacingValue, range: NSRange(location: 0, length: nsAttributedString.length))
    nsAttributedString.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: nsAttributedString.length))
    
    return (nsAttributedString, linePlacement)
  }
  
  /// Applies the system text size on top of the in-app size setting, so this
  /// text scales with Dynamic Type like the rest of the thread.
  private func dynamicTypeScaledSize(_ size: CGFloat) -> CGFloat {
    guard fontManager.dynamicTypeEnabled else { return size }
    var category = UIContentSizeCategory(dynamicTypeSize)
    if let limit = fontManager.dynamicTypeLimit?.uiContentSizeCategory, category > limit {
      category = limit
    }
    let traits = UITraitCollection(preferredContentSizeCategory: category)
    return UIFontMetrics(forTextStyle: uiTextStyle).scaledValue(for: size, compatibleWith: traits)
  }

  private var uiTextStyle: UIFont.TextStyle {
    switch textStyle {
    case .largeTitle: return .largeTitle
    case .title: return .title1
    case .title2: return .title2
    case .title3: return .title3
    case .headline: return .headline
    case .subheadline: return .subheadline
    case .callout: return .callout
    case .footnote: return .footnote
    case .caption: return .caption1
    case .caption2: return .caption2
    default: return .body
    }
  }

  private func createUIFont(size: CGFloat, weight: Font.Weight, design: Font.Design) -> UIFont {
    let fontWeight: UIFont.Weight
    switch weight {
    case .ultraLight: fontWeight = .ultraLight
    case .thin: fontWeight = .thin  
    case .light: fontWeight = .light
    case .regular: fontWeight = .regular
    case .medium: fontWeight = .medium
    case .semibold: fontWeight = .semibold
    case .bold: fontWeight = .bold
    case .heavy: fontWeight = .heavy
    case .black: fontWeight = .black
    default: fontWeight = .regular
    }
    
    let fontDesign: UIFontDescriptor.SystemDesign
    switch design {
    case .default: fontDesign = .default
    case .serif: fontDesign = .serif
    case .monospaced: fontDesign = .monospaced
    case .rounded: fontDesign = .rounded
    default: fontDesign = .default
    }
    
    if let descriptor = UIFont.systemFont(ofSize: size, weight: fontWeight).fontDescriptor.withDesign(fontDesign) {
      return UIFont(descriptor: descriptor, size: size)
    }
    
    return UIFont.systemFont(ofSize: size, weight: fontWeight)
  }
}
#endif
