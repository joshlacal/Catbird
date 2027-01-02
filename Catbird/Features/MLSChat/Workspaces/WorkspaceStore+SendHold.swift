import CatbirdMLSCore
import CatbirdShared
import Foundation

/// Why a message to a workspace channel was not sent.
enum ChannelSendHold: Error, Equatable {
  /// Someone who left or was removed from the workspace can still read the channel.
  case departedMemberPresent
  /// The workspace's member list could not be checked recently enough.
  case membershipUnchecked

  var message: String {
    switch self {
    case .departedMemberPresent:
      return String(
        localized:
          "Not sent. Someone who is no longer in this workspace can still read this channel. Try again after an admin or moderator’s app removes them.",
        comment: "Failed message reason while a departed workspace member is still in an encrypted channel."
      )
    case .membershipUnchecked:
      return String(
        localized: "Not sent. Catbird couldn’t check who is still in this workspace. Try again in a moment.",
        comment: "Failed message reason when the workspace member list can't be checked before sending to a channel."
      )
    }
  }
}

/// How long one membership check counts for.
enum ChannelMembershipCheckAge {
  /// A clean check this recent is used as is, so a burst of messages makes one request.
  static let reusable: TimeInterval = 30
  /// While the workspace host can't be reached, a clean check this recent still allows sending.
  /// It matches the grace period that the outage banner promises.
  static let outageGrace: TimeInterval = 15 * 60
}

/// Keeps new messages away from people who have left the workspace.
///
/// The delivery service does not know workspace membership, so a removed member can read new
/// channel messages until they are also removed from the encrypted group.
extension WorkspaceStore {
  /// Throws `ChannelSendHold` when a message to this conversation must not be sent yet.
  /// Conversations that are not workspace channels always pass.
  func requireNoDepartedMembers(appState: AppState, conversationID: String, now: Date = Date()) async throws {
    if channelContext(for: conversationID) == nil {
      // Siri and the share sheet can send before workspaces have loaded.
      let isKnown = settings.isKnownWorkspaceChannel(conversationID, for: appState.userDID)
      let neverLoaded = !settings.hasLoadedWorkspaceChannels(for: appState.userDID)
      if lastDiscoveredAt == nil, isKnown || neverLoaded { await refreshIfPermitted(appState: appState) }
      guard settings.isKnownWorkspaceChannel(conversationID, for: appState.userDID) else { return }
    }
    guard let context = channelContext(for: conversationID) else {
      // A channel whose workspace is gone or can't be loaded has no member list to check.
      throw ChannelSendHold.membershipUnchecked
    }

    let age = cleanMembershipCheckByConversationID[conversationID].map { now.timeIntervalSince($0) } ?? .infinity
    let knownDeparted = context.driftReport?.membersToRemove.isEmpty == false
    if !knownDeparted, age < ChannelMembershipCheckAge.reusable { return }

    guard let departed = try await departedMembersAfterRemoval(appState: appState, context: context) else {
      if knownDeparted { throw ChannelSendHold.departedMemberPresent }
      if age < ChannelMembershipCheckAge.outageGrace { return }
      throw ChannelSendHold.membershipUnchecked
    }
    guard departed.isEmpty else {
      cleanMembershipCheckByConversationID[conversationID] = nil
      throw ChannelSendHold.departedMemberPresent
    }
    cleanMembershipCheckByConversationID[conversationID] = now
  }

  /// People still in the channel who have left the workspace, after this device removes those it
  /// may remove. Nil when the member list can't be read.
  private func departedMembersAfterRemoval(
    appState: AppState,
    context: WorkspaceChannelContext
  ) async throws -> [String]? {
    let (workspace, channel) = (context.workspace, context.channel)
    guard let report = await inspectDrift(appState: appState, workspace: workspace, channel: channel) else {
      return nil
    }
    switch report.bindingStatus {
    case .verified: break
    case .hostUnreachable: return nil
    case .channelUnlinked, .unverifiedWorkspaceBinding:
      // Such a channel also reports nobody to remove, which proves nothing. This is not an outage,
      // so an earlier clean check no longer counts either.
      cleanMembershipCheckByConversationID[channel.conversationId] = nil
      throw ChannelSendHold.membershipUnchecked
    }
    let departed = report.membersToRemove
    let viewerDID = sessionResolution.effectiveMLSActorDID ?? appState.userDID
    guard context.shouldAutoInspectDrift, Self.shouldRemoveAutomatically(departed, viewerDID: viewerDID),
      reconcilingConversationID != channel.conversationId
    else { return departed }
    await reconcileDrift(appState: appState, workspace: workspace, channel: channel, isAutomatic: true)
    let recheck = await inspectDrift(appState: appState, workspace: workspace, channel: channel)
    guard let recheck, recheck.bindingStatus == .verified else { return departed }
    return recheck.membersToRemove
  }

  /// Keeps the saved list of channels complete however a channel was added: loaded, created or joined.
  func rememberWorkspaceChannels() {
    let channels = workspaces.flatMap { $0.channels.map(\.conversationId) }
    guard let boundAccountDID, !channels.isEmpty else { return }
    settings.rememberWorkspaceChannels(channels, for: boundAccountDID)
    ChannelPushNameCache.update(from: workspaces, accountDID: boundAccountDID)
  }
}

extension MLSClientCoordinator {
  /// Sends to a group that may be a workspace channel. It holds messages to a workspace channel
  /// while someone who has left the workspace can still read it.
  @MainActor
  func sendChecked(
    appState: AppState? = nil,
    conversationId: String,
    messageId: String = UUID().uuidString.lowercased(),
    text: String
  ) async throws -> MessageRow {
    let shared = AppStateManager.shared.lifecycle.appState
    // A group account's channels can be held by the personal account that acts for it.
    let accounts = [appState, appState?.effectiveMLSAppState, shared, shared?.effectiveMLSAppState].compactMap { $0 }
    let owner =
      accounts.first { $0.workspaceStore.channelContext(for: conversationId) != nil }
      ?? accounts.first { $0.workspaceStore.settings.isKnownWorkspaceChannel(conversationId, for: $0.userDID) }
      ?? accounts.first
    if let owner {
      try await owner.workspaceStore.requireNoDepartedMembers(appState: owner, conversationID: conversationId)
    }
    return try await sendMessage(conversationId: conversationId, messageId: messageId, text: text)
  }
}
