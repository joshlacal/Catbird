import CatbirdMLSCore
import SwiftUI

struct WorkspaceChannelSettingsRow: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  let channel: ChannelRecordDto
  let isAdmin: Bool
  let onOpenMembers: () -> Void

  private var mode: ChannelNotificationMode {
    store.effectiveNotificationMode(
      for: channel.conversationId,
      memberCount: UInt32(clamping: workspace.memberCount)
    )
  }

  private var visibility: ChannelHistoryVisibilityDto {
    store.effectiveHistoryVisibility(for: channel)
  }

  private var isChannelOd1cEnabled: Bool {
    store.channelOd1cEnabledByConversationID[channel.conversationId] ?? store.od1cEnforcementEnabled
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      headerRow

      WorkspaceChannelArchiveMetadataStrip(
        visibility: visibility,
        eraState: store.channelEraStateByConversationID[channel.conversationId],
        scrollbackPresentation: store.channelScrollbackStateByConversationID[channel.conversationId]?.presentation
      )

      if let outageState = store.channelAuthOutageByConversationID[channel.conversationId] {
        WorkspaceChannelOutageNotice(outageState: outageState)
      }

      WorkspaceChannelNotificationPicker(
        channelName: channel.name,
        memberCount: UInt32(clamping: workspace.memberCount),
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

      if isAdmin {
        adminControls
      }
    }
    .padding(.vertical, Space.xs)
  }

  private var headerRow: some View {
    HStack(alignment: .top, spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text(verbatim: "#\(channel.name)")
          .appFont(AppTextRole.body.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)

        if let verification = store.channelVerificationByConversationID[channel.conversationId] {
          WorkspaceChannelVerificationBadge(progress: verification)
        }
      }

      Spacer(minLength: Space.xs)

      Button(action: onOpenMembers) {
        Label("Members", systemImage: "person.2")
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .fixedSize(horizontal: true, vertical: false)
      .accessibilityIdentifier("workspaces.settings.members.\(channel.rkey)")
    }
  }

  @ViewBuilder
  private var adminControls: some View {
    WorkspaceChannelHistoryVisibilityPicker(
      title: "History Visibility",
      selection: visibility,
      identifierPrefix: "workspaces.settings.historyVisibility.\(channel.rkey)"
    ) { nextVisibility in
      Task {
        _ = await store.updateChannelHistoryVisibility(
          appState: appState,
          workspace: workspace,
          channel: channel,
          visibility: nextVisibility
        )
      }
    }

    WorkspaceChannelOd1cAdminControls(
      channel: channel,
      isOd1cEnabled: isChannelOd1cEnabled,
      isBusy: store.isSubmitting,
      onVerifyBinding: {
        Task {
          _ = await store.setChannelWorkspaceBinding(
            appState: appState,
            workspace: workspace,
            channel: channel
          )
        }
      },
      onStripStaticInviteSecret: {
        Task {
          _ = await store.stripLegacyChannelInviteSecret(
            appState: appState,
            workspace: workspace,
            channel: channel
          )
        }
      }
    )
  }
}

struct WorkspaceAdminChannelSections: View {
  @Environment(AppState.self) private var appState
  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary

  @State private var newChannelName = ""
  @State private var newChannelTopic = ""
  @State private var selectedCategoryRkey = ""
  @State private var postPolicy: ChannelPostPolicy = .allMembers
  @State private var historyVisibility: ChannelHistoryVisibilityDto = .shared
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

      WorkspaceChannelHistoryVisibilityPicker(
        title: "History Visibility",
        selection: historyVisibility,
        identifierPrefix: "workspaces.createChannel.historyVisibility"
      ) { nextVisibility in
        historyVisibility = nextVisibility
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
      historyPolicy: historyVisibility.channelHistoryPolicy,
      rollingDays: historyVisibility.rollingDaysCount,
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
