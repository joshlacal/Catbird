#if os(iOS)
  import CatbirdMLSCore
  import SwiftUI

  /// Primary Messages shell hosting Option A's auto-hide 56pt left Workspace Rail on iPhone
  /// and the Rail + Sidebar columns on iPadOS (`isSplitActive`), plus the `"Acting as @group via @member"`
  /// sign-in boundary when `@member` is not signed in on device.
  struct ChatWorkspacesShellView: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme

    @Bindable var session: ChatTabSessionController
    @Bindable var deviceApproval: DeviceApprovalModel
    @Bindable var uiState: ChatListHostUIState
    let onSelectConversation: (String) -> Void
    let onNewMessage: () -> Void
    let onPresentAccountSwitcher: () -> Void

    private var workspaceStore: WorkspaceStore {
      appState.workspaceStore
    }

    private var showsWorkspaceRail: Bool {
      uiState.isSplitActive || workspaceStore.shouldShowRail
    }

    var body: some View {
      Group {
        if case .memberSignInRequired = workspaceStore.sessionResolution {
          WorkspaceMemberSignInPromptView(
            resolution: workspaceStore.sessionResolution,
            onSignInAsMember: onPresentAccountSwitcher,
            onSwitchAccount: onPresentAccountSwitcher
          )
        } else {
          HStack(spacing: 0) {
            if showsWorkspaceRail {
              WorkspaceRailView(
                store: workspaceStore,
                directMessagesUnreadCount: workspaceStore.directMessagesUnread(
                  ofTotal: appState.totalMessagesUnreadCount),
                onSelectDirectMessages: {
                  workspaceStore.selection = .directMessages
                },
                onSelectWorkspace: { groupDID in
                  workspaceStore.selection = .workspace(groupDID)
                },
                onPresentCreateJoinSheet: {
                  uiState.showingWorkspaceCreateJoinSheet = true
                }
              )
              .catbirdTransition(.move(edge: .leading))

              CatbirdHairline(axis: .vertical)
            }

            primaryColumnContent
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
          .catbirdAnimation(Motion.enter, value: showsWorkspaceRail)
        }
      }
      .background(theme.surface(.canvas))
      .sheet(isPresented: $uiState.showingWorkspaceCreateJoinSheet) {
        WorkspaceCreateJoinSheet(store: workspaceStore)
          .environment(appState)
      }
      .sheet(item: $uiState.settingsWorkspace) { target in
        WorkspaceSettingsView(store: workspaceStore, workspace: target.workspace)
          .environment(appState)
      }
    }

    @ViewBuilder
    private var primaryColumnContent: some View {
      switch workspaceStore.selection {
      case .directMessages:
        ChatConversationListView(
          session: session,
          deviceApproval: deviceApproval,
          inboxPrompt: $uiState.inboxPrompt,
          isSplitActive: uiState.isSplitActive,
          onSelectConversation: onSelectConversation,
          onNewMessage: onNewMessage
        )

      case .workspace:
        WorkspaceChannelSidebarView(
          store: workspaceStore,
          selectedConversationID: session.selectedConvoId,
          onSelectChannel: { workspace, channel in
            Task { @MainActor in
              let joined = await workspaceStore.joinChannelIfNeeded(
                appState: appState,
                workspace: workspace,
                channel: channel
              )
              if joined {
                onSelectConversation(channel.conversationId)
              }
            }
          },
          onOpenWorkspaceSettings: { workspace in
            uiState.settingsWorkspace = WorkspaceSettingsTarget(workspace: workspace)
          },
          onEnableActingGroupChannels: { group in
            Task { @MainActor in
              _ = await workspaceStore.enableChannels(appState: appState, for: group)
            }
          }
        )
      }
    }
  }
#endif
