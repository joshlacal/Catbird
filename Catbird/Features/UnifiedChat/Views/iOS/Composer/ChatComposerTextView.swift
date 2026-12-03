#if os(iOS)
import UIKit
import UniformTypeIdentifiers

/// The composer's text view. Adds two behaviours a plain `UITextView` lacks:
/// a hardware Return sends (Shift-Return inserts a newline), and pasting an
/// image hands the image bytes to the composer when images are allowed.
final class ChatComposerTextView: UITextView {
  /// Called for a hardware-keyboard Return without Shift. Returns whether the
  /// press was consumed; an unconsumed press inserts a newline as usual.
  var onHardwareReturn: (() -> Bool)?
  /// Set when the conversation accepts images; receives the pasted bytes.
  var onPasteImage: (@MainActor (Data) -> Void)?

  // MARK: - Hardware Return

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if markedTextRange == nil,
       let key = presses.first?.key,
       presses.count == 1,
       key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
       Self.isPlainReturn(key.modifierFlags),
       onHardwareReturn?() == true {
      return
    }
    super.pressesBegan(presses, with: event)
  }

  /// Return with no modifier other than Caps Lock or the numeric-pad flag sends.
  static func isPlainReturn(_ flags: UIKeyModifierFlags) -> Bool {
    flags.subtracting([.alphaShift, .numericPad]).isEmpty
  }

  // MARK: - Image Paste

  private var pasteboardImageProvider: NSItemProvider? {
    guard onPasteImage != nil, UIPasteboard.general.hasImages else { return nil }
    return UIPasteboard.general.itemProviders.first {
      $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(paste(_:)), pasteboardImageProvider != nil {
      return true
    }
    return super.canPerformAction(action, withSender: sender)
  }

  override func paste(_ sender: Any?) {
    guard let provider = pasteboardImageProvider, let onPasteImage else {
      super.paste(sender)
      return
    }
    // Load the original bytes (keeps GIFs animated); the receiver prepares them
    // for upload, which strips metadata and enforces the size ceiling.
    let typeIdentifier = provider.registeredTypeIdentifiers.first {
      UTType($0)?.conforms(to: .image) == true
    } ?? UTType.image.identifier
    provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
      guard let data, !data.isEmpty else { return }
      Task { @MainActor in onPasteImage(data) }
    }
  }
}
#endif
