import CatbirdMLSCore
import SwiftUI

/// Identifiable sheet item wrapper so `.sheet(item:)` always binds the exact tapped workspace.
struct WorkspaceSettingsTarget: Identifiable {
  let workspace: WorkspaceSummary
  var id: String { workspace.groupDid }
}

/// Workspace & `#channel` management sheet/inspector.
struct WorkspaceSettingsView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  @State private var memberDrawerTarget: WorkspaceChannelMemberDrawerTarget?
  @State private var isConfirmingLeave = false
  @State private var channelEditTarget: WorkspaceChannelEditTarget?
  @State private var profileEditTarget: WorkspaceProfileEditTarget?

  private var liveWorkspace: WorkspaceSummary {
    store.workspaces.first(where: { $0.groupDid == workspace.groupDid }) ?? workspace
  }

  private var isAdmin: Bool { liveWorkspace.viewerMlsRole == .admin }

  private var canReconcile: Bool {
    liveWorkspace.viewerMlsRole == .admin || liveWorkspace.viewerMlsRole == .moderator
  }

  var body: some View {
    NavigationStack {
      SettingsForm {
        if let errorText = store.statusBannerError {
          Section {
            CatbirdNotice(
              tone: .danger,
              message: Text(verbatim: errorText),
              onDismiss: { store.statusBannerError = nil }
            )
            .catbirdNoticeRow()
          }
        }

        identitySection

        WorkspacePeopleSection(store: store, workspace: liveWorkspace, canManage: canReconcile)

        if !liveWorkspace.channels.isEmpty {
          channelNotificationsAndRosterSection
        }

        if canReconcile {
          rosterSyncSection
        }

        if isAdmin {
          WorkspaceAdminChannelSections(store: store, workspace: liveWorkspace)
        }

        leaveSection
      }
      .navigationTitle(Text("Workspace Settings", comment: "Navigation title for workspace settings sheet."))
      .catbirdSheetToolbar(
        cancelTitle: "Done",
        onCancel: { dismiss() }
      )
    }
    .sheet(item: $memberDrawerTarget) { target in
      WorkspaceChannelMemberDrawerView(
        store: store,
        workspace: target.workspace,
        channel: target.channel
      )
    }
    .sheet(item: $channelEditTarget) { target in
      WorkspaceChannelEditSheet(store: store, target: target)
        .environment(appState)
    }
    .sheet(item: $profileEditTarget) { target in
      WorkspaceProfileEditSheet(store: store, target: target)
        .environment(appState)
    }
    .task(id: liveWorkspace.groupDid) {
      for channel in liveWorkspace.channels {
        await store.loadChannelScalingState(
          appState: appState,
          conversationId: channel.conversationId,
          memberCount: UInt32(clamping: liveWorkspace.memberCount),
          advanceBacklogIfPending: false
        )
        await store.loadChannelArchiveAndOd1cState(
          appState: appState,
          workspace: liveWorkspace,
          channel: channel
        )
      }
    }
    .confirmationDialog(
      Text("Leave \(liveWorkspace.displayName)?", comment: "Title confirming leaving a workspace."),
      isPresented: $isConfirmingLeave,
      titleVisibility: .visible
    ) {
      Button(role: .destructive) {
        Task {
          if await store.leaveWorkspace(appState: appState, workspace: liveWorkspace) {
            dismiss()
          }
        }
      } label: {
        Text("Leave Workspace", comment: "Confirms leaving a workspace.")
      }
    } message: {
      Text(
        "You leave all of its channels. Messages already on this device stay until you delete them.",
        comment: "Explains what leaving a workspace does."
      )
    }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.settingsSheet")
  }

  private var leaveSection: some View {
    Section {
      Button(role: .destructive) {
        isConfirmingLeave = true
      } label: {
        Text("Leave Workspace", comment: "Button that leaves a workspace.")
      }
      .buttonStyle(.catbird(.destructive, size: .md, fullWidth: true, isLoading: store.isSubmitting))
      .accessibilityIdentifier("workspaces.settings.leave")
    }
  }

  private var channelNotificationsAndRosterSection: some View {
    Section {
      ForEach(liveWorkspace.channels, id: \.rkey) { channel in
        WorkspaceChannelSettingsRow(
          store: store,
          workspace: liveWorkspace,
          channel: channel,
          isAdmin: isAdmin,
          onOpenMembers: {
            memberDrawerTarget = WorkspaceChannelMemberDrawerTarget(
              workspace: liveWorkspace,
              channel: channel
            )
          },
          onEdit: {
            channelEditTarget = WorkspaceChannelEditTarget(workspace: liveWorkspace, channel: channel)
          }
        )
      }
    } header: {
      CatbirdSectionHeader(
        "Channel Notifications & Members",
        subtitle: "Channels with over 50 members default to Mentions Only."
      )
    }
  }

  private var rosterSyncSection: some View {
    Section {
      ForEach(liveWorkspace.channels, id: \.rkey) { channel in
        channelDriftRow(channel)
      }
    } header: {
      CatbirdSectionHeader(
        "Channel Membership",
        subtitle: "Check that each channel has only people who are in this workspace."
      )
    }
  }

  private func channelDriftRow(_ channel: ChannelRecordDto) -> some View {
    let report = store.driftReportsByConversationID[channel.conversationId]
    let isReconciling = store.reconcilingConversationID == channel.conversationId

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Text(verbatim: "#\(channel.name)")
          .appFont(AppTextRole.body.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
        Spacer(minLength: Space.xs)
        Button("Check") {
          Task { _ = await store.inspectDrift(appState: appState, workspace: liveWorkspace, channel: channel) }
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
      }

      if let report, report.hasActionableDrift {
        CatbirdNotice(
          tone: .warning,
          title: Text("Out of Date"),
          message: Text(
            "\(report.membersToRemove.count) to remove, \(report.roleUpdates.count) role changes.",
            comment: "Summary of detected drift in workspace settings."
          ),
          actionTitle: Text(isReconciling ? "Fixing…" : "Fix"),
          action: {
            Task { _ = await store.reconcileDrift(appState: appState, workspace: liveWorkspace, channel: channel) }
          }
        )
      } else if report != nil {
        CatbirdBadge("In Sync", systemImage: "checkmark.circle.fill", tone: .success)
      }
    }
    .padding(.vertical, Space.xs)
  }

  private func roleDisplayName(_ role: MemberRole) -> String {
    switch role {
    case .admin: return String(localized: "Admin", comment: "Workspace admin role label.")
    case .moderator: return String(localized: "Moderator", comment: "Workspace moderator role label.")
    case .member: return String(localized: "Member", comment: "Workspace member role label.")
    }
  }

  private func roleSymbol(_ role: MemberRole) -> String {
    switch role {
    case .admin: return "crown.fill"
    case .moderator: return "shield.fill"
    case .member: return "person.fill"
    }
  }
}

extension WorkspaceSettingsView {
  fileprivate var identitySection: some View {
    Section {
      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: nil,
          displayName: liveWorkspace.displayName,
          handle: liveWorkspace.handle,
          size: AvatarSize.lg,
          shape: .squircle(.md),
          did: liveWorkspace.groupDid
        )

        VStack(alignment: .leading, spacing: Space.xs) {
          Text(verbatim: liveWorkspace.displayName)
            .appFont(AppTextRole.headline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))

          if let cleanHandle = GroupSessionPresentation.sanitizedHandle(liveWorkspace.handle) {
            Text(verbatim: "@\(cleanHandle)")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
          }

          HStack(spacing: Space.xs) {
            CatbirdBadge(
              Text(verbatim: roleDisplayName(liveWorkspace.viewerMlsRole)),
              systemImage: roleSymbol(liveWorkspace.viewerMlsRole),
              tone: liveWorkspace.viewerMlsRole == .member ? .neutral : .accent
            )
            CatbirdBadge(
              Text(verbatim: CatbirdWorkspaceDefaults.shortHostLabel(for: liveWorkspace.hostOrigin)),
              systemImage: "server.rack",
              tone: .neutral
            )
          }
        }
      }
      .padding(.vertical, Space.xs)

      if let about = liveWorkspace.description, !about.isEmpty {
        Text(verbatim: about)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
      }

      LabeledContent("Members") {
        Text(verbatim: "\(liveWorkspace.memberCount)")
          .appFont(AppTextRole.body.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
      }

      LabeledContent("Channels") {
        Text(verbatim: "\(liveWorkspace.channels.count)")
          .appFont(AppTextRole.body.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
      }

      if isAdmin {
        Button {
          profileEditTarget = WorkspaceProfileEditTarget(workspace: liveWorkspace)
        } label: {
          Label {
            Text("Edit Name and Description", comment: "Opens the sheet where an admin renames a workspace.")
          } icon: {
            Image(systemName: "pencil")
          }
        }
        .accessibilityIdentifier("workspaces.settings.editProfile")
      }
    } header: {
      CatbirdSectionHeader("Overview")
    }
  }
}
