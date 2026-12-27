import SwiftUI

struct NetworkStatusIndicator: View {
    @Environment(AppState.self) private var appState
    
    var body: some View {
        if !appState.networkMonitor.isConnected {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash")
                    .foregroundColor(.white)
                    .appFont(size: 14)
                
                Text("No Internet Connection")
                    .appFont(size: 14)
                    .foregroundColor(.white)
                
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.red)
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
