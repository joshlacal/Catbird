#if os(iOS)
  import CatbirdMLSCore
  import Observation
  import SwiftUI

  // MARK: - Supporting Views & State

  struct MLSRequestGateResolvedProbe: View {
    let onResolved: () -> Void
    var body: some View {
      Color.clear
        .onAppear(perform: self.onResolved)
    }
  }

  @MainActor
  @Observable
  final class MLSTranscriptOverlayUIState {
    var overlay: MLSConversationDetailController.TranscriptOverlayState = .none
  }

  struct MLSTranscriptOverlayHostView: View {
    let state: MLSTranscriptOverlayUIState
    let onRetry: () -> Void

    var body: some View {
      MLSTranscriptStateOverlayView(state: self.state.overlay, onRetry: self.onRetry)
    }
  }

  @MainActor
  @Observable
  final class MLSActionStatusUIState {
    var status: ChatActionStatus?
  }

  struct MLSActionStatusBannerHostView: View {
    let state: MLSActionStatusUIState
    let onDismiss: () -> Void

    var body: some View {
      if let status = self.state.status {
        ChatActionStatusBanner(status: status, onDismiss: self.onDismiss)
      }
    }
  }

  struct MLSConversationInfoHostSheet: View {
    @Environment(AppState.self) private var appState
    let conversationId: String
    let appStateRef: AppState
    @Bindable var controller: MLSConversationDetailController
    let onSelectMember: (MLSParticipantViewModel) -> Void
    let onAddMembers: () -> Void
    let onStartGroup: (MLSParticipantViewModel) -> Void
    let onReport: (MLSParticipantViewModel) -> Void
    let onBlock: (MLSParticipantViewModel) -> Void
    let onVerifyMember: (MLSParticipantViewModel) -> Void
    let onSearchInChat: (() -> Void)?
    let onOpenSharedGallery: (() -> Void)?
    let onLeave: () -> Void
    let onDone: () -> Void

    @State private var confirmingHistoryBackup = false
    @State private var memberDrawerTarget: WorkspaceChannelMemberDrawerTarget?

    init(
      conversationId: String,
      appState: AppState,
      controller: MLSConversationDetailController,
      onSelectMember: @escaping (MLSParticipantViewModel) -> Void,
      onAddMembers: @escaping () -> Void,
      onStartGroup: @escaping (MLSParticipantViewModel) -> Void,
      onReport: @escaping (MLSParticipantViewModel) -> Void,
      onBlock: @escaping (MLSParticipantViewModel) -> Void,
      onVerifyMember: @escaping (MLSParticipantViewModel) -> Void,
      onSearchInChat: (() -> Void)? = nil,
      onOpenSharedGallery: (() -> Void)? = nil,
      onLeave: @escaping () -> Void,
      onDone: @escaping () -> Void
    ) {
      self.conversationId = conversationId
      self.appStateRef = appState
      self.controller = controller
      self.onSelectMember = onSelectMember
      self.onAddMembers = onAddMembers
      self.onStartGroup = onStartGroup
      self.onReport = onReport
      self.onBlock = onBlock
      self.onVerifyMember = onVerifyMember
      self.onSearchInChat = onSearchInChat
      self.onOpenSharedGallery = onOpenSharedGallery
      self.onLeave = onLeave
      self.onDone = onDone
    }

    var body: some View {
      let participants = self.controller.nonSelfParticipants(currentUserDID: self.appState.userDID)
      MLSConversationInfoSheet(
        conversationID: self.conversationId,
        members: participants,
        title: self.$controller.groupTitle,
        groupDescription: self.$controller.groupDescription,
        spaceURI: self.controller.spaceURI,
        isMuted: self.controller.isMuted,
        canManageGroup: self.controller.isInviteLinkAdmin,
        errorMessage: self.controller.groupInfoError,
        onToggleMute: { self.controller.toggleMute(appState: self.appState) },
        onSaveDetails: { await self.controller.saveGroupMetadata(appState: self.appState) },
        onSelectMember: self.onSelectMember,
        onAddMembers: self.controller.isInviteLinkAdmin ? self.onAddMembers : nil,
        onStartGroup: self.onStartGroup,
        onReport: self.onReport,
        onBlock: self.onBlock,
        onRemove: { member in
          await self.controller.removeMemberAsAdmin(member.id, appState: self.appState)
        },
        onLeave: self.onLeave,
        onDone: self.onDone,
        peerKeyChangeDIDs: Set(self.controller.peerKeyChangeDIDs.map { MLSProfileEnricher.canonicalDID($0) }),
        onVerifyMember: self.onVerifyMember,
        onSearchInChat: self.onSearchInChat,
        onOpenSharedGallery: self.onOpenSharedGallery,
        settings: {
          self.settingsContent
        },
        channel: self.controller.workspaceChannelContext.map {
          MLSConversationInfoChannel(name: $0.channel.name, topic: $0.channel.topic)
        }
      )
      .confirmationDialog(
        "Resume Backups for This Group?",
        isPresented: self.$confirmingHistoryBackup,
        titleVisibility: .visible
      ) {
        Button("Resume Group Backups") {
          Task { await self.controller.updateHistoryBackup(true, appState: self.appState) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Members will see this change. Compatible clients can back up new messages again.")
      }
      .sheet(item: self.$memberDrawerTarget) { target in
        let owningStore =
          self.appState.workspaceStore.channelContext(for: self.conversationId) != nil
          ? self.appState.workspaceStore
          : self.appState.effectiveMLSAppState.workspaceStore
        WorkspaceChannelMemberDrawerView(
          store: owningStore,
          workspace: target.workspace,
          channel: target.channel
        )
      }
      .task {
        await self.controller.refreshMetadata(appState: self.appState)
      }
    }

    @ViewBuilder
    private var settingsContent: some View {
      if let workspaceContext = self.controller.workspaceChannelContext {
        self.workspaceChannelScalingSection(workspaceContext)
      }
      MLSGroupInviteSettingsSection(
        conversationId: self.conversationId,
        groupTitle: self.controller.groupTitle ?? "",
        groupDescription: self.controller.groupDescription,
        inviteLinks: self.$controller.inviteLinks,
        joinRequests: self.$controller.joinRequests,
        isAdmin: self.controller.isInviteLinkAdmin,
        onRefresh: { await self.controller.refreshInviteLinksAndRequests(appState: self.appState) }
      )
      if let historyBackupEnabled = self.controller.historyBackupEnabled {
        Section {
          Toggle(
            "Back Up New Messages",
            isOn: Binding(
              get: { historyBackupEnabled },
              set: { enabled in
                if enabled {
                  self.confirmingHistoryBackup = true
                } else {
                  Task { await self.controller.updateHistoryBackup(false, appState: self.appState) }
                }
              }
            )
          )
          .disabled(self.controller.isUpdatingHistoryBackup)
          .accessibilityIdentifier("chatInfo.historyBackup")
          LabeledContent("This device") {
            Text(
              "Supports this setting",
              comment: "Capability status for this device in group history backup settings"
            )
          }
        } header: {
          Text("Group History Backup")
        } footer: {
          Text(
            "This setting applies to future messages for everyone using a compatible client. Members can still save messages or media. Existing backups and uploaded media remain available."
          )
        }
      }
    }

    @ViewBuilder
    private func workspaceChannelScalingSection(_ context: WorkspaceChannelContext) -> some View {
      let owningStore = self.workspaceOwningStore
      let activeMode = owningStore.effectiveNotificationMode(
        for: context.channel.conversationId,
        memberCount: UInt32(clamping: context.workspace.memberCount)
      )
      Section {
        self.workspaceChannelArchiveInfoRows(context, owningStore: owningStore)

        Button {
          self.memberDrawerTarget = WorkspaceChannelMemberDrawerTarget(
            workspace: context.workspace,
            channel: context.channel
          )
        } label: {
          Label {
            MLSChannelCopy.membersLabel(rosterDIDs: self.controller.memberDIDs)
          } icon: {
            Image(systemName: "person.2")
          }
        }
        .accessibilityIdentifier("chatInfo.channelMemberDrawer")

        if let progress = owningStore.channelVerificationByConversationID[context.channel.conversationId]
          ?? context.verificationProgress
        {
          HStack(spacing: Space.sm) {
            Text("Device Verification")
              .appFont(AppTextRole.body)
            Spacer(minLength: Space.xs)
            WorkspaceChannelVerificationBadge(progress: progress)
          }
        }

        WorkspaceChannelNotificationPicker(
          channelName: context.channel.name,
          memberCount: UInt32(clamping: context.workspace.memberCount),
          selection: activeMode,
          onSelect: { nextMode in
            Task {
              _ = await owningStore.setChannelNotificationMode(
                appState: self.appState,
                conversationId: context.channel.conversationId,
                mode: nextMode
              )
            }
          }
        )
      } header: {
        Text("Notifications")
      }
    }

    private var workspaceOwningStore: WorkspaceStore {
      self.appState.workspaceStore.channelContext(for: self.conversationId) != nil
        ? self.appState.workspaceStore
        : self.appState.effectiveMLSAppState.workspaceStore
    }

    @ViewBuilder
    private func workspaceChannelArchiveInfoRows(
      _ context: WorkspaceChannelContext,
      owningStore: WorkspaceStore
    ) -> some View {
      let conversationID = context.channel.conversationId
      if let activeOutage = owningStore.channelAuthOutageByConversationID[conversationID] ?? context.authOutageState {
        WorkspaceChannelOutageNotice(outageState: activeOutage)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Channel Archive")
          .appFont(AppTextRole.body)
        WorkspaceChannelArchiveMetadataStrip(
          visibility: owningStore.effectiveHistoryVisibility(for: context.channel),
          eraState: owningStore.channelEraStateByConversationID[conversationID] ?? context.eraState,
          scrollbackPresentation: (owningStore.channelScrollbackStateByConversationID[conversationID]
            ?? context.scrollbackState)?.presentation
            ?? self.controller.dataSource?.channelScrollbackState.presentation
        )
      }
    }
  }
#endif
