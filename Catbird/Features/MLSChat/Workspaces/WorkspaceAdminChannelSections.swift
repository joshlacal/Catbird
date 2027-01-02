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
  let onEdit: () -> Void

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

      if isAdmin {
        CatbirdIconButton(
          systemImage: "pencil",
          label: Text("Edit Channel", comment: "Button that edits a workspace channel."),
          size: .sm,
          style: .quiet,
          action: onEdit
        )
        .accessibilityIdentifier("workspaces.settings.edit.\(channel.rkey)")
      }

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

  @State private var newCategoryName = ""

  var body: some View {
    WorkspaceNewChannelSection(store: store, workspace: workspace)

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
}
