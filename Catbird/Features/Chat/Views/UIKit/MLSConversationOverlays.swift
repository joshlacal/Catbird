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
  final class MLSEmptyCompanionUIState {
    var isVisible = false
  }

  struct MLSEmptyCompanionOverlayView: View {
    let state: MLSEmptyCompanionUIState

    var body: some View {
      if self.state.isVisible {
        CatbirdEmptyState(
          "Say Hello",
          message: "Messages are end-to-end encrypted.",
          mood: .curious
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  enum MLSUnsendStatus {
    case unsent
    case failed

    var message: LocalizedStringResource {
      switch self {
      case .unsent:
        return LocalizedStringResource(
          "Message unsent for everyone.",
          comment: "Status banner when an encrypted message is successfully unsent"
        )
      case .failed:
        return LocalizedStringResource(
          "Message could not be unsent. Try again.",
          comment: "Status banner when unsending an encrypted message fails"
        )
      }
    }

    var systemImage: String {
      switch self {
      case .unsent: return "checkmark.circle.fill"
      case .failed: return "exclamationmark.triangle.fill"
      }
    }
  }

  @MainActor
  @Observable
  final class MLSUnsendStatusUIState {
    var status: MLSUnsendStatus?
  }

  struct MLSUnsendStatusPillView: View {
    @Environment(\.catbirdTheme) private var theme
    let state: MLSUnsendStatusUIState
    let onDismiss: () -> Void

    var body: some View {
      if let status = self.state.status {
        HStack(spacing: Space.sm) {
          Label {
            Text(status.message)
          } icon: {
            Image(systemName: status.systemImage)
              .foregroundStyle(
                status == .failed ? self.theme.semantic(.danger) : self.theme.semantic(.success)
              )
          }
          .appFont(AppTextRole.footnote)

          Button(action: self.onDismiss) {
            Image(systemName: "xmark")
              .appFont(AppTextRole.caption2.weight(.semibold))
              .foregroundStyle(self.theme.text(.secondary))
              .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            Text(
              "Dismiss status",
              comment: "Accessibility label for dismissing the unsend confirmation pill"
            )
          )
        }
        .padding(.leading, Space.md)
        .padding(.trailing, Space.xs)
        .catbirdGlass(.regular, in: Capsule())
        .accessibilityLabel(Text(status.message))
        .accessibilityIdentifier("mls-unsend-status")
        .transition(.opacity)
      }
    }
  }

  @MainActor
  @Observable
  final class MLSBannerUIState {
    var isUploading = false
    var syncIncomplete = false
    var revision = 0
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
    let onLeave: () -> Void
    let onDone: () -> Void

    @State private var confirmingHistoryBackup = false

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
        verifiedPeerDIDs: self.controller.verifiedPeerDIDs,
        onVerifyMember: self.onVerifyMember,
        settings: {
          self.settingsContent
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
      .task {
        await self.controller.refreshMetadata(appState: self.appState)
      }
    }

    @ViewBuilder
    private var settingsContent: some View {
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
  }
#endif
