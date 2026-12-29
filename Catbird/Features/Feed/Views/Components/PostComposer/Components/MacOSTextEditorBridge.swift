#if os(macOS)
  import AppKit
  import SwiftUI

  // MARK: - NSTextView bridge

  struct MacOSTextEditorBridge: NSViewRepresentable {
    @Binding var attributedText: NSAttributedString
    @Binding var linkFacets: [RichTextFacetUtils.LinkFacet]
    @Binding var pendingSelectionRange: NSRange?

    let placeholder: String
    let onMediaPasted: ([NSItemProvider]) -> Void
    let onTextChanged: (NSAttributedString, Int) -> Void
    let onLinkCreationRequested: (String, NSRange) -> Void
    var onTrackingLinkStripped: TrackingLinkStrippedCallback?
    var focusOnAppear = false
    var focusActivationID: UUID?
    var textOnly = false
    var onTextViewCreated: ((Any) -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?
    var minHeight: CGFloat = 1

    func makeNSView(context: Context) -> NSScrollView {
      let (scrollView, textView) = LinkEditableTextView.makeScrollableTextView()
      configureTextView(textView, context: context)
      installPlaceholder(in: textView, coordinator: context.coordinator)

      if attributedText.length > 0 {
        let styled = Self.applyingDefaultAttributes(to: attributedText, defaultFont: Self.defaultBodyFont)
        textView.textStorage?.setAttributedString(styled)
        context.coordinator.lastAppliedSource = NSAttributedString(attributedString: attributedText)
        let endOffset = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: endOffset, length: 0))
        context.coordinator.hasPerformedInitialCursorPositioning = true
      }

      context.coordinator.updatePlaceholder(placeholder, in: textView)
      onTextViewCreated?(textView)
      context.coordinator.updateHeight(for: textView, force: true)

      if focusOnAppear {
        textView.requestFocusOnAttach = true
        DispatchQueue.main.async { [weak textView] in
          guard let textView, textView.isEditable, textView.window?.firstResponder !== textView else { return }
          textView.window?.makeFirstResponder(textView)
        }
      }

      return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
      guard let textView = scrollView.documentView as? LinkEditableTextView else { return }

      context.coordinator.parent = self
      syncEditableAndCallbacks(on: textView, context: context)

      // Preserve active IME composition (marked text) without touching storage or selection.
      if textView.hasMarkedText() {
        return
      }

      let textChanged = syncDocumentText(in: textView, coordinator: context.coordinator)
      context.coordinator.updatePlaceholder(placeholder, in: textView)

      if !textChanged, textView.string == attributedText.string {
        context.coordinator.applyVisualAttributes(from: attributedText, to: textView)
      }

      context.coordinator.applyFocusActivation(focusActivationID, to: textView)
      if let requested = pendingSelectionRange {
        Self.applyPendingSelection(requested, to: textView) {
          self.pendingSelectionRange = nil
        }
      }

      let needsMeasurement = textChanged || context.coordinator.lastMeasuredWidth == 0
      context.coordinator.updateHeight(for: textView, force: needsMeasurement)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
      guard let textView = nsView.documentView as? NSTextView else { return nil }
      let width = proposal.width ?? nsView.bounds.width
      guard width.isFinite, width > 0 else { return nil }
      let measured = Self.measureHeight(for: textView, width: width)
      return CGSize(width: width, height: max(measured, minHeight, 1))
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextViewDelegate, LinkCreationDelegate {
      var parent: MacOSTextEditorBridge
      var placeholderLabel: NSTextField?
      var lastFocusID: UUID?
      var lastAppliedSource: NSAttributedString?
      var hasPerformedInitialCursorPositioning = false
      var lastMeasuredWidth: CGFloat = 0
      var lastReportedHeight: CGFloat = 0
      var isSanitizing = false

      init(_ parent: MacOSTextEditorBridge) {
        self.parent = parent
      }

      func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }
        if textView.hasMarkedText() {
          updatePlaceholder(parent.placeholder, in: textView)
          return
        }

        let selectedRange = textView.selectedRange()
        let attrStr = NSAttributedString(attributedString: textView.attributedString())
        parent.attributedText = attrStr
        updateLinkFacetsForTextChange(in: attrStr)
        parent.onTextChanged(attrStr, selectedRange.location)
        updatePlaceholder(parent.placeholder, in: textView)
        updateHeight(for: textView, force: true)
        resetTypingAttributesIfNeeded(textView, at: selectedRange.location)
      }

      func textDidEndEditing(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }
        sanitizeTextViewIfNeeded(textView)
      }

      func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        true
      }

      func requestLinkCreation(for text: String, in range: NSRange) {
        parent.onLinkCreationRequested(text, range)
      }
    }
  }

  extension MacOSTextEditorBridge {
    static var defaultBodyFont: NSFont {
      NSFont.systemFont(ofSize: NSFont.systemFontSize)
    }

    func configureTextView(_ textView: LinkEditableTextView, context: Context) {
      let bodyFont = Self.defaultBodyFont
      textView.delegate = context.coordinator
      textView.linkCreationDelegate = textOnly ? nil : context.coordinator
      textView.isTextOnly = textOnly
      textView.onMediaPasted = onMediaPasted
      textView.onTrackingLinkStripped = makeTrackingStripHandler(coordinator: context.coordinator)
      textView.onRichTextPasted = { [weak coordinator = context.coordinator] pastedTextView in
        coordinator?.sanitizeTextViewIfNeeded(pastedTextView)
      }
      textView.onBoundsWidthChanged = { [weak coordinator = context.coordinator] resizedTextView in
        coordinator?.updateHeight(for: resizedTextView)
      }
      textView.isRichText = true
      textView.importsGraphics = false
      textView.unregisterDraggedTypes()
      textView.registerForDraggedTypes([.string])
      textView.allowsUndo = true
      textView.isAutomaticSpellingCorrectionEnabled = true
      textView.isAutomaticQuoteSubstitutionEnabled = false
      textView.isEditable = context.environment.isEnabled
      textView.isSelectable = context.environment.isEnabled
      textView.font = bodyFont
      textView.textColor = NSColor.labelColor
      textView.typingAttributes = [
        .font: bodyFont,
        .foregroundColor: NSColor.labelColor
      ]
      textView.linkTextAttributes = [
        .foregroundColor: NSColor(context.environment.catbirdTheme.accentText),
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .cursor: NSCursor.pointingHand
      ]
      textView.drawsBackground = false
      textView.textContainerInset = .zero
      textView.setAccessibilityLabel(placeholder)
    }

    func installPlaceholder(in textView: NSTextView, coordinator: Coordinator) {
      let label = NSTextField(wrappingLabelWithString: placeholder)
      label.textColor = NSColor.placeholderTextColor
      label.font = Self.defaultBodyFont
      label.isEditable = false
      label.isSelectable = false
      label.isBezeled = false
      label.drawsBackground = false
      label.lineBreakMode = .byWordWrapping
      label.maximumNumberOfLines = 0
      label.translatesAutoresizingMaskIntoConstraints = false
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      textView.addSubview(label)
      NSLayoutConstraint.activate([
        label.topAnchor.constraint(equalTo: textView.topAnchor),
        label.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
        label.trailingAnchor.constraint(lessThanOrEqualTo: textView.trailingAnchor)
      ])
      coordinator.placeholderLabel = label
    }

    func syncEditableAndCallbacks(on textView: LinkEditableTextView, context: Context) {
      let enabled = context.environment.isEnabled
      if textView.isEditable != enabled {
        if !enabled, textView.window?.firstResponder === textView {
          textView.window?.makeFirstResponder(nil)
        }
        textView.isEditable = enabled
        textView.isSelectable = enabled
      }

      textView.isTextOnly = textOnly
      textView.onMediaPasted = onMediaPasted
      textView.onTrackingLinkStripped = makeTrackingStripHandler(coordinator: context.coordinator)
      textView.linkCreationDelegate = textOnly ? nil : context.coordinator
      textView.linkTextAttributes = [
        .foregroundColor: NSColor(context.environment.catbirdTheme.accentText),
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .cursor: NSCursor.pointingHand
      ]

      if textView.registeredDraggedTypes != [.string] {
        textView.unregisterDraggedTypes()
        textView.registerForDraggedTypes([.string])
      }
    }

    private func makeTrackingStripHandler(
      coordinator: Coordinator
    ) -> ((URLTrackerStripResult, String, NSRange) -> Void)? {
      guard onTrackingLinkStripped != nil else { return nil }
      return { [weak coordinator] result, previousText, previousSelection in
        coordinator?.parent.onTrackingLinkStripped?(
          result,
          previousText,
          previousSelection,
          coordinator?.parent.linkFacets ?? []
        )
      }
    }

    func syncDocumentText(in textView: NSTextView, coordinator: Coordinator) -> Bool {
      let textChanged = textView.string != attributedText.string
      guard textChanged else { return false }

      let previousSelection = textView.selectedRange()
      let bodyFont = textView.font ?? Self.defaultBodyFont
      let styled = Self.applyingDefaultAttributes(to: attributedText, defaultFont: bodyFont)
      textView.textStorage?.setAttributedString(styled)
      coordinator.clearTemporaryHighlights(in: textView)
      coordinator.lastAppliedSource = NSAttributedString(attributedString: attributedText)

      if pendingSelectionRange == nil {
        let totalUTF16 = (textView.string as NSString).length
        if !coordinator.hasPerformedInitialCursorPositioning && !attributedText.string.isEmpty {
          textView.setSelectedRange(NSRange(location: totalUTF16, length: 0))
          coordinator.hasPerformedInitialCursorPositioning = true
        } else {
          textView.setSelectedRange(Self.clampedRange(previousSelection, utf16Length: totalUTF16))
        }
      }

      return true
    }

    static func applyPendingSelection(
      _ requested: NSRange,
      to textView: NSTextView,
      clearSelection: @escaping @MainActor () -> Void
    ) {
      let totalUTF16 = (textView.string as NSString).length
      textView.setSelectedRange(Self.clampedRange(requested, utf16Length: totalUTF16))
      let bodyFont = textView.font ?? Self.defaultBodyFont
      textView.typingAttributes = [
        .font: bodyFont,
        .foregroundColor: NSColor.labelColor
      ]
      DispatchQueue.main.async {
        clearSelection()
      }
    }

    static func clampedRange(_ range: NSRange, utf16Length: Int) -> NSRange {
      let safeLocation = max(0, min(range.location, utf16Length))
      let safeLength = max(0, min(range.length, utf16Length - safeLocation))
      return NSRange(location: safeLocation, length: safeLength)
    }

    static func measureHeight(for textView: NSTextView, width: CGFloat) -> CGFloat {
      guard let layoutManager = textView.layoutManager,
        let textContainer = textView.textContainer
      else {
        return 1
      }
      let inset = textView.textContainerInset
      let containerWidth = max(width - inset.width * 2, 1)
      if abs(textContainer.containerSize.width - containerWidth) > 0.5 {
        textContainer.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
      }
      layoutManager.ensureLayout(for: textContainer)
      let usedRect = layoutManager.usedRect(for: textContainer)
      let lineHeight = textView.font.map { layoutManager.defaultLineHeight(for: $0) } ?? 20
      return max(ceil(usedRect.height + inset.height * 2), ceil(lineHeight + inset.height * 2), 1)
    }

    static func applyingDefaultAttributes(
      to source: NSAttributedString,
      defaultFont: NSFont
    ) -> NSAttributedString {
      let mutable = NSMutableAttributedString(attributedString: source)
      var location = 0
      while location < mutable.length {
        var range = NSRange(location: 0, length: 0)
        let attrs = mutable.attributes(at: location, effectiveRange: &range)
        var newAttrs = attrs
        var needsUpdate = false

        if attrs[.font] == nil {
          newAttrs[.font] = defaultFont
          needsUpdate = true
        }
        if attrs[.foregroundColor] == nil && attrs[.link] == nil {
          newAttrs[.foregroundColor] = NSColor.labelColor
          needsUpdate = true
        }
        if needsUpdate {
          mutable.setAttributes(newAttrs, range: range)
        }
        location = range.location + range.length
      }
      return mutable
    }

    static func sanitizingLinksOnly(_ source: NSAttributedString) -> NSAttributedString {
      let mutable = NSMutableAttributedString(attributedString: source)
      var location = 0
      while location < mutable.length {
        var range = NSRange(location: 0, length: 0)
        let attrs = mutable.attributes(at: location, effectiveRange: &range)
        var preservedAttrs: [NSAttributedString.Key: Any] = [:]

        let hasLink = attrs[.link] != nil
        if let link = attrs[.link] {
          preservedAttrs[.link] = link
        }
        if let font = attrs[.font] {
          preservedAttrs[.font] = font
        }
        if let color = attrs[.foregroundColor] {
          preservedAttrs[.foregroundColor] = color
        } else if !hasLink {
          preservedAttrs[.foregroundColor] = NSColor.labelColor
        }

        mutable.setAttributes(preservedAttrs, range: range)
        location = range.location + range.length
      }
      return mutable
    }
  }
#endif
