import SwiftUI

/// Older entry point for Diagnostics. Troubleshooting lives in Advanced, so this shows that page.
struct DiagnosticsSettingsView: View {
  var body: some View {
    ChatTroubleshootingSettingsView()
  }
}

#if DEBUG
#Preview("DiagnosticsSettingsView") {
  NavigationStack {
    DiagnosticsSettingsView()
  }
  .previewWithAuthenticatedState()
}
#endif
