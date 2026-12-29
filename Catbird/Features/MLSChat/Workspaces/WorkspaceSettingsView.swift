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

        if !liveWorkspace.channels.isEmpty {
          channelNotificationsAndRosterSection
        }

        if canReconcile {
          rosterSyncSection
        }

        if isAdmin {
          WorkspaceAdminChannelSections(store: store, workspace: liveWorkspace)
        }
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
    .task(id: liveWorkspace.groupDid) {
      for channel in liveWorkspace.channels {
        await store.loadChannelScalingState(
          appState: appState,
          conversationId: channel.conversationId,
          memberCount: UInt32(clamping: liveWorkspace.memberCount),
          advanceBacklogIfPending: false
        )
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.settingsSheet")
  }

  private var identitySection: some View {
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
    } header: {
      CatbirdSectionHeader("Overview")
    }
  }

  private var channelNotificationsAndRosterSection: some View {
    Section {
      ForEach(liveWorkspace.channels, id: \.rkey) { channel in
        channelScalingRow(channel)
      }
    } header: {
      CatbirdSectionHeader(
        "Channel Notifications & Members",
        subtitle: "Channels with over 50 members default to Mentions Only."
      )
    }
  }

  private func channelScalingRow(_ channel: ChannelRecordDto) -> some View {
    let mode = store.effectiveNotificationMode(
      for: channel.conversationId,
      memberCount: UInt32(clamping: liveWorkspace.memberCount)
    )
    let verification = store.channelVerificationByConversationID[channel.conversationId]

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .top, spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(verbatim: "#\(channel.name)")
            .appFont(AppTextRole.body.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          if let verification {
            WorkspaceChannelVerificationBadge(progress: verification)
          }
        }

        Spacer(minLength: Space.xs)

        Button {
          memberDrawerTarget = WorkspaceChannelMemberDrawerTarget(
            workspace: liveWorkspace,
            channel: channel
          )
        } label: {
          Label("Members", systemImage: "person.2")
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("workspaces.settings.members.\(channel.rkey)")
      }

      WorkspaceChannelNotificationPicker(
        channelName: channel.name,
        memberCount: UInt32(clamping: liveWorkspace.memberCount),
        selection: mode,
        onSelect: { nextMode in
          Task {
            _ = await store.setChannelNotificationMode(
              appState: appState,
              conversationId: channel.conversationId,
              mode: nextMode
            )
          }
        }
      )
    }
    .padding(.vertical, Space.xs)
  }

  private var rosterSyncSection: some View {
    Section {
      ForEach(liveWorkspace.channels, id: \.rkey) { channel in
        channelDriftRow(channel)
      }
    } header: {
      CatbirdSectionHeader(
        "Channel Roster Sync",
        subtitle: "Verify MLS channel rosters against Atmosphere Group membership."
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
          title: Text("Drift Detected"),
          message: Text(
            "\(report.membersToRemove.count) to remove, \(report.roleUpdates.count) role updates.",
            comment: "Summary of detected drift in workspace settings."
          ),
          actionTitle: Text(isReconciling ? "Reconciling…" : "Reconcile"),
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

private struct WorkspaceAdminChannelSections: View {
  @Environment(AppState.self) private var appState
  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  @State private var memberDrawerTarget: WorkspaceChannelMemberDrawerTarget?

  @State private var newChannelName = ""
  @State private var newChannelTopic = ""
  @State private var selectedCategoryRkey = ""
  @State private var postPolicy: ChannelPostPolicy = .allMembers
  @State private var historyPolicy: ChannelHistoryPolicy = .shared
  @State private var isPrivateRoleGated = false
  @State private var allowedRolesText = "moderator"
  @State private var newCategoryName = ""

  var body: some View {
    Section {
      CatbirdTextField(
        text: $newChannelName,
        prompt: String(localized: "Channel name (e.g. announcements)", comment: "New channel name placeholder."),
        leadingSystemImage: "number",
        autocorrectionDisabled: true
      )

      CatbirdTextField(
        text: $newChannelTopic,
        prompt: String(localized: "Topic (optional)", comment: "New channel topic placeholder."),
        leadingSystemImage: "text.alignleft"
      )

      if !workspace.categories.isEmpty {
        Picker("Category", selection: $selectedCategoryRkey) {
          Text("Uncategorized").tag("")
          ForEach(workspace.categories, id: \.rkey) { category in
            Text(verbatim: category.name).tag(category.rkey)
          }
        }
      }

      Picker("Who Can Post", selection: $postPolicy) {
        Text("All Members").tag(ChannelPostPolicy.allMembers)
        Text("Moderators & Admins").tag(ChannelPostPolicy.moderatorsAndAdmins)
        Text("Admins Only").tag(ChannelPostPolicy.adminsOnly)
      }

      Picker("History Visibility", selection: $historyPolicy) {
        Text("Shared").tag(ChannelHistoryPolicy.shared)
        Text("From Join").tag(ChannelHistoryPolicy.fromJoin)
      }

      Toggle("Private / Role-Gated Space", isOn: $isPrivateRoleGated)

      if isPrivateRoleGated {
        CatbirdTextField(
          text: $allowedRolesText,
          prompt: String(localized: "Allowed roles (comma-separated)", comment: "Allowed roles field placeholder."),
          leadingSystemImage: "lock.shield",
          autocorrectionDisabled: true
        )
      }

      Button(action: submitChannel) {
        Text("Create Channel")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: store.isSubmitting))
      .disabled(newChannelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    } header: {
      CatbirdSectionHeader("New Channel")
    }

    Section {
      CatbirdTextField(
        text: $newCategoryName,
        prompt: String(localized: "Category name (e.g. Core)", comment: "New category name placeholder."),
        leadingSystemImage: "folder"
      )

      Button {
        Task {
          if await store.createCategory(appState: appState, workspace: workspace, name: newCategoryName) != nil {
            newCategoryName = ""
          }
        }
      } label: {
        Text("Add Category")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: store.isSubmitting))
      .disabled(newCategoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    } header: {
      CatbirdSectionHeader("New Category")
    }
  }

  private func submitChannel() {
    let parsedRoles =
      allowedRolesText
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let draft = WorkspaceChannelDraft(
      name: newChannelName,
      topic: newChannelTopic,
      categoryRkey: selectedCategoryRkey.isEmpty ? nil : selectedCategoryRkey,
      postPolicy: postPolicy,
      historyPolicy: historyPolicy,
      isPrivateRoleGated: isPrivateRoleGated,
      allowedRoles: parsedRoles
    )
    Task {
      if await store.createChannel(appState: appState, workspace: workspace, draft: draft) != nil {
        newChannelName = ""
        newChannelTopic = ""
      }
    }
  }
}
