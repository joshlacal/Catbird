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
      // Each store is reloaded with its own account, never another account's.
      let owner = appState.workspaceStore.channelContext(for: conversationId) != nil ? appState : effectiveState
      await owner.workspaceStore.refreshIfPermitted(appState: owner)
      workspaceChannelContext =
        appState.workspaceStore.channelContext(for: conversationId)
        ?? effectiveState.workspaceStore.channelContext(for: conversationId)
    }
  }
}
