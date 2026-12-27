import BluemojiKit
import Petrel
import SwiftUI

/// Keep the quote card's plain text and tap action. Only verified custom glyphs
/// replace the corresponding aliases in a public, visible quote.
struct FeedBluemojiQuoteText: View {
  let post: AppBskyFeedPost
  let media: ModerationUI
  let visibility: PostVisibilityContext?
  @Environment(\.adultContentEnabled) private var allowAdult

  var body: some View {
    Group {
      if media.allowsInlineBluemoji(in: visibility), let facets = post.facets,
        !BluemojiFacet.claims(in: facets).isEmpty
      {
        QuotedGlyphs(text: post.text, facets: facets, allowAdult: allowAdult)
          .id(post.text)
          .id(facets)
          .id(allowAdult)
      } else {
        Text(verbatim: post.text)
      }
    }
    .appFont(AppTextRole.body)
    .foregroundStyle(.primary)
    .fixedSize(horizontal: false, vertical: true)
  }
}

private struct QuotedGlyphs: View {
  let text: String
  let facets: [AppBskyRichtextFacet]
  let allowAdult: Bool
  @Environment(AppState.self) private var appState
  @Environment(\.bluemojiRendererOverride) private var rendererOverride
  @Environment(\.invalidateFeedRowHeight) private var invalidateHeight
  @State private var rendered: AttributedString?

  var body: some View {
    Text(rendered ?? AttributedString(text))
      .task {
        guard rendered == nil, !Task.isCancelled else { return }
        let renderer = rendererOverride ?? appState.bluemojiRenderer
        let plain = AttributedString(text)
        let result = await renderer.enrich(plain, text: text, facets: facets, allowAdult: allowAdult)
        guard !Task.isCancelled, result != plain else { return }
        rendered = result
        invalidateHeight?()
      }
  }
}
