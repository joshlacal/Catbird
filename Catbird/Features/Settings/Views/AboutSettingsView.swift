import SwiftUI

/// Older entry point for the About page. Help & About is now one page, so this shows it.
struct AboutSettingsView: View {
  let initialFocus: SettingsControlID?
  let supportStore: SupportTipStore

  @MainActor init(initialFocus: SettingsControlID? = nil, supportStore: SupportTipStore? = nil) {
    self.initialFocus = initialFocus
    self.supportStore = supportStore ?? .shared
  }

  var body: some View {
    HelpAboutSettingsView(initialFocus: initialFocus)
  }
}

#if DEBUG
  #Preview {
    AsyncPreviewContent { _ in
      NavigationStack {
        AboutSettingsView()
      }
    }
  }
#endif
