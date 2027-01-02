import AuthenticationServices
import CatbirdMLSCore
import SwiftUI

struct WorkspaceCreateFormTab: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  @Bindable var store: WorkspaceStore
  let onCompleted: () -> Void

  @State private var workspaceName = ""
  @State private var workspaceHandle = ""
  @State private var workspaceDescription = ""
  @State private var joinPolicy = "approval"
  @State private var historyVisibility: ChannelHistoryVisibilityDto = .shared
  @State private var useCustomHost = false
  @State private var customHostURL = ""

  var body: some View {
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
      accessSection
      hostSection

      Section {
        Button(action: submitCreate) {
          Text("Create Workspace")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: store.isSubmitting))
        .disabled(!canSubmitCreate)
        .accessibilityIdentifier("workspaces.create.submit")
      }
    }
  }

  private var identitySection: some View {
    Section {
      CatbirdTextField(
        text: $workspaceName,
        prompt: String(localized: "Workspace Name", comment: "Placeholder for new workspace name."),
        leadingSystemImage: "building.2"
      )
      .accessibilityIdentifier("workspaces.create.name")

      CatbirdTextField(
        text: $workspaceHandle,
        prompt: String(localized: "Handle (e.g. design-team)", comment: "Placeholder for new workspace handle."),
        leadingSystemImage: "at",
        autocorrectionDisabled: true
      )
      .accessibilityIdentifier("workspaces.create.handle")

      CatbirdTextField(
        text: $workspaceDescription,
        prompt: String(localized: "Description (optional)", comment: "Placeholder for new workspace description."),
        leadingSystemImage: "text.alignleft"
      )
    } header: {
      CatbirdSectionHeader("Identity")
    } footer: {
      Text(
        "Creates a workspace with an end-to-end encrypted #general channel. You stay signed in as yourself.",
        comment: "Footer explaining workspace creation stays on personal member session."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
    }
  }

  private var accessSection: some View {
    Section {
      Picker("Join Policy", selection: $joinPolicy) {
        Text("Approval Required").tag("approval")
        Text("Invite Only").tag("invite")
        Text("Open").tag("open")
      }

      WorkspaceChannelHistoryVisibilityPicker(
        title: "Default Channel History",
        selection: historyVisibility,
        identifierPrefix: "workspaces.create.historyVisibility"
      ) { nextVisibility in
        historyVisibility = nextVisibility
      }
    } header: {
      CatbirdSectionHeader("Access & History")
    }
  }

  private var hostSection: some View {
    Section {
      Toggle("Use Custom Group Host (BYO)", isOn: $useCustomHost)
        .accessibilityIdentifier("workspaces.create.customHostToggle")

      if useCustomHost {
        CatbirdTextField(
          text: $customHostURL,
          prompt: String(localized: "https://groups.example.com", comment: "Placeholder for custom group-host URL."),
          leadingSystemImage: "server.rack",
          autocorrectionDisabled: true
        )
        .accessibilityIdentifier("workspaces.create.customHostURL")
      } else {
        LabeledContent("Host") {
          Text(verbatim: "groups.catbird.blue")
            .appFont(AppTextRole.footnote.monospaced())
            .foregroundStyle(theme.text(.secondary))
        }
      }
    } header: {
      CatbirdSectionHeader("Group Host")
    } footer: {
      Text(
        useCustomHost
          ? "Connects directly to your self-hosted group-host server."
          : "Uses Catbird’s hosted group-host with automatic account-standing admission.",
        comment: "Footer describing default vs BYO group-host."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))
    }
  }

  private var canSubmitCreate: Bool {
    let hasName = !workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let hasHandle = !workspaceHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if useCustomHost {
      return hasName && hasHandle && CatbirdWorkspaceDefaults.normalizedHostOrigin(customHostURL) != nil
    }
    return hasName && hasHandle
  }

  private func submitCreate() {
    let draft = WorkspaceCreationDraft(
      displayName: workspaceName,
      handle: workspaceHandle,
      description: workspaceDescription,
      joinPolicy: joinPolicy,
      historyVisibility: historyVisibility,
      useCustomHost: useCustomHost,
      customHostOrigin: customHostURL
    )
    Task {
      guard await store.requestPermissions(appState: appState, using: webAuthenticationSession) else { return }
      if await store.createWorkspace(appState: appState, draft: draft) != nil {
        onCompleted()
      }
    }
  }
}

struct WorkspaceEnableGroupsTab: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  @Bindable var store: WorkspaceStore
  let onCompleted: () -> Void

  var body: some View {
    Group {
      if store.isLoading && store.groupsWithoutChannels.isEmpty {
        VStack(spacing: Space.md) {
          BirdSpinner(size: AvatarSize.xl)
          Text("Checking your Atmosphere Groups…")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if store.needsPermissions {
        permissionPrompt
      } else if store.groupsWithoutChannels.isEmpty {
        CatbirdEmptyState(
          "All Caught Up",
          message:
            "Joined groups from Tidder, ATProtoDrive, or self-hosted servers without encrypted channels appear here."
        ) {
          Button("Refresh Groups") {
            Task { await store.refreshIfPermitted(appState: appState, forceUserInitiated: true) }
          }
          .buttonStyle(.catbird(.tonal, size: .md))
        }
      } else {
        SettingsList {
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

          Section {
            ForEach(store.groupsWithoutChannels, id: \.groupDid) { group in
              externalGroupRow(group)
            }
          } header: {
            CatbirdSectionHeader(
              "Enable Channels on Your Groups",
              subtitle: "Add encrypted #channels to Atmosphere Groups you already belong to."
            )
          }
        }
      }
    }
  }

  private var permissionPrompt: some View {
    VStack(spacing: Space.md) {
      if let errorText = store.statusBannerError {
        CatbirdNotice(
          tone: .danger,
          message: Text(verbatim: errorText),
          onDismiss: { store.statusBannerError = nil }
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.md)
      }
      CatbirdEmptyState(
        "See Your Groups",
        message:
          "Catbird needs your permission to read the groups you belong to and keep channel keys on your account."
      ) {
        Button(action: allowAccess) {
          Text("Allow Access")
        }
        .buttonStyle(.catbird(.primary, size: .md, isLoading: store.isSubmitting))
        .accessibilityIdentifier("workspaces.allowAccess")
      }
    }
  }

  private func allowAccess() {
    Task {
      guard await store.requestPermissions(appState: appState, using: webAuthenticationSession) else { return }
      await store.refreshIfPermitted(appState: appState, forceUserInitiated: true)
    }
  }

  private func externalGroupRow(_ group: JoinedGroupWithoutChannels) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      externalGroupHeader(group)
      externalGroupAction(group)
    }
    .padding(.vertical, Space.xs)
  }

  private func externalGroupHeader(_ group: JoinedGroupWithoutChannels) -> some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: nil,
        displayName: group.displayName,
        handle: group.handle,
        size: AvatarSize.md,
        shape: .squircle(.md),
        did: group.groupDid
      )
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: group.displayName)
          .appFont(AppTextRole.body.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
        if let cleanHandle = GroupSessionPresentation.sanitizedHandle(group.handle) {
          Text(verbatim: "@\(cleanHandle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        HStack(spacing: Space.xs) {
          CatbirdBadge(
            Text(verbatim: CatbirdWorkspaceDefaults.shortHostLabel(for: group.hostOrigin)),
            systemImage: "server.rack",
            tone: .neutral
          )
          CatbirdBadge(Text(verbatim: "\(group.memberCount)"), systemImage: "person.2", tone: .neutral)
        }
      }
      Spacer(minLength: Space.xs)
    }
  }

  @ViewBuilder
  private func externalGroupAction(_ group: JoinedGroupWithoutChannels) -> some View {
    if group.viewerIsAdmin {
      Button {
        Task {
          guard await store.requestPermissions(appState: appState, using: webAuthenticationSession) else { return }
          if await store.enableChannels(appState: appState, for: group) != nil {
            onCompleted()
          }
        }
      } label: {
        Text("Enable Channels")
      }
      .buttonStyle(.catbird(.primary, size: .sm, fullWidth: true, isLoading: store.isSubmitting))
      .accessibilityIdentifier("workspaces.enableGroup.\(group.groupDid)")
    } else {
      CatbirdNotice(
        tone: .info,
        message: Text(
          "Ask an admin to enable channels for this group.",
          comment: "Non-admin notice on an external group without channels."
        )
      )
    }
  }
}

struct WorkspaceJoinFormTab: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  @Bindable var store: WorkspaceStore
  let onCompleted: () -> Void

  @State private var joinIdentifier = ""
  @State private var joinInviteCode = ""

  var body: some View {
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
      WorkspacePendingJoinsSection(store: store)
      Section {
        CatbirdTextField(
          text: $joinIdentifier,
          prompt: String(
            localized: "Workspace handle, DID, or invite link",
            comment: "Placeholder for joining a workspace by handle, DID, or invite URL."
          ),
          leadingSystemImage: "link",
          autocorrectionDisabled: true
        )
        .accessibilityIdentifier("workspaces.join.identifier")

        CatbirdTextField(
          text: $joinInviteCode,
          prompt: String(localized: "Invite code (optional)", comment: "Optional invite code placeholder."),
          leadingSystemImage: "key",
          autocorrectionDisabled: true
        )
      } header: {
        CatbirdSectionHeader("Join Workspace")
      } footer: {
        Text(
          "Works with any Atmosphere Group host — Catbird resolves the group’s host automatically.",
          comment: "Footer noting BYO group-host federation support."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
      }

      Section {
        Button {
          let trimmedCode = joinInviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
          Task {
            guard await store.requestPermissions(appState: appState, using: webAuthenticationSession) else { return }
            if await store.joinWorkspace(
              appState: appState,
              identifier: joinIdentifier,
              inviteCode: trimmedCode.isEmpty ? nil : trimmedCode
            ) != nil {
              onCompleted()
            } else if store.statusBannerError == nil {
              (joinIdentifier, joinInviteCode) = ("", "")
            }
          }
        } label: {
          Text("Join Workspace")
        }
        .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: store.isSubmitting))
        .disabled(joinIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("workspaces.join.submit")
      }
    }
  }
}
