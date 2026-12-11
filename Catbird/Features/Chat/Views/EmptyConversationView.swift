import SwiftUI

// MARK: - Empty Conversation View

struct EmptyConversationView: View {
  @Environment(AppState.self) private var appState
  
  var body: some View {
    CatbirdEmptyState(
      "Pick a Conversation",
      message: "Choose one from the list and it will open here."
    )
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
  }
}

#if DEBUG
#Preview("EmptyConversationView") {
  EmptyConversationView()
    .previewWithAuthenticatedState()
}
#endif
