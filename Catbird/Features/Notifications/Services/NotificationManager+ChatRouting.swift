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

  /// Builds the `SceneRouteRequest` for a content-free Circle activity notification tap,
  /// opening the Notifications tab (index 2) without reading any push payload content.
  nonisolated static func circleActivityNotificationRouteRequest(
    accountDID: String,
    activeAccountDID: String?,
    preferredSceneID: UUID? = nil
  ) -> SceneRouteRequest? {
    guard !accountDID.isEmpty, activeAccountDID == accountDID else { return nil }
    return SceneRouteRequest(
      accountDID: accountDID,
      command: .showTab(2, resetPath: false),
      preferredSceneID: preferredSceneID
    )
  }

  /// Refreshes the active account's Circle notifications and routes to the Notifications
  /// tab without inspecting, rendering, or storing any private content from `userInfo`.
  @MainActor
  func handleCircleActivityNotificationTap(
    userInfo: [AnyHashable: Any],
    completionHandler: @escaping () -> Void
  ) {
    guard let accountDID = notificationAccountDID, !accountDID.isEmpty else {
      completionHandler()
      return
    }
    let preferredSceneID = SceneRouteCoordinator.shared.preferredSceneIDForExternalEvent()
    Task { @MainActor in
      defer { completionHandler() }
      guard case .authenticated(let state) = AppStateManager.shared.lifecycle,
        let request = Self.circleActivityNotificationRouteRequest(
          accountDID: accountDID,
          activeAccountDID: state.userDID,
          preferredSceneID: preferredSceneID
        )
      else {
        return
      }
      SceneRouteCoordinator.shared.submit(request)
      await self.handlePush(userInfo)
    }
  }
}
