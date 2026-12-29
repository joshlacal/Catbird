//
//  RichEditorContainer.swift
//  Catbird
//

import SwiftUI
#if os(iOS)
import UIKit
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
        textOnly: textOnly,
        onTextViewCreated: { textView in
          onTextViewCreated?(textView)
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
}
