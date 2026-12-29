//
//  RichEditorContainer.swift
//  Catbird
//

import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import UniformTypeIdentifiers
#endif

struct RichEditorContainer: View {
  @Binding var attributedText: NSAttributedString
  @Binding var linkFacets: [RichTextFacetUtils.LinkFacet]
  @Binding var pendingSelectionRange: NSRange?

  let placeholder: String
  let onMediaPasted: ([NSItemProvider]) -> Void
  let onGenmojiDetected: ([String]) -> Void
  let onTextChanged: (NSAttributedString, Int) -> Void
  let onLinkCreationRequested: (String, NSRange) -> Void
  var onTrackingLinkStripped: TrackingLinkStrippedCallback?

  let focusOnAppear: Bool
  let focusActivationID: UUID?

  let onPhotosAction: () -> Void
  let onVideoAction: () -> Void
  let onAudioAction: () -> Void
  let onGifAction: () -> Void
  let onLabelsAction: () -> Void
  let onThreadgateAction: () -> Void
  let onLanguageAction: () -> Void
  let onThreadAction: () -> Void
  let onLinkAction: () -> Void

  let allowTenor: Bool
  var textOnly = false
  var minEditorHeight: CGFloat = 120
  #if os(iOS)
  var onTextViewCreated: ((UITextView) -> Void)? = nil
  #else
  var onTextViewCreated: ((Any) -> Void)? = nil
  #endif
  @State private var measuredTextHeight: CGFloat = 0

  private var effectiveHeight: CGFloat {
    max(measuredTextHeight, minEditorHeight)
  }

  var body: some View {
    #if os(macOS)
    // macOS: use the native SwiftUI TextEditor path (available macOS 26+)
    // EnhancedRichTextEditor is UIKit-only; ModernEnhancedRichTextEditor works on both platforms.
    ModernEnhancedRichTextEditor(
      attributedText: $attributedText,
      linkFacets: $linkFacets,
      placeholder: placeholder,
      onImagePasted: { image in
        if let pngData = Self.pngData(from: image) {
          let provider = NSItemProvider(item: pngData as NSData, typeIdentifier: UTType.png.identifier)
          onMediaPasted([provider])
        }
      },
      onGenmojiDetected: onGenmojiDetected,
      onTextChanged: nil,
      onAttributedTextAndCursorChanged: { attributed, cursor in
        // The real caret, so @ mention suggestions follow the mention being typed.
        onTextChanged(NSAttributedString(attributed), cursor)
      },
        onLinkCreationRequested: onLinkCreationRequested,
        onTrackingLinkStripped: onTrackingLinkStripped
    )
    .frame(minHeight: effectiveHeight, alignment: .topLeading)
    #else
    EnhancedRichTextEditor(
      attributedText: $attributedText,
      linkFacets: $linkFacets,
      pendingSelectionRange: $pendingSelectionRange,
      placeholder: placeholder,
      onMediaPasted: onMediaPasted,
      onTextChanged: onTextChanged,
      onLinkCreationRequested: onLinkCreationRequested,
        onTrackingLinkStripped: onTrackingLinkStripped,
      focusOnAppear: focusOnAppear,
      focusActivationID: focusActivationID,
      onPhotosAction: onPhotosAction,
      onVideoAction: onVideoAction,
      onAudioAction: onAudioAction,
      onGifAction: onGifAction,
      onLabelsAction: onLabelsAction,
      onThreadgateAction: onThreadgateAction,
      onLanguageAction: onLanguageAction,
      onThreadAction: onThreadAction,
      onLinkAction: onLinkAction,
      allowTenor: allowTenor,
        textOnly: textOnly,
      onTextViewCreated: { tv in
        onTextViewCreated?(tv)
      },
      onHeightChange: { newHeight in
        let next = max(newHeight, 1)
        if abs(next - measuredTextHeight) > 1 {
          DispatchQueue.main.async {
            if abs(next - measuredTextHeight) > 1 {
              measuredTextHeight = next
            }
          }
        }
      },
      minHeight: minEditorHeight
    )
    .frame(minHeight: effectiveHeight, alignment: .topLeading)
    #endif
  }

  #if os(macOS)
  private static func pngData(from image: NSImage) -> Data? {
    guard let tiffData = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiffData) else {
      return nil
    }
    return rep.representation(using: .png, properties: [:])
  }
  #endif
}
