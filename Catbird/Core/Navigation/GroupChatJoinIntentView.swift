import OSLog
import Petrel
import SwiftUI

/// Opened by an invite link to a Bluesky group chat.
struct GroupChatJoinIntentView: View {
  /// Where the reader stands with the group.
  enum Standing: Equatable {
    case invited
    case requested
    /// The server may leave out which conversation belongs to the group.
    case joined(conversationID: String?)
  }

  let code: String

  @Environment(AppState.self) var appState
  @Environment(SceneNavigationContext.self) var sceneNavigation
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @State var preview: ChatBskyGroupDefs.JoinLinkPreviewView?
  @State var standing = Standing.invited
  @State var isDisabled = false
  @State var isInvalid = false
  @State var isLoading = true
  @State var isJoining = false
  @State var errorMessage: String?

  let logger = Logger(subsystem: "blue.catbird", category: "ExternalURLIntentViews")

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
}
