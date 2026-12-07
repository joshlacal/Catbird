import SwiftUI

/// Floating Liquid Glass notice pill for Ask Catbird: tone icon, footnote copy,
/// optional trailing dismiss button, and optional inline recovery/undo actions.
/// Mirrors `UnifiedChatView`'s floating glass status pills and falls back to opaque
/// themed chrome under Reduce Transparency or True Black via `.catbirdGlass`.
struct AskCatbirdNoticeCard<Trailing: View, Actions: View>: View {
  @Environment(\.catbirdTheme) private var theme
  let tone: CatbirdNoticeTone
  let systemImage: String
  let message: Text
  @ViewBuilder var trailing: () -> Trailing
  @ViewBuilder var actions: () -> Actions

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.sm) {
        Image(systemName: systemImage)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(tone.color)
          .accessibilityHidden(true)
        message
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.primary))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
        trailing()
      }
      actions()
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdGlass(.regular, in: Radius.lg.shape)
    .accessibilityElement(children: .contain)
  }
}
