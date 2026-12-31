import SwiftUI

struct NetworkStatusIndicator: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if !appState.networkMonitor.isConnected {
      HStack(spacing: Space.sm) {
        Image(systemName: "wifi.slash")
          .foregroundStyle(theme.onDanger)
          .appFont(AppTextRole.footnote.weight(.semibold))

        Text("No Internet Connection")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(theme.onDanger)

        Spacer()
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.sm)
      .background(theme.semantic(.danger))
      .catbirdTransition(.move(edge: .top).combined(with: .opacity))
    }
  }
}

#if DEBUG
#Preview("NetworkStatusIndicator") {
  NetworkStatusIndicator()
    .previewWithAuthenticatedState()
}
#endif
