import SwiftUI
import Petrel
import OSLog

struct BlockedConversationFooter: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  let convoId: String
  let isGroup: Bool
  let blockState: BlueskyConversationBlockState
  var onUnblocked: (() -> Void)?
  var onLeft: (() -> Void)?

  @State private var isProcessing = false
  @State private var errorMessage: String?
  @State private var showingListBlockDialog = false
  @State private var showingLeaveAlert = false

  private var statusText: LocalizedStringKey {
    switch blockState {
    case .directBlock:
      if isGroup {
        return "You have blocked the creator of this group. You can’t send messages."
      } else {
        return "You have blocked this user. You can’t send messages to each other."
      }
    case .listBlock(_, _, _, let list):
      if isGroup {
        return "You have blocked the creator of this group via the list “\(list.name)”. You can’t send messages."
      } else {
        return "You have blocked this user via the list “\(list.name)”. You can’t send messages to each other."
      }
    case .blockedBy:
      return "You have been blocked by this user. You can’t send messages to each other."
    case .none:
      return ""
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      CatbirdHairline(extent: .fullWidth)

      VStack(spacing: Space.md) {
        if let errorMessage {
          CatbirdNotice(tone: .error, message: Text(errorMessage))
        }

        HStack(spacing: Space.sm) {
          Image(systemName: "person.crop.circle.badge.xmark")
            .catbirdSymbol(.row)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHidden(true)

          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(statusText)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
            Text("Message history is readable.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.tertiary))
          }

          Spacer(minLength: 0)
        }

        HStack(spacing: Space.md) {
          switch blockState {
          case .directBlock(let did, _, _):
            Button {
              unblockDirectly(did: did)
            } label: {
              Text("Unblock")
            }
            .buttonStyle(.catbird(.primary, isLoading: isProcessing))
            .disabled(isProcessing)

          case .listBlock:
            Button {
              showingListBlockDialog = true
            } label: {
              Text("Unblock")
            }
            .buttonStyle(.catbird(.primary))
            .disabled(isProcessing)

          case .blockedBy, .none:
            EmptyView()
          }

          Button(role: .destructive) {
            showingLeaveAlert = true
          } label: {
            Group {
              if isGroup {
                Text("Leave Group")
              } else {
                Text("Leave Chat")
              }
            }
          }
          .buttonStyle(.catbird(.destructive))
          .disabled(isProcessing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
    }
    .background(theme.surface(.elevated))
    .alert("User Blocked by List", isPresented: $showingListBlockDialog) {
      if case .listBlock(_, _, _, let list) = blockState {
        Button("View List") {
          sceneContext.navigationManager.navigate(to: .list(list.uri), in: 4)
        }
        Button("Cancel", role: .cancel) { }
      }
    } message: {
      if case .listBlock(_, let handle, _, let list) = blockState {
        Text(
          "@\(handle) is blocked because you subscribe to the list \"\(list.name)\". You can view the list to adjust your moderation settings.",
          comment: "Alert message explaining list-based block (%1$@ = user handle without @, %2$@ = moderation list name)"
        )
      }
    }
    .alert("Leave Chat", isPresented: $showingLeaveAlert) {
      Button("Cancel", role: .cancel) { }
      Button("Leave", role: .destructive) {
        leaveChat()
      }
    } message: {
      Text("Are you sure you want to leave this conversation? You will no longer receive messages from this conversation.")
    }
  }

  private func unblockDirectly(did: String) {
    Task {
      isProcessing = true
      errorMessage = nil
      do {
        _ = try await appState.graphManager.unblock(did: did)
        isProcessing = false
        onUnblocked?()
      } catch {
        isProcessing = false
        errorMessage = UserFacingError.message(
          for: error,
          action: String(localized: "unblock this account", comment: "Action phrase when unblocking an account fails")
        )
      }
    }
  }

  private func leaveChat() {
    Task {
      isProcessing = true
      errorMessage = nil
      let result = await appState.chatManager.leaveConversation(convoId: convoId)
      isProcessing = false
      if result == .success {
        onLeft?()
      } else {
        errorMessage =
          appState.chatManager.errorState.flatMap {
            UserFacingError.message(
              for: $0,
              action: String(
                localized: "leave this conversation", comment: "Action phrase when leaving a conversation fails")
            )
          }
          ?? String(
            localized: "Couldn’t leave this conversation. Please try again.",
            comment: "Error message when leaving a conversation fails"
          )
        appState.chatManager.errorState = nil
      }
    }
  }
}
