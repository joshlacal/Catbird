import Foundation
import Testing
@testable import Catbird

@Suite("Composer link edit safety")
struct ComposerLinkEditTests {
  @Test("Hide only the selected address and its separator")
  func hideAddress() throws {
    let url = "https://example.org/report"
    let samples = [
      ("  \(url)  🐦  one", "🐦  one"),
      ("one  \(url) \n", "one"),
      ("one \(url) two   three", "one two   three"),
      ("\(url)s and \(url) twice", "\(url)s and twice"),
      ("\(url) then \(url)", "then \(url)"),
      ("See (\(url)), then more", "See, then more"),
      ("See (\(url)) for details", "See for details"),
      (" \(url) ", "")
    ]
    for (text, expected) in samples {
      let range = try #require(ComposerLinkEdit.hiddenAddressRange(url, in: text))
      #expect(text.replacingCharacters(in: range, with: "") == expected)
    }
    #expect(ComposerLinkEdit.hiddenAddressRange(url, in: url + "s") == nil)
  }

  @Test("The link after a hidden URL stays on the last of two identical phrases")
  func keepExactLinkAfterHidingAddress() throws {
    let url = "https://example.org/report"
    let text = "🐦 here \(url) here"
    let range = try #require(ComposerLinkEdit.hiddenAddressRange(url, in: text))
    let original = RichTextFacetUtils.LinkFacet(
      range: (text as NSString).range(of: "here", options: .backwards),
      url: try #require(URL(string: "https://example.org/more")), displayText: "here")
    let moved = ComposerLinkEdit.movingLinks([original], replacing: NSRange(range, in: text), withLength: 0)
    #expect(moved.first?.id == original.id)
    #expect(moved.first?.range == ("🐦 here here" as NSString).range(of: "here", options: .backwards))
  }

  @Test func freshCaretInsertionCreatesVisibleLinkedText() {
    let text = NSAttributedString(string: "Hello ")
    let selection = ComposerLinkEdit.selection(
      requestedRange: NSRange(location: text.length, length: 0),
      in: text
    )

    let result = ComposerLinkEdit.apply(
      url: URL(string: "https://example.com")!,
      displayText: "Example",
      selection: selection,
      to: text
    )

    #expect(result?.attributedText.string == "Hello Example")
    #expect(result?.linkedRange == NSRange(location: 6, length: 7))
    #expect(result?.caretRange == NSRange(location: 13, length: 0))
    #expect(result?.attributedText.attribute(
      .link,
      at: 6,
      effectiveRange: nil
    ) as? URL == URL(string: "https://example.com"))
  }

  @Test func linkAfterAWordGetsASpace() throws {
    let result = try insertLink(into: "Saw a wren")

    #expect(result.attributedText.string == "Saw a wren example.com")
    #expect(result.linkedRange == NSRange(location: 11, length: 11))
    #expect(result.linkFacet.range == result.linkedRange)
    #expect(result.caretRange == NSRange(location: 22, length: 0))
    #expect(result.attributedText.attribute(.link, at: 10, effectiveRange: nil) == nil)
  }

  @Test(arguments: ["", "Saw a wren ", "Saw a wren\n", "Saw a wren (", "見て", "👉", "1️⃣"])
  func linkThatNeedsNoSpaceGetsNone(after text: String) throws {
    #expect(try insertLink(into: text).attributedText.string == text + "example.com")
  }

  @Test(arguments: ["today", "2 wrens", "(today)", "“Today”", "#birds", "@wren.test"])
  func linkBeforeAWordGetsASpace(_ next: String) throws {
    let result = try insertLink(into: "Saw ", before: next)

    #expect(result.attributedText.string == "Saw example.com " + next)
    #expect(result.linkedRange == NSRange(location: 4, length: 11))
    #expect(result.linkFacet.range == result.linkedRange)
    #expect(result.caretRange == NSRange(location: 15, length: 0))
    #expect(result.attributedText.attribute(.link, at: 15, effectiveRange: nil) == nil)
  }

  @Test(arguments: [" today", "\ntoday", ", today", ".", ")", "を見て", "👉"])
  func linkThatNeedsNoSpaceGetsNone(before next: String) throws {
    let result = try insertLink(into: "Saw ", before: next)
    #expect(result.attributedText.string == "Saw example.com" + next)
  }

  @Test func linkInsideAWordGetsBothSpaces() throws {
    let result = try insertLink(into: "Cat", before: "bird")

    #expect(result.attributedText.string == "Cat example.com bird")
    #expect(result.linkedRange == NSRange(location: 4, length: 11))
  }

  /// Adds a link without a label between two texts.
  private func insertLink(into text: String, before next: String = "") throws -> ComposerLinkEdit.Result {
    let caret = NSRange(location: text.utf16.count, length: 0)
    let text = NSAttributedString(string: text + next)
    let url = try #require(URL(string: "https://example.com"))
    let selection = ComposerLinkEdit.selection(requestedRange: caret, in: text)
    return try #require(ComposerLinkEdit.apply(url: url, displayText: nil, selection: selection, to: text))
  }

  @Test func linkLeavesOutTheSpacesAroundTheChosenWords() throws {
    let text = NSAttributedString(string: "Saw a wren today")
    let selection = ComposerLinkEdit.selection(requestedRange: NSRange(location: 3, length: 8), in: text)
    #expect(selection.selectedText == "a wren")

    let url = try #require(URL(string: "https://example.com"))
    let result = try #require(ComposerLinkEdit.apply(url: url, displayText: nil, selection: selection, to: text))
    #expect(result.attributedText.string == "Saw a wren today")
    #expect(result.linkedRange == NSRange(location: 4, length: 6))
  }

  /// There are no words to link, so the link needs words of its own.
  @Test(arguments: [" ", "\n", " \n "])
  func chosenSpaceCountsAsACaret(_ space: String) throws {
    let text = NSAttributedString(string: "Saw" + space + "today")
    let selection = ComposerLinkEdit.selection(
      requestedRange: NSRange(location: 3, length: space.utf16.count), in: text)
    #expect(selection.selectedText.isEmpty)

    let url = try #require(URL(string: "https://example.com"))
    let result = try #require(ComposerLinkEdit.apply(url: url, displayText: nil, selection: selection, to: text))
    #expect(result.attributedText.string == "Saw" + space + "example.com today")
    #expect(result.linkedRange == NSRange(location: 3 + space.utf16.count, length: 11))
  }

  @Test func staleSelectionIsRejected() {
    let original = NSAttributedString(string: "selected text")
    let selection = ComposerLinkEdit.selection(
      requestedRange: NSRange(location: 0, length: original.length),
      in: original
    )

    let changed = NSAttributedString(string: "different text")
    let result = ComposerLinkEdit.apply(
      url: URL(string: "https://example.com")!,
      displayText: nil,
      selection: selection,
      to: changed
    )

    #expect(result == nil)
  }

  @Test func outOfBoundsSelectionIsRejectedInsteadOfClamped() {
    let text = NSAttributedString(string: "short")
    let selection = ComposerLinkEdit.Selection(
      range: NSRange(location: 20, length: 3),
      selectedText: "old",
      sourceText: text.string
    )

    let result = ComposerLinkEdit.apply(
      url: URL(string: "https://example.com")!,
      displayText: nil,
      selection: selection,
      to: text
    )

    #expect(result == nil)
  }

  @Test func invalidPresentationRangeFallsBackToSafeCaret() {
    let text = NSAttributedString(string: "Hello")

    let selection = ComposerLinkEdit.selection(
      requestedRange: NSRange(location: 99, length: 1),
      in: text
    )

    #expect(selection.range == NSRange(location: text.length, length: 0))
    #expect(selection.selectedText.isEmpty)
  }
}
