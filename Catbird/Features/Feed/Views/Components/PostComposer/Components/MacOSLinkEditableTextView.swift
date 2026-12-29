#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers

  extension MacOSTextEditorBridge {
    /// Custom `NSTextView` subclass providing link creation (context menu + `Cmd+L`),
    /// `textOnly`-aware clipboard image paste interception, focus-on-attach, and width-change reporting.
    final class LinkEditableTextView: NSTextView {
      weak var linkCreationDelegate: LinkCreationDelegate?
      var isTextOnly = false
      var onMediaPasted: (([NSItemProvider]) -> Void)?
      var onTrackingLinkStripped: ((URLTrackerStripResult, String, NSRange) -> Void)?
      var onRichTextPasted: ((NSTextView) -> Void)?
      var onBoundsWidthChanged: ((NSTextView) -> Void)?
      var requestFocusOnAttach = false

      private var lastLayoutWidth: CGFloat = 0

      static func makeScrollableTextView() -> (NSScrollView, LinkEditableTextView) {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.autohidesScrollers = true

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(
          size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)

        let textView = LinkEditableTextView(frame: .zero, textContainer: textContainer)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
          width: CGFloat.greatestFiniteMagnitude,
          height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        scrollView.documentView = textView
        return (scrollView, textView)
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard requestFocusOnAttach, let window, window.firstResponder !== self else { return }
        requestFocusOnAttach = false
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isEditable, self.window?.firstResponder !== self else { return }
          self.window?.makeFirstResponder(self)
        }
      }

      override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let width = newSize.width
        guard width.isFinite, width > 0, abs(width - lastLayoutWidth) > 0.5 else { return }
        lastLayoutWidth = width
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          self.onBoundsWidthChanged?(self)
        }
      }

      override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event)
        guard !isTextOnly, linkCreationDelegate != nil else { return baseMenu }

        let range = selectedRange()
        let selection = selectedSubstring(in: range)
        guard range.length > 0,
          !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          return baseMenu
        }

        let targetMenu = baseMenu ?? NSMenu()
        let createLinkItem = NSMenuItem(
          title: String(localized: "Create Link", comment: "Edit menu action to turn selected text into a link"),
          action: #selector(handleCreateLinkMenuAction(_:)),
          keyEquivalent: ""
        )
        createLinkItem.target = self
        if !targetMenu.items.isEmpty {
          targetMenu.insertItem(.separator(), at: 0)
        }
        targetMenu.insertItem(createLinkItem, at: 0)
        return targetMenu
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !isTextOnly,
          linkCreationDelegate != nil,
          window?.firstResponder === self,
          event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
          event.charactersIgnoringModifiers?.lowercased() == "l"
        {
          triggerLinkCreation()
          return true
        }
        return super.performKeyEquivalent(with: event)
      }

      override func paste(_ sender: Any?) {
        handlePaste(from: .general, sender: sender)
      }

      func handlePaste(from pasteboard: NSPasteboard, sender: Any?) {
        let imageProviders = Self.extractImageProviders(from: pasteboard)
        if !imageProviders.isEmpty {
          if !isTextOnly {
            onMediaPasted?(imageProviders)
          }
          return
        }

        if tryPasteWithTrackingStrip(from: pasteboard) {
          return
        }

        if isTextOnly {
          pasteAsPlainText(sender)
          return
        }

        super.paste(sender)
        onRichTextPasted?(self)
      }

      private func tryPasteWithTrackingStrip(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, let onTrackingLinkStripped else { return false }
        let rawText = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL)
        guard let rawText, !rawText.isEmpty else { return false }
        let stripResult = URLTrackerStripper.stripTrackingParameters(in: rawText)
        guard stripResult.didStrip else { return false }

        let previousText = string
        let previousSelection = selectedRange()
        insertText(stripResult.cleanedText, replacementRange: previousSelection)
        onTrackingLinkStripped(stripResult, previousText, previousSelection)
        return true
      }

      @objc private func handleCreateLinkMenuAction(_ sender: Any?) {
        triggerLinkCreation()
      }

      func triggerLinkCreation() {
        let range = selectedRange()
        let text = selectedSubstring(in: range)
        linkCreationDelegate?.requestLinkCreation(for: text, in: range)
      }

      private func selectedSubstring(in range: NSRange) -> String {
        let nsString = string as NSString
        guard range.location != NSNotFound,
          range.location >= 0,
          NSMaxRange(range) <= nsString.length
        else {
          return ""
        }
        return nsString.substring(with: range)
      }

      static func extractImageProviders(from pasteboard: NSPasteboard) -> [NSItemProvider] {
        let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
          .urlReadingFileURLsOnly: true,
          .urlReadingContentsConformToTypes: [UTType.image.identifier]
        ]
        if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL],
          !fileURLs.isEmpty
        {
          let fileProviders = fileURLs.compactMap { NSItemProvider(contentsOf: $0) }
          if !fileProviders.isEmpty {
            return fileProviders
          }
        }

        if let items = pasteboard.pasteboardItems, !items.isEmpty {
          let itemProviders = items.compactMap { imageProvider(from: $0) }
          if !itemProviders.isEmpty {
            return itemProviders
          }
        }

        if let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
          !images.isEmpty
        {
          return images.compactMap { image in
            guard let pngData = pngData(from: image) else { return nil }
            return ComposerImageInput.provider(data: pngData, typeIdentifier: UTType.png.identifier)
          }
        }

        return []
      }

      private static func imageProvider(from item: NSPasteboardItem) -> NSItemProvider? {
        if let pngData = item.data(forType: .png), !pngData.isEmpty {
          return ComposerImageInput.provider(data: pngData, typeIdentifier: UTType.png.identifier)
        }
        if let tiffData = item.data(forType: .tiff), !tiffData.isEmpty {
          if let rep = NSBitmapImageRep(data: tiffData),
            let pngData = rep.representation(using: .png, properties: [:])
          {
            return ComposerImageInput.provider(data: pngData, typeIdentifier: UTType.png.identifier)
          }
          return ComposerImageInput.provider(data: tiffData, typeIdentifier: UTType.tiff.identifier)
        }
        for type in item.types {
          guard let utType = UTType(type.rawValue),
            utType.conforms(to: .image),
            let data = item.data(forType: type),
            !data.isEmpty
          else {
            continue
          }
          return ComposerImageInput.provider(data: data, typeIdentifier: utType.identifier)
        }
        return nil
      }

      private static func pngData(from image: NSImage) -> Data? {
        guard let tiffData = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiffData)
        else {
          return nil
        }
        return rep.representation(using: .png, properties: [:])
      }
    }
  }
#endif
