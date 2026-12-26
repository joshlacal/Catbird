import SwiftUI

/// The sign on a floating compose button: a pencil, or a page with a dot while an unfinished draft is waiting.
struct ComposeButtonSymbol: View {
  let hasDraft: Bool

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    // The dot is anchored to the symbol's top-right corner so it plays nicely with Liquid Glass.
    ZStack(alignment: .topTrailing) {
      Image(systemName: hasDraft ? "doc.text" : "pencil")
        .resizable()
        .scaledToFit()
        .frame(width: 30, height: 30)

      if hasDraft {
        Circle()
          .fill(theme.accentChrome)
          .frame(width: 10, height: 10)
          .overlay(
            Circle()
              .stroke(theme.onAccent, lineWidth: 1.5)
          )
          // Nudge inward slightly to sit over the symbol's corner
          .offset(x: -1.5, y: 1.5)
          .allowsHitTesting(false)
          // Decorative: the draft state is announced via the button's
          // accessibility label, so the dot itself is hidden from VoiceOver.
          .accessibilityHidden(true)
      }
    }
    .foregroundStyle(theme.onAccent)
    .frame(width: FAB.circleSize, height: FAB.circleSize)
    .modifier(FloatingButtonSurface(part: .label))
    .contentShape(Circle())
  }
}

extension View {
  /// The round, tinted glass of a floating compose button, whose label is a `ComposeButtonSymbol`.
  func floatingButtonGlass() -> some View {
    clipShape(Circle())
      .modifier(FloatingButtonSurface(part: .button))
      .catbirdElevation(.floating)
  }
}

/// Holds a floating compose button as Home does. The system draws no shadow under glass inside a container, so a button
/// without one would look heavier.
struct FloatingButtonContainer<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    if #available(iOS 26.0, macOS 26.0, *) {
      GlassEffectContainer(spacing: Space.xl) { content }
    } else {
      content
    }
  }
}

/// Paints the circle of a floating compose button on one of its two parts. Glass goes around the button and melts into
/// an opening menu. An opaque circle there would stay behind without its symbol, so it goes on the label, which the menu
/// takes along.
private struct FloatingButtonSurface: ViewModifier {
  enum Part { case label, button }
  let part: Part

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  private var paintedPart: Part { reduceTransparency || theme.isTrueBlack ? .label : .button }

  @ViewBuilder
  func body(content: Content) -> some View {
    if part == paintedPart {
      content.catbirdGlass(.regular, in: Circle(), interactive: true, tinted: true)
    } else {
      content
    }
  }
}
