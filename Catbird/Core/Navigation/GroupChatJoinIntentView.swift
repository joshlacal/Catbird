import OSLog
import Petrel
import SwiftUI

/// Opened by an invite link to a Bluesky group chat.
struct GroupChatJoinIntentView: View {
  /// Where the reader stands with the group.
  private enum Standing: Equatable {
    case invited
    case requested
    /// The server may leave out which conversation belongs to the group.
    case joined(conversationID: String?)
  }

  let code: String

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneNavigation
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @State private var preview: ChatBskyGroupDefs.JoinLinkPreviewView?
  @State private var standing = Standing.invited
  @State private var isDisabled = false
  @State private var isInvalid = false
  @State private var isLoading = true
  @State private var isJoining = false
  @State private var errorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "ExternalURLIntentViews")

  init(code: String) {
    self.code = code
  }

  var body: some View {
    IntentSheet(
      title: Text("Group Invite", comment: "Navigation bar title for a group chat invite sheet."),
      closeTitle: "Close"
    ) {
      if isLoading {
        loadingInvite
      } else if isInvalid {
        invalidInvite
      } else if isDisabled {
        disabledInvite
      } else if let preview {
        GroupInviteCard(preview: preview)
        nextStep(for: preview)
      } else if let errorMessage {
        ErrorStateView(
          message: errorMessage,
          title: String(
            localized: "Couldn’t Load Invite", comment: "Error title when loading a group chat invite fails."),
          style: .overlay,
          retryAction: { Task { await loadPreview() } }
        )
      }
    }
    .task {
      await loadPreview()
    }
  }

  // MARK: - Content

  private var loadingInvite: some View {
    VStack(spacing: Space.md) {
      BirdSpinner(size: AvatarSize.xl, mood: .thinking)
      Text("Loading invite…", comment: "Progress message while loading a group chat invite.")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
    }
    .padding(.vertical, Space.x4l)
  }

  private var invalidInvite: some View {
    ErrorStateView(
      message: String(
        localized: "This invite link isn’t valid. Ask for a new one.",
        comment: "Description when a group chat invite link is invalid."),
      title: String(
        localized: "Invalid Invite Link", comment: "Empty-state title when a group chat invite link is invalid."),
      systemImage: "link.badge.plus",
      style: .overlay,
      allowsSupportReport: false
    )
  }

  private var disabledInvite: some View {
    ErrorStateView(
      message: String(
        localized: "The group’s admin turned off this invite link.",
        comment: "Description when a group chat invite link was disabled by an admin."),
      title: String(
        localized: "Invite Link Disabled",
        comment: "Empty-state title when a group chat invite link was disabled."),
      systemImage: "slash.circle",
      style: .overlay,
      allowsSupportReport: false
    )
  }

  @ViewBuilder
  private func nextStep(for preview: ChatBskyGroupDefs.JoinLinkPreviewView) -> some View {
    switch standing {
    case .invited:
      if let errorMessage {
        CatbirdNotice(tone: .danger, message: Text(errorMessage))
      }
      Button {
        Task { await joinGroup() }
      } label: {
        if preview.requireApproval {
          Text("Request to Join", comment: "Button requesting to join an approval-gated group chat.")
        } else {
          Text("Join Group", comment: "Button to immediately join a group chat.")
        }
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isJoining))
      .disabled(isJoining)

    case .requested:
      CatbirdNotice(
        tone: .info,
        title: Text(
          "Join Request Sent", comment: "Heading shown after requesting to join an approval-gated group chat."),
        message: Text(
          "The group’s admins will review your request.",
          comment: "Subtext explaining that group chat admins will review a join request.")
      )
      Button {
        dismiss()
      } label: {
        Text("Done", comment: "Button dismissing the group invite sheet.")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))

    case .joined(let conversationID):
      CatbirdNotice(tone: .success, message: joinedMessage(knowsConversation: conversationID != nil))
      Button {
        openMessages(at: conversationID)
      } label: {
        if conversationID == nil {
          Text("Open Messages", comment: "Button opening the Messages tab after joining a group chat.")
        } else {
          Text("Open Chat", comment: "Button opening the newly joined group chat.")
        }
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }

  private func joinedMessage(knowsConversation: Bool) -> Text {
    knowsConversation
      ? Text("You’re in the Group", comment: "Confirmation heading after joining a group chat.")
      : Text(
        "You joined the group. Open Messages to find the conversation.",
        comment: "Fallback message when user joined a group chat without an immediate conversation ID.")
  }

  private func openMessages(at conversationID: String?) {
    guard isCurrentScene(sceneNavigation) else { return }
    dismiss()
    let navigation = sceneNavigation.navigationManager
    navigation.updateCurrentTab(AppNavigationManager.chatTabIndex)
    navigation.tabSelection?(AppNavigationManager.chatTabIndex)
    if let conversationID {
      navigation.targetConversationId = conversationID
    }
    navigation.clearPath(for: AppNavigationManager.chatTabIndex)
  }

  // MARK: - Requests

  private func loadPreview() async {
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
        comment: "Error shown when opening a group invite while signed out.")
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
        action: String(localized: "load this invite", comment: "Action phrase for loading a group chat invite."))
    }
    isLoading = false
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

  private func joinGroup() async {
    weak var operationScene = sceneNavigation
    guard isCurrentScene(operationScene) else { return }
    guard let client = appState.atProtoClient else {
      errorMessage = String(
        localized: "Sign in to join this group.",
        comment: "Error shown when attempting to join a group while signed out.")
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
        logger.error(
          "requestJoin failed with HTTP \(statusCode, privacy: .public), status \(output?.status ?? "none", privacy: .public)"
        )
        errorMessage = String(
          localized: "Couldn’t join this group. Try again.", comment: "Error shown when joining a group chat fails.")
      }
    } catch {
      guard isCurrentScene(operationScene) else { return }
      logger.error("requestJoin failed: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "join this group", comment: "Action phrase for joining a group chat."))
    }
  }

  private var unloadableInviteMessage: String {
    String(
      localized: "This invite couldn’t be loaded. It may have expired.",
      comment: "Error shown when a group invite link fails to load.")
  }

  private func isCurrentScene(_ context: SceneNavigationContext?) -> Bool {
    guard let context else { return false }
    return context === sceneNavigation
      && !context.isInvalidated
      && context.accountDID == appState.userDID
      && appState.isAuthenticated
      && !Task.isCancelled
  }
}
