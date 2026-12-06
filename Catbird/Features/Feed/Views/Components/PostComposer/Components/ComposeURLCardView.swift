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
  let onRemove: () -> Void
  let willBeUsedAsEmbed: Bool
  var onRemoveURLFromText: (() -> Void)?
  var urlPresentInText: Bool = true

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      cardPreview

      if let removeURLAction = onRemoveURLFromText, willBeUsedAsEmbed, urlPresentInText {
        CatbirdChip(
          title: Text("Hide URL in text"),
          systemImage: "text.badge.minus",
          size: .sm,
          action: removeURLAction
        )
        .accessibilityHint("Removes the link text from your post while keeping this preview card")
      }

      if !willBeUsedAsEmbed {
        Text("Link previews aren’t posted with photos, videos or GIFs.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
    }
  }

  private var cardPreview: some View {
    let external = card.toViewExternal()

    return ZStack(alignment: .topTrailing) {
      ExternalEmbedView(
        external: external,
        shouldBlur: false,
        postID: card.id
      )
      .allowsHitTesting(false)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Link preview")
      .opacity(willBeUsedAsEmbed ? 1 : 0.5)

      CatbirdIconButton(
        systemImage: "xmark",
        label: "Remove Link Preview",
        kind: .glass,
        size: .sm,
        action: onRemove
      )
      .padding(Space.sm)
    }
  }
}
