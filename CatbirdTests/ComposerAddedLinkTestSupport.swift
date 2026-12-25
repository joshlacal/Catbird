import SwiftUI
import UIKit

@testable import Catbird

extension ComposerAddedLinkTests {
  /// The composer's text view, wired to the model as on its screen.
  @MainActor
  final class Editor {
    let model: PostComposerViewModel
    let textView = UITextView(usingTextLayoutManager: true)
    private let coordinator: EnhancedRichTextEditor.Coordinator

    init(_ model: PostComposerViewModel) {
      self.model = model
      coordinator = EnhancedRichTextEditor(
        attributedText: Binding(get: { model.richAttributedText }, set: { model.richAttributedText = $0 }),
        linkFacets: Binding(get: { model.activeLinkFacets }, set: { model.activeLinkFacets = $0 }),
        pendingSelectionRange: .constant(nil),
        placeholder: "",
        onMediaPasted: { _ in },
        onTextChanged: { text, cursor in
          model.updateFromAttributedText(text, cursorPosition: cursor)
          model.updateManualLinkFacets(from: model.activeLinkFacets)
        },
        onLinkCreationRequested: { _, _ in }
      ).makeCoordinator()
      textView.attributedText = model.richAttributedText
      model.activeRichTextView = textView
    }

    /// A pause in typing: the composer reads the text, and what it found shows in the text view.
    func pause() async {
      await model.textProcessingDebounceTask?.value
      model.urlCardDebounceTask?.cancel()
      coordinator.applyVisualAttributes(from: model.richAttributedText, to: textView)
    }

    func type(_ characters: String, after words: String) {
      let caret = NSMaxRange((textView.text as NSString).range(of: words))
      textView.selectedRange = NSRange(location: caret, length: 0)
      textView.insertText(characters)
      coordinator.textViewDidChange(textView)
    }

    func delete(_ words: String) {
      textView.selectedRange = (textView.text as NSString).range(of: words)
      textView.deleteBackward()
      coordinator.textViewDidChange(textView)
    }
  }
}
