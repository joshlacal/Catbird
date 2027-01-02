import Foundation

extension MLSConversationDetailController {
  /// Consumes a pending cross-inbox message jump only after the first transcript page has
  /// finished loading for the current scene and account. Leaves the jump pending otherwise.
  func consumePendingMessageJumpIfNeeded(
    sceneContext: SceneNavigationContext,
    currentUserDID: String,
    store: ChatMessageJumpTargetStore = .shared
  ) -> ChatPendingMessageJump? {
    guard
      !sceneContext.isInvalidated,
      sceneContext.accountDID == currentUserDID,
      let dataSource,
      dataSource.currentUserDID == currentUserDID,
      dataSource.hasCompletedInitialLoad
    else {
      return nil
    }
    let scope = ChatMessageJumpScope(
      sceneID: sceneContext.sceneID,
      accountDID: currentUserDID,
      transport: .mls,
      conversationID: conversationId
    )
    return store.consumePendingJump(for: scope)
  }
}
