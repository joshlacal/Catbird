import OSLog
import Petrel
import SwiftUI

extension GroupChatJoinIntentView {
  func loadPreview() async {
    weak var operationScene = sceneNavigation
    guard isCurrentScene(operationScene) else { return }
    isLoading = true
    errorMessage = nil
    isInvalid = false
    isDisabled = false
    preview = nil

    guard let client = appState.atProtoClient else {
      errorMessage = String(
        localized: "Sign in to open this invite.",
        comment: "Error shown when opening a group invite while signed out."
      )
      isLoading = false
      return
    }

    do {
      let (statusCode, output) = try await client.chat.bsky.group.getJoinLinkPreviews(input: .init(codes: [code]))
      guard isCurrentScene(operationScene) else { return }
      if (200...299).contains(statusCode) {
        show(output?.joinLinkPreviews.first)
      } else {
        logger.error("getJoinLinkPreviews failed with HTTP \(statusCode, privacy: .public)")
        errorMessage = unloadableInviteMessage
      }
    } catch {
      guard isCurrentScene(operationScene) else { return }
      logger.error("getJoinLinkPreviews failed: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "load this invite", comment: "Action phrase for loading a group chat invite.")
      )
    }
    isLoading = false
  }

  func joinGroup() async {
    weak var operationScene = sceneNavigation
    guard isCurrentScene(operationScene) else { return }
    guard let client = appState.atProtoClient else {
      errorMessage = String(
        localized: "Sign in to join this group.",
        comment: "Error shown when attempting to join a group while signed out."
      )
      return
    }
    isJoining = true
    errorMessage = nil
    defer {
      if isCurrentScene(operationScene) {
        isJoining = false
      }
    }

    do {
      let (statusCode, output) = try await client.chat.bsky.group.requestJoin(input: .init(code: code))
      guard isCurrentScene(operationScene) else { return }
      switch output?.status {
      case "joined" where (200...299).contains(statusCode):
        standing = .joined(conversationID: output?.convo?.id)
      case "pending" where (200...299).contains(statusCode):
        standing = .requested
      default:
        let status = output?.status ?? "none"
        logger.error("requestJoin failed with HTTP \(statusCode, privacy: .public), status \(status, privacy: .public)")
        errorMessage = String(
          localized: "Couldn’t join this group. Try again.",
          comment: "Error shown when joining a group chat fails."
        )
      }
    } catch {
      guard isCurrentScene(operationScene) else { return }
      logger.error("requestJoin failed: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "join this group", comment: "Action phrase for joining a group chat.")
      )
    }
  }

  func isCurrentScene(_ context: SceneNavigationContext?) -> Bool {
    guard let context else { return false }
    return context === sceneNavigation
      && !context.isInvalidated
      && context.accountDID == appState.userDID
      && appState.isAuthenticated
      && !Task.isCancelled
  }

  private func show(_ answer: ChatBskyGroupGetJoinLinkPreviews.OutputJoinLinkPreviewsUnion?) {
    switch answer {
    case .chatBskyGroupDefsJoinLinkPreviewView(let view):
      preview = view
      standing = Self.standing(in: view)
    case .chatBskyGroupDefsDisabledJoinLinkPreviewView:
      isDisabled = true
    case .chatBskyGroupDefsInvalidJoinLinkPreviewView, nil:
      isInvalid = true
    case .unexpected:
      logger.error("getJoinLinkPreviews returned an unrecognized preview type")
      errorMessage = unloadableInviteMessage
    }
  }

  /// The server names the conversation to members only.
  private static func standing(in preview: ChatBskyGroupDefs.JoinLinkPreviewView) -> Standing {
    if let conversation = preview.convo { return .joined(conversationID: conversation.id) }
    return preview.viewer?.requestedAt == nil ? .invited : .requested
  }

  private var unloadableInviteMessage: String {
    String(
      localized: "This invite couldn’t be loaded. It may have expired.",
      comment: "Error shown when a group invite link fails to load."
    )
  }
}
