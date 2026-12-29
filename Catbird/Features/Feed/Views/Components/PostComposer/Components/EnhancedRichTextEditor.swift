//
//  EnhancedRichTextEditor.swift
//  Catbird
//
//  Created by Josh LaCalamito on 12/18/23.
//

import Petrel
import SwiftUI
import UniformTypeIdentifiers
import os

// MARK: - Link Creation Protocol

protocol LinkCreationDelegate: AnyObject {
    func requestLinkCreation(for text: String, in range: NSRange)
}

#if os(iOS)
import UIKit
import UniformTypeIdentifiers

// MARK: - Custom UITextView with Link Menu Support

class LinkEditableTextView: UITextView {
    weak var linkCreationDelegate: LinkCreationDelegate?
    var requestFocusOnAttach: Bool = false
    var onLayoutWidthChange: ((UITextView) -> Void)?
    private var lastLayoutWidth: CGFloat = 0
    var onAdaptiveImageInput: ((NSAdaptiveImageGlyph) -> Void)?

    override func insert(_ adaptiveImageGlyph: NSAdaptiveImageGlyph, replacementRange: UITextRange) {
        if let onAdaptiveImageInput {
            onAdaptiveImageInput(adaptiveImageGlyph)
        } else {
            super.insert(adaptiveImageGlyph, replacementRange: replacementRange)
        }
    }


    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width.isFinite, width > 0, abs(width - lastLayoutWidth) > 0.5 else { return }
        lastLayoutWidth = width
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onLayoutWidthChange?(self)
        }
    }
    
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        
        // Only add "Create Link" if there's selected text
      guard linkCreationDelegate != nil, selectedRange.length > 0,
              !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            logger.debug("📝 buildMenu: No valid text selected")
            return
        }
        
        logger.debug("📝 buildMenu: Adding Create Link action for selected text: '\(self.selectedText)'")
        
        let createLinkAction = UIAction(
            title: String(localized: "Create Link", comment: "Edit menu action to turn selected text into a link"),
            image: UIImage(systemName: "link"),
            identifier: UIAction.Identifier("createLink")
        ) { [weak self] _ in
            guard let self = self else { return }
            let capturedText = self.selectedText
            let capturedRange = self.selectedRange
            logger.debug("📝 Create Link action triggered with text: '\(capturedText)' range: \(capturedRange)")
            self.linkCreationDelegate?.requestLinkCreation(for: capturedText, in: capturedRange)
        }
        
        // Add our custom action to the standard edit menu
        let linkMenu = UIMenu(title: "", options: .displayInline, children: [createLinkAction])
        builder.insertSibling(linkMenu, afterMenu: .standardEdit)
    }
    
    private var selectedText: String {
        guard selectedRange.length > 0,
              let textRange = selectedTextRange else { return "" }
        return text(in: textRange) ?? ""
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if requestFocusOnAttach, window != nil, !isFirstResponder {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, !self.isFirstResponder else { return }
                _ = self.becomeFirstResponder()
                // Only request focus once on attach; avoid repeated "relaunch" effects
                self.requestFocusOnAttach = false
            }
        }
    }
}

  private final class UncheckedPasteItemBox: @unchecked Sendable {
    let item: UITextPasteItem
    init(_ item: UITextPasteItem) { self.item = item }
  }

  private struct TrackingPasteContext: @unchecked Sendable {
    let previousText: String
    let previousSelection: NSRange
    let previousLinkFacets: [RichTextFacetUtils.LinkFacet]
    let onStripped: TrackingLinkStrippedCallback
  }

  // MARK: - Enhanced Rich Text Editor with Link Support

  @MainActor
  private func composerDefaultBodyFont(_ fontManager: FontManager = .environmentDefault) -> UIFont {
    AppUIFont.font(fontManager, size: Typography.Size.body, weight: .regular, textStyle: .body)
  }

  struct EnhancedRichTextEditor: UIViewRepresentable {
    @Environment(\.fontManager) private var fontManager
  @Binding var attributedText: NSAttributedString
  @Binding var linkFacets: [RichTextFacetUtils.LinkFacet]
  // Optional: when set, the editor will move the caret to this range, then clear it.
  @Binding var pendingSelectionRange: NSRange?
  
  let placeholder: String
  let onMediaPasted: ([NSItemProvider]) -> Void
  let onTextChanged: (NSAttributedString, Int) -> Void
  let onLinkCreationRequested: (String, NSRange) -> Void
    var onTrackingLinkStripped: TrackingLinkStrippedCallback?
  var focusOnAppear: Bool = false
  // When this value changes, we explicitly request first responder again
  var focusActivationID: UUID? = nil
  
  // Keyboard toolbar actions
  var onPhotosAction: (() -> Void)?
  var onVideoAction: (() -> Void)?
  var onAudioAction: (() -> Void)?
  var onGifAction: (() -> Void)?
  var onLabelsAction: (() -> Void)?
  var onThreadgateAction: (() -> Void)?
  var onLanguageAction: (() -> Void)?
  var onThreadAction: (() -> Void)?
  var onLinkAction: (() -> Void)?
  var allowTenor: Bool = false
    var textOnly = false

  // Optional callback to receive the created UITextView
  // Used to wire up activeRichTextView reference in PostComposerViewModel
  var onTextViewCreated: ((UITextView) -> Void)?
  // Notify SwiftUI when the intrinsic height changes so the field can grow instead of scrolling
  var onHeightChange: ((CGFloat) -> Void)?
  // Floor returned from sizeThatFits so empty/short editors remain easy to tap without expanding
  // to fill the entire composer scroll viewport and pushing media previews below the keyboard.
  var minHeight: CGFloat = 1
  
  // Public method to sanitize text (call before submission)
  static func sanitizeTextView(_ textView: UITextView) {
    let sanitized = textView.attributedText.ctb_keepOnlyLinkAttribute()
    if sanitized != textView.attributedText {
      let previousSelectedRange = textView.selectedRange
        let font = textView.font ?? composerDefaultBodyFont()
      let withFont = applyDefaultFontIfMissing(sanitized, defaultFont: font)
      textView.attributedText = withFont
      if previousSelectedRange.location <= textView.text.count {
        textView.selectedRange = previousSelectedRange
      }
    }
  }
  
  private static func applyDefaultFontIfMissing(_ source: NSAttributedString, defaultFont: UIFont) -> NSAttributedString {
    let mutable = NSMutableAttributedString(attributedString: source)
    var location = 0
    while location < mutable.length {
      var range = NSRange(location: 0, length: 0)
      let attrs = mutable.attributes(at: location, effectiveRange: &range)
      var needsUpdate = false
      var newAttrs = attrs
      
      if attrs[.font] == nil {
        newAttrs[.font] = defaultFont
        needsUpdate = true
      }
      
      if attrs[.foregroundColor] == nil {
        newAttrs[.foregroundColor] = UIColor.label
        needsUpdate = true
      }
      
      if needsUpdate {
        mutable.setAttributes(newAttrs, range: range)
      }
      
      location = range.location + range.length
    }
    return mutable
  }


  func makeUIView(context: Context) -> UITextView {
    let textView = LinkEditableTextView()
    textView.delegate = context.coordinator
    textView.onAdaptiveImageInput = { [weak coordinator = context.coordinator] glyph in
      coordinator?.onMediaPasted([ComposerImageInput.provider(for: glyph)])
    }
    textView.onLayoutWidthChange = { [weak coordinator = context.coordinator] textView in
      coordinator?.updateHeight(for: textView)
    }
      textView.linkCreationDelegate = textOnly ? nil : context.coordinator
    textView.requestFocusOnAttach = focusOnAppear
      let defaultFont = getAppropriateFont(fontManager)
      textView.font = defaultFont
      context.coordinator.defaultFont = defaultFont
    // The placeholder is a subview VoiceOver doesn't read, so it also names the field.
    textView.accessibilityLabel = placeholder
    // Ensure newly typed text uses the desired font and text color
    if let font = textView.font {
      textView.typingAttributes[.font] = font
      textView.typingAttributes[.foregroundColor] = UIColor.label
    }
    textView.backgroundColor = .clear
    textView.isScrollEnabled = false
      textView.isEditable = context.environment.isEnabled
      textView.isUserInteractionEnabled = context.environment.isEnabled
    textView.textContainer.lineFragmentPadding = 0
    textView.textContainerInset = .zero
    
    // Prevent text view from expanding beyond its container width
    textView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    textView.setContentHuggingPriority(.defaultLow, for: .horizontal)
    
    // Enable link detection and interaction
    textView.linkTextAttributes = [
        .foregroundColor: UIColor(context.environment.catbirdTheme.accentText),
      .underlineStyle: NSUnderlineStyle.single.rawValue
    ]
    
    // iOS text input configuration for better UX
    textView.autocorrectionType = .yes
    textView.spellCheckingType = .yes
    textView.smartQuotesType = .yes
    textView.smartDashesType = .yes
    textView.smartInsertDeleteType = .yes
    textView.keyboardType = .default
    textView.returnKeyType = .default
    textView.textContentType = nil  // No specific content type for social posts
    
    // Enable Writing Tools for AI-powered text editing
    textView.writingToolsBehavior = .complete
      textView.allowedWritingToolsResultOptions =
        textOnly
        ? [.plainText]
        : [
      .plainText, // Plain text formatting
      .richText,  // Rich text with links (important for Bluesky posts!)
      .list       // Bullet/numbered lists
    ]
    
    // Enable Genmoji support
      textView.supportsAdaptiveImageGlyph = !textOnly
    
    // Configure paste behavior for social media posts
    let pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
      "public.plain-text",
      "public.html",
      "public.url",
      UTType.image.identifier,
      UTType.movie.identifier,
      UTType.rtfd.identifier,
      UTType.flatRTFD.identifier,
      ComposerImageInput.adaptiveGlyphIdentifier
    ])
      textView.pasteConfiguration =
        textOnly
        ? UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.plainText.identifier])
        : pasteConfiguration
      textView.pasteDelegate = textOnly ? nil : context.coordinator
    
    // The composer owns its accessory controls through a SwiftUI safe-area
    // inset so the same chips, counter, and menu stay visible with or without
    // the keyboard. Installing another input accessory here would duplicate it.
    
    // Debug: Creation log removed to avoid noisy repeated logs during re-render cycles
    // Set focus request flag - the textView will handle this in didMoveToWindow
    textView.requestFocusOnAttach = focusOnAppear

    // Notify the callback that the text view was created
    onTextViewCreated?(textView)
    context.coordinator.updateHeight(for: textView, force: true)

    return textView
  }
  
    private func getAppropriateFont(_ fontManager: FontManager) -> UIFont {
      composerDefaultBodyFont(fontManager)
    }
  
  func updateUIView(_ uiView: UITextView, context: Context) {
    context.coordinator.onMediaPasted = onMediaPasted
      context.coordinator.onTrackingLinkStripped = onTrackingLinkStripped
      let enabled = context.environment.isEnabled
      if uiView.isEditable != enabled {
        if !enabled && uiView.isFirstResponder { uiView.resignFirstResponder() }
        uiView.isEditable = enabled
        uiView.isUserInteractionEnabled = enabled
      }
      // Update font if needed
      var fontChanged = false
      let newFont = getAppropriateFont(fontManager)
      let previousFont = uiView.font
      context.coordinator.defaultFont = newFont
      if uiView.font != newFont {
        uiView.font = newFont
        context.coordinator.updateFontRelatedSettings(in: uiView)
        fontChanged = true
      }
    
    // CRITICAL: Skip ALL updates during IME composition (markedTextRange != nil)
    // IME is used by Chinese, Japanese, Korean, and other input methods that require
    // multi-keystroke character composition. Modifying attributedText during composition
    // forces premature character confirmation and breaks the input experience.
    // iOS 18+ best practice: Always check markedTextRange before text modifications.
    if uiView.markedTextRange != nil {
      return
    }
    
    // Only update if text actually changed
    let textChanged = uiView.attributedText.string != attributedText.string
    let needsFullUpdate = textChanged || context.coordinator.needsAttributeSync
    
    // Update text view when content changes, even if it's the first responder
    // This ensures draft restoration works correctly
    if needsFullUpdate {
      let previousSelectedRange = uiView.selectedRange
        let displayText = context.coordinator.applyingDefaultFont(
          attributedText,
          defaultFont: newFont,
          replacing: fontChanged ? previousFont : nil
        )
      
      // Only update attributed text if not currently editing to avoid disrupting typing
      // Exception: Always update if text content differs (e.g., draft restoration)
      if !uiView.isFirstResponder || textChanged {
        uiView.attributedText = displayText
        // The new storage carries its own colors; drop draw-only highlights from the old text.
        context.coordinator.clearHighlightRenderingAttributes(in: uiView)
        context.coordinator.lastAppliedSource = NSAttributedString(attributedString: attributedText)
        
        // Restore selection only if no pending selection
        if pendingSelectionRange == nil {
          if previousSelectedRange.location <= (uiView.text as NSString).length {
            uiView.selectedRange = previousSelectedRange
          }
        }
        
        // Move cursor to end on initial load if text is prefilled
        if !context.coordinator.hasPerformedInitialCursorPositioning && !attributedText.string.isEmpty {
          let endPosition = (uiView.text as NSString).length
          uiView.selectedRange = NSRange(location: endPosition, length: 0)
          context.coordinator.hasPerformedInitialCursorPositioning = true
        }
      }
        context.coordinator.needsAttributeSync = false
      } else if fontChanged {
        context.coordinator.refreshFont(in: uiView, from: previousFont, to: newFont)
      }

    // Update placeholder
    context.coordinator.updatePlaceholder(placeholder, in: uiView)

    // While typing (first responder), avoid wholesale text replacement to
    // keep IME + cursor stable, but do copy visual attributes (links, colors)
    // from the source attributed text when strings match.
    // This restores facet-based highlighting (mentions, hashtags, links)
    // without resetting selection.
    if uiView.isFirstResponder,
       uiView.text == attributedText.string {
      if context.coordinator.lastAppliedSource?.isEqual(to: attributedText) != true {
        context.coordinator.applyVisualAttributes(from: attributedText, to: uiView)
      }
    }

    // Handle explicit focus re-activation
    if context.coordinator.lastFocusID != focusActivationID, focusActivationID != nil {
      context.coordinator.lastFocusID = focusActivationID
      if !uiView.isFirstResponder {
        DispatchQueue.main.async {
            if uiView.isEditable { _ = uiView.becomeFirstResponder() }
        }
      }
    }

    // Apply any requested selection change (e.g., after inserting a link or mention)
    if let requested = pendingSelectionRange {
      let total = (uiView.text as NSString).length
      let safeLoc = max(0, min(requested.location, total))
      let safeLen = max(0, min(requested.length, total - safeLoc))
      uiView.selectedRange = NSRange(location: safeLoc, length: safeLen)
      // Ensure typing attributes are reset to standard (non-link) after moving the caret
        let font = uiView.font ?? getAppropriateFont(fontManager)
      uiView.typingAttributes = [
        .font: font,
        .foregroundColor: UIColor.label
      ]
      // Clear the request so it only applies once
      DispatchQueue.main.async {
        self.pendingSelectionRange = nil
      }
    }

    // Propagate intrinsic height changes so SwiftUI can grow the editor instead of scrolling
    let needsMeasurement = needsFullUpdate || fontChanged || context.coordinator.lastMeasuredWidth == 0
    context.coordinator.updateHeight(for: uiView, force: needsMeasurement)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    let width = proposal.width ?? uiView.bounds.width
    guard width.isFinite, width > 0 else { return nil }
    let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    return CGSize(width: width, height: max(fitting.height, minHeight, 1))
  }
  
  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }
  
  
  class Coordinator: NSObject, UITextViewDelegate, LinkCreationDelegate, UITextPasteDelegate {
    let parent: EnhancedRichTextEditor
    var onMediaPasted: ([NSItemProvider]) -> Void
      var onTrackingLinkStripped: TrackingLinkStrippedCallback?
  #if targetEnvironment(macCatalyst)
  // Stored on coordinator to keep UIKit ownership semantics
  private weak var catalystToolbarContainer: UIView?
  #endif

    private var placeholderLabel: UILabel?
      var defaultFont: UIFont?
    var needsAttributeSync = false
    var lastTextSnapshot: String = ""
    var hasPerformedInitialCursorPositioning = false
    var lastMeasuredWidth: CGFloat = 0
    var lastReportedHeight: CGFloat = 0
    var lastAppliedSource: NSAttributedString?

    func updateHeight(for textView: UITextView, force: Bool = false) {
      let width = textView.bounds.width > 0 ? textView.bounds.width : (textView.superview?.bounds.width ?? 0)
      guard width.isFinite, width > 0 else { return }
      let widthChanged = abs(width - lastMeasuredWidth) > 0.5

      if !force && !widthChanged {
        return
      }

      textView.layoutIfNeeded()

      let fittingSize = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      // Use sizeThatFits rather than contentSize: UIKit pads contentSize.height up to
      // bounds.height when a tall frame is assigned, which would latch stale excess height.
      let measuredHeight = max(fittingSize.height, 1)

      lastMeasuredWidth = width

      if lastReportedHeight == 0 || abs(measuredHeight - lastReportedHeight) >= 0.5 {
        lastReportedHeight = measuredHeight
        parent.onHeightChange?(measuredHeight)
      }
    }

    private func notifyHeightChange(_ textView: UITextView) {
      updateHeight(for: textView, force: true)
    }
    
  #if targetEnvironment(macCatalyst)
  fileprivate func installCatalystBottomToolbar(for textView: UITextView) {
    if catalystToolbarContainer != nil { return }
    // Prefer attaching to the receiving window rather than a global screen.
    guard let hostWindow = textView.window,
      let accessory = makeCatalystAccessoryView(containerWidth: hostWindow.safeAreaLayoutGuide.layoutFrame.width) else { return }

    accessory.translatesAutoresizingMaskIntoConstraints = false
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    container.backgroundColor = .clear
    hostWindow.addSubview(container)
    container.addSubview(accessory)

    // Size using fitting height
    let targetSize = accessory.systemLayoutSizeFitting(
      CGSize(width: hostWindow.bounds.width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    let heightConstraint = container.heightAnchor.constraint(equalToConstant: max(44, targetSize.height))
    heightConstraint.priority = .required

    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: hostWindow.safeAreaLayoutGuide.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: hostWindow.safeAreaLayoutGuide.trailingAnchor),
      container.bottomAnchor.constraint(equalTo: hostWindow.safeAreaLayoutGuide.bottomAnchor),
      heightConstraint,
      accessory.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      accessory.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      accessory.topAnchor.constraint(equalTo: container.topAnchor),
      accessory.bottomAnchor.constraint(equalTo: container.bottomAnchor)
    ])

    catalystToolbarContainer = container
  }

  private func makeCatalystAccessoryView(containerWidth: CGFloat) -> UIView? {
    createKeyboardAccessoryView(containerWidth: containerWidth)
  }
  #endif

    private var isSanitizing = false
    private let rtLogger = Logger(subsystem: "blue.catbird", category: "RichText.Legacy")
    var lastFocusID: UUID? = nil
    
    init(_ parent: EnhancedRichTextEditor) {
      self.parent = parent
      onMediaPasted = parent.onMediaPasted
        onTrackingLinkStripped = parent.onTrackingLinkStripped
      super.init()
    }
    
    func createKeyboardAccessoryView(containerWidth: CGFloat) -> UIView? {
        guard !parent.textOnly, containerWidth.isFinite, containerWidth > 0 else { return nil }
      let toolbarView = KeyboardToolbarView(
        onPhotos: parent.onPhotosAction,
        onVideo: parent.onVideoAction,
        onAudio: parent.onAudioAction,
        onGif: parent.onGifAction,
        onLabels: parent.onLabelsAction,
        onThreadgate: parent.onThreadgateAction,
        onLanguage: parent.onLanguageAction,
        onThread: parent.onThreadAction,
        onLink: parent.onLinkAction,
        allowTenor: parent.allowTenor
      )
      
      let hostingController = UIHostingController(rootView: toolbarView)
      hostingController.view.backgroundColor = .clear
      
      // Set intrinsic content size for the accessory view
      let targetSize = hostingController.view.systemLayoutSizeFitting(
        CGSize(width: containerWidth, height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .defaultLow
    
      )
      
      hostingController.view.frame = CGRect(origin: .zero, size: targetSize)
      return hostingController.view
    }
    
    func textViewDidChange(_ textView: UITextView) {
      // CRITICAL: Skip ALL modifications during IME composition (markedTextRange != nil)
      // This is essential for proper Chinese/Japanese/Korean/etc. input method support.
      // Modifying attributedText during composition forces premature character confirmation.
      if textView.markedTextRange != nil {
        rtLogger.trace("IME active - skipping all updates to preserve composition")
        updatePlaceholder(parent.placeholder, in: textView)
        return
      }
      
      guard !isConvertingAttachments else { return }
      convertInlineAttachments(in: textView)
      let previousSelectedRange = textView.selectedRange
      guard let currentText = textView.attributedText else { return }

      // Update parent binding WITHOUT modifying textView
      parent.attributedText = currentText
      
      // Update link facets based on text changes
      updateLinkFacetsForTextChange(in: textView)
      
      // Call text changed callback with cursor position
      parent.onTextChanged(currentText, previousSelectedRange.location)
      
      // Update placeholder visibility
      updatePlaceholder(parent.placeholder, in: textView)
      notifyHeightChange(textView)
      
      // Reset typing attributes if needed (doesn't modify content)
      resetTypingAttributesIfNeeded(textView, at: previousSelectedRange.location)
    }
    
    private func resetTypingAttributesIfNeeded(_ textView: UITextView, at cursorPosition: Int) {
      guard cursorPosition >= 0 && cursorPosition <= textView.attributedText.length else { return }
      
      // Check if we're at a link boundary
      if cursorPosition > 0 {
        let prevIndex = cursorPosition - 1
        var effectiveRange = NSRange(location: 0, length: 0)
        let attrs = textView.attributedText.attributes(at: prevIndex, effectiveRange: &effectiveRange)
        
        if attrs[.link] != nil {
          // At end of link run?
          if cursorPosition == effectiveRange.location + effectiveRange.length {
            setDefaultTypingAttributesIfNeeded(textView)
          }
        } else {
          setDefaultTypingAttributesIfNeeded(textView)
        }
      } else {
        setDefaultTypingAttributesIfNeeded(textView)
      }
    }
    
    // MARK: - LinkCreationDelegate
    
    func requestLinkCreation(for text: String, in range: NSRange) {
      logger.debug("📝 Coordinator: Link creation requested with text: '\(text)' range: \(range)")
      parent.onLinkCreationRequested(text, range)
    }
    
    func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
      if interaction == .invokeDefaultAction {
        // Handle link taps - you might want to open URLs or show edit options
        rtLogger.debug("Legacy tap URL=\(URL.absoluteString) range=\(characterRange.debugDescription)")
        return false
      }
      return true
    }
    
    func textViewDidChangeSelection(_ textView: UITextView) {
      // The UIEditMenuInteraction will handle showing the menu automatically
      // when appropriate (e.g., after a long press or double-tap selection)
    }
    
    func textViewDidEndEditing(_ textView: UITextView) {
      if textView.attributedText?.string.contains("\u{FFFC}") == true {
        textViewDidChange(textView)
      }
      sanitizeTextViewIfNeeded(textView)
    }
    
    private func sanitizeTextViewIfNeeded(_ textView: UITextView) {
      guard !isSanitizing else { return }
      
      let sanitized = textView.attributedText.ctb_keepOnlyLinkAttribute()
      if sanitized != textView.attributedText {
        isSanitizing = true
        let previousSelectedRange = textView.selectedRange
          let font = textView.font ?? defaultFont ?? composerDefaultBodyFont()
        let withFont = applyingDefaultFontIfMissing(sanitized, defaultFont: font)
        textView.attributedText = withFont
        if previousSelectedRange.location <= textView.text.count {
          textView.selectedRange = previousSelectedRange
        }
        // Update the binding after sanitization
        parent.attributedText = textView.attributedText
        updateLinkFacetsForTextChange(in: textView)
        isSanitizing = false
        rtLogger.debug("Sanitized text after editing ended")
      }
    }
    
    // MARK: - UITextPasteDelegate (iOS 18+)

    func textPasteConfigurationSupporting(
      _ textPasteConfigurationSupporting: UITextPasteConfigurationSupporting,
      transform item: UITextPasteItem
    ) {
      let provider = item.itemProvider
        if ComposerImageInput.shouldAttachDirectly(provider)
        || PostComposerViewModel.pastedMovieType(in: provider) != nil
        {
          onMediaPasted([provider])
          item.setNoResult()
          return
        }

        guard let onTrackingLinkStripped else {
        item.setDefaultResult()
        return
      }

        let textView = textPasteConfigurationSupporting as? UITextView
        let previousText = textView?.text ?? ""
        let previousSelection =
          textView?.selectedRange
          ?? NSRange(location: (previousText as NSString).length, length: 0)
        let context = TrackingPasteContext(
          previousText: previousText,
          previousSelection: previousSelection,
          previousLinkFacets: parent.linkFacets,
          onStripped: onTrackingLinkStripped
        )
        transformTrackingLinkPaste(item: item, context: context)
      }

      private func transformTrackingLinkPaste(
        item: UITextPasteItem,
        context: TrackingPasteContext
      ) {
        let provider = item.itemProvider
        let itemBox = UncheckedPasteItemBox(item)

        if provider.canLoadObject(ofClass: String.self) {
          _ = provider.loadObject(ofClass: String.self) { loaded, _ in
            Self.finishTrackingPaste(rawText: loaded, itemBox: itemBox, context: context)
          }
          return
        }

        if provider.canLoadObject(ofClass: URL.self) {
          _ = provider.loadObject(ofClass: URL.self) { loaded, _ in
            Self.finishTrackingPaste(
              rawText: loaded?.absoluteString, itemBox: itemBox, context: context
            )
          }
          return
        }

        item.setDefaultResult()
      }

      private static func finishTrackingPaste(
        rawText: String?,
        itemBox: UncheckedPasteItemBox,
        context: TrackingPasteContext
      ) {
        Task { @MainActor in
          guard let rawText else {
            itemBox.item.setDefaultResult()
            return
          }
          let stripResult = URLTrackerStripper.stripTrackingParameters(in: rawText)
          guard stripResult.didStrip else {
            itemBox.item.setDefaultResult()
            return
          }
          itemBox.item.setResult(string: stripResult.cleanedText)
          context.onStripped(
            stripResult, context.previousText, context.previousSelection, context.previousLinkFacets
          )
        }
    }

    private var isConvertingAttachments = false

    private func convertInlineAttachments(in textView: UITextView) {
      guard let text = textView.attributedText,
            let converted = ComposerImageInput.extractAttachments(from: text, selection: textView.selectedRange)
      else { return }

      isConvertingAttachments = true
      defer { isConvertingAttachments = false }
      textView.attributedText = converted.text
      textView.selectedRange = converted.selection
      onMediaPasted(converted.providers)
    }

    private func updateLinkFacetsForTextChange(in textView: UITextView) {
      // This would need more sophisticated logic to track text changes
      // and update link facet ranges accordingly
      // For now, we'll regenerate them from the attributed text
      
        let newFacets = RichTextFacetUtils.linkFacets(in: textView.attributedText)
      if !parent.linkFacets.isEmpty || !newFacets.isEmpty {
        if parent.linkFacets != newFacets {
          parent.linkFacets = newFacets
          rtLogger.debug("Legacy facets updated: count=\(newFacets.count)")
        }
      }
    }
    
    func updatePlaceholder(_ placeholder: String, in textView: UITextView) {
      if placeholderLabel == nil {
        let label = UILabel()
        placeholderLabel = label
        // Match the typing font exactly (falls back to textView.font)
        let typingFont = (textView.typingAttributes[.font] as? UIFont) ?? textView.font
        label.font = typingFont
        label.textColor = .placeholderText
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        label.text = placeholder
        textView.addSubview(label)

        label.translatesAutoresizingMaskIntoConstraints = false

        // Align the placeholder to the actual text region.
        // Using textLayoutGuide ensures perfect alignment with the caret/text,
        // regardless of textContainerInset, contentInset, or padding.
          let guide = textView.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
          label.topAnchor.constraint(equalTo: guide.topAnchor),
          label.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
          label.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor)
        ])
      }

      // Keep font and text in sync with current attributes
      placeholderLabel?.text = placeholder
      textView.accessibilityLabel = placeholder
      if let currentTypingFont = (textView.typingAttributes[.font] as? UIFont) ?? textView.font {
        placeholderLabel?.font = currentTypingFont
      }
      placeholderLabel?.isHidden = !textView.text.isEmpty
    }
    
    func updateFontRelatedSettings(in textView: UITextView) {
        // Update typing attributes first so placeholder matches the new font
        if let font = textView.font {
          textView.typingAttributes[.font] = font
          textView.typingAttributes[.foregroundColor] = UIColor.label
        }
        let typingFont = (textView.typingAttributes[.font] as? UIFont) ?? textView.font
        placeholderLabel?.font = typingFont
    }

    // Apply facet highlighting (mentions, hashtags, links) from the view model's
    // attributed text to the live text view without changing characters.
    //
    // This runs about 300 ms after the last keystroke, which is exactly when the
    // keyboard shows an inline prediction (the dim completion after the caret).
    // Any edit to the text storage, even an attribute-only one, tells the input
    // system the document changed, and it commits the pending prediction into the
    // text. So colors go through TextKit 2 rendering attributes, which only
    // affect drawing, and the storage is touched only when the link set changes.
    func applyVisualAttributes(from source: NSAttributedString, to textView: UITextView) {
      guard textView.text == source.string else { return }
      guard textView.markedTextRange == nil else { return }
      if lastAppliedSource?.isEqual(to: source) == true { return }

      let storage = textView.textStorage
      let nsLen = storage.length

      if let layoutManager = textView.textLayoutManager,
         let contentManager = layoutManager.textContentManager {
        syncLinkAttributes(from: source, into: textView)
        applyHighlightRenderingAttributes(
          from: source, layoutManager: layoutManager, contentManager: contentManager)
      } else {
        // TextKit 1 has no draw-only attributes; fall back to styling storage.
        applyHighlightToStorage(from: source, storage: storage, length: nsLen)
      }

      resetTypingAttributesIfOutsideLink(textView)
      lastAppliedSource = NSAttributedString(attributedString: source)
    }

    func clearHighlightRenderingAttributes(in textView: UITextView) {
      guard let layoutManager = textView.textLayoutManager,
            let document = layoutManager.textContentManager?.documentRange else { return }
      layoutManager.removeRenderingAttribute(.foregroundColor, for: document)
      layoutManager.removeRenderingAttribute(.backgroundColor, for: document)
    }

      private func linkRuns(in text: NSAttributedString) -> [(NSRange, NSObject)] {
        var runs: [(NSRange, NSObject)] = []
      text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
          if let link = value as? NSObject { runs.append((range, link)) }
      }
      return runs
    }

    /// Writes `.link` into the storage only when the source's links differ from the
    /// text view's, so ordinary typing never edits the storage.
    private func syncLinkAttributes(from source: NSAttributedString, into textView: UITextView) {
      let desired = linkRuns(in: source)
      let current = linkRuns(in: textView.textStorage)
      let unchanged = desired.count == current.count
        && zip(desired, current).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
      guard !unchanged else { return }

      let storage = textView.textStorage
      let full = NSRange(location: 0, length: storage.length)
      storage.beginEditing()
      storage.removeAttribute(.link, range: full)
        for (range, link) in desired where NSMaxRange(range) <= storage.length {
          storage.addAttribute(.link, value: link, range: range)
      }
      storage.endEditing()
    }

    private func applyHighlightRenderingAttributes(
      from source: NSAttributedString,
      layoutManager: NSTextLayoutManager,
      contentManager: NSTextContentManager
    ) {
      let document = contentManager.documentRange
      layoutManager.removeRenderingAttribute(.foregroundColor, for: document)
      layoutManager.removeRenderingAttribute(.backgroundColor, for: document)

      source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, range, _ in
        var rendering: [NSAttributedString.Key: Any] = [:]
        // Links are drawn by the text view's `linkTextAttributes`.
        if attrs[.link] == nil, let color = attrs[.foregroundColor] as? UIColor {
          rendering[.foregroundColor] = color
        }
        // Characters past the post limit carry a warning background.
        if let background = attrs[.backgroundColor] as? UIColor {
          rendering[.backgroundColor] = background
        }
        guard !rendering.isEmpty,
              let start = contentManager.location(document.location, offsetBy: range.location),
              let end = contentManager.location(start, offsetBy: range.length),
              let textRange = NSTextRange(location: start, end: end) else { return }
        layoutManager.setRenderingAttributes(rendering, for: textRange)
      }
    }

    private func applyHighlightToStorage(from source: NSAttributedString, storage: NSTextStorage, length nsLen: Int) {
      let full = NSRange(location: 0, length: nsLen)
      storage.beginEditing()
      storage.removeAttribute(.link, range: full)
      storage.removeAttribute(.underlineStyle, range: full)
      storage.removeAttribute(.foregroundColor, range: full)
      storage.addAttribute(.foregroundColor, value: UIColor.label, range: full)
      source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, range, _ in
        guard NSMaxRange(range) <= nsLen else { return }
        var newAttrs: [NSAttributedString.Key: Any] = [:]
          if let link = attrs[.link] {
            newAttrs[.link] = link
        } else if let fg = attrs[.foregroundColor] {
          newAttrs[.foregroundColor] = fg
        }
        if !newAttrs.isEmpty {
          storage.addAttributes(newAttrs, range: range)
        }
      }
      storage.endEditing()
    }

    /// Keeps new typing in the default style unless the caret sits inside a link.
    private func resetTypingAttributesIfOutsideLink(_ textView: UITextView) {
      let nsLen = textView.textStorage.length
      let cursor = textView.selectedRange.location
      guard cursor > 0, cursor <= nsLen else { return }
      let attrs = textView.textStorage.attributes(at: cursor - 1, effectiveRange: nil)
      guard attrs[.link] == nil else { return }
      setDefaultTypingAttributesIfNeeded(textView)
    }

    /// Sets the default typing attributes only when they differ, so a keystroke
    /// does not needlessly reset the input state.
    func setDefaultTypingAttributesIfNeeded(_ textView: UITextView) {
        let font = textView.font ?? defaultFont ?? composerDefaultBodyFont()
      let currentFont = textView.typingAttributes[.font] as? UIFont
      let currentColor = textView.typingAttributes[.foregroundColor] as? UIColor
      let hasExtras = textView.typingAttributes.keys.contains { $0 != .font && $0 != .foregroundColor }
      if currentFont == font, currentColor == UIColor.label, !hasExtras { return }
      textView.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
    }

      func refreshFont(in textView: UITextView, from previousFont: UIFont?, to newFont: UIFont) {
        guard textView.textStorage.length > 0 else { return }
        let previousSelectedRange = textView.selectedRange
        textView.attributedText = applyingDefaultFont(
          textView.attributedText, defaultFont: newFont, replacing: previousFont)
        clearHighlightRenderingAttributes(in: textView)
        lastAppliedSource = nil
        if previousSelectedRange.location <= (textView.text as NSString).length {
          textView.selectedRange = previousSelectedRange
        }
      }

      // Apply a default font and text color to any ranges that lack these attributes.
      func applyingDefaultFontIfMissing(_ source: NSAttributedString, defaultFont: UIFont) -> NSAttributedString {
        applyingDefaultFont(source, defaultFont: defaultFont, replacing: nil)
      }

      // Apply a default font (and optionally replace a prior default font when app font settings change)
      // and ensure text color is set for dark mode support.
      func applyingDefaultFont(
        _ source: NSAttributedString,
        defaultFont: UIFont,
        replacing previousFont: UIFont?
      ) -> NSAttributedString {
      let mutable = NSMutableAttributedString(attributedString: source)
      var location = 0
      while location < mutable.length {
        var range = NSRange(location: 0, length: 0)
        let attrs = mutable.attributes(at: location, effectiveRange: &range)
        var needsUpdate = false
        var newAttrs = attrs

          let existingFont = attrs[.font] as? UIFont
          if existingFont == nil || (previousFont != nil && existingFont == previousFont) {
          newAttrs[.font] = defaultFont
          needsUpdate = true
        }
        
        // Always ensure we have a foreground color for dark mode support
        // Only skip if it's a link (which has its own color)
        if attrs[.foregroundColor] == nil && attrs[.link] == nil {
          newAttrs[.foregroundColor] = UIColor.label
          needsUpdate = true
        }
        
        if needsUpdate {
          mutable.setAttributes(newAttrs, range: range)
        }
        
        location = range.location + range.length
      }
      return mutable
    }
  }
}


// MARK: - Keyboard Toolbar View with Liquid Glass

struct KeyboardToolbarView: View {
    @Environment(\.catbirdTheme) private var theme
  let onPhotos: (() -> Void)?
  let onVideo: (() -> Void)?
  let onAudio: (() -> Void)?
  let onGif: (() -> Void)?
  let onLabels: (() -> Void)?
  let onThreadgate: (() -> Void)?
  let onLanguage: (() -> Void)?
  let onThread: (() -> Void)?
  let onLink: (() -> Void)?
  let allowTenor: Bool

  @Namespace private var glassNamespace

  var body: some View {
    if #available(iOS 26.0, *) {
      GlassEffectContainer(spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          // Left side: Individual media buttons
          HStack(spacing: Space.xs) {
            Button(action: { self.onPhotos?() }) {
              Image(systemName: "photo")
                .appFont(AppTextRole.callout)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Add Photos")
              .catbirdGlass(
                .regular,
                interactive: true,
                glassEffectUnion: (id: "mediaActions", namespace: glassNamespace)
              )
            .catalystPlainButtons()

            Button(action: { self.onVideo?() }) {
              Image(systemName: "video")
                .appFont(AppTextRole.callout)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Add Video")
              .catbirdGlass(
                .regular,
                interactive: true,
                glassEffectUnion: (id: "mediaActions", namespace: glassNamespace)
              )
            .catalystPlainButtons()

            if allowTenor {
              Button(action: { self.onGif?() }) {
                Text("GIF", comment: "Button label for attaching an animated GIF")
                  .appFont(AppTextRole.caption2)
                  .fontWeight(.semibold)
                  .monospaced()
                  .padding(.horizontal, Space.xs)
                  .padding(.vertical, Space.hairline)
                  .overlay(
                    Radius.xs.shape
                      .stroke(Color.accentColor, lineWidth: 1.0)
                  )
                  .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
              }
              .accessibilityLabel("Add GIF")
                .catbirdGlass(
                  .regular,
                  interactive: true,
                  glassEffectUnion: (id: "mediaActions", namespace: glassNamespace)
                )
              .catalystPlainButtons()
            }

            Button(action: { self.onAudio?() }) {
              Image(systemName: "mic")
                .appFont(AppTextRole.callout)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Record Audio")
              .catbirdGlass(
                .regular,
                interactive: true,
                glassEffectUnion: (id: "mediaActions", namespace: glassNamespace)
              )
            .catalystPlainButtons()
          }
          .padding(Space.xs)

          Spacer(minLength: 0)

          // Right side: Settings menu, Thread, and Link
          HStack(spacing: Space.xs) {
            Menu {
              Button(action: { self.onLabels?() }) {
                Label("Labels", systemImage: "tag")
              }

              Button(action: { self.onThreadgate?() }) {
                Label("Who can reply", systemImage: "lock")
              }

              Button(action: { self.onLanguage?() }) {
                Label("Languages", systemImage: "globe")
              }
            } label: {
              Image(systemName: "ellipsis")
                .appFont(AppTextRole.callout)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Post Settings")
              .catbirdGlass(
                .regular,
                interactive: true,
                glassEffectUnion: (id: "controlActions", namespace: glassNamespace)
              )

            Button(action: { self.onThread?() }) {
              Image(systemName: "plus")
                .appFont(AppTextRole.callout)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Add Post to Thread")
              .catbirdGlass(
                .regular,
                interactive: true,
                glassEffectUnion: (id: "controlActions", namespace: glassNamespace)
              )
            .catalystPlainButtons()

            Button(action: { self.onLink?() }) {
              Image(systemName: "link")
                .appFont(AppTextRole.callout)
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Insert Link")
              .catbirdGlass(
                .regular,
                interactive: true,
                glassEffectUnion: (id: "controlActions", namespace: glassNamespace)
              )
            .catalystPlainButtons()
          }
          .padding(Space.xs)
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
      }
    } else {
      HStack(spacing: Space.xs) {
        // Left side: Individual media buttons (legacy)
        HStack(spacing: Space.xs) {
          Button(action: { self.onPhotos?() }) {
            Image(systemName: "photo")
              .appFont(AppTextRole.callout)
              .foregroundStyle(Color.accentColor)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Add Photos")

          Button(action: { self.onVideo?() }) {
            Image(systemName: "video")
              .appFont(AppTextRole.callout)
              .foregroundStyle(Color.accentColor)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Add Video")

          if allowTenor {
            Button(action: { self.onGif?() }) {
              Text("GIF", comment: "Button label for attaching an animated GIF")
                .appFont(AppTextRole.caption2)
                .fontWeight(.semibold)
                .monospaced()
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, Space.xs)
                .padding(.vertical, Space.hairline)
                .overlay(
                  Radius.xs.shape
                      .stroke(theme.border(.subtle), lineWidth: Space.hairline)
                )
                .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Add GIF")
          }

          Button(action: { self.onAudio?() }) {
            Image(systemName: "mic")
              .appFont(AppTextRole.callout)
              .foregroundStyle(Color.accentColor)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Record Audio")
        }

        Spacer(minLength: 0)

        // Right side: Settings menu, Thread, and Link (legacy)
        HStack(spacing: Space.xs) {
          Menu {
            Button(action: { self.onLabels?() }) {
              Label("Labels", systemImage: "tag")
            }

            Button(action: { self.onThreadgate?() }) {
              Label("Who can reply", systemImage: "lock")
            }

            Button(action: { self.onLanguage?() }) {
              Label("Languages", systemImage: "globe")
            }
          } label: {
            Image(systemName: "ellipsis")
              .appFont(AppTextRole.callout)
              .foregroundStyle(Color.accentColor)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Post Settings")

          Button(action: { self.onThread?() }) {
            Image(systemName: "plus")
              .appFont(AppTextRole.callout)
              .foregroundStyle(Color.accentColor)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Add Post to Thread")

          Button(action: { self.onLink?() }) {
            Image(systemName: "link")
              .appFont(AppTextRole.callout)
              .foregroundStyle(Color.accentColor)
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .accessibilityLabel("Insert Link")
        }
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
    }
  }
}

#else

// MARK: - macOS EnhancedRichTextEditor (NSTextView-based)

struct EnhancedRichTextEditor: View {
  @Binding var attributedText: NSAttributedString
  @Binding var linkFacets: [RichTextFacetUtils.LinkFacet]
  @Binding var pendingSelectionRange: NSRange?

  let placeholder: String
  let onImagePasted: (NSImage) -> Void
  let onGenmojiDetected: ([String]) -> Void
  let onTextChanged: (NSAttributedString, Int) -> Void
  let onLinkCreationRequested: (String, NSRange) -> Void
  var focusOnAppear: Bool = false
  var focusActivationID: UUID = UUID()
  var onPhotosAction: (() -> Void)? = nil
  var onVideoAction: (() -> Void)? = nil
  var onAudioAction: (() -> Void)? = nil
  var onGifAction: (() -> Void)? = nil
  var onLabelsAction: (() -> Void)? = nil
  var onThreadgateAction: (() -> Void)? = nil
  var onLanguageAction: (() -> Void)? = nil
  var onThreadAction: (() -> Void)? = nil
  var onLinkAction: (() -> Void)? = nil
  var allowTenor: Bool = false
  var onTextViewCreated: ((Any) -> Void)? = nil
  var onHeightChange: ((CGFloat) -> Void)? = nil

  var body: some View {
    VStack(spacing: 0) {
      MacOSTextEditorBridge(
        attributedText: $attributedText,
        placeholder: placeholder,
        focusOnAppear: focusOnAppear,
        focusActivationID: focusActivationID,
        onTextChanged: onTextChanged,
        onTextViewCreated: onTextViewCreated
      )
      .frame(minHeight: 140)

      macOSActionBar
    }
  }

  private var macOSActionBar: some View {
      HStack(spacing: Space.xs) {
      if let onPhotosAction {
        Button { onPhotosAction() } label: {
          Image(systemName: "photo")
        }
        .help("Add photo")
      }
      if let onVideoAction {
        Button { onVideoAction() } label: {
          Image(systemName: "video")
        }
        .help("Add video")
      }
      if let onGifAction {
        Button { onGifAction() } label: {
          Image(systemName: "gift")
        }
        .help("Add GIF")
      }
      if let onThreadAction {
        Button { onThreadAction() } label: {
          Image(systemName: "text.append")
        }
        .help("Add thread post")
      }
      if let onLanguageAction {
        Button { onLanguageAction() } label: {
          Image(systemName: "globe")
        }
        .help("Set language")
      }
      if let onLabelsAction {
        Button { onLabelsAction() } label: {
          Image(systemName: "tag")
        }
        .help("Add content label")
      }
      Spacer()
    }
    .buttonStyle(.borderless)
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.sm)
  }
}

// MARK: - NSTextView bridge

struct MacOSTextEditorBridge: NSViewRepresentable {
  @Binding var attributedText: NSAttributedString
  let placeholder: String
  let focusOnAppear: Bool
  let focusActivationID: UUID
  let onTextChanged: (NSAttributedString, Int) -> Void
  var onTextViewCreated: ((Any) -> Void)?

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSTextView.scrollableTextView()
    guard let textView = scrollView.documentView as? NSTextView else { return scrollView }

    textView.delegate = context.coordinator
    textView.isRichText = false
    textView.importsGraphics = false
    textView.unregisterDraggedTypes()
    textView.registerForDraggedTypes([.string])
    textView.allowsUndo = true
    textView.isAutomaticSpellingCorrectionEnabled = true
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    textView.textColor = NSColor.labelColor
    textView.drawsBackground = false
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = false
    textView.autoresizingMask = [.width]
    textView.textContainer?.widthTracksTextView = true

    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = false
    scrollView.hasHorizontalScroller = false

    context.coordinator.placeholderLabel = makePlaceholderLabel()
    if let placeholderLabel = context.coordinator.placeholderLabel {
      textView.addSubview(placeholderLabel)
    }

    if attributedText.length > 0 {
      textView.textStorage?.setAttributedString(attributedText)
      context.coordinator.updatePlaceholder(textView: textView)
    }

    onTextViewCreated?(textView)

    if focusOnAppear {
      DispatchQueue.main.async {
        textView.window?.makeFirstResponder(textView)
      }
    }

    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    guard let textView = scrollView.documentView as? NSTextView else { return }

    if textView.registeredDraggedTypes != [.string] {
      textView.unregisterDraggedTypes()
      textView.registerForDraggedTypes([.string])
    }

    // Sync attributedText only when it differs to avoid cursor jumps
    if textView.attributedString() != attributedText {
      let selectedRange = textView.selectedRange()
      textView.textStorage?.setAttributedString(attributedText)
      let safeRange = NSRange(
        location: min(selectedRange.location, textView.string.count),
        length: 0
      )
      textView.setSelectedRange(safeRange)
    }

    // Focus when activation ID changes
    if context.coordinator.lastFocusID != focusActivationID, focusOnAppear {
      context.coordinator.lastFocusID = focusActivationID
      DispatchQueue.main.async {
        textView.window?.makeFirstResponder(textView)
      }
    }

    context.coordinator.updatePlaceholder(textView: textView)
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  private func makePlaceholderLabel() -> NSTextField {
    let label = NSTextField(labelWithString: placeholder)
    label.textColor = NSColor.placeholderTextColor
    label.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    label.frame = CGRect(x: 4, y: 0, width: 300, height: 20)
    label.isHidden = false
    return label
  }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: MacOSTextEditorBridge
    var placeholderLabel: NSTextField?
    var lastFocusID: UUID = UUID()

    init(_ parent: MacOSTextEditorBridge) {
      self.parent = parent
    }

    func textDidChange(_ notification: Notification) {
      guard let textView = notification.object as? NSTextView else { return }
      let attrStr = NSAttributedString(attributedString: textView.attributedString())
      parent.attributedText = attrStr
      parent.onTextChanged(attrStr, textView.selectedRange().location)
      updatePlaceholder(textView: textView)
    }

    func updatePlaceholder(textView: NSTextView) {
      placeholderLabel?.isHidden = !textView.string.isEmpty
    }
  }
}

#endif

// MARK: - NSAttributedString Sanitizer (links-only)

private extension NSAttributedString {
  /// Returns a copy of the receiver where only essential attributes are preserved:
  /// `.link`, `.font`, and `.foregroundColor`. All other attributes are stripped.
  func ctb_keepOnlyLinkAttribute() -> NSAttributedString {
    let mutable = NSMutableAttributedString(attributedString: self)
    var location = 0
    while location < mutable.length {
      var range = NSRange(location: 0, length: 0)
      let attrs = mutable.attributes(at: location, effectiveRange: &range)
      var preservedAttrs: [NSAttributedString.Key: Any] = [:]
      
      // Preserve link attribute
      let hasLink = attrs[.link] != nil
      if let link = attrs[.link] {
        preservedAttrs[.link] = link
      }
      
      // Preserve font attribute
      if let font = attrs[.font] {
        preservedAttrs[.font] = font
      }
      
      // Always preserve foreground color to maintain dark mode compatibility
      // For links, this will be the blue link color; for regular text, it's UIColor.label
      if let color = attrs[.foregroundColor] {
        preservedAttrs[.foregroundColor] = color
      } else if !hasLink {
        // If no color is set and it's not a link, ensure we use the dynamic label color
        #if os(iOS)
        preservedAttrs[.foregroundColor] = UIColor.label
        #elseif os(macOS)
        preservedAttrs[.foregroundColor] = NSColor.labelColor
        #endif
      }
      
      mutable.setAttributes(preservedAttrs, range: range)
      location = range.location + range.length
    }
    return mutable
  }
}

private func summarizeNS(_ ns: NSAttributedString) -> (runs: Int, linkRuns: Int) {
  var runs = 0
  var linkRuns = 0
  ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attrs, _, _ in
    runs += 1
    if attrs[.link] != nil { linkRuns += 1 }
  }
  return (runs, linkRuns)
}
