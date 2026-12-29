#if os(macOS)
  import AppKit
  import Foundation

  extension MacOSTextEditorBridge.Coordinator {
    func applyFocusActivation(
      _ focusActivationID: UUID?,
      to textView: MacOSTextEditorBridge.LinkEditableTextView
    ) {
      guard let focusActivationID else {
        lastFocusID = nil
        return
      }
      guard lastFocusID != focusActivationID else { return }

      lastFocusID = focusActivationID
      guard textView.window?.firstResponder !== textView else { return }
      if textView.window == nil {
        textView.requestFocusOnAttach = true
      }
      DispatchQueue.main.async { [weak textView] in
        guard let textView, textView.isEditable, textView.window?.firstResponder !== textView else { return }
        textView.window?.makeFirstResponder(textView)
      }
    }

    func updatePlaceholder(_ placeholder: String, in textView: NSTextView) {
      placeholderLabel?.stringValue = placeholder
      placeholderLabel?.isHidden = !textView.string.isEmpty
      textView.setAccessibilityLabel(placeholder)
    }

    func updateHeight(for textView: NSTextView, force: Bool = false) {
      let fallbackWidth = textView.enclosingScrollView?.contentSize.width ?? 0
      let width = textView.bounds.width > 0 ? textView.bounds.width : fallbackWidth
      guard width.isFinite, width > 0 else { return }
      let widthChanged = abs(width - lastMeasuredWidth) > 0.5
      guard force || widthChanged else { return }

      let measuredHeight = MacOSTextEditorBridge.measureHeight(for: textView, width: width)
      lastMeasuredWidth = width

      if lastReportedHeight == 0 || abs(measuredHeight - lastReportedHeight) >= 0.5 {
        lastReportedHeight = measuredHeight
        parent.onHeightChange?(measuredHeight)
      }
    }

    func applyVisualAttributes(from source: NSAttributedString, to textView: NSTextView) {
      guard textView.string == source.string, !textView.hasMarkedText() else { return }
      guard lastAppliedSource?.isEqual(to: source) != true else { return }

      syncLinkAttributes(from: source, into: textView)
      applyTemporaryHighlights(from: source, to: textView)
      resetTypingAttributesIfOutsideLink(textView)
      lastAppliedSource = NSAttributedString(attributedString: source)
    }

    func clearTemporaryHighlights(in textView: NSTextView) {
      guard let layoutManager = textView.layoutManager,
        let storage = textView.textStorage
      else {
        return
      }
      let full = NSRange(location: 0, length: storage.length)
      layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
      layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
    }

    func sanitizeTextViewIfNeeded(_ textView: NSTextView) {
      guard !isSanitizing, let storage = textView.textStorage else { return }
      let current = NSAttributedString(attributedString: storage)
      let sanitized = MacOSTextEditorBridge.sanitizingLinksOnly(current)
      guard sanitized != current else { return }

      isSanitizing = true
      defer { isSanitizing = false }

      let previousRange = textView.selectedRange()
      let bodyFont = textView.font ?? MacOSTextEditorBridge.defaultBodyFont
      let withFont = MacOSTextEditorBridge.applyingDefaultAttributes(to: sanitized, defaultFont: bodyFont)
      storage.setAttributedString(withFont)
      let totalUTF16 = (textView.string as NSString).length
      textView.setSelectedRange(MacOSTextEditorBridge.clampedRange(previousRange, utf16Length: totalUTF16))

      let updated = NSAttributedString(attributedString: storage)
      parent.attributedText = updated
      updateLinkFacetsForTextChange(in: updated)
    }

    func updateLinkFacetsForTextChange(in attributedText: NSAttributedString) {
      let newFacets = RichTextFacetUtils.linkFacets(in: attributedText)
      if !parent.linkFacets.isEmpty || !newFacets.isEmpty, parent.linkFacets != newFacets {
        parent.linkFacets = newFacets
      }
    }

    private func linkRuns(in text: NSAttributedString) -> [(NSRange, NSObject)] {
      var runs: [(NSRange, NSObject)] = []
      text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
        if let link = value as? NSObject {
          runs.append((range, link))
        }
      }
      return runs
    }

    private func syncLinkAttributes(from source: NSAttributedString, into textView: NSTextView) {
      guard let storage = textView.textStorage else { return }
      let desired = linkRuns(in: source)
      let current = linkRuns(in: storage)
      let unchanged =
        desired.count == current.count
        && zip(desired, current).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
      guard !unchanged else { return }

      let full = NSRange(location: 0, length: storage.length)
      storage.beginEditing()
      storage.removeAttribute(.link, range: full)
      for (range, link) in desired where NSMaxRange(range) <= storage.length {
        storage.addAttribute(.link, value: link, range: range)
      }
      storage.endEditing()
    }

    private func applyTemporaryHighlights(from source: NSAttributedString, to textView: NSTextView) {
      guard let layoutManager = textView.layoutManager,
        let storage = textView.textStorage
      else {
        return
      }
      let storageLength = storage.length
      let full = NSRange(location: 0, length: storageLength)
      layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
      layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)

      source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, range, _ in
        guard NSMaxRange(range) <= storageLength else { return }
        var tempAttrs: [NSAttributedString.Key: Any] = [:]
        if attrs[.link] == nil, let foregroundColor = attrs[.foregroundColor] as? NSColor {
          tempAttrs[.foregroundColor] = foregroundColor
        }
        if let backgroundColor = attrs[.backgroundColor] as? NSColor {
          tempAttrs[.backgroundColor] = backgroundColor
        }
        if !tempAttrs.isEmpty {
          layoutManager.addTemporaryAttributes(tempAttrs, forCharacterRange: range)
        }
      }
    }

    func resetTypingAttributesIfNeeded(_ textView: NSTextView, at cursorPosition: Int) {
      guard let storage = textView.textStorage,
        cursorPosition >= 0,
        cursorPosition <= storage.length
      else {
        return
      }
      guard cursorPosition > 0 else {
        setDefaultTypingAttributesIfNeeded(textView)
        return
      }

      var effectiveRange = NSRange(location: 0, length: 0)
      let attrs = storage.attributes(at: cursorPosition - 1, effectiveRange: &effectiveRange)
      if attrs[.link] == nil || cursorPosition == NSMaxRange(effectiveRange) {
        setDefaultTypingAttributesIfNeeded(textView)
      }
    }

    private func resetTypingAttributesIfOutsideLink(_ textView: NSTextView) {
      guard let storage = textView.textStorage else { return }
      let cursor = textView.selectedRange().location
      guard cursor > 0, cursor <= storage.length else { return }
      let attrs = storage.attributes(at: cursor - 1, effectiveRange: nil)
      guard attrs[.link] == nil else { return }
      setDefaultTypingAttributesIfNeeded(textView)
    }

    private func setDefaultTypingAttributesIfNeeded(_ textView: NSTextView) {
      let bodyFont = textView.font ?? MacOSTextEditorBridge.defaultBodyFont
      let currentFont = textView.typingAttributes[.font] as? NSFont
      let currentColor = textView.typingAttributes[.foregroundColor] as? NSColor
      let hasExtras = textView.typingAttributes.keys.contains { $0 != .font && $0 != .foregroundColor }
      if currentFont == bodyFont, currentColor == NSColor.labelColor, !hasExtras {
        return
      }
      textView.typingAttributes = [
        .font: bodyFont,
        .foregroundColor: NSColor.labelColor
      ]
    }
  }
#endif
