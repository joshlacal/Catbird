import Petrel
import SwiftUI

/// A starter pack in a list: who made it, what it is for and how many people are in it.
struct StarterPackRowView: View {
  let pack: AppBskyGraphDefs.StarterPackViewBasic
  /// False inside a form row or a card, which bring their own margins.
  var hasMargins = true
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let starterPack = pack.record.decoded(AppBskyGraphStarterpack.self)
    HStack(spacing: Space.md) {
      CollectionSummary(
        name: name(of: starterPack),
        description: starterPack?.description,
        count: pack.listItemCount.map { .profiles($0) }
      ) {
        // The creator's avatar, honoring moderation labels
        AsyncProfileImage(
          url: URL(string: pack.creator.avatar?.uriString() ?? ""),
          displayName: pack.creator.displayName,
          handle: pack.creator.handle.description,
          size: AvatarSize.lg,
          did: pack.creator.did.didString(),
          labels: pack.creator.labels
        )
      } byline: {
        Text(
          "by @\(pack.creator.handle.description)",
          comment: "Starter pack creator attribution in search results — variable is the creator's handle"
        )
      }

      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
    }
    .padding(.vertical, hasMargins ? Space.md : Space.xs)
    .padding(.horizontal, hasMargins ? Space.screenMargin : 0)
  }

  private func name(of starterPack: AppBskyGraphStarterpack?) -> Text {
    if let starterPack {
      Text(starterPack.name)
    } else {
      Text("Starter Pack", comment: "Fallback title for a starter pack row in search results")
    }
  }
}
