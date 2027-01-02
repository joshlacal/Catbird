import CatbirdMLSCore
import SwiftUI

/// The New Channel form, as a section of a settings form.
struct WorkspaceNewChannelSection: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  var onCreated: (ChannelRecordDto) -> Void = { _ in }

  @State private var newChannelName = ""
  @State private var newChannelTopic = ""
  @State private var selectedCategoryRkey = ""
  @State private var postPolicy: ChannelPostPolicy = .allMembers
  @State private var historyVisibility: ChannelHistoryVisibilityDto = .shared
  @State private var isPrivateRoleGated = false
  @State private var allowedRolesText = "moderator"

  var body: some View {
    Section {
      CatbirdTextField(
        text: $newChannelName,
        prompt: String(localized: "Channel name (e.g. announcements)", comment: "New channel name placeholder."),
        leadingSystemImage: "number",
        autocorrectionDisabled: true
      )
      .accessibilityIdentifier("workspaces.createChannel.name")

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

      Toggle("Private Channel", isOn: $isPrivateRoleGated)

      if isPrivateRoleGated {
        CatbirdTextField(
          text: $allowedRolesText,
          prompt: String(localized: "Who can join", comment: "Field naming the roles that can join a channel."),
          leadingSystemImage: "lock.shield",
          autocorrectionDisabled: true
        )
      }

      Button(action: submitChannel) {
        Text("Create Channel")
      }
      .buttonStyle(.catbird(.primary, size: .md, fullWidth: true, isLoading: store.isSubmitting))
      .disabled(WorkspaceChannelEdit.validName(newChannelName) == nil || store.isSubmitting)
      .accessibilityIdentifier("workspaces.createChannel.submit")
    } header: {
      CatbirdSectionHeader("New Channel")
    } footer: {
      if isPrivateRoleGated {
        Text(
          "Enter role names, separated by commas. Only people with one of those roles, and admins, can join.",
          comment: "Footer explaining who can join a private channel."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      }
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
      if let channel = await store.createChannel(appState: appState, workspace: workspace, draft: draft) {
        newChannelName = ""
        newChannelTopic = ""
        onCreated(channel)
      }
    }
  }
}

/// The New Channel form on its own, opened from the channel list.
struct WorkspaceNewChannelSheet: View {
  @Environment(\.dismiss) private var dismiss

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  let onCreated: (ChannelRecordDto) -> Void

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
        WorkspaceNewChannelSection(store: store, workspace: workspace) { channel in
          onCreated(channel)
          dismiss()
        }
      }
      .navigationTitle(Text("New Channel", comment: "Navigation title of the new channel sheet."))
      .catbirdSheetToolbar(onCancel: { dismiss() })
    }
    .onAppear { store.statusBannerError = nil }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.newChannelSheet")
  }
}
