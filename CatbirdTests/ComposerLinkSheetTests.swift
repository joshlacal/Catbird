import SwiftUI
import Testing
import UIKit

@testable import Catbird

@MainActor
@Suite("The composer’s link sheet", .serialized, .timeLimit(.minutes(1)))
struct ComposerLinkSheetTests {
  @Test("shows the chosen words, which the link goes on")
  func chosenWords() async throws {
    try await withLinkSheet(on: "wren", in: "Saw a wren") { sheet in
      try await sheet.wait(for: "Selected Text")
      #expect(!sheet.said.contains("Display Text"))
    }
  }

  @Test("asks what the link should say when no words are chosen")
  func noWords() async throws {
    try await withLinkSheet(on: "", in: "Saw a wren") { sheet in
      try await sheet.wait(for: "Display Text")
      #expect(!sheet.said.contains("Selected Text"))
    }
  }

  /// Writes `text` in the composer, selects `words` there and opens the link sheet from the text's menu.
  private func withLinkSheet(
    on words: String, in text: String, _ check: (SpokenScreen) async throws -> Void
  ) async throws {
    try await withSpokenScreen(
      showing: Composer(text: text), server: ProfileSectionStubProtocol.makeServer()
    ) { screen in
      let end = ContinuousClock.now + .seconds(5)
      while screen.find(LinkEditableTextView.self)?.text != text, ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
      }
      let editor = try #require(screen.find(LinkEditableTextView.self))
      #expect(editor.text == text)

      let range =
        words.isEmpty
        ? NSRange(location: text.utf16.count, length: 0) : (text as NSString).range(of: words)
      editor.selectedRange = range
      editor.linkCreationDelegate?.requestLinkCreation(for: words, in: range)
      try await check(screen.sheet())

      // An empty post leaves no draft behind.
      editor.text = ""
      editor.delegate?.textViewDidChange?(editor)
    }
  }

  private struct Composer: View {
    let text: String
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var scene

    var body: some View {
      PostComposerViewUIKit(
        initialText: text, appState: appState, editingSession: scene.composerEditingSession)
    }
  }
}
