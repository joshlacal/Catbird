#if os(macOS)
  import CatbirdMLSCore
  import SwiftUI

  // MARK: - macOS Workspace Channel Section

  struct MacOSWorkspaceChannelSection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme

    let conversationId: String
    let context: WorkspaceChannelContext
    let controller: MLSConversationDetailController

    var body: some View {
      Section("Workspace Channel") {
        LabeledContent("Workspace") {
          Text(verbatim: context.workspace.displayName)
            .foregroundStyle(theme.text(.secondary))
        }
        LabeledContent("Channel") {
          Text(verbatim: "#\(context.channel.name)")
            .foregroundStyle(theme.text(.secondary))
        }
        MacOSWorkspaceChannelScalingControls(
          conversationId: conversationId,
          context: context
        )
        if context.permissions.showsMegaphoneBadge {
          Label(
            context.permissions.postPolicy == .adminsOnly
              ? "Admins Only Posting"
              : "Moderators & Admins Posting",
            systemImage: "megaphone.fill"
          )
          .foregroundStyle(theme.text(.secondary))
        }
        if let report = context.driftReport, report.hasActionableDrift, context.canViewerReconcileDrift {
          Button {
            Task { await controller.reconcileWorkspaceDrift(appState: appState) }
          } label: {
            Text(controller.isReconcilingWorkspaceDrift ? "Reconciling…" : "Reconcile Member Roster")
          }
          .buttonStyle(.catbird(.primary, size: .sm))
          .disabled(controller.isReconcilingWorkspaceDrift)
        }
      }
    }
  }

  private struct MacOSWorkspaceChannelScalingControls: View {
    @Environment(AppState.self) private var appState
    let conversationId: String
    let context: WorkspaceChannelContext
    @State private var memberDrawerTarget: WorkspaceChannelMemberDrawerTarget?

    private var owningStore: WorkspaceStore {
      appState.workspaceStore.channelContext(for: conversationId) != nil
        ? appState.workspaceStore
        : appState.effectiveMLSAppState.workspaceStore
    }

    private var activeEraState: ChannelEraStateDto? {
      owningStore.channelEraStateByConversationID[context.channel.conversationId] ?? context.eraState
    }

    var body: some View {
      if let outageState = owningStore.channelAuthOutageByConversationID[context.channel.conversationId]
        ?? context.authOutageState
      {
        WorkspaceChannelOutageNotice(outageState: outageState)
      }
      if let progress = owningStore.channelVerificationByConversationID[context.channel.conversationId]
        ?? context.verificationProgress
      {
        LabeledContent("Verification") {
          WorkspaceChannelVerificationBadge(progress: progress)
        }
      }
      LabeledContent("History") {
        WorkspaceChannelHistoryBadge(visibility: owningStore.effectiveHistoryVisibility(for: context.channel))
      }
      if let eraState = activeEraState {
        LabeledContent("Archive Era") {
          CatbirdBadge(
            Text("Era \(eraState.eraId)", comment: "Partridge v2 era label in macOS channel inspector."),
            systemImage: "archivebox",
            tone: eraState.eraArchiveUnavailable ? .warning : .neutral
          )
        }
      }
      if let scrollback =
        (owningStore.channelScrollbackStateByConversationID[context.channel.conversationId]
        ?? context.scrollbackState)?.presentation
      {
        LabeledContent("Scrollback") {
          WorkspaceChannelScrollbackSourceBadge(presentation: scrollback)
        }
      }
      WorkspaceChannelNotificationPicker(
        channelName: context.channel.name,
        memberCount: UInt32(clamping: context.workspace.memberCount),
        selection: owningStore.effectiveNotificationMode(
          for: context.channel.conversationId,
          memberCount: UInt32(clamping: context.workspace.memberCount)
        ),
        onSelect: { nextMode in
          Task {
            _ = await owningStore.setChannelNotificationMode(
              appState: appState,
              conversationId: context.channel.conversationId,
              mode: nextMode
            )
          }
        }
      )
      Button {
        memberDrawerTarget = WorkspaceChannelMemberDrawerTarget(
          workspace: context.workspace,
          channel: context.channel
        )
      } label: {
        Label("Browse Channel Members…", systemImage: "person.2")
      }
      .accessibilityIdentifier("macInspector.channelMemberDrawer")
      .sheet(item: $memberDrawerTarget) { target in
        WorkspaceChannelMemberDrawerView(
          store: owningStore,
          workspace: target.workspace,
          channel: target.channel
        )
        .environment(appState)
        .frame(minWidth: 420, minHeight: 500)
      }
    }
  }
#endif
