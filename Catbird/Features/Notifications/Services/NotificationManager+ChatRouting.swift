import CatbirdMLSCore
import Foundation

// MARK: - Chat & MLS Notification Deep-Link Routing

extension NotificationManager {
  /// Builds the `SceneRouteRequest` for an MLS conversation notification tap, enforcing
  /// active-account ownership and canonical conversation ID validation across iOS and macOS.
  nonisolated static func mlsNotificationRouteRequest(
    resolvedConversationID: String?,
    fallbackConversationID: String,
    accountDID: String,
    activeAccountDID: String?,
    preferredSceneID: UUID? = nil
  ) -> SceneRouteRequest? {
    guard activeAccountDID == accountDID else { return nil }
    let canonicalConvoID: String
    if let resolvedConversationID {
      canonicalConvoID = resolvedConversationID
    } else if MLSConversationIdentityBoundary.isCanonicalStableID(fallbackConversationID) {
      canonicalConvoID = fallbackConversationID
    } else {
      return nil
    }
    return SceneRouteRequest(
      accountDID: accountDID,
      command: .navigate(
        .mlsConversation(canonicalConvoID),
        tabIndex: AppNavigationManager.chatTabIndex
      ),
      preferredSceneID: preferredSceneID
    )
  }

  /// Builds the `SceneRouteRequest` for a Bluesky DM notification tap, enforcing
  /// active-account ownership across iOS and macOS.
  nonisolated static func chatNotificationRouteRequest(
    conversationID: String,
    accountDID: String,
    activeAccountDID: String?,
    preferredSceneID: UUID? = nil
  ) -> SceneRouteRequest? {
    guard activeAccountDID == accountDID, !conversationID.isEmpty else { return nil }
    return SceneRouteRequest(
      accountDID: accountDID,
      command: .navigate(
        .conversation(conversationID),
        tabIndex: AppNavigationManager.chatTabIndex
      ),
      preferredSceneID: preferredSceneID
    )
  }
}
