import SwiftUI

/// Slim hairline-bordered bottom bar shown in place of the composer while `Search in Chat` is active.
/// Displays two quiet accent text actions: `Jump to Latest` on the left and `Shared Media & Links` on the right.
struct ChatSearchBottomBar: View {
  @Environment(\.catbirdTheme) private var theme

  let onJumpToLatest: () -> Void
  let onOpenSharedGallery: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)
      HStack(spacing: Space.lg) {
        Button(action: onJumpToLatest) {
          Text("Jump to Latest", comment: "Scrolls conversation transcript to newest message")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chatSearch.jumpToLatest")

        Spacer(minLength: Space.md)

        Button(action: onOpenSharedGallery) {
          Text("Shared Media & Links", comment: "Opens shared media, links, and posts gallery")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chatSearch.sharedGallery")
      }
      .padding(.horizontal, Space.lg)
      .frame(minHeight: ControlHeight.lg)
    }
    .background(theme.surface(.canvas))
  }
}
