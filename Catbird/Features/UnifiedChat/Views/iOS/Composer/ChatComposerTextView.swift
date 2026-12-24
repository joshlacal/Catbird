#if os(iOS)
import UIKit
import UniformTypeIdentifiers

/// The composer's text view. Adds two behaviours a plain `UITextView` lacks:
/// a hardware Return sends (Shift-Return inserts a newline), and pasting an
/// image hands the image bytes to the composer when images are allowed.
final class ChatComposerTextView: UITextView {
    /// Called before `onHardwareReturn` when a hardware key is pressed while the field has no
    /// marked IME text. Used to navigate/accept/dismiss the `@handle` mention popup.
    var onMentionKeyPress: ((UIKey) -> Bool)?
  /// Called for a hardware-keyboard Return without Shift. Returns whether the
  /// press was consumed; an unconsumed press inserts a newline as usual.
  var onHardwareReturn: (() -> Bool)?
  /// Set when the conversation accepts images; receives the pasted bytes.
  var onPasteImage: (@MainActor (Data) -> Void)?
  /// True while the field is editing a sent message: an edit carries text only,
  /// so a pasted image must not be staged behind it.
  var isImagePasteSuspended = false

    // MARK: - Hardware Return & Mention Keys

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if markedTextRange == nil,
        let key = presses.first?.key,
        presses.count == 1
      {
        if onMentionKeyPress?(key) == true {
          return
        }
        if key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
          Self.isPlainReturn(key.modifierFlags),
          onHardwareReturn?() == true
        {
          return
        }
      }
    super.pressesBegan(presses, with: event)
  }

  /// Return with no modifier other than Caps Lock or the numeric-pad flag sends.
  static func isPlainReturn(_ flags: UIKeyModifierFlags) -> Bool {
    flags.subtracting([.alphaShift, .numericPad]).isEmpty
  }

  // MARK: - Image Paste

  private var pasteboardImageProvider: NSItemProvider? {
    let pasteboard = UIPasteboard.general
    guard Self.pastesAsImage(
      acceptsImages: onPasteImage != nil && !isImagePasteSuspended,
      hasImages: pasteboard.hasImages,
      hasStrings: pasteboard.hasStrings
    ) else { return nil }
    return pasteboard.itemProviders.first {
      $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }
  }

  /// A paste becomes an image attachment only when the pasteboard holds an
  /// image and no text. Text copied from an app that also publishes a picture
  /// of the selection (slides, documents, some web pages) pastes as text.
  static func pastesAsImage(acceptsImages: Bool, hasImages: Bool, hasStrings: Bool) -> Bool {
    acceptsImages && hasImages && !hasStrings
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
