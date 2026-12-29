#if os(macOS)
  import AppKit
  import Foundation
  import SwiftUI
  import Testing
  import UniformTypeIdentifiers
  @testable import Catbird

  @MainActor
  @Suite("MacOSTextEditorBridge")
  struct MacOSTextEditorBridgeTests {
    private final class StorageEditRecorder: NSObject, NSTextStorageDelegate {
      var editCount = 0

      func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
      ) {
        editCount += 1
      }
    }

    private final class LinkDelegateSpy: LinkCreationDelegate {
      var requests: [(text: String, range: NSRange)] = []

      func requestLinkCreation(for text: String, in range: NSRange) {
        requests.append((text: text, range: range))
      }
    }

    private func makeCoordinator(
      source: NSAttributedString = NSAttributedString(),
      onHeightChange: ((CGFloat) -> Void)? = nil
    ) -> MacOSTextEditorBridge.Coordinator {
      MacOSTextEditorBridge(
        attributedText: .constant(source),
        linkFacets: .constant([]),
        pendingSelectionRange: .constant(nil),
        placeholder: "What’s on your mind?",
        onMediaPasted: { _ in },
        onTextChanged: { _, _ in },
        onLinkCreationRequested: { _, _ in },
        onHeightChange: onHeightChange
      ).makeCoordinator()
    }

    private func makeSamplePNGData() throws -> Data {
      let rep = try #require(
        NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: 2,
          pixelsHigh: 2,
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .deviceRGB,
          bytesPerRow: 0,
          bitsPerPixel: 0
        )
      )
      return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test("Pending selection clamps using UTF-16 length across emoji and resets typing attributes")
    func pendingSelectionClampsUTF16AndResetsTypingAttributes() async throws {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let bodyFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
      textView.font = bodyFont
      let sample = "Hi 👋🏽 @catbird"
      let utf16Length = (sample as NSString).length
      #expect(utf16Length > sample.count)

      textView.string = sample
      textView.typingAttributes = [
        .font: NSFont.boldSystemFont(ofSize: 20),
        .foregroundColor: NSColor.systemBlue,
        .link: try #require(URL(string: "https://example.com"))
      ]

      var cleared = false
      MacOSTextEditorBridge.applyPendingSelection(
        NSRange(location: utf16Length + 10, length: 5),
        to: textView
      ) {
        cleared = true
      }

      #expect(textView.selectedRange() == NSRange(location: utf16Length, length: 0))
      #expect(textView.typingAttributes[.font] as? NSFont == bodyFont)
      #expect(textView.typingAttributes[.foregroundColor] as? NSColor == NSColor.labelColor)
      #expect(textView.typingAttributes[.link] == nil)

      await Task.yield()
      try await Task.sleep(for: .milliseconds(20))
      #expect(cleared)
    }

    @Test("Focus activation tracks non-nil UUID changes and ignores nil")
    func focusActivationTracking() {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      textView.isEditable = true
      let coordinator = makeCoordinator()

      coordinator.applyFocusActivation(nil, to: textView)
      #expect(coordinator.lastFocusID == nil)
      #expect(!textView.requestFocusOnAttach)

      let firstID = UUID()
      coordinator.applyFocusActivation(firstID, to: textView)
      #expect(coordinator.lastFocusID == firstID)
      #expect(textView.requestFocusOnAttach)

      textView.requestFocusOnAttach = false
      coordinator.applyFocusActivation(firstID, to: textView)
      #expect(!textView.requestFocusOnAttach)

      coordinator.applyFocusActivation(nil, to: textView)
      #expect(coordinator.lastFocusID == nil)

      let secondID = UUID()
      coordinator.applyFocusActivation(secondID, to: textView)
      #expect(coordinator.lastFocusID == secondID)
      #expect(textView.requestFocusOnAttach)
    }

    @Test("Visual highlight attributes do not mutate text storage or reset selection")
    func visualHighlightsAvoidStorageEdits() {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let text = "Hello @bsky.app world"
      textView.textStorage?.setAttributedString(NSAttributedString(string: text))
      textView.setSelectedRange(NSRange(location: 15, length: 0))

      let recorder = StorageEditRecorder()
      textView.textStorage?.delegate = recorder

      let highlighted = NSMutableAttributedString(string: text)
      highlighted.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: NSRange(location: 6, length: 9))
      let coordinator = makeCoordinator(source: highlighted)

      coordinator.applyVisualAttributes(from: highlighted, to: textView)
      #expect(recorder.editCount == 0)
      #expect(textView.selectedRange() == NSRange(location: 15, length: 0))

      let temporaryColor =
        textView.layoutManager?.temporaryAttributes(
          atCharacterIndex: 7,
          effectiveRange: nil
        )[.foregroundColor] as? NSColor
      #expect(temporaryColor == NSColor.systemBlue)
    }

    @Test("Links sync once into storage and sanitization keeps only link attributes")
    func linksSyncAndSanitize() throws {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let text = "Read the docs"
      textView.textStorage?.setAttributedString(NSAttributedString(string: text))

      let recorder = StorageEditRecorder()
      textView.textStorage?.delegate = recorder

      let url = try #require(URL(string: "https://example.com"))
      let linked = NSMutableAttributedString(string: text)
      linked.addAttribute(.link, value: url, range: NSRange(location: 9, length: 4))
      let coordinator = makeCoordinator(source: linked)

      coordinator.applyVisualAttributes(from: linked, to: textView)
      #expect(textView.textStorage?.attribute(.link, at: 10, effectiveRange: nil) as? URL == url)
      let editsAfterLink = recorder.editCount
      #expect(editsAfterLink > 0)

      let recolored = NSMutableAttributedString(attributedString: linked)
      recolored.addAttribute(
        .foregroundColor,
        value: NSColor.secondaryLabelColor,
        range: NSRange(location: 0, length: 4)
      )
      coordinator.applyVisualAttributes(from: recolored, to: textView)
      #expect(recorder.editCount == editsAfterLink)

      textView.textStorage?.addAttribute(
        .strikethroughStyle,
        value: NSUnderlineStyle.single.rawValue,
        range: NSRange(location: 0, length: 4)
      )
      coordinator.sanitizeTextViewIfNeeded(textView)
      #expect(textView.textStorage?.attribute(.strikethroughStyle, at: 0, effectiveRange: nil) == nil)
      #expect(textView.textStorage?.attribute(.link, at: 10, effectiveRange: nil) as? URL == url)
    }

    @Test("Image paste routes to onMediaPasted normally and is blocked in textOnly mode")
    func imagePasteRespectsTextOnly() throws {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let pngData = try makeSamplePNGData()
      let pasteboard = NSPasteboard.withUniqueName()
      defer { pasteboard.releaseGlobally() }

      pasteboard.clearContents()
      pasteboard.setData(pngData, forType: .png)

      var receivedProviders: [[NSItemProvider]] = []
      textView.onMediaPasted = { providers in
        receivedProviders.append(providers)
      }

      textView.isTextOnly = false
      textView.handlePaste(from: pasteboard, sender: nil)
      #expect(receivedProviders.count == 1)
      #expect(receivedProviders[0].count == 1)

      textView.isTextOnly = true
      textView.handlePaste(from: pasteboard, sender: nil)
      #expect(receivedProviders.count == 1)
    }

    @Test("Context menu exposes Create Link only when non-whitespace text is selected and not textOnly")
    func contextMenuLinkCreation() throws {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let delegateSpy = LinkDelegateSpy()
      textView.linkCreationDelegate = delegateSpy
      textView.string = "Hello world"

      let event = try #require(
        NSEvent.mouseEvent(
          with: .rightMouseDown,
          location: .zero,
          modifierFlags: [],
          timestamp: 0,
          windowNumber: 0,
          context: nil,
          eventNumber: 0,
          clickCount: 1,
          pressure: 1
        )
      )

      textView.setSelectedRange(NSRange(location: 0, length: 5))
      let menuWithSelection = textView.menu(for: event)
      #expect(menuWithSelection?.items.first?.title == "Create Link")

      textView.triggerLinkCreation()
      #expect(delegateSpy.requests.count == 1)
      #expect(delegateSpy.requests[0].text == "Hello")
      #expect(delegateSpy.requests[0].range == NSRange(location: 0, length: 5))

      textView.isTextOnly = true
      let menuWhenTextOnly = textView.menu(for: event)
      #expect(menuWhenTextOnly?.items.first?.title != "Create Link")
    }

    @Test("NSLayoutManager height measurement grows for wrapped multi-line text")
    func heightMeasurementGrowsWithLines() {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
      textView.frame = NSRect(x: 0, y: 0, width: 240, height: 100)
      textView.string = "Short line"

      var reportedHeights: [CGFloat] = []
      let coordinator = makeCoordinator { height in
        reportedHeights.append(height)
      }

      coordinator.updateHeight(for: textView, force: true)
      #expect(reportedHeights.count == 1)
      let singleLineHeight = reportedHeights[0]
      #expect(singleLineHeight > 0)

      textView.string = "Line 1\nLine 2\nLine 3\nLine 4\nLine 5"
      coordinator.updateHeight(for: textView, force: true)
      #expect(reportedHeights.count == 2)
      #expect(reportedHeights[1] > singleLineHeight)
    }
  }

  extension MacOSTextEditorBridgeTests {
  }

  extension MacOSTextEditorBridgeTests {
    @Test("A cleaned URL paste preserves the original selection and text for undo")
    func trackingPastePreservesUndo() {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let pasteboard = NSPasteboard.withUniqueName()
      defer { pasteboard.releaseGlobally() }
      let pasted = "https://example.com/article?utm_source=feed&keep=yes"
      let original = "🐦 replace this"
      let selection = (original as NSString).range(of: "replace")
      pasteboard.setString(pasted, forType: .string)
      let coordinator = makeCoordinator()
      var calls = 0
      coordinator.parent.onTrackingLinkStripped = { result, oldText, oldSelection, links in
        calls += 1
        #expect(result.originalText == pasted)
        #expect(oldText == original)
        #expect(oldSelection == selection)
        #expect(links.isEmpty)
      }
      textView.delegate = coordinator
      textView.string = original
      textView.setSelectedRange(selection)
      textView.isEditable = false
      textView.handlePaste(from: pasteboard, sender: nil)
      #expect(textView.string == original)
      #expect(calls == 0)

      textView.isEditable = true
      textView.setSelectedRange(selection)
      textView.handlePaste(from: pasteboard, sender: nil)
      #expect(textView.string == "🐦 https://example.com/article?keep=yes this")
      #expect(calls == 1)
    }

    @Test("Rich paste uses editor defaults and keeps link destinations and selection")
    func richPasteResetsForeignStyles() throws {
      let (_, textView) = MacOSTextEditorBridge.LinkEditableTextView.makeScrollableTextView()
      let storage = try #require(textView.textStorage)
      let coordinator = makeCoordinator()
      let url = try #require(URL(string: "https://example.com/article"))
      let pasted = NSMutableAttributedString(
        string: "Read this now",
        attributes: [
          .font: NSFont.boldSystemFont(ofSize: 64),
          .foregroundColor: NSColor.black,
          .backgroundColor: NSColor.yellow
        ]
      )
      pasted.addAttribute(.link, value: url, range: NSRange(location: 5, length: 4))
      storage.setAttributedString(pasted)
      let selection = NSRange(location: pasted.length, length: 0)
      textView.setSelectedRange(selection)
      coordinator.sanitizeTextViewIfNeeded(textView)

      let body = MacOSTextEditorBridge.defaultBodyFont
      #expect(textView.string == pasted.string)
      #expect(textView.selectedRange() == selection)
      for index in [0, 6, 11] {
        #expect(storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont == body)
        #expect(storage.attribute(.backgroundColor, at: index, effectiveRange: nil) == nil)
      }
      #expect(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == NSColor.labelColor)
      #expect(storage.attribute(.foregroundColor, at: 6, effectiveRange: nil) == nil)
      #expect(storage.attribute(.link, at: 6, effectiveRange: nil) as? URL == url)
      #expect(storage.attribute(.link, at: 11, effectiveRange: nil) == nil)
      #expect(textView.typingAttributes[.font] as? NSFont == body)
      #expect(textView.typingAttributes[.foregroundColor] as? NSColor == NSColor.labelColor)
    }
  }
#endif
