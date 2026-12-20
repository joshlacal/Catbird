#if os(macOS)
import CatbirdMLSCore
import Petrel
import SwiftUI

// MARK: - macOS Chat Detail Router

/// Routes the selected conversation to the appropriate detail view (Bluesky DM or MLS).
/// Wraps content in a NavigationStack for navigation destinations.
struct MacOSChatDetailRouter: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  let coordinator: UnifiedChatCoordinator
  let selectedConvoId: String?
  @Binding var selectedTab: Int
  @Binding var pendingInspectorConvoId: String?

    private var chatNavigationPath: Binding<CatbirdNavigationPath> {
    sceneContext.navigationManager.pathBinding(for: 4)
  }

  var body: some View {
    NavigationStack(path: chatNavigationPath) {
      detailContent
          .modifier(
            CatbirdRouteDestinationModifier(
            appState: appState,
              path: chatNavigationPath,
            selectedTab: $selectedTab
          )
          )
    }
  }

  @ViewBuilder
  private var detailContent: some View {
    if let convoId = selectedConvoId,
       let item = coordinator.conversations.first(where: { $0.id == convoId }) {
      switch item {
      case .bluesky:
        MacOSBlueskyConversationView(convoId: convoId)
          .id(convoId)
      case .mls:
        if MLSConversationIdentityBoundary.isCanonicalStableID(convoId) {
          MacOSMLSConversationView(
            conversationId: convoId,
            pendingInspectorConvoId: $pendingInspectorConvoId
          )
          .id(convoId)
        } else {
          ContentUnavailableView("Conversation unavailable", systemImage: "lock.slash")
        }
      }
    } else if let convoId = selectedConvoId {
      if UnifiedConversation.idLooksLikeMLSConversation(convoId) {
        if MLSConversationIdentityBoundary.isCanonicalStableID(convoId) {
          MacOSMLSConversationView(
            conversationId: convoId,
            pendingInspectorConvoId: $pendingInspectorConvoId
          )
          .id(convoId)
        } else {
          ContentUnavailableView("Conversation unavailable", systemImage: "lock.slash")
        }
      } else {
        MacOSBlueskyConversationView(convoId: convoId)
          .id(convoId)
      }
    } else {
      EmptyConversationView()
    }
  }
}
#endif
