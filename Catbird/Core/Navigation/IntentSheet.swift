import SwiftUI

/// The sheet behind a link from outside the app: one short page, which scrolls when its text is large.
struct IntentSheet<Content: View>: View {
  let title: Text
  let closeTitle: LocalizedStringKey
  @ViewBuilder let content: Content

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.lg) {
          content
        }
        .frame(maxWidth: .infinity)
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle(title)
      .toolbarTitleDisplayMode(.inline)
      .catbirdSheetToolbar(cancelTitle: closeTitle, onCancel: { dismiss() })
    }
    .catbirdSheetChrome(detents: [.medium, .large])
    .modifier(IntentSheetWindowSize())
  }
}

/// A sheet on the Mac has no size of its own.
private struct IntentSheetWindowSize: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 420, idealWidth: 480, minHeight: 340, idealHeight: 420)
    #else
      content
    #endif
  }
}
