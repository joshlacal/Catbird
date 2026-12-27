//
//  ComposeURLCardView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 12/18/23.
//

import SwiftUI
import Petrel

// Extension to convert URLCardResponse to ViewExternal
extension URLCardResponse {
  func toViewExternal() -> AppBskyEmbedExternal.ViewExternal {
    // Create a URI from the URL string
    let uri = URI(self.resolvedURL)
    let enhanced = self.externalView?.external
    let enhancedTitle = enhanced?.title ?? ""
    let enhancedDescription = enhanced?.description ?? ""
    let fallbackTitle = self.title.isEmpty ? self.resolvedURL : self.title

    return AppBskyEmbedExternal.ViewExternal(
      uri: uri ?? URI(""),
      title: enhancedTitle.isEmpty ? fallbackTitle : enhancedTitle,
      description: enhancedDescription.isEmpty ? self.description : enhancedDescription,
      thumb: self.image.isEmpty ? enhanced?.thumb : (URI(self.image) ?? enhanced?.thumb),
      createdAt: enhanced?.createdAt,
      updatedAt: enhanced?.updatedAt,
      readingTime: enhanced?.readingTime,
      labels: enhanced?.labels,
      source: enhanced?.source,
      associatedRefs: enhanced?.associatedRefs ?? self.associatedRefs,
      associatedProfiles: enhanced?.associatedProfiles
    )
  }
}

// Replace URLCardView with this adapter for ExternalEmbedView
struct ComposeURLCardView: View {
  @Environment(\.catbirdTheme) private var theme
  let card: URLCardResponse
  let embedURL: String
  let editor: PostComposerViewModel
  @Binding var pendingSelectionRange: NSRange?

  private var willBeUsedAsEmbed: Bool { editor.willBeUsedAsEmbed(for: embedURL) }

  var body: some View {
    let entryID = editor.currentThreadEntry.id
    VStack(alignment: .leading, spacing: Space.sm) {
      if let action = editor.previewTextAction(for: embedURL) {
        let hiding = action == .hide
        CatbirdChip(
          title: hiding ? Text("Hide URL in text") : Text("Add URL to text"),
          systemImage: hiding ? "text.badge.minus" : "text.badge.plus",
          size: .sm,
          action: {
            if let caret = editor.changePreviewText(action, for: embedURL, entryID: entryID) {
              pendingSelectionRange = caret
            }
          }
        )
        .accessibilityIdentifier(hiding ? "composer-hide-link" : "composer-add-link")
        .accessibilityHint(
          hiding
            ? Text("Removes the link text from your post while keeping this preview card")
            : Text("Adds the link address to the end of your post")
        )
      }

      cardPreview

      if !willBeUsedAsEmbed, editor.droppedLinkCardNotice == nil {
        Text("Link previews aren’t posted with photos, videos or GIFs.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
    }
  }

  private var cardPreview: some View {
    let entryID = editor.currentThreadEntry.id
    return ZStack(alignment: .topTrailing) {
      Group {
        if card.isSyncedDraftPlaceholder {
          Label {
            Text(verbatim: embedURL)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
          } icon: {
            Image(systemName: "link")
          }
          .padding(.trailing, ControlHeight.minHitTarget + Space.sm)
          .padding(Space.md)
          .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ExternalEmbedView(external: card.toViewExternal(), shouldBlur: false, postID: card.id)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Link preview")
            .accessibilityValue(Text(verbatim: card.title.isEmpty ? embedURL : card.title))
        }
      }
      .opacity(willBeUsedAsEmbed ? 1 : 0.5)

      CatbirdIconButton(
        systemImage: "xmark",
        label: "Remove Link Preview",
        kind: .glass,
        size: .sm,
        action: {
          guard editor.currentThreadEntry.id == entryID else { return }
          editor.removeURLCard(for: embedURL)
        }
      )
      .padding(Space.sm)
    }
  }
}
