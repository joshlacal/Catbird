#if os(macOS)
  import CatbirdMLSCore
  import SwiftUI

  // MARK: - macOS MLS Conversation Inspector

  struct MacOSMLSConversationInspector: View {
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.catbirdTheme) private var theme

    let conversationId: String
    @Bindable var controller: MLSConversationDetailController
    let onShowLabyrinthSettings: () -> Void
    let onShowChatCheckup: () -> Void
    let onRequestLeave: () -> Void
    let onAddMembers: () -> Void
    let onStartGroup: (MLSParticipantViewModel) -> Void
    let onSelectBlockTarget: (MLSConversationModerationTarget) -> Void
    let onSelectMemberToRemove: (MLSParticipantViewModel) -> Void

    private var nonSelfParticipants: [MLSParticipantViewModel] {
      controller.nonSelfParticipants(currentUserDID: appState.userDID)
    }

    private var isGroup: Bool {
      controller.isGroup(currentUserDID: appState.userDID)
    }

    private var editableGroupTitleBinding: Binding<String> {
      Binding(
        get: { controller.groupTitle ?? "" },
        set: {
          controller.groupTitle = $0
          controller.didSaveDetails = false
        }
      )
    }

    var body: some View {
      NavigationStack {
        Form {
          encryptionSection
          if let workspaceContext = controller.workspaceChannelContext {
            workspaceChannelSection(workspaceContext)
          }
          groupDetailsSection
          peopleSection
          if controller.isInviteLinkAdmin {
            MLSGroupInviteSettingsSection(
              conversationId: conversationId,
              groupTitle: controller.groupTitle ?? "",
              groupDescription: controller.groupDescription,
              inviteLinks: $controller.inviteLinks,
              joinRequests: $controller.joinRequests,
              isAdmin: controller.isInviteLinkAdmin,
              onRefresh: { await controller.refreshInviteLinksAndRequests(appState: appState) }
            )
          }
          recoverySection
          actionsSection
          if let detailsError = controller.groupInfoError {
            Section {
              CatbirdNotice(
                tone: .danger,
                message: Text(verbatim: detailsError),
                onDismiss: { controller.groupInfoError = nil }
              )
            }
          }
          technicalDetailsSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(theme.surface(.grouped))
      }
    }
  }

  extension MacOSMLSConversationInspector {
    private var encryptionSection: some View {
      Section {
        Label {
          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(ChatConversationKind.encrypted.infoTitle)
            Text(ChatConversationKind.encrypted.infoDetail)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }
        } icon: {
          Image(systemName: "lock.fill")
            .foregroundStyle(theme.semantic(.encryptionShield))
        }
      }
    }

    @ViewBuilder
    private var groupDetailsSection: some View {
      if isGroup {
        if controller.isInviteLinkAdmin {
          Section("Group Details") {
            TextField("Group Name", text: editableGroupTitleBinding)
            TextField("Description", text: $controller.groupDescription)
              .onChange(of: controller.groupDescription) { _, _ in controller.didSaveDetails = false }
            Button {
              Task { _ = await controller.saveGroupMetadata(appState: appState) }
            } label: {
              HStack(spacing: Space.xs) {
                if controller.isSavingDetails {
                  ProgressView()
                    .controlSize(.small)
                  Text("Saving…")
                } else if controller.didSaveDetails {
                  Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.semantic(.success))
                  Text("Saved")
                    .foregroundStyle(theme.semantic(.success))
                } else {
                  Text("Save Changes")
                }
              }
            }
            .buttonStyle(.catbird(.primary, size: .sm))
            .disabled(controller.isSavingDetails)
          }
        } else if !controller.groupDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Section("Group Details") {
            Text(verbatim: controller.groupDescription)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
        }
      }
    }

    private var peopleSection: some View {
      Section("People") {
        ForEach(nonSelfParticipants) { member in
          HStack(spacing: Space.sm) {
            Button {
              sceneContext.navigationManager.navigate(
                to: .profile(member.id),
                in: AppNavigationManager.chatTabIndex
              )
            } label: {
              HStack(spacing: Space.sm) {
                CatbirdAvatar(
                  url: member.avatarURL,
                  displayName: member.displayName,
                  handle: member.handle,
                  size: AvatarSize.sm,
                  did: member.id
                )
                VStack(alignment: .leading, spacing: Space.hairline) {
                  Text(verbatim: Self.memberDisplayName(member))
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(theme.text(.primary))
                    .lineLimit(1)
                  if !member.handle.isEmpty && !member.handle.hasPrefix("did:") {
                    Text(verbatim: "@\(member.handle)")
                      .appFont(AppTextRole.caption)
                      .foregroundStyle(theme.text(.secondary))
                      .lineLimit(1)
                  }
                }
                Spacer(minLength: Space.xs)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
              Button("View Profile") {
                sceneContext.navigationManager.navigate(
                  to: .profile(member.id),
                  in: AppNavigationManager.chatTabIndex
                )
              }
              Button("Report…") {
                controller.requestReportMember(member, displayName: Self.memberDisplayName(member))
              }
              Button("Block…", role: .destructive) {
                onSelectBlockTarget(
                  MLSConversationModerationTarget(
                    did: member.id,
                    handle: member.handle,
                    displayName: member.displayName,
                    messageId: nil
                  )
                )
              }
              if controller.isInviteLinkAdmin, nonSelfParticipants.count > 1 {
                Divider()
                Button("Remove from Group", role: .destructive) {
                  onSelectMemberToRemove(member)
                }
              }
            } label: {
              Image(systemName: "ellipsis.circle")
                .foregroundStyle(theme.text(.secondary))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
          }
        }
        if Self.showsAddMembersButton(isInviteLinkAdmin: controller.isInviteLinkAdmin) {
          Button(action: onAddMembers) {
            Label {
              Text(
                "Add Members…",
                comment: "Admin button in encrypted group info to invite or add new members"
              )
            } icon: {
              Image(systemName: "person.badge.plus")
            }
          }
          .accessibilityIdentifier("chatInfo.addMembers")
        }
      }
    }

    private var recoverySection: some View {
      Section("Encryption & Recovery") {
        Button {
          onShowLabyrinthSettings()
        } label: {
          Label("Encrypted Chat Backups", systemImage: "key.icloud")
        }
        Button {
          onShowChatCheckup()
        } label: {
          Label("Chat Checkup", systemImage: "stethoscope")
        }
      }
    }

    private var actionsSection: some View {
      Section("Actions") {
        Toggle(
          "Mute Notifications",
          isOn: Binding(
            get: { controller.isMuted },
            set: { _ in controller.toggleMute(appState: appState) }
          )
        )
        if let peer = Self.startGroupPeer(from: nonSelfParticipants) {
          Button {
            onStartGroup(peer)
          } label: {
            Label {
              Text(
                "Start Group with \(Self.memberDisplayName(peer))…",
                comment: "Starts an encrypted group with the other person. %@ is their name."
              )
            } icon: {
              Image(systemName: "person.2.fill")
            }
          }
          .accessibilityIdentifier("chatInfo.startGroupWithPeer")
        }
        Button("Leave Conversation…", role: .destructive) {
          onRequestLeave()
        }
      }
    }

    private var technicalDetailsSection: some View {
      Section {
        DisclosureGroup("Technical Details") {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text("Conversation ID")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
            Text(verbatim: conversationId)
              .appFont(AppTextRole.caption.monospaced())
              .foregroundStyle(theme.text(.primary))
              .textSelection(.enabled)
            if let spaceURI = controller.spaceURI {
              Text("Storage Location")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
                .padding(.top, Space.xs)
              Text(verbatim: spaceURI)
                .appFont(AppTextRole.caption.monospaced())
                .foregroundStyle(theme.text(.primary))
                .textSelection(.enabled)
            }
          }
        }
      }
    }

    static func showsAddMembersButton(isInviteLinkAdmin: Bool) -> Bool {
      isInviteLinkAdmin
    }

    static func startGroupPeer(
      from nonSelfParticipants: [MLSParticipantViewModel]
    ) -> MLSParticipantViewModel? {
      guard nonSelfParticipants.count == 1 else { return nil }
      return nonSelfParticipants.first
    }

    static func memberDisplayName(_ member: MLSParticipantViewModel) -> String {
      if let displayName = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
        !displayName.isEmpty
      {
        return displayName
      }
      if !member.handle.isEmpty && !member.handle.hasPrefix("did:") {
        return "@\(member.handle)"
      }
      return String(
        localized: "Someone",
        comment: "Fallback name for participant whose profile has not loaded"
      )
    }
  }

  extension MacOSMLSConversationInspector {
    @ViewBuilder
    fileprivate func workspaceChannelSection(_ context: WorkspaceChannelContext) -> some View {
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
