import SwiftUI

/// Anchors edit controls to the artwork rather than the tile's text or width.
/// Semantic trailing alignment mirrors the corner in right-to-left layouts.
struct FeedRemovalBadgeOverlay: ViewModifier {
  @Environment(\.catbirdTheme) private var theme

  let isEditing: Bool
  let iconSize: CGFloat
  let iconTopInset: CGFloat
  let action: () -> Void

  func body(content: Content) -> some View {
    content.overlay(alignment: .top) {
      if isEditing {
        Color.clear
          .frame(width: iconSize, height: iconSize)
          .allowsHitTesting(false)
          .overlay(alignment: .topTrailing) {
            Button(action: action) {
              // design-lint:ignore:next bespoke_button_chrome -- reason: SpringBoard jiggle-mode corner minus glyph backing circle (DECISIONS.md)
              Image(systemName: "minus.circle.fill")
                .catbirdSymbol(.row, weight: .semibold)
                .foregroundStyle(theme.semantic(.danger))
                .background(theme.onDanger, in: Circle())
                .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove feed")
            // Center the visible circle and its touch target on the corner.
            .alignmentGuide(.top) { $0[VerticalAlignment.center] }
            .alignmentGuide(.trailing) { $0[HorizontalAlignment.center] }
          }
          .padding(.top, iconTopInset)
          .catbirdTransition(.scale.combined(with: .opacity))
      }
    }
    .catbirdAnimation(Motion.instant, value: isEditing)
  }
}
