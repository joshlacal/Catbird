import SwiftUI

/// Older entry point for Diagnostics. Troubleshooting lives in Advanced, so this shows that page.
struct DiagnosticsSettingsView: View {
  var body: some View {
    ChatTroubleshootingSettingsView()
  }
}

#Preview("DiagnosticsSettingsView") {
  NavigationStack {
    DiagnosticsSettingsView()
  }
  .previewWithAuthenticatedState()
}
