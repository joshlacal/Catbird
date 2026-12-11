import SwiftUI

/// Older entry point for Get Help. Help & About is now one page, so this shows it.
struct HelpSettingsView: View {
    var initialFocus: SettingsControlID? = nil

    var body: some View {
        HelpAboutSettingsView(initialFocus: initialFocus)
    }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    NavigationStack {
      HelpSettingsView()
    }
  }
}
#endif
