import CatbirdMLSCore
import Foundation

extension MLSConversationDetailController {
  /// A channel joined a moment ago still reads as unverified, because the check ran before this device was
  /// in it. Reloads workspaces a few times so the warning clears without reopening the channel.
  func recheckUnverifiedChannelBinding(appState: AppState) async {
    let expectedUserDID = appState.userDID
    for _ in 0..<3 {
      guard let context = workspaceChannelContext,
        case .unverifiedWorkspaceBinding = context.channel.bindingStatus
      else { return }
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled, appState.userDID == expectedUserDID else { return }
      let effectiveState = appState.effectiveMLSAppState
      let owningStore =
        appState.workspaceStore.channelContext(for: conversationId) != nil
        ? appState.workspaceStore
        : effectiveState.workspaceStore
      await owningStore.refreshIfPermitted(appState: appState)
      workspaceChannelContext =
        appState.workspaceStore.channelContext(for: conversationId)
        ?? effectiveState.workspaceStore.channelContext(for: conversationId)
    }
  }
}
