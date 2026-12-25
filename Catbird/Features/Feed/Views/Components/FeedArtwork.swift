import NukeUI
import Petrel
import SwiftUI

/// A feed's picture, or its first letter when it has none or the picture doesn't load. A feed
/// looks the same wherever it is listed, shared or opened.
struct FeedArtwork: View {
  let feed: AppBskyFeedDefs.GeneratorView
  var size: CGFloat = AvatarSize.lg

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.moderationPolicy) private var moderationPolicy

  /// Grows with the picture, as a list's does.
  private var radius: Radius {
    if size >= AvatarSize.xl { return .lg }
    return size >= AvatarSize.lg ? .md : .sm
  }

  var body: some View {
    picture
      .frame(width: size, height: size)
      .catbirdClip(radius)
      .accessibilityHidden(true)
  }

  @ViewBuilder
  private var picture: some View {
    if moderationPolicy.concealsArtwork(labels: feed.labels, creator: feed.creator) {
      CatbirdAvatarConcealedFill(size: size)
    } else if let url = feed.avatar.flatMap({ URL(string: $0.uriString()) }) {
      LazyImage(
        request: ImageRequestFactory.image(
          url, pointSize: CGSize(width: size, height: size), scale: displayScale)
      ) { state in
        if let image = state.image {
          image
            .resizable()
            .scaledToFill()
            .overlay {
              radius.shape
                .strokeBorder(theme.border(.subtle), lineWidth: 1 / max(displayScale, 1))
            }
        } else if state.error != nil {
          monogram
        } else {
          theme.surface(.elevated)
        }
      }
    } else {
      monogram
    }
  }

  private var monogram: some View {
    CatbirdSymbolTile.monogram(for: feed.displayName, radius: radius)
  }
}
