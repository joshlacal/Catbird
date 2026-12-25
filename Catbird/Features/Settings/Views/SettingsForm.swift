import SwiftUI

/// A form on the page color of the app's theme. Left alone, a form is black or gray in Dim, beside
/// screens in Dim's slate.
struct SettingsForm<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    Form { content }.settingsPageBackground()
  }
}

/// The same page behind a list of grouped rows.
struct SettingsList<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    List { content }.settingsPageBackground()
  }
}

extension View {
  /// For a grouped list that cannot be a `SettingsList`, such as one built from a collection.
  func settingsPageBackground() -> some View { modifier(SettingsPageBackground()) }
}

/// On iPhone and iPad only. Rows stay the system's, so they still light up when pressed.
private struct SettingsPageBackground: ViewModifier {
  @Environment(\.catbirdTheme) private var theme

  func body(content: Content) -> some View {
    #if os(iOS)
      content.scrollContentBackground(.hidden).background(theme.surface(.grouped))
    #else
      content
    #endif
  }
}
